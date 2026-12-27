import UIKit

/** Port of ui/StockPdf.kt: A4 pages for the الجرد reports, right to left, same layout and sizes as Android. */
final class StockPdf {
    static let MONTHS = ["يناير", "فبراير", "مارس", "أبريل", "مايو", "يونيو", "يوليو", "أغسطس", "سبتمبر", "أكتوبر", "نوفمبر", "ديسمبر"]
    static func monthName(_ m: YearMonth) -> String { "\(MONTHS[m.month - 1]) \(m.year)" }
    static func dayName(_ d: Day) -> String { "\(d.day)/\(d.month)/\(d.year)" }
    private static let WEEKDAYS = ["الاثنين", "الثلاثاء", "الأربعاء", "الخميس", "الجمعة", "السبت", "الأحد"]
    /** «يوم الخميس 10/12/2026», the head of a تمهيدي page. */
    static func dayTitle(_ d: Day) -> String { "يوم \(WEEKDAYS[d.dayOfWeek - 1]) \(dayName(d))" }

    private static let W: CGFloat = 595, H: CGFloat = 842, M: CGFloat = 32
    /** Room kept at the page's foot for the signature words. */
    private static let SIGNS_ROOM: CGFloat = 70

    private let data = NSMutableData()
    private var open = false
    private var y: CGFloat = M
    private var ctx: CGContext { UIGraphicsGetCurrentContext()! }

    init() { UIGraphicsBeginPDFContextToData(data, CGRect(x: 0, y: 0, width: StockPdf.W, height: StockPdf.H), nil) }

    func newPage() { UIGraphicsBeginPDFPage(); open = true; y = StockPdf.M }

    private func attr(_ s: String, _ size: CGFloat, _ bold: Bool, _ align: NSTextAlignment, _ color: UIColor = .black) -> NSAttributedString {
        let p = NSMutableParagraphStyle(); p.alignment = align; p.baseWritingDirection = .rightToLeft
        return NSAttributedString(string: s, attributes: [.font: bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size),
                                                          .paragraphStyle: p, .foregroundColor: color])
    }
    private func height(_ a: NSAttributedString, _ width: CGFloat) -> CGFloat {
        ceil(a.boundingRect(with: CGSize(width: max(width, 10), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height)
    }
    private func need(_ h: CGFloat) { if !open || y + h > StockPdf.H - StockPdf.M { newPage() } }

    /** One line of text across the page; .right = start (RTL). */
    func text(_ s: String, _ size: CGFloat = 11, bold: Bool = false, align: NSTextAlignment = .right, gap: CGFloat = 4) {
        let a = attr(s, size, bold, align), w = StockPdf.W - 2 * StockPdf.M, h = height(a, w)
        need(h + gap)
        a.draw(with: CGRect(x: StockPdf.M, y: y, width: w, height: h), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        y += h + gap
    }

    func space(_ h: CGFloat) { y += h }

    private func stroke(_ r: CGRect) { ctx.setStrokeColor(UIColor.black.cgColor); ctx.setLineWidth(0.8); ctx.stroke(r) }
    private func line(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ color: UIColor = .black, _ width: CGFloat = 0.8) {
        ctx.setStrokeColor(color.cgColor); ctx.setLineWidth(width); ctx.move(to: CGPoint(x: x1, y: y1)); ctx.addLine(to: CGPoint(x: x2, y: y2)); ctx.strokePath()
    }

    /** A bordered table, first column on the right. [closeTo] > 0: the empty rows of the last page are crossed with a mirrored Z. */
    func table(_ headers: [String], _ widths: [CGFloat], _ rows: [[String]], size: CGFloat = 10, closeTo: CGFloat = 0) {
        let total = StockPdf.W - 2 * StockPdf.M, sum = widths.reduce(0, +)
        let cols = widths.map { $0 / sum * total }
        func drawRow(_ cells: [String], _ bold: Bool, _ repeatHead: [String]?) {
            let ls = cells.enumerated().map { i, c in attr(c, size, bold, .center) }
            let h = (ls.enumerated().map { i, a in height(a, cols[i] - 6) }.max() ?? 0) + 8
            if !open || y + h > StockPdf.H - StockPdf.M { newPage(); if let r = repeatHead { drawRow(r, true, nil) } }
            var right = StockPdf.W - StockPdf.M
            for i in cells.indices {
                let left = right - cols[i]
                stroke(CGRect(x: left, y: y, width: cols[i], height: h))
                let th = height(ls[i], cols[i] - 6)
                ls[i].draw(with: CGRect(x: left + 3, y: y + (h - th) / 2, width: cols[i] - 6, height: th), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                right = left
            }
            y += h
        }
        need(60)
        drawRow(headers, true, nil)
        rows.forEach { drawRow($0, false, headers) }
        if closeTo <= 0 { return }
        let h = size + 14, top = y
        while y + h <= StockPdf.H - StockPdf.M - closeTo { drawRow(cols.map { _ in "" }, false, nil) }
        if y - top >= h {
            let left = StockPdf.M + 6, right = StockPdf.W - StockPdf.M - 6, bottom = y - 6, up = top + 6
            line(left, up, right, up); line(left, up, right, bottom); line(left, bottom, right, bottom)
        }
    }

    func write(_ name: String) -> URL {
        UIGraphicsEndPDFContext()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).pdf")
        data.write(to: url, atomically: true)
        return url
    }

    // MARK: the reports

    /** «المنصرف الشهري» as on the paper. [close]: the empty rows closed with the mirrored Z. */
    func statement(_ header: [String], _ title: String, _ rows: [StatementRow], _ signs: [String], close: Bool = true) {
        newPage()
        header.forEach { text($0, 11, bold: true) }
        space(6); text(title, 14, bold: true, align: .center); space(6)
        table(["م", "إسم الصنف", "الوحدة", "رصيد", "وارد", "مجموع", "منصرف", "باقي"], [0.6, 3.2, 1, 1, 1, 1, 1, 1],
              rows.map { r in [r.item.serial.map { String($0) } ?? "", r.item.name, r.item.unit, "\(r.opening)", r.incoming == 0 ? "—" : "\(r.incoming)",
                               "\(r.total)", "\(r.out)", r.left == 0 ? "صفر" : "\(r.left)"] },
              closeTo: close ? StockPdf.SIGNS_ROOM : 0)
        signatures(signs)
    }

    /** Signature words only, always at the page's foot: right, middle, left. */
    func signatures(_ signs: [String]) {
        if !open || y > StockPdf.H - StockPdf.M - StockPdf.SIGNS_ROOM { newPage() }
        y = StockPdf.H - StockPdf.M - StockPdf.SIGNS_ROOM + 10
        let third = (StockPdf.W - 2 * StockPdf.M) / CGFloat(max(signs.count, 1))
        for (i, s) in signs.enumerated() {
            let a = attr(s, 11, true, .center)
            a.draw(with: CGRect(x: StockPdf.W - StockPdf.M - third * CGFloat(i + 1), y: y, width: third, height: 30), options: [.usesLineFragmentOrigin], context: nil)
        }
        y = StockPdf.H - StockPdf.M
    }

    /** One day's تمهيدي as on the paper. [locked]: a closed day, a thin slash over each fraction. */
    func tamheediDay(_ title: String, _ rows: [TamheediRow], locked: Bool = false) {
        need(80); text(title, 13, bold: true, align: .center); space(6)
        if rows.isEmpty { text("مفيش صرف", 10); space(10); return }
        let nameW: CGFloat = 130, cell: CGFloat = 30, totalW: CGFloat = 44
        let perLine = Int((StockPdf.W - 2 * StockPdf.M - nameW - totalW) / cell)
        func center(_ s: String, _ x: CGFloat, _ base: CGFloat, _ size: CGFloat, _ bold: Bool, _ color: UIColor = .black) {
            let a = attr(s, size, bold, .center, color)
            // Android draws on the baseline; the box top is about one font size above it
            a.draw(with: CGRect(x: x - 30, y: base - size, width: 60, height: size + 4), options: [.usesLineFragmentOrigin], context: nil)
        }
        for r in rows {
            let lines = r.parts.chunked(perLine).map { ($0, false) } + r.poor.chunked(perLine - 1).map { ($0, true) }
            let lineH = lines.map { ps, _ in ps.contains { !$0.patient.isBlankK } ? CGFloat(40) : 30 }
            let h = max(lineH.reduce(0, +), 30) + 8
            need(h)
            let name = attr("\(r.name)  ←", 11, true, .right)
            name.draw(with: CGRect(x: StockPdf.W - StockPdf.M - nameW, y: y + 8, width: nameW, height: height(name, nameW)), options: [.usesLineFragmentOrigin], context: nil)
            var top = y + 4
            for (li, (ps, poor)) in lines.enumerated() {
                var x = StockPdf.W - StockPdf.M - nameW - cell / 2
                if poor { center("غ.ق", x, top + 17, 9, true); x -= cell }
                for p in ps {
                    center("\(p.qty)", x, top + 11, 10, true)
                    if let t = p.ticket { line(x - 9, top + 14, x + 9, top + 14); center("\(t)", x, top + 25, 10, false) }
                    if !p.patient.isBlankK { center(p.patient, x, top + 35, 6, false) }
                    if locked { line(x - 11, top + 26, x + 11, top + 2, .darkGray, 0.6) }
                    x -= cell
                }
                top += lineH[li]
            }
            let cy = y + h / 2
            ctx.setStrokeColor(UIColor.red.cgColor); ctx.setLineWidth(1.2)
            ctx.strokeEllipse(in: CGRect(x: StockPdf.M + totalW / 2 - 14, y: cy - 14, width: 28, height: 28))
            center("\(r.total)", StockPdf.M + totalW / 2, cy + 4, 11, true, .red)
            y += h
            line(StockPdf.M, y, StockPdf.W - StockPdf.M, y, .lightGray, 0.5)
        }
        space(10)
    }

    /** «متوسط استهلاك»: اسم الصنف · استهلاك شهر × 3 · متوسط استهلاك ربع سنوي. */
    func average(_ title: String, _ months: [Int], _ rows: [(String, [Int])], _ signs: [String]) {
        newPage(); text(title, 14, bold: true, align: .center); space(6)
        table(["اسم الصنف"] + months.map { "استهلاك شهر \($0)" } + ["متوسط استهلاك ربع سنوي"], [3] + months.map { _ in 1.2 } + [1.6],
              rows.map { name, outs in [name] + outs.map { "\($0)" } + ["\(NSDecimalNumber(decimal: Stock.quarterAverage(outs)))"] })
        signatures(signs)
    }
}

extension Array {
    func chunked(_ n: Int) -> [[Element]] {
        let n = Swift.max(n, 1)
        return stride(from: 0, to: count, by: n).map { Array(self[$0..<Swift.min($0 + n, count)]) }
    }
}
