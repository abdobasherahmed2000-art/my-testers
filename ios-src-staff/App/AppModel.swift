import Foundation
import SwiftUI

enum Screen { case login, search, results, preparing, dispense, review, done, inventory, card, held }

struct DialogButton { var label: String; var role: ButtonRole? = nil; var action: () -> Void = {} }
struct Dialog: Identifiable { let id = UUID(); var title: String; var message: String; var buttons: [DialogButton] }
/** One box to type in (Android's AlertDialog with an EditText). */
struct Prompt: Identifiable { let id = UUID(); var title: String; var message = ""; var placeholder = ""; var text = ""; var number = true; var ok: (String) -> Void; var cancel: (() -> Void)? = nil
    /** What to fix in the typed text, said in the box itself; nil = fine. */
    var wrong: (String) -> String? = { _ in nil }
    /** A list to tick in place of the box; [okTicks] gets the answers. */
    var ticks: [String] = []
    var on: [Bool] = []
    var okTicks: ([Bool]) -> Void = { _ in }
    static let needsNumber: (String) -> String? = { ArabicDigits.wholeError($0) }
}

/** What the review screen shows and saves; worked out the same way as Android's showReview. */
struct ReviewState {
    var plan: DispenseCyclePlan
    var rows: [SiteRow]
    var kidneyMonths: [YM]
    var makeInvoice: Bool
    var invoiceOnly: Bool
    var months: String
    var total: Decimal
    var after: Decimal
    var warnings: [String]
    var twice: Bool
    var blocked: Bool { (rows.isEmpty && !invoiceOnly) || (invoiceOnly && months.isBlankK) || after < 0 || twice }
}

/** The state of the screens and the steps behind them. الجرد is in AppModel+Stock and Inventory. */
@MainActor
final class AppModel: ObservableObject {
    let engine = SMCEngine()
    lazy var site = SiteImpl(engine, log: { [weak self] m in Task { @MainActor in self?.log(m) } },
                             relogin: { [weak self] in await self?.silentLogin() ?? false })

    @Published var screen: Screen = .login
    @Published var logLine = ""
    @Published var logs: [String] = []
    @Published var busy = false
    /** A step that writes on the site is running: the screens wait, only its own questions can be answered. */
    @Published var saving = false
    @Published var invCustody: Custody = .NAFAQA
    /** «جرد اليوم»: counts typed and not recorded yet, by item. */
    @Published var invCounts: [String: String] = [:]
    private var background = UIBackgroundTaskIdentifier.invalid
    @Published var progress: Double? = nil
    @Published var viewer = false { didSet { engine.autoConfirm = !viewer } }
    // A dialog or box asked while another is open waits its turn; replacing it would leave an awaiting task hanging.
    @Published var dialog: Dialog? = nil { didSet { if dialog == nil, !dialogQueue.isEmpty { DispatchQueue.main.async { self.ask(self.dialogQueue.removeFirst()) } } } }
    @Published var prompt: Prompt? = nil { didSet { if prompt == nil, !promptQueue.isEmpty { DispatchQueue.main.async { self.show(self.promptQueue.removeFirst()) } } } }
    private var dialogQueue: [Dialog] = []
    private var promptQueue: [Prompt] = []
    /** Bumped when الجرد or the card changed, so the screens draw again. */
    @Published var stockTick = 0
    /** The card screen opens on this الجرد item's form. */
    @Published var cardItem: String? = nil
    /** الجرد opens with the month-end report. */
    var invMonthEnd = false
    /** One ticket per dispense: «كمّل» after a stop keeps the number the first part got. */
    var stockTickets: String { // kept when the app closes: «كمّل عليه» goes on with the same number (testers 27/12)
        get { UserDefaults.standard.string(forKey: "stock.tickets") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "stock.tickets") }
    }

    @Published var accounts: [SavedAccounts.Account] = SavedAccounts.decode(Keychain.read())
    private var current: (String, String)? = nil
    var autoLoginTried = false

    @Published var rows: [RowDto] = []
    @Published var peek: [UUID: String] = [:]
    var searchedNumber = ""

    @Published var stepState: [Step: Int] = [:]   // 1 running, 2 done, 3 failed
    @Published var prepFail: String? = nil
    private var currentStep: Step? = nil

    @Published var prepared: Prepared? = nil
    @Published var lines: [DraftLine] = []
    @Published var durationDays: Int? = nil
    @Published var dispenseDate: Day? = nil
    /** [dispenseDate] was read off a ticket: it is that decree's own, not the next one's. */
    private var dateFromTicket = false
    /** Quantities to put back when the same decree is opened again (back after a stopped run, or the app closed in the middle). */
    private var carried: Draft? = nil
    @Published var extraNotes: [String] = []
    @Published var showTreated = false
    @Published var missingFor: String? = nil
    @Published var savedEdit: SavedEdit? = nil
    private var askedDiagnoses = Set<String>()
    /** The date the run was confirmed with: «كمّل» after midnight still looks for the rows of that day. */
    private var runDate: Day? = nil
    var today: Day { dispenseDate ?? runDate ?? Day.today() }

    @Published var reviewRows: [SiteRow]? = nil
    @Published var invoiceChoice: Bool? = nil
    @Published var titleMonths: String? = nil
    @Published var runReport: DispenseFlow.RunReport? = nil
    @Published var invoiced = false
    @Published var doneProblems: [String] = []
    /** Decrees invoiced in this run of the app: their new invoice shows as pending, which is no warning. */
    var invoicedThisRun = Set<String>()
    /** كلى: the rows of the last save that were left on الجرد. */
    var notTaken = Set<SiteRow>()
    /** «المتبقي» of the opened decree as the site has it, before the held dispenses are taken off it. */
    var siteRemaining: Decimal? = nil

    init() {
        engine.onLog = { [weak self] m in self?.log(m) }; keepSessionAlive()
        CrashNote.install()
        // the reports shared last time hold patients' names
        let tmp = FileManager.default.temporaryDirectory
        for f in (try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "pdf" { try? FileManager.default.removeItem(at: f) }
        if let c = CrashNote.takeLast() { logs.append("البرنامج قفل لوحده المرة اللي فاتت:"); logs.append(c) }
        CardStore.load()
        keepShared()
    }

    private var lastSilentLogin = Date.distantPast

    /** Every 4 minutes while the app is open: is the site still logged in? If not, log in again with the saved login. */
    private func keepSessionAlive() {
        Task { [weak self] in
            while true {
                await sleep(240)
                guard let self = self else { return }
                if self.busy || self.screen == .login || self.current == nil { continue }
                let (alive, fresh) = await HttpLogin.sessionAlive(await self.engine.siteCookies())
                // as on Android: new cookies the site sends back go to the web view, or it keeps a stale session
                // a step that started meanwhile looks after its own session
                if self.busy { continue }
                if !fresh.isEmpty { await self.engine.installCookies(fresh) }
                switch alive {
                case .some(false):
                    if self.busy { break }
                    self.busy = true
                    let ok = await self.silentLogin()
                    self.busy = false
                    self.log(ok ? "الموقع كان عمل خروج؛ دخلت تاني لوحدي ✓" : "الموقع عمل خروج؛ سجّل الدخول تاني")
                default: break
                }
            }
        }
    }

    static let trouble = Rx("⚠|ما قدرتش|ما اتأكد|ما اتحفظ|ما ردّش|ما اشتغلش|ما ظهرتش|فشل|تعذر|غلط|انتهت|خطأ|مش لاقي|مش مقروء|مفيش نت|وقف|اتغير أو اتشال")

    func log(_ m: String) {
        logLine = m; logs.append(m); if logs.count > 300 { logs.removeFirst(logs.count - 300) }
    }

    /** [lock]: the step writes on the site. */
    func job(lock: Bool = false, _ block: @escaping () async -> Void) {
        if busy { log("فيه خطوة شغالة؛ استنى لما تخلص"); return }
        busy = true; progress = nil; saving = lock
        // a short look at another app does not cut the step
        background = UIApplication.shared.beginBackgroundTask { [weak self] in MainActor.assumeIsolated { self?.endBackground() } }
        // the phone does not sleep in the middle of a save
        UIApplication.shared.isIdleTimerDisabled = true
        Task { await block(); busy = false; saving = false; progress = nil; UIApplication.shared.isIdleTimerDisabled = false; endBackground() }
    }
    private func endBackground() {
        if background == .invalid { return }
        UIApplication.shared.endBackgroundTask(background); background = .invalid
    }

    /** For entries already typed: waits for the running step instead of dropping them. */
    func jobWhenFree(_ block: @escaping () async -> Void) {
        if !busy { job(block); return }
        log("هيتسجل أول ما الخطوة اللي شغالة تخلص")
        Task { while self.busy { await sleep(0.2) }; self.job(block) }
    }

    func ask(_ title: String, _ message: String, _ buttons: [DialogButton]) { ask(Dialog(title: title, message: message, buttons: buttons)) }
    private func ask(_ d: Dialog) { if dialog == nil { dialog = d } else { dialogQueue.append(d) } }
    func show(_ p: Prompt) { if prompt == nil { prompt = p } else { promptQueue.append(p) } }
    func confirm(_ title: String, _ message: String, yes: String = "أيوه", _ action: @escaping () -> Void) {
        ask(title, message, [DialogButton(label: yes, action: action), DialogButton(label: "رجوع", role: .cancel)])
    }

    // MARK: login

    func login(_ u: String, _ p: String, keep: Bool) {
        let user = u.trimmedK
        if user.isEmpty || p.isEmpty { log("اكتب اسم المستخدم وكلمة السر"); return }
        job {
            self.log("بيدخل..."); self.progress = 0.1
            let r = await HttpLogin.authenticate(user, p)
            guard let c = r.cookies else { self.log("الدخول فشل: \(r.reason)"); return }
            await self.engine.installCookies(c)
            self.current = (user, p)
            // only after the site accepted it: a mistyped password never replaces the saved one
            if keep && SavedAccounts.storable(user, p) { self.accounts = SavedAccounts.put(self.accounts, user, p) }
            else if !keep { self.accounts = SavedAccounts.remove(self.accounts, user) }
            Keychain.write(SavedAccounts.encode(self.accounts))
            self.log("تم الدخول"); self.progress = 0.6
            self.screen = .search
            _ = await self.engine.load(SEARCH_URL)
            // the web view sometimes misses cookies set before its first page: check, and put them in once more
            if (await self.engine.classify().kind) == "login" { await self.engine.installCookies(c); _ = await self.engine.load(SEARCH_URL) }
            self.log("جاهز")
            // closed decrees waiting on this phone: check them once the app is in (every 5 days)
            Task { await sleep(0.3); self.checkHeld(force: false) }
        }
    }

    func removeAccount(_ u: String) {
        confirm("تمسح الحساب ده من الموبايل؟", u, yes: "امسحه") {
            self.accounts = SavedAccounts.remove(self.accounts, u); Keychain.write(SavedAccounts.encode(self.accounts))
        }
    }

    func silentLogin() async -> Bool {
        guard let c0 = current else { return false }
        // two pages finding the login page together log in once
        if Date().timeIntervalSince(lastSilentLogin) < 15 { return true }
        let r = await HttpLogin.authenticate(c0.0, c0.1)
        guard let c = r.cookies else { return false }
        await engine.installCookies(c); lastSilentLogin = Date(); return true
    }

    func logout() {
        if busy { log("فيه خطوة شغالة؛ استنى لما تخلص"); return }
        confirm("خروج", "تخرج من الموقع على الموبايل ده؟ الحسابات المحفوظة بتفضل زي ما هي.", yes: "اخرج") {
            self.job { await self.engine.logout(); self.current = nil; self.autoLoginTried = true; self.screen = .login }
        }
    }

    // MARK: آخر القرارات: shared on the sheet, one key per decree (Android 1.6.31); newest day first

    var history: [HistoryEntry] {
        DecreeHistory.decode(stock.withPrefix("h|").joined(separator: "\n")).sorted { $0.day > $1.day }.distinctBy { $0.decree }.prefix(DecreeHistory.MAX).map { $0 }
    }
    private func saveHistory(_ e: HistoryEntry) {
        let out = history.filter { $0.decree != e.decree }.dropFirst(DecreeHistory.MAX - 1) // pushed out of the last 50
        var change = ["h|\(e.decree)": DecreeHistory.encode([e])]
        for o in out { change["h|\(o.decree)"] = "" }
        stock.stage(change); stockTick += 1
        Task { await self.stock.flush() }
    }
    func decreeKey(_ p: Prepared) -> String { p.context.decreeNumber.ifBlank(searchedNumber.ifBlank(p.context.decreeId)) }

    // MARK: search

    func search(_ rawDecree: String, _ rawNid: String) {
        let number = ArabicDigits.normalize(rawDecree), nid = NationalIdValidator.normalize(rawNid)
        if number.isEmpty && nid.isEmpty { log("اكتب رقم القرار أو الرقم القومي"); return }
        if !nid.isEmpty && !NationalIdValidator.isValid(nid) { log("الرقم القومي لازم يكون 14 رقم"); return }
        searchedNumber = number
        job {
            self.log("بدوّر على القرار...")
            var r = await self.engine.search(number: number, nid: nid)
            // a search that fails once usually works on the second try; a logged-out site gets the saved login first
            if case .sessionExpired = r, await self.silentLogin() { self.log("الجلسة كانت وقعت؛ دخلت تاني وبدوّر..."); _ = await self.engine.load(SEARCH_URL); r = await self.engine.search(number: number, nid: nid) }
            else if case .error = r { self.log("البحث ما ردّش؛ بجرب تاني..."); _ = await self.engine.load(SEARCH_URL); r = await self.engine.search(number: number, nid: nid) }
            switch r {
            case .found(let rows):
                if let row = directRow(rows, number) { await self.runFlow(row) }
                else {
                    if !number.isEmpty { self.log("مفيش قرار رقمه \(number) بالظبط؛ اختار من القرارات دي") }
                    self.rows = rows; self.peek = [:]; self.screen = .results; self.log("لقيت \(rows.count) قرار؛ اختار واحد")
                    await self.peekResults()
                }
            case .empty: self.log("مفيش نتيجة؛ راجع الرقم")
            case .sessionExpired:
                // the page path only (no patient data), to tell a real logout from a misread page in «السجل»
                self.log("الصفحة: \(URL(string: await self.engine.currentUrl)?.path ?? "؟")")
                self.log("الجلسة انتهت؛ سجّل الدخول تاني"); self.screen = .login
            case .error(let why): self.log("البحث فشل مرتين: \(why) — اتأكد من النت وجرب تاني")
            }
        }
    }

    private func peekResults() async {
        let first = Array(rows.prefix(8)).filter { !$0.decreeHref.isEmpty }
        if first.isEmpty { return }
        let got = await engine.peekDecrees(first.map { $0.decreeHref })
        for (i, row) in first.enumerated() {
            let m = got.getOrNull(i) ?? .null
            if !m.isObj || m["error"] != .null { peek[row.id] = m["error"].str == "login" ? "الجلسة وقعت؛ افتح القرار عادي" : "ما قدرتش أقرا التشخيص"; continue }
            let dx = m["diagnosis"].str, proc = m["procedure"].str
            var bits: [String] = []
            let start = row.cells.lazy.compactMap { Rx(#"20\d\d-\d\d-\d\d"#).find(ArabicDigits.toAscii($0)).flatMap { Day.parse($0.value) } }.first
            // the page script sends the days as text ("30"), as Android reads it
            if let d = m["duration"].double ?? Double(m["duration"].str) {
                bits.append("المدة \(Int(d)) يوم")
                if let s = start { let end = s.plusDays(Int(d)); bits.append((end < Day.today() ? "خلص " : "لحد ") + end.dmy) }
            }
            if let k = KidneyRules.detect(dx, proc) { bits.append(k.label) }
            if m["pending"].isTrue { bits.append("فاتورة معلقة") }
            peek[row.id] = [dx.isBlankK ? nil : "التشخيص: \(dx)", proc.isBlankK ? nil : "الإجراء: \(proc)", bits.isEmpty ? nil : bits.joined(separator: "  ·  ")]
                .compactMap { $0 }.joined(separator: "\n")
        }
    }

    func open(_ row: RowDto) { job { await self.runFlow(row) } }

    // MARK: automatic steps

    func runFlow(_ row: RowDto) async {
        stepState = [:]; prepFail = nil; currentStep = nil; screen = .preparing
        // «مغلق» = pulled back after a dispense; worked out as usual, only the site step is held
        let closed = row.closed
        let number = row.decreeNumber(searchedNumber)
        if !number.isBlankK { searchedNumber = number }
        let href = row.decreeHref.ifBlank(number.isBlankK ? "" : "/smc/DecreeTreatmentProcedure/Create/\(number)")
        let result = await DispenseFlow.prepare(site, href, row.invoicesHref, listValue: Decimal(exact: row.value), listRemaining: Decimal(exact: row.remaining), onStep: { s in
            Task { @MainActor in
                if let c = self.currentStep { self.stepState[c] = 2 }
                self.currentStep = s; self.stepState[s] = 1
                self.progress = Double(Step.allCases.firstIndex(of: s) ?? 0) / Double(Step.allCases.count)
            }
        })
        await sleep(0.05)
        switch result {
        case .ok(var p):
            if let c = currentStep { stepState[c] = 2 }
            p.closed = closed
            // عبودة 27/12: closed never stops the dispense; early or a second time in a month is only said (earlyNotes)
            siteRemaining = p.context.remaining
            // the site does not know the held dispenses, so their money is still in its «المتبقي»
            if let r = siteRemaining { p.context.remaining = heldBeside(p, [today]).reduce(r) { $0 - $1.total } }
            // the invoice of an entered one may be made on the site or by a colleague
            if doneHeld.contains(where: { $0.decree == decreeKey(p) && !$0.invoice && DispenseFlow.heldDone(p, $0.rows.map(DispenseFlow.rowOf), $0.date) }) { heldInvoiced(decreeKey(p)) }
            let next = { if p.hasPending && !closed && !self.invoicedThisRun.contains(self.decreeKey(p)) { self.askPending(p) } else { self.startDispense(p) } }
            settleSaving(p) { if p.context.deceased { self.askDeceased(p, next) } else { next() } }
        case .failed(_, let reason):
            if let c = currentStep { stepState[c] = 3 }
            log(reason); prepFail = reason
        }
    }

    func deceasedText(_ p: Prepared) -> String { "الموقع كاتب إن المريض متوفى" + (p.context.deathDate.isBlankK ? "" : "، بتاريخ \(p.context.deathDate)") }

    private func askDeceased(_ p: Prepared, _ next: @escaping () -> Void) {
        ask("⚠ المريض متوفى", deceasedText(p) + ".\n\nراجع قبل ما تصرف. لسه ما اتعملش أي حاجة على القرار.", [
            DialogButton(label: "رجوع للبحث", role: .cancel) { self.screen = .search },
            DialogButton(label: "كمّل برضه", role: .destructive) { self.job { await self.startHeldProcessing(p); next() } },
        ])
    }

    /** «جارى التنفيذ» of a first dispense, which prepare leaves alone when the patient is marked deceased. */
    func startHeldProcessing(_ p: Prepared) async {
        if p.closed || p.stage != 1 || !p.context.deceased || p.context.processingStarted || !p.context.processingButtonVisible { return }
        let started = await site.open(p.decreeHref) ? await site.startProcessing() : false
        if !started { log("«جارى التنفيذ» ما اشتغلش؛ دوس عليه من الموقع") }
    }

    /** A pending invoice: the patient dispensed recently. The site takes no new invoice while one is pending. */
    private func askPending(_ p: Prepared) {
        let r = p.pendingReceipt
        var buttons = [DialogButton(label: "رجوع", role: .cancel) { self.screen = .search }]
        if let href = p.pendingHref() {
            buttons.insert(DialogButton(label: "ضيف عليها صنف") { var q = p; q.decreeHref = href; q.addToPending = true; self.startDispense(q) }, at: 0)
        }
        buttons.insert(DialogButton(label: "عدّل أصنافها") { self.startDispense(p); self.editInvoice() }, at: buttons.count - 1)
        buttons.insert(DialogButton(label: "افتح الموقع وشوفها") { self.screen = .search; self.viewer = true }, at: buttons.count - 1)
        ask("⚠ انتبه: فاتورة معلقة", "على القرار فاتورة معلقة" + (r.map { " رقم \($0.receipt) (\($0.title))" } ?? "") +
            "، يعني المريض صارف قريب وفاتورته لسه ما اتراجعتش.\n\nعايز تعمل إيه؟", buttons)
    }

    func startDispense(_ p: Prepared) {
        prepared = p; runReport = nil; runDate = nil; extraNotes = []; askedDiagnoses = []; showTreated = false; invoiceChoice = nil; titleMonths = nil; reviewRows = nil; invoiced = false
        durationDays = p.context.durationDays
        if dateFromTicket { dispenseDate = nil; dateFromTicket = false }
        let back = carried?.decree == decreeKey(p) ? carried : nil; carried = nil
        if let b = back {
            if let d = b.date.flatMap({ Day.parse($0) }), d != dispenseDate {
                dispenseDate = d == Day.today() ? nil : d; dateFromTicket = dispenseDate != nil // this decree's own, not the next one's
            }
            let all = b.onCard()
            extraNotes = b.notes; lines = DispenseFlow.notYetSaved(all, p.savedBefore + p.pendingLines, today)
            screen = .dispense
            log(lines.count < all.count ? "\(all.count - lines.count) صنف متسجلين على الموقع بالفعل، فاتشالوا من الأصناف الجديدة" : "القرار جاهز؛ الكميات رجعت زي ما كانت")
            if durationDays == nil { askDuration() }
            return
        }
        // second dispense: start from what was given last time on this phone, unless that dispense is still open on the site
        let openOnSite = !p.pendingLines.isEmpty || (!p.savedBefore.isEmpty && p.kidney == nil)
        let last = history.first { $0.decree == decreeKey(p) && !openOnSite && $0.date != today.iso }
        lines = (last?.onCard() ?? []).map { DraftLine($0.0, $0.1) }
        screen = .dispense
        log("القرار جاهز للصرف")
        let go = { if !self.lines.isEmpty { self.autoDistribute() } }
        if durationDays == nil { askDuration(go) } else { go() }
    }

    // the quantities being worked on, kept on the phone (no patient name) so a closed app does not lose them
    private static let draftFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("draft.json")
    var keptDraft: Draft? { (try? String(contentsOf: AppModel.draftFile, encoding: .utf8)).flatMap { Draft.decode($0) } }
    private func draft(_ p: Prepared, _ of: [DraftLine]) -> Draft {
        Draft(decree: decreeKey(p), date: (runDate ?? dispenseDate)?.iso, saved: Day.today().iso, notes: extraNotes,
              lines: of.map { Draft.Line($0.entry.code, $0.entry.name, $0.packs, declined: $0.declined, unavailable: $0.unavailable, date: $0.date?.iso, ticketPacks: $0.ticketPacks) })
    }
    private func write(_ d: Draft) {
        var file = AppModel.draftFile, v = URLResourceValues(); v.isExcludedFromBackup = true
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(d.encode().utf8).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try? file.setResourceValues(v)
    }
    func keepDraft() {
        guard let p = prepared, !p.closed, !decreeKey(p).isBlankK else { return }
        if lines.isEmpty && extraNotes.isEmpty { if keptDraft?.decree == decreeKey(p) { forgetDraft() }; return }
        write(draft(p, lines))
    }
    func forgetDraft() { try? FileManager.default.removeItem(at: AppModel.draftFile); objectWillChange.send() }
    func continueDraft(_ d: Draft) {
        if busy { log("فيه خطوة شغالة؛ استنى لما تخلص"); return }
        carried = d; search(d.decree, "")
    }

    /**
     * Back from a stopped run: rows of it may be on the site, so the same decree is read again from the start, with the
     * quantities that did not go in yet. The old page is let go first: a search that fails must not leave it open for a save.
     */
    func reopen() {
        guard let p = prepared else { screen = .search; return }
        if busy { log("فيه خطوة شغالة؛ استنى لما تخلص"); return }
        let done = Set(runReport?.saved ?? []), number = decreeKey(p)
        let left = draft(p, lines.filter { !done.contains($0.entry.name) })
        if !p.closed && !number.isBlankK { if left.lines.isEmpty && left.notes.isEmpty { forgetDraft() } else { write(left) } }
        newDecree()
        if number.isBlankK { return }
        carried = left; search(number, "")
    }

    func askDuration(_ then: @escaping () -> Void = {}) {
        ask("مدة القرار مش ظاهرة في الصفحة — اختارها", "", [
            DialogButton(label: "90 يوم") { self.durationDays = 90; then() },
            DialogButton(label: "180 يوم") { self.durationDays = 180; then() },
        ])
    }

    // MARK: dispense screen

    var basePlan: DispenseCyclePlan? {
        guard let p = prepared, let d = durationDays, let r = DispenseFlow.request(p, lines, d, today) else { return nil }
        return DispenseCyclePlanner.plan(r)
    }

    /** [keep]: packs of the lines already on screen stay as set; only new lines get the planner's. */
    func autoDistribute(_ keep: [Int?] = []) {
        guard let p = prepared, let d = durationDays else { return }
        guard let r = DispenseFlow.autoDistribute(p, lines, d, today) else { log("تاريخ القرار أو قيمته مش مقروءة؛ مش هقدر أحسب"); return }
        lines = r.0.enumerated().map { i, l in var x = l; if let k = keep.getOrNull(i) ?? nil { x.packs = k }; return x }
        reviewRows = nil
    }

    func setPacks(_ i: Int, _ packs: Int) {
        lines[i].packs = packs
        if lines[i].entry.code == DispenseFlow.ALBUMIN_CODE { lines = DispenseFlow.matchSupplies(lines) }
        reviewRows = nil
    }

    func addCode(_ raw: String, packs: Int? = nil, name: String? = nil, redraw: Bool = true, scanned: Bool = false) {
        let r = CodeResolver.resolve(raw)
        guard let e = r.variants.first(where: { $0.name == name }) ?? r.entry else { log("الكود \(r.code.ifBlank(raw)) مش في الكارت"); return }
        // a scanned item is of the ticket's own day; only one added by hand makes another month
        let same = scanned ? [] : lines.filter { $0.entry.code == e.code && $0.entry.name == e.name }
        var date: Day? = nil
        if !same.isEmpty {
            // kidney: the same item again = another month, a month before its earliest line
            if prepared?.kidney == nil { log("\(e.name) موجود بالفعل"); return }
            let d = same.map { $0.date ?? today }.min()!.minusMonths(1)
            date = DispenseDays.isOffDay(d) ? d.minusDays(1) : d
            log("\(e.name) تاني بتاريخ \(date!.dmy)؛ غيّره من جنب الصنف لو محتاج")
        }
        let kept: [Int?] = lines.map { $0.packs }; let from = lines.count
        lines.append(DraftLine(e, 0, date: date, ticketPacks: (packs ?? 0) > 0 ? packs : nil))
        // the albumin bottle always goes with its syringe, cannula and IV set
        if e.code == DispenseFlow.ALBUMIN_CODE {
            for c in CardTable.ALBUMIN_SUPPLIES { if let s = CardTable.find(c), !lines.contains(where: { $0.entry.code == s.code }) { lines.append(DraftLine(s, 0)) } }
        }
        if r.variants.count > 1 { log("\(r.code) ليه \(r.variants.count) أحجام؛ اتاخد \(e.name) — غيّره من «غيّر الحجم»") }
        if redraw { autoDistribute(kept); warnDiabetes(from) }
    }

    func warnDiabetes(_ from: Int) {
        guard let dx = prepared?.context.diagnosisText else { return }
        let bad = lines.enumerated().dropFirst(from).compactMap { i, l in DiagnosisSuggest.diabetesWarning(dx, l.entry).map { (i, $0) } }
        if bad.isEmpty { return }
        let idx = Set(bad.map { $0.0 })
        ask("⚠ العلاج مش مطابق لنوع السكر", bad.map { "• \($0.1)" }.joined(separator: "\n") + "\n\nالتشخيص في القرار: \(dx)", [
            DialogButton(label: "سيبه"),
            DialogButton(label: "شيله", role: .destructive) { self.lines = self.lines.enumerated().filter { !idx.contains($0.offset) }.map { $0.element }; self.reviewRows = nil },
        ])
    }

    func pickVariant(_ i: Int, _ e: CardEntry) {
        let keep: [Int?] = lines.enumerated().map { j, l in j == i ? nil : l.packs }
        lines[i] = DraftLine(e, 0, date: lines[i].date); autoDistribute(keep)
    }

    func switchStage(_ p: Prepared) {
        let toFirst = p.stage == 2
        confirm("تغيير الصرفية", toFirst ? "تخليها صرفة أولى؟ (من غير كشف، وبـ «جارى التنفيذ» لو لسه ما اتداسش)" : "تخليها صرفة تانية؟ (بكشف 10 ج)", yes: "غيّر") {
            self.job {
                if toFirst && !p.context.processingStarted && p.context.processingButtonVisible && !p.closed {
                    let started = await self.site.open(p.decreeHref) ? await self.site.startProcessing() : false
                    if !started { self.log("«جارى التنفيذ» ما اشتغلش؛ دوس عليه من الموقع") }
                }
                // the invoice count stays the site's own: «كمّل» compares it to know whether the invoice went in
                self.prepared?.stage = toFirst ? 1 : 2; self.autoDistribute(self.lines.map { $0.packs })
            }
        }
    }

    func toggleKidney() {
        guard var p = prepared else { return }
        switch p.kidney { case nil: p.kidney = .TREATMENT; case .TREATMENT?: p.kidney = .ANEMIA; default: p.kidney = nil }
        prepared = p; invoiceChoice = nil; autoDistribute(lines.map { $0.packs })
    }

    func toggleExam(_ hasExam: Bool) {
        guard var p = prepared else { return }
        p.exam = p.exam == nil ? !hasExam : nil
        prepared = p; reviewRows = nil; autoDistribute(lines.map { $0.packs })
    }

    func setDispenseDate(_ d: Day) {
        if DispenseDays.isOffDay(d) { log(DispenseDays.FRIDAY_MESSAGE); ask("جمعة", DispenseDays.FRIDAY_MESSAGE, [DialogButton(label: "تمام")]); return }
        runDate = nil; dateFromTicket = false; dispenseDate = d == Day.today() ? nil : d; reviewRows = nil
        log("تاريخ الصرف: \(d.dmy)")
        autoDistribute(lines.map { $0.packs })
    }

    func setLineDate(_ i: Int, _ d: Day) {
        guard let p = prepared, let l = lines.getOrNull(i) else { return }
        let why: String? =
            DispenseDays.isOffDay(d) ? DispenseDays.FRIDAY_MESSAGE :
            (p.context.startDate.map { d < $0 } ?? false) ? "التاريخ ده قبل بداية القرار" :
            lines.enumerated().contains { j, o in j != i && o.entry.code == l.entry.code && (o.date ?? today) == d } ? "\(l.entry.name) متضاف بالتاريخ ده بالفعل" : nil
        if let w = why { log(w); ask("التاريخ", w, [DialogButton(label: "تمام")]); return }
        lines[i].date = d == today ? nil : d; reviewRows = nil
    }

    // MARK: review, fill, save

    func goReview() {
        guard prepared != nil, durationDays != nil else { return }
        reviewRows = nil; runReport = nil; screen = .review; askUntreated()
    }

    /** On «مراجعة»: a diagnosis nothing was given for, and no note says why: ask once for each. */
    func askUntreated() {
        guard let p = prepared, screen == .review, !p.addToPending, p.savedBefore.isEmpty, p.pendingLines.isEmpty else { return }
        // an item refused, not available or cut to 0 gets its own note
        let given = Set(lines.filter { $0.packs > 0 || $0.declined || $0.unavailable || p.kidney == nil }.map { $0.entry.code })
        guard let dx = DiagnosisSuggest.untreated(p.context.diagnosisText, given, extraNotes, p.context.procedureText).first(where: { d in
            // what he kept after «العلاج مش مطابق لنوع السكر» is a treatment of it
            !askedDiagnoses.contains(d) && !lines.contains { $0.packs > 0 && DiagnosisSuggest.diabetesWarning(d, $0.entry) != nil }
        }) else { return }
        askedDiagnoses.insert(dx)
        ask("⚠ تشخيص من غير علاج", "«\(dx)» ما اتصرفلوش علاج ومفيش ملاحظة بالسبب.\n\nتضيف ملاحظة؟", [
            DialogButton(label: "أيوه") { self.screen = .dispense; self.missingFor = dx },
            DialogButton(label: "لأ", role: .cancel) { self.askUntreated() },
        ])
    }

    func review() -> ReviewState? {
        guard let p = prepared, let d = durationDays, let plan = DispenseFlow.finalPlan(p, lines, d, today) else { return nil }
        // no new item while rows wait on the decree page = an invoice over them (no كشف of its own)
        let overSaved = lines.isEmpty && !p.savedBefore.isEmpty && !p.addToPending && p.exam != true
        var noMonth = plan; noMonth.monthNote = ""
        let rows = reviewRows ?? (overSaved ? [] : DispenseFlow.worthSaving(p, DispenseFlow.siteRows(DispenseFlow.monthNoted(p) ? noMonth : plan, lines, extraNotes: extraNotes)))
        let held = heldBeside(p, rows.map { $0.date ?? today })
        let kidneyMonths = p.kidney != nil && (plan.allowedMonths > 0 || rows.isEmpty)
            ? KidneyRules.pendingMonths(p.savedBefore + ClosedWatch.waiting(held).map { $0.date.iso } + rows.compactMap { $0.date?.iso }, rows.isEmpty ? nil : today) : []
        let makeInvoice = invoiceChoice ?? (rows.isEmpty || p.kidney == nil || kidneyMonths.isEmpty || KidneyRules.invoiceDue(kidneyMonths, plan.remainingDays))
        let invoiceOnly = DispenseFlow.invoiceOnly(p, rows, makeInvoice)
        let months = titleMonths ?? (p.kidney != nil ? KidneyRules.invoiceMonths(kidneyMonths)
            : rows.isEmpty ? DispenseFlow.monthsText(plan, DispenseFlow.savedDates(p.savedBefore).first ?? today) : DispenseFlow.monthsText(plan, today))
        let total = rows.reduce(Decimal(0)) { $0 + $1.total }
        let after = (p.context.remaining ?? p.context.value ?? 0) - total
        var warnings: [String] = []
        if after < 0 { warnings.append("الكميات أكبر من الرصيد") }
        if p.context.remaining == nil { warnings.append("المتبقي في القرار غير معروف؛ الحساب على قيمة القرار كلها، فراجعه من الموقع") }
        if runReport == nil && !rows.isEmpty { warnings += DispenseFlow.earlyNotes(p, rows.map { $0.date ?? today }, held.map { $0.date }) }
        if !held.isEmpty {
            warnings.append("محفوظ على نفس القرار كمان: " + held.map { "صرف \($0.date.dmy) (\($0.total.fixed(2)) ج)" }.joined(separator: "، ") + ". لو دي تصحيح ليها، شيل القديمة من «القرارات المغلقة»")
        }
        // more than الجرد holds is said before the save, and can go on; after the save the balance is already less
        if runReport == nil {
            warnings += lines.filter { !$0.declined && !$0.unavailable && $0.packs > 0 }.compactMap { l in
                stockBalance(l.entry, packs: l.packs).flatMap { $0.short ? "\(l.entry.name): الكمية أكتر من رصيد الجرد (\($0.text))" : nil }
            }
        }
        warnings += lines.compactMap { l in DispenseFlow.overCard(l, p.stage, plan.allowedMonths).map { "\(l.entry.name): \(l.packs) أكتر من كمية الكارت (\($0))" } }
        warnings += MonthsCrossCheck.check(plan.lines, plan.allowedMonths)
        warnings += lines.filter { $0.entry.packPrice == nil }.map { "\($0.entry.name): مفيش سعر، مش هيتصرف" }
        // kidney: one item twice on the same date would be entered twice for one month
        let live = lines.filter { !$0.declined && !$0.unavailable && $0.packs > 0 }
        let twice = Dictionary(grouping: live) { "\($0.entry.code)|\(($0.date ?? today).iso)" }.values.filter { $0.count > 1 }
        warnings += twice.map { "\($0[0].entry.name) متكرر بنفس التاريخ؛ غيّر تاريخ واحد منهم" }
        return ReviewState(plan: plan, rows: rows, kidneyMonths: kidneyMonths, makeInvoice: makeInvoice, invoiceOnly: invoiceOnly, months: months,
                           total: total, after: after, warnings: warnings, twice: !twice.isEmpty)
    }

    func editRow(_ i: Int, qty: String, total: String, note: String) -> String? {
        guard var rows = reviewRows ?? review()?.rows, let r = rows.getOrNull(i) else { return nil }
        guard let q = ArabicDigits.whole(qty), q > 0 else { return ArabicDigits.wholeError(qty) ?? "كمية غلط" }
        guard let typed = Decimal(exact: ArabicDigits.normalizeDecimal(total))?.halfUp(2) else { return "رقم غلط" }
        // only the quantity changed: the total follows it at the same unit price
        let t = q != r.qty && typed == r.total ? (r.total * Decimal(q) / Decimal(r.qty)).halfUp(2) : typed
        rows[i] = SiteRow(r.scope, r.code, r.name, q, t, note.trimmedK, pickFirst: r.pickFirst, date: r.date)
        reviewRows = rows
        return nil
    }

    func fillAndSave() {
        guard let p = prepared, let s = review() else { return }
        if p.linesUnread { ask("الأصناف المحفوظة ما اتقرتش", "مش هقدر أعرف اللي متسجل على الموقع بالفعل. اتأكد من النت وافتح القرار تاني.", [DialogButton(label: "تمام")]); return }
        if s.blocked { log(s.invoiceOnly ? "اكتب شهور الفاتورة من «الشهور ✎»" : s.after < 0 ? "الكميات أكبر من الرصيد: قلّل كمية قبل الحفظ" : "مفيش حاجة صالحة للحفظ"); return }
        // the same item with the same date, quantity and total already on the page: ask before adding it again
        let twin = DispenseFlow.alreadyOnPage(s.rows, p.savedBefore + p.pendingLines, today)
        if twin.isEmpty { askFill(p, s, s.rows); return }
        ask("متضاف بالفعل", "الأصناف دي موجودة على الموقع بنفس التاريخ والكمية والإجمالي:\n" +
            twin.map { "• \($0.0.name)\n   \($0.0.qty) · \($0.0.total.plain) ج · \(($0.0.date ?? today).dmy)" }.joined(separator: "\n") + "\nمتأكد إنك عاوز تضيفهم تاني؟", [
            DialogButton(label: "أيوه، ضيفهم تاني") { self.askFill(p, s, s.rows) },
            DialogButton(label: "لأ، شيلهم") {
                var rest = s.rows; for t in twin { if let k = rest.firstIndex(of: t.0) { rest.remove(at: k) } }
                if rest.isEmpty && !s.invoiceOnly { self.log("كل الأصناف متضافة بالفعل؛ مفيش حاجة جديدة تتحفظ") } else { self.askFill(p, s, rest) }
            },
            DialogButton(label: "رجوع", role: .cancel),
        ])
    }

    private func money(_ d: Decimal) -> String { d.fixed(2) }

    private func askFill(_ p: Prepared, _ s: ReviewState, _ rows: [SiteRow]) {
        let proc = rows.filter { $0.scope == DispenseFlow.PROC }, drugs = rows.filter { $0.scope == DispenseFlow.DRUG }, items = rows.filter { $0.scope == DispenseFlow.ITEM }
        let albumin = drugs.filter { $0.code == DispenseFlow.ALBUMIN_CODE }
        var steps: [String] = []
        if let k = proc.first { steps.append("إجراء طبي: كشف \(money(k.total)) ← إضافة ← حفظ") }
        if !drugs.isEmpty {
            steps.append("صرف دواء: \(drugs.count) صنف بـ \(money(drugs.reduce(Decimal(0)) { $0 + $1.total }))، كل صنف إضافة ← حفظ\n" +
                         drugs.map { "• \($0.name) × \($0.qty)" }.joined(separator: "\n"))
        }
        if !items.isEmpty { steps.append("المستلزمات الطبية: " + items.map { "\($0.name) × \($0.qty)" }.joined(separator: "، ")) }
        steps.append(
            p.addToPending ? "الفاتورة المعلقة رقم \(p.pendingReceipt?.receipt ?? ""): من غير فاتورة جديدة" :
            s.makeInvoice && !albumin.isEmpty && DispenseFlow.albuminBottles(p.savedBefore) + albumin.reduce(0) { $0 + $1.qty } < DispenseFlow.ALBUMIN_BOTTLES ? "من غير فاتورة: فاتورة الألبيومين بعد تاني زجاجة" :
            !s.makeInvoice && p.kidney != nil && !s.kidneyMonths.isEmpty ? "من غير فاتورة (الكلى: كل \(KidneyRules.INVOICE_EVERY) شهور، دلوقتي شهر \(s.kidneyMonths.count))" :
            !s.makeInvoice ? "حفظ بس، من غير فاتورة" :
            s.invoiceOnly ? "فاتورة شهرية على \(p.savedBefore.count) صف محفوظ: اسم المريض + \(s.months) ← اضافة فاتورة" :
            "فاتورة شهرية: اسم المريض + \(s.months) ← اضافة فاتورة")
        let dates = Set(rows.compactMap { $0.date }).sorted()
        let text = "قرار \(decreeKey(p))" + (p.context.patientName.isBlankK ? "" : " · \(p.context.patientName)") + "\n" + steps.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n") +
            "\nتاريخ الصرف \(today.dmy)" + (dates.isEmpty ? "" : " + " + dates.map { $0.dmy }.joined(separator: "، ")) + ". متأكد؟"
        let day = today, months = s.months, make = s.makeInvoice
        confirm("تأكيد الحفظ على الموقع", text, yes: "احفظ") {
            self.reviewRows = rows; self.runDate = day; self.keepDraft()
            self.job(lock: true) {
                self.log("بيحفظ على الموقع...")
                let (h, ticket) = await self.stockHooks(p, rows, day)
                let r = await DispenseFlow.run(self.site, p, rows, months, day, makeInvoice: make, hooks: h)
                self.stockFlush()
                await self.afterRun(p, r, day, ticket: ticket)
            }
        }
    }

    /** «كمّل»: what is already on the decree page is skipped, the rest and then the invoice. */
    func resume() {
        guard let p = prepared, let s = review() else { return }
        let day = today
        job(lock: true) {
            let (h, ticket) = await self.stockHooks(p, s.rows, day)
            let r = await DispenseFlow.resume(self.site, p, s.rows, s.months, day, makeInvoice: s.makeInvoice, pick: { line, c in await self.pickSaved(line, c) }, hooks: h)
            self.stockFlush()
            await self.afterRun(p, r, day, ticket: ticket)
        }
    }

    func pickSaved(_ line: String, _ candidates: [SiteRow]) async -> SiteRow? {
        log("صف على الموقع يشبه أكتر من صنف: \(line.prefix(120))")
        return await withCheckedContinuation { c in
            ask("صف محفوظ بنفس التاريخ والكمية والإجمالي", "أنهي صنف اللي اتحفظ؟",
                candidates.map { r in DialogButton(label: "\(r.name) (\(r.code))") { c.resume(returning: r) } } +
                [DialogButton(label: "مش عارف، وقّف", role: .cancel) { c.resume(returning: nil) }])
        }
    }

    func hooks() -> DispenseFlow.Hooks {
        var h = DispenseFlow.Hooks()
        // the save itself is 0..95 of the bar; 100 is the invoice on the screen
        h.onProgress = { d in Task { @MainActor in self.progress = Double(d) * 0.95 / 100 } }
        h.onLog = { m in Task { @MainActor in self.log(m) } }
        return h
    }

    private func afterRun(_ p: Prepared, _ r: DispenseFlow.RunReport, _ day: Day, ticket: Int? = nil) async {
        runReport = r
        invoiced = r.saved.contains { $0.hasPrefix("الفاتورة الشهرية") }
        if r.ok && invoiced { invoicedThisRun.insert(decreeKey(p)); heldInvoiced(decreeKey(p)) }
        // only items the site saved go to the history
        let saved = lines.filter { !$0.declined && !$0.unavailable && $0.packs > 0 && (r.ok || r.saved.contains($0.entry.name)) }
        if !saved.isEmpty {
            saveHistory(HistoryEntry(decreeKey(p), p.stage, day.iso, saved.map { ($0.entry.code, $0.packs) }, entered: Day.today().iso, by: Names.by, ticket: ticket, names: saved.map { $0.entry.name }, patient: p.context.patientName, diagnosis: p.context.diagnosisText, kidney: p.kidney != nil))
        }
        if !r.ok { screen = .review; return }
        forgetDraft(); doneProblems = []; screen = .done
        if p.addToPending, let pending = p.pendingReceipt?.receipt {
            if await site.open("/smc/HospDecreeReceipts/Details/\(pending)") { _ = await engine.call("fitToContent"); progress = 1; viewer = true }
        } else if invoiced { await showNewestReceipt() }
    }

    func showNewestReceipt() async {
        let href = (MiniJson.parseOrNull(await engine.call("newestReceiptHref")) ?? .null)["href"].str
        if href.isEmpty { return }
        if await site.open(href) { _ = await engine.call("fitToContent"); progress = 1; viewer = true } else { log("ما قدرتش أفتح الفاتورة") }
    }

    func pickPastInvoice(_ p: Prepared) {
        let all = p.past.filter { !$0.receipt.isBlankK }
        let open = { (r: PastInvoice) in self.job {
            if await self.site.open("/smc/HospDecreeReceipts/Details/\(r.receipt)") { _ = await self.engine.call("fitToContent"); self.viewer = true } else { self.log("ما قدرتش أفتح الفاتورة") }
        } }
        if all.count == 1 { open(all[0]); return }
        ask("الفواتير المحفوظة", "", all.enumerated().map { i, r in
            DialogButton(label: "\(i + 1). \(r.title)" + (r.dispenseDate.map { " · \($0.dmy)" } ?? "") + (r.pending ? " (معلقة)" : "")) { open(r) }
        } + [DialogButton(label: "رجوع", role: .cancel)])
    }

    func viewInvoice() {
        guard let p = prepared else { return }
        job {
            if await self.site.open(p.decreeHref), await self.site.openMonthlyInvoices() { await self.showNewestReceipt() } else { self.log("ما قدرتش أفتح الفواتير") }
        }
    }

    /** The dispense date stays chosen until it is changed or the app restarts, as on Android; the dispense screen shows it in orange. */
    func newDecree() {
        if saving { log("فيه حفظ شغال؛ استنى لما يخلص"); return }
        prepared = nil; runReport = nil; runDate = nil; lines = []; screen = .search
    }
}

extension Day {
    var dmy: String { "\(day)/\(month)/\(year)" }
    var asDate: Date { Calendar.current.date(from: DateComponents(year: year, month: month, day: day))! }
}

/** The site's edit window for one saved row, as read from the page. */
struct SavedEdit: Identifiable {
    let id = UUID()
    var href: String, index: Int, title: String
    var qty: String, total: String, date: String, notes: String
    var hasDate: Bool, hasNotes: Bool
    /** The row's text and all the rows of its page when it was opened: a page that changed since is not touched. */
    var line = "", lines: [String] = []
    /** Every editable row of the same page: a new date can go to all of them. */
    var all: [Int] = []
    // opened from a row on the dispense screen: back to that screen after, as Android
    var refresh = false
}

/** One row of an invoice page that can be edited, for «عدّل الفاتورة». */
struct InvoiceRow: Identifiable { let id = UUID(); var index: Int; var name: String; var canCancel: Bool; var line: String }

/** Saved rows (no invoice yet) and the rows of a made invoice: «تعديل» and «إلغاء», as on Android. */
extension AppModel {
    static let siteActions = Rx(#"^((تعديل|[إا]لغاء)\s*)+$"#)
    static func savedCells(_ line: String) -> [String] {
        line.components(separatedBy: " · ").map { $0.trimmedK }.filter { !$0.isEmpty && !siteActions.contains($0) }
    }

    var decreePage: String { (prepared?.decreeHref ?? "").components(separatedBy: "?").first ?? "" }

    func failed(_ m: String) { log(m); ask("ما نفعش", m + "\n\nبص على الموقع قبل ما تعيد.", [DialogButton(label: "تمام")]) }

    // MARK: rows saved on the decree page

    func cancelSaved(_ index: Int, _ line: String, href: String? = nil) {
        let cells = AppModel.savedCells(line)
        confirm("مسح من الموقع", "هيتلغي من الموقع:\n\(cells.joined(separator: "\n"))\n\nالسبب: خطأ أثناء التسجيل", yes: "امسح من الموقع") {
            self.job(lock: true) { if await self.cancelLine(href ?? self.decreePage, index, line) { await self.refreshSaved() } }
        }
    }

    func editSaved(_ index: Int, _ line: String, href: String? = nil, all: [Int] = []) {
        let title = AppModel.savedCells(line).first ?? ""
        job { await self.openEditDialog(href ?? self.decreePage, index, line, title, all, refresh: true) }
    }

    // MARK: «عدّل الفاتورة»: the newest invoice that still has «تعديل»

    func editInvoice() {
        guard let p = prepared else { return }
        job {
            let opened = await self.site.open(p.decreeHref) ? await self.site.openMonthlyInvoices() : false
            if !opened { self.log("ما قدرتش أفتح الفواتير الشهرية"); return }
            let hrefs = (await self.engine.evalJ("SMC.readMonthlyInvoices()"))["rows"].items.map { $0["editHref"].str }.filter { !$0.isEmpty }
            let num = Rx(#"ReceiptId=(\d+)"#)
            guard let href = hrefs.max(by: { (Int64(num.find($0)?.groups[1] ?? "") ?? 0) < (Int64(num.find($1)?.groups[1] ?? "") ?? 0) }) else {
                self.log("مفيش فاتورة فيها «تعديل» (الموقع بيسمح بالتعديل قبل ما الفاتورة تتعتمد بس)"); return
            }
            await self.pickInvoiceLine(href)
        }
    }

    func pickInvoiceLine(_ href: String) async {
        if !(await site.open(href)) { log("ما قدرتش أفتح الفاتورة"); return }
        let page = (await engine.evalJ("SMC.readSavedLines()"))["rows"].items
        let rows = page.filter { $0["editAvailable"].isTrue }.map { r in
            InvoiceRow(index: Int(r["index"].double ?? 0),
                       name: AppModel.pieces(Array(r["cells"].items.map { $0.str }.filter { !$0.isBlankK && !AppModel.siteActions.contains($0) }.prefix(4))),
                       canCancel: r["cancelAvailable"].isTrue, line: AppModel.rowText(r))
        }
        // the page behind shows these rows and المتبقي as they were before the edit
        let old = prepared.map { p in screen == .dispense && Rx(#"ReceiptId=(\d+)"#).find(href)?.groups[1] == p.pendingReceipt?.receipt && p.pendingLines != page.map { AppModel.rowText($0) } } ?? false
        if rows.isEmpty { if old { await refreshSaved() }; log("مفيش صنف في الفاتورة ينفع يتعدل"); return }
        ask("اختار الصنف اللي يتعدل", "", rows.map { r in DialogButton(label: r.name) { self.pickInvoiceAction(href, r, rows.map { $0.index }) } } +
            [DialogButton(label: "خلصت", role: .cancel) { if old { self.job { await self.refreshSaved() } } }])
    }

    private func pickInvoiceAction(_ href: String, _ r: InvoiceRow, _ all: [Int]) {
        let edit = { self.job { await self.openEditDialog(href, r.index, r.line, r.name, all) } }
        if !r.canCancel { edit(); return }
        ask(r.name, "", [
            DialogButton(label: "عدّل الكمية أو السعر أو التاريخ") { edit() },
            DialogButton(label: "امسح الصنف من الفاتورة خالص", role: .destructive) {
                self.confirm("مسح من الفاتورة", "هيتلغي من الفاتورة:\n\(r.name)\n\nالسبب: خطأ أثناء التسجيل", yes: "امسح من الموقع") {
                    self.job(lock: true) { _ = await self.cancelLine(href, r.index, r.line); await self.pickInvoiceLine(href) }
                }
            },
            DialogButton(label: "رجوع", role: .cancel),
        ])
    }

    // MARK: shared steps

    /** Pieces of a row side by side, from right to left. The mark before each keeps «135.00 جنيه» off «23-12-2026». */
    static func pieces(_ xs: [String]) -> String { xs.map { "\u{200F}\($0)" }.joined(separator: "  ·  ") }
    static func rowText(_ row: J) -> String { row["cells"].items.map { $0.str }.joined(separator: " · ") }

    /** The rows of the open page; nil when its table is not there. */
    private func savedRows() async -> [J]? {
        let r = await engine.evalJ("SMC.readSavedLines()")
        return r["present"].isTrue ? r["rows"].items : nil
    }

    /** Opens the page and finds where [line] is now ([index] before); the buttons work by position only. */
    private func openRow(_ href: String, _ index: Int, _ line: String) async -> (rows: [J], at: Int)? {
        if !(await site.open(href)) { log("ما قدرتش أفتح الصفحة"); return nil }
        guard let rows = await savedRows() else { log("الأصناف ما ظهرتش في الصفحة؛ اتأكد من النت وجرب تاني"); return nil }
        if let at = SitePages.rowStill(rows.map { AppModel.rowText($0) }, index, line) { return (rows, at) }
        failed("الصفحة اتغيّرت من ساعة ما اتقرت، فما لمستش حاجة. افتح القرار تاني."); return nil
    }

    private func cancelLine(_ href: String, _ index: Int, _ line: String) async -> Bool {
        guard let (read, at) = await openRow(href, index, line) else { return false }
        let cells = read[at]["cells"].items.map { $0.str }
        let before = read.filter { $0["cancelAvailable"].isTrue }.count
        if !(await engine.call("cancelSavedLine", String(at))).contains("\"clicked\":true") { log("زرار «إلغاء» مش لاقيه في الصف"); return false }
        var form = false
        for _ in 0..<60 { if (await engine.evalJ("SMC.readCancelForm()"))["present"].isTrue { form = true; break }; await sleep(0.25) }
        if !form { failed("صفحة الإلغاء ما ظهرتش"); return false }
        if !(await engine.call("fillCancelReason", MiniJson.quote("خطأ أثناء التسجيل"))).contains("\"ok\":true") { failed("مش لاقي سبب «خطأ أثناء التسجيل»"); return false }
        let seq = engine.pageSeq
        if !(await engine.call("saveCancel")).contains("\"clicked\":true") { failed("زرار حفظ الإلغاء مش موجود"); return false }
        _ = await engine.waitPageChange(seq, 25)
        // a page that did not open, or came without its table, says nothing about the cancel
        var after: Int? = nil
        for _ in 0..<3 where after == nil {
            if await site.open(href), let rows = await savedRows() { after = rows.filter { $0["cancelAvailable"].isTrue }.count } else { await sleep(1) }
        }
        guard let left = after else { failed("الإلغاء ما اتأكدش: الصفحة ما فتحتش بعده. الجرد ما اتغيّرش"); return false }
        if left < before { log("اتلغى ✓"); await restock(href, cells); return true }
        failed("الإلغاء ما اتأكدش"); return false
    }

    private func openEditForm(_ href: String, _ index: Int, _ line: String) async -> (form: J, lines: [String])? {
        guard let (rows, at) = await openRow(href, index, line) else { return nil }
        if !(await engine.call("editSavedLine", String(at))).contains("\"clicked\":true") { log("زرار «تعديل» مش لاقيه في الصف"); return nil }
        for _ in 0..<40 { let f = await engine.evalJ("SMC.readEditForm()"); if f["present"].isTrue { return (f, rows.map { AppModel.rowText($0) }) }; await sleep(0.25) }
        failed("نافذة التعديل ما ظهرتش"); return nil
    }

    /** Opens the site's own edit window first, so the form shows what the site has now. */
    private func openEditDialog(_ href: String, _ index: Int, _ line: String, _ title: String, _ all: [Int], refresh: Bool = false) async {
        guard let (f, page) = await openEditForm(href, index, line) else { return }
        savedEdit = SavedEdit(href: href, index: index, title: title, qty: f["qty"].str, total: f["total"].str, date: f["date"].str, notes: f["notes"].str,
                              hasDate: f["hasDate"].isTrue, hasNotes: f["hasNotes"].isTrue, line: line, lines: page, all: all, refresh: refresh)
    }

    /** nil = saving; otherwise what to fix in the form. */
    func applySavedEdit(_ e: SavedEdit, qty: String, total: String, date: String, notes: String, allLines: Bool) -> String? {
        let n0 = ArabicDigits.whole(qty) ?? 0, q = String(n0), t = ArabicDigits.normalizeDecimal(total)
        if n0 <= 0 || Decimal(exact: t) == nil { return ArabicDigits.wholeError(qty) ?? "اكتب الكمية والتكلفة" }
        let oldDate = InvoiceEdit.parseDate(e.date)
        let newDate: Day? = e.hasDate ? InvoiceEdit.parseDate(date) : nil
        if e.hasDate && newDate == nil { return "التاريخ مش مفهوم؛ اكتبه يوم/شهر/سنة" }
        if let d = newDate, d != oldDate, DispenseDays.isOffDay(d) { return DispenseDays.FRIDAY_MESSAGE }
        let moved = newDate != nil && newDate != oldDate
        // a month note follows the new date unless the note itself was rewritten
        let n: String? = e.hasNotes ? (moved && notes == e.notes ? InvoiceEdit.retimeNote(notes, newDate!) : notes) : nil
        let kidney = prepared?.kidney != nil
        let invoice = e.href.contains("ReceiptId=")
        savedEdit = nil
        job(lock: true) {
            guard let (now, page) = await self.openEditForm(e.href, e.index, e.line) else { return }
            if !(await self.applyLineEdit(e.href, e.line, page, now, q, t, newDate.map { InvoiceEdit.formatLike($0, e.date) }, n)) { return }
            await self.restockEdit(e.href, oldDate: e.date, oldQty: e.qty, oldTotal: e.total, qty: q, total: t, date: newDate)
            // kidney: every item has its own month, so a date never moves the other items
            if moved && allLines && !kidney && e.all.count > 1 {
                for j in e.all where j != e.index {
                    guard let line = e.lines.getOrNull(j), let (g, page) = await self.openEditForm(e.href, j, line) else { return }
                    let gn: String? = g["hasNotes"].isTrue ? InvoiceEdit.retimeNote(g["notes"].str, newDate!) : nil
                    if !(await self.applyLineEdit(e.href, line, page, g, g["qty"].str, g["total"].str, InvoiceEdit.formatLike(newDate!, g["date"].str), gn)) { return }
                    await self.restockEdit(e.href, oldDate: g["date"].str, oldQty: g["qty"].str, oldTotal: g["total"].str, qty: g["qty"].str, total: g["total"].str, date: newDate)
                }
            }
            // a kidney invoice's title lists the months of all its items: one item's new date says nothing about it
            if moved && invoice {
                if !kidney || e.all.count <= 1 { await self.retitle(e.href, newDate!) } else { self.log("اتعدل تاريخ الصنف ده بس؛ راجع شهور عنوان الفاتورة لو محتاجة تعديل") }
            }
            if invoice && !e.refresh { await self.pickInvoiceLine(e.href) } else { await self.refreshSaved() }
        }
        return nil
    }

    /**
     * Fills the open edit window ([form], over the page rows [before]) and saves; true when the row shows the new values.
     * A page whose rows do not carry quantity, total and date cannot tell, so there the reload is all there is.
     */
    private func applyLineEdit(_ href: String, _ line: String, _ before: [String], _ form: J, _ qty: String, _ total: String, _ date: String?, _ notes: String?) async -> Bool {
        let payload = MiniJson.write(.obj([("qty", .str(qty)), ("total", .str(total)), ("date", date.map { J.str($0) } ?? .null), ("notes", notes.map { J.str($0) } ?? .null)]))
        if !(await engine.call("fillEditForm", payload)).contains("\"ok\":true") { failed("الخانات ما اتكتبتش صح"); return false }
        let seq = engine.pageSeq
        if !(await engine.call("saveEditForm")).contains("\"clicked\":true") { failed("زرار الحفظ مش موجود"); return false }
        let reloaded = await engine.waitPageChange(seq, 20)
        func row(_ q: String, _ t: String, _ d: String?) -> (SiteRow, Day)? {
            guard let q = Int(ArabicDigits.normalize(q)), let t = Decimal(exact: ArabicDigits.normalizeDecimal(t)),
                  let day = d.flatMap({ InvoiceEdit.parseDate($0) }) ?? DispenseFlow.savedDates([line]).first else { return nil }
            return (SiteRow(DispenseFlow.DRUG, "", "", q, t, ""), day)
        }
        // [line] alone against nothing before it: does it read as these values?
        func reads(_ r: (SiteRow, Day)?) -> Bool { r.map { DispenseFlow.editShows([], [line], "", $0.0, $0.1) } ?? false }
        let new = row(qty, total, date)
        guard let (wanted, day) = new, reads(row(form["qty"].str, form["total"].str, form["date"].str)), !reads(new) else {
            if !reloaded { failed("التعديل ما اتأكدش: الصفحة ما اتحدثتش بعد الحفظ"); return false }
            log("اتعدل ✓"); return true
        }
        for i in 0..<6 {
            if i % 3 == 0 { _ = await site.open(href) }
            if let now = await savedRows(), DispenseFlow.editShows(before, now.map { AppModel.rowText($0) }, line, wanted, day) { log("اتعدل ✓"); return true }
            await sleep(0.5)
        }
        failed("التعديل ما ظهرش على الموقع، فالجرد ما اتغيّرش"); return false
    }

    /** «تعديل عنوان الفاتورة»: the title's months follow the new dispense date. */
    private func retitle(_ href: String, _ date: Day) async {
        guard let receipt = Rx(#"ReceiptId=(\d+)"#).find(href)?.groups[1], let decree = Rx(#"/Create/(\d+)"#).find(href)?.groups[1],
              await site.open("/smc/HospDecreeReceipts/Create?decreeId=\(decree)") else { log("عنوان الفاتورة ما اتعدلش؛ عدّله من الموقع"); return }
        var rows = (await engine.evalJ("SMC.readMonthlyInvoices()"))["rows"].items
        for _ in 0..<16 where rows.isEmpty { await sleep(0.25); rows = (await engine.evalJ("SMC.readMonthlyInvoices()"))["rows"].items }
        let old = rows.first { ArabicDigits.normalize($0["cells"].items.first?.str ?? "") == receipt }?["cells"].items.getOrNull(1)?.str ?? ""
        guard let title = InvoiceMonths.retitle(old, date) else { log("مش لاقي الشهور في عنوان الفاتورة؛ عدّله من الموقع"); return }
        if title == old.trimmedK { return }
        if !(await engine.call("openTitleEdit", MiniJson.quote(receipt))).contains("\"clicked\":true") { log("زرار «تعديل عنوان الفاتورة» مش موجود"); return }
        await sleep(0.8)
        let seq = engine.pageSeq
        if !(await engine.call("saveTitle", MiniJson.quote(title))).contains("\"ok\":true") { failed("خانة العنوان ما ظهرتش"); return }
        _ = await engine.waitPageChange(seq, 15)
        log("عنوان الفاتورة بقى: \(title)")
    }

    /** Reads the saved rows again after an edit / cancel. The site moves المتبقي with them, so it follows by the difference. */
    private func refreshSaved() async {
        guard var p = prepared else { return }
        // the rows known here are from before the edit: no save on top of them until the decree is read again
        func unread() { p.linesUnread = true; prepared = p; reviewRows = nil; log("ما قدرتش أقرا الأصناف المحفوظة؛ اتأكد من النت وافتح القرار تاني") }
        guard await site.open(decreePage), let now = await site.savedLines() else { unread(); return }
        var pend: [String] = []
        if let h = p.pendingHref() {
            guard await site.open(h), let l = await site.savedLines() else { unread(); return }
            pend = l
        }
        if let r = p.context.remaining { p.context.remaining = r + DispenseFlow.savedTotal(p.savedBefore + p.pendingLines) - DispenseFlow.savedTotal(now + pend) }
        p.savedBefore = now; p.pendingLines = pend; p.linesUnread = false
        prepared = p; reviewRows = nil
    }
}

/** Closed («مغلق») decrees: the dispense is worked out as usual and kept, shared on the sheet, until the decree opens again.
 *  shortcut: checked when the app opens (every 5 days) or on «افحص دلوقتي»; Android also checks in the background. */
extension AppModel {
    var held: [HeldDispense] { ClosedWatch.decode(stock.withPrefix("c|").joined(separator: "\n")) }
    /** Shared on the sheet: only the decrees that changed go up, "" = no longer held. */
    @discardableResult private func saveHeld(_ list: [HeldDispense], also: [String: String] = [:]) -> Bool {
        let before = Dictionary(grouping: held, by: { $0.decree }), now = Dictionary(grouping: list, by: { $0.decree })
        var change = also
        for (d, h) in now where before[d] != h { change["c|\(d)"] = ClosedWatch.encode(h) }
        for d in before.keys where now[d] == nil { change["c|\(d)"] = "" }
        let kept = stock.stage(change)
        if !kept { log("الحفظ على الموبايل ما نجحش (المساحة مليانة؟)") }
        objectWillChange.send(); Task { await self.stock.flush() }
        return kept
    }

    /** The other dispenses kept for this closed decree, besides those of [dates]. */
    func heldBeside(_ p: Prepared, _ dates: [Day]) -> [HeldDispense] { p.closed ? ClosedWatch.others(held, decreeKey(p), dates) : [] }
    var doneHeld: [HeldDispense] { ClosedWatch.done { stock.withPrefix($0) } }
    func heldInvoiced(_ decree: String) {
        let change = ClosedWatch.invoiced(doneHeld, decree)
        if change.isEmpty { return }
        stock.stage(change); stockTick += 1; Task { await self.stock.flush() }
    }

    func holdClosed(_ p: Prepared, _ rows: [SiteRow], _ months: String, _ invoice: Bool) {
        let new = DispenseFlow.toHold(decreeKey(p), today, months, rows, p.stage, invoice, Day.today(), decreeId: stockDecree(p), kidney: p.kidney != nil, patient: p.context.patientName.trimmedK)
        let there = held.filter { o in new.contains { ClosedWatch.same(o, $0) } }
        if there.isEmpty { job { await self.keepHeld(p, new, add: false) }; return }
        ask("محفوظ على القرار صرفة بنفس التاريخ", there.flatMap { $0.rows }.map { "• \($0.name): \($0.qty)" }.joined(separator: "\n") +
            "\n\nتضيف الجديد عليها ولا تبدّلها بيه؟ (الصنف المكرر بنفس الكمية والإجمالي بيتحسب مرة واحدة)", [
            DialogButton(label: "ضيف عليها") { self.job { await self.keepHeld(p, new, add: true) } },
            DialogButton(label: "بدّلها") { self.job { await self.keepHeld(p, new, add: false) } },
            DialogButton(label: "رجوع", role: .cancel),
        ])
    }

    /** نفقة leaves الجرد on the day it is given, before the site has it; كلى: عبودة ticks what leaves now (27/12). */
    private func keepHeld(_ p: Prepared, _ new: [HeldDispense], add: Bool) async {
        let all = held
        var kept = add ? new.map { h in all.first { ClosedWatch.same($0, h) }.map { ClosedWatch.add($0, h) } ?? h } : new
        let sum = kept.reduce(all) { ClosedWatch.put($0, $1) }.filter { $0.decree == decreeKey(p) }.reduce(Decimal(0)) { $0 + $1.total }
        if let left = siteRemaining, sum > left { log("المحفوظ على القرار (\(sum.fixed(2)) ج) أكبر من المتبقي (\(left.fixed(2)) ج): قلّل كمية قبل الحفظ"); return }
        if stock.configured {
            if p.kidney != nil {
                guard let t = await askTaken(kept, fresh: true) else { return }
                kept = t
            } else {
                for i in kept.indices { for j in kept[i].rows.indices { kept[i].rows[j].taken = kept[i].rows[j].scope != DispenseFlow.PROC } }
            }
        }
        // stay on this screen when it was not saved, so nothing is lost silently
        if !(await takeHeld(kept)) { failedToHold(); return }
        let out = kept.reduce(0) { $0 + $1.rows.filter { $0.taken }.count }
        log("اتحفظت، واتخصم من الجرد \(out) صنف. هفحص القرار كل \(ClosedWatch.CHECK_EVERY_DAYS) أيام لما تفتح البرنامج، ولما يتفتح هقولك تدخلها بتاريخ \(kept.map { $0.date.dmy }.joined(separator: " و"))")
        newDecree()
    }

    /** كلى: which rows are off الجرد; nil = gone back. [fresh]: rows not decided yet start ticked. */
    private func askTaken(_ hs: [HeldDispense], fresh: Bool) async -> [HeldDispense]? {
        let rows = hs.flatMap { h in h.rows.filter { $0.scope != DispenseFlow.PROC }.map { (h.date, $0) } }
        if rows.isEmpty { return hs }
        guard let on = await tick(rows.map { d, r in "\(r.name): \(r.qty)" + (hs.count > 1 ? " · \(d.day)/\(d.month)" : "") }, rows.map { fresh || $0.1.taken }, back: true) else { return nil }
        var out = hs, n = 0
        for i in out.indices { for j in out[i].rows.indices where out[i].rows[j].scope != DispenseFlow.PROC { out[i].rows[j].taken = on[n]; n += 1 } }
        return out
    }

    /** Saves [hs] with الجرد following their «taken» rows. false = the phone could not; done again, nothing is taken twice. */
    private func takeHeld(_ hs: [HeldDispense]) async -> Bool {
        func custody(_ h: HeldDispense) -> Custody { h.kidney ? .KIDNEY : .NAFAQA }
        func outs(_ h: HeldDispense, _ ticket: Int?) -> [Movement] {
            h.rows.filter { $0.taken }.map { movementOf(h.decreeId, custody(h), h.patient, DispenseFlow.rowOf($0), ticket, h.date) }
        }
        let old = held.filter { o in hs.contains { ClosedWatch.same(o, $0) } }
        let was = old.flatMap { outs($0, $0.ticket) }.map { $0.id }
        var ticket = old.compactMap { $0.ticket }.first
        if ticket == nil, let h = hs.first, hs.flatMap({ outs($0, nil) }).contains(where: { !was.contains($0.id) }) { ticket = await dayTicket(h.decreeId, custody(h)) }
        let t = ticket
        if !stock.keep(Stock.hold(stock.all, hs.flatMap { outs($0, t) }, was, StockSync.now())) { return false }
        stockTick += 1
        return saveHeld(hs.reduce(held) { l, h in var n = h; n.ticket = t; return ClosedWatch.put(l, n) })
    }

    private func failedToHold() { ask("ما اتحفظتش", "⚠ الموبايل ما قدرش يحفظ الصرفة (المساحة مليانة؟). فضّي مساحة وجرب تاني؛ الأصناف لسه قدامك.", [DialogButton(label: "تمام")]) }

    func heldMenu(_ h: HeldDispense) {
        var acts = [DialogButton(label: "افحص القرار ده دلوقتي") { self.checkHeld(force: true, only: h.decree) }]
        // كلى: what is off الجرد can change until the decree opens (عبودة 27/12: «هتظبط آخر يوم»)
        if h.kidney && !h.decreeId.isEmpty && stock.configured {
            acts.append(DialogButton(label: "الخصم من الجرد") { self.job {
                guard let t = await self.askTaken([h], fresh: false) else { return }
                if await self.takeHeld(t) { self.log("الجرد اتظبط على اللي علّمت عليه") } else { self.log("الحفظ على الموبايل ما نجحش (المساحة مليانة؟)") }
            } })
        }
        acts.append(DialogButton(label: "شيلها من القايمة", role: .destructive) {
            self.confirm("تشيلها؟", "\(h.decree): صرفة \(h.date.dmy) مش هتتدخل على الموقع." + (h.rows.contains { $0.taken } ? "\nاللي اتخصم منها من الجرد هيفضل مخصوم." : ""), yes: "شيلها") { self.saveHeld(ClosedWatch.remove(self.held, h)) }
        })
        ask("\(h.decree) · صرف \(h.date.dmy)", "", acts + [DialogButton(label: "رجوع", role: .cancel)])
    }

    func doneMenu(_ h: HeldDispense) {
        ask("\(h.decree) · صرف \(h.date.dmy)", "", [
            DialogButton(label: "افتح القرار") { self.search(h.decree, "") },
            DialogButton(label: "شيلها من القايمة", role: .destructive) { self.stock.stage(ClosedWatch.forget(h)); self.stockTick += 1; Task { await self.stock.flush() } },
            DialogButton(label: "رجوع", role: .cancel),
        ])
    }

    /** Reads each held decree's row in the search list (every 5 days, or now when [force]). */
    func checkHeld(force: Bool, only: String? = nil) {
        let due = (force ? held : ClosedWatch.due(held, Day.today())).filter { only == nil || $0.decree == only }
        if due.isEmpty || busy { return }
        job {
            var opened: [([HeldDispense], RowDto)] = []
            for decree in due.map({ $0.decree }).distinctK() {
                self.log("بفحص القرار المغلق \(decree)...")
                guard case .found(let rows) = await self.engine.search(number: decree, nid: "") else { continue }
                // only the row with this exact decree number; never another decree
                let exact = rows.filter { $0.cells.contains { ArabicDigits.normalize($0) == decree } }
                guard exact.count == 1, let row = exact.first else { self.log("\(decree): نتيجة البحث مش واضحة؛ هيتفحص تاني بعدين"); continue }
                if row.closed { self.saveHeld(ClosedWatch.checked(self.held, decree, Day.today())) }
                else { self.saveHeld(ClosedWatch.opened(self.held, decree)); opened.append((ClosedWatch.others(self.held, decree, []), row)) }
            }
            self.log(opened.isEmpty ? "القرارات المغلقة لسه مغلقة" : "\(opened.count) قرار اتفتح")
            for (hs, row) in opened where !hs.isEmpty {
                let text = hs.map { h in
                    "تدخل الصرفة اللي اتعملت يوم \(h.date.dmy) على الموقع؟\n" + h.rows.map { "• \($0.name): \($0.qty) بـ \($0.total.plain)" }.joined(separator: "\n") +
                        (h.invoice ? "\nالفاتورة: اسم المريض + \(h.months)" : "\nمن غير فاتورة")
                }.joined(separator: "\n\n")
                self.confirm("القرار \(hs[0].decree) اتفتح ✓", text, yes: "ادخلها") { self.job(lock: true) { await self.enterHeld(hs, row) } }
            }
        }
    }

    /** The held dispenses of one opened decree, oldest first; one that did not go in stops those after it. [sure]: as in [enterOne]. */
    func enterHeld(_ hs: [HeldDispense], _ row: RowDto, sure: Bool = false) async {
        for (i, h) in hs.enumerated() {
            let goOn = { self.job(lock: true) { await self.enterHeld(Array(hs[i...]), row, sure: true) } }
            if !(await enterOne(h, row, sure: sure, goOn)) { return }
        }
    }

    /** true = all of it is in. [sure]: already seen that the site marks the patient as deceased; if not, [goOn] is the yes to it. */
    private func enterOne(_ h: HeldDispense, _ row: RowDto, sure: Bool, _ goOn: @escaping () -> Void) async -> Bool {
        let href = row.decreeHref.ifBlank("/smc/DecreeTreatmentProcedure/Create/\(h.decree)")
        let r = await DispenseFlow.prepare(site, href, row.invoicesHref, listValue: Decimal(exact: row.value), listRemaining: Decimal(exact: row.remaining), onStep: { _ in })
        guard case .ok(var prep) = r else { if case .failed(_, let why) = r { log("\(h.decree): \(why)") }; return false }
        // the type given by hand when it was held
        if !h.decreeId.isEmpty { prep.kidney = h.kidney ? (prep.kidney ?? .TREATMENT) : nil }
        if prep.context.deceased && !sure {
            confirm("⚠ المريض متوفى", "\(deceasedText(prep)).\nتكمّل إدخال الصرفة القديمة؟", yes: "كمّل برضه", goOn)
            return false
        }
        // an invoice there already may be a colleague's, or this very dispense from an earlier try
        if prep.linesUnread || prep.pastUnread { log("\(h.decree): الأصناف أو الفواتير ما اتقرتش كلها، فما دخلتش حاجة؛ هتفضل محفوظة"); return false }
        let rows = h.rows.map(DispenseFlow.rowOf)
        let before = DispenseFlow.heldDone(prep, rows, h.date)
        if prep.hasPending && !before {
            ask("القرار \(h.decree) عليه فاتورة معلقة", "ما دخلتش حاجة. بص عليها من الموقع: لو هي نفس الصرفة دي، شيلها من «القرارات المغلقة».", [DialogButton(label: "تمام")]); return false
        }
        settleSaving(prep)
        if !before { await startHeldProcessing(prep) }
        let (hk, given) = await stockHooks(prep, rows, h.date, taken: Set(h.rows.filter { $0.taken }.map(DispenseFlow.rowOf)))
        let ticket = given ?? h.ticket
        let report: DispenseFlow.RunReport
        if before {
            // its invoice went in unseen: nothing to enter, only الجرد follows (a row taken off before is not taken off again)
            for r in rows { await hk.onSaved(r) }
            report = DispenseFlow.RunReport(saved: rows.map { $0.name } + ["الفاتورة الشهرية (من قبل)"], problems: [])
        } else {
            // resume, not run: rows of this dispense already on the decree page (an earlier try that stopped) are skipped
            report = await DispenseFlow.resume(site, DispenseFlow.heldStart(prep, rows, h.date), rows, h.months, h.date, makeInvoice: h.invoice, pick: { l, c in await self.pickSaved(l, c) }, hooks: hk)
        }
        stockFlush()
        // the held dispense stays on the phone until all of it, invoice included, went in
        let withInvoice = report.saved.contains { $0.hasPrefix("الفاتورة الشهرية") }
        if report.ok { saveHeld(ClosedWatch.remove(held, h), also: ClosedWatch.finish(doneHeld, h, withInvoice, Day.today())); if withInvoice { invoicedThisRun.insert(h.decree) } }
        else if !report.saved.isEmpty { log("\(h.decree): اتحفظ جزء؛ الصرفة لسه في القائمة — دوس «القرارات المغلقة» وبعدين «افحص دلوقتي»، واللي اتحفظ مش هيتكرر") }
        let went = rows.filter { r in r.scope != DispenseFlow.PROC && (report.ok || report.saved.contains(r.name)) }
        if !went.isEmpty {
            saveHistory(HistoryEntry(h.decree, prep.stage, h.date.iso, went.map { r in
                let e = CardTable.findAll(r.code).first { $0.name == r.name } ?? CardTable.find(r.code)
                return (r.code, r.qty / max(e?.unitsPerStrip ?? 1, 1))
            }, entered: Day.today().iso, by: Names.by, ticket: ticket, names: went.map { $0.name }, patient: prep.context.patientName, diagnosis: prep.context.diagnosisText, kidney: prep.kidney != nil))
        }
        prepared = prep; runReport = report; doneProblems = report.ok ? [] : report.problems + (report.saved.isEmpty ? [] : ["اللي اتحفظ: \(report.saved.joined(separator: "، "))"])
        screen = .done
        return report.ok
    }
}

/** «📷 صوّر التذكرة»: the codes, packs and date written on the ticket, read on the phone. */
extension AppModel {
    func applyTicket(_ text: String) {
        if text.isBlankK { log("ما قدرتش أقرا الصورة"); return }
        if let d = TicketReader.dispenseDate(text, Day.today()), d != today {
            if DispenseDays.isOffDay(d) { log("التاريخ اللي على الإذن يوم جمعة، فما أخدتوش؛ اختاره من فوق") }
            else {
                runDate = nil; dateFromTicket = true; dispenseDate = d == Day.today() ? nil : d
                log("تاريخ الصرف من الإذن: \(d.dmy) — غيّره من فوق لو غلط")
            }
        }
        let found = TicketReader.read(text)
        if found.isEmpty { log("ما لقيتش أكواد من الكارت في التذكرة"); return }
        let from = lines.count
        // a code written twice with two quantities = its first two sizes on the card
        for code in found.map({ $0.code }).reduce(into: [String](), { if !$0.contains($1) { $0.append($1) } }) {
            let reads = found.filter { $0.code == code }
            let sizes = CodeResolver.resolve(code).variants
            for (size, t) in zip(sizes, reads) {
                // an item already listed takes the ticket's quantity; only «إضافة» makes another month of it
                if let i = DispenseFlow.scannedLine(lines, size.code, size.name, reads.count == 1, today) {
                    if let q = t.packs, q > 0 { lines[i].ticketPacks = q }
                    continue
                }
                addCode(code, packs: t.packs, name: size.name, redraw: false, scanned: true)
            }
        }
        log("اتقرا \(found.count) صنف من التذكرة")
        autoDistribute(); warnDiabetes(from)
        let several = Set(found.map { $0.code }).compactMap { c -> String? in let r = CodeResolver.resolve(c); return r.variants.count > 1 ? r.entry?.name : nil }
        if !several.isEmpty {
            ask("راجع الحجم", "الأصناف دي ليها أكتر من حجم، والورقة ما بتقولش أنهي:\n" + several.map { "• \($0)" }.joined(separator: "\n") +
                "\n\nاتأكد من الحجم والكمية، وغيّره من «غيّر الحجم ⇄».", [DialogButton(label: "تمام")])
        }
    }
}
