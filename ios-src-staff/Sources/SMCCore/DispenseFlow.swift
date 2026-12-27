import Foundation

// Port of flow/DispenseFlow.kt. Same steps, same order, same checks before and after every «حفظ».

/** Everything the flow needs from the site. The app implements it with the web page + smc.js; tests use a fake. */
public protocol SiteGateway: AnyObject {
    func siteMessage() -> String?
    func open(_ href: String) async -> Bool
    func readDecree() async -> String
    func readInvoiceCount() async -> Int?
    func startProcessing() async -> Bool
    func openMonthlyInvoices() async -> Bool
    func setInvoiceMonths(_ months: String) async -> Bool
    /** Clicks «اضافة فاتورة»; true only when a new row shows up in the invoices table. */
    func addMonthlyInvoice() async -> Bool
    func openModal(_ scope: String) async -> Bool
    func search(_ scope: String, _ code: String) async -> Bool
    func fill(_ scope: String, _ row: SiteRow, _ dateIso: String) async -> String?
    func add(_ scope: String) async -> Bool
    /** Clicks the modal's save; the site reloads the page. */
    func save(_ scope: String) async -> Bool
    /** nil = the page shown has no such table (login, error, half loaded): nothing can be told from it. */
    func savedLines() async -> [String]?
    func pause(_ ms: Int) async
    /** On the invoices list page: each earlier invoice with its receipt's dispense date and notes. */
    func readPastInvoices() async throws -> [PastInvoice]
}

public extension SiteGateway {
    func siteMessage() -> String? { nil }
    func pause(_ ms: Int) async { try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) }
}

/** One row to type into a site modal. qty is in site units (tablets), total is for the whole quantity. */
public struct SiteRow: Equatable, Hashable {
    public var scope: String, code: String, name: String
    public var qty: Int
    public var total: Decimal
    public var note: String
    public var pickFirst = false
    /** A row of another month entered in the same sitting (late kidney entry); nil = the run's dispense date. */
    public var date: Day? = nil
    public init(_ scope: String, _ code: String, _ name: String, _ qty: Int, _ total: Decimal, _ note: String, pickFirst: Bool = false, date: Day? = nil) {
        self.scope = scope; self.code = code; self.name = name; self.qty = qty; self.total = total; self.note = note; self.pickFirst = pickFirst; self.date = date
    }
}

public enum Step: String, CaseIterable { case open, read, invoices, stage, processing, plan
    public var label: String {
        switch self {
        case .open: return "فتح القرار"; case .read: return "قراءة القرار"; case .invoices: return "الفواتير"
        case .stage: return "تحديد الصرفية"; case .processing: return "جارى التنفيذ"; case .plan: return "حساب الشهور والكميات"
        }
    }
}

public struct Prepared: Equatable {
    public var decreeHref: String
    public var context: DecreeContext
    public var invoiceCount: Int
    public var stage: Int
    /** «مغلق» in the search list: worked out as usual, but nothing can be entered on the site. */
    public var closed = false
    public var past: [PastInvoice] = []
    /** [decreeHref] is the pending receipt's own page: rows go into that invoice, no new كشف, no new monthly invoice. */
    public var addToPending = false
    public var kidney: KidneyType? = nil
    /** Rows on the decree page before this run: not invoiced yet. */
    public var savedBefore: [String] = []
    /** Reading the earlier receipts failed, so [past] may be short. */
    public var pastUnread = false
    /** «كشف» chip on the dispense screen; nil = the rules decide. */
    public var exam: Bool? = nil
    /** The rows already in the pending invoice. */
    public var pendingLines: [String] = []
    /** The saved rows could not be read, so [savedBefore] / [pendingLines] may be short. */
    public var linesUnread = false

    public init(_ decreeHref: String, _ context: DecreeContext, _ invoiceCount: Int, _ stage: Int, closed: Bool = false, past: [PastInvoice] = [],
                addToPending: Bool = false, kidney: KidneyType? = nil, savedBefore: [String] = [], pastUnread: Bool = false, exam: Bool? = nil, pendingLines: [String] = [], linesUnread: Bool = false) {
        self.decreeHref = decreeHref; self.context = context; self.invoiceCount = invoiceCount; self.stage = stage; self.closed = closed; self.past = past
        self.addToPending = addToPending; self.kidney = kidney; self.savedBefore = savedBefore; self.pastUnread = pastUnread; self.exam = exam; self.pendingLines = pendingLines; self.linesUnread = linesUnread
    }

    public var pendingReceipt: PastInvoice? { past.last { $0.pending } }
    public var hasPending: Bool { context.pendingInvoice || pendingReceipt != nil }
    public func pendingHref() -> String? { pendingReceipt.flatMap { DispenseFlow.receiptHref(decreeHref, $0.receipt) } }
}

public enum FlowResult<T> { case ok(T); case failed(step: String, reason: String) }

/** The editable state of the dispense screen: one line per card item, counted in packs. */
public struct DraftLine: Equatable {
    public var entry: CardEntry
    public var packs: Int
    public var declined = false, unavailable = false, marked = false
    /** Kidney decrees: a line of another month; nil = the page's dispense date. */
    public var date: Day? = nil
    /** The quantity written on the ticket: for all the months left, taken as it is. */
    public var ticketPacks: Int? = nil

    public init(_ entry: CardEntry, _ packs: Int, declined: Bool = false, unavailable: Bool = false, marked: Bool = false, date: Day? = nil, ticketPacks: Int? = nil) {
        self.entry = entry; self.packs = packs; self.declined = declined; self.unavailable = unavailable; self.marked = marked; self.date = date; self.ticketPacks = ticketPacks
    }
    public var cost: Decimal { (declined || unavailable) ? 0 : (entry.packPrice ?? 0) * Decimal(packs) }
    public func toMonthly(_ stage: Int) -> MonthlyDispenseLine? {
        guard var l = entry.toLine(stage, declined: declined, marked: marked, unavailable: unavailable) else { return nil }
        if let t = ticketPacks { l.quantityByMonths = [1: t, 2: t, 3: t] }
        return l
    }
}

public enum DispenseFlow {
    public static let DRUG = "drug"
    public static let PROC = "proc"
    /** المستلزمات الطبية: card rows with group "supply". */
    public static let ITEM = "item"
    public static let SUPPLY_GROUP = "supply"
    public static let ALBUMIN_CODE = "4552"
    public static let ALBUMIN_BOTTLES = 2
    public static let EXAM_CODE = "2"

    // ---------- 1. automatic preparation ----------
    public static func prepare(_ site: SiteGateway, _ decreeHref: String, _ invoicesHref: String, listValue: Decimal? = nil, listRemaining: Decimal? = nil,
                               onStep: (Step) -> Void) async -> FlowResult<Prepared> {
        onStep(.open)
        if !(await site.open(decreeHref)) {
            return .failed(step: Step.open.label, reason: "تعذر فتح صفحة القرار (\(decreeHref.ifBlank("مفيش لينك للقرار في نتيجة البحث")))")
        }
        onStep(.read)
        var ctx = DecreeContextParser.parse(await site.readDecree())
        if ctx?.value == nil, await site.open(decreeHref) { ctx = DecreeContextParser.parse(await site.readDecree()) ?? ctx }
        guard var c = ctx else { return .failed(step: Step.read.label, reason: "تعذر قراءة بيانات القرار") }
        c.value = c.value ?? listValue
        c.remaining = listRemaining ?? c.remaining
        onStep(.invoices)
        let invHref = invoicesHref.ifBlank(invoicesHrefFor(decreeHref))
        var count: Int? = nil
        if !invHref.isBlankK, await site.open(invHref) { count = await site.readInvoiceCount() }
        guard let n = count else { return .failed(step: Step.invoices.label, reason: "تعذر قراءة عدد الفواتير؛ ما اتحددتش الصرفية") }
        var past: [PastInvoice] = []; var pastFailed = false
        if n > 0 { do { past = try await site.readPastInvoices() } catch { pastFailed = true } }
        var pendingLines: [String] = []; var unread = false
        if let h = past.last(where: { $0.pending }).flatMap({ receiptHref(decreeHref, $0.receipt) }) {
            if await site.open(h), let l = await site.savedLines() { pendingLines = l } else { unread = true }
        }
        if !(await site.open(decreeHref)) { return .failed(step: Step.open.label, reason: "تعذر الرجوع لصفحة القرار") }
        onStep(.stage)
        guard let value = c.value else { return .failed(step: Step.read.label, reason: "قيمة القرار مش ظاهرة") }
        let left = c.remaining ?? value
        // rows saved with no invoice yet are off المتبقي already: when they are all that is gone, and the second dispense is not
        // due since, this is still the first one («كمّل» after the app closed made it a second dispense with a كشف)
        let own = n == 0 && left < value ? await site.savedLines() : nil
        let ownDispense = own.map { o in left + savedTotal(o) >= value && (savedDates(o).first.map { DecreeRules.daysUntilSecondDispense($0, Day.today()) > 0 } ?? false) } ?? false
        let stage = ownDispense ? 1 : DecreeRules.stage(n, value.double, left.double)
        // a deceased patient's decree is not started by itself: the screen asks first
        if stage == 1 && !c.deceased && !c.processingStarted && c.processingButtonVisible {
            onStep(.processing)
            if !(await site.startProcessing()) {
                return .failed(step: Step.processing.label, reason: "جارى التنفيذ ما اشتغلش؛ دوس عليه من الموقع وارجع ابحث تاني")
            }
            c = DecreeContextParser.parse(await site.readDecree()) ?? c
        }
        onStep(.plan)
        let again = own == nil ? await site.savedLines() : nil
        let read = own ?? again
        let before = read ?? []
        return .ok(Prepared(decreeHref, c, n, stage, past: past, kidney: KidneyRules.detect(c.diagnosisText, c.procedureText), savedBefore: before,
                            pastUnread: pastFailed || (n > 0 && past.count < n), pendingLines: pendingLines, linesUnread: unread || read == nil))
    }

    // ---------- 2. dispense screen math ----------
    public static func request(_ p: Prepared, _ lines: [DraftLine], _ durationDays: Int, _ today: Day) -> DispenseCycleRequest? {
        guard var r = rulesRequest(p, lines, durationDays, today) else { return nil }
        r.exam = p.exam
        return r
    }

    private static func rulesRequest(_ p: Prepared, _ lines: [DraftLine], _ durationDays: Int, _ today: Day) -> DispenseCycleRequest? {
        guard let start = p.context.startDate, let value = p.context.value else { return nil }
        var req = DispenseCycleRequest(p.invoiceCount, value, p.context.remaining ?? value, start, today, durationDays, monthly(p, lines), stage: p.stage)
        if p.kidney != nil { req.kidney = true; req.examFee = 0; return req }
        if (p.addToPending && p.invoiceCount <= 1) || lines.contains(where: { $0.entry.code == ALBUMIN_CODE })
            || p.savedBefore.contains(where: isExam) || p.pendingLines.contains(where: isExam) { req.examFee = 0 }
        return req
    }

    /** Planner lines: albumin stops at [ALBUMIN_BOTTLES], and its supplies are asked for with it, one of each per bottle. */
    private static func monthly(_ p: Prepared, _ lines: [DraftLine]) -> [MonthlyDispenseLine] {
        let albumin: MonthlyDispenseLine? = lines.first { $0.entry.code == ALBUMIN_CODE }?.toMonthly(p.stage).map { l in
            var a = l; a.quantityByMonths = [1: min(l.targetFor(1), ALBUMIN_BOTTLES), 2: min(l.targetFor(2), ALBUMIN_BOTTLES), 3: min(l.targetFor(3), ALBUMIN_BOTTLES)]
            return a
        }
        return lines.compactMap { d in
            guard var l = d.toMonthly(p.stage) else { return nil }
            guard let a = albumin else { return l }
            if d.entry.code == ALBUMIN_CODE || d.entry.group == SUPPLY_GROUP { l.quantityByMonths = a.quantityByMonths }
            return l
        }
    }

    private static func bottles(_ lines: [DraftLine]) -> Int? {
        let a = lines.filter { $0.entry.code == ALBUMIN_CODE }
        return a.isEmpty ? nil : a.reduce(0) { $0 + (($1.declined || $1.unavailable) ? 0 : $1.packs) }
    }

    /** After the bottles changed by hand: as many supplies as bottles. */
    public static func matchSupplies(_ lines: [DraftLine]) -> [DraftLine] {
        guard let n = bottles(lines) else { return lines }
        return lines.map { var l = $0; if l.entry.group == SUPPLY_GROUP { l.packs = n }; return l }
    }

    /** "وزّع تلقائي": the planner's quantities, in packs. Items without a price keep 0. */
    public static func autoDistribute(_ p: Prepared, _ lines: [DraftLine], _ durationDays: Int, _ today: Day) -> ([DraftLine], DispenseCyclePlan)? {
        guard let req = request(p, lines, durationDays, today) else { return nil }
        let plan = DispenseCyclePlanner.plan(req)
        var queue = plan.lines[...]
        let out = lines.map { l -> DraftLine in
            var c = l
            if l.entry.packPrice == nil { c.packs = 0 } else { c.packs = queue.removeFirst().quantity }
            return c
        }
        guard let n = bottles(out) else { return (out, plan) }
        return (out.map { var c = $0; if c.entry.group == SUPPLY_GROUP { c.packs = min(c.packs, n) }; return c }, plan)
    }

    /** Budget after the user's own quantities (the + / − buttons). */
    public static func balance(_ p: Prepared, _ plan: DispenseCyclePlan, _ lines: [DraftLine]) -> Decimal {
        (p.context.remaining ?? p.context.value ?? 0) - plan.fee - lines.reduce(Decimal(0)) { $0 + $1.cost }
    }

    /** Max packs this line can reach with the money left, keeping the others as they are. */
    public static func maxPacks(_ p: Prepared, _ plan: DispenseCyclePlan, _ lines: [DraftLine], _ index: Int) -> Int {
        let l = lines[index]
        guard let price = l.entry.packPrice else { return 0 }
        if l.declined || l.unavailable || plan.allowedMonths == 0 || price.signum <= 0 { return 0 }
        let along = l.entry.code == ALBUMIN_CODE ? lines.filter { $0.entry.group == SUPPLY_GROUP && !$0.declined && !$0.unavailable } : []
        let each = along.reduce(price) { $0 + ($1.entry.packPrice ?? 0) }
        let left = along.reduce(balance(p, plan, lines) + l.cost) { $0 + $1.cost }
        return left.signum <= 0 ? 0 : left.floorDiv(each)
    }

    // ---------- 3. notes and rows for the site ----------
    /** Re-plans with the user's packs as fixed targets, so the notes match what is really dispensed. */
    public static func finalPlan(_ p: Prepared, _ lines: [DraftLine], _ durationDays: Int, _ today: Day) -> DispenseCyclePlan? {
        guard let req = request(p, lines, durationDays, today) else { return nil }
        let base = DispenseCyclePlanner.plan(req)
        let priced = lines.enumerated().filter { $0.element.entry.packPrice != nil }
        // the user's choice wins. «لنفاذ المبلغ» only when the money left does not buy one more pack of the item (عبودة 26/12),
        // not when he lowered it himself
        let fixed = priced.enumerated().map { i, x -> CyclePlanLine in
            let l = x.element
            let src = base.lines[i].source
            let requested = l.entry.group == SUPPLY_GROUP ? (bottles(lines) ?? base.lines[i].requestedQuantity) : base.lines[i].requestedQuantity
            return CyclePlanLine(source: src, requestedQuantity: requested, quantity: (l.declined || l.unavailable) ? 0 : l.packs, cost: l.cost,
                                 note: noteFor(src, requested, l, base.allowedMonths, p.kidney != nil || maxPacks(p, base, lines, x.offset) > l.packs))
        }
        let total = fixed.reduce(Decimal(0)) { $0 + $1.cost }
        let short = fixed.filter { !$0.source.declined && !$0.source.unavailable && base.allowedMonths > 0 && !$0.note.isBlankK }
        let shortage: String
        if short.isEmpty || p.kidney != nil { shortage = "" }
        else if short.count > 1 && !short.contains(where: { $0.quantity > 0 }) { shortage = "لم يتم صرف " + short.map { $0.source.label }.distinctK().joined(separator: " و") + " لنفاذه" }
        else if short.count > 1 { shortage = DispenseCyclePlanner.SHORTAGE_REST_NOTE }
        else if short[0].quantity == 0 { shortage = DispenseCyclePlanner.shortageZeroNote(short[0].source.label) }
        else { shortage = DispenseCyclePlanner.SHORTAGE_PARTIAL_NOTE }
        let remaining = (p.context.remaining ?? p.context.value!) - base.fee - total
        var out = base; out.lines = fixed; out.total = total; out.remainingValue = remaining; out.shortageNote = shortage
        return out
    }

    private static func noteFor(_ src: MonthlyDispenseLine, _ requested: Int, _ l: DraftLine, _ allowed: Int, _ noShortage: Bool) -> String {
        if l.declined { return DispenseCyclePlanner.declinedNote(src.label) }
        if l.unavailable { return DispenseCyclePlanner.unavailableNote(src.label) }
        if allowed == 0 { return DispenseCyclePlanner.NO_DISPENSE_NOTE }
        if noShortage { return "" }
        if l.packs == 0 && requested > 0 { return DispenseCyclePlanner.shortageZeroNote(src.label) }
        if l.packs < requested { return DispenseCyclePlanner.SHORTAGE_PARTIAL_NOTE }
        return ""
    }

    /** Site rows in the order they are entered: the كشف first, then the drugs, then supplies. */
    public static func siteRows(_ plan: DispenseCyclePlan, _ lines: [DraftLine], extraNotes: [String] = []) -> [SiteRow] {
        if plan.allowedMonths == 0 { return [] }
        let priced = lines.filter { $0.entry.packPrice != nil }
        let all = zip(plan.lines, priced).filter { $0.0.quantity > 0 }
        let supplies = all.filter { $0.1.entry.group == SUPPLY_GROUP }
        let given = all.filter { $0.1.entry.group != SUPPLY_GROUP }
        let orphanNotes = (plan.lines.filter { $0.quantity == 0 && !$0.note.isBlankK }.map { $0.note } + extraNotes).distinctK()
        let fee = plan.fee.signum > 0 ? [SiteRow(PROC, EXAM_CODE, "كشف", 1, plan.fee.halfUp(2), plan.monthNote, pickFirst: true)] : []
        let drugs = given.enumerated().map { i, pair -> SiteRow in
            let (pl, l) = pair
            let own = pl.quantity < pl.requestedQuantity && !pl.note.isBlankK ? plan.shortageNote.ifBlank(pl.note) : ""
            let firstOfDate = given.firstIndex { $0.1.date == l.date } == i
            let month = (firstOfDate && fee.isEmpty) ? (l.date.map(KidneyRules.monthNote) ?? plan.monthNote) : ""
            let note = [month, own].filter { !$0.isBlankK }.distinctK().joined(separator: " ")
            return SiteRow(DRUG, l.entry.code, l.entry.name, l.entry.siteQuantity(pl.quantity), pl.cost.halfUp(2), note, date: l.date)
        }
        let items = supplies.map { pl, l in SiteRow(ITEM, l.entry.code, l.entry.name, l.entry.siteQuantity(pl.quantity), pl.cost.halfUp(2), "", date: l.date) }
        return spreadNotes(fee + drugs, orphanNotes) + items
    }

    /** One extra note per row that has none, in order; the rest merged on the last such row (or the last row). */
    public static func spreadNotes(_ rows: [SiteRow], _ notes: [String]) -> [SiteRow] {
        if rows.isEmpty || notes.isEmpty { return rows }
        var out = rows
        var free = rows.indices.filter { rows[$0].note.isBlankK }
        if free.isEmpty { free = [rows.count - 1] }
        for (k, n) in notes.enumerated() {
            let i = free[min(k, free.count - 1)]
            out[i].note = [out[i].note, n].filter { !$0.isBlankK }.joined(separator: " ")
        }
        return out
    }

    public static func monthsText(_ plan: DispenseCyclePlan, _ today: Day) -> String {
        plan.allowedMonths == 0 ? "" : DecreeRules.monthsText(today, plan.allowedMonths)
    }

    // ---------- 4. enter and save, after the user's one confirmation ----------
    public struct RunReport: Equatable {
        public var saved: [String]; public var problems: [String]; public var ok: Bool { problems.isEmpty }
        public init(saved: [String], problems: [String]) { self.saved = saved; self.problems = problems }
    }

    static let ROW_STEPS = 6
    static let INVOICE_STEPS = 3

    public static func percent(_ done: Int, _ rows: Int, _ invoice: Bool) -> Int {
        min(100, max(0, done * 100 / (1 + rows * ROW_STEPS + (invoice ? INVOICE_STEPS : 0))))
    }

    /** What a «كمّل» run already has. */
    public struct Resumed { public var saved: [String] = []; public var albumin = false; public var checkInvoice = false; public init(saved: [String] = [], albumin: Bool = false, checkInvoice: Bool = false) { self.saved = saved; self.albumin = albumin; self.checkInvoice = checkInvoice } }

    public struct Hooks {
        public var onProgress: (Int) -> Void = { _ in }
        /** Right before «إضافة», with how many equal rows the page has already; false = the row is not entered. */
        public var onSaving: (SiteRow, Int) async -> Bool = { _, _ in true }
        /** Takes the [onSaving] note back when «إضافة» failed, so «حفظ» was never pressed. */
        public var onDropped: (SiteRow) async -> Void = { _ in }
        /** Once the row is seen on the page. */
        public var onSaved: (SiteRow) async -> Void = { _ in }
        public var onLog: (String) -> Void = { _ in }
        public init() {}
    }

    /**
     * The order of the recorded manual sessions: إجراء طبي → كشف, then صرف دواء → the drugs, then المستلزمات الطبية,
     * then فاتورة شهرية → title → اضافة فاتورة. Each row on its own. A failure stops the run.
     */
    public static func run(_ site: SiteGateway, _ p: Prepared, _ rows: [SiteRow], _ monthsText: String, _ date: Day, makeInvoice: Bool = true, hooks: Hooks = Hooks()) async -> RunReport {
        await run(site, p, rows, monthsText, date, makeInvoice, Resumed(), hooks)
    }

    private static func run(_ site: SiteGateway, _ p: Prepared, _ rows: [SiteRow], _ monthsText: String, _ date: Day, _ makeInvoice: Bool, _ resumed: Resumed, _ h: Hooks) async -> RunReport {
        var saved = resumed.saved
        func stop(_ why: String) -> RunReport { RunReport(saved: saved, problems: [why]) }
        let invoice = makeInvoice && !p.addToPending
        func step(_ done: Int) { h.onProgress(percent(done, rows.count, invoice)) }
        step(0)
        if !(await site.open(p.decreeHref)) { return stop("تعذر فتح صفحة القرار") }
        step(1)
        var rowNo = 0
        let albumin = rows.contains { $0.code == ALBUMIN_CODE } || resumed.albumin
        var bottles = 0
        if albumin {
            guard let there = await site.savedLines() else { return stop(UNREADABLE) }
            bottles = albuminBottles(there) + rows.filter { $0.code == ALBUMIN_CODE }.reduce(0) { $0 + $1.qty }
        }
        for scope in [PROC, DRUG, ITEM] {
            for r in rows.filter({ $0.scope == scope }).sortedStable(by: { ($0.date ?? date) < ($1.date ?? date) }) {
                let day = r.date ?? date
                let base = 1 + rowNo * ROW_STEPS; rowNo += 1
                var why = await saveRow(site, p, scope, r, day, h) { step(base + $0) }
                if let w = why, !w.1 {
                    h.onLog("بعيد \(r.name): \(w.0)")
                    why = await saveRow(site, p, scope, r, day, h) { step(base + $0) }
                }
                if let w = why { return stop(w.0) }
                await h.onSaved(r)
                saved.append(r.name)
                h.onLog("اتحفظ \(r.name): \(r.qty) بـ \(r.total.fixed(2))\(r.date.map { " بتاريخ \($0)" } ?? "")")
            }
        }
        if saved.isEmpty && !invoiceOnly(p, rows, makeInvoice) { return stop("مفيش حاجة اتحفظت") }
        if p.addToPending { h.onLog("اتضاف على الفاتورة المعلقة؛ مفيش فاتورة جديدة"); return RunReport(saved: saved, problems: []) }
        if albumin && bottles < ALBUMIN_BOTTLES { h.onLog("ألبيومين أول زجاجة: الفاتورة بعد تاني زجاجة"); return RunReport(saved: saved, problems: []) }
        if !makeInvoice {
            h.onLog(p.kidney != nil ? "من غير فاتورة دلوقتي (الكلى: الفاتورة كل \(KidneyRules.INVOICE_EVERY) شهور)" : "اتحفظ من غير فاتورة")
            return RunReport(saved: saved, problems: [])
        }
        // «كمّل»: the invoice may have gone in before the stop; never add a second one
        if resumed.checkInvoice {
            let href = invoicesHrefFor(p.decreeHref)
            var now: Int? = nil
            if !href.isBlankK, await site.open(href) { now = await site.readInvoiceCount() }
            guard let n = now else { return stop("تعذر قراءة عدد الفواتير قبل «اضافة فاتورة»؛ راجعها من الموقع") }
            if n > p.invoiceCount {
                h.onLog("الفاتورة اتعملت قبل الوقفة؛ مش هضيف واحدة تانية"); saved.append("الفاتورة الشهرية (من قبل)")
                return RunReport(saved: saved, problems: [])
            }
        }
        let rowsDone = 1 + rows.count * ROW_STEPS
        if !(await site.open(p.decreeHref)) { return stop("تعذر فتح صفحة الفاتورة الشهرية") }
        if !(await site.openMonthlyInvoices()) { return stop("تعذر فتح صفحة الفاتورة الشهرية") }
        step(rowsDone + 1)
        if !(await site.setInvoiceMonths(monthsText)) { return stop("تعذر كتابة عنوان الفاتورة (اسم المريض + \(monthsText))") }
        step(rowsDone + 2)
        if !(await site.addMonthlyInvoice()) { return stop("الفاتورة ما ظهرتش في الجدول بعد «اضافة فاتورة»؛ راجعها من الموقع") }
        step(rowsDone + 3)
        saved.append("الفاتورة الشهرية"); h.onLog("اتضافت الفاتورة الشهرية: \(monthsText)")
        return RunReport(saved: saved, problems: [])
    }

    /** No medicine at all = no كشف and no invoice (عبودة 27/12), unless its medicines are saved on the page or in the pending invoice already. */
    public static func worthSaving(_ p: Prepared, _ rows: [SiteRow]) -> [SiteRow] { rows.allSatisfy { $0.scope == PROC } && p.savedBefore.isEmpty && !p.addToPending ? [] : rows }
    public static let NOTHING_GIVEN = "مفيش أصناف اتصرفت، فمش هيتحفظ كشف ولا فاتورة"

    /** Only a monthly invoice over what is already saved: no new rows, saved rows on the page, and no invoice pending. */
    public static func invoiceOnly(_ p: Prepared, _ rows: [SiteRow], _ makeInvoice: Bool = true) -> Bool {
        makeInvoice && rows.isEmpty && !p.savedBefore.isEmpty && !p.addToPending && !p.hasPending
    }

    static let costRe = Rx("([0-9]+(?:[.][0-9]+)?)[ ]*جنيه")
    static let thousands = Rx(#"(?<=\d),(?=\d{3})"#)
    static let isoDate = Rx(#"(20\d{2})-(\d{2})-(\d{2})"#)
    static let dmyDate = Rx(#"(?<!\d)(\d{2})[-/](\d{2})[-/](20\d{2})(?!\d)"#)
    /** Western digits, and «1,262.25» as 1262.25. */
    static func plain(_ line: String) -> String { thousands.replace(ArabicDigits.toAscii(line), "") }

    /** Money of the saved decree-page rows («12.34 جنيه» on each). */
    public static func savedTotal(_ lines: [String]) -> Decimal {
        lines.reduce(Decimal(0)) { s, l in s + (costRe.find(plain(l)).flatMap { Decimal(exact: $0.groups[1]) } ?? 0) }
    }

    /** The dates on the saved rows of the decree page or of an invoice, oldest first. */
    public static func savedDates(_ lines: [String]) -> [Day] {
        lines.flatMap { l -> [Day] in
            let t = ArabicDigits.toAscii(l), iso = isoDate.findAll(t).compactMap { Day.parse($0.value) }
            // an invoice page writes 09-12-2026, the decree page 2026-12-09
            return !iso.isEmpty ? iso : dmyDate.findAll(t).compactMap { Day(Int($0.groups[3])!, Int($0.groups[2])!, Int($0.groups[1])!) }
        }.sorted()
    }

    public static func receiptHref(_ decreeHref: String, _ receipt: String) -> String? {
        Rx(#"/DecreeTreatmentProcedure/Create/(\d+)"#).find(decreeHref).map { "/smc/DecreeTreatmentProcedure/Create/\($0.groups[1])?ReceiptId=\(receipt)" }
    }

    /** A saved decree-page row of the كشف. */
    public static func isExam(_ line: String) -> Bool { line.components(separatedBy: " · ").first?.contains("كشف") == true }

    static func isAlbumin(_ line: String) -> Bool {
        line.contains("البيومين") || line.contains("ألبيومين") || line.range(of: "Albumin", options: .caseInsensitive) != nil
    }
    /** Bottles on the saved rows; a row whose quantity is not readable counts as one. */
    public static func albuminBottles(_ lines: [String]) -> Int {
        lines.filter(isAlbumin).reduce(0) { s, l in
            let parts = l.components(separatedBy: " · ")
            let n = parts.getOrNull(1).flatMap { Rx(#"\d+"#).find(ArabicDigits.toAscii($0)).flatMap { Int($0.value) } }
            return s + (n ?? 1)
        }
    }

    /**
     * «كمّل» after a stop: the rows already on the decree page with the same cost, quantity and dispense date are skipped,
     * the rest are entered, then the invoice, unless one was added already. [pick] asks which planned item a page row is
     * when items of different codes share all three; nil = stop, nothing entered. Rows that were on the page before this
     * dispense are not its rows. An invoice takes its rows off the decree page, so when a new one is there they are looked
     * for in it, and nothing is entered again.
     */
    public static func resume(_ site: SiteGateway, _ p: Prepared, _ rows: [SiteRow], _ monthsText: String, _ date: Day, makeInvoice: Bool = true,
                              pick: ((String, [SiteRow]) async -> SiteRow?)? = nil, hooks: Hooks = Hooks()) async -> RunReport {
        if !(await site.open(p.decreeHref)) { return RunReport(saved: [], problems: ["تعذر فتح صفحة القرار"]) }
        guard var onPage = await site.savedLines() else { return RunReport(saved: [], problems: [UNREADABLE]) }
        for l in p.addToPending ? p.pendingLines : p.savedBefore { if let i = onPage.firstIndex(of: l) { onPage.remove(at: i) } }
        var todo = rows; var saved: [SiteRow] = []
        for line in onPage {
            let candidates = todo.filter { savedMatches(line, $0, $0.date ?? date) }
            if candidates.isEmpty { continue }
            let chosen: SiteRow
            if candidates.distinctBy({ $0.code }).count == 1 { chosen = candidates[0] }
            else if let pick = pick, let c = await pick(line, candidates) { chosen = c }
            else { return RunReport(saved: [], problems: ["صف على الموقع بنفس التاريخ والكمية والإجمالي لأكتر من صنف، وما اتحددش أنهي صنف اللي اتحفظ"]) }
            if let i = todo.firstIndex(of: chosen) { todo.remove(at: i) }
            saved.append(chosen)
            if let i = onPage.firstIndex(of: line) { onPage.remove(at: i) }
        }
        if !todo.isEmpty && makeInvoice && !p.addToPending {
            var count: Int? = nil
            if await site.open(invoicesHrefFor(p.decreeHref)) { count = await site.readInvoiceCount() }
            guard let now = count else { return RunReport(saved: [], problems: ["تعذر قراءة عدد الفواتير، فما دخلتش حاجة؛ اتأكد من النت ودوس «كمّل»"]) }
            if now > p.invoiceCount {
                let past = (try? await site.readPastInvoices()) ?? []
                var invoiced: [String] = []
                if let h = past.last(where: { $0.pending }).flatMap({ receiptHref(p.decreeHref, $0.receipt) }), await site.open(h) { invoiced = await site.savedLines() ?? [] }
                if alreadyOnPage(todo, invoiced, date).count < todo.count {
                    return RunReport(saved: [], problems: ["اتعملت فاتورة جديدة على القرار بعد ما بدأت، ومش كل الأصناف باينة فيها؛ ما دخلتش حاجة تاني. راجع الفاتورة من الموقع"])
                }
                for r in rows { await hooks.onSaved(r) }
                hooks.onLog("الفاتورة اتعملت قبل الوقفة وفيها كل الأصناف؛ مفيش حاجة تتدخل تاني")
                return RunReport(saved: rows.map { $0.name } + ["الفاتورة الشهرية (من قبل)"], problems: [])
            }
        }
        var done: [String] = []
        for r in rows { if let i = saved.firstIndex(of: r) { saved.remove(at: i); await hooks.onSaved(r); done.append(r.name) } }
        hooks.onLog(done.isEmpty ? "مفيش صنف من الصرفة دي على الموقع؛ هبدأ من الأول" : "على الموقع بالفعل: \(done.joined(separator: "، "))؛ هكمّل الباقي")
        return await run(site, p, todo, monthsText, date, makeInvoice, Resumed(saved: done, albumin: rows.contains { $0.code == ALBUMIN_CODE }, checkInvoice: true), hooks)
    }

    /** Rows about to be entered that already sit on the decree page or the pending invoice with the same date, quantity and total. */
    public static func alreadyOnPage(_ rows: [SiteRow], _ lines: [String], _ date: Day) -> [(SiteRow, String)] {
        var left = lines
        return rows.compactMap { r in
            guard let i = left.firstIndex(where: { savedMatches($0, r, r.date ?? date) }) else { return nil }
            return (r, left.remove(at: i))
        }
    }

    /** The months are written already on a row that goes into the same invoice. كلى: each month has its own note. */
    public static func monthNoted(_ p: Prepared) -> Bool { p.addToPending || (p.kidney == nil && p.savedBefore.contains { $0.contains("تم صرف علاج شهر") }) }

    /** «كمّل» after the app closed in the middle of a save: [lines] without those the site holds already. */
    public static func notYetSaved(_ lines: [DraftLine], _ saved: [String], _ date: Day) -> [DraftLine] {
        var page = saved
        return lines.filter { l in
            if l.packs == 0 || l.declined || l.unavailable { return true }
            let row = SiteRow(DRUG, l.entry.code, l.entry.name, l.entry.siteQuantity(l.packs), l.cost.halfUp(2), "")
            guard let i = page.firstIndex(where: { savedMatches($0, row, l.date ?? date) }) else { return true }
            page.remove(at: i); return false
        }
    }

    /** What is kept of a dispense on a closed decree: one for each date of [rows], oldest first; the invoice waits for the last one. */
    public static func toHold(_ decree: String, _ date: Day, _ months: String, _ rows: [SiteRow], _ stage: Int, _ invoice: Bool, _ on: Day,
                              decreeId: String = "", kidney: Bool = false, patient: String = "") -> [HeldDispense] {
        let days = Set(rows.map { $0.date ?? date }).sorted()
        return days.map { d in
            HeldDispense(decree: decree, date: d, months: months,
                         rows: rows.filter { ($0.date ?? date) == d }.map { HeldRow(scope: $0.scope, code: $0.code, name: $0.name, qty: $0.qty, total: $0.total, note: $0.note, pickFirst: $0.pickFirst) },
                         lastCheck: on, stage: stage, invoice: invoice && d == days.last, decreeId: decreeId, kidney: kidney, patient: patient)
        }
    }
    public static func rowOf(_ r: HeldRow) -> SiteRow { SiteRow(r.scope, r.code, r.name, r.qty, r.total, r.note, pickFirst: r.pickFirst) }

    /** An earlier try whose invoice went in unseen: every row of the held dispense is in the pending invoice. */
    public static func heldDone(_ p: Prepared, _ rows: [SiteRow], _ date: Day) -> Bool {
        p.hasPending && !rows.isEmpty && alreadyOnPage(rows, p.pendingLines, date).count == rows.count
    }

    /** The start of a held dispense: its own rows already on the page are an earlier try of it, not rows from before. */
    public static func heldStart(_ p: Prepared, _ rows: [SiteRow], _ date: Day) -> Prepared {
        var q = p
        for (_, line) in alreadyOnPage(rows, p.savedBefore, date) { if let i = q.savedBefore.firstIndex(of: line) { q.savedBefore.remove(at: i) } }
        return q
    }

    /** Said, never stopped: the second dispense before its day, or a kidney month the patient already had. [held]: the dates kept for a closed decree. */
    public static func earlyNotes(_ p: Prepared, _ dates: [Day], _ held: [Day] = []) -> [String] {
        if p.kidney == nil {
            guard p.stage == 2, !p.addToPending, let start = p.context.startDate, let first = dates.min() else { return [] }
            let wait = DecreeRules.daysUntilSecondDispense(start, first)
            return wait > 0 ? ["لسه ميعاد الصرفية التانية ما جاش: فاضل \(wait) يوم"] : []
        }
        let given = savedDates(p.savedBefore + (p.addToPending ? [] : p.pendingLines)) + p.past.filter { !p.addToPending || !$0.pending }.compactMap { $0.dispenseDate } + held
        return Set(dates.map { KidneyRules.month($0) }).intersection(given.map { KidneyRules.month($0) }).sorted()
            .map { "المريض صارف كلى قبل كده في شهر \($0.month)/\($0.year)" }
    }

    /** The page rows [now] show the edit of [old]: one more row than [before] reads as [row], or as many when [old] already did. */
    public static func editShows(_ before: [String], _ now: [String], _ old: String, _ row: SiteRow, _ day: Day) -> Bool {
        var rounded = row; rounded.total = row.total.halfUp(2)
        func hit(_ l: String) -> Bool { savedMatches(l, row, day) || savedMatches(l, rounded, day) }
        return now.filter(hit).count >= before.filter(hit).count + (hit(old) ? 0 : 1)
    }

    /**
     * The line a scanned item belongs to, nil = none: the same item of the same day. [only]: the ticket has the code once, so
     * it is the line of that code whatever its size.
     */
    public static func scannedLine(_ lines: [DraftLine], _ code: String, _ name: String, _ only: Bool, _ today: Day) -> Int? {
        let same = lines.indices.filter { lines[$0].entry.code == code && (lines[$0].date ?? today) == today }
        return same.first { lines[$0].entry.name == name } ?? (only && same.count == 1 ? same[0] : nil)
    }

    /** More packs than the card gives for [months]; nil = within it, or the card does not say. The supplies follow the bottles. */
    public static func overCard(_ l: DraftLine, _ stage: Int, _ months: Int) -> Int? {
        if l.declined || l.unavailable || months <= 0 || l.entry.group == SUPPLY_GROUP { return nil }
        guard let most = (stage == 2 ? l.entry.secondStagePacks : nil) ?? l.entry.packsFor(months), most > 0, l.packs > most else { return nil }
        return most
    }

    /** The site row and its date from a dispense movement's id («d|decree|day|site quantity|total|code|name»). */
    public static func rowOfMovement(_ id: String) -> (SiteRow, Day)? {
        let f = id.split(separator: "|", maxSplits: 6, omittingEmptySubsequences: false).map(String.init)
        guard f.count == 7, let q = Int(f[3]), let t = Decimal(exact: f[4]), let d = Day.parse(f[2]) else { return nil }
        return (SiteRow(DRUG, f[5], f[6], q, t, ""), d)
    }

    static func dateForms(_ d: Day) -> [String] {
        [d.iso, String(format: "%02d-%02d-%04d", d.day, d.month, d.year), String(format: "%02d/%02d/%04d", d.day, d.month, d.year)]
    }

    /** A saved decree-page row is this row: same total, date and quantity. */
    public static func savedMatches(_ line: String, _ r: SiteRow, _ date: Day) -> Bool {
        let l = plain(line)
        if !dateForms(date).contains(where: { l.contains($0) }) { return false }
        if !Rx("(^|\\s)\(r.qty)(\\s|$)").contains(l) { return false }
        return costRe.findAll(l).contains { Decimal(exact: $0.groups[1]) == r.total }
    }

    /** nil = saved; otherwise the reason and whether حفظ was already pressed (then never repeated). */
    private static func saveRow(_ site: SiteGateway, _ p: Prepared, _ scope: String, _ r: SiteRow, _ date: Day, _ h: Hooks, _ step: (Int) -> Void) async -> (String, Bool)? {
        let tag = "\(r.name) (\(r.code))"
        if !(await site.open(p.decreeHref)) { return ("تعذر فتح صفحة القرار قبل \(r.name)", false) }
        step(1)
        guard let before = await site.savedLines() else { return ("\(tag): صفحة القرار ما ظهرتش كاملة، فما دخلش على الموقع", false) }
        let same = before.filter { savedMatches($0, r, date) }.count
        if !(await site.openModal(scope)) {
            return ("تعذر فتح نافذة \(windowName(scope)) لـ \(r.name)\(site.siteMessage().map { " — الموقع قال: \($0)" } ?? "")", false)
        }
        step(2)
        if !(await site.search(scope, r.code)) { return ("\(tag): الكود مش موجود في \(windowName(scope))", false) }
        step(3)
        if let why = await site.fill(scope, r, date.iso) { return ("\(tag): \(why)", false) }
        step(4)
        if !(await h.onSaving(r, same)) { return ("\(tag): الموبايل ما قدرش يسجل الصنف للجرد (المساحة مليانة؟)، فما دخلش على الموقع", false) }
        if !(await site.add(scope)) { await h.onDropped(r); return ("\(tag): إضافة ما اتحسبتش (الرقم على الزرار ما زادش)", false) }
        step(5)
        let reloaded = await site.save(scope)
        // saved = one more row of this date, quantity and total on the page; حفظ is never pressed a second time
        var now = before
        for i in 0..<CONFIRM_TRIES {
            if i == (reloaded ? CONFIRM_TRIES / 4 : 0) { _ = await site.open(p.decreeHref) }
            if let l = await site.savedLines() { now = l }
            if now.filter({ savedMatches($0, r, date) }).count > same { step(ROW_STEPS); return nil }
            await site.pause(CONFIRM_EVERY_MS)
        }
        return (now.count > before.count ? "\(tag): اتضاف صف على الموقع بس التاريخ أو الكمية أو الإجمالي مش مطابق؛ راجع الموقع"
                                          : "\(tag): الصنف ما ظهرش على الموقع بعد «حفظ»؛ راجع الموقع", true)
    }
    static let UNREADABLE = "صفحة القرار ما ظهرتش كاملة، فما دخلتش حاجة؛ اتأكد من النت ودوس «كمّل»"
    static let CONFIRM_TRIES = 20
    static let CONFIRM_EVERY_MS = 500

    static func windowName(_ scope: String) -> String { scope == DRUG ? "صرف دواء" : (scope == PROC ? "إجراء طبي" : "المستلزمات الطبية") }

    /** /smc/DecreeTreatmentProcedure/Create/<id> → /smc/HospDecreeReceipts/Index/<id> */
    public static func invoicesHrefFor(_ decreeHref: String) -> String {
        Rx(#"/DecreeTreatmentProcedure/Create/(\d+)"#).find(decreeHref).map { "/smc/HospDecreeReceipts/Index/\($0.groups[1])" } ?? ""
    }

    /** Parses SMC.readInvoicesList() JSON → number of earlier invoices, or nil when the table is missing. */
    public static func parseInvoiceCount(_ json: String) -> Int? {
        guard let o = MiniJson.parseOrNull(json), o.isObj, o["present"].isTrue, let c = o["count"].double else { return nil }
        return Int(c)
    }
}
