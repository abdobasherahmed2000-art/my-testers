import Foundation

// Swift stand-ins for the java.time / java.math / Regex pieces the Android rules use,
// so the ported rules read line for line like the Kotlin originals.

// MARK: - Day (java.time.LocalDate)

public struct Day: Comparable, Hashable, CustomStringConvertible, Codable {
    public let year: Int, month: Int, day: Int

    static let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    /** nil when the date does not exist (LocalDate.of throws there). */
    public init?(_ y: Int, _ m: Int, _ d: Int) {
        guard (1...12).contains(m), d >= 1, d <= Day.daysIn(y, m) else { return nil }
        year = y; month = m; day = d
    }
    private init(unchecked y: Int, _ m: Int, _ d: Int) { year = y; month = m; day = d }

    public static func daysIn(_ y: Int, _ m: Int) -> Int {
        switch m {
        case 2: return (y % 4 == 0 && y % 100 != 0) || y % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    public static func today(_ now: Date = Date()) -> Day {
        var c = Calendar(identifier: .gregorian); c.timeZone = .current
        let p = c.dateComponents([.year, .month, .day], from: now)
        return Day(unchecked: p.year!, p.month!, p.day!)
    }

    var date: Date { Day.cal.date(from: DateComponents(year: year, month: month, day: day))! }
    init(date: Date) {
        let p = Day.cal.dateComponents([.year, .month, .day], from: date)
        self.init(unchecked: p.year!, p.month!, p.day!)
    }

    public func plusDays(_ n: Int) -> Day { Day(date: Day.cal.date(byAdding: .day, value: n, to: date)!) }
    public func minusDays(_ n: Int) -> Day { plusDays(-n) }
    /** Like LocalDate.plusMonths: the day is clamped to the month's last day. */
    public func plusMonths(_ n: Int) -> Day {
        let total = year * 12 + (month - 1) + n
        let y = total / 12, m = total % 12 + 1
        return Day(unchecked: y, m, min(day, Day.daysIn(y, m)))
    }
    public func minusMonths(_ n: Int) -> Day { plusMonths(-n) }
    /** ChronoUnit.DAYS.between(self, other). */
    public func daysUntil(_ other: Day) -> Int { Day.cal.dateComponents([.day], from: date, to: other.date).day! }
    /** 1 = Monday ... 7 = Sunday (java DayOfWeek). */
    public var dayOfWeek: Int { let w = Day.cal.component(.weekday, from: date); return w == 1 ? 7 : w - 1 }
    public var isFriday: Bool { dayOfWeek == 5 }

    /** ISO yyyy-MM-dd, like LocalDate.toString(). */
    public var description: String { String(format: "%04d-%02d-%02d", year, month, day) }
    public var iso: String { description }

    /** LocalDate.parse: strict yyyy-MM-dd. */
    public static func parse(_ s: String) -> Day? {
        let p = s.split(separator: "-", omittingEmptySubsequences: false)
        guard p.count == 3, p[0].count == 4, p[1].count == 2, p[2].count == 2,
              let y = Int(p[0]), let m = Int(p[1]), let d = Int(p[2]) else { return nil }
        return Day(y, m, d)
    }

    public static func < (a: Day, b: Day) -> Bool { (a.year, a.month, a.day) < (b.year, b.month, b.day) }
}

// MARK: - YM (java.time.YearMonth)

public struct YM: Comparable, Hashable, CustomStringConvertible {
    public let year: Int, month: Int
    public init(_ y: Int, _ m: Int) { let t = y * 12 + (m - 1); year = t / 12; month = t % 12 + 1 }
    public init(_ d: Day) { self.init(d.year, d.month) }
    public func plusMonths(_ n: Int) -> YM { YM(year, month + n) }
    /** ChronoUnit.MONTHS.between(self, other). */
    public func monthsUntil(_ o: YM) -> Int { (o.year * 12 + o.month) - (year * 12 + month) }
    public var description: String { String(format: "%04d-%02d", year, month) }
    public static func < (a: YM, b: YM) -> Bool { (a.year, a.month) < (b.year, b.month) }
}

// MARK: - Decimal (java.math.BigDecimal)

public extension Decimal {
    /** BigDecimal(String); nil when it is not a plain number. */
    init?(exact s: String) {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.range(of: #"^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$"#, options: .regularExpression) != nil,
              let d = Decimal(string: t, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        self = d
    }
    func rounded(_ scale: Int, _ mode: NSDecimalNumber.RoundingMode) -> Decimal {
        var src = self, out = Decimal()
        NSDecimalRound(&out, &src, scale, mode)
        return out
    }
    /** setScale(2, HALF_UP) and friends. BigDecimal HALF_UP rounds halves away from zero, like .plain. */
    func halfUp(_ scale: Int) -> Decimal { rounded(scale, .plain) }
    /** divide(other, 0, FLOOR) for non-negative values. */
    func floorDiv(_ other: Decimal) -> Int { NSDecimalNumber(decimal: (self / other).rounded(0, .down)).intValue }
    var signum: Int { self > 0 ? 1 : (self < 0 ? -1 : 0) }
    var double: Double { NSDecimalNumber(decimal: self).doubleValue }
    /** toPlainString(); trailing zeros of a set scale are not kept (2.10 -> "2.1"). */
    var plain: String { NSDecimalNumber(decimal: self).description(withLocale: Locale(identifier: "en_US_POSIX")) }
    /** Fixed number of decimals, as BigDecimal.setScale(n).toPlainString() prints. */
    func fixed(_ scale: Int) -> String {
        let r = halfUp(scale)
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.numberStyle = .decimal; f.usesGroupingSeparator = false
        f.minimumFractionDigits = scale; f.maximumFractionDigits = scale
        return f.string(from: NSDecimalNumber(decimal: r)) ?? r.plain
    }
}

// MARK: - Regex helpers (Kotlin Regex on top of NSRegularExpression / ICU, same Java-style syntax)

public struct Rx {
    public let re: NSRegularExpression
    private let whole: NSRegularExpression
    public init(_ pattern: String, ignoreCase: Bool = false) {
        let p = Rx.javaClasses(pattern), o: NSRegularExpression.Options = ignoreCase ? [.caseInsensitive] : []
        re = try! NSRegularExpression(pattern: p, options: o)
        whole = try! NSRegularExpression(pattern: "\\A(?:\(p))\\z", options: o)
    }

    /** Java's \d and \s are ASCII only; ICU's also take Arabic digits and other spaces. Keep Java's meaning. */
    static func javaClasses(_ p: String) -> String {
        var out = ""; var it = p.makeIterator()
        while let c = it.next() {
            guard c == "\\", let n = it.next() else { out.append(c); continue }
            switch n {
            case "d": out += "[0-9]"
            case "D": out += "[^0-9]"
            case "s": out += "[\\t\\n\\x0B\\f\\r ]"
            case "S": out += "[^\\t\\n\\x0B\\f\\r ]"
            default: out.append(c); out.append(n)
            }
        }
        return out
    }
    public struct Match {
        public let value: String
        public let groups: [String]
        public let range: Range<String.Index>
    }
    private func match(_ m: NSTextCheckingResult, _ s: String) -> Match {
        let groups = (0..<m.numberOfRanges).map { i -> String in
            let r = m.range(at: i)
            guard r.location != NSNotFound, let rr = Range(r, in: s) else { return "" }
            return String(s[rr])
        }
        return Match(value: groups[0], groups: groups, range: Range(m.range, in: s)!)
    }
    public func find(_ s: String) -> Match? {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)).map { match($0, s) }
    }
    public func findAll(_ s: String) -> [Match] {
        re.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { match($0, s) }
    }
    public func contains(_ s: String) -> Bool { find(s) != nil }
    /** Whole-string match (Kotlin Regex.matches). */
    public func matches(_ s: String) -> Bool {
        whole.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }
    public func replace(_ s: String, _ with: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: NSRegularExpression.escapedTemplate(for: with))
    }
    /** Kotlin String.split(Regex). */
    public func split(_ s: String) -> [String] {
        var out: [String] = []; var last = s.startIndex
        for m in findAll(s) { out.append(String(s[last..<m.range.lowerBound])); last = m.range.upperBound }
        out.append(String(s[last...]))
        return out
    }
}

// MARK: - Small Kotlin string helpers

public extension String {
    var isBlankK: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    func ifBlank(_ other: @autoclosure () -> String) -> String { isBlankK ? other() : self }
    func ifEmptyK(_ other: @autoclosure () -> String) -> String { isEmpty ? other() : self }
    var trimmedK: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    /** substringBefore(c): the whole string when [c] is missing. */
    func before(_ c: Character) -> String { firstIndex(of: c).map { String(self[..<$0]) } ?? self }
    /** Kotlin lines(): split on \n, \r\n, \r. */
    var linesK: [String] { replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n") }
}

public extension Array {
    func getOrNull(_ i: Int) -> Element? { i >= 0 && i < count ? self[i] : nil }
}

public extension Sequence {
    /** Kotlin distinctBy: first one of each key, order kept. */
    func distinctBy<K: Hashable>(_ key: (Element) -> K) -> [Element] {
        var seen = Set<K>(); return filter { seen.insert(key($0)).inserted }
    }
}

public extension Array where Element: Hashable {
    func distinctK() -> [Element] { distinctBy { $0 } }
}
