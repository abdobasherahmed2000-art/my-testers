import SwiftUI
import WebKit

@main
struct SMCApp: App {
    @StateObject private var model = AppModel()
    var body: some Scene {
        WindowGroup {
            RootView().environmentObject(model)
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\.locale, Locale(identifier: "ar_EG"))
                // what is typed in a number box replaces the old number: 7 over 10 is 7, not 107
                .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { n in
                    guard let f = n.object as? UITextField, f.keyboardType == .numberPad || f.keyboardType == .decimalPad else { return }
                    DispatchQueue.main.async { f.selectAll(nil) }
                }
        }
    }
}

/** The one web view, always in the window: invisible unless the person opens the site. */
struct WebHost: UIViewRepresentable {
    let web: WKWebView
    let active: Bool
    func makeUIView(context: Context) -> WKWebView { web }
    // on iOS 27 the unseen page answers VoiceOver (and the walk) in the place of the buttons over it
    func updateUIView(_ v: WKWebView, context: Context) { v.accessibilityElementsHidden = !active }
}

struct RootView: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.scenePhase) private var phase
    var body: some View {
        ZStack {
            WebHost(web: m.engine.web, active: m.viewer)
                .environment(\.layoutDirection, .leftToRight)
                .opacity(m.viewer ? 1 : 0.01).allowsHitTesting(m.viewer)
            if m.viewer {
                VStack {
                    HStack {
                        Button("⟵ رجوع للبرنامج") { m.viewer = false }.buttonStyle(.borderedProminent)
                        Spacer()
                    }.padding(8).background(.ultraThinMaterial)
                    Spacer()
                }
            } else {
                VStack(spacing: 0) {
                    Group {
                        switch m.screen {
                        case .login: LoginView()
                        case .search: SearchView()
                        case .results: ResultsView()
                        case .preparing: PreparingView()
                        case .dispense: DispenseView()
                        case .review: ReviewView()
                        case .done: DoneView()
                        case .inventory: InventoryView()
                        case .card: CardView()
                        case .held: HeldView()
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    // while the site is being written only the step's own questions answer
                    .disabled(m.saving)
                    StatusBar()
                }.background(Color(.systemBackground))
            }
        }
        #if UPA
        .overlay { UpaLayer() }
        #endif
        .sheet(item: $m.savedEdit) { e in SavedEditor(e: e).environmentObject(m) }
        .overlay { if let p = m.prompt { PromptBox(p: p).id(p.id) } }
        // the picture iOS keeps for the app switcher shows no patient
        .overlay { if phase != .active { Color(.systemBackground).ignoresSafeArea().overlay(Text("SMC Helper").font(.title.bold())) } }
        .onChange(of: phase) { now in if now == .active { m.cameBack() } }
        .alert(m.dialog?.title ?? "", isPresented: Binding(get: { m.dialog != nil }, set: { if !$0 { m.dialog = nil } }), presenting: m.dialog) { d in
            ForEach(Array(d.buttons.enumerated()), id: \.offset) { _, b in
                // after the alert closes: an action may open the next one
                Button(b.label, role: b.role) { DispatchQueue.main.async { b.action() } }
            }
        } message: { d in Text(d.message) }
    }
}

struct StatusBar: View {
    @EnvironmentObject var m: AppModel
    @State private var showLog = false
    var body: some View {
        // as on Android: while a step runs only the green bar and its percent; the last message only when nothing runs
        Group {
            if m.busy {
                HStack(spacing: 10) {
                    if let p = m.progress {
                        ProgressView(value: min(max(p, 0), 1)).tint(.green)
                        Text("\(Int((min(max(p, 0), 1) * 100).rounded()))%").font(.subheadline.bold()).foregroundStyle(.green).monospacedDigit()
                    } else {
                        ProgressView(value: 0.3).tint(.green).modifier(Sweep())
                    }
                }
            } else if !m.logLine.isEmpty {
                HStack { Text(m.logLine).font(.subheadline).foregroundStyle(AppModel.trouble.contains(m.logLine) ? Color.orange : Color.secondary).lineLimit(2); Spacer() }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(Color(.secondarySystemBackground))
        .onTapGesture { if !m.saving { showLog = true } }
        .accessibilityAddTraits(.isButton).accessibilityHint("بيفتح السجل")
        // a question can't show over the open log
        .onChange(of: m.dialog?.id) { d in if d != nil { showLog = false } }
        .onChange(of: m.prompt?.id) { p in if p != nil { showLog = false } }
        .sheet(isPresented: $showLog) {
            NavigationView {
                List(Array(m.logs.reversed().enumerated()), id: \.offset) { _, l in Text(l).font(.footnote) }
                    .navigationTitle("السجل").toolbar { Button("قفل") { showLog = false } }
            }.environment(\.layoutDirection, .rightToLeft)
        }
    }
}

struct Page<Content: View>: View {
    let title: String
    var back: (() -> Void)? = nil
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    if let b = back { Button(action: b) { Text("→ رجوع").frame(minHeight: 44).contentShape(Rectangle()) } }
                    Text(title).font(.title2.bold())
                    Spacer()
                    // the version on top, to see at a glance that the phone runs the newest one
                    Text("الإصدار \(appVersion)").font(.caption).foregroundStyle(.secondary)
                }
                content
            }.padding(16)
        }
    }
}

struct Card<Content: View>: View {
    var tint: Color = .clear
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 6) { content }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(tint, lineWidth: 2))
    }
}

struct Chip: View {
    let text: String
    var color: Color = .primary
    var action: (() -> Void)? = nil
    var body: some View {
        let t = Text(text).font(.subheadline).foregroundStyle(color).padding(.horizontal, 10).padding(.vertical, 6)
            .background(Capsule().stroke(color.opacity(0.5)))
        if let a = action { Button(action: a) { t.frame(minHeight: 44).contentShape(Rectangle()) }.buttonStyle(.plain) } else { t }
    }
}

struct Wide: ViewModifier {
    func body(content: Content) -> some View { content.frame(maxWidth: .infinity).padding(.vertical, 6) }
}

// MARK: login

struct LoginView: View {
    @EnvironmentObject var m: AppModel
    @State private var user = ""
    @State private var pass = ""
    @State private var show = false
    @State private var keep = true
    var body: some View {
        Page(title: "تسجيل الدخول") {
            if !m.accounts.isEmpty {
                Text("الحسابات المحفوظة").font(.footnote).foregroundStyle(.secondary)
                ForEach(m.accounts.map { $0.user }, id: \.self) { u in
                    HStack {
                        Button { if let a = m.accounts.first(where: { $0.user == u }) { m.login(a.user, a.pass, keep: true) } } label: { Text(u).modifier(Wide()) }
                            .buttonStyle(.bordered)
                        Button("✕") { m.removeAccount(u) }.buttonStyle(.bordered).accessibilityLabel("امسح حساب \(u)")
                    }
                }
            }
            Text("اسم المستخدم").font(.footnote).foregroundStyle(.secondary)
            TextField("هنا اسم المستخدم بتاع موقع القرارات", text: $user).textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Text("كلمة السر").font(.footnote).foregroundStyle(.secondary)
            HStack {
                Group {
                    if show { TextField("هنا كلمة السر", text: $pass) } else { SecureField("هنا كلمة السر", text: $pass) }
                }.textFieldStyle(.roundedBorder).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .environment(\.layoutDirection, .leftToRight)
                Button(show ? "🙈" : "👁") { show.toggle() }.buttonStyle(.bordered).accessibilityLabel(show ? "اخفي كلمة السر" : "اظهر كلمة السر")
            }
            Toggle("احفظ الدخول على الموبايل ده (Keychain)", isOn: $keep)
            Button { m.login(user, pass, keep: keep) } label: { Text("دخول").bold().modifier(Wide()) }.buttonStyle(.borderedProminent).disabled(m.busy)
        }
        .onAppear {
            // saved login: enter by itself once when the app opens
            if !m.autoLoginTried, let a = m.accounts.first { m.autoLoginTried = true; m.login(a.user, a.pass, keep: true) }
        }
    }
}

// MARK: search

struct SearchView: View {
    @EnvironmentObject var m: AppModel
    @State private var decree = ""
    @State private var nid = ""
    var body: some View {
        Page(title: "قرار جديد") {
            Text("رقم القرار").font(.footnote).foregroundStyle(.secondary)
            CaptureField(placeholder: "هنا رقم القرار", text: $decree, minDigits: 10)
            Text("الرقم القومي").font(.footnote).foregroundStyle(.secondary)
            CaptureField(placeholder: "هنا الرقم القومي: 14 رقم", text: $nid, minDigits: 14)
            Button { m.search(decree, nid) } label: { Text("بحث").bold().modifier(Wide()) }.buttonStyle(.borderedProminent).disabled(m.busy)
            if Names.by.isBlankK { Chip(text: "اكتب اسمك مرة واحدة عشان يظهر جنب القرارات اللي بتصرفها", color: .orange) { m.askName() } }
            if !m.unsettled.isEmpty {
                Text("صرفة وقفت وقت الحفظ؛ افتح القرار عشان الجرد يتظبط:").font(.footnote).foregroundStyle(.orange)
                ForEach(m.unsettled, id: \.self) { d in Chip(text: "قرار \(d)", color: .orange) { decree = d; m.search(d, "") } }
            }
            if let d = m.keptDraft {
                Card(tint: .orange) {
                    Text("قرار \(d.decree) وقف في النص (\(d.lines.count) صنف)").bold()
                    Text("هقرا القرار من الموقع الأول، وأرجّعلك الكميات زي ما كانت.").font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button { m.continueDraft(d) } label: { Text("كمّل عليه").modifier(Wide()) }.buttonStyle(.bordered).disabled(m.busy)
                        Button { m.forgetDraft() } label: { Text("انساه").modifier(Wide()) }.buttonStyle(.bordered).disabled(m.busy)
                    }
                }
            }
            if !m.held.isEmpty || !m.doneHeld.isEmpty { Button { m.screen = .held } label: { Text("القرارات المغلقة" + (m.held.isEmpty ? "" : " (\(m.held.count) مستنية)")).modifier(Wide()) }.buttonStyle(.bordered).padding(.top, 12) }
            Button { m.screen = .inventory } label: { Text("الجرد").bold().modifier(Wide()) }.buttonStyle(.bordered).padding(.top, 12)
            #if UPA
            UpaButton()
            #endif
            if let mo = m.monthEndDue {
                Button { m.invMonthEnd = true; m.screen = .inventory } label: { Text("تقرير شهر \(StockPdf.monthName(mo)) جاهز").bold().modifier(Wide()) }.buttonStyle(.borderedProminent)
            }
            HStack {
                Button { m.cardItem = nil; m.screen = .card } label: { Text("كارت الأصناف").modifier(Wide()) }.buttonStyle(.bordered)
                Button { m.viewer = true } label: { Text("الموقع").modifier(Wide()) }.buttonStyle(.bordered)
                Button { m.logout() } label: { Text("خروج").modifier(Wide()) }.buttonStyle(.bordered)
            }.padding(.top, 16)
            // last on the page: 50 decrees must not push the buttons away
            let recent = m.history
            if !recent.isEmpty { Text("آخر القرارات").font(.footnote).foregroundStyle(.secondary).padding(.top, 8) }
            ForEach(recent, id: \.decree) { h in
                Button { decree = h.decree; m.search(h.decree, "") } label: {
                    Card(tint: h.isKidney ? .blue : .clear) {
                        HStack { Text(h.decree).font(.headline); Spacer(); if h.isKidney { Text("كلى").bold().foregroundStyle(.blue) }; Text(h.stage == 1 ? "صرفة أولى" : "صرفة تانية").font(.footnote).foregroundStyle(.secondary) }
                        if !h.patient.isEmpty { Text(h.patient).font(.subheadline.bold()) }
                        if !h.diagnosis.isEmpty { Text(h.diagnosis).font(.footnote).lineLimit(2) }
                        Text(historyLine(h)).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                    }
                }.buttonStyle(.plain)
            }
        }
        .onAppear { m.warnDamaged() }
    }
}

/**
 * One box to type in (Android's AlertDialog with an EditText). Not a system alert: its box can't be laid out left-to-right,
 * so in this right-to-left app the number in it stayed hidden until it was deleted and typed again.
 */
struct PromptBox: View {
    @EnvironmentObject var m: AppModel
    let p: Prompt
    @State private var text: String
    @State private var error: String? = nil
    @FocusState private var focused: Bool
    @State private var on: [Bool]
    init(p: Prompt) { self.p = p; _text = State(initialValue: p.text); _on = State(initialValue: p.on) }
    var body: some View {
        ZStack {
            Color.black.opacity(0.4).ignoresSafeArea()
            VStack(spacing: 14) {
                Text(p.title).font(.headline).accessibilityAddTraits(.isHeader)
                if !p.message.isEmpty { Text(p.message).font(.subheadline).multilineTextAlignment(.center) }
                if !p.placeholder.isEmpty { Text(p.placeholder).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                if !p.ticks.isEmpty {
                    ScrollView {
                        VStack(spacing: 4) { ForEach(p.ticks.indices, id: \.self) { i in Toggle(p.ticks[i], isOn: $on[i]).frame(minHeight: 44) } }
                    }.frame(height: min(CGFloat(p.ticks.count) * 56, 340))
                } else {
                TextField("", text: $text).font(p.number ? .title2 : .body).foregroundStyle(Color.primary).textFieldStyle(.roundedBorder)
                    .keyboardType(p.number ? .numberPad : .default).modifier(Digits(on: p.number)).focused($focused)
                    .accessibilityLabel(p.title).accessibilityHint(p.placeholder)
                }
                if let e = error { Text(e).font(.subheadline).foregroundStyle(.red) }
                HStack {
                    if let c = p.cancel { Button { close { c() } } label: { Text("رجوع").modifier(Wide()) }.buttonStyle(.bordered) }
                    Button { if !p.ticks.isEmpty { let a = on; close { p.okTicks(a) }; return }; let t = text; error = p.wrong(t); if error == nil { close { p.ok(t) } } } label: { Text("تمام").bold().modifier(Wide()) }.buttonStyle(.borderedProminent)
                }
            }
            .padding(20).frame(maxWidth: 360)
            .background(RoundedRectangle(cornerRadius: 16).fill(Color(.systemBackground)))
            .padding(24)
            .accessibilityAddTraits(.isModal)
        }
        .onAppear { focused = p.ticks.isEmpty }
    }
    private func close(_ then: @escaping () -> Void) { focused = false; m.prompt = nil; DispatchQueue.main.async { then() } }
}

/** Every dispense that met a closed decree, by where it stands; the same list on every phone (عبودة 27/12). */
struct HeldView: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        let held = m.held, done = m.doneHeld
        Page(title: "القرارات المغلقة", back: { m.screen = .search }) {
            if !held.isEmpty { Button { m.checkHeld(force: true) } label: { Text("افحص المستنية دلوقتي").bold().modifier(Wide()) }.buttonStyle(.borderedProminent).disabled(m.busy) }
            if held.isEmpty && done.isEmpty { Text("مفيش صرفات على قرارات مغلقة").foregroundStyle(.secondary) }
            part("اتفتح، لسه ما اتسجلش", .orange, held.filter { $0.opened }, false)
            part("مغلق، محفوظ على الجهاز", .red, held.filter { !$0.opened }, false)
            part("اتسجل من غير فاتورة", .blue, done.filter { !$0.invoice }, true)
            part("اتسجل بفاتورة", .green, done.filter { $0.invoice }, true)
        }
        .task { if await m.stock.refreshIfOlder(5) { m.stockTick += 1 } }
    }

    @ViewBuilder private func part(_ title: String, _ color: Color, _ list: [HeldDispense], _ entered: Bool) -> some View {
        if !list.isEmpty {
            Text("\(title) (\(list.count))").font(.headline).foregroundStyle(color).padding(.top, 8)
            ForEach(list.sorted { ($0.decree, $0.date.iso) < ($1.decree, $1.date.iso) }, id: \.listId) { h in
                Button { if entered { m.doneMenu(h) } else { m.heldMenu(h) } } label: {
                    Card(tint: color) {
                        HStack { Text(h.decree).font(.headline); Spacer(); if h.kidney { Text("كلى").bold().foregroundStyle(.blue) } }
                        if !h.patient.isEmpty { Text(h.patient).font(.subheadline.bold()) }
                        Text(line(h, entered)).font(.footnote).foregroundStyle(.secondary)
                    }
                }.buttonStyle(.plain)
            }
        }
    }

    private func line(_ h: HeldDispense, _ entered: Bool) -> String {
        let items = h.rows.filter { $0.scope != DispenseFlow.PROC }
        var parts = ["صرف \(h.date.dmy)", "\(h.rows.count) صف بـ \(h.total.fixed(2)) ج", entered ? "اتسجل \(h.lastCheck.dmy)" : "آخر فحص \(h.lastCheck.dmy)"]
        if !entered && m.stock.configured && !items.isEmpty { parts.append("مخصوم من الجرد \(items.filter { $0.taken }.count) من \(items.count)") }
        return parts.joined(separator: "  ·  ")
    }
}

extension HeldDispense { var listId: String { "\(decree)|\(date.iso)" } }

struct ResultsView: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        Page(title: "اختار القرار", back: { m.screen = .search }) {
            ForEach(m.rows) { row in
                Button { m.open(row) } label: {
                    Card {
                        HStack {
                            Text(row.decreeNumber(m.searchedNumber).ifBlank(row.cells.first ?? "")).font(.headline)
                            Spacer()
                            if let d = row.cells.lazy.compactMap({ Rx(#"20\d\d-\d\d-\d\d"#).find(ArabicDigits.toAscii($0))?.value }).first,
                               let day = Day.parse(d) { Text(day.dmy).font(.footnote).foregroundStyle(.secondary) }
                        }
                        let money = [row.value.isBlankK ? nil : "القيمة \(row.value)", row.remaining.isBlankK ? nil : "الباقي \(row.remaining)", row.closed ? "مغلق" : nil].compactMap { $0 }
                        Text(money.joined(separator: "  ·  ")).font(.subheadline).foregroundStyle(row.closed ? .orange : .primary)
                        if let r = row.cells.first(where: { $0.contains("رفض") }) { Text(r).font(.footnote).foregroundStyle(.red) }
                        if let p = m.peek[row.id] { Text(p).font(.footnote).foregroundStyle(.secondary) }
                    }
                }.buttonStyle(.plain).disabled(m.busy)
            }
        }
    }
}

struct PreparingView: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        Page(title: "بيجهّز القرار") {
            ForEach(Step.allCases, id: \.self) { s in
                let st = m.stepState[s] ?? 0
                Text("\(["○", "●", "✓", "✗"][st])  \(s.label)").font(.body)
                    .foregroundStyle(st == 2 ? .green : st == 3 ? .red : st == 1 ? .primary : .secondary)
            }
            if let f = m.prepFail {
                Text(f).foregroundStyle(.red).padding(.top, 8)
                Button { m.viewer = true } label: { Text("افتح الموقع وشوف").modifier(Wide()) }.buttonStyle(.bordered)
                Button { m.screen = .search } label: { Text("رجوع للبحث").modifier(Wide()) }.buttonStyle(.bordered)
            }
        }
    }
}

// MARK: dispense

struct DispenseView: View {
    @EnvironmentObject var m: AppModel
    @State private var code = ""
    @State private var byName = false
    @State private var ticket = false
    @StateObject private var voice = Voice()

    var body: some View {
        if let p = m.prepared {
            Page(title: "صرف القرار", back: { m.confirm("ترجع للبحث؟", "الكميات اللي اخترتها هتضيع. مفيش حاجة اتحفظت في الموقع.") { m.forgetDraft(); m.newDecree() } }) {
                Text(p.context.patientName.ifBlank("اسم المريض مش ظاهر في الصفحة")).font(.title3.bold())
                Text("قرار \(m.decreeKey(p))" + (p.context.startDate.map { " · بتاريخ \($0.dmy)" } ?? "")).font(.footnote).foregroundStyle(.secondary)
                if p.context.deceased { Card(tint: .red) { Text("⚠ \(m.deceasedText(p))").bold().foregroundStyle(.red) } }
                if p.addToPending { Text("بتضيف على الفاتورة المعلقة رقم \(p.pendingReceipt?.receipt ?? ""): من غير فاتورة جديدة.").bold().foregroundStyle(.orange) }
                if p.pastUnread && p.past.isEmpty && p.invoiceCount > 0 { Text("⚠ الفواتير القديمة ما اتقرتش؛ راجع الصرفيات اللي فاتت من الموقع").font(.footnote).foregroundStyle(.orange) }
                if p.linesUnread { Text("⚠ الأصناف المحفوظة على الموقع ما اتقرتش؛ افتح القرار تاني قبل ما تصرف").bold().foregroundStyle(.red) }
                if p.closed { Text("⚠ القرار مغلق على الموقع. احسب واصرف عادي، بس مش هيتدخل على السيستم دلوقتي.").bold().foregroundStyle(.orange) }
                if let plan = m.basePlan { content(p, plan) } else {
                    Text("تاريخ بداية القرار أو قيمته أو مدته مش مقروءة، فمش هقدر أحسب الشهور.").foregroundStyle(.red)
                    if m.durationDays == nil { Button("اختار المدة") { m.askDuration { m.autoDistribute() } }.buttonStyle(.bordered) }
                    Button("افتح الموقع") { m.viewer = true }.buttonStyle(.bordered)
                }
            }
            .onAppear { m.keepDraft() }
            .onChange(of: m.lines) { _ in m.keepDraft() }
            .onChange(of: m.extraNotes) { _ in m.keepDraft() }
            .onChange(of: m.dispenseDate) { _ in m.keepDraft() }
            .sheet(isPresented: $ticket) {
                PhotoPicker { img in
                    ticket = false
                    guard let img = img else { return }
                    m.log("بقرا التذكرة على الموبايل...")
                    Task { m.applyTicket(await OCR.read(img)) }
                }.ignoresSafeArea()
            }
            .sheet(isPresented: $byName) { NameSearch { e in byName = false; m.addCode(e.code, name: e.name) } }
            .sheet(item: Binding(get: { m.missingFor.map { MissingTarget(dx: $0) } }, set: { m.missingFor = $0?.dx })) { t in
                MissingDiagnosis(chosen: t.dx, fromDecree: Diagnoses.split(p.context.diagnosisText)) { note in m.extraNotes.append(note); m.reviewRows = nil; m.missingFor = nil }
            }
        }
    }

    @ViewBuilder private func content(_ p: Prepared, _ plan: DispenseCyclePlan) -> some View {
        let after = DispenseFlow.balance(p, plan, m.lines)
        DatePicker("تاريخ الصرف" + (m.dispenseDate == nil ? " (النهارده)" : ""),
                   selection: Binding(get: { m.today.asDate }, set: { m.setDispenseDate(Day.today($0)) }), in: ...Date(), displayedComponents: .date)
            .foregroundStyle(m.dispenseDate == nil ? Color.primary : Color.orange)
        Card {
            HStack(alignment: .top) {
                VStack(alignment: .leading) {
                    Text("المتبقي بعد الصرف").font(.footnote).foregroundStyle(.secondary)
                    Text(after.fixed(2)).font(.system(size: 34, weight: .bold)).foregroundStyle(after < 0 ? .red : .primary)
                }
                Spacer()
                VStack(alignment: .trailing) {
                    if let r = p.context.remaining { Text("المتبقي في القرار \(r.fixed(2))").font(.footnote).foregroundStyle(.secondary) }
                    else { Text("المتبقي في القرار غير معروف\nمحسوب من القيمة \((p.context.value ?? 0).fixed(2))").font(.footnote).foregroundStyle(.orange) }
                    if plan.fee > 0 { Text("الكشف −\(plan.fee.fixed(2))").font(.footnote).foregroundStyle(.secondary) }
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    Chip(text: (p.stage == 1 ? "صرفة أولى" : "صرفة تانية (فواتير \(p.invoiceCount))") + " ⇄") { m.switchStage(p) }
                    Chip(text: (p.kidney?.label ?? "قرار عادي") + " ⇄", color: p.kidney != nil ? .orange : .primary) { m.toggleKidney() }
                    // the كشف is for the second dispense only
                    if p.stage == 2 && p.kidney == nil {
                        Chip(text: (plan.fee > 0 ? "كشف: أيوه" : "كشف: لأ") + " ⇄", color: p.exam != nil ? .orange : .primary) { m.toggleExam(plan.fee > 0) }
                    }
                    Chip(text: "باقي \(plan.remainingDays) يوم")
                    Chip(text: monthsLabel(plan.allowedMonths), color: plan.allowedMonths == 0 ? .red : .primary)
                    Chip(text: "مدة \(m.durationDays ?? 0) يوم", color: p.context.durationDays == nil ? .orange : .primary) { m.askDuration { m.autoDistribute(m.lines.map { $0.packs }) } }
                }
            }
        }
        let live = m.lines.filter { !$0.declined && !$0.unavailable && $0.packs > 0 }.map { $0.date ?? m.today }
        if p.pendingHref() != nil && !p.pendingLines.isEmpty { Text("⚠ ليه فاتورة معلقة رقم \(p.pendingReceipt?.receipt ?? "")؛ أصنافها تحت").bold().foregroundStyle(.orange) }
        let dates = live.isEmpty ? [m.today] : live
        ForEach(DispenseFlow.earlyNotes(p, dates, m.heldBeside(p, dates).map { $0.date }), id: \.self) { Text("⚠ \($0)").bold().foregroundStyle(.orange) }
        PastCard(p: p, plan: plan)
        if plan.delayMonths > 0 { Text("تأخير \(plan.delayDays) يوم = اتخصم \(plan.delayMonths) شهر").font(.footnote).foregroundStyle(.orange) }

        Card(tint: .green) {
            Text("ضيف صنف").bold().foregroundStyle(.green)
            HStack {
                TextField("هنا كود الصنف", text: $code).textFieldStyle(.roundedBorder).keyboardType(.numberPad).modifier(Digits())
                Button("إضافة") { m.addCode(code); code = "" }.buttonStyle(.borderedProminent).tint(.green)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    Chip(text: "بالاسم") { byName = true }
                    Chip(text: "📷 صوّر التذكرة") { if cameraAllowed(m) { ticket = true } }
                    Chip(text: voice.listening ? "⏹ وقّف" : "🎙 أملي الكود") { voice.toggle({ m.log($0) }) { code = $0 } }
                }
            }
        }
        suggestions(p)

        if !p.addToPending && !p.savedBefore.isEmpty {
            Text("محفوظ من غير فاتورة (\(p.savedBefore.count))").bold().foregroundStyle(.orange)
            Text("متسجل على الموقع ولسه ملوش فاتورة، ومخصوم من المتبقي").font(.caption).foregroundStyle(.secondary)
            ForEach(Array(p.savedBefore.enumerated()), id: \.offset) { i, l in SavedRow(index: i, line: l) }
        }
        if p.pendingHref() != nil && !p.pendingLines.isEmpty {
            Text("في الفاتورة المعلقة رقم \(p.pendingReceipt?.receipt ?? "") (\(p.pendingLines.count))").bold().foregroundStyle(.orange)
            ForEach(Array(p.pendingLines.enumerated()), id: \.offset) { i, l in SavedRow(index: i, line: l, href: p.pendingHref(), all: Array(p.pendingLines.indices)) }
        }
        ForEach(Array(m.lines.enumerated()), id: \.offset) { i, l in ItemCard(p: p, plan: plan, i: i, l: l) }
        if m.lines.isEmpty { Text("لسه مفيش أصناف؛ ضيفها من خانة كود الصنف فوق.").foregroundStyle(.secondary) }

        Text("تشخيصات من غير علاج").bold().padding(.top, 8)
        if !p.context.diagnosisText.isBlankK { Text("التشخيص في القرار: \(p.context.diagnosisText)").font(.caption).foregroundStyle(.secondary) }
        ForEach(Array(m.extraNotes.enumerated()), id: \.offset) { i, n in Chip(text: "\(n)  ✕", color: .orange) { m.extraNotes.remove(at: i); m.reviewRows = nil } }
        Button { m.missingFor = "" } label: { Text("+ تشخيص مش متصرفله علاج").modifier(Wide()) }.buttonStyle(.bordered)
        Button { m.goReview() } label: { Text("مراجعة قبل الحفظ").bold().modifier(Wide()) }.buttonStyle(.borderedProminent).padding(.top, 8)
        HStack {
            Button { m.autoDistribute() } label: { Text("وزّع تلقائي").modifier(Wide()) }.buttonStyle(.bordered)
            Button { m.editInvoice() } label: { Text("عدّل الفاتورة").modifier(Wide()) }.buttonStyle(.bordered).disabled(m.busy)
        }
    }

    private func monthsLabel(_ n: Int) -> String { n == 0 ? "مفيش شهور" : n == 1 ? "شهر" : n == 2 ? "شهرين" : "\(n) شهور" }

    /** One tap to add: the kidney decree's usual items, then the items that usually go with each diagnosis. */
    @ViewBuilder private func suggestions(_ p: Prepared) -> some View {
        let given = Set(m.lines.map { $0.entry.code })
        let left: ([String]) -> [CardEntry] = { codes in codes.compactMap { DiagnosisSuggest.entry($0) }.filter { e in !m.lines.contains { $0.entry.code == e.code } } }
        let all = DiagnosisSuggest.picks(p.context.diagnosisText, p.context.procedureText)
        let isTreated = { (k: DiagnosisPick) in DiagnosisSuggest.chosen(k, given) }
        let treated = all.filter(isTreated), open = all.filter { !isTreated($0) }
        // these go beside the treatment, so choosing it first does not take their suggestion away
        let beside = DiagnosisSuggest.BESIDE.filter { c in treated.contains { $0.codes.contains(c) } && !open.contains { $0.codes.contains(c) } }
        let groups: [(String, [CardEntry])] =
            (p.kidney.map { k in [("أصناف \(k.label):", left(k.codes))] } ?? []) +
            (m.showTreated ? open + treated : open)
                .map { ("\($0.group): \($0.diagnosis)", left($0.codes).filter { e in !(p.kidney?.codes.contains(e.code) ?? false) }) } +
            (m.showTreated ? [] : [("ممكن معاه:", left(beside))])
        ForEach(Array(groups.filter { !$0.1.isEmpty }.enumerated()), id: \.offset) { _, g in
            Text(g.0).font(.footnote).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack { ForEach(g.1, id: \.self) { e in Chip(text: "+ \(e.name)", color: .green) { m.addCode(e.code, name: e.name) } } }
            }
        }
        if !treated.isEmpty { Chip(text: "تشخيصات اتصرفلها علاج (\(treated.count)) \(m.showTreated ? "▲" : "▼")", color: .secondary) { m.showTreated.toggle() } }
    }
}

struct ItemCard: View {
    @EnvironmentObject var m: AppModel
    let p: Prepared, plan: DispenseCyclePlan, i: Int, l: DraftLine
    var body: some View {
        let e = l.entry, off = l.declined || l.unavailable
        let max = DispenseFlow.maxPacks(p, plan, m.lines, i)
        Card(tint: e.packPrice == nil ? .orange : .clear) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(e.name.ifBlank("صنف \(e.code)")).font(.headline).foregroundStyle(off ? .secondary : .primary)
                    Text(e.packPrice.map { "كود \(e.code) · \($0.plain) ج للعلبة" } ?? "كود \(e.code) · مفيش سعر").font(.footnote).foregroundStyle(e.packPrice == nil ? .orange : .secondary)
                    if let w = DiagnosisSuggest.diabetesWarning(p.context.diagnosisText, e) { Text("⚠ \(w)").font(.footnote).foregroundStyle(.red) }
                    let sizes = CodeResolver.resolve(e.code).variants
                    if sizes.count > 1 {
                        Menu("غيّر الحجم ⇄") { ForEach(sizes, id: \.self) { v in Button("\(v.name) · \(v.packPrice?.plain ?? "مفيش سعر")") { m.pickVariant(i, v) } } }.font(.subheadline)
                    }
                    if let most = DispenseFlow.overCard(l, p.stage, plan.allowedMonths) { Text("⚠ أكتر من كمية الكارت (\(most))؛ راجعها على التذكرة").font(.footnote).foregroundStyle(.orange) }
                    // الجرد: what the custody holds of this item (only once its opening balance is in)
                    if let b = m.stockBalance(e, packs: l.packs) { Text(!off && b.short ? "⚠ \(b.text): أقل من الكمية" : b.text).font(.footnote).foregroundStyle(!off && b.short ? Color.red : Color.secondary) }
                }
                Spacer()
                if e.packPrice != nil && !off {
                    HStack(spacing: 6) {
                        Button { if l.packs > 0 { m.setPacks(i, l.packs - 1) } } label: { Text("−").frame(minWidth: 24, minHeight: 30) }.buttonStyle(.bordered).accessibilityLabel("قلّل \(e.name)")
                        Text("\(l.packs)").font(.title2).frame(minWidth: 36).accessibilityLabel("الكمية \(l.packs)")
                        Button { if l.packs >= max { m.log(m.basePlan?.allowedMonths == 0 ? "مفيش شهور مسموحة على القرار ده" : "ده أقصى كمية الفلوس تسمح بيها") } else { m.setPacks(i, l.packs + 1) } } label: { Text("+").frame(minWidth: 24, minHeight: 30) }.buttonStyle(.bordered).accessibilityLabel("زوّد \(e.name)")
                    }.environment(\.layoutDirection, .leftToRight)
                }
            }
            HStack {
                Text(off ? (l.declined ? "المريض مش عايزه" : "مش متوفر") : e.packPrice == nil ? "" : "أقصى كمية ممكنة \(max)").font(.footnote).foregroundStyle(.secondary)
                Spacer()
                if !off && e.packPrice != nil { Text("\(l.cost.fixed(2)) ج") }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    Chip(text: "المريض مش عايزه", color: l.declined ? .orange : .secondary) { m.lines[i].declined.toggle(); m.lines[i].unavailable = false; m.reviewRows = nil }
                    Chip(text: "مش متوفر", color: l.unavailable ? .orange : .secondary) { m.lines[i].unavailable.toggle(); m.lines[i].declined = false; m.reviewRows = nil }
                    Chip(text: "شيل", color: .secondary) { m.lines.remove(at: i); m.reviewRows = nil }
                }
            }
            if p.kidney != nil {
                DatePicker("تاريخ الصنف", selection: Binding(get: { (l.date ?? m.today).asDate }, set: { m.setLineDate(i, Day.today($0)) }), in: ...Date(), displayedComponents: .date)
                    .font(.footnote).foregroundStyle(l.date != nil ? .orange : .secondary)
            }
        }
    }
}

struct NameSearch: View {
    let pick: (CardEntry) -> Void
    @State private var q = ""
    var body: some View {
        NavigationView {
            List {
                TextField("هنا أول اسم الصنف، مثلاً كونكور", text: $q)
                ForEach(Array(CardSearch.find(q).prefix(12)), id: \.self) { e in Button("\(e.name)  ·  كود \(e.code)") { pick(e) } }
            }.navigationTitle("دوّر بالاسم")
        }.environment(\.layoutDirection, .rightToLeft)
    }
}

// MARK: review

struct ReviewView: View {
    @EnvironmentObject var m: AppModel
    @State private var editing: Int? = nil
    @State private var monthsEdit = false
    private func back() {
        if m.runReport == nil { m.screen = .dispense; return }
        // rows of the stopped run may be on the site: the quantities open only after the decree is read again
        m.confirm("ترجع للكميات؟", "هقرا القرار من الموقع تاني الأول عشان اللي اتحفظ ما يتكررش. لو عايز تكمّل نفس الصرفة ارجع ودوس «كمّل».") { m.reopen() }
    }
    var body: some View {
        if let p = m.prepared, let s = m.review() {
            Page(title: "مراجعة قبل الحفظ", back: back) {
                Text(p.context.patientName.ifBlank("اسم المريض مش ظاهر في الصفحة")).font(.title3.bold())
                Text("قرار \(m.decreeKey(p)) · صرف \(m.today.dmy)").font(.footnote).foregroundStyle(.secondary)
                Card {
                    let nothing = s.rows.isEmpty && !s.invoiceOnly && s.plan.allowedMonths > 0
                    Text(nothing ? DispenseFlow.NOTHING_GIVEN : p.addToPending ? "بيتضاف على الفاتورة المعلقة (من غير فاتورة جديدة)" :
                         !s.makeInvoice && p.kidney != nil && !s.kidneyMonths.isEmpty ? "من غير فاتورة دلوقتي: شهر \(s.kidneyMonths.count) من \(KidneyRules.INVOICE_EVERY)" :
                         !s.makeInvoice ? "حفظ بس، من غير فاتورة" :
                         s.months.isBlankK ? "مفيش شهور مسموحة" :
                         s.invoiceOnly ? "مفيش أصناف جديدة: فاتورة على المحفوظ — اسم المريض + \(s.months)" :
                         "عنوان الفاتورة: اسم المريض + \(s.months)")
                    if !p.addToPending && m.runReport == nil && (!nothing || !p.savedBefore.isEmpty) {
                        HStack {
                            Chip(text: (s.makeInvoice ? "اعمل فاتورة: أيوه" : "اعمل فاتورة: لأ، حفظ بس") + " ⇄", color: s.makeInvoice ? .primary : .orange) { m.invoiceChoice = !s.makeInvoice }
                            if s.makeInvoice { Chip(text: "الشهور ✎", color: m.titleMonths != nil ? .orange : .primary) { monthsEdit = true } }
                        }
                    }
                    if s.makeInvoice && !p.addToPending && !p.savedBefore.isEmpty {
                        Text("\(p.savedBefore.count) صف محفوظ من قبل (\(DispenseFlow.savedTotal(p.savedBefore).fixed(2)) ج) هيدخلوا في نفس الفاتورة").font(.footnote).foregroundStyle(.orange)
                    }
                    Text("الإجمالي \(s.total.fixed(2))  ·  المتبقي بعده \(s.after.fixed(2))").font(.subheadline).foregroundStyle(s.after < 0 ? .red : .secondary)
                }
                if p.context.deceased { Text("⚠ \(m.deceasedText(p))").bold().foregroundStyle(.red) }
                ForEach(s.warnings, id: \.self) { Text("⚠ \($0)").font(.footnote).foregroundStyle(.orange) }
                if m.runReport == nil { Text("دوس على أي صف تعدّل الكمية أو السعر أو الملاحظة").font(.caption).foregroundStyle(.secondary) }
                ForEach(Array(s.rows.enumerated()), id: \.offset) { i, r in
                    Button { if m.runReport == nil { editing = i } } label: {
                        Card {
                            HStack { Text(r.name).font(.headline); Spacer(); Text("\(r.qty) · \(r.total.plain) ج") }
                            if let d = r.date { Text("بتاريخ \(d.dmy)").font(.footnote).foregroundStyle(.orange) }
                            Text(r.note.ifBlank("بدون ملاحظة")).font(.footnote).foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain)
                }
                if s.rows.isEmpty && !s.invoiceOnly && s.plan.allowedMonths == 0 { Text(s.plan.generatedNote.ifBlank(DispenseCyclePlanner.NO_DISPENSE_NOTE)).foregroundStyle(.orange) }
                if let r = m.runReport {
                    Text(r.ok ? "اتحفظ: \(r.saved.joined(separator: "، "))" : "اتوقف:").bold().foregroundStyle(r.ok ? .green : .red)
                    if !r.ok {
                        if !r.saved.isEmpty { Text("اللي اتحفظ قبل الوقفة: \(r.saved.joined(separator: "، "))").font(.footnote).foregroundStyle(.orange) }
                        ForEach(r.problems, id: \.self) { Text("• \($0)").font(.footnote).foregroundStyle(.red) }
                        Text("قبل «كمّل» بص على الموقع واتأكد اللي اتحفظ؛ «كمّل» بيفوّت الصفوف اللي موجودة بالفعل.").font(.footnote).foregroundStyle(.secondary)
                        Button { m.resume() } label: { Text("كمّل").bold().modifier(Wide()) }.buttonStyle(.borderedProminent).disabled(m.busy)
                    }
                    Button { m.viewer = true } label: { Text("افتح الموقع").modifier(Wide()) }.buttonStyle(.bordered)
                    Button { m.newDecree() } label: { Text("قرار جديد").modifier(Wide()) }.buttonStyle(.bordered)
                } else if p.closed {
                    Text("القرار مغلق: الحساب ده للصرف بس، ومش هيتدخل على الموقع دلوقتي.").bold().foregroundStyle(.orange)
                    // nothing to give, or a finished decree, has no rows, so no button
                    if !s.blocked && !s.rows.isEmpty { Button { m.holdClosed(p, s.rows, s.months, s.makeInvoice) } label: { Text("احفظها لحد ما القرار يتفتح").bold().modifier(Wide()) }.buttonStyle(.borderedProminent).disabled(m.busy) }
                } else {
                    Button { m.screen = .dispense } label: { Text("رجوع للكميات").modifier(Wide()) }.buttonStyle(.bordered)
                }
            }
            // the one main button stays at the foot, however long the list is
            .safeAreaInset(edge: .bottom) {
                if m.runReport == nil && !p.closed {
                    Button { m.fillAndSave() } label: { Text("تعبئة وحفظ في الموقع").bold().modifier(Wide()) }.buttonStyle(.borderedProminent).disabled(m.busy)
                        .padding(.horizontal, 16).padding(.vertical, 8).background(.bar)
                }
            }
            .sheet(item: Binding(get: { editing.map { EditTarget(i: $0) } }, set: { editing = $0?.i })) { t in
                if let r = s.rows.getOrNull(t.i) { RowEditor(row: r) { q, tot, n in
                    let err = m.editRow(t.i, qty: q, total: tot, note: n); if err == nil { editing = nil }; return err
                } }
            }
            .sheet(isPresented: $monthsEdit) { MonthsEditor(current: s.months) { v in m.titleMonths = v; monthsEdit = false } }
        } else {
            Page(title: "مراجعة قبل الحفظ", back: { m.screen = m.prepared == nil ? .search : .dispense }) {
                Text("بيانات القرار ناقصة، فمش هقدر أعرض المراجعة. ارجع وافتح القرار تاني.").foregroundStyle(.red)
            }
        }
    }
}

struct EditTarget: Identifiable { let i: Int; var id: Int { i } }

struct RowEditor: View {
    let row: SiteRow
    let save: (String, String, String) -> String?
    @State private var qty = ""
    @State private var total = ""
    @State private var note = ""

    @State private var error: String? = nil
    var body: some View {
        NavigationView {
            Form {
                Section("الكمية على الموقع (أقراص أو وحدات، مش شرايط)") { TextField("", text: $qty).keyboardType(.numberPad).modifier(Digits()) }
                Section("الإجمالي بالجنيه") { TextField("", text: $total).keyboardType(.decimalPad).modifier(Digits()) }
                Section("الملاحظة") { TextField("", text: $note, axis: .vertical).lineLimit(2...5) }
                if let e = error { Text(e).foregroundStyle(.red) }
                Button("حفظ") { error = save(qty, total, note) }
            }.navigationTitle(row.name)
        }
        .environment(\.layoutDirection, .rightToLeft)
        .onAppear { qty = String(row.qty); total = row.total.plain; note = row.note }
    }
}

struct MonthsEditor: View {
    let current: String
    let done: (String?) -> Void
    @State private var v = ""
    var body: some View {
        NavigationView {
            Form {
                TextField("هنا شهور الفاتورة، مثلاً 12و1و2", text: $v)
                Button("تمام") { let t = ArabicDigits.toAscii(v).trimmedK; done(t.isEmpty ? nil : t) }
            }.navigationTitle("شهور عنوان الفاتورة")
        }
        .environment(\.layoutDirection, .rightToLeft)
        .onAppear { v = current }
    }
}

struct DoneView: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        let ok = m.doneProblems.isEmpty
        Page(title: ok ? "اتحفظ" : "الحفظ ما كملش") {
            Text(ok ? "الصرف اتحفظ في الموقع." : "اللي حصل:").font(.title3).foregroundStyle(ok ? .green : .red)
            ForEach(m.doneProblems, id: \.self) { Text("• \($0)").font(.footnote).foregroundStyle(.red) }
            if let r = m.runReport { Text(r.saved.joined(separator: "، ")).font(.footnote).foregroundStyle(.secondary) }
            Button { m.viewer = true } label: { Text("شوف الموقع").modifier(Wide()) }.buttonStyle(.bordered)
            Button { m.editInvoice() } label: { Text("عدّل الفاتورة").modifier(Wide()) }.buttonStyle(.bordered).disabled(m.busy)
            Button { m.viewInvoice() } label: { Text("عرض الفاتورة").modifier(Wide()) }.buttonStyle(.bordered).disabled(m.busy)
            Button { m.newDecree() } label: { Text("قرار جديد").bold().modifier(Wide()) }.buttonStyle(.borderedProminent)
        }
    }
}

/** Earlier invoices: months from title / note / dispense date, months lost to the delay rule, months left. */
struct PastCard: View {
    @EnvironmentObject var m: AppModel
    let p: Prepared, plan: DispenseCyclePlan
    @State private var open = false
    var body: some View {
        if !p.past.isEmpty, let start = p.context.startDate, let d = m.durationDays {
            let base = InvoiceMonths.summary(start, d, p.past)
            let s = p.kidney == nil ? InvoiceMonths.withPlan(base, plan) : base
            Card(tint: s.done ? .red : .clear) {
                Button { open.toggle() } label: { Text("الصرفيات اللي فاتت (\(p.past.count))  \(open ? "▲" : "▼")").bold() }.buttonStyle(.plain)
                if p.pastUnread { Text("⚠ مش كل الفواتير القديمة اتقرت؛ الحساب ده ممكن يكون ناقص — راجع الفواتير من الموقع").font(.footnote).foregroundStyle(.orange) }
                ForEach(Array(s.periods.filter { open || !$0.conflict.isBlankK }.enumerated()), id: \.offset) { _, pr in
                    let months = InvoiceMonths.parseMonths(pr.invoice.notes.first { !InvoiceMonths.parseMonths($0).isEmpty } ?? pr.invoice.title)
                    Text("• " + months.map(String.init).joined(separator: "و").ifBlank("؟") + (pr.invoice.dispenseDate.map { " — صرف \($0.dmy)" } ?? "") + (pr.invoice.pending ? " (معلقة)" : ""))
                        .font(.footnote).foregroundStyle(.secondary)
                    if !pr.conflict.isBlankK { Text("  ⚠ مش متطابقين: \(pr.conflict)").font(.caption).foregroundStyle(.orange) }
                }
                Text("اتصرف \(s.dispensed) من \(s.decreeMonths) شهور" + (s.lost > 0 ? "، ضاع \(s.lost) بالتأخير" : "") + " — فاضل \(s.remaining)")
                    .bold().foregroundStyle(s.done ? .red : .primary)
                if s.done && (s.lost == 0 || s.periods.count > 1) { Text("المريض صرف مدة قراره كاملة").bold().foregroundStyle(.red) }
                if p.past.contains(where: { !$0.receipt.isBlankK }) { Chip(text: "شوف الفواتير المحفوظة") { m.pickPastInvoice(p) } }
            }
        }
    }
}

struct MissingTarget: Identifiable { let dx: String; var id: String { dx } }

/** «+ تشخيص مش متصرفله علاج»: pick one of the decree's diagnoses (or type one) and why nothing was given for it. */
struct MissingDiagnosis: View {
    let chosen: String
    let fromDecree: [String]
    let add: (String) -> Void
    @State private var name = ""
    @State private var reason = 0
    @State private var error = false
    private let reasons = ["نفاذ المبلغ", "مش متوفر", "المريض مش عايزه"]
    var body: some View {
        NavigationView {
            Form {
                if !fromDecree.isEmpty {
                    Section("اختار من تشخيصات القرار:") {
                        ForEach(fromDecree, id: \.self) { dx in
                            Button { name = dx } label: { HStack { Text(dx).foregroundStyle(.primary); Spacer(); if name == dx { Text("✓") } } }
                        }
                    }
                }
                Section(fromDecree.isEmpty ? "التشخيص" : "أو اكتب:") {
                    TextField("هنا التشخيص، مثلاً: القصور الكلوي", text: $name)
                    if error { Text("اكتب التشخيص").foregroundStyle(.red) }
                }
                Section("السبب") {
                    ForEach(reasons.indices, id: \.self) { i in
                        Button { reason = i } label: { HStack { Text(reasons[i]).foregroundStyle(.primary); Spacer(); if reason == i { Text("✓") } } }
                    }
                }
                Button("ضيف") {
                    let n = name.trimmedK
                    if n.isEmpty { error = true; return }
                    let label = "علاج \(n)"
                    add(reason == 1 ? DispenseCyclePlanner.unavailableNote(label) : reason == 2 ? DispenseCyclePlanner.declinedNote(label) : DispenseCyclePlanner.shortageZeroNote(label))
                }
            }.navigationTitle("علاج مش متصرف")
        }
        .environment(\.layoutDirection, .rightToLeft)
        .onAppear { name = chosen }
    }
}

/** One row saved on the site with no invoice yet: its cells, then «تعديل» and «إلغاء» on the site. */
struct SavedRow: View {
    @EnvironmentObject var m: AppModel
    let index: Int, line: String
    // nil = the decree page (no invoice yet); else the pending invoice, whose lines share one date
    var href: String? = nil, all: [Int] = []
    var body: some View {
        let cells = AppModel.savedCells(line)
        Card {
            if let a = cells.getOrNull(0) { Text(a).bold() }
            if let b = cells.getOrNull(1) { Text(b).font(.subheadline) }
            if cells.count > 2 { Text(AppModel.pieces(Array(cells.dropFirst(2)))).font(.footnote).foregroundStyle(.secondary) }
            HStack {
                Button { m.editSaved(index, line, href: href, all: all) } label: { Text("تعديل").modifier(Wide()) }.buttonStyle(.bordered).disabled(m.busy)
                Button { m.cancelSaved(index, line, href: href) } label: { Text("إلغاء").modifier(Wide()) }.buttonStyle(.bordered).tint(.red).disabled(m.busy)
            }
        }
    }
}

struct SavedEditor: View {
    @EnvironmentObject var m: AppModel
    let e: SavedEdit
    @State private var qty = ""
    @State private var total = ""
    @State private var date = ""
    @State private var allLines = true
    @State private var notes = ""
    @State private var error: String? = nil
    var body: some View {
        NavigationView {
            Form {
                Section("الكمية على الموقع (أقراص/وحدات، مش شرايط)") { TextField("", text: $qty).keyboardType(.numberPad).modifier(Digits()) }
                Section("التكلفة الإجمالية بالجنيه") { TextField("", text: $total).keyboardType(.decimalPad).modifier(Digits()) }
                if e.hasDate { Section("تاريخ الصرف (يوم/شهر/سنة)") { TextField("مثلاً 15/12/2026", text: $date) } }
                if e.hasNotes { Section("ملاحظات") { TextField("", text: $notes, axis: .vertical).lineLimit(2...5) } }
                if e.hasDate && e.all.count > 1 && m.prepared?.kidney == nil { Toggle("غيّر التاريخ لكل أصناف الفاتورة", isOn: $allLines) }
                if let x = error { Text(x).foregroundStyle(.red) }
                Button("احفظ التعديل") { error = m.applySavedEdit(e, qty: qty, total: total, date: date, notes: notes, allLines: allLines) }
                Button("رجوع", role: .cancel) { m.savedEdit = nil }
            }.navigationTitle(e.title)
        }
        .environment(\.layoutDirection, .rightToLeft)
        .onAppear { qty = e.qty; total = e.total; date = InvoiceEdit.parseDate(e.date)?.dmy ?? e.date; notes = e.notes }
    }
}

/** Under each decree: the real day, who dispensed it, its ticket, the dispense date when it was set back, and what was given. */
func historyLine(_ h: HistoryEntry) -> String {
    func day(_ s: String) -> String { Day.parse(s)?.dmy ?? s }
    let head = ["اتصرف \(day(h.day))", h.by.isBlankK ? nil : h.by, h.ticket.map { "تذكرة \($0)" }, h.date != h.day ? "بتاريخ \(day(h.date)) على الموقع" : nil]
        .compactMap { $0 }.joined(separator: "  ·  ")
    let given = h.onCard().map { "\($0.0.name) ×\($0.1)" }.joined(separator: "، ")
    return given.isEmpty ? head : head + "\n" + given
}

/** A bar with no known end: a slow left-right pulse, so it reads as "working". */
struct Sweep: ViewModifier {
    @State private var on = false
    func body(content: Content) -> some View {
        content.opacity(on ? 1 : 0.35)
            .onAppear { withAnimation(.easeInOut(duration: 0.7).repeatForever()) { on = true } }
    }
}

/** Name first from the right: iOS lays a mixed line out by the language of the app, not by its first letter. */
func rtl(_ s: String) -> String { "\u{202B}\(s)\u{202C}" }

/** Number boxes laid out left-to-right: digits typed into an empty right-to-left box sometimes stayed hidden until retyped. */
struct Digits: ViewModifier {
    var on = true
    func body(content: Content) -> some View {
        content.multilineTextAlignment(on ? .trailing : .leading).environment(\.layoutDirection, on ? .leftToRight : .rightToLeft)
    }
}

let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
