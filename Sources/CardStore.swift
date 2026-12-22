import SwiftUI
import UIKit
import ImageIO

// CardStore.swift：概念卡的卡片庫（雛形；設計寫在 docs/概念卡設計.md）
// CardFiles：檔案（哪裡都能叫，存檔排在自己的背景佇列）；CardStore：記憶體裡的索引，畫面都看它

/// 卡片的檔案。存檔規則跟 Store 一樣：先放記憶體、背景寫、寫不進去就留著再試，不吞錯
enum CardFiles {
    static let folderName = "_卡片庫"
    static var folder: URL { Store.dir.appendingPathComponent(folderName, isDirectory: true) }
    static var trash: URL { folder.appendingPathComponent("最近刪除", isDirectory: true) }

    /// md 裡寫的相對路徑 → 真的位置
    static func url(_ path: String) -> URL { folder.appendingPathComponent(path.removingPercentEncoding ?? path) }
    static func attachments(_ id: UUID) -> URL { folder.appendingPathComponent("附件/" + id.uuidString, isDirectory: true) }

    private static let queue = DispatchQueue(label: "card.save", qos: .utility)
    private static let lock = NSLock()
    private struct Job { var generation: Int; var text: String; var url: URL; var old: Set<URL> }
    nonisolated(unsafe) private static var pending: [UUID: Job] = [:]
    nonisolated(unsafe) private static var generation = 0

    static func location(_ card: NoteCard) -> URL {
        (card.deleted == nil ? folder : trash).appendingPathComponent(card.file)
    }

    /// 排進去存。old：改了檔名、搬進最近刪除時原本的檔案，新的寫好才拿掉
    static func save(_ card: NoteCard, replacing old: URL? = nil) {
        let url = location(card)
        lock.lock()
        generation += 1
        let first = pending[card.id] == nil
        var olds = pending[card.id]?.old ?? []
        if let p = pending[card.id], p.url != url { olds.insert(p.url) }
        if let o = old { olds.insert(o) }
        olds.remove(url)
        pending[card.id] = Job(generation: generation, text: card.fileText(), url: url, old: olds)
        lock.unlock()
        if first { queue.asyncAfter(deadline: .now() + 0.5) { write(card.id) } }
    }

    static func isPending(_ id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return pending[id] != nil
    }

    private static func write(_ id: UUID) {
        lock.lock()
        let job = pending[id]
        lock.unlock()
        guard let job = job else { return }
        do {
            try FileManager.default.createDirectory(at: job.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(job.text.utf8).write(to: job.url, options: .atomic)
        } catch {
            Store.reportWriteFailure(error)                         // 空間滿：留著記憶體這份，過一下再試
            queue.asyncAfter(deadline: .now() + 15) { write(id) }
            return
        }
        for old in job.old where Store.exists(old) {
            do { try FileManager.default.removeItem(at: old) } catch { print("卡片：舊檔拿不掉 \(error)") }
        }
        lock.lock()
        let newer = pending[id].map { $0.generation != job.generation } ?? false
        if !newer { pending[id] = nil }
        lock.unlock()
        if newer { queue.asyncAfter(deadline: .now() + 0.3) { write(id) } }
    }

    /// 排隊中的都寫完（進背景、備份、換資料夾之前）
    static func flush() {
        CardSketchFile.flush()
        queue.sync {
            lock.lock()
            let ids = Array(pending.keys)
            lock.unlock()
            for id in ids { write(id) }
        }
    }

    /// 掃整個卡片庫（背景叫）
    static func scan() -> [(card: NoteCard, hadID: Bool)] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        var out: [(NoteCard, Bool)] = []
        for (dir, deleted) in [(folder, false), (trash, true)] {
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? []   // 還沒有資料夾＝沒有卡片
            for f in files where f.pathExtension.lowercased() == "md" {
                guard let data = try? Data(contentsOf: f), let text = String(data: data, encoding: .utf8) else {
                    print("卡片：讀不出來 \(f.lastPathComponent)")
                    continue
                }
                let date = (try? f.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? Date()
                let (parsed, had) = NoteCard.parse(text, file: f.lastPathComponent, fileDate: date)
                var card = parsed
                if deleted, card.deleted == nil { card.deleted = date }
                if !deleted { card.deleted = nil }
                out.append((card, had))
            }
        }
        return out
    }

    static func deleteForever(_ card: NoteCard) throws {
        flush()
        let url = location(card)
        if Store.exists(url) { try FileManager.default.removeItem(at: url) }
        let dir = attachments(card.id)
        if Store.exists(dir) { try FileManager.default.removeItem(at: dir) }
    }

    // MARK: 附件

    /// 存一張圖片，回傳寫進 md 的相對路徑；寫不進去回 nil（已經跳警告）
    static func saveImage(_ image: UIImage, card: UUID) -> String? {
        var alpha = false
        if let info = image.cgImage?.alphaInfo { alpha = !(info == .none || info == .noneSkipFirst || info == .noneSkipLast) }
        guard let data = alpha ? image.pngData() : image.jpegData(compressionQuality: 0.9) else { return nil }
        return saveAttachment(data, name: "img-" + UUID().uuidString.prefix(8) + (alpha ? ".png" : ".jpg"), card: card)
    }

    static func saveAttachment(_ data: Data, name: String, card: UUID) -> String? {
        let dir = attachments(card)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: dir.appendingPathComponent(name), options: .atomic)
        } catch {
            Store.reportWriteFailure(error)
            return nil
        }
        forgetSize("附件/\(card.uuidString)/\(name)")
        return "附件/\(card.uuidString)/\(name)"
    }

    nonisolated(unsafe) private static var sizes: [String: CGSize] = [:]
    private static let sizeLock = NSLock()

    /// 圖有幾個像素（只看檔頭，不解碼；記住）
    static func pixelSize(_ path: String) -> CGSize? {
        sizeLock.lock()
        let hit = sizes[path]
        sizeLock.unlock()
        if let hit = hit { return hit }
        guard let source = CGImageSourceCreateWithURL(url(path) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? CGFloat, let h = props[kCGImagePropertyPixelHeight] as? CGFloat,
              w > 0, h > 0 else { return nil }
        let turned = ((props[kCGImagePropertyOrientation] as? Int) ?? 1) >= 5       // 照片轉 90 度的
        let size = turned ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
        sizeLock.lock()
        sizes[path] = size
        sizeLock.unlock()
        return size
    }

    static func forgetSize(_ path: String) {
        sizeLock.lock()
        sizes[path] = nil
        sizeLock.unlock()
    }
}

/// 卡片庫（記憶體裡的索引）
@MainActor
final class CardStore: ObservableObject {
    static let shared = CardStore()
    /// 哪張卡片變了（object＝UUID；nil＝整個重讀）
    static let changed = Notification.Name("CardStoreChanged")

    @Published private(set) var cards: [UUID: NoteCard] = [:]
    @Published private(set) var loaded = false
    private var loading = false
    private var again = false                               // 掃到一半又有人叫：掃完再掃一次（中間丟進來的檔才不會漏）
    private var loadedFolder: URL?

    private init() {}

    /// 打開 App、回到前景時叫。放在背景掃；還沒寫進檔案的以記憶體為準
    func load() {
        guard !loading else { again = true; return }
        loading = true
        again = false
        let dir = CardFiles.folder
        let before = cards
        Task {
            let found = await Task.detached(priority: .userInitiated) {
                CardFiles.flush()                                          // 還沒寫的先寫完，掃到的才是最新的
                return CardFiles.scan()
            }.value
            self.loading = false
            guard dir == CardFiles.folder else { self.load(); return }     // 掃到一半換了資料夾
            self.merge(found, before: before, fresh: self.loadedFolder != dir)
            self.loadedFolder = dir
            if self.again { self.load() }
        }
    }

    func waitUntilLoaded() async {
        if !loaded { load() }
        while !loaded { try? await Task.sleep(nanoseconds: 50_000_000) }
    }

    /// before：開始掃的時候記憶體裡的樣子。掃的途中動過的卡片（改字、改名、刪除）掃到的是舊的，一律以記憶體為準
    private func merge(_ found: [(card: NoteCard, hadID: Bool)], before: [UUID: NoteCard], fresh: Bool) {
        var next: [UUID: NoteCard] = [:]
        var toSave: [NoteCard] = []
        let touched = Set(before.keys).union(cards.keys).filter { before[$0] != cards[$0] }
        for item in found {
            var card = item.card
            if touched.contains(card.id) { continue }
            if next[card.id] != nil { card.id = UUID(); toSave.append(card) }      // 在「檔案」裡複製了一份：給新的編號
            else if !item.hadID {
                // 沒有檔頭的：同一個檔名以前給過編號就沿用
                if let old = cards.values.first(where: { $0.file == card.file && $0.deleted == nil }) { card.id = old.id }
                toSave.append(card)
            }
            next[card.id] = card
        }
        for (id, card) in cards where next[id] == nil || CardFiles.isPending(id) {
            // 沒掃到的：剛動過的、檔案還在只是這次讀不到的，都留著（換了資料夾的話，沒動過的是舊資料夾的卡片，不留）
            let keep = touched.contains(id) || CardFiles.isPending(id) || (loadedFolder == CardFiles.folder && Store.exists(CardFiles.location(card)))
            if keep { next[id] = card }
        }
        for card in toSave { CardFiles.save(card) }
        let limit = Date().addingTimeInterval(-Double(LibraryModel.trashDays) * 86400)
        for card in next.values {
            guard let d = card.deleted, d < limit else { continue }
            do { try CardFiles.deleteForever(card); next[card.id] = nil } catch { print("卡片：過期的刪不掉 \(error)") }
        }
        let old = cards
        if next != old || !loaded { cards = next }
        loaded = true
        guard !fresh || !old.isEmpty else { NotificationCenter.default.post(name: Self.changed, object: nil); return }
        for (id, card) in next where old[id] != card { NotificationCenter.default.post(name: Self.changed, object: id) }
    }

    // MARK: 查

    func card(_ id: UUID) -> NoteCard? { cards[id] }

    func list(search: String = "", tag: String? = nil, trash: Bool = false) -> [NoteCard] {
        cards.values.filter { ($0.deleted != nil) == trash && (tag == nil || $0.tags.contains(tag!)) && $0.matches(search) }
            .sorted { $0.modified != $1.modified ? $0.modified > $1.modified : $0.title < $1.title }
    }

    /// 用過的標籤，多的在前面
    var tags: [(name: String, count: Int)] {
        var n: [String: Int] = [:]
        for c in cards.values where c.deleted == nil { for t in c.tags { n[t, default: 0] += 1 } }
        return n.map { ($0.key, $0.value) }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
    }

    // MARK: 改

    @discardableResult
    func add(title: String = "", body: String = "", tags: [String] = []) -> NoteCard {
        var card = NoteCard()
        card.title = title
        card.body = body
        card.tags = tags
        card.file = uniqueFile(card)
        cards[card.id] = card
        CardFiles.save(card)
        NotificationCenter.default.post(name: Self.changed, object: card.id)
        return card
    }

    /// 改內容、標題、標籤（跟原本一樣就不動）。檔名在 settleName 才換，打標題的時候不會一直改名
    func update(_ id: UUID, _ change: (inout NoteCard) -> Void) {
        guard var card = cards[id] else { return }
        let old = card
        change(&card)
        guard card != old else { return }
        if card.title != old.title || card.body != old.body || card.tags != old.tags { card.modified = NoteCard.now() }
        cards[id] = card
        CardFiles.save(card)
        NotificationCenter.default.post(name: Self.changed, object: id)
    }

    /// 標題打完了：檔名換成新標題
    func settleName(_ id: UUID) {
        guard var card = cards[id], card.deleted == nil else { return }
        let name = uniqueFile(card)
        guard name != card.file else { return }
        let old = CardFiles.location(card)
        card.file = name
        cards[id] = card
        CardFiles.save(card, replacing: old)
    }

    private func uniqueFile(_ card: NoteCard) -> String {
        let used = Set(cards.values.filter { $0.id != card.id && ($0.deleted == nil) == (card.deleted == nil) }.map { $0.file.lowercased() })
        let stem = NoteCard.fileStem(card.title)
        var name = stem + ".md"
        var k = 2
        while used.contains(name.lowercased()) { name = "\(stem) \(k).md"; k += 1 }
        return name
    }

    func moveToTrash(_ id: UUID) { setDeleted(id, NoteCard.now()) }
    func restore(_ id: UUID) { setDeleted(id, nil) }

    private func setDeleted(_ id: UUID, _ date: Date?) {
        guard var card = cards[id], (card.deleted == nil) != (date == nil) else { return }
        let old = CardFiles.location(card)
        card.deleted = date
        card.file = uniqueFile(card)
        cards[id] = card
        CardFiles.save(card, replacing: old)
        NotificationCenter.default.post(name: Self.changed, object: id)
    }

    /// 永久刪除（連附件）
    func deleteForever(_ id: UUID) {
        guard let card = cards[id], card.deleted != nil else { return }
        do {
            try CardFiles.deleteForever(card)
            cards[id] = nil
            NotificationCenter.default.post(name: Self.changed, object: id)
        } catch {
            Store.reportWriteFailure(error)
        }
    }

    // MARK: 出現在哪幾張白板

    /// 在背景找每張白板的檔案裡有沒有這張卡片（只比對文字，不解析整份 JSON）
    func boards(of id: UUID) async -> [NotebookMeta] {
        let boards = Store.libraryCache.notebooks.filter { $0.isBoard == true && $0.deletedAt == nil }
        let files = boards.map { Store.notebookURL($0.id) }
        let needle = Data((CardPlace.prefix + id.uuidString).utf8)
        let hits = await Task.detached(priority: .userInitiated) { () -> [Int] in
            // 還沒寫進檔案的（剛從白板放上去）也要算到
            Store.finishPendingSaves()
            return files.indices.filter { i in
                guard let data = try? Data(contentsOf: files[i], options: .mappedIfSafe) else { return false }
                return data.range(of: needle) != nil
            }
        }.value
        return hits.map { boards[$0] }
    }
}

/// 現在單獨打開的是哪一張（首頁那一層用；跟 CardStore 分開，改內容時整個首頁不用重算）
@MainActor
final class CardNav: ObservableObject {
    static let shared = CardNav()
    weak var library: LibraryModel?
    static let showLibrary = Notification.Name("CardShowLibrary")      // 首頁切到卡片庫（自動測試用）
    @Published var open: UUID?
    /// 正在複習的一疊（nil＝沒在複習）
    @Published var review: [UUID]?
    /// 從卡片跳到白板：白板打開後把畫面移到這張卡片（用掉就清掉）
    var focus: UUID?
}
