import SwiftUI

/**
 * The paper «كارت الأصناف» (port of CardActivity): light rows, a tap opens one form that saves only on حفظ. The form holds
 * everything about an item, its «م» and unit in each الجرد too; الجرد-only items wait here to be completed. Shared with every phone.
 */
struct CardView: View {
    @EnvironmentObject var m: AppModel
    @State private var rows: [CardEntry] = CardTable.entries
    @State private var filter = ""
    @State private var showMissing = false
    @State private var editing: CardEdit? = nil

    var body: some View {
        let q = CardSearch.norm(filter), qDigits = ArabicDigits.normalize(filter.trimmedK)
        let waiting = missing().filter { q.isEmpty || CardSearch.norm($0.name).contains(q) }
        Page(title: "كارت الأصناف", back: { m.screen = .inventory }) {
            Text("دوس على الصنف تعدّله، وضغطة طويلة تمسحه. الإطار الأصفر = محتاج مراجعة.").font(.caption).foregroundStyle(.secondary)
            TextField("دوّر: اكتب أول الاسم أو الكود", text: $filter).textFieldStyle(.roundedBorder)
            if !waiting.isEmpty && q.isEmpty {
                Button { showMissing.toggle() } label: { Text("أصناف من الجرد ناقصها كود وسعر (\(waiting.count))  \(showMissing ? "▲" : "▼")").modifier(Wide()) }.buttonStyle(.bordered)
            }
            if showMissing || !q.isEmpty {
                ForEach(waiting, id: \.key) { s in
                    Button { editing = CardEdit(row: nil, from: s) } label: {
                        Card(tint: .orange) { Text(s.name).bold(); Text("في جرد \(s.custody.label) بس · دوس كمّل الكود والسعر").font(.caption).foregroundStyle(.secondary) }
                    }.buttonStyle(.plain)
                }
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, e in
                if q.isEmpty || CardSearch.norm(e.name).contains(q) || (!qDigits.isEmpty && e.code.contains(qDigits)) {
                    CardRow(e: e).onTapGesture { editing = CardEdit(row: e, from: nil) }
                        .contextMenu { Button("حذف", role: .destructive) { confirmDelete(e) } }
                }
            }
            Button { editing = CardEdit(row: nil, from: nil) } label: { Text("+ إضافة صنف").bold().modifier(Wide()) }.buttonStyle(.borderedProminent)
            Button {
                m.confirm("ارفع الكارت ده للكل", "الكارت اللي على الموبايل ده هيتحط مكان الكارت عند كل الزمايل. متأكد؟", yes: "ارفعه") { shareNow(force: true) }
            } label: { Text("ارفع الكارت ده للكل").modifier(Wide()) }.buttonStyle(.bordered)
        }
        .sheet(item: $editing) { ed in
            CardForm(edit: ed, stockOf: stockOf, stockNames: stockNames(),
                     delete: ed.row.map { r -> () -> Void in { editing = nil; afterSheet { confirmDelete(r) } } }
                        ?? ed.from.map { s -> () -> Void in { editing = nil; afterSheet { confirmHide(s) } } }) { saved, changes in await save(ed.row, saved, changes) }
                .environment(\.layoutDirection, .rightToLeft)
                // a swipe down by mistake no longer throws away what was typed; «إلغاء» still closes it
                .interactiveDismissDisabled()
        }
        .onAppear {
            rows = CardTable.entries
            if let key = m.cardItem { m.cardItem = nil; openItem(key) }
            shareNow()
        }
        .onChange(of: m.stockTick) { _ in if editing == nil { rows = CardTable.entries } }
    }

    /** The card row that dispenses from the الجرد item [key], or a new row started from that item. */
    func openItem(_ key: String) {
        guard let item = Custody.allCases.flatMap({ Stock.items(m.stock.all, m.stock.items, $0) }).first(where: { $0.key == key }) else { return }
        let row = rows.first { r in Custody.allCases.contains { Stock.keyFor(r.code, r.name, m.stock.all, m.stock.items, $0) == key } }
        editing = CardEdit(row: row, from: row == nil ? item : nil)
    }

    /** The الجرد items of a card row, one per custody that has it. */
    func stockOf(_ code: String, _ name: String) -> [Custody: StockItem] {
        var out: [Custody: StockItem] = [:]
        for c in Custody.allCases {
            let key = Stock.keyFor(code, name, m.stock.all, m.stock.items, c)
            if let i = Stock.items(m.stock.all, m.stock.items, c).first(where: { $0.key == key }) { out[c] = i }
        }
        return out
    }

    /** الجرد-only items (أدوية العمليات…) with no card row yet. */
    func missing() -> [StockItem] {
        Custody.allCases.flatMap { Stock.items(m.stock.all, m.stock.items, $0) }
            .filter { s in s.key.hasPrefix("x|") && !rows.contains { $0.name == s.name || Stock.itemKey("x", $0.name) == s.key } }.distinctBy { $0.name }
    }
    func stockNames() -> [String] {
        Custody.allCases.flatMap { Stock.items(m.stock.all, m.stock.items, $0) }.filter { $0.key.hasPrefix("x|") }.map { $0.name }.distinctBy { $0 }
    }

    /** «م», the unit and a new name go to the الجرد item itself on the sheet first, so its balance and movements stay where they are. */
    func save(_ row: CardEntry?, _ saved: CardEntry, _ changes: [StockItem]) async -> String? {
        for c in changes {
            let ok = await m.stock.setItem(c)
            if !ok { return "الاسم و«م» والوحدة محتاجين نت عشان الرصيد يفضل مربوط؛ ما اتحفظش حاجة في الكارت" }
        }
        var list = rows
        // a colleague's newer card may have replaced the rows while this form was open
        let at = row.flatMap { r in list.firstIndex(of: r) ?? list.firstIndex { $0.code == r.code && $0.name == r.name } }
        if let i = at { list[i] = saved } else { list.append(saved) }
        if !CardStore.save(list) { return "⚠ الكارت ما اتحفظش: الموبايل ما قدرش يحفظ (المساحة مليانة؟). فضّي مساحة وجرّب تاني" }
        rows = list; editing = nil; m.stockTick += 1
        shareNow()
        return nil
    }

    func confirmDelete(_ e: CardEntry) {
        m.confirm("حذف \(e.name.ifBlank("الصنف")) \(e.code)؟", "هيتمسح من الكارت عند كل الزمايل. رصيده وحركاته في الجرد مش هيتمسحوا.", yes: "حذف") {
            var list = rows; list.removeAll { $0 == e }
            if CardStore.save(list) { rows = list; shareNow() } else { m.log("⚠ الكارت ما اتحفظش (المساحة مليانة؟)") }
        }
    }

    /**
     * «تست»: a الجرد-only item with no card row goes off every phone, in both custodies. Only one added in the app and never
     * moved: an item of the paper book, or one with movements, stays (its balance and reports need it).
     */
    func confirmHide(_ s: StockItem) {
        let mine = m.stock.items.filter { $0.key == s.key }
        let why: String? = mine.isEmpty || StockSeed.items.contains(where: { $0.key == s.key }) ? "الصنف ده من دفتر الجرد الأصلي، مش بيتمسح."
            : Stock.live(m.stock.all).contains(where: { $0.key == s.key }) ? "الصنف ده عليه حركات في الجرد. امسح حركاته الأول من «سجل الحركات»، وبعدين امسحه."
            : nil
        if let w = why { m.ask("\(s.name) مش هيتمسح", w, [DialogButton(label: "تمام")]); return }
        m.confirm("تمسح \(s.name) خالص؟", "هيختفي من الجرد والكارت عند كل الزمايل. لو ضفته تاني بنفس الاسم هيرجع.", yes: "امسح") {
            Task {
                var ok = true
                for i in mine { let done = await m.stock.hide(i, by: Names.by); if !done { ok = false } }
                m.log(ok ? "اتمسح ✓" : "⚠ ما اتمسحش: الموبايل ما قدرش يحفظ")
                m.stockTick += 1
            }
        }
    }

    /** Sends an edit at once, or shows a newer card from another phone. Offline: the edit waits and goes with the next call. */
    func shareNow(force: Bool = false) {
        Task {
            switch await CardStore.share(force: force) {
            case .GOT: rows = CardTable.entries
            case .CONFLICT: rows = CardTable.entries; m.cardConflictNote()
            case .SENT: if force { m.log("الكارت اترفع للكل ✓") }
            case .OFFLINE: if force { m.log("مفيش نت؛ ما اترفعش") }
            case .SAME: break
            }
        }
    }
}

struct CardEdit: Identifiable { let id = UUID(); var row: CardEntry?; var from: StockItem? }

/** Read-only summary of one card row. */
struct CardRow: View {
    let e: CardEntry
    var body: some View {
        let months = (1...3).map { e.packsFor($0).map { "\($0)" } ?? "—" }.joined(separator: " / ")
        Card(tint: e.needsReview ? .orange : .clear) {
            HStack { Text(e.name.ifBlank("بدون اسم")).bold(); Spacer(); Text(e.code.ifBlank("بدون كود")).foregroundStyle(e.code.isBlankK ? Color.orange : Color.secondary) }
            Text("علبة \(e.unitsPerStrip) وحدة · بعد ٧٪ \(e.packPrice?.plain ?? "—") ج · علب ١/٢/٣ شهور: \(months)").font(.subheadline)
            Text(!e.priceDate.isBlankK ? "السعر من \(e.priceDate)" + (e.linkKey.isBlankK ? "" : " · مربوط بإذن") : "مش مربوط بإذن مسعّر").font(.caption).foregroundStyle(.secondary)
        }.contentShape(Rectangle())
    }
}

/** One form for add and edit; nothing is saved until حفظ. */
struct CardForm: View {
    let edit: CardEdit
    let stockOf: (String, String) -> [Custody: StockItem]
    let stockNames: [String]
    let delete: (() -> Void)?
    let save: (CardEntry, [StockItem]) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var code = ""
    @State private var before = ""
    @State private var after = ""
    @State private var units = ""
    @State private var months = ["", "", ""]
    @State private var serial: [Custody: String] = [:]
    @State private var unit: [Custody: String] = [:]
    @State private var error: String? = nil
    @State private var saving = false
    @State private var loaded = false

    var base: CardEntry {
        let fromCode = edit.from?.key.components(separatedBy: "|").first ?? ""
        return edit.row ?? CardEntry(fromCode == "x" ? "" : fromCode, edit.from?.name ?? "", nil, 10)
    }
    var known: [Custody: StockItem] {
        if edit.row == nil && edit.from == nil { return [:] }
        let fromCode = edit.from?.key.components(separatedBy: "|").first
        return stockOf(fromCode ?? base.code, base.name)
    }

    var body: some View {
        NavigationView {
            Form {
                if let e = error { Text(e).foregroundStyle(.red) }
                Section("اسم الصنف") {
                    TextField("هنا هتكتب اسم الصنف وحجمه، مثلاً: إزماتك 10 قرص", text: $name)
                    // a الجرد-only item (أدوية العمليات…) is offered while typing; picking it links the two by the same name
                    let q = name.trimmedK
                    if q.count >= 2 {
                        ForEach(stockNames.filter { $0.contains(q) && $0 != q }.prefix(5), id: \.self) { s in
                            Button("من الجرد: \(s)") { name = s }.foregroundStyle(.green)
                        }
                    }
                }
                Section("كود الموقع") { TextField("هنا هتكتب كود الصنف على موقع القرارات", text: $code).keyboardType(.numberPad).modifier(Digits()) }
                Section("سعر العلبة قبل ٧٪") {
                    TextField("السعر من غير الـ ٧٪؛ التاني بيتحسب لوحده", text: Binding(get: { before }, set: { v in
                        before = v; after = num(v).map { ($0 * CardEntry.VAT).halfUp(4).plain } ?? "" })).keyboardType(.decimalPad).modifier(Digits())
                }
                Section("سعر العلبة بعد ٧٪") {
                    TextField("السعر بالـ ٧٪؛ التاني بيتحسب لوحده", text: Binding(get: { after }, set: { v in
                        after = v; before = num(v).map { ($0 / CardEntry.VAT).halfUp(4).plain } ?? "" })).keyboardType(.decimalPad).modifier(Digits())
                }
                Section("وحدات في العلبة (قرص/أمبول)") { TextField("كام قرص في الشريط؛ الأمبول والفيال = 1", text: $units).keyboardType(.numberPad).modifier(Digits()) }
                Section("عدد العلب (علب مش أقراص) لشهر / لشهرين / لـ ٣ شهور") {
                    ForEach(0..<3, id: \.self) { i in
                        TextField(["كام شريط أو علبة لشهر واحد", "كام شريط أو علبة لشهرين", "كام شريط أو علبة لـ ٣ شهور"][i], text: $months[i]).keyboardType(.numberPad).modifier(Digits())
                    }
                }
                Section {
                    Text("سيب العهدة اللي الصنف مش فيها فاضية. الرصيد نفسه بيتعدّل من شاشة الجرد بس.").font(.caption).foregroundStyle(.secondary)
                    ForEach(Custody.allCases, id: \.self) { c in
                        TextField("م (المسلسل) — \(c.label)", text: Binding(get: { serial[c] ?? "" }, set: { serial[c] = $0 })).keyboardType(.numberPad).modifier(Digits())
                        TextField("الوحدة — \(c.label): شريط، باتش، سرنجة", text: Binding(get: { unit[c] ?? "" }, set: { unit[c] = $0 }))
                    }
                } header: { Text("بيانات الجرد") }
                // delete in plain sight too, not only by a long press
                if let d = delete { Section { Button("امسح الصنف", role: .destructive) { d() } } }
            }
            .navigationTitle(edit.row == nil ? "صنف جديد" : "تعديل الصنف").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("إلغاء") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("حفظ") { submit() }.disabled(saving) }
            }
            .onAppear(perform: fill)
        }
    }

    func num(_ s: String) -> Decimal? { let t = ArabicDigits.normalizeDecimal(s); return t.isEmpty ? nil : Decimal(exact: t)?.halfUp(4) }

    func fill() {
        if loaded { return }; loaded = true
        let e = base
        name = e.name; code = e.code; units = "\(e.unitsPerStrip)"
        before = e.priceBeforeVat?.plain ?? ""; after = e.packPrice?.plain ?? ""
        months = (1...3).map { e.packsFor($0).map { "\($0)" } ?? "" }
        for (c, i) in known { serial[c] = i.serial.map { "\($0)" } ?? ""; unit[c] = i.unit }
    }

    func submit() {
        let e = base
        let n = name.trimmedK, c = ArabicDigits.normalize(code).trimmedK
        if n.isEmpty && c.isEmpty { error = "اكتب اسم أو كود"; return }
        let price = num(after)
        var packs: [Int: Int] = [:]
        if let e = ([units] + months).filter({ !$0.isBlankK }).compactMap({ ArabicDigits.wholeError($0) }).first { error = "العلب والوحدات: " + e; return }
        for i in 0..<3 { if let v = ArabicDigits.whole(months[i]) { packs[i + 1] = v } }
        // 5171 (3/12): 30/60/90 typed as tablets → 90 boxes × 30 = 2700 tablets on the site
        let u = ArabicDigits.whole(units) ?? e.unitsPerStrip
        if u == 0 { error = "وحدات في العلبة لازم 1 أو أكتر"; return }
        if u > 1, let m1 = packs[1], m1 >= u { error = "دي علب مش أقراص: \(m1) قرص = \(m1 / u) علبة"; return }
        let changedPrice = price != e.packPrice
        var saved = e
        saved.name = n; saved.code = c; saved.packPrice = price; saved.packsByMonths = packs; saved.needsReview = false
        saved.unitsPerStrip = u > 0 ? u : e.unitsPerStrip
        // a hand-typed price wins over any priced note older than today
        if changedPrice { saved.priceDate = Day.today().iso }
        let k = known
        let changes: [StockItem] = Custody.allCases.compactMap { cu in
            let s = Int(ArabicDigits.normalize(serial[cu] ?? "")), un = (unit[cu] ?? "").trimmedK
            if let old = k[cu] {
                var x = old; x.name = n.ifBlank(old.name); x.serial = s; x.unit = un.ifBlank(old.unit)
                return x == old ? nil : x
            }
            if (s == nil && un.isEmpty) || n.isEmpty { return nil }
            var x = stockOf(c, n)[cu] ?? StockItem(Stock.itemKey(c.ifBlank("x"), n), cu, n, Stock.defaultUnit(u))
            x.name = n; x.serial = s ?? x.serial; x.unit = un.ifBlank(x.unit)
            return x
        }
        saving = true; error = nil
        Task { error = await save(saved, changes); saving = false }
    }
}
