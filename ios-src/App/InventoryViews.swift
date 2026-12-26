import SwiftUI
import PDFKit

/** The screens of الجرد (port of InventoryActivity's pages). Sheets close before any alert opens: an alert can't show over a sheet. */
enum InvPage: Equatable { case home, tamheedi(Day), month(YearMonth, Custody), poor(Day) }

enum InvSheet: Identifiable {
    case cart(Move, Day, [CartLine])
    case pickFirst
    case first(StockItem)
    case day
    case month(String)
    case months
    case header
    case before(YearMonth)
    case rowEdit(Int?, StatementRow)
    case pickForSheet
    case share([URL])
    var id: String {
        switch self {
        case .cart: return "cart"; case .pickFirst: return "pickFirst"; case .first: return "first"; case .day: return "day"
        case .month(let w): return "month" + w; case .months: return "months"; case .header: return "header"; case .before: return "before"
        case .rowEdit: return "rowEdit"; case .pickForSheet: return "pickForSheet"; case .share: return "share"
        }
    }
}

struct CartLine: Identifiable { let id = UUID(); var item: StockItem; var qty: Int }

/** Runs [f] after the open sheet has closed. */
func afterSheet(_ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: f) }

struct InventoryView: View {
    @EnvironmentObject var m: AppModel
    private var custody: Custody { m.invCustody }
    @State var page: InvPage = .home
    @State var sheet: InvSheet? = nil
    @State var monthRows: [StatementRow] = []
    @State var closeRows = true

    var body: some View {
        Group {
            switch page {
            case .home: InvHome(custody: $m.invCustody, page: $page, sheet: $sheet)
            case .tamheedi(let d): TamheediPage(custody: custody, day: d, page: $page, sheet: $sheet)
            case .poor(let d): PoorPage(custody: custody, day: d, back: { page = d == Day.today() ? .home : .tamheedi(d) })
            case .month(let mo, let c): MonthPage(month: mo, custody: c, rows: $monthRows, close: $closeRows, page: $page, sheet: $sheet)
            }
        }
        .sheet(item: $sheet) { s in sheetView(s).environmentObject(m).environment(\.layoutDirection, .rightToLeft) }
        .onAppear {
            if m.invMonthEnd, let mo = m.monthEndDue { m.invMonthEnd = false; monthEnd(mo) }
            // beside the running step, not in its place: what is typed meanwhile is never refused
            Task {
                // December 2026 from the paper: only on a sheet with no movement at all, never over a running one
                let answered = await m.stock.refresh()
                if StockSeed.due(Day.today(), refreshed: answered, known: m.stock.all) { _ = await m.stock.add(StockSeed.movements(by: Names.by.ifBlank("دفتر ٤٤"))) }
                m.stockTick += 1
            }
        }
    }

    @ViewBuilder func sheetView(_ s: InvSheet) -> some View {
        switch s {
        case .cart(let type, let day, let lines):
            CartSheet(type: type, custody: custody, day: day, lines: lines, choices: m.stockChoices(custody)) { ls in
                sheet = nil
                afterSheet {
                    // «رجوع» on the warning brings the typed list back
                    m.record(type, custody, ls.map { ($0.item, $0.qty) }, day: day, back: { afterSheet { sheet = .cart(type, day, ls) } }) {
                        if type == .COUNT { for l in ls { m.invCounts[l.item.key] = nil } }
                    }
                }
            }
        case .pickFirst:
            ItemPicker(title: "الشهر الأول: اختار الصنف", items: m.stockChoices(custody)) { i in sheet = nil; afterSheet { sheet = .first(i) } }
        case .first(let item):
            FormSheet(title: "الشهر الأول: \(item.name)", fields: [
                FormField("رصيد أول الشهر", "كام \(item.unit) كانوا يوم 1 في الشهر"),
                FormField("الوارد لحد النهارده", "كام \(item.unit) وصلوا من أول الشهر (فاضي = مفيش)"),
                FormField("العد الفعلي النهارده", "كام \(item.unit) على الرف دلوقتي"),
            ], ok: "سجّل") { v in
                guard let o = ArabicDigits.whole(v[0]), let n = ArabicDigits.whole(v[2]), let i = v[1].isBlankK ? 0 : ArabicDigits.whole(v[1]) else {
                    return ArabicDigits.wholeError(v[0]).map { "رصيد أول الشهر: " + $0 } ?? ArabicDigits.wholeError(v[2]).map { "العد: " + $0 } ?? "الوارد: " + (ArabicDigits.wholeError(v[1]) ?? "")
                }
                sheet = nil
                afterSheet { m.firstMonth(custody, item, open: o, incoming: i, count: n) }
                return nil
            }
        case .day:
            DaySheet { d in sheet = nil; page = .tamheedi(d) }
        case .month(let what):
            MonthPick(months: m.monthsKnown()) { mo in
                sheet = nil
                if what == "statement" { monthRows = m.monthRows(mo, custody); closeRows = true; page = .month(mo, custody) }
                else { afterSheet { m.beneficiaries(mo) { b in sheet = .before(b) } } }
            }
        case .months:
            MonthsPick(months: m.monthsKnown()) { ms in sheet = nil; afterSheet { sheet = .share([m.averageReport(ms, custody)]) } }
        case .header:
            FormSheet(title: "رأس البيان والتوقيعات", fields: m.reportHeader.map { FormField("سطر فوق البيان", "سطر يتكتب فوق البيان (المديرية، الإدارة…)", $0, number: false) } +
                      zip(["مين بيمضي يمين", "مين بيمضي في النص", "مين بيمضي شمال"], m.reportSigns).map { FormField("كلمة التوقيع", $0.0, $0.1, number: false) }, ok: "احفظ") { v in
                var values: [String: String] = [:]
                for i in 0..<3 { values["header\(i)"] = v[i].trimmedK; values["sign\(i)"] = v[3 + i].trimmedK }
                m.stageAndFlush(values); sheet = nil; return nil
            }
        case .before(let mo):
            FormSheet(title: "عدد قبل البرنامج", note: "عدد التذاكر اللي اتكتبت على الورق قبل ما البرنامج يشتغل",
                      fields: AppModel.BENEF_NAMES.indices.map { i in FormField(AppModel.BENEF_NAMES[i], "كام تذكرة قبل البرنامج", m.benefBefore(mo, i) > 0 ? "\(m.benefBefore(mo, i))" : "") }, ok: "احفظ") { v in
                if let e = v.filter({ !$0.isBlankK }).compactMap({ ArabicDigits.wholeError($0) }).first { return e }
                var values: [String: String] = [:]
                for i in v.indices { values["benef|\(mo)|\(i)"] = String(ArabicDigits.whole(v[i]) ?? 0) }
                m.stageAndFlush(values); sheet = nil
                afterSheet { m.beneficiaries(mo) { b in sheet = .before(b) } }
                return nil
            }
        case .rowEdit(let index, let r):
            FormSheet(title: "للورقة بس", fields: [
                FormField("اسم الصنف", "اسم الصنف زي ما هيتطبع", r.item.name, number: false), FormField("رصيد", "رصيد أول الشهر", "\(r.opening)"),
                FormField("وارد", "اللي وصل في الشهر", "\(r.incoming)"), FormField("منصرف", "اللي اتصرف في الشهر", "\(r.out)"),
            ], ok: "تمام") { v in
                // a balance that is already below zero stays as it is unless it is changed
                let olds = [r.opening, r.incoming, r.out]
                if let e = (0..<3).compactMap({ i in v[i + 1].isBlankK || v[i + 1].trimmedK == "\(olds[i])" ? nil : ArabicDigits.wholeError(v[i + 1]) }).first { return e }
                func n(_ s: String, _ old: Int) -> Int { ArabicDigits.whole(s) ?? old }
                var item = r.item; item.name = v[0].trimmedK.ifBlank(r.item.name)
                let row = StatementRow(item: item, opening: n(v[1], r.opening), incoming: n(v[2], r.incoming), out: n(v[3], r.out))
                if let i = index { monthRows[i] = row }
                else { monthRows = (monthRows + [row]).sortedStable { ($0.item.serial ?? Int.max, $0.item.name) < ($1.item.serial ?? Int.max, $1.item.name) } }
                sheet = nil; return nil
            }
        case .pickForSheet:
            ItemPicker(title: "ضيف صنف للورقة", items: m.stockChoices(custody)) { item in
                sheet = nil
                if monthRows.contains(where: { $0.item.key == item.key }) { m.log("\(item.name) موجود في الورقة"); return }
                guard case .month(let mo, let c) = page else { return }
                let known = Stock.statement(m.stock.all, m.stock.items, c, mo).first { $0.item.key == item.key } ?? StatementRow(item: item, opening: 0, incoming: 0, out: 0)
                afterSheet { sheet = .rowEdit(nil, known) }
            }
        case .share(let urls):
            ShareSheet(items: urls)
        }
    }

    /** Month end: the report of the month that ended, ready to send; he presses send. */
    func monthEnd(_ mo: YearMonth) {
        let kidney = m.stock.all.contains { $0.custody == .KIDNEY && YearMonth($0.day) == mo }
        m.ask("تقرير شهر \(StockPdf.monthName(mo)) جاهز", "المنصرف الشهري والتمهيدي للنفقة\(kidney ? " والكلى" : ""). تبعته؟", [
            DialogButton(label: "ابعت") {
                // sent by one phone = done for all of them
                m.stageAndFlush(["reported|\(mo)": Names.by.ifBlank("—")])
                var urls = [m.monthReport(mo, .NAFAQA), m.monthTamheedi(mo, .NAFAQA)]
                if kidney { urls += [m.monthReport(mo, .KIDNEY), m.monthTamheedi(mo, .KIDNEY)] }
                sheet = .share(urls)
            },
            DialogButton(label: "شوفه الأول") { monthRows = m.monthRows(mo, .NAFAQA); closeRows = true; page = .month(mo, .NAFAQA) },
            DialogButton(label: "بعدين", role: .cancel),
        ])
    }
}

// MARK: main page

struct InvHome: View {
    @EnvironmentObject var m: AppModel
    @Binding var custody: Custody
    @Binding var page: InvPage
    @Binding var sheet: InvSheet?
    @State private var query = ""
    @State private var allOpen = false

    var body: some View {
        let bal = Stock.balances(m.stock.all, custody)
        let items = Stock.items(m.stock.all, m.stock.items, custody)
        Page(title: "الجرد", back: { m.leaveTyped(m.invCounts) { m.invCounts = [:]; m.screen = .search } }) {
            TextField("دوّر على صنف: اكتب أول الاسم أو الكود", text: $query).textFieldStyle(.roundedBorder)
            if !query.isBlankK {
                let hits = Array(CardSearch.items(query, items).prefix(8))
                if hits.isEmpty { Text("مفيش صنف بالاسم ده في \(custody.label)").font(.footnote).foregroundStyle(.secondary) }
                ForEach(hits, id: \.key) { BalanceRow(item: $0, bal: bal[$0.key]) { itemMenu($0) } }
            }
            HStack { ForEach(Custody.allCases, id: \.self) { c in Chip(text: c.label, color: c == custody ? .green : .secondary) { if c != custody { m.leaveTyped(m.invCounts) { m.invCounts = [:]; custody = c } } } } }
            Text(!m.stock.configured ? "الشيت لسه مش متوصل في النسخة دي" : !m.stock.queue.isEmpty ? "مستني النت: \(m.stock.queue.count) حركة لسه ما اترفعتش" : "متزامن مع الشيت")
                .font(.footnote).foregroundStyle(m.stock.queue.isEmpty && m.stock.configured ? Color.secondary : Color.orange)
            if m.stock.unreadRows > 0 {
                Text("⚠ \(m.stock.unreadRows) صف في الشيت ما اتقراش (حد عدّل فيه بإيده؟)، فالأرصدة من غيره. راجع الشيت").font(.footnote).foregroundStyle(.orange)
            }
            #if UPA
            UpaButton(custody: custody)
            #endif
            // «جرد اليوم» and «كل الأصناف» together in one «الجرد» box, each folded
            let shown = items.filter { bal[$0.key] != nil }
            Card(tint: .green) {
                Text("الجرد").font(.headline).foregroundStyle(.green)
                TodayCount(custody: custody, bal: bal, items: items, counts: $m.invCounts, open: itemMenu) { lines in sheet = .cart(.COUNT, Day.today(), lines) }
                Button { allOpen.toggle() } label: { Text("كل الأصناف (\(shown.count))  \(allOpen ? "▲" : "▼")").modifier(Wide()) }.buttonStyle(.bordered)
                if allOpen {
                    Text("دوس على أي صنف تشوف حركاته أو تعدّله").font(.footnote).foregroundStyle(.secondary)
                    if shown.isEmpty { Text("لسه مفيش رصيد افتتاحي؛ الجرد بيبدأ بعده").font(.footnote).foregroundStyle(.secondary) }
                    ForEach(shown, id: \.key) { BalanceRow(item: $0, bal: bal[$0.key]) { itemMenu($0) } }
                }
            }

            Text("حركات").font(.headline).padding(.top, 8)
            Pair("رصيد افتتاحي", { cart(.OPEN) }, "الشهر الأول", { named { sheet = .pickFirst } })
            Pair("وارد", { cart(.IN) }, "صرف يدوي", { cart(.MANUAL) })
            if custody == .NAFAQA { Pair("غير القادرين", { named { page = .poor(Day.today()) } }, "تسوية", { cart(.COUNT) }) }
            else { Pair("تسوية", { cart(.COUNT) }, nil, {}) }
            Pair("بيانات الأصناف وإضافة صنف (الكارت)", { m.cardItem = nil; m.screen = .card }, nil, {})

            Text("تقارير").font(.headline).padding(.top, 8)
            Pair("التمهيدي", { sheet = .day }, "المنصرف الشهري", { sheet = .month("statement") })
            Pair("متوسط الاستهلاك", { let n = m.monthsKnown().count; if n < 3 { m.log("متوسط الاستهلاك محتاج 3 شهور مسجلين، والموجود \(n)") } else { sheet = .months } }, "بيان المنتفعين", { sheet = .month("benef") })

            Text("إعدادات الجرد").font(.headline).padding(.top, 8)
            Pair("اسمك: \(Names.by.ifBlank("—"))", { m.askName() }, "رأس البيان والتوقيعات", { sheet = .header })
            Pair("مسح شهر قديم", { m.deleteMonth() }, "حدّث من الشيت", { m.job { m.log(await m.stock.refresh() ? "اتحدث ✓" : "مفيش نت"); m.stockTick += 1 } })
        }
    }

    func named(_ f: @escaping () -> Void) { if Names.by.isBlankK { m.askName(f) } else { f() } }
    func cart(_ t: Move) { named { sheet = .cart(t, Day.today(), []) } }

    func itemMenu(_ item: StockItem) {
        m.ask(item.name, "", [
            DialogButton(label: "جرد الصنف: اكتب العدد اللي على الرف") {
                m.show(Prompt(title: "\(item.name) — العد الفعلي", placeholder: "كام \(item.unit) على الرف دلوقتي", ok: { t in
                    if let q = ArabicDigits.whole(t) { cartWith(item, q) }
                }, cancel: {}, wrong: Prompt.needsNumber))
            },
            DialogButton(label: "سجل الحركات (تعديل / مسح)") { m.movesDialog(custody, item.key, nil) },
            DialogButton(label: "بيانات الصنف من الكارت") { m.cardItem = item.key; m.screen = .card },
            DialogButton(label: "رجوع", role: .cancel),
        ])
    }
    func cartWith(_ item: StockItem, _ q: Int) { named { sheet = .cart(.COUNT, Day.today(), [CartLine(item: item, qty: q)]) } }
}

struct Pair: View {
    let a: String, fa: () -> Void, b: String?, fb: () -> Void
    init(_ a: String, _ fa: @escaping () -> Void, _ b: String?, _ fb: @escaping () -> Void) { self.a = a; self.fa = fa; self.b = b; self.fb = fb }
    var body: some View {
        HStack {
            Button(action: fa) { Text(a).modifier(Wide()) }.buttonStyle(.bordered)
            if let b = b { Button(action: fb) { Text(b).modifier(Wide()) }.buttonStyle(.bordered) }
        }
    }
}

/** One item: «م», name and balance; a tap opens its menu. */
struct BalanceRow: View {
    let item: StockItem, bal: Int?
    let tap: (StockItem) -> Void
    var body: some View {
        Button { tap(item) } label: {
            HStack {
                Text(item.serial.map { "\($0)" } ?? "").font(.footnote).foregroundStyle(.secondary).frame(width: 30, alignment: .leading)
                Text(item.name)
                Spacer()
                Text(bal.map { rtl("\($0) \(item.unit)") } ?? "من غير رصيد").bold(bal != nil)
                    .foregroundStyle(bal == nil ? Color.secondary : bal! <= 0 ? Color.red : Color.primary)
            }.padding(12).background(RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemBackground)))
        }.buttonStyle(.plain)
    }
}

/**
 * «جرد اليوم»: only what went out today, each with a box for the count on the shelf. 1.6.36: when every count equals the
 * balance, a short thanks and the page stays; only the items that differ go to «تسوية».
 */
struct TodayCount: View {
    @EnvironmentObject var m: AppModel
    let custody: Custody, bal: [String: Int], items: [StockItem]
    @Binding var counts: [String: String]
    let open: (StockItem) -> Void
    let settle: ([CartLine]) -> Void
    /** Folds like «كل الأصناف»; closed when the screen opens. */
    @State private var isOpen = false
    var body: some View {
        let day = Day.today()
        let keys = Stock.dispensedOn(m.stock.all, custody, day).filter { bal[$0] != nil } // no opening balance = nothing to count against
        let out = Dictionary(Stock.tamheedi(m.stock.all, custody, day).map { ($0.key, $0.total) }, uniquingKeysWith: { a, _ in a })
        let rows = keys.compactMap { k in items.first { $0.key == k } }
        Button { isOpen.toggle() } label: { Text("جرد اليوم (\(keys.count))  \(isOpen ? "▲" : "▼")").modifier(Wide()) }.buttonStyle(.bordered)
        if isOpen {
            if keys.isEmpty { Text("لسه مفيش صرف النهارده").font(.footnote).foregroundStyle(.secondary) }
            else {
                Text("عدّ اللي على الرف واكتبه؛ اللي تسيبه فاضي مش هيتغيّر").font(.caption).foregroundStyle(.secondary)
                ForEach(rows, id: \.key) { item in
                    HStack {
                        Button { open(item) } label: {
                            VStack(alignment: .leading) {
                                Text(item.name).bold()
                                Text(rtl("اتصرف \(out[item.key] ?? 0) · المفروض \(bal[item.key] ?? 0) \(item.unit)")).font(.caption).foregroundStyle(.secondary)
                            }
                        }.buttonStyle(.plain)
                        Spacer()
                        TextField("العدد", text: Binding(get: { counts[item.key] ?? "" }, set: { counts[item.key] = $0 }))
                            .keyboardType(.numberPad).textFieldStyle(.roundedBorder).frame(width: 90).modifier(Digits())
                    }
                }
                Button {
                    let typed = rows.compactMap { counts[$0.key] }.filter { !$0.isBlankK }
                    if let e = typed.compactMap({ ArabicDigits.wholeError($0) }).first { m.ask("فيه عدد مكتوب غلط", e, [DialogButton(label: "تمام")]); return }
                    let lines = rows.compactMap { i in ArabicDigits.whole(counts[i.key] ?? "").map { CartLine(item: i, qty: $0) } }
                    if lines.isEmpty { m.log("اكتب عدد صنف واحد على الأقل"); return }
                    let differ = lines.filter { bal[$0.item.key] != $0.qty }
                    // a count equal to the balance has nothing to record
                    for l in lines where bal[l.item.key] == l.qty { counts[l.item.key] = nil }
                    if differ.isEmpty { m.ask("العدّ مظبوط ✓", "كل الأصناف اللي عدّيتها مظبوطة. شكراً!", [DialogButton(label: "تمام")]) }
                    else { settle(differ) }
                } label: { Text("سجّل العدّ").bold().modifier(Wide()) }.buttonStyle(.borderedProminent).tint(.green)
            }
        }
    }
}

// MARK: cart, pickers and forms

/** Several items, one quantity each, then one save (one ticket for صرف يدوي / غير القادرين). */
struct CartSheet: View {
    let type: Move, custody: Custody, day: Day
    @State var lines: [CartLine]
    let choices: [StockItem]
    let save: ([CartLine]) -> Void
    @State private var query = ""
    @State private var picked: StockItem? = nil
    @State private var qty = ""
    @State private var error: String? = nil
    @State private var askLeave = false
    @Environment(\.dismiss) private var dismiss

    init(type: Move, custody: Custody, day: Day, lines: [CartLine], choices: [StockItem], save: @escaping ([CartLine]) -> Void) {
        self.type = type; self.custody = custody; self.day = day; _lines = State(initialValue: lines); self.choices = choices; self.save = save
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    if lines.isEmpty { Text("لسه مفيش أصناف").foregroundStyle(.secondary) }
                    ForEach(lines) { l in Text(rtl("\(l.item.name): \(l.qty) \(l.item.unit)")) }.onDelete { lines.remove(atOffsets: $0) }
                } header: { Text(day == Day.today() ? "" : StockPdf.dayTitle(day)) }
                Section {
                    if let p = picked {
                        Text(p.name).bold()
                        HStack {
                            TextField(hint(p.unit), text: $qty).keyboardType(.numberPad).modifier(Digits())
                            Button("ضيف") {
                                error = Prompt.needsNumber(qty)
                                guard let q = ArabicDigits.whole(qty) else { return }
                                if q == 0 && type != .OPEN && type != .COUNT { error = "الكمية لازم تكون أكتر من صفر"; return }
                                lines.append(CartLine(item: p, qty: q)); picked = nil; qty = ""; query = ""
                            }.buttonStyle(.borderedProminent)
                        }
                        if let e = error { Text(e).font(.subheadline).foregroundStyle(.red) }
                        Button("رجوع للبحث") { picked = nil; error = nil }
                    } else {
                        TextField("ضيف صنف: اكتب أول الاسم أو الكود", text: $query)
                        ForEach(Array((query.isBlankK ? choices : CardSearch.items(query, choices)).prefix(40)), id: \.key) { i in
                            Button { picked = i; qty = "" } label: { Text(rtl("\(i.name)  ·  \(i.unit)")) }
                        }
                    }
                }
            }
            .navigationTitle(rtl("\(type.label) — \(custody.label)")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("إلغاء") { if lines.isEmpty { dismiss() } else { askLeave = true } } }
                ToolbarItem(placement: .confirmationAction) { Button("سجّل") { if !lines.isEmpty { save(lines) } }.disabled(lines.isEmpty) }
            }
            // chosen items are never lost by a swipe down by mistake; leaving asks first
            .alert("تسيب الأصناف دي؟", isPresented: $askLeave) {
                Button("ارجع لهم", role: .cancel) {}
                Button("أيوه، اخرج", role: .destructive) { dismiss() }
            } message: { Text("اخترت \(lines.count) صنف ولسه ما دوستش «سجّل». لو خرجت هيضيعوا.") }
        }
        .interactiveDismissDisabled(!lines.isEmpty)
    }

    func hint(_ unit: String) -> String {
        switch type { case .OPEN: return "كام \(unit) عندك أول ما تبدأ"; case .COUNT: return "كام \(unit) على الرف دلوقتي"; case .IN: return "كام \(unit) وصلوا"; default: return "كام \(unit) اتصرفوا" }
    }
}

struct ItemPicker: View {
    let title: String, items: [StockItem]
    let pick: (StockItem) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationView {
            List {
                TextField("دوّر: اكتب أول الاسم أو الكود", text: $query)
                ForEach(Array((query.isBlankK ? items : CardSearch.items(query, items)).prefix(40)), id: \.key) { i in
                    Button { pick(i) } label: { Text(rtl("\(i.name)  ·  \(i.unit)")) }
                }
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("رجوع") { dismiss() } } }
        }
    }
}

struct FormField {
    var label: String, hint: String, value: String, number: Bool
    init(_ label: String, _ hint: String, _ value: String = "", number: Bool = true) { self.label = label; self.hint = hint; self.value = value; self.number = number }
}

/** A few labelled boxes and one button; [ok] returns what to fix, or nil when done. */
struct FormSheet: View {
    let title: String
    var note: String = ""
    let fields: [FormField]
    let ok: String
    let done: ([String]) -> String?
    @State private var values: [String] = []
    @State private var error: String? = nil
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationView {
            Form {
                if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(.secondary) }
                ForEach(fields.indices, id: \.self) { i in
                    Section(fields[i].label) {
                        TextField(fields[i].hint, text: Binding(get: { values.getOrNull(i) ?? "" }, set: { if i < values.count { values[i] = $0 } }))
                            .keyboardType(fields[i].number ? .numberPad : .default).modifier(Digits(on: fields[i].number))
                    }
                }
                if let e = error { Text(e).foregroundStyle(.red) }
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("رجوع") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(ok) { error = done(values) } }
            }
            .onAppear { if values.isEmpty { values = fields.map { $0.value } } }
        }
    }
}

struct DaySheet: View {
    let pick: (Day) -> Void
    @State private var date = Date()
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationView {
            DatePicker("اليوم", selection: $date, displayedComponents: .date).datePickerStyle(.graphical).padding()
                .navigationTitle("التمهيدي: اختار اليوم").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("رجوع") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("تمام") { pick(Day.today(date)) } }
                }
        }
    }
}

struct MonthPick: View {
    let months: [YearMonth]
    let pick: (YearMonth) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationView {
            List(months, id: \.self) { mo in Button(StockPdf.monthName(mo)) { pick(mo) } }
                .navigationTitle("اختار الشهر").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("رجوع") { dismiss() } } }
        }
    }
}

struct MonthsPick: View {
    let months: [YearMonth]
    let pick: ([YearMonth]) -> Void
    @State private var chosen = Set<YearMonth>()
    @State private var error = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationView {
            List {
                if error { Text("اختار 3 شهور بالظبط").foregroundStyle(.red) }
                ForEach(months, id: \.self) { mo in
                    Button { if chosen.contains(mo) { chosen.remove(mo) } else { chosen.insert(mo) } } label: {
                        HStack { Text(StockPdf.monthName(mo)); Spacer(); if chosen.contains(mo) { Image(systemName: "checkmark") } }
                    }
                }
            }
            .navigationTitle("اختار 3 شهور").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("رجوع") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("تمام") { if chosen.count == 3 { pick(chosen.sorted()) } else { error = true } } }
            }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}

struct PdfPreview: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> PDFView { let v = PDFView(); v.autoScales = true; v.displayDirection = .vertical; return v }
    func updateUIView(_ v: PDFView, context: Context) { v.document = PDFDocument(url: url) }
}

// MARK: التمهيدي

/** The day's تمهيدي like the paper; «قفل اليوم» puts a thin slash over every fraction and stops changes from this page. */
struct TamheediPage: View {
    @EnvironmentObject var m: AppModel
    let custody: Custody, day: Day
    @Binding var page: InvPage
    @Binding var sheet: InvSheet?
    var body: some View {
        let lockedBy = m.stock.value(Stock.lockKey(custody, day))
        let locked = lockedBy != nil
        let rows = Stock.tamheedi(m.stock.all, custody, day)
        Page(title: "التمهيدي — \(custody.label)", back: { page = .home }) {
            Text(StockPdf.dayTitle(day)).font(.headline)
            // the day before / after, and the calendar too (RTL: the earlier day on the right)
            HStack {
                Button { page = .tamheedi(day.minusDays(1)) } label: { Text("→ اليوم اللي قبله").modifier(Wide()) }.buttonStyle(.bordered)
                Button { sheet = .day } label: { Text("اختار يوم").modifier(Wide()) }.buttonStyle(.bordered)
                Button { page = .tamheedi(day.plusDays(1)) } label: { Text("اليوم اللي بعده ←").modifier(Wide()) }.buttonStyle(.bordered)
            }.font(.footnote)
            if let by = lockedBy { Text("اليوم مقفول ✓ (\(by))").font(.footnote.bold()).foregroundStyle(.green) }
            if rows.isEmpty { Text("مفيش صرف في اليوم ده").foregroundStyle(.secondary) }
            ForEach(rows, id: \.key) { t in
                Button { if locked { m.log("اليوم مقفول؛ دوس «افتح اليوم» الأول") } else { m.movesDialog(custody, t.key, day) } } label: {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(t.name)  ←").bold()
                            if !t.parts.isEmpty { Fractions(parts: t.parts, color: .primary, locked: locked) }
                            if !t.poor.isEmpty { Text("غير القادرين").font(.caption).foregroundStyle(.orange); Fractions(parts: t.poor, color: .orange, locked: locked) }
                        }
                        Spacer()
                        Text("\(t.total)").bold().foregroundStyle(.red).frame(width: 48, height: 48).overlay(Circle().stroke(.red, lineWidth: 2))
                    }.padding(10).background(RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemBackground)))
                }.buttonStyle(.plain)
            }
            if !locked {
                Text("دوس على أي صنف تعدّل سطوره أو تمسحها").font(.caption).foregroundStyle(.secondary)
                Pair("ضيف سطر", { sheet = .cart(.MANUAL, day, []) }, custody == .NAFAQA ? "ضيف غير قادرين" : nil, { page = .poor(day) })
            }
            Button {
                if !locked && Names.by.isBlankK { m.askName(); return }
                m.stageAndFlush([Stock.lockKey(custody, day): locked ? "" : Names.by])
                #if UPA
                if !locked { UpaHook.dayClosed(m, custody, day) }
                #endif
            } label: { Text(locked ? "افتح اليوم" : "قفل اليوم").modifier(Wide()) }.buttonStyle(.bordered)
            Button { sheet = .share([m.tamheediFile(day, custody)]) } label: { Text("طلّع ملف").bold().modifier(Wide()) }.buttonStyle(.borderedProminent)
        }
    }
}

/** «الكمية» over a line over «رقم التذكرة», first ticket on the right like the paper. */
struct Fractions: View {
    let parts: [TamheediPart], color: Color, locked: Bool
    var body: some View {
        // a grid that wraps to as many per line as fit: a fixed six per line squeezed the numbers away on a narrow card
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 36), spacing: 10, alignment: .top)], alignment: .leading, spacing: 8) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, p in
                VStack(spacing: 1) {
                    Text("\(p.qty)").bold().fixedSize()
                    if let t = p.ticket { Rectangle().fill(color).frame(width: 24, height: 1); Text("\(t)").fixedSize() }
                    if !p.patient.isBlankK { Text(p.patient).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2).minimumScaleFactor(0.7) }
                }
                .foregroundStyle(color)
                .overlay(locked ? Path { $0.move(to: CGPoint(x: 0, y: 30)); $0.addLine(to: CGPoint(x: 26, y: 0)) }.stroke(Color.secondary, lineWidth: 1) : nil)
            }
        }
    }
}

// MARK: غير القادرين

/** A whole page like the dispense screen: every item with a quantity box, a search on top, one ticket for the save. */
struct PoorPage: View {
    @EnvironmentObject var m: AppModel
    let custody: Custody, day: Day
    let back: () -> Void
    @State private var query = ""
    @State private var qty: [String: String] = [:]
    var body: some View {
        let bal = Stock.balances(m.stock.all, custody)
        let all = m.stockChoices(custody)
        let t = CardSearch.norm(query)
        Page(title: "\(Move.POOR.label) — \(custody.label)", back: { m.leaveTyped(qty, back) }) {
            Text(StockPdf.dayTitle(day)).font(.footnote).foregroundStyle(.secondary)
            TextField("دوّر: اكتب أول الاسم أو الكود", text: $query).textFieldStyle(.roundedBorder)
            ForEach(all.filter { t.isEmpty || CardSearch.norm($0.name).contains(t) || $0.key.hasPrefix(t) }, id: \.key) { item in
                HStack {
                    VStack(alignment: .leading) {
                        Text(item.name)
                        if let b = bal[item.key] { Text(rtl("الرصيد \(b) \(item.unit)")).font(.caption).foregroundStyle(b <= 0 ? Color.red : Color.secondary) }
                    }
                    Spacer()
                    TextField(item.unit, text: Binding(get: { qty[item.key] ?? "" }, set: { qty[item.key] = $0 }))
                        .keyboardType(.numberPad).textFieldStyle(.roundedBorder).frame(width: 80).modifier(Digits())
                }.padding(8).background(RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemBackground)))
            }
            Button {
                if let e = qty.values.filter({ !$0.isBlankK }).compactMap({ ArabicDigits.wholeError($0) }).first { m.ask("فيه كمية مكتوبة غلط", e, [DialogButton(label: "تمام")]); return }
                let lines = all.compactMap { i -> (StockItem, Int)? in
                    guard let q = ArabicDigits.whole(qty[i.key] ?? ""), q > 0 else { return nil }
                    return (i, q)
                }
                if lines.isEmpty { m.log("اكتب كمية صنف واحد على الأقل"); return }
                m.record(.POOR, custody, lines, day: day) { back() }
            } label: { Text("سجّل").bold().modifier(Wide()) }.buttonStyle(.borderedProminent)
        }
    }
}

// MARK: المنصرف الشهري

/** The page as it will print, then its rows to change, add or take off, then شارك. Changes are for the paper alone. */
struct MonthPage: View {
    @EnvironmentObject var m: AppModel
    let month: YearMonth, custody: Custody
    @Binding var rows: [StatementRow]
    @Binding var close: Bool
    @Binding var page: InvPage
    @Binding var sheet: InvSheet?
    /** Made again only when the paper changes, not with every redraw. */
    @State private var file: URL? = nil
    @State private var version = 0
    private func make() { file = m.monthReport(month, custody, rows, close: close); version += 1 }
    var body: some View {
        Page(title: "المنصرف الشهري — \(custody.label)", back: { page = .home }) {
            if let f = file { PdfPreview(url: f).id(version).frame(height: 460).border(Color.secondary.opacity(0.4)) }
            Chip(text: (close ? "باقي الصفوف: مقفولة بخط Z" : "باقي الصفوف: مفتوحة") + " ⇄", color: close ? .primary : .orange) { close.toggle() }
            Button { if let f = file { sheet = .share([f]) } } label: { Text("شارك").bold().modifier(Wide()) }.buttonStyle(.borderedProminent)
            Text("عدّل الورقة (\(rows.count) صنف)").font(.headline).padding(.top, 8)
            Text("التعديل هنا للورقة المطبوعة بس؛ رصيد الجرد مش بيتغيّر").font(.caption).foregroundStyle(.orange)
            ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                Button {
                    m.ask(r.item.name, "", [
                        DialogButton(label: "عدّل الأرقام") { sheet = .rowEdit(i, r) },
                        DialogButton(label: "شيله من الورقة", role: .destructive) { rows.remove(at: i) },
                        DialogButton(label: "رجوع", role: .cancel),
                    ])
                } label: {
                    HStack { Text(r.item.name); Spacer(); Text("منصرف \(r.out) · باقي \(r.left)").font(.footnote).foregroundStyle(.secondary) }
                        .padding(10).background(RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemBackground)))
                }.buttonStyle(.plain)
            }
            Button { sheet = .pickForSheet } label: { Text("+ ضيف صنف للورقة").modifier(Wide()) }.buttonStyle(.bordered)
        }
        .onAppear { make() }
        .onChange(of: rows) { _ in make() }
        .onChange(of: close) { _ in make() }
    }
}
