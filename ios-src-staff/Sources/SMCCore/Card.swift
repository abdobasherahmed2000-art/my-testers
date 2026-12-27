import Foundation

// Ports of domain/CardTable.kt, CodeResolver.kt, Suggest.kt (DiagnosisSuggest, CardSearch), Diagnoses.kt.

/** One row of the paper "كارت الأصناف": pack price after the 7% step, and the circled pack counts for 1, 2 and 3 months. */
public struct CardEntry: Equatable, Hashable {
    public var code: String
    public var name: String
    /** "بعد 7%" for one pack. nil = not entered yet. */
    public var packPrice: Decimal?
    public var unitsPerStrip: Int = 10
    /** Circled pack counts on the card: months -> packs. */
    public var packsByMonths: [Int: Int] = [:]
    /** Monthly packs in the second dispense when it differs (betolvex: 1). */
    public var secondStagePacks: Int? = nil
    public var group: String = ""
    public var noteName: String = ""
    public var needsReview = false
    public var linkKey: String = ""
    public var priceDate: String = ""

    public init(_ code: String, _ name: String, _ packPrice: Decimal?, _ unitsPerStrip: Int = 10, _ packsByMonths: [Int: Int] = [:],
                secondStagePacks: Int? = nil, group: String = "", noteName: String = "", needsReview: Bool = false, linkKey: String = "", priceDate: String = "") {
        self.code = code; self.name = name; self.packPrice = packPrice; self.unitsPerStrip = unitsPerStrip; self.packsByMonths = packsByMonths
        self.secondStagePacks = secondStagePacks; self.group = group; self.noteName = noteName; self.needsReview = needsReview
        self.linkKey = linkKey; self.priceDate = priceDate
    }

    public static let VAT: Decimal = Decimal(exact: "1.07")!

    /** Price of one single unit (tablet / ampoule), 4 decimals. The site quantity is in these units. */
    public var unitPrice: Decimal? { packPrice.map { ($0 / Decimal(max(unitsPerStrip, 1))).halfUp(4) } }
    public var priceBeforeVat: Decimal? { packPrice.map { ($0 / CardEntry.VAT).halfUp(4) } }
    public func packsFor(_ months: Int) -> Int? { packsByMonths[months] }
    public func monthTotal(_ months: Int) -> Decimal? {
        guard let packs = packsFor(months), let p = packPrice else { return nil }
        return (p * Decimal(packs)).halfUp(2)
    }
    /** The site takes the TOTAL for the whole quantity (in units), not the unit price. */
    public func totalFor(_ quantity: Int) -> Decimal? { unitPrice.map { ($0 * Decimal(quantity)).halfUp(2) } }
    public var monthlyUnits: Int { (packsFor(1) ?? 0) * unitsPerStrip }
    public func withBeforeVat(_ before: Decimal) -> CardEntry { var c = self; c.packPrice = (before * CardEntry.VAT).halfUp(4); return c }

    /** Planner line counted in PACKS like the paper card; the site quantity is packs x unitsPerStrip. */
    public func toLine(_ stage: Int, declined: Bool = false, marked: Bool = false, unavailable: Bool = false) -> MonthlyDispenseLine? {
        guard let price = packPrice else { return nil }
        if stage == 2, let s2 = secondStagePacks {
            return MonthlyDispenseLine(code, name, s2, price, noteName: noteName, declined: declined, patientMarked: marked, unavailable: unavailable)
        }
        let p1 = packsFor(1) ?? 0
        // only non-linear columns (levothyroxine 1/2/4) become fixed quantities
        let fixed = packsByMonths.contains { m, packs in packs != p1 * m }
        return MonthlyDispenseLine(code, name, p1, price, noteName: noteName, quantityByMonths: fixed ? packsByMonths : [:],
                                   declined: declined, patientMarked: marked, unavailable: unavailable)
    }
    public func siteQuantity(_ packs: Int) -> Int { packs * unitsPerStrip }
}

public enum CardTable {
    private static func p(_ s: String) -> Decimal { Decimal(exact: s)! }
    private static func m(_ a: Int, _ b: Int, _ c: Int) -> [Int: Int] { [1: a, 2: b, 3: c] }
    private static let SUGAR = "اقراص السكر"
    static let K_INSULIN = "insulin human mix 70 30 70 human insulin isophan protamine 30 soluble human insulin vial 10ml insulinagypt mup insulin h mix sedico human insulin vacsera"
    static let K_SIMVA = "ezetimibe 10mg simvastatin 40mg tablet downsterolin 10 40 jestamivam 10 40 simvastacare 10 40"
    static let K_PANTO = "pantoprazole 40mg tablet futapan pangestazol pantopi pantopram dr"
    static let K_AMLO = "amlodipine 5mg tablet vasopine adco amlodepine amriya regcor eipico alkapress hikma vasonorm pharco"
    static let K_EPO = "erythropoietin 4 000 iu vial epoetin"
    static let K_ESO = "esomeprazole 40mg cap tab esmatac esmoproton esogerdazole neximash orgixium stomopral"
    static let K_NANJING = "enoxaparin 40mg 0.4ml prefilled syringe 0.4ml enoxaparin nanjing polygon pharma 4000iu"
    static let K_EXAPINE = "enoxaparin 40mg 0.4ml prefilled syringe exapine 4000iu"

    /** Same rows, same order as Android CardTable.seed (SEED_VERSION 6). */
    public static let seed: [CardEntry] = [
        CardEntry("3208", "أنسولين فيال", p("60"), 1, m(2, 4, 6), group: "insulin", noteName: "الانسولين", linkKey: K_INSULIN, priceDate: "2026-10-24"),
        CardEntry("3515", "أنسولين خرطوش", p("12"), 1, m(5, 10, 15), group: "insulin", noteName: "الانسولين"),
        CardEntry("4194", "أماريل", p("19"), 10, m(3, 6, 9), group: "sugar", noteName: SUGAR, linkKey: "glimepiride 3mg tablet conida diabenor", priceDate: "2026-10-17"),
        CardEntry("3470", "سيدوفاج", p("15"), 10, m(3, 6, 9), group: "sugar", noteName: SUGAR, linkKey: "metformin 850mg tablet cidophage mepaphage sr", priceDate: "2026-10-29"),
        CardEntry("3105", "شوجارلوبلس", p("26"), 10, m(3, 6, 9), group: "sugar", noteName: SUGAR, linkKey: "vildagliptin 50mg metformin 850mg tablet futavildix gliptus plus icandra plus sugarlo plus vanvilda plus", priceDate: "2026-08-10"),
        CardEntry("4311", "زانوجليد", p("33"), 10, m(3, 6, 9), group: "sugar", noteName: SUGAR, linkKey: "glimepiride 4mg pioglitazone 30mg tablet amaglust zanoglide", priceDate: "2026-08-05"),
        CardEntry("4213", "جلوكوفانس", p("40"), 15, m(2, 4, 6), group: "sugar", noteName: SUGAR),
        CardEntry("4986", "بيتولفكس", p("47"), 1, m(2, 3, 6), secondStagePacks: 1, linkKey: "cyanocobalamin vitamin b12 ampoule betolvex", priceDate: "2026-08-23"),
        CardEntry("5171", "ميثيل تكنو", p("54"), 30, m(1, 2, 3), priceDate: "2026-12-03"),
        CardEntry("3833", "ثيوتاسيد", p("61"), 10, m(2, 3, 9), needsReview: true),
        CardEntry("2639", "كابوتن", p("8"), 10, m(3, 6, 9), linkKey: "captopril 25mg tablet prilocapt gypto captopril egpi capotril eipico", priceDate: "2026-07-30"),
        CardEntry("4691", "كابوزايد", p("15"), 10, m(3, 6, 9), linkKey: "captopril 50mg hydrochlorothiazide 25mg tablet angiopress comp 50 25 farcopril plus 50 25 prilocapt plus 50 25", priceDate: "2026-10-29"),
        CardEntry("5077", "كونكور-أملو", p("22"), 10, m(3, 6, 9), linkKey: "amlodipine 5mg bisoprolol 5mg tablet concor amlo", priceDate: "2026-10-11"),
        CardEntry("2786", "كونكور", p("20"), 10, m(3, 6, 9), linkKey: "bisoprolol 5mg tablet egypro caprol bisolock", priceDate: "2026-10-17"),
        CardEntry("2557", "أملوديبين", p("29"), 10, m(3, 6, 9), linkKey: K_AMLO, priceDate: "2026-10-11"),
        CardEntry("867", "إيزابريل كو", p("36"), 10, m(3, 6, 9), linkKey: "enalapril 20mg hydrochlorothiazide 12.5mg tablet ezapril co 20 12.5", priceDate: "2026-10-29"),
        CardEntry("4350", "إيرستابكس", p("43"), 10, m(3, 6, 9), needsReview: true),
        CardEntry("2735", "أتينو", p("50"), 10, m(3, 6, 9)),
        CardEntry("3549", "رانديل", p("57"), 10, m(3, 6, 9), linkKey: "nicorandil 20mg tablet randil", priceDate: "2026-10-06"),
        CardEntry("3058", "نتروماك", p("64"), 10, m(6, 12, 18), linkKey: "glyceryl trinitrate 2.5mg capsule cardiocare sr nitromak", priceDate: "2026-10-17"),
        CardEntry("5326", "جستاميفام 7 قرص", p("11"), 7, m(4, 8, 12), linkKey: K_SIMVA, priceDate: "2026-09-01"),
        CardEntry("5326", "جستاميفام 10 قرص", p("18"), 10, m(3, 6, 9), linkKey: K_SIMVA, priceDate: "2026-09-01"),
        CardEntry("5326", "جستاميفام 14 قرص", p("25"), 14, m(2, 4, 6), linkKey: K_SIMVA, priceDate: "2026-09-01"),
        CardEntry("4878", "كلوبيدوجريل", p("32"), 10, m(3, 6, 9), linkKey: "clopidogrel 75mg tablet angosmooth borgavix clatex contrastrok itolavix", priceDate: "2026-10-17"),
        CardEntry("307", "أسبوسيد", p("39"), 10, m(3, 6, 9), needsReview: true, linkKey: "acetyl salicylic acid 75mg tablet aggrex alexoprine infant aspocid rivo", priceDate: "2026-10-11"),
        CardEntry("4605", "كلكسان 40", p("50"), 1, linkKey: "enoxaparin 40mg 0.4ml prefilled syringe clexane 4000iu", priceDate: "2026-10-06"),
        CardEntry("7051", "كليكسان Enoxaparin", p("46"), 1, linkKey: K_NANJING, priceDate: "2026-10-06"),
        CardEntry("7051", "كليكسان Exapine", p("53"), 1, linkKey: K_EXAPINE, priceDate: "2026-10-06"),
        CardEntry("4738", "كال برج", p("60"), 10, m(3, 6, 9), linkKey: "calcium carbonate 1600mg eq. to elemental calcium 640mg tablet cal preg", priceDate: "2026-10-06"),
        CardEntry("4489", "أورسوفالك", p("7"), 10, m(3, 6, 9), linkKey: "ursodeoxycholic acid 250mg capsule ursofalk", priceDate: "2026-10-07"),
        CardEntry("3143", "إزماتك 7 قرص", p("14"), 7, m(4, 8, 12), linkKey: K_ESO, priceDate: "2026-10-29"),
        CardEntry("3143", "إزماتك 10 قرص", p("21"), 10, m(3, 6, 9), linkKey: K_ESO, priceDate: "2026-10-29"),
        CardEntry("3143", "إزماتك 14 قرص", p("28"), 14, m(2, 4, 6), linkKey: K_ESO, priceDate: "2026-10-29"),
        CardEntry("2903", "بروباميثون", p("35"), 1, m(1, 1, 1), linkKey: "betamethasone clotrimazole gentamicin cream tube 15g propamethone", priceDate: "2026-10-17"),
        CardEntry("793", "إثروبيوتين", p("42"), 1, m(6, 12, 18), linkKey: K_EPO, priceDate: "2026-08-20"),
        CardEntry("4552", "ألبيومين", p("49"), 1, [1: 1, 2: 2]),
        CardEntry("617", "سرنجة 5 سم", p("56"), 1, m(1, 1, 1), group: "supply"),
        CardEntry("851", "كانيولا", p("63"), 1, m(1, 1, 1), group: "supply"),
        CardEntry("735", "جهاز وريد", p("10"), 1, m(1, 1, 1), group: "supply"),
        CardEntry("5098", "يوثركس 100", p("25"), 25, m(1, 2, 4), linkKey: "levothyroxine 100mcg tablet euthyrox", priceDate: "2026-08-04"),
        CardEntry("5100", "يوثركس 50", p("17"), 25, m(1, 2, 4), linkKey: "levothyroxine 50mcg tablet euthyrox", priceDate: "2026-08-04"),
        CardEntry("", "T4 Thyro 100 برطمان", p("24"), 100, m(1, 1, 1), needsReview: true, linkKey: "levothyroxine 100mcg tablet t4 thyro thyroxine", priceDate: "2026-08-22"),
        CardEntry("6429", "شارتوريج بلس", p("31"), 14, m(2, 4, 6)),
        CardEntry("29", "بنتازول 10 قرص", p("38"), 10, m(3, 6, 9), linkKey: K_PANTO, priceDate: "2026-07-25"),
        CardEntry("29", "بنتازول 7 قرص", p("45"), 7, m(4, 8, 12), linkKey: K_PANTO, priceDate: "2026-07-25"),
        CardEntry("29", "بنتازول 14 قرص", p("52"), 14, m(2, 4, 6), linkKey: K_PANTO, priceDate: "2026-07-25"),
        CardEntry("885", "بون كير", p("59"), 10, m(3, 6, 9), linkKey: "alfacalcidol 1mcg capsule bone care", priceDate: "2026-01-26"),
        CardEntry("5289", "حديد أمبول", p("6"), 1, m(3, 6, 9), linkKey: "iron sucrose 100mg 5ml ampoule ampofer", priceDate: "2026-08-10"),
        CardEntry("4323", "بي كوم أمبول", p("13"), 1, m(12, 24, 36), linkKey: "vitamin b complex free of benzyl alcohol ampoule iv im b com", priceDate: "2026-08-26"),
        CardEntry("4193", "أملوديبين (كلى)", p("20"), 10, m(3, 6, 9), linkKey: K_AMLO, priceDate: "2026-10-11"),
        CardEntry("2728", "إيراستابكس أملو", p("27"), 10, m(3, 6, 9), linkKey: "amlodipine 5mg olmesartan 20mg tablet lezberg amlo improflow erastapex co", priceDate: "2026-07-22"),
    ]

    public static let SEED_VERSION = 6
    public static let ALBUMIN_SUPPLIES = ["617", "851", "735"]

    /** Current card: the seed until the app loads the user's saved card. */
    public static var entries: [CardEntry] = seed

    public static func find(_ code: String) -> CardEntry? { findAll(code).first }
    /** Codes like 3143 / 5326 have 7, 10 and 14-tablet rows. */
    public static func findAll(_ code: String) -> [CardEntry] {
        let c = ArabicDigits.normalize(code); if c.isBlankK { return [] }
        return entries.filter { $0.code == c }
    }
    public static func priceMatches(_ code: String, _ ticketTotal: Decimal, _ quantity: Int) -> Bool {
        findAll(code).contains { e in e.totalFor(quantity).map { DecreeRules.isWithinTolerance(ticketTotal.double, $0.double) } ?? false }
    }

    // --- storage: same TSV as Android, so a card file can move between the two ---
    static let HEADER_V1 = "code\tname\tpackPrice\tunitsPerStrip\tm1\tm2\tm3\tsecondStagePacks\tgroup\tnoteName\tneedsReview"
    static let HEADER = HEADER_V1 + "\tlinkKey\tpriceDate"
    private static func clean(_ s: String) -> String { s.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ").trimmedK }

    public static func toTsv(_ list: [CardEntry] = entries) -> String {
        var out = HEADER + "\n"
        for e in list {
            func n(_ v: Int?) -> String { v.map { String($0) } ?? "" }
            let price: String = e.packPrice?.plain ?? ""
            let cells: [String] = [e.code, clean(e.name), price, String(e.unitsPerStrip), n(e.packsFor(1)), n(e.packsFor(2)), n(e.packsFor(3)),
                                   n(e.secondStagePacks), clean(e.group), clean(e.noteName), e.needsReview ? "1" : "", clean(e.linkKey), clean(e.priceDate)]
            out += cells.joined(separator: "\t") + "\n"
        }
        return out
    }

    /** nil when the text is not a saved card (caller keeps the seed). Bad cells become empty, never a crash. */
    public static func fromTsv(_ text: String) -> [CardEntry]? {
        let lines = text.linesK.filter { !$0.isBlankK }
        guard let first = lines.first, first == HEADER || first == HEADER_V1 else { return nil }
        return lines.dropFirst().compactMap { line in
            var f = line.components(separatedBy: "\t"); while f.count < 13 { f.append("") }
            let code = ArabicDigits.normalize(f[0])
            if code.isBlankK && f[1].isBlankK { return nil }
            func int(_ s: String) -> Int? { Int(ArabicDigits.normalize(s)) }
            var months: [Int: Int] = [:]
            for mo in 1...3 { if let v = int(f[3 + mo]) { months[mo] = v } }
            return CardEntry(code, f[1], Decimal(exact: f[2].trimmedK), int(f[3]).flatMap { $0 > 0 ? $0 : nil } ?? 1, months,
                             secondStagePacks: int(f[7]), group: f[8], noteName: f[9], needsReview: f[10] == "1", linkKey: f[11].trimmedK, priceDate: f[12].trimmedK)
        }
    }
}

/** A code typed or photographed by the user, resolved against the card. */
public struct ResolvedCode {
    public let code: String, entry: CardEntry?, variants: [CardEntry]
    public var known: Bool { entry != nil }
    public var priced: Bool { entry?.packPrice != nil }
}

public enum CodeResolver {
    /** Shared codes pick the variant whose total matches the ticket when a total is known; otherwise the first row. */
    public static func resolve(_ rawCode: String, ticketTotal: Decimal? = nil, ticketPacks: Int? = nil, card: [CardEntry] = CardTable.entries) -> ResolvedCode {
        let code = ArabicDigits.normalize(rawCode)
        let variants = card.filter { $0.code == code }
        var byTotal: CardEntry? = nil
        if let t = ticketTotal, let n = ticketPacks, n > 0 {
            byTotal = variants.first { v in v.packPrice.map { DecreeRules.isWithinTolerance(t.double, ($0 * Decimal(n)).double) } ?? false }
        }
        return ResolvedCode(code: code, entry: byTotal ?? variants.first, variants: variants)
    }
}

/** Splits the decree's «التشخيص» text into single diagnoses. */
public enum Diagnoses {
    static let sep = Rx(#"\s*[+،,/()\-–]\s*|\s+و(?=ال(?!(غد[هة] )?(ال)?جار)|غد[هة]|(ما )?بعد استئصال|ارتفاع|تليف|سكر|قصور|هبوط|التهاب|استسقاء|نقص|ضغط|فشل|زلال)"#)
    static let ofDiabetes = Rx(#"و?(ال)?(غير )?(ال)?معتمد.*|و?(من )?(ال)?نوع (ال)?(اول|ثاني|تاني|1|2).*|و?(علي )?(ال)?(اقراص|انسولين)|و?(مع )?(وجود )?(ال)?مضاعفات(ه|ها)?"#)

    public static func split(_ text: String) -> [String] {
        let parts = sep.split(text).map { $0.trimmedK.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }.filter { $0.count > 1 }.distinctK()
        guard let diabetes = parts.first(where: { CardSearch.norm($0).contains("سكر") && !ofDiabetes.matches(CardSearch.norm($0)) }) else { return parts }
        let words = parts.filter { ofDiabetes.matches(CardSearch.norm($0)) }
        let whole = parts.filter { !ofDiabetes.matches(CardSearch.norm($0)) }
        return whole.map { $0 == diabetes ? ([$0] + words).joined(separator: " ") : $0 }
    }
}

/** Find a card item by its Arabic name, its English link name, or its code. */
public enum CardSearch {
    private static let ws = Rx(#"\s+"#)
    public static func norm(_ s: String) -> String {
        let t = ArabicDigits.toAscii(s).lowercased().replacingOccurrences(of: "أ", with: "ا").replacingOccurrences(of: "إ", with: "ا")
            .replacingOccurrences(of: "آ", with: "ا").replacingOccurrences(of: "ى", with: "ي").replacingOccurrences(of: "ة", with: "ه")
            .replacingOccurrences(of: "ـ", with: "")
        return ws.replace(t, " ").trimmedK
    }

    /** The الجرد items whose name has [query], or whose code starts with it; names that start with it first. */
    public static func items(_ query: String, _ all: [StockItem]) -> [StockItem] {
        let q = norm(query); if q.isEmpty { return [] }
        return all.filter { norm($0.name).contains(q) || $0.key.hasPrefix(q) }.sortedStable { a, b in
            (norm(a.name).hasPrefix(q) ? 0 : 1) < (norm(b.name).hasPrefix(q) ? 0 : 1)
        }
    }

    public static func find(_ query: String, card: [CardEntry] = CardTable.entries) -> [CardEntry] {
        let q = norm(query); if q.isEmpty { return [] }
        let hits = card.filter { !$0.code.isBlankK }.filter { e in
            e.code == q || norm(e.name).contains(q) || norm(e.noteName).contains(q) || (q.count >= 3 && norm(e.linkKey).contains(q))
        }
        return hits.sortedStable { a, b in
            let ra = (a.code == q || norm(a.name).hasPrefix(q)) ? 0 : 1, rb = (b.code == q || norm(b.name).hasPrefix(q)) ? 0 : 1
            return ra < rb
        }
    }
}

public struct DiagnosisPick: Equatable { public let diagnosis: String, group: String, codes: [String] }

/** Quick picks from the decree's diagnosis. Only suggestions: nothing is added until tapped. */
public enum DiagnosisSuggest {
    private static func norm(_ s: String) -> String { CardSearch.norm(s) }
    static let CIDOPHAGE = "3470"
    static let insulin = ["3208", "3515", CIDOPHAGE]
    static let tablets = ["3470", "4194", "4213", "4311", "3105"]
    static let anyDiabetes = ["5171", "4986"]
    static let complications = ["3833"]
    static let pressure = ["2786", "2557", "5077", "2639", "4691", "867", "4350", "2735", "6429"]
    static let sameAs = ["4193": "2557", "2728": "4350"]
    static let heart = ["3058", "3549", "5326", "307", "4878", "2786"]
    static let lipids = ["5326"]
    static let miscarriage = ["4605", "7051"]
    static let stomach = ["3143"]
    static let thyroid = ["5098", "5100", "599"]
    static let CALCIUM = "4738"
    /** Any «غدة» or «درقية» is the thyroid, unless another gland is named. */
    static let otherGland = Rx("نخامي|كظري|بروستات|لعابي|نكفي|ليمفاوي|صنوبري")
    /** Overactive: levothyroxine is wrong for it, until the gland is removed. */
    static let overactive = Rx("فرط|تسمم|زياده|نشاط زائد")
    static func isThyroid(_ t: String) -> Bool {
        (t.contains("درقي") || (t.contains("غده") && !otherGland.contains(t))) && (t.contains("استئصال") || !overactive.contains(t))
    }
    /** يوثركس, T4 Thyro under any other code typed for it (it has none in the seed), then the calcium. */
    static func thyroidCodes() -> [String] {
        let typed = CardTable.entries.filter { e in
            let n = norm(e.name)
            return !e.code.isBlankK && (norm(e.linkKey).contains("levothyroxine") || n.contains("t4") || n.contains("ثيروكس"))
        }
        return thyroid + typed.map { $0.code } + [CALCIUM]
    }
    static let ALBUMIN = "4552", LIVER = "4489"
    public static let CREAM = "2903"
    public static let BESIDE = [CREAM, "4986", "3143"]
    static let preferred = ["3143": "إزماتك 10 قرص"]

    public static func entry(_ code: String) -> CardEntry? {
        if let n = preferred[code], let e = CardTable.findAll(code).first(where: { $0.name == n }) { return e }
        return CardTable.find(code)
    }

    public static func treats(_ codes: [String], _ given: Set<String>) -> Bool {
        // إزماتك is only an extra for the liver
        let main = codes.contains(LIVER) ? codes.filter { !stomach.contains($0) } : codes
        return main.contains { c in given.contains { $0 == c || sameAs[$0] == c } }
    }
    /** The suggestions of [pick] can go away: it has its treatment, not only what goes beside one. */
    public static func chosen(_ pick: DiagnosisPick, _ given: Set<String>) -> Bool {
        let main = pick.codes.filter { !BESIDE.contains($0) }
        return treats(main.isEmpty ? pick.codes : main, given)
    }
    /** These are all treated as the liver. */
    static func isLiver(_ t: String) -> Bool { ["كبد", "استسقاء", "زلال"].contains { t.contains($0) } }
    static func isAlbumin(_ t: String) -> Bool { t.contains("البيومين") || t.contains("البومين") }

    static let notInsulin = Rx(#"غير (ال)?معتمد\S* علي (ال)?انسولين"#)
    static func isDiabetes(_ t: String) -> Bool { t.contains("سكر") || t.contains("انسولين") }
    static func diabetesBy(_ t: String) -> (Bool, Bool) {
        let rest = notInsulin.replace(t, " ")
        return (rest.contains("انسولين") || rest.contains("من الاول") || Rx("نوع (ال)?(اول|1)").contains(rest),
                rest != t || rest.contains("اقراص") || rest.contains("قرص") || rest.contains("الفم") || Rx("نوع (ال)?(ثاني|تاني|2)").contains(rest))
    }

    public static func diabetesWarning(_ diagnosisText: String, _ e: CardEntry) -> String? {
        let by = Diagnoses.split(diagnosisText).map(norm).filter(isDiabetes).map(diabetesBy)
        let byInsulin = by.contains { $0.0 }, byTablets = by.contains { $0.1 }
        if byInsulin == byTablets { return nil }
        let isInsulin = e.group == "insulin" || insulin.filter { $0 != CIDOPHAGE }.contains(e.code) || norm(e.name).contains("انسولين")
        let isTablet = !isInsulin && e.code != CIDOPHAGE && (e.group == "sugar" || tablets.contains(e.code))
        if isInsulin && byTablets { return "\(e.name): أنسولين، والقرار سكر على الأقراص" }
        if isTablet && byInsulin { return "\(e.name): أقراص سكر، والقرار سكر على الأنسولين" }
        return nil
    }

    public static func forDiagnosis(_ diagnosis: String) -> (String, [String]) {
        let t = norm(diagnosis)
        var codes: [String] = []; var groups: [String] = []
        func add(_ l: [String]) { for c in l where !codes.contains(c) { codes.append(c) } }
        if isDiabetes(t) {
            groups.append("سكر")
            let (byInsulin, byTablets) = diabetesBy(t)
            if byInsulin || !byTablets { add(insulin) }
            if byTablets || !byInsulin { add(tablets) }
            if t.contains("مضاعفات") || t.contains("اعتلال") || t.contains("التهاب الاعصاب") { add(complications) }
            add(anyDiabetes)
        } else if t.contains("اعصاب") && ["طرفي", "التهاب", "اعتلال"].contains(where: { t.contains($0) }) {
            groups.append("أعصاب طرفية"); add(complications + [CREAM])
        }
        if isAlbumin(t) { groups.append("ألبيومين"); add([ALBUMIN]) }
        if isLiver(t) { groups.append("كبد"); add([LIVER]) }
        if t.contains("ضغط") { groups.append("ضغط"); add(pressure) }
        if t.contains("قلب") || t.contains("تاجي") || t.contains("الشريان") || t.contains("شرايين") { groups.append("قلب"); add(heart) }
        if t.contains("دهون") || t.contains("دهنيات") || t.contains("كوليسترول") { groups.append("دهون"); add(lipids) }
        if isThyroid(t) { groups.append("غدة"); add(thyroidCodes()) }
        if t.contains("اجهاض") { groups.append("إجهاض متكرر"); add(miscarriage) }
        if ["معده", "قرحه هضميه", "القرحه الهضميه", "اثني عشر", "اثنا عشر", "الاثني عشر", "حموضه"].contains(where: { t.contains($0) }) ||
            (t.contains("ارتجاع") && (t.contains("مريء") || t.contains("مريئ"))) { groups.append("معدة"); add(stomach) }
        if isLiver(t) { add(stomach) }
        return (groups.joined(separator: " + "), codes)
    }

    public static func picks(_ diagnosisText: String, _ procedure: String = "") -> [DiagnosisPick] {
        let cream = norm(diagnosisText).contains("مضاعفات")
        let split = Diagnoses.split(diagnosisText)
        let picks: [DiagnosisPick] = (split.isEmpty ? [diagnosisText] : split).compactMap { d in
            let (g, c) = forDiagnosis(d)
            if c.isEmpty { return nil }
            return DiagnosisPick(diagnosis: d, group: g, codes: cream && isDiabetes(norm(d)) ? c + [CREAM] : c)
        }
        // «الإجراء» alone may name it: «تزويده بالالبيومين»
        guard isAlbumin(norm(procedure)), !isAlbumin(norm(diagnosisText)) else { return picks }
        return picks + [DiagnosisPick(diagnosis: procedure, group: "ألبيومين", codes: [ALBUMIN])]
    }

    public static func untreated(_ diagnosisText: String, _ given: Set<String>, _ notes: [String], _ procedure: String = "") -> [String] {
        // on an albumin decree the bottle is the liver's treatment
        let byAlbumin = given.contains(ALBUMIN) && isAlbumin(norm("\(diagnosisText) \(procedure)"))
        let all = Diagnoses.split(diagnosisText)
        if given.isEmpty || (all.count <= 1 && all.allSatisfy { forDiagnosis($0).1.isEmpty }) { return [] }
        return all.filter { d in !treats(forDiagnosis(d).1, given) && !(byAlbumin && isLiver(norm(d))) && KidneyRules.detect(d) == nil && !notes.contains { $0.contains(d) } }
    }
}
