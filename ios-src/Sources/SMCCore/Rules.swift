import Foundation

// Ports of domain/DispensePlanner.kt (DecreeRules), Kidney.kt, PlannerMath.kt, DispenseCyclePlanner.kt.
// Keep these line for line with Android: a different number here means a different dispense on the site.

public enum DecreeRules {
    static let LATE_MONTH_CUTOFF_DAY = 25
    public static let MAX_MONTHS = 3
    public static func remainingDays(_ decreeDate: Day, _ durationDays: Int, _ dispenseDate: Day) -> Int {
        dispenseDate.daysUntil(decreeDate.plusDays(durationDays))
    }
    /** Months the remaining days can still cover; under 20 days nothing is dispensed. */
    public static func monthsAllowed(_ remainingDays: Int) -> Int {
        remainingDays < 20 ? 0 : min(MAX_MONTHS, Int((Double(remainingDays + 10) / 30.0).rounded(.down)))
    }
    /** 0-10 days late -> 0, 11-40 -> 1, 41-70 -> 2, then +1 per 30 days. */
    public static func delayMonths(_ totalDelayDays: Int) -> Int { totalDelayDays <= 10 ? 0 : 1 + (totalDelayDays - 11) / 30 }
    /** Days left before a second dispense is due: 3 months after the start, up to a week early is fine. */
    public static func daysUntilSecondDispense(_ decreeStart: Day, _ dispenseDate: Day) -> Int {
        max(0, 90 - 7 - decreeStart.daysUntil(dispenseDate))
    }
    public static func totalDelayDays(_ decreeStart: Day, _ dispenseDate: Day) -> Int { max(0, decreeStart.daysUntil(dispenseDate) - 90) }
    public static func stage(_ invoiceCount: Int, _ decreeValue: Double, _ remaining: Double) -> Int {
        invoiceCount == 0 && remaining >= decreeValue ? 1 : 2
    }
    public static func monthNote(_ dispenseDate: Day, _ months: Int = 3) -> String {
        precondition(months >= 1, "months must be positive")
        return "تم صرف علاج شهر " + monthsText(dispenseDate, months)
    }
    /** "11 و12و1": a space only before the first "و"; after day 25 the dispense belongs to the next month. */
    public static func monthsText(_ dispenseDate: Day, _ months: Int) -> String {
        let start = dispenseDate.day > LATE_MONTH_CUTOFF_DAY ? dispenseDate.plusMonths(1) : dispenseDate
        return joinMonths((0..<max(0, months)).map { (start.month + $0 - 1) % 12 + 1 })
    }
    public static func joinMonths(_ list: [Int]) -> String {
        let m = list.distinctK().map(String.init)
        return m.count <= 1 ? m.joined() : m[0] + " و" + m.dropFirst().joined(separator: "و")
    }
    public static func priceAfterSevenPercent(_ unitAfterPurchaseFee: Double, _ unitsPerStrip: Int) -> Double { unitAfterPurchaseFee * Double(unitsPerStrip) * 1.07 }
    public static func ticketPrice(_ stripPriceAfterTax: Double, _ strips: Int) -> Double { stripPriceAfterTax * Double(strips) }
    public static func isWithinTolerance(_ actual: Double, _ expected: Double) -> Bool { abs(actual - expected) <= max(0.1, expected * 0.005) }
}

/** قرارات الكلى: نوعين، علاج شهري وأنيميا. */
public enum KidneyType: String, CaseIterable {
    case TREATMENT, ANEMIA
    public var label: String { self == .TREATMENT ? "كلى: علاج شهري" : "كلى: أنيميا" }
    public var codes: [String] {
        self == .TREATMENT ? ["5289", "29", "885", "4738", "2786", "4193", "2728", "4323"] : ["793", "5171", "4323", "5289"]
    }
}

public enum KidneyRules {
    public static let INVOICE_EVERY = 3
    /** Items only the kidney decrees take: they tell a kidney decree in «آخر القرارات» written before 0.8.2. */
    public static let ONLY: Set<String> = ["793", "5289", "29", "885", "4323", "4193", "2728"]
    static let dateRe = Rx(#"\b(20\d\d)-(\d\d)-(\d\d)\b"#)

    static func norm(_ s: String) -> String {
        s.replacingOccurrences(of: "أ", with: "ا").replacingOccurrences(of: "إ", with: "ا").replacingOccurrences(of: "آ", with: "ا")
            .replacingOccurrences(of: "ى", with: "ي").replacingOccurrences(of: "ة", with: "ه").replacingOccurrences(of: "ـ", with: "")
    }

    /** «قصور كلوي» alone is a diabetes complication in our own decrees, so it never makes a decree a kidney one. */
    public static func detect(_ diagnosis: String, _ procedure: String = "") -> KidneyType? {
        let t = norm("\(diagnosis) \(procedure)")
        let kidney = ["فشل كلوي", "الفشل الكلوي", "غسيل كلوي", "الغسيل الكلوي", "كلي صناعي", "الكلي الصناعيه", "غسيل دموي"].contains { t.contains($0) }
        if !kidney { return nil }
        return t.contains("انيميا") ? .ANEMIA : .TREATMENT
    }

    public static func month(_ date: Day) -> YM { YM(date) }
    public static func monthNote(_ date: Day) -> String { "تم صرف علاج شهر \(date.month)" }

    /** Months saved on the decree page and not invoiced yet, plus this dispense's month ([date] nil: none). */
    public static func pendingMonths(_ savedLines: [String], _ date: Day?) -> [YM] {
        let fromLines = savedLines.flatMap { l in
            dateRe.findAll(ArabicDigits.toAscii(l)).compactMap { m -> YM? in
                guard let y = Int(m.groups[1]), let mo = Int(m.groups[2]), (1...12).contains(mo) else { return nil }
                return YM(y, mo)
            }
        }
        return (fromLines + (date.map { [month($0)] } ?? [])).distinctK().sorted()
    }

    /** Invoice now: 3 months are waiting, or this is the decree's last month (next month would leave under 20 days). */
    public static func invoiceDue(_ pending: [YM], _ remainingDays: Int) -> Bool { pending.count >= INVOICE_EVERY || remainingDays - 30 < 20 }
    public static func invoiceMonths(_ pending: [YM]) -> String { DecreeRules.joinMonths(pending.map { $0.month }) }
}

public enum DispenseDays {
    /** الجمعة إجازة: no dispense date may fall on a Friday. */
    public static func isOffDay(_ date: Day) -> Bool { date.isFriday }
    public static let FRIDAY_MESSAGE = "اليوم ده جمعة، إجازة. اختار يوم تاني."
}

public struct PlanResult: Equatable {
    public let rawCost: Decimal, cost: Decimal, remainingQuantity: Int, maxQuantity: Int, displayCost: String
}

public enum PlannerMath {
    public static func maxQuantity(_ remaining: Decimal, _ unitPrice: Decimal) -> Int {
        if remaining.signum <= 0 || unitPrice.signum <= 0 { return 0 }
        return min(remaining.floorDiv(unitPrice), Int(Int32.max))
    }
    public static func plan(_ remaining: Decimal, _ unitPrice: Decimal, _ requested: Int) -> PlanResult {
        let mx = maxQuantity(remaining, unitPrice)
        let q = min(max(requested, 0), mx)
        let raw = unitPrice * Decimal(q)
        return PlanResult(rawCost: raw, cost: raw.halfUp(2), remainingQuantity: q, maxQuantity: mx, displayCost: raw.fixed(2))
    }
}

// MARK: - DispenseCyclePlanner

public struct MonthlyDispenseLine: Equatable {
    public var code: String
    public var name: String
    public var monthlyQuantity: Int
    public var unitPrice: Decimal
    /** Group shown in shortage notes, e.g. "الانسولين"; empty = use name. */
    public var noteName: String = ""
    /** Fixed quantity per number of months (levothyroxine 1->25, 2->50, 3->100). */
    public var quantityByMonths: [Int: Int] = [:]
    public var declined = false
    /** Patient-marked item: cut first when money runs short. */
    public var patientMarked = false
    public var unavailable = false

    public init(_ code: String, _ name: String, _ monthlyQuantity: Int, _ unitPrice: Decimal, noteName: String = "", quantityByMonths: [Int: Int] = [:],
                declined: Bool = false, patientMarked: Bool = false, unavailable: Bool = false) {
        self.code = code; self.name = name; self.monthlyQuantity = monthlyQuantity; self.unitPrice = unitPrice; self.noteName = noteName
        self.quantityByMonths = quantityByMonths; self.declined = declined; self.patientMarked = patientMarked; self.unavailable = unavailable
    }
    public func targetFor(_ months: Int) -> Int { max(0, quantityByMonths[months] ?? (monthlyQuantity * months)) }
    public var label: String { noteName.ifBlank(name) }
}

public struct DispenseCycleRequest {
    public var invoiceCount: Int
    public var decreeValue: Decimal
    public var remainingValue: Decimal
    public var decreeStart: Day
    public var dispenseDate: Day
    public var durationDays: Int
    public var monthlyLines: [MonthlyDispenseLine]
    public var examFee: Decimal = DispenseCyclePlanner.EXAM_FEE
    public var kidney = false
    /** «كشف» chip by hand: true add, false none, nil = the rules. Never in a first dispense or kidney. */
    public var exam: Bool? = nil
    /** The stage on the dispense screen; nil = from the invoices and the money. */
    public var stage: Int? = nil

    public init(_ invoiceCount: Int, _ decreeValue: Decimal, _ remainingValue: Decimal, _ decreeStart: Day, _ dispenseDate: Day, _ durationDays: Int,
                _ monthlyLines: [MonthlyDispenseLine], examFee: Decimal = DispenseCyclePlanner.EXAM_FEE, kidney: Bool = false, exam: Bool? = nil, stage: Int? = nil) {
        self.invoiceCount = invoiceCount; self.decreeValue = decreeValue; self.remainingValue = remainingValue; self.decreeStart = decreeStart
        self.dispenseDate = dispenseDate; self.durationDays = durationDays; self.monthlyLines = monthlyLines; self.examFee = examFee
        self.kidney = kidney; self.exam = exam; self.stage = stage
    }
}

public struct CyclePlanLine: Equatable {
    public var source: MonthlyDispenseLine
    public var requestedQuantity: Int
    public var quantity: Int
    public var cost: Decimal
    public var note: String
}

public struct DispenseCyclePlan: Equatable {
    public var stage: Int
    public var remainingDays: Int
    public var delayDays: Int
    public var delayMonths: Int
    public var allowedMonths: Int
    public var fee: Decimal
    public var lines: [CyclePlanLine]
    public var total: Decimal
    public var remainingValue: Decimal
    public var monthNote: String
    public var shortageNote: String
    public var reviewRequired = true
    public var generatedNote: String { [monthNote, shortageNote].filter { !$0.isBlankK }.joined(separator: " ") }
}

public enum DispenseCyclePlanner {
    public static let EXAM_FEE: Decimal = 10
    public static let SHORTAGE_PARTIAL_NOTE = "لم يتم صرف باقى الكمية لنفاذ المبلغ"
    public static let SHORTAGE_REST_NOTE = "لم يتم صرف باقى الادوية لنفاذ المبلغ"
    public static let NO_DISPENSE_NOTE = "لم يتم الصرف"
    public static func shortageZeroNote(_ label: String) -> String { "لم يتم صرف \(label) لنفاذه" }
    public static func declinedNote(_ label: String) -> String { "لا يرغب المريض فى \(label)" }
    public static func unavailableNote(_ label: String) -> String { "لم يتم صرف \(label) لعدم توافره" }

    public static func plan(_ r: DispenseCycleRequest) -> DispenseCyclePlan {
        let stage = r.stage ?? DecreeRules.stage(r.invoiceCount, r.decreeValue.double, r.remainingValue.double)
        let remainingDays = max(0, r.dispenseDate.daysUntil(r.decreeStart.plusDays(r.durationDays)))
        let delayDays = (stage == 1 || r.kidney) ? 0 : DecreeRules.totalDelayDays(r.decreeStart, r.dispenseDate)
        let delayMonths = DecreeRules.delayMonths(delayDays)
        let cap = DecreeRules.monthsAllowed(remainingDays)
        let allowed = r.kidney ? min(1, cap) : max(0, min(DecreeRules.MAX_MONTHS - delayMonths, cap))
        let fee: Decimal
        switch r.exam {
        case .some(true): fee = (stage == 2 && allowed > 0 && !r.kidney) ? EXAM_FEE : 0
        case .some(false): fee = 0
        case .none: fee = (stage == 2 && allowed > 0 && !r.kidney) ? r.examFee : 0
        }
        var left = max(r.remainingValue - fee, 0)
        // marked items are filled last so the shortage lands on them first (stable sort, like Kotlin sortedBy)
        let order = r.monthlyLines.enumerated().map { $0 }.sortedStable { ($0.element.patientMarked ? 1 : 0) < ($1.element.patientMarked ? 1 : 0) }
        var byIndex: [Int: CyclePlanLine] = [:]
        for (i, l) in order {
            let target = (l.declined || l.unavailable || allowed == 0) ? 0 : l.targetFor(allowed)
            let q = min(target, PlannerMath.maxQuantity(left, l.unitPrice))
            let cost = l.unitPrice * Decimal(q)
            left -= cost
            let note: String
            if l.declined { note = declinedNote(l.label) }
            else if l.unavailable { note = unavailableNote(l.label) }
            else if allowed == 0 { note = NO_DISPENSE_NOTE }
            else if r.kidney { note = "" }
            else if q == 0 && target > 0 { note = shortageZeroNote(l.label) }
            else if q < target { note = SHORTAGE_PARTIAL_NOTE }
            else { note = "" }
            byIndex[i] = CyclePlanLine(source: l, requestedQuantity: target, quantity: q, cost: cost, note: note)
        }
        let lines = r.monthlyLines.indices.map { byIndex[$0]! }
        let short = lines.filter { !$0.source.declined && !$0.source.unavailable && allowed > 0 && $0.quantity < $0.requestedQuantity }
        let shortage: String
        if short.isEmpty || r.kidney { shortage = "" }
        else if short.count > 1 && !short.contains(where: { $0.quantity > 0 }) {
            let names = short.map { $0.source.label }.distinctK().map { l -> String in
                var s = shortageZeroNote(l)
                if s.hasPrefix("لم يتم صرف ") { s.removeFirst("لم يتم صرف ".count) }
                if s.hasSuffix(" لنفاذه") { s.removeLast(" لنفاذه".count) }
                return s
            }.joined(separator: " و")
            shortage = "لم يتم صرف \(names) لنفاذه"
        }
        else if short.count > 1 { shortage = SHORTAGE_REST_NOTE }
        else if short[0].quantity == 0 { shortage = shortageZeroNote(short[0].source.label) }
        else { shortage = SHORTAGE_PARTIAL_NOTE }
        let monthNote = allowed == 0 ? NO_DISPENSE_NOTE : (r.kidney ? KidneyRules.monthNote(r.dispenseDate) : DecreeRules.monthNote(r.dispenseDate, allowed))
        let total = lines.reduce(Decimal(0)) { $0 + $1.cost }
        return DispenseCyclePlan(stage: stage, remainingDays: remainingDays, delayDays: delayDays, delayMonths: delayMonths, allowedMonths: allowed,
                                 fee: fee, lines: lines, total: total, remainingValue: left, monthNote: monthNote, shortageNote: shortage)
    }
}

/** Months and quantity must agree; a mismatch is a warning for the pharmacist, never a block. */
public enum MonthsCrossCheck {
    public static func check(_ lines: [CyclePlanLine], _ months: Int) -> [String] {
        lines.filter { !$0.source.declined && $0.quantity > 0 && $0.quantity == $0.requestedQuantity }.compactMap { l in
            let m = l.source.monthlyQuantity
            if m <= 0 || !l.source.quantityByMonths.isEmpty { return nil }
            return (l.quantity % m != 0 || l.quantity / m != months) ? "\(l.source.name): الكمية \(l.quantity) لا تساوى \(months) شهر" : nil
        }
    }
}

extension Array {
    /** Kotlin sortedBy is stable; Swift sort is not guaranteed to be. */
    func sortedStable(by less: (Element, Element) -> Bool) -> [Element] {
        enumerated().sorted { a, b in less(a.element, b.element) || (!less(b.element, a.element) && a.offset < b.offset) }.map { $0.element }
    }
}
