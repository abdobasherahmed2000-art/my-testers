import Foundation

/** What the priced notes are matched by (Android PriceNote.kt); the iPhone does not read the notes themselves. */
enum PriceNote {
    private static let prefix = Rx(#"^[^A-Za-z0-9_]*([A-Za-z]?\d{1,3}\s*/\s*)?"#), other = Rx("[^a-z0-9.]+"), dots = Rx(#"(?<!\d)\.|\.(?!\d)"#), ws = Rx(#"\s+"#)
    static func key(_ generic: String) -> String { ws.replace(dots.replace(other.replace(prefix.replace(generic.lowercased(), "").cut("(upa"), " "), " ").trimmedK, " ") }
    /** Strength numbers must match exactly; the words may differ a little. */
    static func sameItem(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let ta = Set(a.split(separator: " ")), tb = Set(b.split(separator: " "))
        func strong(_ t: Substring) -> Bool { t.contains { $0.isDigitK } }
        if ta.filter(strong) != tb.filter(strong) { return false }
        let wa = ta.filter { !strong($0) }, wb = tb.filter { !strong($0) }
        if wa.isEmpty || wb.isEmpty { return false }
        return 2.0 * Double(wa.intersection(wb).count) / Double(wa.count + wb.count) >= 0.85
    }
    static func packPrice(_ unitAfterFee: Decimal, _ units: Int) -> Decimal { (unitAfterFee * Decimal(units) * CardEntry.VAT).halfUp(4) }
}

/** منظومة الشراء الموحد: what the app dispensed is taken off UPA once, so both balances stay the same. Rules only: no site, no screen. */
public enum Upa {
    static func groups(_ links: [UpaLink]) -> [UpaGroup] {
        var out: [[UpaLink]] = []
        for l in links where !l.codes.isEmpty {
            func same(_ g: [UpaLink]) -> Bool { g.contains { x in x.codes.contains { l.codes.contains($0) } } }
            let joined = out.filter(same).flatMap { $0 }
            out = out.filter { !same($0) } + [joined + [l]]
        }
        return out.map { UpaGroup($0) }
    }

    /** Every linked item of [custody] on both sides at the end of [to], with what went out since [from] (nil = no first day yet) and is not on UPA. */
    public static func lines(_ moves: [Movement], _ recorded: [Recorded], _ links: [UpaLink], _ rows: [UpaRow], _ custody: Custody, _ from: Day?, _ to: Day) -> [UpaLine] {
        let byKey = Dictionary(grouping: Stock.live(moves).filter { $0.custody == custody }) { $0.key }
        func inRange(_ d: Day) -> Bool { from.map { d >= $0 && d <= to } ?? false }
        let done = Dictionary(grouping: recorded.filter { $0.custody == custody && inRange($0.day) }) { $0.key }
        let kept = carried(moves, custody) // before that day nothing «came back»
        return groups(links.filter { $0.custody == custody }).map { g in
            let parts: [Part] = g.links.flatMap { l -> [Part] in
                let out = Dictionary(grouping: (byKey[l.key] ?? []).filter { $0.type.isOut && inRange($0.day) }) { $0.day }.mapValues { $0.sum { $0.qty } * l.units }
                let on = Dictionary(grouping: done[l.key] ?? []) { $0.day }.mapValues { $0.sum { $0.units } }
                return Set(out.keys).union(on.keys).map { day in
                    let n = (out[day] ?? 0) - (on[day] ?? 0)
                    return Part(day, l.key, kept != nil && day < kept! ? max(n, 0) : n)
                }
            }.filter { $0.units != 0 }.sortedStable { ($0.day, $0.key) < ($1.day, $1.key) }
            let left = g.links.compactMap { l in Stock.balanceAt(byKey[l.key] ?? [], to).map { $0 * l.units } }
            let codes = g.codes
            return UpaLine(g, parts, left.isEmpty ? nil : left.reduce(0, +), rows.filter { $0.store.custody == custody && codes.contains($0.code) })
        }
    }

    /** «مسح شهر قديم» leaves the month's balance on the first day after it: of what was before that day the app knows nothing else. */
    public static func carried(_ moves: [Movement], _ c: Custody) -> Day? { Stock.live(moves).filter { $0.custody == c && $0.type == .CARRY }.map { $0.day }.max() }

    /** «12/2026» is written there as 1/12/2026, and goods are good to the end of the month on their box. */
    public static func late(_ exp: Day?, _ today: Day) -> Bool { exp.map { today >= ($0.day == 1 ? $0.plusMonths(1) : $0.plusDays(1)) } ?? false }
    public static func inDate(_ rows: [UpaRow], _ today: Day) -> [UpaRow] { rows.filter { $0.qty > 0 && !late($0.exp, today) } }

    /** The batches [qty] comes out of: [first] if he chose one, the pharmacies before the main store, the nearest expiry first, never an expired one. */
    public static func take(_ rows: [UpaRow], _ qty: Int, _ today: Day, first: Depot? = nil) -> [Take] {
        var left = qty; let far = Day(9999, 12, 31)!
        func rank(_ r: UpaRow) -> (Int, Int, Day, Int) { (first != nil && r.store != first ? 1 : 0, r.store.main ? 1 : 0, r.exp ?? far, r.id) }
        return inDate(rows, today).sortedStable { rank($0) < rank($1) }.compactMap { r in
            let n = min(left, r.qty); if n <= 0 { return nil }
            left -= n; return Take(r, n)
        }
    }

    /** The days that [units] taken off UPA pay for, oldest first; what is over [parts] is a correction and belongs to no day. */
    public static func settle(_ parts: [Part], _ units: Int) -> [Part] {
        if units <= 0 { return [] }
        var left = units - parts.filter { $0.units < 0 }.sum { $0.units }
        return parts.sortedStable { $0.day < $1.day }.compactMap { p in
            if p.units < 0 { return p }
            let n = min(left, p.units); if n <= 0 { return nil }
            left -= n; return Part(p.day, p.key, n)
        }
    }

    /** [takes] of one item, each with what it pays for. */
    public static func pay(_ parts: [Part], _ takes: [Take]) -> [Take] {
        var open = parts
        return takes.map { t in
            let paid = settle(open, t.qty)
            open = open.map { p in Part(p.day, p.key, p.units - paid.filter { $0.day == p.day && $0.key == p.key }.sum { $0.units }) }.filter { $0.units != 0 }
            return Take(t.row, t.qty, pays: paid)
        }
    }

    /**
     * Items of [qs] whose side here turned against them since he read the quantities ([was]): the balance rose, or less of it is due. What
     * comes off UPA has no undo. What went out since is for the next time.
     */
    public static func stale(_ qs: [UpaRequest], _ was: [UpaLine], _ now: [UpaLine]) -> [UpaGroup] {
        let codes = Set(qs.flatMap { $0.lines }.map { $0.code })
        return was.filter { l in
            guard l.group.codes.contains(where: codes.contains) else { return false }
            guard let n = now.first(where: { $0.group == l.group }) else { return true }
            if n.due < l.due { return true }
            guard let a = l.app, let b = n.app else { return n.app != l.app }
            return b > a
        }.map { $0.group }
    }

    /** What came back after it was recorded, with what went out in its place: as much of the one as of the other, the oldest first. */
    public static func net(_ parts: [Part]) -> [Part] {
        let credit = parts.filter { $0.units < 0 }.map { Part($0.day, $0.key, -$0.units) }, out = parts.filter { $0.units >= 0 }
        let n = min(credit.sum { $0.units }, out.sum { $0.units })
        return settle(credit, n).map { Part($0.day, $0.key, -$0.units) } + settle(out, n)
    }

    /** [after] nil: the row left the list, which it does at zero. */
    public static func check(_ before: Int, _ qty: Int, _ after: Int?) -> Sent { (after ?? 0) == before - qty ? .DONE : after == before ? .NOT_DONE : .UNSURE }

    /** [q] with what each of its lines did, seen from the store's [rows] read again after it. */
    public static func outcome(_ q: UpaRequest, _ rows: [UpaRow]) -> UpaRequest {
        q.with(q.lines.map { l in
            var x = l
            if q.kind == .OPEN { let new = made(q, l, rows); x.result = new.isEmpty ? .NOT_DONE : new.sum { $0.qty } == l.qty ? .DONE : .UNSURE }
            else { x.result = check(l.before, l.qty, rows.first { $0.id == l.row }?.qty) }
            return x
        })
    }
    /** The rows that the line [l] of an opening balance made: newer than all that was there, of its batch, and no other line's item. */
    private static func made(_ q: UpaRequest, _ l: SentLine, _ rows: [UpaRow]) -> [UpaRow] {
        rows.filter { r in r.id > l.row && r.batch == l.batch && (r.code == l.code || !q.lines.contains { $0.code == r.code }) }
    }
    /** The numbers UPA filed the opening balance [q] under, each with the supply item it was asked for: it takes the product's own. */
    public static func filed(_ q: UpaRequest, _ rows: [UpaRow]) -> [String: String] {
        var out: [String: String] = [:]
        for l in q.lines where l.result == .DONE { for r in made(q, l, rows) where r.code != l.code { out[r.code] = l.code } }
        return out
    }
    /** What to mark as recorded after [q]: what the lines that went down on UPA pay for. */
    public static func settled(_ q: UpaRequest) -> [Recorded] { q.lines.filter { $0.result == .DONE }.flatMap { $0.pays ?? [] }.map { Recorded(q.custody, $0.day, $0.key, $0.units, q.at) } }

    /** The days with dispensing that UPA does not have yet. */
    public static func waiting(_ lines: [UpaLine]) -> [Day] { Set(lines.filter { $0.due > 0 }.flatMap { $0.parts }.map { $0.day }).sorted() }
    /** UPA's balance is already past the last recorded day, so nothing is compared at an earlier one. */
    public static func until(_ day: Day, _ recorded: [Recorded], _ c: Custody) -> Day { max(day, recorded.filter { $0.custody == c }.map { $0.day }.max() ?? day) }

    /**
     * What [permits] bring of [g], and whether the app has it as «وارد» already: recorded from the permit itself, or typed by hand. A typed
     * one is known by its quantity: it answers one permit, the last one before it, and of the same day the one that is further on. One that
     * is not received yet may be written on UPA some days after he typed its goods.
     */
    public static func deliveries(_ moves: [Movement], _ c: Custody, _ g: UpaGroup, _ permits: [Goodies]) -> [Delivery] {
        let ins = Stock.live(moves).filter { $0.custody == c && $0.type == .IN && g.keys.contains($0.key) }
        func units(_ m: Movement) -> Int { m.qty * g.units(m.key) }
        let brings: [Delivery] = permits.sortedStable { $0.permit.day < $1.permit.day }.map { p, xs in
            let own = xs.filter { g.codes.contains($0.code) }
            return Delivery(p, own.sum { $0.on == nil ? $0.qty : $0.got }, false, own.compactMap { $0.on }.max())
        }.filter { $0.qty > 0 }
        var here: [Permit: Int] = [:]
        for b in brings { let ms = ins.filter { $0.id.hasPrefix("\(FROM)\(b.permit.id)|") }; if !ms.isEmpty { here[b.permit] = ms.sum(units) } }
        func rank(_ p: Permit, _ m: Movement) -> (Int, Int, Int, Int) { (p.day <= m.day ? 1 : 0, -abs(p.day.daysUntil(m.day)), p.checked ? 1 : 0, p.arrived ? 1 : 0) }
        for m in ins.filter({ !$0.id.hasPrefix(FROM) }).sortedStable(by: { $0.day < $1.day }) {
            let fit = brings.filter { here[$0.permit] == nil && $0.qty == units(m) && ($0.permit.day <= m.day || (!$0.permit.checked && $0.permit.day.minusDays(NEAR) <= m.day)) }.map { $0.permit }
            if let p = fit.max(by: { rank($0, m) < rank($1, m) }) { here[p] = units(m) }
        }
        return brings.map { d in here[d.permit].map { Delivery(d.permit, $0, true, d.on) } ?? d }
    }

    /** Goods of [l] that UPA received since its balance here was last written by hand, and that are not «وارد» here as far as it can tell, nor by his word ([told]). */
    public static func unseen(_ l: UpaLine, _ moves: [Movement], _ c: Custody, _ permits: [Goodies], _ told: Set<String>) -> [Delivery] {
        let written = Stock.live(moves).filter { $0.custody == c && l.group.keys.contains($0.key) && WRITTEN.contains($0.type) }.groupedK { $0.key }.map { $0.all.map { $0.day }.max()! }.min()
        return deliveries(moves, c, l.group, permits.map { p, xs in (p, xs.filter { !told.contains(here($0.id)) }) })
            .filter { $0.permit.checked && !$0.here && ($0.on == nil || written == nil || $0.on! >= written!) }
    }

    /** The first day that leaves the most items equal once everything since is recorded. Of equal days the latest: nothing comes off twice. */
    public static func suggestStart(_ moves: [Movement], _ links: [UpaLink], _ rows: [UpaRow], _ custody: Custody, _ today: Day) -> UpaStart {
        let first = min(Stock.live(moves).filter { $0.custody == custody && $0.type.isOut }.map { $0.day }.min() ?? today, today)
        let all = lines(moves, [], links, rows, custody, first, today)
        // nothing went out yet today: tomorrow would leave out what still goes out today
        var day = all.contains { $0.parts.contains { $0.day == today } } ? today.plusDays(1) : today
        let used = all.filter { $0.app != nil && ($0.app != 0 || $0.upa != 0 || !$0.parts.isEmpty) }
        var best = (day, -1)
        while day >= first {
            let n = used.filter { l in l.upa - l.parts.filter { $0.day >= day }.sum { $0.units } == l.app }.count
            if n > best.1 { best = (day, n) }
            day = day.minusDays(1)
        }
        return UpaStart(best.0, best.1, used.count)
    }

    /** What covers [wanted] days at the pace of the last [days], less what is here and what is on its way, in whole boxes of [box]. */
    public static func toOrder(used: Int, days: Int, wanted: Int, balance: Int, coming: Int, box: Int) -> Int {
        func up(_ a: Int, _ b: Int) -> Int { (a + b - 1) / b }
        let need = up(used * wanted, max(days, 1)) - max(balance, 0) - coming
        return used <= 0 || need <= 0 ? 0 : up(need, max(box, 1)) * max(box, 1)
    }

    // MARK: one item, many numbers
    private static func medicine(_ name: String) -> String { PriceNote.key(name.cut(" - [")) }

    /** The app's items that UPA's supply item [name] may be, each with all its strips (إزماتك ٧ و١٠). [keys]: the custody's items. */
    public static func fits(_ name: String, _ links: [UpaLink], _ names: [String: String], _ card: [CardEntry], _ keys: Set<String>) -> [Set<String>] {
        let key = PriceNote.key(name)
        let own = Set(card.filter { !$0.linkKey.isEmpty && PriceNote.sameItem($0.linkKey, key) }.map { Stock.itemKey($0.code, $0.name) }).intersection(keys)
        if !own.isEmpty { return [own] }
        return groups(links).filter { g in g.codes.contains { c in names[c].map { PriceNote.sameItem(medicine($0), medicine(name)) } ?? false } }.map { Set($0.keys) }
    }
    /** UPA units in one app unit of a new link. */
    public static func pack(_ c: Custody, _ key: String, _ card: [CardEntry]) -> Int { card.first { Stock.itemKey($0.code, $0.name) == key }.map { Stock.unitsPerPack(c, $0.code, $0.unitsPerStrip) } ?? 1 }

    /** The links that [code] makes by itself: the one item it fits. Empty = his to say, also when he said before that it is not that item ([apart]) or that the item is not on UPA. */
    public static func adopt(_ c: Custody, _ code: String, _ name: String, _ links: [UpaLink], _ names: [String: String], _ card: [CardEntry], _ items: [StockItem], _ apart: (UpaLink) -> Bool) -> [UpaLink] {
        let mine = links.filter { $0.custody == c }, here = items.filter { $0.custody == c }.map { $0.key }
        let all = fits(name, mine, names, card, Set(here))
        guard all.count == 1 else { return [] }
        let old = mine.filter { all[0].contains($0.key) }
        if old.contains(where: { $0.codes.isEmpty || apart($0) }) { return [] }
        // each strip in the order of the card
        let order = (card.map { Stock.itemKey($0.code, $0.name) } + here).distinctK().filter(all[0].contains)
        return order.map { key in old.first { $0.key == key }.map { UpaLink(c, key, $0.codes + [code], $0.units) } ?? UpaLink(c, key, [code], pack(c, key, card)) }
    }

    // MARK: الوارد من الأذونات
    static let FROM = "\(Move.IN.rawValue)|UPA|"
    private static func own(_ m: Movement) -> String { m.id.hasPrefix(FROM) ? m.id.past(FROM) : m.id }
    public static func permitOf(_ m: Movement) -> String { own(m).cut("|") }
    /** Goods typed by hand so many days around a permit may be its own. */
    private static let NEAR = 14
    /** What says how much of an item there is, whatever came and went before. */
    private static let WRITTEN: Set<Move> = [.OPEN, .CARRY, .COUNT]
    /** His word, kept in UpaStore.told: this line needs nothing; this movement is explained; this movement is not from that permit. */
    public static func here(_ line: Int) -> String { "L\(line)" }
    public static func explained(_ m: Movement) -> String { "M\(m.id)" }
    public static func other(_ permit: Int, _ m: Movement) -> String { "P\(permit)~\(m.id)" }

    /**
     * What a received permit adds to الجرد: every line comes in as «وارد» on the day UPA has it, once. It never comes in beside goods that
     * may be the same: typed by hand, counted on the shelf after they came, or gone with a deleted month. Those are asked about.
     */
    public static func arrivals(_ p: Permit, _ lines: [UpaItem], _ moves: [Movement], _ links: [UpaLink], _ items: [String: StockItem], _ told: Set<String>, _ c: Custody, _ by: String, _ at: Int64) -> [Arrival] {
        let ids = Set(moves.map { $0.id }), live = Stock.live(moves).filter { $0.custody == c }, kept = carried(moves, c)
        return lines.filter { $0.got > 0 }.enumerated().map { n, i in
            if ids.contains("\(FROM)\(p.id)|\(i.id)") || told.contains(here(i.id)) { return Arrival(i) }
            let on = links.filter { $0.custody == c && $0.codes.contains(i.code) }
            let adds = on.compactMap { l in items[l.key].flatMap { incoming(p.id, i.id, i.got, l, $0, i.on ?? p.day, by, at + Int64(n)) } }
            let came = i.since ?? p.day, near = p.day.minusDays(NEAR)
            let typed = live.filter { m in
                guard adds.contains(where: { $0.key == m.key }), !told.contains(explained(m)), !told.contains(other(p.id, m)) else { return false }
                if m.type == .IN { return !m.id.hasPrefix(FROM) && m.day >= near }
                return WRITTEN.contains(m.type) && (m.day >= came || (m.qty > 0 && m.day >= near)) // the goods may have been on the shelf before UPA wrote it
            }
            let ask: Ask? = on.isEmpty ? .LINK : adds.isEmpty ? .STRIPS : adds.count > 1 ? .WHICH : doubt(p, adds[0].key, typed, live, kept)
            return Arrival(i, adds, ask, typed)
        }
    }
    /** What is to be asked about goods of [p] that are the item [key]. */
    private static func doubt(_ p: Permit, _ key: String, _ typed: [Movement], _ live: [Movement], _ kept: Day?) -> Ask? {
        if let k = kept, p.day < k { return .OLD }
        // nothing counts before the first balance, so these goods and what was typed would be all the app knows of the item. A count is one
        if !live.contains(where: { $0.key == key && ($0.type == .OPEN || $0.type == .CARRY) }) && typed.allSatisfy({ $0.type == .IN }) { return .START }
        return typed.isEmpty ? nil : .TYPED
    }
    /** After Ask.WHICH: [a] is the item [key], and what else is to be asked about it. */
    public static func chosen(_ p: Permit, _ a: Arrival, _ key: String, _ moves: [Movement], _ c: Custody) -> Arrival {
        let typed = a.typed.filter { $0.key == key }
        return Arrival(a.item, a.moves.filter { $0.key == key }, doubt(p, key, typed, Stock.live(moves).filter { $0.custody == c }, carried(moves, c)), typed)
    }
    /** What is left of [came] when [hand] of it was typed already, each line under its own id. */
    public static func rest(_ came: [Movement], _ hand: Int) -> [Movement] { var left = hand; return came.compactMap { m in let t = min(left, m.qty); left -= t; var x = m; x.qty -= t; return x.qty > 0 ? x : nil } }
    /** The lines that are one question to him: of one item, with the same doubt. */
    public static func together(_ xs: [Arrival]) -> [[Arrival]] {
        struct K: Hashable { let ask: Ask?, of: [String] }
        return xs.groupedK { a in K(ask: a.ask, of: a.moves.isEmpty ? [a.item.code] : a.moves.map { $0.key }) }.map { $0.all }
    }
    /** Of the goods typed by hand, those that [came] are: of each item the one of the same quantity, or all of them when they are not more. */
    public static func covered(_ hand: [Movement], _ came: [Movement]) -> [Movement] {
        came.groupedK { $0.key }.flatMap { key, ms -> [Movement] in
            let own = hand.filter { $0.key == key }, n = ms.sum { $0.qty }
            if let one = own.first(where: { $0.qty == n }) { return [one] }
            return own.sum { $0.qty } <= n ? own : []
        }
    }
    /**
     * «وارد» of a permit that he adds, so that it counts: a count written after the goods came would take them away again, so they come in on
     * its day; an item without any first balance begins with what he counted first, or at zero the day before.
     */
    public static func entered(_ ms: [Movement], _ moves: [Movement]) -> [Movement] {
        ms.groupedK { $0.key }.flatMap { _, came -> [Movement] in
            let m = came[0], written = Stock.live(moves).filter { $0.custody == m.custody && $0.key == m.key && WRITTEN.contains($0.type) }
            let last = written.map { $0.day }.max()
            let own = came.map { x -> Movement in var y = x; if let d = last { y.day = max(d, x.day) }; return y }
            if written.contains(where: { $0.type != .COUNT }) { return own }
            let first = written.min { ($0.day, $0.at) < ($1.day, $1.at) }, day = first?.day ?? own.map { $0.day }.min()!.minusDays(1)
            return [Movement("\(Move.OPEN.rawValue)|UPA|\(m.custody.code)|\(m.key)|\(day)", day, m.custody, m.key, m.name, m.unit, .OPEN, first?.qty ?? 0, by: m.by)] + own
        }
    }
    /** [received] permits against الجرد. What UPA took in before [since] was typed by hand long ago. [auto] off: what is clear waits for him too. */
    public static func look(_ received: [Goodies], since: Day, auto: Bool, _ moves: [Movement], _ links: [UpaLink], _ items: [String: StockItem], _ told: Set<String>, _ c: Custody, _ by: String, _ at: Int64) -> Look {
        var adds: [Movement] = [], asks: [Asked] = [], closed: [Int] = []
        for (p, lines) in received.sortedStable(by: { $0.permit.day < $1.permit.day }) {
            let open = arrivals(p, lines.filter { $0.on == nil || $0.on! >= since }, moves, links, items, told, c, by, at + Int64(adds.count)).filter { $0.ask != nil || !$0.moves.isEmpty }
            let waits = open.filter { !($0.ask == nil && auto) }
            adds += open.filter { $0.ask == nil && auto }.flatMap { $0.moves }
            for x in together(waits) { asks.append((p, x)) }
            if waits.isEmpty && lines.contains(where: { $0.on != nil }) { closed.append(p.id) } // no day yet: UPA has not written what came
        }
        return Look(adds: adds, asks: asks, closed: closed)
    }
    /** Items with an unanswered «وارد»: their difference may be goods, so nothing is taken off UPA or added to it for them. */
    public static func held(_ asks: [Asked], _ twins: [Twin], _ links: [UpaLink], _ c: Custody) -> Set<String> {
        let codes = Set(asks.flatMap { $0.lines.map { $0.item.code } })
        return Set(links.filter { l in l.custody == c && l.codes.contains(where: codes.contains) }.map { $0.key } + twins.flatMap { $0.hand.map { $0.key } })
    }
    /** The other way round: goods a permit brought in, and what was typed by hand near it that may be the same ([covered]). */
    public static func twins(_ moves: [Movement], _ told: Set<String>) -> [Twin] {
        struct K: Hashable { let c: Custody, key: String, permit: String }
        let ins = Stock.live(moves).filter { $0.type == .IN }, hand = ins.filter { !$0.id.hasPrefix(FROM) }
        return ins.filter { $0.id.hasPrefix(FROM) }.groupedK { K(c: $0.custody, key: $0.key, permit: permitOf($0)) }.compactMap { k, ms in
            let same = covered(hand.filter { h in h.custody == k.c && h.key == k.key && abs(ms[0].day.daysUntil(h.day)) <= NEAR && !told.contains(explained(h)) && !told.contains(other(Int(k.permit) ?? 0, h)) }, ms)
            return same.isEmpty ? nil : (ms, same)
        }
    }
    /** «نفسها» about [twins]: which of the two is taken back. What was typed, unless a count since has some of it already and not the permit's: then the permit's adds it again. */
    public static func again(_ own: [Movement], _ hand: [Movement], _ moves: [Movement]) -> [Movement] {
        func left(_ gone: [Movement]) -> Int { Stock.balances(moves + gone.map { Stock.voidOf($0, by: "", at: 0) }, own[0].custody)[own[0].key] ?? 0 }
        let all = left([])
        return all != left(own) && all - left(hand) < hand.sum { $0.qty } ? own : hand
    }
    /** His word that of what was typed ([hand]) only [one] is of [permit]'s goods. */
    public static func only(_ permit: Int, _ one: Movement, _ hand: [Movement]) -> [String] { hand.map { $0.id == one.id ? explained($0) : other(permit, $0) } }
    /** What UPA holds of [l] beyond all that would be known here, were its item to begin with [came] alone: it may be on the shelf. */
    public static func beyond(_ l: UpaLine, _ came: [Movement], _ moves: [Movement]) -> Int {
        let key = came[0].key, begun = Stock.balances(moves + entered(came, moves), came[0].custody)[key] ?? 0
        return l.upa - (l.app ?? 0) - max(l.due, 0) - begun * l.group.units(key)
    }
    /** The permit's line that [m] came in for. */
    public static func lineOf(_ m: Movement) -> Int { let p = own(m).components(separatedBy: "|"); return p.count > 1 ? Int(p[1]) ?? 0 : 0 }
    /** [lines] typed as «وارد» on [day], with what a permit brought in that they may be: said to him before they are saved. */
    public static func repeated(_ moves: [Movement], _ c: Custody, _ lines: [(StockItem, Int)], _ day: Day) -> [(StockItem, [Movement])] {
        lines.compactMap { i, q in
            let new = Movement("", day, c, i.key, i.name, i.unit, .IN, q)
            return twins(moves + [new], []).first { $0.hand.contains { $0.id.isEmpty } }.map { (i, $0.own) }
        }
    }

    // MARK: الأسعار
    /** The site's number carries float noise after the five decimals the note prints. */
    private static func note(_ unit: Decimal) -> Decimal { unit.halfUp(5) }
    /** The card with a permit's price: [unit] is one UPA unit after the fee. Every strip of the same supply item follows; an older permit changes nothing. */
    public static func priced(_ card: [CardEntry], _ keys: Set<String>, _ unit: Decimal, _ day: Day) -> [CardEntry] {
        let names = Set(card.filter { keys.contains(Stock.itemKey($0.code, $0.name)) }.map { $0.linkKey }.filter { !$0.isEmpty })
        return card.map { e in
            if unit <= 0 || e.priceDate > "\(day)" || (!keys.contains(Stock.itemKey(e.code, e.name)) && !names.contains(e.linkKey)) { return e }
            var x = e; x.packPrice = PriceNote.packPrice(note(unit), e.unitsPerStrip); x.priceDate = "\(day)"; return x
        }
    }
    /** The prices of what the permits brought since [since], the oldest permit first. */
    public static func prices(_ card: [CardEntry], _ links: [UpaLink], _ received: [Goodies], _ since: Day, _ c: Custody) -> Prices {
        var now = card, jumps: [(was: CardEntry, now: CardEntry)] = []
        for (p, lines) in received.sortedStable(by: { $0.permit.day < $1.permit.day }) { for i in lines {
            guard let price = i.price, i.got > 0, let on = i.on, on >= since else { continue }
            let next = priced(now, Set(links.filter { $0.custody == c && $0.codes.contains(i.code) }.map { $0.key }), price, p.day)
            now = zip(now, next).map { a, b in
                if !far(a, b) { return b }
                if !jumps.contains(where: { $0.was == a && $0.now == b }) { jumps.append((a, b)) }
                return a
            }
        } }
        return Prices(card: now, changed: zip(card, now).filter { $0.0.packPrice != $0.1.packPrice }.map { $0.1 }, far: jumps)
    }
    /** The price moved by more than half: counted in boxes there, or another item, so nobody's card changes without him. */
    public static func far(_ a: CardEntry, _ b: CardEntry) -> Bool {
        guard let x = a.packPrice, x > 0, let y = b.packPrice else { return false }
        let half = Decimal(3) / Decimal(2); return y > x * half || x > y * half
    }

    // MARK: ظبط العهدة
    /** What makes UPA equal to the app now, the nearest expiry first. [hold]: items that wait for his word are left out; [units]: how much of each. */
    public static func match(_ lines: [UpaLine], _ hold: Set<String>, _ today: Day, units: ((UpaLine) -> Int)? = nil) -> [Take] {
        lines.filter { l in !l.group.keys.contains(where: hold.contains) }.flatMap { pay($0.parts, $0.take(units?($0) ?? $0.over(today), today)) }
    }
    /** «المنصرف بالأيام»: what to take off for the days up to [l]'s. [now]: the item today, since goods that came in after that day hide that it was taken off by hand. */
    public static func byDay(_ l: UpaLine, _ now: UpaLine?, _ today: Day, _ m: Maybe = Maybe()) -> Int { min(l.suggest(today, m), now?.suggest(today, m) ?? 0) }
    /** Both sides hold as much of it, on that day or [now], and nothing else explains that: he may have taken what is due off by hand. */
    public static func equal(_ l: UpaLine, _ now: UpaLine?, _ today: Day, _ m: Maybe) -> Bool { l.due > 0 && [l, now].compactMap { $0 }.contains { $0.already(today) && $0.already(today, m) } }

    /** What only he can tell of [l], as far as the [permits] that were read show it. [balances]: today's; [stock]: the items he keeps. */
    public static func maybe(_ l: UpaLine, _ moves: [Movement], _ c: Custody, _ permits: [Goodies], _ told: Set<String>, _ log: [UpaRequest], _ balances: [String: Int], _ stock: Set<String>) -> Maybe {
        let there = unseen(l, moves, c, permits, told), coming = deliveries(moves, c, l.group, permits).filter { !$0.permit.checked }
        let typed = Stock.live(moves).filter { m in m.custody == c && m.type == .IN && l.group.keys.contains(m.key) && !m.id.hasPrefix(FROM) }.map { ($0.day, $0.qty * l.group.units($0.key)) }
            .filter { day, q in (there + coming).contains { !$0.here && q < $0.qty && day >= $0.permit.day.minusDays(NEAR) } }.map { $0.1 }
        return Maybe(there: there.map { $0.qty }, coming: coming.map { $0.qty }, emptied: emptied(l.group, moves, c, log), shared: !unknown(l, balances, stock).isEmpty, typed: typed)
    }
    /** Items of [l] that he keeps ([stock]) and that have no balance here today, while another one of the same number has. */
    public static func unknown(_ l: UpaLine, _ balances: [String: Int], _ stock: Set<String>) -> [String] {
        l.group.keys.contains { balances[$0] != nil } ? l.group.keys.filter { balances[$0] == nil && stock.contains($0) } : []
    }
    /** Goods on their way under a number that no item of [c] is linked to: they may be those of an item that looks short. */
    public static func strange(_ permits: [Goodies], _ links: [UpaLink], _ c: Custody) -> [UpaItem] {
        let codes = Set(links.filter { $0.custody == c }.flatMap { $0.codes })
        return permits.filter { !$0.permit.checked }.flatMap { $0.items }.filter { !codes.contains($0.code) }.distinctBy { $0.code }
    }
    /** Every item that either side holds. [links]: the custody's; one without a number is his word that it is not on UPA. */
    public static func review(_ lines: [UpaLine], _ rows: [UpaRow], _ links: [UpaLink], _ balances: [String: Int]) -> Review {
        let codes = Set(links.flatMap { $0.codes }), keys = Set(links.map { $0.key }), all = lines.filter { ($0.app ?? 0) != 0 || $0.upa != 0 }
        return Review(same: all.filter { $0.same }, off: all.filter { !$0.same }, loose: rows.filter { $0.qty > 0 && !codes.contains($0.code) }.groupedK { $0.code }.map { $0.all },
                      alone: balances.filter { $0.value != 0 && !keys.contains($0.key) }.map { ($0.key, $0.value) }.sortedStable { $0.0 < $1.0 }, owed: lines.filter { $0.due > 0 && $0.same })
    }
    /** What UPA holds less of, but for the items of [hold], and how it gets there: with one of the [permits], or as an opening balance. */
    public static func lacks(_ lines: [UpaLine], _ hold: Set<String>, _ moves: [Movement], _ c: Custody, _ permits: [Goodies], _ log: [UpaRequest] = []) -> [(line: UpaLine, lack: Lack)] {
        lines.filter { l in (l.gap ?? 0) < 0 && !l.group.keys.contains(where: hold.contains) }.map { l in (l, lack(l, deliveries(moves, c, l.group, permits).filter { !$0.permit.checked }, emptied(l.group, moves, c, log))) }
    }
    /** The reason of an «استهلاك» that takes an expired batch off UPA. */
    public static let EXPIRED = "منتهي الصلاحية"
    /** How much of [g] was taken off UPA as expired since its balance here was last written by hand, that of each of its items: it is counted here still. */
    public static func emptied(_ g: UpaGroup, _ moves: [Movement], _ c: Custody, _ log: [UpaRequest]) -> Int {
        let written = Stock.live(moves).filter { $0.custody == c && g.keys.contains($0.key) && WRITTEN.contains($0.type) }.groupedK { $0.key }
            .map { $0.all.max { ($0.day, $0.at) < ($1.day, $1.at) }! }.min { ($0.day, $0.at) < ($1.day, $1.at) }
        return log.filter { q in
            guard q.kind == .USE, q.custody == c, q.note == EXPIRED else { return false }
            guard let w = written else { return true }
            let d = Day.today(Date(timeIntervalSince1970: Double(q.at) / 1000)); return d > w.day || (d == w.day && q.at > w.at)
        }.flatMap { $0.lines }.filter { $0.result == .DONE && g.codes.contains($0.code) }.sum { $0.qty }
    }
    /** [open]: what the permits not received on UPA yet bring of [l]; [emptied]: see there. */
    public static func lack(_ l: UpaLine, _ open: [Delivery], _ emptied: Int = 0) -> Lack {
        let less = -(l.gap ?? 0); var here = open.filter { $0.here }, maybe = open.filter { !$0.here }
        // more than all that is short, with what went out since, can't be in the app and missing there: then it is only a guess
        if here.sum({ $0.qty }) > less + max(l.due, 0) { maybe = here + maybe; here = [] }
        let rest = less - here.sum { $0.qty }, gone = max(min(emptied, rest), 0)
        return Lack(coming: here, maybe: maybe, rest: rest - gone, gone: gone)
    }

    // MARK: رصيد افتتاحي
    /** The quantity he had typed for an item, after what it is short of changed from [was] to [now]. */
    public static func moved(_ qty: Int, _ was: UpaLine, _ now: UpaLine) -> Int { max(qty + min(was.gap ?? 0, 0) - min(now.gap ?? 0, 0), 0) }
    /** The pharmacy an item belongs to: where most of it is, or by its place in the app: outpatient items are on the card. */
    public static func shelf(_ l: UpaLine, _ c: Custody) -> Depot {
        if let most = l.rows.filter({ !$0.store.main }).groupedK({ $0.store }).max(by: { $0.all.sum { $0.qty } < $1.all.sum { $0.qty } }) { return most.key }
        let two = Depot.of(c).filter { !$0.main }; return l.group.keys.allSatisfy { $0.hasPrefix("x|") } ? two[1] : two[0]
    }
    /** The forms of the site's list that its supply names end with. */
    public static let FORMS: Set<String> = ["Ampoule", "Tube", "Inhalation Spray", "Jar", "Cartridge", "Bottle", "Syringe", "Vial", "Orodispersible Film", "Tablet", "Vaginal Tablet", "Prefilled Pen", "Rectal Suppository", "Vaginal Ovule",
        "Capsule", "Sachet", "Patch", "3 in 1 Chamber bag", "Bag", "Bottle (ROM)", "Bottle with Rubber Cap", "Chewable Tablet", "Prefilled Syringe", "Spray", "Sublingual Tablet", "Cap/Tab", "Metered Dose Inhaler",
        "Dry Powder Inhaler", "Film Coated Tablet", "Syrup", "Oral Drops", "Oral Solution", "Extended Release Tablet"]
    private static let SIZE = Rx("\\s*\\([^)]*[0-9\\u0600-\\u06FF][^)]*\\)"), ASIDE = Rx(#"\s*\([^)]*\)"#), OR = Rx(#"\s*/\s*|\s+\+\s+|\s+with\s+"#, ignoreCase: true)
    /** The pharmaceutical form in UPA's name of a supply item, as the site's own list has it; empty when the name says none. */
    public static func form(_ name: String) -> String {
        let parts = name.cut(" - [").components(separatedBy: " - "); guard parts.count > 1 else { return "" }
        let last = parts.last!.trimmedK, bare = ASIDE.replace(last, "")
        return [SIZE.replace(last, ""), bare, OR.split(bare).first ?? ""].map { $0.trimmedK }.first { FORMS.contains($0) } ?? ""
    }
    /** The form of an opening balance, filled from what UPA has of the item already: the batch and dates of its farthest expiry when that is more than six months away, and whatever else any of its rows says. */
    public static func opening(_ name: String, _ code: String, _ supply: String, _ qty: Int, _ rows: [UpaRow], _ today: Day) -> Opening {
        let own = rows.filter { $0.code == code }.sortedStable { Day?.before($1.exp, $0.exp) }
        let far = own.first.flatMap { r in r.exp.map { $0 > today.plusMonths(6) } == true ? r : nil }
        let gtin = own.first { !$0.gtin.isEmpty }?.gtin ?? ""
        let local = own.lazy.compactMap { $0.local }.first ?? (gtin.isEmpty ? nil : gtin.hasPrefix("622")) // Egypt's barcodes
        return Opening(name: name, code: code, qty: qty, gtin: gtin, batch: far?.batch ?? "", made: far?.made, exp: far?.exp, price: own.lazy.compactMap { $0.price }.first.map { note($0).plain } ?? "",
                       form: own.first { !$0.form.isEmpty }?.form ?? form(supply), origin: local.map { $0 ? "محلي" : "مستورد" } ?? "")
    }
    /** A permit's line as one more row to take the farthest date from. */
    public static func row(_ i: UpaItem, _ s: Depot) -> UpaRow { UpaRow(i.id, s, i.code, i.name, i.batch, i.exp, i.qty, gtin: i.gtin, made: i.made, price: i.price, local: i.local) }

    private static let digits = Rx(#"\d+"#)
    /** A date as the box has it: a month alone is its first day, or with [end] its last. */
    public static func date(_ text: String, end: Bool) -> Day? {
        var s = digits.findAll(ArabicDigits.toAscii(text)).map { $0.value }; if s.first?.count == 4 { s.reverse() }
        let n = s.compactMap { Int32($0).map { Int($0) } }; if n.count != s.count { return nil }
        func year(_ y: Int) -> Int { y < 100 ? 2000 + y : y }
        guard n.count == 2 || n.count == 3, (2000...2050).contains(year(n[n.count - 1])) else { return nil } // «1/202812» is a slip of the finger
        if n.count == 2 { guard (1...12).contains(n[0]) else { return nil }; let m = YearMonth(year(n[1]), n[0]); return end ? m.atEndOfMonth : m.atDay(1) }
        return Day(year(n[2]), n[1], n[0])
    }
    /** A unit's price as he typed it, "" when it can't be one. */
    public static func price(_ text: String) -> String {
        let p = Decimal(exact: ArabicDigits.toAscii(text).trimmedK.replacingOccurrences(of: "٫", with: ".").replacingOccurrences(of: ",", with: "."))
        return p.flatMap { $0 > 0 && $0 < 100_000 ? $0.plain : nil } ?? ""
    }
    /** One line of a permit as «وارد» of the app, nil when it is not whole strips. Its id is the permit's, letter for letter as on Android, so the same permit never counts twice. */
    public static func incoming(_ permit: Int, _ line: Int, _ qty: Int, _ link: UpaLink, _ item: StockItem, _ day: Day, _ by: String, _ at: Int64) -> Movement? {
        qty <= 0 || qty % link.units != 0 ? nil : Movement("\(FROM)\(permit)|\(line)", day, link.custody, link.key, item.name, item.unit, .IN, qty / link.units, by: by, at: at)
    }
    /** The name on the first row that [rows] can't read. */
    static func unread(_ data: J, _ store: Depot) -> String? {
        guard case let .arr(xs) = data else { return nil }
        return xs.first { rows(.arr([$0]), store) == nil }?.s("trade_name")
    }
    /** A store's rows as UPA sent them. nil = one of them could not be read: no balance at all rather than a wrong one. */
    public static func rows(_ data: J, _ store: Depot) -> [UpaRow]? {
        data.all { o in
            let gtin = o.s("gtin"), product = o.n("fk_product_id")
            if product <= 0 && gtin.isEmpty { throw Unreadable() }
            let price = o.money("item_price")
            return UpaRow(try o.must("inventory_transaction_id"), store, product > 0 ? "\(product)" : "g" + gtin, o.s("trade_name").ifEmptyK(o.s("upa_product_name")), o.s("batchnumber"), try o.day("expdate"), try o.must("cur_qty"),
                          gtin: gtin, made: try o.made(), price: price.flatMap { $0 > 0 ? $0 : nil }, form: o.s("dosage_form"), local: o.local())
        }
    }
}
