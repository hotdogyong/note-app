import PencilKit
import UIKit

// InkCutSelfTest.swift（v12.20.4）：縮小之後右邊一整條筆跡沒畫（使用者的截圖，v12.20.3）。平常使用時什麼都不會做。
//   inkcut：印出系統把一頁切成幾格；寫一寫就縮放很多次，看有沒有漏；再故意讓系統漏掉（整頁、只漏最右邊一格），看抓不抓得到、救不救得回來
@MainActor
extension NotebookView {
    /// 整頁看得到的每一筆（不抽樣）：沒畫出來的在頁面的哪一塊
    private func inkHoles(_ pv: NotePageView) -> (all: Int, gone: Int, area: CGRect) {
        let canvas = pv.canvas
        let seen = pv.convert(outer.bounds, from: outer).intersection(pv.bounds)
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let w = Int(seen.width), h = Int(seen.height)
        guard !seen.isNull, w > 20, h > 20 else { return (0, 0, .null) }
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: f).image { _ in
            canvas.drawHierarchy(in: CGRect(x: -seen.minX, y: -seen.minY, width: canvas.bounds.width, height: canvas.bounds.height), afterScreenUpdates: false)
        }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { raw in
            guard let cg = image.cgImage else { return }
            CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var all = 0, gone = 0, area = CGRect.null
        for stroke in canvas.drawing.strokes where stroke.path.count > 2 {
            let p = stroke.path.interpolatedPoint(at: CGFloat(stroke.path.count - 1) / 2).location.applying(stroke.transform)
            let x = Int(p.x * s - seen.minX), y = Int(p.y * s - seen.minY)
            guard x > 6, y > 6, x < w - 6, y < h - 6 else { continue }
            all += 1
            var hit = false
            for dy in -3 ... 3 where !hit { for dx in -3 ... 3 where px[((y + dy) * w + x + dx) * 4 + 3] > 8 { hit = true; break } }
            if !hit {
                gone += 1
                area = area.union(CGRect(x: p.x, y: p.y, width: 1, height: 1))
            }
        }
        return (all, gone, area)
    }

    /// 系統切的格子（畫布裡有內容的圖層）
    private func inkTiles(_ canvas: PKCanvasView) -> [(layer: CALayer, frame: CGRect)] {
        var out: [(CALayer, CGRect)] = []
        func walk(_ l: CALayer, _ depth: Int) {
            for sub in l.sublayers ?? [] where depth < 12 {
                let r = canvas.layer.convert(sub.bounds, from: sub)
                if sub.contents != nil, sub.sublayers?.isEmpty ?? true, r.width > 60, r.height > 60, !sub.isHidden { out.append((sub, r)) }
                walk(sub, depth + 1)
            }
        }
        walk(canvas.layer, 0)
        return out
    }

    private func tileText(_ pv: NotePageView) -> String {
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let list = inkTiles(pv.canvas)
        let xs = Set(list.map { Int(($0.frame.minX / s).rounded()) }).sorted(), ys = Set(list.map { Int(($0.frame.minY / s).rounded()) }).sorted()
        return "\(list.count) 格，左邊界（頁面座標）\(xs)，上邊界 \(ys)，一格 \(list.first.map { "\(Int($0.frame.width))×\(Int($0.frame.height)) 點、\(NSStringFromClass(type(of: $0.layer)))" } ?? "")"
    }

    func selfTestInkCut(_ done: @escaping (String) -> Void) {
        Task { @MainActor [weak self] in
            guard let self, let id = self.model.notebook.rows.first?.pages.first?.id, let pv = self.pageViews[id] else { return done("沒有頁面") }
            var lines: [String] = [], bad = 0
            @MainActor func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
            @MainActor func say(_ ok: Bool?, _ t: String) {
                if ok == false { bad += 1 }
                lines.append((ok.map { $0 ? "對：" : "不對：" } ?? "　　") + t)
                print(lines.last ?? "")
            }
            let perScale = self.zoom / (pv.bounds.width / max(pv.page.spec.width, 1))
            let mid = CGPoint(x: self.bounds.midX, y: self.bounds.midY)
            /// 縮到一點是螢幕上 s 點
            @MainActor func pinch(_ s: CGFloat, at p: CGPoint? = nil) async { await self.selfTestPinch(to: s * perScale, at: p ?? mid) }
            let tiled = pv.canvas.subviews.first { NSStringFromClass(type(of: $0)).contains("TiledView") }
            if let t = tiled {
                let names = ["tileSize", "tileScale", "tileLevel"].map { n in "\(n) \(t.responds(to: NSSelectorFromString(n)) ? "\(t.value(forKey: n) ?? "")" : "沒有")" }
                say(nil, "剛打開：" + names.joined(separator: "、"))
            }

            // 1. 格子怎麼切
            InkWatch.paused = true
            for s in [0.838, 1.0, 1.508, 2.2, 3.0] as [CGFloat] {
                await pinch(s)
                await wait(1)
                say(nil, String(format: "一點＝%.3f：", s) + self.tileText(pv))
            }

            // 2. 平常的動作：寫、縮放、捲、上一步，換不同的順序，看系統自己會不會漏
            var left = 0
            let scales: [CGFloat] = [1.508, 0.838, 2.4, 0.838, 1.2, 0.838, 3, 1.508]
            for k in 0 ..< 16 {
                let s = scales[k % scales.count]
                await pinch(s, at: CGPoint(x: self.bounds.width * [0.2, 0.5, 0.8][k % 3], y: self.bounds.height * [0.3, 0.7][k % 2]))
                if k % 4 == 1 { self.selfTestRowEdge(right: k % 8 == 1) }
                let seen = pv.convert(self.outer.bounds, from: self.outer).intersection(pv.bounds)
                if k % 3 != 2, !seen.isNull {
                    let p = pv.convert(CGPoint(x: seen.maxX - 90, y: seen.midY), to: nil)
                    for n in 0 ..< 3 { _ = await FakePencil.write(FakePencil.scribble(at: CGPoint(x: p.x, y: p.y + CGFloat(n) * 30), size: 40, turn: n), on: pv.canvas) }
                    if k % 4 == 3 { self.undoManager?.undo() }
                }
                await pinch(scales[(k + 1) % scales.count])
                await wait(0.5)
                let a = self.inkHoles(pv)
                await wait(1.2)
                let b = self.inkHoles(pv)
                if b.gone > 0 || b.all == 0 { left += 1 }
                if a.gone > 0 || b.gone > 0 { say(nil, "第 \(k + 1) 輪：0.5 秒 \(a.gone)/\(a.all)，1.7 秒 \(b.gone)/\(b.all)，在 \(b.area.integral)；\(self.tileText(pv))") }
            }
            say(left == 0, "寫完馬上縮放 16 輪，停下來之後還有沒畫的 \(left) 輪")

            // 2.5 真正的原因：縮小的時候按上一步，停手之後在底下換了一張新畫布，右邊、下面就少一塊（舊的順序也跑一次，證明測得出來）
            InkWatch.paused = true                               // 不要讓自動補救幫忙，看換畫布本身對不對
            for old in [true, false] {
                NotePageView.oldCanvasOrder = old
                await pinch(1.508)
                await pinch(0.838)
                pv.setDrawingRecorded(pv.canvas.drawing.addingStrokes(InkGone.strokes(3, seed: 77, in: CGRect(x: 200, y: 300, width: 100, height: 100))))
                await wait(0.3)
                self.undoManager?.undo()
                let n = NotePageView.spareSwaps, t0 = Date()
                while NotePageView.spareSwaps == n, Date().timeIntervalSince(t0) < 14 { await wait(0.3) }
                await wait(1.5)
                let a = self.inkHoles(pv), swapped = NotePageView.spareSwaps > n
                await pinch(0.5)
                await wait(0.8)
                let b = self.inkHoles(pv)
                let t = "縮小時按上一步、換了新畫布\(swapped ? "" : "（沒有換）")：沒畫 \(a.gone)/\(a.all)，在頁面 \(a.area.isNull ? "沒有" : "\(Int(a.area.minX))～\(Int(a.area.maxX))、\(Int(a.area.minY))～\(Int(a.area.maxY))")；再縮放 \(b.gone)/\(b.all)"
                if old { say(swapped && a.gone > 10 && a.area.maxX > 500, "舊的順序真的會少一塊：" + t) } else { say(swapped && a.gone == 0 && a.all > 30 && b.gone == 0, t) }
            }
            NotePageView.oldCanvasOrder = false
            InkWatch.paused = false

            // 3. 故意讓系統漏掉整頁（縮放的時候不准它畫）：動外面沒有用，動畫布自己才有用
            let off = NSSelectorFromString("setDisableTileRendering:")
            @MainActor func block(_ on: Bool) {
                for v in pv.canvas.subviews where v.responds(to: off) { v.setValue(on, forKey: "disableTileRendering") }
            }
            await pinch(1.508)
            await wait(1)
            block(true)
            await pinch(0.838)
            await wait(0.3)
            block(false)
            await wait(2)
            let h0 = self.inkHoles(pv)
            self.outer.contentOffset.y += 20
            await wait(0.8)
            let h1 = self.inkHoles(pv)
            self.outer.contentOffset.y -= 20
            pv.nudgeCanvas()
            await wait(0.8)
            let h2 = self.inkHoles(pv)
            say(nil, "系統沒畫：放著 2 秒 \(h0.gone)/\(h0.all)；捲整本 \(h1.gone)/\(h1.all)；動畫布自己 \(h2.gone)/\(h2.all)")
            say(h0.gone == 0 || h2.gone == 0, "動畫布自己救得回來")

            // 4. 同樣漏掉，讓 App 自己發現
            var hidden: [CALayer] = []
            @MainActor func auto(_ name: String, _ make: () async -> Void) async {
                let n = InkWatch.notes.count
                InkWatch.paused = false
                await make()
                let t0 = Date()
                var first = self.inkHoles(pv), back = -1.0
                while Date().timeIntervalSince(t0) < 7 {
                    await wait(0.25)
                    let now = self.inkHoles(pv)
                    if now.gone > first.gone { first = now }
                    if first.gone > 0, now.gone == 0 { back = Date().timeIntervalSince(t0); break }
                }
                await wait(1)
                let end = self.inkHoles(pv)
                for l in hidden { l.isHidden = false }
                let note = InkWatch.notes.count > n ? InkWatch.notes.last.map { "\($0.what)，停 \($0.idle) 秒，\($0.gone)/\($0.all)，\($0.fixed)" } ?? "" : "沒有紀錄"
                say(first.gone > 0 && end.gone == 0 && end.all > 30 && InkWatch.notes.count > n,
                    String(format: "%@：%d/%d 沒畫（頁面 %d～%d）→ %.1f 秒後回來，現在 %d/%d；%@", name, first.gone, first.all, Int(first.area.minX), Int(first.area.maxX), back, end.gone, end.all, note))
                InkWatch.paused = true
            }
            await auto("縮小時整頁沒畫") {
                await pinch(1.508)
                await wait(0.3)
                block(true)
                await pinch(0.838)
                await wait(0.2)
                block(false)
            }
            await pinch(1.508)
            await wait(1)
            await auto("只有最右邊那一排沒畫") {
                await pinch(0.838)
                await wait(0.25)
                let list = self.inkTiles(pv.canvas), edge = list.map { $0.frame.minX }.max() ?? 0
                for t in list where abs(t.frame.minX - edge) < 2 { t.layer.isHidden = true; hidden.append(t.layer) }
            }

            // 5. 沒漏的時候不可以說漏（說了會一直換畫布）
            let n = InkWatch.notes.count
            InkWatch.paused = false
            InkWatch.worstMs = 0
            let c0 = InkWatch.checks
            for s in [1.508, 0.5, 2.4, 0.838] as [CGFloat] { await pinch(s); await wait(2.5) }
            let t = CACurrentMediaTime()
            let r = await self.inkUndrawn(pv)
            say(InkWatch.notes.count == n && InkWatch.checks > c0, "沒漏的時候：看了 \(InkWatch.checks - c0) 次，誤報 \(InkWatch.notes.count - n) 次；一次看 \(r.all) 個點、前後 \(Int((CACurrentMediaTime() - t) * 1000)) ms，一塊最久 \(Int(InkWatch.worstMs)) ms")
            lines.append("====== 結果：不對的 \(bad) 項")
            done(lines.joined(separator: "\n"))
        }
    }
}
