import Foundation

/** The answer of one service. [length]: rows on UPA, also beyond those sent. [error]: what the site or the network said. */
public struct Answer {
    public var ok: Bool, data: J, length: Int, error: String
    public init(_ ok: Bool, _ data: J = .null, length: Int = 0, error: String = "") { self.ok = ok; self.data = data; self.length = length; self.error = error }
}
/** UPA's page as the rest of the app sees it; the tests put their own in its place. */
public protocol UpaService { func call(_ service: String, _ params: J, _ keep: [String]?) async -> Answer }

public enum UpaPages {
    public static let USE = "/inventory/CreateWithdrawl", MOVE = "/inventory/TransferInventory", RECEIVE = "/inventory/AddToStock", ORDER = "/requests/drugs/createPR", OPENING = "/inventory/inventories"
    /** Every service that changes something on UPA, with the site's own page for it (upa.js asks for it). */
    public static let WRITES: [String: String] = [
        "/inventory/withdrow_qty_with_reason": USE, "/inventory/inventory_transfer_items": MOVE,
        "/purchase/pr/create_purchase_request": ORDER, "/purchase/pr/upsert_item_to_request": ORDER, "/purchase/pr/delete_item_from_request": ORDER, "/purchase/pr/create_pr": ORDER,
        "/purchase/po/accept_ri": RECEIVE, "/purchase/po/accept_sarf": RECEIVE, "/config/insert_request_rating": RECEIVE]
    /** What is read of the account itself: its draft orders are seen only from the login that has their page. */
    public static let OWN: [String: String] = ["/purchase/pr/my_user_pasket_po": ORDER, "/purchase/pr/request_search_products_limit_orders": ORDER]
}

/** What came of a request. */
public enum Outcome {
    /** Nothing left the phone. */
    case notSent(String)
    /** Every line is DONE or NOT_DONE, as the balance shows it. */
    case known(UpaRequest, String)
    /** Some line is not known yet: the request stays pending and nothing else is sent. [over]: nothing of it can still arrive, so his word may close it. */
    case unknown(UpaRequest, String, over: Bool)
    /** Every line of it is on UPA. */
    public var done: Bool { if case let .known(q, _) = self { return q.lines.allSatisfy { $0.result == .DONE } }; return false }
}

/**
 * Sends an «استهلاك» or a «نقل عهدة», which have no undo: the balance is read just before, the request is on the phone's disk before
 * it leaves, it is never sent a second time by itself, and only what the balance shows afterwards counts as done.
 */
#if UPA
@MainActor // it shares the store with the screens
#endif
public final class UpaDesk {
    public static let BALANCE = "inventory/get_inventory_items_by_warehouse_id", STORES = "/config/my_user_inventories", SEARCH = "/products/search_commercial_product"
    private static let BUSY = "فيه عملية قبل كده لسه ما اتأكدتش. اتأكد منها الأول", FULL = "الموبايل ما قدرش يحفظ (المساحة مليانة؟)، فما بعتش حاجة"
    private static let FIELDS = ["inventory_transaction_id", "fk_product_id", "gtin", "trade_name", "upa_product_name", "batchnumber", "expdate", "cur_qty", "mandate", "item_price", "dosage_form", "is_local"]
    /** How long a request without an answer may still be on its way. */
    private static let GRACE: Int64 = 120_000
    private static let NO_WORD = "timeout", FEW = 4
    /** The network's words, not UPA's: the request may have arrived all the same. */
    private static let SILENT = Rx("^(timeout|lost|no_answer)$|Server Error|Network|timeout|status code 5", ignoreCase: true)

    private let site: UpaService, store: UpaStore, now: () -> Int64, pause: (Int) async -> Void
    /** Told what is being done now, for the screen. */
    public var step: (String) -> Void = { _ in }
    /** The stores whose opening balance is still open on UPA, as last read: until «تأكيد مطابقة المخزن». */
    public private(set) var openings: Set<Int> = []

    public init(_ site: UpaService, _ store: UpaStore, now: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }, pause: @escaping (Int) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0) * 1_000_000) }) {
        self.site = site; self.store = store; self.now = now; self.pause = pause
    }

    /** Why the last [read] gave nothing. */
    public private(set) var why = ""
    private func no(_ what: String) -> [UpaRow]? { why = what; return nil }
    private func said(_ a: Answer) -> String { a.error.isEmpty ? "رد مش مفهوم" : a.error }

    public func read(_ c: Custody) async -> [UpaRow]? { await read(Depot.of(c)) }

    /** All batches of [stores]. nil = one of them could not be read, or is not among this account's stores: it would look empty, and empty is not «taken off». */
    private func read(_ stores: [Depot]) async -> [UpaRow]? {
        let a = await site.call(UpaDesk.STORES, .obj([("offset", J(0)), ("limit", J(1000))]), ["id", "can_approve"])
        guard a.ok, let list = a.data.all({ ($0.n("id"), $0.s("can_approve") == "true") }) else { return no("قايمة المخازن: " + said(a)) }
        openings = Set(list.filter { $0.1 }.map { $0.0 })
        var out: [UpaRow] = []
        for s in stores {
            guard list.contains(where: { $0.0 == s.id }) else { return no("الحساب ده مش شايف مخزن \(s.label)") }
            guard let rows = await batches(s) else { return nil }
            out += rows
        }
        return out
    }
    private func batches(_ s: Depot) async -> [UpaRow]? {
        let a = await site.call(UpaDesk.BALANCE, .obj([("gtin", .null), ("warehouse_id", J(s.id)), ("trade_name", .null), ("fk_custdy_type_id", J(2)), ("fk_product_id", .null),
            ("deaprtment_id", J(1)), ("expdate", .null), ("offset", J(0)), ("limit", J(1000))]), UpaDesk.FIELDS) // «deaprtment» is the site's own spelling
        guard a.ok else { return no("\(s.label): " + said(a)) }
        guard let rows = Upa.rows(a.data, s) else { return no("\(s.label): " + (Upa.unread(a.data, s).map { "صف «\($0)» مش مقري" } ?? "رد مش مفهوم")) }
        guard rows.count >= a.length else { return no("\(s.label): وصل \(rows.count) صف من \(a.length)") }
        return rows.map { var r = $0; r.code = store.supply(r.code); return r }
    }

    /** Asks UPA which supply item the number [code] is, once. A box is found by its barcode [gtin]. false = UPA did not say. */
    public func learn(_ code: String, _ gtin: String) async -> Bool {
        guard let n = Int(code) else { return true } // «g…»: UPA has no number for it
        if store.names[store.supply(code)] != nil { return true }
        func search(_ by: String, _ what: J) async -> (code: String, name: String)? {
            let a = await site.call(UpaDesk.SEARCH, .obj([("department_id", J(1)), (by, what), ("offset", J(0)), ("limit", J(100))]), ["id", "gen"])
            return a.ok ? Goods.family(a.data, code) : nil
        }
        var found = await search("parent_id", J(n))
        if found == nil && !gtin.isEmpty { found = await search("gtin", .str(gtin)) }
        return found.map { store.learn(code, $0.code, $0.name) } ?? false
    }

    /** The records of a permit: what the company delivered, and what was received and inspected; 0 = not yet. nil = not read. */
    private func records(_ permit: Int) async -> (record: Int, done: Int)? {
        let a = await site.call("purchase/po/light_request_par_ch", .obj([("rid", J(permit))]), nil)
        return a.ok ? a.data.all { ($0.n("r_17"), $0.n("r_18")) }?.first.map { ($0.0, $0.1) } : nil
    }
    /** What the company delivered of [p] and waits to be received. nil = not read; empty = nothing can be received there. */
    public func delivered(_ p: Permit) async -> [UpaItem]? {
        guard let r = await records(p.id) else { return nil }
        return r.record == 0 || r.done > 0 ? [] : await lines(r.record)
    }
    private func lines(_ record: Int) async -> [UpaItem]? {
        let a = await site.call("/inventory/get_recipientInvoice_items", .obj([("request_id", J(record))]), nil)
        return a.ok ? Goods.items(a.data)?.map { var i = $0; i.code = store.supply(i.code); return i } : nil
    }

    public func send(_ q: UpaRequest) async -> Outcome {
        if store.pending != nil { return .notSent(UpaDesk.BUSY) }
        step("بقرا رصيد \(q.store.label)")
        guard let rows = await read([q.store]) else { return .notSent("ما قدرتش أقرا رصيد \(q.store.label) من UPA، فما بعتش حاجة") }
        func qty(_ l: SentLine) -> Int? { rows.first { $0.id == l.row }?.qty }
        if let l = q.lines.first(where: { qty($0) != $0.before }) { return .notSent("رصيد «\(l.name)» اتغيّر على UPA (كان \(l.before) وبقى \(qty(l) ?? 0))، فما بعتش حاجة. راجع تاني") }
        var sent = q; sent.at = now() // the balance before it may have taken a minute
        if !store.sending(sent) { return .notSent(UpaDesk.FULL) }
        let use = q.kind == .USE
        step(use ? "بخصم \(q.lines.count) تشغيلة من \(q.store.label)" : "بنقل \(q.lines.count) تشغيلة لـ \(q.to?.label ?? "")")
        var params: [(String, J)] = [("comment", .str(q.note))]
        if let to = q.to { params.append(("dest_warehouse", J(to.id))) }
        params.append(("trans_list", .arr(q.lines.map { l in .obj([("tr_id", J(l.row)), ("tr_uuid", .str(l.uuid)), ("qty", J(l.qty))] + (use ? [("cons_days", J(q.days))] : [])) })))
        return await confirm(sent, word(await site.call(use ? "/inventory/withdrow_qty_with_reason" : "/inventory/inventory_transfer_items", .obj(params), nil)))
    }
    private func word(_ a: Answer) -> String { a.ok ? "" : a.error.ifEmptyK(UpaDesk.NO_WORD) }

    /**
     * «قبول»: one press receives the whole permit into the main store [to], as the site's page does after its ticks and its questions, and
     * then gives the supplier's [stars]: speed, goods, service. [seen]: the lines he pressed on. Goods that came short or are refused are for
     * the site's own page.
     */
    public func receive(_ p: Permit, _ to: Depot, _ stars: [Int], name: (UpaItem) -> String, seen: [UpaItem]? = nil, uuid: () -> String = { UUID().uuidString.lowercased() }) async -> Outcome {
        if store.pending != nil { return .notSent(UpaDesk.BUSY) }
        step("بقرا أصناف الإذن \(p.id)")
        guard let r = await records(p.id) else { return .notSent("ما قدرتش أقرا الإذن من UPA، فما بعتش حاجة") }
        if r.done > 0 { return .notSent("الإذن ده اتستلم واتفحص على UPA قبل كده، فما بعتش حاجة") }
        var xs: [UpaItem] = []
        if r.record != 0 { guard let got = await lines(r.record) else { return .notSent("ما قدرتش أقرا أصناف الإذن من UPA، فما بعتش حاجة") }; xs = got }
        if xs.isEmpty { return .notSent("UPA مش مظهر أصناف تتستلم في الإذن ده، فما بعتش حاجة") }
        if let s = seen, s != xs { return .notSent("أصناف الإذن اتغيّرت على UPA، فما بعتش حاجة. افتحه تاني وراجعها") }
        if xs.contains(where: { $0.bonus != 0 }) { return .notSent("الإذن فيه كمية بونص، فاستلمه من صفحة الموقع. ما بعتش حاجة") }
        let q = UpaRequest(.IN, to.custody, to, nil, "", 0, now(), xs.map { SentLine($0.id, uuid(), $0.code, name($0), $0.batch, $0.qty, 0) }, permit: p.id)
        if !store.sending(q) { return .notSent(UpaDesk.FULL) }
        step("بقبل \(xs.count) صنف على UPA")
        // null = as the company wrote it
        let accepted: [J] = q.lines.map { l in .obj([("id", J(l.row)), ("itm_uuid", .str(l.uuid)), ("qty", J(l.qty)), ("bonus", J(0)), ("comment", .null), ("expdate", .null), ("batchnumber", .null), ("mandate", .null), ("status", J(1))]) }
        let params: [(String, J)] = [("req", J(p.id)), ("vendor_id", J(p.owner)), ("entity_name", .str(p.entity)), ("send_noti", .bool(true)), ("r_17", J(r.record)), ("accepted", .arr(accepted))]
        let end = await confirm(q, word(await site.call("/purchase/po/" + (p.sarf ? "accept_sarf" : "accept_ri"), .obj(params + (p.sarf ? [] : [("doc_id", Goods.file(5))])), nil)))
        guard !p.sarf, end.done, case let .known(k, _) = end else { return end }
        step("ببعت تقييم المورد")
        let rated = await site.call("/config/insert_request_rating", .obj([("vendor_id", J(p.owner)), ("request_id", J(p.id)), ("speed_rate", J(stars[0])), ("products_rate", J(stars[1])), ("quality_rate", J(stars[2])), ("note", .str(""))]), nil)
        return rated.ok ? end : .known(k, "الاستلام تم، بس تقييم المورد ما اتسجلش (\(rated.error))")
    }

    /** «رصيد افتتاحي»: the site's own windows add it, and [act] presses their last button. */
    public func open(_ q: UpaRequest, _ act: () async -> Answer) async -> Outcome {
        if store.pending != nil { return .notSent(UpaDesk.BUSY) }
        step("بقرا رصيد \(q.store.label)")
        guard let rows = await read([q.store]) else { return .notSent("ما قدرتش أقرا رصيد \(q.store.label) من UPA، فما بعتش حاجة") }
        func there(_ l: SentLine) -> Int { rows.filter { $0.code == l.code }.sum { $0.qty } }
        if let l = q.lines.first(where: { there($0) != $0.before }) { return .notSent("رصيد «\(l.name)» اتغيّر على UPA (كان \(l.before) وبقى \(there(l)))، فما ضفتش حاجة. راجع تاني") }
        let last = rows.map { $0.id }.max() ?? 0
        var sent = q.with(q.lines.map { var l = $0; l.row = last; return l }); sent.at = now()
        if !store.sending(sent) { return .notSent(UpaDesk.FULL) }
        return await confirm(sent, word(await act()))
    }

    /**
     * «رصيد افتتاحي» of one store, a few items at a time: a longer request does not pass UPA's gateway. [was]: what the store held of each item
     * when the quantities were made. [fill] writes a group into the site's windows, [act] presses their last button. Nothing more goes after a
     * group that did not land whole.
     */
    public func open(_ s: Depot, _ items: [Opening], _ was: [String: Int], fill: ([Opening]) async -> Answer, act: ([Opening], Answer) async -> Answer) async -> [Outcome] {
        var out: [Outcome] = [], left = items
        func late(_ why: String) -> [Outcome] { out + [.notSent("لسه ما اتضافوش: \(left.map { $0.name }.joined(separator: "، "))\(why)")] }
        while !left.isEmpty {
            let few = Array(left.prefix(UpaDesk.FEW)), filled = await fill(few)
            let r: Outcome
            if !filled.ok { r = .notSent(filled.error) }
            else {
                let q = UpaRequest(.OPEN, s.custody, s, nil, "رصيد افتتاحي", 0, 0, few.map { SentLine(0, UUID().uuidString.lowercased(), $0.code, $0.name, $0.batch, $0.qty, was[$0.code] ?? 0) })
                r = await open(q) { await act(few, filled) }
            }
            if case let .notSent(why) = r { return out.isEmpty ? [r] : late(". \(why)") }
            out.append(r); left = Array(left.dropFirst(UpaDesk.FEW))
            if !left.isEmpty && !r.done { return late("") }
        }
        return out
    }

    /** The request left by an earlier try, or by an app that closed in the middle. */
    public func check() async -> Outcome { if let q = store.pending { return await confirm(q, UpaDesk.NO_WORD) }; return .notSent("مفيش عملية مستنية") }

    /** What each line of [q] did. A received permit is known by its record of inspection, everything else by the balance. */
    private func outcome(_ q: UpaRequest) async -> UpaRequest? {
        if q.kind == .IN { return await records(q.permit).map { r in q.with(q.lines.map { var l = $0; l.result = r.done > 0 ? .DONE : .NOT_DONE; return l }) } }
        guard let rows = await read([q.store]) else { return nil }
        let seen = Upa.outcome(q, rows)
        // with its number unknown the item looks short still, and would be added a second time
        if q.kind == .OPEN { for (own, supply) in Upa.filed(seen, rows) { if let name = store.names[supply] { _ = store.learn(own, supply, name) } } }
        return seen
    }

    /** Reads the store until the balance tells what happened. After the network's [error], «unchanged» may only mean «not yet». */
    private func confirm(_ q: UpaRequest, _ error: String) async -> Outcome {
        step(q.kind == .IN ? "بتأكد إن الإذن اتسجل" : "بتأكد من الرصيد بعدها")
        var seen = q, late = false
        for i in 0..<3 {
            if i > 0 { await pause(3_000) }
            let then = now() - q.at >= UpaDesk.GRACE
            guard let s = await outcome(q) else { continue }
            seen = s; late = then
            if seen.lines.allSatisfy({ $0.result == .DONE }) { return close(seen, "") }
        }
        let yes = error.isEmpty // «تم» from UPA with nothing seen taken off may mean «not yet» too
        let mark = UpaDesk.NO_WORD + " · ", said = error.contains(mark) ? error.past(mark) : "" // the site's own window, which says the same of UPA's refusal and of an answer lost on its way
        let silent = UpaDesk.SILENT.contains(error) || (yes && !seen.lines.contains { $0.result == .DONE }), over = late || !silent
        if seen.lines.contains(where: { $0.result == nil }) { return .unknown(seen, "العملية اتبعتت وما قدرتش أقرا الرصيد بعدها", over: false) }
        if seen.lines.contains(where: { $0.result == .UNSURE }) { return .unknown(seen, "رصيد فيه صنف اتغيّر بكمية غير اللي اتبعتت" + (over ? "" : ". استنى دقيقتين واتأكد تاني"), over: over) }
        if !over { return .unknown(seen, (yes ? "UPA قال تم" : said.isEmpty ? "UPA ما ردّش" : "UPA قال «\(said)»") + "، و\(q.kind == .IN ? "الإذن لسه مش متسجل إنه اتستلم" : "الرصيد لسه زي ما هو"). استنى دقيقتين واتأكد تاني", over: false) }
        return close(seen, silent ? said : error)
    }

    /** His word for the lines the balance could not tell: [done] = those he found recorded. */
    public func decide(_ r: Outcome, _ done: Set<String>) -> Bool {
        guard case let .unknown(q, _, over) = r, over else { return false }
        return finish(q.with(q.lines.map { var l = $0; if l.result == .UNSURE { l.result = done.contains(l.uuid) ? .DONE : .NOT_DONE }; return l }))
    }
    private func close(_ q: UpaRequest, _ error: String) -> Outcome { finish(q) ? .known(q, error) : .unknown(q, "الموبايل ما قدرش يحفظ نتيجة العملية (المساحة مليانة؟)", over: false) }
    private func finish(_ q: UpaRequest) -> Bool { store.finish(q, Upa.settled(q)) }
}
