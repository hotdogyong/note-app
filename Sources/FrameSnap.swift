import Foundation
import CoreGraphics

// FrameSnap.swift（v12.17.82，使用者：長方形左上角有一個方塊（標題），所以可以省幾筆；畫完停一下就拉直，其他的不用）
// 手畫的框 → 橫平豎直的框。以前停住會變成完整的長方形，把留給標題的缺口也封起來；
// 現在缺口裡有東西（標題、圖、字）就留著，線從標題旁邊開始、到標題下面結束。只用 Foundation，可在 Mac 上單獨編譯測試。

struct FrameShape {
    var rect: CGRect
    /// 要畫的折線（轉角重複三次，保持尖銳）
    var points: [CGPoint]
    /// 留著缺口
    var open: Bool
    /// 平均偏差（圖形大小的幾倍）
    var error: CGFloat
}

enum FrameSnapper {
    /// raw：一筆的點（頁面座標）；content：頁面上其他東西的外框，用來看缺口裡有沒有東西。不像框就回傳 nil
    static func frame(for raw: [CGPoint], content: [CGRect]) -> FrameShape? {
        guard let first = raw.first else { return nil }
        var box = CGRect(origin: first, size: .zero)
        for p in raw { box = box.union(CGRect(origin: p, size: .zero)) }
        let size = max(box.width, box.height)
        guard size >= 30, min(box.width, box.height) >= 0.08 * size else { return nil }
        let pts = even(raw, count: 240)
        guard pts.count > 40 else { return nil }

        // 每一點看前後一小段的方向：橫的歸上、下邊，直的歸左、右邊（離邊緣太遠的不算）
        var top: [CGFloat] = [], bottom: [CGFloat] = [], left: [CGFloat] = [], right: [CGFloat] = []
        for i in pts.indices {
            let a = pts[max(i - 4, 0)], b = pts[min(i + 4, pts.count - 1)], p = pts[i]
            let dx = abs(b.x - a.x), dy = abs(b.y - a.y)
            if dy < dx * 0.45 {
                if p.y < box.midY { top.append(p.y) } else { bottom.append(p.y) }
            } else if dx < dy * 0.45 {
                if p.x < box.midX { left.append(p.x) } else { right.append(p.x) }
            }
        }
        guard top.count >= 4, bottom.count >= 4, left.count >= 4, right.count >= 4 else { return nil }
        // 四邊加起來要占大部分：圓、橢圓斜的部分很多，不會通過
        guard CGFloat(top.count + bottom.count + left.count + right.count) >= 0.8 * CGFloat(pts.count) else { return nil }
        var l = middle(left), r = middle(right), t = middle(top), b = middle(bottom)
        guard r - l > 0.6 * box.width, b - t > 0.6 * box.height else { return nil }

        // 沿著框走了多遠：頭尾之間沒走到的就是缺口
        func measure(_ rect: CGRect) -> (error: CGFloat, start: CGFloat, travel: CGFloat) {
            let around = 2 * (rect.width + rect.height)
            var total: CGFloat = 0, travel: CGFloat = 0, start: CGFloat = 0, last: CGFloat = 0
            for (i, p) in pts.enumerated() {
                let (s, d) = project(p, rect)
                total += d
                if i == 0 { start = s } else {
                    var step = s - last
                    if step > around / 2 { step -= around }
                    if step < -around / 2 { step += around }
                    travel += step
                }
                last = s
            }
            return (total / CGFloat(pts.count) / size, start, travel)
        }
        var rect = CGRect(x: l, y: t, width: r - l, height: b - t)
        var m = measure(rect)
        guard m.error < 0.035 else { return nil }
        var around = 2 * (rect.width + rect.height)
        // 沒繞到七成、繞超過一圈三成：不是框
        guard abs(m.travel) > 0.7 * around, abs(m.travel) < 1.3 * around else { return nil }

        let gap = around - abs(m.travel)
        let near = 0.012 * size
        if gap > 0.03 * around {                                  // 更小的只是沒接好
            let way: CGFloat = m.travel > 0 ? 1 : -1
            let blank = line(from: m.start + m.travel, by: way * gap, rect)       // 缺口那一段（從尾巴接回開頭）
            let inside = content.filter { c in
                // 太大的（底下一張圖、旁邊別的框）不算是缺口裡的東西
                guard c.width < 0.9 * rect.width, c.height < 0.5 * rect.height else { return false }
                return zip(blank, blank.dropFirst()).contains { touches(c.insetBy(dx: -near, dy: -near), $0, $1) }
            }
            // 左上角空一段：習慣留給標題的，還沒寫也留著（一般只是沒接好的缺口很小，照舊接起來）
            let title = blank.contains { hypot($0.x - rect.minX, $0.y - rect.minY) < 1 } && gap > 0.12 * size
            if !inside.isEmpty || title {
                // 線的頭或尾就在標題旁邊：那條邊對齊標題的中間（方塊有留白，稍微壓到邊上也算旁邊）
                for end in [pts[0], pts[pts.count - 1]] {
                    guard let c = inside.filter({ $0.minY - near < end.y && end.y < $0.maxY + near && !($0.minX + 0.2 * $0.width < end.x && end.x < $0.maxX - 0.2 * $0.width) })
                        .min(by: { abs($0.midX - end.x) < abs($1.midX - end.x) }) else { continue }
                    if abs(end.y - t) < abs(end.y - b), abs(c.midY - t) < 0.06 * size { t = c.midY }
                    else if abs(end.y - b) < abs(end.y - t), abs(c.midY - b) < 0.06 * size { b = c.midY }
                }
                rect = CGRect(x: l, y: t, width: r - l, height: b - t)
                m = measure(rect)
                around = 2 * (rect.width + rect.height)
                guard abs(m.travel) < around else { return closed(rect, m.error) }
                return FrameShape(rect: rect, points: dense(trimmed(line(from: m.start, by: m.travel, rect), 0.03 * size)), open: true, error: m.error)
            }
        }
        l = rect.minX; r = rect.maxX
        return closed(rect, m.error)
    }

    private static func closed(_ rect: CGRect, _ error: CGFloat) -> FrameShape {
        FrameShape(rect: rect, points: dense(line(from: 0, by: 2 * (rect.width + rect.height), rect)), open: false, error: error)
    }

    // MARK: 沿著框走的距離（左上角 0，順時針）

    private static func project(_ p: CGPoint, _ r: CGRect) -> (CGFloat, CGFloat) {
        let x = min(max(p.x, r.minX), r.maxX), y = min(max(p.y, r.minY), r.maxY)
        let all = [(x - r.minX, hypot(p.x - x, p.y - r.minY)),
                   (r.width + y - r.minY, hypot(p.x - r.maxX, p.y - y)),
                   (r.width + r.height + r.maxX - x, hypot(p.x - x, p.y - r.maxY)),
                   (2 * r.width + r.height + r.maxY - y, hypot(p.x - r.minX, p.y - y))]
        return all.min { $0.1 < $1.1 }!
    }

    private static func point(_ s: CGFloat, _ r: CGRect) -> CGPoint {
        let around = 2 * (r.width + r.height)
        var s = s.truncatingRemainder(dividingBy: around)
        if s < 0 { s += around }
        if s <= r.width { return CGPoint(x: r.minX + s, y: r.minY) }
        s -= r.width
        if s <= r.height { return CGPoint(x: r.maxX, y: r.minY + s) }
        s -= r.height
        if s <= r.width { return CGPoint(x: r.maxX - s, y: r.maxY) }
        return CGPoint(x: r.minX, y: r.maxY - (s - r.width))
    }

    /// 從 start 沿著框走 length（負的＝逆時針），經過的轉角都在裡面
    private static func line(from start: CGFloat, by length: CGFloat, _ r: CGRect) -> [CGPoint] {
        let around = 2 * (r.width + r.height)
        let corners = [0, r.width, r.width + r.height, 2 * r.width + r.height]
        var stops: [CGFloat] = []
        for turn in -2 ... 2 {
            for c in corners {
                let along = (c + CGFloat(turn) * around - start) * (length < 0 ? -1 : 1)
                if along > 0.001 * around, along < abs(length) - 0.001 * around { stops.append(along) }
            }
        }
        return ([0] + stops.sorted() + [abs(length)]).map { point(start + $0 * (length < 0 ? -1 : 1), r) }
    }

    /// 頭尾剛好在轉角旁邊時會多出一小截：拿掉
    private static func trimmed(_ line: [CGPoint], _ short: CGFloat) -> [CGPoint] {
        var out = line
        if out.count > 3, hypot(out[1].x - out[0].x, out[1].y - out[0].y) < short { out.removeFirst() }
        if out.count > 3, hypot(out[out.count - 1].x - out[out.count - 2].x, out[out.count - 1].y - out[out.count - 2].y) < short { out.removeLast() }
        return out
    }

    private static func dense(_ corners: [CGPoint]) -> [CGPoint] {
        var out: [CGPoint] = []
        for (i, a) in corners.enumerated() {
            out += [a, a, a]
            guard i + 1 < corners.count else { break }
            let b = corners[i + 1]
            for k in 1 ..< 10 {
                let t = CGFloat(k) / 10
                out.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        return out
    }

    // MARK: 小工具

    private static func middle(_ v: [CGFloat]) -> CGFloat {
        let s = v.sorted()
        return (s[(s.count - 1) / 2] + s[s.count / 2]) / 2
    }

    /// 橫的或直的一段有沒有碰到這個框
    private static func touches(_ c: CGRect, _ a: CGPoint, _ b: CGPoint) -> Bool {
        max(a.x, b.x) >= c.minX && min(a.x, b.x) <= c.maxX && max(a.y, b.y) >= c.minY && min(a.y, b.y) <= c.maxY
    }

    /// 照長度平均取點
    private static func even(_ raw: [CGPoint], count: Int) -> [CGPoint] {
        var far: [CGFloat] = [0]
        for (a, b) in zip(raw, raw.dropFirst()) { far.append(far[far.count - 1] + hypot(b.x - a.x, b.y - a.y)) }
        guard let total = far.last, total > 0 else { return [] }
        var out: [CGPoint] = [], i = 0
        for k in 0 ... count {
            let want = total * CGFloat(k) / CGFloat(count)
            while i < raw.count - 2, far[i + 1] < want { i += 1 }
            let span = far[i + 1] - far[i], t = span > 0 ? min(max((want - far[i]) / span, 0), 1) : 0
            out.append(CGPoint(x: raw[i].x + (raw[i + 1].x - raw[i].x) * t, y: raw[i].y + (raw[i + 1].y - raw[i].y) * t))
        }
        return out
    }
}
