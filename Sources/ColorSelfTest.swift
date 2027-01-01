import PencilKit
import SwiftUI
import UIKit

// ColorSelfTest.swift（v12.17.87）：套索之後換顏色、文字方塊的顏色。平常使用時什麼都不會做。
//   lassocolor：手寫、螢光筆、兩個文字方塊（一個有數學式）一起圈起來，假的手指按顏色鈕，再按色格、自訂顏色；上一步、重做；
//   只圈圖片、文字方塊自己的顏色鈕、正在打字的時候換；最後看套索、圖片的工具列有沒有壓在筆盒底下（停四邊）。截圖停在面板開著

@MainActor
enum ColorSelfTest {
    private static var lines: [String] = []
    private static func say(_ ok: Bool, _ text: String) {
        lines.append((ok ? "對：" : "不對：") + text)
        print(lines.last ?? "")
    }
    private static func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    private static func tap(_ p: CGPoint, _ window: UIWindow) async {
        _ = await FakePencil.finger([(p, 0)], in: window)
        await wait(0.8)
    }
    private static func middle(_ v: UIView) -> CGPoint { v.convert(CGPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil) }
    private static func panel(_ window: UIWindow) -> UIViewController? { window.rootViewController?.presentedViewController }

    /// 平常的色格第幾個在螢幕的哪裡。從面板下緣往上算：留白 16、自訂顏色那一排約 34、間距 12，再來是三排色格（一格 32、間距 10）
    private static func cell(_ i: Int, _ vc: UIViewController) -> CGPoint {
        let r = vc.view.convert(vc.view.safeAreaLayoutGuide.layoutFrame, to: nil)
        return CGPoint(x: r.minX + 32 + CGFloat(i % 6) * 42, y: r.maxY - 62 - 16 - CGFloat(2 - i / 6) * 42)
    }

    private static func find<T: UIView>(_ type: T.Type, in v: UIView) -> T? {
        if let x = v as? T { return x }
        for s in v.subviews { if let x = find(type, in: s) { return x } }
        return nil
    }

    private static func rgba(_ c: UIColor) -> [Int] {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        return [r, g, b, a].map { Int(($0 * 100).rounded()) }
    }
    private static func near(_ a: [Int], _ b: [Int]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= 2 } }

    private static func line(_ a: CGPoint, _ b: CGPoint, _ ink: PKInk, _ w: CGFloat) -> PKStroke {
        let pts = (0 ... 30).map { i -> PKStrokePoint in
            let t = CGFloat(i) / 30
            return PKStrokePoint(location: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t + sin(t * 18) * 9), timeOffset: TimeInterval(i) * 0.01,
                                 size: CGSize(width: w, height: w), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: ink, path: PKStrokePath(controlPoints: pts, creationDate: Date()))
    }

    static func run(_ library: LibraryModel) {
        Task { @MainActor in
            let meta = library.addBoard(in: nil, title: "套索換顏色", width: 20 * 842, height: 20 * 595)
            library.openNotebook = library.notebook(meta.id) ?? meta
            await wait(4)
            guard let v = NotebookView.openViews.allObjects.first(where: { $0.window != nil && $0.model.meta.id == meta.id }), let window = v.window,
                  let page = v.model.notebook.rows.first?.pages.first, let pv = v.pageViews[page.id], let seen = v.boardVisibleRect() else {
                return SelfTest.show("不對：白板沒有打開")
            }
            let pens = PenBoxModel.shared
            pens.minimized = false
            pens.dock = .trailing
            pens.setInkTray(false)
            pens.select(.lasso)
            await steps(v, window, pv, page.id, seen, pens)
        }
    }

    private static func steps(_ v: NotebookView, _ window: UIWindow, _ pv: NotePageView, _ page: UUID, _ home: CGRect, _ pens: PenBoxModel) async {
        var seen = home
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: seen.minX + x / s, y: seen.minY + y / s) }        // 畫面上的位置 → 頁面
        func lasso(_ r: CGRect) { v.selfTestLasso(r); v.layoutIfNeeded() }

        // 內容：兩個文字方塊、紅筆、黃螢光筆（半透明）、白筆；藍筆在圈外；兩張圖
        var plain = TextBox(), math = TextBox()
        plain.text = "靜電學"
        math.text = "能量 $E=\\frac{1}{2}mv^2$"
        for (i, y) in [(0, 330.0), (1, 385.0)] {
            let p = at(90, y)
            if i == 0 { (plain.x, plain.y, plain.fontSize, plain.rgba) = (p.x, p.y, 26, [1, 1, 1, 1]) }
            else { (math.x, math.y, math.fontSize, math.rgba) = (p.x, p.y, 22, [1, 1, 1, 1]) }
        }
        v.model.setTexts([plain, math], pageID: page)
        pv.syncTexts([plain, math])
        var d = pv.canvas.drawing
        d.strokes = [line(at(90, 480), at(330, 480), PKInk(.pen, color: UIColor(red: 1, green: 0.42, blue: 0.42, alpha: 1)), 4 / s),
                     line(at(90, 520), at(330, 520), PKInk(.marker, color: UIColor(red: 1, green: 0.85, blue: 0.2, alpha: 0.5)), 18 / s),
                     line(at(90, 565), at(330, 565), PKInk(.pen, color: .white), 4 / s),
                     line(at(90, 690), at(330, 690), PKInk(.pen, color: UIColor(red: 0.45, green: 0.72, blue: 1, alpha: 1)), 4 / s)]
        pv.replaceSilently(d, updateBaseline: true)
        await wait(3)
        func inks() -> [[Int]] { pv.canvas.drawing.strokes.map { rgba($0.ink.color) } }
        func words() -> [[Int]] { v.model.texts(of: page).map { $0.rgba.map { Int(($0 * 100).rounded()) } } }
        let firstInks = inks(), firstWords = words()
        let alphas = firstInks.map { $0[3] }
        /// 白板有沒有自己移動（什麼都沒捲，左上角應該一直一樣）
        func still(_ what: String) {
            guard let r = v.boardVisibleRect() else { return }
            if hypot(r.minX - seen.minX, r.minY - seen.minY) > 1 {
                say(false, "\(what)：白板自己移動了（\(Int(r.minX - seen.minX)),\(Int(r.minY - seen.minY))）")
                seen = r
            }
        }
        /// 按色格（假的手指碰不到彈出面板裡的東西，看 FakePencil.activate）
        func press(_ i: Int, _ vc: UIViewController) async {
            if FakePencil.activate(cell(i, vc), in: vc.view) == nil {
                await wait(0.6)                              // 第一次問的時候，SwiftUI 才開始準備
                if FakePencil.activate(cell(i, vc), in: vc.view) == nil { print("　　第 \(i) 格 \(cell(i, vc)) 找不到按鈕（看了 \(FakePencil.axSeen) 個）") }
            }
            await wait(0.6)
        }
        /// 圈到的三筆、兩個方塊都是這個顏色（透明度照舊），圈外那筆沒變
        func all(_ c: [Double]) -> Bool {
            let want = c.map { Int(($0 * 100).rounded()) }, now = inks()
            return now.count == 4 && (0 ..< 3).allSatisfy { near(now[$0], want + [alphas[$0]]) } && near(now[3], firstInks[3])
                && words().allSatisfy { near($0, want + [100]) }
        }

        // 1. 套索 → 按顏色鈕
        let ring = CGRect(x: 60, y: 300, width: 420, height: 300)
        lasso(ring)
        await wait(0.4)
        guard let editor = v.shapeEditor, let button = editor.colorSwatch else { return SelfTest.show("不對：套索沒有選到東西，或沒有顏色鈕") }
        say(editor.indices == [0, 1, 2], "套索圈到三筆（\(editor.indices)）")
        await tap(middle(button), window)
        guard let vc = panel(window) else { return SelfTest.show("不對：按顏色鈕沒有打開面板（碰到 \(FakePencil.touched)）") }
        let frame = vc.view.convert(vc.view.bounds, to: nil)
        say(vc.modalPresentationStyle == .popover && window.bounds.contains(frame) && frame.width >= ColorPanel.width, "按顏色鈕：跳出面板 \(Int(frame.width))×\(Int(frame.height))")

        // 2. 點色格：馬上換、面板留著
        let swatches = PenSettingsView.swatches
        await press(4, vc)
        say(all(swatches[4]), "點橘色：三筆、兩個方塊都換，螢光筆還是半透明，圈外的沒變（\(inks())、\(words())）")
        await press(12, vc)
        still("點色格")
        say(all(swatches[12]) && panel(window) === vc, "再點 3F53D9：又換一次，面板還開著")
        say(v.shapeEditor === editor, "選取框也還在")
        await press(12, vc)                                  // 同一個顏色再點一次：不要多一步上一步

        // 3. 自訂顏色：一直拖的時候不要每一格都登記，停下來才算
        let mine = [0.2, 0.9, 0.6]
        if let well = find(UIColorWell.self, in: vc.view) {
            for c in [[0.9, 0.1, 0.1], [0.5, 0.5, 0.3], mine] {
                well.selectedColor = PenPreset.color(c)
                well.sendActions(for: .valueChanged)
                await wait(0.05)
            }
            say(all(swatches[12]), "自訂顏色還在拖：先不換")
            await wait(0.6)
            say(all(mine), "停下來：換成最後那個（\(inks()[0])）")
        } else { say(false, "找不到自訂顏色那一顆") }
        let shot1 = shot(window, window.bounds, 0.3)

        // 4. 收起面板；上一步三次回到原本，選取框跟著；重做
        await tap(CGPoint(x: 60, y: window.bounds.height - 200), window)
        var slow = 0.0                                    // 雲端機器忙的時候，面板收起來的動畫會慢一點
        while panel(window) != nil, slow < 2 { await wait(0.1); slow += 0.1 }
        say(panel(window) == nil && v.shapeEditor === editor, "點旁邊：面板收起來（多等 \(Int((slow * 1000).rounded())) 毫秒）\(panel(window) == nil ? "" : "——沒有收")，選取框\(v.shapeEditor === editor ? "還在" : "不見了")")
        still("收起面板")
        v.history.undo()
        await wait(0.5)
        still("上一步")
        say(all(swatches[12]), "上一步：回到 3F53D9（筆跡、方塊一起）")
        say(v.shapeEditor?.indices == [0, 1, 2], "上一步之後選取框叫回來了（\(v.shapeEditor?.indices ?? [])）")
        v.history.undo()
        await wait(0.3)
        say(all(swatches[4]), "再上一步：回到橘色")
        v.history.undo()
        await wait(0.3)
        say(inks() == firstInks && words() == firstWords, "再上一步：全部回到原本的顏色")
        v.history.redo()
        await wait(0.3)
        say(all(swatches[4]), "重做：橘色")
        v.history.undo()
        await wait(0.3)
        say(inks() == firstInks && words() == firstWords, "再上一步：還是原本的顏色")
        v.dismissShapeEditor()
        still("上一步、重做")

        // 5. 只圈文字方塊：也有顏色鈕、真的會換（以前按了沒反應）
        lasso(CGRect(x: 60, y: 310, width: 420, height: 125))
        await wait(0.3)
        if let e = v.shapeEditor, let b = e.colorSwatch {
            await tap(middle(b), window)
            if let p = panel(window) { await press(5, p) }
            say(words().allSatisfy { near($0, swatches[5].map { Int(($0 * 100).rounded()) } + [100]) } && inks() == firstInks, "只圈兩個文字方塊：換成黃色，筆跡沒動（\(words())）")
            await tap(CGPoint(x: 60, y: window.bounds.height - 200), window)
        } else { say(false, "只圈文字方塊：沒有選取框或顏色鈕") }
        v.dismissShapeEditor()
        still("只圈文字方塊")

        let row = pv.superview as? UIScrollView
        // 6. 文字方塊自己的顏色鈕；正在打字的時候換，游標不可以不見
        for edit in [false, true] {
            if edit, let tv = pv.textViews[plain.id] { v.singleTap(at: tv.convert(CGPoint(x: tv.bounds.midX, y: tv.bounds.midY), to: v)) }     // 選取之後再點一下＝打字
            else { v.selfTestActivate(plain.id, edit: false) }
            await wait(edit ? 1.5 : 0.5)
            still(edit ? "開始打字" : "選取方塊")
            await tap(middle(v.selfTestTextBar.colorButton), window)
            guard let p = panel(window) else { say(false, "\(edit ? "打字中" : "選取中")按文字的顏色鈕：沒有打開面板"); continue }
            let i = edit ? 8 : 3
            await press(i, p)
            let want = swatches[i].map { Int(($0 * 100).rounded()) } + [100]
            say(near(words()[0], want) && !near(words()[1], want), "\(edit ? "打字中" : "選取中")換這個方塊的顏色：\(words()[0])，另一個沒動")
            if edit { say(pv.textViews[plain.id]?.textView.isFirstResponder == true, "打字中換顏色：游標還在") }
            await tap(CGPoint(x: 60, y: window.bounds.height - 200), window)
            var slow = 0.0
            while panel(window) != nil, slow < 3 { await wait(0.1); slow += 0.1 }
            say(panel(window) == nil, "\(edit ? "打字中" : "選取中")點旁邊：面板收起來（多等 \(Int((slow * 1000).rounded())) 毫秒，碰到 \(FakePencil.touched)）")
            still(edit ? "打字中換完顏色" : "選取中換完顏色")
        }
        let shot2 = shot(window, window.bounds, 0.3)
        // 打字打到畫面右邊外面：白板要跟著游標走
        if let row, let tv = pv.textViews[plain.id]?.textView, tv.isFirstResponder {
            let before = row.contentOffset
            func caret() -> CGFloat { tv.selectedTextRange.map { tv.convert(tv.caretRect(for: $0.end), to: nil).midX } ?? -1 }
            row.contentOffset.x -= window.bounds.width - 90 - 220
            await wait(0.5)
            tv.selectedTextRange = tv.textRange(from: tv.endOfDocument, to: tv.endOfDocument)
            let from = caret()
            var out: CGFloat = 0
            for c in "一直往右打字的時候游標要看得到不可以跑出去" {
                tv.insertText(String(c))
                await wait(0.06)
                out = max(out, caret())
            }
            say(from > 0 && from < window.bounds.width && out <= window.bounds.width + 2 && row.contentOffset.x > before.x - (window.bounds.width - 310) + 50,
                "一直往右打字：游標從 \(Int(from)) 開始，最遠到 \(Int(out))（畫面寬 \(Int(window.bounds.width))），白板跟著捲了 \(Int(row.contentOffset.x - before.x + window.bounds.width - 310))")
            for _ in 0 ..< 21 { tv.deleteBackward() }
            row.contentOffset = before
            await wait(0.3)
        } else { say(false, "往右打字：不是在打字的狀態") }
        v.selfTestActivate(plain.id, edit: false)
        v.dismissShapeEditor()

        // 7. 工具列不要壓在筆盒底下、不要跑到畫面外面
        var shots: [UIImage] = []
        let w = window.bounds.width, h = window.bounds.height
        let places: [(PenDock, CGPoint)] = [(.trailing, CGPoint(x: w - 120, y: 560)), (.leading, CGPoint(x: 40, y: 560)), (.bottom, CGPoint(x: w / 2, y: h - 230)), (.top, CGPoint(x: w / 2, y: 230))]
        guard let file = Store.saveImage(UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300)).image { c in
            UIColor.systemTeal.setFill()
            c.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        }, pageID: page) else { return SelfTest.show("不對：圖存不了") }
        for (dock, p) in places {
            pens.dock = dock
            var d = pv.canvas.drawing
            d.strokes = [line(at(p.x - 20, p.y), at(p.x + 20, p.y), PKInk(.pen, color: .white), 4 / s)]
            pv.replaceSilently(d, updateBaseline: true)
            await wait(1)
            let cover = pens.boxCover.rect
            lasso(CGRect(x: p.x - 40, y: p.y - 30, width: 80, height: 60))
            await wait(0.4)
            if let bar = v.shapeEditor?.testBar {
                say(window.bounds.contains(bar) && !bar.intersects(cover), "停在 \(dock.rawValue)、東西在旁邊：套索的工具列 \(Int(bar.minX))…\(Int(bar.maxX))，筆盒 \(Int(cover.minX))…\(Int(cover.maxX))")
            } else { say(false, "停在 \(dock.rawValue)：沒有選取框") }
            v.dismissShapeEditor()
            var image = ImageBox(file: file)
            let c = at(p.x - 40, p.y - 40)
            (image.x, image.y, image.width, image.height) = (c.x, c.y, 80 / s, 60 / s)
            v.model.setImages([image], pageID: page)
            pv.syncImages([image])
            v.selectImage(image, on: pv)
            v.layoutIfNeeded()
            await wait(0.4)
            if let bar = v.selfTestImageBar {
                say(window.bounds.contains(bar) && !bar.intersects(cover), "停在 \(dock.rawValue)、圖片在旁邊：工具列 \(Int(bar.minX))…\(Int(bar.maxX))、上下 \(Int(bar.minY))…\(Int(bar.maxY))")
            } else { say(false, "停在 \(dock.rawValue)：圖片沒有工具列") }
            shots.append(shot(window, window.bounds, 0.2))
            v.endImageSelection()
        }
        // 只圈到圖片：沒有顏色可以換，不放顏色鈕
        pens.dock = .trailing
        var a = ImageBox(file: file), b = ImageBox(file: file)
        let pa = at(120, 640), pb = at(260, 640)
        (a.x, a.y, a.width, a.height) = (pa.x, pa.y, 100 / s, 75 / s)
        (b.x, b.y, b.width, b.height) = (pb.x, pb.y, 100 / s, 75 / s)
        v.model.setImages([a, b], pageID: page)
        pv.syncImages([a, b])
        pv.replaceSilently(PKDrawing(), updateBaseline: true)
        await wait(0.8)
        lasso(CGRect(x: 100, y: 620, width: 290, height: 120))
        await wait(0.3)
        say(v.shapeEditor != nil && v.shapeEditor?.colorSwatch == nil, "只圈到兩張圖：工具列沒有顏色鈕")
        v.dismissShapeEditor()

        // 截圖：放回筆跡，圈起來，面板開著
        v.model.setImages([], pageID: page)
        pv.syncImages([])
        pv.replaceSilently(d, updateBaseline: true)
        await wait(0.5)
        lasso(ring)
        await wait(0.4)
        if let b = v.shapeEditor?.colorSwatch { await tap(middle(b), window) }
        let bad = lines.filter { $0.hasPrefix("不對") }
        SelfTest.show("套索、文字換顏色（v12.17.87）：\(lines.count) 項，不對的 \(bad.count) 項" + bad.map { "\n" + $0 }.joined())
        var x: CGFloat = 8
        for (i, image) in ([shot1, shot2] + shots).enumerated() {
            let v = UIImageView(image: image)
            v.frame = CGRect(origin: CGPoint(x: i < 2 ? w - 78 - CGFloat(2 - i) * (image.size.width + 6) : x, y: i < 2 ? 300 : h - image.size.height - 84), size: image.size)
            v.layer.borderWidth = 1
            v.layer.borderColor = UIColor.systemOrange.cgColor
            window.addSubview(v)
            if i >= 2 { x += image.size.width + 6 }
        }
    }

    private static func shot(_ window: UIWindow, _ area: CGRect, _ k: CGFloat) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: area.width * k, height: area.height * k)).image { _ in
            window.drawHierarchy(in: CGRect(x: -area.minX * k, y: -area.minY * k, width: window.bounds.width * k, height: window.bounds.height * k), afterScreenUpdates: false)
        }
    }
}
