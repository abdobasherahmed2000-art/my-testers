import Foundation

// Ports of domain/DecreeHistory.kt, ClosedWatch.kt, SavedAccounts.kt, TicketReader.kt.
// The text formats are the same as Android's, so a saved list reads the same on both.

public struct HistoryEntry: Equatable {
    public var decree: String, stage: Int, date: String
    public var items: [(String, Int)]
    public var entered = "", by = ""
    public var ticket: Int? = nil
    public var names: [String] = []
    /** Since 0.8.2: on the sheet, for every phone. */
    public var patient = "", diagnosis = ""
    public var kidney = false
    /** Kidney decrees have their own tickets, so the list marks them. */
    public var isKidney: Bool { kidney || KidneyRules.detect(diagnosis) != nil || items.contains { KidneyRules.ONLY.contains($0.0) } }

    public init(_ decree: String, _ stage: Int, _ date: String, _ items: [(String, Int)], entered: String = "", by: String = "", ticket: Int? = nil, names: [String] = [],
                patient: String = "", diagnosis: String = "", kidney: Bool = false) {
        self.decree = decree; self.stage = stage; self.date = date; self.items = items; self.entered = entered; self.by = by; self.ticket = ticket; self.names = names; self.patient = patient; self.diagnosis = diagnosis; self.kidney = kidney
    }
    public static func == (a: HistoryEntry, b: HistoryEntry) -> Bool {
        a.decree == b.decree && a.stage == b.stage && a.date == b.date && a.items.map { "\($0.0):\($0.1)" } == b.items.map { "\($0.0):\($0.1)" }
            && a.entered == b.entered && a.by == b.by && a.ticket == b.ticket && a.names == b.names && a.patient == b.patient && a.diagnosis == b.diagnosis && a.kidney == b.kidney
    }
    /** The day the entry is sorted and shown by. */
    public var day: String { entered.ifBlank(date) }
    /** The items as they are on the card now, with their packs. */
    public func onCard() -> [(CardEntry, Int)] {
        items.enumerated().compactMap { i, it in
            let sizes = CardTable.findAll(it.0)
            return (sizes.first { DecreeHistory.clean($0.name) == names.getOrNull(i) } ?? sizes.first).map { ($0, it.1) }
        }
    }
}

public enum DecreeHistory {
    public static let MAX = 50
    static let ws = Rx(#"[\s,]+"#), spaces = Rx(#"\s+"#)
    public static func clean(_ name: String) -> String { ws.replace(name, " ").trimmedK }
    public static func add(_ list: [HistoryEntry], _ e: HistoryEntry) -> [HistoryEntry] { Array(([e] + list.filter { $0.decree != e.decree }).prefix(MAX)) }

    public static func encode(_ list: [HistoryEntry]) -> String {
        list.map { e in
            [e.decree, String(e.stage), e.date, e.items.map { "\($0.0):\($0.1)" }.joined(separator: ","), e.entered, spaces.replace(e.by, " "),
             e.ticket.map(String.init) ?? "", e.names.map(clean).joined(separator: ","),
             spaces.replace(e.patient, " ").trimmedK, spaces.replace(e.diagnosis, " ").trimmedK, e.kidney ? "1" : ""].joined(separator: "\t")
        }.joined(separator: "\n")
    }
    public static func decode(_ text: String) -> [HistoryEntry] {
        text.linesK.compactMap { line in
            let f = line.components(separatedBy: "\t"); if f.count < 3 { return nil }
            let decree = ArabicDigits.normalize(f[0]); if decree.isEmpty { return nil }
            let items: [(String, Int)] = (f.getOrNull(3) ?? "").components(separatedBy: ",").compactMap { p in
                let c = p.components(separatedBy: ":"); guard c.count == 2, let n = Int(c[1]) else { return nil }; return (c[0], n)
            }
            let names = (f.getOrNull(7) ?? "").components(separatedBy: ",")
            return HistoryEntry(decree, Int(f[1]) ?? 0, f[2], items, entered: f.getOrNull(4) ?? "", by: f.getOrNull(5) ?? "", ticket: f.getOrNull(6).flatMap { Int($0) },
                                names: names.count == items.count ? names : [],
                                patient: f.getOrNull(8) ?? "", diagnosis: f.getOrNull(9) ?? "", kidney: f.getOrNull(10) == "1")
        }
    }
}

/** One row kept for later, as it will be typed on the site. [taken]: already off الجرد, so entering it takes nothing more. */
public struct HeldRow: Equatable { public var scope, code, name: String; public var qty: Int; public var total: Decimal; public var note: String; public var pickFirst: Bool; public var taken = false }

/**
 * A dispense on a closed («مغلق») decree, held until the decree opens again. One decree may hold several, one a date (كلى goes
 * monthly, 27/12). [opened]: seen open on the site, not entered yet. Once entered it is kept under «e|» for the list of closed
 * decrees, where [invoice] says whether it has one and [lastCheck] is the day it went in. [ticket]: that of its rows already off
 * الجرد. [decreeId]: the site's own number of the decree, for the movement ids.
 */
public struct HeldDispense: Equatable {
    public var decree: String, date: Day, months: String, rows: [HeldRow], lastCheck: Day
    public var stage = 2
    public var invoice = true
    public var ticket: Int? = nil
    public var decreeId = ""
    public var kidney = false
    public var patient = ""
    public var opened = false
    public var total: Decimal { rows.reduce(Decimal(0)) { $0 + $1.total } }
}

public enum ClosedWatch {
    public static let CHECK_EVERY_DAYS = 5
    public static func due(_ list: [HeldDispense], _ today: Day) -> [HeldDispense] { list.filter { !($0.lastCheck.plusDays(CHECK_EVERY_DAYS) > today) } }
    public static func same(_ a: HeldDispense, _ b: HeldDispense) -> Bool { a.decree == b.decree && a.date == b.date }
    public static func put(_ list: [HeldDispense], _ h: HeldDispense) -> [HeldDispense] { remove(list, h) + [h] }
    public static func remove(_ list: [HeldDispense], _ h: HeldDispense) -> [HeldDispense] { list.filter { !same($0, h) } }
    /** More given on the date of [old]: its rows and those of [new]; the same item with the same quantity and total stays once. */
    public static func add(_ old: HeldDispense, _ new: HeldDispense) -> HeldDispense {
        var h = new; h.ticket = old.ticket
        h.rows = old.rows + new.rows.filter { n in !old.rows.contains { $0.scope == n.scope && $0.code == n.code && $0.name == n.name && $0.qty == n.qty && $0.total == n.total } }
        return h
    }
    /** What [decree] holds besides the dispenses of [dates], oldest first. */
    public static func others(_ list: [HeldDispense], _ decree: String, _ dates: [Day]) -> [HeldDispense] {
        list.filter { $0.decree == decree && !dates.contains($0.date) }.sorted { $0.date < $1.date }
    }
    /** Those of [others] that no held invoice covers yet: the next invoice takes them too. */
    public static func waiting(_ others: [HeldDispense]) -> [HeldDispense] { Array(others.reversed().prefix { !$0.invoice }.reversed()) }
    public static func checked(_ list: [HeldDispense], _ decree: String, _ on: Day) -> [HeldDispense] {
        list.map { var h = $0; if h.decree == decree { h.lastCheck = on; h.opened = false }; return h }
    }
    public static func opened(_ list: [HeldDispense], _ decree: String) -> [HeldDispense] {
        list.map { var h = $0; if h.decree == decree { h.opened = true }; return h }
    }

    // «c|» holds only what waits: a version before 0.8.5 would enter a finished one again
    static let DONE = "e|", KEEP_DAYS = 120
    static func key(_ h: HeldDispense) -> String { "\(DONE)\(h.decree)|\(h.date.iso)" }
    public static func done(_ values: (String) -> [String]) -> [HeldDispense] { decode(values(DONE).joined(separator: "\n")) }
    /** What goes on the sheet when [h] is in, with or without an invoice; an invoice takes the decree's earlier ones too. */
    public static func finish(_ done: [HeldDispense], _ h: HeldDispense, _ withInvoice: Bool, _ on: Day) -> [String: String] {
        var out: [String: String] = [:]
        for d in done where d.lastCheck.plusDays(KEEP_DAYS) < on { out[key(d)] = "" }
        if withInvoice { out.merge(invoiced(done, h.decree)) { _, n in n } }
        var e = h; e.invoice = withInvoice; e.lastCheck = on; e.opened = false
        out[key(h)] = encode([e])
        return out
    }
    public static func invoiced(_ done: [HeldDispense], _ decree: String) -> [String: String] {
        var out: [String: String] = [:]
        for d in done where d.decree == decree && !d.invoice { var e = d; e.invoice = true; out[key(d)] = encode([e]) }
        return out
    }
    public static func forget(_ h: HeldDispense) -> [String: String] { [key(h): ""] }
    static let bad = Rx("[\t\n\u{1e}\u{1f}]")
    private static func encodeRow(_ r: HeldRow) -> String {
        let f: [String] = [r.scope, r.code, r.name, String(r.qty), r.total.plain, r.note, r.pickFirst ? "true" : "false", r.taken ? "1" : "0"]
        return f.map { bad.replace($0, " ") }.joined(separator: "\u{1f}")
    }
    public static func encode(_ list: [HeldDispense]) -> String {
        list.map { h -> String in
            var f: [String] = [h.decree, h.date.iso, h.months, h.lastCheck.iso, String(h.stage)]
            f.append(h.rows.map(encodeRow).joined(separator: "\u{1e}"))
            f.append(h.invoice ? "1" : "0")
            f.append(h.ticket.map { String($0) } ?? "")
            f.append(h.decreeId)
            f.append(h.kidney ? "1" : "0")
            f.append(bad.replace(h.patient, " "))
            f.append(h.opened ? "1" : "0")
            return f.joined(separator: "\t")
        }.joined(separator: "\n")
    }
    public static func decode(_ text: String) -> [HeldDispense] {
        text.linesK.compactMap { line in
            let f = line.components(separatedBy: "\t"); if f.count < 6 { return nil }
            guard let d = Day.parse(f[1]), let lc = Day.parse(f[3]), let st = Int(f[4]) else { return nil }
            var rows: [HeldRow] = []
            for r in f[5].components(separatedBy: "\u{1e}") where !r.isEmpty {
                let c = r.components(separatedBy: "\u{1f}")
                guard c.count >= 7, let q = Int(c[3]), let t = Decimal(exact: c[4]) else { return nil }
                rows.append(HeldRow(scope: c[0], code: c[1], name: c[2], qty: q, total: t, note: c[5], pickFirst: c[6].lowercased() == "true", taken: c.getOrNull(7) == "1"))
            }
            return HeldDispense(decree: f[0], date: d, months: f[2], rows: rows, lastCheck: lc, stage: st, invoice: f.getOrNull(6) != "0", ticket: f.getOrNull(7).flatMap { Int($0) },
                                decreeId: f.getOrNull(8) ?? "", kidney: f.getOrNull(9) == "1", patient: f.getOrNull(10) ?? "", opened: f.getOrNull(11) == "1")
        }
    }
}

/** «احفظ الدخول» for more than one user: one line per user, the last one used first. Kept in the Keychain. */
public enum SavedAccounts {
    public typealias Account = (user: String, pass: String)
    public static func decode(_ s: String?) -> [Account] {
        (s ?? "").linesK.compactMap { l in
            guard let tab = l.firstIndex(of: "\t") else { return nil }
            let u = String(l[..<tab]), p = String(l[l.index(after: tab)...])
            return (!u.isBlankK && !p.isEmpty) ? (u, p) : nil
        }
    }
    public static func encode(_ list: [Account]) -> String { list.map { "\($0.user)\t\($0.pass)" }.joined(separator: "\n") }
    public static func put(_ list: [Account], _ user: String, _ pass: String) -> [Account] { [(user, pass)] + list.filter { $0.user != user } }
    public static func remove(_ list: [Account], _ user: String) -> [Account] { list.filter { $0.user != user } }
    public static func storable(_ user: String, _ pass: String) -> Bool { ![user, pass].contains { $0.contains("\t") || $0.contains("\n") || $0.contains("\r") } }
}

/** One item read from the ticket: code and, when visible, the packs written beside it. */
public struct TicketLine: Equatable, Hashable { public var code: String; public var packs: Int? = nil }

/** Reads the ticket from a vision-model JSON answer or from on-device OCR text. Only codes on the card are accepted. */
public enum TicketReader {
    public static func read(_ text: String, knownCodes: Set<String> = Set(CardTable.entries.map { $0.code })) -> [TicketLine] {
        let lines = extractJson(text).map(fromJson) ?? fromOcr(text, knownCodes)
        let found = lines.filter { knownCodes.contains($0.code) }
        let kept = found.filter { l in !(l.packs == nil && found.contains { $0.code == l.code && $0.packs != nil }) }
        var seen = Set<String>(); var out: [TicketLine] = []
        for l in kept {
            let key = CardTable.findAll(l.code).count > 1 ? "\(l.code)|\(l.packs.map(String.init) ?? "nil")" : l.code
            if seen.insert(key).inserted { out.append(l) }
        }
        return out
    }

    /** Vision answers may wrap JSON in prose or ``` fences: take the first {...} or [...] that parses. */
    static func extractJson(_ text: String) -> J? {
        for (open, close) in [("[", "]"), ("{", "}")] {
            guard let s = text.range(of: open), let e = text.range(of: close, options: .backwards), e.lowerBound > s.lowerBound else { continue }
            if let j = MiniJson.parseOrNull(String(text[s.lowerBound...e.lowerBound])) { return j }
        }
        return nil
    }

    static func fromJson(_ json: J) -> [TicketLine] {
        let items: [J]; if case .arr = json { items = json.items } else { items = json["items"].items }
        return items.compactMap { o in
            let code = ArabicDigits.normalize(o["code"].str)
            if code.isEmpty { return nil }
            let q: J = o["packs"] != .null ? o["packs"] : (o["qty"] != .null ? o["qty"] : o["quantity"])
            return TicketLine(code: code, packs: whole(q.str))
        }
    }

    /** «4» or «4 علب»; «4.5» is no pack count, so it is left for the user. */
    static func whole(_ s: String) -> Int? { Rx(#"^\d+(?![\d.,٫/])"#).find(ArabicDigits.toAscii(s).trimmedK).flatMap { Int($0.value) } }

    static let DATE = Rx(#"(?<!\d)(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})(?!\d)|(?<!\d)(\d{1,2})\s*[-/.]\s*(\d{1,2})\s*[-/.]\s*(\d{4}|\d{2})(?!\d)"#)
    static let SHORT_DATE = Rx(#"(?<!\d)\d{1,2}\s*/\s*\d{1,2}(?!\d)"#)

    /** The dispense date written on the permit; only when exactly one real date in the last 200 days appears. */
    public static func dispenseDate(_ text: String, _ today: Day) -> Day? {
        let from = today.minusDays(200)
        if let j = extractJson(text), j.isObj, j["date"] != .null {
            let d = Day.parse(ArabicDigits.toAscii(j["date"].str).trimmedK)
            return d.flatMap { $0 >= from && $0 <= today ? $0 : nil }
        }
        let found = Set(DATE.findAll(ArabicDigits.toAscii(text)).compactMap { m -> Day? in
            let g = m.groups
            if !g[1].isEmpty { return Day(Int(g[1])!, Int(g[2])!, Int(g[3])!) }
            let y = Int(g[6])!; return Day(y < 100 ? 2000 + y : y, Int(g[5])!, Int(g[4])!)
        }.filter { $0 >= from && $0 <= today })
        return found.count == 1 ? found.first : nil
    }

    /** A strength («5 mg») is not a quantity. */
    static let STRENGTH = Rx(#"\d+(?:[.,٫]\d+)?\s*(?:mg|mcg|gm?|ml|iu|ملجم|مجم|مج|مل|جم)(?![A-Za-zء-ي])"#, ignoreCase: true)

    static func fromOcr(_ text: String, _ knownCodes: Set<String>) -> [TicketLine] {
        ArabicDigits.toAscii(text).linesK.flatMap { line -> [TicketLine] in
            let plain = SHORT_DATE.replace(DATE.replace(line, " "), " ")
            guard let first = Rx("[0-9]+").find(plain) else { return [] }
            // the line's first number is the code, whatever comes after it
            let numbers = [first.value] + Rx("[0-9]+").findAll(STRENGTH.replace(String(plain[first.range.upperBound...]), " ")).map { $0.value }
            return numbers.enumerated().filter { knownCodes.contains($0.element) }.map { i, code in
                TicketLine(code: code, packs: numbers.dropFirst(i + 1).first { $0.count <= 2 }.flatMap { Int($0) })
            }
        }
    }
}
