import Foundation
import CoreGraphics

// 匯出的規則（v12.17.79；只用 Foundation，可以在 Mac 上單獨編譯測試）：
// 頁數怎麼讀（1-5, 8, 12-）、旁頁的順序、PDF 的目錄、換成白底時顏色怎麼變、一張紙放好幾頁怎麼排、檔名

/// 一張頁：第幾頁（從 0 開始）、主頁（0）還是旁頁（右邊 1、2…；左邊 -1、-2…）
struct PageKey: Hashable, Comparable {
    var row: Int
    var side: Int

    static func < (a: PageKey, b: PageKey) -> Bool { (a.row, a.side) < (b.row, b.side) }

    /// 「3」「3 右1」「3 左2」
    var name: String { side == 0 ? "\(row + 1)" : "\(row + 1) \(side > 0 ? "右" : "左")\(abs(side))" }
}

enum PageRange {
    /// 讀「1-5, 8, 12-」：回傳選到哪些頁、看不懂的那幾段。pages：每一頁有哪幾張（主頁、旁頁）
    /// 「3」＝第 3 頁連旁頁；「3右1」「3左2」＝只要那張旁頁；「3主」＝只要主頁；「12-」＝到最後；「-4」＝從頭到第 4 頁
    static func parse(_ text: String, pages: [[Int]]) -> (keys: Set<PageKey>, bad: [String]) {
        var keys = Set<PageKey>()
        var bad: [String] = []
        for piece in pieces(text) {
            if let one = side(piece) {
                if pages.indices.contains(one.row), pages[one.row].contains(one.side) { keys.insert(one) } else { bad.append(piece) }
                continue
            }
            guard let range = rows(piece, count: pages.count) else { bad.append(piece); continue }
            for r in range { for s in pages[r] { keys.insert(PageKey(row: r, side: s)) } }
        }
        return (keys, bad)
    }

    /// 全形、各種逗號和連字號都換成一樣的，再切開
    static func pieces(_ text: String) -> [String] {
        var s = ""
        for c in text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text {
            switch c {
            case ",", "，", "、", "､", ";", "；", "\n", ".", "。", "､": s.append(",")
            case "~", "～", "–", "—", "−", "－", "到", "至", "ー", "〜": s.append("-")
            case "頁", "第", "p", "P": continue
            default: s.append(c)
            }
        }
        var out: [String] = []
        for part in s.split(separator: ",") {
            // 「3 - 5」中間有空白也是一段；「3 5」是兩頁；「3 右1」是一張
            var tight = part.trimmingCharacters(in: .whitespaces)
            for mark in ["-", "右", "左", "主"] {
                while tight.contains(" " + mark) { tight = tight.replacingOccurrences(of: " " + mark, with: mark) }
                while tight.contains(mark + " "), mark != "主" { tight = tight.replacingOccurrences(of: mark + " ", with: mark) }
            }
            out += tight.split(separator: " ").map(String.init)
        }
        return out
    }

    private static func side(_ piece: String) -> PageKey? {
        guard let i = piece.firstIndex(where: { "右左主".contains($0) }), let row = Int(piece[..<i]), row >= 1 else { return nil }
        let rest = piece[piece.index(after: i)...]
        if piece[i] == "主" { return rest.isEmpty ? PageKey(row: row - 1, side: 0) : nil }
        guard let n = rest.isEmpty ? 1 : Int(rest), n >= 1 else { return nil }
        return PageKey(row: row - 1, side: piece[i] == "右" ? n : -n)
    }

    private static func rows(_ piece: String, count: Int) -> ClosedRange<Int>? {
        guard count > 0 else { return nil }
        let parts = piece.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 1 {
            guard let n = Int(piece), n >= 1, n <= count else { return nil }
            return (n - 1) ... (n - 1)
        }
        guard parts.count == 2, !(parts[0].isEmpty && parts[1].isEmpty) else { return nil }
        guard var a = parts[0].isEmpty ? 1 : Int(parts[0]), var b = parts[1].isEmpty ? count : Int(parts[1]) else { return nil }
        if a > b, !parts[1].isEmpty { swap(&a, &b) }                      // 「8-5」當成「5-8」
        guard a >= 1, a <= count, b >= a else { return nil }
        return (a - 1) ... (min(b, count) - 1)
    }

    /// 選到的頁寫成最短的樣子：「1-5, 8, 12 右1」。pages：可以選的（主頁、旁頁）
    static func describe(_ keys: Set<PageKey>, pages: [[Int]]) -> String {
        var out: [String] = []
        var run: ClosedRange<Int>?
        func close() {
            if let r = run { out.append(r.count == 1 ? "\(r.lowerBound + 1)" : "\(r.lowerBound + 1)-\(r.upperBound + 1)") }
            run = nil
        }
        for (r, sides) in pages.enumerated() {
            let have = sides.filter { keys.contains(PageKey(row: r, side: $0)) }
            if !sides.isEmpty, have.count == sides.count {
                run = run.map { $0.lowerBound ... r } ?? (r ... r)
            } else if sides.isEmpty {
                close()                                                  // 這一頁沒有可以選的：前後不要連成一段
            } else {
                close()
                for s in have.sorted() { out.append(s == 0 ? "\(r + 1)主" : PageKey(row: r, side: s).name.replacingOccurrences(of: " ", with: "")) }
            }
        }
        close()
        return out.joined(separator: ", ")
    }

    /// 一頁裡主頁、旁頁的順序。order：0 先右後左、1 先左後右、2 照畫面由左到右
    static func ordered(_ sides: [Int], order: Int) -> [Int] {
        let right = sides.filter { $0 > 0 }.sorted(), left = sides.filter { $0 < 0 }.sorted(by: >)
        let main = sides.filter { $0 == 0 }
        switch order {
        case 1: return main + left + right
        case 2: return sides.sorted()
        default: return main + right + left
        }
    }
}

/// PDF 的目錄：一項一項、第幾層、在輸出的第幾頁（從 1 開始）
struct ExportHeading: Equatable {
    var title: String
    var depth: Int
    var page: Int
}

enum ExportOutline {
    /// 有輸出的才留；上一層沒輸出的，底下的往外提一層。place：這一項那張頁在輸出的第幾頁
    static func keep(_ lines: [(title: String, depth: Int, key: PageKey)], place: [PageKey: Int]) -> [ExportHeading] {
        var out: [ExportHeading] = []
        var open: [(depth: Int, kept: Int)] = []                          // 走到這裡的每一層：原本第幾層、留下來變第幾層
        for line in lines {
            while let last = open.last, last.depth >= line.depth { open.removeLast() }
            guard let page = place[line.key] else { continue }
            let depth = (open.last?.kept ?? -1) + 1
            out.append(ExportHeading(title: line.title, depth: depth, page: page))
            open.append((line.depth, depth))
        }
        return out
    }

    /// CGPDFContextSetOutline 要的樣子
    static func dictionary(_ list: [ExportHeading]) -> [String: Any]? {
        guard !list.isEmpty else { return nil }
        var i = 0
        func level(_ depth: Int) -> [[String: Any]] {
            var out: [[String: Any]] = []
            while i < list.count, list[i].depth >= depth {
                var item: [String: Any] = ["Title": list[i].title.isEmpty ? "（沒有標題）" : list[i].title, "Destination": list[i].page]
                i += 1
                let kids = level(depth + 1)
                if !kids.isEmpty { item["Children"] = kids }
                out.append(item)
            }
            return out
        }
        return ["Children": level(0)]
    }

    /// 某一項大綱包到第幾頁：到下一個同一層（或更外面）的項目前一頁；至少有自己那一頁
    static func span(_ lines: [(depth: Int, row: Int)], at i: Int, count: Int) -> ClosedRange<Int> {
        let start = lines[i].row
        var end = count - 1
        for next in lines[(i + 1)...] where next.depth <= lines[i].depth {
            end = next.row - 1
            break
        }
        return start ... max(start, min(end, count - 1))
    }
}

/// 深色紙換成白紙：白色、淡色的筆跡和字在白紙上看不見，換成看得到的
enum PaperInk {
    static func luma(_ c: (r: Double, g: Double, b: Double)) -> Double { 0.299 * c.r + 0.587 * c.g + 0.114 * c.b }

    /// 沒有顏色的（白、淺灰）→ 黑白對調；太淡的彩色（黃、天藍）→ 同一個顏色變深；夠深的、本來就是黑的不動（回傳 nil）
    static func onWhite(_ r: Double, _ g: Double, _ b: Double) -> (r: Double, g: Double, b: Double)? {
        let light = luma((r, g, b))
        let top = max(r, g, b), low = min(r, g, b)
        if top - low < 0.12 {
            guard light > 0.5 else { return nil }
            let v = max(0, 1 - light) * 0.6                                // 白 → 黑、淺灰 → 深灰
            return (v, v, v)
        }
        let limit = 0.52
        guard light > limit else { return nil }
        // 先把顏色變濃（減掉灰的部分），還是太亮再整個壓暗
        let cut = low * 0.7
        let k = top / max(top - cut, 0.001)
        var c = (r: (r - cut) * k, g: (g - cut) * k, b: (b - cut) * k)
        let now = luma(c)
        if now > limit {
            let m = limit / now
            c = (c.r * m, c.g * m, c.b * m)
        }
        return c
    }
}

/// 一張紙放好幾頁
enum SheetLayout {
    /// page：第一張的大小。回傳這張紙的大小、每一格的位置（左上角是 0,0）
    static func cells(per: Int, page: CGSize) -> (sheet: CGSize, cells: [CGRect]) {
        let tall = page.height >= page.width
        let a4 = CGSize(width: 595, height: 842), wide = CGSize(width: 842, height: 595)
        let sheet: CGSize, cols: Int, rows: Int
        switch per {
        case 2: (sheet, cols, rows) = tall ? (wide, 2, 1) : (a4, 1, 2)
        case 4: (sheet, cols, rows) = tall ? (a4, 2, 2) : (wide, 2, 2)
        default: return (page, [CGRect(origin: .zero, size: page)])
        }
        let edge: CGFloat = 16, gap: CGFloat = 12
        let w = (sheet.width - edge * 2 - gap * CGFloat(cols - 1)) / CGFloat(cols)
        let h = (sheet.height - edge * 2 - gap * CGFloat(rows - 1)) / CGFloat(rows)
        var out: [CGRect] = []
        for r in 0 ..< rows { for c in 0 ..< cols {
            out.append(CGRect(x: edge + CGFloat(c) * (w + gap), y: edge + CGFloat(r) * (h + gap), width: w, height: h))
        } }
        return (sheet, out)
    }

    /// 照比例放進一格、置中
    static func fit(_ size: CGSize, in cell: CGRect) -> CGRect {
        let k = min(cell.width / max(size.width, 1), cell.height / max(size.height, 1))
        let w = size.width * k, h = size.height * k
        return CGRect(x: cell.midX - w / 2, y: cell.midY - h / 2, width: w, height: h)
    }

    /// 很大的一塊（白板）切成幾塊來畫：px 是每點幾個像素，一塊最多 side 像素
    static func tiles(_ area: CGRect, px: CGFloat, side: CGFloat) -> [CGRect] {
        let step = max(side / max(px, 0.0001), 1)
        var out: [CGRect] = []
        var y = area.minY
        while y < area.maxY - 0.01 {
            let h = min(step, area.maxY - y)
            var x = area.minX
            while x < area.maxX - 0.01 {
                let w = min(step, area.maxX - x)
                out.append(CGRect(x: x, y: y, width: w, height: h))
                x += step
            }
            y += step
        }
        return out
    }
}

enum ExportName {
    /// 檔名不能有的字換掉；太長的截短；空的就叫「筆記」
    static func clean(_ text: String) -> String {
        var s = text.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t").union(.controlCharacters)).joined(separator: "-")
        s = s.trimmingCharacters(in: .whitespaces)
        while s.hasPrefix(".") { s.removeFirst() }
        if s.lowercased().hasSuffix(".pdf") { s = String(s.dropLast(4)) }
        if s.utf8.count > 200 {                                          // 系統的上限是 255 個位元組，留給編號和副檔名
            while s.utf8.count > 200 { s.removeLast() }
        }
        return s.isEmpty ? "筆記" : s
    }
}
