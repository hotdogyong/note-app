import PDFKit
import PencilKit
import SwiftUI
import UIKit

// PageCopySelfTest.swift（v12.17.85）：場景 copypage，縮略圖 ⋯ 的「拷貝這頁」和貼上。平常使用時什麼都不會做。
// 內容都是程式做的：一頁有字、圖、便利貼手寫、連線、紙膠帶、跳轉捷徑，旁邊一張旁頁；一頁課本（PDF）；一頁空白。
// 拷貝之後把原本那頁改掉，貼出來的要是拷貝那一刻的樣子；上一步、重做；貼成旁頁；貼到別本；存不進去的時候。
// 最後打開左上面板，讓選單開著給截圖看

@MainActor
enum PageCopySelfTest {
    /// 打開左上四方格面板（NotebookEditorView 給的）
    static var openPanel: (() -> Void)?

    private static var lines: [String] = []
    private static func say(_ ok: Bool, _ text: String) {
        lines.append((ok ? "對：" : "不對：") + text)
        print(lines.last ?? "")
    }
    private static func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    static func run(_ library: LibraryModel) {
        Task { @MainActor in
            let book = make(library)
            let other = library.addNotebook(in: nil, title: "另一本")
            _ = Store.loadNotebook(other.id)
            library.openNotebook = library.notebook(book.id) ?? book
            await wait(4)
            guard let v = NotebookView.openViews.allObjects.first(where: { $0.window != nil && !$0.model.isBoard }), let window = v.window else {
                print("不對：筆記本沒有打開\n[場景結果]")
                return
            }
            await steps(v, other, library)
            library.openNotebook = library.notebook(book.id)
            openPanel?()
            await wait(1.5)
            // 面板裡第一頁的 ⋯：打開選單，停在那裡給截圖看
            PageClipboard.shared.flashSeconds = 600
            v.copyPage(v.model.notebook.rows[0].pages[v.model.notebook.rows[0].mainIndex].id)
            await wait(1)
            print(openMenu(window))
            await wait(1.5)
            let bad = lines.filter { $0.hasPrefix("不對") }
            print("====== 結果：\(lines.count) 項，不對的 \(bad.count) 項")
            print(bad.joined(separator: "\n"))
            print("[場景結果]")
        }
    }

    // MARK: 內容

    private static func ink(_ n: Int, seed: UInt64, at y: CGFloat = 420) -> PKDrawing {
        PKDrawing(strokes: BoardTileCheck.makeStrokes(count: n, markers: 0, origin: CGPoint(x: 60, y: y), spread: CGSize(width: 440, height: 300), seed: seed))
    }

    private static func box(_ text: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 20) -> TextBox {
        var t = TextBox()
        t.text = text
        t.x = x
        t.y = y
        t.fontSize = size
        t.width = ceil((text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size)]).width) + 4     // 真的打字會記住寬度，縮略圖照它換行
        return t
    }

    private static func make(_ library: LibraryModel) -> NotebookMeta {
        var data = NotebookData(rows: (0 ..< 3).map { _ in PageRow() })
        data.rows[0].pages.append(NotePage())
        let main = data.rows[0].pages[0].id, side = data.rows[0].pages[1].id, last = data.rows[2].pages[0].id
        var jump = box("→ 第 3 頁", 60, 130)
        jump.jump = PageJump(notebook: nil, page: last)
        let a = box("電場", 60, 190), b = box("$\\vec{E}=-\\nabla V$", 260, 190)
        var note = box("便利貼", 360, 60)
        note.sticky = true
        note.fill = [1, 0.9, 0.45]
        note.fillMode = 0
        note.fixedWidth = 160
        note.ink = ink(3, seed: 9, at: 30).dataRepresentation()
        data.rows[0].pages[0].texts = [box("第三章　靜電學", 60, 60, size: 34), jump, a, b, note]
        data.rows[0].pages[0].links = [BoxLink(from: a.id, fromSide: 1, to: b.id, toSide: 3)]
        data.rows[0].pages[0].tapes = [TapeBox(x: 60, y: 250, width: 180, height: 30)]
        data.rows[0].pages[0].clips = [PageClip(rect: CGRect(x: 40, y: 40, width: 200, height: 120))]
        let meta = library.addNotebook(in: nil, title: "電磁學", data: data)
        _ = Store.loadNotebook(meta.id)
        if let file = Store.saveImage(SelfTest.testImage(400, 200, .systemTeal), pageID: main) {
            let group = UUID()
            var one = ImageBox(file: file), two = ImageBox(file: file)
            one.x = 60; one.y = 300; one.width = 200; one.height = 100
            two.x = 262; two.y = 300; two.width = 200; two.height = 100
            one.groupID = group
            two.groupID = group
            data.rows[0].pages[0].images = [one, two]
        }
        // 課本：三頁的 PDF，用第二頁
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("拷貝測試.pdf")
        let bounds = CGRect(x: 0, y: 0, width: 595, height: 842)
        try? UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: url) { ctx in
            for i in 1 ... 3 {
                ctx.beginPage()
                ("Chapter \(i)  electrostatics" as NSString).draw(at: CGPoint(x: 60, y: 80), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 30)])
            }
        }
        if let file = Store.importPDF(from: url, notebook: meta.id) {
            data.rows[1].pages[0].pdf = PDFRef(file: file, index: 1)
        }
        Store.saveNotebook(data, id: meta.id)
        Store.saveDrawing(ink(40, seed: 5), pageID: main)
        Store.saveDrawing(ink(12, seed: 6), pageID: side)
        Store.saveDrawing(ink(20, seed: 7), pageID: data.rows[1].pages[0].id)
        return library.notebook(meta.id) ?? meta
    }

    // MARK: 比對

    /// 內容一不一樣（編號不算）；不一樣就寫是哪裡
    private static func differs(_ a: NotePage, _ b: NotePage) -> String {
        var out: [String] = []
        func plain(_ t: TextBox) -> TextBox { var x = t; x.id = a.id; x.jump = nil; return x }
        func plain(_ i: ImageBox) -> ImageBox { var x = i; x.id = a.id; x.groupID = nil; return x }
        if (a.texts ?? []).map({ plain($0) }) != (b.texts ?? []).map({ plain($0) }) { out.append("文字") }
        if (a.images ?? []).map({ plain($0) }) != (b.images ?? []).map({ plain($0) }) { out.append("圖片") }
        if (a.tapes ?? []).map({ CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }) != (b.tapes ?? []).map({ CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }) { out.append("紙膠帶") }
        func ends(_ p: NotePage) -> [[Int]] {
            let ids = (p.texts ?? []).map(\.id) + (p.images ?? []).map(\.id)
            return (p.links ?? []).map { [ids.firstIndex(of: $0.from) ?? -1, $0.fromSide, ids.firstIndex(of: $0.to) ?? -1, $0.toSide] }
        }
        if ends(a) != ends(b) { out.append("連線 \(ends(a)) \(ends(b))") }
        if a.spec != b.spec || a.paper != b.paper { out.append("紙張") }
        return out.joined(separator: "、")
    }

    /// 兩張頁面有沒有共用到編號（方塊、圖、連線、膠帶、一組）
    private static func shared(_ a: NotePage, _ b: NotePage) -> Int {
        func ids(_ p: NotePage) -> Set<UUID> {
            Set([p.id] + (p.texts ?? []).map(\.id) + (p.images ?? []).map(\.id) + (p.images ?? []).compactMap(\.groupID) + (p.tapes ?? []).map(\.id) + (p.links ?? []).map(\.id))
        }
        return ids(a).intersection(ids(b)).count
    }

    private static func strokes(_ page: UUID) -> Int { Store.loadDrawing(page).strokes.count }

    // MARK: 步驟

    private static func steps(_ v: NotebookView, _ other: NotebookMeta, _ library: LibraryModel) async {
        let m = v.model
        func rows() -> [PageRow] { m.notebook.rows }
        let first = rows()[0].pages[0], book = rows()[1].pages[0], blank = rows()[2].pages[0]

        // 1. 拷貝第一頁，馬上把原本的改掉：字、圖、筆跡
        let t = CACurrentMediaTime()
        v.copyPage(first.id)
        let copyMs = Int((CACurrentMediaTime() - t) * 1000)
        say(PageClipboard.shared.copied?.row.pages.count == 1 && PageClipboard.shared.flash == first.id, "拷貝第 1 頁（\(copyMs) ms），縮圖上跳「已拷貝」")
        await wait(0.2)
        var changed = m.texts(of: first.id)
        changed[0].text = "改過的標題"
        v.setTextsRecorded(Array(changed.dropLast()), pageID: first.id)
        m.setImages([], pageID: first.id)
        v.pageViews[first.id]?.syncImages([])
        v.pageViews[first.id]?.replaceSilently(ink(3, seed: 8), updateBaseline: true)
        v.flushAll()
        Store.saveDrawing(ink(3, seed: 8), pageID: first.id)

        // 2. 貼在第 2 頁下面
        v.pasteCopiedPage(at: 2)
        await wait(0.8)
        let made = rows()[2].pages[0]
        let diff = differs(first, made)
        say(rows().count == 4 && diff.isEmpty && strokes(made.id) == 40, "貼在第 2 頁下面：共 \(rows().count) 頁、筆跡 \(strokes(made.id))（應該 40）" + (diff.isEmpty ? "" : "，跟拷貝的時候不一樣：\(diff)"))
        say(shared(first, made) == 0 && made.clips == nil && made.texts?[1].jump?.page == blank.id && made.texts?[1].jump?.notebook == nil,
            "編號全部是新的（重複 \(shared(first, made)) 個），捷徑還是跳第 3 頁那張")
        say((made.images ?? []).allSatisfy { Store.exists(Store.imagesDir(made.id).appendingPathComponent($0.file)) } && (made.images ?? []).count == 2, "圖檔都在")
        say(Store.pageOwner[made.id] == m.meta.id && Store.exists(Store.drawingURL(made.id)), "筆跡檔放在這一本裡")
        say(m.texts(of: first.id).first?.text == "改過的標題" && strokes(first.id) == 3 && m.images(of: first.id).isEmpty, "原本那頁還是改過之後的樣子")
        say(v.pageViews[made.id]?.canvas.drawing.strokes.count == 40 && m.focusRow == 2, "畫面跳到新的那頁（第 \(m.focusRow + 1) 頁），看得到筆跡")

        // 3. 改貼出來的那頁，原本的不動
        var mine = m.texts(of: made.id)
        mine[0].text = "只改這一張"
        v.setTextsRecorded(mine, pageID: made.id)
        say(m.texts(of: first.id).first?.text == "改過的標題" && m.texts(of: made.id).first?.text == "只改這一張", "改其中一張，另一張不會跟著變")
        v.performUndo()
        await wait(0.3)

        // 4. 上一步、重做
        v.performUndo()
        await wait(0.6)
        let gone = rows().count == 3 && !rows().contains { $0.pages.contains { $0.id == made.id } }
        v.performRedo()
        await wait(0.8)
        let back = rows().count == 4 && rows()[2].pages[0].id == made.id && strokes(made.id) == 40
        say(gone && back && v.pageViews[made.id]?.canvas.drawing.strokes.count == 40, "上一步拿掉（\(gone ? "對" : "不對")）、重做回來，筆跡 \(strokes(made.id))")
        v.performUndo()
        await wait(0.6)

        // 5. 課本頁：同一本直接用原本的 PDF，頁碼不變
        v.copyPage(book.id)
        v.pasteCopiedPage(at: 0)
        await wait(0.8)
        let page = rows()[0].pages[0]
        say(rows().count == 4 && page.pdf == book.pdf && strokes(page.id) == 20 && page.id != book.id, "課本頁貼在最前面：同一個 PDF 的第 \((page.pdf?.index ?? -1) + 1) 頁，筆跡 \(strokes(page.id))（應該 20）")
        v.performUndo()
        await wait(0.6)

        // 6. 貼成旁頁
        v.pasteCopiedPage(beside: blank.id)
        await wait(1)
        let line = rows()[2]
        say(line.pages.count == 2 && line.mainIndex == 0 && line.pages[1].pdf == book.pdf && strokes(line.pages[1].id) == 20, "貼成第 3 頁右邊的旁頁：那一列 \(line.pages.count) 張")
        v.performUndo()
        await wait(0.8)
        say(rows().count == 3 && rows()[2].pages.count == 1, "旁頁也能按上一步拿掉")

        // 7. 連旁頁一起
        v.copyPage(first.id, sides: true)
        v.pasteCopiedPage(at: 99)
        await wait(0.8)
        let whole = rows()[rows().count - 1]
        say(rows().count == 4 && whole.pages.count == 2 && whole.mainIndex == 0 && strokes(whole.pages[1].id) == 12, "拷貝這頁和旁頁、貼在最後面：\(whole.pages.count) 張，旁頁筆跡 \(whole.pages.count > 1 ? strokes(whole.pages[1].id) : -1)（應該 12）")
        v.performUndo()
        await wait(0.6)

        // 8. 貼到別本：圖、PDF 都要跟著過去
        v.copyPage(book.id)
        let far = PageClipboard.shared.make(for: other.id)?.pages.first
        let folder = Store.notebookDir(other.id)
        let small = far?.pdf.flatMap { PDFDocument(url: folder.appendingPathComponent($0.file)) }
        say(far != nil && small?.pageCount == 1 && small?.page(at: far?.pdf?.index ?? 9)?.string?.contains("Chapter 2") == true && strokes(far?.id ?? UUID()) == 20,
            "課本頁貼到別本：只帶那一頁的 PDF（\(small?.pageCount ?? 0) 頁）、筆跡 \(far.map { strokes($0.id) } ?? -1)")
        // 原本那頁（上面改過）先放回有圖、有捷徑的樣子
        m.setTexts(first.texts ?? [], pageID: first.id)
        m.setImages(first.images ?? [], pageID: first.id)
        v.pageViews[first.id]?.syncTexts(first.texts ?? [])
        v.pageViews[first.id]?.syncImages(first.images ?? [])
        v.copyPage(first.id)
        let rich = PageClipboard.shared.make(for: other.id)?.pages.first
        let pictures = (rich?.images ?? []).filter { Store.exists(folder.appendingPathComponent("圖片", isDirectory: true).appendingPathComponent($0.file)) }.count
        say(pictures == 2 && rich?.texts?[1].jump == PageJump(notebook: m.meta.id, page: blank.id), "有圖、有捷徑的頁貼到別本：圖檔 \(pictures) 個都在，捷徑記得是跳回「\(m.meta.title)」")

        // 9. 存不進去：整個不貼，做到一半的收掉
        let inkDir = folder.appendingPathComponent("筆跡", isDirectory: true)
        func files() -> Int { (FileManager.default.enumerator(atPath: folder.path)?.allObjects ?? []).count }
        let before = files()
        try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: inkDir.path)
        let failed = PageClipboard.shared.make(for: other.id)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: inkDir.path)
        say(failed == nil && files() == before, "存不進去的時候：沒有貼、也沒有留下做到一半的檔案（\(before) → \(files())）")
        await wait(1)
        v.window?.rootViewController?.presentedViewController?.dismiss(animated: false)      // 「存不進去」的警告

        // 拷貝之後把那一本永久刪掉：有圖的不貼（會缺圖），只有字和筆跡的照樣貼得出來
        let lost = library.addNotebook(in: nil, title: "要刪掉的", data: NotebookData(rows: [PageRow()]))
        var withPicture = first, plain = first
        withPicture.id = UUID()
        plain.id = UUID()
        plain.images = nil
        library.deleteNotebook(lost.id)
        let had = rows().count
        PageClipboard.shared.keep(.init(row: PageRow(pages: [withPicture], mainIndex: 0), ink: [withPicture.id: ink(4, seed: 3)], book: lost.id, title: "要刪掉的", place: "第 1 頁"), shown: first.id)
        v.pasteCopiedPage(at: 0)
        await wait(0.4)
        let refused = rows().count == had && PageClipboard.shared.copied == nil
        PageClipboard.shared.keep(.init(row: PageRow(pages: [plain], mainIndex: 0), ink: [plain.id: ink(4, seed: 3)], book: lost.id, title: "要刪掉的", place: "第 1 頁"), shown: first.id)
        v.pasteCopiedPage(at: 0)
        await wait(0.6)
        let pastedPlain = rows().count == had + 1 && strokes(rows()[0].pages[0].id) == 4
        say(refused && pastedPlain, "原本那一本永久刪掉之後：有圖的不貼（\(refused ? "對" : "不對")）、只有字和筆跡的照樣貼（\(pastedPlain ? "對" : "不對")）")
        v.performUndo()
        await wait(0.6)

        // 10. 那一頁的圖放進剪貼簿
        v.copyPage(first.id)
        let start = CACurrentMediaTime()
        while !NotebookView.hasClipboard, CACurrentMediaTime() - start < 15 { await wait(0.1) }
        let picture = NotebookView.imageClipboard
        say(picture != nil && UIPasteboard.general.hasImages && m.canPaste, String(format: "%.1f 秒後剪貼簿有那一頁的圖（%d×%d）", CACurrentMediaTime() - start, Int(picture?.size.width ?? 0), Int(picture?.size.height ?? 0)))
        // 畫好之前又拷貝了別的：不可以蓋掉
        v.copyPage(book.id)
        NotebookView.textClipboard = box("剛剛拷貝的字", 0, 0)
        await wait(4)
        say(NotebookView.imageClipboard == nil && NotebookView.textClipboard?.text == "剛剛拷貝的字", "圖還沒畫好又拷貝了別的：不會蓋掉")
        NotebookView.textClipboard = nil
    }

    // MARK: 打開選單（截圖用）

    /// 左上面板裡第一個 ⋯：請它把選單打開
    private static func openMenu(_ window: UIWindow) -> String {
        var found: [(frame: CGRect, view: UIView, menu: UIContextMenuInteraction)] = []
        func walk(_ v: UIView) {
            for case let i as UIContextMenuInteraction in v.interactions {
                found.append((v.convert(v.bounds, to: nil), v, i))
            }
            v.subviews.forEach(walk)
        }
        walk(window)
        let dots = found.filter { $0.frame.width < 60 && $0.frame.minX > 60 && $0.frame.maxX < 380 && $0.frame.minY > 160 }
            .sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
        guard let hit = dots.first else {
            return "找不到選單的按鈕：" + found.map { "\(type(of: $0.view)) \($0.frame.integral)" }.prefix(12).joined(separator: "；")
        }
        if let control = hit.view as? UIControl { control.performPrimaryAction() }
        let sel = NSSelectorFromString("_presentMenuAtLocation:")
        if !(hit.view is UIControl), hit.menu.responds(to: sel), let raw = hit.menu.method(for: sel) {
            typealias Call = @convention(c) (AnyObject, Selector, CGPoint) -> Void
            unsafeBitCast(raw, to: Call.self)(hit.menu, sel, CGPoint(x: hit.view.bounds.midX, y: hit.view.bounds.midY))
        }
        return "打開選單：\(type(of: hit.view)) \(hit.frame.integral)（畫面上有 \(dots.count) 個 ⋯）"
    }
}
