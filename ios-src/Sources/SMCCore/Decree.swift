import Foundation

// Ports of domain/DecreeContextParser.kt, InvoiceMonths.kt, InvoiceEdit.kt, SearchDateRange.kt.

/** What the dispense needs from the decree page (SMC.readDecree output). */
public struct DecreeContext: Equatable {
    public var decreeId: String
    public var decreeNumber: String
    public var startDate: Day?
    /** nil = not shown on the page: the user must pick 90 or 180, never guessed. */
    public var durationDays: Int?
    public var value: Decimal?
    public var remaining: Decimal?
    public var diagnosisCode: String
    public var diagnosisText: String
    public var processingStarted: Bool
    public var processingButtonVisible: Bool
    public var savedRows: Int
    /** «إنتبه! توجد فاتورة معلقة» on the decree page. */
    public var pendingInvoice = false
    public var procedureText = ""
    public var patientName = ""
    public var deceased = false
    public var deathDate = ""
}

public enum DecreeContextParser {
    public static func parse(_ json: String) -> DecreeContext? {
        guard let o = MiniJson.parseOrNull(json), o.isObj else { return nil }
        let kv = o["kv"].entries.map { ($0.0, $0.1.str) }
        func kvFind(_ words: String...) -> String { kv.first { k, _ in words.contains { k.contains($0) } }?.1 ?? "" }
        let start = parseDate(o["decreeDate"].str)
        return DecreeContext(
            decreeId: ArabicDigits.normalize(o["decreeId"].str),
            decreeNumber: ArabicDigits.normalize(kvFind("رقم القرار")),
            startDate: start,
            durationDays: duration(kvFind("مدة"), start, parseDate(kvFind("انتهاء", "نهاية"))),
            value: money(o["value"].str) ?? money(o["totalCost"].str),
            remaining: money(o["remaining"].str),
            diagnosisCode: o["diagnosisCode"].str,
            diagnosisText: kvFind("التشخيص"),
            processingStarted: o["started"].isTrue,
            processingButtonVisible: o["startVisible"].isTrue,
            savedRows: Int(o["savedRows"].double ?? 0),
            pendingInvoice: o["pending"].isTrue,
            procedureText: kvFind("الإجراء", "الاجراء"),
            patientName: kvFind("إسم المريض", "اسم المريض"),
            deceased: o["deceased"].isTrue,
            deathDate: o["deathDate"].str
        )
    }

    public static func money(_ s: String) -> Decimal? {
        let n = ArabicDigits.normalizeDecimal(s.replacingOccurrences(of: ",", with: ""))
        guard !n.isEmpty, let d = Decimal(exact: n) else { return nil }
        return Rx("[-−]\\s*[0-9٠-٩]").contains(s) ? -d : d
    }

    private static let mdy = Rx(#"^(\d{1,2})/(\d{1,2})/(\d{4})$"#)

    /** Hidden DecreeDate is MM/dd/yyyy; tables use dd-MM-yyyy. */
    public static func parseDate(_ raw: String) -> Day? {
        let s = ArabicDigits.toAscii(raw.trimmedK).before(" ")
        if s.isEmpty { return nil }
        if let m = mdy.find(s), let d = Day(Int(m.groups[3])!, Int(m.groups[1])!, Int(m.groups[2])!) { return d }
        if let m = mdy.find(s.replacingOccurrences(of: "-", with: "/")), let d = Day(Int(m.groups[3])!, Int(m.groups[2])!, Int(m.groups[1])!) { return d }
        return Day.parse(s)
    }

    /** "180 يوم" / "6 شهور" / end date. Bare small numbers are months, bigger ones days. */
    public static func duration(_ text: String, _ start: Day?, _ end: Day?) -> Int? {
        if let raw = Rx("[0-9٠-٩]+").find(text)?.value, let n = Int(ArabicDigits.normalize(raw)), n > 0 {
            if text.contains("شهر") || text.contains("اشهر") || text.contains("أشهر") { return n * 30 }
            if text.contains("يوم") || text.contains("ايام") || text.contains("أيام") { return n }
            return n <= 12 ? n * 30 : n
        }
        if let s = start, let e = end, e > s { return s.daysUntil(e) }
        return nil
    }
}

/** One earlier invoice: from the invoices list (title, status) and its receipt page (dispense date, notes). */
public struct PastInvoice: Equatable {
    public var receipt: String, title: String, status: String
    public var dispenseDate: Day?
    public var notes: [String] = []
    public init(_ receipt: String, _ title: String, _ status: String, _ dispenseDate: Day?, _ notes: [String] = []) {
        self.receipt = receipt; self.title = title; self.status = status; self.dispenseDate = dispenseDate; self.notes = notes
    }
    public var pending: Bool { status.trimmedK == "معلق" }
}

public struct InvoicePeriod: Equatable { public var invoice: PastInvoice; public var start: YM?; public var count: Int; public var conflict = "" }

public struct MonthsSummary: Equatable {
    public var periods: [InvoicePeriod], decreeMonths: Int, dispensed: Int, lost: Int, remaining: Int
    public var done: Bool { remaining == 0 }
}

public enum InvoiceMonths {
    /** Day 1–25 → that month; 26+ → the next. */
    public static func monthOf(_ d: Day) -> YM { d.day > 25 ? YM(d).plusMonths(1) : YM(d) }

    private static let runRe = Rx(#"\d{1,2}(?:\s*و\s*\d{1,2})*"#)
    private static func lastRun(_ s: String) -> Rx.Match? {
        runRe.findAll(s).last { m in m.value.split(separator: "و").allSatisfy { (1...12).contains(Int(String($0).trimmedK) ?? 0) } }
    }

    /** "… 8 و9و10" → [8, 9, 10]; the last run of months joined by و. */
    public static func parseMonths(_ text: String) -> [Int] {
        lastRun(ArabicDigits.toAscii(text))?.value.split(separator: "و").map { Int(String($0).trimmedK)! } ?? []
    }

    /** The invoice title with its months moved to [date] (same count). */
    public static func retitle(_ title: String, _ date: Day) -> String? {
        let s = ArabicDigits.toAscii(title)
        guard let run = lastRun(s) else { return nil }
        var out = s; out.replaceSubrange(run.range, with: DecreeRules.monthsText(date, run.value.split(separator: "و").count))
        return out.trimmedK
    }

    public static func period(_ inv: PastInvoice) -> InvoicePeriod {
        let fromTitle = parseMonths(inv.title)
        let fromNotes = inv.notes.map(parseMonths).first { !$0.isEmpty } ?? []
        let fromDate = inv.dispenseDate.map(monthOf)
        let list = fromNotes.isEmpty ? fromTitle : fromNotes
        var problems: [String] = []
        if !fromTitle.isEmpty && !fromNotes.isEmpty && fromTitle != fromNotes {
            problems.append("العنوان \(fromTitle.map(String.init).joined(separator: "و")) والملاحظة \(fromNotes.map(String.init).joined(separator: "و"))")
        }
        if let fd = fromDate, let first = list.first, first != fd.month {
            problems.append("تاريخ الصرف \(inv.dispenseDate!) يقول شهر \(fd.month)")
        }
        let start = fromDate.map { d in list.first.map { nearest(d, $0) } ?? d }
        let count = max(list.count, (list.isEmpty && fromDate != nil) ? 1 : 0)
        return InvoicePeriod(invoice: inv, start: start, count: count, conflict: problems.joined(separator: "؛ "))
    }

    /** Month [m] in the year that puts it nearest to [near]. */
    private static func nearest(_ near: YM, _ m: Int) -> YM {
        (-1...1).map { YM(near.year + $0, m) }.min { abs(near.monthsUntil($0)) < abs(near.monthsUntil($1)) }!
    }

    public static func summary(_ decreeDate: Day, _ durationDays: Int, _ invoices: [PastInvoice]) -> MonthsSummary {
        let total = durationDays / 30
        // Kotlin sortedBy { it.start } with nulls first, stable
        let periods = invoices.map(period).sortedStable { a, b in
            switch (a.start, b.start) { case (nil, .some): return true; case let (.some(x), .some(y)): return x < y; default: return false }
        }
        var expected = monthOf(decreeDate); var lost = 0
        var given = Set<YM>()
        for p in periods {
            guard let s = p.start else { continue }
            lost += max(0, expected.monthsUntil(s))
            for k in 0..<max(0, p.count) { given.insert(s.plusMonths(k)) }
            expected = max(expected, s.plusMonths(p.count))
        }
        return MonthsSummary(periods: periods, decreeMonths: total, dispensed: given.count, lost: lost, remaining: max(0, total - given.count - lost))
    }

    /** Only the first dispense of a 6-month decree was given: the months left are those of today's [plan]. */
    public static func withPlan(_ s: MonthsSummary, _ plan: DispenseCyclePlan) -> MonthsSummary {
        if plan.stage != 2 || s.periods.count != 1 || s.decreeMonths != 2 * DecreeRules.MAX_MONTHS { return s }
        let rest = s.decreeMonths - s.dispensed
        var o = s; o.lost = min(rest, plan.delayMonths); o.remaining = min(rest, plan.allowedMonths)
        return o
    }
}

/** Helpers for editing a saved invoice line: the site's date field and the month note follow the new date. */
public enum InvoiceEdit {
    private static let iso = Rx(#"^(\d{4})-(\d{1,2})-(\d{1,2})(?!\d)"#)
    private static let dmy = Rx(#"^(\d{1,2})[-/](\d{1,2})[-/](\d{4})(?!\d)"#)
    private static let MONTH_NOTE = "تم صرف علاج شهر"

    public static func parseDate(_ s: String) -> Day? {
        let t = ArabicDigits.toAscii(s).trimmedK
        if let m = iso.find(t) { return Day(Int(m.groups[1])!, Int(m.groups[2])!, Int(m.groups[3])!) }
        if let m = dmy.find(t) { return Day(Int(m.groups[3])!, Int(m.groups[2])!, Int(m.groups[1])!) }
        return nil
    }

    /** Writes [date] in the same shape the site gave us ([like]); ISO when unknown. */
    public static func formatLike(_ date: Day, _ like: String) -> String {
        let t = ArabicDigits.toAscii(like).trimmedK
        if !dmy.contains(t) { return date.iso }
        return String(format: "%02d/%02d/%d", date.day, date.month, date.year).replacingOccurrences(of: "/", with: t.contains("/") ? "/" : "-")
    }

    /** «تم صرف علاج شهر 10 و11» moved to [date], keeping the number of months; other notes stay as they are. */
    public static func retimeNote(_ note: String, _ date: Day) -> String {
        guard let at = note.range(of: MONTH_NOTE) else { return note }
        let tail = String(note[at.upperBound...])
        let months = Rx(#"^[\s\dو٠-٩]*"#).find(tail)?.value ?? ""
        let n = max(1, Rx(#"\d+|[٠-٩]+"#).findAll(months).count)
        return String(note[..<at.lowerBound]) + DecreeRules.monthNote(date, n) + (months.hasSuffix(" ") ? " " : "") + String(tail.dropFirst(months.count))
    }
}

public struct SearchDateRange: Equatable {
    public var from: String, to: String
    public static func forDate(_ today: Day) -> SearchDateRange { SearchDateRange(from: today.minusMonths(6).iso, to: today.iso) }
    public static func validate(_ from: String, _ to: String) -> String? {
        if from.isBlankK && to.isBlankK { return nil }
        if from.isBlankK || to.isBlankK { return "أدخل التاريخين معًا أو اتركهما فارغين لاستخدام نطاق الموقع" }
        guard let s = Day.parse(from), let e = Day.parse(to) else { return "صيغة التاريخ يجب أن تكون YYYY-MM-DD" }
        return s > e ? "تاريخ البداية يجب ألا يكون بعد تاريخ النهاية" : nil
    }
}
