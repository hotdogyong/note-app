import PencilKit
import SwiftUI
import UIKit

// StashSelfTest.swift（v12.18.0）：收進子白板、互相剪貼、虛線。平常使用時什麼都不會做。內容都是程式做的。
//   stash：假的手指按套索工具列的「收進子白板」、填名稱；兩邊逐項核對；上一步、重做（沒動過、寫過新的、少了東西）；存不進去；改名
//   stashlook：縮進小標籤的動畫放慢拍幾格，最後打開子白板的視窗
//   stashask：問名稱的小視窗；stashtag：選取小標籤的工具列、縮到 20% 收的小標籤（畫面）
//   stashmany：1000、3000、8000 筆，主執行緒停多久
//   stashclip：主白板和浮動視窗之間互相剪貼（筆跡、圖、方塊、連線、小標籤）
//   inkdash：虛線、點線、一點一劃：換、拉長、搬、換色、拷貝、存檔讀回來、上一步；最後打開選單

@MainActor
enum StashSelfTest {
    static let scenes: Set<String> = ["stash", "stashlook", "stashmany", "stashclip", "stashask", "stashtag", "inkdash"]

    private static var lines: [String] = []
    private static func say(_ ok: Bool, _ text: String) {
        lines.append((ok ? "對：" : "不對：") + text)
        print(lines.last ?? "")
    }
    static func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    static func run(_ library: LibraryModel) {
        Task { @MainActor in
            let meta = library.addBoard(in: nil, title: "主白板", width: 60 * 842, height: 60 * 595)
            library.openNotebook = library.notebook(meta.id) ?? meta
            await wait(4)
            guard let v = view(meta.id), let pv = v.boardPV, v.boardVisibleRect() != nil else { return SelfTest.show("不對：白板沒有打開\n[場景結果]") }
            let pens = PenBoxModel.shared
            pens.minimized = false
            pens.dock = .trailing
            switch SelfTest.scene {
            case "stash": await stash(library, v, pv)
            case "stashlook": await look(library, v, pv)
            case "stashmany": await many(library, v, pv)
            case "stashclip": await clip(library, v, pv)
            case "stashask", "stashtag": await still(library, v, pv)
            default: await dash(v, pv)
            }
            let bad = lines.filter { $0.hasPrefix("不對") }
            print("====== 結果：\(lines.count) 項，不對的 \(bad.count) 項")
            print(bad.joined(separator: "\n"))
            print("[場景結果]")
        }
    }

    // MARK: 共用

    static func view(_ id: UUID) -> NotebookView? {
        NotebookView.openViews.allObjects.first { $0.window != nil && $0.model.meta.id == id && !$0.isReplaced }
    }

    static func line(_ a: CGPoint, _ b: CGPoint, _ ink: PKInk, _ w: CGFloat, wave: CGFloat = 0) -> PKStroke {
        let pts = (0 ... 24).map { i -> PKStrokePoint in
            let t = CGFloat(i) / 24
            return PKStrokePoint(location: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t + sin(t * 18) * wave), timeOffset: TimeInterval(i) * 0.01,
                                 size: CGSize(width: w, height: w), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        clock += 1                                                  // 每一筆的時間都不一樣，跟真的寫的一樣
        return PKStroke(ink: ink, path: PKStrokePath(controlPoints: pts, creationDate: Date(timeIntervalSinceReferenceDate: 800_000_000 + clock)))
    }
    private static var clock: TimeInterval = 0

    static func box(_ text: String, _ p: CGPoint, size: CGFloat = 20, frame: Bool = true) -> TextBox {
        var t = TextBox()
        t.text = text
        t.x = p.x
        t.y = p.y
        t.fontSize = size
        t.width = ceil((text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size)]).width) + 4
        if frame { t.fill = [0.45, 0.72, 1]; t.fillMode = 2; t.shape = 1 }
        return t
    }

    /// 白板現在有什麼（方塊的寬度是自己量的，不比）
    struct Board: Equatable {
        var ink: [StrokeKey], images: [ImageBox], texts: [TextBox], links: Set<BoxLink>, frames: [BoardFrame], pins: [BoardPin]
    }
    static func now(_ v: NotebookView) -> Board? {
        guard let pv = v.boardPV else { return nil }
        let id = pv.page.id
        return Board(ink: pv.canvas.drawing.strokes.map { StrokeKey($0) }, images: v.model.images(of: id),
                     texts: v.model.texts(of: id).map { var t = $0; t.width = 0; return t }, links: Set(v.model.links(of: id)),
                     frames: v.boardFrames, pins: v.boardPins)
    }

    static func button(_ label: String, in v: UIView) -> UIButton? {
        if let b = v as? UIButton, b.accessibilityLabel == label { return b }
        for s in v.subviews { if let b = button(label, in: s) { return b } }
        return nil
    }

    /// 套索工具列最後一顆是選單（v12.19.0）：選「收起來」或「收進子白板」
    static func choose(_ title: String, _ b: UIButton) -> Bool {
        guard let action = b.menu?.children.compactMap({ $0 as? UIAction }).first(where: { $0.title == title }) else { return false }
        action.performWithSender(b, target: nil)
        return true
    }

    static func tap(_ p: CGPoint, _ window: UIWindow) async {
        _ = await FakePencil.finger([(p, 0)], in: window)
        await wait(0.5)
    }
    static func middle(_ v: UIView) -> CGPoint { v.convert(CGPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil) }

    /// 問名稱的小視窗：看它先填了什麼，打上名稱按確定（name 是 nil：直接確定；cancel：按取消）
    static func answer(_ window: UIWindow, _ name: String?, cancel: Bool = false) async -> String? {
        for _ in 0 ..< 30 {
            await wait(0.1)
            var top = window.rootViewController
            while let next = top?.presentedViewController { top = next }
            guard let alert = top as? UIAlertController, let action = cancel ? alert.actions.first : alert.actions.last else { continue }
            let filled = alert.textFields?.first?.text
            if let name { alert.textFields?.first?.text = name }
            await wait(0.4)
            alert.dismiss(animated: false)
            if let block = action.value(forKey: "handler") {
                unsafeBitCast(block as AnyObject, to: (@convention(block) (UIAlertAction) -> Void).self)(action)
            }
            return filled
        }
        return nil
    }

    static func settled(_ v: NotebookView) async {
        for _ in 0 ..< 600 where v.stashShield != nil { await wait(0.05) }
        await wait(0.7)
    }

    // MARK: 內容

    struct Made { var ring: CGRect; var insideInk: Int; var outInk: Int; var out1: UUID; var a: UUID; var tagRing: CGRect; var ids: [String: UUID] }

    /// 圈裡面：60 筆＋4 筆螢光筆、兩張圖（一張是從筆記本剪過來的）、五個方塊（一個收起來的分支）、一個區塊、一個收合的區塊、一個圖釘；
    /// 圈裡面但固定住的：一個方塊、一個鎖住的區塊。圈外面：10 筆、兩個方塊、一個圖釘
    static func fill(_ v: NotebookView, _ pv: NotePageView) async -> Made {
        guard let seen = v.boardVisibleRect() else { fatalError() }
        let id = pv.page.id, s = pv.bounds.width / max(pv.page.spec.width, 1)
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: seen.minX + x / s, y: seen.minY + y / s) }
        let pen = PKInk(.pen, color: UIColor(red: 0.6, green: 0.85, blue: 1, alpha: 1))
        var strokes: [PKStroke] = []
        for i in 0 ..< 60 {
            let p = at(90 + CGFloat(i % 10) * 20, 560 + CGFloat(i / 10) * 18)
            strokes.append(line(p, CGPoint(x: p.x + 13 / s, y: p.y + 6 / s), pen, 2, wave: 2))
        }
        for i in 0 ..< 4 { strokes.append(line(at(90, 575 + CGFloat(i) * 26), at(250, 575 + CGFloat(i) * 26), PKInk(.marker, color: .systemYellow), 12)) }
        for i in 0 ..< 10 { strokes.append(line(at(600, 400 + CGFloat(i) * 14), at(690, 402 + CGFloat(i) * 14), pen, 2, wave: 3)) }
        pv.replaceSilently(pv.canvas.drawing.withStrokes(strokes), updateBaseline: true)

        var red = ImageBox(file: Store.saveImage(SelfTest.testImage(480, 320, .systemRed), pageID: id) ?? "")
        (red.x, red.y, red.width, red.height) = (at(330, 560).x, at(330, 560).y, 130, 87)
        var cut = ImageBox(file: Store.saveImage(SelfTest.testImage(300, 300, .systemGreen), pageID: id) ?? "")
        (cut.x, cut.y, cut.width, cut.height, cut.above, cut.sourceNotebook) = (at(340, 665).x, at(340, 665).y, 60, 60, true, UUID())
        var hiddenImage = ImageBox(file: Store.saveImage(SelfTest.testImage(200, 200, .systemPurple), pageID: id) ?? "")
        (hiddenImage.width, hiddenImage.height) = (50, 50)

        var inPin = BoardPin(name: "這裡卡住", x: at(420, 690).x, y: at(420, 690).y)
        inPin.group = "疑問"
        let outPin = BoardPin(name: "結論", x: at(620, 300).x, y: at(620, 300).y)
        let title = box("# 邊界條件推導", at(90, 330), size: 26, frame: false)
        let a = box("先假設 V 有限", at(90, 390)), b = box("代入邊界", at(330, 390)), c = box("藏起來的分支", at(330, 450), size: 16)
        var foldedB = b
        foldedB.branchFolded = true
        var go = box("→ 結論", at(90, 450), size: 16)
        go.jump = PageJump(notebook: nil, page: id, pin: outPin.id)
        var stuck = box("固定住的", at(90, 505), size: 16)
        stuck.locked = true
        let out1 = box("已知條件", at(560, 330)), out2 = box("最後的結論", at(560, 620))
        var back = box("→ 卡住的地方", at(560, 700), size: 16)
        back.jump = PageJump(notebook: nil, page: id, pin: inPin.id)
        let frame = BoardFrame(name: "草稿區", x: at(320, 545).x, y: at(320, 545).y, width: 160 / s, height: 190 / s)
        var locked = BoardFrame(name: "鎖住的", x: at(80, 495).x, y: at(80, 495).y, width: 130 / s, height: 40 / s)
        locked.locked = true
        var shut = BoardFrame(name: "收合的", x: at(240, 480).x, y: at(240, 480).y, width: 80 / s, height: 40 / s)
        shut.stash = FrameStash(originX: shut.x, originY: shut.y, drawing: PKDrawing(strokes: [line(at(245, 485), at(300, 500), pen, 2)]).dataRepresentation())
        (hiddenImage.x, hiddenImage.y) = (shut.x, shut.y)
        shut.stash?.images = [hiddenImage]
        v.model.setImages([red, cut], pageID: id)
        pv.syncImages([red, cut])
        let texts = [title, a, foldedB, c, go, stuck, out1, out2, back]
        v.model.setTexts(texts, pageID: id)
        pv.syncTexts(texts)
        var cross = BoxLink(from: out1.id, fromSide: 3, to: a.id, toSide: 1)
        cross.label = "代入"
        let links = [BoxLink(from: a.id, fromSide: 1, to: b.id, toSide: 3), BoxLink(from: b.id, fromSide: 2, to: c.id, toSide: 0), cross,
                     BoxLink(from: out1.id, fromSide: 3, to: b.id, toSide: 1), BoxLink(from: a.id, fromSide: 2, to: out2.id, toSide: 3),
                     BoxLink(from: out1.id, fromSide: 2, to: out2.id, toSide: 0)]
        v.model.setLinks(links, pageID: id)
        pv.syncLinks(links)
        v.setBoardMarks(frames: [frame, locked, shut], pins: [inPin, outPin])
        await wait(2)
        v.clearHistory()
        return Made(ring: CGRect(x: 66, y: 300, width: 440, height: 450), insideInk: 64, outInk: 10, out1: out1.id, a: a.id, tagRing: .zero,
                    ids: ["title": title.id, "b": b.id, "c": c.id, "go": go.id, "stuck": stuck.id, "out2": out2.id, "back": back.id, "frame": frame.id,
                          "locked": locked.id, "shut": shut.id, "in": inPin.id, "out": outPin.id, "red": red.id, "cut": cut.id])
    }

    // MARK: stash

    private static func stash(_ library: LibraryModel, _ v: NotebookView, _ pv: NotePageView) async {
        guard let window = v.window else { return }
        let id = pv.page.id, m = await fill(v, pv)
        PenBoxModel.shared.select(.lasso)
        guard let before = now(v) else { return }
        let was = pv.canvas.drawing.strokes.prefix(64).map(\.renderBounds)

        // 1. 套索 → 工具列的按鈕 → 取消：什麼都不變
        v.selfTestLasso(m.ring)
        await wait(0.4)
        guard let editor = v.shapeEditor, let b = button("收起來", in: window) else { return say(false, "套索工具列沒有「收起來」") }
        say(window.bounds.contains(b.convert(b.bounds, to: nil)), "工具列最後一顆（\(b.menu?.children.map(\.title).joined(separator: "／") ?? "沒有選單")），在畫面裡（\(Int(middle(b).x)),\(Int(middle(b).y))）")
        let c = v.stashContent(editor.picked, on: pv)
        say(c.strokes.count == 64 && c.images.count == 2 && c.texts.count == 5 && c.links.count == 2 && c.pins.count == 1 && Set(c.frames.map(\.name)) == ["草稿區", "收合的"],
            "圈到的：\(c.summary)、\(c.links.count) 條連線（收起來的分支也在，固定住的方塊、鎖住的區塊不在）")
        say(choose("收進子白板", b), "選單裡選「收進子白板」")
        let filled = await answer(window, nil, cancel: true)
        await wait(0.5)
        say(filled == "草稿區", "問名稱，先填好「\(filled ?? "沒有跳出來")」")
        say(now(v) == before && v.stashShield == nil && v.shapeEditor === editor, "按取消：什麼都沒變，選取框還在")
        var plain = c
        plain.frames = []
        say(NotebookView.stashName(plain) == "邊界條件推導", "沒有區塊時先填標題那一行：「\(NotebookView.stashName(plain))」")
        plain.texts = []
        print("　　都沒有時：「\(NotebookView.stashName(plain))」")

        // 2. 存不進去：外面不變、沒有留下做到一半的白板
        let count = library.library.notebooks.count
        StashTest.fail("假裝空間不夠")
        say(choose("收進子白板", b), "選單裡選「收進子白板」")
        _ = await answer(window, "存不進去")
        await settled(v)
        StashTest.fail(nil)
        say(now(v) == before && library.library.notebooks.count == count, "存不進去：外面完全沒變，沒有多一張白板")

        // 3. 真的收
        if v.shapeEditor == nil { v.selfTestLasso(m.ring); await wait(0.4) }
        guard let again = button("收起來", in: window) else { return say(false, "失敗之後選取框不見了") }
        _ = choose("收進子白板", again)
        _ = await answer(window, "推導草稿")
        await settled(v)
        guard let sub = library.library.notebooks.first(where: { $0.title == "推導草稿" }), let after = now(v) else { return say(false, "沒有新的白板：\(StashTest.why)") }
        say(sub.isBoard == true && sub.boardID == v.model.meta.id && !library.items(in: nil).contains(ItemRef.notebook(sub.id)), "新的白板放在這張白板裡，首頁不列")
        print("　　主執行緒：開始 \(Int(StashTest.prepareMs)) 毫秒、拿掉 \(Int(StashTest.commitMs)) 毫秒，全部 \(Int(StashTest.totalMs)) 毫秒（\(StashTest.steps)）")
        let tags = after.images.filter(\.isTag)
        say(after.ink.count == 10 && Array(before.ink.suffix(10)) == after.ink, "外面剩 \(after.ink.count) 筆（圈外的 10 筆）")
        say(tags.count == 1 && after.images.count == 1, "原位一個小標籤「\(tags.first?.caption ?? "")」\(Int(tags.first?.width ?? 0))×\(Int(tags.first?.height ?? 0))")
        guard let tag = tags.first else { return }
        say(Set(after.texts.map(\.id)) == [m.out1, m.ids["out2"]!, m.ids["back"]!, m.ids["stuck"]!], "外面剩四個方塊（固定住的留著）")
        say(after.frames.map(\.name) == ["鎖住的"] && after.pins.map(\.name) == ["結論"], "外面剩鎖住的區塊、圈外的圖釘")
        let tied = after.links.filter { $0.from == tag.id || $0.to == tag.id }
        say(after.links.count == 3 && tied.count == 2 && tied.contains { $0.from == m.out1 && $0.label == "代入" && $0.fromSide == 3 && $0.toSide == 1 }
            && tied.contains { $0.to == m.ids["out2"]! }, "跨過去的連線改接到小標籤（已知條件的兩條併成一條、字還在；最後的結論一條），外面那條沒動：共 \(after.links.count) 條")
        let backJump = after.texts.first { $0.id == m.ids["back"]! }?.jump
        say(backJump?.notebook == sub.id && backJump?.pin == m.ids["in"]!, "外面跳到圖釘的捷徑改指到子白板")
        say(!ClipSync.removed.contains(m.ids["cut"]!), "從筆記本剪過來的圖沒有被當成刪掉")

        // 4. 子白板裡面
        Store.finishPendingSaves()
        let data = Store.peekNotebook(sub.id)
        guard let page = data.rows.first?.pages.first else { return say(false, "子白板沒有頁") }
        let ink = Store.loadDrawing(page.id).strokes
        let dx = (page.texts?.first { $0.id == m.a }?.x ?? 0) - (before.texts.first { $0.id == m.a }?.x ?? 0)
        let dy = (page.texts?.first { $0.id == m.a }?.y ?? 0) - (before.texts.first { $0.id == m.a }?.y ?? 0)
        let g = PaperRenderer.gridUnit
        // 螢光筆存檔讀回來會排到最下面：照寫的時間排好再比
        let saved = ink.sorted { $0.path.creationDate < $1.path.creationDate }
        say(saved.count == 64 && zip(saved, was).allSatisfy { abs($0.renderBounds.minX - dx - $1.minX) <= 1.01 && abs($0.renderBounds.minY - dy - $1.minY) <= 1.01 },
            "子白板 \(ink.count) 筆，相對位置一樣")
        say(abs((dx / g).rounded() - dx / g) < 0.001 && abs((dy / g).rounded() - dy / g) < 0.001, "移了整格（\(Int((dx / g).rounded())),\(Int((dy / g).rounded()))），格線對得上")
        say(Set((page.texts ?? []).map(\.id)) == Set(c.texts.map(\.id)) && Set((page.links ?? []).map(\.id)) == Set(c.links.map(\.id)), "子白板 \(page.texts?.count ?? 0) 個方塊、\(page.links?.count ?? 0) 條連線")
        let files = (page.images ?? []).map(\.file) + (data.frames ?? []).compactMap(\.stash).flatMap { $0.images.map(\.file) }
        say(files.count == 3 && files.allSatisfy { Store.exists(Store.imagesDir(page.id).appendingPathComponent($0)) }, "圖檔 \(files.count) 個都在子白板的資料夾裡（收合的區塊裡那張也在）")
        say(data.frames?.count == 2 && data.pins?.map(\.name) == ["這裡卡住"] && data.pins?.first?.group == "疑問", "子白板 \(data.frames?.count ?? 0) 個區塊、\(data.pins?.count ?? 0) 個圖釘")
        let goJump = page.texts?.first { $0.id == m.ids["go"]! }?.jump
        say(goJump?.notebook == v.model.meta.id && goJump?.pin == m.ids["out"]!, "裡面跳到外面圖釘的捷徑還是回主白板")
        say(page.spec.width == 15 * 842 && page.spec.height == 30 * 595 && page.paperStyle == pv.page.paperStyle, "大小 \(Int(page.spec.width))×\(Int(page.spec.height))，紙跟外面一樣")

        // 5. 沒動過 → 上一步、重做
        v.history.undo()
        await wait(1.2)
        say(now(v) == before, "上一步：外面跟收進去之前完全一樣")
        say(library.notebook(sub.id)?.deletedAt != nil, "子白板沒動過：移到最近刪除")
        v.history.redo()
        await wait(1.2)
        say(now(v) == after && library.notebook(sub.id)?.deletedAt == nil && library.notebook(sub.id)?.boardID == v.model.meta.id, "重做：又收進去，子白板回來了")

        // 6. 點小標籤打開，寫新的 → 上一步：新的還在
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let spot = pv.convert(CGPoint(x: (tag.x + tag.width / 2) * s, y: (tag.y + tag.height / 2) * s), to: nil)
        await tap(spot, window)
        await wait(3)
        guard let w = view(sub.id), let wpv = w.boardPV, let there = w.boardVisibleRect() else { return say(false, "點小標籤沒有打開子白板") }
        let whole = c.bounds.offsetBy(dx: dx, dy: dy)
        say(w.model.embedded && there.insetBy(dx: -2, dy: -2).contains(whole), "點一下小標籤：浮動視窗打開，整坨都看得到（看得到 \(Int(there.width))×\(Int(there.height))，內容 \(Int(whole.width))×\(Int(whole.height))）")
        let mark = CGPoint(x: whole.midX, y: whole.maxY + 20)
        wpv.setDrawingRecorded(wpv.canvas.drawing.addingStrokes([line(mark, CGPoint(x: mark.x + 80, y: mark.y), PKInk(.pen, color: .systemPink), 3, wave: 4)]))
        await wait(0.3)                                      // 還沒存檔就按外面的上一步
        v.history.undo()
        await wait(1.5)
        say(now(v) == before, "寫了新的再按外面的上一步：外面照原樣回來")
        say(library.notebook(sub.id)?.deletedAt == nil && Store.loadDrawing(page.id).strokes.count == 65, "子白板留著，新的那一筆還在（\(Store.loadDrawing(page.id).strokes.count) 筆）")
        v.history.redo()
        await wait(1.5)
        say(now(v)?.ink.count == 10 && Store.loadDrawing(page.id).strokes.count == 65, "重做：外面又收起來，裡面 65 筆沒少")

        // 7. 裡面拿掉一個方塊 → 上一步 → 重做：不能讓東西兩邊都沒有
        v.history.undo()
        await wait(1.2)
        if let w = view(sub.id), let wpv = w.boardPV {
            w.setTextsRecorded(w.model.texts(of: page.id).filter { $0.id != m.ids["b"]! }, pageID: page.id)
            _ = wpv
        }
        await wait(0.3)
        v.history.redo()
        await wait(1.5)
        say(now(v) == before, "裡面少了一個方塊時重做：自己退回來，外面的都還在")
        say(library.notebook(sub.id)?.deletedAt == nil, "子白板也還在")

        // 8. 再收一次、改名、存檔讀回來
        NotebookView.closeWindows(of: sub.id)
        await wait(1)
        say(view(sub.id) == nil, "視窗關得掉")
        v.selfTestLasso(m.ring)
        await wait(0.4)
        if let e = v.shapeEditor { v.stash(e.picked, name: "推導草稿") }
        await settled(v)
        guard let new = now(v)?.images.first(where: \.isTag), let link = new.link, let named = library.notebook(link) else { return say(false, "第二次收不進去") }
        say(link != sub.id && named.title == "推導草稿 2", "同名的自動加 2：「\(named.title)」，小標籤「\(new.caption ?? "")」")
        v.renameTag(named, to: "球形電容的邊界條件，第一次的想法")
        await wait(0.6)
        let long = now(v)?.images.first(where: \.isTag)
        say(library.notebook(link)?.title == "球形電容的邊界條件，第一次的想法" && long?.caption == library.notebook(link)?.title && (long?.width ?? 0) > new.width + 40,
            "改名：白板跟著改，小標籤變寬（\(Int(new.width)) → \(Int(long?.width ?? 0))）")
        v.flushAll()
        Store.finishPendingSaves()
        let disk = (try? Data(contentsOf: Store.notebookURL(v.model.meta.id))).flatMap { try? JSONDecoder().decode(NotebookData.self, from: $0) }
        say(disk?.rows.first?.pages.first?.images?.first(where: \.isTag)?.caption == long?.caption && Store.loadDrawing(id).strokes.count == 10, "存檔讀回來：小標籤在、外面 10 筆")

        // 9. 太大的：子白板自動加大
        let big = NotebookView.stashBoardSize(for: CGRect(x: 0, y: 0, width: 20000, height: 3000))
        say(big.width >= 22400 && big.height == 30 * 595, "圈的東西寬 20000：子白板自動變成 \(Int(big.width))×\(Int(big.height))")
        v.selfTestLasso(CGRect(x: 0, y: 0, width: 1, height: 1))
        v.dismissShapeEditor()
    }

    // MARK: stashlook

    private static func look(_ library: LibraryModel, _ v: NotebookView, _ pv: NotePageView) async {
        guard let window = v.window else { return }
        let m = await fill(v, pv)
        PenBoxModel.shared.select(.lasso)
        v.selfTestLasso(m.ring)
        await wait(0.6)
        guard let e = v.shapeEditor else { return say(false, "套索沒有選到") }
        var shots: [UIImage] = []
        let k: CGFloat = 0.32
        func shoot() {
            shots.append(UIGraphicsImageRenderer(size: CGSize(width: 560 * k, height: 520 * k)).image { _ in
                window.drawHierarchy(in: CGRect(x: -40 * k, y: -320 * k, width: window.bounds.width * k, height: window.bounds.height * k), afterScreenUpdates: false)
            })
        }
        shoot()
        StashTest.slow = 12
        v.stash(e.picked, name: "邊界條件推導")
        for _ in 0 ..< 200 where v.stashShield != nil { await wait(0.05) }
        for _ in 0 ..< 11 { shoot(); await wait(0.62) }
        StashTest.slow = 1
        shoot()
        guard let tag = v.model.images(of: pv.page.id).first(where: \.isTag), let link = tag.link else { return say(false, "沒有收進去：\(StashTest.why)") }
        SelfTest.windowFrame = CGRect(x: 30, y: 640, width: 520, height: 420)
        v.openTag(tag)
        await wait(3.5)
        say(view(link) != nil, "子白板打開了")
        // 選取小標籤：看工具列
        let sheet = UIView(frame: CGRect(x: 0, y: 110, width: window.bounds.width, height: 0))
        for (i, shot) in shots.enumerated() {
            let iv = UIImageView(image: shot)
            iv.frame = CGRect(x: 4 + CGFloat(i % 4) * (shot.size.width + 4), y: CGFloat(i / 4) * (shot.size.height + 4), width: shot.size.width, height: shot.size.height)
            iv.layer.borderWidth = 1
            iv.layer.borderColor = UIColor.systemYellow.cgColor
            sheet.addSubview(iv)
        }
        window.addSubview(sheet)
    }

    /// 停在那個畫面給截圖看
    private static func still(_ library: LibraryModel, _ v: NotebookView, _ pv: NotePageView) async {
        guard let window = v.window else { return }
        let m = await fill(v, pv)
        PenBoxModel.shared.select(.lasso)
        v.selfTestLasso(m.ring)
        await wait(0.5)
        guard let e = v.shapeEditor, let b = button("收起來", in: window) else { return say(false, "套索沒有選到") }
        if SelfTest.scene == "stashask" {
            say(choose("收進子白板", b), "選單裡選「收進子白板」")
            return await wait(1.5)
        }
        v.stash(e.picked, name: "邊界條件推導")
        await settled(v)
        guard let tag = v.model.images(of: pv.page.id).first(where: \.isTag) else { return say(false, "沒有收進去：\(StashTest.why)") }
        v.selectImage(tag, on: pv)
        await wait(0.8)
        say(v.selfTestImageBar.map { window.bounds.contains($0) } ?? false, "選取小標籤：工具列在畫面裡（\(v.selfTestImageBar.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))×\(Int($0.height))" } ?? "沒有")）")
    }

    // MARK: stashmany

    /// 主執行緒最久停多久：畫面每一格來一次，隔最久的那一次
    final class Gap: NSObject {
        private var link: CADisplayLink?
        private var last: CFTimeInterval = 0
        private(set) var worst: Double = 0
        func start() {
            worst = 0
            last = CACurrentMediaTime()
            link = CADisplayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
        }
        @objc private func tick() {
            let t = CACurrentMediaTime()
            worst = max(worst, (t - last) * 1000)
            last = t
        }
        func stop() -> Int { link?.invalidate(); link = nil; return Int(worst) }
    }

    private static func many(_ library: LibraryModel, _ v: NotebookView, _ pv: NotePageView) async {
        let gap = Gap()
        for n in [1000, 3000, 8000] {
            guard let seen = v.boardVisibleRect() else { return }
            let r = seen.insetBy(dx: seen.width * 0.15, dy: seen.height * 0.2)
            let inside = BoardTileCheck.makeStrokes(count: n, markers: n / 50, origin: CGPoint(x: r.minX, y: r.minY), spread: r.size, seed: UInt64(n))
            let outside = BoardTileCheck.makeStrokes(count: 2000, markers: 0, origin: CGPoint(x: seen.minX, y: seen.maxY + 400), spread: CGSize(width: 1500, height: 900), seed: 77)
            pv.replaceSilently(pv.canvas.drawing.withStrokes(outside + inside), updateBaseline: true)
            v.model.setImages([], pageID: pv.page.id)
            pv.syncImages([])
            v.clearHistory()
            await wait(3)
            let total = outside.count + inside.count
            gap.start()
            await wait(1)
            let idle = gap.stop()
            let pick = StashPick(strokes: Array(outside.count ..< total), images: [], texts: [], lasso: nil)
            gap.start()
            v.stash(pick, name: "\(n) 筆")
            await settled(v)
            let worst = gap.stop()
            guard let link = v.model.images(of: pv.page.id).first(where: \.isTag)?.link, let page = Store.peekNotebook(link).rows.first?.pages.first else {
                say(false, "\(n) 筆：沒有收進去：\(StashTest.why)")
                continue
            }
            let left = pv.canvas.drawing.strokes.count, there = Store.loadDrawing(page.id).strokes.count
            say(left == outside.count && there == inside.count, "\(inside.count) 筆收進去：外面剩 \(left)、裡面 \(there)")
            print("　　主執行緒最久停 \(worst) 毫秒（放著不動時 \(idle)）；開始 \(Int(StashTest.prepareMs))、拿掉 \(Int(StashTest.commitMs)) 毫秒，全部 \(Int(StashTest.totalMs)) 毫秒（\(StashTest.steps)）")
            gap.start()
            let t = CACurrentMediaTime()
            v.history.undo()
            let undo = Int((CACurrentMediaTime() - t) * 1000)
            await wait(2)
            say(pv.canvas.drawing.strokes.count == total && library.notebook(link)?.deletedAt != nil, "上一步：\(pv.canvas.drawing.strokes.count) 筆都回來，子白板進最近刪除")
            print("　　上一步那一下 \(undo) 毫秒，最久停 \(gap.stop()) 毫秒")
        }
    }

    // MARK: stashclip

    private static func clip(_ library: LibraryModel, _ v: NotebookView, _ pv: NotePageView) async {
        guard let window = v.window else { return }
        let m = await fill(v, pv)
        PenBoxModel.shared.select(.lasso)
        SelfTest.windowFrame = CGRect(x: 20, y: 620, width: 640, height: 460)
        v.selfTestLasso(CGRect(x: 300, y: 540, width: 200, height: 200))                    // 只收右下那一塊（圖、區塊）
        await wait(0.4)
        guard let e = v.shapeEditor else { return say(false, "套索沒有選到") }
        v.stash(e.picked, name: "剪貼用")
        await settled(v)
        guard let tag = v.model.images(of: pv.page.id).first(where: \.isTag), let link = tag.link else { return say(false, "沒有收進去：\(StashTest.why)") }
        v.openTag(tag)
        await wait(3)
        guard let w = view(link), let wpv = w.boardPV, w.model.embedded else { return say(false, "子白板的視窗沒有打開") }
        func count(_ x: NotebookView) -> [Int] { guard let b = now(x) else { return [] }; return [b.ink.count, b.images.count, b.texts.count, b.links.count] }
        func linked(_ x: NotebookView, _ p: NotePageView) -> Bool {
            let ids = Set(x.model.texts(of: p.page.id).map(\.id)).union(x.model.images(of: p.page.id).map(\.id))
            return x.model.links(of: p.page.id).allSatisfy { ids.contains($0.from) && ids.contains($0.to) }
        }

        // 主白板拷貝 → 視窗貼上（筆跡、兩個方塊、連線）
        let was = count(w), home = count(v)
        v.selfTestLasso(CGRect(x: 66, y: 320, width: 430, height: 240))
        await wait(0.4)
        guard let one = v.shapeEditor else { return say(false, "主白板第二次套索沒有選到") }
        let picked = one.picked
        one.perform(NSSelectorFromString("copyTapped"))
        await wait(0.3)
        let lines0 = NotebookView.clipLinks.count
        w.pasteClipboard(at: CGPoint(x: w.bounds.midX, y: w.bounds.midY))
        await wait(1)
        let mid = count(w)
        say(mid[2] - was[2] == picked.texts.count && picked.texts.count >= 3 && mid[3] - was[3] == lines0 && lines0 >= 1 && linked(w, wpv), "主白板 → 視窗：方塊 \(was[2])→\(mid[2])、連線 \(was[3])→\(mid[3])，線接在新的方塊上")
        say(count(v) == home, "拷貝不會動到主白板")
        w.history.undo()
        await wait(0.8)
        say(count(w) == was, "視窗的上一步：一次全部拿掉")
        w.history.redo()
        await wait(0.8)
        say(count(w) == mid, "重做：又回來")

        // 視窗剪下 → 主白板貼上（筆跡、圖、方塊、連線）
        wpv.setDrawingRecorded(wpv.canvas.drawing.addingStrokes([line(CGPoint(x: wpv.page.spec.width / 2 - 60, y: wpv.page.spec.height / 2), CGPoint(x: wpv.page.spec.width / 2 + 60, y: wpv.page.spec.height / 2 + 10), PKInk(.pen, color: .systemPink), 3, wave: 5)]))
        await wait(0.5)
        w.dismissShapeEditor()
        w.selfTestLasso(w.bounds.insetBy(dx: 4, dy: 4))
        await wait(0.4)
        guard let two = w.shapeEditor else { return say(false, "視窗裡套索沒有選到") }
        let took = two.picked, took2 = [took.strokes.count, took.images.count, took.texts.count]
        let had = count(w), out = count(v)
        two.perform(NSSelectorFromString("cutTapped"))
        await wait(0.6)
        let cutLinks = NotebookView.clipLinks.count
        let left = count(w)
        say(took2.allSatisfy { $0 > 0 } && left[0] == had[0] - took2[0] && left[1] == had[1] - took2[1] && left[2] == had[2] - took2[2], "視窗裡剪下：筆跡、圖、方塊少了 \(took2)")
        v.pasteClipboard(at: CGPoint(x: 560, y: 300))
        await wait(1)
        let got = count(v)
        say(got[0] == out[0] + took2[0] && got[1] == out[1] + took2[1] && got[2] == out[2] + took2[2] && got[3] == out[3] + cutLinks && linked(v, pv), "視窗 → 主白板：筆跡、圖、方塊、連線 \(out) → \(got)")
        let files = v.model.images(of: pv.page.id).map(\.file)
        Store.finishPendingSaves()
        say(files.allSatisfy { Store.exists(Store.imagesDir(pv.page.id).appendingPathComponent($0)) }, "貼過來的圖檔都在主白板的資料夾")

        // 小標籤也能拷貝到別張白板
        v.dismissShapeEditor()
        v.model.setImages(v.model.images(of: pv.page.id), pageID: pv.page.id)
        NotebookView.clipImages = Store.loadImage(tag.file, pageID: pv.page.id).map { [(tag, $0)] } ?? []
        NotebookView.clipTexts = []
        NotebookView.clipLinks = []
        w.pasteClipboard(at: CGPoint(x: 120, y: 120))
        await wait(0.8)
        say(w.model.images(of: wpv.page.id).contains { $0.isTag && $0.link == link && $0.id != tag.id }, "小標籤貼到別張白板還是小標籤")

        // 複製一份：連線也多一條
        v.selfTestLasso(CGRect(x: 66, y: 320, width: 430, height: 240))
        await wait(0.4)
        let n = count(v)
        v.shapeEditor?.perform(NSSelectorFromString("duplicateTapped"))
        await wait(0.8)
        print("　　複製一份：\(n) → \(count(v))")
        say(count(v)[2] > n[2] && count(v)[3] > n[3] && linked(v, pv), "複製一份：方塊、連線都多了")
        _ = (window, m)
    }

    // MARK: inkdash

    private static func dash(_ v: NotebookView, _ pv: NotePageView) async {
        guard let window = v.window, let seen = v.boardVisibleRect() else { return }
        let id = pv.page.id, s = pv.bounds.width / max(pv.page.spec.width, 1)
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: seen.minX + x / s, y: seen.minY + y / s) }
        func screen(_ p: CGPoint) -> CGPoint { pv.convert(CGPoint(x: p.x * s, y: p.y * s), to: nil) }
        let blue = PKInk(.pen, color: UIColor(red: 0.45, green: 0.72, blue: 1, alpha: 1)), yellow = PKInk(.marker, color: .systemYellow)
        var strokes = [line(at(80, 330), at(330, 330), blue, 3)]
        var y: CGFloat = 400
        for (ink, w) in [(blue, CGFloat(2)), (blue, 5), (yellow, 18)] {
            for kind in InkDash.allCases { strokes.append(kind.apply(line(at(80, y), at(330, y), ink, w))); y += w > 10 ? 34 : 24 }
            y += 12
        }
        let ring = (0 ... 72).map { i -> PKStrokePoint in
            let t = CGFloat(i) / 72 * 2 * .pi, p = at(500 + cos(t) * 90, 480 + sin(t) * 60)
            return PKStrokePoint(location: p, timeOffset: Double(i) * 0.01, size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        strokes.append(PKStroke(ink: blue, path: PKStrokePath(controlPoints: ring, creationDate: Date())))
        pv.replaceSilently(pv.canvas.drawing.withStrokes(strokes), updateBaseline: true)
        v.clearHistory()
        await wait(1)
        func kind(_ i: Int) -> InkDash { InkDash.of(pv.canvas.drawing.strokes[i]) }
        func parts(_ i: Int) -> Int {                                  // 看得到幾段
            var n = 0
            pv.canvas.drawing.strokes[i].mask?.cgPath.applyWithBlock { if $0.pointee.type == .closeSubpath { n += 1 } }
            return n
        }
        PenBoxModel.shared.select(.lasso)

        // 長按選取那條直線：工具列有「線的樣子」
        v.showSelection(on: pv, indices: [0], allowLine: true)
        await wait(0.4)
        guard let e = v.shapeEditor, let b = button("線的樣子", in: window) else { return say(false, "選到直線，工具列沒有「線的樣子」") }
        say(window.bounds.contains(b.convert(b.bounds, to: nil)), "選到直線：工具列有「線的樣子」")
        e.setDash(.dashed)
        await wait(0.3)
        let short = parts(0)
        say(kind(0) == .dashed && v.shapeEditor === e, "換成虛線（\(short) 段），還選著")

        // 拖右邊那一端拉長：段數變多，每一段不變長
        let from = screen(at(330, 330)), to = screen(at(560, 330))
        let path = (0 ... 12).map { i in (CGPoint(x: from.x + (to.x - from.x) * CGFloat(i) / 12, y: from.y), 0.03) }
        _ = await FakePencil.finger(path, in: window)
        await wait(0.5)
        let long = pv.canvas.drawing.strokes[0].renderBounds.width * s
        say(kind(0) == .dashed && long > 400 && parts(0) > short + short / 2, "拖一端拉長（\(Int(long)) 點）：還是虛線，\(short) → \(parts(0)) 段")
        // 換成點線、換回實線
        e.setDash(.dotted)
        await wait(0.2)                                      // 不隔開的話，同一個事件裡的會併成一步上一步
        say(kind(0) == .dotted, "換成點線（\(parts(0)) 點）")
        e.setDash(.solid)
        await wait(0.2)
        say(kind(0) == .solid && pv.canvas.drawing.strokes[0].mask == nil, "換回實線：遮罩拿掉了")
        e.setDash(.dashDot)
        v.dismissShapeEditor()
        await wait(0.3)
        for (i, want) in [InkDash.solid, .dotted, .dashed].enumerated() {
            v.history.undo()
            await wait(0.4)
            say(kind(0) == want, "上一步 \(i + 1)：回到\(want.name)")
        }
        for want in [InkDash.dotted, .solid, .dashDot] { v.history.redo(); await wait(0.4); say(kind(0) == want, "重做：\(want.name)") }
        v.dismissShapeEditor()

        // 整批搬、拷貝貼上、存檔讀回來：每一條的樣子都一樣
        let kinds = pv.canvas.drawing.strokes.map { InkDash.of($0) }
        v.selfTestLasso(CGRect(x: 60, y: 380, width: 300, height: 400))
        await wait(0.4)
        guard let group = v.shapeEditor else { return say(false, "套索沒有選到") }
        say(group.indices.count == 12 && button("線的樣子", in: window) != nil, "圈到 \(group.indices.count) 條直線：也可以一起換")
        group.perform(NSSelectorFromString("copyTapped"))
        await wait(0.2)
        v.pasteClipboard(at: CGPoint(x: 560, y: 720))
        await wait(0.6)
        let pasted = pv.canvas.drawing.strokes.suffix(12).map { InkDash.of($0) }
        say(pv.canvas.drawing.strokes.count == 26 && pasted == Array(kinds[1 ... 12]), "拷貝貼上：12 條的樣子都一樣")
        v.dismissShapeEditor()
        v.flushAll()
        Store.finishPendingSaves()
        // 螢光筆讀回來會排到最下面，所以照位置排好再比
        func looks(_ list: [PKStroke]) -> [String] { list.map { "\(Int($0.renderBounds.minX)),\(Int($0.renderBounds.minY)) \(InkDash.of($0).name)" }.sorted() }
        let disk = looks(Store.loadDrawing(id).strokes), screenNow = looks(pv.canvas.drawing.strokes)
        say(disk == screenNow, "存檔讀回來：每一條的樣子都一樣")
        if disk != screenNow { print("　　檔案 \(disk)\n　　畫面 \(screenNow)") }

        // 圓：單獨一筆也可以；兩個彎的一起選就沒有這顆按鈕
        v.showSelection(on: pv, indices: [13])
        await wait(0.3)
        v.shapeEditor?.setDash(.dashed)
        say(kind(13) == .dashed && parts(13) > 8, "圓換成虛線（\(parts(13)) 段）")
        v.dismissShapeEditor()

        // 停在選單打開
        v.showSelection(on: pv, indices: [0], allowLine: true)
        await wait(0.5)
        if let b = button("線的樣子", in: window) { b.performPrimaryAction() }
        await wait(1.5)
    }
}
