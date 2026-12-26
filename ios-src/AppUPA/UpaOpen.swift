import SwiftUI

/** One item on its way into an opening balance; what he types stays in its boxes until it is sent. [line]: both sides as the page was made from them; [doubt]: what he should know before he adds it. */
@MainActor
final class OpenDraft {
    let line: UpaLine, name: String, from: Opening, doubt: String
    var store: Depot, form: String, origin: String
    var qty = UpaBox(.field), batch = UpaBox(.field), made = UpaBox(.field), exp = UpaBox(.field), price = UpaBox(.field), gtin = UpaBox(.field)
    init(_ line: UpaLine, _ name: String, _ from: Opening, _ store: Depot, _ doubt: String) { self.line = line; self.name = name; self.from = from; self.store = store; self.doubt = doubt; form = from.form; origin = from.origin }
    private func text(_ b: UpaBox) -> String { ArabicDigits.toAscii(b.text).trimmedK }
    /** As it stands on the page now. */
    func now(_ units: Int) -> Opening {
        var o = from; o.qty = units; o.batch = text(batch); o.made = Upa.date(text(made), end: false); o.exp = Upa.date(text(exp), end: true)
        o.price = Upa.price(text(price))
        o.gtin = text(gtin); o.form = form; o.origin = origin; return o
    }
    /** What still stops it, a date that is none among them. */
    func faults() -> String {
        now(0).missing.map { m in (m == "تاريخ الإنتاج" && !text(made).isEmpty) || (m == "تاريخ الانتهاء" && !text(exp).isEmpty) ? "\(m) (المكتوب مش تاريخ)" : m == "السعر" && !text(price).isEmpty ? "\(m) (المكتوب مش سعر)" : m }.joined(separator: "، ")
    }
}
private func full(_ d: Day?) -> String { d.map { "\($0.day)/\($0.month)/\($0.year)" } ?? "" }

extension UpaModel {
    private func key(_ code: String) -> String { "\(custody.code)|\(code)" }
    private func remember(_ d: OpenDraft, _ now: Opening) { var o = now; o.qty = d.from.qty; if o != d.from { UpaCache.typed[key(o.code)] = o } }

    /**
     * «رصيد افتتاحي» of what UPA holds less of: each form is filled from the item's own batch with the farthest expiry, also one of a permit
     * ([goods]); he looks it over, types the changing code, and the app goes through the site's windows by itself. [run] goes on after it.
     */
    func openingPage(_ short: [(line: UpaLine, lack: Lack)], _ goods: [UpaItem], _ run: Run) {
        let from = batches + goods.filter { $0.on == nil || $0.got > 0 }.map { Upa.row($0, main) }, names = items
        var ds: [OpenDraft] = [], none: [String] = []
        for (l, k) in short {
            let codes = l.group.codes.filter { !$0.hasPrefix("g") }, name = self.name(l.group, names)
            if codes.isEmpty { none.append(name); continue } // without a supply number it lands under the number zero
            func last(_ c: String) -> Day? { from.filter { $0.code == c }.compactMap { $0.exp }.max() }
            var code = codes[0]; for c in codes.dropFirst() where Day?.before(last(code), last(c)) { code = c } // of its numbers, the one whose goods last longest
            let his = UpaCache.typed[key(code)].flatMap { $0.qty == k.rest ? $0 : nil }
            ds.append(OpenDraft(l, name, his ?? Upa.opening(name, code, store.names[code] ?? "", k.rest, from, today), Upa.shelf(l, custody), doubt(l, k, names).trimmedK))
        }
        showOpening(ds, none, run)
    }

    private func showOpening(_ ds: [OpenDraft], _ none: [String], _ run: Run, _ above: String = "") {
        page("رصيد افتتاحي — \(custody.label)", { for d in ds { self.remember(d, d.now(d.from.qty)) }; self.matchPage(run: run) }, top: !above.isEmpty) { box in
            if !above.isEmpty { box.note(above, .orange, 15) }
            box.note("أصناف رصيدها على UPA أقل من البرنامج. متملية من بيانات كل صنف بأبعد تاريخ انتهاء. راجعها، وعدّل اللي محتاج", .secondary, 14)
            for d in ds { draftCard(box, d) }
            if !none.isEmpty { box.note("⚠ من غير رقم إمداد على UPA، فمش هينفع يتضافوا من هنا: \(none.joined(separator: "، "))", .orange, 14) }
            if !ds.isEmpty { box.main("ضيفهم على UPA") { self.addAll(ds, none, run) } }
        }
    }
    private func draftCard(_ box: UpaBox, _ d: OpenDraft) {
        let o = d.from, whole = o.missing.isEmpty
        box.card(whole ? .clear : .orange) { c in
            c.note(d.name, .primary, 16, bold: true)
            if !d.doubt.isEmpty { c.note(d.doubt, .orange, 14) }
            d.qty = c.qty("الكمية على UPA (صفر = سيبه دلوقتي)", "كام", "\(o.qty)")
            c.pick(Depot.of(custody).filter { !$0.main }, d.store) { d.store = $0 }
            if whole { c.note("تشغيلة \(o.batch) · انتاج \(full(o.made)) · ينتهي \(full(o.exp))\nسعر \(o.price) · \(o.form) · \(o.origin)", .secondary, 14) }
            if UpaCache.typed[key(o.code)] == o { c.note("ده اللي كتبته إنت قبل كده، مش من UPA", .orange, 14) }
            let lacks = whole ? nil : c.note("", .orange, 14)
            let look: Act = { [weak lacks, weak d] in
                guard let l = lacks, let s = d?.faults() else { return }
                l.text = s.isEmpty ? "البيانات كاملة ✓" : "ناقص: \(s)"; l.color = s.isEmpty ? .green : .orange
            }
            let more = c.column { m in
                d.batch = m.field("التشغيلة", "زي ما هي على العلبة", o.batch)
                d.made = m.field("تاريخ الإنتاج", "شهر/سنة، أو يوم/شهر/سنة", full(o.made), keys: .numbersAndPunctuation)
                d.exp = m.field("تاريخ الانتهاء", "شهر/سنة، أو يوم/شهر/سنة", full(o.exp), keys: .numbersAndPunctuation)
                d.price = m.field("سعر الوحدة", "كام جنيه", o.price, keys: .decimalPad)
                d.gtin = m.field("الباركود", "الرقم اللي تحت الباركود", o.gtin, keys: .numberPad)
                let origin = m.chips([("محلي", "محلي"), ("مستورد", "مستورد")], d.origin.isEmpty ? nil : d.origin) { d.origin = $0; look() }
                m.button("اختار العبوة من UPA") { self.boxes(d) { g in d.gtin.text = g; if d.origin.isEmpty { origin(g.hasPrefix("622") ? "محلي" : "مستورد") } } }
                let form = m.button("الشكل: \(d.form.ifEmptyK("اختاره"))") {}
                form.tap = { [weak form] in self.menu("الشكل الدوائي", Upa.FORMS.sorted().map { f in (f, { d.form = f; form?.text = "الشكل: \(f)"; look() }) }) }
                for b in [d.batch, d.made, d.exp, d.price, d.gtin] { b.changed = look }
            }
            look(); more.hidden = whole
            if whole { c.button("غيّر البيانات") { [weak more] in more?.hidden.toggle() } }
        }
    }

    private func addAll(_ ds: [OpenDraft], _ none: [String], _ run: Run) {
        typealias Pick = (d: OpenDraft, o: Opening)
        var all: [Pick] = [], zero: [Pick] = []
        for d in ds {
            guard let q = d.qty.whole(blank: 0) else { return toast("كمية \(d.name) محتاجة تتصلّح") }
            let o = d.now(q)
            if q > 0 && !o.missing.isEmpty { return toast("\(d.name): ناقص \(d.faults())") }
            remember(d, o); if q > 0 { all.append((d, o)) } else { zero.append((d, o)) }
        }
        func keys(_ xs: [Pick]) -> Set<String> { Set(xs.flatMap { $0.d.line.group.keys }) }
        run.left.formUnion(keys(zero)); run.left.subtract(keys(all)) // his word: they are not asked about again
        if all.isEmpty { return matchPage(run: run) }
        // the site adds to one store at a time, each with its own approval
        let s = all[0].d.store, first = all.filter { $0.d.store == s }, rest = all.filter { $0.d.store != s }, picked = all
        let again: @MainActor ([Pick]) -> [OpenDraft] = { xs in xs.map { OpenDraft($0.d.line, $0.d.name, $0.o, $0.d.store, $0.d.doubt) } }
        need(UpaPages.OPENING, "رصيد افتتاحي") { self.work {
            self.step("بتأكد إن الرصيد زي ما هو") // before the codes: the changing one lives half a minute
            if !(try await self.refresh()) { return self.toast("ما قدرتش أقرا الرصيد من UPA، فما ضفتش حاجة. جرّب تاني") }
            if !(try await self.looked()).read { return self.toast("ما قدرتش أقرا الأذونات أو الشيت، فما ضفتش حاجة. جرّب تاني") } // what a colleague changed would be added too
            let now = self.lines()
            let fit = picked.map { p -> OpenDraft in
                let l = now.first { $0.group == p.d.line.group }; var o = p.o; o.qty = l.map { Upa.moved(p.o.qty, p.d.line, $0) } ?? 0
                return OpenDraft(l ?? p.d.line, p.d.name, o, p.d.store, p.d.doubt)
            }
            let off = zip(fit, picked).filter { $0.0.from.qty != $0.1.o.qty }.map { $0.0.name }, still = fit.filter { $0.from.qty > 0 }
            if !off.isEmpty {
                if still.isEmpty { return self.matchPage(run: run) }
                return self.showOpening(still, none, run, "الرصيد اتغيّر وإنت بتكتب، فما ضفتش حاجة. الكمية اتظبطت في: \(off.joined(separator: "، ")). راجعها ودوس تاني")
            }
            let sure = fit.filter { $0.store == s }
            let same: @MainActor () -> Bool = { let ls = self.lines(); return sure.allSatisfy { d in ls.first { $0.group == d.line.group }.map { Upa.moved(d.from.qty, d.line, $0) == d.from.qty } ?? false } }
            self.codes(s, first.map { $0.o }) { fixed, changing in
                self.add(s, first.map { $0.o }, fixed, changing, same, no: { why in self.showOpening(again(picked), none, run, "ما اتضافش حاجة: \(why)") }) { rs in
                    let good = Array(rs.prefix { $0.done }); var landed = 0
                    for case let .known(q, _) in good { landed += q.lines.count }
                    let left = Array(first.dropFirst(landed)) + rest, went = Array(first.prefix(landed))
                    run.did += good; run.added.formUnion(keys(went)); for p in went { UpaCache.typed[self.key(p.o.code)] = nil }
                    var why: String? = nil, stuck = false // what stopped it, before it was sent: what he typed for the others is still right
                    if good.count < rs.count { if case let .notSent(w) = rs[good.count] { why = w } else { stuck = true } }
                    if left.isEmpty || stuck { self.resultPage(rs, 0, fresh: self.rows != nil) }
                    else { self.showOpening(again(left), none, run, "\(s.label): اتضاف \(landed) صنف ✓. \(why ?? "فاضل دول")") }
                    if left.isEmpty { try await self.match(run) }
                }
            }
        } }
    }

    /** The boxes UPA sells the item in: his gives the barcode. */
    private func boxes(_ d: OpenDraft, _ set: @escaping @MainActor (String) -> Void) {
        work {
            let a = await self.web.call(UpaDesk.SEARCH, .obj([("department_id", J(1)), ("parent_id", J(Int(d.from.code) ?? 0)), ("offset", J(0)), ("limit", J(100))]), ["id", "gen", "gtin", "vendor", "manualtradenameen"])
            if !a.ok { return self.toast("UPA ما ردّش") }
            let all = Goods.packs(a.data, d.from.code)
            if all.isEmpty { self.toast("UPA مش معرّف عبوات للصنف ده") } else { self.menu("العبوة اللي عندك", all.map { x in ("\(en(x.name))\n\(x.gtin)", { set(x.gtin) }) }) }
        }
    }

    /** The admin's two codes: the fixed one is kept in the Keychain once UPA took it, the changing one is typed every time. */
    private func codes(_ s: Depot, _ items: [Opening], _ go: @escaping @MainActor (String, String) -> Void) {
        var fixed: UpaBox? = nil, changing: UpaBox? = nil
        dialog("رصيد افتتاحي في \(s.label)", yes: "ضيف", body: { form in
            for o in items { form.note("• \(o.name): \(o.qty) · تشغيلة \(o.batch) · ينتهي \(o.exp.map { my($0) } ?? "")", .primary, 14) }
            fixed = form.field("الكود الثابت بتاع مدير النظام", "بيتحفظ مشفّر على الموبايل ده بس", code, secure: true)
            changing = form.field("الكود المتغير من Authenticator", "6 أرقام", keys: .numberPad)
        }, then: {
            guard let f = fixed, let c = changing else { return true }
            let a = f.typed, b = ArabicDigits.toAscii(c.text).trimmedK
            if a.isEmpty { f.error = "اكتبه"; return false }
            if b.isEmpty { c.error = "اكتبه"; return false }
            go(a, b); return true
        })
    }

    /** The site's own windows, one after the other, under the app's page: its codes, the items, and the four questions. Nothing is added before the last of them. */
    private func add(_ s: Depot, _ items: [Opening], _ fixed: String, _ changing: String, _ same: @escaping @MainActor () -> Bool, no: @escaping @MainActor (String) -> Void, _ then: @escaping @MainActor ([Outcome]) async throws -> Void) {
        final class Out { var rs: [Outcome]? = nil }
        need(UpaPages.OPENING, "رصيد افتتاحي") {
            let out = Out(), was = Dictionary(grouping: (self.rows ?? []).filter { $0.store == s }) { $0.code }.mapValues { $0.sum { $0.qty } } // what the quantities were made from
            self.write(then: { if let r = out.rs { try await then(r) } }) {
                self.awake(UpaPages.OPENING)
                self.step("بفتح الرصيد الافتتاحي على UPA", 5)
                let door = await self.web.opening("door", [J(s.id)]); if !door.ok { return no(door.error) }
                let name = door.data
                self.step("بكتب الكودين", 20)
                let pin = await self.web.opening("codes", [.str(fixed), .str(changing)]); if !pin.ok { return no(pin.error) }
                self.keepCode(fixed) // a refused one is not kept
                // the codes' question may have stood open for long: the colleagues' side once more, after them because the changing code lives half a minute
                if !(try await self.sheet(30)) { return no("\(self.noSheet). جرّب تاني") }
                if !same() { return no("رصيد البرنامج اتغيّر وإنت بتكتب الكود. دوس تاني والكمية هتتظبط") }
                @MainActor func at(_ few: [Opening], _ half: Int) -> Int { let k = items.firstIndex(of: few[0]) ?? 0; return 25 + 65 * (2 * k + half * few.count) / (2 * items.count) }
                let rs = await self.desk.open(s, items, was, fill: { few in
                    self.step("بملا بيانات \(few.count) من \(items.count) صنف", at(few, 0))
                    let forms: [J] = few.map { o in
                        .obj([("supply", .str(o.code)), ("gtin", .str(o.gtin)), ("batch", .str(o.batch)), ("made", .str(o.made?.iso ?? "")), ("exp", .str(o.exp?.iso ?? "")), ("price", .str(o.price)),
                              ("form", .str(o.form)), ("origin", .str(o.origin)), ("qty", J(o.qty)), ("name", .str(o.name))])
                    }
                    return await self.web.opening("fill", [name, .arr(forms)], wait: Double(60 * (few.count + 1)))
                }, act: { few, filled in
                    self.step("بعتمد إضافة \(few.count) صنف للعهدة", at(few, 1))
                    return await self.web.opening("approve", [name, J(few.count), filled.data])
                })
                if rs.count == 1, case let .notSent(why) = rs[0] { return no(why) }
                self.step("بقرا الرصيد من جديد", 95)
                if try await self.refresh() { try await self.looked() }
                out.rs = rs
            }
        }
    }
}
