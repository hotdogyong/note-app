import PencilKit
import SwiftUI
import UIKit

// PackSelfTest.swift（v12.19.0）：收起來（BoardPack.swift）、換白板時角落的圖示。平常使用時什麼都不會做。內容都是程式做的。
//   pack：選單、問名稱、收、原地看（假的手指點）、點旁邊收、攤回逐項核對、上一步、重做、搬走再攤、拷貝、貼到別張白板、收進子白板、存檔讀回來、改名、捷徑
//   packlook：打開、收回去的動畫放慢拍幾格；packopen：停在打開的樣子（有很長的方塊）；packmenu：停在選單打開
//   packmany：1000、3000 筆，主執行緒停多久；太多筆要提示
//   tabswap：兩張白板換來換去，右下角的隨手記把手有沒有亂跑（以前的做法也量一次）

@MainActor
enum PackSelfTest {
    static let scenes: Set<String> = ["pack", "packlook", "packopen", "packmenu", "packmany", "tabswap", "packdisk", "packsave", "packback"]
    typealias S = StashSelfTest

    private static var lines: [String] = []
    static func say(_ ok: Bool, _ text: String) {
        lines.append((ok ? "對：" : "不對：") + text)
        print(lines.last ?? "")
    }
    static func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    static func run(_ library: LibraryModel) {
        Task { @MainActor in
            if SelfTest.scene == "packback" { await back(library); return finish() }          // 裝過舊版再回來（PackDiskSelfTest.swift）
            let meta = library.addBoard(in: nil, title: SelfTest.scene == "packsave" ? "相容測試" : "主白板", width: 60 * 842, height: 60 * 595)
            library.openNotebook = library.notebook(meta.id) ?? meta
            await wait(4)
            guard let v = S.view(meta.id), let pv = v.boardPV, v.boardVisibleRect() != nil else { return SelfTest.show("不對：白板沒有打開\n[場景結果]") }
            let pens = PenBoxModel.shared
            pens.minimized = false
            pens.dock = .trailing
            switch SelfTest.scene {
            case "pack": await pack(library, v, pv)
            case "packmany": await many(v, pv)
            case "tabswap": await swap(library, meta)
            case "packdisk": await disk(library, v, pv)
            case "packsave": await save(library, v, pv)
            default: await look(v, pv)
            }
            finish()
        }
    }

    private static func finish() {
        let bad = lines.filter { $0.hasPrefix("不對") }
        print("====== 結果：\(lines.count) 項，不對的 \(bad.count) 項")
        print(bad.joined(separator: "\n"))
        print(StackGauge.text)
        print("[場景結果]")
    }

    // MARK: 共用

    static func label(_ v: NotebookView) -> ImageBox? { v.boardPV.flatMap { pv in v.model.images(of: pv.page.id).last { $0.pack != nil } } }

    /// 小標籤中間在畫面的哪裡
    private static func spot(_ v: NotebookView, _ tag: ImageBox) -> CGPoint {
        guard let view = v.boardPV?.imageViews[tag.id] else { return .zero }
        return S.middle(view)
    }

    static func ready(_ v: NotebookView) async -> PackPeek? {
        for _ in 0 ..< 300 {
            if let p = v.packPeek, p.isReady { return p }
            await wait(0.05)
        }
        return v.packPeek
    }

    /// 兩邊的東西一不一樣（順序不管；移了多少）。空的＝一樣
    static func differ(_ a: S.Board, _ aInk: [PKStroke], _ b: S.Board, _ bInk: [PKStroke], dx: CGFloat = 0, dy: CGFloat = 0) -> String {
        var out: [String] = []
        func byTime(_ s: [PKStroke]) -> [PKStroke] { s.sorted { $0.path.creationDate < $1.path.creationDate } }
        let x = byTime(aInk), y = byTime(bInk)
        // 圈裡的移了 dx、dy，圈外的不動
        func near(_ p: PKStroke, _ q: PKStroke, _ dx: CGFloat, _ dy: CGFloat) -> Bool {
            abs(p.renderBounds.minX + dx - q.renderBounds.minX) <= 1.01 && abs(p.renderBounds.minY + dy - q.renderBounds.minY) <= 1.01
        }
        if x.count != y.count || !zip(x, y).allSatisfy({ near($0, $1, dx, dy) || near($0, $1, 0, 0) }) { out.append("筆跡 \(x.count)／\(y.count)") }
        func moved<T: Equatable>(_ name: String, _ p: [T], _ q: [T], _ id: (T) -> UUID, _ at: (T) -> CGPoint, _ put: (T, CGPoint) -> T) {
            let there = Dictionary(uniqueKeysWithValues: q.map { (id($0), $0) })
            let bad = p.filter { one in
                guard let two = there[id(one)] else { return true }
                let d = CGPoint(x: at(two).x - at(one).x, y: at(two).y - at(one).y)
                let still = abs(d.x) < 0.02 && abs(d.y) < 0.02, together = abs(d.x - dx) < 0.02 && abs(d.y - dy) < 0.02
                return !(still || together) || put(two, at(one)) != one
            }
            if p.count != q.count || !bad.isEmpty { out.append("\(name) \(p.count)／\(q.count)，不一樣的 \(bad.count)") }
        }
        // 哪些筆跡是它的（tie）：收起來、攤回會重新記，另外在 inktiecopy 測（v12.20.0）
        func plain(_ s: [ImageBox]) -> [ImageBox] { s.map { var n = $0; n.tie = nil; return n } }
        func plain(_ s: [TextBox]) -> [TextBox] { s.map { var n = $0; n.tie = nil; return n } }
        moved("圖", plain(a.images), plain(b.images), { $0.id }, { CGPoint(x: $0.x, y: $0.y) }, { var n = $0; n.x = $1.x; n.y = $1.y; return n })
        moved("方塊", plain(a.texts), plain(b.texts), { $0.id }, { CGPoint(x: $0.x, y: $0.y) }, { var n = $0; n.x = $1.x; n.y = $1.y; return n })
        moved("區塊", a.frames, b.frames, { $0.id }, { CGPoint(x: $0.x, y: $0.y) }, { var n = $0; n.x = $1.x; n.y = $1.y; return n })
        moved("圖釘", a.pins, b.pins, { $0.id }, { CGPoint(x: $0.x, y: $0.y) }, { var n = $0; n.x = $1.x; n.y = $1.y; return n })
        if a.links != b.links { out.append("連線 \(a.links.count)／\(b.links.count)") }
        return out.joined(separator: "、")
    }

    // MARK: pack

    private static func pack(_ library: LibraryModel, _ v: NotebookView, _ pv: NotePageView) async {
        guard let window = v.window else { return }
        let id = pv.page.id, m = await S.fill(v, pv)
        PenBoxModel.shared.select(.lasso)
        guard let before = S.now(v) else { return }
        let beforeInk = pv.canvas.drawing.strokes, books = library.library.notebooks.count

        // 1. 套索 → 選單 → 問名稱 → 收
        v.selfTestLasso(m.ring)
        await wait(0.4)
        guard let b = S.button("收起來", in: window) else { return say(false, "套索工具列沒有「收起來」") }
        say(b.menu?.children.map(\.title) == ["收起來", "收進子白板"] && b.showsMenuAsPrimaryAction, "工具列最後一顆是選單：收起來、收進子白板")
        _ = S.choose("收起來", b)
        let filled = await S.answer(window, "推導過程")
        await wait(1)
        say(filled == "草稿區", "問名稱，先填好「\(filled ?? "沒有跳出來")」")
        guard let after = S.now(v), let tag = label(v), let pack = tag.pack else { return say(false, "沒有收起來") }
        let afterInk = pv.canvas.drawing.strokes
        say(after.ink.count == 10 && after.images.count == 1 && after.texts.count == 4 && after.frames.map(\.name) == ["鎖住的"] && after.pins.map(\.name) == ["結論"],
            "外面剩 \(after.ink.count) 筆、小標籤一個、\(after.texts.count) 個方塊（固定住的、圈外的留著）")
        let inkIn = pack.drawing.flatMap { try? PKDrawing(data: $0) }?.strokes.count ?? 0
        say(inkIn == 64 && pack.images.count == 2 && pack.texts.count == 5 && pack.links.count == 2 && pack.frames.count == 2 && pack.pins.count == 1 && pack.outer.count == 3,
            "小標籤裡面：\(inkIn) 筆、\(pack.images.count) 張圖、\(pack.texts.count) 個方塊、\(pack.links.count) 條連線、\(pack.frames.count) 個區塊、\(pack.pins.count) 個圖釘，跨到外面的 \(pack.outer.count) 條")
        say(after.links.filter { $0.from == tag.id || $0.to == tag.id }.count == 2 && tag.caption == "推導過程", "跨過去的連線接到小標籤（2 條），名稱「\(tag.caption ?? "")」")
        say(library.library.notebooks.count == books, "沒有多一張白板")
        say(!ClipSync.removed.contains(m.ids["cut"]!), "從筆記本剪過來的圖沒有被當成刪掉")

        // 2. 存檔讀回來
        Store.finishPendingSaves()
        let disk = Store.diskNotebook(v.model.meta.id)
        let saved = disk?.rows.first?.pages.first?.images?.first { $0.pack != nil }
        say(saved?.pack == pack && Store.loadDrawing(id).strokes.count == 10, "存檔讀回來：小標籤裡的每一樣都一樣，外面 \(Store.loadDrawing(id).strokes.count) 筆")

        // 3. 上一步、重做
        v.history.undo()
        await wait(1)
        say(S.now(v) == before, "上一步：跟收之前完全一樣")
        v.history.redo()
        await wait(1)
        say(S.now(v) == after, "重做：又收起來")

        // 4. 點一下：原地看
        let p = spot(v, tag)
        let t = CACurrentMediaTime()
        _ = await FakePencil.finger([(p, 0)], in: window)
        let tapped = CACurrentMediaTime()
        while v.packPeek == nil, CACurrentMediaTime() - tapped < 2 { await wait(0.005) }
        let ms = Int((CACurrentMediaTime() - tapped) * 1000)
        guard let peek = await ready(v) else { return say(false, "點小標籤沒有打開（等了 \(ms) 毫秒）") }
        let shown = Int((CACurrentMediaTime() - t) * 1000)
        await wait(0.5)
        let r = peek.panel.convert(peek.panel.bounds, to: nil)
        say(ms < 150, "放開手指到打開 \(ms) 毫秒（內容畫好 \(shown) 毫秒）")
        say(window.bounds.insetBy(dx: 4, dy: 4).contains(r) && !r.contains(p), "浮在小標籤旁邊、在畫面裡：\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))×\(Int(r.height))，小標籤在 \(Int(p.x)),\(Int(p.y))")
        say(S.now(v) == after && v.selfTestImageBar == nil, "打開看：白板沒有變，也沒有選到小標籤")
        // 點那一塊裡面：不會收；點旁邊：收
        await S.tap(CGPoint(x: r.midX, y: r.midY), window)
        say(v.packPeek === peek, "點內容：還開著")
        let texts = v.model.texts(of: id).count
        await S.tap(CGPoint(x: r.maxX + 40 < window.bounds.maxX - 90 ? r.maxX + 40 : max(r.minX - 40, 12), y: r.midY), window)
        say(v.packPeek == nil && S.now(v) == after && v.model.texts(of: id).count == texts, "點旁邊：收回去，白板沒有多東西")
        // 再打開很快
        let t2 = CACurrentMediaTime()
        v.peek(tag.id)
        let again = await ready(v)
        say(again?.isReady == true, "第二次打開：\(Int((CACurrentMediaTime() - t2) * 1000)) 毫秒就畫好")
        await wait(0.6)

        // 5. 攤回白板
        guard let out = S.button("攤回白板", in: window) else { return say(false, "沒有「攤回白板」") }
        await S.tap(S.middle(out), window)
        await wait(1)
        guard let back = S.now(v) else { return }
        let bad = differ(before, beforeInk, back, pv.canvas.drawing.strokes)
        say(bad.isEmpty && v.packPeek == nil, "攤回白板：每一筆、每一樣都在原本的地方\(bad.isEmpty ? "" : "：" + bad)")
        say(v.shapeEditor?.picked.texts.count == 5, "攤回來的選起來，可以直接拖（方塊 \(v.shapeEditor?.picked.texts.count ?? 0) 個）")
        v.history.undo()
        await wait(1)
        say(S.now(v) == after && label(v)?.pack == pack, "攤回的上一步：又變回小標籤")
        v.history.redo()
        await wait(1)
        say(S.now(v).map { differ(before, beforeInk, $0, pv.canvas.drawing.strokes) } == "", "重做：又攤開")

        // 6. 再收一次：名稱自己填好
        v.dismissShapeEditor()
        v.selfTestLasso(m.ring)
        await wait(0.4)
        if let b = S.button("收起來", in: window) { _ = S.choose("收起來", b) }
        let known = await S.answer(window, nil)
        await wait(1)
        say(known == "推導過程", "攤開過的再收：名稱自己填好「\(known ?? "沒有")」")

        // 7. 小標籤搬走再攤：整坨跟著
        guard let two = label(v), let moving = S.now(v) else { return say(false, "第二次沒有收起來") }
        var list = v.model.images(of: id)
        if let i = list.firstIndex(where: { $0.id == two.id }) { list[i].x += 84.2; list[i].y -= 119 }
        v.setImagesRecorded(list, pageID: id)
        await wait(0.3)
        v.unpack(two.id)
        await wait(1)
        let shifted = S.now(v).map { differ(before, beforeInk, $0, pv.canvas.drawing.strokes, dx: 84.2, dy: -119) } ?? "沒有"
        let one = v.model.texts(of: id).first { $0.id == m.a }, was = before.texts.first { $0.id == m.a }
        say(shifted.isEmpty && abs((one?.x ?? 0) - (was?.x ?? 0) - 84.2) < 0.02, "小標籤搬走再攤：整坨跟著移\(shifted.isEmpty ? "" : "：" + shifted)")
        v.history.undo()
        await wait(0.4)
        v.history.undo()
        await wait(0.8)
        say(S.now(v) == moving, "按兩次上一步：回到搬走之前")

        // 8. 拷貝小標籤，兩個都攤開：編號不會撞
        v.dismissShapeEditor()
        v.selectImage(two, on: pv)
        await wait(0.2)
        v.copyImage(cut: false)
        v.endImageSelection()
        v.pasteClipboard(at: CGPoint(x: 560, y: 250))
        await wait(0.6)
        guard let copy = label(v), copy.id != two.id else { return say(false, "小標籤沒有貼上") }
        let from = v.model.texts(of: id).count
        v.unpack(copy.id)
        await wait(0.8)
        v.unpack(two.id)
        await wait(0.8)
        let all = v.model.texts(of: id), pics = v.model.images(of: id), lk = v.model.links(of: id)
        let ends = Set(all.map(\.id)).union(pics.map(\.id))
        say(all.count == from + 10 && Set(all.map(\.id)).count == all.count && Set(pics.map(\.id)).count == pics.count && Set(lk.map(\.id)).count == lk.count
            && lk.allSatisfy { ends.contains($0.from) && ends.contains($0.to) }, "拷貝一份，兩份都攤開：方塊 \(from) → \(all.count)，編號都不一樣，連線都接得到")
        for _ in 0 ..< 3 { v.history.undo(); await wait(0.6) }
        say(S.now(v) == moving, "上一步三次：回到只有一個小標籤")

        // 9. 貼到浮動視窗裡的另一張白板：圖檔也過去
        SelfTest.windowFrame = CGRect(x: 20, y: 640, width: 620, height: 440)
        let sub = library.addBoard(in: nil, title: "另一張", width: 20 * 842, height: 20 * 595)
        v.model.openCard(sub.id)
        await wait(3)
        guard let w = S.view(sub.id), let wpv = w.boardPV else { return say(false, "另一張白板沒有打開") }
        v.selectImage(two, on: pv)
        await wait(0.2)
        v.copyImage(cut: false)
        v.endImageSelection()
        w.pasteClipboard(at: CGPoint(x: w.bounds.midX, y: w.bounds.midY))
        await wait(1)
        Store.finishPendingSaves()
        let moved = ImageBox.everything(w.model.images(of: wpv.page.id)).map(\.file)
        say(moved.count == 4 && moved.allSatisfy { Store.exists(Store.imagesDir(wpv.page.id).appendingPathComponent($0)) }, "貼到別張白板：小標籤和裡面的圖檔（\(moved.count) 個）都過去了")
        if let there = label(w) {
            w.unpack(there.id)
            await wait(1)
            say(w.model.texts(of: wpv.page.id).count == 5 && wpv.canvas.drawing.strokes.count == 64 && w.boardFrames.count == 2, "在那邊攤開：\(w.model.texts(of: wpv.page.id).count) 個方塊、\(wpv.canvas.drawing.strokes.count) 筆")
        }
        NotebookView.closeWindows(of: sub.id)
        await wait(0.8)

        // 10. 捷徑、圖釘指到收起來的東西：小標籤自己打開
        v.jumpToPin(m.ids["in"]!)
        await wait(1.2)
        say(v.packPeek?.tagID == two.id, "跳到收起來的圖釘：小標籤自己打開")
        v.closePeek(animated: false)

        // 11. 改名、刪掉、上一步
        v.renamePack(two.id, to: "球形電容的邊界條件，第一次的想法")
        await wait(0.5)
        let long = label(v)
        say(long?.caption == "球形電容的邊界條件，第一次的想法" && (long?.width ?? 0) > two.width + 40 && long?.pack == two.pack, "改名：小標籤變寬（\(Int(two.width)) → \(Int(long?.width ?? 0))），裡面沒變")
        v.selectImage(long ?? two, on: pv)
        await wait(0.2)
        v.deleteImage()
        await wait(0.4)
        say(label(v) == nil, "刪掉小標籤")
        v.history.undo()
        await wait(0.4)
        v.history.undo()
        await wait(0.6)
        say(S.now(v) == moving, "上一步兩次：小標籤和名稱都回來")

        // 12. 連小標籤一起收進子白板
        v.dismissShapeEditor()
        v.endImageSelection()
        // 只圈到一張小標籤是選取那一張（不會出現收進子白板），所以旁邊放一個方塊一起圈
        let q = spot(v, two)
        var beside = S.box("跟小標籤一起收", CGPoint(x: two.x + 10, y: two.y + two.height + 14), size: 16)
        beside.jump = PageJump(notebook: nil, page: id, pin: m.ids["in"])
        let outside = v.model.texts(of: id)
        v.model.setTexts(outside + [beside], pageID: id)
        pv.syncTexts(outside + [beside])
        await wait(0.3)
        v.selfTestLasso(CGRect(x: q.x - 160, y: q.y - 40, width: 320, height: 120))
        await wait(0.4)
        if v.shapeEditor == nil { say(false, "小標籤和旁邊的方塊沒有圈到") }
        if let e = v.shapeEditor { v.stash(e.picked, name: "裝著小標籤") }
        await S.settled(v)
        let book = library.library.notebooks.first { $0.title == "裝著小標籤" }
        Store.finishPendingSaves()
        let page = book.flatMap { Store.peekNotebook($0.id).rows.first?.pages.first }
        let inner = ImageBox.everything(page?.images ?? [])
        say(inner.count == 4 && inner.allSatisfy { x in page.map { Store.exists(Store.imagesDir($0.id).appendingPathComponent(x.file)) } ?? false } && inner.first?.pack?.texts.count == 5,
            "小標籤收進子白板：裡面的東西和圖檔（\(inner.count) 個）都帶著")
        let link = page?.texts?.first { $0.id == beside.id }?.jump
        say(link != nil && link?.notebook == nil && link?.page == page?.id, "跳到小標籤裡面圖釘的捷徑：跟著改指到新的白板")
        v.history.undo()
        await wait(1)

        // 13. 很長、在裡面滑的方塊：打開看是整個攤開，下面的跟著往下移
        guard let seen = v.boardVisibleRect() else { return }
        var tall = S.box((1 ... 40).map { "第 \($0) 行：很長的內容" }.joined(separator: "\n"), CGPoint(x: seen.midX, y: seen.minY + 100), size: 16)
        tall.viewHeight = 180
        let under = S.box("在長方塊下面", CGPoint(x: seen.midX, y: seen.minY + 320), size: 16)
        let lay = PackLayout(BoardPack(rect: CGRect(x: seen.midX, y: seen.minY + 100, width: 300, height: 260), spot: .zero, texts: [tall, under]), page: pv.page)
        let full = PageRenderer.textFrameRect(lay.texts[0], page: pv.page), low = PageRenderer.textFrameRect(lay.texts[1], page: pv.page)
        say(lay.texts[0].viewHeight == nil && full.height > 600 && low.minY >= full.maxY && lay.area.contains(low), "很長的方塊整個攤開（\(Int(full.height)) 點高），下面的方塊在它下面")
    }

    // MARK: packlook、packopen、packmenu

    private static func look(_ v: NotebookView, _ pv: NotePageView) async {
        guard let window = v.window, let seen = v.boardVisibleRect() else { return }
        let m = await S.fill(v, pv)
        PenBoxModel.shared.select(.lasso)
        v.selfTestLasso(m.ring)
        await wait(0.6)
        guard let e = v.shapeEditor else { return say(false, "套索沒有選到") }
        if SelfTest.scene == "packmenu" {
            guard let b = S.button("收起來", in: window) else { return say(false, "沒有「收起來」") }
            b.performPrimaryAction()
            await wait(1.2)
            return say(true, "選單打開")
        }
        guard SelfTest.scene == "packlook" else {
            // 使用者的情況：幾個文字方塊，有一個很長、排版過的
            v.dismissShapeEditor()
            let s = pv.bounds.width / max(pv.page.spec.width, 1), id = pv.page.id
            func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: seen.minX + x / s, y: seen.minY + y / s) }
            var long = S.box("## 分離變數法什麼時候能用\n\n邊界條件要是**齊次**的，才能把每一個解疊加起來：\n\n$$u(x,t)=\\sum_{n=1}^{\\infty} b_n \\sin\\frac{n\\pi x}{L}\\, e^{-k(n\\pi/L)^2 t}$$\n\n- 兩端固定溫度：用正弦\n- 兩端絕熱：用餘弦\n- 不是齊次：先減掉穩態解\n\n| 邊界 | 特徵函數 |\n|---|---|\n| $u=0$ | $\\sin$ |\n| $u_x=0$ | $\\cos$ |\n\n最後用正交性求 $b_n$。", at(120, 260), size: 18)
            long.markdown = true
            long.width = 420
            long.fixedWidth = 420
            long.viewHeight = 160
            var small = S.box("先看邊界是不是齊次", at(120, 480), size: 18)
            small.fill = [1, 0.8, 0.4]
            let third = S.box("例題 3：棒子兩端 0 度", at(400, 480), size: 18)
            let texts = [long, small, third], links = [BoxLink(from: small.id, fromSide: 1, to: third.id, toSide: 3)]
            v.model.setTexts(texts, pageID: id)
            pv.syncTexts(texts)
            v.model.setLinks(links, pageID: id)
            pv.syncLinks(links)
            v.model.setImages([], pageID: id)
            pv.syncImages([])
            v.setBoardMarks(frames: [], pins: [])
            pv.replaceSilently(pv.canvas.drawing.withStrokes([S.line(at(120, 560), at(420, 560), PKInk(.pen, color: UIColor(red: 0.6, green: 0.85, blue: 1, alpha: 1)), 3, wave: 6)]), updateBaseline: true)
            await wait(3)
            v.selfTestLasso(CGRect(x: 80, y: 220, width: 540, height: 400))
            await wait(0.4)
            guard let e = v.shapeEditor else { return say(false, "套索沒有選到") }
            v.pack(e.picked, name: "分離變數法")
            await wait(1.5)
            guard let tag = label(v) else { return say(false, "沒有收起來") }
            v.peek(tag.id)
            let p = await ready(v)
            await wait(3)
            return say(p?.isReady == true && p?.isTypeset == true, "打開了、數學式排好了：\(Int(p?.panel.bounds.width ?? 0))×\(Int(p?.panel.bounds.height ?? 0))，內容 \(Int(p?.scroll.contentSize.height ?? 0)) 點高")
        }
        // 收進去、打開、收回去，放慢拍
        var shots: [UIImage] = []
        let k: CGFloat = 0.3
        func shoot() {
            shots.append(UIGraphicsImageRenderer(size: CGSize(width: 620 * k, height: 640 * k)).image { _ in
                window.drawHierarchy(in: CGRect(x: -20 * k, y: -260 * k, width: window.bounds.width * k, height: window.bounds.height * k), afterScreenUpdates: false)
            })
        }
        StashTest.slow = 12
        v.pack(e.picked, name: "邊界條件推導")
        for _ in 0 ..< 6 { shoot(); await wait(0.8) }
        StashTest.slow = 1
        await wait(1)
        guard let tag = label(v) else { return say(false, "沒有收起來") }
        v.peek(tag.id)                                       // 先畫好一次，動畫裡就看得到內容
        _ = await ready(v)
        v.closePeek(animated: false)
        PackPeek.slow = 12
        v.peek(tag.id)
        for _ in 0 ..< 7 { shoot(); await wait(0.45) }
        await wait(1.5)
        shoot()
        v.closePeek()
        for _ in 0 ..< 6 { shoot(); await wait(0.35) }
        await wait(1)
        PackPeek.slow = 1
        v.selectImage(tag, on: pv)
        await wait(0.6)
        say(v.selfTestImageBar.map { window.bounds.contains($0) } ?? false, "選取小標籤：工具列在畫面裡")
        showSheet(shots, window, across: 4)
    }

    private static func showSheet(_ shots: [UIImage], _ window: UIWindow, across n: Int) {
        let sheet = UIView(frame: CGRect(x: 0, y: 110, width: window.bounds.width, height: 0))
        for (i, shot) in shots.enumerated() {
            let iv = UIImageView(image: shot)
            iv.frame = CGRect(x: 4 + CGFloat(i % n) * (shot.size.width + 4), y: CGFloat(i / n) * (shot.size.height + 4), width: shot.size.width, height: shot.size.height)
            iv.layer.borderWidth = 1
            iv.layer.borderColor = UIColor.systemYellow.cgColor
            sheet.addSubview(iv)
        }
        window.addSubview(sheet)
    }

    // MARK: packmany

    private static func many(_ v: NotebookView, _ pv: NotePageView) async {
        let gap = S.Gap()
        for n in [1000, 3000, 12000] {
            guard let seen = v.boardVisibleRect() else { return }
            let r = seen.insetBy(dx: seen.width * 0.15, dy: seen.height * 0.2)
            let inside = BoardTileCheck.makeStrokes(count: n, markers: n / 50, origin: CGPoint(x: r.minX, y: r.minY), spread: r.size, seed: UInt64(n))
            let outside = BoardTileCheck.makeStrokes(count: 2000, markers: 0, origin: CGPoint(x: seen.minX, y: seen.maxY + 400), spread: CGSize(width: 1500, height: 900), seed: 77)
            pv.replaceSilently(pv.canvas.drawing.withStrokes(outside + inside), updateBaseline: true)
            v.model.setImages([], pageID: pv.page.id)
            pv.syncImages([])
            v.clearHistory()
            await wait(3)
            let pick = StashPick(strokes: Array(outside.count ..< outside.count + n), images: [], texts: [], lasso: nil)
            gap.start()
            let ok = v.pack(pick, name: "\(n) 筆")
            await wait(1.5)
            let worst = gap.stop(), left = pv.canvas.drawing.strokes.count
            guard ok, let tag = label(v) else {
                say(n > 3000 && left == outside.count + n && label(v) == nil, "\(n) 筆太多：沒有收，外面 \(left) 筆都還在，提示用收進子白板")
                continue
            }
            let size = tag.pack?.drawing?.count ?? 0
            gap.start()                                                  // 接著畫給舊版看的那張圖（v12.20.1）
            let began = CACurrentMediaTime()
            for _ in 0 ..< 100 where !PackPicture.isIdle { await wait(0.1) }
            print("　　畫給舊版看的圖：再 \(Int((CACurrentMediaTime() - began) * 1000)) 毫秒畫好，畫面最久停 \(gap.stop()) 毫秒")
            say(left == outside.count, "\(n) 筆收起來：外面剩 \(left)，裡面的資料 \(size / 1024) KB，畫面最久停 \(worst) 毫秒")
            gap.start()
            let t = CACurrentMediaTime()
            v.peek(tag.id)
            _ = await ready(v)
            let ms = Int((CACurrentMediaTime() - t) * 1000)
            await wait(0.6)
            print("　　打開看：\(ms) 毫秒畫好，畫面最久停 \(gap.stop()) 毫秒")
            gap.start()
            v.unpack(tag.id)
            await wait(1.5)
            say(pv.canvas.drawing.strokes.count == outside.count + n, "攤回：\(pv.canvas.drawing.strokes.count) 筆，畫面最久停 \(gap.stop()) 毫秒")
        }
    }

    // MARK: tabswap

    /// 橘色把手在畫面的哪裡（找橘色的點，取中間；nil＝沒看到）
    private static func handle(_ window: UIWindow) -> CGPoint? {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 0.5
        f.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: window.bounds.size, format: f).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: false) }
        guard let cg = image.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { b in
            CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var sx = 0, sy = 0, n = 0
        for y in 60 ..< h {
            for x in 0 ..< w {
                let i = (y * w + x) * 4, r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
                if r > 190, g > 95, g < 165, b < 80 { sx += x; sy += y; n += 1 }
            }
        }
        return n > 60 ? CGPoint(x: Double(sx) / Double(n) * 2, y: Double(sy) / Double(n) * 2) : nil
    }

    private static func swap(_ library: LibraryModel, _ first: NotebookMeta) async {
        let pens = PenBoxModel.shared
        for i in pens.presets.indices { pens.presets[i].rgba = [0.3, 0.6, 1, 1] }                 // 橘色的筆會跟把手混在一起
        let second = library.addBoard(in: nil, title: "第二張", width: 60 * 842, height: 60 * 595)
        library.openNotebook = library.notebook(second.id) ?? second
        await wait(4)
        guard let window = S.view(second.id)?.window, let home = handle(window) else { return say(false, "找不到右下角的把手") }
        say(home.x > window.bounds.width - 40 && home.y > window.bounds.height * 0.5, "停好的時候把手在 \(Int(home.x)),\(Int(home.y))（畫面 \(Int(window.bounds.width))×\(Int(window.bounds.height))）")
        WindowTuck.slow = 8
        for old in [true, false] {
            BesidePens.glides = old
            for (i, id) in [first.id, second.id, first.id].enumerated() {
                library.switchTab(id)
                var seen: [CGPoint] = []
                let t = CACurrentMediaTime()
                while CACurrentMediaTime() - t < 2.6 {
                    await wait(0.06)
                    if let p = handle(window) { seen.append(p) }
                }
                let far = seen.map { hypot($0.x - home.x, $0.y - home.y) }.max() ?? 0
                let text = "第 \(i + 1) 次換白板：把手離該在的地方最遠 \(Int(far)) 點（拍 \(seen.count) 張，第一張在 \(seen.first.map { "\(Int($0.x)),\(Int($0.y))" } ?? "沒有")）"
                if old { print("　　以前的做法，" + text) } else { say(far < 6 && !seen.isEmpty, text) }
            }
        }
        WindowTuck.slow = 1
    }
}
