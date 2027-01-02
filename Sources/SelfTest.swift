import SwiftUI
import UIKit
import PencilKit
import PDFKit

// SelfTest.swift：自動測試用的場景（v12.9.9）
// GitHub 的雲端 Mac 會在 iPad 模擬器裡用「-selftest 場景名稱」啟動 App，等 20 秒後截圖，
// 讓 Claude 不用等使用者就能自己看到畫面（排版、有沒有閃退、功能有沒有出現）。
// 平常使用時沒有這個參數，這個檔案什麼都不會做。場景清單在 ci/scenes.txt。

@MainActor
enum SelfTest {
    static var scene: String? { UserDefaults.standard.string(forKey: "selftest") }

    static weak var library: LibraryModel?
    static var modelsMade = 0                    // 筆記本的資料讀了幾次（拖浮動視窗時不可以一直重讀；v12.17.69）
    static var sceneDone = false

    /// 自動測試用的心跳：每 4 秒從背景問一次主執行緒，分得出是閃退（心跳也沒了）還是主執行緒卡住（一直印沒回應）
    static func startHeartbeat() {
        let beat = Heartbeat()
        Thread.detachNewThread {
            for i in 1 ... 60 {
                Thread.sleep(forTimeInterval: 4)
                let asked = beat.asked
                let quiet = asked - beat.answered
                print("心跳 \(i)：\(quiet > 1 ? "主執行緒 \((quiet - 1) * 4) 秒沒回應" : "正常")")
                beat.asked = asked + 1
                let n = asked + 1
                DispatchQueue.main.async { beat.answered = n }
            }
        }
    }

    private final class Heartbeat: @unchecked Sendable {
        private let lock = NSLock()
        private var a = 0, b = 0
        var asked: Int { get { lock.withLock { a } } set { lock.withLock { a = newValue } } }
        var answered: Int { get { lock.withLock { b } } set { lock.withLock { b = newValue } } }
    }
    static var windowFrame: CGRect?                       // winover：新開的浮動視窗放在這裡
    static var windowMode: BoardWindowMode?
    static var otherNotebook: NotebookMeta?            // draftend：寫完隨手記之後換過去的那一本          // winsplit、winfull：新開的浮動視窗一開就是這個樣子

    /// 主執行緒真的跑了 16 秒才印「畫面好了」，sim.yml 等到這行才截圖（v12.17.69）。
    /// 雲端機器常整台停住一兩分鐘，照時鐘等 20 秒會截到動畫一半；停住的時間在這裡不算
    private static func startReadyClock() {
        Task { @MainActor in
            for _ in 0 ..< 64 { try? await Task.sleep(nanoseconds: 250_000_000) }
            print(StackGauge.text)
            print("[畫面好了]")
        }
    }

    /// 照使用者平常的開法打開（v12.17.86）：不給場景名稱，scene 是 nil，所以真的會回到上次那一本、記耗電、排自動備份。
    /// 以前每個場景都走自動測試的路，實機一打開就閃退沒有測出來。sim.yml 的 plain 場景（排在別的場景後面）用環境變數叫它
    /// plaindie：打開之後 3 秒假裝閃退；接著的 plainhome：這次要停在首頁、講一聲，自己點還是打得開（SessionRestore.heldBack）
    static func plainLaunch(_ library: LibraryModel) {
        guard scene == nil, let how = ProcessInfo.processInfo.environment["NOTEE_PLAIN"] else { return }
        func open() -> NotebookView? { NotebookView.openViews.allObjects.first { $0.window != nil } }
        func wait(_ quarters: Int) async { for _ in 0 ..< quarters { try? await Task.sleep(nanoseconds: 250_000_000) } }
        Task { @MainActor in
            switch how {
            case "plaindie":
                await wait(12)
                print(open() == nil ? "不對：沒有回到上次那一本" : "打開了，假裝閃退")
                kill(getpid(), SIGKILL)
            case "plainhome":
                await wait(24)
                print("上次一打開就不見，這次先停在首頁：\(library.openNotebook == nil && open() == nil ? "對" : "不對")")
                print("有講一聲：\(Store.told["先停在首頁"].map { "\($0)：對" } ?? "沒有：不對")")
                library.openNotebook = SessionRestore.heldBack.flatMap { library.notebook($0) }
                await wait(24)
                print("自己點還是打得開：\(open() != nil ? "對" : "不對")")
            default:
                await wait(100)                                 // 25 秒：撐過「正在打開」的 20 秒，下一次才會照常自動打開
                print("照平常的開法打開，回到上次那一本：" + (open().map { "\($0.model.isBoard ? "白板" : "筆記本")「\($0.model.meta.title)」：對" } ?? "沒有：不對"))
            }
            print(StackGauge.text)
            print("[場景結果]")
        }
    }

    static func run(_ library: LibraryModel) {
        Self.library = library
        if scene != nil { startReadyClock() }
        guard let scene = scene, scene != "home" else { return }
        UserDefaults.standard.set(scene == "collapsed" || scene == "pills", forKey: "tabsCollapsed")   // 只有 collapsed、pills 場景把分頁那一排收起來
        UserDefaults.standard.set(scene == "pills", forKey: "boardLeftToolsHidden")    // pills：白板上面兩個膠囊都收起來（v12.15.1）
        UserDefaults.standard.set(scene == "pills", forKey: "boardRightToolsHidden")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if scene.hasPrefix("strokes"), let count = Int(scene.dropFirst(7)) {
                // 很多筆的白板（例如 strokes66000）：看 PencilKit 一張畫布畫不畫得出這麼多筆。
                // 使用者實機壓力測試到 80,000 筆時筆跡整個不見（2026-11-14）
                let meta = library.addBoard(in: nil, title: "\(count) 筆", width: 100 * 842, height: 100 * 595)
                if let page = Store.loadNotebook(meta.id).rows.first?.pages.first {
                    let strokes = BoardTileCheck.makeStrokes(count: count, markers: 0,
                                                             origin: CGPoint(x: page.spec.width / 2 - 1500, y: page.spec.height / 2 - 1500),
                                                             spread: CGSize(width: 3000, height: 3000))
                    Store.saveDrawing(PKDrawing(strokes: strokes), pageID: page.id)
                }
                library.openNotebook = meta
                return
            }
            if scene.hasPrefix("pet") {                                  // 寵物（v12.17.71；PetSelfTest.swift）
                PetSelfTest.run(scene, library)
                return
            }
            if scene.hasPrefix("browser") || scene == "backupbusy" {     // 選筆記本的畫面、備份（v12.17.84；BrowserSelfTest.swift）
                BrowserSelfTest.run(scene, library)
                return
            }
            if scene.hasPrefix("restore") {                              // 從備份還原（v12.17.75；RestoreSelfTest.swift）
                RestoreSelfTest.run(scene, library)
                return
            }
            switch scene {
            case "board":
                library.openNotebook = library.addBoard(in: nil, title: "測試白板", width: 100 * 842, height: 100 * 595)
            case "frametap":
                library.openNotebook = library.addBoard(in: nil, title: "區塊測試白板", width: 100 * 842, height: 100 * 595)
            case "linkdrop":
                library.openNotebook = library.addBoard(in: nil, title: "拉線測試白板", width: 100 * 842, height: 100 * 595)
            case "tallbox", "tallbar", "airy", "tallstyle", "tallpanel", "tablelook":
                library.openNotebook = library.addBoard(in: nil, title: "長方塊測試白板", width: 100 * 842, height: 100 * 595)
            case "widebox":
                library.openNotebook = library.addBoard(in: nil, title: "寬方塊測試白板", width: 100 * 842, height: 100 * 595)
            case "frame":
                // 白板＋筆盒選「區塊」工具：看筆盒有沒有多一顆、提示有沒有出來
                library.openNotebook = library.addBoard(in: nil, title: "測試白板", width: 100 * 842, height: 100 * 595)
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    PenBoxModel.shared.select(.frame)
                }
            case "tiles":
                // 分區儲存的基本工具：拆開、存檔、讀回來對不對（結果用一個視窗顯示，截圖看）
                let text = BoardTiles.selfCheck(count: 6000)
                let alert = UIAlertController(title: "分區儲存自動測試", message: text, preferredStyle: .alert)
                let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
                scene?.keyWindow?.rootViewController?.present(alert, animated: false)
            case "tilestore":
                // 分區儲存接到存檔系統之後（v12.11.0）：照真的存檔流程跑一遍，每一步核對筆數
                show(BoardTileCheck.run())
            case "tiledboard":
                // 一張已經是分區儲存的白板（3,000 筆在正中間）：打開、關開分區、存檔、復原（NotebookView.selfTestTiles）
                let meta = library.addBoard(in: nil, title: "分區測試白板", width: 100 * 842, height: 100 * 595)
                if let page = Store.loadNotebook(meta.id).rows.first?.pages.first {
                    let strokes = BoardTileCheck.makeStrokes(count: 3000, markers: 30,
                                                             origin: CGPoint(x: page.spec.width / 2 - 1500, y: page.spec.height / 2 - 1500),
                                                             spread: CGSize(width: 3000, height: 3000))
                    let drawing = PKDrawing(strokes: strokes)
                    Store.saveDrawing(drawing, pageID: page.id)
                    _ = BoardTiles.enable(page.id, drawing: drawing)
                }
                library.openNotebook = meta
            case "notebook", "cropside", "editwrap", "sidemove", "clearall", "inkhit":
                library.openNotebook = library.addNotebook(in: nil)
            case "collapsed":
                // 直式、分頁收起來、名稱很長（v12.12.1）：上面那一排要放得下，四宮格和頁數排成一列
                library.openNotebook = library.addNotebook(in: nil, title: "IEM 工程數學_OCR版 第一冊")
            case "outline", "outlinedrag":
                // 大綱分層、往左滑的按鈕（v12.11.0）：筆記本畫面會自己打開左邊面板的大綱，第一項是滑開的
                let meta = library.addNotebook(in: nil)
                var data = Store.loadNotebook(meta.id)
                if let page = data.rows.first?.pages.first {
                    let a = OutlineItem(title: "第一章 靜電學", pageID: page.id)
                    var b = OutlineItem(title: "1.1 電荷", pageID: page.id)
                    b.parentID = a.id
                    var c = OutlineItem(title: "1.1.1 例題", pageID: page.id)
                    c.parentID = b.id
                    var d = OutlineItem(title: "1.2 電荷守恆", pageID: page.id)
                    d.parentID = a.id
                    var e = OutlineItem(title: "第二章（收合起來的）", pageID: page.id)
                    e.collapsed = true
                    var f = OutlineItem(title: "2.1 看不到這一項才對", pageID: page.id)
                    f.parentID = e.id
                    let g = OutlineItem(title: "沒有下一層的一項", pageID: page.id)
                    data.outline = [a, b, c, d, e, f, g]
                    Store.saveNotebook(data, id: meta.id)
                }
                library.openNotebook = meta
            case "logbook":
                // v12.15.13：首頁的日誌面板（今天改過兩本、一條自己寫的日誌）
                let a = library.addNotebook(in: nil, title: "電磁學 Griffiths 筆記")
                let b = library.addNotebook(in: nil, title: "工數習題")
                for meta in [a, b] {
                    let data = Store.loadNotebook(meta.id)
                    for row in data.rows { for page in row.pages { ActivityLog.touch(pageID: page.id) } }
                }
                LogNotes.set([LogNote(text: "讀完 Griffiths 2.3，高斯定律的題目還要再練")], day: ActivityLog.dayKey(Date()))
                library.goHome()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { library.logbookOpen = true }
            case "pinhome":
                // v12.15.11：釘選、資料夾和筆記本同名（留在首頁看）
                let folder = library.addFolder(in: nil, name: "測試")
                let same = library.addNotebook(in: nil, title: "測試")
                let lecture = library.addNotebook(in: nil, title: "電磁學講義")
                library.togglePin(ItemRef.folder(folder.id))
                library.togglePin(ItemRef.notebook(lecture.id))
                _ = same
                library.goHome()
            case "exportrun", "exportpanel", "exportpick", "exportboard", "tuckanim":
                ExportSelfTest.setUp(library)                       // v12.17.79：匯出、筆盒收起的動畫
            case let s where MovieSelfTest.scenes.contains(s):
                MovieSelfTest.setUp(library)                        // v12.17.80：自己的影片
            case "samename":
                // v12.17.76（使用者：白板跟筆記本應該可以同名）
                sameName(library)
            case "cardtitle":
                // v12.15.11：白板上很長的卡片標題排兩行，不要「…」
                library.openNotebook = library.addBoard(in: nil, title: "標題測試白板", width: 100 * 842, height: 100 * 595)
            case "notetools", "textsel":
                // v12.15.11：便利貼（展開、收起）、跳轉捷徑；選取文字＋反相
                if let url = makeOutlinePDF(), library.importPDF(from: url, into: nil),
                   let meta = library.library.notebooks.last(where: { $0.title.hasPrefix("目錄測試") }) {
                    library.openNotebook = meta
                }
            case "overviewlook":
                // 概覽（v12.20.3）：第 2 頁放到第 1 頁上變成旁頁之後的樣子，同時亮著「放在兩頁中間」那條線
                let meta = library.addNotebook(in: nil, title: "概覽拖曳")
                var data = Store.loadNotebook(meta.id)
                let spec = data.rows[0].pages[0].spec
                data.rows = (1 ... 5).map { n in
                    var page = NotePage(spec: spec, paper: data.rows[0].pages[0].paper)
                    var box = TextBox()
                    box.text = "第 \(n) 題"
                    box.x = 60; box.y = 80; box.fontSize = 60
                    page.texts = [box]
                    return PageRow(pages: n == 3 ? [page, NotePage(spec: spec, paper: data.rows[0].pages[0].paper)] : [page], mainIndex: 0)
                }
                Store.saveNotebook(data, id: meta.id)
                library.openNotebook = meta
            case "pagepos":
                // v12.15.10：同一本裡移動頁面的位置選單（六頁的 PDF，選第 4 頁「移到這本的其他位置」）
                if let url = makeOutlinePDF(), library.importPDF(from: url, into: nil),
                   let meta = library.library.notebooks.first(where: { $0.title.hasPrefix("目錄測試") }) {
                    library.openNotebook = meta
                }
            case "pdfoutline":
                // PDF 自帶的目錄（v12.11.1）：做一份有三層目錄的 PDF 匯入；面板打開後自動「在 1.2 那一列按改名」，
                // 應該整份搬進我的大綱、層級照舊、那一項改了名、下面不再列 PDF 的目錄
                if let url = makeOutlinePDF(), library.importPDF(from: url, into: nil),
                   let meta = library.library.notebooks.first(where: { $0.title.hasPrefix("目錄測試") }) {
                    library.openNotebook = meta
                }
            case "boardimage":
                // 白板貼圖的大小（v12.11.1）：打開後貼三張（橫的、直的、很小的），回報各佔幾格（NotebookView.selfTestImages）
                library.openNotebook = library.addBoard(in: nil, title: "貼圖測試白板", width: 100 * 842, height: 100 * 595)
            case "scroll716":
                // v12.17.36（使用者：716 頁的工數滑動一頓一頓）：716 頁的 PDF，每頁一些字和圖形
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("工數課本.pdf")
                let bounds = CGRect(x: 0, y: 0, width: 595, height: 842)
                let pdf = UIGraphicsPDFRenderer(bounds: bounds).pdfData { ctx in
                    for i in 0 ..< 716 {
                        ctx.beginPage()
                        UIColor(white: 0.97, alpha: 1).setFill()
                        UIRectFill(bounds)
                        ("第 \(i + 1) 頁　工程數學" as NSString).draw(at: CGPoint(x: 50, y: 40),
                            withAttributes: [.font: UIFont.boldSystemFont(ofSize: 22)])
                        for line in 0 ..< 12 {
                            ("偏微分方程 ∂²u/∂x² + ∂²u/∂y² = 0，邊界條件 u(0,y) = f(y)，分離變數 u = X(x)Y(y)，第 \(line + 1) 行" as NSString)
                                .draw(at: CGPoint(x: 50, y: 90 + CGFloat(line) * 50), withAttributes: [.font: UIFont.systemFont(ofSize: 11)])
                        }
                        let path = UIBezierPath()
                        for k in 0 ..< 300 {
                            let x = 50 + CGFloat(k) * 1.65
                            let y = 820 - 60 * (1 + sin(CGFloat(k) / 12 + CGFloat(i)))
                            if k == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                        }
                        UIColor.systemBlue.setStroke()
                        path.stroke()
                    }
                }
                try? pdf.write(to: url)
                print("scroll716：PDF 做好了")
                library.openNotebook = library.importPDFNotebook(from: url, into: nil)
            case "chapters", "chapterpick", "flagcard":
                library.openNotebook = library.addBoard(in: nil, title: "分冊測試白板", width: 100 * 842, height: 100 * 595)
            case "cards":
                // 白板上的筆記本（v12.12.0）：打開白板後放兩張卡片、開兩個浮動視窗（notebookOpened 裡做）
                library.openNotebook = library.addBoard(in: nil, title: "卡片測試白板", width: 100 * 842, height: 100 * 595)
            case "linkedit", "texttidy":
                // 連線改樣子＋選取一條線；一鍵整理（v12.14.0）
                library.openNotebook = library.addBoard(in: nil, title: scene == "texttidy" ? "整理測試白板" : "線的樣子測試白板",
                                                        width: 100 * 842, height: 100 * 595)
            case "importdoc", "subboard":
                // 白板匯入文件（Markdown、PDF）、子白板（v12.14.0）：notebookOpened 裡匯入、放卡片、開一個視窗
                library.openNotebook = library.addBoard(in: nil, title: scene == "subboard" ? "子白板測試" : "匯入文件測試",
                                                        width: 100 * 842, height: 100 * 595)
            case "mathpaste":
                // v12.16.3：使用者白板上沒排出來的數學式
                library.openNotebook = library.addBoard(in: nil, title: "數學式測試", width: 100 * 842, height: 100 * 595)
            case "boardsettings", "framedefault":
                // v12.16.5：白板設定面板裡「新文字方塊的框」；framedefault 再打開「其他…」的面板
                library.openNotebook = library.addBoard(in: nil, title: "設定測試", width: 100 * 842, height: 100 * 595)
            case "mindfold", "voice":
                // v12.16.0：心智圖折疊；語音的膠囊和「一句一個方塊」
                library.openNotebook = library.addBoard(in: nil, title: "測試白板 " + scene, width: 100 * 842, height: 100 * 595)
            case "bigboard":
                // v12.17.43（使用者：iEM 白板東西多了變卡）：跟 iEM 一樣大的白板：822 個方塊，624 個有數學式（393 個 Markdown）
                let meta = library.addBoard(in: nil, title: "大白板測試", width: 100 * 842, height: 100 * 595)
                var data = Store.loadNotebook(meta.id)
                if var page = data.rows.first?.pages.first {
                    let cx = page.spec.width / 2, cy = page.spec.height / 2
                    var texts: [TextBox] = []
                    let md = "### 第 %d 節　拉氏轉換的性質\n- 線性：$\\mathcal{L}\\{af+bg\\}=aF(s)+bG(s)$\n- 平移：$\\mathcal{L}\\{e^{at}f(t)\\}=F(s-a)$\n$$F(s)=\\int_0^\\infty e^{-st}f(t)\\,dt$$\n說明：收斂的條件是 $\\mathrm{Re}(s)>a$，常用在解常微分方程的初值問題。"
                    let math = "例 %d：$y''+3y'+2y=e^{-t}$，$y(0)=0$，$y'(0)=1$，兩邊取拉氏轉換得 $(s^2+3s+2)Y=\\frac{1}{s+1}+1$"
                    let plain = "第 %d 個重點：先判斷是不是線性、係數是不是常數，再決定要用哪一種方法；記得檢查初值條件。"
                    for i in 0 ..< 822 {
                        var b = TextBox()
                        if i < 393 {
                            b.text = String(format: md, i)
                            b.markdown = true
                            b.fontSize = 12
                            b.fixedWidth = 520
                            b.width = 520
                        } else if i < 624 {
                            b.text = String(format: math, i)
                            b.fontSize = 20
                            b.fixedWidth = 460
                            b.width = 460
                        } else {
                            b.text = String(format: plain, i)
                            b.fontSize = i % 3 == 0 ? 22 : 20
                        }
                        // 打散排在 26000 × 15000 的範圍（跟 iEM 一樣），一列 38 個
                        let col = (i * 7) % 38, row = i / 38
                        b.x = cx - 13000 + CGFloat(col) * 680
                        b.y = cy - 5000 + CGFloat(row) * 700
                        texts.append(b)
                    }
                    page.texts = texts
                    data.rows[0].pages[0] = page
                    Store.saveNotebook(data, id: meta.id)
                    // 排好的數學式：先放假的圖進快取（模擬器排 600 多段要好幾分鐘），大小跟真的差不多（排版寬的 2 倍像素）
                    let wrap = TextBoxView.maxTextWidth(pageWidth: page.spec.width)
                    var made: [Bool: (UIImage, Data?)] = [:]        // 同一種只畫一次（v12.17.66：像素跟真的一樣多，每張都壓一次太久）
                    for b in texts where MathRenderer.needsRender(b) || MathRenderer.containsMath(b.text) {
                        let r = MathRenderer.request(for: b, pageWidth: wrap)
                        if let m = made[b.isMarkdown] {
                            MathRenderer.shared.seedForTest(r, image: m.0, png: m.1)
                            continue
                        }
                        let lines: CGFloat = b.isMarkdown ? 6 : 3
                        let size = CGSize(width: (b.fixedWidth ?? 400) * MathRenderer.scaleFactor,
                                          height: lines * b.fontSize * 1.7 * MathRenderer.scaleFactor)
                        let format = UIGraphicsImageRendererFormat()
                        format.scale = UIScreen.main.scale
                        format.opaque = false
                        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                            UIColor.white.withAlphaComponent(0.85).setFill()
                            for k in 0 ..< Int(lines) {
                                ctx.fill(CGRect(x: 0, y: CGFloat(k) * size.height / lines + 6, width: size.width * (k % 2 == 0 ? 0.9 : 0.6),
                                                height: size.height / lines * 0.5))
                            }
                        }
                        made[b.isMarkdown] = (image, image.pngData())
                        MathRenderer.shared.seedForTest(r, image: image, png: made[b.isMarkdown]?.1)
                    }
                }
                library.openNotebook = library.notebook(meta.id) ?? meta
            case "draftfull":
                // v12.17.42：設定成「拉出來就全螢幕」→ 拉到一半放手也全開，白板的分頁、工具列藏起來
                UserDefaults.standard.set(true, forKey: DraftDrawerState.openFullKey)
                library.openNotebook = library.addBoard(in: nil, title: "PDE 拉氏／傅立葉", width: 100 * 842, height: 100 * 595)
            case "draftpull":
                UserDefaults.standard.set(false, forKey: DraftDrawerState.openFullKey)   // 前一個場景可能打開了
                // v12.16.1：手指從右邊緣拉出隨手記（紙跟外面這本一樣）；外面畫一條橫過交界的線要被切斷
                library.openNotebook = library.addNotebook(in: nil, title: "熱統筆記")
            case "drafts", "draftend":
                // v12.16.0：隨手記。drafts：拉出來、寫一行、整頁放進筆記本；draftend：寫了之後換到別本，問要不要保留
                UserDefaults.standard.set(scene == "drafts", forKey: DraftDrawerState.openFullKey)   // drafts 用全開：看最上面那條是不是黑的（v12.17.69）
                let a = library.addNotebook(in: nil, title: "電磁學 Griffiths 筆記")
                if scene == "draftend" { otherNotebook = library.addNotebook(in: nil, title: "工數習題") }
                library.openNotebook = a
            case "tabscroll", "noteflag":
                TabSelfTest.run(library)                             // v12.20.1：最上面那排分頁滑得動
            case "invert":
                InvertSelfTest.run(library)                          // v12.19.0：反相有好幾種
            case "placemarks":
                // v12.16.0：跳回記號
                library.openNotebook = library.addNotebook(in: nil, title: "記號測試")
            case "winsplit", "winfull", "clip", "tidytree", "pills", "wintuck", "windock", "winover", "winovertabs":
                // v12.15.0：分屏、全屏的浮動視窗；視窗裡剪一塊貼到白板；四層的一鍵整理
                if scene == "winsplit" || scene == "pills" || scene == "wintuck" { windowMode = .split }
                if scene == "winfull" { windowMode = .full }
                if scene.hasPrefix("winover") {                    // 浮動視窗拖到最上面，蓋住左上、右上的工具列（v12.17.84）
                    windowFrame = CGRect(x: 30, y: -400, width: 620, height: 520)
                    UserDefaults.standard.set(scene == "winover", forKey: "tabsCollapsed")
                }
                library.openNotebook = library.addBoard(in: nil, title: "視窗測試 " + scene, width: 100 * 842, height: 100 * 595)
            case "textzone":
                library.openNotebook = library.addNotebook(in: nil, title: "文字方塊測試")
            case "undoink":
                // v12.15.7：照 PencilKit 的順序假裝寫幾筆、按上一步／重做，看筆跡有沒有不見
                library.openNotebook = library.addNotebook(in: nil, title: "復原測試")
            case "textlinks":
                // 文字方塊的外框樣式、連線（v12.13.0）：白板上放幾個方塊和線，選取其中一個（看四邊的點）
                library.openNotebook = library.addBoard(in: nil, title: "連線測試白板", width: 100 * 842, height: 100 * 595)
            case "textedge":
                // v12.16.2：方塊超出頁面右邊要收進來；預設樣式；卡片樣式面板放不下可以滑
                library.openNotebook = library.addNotebook(in: nil, title: "文字邊界測試")
            case "inkhitboard":
                library.openNotebook = library.addBoard(in: nil, title: "筆跡測試白板", width: 100 * 842, height: 100 * 595)
            case "templateedit":
                // 新增模板的畫面（v12.17.56）
                library.openNotebook = library.addBoard(in: nil, title: "模板測試白板", width: 100 * 842, height: 100 * 595)
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    var t = TextTemplate(name: "章節標題", fill: TextBoxStyle.palette[12], fillMode: 1, shape: 1, fontSize: 24, bold: true,
                                         underlineStyle: 3, underlineRGB: [1.0, 0.85, 0.2])
                    t.align = 1
                    let vc = UIHostingController(rootView: TextTemplateEditor(template: t, dark: true, isNew: true) { _ in })
                    vc.modalPresentationStyle = .formSheet
                    Presenter.present(vc)
                }
            case "templates":
                // 文字方塊的模板（v12.17.56）
                library.openNotebook = library.addBoard(in: nil, title: "模板測試白板", width: 100 * 842, height: 100 * 595)
            case "textstyle":
                // 同上，在一般筆記本裡，而且打開「卡片樣式」面板
                library.openNotebook = library.addNotebook(in: nil, title: "連線測試")
            case "manypens":
                // 筆盒超過 10 支筆（v12.11.0）：筆的那一段固定長度、用滑的
                library.openNotebook = library.addNotebook(in: nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    for _ in 0 ..< 6 { PenBoxModel.shared.add(.pen) }
                }
            case "markdown":
                library.openNotebook = library.addMarkdownNotebook(in: nil)
            case "lod22", "lod8", "selresize", "pinchjump":
                // v12.17.8（照 Heptabase）：大白板縮小：字太小畫灰條、區塊標題不被擠掉、縮很小時筆跡用圖；大標題縮小不換行
                let meta = library.addBoard(in: nil, title: "縮放測試白板", width: 100 * 842, height: 100 * 595)
                var data = Store.loadNotebook(meta.id)
                if var page = data.rows.first?.pages.first {
                    let cx = page.spec.width / 2, cy = page.spec.height / 2
                    var texts: [TextBox] = []
                    var title = TextBox()
                    title.text = "不定積分"
                    title.fontSize = 48
                    title.x = cx - 1400
                    title.y = cy - 900
                    title.width = 200
                    texts.append(title)
                    let samples = ["微分和積分是線性運算子", "性質：$\\int (f+g)\\,dx = \\int f\\,dx + \\int g\\,dx$",
                                   "分部積分 $\\int u\\,dv = uv - \\int v\\,du$", "高斯定律：封閉曲面的電通量等於包住的電荷除以 ε₀",
                                   "定態薛丁格方程式", "秩—零度定理：rank + nullity = n"]
                    for i in 0 ..< 40 {
                        var b = TextBox()
                        b.text = samples[i % samples.count] + (i % 3 == 0 ? "\n第二行的說明文字，比較長一點點" : "")
                        b.fontSize = 18
                        b.x = cx - 1400 + CGFloat(i % 5) * 600
                        b.y = cy - 700 + CGFloat(i / 5) * 220
                        b.width = 360
                        b.fixedWidth = 360
                        b.fill = i % 2 == 0 ? [0.451, 0.722, 1.0] : nil
                        b.fillMode = 2
                        b.shape = 1
                        texts.append(b)
                    }
                    page.texts = texts
                    data.rows[0].pages[0] = page
                    data.frames = [
                        BoardFrame(name: "第一章 不定積分", x: cx - 1450, y: cy - 750, width: 1150, height: 900, color: 4),
                        BoardFrame(name: "第二章 定積分與應用", x: cx - 250, y: cy - 750, width: 1150, height: 900, color: 2),
                        BoardFrame(name: "第三章 線性代數", x: cx + 950, y: cy - 750, width: 1150, height: 900, color: 6)
                    ]
                    Store.saveNotebook(data, id: meta.id)
                    // selresize：筆跡放在畫面正中間（選一塊來拉大），數量多一點像使用者的大白板
                    let resize = scene == "selresize"
                    let strokes = BoardTileCheck.makeStrokes(count: resize ? 8000 : 3000, markers: 30,
                                                             origin: resize ? CGPoint(x: cx - 1500, y: cy - 1000)
                                                                            : CGPoint(x: cx - 1400, y: cy + 1000),
                                                             spread: resize ? CGSize(width: 3000, height: 2000)
                                                                            : CGSize(width: 3000, height: 1200))
                    Store.saveDrawing(PKDrawing(strokes: strokes), pageID: page.id)
                }
                library.openNotebook = library.notebook(meta.id) ?? meta
            case "inkheavy":
                // v12.17.69（使用者：多筆跡的效能）：8000 筆放在畫面中間，圈幾百筆出來搬、複製、刪除
                let meta = library.addBoard(in: nil, title: "很多筆跡", width: 100 * 842, height: 100 * 595)
                if let page = Store.loadNotebook(meta.id).rows.first?.pages.first {
                    let strokes = BoardTileCheck.makeStrokes(count: 8000, markers: 60,
                                                             origin: CGPoint(x: page.spec.width / 2 - 1100, y: page.spec.height / 2 - 800),
                                                             spread: CGSize(width: 2200, height: 1600))
                    Store.saveDrawing(PKDrawing(strokes: strokes), pageID: page.id)
                }
                library.openNotebook = library.notebook(meta.id) ?? meta
            case "pageflip":
                // v12.17.69：一列三張、每張約 700 筆，往下捲順不順
                let meta = library.addNotebook(in: nil, title: "翻頁測試")
                var data = Store.loadNotebook(meta.id)
                data.rows = (0 ..< 40).map { _ in PageRow(pages: [NotePage(), NotePage(), NotePage()], mainIndex: 0) }
                Store.saveNotebook(data, id: meta.id)
                let inks = (0 ..< 4).map { i in
                    PKDrawing(strokes: BoardTileCheck.makeStrokes(count: 700, markers: 10, origin: CGPoint(x: 40, y: 40),
                                                                  spread: CGSize(width: 480, height: 740), seed: 0x51AB_0000 + UInt64(i) * 977))
                }
                for (r, row) in data.rows.enumerated() {
                    for (i, page) in row.pages.enumerated() { Store.saveDrawing(inks[(r + i) % inks.count], pageID: page.id) }
                }
                Store.finishPendingSaves()
                library.openNotebook = library.notebook(meta.id) ?? meta
            case "inkgone":
                // v12.20.2：筆跡突然不見、動一下才回來
                let meta = library.addNotebook(in: nil, title: "筆跡不見測試")
                var data = Store.loadNotebook(meta.id)
                data.rows = (0 ..< 30).map { _ in PageRow(pages: [NotePage()], mainIndex: 0) }
                Store.saveNotebook(data, id: meta.id)
                InkGone.fill(meta.id, count: 500, markers: false)
                library.openNotebook = library.notebook(meta.id) ?? meta
            case "inkcut":
                // v12.20.4：縮小之後右邊一條沒畫（使用者的截圖）
                let meta = library.addNotebook(in: nil, title: "筆跡切掉測試")
                var data = Store.loadNotebook(meta.id)
                data.rows = (0 ..< 4).map { _ in PageRow(pages: [NotePage()], mainIndex: 0) }
                Store.saveNotebook(data, id: meta.id)
                InkGone.fill(meta.id, count: 260, markers: false)
                library.openNotebook = library.notebook(meta.id) ?? meta
            case "inkgonepdf":
                if let url = makeOutlinePDF(), library.importPDF(from: url, into: nil),
                   let meta = library.library.notebooks.first(where: { $0.title.hasPrefix("目錄測試") }) {
                    InkGone.fill(meta.id, count: 300, markers: true)
                    library.openNotebook = meta
                }
            case "pdfink":
                // v12.17.69：PDF 頁有螢光筆才分兩層
                if let url = makeOutlinePDF(), library.importPDF(from: url, into: nil),
                   let meta = library.library.notebooks.first(where: { $0.title.hasPrefix("目錄測試") }) {
                    library.openNotebook = meta
                }
            case "zoom300":
                // v12.17.69（使用者：最多可以放到 300%）
                let meta = library.addBoard(in: nil, title: "放大測試", width: 100 * 842, height: 100 * 595)
                var data = Store.loadNotebook(meta.id)
                if var page = data.rows.first?.pages.first {
                    let cx = page.spec.width / 2, cy = page.spec.height / 2
                    var a = TextBox()
                    a.text = "高斯定律 $\\oint \\vec E\\cdot d\\vec A=\\dfrac{Q}{\\varepsilon_0}$"
                    a.fontSize = 20
                    a.x = cx - 170
                    a.y = cy - 90
                    a.width = 330
                    a.fixedWidth = 330
                    a.fill = [0.451, 0.722, 1.0]
                    a.fillMode = 2
                    a.shape = 1
                    var b = TextBox()
                    b.text = "放大到 300% 字要清楚"
                    b.fontSize = 18
                    b.x = cx - 170
                    b.y = cy - 10
                    b.width = 240
                    page.texts = [a, b]
                    data.rows[0].pages[0] = page
                    Store.saveNotebook(data, id: meta.id)
                    let ink = BoardTileCheck.makeStrokes(count: 1500, markers: 10, origin: CGPoint(x: cx - 700, y: cy - 500),
                                                         spread: CGSize(width: 1400, height: 1000))
                    Store.saveDrawing(PKDrawing(strokes: ink), pageID: page.id)
                }
                library.openNotebook = library.notebook(meta.id) ?? meta
            case "cardperf":
                // v12.17.69：卡片封面在背景畫；浮動視窗重畫時不重讀整本
                library.openNotebook = library.addBoard(in: nil, title: "卡片效能測試", width: 100 * 842, height: 100 * 595)
            case "filesafe":
                fileSafety(library)
            case "fracmerge":
                library.openNotebook = library.addNotebook(in: nil, title: "分數線測試")
            case "imageboard":
                // v12.17.46（使用者：微積分白板 165 張截圖，縮放、移動都卡）
                library.openNotebook = library.addBoard(in: nil, title: "圖多白板測試", width: 100 * 842, height: 100 * 595)
            case "imagesharp":
                library.openNotebook = library.addBoard(in: nil, title: "圖片清晰度測試", width: 20 * 842, height: 20 * 595)
            case "voicepolish":
                library.openNotebook = library.addNotebook(in: nil, title: "語音整理測試")
            case "voicemath":
                library.openNotebook = library.addNotebook(in: nil, title: "語音數學測試")
            case "voicefile", "voicestop":
                // v12.17.70：錄音檔走完整段流程（斷句、新模型、挑詞再聽一次、變成方塊）；模型和聲音在 VOICE_TEST_DIR
                library.openNotebook = library.addBoard(in: nil, title: "語音實測", width: 100 * 842, height: 100 * 595)
            case "voicemodel", "voiceask", "voicewords", "googleset", "googlelogin", "googlefull":
                // v12.17.70：設定裡的語音模型；第一次按麥克風時問要不要下載；語音詞庫的畫面
                library.openNotebook = library.addBoard(in: nil, title: "語音模型", width: 100 * 842, height: 100 * 595)
            case "pastehtml":
                library.openNotebook = library.addNotebook(in: nil, title: "貼上網頁測試")
            case "pastetable":
                library.openNotebook = library.addNotebook(in: nil, title: "貼上測試")
            case "cutmd", "cutrow":
                library.openNotebook = library.addBoard(in: nil, title: "割刀對準測試", width: 20 * 842, height: 20 * 595)
            case "imagetext":
                library.openNotebook = library.addBoard(in: nil, title: "圖片文字測試", width: 20 * 842, height: 20 * 595)
            case "linklabel":
                library.openNotebook = library.addBoard(in: nil, title: "連線字測試", width: 20 * 842, height: 20 * 595)
            case "inkmore":
                library.openNotebook = library.addBoard(in: nil, title: "筆跡跟著方塊、刪圖", width: 20 * 842, height: 20 * 595)
            case "imageink":
                library.openNotebook = library.addBoard(in: nil, title: "圖上筆跡跟著動", width: 20 * 842, height: 20 * 595)
            case "imagescale":
                library.openNotebook = library.addBoard(in: nil, title: "圖片縮放對齊", width: 20 * 842, height: 20 * 595)
            case "groupmini", "groupminiview":
                library.openNotebook = library.addBoard(in: nil, title: "整組縮成小圖", width: 20 * 842, height: 20 * 595)
            case "imagesnap":
                library.openNotebook = library.addBoard(in: nil, title: "圖片吸附測試", width: 20 * 842, height: 20 * 595)
            case "textsplit":
                library.openNotebook = library.addNotebook(in: nil, title: "切割測試")
            case "htmldrop", "pastemix", "textpaste":
                library.openNotebook = library.addBoard(in: nil, title: "拖 HTML 測試", width: 20 * 842, height: 20 * 595)
            case "htmlcard", "htmllook", "htmlsweep", "framesnap", "ringedge", "undojump":
                library.openNotebook = library.addBoard(in: nil, title: "HTML 卡片測試", width: 20 * 842, height: 20 * 595)
            case "video":
                library.openNotebook = library.addNotebook(in: nil, title: "影片測試")
            case "underline":
                // v12.17.5：標題畫記：一般方塊的底線、有數學式的方塊底線、Markdown 標題的天藍底線、==螢光==、++底線++
                var page = NotePage()
                var title = TextBox()
                title.text = "拉氏轉換與反轉換"
                title.fontSize = 30
                title.bold = true
                title.underline = true
                title.underlineStyle = 3                       // 螢光筆（黃）
                title.underlineRGB = [0.97, 0.78, 0.31]
                title.x = 40
                title.y = 40
                title.width = 260
                var mathTitle = TextBox()
                mathTitle.text = "$F(s)$ 的性質"
                mathTitle.fontSize = 22
                mathTitle.underline = true
                mathTitle.underlineStyle = 1                   // 粗底線（橘）
                mathTitle.underlineRGB = [0.94, 0.6, 0.29]
                mathTitle.x = 40
                mathTitle.y = 120
                mathTitle.width = 200
                var md = TextBox()
                md.text = "### 存在定理\n\n**1. 敘述（充分條件）**\n\n$f$ 在 $t\\ge0$ ==片段連續== ＋ ++指數階++ $\\Rightarrow$ $\\mathcal{L}\\{f\\}$ 存在\n\n## 二級標題\n\n# 一級標題"
                md.markdown = true
                md.fontSize = 16
                md.x = 40
                md.y = 200
                md.fixedWidth = 480
                md.width = 480
                md.fill = [0.5, 0.56, 0.65]
                md.fillMode = 2
                md.shape = 1
                page.texts = [title, mathTitle, md]
                var row = PageRow()
                row.pages = [page]
                library.openNotebook = library.addNotebook(in: nil, title: "底線測試", data: NotebookData(rows: [row]))
            case "mathgap":
                // v12.17.3：一般行裡有分數，上下行不要貼在一起（使用者截圖那一段）
                var page = NotePage()
                var box = TextBox()
                box.text = "關鍵論證：兩邊都是常數 (2.3)\n代入後同除以 $\\psi\\varphi$：\n$i\\hbar\\frac{1}{\\varphi}\\frac{d\\varphi}{dt} = -\\frac{\\hbar^2}{2m}\\frac{1}{\\psi}\\frac{d^2\\psi}{dx^2} + V$\n左邊只跟 $t$ 有關，右邊只跟 $x$ 有關。唯一的可能是兩邊都等於同一個常數。\n根號 $\\sqrt{2/L}$ 和 $\\sum_{n=1}^{\\infty} c_n$ 也一樣。\n分離常數取名為 $E$，理由在 B② 揭曉。"
                box.fontSize = 20
                box.x = 40
                box.y = 60
                box.fixedWidth = 500
                box.width = 500
                box.fill = TextBoxStyle.linkedFill
                box.fillMode = 2
                box.shape = 1
                // 使用者白板上那一個：Markdown 方塊、一般行裡用 \displaystyle 的分數
                var md = TextBox()
                md.text = "**關鍵論證：兩邊都是常數**\n\n代入後同除以 $\\psi\\varphi$：\n\n$\\displaystyle i\\hbar\\frac{1}{\\varphi}\\frac{d\\varphi}{dt}=-\\frac{\\hbar^2}{2m}\\frac{1}{\\psi}\\frac{d^2\\psi}{dx^2}+V$\n\n左邊只跟 $t$ 有關，右邊只跟 $x$ 有關。唯一的可能是兩邊都等於常數。\n\n分離常數取名為 $E$，理由在 B② 揭曉。"
                md.markdown = true
                md.fontSize = 16
                md.x = 40
                md.y = 470
                md.fixedWidth = 500
                md.width = 500
                md.fill = [0.5, 0.56, 0.65]
                md.fillMode = 2
                md.shape = 1
                // v12.17.4：使用者另一個方塊（上標那幾行也貼太近）
                var sup = TextBox()
                sup.text = "**① 它們是定態（stationary states）**\n\n$\\Psi(x,t)=\\psi(x)e^{-iEt/\\hbar}$ 本身含 $t$，但機率密度：\n\n$|\\Psi|^2=\\psi^*e^{+iEt/\\hbar}\\psi e^{-iEt/\\hbar}=|\\psi(x)|^2$\n\n時間相依性互相抵消了。任何力學量的期望值也一樣：\n\n$\\displaystyle \\langle Q(x,p)\\rangle=\\int\\psi^*\\left[Q\\left(x,-i\\hbar\\frac{d}{dx}\\right)\\right]\\psi\\,dx$\n\n不隨時間改變，所以可以直接拿 $\\psi$ 代替 $\\Psi$ 來算。\n\n特別是 $\\langle x\\rangle$ 為常數，因此 $\\langle p\\rangle=0$。"
                sup.markdown = true
                sup.fontSize = 16
                sup.x = 40
                sup.y = 30
                sup.fixedWidth = 500
                sup.width = 500
                sup.fill = [0.29, 0.56, 0.89]
                sup.fillMode = 2
                sup.shape = 1
                md.y = 450
                page.texts = [sup, md]
                var row = PageRow()
                row.pages = [page]
                library.openNotebook = library.addNotebook(in: nil, title: "行距測試", data: NotebookData(rows: [row]))
            case "coverperf":
                // v12.17.48（使用者：回首頁、進資料夾卡住）：首頁封面以前在主執行緒畫；大白板（很多數學式方塊＋筆跡）一畫就停住。
                // 做一張 400 個方塊、3000 筆的白板和一本 40 個方塊的筆記本，停在首頁讓封面在背景畫，最後比較舊的畫法
                let meta = library.addBoard(in: nil, title: "封面測試白板", width: 100 * 842, height: 100 * 595)
                var data = Store.loadNotebook(meta.id)
                guard var page = data.rows.first?.pages.first else { return }
                var texts: [TextBox] = []
                for i in 0..<400 {
                    var t = TextBox()
                    t.text = i % 2 == 0 ? "第 \(i) 個：$\\int_0^{\\pi} \\sin^{\\,\(i % 7 + 2)} x\\,dx$ 的算法" : "## 標題 \(i)\n- 重點一\n- 重點二 $e^{i\\pi}$"
                    t.markdown = i % 2 == 1
                    t.fontSize = 18
                    t.x = page.spec.width / 2 - 3000 + CGFloat(i % 20) * 300
                    t.y = page.spec.height / 2 - 3000 + CGFloat(i / 20) * 300
                    t.width = 260
                    t.fill = [0.55, 0.6, 1.0]
                    t.fillMode = 2
                    t.shape = 1
                    texts.append(t)
                }
                page.texts = texts
                data.rows[0].pages[0] = page
                Store.saveNotebook(data, id: meta.id)
                Store.finishPendingSaves()
                let strokes = BoardTileCheck.makeStrokes(count: 3000, markers: 0,
                                                         origin: CGPoint(x: page.spec.width / 2 - 3000, y: page.spec.height / 2 - 3000),
                                                         spread: CGSize(width: 6000, height: 6000))
                Store.saveDrawing(PKDrawing(strokes: strokes), pageID: page.id)
                var small = NotePage()
                small.texts = (0..<40).map { i in
                    var t = TextBox()
                    t.text = "第 \(i) 行 $x^{\(i)}$"
                    t.fontSize = 14
                    t.x = 30
                    t.y = 30 + CGFloat(i) * 19
                    t.width = 300
                    return t
                }
                var row = PageRow()
                row.pages = [small]
                _ = library.addNotebook(in: nil, title: "封面測試筆記本", data: NotebookData(rows: [row]))
                library.objectWillChange.send()
                DispatchQueue.main.asyncAfter(deadline: .now() + 13) {
                    let report = PerfLog.report(clear: false)
                    let works = (report["works"] as? [[String: Any]] ?? []).map { "\($0["name"] ?? "")：\($0["count"] ?? 0) 次，最久 \($0["maxMs"] ?? 0) ms" }
                    let t0 = CACurrentMediaTime()
                    _ = Thumbnail.image(for: page, width: 220)        // 舊的畫法（主執行緒）
                    let old = Int((CACurrentMediaTime() - t0) * 1000)
                    show("首頁封面（新：背景準備、主執行緒只貼圖）\n" + works.joined(separator: "\n")
                         + "\n卡頓 \(report["hitchCount"] ?? 0) 次，共 \(report["hitchMs"] ?? 0) ms，記憶體 \(report["memoryMB"] ?? 0) MB"
                         + "\n舊的畫法（白板封面在主執行緒畫）：\(old) ms")
                }
            case "boardcover":
                // v12.17.50（使用者選：白板封面＝離開時的畫面＋可自選）：打開白板 8 秒後回首頁，
                // 首頁：白板的封面是離開時的畫面、一本純色＋名稱、一本照片
                let meta = library.addBoard(in: nil, title: "封面白板", width: 100 * 842, height: 100 * 595)
                var data = Store.loadNotebook(meta.id)
                guard var page = data.rows.first?.pages.first else { return }
                let cx = page.spec.width / 2, cy = page.spec.height / 2
                page.texts = (0..<12).map { i in
                    var t = TextBox()
                    t.text = i == 0 ? "# 離開時的畫面" : "重點 \(i)：$\\int_0^1 x^{\(i)}\\,dx = \\frac{1}{\(i + 1)}$"
                    t.markdown = i == 0
                    t.fontSize = i == 0 ? 40 : 20
                    t.x = cx - 420 + CGFloat(i % 3) * 300
                    t.y = cy - 260 + CGFloat(i / 3) * 130
                    t.width = 270
                    t.fill = [0.45, 0.72, 1.0]
                    t.fillMode = 2
                    t.shape = 1
                    return t
                }
                data.rows[0].pages[0] = page
                Store.saveNotebook(data, id: meta.id)
                Store.finishPendingSaves()
                Store.saveDrawing(PKDrawing(strokes: BoardTileCheck.makeStrokes(count: 300, markers: 0,
                                                                                origin: CGPoint(x: cx - 500, y: cy - 400),
                                                                                spread: CGSize(width: 1000, height: 800))),
                                  pageID: page.id)
                let colored = library.addNotebook(in: nil, title: "電磁學 第三章")
                library.setCover(colored.id, kind: "color", color: 4)
                let photo = library.addNotebook(in: nil, title: "照片封面")
                let sample = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 400)).image { ctx in
                    UIColor.systemTeal.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 400))
                    UIColor.white.setFill(); ctx.fill(CGRect(x: 40, y: 120, width: 220, height: 160))
                    UIColor.systemPink.setFill(); ctx.cgContext.fillEllipse(in: CGRect(x: 100, y: 150, width: 100, height: 100))
                }
                Task { @MainActor in
                    if let jpg = sample.jpegData(compressionQuality: 0.9), await CoverStore.savePhoto(jpg, id: photo.id) {
                        library.setCover(photo.id, kind: "photo")
                    }
                }
                library.openNotebook = meta
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                    withAnimation(.easeInOut(duration: 0.25)) { library.openNotebook = nil }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 14) {
                    let url = CoverStore.viewURL(meta.id, in: CoverStore.dir)
                    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                    let report = PerfLog.report(clear: false)
                    let works = (report["works"] as? [[String: Any]] ?? [])
                        .filter { ($0["name"] as? String ?? "").hasPrefix("縮圖") }
                        .map { "\($0["name"] ?? "")：\($0["count"] ?? 0) 次，最久 \($0["maxMs"] ?? 0) ms" }
                    if let data = try? Data(contentsOf: url), let shot = UIImage(data: data),
                       let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.keyWindow {
                        let w = window.bounds.width - 120
                        let v = UIImageView(image: shot)
                        v.contentMode = .scaleAspectFit
                        v.frame = CGRect(x: 60, y: 560, width: w, height: min(window.bounds.height - 620, w * shot.size.height / max(1, shot.size.width)))
                        v.layer.borderColor = UIColor.systemPink.cgColor
                        v.layer.borderWidth = 3
                        window.addSubview(v)
                    }
                    show("白板離開時的畫面：\(size > 0 ? "有存（\(size / 1024) KB）" : "沒有存")（\(CoverStore.lastViewSave)）\n" + works.joined(separator: "\n"))
                }
            case "quotecut":
                // v12.17.48（使用者：開頭是引用的 Markdown 方塊下面被切到）：使用者微積分白板那一塊＋開頭是 $$ 的固定寬度方塊
                var page = NotePage()
                func make(_ text: String, md: Bool, y: CGFloat, fixed: CGFloat?) -> TextBox {
                    var t = TextBox()
                    t.text = text
                    t.markdown = md
                    t.fontSize = 16
                    t.x = 30
                    t.y = y
                    if let fixed { t.fixedWidth = fixed; t.width = fixed }
                    t.fill = [0.55, 0.6, 1.0]
                    t.fillMode = 0
                    t.shape = 1
                    return t
                }
                let quote = "> **選一個變數，讓分母只剩那個變數的單一次方。**\n次數和是偶數時，換 $\\tan$ 一定能做到這件事，所以優先換 $\\tan$"
                page.texts = [
                    make(quote, md: true, y: 40, fixed: 520),
                    make(quote, md: true, y: 170, fixed: nil),
                    make("> 第一行引用\n> 第二行引用\n\n- 條列一\n- 條列二\n\n最後一行 $\\frac{a}{b}$ 的下緣ygjpq", md: true, y: 300, fixed: 520),
                    make("$$\\int_0^1 x^2\\,dx = \\frac{1}{3}$$\n下面這行不能被切ygjpq", md: false, y: 520, fixed: 520)
                ]
                var row = PageRow()
                row.pages = [page]
                library.openNotebook = library.addNotebook(in: nil, title: "引用切到測試", data: NotebookData(rows: [row]))
            case "mathwide":
                // v12.17.40（使用者：獨立一行的式子比方塊寬，右邊被切掉）：使用者截圖那個方塊
                var page = NotePage()
                var md = TextBox()
                md.text = "### 什麼時候有特徵基底？\n\n$$\\boxed{A\\ (n\\times n)\\ \\text{可對角化} \\iff \\text{每個 }\\lambda\\text{ 的幾何重數} = \\text{代數重數} \\iff \\sum_\\lambda \\dim \\mathrm{Null}(A-\\lambda I) = n}$$\n\n⭐ 考試重點：這是判斷可不可以對角化的核心條件。\n\n成立時，把 $n$ 個獨立的特徵向量排成 $P$ 的各行，就得到 $P^{-1}AP = D$，$D$ 的對角線就是特徵值。\n\n#### ▌兩個常用的捷徑\n\n- **特徵值全部相異**：每個代數重數都是 1，而幾何重數至少是 1，所以一定相等，必定可以對角化。\n- **實對稱矩陣或 Hermitian 矩陣**：就算有重根，幾何重數也一定等於代數重數，而且還能選出正交歸一（Orthonormal）的特徵基底。"
                md.markdown = true
                md.fontSize = 16
                md.x = 30
                md.y = 40
                md.fixedWidth = 520
                md.width = 520
                md.fill = [0.55, 0.6, 1.0]
                md.fillMode = 0
                md.shape = 1
                page.texts = [md]
                var row = PageRow()
                row.pages = [page]
                library.openNotebook = library.addNotebook(in: nil, title: "寬式子測試", data: NotebookData(rows: [row]))
            case "dropfile":
                // v12.17.2：從外面拖 PDF＋圖片進白板（假裝通用控制拖進來：用檔案做 NSItemProvider，走一樣的流程）
                library.openNotebook = library.addBoard(in: nil, title: "拖放測試白板", width: 100 * 842, height: 100 * 595)
            case "dropnote":
                library.openNotebook = library.addNotebook(in: nil, title: "拖放測試筆記本")
            case "remote":
                // v12.17.0：App 自己連自己的區網服務（跟 Mac 上的 noteapp.py 走一樣的路）：配對、加頁、加文字方塊、拿頁面的圖
                library.openNotebook = library.addNotebook(in: nil, title: "Claude 連線測試")
            case "remoteboard", "remotemarks", "remotefit":
                library.openNotebook = library.addBoard(in: nil, title: "Claude 白板測試", width: 100 * 842, height: 100 * 595)
            case "inkpen":                                          // 假裝 Pencil 真的在寫（v12.17.85，FakePencil.swift）
                InkProbe.pen(library)
            case "inkback":
                InkProbe.back(library)                        // 上一步、刪掉、搬走、取消之後馬上再寫一筆（v12.17.85）
            case "copypage":
                PageCopySelfTest.run(library)                 // 縮略圖 ⋯ 的拷貝這頁、貼上（v12.17.85）
            case let s where InkTieSelfTest.scenes.contains(s):
                InkTieSelfTest.run(library)                   // 筆跡是誰的、連線顏色、方塊對齊（v12.20.0）
            case let s where PackSelfTest.scenes.contains(s):
                PackSelfTest.run(library)                     // 收起來、換白板時角落的圖示（v12.19.0）
            case let s where StashSelfTest.scenes.contains(s):
                StashSelfTest.run(library)                    // 收進子白板、互相剪貼、虛線（v12.18.0）
            case "lassocolor":
                ColorSelfTest.run(library)                    // 套索、文字換顏色的面板：假的手指真的按（v12.17.87）
            case let s where PenInkSelfTest.scenes.contains(s):
                PenInkSelfTest.run(library)                   // 筆盒的顏色鈕：假的手指真的按（v12.17.86）
            case "winflag":
                WindowSelfTest.flags(library)                 // 浮動視窗的工具列放得下就有旗子、匯出（v12.17.85）
            case "inkrec":
                InkProbe.run(library)                         // PencilKit 自己的手寫辨識：誰在叫、關掉省多少（v12.17.85）
            case "undospin":
                PowerSelfTest.spin(library)                   // 放著不動要真的閒下來、上一步和重做的按鈕、關掉要放掉（v12.17.85）
            case "textsame":
                TextSelfTest.same(library)                    // 量字、重排的新舊做法，每一步都要一樣（v12.17.85）
            case "screenset":
                // v12.17.85：設定裡「螢幕」那一段（假裝很熱），下面是備份那一段（上次失敗、什麼時候再試）
                PowerLog.testHeat = 2
                _ = BackupManager.shared.testRetry()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    let vc = UIHostingController(rootView: NavigationStack {
                        Form {
                            ScreenSection()
                            BackupSection()
                        }
                        .navigationTitle("設定").navigationBarTitleDisplayMode(.inline)
                    })
                    vc.modalPresentationStyle = .formSheet
                    Presenter.present(vc)
                }
            case "remotesettings":
                RemoteAccess.shared.enabled = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    let vc = UIHostingController(rootView: SettingsSheet().environmentObject(library))
                    vc.modalPresentationStyle = .formSheet
                    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
                    scene?.keyWindow?.rootViewController?.present(vc, animated: false)
                }
            default:
                break
            }
        }
    }

    /// 筆記本／白板打開、回到上次位置之後（NotebookView 呼叫）：需要在開著的畫面上做事的場景
    static func notebookOpened(_ view: NotebookView) {
        if MovieSelfTest.scenes.contains(scene ?? ""), !view.model.embedded, !sceneDone, let library = library {
            sceneDone = true
            MovieSelfTest.opened(view, library)
            return
        }
        if ["exportrun", "exportpanel", "exportpick", "exportboard", "tuckanim"].contains(scene ?? ""), !view.model.embedded, !sceneDone {
            sceneDone = true
            ExportSelfTest.opened(view)
            return
        }
        if scene == "tallbox" || scene == "tallbar", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            Task { @MainActor [weak view] in
                try? await Task.sleep(for: .seconds(2.5))
                guard let lines = await view?.selfTestTall(bar: scene == "tallbar") else { return }
                show("很長的文字方塊（v12.17.74）\n" + lines.joined(separator: "\n"))
            }
            return
        }
        if scene == "tallstyle" || scene == "tallpanel", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            Task { @MainActor [weak view] in
                try? await Task.sleep(for: .seconds(2.5))
                guard let lines = await view?.selfTestTallStyle(panel: scene == "tallpanel") else { return }
                show("方塊的底、長方塊的預設（v12.17.78）\n" + lines.joined(separator: "\n"))
            }
            return
        }
        if scene == "tablelook", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            Task { @MainActor [weak view] in
                try? await Task.sleep(for: .seconds(2.5))
                guard let lines = await view?.selfTestTableLook() else { return }
                show("表格的線（v12.17.80）\n" + lines.joined(separator: "\n"))
            }
            return
        }
        if scene == "airy", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            Task { @MainActor [weak view] in
                try? await Task.sleep(for: .seconds(2.5))
                guard let lines = await view?.selfTestAiry() else { return }
                show("寬鬆的排版（v12.17.77）\n" + lines.joined(separator: "\n"))
            }
            return
        }
        if scene == "widebox", view.model.isBoard, !view.model.embedded, !sceneDone {
            // v12.17.61（使用者：白板上 3520 點寬的 Markdown 方塊字不顯示）：用舊的倍數和新的倍數各排一次，看拍不拍得出來
            sceneDone = true
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                let text = "**第 2 章的核心問題｜Griffiths 3rd ed.**\n\n已知位能 $V(x)$ 和初始波函數 $\\Psi(x,0)$，怎麼求出之後任意時刻的 $\\Psi(x,t)$？"
                @MainActor func one(_ label: String, width: CGFloat, force: CGFloat?, tag: String) async -> String {
                    MathRenderer.testForceFactor = force
                    let r = MathRenderer.Request(text: text + tag, width: width, fixed: true, fontSize: 13, color: "#FFFFFF",
                                                 bold: false, align: "left", markdown: true, underline: "")
                    let image: UIImage? = await withCheckedContinuation { c in MathRenderer.shared.render(r) { c.resume(returning: $0) } }
                    MathRenderer.testForceFactor = nil
                    guard let image, let cg = image.cgImage else { return label + "：拍不出來（nil）" }
                    // 有沒有字：縮成小圖數不透明的像素
                    let w = 200, h = max(4, Int(200 * CGFloat(cg.height) / CGFloat(cg.width)))
                    var px = [UInt8](repeating: 0, count: w * h * 4)
                    let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                    ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
                    var ink = 0
                    for i in stride(from: 3, to: px.count, by: 4) where px[i] > 40 { ink += 1 }
                    let pt = image.size.width / MathRenderer.scaleFactor
                    return label + "：\(cg.width)×\(cg.height) 像素、換算 \(Int(pt.rounded())) 點寬、有字的像素 \(ink)"
                }
                var lines = ["寬方塊拍不拍得出來（v12.17.61）"]
                lines.append(await one("520 點（對照）", width: 520, force: nil, tag: ""))
                lines.append(await one("3520 點 舊倍數 2", width: 3520, force: 2, tag: " "))
                lines.append(await one("3520 點 新做法", width: 3520, force: nil, tag: "  "))
                lines.append(await one("4000 點 新做法", width: 4000, force: nil, tag: "   "))
                show(lines.joined(separator: "\n"))
            }
            return
        }
        if scene == "inkhit", !view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            Task { @MainActor [weak view] in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard let view = view else { return }
                let a = view.selfTestInkHit(label: "一般筆記本")
                view.clearAllPages()
                try? await Task.sleep(nanoseconds: 800_000_000)
                let b = view.selfTestInkHit(label: "清除所有頁面之後")
                show("筆跡寫不寫得進去（v12.17.58）\n" + a + "\n" + b)
            }
            return
        }
        if scene == "inkhitboard", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            Task { @MainActor [weak view] in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard let view = view else { return }
                show("筆跡寫不寫得進去（v12.17.58）\n" + view.selfTestInkHit(label: "白板"))
            }
            return
        }
        if scene == "templates", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in
                view?.selfTestTemplates { show("文字方塊的模板（v12.17.56）\n" + $0) }
            }
            return
        }
        if scene == "clearall", !view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in
                view?.selfTestClearAll { show("清除所有頁面（v12.17.55）\n" + $0) }
            }
            return
        }
        if scene == "sidemove", !view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in
                view?.selfTestSideMove { text in
                    // 概覽縮圖快取：第一次畫、第二次（拖曳時重畫畫面）各多久
                    let store = OverviewThumbStore()
                    let pages = view?.model.notebook.rows.flatMap(\.pages) ?? []
                    Task { @MainActor in
                        let t0 = CACurrentMediaTime()
                        for page in pages { _ = await store.make(page, width: 110) }
                        let t1 = CACurrentMediaTime()
                        for page in pages { _ = await store.make(page, width: 110) }
                        let t2 = CACurrentMediaTime()
                        show("概覽：旁頁拖到別列（v12.17.53）\n" + text
                             + String(format: "\n縮圖 %d 張：第一次 %.1f ms、再一次 %.2f ms（實際畫了 %d 張）",
                                      pages.count, (t1 - t0) * 1000, (t2 - t1) * 1000, store.renders))
                    }
                }
            }
            return
        }
        if scene == "editwrap", !view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in
                view?.selfTestEditWrap { show("輸入中字跑到框外（v12.17.52）\n" + $0) }
            }
            return
        }
        if scene == "cropside", !view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in
                guard let view = view else { return }
                let (text, piece) = view.selfTestCropSide()
                show("剪刀剪題目到旁頁（只框四色圖的左上紅色那塊）\n" + text)
                if let piece, let window = view.window {
                    let v = UIImageView(image: piece)
                    v.contentMode = .scaleAspectFit
                    v.frame = CGRect(x: window.bounds.width - 330, y: window.bounds.height - 360, width: 300, height: 300)
                    v.backgroundColor = .white
                    v.layer.borderColor = UIColor.systemPink.cgColor
                    v.layer.borderWidth = 3
                    window.addSubview(v)
                }
            }
            return
        }
        if scene == "boardcover", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            // 跳到方塊那邊，離開時拍到的才有東西
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                guard let view = view, let page = view.model.notebook.rows.first?.pages.first else { return }
                let cx = page.spec.width / 2, cy = page.spec.height / 2
                view.jumpTo(pageID: page.id, rect: CGRect(x: cx - 450, y: cy - 300, width: 900, height: 560))
            }
            return
        }
        if scene == "undojump", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                view?.selfTestUndoJump { show("上一步筆跡會不會跳（v12.17.84）\n" + $0) }
            }
            return
        }
        if scene == "pinchjump", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in
                guard let view = view else { return }
                view.selfTestZoom(percent: 0.5)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                    view?.selfTestPinchJump { show($0) }
                }
            }
            return
        }
        if scene == "inkheavy" || scene == "zoom300", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak view] in
                if scene == "inkheavy" { view?.selfTestInkHeavy { show($0) } } else { view?.selfTestZoom300 { show($0) } }
            }
            return
        }
        if scene == "inkgone" || scene == "inkgonepdf", !view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in view?.selfTestInkGone { show($0) } }
            return
        }
        if scene == "inkcut", !view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in view?.selfTestInkCut { show($0) } }
            return
        }
        if scene == "pageflip" || scene == "pdfink", !view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in
                if scene == "pageflip" { view?.selfTestPageFlip { show($0) } } else { view?.selfTestPDFInk { show($0) } }
            }
            return
        }
        if scene == "cardperf", view.model.isBoard, !view.model.embedded, !sceneDone, let library = library {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                guard let view = view else { return }
                var metas: [NotebookMeta] = []
                for i in 0 ..< 5 {
                    let meta = library.addNotebook(inBoard: view.model.meta, title: "第 \(i + 1) 章 筆記")
                    var data = Store.loadNotebook(meta.id)
                    data.rows = (0 ..< 30).map { _ in PageRow() }
                    // 第一頁：2000 筆、一張大圖
                    if let file = Store.saveImage(testImage(2400, 1600, [.systemTeal, .systemOrange, .systemPink, .systemGreen, .systemPurple][i]),
                                                  pageID: data.rows[0].pages[0].id) {
                        var image = ImageBox(file: file)
                        image.x = 60
                        image.y = 420
                        image.width = 460
                        image.height = 307
                        data.rows[0].pages[0].images = [image]
                    }
                    Store.saveNotebook(data, id: meta.id)
                    let ink = BoardTileCheck.makeStrokes(count: 2000, markers: 10, origin: CGPoint(x: 40, y: 40), spread: CGSize(width: 480, height: 340))
                    Store.saveDrawing(PKDrawing(strokes: ink), pageID: data.rows[0].pages[0].id)
                    metas.append(library.notebook(meta.id) ?? meta)
                }
                view.selfTestCardPerf(metas) { show("卡片封面、浮動視窗（v12.17.69）\n" + $0) }
            }
            return
        }
        if scene == "bigboard", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            Task { @MainActor [weak view] in
                try? await Task.sleep(for: .seconds(3))
                guard let first = await view?.selfTestZoomFrames() else { return }
                print(first)
                view?.selfTestBigBoard { show(first + "\n" + $0) }
            }
            return
        }
        if scene == "lod22" || scene == "lod8", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            let percent: CGFloat = scene == "lod22" ? 0.22 : 0.08
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in
                guard let view = view else { return }
                view.selfTestZoom(percent: percent)
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak view] in
                    guard let view = view else { return }
                    show(String(format: "縮到 %.0f%%：筆跡用圖 %@（8%% 應該是、22%% 應該不是）", view.boardPercent * 100,
                                view.inkOverview ? "是" : "不是"))
                }
            }
            return
        }
        if scene == "cutrow", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            Task { @MainActor [weak view] in
                try? await Task.sleep(for: .seconds(2.5))
                guard let lines = await view?.selfTestCutRows() else { return }
                show("割刀準不準（v12.17.78）\n" + lines.joined(separator: "\n"))
            }
            return
        }
        if scene == "cutmd", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in
                view?.selfTestCutMarkdown { show($0) }
            }
            return
        }
        if scene == "imagetext", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in
                view?.selfTestImageText { show($0) }
            }
            return
        }
        if scene == "linklabel", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in
                view?.selfTestLinkLabel { show($0) }
            }
            return
        }
        if scene == "inkmore", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in
                view?.selfTestInkMore { show($0) }
            }
            return
        }
        if scene == "imageink", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in
                view?.selfTestImageInk { show($0) }
            }
            return
        }
        if scene == "imagescale", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in
                view?.selfTestImageScale { show($0) }
            }
            return
        }
        if scene == "groupmini" || scene == "groupminiview", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            let viewer = scene == "groupminiview"
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in
                view?.selfTestGroupMini(viewer: viewer) { show($0) }
            }
            return
        }
        if scene == "imagesnap", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in
                view?.selfTestImageSnap { show($0) }
            }
            return
        }
        if scene == "textsplit", !view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak view] in
                view?.selfTestTextSplit { show($0) }
            }
            return
        }
        if scene == "video", !view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak view] in
                view?.selfTestVideo { show($0) }
            }
            return
        }
        if scene == "imageboard", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in
                view?.selfTestImageBoard { show($0) }
            }
            return
        }
        if scene == "imagesharp", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in
                view?.selfTestImageSharp { show($0) }
            }
            return
        }
        if scene == "voicepolish", !view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                view?.selfTestVoicePolish { show($0) }
            }
            return
        }
        if ["voicefile", "voicestop", "voicemodel", "voiceask", "voicewords", "googleset", "googlelogin", "googlefull"].contains(scene), view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                if scene == "voicefile" { view?.selfTestVoiceFile { show($0) } }
                else if scene == "voicestop" { view?.selfTestVoiceStop { show($0) } }
                else if scene == "voicewords" { view?.selfTestVoiceWords() }
                else if ["googleset", "googlelogin", "googlefull"].contains(scene) { view?.selfTestGoogle(login: scene == "googlelogin", full: scene == "googlefull") }
                else { view?.selfTestVoiceModel(ask: scene == "voiceask") }
            }
            return
        }
        if scene == "voicemath", !view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                view?.selfTestVoiceMath { show($0) }
            }
            return
        }
        if ["htmldrop", "pastemix", "textpaste"].contains(scene), view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            startHeartbeat()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                view?.selfTestHTMLDrop { show($0) }
            }
            return
        }
        if scene == "ringedge", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            Task { [weak view] in
                try? await Task.sleep(for: .seconds(2))
                if let text = view?.selfTestRingEdge() { print(text); show(text) }
            }
            return
        }
        if scene == "framesnap", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            Task { [weak view] in
                try? await Task.sleep(for: .seconds(2))
                if let text = await view?.selfTestFrameSnap() { print(text); show(text) }
            }
            return
        }
        if scene == "htmlsweep", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            Task { [weak view] in
                try? await Task.sleep(for: .seconds(2))
                if let text = await view?.selfTestHTMLSweep() { show(text) }
            }
            return
        }
        if scene == "htmllook", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                view?.selfTestHTMLLook { show($0) }
            }
            return
        }
        if scene == "htmlcard", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                view?.selfTestHTMLCard { show($0) }
            }
            return
        }
        if scene == "pastehtml", !view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                view?.selfTestPasteHTML { show($0) }
            }
            return
        }
        if scene == "pastetable", !view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                view?.selfTestPasteTable { show($0) }
            }
            return
        }
        if scene == "selresize", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in
                guard let view = view else { return }
                view.selfTestZoom(percent: 0.57)            // 使用者截圖的縮放
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                    view?.selfTestSelectionResize { show($0) }
                }
            }
            return
        }
        if scene == "fracmerge", !view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                guard let view = view else { return }
                show(view.selfTestFractionMerge())
            }
            return
        }
        if scene == "underline", !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak view] in view?.selfTestSelectFirstText() }
            return
        }
        if scene == "dropfile" || scene == "dropnote", !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                guard let view = view else { return }
                var providers: [NSItemProvider] = []
                if let pdf = makeOutlinePDF() {
                    let named = pdf.deletingLastPathComponent().appendingPathComponent("電磁學講義.pdf")
                    try? FileManager.default.removeItem(at: named)
                    try? FileManager.default.copyItem(at: pdf, to: named)
                    if let p = NSItemProvider(contentsOf: named) {
                        p.suggestedName = "電磁學講義"              // 從 Mac 拖過來會帶檔名
                        providers.append(p)
                    }
                }
                let png = FileManager.default.temporaryDirectory.appendingPathComponent("拖進來的圖.png")
                try? testImage(320, 200, UIColor.systemOrange).pngData()?.write(to: png)
                if let p = NSItemProvider(contentsOf: png) { providers.append(p) }
                view.receiveDropped(providers, at: CGPoint(x: view.bounds.width * 0.3, y: view.bounds.height * 0.35))
                show("拖進來 \(providers.count) 樣：" + providers.map { $0.registeredTypeIdentifiers.first ?? "?" }.joined(separator: "、"))
            }
            return
        }
        if scene == "remote" || scene == "remoteboard" || scene == "remotemarks" || scene == "remotefit", !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                guard let view = view else { return }
                if scene == "remotefit" {
                    Task { @MainActor in await RemoteSelfTest.runFit(view, library: library) }
                    return
                }
                if scene == "remotemarks" {
                    Task { @MainActor in await RemoteSelfTest.runMarks(view) }
                    return
                }
                Task { @MainActor in await RemoteSelfTest.run(view) }
            }
            return
        }
        if scene == "scroll716", !view.model.isBoard, !sceneDone {
            sceneDone = true
            print("scroll716：打開了，\(view.model.notebook.rows.count) 頁")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                guard let view = view else { return }
                func summary(_ name: String, _ p: NotebookView.ScrollProbe) -> String {
                    let slow = p.frames.filter { $0 > 25 }.count
                    let avgMake = p.make.isEmpty ? 0 : p.make.reduce(0, +) / Double(p.make.count)
                    let avgPDF = p.pdf.isEmpty ? 0 : p.pdf.reduce(0, +) / Double(p.pdf.count)
                    return String(format: "%@：%d 格，卡（>25ms）%d 格，最慢 %.0f ms；新頁 %d 頁，建一頁 %.1f ms、PDF %.1f ms（最慢 %.0f）",
                                  name, p.frames.count, slow, p.frames.max() ?? 0, p.make.count, avgMake, avgPDF, p.pdf.max() ?? 0)
                }
                PDFBackgroundRenderer.syncForTest = true
                view.selfTestScroll(seconds: 6, speed: 40) { a in
                    PDFBackgroundRenderer.syncForTest = false
                    view.selfTestScroll(seconds: 6, speed: 40) { b in
 print("scroll716 量好了")
                        show("716 頁 PDF，每格往下捲 40 點\n" + summary("以前（主執行緒畫 PDF）", a) + "\n" + summary("現在（背景畫）", b))
                    }
                }
            }
            return
        }
        if scene == "flagcard", view.model.isBoard, !view.model.embedded, !sceneDone, let library = library {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                guard let view = view else { return }
                let book = library.addNotebook(inBoard: view.model.meta, title: "工數")
                print("flagcard 叫了")
                view.selfTestFlagCard(library.notebook(book.id) ?? book) { text in
                    show(text)
                    view.model.placeMarkListShown = true
                }
            }
            return
        }
        if (scene == "chapters" || scene == "chapterpick"), view.model.isBoard, !view.model.embedded, !sceneDone, let library = library {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                guard let view = view else { return }
                chapterTest(view, library: library, pickOnly: scene == "chapterpick")
            }
            return
        }
        if scene == "cards", view.model.isBoard, let library = library {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                guard let view = view else { return }
                let first = library.addNotebook(inBoard: view.model.meta, title: "第一章 筆記")
                let second = library.addNotebook(inBoard: view.model.meta, title: "例題本")
                view.placeCard(for: first, at: CGPoint(x: view.bounds.width * 0.2, y: view.bounds.height * 0.3))
                view.placeCard(for: second, at: CGPoint(x: view.bounds.width * 0.2, y: view.bounds.height * 0.62))
                view.model.openCard(first.id)                // 只開一個視窗
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak view] in
                    view?.selfTestSelectCard(second.id, preview: true)   // 另一張卡片選取＋預覽：看左上角的按鈕、翻頁鈕、頁碼
                }
            }
            return
        }
        if scene == "importdoc" || scene == "subboard", view.model.isBoard, !sceneDone, let library = library {
            sceneDone = true                 // 開在視窗裡的子白板也會走到這裡：只做一次
            let sub = scene == "subboard"
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                guard let view = view else { return }
                var lines: [String] = []
                var metas: [NotebookMeta] = []
                // 一份 Markdown（走跟「檔案」選到的一樣的 importDocument）
                let md = FileManager.default.temporaryDirectory.appendingPathComponent("電磁學重點.md")
                let text = "# 電磁學重點\n\n## 高斯定律\n\n- 封閉曲面的電通量 $\\oint \\vec E \\cdot d\\vec A = Q/\\varepsilon_0$\n- **對稱性**決定高斯面\n\n| 情況 | 電場 |\n|---|---|\n| 點電荷 | $kq/r^2$ |\n"
                try? Data(text.utf8).write(to: md)
                if let meta = library.importDocument(from: md, into: view.model.meta.folderID) {
                    library.setBoardHome(meta.id, board: view.model.meta.id)
                    metas.append(library.notebook(meta.id) ?? meta)
                    lines.append("Markdown：匯入成「\(meta.title)」")
                } else {
                    lines.append("Markdown：失敗")
                }
                if let pdf = makeOutlinePDF(), let meta = library.importDocument(from: pdf, into: view.model.meta.folderID) {
                    library.setBoardHome(meta.id, board: view.model.meta.id)
                    metas.append(library.notebook(meta.id) ?? meta)
                    lines.append("PDF：匯入成「\(meta.title)」，\(CardCover.pageCount(meta)) 頁")
                } else {
                    lines.append("PDF：失敗")
                }
                let txt = FileManager.default.temporaryDirectory.appendingPathComponent("不收的格式.docx")
                try? Data("x".utf8).write(to: txt)
                lines.append("docx：" + (library.importDocument(from: txt, into: nil) == nil ? "不收（對）" : "收了（不對）"))
                var subBoard: NotebookMeta?
                if sub {
                    let board = library.addBoard(in: view.model.meta.folderID, title: "第一章 子白板", width: 100 * 842, height: 100 * 595)
                    library.setBoardHome(board.id, board: view.model.meta.id)
                    subBoard = library.notebook(board.id) ?? board
                    if let b = subBoard { metas.append(b) }
                    let inside = library.boardFiles(view.model.meta.id).map { $0.title }.joined(separator: "、")
                    lines.append("白板裡的檔案：" + inside)
                    lines.append("首頁列不列子白板：" + (library.items(in: nil).contains(ItemRef.notebook(board.id)) ? "列（不對）" : "不列（對）"))
                }
                view.insertLocationForTest(CGPoint(x: view.bounds.width * 0.12, y: view.bounds.height * 0.3))
                view.placeCards(for: metas)
                // 開一個視窗：importdoc 開 Markdown 那一本、subboard 開子白板
                if let open = sub ? subBoard : metas.first { view.model.openCard(open.id) }
                show(lines.joined(separator: "\n"))
            }
            return
        }
        if scene == "clip", view.model.embedded {
            // 視窗裡那一本打開了：剪一塊貼到白板（貼上的圖會是選取的，左下角應該有 ‹）
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in view?.selfTestClip() }
            return
        }
        if scene == "cardtitle", view.model.isBoard, !sceneDone, let library = library {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                guard let view = view else { return }
                let long = library.addNotebook(inBoard: view.model.meta, title: "116學年度台聯大碩士班招生簡章（含系所組代碼）")
                let short = library.addNotebook(inBoard: view.model.meta, title: "例題本")
                view.placeCard(for: long, at: CGPoint(x: view.bounds.width * 0.3, y: view.bounds.height * 0.4))
                view.placeCard(for: short, at: CGPoint(x: view.bounds.width * 0.65, y: view.bounds.height * 0.4))
            }
            return
        }
        if (scene == "notetools" || scene == "textsel"), !view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            let tools = scene == "notetools"
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in
                guard let view = view else { return }
                if tools {
                    view.selfTestNoteTools()
                } else {
                    view.model.inverted = true
                    view.setTextSelectMode(true)
                }
            }
            return
        }
        if scene == "undoink", !view.model.isBoard, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                view?.selfTestUndoInk { show($0) }
            }
            return
        }
        if scene == "textzone", !view.model.isBoard {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in view?.selfTestTextZone() }
            return
        }
        if scene == "tidytree", view.model.isBoard {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                guard let view = view else { return }
                show(view.selfTestTidyTree())
            }
            return
        }
        if scene == "drafts" || scene == "draftend", view.model.meta.draftOf != nil, !sceneDone, let library = library {
            sceneDone = true
            let end = scene == "draftend"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak view] in
                guard let view = view, let pid = view.model.currentPageID else { return }
                var box = TextBox()
                box.text = "Gauss：先找對稱性 → 畫高斯面 → Q_enc"
                box.fontSize = 26
                box.rgba = [0.1, 0.1, 0.1, 1]
                box.x = 40
                box.y = 60
                box.width = 520
                view.setTextsRecorded([box], pageID: pid)
                let draftRows = view.model.notebook.rows.count
                if end {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        if let other = otherNotebook { library.openNotebook = other }   // 換到別本：應該跳出「要保留嗎？」
                    }
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    Drafts.sendCurrentPage()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        let parentRows = Drafts.parentDoc?.model.notebook.rows.count ?? -1
                        let listed = library.items(in: nil).contains { ref in
                            if case .notebook(let id) = ref { return library.notebook(id)?.draftOf != nil }
                            return false
                        }
                        show("隨手記有 \(draftRows) 頁（應該 1）；整頁放進筆記本後，筆記本有 \(parentRows) 頁（應該 2）\n首頁列不列隨手記：" + (listed ? "列（不對）" : "不列（對）"))
                    }
                }
            }
            return
        }
        if scene == "draftpull", view.model.meta.draftOf == nil, !view.model.embedded {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak view] in
                guard let view = view else { return }
                show(view.selfTestTrim())
            }
            return
        }
        if scene == "mindfold", view.model.isBoard, !view.model.embedded {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                guard let view = view else { return }
                show(view.selfTestMindFold())
            }
            return
        }
        if scene == "mathpaste", view.model.isBoard, !view.model.embedded {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                view?.selfTestMathPaste { show($0) }
            }
            return
        }
        if scene == "textedge", !view.model.isBoard, !view.model.embedded {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                guard let view = view else { return }
                show(view.selfTestTextEdge())
            }
            return
        }
        if scene == "voice", view.model.isBoard, !view.model.embedded {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                guard let view = view else { return }
                show(view.selfTestVoice())
            }
            return
        }
        if scene == "placemarks", !view.model.isBoard, !view.model.embedded {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                view?.selfTestPlaceMarks { show($0) }
            }
            return
        }
        if scene == "winsplit" || scene == "winfull" || scene == "clip" || scene == "pills" || scene == "wintuck" || scene == "windock" || (scene == "winover" || scene == "winovertabs"), view.model.isBoard,
           !view.model.embedded, !sceneDone,
           let library = library {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                guard let view = view else { return }
                var meta: NotebookMeta?
                if let pdf = makeOutlinePDF(), let made = library.importDocument(from: pdf, into: view.model.meta.folderID) {
                    library.setBoardHome(made.id, board: view.model.meta.id)
                    meta = library.notebook(made.id) ?? made
                }
                guard let open = meta else { return }
                view.placeCard(for: open, at: CGPoint(x: view.bounds.width * 0.75, y: view.bounds.height * 0.3))
                if scene == "wintuck" || scene == "windock" {
                    Task { await WindowSelfTest.run(view, library, open, split: scene == "wintuck") }
                    return
                }
                view.model.openCard(open.id)
                if (scene == "winover" || scene == "winovertabs") {
                    // 視窗左上那顆「關閉」在螢幕上的位置，真的點得到視窗、點不到底下的工具列
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak view] in
                        guard let view = view, let window = view.window else { return }
                        let inner = NotebookView.openViews.allObjects.first { $0.model.embedded && $0.window != nil }
                        let r = inner.map { $0.convert($0.bounds, to: nil) } ?? .zero
                        let ok = inner != nil && r.minY < 160 && r.minX < 60
                        print("[場景結果] \(ok ? "對" : "不對")：視窗裡的筆記本在螢幕上 \(Int(r.minX)), \(Int(r.minY))，螢幕 \(Int(window.bounds.width))×\(Int(window.bounds.height))；白板工具列高 \(Int(view.topBarHeight))")
                    }
                }
            }
            return
        }
        if scene == "linkedit" || scene == "texttidy" {
            let tidy = scene == "texttidy"
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                guard let view = view else { return }
                show(view.selfTestLinkEdit(tidy: tidy))
            }
            return
        }
        if scene == "frametap", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                view?.selfTestFrameTap { show($0) }
            }
            return
        }
        if scene == "linkdrop", view.model.isBoard, !view.model.embedded, !sceneDone {
            sceneDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                view?.selfTestLinkDrop { show($0) }
            }
            return
        }
        if scene == "textlinks" || scene == "textstyle" {
            let panel = scene == "textstyle"
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak view] in
                view?.selfTestLinks(panel: panel)
            }
            return
        }
        if let scene = scene, scene.hasPrefix("strokes"), view.model.isBoard {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak view] in
                guard let view = view else { return }
                show("畫布上的資料：" + view.boardInkInfo + "\n（下面看得到白色的筆跡＝畫得出來；一片空白＝畫不出來）")
            }
            return
        }
        guard scene == "tiledboard" || scene == "boardimage" else { return }
        let images = scene == "boardimage"
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak view] in
            guard let view = view else { return }
            if images {
                Task { @MainActor in show(await view.selfTestImages()) }
            } else {
                show(view.selfTestTiles())
            }
        }
    }

    /// 放圖的測試用：像照片的 JPEG（1200 萬像素、有細節）、大張截圖（PNG、沒有透明）、有透明的 PNG（v12.17.69）
    nonisolated static func photoSamples() -> (photo: Data, shot: Data, clear: Data) {
        func draw(_ w: CGFloat, _ h: CGFloat, opaque: Bool, noisy: Bool) -> UIImage {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = opaque
            return UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format).image { ctx in
                if opaque {
                    UIColor.white.setFill()
                    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                }
                var seed: UInt64 = 7
                for i in 0 ..< (noisy ? 6000 : 60) {
                    seed = seed &* 6364136223846793005 &+ 1442695040888963407
                    let x = CGFloat(seed >> 40 & 0xFFFF) / 65535 * w, y = CGFloat(seed >> 20 & 0xFFFF) / 65535 * h
                    UIColor(hue: CGFloat(i % 97) / 97, saturation: 0.6, brightness: 0.8, alpha: 1).setFill()
                    ctx.fill(CGRect(x: x, y: y, width: w / 40, height: h / 60))
                }
            }
        }
        return (draw(4000, 3000, opaque: true, noisy: true).jpegData(compressionQuality: 0.92) ?? Data(),
                draw(3000, 2000, opaque: true, noisy: false).pngData() ?? Data(),
                draw(1200, 800, opaque: false, noisy: false).pngData() ?? Data())
    }

    /// 一張純色的測試圖，上面寫著尺寸
    static func testImage(_ width: CGFloat, _ height: CGFloat, _ color: UIColor) -> UIImage {
        let size = CGSize(width: width, height: height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: CGPoint.zero, size: size))
            let text = "\(Int(width))×\(Int(height))" as NSString
            text.draw(at: CGPoint(x: width * 0.08, y: height * 0.08),
                      withAttributes: [.font: UIFont.boldSystemFont(ofSize: min(width, height) * 0.16),
                                       .foregroundColor: UIColor.black])
        }
    }

    /// 一份 6 頁、有三層目錄的 PDF（放在暫存資料夾）
    private static func makeOutlinePDF() -> URL? {
        let doc = PDFDocument()
        let size = CGSize(width: 595, height: 842)
        for _ in 0 ..< 6 {
            guard let page = PDFPage(image: testImage(size.width, size.height, UIColor.white)) else { return nil }
            doc.insert(page, at: doc.pageCount)
        }
        let root = PDFOutline()
        doc.outlineRoot = root
        func add(_ title: String, _ index: Int, to parent: PDFOutline) -> PDFOutline {
            let item = PDFOutline()
            item.label = title
            if let page = doc.page(at: index) {
                item.destination = PDFDestination(page: page, at: CGPoint(x: 0, y: size.height))
            }
            parent.insertChild(item, at: parent.numberOfChildren)
            return item
        }
        let book = add("Electricity and Magnetism", 0, to: root)
        _ = add("Preface", 1, to: book)
        let chapter = add("1 Electrostatics", 2, to: book)
        _ = add("1.1 Electric charge", 2, to: chapter)
        _ = add("1.2 Conservation of charge", 3, to: chapter)
        _ = add("2 The electric potential", 4, to: book)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("目錄測試.pdf")
        try? FileManager.default.removeItem(at: url)
        return doc.write(to: url) ? url : nil
    }

    /// 把結果直接寫在畫面上方（截圖看）
    /// 場景 chapters／chapterpick（v12.17.36）：工數 9 頁（Chp1 p1、Chp2 p4（2.1 p5）、Chp3 p7）；
    /// 放 Chp2 的分冊卡片 → 打開（應該 3 頁）→ 分冊第一頁加一個方塊、大本第 4 頁看得到 → 後面多一頁（4 頁）→
    /// 大本前面插一頁、章裡插一頁 → 分冊重讀（5 頁、第一頁還是 Chp2 那頁）
    static func chapterTest(_ view: NotebookView, library: LibraryModel, pickOnly: Bool) {
        let book = library.addNotebook(inBoard: view.model.meta, title: "工數")
        var data = Store.loadNotebook(book.id)
        data.rows = (0 ..< 9).map { _ in PageRow() }
        let pid = { (i: Int) in data.rows[i].pages[0].id }
        let c1 = OutlineItem(title: "Chp1", pageID: pid(0))
        let c2 = OutlineItem(title: "Chp2", pageID: pid(3))
        var c21 = OutlineItem(title: "2.1 分離變數", pageID: pid(4))
        c21.parentID = c2.id
        let c3 = OutlineItem(title: "Chp3", pageID: pid(6))
        data.outline = [c1, c2, c21, c3]
        data.outlineManual = true
        // 圖釘：一個在分冊外面、一個在裡面（v12.17.69：以前從分冊存回去，圖釘和大綱的上一層會不見）
        var pinOut = BoardPin(name: "外面的圖釘", x: 50, y: 50)
        pinOut.pageID = pid(0)
        var pinIn = BoardPin(name: "裡面的圖釘", x: 60, y: 60)
        pinIn.pageID = pid(4)
        pinIn.group = "章"
        data.pins = [pinOut, pinIn]
        data.pinGroups = ["章"]
        Store.saveNotebook(data, id: book.id)
        let meta = library.notebook(book.id) ?? book
        if pickOnly {
            view.model.chapterPick = ChapterPickRequest(meta: meta, at: nil)
            return
        }
        var out: [String] = []
        let entries = Chapters.entries(data)
        out.append("大綱的章：" + entries.map { "\($0.title) p\($0.rows.lowerBound + 1)–\($0.rows.upperBound + 1)" }.joined(separator: "、"))
        guard let e2 = entries.first(where: { $0.title == "Chp2" }), let ref = Chapters.ref(for: e2, in: data) else { show("找不到 Chp2"); return }
        view.placeChapterCards(for: meta, [ref], at: CGPoint(x: view.bounds.width * 0.75, y: view.bounds.height * 0.5))
        guard let boardPage = view.model.notebook.rows.first?.pages.first?.id,
              let card = view.model.images(of: boardPage).first(where: { $0.chapter != nil }) else { show("沒有放上卡片"); return }
        out.append("卡片標題：\(card.caption ?? "")")
        view.model.openCard(meta.id, chapter: card.chapter, card: card.id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            guard let w = NotebookView.openViews.allObjects.first(where: { $0.model.chapter != nil }) else { show(out.joined(separator: "\n") + "\n沒有打開分冊視窗"); return }
            out.append("分冊打開：\(w.model.notebook.rows.count) 頁（應該 3）、第一頁是大本第 4 頁：\(w.model.notebook.rows.first?.pages.first?.id == pid(3) ? "是" : "否")")
            // 分冊第一頁加一個方塊
            var box = TextBox()
            box.text = "在分冊裡寫的"
            box.fontSize = 28
            box.x = 60; box.y = 80
            box.rgba = [0, 0, 0, 1]
            if let first = w.model.notebook.rows.first?.pages.first?.id {
                w.selfTestSetTexts([box], pageID: first)
            }
            w.model.save()
            let full = Store.loadNotebook(meta.id)
            out.append("大本第 4 頁看得到：\((full.rows[3].pages[0].texts ?? []).contains { $0.text == "在分冊裡寫的" } ? "是" : "否")；大本還是 \(full.rows.count) 頁")
            out.append("分冊裡看到的圖釘 \(w.model.notebook.pins?.count ?? 0) 個（應該 1）；存回大本後：大綱 \(full.outline?.count ?? 0) 項（應該 4）、"
                       + "2.1 還在 Chp2 底下：\(full.outline?.first(where: { $0.id == c21.id })?.parentID == c2.id ? "是" : "否")、"
                       + "圖釘 \(full.pins?.count ?? 0) 個（應該 2）、分組 \(full.pinGroups ?? [])、自己排的順序：\(full.outlineManual == true ? "還在" : "不見了")")
            // 後面多一頁
            w.adjustChapter(before: 0, after: 1)
            let card2 = view.model.images(of: boardPage).first { $0.id == card.id }
            out.append("後面多一頁：\(w.model.notebook.rows.count) 頁（應該 4）；卡片記住 after=\(card2?.chapter?.after ?? -9)")
            // 大本前面插一頁、章裡（2.1 前面）插一頁
            var big = Store.loadNotebook(meta.id)
            big.rows.insert(PageRow(), at: 4)
            big.rows.insert(PageRow(), at: 1)
            Store.saveNotebook(big, id: meta.id)
            w.reloadChapter()
            out.append("大本插兩頁後：分冊 \(w.model.notebook.rows.count) 頁（應該 5）、第一頁還是 Chp2：\(w.model.notebook.rows.first?.pages.first?.id == pid(3) ? "是" : "否")")
            show(out.joined(separator: "\n"))
        }
    }

    /// 場景 filesafe（v12.17.69）：檔案壞掉、一時讀不到、數字壞掉、搬資料夾撞名或搬不動：原本的東西都要還在
    static func fileSafety(_ library: LibraryModel) {
        var out: [String] = []
        var bad = 0
        func check(_ ok: Bool, _ what: String) {
            out.append((ok ? "✓ " : "✗ ") + what)
            if !ok { bad += 1 }
        }
        let fm = FileManager.default
        func kept(_ dir: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix("讀不出來-") }.map { dir.appendingPathComponent($0) }
        }
        func ink(_ n: Int, _ seed: UInt64) -> PKDrawing {
            PKDrawing(strokes: BoardTileCheck.makeStrokes(count: n, markers: 0, origin: CGPoint(x: 40, y: 40),
                                                          spread: CGSize(width: 400, height: 600), seed: seed))
        }
        let junk = Data("這不是筆記的檔案".utf8)
        let book = library.addNotebook(in: nil, title: "壞檔測試")

        // 1. 筆跡檔壞掉：先顯示空白，存新的時候原本的改名留著
        let page = Store.loadNotebook(book.id).rows[0].pages[0].id
        Store.saveDrawing(ink(5, 11), pageID: page)
        let file = Store.drawingURL(page)
        try? junk.write(to: file)
        let empty = Store.loadDrawing(page).strokes.isEmpty
        Store.saveDrawing(ink(2, 12), pageID: page)
        let left = kept(file.deletingLastPathComponent())
        check(empty && left.count == 1 && left.first.flatMap { try? Data(contentsOf: $0) } == junk && Store.loadDrawing(page).strokes.count == 2,
              "筆跡檔壞掉：原本的改名留著（\(left.count) 個），新寫的 \(Store.loadDrawing(page).strokes.count) 筆存好")

        // 2. 一時讀不到（記憶體、檔案開太多）：存檔時讀得到了，新舊合在一起
        let second = library.addNotebook(in: nil, title: "一時讀不到")
        let page2 = Store.loadNotebook(second.id).rows[0].pages[0].id
        Store.saveDrawing(ink(5, 21), pageID: page2)
        let file2 = Store.drawingURL(page2)
        try? fm.setAttributes([.posixPermissions: 0], ofItemAtPath: file2.path)
        let blind = Store.loadDrawing(page2).strokes.count
        try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file2.path)
        Store.saveDrawing(ink(2, 22), pageID: page2)
        let both = Store.loadDrawing(page2).strokes.count
        check(blind == 0 && both == 7, "一時讀不到（當時看到 \(blind) 筆）：之後新舊合起來 \(both) 筆（應該 7）")

        // 3. 筆記本的頁面清單壞掉：用最近的歷史版本，壞的留著
        var data = Store.loadNotebook(book.id)
        data.rows.append(PageRow())
        data.rows.append(PageRow())
        Store.saveNotebook(data, id: book.id)
        let snap = Store.makeSnapshot(data, id: book.id, manual: true, reason: "測試")
        Store.finishPendingSaves()
        let url = Store.notebookURL(book.id)
        try? junk.write(to: url)
        let back = Store.loadNotebook(book.id)
        Store.saveNotebook(back, id: book.id)
        Store.finishPendingSaves()
        check(snap != nil && back.rows.count == 3 && back.rows[0].pages[0].id == page && kept(url.deletingLastPathComponent()).count == 1
                && Store.loadNotebook(book.id).rows.count == 3,
              "頁面清單壞掉：用歷史版本的 \(back.rows.count) 頁（應該 3），壞的留著 \(kept(url.deletingLastPathComponent()).count) 個")

        // 4. 首頁的清單壞掉：用上次的備份
        let lib = library.library
        Store.saveLibrary(lib)
        _ = Store.loadLibrary()                                 // 成功讀到：留一份備份
        try? junk.write(to: Store.libraryURL)
        let again = Store.loadLibrary()
        let asideLib = kept(Store.systemDir).count
        Store.saveLibrary(lib)
        check(again.notebooks.count == lib.notebooks.count && asideLib == 1,
              "首頁清單壞掉：備份裡 \(again.notebooks.count) 本（應該 \(lib.notebooks.count)），壞的留著 \(asideLib) 個")

        // 5. 座標壞掉（不是數字）：以前整本都存不進去
        var broken = Store.loadNotebook(book.id)
        var t = TextBox()
        t.text = "座標壞掉的方塊"
        t.x = CGFloat.nan
        t.width = CGFloat.infinity
        broken.rows[0].pages[0].texts = [t]
        Store.saveNotebook(broken, id: book.id)
        Store.finishPendingSaves()
        let saved = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(NotebookData.self, from: $0) }
        let savedText = saved?.rows.first?.pages.first?.texts?.first
        check(savedText?.text == "座標壞掉的方塊" && savedText?.x == 0, "座標是壞的數字：整本照樣存得進去")

        // 6. 搬資料夾，那邊已經有同名的（清單裡沒有的）：兩邊的檔案都在
        let a = library.addFolder(in: nil, name: "要搬的")
        let b = library.addFolder(in: nil, name: "目的地")
        let inside = library.addNotebook(in: a.id, title: "裡面的本子")
        let page3 = Store.loadNotebook(inside.id).rows[0].pages[0].id
        Store.saveDrawing(ink(4, 31), pageID: page3)
        let clash = Store.folderPath(b.id).appendingPathComponent("要搬的", isDirectory: true)
        try? fm.createDirectory(at: clash, withIntermediateDirectories: true)
        try? junk.write(to: clash.appendingPathComponent("我自己放的.txt"))
        library.moveItems([.folder(a.id)], to: b.id)
        let mine = (fm.enumerator(atPath: Store.folderPath(b.id).path)?.compactMap { $0 as? String } ?? []).contains { $0.hasSuffix("我自己放的.txt") }
        check(Store.folderPath(a.id).path.hasPrefix(Store.folderPath(b.id).path) && Store.loadDrawing(page3).strokes.count == 4 && mine,
              "搬資料夾撞到同名：筆跡 \(Store.loadDrawing(page3).strokes.count) 筆還在、原本放在那邊的檔案\(mine ? "也在" : "不見了")")

        // 7. 搬不動（目的地不能寫）：整個不搬，清單也不變
        let locked = library.addFolder(in: nil, name: "鎖住的")
        let lockedDir = Store.folderPath(locked.id)
        Store.ensureDir(lockedDir)
        try? fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lockedDir.path)
        library.moveItems([.notebook(second.id)], to: locked.id)
        let stays = library.notebook(second.id)?.folderID == nil && Store.exists(Store.notebookURL(second.id)) && Store.loadDrawing(page2).strokes.count == 7
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDir.path)
        check(stays, "搬不動的時候：留在原位、內容都在")

        // 8. 圖片在背景存：還沒寫完就讀得到，寫完檔案在
        let name = Store.saveImage(testImage(800, 600, .systemTeal), pageID: page) ?? ""
        let early = Store.loadImage(name, pageID: page) != nil
        Store.finishPendingSaves()
        check(early && Store.exists(Store.imagesDir(page).appendingPathComponent(name)), "圖片在背景存：馬上讀得到、檔案也寫好了")

        // 9. 複製一本：頁數、筆跡都一樣，原本的沒動
        let copy = library.duplicateNotebook(second.id, into: nil, title: "一時讀不到 副本")
        let copyPage = copy.flatMap { Store.loadNotebook($0).rows.first?.pages.first?.id }
        check(copyPage != nil && copyPage != page2 && copyPage.map { Store.loadDrawing($0).strokes.count } == 7 && Store.loadDrawing(page2).strokes.count == 7,
              "複製一本：副本 \(copyPage.map { Store.loadDrawing($0).strokes.count } ?? -1) 筆，原本的 7 筆沒動")
        Store.finishPendingSaves()
        check(Store.waitingCount == 0, "排隊的都寫完了（剩 \(Store.waitingCount) 個）")
        out.insert(bad == 0 ? "檔案安全：全部通過" : "檔案安全：有 \(bad) 個不對", at: 0)
        show(out.joined(separator: "\n"))
    }

    /// 筆記本、白板、資料夾同名：名字不加「 2」、磁碟上各放各的、寫的字不會混在一起；同一種的照舊加「 2」（v12.17.76）
    private static func sameName(_ library: LibraryModel) {
        var lines: [String] = [], bad = 0
        func check(_ ok: Bool, _ text: String) { lines.append((ok ? "對：" : "不對：") + text); if !ok { bad += 1 } }
        func name(_ id: UUID) -> String { library.notebook(id)?.title ?? "（不見了）" }
        func dir(_ id: UUID) -> String { Store.notebookDir(id).standardizedFileURL.path }
        func write(_ id: UUID, _ count: Int) {
            guard let page = Store.loadNotebook(id).rows.first?.pages.first else { return }
            Store.saveDrawing(PKDrawing(strokes: BoardTileCheck.makeStrokes(count: count, markers: 0, origin: CGPoint(x: 60, y: 60),
                                                                            spread: CGSize(width: 300, height: 300))), pageID: page.id)
        }
        func ink(_ id: UUID) -> Int {
            guard let page = Store.loadNotebook(id).rows.first?.pages.first else { return -1 }
            return Store.loadDrawing(page.id).strokes.count
        }
        let folder = library.addFolder(in: nil, name: "電磁學")
        let book = library.addNotebook(in: nil, title: "電磁學").id
        let board = library.addBoard(in: nil, title: "電磁學", width: 100 * 842, height: 100 * 595).id
        check(name(book) == "電磁學" && name(board) == "電磁學" && library.folder(folder.id)?.name == "電磁學", "資料夾、筆記本、白板都叫電磁學")
        check(Set([dir(book), dir(board), Store.folderPath(folder.id).standardizedFileURL.path]).count == 3, "磁碟上放在三個不同的地方")
        write(book, 5)
        write(board, 8)
        Store.finishPendingSaves()
        check(ink(book) == 5 && ink(board) == 8, "各寫各的：筆記本 \(ink(book)) 筆、白板 \(ink(board)) 筆")

        let book2 = library.addNotebook(in: nil, title: "電磁學").id
        let board2 = library.addBoard(in: nil, title: "電磁學", width: 100 * 842, height: 100 * 595).id
        check(name(book2) == "電磁學 2" && name(board2) == "電磁學 2", "同一種的照舊加 2：\(name(book2))、\(name(board2))")

        // 以前被加了 2 的：直接改名回來
        let other = library.addBoard(in: nil, title: "量子 2", width: 100 * 842, height: 100 * 595).id
        let quantum = library.addNotebook(in: nil, title: "量子").id
        write(other, 6)
        library.renameNotebook(other, to: "量子")
        Store.finishPendingSaves()
        check(name(other) == "量子" && name(quantum) == "量子" && dir(other) != dir(quantum) && ink(other) == 6, "白板「量子 2」改名成「量子」：\(name(other))，筆跡還在")

        library.moveItems([.notebook(book), .notebook(board)], to: folder.id)
        check(name(book) == "電磁學" && name(board) == "電磁學" && ink(book) == 5 && ink(board) == 8, "一起搬進資料夾：名字、筆跡都沒變")
        library.moveToTrash(.notebook(board))
        library.restore(.notebook(board))
        check(name(board) == "電磁學" && ink(board) == 8, "白板刪掉再復原：\(name(board))，\(ink(board)) 筆")
        let copy = library.duplicateNotebook(board, into: nil, title: "量子")
        check(copy.map { name($0) == "量子 2" && ink($0) == 8 } ?? false, "複製白板撞到同名的白板：\(copy.map { name($0) } ?? "沒有複製成功")")
        library.moveItems([.notebook(book), .notebook(board)], to: nil)
        check(name(book) == "電磁學" && name(board) == "電磁學", "搬回首頁：\(name(book))、\(name(board))")

        do {
            _ = try RemoteAPI.target("量子")
            check(false, "Claude 用名稱找到兩本，應該要問是哪一本")
        } catch let e as RemoteError {
            check(e.message.contains("筆記本 \(quantum.uuidString)") && e.message.contains("白板 \(other.uuidString)"), "Claude 用名稱找：會列出兩本的編號")
        } catch { check(false, "\(error)") }
        library.goHome()
        lines.append("不對的 \(bad) 個")
        show(lines.joined(separator: "\n"))
    }

    static func show(_ text: String) {
        print(text)
        print(StackGauge.text)
        print("[場景結果]")                                  // sim.yml 等到這一行才截圖（v12.17.66）
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let window = scene.keyWindow else { return }
        let label = UILabel()
        label.numberOfLines = 0
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = .white
        label.text = text
        let width = window.bounds.width - 60
        let size = label.sizeThatFits(CGSize(width: width - 28, height: CGFloat.greatestFiniteMagnitude))
        let box = UIView(frame: CGRect(x: 30, y: 150, width: width, height: size.height + 24))
        box.backgroundColor = UIColor(red: 0.05, green: 0.14, blue: 0.32, alpha: 0.95)
        box.layer.cornerRadius = 12
        box.isUserInteractionEnabled = false
        label.frame = CGRect(x: 14, y: 12, width: width - 28, height: size.height)
        box.addSubview(label)
        window.addSubview(box)
    }
}

/// 區網服務的自動測試（v12.17.0）：用 URLSession 連 127.0.0.1，結果和拿回來的頁面圖顯示在右下角
@MainActor
enum RemoteSelfTest {
    static let base = "http://127.0.0.1:\(RemoteAccess.port)"
    static var token = ""
    static var lastMs = 0                               // 上一個請求花了幾毫秒（v12.17.1：找出哪一步慢）

    static func call(_ method: String, _ path: String, _ body: Any? = nil) async -> (Int, Data) {
        guard let url = URL(string: base + path) else { return (0, Data()) }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 45                         // 跟 Mac 端的工具一樣（12 秒在雲端機器很慢時會誤判；v12.17.69）
        if !token.isEmpty { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body = body {
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let start = Date()
        defer { lastMs = Int(Date().timeIntervalSince(start) * 1000) }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            return ((resp as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch {
            return (-1, Data(error.localizedDescription.utf8))
        }
    }

    /// 加一行結果，馬上更新右下角的面板（逾時的話截圖也看得到做到哪）
    static func step(_ lines: inout [String], _ line: String) {
        lines.append(line + "（\(lastMs) ms）")
        overlay(lines.joined(separator: "\n"), image: nil)
    }

    static func json(_ d: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
    }

    /// v12.17.43：圖釘、區塊（加、改、刪、跳過去，一步上一步）
    /// v12.17.64（另一個 Claude 用白板的回饋）：座標讀寫一致、沒打開也量得到數學式、只讀一塊範圍、區塊跟著撐大
    static func runFit(_ view: NotebookView, library: LibraryModel?) async {
        var lines = ["Claude 連線：座標、量大小、範圍、區塊（v12.17.64）"]
        var oks = 0, total = 0
        func check(_ ok: Bool, _ text: String) {
            total += 1
            if ok { oks += 1 }
            lines.append((ok ? "✅ " : "❌ ") + text)
            overlay(lines.joined(separator: "\n"), image: nil)
            print("remotefit：" + (ok ? "✅ " : "❌ ") + text)
        }
        func num(_ v: Any?) -> Double { (v as? Double) ?? Double((v as? Int) ?? -9999) }
        let access = RemoteAccess.shared
        access.enabled = true
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        let (_, d1) = await call("POST", "/pair", ["code": access.pairCode])
        token = json(d1)["token"] as? String ?? ""
        let id = view.model.meta.id.uuidString
        let c = view.remoteVisibleRect()?.rect ?? CGRect(x: 41000, y: 29000, width: 1200, height: 900)
        let x0 = (c.minX + 80).rounded(), y0 = (c.minY + 80).rounded()

        // 1. 有框的方塊：寫進去的 x、y 讀回來一樣
        let (s1, a1) = await call("POST", "/notebooks/\(id)/texts", ["boxes": [
            ["key": "a", "text": "有框的方塊", "x": x0, "y": y0, "frame": "blue", "size": 20],
            ["key": "b", "text": "圓頭 $E=mc^2$", "x": x0, "y": y0 + 120, "frame": "#73B8FF", "shape": 2, "size": 20]]])
        print("remotefit：加兩個方塊 \(s1)，\(lastMs) ms")
        let boxes = (json(a1)["boxes"] as? [[String: Any]]) ?? []
        let bA = boxes.first { $0["key"] as? String == "a" } ?? [:]
        let bB = boxes.first { $0["key"] as? String == "b" } ?? [:]
        check(abs(num(bA["x"]) - x0) < 0.6 && abs(num(bA["y"]) - y0) < 0.6,
              "有框方塊寫 (\(Int(x0)), \(Int(y0))) 讀回 (\(num(bA["x"])), \(num(bA["y"])))")
        check(abs(num(bB["x"]) - x0) < 1.5 && abs(num(bB["y"]) - (y0 + 120)) < 1.5,
              "數學式方塊寫 y \(Int(y0 + 120)) 讀回 (\(num(bB["x"])), \(num(bB["y"])))")
        let idA = bA["id"] as? String ?? ""
        let (_, p1) = await call("PATCH", "/notebooks/\(id)/texts/\(idA)", ["x": x0 + 37, "y": y0 + 11, "w": 300])
        let pb = (json(p1)["box"] as? [String: Any]) ?? [:]
        check(abs(num(pb["x"]) - (x0 + 37)) < 0.6 && abs(num(pb["y"]) - (y0 + 11)) < 0.6 && abs(num(pb["w"]) - 300) < 1.5,
              "改位置、外框寬 300：讀回 x \(num(pb["x"])) y \(num(pb["y"])) w \(num(pb["w"]))")

        // 2. 只讀一塊範圍
        let q = "x=\(Int(x0 - 10))&y=\(Int(y0 - 10))&w=400&h=80"
        let (_, r1) = await call("GET", "/notebooks/\(id)?" + q)
        let page0 = ((json(r1)["pages"] as? [[String: Any]]) ?? []).first ?? [:]
        let inRegion = (page0["texts"] as? [[String: Any]])?.count ?? -1
        check(inRegion == 1, "讀一塊範圍：\(inRegion) 個方塊（應該 1）；整份回傳 \(r1.count) 位元組")
        let (_, m0) = await call("GET", "/notebooks/\(id)/measure?" + q)
        check(((json(m0)["boxes"] as? [[String: Any]])?.count ?? -1) == 1, "量一塊範圍：\((json(m0)["boxes"] as? [[String: Any]])?.count ?? -1) 個")

        // 3. 沒打開的白板也量得到數學式排好的高度
        if let library = library {
            let closed = library.addBoard(in: nil, title: "沒打開的白板", width: 100 * 842, height: 100 * 595)
            let cid = closed.id.uuidString
            let tall = "$$\\int_0^1 \\frac{x^2}{1+x}\\,dx = \\sum_{n=0}^{\\infty} \\frac{(-1)^n}{n+3}$$"
            let (s3, a3) = await call("POST", "/notebooks/\(cid)/texts", ["boxes": [["key": "m", "text": tall, "x": 1000, "y": 1000, "size": 20]]])
            let mb = ((json(a3)["boxes"] as? [[String: Any]]) ?? []).first ?? [:]
            let mid = mb["id"] as? String ?? ""
            let (_, m1) = await call("GET", "/notebooks/\(cid)/measure?ids=\(mid)")
            let one = ((json(m1)["boxes"] as? [[String: Any]]) ?? []).first ?? [:]
            check(s3 == 200 && one["measured"] as? Bool == true && one["by"] as? String == "layout" && num(one["h"]) > 45,
                  "沒打開的白板量數學式：measured \(one["measured"] ?? "?")、by \(one["by"] ?? "?")、h \(num(one["h"]))（字估的會只有一行高）")
        } else {
            check(false, "沒有 library，沒辦法建沒打開的白板")
        }

        // 4. 區塊跟著撐大
        let fx = x0, fy = y0 + 300
        _ = await call("POST", "/notebooks/\(id)/marks", ["frames": ["add": [["name": "測試區塊", "x": fx, "y": fy, "w": 300, "h": 120]]]] as [String: Any])
        try? await Task.sleep(nanoseconds: 300_000_000)
        let (_, a4) = await call("POST", "/notebooks/\(id)/texts", ["boxes": [["text": "一段很長的字\n第二行\n第三行\n第四行\n第五行", "x": fx + 40, "y": fy + 30, "width": 420, "size": 20]]])
        let grown = (json(a4)["framesGrown"] as? [String]) ?? []
        let frame = (view.model.notebook.frames ?? []).first { $0.name == "測試區塊" }
        check(grown == ["測試區塊"] && (frame?.width ?? 0) > 440 && (frame?.height ?? 0) > 120,
              "方塊撐出區塊：framesGrown \(grown)、區塊變成 \(Int(frame?.width ?? 0))×\(Int(frame?.height ?? 0))")
        let (_, r2) = await call("GET", "/notebooks/\(id)?" + "x=\(Int(fx))&y=\(Int(fy))&w=100&h=100")
        check(((json(r2)["frames"] as? [[String: Any]]) ?? []).contains { $0["name"] as? String == "測試區塊" }, "讀白板回 frames")
        try? await Task.sleep(nanoseconds: 300_000_000)
        view.history.undo()
        let back = (view.model.notebook.frames ?? []).first { $0.name == "測試區塊" }
        check(back?.width == 300 && back?.height == 120, "上一步一次：區塊回 \(Int(back?.width ?? 0))×\(Int(back?.height ?? 0))、方塊拿掉")
        // 5. v12.17.65：有分組的圖釘要出現在圖釘清單（以前分組沒登記，清單裡看不到）
        _ = await call("POST", "/notebooks/\(id)/marks", ["pins": ["add": [
            ["name": "第 2 章", "x": fx + 20, "y": fy - 40, "color": "黃", "symbol": "2", "group": "章"],
            ["name": "2.1 定態", "x": fx + 120, "y": fy - 40, "color": "藍", "group": "第 2 章"]]]] as [String: Any])
        let groupsNow = view.model.notebook.pinGroups ?? []
        check(groupsNow.contains("章") && groupsNow.contains("第 2 章"), "Claude 給的分組有登記：\(groupsNow)")
        // 舊資料（分組沒登記）也要列得出來
        var old = view.model.notebook
        old.pinGroups = []
        check(old.allPinGroups.contains("章"), "舊資料沒登記的分組也列出來：\(old.allPinGroups)")
        lines.insert("\(oks)／\(total) 通過", at: 1)
        overlay(lines.joined(separator: "\n"), image: nil)
        print("remotefit 完成 \(oks)／\(total)")
        try? await Task.sleep(nanoseconds: 500_000_000)
        let host = UIHostingController(rootView: PinListView(model: view.model, close: {}))
        host.modalPresentationStyle = .formSheet
        host.preferredContentSize = CGSize(width: 340, height: 460)
        Presenter.present(host)
    }

    static func runMarks(_ view: NotebookView) async {
        var lines: [String] = []
        let access = RemoteAccess.shared
        access.enabled = true
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        let (_, d1) = await call("POST", "/pair", ["code": access.pairCode])
        token = json(d1)["token"] as? String ?? ""
        let id = view.model.meta.id.uuidString
        let c = view.remoteVisibleRect()?.rect ?? CGRect(x: 41000, y: 29000, width: 1200, height: 900)
        let add: [String: Any] = [
            "pins": ["add": [["name": "拉氏轉換", "x": c.midX - 300, "y": c.midY - 150, "color": "紅橘", "symbol": "1"],
                             ["name": "傅立葉級數", "x": c.midX + 250, "y": c.midY - 150, "color": "綠", "symbol": "2", "group": "第四章"]]],
            "frames": ["add": [["name": "第三章 拉氏轉換", "x": c.midX - 450, "y": c.midY - 80, "w": 400, "h": 300, "color": "橘"],
                               ["name": "第四章 傅立葉", "x": c.midX + 50, "y": c.midY - 80, "w": 400, "h": 300, "color": "藍"]]]
        ]
        let (s2, d2) = await call("POST", "/notebooks/\(id)/marks", add)
        let j2 = json(d2)
        step(&lines, "加 2 個圖釘、2 個區塊：\(s2)，圖釘 \((j2["addedPins"] as? [Any])?.count ?? -1)、區塊 \((j2["addedFrames"] as? [Any])?.count ?? -1)" + (s2 == 200 ? "" : " " + String(decoding: d2.prefix(120), as: UTF8.self)))
        let (s3, d3) = await call("POST", "/notebooks/\(id)/marks", [
            "pins": ["update": [["id": "拉氏轉換", "rename": "拉氏轉換（重點）", "color": "黃"]]],
            "frames": ["update": [["id": "第四章 傅立葉", "w": 520, "locked": true]]]
        ] as [String: Any])
        step(&lines, "改名、改色、改大小、鎖住：\(s3) " + String(decoding: d3.prefix(80), as: UTF8.self))
        let (s4, d4) = await call("POST", "/notebooks/\(id)/marks", ["frames": ["delete": ["第四章 傅立葉"]]] as [String: Any])
        step(&lines, "刪鎖住的區塊（應該 400）：\(s4) " + String(decoding: d4.prefix(60), as: UTF8.self))
        let (s5, d5) = await call("GET", "/notebooks/\(id)/marks")
        let j5 = json(d5)
        let pins = (j5["pins"] as? [[String: Any]]) ?? []
        let frames = (j5["frames"] as? [[String: Any]]) ?? []
        step(&lines, "讀回來：\(s5)，圖釘 " + pins.map { "\($0["name"] ?? "")／\($0["color"] ?? "")" }.joined(separator: "、")
             + "；區塊 " + frames.map { "\($0["name"] ?? "") w\($0["w"] ?? "")\(($0["locked"] as? Bool) == true ? " 鎖" : "")" }.joined(separator: "、"))
        let (s6, d6) = await call("POST", "/notebooks/\(id)/marks/jump", ["pin": "傅立葉級數"])
        step(&lines, "跳到圖釘：\(s6) " + String(decoding: d6.prefix(60), as: UTF8.self))
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        let vis = view.remoteVisibleRect()?.rect ?? .zero
        step(&lines, String(format: "跳過去後畫面中心 (%.0f, %.0f)，圖釘在 (%.0f, %.0f)", vis.midX, vis.midY, c.midX + 250, c.midY - 150))
        view.history.undo()
        let afterUndo = (view.model.notebook.pins ?? []).count
        view.history.undo()
        view.history.undo()
        step(&lines, "上一步一次：剩 \(afterUndo) 個圖釘（應該 2：還原改名那一步）；再兩次：\((view.model.notebook.pins ?? []).count) 個圖釘、\((view.model.notebook.frames ?? []).count) 個區塊（應該 0、0）")
    }

    static func run(_ view: NotebookView) async {
        var lines: [String] = []
        let access = RemoteAccess.shared
        access.enabled = true
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        step(&lines, "服務：" + access.status + "　" + access.address)
        let (s0, _) = await call("GET", "/notebooks")
        step(&lines, "沒配對就讀：\(s0)（應該 401）")
        let (s1, d1) = await call("POST", "/pair", ["code": access.pairCode])
        token = json(d1)["token"] as? String ?? ""
        step(&lines, "配對：\(s1)，鑰匙 \(token.count) 字")
        let (s2, d2) = await call("GET", "/notebooks")
        let count = (json(d2)["notebooks"] as? [Any])?.count ?? -1
        step(&lines, "列出筆記本：\(s2)，\(count) 本")
        let board = view.model.isBoard
        let id = view.model.meta.id.uuidString
        if !board {
            let page: [String: Any] = ["boxes": [["text": "第二頁：Claude 加的頁", "size": 26, "bold": true, "frame": "none"] as [String: Any]]]
            let (s3, d3) = await call("POST", "/notebooks/\(id)/pages", ["after": 1, "pages": [page]] as [String: Any])
            step(&lines, "加一頁：\(s3) " + String(decoding: d3.prefix(80), as: UTF8.self))
            try? await Task.sleep(nanoseconds: 800_000_000)
        }
        var c: [String: Any] = ["key": "c", "text": "例：3×5 矩陣、rank 2 → nullity 3",
                                "frame": ["color": "#F2C74F", "mode": 0, "shape": 2] as [String: Any]]
        if !board {
            c["x"] = 330
            c["y"] = 230
        }
        let boxes: [[String: Any]] = [
            ["key": "t", "text": "秩—零度定理（Rank–Nullity）", "size": 24, "bold": true, "frame": "none"],
            ["key": "a", "text": "$\\operatorname{rank}(A)+\\operatorname{nullity}(A)=n$", "frame": "#73B8FF"],
            ["key": "b", "text": "映射前的維度 = 像的維度 + 被壓到 0 的維度", "frame": "blue"],
            c
        ]
        let (s4, d4) = await call("POST", "/notebooks/current/texts", [
            "page": "current",
            "boxes": boxes,
            "links": [["from": "a", "to": "b"], ["from": "a", "to": "c", "route": "curve"]] as [[String: Any]]
        ] as [String: Any])
        let made = (json(d4)["boxes"] as? [[String: Any]]) ?? []
        step(&lines, "加文字方塊：\(s4)，\(made.count) 個" + (s4 == 200 ? "" : " " + String(decoding: d4.prefix(120), as: UTF8.self)))
        if let first = made.first?["id"] as? String {
            let (s5, _) = await call("PATCH", "/notebooks/\(id)/texts/\(first)", ["text": "秩—零度定理（Rank–Nullity Theorem）"])
            step(&lines, "改字：\(s5)")
        }
        let (s6, d6) = await call("GET", "/notebooks/\(id)?from=1&to=2")
        let pages = (json(d6)["pages"] as? [[String: Any]]) ?? []
        let texts = pages.map { (($0["texts"] as? [Any])?.count ?? 0) }
        step(&lines, "讀回來：\(s6)，頁數 \(pages.count)，每頁方塊 \(texts)")
        // v12.17.1：批次（整區往下移＋改字級＋加一個再連線）、實際大小、搜尋、放圖、手寫辨識、跳頁
        let ids = made.compactMap { $0["id"] as? String }
        if ids.count >= 3 {
            let a = ids[1], b = ids[2]
            let move: [String: Any] = ["rect": ["x": 0, "y": board ? -1 : 0, "w": 9_999_999, "h": 9_999_999] as [String: Any], "dy": 40]
            let batchBody: [String: Any] = [
                "page": "current",
                "update": [["id": b, "size": 18] as [String: Any]],
                "move": move,
                "add": [["key": "n", "text": "batch 加的：nullity = 自由變數個數", "frame": "#73B8FF", "size": 16] as [String: Any]],
                "links": [["from": b, "to": "n", "route": "straight"] as [String: Any]]
            ]
            let (sb, db) = await call("POST", "/notebooks/\(id)/batch", batchBody)
            let done = (json(db)["done"] as? [String])?.joined(separator: "、") ?? String(decoding: db.prefix(120), as: UTF8.self)
            step(&lines, "批次：\(sb) \(done)")
            let (sm, dm) = await call("GET", "/notebooks/\(id)/measure?page=current")
            let mboxes = (json(dm)["boxes"] as? [[String: Any]]) ?? []
            let mathBox = mboxes.first { ($0["id"] as? String) == a }
            step(&lines, "實際大小：\(sm) 數學式方塊 w=\(mathBox?["w"] ?? "?") measured=\(mathBox?["measured"] ?? "?")")
        }
        let (ss, dsr) = await call("GET", "/search?q=nullity")
        step(&lines, "搜尋 nullity：\(ss) \((json(dsr)["hits"] as? [Any])?.count ?? -1) 筆")
        let dot = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 120)).image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 120))
            UIColor.white.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 80, y: 20, width: 80, height: 80))
        }
        let png = dot.pngData()?.base64EncodedString() ?? ""
        let (si, di) = await call("POST", "/notebooks/\(id)/images", ["page": "current", "data": png, "width": 120] as [String: Any])
        step(&lines, "放圖：\(si) " + String(decoding: di.prefix(60), as: UTF8.self))
        let (so, dso) = await call("GET", "/notebooks/\(id)/ocr?page=current")
        let ocrText = ((json(dso)["text"] as? String) ?? "").replacingOccurrences(of: "\n", with: "／")
        step(&lines, "辨識：\(so) " + String(ocrText.prefix(60)))
        let (sop, _) = await call("POST", "/open", ["notebook": id, "page": board ? 1 : 2] as [String: Any])
        step(&lines, "打開、跳頁：\(sop)")
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        let (s7, d7) = await call("GET", "/current")
        let cur = json(d7)
        step(&lines, "現在：\(s7) 第 \(cur["page"] ?? "?") 頁，看得到 \(cur["visible"] ?? "?")")
        try? await Task.sleep(nanoseconds: 800_000_000)            // 等數學式排好
        let (s8, d8) = await call("GET", "/notebooks/\(id)/image?page=current&width=700")
        step(&lines, "頁面圖：\(s8)，\(d8.count / 1024) KB")
        let (s9, d9) = await call("POST", "/notebooks", ["title": "Claude 新增的筆記本"])
        step(&lines, "新筆記本：\(s9) " + ((json(d9)["title"] as? String) ?? ""))
        overlay(lines.joined(separator: "\n"), image: s8 == 200 ? UIImage(data: d8) : nil)
    }

    private static weak var panelView: UIView?

    static func overlay(_ text: String, image: UIImage?) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let window = scene.keyWindow else { return }
        panelView?.removeFromSuperview()
        let w = window.bounds.width
        let panel = UIView()
        panel.backgroundColor = UIColor(red: 0.05, green: 0.14, blue: 0.32, alpha: 0.95)
        panel.layer.cornerRadius = 12
        panel.isUserInteractionEnabled = false
        let label = UILabel()
        label.numberOfLines = 0
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        label.text = text
        let textWidth: CGFloat = image == nil ? w - 80 : w * 0.55
        let size = label.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude))
        label.frame = CGRect(x: 12, y: 10, width: textWidth, height: size.height)
        panel.addSubview(label)
        var height = size.height + 20
        if let img = image {
            let iw = w - textWidth - 60
            let ih = min(iw * img.size.height / max(img.size.width, 1), 420)
            let iv = UIImageView(image: img)
            iv.contentMode = .scaleAspectFit
            iv.layer.borderColor = UIColor.white.cgColor
            iv.layer.borderWidth = 1
            iv.frame = CGRect(x: textWidth + 24, y: 10, width: iw, height: ih)
            panel.addSubview(iv)
            height = max(height, ih + 20)
        }
        panel.frame = CGRect(x: 30, y: window.bounds.height - height - 40, width: w - 60, height: height)
        window.addSubview(panel)
        panelView = panel
    }
}
