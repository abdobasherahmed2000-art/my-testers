import SwiftUI

extension UpaModel {
    /** The app's items of the open custody under a search box. [say]: the line under the name, and whether it needs him. */
    private func itemList(_ box: UpaBox, _ order: (StockItem) -> Int, _ say: @escaping @MainActor (StockItem) -> (String, Bool), _ tap: @escaping @MainActor (StockItem) -> Void) {
        let all = Stock.items(sync.all, sync.items, custody).map { ($0, order($0)) }.sortedStable { $0.1 < $1.1 }.map { $0.0 }
        let search = box.field("", "دوّر على صنف"), list = box.column(), label = custody.label
        let show: Act = { [weak search, weak list] in
            guard let q = search?.text, let l = list else { return }
            l.kids = []
            let found = q.isBlankK ? all : CardSearch.items(q, all)
            if found.isEmpty { l.note("مفيش صنف بالاسم ده في عهدة \(label)", .orange, 14) }
            for i in found { let (text, look) = say(i); l.card(look ? .orange : .clear, tap: { tap(i) }) { c in c.note("\(i.name)  ←", .primary, 15, bold: true); c.note(text, look ? .orange : .secondary) } }
        }
        show(); search.changed = show
    }

    func linkPage() {
        page("ربط الأصناف — \(custody.label)", { self.home() }) { box in
            let links = Dictionary(store.links.filter { $0.custody == custody }.map { ($0.key, $0) }) { a, _ in a }, bal = Stock.balances(sync.all, custody)
            for rs in reviewed().loose {
                let code = rs[0].code, name = rs[0].name
                box.card(.orange) { c in
                    c.note(en(name), .primary, 15, bold: true); c.note("\(rs.sum { $0.qty }) على UPA ومش مربوط بصنف في البرنامج", .orange)
                    c.main("اربطه بصنف") { self.whose(code, self.store.names[code] ?? name, { self.linkPage() }) { self.linkPage() } }
                }
            }
            func lost(_ i: StockItem) -> Bool { links[i.key] == nil && (bal[i.key] ?? 0) != 0 }
            itemList(box, { lost($0) ? 0 : links[$0.key] == nil ? 1 : 2 }, { i in
                guard let l = links[i.key] else { return ("مش مربوط · رصيده \(bal[i.key].map { "\($0)" } ?? "—") \(i.unit)", (bal[i.key] ?? 0) != 0) }
                if l.codes.isEmpty { return ("مش موجود على UPA", false) }
                return ("كود \(l.codes.map { bare($0) }.joined(separator: " + "))" + (l.units == 1 ? "" : " · ال\(i.unit) = \(l.units) على UPA"), false)
            }) { self.linkMenu($0, links[$0.key]) }
        }
    }

    private func save(_ l: UpaLink, _ then: Act) { saved(store.link(l)) { self.brought[self.custody] = nil; then() } }

    /** How many of UPA's units one of ours holds is his to say; the card knows it already. [new]: the number he links now, named so that a wrong press is seen; what is not a strip is one there too. */
    private func units(_ i: StockItem, _ codes: [String], new: String? = nil, _ then: @escaping Act) {
        let c = custody
        let units = store.links.first { $0.custody == c && $0.key == i.key && !$0.codes.isEmpty }?.units ?? Upa.pack(c, i.key, CardTable.entries)
        let ask = !(new != nil && units == 1 && i.unit != Stock.STRIP)
        var n: UpaBox? = nil
        let keep: @MainActor (Int) -> Void = { x in self.save(UpaLink(c, i.key, codes.distinctK(), x), then) }
        dialog(i.name, yes: new == nil ? "احفظ" : "اربطه", body: { form in
            if let x = new {
                form.note("على UPA: \(en(store.names[x] ?? rows?.first { $0.code == x }?.name ?? ""))\nكود \(bare(x))", .primary, 15)
                let old = codes.filter { $0 != x }
                if !old.isEmpty {
                    let them = old.map { "\(en(store.names[$0] ?? "")) (كود \(bare($0)))" }.joined(separator: "، ")
                    form.note("⚠ \(i.name) مربوط أصلًا بـ \(them). الرصيدين هيتحسبوا صنف واحد ويتخصموا سوا، فاربط بس لو نفس الدوا ونفس التركيز", .orange, 14)
                }
            }
            if ask { n = form.qty("ال\(i.unit) الواحد فيه كام وحدة على UPA (مش السعر)", "مثلاً 10 لو الشريط فيه 10 أقراص", "\(units)") }
        }, then: {
            var x = units
            if let b = n { guard let v = b.whole() else { return false }; if v <= 0 { b.error = "لازم رقم أكبر من صفر"; return false }; x = v }
            // a slip like 710 for 10 would take 71 times too much off UPA
            if x > 100 && x != units {
                self.sure("\(x) وحدة في ال\(i.unit) الواحد؟", "الرقم ده كبير. لو غلط، الخصم من UPA هيطلع غلط.", yes: "صح، احفظ") { self.dialogs = []; keep(x) }
                return false
            }
            keep(x); return true
        })
    }

    /** [then]: the page he came from, once the link is changed. */
    func linkMenu(_ i: StockItem, _ l: UpaLink?, _ then: Act? = nil) {
        let then = then ?? { self.linkPage() }, c = custody
        let old = l.flatMap { $0.codes.isEmpty ? nil : $0 }
        let off: Act = { self.save(UpaLink(c, i.key, [], l?.units ?? 1), then) }
        guard let k = old else { return menu(i.name, [("اربطه بصنف على UPA", { self.codePage(i, [], then) }), ("مش موجود على UPA", off)]) }
        var all: [(String, Act)] = [("ضيف كود تاني لنفس الصنف", { self.codePage(i, k.codes, then) }), ("غيّر الكود", { self.codePage(i, [], then) })]
        if k.codes.count > 1 { all.append(("شيل كود منهم", { self.drop(i, k, then) })) }
        all.append(("غيّر عدد الوحدات", { self.units(i, k.codes, then) }))
        all.append(("فك الربط (مش موجود على UPA)", { self.sure("تفك الربط؟", "\(i.name) مش هيتحسب على UPA لحد ما تربطه تاني.", yes: "فكّه", off) }))
        menu(i.name, all)
    }
    private func drop(_ i: StockItem, _ l: UpaLink, _ then: @escaping Act) {
        menu("شيل كود من \(i.name)", l.codes.map { x in
            let name = "\(en(store.names[x] ?? "")) (كود \(bare(x)))"
            return (name, { self.sure("تشيل الكود ده؟", "\(name) مش هيتحسب مع \(i.name) تاني", yes: "شيله") { self.save(UpaLink(l.custody, l.key, l.codes.filter { $0 != x }, l.units), then) } })
        })
    }

    /** UPA's number for the app's item [i]: what is in his stores, the likely ones first, and a search in UPA's catalogue. [old]: numbers it keeps. */
    private func codePage(_ i: StockItem, _ old: [String], _ then: @escaping Act, _ found: [(code: String, name: String)] = []) {
        page("\(i.name) على UPA", then) { box in
            let mine = store.links.filter { $0.custody == custody }, used = Set(mine.flatMap { $0.codes }), keys = Set(items.keys)
            @MainActor func offer(_ code: String, _ name: String, _ about: String) {
                box.card(tap: {
                    if self.store.names[code] == nil && !code.hasPrefix("g") { _ = self.store.learn(code, code, name) }
                    self.units(i, old + [code], new: code, then)
                }) { c in c.note("\(en(name))  ←", .primary, 15, bold: true); c.note(about) }
            }
            let search = box.field("", "الاسم التجاري، أو بالعربي، أو الباركود، أو الكود")
            box.button("دوّر في كتالوج UPA") {
                let q = search.typed; if q.count < 3 { return self.toast("اكتب 3 حروف على الأقل") }
                self.work {
                    guard let xs = await self.catalogue(q) else { return self.toast("UPA ما ردّش على البحث") }
                    if xs.isEmpty { self.toast("مفيش صنف كده. جرّب الاسم التجاري، مش المادة الفعالة") } else { self.codePage(i, old, then, xs) }
                }
            }
            for (code, name) in found { offer(code, name, "كود \(code)" + (used.contains(code) ? " · مربوط بصنف" : "")) }
            box.note("اللي في مخازنك على UPA", .primary, 15, bold: true)
            let mineHere = (rows ?? []).filter { !old.contains($0.code) }.groupedK { $0.code }.map { g -> (rs: [UpaRow], rank: Int) in
                let r = g.all[0], good = Upa.fits(store.names[r.code] ?? r.name, mine, store.names, CardTable.entries, keys).contains { $0.contains(i.key) }
                return (g.all, good ? 0 : used.contains(r.code) ? 2 : 1)
            }
            for (rs, rank) in mineHere.sortedStable(by: { $0.rank < $1.rank }) {
                var about = "\(rs.sum { $0.qty }) · كود \(bare(rs[0].code))"
                if rank == 0 { about += " · غالبًا هو ده" }
                if used.contains(rs[0].code) { about += " · مربوط بصنف" }
                offer(rs[0].code, rs[0].name, about)
            }
        }
    }
    /** UPA's supply items by brand, Arabic name, barcode or number; it does not find a generic name. */
    private func catalogue(_ q: String) async -> [(code: String, name: String)]? {
        let n = ArabicDigits.toAscii(q), digits = n.allSatisfy { ("0"..."9").contains($0) }
        let by: (String, J) = !digits ? ("name", .str(q)) : n.count > 11 ? ("gtin", .str(n)) : ("parent_id", J(Int(n) ?? 0))
        let a = await web.call(UpaDesk.SEARCH, .obj([("department_id", J(1)), by, ("offset", J(0)), ("limit", J(50))]), ["id", "gen"])
        return a.ok ? Goods.families(a.data) : nil
    }

    /** Which item of the app UPA's number [code] is. */
    func whose(_ code: String, _ name: String, _ back: @escaping Act, _ then: @escaping Act) {
        page("ده أنهي صنف؟", back) { box in
            let mine = store.links.filter { $0.custody == custody }
            let fit = Set(Upa.fits(name, mine, store.names, CardTable.entries, Set(items.keys)).flatMap { $0 }), taken = Set(mine.filter { !$0.codes.isEmpty }.map { $0.key })
            box.note(en(name), .primary, 16, bold: true); box.note("كود \(bare(code)) على UPA")
            box.note("لو صنف جديد: ضيفه في «الجرد» الأول، وارجع اربطه")
            itemList(box, { fit.contains($0.key) ? 0 : 1 }, { (fit.contains($0.key) ? "غالبًا هو ده" : taken.contains($0.key) ? "مربوط بكود تاني" : "مش مربوط", false) }) { i in
                self.units(i, (mine.first { $0.key == i.key }?.codes ?? []) + [code], new: code, then)
            }
        }
    }
}
/** The number as he reads it: «g» only says that it is a barcode. */
func bare(_ code: String) -> String { code.hasPrefix("g") ? String(code.dropFirst()) : code }
