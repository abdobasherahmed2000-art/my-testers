import SwiftUI

/** As he writes it on the site himself. */
private let REASON = "تم الصرف"

/**
 * One press of «ظبط العهدة دلوقتي». It goes on until both sides are equal, or only he can go on. [did]: what it changed on UPA. [added]: items
 * it gave an opening balance; none gets a second one. [left]: items he took less of than is over, or left at zero on the page of the opening
 * balance. [later]: he left the questions about «وارد» for another time.
 */
@MainActor
final class Run { var did: [Outcome] = [], added: Set<String> = [], left: Set<String> = [], later = false }

/** [units]: what the app proposed; [first]: the pharmacy it goes out of, asked only where both hold it (إبيتين). */
@MainActor
private final class Entry {
    let line: UpaLine, box: UpaBox, units: Int; var first: Depot? = nil
    init(_ line: UpaLine, _ box: UpaBox, _ units: Int) { self.line = line; self.box = box; self.units = units }
}
/** The days from [a] to [b], both counted, within a month. */
private func span(_ a: Day, _ b: Day) -> Int { min(max(a.daysUntil(b) + 1, 1), 31) }

extension UpaModel {
    /** «6 شريط (60 على UPA)»: the app's own unit first, where the number is whole strips of one item. */
    func amount(_ g: UpaGroup, _ units: Int, _ names: [String: StockItem]) -> String {
        guard g.links.count == 1 else { return "\(units) على UPA" }
        let l = g.links[0], unit = names[l.key]?.unit ?? ""
        if l.units == 1 { return "\(units) \(unit)" }
        return units % l.units == 0 ? "\(units / l.units) \(unit) (\(units) على UPA)" : "\(units) على UPA"
    }

    // MARK: ظبط العهدة دلوقتي
    /** UPA made equal to SMC Helper now, whatever went out and when; the same after «قفل اليوم». [read]: both sides were read just now. */
    func matchNow(read: Bool = false) {
        if store.pending != nil { return checkPending() }
        if store.start(custody) == nil && !store.start(custody, today) { return toast("الموبايل ما قدرش يحفظ") }
        let go: Job = { try await self.match(Run()) }
        if read { work(go) } else { both(go) }
    }
    /** «يعمل ريفيجن هنا وهنا»: both sides read again and compared item by item. */
    func reviewNow(_ open: Bool = false) { both { try await self.looked(); self.matchPage(open) } }
    private func both(_ then: @escaping Job) {
        work { self.step("بقرا الرصيد على الناحيتين"); try await self.reload(again: { self.work(then) }) { if self.rows != nil { try await then() } } }
    }

    /** What only he can tell of each of [ls], as far as the [permits] that were read show it. */
    private func maybe(_ ls: [UpaLine], _ permits: [Goodies]) -> [UpaGroup: Maybe] {
        let bal = Stock.balances(sync.all, custody), stock = Set(items.keys)
        return Dictionary(ls.map { ($0.group, Upa.maybe($0, sync.all, custody, permits, store.told, store.log, bal, stock)) }) { a, _ in a }
    }
    /** Both sides may be equal only through an expired batch that left UPA and is counted here still. */
    private func gone(_ l: UpaLine, _ m: Maybe) -> Bool { m.emptied > 0 && !l.already(today, m) }
    /** Why nothing is taken off [l] (Maybe.shared). */
    private func sharing(_ l: UpaLine, _ names: [String: StockItem]) -> String {
        Upa.unknown(l, Stock.balances(sync.all, custody), Set(names.keys)).map { names[$0]?.name ?? $0 }.joined(separator: " و") +
            " بنفس الرقم على UPA ومالوش رصيد افتتاحي في البرنامج، فاللي على UPA ممكن يبقى بضاعته. اكتب رصيده الافتتاحي في «الجرد» الأول، ولو مالكش منه حاجة اكتب صفر"
    }
    private func marks(_ ls: [UpaLine]) -> [Recorded] { let at = StockSync.now(); return ls.flatMap { l in l.parts.map { Recorded(custody, $0.day, $0.key, $0.units, at) } } }

    /** One round: the permits first, then what UPA holds over the app, his questions, and what UPA lacks. After each step on UPA the next round looks at both sides again. */
    func match(_ run: Run) async throws {
        if rows == nil { return home() }
        let b = try await looked(); var ls = lines(); let names = items
        // goods that one side has and the other does not yet look like a difference, and nothing done on UPA has an undo
        var ps: [Goodies]? = nil
        if b.read { ps = ls.contains { !$0.same || $0.due > 0 } ? try await recentPermits() : [] }
        guard var permits = ps else {
            return page("ظبط العهدة", { self.home() }) { box in
                box.note(run.did.isEmpty ? "ما ظبطتش حاجة" : "اللي فات اتسجل، بس ما قدرتش أراجع الناحيتين", .orange, 17, bold: true)
                box.note("لازم أشوف الأذونات والشيت الأول. بضاعة اتستلمت على UPA ومش وارد في الجرد بتبان زيادة، والاستهلاك مالوش رجوع.", .primary, 15)
                for s in (news[custody] ?? []) where s.hasPrefix("⚠") { box.note(s, .orange, 14) }
                box.main("حاول تاني") { self.matchNow() }
            }
        }
        // a new maker's number on its way: UPA names it, and the item it is takes it
        let new = Upa.strange(permits, store.links, custody)
        if !new.isEmpty { try await learn(custody, new); permits = permits.map { ($0.permit, supplied($0.items)) }; ls = lines() }
        let r = reviewed(ls), last = permits
        step("براجع الناحيتين صنف صنف")
        let hold = Upa.held(b.asks, b.twins, store.links, custody), may = maybe(ls, permits), today = self.today
        func held(_ l: UpaLine) -> Bool { l.group.keys.contains(where: hold.contains) }
        // taken off on the site by hand: only the days need their mark. Goods that are here and wait for their permit there look the same
        let coming = Set(permits.filter { !$0.permit.checked }.flatMap { $0.items.map { $0.code } })
        let byHand = marks(ls.filter { l in !held(l) && !l.group.codes.contains(where: coming.contains) && l.already(today, may[l.group]!) })
        if !byHand.isEmpty { _ = store.mark(byHand) }
        // of an item whose goods UPA received and that are not «وارد» here only what went out for sure; of one whose number is another's too nothing
        let open = ls.filter { !held($0) && $0.over(today) > 0 }, shared = open.filter { may[$0.group]!.shared }
        let unseen = open.filter { !may[$0.group]!.shared }.map { ($0.group, Upa.unseen($0, sync.all, custody, permits, store.told)) }.filter { !$0.1.isEmpty }
        let units: (UpaLine) -> Int = { $0.over(today, may[$0.group]!) }
        let takes = Upa.match(ls, hold.union(run.left), today, units: units)
        if !takes.isEmpty {
            let before = store.log.last { $0.kind == .USE && $0.custody == custody }.map { Day.today(Date(timeIntervalSince1970: Double($0.at) / 1000)) }
            let days = span(Upa.waiting(ls).first ?? before ?? YearMonth(today).atDay(1), today)
            let wait = ls.filter { held($0) && $0.over(today) > 0 }.map { name($0.group, names) }.joined(separator: "، ")
            let extra = ls.contains { units($0) > max($0.due, 0) } // more than what went out
            var left: [String] = []
            if !wait.isEmpty { left.append("مش هيتلمسوا لحد ما ترد على الوارد بتاعهم: \(wait)") }
            if !unseen.isEmpty {
                var s = "هيتخصم المنصرف المؤكد بس، والباقي هيفضل، عشان فيه بضاعة اتستلمت على UPA ومش لاقيها وارد هنا:"
                for (g, ds) in unseen { s += "\n• \(name(g, names)): \(ds.map { title($0.permit) }.joined(separator: "، "))" }
                left.append(s)
            }
            if !shared.isEmpty { var s = "مش هيتخصم منهم حاجة:"; for l in shared { s += "\n• \(name(l.group, names)): \(sharing(l, names))" }; left.append(s) }
            if extra && !r.alone.isEmpty { left.append("في البرنامج ومش مربوط على UPA: \(r.alone.map { names[$0.key]?.name ?? $0.key }.joined(separator: "، ")). لو بضاعته داخلة في صنف من اللي فوق، ارجع واربطه الأول") }
            if run.did.isEmpty { home() } // after a round the page of its result stays under the question
            let every = ls
            return review(requests(.USE, takes, REASON, days), every, left.joined(separator: "\n\n"), run) {
                self.page("ظبط عهدة \(self.custody.label)", { self.home() }) { box in
                    let mine = every.filter { l in !held(l) && units(l) > 0 && !l.group.keys.contains(where: run.left.contains) }
                    self.form(box, mine.map { self.entry(box, $0, names, units($0), may[$0.group]!) }, every, days, run)
                }
            }
        }
        if b.questions > 0 && !run.later { return asksPage(run) }
        let need = Upa.lacks(ls, hold.union(run.added).union(run.left), sync.all, custody, last, store.log).filter { x in
            x.lack.rest > 0 && x.line.group.codes.contains { !$0.hasPrefix("g") } && desk.openings.contains(Upa.shelf(x.line, custody).id)
        }
        // goods that no item is linked to may be those that look missing: he links them first
        if !need.isEmpty && r.loose.isEmpty && Upa.strange(last, store.links, custody).isEmpty { openingPage(need, last.flatMap { $0.items }, run) } else { matchPage(run: run) }
    }

    /** The reason and the days under the quantities of [boxes], and the button that sends them. [was]: today's balances that they come from. */
    private func form(_ box: UpaBox, _ boxes: [Entry], _ was: [UpaLine], _ days: Int, _ run: Run? = nil) {
        let note = box.field("سبب الاستهلاك (بيتكتب على UPA)", "مثلاً: تم الصرف", REASON)
        let span = box.qty("المنصرف ده بتاع كام يوم", "عدد الأيام", "\(days)")
        box.main("راجع وسجّل") {
            var takes: [(e: Entry, q: Int)] = []
            for e in boxes { guard let q = self.quantity(e.box, e.line.good(self.today)) else { return self.toast("فيه كمية محتاجة تتصلّح") }; takes.append((e, q)) }
            guard let n = span.whole(), n > 0 else { return self.toast("اكتب عدد الأيام") }
            if note.typed.isEmpty { return self.toast("اكتب سبب الاستهلاك") }
            let qs = self.requests(.USE, takes.flatMap { Upa.pay($0.e.line.parts, $0.e.line.take($0.q, self.today, first: $0.e.first)) }, note.typed, n)
            for t in takes { let keys = Set(t.e.line.group.keys); if t.q < t.e.units { run?.left.formUnion(keys) } else { run?.left.subtract(keys) } } // his word: they are not asked about again
            let names = self.items, none = takes.filter { $0.q == 0 }.map { self.name($0.e.line.group, names) }.joined(separator: "، ")
            if let r = run, qs.isEmpty { return self.work { try await self.match(r) } }
            self.review(qs, was, none.isEmpty ? "" : "من غير كمية، فمش هيتخصم: \(none)", run)
        }
    }

    // MARK: تسجيل المنصرف
    /** [recordPage] once the permits are read: goods of theirs may hide that he took the dispensing off by hand. */
    private func record(_ day: Day) async throws {
        let now = try await looked(); now.permits = try await recentPermits()
        if now.permits != nil { return recordPage(day) }
        page("منصرف \(custody.label) على UPA", { self.home() }) { box in
            box.note("⚠ ما قدرتش أقرا الأذونات. مش هينفع أخصم من غيرها: الاستهلاك مالوش رجوع", .orange, 15); box.main("اقرا تاني") { self.recordPage(day) }
        }
    }

    /** What went out up to [day] and is not on UPA yet, each with the quantity to take off; he reads it, changes what he wants, and sends it. */
    func recordPage(_ day: Day) {
        guard let from = store.start(custody) else { return startPage() }
        guard let b = brought[custody], let ps = b.permits else { return work { try await self.record(day) } }
        let to = Upa.until(day, store.recorded, custody), today = self.today
        page("منصرف \(custody.label) على UPA", { self.home() }) { box in
            if sync.unreadRows > 0 {
                box.note("⚠ \(noSheet). مش هينفع أخصم من غيرهم: الاستهلاك مالوش رجوع", .orange, 15)
                box.main("اقرا تاني") { self.work { try await self.reload(again: { self.recordPage(day) }) { if self.rows != nil { try await self.record(day) } } } }
                return
            }
            let names = items, hold = Upa.held(b.asks, b.twins, store.links, custody), every = lines(to), waiting = Upa.waiting(every), all = lines(), may = maybe(every, ps)
            let now = Dictionary(all.map { ($0.group, $0) }) { a, _ in a }
            // what looks like dispensing may be goods he has not told about yet
            func isAsked(_ l: UpaLine) -> Bool { l.due != 0 && l.group.keys.contains(where: hold.contains) }
            let asked = every.filter(isAsked), free = every.filter { !isAsked($0) }
            func equal(_ l: UpaLine) -> Bool { Upa.equal(l, now[l.group], today, may[l.group]!) }
            box.note(waiting.isEmpty ? "مفيش منصرف مستني لحد \(dm(to)) ✓" : "منصرف \(daysText(waiting))", waiting.isEmpty ? .green : .primary, 17, bold: true)
            box.button("لحد يوم \(dm(to)) — غيّره") { self.pickDay(to) { if $0 < from { self.toast("قبل يوم البداية (\(dm(from)))") } else { self.recordPage(min($0, self.today)) } } }
            let loose = waiting.filter { sync.value(Stock.lockKey(custody, $0)) == nil }
            if !loose.isEmpty { box.note("⚠ لسه مش مقفول: \(loose.map { dm($0) }.joined(separator: "، ")). لو اتصرف فيه حاجة بعد التسجيل هتظهر هنا لوحدها", .orange) }
            if !b.read { box.note("⚠ ما قدرتش أقرا الأذونات أو الشيت. لو فيه وارد مستني ردك، مش هيبان هنا", .orange) }
            if Date().timeIntervalSince(sync.refreshedAt) > 600 { box.note("⚠ الشيت ما ردّش من شوية: صرف الزمايل ممكن يكون ناقص هنا", .orange) }

            if !asked.isEmpty {
                box.card(.orange) { c in
                    c.note("الوارد بتاعهم مستني ردك، فمش هيتخصموا قبله", .orange, 15, bold: true)
                    for l in asked { c.note("• \(name(l.group, names)): \(amount(l.group, l.due, names))", .primary, 14) }
                    c.button("رد دلوقتي") { self.asksPage() }
                }
            }
            let due = free.filter { $0.due > 0 && !equal($0) }.sortedStable { name($0.group, names) < name($1.group, names) }
            let boxes = due.map { l -> Entry in let m = may[l.group]!; return entry(box, l, names, Upa.byDay(l, now[l.group], today, m), m) }
            if !boxes.isEmpty { form(box, boxes, all, max(waiting[0].daysUntil(to) + 1, 1)) }

            let already = free.filter(equal)
            if !already.isEmpty {
                box.card { c in
                    c.note("متساويين على الناحيتين", .green, 15, bold: true)
                    c.note("اتصرفوا في البرنامج ورصيدهم على UPA زي البرنامج، فمش هيتخصموا دلوقتي. لو خصمتهم على الموقع بإيدك، علّمهم")
                    var left = already.map { l in (l: l, row: c.note("• \(name(l.group, names)): \(amount(l.group, l.due, names))", .primary, 14)) }
                    // the other cards keep what he typed; what he did not tick stays here
                    if store.pending == nil {
                        c.button("علّمهم إنهم متسجلين") { [weak c] in self.markHim(left.map { $0.l }) { his in
                            if boxes.isEmpty { return self.recordPage(to) }
                            for x in left where his.contains(x.l) { x.row.hidden = true }
                            left.removeAll { his.contains($0.l) }; if left.isEmpty { c?.hidden = true }
                        } }
                    }
                }
            }
            let over = free.filter { $0.due < 0 }
            if !over.isEmpty {
                box.card(.orange) { c in
                    c.note("صرف اترجع بعد ما اتسجل على UPA", .orange, 15, bold: true)
                    c.note("UPA مابيرجّعش استهلاك، فالكمية دي هتتخصم من أول صرف جاي للصنف")
                    for l in over { c.note("• \(name(l.group, names)): \(amount(l.group, -l.due, names))", .primary, 14) }
                }
            }
            let linked = Set(store.links.filter { $0.custody == custody }.map { $0.key })
            let gone = Stock.live(sync.all).filter { $0.custody == custody && $0.type.isOut && $0.day >= from && $0.day <= to && !linked.contains($0.key) }.groupedK { $0.key }.map { ($0.key, $0.all.sum { $0.qty }) }.filter { $0.1 > 0 }
            if !gone.isEmpty {
                box.card(.orange) { c in
                    c.note("اتصرف ومش مربوط على UPA", .orange, 15, bold: true)
                    for (k, q) in gone { c.note("• \(names[k]?.name ?? k): \(q) \(names[k]?.unit ?? "")", .primary, 14) }
                    c.button("اربطهم") { self.linkPage() }
                }
            }
        }
    }

    /**
     * Dispensing he took off on the site by hand. Both sides are equal too while goods that are in the app wait for their permit on UPA, so
     * what an open permit brings is his to tick.
     */
    private func markHim(_ already: [UpaLine], _ then: @escaping @MainActor ([UpaLine]) -> Void) {
        work {
            guard let ps = try await self.openPermits() else { return self.toast("ما قدرتش أقرا الأذونات، فما علّمتش حاجة. جرّب تاني") }
            let names = self.items, may = self.maybe(already, [])
            var ticks: [UpaBox] = []
            self.dialog("تعلّمهم إنهم متسجلين على UPA؟", yes: "علّمهم", body: { box in
                for l in already {
                    let open = ps.filter { $0.items.contains { l.group.codes.contains($0.code) } }.map { "\($0.permit.id)" }, gone = self.gone(l, may[l.group]!)
                    var s = "\(self.name(l.group, names)): \(self.amount(l.group, l.due, names))"
                    if !open.isEmpty { s += "\n⚠ إذن \(open.joined(separator: " و")) لسه ما اتستلمش على UPA. لو بضاعته متسجلة وارد هنا، ما تعلّمش عليه" }
                    if gone { s += "\n⚠ اتصفّر منه منتهي من UPA. لو المنتهي لسه معدود في البرنامج، اعمل له تسوية في الجرد بدل ما تعلّم عليه" }
                    ticks.append(box.tick(s, open.isEmpty && !gone))
                }
            }, then: {
                let his = zip(already, ticks).filter { $0.1.on }.map { $0.0 }
                self.saved(self.store.mark(self.marks(his))) { then(his) }; return true
            })
        }
    }

    /** One item: what went out, the box with the quantity to take off, and both balances as they will be. [m]: why it may be less. */
    private func entry(_ box: UpaBox, _ l: UpaLine, _ names: [String: StockItem], _ units: Int, _ m: Maybe) -> Entry {
        var made: Entry! = nil
        let today = self.today, dated = l.good(today)
        box.card { c in
            var e: UpaBox! = nil
            c.side({ $0.note(name(l.group, names), .primary, 16, bold: true); $0.note(l.due > 0 ? "اتصرف \(amount(l.group, l.due, names))" : "زيادة على UPA") }) { e = $0.qty("", "الكمية", "\(units)") }
            let entry = Entry(l, e, units); made = entry
            let after = c.note("")
            let show: Act = { [weak e, weak after] in
                guard let b = e, let a = after else { return }
                let left = l.upa - (ArabicDigits.whole(b.text) ?? 0), off = l.app.map { left - $0 }
                if l.upa - left > dated { a.text = "فيه \(dated) بس صالح للصرف على UPA"; a.color = .orange; return }
                var s = "على UPA:\u{200F} \(l.upa) ← \(left)" // without the mark the numbers and the arrow go with the Latin word
                if let o = off, let app = l.app { s += o == 0 ? " · زي البرنامج ✓" : o > 0 ? " · البرنامج \(app): هيفضل على UPA زيادة \(o)" : " · البرنامج \(app): UPA هيبقى أقل بـ \(-o)" }
                else { s += " · مالوش رصيد افتتاحي في البرنامج" }
                a.text = s; a.color = off == 0 ? .green : .orange
            }
            show(); e.changed = show
            let both = Upa.inDate(l.rows, today).map { $0.store }.filter { !$0.main }.distinctK()
            if both.count > 1 { entry.first = Upa.take(l.rows, 1, today).first?.row.store; c.pick(both, entry.first) { entry.first = $0 } }
            if units < l.due { c.note(less(l, names, units, dated, m), .orange) }
        }
        return made
    }
    /** Why less than what went out is proposed. */
    private func less(_ l: UpaLine, _ names: [String: StockItem], _ units: Int, _ dated: Int, _ m: Maybe) -> String {
        if units == dated { return "UPA فيه \(dated) بس صالح للصرف؛ الباقي هيفضل مستني" }
        if m.shared { return sharing(l, names) }
        if (l.app ?? 0) < 0 { return "رصيده في البرنامج تحت الصفر، فمش باين يتخصم منه كام. اظبطه في «الجرد» الأول، أو اكتب الكمية هنا" }
        if !m.there.isEmpty { return "UPA استلم منه \(amount(l.group, m.there.reduce(0, +), names)) ومش لاقيهم وارد هنا، فمش باين المنصرف ده اتخصم ولا لسه. سجّلهم من «الأذونات» الأول، أو اكتب الكمية هنا" }
        if !m.coming.isEmpty && l.left(today, m).count > 1 { return "فيه \(amount(l.group, m.coming.reduce(0, +), names)) منه في إذن لسه ما اتستلمش على UPA، فمش باين إذا كانوا داخلين هنا ولا لأ. لو المنصرف لسه ما اتخصمش، اكتب الكمية هنا" }
        if l.unclear(today, m) { return "فيه منه منتهي، فمش باين من الأرقام إذا كنت خصمت المنصرف على الموقع بإيدك. لو لسه، اكتب الكمية هنا" }
        return "لو اتخصم كل المنصرف، UPA ممكن يبقى أقل من اللي عندك. شوف «راجع الناحيتين» الأول، أو اكتب الكمية بإيدك"
    }
    /** The typed quantity, or nil with the reason on its box. */
    private func quantity(_ e: UpaBox, _ dated: Int) -> Int? {
        guard let q = e.whole(blank: 0) else { return nil }
        if q > dated { e.error = "فيه \(dated) بس صالح للصرف على UPA"; return nil }
        return q
    }

    /** One request for each store, its items under the names he knows. */
    func requests(_ kind: UpaKind, _ takes: [Take], _ note: String, _ days: Int, to: Depot? = nil) -> [UpaRequest] {
        let names = items
        return takes.groupedK { $0.row.store }.map { s, ts in
            UpaRequest(kind, s.custody, s, to, note, days, 0, ts.map { SentLine($0.row.id, UUID().uuidString.lowercased(), $0.row.code, known($0.row.code, $0.row.name, names), $0.row.batch, $0.qty, $0.row.qty, pays: $0.pays) })
        }
    }

    /**
     * Everything that will leave, batch by batch; only «تنفيذ» sends it. [was]: the balances here that the quantities come from, today's; empty
     * when they don't matter. [left]: what stays out of it, and why; [run] goes on after it; [edit]: to change the quantities first.
     */
    func review(_ qs: [UpaRequest], _ was: [UpaLine], _ left: String = "", _ run: Run? = nil, _ edit: Act? = nil) {
        if qs.isEmpty { return toast("مفيش كمية مكتوبة") }
        let byRow = Dictionary((rows ?? []).map { ($0.id, $0) }) { a, _ in a }, sure = Set(UpaMap.links.flatMap { $0.codes })
        var s = "الاستهلاك لما يتنفذ مالوش رجوع على UPA."
        for q in qs {
            s += "\n\nمن \(q.store.label):"
            for l in q.lines {
                let r = byRow[l.row]; s += "\n• \(l.name): \(l.qty) من \(l.before)"
                if let e = r?.exp { let over = Upa.late(e, today); s += " (\(over ? "انتهى" : "ينتهي") \(my(e))" + (over && !(l.pays ?? []).isEmpty ? "، واتصرف قبلها)" : ")") }
                if let x = r, !sure.contains(l.code) { s += "\n   \(en(x.name))" } // linked since: he sees what it is there
            }
        }
        s += "\n\nالسبب: \(qs[0].note) · عن \(qs[0].days) يوم" + (left.isEmpty ? "" : "\n\n\(left)")
        dialog("\(qs.sum { $0.lines.count }) تشغيلة هتتخصم من UPA", s, yes: "تنفيذ الاستهلاك", other: edit.map { ("عدّل الكميات", $0) }, then: { self.send(qs, was, run); return true })
    }

    /** [was]: as in [review]. [run] goes on by itself when all of it is on UPA; what UPA refused is his to read first. */
    func send(_ qs: [UpaRequest], _ was: [UpaLine] = [], _ run: Run? = nil) {
        final class Next { var run: Run? = nil; var k = 0 }
        // the site's page that each kind is done on, and what he calls it
        let (path, what) = qs[0].kind == .MOVE ? (UpaPages.MOVE, "نقل عهدة") : (UpaPages.USE, "تسجيل استهلاك")
        need(path, what) {
            let next = Next()
            self.write(then: { if let r = next.run { try await self.match(r) } }) {
                var out: [Outcome] = []
                // the desk reads UPA's side once more, and the app's is read here: he may have looked at the quantities for a while
                if !was.isEmpty {
                    self.step("بشوف صرف الزمايل")
                    if !(try await self.sheet(30)) { out.append(.notSent("\(self.noSheet). الاستهلاك مالوش رجوع، فما بعتش حاجة قبل ما أشوف صرف الزمايل. جرّب تاني")) }
                    else {
                        let gone = Upa.stale(qs, was, self.lines()), names = self.items
                        if !gone.isEmpty { out.append(.notSent("رصيد البرنامج اتغيّر من ساعة ما راجعت الكميات (صرف اترجع أو وارد اتسجل): \(gone.map { self.name($0, names) }.joined(separator: "، ")). راجع تاني")) }
                    }
                }
                self.desk.step = { [weak self] s in self?.step(s, 100 * next.k / (3 * qs.count)); next.k += 1 }
                if out.isEmpty { for q in qs { let r = await self.desk.send(q); out.append(r); if case .known = r { continue }; break } } // a store whose result is not known stops the ones after it
                self.desk.step = { [weak self] s in self?.step(s) }
                self.resultPage(out, qs.count - out.count) // what happened stays on the screen, also when UPA stops answering now
                self.step("بقرا الرصيد من جديد")
                if !(try await self.refresh()) { return }
                self.resultPage(out, qs.count - out.count, fresh: true)
                if out.count == qs.count && out.allSatisfy({ $0.done }), let r = run { r.did += out; next.run = r }
            }
        }
    }

    func checkPending() {
        write {
            if let q = self.store.pending { self.custody = q.custody } // its own balance is read again, not that of the open page
            let r = await self.desk.check()
            self.step("بقرا الرصيد من جديد")
            try await self.reload(again: { self.checkPending() }) { if self.rows != nil { try await self.looked() }; self.resultPage([r], 0, fresh: self.rows != nil) }
        }
    }

    /** [fresh]: the balance was read again since. */
    func resultPage(_ rs: [Outcome], _ left: Int, fresh: Bool = false) {
        page("النتيجة", { self.home() }) { box in
            var permit = false
            for r in rs {
                switch r {
                case let .notSent(why): box.card(.red) { c in c.note("ما اتبعتش حاجة", .red, 16, bold: true); c.note(why, .primary, 14) }
                case let .known(q, error):
                    if q.kind == .IN { permit = true }
                    box.card(r.done ? .green : .red) { c in
                        c.note(word(q) + (q.kind == .MOVE ? ": من \(q.store.label) لـ \(q.to?.label ?? "")" : " — \(q.store.label)"), .primary, 16, bold: true)
                        for l in q.lines { sentLine(c, l) }
                        if !error.isEmpty { c.note("رد UPA: \(error)", .red) }
                        if q.lines.contains(where: { $0.result == .NOT_DONE }) { c.note("اللي ما اتسجلش لسه مستني، ورصيده على UPA زي ما كان") }
                    }
                case let .unknown(q, why, over):
                    box.card(.orange) { c in
                        c.note("لسه ما اتأكدش", .orange, 16, bold: true); c.note(why, .primary, 14)
                        for l in q.lines { sentLine(c, l) }
                        if over { c.button("شفت الموقع وعارف اللي اتسجل") { self.decide(r, q) } }
                        c.main("اتأكد تاني") { self.checkPending() }
                    }
                }
            }
            if left > 0 { box.note("\(left) مخزن بعده ما اتبعتش له حاجة. ارجع وكمّل", .orange, 14) }
            if permit {
                doneCard(box)
                if let b = brought[custody], b.questions > 0 { box.main("وارد محتاج ردك (\(b.questions))") { self.asksPage() } }
                box.main("انقلها للصيدلية") { self.movePage() }
            } else if fresh {
                let v = reviewed(), off = v.differs + v.owed.count
                if sync.unreadRows > 0 { box.note("⚠ \(noSheet)", .orange, 14) }
                else { box.note(off == 0 ? "عهدة \(custody.label): الناحيتين زي بعض ✓" : "عهدة \(custody.label): \(off) صنف لسه محتاج مراجعة", off == 0 ? .green : .orange, 15) }
                if off > 0 { box.main("كمّل ظبط العهدة") { self.matchNow() }; box.button("راجع الناحيتين") { self.matchPage() } }
            }
            box.button("رجوع") { self.home() }
        }
    }

    /** The balance changed by another quantity: somebody else worked on the same batch, so only he can tell what of it is ours. */
    private func decide(_ r: Outcome, _ q: UpaRequest) {
        guard let now = rows else { return toast("ما قدرتش أقرا الرصيد. اتأكد تاني") }
        let odd = q.lines.filter { $0.result == .UNSURE }; var ticks: [UpaBox] = []
        dialog("علّم على اللي اتسجل فعلاً", yes: "احفظ", body: { box in
            for l in odd { ticks.append(box.tick("\(l.name): \(l.qty)" + (q.kind == .OPEN ? "" : " (كان \(l.before)، ودلوقتي \(now.first { $0.id == l.row }?.qty ?? 0))"), false)) }
        }, then: { self.saved(self.desk.decide(r, Set(zip(odd, ticks).filter { $0.1.on }.map { $0.0.uuid }))) { self.home() }; return true })
    }

    // MARK: مراجعة الناحيتين
    /**
     * Both sides item by item, and what to do about each that differs. [run]: this is the end of «ظبط العهدة دلوقتي», with what it did. Without
     * a balance every item would look short, so after a failed read it is the first page, which says so.
     */
    func matchPage(_ open: Bool = false, run: Run? = nil) {
        if rows == nil { return home() }
        guard let b = brought[custody] else { return work { try await self.looked(); self.matchPage(open, run: run) } }
        page("مراجعة عهدة \(custody.label)", { self.home() }) { box in
            let names = items, today = self.today, r = reviewed(), hold = Upa.held(b.asks, b.twins, store.links, custody), twice = run?.added ?? []
            let may = maybe(r.off + r.owed, []) // what the permits add to it comes below, once they are read
            func waits(_ l: UpaLine) -> Bool { l.gap == 0 && (l.due < 0 || l.over(today, may[l.group]!) > 0) } // of the others UPA has nothing in date to take it from
            let due = r.off.filter(waits), off = r.off.filter { !waits($0) }
            func held(_ l: UpaLine) -> Bool { l.group.keys.contains(where: hold.contains) }
            let whole = b.read && sync.unreadRows == 0, equal = r.differs == 0 && whole && r.owed.isEmpty
            var head: UpaBox! = nil, about: UpaBox! = nil
            box.card(equal ? .green : .orange) { c in
                let s = equal ? "✓ تم التطابق" : r.differs > 0 ? "\(r.differs) صنف لسه مختلف" : whole ? "\(r.owed.count) صنف منصرفه لسه ما اتسجلش" : "المراجعة ناقصة"
                head = c.note(s, equal ? .green : .orange, 24, bold: true)
                about = c.note(equal ? "راجعت \(r.same.count) صنف، صنف صنف: SMC Helper و UPA زي بعض" : "\(r.same.count) صنف زي بعض ✓", .primary, 15)
            }
            if !b.read {
                if sync.unreadRows > 0 { box.note("⚠ \(noSheet)", .orange, 14) }
                box.note("⚠ ما قدرتش أقرا الأذونات أو الشيت. الفرق ممكن يبقى بضاعة، فمش هينفع أضيف أو أخصم دلوقتي", .orange, 15)
                box.main("اقرا تاني") { self.reviewNow(open) }
            } else if r.differs > 0 && (run == nil || due.contains { $0.due > 0 }) { box.main("ظبط العهدة دلوقتي") { self.matchNow() } }
            if !b.arrived.isEmpty { box.main("\(b.arrived.count) إذن وصل ومستني القبول") { self.permitsPage() } }
            let waiting: UpaBox? = due.isEmpty ? nil : box.card(.orange) { c in
                c.note("منصرف لسه ما اتسجلش على UPA (\(due.count))", .orange, 15, bold: true)
                for l in due { c.note("• \(name(l.group, names)): " + (l.due > 0 ? amount(l.group, l.upa - (l.app ?? 0), names) : "اترجع بعد ما اتسجل، وهيتعوض من أول صرف جاي"), .primary, 14) }
            }
            if !r.owed.isEmpty { owedCard(box, r.owed, names, may, held) { self.matchPage(open, run: run) } }
            var short: [(l: UpaLine, t: UpaBox)] = [], over: [(l: UpaLine, card: UpaBox)] = [], unsure: [(l: UpaLine, card: UpaBox)] = []
            for l in off.sortedStable(by: { abs($0.gap ?? $0.upa) > abs($1.gap ?? $1.upa) }) {
                box.card(.orange) { c in
                    let its = name(l.group, names), gap = l.gap, m = may[l.group]!, left = l.left(today, m), good = Upa.inDate(l.rows, today).sum { $0.qty }, old = l.rows.filter { late($0) }
                    let out = "اتصرف منه \(amount(l.group, l.due, names)) ولسه ما اتسجلش"
                    c.note(its, .primary, 16, bold: true)
                    c.note("البرنامج \(l.app.map { amount(l.group, $0, names) } ?? "من غير رصيد") · UPA \(l.upa)" + (l.due > 0 ? " · مستني \(l.due)" : ""), .secondary, 14)
                    if held(l) { c.note("الوارد بتاعه مستني ردك", .orange, 14); c.button("رد دلوقتي") { self.asksPage() } }
                    else if gap == nil { c.note("مالوش رصيد افتتاحي في البرنامج", .orange, 14) }
                    else if gap == 0 && m.shared { c.note("\(out). \(sharing(l, names))", .orange, 14) }
                    else if gap == 0 && left.contains(0) {
                        let why = left.count > 1 ? "وفيه منه منتهي، فمش باين من الأرقام إذا كنت خصمته على الموقع بإيدك"
                            : good == l.app ? "الظاهر إنك خصمته على الموقع بإيدك: الصالح منه على UPA زي رصيد البرنامج"
                            : "الظاهر إنك خصمته على الموقع بإيدك: الصالح منه على UPA \(good)، والفرق منتهي اتصفّر من هناك ولسه معدود هنا. اعمل له تسوية في «الجرد»"
                        c.note("\(out). \(why)", .orange, 14)
                        unsure.append((l, c.column())) // goods on their way may hide that it is there still
                    }
                    // no way to read the numbers fits: the balance is below zero, which is said under it, or not all of the expired batch is counted here
                    else if gap == 0 { c.note((l.app ?? 0) < 0 ? "منصرفه مش هيتسجل لوحده قبل ما رصيده يتظبط" : "منصرفه مش هيتسجل لوحده: الصالح منه على UPA \(good) بس، والباقي منتهي. صفّر المنتهي من هنا", .orange, 14) }
                    else if let g = gap, g < 0 { short.append((l, c.note("UPA أقل بـ \(amount(l.group, -g, names))" + (b.read ? ". بشوف الأذونات…" : ""), .orange, 14))) }
                    else if let g = gap {
                        c.note("UPA أزيد بـ \(amount(l.group, g, names))", .orange, 14); over.append((l, c))
                        let n = l.extra(today)
                        if m.shared { c.note(sharing(l, names), .orange, 14) } else if b.read && n > 0 { c.button("اخصم الزيادة (\(n)) من UPA") { self.correct(l, n, its) } }
                    }
                    if (l.app ?? 0) < 0 { c.note("رصيده في البرنامج تحت الصفر: فيه وارد أو رصيد افتتاحي ناقص في «الجرد»", .orange, 14) }
                    if !old.isEmpty {
                        c.note("فيه تشغيلة صلاحيتها خلصت، ولسه محسوبة على UPA", .orange, 14)
                        c.button("صفّر المنتهي (\(old.sum { $0.qty }))") { self.empty(old, Upa.EXPIRED) }
                    }
                    if !l.rows.isEmpty { c.button("التشغيلات (\(l.rows.count))") { self.batchList(its, l.rows) } }
                }
            }
            let opening = box.column(), asked = Set(b.asks.flatMap { $0.lines.map { $0.item.code } })
            for rs in r.loose {
                let code = rs[0].code, its = rs[0].name
                let link: Act = { self.whose(code, self.store.names[code] ?? its, { self.matchPage() }) { self.matchPage() } }
                box.card(.orange) { c in
                    c.note(en(its), .primary, 15, bold: true); c.note("\(rs.sum { $0.qty }) على UPA، ومش مربوط بصنف في البرنامج", .orange, 14)
                    if b.read && !asked.contains(code) { c.pair("اربطه بصنف", link, "صفّره من UPA", { self.empty(rs, "تسوية رصيد") }) } else { c.main("اربطه بصنف", link) } // it may be goods of a permit
                }
            }
            if !r.alone.isEmpty {
                box.card(.orange) { c in
                    c.note("في البرنامج ومش مربوط على UPA", .orange, 15, bold: true)
                    for (k, q) in r.alone { c.note("• \(names[k]?.name ?? k): \(q) \(names[k]?.unit ?? "")", .primary, 14) }
                    c.button("اربطهم") { self.linkPage() }
                }
            }
            var did: [UpaRequest] = []
            for case let .known(q, _) in run?.did ?? [] { did.append(q) }
            if !did.isEmpty { box.card { c in c.note("اللي اتعمل دلوقتي", .primary, 15, bold: true); for q in did { c.note("\(word(q)) — \(q.store.label)", .secondary, 14); for l in q.lines { sentLine(c, l) } } } }
            box.button("المتطابق (\(r.same.count))  \(open ? "▲" : "▼")") { self.matchPage(!open, run: run) }
            if open { for l in r.same { box.note("✓ \(name(l.group, names)): \(amount(l.group, l.upa, names))", .green, 14) } }
            let bal = Stock.balances(sync.all, custody), none = store.links.filter { $0.custody == custody && $0.codes.isEmpty && (bal[$0.key] ?? 0) != 0 }.count
            if none > 0 { box.note("\(none) صنف إنت قلت إنه مش موجود على UPA، فما دخلش في المراجعة", .secondary, 14) }
            box.button("راجع تاني") { self.reviewNow(open) }
            if b.read && short.count + over.count + due.count + unsure.count > 0 {
                for x in unsure { x.card.note("بشوف الأذونات…", .orange, 14) }
                let parts = Parts(names: names, r: r, whole: whole, may: may, twice: twice, due: due, short: short, over: over, unsure: unsure, head: head, about: about, waiting: waiting, opening: opening)
                fill { try await self.fillMatch(parts, open, run) }
            }
        }
    }
    /** What the open page of [matchPage] still waits to be told by the permits. */
    fileprivate struct Parts {
        let names: [String: StockItem], r: Review, whole: Bool, may: [UpaGroup: Maybe], twice: Set<String>, due: [UpaLine]
        let short: [(l: UpaLine, t: UpaBox)], over: [(l: UpaLine, card: UpaBox)], unsure: [(l: UpaLine, card: UpaBox)]
        let head: UpaBox, about: UpaBox, waiting: UpaBox?, opening: UpaBox
    }
    /** Equal on both sides, and what went out has no mark yet. */
    private func owedCard(_ box: UpaBox, _ owed: [UpaLine], _ names: [String: StockItem], _ may: [UpaGroup: Maybe], _ held: (UpaLine) -> Bool, _ again: @escaping Act) {
        let free = owed.filter { !held($0) }
        box.card(.orange) { c in
            c.note("متساويين، بس منصرفهم لسه ما اتسجلش (\(owed.count))", .orange, 15, bold: true)
            for l in owed {
                c.note("• \(name(l.group, names)): \(amount(l.group, l.due, names))", .primary, 14)
                if held(l) { c.note("الوارد بتاعه مستني ردك", .orange, 14) }
                else if l.app == nil { c.note("مالوش رصيد افتتاحي في البرنامج، ومفيش منه حاجة على UPA تتخصم", .secondary, 14) }
                else if gone(l, may[l.group]!) { c.note("اتصفّر منه منتهي من UPA. لو المنتهي ده لسه معدود في البرنامج، ما تعلّمهوش: اعمل له تسوية في «الجرد» وارجع ظبط العهدة", .orange, 14) }
            }
            if free.count < owed.count { c.button("رد دلوقتي") { self.asksPage() } }
            if !free.isEmpty {
                c.note("خصمتهم على الموقع بإيدك، أو مفيش منهم حاجة تتخصم؟ علّمهم. ولو بضاعة منهم لسه جاية في إذن على UPA، اقبل الإذن الأول وارجع ظبط العهدة")
                c.button("علّمهم إنهم متسجلين") { self.markHim(free) { _ in again() } }
            }
        }
    }
    /** The permits say which differences are goods on their way, and which only he can tell about. */
    private func fillMatch(_ x: Parts, _ open: Bool, _ run: Run?) async throws {
        let names = x.names, today = self.today
        let ps = try await recentPermits(), all = ps ?? []
        let ks: [(line: UpaLine, lack: Lack)]? = ps == nil ? nil : Upa.lacks(x.short.map { $0.l }, [], sync.all, custody, all, store.log)
        // goods there that no item is linked to may be just those that look missing
        let mine = store.links.filter { $0.custody == custody }, keys = Set(names.keys)
        let likely = Set(x.r.loose.flatMap { rs in Upa.fits(store.names[rs[0].code] ?? rs[0].name, mine, store.names, CardTable.entries, keys).flatMap { $0 } })
        func any(_ l: UpaLine, _ s: Set<String>) -> Bool { l.group.keys.contains(where: s.contains) }
        for (l, t) in x.short {
            t.text = lack(l, ks?.first { $0.line == l }?.lack, names, any(l, x.twice)) + (any(l, likely) ? "\n• ⚠ على UPA صنف مش مربوط، وغالبًا هو ده: اربطه من تحت بدل ما تضيف" : "")
        }
        let need = (ks ?? []).filter { $0.lack.rest > 0 && !any($0.line, x.twice) && !any($0.line, likely) && desk.openings.contains(Upa.shelf($0.line, custody).id) }
        if !need.isEmpty {
            if !x.r.loose.isEmpty { x.opening.note("⚠ قبل ما تضيف: فيه \(x.r.loose.count) صنف على UPA مش مربوط بالبرنامج (تحت). لو واحد منهم هو اللي ناقص، اربطه الأول", .orange, 15) }
            for i in Upa.strange(all, store.links, custody) {
                let its = store.names[i.code] ?? i.name
                x.opening.card(.orange) { c in
                    c.note(en(its), .primary, 15, bold: true); c.note("جاي في إذن لسه ما اتستلمش، ومش مربوط بصنف في البرنامج. لو بضاعته عندك، اربطه قبل ما تضيف رصيد افتتاحي", .orange, 14)
                    c.main("اربطه بصنف") { self.whose(i.code, its, { self.matchPage() }) { self.matchPage() } }
                }
            }
            x.opening.main("ضيف الناقص رصيد افتتاحي (\(need.count) صنف)") { self.openingPage(need, all.flatMap { $0.items }, run ?? Run()) }
        }
        func goods(_ l: UpaLine) -> [Delivery] { Upa.unseen(l, sync.all, custody, all, store.told) }
        func tell(_ c: UpaBox, _ l: UpaLine, _ who: String = "") {
            for g in goods(l) {
                c.note("⚠ \(who)\(title(g.permit)) (\(dm(g.permit.day))) فيه \(amount(l.group, g.qty, names)) اتستلمت على UPA ومش لاقيها وارد هنا. لو مش داخلة في رصيد البرنامج، سجّلها من الإذن بدل ما تخصم", .orange, 14)
                c.button("افتح \(title(g.permit))") { self.permitPage(g.permit) }
            }
        }
        for (l, card) in x.over { tell(card, l) }
        let seen = maybe(x.due + x.unsure.map { $0.l }, all)
        if let w = x.waiting {
            for l in x.due where l.over(today, seen[l.group]!) < l.over(today, x.may[l.group]!) { // «ظبط العهدة» leaves these until he tells
                tell(w, l, "\(name(l.group, names)): ")
                if goods(l).isEmpty { w.note("⚠ \(name(l.group, names)): فيه إذن في الطريق منه، فمش باين إذا كانت بضاعته داخلة هنا ولا لأ. اقبل الإذن الأول، أو سجّل المنصرف من «المنصرف بالأيام»", .orange, 14) }
            }
        }
        // he knows what he took off there; each number that may be left of it has its button
        for (l, card) in x.unsure {
            card.kids = []
            if ps == nil { card.note("⚠ ما قدرتش أقرا الأذونات. دوس «راجع تاني»", .orange, 14); continue }
            let m = seen[l.group]!, some = l.left(today, m).filter { $0 > 0 }.sorted()
            tell(card, l)
            if !some.isEmpty && !m.coming.isEmpty { card.note("⚠ فيه إذن في الطريق منه، فمش باين إذا كانت بضاعته داخلة هنا ولا لأ", .orange, 14) }
            if !some.isEmpty { card.note("خصمته كله؟", .orange, 14) }
            card.button(some.isEmpty ? "علّمه إنه متسجل" : "أيوه، علّمه") { self.markHim([l]) { _ in self.matchPage(open, run: run) } }
            if some.count > 3 { card.button("لسه فاضل منه، هكتب الكمية") { self.recordPage(self.today) } }
            else { for n in some { card.button("لسه فاضل \(amount(l.group, n, names))، اخصمهم") { self.rest(l, n, run) } } }
        }
        if x.whole, let k = ks, x.r.differs == x.short.count, x.r.owed.isEmpty, k.allSatisfy({ $0.lack.comes }) {
            x.head.text = "✓ زي بعض، ماعدا \(x.short.count) صنف في الطريق"; x.head.color = .green
            x.about.text = "راجعت \(x.r.same.count + x.short.count) صنف. اللي في الطريق هيتساووا لما تقبل إذنهم على UPA"
        }
    }

    /** Whole batches off UPA: expired ones, or goods the app knows nothing of. */
    func empty(_ rs: [UpaRow], _ why: String) {
        var left = ""
        if why == Upa.EXPIRED {
            let ids = Set(rs.map { $0.id }), today = self.today
            if lines().contains(where: { $0.ended(today).contains { ids.contains($0.row.id) } }) { left = "⚠ فيه منصرف منها قبل ما تنتهي ولسه ما اتسجلش: ارجع اعمل «ظبط العهدة» الأول.\n" }
            left += "لو الكمية دي معدودة في رصيد البرنامج، اعمل لها تسوية في الجرد بعد التنفيذ"
        }
        review(requests(.USE, rs.filter { $0.qty > 0 }.map { Take($0, $0.qty) }, why, 1), [], left)
    }

    /** What to do about an item UPA holds less of. [k] nil: the permits could not be read; [added]: it got an opening balance a moment ago. */
    private func lack(_ l: UpaLine, _ k: Lack?, _ names: [String: StockItem], _ added: Bool) -> String {
        func a(_ units: Int) -> String { amount(l.group, units, names) }
        let less = -(l.gap ?? 0), rest = k?.rest ?? less
        var s = "UPA أقل بـ \(a(less))"
        for c in k?.coming ?? [] { s += "\n• \(a(c.qty)) جايين مع \(title(c.permit)) (\(c.permit.status)). هييجوا لما تقبله، ما تضيفهمش افتتاحي" }
        if let g = k?.gone, g > 0 {
            s += "\n• \(a(g)) اتصفّروا من UPA منتهيين ولسه معدودين في البرنامج: اعمل لهم تسوية في الجرد، مش رصيد افتتاحي"
            if l.group.keys.count > 1 { s += ". ولو عملتها خلاص، اعمل جرد كمان لباقي الأصناف اللي بنفس الرقم: \(l.group.keys.map { names[$0]?.name ?? $0 }.joined(separator: "، "))" }
        }
        if rest == 0 { return s }
        if rest < 0 { return "\(s)\n• بعد القبول UPA هيبقى أزيد بـ \(a(-rest)): ارجع دوس «راجع الناحيتين»" } // what went out since, or an expired batch
        if added { return "\(s)\n• اتضاف له رصيد افتتاحي دلوقتي ولسه ناقص \(a(rest)). شوفه على الموقع قبل ما تضيفه تاني" }
        let shelf = Upa.shelf(l, custody)
        return s + doubt(l, k, names) + "\n• \(rest == less ? "" : "الباقي \(a(rest)): ")محتاج رصيد افتتاحي" + (desk.openings.contains(shelf.id) ? "" : "، وUPA قافله دلوقتي على \(shelf.label)")
    }
    /** Goods that may be here and come there with a permit: his to tell before he adds them. */
    func doubt(_ l: UpaLine, _ k: Lack?, _ names: [String: StockItem]) -> String {
        guard let k = k else { return "\n• ⚠ ما قدرتش أقرا الأذونات. لو منهم بضاعة إذنها لسه ما اتستلمش على UPA، تيجي مع الإذن مش افتتاحي" }
        return k.maybe.map { "\n• ⚠ \(title($0.permit)) (\(dm($0.permit.day))) فيه \(amount(l.group, $0.qty, names)) ولسه ما اتستلمش على UPA. لو بضاعته داخلة في رصيد البرنامج، تيجي مع الإذن مش افتتاحي" }.joined()
    }
    private func batchList(_ name: String, _ rs: [UpaRow]) {
        let all = rs.sortedStable { Day?.before($0.exp, $1.exp) }.map { r in "\(en(r.name))\n\(r.qty) · \(r.store.label) · تشغيلة \(r.batch.ifEmptyK("—"))" + (r.exp.map { " · ينتهي \(my($0))" } ?? "") }
        dialog(name, all.joined(separator: "\n\n"), no: "تمام")
    }
    /** «لسه فاضل»: by his word [n] of what went out of [l] is not off UPA yet. */
    private func rest(_ l: UpaLine, _ n: Int, _ run: Run?) {
        review(requests(.USE, Upa.pay(l.parts, l.take(n, today)), REASON, span(l.parts.map { $0.day }.min() ?? today, today)), [l], "", run)
    }

    /**
     * UPA holds more than the app with nothing waiting: the difference is taken off as one «استهلاك», and belongs to no dispensing day. Goods
     * received there and not «وارد» here look the same, so their permits are named first.
     */
    private func correct(_ l: UpaLine, _ gap: Int, _ name: String) {
        work {
            let fresh = try await self.sheet(30)
            if !self.lines().contains(l) { self.toast("الفرق اتغيّر: الزمايل سجلوا حاجة"); try await self.looked(); return self.matchPage() }
            let names = self.items, ps = try await self.recentPermits(), old = Upa.carried(self.sync.all, self.custody)
            var q: UpaBox! = nil, note: UpaBox! = nil
            self.dialog(name, yes: "راجع", body: { form in
                if !fresh { form.note("⚠ \(self.noSheet). لو زميل سجّل وارد أو صرف للصنف ده من شوية، الفرق ده مش حقيقي. الأحسن تستنى", .orange, 14) }
                if let permits = ps {
                    for g in Upa.deliveries(self.sync.all, self.custody, l.group, permits) where g.permit.checked && !g.here {
                        let why = old.map { g.permit.day < $0 } ?? false ? "وشهره اتمسح من الجرد فمش عارف اتسجل وارد ولا لأ" : "ومش لاقيه وارد هنا"
                        form.note("⚠ إذن \(g.permit.id) (\(dm(g.permit.day))) فيه \(self.amount(l.group, g.qty, names)) واتفحص على UPA، \(why). لو بضاعته مش داخلة في رصيد البرنامج، سجّله وارد بدل ما تخصم", .orange, 14)
                    }
                } else { form.note("⚠ ما قدرتش أقرا الأذونات. لو فيه إذن اتفحص على UPA ومش متسجل وارد هنا، سجّله وارد بدل ما تخصم", .orange, 14) }
                q = form.qty("الكمية من UPA", "كام", "\(gap)")
                note = form.field("السبب (بيتكتب على UPA)", "السبب", "تسوية رصيد")
            }, then: {
                guard let b = q, let w = note, let n = self.quantity(b, Upa.inDate(l.rows, self.today).sum { $0.qty }) else { return false }
                if n == 0 { b.error = "اكتب الكمية"; return false }
                if w.typed.isEmpty { w.error = "اكتب السبب"; return false }
                self.review(self.requests(.USE, Upa.take(l.rows, n, self.today), w.typed, 1), [l]); return true // it pays for no dispensing
            })
        }
    }
}
