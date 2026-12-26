import SwiftUI
import WebKit

/** Port of UpaActivity.kt: the pages of UPA, one job at a time, and the logins. */
@MainActor
final class UpaModel: ObservableObject {
    struct SiteButton: Identifiable { let id: Int, text: String, hold: Act?, tap: Act }
    static let USER = "input[name=username]", PERMITS = "بشوف الأذونات اللي اتستلمت"
    /** The site's own pages, for what has no page here. */
    static let ROUTES: [(String, String)] = [("الأرصدة", "/inventory/inventories"), ("استلام مبدئي", "/inventory/Receive"), ("لجان الفحص", "/inventory/AddToStock"), ("نقل عهدة", "/inventory/TransferInventory"),
        ("استهلاك", "/inventory/CreateWithdrawl"), ("طلب إمداد", "/requests/drugs/createPR"), ("متابعة الطلبات", "/requests/drugs/approvals"), ("تتبع طلب", "/requests/orders-tracking"),
        ("تقرير المخزون", "/inventory/InventoryReport"), ("حركة المخزن", "/inventory/InventoryActions")]

    // what the screen shows
    @Published var heading = "UPA"
    @Published var box = UpaBox()
    @Published var pageId = UUID()
    @Published var siteOpen = false
    @Published var chips: [SiteButton] = []
    @Published var webs: [WKWebView?] = [nil, nil]
    /** The login whose page is on the screen when the site is. */
    @Published var front = 0
    @Published var shade = false
    @Published var busy = false
    @Published var percent: Int? = nil
    @Published var steps: [String] = []
    @Published var dialogs: [UpaDialog] = []
    @Published var toastText: String? = nil

    let sync = StockSync.shared, store = UpaHook.store, web = UpaSite.shared, desk: UpaDesk
    var today: Day { Day.today() }
    var custody = Custody.NAFAQA
    /** The batches of each custody as last read from UPA. */
    private var kept: [Custody: [UpaRow]] = [:]
    var rows: [UpaRow]? { kept[custody] }
    func rowsOf(_ c: Custody) -> [UpaRow] { kept[c] ?? [] }
    /** What of the permits waits for him, in each custody whose balance was read. */
    var brought: [Custody: Brought] = [:]
    /** What the app did by itself since this screen opened. */
    var news: [Custody: [String]] = [:]
    func say(_ c: Custody, _ s: String) { news[c] = (news[c] ?? []).filter { $0 != s } + [s] }
    var main: Depot { mainOf(custody) }
    func mainOf(_ c: Custody) -> Depot { Depot.of(c).first { $0.main }! }
    var by: String { Names.by }

    private let leave: Act
    private var day: Day?
    /** Where «رجوع» goes; nil closes the screen. */
    private var up: Act? = nil
    private var atHome = false
    private var login: Task<Void, Never>? = nil
    /** The site's login page is open. */
    private var signing = false
    private var job: Task<Void, Never>? = nil
    private var filling: Task<Void, Never>? = nil
    /** The look at the received permits, behind the first page. */
    private var bringing: Task<Void, Never>? = nil
    /** Something is being written: leaving now would leave its result unknown. */
    private var sending = false
    /** He stopped the reading himself: nothing is wrong with the account. */
    private var stopped = false
    private var begun = false

    init(_ e: UpaHook.Entry, close: @escaping Act) {
        leave = close; day = e.day; desk = UpaDesk(UpaSite.shared, UpaHook.store)
        if let c = e.custody { custody = c }
        desk.step = { [weak self] s in self?.step(s) }
    }
    /** The page and its buttons hold on to this screen: they are let go with it. */
    func closed() {
        login?.cancel(); job?.cancel(); filling?.cancel(); bringing?.cancel()
        web.onGone = { _ in }; box = UpaBox(); up = nil; chips = []; dialogs = []; UIApplication.shared.isIdleTimerDisabled = false
    }

    func toast(_ m: String) {
        if Task.isCancelled { return }
        toastText = m
        Task { await sleep(m.count > 60 ? 6 : 4); if self.toastText == m { self.toastText = nil } }
    }
    func saved(_ ok: Bool, _ then: Act = {}) { if ok { then() } else { toast("الموبايل ما قدرش يحفظ") } }

    // MARK: questions
    func close(_ d: UpaDialog) { dialogs.removeAll { $0 === d } }
    /** [then] answers whether the question may close. The boxes that [body] makes are read in it as they are: a capture list would copy them before they are made. */
    func dialog(_ title: String, _ message: String = "", yes: String? = nil, no: String = "رجوع", other: (String, Act)? = nil, body: (UpaBox) -> Void = { _ in }, then: @escaping @MainActor () -> Bool = { true }) {
        if Task.isCancelled { return }
        let d = UpaDialog(title)
        if !message.isEmpty { d.box.note(message, .primary, 14) }
        body(d.box)
        var bs: [UpaDialog.Button] = []
        if let y = yes { bs.append(.init(id: 0, text: y, strong: true, go: then)) }
        if let o = other { bs.append(.init(id: 1, text: o.0, strong: false, go: { o.1(); return true })) }
        bs.append(.init(id: 2, text: no, strong: false, go: { true }))
        d.buttons = bs; dialogs.append(d)
    }
    func menu(_ title: String, _ all: [(String, Act)]) {
        if Task.isCancelled { return }
        let d = UpaDialog(title)
        for (s, go) in all { d.box.button(s) { [weak d] in if let x = d { self.close(x) }; go() } }
        d.buttons = [.init(id: 2, text: "رجوع", strong: false, go: { true })]; dialogs.append(d)
    }
    func sure(_ title: String, _ message: String = "", yes: String = "أيوه", _ go: @escaping Act) { dialog(title, message, yes: yes, then: { go(); return true }) }
    func pickDay(_ day: Day, _ go: @escaping @MainActor (Day) -> Void) {
        var c: UpaBox? = nil
        dialog("اختار اليوم", yes: "تمام", body: { c = $0.calendar(day) }, then: { if let x = c { go(Day.today(x.date)) }; return true })
    }

    // MARK: pages
    /** While something is being read, back only stops it: he stays where he is, and its page does not come up later over another one. */
    func goBack() {
        if let d = dialogs.last { return close(d) }
        if sending { return toast("لسه بيسجل على UPA؛ ثواني") }
        if job == nil { if let f = up { f() } else { leave() }; return }
        stopJob(); idle(); toast("وقّفت القراية. مفيش حاجة بتتسجل على UPA دلوقتي"); if rows == nil { stopped = true; home() }
    }
    /** The keyboard goes with what lies under the new page. */
    private func noKeys() { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
    private func stopJob() { job?.cancel(); job = nil }

    /** A page of the app over the site. [top]: something new stands at its head. */
    func page(_ name: String, _ up: Act?, top: Bool = false, _ build: (UpaBox) -> Void) {
        if Task.isCancelled { return } // he stopped what was going to open it
        if siteOpen { noKeys() }
        filling?.cancel()
        if top || siteOpen || heading != name { pageId = UUID() } // the same page drawn again stays where he was
        heading = name; self.up = up; atHome = false; siteOpen = false
        let b = UpaBox(); build(b); box = b
    }
    /** The site itself, of the login [i]. */
    private func site(_ name: String, _ i: Int, _ up: Act?) {
        noKeys()
        if !signing { filling?.cancel() } // the page under a login comes back as it was
        heading = name; self.up = up; atHome = false; front = i
        var cs: [SiteButton] = []
        func chip(_ s: String, hold: Act? = nil, _ tap: @escaping Act) { cs.append(SiteButton(id: cs.count, text: s, hold: hold, tap: tap)) }
        if signing {
            for u in UpaVault.users {
                chip(u, hold: { self.sure("تمسح «\(u)» من البرنامج؟") {
                    if UpaVault.set(["users": UpaVault.users.filter { $0 != u }.joined(separator: "\n"), "pages|\(u)": ""]) { self.site(name, i, up) } else { self.toast("الموبايل ما قدرش يمسحه") }
                } }) { Task { _ = await self.web.type(i, UpaModel.USER, u) } }
            }
        } else { chip("الكود الثابت", hold: { self.askCode() }) { self.fixedCode() } }
        chip("حدّث الصفحة") { if self.signing { self.web.reload(i) } else { self.reloadSite(i) } }
        if !signing { for (s, path) in UpaModel.ROUTES { chip(s) { self.need(path, s) { self.openSite(path, up) } } } }
        chips = cs; siteOpen = true
    }
    /** The site's page [path], of the account that has it. */
    private func openSite(_ path: String, _ up: Act?) { let i = web.tab(path) ?? 0; site("موقع UPA", i, up); Task { await self.web.go(i, path) } }
    /** The site's windows open only on a page that shows, so it is the upper one under the app's own page. */
    func awake(_ path: String) { front = web.tab(path) ?? 0 }

    /** The fixed code. false = it is not in the Keychain. */
    var code: String { UpaVault.get("code") }
    func keepCode(_ v: String) { if v != code { toast(UpaVault.set(["code": v]) ? "الكود الثابت اتحفظ ✓" : "الموبايل ما قدرش يحفظ الكود") } }
    /** Into the window «التحقق من مدير نظام جهتك» open on the site. */
    private func fixedCode() {
        if code.isEmpty { return askCode() }
        Task { if !(await self.web.type(self.front, "#user_pin", self.code)) { self.toast("افتح نافذة «التحقق» على الموقع الأول، وبعدها دوس هنا. لتغيير الكود دوس دوسة طويلة") } }
    }
    private func askCode() {
        var e: UpaBox? = nil
        dialog("الكود الثابت", yes: "احفظ", other: ("امسحه", { if !UpaVault.set(["code": ""]) { self.toast("⚠ الموبايل ما قدرش يمسحه") } }),
               body: { e = $0.field("الكود الثابت بتاع مدير نظام الجهة", "بيتحفظ مشفّر على الموبايل ده بس", secure: true) }, then: { if let t = e?.typed, !t.isEmpty { self.keepCode(t) }; return true })
    }
    /** What he does on the site may change the balance: it is read again on the way back to [up]. */
    func sitePage(_ path: String, _ up: Job? = nil) {
        need(path, UpaModel.ROUTES.first { $0.1 == path }?.0 ?? "الصفحة دي") { self.openSite(path) { self.reread(up) } }
    }
    private func reloadSite(_ i: Int) { sure("تسجّل دخول من الأول؟", "UPA بينسى تسجيل الدخول لما الصفحة تتحدّث.") { self.web.reload(i); if i == 0 { self.begin() } else { self.home() } } }

    // MARK: jobs
    /** The number of the last job. One that he stopped may end later, and leaves the next one's bar alone. */
    private var turn = 0
    private func show(_ p: Int?) { busy = true; percent = p }
    private func hide() { busy = false; percent = nil }
    private func idle() { hide(); shade = false; steps = []; UIApplication.shared.isIdleTimerDisabled = false }
    /** One job at a time, with the moving bar at the foot of the page. The phone stays lit meanwhile. */
    func work(_ block: @escaping Job) {
        if Task.isCancelled { return }
        if job != nil { return toast("استنى اللي شغال يخلص") }
        turn += 1; let mine = turn
        show(nil); shade = true; UIApplication.shared.isIdleTimerDisabled = true
        job = Task {
            do {
                if let b = self.bringing { self.step(UpaModel.PERMITS); await b.value }
                try Task.checkCancellation(); try await block()
            } catch {}
            if mine == self.turn { self.idle(); self.job = nil }
        }
    }
    /** What the job does now, in the middle of the screen; what it did before gets its tick. [percent]: how far it is, when that is known. */
    func step(_ s: String, _ percent: Int? = nil) { if Task.isCancelled { return }; if steps.last != s { steps.append(s) }; show(percent) }
    func progress(_ p: Int) { if !Task.isCancelled { show(p) } }
    /** [work] that changes something: he can't leave it before its result is on the screen. */
    func write(_ block: @escaping Job) { write(then: {}, block) }
    /** [then] only reads, so back stops it. */
    func write(then: @escaping Job, _ block: @escaping Job) {
        work { self.sending = true; do { defer { self.sending = false }; try await block() }; try await then() }
    }
    /** Goes on filling the open page while he reads it, and ends with it. */
    func fill(_ block: @escaping Job) { filling = Task { do { try await block() } catch {} } }

    // MARK: login
    /** Waits for his login on the site's own page when there is none, then reads the balance. [after]: the step that found the login gone goes on. */
    func begin(_ after: Act? = nil) {
        if after == nil && begun && login == nil && job == nil && kept[custody] != nil { return }
        begun = true; noKeys()
        login?.cancel(); bringing?.cancel(); bringing = nil; signing = false; hide(); kept = [:]; brought = [:]; news = [:]
        webs[0] = web.attach(0); if web.opened(1) { webs[1] = web.attach(1) }
        web.onGone = { [weak self] i in
            guard let s = self else { return }
            s.webs[i] = nil
            if i == 0 { s.stopJob(); s.idle(); s.sending = false; s.begin() } // a request on its way is on the disk, and is checked after the login
            else if s.front == 1 && s.siteOpen { s.login?.cancel(); s.signing = false; s.home() }
        }
        page("UPA", nil) { $0.note("بفتح UPA…", .secondary, 15) } // whatever was open goes away at once: the answer to the next question may take a minute
        login = Task {
            do {
                if !(try await self.signIn(0, "سجّل دخول على UPA", nil, nil)) {
                    self.page("UPA", nil) { b in b.note("موقع UPA ما فتحش. راجع النت", .red, 16); b.main("حاول تاني") { self.begin(after ?? {}) } }
                    return
                }
                self.waiting(nil); self.show(nil)
                _ = try await self.refresh()
                self.hide()
                let d = self.day; self.day = nil
                self.home()
                if self.rows == nil { return }
                if d != nil && self.store.pending == nil { self.matchNow(read: true) } else { after?() }
            } catch {}
        }
    }

    /** Waits for his login on the site's own page of the login [i]. [path]: the page it is needed for. false = the site did not open. */
    private func signIn(_ i: Int, _ title: String, _ path: String?, _ up: Act?) async throws -> Bool {
        let there = await web.signedIn(i); try Task.checkCancellation()
        if there { return true }
        if web.failed(i) { web.reload(i) } // it did not open an earlier time
        signing = true; site(title, i, up)
        var odd = 0, mute = 0, user = "", typed = false
        while true {
            let ok = await web.signedIn(i); try Task.checkCancellation()
            if ok { break }
            if web.failed(i) { signing = false; hide(); return false }
            try await Task.sleep(nanoseconds: 800_000_000)
            let p = await web.page(i); try Task.checkCancellation()
            if !p.user.isBlankK { user = p.user.trimmedK }
            if p.login { hide() } else { show(nil) } // opening, or on its way in
            // the account that had this page before, or that he opened with the last time; the password is his to type
            if !typed && p.login && p.user.isBlankK {
                typed = true
                if let u = UpaVault.users.first(where: { u in path.map { UpaVault.had(u).contains($0) } ?? (u == UpaVault.get("last")) }) { _ = await web.type(i, UpaModel.USER, u) }
            }
            odd = p.login || p.ready ? 0 : odd + 1
            if odd == 40 { toast("لو دخلت وفضلت هنا: UPA غيّر حاجة في موقعه، والتسجيل من البرنامج واقف. الموقع نفسه شغال من هنا") }
            mute = p.ready && !p.login ? mute + 1 : 0 // the page shows him in, and nothing answers
            if mute % 10 == 5 { toast("UPA مابيردش: راجع النت. ولو النت شغال، دوس «حدّث الصفحة» وسجّل دخول من الأول") }
        }
        signing = false; hide()
        if !user.isEmpty { // the one he got in with
            web.named(i, user)
            let pages = Set(Array(UpaPages.WRITES.values) + UpaModel.ROUTES.map { $0.1 }).intersection(web.pages(i))
            var v = ["users": (UpaVault.users + [user]).distinctK().joined(separator: "\n"), "pages|\(user)": pages.sorted().joined(separator: "\n")]
            if path == nil { v["last"] = user }
            _ = UpaVault.set(v)
        }
        return true
    }

    /**
     * Goes on to [then] with an account that has the site's page [path]. UPA may have ended a login since, and nothing says so, so it is asked
     * each time. When one is missing the login page opens at once, and after his login the page he was on comes back and goes on by itself.
     */
    func need(_ path: String, _ what: String, _ then: @escaping Act) {
        if Task.isCancelled { return }
        if job != nil { return toast("استنى اللي شغال يخلص") }
        turn += 1; let mine = turn, old = login
        show(nil); shade = true
        job = Task {
            var there = false
            if await self.web.signedIn(0) {
                let t = self.web.tab(path)
                if t == 0 { there = true } else if t == 1 { there = await self.web.signedIn(1) }
            }
            if mine == self.turn { self.idle() }
            if Task.isCancelled { return }
            self.job = nil // what follows is a job of its own
            if there { then() } else { self.enter(path, what, then) }
        }
        old?.cancel()
    }
    /** The login page for the account a step needs: the first when it is gone, or another beside it for a page that it has not. */
    private func enter(_ path: String, _ what: String, _ then: @escaping Act) {
        let i = web.pages(0).isEmpty ? 0 : 1; webs[i] = web.attach(i)
        let before = under(), back: Act = { self.login?.cancel(); before() }, title = i == 0 ? "سجّل دخول على UPA" : "سجّل دخول بحساب «\(what)»"
        @MainActor func stop(_ why: String, _ color: Color, _ retry: String) { page(what, back) { b in b.note(why, color, 16); b.main(retry) { before(); self.need(path, what, then) } } }
        signing = true; site(title, i, back); show(nil)
        login = Task {
            do {
                if i == 1, await self.web.signedIn(1) { self.web.reload(1) } // somebody is in, and without this page too
                try Task.checkCancellation()
                if !(try await self.signIn(i, title, i == 1 ? path : nil, back)) { return stop("موقع UPA ما فتحش. راجع النت", .red, "حاول تاني") }
                before()
                if i == 0 { self.need(path, what, then) } // it may need the other account too
                else if self.web.tab(path) != nil { then() } else { stop("الحساب ده كمان مافيهوش «\(what)»", .orange, "ادخل بحساب تاني") }
            } catch {}
        }
    }
    /** What is on the screen now, to come back to as he left it. */
    private func under() -> Act {
        let name = heading, to = up, first = atHome, i = front, app = !siteOpen, b = box
        return {
            self.signing = false; self.hide(); self.noKeys()
            if first { self.home() } else if !app { self.site(name, i, to) }
            else { self.box = b; self.heading = name; self.up = to; self.atHome = false; self.siteOpen = false }
        }
    }

    // MARK: both sides
    /** The colleagues' last movements: an old copy of them beside a fresh balance shows differences that are not there. false = [noSheet]: it did not answer within [wait] seconds (it goes on by itself), or some of it could not be read. */
    func sheet(_ wait: Double = 10) async throws -> Bool {
        final class Flag { var on = false }
        let done = Flag(), s = sync
        Task { _ = await s.refreshIfOlder(60); done.on = true }
        var t = 0.0
        while !done.on && t < wait { try await Task.sleep(nanoseconds: 100_000_000); t += 0.1 }
        return sync.configured && sync.unreadRows == 0 && Date().timeIntervalSince(sync.refreshedAt) < 120
    }
    var noSheet: String { !sync.configured ? "الشيت مش متوصل في النسخة دي" : sync.unreadRows == 0 ? "الشيت ما ردّش" : "\(sync.unreadRows) صف في الشيت ما اتقراش (حد عدّل فيه بإيده؟)، فأرصدة البرنامج ممكن تكون ناقصة. صلّحه في الشيت الأول" }

    /** Reads the open custody again on both sides. false = UPA's could not be read, and there is no balance of it now. */
    func refresh() async throws -> Bool {
        let c = custody
        let s = Task { _ = try? await self.sheet() }
        let got = await desk.read(c)
        await s.value
        try Task.checkCancellation()
        kept[c] = got; brought[c] = nil
        return got != nil
    }
    /** What the permits bring into the open custody, looked at once after each reading of its balance: a difference may be goods. */
    @discardableResult func looked() async throws -> Brought {
        if let b = brought[custody] { return b }
        step(UpaModel.PERMITS); let c = custody
        let b = try await bring(c); brought[c] = b; return b
    }
    /** Both sides of the open custody as last read. */
    func reviewed(_ ls: [UpaLine]? = nil) -> Review { Upa.review(ls ?? lines(), rows ?? [], store.links.filter { $0.custody == custody }, Stock.balances(sync.all, custody)) }
    /** After UPA said which supply item a number belongs to. */
    func renumber(_ c: Custody) { if let rs = kept[c] { kept[c] = rs.map { var r = $0; r.code = store.supply(r.code); return r } } }
    /** Every batch the app has read, of both custodies. */
    var batches: [UpaRow] { kept.values.flatMap { $0 } }

    /** Looks at the received permits behind the first page, which is drawn again when it is still open. */
    private func look() {
        let c = custody
        if rows == nil || brought[c] != nil || bringing != nil { return }
        show(nil)
        bringing = Task {
            guard let b = try? await self.bring(c), !Task.isCancelled else { return }
            self.brought[c] = b; self.bringing = nil
            if self.job == nil { self.hide() }
            if self.atHome { self.home() }
        }
    }
    func reload(_ then: @escaping Job) async throws { try await reload(again: {}, then) }
    /** [refresh], then [then]. A lost login goes back to the site's login page instead, and from there to [again]; without a balance the first page says it, and no other stays open. */
    func reload(again: @escaping Act, _ then: @escaping Job) async throws {
        if !(try await refresh()) {
            let there = await web.signedIn(0); try Task.checkCancellation()
            if !there { return begin(again) }
            home()
        }
        try await then()
    }
    private func waiting(_ up: Act?) { page("UPA", up) { $0.note("بقرا أرصدة \(custody.label) من UPA…", .secondary, 15) } }
    /** The open custody read from the start: the page before it goes away at once, then comes the first page, and [then] over it. */
    private func reread(_ then: Job? = nil) {
        kept[custody] = nil; waiting { self.home() }
        work { try await self.reload(again: { if let t = then { self.work(t) } }) { self.home(); try await then?() } }
    }

    var items: [String: StockItem] { itemsOf(custody) }
    func itemsOf(_ c: Custody) -> [String: StockItem] { Dictionary(Stock.items(sync.all, sync.items, c).map { ($0.key, $0) }) { a, _ in a } }
    func name(_ g: UpaGroup, _ names: [String: StockItem]) -> String { g.keys.map { names[$0]?.name ?? $0.past("|") }.joined(separator: " + ") }
    /** The app's own name of a UPA number; UPA's long English one only when it is not linked. */
    func known(_ code: String, _ name: String, _ names: [String: StockItem]) -> String {
        let own = store.links.filter { $0.custody == custody && $0.codes.contains(code) }.map { names[$0.key]?.name ?? $0.key.past("|") }.joined(separator: " / ")
        return own.isEmpty ? en(name) : own
    }
    func lines(_ to: Day? = nil) -> [UpaLine] { Upa.lines(sync.all, store.recorded, store.links, rows ?? [], custody, store.start(custody), to ?? today) }

    // MARK: first page
    /** What the app did by itself. */
    func doneCard(_ box: UpaBox) {
        guard let n = news[custody], !n.isEmpty else { return }
        box.card { c in c.note("البرنامج عمل لوحده", .primary, 15, bold: true); for s in n { c.note(s, s.hasPrefix("⚠") ? .orange : .green, 14) } }
    }

    func home() {
        if Task.isCancelled { return }
        page("UPA", nil) { box in
            box.chips(Custody.allCases.map { ($0.label, $0) }, custody) { c in self.custody = c; if self.rows == nil { self.reread() } else { self.home() } }
            if store.damaged { box.note("⚠ ملف UPA على الموبايل كان تالف واتشال على جنب. اختار يوم البداية تاني", .orange) }
            if let q = store.pending {
                box.card(.orange) { c in
                    c.note("\(word(q)) \(q.store.label) (\(q.lines.count) صنف) اتبعت ولسه ما اتأكدش. مش هيتبعت حاجة تانية قبله", .orange, 15)
                    c.main("اتأكد منه دلوقتي") { self.checkPending() }
                }
            }
            guard let rows = rows else {
                let his = stopped; stopped = false
                box.note(his ? "القراية وقفت، فأرصدة \(custody.label) لسه ما اتقرتش من UPA" : "ما قدرتش أقرا أرصدة \(custody.label) من UPA", his ? .orange : .red, 15)
                if !his { box.note("الحساب لازم يكون شايف المخازن التلاتة: \(Depot.of(custody).map { $0.label }.joined(separator: "، "))", .secondary, 14) }
                box.main("حاول تاني") { self.reread() }
                box.button("افتح الموقع") { self.sitePage(UpaPages.OPENING) }
                return
            }
            store.net(sync.all, today, StockSync.now())
            let ls = lines(), waiting = Upa.waiting(ls), b = brought[custody], off = reviewed(ls).differs
            box.card(off == 0 && sync.unreadRows == 0 ? .green : .orange) { c in
                c.note("عهدة \(custody.label)", .primary, 16, bold: true)
                if sync.unreadRows > 0 { c.note("⚠ \(noSheet)", .orange, 14) }
                else { c.note(off == 0 ? "UPA زي SMC Helper بالظبط ✓" : "\(off) صنف مش زي بعض على الناحيتين", off == 0 ? .green : .orange, 15) }
                if !waiting.isEmpty { c.note("منصرف \(daysText(waiting)) لسه ما اتسجلش على UPA", .secondary, 14) }
                if off > 0 || !waiting.isEmpty { c.main("ظبط العهدة دلوقتي") { self.matchNow() } }
                c.pair("راجع الناحيتين", { self.reviewNow() }, "المنصرف بالأيام", { self.recordPage(self.lastClosed(waiting)) })
            }
            let here = rows.filter { $0.store.main && $0.qty > 0 }.count, asks = b?.questions ?? 0, came = b?.arrived.count ?? 0
            box.card(asks > 0 || came > 0 ? .orange : .clear) { c in
                c.note("البضاعة", .primary, 16, bold: true)
                if b == nil { c.note("\(UpaModel.PERMITS)…", .secondary, 14) }
                if came > 0 { c.main("\(came) إذن وصل ومستني القبول") { self.permitsPage() } }
                if asks > 0 { c.main("وارد محتاج ردك (\(asks))") { self.asksPage() } }
                if here > 0 { c.note("\(here) تشغيلة في المخزن الرئيسي مستنية نقل عهدة", .orange, 14) }
                c.pair("الأذونات", { self.permitsPage() }, "نقل عهدة", { self.movePage() })
                c.pair("طلب أدوية", { self.orderPage() }, "متابعة الطلبات", { self.trackPage() })
            }
            doneCard(box)
            box.pair("ربط الأصناف", { self.linkPage() }, "الأوتوماتيك", { self.autoPage() })
            box.pair("قرب الانتهاء", { self.expiryPage() }, "اللي اتسجل", { self.logPage() })
            box.button("افتح موقع UPA") { self.sitePage(UpaPages.OPENING) }
            for i in 0...1 where !web.pages(i).isEmpty { box.button("ادخل بحساب غير \(web.user(i).ifEmptyK("ده"))") { self.reloadSite(i) } }
            if let from = store.start(custody) { box.button("يوم البداية: \(dm(from))") { self.startPage() } }
        }
        atHome = true
        look()
    }
    /** The last closed day that still waits, or today when none of them is closed. */
    private func lastClosed(_ waiting: [Day]) -> Day { waiting.last { sync.value(Stock.lockKey(custody, $0)) != nil } ?? today }

    func startPage() {
        page("يوم البداية — \(custody.label)", { self.home() }) { box in
            let s = Upa.suggestStart(sync.all, store.links, rows ?? [], custody, today)
            let set: @MainActor (Day) -> Void = { d in self.saved(self.store.start(self.custody, d)) { self.home() } }
            box.note("ده أول يوم منصرفه يتسجل على UPA من البرنامج. اللي قبله مش هيتلمس.", .primary, 15)
            box.note("الأنسب: \(dm(s.day)). لو اتسجل المنصرف من اليوم ده، \(s.equal) من \(s.of) صنف هيتساووا على الناحيتين.", s.equal * 2 >= s.of ? .green : .orange, 15)
            if s.day > today { box.note("لو صرفت حاجة تانية النهارده، هتبان زيادة على UPA، و«ظبط العهدة دلوقتي» بيخصمها.", .orange, 14) }
            if let d = store.start(custody) { box.note("اللي مختاره دلوقتي: \(dm(d))", .secondary, 14) }
            box.main("ابدأ من \(dm(s.day))") { set(s.day) }
            box.button("اختار يوم تاني") { self.pickDay(self.store.start(self.custody) ?? s.day, set) }
        }
    }

    func expiryPage(_ months: Int = 6) {
        page("قرب الانتهاء — \(custody.label)", { self.home() }) { box in
            box.chips([3, 6, 12].map { (monthsText($0), $0) }, months) { self.expiryPage($0) }
            let end = today.plusMonths(months), soon = today.plusMonths(3)
            let near = (rows ?? []).filter { r in r.qty > 0 && (r.exp.map { $0 < end } ?? false) }.sortedStable { $0.exp! < $1.exp! }
            if near.isEmpty { box.note("مفيش ✓", .green, 15) }
            let names = items
            for r in near {
                let e = r.exp!, on = e.day == 1 ? "آخر \(my(e))" : dm(e), over = late(r)
                box.card(over ? .red : .clear) { c in
                    c.note(known(r.code, r.name, names), .primary, 15, bold: true)
                    c.note("\(r.qty) · \(r.store.label) · تشغيلة \(r.batch.ifEmptyK("—"))")
                    c.note(over ? "منتهي من \(on)" : "ينتهي \(on)", e < soon ? .red : .orange)
                    if over { c.button("صفّرها من UPA") { self.empty([r], Upa.EXPIRED) } }
                }
            }
        }
    }

    private func logPage() {
        page("اللي اتسجل", { self.home() }) { box in
            if store.log.isEmpty { box.note("لسه مفيش", .secondary, 15) } else if store.log.count >= UpaStore.LOG { box.note("آخر \(UpaStore.LOG) عملية", .secondary, 14) }
            for q in store.log.reversed() {
                box.card { c in
                    let at = Date(timeIntervalSince1970: Double(q.at) / 1000), t = Calendar.current.dateComponents([.hour, .minute], from: at), min = t.minute ?? 0
                    c.note("\(word(q)) — \(q.store.label)" + (q.to.map { " ← \($0.label)" } ?? ""), .primary, 15, bold: true)
                    c.note("\(dm(Day.today(at))) الساعة \(t.hour ?? 0):\(min < 10 ? "0" : "")\(min) · \(q.note)")
                    for l in q.lines { sentLine(c, l) }
                }
            }
        }
    }
    func late(_ r: UpaRow) -> Bool { r.qty > 0 && Upa.late(r.exp, today) }
}

func word(_ q: UpaRequest) -> String { switch q.kind { case .USE: return "استهلاك"; case .MOVE: return "نقل عهدة"; case .OPEN: return "رصيد افتتاحي"; case .IN: return "استلام إذن \(q.permit)" } }
@MainActor func sentLine(_ box: UpaBox, _ l: SentLine) {
    let sign = l.result == .DONE ? "✓ " : l.result == .NOT_DONE ? "✗ ما اتسجلش: " : "؟ "
    box.note("\(sign)\(l.name): \(l.qty)", l.result == .DONE ? .green : l.result == .NOT_DONE ? .red : .orange, 14)
}
