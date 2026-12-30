import PencilKit
import SwiftUI
import UIKit

// PowerSelfTest.swift（v12.17.85）：同一張很滿的白板，停著、寫字、捲動、縮放、打開各花多少力氣（場景 petpower）。
// 每一段量兩輪，再各做一次讓雲端的 Mac 取樣（sim.yml 看到「[取樣]」就錄下那幾秒，時間花在哪個函式）。平常不會跑。

@MainActor
enum PowerSelfTest {
    private struct Phase {
        let name: String
        let run: @MainActor () async -> Void
    }

    private static func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    private static var view: NotebookView? { NotebookView.openViews.allObjects.first { $0.window != nil } }
    private static var opens: [Int] = []
    private static var turn = 0

    static func run(_ library: LibraryModel) {
        Task { @MainActor in
            var out = [await PetSelfTest.oneGhost()]
            for title in ["量子力學 上", "電磁學", "線性代數"] { _ = library.addNotebook(in: nil, title: title) }
            let t0 = CACurrentMediaTime()
            let board = makeBoard(library)
            out.append(String(format: "做白板 %.1f 秒", CACurrentMediaTime() - t0))
            await open(library, board)
            guard let v = view else { return report(out + ["白板沒有打開：不對"]) }
            v.selfTestZoom(percent: 0.6)
            await wait(6)
            if let c = v.pageViews.values.first?.canvas { out.append("60%：" + layers(c)) }
            // 剛打開停著的時候背景在忙什麼：這一段只有第一次看得到
            let first = await MainSampler.record(4)
            print("[取樣] 剛打開：" + first.text)
            let phases = [
                Phase(name: "白板停著") { await wait(8) },
                Phase(name: "寫 24 筆") {
                    for _ in 0 ..< 24 {
                        turn += 1
                        view?.selfTestWrite(near: turn)
                        await wait(0.3)
                    }
                    await wait(1.5)
                },
                Phase(name: "捲一下停一下 5 次") {
                    for i in 0 ..< 5 {
                        await scroll(0.6, i % 2 == 0 ? 22 : -22)
                        await wait(0.9)
                    }
                },
                Phase(name: "縮放 4 次") {
                    for f in [0.5, 2, 1.6, 1 / 1.6] as [CGFloat] {
                        await view?.selfTestPinch(f)
                        await wait(1.3)
                    }
                },
                Phase(name: "關掉再打開 2 次") {
                    for _ in 0 ..< 2 {
                        library.openNotebook = nil
                        await wait(1)
                        await open(library, board)
                        await wait(3)
                    }
                    view?.selfTestZoom(percent: 0.6)
                },
                Phase(name: "首頁停著") {
                    library.openNotebook = nil
                    await wait(9)
                }
            ]
            for round in 1 ... 2 {
                for p in phases {
                    if view == nil, p.name != "首頁停著" {
                        await open(library, board)
                        view?.selfTestZoom(percent: 0.6)
                        await wait(5)
                    }
                    _ = PowerLog.takeJobs()
                    let a = PowerMark.now(), server = ScreenServer.ms, from = CACurrentMediaTime()
                    await p.run()
                    let used = PowerMark.now().since(a).text, screen = ScreenServer.text(ScreenServer.rate(from: server, at: from))
                    let jobs = PowerLog.takeJobs().sorted { $0.value.cpu > $1.value.cpu }.map { "\($0.key) \($0.value.count) 次 \(Int($0.value.cpu * 1000)) ms" }
                    out.append("第 \(round) 輪　\(p.name)：\(used)；畫面系統每秒 \(screen) ms；背景：" + (jobs.isEmpty ? "沒有" : jobs.joined(separator: "、")))
                    print(out.last ?? "")
                }
            }
            out.append("打開到第一次畫好：\(opens) ms")
            for p in phases {
                if view == nil, p.name != "首頁停著" {
                    await open(library, board)
                    view?.selfTestZoom(percent: 0.6)
                    await wait(5)
                }
                // App 自己錄（雲端的 sample 一次要整理一百秒，錄不到後面幾段）
                async let tree = MainSampler.record(7)
                await p.run()
                let t = await tree
                print("[取樣] \(p.name)：" + t.text)
                await wait(1)
            }
            out.append("記一筆：" + (await PowerLog.testNote(5)))
            out += BackupManager.shared.testRetry()
            report(out)
        }
    }

    /// 場景 petlayers：同一張很滿的白板，遠的方塊藏起來前後，畫面系統花的力氣差多少（輪流各三次）
    static func layers(_ library: LibraryModel) {
        Task { @MainActor in
            var out = [await PetSelfTest.oneGhost()]
            let board = makeBoard(library, texts: 822)
            await open(library, board)
            guard let v = view, let pv = v.pageViews.values.first else { return report(out + ["白板沒有打開：不對"]) }
            v.selfTestZoom(percent: 0.6)
            await wait(12)
            for hide in [false, true] {
                NotePageView.hideFar = hide
                v.selfTestRefreshFar()
                await wait(1)
                let n = ScreenServer.layers(pv.layer)
                out.append("\(hide ? "藏起來" : "以前")：這一頁的圖層 \(n.all) 個，畫面系統每一格要走過 \(n.walked) 個")
            }
            let work: [(String, @MainActor () async -> Void)] = [
                ("停著", { await wait(5) }),
                ("寵物在動", {
                    PetCenter.shared.host?.pet.play(.wave, times: 9)
                    await wait(5)
                }),
                ("捲動 4 秒", { await scroll(2, 14); await scroll(2, -14) }),
                ("縮放 2 次", { await v.selfTestPinch(0.7); await wait(0.5); await v.selfTestPinch(1 / 0.7); await wait(0.5) })
            ]
            for (name, run) in work {
                var old: [String] = [], new: [String] = []
                for _ in 0 ..< 3 {
                    for hide in [false, true] {
                        NotePageView.hideFar = hide
                        v.selfTestRefreshFar()
                        await wait(0.8)
                        let mine = PowerMark.now()
                        let server = await ScreenServer.cost(run)
                        let used = PowerMark.now().since(mine)
                        let line = "\(ScreenServer.text(server))＋App \(Int(used.cpu / max(used.at, 0.001) * 1000))"
                        if hide { new.append(line) } else { old.append(line) }
                    }
                }
                out.append("\(name)，每秒毫秒（畫面系統＋App）：以前 \(old.joined(separator: "、"))｜藏起來 \(new.joined(separator: "、"))")
                print(out.last ?? "")
            }
            report(out)
        }
    }

    /// 場景 undospin：寫過、打過字、按過上一步之後，放著不動就要真的閒下來（以前寫過一筆就一直空轉，到這個畫面放掉為止）；
    /// 上一步、重做兩個按鈕每一步都要跟真的一樣；關掉之後，那個畫面要放掉（不然佔著記憶體）
    static func spin(_ library: LibraryModel) {
        Task { @MainActor in
            var out: [String] = []
            func ok(_ b: Bool) -> String { b ? "對" : "不對" }
            @MainActor func check(_ name: String, _ undo: Bool, _ redo: Bool) async {
                guard let v = view else { return out.append("\(name)：沒有打開：不對") }
                await wait(1.2)
                let shown = (v.model.canUndo, v.model.canRedo), asks = v.historyAsks, a = PowerMark.now()
                await wait(2)
                let used = PowerMark.now().since(a), more = v.historyAsks - asks
                let right = shown == (undo, redo) && v.history.canUndo == undo && v.history.canRedo == redo
                out.append("\(name)：上一步\(shown.0 ? "可以" : "不行")、重做\(shown.1 ? "可以" : "不行") \(ok(right))；放 2 秒又問了 \(more) 次 \(ok(more <= 1))，主執行緒忙 \(Int(used.main / max(used.at, 0.001) * 100))%")
                print(out.last ?? "")
            }
            /// 關掉了還留著的畫面（位址印出來，sim.yml 用 leaks 查是誰抓著）
            @MainActor func closed(_ name: String) async {
                library.openNotebook = nil
                await wait(4)
                let left = NotebookView.openViews.allObjects
                for v in left { print("[留著] \(Unmanaged.passUnretained(v).toOpaque()) \(v.model.meta.title)") }
                out.append("\(name)：畫面還留著 \(left.count) 個 \(ok(left.isEmpty))")
                print(out.last ?? "")
            }

            let board = library.addBoard(in: nil, title: "空轉測試白板", width: 20 * 842, height: 20 * 595)
            await open(library, board)
            await wait(4)
            await check("剛打開", false, false)
            view?.selfTestWrite(near: 1)
            await check("寫一筆", true, false)
            view?.performUndo()
            await check("上一步", false, true)
            view?.performRedo()
            await check("重做", true, false)
            view?.performUndo()
            await wait(0.6)
            view?.selfTestWrite(near: 2)
            await check("上一步之後再寫（重做要不見）", true, false)
            await view?.selfTestType("打幾個字看看")
            await check("加方塊、打字、收起來", true, false)
            await closed("關掉白板")

            let book = library.addNotebook(in: nil, title: "空轉測試筆記本")
            await open(library, book)
            await wait(3)
            view?.selfTestWrite(near: 3)
            await check("筆記本寫一筆", true, false)
            view?.clearAllPages()
            await check("清除所有頁面", true, false)
            view?.performUndo()
            await check("清除之後按上一步", false, true)
            view?.receiveRows([PageRow()])
            await check("從外面加一頁進來（紀錄整個清掉）", false, false)
            await closed("關掉筆記本")
            report(out)
        }
    }

    /// 場景 inkrec 用：6000 筆的白板
    static func testBoard(_ library: LibraryModel) -> NotebookMeta { makeBoard(library) }

    /// 場景 inkrec 用：關掉再打開，停著、寫、捲、縮放，主執行緒以外的用掉幾毫秒
    static func inkCost(_ library: LibraryModel, _ board: NotebookMeta) async -> [(String, Int)] {
        library.openNotebook = nil
        await wait(1.5)
        var out: [(String, Int)] = []
        let work: [(String, @MainActor () async -> Void)] = [
            ("打開停 6 秒", {
                await open(library, board)
                view?.selfTestZoom(percent: 0.6)
                await wait(6)
            }),
            ("寫 8 筆", {
                for _ in 0 ..< 8 {
                    turn += 1
                    view?.selfTestWrite(near: turn)
                    await wait(0.3)
                }
                await wait(1.2)
            }),
            ("捲 3 次", { for i in 0 ..< 3 { await scroll(0.6, i % 2 == 0 ? 22 : -22); await wait(0.9) } }),
            ("縮放 2 次", { for f in [0.5, 2] as [CGFloat] { await view?.selfTestPinch(f); await wait(1.3) } })
        ]
        for (name, run) in work {
            let a = PowerMark.now()
            await run()
            let used = PowerMark.now().since(a)
            out.append((name, Int((used.cpu - used.main) * 1000)))
        }
        return out
    }

    /// PencilKit 畫布裡面的圖層：有內容的有幾張、多大（畫布開大一點，它是不是也跟著變大）
    static func layers(_ canvas: PKCanvasView) -> String {
        var rows: [String: Int] = [:]
        var pixels = 0.0
        func walk(_ l: CALayer, _ depth: Int) {
            let metal = l as? CAMetalLayer
            let k = l.contentsScale
            if metal != nil || l.contents != nil {
                let size = metal?.drawableSize ?? CGSize(width: l.bounds.width * k, height: l.bounds.height * k)
                let owner = l.delegate.map { String(describing: type(of: $0)) } ?? String(describing: type(of: l))
                rows["\(owner) \(Int(size.width))×\(Int(size.height))", default: 0] += 1
                pixels += Double(size.width * size.height)
            }
            for s in l.sublayers ?? [] where depth < 14 { walk(s, depth + 1) }
        }
        walk(canvas.layer, 0)
        let screen = canvas.window?.bounds.size ?? CGSize(width: 1, height: 1)
        let one = Double(screen.width * screen.height) * Double(canvas.traitCollection.displayScale * canvas.traitCollection.displayScale)
        return String(format: "畫布 %.0f×%.0f 點（畫面 %.0f×%.0f）；有內容的圖層一共是畫面的 %.2f 倍：", canvas.bounds.width, canvas.bounds.height, screen.width, screen.height, pixels / one)
            + rows.sorted { $0.key < $1.key }.map { "\($0.key) × \($0.value)" }.joined(separator: "、")
    }

    private static func report(_ lines: [String]) {
        print("====== 結果")
        print(lines.joined(separator: "\n"))
        print("[場景結果]")
    }

    private static func open(_ library: LibraryModel, _ board: NotebookMeta) async {
        let t = CACurrentMediaTime()
        library.openNotebook = library.notebook(board.id) ?? board
        for _ in 0 ..< 2000 {
            await wait(0.004)
            if let v = view, v.pageViews.values.contains(where: { $0.window != nil }) { break }
        }
        await Task.yield()
        await wait(0.02)                                       // 再等一格：第一次畫好
        opens.append(Int((CACurrentMediaTime() - t) * 1000))
    }

    private static func scroll(_ seconds: Double, _ speed: CGFloat) async {
        guard let v = view else { return }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            v.selfTestScroll(seconds: seconds, speed: speed) { _ in done.resume() }
        }
        v.selfTestScrollEnded()
    }

    /// 跟真的手寫差不多的筆跡：每筆 28 點，粗細會變
    static func strokes(_ n: Int, in area: CGRect, seed start: UInt64 = 0x1234_5678_9ABC_DEF1) -> [PKStroke] {
        var seed = start
        func r() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((seed >> 33) % 100_000) / 100_000
        }
        let ink = PKInk(.pen, color: .white)
        let base = Date().addingTimeInterval(-Double(n) - 10)
        return (0 ..< n).map { i in
            var p = CGPoint(x: area.minX + r() * area.width, y: area.minY + r() * area.height)
            var a = r() * 6.28
            var points: [PKStrokePoint] = []
            for k in 0 ..< 28 {
                a += (r() - 0.5) * 0.9
                p.x += cos(a) * 1.4
                p.y += sin(a) * 1.4
                let w = 2.4 + r() * 1.2
                points.append(PKStrokePoint(location: p, timeOffset: Double(k) * 0.008, size: CGSize(width: w, height: w),
                                            opacity: 1, force: 0.6 + r() * 0.6, azimuth: 0.5, altitude: 1))
            }
            return PKStroke(ink: ink, path: PKStrokePath(controlPoints: points, creationDate: base.addingTimeInterval(Double(i))))
        }
    }

    /// 300 個方塊（180 個有數學式）、60 張圖、6000 筆：跟使用者的工數、微積分白板差不多滿
    private static func makeBoard(_ library: LibraryModel, texts count: Int = 300) -> NotebookMeta {
        let meta = library.addBoard(in: nil, title: "耗電測試白板", width: 100 * 842, height: 100 * 595)
        var data = Store.loadNotebook(meta.id)
        guard var page = data.rows.first?.pages.first else { return meta }
        let mid = CGPoint(x: page.spec.width / 2, y: page.spec.height / 2)
        var texts: [TextBox] = []
        for i in 0 ..< count {
            var b = TextBox()
            if i % 5 < 2 {
                b.text = "### 第 \(i) 節　拉氏轉換\n- 線性：$\\mathcal{L}\\{af+bg\\}=aF(s)+bG(s)$\n- 平移：$\\mathcal{L}\\{e^{at}f\\}=F(s-a)$\n$$F(s)=\\int_0^\\infty e^{-st}f(t)\\,dt$$"
                b.markdown = true
                b.fontSize = 13
            } else if i % 5 == 2 {
                b.text = "例 \(i)：$y''+3y'+2y=e^{-t}$，兩邊取拉氏轉換得 $(s^2+3s+2)Y=\\frac{1}{s+1}+1$"
                b.fontSize = 18
            } else {
                b.text = "第 \(i) 個重點：先判斷是不是線性、係數是不是常數，再決定要用哪一種方法；記得檢查初值條件。"
                b.fontSize = 18
            }
            b.fixedWidth = 360
            b.width = 360
            b.fillMode = i % 3 == 0 ? 2 : b.fillMode
            b.x = mid.x - 3600 + CGFloat(i % 18) * 410
            b.y = mid.y - 2400 + CGFloat(i / 18) * 290
            texts.append(b)
        }
        page.texts = texts
        var images: [ImageBox] = []
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        for i in 0 ..< 60 {
            let picture = UIGraphicsImageRenderer(size: CGSize(width: 1600, height: 900), format: format).image { c in
                UIColor(hue: CGFloat(i % 12) / 12, saturation: 0.35, brightness: 0.3, alpha: 1).setFill()
                c.fill(CGRect(x: 0, y: 0, width: 1600, height: 900))
                for k in 0 ..< 5 {
                    ("截圖 \(i)：∫ tan⁴x dx = ∫ tan²x sec²x dx − ∫ tan²x dx" as NSString)
                        .draw(at: CGPoint(x: 50, y: 60 + CGFloat(k) * 160), withAttributes: [.font: UIFont.systemFont(ofSize: 50), .foregroundColor: UIColor.white])
                }
            }
            guard let file = Store.saveImage(picture, pageID: page.id) else { continue }
            Store.imageCache[file] = nil
            var b = ImageBox(file: file)
            b.width = 320
            b.height = 180
            b.x = mid.x - 3500 + CGFloat(i % 12) * 600
            b.y = mid.y - 2250 + CGFloat(i / 12) * 900
            images.append(b)
        }
        page.images = images
        data.rows[0].pages[0] = page
        Store.saveNotebook(data, id: meta.id)
        Store.saveDrawing(PKDrawing(strokes: strokes(6000, in: CGRect(x: mid.x - 2000, y: mid.y - 1500, width: 4000, height: 3000))), pageID: page.id)
        Store.finishPendingSaves()
        // 排好的數學式先放假的（模擬器排一百多段要好幾分鐘），大小跟真的差不多
        let wrap = TextBoxView.maxTextWidth(pageWidth: page.spec.width)
        var made: [Bool: (UIImage, Data?)] = [:]
        for b in texts where MathRenderer.needsRender(b) || MathRenderer.containsMath(b.text) {
            let r = MathRenderer.request(for: b, pageWidth: wrap)
            if made[b.isMarkdown] == nil {
                let lines: CGFloat = b.isMarkdown ? 5 : 2
                let size = CGSize(width: 360 * MathRenderer.scaleFactor, height: lines * b.fontSize * 1.8 * MathRenderer.scaleFactor)
                let f = UIGraphicsImageRendererFormat()
                f.scale = UIScreen.main.scale
                f.opaque = false
                let image = UIGraphicsImageRenderer(size: size, format: f).image { c in
                    UIColor.white.withAlphaComponent(0.85).setFill()
                    for k in 0 ..< Int(lines) {
                        c.fill(CGRect(x: 0, y: CGFloat(k) * size.height / lines + 6, width: size.width * (k % 2 == 0 ? 0.9 : 0.6), height: size.height / lines * 0.5))
                    }
                }
                made[b.isMarkdown] = (image, image.pngData())
            }
            if let m = made[b.isMarkdown] { MathRenderer.shared.seedForTest(r, image: m.0, png: m.1) }
        }
        return meta
    }
}
