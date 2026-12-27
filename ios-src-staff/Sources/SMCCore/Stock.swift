import Foundation

// Port of domain/Stock.kt, StockSeed.kt and CardShare.kt (الجرد). Same ids, keys and sums as Android:
// both apps write one sheet, and a different id would count a movement twice.

/** java.time.YearMonth stand-in. */
public struct YearMonth: Comparable, Hashable, CustomStringConvertible {
    public let year: Int, month: Int
    public init(_ y: Int, _ m: Int) { year = y; month = m }
    public init(_ d: Day) { year = d.year; month = d.month }
    public static func < (a: YearMonth, b: YearMonth) -> Bool { (a.year, a.month) < (b.year, b.month) }
    public func atDay(_ d: Int) -> Day { Day(year, month, d)! }
    public var atEndOfMonth: Day { Day(year, month, Day.daysIn(year, month))! }
    public func plusMonths(_ n: Int) -> YearMonth { let t = year * 12 + (month - 1) + n; return YearMonth(t / 12, t % 12 + 1) }
    public func minusMonths(_ n: Int) -> YearMonth { plusMonths(-n) }
    /** "2026-12", as YearMonth.toString(). */
    public var description: String { String(format: "%04d-%02d", year, month) }
    public static func parse(_ s: String) -> YearMonth? {
        let p = s.split(separator: "-"); guard p.count == 2, let y = Int(p[0]), let m = Int(p[1]), (1...12).contains(m) else { return nil }
        return YearMonth(y, m)
    }
}

public enum Custody: String, CaseIterable {
    case NAFAQA = "N", KIDNEY = "K"
    public var code: String { rawValue }
    public var label: String { self == .NAFAQA ? "النفقة" : "الكلى" }
    public static func of(_ code: String) -> Custody? { Custody(rawValue: code) }
}

/** OPEN / CARRY set the balance; COUNT = actual count from «تسوية»; OUT app, MANUAL by hand on the site, POOR غير القادرين. */
public enum Move: String, CaseIterable {
    case OPEN, IN, OUT, MANUAL, POOR, COUNT, CARRY
    public var label: String {
        switch self {
        case .OPEN: return "رصيد افتتاحي"; case .IN: return "وارد"; case .OUT: return "صرف"; case .MANUAL: return "صرف يدوي"
        case .POOR: return "غير القادرين"; case .COUNT: return "تسوية"; case .CARRY: return "رصيد مرحّل"
        }
    }
    public var isOut: Bool { self == .OUT || self == .MANUAL || self == .POOR }
}

public struct StockItem: Equatable, Hashable {
    public var key: String, custody: Custody, name: String, unit: String, serial: Int?
    public init(_ key: String, _ custody: Custody, _ name: String, _ unit: String, _ serial: Int? = nil) {
        self.key = key; self.custody = custody; self.name = name; self.unit = unit; self.serial = serial
    }
}

/** [qty]: strips/pieces; negative OUT = a cancelled dispense given back. [at]: phone time (ms), orders movements of one day. */
public struct Movement: Equatable, Hashable {
    public var id: String, day: Day, custody: Custody, key: String, name: String, unit: String
    public var type: Move, qty: Int, ticket: Int?, by: String, at: Int64
    /** البيومين only: the patient's name, written beside the ticket in the تمهيدي. */
    public var patient: String
    public init(_ id: String, _ day: Day, _ custody: Custody, _ key: String, _ name: String, _ unit: String, _ type: Move, _ qty: Int,
                ticket: Int? = nil, by: String = "", at: Int64 = 0, patient: String = "") {
        self.id = id; self.day = day; self.custody = custody; self.key = key; self.name = name; self.unit = unit
        self.type = type; self.qty = qty; self.ticket = ticket; self.by = by; self.at = at; self.patient = patient
    }
}

/** One row of «المنصرف الشهري»: رصيد · وارد · مجموع · منصرف · باقي. */
public struct StatementRow: Equatable {
    public let item: StockItem, opening: Int, incoming: Int, out: Int
    public var total: Int { opening + incoming }
    public var left: Int { total - out }
}

public struct TamheediPart: Equatable { public var qty: Int, ticket: Int?, patient: String = "" }

public struct TamheediRow: Equatable {
    public let key: String, name: String, parts: [TamheediPart], poor: [TamheediPart]
    public var total: Int { parts.reduce(0) { $0 + $1.qty } + poor.reduce(0) { $0 + $1.qty } }
}

public struct Beneficiaries: Equatable { public let outer: Int, inner: Int, poor: Int, kidney: Int }

private extension String {
    func before(_ s: String) -> String { range(of: s).map { String(self[..<$0.lowerBound]) } ?? self }
    func after(_ s: String) -> String { range(of: s).map { String(self[$0.upperBound...]) } ?? self }
}

public enum Stock {
    public static let STRIP = "شريط"
    public static let PIECE = "قطعة"
    public static let VOID = "void|"
    /** البيومين's site code: its tickets are «منتفعين نفقة داخلي». */
    public static let ALBUMIN = "4552"

    public static func itemKey(_ code: String, _ name: String) -> String { "\(code)|\(name)" }

    /** الجرد with the card's names: a card item shows the card's name; other items keep theirs. */
    public static func cardName(_ key: String, _ fallback: String) -> String {
        CardTable.entries.first { itemKey($0.code, $0.name) == key || (key.hasPrefix("x|") && (key == itemKey("x", $0.name) || $0.name == fallback)) }?.name ?? fallback
    }

    /** The الجرد item a card item dispenses from (own key, a linked «x|» item of that name, or one renamed item of that name). */
    public static func keyFor(_ code: String, _ name: String, _ moves: [Movement], _ listed: [StockItem], _ custody: Custody) -> String {
        let own = itemKey(code, name)
        let pool = (StockSeed.items + listed).filter { $0.custody == custody } +
            live(moves).filter { $0.custody == custody }.map { StockItem($0.key, custody, $0.name, $0.unit) }
        if pool.contains(where: { $0.key == own }) { return own }
        if let x = pool.first(where: { $0.key.hasPrefix("x|") && ($0.name == name || $0.key == itemKey("x", name)) }) { return x.key }
        let renamed = listed.filter { $0.custody == custody && $0.name == name }.map { $0.key }
        var seen = Set<String>()
        let all = (renamed + pool.map { $0.key }.filter { $0.after("|") == name }).filter { seen.insert($0).inserted }
        return all.count == 1 ? all[0] : own
    }
    public static func defaultUnit(_ unitsPerStrip: Int) -> String { (5...30).contains(unitsPerStrip) ? STRIP : PIECE }

    /** ميثيل تكنو is counted by the box in النفقة but by the patch in الكلى. */
    public static func unitsPerPack(_ custody: Custody, _ code: String, _ unitsPerStrip: Int) -> Int { custody == .KIDNEY && code == "5171" ? 1 : unitsPerStrip }

    /** Site quantity (tablets / units) back to strips or pieces, rounded up. */
    public static func packs(_ siteQty: Int, _ unitsPerStrip: Int) -> Int { unitsPerStrip <= 1 ? siteQty : (siteQty + unitsPerStrip - 1) / unitsPerStrip }

    /** A movement taken back from «سجل الحركات» stays on the sheet with a «void|<id>» row of the same kind. */
    public static func voidOf(_ m: Movement, by: String, at: Int64) -> Movement {
        var v = m; v.id = VOID + m.id; v.qty = 0; v.ticket = nil; v.by = by; v.at = at; v.patient = ""; return v
    }

    public static let REV = "rev|"

    /** The tickets given on [day], one «decree|day=number» a line, kept on the phone: «كمّل عليه» after the app closed goes on with the same one. */
    public static func ticketOf(_ text: String, _ decree: String, _ day: Day) -> Int? {
        let k = "\(decree)|\(day.iso)="
        return text.linesK.first { $0.hasPrefix(k) }.flatMap { Int($0.dropFirst(k.count)) }
    }
    public static func withTicket(_ text: String, _ decree: String, _ day: Day, _ ticket: Int) -> String {
        (text.linesK.filter { $0.contains("|\(day.iso)=") && !$0.hasPrefix("\(decree)|") } + ["\(decree)|\(day.iso)=\(ticket)"]).joined(separator: "\n")
    }

    /**
     * The id a movement goes up with. The same row entered again after it was cancelled or taken back is a new movement, so it
     * gets «|2», «|3»…; a row that still counts keeps its id and is not deducted twice. [again]: a second equal row for sure.
     * The same rule as Android's Stock.idFor: both apps write one sheet.
     */
    public static func idFor(_ id: String, _ moves: [Movement], again: Bool = false) -> String {
        let ids = Set(moves.map { $0.id })
        func back(_ x: String) -> Bool { ids.contains(REV + x) || ids.contains(VOID + x) }
        // changed from «سجل الحركات»: taken back, but its changed copy counts in its place
        func counts(_ x: String) -> Bool {
            !ids.contains(REV + x) && (!ids.contains(VOID + x) || ids.contains { $0.hasPrefix("\(x)|e") && !back($0) })
        }
        var n = 1, x = id
        while ids.contains(x) && (again || !counts(x)) { n += 1; x = "\(id)|\(n)" }
        return x
    }

    /**
     * The movements when what a held dispense takes changes: [outs] = all it takes now, [was] = the ids it took before. Only the
     * difference moves, so a row taken already is not taken twice.
     */
    public static func hold(_ moves: [Movement], _ outs: [Movement], _ was: [String], _ at: Int64) -> [Movement] {
        let all = live(moves), ids = Set(all.map { $0.id }), known = Set(moves.map { $0.id })
        let back = was.filter { o in !outs.contains { $0.id == o } }.compactMap { o -> Movement? in
            guard var r = all.first(where: { $0.id.hasPrefix(o) && !ids.contains(REV + $0.id) }) else { return nil }
            r.id = REV + r.id; r.qty = -r.qty; r.at = at; return r
        }
        return back + outs.filter { !was.contains($0.id) }.map { m in var n = m; n.id = idFor(m.id, moves + back); return n }.filter { !known.contains($0.id) }
    }

    static let EDITS = Rx(#"((?:\|e\d{10,})+)$"#)
    /** Two phones changed the same movement before either saw the other's change: the last change counts, not both. */
    static func olderEdits(_ moves: [Movement]) -> Set<String> {
        var groups: [String: [(at: Int64, id: String)]] = [:]
        for m in moves where m.id.contains("|e") && !m.id.hasPrefix(VOID) && !m.id.hasPrefix(REV) {
            guard let e = EDITS.find(m.id), let at = e.value.components(separatedBy: "|e").last.flatMap({ Int64($0) }) else { continue }
            groups[String(m.id.dropLast(e.value.count)), default: []].append((at, m.id))
        }
        var out = Set<String>()
        for g in groups.values where g.count > 1 {
            let last = g.max { ($0.at, $0.id) < ($1.at, $1.id) }!.id
            out.formUnion(g.map { $0.id }.filter { $0 != last })
        }
        return out
    }

    /** What still counts: neither a void row nor a movement it took back. */
    public static func live(_ moves: [Movement]) -> [Movement] {
        let gone = Set(moves.filter { $0.id.hasPrefix(VOID) }.map { String($0.id.dropFirst(VOID.count)) }).union(olderEdits(moves))
        return gone.isEmpty ? moves : moves.filter { !$0.id.hasPrefix(VOID) && !gone.contains($0.id) }
    }

    static func ordered(_ moves: [Movement]) -> [Movement] {
        moves.sorted { a, b in a.day != b.day ? a.day < b.day : a.at != b.at ? a.at < b.at : a.id < b.id }
    }

    /** One item's movements in order; nothing counts before its first OPEN/CARRY. [visit]: movement, balance before, منصرف it adds. */
    @discardableResult
    static func walk(_ moves: [Movement], _ visit: (Movement, Int, Int) -> Void = { _, _, _ in }) -> Int? {
        var balance: Int? = nil
        for m in ordered(moves) {
            guard let b = balance else {
                if m.type == .OPEN || m.type == .CARRY { visit(m, 0, 0); balance = m.qty }
                continue
            }
            let out: Int
            if m.type.isOut { out = m.qty } else if m.type == .COUNT || m.type == .OPEN || m.type == .CARRY { out = b - m.qty } else { out = 0 }
            visit(m, b, out)
            switch m.type { case .IN: balance = b + m.qty; case .COUNT, .OPEN, .CARRY: balance = m.qty; default: balance = b - m.qty }
        }
        return balance
    }

    static func byItem(_ moves: [Movement], _ custody: Custody) -> [String: [Movement]] {
        Dictionary(grouping: live(moves).filter { $0.custody == custody }, by: { $0.key })
    }

    /** Current balance of each started item of [custody]. */
    public static func balances(_ moves: [Movement], _ custody: Custody) -> [String: Int] {
        byItem(moves, custody).compactMapValues { walk($0) }
    }

    /** The [lines] that take out more than [bal] holds, with what is there; items with no opening balance have nothing to compare. */
    public static func short(_ bal: [String: Int], _ lines: [(StockItem, Int)]) -> [(StockItem, Int)] {
        lines.map { $0.0 }.distinctBy { $0.key }.compactMap { item in
            guard let b = bal[item.key] else { return nil }
            return lines.filter { $0.0.key == item.key }.reduce(0) { $0 + $1.1 } > b ? (item, b) : nil
        }
    }

    /** Items of [custody]: the sheet's list wins (serial, unit, name), then anything that only appears in movements. */
    public static func items(_ moves: [Movement], _ listed: [StockItem], _ custody: Custody) -> [StockItem] {
        var own: [String: StockItem] = [:]; var order: [String] = []
        for i in (StockSeed.items + listed) where i.custody == custody { if own[i.key] == nil { order.append(i.key) }; own[i.key] = i }
        var seenKeys = Set<String>(); var seen: [StockItem] = []
        for m in live(moves) where m.custody == custody && seenKeys.insert(m.key).inserted { seen.append(StockItem(m.key, custody, m.name, m.unit)) }
        let all = order.map { own[$0]! } + seen.filter { own[$0.key] == nil }
        return all.map { var x = $0; x.name = cardName(x.key, x.name); return x }
            .sorted { a, b in (a.serial ?? Int.max, a.name) < (b.serial ?? Int.max, b.name) }
    }

    public static func statement(_ moves: [Movement], _ listed: [StockItem], _ custody: Custody, _ month: YearMonth) -> [StatementRow] {
        let groups = byItem(moves, custody)
        return items(moves, listed, custody).compactMap { item in
            let ms = groups[item.key] ?? []
            guard balanceAt(ms, month.atEndOfMonth) != nil else { return nil }
            var opening = balanceAt(ms, month.minusMonths(1).atEndOfMonth); var incoming = 0; var out = 0
            walk(ms) { m, _, o in
                if YearMonth(m.day) != month { return }
                if opening == nil { opening = m.qty; return }
                if m.type == .IN { incoming += m.qty } else { out += o }
            }
            return StatementRow(item: item, opening: opening ?? 0, incoming: incoming, out: out)
        }
    }

    /** Balance after the last movement on or before [day]; nil = not started by then. */
    public static func balanceAt(_ moves: [Movement], _ day: Day) -> Int? { walk(live(moves).filter { $0.day <= day }) }

    public static func monthOut(_ moves: [Movement], _ listed: [StockItem], _ custody: Custody, _ month: YearMonth) -> [String: Int] {
        Dictionary(statement(moves, listed, custody, month).map { ($0.item.key, $0.out) }, uniquingKeysWith: { a, _ in a })
    }

    /** متوسط استهلاك: the three months' منصرف ÷ 3, 2 decimals, half up. */
    public static func quarterAverage(_ outs: [Int]) -> Decimal {
        if outs.isEmpty { return 0 }
        var v = Decimal(outs.reduce(0, +)) / Decimal(outs.count); var r = Decimal()
        NSDecimalRound(&r, &v, 2, .plain); return r
    }

    /** A day's تمهيدي: each item in the order first dispensed that day; usual and غير القادرين apart; a same-day cancel leaves nothing. */
    public static func tamheedi(_ moves: [Movement], _ custody: Custody, _ day: Day) -> [TamheediRow] {
        let ms = ordered(live(moves).filter { $0.custody == custody && $0.day == day && $0.type.isOut })
        func parts(_ of: [Movement]) -> [TamheediPart] {
            var ps: [TamheediPart] = []; var keys: [Int?] = []
            for x in of where x.qty > 0 {
                if let i = keys.firstIndex(where: { $0 == x.ticket }) {
                    ps[i].qty += x.qty; if ps[i].patient.isEmpty && !x.patient.isBlankK { ps[i].patient = x.patient }
                } else { keys.append(x.ticket); ps.append(TamheediPart(qty: x.qty, ticket: x.ticket, patient: x.patient.isBlankK ? "" : x.patient)) }
            }
            for b in of where b.qty < 0 {
                var i = ps.lastIndex { (b.ticket != nil && $0.ticket == b.ticket) || (b.ticket == nil && $0.qty == -b.qty) }
                if i == nil { i = ps.lastIndex { $0.qty >= -b.qty } }
                if let i = i { ps[i].qty += b.qty }
            }
            return ps.filter { $0.qty > 0 }
        }
        var order: [String] = []; var groups: [String: [Movement]] = [:]
        for m in ms { if groups[m.key] == nil { order.append(m.key) }; groups[m.key, default: []].append(m) }
        return order.map { key in
            let xs = groups[key]!
            return TamheediRow(key: key, name: cardName(key, xs[0].name), parts: parts(xs.filter { $0.type != .POOR }), poor: parts(xs.filter { $0.type == .POOR }))
        }.filter { !$0.parts.isEmpty || !$0.poor.isEmpty }
    }

    /** بيان المنتفعين: every ticket once (day + number); داخلي = a ticket with البيومين. A fully cancelled ticket does not count. */
    public static func beneficiaries(_ moves: [Movement], _ month: YearMonth) -> Beneficiaries {
        let ms = live(moves).filter { YearMonth($0.day) == month && $0.type.isOut && $0.ticket != nil }
        struct T: Hashable { let d: Day; let t: Int? }
        func tickets(_ of: [Movement]) -> [T: [Movement]] {
            Dictionary(grouping: of, by: { T(d: $0.day, t: $0.ticket) }).filter { _, xs in
                Dictionary(grouping: xs, by: { $0.key }).values.contains { $0.reduce(0) { $0 + $1.qty } > 0 } }
        }
        let n = tickets(ms.filter { $0.custody == .NAFAQA && $0.type != .POOR })
        let inner = n.filter { _, xs in xs.filter { $0.key.before("|") == ALBUMIN }.reduce(0) { $0 + $1.qty } > 0 }.count
        return Beneficiaries(outer: n.count - inner, inner: inner, poor: tickets(ms.filter { $0.custody == .NAFAQA && $0.type == .POOR }).count,
                             kidney: tickets(ms.filter { $0.custody == .KIDNEY }).count)
    }

    /** «جرد اليوم»: the keys of the items that went out on [day], in the تمهيدي's order. */
    public static func dispensedOn(_ moves: [Movement], _ custody: Custody, _ day: Day) -> [String] { tamheedi(moves, custody, day).map { $0.key } }

    /** Shared mark of a closed day («قفل اليوم»): its value is who closed it. */
    public static func lockKey(_ custody: Custody, _ day: Day) -> String { "lock|\(custody.code)|\(day)" }

    public static func dispenseDays(_ moves: [Movement], _ custody: Custody, _ month: YearMonth) -> [Day] {
        Array(Set(live(moves).filter { $0.custody == custody && YearMonth($0.day) == month && $0.type.isOut }.map { $0.day })).sorted()
    }

    /** [carry] as it must go up: one left by an earlier delete that did not finish is taken back when the balance changed since. */
    public static func renewCarry(_ moves: [Movement], _ carry: [Movement], at: Int64) -> [Movement] {
        carry.flatMap { c -> [Movement] in
            var n = c
            guard let old = live(moves).last(where: { $0.id == c.id || $0.id.hasPrefix("\(c.id)|") }) else { n.id = idFor(c.id, moves); return [n] }
            if old.qty == c.qty && old.at == 0 { return [] }
            n.id = idFor(c.id, moves, again: true)
            return [voidOf(old, by: c.by, at: at), n]
        }
    }

    /** What a deleted month leaves behind: one CARRY per started item, dated the first day of the next month, before anything of that day ([at] 0). */
    public static func carry(_ moves: [Movement], _ custody: Custody, _ month: YearMonth, by: String) -> [Movement] {
        let next = month.plusMonths(1).atDay(1)
        return byItem(moves, custody).sorted { $0.key < $1.key }.compactMap { key, ms in
            guard let b = balanceAt(ms, month.atEndOfMonth), let m = ms.last else { return nil }
            return Movement("carry|\(month)|\(custody.code)|\(key)", next, custody, key, m.name, m.unit, .CARRY, b, by: by, at: 0)
        }
    }

    /** «6/1 ، 4/2»; البيومين: «1/7 اسم المريض». */
    public static func parts(_ ps: [TamheediPart]) -> String {
        ps.map { p in (p.ticket.map { "\(p.qty)/\($0)" } ?? "\(p.qty)") + (p.patient.isBlankK ? "" : " \(p.patient)") }.joined(separator: " ، ")
    }
}

/** One item card for every phone, kept on the الجرد sheet. */
public enum CardShare {
    public enum Step { case PUSH, PULL, NONE }
    public static func afterRead(base: String, remoteAt: String, hasLocal: Bool) -> Step {
        if remoteAt.isEmpty { return hasLocal ? .PUSH : .NONE }
        return remoteAt != base ? .PULL : .NONE
    }
}

/** December 2026 as the paper had it: units, «م», opening balances and the month's movements, fixed ids. */
public enum StockSeed {
    public static let MONTH = YearMonth(Day.today())
    private static let D = Day.today().day
    private static let PREFIX = "seed|2612|"

    struct Row { let c: Custody, name: String, key: String, unit: String, serial: Int?, open: Int, inc: Int, days: [(Int, Int)], thu: [(Int, Int)], incDay: Int }
    private static func R(_ c: Custody, _ name: String, _ key: String, _ unit: String, _ serial: Int?, _ open: Int, _ inc: Int = 0,
                          _ days: [(Int, Int)] = [], _ thu: [(Int, Int)] = [], incDay: Int = 1) -> Row {
        Row(c: c, name: name, key: key, unit: unit, serial: serial, open: open, inc: inc, days: days, thu: thu, incDay: incDay)
    }
    private static let N = Custody.NAFAQA, K = Custody.KIDNEY
    private static let S = Stock.STRIP, AMP = "أمبول", BOT = "زجاجة", VIAL = "فيال"
    private static func x(_ name: String) -> String { Stock.itemKey("x", name) }

    private static let rows: [Row] = [
        R(N, "سيدوفاج ٨٥٠", "3470|سيدوفاج", "شريط", 1, 40, 0, [(D - 1, 3), (D, 2)], incDay: D - 1),
        R(N, "كونكور", "2786|كونكور", "شريط", 3, 30, 0, [], incDay: D - 1),
        R(N, "كليكسان ٤٠", "4605|كلكسان 40", "سرنجة", 5, 20, 100, [], incDay: D - 1),
        R(N, "يوثيروكس ١٠٠", "5098|يوثركس 100", "شريط", 7, 40, 20, [], incDay: D - 1),
        R(N, "أنسولين ٧٠/٣٠", "3208|أنسولين فيال", "فيال", 9, 60, 0, [], incDay: D - 1),
        R(N, "بروفلجان", "x|بروفلجان", "زجاجة", 11, 30, 0, [], incDay: D - 1),
        R(N, "فلاجيل", "x|فلاجيل", "زجاجة", 13, 15, 0, [], incDay: D - 1),
        R(N, "كيتولاك", "x|كيتولاك", "أمبول", 15, 5, 0, [], incDay: D - 1),
        R(N, "رينجر", "x|رينجر", "زجاجة", 17, 20, 0, [], incDay: D - 1),
        R(N, "أدرينالين", "x|أدرينالين", "أمبول", 19, 10, 0, [], incDay: D - 1),
        R(N, "ديكساميثازون", "x|ديكساميثازون", "أمبول", 21, 8, 0, [], incDay: D - 1),
        R(N, "ملح ٩٪ ٥٠٠ مل", "x|ملح ٩٪ ٥٠٠ مل", "زجاجة", 23, 30, 0, [], incDay: D - 1),
        R(N, "سبازمو", "x|سبازمو", "أمبول", 25, 7, 0, [], incDay: D - 1),
        R(K, "هيبارين", "x|هيبارين", "أمبول", 27, 100, 0, [(D - 1, 10), (D, 8)], incDay: D - 1),
        R(K, "بون كير", "885|بون كير", "شريط", 29, 20, 0, [], incDay: D - 1),
        R(K, "محلول ملح ٩٪", "x|محلول ملح ٩٪", "زجاجة", 31, 50, 0, [], incDay: D - 1),
        R(K, "إريثروبويتين", "793|إثروبيوتين", "فيال", 33, 40, 0, [], incDay: D - 1),
        R(K, "حديد", "5289|حديد أمبول", "أمبول", 35, 25, 0, [], incDay: D - 1),
    ]

    /** «م», unit and the paper's name of each item; an entry saved on the sheet takes its place. */
    public static let items: [StockItem] = rows.map { StockItem($0.key, $0.c, $0.name, $0.unit, $0.serial) }

    /** The December rows, every one with its fixed id. */
    public static func movements(by: String) -> [Movement] {
        rows.enumerated().flatMap { idx, r -> [Movement] in
            let base = "\(PREFIX)\(r.c.code)|\(r.key)|"
            func mv(_ id: String, _ day: Int, _ type: Move, _ qty: Int, _ ticket: Int? = nil, at: Int64) -> Movement {
                Movement(base + id, MONTH.atDay(day), r.c, r.key, r.name, r.unit, type, qty, ticket: ticket, by: by, at: at)
            }
            return [mv("open", 1, .OPEN, r.open, at: 0)] +
                (r.inc != 0 ? [mv("in", r.incDay, .IN, r.inc, at: 1)] : []) +
                r.days.map { mv("d\($0.0)", $0.0, .MANUAL, $0.1, at: 2) } +
                r.thu.map { mv("t10|\($0.1)", 10, .MANUAL, $0.0, $0.1, at: 1000 * Int64($0.1) + Int64(idx)) }
        }
    }

    /** Only on a sheet that answered just now and holds no movement at all, and only in December 2026. */
    public static func due(_ today: Day, refreshed: Bool, known: [Movement]) -> Bool { refreshed && known.isEmpty && YearMonth(today) == MONTH }
}
