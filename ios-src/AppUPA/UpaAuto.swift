import SwiftUI

/**
 * The permits of a custody as the first page needs them. [arrived]: the company delivered them and they wait for «قبول»; [asks], [twins]:
 * «وارد» that only he can tell about. [read] false: UPA or the sheet did not answer, so nothing came in and a difference may be goods.
 */
@MainActor
final class Brought {
    let arrived: [Permit], asks: [Asked], twins: [Twin], read: Bool
    /** Every permit that holds or will hold goods, once «المنصرف بالأيام» has read them. */
    var permits: [Goodies]? = nil
    init(_ arrived: [Permit] = [], asks: [Asked] = [], twins: [Twin] = [], read: Bool = true) { self.arrived = arrived; self.asks = asks; self.twins = twins; self.read = read }
    var questions: Int { asks.count + twins.count }
}

/** What was read since the app opened. */
@MainActor
enum UpaCache {
    /** The received permits of each custody that are not finished with. */
    static var open: [Custody: [Goodies]] = [:]
    /** Numbers UPA was asked about. */
    static var asked: Set<String> = []
    /** The lines of the permits already read. A permit whose state changed is another Permit, so it is read again. */
    static var seen: [Permit: [UpaItem]] = [:]
    /** What he read off the boxes and has not added yet, by custody and supply number. */
    static var typed: [String: Opening] = [:]
}

func price2(_ x: Decimal?) -> String { x.map { $0.halfUp(2).fixed(2) } ?? "—" }

extension UpaModel {
    /** Looks at the permits of [c]: what UPA received comes in as «وارد», its items are linked, and their prices go to the card. */
    func bring(_ c: Custody) async throws -> Brought {
        func unread(_ arrived: [Permit] = []) -> Brought { say(c, "⚠ ما قدرتش أقرا الأذونات من UPA، فما ضفتش وارد"); return Brought(arrived, read: false) }
        guard let ps = try await recent(mainOf(c), [17, 18]) else { return unread() }
        let arrived = try await alive(ps.filter { $0.arrived && !$0.checked })
        guard let received = try await goods(ps.filter { $0.checked && !store.closed.contains($0.id) }) else { return unread(arrived) }
        try await learn(c, received.flatMap { $0.items })
        UpaCache.open[c] = received.map { ($0.permit, supplied($0.items)) }
        return try await settle(c, arrived)
    }
    func supplied(_ xs: [UpaItem]) -> [UpaItem] { xs.map { var i = $0; i.code = store.supply(i.code); return i } }

    /** Each number on UPA that no item of the app has yet: UPA says which supply item it is, and the medicine it names takes it. */
    func learn(_ c: Custody, _ lines: [UpaItem]) async throws {
        func loose() -> [(code: String, gtin: String)] {
            let all = lines.map { ($0.code, $0.gtin) } + rowsOf(c).map { ($0.code, $0.gtin) }
            let mine = Set(store.links.filter { $0.custody == c }.flatMap { $0.codes })
            return all.map { (code: store.supply($0.0), gtin: $0.1) }.distinctBy { $0.code }.filter { !mine.contains($0.code) }
        }
        for (code, gtin) in loose() where store.names[code] == nil && UpaCache.asked.insert(code).inserted {
            if !(await desk.learn(code, gtin)) { UpaCache.asked.remove(code) }
            try Task.checkCancellation()
        }
        renumber(c)
        if !store.on(.LINK) { return }
        let here = itemsOf(c)
        for (code, _) in loose() {
            guard let name = store.names[code] else { continue }
            for l in Upa.adopt(c, code, name, store.links, store.names, CardTable.entries, Array(here.values), { self.store.apart($0, code) }) where store.link(l) { say(c, "ربط \(here[l.key]?.name ?? l.key) بـ \(en(name))") }
        }
    }

    /** What the open permits of [c] bring into الجرد now; again after each word of his, without asking UPA. */
    func settle(_ c: Custody, _ arrived: [Permit]) async throws -> Brought {
        // an old copy of the sheet may miss the «وارد» a colleague typed for the same goods
        if !(try await sheet(30)) { say(c, "⚠ \(noSheet). ما ضفتش وارد"); return Brought(arrived, read: false) }
        var since = today.minusDays(7)
        if let s = store.since(c) { since = s } else { _ = store.since(c, since) }
        let r = Upa.look(UpaCache.open[c] ?? [], since: since, auto: store.on(.IN), sync.all, store.links, itemsOf(c), store.told, c, by.ifBlank("UPA"), StockSync.now())
        let ok = r.adds.isEmpty ? true : await keep(r.adds)
        if !ok { say(c, "⚠ الموبايل ما قدرش يحفظ الوارد (المساحة مليانة؟)") }
        else { for (_, ms) in r.adds.groupedK({ "\(Upa.permitOf($0))|\($0.name)" }) { say(c, "وارد \(ms[0].name): \(ms.sum { $0.qty }) \(ms[0].unit) من إذن \(Upa.permitOf(ms[0]))") } }
        if store.on(.CARD) { await price(c, since) }
        if ok && store.close(r.closed) { UpaCache.open[c] = (UpaCache.open[c] ?? []).filter { !r.closed.contains($0.permit.id) } }
        return Brought(arrived, asks: r.asks, twins: Upa.twins(sync.all, store.told).filter { $0.own[0].custody == c })
    }
    /** Into الجرد, whole, also when he goes back while the sheet is slow. */
    func keep(_ ms: [Movement]) async -> Bool { let s = sync; return await Task { await s.add(ms) != .NOT_SAVED }.value }

    /** The prices go to the card, and from it to every phone, as if the priced note had been read. */
    private func price(_ c: Custody, _ since: Day) async {
        func look() -> Prices { Upa.prices(CardTable.entries, store.links, UpaCache.open[c] ?? [], since, c) }
        for (a, b) in look().far { say(c, "⚠ سعر \(a.name) في الإذن \(price2(b.packPrice)) وفي الكارت \(price2(a.packPrice)). الفرق كبير، فما غيّرتوش. راجعه") }
        if look().card == CardTable.entries { return }
        for _ in 0..<2 {
            _ = await CardStore.share() // the sheet's copy first: an edit made on an older one is refused
            let r = look()
            if r.card == CardTable.entries { return }
            if !CardStore.save(r.card) { return say(c, "⚠ الكارت ما اتحفظش: الموبايل ما قدرش يحفظ") }
            for e in r.changed { say(c, "سعر \(e.name) في الكارت بقى \(price2(e.packPrice))") }
            if await CardStore.share() != .CONFLICT { return }
        }
    }

    // MARK: وارد محتاج رد
    /** [run]: what goes on after the last answer. */
    func asksPage(_ run: Run? = nil) {
        page("وارد محتاج ردك — \(custody.label)", { self.home() }) { box in
            let b = brought[custody] ?? Brought()
            let then: Job = {
                if (self.brought[self.custody]?.questions ?? 0) > 0 { self.asksPage(run) } else if let r = run { try await self.match(r) } else { self.home() }
            }
            if b.questions == 0 { box.note("مفيش حاجة مستنية ردك ✓", .green, 16) }
            for (p, xs) in b.asks { box.card(.orange) { c in ask(c, p, xs, { self.asksPage(run) }, then) } }
            for (own, hand) in b.twins {
                let permit = Upa.permitOf(own[0]), unit = own[0].unit, typed = hand.sum { $0.qty }, id = Int(permit) ?? 0
                let here = own.map { Upa.here(Upa.lineOf($0)) }
                box.card(.orange) { c in
                    c.note("\(own[0].name): \(typed) \(unit) ممكن يكونوا متسجلين مرتين", .primary, 16, bold: true)
                    var s = "• من إذن \(permit) يوم \(dm(own[0].day)): \(own.sum { $0.qty }) \(unit)"
                    for h in hand { s += "\n• بالإيد يوم \(dm(h.day)): \(h.qty) \(unit)" + (h.by.isBlankK ? "" : " (\(h.by))") }
                    c.note(s, .primary, 14)
                    c.note("اللي بالإيد من بضاعة الإذن ده ولا غيرها؟", .orange, 15)
                    c.main("نفسها، شيل المتكرر (\(typed))") { self.answer(here + hand.map { Upa.explained($0) }, self.voids(Upa.again(own, hand, self.sync.all)), then) }
                    if hand.count > 1 { for h in hand { c.button("منها الـ\(h.qty) بتوع \(dm(h.day)) بس، شيلهم") { self.answer(here + Upa.only(id, h, hand), self.voids(Upa.again(own, [h], self.sync.all)), then) } } }
                    c.button("غيرها، الاتنين صح") { self.answer(hand.map { Upa.other(id, $0) }, [], then) }
                }
            }
            if let r = run, b.questions > 0 { box.button("سيب دول دلوقتي وكمّل الباقي") { r.later = true; self.work { try await self.match(r) } } }
        }
    }
    private func voids(_ ms: [Movement]) -> [Movement] { ms.map { Stock.voidOf($0, by: by, at: StockSync.now()) } }

    /** His word: [add] goes into الجرد, [words] are kept, and what follows from them is done at once. */
    private func answer(_ words: [String], _ add: [Movement], _ then: @escaping Job) {
        work {
            // kept whole, also when he goes back while the sheet is slow
            let ok: Bool = await Task {
                let done = add.isEmpty ? true : await self.keep(add)
                if done && !words.isEmpty && !self.store.tell(words) { self.toast("⚠ الموبايل ما قدرش يحفظ ردك، فهسألك تاني") }
                return done
            }.value
            if !ok { return self.toast("⚠ ما اتسجلش: الموبايل ما قدرش يحفظ") }
            let c = self.custody
            self.brought[c] = try await self.settle(c, self.brought[c]?.arrived ?? [])
            try await then()
        }
    }

    /** The lines of one item of a received permit that wait for his word, with the answers as buttons. [back]: the page they are on. */
    func ask(_ card: UpaBox, _ p: Permit, _ xs: [Arrival], _ back: @escaping Act, _ then: @escaping Job) {
        let i = xs[0].item, names = items, units = xs.sum { $0.item.got }
        let links = store.links.filter { $0.custody == custody && $0.codes.contains(i.code) }
        let mine = xs.flatMap { $0.moves }, typed = xs.flatMap { $0.typed }.distinctBy { $0.id }, hand = typed.filter { $0.type == .IN }
        let here = xs.map { Upa.here($0.item.id) }, same = here + Upa.covered(hand, mine).map { Upa.explained($0) }
        let add: @MainActor ([Movement], [String]) -> Void = { ms, words in self.answer(words, Upa.entered(ms, self.sync.all), then) }
        func qty(_ ms: [Movement]) -> String { "\(ms.sum { $0.qty }) \(ms.first?.unit ?? "")" }
        func question(_ s: String) { card.note(s, .orange, 15) }
        func no(_ s: String = "مش محتاج يتسجل") { card.button(s) { self.answer(here, [], then) } }
        let linked: Act = { self.work { try await self.looked(); try await then() } } // a changed link forgets what the permits brought: all of it is read again
        card.note("\(known(i.code, i.name, names)): \(links.count == 1 ? amount(UpaGroup(links), units, names) : "\(units) على UPA")", .primary, 16, bold: true)
        card.note("\(title(p)) · \(p.vendor) · اتستلم على UPA \(dm(i.on ?? p.day))", .secondary, 14)
        for t in typed { card.note("• في الجرد: \(t.type.label) \(t.qty) \(t.unit) يوم \(dm(t.day))" + (t.by.isBlankK ? "" : " (\(t.by))"), .primary, 14) }
        switch xs[0].ask {
        case .TYPED:
            let counted = typed.filter { $0.type != .IN }, part = Upa.rest(mine, hand.sum { $0.qty }), not = typed.map { Upa.other(p.id, $0) }
            if !counted.isEmpty {
                question("البضاعة دي كانت داخلة في الرصيد ده؟")
                let yes: Act = { self.answer(same, [], then) }
                // written before the permit was: most likely without its goods, so no answer stands out
                if counted.allSatisfy({ $0.day < p.day }) { card.button("داخلة فيه", yes) } else { card.main("داخلة فيه", yes) }
                if hand.isEmpty { card.button("مش داخلة، ضيفها وارد (\(qty(mine)))") { add(mine, not) } }
                else { card.button("مش داخلة") { self.answer(counted.map { Upa.other(p.id, $0) }, [], then) } } // the «وارد» typed by hand is asked about next
            } else {
                question("هي دي نفس الكمية اللي استلمتها على الإذن ده ولا غيرها؟")
                if part.isEmpty { card.main("نفسها") { self.answer(same, [], then) } }
                // his «نفسها» would leave the rest on UPA alone, and «ظبط العهدة» would take it off there
                else { card.main("منها، ضيف الباقي وارد (\(qty(part)))") { add(part, here + hand.map { Upa.explained($0) }) } }
                let n = mine.sum { $0.qty } // of several only one may be a part of it
                if hand.count > 1 && !hand.contains(where: { $0.qty == n }) {
                    for h in hand where h.qty < n { let rest = Upa.rest(mine, h.qty); card.button("منها الـ\(h.qty) بتوع \(dm(h.day)) بس، ضيف الباقي وارد (\(qty(rest)))") { add(rest, here + Upa.only(p.id, h, hand)) } }
                }
                card.button("غيرها، ضيفها وارد (\(qty(mine)))") { add(mine, not) }
            }
        case .WHICH:
            question("ده أنهي واحد؟")
            for k in mine.map({ $0.key }).distinctK() {
                let ms = mine.filter { $0.key == k }
                card.button("\(ms[0].name): \(qty(ms))") {
                    let one = xs.map { Upa.chosen(p, $0, k, self.sync.all, self.custody) } // what it may be counted in already is asked now
                    if one.allSatisfy({ $0.ask == nil }) { add(ms, []) }
                    else { self.page("وارد محتاج ردك — \(self.custody.label)", back) { box in box.card(.orange) { c in self.ask(c, p, one.filter { !$0.moves.isEmpty }, back, then) } } }
                }
            }
            card.button("متسجل في الجرد قبل كده") { self.answer(same, [], then) }
        case .START:
            // begun with these goods alone, the rest of it on UPA would look like too much there; and what was typed may be these goods
            let more = lines().first { $0.group.keys.contains(mine[0].key) }.map { Upa.beyond($0, mine, sync.all) } ?? 0
            var s = "الصنف مالوش رصيد افتتاحي في البرنامج، فالوارد لوحده مش هيتحسب"
            if more > 0 || !hand.isEmpty { s += ". " + (more > 0 ? "وعلى UPA منه \(more) تانيين غير البضاعة دي: " : "") + "اعمل له رصيد افتتاحي في «الجرد» باللي على الرف كله، وارجع هنا" }
            question(s)
            if more <= 0 && hand.isEmpty { card.main("ابدأ رصيده بالبضاعة دي") { add(mine, []) } }
            no()
        case .OLD:
            question("الإذن ده من شهر اتمسح من الجرد أو قريب منه، فغالبًا بضاعته داخلة في الرصيد المرحّل")
            card.main("داخلة فيه") { self.answer(here, [], then) }
            card.button("مش داخلة، ضيفها وارد (\(qty(mine)))") { add(mine, []) }
        case .STRIPS:
            let item = names[links[0].key], u = item?.unit ?? ""
            question("الكمية مش \(u) كاملة: الـ\(u) الواحد مربوط بـ \(links[0].units) على UPA")
            if let it = item { card.main("راجع الربط") { self.linkMenu(it, links[0], linked) } }
            no("سجّلته بإيدي من «وارد»")
        case .LINK:
            question("مش مربوط بصنف في البرنامج (كود \(i.code))")
            card.main("اربطه بصنف") { self.whose(i.code, self.store.names[i.code] ?? i.name, back, linked) }
            no()
        case nil: card.main("سجّله وارد في الجرد (\(qty(mine)))") { add(mine, []) }; no()
        }
    }

    // MARK: الأوتوماتيك
    func autoPage() {
        page("اللي البرنامج بيعمله لوحده", { self.home() }) { box in
            let set: @MainActor (Bool) -> Void = { ok in self.saved(ok) { self.brought = [:]; self.autoPage() } }
            let all: [(Auto, String, String)] = [
                (.IN, "وارد من الأذونات", "الإذن اللي يتستلم ويتفحص على UPA، بضاعته تنزل وارد في الجرد. لو مقفول، كل إذن يستنى موافقتك."),
                (.CARD, "سعر الكارت", "سعر الإذن ينزل على كارت الأصناف، عند الكل. السعر اللي يفرق كتير مابيتغيّرش لوحده."),
                (.LINK, "ربط الأصناف", "لما UPA يجيب صنف معروف برقم جديد (شركة تانية)، يتربط بيه لوحده.")]
            for (a, name, what) in all {
                box.card { c in c.note(name, .primary, 16, bold: true); c.note(what, .secondary, 14); c.choice([("شغال", true), ("مقفول", false)], store.on(a)) { set(self.store.turn(a, $0)) } }
            }
            let since = store.since(custody) ?? today
            box.button("الأذونات اللي اتستلمت من يوم \(dm(since)). غيّره") { self.pickDay(since) { set(self.store.since(self.custody, min($0, self.today))) } }
            box.note("اللي قبل اليوم ده متسجل بالإيد، فالبرنامج مش بيلمسه")
        }
    }
}
