import UIKit
import WebKit

/**
 * UPA's own page, kept as long as the app lives: the login is in the page, so closing it would mean logging in again. He logs in by hand on
 * it (reCAPTCHA); the app never sees or keeps the password. The second page is a second login beside the first (port of UpaSite.kt).
 */
@MainActor
final class UpaSite: NSObject, UpaService, WKNavigationDelegate, WKUIDelegate {
    static let shared = UpaSite()
    static let HOME = URL(string: "https://sc.upa.gov.eg/")!
    private nonisolated static let EVAL = 15.0, ANSWER = 90.0

    /** [user]: what is written in the login page's username. */
    struct Page { var login = false, ready = false, user = "" }
    /** [pages]: the site's pages its account has; empty = nobody is in. [user]: whose it is, as typed there. */
    private final class Tab { var web: WKWebView? = nil; var failed = false; var pages: Set<String> = []; var user = "" }
    private let tabs = [Tab(), Tab()]
    private let script: String
    /** iOS closed the page of a login (low memory): the screen opens a new one, and he logs in again. */
    var onGone: (Int) -> Void = { _ in }

    override init() {
        script = Bundle.main.url(forResource: "upa", withExtension: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        super.init()
    }

    /** The page did not open (no internet). */
    func failed(_ i: Int) -> Bool { tabs[i].failed }
    func user(_ i: Int) -> String { tabs[i].user }
    func named(_ i: Int, _ user: String) { tabs[i].user = user }
    func pages(_ i: Int) -> Set<String> { tabs[i].pages }
    /** The login whose account has the site's page [path]. */
    func tab(_ path: String) -> Int? { tabs.firstIndex { $0.pages.contains(path) } }
    func opened(_ i: Int) -> Bool { tabs[i].web != nil }

    func attach(_ i: Int) -> WKWebView {
        if let w = tabs[i].web { return w }
        let cfg = WKWebViewConfiguration(); cfg.websiteDataStore = .default()
        let w = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 700), configuration: cfg)
        w.navigationDelegate = self; w.uiDelegate = self
        tabs[i].web = w; Sim.load(w, UpaSite.HOME, "sim-upa")
        return w
    }
    private func tab(of w: WKWebView) -> Int? { tabs.firstIndex { $0.web === w } }
    private func ours(_ u: URL) -> Bool { u.scheme == "https" && u.host == "sc.upa.gov.eg" && (u.port == nil || u.port == 443) }

    // MARK: the page

    // the site moves inside one page; any other address he presses (a file, a help video) opens in Safari, or the login would go with the page
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let u = a.request.url else { return decisionHandler(.cancel) }
        if let f = a.targetFrame, !f.isMainFrame { return decisionHandler(.allow) }
        if a.targetFrame != nil, u.absoluteString == "about:blank" || (ours(u) && u.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).isEmpty) { return decisionHandler(Sim.policy(w, a, "sim-upa")) }
        if u.scheme == "https", a.navigationType == .linkActivated || (a.navigationType == .other && !ours(u) && w.url != nil) { UIApplication.shared.open(u) }
        decisionHandler(.cancel)
    }
    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = a.request.url, u.scheme == "https" { UIApplication.shared.open(u) }
        return nil
    }
    // iOS drops the page's own messages when nobody shows them
    func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping () -> Void) { ask(m, nil) { _ in completionHandler() } }
    func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) { ask(m, "إلغاء", completionHandler) }
    private func ask(_ m: String, _ no: String?, _ done: @escaping (Bool) -> Void) {
        var top = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
        while let p = top?.presentedViewController {
            // over one that is closing iOS shows nothing, and the page would never get its answer
            if p.isBeingDismissed { Task { try? await Task.sleep(nanoseconds: 300_000_000); self.ask(m, no, done) }; return }
            top = p
        }
        let a = UIAlertController(title: nil, message: m, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "تمام", style: .default) { _ in done(true) })
        if let n = no { a.addAction(UIAlertAction(title: n, style: .cancel) { _ in done(false) }) }
        if let t = top { t.present(a, animated: true) } else { done(no == nil) }
    }
    func webView(_ w: WKWebView, didStartProvisionalNavigation n: WKNavigation!) { if let i = tab(of: w) { tabs[i].failed = false } }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { lost(w, e) }
    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { lost(w, e) }
    private func lost(_ w: WKWebView, _ e: Error) { if (e as NSError).code != NSURLErrorCancelled, let i = tab(of: w) { tabs[i].failed = true } }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) {
        guard let i = tab(of: w) else { return }
        tabs[i].web = nil; tabs[i].pages = []; onGone(i)
    }

    // MARK: scripts

    /** The page may have reloaded by itself, so the script goes along every time; a second copy changes nothing. "" = no answer. */
    private func eval(_ t: Tab, _ js: String) async -> String {
        guard let w = t.web else { return "" }
        return await withCheckedContinuation { c in
            let once = Once()
            w.evaluateJavaScript(script + "\n" + js) { v, _ in if once.first() { c.resume(returning: v as? String ?? "") } }
            DispatchQueue.main.asyncAfter(deadline: .now() + UpaSite.EVAL) { if once.first() { c.resume(returning: "") } }
        }
    }
    func page(_ i: Int) async -> Page {
        guard let j = MiniJson.parseOrNull(await eval(tabs[i], "UPA.page()")) else { return Page() }
        return Page(login: j["login"].isTrue, ready: j["ready"].isTrue, user: j["user"].str)
    }
    /** Past the login: no password box on the page, and UPA says which pages the account has. */
    func signedIn(_ i: Int) async -> Bool {
        let t = tabs[i], p = await page(i)
        var mine: [String] = []
        if p.ready && !p.login {
            let a = await ask(t, "/config/admin_get_all_user_pages", .obj([]), ["route"])
            if a.ok { mine = a.data.items.map { $0["route"].str } }
        }
        if Task.isCancelled { return false } // no answer to him who stopped asking: the login is as it was
        t.pages = Set(mine.filter { !$0.isEmpty })
        return !t.pages.isEmpty
    }
    /** Types into a box of the open page. false = it has no such box. */
    func type(_ i: Int, _ box: String, _ text: String) async -> Bool { await eval(tabs[i], "String(UPA.type(\(MiniJson.quote(box)),\(MiniJson.quote(text))))") == "true" }
    func go(_ i: Int, _ path: String) async { _ = await eval(tabs[i], "UPA.wide();UPA.go(\(MiniJson.quote(path)));''") }
    /** The old page goes on answering until the new one takes its place, so from now on it says it is not ready. */
    func reload(_ i: Int) {
        let t = tabs[i]; t.failed = false; t.pages = []; t.user = ""
        guard let w = t.web else { return }
        w.evaluateJavaScript("window.UPA&&(UPA.page=()=>'{}');''", completionHandler: nil)
        Sim.load(w, UpaSite.HOME, "sim-upa")
    }

    /** What changes something leaves from the login that has the site's own page for it; everything else from the first that is in. */
    func call(_ service: String, _ params: J, _ keep: [String]?) async -> Answer {
        let page = UpaPages.WRITES[service] ?? UpaPages.OWN[service]
        let its = page.flatMap { p in tabs.first { $0.pages.contains(p) } }
        return await ask(its ?? tabs.first { !$0.pages.isEmpty } ?? tabs[0], service, params, keep)
    }
    private func ask(_ t: Tab, _ service: String, _ params: J, _ keep: [String]?) async -> Answer {
        let args: [J] = [.str(service), params, keep.map { .arr($0.map { .str($0) }) } ?? .null, UpaPages.WRITES[service].map { .str($0) } ?? .null]
        return await run(t, "start", args, UpaSite.ANSWER)
    }
    /** The windows of «الرصيد الافتتاحي» (upa.js): [step] is one of its jobs. */
    func opening(_ step: String, _ with: [J], wait: Double = UpaSite.ANSWER) async -> Answer { await run(tabs[tab(UpaPages.OPENING) ?? 0], step, with, wait) }

    /** A job that was stopped reads as «lost»: of a change, only the balance tells what became of it. */
    private func run(_ t: Tab, _ job: String, _ args: [J], _ wait: Double) async -> Answer {
        if Task.isCancelled { return Answer(false, error: "lost") }
        let id = await eval(t, "UPA.\(job)(\(args.map(MiniJson.write).joined(separator: ",")))")
        if id.isEmpty { return Answer(false, error: "lost") }
        let from = ProcessInfo.processInfo.systemUptime
        while ProcessInfo.processInfo.systemUptime - from < wait {
            await sleep(0.15)
            if Task.isCancelled { return Answer(false, error: "lost") }
            guard let o = MiniJson.parseOrNull(await eval(t, "UPA.poll(\(MiniJson.quote(id)))")), o.isObj else { continue }
            let state = o["state"].str
            if state == "pending" { continue }
            if state == "lost" { return Answer(false, error: "lost") }
            return Answer(o["ok"].isTrue, o["data"], length: o.n("length"), error: o.s("error"))
        }
        return Answer(false, error: "timeout")
    }
}

/** His UPA usernames and the fixed half of the approval code of the entity's admin, in the Keychain of this phone only. The password and the changing half are his to type every time. */
@MainActor
enum UpaVault {
    private static let service = "smchelper.upa"
    private static var all: [String: String] = (Keychain.read(service).flatMap { try? JSONDecoder().decode([String: String].self, from: Data($0.utf8)) }) ?? [:]
    static func get(_ k: String) -> String { all[k] ?? "" }
    /** false = the Keychain did not take it; it is known until the app closes. */
    static func set(_ values: [String: String]) -> Bool {
        let new = all.merging(values) { _, b in b }.filter { !$0.value.isEmpty }
        all = new // what he typed works until the app closes, also when it is not kept
        guard let raw = try? JSONEncoder().encode(new) else { return false }
        return Keychain.write(String(decoding: raw, as: UTF8.self), service)
    }
    static var users: [String] { self.get("users").components(separatedBy: "\n").filter { !$0.isEmpty } }
    /** The pages [user] had the last time, of those the app uses: which account a step needs. */
    static func had(_ user: String) -> [String] { get("pages|\(user)").components(separatedBy: "\n") }
}
