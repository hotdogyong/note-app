import SwiftUI
import UIKit

// Restore.swift（v12.17.75，使用者同意的做法）：從備份還原。
// ・只拿回一本：放成新的一本「名字（備份 12-24）」，現在的完全不碰。頁面、PDF、大綱的編號全部換新——
//   App 用編號找筆跡檔，沿用舊編號的話會跟現在那一本搶同一個檔案。
// ・整份換回去：先把整份解到旁邊、每個檔都核對過，重開 App 時才換（RestoreSwap.swift 說明為什麼）；現在的整份留著，可以換回來。
// ・空間不夠就不做、先說要多少（使用者的 iPad 空間很緊）。

struct RestoreProblem: Error, Sendable { let message: String }

/// 換編號（複製筆記本、從備份放回來都用這個）
struct Renumber: Sendable {
    var books: [UUID: UUID] = [:]        // 筆記本：一起換成新的那幾本
    private(set) var pages: [UUID: UUID] = [:]
    private(set) var outlines: [UUID: UUID] = [:]
    private(set) var pdfs: [String: String] = [:]

    /// 先把這一本用到的編號都登記好
    mutating func add(_ data: NotebookData) {
        for row in data.rows {
            for page in row.pages {
                pages[page.id] = UUID()
                if let f = page.pdf?.file, pdfs[f] == nil { pdfs[f] = "pdf-\(UUID().uuidString).pdf" }
            }
        }
        for item in data.outline ?? [] { outlines[item.id] = UUID() }
    }

    /// own：這一本原本的編號（跳到同一本的捷徑要認得）
    func apply(_ source: NotebookData, own: UUID) -> NotebookData {
        var data = source
        for r in data.rows.indices {
            for p in data.rows[r].pages.indices {
                var page = data.rows[r].pages[p]
                page.id = pages[page.id] ?? page.id
                if let f = page.pdf?.file { page.pdf?.file = pdfs[f] ?? f }
                func redirect(_ t: inout TextBox) {
                    guard let jump = t.jump, let new = pages[jump.page] else { return }
                    if jump.notebook == nil || jump.notebook == own {
                        t.jump?.notebook = nil
                    } else if let other = jump.notebook, let book = books[other] {
                        t.jump?.notebook = book
                    } else { return }
                    t.jump?.page = new
                }
                for t in (page.texts ?? []).indices { redirect(&page.texts![t]) }
                // 白板上的卡片、從那一本剪來的圖：那一本也一起換新的才改
                func relink(_ image: inout ImageBox) {
                    let old = image
                    if let link = old.link, let book = books[link] {
                        image.link = book
                        if var c = old.chapter {
                            c.outline = c.outline.map { outlines[$0] ?? $0 }
                            c.start = pages[c.start] ?? c.start
                            c.end = c.end.map { pages[$0] ?? $0 }
                            image.chapter = c
                        }
                    }
                    if let source = old.sourceNotebook, let book = books[source] {
                        image.sourceNotebook = book
                        image.sourcePage = old.sourcePage.map { pages[$0] ?? $0 }
                    }
                }
                for i in (page.images ?? []).indices {
                    relink(&page.images![i])
                    page.images![i].eachPacked(text: redirect, image: relink)      // 收在小標籤裡的（v12.19.0）
                }
                data.rows[r].pages[p] = page
            }
        }
        data.bookmarks = data.bookmarks?.compactMap { pages[$0] }
        data.outline = data.outline?.compactMap { (item: OutlineItem) -> OutlineItem? in
            guard let new = pages[item.pageID] else { return nil }
            var copy = item
            copy.id = outlines[item.id] ?? UUID()
            copy.pageID = new
            copy.parentID = item.parentID.flatMap { outlines[$0] }
            return copy
        }
        data.lastPage = data.lastPage.flatMap { pages[$0] }
        for k in (data.pins ?? []).indices {
            if let old = data.pins?[k].pageID, let new = pages[old] { data.pins?[k].pageID = new }
        }
        return data
    }
}

/// 打開一份備份來看（zip 不解開，只讀目錄和清單）
final class BackupReader: @unchecked Sendable {
    struct Book: Identifiable, Hashable, Sendable {
        let id: UUID
        let title: String
        let place: String            // 在哪個資料夾
        let modified: Date
        let isBoard: Bool
        let size: Int64
    }

    let url: URL
    let zip: ZipReader
    let library: LibraryData
    let books: [Book]                // 新改的在前面；最近刪除的、隨手記不列
    let files: Int
    let total: Int64                 // 整份解開多大
    let label: String                // 哪一天的（畫面上寫的）
    let tag: String                  // 放回來的那一本名字後面加的
    private let root: String
    private let owned: [UUID: [(name: String, entry: ZipEntry)]]     // 每一本的檔案（name：在那一本資料夾裡的位置）
    private let loose: [String: ZipEntry]                            // 不屬於哪一本的
    private let covers: [UUID: ZipEntry]                             // 備份裡存著的封面（v12.17.84）
    private let coverZip: ZipReader?                                 // 封面另外開一個讀（跟「放回來」同時讀同一個會亂掉）
    private let coverLock = NSLock()

    /// 那一天的封面
    func cover(_ id: UUID) -> Data? {
        guard let e = covers[id], let zip = coverZip else { return nil }
        coverLock.lock()
        defer { coverLock.unlock() }
        return try? zip.data(e)
    }

    init(_ url: URL, name: String) throws {
        let zip = try ZipReader(url)
        let listName = Store.systemFolderName + "/library.json"
        guard let list = zip.entries.filter({ $0.path.hasSuffix(listName) }).min(by: { $0.path.count < $1.path.count }) else {
            throw RestoreProblem(message: "這個檔案裡沒有 Notee 的筆記，可能選錯檔了")
        }
        let root = String(list.path.dropLast(listName.count))
        let spare = zip.entries.first { $0.path == root + Store.systemFolderName + "/library-備份.json" }
        guard let lib = (try? JSONDecoder().decode(LibraryData.self, from: zip.data(list)))
                ?? spare.flatMap({ try? JSONDecoder().decode(LibraryData.self, from: zip.data($0)) }) else {
            throw RestoreProblem(message: "這一份備份的清單壞了，換一份試試")
        }

        // 每個檔案是哪一本的
        var dirs: [String: UUID] = [:]
        for m in lib.notebooks { dirs[Self.dir(of: m, in: lib)] = m.id }
        var owned: [UUID: [(name: String, entry: ZipEntry)]] = [:]
        var loose: [String: ZipEntry] = [:]
        var sizes: [UUID: Int64] = [:]
        var sum: Int64 = 0, n = 0
        for e in zip.entries where !e.isFolder && e.path.hasPrefix(root) {
            sum += e.size
            n += 1
            let rel = String(e.path.dropFirst(root.count))
            var at = rel.startIndex
            var found = false
            while let slash = rel[at...].firstIndex(of: "/") {
                if let id = dirs[String(rel[..<slash])] {
                    owned[id, default: []].append((String(rel[rel.index(after: slash)...]), e))
                    sizes[id, default: 0] += e.size
                    found = true
                    break
                }
                at = rel.index(after: slash)
            }
            if !found { loose[rel] = e }
        }
        self.url = url
        self.zip = zip
        self.root = root
        self.owned = owned
        self.loose = loose
        // 封面：自己選的照片 > 白板離開時的畫面 > 自動畫的第一頁（檔名後面是時間，拿最新的）
        var covers: [UUID: ZipEntry] = [:], best: [UUID: (Int, String)] = [:]
        for (path, e) in loose where path.hasSuffix(".jpg") && path.contains("/封面") {
            let file = (path as NSString).lastPathComponent
            guard let id = UUID(uuidString: String(file.prefix(36))) else { continue }
            let rank = (file.hasSuffix("-照片.jpg") ? 2 : file.hasSuffix("-畫面.jpg") ? 1 : 0, file)
            if let old = best[id], old >= rank { continue }
            best[id] = rank
            covers[id] = e
        }
        self.covers = covers
        coverZip = covers.isEmpty ? nil : try? ZipReader(url)
        library = lib
        total = sum
        files = n
        let day = Self.dates(name)
        label = day.label
        tag = day.tag
        books = lib.notebooks.filter { Self.alive($0, in: lib) && $0.draftOf == nil }.map { m in
            var place = Self.names(m.folderID, in: lib).joined(separator: " / ")
            if let b = m.boardID, let board = lib.notebooks.first(where: { $0.id == b }) { place = "白板「\(board.title)」裡" }
            return Book(id: m.id, title: m.title, place: place.isEmpty ? "最外層" : place, modified: m.modified,
                        isBoard: m.isBoard == true, size: sizes[m.id] ?? 0)
        }.sorted { $0.modified > $1.modified }
    }

    /// 「筆記軟體備份-2026-12-24-2130.zip」→「12/24 21:30」和「12-24」
    static func dates(_ name: String) -> (label: String, tag: String) {
        let digits = name.replacingOccurrences(of: BackupManager.prefix, with: "").split { !$0.isNumber }.map(String.init)
        guard digits.count >= 3, digits[0].count == 4, digits[1].count == 2, digits[2].count == 2 else { return (name, "") }
        var label = "\(digits[0])/\(digits[1])/\(digits[2])"
        if digits.count > 3, digits[3].count == 4 { label += " \(digits[3].prefix(2)):\(digits[3].suffix(2))" }
        return (label, "\(digits[1])-\(digits[2])")
    }

    static func alive(_ m: NotebookMeta, in lib: LibraryData) -> Bool { m.deletedAt == nil && !gone(m.folderID, in: lib) }

    /// 這個資料夾（或它的上層）在最近刪除裡，或根本不在了
    static func gone(_ id: UUID?, in lib: LibraryData) -> Bool {
        var now = id
        for _ in 0 ..< 50 {
            guard let i = now else { return false }
            guard let f = lib.folders.first(where: { $0.id == i }), f.deletedAt == nil else { return true }
            now = f.parentID
        }
        return true
    }

    private static func names(_ id: UUID?, in lib: LibraryData) -> [String] {
        var out: [String] = [], now = id
        for _ in 0 ..< 50 {
            guard let i = now, let f = lib.folders.first(where: { $0.id == i }) else { break }
            out.insert(f.name, at: 0)
            now = f.parentID
        }
        return out
    }

    /// 那一本在備份裡的位置（跟 Store.notebookDir 同一套規則，但是照備份裡的清單算）
    private static func dir(of m: NotebookMeta, in lib: LibraryData) -> String {
        let trash = Store.systemFolderName + "/最近刪除/"
        if m.deletedAt != nil { return trash + Store.trashName(m.dirName, id: m.id) }
        var parts = [m.dirName ?? m.id.uuidString], now = m.folderID
        for _ in 0 ..< 50 {
            guard let i = now, let f = lib.folders.first(where: { $0.id == i }) else { break }
            if f.deletedAt != nil { return trash + ([Store.trashName(f.dirName, id: i)] + parts).joined(separator: "/") }
            parts.insert(f.dirName ?? i.uuidString, at: 0)
            now = f.parentID
        }
        return parts.joined(separator: "/")
    }

    // MARK: 只拿回一本

    /// 解好、等著搬到位的一本
    struct Ready: Sendable {
        let meta: NotebookMeta
        let dir: URL
        let main: Bool
    }

    /// 封面、HTML 卡片這種放在 _App資料 的小檔案
    struct Extra: Sendable {
        let from: URL
        let to: String               // _App資料 裡的位置
    }

    func notebook(_ id: UUID) throws -> NotebookData? {
        guard let e = owned[id]?.first(where: { $0.name == "notebook.json" })?.entry else { return nil }
        let bytes = try zip.data(e)
        guard let data = try? JSONDecoder().decode(NotebookData.self, from: bytes) else { return nil }
        return data
    }

    /// 白板裡面的筆記本，現在已經沒有的一起拿回來；還在的，卡片照樣連到現在那一本。隨手記也一起
    func together(_ id: UUID, now: LibraryData) -> [NotebookMeta] {
        guard let main = library.notebooks.first(where: { $0.id == id }) else { return [] }
        var out = [main]
        out += library.notebooks.filter { m in
            m.boardID == id && m.draftOf == nil && Self.alive(m, in: library)
                && !now.notebooks.contains { $0.id == m.id && Self.alive($0, in: now) }
        }
        out += library.notebooks.filter { d in d.deletedAt == nil && out.contains { $0.id == d.draftOf } }
        return out
    }

    func size(of metas: [NotebookMeta]) -> Int64 {
        metas.reduce(0) { sum, m in sum + (owned[m.id] ?? []).reduce(0) { $0 + (Self.wanted($1.name) ? $1.entry.size : 0) } }
    }

    /// 歷史版本不帶（跟複製筆記本一樣）；以前讀不出來、改名留著的也不帶
    private static func wanted(_ name: String) -> Bool { !name.hasPrefix("歷史版本/") && !name.contains("讀不出來-") }

    func unpack(_ id: UUID, now: LibraryData, to work: URL, progress: (Double) -> Void) throws -> (books: [Ready], extras: [Extra]) {
        let metas = together(id, now: now)
        var numbers = Renumber()
        var datas: [UUID: NotebookData] = [:]
        for m in metas {
            guard let d = try notebook(m.id) else {
                if m.id == id { throw RestoreProblem(message: "這一份備份裡，這一本的內容讀不出來。換一天的備份試試") }
                continue
            }
            datas[m.id] = d
            numbers.add(d)
            numbers.books[m.id] = UUID()
        }
        let all = max(size(of: metas), 1)
        var done: Int64 = 0
        var out: [Ready] = [], extras: [Extra] = []
        let place = Self.gone(metas.first?.folderID, in: now) ? nil : metas.first?.folderID

        for m in metas {
            guard let data = datas[m.id], let new = numbers.books[m.id] else { continue }
            let dir = work.appendingPathComponent(new.uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var here = Set<UUID>()               // 有筆跡檔的頁
            for (name, e) in owned[m.id] ?? [] where Self.wanted(name) {
                try Task.checkCancellation()
                done += e.size
                progress(Double(done) / Double(all))
                var to = name
                if name == "notebook.json" { continue }
                if name.hasPrefix("筆跡/page-") {
                    // page-<編號>.drawing、page-<編號>.tiles/…（分區儲存的白板）
                    let rest = name.dropFirst("筆跡/page-".count)
                    guard let old = UUID(uuidString: String(rest.prefix(36))), let page = numbers.pages[old] else { continue }
                    here.insert(old)
                    to = "筆跡/page-\(page.uuidString)\(rest.dropFirst(36))"
                } else if name.hasSuffix(".pdf"), !name.contains("/") {
                    guard let pdf = numbers.pdfs[name] else { continue }
                    to = pdf
                }
                try zip.extract(e, to: dir.appendingPathComponent(to))
            }
            // 很舊的筆記：筆跡、PDF 放在最外層
            for row in data.rows {
                for page in row.pages {
                    if !here.contains(page.id), let e = loose["page-\(page.id.uuidString).drawing"], let n = numbers.pages[page.id] {
                        try zip.extract(e, to: dir.appendingPathComponent("筆跡/page-\(n.uuidString).drawing"))
                    }
                    if let f = page.pdf?.file, let n = numbers.pdfs[f], let e = loose[f] {
                        let to = dir.appendingPathComponent(n)
                        if !FileManager.default.fileExists(atPath: to.path) { try zip.extract(e, to: to) }
                    }
                    for image in ImageBox.everything(page.images ?? []) {
                        if let movie = Movies.parse(image.url)?.id {      // 影片的名稱、長度；檔案點卡片時再去拿（v12.17.80）
                            try extra("影片/\(movie).json", as: "影片/\(movie).json", work, &extras)
                            continue
                        }
                        guard let id = HTMLCard.parse(image.url)?.id else { continue }
                        try extra("HTML卡片/\(id).html", as: "HTML卡片/\(id).html", work, &extras)
                    }
                }
            }
            do { try Store.json(numbers.apply(data, own: m.id)).write(to: dir.appendingPathComponent("notebook.json"), options: .atomic) } catch {
                throw RestoreProblem(message: "寫不進去，iPad 的空間可能不夠")
            }
            for kind in ["-照片.jpg", "-畫面.jpg"] { try extra("封面/\(m.id.uuidString)\(kind)", as: "封面/\(new.uuidString)\(kind)", work, &extras) }

            var meta = m
            meta.id = new
            meta.folderID = place
            meta.pinned = nil
            meta.dirName = nil
            // 單獨拿回白板裡的一本：放在首頁（白板上沒有它的卡片，放回白板裡會找不到）
            meta.boardID = m.id == id ? nil : m.boardID.flatMap { numbers.books[$0] }
            meta.draftOf = m.draftOf.flatMap { numbers.books[$0] }
            if m.id == id { meta.title += tag.isEmpty ? "（備份）" : "（備份 \(tag)）" }
            out.append(Ready(meta: meta, dir: dir, main: m.id == id))
        }
        return (out, extras)
    }

    private func extra(_ name: String, as to: String, _ work: URL, _ list: inout [Extra]) throws {
        guard let e = loose[Store.systemFolderName + "/" + name], !list.contains(where: { $0.to == to }) else { return }
        let from = work.appendingPathComponent("小檔案").appendingPathComponent(to)
        try zip.extract(e, to: from)
        list.append(Extra(from: from, to: to))
    }

    // MARK: 整份

    /// 整份解到 home/準備好的備份：每個檔都核對過才會改成這個名字
    func unpackAll(home: URL, progress: (Double) -> Void) throws {
        let fm = FileManager.default
        let temp = home.appendingPathComponent(RestoreLaunch.halfName, isDirectory: true)
        let ready = home.appendingPathComponent(RestoreSwap.readyName, isDirectory: true)
        try? fm.removeItem(at: temp)
        try? fm.removeItem(at: ready)
        do {
            try fm.createDirectory(at: temp, withIntermediateDirectories: true)
            var done: Int64 = 0
            for e in zip.entries where e.path.hasPrefix(root) && e.path.count > root.count {
                try Task.checkCancellation()
                let rel = String(e.path.dropFirst(root.count))
                if RestoreSwap.skip(rel.split(separator: "/").first.map(String.init) ?? ".") { continue }
                let to = temp.appendingPathComponent(rel, isDirectory: e.isFolder)
                if e.isFolder { try fm.createDirectory(at: to, withIntermediateDirectories: true) } else { try zip.extract(e, to: to) }
                done += e.size
                progress(Double(done) / Double(max(total, 1)))
            }
            let list = temp.appendingPathComponent(Store.systemFolderName).appendingPathComponent("library.json")
            if (try? JSONDecoder().decode(LibraryData.self, from: Data(contentsOf: list))) == nil {
                try Store.json(library).write(to: list, options: .atomic)      // 清單壞了、用的是備份的那一份：換成好的
            }
            try fm.moveItem(at: temp, to: ready)
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
    }
}

/// 打開 App 最前面：有等著換的就先換（這時候還沒有人讀過任何筆記）
@MainActor
enum RestoreLaunch {
    nonisolated static let halfName = "解開中"
    private(set) static var outcome = RestoreSwap.Outcome.nothing

    /// 放在 App 自己的地方（「檔案」App 看不到、也不會被備份進去）
    nonisolated static var home: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("還原", isDirectory: true)
    }

    nonisolated static var work: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("還原用", isDirectory: true)
    }

    static func run() {
        let place = home, temp = work
        outcome = RestoreSwap.run(home: place, documents: Store.appDir)
        if case .done = outcome {
            UserDefaults.standard.set(0.0, forKey: Store.settingsStampKey)      // 筆盒、模板這些設定也用換上來的那一份
        }
        guard RestoreSwap.plan(place) == nil else { return }
        // 上次解到一半、下載到一半留下的：自己做的暫存，清掉
        DispatchQueue.global(qos: .utility).async {
            for url in [place.appendingPathComponent(halfName), place.appendingPathComponent(RestoreSwap.readyName), temp] {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// 換好了（或沒換成）跟使用者說一聲
    static func tell() {
        let title: String, message: String
        switch outcome {
        case .nothing, .stuck: return
        case .done:
            title = "換好了"
            message = "現在的筆記是備份裡的樣子。原本的整份都還留著：設定 → 備份 → 從備份還原，最下面可以換回來；確定不要了再自己刪掉，空間才會還回來。"
        case .failed(let why):
            title = "沒有換成"
            message = "\(why)。筆記還是原本的樣子，什麼都沒有少。"
        }
        outcome = .nothing
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .cancel))
            Presenter.present(alert)
        }
    }
}

/// 換到一半被系統擋住（正常不會發生）：先不要打開筆記，免得存到一半的地方
struct RestoreStuckView: View {
    let why: String
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "externaldrive.badge.exclamationmark").font(.system(size: 44))
            Text("換到一半，還沒換完").font(.title3.bold())
            Text("原本的筆記和備份的都還在，沒有少。請把 Notee 關掉再打開一次，會接著做完；還是這樣的話把 iPad 重開機。\n\n先不要刪掉 Notee。（\(why)）")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding(40)
    }
}
