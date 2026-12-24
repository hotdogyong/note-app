import CoreGraphics
import Foundation

// NotionLayout.swift：一批方塊要怎麼排、放在白板哪裡（Notion 匯入分支）。只算位置，不碰畫面（Mac 上可以單獨測）
//   - 同一群的方塊一樣寬，一欄一欄往下放（放目前最矮的那一欄），外面包一個區塊
//   - 區塊差不多一樣高，由左到右、排滿換一排；小的區塊疊在同一直排，整批接近畫面的形狀，縮小看整批剛好放得下
//   - 整批找離目前畫面最近、放得下的空地，不壓到原本的東西

enum NotionLayout {
    struct Look {
        var width: CGFloat                   // 方塊的寬（外框）
        var gap: CGFloat = 18                // 方塊之間
        var pad: CGFloat = 18                // 方塊到區塊的邊
        var between: CGFloat = 40            // 區塊之間（左右）
        var row: CGFloat = 80                // 區塊之間（上下；要放得下標題）
        var framed = true                    // 外面有沒有區塊
        var aspect: CGFloat = 1.5            // 整批的寬 ÷ 高
    }

    struct Placed: Equatable {
        var frame: CGRect
        var origins: [CGPoint]               // 每個方塊外框的左上角
    }

    // MARK: 一群裡面

    /// 分成幾欄時每個方塊放哪裡：放目前最矮的那一欄（差不多高就放左邊的，順序看起來才對）
    static func columns(_ sizes: [CGSize], count: Int, look: Look) -> (origins: [CGPoint], size: CGSize) {
        guard !sizes.isEmpty else { return ([], .zero) }
        let n = min(max(count, 1), sizes.count)
        var bottom = [CGFloat](repeating: 0, count: n)
        var out: [CGPoint] = []
        for s in sizes {
            let low = bottom.min() ?? 0
            let c = bottom.firstIndex { $0 <= low + 1 } ?? 0
            out.append(CGPoint(x: CGFloat(c) * (look.width + look.gap), y: bottom[c]))
            bottom[c] += s.height + look.gap
        }
        let h = (bottom.max() ?? 0) - look.gap
        return (out, CGSize(width: CGFloat(n) * look.width + CGFloat(n - 1) * look.gap, height: max(h, 0)))
    }

    /// 高度不超過 limit 的最少欄數
    private static func fit(_ sizes: [CGSize], limit: CGFloat, look: Look) -> (origins: [CGPoint], size: CGSize) {
        let area = sizes.reduce(0) { $0 + $1.height + look.gap }
        var n = max(Int(area / max(limit, 1)), 1)
        while n > 1, columns(sizes, count: n - 1, look: look).size.height <= limit { n -= 1 }
        while n < sizes.count, columns(sizes, count: n, look: look).size.height > limit { n += 1 }
        return columns(sizes, count: n, look: look)
    }

    // MARK: 整批

    /// 好幾群一起排。回傳每一群的區塊、裡面方塊的位置（都從 0,0 開始），和整批的大小
    static func arrange(_ groups: [[CGSize]], look: Look) -> (placed: [Placed], size: CGSize) {
        guard !groups.isEmpty else { return ([], .zero) }
        let pad = look.framed ? look.pad : 0
        let tallest = groups.flatMap { $0 }.map(\.height).max() ?? 0
        let area = groups.reduce(0) { a, g in a + g.reduce(0) { $0 + ($1.height + look.gap) * (look.width + look.gap) } }
        let base = max((area / look.aspect).squareRoot(), tallest)
        var best: (score: CGFloat, placed: [Placed], size: CGSize)?
        for k in 0 ..< 14 {
            let limit = max(base * (0.32 + 0.09 * CGFloat(k)), tallest)
            let parts = groups.map { fit($0, limit: limit, look: look) }
            // 小的區塊疊在同一直排
            var stacks: [[(Int, CGRect)]] = []
            var sizes: [CGSize] = []
            for (i, p) in parts.enumerated() {
                let w = p.size.width + pad * 2, h = p.size.height + pad * 2
                if let last = sizes.last, last.height + look.row + h <= limit + pad * 2, abs(last.width - w) < look.width * 0.6 {
                    stacks[stacks.count - 1].append((i, CGRect(x: 0, y: last.height + look.row, width: w, height: h)))
                    sizes[sizes.count - 1] = CGSize(width: max(last.width, w), height: last.height + look.row + h)
                } else {
                    stacks.append([(i, CGRect(x: 0, y: 0, width: w, height: h))])
                    sizes.append(CGSize(width: w, height: h))
                }
            }
            // 一排放到多寬換行：試幾種，選整批的形狀最接近畫面、空地最少的
            let widest = sizes.map(\.width).max() ?? 0
            let total = sizes.reduce(0) { $0 + $1.width + look.between }
            for t in 0 ... 12 {
                let room = widest + (total - widest) * CGFloat(t) / 12
                var frames = [CGRect](repeating: .zero, count: groups.count)
                var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
                var size = CGSize.zero
                for (s, stack) in stacks.enumerated() {
                    if x > 0, x + sizes[s].width > room + 0.5 {
                        x = 0
                        y += rowHeight + look.row
                        rowHeight = 0
                    }
                    for (i, r) in stack { frames[i] = r.offsetBy(dx: x, dy: y) }
                    size.width = max(size.width, x + sizes[s].width)
                    rowHeight = max(rowHeight, sizes[s].height)
                    size.height = max(size.height, y + rowHeight)
                    x += sizes[s].width + look.between
                }
                let used = frames.reduce(0) { $0 + $1.width * $1.height }
                let waste = 1 - used / max(size.width * size.height, 1)
                let score = abs(log(max(size.width, 1) / max(size.height, 1) / look.aspect)) + waste * 0.9
                if best == nil || score < best!.score - 0.0001 {
                    let placed = frames.enumerated().map { i, f in
                        Placed(frame: f, origins: parts[i].origins.map { CGPoint(x: f.minX + pad + $0.x, y: f.minY + pad + $0.y) })
                    }
                    best = (score, placed, size)
                }
            }
        }
        return (best?.placed ?? [], best?.size ?? .zero)
    }

    // MARK: 放在哪裡

    /// 離 center 最近、放得下 size 的空地（左上角）；整張都放不下就 nil。taken：已經有東西的地方
    static func room(for size: CGSize, near center: CGPoint, in page: CGRect, avoiding taken: [CGRect], margin: CGFloat) -> CGPoint? {
        guard size.width <= page.width, size.height <= page.height else { return nil }
        // 把白板切成一格一格的，算每一格有沒有東西；用累加表很快就能知道一大塊是不是都空的
        let cell = min(max(max(page.width, page.height) / 420, 24), 220)
        let nx = max(Int((page.width / cell).rounded(.up)), 1), ny = max(Int((page.height / cell).rounded(.up)), 1)
        var sum = [Int32](repeating: 0, count: (nx + 1) * (ny + 1))
        for r in taken {
            let b = r.insetBy(dx: -margin, dy: -margin).offsetBy(dx: -page.minX, dy: -page.minY)
            let x0 = max(Int((b.minX / cell).rounded(.down)), 0), x1 = min(Int((b.maxX / cell).rounded(.up)), nx)
            let y0 = max(Int((b.minY / cell).rounded(.down)), 0), y1 = min(Int((b.maxY / cell).rounded(.up)), ny)
            guard x0 < x1, y0 < y1 else { continue }
            for y in y0 ..< y1 { for x in x0 ..< x1 { sum[(y + 1) * (nx + 1) + x + 1] = 1 } }
        }
        for y in 1 ... ny {
            for x in 1 ... nx {
                sum[y * (nx + 1) + x] += sum[(y - 1) * (nx + 1) + x] + sum[y * (nx + 1) + x - 1] - sum[(y - 1) * (nx + 1) + x - 1]
            }
        }
        let limitX = page.width - size.width, limitY = page.height - size.height
        func free(_ o: CGPoint) -> Bool {
            let x0 = Int(o.x / cell), x1 = min(Int(((o.x + size.width) / cell).rounded(.up)), nx)
            let y0 = Int(o.y / cell), y1 = min(Int(((o.y + size.height) / cell).rounded(.up)), ny)
            return sum[y1 * (nx + 1) + x1] - sum[y0 * (nx + 1) + x1] - sum[y1 * (nx + 1) + x0] + sum[y0 * (nx + 1) + x0] == 0
        }
        // 正中間就是空的：直接放
        let want = CGPoint(x: min(max(center.x - page.minX - size.width / 2, 0), limitX), y: min(max(center.y - page.minY - size.height / 2, 0), limitY))
        if free(want) { return CGPoint(x: want.x + page.minX, y: want.y + page.minY) }
        var best: (d: CGFloat, p: CGPoint)?
        for iy in 0 ... Int(limitY / cell) {
            for ix in 0 ... Int(limitX / cell) {
                let p = CGPoint(x: CGFloat(ix) * cell, y: CGFloat(iy) * cell)
                let d = hypot(p.x - want.x, p.y - want.y)
                if d < best?.d ?? .greatestFiniteMagnitude, free(p) { best = (d, p) }
            }
        }
        return best.map { CGPoint(x: $0.p.x + page.minX, y: $0.p.y + page.minY) }
    }

    /// 兩個方塊之間的線從哪一邊到哪一邊：0 上、1 右、2 下、3 左
    static func sides(_ a: CGRect, _ b: CGRect) -> (from: Int, to: Int) {
        if b.minX >= a.maxX { return (1, 3) }
        if b.maxX <= a.minX { return (3, 1) }
        return b.midY >= a.midY ? (2, 0) : (0, 2)
    }
}
