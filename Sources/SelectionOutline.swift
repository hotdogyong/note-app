import UIKit
import PencilKit

// SelectionOutline.swift：選很多筆的時候，選取框裡那圈紅色虛線的快速算法（v12.17.69）
// （筆記 App 的一部分；版本號與檔案清單在 ContentView.swift 開頭）
//
// 以前每一筆都描一圈粗線，再請系統把全部的圈合併成一個外形；選幾百筆要停住好幾秒。
// 筆數多的時候改成：把筆跡附近塗滿在一張小方格紙上（最多約 200×200 格），沿著塗滿的邊走一圈，再磨圓。
// 時間只跟筆跡的長度有關，跟筆數、互相重疊多少無關。

@MainActor
enum SelectionOutline {
    static var offForTest = false                       // 自動測試：用以前的算法比時間

    /// 這麼多筆（或很長的塗鴉）就用快速的算法；筆數少的照舊，外形比較貼
    static func isHeavy(_ strokes: [PKStroke]) -> Bool {
        if strokes.count > 40 { return true }
        var points = 0
        for stroke in strokes {
            points += stroke.path.count
            if points > 2500 { return true }
        }
        return false
    }

    /// 選到的筆跡往外 pad 的外形（頁面座標）
    static func coarse(of strokes: [PKStroke], pad: CGFloat) -> CGPath? {
        guard pad > 0 else { return nil }
        var bounds = CGRect.null
        for stroke in strokes { bounds = bounds.union(stroke.renderBounds) }
        guard !bounds.isNull, bounds.width.isFinite, bounds.height.isFinite else { return nil }
        let area = bounds.insetBy(dx: -pad, dy: -pad)
        let cell = max(pad * 0.7, max(area.width, area.height) / 200)
        // 外圍多留一格半空的：邊界一定封得起來（小數誤差也不會塗到最外面那一格）
        var grid = Grid(origin: CGPoint(x: area.minX - cell * 1.5, y: area.minY - cell * 1.5), cell: cell,
                        columns: Int(area.width / cell) + 5, rows: Int(area.height / cell) + 5)
        for stroke in strokes {
            let t = stroke.transform
            let k = max(sqrt(abs(t.a * t.d - t.b * t.c)), 0.0001)
            for point in stroke.path.interpolatedPoints(by: .distance(cell / k)) {
                grid.fill(around: point.location.applying(t), radius: point.size.width * k / 2 + pad)
            }
        }
        let path = CGMutablePath()
        for loop in grid.loops() where loop.area > 0 || loop.area <= -16 {     // 很小的洞不畫（筆畫中間的縫）
            add(loop.middles, of: grid, to: path)
        }
        return path.isEmpty ? nil : path
    }

    /// 方格紙：塗滿的格子、沿著邊走
    struct Grid {
        let origin: CGPoint
        let cell: CGFloat
        let columns: Int
        let rows: Int
        private(set) var filled: [Bool]

        init(origin: CGPoint, cell: CGFloat, columns: Int, rows: Int) {
            self.origin = origin
            self.cell = cell
            self.columns = max(columns, 3)
            self.rows = max(rows, 3)
            filled = [Bool](repeating: false, count: self.columns * self.rows)
        }

        /// 這個點四周 radius 以內的格子塗滿（最外面一圈永遠留空）
        mutating func fill(around p: CGPoint, radius: CGFloat) {
            guard p.x.isFinite, p.y.isFinite, radius.isFinite else { return }
            let x0 = max(1, Int(((p.x - radius - origin.x) / cell).rounded(.down)))
            let x1 = min(columns - 2, Int(((p.x + radius - origin.x) / cell).rounded(.down)))
            let y0 = max(1, Int(((p.y - radius - origin.y) / cell).rounded(.down)))
            let y1 = min(rows - 2, Int(((p.y + radius - origin.y) / cell).rounded(.down)))
            guard x0 <= x1, y0 <= y1 else { return }
            for y in y0 ... y1 {
                for x in x0 ... x1 { filled[y * columns + x] = true }
            }
        }

        /// 塗滿的區域每一圈的邊（每一小段邊的中點，單位是格；area > 0 是外圈、< 0 是洞）
        func loops() -> [(middles: [CGPoint], area: Int)] {
            // 每個格點往哪走：右 1、下 2、左 4、上 8；塗滿的格子永遠在行進方向的右手邊
            let line = columns + 1
            var out = [UInt8](repeating: 0, count: line * (rows + 1))
            for y in 1 ..< rows - 1 {
                for x in 1 ..< columns - 1 where filled[y * columns + x] {
                    if !filled[(y - 1) * columns + x] { out[y * line + x] |= 1 }
                    if !filled[y * columns + x + 1] { out[y * line + x + 1] |= 2 }
                    if !filled[(y + 1) * columns + x] { out[(y + 1) * line + x + 1] |= 4 }
                    if !filled[y * columns + x - 1] { out[(y + 1) * line + x] |= 8 }
                }
            }
            let step = [1, line, -1, -line]
            let dx: [CGFloat] = [1, 0, -1, 0]
            let dy: [CGFloat] = [0, 1, 0, -1]
            var used = [UInt8](repeating: 0, count: out.count)
            var found: [(middles: [CGPoint], area: Int)] = []
            for start in out.indices {
                while out[start] & ~used[start] != 0 {
                    let first = (out[start] & ~used[start]).trailingZeroBitCount
                    var at = start
                    var way = first
                    var middles: [CGPoint] = []
                    var area = 0
                    repeat {
                        used[at] |= 1 << UInt8(way)
                        let x = at % line, y = at / line
                        middles.append(CGPoint(x: CGFloat(x) + dx[way] / 2, y: CGFloat(y) + dy[way] / 2))
                        if way == 0 { area -= y } else if way == 2 { area += y }
                        at += step[way]
                        // 先右轉、再直走、最後左轉：只有一個角碰到的兩塊各走各的
                        let open = out[at]
                        let right = (way + 1) & 3, left = (way + 3) & 3
                        if open >> UInt8(right) & 1 == 1 {
                            way = right
                        } else if open >> UInt8(way) & 1 == 0 {
                            guard open >> UInt8(left) & 1 == 1 else { return found }
                            way = left
                        }
                    } while at != start || way != first
                    found.append((middles, area))
                }
            }
            return found
        }
    }

    /// 一圈邊磨圓接到路徑上（轉彎的地方才留點）
    private static func add(_ raw: [CGPoint], of grid: Grid, to path: CGMutablePath) {
        var m = raw
        let n = m.count
        guard n >= 4 else { return }
        for _ in 0 ..< 2 {
            let old = m
            for i in 0 ..< n {
                let a = old[(i + n - 1) % n], b = old[i], c = old[(i + 1) % n]
                m[i] = CGPoint(x: (a.x + 2 * b.x + c.x) / 4, y: (a.y + 2 * b.y + c.y) / 4)
            }
        }
        if n >= 8 {
            var turns = [Bool](repeating: false, count: n)
            for i in 0 ..< n {
                let a = m[(i + n - 1) % n], b = m[i], c = m[(i + 1) % n]
                turns[i] = abs((b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)) > 0.02
            }
            let kept = (0 ..< n).filter { turns[($0 + n - 1) % n] || turns[$0] || turns[($0 + 1) % n] }
            if kept.count >= 4 { m = kept.map { m[$0] } }
        }
        let p = m.map { CGPoint(x: grid.origin.x + $0.x * grid.cell, y: grid.origin.y + $0.y * grid.cell) }
        func middle(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        path.move(to: middle(p[p.count - 1], p[0]))
        for i in p.indices { path.addQuadCurve(to: middle(p[i], p[(i + 1) % p.count]), control: p[i]) }
        path.closeSubpath()
    }
}
