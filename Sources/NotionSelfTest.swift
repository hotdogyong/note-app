import UIKit

// NotionSelfTest.swift：Notion 匯入分支的自動測試（平常使用時什麼都不會做；怎麼跑看 SelfTest.swift）
//   peek     只顯示標題和前幾行（這個檔）；peekbar：選取長方塊時工具列上的按鈕
//   notion…  從 Notion 匯入（NotionScenes.swift，用假的 Notion：NotionFake.swift）
//   不碰畫面的部分在 Mac 上測：tools/notion-test/run.sh

@MainActor
enum NotionSelfTest {
    /// 這個場景歸這裡管的話，建好要用的白板並打開
    static func run(_ scene: String, _ library: LibraryModel) -> Bool {
        guard scene.hasPrefix("peek") || scene.hasPrefix("notion") else { return false }
        library.openNotebook = library.addBoard(in: nil, title: scene.hasPrefix("peek") ? "展開收起測試" : "Notion 匯入測試", width: 100 * 842, height: 100 * 595)
        return true
    }

    static func opened(_ view: NotebookView) -> Bool {
        guard let scene = SelfTest.scene, scene.hasPrefix("peek") || scene.hasPrefix("notion") else { return false }
        guard view.model.isBoard, !view.model.embedded, !SelfTest.sceneDone else { return true }
        SelfTest.sceneDone = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if scene.hasPrefix("notion") {
                await NotionScenes.run(scene, view)
            } else if scene == "peekbar" {
                NotionScenes.finish(await view.selfTestPeekBar())
            } else {
                await view.selfTestPeek { SelfTest.show($0) }
            }
        }
        return true
    }

    /// 等到條件成立（最多幾秒）
    static func wait(_ seconds: Double, _ ok: @MainActor () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if ok() { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return ok()
    }
}

/// 一行一項的結果
@MainActor
final class CheckList {
    private(set) var lines: [String] = []
    private var bad = 0
    init(_ title: String) { lines = [title] }
    func check(_ ok: Bool, _ text: String) {
        if !ok { bad += 1 }
        lines.append((ok ? "✅ " : "❌ ") + text)
        print((ok ? "✅ " : "❌ ") + text)
    }
    func note(_ text: String) { lines.append(text) }
    var passed: Bool { bad == 0 && lines.count > 1 }
    var summary: String { lines[0] + (passed ? "：全部通過（\(lines.count - 1) 項）" : "：有 \(bad) 項不對") }
    var text: String { ([summary] + lines.dropFirst()).joined(separator: "\n") }
}

extension NotebookView {
    /// 選取自己打的長方塊：工具列看得到「只顯示前幾行」的按鈕
    func selfTestPeekBar() async -> CheckList {
        let list = CheckList("peekbar")
        guard let pv = boardPV, let see = boardVisibleRect() else {
            list.check(false, "沒有白板")
            return list
        }
        var b = TextBox()
        b.text = "### 這週要弄懂的\n把位能井的寬度慢慢變小、同時把深度加深，讓兩個的乘積固定，最後會變成 $\\delta$ 位能，束縛態只剩**一個**。\n\n- 斜率差 $\\Delta\\psi'$\n- 能量 $E=-\\frac{m\\alpha^2}{2\\hbar^2}$\n- 為什麼不管多淺都有一個"
        b.markdown = true
        b.fontSize = 17
        b.fixedWidth = 290
        b.width = 290
        b.x = see.midX - 160
        b.y = see.midY - 60
        b.rgba = defaultTextRGBA(pdf: false)
        b.peek = 2
        setTextsRecorded([b], pageID: pv.page.id)
        let ready = await NotionSelfTest.wait(30) { self.remoteMeasured(pv.page.id)[b.id] != nil }
        list.check(ready && TextPeek.worthIt(b, pageWidth: wrapPageWidth), "方塊排好、收得起來")
        if let tv = pv.textViews[b.id] { activate(tv, edit: false) }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        list.check(activeText?.box.id == b.id && activeText?.isTyping == false, "選取了，沒有在打字")
        return list
    }

    /// 只顯示標題和前幾行（TextPeek）：收起、展開、蓋住下面、打字、匯出
    func selfTestPeek(done: @escaping @MainActor (String) -> Void) async {
        guard let pv = boardPV else { done("沒有白板"); return }
        let list = CheckList("只顯示標題和前幾行")
        let id = pv.page.id
        let s = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
        let corner = pv.convert(CGPoint(x: 60, y: 520), from: self)
        let origin = CGPoint(x: corner.x / s, y: corner.y / s)
        let long = "把位能井的寬度慢慢變小、同時把深度加深，讓兩個的乘積固定，最後會變成 $\\delta$ 位能，束縛態只剩**一個，而且不管多淺都一定有**。這件事可以用波函數在邊界的斜率不連續來解釋。"
        func make(_ text: String, _ col: CGFloat, _ y: CGFloat, peek: Int?, markdown: Bool = true) -> TextBox {
            var b = TextBox()
            b.text = text
            b.fontSize = 17
            b.fixedWidth = 270
            b.width = 270
            b.x = origin.x + col * 320
            b.y = origin.y + y
            b.rgba = [1, 1, 1, 1]
            b.fill = [0.53, 0.58, 0.95]
            b.fillMode = 2
            b.shape = 1
            b.markdown = markdown ? true : nil
            b.peek = peek
            return b
        }
        var a = make("### 位能井變窄會怎樣\n" + long + "\n\n$$\\psi(x)=\\sqrt{\\kappa}\\,e^{-\\kappa|x|}$$\n\n- 斜率差 $\\Delta\\psi' = -\\frac{2m\\alpha}{\\hbar^2}\\psi(0)$\n- 能量 $E=-\\frac{m\\alpha^2}{2\\hbar^2}$\n- 只有一個束縛態", 0, 0, peek: 3)
        a.notion = NotionRef(page: "a", url: "https://www.notion.so/a", tags: ["量子力學", "束縛態"], images: 2)
        var b = make("### 高斯定律\n$$\\oint \\mathbf{E}\\cdot d\\mathbf{a}=\\frac{Q}{\\varepsilon_0}$$\n對稱性夠好才能直接拿來算電場：球、圓柱、無限大平面。其他形狀這個式子還是對，只是積分拆不開。" + long, 1, 0, peek: 3)
        b.notion = NotionRef(page: "b", url: "https://www.notion.so/b", tags: ["電磁學"])
        b.notion?.newer = NotionUpdate(edited: "2026-12-24T00:00:00.000Z", text: "### 高斯定律（改）\n新的內容")
        let below = make("### 蓋在下面的方塊\n展開上面那個時應該整個被蓋住", 0, 190, peek: nil)
        var c = make("### 比較\n| 位能 | 束縛態 |\n|---|---|\n| 無限深 | 無限多 |\n| $\\delta$ | 一個 |\n" + long, 1, 250, peek: 3)
        c.notion = NotionRef(page: "c", url: "https://www.notion.so/c")
        let d = make("沒有標題、自己打的一整段很長的字，" + long.replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "$\\delta$", with: "delta"), 2, 0, peek: 2, markdown: false)
        var e = make("### 短的想法\n一行就講完", 2, 200, peek: 3)
        e.notion = NotionRef(page: "e", url: "https://www.notion.so/e", tags: ["短"])
        let boxes = [a, b, below, c, d, e]
        model.setTexts(model.texts(of: id) + boxes, pageID: id)
        pv.syncTexts(model.texts(of: id))
        let link = BoxLink(from: a.id, fromSide: 1, to: b.id, toSide: 3)
        model.setLinks([link], pageID: id)
        pv.syncLinks([link])
        func view(_ box: TextBox) -> TextBoxView? { pv.textViews[box.id] }
        let ready = await NotionSelfTest.wait(40) { boxes.allSatisfy { view($0).map { !$0.mathNotShown && !$0.mathImageMissing } ?? false } }
        list.check(ready, "方塊都排好了")
        try? await Task.sleep(nanoseconds: 500_000_000)
        guard let va = view(a), let vb = view(b), let vc = view(c), let vd = view(d), let ve = view(e), let vBelow = view(below) else {
            done("方塊沒出來")
            return
        }
        // 收起來的大小：畫面上跟匯出算的一樣，下面的不會被壓到
        var worst: CGFloat = 0
        for box in boxes {
            guard let v = view(box) else { continue }
            let want = PageRenderer.textFrameRect(v.box, page: pv.page)
            worst = max(worst, abs(want.height - v.linkRect.height), abs(want.width - v.linkRect.width))
        }
        list.check(worst < 1.5, String(format: "畫面上和匯出算的大小一樣（最多差 %.1f 點）", worst))
        list.check(va.linkRect.maxY < vBelow.linkRect.minY, String(format: "收起來時沒有壓到下面的方塊（高 %.0f）", va.linkRect.height))
        list.check(!va.hasTextView && !vd.hasTextView, "收起來的方塊沒有多建輸入框")
        func arrow(_ v: TextBoxView) -> CGPoint {
            guard let f = v.footerNow, let r = v.footerView?.frame else { return .zero }
            let q = TextPeek.parts(f, in: r, unit: v.box.fontSize * v.laidScale).arrow
            return v.convert(CGPoint(x: q.midX, y: q.midY), to: self)
        }
        func icon(_ v: TextBoxView) -> CGPoint {
            guard let f = v.footerNow, let r = v.footerView?.frame else { return .zero }
            let q = TextPeek.parts(f, in: r, unit: v.box.fontSize * v.laidScale).link
            return v.convert(CGPoint(x: q.midX, y: q.midY), to: self)
        }
        list.check(ve.footerNow?.arrow == 0 && ve.footerNow?.link == true, "短的：沒有箭頭、有原文圖示")
        list.check(peekPart(at: icon(vc)).map { $0.box === vc && $0.part == .link } ?? false, "點得到 Notion 原文的圖示")
        list.check(vb.footerNow?.update == true && !vb.updateDotRect.isNull, "原文有更新：有字也有小點")
        // 展開
        let closed = va.linkRect
        let undo = history.canUndo
        let before = model.texts(of: id)
        singleTap(at: arrow(va))
        let opened = await NotionSelfTest.wait(20) { va.peekOpen && !va.peekLoading }
        try? await Task.sleep(nanoseconds: 600_000_000)
        let tall = va.frameRect.height / s
        list.check(opened && tall > closed.height + 60, String(format: "點箭頭 → 展開（高 %.0f → %.0f）", closed.height, tall))
        list.check(abs(va.linkRect.height - closed.height) < 0.5, "連線、排版還是照收起來的大小")
        let order = pv.subviews
        if let i = order.firstIndex(of: va), let j = order.firstIndex(of: vBelow) {
            list.check(i > j && va.convert(va.frameRect, to: pv).contains(vBelow.convert(vBelow.frameRect, to: pv).insetBy(dx: 2, dy: 2)), "展開後蓋在下面那個方塊上面")
        }
        list.check(model.texts(of: id) == before && history.canUndo == undo, "展開沒有動到資料、沒有多一步復原")
        // 點外面收起
        singleTap(at: CGPoint(x: bounds.maxX - 160, y: 470))
        let shut = await NotionSelfTest.wait(3) { !va.peekOpen && !va.peekClosing }
        let after = pv.subviews
        let back = (after.firstIndex(of: va) ?? 9999) < (after.firstIndex(of: vBelow) ?? 0)
        list.check(shut && abs(va.frameRect.height / s - closed.height) < 1 && back, "點外面 → 收起來、上下順序放回原本的")
        list.check(activeText == nil && model.texts(of: id).count == before.count, "收起那一下沒有多做別的事")
        // 一般方塊（自己打的）
        singleTap(at: arrow(vd))
        let openedD = await NotionSelfTest.wait(20) { vd.peekOpen && !vd.peekLoading }
        try? await Task.sleep(nanoseconds: 500_000_000)
        list.check(openedD && vd.frameRect.height / s > vd.linkRect.height + 20, "自己打的長方塊也能展開")
        singleTap(at: arrow(vd))
        _ = await NotionSelfTest.wait(3) { !vd.peekOpen && !vd.peekClosing }
        // 打字：看得到全文、方塊照字變高；結束後又收起來
        activate(va, edit: true)
        try? await Task.sleep(nanoseconds: 700_000_000)
        let t = va.textView
        let caret = t.convert(t.caretRect(for: t.endOfDocument), to: va)
        list.check(t.isFirstResponder && t.text == a.text && va.contentRect.contains(CGPoint(x: caret.midX, y: caret.midY)),
                   String(format: "打字時看得到全文（高 %.0f）", va.contentRect.height / s))
        endTextSelection()
        try? await Task.sleep(nanoseconds: 500_000_000)
        list.check(abs(va.frameRect.height / s - closed.height) < 1.5 && va.box.text == a.text, "打完又收起來、字沒有少")
        // 工具列：改顯示幾行、全部顯示，一次上一步
        activate(vd, edit: false)
        let h2 = vd.linkRect.height
        setTextPeek(0)
        _ = await NotionSelfTest.wait(20) { !vd.mathNotShown }
        try? await Task.sleep(nanoseconds: 300_000_000)
        let h0 = vd.linkRect.height
        setTextPeek(nil)
        try? await Task.sleep(nanoseconds: 300_000_000)
        let hAll = vd.linkRect.height
        list.check(h0 <= h2 && hAll > h2 + 20 && vd.footerNow == nil, String(format: "工具列：2 行 %.0f、只有標題 %.0f、全部 %.0f", h2, h0, hAll))
        endTextSelection()
        history.undo()
        try? await Task.sleep(nanoseconds: 500_000_000)
        list.check(model.texts(of: id).first(where: { $0.id == d.id })?.peek == 2, "上一步 → 變回 2 行")
        // 匯出：右下角放一張
        let area = CGRect(x: origin.x - 16, y: origin.y - 16, width: 3 * 320 - 10, height: 470)
        let shot = PageRenderer.renderCrop(model.notebook.rows[0].pages[0], crop: area)
        // 方塊的外框（淡紫藍）和字（白）真的畫出來了
        let edge = NotionScenes.pixels(shot) { r, g, b in b > 190 && r > 90 && r < 180 && b - r > 60 }
        let ink = NotionScenes.pixels(shot) { r, g, b in r > 200 && g > 200 && b > 200 }
        list.check(edge > 600 && ink > 600, "匯出的圖有方塊的框和字（框 \(edge)、字 \(ink) 個像素）")
        let sample = UIImageView(image: shot)
        sample.contentMode = .scaleAspectFit
        sample.layer.borderColor = UIColor.systemOrange.cgColor
        sample.layer.borderWidth = 2
        sample.frame = CGRect(x: 30, y: bounds.maxY - 290, width: 520, height: 520 * area.height / area.width)
        addSubview(sample)
        // 截圖時是展開的樣子
        singleTap(at: arrow(va))
        _ = await NotionSelfTest.wait(5) { va.peekOpen && !va.peekLoading }
        try? await Task.sleep(nanoseconds: 800_000_000)
        done(list.text)
    }
}
