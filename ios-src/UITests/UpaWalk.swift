import XCTest

/** Walks the pretend copy as he would: signs in on both sites, equalises a custody, receives a permit, moves it, adds an opening balance. */
final class UpaWalk: XCTestCase {
    private let app = XCUIApplication(), out = URL(fileURLWithPath: "/tmp/upa-shots")
    private var n = 0
    override func setUp() { continueAfterFailure = false }

    private func shot(_ s: String) {
        n += 1; try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let f = "\(name.contains("Kidney") ? "k" : name.contains("Permit") ? "p" : name.contains("Pages") ? "t" : name.contains("Order") ? "o" : name.contains("Units") ? "u" : name.contains("Surplus") ? "s" : name.contains("Opening") ? "b" : "m")\(String(format: "%02d", n))-\(s)"
        try? XCUIScreen.main.screenshot().image.jpegData(compressionQuality: 0.6)?.write(to: out.appendingPathComponent(f + ".jpg"))
    }
    override func tearDown() {
        shot("end"); try? app.debugDescription.write(to: out.appendingPathComponent("tree-\(name.filter { $0.isLetter }).txt"), atomically: true, encoding: .utf8)
    }
    private func has(_ s: String) -> NSPredicate { NSPredicate(format: "label CONTAINS %@", s) }
    /** iOS offers to keep the password, over the app, whenever it likes. A press while it still moves is lost, so this is asked again and again. */
    private func offer() -> Bool {
        let b = app.buttons.matching(NSPredicate(format: "label IN %@", ["Not Now", "ليس الآن"])).firstMatch
        if !b.exists { return false }
        if b.isHittable { b.tap() }
        sleep(1); return true
    }
    @discardableResult private func see(_ s: String, _ wait: Double = 60) -> XCUIElement {
        let e = app.descendants(matching: .any).matching(has(s)).firstMatch
        XCTAssertTrue(e.waitForExistence(timeout: wait), "not seen: \(s)"); return e
    }
    private func gone(_ s: String, _ wait: Double = 60) {
        let e = app.descendants(matching: .any).matching(has(s)).firstMatch
        XCTAssertEqual(.completed, XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: e)], timeout: wait), "still there: \(s)")
    }
    /** Presses the button [s], going down the page for it, once no job is over it. */
    private func tap(_ s: String, _ wait: Double = 60) {
        let b = app.buttons.matching(has(s)).firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: wait), "no button: \(s)")
        let end = Date().addingTimeInterval(wait), swipes = Date().addingTimeInterval(20)
        while Date() < end {
            if offer() { continue }
            // in sight, and said to be out of reach: a finger on its place decides, and what has to open after it is looked for anyway
            if Date() > swipes && !b.isHittable && b.isEnabled && app.windows.firstMatch.frame.contains(b.frame) {
                print("FINGER \(s): \(b.frame)"); shot("finger"); b.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap(); return
            }
            if !b.isHittable { app.swipeUp(velocity: .slow) } else if !b.isEnabled { usleep(300_000) } else { break }
        }
        XCTAssertTrue(b.isHittable, "can't be pressed: \(s)"); XCTAssertTrue(b.isEnabled, "stays off: \(s)"); b.tap()
    }
    private func start() {
        app.launch()
        let u = app.textFields.firstMatch
        if u.waitForExistence(timeout: 15) && app.secureTextFields.firstMatch.exists {
            u.tap(); u.typeText("tester"); app.secureTextFields.firstMatch.tap(); app.secureTextFields.firstMatch.typeText("x")
            shot("login"); tap("دخول")
            for _ in 0..<20 { if offer() { break }; sleep(1) }
        }
        tap("منظومة UPA")
        // the button was on when it was pressed: when nothing opens now, that is the app's fault and not the walk's
        XCTAssertTrue(app.buttons.matching(has("→ رجوع")).firstMatch.waitForExistence(timeout: 30), "pressed while on, and UPA's screen did not open")
    }
    private func upa(_ user: String) {
        // the decrees' page lies under it, so: the page that asks for a password
        let page = app.webViews.containing(.secureTextField, identifier: nil).firstMatch, w = page.textFields.firstMatch
        XCTAssertTrue(w.waitForExistence(timeout: 60), "UPA's login page"); shot("upa-login")
        sleep(3) // the app writes the user name he had the last time
        let old = w.value as? String ?? ""
        if old != user {
            w.tap(); if !app.keyboards.firstMatch.waitForExistence(timeout: 4) { w.tap() }
            w.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + user)
        }
        _ = offer()
        let p = page.secureTextFields.firstMatch; p.tap(); p.typeText("x")
        let go = page.buttons.matching(has("دخول")).firstMatch
        if !go.isHittable { app.swipeUp(velocity: .slow) }
        go.tap()
    }

    func test1MatchEqualises() {
        start(); upa("pharmacist"); see("عهدة النفقة", 40); sleep(6); shot("home")
        tap("ظبط العهدة دلوقتي"); see("النتيجة|هتتخصم|محتاج ردك".components(separatedBy: "|")[1], 40); shot("confirm")
        tap("تنفيذ الاستهلاك"); sleep(3); shot("sending"); sleep(12); shot("after-use")
    }
    func test2PermitIsReceivedAndMoved() {
        start(); upa("pharmacist"); see("عهدة النفقة", 40); sleep(6)
        tap("الأذونات"); see("راجع واقبل", 40); shot("permits"); tap("راجع واقبل"); see("قبول الإذن كله", 30); shot("permit")
        tap("قبول الإذن كله"); see("النتيجة", 60); sleep(6); shot("received")
        tap("انقلها للصيدلية"); see("انقل دلوقتي"); shot("move"); tap("انقل دلوقتي")
        upa("admin"); sleep(5); see("النتيجة", 60); sleep(5); shot("moved")
    }
    func test3PagesOpen() {
        start(); upa("pharmacist"); see("عهدة النفقة", 40); sleep(6)
        for (b, s) in [("راجع الناحيتين", "review"), ("المنصرف بالأيام", "days"), ("طلب أدوية", "order"), ("متابعة الطلبات", "track"), ("ربط الأصناف", "links"), ("الأوتوماتيك", "auto"), ("قرب الانتهاء", "expiry"), ("اللي اتسجل", "log"), ("افتح موقع UPA", "site")] {
            tap(b); sleep(7); shot(s)
            tap("→ رجوع"); see("البضاعة", 40); app.swipeDown(); app.swipeDown()
        }
        app.terminate(); start(); upa("pharmacist"); see("عهدة النفقة", 40); shot("again") // the saved user names are offered
    }
    func test4Kidney() {
        start(); upa("pharmacist"); see("عهدة النفقة", 40); sleep(5)
        tap("الكلى"); see("عهدة الكلى", 40); sleep(6); shot("kidney")
        tap("راجع الناحيتين"); sleep(9); shot("review"); app.swipeUp(); shot("review2"); app.swipeUp(); shot("review3")
    }
    private func box(_ hint: String) -> XCUIElement {
        let e = app.textFields.matching(NSPredicate(format: "placeholderValue CONTAINS %@ OR label CONTAINS %@", hint, hint)).firstMatch
        XCTAssertTrue(e.waitForExistence(timeout: 25), "no box: \(hint)"); return e
    }
    private func write(_ hint: String, _ text: String) {
        let e = box(hint), end = Date().addingTimeInterval(20)
        while !e.isHittable && Date() < end { app.swipeUp(velocity: .slow) }
        e.tap(); if let old = e.value as? String, old != e.placeholderValue { e.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count)) }
        e.typeText(text)
    }
    /** The button of the question, not the one of the same name on the page under it: the question's has «رجوع» of its own below it. One press must do. */
    private func yes(_ s: String) {
        let back = app.buttons.matching(NSPredicate(format: "label == %@", "رجوع")).allElementsBoundByIndex.last!, all = app.buttons.matching(has(s)).allElementsBoundByIndex
        for b in all { print("YES \(s): \(b.frame) hittable \(b.isHittable)") }
        let b = all.filter { $0.frame.minY < back.frame.minY && $0.isHittable }.max { $0.frame.minY < $1.frame.minY }!
        b.tap(); sleep(1); print("YES after: \(back.exists)"); shot("pressed")
    }

    func test5Order() {
        start(); upa("pharmacist"); see("عهدة النفقة", 40); sleep(6)
        tap("طلب أدوية"); see("دوّر على صنف في كتالوج", 40); write("اسم الصنف أو المادة", "Ringer"); tap("دوّر"); sleep(5); shot("order-found")
        write("الكمية بالوحدة", "100"); shot("order-typed"); tap("ضيف"); sleep(6); app.swipeDown(); app.swipeDown(); shot("order-basket")
        tap("ابعت الطلب"); write("اسم المسئول", "test"); shot("order-question"); yes("ابعت الطلب"); see("اتبعت ✓", 40); shot("order-sent")
    }
    func test6Units() {
        start(); upa("pharmacist"); see("عهدة النفقة", 40); sleep(6)
        tap("ربط الأصناف"); write("دوّر على صنف", "2786"); sleep(1); tap("كونكور"); tap("غيّر عدد الوحدات"); shot("units"); write("مثلاً 10", "14"); shot("units-typed"); yes("احفظ")
        see("= 14 على UPA"); shot("units-kept")
        write("دوّر على صنف", "2786"); sleep(1); tap("كونكور"); tap("غيّر عدد الوحدات"); write("مثلاً 10", "10"); yes("احفظ"); see("= 10 على UPA")
    }
    func test7Surplus() {
        start(); upa("pharmacist"); see("عهدة النفقة", 40); sleep(6)
        tap("الكلى"); see("عهدة الكلى", 40); sleep(6) // the pretend نفقة has no surplus but an expired batch, which has its own button
        tap("راجع الناحيتين"); sleep(8); tap("اخصم الزيادة"); see("السبب (بيتكتب على UPA)", 40); shot("surplus"); yes("راجع")
        see("تنفيذ الاستهلاك"); shot("surplus-review"); yes("تنفيذ الاستهلاك"); see("النتيجة", 60); sleep(3); shot("surplus-done")
    }
    /** Not one of those that decide: how the pretend site answers its windows on an iPhone was never seen. */
    func test8Opening() {
        start(); upa("pharmacist"); see("عهدة النفقة", 40); sleep(6)
        tap("راجع الناحيتين"); sleep(10); tap("ضيف الناقص"); see("ضيفهم على UPA", 40); shot("opening")
        // the second item has no batch or dates to go by, and the app rightly refuses it: zero leaves it for later
        let q = app.textFields.matching(NSPredicate(format: "placeholderValue == %@", "كام")).element(boundBy: 1), end = Date().addingTimeInterval(20)
        while !q.isHittable && Date() < end { app.swipeUp(velocity: .slow) }
        q.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap(); q.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2) + "0")
        XCTAssertEqual(q.value as? String, "0"); shot("opening-zero")
        tap("ضيفهم على UPA"); sleep(8); shot("opening-next")
        if app.webViews.secureTextFields.firstMatch.isHittable { upa("admin"); sleep(8) }
        see("الكود المتغير", 40); write("6 أرقام", "123456")
        let fixed = app.secureTextFields.firstMatch; fixed.tap(); fixed.typeText("1111"); shot("opening-codes"); yes("ضيف"); see("النتيجة", 90); sleep(3); shot("opening-done")
    }
}
