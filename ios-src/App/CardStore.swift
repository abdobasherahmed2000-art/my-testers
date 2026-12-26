import Foundation

/**
 * Port of CardActivity's companion: the user's card in a file, shared with every phone through the الجرد sheet
 * (المستخدم 11/12: «عاوز التعديل يسمع عند الكل»). Same TSV and same sheet calls as Android, so both apps share one card.
 */
@MainActor
enum CardStore {
    enum Shared { case OFFLINE, SAME, SENT, GOT, CONFLICT }

    private static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("card.tsv")
    private static let d = UserDefaults.standard
    private static let BASE = "card.shareAt", DIRTY = "card.shareDirty", REV = "card.shareRev", SEED = "card.seedVersion"
    private static var sharing = false
    /** The saved card could not be read; the screen says so once. */
    static var damaged = false

    /** Loads the saved card into CardTable; keeps the built-in one when nothing is saved yet. */
    static func load() {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else {
            // there but unreadable: takes the sheet's copy, never sends the built-in card over it
            if FileManager.default.fileExists(atPath: file.path) { damaged = true; d.removeObject(forKey: BASE); d.set(false, forKey: DIRTY) }
            return
        }
        guard let saved = CardTable.fromTsv(text) else {
            damaged = true
            try? FileManager.default.moveItem(at: file, to: file.deletingLastPathComponent().appendingPathComponent("card.tsv.corrupt-\(StockSync.now())"))
            // as a phone with no card yet: it takes the sheet's copy, and never sends the built-in one over it
            d.removeObject(forKey: BASE); d.set(false, forKey: DIRTY)
            return
        }
        // shortcut: a card saved by a phone older than seed 6 is used as it is (Android's upgrade steps are not ported); every phone is on 6 now
        CardTable.entries = saved
    }

    /** false = the phone could not save it; the card in use stays the old one. */
    static func save(_ list: [CardEntry]) -> Bool {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? CardTable.toTsv(list).write(to: file, atomically: true, encoding: .utf8)) != nil else { return false }
        CardTable.entries = list
        d.set(CardTable.SEED_VERSION, forKey: SEED); d.set(true, forKey: DIRTY); d.set(d.integer(forKey: REV) + 1, forKey: REV)
        return true
    }

    /** Sends this phone's edits, or takes the sheet's newer copy. [force]: «ارفع الكارت ده للكل». */
    static func share(force: Bool = false) async -> Shared {
        let s = StockSync.shared
        if !s.configured { return .OFFLINE }
        while sharing { try? await Task.sleep(nanoseconds: 100_000_000) }
        sharing = true; defer { sharing = false }
        let base = d.string(forKey: BASE) ?? ""
        func push() async -> Shared {
            let rev = d.integer(forKey: REV)
            guard let r = await s.setCard(tsv: CardTable.toTsv(CardTable.entries), seed: CardTable.SEED_VERSION, base: base, by: Names.by, force: force) else { return .OFFLINE }
            if r.conflict { return take(r) ? .CONFLICT : .OFFLINE }
            // an edit saved while this one was on its way stays marked for the next call
            d.set(r.at, forKey: BASE); if d.integer(forKey: REV) == rev { d.set(false, forKey: DIRTY) }
            return .SENT
        }
        if force || d.bool(forKey: DIRTY) { return await push() }
        guard let r = await s.card() else { return .OFFLINE }
        switch CardShare.afterRead(base: base, remoteAt: r.at, hasLocal: FileManager.default.fileExists(atPath: file.path)) {
        case .PUSH: return await push()
        case .PULL: return take(r) ? .GOT : .SAME
        case .NONE: return .SAME
        }
    }

    private static func take(_ r: StockSync.Card) -> Bool {
        guard CardTable.fromTsv(r.tsv) != nil else { return false }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? r.tsv.write(to: file, atomically: true, encoding: .utf8)) != nil else { return false }
        d.set(r.at, forKey: BASE); d.set(false, forKey: DIRTY); d.set(r.seed, forKey: SEED)
        load(); return true
    }
}

/** The user's name beside their work (Android: prefs "by" of الجرد). */
enum Names {
    static var by: String {
        get { UserDefaults.standard.string(forKey: "stock.by") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "stock.by") }
    }
}
