import Foundation

// Ports of domain/Models.kt, AsciiNormalizer.kt, NationalIdValidator.kt, CaptureTextParser.kt, MiniJson.kt.

extension Character {
    /** Kotlin Char.isDigit(): a Unicode decimal digit (Nd), one scalar. */
    var isDigitK: Bool { unicodeScalars.count == 1 && unicodeScalars.first!.properties.numericType == .decimal }
    var isWhitespaceK: Bool { unicodeScalars.allSatisfy { $0.properties.isWhitespace } }
}

private let arabicDigitMap: [Character: Character] = [
    "٠": "0", "١": "1", "٢": "2", "٣": "3", "٤": "4", "٥": "5", "٦": "6", "٧": "7", "٨": "8", "٩": "9",
    "۰": "0", "۱": "1", "۲": "2", "۳": "3", "۴": "4", "۵": "5", "۶": "6", "۷": "7", "۸": "8", "۹": "9",
]

public enum ArabicDigits {
    public static func normalize(_ input: String) -> String {
        String(input.map { arabicDigitMap[$0] ?? $0 }.filter { $0.isDigitK })
    }
    /** Arabic/Persian digits to ASCII, every other character kept (dates, mixed text). */
    public static func toAscii(_ input: String) -> String { String(input.map { arabicDigitMap[$0] ?? $0 }) }
    /** "١٢٫٥" / "12,5" / "12.5" -> "12.5"; keeps the first decimal point only. */
    public static func normalizeDecimal(_ input: String) -> String {
        let s = String(input.map { c -> Character in arabicDigitMap[c] ?? ((c == "٫" || c == ",") ? "." : c) }.filter { $0.isDigitK || $0 == "." })
        guard let dot = s.firstIndex(of: ".") else { return s }
        return String(s[...dot]) + s[s.index(after: dot)...].replacingOccurrences(of: ".", with: "")
    }
    private static func latin(_ input: String) -> String { toAscii(input).trimmingCharacters(in: .whitespacesAndNewlines) }
    private static func digitsOnly(_ s: String) -> Bool { !s.isEmpty && s.allSatisfy { ("0"..."9").contains($0) } }
    /** A whole number as typed, or nil: "2.5" is refused, never read as 25 (as Android 1.6.39). Kotlin's Int holds up to 2147483647. */
    public static func whole(_ input: String) -> Int? { let s = latin(input); return digitsOnly(s) ? Int32(s).map { Int($0) } : nil }
    /** Why [whole] refused [input]; nil = it is fine. */
    public static func wholeError(_ input: String) -> String? {
        let s = latin(input)
        if whole(input) != nil { return nil }
        if s.contains(where: { ".,٫٬".contains($0) }) { return "اكتب عدد صحيح من غير كسور" }
        if s.contains("-") { return "اكتب رقم من غير سالب" }
        return digitsOnly(s) ? "الرقم كبير أوي" : "اكتب رقم"
    }
}

public enum AsciiNormalizer {
    private static let ws = Rx(#"\s+"#)
    public static func normalize(_ value: String) -> String {
        var out = ""
        for ch in value {
            if let d = arabicDigitMap[ch] { out.append(d); continue }
            if ch == "\u{0640}" { continue }
            if let u = ch.unicodeScalars.first, ch.unicodeScalars.count == 1,
               (0x200E...0x200F).contains(u.value) || (0x202A...0x202E).contains(u.value) || (0x2066...0x2069).contains(u.value) { continue }
            out.append(ch)
        }
        return ws.replace(out, " ")
    }
}

public enum NationalIdValidator {
    public static func normalize(_ value: String) -> String { String(AsciiNormalizer.normalize(value).filter { ("0"..."9").contains($0) }) }
    public static func isValid(_ value: String) -> Bool { normalize(value).count == 14 }
}

public enum CaptureTextParser {
    private static let directionMarks = Rx("[\\u061C\\u0640\\u200E\\u200F\\u202A-\\u202E\\u2066-\\u2069\\uFEFF]")
    private static let whitespace = Rx(#"\s+"#)
    public static func digitsOnly(_ value: String) -> String {
        String(directionMarks.replace(value, "").compactMap { arabicDigitMap[$0] ?? ($0.isDigitK ? $0 : nil) })
    }
    public static func cleanText(_ value: String) -> String { whitespace.replace(directionMarks.replace(value, ""), " ").trimmedK }
}

// MARK: - MiniJson: Map / List / String / Double / Bool / nil, like the Kotlin one (numbers are always Double).

public enum J: Equatable {
    case obj([(String, J)]), arr([J]), str(String), num(Double), bool(Bool), null
    public static func == (a: J, b: J) -> Bool {
        switch (a, b) {
        case let (.str(x), .str(y)): return x == y
        case let (.num(x), .num(y)): return x == y
        case let (.bool(x), .bool(y)): return x == y
        case (.null, .null): return true
        case let (.arr(x), .arr(y)): return x == y
        case let (.obj(x), .obj(y)): return x.count == y.count && zip(x, y).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        default: return false
        }
    }
    /** o["key"]; missing = .null */
    public subscript(key: String) -> J {
        if case let .obj(p) = self { return p.first { $0.0 == key }?.1 ?? .null }
        return .null
    }
    public var items: [J] { if case let .arr(a) = self { return a }; return [] }
    public var entries: [(String, J)] { if case let .obj(p) = self { return p }; return [] }
    public var isObj: Bool { if case .obj = self { return true }; return false }
    public var isTrue: Bool { self == .bool(true) }
    public var double: Double? { if case let .num(d) = self { return d }; return nil }
    /** Kotlin str(): null -> "", whole doubles without ".0". */
    public var str: String {
        switch self {
        case .null: return ""
        case let .str(s): return s
        case let .bool(b): return b ? "true" : "false"
        case let .num(d): return d.truncatingRemainder(dividingBy: 1) == 0 && abs(d) < 9.2e18 ? String(Int64(d)) : String(d)
        case .arr, .obj: return MiniJson.write(self)
        }
    }
}

public enum MiniJson {
    struct Bad: Error {}
    public static func parse(_ text: String) throws -> J {
        var p = Parser(s: Array(text.unicodeScalars)); let v = try p.value(); p.ws()
        if p.i != p.s.count { throw Bad() }
        return v
    }
    public static func parseOrNull(_ text: String) -> J? { try? parse(text) }

    public static func quote(_ v: String) -> String {
        var out = "\""
        for c in v.unicodeScalars {
            switch c {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default: if c.value < 0x20 { out += String(format: "\\u%04x", c.value) } else { out.unicodeScalars.append(c) }
            }
        }
        return out + "\""
    }

    public static func write(_ j: J) -> String {
        switch j {
        case .null: return "null"
        case let .bool(b): return b ? "true" : "false"
        case let .num(d): return d.truncatingRemainder(dividingBy: 1) == 0 && abs(d) < 9.2e18 ? String(Int64(d)) : String(d)
        case let .str(s): return quote(s)
        case let .arr(a): return "[" + a.map(write).joined(separator: ",") + "]"
        case let .obj(p): return "{" + p.map { quote($0.0) + ":" + write($0.1) }.joined(separator: ",") + "}"
        }
    }

    private struct Parser {
        let s: [Unicode.Scalar]; var i = 0
        mutating func ws() { while i < s.count, s[i].properties.isWhitespace { i += 1 } }
        mutating func value() throws -> J {
            ws(); guard i < s.count else { throw Bad() }
            switch s[i] {
            case "{": return try obj()
            case "[": return try arr()
            case "\"": return .str(try str())
            case "t": return try lit("true", .bool(true))
            case "f": return try lit("false", .bool(false))
            case "n": return try lit("null", .null)
            default: return try num()
            }
        }
        mutating func lit(_ w: String, _ v: J) throws -> J {
            let ws = Array(w.unicodeScalars)
            guard i + ws.count <= s.count, Array(s[i..<i + ws.count]) == ws else { throw Bad() }
            i += ws.count; return v
        }
        mutating func num() throws -> J {
            let st = i
            while i < s.count, (("0"..."9").contains(s[i]) || "+-.eE".unicodeScalars.contains(s[i])) { i += 1 }
            var t = ""; t.unicodeScalars.append(contentsOf: s[st..<i])
            guard let d = Double(t) else { throw Bad() }
            return .num(d)
        }
        mutating func str() throws -> String {
            i += 1; var b = String.UnicodeScalarView()
            var pendingHigh: UInt32? = nil
            func flushHigh() { if pendingHigh != nil { b.append("\u{FFFD}"); pendingHigh = nil } }
            while true {
                guard i < s.count else { throw Bad() }
                let c = s[i]; i += 1
                switch c {
                case "\"": flushHigh(); return String(b)
                case "\\":
                    guard i < s.count else { throw Bad() }
                    let e = s[i]; i += 1
                    if e == "u" {
                        guard i + 4 <= s.count else { throw Bad() }
                        var h = ""; h.unicodeScalars.append(contentsOf: s[i..<i + 4]); i += 4
                        guard let v = UInt32(h, radix: 16) else { throw Bad() }
                        if (0xD800...0xDBFF).contains(v) { flushHigh(); pendingHigh = v; continue }
                        if (0xDC00...0xDFFF).contains(v), let hi = pendingHigh {
                            b.append(Unicode.Scalar(0x10000 + ((hi - 0xD800) << 10) + (v - 0xDC00))!); pendingHigh = nil; continue
                        }
                        flushHigh(); b.append(Unicode.Scalar(v) ?? "\u{FFFD}")
                    } else {
                        flushHigh()
                        switch e {
                        case "n": b.append("\n"); case "t": b.append("\t"); case "r": b.append("\r")
                        case "b": b.append("\u{8}"); case "f": b.append("\u{c}")
                        default: b.append(e)
                        }
                    }
                default: flushHigh(); b.append(c)
                }
            }
        }
        mutating func arr() throws -> J {
            i += 1; var out: [J] = []; ws()
            guard i < s.count else { throw Bad() }
            if s[i] == "]" { i += 1; return .arr(out) }
            while true {
                out.append(try value()); ws(); guard i < s.count else { throw Bad() }
                let c = s[i]; i += 1
                if c == "," { continue }; if c == "]" { return .arr(out) }; throw Bad()
            }
        }
        mutating func obj() throws -> J {
            i += 1; var out: [(String, J)] = []; ws()
            guard i < s.count else { throw Bad() }
            if s[i] == "}" { i += 1; return .obj(out) }
            while true {
                ws(); guard i < s.count, s[i] == "\"" else { throw Bad() }
                let k = try str(); ws()
                guard i < s.count, s[i] == ":" else { throw Bad() }; i += 1
                let v = try value()
                if let at = out.firstIndex(where: { $0.0 == k }) { out[at].1 = v } else { out.append((k, v)) }
                ws(); guard i < s.count else { throw Bad() }
                let c = s[i]; i += 1
                if c == "," { continue }; if c == "}" { return .obj(out) }; throw Bad()
            }
        }
    }
}
