import PencilKit
import UIKit

// InkGoneSelfTest.swift（v12.20.2）：筆記本裡筆跡有時候會突然不見、動一下才回來（使用者）。平常使用時什麼都不會做。
//   inkgone：30 頁、每頁幾百筆；捲動、跳頁、縮放、上一步、換筆、記憶體不足之後，照筆跡資料的位置一點一點看畫面上有沒有真的畫出來
//   inkgonepdf：同一套，在 PDF 頁上（有螢光筆、分兩層）
@MainActor
extension NotebookView {
    /// 看得到的筆跡有幾個點、其中幾個點畫面上沒有顏色
    private func inkMissing() -> (all: Int, gone: Int) {
        let size = outer.bounds.size
        let w = Int(size.width), h = Int(size.height)
        guard w > 0, h > 0 else { return (0, 0) }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: f).image { _ in
            outer.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: false)
        }
        px.withUnsafeMutableBytes { raw in
            guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let cg = image.cgImage else { return }
            c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var all = 0, gone = 0
        let seen = CGRect(x: 90, y: 130, width: size.width - 200, height: size.height - 240)       // 工具列、筆盒蓋住的不算
        for pv in pageViews.values {
            let s = pv.bounds.width / max(pv.page.spec.width, 1)
            for stroke in pv.canvas.drawing.strokes where stroke.ink.inkType == .pen {
                let path = stroke.path
                guard path.count > 2 else { continue }
                let p = path[path.count / 2].location.applying(stroke.transform)
                let at = pv.convert(CGPoint(x: p.x * s, y: p.y * s), to: outer)
                let q = CGPoint(x: at.x - outer.bounds.minX, y: at.y - outer.bounds.minY)
                guard seen.contains(q) else { continue }
                all += 1
                var hit = false
                for dy in -3 ... 3 where !hit {
                    for dx in -3 ... 3 {
                        let i = ((Int(q.y) + dy) * w + Int(q.x) + dx) * 4
                        if Int(px[i]) - Int(px[i + 1]) > 45 { hit = true; break }                // 測試的筆跡都是紅的
                    }
                }
                if !hit { gone += 1 }
            }
        }
        return (all, gone)
    }

    func selfTestInkGone(_ done: @escaping (String) -> Void) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            InkWatch.forget()                                    // 紀錄會存檔：同一台上前一個場景故意弄壞的不要算進來
            var lines: [String] = [], bad = 0
            @MainActor func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
            /// 停下來之後每隔一段看一次；最後還是不見的話，動一下再看會不會回來
            @MainActor func look(_ name: String, _ total: Double = 4.5) async {
                var list: [String] = [], last = (all: 0, gone: 0), late = false
                let t0 = Date()
                while Date().timeIntervalSince(t0) < total {
                    last = self.inkMissing()
                    let t = Date().timeIntervalSince(t0)
                    if last.gone * 20 > last.all, t > 1.5 { late = true }
                    list.append(String(format: "%.1f秒 %d/%d", t, last.gone, last.all))
                    await wait(0.35)
                }
                var after = ""
                if last.gone * 20 > last.all {
                    self.outer.contentOffset.y += 30
                    await wait(1)
                    let n = self.inkMissing()
                    after = "；動一下之後 \(n.gone)/\(n.all)"
                }
                let wrong = late || last.all == 0
                if wrong { bad += 1 }
                lines.append("\(wrong ? "不對" : "對")：\(name)（沒畫出來/看得到的）\(list.joined(separator: "  "))\(after)")
                print(lines.last ?? "")
            }
            func more(_ pv: NotePageView, _ k: Int) -> [PKStroke] {
                InkGone.strokes(4, seed: UInt64(900 + k), in: CGRect(x: 200, y: 300, width: 160, height: 160))
            }
            @MainActor func current() -> NotePageView? {
                let c = CGPoint(x: self.outer.bounds.midX, y: self.outer.bounds.midY)
                return self.pageViews.values.first { $0.convert($0.bounds, to: self.outer).contains(c) } ?? self.pageViews.values.first
            }
            await look("剛打開")
            for k in 1 ... 3 {
                for _ in 0 ..< 40 { self.outer.contentOffset.y += 45; await wait(0.016) }
                await look("連續往下捲第 \(k) 次", 3)
            }
            self.jump(toRow: min(18, self.model.notebook.rows.count - 1), page: 0)
            await look("跳到很遠的一頁")
            self.outer.setContentOffset(CGPoint(x: self.outer.contentOffset.x, y: self.outer.contentOffset.y - 500), animated: true)
            await look("動畫捲回來一點")
            if let pv = current() {
                for k in 0 ..< 3 { pv.setDrawingRecorded(pv.canvas.drawing.addingStrokes(more(pv, k))); await wait(0.3) }
                await look("寫了幾筆", 2.5)
                self.undoManager?.undo()
                await look("上一步，停著", 6.5)
                self.undoManager?.undo()
                await wait(2)
                self.outer.contentOffset.y += 420
                await look("上一步，2 秒後捲半頁", 6)
                self.undoManager?.redo()
                await wait(2)
                self.outer.contentOffset.y -= 700
                await look("重做，2 秒後捲到上一頁", 6)
                self.outer.contentOffset.y += 700
                await look("再捲回來", 4)
            }
            let z = self.zoom
            for m in [1.6, 2.4, 0.7, 1.0] as [CGFloat] {
                self.selfTestZoom(to: z * m)
                await look("縮放 \(m) 倍", 4)
                self.outer.contentOffset.y += 300
                await look("　縮放 \(m) 倍後捲一下", 3)
                if m == 2.4 {
                    self.undoManager?.undo()
                    await wait(2)
                    self.outer.contentOffset.y += 350
                    await look("　放大時上一步、再捲", 6)
                }
            }
            self.setTool(PKInkingTool(.marker, color: .systemYellow, width: 20))
            await look("拿起螢光筆", 4)
            self.setTool(PKInkingTool(.pen, color: .systemRed, width: 3))
            await look("換回鋼筆", 4)
            let memory = NSSelectorFromString("_performMemoryWarning")
            if UIApplication.shared.responds(to: memory) { UIApplication.shared.perform(memory) }
            await look("系統說記憶體不夠", 4)
            NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: UIApplication.shared)
            await wait(0.5)
            NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: UIApplication.shared)
            await look("假裝退到背景再回來", 4)
            lines.append("自動檢查看了 \(InkWatch.checks) 次，最久 \(String(format: "%.1f", InkWatch.worstMs)) ms，說沒畫出來的 \(InkWatch.notes.count) 次")
            if !InkWatch.notes.isEmpty { bad += 1 }
            // 時間花在哪裡：數筆跡、整個畫面拍、縮小拍、只拍幾小塊
            if let pv = current() {
                let c = pv.canvas
                let seen = pv.convert(self.outer.bounds, from: self.outer).intersection(pv.bounds)
                @MainActor func draw(_ area: CGRect, _ scale: CGFloat) {
                    let f = UIGraphicsImageRendererFormat()
                    f.scale = scale
                    f.opaque = false
                    f.preferredRange = .standard
                    _ = UIGraphicsImageRenderer(size: area.size, format: f).image { _ in
                        c.drawHierarchy(in: CGRect(x: -area.minX, y: -area.minY, width: c.bounds.width, height: c.bounds.height), afterScreenUpdates: false)
                    }
                }
                let tiles = (0 ..< 4).map { CGRect(x: seen.minX + seen.width * (0.15 + 0.35 * CGFloat($0 % 2)), y: seen.minY + seen.height * (0.15 + 0.35 * CGFloat($0 / 2)), width: 120, height: 120) }
                @MainActor func time(_ name: String, _ work: () -> Void) async {
                    var all: [Double] = []
                    for _ in 0 ..< 6 {
                        let t = CACurrentMediaTime()
                        work()
                        all.append((CACurrentMediaTime() - t) * 1000)
                        await wait(0.15)
                    }
                    lines.append("　　\(name)：" + all.map { String(format: "%.0f", $0) }.joined(separator: " ") + " ms")
                }
                await time("數筆跡") { _ = c.drawing.strokes.map { $0.renderBounds } }
                await time("整個畫面") { draw(seen, 1) }
                await time("整個畫面、四分之一") { draw(seen, 0.25) }
                await time("一小塊") { draw(tiles[0], 1) }
                await time("四小塊") { tiles.forEach { draw($0, 1) } }
                InkWatch.worstMs = 0
                for _ in 0 ..< 5 {
                    let t = CACurrentMediaTime()
                    let r = await self.inkUndrawn(pv)
                    lines.append("　　整套檢查：\(r.gone)/\(r.all)，前後 \(Int((CACurrentMediaTime() - t) * 1000)) ms，一塊最久 \(Int(InkWatch.worstMs)) ms")
                }
            }
            // 假裝系統沒畫：把畫布裡面的東西藏起來，要自己發現、換一張畫布救回來
            if let pv = current() {
                let old = pv.canvas
                old.subviews.forEach { $0.isHidden = true }
                await wait(0.5)
                let hidden = self.inkMissing()
                self.outer.contentOffset.y += 2
                await wait(6)
                let now = self.inkMissing()
                let ok = (pv.hasInkOverlay || hidden.gone > 20) && InkWatch.notes.count == 1 && now.gone == 0 && now.all > 20 && pv.canvas !== old
                if !ok { bad += 1 }
                lines.append("\(ok ? "對" : "不對")：假裝沒畫出來：\(hidden.gone)/\(hidden.all) → \(now.gone)/\(now.all)；紀錄：\(InkWatch.notes.last.map { "\($0.what)，\($0.gone)/\($0.all)，\($0.fixed)" } ?? "沒有")")
            }
            lines.append("清殘影換了 \(NotePageView.spareSwaps) 次")
            lines.append("====== 結果：不對的 \(bad) 項")
            done(lines.joined(separator: "\n"))
        }
    }
}

enum InkGone {
    /// 紅色的短線，散在 area 裡
    static func strokes(_ count: Int, seed start: UInt64, in area: CGRect) -> [PKStroke] {
        var seed = start
        func next() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((seed >> 33) % 100_000) / 100_000
        }
        let ink = PKInk(.pen, color: UIColor(red: 0.95, green: 0.1, blue: 0.1, alpha: 1))
        return (0 ..< count).map { n in
            let x = area.minX + next() * area.width, y = area.minY + next() * area.height
            let pts = (0 ..< 9).map { k in
                PKStrokePoint(location: CGPoint(x: x + CGFloat(k) * 2, y: y + sin(CGFloat(k)) * 3), timeOffset: Double(k) * 0.02,
                              size: CGSize(width: 2.6, height: 2.6), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
            }
            return PKStroke(ink: ink, path: PKStrokePath(controlPoints: pts, creationDate: Date().addingTimeInterval(Double(n - count))))
        }
    }

    static func marker(at y: CGFloat) -> PKStroke {
        let pts = (0 ..< 20).map { k in
            PKStrokePoint(location: CGPoint(x: 80 + CGFloat(k) * 20, y: y), timeOffset: Double(k) * 0.02,
                          size: CGSize(width: 18, height: 18), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(.marker, color: UIColor.systemYellow.withAlphaComponent(0.8)), path: PKStrokePath(controlPoints: pts, creationDate: Date()))
    }

    /// 每一頁放 count 筆
    @MainActor static func fill(_ id: UUID, count: Int, markers: Bool) {
        for (r, row) in Store.loadNotebook(id).rows.enumerated() {
            for page in row.pages {
                var all = strokes(count, seed: UInt64(r * 31 + 7), in: CGRect(x: 30, y: 30, width: page.spec.width - 80, height: page.spec.height - 60))
                if markers { all = [marker(at: 200), marker(at: 420)] + all }
                Store.saveDrawing(PKDrawing(strokes: all), pageID: page.id)
            }
        }
        Store.finishPendingSaves()
    }
}
