import PencilKit
import SwiftUI
import UIKit

// TextSelfTest.swift（v12.17.85）：場景 textsame。量過的字記起來、樣子沒變不重設、沒變的線不重畫之後，
// 同一串動作（打開、縮放、選取、拖、改字、粗體、畫記、對齊、輸入）新舊做法各跑兩輪：每一步的位置、畫面要一模一樣，順便比快慢。平常不會跑。

@MainActor
enum TextSelfTest {
    private struct Step {
        var name: String
        var frames: [CGRect] = []
        var state: [String] = []
        var picture: UIImage?
        var ms = 0.0, settle = 0.0
    }

    private static func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    private static var view: NotebookView? { NotebookView.openViews.allObjects.first { $0.window != nil } }

    private static func use(sizes: Bool, dress: Bool, links: Bool) {
        TextSizes.on = sizes
        TextBoxView.keepDress = dress
        NotePageView.keepLinks = links
        TextSizes.testReset(file: !sizes)
    }

    static func same(_ library: LibraryModel) {
        Task { @MainActor in
            var out: [String] = []
            // 先開一次：數學式排好、存進快取
            let first = make(library, 0)
            library.openNotebook = first.meta
            for _ in 0 ..< 120 {
                await wait(0.25)
                if let v = view, let pv = v.pageViews.values.first, pv.window != nil,
                   !pv.textViews.values.contains(where: { $0.mathNotShown && !$0.distant }) { break }
            }
            // 舊、新各兩輪，再各開一樣（不一樣的時候才知道是哪一個造成的）
            let ways: [(name: String, sizes: Bool, dress: Bool, links: Bool)] = [
                ("舊", false, false, false), ("新", true, true, true), ("舊", false, false, false), ("新", true, true, true),
                ("只記大小", true, false, false), ("只有沒變不重設", false, true, false), ("只有線", false, false, true)]
            var runs: [(name: String, steps: [Step])] = []
            for (i, w) in ways.enumerated() {
                library.openNotebook = nil
                await wait(0.8)
                use(sizes: w.sizes, dress: w.dress, links: w.links)
                let steps = await play(library, make(library, i + 1))
                runs.append((w.name, steps))
                print("第 \(i + 1) 輪（\(w.name)）做完，\(steps.count) 步；量了 \(TextSizes.measured) 次、直接用 \(TextSizes.reused) 次；等排好最久 \(String(format: "%.2f", steps.map(\.settle).max() ?? 0)) 秒")
            }
            use(sizes: true, dress: true, links: true)
            let old = runs[0].steps, now = runs[1].steps, again = runs[2].steps
            var bad = 0
            var shown = 0
            for i in 0 ..< min(old.count, now.count) {
                let moved = shifted(old[i], now[i]), same = shifted(old[i], again[i])
                let pixels = different(old[i].picture, now[i].picture), noise = different(old[i].picture, again[i].picture)
                let ok = moved.count <= same.count && old[i].frames.count == now[i].frames.count && pixels <= noise + 40
                if !ok { bad += 1 }
                func ms(_ name: String) -> Double { runs.filter { $0.name == name }.map { $0.steps[i].ms }.min() ?? 0 }
                let others = runs[4...].map { r in "\(r.name) \(shifted(old[i], r.steps[i]).count) 個 \(different(old[i].picture, r.steps[i].picture)) 點" }
                out.append(String(format: "%@ %@：位置不一樣 %d 個、畫面不一樣 %d 點（舊的跑兩次本來就差 %d 個、%d 點）；%.1f → %.1f 毫秒",
                                  ok ? "對" : "不對", old[i].name, moved.count, pixels, same.count, noise, ms("舊"), ms("新"))
                           + (ok ? "" : "；" + others.joined(separator: "、")))
                if !ok, shown < 5 {
                    shown += 1
                    for k in moved.prefix(6) {
                        func t(_ s: Step) -> String {
                            let f = s.frames[k]
                            return String(format: "(%.2f, %.2f, %.2f×%.2f) %@", f.minX, f.minY, f.width, f.height, s.state[k])
                        }
                        out.append("    方塊 \(k)：舊 \(t(old[i]))｜新 \(t(now[i]))｜舊第二次 \(t(again[i]))")
                    }
                }
            }
            out.append(bad == 0 ? "全部一樣" : "有 \(bad) 步不一樣")
            print("====== 結果")
            print(out.joined(separator: "\n"))
            print("[場景結果]")
        }
    }

    /// 位置、大小不一樣的是哪幾個
    private static func shifted(_ x: Step, _ y: Step) -> [Int] {
        var out: [Int] = []
        for (k, pair) in zip(x.frames, y.frames).enumerated() {
            let (a, b) = pair
            if abs(a.minX - b.minX) > 0.01 || abs(a.minY - b.minY) > 0.01 || abs(a.width - b.width) > 0.01 || abs(a.height - b.height) > 0.01 { out.append(k) }
        }
        return out
    }

    // MARK: 同一串動作

    private static func play(_ library: LibraryModel, _ made: (meta: NotebookMeta, ids: [UUID])) async -> [Step] {
        var steps: [Step] = []
        let t = CACurrentMediaTime()
        library.openNotebook = made.meta
        for _ in 0 ..< 1000 {
            await wait(0.004)
            if let v = view, v.pageViews.values.contains(where: { $0.window != nil }) { break }
        }
        await wait(0.02)
        let opened = (CACurrentMediaTime() - t) * 1000
        guard let v = view, let pv = v.pageViews.values.first else { return [] }
        await wait(1.2)

        @MainActor func note(_ name: String, _ ms: Double, picture: Bool = true) async {
            let t0 = CACurrentMediaTime()
            await wait(0.3)
            for _ in 0 ..< 100 where pv.unrefinedTexts > 0 { await wait(0.05) }       // 分到後面幾格排的都排好
            let settle = CACurrentMediaTime() - t0
            await wait(0.3)
            pv.layoutIfNeeded()
            var s = Step(name: name, ms: ms)
            s.settle = settle
            s.frames = made.ids.map { id in pv.textViews[id].map { $0.linkRect } ?? .null }
            s.state = made.ids.map { id in pv.textViews[id].map { $0.testState } ?? "" }
            // 上緣的工具列、右邊和下面的位置條不比（會淡出）
            if picture {
                let r = CGRect(x: 0, y: 120, width: v.bounds.width - 30, height: v.bounds.height - 260)
                let f = UIGraphicsImageRendererFormat()
                f.scale = 1
                s.picture = UIGraphicsImageRenderer(size: r.size, format: f).image { _ in
                    v.drawHierarchy(in: CGRect(x: -r.minX, y: -r.minY, width: v.bounds.width, height: v.bounds.height), afterScreenUpdates: true)
                }
            }
            steps.append(s)
        }
        @MainActor func time(_ body: () -> Void) -> Double {
            let t0 = CACurrentMediaTime()
            body()
            v.layoutIfNeeded()
            CATransaction.flush()
            return (CACurrentMediaTime() - t0) * 1000
        }

        await note("打開", opened)
        for p in [1.0, 0.45, 1.8, 0.7, 1.0] as [CGFloat] {
            let ms = time { v.selfTestZoom(percent: p) }
            await note("縮放到 \(Int(p * 100))%", ms)
        }
        let long = made.ids[0], short = made.ids[1], math = made.ids[6]
        await note("選取長的方塊", time { v.selfTestText(long) })
        var total = 0.0
        for i in 0 ..< 40 {
            total += time { v.selfTestText(long) { $0.x += i % 2 == 0 ? 3 : 2; $0.y += 1 } }
            await wait(0.004)
        }
        await note("拖長的方塊（平均一格）", total / 40)
        await note("改寬度", time { v.selfTestText(long) { $0.fixedWidth = 300 } })
        await note("粗體", time { v.selfTestText(long) { $0.bold = true } })
        await note("置中、換顏色", time { v.selfTestText(long) { $0.align = 1; $0.rgba = [1, 0.8, 0.3, 1] } })
        await note("雙底線", time { v.selfTestText(long) { $0.underline = true; $0.underlineStyle = 2 } })
        await note("拿掉底線、靠左", time { v.selfTestText(long) { $0.underline = nil; $0.underlineStyle = nil; $0.align = 0 } })
        await note("字變大", time { v.selfTestText(long) { $0.fontSize += 6 } })
        await note("改字", time { v.selfTestText(long) { $0.text = "換成別的字：" + $0.text } })
        await note("改短的方塊的字", time { v.selfTestText(short) { $0.text = "短的，換了一段比較長一點的字" } })
        await note("輸入中", time { v.selfTestText(short, edit: true) }, picture: false)
        await note("打字", time { pv.textViews[short]?.textView.insertText("，再打幾個字") }, picture: false)
        await note("輸入中縮放", time { v.selfTestZoom(percent: 0.8) }, picture: false)
        await note("結束輸入", time { v.endTextSelection() })
        await note("選數學式的方塊", time { v.selfTestText(math) })
        total = 0
        for i in 0 ..< 40 {
            total += time { v.selfTestText(math) { $0.x += i % 2 == 0 ? 3 : 2; $0.y += 1 } }
            await wait(0.004)
        }
        await note("拖數學式的方塊（平均一格）", total / 40)
        await note("取消選取", time { v.endTextSelection() })
        await note("再縮放到 100%", time { v.selfTestZoom(percent: 1) })
        return steps
    }

    /// 差超過 40 的有幾點
    private static func different(_ a: UIImage?, _ b: UIImage?) -> Int {
        guard let a = a?.cgImage, let b = b?.cgImage else { return 0 }
        guard a.width == b.width, a.height == b.height else { return a.width * a.height }
        func bytes(_ image: CGImage) -> [UInt8] {
            var p = [UInt8](repeating: 0, count: image.width * image.height * 4)
            p.withUnsafeMutableBytes { m in
                let ctx = CGContext(data: m.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                ctx?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            return p
        }
        let x = bytes(a), y = bytes(b)
        var n = 0
        for i in stride(from: 0, to: x.count, by: 4)
        where abs(Int(x[i]) - Int(y[i])) > 40 || abs(Int(x[i + 1]) - Int(y[i + 1])) > 40 || abs(Int(x[i + 2]) - Int(y[i + 2])) > 40 { n += 1 }
        return n
    }

    // MARK: 測試用的白板：12 個各種樣子的方塊在正中間、100 個長的在旁邊，70 條線

    private static func make(_ library: LibraryModel, _ turn: Int) -> (meta: NotebookMeta, ids: [UUID]) {
        let meta = library.addBoard(in: nil, title: "字的大小比對 \(turn)", width: 20 * 842, height: 20 * 595)
        var data = Store.loadNotebook(meta.id)
        guard var page = data.rows.first?.pages.first else { return (meta, []) }
        let mid = CGPoint(x: page.spec.width / 2, y: page.spec.height / 2)
        let long = String(repeating: "波函數在邊界要連續，微分也要連續（位能有限時）。Hamiltonian 的本徵態互相正交，", count: 4)
        var texts: [TextBox] = []
        func add(_ text: String, _ change: (inout TextBox) -> Void = { _ in }) {
            var b = TextBox()
            b.text = text
            b.fontSize = 16
            let i = texts.count
            b.x = mid.x - 520 + CGFloat(i % 3) * 360
            b.y = mid.y - 330 + CGFloat(i / 3) * 170
            change(&b)
            texts.append(b)
        }
        add(long) { $0.fixedWidth = 330; $0.width = 330 }
        add("二階 PDE 的分類")
        add("兩行的\n短方塊，自動寬度") { $0.bold = true }
        add("有底線的標題") { $0.underline = true }
        add("粗底線、別的顏色") { $0.underline = true; $0.underlineStyle = 1; $0.underlineRGB = [0.45, 0.72, 1] }
        add("靠右、固定寬度的字會在這裡換行換行換行換行") { $0.fixedWidth = 200; $0.width = 200; $0.align = 2 }
        add("有式子：$E=\\frac{p^2}{2m}+V(x)$，後面還有字") { $0.fill = TextBoxStyle.linkedFill; $0.fillMode = 2; $0.shape = 1 }
        add("### Markdown\n- 第一點\n- 第二點 **粗的**") { $0.markdown = true; $0.fixedWidth = 300; $0.width = 300 }
        add("整個填滿的框") { $0.fill = [0.97, 0.78, 0.31]; $0.fillMode = 0; $0.shape = 1; $0.rgba = [0, 0, 0, 1] }
        add("上面一條的框") { $0.fill = [0.45, 0.72, 1]; $0.fillMode = 1; $0.shape = 0 }
        add("便利貼") { $0.sticky = true; $0.fill = [1, 0.9, 0.45]; $0.fillMode = 0; $0.rgba = [0, 0, 0, 1] }
        add("固定的方塊") { $0.locked = true; $0.fill = [0.53, 0.58, 0.95]; $0.fillMode = 2; $0.shape = 2 }
        for i in 0 ..< 100 {
            var b = TextBox()
            b.text = "第 \(i) 段：" + long
            b.fontSize = 15
            b.x = mid.x - 2300 + CGFloat(i % 10) * 460
            b.y = mid.y + (i < 50 ? -1750 : 500) + CGFloat((i % 50) / 10) * 260
            if i % 3 != 0 { b.fixedWidth = 400; b.width = 400 } else { b.width = 690 }
            texts.append(b)
        }
        page.texts = texts
        page.links = (0 ..< 70).map { i in
            BoxLink(from: texts[i % 2 == 0 ? 0 : 6].id, fromSide: 1 + i % 3, to: texts[12 + i].id, toSide: i % 4, rgb: i % 5 == 0 ? [1, 0.5, 0.4] : nil, dash: i % 7 == 0)
        }
        data.rows[0].pages[0] = page
        Store.saveNotebook(data, id: meta.id)
        Store.finishPendingSaves()
        return (meta, texts.map(\.id))
    }
}
