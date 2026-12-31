import Foundation

// HTMLSweep.swift（v12.17.81，使用者：刪掉卡片的時候原始碼也一起清掉）
// 原始碼是全部筆記本共用的（編號＝內容的雜湊），而且刪掉之後還能按上一步拿回來，所以不在按刪除的當下清：
// ・刪掉卡片只先記下編號（left）。
// ・離開那一本之後、下次打開 App 時才看：哪裡都沒有在用了才刪檔。
//   「在用」＝資料夾裡任何一個 .json 還寫著這個編號（其他筆記本、白板、隨手記、最近刪除、歷史版本、讀不出來改名留著的），
//   或 App 內的剪貼簿、還活著的筆記本畫面（可能還能上一步）。
// ・有任何一本讀不出來、還有東西沒存進去，這次就不清（不可以當成「沒人用」）。
// ・只清「刪掉過卡片」的編號；其他的原始碼不碰。
// v12.17.82（使用者同意）：卡片的圖檔也一起清（刪掉的、改名換顏色換下來的），條件一樣；一般的照片不碰。

@MainActor
enum HTMLSweep {
    private static let key = "htmlCardsLeft"
    /// 刪掉過卡片的編號 → 上次看過還在用的時間（0＝還沒看過）
    private(set) static var left: [String: Double] {
        get { (UserDefaults.standard.dictionary(forKey: key) as? [String: Double]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    static func ids(_ images: [ImageBox]) -> Set<String> { Set(ImageBox.everything(images).compactMap { HTMLCard.parse($0.url)?.id }) }

    // MARK: 圖檔

    private static let fileKey = "htmlImagesLeft"
    /// 換下來的圖檔「筆記本編號/檔名」→ 上次看過還在用的時間
    private(set) static var leftFiles: [String: Double] {
        get { (UserDefaults.standard.dictionary(forKey: fileKey) as? [String: Double]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: fileKey) }
    }

    /// 只認自己取的檔名：img-<編號>.png／.jpg
    nonisolated static func isFile(_ name: String) -> Bool {
        guard name.hasPrefix("img-"), name.hasSuffix(".png") || name.hasSuffix(".jpg") else { return false }
        return UUID(uuidString: String(name.dropFirst(4).dropLast(4))) != nil
    }

    /// HTML 卡片的圖檔
    static func files(_ images: [ImageBox]) -> Set<String> {
        Set(ImageBox.everything(images).filter { HTMLCard.parse($0.url) != nil }.map(\.file).filter(isFile))
    }

    static func droppedFiles(_ files: Set<String>, notebook: UUID) {
        guard !files.isEmpty else { return }
        var now = leftFiles
        for f in files { now[notebook.uuidString + "/" + f] = 0 }
        leftFiles = now
    }

    /// 頁面上的圖從 old 變成 new：少掉的卡片、圖檔記下來，回傳少了哪些
    @discardableResult
    static func changed(from old: [ImageBox], to new: [ImageBox], notebook: UUID) -> (ids: Set<String>, files: Set<String>) {
        let ids = ids(old).subtracting(ids(new)), files = files(old).subtracting(ImageBox.everything(new).map(\.file))
        dropped(ids)
        droppedFiles(files, notebook: notebook)
        return (ids, files)
    }

    // MARK: 原始碼

    /// 頁面上少了這幾個編號的卡片
    static func dropped(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        var now = left
        for id in ids { now[id] = 0 }
        left = now
    }

    /// 又要用了（貼上同樣的內容、從備份放回來）：不要清
    static func keep(_ id: String) {
        guard left[id] != nil else { return }
        left[id] = nil
    }

    /// 剪貼簿、還活著的畫面在用的（編號和檔名）
    private static func held() -> Set<String> {
        var out = ids(NotebookView.clipImages.map(\.box)).union(ImageBox.everything(NotebookView.clipImages.map(\.box)).map(\.file))
        for page in PageClipboard.shared.copied?.row.pages ?? [] {          // 拷貝著、還沒貼上的頁（v12.17.85）
            out.formUnion(ids(page.images ?? []))
            out.formUnion(ImageBox.everything(page.images ?? []).map(\.file))
        }
        for view in NotebookView.openViews.allObjects {
            out.formUnion(view.model.droppedHTML)
            for page in view.model.notebook.rows.flatMap(\.pages) {
                out.formUnion(ids(page.images ?? []))
                out.formUnion(ImageBox.everything(page.images ?? []).map(\.file))
            }
        }
        return out
    }

    private static var busy = false
    private static var token = 0

    /// 離開筆記本幾秒後看一次
    static func soon(_ seconds: Double = 4) {
        guard SelfTest.scene == nil, !left.isEmpty || !leftFiles.isEmpty else { return }
        token += 1
        let mine = token
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if mine == token { await run() }
        }
    }

    /// 清掉沒人用的，回傳清了哪幾個。all：剛看過的也再看（平常同一個一天只看一次）
    @discardableResult
    static func run(all: Bool = false) async -> [String] {
        guard !busy else { return [] }
        let holding = held(), now = Date().timeIntervalSince1970
        func late(_ seen: Double) -> Bool { all || seen == 0 || abs(now - seen) > 86_400 }
        func name(_ key: String) -> String { String(key.dropFirst(37)) }              // 筆記本編號 36 個字＋「/」
        let due = left.filter { !holding.contains($0.key) && late($0.value) }.map(\.key)
        let dueFiles = leftFiles.filter { !holding.contains(name($0.key)) && late($0.value) }.map(\.key)
        guard !due.isEmpty || !dueFiles.isEmpty else { return [] }
        busy = true
        defer { busy = false }
        let books = Store.libraryCache.notebooks.map(\.id)
        let used = await Task.detached(priority: .utility) { () -> Set<String>? in
            Store.finishPendingSaves()
            guard Store.waitingCount == 0 else { return nil }
            for id in books where !Store.exists(Store.notebookDir(id).appendingPathComponent("notebook.json")) && !Store.exists(Store.legacyNotebookURL(id)) {
                return nil                                         // 清單上有、檔案卻找不到的一本：不知道它用了什麼
            }
            return usedIDs(in: Store.dir)
        }.value
        guard let used = used else { return [] }
        // 看的時候又貼上、又打開了：以現在為準
        let again = held()
        var gone: [String] = [], rest = left
        for id in due where rest[id] != nil && !again.contains(id) {
            if used.contains(id) { rest[id] = now; continue }
            let file = HTMLCard.folder.appendingPathComponent(id + ".html")
            if Store.exists(file) {
                do { try FileManager.default.removeItem(at: file) } catch { continue }      // 刪不掉：下次再試
                gone.append(id)
            }
            rest[id] = nil
        }
        left = rest
        var restFiles = leftFiles
        for key in dueFiles where restFiles[key] != nil && !again.contains(name(key)) {
            guard let book = UUID(uuidString: String(key.prefix(36))), isFile(name(key)) else { restFiles[key] = nil; continue }
            if used.contains(name(key)) { restFiles[key] = now; continue }
            let file = Store.notebookDir(book).appendingPathComponent("圖片", isDirectory: true).appendingPathComponent(name(key))
            if Store.exists(file) {
                do { try FileManager.default.removeItem(at: file) } catch { continue }
                gone.append(name(key))
            }
            restFiles[key] = nil
        }
        leftFiles = restFiles
        return gone
    }

    /// 資料夾裡所有 .json 寫到的編號、圖檔名稱；有一個讀不出來就 nil
    nonisolated static func usedIDs(in folder: URL) -> Set<String>? {
        var failed = false
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [],
                                                        errorHandler: { _, _ in failed = true; return false }) else { return nil }
        var out = Set<String>(), books = 0
        let mark = Data(HTMLCard.prefix.utf8), image = Data("img-".utf8)
        while let url = walk.nextObject() as? URL {
            guard url.pathExtension.lowercased() == "json" else { continue }
            let fine = autoreleasepool { () -> Bool in
                guard let d = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
                if url.lastPathComponent.contains("notebook") {
                    books += 1
                    // 空的、只剩半截的：後面可能還有卡片，不能當作沒有
                    let space: Set<UInt8> = [9, 10, 13, 32]
                    guard d.first(where: { !space.contains($0) }) == UInt8(ascii: "{"), d.last(where: { !space.contains($0) }) == UInt8(ascii: "}") else { return false }
                }
                var from = d.startIndex
                while let r = d.range(of: mark, in: from ..< d.endIndex) {
                    let id = String(decoding: d[r.upperBound ..< min(r.upperBound + 24, d.endIndex)], as: UTF8.self)
                    if HTMLCard.isID(id) { out.insert(id) }
                    from = r.upperBound
                }
                from = d.startIndex
                while let r = d.range(of: image, in: from ..< d.endIndex) {
                    let file = String(decoding: d[r.lowerBound ..< min(r.lowerBound + 44, d.endIndex)], as: UTF8.self)
                    if isFile(file) { out.insert(file) }
                    from = r.upperBound
                }
                return true
            }
            guard fine else { return nil }
        }
        return failed || books == 0 ? nil : out
    }
}
