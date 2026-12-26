import Foundation

/** What the app does by itself, each with its own switch. */
public enum Auto: String, Codable, CaseIterable { case IN, CARD, LINK }

/**
 * What only this phone knows about UPA (upa.json): the links he changed, the first day of each custody, what was recorded, and the request
 * whose result is not known yet. None of it goes to the shared sheet. If the file is lost he chooses the first day again, and equal balances
 * are not taken off twice (UpaLine.already).
 */
public final class UpaStore {
    public static let LOG = 300
    private struct Kept: Codable {
        var links: [UpaLink] = [], start: [String: Day] = [:], recorded: [Recorded] = [], pending: UpaRequest? = nil, log: [UpaRequest] = []
        var supply: [String: String] = [:], names: [String: String] = [:], apart: Set<String> = [], since: [String: Day] = [:], closed: Set<Int> = [], told: Set<String> = [], off: Set<Auto> = []
        init() {}
        /** A file written before one of these was added is not a damaged one. */
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            func get<T: Decodable>(_ k: CodingKeys, _ none: T) throws -> T { try c.decodeIfPresent(T.self, forKey: k) ?? none }
            links = try get(.links, []); start = try get(.start, [:]); recorded = try get(.recorded, []); pending = try c.decodeIfPresent(UpaRequest.self, forKey: .pending); log = try get(.log, [])
            supply = try get(.supply, [:]); names = try get(.names, [:]); apart = try get(.apart, []); since = try get(.since, [:]); closed = try get(.closed, []); told = try get(.told, []); off = try get(.off, [])
        }
    }
    private let file: URL
    private var data = Kept()
    /** The file could not be read when the app opened; it was kept as upa.json.corrupt-…. */
    public private(set) var damaged = false
    /** The unreadable file could not be set aside: nothing is written over it. */
    private var blocked = false

    public init(_ dir: URL) {
        file = dir.appendingPathComponent("upa.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        if let raw = try? Data(contentsOf: file), let d = try? JSONDecoder().decode(Kept.self, from: raw) { data = d; return }
        damaged = true
        blocked = (try? FileManager.default.moveItem(at: file, to: dir.appendingPathComponent("upa.json.corrupt-\(Int(Date().timeIntervalSince1970 * 1000))"))) == nil
    }

    /** false = the phone could not write it, and nothing changed. */
    private func save(_ change: (inout Kept) -> Void) -> Bool {
        if blocked { return false }
        var d = data; change(&d)
        #if os(iOS)
        let how: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let how: Data.WritingOptions = [.atomic]
        #endif
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let raw = try? JSONEncoder().encode(d), (try? raw.write(to: file, options: how)) != nil else { return false }
        data = d; return true
    }

    public var links: [UpaLink] {
        let his = data.links.map { l in UpaLink(l.custody, l.key, l.codes.map(supply).distinctK(), l.units) }
        func same(_ a: UpaLink, _ b: UpaLink) -> Bool { a.custody == b.custody && a.key == b.key }
        return UpaMap.links.map { l in his.first { same($0, l) } ?? l } + his.filter { h in !UpaMap.links.contains { same($0, h) } }
    }
    /** The supply item [code] belongs to, or [code] when it is one itself or nothing is known of it. */
    public func supply(_ code: String) -> String { data.supply[code] ?? UpaMap.supply[code] ?? code }
    public var names: [String: String] { UpaMap.names.merging(data.names) { _, b in b } }
    /** He took [code] off this item himself. */
    public func apart(_ l: UpaLink, _ code: String) -> Bool { data.apart.contains(mark(l, code)) }
    private func mark(_ l: UpaLink, _ code: String) -> String { "\(l.custody.code)|\(l.key)|\(code)" }
    public func start(_ c: Custody) -> Day? { data.start[c.code] }
    public var recorded: [Recorded] { data.recorded }
    public var pending: UpaRequest? { data.pending }
    /** What was sent, newest last. */
    public var log: [UpaRequest] { data.log }
    /** The first day whose received permits come in by themselves; what UPA received before it was typed by hand. */
    public func since(_ c: Custody) -> Day? { data.since[c.code] }
    /** Permits with nothing left to bring in or to ask about. */
    public var closed: Set<Int> { data.closed }
    /** His answers about «وارد» (Upa.here, Upa.explained, Upa.other). */
    public var told: Set<String> { data.told }
    public func on(_ a: Auto) -> Bool { !data.off.contains(a) }

    /** The permits are looked at again from [day]. */
    public func since(_ c: Custody, _ day: Day) -> Bool { save { $0.since[c.code] = day; $0.closed = [] } }
    public func close(_ permits: [Int]) -> Bool { permits.isEmpty || save { $0.closed.formUnion(permits) } }
    public func tell(_ words: [String]) -> Bool { save { $0.told.formUnion(words) } }
    public func turn(_ a: Auto, _ on: Bool) -> Bool { save { if on { $0.off.remove(a) } else { $0.off.insert(a) } } }
    public func link(_ l: UpaLink) -> Bool {
        let now = l.codes.map(supply), off = (links.first { $0.custody == l.custody && $0.key == l.key }?.codes ?? []).filter { !now.contains($0) }
        return save { d in
            d.links = d.links.filter { !($0.custody == l.custody && $0.key == l.key) } + [l]
            d.apart = d.apart.union(off.map { self.mark(l, $0) }).subtracting(now.map { self.mark(l, $0) })
        }
    }
    /** UPA's word: [code] is bought under the supply item [supply], called [name]. */
    public func learn(_ code: String, _ supply: String, _ name: String) -> Bool { save { if code != supply { $0.supply[code] = supply }; $0.names[supply] = name } }
    public func start(_ c: Custody, _ day: Day) -> Bool { save { $0.start[c.code] = day } }
    /** Before a request leaves the phone. One at a time: the next one waits until the result of this one is known. */
    public func sending(_ q: UpaRequest) -> Bool { data.pending == nil && save { $0.pending = q } }
    public func finish(_ q: UpaRequest, _ done: [Recorded]) -> Bool { save { $0.pending = nil; $0.recorded += done; $0.log = Array(($0.log + [q]).suffix(UpaStore.LOG)) } }
    /** Taken off on the site by hand, or Upa.net: marked here, nothing is sent. Not while a request waits for its result: it may be the same dispensing. */
    public func mark(_ done: [Recorded]) -> Bool { data.pending == nil && save { $0.recorded += done } }
    /** Upa.net of both custodies, as soon as it is seen: «مسح شهر قديم» may take only one side of it away. */
    public func net(_ moves: [Movement], _ today: Day, _ at: Int64) {
        let pairs = Custody.allCases.flatMap { c in Upa.lines(moves, recorded, links, [], c, start(c), today).flatMap { Upa.net($0.parts) }.map { Recorded(c, $0.day, $0.key, $0.units, at) } }
        if !pairs.isEmpty { _ = mark(pairs) }
    }
}
