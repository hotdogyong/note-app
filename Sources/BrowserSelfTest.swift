import PencilKit
import SwiftUI
import UIKit

// BrowserSelfTest.swift（v12.17.84）：選筆記本的畫面、備份時一直存檔的自動測試。平常使用時什麼都不會做。
// browser、browserlist、browsercolumns、browsergallery：白板「匯入現有的」四種看法；browsermove：移出頁面；browserjump：跳轉捷徑；
// browserfiles：白板裡的檔案；browserpick：沒有大綱的選章；backupbusy：一直存檔、刪檔的時候做備份。

@MainActor
enum BrowserSelfTest {
    static func run(_ scene: String, _ library: LibraryModel) {
        if scene == "backupbusy" { Task { await backupBusy(library) }; return }
        let made = shelf(library)
        UserDefaults.standard.set(["browserlist": "list", "browsercolumns": "columns", "browsergallery": "gallery"][scene] ?? "icons", forKey: "browserStyle")
        UserDefaults.standard.set("home", forKey: "browserSort")
        UserDefaults.standard.set(scene == "browserlist" ? "list" : "icons", forKey: "chapterStyle")
        let root: AnyView
        switch scene {
        case "browsermove":
            root = AnyView(MovePagesSheet(library: library, sourceID: made.books[0].id, summary: { $0 ? "第 3 頁（含 2 張旁頁）" : "第 3 頁" }, sideCount: 2, onPick: { _, _, _ in }))
        case "browserjump":
            root = AnyView(JumpPickerSheet(library: library, currentID: made.books[0].id, currentTitle: made.books[0].title,
                                           currentRows: Store.loadNotebook(made.books[0].id).rows, done: { _, _ in }))
        case "browserfiles":
            root = AnyView(BoardFilesSheet(library: library, board: made.board))
        case "browserpick":
            root = AnyView(ChapterPickSheet(meta: made.books[1], done: { _ in }))
        default:
            root = AnyView(CardNotebookPicker(library: library, boardID: made.board.id, pick: { _ in }, pickChapters: { _, _ in },
                                              picked: scene == "browsergallery" ? [] : [made.books[1].id, made.books[0].id]))
        }
        let vc = UIHostingController(rootView: root.environmentObject(library))
        vc.modalPresentationStyle = .pageSheet
        Presenter.present(vc)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { print("[場景結果] 畫面開好了") }
    }

    private struct Made { let books: [NotebookMeta]; let board: NotebookMeta }

    /// 三個資料夾、八本、兩張白板，封面各有各的樣子
    private static func shelf(_ library: LibraryModel) -> Made {
        let physics = library.addFolder(in: nil, name: "物理", colorIndex: 1)
        let math = library.addFolder(in: nil, name: "數學", colorIndex: 3)
        let quantum = library.addFolder(in: physics.id, name: "量子力學", colorIndex: 4)
        func book(_ title: String, _ folder: UUID?, _ color: UIColor, _ pages: Int) -> NotebookMeta {
            var data = NotebookData(rows: (0 ..< pages).map { _ in PageRow() })
            var head = TextBox()
            head.text = title
            head.fontSize = 40
            head.bold = true
            head.x = 60
            head.y = 70
            head.fixedWidth = 460
            data.rows[0].pages[0].texts = [head]
            let made = library.addNotebook(in: folder, title: title, data: data)
            _ = Store.loadNotebook(made.id)
            for (i, row) in data.rows.enumerated() {
                Store.saveDrawing(PKDrawing(strokes: BoardTileCheck.makeStrokes(count: 40, markers: 0, origin: CGPoint(x: 60, y: 420),
                                                                                spread: CGSize(width: 420, height: 320), seed: UInt64(i + title.count * 7))), pageID: row.pages[0].id)
            }
            let art = UIGraphicsImageRenderer(size: CGSize(width: 460, height: 220)).image { c in
                color.setFill()
                c.fill(CGRect(x: 0, y: 0, width: 460, height: 220))
                UIColor.white.withAlphaComponent(0.6).setFill()
                c.cgContext.fillEllipse(in: CGRect(x: 40, y: 40, width: 130, height: 130))
            }
            if let f = Store.saveImage(art, pageID: data.rows[0].pages[0].id) {
                data.rows[0].pages[0].images = [ImageBox(file: f, x: 66, y: 160, width: 460, height: 220)]
                Store.saveNotebook(data, id: made.id)
            }
            return library.notebook(made.id) ?? made
        }
        let books = [book("電磁學", physics.id, .systemTeal, 6), book("工程數學", nil, .systemOrange, 9), book("熱力學與統計力學", nil, .systemPink, 3),
                     book("線性代數", math.id, .systemIndigo, 4), book("量子 第一章", quantum.id, .systemPurple, 5), book("古典力學", physics.id, .systemGreen, 2)]
        library.togglePin(.notebook(books[1].id))
        let board = library.addBoard(in: nil, title: "總複習", width: 100 * 842, height: 100 * 595)
        _ = library.addBoard(in: physics.id, title: "力學圖", width: 100 * 842, height: 100 * 595)
        for title in ["第一章 筆記", "例題本", "公式整理"] {
            let b = book(title, nil, .systemBrown, 2)
            library.setBoardHome(b.id, board: board.id)
        }
        return Made(books: books, board: board)
    }

    /// 一邊一直存檔、刪檔，一邊真的做備份（使用者看到的「壓縮失敗：無法打開檔案」）
    private static func backupBusy(_ library: LibraryModel) async {
        _ = shelf(library)
        Store.finishPendingSaves()
        let dir = Store.appDir.appendingPathComponent("備份測試")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 0 ..< 400 { try? Data(repeating: UInt8(i % 250), count: 60_000).write(to: dir.appendingPathComponent("\(i).bin")) }
        let writer = Task.detached {
            var i = 0
            while !Task.isCancelled {
                let u = dir.appendingPathComponent("\(i % 400).bin")
                if i % 7 == 3 { try? FileManager.default.removeItem(at: u) } else { try? Data(repeating: 7, count: 60_000).write(to: u, options: .atomic) }
                i += 1
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
        var out: [String] = [], bad = 0
        for n in 1 ... 4 {
            let t = Date()
            switch await Task.detached(operation: { BackupManager.makeZip(source: Store.dir) }).value {
            case .success(let zip):
                let books = (try? BackupReader(zip, name: "\(BackupManager.prefix)2026-12-29-1200.zip"))?.books.count ?? 0
                if books == 0 { bad += 1 }
                out.append((books > 0 ? "對：" : "不對：") + "第 \(n) 次備份成功，\(books) 本，\(Int(Date().timeIntervalSince(t) * 1000)) ms")
                try? FileManager.default.removeItem(at: zip)
            case .failure(let e):
                bad += 1
                out.append("不對：第 \(n) 次失敗：\(e)")
            }
        }
        writer.cancel()
        try? FileManager.default.removeItem(at: dir)
        let left = ((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []).filter { $0.hasPrefix(BackupSnapshot.prefix) }
        out.append((left.isEmpty ? "對：" : "不對：") + "暫存區收乾淨（剩 \(left.count)）")
        SelfTest.show("一直存檔的時候備份（v12.17.84）\n" + out.joined(separator: "\n") + "\n不對的 \(bad + (left.isEmpty ? 0 : 1)) 個")
    }
}
