import PencilKit
import UIKit

// PackPicture.swift（v12.20.1，使用者：去舊版的話直接打開，不要不見）：「收起來」的東西在舊版也看得到、存過也不會丟
// （筆記 App 的一部分；版本號與檔案清單在 ContentView.swift 開頭）
//
// 舊版不認得 ImageBox.pack：打開只看到一個小標籤，一存檔裡面的東西就沒了。所以：
//   每一坨另外存一張「攤開的樣子」（圖片/pack-<編號>.jpg），圖檔的最後面接著完整的內容。看圖的程式讀到圖的結尾就停，不受影響。
//   存檔時（opened）：那個小標籤寫成這張圖、放在攤開的位置 → 舊版看到整坨的圖。小標籤自己的樣子記在 pack.label。
//   讀檔時（folded）：有 label 就換回小標籤；沒有（舊版存過，新的欄位都被丟掉了）就從圖檔把內容拿回來，舊版裡搬過的位置也跟著。
// App 裡用的一律是小標籤那種樣子；只有檔案裡是攤開的。讀、寫 notebook.json 都要經過這裡（Store.diskNotebook、peekNotebook…）

/// 檔案裡是攤開的圖，小標籤原本的樣子記在這裡
struct PackLabel: Codable, Hashable, Sendable {
    var file: String
    var rect: CGRect
    var spot: CGPoint
}

enum PackPicture {
    static let prefix = "pack-"
    static func name(_ pack: UUID) -> String { prefix + pack.uuidString + ".jpg" }
    static func owns(_ file: String) -> Bool { file.hasPrefix(prefix) }

    /// 接在圖後面的：這張圖畫的是哪一塊、小標籤長什麼樣子
    struct Head: Codable, Sendable {
        var area: CGRect                 // 畫的範圍（跟 BoardPack.rect 一樣的座標）
        var file: String                 // 小標籤的圖檔
        var size: CGSize
        var caption: String?
        var files: [String]              // 裡面用到、那時候也真的在的圖檔
    }

    // MARK: 圖檔：圖＋內容＋說明＋兩個長度＋記號

    private static let magic = Data("NoteePk1".utf8)

    static func write(_ picture: Data, _ head: Head, _ pack: BoardPack, to url: URL) throws {
        let inside = try Store.json(pack), top = try Store.json(head)
        var out = picture
        out.append(inside)
        out.append(top)
        for n in [inside.count, top.count] { withUnsafeBytes(of: UInt64(n).littleEndian) { out.append(contentsOf: $0) } }
        out.append(magic)
        try out.write(to: url, options: .atomic)
    }

    private static let heads = LockedMap<String, Head>()

    /// 圖在不在、畫的是哪一塊（每次存檔都會問，看過的記著）
    static func head(_ url: URL) -> Head? {
        guard Store.exists(url) else { return nil }
        if let known = heads[url.path] { return known }
        guard let found = tail(url, all: false)?.head else { return nil }
        heads[url.path] = found
        return found
    }

    static func read(_ url: URL) -> (head: Head, pack: BoardPack)? {
        guard let t = tail(url, all: true), let data = t.inside, let pack = try? JSONDecoder().decode(BoardPack.self, from: data) else { return nil }
        return (t.head, pack)
    }

    private static func tail(_ url: URL, all: Bool) -> (head: Head, inside: Data?)? {
        guard let f = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? f.close() }
        func take(_ at: UInt64, _ n: Int) -> Data? {
            guard n > 0, (try? f.seek(toOffset: at)) != nil, let d = try? f.read(upToCount: n), d.count == n else { return nil }
            return d
        }
        guard let end = try? f.seekToEnd(), end > 24, let last = take(end - 24, 24), last.suffix(8) == magic else { return nil }
        func number(_ d: Data) -> UInt64 { d.reversed().reduce(0) { $0 << 8 | UInt64($1) } }
        let inside = number(last.prefix(8)), top = number(last.dropFirst(8).prefix(8))
        guard inside < end, top < end, inside + top + 24 < end, let words = take(end - 24 - top, Int(top)),
              let head = try? JSONDecoder().decode(Head.self, from: words) else { return nil }
        return (head, all ? take(end - 24 - top - inside, Int(inside)) : nil)
    }

    // MARK: 把圖補齊

    /// 檔案裡還有不是攤開樣子的（剛收起來、v12.19.0／v12.20.0 收的、舊版存過的）：補好圖之後要再存一次
    static let behind = LockedMap<UUID, Bool>()

    @MainActor private static var line: [UUID] = []
    @MainActor private static var working = false
    @MainActor static var isIdle: Bool { !working && line.isEmpty }        // 自動測試看

    /// 等一下（收起來的動畫做完）把這張白板缺的圖畫好、存起來。一張一張做
    @MainActor static func keep(_ board: UUID) {
        if !line.contains(board) { line.append(board) }
        guard !working else { return }
        working = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            while let next = line.first {
                line.removeFirst()
                await fill(next)
            }
            working = false
        }
    }

    @MainActor private static func fill(_ board: UUID) async {
        func there() -> Bool { Store.libraryCache.notebooks.contains { $0.id == board } && Store.unreadableReason(Store.notebookURL(board)) == nil }
        guard there() else { return }
        guard let (page, boxes) = await Task.detached(priority: .utility, operation: { () -> (NotePage, [ImageBox])? in
            let data = Store.peekNotebook(board)
            return data.rows.first?.pages.first.map { ($0, data.allImages.filter { $0.pack != nil }) }
        }).value else { return }
        guard !boxes.isEmpty else { return }
        var made = behind[board] == true
        for box in boxes {
            guard let pack = box.pack else { continue }
            let folder = Store.imagesFolder(board)
            guard Store.exists(folder), head(folder.appendingPathComponent(name(pack.id))) == nil else { continue }
            guard let (image, area) = await draw(pack, page: page, folder: folder) else { continue }
            let to = Store.imagesFolder(board)                     // 畫的時候可能改名、搬走了
            guard there(), Store.exists(to) else { return }
            let error = await Task.detached(priority: .utility) { () -> Error? in
                let inner = Set(ImageBox.everything(pack.images).map(\.file)).filter { !$0.isEmpty && Store.exists(to.appendingPathComponent($0)) }
                let head = Head(area: area, file: box.file, size: CGSize(width: box.width, height: box.height), caption: box.caption, files: inner.sorted())
                guard let bytes = image.jpegData(compressionQuality: 0.85) else { return CocoaError(.fileWriteUnknown) }
                do { try write(bytes, head, pack, to: to.appendingPathComponent(name(pack.id))) } catch { return error }
                return nil
            }.value
            if let error { Store.reportWriteFailure(error); return }
            made = true
        }
        if made, there() { Store.rewriteNotebook(board) }          // 再存一次，檔案裡才會是攤開的樣子
    }

    @MainActor private static func draw(_ pack: BoardPack, page: NotePage, folder: URL) async -> (UIImage, CGRect)? {
        await RemoteAPI.renderMath(PackLayout(pack, page: page).texts, wrap: textWrapWidth(page.spec))
        let layout = PackLayout(pack, page: page), area = layout.area
        let px = min(2.5, sqrt(12_000_000 / (area.width * area.height)), 8000 / max(area.width, area.height))
        return await PackPeek.paint(pack, layout, page: page, folder: folder, parts: [area], px: px, edge: true)?.first.map { ($0, area) }
    }

    /// 換了新版之後第一次打開 App：還沒打開過的白板裡，之前收起來的也先補好
    @MainActor static func checkAll() {
        let key = "packPicturesChecked"
        guard UserDefaults.standard.string(forKey: key) != appVersion else { return }
        let boards = Store.libraryCache.notebooks.filter { $0.deletedAt == nil }.map { ($0.id, Store.notebookURL($0.id)) }
        Task { @MainActor in
            let found = await Task.detached(priority: .utility) {
                boards.filter { b in
                    autoreleasepool {
                        guard let d = try? Data(contentsOf: b.1, options: .mappedIfSafe) else { return false }
                        return d.range(of: Data("\"pack\":{".utf8)) != nil || d.range(of: Data("\"\(prefix)".utf8)) != nil
                    }
                }.map(\.0)
            }.value
            found.forEach { keep($0) }
            UserDefaults.standard.set(appVersion, forKey: key)
        }
    }
}

// MARK: 存檔、讀檔時換樣子

extension ImageBox {
    /// 存檔用：攤開的圖、放在攤回來會在的位置。圖還沒畫好就照原本的樣子
    func opened(_ folder: URL) -> ImageBox {
        guard var p = pack, p.label == nil, let head = PackPicture.head(folder.appendingPathComponent(PackPicture.name(p.id))) else { return self }
        var b = self
        let mid = CGPoint(x: x + width / 2, y: y + height / 2), dx = mid.x - p.spot.x, dy = mid.y - p.spot.y
        p.label = PackLabel(file: file, rect: CGRect(x: x, y: y, width: width, height: height), spot: p.spot)
        b.file = PackPicture.name(p.id)
        b.x = head.area.minX + dx
        b.y = head.area.minY + dy
        b.width = head.area.width
        b.height = head.area.height
        // v12.19.0、v12.20.0 認得 pack、不認得 label：攤回去的位置是看「框的中間離 spot 多遠」，所以 spot 也跟著換
        p.spot = CGPoint(x: b.x + b.width / 2 - dx, y: b.y + b.height / 2 - dy)
        b.pack = p
        return b
    }

    /// 讀檔用：換回小標籤
    func folded(_ folder: URL) -> ImageBox {
        var b = self
        if var p = pack, let label = p.label {
            b.file = label.file
            b.x = label.rect.minX
            b.y = label.rect.minY
            b.width = label.rect.width
            b.height = label.rect.height
            p.spot = label.spot
            p.label = nil
            b.pack = p
            return b
        }
        // 舊版存過了：內容從圖檔拿回來。裡面的圖檔少了（在舊版拷貝到別本）就先不換，看得到圖比較好
        guard PackPicture.owns(file), let (head, saved) = PackPicture.read(folder.appendingPathComponent(file)),
              head.files.allSatisfy({ Store.exists(folder.appendingPathComponent($0)) }) else { return self }
        let same = (caption ?? head.caption) == head.caption && Store.exists(folder.appendingPathComponent(head.file))
        let mid = CGPoint(x: saved.spot.x + x + width / 2 - head.area.midX, y: saved.spot.y + y + height / 2 - head.area.midY)
        b.file = same ? head.file : ""                            // 名稱改過、圖不見了：打開白板時重畫（mendPackLabels）
        b.caption = caption ?? head.caption
        b.width = head.size.width
        b.height = head.size.height
        b.x = mid.x - b.width / 2
        b.y = mid.y - b.height / 2
        b.rotation = 0
        b.mini = nil
        b.miniPart = nil
        b.groupID = nil
        b.pack = saved
        return b
    }

    /// 這些圖用到的每一個檔：收起來的裡面那些、攤開的圖都算（抄到別張白板用）
    static func files(_ images: [ImageBox]) -> [String] {
        everything(images).flatMap { b in [b.file] + (b.pack.map { [PackPicture.name($0.id)] } ?? []) }.filter { !$0.isEmpty }
    }
}

extension NotebookData {
    /// 頁面上的、收合的區塊裡面的
    var allImages: [ImageBox] {
        func inside(_ frames: [BoardFrame]) -> [ImageBox] { frames.compactMap(\.stash).flatMap { $0.images + inside($0.frames) } }
        return rows.flatMap(\.pages).flatMap { $0.images ?? [] } + inside(frames ?? [])
    }

    private func changed(_ change: (ImageBox) -> ImageBox) -> NotebookData {
        guard allImages.contains(where: { $0.pack != nil || PackPicture.owns($0.file) }) else { return self }
        var d = self
        for r in d.rows.indices {
            for p in d.rows[r].pages.indices { d.rows[r].pages[p].images = d.rows[r].pages[p].images?.map(change) }
        }
        func inside(_ frames: inout [BoardFrame]) {
            for i in frames.indices where frames[i].stash != nil {
                frames[i].stash!.images = frames[i].stash!.images.map(change)
                inside(&frames[i].stash!.frames)
            }
        }
        if var f = d.frames { inside(&f); d.frames = f }
        return d
    }

    func opened(_ folder: URL) -> NotebookData { changed { $0.opened(folder) } }
    func folded(_ folder: URL) -> NotebookData { changed { $0.folded(folder) } }

    /// 有收起來的、但還不是攤開的樣子
    var hasUnopened: Bool { allImages.contains { ($0.pack != nil && $0.pack?.label == nil) || ($0.pack == nil && PackPicture.owns($0.file)) } }
}

extension NotebookView {
    /// 小標籤的圖不見了、或舊版裡改過名稱：重畫
    func mendPackLabels() {
        guard isBoard, !readOnly, let pv = boardPV else { return }
        let id = pv.page.id
        var images = model.images(of: id), n = 0
        for i in images.indices where images[i].pack != nil && Store.waitingImage(images[i].file) == nil {
            guard images[i].file.isEmpty || !Store.exists(Store.imagesDir(id).appendingPathComponent(images[i].file)) else { continue }
            let look = CardCover.tag(images[i].caption ?? "收起來", folded: true)
            guard let file = Store.saveImage(look, pageID: id) else { continue }
            images[i].file = file
            images[i].width = images[i].height * look.size.width / look.size.height
            n += 1
        }
        guard n > 0 else { return }
        model.setImages(images, pageID: id)
        pv.syncImages(images)
    }
}
