import CryptoKit
import PencilKit
import SwiftUI
import UIKit

// RestoreSelfTest.swift（v12.17.75）：從備份還原的自動測試。平常使用時什麼都不會做。
// restore：真的做一份備份 → 改掉、刪掉 → 放回一本、放回一張白板、整份解開，逐檔比對內容。
// restoreswap → restoredone → restoreback（要照順序放在同一批）：真的關掉 App 重開換上去、再換回來。
// restorepage、restorebook、restorebusy：畫面。

@MainActor
enum RestoreSelfTest {
    private static var lines: [String] = []
    private static var bad = 0
    private static func check(_ ok: Bool, _ what: String) {
        lines.append((ok ? "對：" : "不對：") + what)
        if !ok { bad += 1 }
        print(lines.last!)
    }

    private static func finish(_ title: String) {
        SelfTest.show(title + "\n" + lines.joined(separator: "\n") + "\n不對的 \(bad) 個")
    }

    // MARK: 比對

    /// 一個資料夾裡每個檔的內容（相對位置 → SHA-256）
    nonisolated static func tree(_ dir: URL, all: Bool = true) -> [String: String] {
        var out: [String: String] = [:]
        let base = dir.resolvingSymlinksInPath().path + "/"
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey]) else { return out }
        for case let f as URL in e where (try? f.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            let rel = String(f.resolvingSymlinksInPath().path.dropFirst(base.count))
            if RestoreSwap.skip(String(rel.split(separator: "/").first ?? ".")) { continue }
            if !all, rel.hasPrefix(Store.systemFolderName + "/") { continue }
            out[rel] = (try? Data(contentsOf: f)).map(hash) ?? "讀不到"
        }
        return out
    }

    nonisolated private static func hash(_ d: Data) -> String { SHA256.hash(data: d).prefix(8).map { String(format: "%02x", $0) }.joined() }

    private static func differ(_ a: [String: String], _ b: [String: String]) -> [String] {
        Set(a.keys).union(b.keys).filter { a[$0] != b[$0] }.sorted()
    }

    private static func few(_ names: [String]) -> String { names.isEmpty ? "" : "（" + names.prefix(4).joined(separator: "、") + "）" }

    // MARK: 做一套筆記

    private struct Made {
        let folder: NoteFolder
        let book: NotebookMeta, board: NotebookMeta, inside: NotebookMeta, draft: NotebookMeta
    }

    private static func ink(_ n: Int, _ seed: UInt64, _ size: CGFloat = 400) -> PKDrawing {
        PKDrawing(strokes: BoardTileCheck.makeStrokes(count: n, markers: 0, origin: CGPoint(x: 40, y: 40), spread: CGSize(width: size, height: size), seed: seed))
    }

    private static func picture(_ color: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200)).image { c in
            color.setFill()
            c.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
            UIColor.black.setFill()
            c.fill(CGRect(x: 40, y: 40, width: 60, height: 90))
        }
    }

    private static func make(_ library: LibraryModel) -> Made {
        let folder = library.addFolder(in: nil, name: "還原測試：物理")
        // 一本：三頁手寫、一頁 PDF、圖、跳到第三頁的捷徑、兩層大綱、書籤、隨手記
        let pdfName = "pdf-\(UUID().uuidString).pdf"
        var data = NotebookData(rows: (0 ..< 4).map { _ in PageRow() })
        data.rows[3].pages[0].pdf = PDFRef(file: pdfName, index: 0)
        let ids = data.rows.map { $0.pages[0].id }
        var jump = TextBox()
        jump.text = "看第三頁"
        jump.jump = PageJump(notebook: nil, page: ids[2])
        data.rows[0].pages[0].texts = [jump]
        let top = OutlineItem(title: "第一章", pageID: ids[0])
        data.outline = [top, OutlineItem(title: "1.1", pageID: ids[1], parentID: top.id)]
        data.bookmarks = [ids[2]]
        data.lastPage = ids[1]
        let book = library.addNotebook(in: folder.id, title: "電磁學／測試 1:2", data: data)
        _ = Store.loadNotebook(book.id)
        for (k, id) in ids.prefix(3).enumerated() { Store.saveDrawing(ink(30 + k * 10, UInt64(k + 1)), pageID: id) }
        let page = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { c in
            c.beginPage()
            ("還原測試的 PDF" as NSString).draw(at: CGPoint(x: 80, y: 80), withAttributes: [.font: UIFont.systemFont(ofSize: 30)])
        }
        try? page.write(to: Store.notebookDir(book.id).appendingPathComponent(pdfName))
        Store.pdfOwner[pdfName] = book.id
        if let f = Store.saveImage(picture(.systemTeal), pageID: ids[1]) {
            data.rows[1].pages[0].images = [ImageBox(file: f, x: 60, y: 500, width: 300, height: 200)]
        }
        Store.saveNotebook(data, id: book.id)
        let draft = library.draftNotebook(for: book)
        var draftData = NotebookData(rows: [PageRow()])
        draftData.rows[0].pages[0].texts = [TextBox(text: "隨手寫的")]
        Store.saveNotebook(draftData, id: draft.id)
        _ = Store.loadNotebook(draft.id)
        Store.saveDrawing(ink(12, 77), pageID: draftData.rows[0].pages[0].id)

        // 一張分區儲存的白板，裡面有一本自己的筆記本、一張 HTML 卡片、一張連到外面那一本的卡片
        let board = library.addBoard(in: folder.id, title: "還原測試白板", width: 20 * 842, height: 20 * 595)
        var boardData = Store.loadNotebook(board.id)
        let boardPage = boardData.rows[0].pages[0].id
        let big = ink(900, 5, 3000)
        Store.saveDrawing(big, pageID: boardPage)
        _ = BoardTiles.enable(boardPage, drawing: big)
        var insideData = NotebookData()
        insideData.rows[0].pages[0].texts = [TextBox(text: "白板裡的那一本")]
        let inside = library.addNotebook(inBoard: board, title: "白板裡的一本", data: insideData)
        _ = Store.loadNotebook(inside.id)
        Store.saveDrawing(ink(22, 9), pageID: insideData.rows[0].pages[0].id)
        var one = ImageBox(file: Store.saveImage(picture(.systemPink), pageID: boardPage) ?? "", x: 100, y: 100, width: 300, height: 200)
        one.link = inside.id
        one.chapter = ChapterRef(start: insideData.rows[0].pages[0].id, title: "第一章")
        var two = ImageBox(file: one.file, x: 500, y: 100, width: 300, height: 200)
        two.link = book.id
        var card = ImageBox(file: one.file, x: 900, y: 100, width: 300, height: 200)
        card.url = HTMLCard.link(HTMLCard.save("<p>還原測試的卡片</p>") ?? "", dark: true)
        boardData.rows[0].pages[0].images = [one, two, card]
        Store.saveNotebook(boardData, id: board.id)
        Store.ensureDir(CoverStore.dir)
        try? picture(.systemOrange).jpegData(compressionQuality: 0.8)?.write(to: CoverStore.photoURL(book.id, in: CoverStore.dir))
        Store.finishPendingSaves()
        return Made(folder: folder, book: book, board: library.notebook(board.id) ?? board, inside: inside, draft: draft)
    }

    /// 一頁的筆跡檔（分區儲存的是一整個資料夾）
    private static func inkFiles(_ page: UUID, in dir: URL) -> [String: String] {
        let one = dir.appendingPathComponent("筆跡/page-\(page.uuidString).drawing")
        var out = tree(BoardTiles.dir(forDrawing: one))
        if let d = try? Data(contentsOf: one) { out["檔案"] = hash(d) }
        return out
    }

    /// 兩本的內容是不是一樣（編號不一樣，照頁的順序比）
    private static func same(_ a: NotebookData, _ inA: URL, _ b: NotebookData, _ inB: URL) -> String? {
        let p = a.rows.flatMap(\.pages), q = b.rows.flatMap(\.pages)
        guard p.count == q.count else { return "頁數 \(p.count)、\(q.count)" }
        if !Set(p.map(\.id)).isDisjoint(with: q.map(\.id)) { return "頁面編號沒有換" }
        for k in p.indices {
            if inkFiles(p[k].id, in: inA) != inkFiles(q[k].id, in: inB) { return "第 \(k + 1) 頁筆跡不一樣" }
            if p[k].texts?.map(\.text) != q[k].texts?.map(\.text) { return "第 \(k + 1) 頁文字不一樣" }
            if p[k].images?.map(\.file) != q[k].images?.map(\.file) { return "第 \(k + 1) 頁圖不一樣" }
            if let f = p[k].pdf?.file, let g = q[k].pdf?.file {
                let x = try? Data(contentsOf: inA.appendingPathComponent(f)), y = try? Data(contentsOf: inB.appendingPathComponent(g))
                if f == g || x == nil || x != y { return "第 \(k + 1) 頁 PDF 不對" }
            }
        }
        if tree(inA.appendingPathComponent("圖片")) != tree(inB.appendingPathComponent("圖片")) { return "圖片檔不一樣" }
        return nil
    }

    // MARK: 場景

    static func run(_ scene: String, _ library: LibraryModel) {
        switch scene {
        case "restore": Task { await whole(library) }
        case "restoreswap": Task { await prepareSwap(library) }
        case "restoredone", "restoreback": afterSwap(scene, library)
        default: Task { await page(scene, library) }
        }
    }

    private static func whole(_ library: LibraryModel) async {
        let m = make(library)
        let fm = FileManager.default
        let copy = fm.temporaryDirectory.appendingPathComponent("備份那時候的樣子")
        try? fm.removeItem(at: copy)
        do {
            // 1. 備份，另外整個抄一份當標準答案
            guard case .success(let zip) = await Task.detached(operation: { BackupManager.makeZip(source: Store.dir) }).value else {
                check(false, "壓縮")
                return finish("從備份還原（v12.17.75）")
            }
            try fm.copyItem(at: Store.dir, to: copy)
            let answer = tree(copy)
            let bookDir = copy.appendingPathComponent("還原測試：物理").appendingPathComponent(m.book.dirName ?? "")
            let t = Date()
            let backup = try BackupReader(zip, name: zip.lastPathComponent)
            check(backup.files == answer.count && backup.books.contains { $0.id == m.book.id && $0.place == "還原測試：物理" }
                  && !backup.books.contains { $0.id == m.draft.id } && backup.tag.count == 5,
                  "打開備份：\(backup.books.count) 本、\(backup.files) 個檔（實際 \(answer.count)），\(backup.label)，\(Int(Date().timeIntervalSince(t) * 1000)) ms")

            // 2. 把現在的改掉、刪掉
            var now = Store.loadNotebook(m.book.id)
            let old = now
            Store.saveDrawing(ink(3, 99), pageID: now.rows[0].pages[0].id)
            now.rows.removeLast()
            Store.saveNotebook(now, id: m.book.id)
            library.deleteNotebook(m.inside.id)
            Store.finishPendingSaves()
            let before = tree(Store.notebookDir(m.book.id))

            // 3. 只拿回那一本
            let manager = RestoreManager.shared
            if let got = try await manager.bring(m.book.id, backup, library) {
                let new = Store.loadNotebook(got.id), dir = Store.notebookDir(got.id)
                Store.finishPendingSaves()
                let why = same(old, bookDir, new, dir)
                check(why == nil, "放回一本：每一頁的筆跡、圖、PDF、文字都跟備份時一樣\(why.map { "——" + $0 } ?? "")")
                check(got.title == "電磁學／測試 1:2（備份 \(backup.tag)）" && got.folderID == m.folder.id && library.library.order?.first == got.id, "名字、放在原本的資料夾最前面：\(got.title)")
                check(tree(Store.notebookDir(m.book.id)) == before && Store.pageOwner[now.rows[0].pages[0].id] == m.book.id, "現在的那一本一個檔都沒動")
                let pages = new.rows.map { $0.pages[0].id }
                check(new.outline?.count == 2 && new.outline?[1].parentID == new.outline?[0].id && new.outline?[1].pageID == pages[1]
                      && new.bookmarks == [pages[2]] && new.lastPage == pages[1] && new.rows[0].pages[0].texts?[0].jump == PageJump(notebook: nil, page: pages[2]),
                      "大綱兩層、書籤、跳轉捷徑都指到新的頁")
                let draft = library.library.notebooks.first { $0.draftOf == got.id }
                check(draft.map { Store.loadNotebook($0.id).rows.first?.pages.first?.texts?.first?.text == "隨手寫的" } == true, "隨手記一起回來")
                check(Store.exists(CoverStore.photoURL(got.id, in: CoverStore.dir)), "自己選的封面照片一起回來")
                // 再寫一筆，存到自己的檔案、不會跑到原本那一本
                Store.saveDrawing(ink(4, 5), pageID: pages[0])
                Store.finishPendingSaves()
                check(tree(Store.notebookDir(m.book.id)) == before && Store.loadDrawing(pages[0]).strokes.count == 4, "在放回來的那一本寫字，不會存到原本那一本")
            } else { check(false, "放回一本") }

            // 4. 白板：裡面那一本已經刪掉了 → 一起回來；連到外面那一本的卡片照舊
            if let got = try await manager.bring(m.board.id, backup, library) {
                let new = Store.loadNotebook(got.id)
                let was = try backup.notebook(m.board.id) ?? NotebookData()
                let why = same(was, copy.appendingPathComponent("還原測試：物理").appendingPathComponent(m.board.dirName ?? ""), new, Store.notebookDir(got.id))
                check(why == nil && BoardTiles.isTiled(new.rows[0].pages[0].id), "放回分區儲存的白板\(why.map { "——" + $0 } ?? "")")
                let images = new.rows[0].pages[0].images ?? []
                let child = images.first?.link.flatMap { library.notebook($0) }
                let childData = child.map { Store.loadNotebook($0.id) }
                check(child?.boardID == got.id && child?.id != m.inside.id && childData?.rows[0].pages[0].texts?[0].text == "白板裡的那一本"
                      && images.first?.chapter?.start == childData?.rows[0].pages[0].id, "白板裡被刪掉的那一本一起回來，卡片連到新的")
                check(images.count == 3 && images[1].link == m.book.id && HTMLCard.parse(images[2].url).flatMap { HTMLCard.source($0.id) } != nil, "連到外面那一本的卡片、HTML 卡片照舊")
            } else { check(false, "放回白板") }

            // 5. 壞掉的備份：什麼都不留
            let count = library.library.notebooks.count
            var bytes = try Data(contentsOf: zip)
            let reader = try ZipReader(zip)
            // 弄壞裡面最大的一個筆跡檔：在 zip 裡找到它的檔名，後面就是它的內容
            let page0 = "page-\(old.rows[2].pages[0].id.uuidString).drawing"
            if reader.entries.contains(where: { $0.path.hasSuffix(page0) }), let at = bytes.range(of: Data(page0.utf8)) {
                for k in 200 ..< 230 { bytes[at.upperBound + k] ^= 0x5A }
            }
            let broken = fm.temporaryDirectory.appendingPathComponent("壞掉的.zip")
            try bytes.write(to: broken)
            var said = ""
            do { _ = try await manager.bring(m.book.id, BackupReader(broken, name: "壞掉的.zip"), library) } catch { said = RestoreManager.words(error) }
            check(!said.isEmpty && library.library.notebooks.count == count, "備份檔壞掉：說「\(said)」，沒有留下缺頁的")
            try? fm.removeItem(at: broken)

            // 6. 整份解開，跟備份那時候逐檔比
            let home = fm.temporaryDirectory.appendingPathComponent("還原測試", isDirectory: true)
            try? fm.removeItem(at: home)
            let t2 = Date()
            try await Task.detached { try backup.unpackAll(home: home) { _ in } }.value
            let wrong = differ(tree(home.appendingPathComponent(RestoreSwap.readyName)), answer)
            check(wrong.isEmpty, "整份解開 \(answer.count) 個檔，不一樣的 \(wrong.count)\(few(wrong))，\(Int(Date().timeIntervalSince(t2) * 1000)) ms")
            try? fm.removeItem(at: home)

            // 做到一半按取消：首頁沒有多東西、暫存清乾淨
            let count2 = library.library.notebooks.count
            let one = Task { try await manager.bring(m.board.id, backup, library) }
            one.cancel()
            let stopped = (try? await one.value) == nil
            let all = Task.detached { try backup.unpackAll(home: home) { _ in } }
            all.cancel()
            let stopped2 = (try? await all.value) == nil
            check(stopped && stopped2 && library.library.notebooks.count == count2 && !Store.exists(home.appendingPathComponent(RestoreSwap.readyName))
                  && !Store.exists(home.appendingPathComponent(RestoreLaunch.halfName)) && !Store.exists(RestoreLaunch.work.appendingPathComponent("一本")), "做到一半按取消：什麼都沒留下")
            try? fm.removeItem(at: home)

            // 7. 複製筆記本（換編號的程式這版抽出來共用）
            if let id = library.duplicateNotebook(m.board.id, into: nil, title: "白板副本") {
                let why = same(Store.loadNotebook(m.board.id), Store.notebookDir(m.board.id), Store.loadNotebook(id), Store.notebookDir(id))
                check(why == nil && Store.loadNotebook(id).rows[0].pages[0].images?[1].link == m.book.id, "複製筆記本照舊\(why.map { "——" + $0 } ?? "")")
            } else { check(false, "複製筆記本") }
            try? fm.removeItem(at: zip)
        } catch {
            check(false, "中間出錯：\(RestoreManager.words(error))")
        }
        try? fm.removeItem(at: copy)
        library.openNotebook = nil
        finish("從備份還原（v12.17.75）")
    }

    // MARK: 真的重開 App

    private struct Notes: Codable {
        var ready: [String: String]          // 換上去的每個檔
        var now: [String: String]            // 換掉之前的（只比筆記本的檔案；設定、寵物那些 App 關掉前還會再寫）
        var old: UUID, late: UUID
    }

    private static var notesURL: URL { FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("還原測試.json") }
    private static var launch: String?       // 換上去的那一刻比對的結果（還沒有人寫過任何檔）

    /// MyApp 一打開、換好之後馬上叫
    static func rightAfterSwap() {
        guard SelfTest.scene == "restoredone", let d = try? Data(contentsOf: notesURL), let n = try? JSONDecoder().decode(Notes.self, from: d) else { return }
        let wrong = differ(tree(Store.appDir), n.ready)
        launch = "換上去的 \(n.ready.count) 個檔，跟備份不一樣的 \(wrong.count)\(few(wrong))"
    }

    private static func prepareSwap(_ library: LibraryModel) async {
        let m = make(library)
        do {
            guard case .success(let zip) = await Task.detached(operation: { BackupManager.makeZip(source: Store.dir) }).value else { throw RestoreProblem(message: "壓縮失敗") }
            let late = library.addNotebook(in: nil, title: "備份之後才寫的")
            Store.saveDrawing(ink(6, 3), pageID: Store.loadNotebook(late.id).rows[0].pages[0].id)
            Store.finishPendingSaves()
            let backup = try BackupReader(zip, name: zip.lastPathComponent)
            let home = RestoreLaunch.home
            try RestoreManager.prepareHome(home)
            try await Task.detached { try backup.unpackAll(home: home) { _ in } }.value
            let ready = tree(home.appendingPathComponent(RestoreSwap.readyName))
            try RestoreManager.schedule(RestoreSwap.readyName)
            try JSONEncoder().encode(Notes(ready: ready, now: tree(Store.appDir, all: false), old: m.book.id, late: late.id)).write(to: notesURL)
            check(ready.count > 10 && RestoreSwap.plan(home)?.staged == RestoreSwap.readyName, "準備好 \(ready.count) 個檔，下次打開要換")
            try? FileManager.default.removeItem(at: zip)
        } catch { check(false, RestoreManager.words(error)) }
        finish("整份還原：關掉之前（v12.17.75）")
    }

    private static func afterSwap(_ scene: String, _ library: LibraryModel) {
        guard let d = try? Data(contentsOf: notesURL), let n = try? JSONDecoder().decode(Notes.self, from: d) else {
            check(false, "沒有前一個場景留下的紀錄")
            return finish("整份還原")
        }
        let home = RestoreLaunch.home
        let kept = RestoreSwap.kept(home)
        if scene == "restoredone" {
            check(launch?.contains("不一樣的 0") == true, launch ?? "沒有換")
            check(library.notebook(n.old) != nil && library.notebook(n.late) == nil, "首頁是備份那時候的：備份之後才寫的那一本不在")
            let left = kept.first.map { tree(home.appendingPathComponent($0), all: false) } ?? [:]
            let wrong = differ(left, n.now)
            check(kept.count == 1 && wrong.isEmpty, "原本的留著 \(left.count) 個檔，不一樣的 \(wrong.count)\(few(wrong))")
            do {
                if let k = kept.first { try RestoreManager.schedule(k) }
                check(true, "再換回來：下次打開要換")
            } catch { check(false, RestoreManager.words(error)) }
            finish("整份還原：重開之後（v12.17.75）")
        } else {
            let wrong = differ(tree(Store.appDir, all: false), n.now)
            check(library.notebook(n.late) != nil && library.notebook(n.old) != nil && wrong.isEmpty, "換回還原前的：\(n.now.count) 個檔，不一樣的 \(wrong.count)\(few(wrong))，後來寫的那一本回來了")
            check(kept.count == 1, "剛剛換上去的那一份也留著（\(kept.count) 份）")
            finish("整份還原：換回來（v12.17.75）")
        }
    }

    // MARK: 畫面

    private static func page(_ scene: String, _ library: LibraryModel) async {
        let m = make(library)
        let manager = RestoreManager.shared
        manager.testing = true
        GoogleDrive.shared.fakeForScreenshot()
        manager.cloud = [("2026-12-24-2130", 1.84), ("2026-12-23-2208", 1.81), ("2026-12-22-1915", 1.79), ("2026-12-20-2342", 1.52)].map {
            GoogleDrive.CloudFile(id: $0.0, name: "\(BackupManager.prefix)\($0.0).zip", size: Int64($0.1 * 1_000_000_000))
        }
        manager.kept = [.init(name: RestoreSwap.keepPrefix + "2026-12-21-224105", size: 2_310_000_000)]
        let ok = manager.kept[0].label == "2026/12/21 22:41"
        check(ok, "留著的那一份寫的時間：\(manager.kept[0].label)")
        if scene != "restorepage", case .success(let zip) = await Task.detached(operation: { BackupManager.makeZip(source: Store.dir) }).value {
            manager.opened = try? BackupReader(zip, name: "\(BackupManager.prefix)2026-12-24-2130.zip")
            if scene == "restorebook" { manager.made[m.board.id] = m.board }
        }
        let vc = UIHostingController(rootView: NavigationStack { RestorePage() }.environmentObject(library))
        vc.modalPresentationStyle = .formSheet
        Presenter.present(vc)
        try? await Task.sleep(for: .seconds(3))
        if scene == "restorebusy" { manager.busy = .init(text: "解開並核對每一個檔案…", progress: 0.35) }
        print("[場景結果]")
    }
}
