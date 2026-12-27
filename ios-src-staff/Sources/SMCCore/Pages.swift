import Foundation

// Ports of the page checks in smc/SmcEngine.kt and smc/SmcSiteGateway.kt, and of domain/Draft.kt.

public enum SitePages {
    /** The site sent the page that was asked for (its query apart), not an error page or another one it moved us to. */
    public static func samePage(_ here: String, _ wanted: String) -> Bool {
        func path(_ u: String) -> String {
            var s = Substring(u)
            if let r = s.range(of: "://") { s = s[r.upperBound...] }
            guard let slash = s.firstIndex(of: "/") else { return "" }
            s = s[s.index(after: slash)...].prefix { $0 != "?" && $0 != "#" }
            while s.last == "/" { s = s.dropLast() }
            return s.lowercased()
        }
        return path(here) == path(wanted)
    }

    /**
     * An invoice that was not there before, with the months just written in its title. The count alone is not enough when the
     * table was still empty before «اضافة فاتورة»: the older invoices may only have been slow to show.
     */
    public static func isNewInvoice(_ before: Set<String>, _ now: [(receipt: String, title: String)], _ months: String) -> Bool {
        func plain(_ s: String) -> String { ArabicDigits.toAscii(s).filter { !$0.isWhitespace } }
        return now.contains { !$0.receipt.isEmpty && !before.contains($0.receipt) && plain($0.title).hasSuffix(plain(months)) }
    }

    /** Where the row the button was drawn for is now: at its place, or moved to another one; nil = changed or gone, so nothing may be pressed. */
    public static func rowStill(_ rows: [String], _ index: Int, _ text: String) -> Int? {
        if rows.getOrNull(index) == text { return index }
        let same = rows.indices.filter { rows[$0] == text }
        return same.count == 1 ? same[0] : nil
    }
}

/**
 * The quantities of the decree being worked on, kept on the phone in case the app is closed. No patient data: the decree is read
 * from the site again and these go on top. [date]: the dispense date when it was chosen or a run started with it; nil = the day it is.
 */
public struct Draft: Equatable {
    public struct Line: Equatable {
        public var code: String, name: String, packs: Int
        public var declined = false, unavailable = false
        public var date: String? = nil
        public var ticketPacks: Int? = nil
        public init(_ code: String, _ name: String, _ packs: Int, declined: Bool = false, unavailable: Bool = false, date: String? = nil, ticketPacks: Int? = nil) {
            self.code = code; self.name = name; self.packs = packs; self.declined = declined; self.unavailable = unavailable; self.date = date; self.ticketPacks = ticketPacks
        }
    }
    public var decree: String, date: String?, saved: String, notes: [String], lines: [Line]
    public init(decree: String, date: String?, saved: String, notes: [String], lines: [Line]) {
        self.decree = decree; self.date = date; self.saved = saved; self.notes = notes; self.lines = lines
    }

    public func encode() -> String {
        let ls: [J] = lines.map { l in
            .obj([("code", .str(l.code)), ("name", .str(l.name)), ("packs", .num(Double(l.packs))), ("declined", .bool(l.declined)), ("unavailable", .bool(l.unavailable)),
                  ("date", l.date.map { J.str($0) } ?? .null), ("ticketPacks", l.ticketPacks.map { J.num(Double($0)) } ?? .null)])
        }
        return MiniJson.write(.obj([("decree", .str(decree)), ("date", date.map { J.str($0) } ?? .null), ("saved", .str(saved)),
                                    ("notes", .arr(notes.map { J.str($0) })), ("lines", .arr(ls))]))
    }

    /** nil = nothing usable in it. */
    public static func decode(_ s: String) -> Draft? {
        guard let o = MiniJson.parseOrNull(s), case let .str(decree) = o["decree"], !decree.isBlankK, case let .arr(items) = o["lines"] else { return nil }
        func text(_ j: J) -> String? { if case let .str(t) = j { return t }; return nil }
        func whole(_ j: J) -> Int? { j.double.flatMap { Int(exactly: $0) } }
        var lines: [Line] = []
        for l in items {
            guard let code = text(l["code"]), let name = text(l["name"]) else { return nil }
            lines.append(Line(code, name, whole(l["packs"]) ?? 0, declined: l["declined"].isTrue, unavailable: l["unavailable"].isTrue, date: text(l["date"]), ticketPacks: whole(l["ticketPacks"])))
        }
        return Draft(decree: decree, date: text(o["date"]), saved: text(o["saved"]) ?? "", notes: o["notes"].items.compactMap(text), lines: lines)
    }

    /** The lines as the card has them now; an item no longer on it is left out. */
    public func onCard() -> [DraftLine] {
        lines.compactMap { l in
            CardTable.findAll(l.code).first { $0.name == l.name }.map {
                DraftLine($0, l.packs, declined: l.declined, unavailable: l.unavailable, date: l.date.flatMap { Day.parse($0) }, ticketPacks: l.ticketPacks)
            }
        }
    }
}
