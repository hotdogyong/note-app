import PencilKit
import SwiftUI
import UIKit

// InkTieSelfTest.swift（v12.20.0）：筆跡是誰的（InkTie.swift、InkTieView.swift）、連線的顏色、文字方塊對齊。平常使用時什麼都不會做。內容都是程式做的。
//   inktie：貼（拖）到舊筆跡上再拖、螢光筆、假的 Pencil 寫一筆、橡皮擦、切換鈕、打字變長、上一步、重做、存檔讀回來、以前就有的方塊
//   inktiecopy：套索搬、複製一份、剪貼、收起來再攤回、收進別張白板、搬區塊、切成兩塊、合成一塊
//   inktiephoto：照片（拖、放大、一組、刪掉再上一步、縮小再放回去）
//   inktielook：停在拖到一半（跟著走的亮起來）；inktiebar：停在選取（工具列有「筆跡」）
//   inktiemany：3000、12000 筆，選取、開始拖停多久
//   linkcolor：連線預設藍色、面板換色、設成預設、上一步；停在面板打開
//   textalign：文字方塊拖的時候對齊

@MainActor
enum InkTieSelfTest {
    static let scenes: Set<String> = ["inktie", "inktiecopy", "inktiephoto", "inktielook", "inktiebar", "inktiemany", "linkcolor", "textalign"]
    private typealias S = StashSelfTest

    private static var lines: [String] = []
    private static func say(_ ok: Bool, _ text: String) {
        lines.append((ok ? "對：" : "不對：") + text)
        print(lines.last ?? "")
    }
    private static func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    static func run(_ library: LibraryModel) {
        Task { @MainActor in
            let meta = library.addBoard(in: nil, title: "筆跡是誰的", width: 20 * 842, height: 20 * 595)
            library.openNotebook = library.notebook(meta.id) ?? meta
            await wait(4)
            guard let v = S.view(meta.id), let pv = v.boardPV, let window = v.window, let seen = v.boardVisibleRect() else {
                return SelfTest.show("不對：白板沒有打開\n[場景結果]")
            }
            let pens = PenBoxModel.shared
            pens.minimized = false
            pens.dock = .trailing
            UserDefaults.standard.set(3, forKey: "inkTieTold")
            let t = Table(v: v, pv: pv, window: window, seen: seen, s: pv.bounds.width / max(pv.page.spec.width, 1))
            switch SelfTest.scene {
            case "inktie": await basic(t)
            case "inktiecopy": await copies(t)
            case "inktiephoto": await photos(t)
            case "inktiemany": await many(t)
            case "linkcolor": await colors(t)
            case "textalign": await align(t)
            default: await look(t)
            }
            let bad = lines.filter { $0.hasPrefix("不對") }
            print("====== 結果：\(lines.count) 項，不對的 \(bad.count) 項")
            print(bad.joined(separator: "\n"))
            print(StackGauge.text)
            print("[場景結果]")
        }
    }

    // MARK: 共用

    /// 畫面上的位置（離白板左上角幾點）→ 頁面；放東西、量筆跡
    @MainActor private struct Table {
        let v: NotebookView, pv: NotePageView, window: UIWindow, seen: CGRect, s: CGFloat
        var id: UUID { pv.page.id }
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: seen.minX + x / s, y: seen.minY + y / s) }
        /// 頁面 → 視窗（給假的手指用）
        func screen(_ p: CGPoint) -> CGPoint { pv.convert(CGPoint(x: p.x * s, y: p.y * s), to: nil) }

        /// 一筆。old：很久以前寫的；沒有就是現在
        func ink(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 60, old: Bool, marker: Bool = false) -> PKStroke {
            let c = marker ? UIColor(red: 1, green: 0.85, blue: 0.2, alpha: 0.4) : old ? UIColor.systemOrange : UIColor.systemGreen
            let one = S.line(at(x, y), at(x + w, y), PKInk(marker ? .monoline : .pen, color: c), marker ? 10 / s : 3 / s, wave: 2)
            var made = one
            if !old { made = PKStroke(ink: one.ink, path: PKStrokePath(controlPoints: Array(one.path), creationDate: Date()), transform: one.transform, mask: nil) }
            return marker ? stampedHighlighter(made) : made
        }
        func add(_ strokes: [PKStroke]) {
            pv.replaceSilently(pv.canvas.drawing.withStrokes(pv.canvas.drawing.strokes + strokes), updateBaseline: true)
        }
        func put(_ b: TextBox) {
            let all = v.model.texts(of: id) + [b]
            v.model.setTexts(all, pageID: id)
            pv.syncTexts(all)
        }
        func text(_ id: UUID) -> TextBox? { v.model.texts(of: self.id).first { $0.id == id } }
        func image(_ id: UUID) -> ImageBox? { v.model.images(of: self.id).first { $0.id == id } }
        /// 這一筆現在在哪裡（照鑰匙找；複製出來的不算）
        func place(_ k: PKStroke) -> CGPoint? {
            pv.canvas.drawing.strokes.first { $0.tieKey == k.tieKey }.map { CGPoint(x: $0.renderBounds.midX, y: $0.renderBounds.midY) }
        }
        /// 從 from 到現在移了多少（畫面上幾點）
        func went(_ k: PKStroke, _ from: CGPoint) -> CGPoint? { place(k).map { CGPoint(x: ($0.x - from.x) * s, y: ($0.y - from.y) * s) } }

        /// 手指按住方塊中間拖
        @discardableResult
        func drag(_ box: UUID, _ dx: CGFloat, _ dy: CGFloat) async -> CGPoint {
            v.selfTestActivate(box, edit: false)
            await InkTieSelfTest.wait(0.3)
            guard let tv = pv.textViews[box], let was = text(box) else { return .zero }
            let r = tv.linkRect, p = screen(CGPoint(x: r.midX, y: r.midY))
            _ = await FakePencil.finger([(p, 0), (CGPoint(x: p.x + dx / 2, y: p.y + dy / 2), 0.15), (CGPoint(x: p.x + dx, y: p.y + dy), 0.15)], in: window)
            await InkTieSelfTest.wait(0.5)
            return text(box).map { CGPoint(x: ($0.x - was.x) * s, y: ($0.y - was.y) * s) } ?? .zero
        }
        @discardableResult
        func dragImage(_ image: UUID, _ dx: CGFloat, _ dy: CGFloat, from corner: Bool = false) async -> CGPoint {
            guard let b = self.image(image) else { return .zero }
            if v.imageEditor?.box.id != image { v.selectImage(b, on: pv) }
            await InkTieSelfTest.wait(0.3)
            guard let e = v.imageEditor?.box else { return .zero }
            let p = screen(corner ? CGPoint(x: e.x + e.width, y: e.y + e.height) : CGPoint(x: e.x + e.width / 2, y: e.y + e.height / 2))
            _ = await FakePencil.finger([(p, 0), (CGPoint(x: p.x + dx / 2, y: p.y + dy / 2), 0.15), (CGPoint(x: p.x + dx, y: p.y + dy), 0.15)], in: window)
            await InkTieSelfTest.wait(0.5)
            return self.image(image).map { CGPoint(x: ($0.x - b.x) * s, y: ($0.y - b.y) * s) } ?? .zero
        }
        /// 套索圈這一塊（跟 at 一樣的座標；白板捲過也對）
        func lasso(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
            let a = v.convert(screen(at(x, y)), from: nil), b = v.convert(screen(at(x + w, y + h)), from: nil)
            v.selfTestLasso(CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y))
        }
        func clear() async {
            v.endTextSelection()
            v.endImageSelection()
            v.dismissShapeEditor()
            pv.replaceSilently(pv.canvas.drawing.withStrokes([]), updateBaseline: true)
            v.model.setTexts([], pageID: id)
            v.model.setImages([], pageID: id)
            v.model.setLinks([], pageID: id)
            pv.syncTexts([])
            pv.syncImages([])
            pv.syncLinks([])
            v.clearHistory()
            await InkTieSelfTest.wait(0.4)
        }
        var inkButton: UIButton { v.selfTestTextBar.inkButton }
    }

    /// 移的量對不對（畫面上差 2 點以內）
    private static func near(_ p: CGPoint?, _ x: CGFloat, _ y: CGFloat) -> Bool { p.map { abs($0.x - x) < 2 && abs($0.y - y) < 2 } ?? false }
    /// 跟著方塊一起走：移的跟方塊一樣多（而且真的有移）
    private static func with(_ p: CGPoint?, _ d: CGPoint) -> Bool { hypot(d.x, d.y) > 15 && near(p, d.x, d.y) }
    private static func text(_ p: CGPoint?) -> String { p.map { "(\(Int($0.x.rounded())),\(Int($0.y.rounded())))" } ?? "不見了" }

    // MARK: inktie

    private static func basic(_ t: Table) async {
        let v = t.v, snap = ImageSnap.enabled
        UserDefaults.standard.set(false, forKey: ImageSnap.onKey)       // 對齊另外測
        defer { UserDefaults.standard.set(snap, forKey: ImageSnap.onKey) }

        // 1. 先有筆跡，再放方塊，再寫上去：只有後來寫的跟著走
        let old = t.ink(120, 400, old: true), oldMark = t.ink(120, 415, old: true, marker: true)
        t.add([old, oldMark])
        let b = S.box("先有筆跡，再放方塊，方塊寬一點", t.at(100, 385), size: 26)
        t.put(b)
        await wait(0.3)
        let new = t.ink(200, 398, old: false), newMark = t.ink(200, 412, old: false, marker: true)
        t.add([new, newMark])
        await wait(0.3)
        say(abs(newMark.writtenAt - Date().timeIntervalSinceReferenceDate) < 5 && abs(oldMark.writtenAt - 800_000_000) < 100000 && isHighlighter(newMark),
            "螢光筆換成記號之後，還知道真的是什麼時候寫的")
        let from = [old, oldMark, new, newMark].map { t.place($0) ?? .zero }
        var glow: (UIImage?, CGFloat)?
        Task { for _ in 0 ..< 60 { await wait(0.03); if let g = v.testGlow, g.0 != nil { glow = g } } }
        var d = await t.drag(b.id, 60, 150)
        var gone = zip([old, oldMark, new, newMark], from).map { t.went($0, $1) }
        say(near(gone[0], 0, 0) && near(gone[1], 0, 0), "拖方塊：本來就在那裡的字、螢光筆留在原地（\(text(gone[0]))、\(text(gone[1]))）")
        say(with(gone[2], d) && with(gone[3], d), "後來寫上去的字、螢光筆跟著走（\(text(gone[2]))、\(text(gone[3]))）")
        say(glow?.0 != nil, "拖的時候跟著走的亮起來（圖 \(glow?.0.map { "\(Int($0.size.width))×\(Int($0.size.height))" } ?? "沒有")）")

        // 2. 拖到別的舊筆跡上、再拖走：別的留下，自己的還是跟著
        let other = t.ink(190, 560, old: true)
        t.add([other])
        let o0 = t.place(other) ?? .zero, n0 = t.place(new) ?? .zero
        d = .zero
        var typed = false
        for (x, y) in [(0, 40), (120, -60), (-70, 50), (0, 40), (60, -30)] as [(CGFloat, CGFloat)] {      // 連著拖
            let one = await t.drag(b.id, x, y)
            print("　　拖 (\(Int(x)),\(Int(y)))：方塊 \(text(one))、筆跡 \(text(t.went(new, n0)))")
            typed = typed || t.pv.textViews[b.id]?.textView.isFirstResponder == true || hypot(one.x, one.y) < 8
            d = CGPoint(x: d.x + one.x, y: d.y + one.y)
        }
        say(!typed, "只拖一小段（30、40 點）：有動，也不會放開就跳進打字")
        say(near(t.went(other, o0), 0, 0) && with(t.went(new, n0), d) && near(t.went(old, from[0]), 0, 0),
            "放到別的筆跡上再拖走：別的留著（\(text(t.went(other, o0)))），自己的跟著（\(text(t.went(new, n0)))）")

        // 3. 上一步：方塊、筆跡、記錄一起回去；重做
        let after = t.text(b.id), n1 = t.place(new)
        v.endTextSelection()
        await wait(0.3)
        v.history.undo()
        await wait(0.6)
        say(near(t.went(new, from[2]), 0, 0) && abs((t.text(b.id)?.x ?? 0) - b.x) < 0.5 && t.text(b.id)?.tie?.mine == nil, "上一步：方塊、筆跡回到原位（\(text(t.went(new, from[2])))）")
        v.history.redo()
        await wait(0.6)
        say(t.text(b.id)?.tie == after?.tie && t.place(new) == n1, "重做：方塊、筆跡、記錄都跟剛剛一樣")

        // 4. 存檔讀回來
        t.pv.flush()
        Store.finishPendingSaves()
        let disk = (try? Data(contentsOf: Store.notebookURL(v.model.meta.id))).flatMap { try? JSONDecoder().decode(NotebookData.self, from: $0) }
        let kept = disk?.rows.first?.pages.first?.texts?.first { $0.id == b.id }?.tie
        let read = Set(Store.loadDrawing(t.id).strokes.map(\.tieKey))
        say(kept != nil && kept == after?.tie && kept?.mine?.count == 2 && kept?.mine?.allSatisfy(read.contains) == true, "存檔讀回來：記錄一樣，兩筆都還認得（\(kept?.mine?.count ?? 0) 筆）")

        // 5. 切換鈕
        await t.clear()
        let under = t.ink(130, 400, old: true)
        t.add([under])
        let c = S.box("貼在筆跡上面的方塊", t.at(100, 385), size: 26)
        t.put(c)
        let lone = S.box("底下沒有筆跡", t.at(100, 560), size: 26)
        t.put(lone)
        v.selfTestActivate(lone.id, edit: false)
        await wait(0.4)
        say(t.inkButton.isHidden, "底下沒有筆跡：工具列沒有「筆跡」")
        v.selfTestActivate(c.id, edit: false)
        await wait(0.4)
        say(!t.inkButton.isHidden && t.inkButton.accessibilityLabel == "底下的筆跡留在原地", "底下有筆跡：有「筆跡」，寫著\(t.inkButton.accessibilityLabel ?? "")")
        let u0 = t.place(under) ?? .zero
        await S.tap(S.middle(t.inkButton), t.window)
        say(t.inkButton.accessibilityLabel == "寫在上面的筆跡跟著走" && v.selfTestTextBar.superview != nil, "按一下：變成跟著走")
        d = await t.drag(c.id, 80, 60)
        let u1 = t.went(under, u0)
        say(with(u1, d), "拖：一起走了（\(text(t.went(under, u0)))）")
        await S.tap(S.middle(t.inkButton), t.window)
        await t.drag(c.id, 50, 40)
        say(t.went(under, u0) == u1 && t.inkButton.accessibilityLabel == "底下的筆跡留在原地", "再按一下再拖：留在原地")

        await t.clear()
        t.add([t.ink(130, 400, old: true)])
        t.put(c)
        await wait(0.3)
        v.clearHistory()
        v.selfTestActivate(c.id, edit: false)
        await wait(0.4)
        await S.tap(S.middle(t.inkButton), t.window)
        v.endTextSelection()
        print("　　上一步 \(v.history.canUndo)、記了 \(t.text(c.id)?.tie?.mine?.count ?? 0) 筆")
        say(!v.history.canUndo && t.text(c.id)?.tie?.mine?.count == 1, "只按「筆跡」沒有搬：記得，也不會多一步沒反應的上一步")

        // 6. 真的寫一筆（假的 Pencil），真的橡皮擦
        await t.clear()
        t.put(c)
        await wait(0.6)
        if let pen = PenBoxModel.shared.presets.first(where: { !$0.kind.isHighlighter }) ?? PenBoxModel.shared.presets.first { PenBoxModel.shared.select(.preset(pen.id)) }
        await wait(0.3)
        let r = t.pv.textViews[c.id]?.linkRect ?? .zero, p = t.screen(CGPoint(x: r.midX, y: r.midY))
        _ = await FakePencil.write(FakePencil.scribble(at: CGPoint(x: p.x - 60, y: p.y), size: 60, turn: 1), on: t.pv.canvas)
        await wait(1)
        guard let wrote = t.pv.canvas.drawing.strokes.last else { return say(false, "假的 Pencil 寫不進去") }
        say(wrote.writtenAt > (t.text(c.id)?.tie?.since ?? .infinity), "真的寫的一筆：時間比方塊晚 \(String(format: "%.2f", wrote.writtenAt - (t.text(c.id)?.tie?.since ?? 0))) 秒")
        let w0 = t.place(wrote) ?? .zero
        d = await t.drag(c.id, 40, 90)
        say(with(t.went(wrote, w0), d), "拖：寫的那一筆跟著走（\(text(t.went(wrote, w0)))）")
        v.endTextSelection()
        t.pv.canvas.tool = PKEraserTool(.bitmap, width: 8)
        let q = t.screen(t.place(wrote) ?? .zero)
        _ = await FakePencil.write((0 ..< 12).map { CGPoint(x: q.x, y: q.y - 30 + CGFloat($0) * 5) }, on: t.pv.canvas)
        await wait(1)
        let pieces = t.pv.canvas.drawing.strokes
        say(!pieces.isEmpty && pieces.allSatisfy { $0.tieKey == wrote.tieKey } && (pieces.count > 1 || pieces[0].mask != nil), "橡皮擦擦掉中間：剩 \(pieces.count) 段，都還認得")
        let e0 = pieces.map { $0.renderBounds.minX }
        d = await t.drag(c.id, 60, 0)
        say(d.x > 15 && zip(t.pv.canvas.drawing.strokes, e0).allSatisfy { abs(($0.renderBounds.minX - $1) * t.s - d.x) < 2 }, "擦過的照樣跟著走")
        PenBoxModel.shared.select(.lasso)

        // 7. 打字變長，蓋到旁邊的筆跡：不算寫在它上面的
        await t.clear()
        var short = S.box("短的", t.at(100, 400), size: 26)
        short.fixedWidth = nil
        t.put(short)
        await wait(0.3)
        let beside = t.ink(230, 416, 50, old: false)
        t.add([beside])
        v.selfTestActivate(short.id, edit: false)
        await wait(0.3)
        v.updateActive { $0.text = "短的變成很長很長很長很長很長很長"; $0.width = 520 }
        await wait(0.3)
        let covered = (t.pv.textViews[short.id]?.linkRect ?? .zero).contains(t.place(beside) ?? .zero)
        v.endTextSelection()
        await wait(0.3)
        let s0 = t.place(beside) ?? .zero
        await t.drag(short.id, 0, 90)
        say(covered && near(t.went(beside, s0), 0, 0), "方塊變長蓋到旁邊的筆跡（蓋到：\(covered)）再拖：留在原地（\(text(t.went(beside, s0)))）")

        // 8. 這版以前就有的方塊：照舊全部帶著走；搬過一次就有記錄
        await t.clear()
        let k1 = t.ink(130, 400, old: true), k2 = t.ink(130, 414, old: true)
        t.add([k1, k2])
        v.model.notebook.rows[0].pages[0].texts = [c]
        t.pv.syncTexts([c])
        await wait(0.3)
        say(t.text(c.id)?.tie == nil, "以前的方塊沒有記錄")
        let a1 = t.place(k1) ?? .zero, a2 = t.place(k2) ?? .zero
        d = await t.drag(c.id, 60, 60)
        say(with(t.went(k1, a1), d) && with(t.went(k2, a2), d) && t.text(c.id)?.tie?.mine?.count == 2, "第一次拖：照舊帶著走，也記下來了（\(t.text(c.id)?.tie?.mine?.count ?? 0) 筆）")
        v.endTextSelection()
        v.history.undo()
        await wait(0.5)
        say(t.text(c.id)?.tie == nil && near(t.went(k1, a1), 0, 0), "上一步：回到沒有記錄的樣子")
        d = await t.drag(c.id, 40, 60)
        say(with(t.went(k1, a1), d), "再拖：照舊帶著走")

        // 9. 排整齊、Claude 改位置：筆跡沒有跟著，記錄要重新算
        await t.clear()
        t.put(S.box("Claude 搬的", t.at(100, 385), size: 26))
        let mv = v.model.texts(of: t.id)[0], stay = t.ink(120, 560, old: false)
        await wait(0.3)
        t.add([stay])
        var list = v.model.texts(of: t.id)
        list[0].y += 160 / t.s
        v.remoteApply(pageID: t.id, texts: list, links: [], focus: nil, message: nil)
        await wait(0.5)
        let y0 = t.place(stay) ?? .zero
        await t.drag(mv.id, 60, 40)
        say(near(t.went(stay, y0), 0, 0), "Claude 把方塊搬到筆跡上，再拖：那一筆留在原地（\(text(t.went(stay, y0)))）")
        await t.clear()
    }

    // MARK: inktiecopy

    private static func copies(_ t: Table) async {
        let v = t.v, snap = ImageSnap.enabled
        UserDefaults.standard.set(false, forKey: ImageSnap.onKey)
        defer { UserDefaults.standard.set(snap, forKey: ImageSnap.onKey) }
        PenBoxModel.shared.select(.lasso)

        /// 一個方塊，底下一筆舊的、上面一筆新的
        func start() async -> (box: TextBox, old: PKStroke, new: PKStroke) {
            await t.clear()
            let old = t.ink(120, 380, old: true)
            t.add([old])
            let b = S.box("要搬來搬去的方塊", t.at(100, 365), size: 26)
            t.put(b)
            await wait(0.3)
            let new = t.ink(200, 378, old: false)
            t.add([new])
            await wait(0.3)
            return (b, old, new)
        }
        func ring() { t.lasso(70, 340, 320, 80) }

        // 1. 套索把方塊、兩筆一起搬：搬完各自還是誰的
        var m = await start()
        ring()
        await wait(0.4)
        guard v.shapeEditor != nil else { return say(false, "套索沒有選到東西") }
        let c = t.screen(t.place(m.new) ?? .zero)                       // 選取框裡面
        _ = await FakePencil.finger([(c, 0), (CGPoint(x: c.x + 50, y: c.y + 100), 0.3)], in: t.window)
        await wait(0.6)
        v.dismissShapeEditor()
        await wait(0.4)
        var o = t.place(m.old) ?? .zero, n = t.place(m.new) ?? .zero
        say(t.text(m.box.id).map { abs($0.y - m.box.y) * t.s > 60 } ?? false, "套索一起搬了")
        var d = await t.drag(m.box.id, 40, 60)
        say(with(t.went(m.new, n), d) && near(t.went(m.old, o), 0, 0), "搬完再拖方塊：後來寫的跟著（\(text(t.went(m.new, n)))），先寫的留著（\(text(t.went(m.old, o)))）")

        // 2. 複製一份：拖新的，原本的筆跡不動；拖原本的，新的筆跡不動
        m = await start()
        ring()
        await wait(0.4)
        v.shapeEditor?.perform(NSSelectorFromString("duplicateTapped"))
        await wait(0.6)
        v.dismissShapeEditor()
        let twin = v.model.texts(of: t.id).last
        let all = t.pv.canvas.drawing.strokes
        say(all.count == 4 && Set(all.map(\.tieKey)).count == 4 && twin.map { $0.id != m.box.id } ?? false, "複製一份：四筆、鑰匙都不一樣（\(Set(all.map(\.tieKey)).count) 種）")
        guard all.count == 4 else { return }
        let twinNew = all[3]
        o = t.place(m.old) ?? .zero; n = t.place(m.new) ?? .zero
        let w = t.place(twinNew) ?? .zero
        if let twin { d = await t.drag(twin.id, 90, 120) }
        say(with(t.went(twinNew, w), d) && near(t.went(m.new, n), 0, 0) && near(t.went(m.old, o), 0, 0), "拖複製出來的：只有它自己那一筆跟著（\(text(t.went(twinNew, w)))、原本的 \(text(t.went(m.new, n)))）")
        let w1 = t.place(twinNew) ?? .zero
        d = await t.drag(m.box.id, 200, 40)
        say(with(t.went(m.new, n), d) && near(t.went(twinNew, w1), 0, 0), "拖原本的：複製的那一筆不動")

        // 3. 套索拷貝、貼上
        m = await start()
        ring()
        await wait(0.4)
        v.shapeEditor?.perform(NSSelectorFromString("copyTapped"))
        await wait(0.3)
        v.dismissShapeEditor()
        v.pasteClipboard(at: CGPoint(x: 520, y: 600))
        await wait(0.8)
        v.dismissShapeEditor()
        let pasted = v.model.texts(of: t.id).last, ink = t.pv.canvas.drawing.strokes
        say(ink.count == 4 && pasted?.tie?.mine?.count == 1, "貼上：四筆，貼出來的方塊記著 \(pasted?.tie?.mine?.count ?? 0) 筆")
        let pn = ink.last, pw = pn.flatMap { t.place($0) } ?? .zero
        if let pasted, let pn {
            n = t.place(m.new) ?? .zero
            d = await t.drag(pasted.id, 30, -80)
            say(with(t.went(pn, pw), d) && near(t.went(m.new, n), 0, 0), "拖貼上的：它的那一筆跟著（\(text(t.went(pn, pw)))），原本的不動")
        }

        // 4. 收起來、攤回
        m = await start()
        ring()
        await wait(0.4)
        if let pick = v.shapeEditor?.picked { say(v.pack(pick, name: "收著"), "收起來") }
        await wait(0.6)
        if let tag = v.model.images(of: t.id).last(where: { $0.pack != nil }) { v.unpack(tag.id) }
        await wait(0.8)
        v.dismissShapeEditor()
        o = t.place(m.old) ?? .zero; n = t.place(m.new) ?? .zero
        d = await t.drag(m.box.id, 60, 90)
        say(with(t.went(m.new, n), d) && near(t.went(m.old, o), 0, 0), "攤回再拖方塊：後來寫的跟著（\(text(t.went(m.new, n)))），先寫的留著（\(text(t.went(m.old, o)))）")

        // 5. 切成兩塊、合成一塊
        m = await start()
        let ids = v.splitBox(m.box.id, pageID: t.id, into: ["要搬來搬去的方塊", "第二塊"], link: false)
        await wait(0.4)
        n = t.place(m.new) ?? .zero
        o = t.place(m.old) ?? .zero
        if let first = ids.first { d = await t.drag(first, 120, -60) }
        say(with(t.went(m.new, n), d) && near(t.went(m.old, o), 0, 0), "切開之後拖第一塊：寫在上面的跟著（\(text(t.went(m.new, n)))）")

        // 6. 只套索筆跡，搬到方塊上面：之後跟著方塊走
        await t.clear()
        let far = t.ink(420, 640, old: true)
        t.add([far])
        let e = S.box("把筆跡放上來的方塊", t.at(100, 365), size: 26)
        t.put(e)
        await wait(0.3)
        t.lasso(400, 615, 110, 50)
        await wait(0.4)
        if v.shapeEditor != nil {
            let c = t.screen(t.place(far) ?? .zero), r = t.pv.textViews[e.id]?.linkRect ?? .zero, to = t.screen(CGPoint(x: r.midX, y: r.midY)), f = t.screen(t.place(far) ?? .zero)
            _ = await FakePencil.finger([(c, 0), (CGPoint(x: c.x + to.x - f.x, y: c.y + to.y - f.y), 0.3)], in: t.window)
            await wait(0.6)
        }
        v.dismissShapeEditor()
        await wait(0.3)
        let f0 = t.place(far) ?? .zero
        d = await t.drag(e.id, 60, 70)
        say(with(t.went(far, f0), d), "把以前寫的筆跡搬到方塊上，再拖方塊：跟著走（\(text(t.went(far, f0)))）")
        await t.clear()
    }

    // MARK: inktiephoto

    private static func photo(_ t: Table, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, group: UUID? = nil) -> ImageBox {
        var b = ImageBox(file: Store.saveImage(SelfTest.testImage(w * 2, h * 2, .systemTeal), pageID: t.id) ?? "")
        let p = t.at(x, y)
        (b.x, b.y, b.width, b.height, b.groupID) = (p.x, p.y, w / t.s, h / t.s, group)
        return b
    }

    private static func photos(_ t: Table) async {
        let v = t.v, snap = ImageSnap.enabled
        UserDefaults.standard.set(false, forKey: ImageSnap.onKey)
        defer { UserDefaults.standard.set(snap, forKey: ImageSnap.onKey) }
        func put(_ list: [ImageBox]) {
            let all = v.model.images(of: t.id) + list
            v.model.setImages(all, pageID: t.id)
            t.pv.syncImages(all)
        }

        // 1. 拖、放大
        let old = t.ink(130, 400, old: true)
        t.add([old])
        let a = photo(t, 100, 360, 200, 110)
        put([a])
        await wait(0.4)
        let new = t.ink(200, 430, old: false)
        t.add([new])
        await wait(0.3)
        let o = t.place(old) ?? .zero, n = t.place(new) ?? .zero
        var d = await t.dragImage(a.id, 80, 120)
        say(with(t.went(new, n), d) && near(t.went(old, o), 0, 0), "拖照片：後來寫的跟著（\(text(t.went(new, n)))），先寫的留著（\(text(t.went(old, o)))）")
        let wide = t.pv.canvas.drawing.strokes.first { $0.tieKey == new.tieKey }?.renderBounds.width ?? 1
        await t.dragImage(a.id, 100, 55, from: true)
        let k = (t.pv.canvas.drawing.strokes.first { $0.tieKey == new.tieKey }?.renderBounds.width ?? 0) / wide
        say(k > 1.3 && near(t.went(old, o), 0, 0), "拉角放大：寫在上面的一起變大（\(String(format: "%.2f", k)) 倍）")

        // 2. 刪掉：先寫的留著；上一步救得回來
        let cover = t.ink(330, 640, old: true)
        t.add([cover])
        await t.dragImage(a.id, 60, 60)
        v.endImageSelection()
        await wait(0.3)
        let before = t.pv.canvas.drawing.strokes.count, now = t.place(new)
        if let b = t.image(a.id) { v.selectImage(b, on: t.pv) }
        await wait(0.3)
        v.deleteImage()
        await wait(0.5)
        say(t.place(new) == nil && t.place(old) != nil && t.place(cover) != nil && t.pv.canvas.drawing.strokes.count == before - 1,
            "刪照片：寫在上面的一起刪，先寫好的兩筆都還在（剩 \(t.pv.canvas.drawing.strokes.count) 筆）")
        v.history.undo()
        await wait(0.6)
        say(t.place(new) == now && t.image(a.id) != nil && t.pv.canvas.drawing.strokes.count == before, "上一步：照片和那一筆都回來")

        // 3. 一組照片：拖其中一張，整組的筆跡都跟著；先寫的留著
        await t.clear()
        let g = UUID(), under = t.ink(140, 380, old: true)
        t.add([under])
        let p1 = photo(t, 100, 360, 180, 90, group: g), p2 = photo(t, 100, 450, 180, 90, group: g)
        put([p1, p2])
        await wait(0.4)
        let on1 = t.ink(200, 420, old: false), on2 = t.ink(150, 500, old: false), seam = t.ink(140, 450, old: false)
        t.add([on1, on2, seam])
        await wait(0.3)
        let at = [under, on1, on2, seam].map { t.place($0) ?? .zero }
        d = await t.dragImage(p1.id, 130, 60)
        var gone = zip([under, on1, on2, seam], at).map { t.went($0, $1) }
        say(near(gone[0], 0, 0) && gone.dropFirst().allSatisfy { with($0, d) }, "拖一組裡的一張：三筆（一筆在接縫上）都跟著，先寫的留著（\(gone.map(text).joined(separator: " "))）")
        v.endImageSelection()
        await wait(0.3)
        let g0 = t.image(p1.id)
        v.selectImageGroup(g, on: t.pv)
        await wait(0.3)
        if let e = v.imageEditor?.box {
            let p = t.screen(CGPoint(x: e.x + e.width / 2, y: e.y + e.height / 2))
            _ = await FakePencil.finger([(p, 0), (CGPoint(x: p.x + 60, y: p.y + 50), 0.3)], in: t.window)
            await wait(0.6)
        }
        gone = zip([under, on1, on2, seam], at).map { t.went($0, $1) }
        if let g0, let g1 = t.image(p1.id) { d = CGPoint(x: d.x + (g1.x - g0.x) * t.s, y: d.y + (g1.y - g0.y) * t.s) }
        say(d.x > 150 && near(gone[0], 0, 0) && gone.dropFirst().allSatisfy { with($0, d) }, "選整組再拖：一樣（\(gone.map(text).joined(separator: " "))）")
        if v.imageEditor == nil { v.selectImageGroup(g, on: t.pv) }
        v.deleteWholeGroup()
        await wait(0.5)
        say(t.pv.canvas.drawing.strokes.count == 1 && t.place(under) != nil, "刪整組：先寫的那一筆還在")

        // 4. 縮成小圖、再放回去
        await t.clear()
        let c = photo(t, 100, 360, 200, 110)
        put([c])
        await wait(0.3)
        let note = t.ink(160, 420, old: false)
        t.add([note])
        if let b = t.image(c.id) { v.selectImage(b, on: t.pv) }
        await wait(0.3)
        v.miniImage()
        await wait(0.4)
        let later = t.ink(220, 440, old: false)
        t.add([later])
        await wait(0.2)
        v.expandMiniImage(c.id, pageID: t.id)
        await wait(0.6)
        let e1 = t.place(note) ?? .zero, e2 = t.place(later) ?? .zero
        v.endImageSelection()
        d = await t.dragImage(c.id, 90, 80)
        say(with(t.went(note, e1), d) && near(t.went(later, e2), 0, 0), "縮小再放回去：原本的跟著（\(text(t.went(note, e1)))），縮小時寫在那裡的留著（\(text(t.went(later, e2)))）")
        await t.clear()
        // 截圖：照片的工具列也有「筆跡」
        let last = photo(t, 120, 420, 300, 170)
        put([last])
        t.add([t.ink(180, 480, old: false), t.ink(300, 520, old: true)])
        await wait(0.3)
        if let b = t.image(last.id) { v.selectImage(b, on: t.pv) }
        await wait(0.5)
    }

    // MARK: 截圖

    private static func look(_ t: Table) async {
        let v = t.v
        for i in 0 ..< 3 { t.add([t.ink(110, 392 + CGFloat(i) * 22, 150, old: true)]) }
        let b = S.box("能量守恆：動能加位能不變", t.at(100, 372), size: 30)
        t.put(b)
        await wait(0.3)
        t.add([t.ink(290, 392, 120, old: false), t.ink(290, 412, 90, old: false), t.ink(130, 398, 100, old: false, marker: true)])
        await wait(0.5)
        v.selfTestActivate(b.id, edit: false)
        await wait(0.5)
        say(!t.inkButton.isHidden, "工具列有「筆跡」")
        guard SelfTest.scene == "inktielook" else { return await barFits(t) }
        let r = t.pv.textViews[b.id]?.linkRect ?? .zero, p = t.screen(CGPoint(x: r.midX, y: r.midY)), window = t.window
        // 手指一直按著，截圖才拍得到拖到一半
        Task { _ = await FakePencil.finger([(p, 0), (CGPoint(x: p.x + 60, y: p.y + 150), 0.4), (CGPoint(x: p.x + 62, y: p.y + 152), 60)], in: window) }
        await wait(2)
        say(v.testGlow?.0 != nil, "拖到一半，跟著走的亮著")
    }

    /// 工具列放不下：不壓在筆盒底下，中間那一段手指滑得動，刪除、完成一直都在（v12.20.0）
    private static func barFits(_ t: Table) async {
        let bar = t.v.selfTestTextBar, pens = PenBoxModel.shared.boxCover.rect
        bar.layoutIfNeeded()
        let r = bar.convert(bar.bounds, to: nil), strip = bar.strip, most = strip.contentSize.width - strip.bounds.width
        say(!r.insetBy(dx: 1, dy: 1).intersects(pens) && r.minX >= 0, "工具列不壓在筆盒底下（工具列 \(Int(r.minX))～\(Int(r.maxX))，筆盒從 \(Int(pens.minX)) 開始；放得下要 \(Int(bar.preferredWidth))）")
        guard most > 1 else { return say(bar.preferredWidth <= bar.bounds.width + 1, "放得下，不用滑") }
        let p = strip.convert(CGPoint(x: strip.bounds.maxX - 60, y: 22), to: nil)
        _ = await FakePencil.finger([(p, 0), (CGPoint(x: p.x - 160, y: p.y), 0.2)], in: t.window)
        await wait(1)
        let end = strip.contentOffset.x
        say(abs(end - most) < 1 && t.v.selfTestTextBar.superview != nil, "手指從按鈕上面滑：滑到底（\(Int(end))／\(Int(most))），方塊還選著")
        strip.setContentOffset(.zero, animated: false)
        // 滑過去之後照樣按得到：最後一顆（複製一份）
        strip.setContentOffset(CGPoint(x: most, y: 0), animated: false)
        await wait(0.2)
        let n = t.v.model.texts(of: t.id).count
        if let last = strip.subviews.filter({ $0 is UIButton && !$0.isHidden }).max(by: { $0.frame.maxX < $1.frame.maxX }) { await S.tap(S.middle(last), t.window) }
        await wait(0.6)
        say(t.v.model.texts(of: t.id).count == n + 1, "滑過去之後按「複製一份」有反應")
        t.v.history.undo()
        await wait(0.4)
        if let b = t.v.model.texts(of: t.id).first { t.v.selfTestActivate(b.id, edit: false) }
        strip.setContentOffset(.zero, animated: false)
        await wait(0.5)
    }

    // MARK: inktiemany

    private static func many(_ t: Table) async {
        let v = t.v
        // 第一次選取要建工具列，先做一次，不算在筆跡裡
        let warm = S.box("暖機", t.at(120, 240), size: 30)
        t.put(warm)
        await wait(0.5)
        v.selfTestActivate(warm.id, edit: false)
        await wait(1)
        for n in [3000, 12000] {
            await t.clear()
            var strokes: [PKStroke] = []
            for i in 0 ..< n {
                let col = CGFloat(i % 120), row = CGFloat(i / 120), p = t.at(col * 14 - 300, row * 14 + 40)
                strokes.append(S.line(p, CGPoint(x: p.x + 9 / t.s, y: p.y + 4 / t.s), PKInk(.pen, color: .systemOrange), 1.5 / t.s))
            }
            let b = S.box("很多筆跡上面的方塊", t.at(120, 240), size: 30)
            t.put(b)
            strokes.append(t.ink(140, 260, old: false))
            t.pv.replaceSilently(t.pv.canvas.drawing.withStrokes(strokes), updateBaseline: true)
            await wait(3)
            let t0 = CACurrentMediaTime()
            v.selfTestActivate(b.id, edit: false)
            let ms = (CACurrentMediaTime() - t0) * 1000
            var shown = 0.0
            while t.inkButton.isHidden, shown < 3 { await wait(0.01); shown = CACurrentMediaTime() - t0 }
            let t1 = CACurrentMediaTime()
            let found = v.inkUnder(texts: v.model.texts(of: t.id), on: t.pv)
            let again = (CACurrentMediaTime() - t1) * 1000
            v.inkMarkCache = nil
            let t2 = CACurrentMediaTime()
            _ = v.inkMarks(t.pv)
            let whole = (CACurrentMediaTime() - t2) * 1000
            say(ms < 60 && !t.inkButton.isHidden && found.count == 1 && found.under.count > 20,
                String(format: "%d 筆：選取停 %.0f 毫秒，「筆跡」鈕 %.2f 秒後出現；開始拖的判斷 %.1f 毫秒（整頁重看一次要 %.0f）；底下 %d 筆、跟著 %d 筆", n, ms, shown, again, whole, found.under.count, found.count))
        }
        await t.clear()
    }

    // MARK: linkcolor

    private static func rgb(_ c: CGColor?) -> [Double] { (c?.components ?? []).prefix(3).map { Double($0) } }
    private static func same(_ a: [Double], _ b: [Double]) -> Bool { a.count >= 3 && b.count >= 3 && (0 ..< 3).allSatisfy { abs(a[$0] - b[$0]) < 0.02 } }

    private static func panel(_ window: UIWindow) -> UIViewController? {
        var top = window.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top === window.rootViewController ? nil : top
    }

    /// 面板裡叫這個名字的按鈕，按一下
    private static func press(_ name: String, _ vc: UIViewController) async -> Bool {
        for _ in 0 ..< 4 {
            var at: CGPoint?
            var seen = Set<ObjectIdentifier>()
            func look(_ x: NSObject, _ depth: Int) {
                guard at == nil, depth < 40, seen.insert(ObjectIdentifier(x)).inserted else { return }
                if x.isAccessibilityElement, x.accessibilityLabel?.hasPrefix(name) == true { at = CGPoint(x: x.accessibilityFrame.midX, y: x.accessibilityFrame.midY); return }
                for case let e as NSObject in x.accessibilityElements ?? [] { look(e, depth + 1) }
                for v in (x as? UIView)?.subviews ?? [] { look(v, depth + 1) }
            }
            _ = FakePencil.activate(CGPoint(x: -500, y: -500), in: vc.view)        // 第一次問，SwiftUI 才開始準備
            look(vc.view, 0)
            if let p = at, FakePencil.activate(p, in: vc.view) != nil { await wait(0.6); return true }
            await wait(0.6)
        }
        return false
    }

    private static func colors(_ t: Table) async {
        let v = t.v, keys = [true, false].map { BoxLinkPath.standardKey(dark: $0) }
        for k in keys { UserDefaults.standard.removeObject(forKey: k) }
        let dark = t.pv.page.isDarkBackground
        let a = S.box("起點", t.at(100, 330)), b = S.box("第一個", t.at(360, 300)), c = S.box("第二個", t.at(360, 380)), d = S.box("第三個", t.at(360, 460))
        for x in [a, b, c, d] { t.put(x) }
        var red = BoxLink(from: a.id, fromSide: 1, to: d.id, toSide: 3)
        red.rgb = [1.0, 0.45, 0.45]
        let links = [BoxLink(from: a.id, fromSide: 1, to: b.id, toSide: 3), BoxLink(from: a.id, fromSide: 1, to: c.id, toSide: 3), red]
        v.model.setLinks(links, pageID: t.id)
        t.pv.syncLinks(links)
        v.clearHistory()
        await wait(0.6)
        func shown() -> [[Double]] { links.map { rgb(t.pv.testLinkColor($0.id)) } }
        let blue = dark ? [0.45, 0.72, 1.0] : [0.20, 0.48, 0.90]
        say(same(shown()[0], blue) && same(shown()[1], blue) && same(shown()[2], [1, 0.45, 0.45]), "沒選過顏色的線是藍的（\(shown()[0].map { Int($0 * 100) })），選過的照舊")
        let light = BoxLinkPath.color(links[0], dark: false), deep = BoxLinkPath.color(links[0], dark: true)
        say(light != deep, "淺色紙、深色紙各有一種藍")

        // 點線 → 工具列 → 顏色鈕 → 面板
        guard let laid = t.pv.laidLinks[links[1].id], let end = laid.points.last, laid.points.count > 1 else { return say(false, "線沒有畫出來") }
        let near = laid.points[laid.points.count - 2]
        await S.tap(t.pv.convert(CGPoint(x: end.x * 0.6 + near.x * 0.4, y: end.y * 0.6 + near.y * 0.4), to: nil), t.window)
        let bar = v.testLinkBar
        say(bar.superview != nil, "點線：跳出工具列")
        await S.tap(S.middle(bar.colorButton), t.window)
        await wait(0.5)
        guard let vc = panel(t.window) else { return say(false, "按顏色鈕沒有打開面板") }
        let green = PenSettingsView.swatches[6]
        say(await press(PenInk(green).name, vc) && same(shown()[1], green) && same(shown()[0], blue), "點色格：這一條變綠（\(shown()[1].map { Int($0 * 100) })），別條不動")
        v.history.undo()
        await wait(0.4)
        say(same(shown()[1], blue), "上一步：變回藍的")
        v.history.redo()
        await wait(0.4)
        // 上一步會收起工具列、面板還在：重新打開
        vc.dismiss(animated: false)
        await wait(0.5)
        await S.tap(t.pv.convert(CGPoint(x: end.x * 0.6 + near.x * 0.4, y: end.y * 0.6 + near.y * 0.4), to: nil), t.window)
        await S.tap(S.middle(bar.colorButton), t.window)
        await wait(0.5)
        guard let two = panel(t.window) else { return say(false, "第二次打不開面板") }
        say(await press("設成預設", two) && same(shown()[0], green) && same(shown()[1], green) && same(shown()[2], [1, 0.45, 0.45]),
            "設成預設：沒選過顏色的都變綠，選過的不動（\(shown().map { $0.map { Int($0 * 100) } })）")
        say(v.model.links(of: t.id)[1].rgb == nil && Store.settingsPrefixes.contains { keys[0].hasPrefix($0) }, "這一條變成跟著預設；預設會跟著備份")
        let purple = PenSettingsView.swatches[10]
        _ = await press(PenInk(purple).name, two)
        say(same(shown()[1], purple) && same(shown()[0], green), "再點紫色：只有這一條")
        say(await press("預設", two) && same(shown()[1], green), "按「預設」：回到跟著預設")
        for k in keys { UserDefaults.standard.removeObject(forKey: k) }
        t.pv.syncLinks(v.model.links(of: t.id))
        say(same(shown()[0], blue), "清掉測試的設定：又是藍的")
        _ = await press("自訂", two)
    }

    // MARK: textalign

    private static func align(_ t: Table) async {
        let v = t.v
        UserDefaults.standard.set(true, forKey: ImageSnap.onKey)
        let a = S.box("對齊的對象，比較寬一點", t.at(120, 330), size: 26), b = S.box("拖這個", t.at(330, 500), size: 26, frame: false)
        t.put(a)
        t.put(b)
        var pic = photo(t, 560, 640, 160, 90)
        pic.rotation = 0
        v.model.setImages([pic], pageID: t.id)
        t.pv.syncImages([pic])
        let far = S.box("畫面外面的", CGPoint(x: t.seen.maxX + 400, y: t.at(0, 560).y), size: 26)
        t.put(far)
        await wait(0.6)
        v.selfTestActivate(b.id, edit: false)
        await wait(0.3)
        guard let tv = t.pv.textViews[b.id], let av = t.pv.textViews[a.id], let fv = t.pv.textViews[far.id] else { return say(false, "方塊沒有畫出來") }
        /// 想放在外框左上角 (x, y)，會停在哪裡
        func stop(_ x: CGFloat, _ y: CGFloat) -> (CGRect, Int) {
            let r = tv.linkRect
            let out = v.textMoveSnap(tv, on: t.pv, x: x + tv.box.x - r.minX, y: y + tv.box.y - r.minY)
            return (CGRect(x: out.x - (tv.box.x - r.minX), y: out.y - (tv.box.y - r.minY), width: r.width, height: r.height), v.lastMoveGuides)
        }
        let A = av.linkRect, w = tv.linkRect.width, h = tv.linkRect.height, px = 1 / t.s, open = t.at(0, 520).y
        func close(_ p: CGFloat, _ q: CGFloat) -> Bool { abs(p - q) < 0.02 }
        var r = stop(A.minX + 5 * px, open)
        say(close(r.0.minX, A.minX) && r.1 == 1, "左邊差 5 點：吸過去、一條線")
        r = stop(A.midX - w / 2 - 6 * px, open)
        say(close(r.0.midX, A.midX) && r.1 == 1, "中線差 6 點：吸過去")
        r = stop(A.maxX - w + 4 * px, open)
        say(close(r.0.maxX, A.maxX) && r.1 == 1, "右邊差 4 點：吸過去（還差 \(String(format: "%.1f", (r.0.maxX - A.maxX) * t.s))，\(r.1) 條線）")
        r = stop(A.minX + 14 * px, open)
        say(close(r.0.minX, A.minX + 14 * px) && r.1 == 0, "差 14 點：不吸、沒有線")
        r = stop(A.maxX + 60 * px, A.minY + 5 * px)
        say(close(r.0.minY, A.minY) || close(r.0.midY, A.midY) || close(r.0.maxY, A.maxY), "上下也會吸（\(r.1) 條線）")
        r = stop(pic.x - 6 * px, pic.y - h - 40 * px)
        say(close(r.0.minX, pic.x), "跟照片的左邊對齊")
        // 左右放在跟看得到的都差很遠的地方（方塊的寬度每種 iPad 不一樣，寫死位置的話在 13 吋上會剛好吸到別的）
        let edges = [A.minX, A.midX, A.maxX, pic.x, pic.x + pic.width / 2, pic.x + pic.width]
        let free = stride(from: CGFloat(10), to: 600, by: 5).map { t.at($0, 0).x }.first { x in
            [x, x + w / 2, x + w].allSatisfy { p in edges.allSatisfy { abs($0 - p) > 12 * px } }
        }
        r = stop(free ?? t.at(40, 0).x, fv.linkRect.minY + 3 * px)
        say(free != nil && close(r.0.minY, fv.linkRect.minY + 3 * px) && r.1 == 0, "看不到的方塊不會把它吸過去（上下差 \(String(format: "%.1f", (r.0.minY - fv.linkRect.minY) * t.s)) 點、\(r.1) 條線）")
        // 兩個方向一起
        r = stop(A.minX + 4 * px, pic.y + 5 * px)
        say(close(r.0.minX, A.minX) && close(r.0.minY, pic.y) && r.1 == 2, "左邊對方塊、上面對照片：兩條線（\(r.1)）")
        // 有連線的：中線優先
        let link = [BoxLink(from: a.id, fromSide: 1, to: b.id, toSide: 3)]
        v.model.setLinks(link, pageID: t.id)
        t.pv.syncLinks(link)
        r = stop(A.maxX + 80 * px, A.midY - h / 2 + 10 * px)
        say(close(r.0.midY, A.midY) && r.1 >= 1, "有連線：差 10 點也對中線（線會變直）")
        v.model.setLinks([], pageID: t.id)
        t.pv.syncLinks([])
        // 關掉
        UserDefaults.standard.set(false, forKey: ImageSnap.onKey)
        r = stop(A.minX + 5 * px, open)
        say(close(r.0.minX, A.minX + 5 * px), "白板設定關掉：不吸")
        UserDefaults.standard.set(true, forKey: ImageSnap.onKey)
        // 真的用手指拖，停在吸住的地方；手一直按著，截圖看得到線
        let from = t.screen(CGPoint(x: tv.linkRect.midX, y: tv.linkRect.midY)), dx = (A.minX - tv.linkRect.minX) * t.s - 5, window = t.window
        Task { _ = await FakePencil.finger([(from, 0), (CGPoint(x: from.x + dx, y: from.y + 30), 0.4), (CGPoint(x: from.x + dx + 0.5, y: from.y + 30), 60)], in: window) }
        await wait(2)
        say(close(tv.linkRect.minX, A.minX) && v.testGuide != nil, "手指拖過去：左邊對齊、粉紅線畫出來了（差 \(String(format: "%.2f", (tv.linkRect.minX - A.minX) * t.s)) 點）")
    }
}
