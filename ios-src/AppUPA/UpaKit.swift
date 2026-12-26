import SwiftUI
import WebKit

typealias Act = @MainActor () -> Void
typealias Job = @MainActor () async throws -> Void

func dm(_ day: Day) -> String { "\(day.day)/\(day.month)" + (day.year == Day.today().year ? "" : "/\(day.year)") }
func my(_ day: Day) -> String { "\(day.month)/\(day.year)" }
func daysText(_ ds: [Day]) -> String {
    switch ds.count {
    case 0: return ""
    case 1: return "يوم \(dm(ds[0]))"
    case 2: return "يومين \(dm(ds[0])) و\(dm(ds[1]))"
    default: return "\(ds.count) \(ds.count <= 10 ? "أيام" : "يوم") من \(dm(ds.first!)) لـ \(dm(ds.last!))"
    }
}
func monthsText(_ n: Int) -> String { n == 1 ? "شهر" : n == 2 ? "شهرين" : n <= 10 ? "\(n) شهور" : "\(n) شهر" }
/** UPA's English names inside an Arabic line: each keeps its own order, and the numbers after it stay after it. */
func en(_ name: String) -> String { "\u{2068}\(name)\u{2069}" }
/** Every line from right to left, also one that starts with «UPA». */
func rtlLines(_ s: String) -> String { s.components(separatedBy: "\n").map { rtl($0) }.joined(separator: "\n") }
/** The chosen one is told by its mark too, not by its colour alone. */
func mark(_ s: String, _ on: Bool) -> String { on ? "✓ \(s)" : s }

/** One piece of a page. The pages are written as on Android: a column that lines, buttons and boxes are put into, and that may change while it is open. */
@MainActor
final class UpaBox: ObservableObject, Identifiable {
    enum Kind { case column, card, note, main, button, pair, chips, field, side, day, tick }
    struct Choice: Identifiable { let id: Int, text: String, on: Bool, tap: Act }
    let kind: Kind
    @Published var text = ""
    @Published var color = Color.secondary
    @Published var hidden = false
    @Published var error: String? = nil
    @Published var kids: [UpaBox] = []
    @Published var choices: [Choice] = []
    @Published var date = Date()
    @Published var on = false
    var size: CGFloat = 13, bold = false, label = "", hint = "", keys = UIKeyboardType.default, secure = false
    var tap: Act? = nil
    var changed: Act = {}

    init(_ kind: Kind = .column) { self.kind = kind }
    @discardableResult private func add(_ b: UpaBox) -> UpaBox { kids.append(b); return b }

    @discardableResult func note(_ s: String, _ color: Color = .secondary, _ size: CGFloat = 13, bold: Bool = false) -> UpaBox {
        let b = UpaBox(.note); b.text = s; b.color = color; b.size = size; b.bold = bold; return add(b)
    }
    @discardableResult func main(_ s: String, _ tap: @escaping Act) -> UpaBox { let b = UpaBox(.main); b.text = s; b.tap = tap; return add(b) }
    @discardableResult func button(_ s: String, _ tap: @escaping Act) -> UpaBox { let b = UpaBox(.button); b.text = s; b.tap = tap; return add(b) }
    func pair(_ a: String, _ fa: @escaping Act, _ b: String, _ fb: @escaping Act) { let p = add(UpaBox(.pair)); p.button(a, fa); p.button(b, fb) }
    @discardableResult func card(_ stroke: Color = .clear, tap: Act? = nil, _ build: (UpaBox) -> Void) -> UpaBox {
        let b = UpaBox(.card); b.color = stroke; b.tap = tap; build(b); return add(b)
    }
    @discardableResult func column(_ build: (UpaBox) -> Void = { _ in }) -> UpaBox { let b = UpaBox(); build(b); return add(b) }
    /** A wide part and a narrow one beside it. */
    @discardableResult func side(_ wide: (UpaBox) -> Void, _ narrow: (UpaBox) -> Void) -> UpaBox { let s = UpaBox(.side); s.column(wide); s.column(narrow); return add(s) }
    /** One choice out of a few, side by side. The answer chooses as if he had tapped. */
    @discardableResult func chips<T: Equatable>(_ all: [(String, T)], _ now: T?, _ set: @escaping @MainActor (T) -> Void) -> @MainActor (T) -> Void {
        let b = add(UpaBox(.chips))
        @MainActor func draw(_ on: T?) {
            b.choices = all.enumerated().map { i, x in Choice(id: i, text: mark(x.0, x.1 == on), on: x.1 == on, tap: { set(x.1); draw(x.1) }) }
        }
        draw(now)
        return { set($0); draw($0) }
    }
    /** As [chips], where [pick] draws the page again itself: until it does, and when it fails, the mark stays on what is so. */
    func choice<T: Equatable>(_ all: [(String, T)], _ now: T, _ pick: @escaping @MainActor (T) -> Void) {
        add(UpaBox(.chips)).choices = all.enumerated().map { i, x in Choice(id: i, text: mark(x.0, x.1 == now), on: x.1 == now, tap: { pick(x.1) }) }
    }
    func pick(_ stores: [Depot], _ now: Depot?, _ set: @escaping @MainActor (Depot) -> Void) { chips(stores.map { ($0.label, $0) }, now, set) }
    @discardableResult func field(_ label: String, _ hint: String, _ value: String = "", keys: UIKeyboardType = .default, secure: Bool = false) -> UpaBox {
        let b = UpaBox(.field); b.label = label; b.hint = hint; b.text = value; b.keys = keys; b.secure = secure; return add(b)
    }
    @discardableResult func qty(_ label: String, _ hint: String, _ value: String) -> UpaBox { field(label, hint, value, keys: .numberPad) }
    @discardableResult func tick(_ s: String, _ on: Bool) -> UpaBox { let b = UpaBox(.tick); b.text = s; b.on = on; return add(b) }
    @discardableResult func calendar(_ day: Day) -> UpaBox {
        let b = UpaBox(.day); var c = DateComponents(); c.year = day.year; c.month = day.month; c.day = day.day; c.hour = 12
        b.date = Calendar(identifier: .gregorian).date(from: c) ?? Date(); return add(b)
    }
    /** The typed whole number, or nil with the reason under its box. [blank]: what an empty box means. */
    func whole(blank: Int? = nil) -> Int? {
        error = nil
        if text.isBlankK, let b = blank { return b }
        if let n = ArabicDigits.whole(text) { return n }
        error = ArabicDigits.wholeError(text) ?? "اكتب رقم صحيح"; return nil
    }
    var typed: String { text.trimmedK }
}

struct UpaBoxView: View {
    @ObservedObject var b: UpaBox
    var body: some View { if !b.hidden { content } }

    private func font(_ n: CGFloat) -> Font {
        let f: Font = n >= 24 ? .title : n >= 17 ? .title3 : n >= 16 ? .headline.weight(.regular) : n >= 15 ? .callout : n >= 14 ? .subheadline : .footnote
        return b.bold ? f.bold() : f
    }
    private var kids: some View { ForEach(b.kids) { UpaBoxView(b: $0) } }

    @ViewBuilder private var content: some View {
        switch b.kind {
        case .column: VStack(alignment: .leading, spacing: 10) { kids }.frame(maxWidth: .infinity, alignment: .leading)
        case .card:
            if let t = b.tap { Button { t() } label: { Card(tint: b.color) { kids }.contentShape(Rectangle()) }.buttonStyle(.plain) }
            else { Card(tint: b.color) { kids } }
        case .note: Text(rtlLines(b.text)).font(font(b.size)).foregroundStyle(b.color).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        case .main: Button { b.tap?() } label: { Text(b.text).bold().modifier(Wide()) }.buttonStyle(.borderedProminent)
        case .button: Button { b.tap?() } label: { Text(b.text).modifier(Wide()) }.buttonStyle(.bordered)
        case .pair: HStack(alignment: .top, spacing: 8) { kids }
        case .side: HStack(alignment: .center, spacing: 10) {
            if b.kids.count == 2 { UpaBoxView(b: b.kids[0]); UpaBoxView(b: b.kids[1]).frame(width: 104) }
        }
        case .chips:
            ScrollView(.horizontal, showsIndicators: false) { HStack { ForEach(b.choices) { c in Chip(text: c.text, color: c.on ? .green : .secondary) { c.tap() } } } }
        case .field: field
        case .tick: Toggle(isOn: $b.on) { Text(rtlLines(b.text)).font(.subheadline) }
        case .day:
            DatePicker("اليوم", selection: $b.date, displayedComponents: .date).datePickerStyle(.graphical).labelsHidden().environment(\.calendar, Calendar(identifier: .gregorian))
        }
    }
    private var field: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !b.label.isEmpty { Text(b.label).font(.footnote).foregroundStyle(.secondary) }
            Group { if b.secure { SecureField(b.hint, text: $b.text) } else { TextField(b.hint, text: $b.text) } }
                .textFieldStyle(.roundedBorder).keyboardType(b.keys).autocorrectionDisabled().textInputAutocapitalization(.never)
                .modifier(Digits(on: b.keys != .default || b.secure)).accessibilityLabel(b.label.isEmpty ? b.hint : b.label)
                .onChange(of: b.text) { _ in b.error = nil; b.changed() }
            if let e = b.error { Text(e).font(.footnote).foregroundStyle(.red) }
        }
    }
}

/** A question over the page. A button whose answer is false leaves it open. */
@MainActor
final class UpaDialog: Identifiable {
    struct Button: Identifiable { let id: Int, text: String, strong: Bool, go: @MainActor () -> Bool }
    let title: String, box = UpaBox()
    var buttons: [Button] = []
    init(_ title: String) { self.title = title }
}

struct UpaWeb: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ v: WKWebView, context: Context) {}
}

/** The whole UPA part: the site itself lies under these pages, logged in by him. */
struct UpaScreen: View {
    @StateObject private var u: UpaModel
    init(_ entry: UpaHook.Entry, close: @escaping Act) { _u = StateObject(wrappedValue: UpaModel(entry, close: close)) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { u.goBack() } label: { Text("→ رجوع").frame(minHeight: 44).contentShape(Rectangle()) }
                Text(rtl(u.heading)).font(.title3.bold()).lineLimit(2).accessibilityAddTraits(.isHeader)
                Spacer()
            }.padding(.horizontal, 16)
            if u.siteOpen {
                ScrollView(.horizontal, showsIndicators: false) { HStack { ForEach(u.chips) { SiteChip(c: $0) } }.padding(.horizontal, 16).padding(.bottom, 6) }
            }
            ZStack {
                ForEach(0..<2, id: \.self) { i in
                    if let w = u.webs[i] {
                        // always laid out and awake: its scripts go on under the app's own page
                        UpaWeb(web: w).id(ObjectIdentifier(w)).environment(\.layoutDirection, .leftToRight).zIndex(i == u.front ? 1 : 0)
                            .allowsHitTesting(u.siteOpen && i == u.front).accessibilityHidden(!(u.siteOpen && i == u.front))
                    }
                }
                // stays under the site too, so that he comes back to his place in it
                ScrollView { UpaBoxView(b: u.box).padding(16) }.scrollDismissesKeyboard(.interactively).id(u.pageId)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(.systemBackground))
                    .opacity(u.siteOpen ? 0 : 1).allowsHitTesting(!u.siteOpen).accessibilityHidden(u.siteOpen).zIndex(2)
                if u.shade { shade.zIndex(3) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if u.busy {
                Group {
                    if let p = u.percent { HStack { ProgressView(value: Double(min(max(p, 0), 100)) / 100).tint(.green); Text("\(p)%").font(.footnote.bold()).foregroundStyle(.green).monospacedDigit() } }
                    else { ProgressView(value: 0.3).tint(.green).modifier(Sweep()) }
                }.padding(.horizontal, 12).padding(.vertical, 6)
            }
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        .overlay(alignment: .bottom) {
            if let t = u.toastText {
                Text(rtlLines(t)).font(.subheadline).padding(14).background(RoundedRectangle(cornerRadius: 12).fill(Color(.tertiarySystemBackground)).shadow(radius: 6)).padding(20)
                    .onTapGesture { u.toastText = nil }
            }
        }
        .overlay { ForEach(u.dialogs) { d in UpaDialogView(u: u, d: d) } }
        .environment(\.layoutDirection, .rightToLeft)
        .accessibilityAddTraits(.isModal)
        .onAppear { u.begin() }
        .onDisappear { u.closed() }
    }
    /** Over the page while a job is on: its buttons belong to what the job is about to replace. */
    private var shade: some View {
        ZStack {
            Color.black.opacity(u.steps.isEmpty ? 0.001 : 0.6).contentShape(Rectangle())
            if !u.steps.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(u.steps.enumerated()), id: \.offset) { i, s in Text(rtl(i == u.steps.count - 1 ? "\(s)…" : "✓ \(s)")).font(.callout) }
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemBackground))).padding(24).accessibilityElement(children: .combine)
            }
        }
    }
}

struct SiteChip: View {
    let c: UpaModel.SiteButton
    var body: some View {
        let t = Text(c.text).font(.subheadline).padding(.horizontal, 10).padding(.vertical, 6).background(Capsule().stroke(Color.secondary.opacity(0.5))).frame(minHeight: 44).contentShape(Rectangle())
        // a long press changes or forgets what he saved
        t.onTapGesture { c.tap() }.onLongPressGesture { c.hold?() }.accessibilityAddTraits(.isButton)
            .accessibilityAction { c.tap() }.accessibilityAction(named: "تغيير") { c.hold?() }
    }
}

struct UpaDialogView: View {
    let u: UpaModel, d: UpaDialog
    @State private var high: CGFloat = 100
    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
            VStack(spacing: 12) {
                Text(rtlLines(d.title)).font(.headline).frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
                // as high as what is in it, and one view always: another one would take the keyboard away from the box he types in
                ScrollView { UpaBoxView(b: d.box).background(GeometryReader { g in Color.clear.onAppear { high = g.size.height }.onChange(of: g.size.height) { high = $0 } }) }.frame(maxHeight: high)
                ForEach(d.buttons) { b in
                    if b.strong { Button { press(b) } label: { Text(b.text).bold().modifier(Wide()) }.buttonStyle(.borderedProminent) }
                    else { Button { press(b) } label: { Text(b.text).modifier(Wide()) }.buttonStyle(.bordered) }
                }
            }.padding(18).frame(maxWidth: 420).background(RoundedRectangle(cornerRadius: 16).fill(Color(.systemBackground))).padding(18)
        }.accessibilityAddTraits(.isModal)
    }
    private func press(_ b: UpaDialog.Button) { if b.go() { u.close(d) } }
}
