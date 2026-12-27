import Foundation
import WebKit

/** The simulation copy only (sim/prepare.py): both sites and the shared sheet are on the phone itself, and every number and name is invented. */
@MainActor
enum Sim {
    private static func html(_ name: String) -> String { Bundle.main.url(forResource: name, withExtension: "html").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "" }
    private static var ours: Set<ObjectIdentifier> = []
    /** Shows the pretend page [name] as [url]. */
    static func load(_ w: WKWebView, _ url: URL, _ name: String) {
        ours.insert(ObjectIdentifier(w)); w.loadSimulatedRequest(URLRequest(url: url), responseHTML: html(name))
    }
    /** What the page itself opens is the pretend site again: nothing it asks for leaves the phone. */
    static func policy(_ w: WKWebView, _ a: WKNavigationAction, _ name: String) -> WKNavigationActionPolicy {
        if ours.remove(ObjectIdentifier(w)) != nil { return .allow }
        guard let u = a.request.url, a.targetFrame?.isMainFrame ?? false else { return .cancel }
        if a.navigationType != .reload, let now = w.url, u.fragment != nil, u.absoluteString.components(separatedBy: "#")[0] == now.absoluteString.components(separatedBy: "#")[0] { return .allow }
        DispatchQueue.main.async { load(w, u, name) }
        return .cancel
    }
}

/** The shared sheet: it answers what the real one's script answers, over the invented stock (port of SimSheet.kt). */
@MainActor
enum SimSheet {
    typealias O = [String: Any]
    private static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("sim-sheet.json")
    static func answer(_ q: O, _ wire: (Movement) -> O) -> O {
        func s(_ o: O, _ k: String) -> String { StockSync.str(o[k]) }
        var db = ((try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? O) ?? ["rows": Dictionary(StockSeed.movements(by: "زميل تجريبي").map { ($0.id, wire($0)) }) { a, _ in a }]
        func part(_ k: String) -> O { db[k] as? O ?? [:] }
        var rows = part("rows"), items = part("items"), kv = part("kv"), tickets = part("tickets"), card = part("card"), out: O = [:]
        let sent = q["rows"] as? [O] ?? []
        switch s(q, "action") {
        case "add":
            for r in sent {
                if rows[s(r, "id")] == nil { rows[s(r, "id")] = r }
                let n = StockSync.int(r["ticket"]) ?? 0, key = "\(s(r, "custody"))|\(s(r, "type") == "POOR" ? "POOR" : "N")|\(s(r, "day"))"
                if n > (tickets[key] as? Int ?? 0) { tickets[key] = n }
            }
        case "all":
            out = ["rows": Array(rows.values), "items": Array(items.values), "kv": Array(kv.values), "months": Array(Set(rows.values.map { String(s($0 as? O ?? [:], "day").prefix(7)) }))]
        case "setKv":
            for r in sent {
                let k = s(r, "key"), old = kv[k] as? O
                if (StockSync.whole(r["at"]) ?? 0) >= (old.flatMap { StockSync.whole($0["at"]) } ?? 0) { kv[k] = s(r, "value").isEmpty ? nil : r }
            }
        case "item": if let i = q["item"] as? O { items["\(s(i, "custody"))|\(s(i, "key"))"] = i }
        case "ticket":
            guard let day = Day.parse(s(q, "day")) else { return ["error": "day"] }
            func of(_ d: Day) -> String { "\(s(q, "custody"))|\(s(q, "kind"))|\(d.iso)" }
            let last = tickets[of(day)] as? Int, before = tickets[of(day.minusDays(1))] as? Int ?? 0
            if last == nil && (1...4).contains(before) && s(q, "decide").isEmpty { out = ["ask": true, "yesterday": before] }
            else { let n = (last ?? (s(q, "decide") == "continue" ? before : 0)) + 1; tickets[of(day)] = n; out = ["ticket": n] }
        case "card", "setCard":
            let set = s(q, "action") == "setCard", clash = set && s(q, "base") != s(card, "at") && (q["force"] as? Bool) != true
            if set && !clash { card = ["at": String(StockSync.now()), "tsv": s(q, "tsv"), "seed": q["seed"] ?? 1] }
            out = card; if clash { out["conflict"] = true }
        case "deleteMonth": rows = rows.filter { !s($0.value as? O ?? [:], "day").hasPrefix(s(q, "month")) }
        default: return ["error": "unknown"]
        }
        db = ["rows": rows, "items": items, "kv": kv, "tickets": tickets, "card": card]
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: db).write(to: file, options: .atomic)
        return out
    }
}
