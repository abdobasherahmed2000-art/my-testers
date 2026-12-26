import Foundation

/** Port of InventoryActivity's actions (الجرد): movements to the shared sheet, reports as PDF. The screens are in InventoryViews. */
extension AppModel {
    static let DEFAULT_HEADER = ["مديرية تجريبية", "إدارة تجريبية", "مستشفى تجريبي"]
    /** Right, middle, left, as on the paper. */
    static let DEFAULT_SIGNS = ["القائم", "كبير الصيادلة", "مدير المستشفى"]

    func added(_ r: StockSync.Added, _ word: String = "اتسجل") {
        switch r {
        case .SENT: log("\(word) ✓")
        case .WAITING: log("\(word) على الموبايل؛ هيترفع لما النت يرجع")
        case .NOT_SAVED: ask("ما اتسجلش", "⚠ الموبايل ما قدرش يحفظ (المساحة مليانة؟). فضّي مساحة وسجّل تاني", [DialogButton(label: "تمام")])
        }
        stockTick += 1
    }

    /** Numbers typed and not recorded: leaving them asks first. */
    func leaveTyped(_ typed: [String: String], _ go: @escaping () -> Void) {
        if typed.values.allSatisfy({ $0.isBlankK }) { go(); return }
        ask("العدد اللي كتبته لسه ما اتسجلش", "لو كمّلت هيضيع.", [DialogButton(label: "رجوع للعدد", role: .cancel), DialogButton(label: "كمّل من غيره", role: .destructive) { go() }])
    }

    /** The sheet's items of this custody first, then the card's (same key = same item). */
    func stockChoices(_ c: Custody) -> [StockItem] {
        let listed = Stock.items(stock.all, stock.items, c)
        // keyFor, as the dispense uses: a card item linked to a الجرد item is that item, not a second one in «قطعة»
        let card = CardTable.entries.map { StockItem(Stock.keyFor($0.code, $0.name, stock.all, stock.items, c), c, $0.name, Stock.defaultUnit($0.unitsPerStrip)) }
        return (listed + card).distinctBy { $0.key }
    }

    /**
     * One save, one ticket for صرف يدوي / غير القادرين. صرف يدوي of الكلى may have none (heparin and saline of the dialysis
     * sessions), so no number is taken from the sheet for them. [then] runs only when it was kept on the phone.
     */
    func record(_ type: Move, _ c: Custody, _ lines: [(StockItem, Int)], day: Day, back: @escaping () -> Void = {}, then: @escaping () -> Void = {}) {
        if Names.by.isBlankK { askName { self.record(type, c, lines, day: day, back: back, then: then) }; return }
        let bal = Stock.balances(stock.all, c)
        let early = type == .IN ? lines.map { $0.0 }.filter { bal[$0.key] == nil }.distinctBy { $0.key } : []
        var text = type == .MANUAL || type == .POOR ? shortText(c, lines)
            : type == .OPEN ? lines.compactMap { i, q in bal[i.key].flatMap { $0 == q ? nil : "\(i.name): رصيده دلوقتي \($0) \(i.unit)، وهيبقى \(q)" } }.joined(separator: "\n")
            : early.map { "\($0.name): لسه مفيش رصيد افتتاحي، فالوارد ده هيتسجل بس مش هيتحسب في الجرد" }.joined(separator: "\n")
        #if UPA
        if type == .IN { text = [text, UpaHook.repeated(c, lines, day)].filter { !$0.isEmpty }.joined(separator: "\n") }
        #endif
        warnThen(text, back: back) { self.saveMoves(type, c, lines, day: day, then: then) }
    }

    /** More than the balance is said before it is saved, and can go on (as Android 1.6.39). */
    private func shortText(_ c: Custody, _ lines: [(StockItem, Int)]) -> String {
        Stock.short(Stock.balances(stock.all, c), lines).map { "\($0.0.name): الرصيد \($0.1) \($0.0.unit) بس، والكمية أكتر منه" }.joined(separator: "\n")
    }
    private func warnThen(_ text: String, back: @escaping () -> Void = {}, _ go: @escaping () -> Void) {
        if text.isEmpty { go() } else { ask("تكمّل؟", text, [DialogButton(label: "كمّل", action: go), DialogButton(label: "رجوع", role: .cancel, action: back)]) }
    }

    private func saveMoves(_ type: Move, _ c: Custody, _ lines: [(StockItem, Int)], day: Day, then: @escaping () -> Void) {
        jobWhenFree {
            var ticket: Int? = nil
            if type == .MANUAL && c == .KIDNEY {
                let has: Bool = await withCheckedContinuation { k in
                    self.ask("رقم التذكرة", "الصرفة دي ليها تذكرة؟", [DialogButton(label: "أيوه، ليها تذكرة") { k.resume(returning: true) },
                                                                    DialogButton(label: "لأ (جلسات الغسيل)") { k.resume(returning: false) }])
                }
                if has { ticket = await self.askTicket(c, "N", day) }
            } else if type == .MANUAL { ticket = await self.askTicket(c, "N", day) }
            else if type == .POOR { ticket = await self.askTicket(c, "POOR", day) }
            let at = StockSync.now()
            let ms = lines.enumerated().map { k, l in
                Movement("\(type.rawValue)|\(c.code)|\(l.0.key)|\(day.iso)|\(at)|\(k)", day, c, l.0.key, l.0.name, l.0.unit, type, l.1,
                         ticket: ticket, by: Names.by, at: at + Int64(k))
            }
            let r = await self.stock.add(ms)
            self.added(r)
            if r != .NOT_SAVED { then() }
        }
    }

    /** الشهر الأول (method «ب»): month-opening balance + وارد so far + actual count today; منصرف so far = the difference. */
    func firstMonth(_ c: Custody, _ item: StockItem, open o: Int, incoming i: Int, count n: Int) {
        let today = Day.today(), at = StockSync.now(), first = YearMonth(today).atDay(1)
        var base = "first|\(c.code)|\(item.key)|\(today.iso)|"
        // entered again the same day: the new numbers take the place of the old ones
        let old = Stock.live(stock.all).filter { $0.id.hasPrefix(base) }
        if stock.all.contains(where: { $0.id.hasPrefix(base) }) { base += "\(at)|" }
        var ms = old.map { Stock.voidOf($0, by: Names.by, at: at) } + [Movement(base + "open", first, c, item.key, item.name, item.unit, .OPEN, o, by: Names.by, at: 0)]
        if i != 0 { ms.append(Movement(base + "in", today, c, item.key, item.name, item.unit, .IN, i, by: Names.by, at: at)) }
        ms.append(Movement(base + "count", today, c, item.key, item.name, item.unit, .COUNT, n, by: Names.by, at: at + 1))
        jobWhenFree { self.added(await self.stock.add(ms)) }
    }

    /** [qty] nil = take the movement back; otherwise the same movement with the new quantity takes its place. */
    func changeMove(_ m: Movement, _ qty: Int?) {
        if Names.by.isBlankK { askName { self.changeMove(m, qty) }; return }
        jobWhenFree {
            let at = StockSync.now()
            var rows = [Stock.voidOf(m, by: Names.by, at: at)]
            if let q = qty { var n = m; n.id = "\(m.id)|e\(at)"; n.qty = q; n.by = Names.by; rows.append(n) }
            self.added(await self.stock.add(rows), "اتعدّل")
        }
    }

    func moveLine(_ m: Movement) -> String {
        "\(StockPdf.dayName(m.day)) · \(m.qty < 0 ? "رجوع صرف" : m.type.label) · \(m.qty) \(m.unit)" + (m.ticket.map { " · تذكرة \($0)" } ?? "") +
            (m.patient.isBlankK ? "" : " · \(m.patient)") + (m.by.isBlankK ? "" : " · \(m.by)")
    }

    /** The movements of one item (of [day] only, if given), newest first; each can be changed or taken back. */
    func movesDialog(_ c: Custody, _ key: String, _ day: Day?) {
        let ms = Stock.live(stock.all).filter { $0.custody == c && $0.key == key && (day == nil || $0.day == day) }
            .sorted { ($0.day, $0.at) > ($1.day, $1.at) }
        guard let first = ms.first else { log("مفيش حركات"); return }
        ask(first.name, "", ms.map { m in DialogButton(label: moveLine(m)) { self.moveMenu(m) } } + [DialogButton(label: "رجوع", role: .cancel)])
    }

    private func moveMenu(_ m: Movement) {
        ask("\(m.name) · \(m.type.label) · \(m.qty) \(m.unit)", "", [
            DialogButton(label: "عدّل الكمية") {
                self.show(Prompt(title: "\(m.name) — الكمية", placeholder: "الكمية الجديدة بالـ\(m.unit)", ok: { t in
                    guard let q = ArabicDigits.whole(t) else { return }
                    let out = m.type == .OUT || m.type == .MANUAL || m.type == .POOR
                    self.warnThen(out && q > m.qty ? self.shortText(m.custody, [(StockItem(m.key, m.custody, m.name, m.unit), q - m.qty)]) : "") { self.changeMove(m, q) }
                }, cancel: {}, wrong: { t in
                    let zero = ArabicDigits.whole(t) == 0 && m.type != .OPEN && m.type != .COUNT && m.type != .CARRY
                    return zero ? "الكمية لازم تكون أكتر من صفر" : ArabicDigits.wholeError(t)
                }))
            },
            DialogButton(label: "امسح الحركة دي", role: .destructive) {
                self.confirm("تمسح الحركة دي؟", "الرصيد والتقارير هيتحسبوا من غيرها، على كل الموبايلات.", yes: "امسح") { self.changeMove(m, nil) }
            },
            DialogButton(label: "رجوع", role: .cancel),
        ])
    }

    // MARK: reports

    func monthsKnown() -> [YearMonth] {
        let all = stock.months.compactMap { YearMonth.parse($0) } + stock.all.map { YearMonth($0.day) } + [YearMonth(Day.today())]
        return Array(Set(all)).sorted(by: >)
    }

    // shared on the sheet since 1.6.31
    var reportHeader: [String] { (0..<3).map { stock.value("header\($0)") ?? AppModel.DEFAULT_HEADER[$0] } }
    var reportSigns: [String] { (0..<3).map { stock.value("sign\($0)") ?? AppModel.DEFAULT_SIGNS[$0] } }

    /** The rows of «المنصرف الشهري»: an item nothing went out of all month is left off the sheet. */
    func monthRows(_ month: YearMonth, _ c: Custody) -> [StatementRow] { Stock.statement(stock.all, stock.items, c, month).filter { $0.out != 0 } }

    func monthReport(_ month: YearMonth, _ c: Custody, _ rows: [StatementRow]? = nil, close: Bool = true) -> URL {
        let doc = StockPdf()
        doc.statement(reportHeader, "المنصرف الشهري لصيدلية \(c.label) عن شهر \(StockPdf.monthName(month))", rows ?? monthRows(month, c), reportSigns, close: close)
        return doc.write("monthly-\(c.code)-\(month)")
    }

    func tamheediFile(_ day: Day, _ c: Custody) -> URL {
        let doc = StockPdf(); doc.newPage()
        doc.text("التمهيدي — \(c.label)", 14, bold: true, align: .center)
        doc.tamheediDay(StockPdf.dayTitle(day), Stock.tamheedi(stock.all, c, day), locked: stock.value(Stock.lockKey(c, day)) != nil)
        return doc.write("tamheedi-\(c.code)-\(day.iso)")
    }

    /** Every day's تمهيدي of the month, one file (month end). */
    func monthTamheedi(_ month: YearMonth, _ c: Custody) -> URL {
        let doc = StockPdf(); doc.newPage()
        doc.text("التمهيدي — \(c.label) — \(StockPdf.monthName(month))", 14, bold: true, align: .center)
        for d in Stock.dispenseDays(stock.all, c, month) {
            doc.tamheediDay(StockPdf.dayTitle(d), Stock.tamheedi(stock.all, c, d), locked: stock.value(Stock.lockKey(c, d)) != nil)
        }
        return doc.write("tamheedi-\(c.code)-\(month)")
    }

    /** «متوسط استهلاك ٤، ٥، ٦ ٢٠٢٦ نفقة»: each item's منصرف in the three months and their average. */
    func averageReport(_ months: [YearMonth], _ c: Custody) -> URL {
        let per = months.map { Stock.monthOut(stock.all, stock.items, c, $0) }
        let items = Stock.items(stock.all, stock.items, c).filter { i in per.contains { $0[i.key] != nil } }
        let doc = StockPdf()
        doc.average("متوسط استهلاك \(months.map { "\($0.month)" }.joined(separator: "، ")) \(months.last!.year) \(c == .NAFAQA ? "نفقة" : "كلى")",
                    months.map { $0.month }, items.map { i in (i.name, per.map { $0[i.key] ?? 0 }) }, reportSigns)
        return doc.write("avg-\(c.code)-\(months.first!)")
    }

    /** بيان المنتفعين: the month's tickets, each counted once, plus what was typed for the days before the app. */
    func beneficiaries(_ month: YearMonth, before: @escaping (YearMonth) -> Void) {
        let b = Stock.beneficiaries(stock.all, month)
        let app = [b.outer, b.inner, b.poor, b.kidney]
        let text = AppModel.BENEF_NAMES.indices.map { i -> String in
            let pre = benefBefore(month, i)
            return "\(AppModel.BENEF_NAMES[i]): \(app[i] + pre)" + (pre > 0 ? "  (منهم \(pre) قبل البرنامج)" : "")
        }.joined(separator: "\n")
        ask("بيان المنتفعين — \(StockPdf.monthName(month))", text, [DialogButton(label: "تمام", role: .cancel), DialogButton(label: "عدد قبل البرنامج") { before(month) }])
    }
    static let BENEF_NAMES = ["منتفعين نفقة خارجي", "منتفعين نفقة داخلي (البيومين)", "غير القادرين", "منتفعين الكلى"]
    func benefBefore(_ month: YearMonth, _ i: Int) -> Int { Int(stock.value("benef|\(month)|\(i)") ?? "") ?? 0 }

    /** Old months are never deleted by themselves; the balances go on to the next month first. */
    func deleteMonth() {
        let now = YearMonth(Day.today())
        let old = stock.months.compactMap { YearMonth.parse($0) }.filter { $0 < now }.sorted()
        if old.isEmpty { log("مفيش شهر قديم"); return }
        ask("مسح شهر قديم", "", old.map { m in DialogButton(label: StockPdf.monthName(m)) {
            self.confirm("تمسح \(StockPdf.monthName(m))؟", "حركات الشهر ده هتتمسح من الشيت، والرصيد بتاع آخره هيتنقل للشهر اللي بعده. بيانه وتمهيديه ومتوسطاته مش هتطلع تاني. نزّل تقريره الأول لو محتاجه.", yes: "امسح") {
                self.job {
                    // the balances carried on must be today's, not those of the last look at the sheet
                    guard await self.stock.refresh() else { self.log("ما اتمسحش: مفيش نت"); return }
                    let carry = Stock.renewCarry(self.stock.all, Custody.allCases.flatMap { Stock.carry(self.stock.all, $0, m, by: Names.by) }, at: StockSync.now())
                    self.log(await self.stock.deleteMonth(m.description, carry: carry) ? "اتمسح ✓" : "ما اتمسحش: مفيش نت، أو مساحة الموبايل مليانة")
                    self.stockTick += 1
                }
            }
        } } + [DialogButton(label: "رجوع", role: .cancel)])
    }

    func stageAndFlush(_ values: [String: String]) {
        if !stock.stage(values) { log("ما اتحفظش على الموبايل"); return }
        stockTick += 1
        Task { await self.stock.flush() }
    }
}
