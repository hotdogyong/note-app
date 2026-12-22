import SwiftUI
import UIKit
import PencilKit

// CardSelfTest.swift：概念卡的自動測試場景（雛形）。平常什麼都不會做。
// 檢查結果印在主控台（ci-cards-shots 的 <場景>.launch.txt），截圖才看得到乾淨的畫面

@MainActor
enum CardSelfTest {
    static var active: Bool { SelfTest.scene?.hasPrefix("card") == true && SelfTest.scene != "cardtitle" && SelfTest.scene != "cards" }
    static weak var page: CardPageView?
    static var failed = 0

    static func log(_ s: String) { print("[卡片] " + s) }
    static func check(_ name: String, _ ok: Bool, _ info: @autoclosure () -> String = "") {
        if !ok { failed += 1 }
        log((ok ? "✓ " : "✗ ") + name + (ok ? "" : "　" + info()))
    }
    static func finish() {
        log(failed == 0 ? "全部通過" : "有 \(failed) 項沒過")
        print("[場景結果]")
    }
    static func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    static func dark(_ on: Bool) {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }
            .forEach { $0.overrideUserInterfaceStyle = on ? .dark : .light }
    }

    /// 等數學式排完（最多幾秒）
    static func settle(_ seconds: Double = 40) async {
        await wait(0.5)
        let t = Date()
        while CardFaces.shared.waitingCount > 0, Date().timeIntervalSince(t) < seconds { await wait(0.3) }
        await wait(0.8)
        log("數學式排完：等了 \(Int(Date().timeIntervalSince(t) * 1000)) ms，還剩 \(CardFaces.shared.waitingCount) 段")
    }

    static var memory: Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let ok = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return ok == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : 0
    }

    // MARK: 範例卡片

    static func plot() -> UIImage {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 2
        return UIGraphicsImageRenderer(size: CGSize(width: 520, height: 220), format: f).image { _ in
            UIColor(white: 0.98, alpha: 1).setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: 520, height: 220))
            UIColor(white: 0.7, alpha: 1).setStroke()
            let axis = UIBezierPath()
            axis.move(to: CGPoint(x: 20, y: 200)); axis.addLine(to: CGPoint(x: 500, y: 200))
            axis.stroke()
            for (n, c) in [(1, UIColor.systemBlue), (2, UIColor.systemOrange), (3, UIColor.systemGreen)] {
                let p = UIBezierPath()
                for x in stride(from: 0.0, through: 480, by: 2) {
                    let y = sin(Double(n) * .pi * x / 480) * 28
                    let point = CGPoint(x: 20 + x, y: 200 - Double(n) * 55 + 20 - y)
                    if x == 0 { p.move(to: point) } else { p.addLine(to: point) }
                }
                p.lineWidth = 3
                c.setStroke()
                p.stroke()
            }
        }
    }

    static let wellBody = """
    粒子關在寬度 $a$ 的盒子裡，盒子外面 $V=\\infty$，所以波函數在牆上一定是零。**邊界條件決定能量是一格一格的。**

    ## 解出來的樣子

    $$
    \\psi_n(x)=\\sqrt{\\frac{2}{a}}\\,\\sin\\!\\left(\\frac{n\\pi x}{a}\\right),\\qquad E_n=\\frac{n^2\\pi^2\\hbar^2}{2ma^2}
    $$

    PLOT

    ## 要記得的四件事

    - ==節點數是 $n-1$==，能量越高節點越多
    - 對中心一偶一奇交錯
    - 不同的 $n$ 互相正交
        - 算期望值時交叉項的時間因子會留下來
    - 是完備的：任何波函數都能展開

    | 狀態 | 能量 | 節點 |
    |---|---|---|
    | $n=1$ | $E_1$ | 0 |
    | $n=2$ | $4E_1$ | 1 |
    | $n=3$ | $9E_1$ | 2 |

    > 考題常把盒子突然拉寬：波函數來不及變，用舊的 $\\psi$ 對新的本徵態展開。

    ### 做題順序

    1. 先歸一化
    2. 算展開係數 $c_n=\\int\\psi_n^*\\,\\Psi(x,0)\\,dx$
    3. 每一項乘上 $e^{-iE_nt/\\hbar}$

    - [x] 2017 年考古題
    - [ ] 2019 年考古題

    [量子力學課本 第 38 頁](notee://page/11111111-1111-1111-1111-111111111111/22222222-2222-2222-2222-222222222222)
    """

    @discardableResult
    static func samples() -> [NoteCard] {
        let s = CardStore.shared
        let well = s.add(title: "無限位能井", body: "", tags: ["量子力學"])
        let path = CardFiles.saveImage(plot(), card: well.id) ?? ""
        s.update(well.id) { $0.body = wellBody.replacingOccurrences(of: "PLOT", with: "![前三個本徵態](\(path))") }
        s.add(title: "分離變數法", body: "把 $\\Psi(x,t)=\\psi(x)\\varphi(t)$ 代進去，兩邊各自只跟 $x$、$t$ 有關，所以**都等於同一個常數** $E$。\n\n$$\\varphi(t)=e^{-iEt/\\hbar}$$\n\n分離出來的解是定態：機率密度不隨時間變。", tags: ["量子力學", "工程數學"])
        s.add(title: "厄米算符", body: "滿足 $\\langle f|\\hat Q g\\rangle=\\langle \\hat Q f|g\\rangle$ 的算符。\n\n- 本徵值是實數\n- 不同本徵值的本徵函數正交\n- 可觀測量都用它表示", tags: ["量子力學", "線性代數"])
        s.add(title: "可對角化的條件", body: "$n\\times n$ 矩陣有 ==$n$ 個線性獨立的本徵向量==。\n\n$$A=PDP^{-1}$$\n\n有 $n$ 個相異的本徵值一定可以；有重根要檢查幾何重數等於代數重數。", tags: ["線性代數"])
        s.add(title: "史特姆－劉維爾問題", body: "$$\\frac{d}{dx}\\left[p(x)\\frac{dy}{dx}\\right]+\\left[q(x)+\\lambda w(x)\\right]y=0$$\n\n加上齊次的邊界條件，解對權重 $w(x)$ 正交。傅立葉、貝索、勒讓德都是它的特例。", tags: ["工程數學"])
        s.add(title: "拉氏轉換的位移性質", body: "| 時間域 | $s$ 域 |\n|---|---|\n| $e^{at}f(t)$ | $F(s-a)$ |\n| $u(t-a)f(t-a)$ | $e^{-as}F(s)$ |\n\n乘指數是==在 $s$ 域平移==，時間延遲是乘指數。", tags: ["工程數學"])
        s.add(title: "讀書方法", body: "一張卡只寫一個概念，用自己的話。\n\n寫完問自己：**不看課本能不能從頭推一次？**\n\n```\n看課本 → 蓋起來推 → 對答案 → 寫卡片\n```", tags: [])
        return s.list()
    }

    // MARK: 場景

    /// 回傳 true：這個場景由這裡處理
    static func run(_ scene: String, _ library: LibraryModel) -> Bool {
        guard active else { return false }
        failed = 0
        Task { @MainActor in
            await CardStore.shared.waitUntilLoaded()
            switch scene {
            case "cardlib", "cardlibdark": await libraryScene(dark: scene == "cardlibdark")
            case "cardpage", "cardpagedark": await pageScene(dark: scene == "cardpagedark")
            case "cardedit": await editScene()
            case "cardmany": await manyScene()
            case "cardsketch": await sketchScene()
            case "cardreview": await reviewScene()
            case "cardboard", "cardboardlight", "cardpanel", "cardboardmany", "cardconvert":
                samples()
                var meta = library.addBoard(in: nil, title: scene == "cardboardlight" ? "淺色白板" : "量子力學 第 2 章", width: 100 * 842, height: 100 * 595)
                if scene == "cardboardlight" {
                    var data = Store.loadNotebook(meta.id)
                    if !data.rows.isEmpty { data.rows[0].pages[0].paper = PaperStyle(pattern: 1, color: 1); Store.saveNotebook(data, id: meta.id) }
                    meta = library.notebook(meta.id) ?? meta
                }
                library.openNotebook = meta
            default: log("沒有這個場景：\(scene)"); finish()
            }
        }
        return true
    }

    // MARK: 白板

    static func opened(_ view: NotebookView) -> Bool {
        guard active, let scene = SelfTest.scene, view.model.isBoard else { return false }
        guard !SelfTest.sceneDone else { return true }
        SelfTest.sceneDone = true
        Task { @MainActor in
            await wait(2)
            if scene == "cardboardmany" { await boardMany(view) } else if scene == "cardconvert" { await convert(view) } else { await board(view, scene) }
        }
        return true
    }

    /// 照頁面座標放一批（中心在白板正中間）
    private static func put(_ view: NotebookView, _ list: [(title: String, x: CGFloat, y: CGFloat, w: CGFloat, color: Int)]) -> [ImageBox] {
        guard let pv = view.boardPV else { return [] }
        let cx = pv.page.spec.width / 2, cy = pv.page.spec.height / 2
        var out: [ImageBox] = []
        for item in list {
            guard let card = CardStore.shared.list().first(where: { $0.title == item.title }),
                  var b = view.placeNoteCard(card.id, at: CGPoint(x: view.bounds.midX, y: view.bounds.midY), width: item.w) else { continue }
            b.x = cx + item.x
            b.y = cy + item.y
            if var p = CardPlace(b.url) { p.color = item.color; b.url = p.url }
            out.append(b)
        }
        let ids = Set(out.map { $0.id })
        view.model.setImages(view.model.images(of: pv.page.id).filter { !ids.contains($0.id) } + out, pageID: pv.page.id)
        pv.syncImages(view.model.images(of: pv.page.id))
        return out
    }

    private static func board(_ view: NotebookView, _ scene: String) async {
        guard let pv = view.boardPV else { check("白板打開了", false); return finish() }
        let pageID = pv.page.id
        let made = put(view, [("無限位能井", -560, -420, 420, 5), ("分離變數法", -80, -420, 380, 0), ("厄米算符", -80, 20, 380, 4),
                              ("可對角化的條件", 360, -420, 340, 3), ("無限位能井", 360, 20, 340, 0)])
        check("放了五張（同一張放兩次）", made.count == 5)
        view.selfTestZoom(percent: 0.62)
        await settle()
        func now(_ i: Int) -> ImageBox { view.model.images(of: pageID).first { $0.id == made[i].id } ?? made[i] }
        func face(_ i: Int) -> CardFaceView? { pv.imageViews[made[i].id] as? CardFaceView }
        await wait(1)
        check("每張都畫好了", made.indices.allSatisfy { face($0)?.isDrawn == true }, made.indices.map { "\(face($0)?.isDrawn ?? false)" }.joined(separator: " "))
        for i in made.indices { log("第 \(i + 1) 張 \(Int(now(i).width))×\(Int(now(i).height))，圖 \((face(i)?.pixels ?? 0) / 1000) 千像素") }
        // 改內容：兩張一起變、高度跟著變
        guard let well = CardPlace(made[0].url).flatMap({ CardStore.shared.card($0.card) }) else { return finish() }
        let h0 = now(0).height, h4 = now(4).height
        CardStore.shared.update(well.id) { $0.body += "\n\n補一段：基態能量不是零，這是測不準原理的結果。" }
        await wait(1.2)
        check("內容改一次，兩張都變高", now(0).height > h0 + 10 && now(4).height > h4 + 10, "\(h0)→\(now(0).height)　\(h4)→\(now(4).height)")
        // 只露標題、變回來
        view.selectImage(now(4), on: pv)
        let full = now(4).height
        view.cardKeeper.toggleTitleOnly()
        await wait(0.5)
        check("只露標題", now(4).height < 70, "\(now(4).height)")
        view.cardKeeper.toggleTitleOnly()
        await wait(0.8)
        check("變回來", abs(now(4).height - full) < 2, "\(now(4).height)／\(full)")
        // 拉矮：固定高度，裡面可以捲
        let b = now(4)
        var small = CardBoardKeeper.resized(b, fixed: CGPoint(x: b.x, y: b.y), diagonal: CGPoint(x: b.width, y: b.height),
                                            to: CGPoint(x: b.x + 383, y: b.y + 400), scale: 1)
        check("拉大小：寬高各自算、寬度對齊 10", small.width == 380 && small.height == 400 && CardPlace(small.url)?.fixedHeight == true, "\(small.width)×\(small.height)")
        small = CardBoardKeeper.settled(small)
        view.imageEdited(small, commit: true)
        view.imageEditor?.update(small)
        await settle(20)
        check("拉矮之後高度不變、可以捲", now(4).height == 400 && (face(4)?.maxScroll ?? 0) > 100, "\(now(4).height)，可以捲 \(face(4)?.maxScroll ?? 0)")
        face(4)?.scrollY = 160
        view.imageEditor?.setNeedsLayout()
        // 存檔再讀回來
        view.cardKeeper.makePreviews()
        await wait(1.5)
        let saved = Store.peekNotebook(view.model.meta.id)
        let places = saved.rows.first?.pages.first?.images?.compactMap { CardPlace($0.url) } ?? []
        check("存檔裡有五張、記得顏色", places.count == 5 && places.filter { $0.color == 5 }.count == 1, "\(places.count)")
        let file = Store.imagesDir(pageID).appendingPathComponent(made[0].file)
        let px = UIImage(contentsOfFile: file.path)?.size.width ?? 0
        check("預覽圖換成真的卡片", px > 300, "\(px)")
        let boards = await CardStore.shared.boards(of: well.id)
        check("查得到出現在哪張白板", boards.map { $0.id } == [view.model.meta.id], "\(boards.count)")
        if scene == "cardpanel" {
            view.cardKeeper.open(well.id)
            await settle(20)
            check("右邊打開了", view.cardKeeper.panel != nil)
        } else {
            view.endImageSelection()
            view.selectImage(now(4), on: pv)
        }
        await wait(0.5)
        log("記憶體 \(memory) MB，畫了 \(CardFaces.shared.drawn) 次")
        finish()
    }

    /// 200 張（40 種內容）：打開、縮放、記憶體
    private static func boardMany(_ view: NotebookView) async {
        guard let pv = view.boardPV else { return finish() }
        let names = (0 ..< 40).map { i -> UUID in
            CardStore.shared.add(title: "第 \(i) 張", body: "內容 \(i)：$E_{\(i)}=\(i * i)E_1$\n\n" + String(repeating: "這是一段說明的文字，介紹概念和例子。", count: 6) + "\n\n- 第一點\n- 第二點").id
        }
        let cx = pv.page.spec.width / 2 - 4200, cy = pv.page.spec.height / 2 - 2000
        var boxes: [ImageBox] = []
        for i in 0 ..< 200 {
            guard var b = view.placeNoteCard(names[i % 40], at: CGPoint(x: view.bounds.midX, y: view.bounds.midY)) else { continue }
            b.x = cx + CGFloat(i % 20) * 420
            b.y = cy + CGFloat(i / 20) * 400
            boxes.append(b)
        }
        view.model.setImages(boxes, pageID: pv.page.id)
        pv.syncImages(boxes)
        await settle()
        log("200 張放好：記憶體 \(memory) MB，畫了 \(CardFaces.shared.drawn) 次")
        for z in [0.12, 0.3, 1.0, 0.3] {
            let t = CACurrentMediaTime()
            view.selfTestZoom(percent: z)
            view.layoutIfNeeded()
            let ms = (CACurrentMediaTime() - t) * 1000
            await wait(1.5)
            let on = pv.imageViews.values.compactMap { $0 as? CardFaceView }.filter { $0.isDrawn }.count
            log(String(format: "縮放到 %.0f%%：主執行緒 %.0f ms，有圖的 %d 張，記憶體 %d MB", z * 100, ms, on, memory))
        }
        check("記憶體", memory < 700, "\(memory)")
        finish()
    }

    private static func libraryScene(dark on: Bool) async {
        dark(on)
        samples()
        NotificationCenter.default.post(name: CardNav.showLibrary, object: nil)
        if !on { files() }
        await settle()
        log("畫了 \(CardFaces.shared.drawn) 張，記憶體 \(memory) MB")
        finish()
    }

    /// 存檔的檢查：寫出去、整個重掃、改名、刪除、復原、外面來的檔
    private static func files() {
        let s = CardStore.shared
        let fm = FileManager.default
        CardFiles.flush()
        var disk = Dictionary(uniqueKeysWithValues: CardFiles.scan().map { ($0.card.id, $0.card) })
        check("寫進檔案、重掃一樣", disk == s.cards, "\(disk.count) 張／\(s.cards.count) 張")
        guard let c = s.list().first(where: { $0.title == "讀書方法" }) else { return check("找得到卡片", false) }
        s.update(c.id) { $0.title = "怎麼讀書：三步" }
        s.settleName(c.id)
        CardFiles.flush()
        let new = CardFiles.folder.appendingPathComponent("怎麼讀書：三步.md"), old = CardFiles.folder.appendingPathComponent("讀書方法.md")
        check("改標題：檔名跟著換、舊檔拿掉", fm.fileExists(atPath: new.path) && !fm.fileExists(atPath: old.path))
        let twin = s.add(title: "怎麼讀書：三步")
        check("同名的加編號", twin.file == "怎麼讀書：三步 2.md", twin.file)
        s.moveToTrash(twin.id)
        CardFiles.flush()
        check("刪除：搬進最近刪除", fm.fileExists(atPath: CardFiles.trash.appendingPathComponent("怎麼讀書：三步.md").path) && s.list(trash: true).count == 1, s.cards[twin.id]?.file ?? "")
        s.restore(twin.id)
        CardFiles.flush()
        check("復原", fm.fileExists(atPath: CardFiles.folder.appendingPathComponent("怎麼讀書：三步 2.md").path) && s.list(trash: true).isEmpty)
        s.moveToTrash(twin.id)
        s.deleteForever(twin.id)
        disk = Dictionary(uniqueKeysWithValues: CardFiles.scan().map { ($0.card.id, $0.card) })
        check("永久刪除", disk[twin.id] == nil && disk == s.cards)
        check("搜尋", s.list(search: "厄米").count == 1 && s.list(search: "正交", tag: "工程數學").count == 1, "\(s.list(search: "厄米").count)")
        try? Data("外面放進來的內文，**沒有檔頭**。".utf8).write(to: CardFiles.folder.appendingPathComponent("外面來的.md"))
        // 正在掃的時候改字、改名、新增：不可以被掃到的舊檔蓋掉、也不可以不見
        s.load()
        let racing = s.add(title: "掃描中新增")
        s.update(c.id) { $0.title = "怎麼讀書"; $0.body += "\n\n掃描中補的一句。" }
        s.settleName(c.id)
        s.load()
        Task {
            await wait(3)
            check("掃描途中改字、改名、新增都還在", s.card(c.id)?.body.hasSuffix("掃描中補的一句。") == true && s.card(c.id)?.title == "怎麼讀書" && s.card(racing.id) != nil,
                  "\(s.card(c.id)?.title ?? "不見了")")
            s.moveToTrash(racing.id)
            let out = s.list(search: "外面來的").first
            CardFiles.flush()
            let text = (try? String(contentsOf: CardFiles.folder.appendingPathComponent("外面來的.md"), encoding: .utf8)) ?? ""
            check("外面來的檔：收進來、補上編號", out != nil && text.contains(out?.id.uuidString ?? "？"), text)
        }
    }

    private static func pageScene(dark on: Bool) async {
        dark(on)
        samples()
        guard let c = CardStore.shared.list().first(where: { $0.title == "無限位能井" }) else { return finish() }
        await wait(0.5)
        CardNav.shared.open = c.id
        await settle()
        check("畫面打開了", page != nil)
        if let p = page { log("共 \(p.blocks.count) 塊，有 view 的 \(p.liveViews) 塊，記憶體 \(memory) MB") }
        finish()
    }

    /// 照真的按鍵流程打一張卡片
    private static func editScene() async {
        dark(false)
        let c = CardStore.shared.add()
        CardNav.shared.open = c.id
        await wait(1.5)
        guard let p = page else { check("畫面打開了", false); return finish() }
        p.writeAtEnd()
        p.typeForTest("第一段\n## 標題\n- 甲\n乙\n\n最後一段")
        await wait(0.3)
        func body() -> String { p.saveNow(); return CardStore.shared.card(c.id)?.body ?? "" }
        check("打字、Return 換段、條列接續、空項目結束", body() == "第一段\n\n## 標題\n\n- 甲\n- 乙\n\n最後一段", body())
        p.undo()
        await wait(0.2)
        check("上一步", body() != "第一段\n\n## 標題\n\n- 甲\n- 乙\n\n最後一段", body())
        p.redo()
        await wait(0.2)
        check("重做", body() == "第一段\n\n## 標題\n\n- 甲\n- 乙\n\n最後一段", body())
        p.writeAtEnd()
        p.insert("貼上的一段\n\n| a | b |\n|---|---|\n| 1 | $x^2$ |\n\n貼上的最後")
        await wait(0.3)
        check("貼上好幾段：拆成好幾塊", body().hasSuffix("最後一段\n\n貼上的一段\n\n| a | b |\n|---|---|\n| 1 | $x^2$ |\n\n貼上的最後"), body())
        p.insertImages([plot()])
        check("放圖片", body().contains("](附件/\(c.id.uuidString)/img-"), body())
        p.writeAtEnd()
        p.typeForTest("**粗體**和==螢光==，注音打字時")
        CardStore.shared.update(c.id) { $0.tags = ["測試"] }
        p.writeAtEnd()
        p.typeForTest("$$\n\\int_0^a \\psi_m^*\\psi_n\\,dx=\\delta_{mn}")
        check("$$ 自動補收尾", body().hasSuffix("$$\n\\int_0^a \\psi_m^*\\psi_n\\,dx=\\delta_{mn}\n$$"), body())
        await settle()
        finish()
    }

    // MARK: 第 3～5 步

    /// 文字方塊變成概念卡：連線還在、上一步回得去
    private static func convert(_ view: NotebookView) async {
        guard let pv = view.boardPV else { return finish() }
        let id = pv.page.id, cx = pv.page.spec.width / 2, cy = pv.page.spec.height / 2
        var a = TextBox(), b = TextBox()
        a.text = "### 期望值\n$$\\langle Q\\rangle=\\int\\Psi^*\\hat Q\\Psi\\,dx$$\n很多次測量的**平均**，不是最可能的值。"
        a.markdown = true
        a.fixedWidth = 360
        a.x = cx - 420; a.y = cy - 200; a.fontSize = 17
        b.text = "測量"
        b.x = cx + 160; b.y = cy - 160; b.fontSize = 24
        a.rgba = [1, 1, 1, 1]
        b.rgba = [1, 1, 1, 1]
        view.model.setTexts([a, b], pageID: id)
        pv.syncTexts([a, b])
        let link = BoxLink(from: a.id, fromSide: 1, to: b.id, toSide: 3)
        view.model.setLinks([link], pageID: id)
        pv.syncLinks([link])
        view.selfTestZoom(percent: 1)
        await settle(20)
        guard let tv = pv.textViews[a.id] else { check("方塊放好了", false); return finish() }
        view.activate(tv, edit: false)
        view.textToNoteCard()
        await settle(20)
        let images = view.model.images(of: id)
        let card = images.first.flatMap { CardPlace($0.url) }.flatMap { CardStore.shared.card($0.card) }
        check("變成卡片：標題、內文", card?.title == "期望值" && card?.body.contains("平均") == true, "\(card?.title ?? "沒有")")
        check("方塊換成卡片、編號一樣、連線還在", images.first?.id == a.id && view.model.texts(of: id).count == 1 && view.model.links(of: id) == [link])
        view.endImageSelection()
        _ = view.remoteUndo(redo: false, times: 1)
        await wait(0.6)
        check("上一步：方塊回來、卡片拿掉", view.model.texts(of: id).count == 2 && view.model.images(of: id).isEmpty, "\(view.model.texts(of: id).count) \(view.model.images(of: id).count)")
        _ = view.remoteUndo(redo: true, times: 1)
        await wait(0.8)
        check("重做", view.model.texts(of: id).count == 1 && view.model.images(of: id).count == 1)
        if let first = view.model.images(of: id).first { view.selectImage(first, on: pv) }
        await settle(10)
        finish()
    }

    static func scribble(_ y: CGFloat, _ color: UIColor = .black) -> PKDrawing {
        var strokes: [PKStroke] = []
        for k in 0 ..< 3 {
            let points = stride(from: 0.0, through: 200, by: 5).map { x in
                PKStrokePoint(location: CGPoint(x: 30 + Double(k) * 215 + x * 0.9, y: Double(y) + 30 + sin(x / 14 + Double(k)) * 18), timeOffset: x / 200, size: CGSize(width: 3.4, height: 3.4),
                              opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
            }
            strokes.append(PKStroke(ink: PKInk(.pen, color: color), path: PKStrokePath(controlPoints: points, creationDate: Date())))
        }
        return PKDrawing(strokes: strokes)
    }

    /// 手寫塊：在最下面寫 → 變成一塊、存檔、深淺色、上一步
    private static func sketchScene() async {
        dark(true)
        let c = CardStore.shared.add(title: "手寫推導", body: "先寫下定義，再手寫推一次：", tags: ["量子力學"])
        CardNav.shared.open = c.id
        await wait(1.5)
        guard let p = page else { check("畫面打開了", false); return finish() }
        p.drawForTest(scribble(10))
        await wait(1.8)
        func body() -> String { CardStore.shared.card(c.id)?.body ?? "" }
        let first = body()
        check("最下面寫字 → 變成一塊手寫", p.blocks.count == 2 && first.contains("/sketch-"), first)
        let path = CardText.imageLine(p.blocks.last?.text ?? "")?.path ?? ""
        check("筆跡和圖都存了", CardSketchFile.load(path)?.drawing.strokes.count == 3 && CardFiles.pixelSize(path) != nil)
        p.drawForTest(scribble(20, UIColor.systemRed))
        await wait(1.8)
        check("再往下寫 → 第二塊", p.blocks.count == 3, "\(p.blocks.count)")
        p.undo()
        await wait(1.5)
        check("上一步拿掉第二塊", p.blocks.count == 2, "\(p.blocks.count)")
        p.redo()
        await wait(1.5)
        check("重做", p.blocks.count == 3, "\(p.blocks.count)")
        p.writeAtEnd()
        p.typeForTest("手寫下面還可以接著打字。")
        await wait(1)
        check("手寫、打字可以交錯", p.blocks.count == 4 && body().hasSuffix("接著打字。"), body())
        await settle(10)
        finish()
    }

    private static func reviewScene() async {
        dark(false)
        let deck = CardReview.deck(samples())
        CardReview.record(deck[0], .good)
        check("記得＋1、寫進檔頭", CardStore.shared.card(deck[0])?.level == 1)
        let next = CardReview.deck(CardStore.shared.list())
        check("看過的排到後面", next.last == deck[0] && next.count == 7, "\(next.count)")
        CardNav.shared.review = next
        await settle(15)
        finish()
    }

    /// 400 張：掃描、清單、記憶體
    private static func manyScene() async {
        let s = CardStore.shared
        for i in 0 ..< 400 {
            s.add(title: "第 \(i) 張：算符的性質", body: "這是第 \(i) 張，$x_{\(i % 40)}=\(i % 40)$。\n\n" + String(repeating: "一段比較長的文字，介紹概念、例子和常見的錯誤。", count: 8)
                  + "\n\n- 第一點\n- 第二點", tags: [["量子力學", "線性代數", "工程數學"][i % 3]])
        }
        var t = Date()
        CardFiles.flush()
        log("400 張寫進檔案 \(Int(Date().timeIntervalSince(t) * 1000)) ms")
        t = Date()
        let n = CardFiles.scan().count
        log("掃描 \(n) 張 \(Int(Date().timeIntervalSince(t) * 1000)) ms")
        t = Date()
        let hits = s.list(search: "線性 錯誤").count
        log("搜尋找到 \(hits) 張 \(Int(Date().timeIntervalSince(t) * 1000)) ms")
        check("張數", n >= 400 && n == s.cards.count && hits == 133, "\(n) \(hits)")
        NotificationCenter.default.post(name: CardNav.showLibrary, object: nil)
        await settle(60)
        log("打開卡片庫後畫了 \(CardFaces.shared.drawn) 張，記憶體 \(memory) MB")
        check("只畫看得到的", CardFaces.shared.drawn < 120, "\(CardFaces.shared.drawn)")
        finish()
    }
}
