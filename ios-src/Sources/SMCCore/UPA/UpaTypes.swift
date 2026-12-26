import Foundation

// Port of upa/Upa.kt and upa/Goods.kt (Android 1.7.4): what UPA (منظومة الشراء الموحد) is made of. No site and no screen here.

extension Custody: Codable {}

extension String {
    /** Kotlin substringBefore / substringAfter: the whole text when [s] is not in it. */
    func cut(_ s: String) -> String { range(of: s).map { String(self[..<$0.lowerBound]) } ?? self }
    func past(_ s: String) -> String { range(of: s).map { String(self[$0.upperBound...]) } ?? self }
}
extension Sequence {
    /** Kotlin groupBy: the groups stand in the order they were first met. */
    func groupedK<K: Hashable>(_ key: (Element) -> K) -> [(key: K, all: [Element])] {
        var at: [K: Int] = [:], out: [(key: K, all: [Element])] = []
        for e in self { let k = key(e); if let i = at[k] { out[i].all.append(e) } else { at[k] = out.count; out.append((k, [e])) } }
        return out
    }
    func sum(_ f: (Element) -> Int) -> Int { reduce(0) { $0 + f($1) } }
}
extension Optional where Wrapped == Day {
    /** Dates that are not known stand first, as Kotlin sorts them. */
    static func before(_ a: Day?, _ b: Day?) -> Bool { switch (a, b) { case (nil, nil): return false; case (nil, _): return true; case (_, nil): return false; case let (x?, y?): return x < y } }
}

/** المستخدم's six stores on UPA: goods arrive in the main one and move by «نقل عهدة» to the two pharmacies. */
public enum Depot: Int, Codable, CaseIterable {
    case N_MAIN = 9001, N_OUT = 9002, N_IN = 9003, K_MAIN = 9004, K_OUT = 9005, K_IN = 9006
    public var id: Int { rawValue }
    public var custody: Custody { [.N_MAIN, .N_OUT, .N_IN].contains(self) ? .NAFAQA : .KIDNEY }
    public var main: Bool { self == .N_MAIN || self == .K_MAIN }
    public var label: String {
        switch self {
        case .N_MAIN: return "النفقة الرئيسي"; case .N_OUT: return "النفقة الخارجي"; case .N_IN: return "النفقة الداخلي"
        case .K_MAIN: return "الكلى الرئيسي"; case .K_OUT: return "الكلى الخارجي"; case .K_IN: return "الكلى الداخلي"
        }
    }
    public static func of(_ c: Custody) -> [Depot] { allCases.filter { $0.custody == c } }
}

/** One batch of one item in one store. [code]: its UPA supply number, or «g» and the barcode where UPA has no number. What follows [qty] is only for an opening balance. */
public struct UpaRow: Hashable {
    public var id: Int, store: Depot, code: String, name: String, batch: String, exp: Day?, qty: Int
    public var gtin: String, made: Day?, price: Decimal?, form: String, local: Bool?
    public init(_ id: Int, _ store: Depot, _ code: String, _ name: String, _ batch: String, _ exp: Day?, _ qty: Int, gtin: String = "", made: Day? = nil, price: Decimal? = nil, form: String = "", local: Bool? = nil) {
        self.id = id; self.store = store; self.code = code; self.name = name; self.batch = batch; self.exp = exp; self.qty = qty
        self.gtin = gtin; self.made = made; self.price = price; self.form = form; self.local = local
    }
}

/** An app item and the UPA numbers it is found under. [units]: UPA counts tablets, the app counts strips. No codes = he said it is not on UPA. */
public struct UpaLink: Hashable, Codable {
    public var custody: Custody, key: String, codes: [String], units: Int
    public init(_ custody: Custody, _ key: String, _ codes: [String], _ units: Int) { self.custody = custody; self.key = key; self.codes = codes; self.units = units }
}

/** Items that share a UPA number are compared and recorded together (إزماتك ٧ و١٠). */
public struct UpaGroup: Hashable {
    public let links: [UpaLink]
    public init(_ links: [UpaLink]) { self.links = links }
    public var keys: [String] { links.map { $0.key } }
    public var codes: [String] { links.flatMap { $0.codes }.distinctK() }
    func units(_ key: String) -> Int { links.first { $0.key == key }!.units }
}

/** UPA units of one app item on one day: still due, or recorded. */
public struct Part: Hashable, Codable {
    public var day: Day, key: String, units: Int
    public init(_ day: Day, _ key: String, _ units: Int) { self.day = day; self.key = key; self.units = units }
}
public struct Recorded: Hashable, Codable {
    public var custody: Custody, day: Day, key: String, units: Int, at: Int64
    public init(_ custody: Custody, _ day: Day, _ key: String, _ units: Int, _ at: Int64) { self.custody = custody; self.day = day; self.key = key; self.units = units; self.at = at }
}

/**
 * What only he can tell of an item, in UPA's units: goods received [there] and not found here; goods still [coming] there, which may be here
 * already; what was [emptied] there as expired, and may be counted here still; [shared]: another item of the same number there has no balance
 * here, so any of it may be that one's; [typed]: «وارد» by hand that may be a part of [there] or [coming].
 */
public struct Maybe {
    public var there: [Int] = [], coming: [Int] = [], emptied = 0, shared = false, typed: [Int] = []
    public init(there: [Int] = [], coming: [Int] = [], emptied: Int = 0, shared: Bool = false, typed: [Int] = []) { self.there = there; self.coming = coming; self.emptied = emptied; self.shared = shared; self.typed = typed }
}

/** [pays]: the dispensing it takes off UPA. A correction and a «نقل عهدة» pay for none. */
public struct Take: Equatable {
    public var row: UpaRow, qty: Int, pays: [Part]
    public init(_ row: UpaRow, _ qty: Int, pays: [Part] = []) { self.row = row; self.qty = qty; self.pays = pays }
}

/** One group on both sides. [app]: the app's balance in UPA units, nil when it has no opening balance. */
public struct UpaLine: Equatable {
    public let group: UpaGroup, parts: [Part], app: Int?, rows: [UpaRow]
    public init(_ group: UpaGroup, _ parts: [Part], _ app: Int?, _ rows: [UpaRow]) { self.group = group; self.parts = parts; self.app = app; self.rows = rows }
    /** What went out and is not on UPA yet. Below zero: a recorded dispensing was cancelled, and the next one makes up for it. */
    public var due: Int { parts.sum { $0.units } }
    public var upa: Int { rows.sum { $0.qty } }
    /**
     * What stays different once what went out is recorded: above zero UPA holds more than the app, below zero less. UPA may be under it
     * already (taken off there by hand), and what came back after it was recorded is made up for by the next dispensing: neither is a difference.
     */
    public var gap: Int? { app.map { a in let d = upa - a; return d > 0 ? max(d - max(due, 0), 0) : min(d - min(due, 0), 0) } }
    public var same: Bool { (app ?? 0) == upa }
    /** What went out of a batch before it ended comes out of it still. */
    public func ended(_ today: Day) -> [Take] {
        var gone = 0
        return rows.filter { $0.qty > 0 && Upa.late($0.exp, today) }.sortedStable { Day?.before($0.exp, $1.exp) }.compactMap { r in
            let out = min(parts.filter { $0.units > 0 && !Upa.late(r.exp, $0.day) }.sum { $0.units }, due) - gone, n = min(r.qty, out)
            if n <= 0 { return nil }
            gone += n; return Take(r, n)
        }
    }
    /** What «استهلاك» may take off by itself. */
    public func good(_ today: Day) -> Int { Upa.inDate(rows, today).sum { $0.qty } + ended(today).sum { $0.qty } }
    /** The batches [n] comes out of: those first, then as Upa.take. */
    public func take(_ n: Int, _ today: Day, first: Depot? = nil) -> [Take] {
        var left = n
        let old: [Take] = ended(today).compactMap { t in let q = min(left, t.qty); if q <= 0 { return nil }; left -= q; return Take(t.row, q) }
        return old + Upa.take(rows, left, today, first: first)
    }
    /**
     * How much of [due] may still have to come off UPA, by every way to read the numbers that fits; the rest of it he took off by hand there.
     * An expired batch on UPA is counted here or not, and each part of [m] is as it looks or not. No way fits: both sides differed before.
     */
    public func left(_ today: Day, _ m: Maybe = Maybe()) -> Set<Int> {
        guard due > 0, let app = app else { return [] }
        let good = self.good(today); var over: Set<Int> = [upa - app]
        for n in [good - upa, m.emptied] + m.coming + m.typed + m.there.map({ -$0 }) { over.formUnion(over.map { $0 + n }) }
        let most = good + m.coming.reduce(0, +)
        over = over.filter { $0 >= 0 && $0 <= most } // nobody gives out more than there is
        if m.shared { let top = min(due, over.max() ?? -1); return top < 0 ? [] : Set(0...top) }
        return over.filter { $0 <= due }
    }
    /** All that is due was taken off on the site by hand. */
    public func already(_ today: Day, _ m: Maybe = Maybe()) -> Bool { left(today, m) == [0] }
    /** It may have been, and it may not: his to say. */
    public func unclear(_ today: Day, _ m: Maybe = Maybe()) -> Bool { let l = left(today, m); return l.contains(0) && l.count > 1 }
    /**
     * What to take off for [due]. An executed «استهلاك» has no undo, so it is the least that may be [left], never more than UPA has in date,
     * and never what would leave UPA under the app. With an old difference it is all of [due], if UPA holds that much over in date.
     */
    public func suggest(_ today: Day, _ m: Maybe = Maybe()) -> Int {
        let good = self.good(today)
        let least = left(today, m).min() ?? (app == nil || (!m.shared && good - app! - m.there.reduce(0, +) > due) ? due : 0)
        return max(min(least, good, app.map { upa - $0 } ?? least), 0)
    }
    /**
     * «ظبط العهدة دلوقتي»: all that UPA holds over the app, whatever went out and when; only what went out while goods received there are not
     * found here, for the rest may be they. An expired batch he no longer has is not taken out of the good ones. A balance below zero is a
     * mistake here, and says nothing of UPA's. Nothing comes off a number that is another item's too while that one has no balance here.
     */
    public func over(_ today: Day, _ m: Maybe = Maybe()) -> Int {
        let s = suggest(today, m)
        guard let app = app, app >= 0, m.there.isEmpty, !m.shared else { return s }
        return max(s, min(good(today) - app, good(today)))
    }
    /** Of [gap], what «استهلاك» may take off: an expired batch he no longer has is not paid for out of the good ones. */
    public func extra(_ today: Day) -> Int { max(min(gap ?? 0, over(today) - max(due, 0)), 0) }
}

/** What a row says after a request: exactly the sent quantity less, unchanged, or something else that only he can tell. */
public enum Sent: String, Codable { case DONE, NOT_DONE, UNSURE }
public enum UpaKind: String, Codable { case USE, MOVE, OPEN, IN }

/** [pays]: what is recorded once it is DONE, as he was shown it, since the movements may change before that is known. */
public struct SentLine: Equatable, Codable {
    public var row: Int, uuid: String, code: String, name: String, batch: String, qty: Int, before: Int, result: Sent?, pays: [Part]?
    public init(_ row: Int, _ uuid: String, _ code: String, _ name: String, _ batch: String, _ qty: Int, _ before: Int, result: Sent? = nil, pays: [Part]? = nil) {
        self.row = row; self.uuid = uuid; self.code = code; self.name = name; self.batch = batch; self.qty = qty; self.before = before; self.result = result; self.pays = pays
    }
}
/**
 * One «استهلاك», «نقل عهدة», «رصيد افتتاحي» or received [permit] of one store. [days]: «مدة الإستهلاك باليوم»; [at]: when it left the phone.
 * An opening balance has no row yet: SentLine.row is the store's last one before it.
 */
public struct UpaRequest: Equatable, Codable {
    public var kind: UpaKind, custody: Custody, store: Depot, to: Depot?, note: String, days: Int, at: Int64, lines: [SentLine], permit: Int
    public init(_ kind: UpaKind, _ custody: Custody, _ store: Depot, _ to: Depot?, _ note: String, _ days: Int, _ at: Int64, _ lines: [SentLine], permit: Int = 0) {
        self.kind = kind; self.custody = custody; self.store = store; self.to = to; self.note = note; self.days = days; self.at = at; self.lines = lines; self.permit = permit
    }
    func with(_ lines: [SentLine]) -> UpaRequest { var q = self; q.lines = lines; return q }
}

/** Why a line of a received permit waits for his word instead of coming in by itself. */
public enum Ask { case LINK, STRIPS, WHICH, TYPED, START, OLD }
/** One line of a received permit. [moves]: what it adds, or could; [typed]: «وارد» or a count of the item that may be the same goods. Neither [moves] nor [ask]: it is here. */
public struct Arrival: Equatable {
    public let item: UpaItem, moves: [Movement], ask: Ask?, typed: [Movement]
    public init(_ item: UpaItem, _ moves: [Movement] = [], _ ask: Ask? = nil, _ typed: [Movement] = []) { self.item = item; self.moves = moves; self.ask = ask; self.typed = typed }
}
public typealias Goodies = (permit: Permit, items: [UpaItem])
public typealias Asked = (permit: Permit, lines: [Arrival])
public typealias Twin = (own: [Movement], hand: [Movement])

/** One look at the received permits: the «وارد» that comes in by itself, what waits for his word, and the permits nothing is left of. */
public struct Look { public let adds: [Movement], asks: [Asked], closed: [Int] }
/** The card with the permits' prices. [changed]: rows with a new price; [far]: rows whose price would jump, left as they were. */
public struct Prices { public let card: [CardEntry], changed: [CardEntry], far: [(was: CardEntry, now: CardEntry)] }
/** What UPA holds less of an item. [coming]: it arrives there with its permit; [maybe]: permits that may hold it too; [rest]: what an opening balance is for; [gone]: expired, taken off UPA and counted here still. */
public struct Lack: Equatable {
    public let coming: [Delivery], maybe: [Delivery], rest: Int, gone: Int
    public var comes: Bool { rest == 0 && gone == 0 }
}
/** Both sides of a custody. [off]: linked items that differ; [loose]: goods on UPA that no item here is linked to; [alone]: balances here that are linked to nothing there; [owed]: equal, but what went out has no mark yet. */
public struct Review {
    public let same: [UpaLine], off: [UpaLine], loose: [[UpaRow]], alone: [(key: String, qty: Int)], owed: [UpaLine]
    public var differs: Int { off.count + loose.count + alone.count }
}
/** One item of an opening balance, as the site's form asks for it. */
public struct Opening: Equatable {
    public var name: String, code: String, qty: Int, gtin: String, batch: String, made: Day?, exp: Day?, price: String, form: String, origin: String
    public init(name: String, code: String, qty: Int, gtin: String, batch: String, made: Day?, exp: Day?, price: String, form: String, origin: String) {
        self.name = name; self.code = code; self.qty = qty; self.gtin = gtin; self.batch = batch; self.made = made; self.exp = exp; self.price = price; self.form = form; self.origin = origin
    }
    public var missing: [String] {
        [("الباركود", gtin.isEmpty), ("التشغيلة", batch.isEmpty), ("تاريخ الإنتاج", made == nil), ("تاريخ الانتهاء", exp == nil), ("السعر", price.isEmpty), ("الشكل الصيدلي", form.isEmpty), ("المنشأ", origin.isEmpty)].filter { $0.1 }.map { $0.0 }
    }
}
public struct UpaStart: Equatable { public let day: Day, equal: Int, of: Int; public init(_ day: Day, _ equal: Int, _ of: Int) { self.day = day; self.equal = equal; self.of = of } }

/** The four numbers behind the order page's own two refusals: this store's quarter and stock, then its parent authority's. */
public struct Need: Equatable {
    public let need: Int, held: Int, parentNeed: Int, parentHeld: Int
    public init(_ need: Int, _ held: Int, _ parentNeed: Int, _ parentHeld: Int) { self.need = need; self.held = held; self.parentNeed = parentNeed; self.parentHeld = parentHeld }
    public func refuses(_ qty: Int) -> String? {
        func left(_ a: Int, _ b: Int) -> Int { a == 0 && b == 0 ? Int.max : max(a - b, 0) }
        if qty > left(need, held) { return "الحد الأقصى لطلب الصنف ده \(left(need, held))" }
        return qty > left(parentNeed, parentHeld) ? "الجهة الأعلى عندها رصيد؛ UPA بيطلب «تدوير المخزون» منها" : nil
    }
}

/** «إذن تسليم» or [sarf], «تحويل صرف»: goods he brings from the directorate. [request]: the order it answers. [owner], [entity]: what the site sends back when it is received. */
public struct Permit: Hashable {
    public var id: Int, day: Day, status: String, vendor: String, request: Int, owner: Int, entity: String, sarf: Bool
    public init(_ id: Int, _ day: Day, _ status: String, _ vendor: String, _ request: Int, owner: Int = 0, entity: String = "", sarf: Bool = false) {
        self.id = id; self.day = day; self.status = status; self.vendor = vendor; self.request = request; self.owner = owner; self.entity = entity; self.sarf = sarf
    }
    public var coming: Bool { status == "جديد" }
    public var arrived: Bool { status.contains("ستلام") }
    public var checked: Bool { status.contains("فحص") }
}
/**
 * One line of a permit or of an order. [got]: what went into the store, on the day [on]; nothing before that, or when it was refused.
 * [since]: the company delivered it. [price]: of one UPA unit after the fee, as on the priced note.
 */
public struct UpaItem: Hashable {
    public var id: Int, code: String, name: String, qty: Int, batch: String, exp: Day?
    public var got: Int, gtin: String, price: Decimal?, bonus: Int, since: Day?, on: Day?, made: Day?, local: Bool?
    public init(_ id: Int, _ code: String, _ name: String, _ qty: Int, _ batch: String, _ exp: Day?, got: Int = 0, gtin: String = "", price: Decimal? = nil, bonus: Int = 0, since: Day? = nil, on: Day? = nil, made: Day? = nil, local: Bool? = nil) {
        self.id = id; self.code = code; self.name = name; self.qty = qty; self.batch = batch; self.exp = exp; self.got = got; self.gtin = gtin
        self.price = price; self.bonus = bonus; self.since = since; self.on = on; self.made = made; self.local = local
    }
}
/** What a permit brings of one item, in UPA units. [here]: it is in the app already as «وارد»; [on]: the day UPA received it. */
public struct Delivery: Equatable {
    public var permit: Permit, qty: Int, here: Bool, on: Day?
    public init(_ permit: Permit, _ qty: Int, _ here: Bool, _ on: Day? = nil) { self.permit = permit; self.qty = qty; self.here = here; self.on = on }
}
/** An item as the order page offers it. [box]: it is asked for in multiples of this; [coming]: «تحت التنفيذ». */
public struct Offer: Equatable { public let code: String, name: String, box: Int, coming: Int, need: Need, visible: Bool }
/** One fund of a store and the draft order open on it ([id] nil = none). [open] false: «مطابقة المخزن» of the month is missing. */
public struct Basket: Equatable { public let id: Int?, fund: Int, name: String, open: Bool }

/** A list of the site, [size] rows at a time, until its end or until a page is [enough]. nil = a page could not be read. */
public func whole<T>(_ size: Int, enough: ([T]) -> Bool, page: (Int) async -> ([T], Int)?) async -> [T]? {
    var all: [T] = []
    while true {
        guard let (few, length) = await page(all.count) else { return nil }
        all += few
        if few.count < size || all.count == length || enough(few) { return all }
    }
}

// MARK: reading the site's answers

struct Unreadable: Error {}
extension J {
    /** Every element of a list through [read]. nil = one of them could not be read: a list is never shown with a hole in it. */
    func all<T>(_ read: (J) throws -> T) -> [T]? {
        if self == .null { return [] }
        guard case let .arr(xs) = self else { return nil }
        return try? xs.map { x in if !x.isObj { throw Unreadable() }; return try read(x) }
    }
    func s(_ k: String) -> String { self[k].str.trimmedK }
    func n(_ k: String) -> Int { Double(s(k)).map { abs($0) < 9e15 ? Int($0) : 0 } ?? 0 }
    /** A number that must be there. */
    func must(_ k: String) throws -> Int { guard let d = Double(s(k)), abs(d) < 9e15 else { throw Unreadable() }; return Int(d) }
    /** UPA's dates carry a time of midnight UTC; the day is what is written. */
    func day(_ k: String) throws -> Day? {
        let t = String(s(k).prefix(10)); if t.isEmpty { return nil }
        guard let d = Day.parse(t) else { throw Unreadable() }
        return d
    }
    /** The production date; some rows say the year 0005. */
    func made() throws -> Day? { try day("mandate").flatMap { $0.year > 2000 ? $0 : nil } }
    func local() -> Bool? { switch s("is_local") { case "1", "true": return true; case "0", "false": return false; default: return nil } }
    func money(_ k: String) -> Decimal? { Decimal(exact: s(k)) }
}

public enum Goods {
    private static let SARF = 16
    public static func permits(_ data: J) -> [Permit]? {
        data.all { o in
            guard let day = try o.day("create_date") else { throw Unreadable() }
            return Permit(try o.must("id"), day, o.s("requeststatus"), o.s("vendor_name").ifEmptyK(o.s("src_entity").cut("/")), o.n("talabemdad"), owner: o.n("owner_entity_id"), entity: o.s("entity_name"), sarf: o.n("request_type") == SARF)
        }
    }
    public static func items(_ data: J) -> [UpaItem]? {
        data.all { o in
            let on = try o.day("acceptance_date")
            return UpaItem(try o.must("id"), String(try o.must("sales_item_id")), o.s("item_name").ifEmptyK(o.s("name")), o.n("qty"), o.s("batchnumber"), try o.day("expdate"),
                           got: on == nil ? 0 : o.n("exec_qty"), gtin: o.s("gtin"), price: o.n("request_type") == SARF ? nil : o.money("item_final_price_no_tax"), // a transfer has the whole line's there
                           bonus: o.n("bonus"), since: try o.day("deleviery_date"), on: on, made: try o.made(), local: o.local())
        }
    }
    private static func gens(_ data: J) -> [(product: J, code: String, name: String)] {
        (data.all { $0 } ?? []).compactMap { o in let g = o["gen"]; return g.isObj ? (o, String(g.n("id")), g.s("name")) : nil }
    }
    /** The supply item [code] is in the answer of a product search, with its name: [code] itself, or the one its product belongs to. */
    public static func family(_ data: J, _ code: String) -> (code: String, name: String)? {
        let all = gens(data); return (all.first { $0.code == code } ?? all.first { String($0.product.n("id")) == code }).map { ($0.code, $0.name) }
    }
    /** The supply items in the answer of a product search: number to name. */
    public static func families(_ data: J) -> [(code: String, name: String)] { gens(data).map { ($0.code, $0.name) }.distinctBy { $0.0 } }
    /** The boxes sold under [supply]: barcode to a name for him. */
    public static func packs(_ data: J, _ supply: String) -> [(gtin: String, name: String)] {
        gens(data).filter { $0.code == supply && !$0.product.s("gtin").isEmpty }
            .map { ($0.product.s("gtin"), [$0.product.s("manualtradenameen"), $0.product.s("vendor")].filter { !$0.isEmpty }.joined(separator: " · ")) }.distinctBy { $0.0 }
    }
    /** Whether the draft [b] is still in the basket. nil = not known: [list] was not read, or is another account's and has no such fund. */
    public static func still(_ list: [Basket]?, _ b: Basket) -> Bool? { list.flatMap { l in l.contains { $0.fund == b.fund } ? l.contains { $0.id == b.id } : nil } }
    public static func offers(_ data: J) -> [Offer]? {
        data.all { o in
            let n = o["need_info"] // no numbers = no limit of its own
            return Offer(code: String(try o.must("id")), name: o.s("name"), box: max(o.n("request_unit"), 1), coming: o.n("under_exec"), need: Need(n.n("quarter_need"), n.n("inv_qty"), n.n("estlam_parent"), n.n("inv_parent")), visible: n.s("visable") != "false")
        }
    }
    static func file(_ category: Int) -> J { .obj([("is+form+file", .bool(true)), ("id", .null), ("category", .num(Double(category))), ("files", .null), ("op", .num(0))]) }
    /** The order as the site's own form sends it: «عام (الكل)», «إمداد», and no attached file. */
    public static func order(_ id: Int, _ note: String) -> J { .obj([("request_id", J(id)), ("note", .str(note)), ("tag", J(1)), ("sub_type", J(1)), ("ref_doc_id", file(1))]) }
    public static func baskets(_ data: J) -> [Basket]? { data.all { o in Basket(id: o.n("id") > 0 ? o.n("id") : nil, fund: try o.must("fin_id"), name: o.s("fin_acnt_name"), open: o.s("can_request") == "true") } }
}
extension J { public init(_ n: Int) { self = .num(Double(n)) } }
