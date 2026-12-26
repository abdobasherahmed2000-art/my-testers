import SwiftUI

/** Where the UPA part touches the rest of the app: its button, the question after «قفل اليوم», and the word about goods typed twice. */
@MainActor
final class UpaHook: ObservableObject {
    struct Entry: Identifiable { let id = UUID(); var custody: Custody? = nil; var day: Day? = nil }
    static let shared = UpaHook()
    static let store = UpaStore(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
    @Published var open: Entry? = nil

    /** Days of [c] whose dispensing is not on UPA yet. Only the app's own side is looked at, so it needs no login. */
    private static func waiting(_ c: Custody) -> [Day] {
        guard let from = store.start(c) else { return [] }
        return Upa.waiting(Upa.lines(StockSync.shared.all, store.recorded, store.links, [], c, from, Day.today()))
    }
    static func label() -> String {
        let s = StockSync.shared, today = Day.today()
        store.net(s.all, today, StockSync.now()) // he may not open UPA before the month is deleted
        if store.pending != nil { return "منظومة UPA — فيه عملية لسه ما اتأكدتش" }
        // today counts only once it is closed: until then it is not late
        let late = Set(Custody.allCases.flatMap { c in waiting(c).filter { $0 < today || s.value(Stock.lockKey(c, $0)) != nil } }).sorted()
        return "منظومة UPA" + (late.isEmpty ? "" : " — مستني \(daysText(late))")
    }
    /** Asked before goods that a permit brought in are saved as «وارد» again. */
    static func repeated(_ c: Custody, _ lines: [(StockItem, Int)], _ day: Day) -> String {
        Upa.repeated(StockSync.shared.all, c, lines, day).map { i, ms in
            "\(i.name): \(ms.sum { $0.qty }) \(i.unit) نزلوا وارد لوحدهم يوم \(dm(ms[0].day)) من إذن \(Upa.permitOf(ms[0])) على UPA. لو اللي بتسجله ده منهم، ما تسجلهوش تاني"
        }.joined(separator: "\n")
    }
    static func dayClosed(_ m: AppModel, _ c: Custody, _ day: Day) {
        if store.start(c) != nil && !waiting(c).contains(where: { $0 <= day }) { return }
        m.ask("تظبط عهدة \(c.label) على UPA؟", "يوم \(day.day)/\(day.month) اتقفل. هتشوف الكميات قبل ما أي حاجة تتخصم.",
              [DialogButton(label: "ظبطها دلوقتي") { shared.open = Entry(custody: c, day: day) }, DialogButton(label: "بعدين", role: .cancel)])
    }
}

struct UpaButton: View {
    @EnvironmentObject var m: AppModel
    var custody: Custody? = nil
    var body: some View {
        Button { UpaHook.shared.open = UpaHook.Entry(custody: custody) } label: { Text(rtl(UpaHook.label())).modifier(Wide()) }.buttonStyle(.bordered).disabled(m.busy)
    }
}

/** Over the whole app while it is open. */
struct UpaLayer: View {
    @EnvironmentObject var m: AppModel
    @ObservedObject private var hook = UpaHook.shared
    var body: some View {
        if let e = hook.open { UpaScreen(e) { hook.open = nil; m.stockTick += 1 }.id(e.id) }
    }
}
