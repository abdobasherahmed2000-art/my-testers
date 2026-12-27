import Foundation

/**
 * Port of net/StockSync.kt. Every phone sends its movements to the one Google Sheet (an Apps Script web app) and reads
 * all of them back; offline they wait in the phone's file. Same wire format and ids as Android: both apps write one sheet.
 */
@MainActor
final class StockSync {
    static let shared = StockSync()

    static let SEP = "¦"
    private static let BATCH = 40
    var url: String { Secrets.stockURL }
    var configured: Bool { true }

    enum Added { case SENT, WAITING, NOT_SAVED }
    struct TicketAnswer { var ticket: Int? = nil; var askYesterday: Int? = nil }
    struct Saving { var move: Movement; var before: Int }
    struct Kv: Equatable { var value: String; var at: Int64 }
    struct Card { var at: String; var tsv: String; var seed: Int; var conflict = false }

    /** The phone's file could not be read in full when the app opened; it was kept aside. The screen says so once. */
    var damaged = false
    private var blocked = false
    private(set) var refreshedAt: Date = .distantPast
    private(set) var moves: [Movement] = []
    private var listed: [StockItem] = []
    /** The sheet's items, less those taken off with hide() («تست»). */
    var items: [StockItem] { listed.filter { value(goneKey($0)) == nil } }
    func goneKey(_ i: StockItem) -> String { "gone|\(i.custody.code)|\(i.key)" }
    private(set) var months: [String] = []
    /** Rows of the last answer that could not be read (changed by hand in the sheet?): the balances are without them. */
    private(set) var unreadRows = 0
    private(set) var queue: [Movement] = []
    private(set) var saving: [Saving] = []
    private(set) var kv: [String: Kv] = [:]
    private var kvQueue: [String: Kv] = [:]
    private var netBusy = false
    /** What the sheet answered when it refused the last call; nil = it accepted, or there is no net. */
    private(set) var refused: String? = nil

    private let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("stock.json")

    private init() { load() }

    static func now() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    /** Everything known: the sheet's rows and what still waits on this phone (a row already on the sheet counts once). */
    var all: [Movement] { let up = Set(moves.map { $0.id }); return moves + queue.filter { !up.contains($0.id) } }

    func value(_ key: String) -> String? { kv[key].flatMap { $0.value.isEmpty ? nil : $0.value } }
    func withPrefix(_ prefix: String) -> [String] {
        kv.filter { $0.key.hasPrefix(prefix) && !$0.value.value.isEmpty }.values.sorted { $0.at > $1.at }.map { $0.value }
    }

    // MARK: rows about to be entered on the site

    /** false = the phone could not write the mark, so the row must not be entered on the site. */
    func saving(_ m: Movement, _ before: Int) -> Bool {
        let old = saving
        saving = saving.filter { $0.move.id != m.id } + [Saving(move: m, before: before)]
        if save() { return true }
        saving = old; return false
    }
    /** The row is on the site: it waits to go up once. [flush] sends it. */
    @discardableResult func saved(_ m: Movement) -> Bool {
        // marked by [saving] with an equal row there before it = one more row, not the same one seen again
        let id = Stock.idFor(m.id, all, again: saving.contains { $0.move.id == m.id && $0.before > 0 })
        if !all.contains(where: { $0.id == id }) { var n = m; n.id = id; queue.append(n) }
        saving = saving.filter { $0.move.id != m.id }
        return save()
    }
    @discardableResult func notSaved(_ id: String) -> Bool { saving = saving.filter { $0.move.id != id }; return save() }

    /** Keeps [values] on the phone at once ("" removes a key); they go to the sheet with the next flush. */
    @discardableResult func stage(_ values: [String: String]) -> Bool {
        if values.isEmpty { return true }
        let at = StockSync.now()
        for (k, v) in values { kv[k] = Kv(value: v, at: at); kvQueue[k] = Kv(value: v, at: at) }
        return save()
    }

    // MARK: file

    private func load() {
        guard let data = try? Data(contentsOf: file) else {
            // there but unreadable: never written over
            if FileManager.default.fileExists(atPath: file.path) { damaged = true; blocked = true }
            return
        }
        var lost = false
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { quarantine(); return }
        func rows<T>(_ key: String, _ parse: ([String: Any]) -> T?) -> [T] {
            guard let v = o[key] else { return [] }
            guard let a = v as? [[String: Any]] else { lost = true; return [] }
            let got = a.compactMap(parse); if got.count != a.count { lost = true }; return got
        }
        func shared(_ key: String) -> [String: Kv] {
            guard let v = o[key] else { return [:] }
            guard let j = v as? [String: Any] else { lost = true; return [:] }
            let m = kvFrom(j); if m.count != j.count { lost = true }; return m
        }
        moves = rows("moves", fromWire); queue = rows("queue", fromWire); listed = rows("items", itemFrom)
        months = (o["months"] as? [String]) ?? []
        kv = shared("kv"); kvQueue = shared("kvQueue")
        saving = rows("saving") { e in self.fromWire(e).flatMap { m in StockSync.int(e["before"]).map { Saving(move: m, before: $0) } } }
        if lost { quarantine() }
    }

    private func quarantine() {
        damaged = true
        let aside = file.deletingLastPathComponent().appendingPathComponent("stock.json.corrupt-\(StockSync.now())")
        if (try? FileManager.default.copyItem(at: file, to: aside)) != nil { save() } else { blocked = true }
    }

    @discardableResult private func save() -> Bool {
        if blocked { return false }
        let o: [String: Any] = [
            "moves": moves.map(wire), "queue": queue.map(wire), "items": listed.map(itemWire), "months": months,
            "kv": kvWire(kv), "kvQueue": kvWire(kvQueue),
            "saving": saving.map { s -> [String: Any] in var w = wire(s.move); w["before"] = s.before; return w },
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: o) else { return false }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil else { return false }
        // it holds patients' names, and the sheet has all of it but what still waits
        var u = file, v = URLResourceValues(); v.isExcludedFromBackup = true
        try? u.setResourceValues(v)
        return true
    }

    // MARK: wire format (same keys and text as Android's Gson maps)

    static func str(_ v: Any?) -> String {
        switch v {
        case let s as String: return s
        case let n as NSNumber:
            let d = n.doubleValue
            return d == d.rounded() && abs(d) < 1e15 ? String(Int64(d)) : n.stringValue
        default: return ""
        }
    }
    /** nil for text, nan, inf and numbers no sheet cell should hold. */
    static func whole(_ v: Any?) -> Int64? { Double(str(v)).flatMap { $0.isFinite && abs($0) < 1e15 ? Int64($0) : nil } }
    static func int(_ v: Any?) -> Int? { whole(v).map { Int($0) } }

    private func wire(_ m: Movement) -> [String: Any] {
        var w: [String: Any] = ["id": m.id, "day": m.day.iso, "custody": m.custody.code, "key": m.key, "name": m.name, "unit": m.unit,
                                "type": m.type.rawValue, "qty": m.qty, "by": m.patient.isBlankK ? m.by : "\(m.by)\(StockSync.SEP)\(m.patient)", "at": m.at]
        if let t = m.ticket { w["ticket"] = t }
        return w
    }

    private func fromWire(_ o: [String: Any]) -> Movement? {
        func s(_ k: String) -> String { StockSync.str(o[k]) }
        guard let day = Day.parse(s("day")), let c = Custody.of(s("custody")), let type = Move(rawValue: s("type")), let q = StockSync.int(o["qty"]) else { return nil }
        let by = s("by"); let parts = by.components(separatedBy: StockSync.SEP)
        return Movement(s("id"), day, c, s("key"), s("name"), s("unit"), type, q, ticket: StockSync.int(o["ticket"]),
                        by: parts[0], at: StockSync.whole(o["at"]) ?? 0, patient: parts.count > 1 ? parts.dropFirst().joined(separator: StockSync.SEP) : "")
    }

    private func itemWire(_ i: StockItem) -> [String: Any] {
        var w: [String: Any] = ["key": i.key, "custody": i.custody.code, "name": i.name, "unit": i.unit]
        if let s = i.serial { w["serial"] = s }
        return w
    }
    private func itemFrom(_ o: [String: Any]) -> StockItem? {
        func s(_ k: String) -> String { StockSync.str(o[k]) }
        guard let c = Custody.of(s("custody")) else { return nil }
        return StockItem(s("key"), c, s("name"), s("unit"), StockSync.int(o["serial"]))
    }

    private func kvWire(_ m: [String: Kv]) -> [String: Any] { m.mapValues { [$0.value, String($0.at)] } }
    private func kvFrom(_ o: [String: Any]) -> [String: Kv] {
        var out: [String: Kv] = [:]
        for (k, v) in o { if let a = v as? [Any], a.count >= 2, let at = StockSync.whole(a[1]) { out[k] = Kv(value: StockSync.str(a[0]), at: at) } }
        return out
    }

    // MARK: network

    private func locked<T>(_ body: () async -> T) async -> T {
        while netBusy { try? await Task.sleep(nanoseconds: 100_000_000) }
        netBusy = true; defer { netBusy = false }
        return await body()
    }

    /** POST to the web app (Apps Script answers with a redirect that is read with GET). nil = no answer or refused. */
    private func call(_ body: [String: Any], readTimeout: Double = 90) async -> [String: Any]? {
        if configured { let o = SimSheet.answer(body, wire); return o["error"] == nil ? o : nil }
        guard let u = URL(string: url) else { return nil }
        var all = body; all["secret"] = Secrets.stockSecret
        var r = URLRequest(url: u); r.httpMethod = "POST"; r.timeoutInterval = readTimeout
        r.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        guard let payload = try? JSONSerialization.data(withJSONObject: all) else { return nil }
        r.httpBody = payload
        guard let (data, resp) = try? await URLSession.shared.data(for: r), let h = resp as? HTTPURLResponse, (200...299).contains(h.statusCode),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { refused = nil; return nil }
        if let e = o["error"] { refused = String(StockSync.str(e).ifBlank("خطأ").prefix(80)); return nil }
        refused = nil
        return o
    }

    /** Keeps [ms] on the phone at once (the balance moves now); [flush] sends them. false = the phone could not save them. */
    func keep(_ ms: [Movement]) -> Bool {
        let known = Set((moves + queue).map { $0.id })
        let fresh = ms.filter { !known.contains($0.id) }
        if fresh.isEmpty { return true }
        queue += fresh
        if save() { return true }
        let ids = Set(fresh.map { $0.id }); queue.removeAll { ids.contains($0.id) }
        return false
    }

    /** [keep], then tries to send everything waiting. */
    func add(_ ms: [Movement]) async -> Added {
        if !keep(ms) { return .NOT_SAVED }
        return await flush() ? .SENT : .WAITING
    }

    /** true when nothing is left waiting. */
    func flush() async -> Bool { await locked { await send() } }

    private func flushKv() async -> Bool {
        if kvQueue.isEmpty { return true }
        let sending = kvQueue
        guard await call(["action": "setKv", "rows": sending.map { ["key": $0.key, "value": $0.value.value, "at": String($0.value.at)] }]) != nil else { return false }
        // a value saved again while this one was on its way stays queued
        kvQueue = kvQueue.filter { sending[$0.key] != $0.value }
        save(); return true
    }

    private func send() async -> Bool {
        _ = await flushKv()
        // a few rows at a time, so a slow answer loses one batch; the sheet keeps one row per id
        while !queue.isEmpty {
            let sending = Array(queue.prefix(StockSync.BATCH))
            guard await call(["action": "add", "rows": sending.map(wire)]) != nil else { return false }
            let up = Set(moves.map { $0.id }); let ids = Set(sending.map { $0.id })
            moves += sending.filter { !up.contains($0.id) }
            queue.removeAll { ids.contains($0.id) }
            save()
        }
        return true
    }

    /** Sends what waits, then reads every month and the item list. false = offline: the phone's copy stays. */
    @discardableResult func refresh() async -> Bool { await locked { await read() } }

    private func read() async -> Bool {
        _ = await send()
        guard let o = await call(["action": "all"]) else { return false }
        // an answer without its rows is no empty sheet: the phone's copy stays
        guard let rows = o["rows"] as? [Any] else { return false }
        moves = rows.compactMap { ($0 as? [String: Any]).flatMap(fromWire) }
        unreadRows = rows.count - moves.count
        let up = Set(moves.map { $0.id })
        queue = queue.filter { !up.contains($0.id) }
        if let a = o["items"] as? [Any] { listed = a.compactMap { ($0 as? [String: Any]).flatMap(itemFrom) } }
        if let a = o["months"] as? [Any] { months = a.map { StockSync.str($0) }.sorted() }
        if let a = o["kv"] as? [Any] {
            var remote: [String: Kv] = [:]
            for case let x as [String: Any] in a { if let at = StockSync.whole(x["at"]) { remote[StockSync.str(x["key"])] = Kv(value: StockSync.str(x["value"]), at: at) } }
            kv = remote.merging(kvQueue) { _, mine in mine }
        }
        save(); refreshedAt = Date()
        return true
    }

    /** For open screens: reads the sheet only when the last answer is older than [maxAge] seconds. true = something changed. */
    func refreshIfOlder(_ maxAge: Double) async -> Bool {
        await locked {
            if !configured || Date().timeIntervalSince(refreshedAt) < maxAge { return false }
            let before = (moves, listed, months, kv)
            guard await read() else { return false }
            return before.0 != moves || before.1 != listed || before.2 != months || before.3 != kv
        }
    }

    /** Next ticket of [day]. [kind]: "N" or "POOR". [decide]: "continue" / "new" after askYesterday. */
    func ticket(_ custody: Custody, _ kind: String, _ day: Day, decide: String? = nil) async -> TicketAnswer? {
        var b: [String: Any] = ["action": "ticket", "custody": custody.code, "kind": kind, "day": day.iso]
        if let d = decide { b["decide"] = d }
        guard let o = await call(b, readTimeout: 90) else { return nil }
        if (o["ask"] as? Bool) == true { return TicketAnswer(askYesterday: StockSync.int(o["yesterday"])) }
        return TicketAnswer(ticket: StockSync.int(o["ticket"]))
    }

    func setItem(_ item: StockItem) async -> Bool {
        let ok: Bool = await locked {
            guard await call(["action": "item", "item": itemWire(item)]) != nil else { return false }
            listed = listed.filter { !($0.key == item.key && $0.custody == item.custody) } + [item]
            save(); return true
        }
        // saved again after it was taken off: it shows again on every phone
        if ok, value(goneKey(item)) != nil, stage([goneKey(item): ""]) { _ = await flush() }
        return ok
    }

    /** Takes a الجرد item with no movement off every phone; the sheet's row stays, marked in the shared values. false = not saved here. */
    func hide(_ item: StockItem, by: String) async -> Bool {
        guard stage([goneKey(item): by.isEmpty ? "—" : by]) else { return false }
        _ = await flush(); return true
    }

    private func cardFrom(_ o: [String: Any], conflict: Bool = false) -> Card {
        Card(at: StockSync.str(o["at"]), tsv: StockSync.str(o["tsv"]), seed: StockSync.int(o["seed"]) ?? 1, conflict: conflict)
    }
    /** nil = offline. */
    func card() async -> Card? { await call(["action": "card"]).map { cardFrom($0) } }
    func setCard(tsv: String, seed: Int, base: String, by: String, force: Bool) async -> Card? {
        guard let o = await call(["action": "setCard", "tsv": tsv, "seed": seed, "base": base, "by": by, "force": force]) else { return nil }
        return cardFrom(o, conflict: (o["conflict"] as? Bool) == true)
    }

    /** Deletes a month tab after its balances went up as CARRY rows on the next month. */
    func deleteMonth(_ month: String, carry: [Movement]) async -> Bool {
        if await add(carry) != .SENT { return false }
        guard await call(["action": "deleteMonth", "month": month]) != nil else { return false }
        return await refresh()
    }
}
