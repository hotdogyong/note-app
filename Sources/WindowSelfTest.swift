import PencilKit
import SwiftUI
import UIKit

// WindowSelfTest.swift（v12.17.85）：左下角「收起視窗」那顆的動畫。平常使用時什麼都不會做。
// windock：兩個浮著的視窗縮進那顆按鈕、再長出來；wintuck：分屏的那一個。
// 放慢拍幾格看樣子；照真的速度按、連按，看最後的位置、點不點得到、圖對不對。

@MainActor
enum WindowSelfTest {
    private static var lines: [String] = []
    private static func say(_ ok: Bool, _ text: String) { lines.append((ok ? "對：" : "不對：") + text) }
    private static func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    /// 視窗裡的那幾本
    private static var inner: [NotebookView] {
        NotebookView.openViews.allObjects.filter { $0.model.embedded && $0.window != nil }.sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
    }

    /// 一路往外乘：真的看得到多少
    private static func opacity(_ v: UIView) -> Float {
        var o: Float = 1
        var l: CALayer? = v.layer
        while let a = l { o *= a.isHidden ? 0 : a.opacity; l = a.superlayer }
        return o
    }

    private static func rects() -> [CGRect] { inner.map { $0.convert($0.bounds, to: nil) } }

    private static func near(_ a: [CGRect], _ b: [CGRect]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs($0.minX - $1.minX) < 1 && abs($0.minY - $1.minY) < 1 && abs($0.width - $1.width) < 1 && abs($0.height - $1.height) < 1 }
    }

    /// 點在那個視窗中間，會點到誰
    private static func touches(_ v: NotebookView, at r: CGRect) -> Bool {
        guard let hit = v.window?.hitTest(CGPoint(x: r.midX, y: r.midY), with: nil) else { return false }
        return hit === v || hit.isDescendant(of: v)
    }

    /// 場景 winflag（使用者：話說 flag 不見了）：全螢幕、分屏、幾種寬度的視窗各開一次，拍上面那一排；全螢幕時真的插旗子、跳回來
    static func flags(_ library: LibraryModel) {
        Task { @MainActor in
            let board = library.addBoard(in: nil, title: "視窗的旗子", width: 100 * 842, height: 100 * 595)
            let meta = book(library, board, pages: 44)
            var shots: [(String, UIImage)] = []
            var text = ""
            for (name, width) in [("全螢幕", 0), ("分屏", 1), ("寬 640", 640), ("寬 540", 540), ("寬 460", 460), ("寬 380", 380)] as [(String, CGFloat)] {
                library.openNotebook = nil
                await wait(0.8)
                SelfTest.windowMode = width == 0 ? .full : (width == 1 ? .split : .float)
                SelfTest.windowFrame = width > 1 ? CGRect(x: 40, y: 160, width: width, height: 460) : nil
                library.openNotebook = library.notebook(board.id) ?? board
                await wait(2.5)
                NotebookView.openViews.allObjects.first { !$0.model.embedded && $0.window != nil }?.model.openCard(meta.id)
                await wait(3)
                guard let v = inner.first, let window = v.window else { text += "不對：\(name)沒有打開\n"; continue }
                if width == 0 {
                    text += await withCheckedContinuation { go in v.selfTestPlaceMarks { go.resume(returning: $0) } } + "\n"
                    await wait(0.5)
                }
                let r = v.convert(v.bounds, to: nil)
                let area = CGRect(x: r.minX, y: max(0, r.minY - 66), width: r.width, height: 130)
                shots.append(("\(name)（\(Int(r.width)) 點）", UIGraphicsImageRenderer(size: area.size).image { _ in
                    window.drawHierarchy(in: CGRect(x: -area.minX, y: -area.minY, width: window.bounds.width, height: window.bounds.height), afterScreenUpdates: false)
                }))
            }
            guard let window = inner.first?.window else { return print("[場景結果]") }
            var y: CGFloat = 200
            for (name, image) in shots {
                let label = UILabel(frame: CGRect(x: 0, y: y, width: window.bounds.width, height: 20))
                label.text = name
                label.font = .systemFont(ofSize: 13, weight: .semibold)
                label.textColor = .black
                label.backgroundColor = .systemYellow
                let v = UIImageView(image: image)
                v.frame = CGRect(x: 0, y: y + 20, width: image.size.width, height: image.size.height)
                window.addSubview(label)
                window.addSubview(v)
                y += 20 + image.size.height + 6
            }
            SelfTest.show(text.trimmingCharacters(in: .newlines))
        }
    }

    static func book(_ library: LibraryModel, _ board: NotebookMeta, pages: Int = 2) -> NotebookMeta {
        var data = NotebookData(rows: (0 ..< pages).map { _ in PageRow() })
        var head = TextBox()
        head.text = "電磁學 第三章"
        head.fontSize = 40
        head.x = 60
        head.y = 70
        head.fixedWidth = 460
        data.rows[0].pages[0].texts = [head]
        let made = library.addNotebook(in: board.folderID, title: "電磁學 第三章", data: data)
        _ = Store.loadNotebook(made.id)
        Store.saveDrawing(PKDrawing(strokes: BoardTileCheck.makeStrokes(count: 260, markers: 0, origin: CGPoint(x: 60, y: 200), spread: CGSize(width: 440, height: 520), seed: 5)),
                          pageID: data.rows[0].pages[0].id)
        library.setBoardHome(made.id, board: board.id)
        return library.notebook(made.id) ?? made
    }

    /// 真的用手指點（v12.19.0，使用者：收起視窗按完停太久）：手指放開到按鈕收到，等了幾毫秒。前面照以前那樣，後面是現在。
    /// 以前的測試直接叫按鈕要做的事，沒發現「點兩下新增方塊」讓每一顆都慢半拍
    private static func touch(_ view: NotebookView, _ window: UIWindow) async {
        func delay(_ b: UIButton) async -> Int? {
            var at: CFTimeInterval?
            let mark = UIAction { _ in at = CACurrentMediaTime() }
            b.addAction(mark, for: .touchUpInside)
            defer { b.removeAction(mark, for: .touchUpInside) }
            guard await FakePencil.finger([(b.convert(CGPoint(x: b.bounds.midX, y: b.bounds.midY), to: nil), 0)], in: window) else { return nil }
            let up = CACurrentMediaTime()
            await wait(1)
            return at.map { max(0, Int(($0 - up) * 1000)) }
        }
        func button(_ p: CGPoint) -> UIButton? {
            var v = window.hitTest(p, with: nil)
            while let x = v { if let b = x as? UIButton { return b }; v = x.superview }
            return nil
        }
        func all(_ v: UIView) -> [UIButton] { v.subviews.flatMap { ($0 as? UIButton).map { [$0] } ?? all($0) } }

        let p = view.windowsTuckPoint
        var found: [(String, UIButton)] = []
        for (name, dx) in [("收起視窗", CGFloat(0)), ("百分比", 66), ("鎖頭", 134)] { if let b = button(CGPoint(x: p.x + dx, y: p.y)) { found.append((name, b)) } }
        say(Set(found.map { ObjectIdentifier($0.1) }).count == 3, "找得到左下角三顆")
        func texts() -> Int { view.model.notebook.rows.first?.pages.first?.texts?.count ?? 0 }
        let before = texts()
        for (name, b) in found {
            var took: [[Int]] = [[], []]
            for (k, old) in [true, false, true, false].enumerated() {
                NotebookView.buttonsWait = old
                took[k % 2].append(await delay(b) ?? 9999)
            }
            NotebookView.buttonsWait = false
            say(took[1].allSatisfy { $0 < 60 }, "\(name)：手指放開到按鈕收到，以前 \(took[0].map(String.init).joined(separator: "、")) → 現在 \(took[1].map(String.init).joined(separator: "、")) 毫秒")
        }
        // 很快按兩次：不可以在按鈕底下多一個方塊
        if let b = found.first?.1 {
            let c = b.convert(CGPoint(x: b.bounds.midX, y: b.bounds.midY), to: nil)
            for _ in 0 ..< 2 { _ = await FakePencil.finger([(c, 0)], in: window, holding: 0.03); await wait(0.06) }
            await wait(1.2)
            say(texts() == before && !view.boardWindowsTucked && inner.allSatisfy { opacity($0) > 0.99 }, "很快按兩次：收起又回來，沒有多出方塊")
        }
        // 套索選取框的工具列
        view.onToggleWindows?()
        await wait(1)
        if let pv = view.pageViews.values.first, let seen = view.boardVisibleRect() {
            let s = pv.bounds.width / max(pv.page.spec.width, 1)
            let pts = (0 ... 20).map { (i: Int) -> PKStrokePoint in
                let t = CGFloat(i)
                let x: CGFloat = seen.minX + (300 + t * 6) / s
                let y: CGFloat = seen.minY + (360 + sin(t) * 20) / s
                return PKStrokePoint(location: CGPoint(x: x, y: y), timeOffset: Double(i) * 0.01, size: CGSize(width: 4, height: 4),
                                     opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
            }
            pv.replaceSilently(pv.canvas.drawing.withStrokes([PKStroke(ink: PKInk(.pen, color: .systemRed), path: PKStrokePath(controlPoints: pts, creationDate: Date()))]), updateBaseline: true)
            var took: [Int] = []
            for old in [true, false] {
                NotebookView.buttonsWait = old
                view.showSelection(on: pv, indices: [0])
                await wait(0.6)
                let tool = view.shapeEditor.map(all)?.first { b in
                    b.allTargets.contains { b.actions(forTarget: $0, forControlEvent: .touchUpInside)?.contains("copyTapped") == true }
                        && button(b.convert(CGPoint(x: b.bounds.midX, y: b.bounds.midY), to: nil)) === b
                }
                var ms = 9999
                if let tool { ms = await delay(tool) ?? 9999 }
                took.append(ms)
                view.dismissShapeEditor()
                await wait(0.3)
            }
            NotebookView.buttonsWait = false
            say(took[1] < 60, "套索工具列的「拷貝」：以前 \(took[0]) → 現在 \(took[1]) 毫秒")
            pv.replaceSilently(pv.canvas.drawing.withStrokes([]), updateBaseline: true)
            view.clearHistory()
        }
        view.onToggleWindows?()
        await wait(1.2)
    }

    static func run(_ view: NotebookView, _ library: LibraryModel, _ first: NotebookMeta, split: Bool) async {
        guard let window = view.window else { return }
        lines = []
        var strips: [(String, [UIImage])] = []
        let w = window.bounds.width
        func shoot(_ times: [Double], crop: CGRect? = nil, width: CGFloat, each: () -> Void = {}) async -> [UIImage] {
            let start = CACurrentMediaTime()
            var out: [UIImage] = []
            for t in times {
                let left = start + t * WindowTuck.slow - CACurrentMediaTime()
                if left > 0 { await wait(left) }
                let area = crop ?? window.bounds
                let k = width / area.width
                out.append(UIGraphicsImageRenderer(size: CGSize(width: width, height: area.height * k)).image { _ in
                    window.drawHierarchy(in: CGRect(x: -area.minX * k, y: -area.minY * k, width: window.bounds.width * k, height: window.bounds.height * k), afterScreenUpdates: false)
                })
                each()
            }
            return out
        }
        let corner = CGRect(x: 0, y: window.bounds.height - 110, width: 300, height: 110)

        // 第一個視窗打開：左下角那一排多一顆，要慢慢變長
        WindowTuck.slow = 10
        SelfTest.windowFrame = split ? nil : CGRect(x: 40, y: 90, width: 450, height: 470)
        view.model.openCard(first.id)
        strips.append(("第一個視窗打開：左下角那一排多一顆", await shoot([0.02, 0.08, 0.16, 0.3, 0.5], crop: corner, width: 150)))
        WindowTuck.slow = 1
        if !split {
            SelfTest.windowFrame = CGRect(x: w - 490, y: 420, width: 460, height: 560)
            view.model.openCard(book(library, view.model.meta).id)
        }
        await wait(4)
        let base = rects()
        say(base.count == (split ? 1 : 2) && view.boardWindowCount == base.count, "開著 \(base.count) 個視窗")
        let clear = inner.first?.pageViews.values.first?.screenPixelFactor() ?? 0
        let bar = SplitPad.width                              // 白板自己的工具列多寬：分屏時只有右半邊，視窗收起來就整個寬（v12.17.86）
        if split { say(bar > 100 && bar < w * 0.7, "分屏的時候工具列在右半邊（寬 \(Int(bar))）") }

        /// 照真的速度按一下，看有沒有頓、停下來之後對不對
        func press(_ name: String, shown: Bool) async {
            let meter = FrameMeter()
            let a = PowerMark.now()
            view.onToggleWindows?()
            await wait(0.65)
            let used = PowerMark.now().since(a)
            let gaps = meter.stop()
            await wait(0.6)
            let now = rects()
            let see = inner.map { opacity($0) }
            let hits = zip(inner, base).filter { touches($0, at: $1) }.count
            say(near(now, base), "\(name)之後，視窗的位置、大小跟本來一樣")
            say(shown ? see.allSatisfy { $0 > 0.99 } : see.allSatisfy { $0 < 0.01 }, "\(name)之後\(shown ? "看得到" : "看不到")")
            say(hits == (shown ? base.count : 0), "\(name)之後\(shown ? "點得到視窗" : "點到的是白板")（\(hits)）")
            say(view.boardWindowsTucked != shown, "\(name)之後按鈕的圖")
            if split { say(abs(SplitPad.width - (shown ? bar : w)) < 40, "\(name)之後工具列寬 \(Int(SplitPad.width))（應該 \(Int(shown ? bar : w))）") }
            say(abs((inner.first?.pageViews.values.first?.screenPixelFactor() ?? 0) - clear) < 0.01, "\(name)之後圖片照一樣的清楚度算")
            lines.append("　　\(name)：\(gaps.count) 格，最久 \(gaps.max() ?? 0) ms；主執行緒 \(Int(used.main * 1000)) ms")
        }
        if !split { await touch(view, window) }
        await press("收起", shown: false)
        await press("拿出來", shown: true)
        await press("再收起", shown: false)
        await press("再拿出來", shown: true)

        // 還在縮就又按：要回得來；連按三下：最後是收著的
        view.onToggleWindows?()
        await wait(0.1)
        view.onToggleWindows?()
        await wait(1.4)
        say(near(rects(), base) && inner.allSatisfy { opacity($0) > 0.99 } && !view.boardWindowsTucked, "縮到一半又按：回到原本的樣子")
        for _ in 0 ..< 3 { view.onToggleWindows?(); await wait(0.07) }
        await wait(1.4)
        say(inner.allSatisfy { opacity($0) < 0.01 } && view.boardWindowsTucked && near(rects(), base), "很快連按三下：收著")
        view.onToggleWindows?()
        await wait(1.4)
        say(inner.allSatisfy { opacity($0) > 0.99 } && !view.boardWindowsTucked && near(rects(), base), "再按：都回來")

        // 放慢拍。飛的路上，大小走到幾成、位置就要在「原本的地方 → 那顆按鈕」直線上的幾成
        // （一開始只看停下來之後對不對，沒發現位置是一下子跳過去的）
        var off: CGFloat = 0
        var went: [Int] = []
        var goal = view.windowsTuckPoint
        func track() {
            for (v, r) in zip(inner, base) {
                let l = v.layer.presentation() ?? v.layer
                let now = l.convert(l.bounds, to: window.layer.presentation() ?? window.layer)
                let s = (1 - now.width / r.width) / (1 - 40 / r.width)
                off = max(off, hypot(now.midX - r.midX - (goal.x - r.midX) * s, now.midY - r.midY - (goal.y - r.midY) * s))
                went.append(Int((s * 100).rounded()))
            }
        }
        func judge(_ name: String) {
            say(off < 14 && went.contains { $0 > 8 && $0 < 92 }, "\(name)的路上一直在往按鈕的直線上，最多偏 \(Int(off)) 點（走到 \(went.map(String.init).joined(separator: "、"))%）")
            off = 0
            went = []
        }
        WindowTuck.slow = 10
        view.onToggleWindows?()
        strips.append(("收起（放慢 10 倍；0.04、0.1、0.16、0.22、0.28、0.4 秒）", await shoot([0.04, 0.1, 0.16, 0.22, 0.28, 0.4], width: 128, each: track)))
        judge("收起")
        await wait(3)
        goal = view.windowsTuckPoint
        view.onToggleWindows?()
        strips.append(("拿出來（0.04、0.08、0.13、0.2、0.3、0.5 秒）", await shoot([0.04, 0.08, 0.13, 0.2, 0.3, 0.5], width: 128, each: track)))
        judge("拿出來")
        await wait(5)
        if split {
            // 工具列也要慢慢變寬、變窄，不可以一下子跳過去
            let top = CGRect(x: 0, y: 0, width: w, height: 90)
            var wide: [Int] = []
            func gradual(_ name: String) {
                say(wide.filter { CGFloat($0) > bar + 20 && CGFloat($0) < w - 20 }.count >= 3, "\(name)的路上工具列慢慢變（寬 \(wide.map(String.init).joined(separator: "、"))）")
                wide = []
            }
            view.onToggleWindows?()
            strips.append(("分屏收起來：上面的工具列回到左邊（0.05、0.09、0.13、0.17、0.22、0.4 秒）",
                           await shoot([0.05, 0.09, 0.13, 0.17, 0.22, 0.4], crop: top, width: 128, each: { wide.append(Int(SplitPad.width)) })))
            gradual("收起")
            await wait(3)
            view.onToggleWindows?()
            strips.append(("拿出來：讓回右半邊（0.05、0.09、0.13、0.17、0.22、0.5 秒）",
                           await shoot([0.05, 0.09, 0.13, 0.17, 0.22, 0.5], crop: top, width: 128, each: { wide.append(Int(SplitPad.width)) })))
            gradual("拿出來")
            await wait(4)
        }
        // 最後一個關掉：那一排變短
        let count = view.boardWindowCount
        view.boardWindowCount = 0
        strips.append(("最後一個關掉：那一排變短", await shoot([0.02, 0.08, 0.16, 0.3, 0.5], crop: corner, width: 150)))
        view.boardWindowCount = count
        WindowTuck.slow = 1

        var y: CGFloat = 250
        for (title, shots) in strips {
            let label = UILabel(frame: CGRect(x: 16, y: y, width: w - 32, height: 20))
            label.text = title
            label.font = .systemFont(ofSize: 13, weight: .semibold)
            label.textColor = .black
            label.backgroundColor = .systemYellow
            window.addSubview(label)
            y += 22
            var x: CGFloat = 16
            for image in shots {
                let v = UIImageView(image: image)
                v.frame = CGRect(x: x, y: y, width: image.size.width, height: image.size.height)
                v.layer.borderWidth = 1
                v.layer.borderColor = UIColor.systemOrange.cgColor
                window.addSubview(v)
                x += image.size.width + 6
            }
            y += (shots.first?.size.height ?? 0) + 10
        }
        Task { await close(library) }                       // 這裡還抓著白板的畫面，放開了才看得準
    }

    /// 開過視窗的白板關掉：白板、視窗裡那幾本的畫面都要放掉（不然一直佔著記憶體）
    private static func close(_ library: LibraryModel) async {
        await wait(0.3)
        library.openNotebook = nil
        await wait(4)
        let left = NotebookView.openViews.allObjects.map { $0.model.meta.title }
        say(left.isEmpty, "關掉白板之後畫面都放掉了" + (left.isEmpty ? "" : "（還留著：\(left.joined(separator: "、"))）"))
        // 畫面上只寫不對的：整段印出來就好，不然會把下面放慢的那幾排蓋住
        print(lines.joined(separator: "\n"))
        let bad = lines.filter { $0.hasPrefix("不對") }
        SelfTest.show(bad.isEmpty ? "\(lines.filter { $0.hasPrefix("對") }.count) 項全部都對" : bad.joined(separator: "\n"))
    }
}

/// 每一格隔多久（毫秒）
@MainActor
private final class FrameMeter: NSObject {
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var gaps: [Int] = []

    override init() {
        super.init()
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func tick(_ l: CADisplayLink) {
        if last > 0 { gaps.append(Int(((l.timestamp - last) * 1000).rounded())) }
        last = l.timestamp
    }

    func stop() -> [Int] {
        link?.invalidate()
        link = nil
        return gaps
    }
}
