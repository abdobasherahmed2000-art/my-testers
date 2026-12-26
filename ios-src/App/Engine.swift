import Foundation
import Security
import UIKit
import WebKit

let BASE = "https://smc.smcegy.com"
let HOME_URL = BASE + "/smc"
let SEARCH_URL = BASE + "/smc/Decrees"

/** Only https://smc.smcegy.com (port 443) and about:blank. The session cookies never leave this host. */
func isTrusted(_ url: URL?) -> Bool {
    guard let u = url else { return false }
    if u.absoluteString == "about:blank" { return true }
    return u.scheme == "https" && u.host == "smc.smcegy.com" && (u.port == nil || u.port == 443)
}

/** The site's last alert(); read from the dispense flow off the main thread. */
final class LockedText {
    private let lock = NSLock(); private var v: String?
    var value: String? { get { lock.lock(); defer { lock.unlock() }; return v } set { lock.lock(); v = newValue; lock.unlock() } }
}

struct RowDto: Identifiable {
    let id = UUID()
    var cells: [String], decreeHref: String, invoicesHref: String, value: String, remaining: String, number: String
    init(_ j: J) {
        cells = j["cells"].items.map { $0.str }; decreeHref = j["decreeHref"].str; invoicesHref = j["invoicesHref"].str
        value = j["value"].str; remaining = j["remaining"].str; number = j["number"].str
    }
    /** The decree number of any length: the list's own column, else the number in its link, else the cell that is exactly [typed]. */
    func decreeNumber(_ typed: String = "") -> String {
        number.ifBlank(Rx(#"/Create/(\d+)"#).find(decreeHref)?.groups[1] ?? "")
            .ifBlank(!typed.isBlankK && cells.contains { ArabicDigits.normalize($0) == typed } ? typed : "")
    }
    var closed: Bool { cells.contains { $0.trimmedK == "مغلق" } }
}

/** A typed decree number opens by itself only on the row with exactly that number; a national ID opens its only decree. */
func directRow(_ rows: [RowDto], _ number: String) -> RowDto? {
    let m = number.isBlankK ? rows : rows.filter { $0.decreeNumber(number) == number }
    return m.count == 1 ? m[0] : nil
}

enum SearchResult { case found([RowDto]), empty, sessionExpired, error(String) }

/** Owns the one WKWebView. It stays in the window (invisible) so the site's scripts keep running. */
@MainActor
final class SMCEngine: NSObject, WKNavigationDelegate, WKUIDelegate {
    static let EVAL_TIMEOUT: Double = 15
    let web: WKWebView
    private let smcJs: String
    private(set) var pageSeq = 0
    /** A script went unanswered on this page; cleared when a page finishes loading. */
    private var stuck = false
    let lastAlert = LockedText()
    /** false while the person looks at the site: its messages are theirs to answer. */
    var autoConfirm = true
    var onLog: (String) -> Void = { _ in }

    override init() {
        let url = Bundle.main.url(forResource: "smc", withExtension: "js")!
        smcJs = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        // every page gets smc.js and the desktop layout (the phone layout collapses the DataTables rows)
        cfg.userContentController.addUserScript(WKUserScript(source: smcJs + "\n;window.SMC && SMC.forceDesktop && SMC.forceDesktop();",
                                                             injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 800), configuration: cfg)
        web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
    }

    func absolute(_ href: String) -> String { href.hasPrefix("https://") ? href : (href.hasPrefix("/") ? BASE + href : "") }
    func siteMessage() -> String? { lastAlert.value }
    var currentUrl: String { web.url?.absoluteString ?? "" }

    // MARK: navigation

    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if isTrusted(a.request.url) { decisionHandler(Sim.policy(w, a, "sim-smc")) } else { onLog("تم منع انتقال غير موثوق"); decisionHandler(.cancel) }
    }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        guard isTrusted(w.url), w.url?.absoluteString != "about:blank" else { return }
        stuck = false; pageSeq += 1
    }

    /** iOS closed the page's process (memory): scripts answer «nothing» at once until a page loads again. */
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) {
        stuck = true; onLog("صفحة الموقع اتقفلت لوحدها (الذاكرة)")
        if !autoConfirm { w.reload() }
    }

    // the site reports refused searches and «تم إضافة الأدوية المختارة» with alert(): keep the text, press OK ourselves
    func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping () -> Void) {
        lastAlert.value = m; onLog("رسالة الموقع: \(m.prefix(160))")
        if autoConfirm { completionHandler(); return }
        present(m, cancel: nil) { _ in completionHandler() }
    }
    // the row's «إلغاء» asks confirm("هل تريد الحذف؟"): OK for that one only; any other confirm stays with the person
    func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        onLog("رسالة الموقع: \(m.prefix(160))")
        if autoConfirm && m.contains("الحذف") { completionHandler(true); return }
        if autoConfirm { completionHandler(false); return }
        present(m, cancel: "إلغاء") { completionHandler($0) }
    }
    private func present(_ m: String, cancel: String?, _ done: @escaping (Bool) -> Void) {
        let a = UIAlertController(title: nil, message: m, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "تمام", style: .default) { _ in done(true) })
        if let c = cancel { a.addAction(UIAlertAction(title: c, style: .cancel) { _ in done(false) }) }
        let root = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
        var top = root; while let p = top?.presentedViewController { top = p }
        if let t = top { t.present(a, animated: true) } else { done(cancel == nil) }
    }

    func load(_ url: String, timeout: Double = 20) async -> Bool {
        lastAlert.value = nil
        guard let u = URL(string: url), isTrusted(u) else { return false }
        let seq = pageSeq
        Sim.load(web, u, "sim-smc")
        if await waitPageChange(seq, timeout) { return true }
        // a decree page still fetching something may never report «finished», though it is usable
        let ready = (await evalRaw("document.readyState") as? String).map { $0 != "loading" } ?? false
        onLog("الصفحة ما خلصتش تحميل في \(Int(timeout)) ثانية")
        guard ready, web.url?.path == u.path else { return false }
        pageSeq += 1
        _ = await evalString("SMC.forceDesktop()")
        return (await evalRaw("typeof window.SMC") as? String) == "object"
    }

    func waitPageChange(_ seq: Int, _ timeout: Double) async -> Bool {
        var t = 0.0
        while pageSeq == seq && t < timeout { await sleep(0.25); t += 0.25 }
        return pageSeq != seq
    }

    // MARK: scripts

    /** Every script waits 15 s at most; after one goes unanswered the rest answer «nothing» until a page loads again. */
    private func evalRaw(_ js: String) async -> Any? {
        if stuck { return nil }
        let r: Any?? = await withCheckedContinuation { c in
            let once = Once()
            web.evaluateJavaScript(js) { v, _ in if once.first() { c.resume(returning: .some(v)) } }
            DispatchQueue.main.asyncAfter(deadline: .now() + SMCEngine.EVAL_TIMEOUT) { if once.first() { c.resume(returning: .none) } }
        }
        if let v = r { return v }
        stuck = true
        onLog("الصفحة ما ردتش في \(Int(SMCEngine.EVAL_TIMEOUT)) ثانية" + (lastAlert.value.map { " — آخر رسالة من الموقع: \($0.prefix(120))" } ?? ""))
        return nil
    }

    func evalString(_ js: String) async -> String {
        if (await evalRaw("typeof window.SMC") as? String) != "object" { _ = await evalRaw(smcJs) }
        return (await evalRaw(js) as? String) ?? ""
    }
    func evalJ(_ js: String) async -> J { MiniJson.parseOrNull(await evalString(js)) ?? .null }

    func classify() async -> (kind: String, path: String) {
        let j = await evalJ("window.SMC && typeof SMC.classify === 'function' ? SMC.classify() : ''")
        if j["kind"].str != "" && j["kind"].str != "unknown" { return (j["kind"].str, j["path"].str) }
        let f = await evalJ("""
            JSON.stringify((function(){
              var u=document.querySelector('#username,input[name="username"],input[name="UserName"]');
              var p=document.querySelector('#password,input[name="password"],input[name="Password"]');
              var f=document.querySelector('#loginForm,form[action*="/smc"]');
              return {kind:(u&&p&&(f||(p&&p.form)))?'login':'unknown',path:location.pathname};
            })())
            """)
        return (f["kind"].str.ifBlank("unknown"), f["path"].str)
    }

    func waitKind(_ kinds: Set<String>, _ timeout: Double) async -> String {
        var k = await classify().kind; var t = 0.0
        while !kinds.contains(k) && t < timeout { await sleep(0.3); t += 0.3; k = await classify().kind }
        return k
    }

    func runOp(_ start: String, timeout: Double = 30) async -> J {
        let id = await evalString(start)
        if id.isEmpty { return .obj([("state", .str("error")), ("error", .str("no_op_id"))]) }
        let t0 = Date()
        while Date().timeIntervalSince(t0) < timeout {
            await sleep(0.2)
            let r = await evalJ("SMC.poll(\(MiniJson.quote(id)))")
            if r.isObj && r["state"].str != "pending" { return r }
        }
        return .obj([("state", .str("timeout"))])
    }

    /** Decree number / national ID only; the site's own date boxes stay as they are. */
    func search(number: String, nid: String) async -> SearchResult {
        lastAlert.value = nil
        var kind = await classify().kind
        if kind != "search" {
            if !(await load(SEARCH_URL)) { return .error("تعذر فتح صفحة البحث") }
            kind = await waitKind(["search", "login"], 3)
        }
        if kind == "login" { return .sessionExpired }
        let q = #"{"number":\#(MiniJson.quote(number)),"nationalId":\#(MiniJson.quote(nid)),"name":"","from":"","to":""}"#
        let r = await runOp("SMC.startSearch(\(q))")
        let rows = r["rows"].items.map(RowDto.init)
        switch r["state"].str {
        case "done" where !rows.isEmpty: return .found(rows)
        case "done": return (await classify().kind) == "login" ? .sessionExpired : .empty
        default:
            return .error(lastAlert.value.map { "الموقع رد: \($0)" } ?? r["error"].str.ifBlank(r["state"].str == "timeout" ? "الموقع ما ردّش على البحث" : r["state"].str))
        }
    }

    /** Diagnosis / procedure / duration of decrees in a search result, read without leaving the page. */
    func peekDecrees(_ hrefs: [String]) async -> [J] {
        let list = "[" + hrefs.map { MiniJson.quote($0) }.joined(separator: ",") + "]"
        return await runOp("SMC.peekDecrees(\(list))", timeout: 45)["filled"].items
    }

    func call(_ fn: String, _ args: String...) async -> String { await evalString("SMC.\(fn)(\(args.joined(separator: ",")))") }

    func logout() async {
        let store = web.configuration.websiteDataStore
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }

    func installCookies(_ cookies: [HTTPCookie]) async {
        let store = web.configuration.websiteDataStore.httpCookieStore
        // a cookie of the same name the site set itself (another path or domain form) would be sent beside ours and win: drop it first
        let names = Set(cookies.map { $0.name })
        for c in await store.allCookies() where c.domain.hasSuffix("smcegy.com") && names.contains(c.name) { await store.deleteCookie(c) }
        // as in the first build, which logged in and saved fine: name and value only, on the site's host and path /
        for k in cookies {
            if let c = HTTPCookie(properties: [.name: k.name, .value: k.value, .domain: "smc.smcegy.com", .path: "/", .secure: "TRUE"]) { await store.setCookie(c) }
        }
        let now = await store.allCookies().filter { $0.domain.hasSuffix("smcegy.com") }
        // names and paths only, never values: enough to see a missing or doubled session cookie in «السجل»
        onLog("الكوكيز: " + now.map { "\($0.name)@\($0.domain)\($0.path)" }.joined(separator: "، "))
    }
}

extension SMCEngine {
    /** The site's cookies as the web view holds them now. */
    func siteCookies() async -> [HTTPCookie] {
        await web.configuration.websiteDataStore.httpCookieStore.allCookies().filter { $0.domain.hasSuffix("smcegy.com") }
    }
}

/** true only the first time: one answer per script, whichever comes first. */
final class Once { private let lock = NSLock(); private var done = false
    func first() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true } }

func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }

/** Only the login POST, natively; the session cookies are then handed to the web view. */
enum HttpLogin {
    private static let tokenRe = Rx(#"<input\b[^>]*\bname=["']__RequestVerificationToken["'][^>]*\bvalue=["']([^"']+)["']"#, ignoreCase: true)
    private static let tokenRe2 = Rx(#"<input\b[^>]*\bvalue=["']([^"']+)["'][^>]*\bname=["']__RequestVerificationToken["']"#, ignoreCase: true)

    final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
    private static let noRedirect = NoRedirect()
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false; c.httpCookieAcceptPolicy = .never; c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c, delegate: noRedirect, delegateQueue: nil)
    }()

    static func token(_ html: String) -> String { tokenRe.find(html)?.groups[1] ?? tokenRe2.find(html)?.groups[1] ?? "" }
    static func isAuthenticated(_ html: String) -> Bool { html.range(of: "id=\"dLabel\"", options: .caseInsensitive) != nil && html.contains("مرحباً") }

    struct Resp { var body: String; var url: URL; var status: Int; var location: String?; var cookies: [HTTPCookie] }

    static func request(_ url: URL, _ method: String, _ cookies: [HTTPCookie], _ body: String? = nil) async throws -> Resp {
        await sleep(0.5) // the pretend site: any user name, password x
        let ok = method == "POST" ? (body ?? "").hasSuffix("&password=x") : cookies.contains { $0.name == "smc" && $0.value == "1" }
        let c = HTTPCookie(properties: [.name: "smc", .value: "1", .domain: "smc.smcegy.com", .path: "/"])
        return Resp(body: ok ? "<a id=\"dLabel\">مرحباً</a>" : "<input name=\"__RequestVerificationToken\" value=\"sim\">", url: url, status: 200, location: nil, cookies: ok ? [c].compactMap { $0 } : [])
    }
    static func realRequest(_ url: URL, _ method: String, _ cookies: [HTTPCookie], _ body: String? = nil) async throws -> Resp {
        var r = URLRequest(url: url); r.httpMethod = method; r.cachePolicy = .reloadIgnoringLocalCacheData
        r.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148", forHTTPHeaderField: "User-Agent")
        r.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        if !cookies.isEmpty { r.setValue(cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie") }
        if let b = body { r.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type"); r.httpBody = b.data(using: .utf8) }
        let (data, resp) = try await session.data(for: r, delegate: noRedirect)
        let h = resp as? HTTPURLResponse
        let headers = (h?.allHeaderFields as? [String: String]) ?? [:]
        let got = HTTPCookie.cookies(withResponseHeaderFields: headers, for: url)
        return Resp(body: String(decoding: data, as: UTF8.self), url: url, status: h?.statusCode ?? 0, location: h?.value(forHTTPHeaderField: "Location"), cookies: got)
    }

    static func merge(_ a: [HTTPCookie], _ b: [HTTPCookie]) -> [HTTPCookie] {
        var out = a.filter { x in !b.contains { $0.name == x.name } }; out += b; return out
    }
    private static func form(_ pairs: [(String, String)]) -> String {
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._*")
        return pairs.map { "\($0.0.addingPercentEncoding(withAllowedCharacters: allowed)!)=\($0.1.addingPercentEncoding(withAllowedCharacters: allowed)!)" }.joined(separator: "&")
    }

    /** Is the web view's session still logged in? nil = no answer (internet). */
    static func sessionAlive(_ cookies: [HTTPCookie]) async -> (Bool?, [HTTPCookie]) {
        if cookies.isEmpty { return (false, []) }
        guard let r = try? await request(URL(string: HOME_URL)!, "GET", cookies) else { return (nil, []) }
        if (300...399).contains(r.status) { return (false, r.cookies) }
        if isAuthenticated(r.body) { return (true, r.cookies) }
        return (token(r.body).isEmpty ? nil : false, r.cookies)
    }

    /** nil cookies + reason on failure. */
    static func authenticate(_ user: String, _ pass: String) async -> (cookies: [HTTPCookie]?, reason: String) {
        do {
            let home = URL(string: HOME_URL)!
            let get = try await request(home, "GET", [])
            let t = token(get.body)
            if t.isEmpty { return (nil, "لم يتم العثور على رمز حماية تسجيل الدخول") }
            var cookies = get.cookies
            var r = try await request(home, "POST", cookies, form([("__RequestVerificationToken", t), ("username", user), ("password", pass)]))
            cookies = merge(cookies, r.cookies)
            var hops = 0
            while (300...399).contains(r.status), let loc = r.location, !loc.isEmpty, hops < 6 {
                guard let next = URL(string: loc, relativeTo: r.url)?.absoluteURL, isTrusted(next) else { return (nil, "الموقع حوّل الدخول لعنوان غريب؛ وقفت") }
                r = try await request(next, "GET", cookies); cookies = merge(cookies, r.cookies); hops += 1
            }
            if !isAuthenticated(r.body) { return (nil, "الموقع رفض اسم المستخدم أو كلمة السر") }
            return (cookies, "")
        } catch {
            return (nil, "تعذر الاتصال بالموقع؛ اتأكد من النت")
        }
    }
}

/** Saved logins, only in the iOS Keychain (this device, after first unlock). */
enum Keychain {
    private static let accounts = "smchelper.accounts"
    static func read(_ service: String = accounts) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecReturnData as String: true]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    @discardableResult static func write(_ s: String, _ service: String = accounts) -> Bool {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        if s.isEmpty { let r = SecItemDelete(q as CFDictionary); return r == errSecSuccess || r == errSecItemNotFound }
        // in place: a write that fails leaves the saved logins as they were
        let up = SecItemUpdate(q as CFDictionary, [kSecValueData as String: Data(s.utf8)] as CFDictionary)
        if up != errSecItemNotFound { return up == errSecSuccess }
        var add = q; add[kSecValueData as String] = Data(s.utf8); add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}

/** SiteGateway over the web engine. Every change waits for the site's own reload before returning. */
final class SiteImpl: SiteGateway {
    let engine: SMCEngine
    let log: (String) -> Void
    /** Logs in again with the saved login; only page opens use it, never a save. */
    let relogin: () async -> Bool
    private var invoicesBefore = 0
    private var receiptsBefore = Set<String>()
    private var months = ""
    init(_ engine: SMCEngine, log: @escaping (String) -> Void, relogin: @escaping () async -> Bool) { self.engine = engine; self.log = log; self.relogin = relogin }

    private func ok(_ s: String, _ key: String) -> Bool { MiniJson.parseOrNull(s)?[key].isTrue ?? false }
    private func q(_ s: String) -> String { MiniJson.quote(s) }

    func siteMessage() -> String? { engine.lastAlert.value }

    func open(_ href: String) async -> Bool {
        let url = await engine.absolute(href)
        if url.isEmpty { return false }
        if !(await engine.load(url)) { return false }
        if (await engine.classify().kind) == "login" {
            guard await relogin(), await engine.load(url), (await engine.classify().kind) != "login" else { log("الجلسة انتهت؛ سجّل الدخول تاني"); return false }
            log("الجلسة كانت وقعت؛ دخلت تاني لوحدي ✓")
        }
        let same = SitePages.samePage(await engine.currentUrl, url)
        if !same { log("الموقع فتح صفحة غير المطلوبة") }
        return same
    }
    func readDecree() async -> String { await engine.call("readDecree") }
    func readInvoiceCount() async -> Int? { DispenseFlow.parseInvoiceCount(await engine.call("readInvoicesList")) }

    func startProcessing() async -> Bool {
        let seq = await engine.pageSeq
        if !ok(await engine.call("startProcessing"), "clicked") { return false }
        _ = await engine.waitPageChange(seq, 8)
        for _ in 0..<20 { if ok(await engine.call("readDecree"), "started") { return true }; await sleep(0.3) }
        return false
    }

    private func monthly() async -> J { await engine.evalJ("SMC.readMonthlyInvoices()") }
    private func receipts(_ t: J) -> [(receipt: String, title: String)] {
        t["rows"].items.map { r in let c = r["cells"].items.map { $0.str }; return (ArabicDigits.normalize(c.first ?? ""), c.getOrNull(1) ?? "") }
    }
    func openMonthlyInvoices() async -> Bool {
        let seq = await engine.pageSeq
        let decree = Rx(#"/DecreeTreatmentProcedure/Create/(\d+)"#).find(await engine.currentUrl)?.groups[1]
        if !ok(await engine.call("openMonthlyInvoice"), "clicked") { return false }
        _ = await engine.waitPageChange(seq, 15)
        var t = await monthly()
        for _ in 0..<16 { if t["present"].isTrue && (t["count"].double ?? 0) > 0 { break }; await sleep(0.25); t = await monthly() }
        // the button's navigation sometimes never reports back: open the same page directly once
        if !t["present"].isTrue, let d = decree, await open("/smc/HospDecreeReceipts/Create?decreeId=\(d)") {
            t = await monthly()
            for _ in 0..<16 { if t["present"].isTrue && (t["count"].double ?? 0) > 0 { break }; await sleep(0.25); t = await monthly() }
        }
        invoicesBefore = Int(t["count"].double ?? 0); receiptsBefore = Set(receipts(t).map { $0.receipt })
        return t["present"].isTrue
    }
    func setInvoiceMonths(_ months: String) async -> Bool { self.months = months; return ok(await engine.call("setInvoiceMonths", q(months)), "ok") }
    func addMonthlyInvoice() async -> Bool {
        if !ok(await engine.call("addMonthlyInvoice"), "clicked") { return false }
        for _ in 0..<80 {
            await sleep(0.25)
            let t = await monthly()
            if SitePages.isNewInvoice(receiptsBefore, receipts(t), months) || (invoicesBefore > 0 && Int(t["count"].double ?? 0) > invoicesBefore) { return true }
        }
        return false
    }
    func openModal(_ scope: String) async -> Bool {
        let r = MiniJson.parseOrNull(await engine.call("openModal", q(scope))) ?? .null
        if r["ready"].isTrue { return true }
        if !r["clicked"].isTrue { return false }
        for _ in 0..<30 { await sleep(0.25); if ok(await engine.call("modalReady", q(scope)), "ready") { return true } }
        return false
    }
    // «الكود مش موجود» mid-invoice that worked on a second try: search again before giving up
    func search(_ scope: String, _ code: String) async -> Bool {
        for attempt in 0..<3 {
            if attempt > 0 { await sleep(1.5) }
            let r = await engine.runOp("SMC.entrySearch(\(q(scope)),\(q(code)))")
            if r["state"].str == "done" && r["rows"].items.contains(where: { row in let c = row["cells"].items.map { $0.str }; return c.getOrNull(1) == code || c.contains(code) }) { return true }
        }
        return false
    }
    func fill(_ scope: String, _ row: SiteRow, _ dateIso: String) async -> String? {
        let payload = #"{"code":\#(q(row.code)),"qty":\#(q(String(row.qty))),"total":\#(q(row.total.plain)),"dateISO":\#(q(dateIso)),"note":\#(q(row.note)),"pick":\#(q(row.pickFirst ? "first" : ""))}"#
        let r = MiniJson.parseOrNull(await engine.call("entryFill", q(scope), payload)) ?? .null
        if r["ok"].isTrue { return nil }
        switch r["error"] {
        case .str("multiple_rows"): return "الكود له أكتر من صف في الموقع"
        case .str("no_row"): return "الصف مش ظاهر بعد البحث"
        case .str("not_checked"): return "مربع الاختيار جنب الصنف ما اتعلمش"
        case .str("total_not_updated"): return "الإجمالي في الموقع لسه \(r["read"]["shownTotal"].str.ifBlank("؟")) مش \(row.total.plain)، فما ضفتش"
        case .null: return "القيم ما اتكتبتش صح (الكمية/الإجمالي/التاريخ)"
        case let e: return e.str
        }
    }
    /** إضافة counts only when the number on the button goes up. */
    func add(_ scope: String) async -> Bool {
        let r = MiniJson.parseOrNull(await engine.call("entryAdd", q(scope))) ?? .null
        if !r["clicked"].isTrue { return false }
        let before = r["before"].double ?? 0
        for _ in 0..<12 {
            if let n = (MiniJson.parseOrNull(await engine.call("entryCount", q(scope))) ?? .null)["count"].double, n > before { return true }
            await sleep(0.25)
        }
        return false
    }
    func readPastInvoices() async throws -> [PastInvoice] {
        let o = await engine.evalJ("SMC.readInvoicesList()")
        let headers = o["headers"].items.map { $0.str }
        func col(_ re: Rx, _ fallback: Int) -> Int { headers.firstIndex { re.contains($0) } ?? fallback }
        let ri = col(Rx("فاتورة رقم|كود"), 0), ti = col(Rx("^فاتورة$|عنوان"), 1), si = col(Rx("حالة"), 7)
        let list = o["rows"].items.map { $0["cells"].items.map { $0.str } }
            .map { c in (ArabicDigits.normalize(c.getOrNull(ri) ?? ""), c.getOrNull(ti) ?? "", c.getOrNull(si) ?? "") }
            .filter { !$0.0.isEmpty }
        var out: [PastInvoice] = []
        for (receipt, title, status) in list {
            var d: J = .null
            if await open("/smc/HospDecreeReceipts/Details/\(receipt)") {
                for _ in 0..<8 { d = await engine.evalJ("SMC.readInvoiceDetails()"); if d["present"].isTrue { break }; await sleep(0.25) }
            }
            // the receipt writes 02/12/2026 as day/month: never read it as M/d
            out.append(PastInvoice(receipt, title, status, InvoiceEdit.parseDate(d["firstDispenseDate"].str), d["notes"].items.map { $0.str }))
        }
        return out
    }
    func savedLines() async -> [String]? {
        let r = await engine.evalJ("SMC.readSavedLines()")
        return r["present"].isTrue ? r["rows"].items.map { $0["cells"].items.map { $0.str }.joined(separator: " · ") } : nil
    }
    func save(_ scope: String) async -> Bool {
        let seq = await engine.pageSeq
        if !ok(await engine.call("entrySave", q(scope)), "clicked") { return false }
        return await engine.waitPageChange(seq, 25)
    }
}
