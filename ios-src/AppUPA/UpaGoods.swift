import SwiftUI

private let ITEM = ["id", "sales_item_id", "item_name", "name", "qty", "bonus", "batchnumber", "expdate", "mandate", "is_local", "gtin", "exec_qty", "item_final_price_no_tax", "request_type", "deleviery_date", "acceptance_date"]
/** Permits that still wait after so many days can't be received any more: UPA shows no boxes for them. */
private let OLD = 180

/** [f] of each at the same time, the answers in their order. */
@MainActor
private func side<A, B>(_ xs: [A], _ f: @escaping @MainActor (A) async -> B) async -> [B] {
    let ts = xs.map { x in Task { await f(x) } }
    var out: [B] = []; for t in ts { out.append(await t.value) }
    return out
}
func title(_ p: Permit) -> String { p.sarf ? "تحويل صرف \(p.id)" : "إذن \(p.id)" }

/** The order page as last read: the fund, what is in its basket, and what UPA says about each item asked about. [typed]: his quantities that are not in the basket yet. */
@MainActor
final class Order {
    let basket: Basket, inside: [UpaItem]
    var offers: [String: Offer], found: [Offer], months: Int, typed: [String: String]
    init(_ basket: Basket, _ inside: [UpaItem], _ old: Order?) { self.basket = basket; self.inside = inside; offers = old?.offers ?? [:]; found = old?.found ?? []; months = old?.months ?? 3; typed = old?.typed ?? [:] }
}

extension UpaModel {
    /** The permits of [store] in one state (nil = all), the newest first, back to OLD at least. [sarf]: «تحويل صرف», goods he brings from the directorate. */
    private func permits(_ store: Depot, _ status: Int?, sarf: Bool = false) async -> [Permit]? {
        let end = today.minusDays(OLD), web = self.web
        return await whole(100, enough: { ($0.last?.day).map { $0 <= end } ?? true }) { at in
            var ps: [(String, J)] = [("entity_id", .null), ("vendor_id", .null), ("department_id", J(1)), ("_req_id", .null), ("req_status_id", status.map { J($0) } ?? .null), ("warehouse_id", J(store.id)), ("offset", J(at)), ("limit", J(100))]
            if sarf { ps += [("tag", .null), ("par_req_type", J(16))] }
            let a = await web.call(sarf ? "/inventory/get_ozon_sarf" : "/inventory/get_ozon_taslem", .obj(ps), ["id", "create_date", "requeststatus", "vendor_name", "talabemdad", "owner_entity_id", "entity_name", "src_entity", "request_type"])
            guard a.ok, let list = Goods.permits(a.data) else { return nil }
            return (list, a.length)
        }
    }
    /** The permits of [states] (17 arrived, 1 on its way, 18 received) of the last OLD days, «تحويل صرف» among them, the newest first. nil = a list could not be read. */
    func recent(_ store: Depot, _ states: [Int] = [17, 1, 18]) async throws -> [Permit]? {
        let all = await side(states.map { Optional($0) } + [nil]) { s in await self.permits(store, s, sarf: s == nil) }
        try Task.checkCancellation()
        if all.contains(where: { $0 == nil }) { return nil }
        let end = today.minusDays(OLD)
        return all.flatMap { $0 ?? [] }.distinctBy { $0.id }.filter { $0.day > end }.sortedStable { $0.day > $1.day }
    }
    /** Without those that hang on UPA for good: arrived, with nothing left to tick there. One that could not be read stays. */
    func alive(_ ps: [Permit]) async throws -> [Permit] {
        var out: [Permit] = []
        for p in ps { if p.arrived && !p.checked, let xs = await desk.delivered(p), xs.isEmpty { continue }; try Task.checkCancellation(); out.append(p) }
        return out
    }
    /** The lines of a permit or of an order. */
    private func detail(_ id: Int) async -> [UpaItem]? {
        let a = await web.call("/purchase/pr/pr_detail", .obj([("_02_po", J(id))]), ITEM)
        return a.ok ? Goods.items(a.data).map { supplied($0) } : nil
    }
    /** The lines of [p], kept while its state is the same. */
    private func goodsOf(_ p: Permit) async -> [UpaItem]? {
        if let xs = UpaCache.seen[p] { return xs }
        guard let xs = await detail(p.id) else { return nil }
        if !p.checked || xs.contains(where: { $0.on != nil }) { UpaCache.seen[p] = xs } // UPA may write what came a little later
        return xs
    }
    /** [ps] with their lines, a few at a time. nil = one of them could not be read. */
    func goods(_ ps: [Permit]) async throws -> [Goodies]? {
        var out: [Goodies] = [], at = 0
        while at < ps.count {
            let few = Array(ps[at..<min(at + 5, ps.count)]); at += 5
            let got = await side(few) { await self.goodsOf($0) }
            try Task.checkCancellation()
            for (p, xs) in zip(few, got) { guard let x = xs else { return nil }; out.append((p, x)) }
        }
        return out
    }
    /** The last permits that hold or will hold goods, with their lines: a «وارد» typed by hand may be theirs. */
    func recentPermits() async throws -> [Goodies]? {
        guard let ps = try await recent(main) else { return nil }
        return try await goods(try await alive(ps.filter { $0.coming || $0.arrived }))
    }
    /** Those not received on UPA yet. */
    func openPermits() async throws -> [Goodies]? {
        guard let ps = try await recent(main, [17, 1]) else { return nil }
        return try await goods(try await alive(ps.filter { $0.coming || ($0.arrived && !$0.checked) }))
    }

    /** «100 شريط (1000 على UPA)». */
    private func count(_ i: UpaItem, _ qty: Int, _ names: [String: StockItem]) -> String {
        let ls = store.links.filter { $0.custody == custody && $0.codes.contains(i.code) }
        return ls.count == 1 ? amount(UpaGroup(ls), qty, names) : "\(qty)"
    }
    /** «يوثركس 100: 100 شريط (2500 على UPA)», a line for each item. */
    private func what(_ xs: [UpaItem], _ names: [String: StockItem]) -> String { xs.map { "\(known($0.code, $0.name, names)): \(count($0, $0.qty, names))" }.joined(separator: "\n") }
    private func line(_ card: UpaBox, _ i: UpaItem, _ names: [String: StockItem]) {
        let its = known(i.code, i.name, names)
        card.note("\(its): \(count(i, i.qty, names))", .primary, 16, bold: true)
        if its != en(i.name) { card.note(en(i.name)) }
        card.note((i.batch.isEmpty ? "" : "تشغيلة \(i.batch)") + (i.exp.map { " · ينتهي \(my($0))" } ?? ""), .secondary, 14)
    }

    // MARK: الأذونات
    func permitsPage() { work { try await self.showPermits() } }
    private func showPermits() async throws {
        guard let all = try await recent(main) else { return try await reload(again: { self.permitsPage() }) { self.toast("ما قدرتش أقرا الأذونات") } }
        var here: [(p: Permit, xs: [UpaItem]?)] = []
        for p in all where p.arrived && !p.checked { let xs = await desk.delivered(p); if xs == nil || !xs!.isEmpty { here.append((p, xs)) } }
        try Task.checkCancellation()
        page("أذونات \(custody.label)", { self.home() }) { box in
            let names = items; var later: [(Permit, UpaBox)] = []
            @MainActor func list(_ s: String, _ ps: [Permit], _ color: Color, _ most: Int = .max) {
                box.note("\(s) (\(ps.count > most ? "آخر \(most) من " : "")\(ps.count))", color, 16, bold: true)
                for p in ps.prefix(most) {
                    box.card(tap: { self.permitPage(p) }) { c in
                        let old = UpaCache.seen[p], t = c.note(old.map { what($0, names) } ?? "بقرا الأصناف…", .primary, 15, bold: true)
                        if old == nil { later.append((p, t)) }
                        c.note("من \(p.vendor)", .secondary, 14); c.note("\(title(p)) · \(dm(p.day))" + (p.request > 0 ? " · طلب \(p.request)" : "") + "  ←")
                    }
                }
            }
            box.note("وصلوا ومستنيين القبول (\(here.count))", .orange, 16, bold: true)
            for (p, xs) in here {
                box.card(.orange) { c in
                    c.note(xs.map { what($0, names) } ?? "ما قدرتش أقرا أصنافه", .primary, 15, bold: true)
                    c.note("من \(p.vendor)", .secondary, 14); c.note("\(title(p)) · \(dm(p.day))")
                    c.main("راجع واقبل") { self.permitPage(p) }
                }
            }
            list("لسه في الطريق", all.filter { $0.coming }, .blue)
            list("اتستلموا واتفحصوا", all.filter { $0.checked }, .green, 15)
            box.note("الأذونات الأقدم من \(monthsText(OLD / 30)) مش معروضة هنا", .secondary, 14)
            let wait = later
            fill { for (p, t) in wait { let xs = await self.goodsOf(p); try Task.checkCancellation(); t.text = xs.map { self.what($0, names) } ?? "ما قدرتش أقرا أصنافه" } }
        }
    }

    func permitPage(_ p: Permit) { work { try await self.showPermit(p) } }
    private func showPermit(_ p: Permit) async throws {
        let waits = p.arrived && !p.checked, read = waits ? await desk.delivered(p) : await detail(p.id)
        try Task.checkCancellation()
        guard let xs = read else { return try await reload(again: { self.permitPage(p) }) { self.toast("ما قدرتش أقرا أصناف الإذن") } }
        page(title(p), { self.permitsPage() }) { box in
            let names = items
            box.note("\(p.vendor) · \(dm(p.day)) · \(p.status)", .primary, 15)
            if p.checked { return received(box, p, xs, names) }
            for i in xs { box.card { line($0, i, names) } }
            if !waits { return }
            if xs.isEmpty { box.note("UPA مش مظهر أصناف تتستلم في الإذن ده", .orange, 15); return }
            final class Stars { var n = [5, 5, 3] }
            let stars = Stars()
            if let old = UserDefaults.standard.array(forKey: "upa.stars") as? [Int], old.count == 3 { stars.n = old }
            if !p.sarf { // a transfer has no supplier to rate
                box.card { c in
                    c.note("تقييم المورد", .primary, 15, bold: true); c.note("متعلّم زي آخر مرة، وبيتبعت مع القبول. غيّره لو عايز")
                    for (k, s) in ["السرعة", "المنتجات", "الخدمة"].enumerated() { c.note(s, .primary, 14); c.chips((1...5).map { ("\($0)", $0) }, stars.n[k]) { stars.n[k] = $0 } }
                }
            }
            box.main("قبول الإذن كله") { UserDefaults.standard.set(stars.n, forKey: "upa.stars"); self.accept(p, xs, stars.n) }
            box.note("بضغطة واحدة: يعلّم على الأصناف، ويأكّد، \(p.sarf ? "" : "ويقيّم المورد، ")وينزّلها وارد في الجرد")
            box.button("فيه صنف ناقص أو مرفوض: استلمه على الموقع") { self.receive() }
        }
    }
    /** «مجرد ما أقول قبول الصنف خلاص». */
    private func accept(_ p: Permit, _ lines: [UpaItem], _ stars: [Int]) {
        need(UpaPages.RECEIVE, "استلام الأذونات") { self.write {
            let names = self.items
            let r = await self.desk.receive(p, self.main, stars, name: { self.known($0.code, $0.name, names) }, seen: lines)
            if r.done { // its goods in الجرد
                self.step("بنزّل البضاعة وارد في الجرد")
                if try await self.refresh() { try await self.looked() }
            }
            self.resultPage([r], 0, fresh: self.rows != nil)
        } }
    }

    /** A permit in UPA's balance: what of it is in الجرد, and what he may still say about the rest. */
    private func received(_ box: UpaBox, _ p: Permit, _ xs: [UpaItem], _ names: [String: StockItem]) {
        for i in xs where i.got <= 0 { box.card { c in line(c, i, names); c.note(i.on == nil ? "UPA لسه ما كتبش اتستلم منه كام" : "اترفض", .orange, 14) } }
        let live = Stock.live(sync.all).map { $0.id }, ids = Set(sync.all.map { $0.id })
        let all = Upa.arrivals(p, xs, sync.all, store.links, names, store.told, custody, by.ifBlank("UPA"), StockSync.now())
        func waits(_ a: Arrival) -> Bool { a.ask != nil || !a.moves.isEmpty }
        for own in Upa.together(all.filter(waits)) { box.card(.orange) { ask($0, p, own, { self.permitPage(p) }) { try await self.showPermit(p) } } }
        for a in all where !waits(a) {
            let id = "\(Upa.FROM)\(p.id)|\(a.item.id)"
            box.card { c in
                line(c, a.item, names)
                if live.contains(where: { $0 == id || $0.hasPrefix("\(id)|") }) { c.note("متسجل وارد في الجرد ✓", .green, 14) }
                else if ids.contains(id) { c.note("اتسجل وارد واتمسح من الجرد. لو عاوزه تاني سجّله من «وارد» في الجرد", .orange, 14) }
                else { c.note("متحسب في الجرد من غير الإذن (ردك)", .green, 14) }
            }
        }
    }
    /** «لجان الفحص» on the site: what is left there without a tick is sent to UPA as refused, not kept for later, so he hears it first. */
    private func receive() {
        dialog("قبل ما تقبل الإذن", "علّم على كل صنف وصل. أي صنف من غير علامة، UPA بيسجله مرفوض، مش بيسيبه لبعدين.\n\nاختار «نوع الصرف» الأول: إذن تسليم أو تحويل صرف.", yes: "افتح لجان الفحص",
               then: { self.sitePage(UpaPages.RECEIVE) { try await self.showPermits() }; return true })
    }

    // MARK: نقل عهدة
    /** What stands in the main store, each batch to the pharmacy its item belongs to. One press moves it; the login for it opens then, if it is needed. */
    func movePage() {
        guard let rows = rows else { return home() }
        page("نقل عهدة — \(custody.label)", { self.home() }) { box in
            let from = rows.filter { $0.store.main && $0.qty > 0 }
            if from.isEmpty { box.note("المخزن الرئيسي فاضي: مفيش حاجة تتنقل ✓", .green, 16); return }
            box.note("من \(main.label) للصيدليتين", .secondary, 14)
            final class To { var of: [Int: Depot] = [:] }
            let to = To(), pharmacies = Depot.of(custody).filter { !$0.main }, names = items, ls = lines()
            let boxes = from.map { r -> (r: UpaRow, e: UpaBox) in
                let l = ls.first { $0.group.codes.contains(r.code) }; var e: UpaBox! = nil
                if let x = l { to.of[r.id] = Upa.shelf(x, custody) }
                box.card { c in
                    c.side({
                        $0.note(known(r.code, r.name, names), .primary, 16, bold: true)
                        $0.note("عنده \(l.map { amount($0.group, r.qty, names) } ?? "\(r.qty)") · تشغيلة \(r.batch.ifEmptyK("—"))" + (r.exp.map { " · ينتهي \(my($0))" } ?? ""))
                    }) { e = $0.qty("", "الكمية", "\(r.qty)") }
                    c.pick(pharmacies, to.of[r.id]) { to.of[r.id] = $0 }
                }
                return (r, e)
            }
            let note = box.field("سبب النقل (بيتكتب على UPA)", "السبب", "نقل للصيدلية")
            box.main("انقل دلوقتي") {
                var takes: [(to: Depot, take: Take)] = []
                for (r, e) in boxes {
                    guard let q = e.whole(blank: 0) else { return self.toast("فيه كمية محتاجة تتصلّح") }
                    if q > r.qty { e.error = "عنده \(r.qty) بس"; return self.toast("فيه كمية محتاجة تتصلّح") }
                    if q == 0 { continue }
                    guard let s = to.of[r.id] else { return self.toast("اختار \(self.known(r.code, r.name, names)) رايح فين") }
                    takes.append((s, Take(r, q)))
                }
                if takes.isEmpty { return self.toast("مفيش كمية مكتوبة") }
                if note.typed.isEmpty { return self.toast("اكتب سبب النقل") }
                self.send(takes.groupedK { $0.to }.flatMap { s, ts in self.requests(.MOVE, ts.map { $0.take }, note.typed, 1, to: s) })
            }
        }
    }

    // MARK: طلب أدوية
    private func baskets() async -> [Basket]? {
        let a = await web.call("/purchase/pr/my_user_pasket_po", .obj([("_03_department", J(1)), ("_04_fin_acnt", .null), ("_05_warehouse", J(main.id))]), nil)
        return a.ok ? Goods.baskets(a.data) : nil
    }
    private func offers(_ o: Order, _ name: String, _ code: String?) async -> [Offer]? {
        var ps: [(String, J)] = [("_01_prod_name", .str(name)), ("_02_filter_catalog", J(3)), ("_03_json_specs", .null), ("_04_department_id", J(1)), ("_06_po", o.basket.id.map { J($0) } ?? .null), ("_07_include_basket", .bool(true)),
                                 ("_warehouse_id", J(main.id)), ("offset", J(0)), ("limit", J(30))]
        if let c = code { ps.append(("item_code", .str(c))) }
        let a = await web.call("/purchase/pr/request_search_products_limit_orders", .obj(ps), ["id", "name", "request_unit", "under_exec", "need_info"])
        return a.ok ? Goods.offers(a.data) : nil
    }
    /** Reads the baskets again and stays on [fund]. One change on UPA at a time. */
    func orderPage(_ fund: Int? = nil) { if store.pending != nil { checkPending() } else { need(UpaPages.ORDER, "طلب أدوية") { self.work { try await self.openOrder(fund, nil) } } } }

    /** [old]: what was already asked of UPA, and what he typed. */
    private func openOrder(_ fund: Int?, _ old: Order?) async throws {
        let read = await baskets(); try Task.checkCancellation()
        guard let all = read else { return try await reload { self.toast("ما قدرتش أقرا سلة الطلبات") } }
        guard let b = all.first(where: { $0.fund == fund }) ?? all.first else { return page("طلب أدوية", { self.home() }) { $0.note("مفيش حساب تمويل على \(main.label) في UPA", .orange, 15) } }
        var inside: [UpaItem] = []
        if let id = b.id { let xs = await detail(id); try Task.checkCancellation(); guard let x = xs else { return try await reload { self.toast("ما قدرتش أقرا السلة") } }; inside = x }
        showOrder(Order(b, inside, old), all)
    }

    private func showOrder(_ o: Order, _ all: [Basket]) {
        page("طلب أدوية — \(custody.label)", { self.home() }) { box in
            let names = items, today = self.today
            if all.count > 1 { box.choice(all.map { ($0.name, $0.fund) }, o.basket.fund) { self.orderPage($0) } } else { box.note(o.basket.name) }
            if !o.basket.open { box.note("⚠ UPA قافل الطلب: المخزن لازم يعمل مطابقة الشهر ده على الموقع الأول (زرارها بيظهر من يوم 1 لـ 5)", .orange, 15) }
            box.card(o.inside.isEmpty ? .clear : .green) { c in
                c.note("السلة (\(o.inside.count))", .primary, 16, bold: true)
                for i in o.inside {
                    c.side({ $0.note("\(known(i.code, i.name, names))\nالكمية: \(i.qty)", .primary, 14) }) {
                        $0.button("✕ شيله") { self.write {
                            let a = await self.web.call("/purchase/pr/delete_item_from_request", .obj([("request_item", J(i.id)), ("request_id", o.basket.id.map { J($0) } ?? .null)]), nil)
                            if !a.ok { self.toast("ما اتمسحش: \(a.error)") }
                            try await self.openOrder(o.basket.fund, o)
                        } }
                    }
                }
                if !o.inside.isEmpty && o.basket.open { c.main("ابعت الطلب") { self.sendOrder(o) } }
            }
            box.note("يكفي كام شهر", .primary, 15, bold: true)
            box.chips([1, 2, 3].map { (monthsText($0), $0) }, o.months) { o.months = $0; self.showOrder(o, all) }
            // the pace of the last 90 days, or of the days there are movements for
            let live = Stock.live(sync.all).filter { $0.custody == custody }, since = max(live.map { $0.day }.min() ?? today, today.minusDays(90)), span = max(since.daysUntil(today) + 1, 1)
            let out = Dictionary(grouping: live.filter { $0.type.isOut && $0.day >= since }) { $0.key }.mapValues { $0.sum { $0.qty } }
            func left(_ l: UpaLine) -> Int { l.app ?? l.upa }
            let need = lines().map { l in (l: l, used: l.group.links.sum { (out[$0.key] ?? 0) * $0.units }) }
                .filter { $0.used > 0 && Upa.toOrder(used: $0.used, days: span, wanted: o.months * 30, balance: left($0.l), coming: 0, box: 1) > 0 }
                .sortedStable { Double(left($0.l)) / Double($0.used) < Double(left($1.l)) / Double($1.used) }
            let missing = need.flatMap { $0.l.group.codes }.filter { !$0.hasPrefix("g") && o.offers[$0] == nil }
            if !missing.isEmpty {
                box.main("هات بيانات UPA للأصناف دي (\(need.count))") { self.work {
                    for (i, c) in missing.enumerated() {
                        self.progress(100 * i / missing.count)
                        let xs = await self.offers(o, "", c); try Task.checkCancellation()
                        if let x = xs?.first(where: { $0.code == c }) { o.offers[c] = x }
                    }
                    self.showOrder(o, all)
                } }
            }
            let inside = Set(o.inside.map { $0.code })
            if need.isEmpty { box.note("مفيش صنف رصيده أقل من \(monthsText(o.months)) بمعدل الصرف الحالي ✓", .green, 15) }
            for (l, used) in need {
                let have = left(l), last = max(have, 0) * span / used
                box.note(name(l.group, names), .primary, 16, bold: true)
                box.note("باقي \(amount(l.group, have, names)) · بيتصرف \(used * 30 / span) في الشهر · يكفي \(last) يوم", last < 15 ? .red : .orange)
                let xs = l.group.codes.compactMap { o.offers[$0] }
                if l.group.codes.allSatisfy({ $0.hasPrefix("g") }) { box.note("مالوش كود على UPA: دوّر عليه بالاسم تحت") }
                @MainActor func wanted(_ coming: Int, _ x: Offer) -> Int { Upa.toOrder(used: used, days: span, wanted: o.months * 30, balance: have, coming: coming, box: x.box) }
                // one of the item's numbers gets the quantity: the first that UPA would take it for
                let best = xs.first { $0.visible && $0.need.refuses(wanted($0.coming, $0)) == nil } ?? xs.first, asked = l.group.codes.contains(where: inside.contains)
                for x in xs { offer(box, o, x, x == best && !asked ? wanted(xs.sum { $0.coming }, x) : 0, inside) }
            }
            box.note("دوّر على صنف في كتالوج UPA", .primary, 15, bold: true)
            let search = box.field("", "اسم الصنف أو المادة الفعالة بالإنجليزي", o.typed[""] ?? "")
            box.button("دوّر") {
                let q = search.typed; if q.count < 3 { return self.toast("اكتب 3 حروف على الأقل") }
                o.typed[""] = q
                self.work {
                    let xs = await self.offers(o, q, nil); try Task.checkCancellation()
                    guard let f = xs else { return self.toast("UPA ما ردّش على البحث") }
                    if f.isEmpty { self.toast("مفيش صنف بالاسم ده") } else { o.found = f; self.showOrder(o, all) }
                }
            }
            for x in o.found { offer(box, o, x, 0, inside) }
        }
    }
    private func offer(_ box: UpaBox, _ o: Order, _ x: Offer, _ suggested: Int, _ inside: Set<String>) {
        box.card { c in
            c.note(en(x.name), suggested > 0 ? .secondary : .primary)
            c.note("كود \(x.code) · العبوة \(x.box) · تحت التنفيذ \(x.coming)" + ((1...10_000_000).contains(x.need.need) ? " · حد الطلب \(x.need.need)" : ""))
            if inside.contains(x.code) { c.note("موجود في السلة ✓", .green, 14); return }
            if !x.visible { c.note("UPA مش متيح طلبه", .orange, 14); return }
            var e: UpaBox! = nil
            c.side({ e = $0.qty("", x.box > 1 ? "الكمية بالوحدة" : "الكمية", o.typed[x.code] ?? (suggested > 0 ? "\(suggested)" : "")) }) { n in n.button("ضيف") { [e] in if let b = e { self.addToOrder(o, x, b) } } }
            e.changed = { [weak e] in o.typed[x.code] = e?.text }
            if suggested > 0, let s = x.need.refuses(suggested) { c.note(s, .orange) }
        }
    }

    /** Into the basket, which is only a draft: it can be taken out again until the order is sent. */
    private func addToOrder(_ o: Order, _ x: Offer, _ e: UpaBox) {
        guard let q = e.whole(), q > 0 else { return toast("اكتب الكمية") }
        if let s = x.need.refuses(q) { return toast(s) }
        if !o.basket.open { return toast("UPA قافل الطلب لحد ما المخزن يعمل مطابقة الشهر") }
        write {
            var id = o.basket.id
            if id == nil {
                let a = await self.web.call("/purchase/pr/create_purchase_request", .obj([("request_type", .str("1")), ("dst_inventory_id", J(self.main.id)), ("req_department_id", J(1)), ("fund_type", J(o.basket.fund))]), nil)
                let n = a.data.items.first?["create_purchase_request"].n("id") ?? 0
                if n > 0 { id = n } else { id = await self.baskets()?.first { $0.fund == o.basket.fund }?.id }
            }
            guard let req = id else { return self.toast("UPA ما فتحش طلب جديد") }
            let a = await self.web.call("/purchase/pr/upsert_item_to_request", .obj([("id", .null), ("req_id", J(req)), ("request_type", J(1)), ("sales_item_id", J(Int(x.code) ?? 0)), ("qty", J(q)), ("catalog_id", J(3)), ("pack", J(1))]), nil)
            if a.ok { o.typed[x.code] = nil }
            self.toast(a.ok ? "اتضاف للسلة ✓" : "ما اتضافش: \(a.error)")
            try await self.openOrder(o.basket.fund, o)
        }
    }

    private func sendOrder(_ o: Order) {
        let names = items, d = UserDefaults.standard; var note: UpaBox! = nil
        let list = o.inside.map { "• \(known($0.code, $0.name, names))\n   الكمية: \($0.qty)" }.joined(separator: "\n")
        dialog("تبعت الطلب؟ (\(o.inside.count) صنف)", "\(list)\n\nبعد الإرسال الطلب بيروح للاعتماد ومش هيتعدّل من هنا.", yes: "ابعت الطلب", other: ("بملف مرفق", {
            self.sitePage(UpaPages.ORDER) { try await self.outcome(o, "", site: true) }
            self.toast("على الموقع: «عرض السلة» قدام \(self.main.label)، بعدها «تنفيذ السلة»، وارفع الملف واضغط «إنشاء طلب الإمداد»")
        }), body: { note = $0.field("ملاحظات الطلب (لازم تتكتب، والمورد بيشوفها)", "اسم المسئول ورقم تليفون للتواصل", d.string(forKey: "upa.note") ?? "") }, then: {
            guard let n = note, let id = o.basket.id else { return true }
            let text = n.typed; if text.isEmpty { n.error = "اكتبها: UPA مش بيقبل الطلب من غيرها"; return false }
            d.set(text, forKey: "upa.note")
            self.write { let a = await self.web.call("/purchase/pr/create_pr", Goods.order(id, text), nil); try await self.outcome(o, a.ok ? "" : a.error) }
            return true
        })
    }
    /** The draft leaves the basket when it became an order: that, not UPA's answer, says it went. After the [site]'s own page it may also have been emptied there, and only he saw which. */
    private func outcome(_ o: Order, _ error: String, site: Bool = false) async throws {
        let still = Goods.still(await baskets(), o.basket); try Task.checkCancellation()
        let went: Act = { if let id = o.basket.id { UserDefaults.standard.set(Set(self.sent + [id]).sorted(), forKey: self.ordersKey) } }
        if still == false && !site { went() }
        page("طلب أدوية", { self.home() }) { box in
            if still == nil { box.note("مش عارف الطلب اتبعت ولا لأ: UPA ما ردّش. شوف السلة قبل ما تبعته تاني", .orange, 16) }
            else if still == true && site {
                box.note("لسه في السلة. لو ضغطت «إنشاء طلب الإمداد» استنى شوية واتأكد تاني", .orange, 16)
                box.main("اتأكد تاني") { self.work { try await self.outcome(o, error, site: true) } }
            } else if still == true { box.note("الطلب ما اتبعتش، ولسه في السلة." + (error.isEmpty ? "" : " رد UPA: \(error)"), .red, 16) }
            else if site { box.note("مش في السلة دلوقتي. لو الموقع قالك «تم إنشاء الطلب بنجاح» يبقى اتبعت", .orange, 16); box.main("أيوه، اتبعت") { went(); self.trackPage() } }
            else { box.note("الطلب \(o.basket.id ?? 0) اتبعت ✓", .green, 17) }
            box.button("متابعة الطلبات") { self.trackPage() }; box.button("السلة") { self.orderPage(o.basket.fund) }
        }
    }

    // MARK: متابعة الطلبات
    /** The orders sent from here, those of each custody by itself. */
    private var ordersKey: String { "upa.orders|\(custody.code)" }
    private var sent: [Int] { UserDefaults.standard.array(forKey: ordersKey) as? [Int] ?? [] }

    func trackPage() {
        work {
            guard let found = try await self.recent(self.main) else { return try await self.reload(again: { self.trackPage() }) { self.toast("ما قدرتش أقرا الطلبات") } }
            let ps = try await self.alive(found)
            self.page("متابعة الطلبات — \(self.custody.label)", { self.home() }) { box in
                let by = Dictionary(grouping: ps.filter { $0.request > 0 }) { $0.request }, all = Set(Array(by.keys) + self.sent).sorted(by: >)
                box.note(all.count > 20 ? "آخر 20 طلب من \(all.count)" : "طلبات آخر \(monthsText(OLD / 30))", .secondary, 14)
                for id in all.prefix(20) {
                    let of = by[id] ?? [], done = of.filter { $0.checked }.count, wait = of.filter { $0.arrived && !$0.checked }.count, way = of.filter { $0.coming }.count
                    box.card(tap: { self.requestPage(id, of) }) { c in
                        c.note("طلب \(id)  ←", .primary, 16, bold: true)
                        c.note(of.isEmpty ? "لسه مفيش أذونات" : "\(done) إذن اتستلم · \(wait) وصل ومستني · \(way) في الطريق", .secondary, 14)
                        if let d = of.map({ $0.day }).min() { c.note("أول إذن \(dm(d))") }
                    }
                }
                box.button("تتبع طلب على الموقع") { self.sitePage("/requests/orders-tracking") }
            }
        }
    }
    /** What was asked for against what the permits brought, item by item. */
    private func requestPage(_ id: Int, _ ps: [Permit]) {
        work {
            let read = await self.detail(id); try Task.checkCancellation()
            guard let asked = read else { return try await self.reload(again: { self.requestPage(id, ps) }) { self.toast("ما قدرتش أقرا أصناف الطلب") } }
            let real = ps.filter { $0.arrived || $0.coming }; var got: [Goodies] = []
            for (i, p) in real.enumerated() {
                self.progress(100 * i / real.count)
                let xs = await self.detail(p.id); try Task.checkCancellation()
                guard let x = xs else { return try await self.reload(again: { self.requestPage(id, ps) }) { self.toast("ما قدرتش أقرا إذن \(p.id)") } }
                got.append((p, x))
            }
            let all = got
            self.page("طلب \(id)", { self.trackPage() }) { box in
                let names = self.items
                func sum(_ code: String, _ of: (Permit) -> Bool) -> Int { all.filter { of($0.permit) }.sum { $0.items.filter { $0.code == code }.sum { $0.qty } } }
                let rows = asked.map { i in (i: i, here: sum(i.code) { $0.arrived }, way: sum(i.code) { $0.coming }) }.sortedStable { $0.i.qty - $0.here - $0.way > $1.i.qty - $1.here - $1.way }
                for (i, here, way) in rows {
                    let left = i.qty - here - way
                    box.card(left > 0 ? .orange : .clear) { c in
                        c.note(self.known(i.code, i.name, names), .primary, 15, bold: true)
                        c.note("المطلوب \(i.qty) · وصل \(here) · في الطريق \(way)" + (left > 0 ? " · باقي \(left)" : ""), left > 0 ? .orange : .green, 14)
                    }
                }
            }
        }
    }
}
