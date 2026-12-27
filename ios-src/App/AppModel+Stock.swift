import Foundation

/**
 * الجرد in the dispense (port of MainActivity's stock part): each row the site saved is taken off the custody at once,
 * a cancelled or edited row gives its strips back, and آخر القرارات / the held closed decrees are shared on the sheet.
 * Movement ids match Android character for character, or a row would be taken off twice.
 */
extension AppModel {
    var stock: StockSync { StockSync.shared }

    func custodyOf(_ p: Prepared) -> Custody { p.kidney != nil ? .KIDNEY : .NAFAQA }
    func decreeIdOf(_ href: String) -> String? { Rx(#"/Create/(\d+)"#).find(href)?.groups[1] }
    /** Movement id of a dispensed row: decree, dispense date, site quantity and total first, so a cancel found by those finds it. */
    func stockIdPrefix(_ decree: String, _ day: Day, _ qty: Int, _ total: Decimal) -> String { "d|\(decree)|\(day.iso)|\(qty)|\(total.fixed(2))|" }

    /** What the custody holds of [e] (only once its opening balance is in), with its unit, and whether [packs] is more than that. */
    func stockBalance(_ e: CardEntry, packs: Int) -> (text: String, short: Bool)? {
        guard stock.configured, let p = prepared else { return nil }
        let c = custodyOf(p)
        guard let b = Stock.balances(stock.all, c)[Stock.keyFor(e.code, e.name, stock.all, stock.items, c)] else { return nil }
        let per = Stock.unitsPerPack(c, e.code, e.unitsPerStrip)
        let n = per == e.unitsPerStrip ? packs : packs * e.unitsPerStrip
        return ("الرصيد \(b) \(Stock.defaultUnit(per))", n > b)
    }

    // MARK: sheet sync while the app is open

    /** The card, the shared lists and الجرد: the same on every phone; what a colleague saves shows here every 2 minutes. */
    func keepShared() {
        Task {
            self.shareLocalLists()
            if await CardStore.share() == .CONFLICT { self.cardConflictNote() }
            _ = await self.stock.refresh()
            self.stockTick += 1
            while true {
                await sleep(120)
                if self.busy { continue }
                let card = await CardStore.share()
                if card == .CONFLICT { self.cardConflictNote() }
                if card == .GOT || card == .CONFLICT { self.refreshPrices() }
                let changed = await self.stock.refreshIfOlder(30)
                if changed || card == .GOT || card == .CONFLICT { self.stockTick += 1 }
            }
        }
    }

    /** An edit made on an older copy of the card was refused: said on whatever screen is open. */
    func cardConflictNote() { ask("الكارت اتعدّل", "الكارت اتعدّل من موبايل تاني فجبت الجديد. لو تعديلك مش فيه اعمله تاني", [DialogButton(label: "تمام")]) }

    /** Build 1 kept آخر القرارات and the held decrees on this phone: they go up to the shared lists once. */
    private func shareLocalLists() {
        let d = UserDefaults.standard
        let h = d.string(forKey: "history"), c = d.string(forKey: "held")
        if h == nil && c == nil { return }
        var up: [String: String] = [:]
        for e in DecreeHistory.decode(h ?? "") { up["h|\(e.decree)"] = DecreeHistory.encode([e]) }
        for e in ClosedWatch.decode(c ?? "") { up["c|\(e.decree)"] = ClosedWatch.encode([e]) }
        if stock.stage(up.filter { stock.value($0.key) == nil }) { d.removeObject(forKey: "history"); d.removeObject(forKey: "held") }
    }

    /** Last month's report while nobody has sent it yet: every phone shows it, or nil. */
    var monthEndDue: YearMonth? {
        let last = YearMonth(Day.today()).minusMonths(1)
        return stock.value("reported|\(last)") == nil && stock.all.contains { YearMonth($0.day) == last } ? last : nil
    }

    func askName(_ then: @escaping () -> Void = {}) {
        show(Prompt(title: "اسمك", placeholder: "هنا هتكتب اسمك؛ بيظهر جنب شغلك", text: Names.by, number: false, ok: { n in
            let t = n.trimmedK
            if !t.isEmpty { Names.by = t; self.stockTick += 1; then() }
        }, cancel: {}))
    }

    /**
     * Ticket number from the sheet: the first ticket of a day after a day with less than 5 asks whether to go on with
     * yesterday's numbers. The number can be changed by hand; offline it is typed or left empty. nil = no number.
     */
    func askTicket(_ c: Custody, _ kind: String, _ day: Day) async -> Int? {
        var answer = await stock.ticket(c, kind, day)
        if let y = answer?.askYesterday {
            let decide: String = await withCheckedContinuation { k in
                ask("أرقام التذاكر", "امبارح كان \(y) تذكرة بس. تكمل على أرقام امبارح ولا تبدأ من 1؟", [
                    DialogButton(label: "أكمل على امبارح") { k.resume(returning: "continue") },
                    DialogButton(label: "أبدأ من 1") { k.resume(returning: "new") },
                ])
            }
            answer = await stock.ticket(c, kind, day, decide: decide)
        }
        let suggested = answer?.ticket
        return await withCheckedContinuation { k in
            show(Prompt(title: kind == "POOR" ? "رقم تذكرة غير القادرين" : "رقم التذكرة",
                            message: suggested.map { "الرقم من الشيت: \($0). اكتبه على التذكرة" } ?? (stock.refused.map { "الشيت رفض (\($0)): اكتب الرقم بإيدك أو سيبه فاضي" } ?? "مفيش نت: اكتب الرقم بإيدك أو سيبه فاضي"),
                            placeholder: "هنا رقم التذكرة؛ فاضي = من غير رقم", text: suggested.map { String($0) } ?? "",
                            ok: { k.resume(returning: Int(ArabicDigits.normalize($0))) }))
        }
    }

    // MARK: rows saved on the site

    func stockDecree(_ p: Prepared) -> String { decreeIdOf(p.decreeHref) ?? decreeKey(p) }

    /** The decree's ticket number of today: the one it has, or asked for now. */
    func dayTicket(_ decree: String, _ c: Custody) async -> Int? {
        let day = Day.today()
        if let t = Stock.ticketOf(stockTickets, decree, day) { return t }
        let t = await askTicket(c, "N", day)
        if let t { stockTickets = Stock.withTicket(stockTickets, decree, day, t) }
        return t
    }

    /** كلى: the ticked items leave الجرد. nil = «رجوع», offered only with [back]. */
    func tick(_ names: [String], _ on: [Bool], back: Bool) async -> [Bool]? {
        await withCheckedContinuation { (k: CheckedContinuation<[Bool]?, Never>) in
            show(Prompt(title: "الكلى: علّم على اللي يتخصم من الجرد", ok: { _ in }, cancel: back ? { k.resume(returning: nil) } : nil,
                        ticks: names, on: on, okTicks: { k.resume(returning: $0) }))
        }
    }

    /**
     * The save hooks with each row the site saved taken off الجرد at once, invoice or not. The day's ticket number is asked
     * first, and the same decree keeps it that day. Returns the hooks and the ticket, for آخر القرارات.
     * [taken] are off الجرد already. كلى: عبودة ticks which of the rest leave it (27/12); what was left out stays so for «كمّل».
     */
    func stockHooks(_ p: Prepared, _ rows: [SiteRow], _ dispensed: Day, taken: Set<SiteRow> = []) async -> (DispenseFlow.Hooks, Int?) {
        var h = hooks()
        // the كشف is no stock item
        let asked = stock.configured ? rows.filter { $0.scope != DispenseFlow.PROC && !taken.contains($0) } : []
        if p.kidney != nil && !asked.isEmpty {
            let on = await tick(asked.map { r in "\(r.name): \(r.qty)" + (r.date.map { " · \($0.day)/\($0.month)" } ?? "") }, asked.map { !notTaken.contains($0) }, back: false) ?? []
            notTaken = Set(zip(asked, on).filter { !$0.1 }.map { $0.0 })
        } else { notTaken = [] }
        let out = Set(asked).subtracting(notTaken)
        if out.isEmpty { return (h, nil) }
        let t = await dayTicket(stockDecree(p), custodyOf(p))
        h.onSaving = { row, before in
            await MainActor.run { !out.contains(row) || self.stock.saving(self.movementOf(p, row, t, dispensed), before) }
        }
        h.onDropped = { row in
            await MainActor.run { if out.contains(row) { self.stock.notSaved(self.movementOf(p, row, t, dispensed).id) } }
        }
        h.onSaved = { row in
            await MainActor.run {
                if !out.contains(row) { return }
                if !self.stock.saved(self.movementOf(p, row, t, dispensed)) { self.log("الجرد: \(row.name) اتحفظ على الموقع، بس الموبايل ما قدرش يسجله (المساحة مليانة؟)") }
                self.stockTick += 1
            }
        }
        return (h, t)
    }

    func stockFlush() {
        Task { if !(await self.stock.flush()) { self.log("الجرد: الصرفة اتسجلت على الموبايل وهتترفع لما النت يرجع") }; self.stockTick += 1 }
    }

    /** نفقة: deducted on the day it is entered, even with an older dispense date; كلى: on the dispense date of each row. */
    func movementOf(_ p: Prepared, _ row: SiteRow, _ ticket: Int?, _ dispensed: Day) -> Movement {
        movementOf(stockDecree(p), custodyOf(p), p.context.patientName.trimmedK, row, ticket, dispensed)
    }
    func movementOf(_ decree: String, _ c: Custody, _ patient: String, _ row: SiteRow, _ ticket: Int?, _ dispensed: Day) -> Movement {
        let lineDay = row.date ?? dispensed
        let e = CardTable.findAll(row.code).first { $0.name == row.name } ?? CardTable.find(row.code)
        let units = Stock.unitsPerPack(c, row.code, e?.unitsPerStrip ?? 1)
        let base = stockIdPrefix(decree, lineDay, row.qty, row.total) + "\(row.code)|\(row.name)"
        return Movement(base,
                        c == .KIDNEY ? lineDay : Day.today(), c, Stock.keyFor(row.code, row.name, stock.all, stock.items, c), row.name,
                        Stock.defaultUnit(units), .OUT, Stock.packs(row.qty, units), ticket: ticket, by: Names.by, at: StockSync.now(),
                        // البيومين: the patient's name beside its ticket in the تمهيدي
                        patient: row.code == Stock.ALBUMIN ? patient : "")
    }

    /** The app closed right after «حفظ»: the decree's own rows say whether the item went in, so الجرد follows the site. */
    func settleSaving(_ p: Prepared, then: @escaping () -> Void = {}) {
        let decree = decreeIdOf(p.decreeHref) ?? decreeKey(p)
        let marked = stock.saving.filter { $0.move.id.hasPrefix("d|\(decree)|") }
        if marked.isEmpty { then(); return }
        // rows that could not be read say nothing: the marks wait for the next time the decree opens
        if p.linesUnread { log("صرفة وقفت وقت الحفظ: الأصناف ما اتقرتش، فالجرد لسه مستني. افتح القرار تاني"); then(); return }
        let page = p.savedBefore + p.pendingLines
        let there = marked.filter { s in
            DispenseFlow.rowOfMovement(s.move.id).map { row, day in page.filter { DispenseFlow.savedMatches($0, row, day) }.count > s.before } ?? false
        }
        let missing = marked.filter { s in !there.contains { $0.move.id == s.move.id } }
        let written = there.map { stock.saved($0.move) } + missing.map { stock.notSaved($0.move.id) }
        if !there.isEmpty { Task { await self.stock.flush() } }
        stockTick += 1
        let text = [
            written.contains(false) ? "⚠ الموبايل ما قدرش يسجل ده (المساحة مليانة؟). فضّي مساحة وافتح القرار تاني." : nil,
            there.isEmpty ? nil : (written.contains(false) ? "موجود على الموقع:\n" : "اتحفظ على الموقع واتخصم من الجرد:\n") + there.map { "• \($0.move.name)" }.joined(separator: "\n"),
            missing.isEmpty ? nil : "مش ظاهر على الموقع، فما اتخصمش من الجرد:\n" + missing.map { "• \($0.move.name)" }.joined(separator: "\n"),
        ].compactMap { $0 }.joined(separator: "\n\n")
        log("صرفة وقفت وقت الحفظ: " + text.replacingOccurrences(of: "\n", with: " "))
        ask("صرفة وقفت وقت الحفظ", text, [DialogButton(label: "تمام") { then() }])
    }

    /** A saved row cancelled from the app gives its strips back (found by decree, date, quantity and total). */
    func restock(_ href: String, _ cells: [String]) async {
        let line = cells.joined(separator: " · ")
        if !stock.configured || cells.isEmpty || DispenseFlow.isExam(line) { return }
        guard let decree = decreeIdOf(href), let day = DispenseFlow.savedDates([line]).first,
              let qty = cells.getOrNull(1).flatMap({ Rx(#"\d+"#).find(ArabicDigits.toAscii($0)).flatMap { Int($0.value) } }) else { notGivenBack(line); return }
        await giveBack(stockIdPrefix(decree, day, qty, DispenseFlow.savedTotal([line])), line)
    }

    private func notGivenBack(_ line: String) {
        let name = AppModel.savedCells(line).first ?? ""
        ask("الجرد ما اتغيّرش", "الموقع اتعدّل، بس ما لقيتش حركة الصنف في الجرد:\n\(name)\n\nلو كان مخصوم، رجّعه من شاشة الجرد.", [DialogButton(label: "تمام")])
    }

    private func giveBack(_ prefix: String, _ line: String, _ replace: ((Movement) -> Movement)? = nil) async {
        // a row taken back from «سجل الحركات» is no longer there to give back
        let all = Stock.live(stock.all), ids = Set(all.map { $0.id })
        let found = all.filter { $0.id.hasPrefix(prefix) && !ids.contains("rev|\($0.id)") }
        var pick = found.first
        // the site row carries no item code: two items of one decree with the same date, quantity and total look the same
        if Set(found.map { $0.key }).count > 1 {
            pick = await withCheckedContinuation { (c: CheckedContinuation<Movement?, Never>) in
                ask("أنهي صنف في الجرد؟", "أكتر من صنف بنفس التاريخ والكمية والإجمالي. الصف على الموقع:\n\(line)",
                    found.map { m in DialogButton(label: m.name) { c.resume(returning: m) } } + [DialogButton(label: "مش عارف، سيب الجرد", role: .cancel) { c.resume(returning: nil) }])
            }
            if pick == nil { return }
        }
        guard let orig = pick else { notGivenBack(line); return }
        let at = StockSync.now()
        var rev = orig; rev.id = "rev|\(orig.id)"; rev.qty = -orig.qty; rev.at = at
        var rows = [rev]
        if var n = replace?(orig) { n.id = Stock.idFor(n.id, stock.all + [rev]); n.at = at + 1; rows.append(n) }
        if await stock.add(rows) == .NOT_SAVED { log("الجرد: الموقع اتعدّل، بس الموبايل ما قدرش يسجل التعديل في الجرد (المساحة مليانة؟)؛ عدّل \(orig.name) من شاشة الجرد") }
        stockTick += 1
    }

    /** A row edited from the app: the old strips come back and the new quantity goes out, under the row's new date and total. */
    func restockEdit(_ href: String, oldDate: String, oldQty: String, oldTotal: String, qty: String, total: String, date: Day?) async {
        guard stock.configured, let decree = decreeIdOf(href), let day = InvoiceEdit.parseDate(oldDate),
              let oq = Int(ArabicDigits.normalize(oldQty)), let nq = Int(ArabicDigits.normalize(qty)),
              let ot = Decimal(exact: ArabicDigits.normalizeDecimal(oldTotal)), let nt = Decimal(exact: ArabicDigits.normalizeDecimal(total)) else { return }
        let newDay = date ?? day
        if oq == nq && ot == nt && newDay == day { return }
        let prefix = stockIdPrefix(decree, day, oq, ot)
        await giveBack(prefix, "\(oq) · \(ot.plain) ج · \(day.dmy)") { orig in
            let code = orig.key.before("|")
            let units = Stock.unitsPerPack(orig.custody, code, (CardTable.findAll(code).first { $0.name == orig.name } ?? CardTable.find(code))?.unitsPerStrip ?? 1)
            var n = orig; n.id = self.stockIdPrefix(decree, newDay, nq, nt) + orig.key
            if nq != oq { n.qty = Stock.packs(nq, units) }
            if orig.custody == .KIDNEY { n.day = newDay }
            return n
        }
    }

    // MARK: saves that were cut

    /** Decrees whose save was cut (the app closed or the net dropped): opening one settles its الجرد. */
    var unsettled: [String] { stock.saving.compactMap { $0.move.id.components(separatedBy: "|").getOrNull(1) }.distinctK() }

    /** The card changed on the sheet: the open dispense takes its new prices, unless its save has started. */
    func refreshPrices() {
        if screen != .dispense || saving || runReport != nil || lines.isEmpty { return }
        var changed = false
        for i in lines.indices {
            guard let e = CardTable.findAll(lines[i].entry.code).first(where: { $0.name == lines[i].entry.name }), e != lines[i].entry else { continue }
            lines[i].entry = e; changed = true
        }
        if changed { reviewRows = nil; autoDistribute(lines.map { $0.packs }); log("أسعار الكارت اتحدّثت؛ راجع الكميات") }
    }

    /** Back on the screen after being away: what colleagues saved meanwhile. */
    func cameBack() {
        if busy || screen == .login { return }
        Task { if await self.stock.refreshIfOlder(60) { self.stockTick += 1 } }
    }
}

extension AppModel {
    /** Says once that the الجرد or card file on this phone was unreadable when it was opened. */
    func warnDamaged() {
        let what = [stock.damaged ? "الجرد" : nil, CardStore.damaged ? "كارت الأصناف" : nil].compactMap { $0 }
        if what.isEmpty { return }
        stock.damaged = false; CardStore.damaged = false
        ask("⚠ ملف تالف على الموبايل", "ملف \(what.joined(separator: " و")) على الموبايل ده ما اتقراش كله. الملف التالف متشال على جنب وما اتمسحش، واللي على الشيت هينزل لوحده مع النت.\n\n" +
            "أي حاجة اتسجلت هنا ولسه ما اترفعتش ممكن تكون ناقصة: راجع آخر حركات في الجرد وبلّغ عبودة.", [DialogButton(label: "تمام")])
    }
}
