import UIKit
import PencilKit

// BoardStash.swift（v12.18.0，使用者：把寫得很亂的那一坨圈起來，變成一張子白板，原位只留一個可以點進去的連結）
// （筆記 App 的一部分；版本號與檔案清單在 ContentView.swift 開頭）
//
// 套索圈起來 → 工具列「收進子白板」→ 問名稱 → 整坨（筆跡、圖、方塊、方塊之間的連線、整個在圈裡的區塊和圖釘）搬進一張新的子白板，
// 原位放一個只有名稱的小標籤（ImageBox.slim），點一下用浮動視窗打開。
//
// 不能掉資料，所以順序是：抄一份到子白板 → 從磁碟讀回來核對 → 全部對了才從外面拿掉。中間哪一步不對，外面完全不動。
// 上一步：外面照原樣放回來。子白板跟剛收進去時一樣，就移到「最近刪除」；裡面改過、寫過新的，就留著（在「白板裡的檔案」）。

/// 套索選到了什麼
struct StashPick {
    var strokes: [Int]
    var images: Set<UUID>
    var texts: Set<UUID>
    var lasso: UIBezierPath?              // 套索圈的範圍（頁面座標）；選取之後移動過就沒有
}

/// 要收進去的東西（原本那張白板的座標）
struct StashContent: @unchecked Sendable {
    var strokes: [PKStroke] = []
    var images: [ImageBox] = []
    var texts: [TextBox] = []
    var links: [BoxLink] = []
    var frames: [BoardFrame] = []
    var pins: [BoardPin] = []
    var indices: [Int] = []               // 筆跡在畫布上是第幾筆
    var bounds = CGRect.null

    var boxes: Set<UUID> { Set(images.map(\.id)).union(texts.map(\.id)) }
    var isEmpty: Bool { strokes.isEmpty && images.isEmpty && texts.isEmpty }

    /// 跟著一起走的區塊和圖釘（收合的區塊、小標籤裡面的也算）：跳到它們的捷徑要改指到新的地方
    var landmarks: Set<UUID> {
        var out = Set<UUID>()
        func add(_ frames: [BoardFrame], _ pins: [BoardPin], _ images: [ImageBox]) {
            out.formUnion(pins.map(\.id))
            for f in frames {
                out.insert(f.id)
                if let s = f.stash { add(s.frames, s.pins, s.images) }
            }
            for p in images.compactMap(\.pack) { add(p.frames, p.pins, p.images) }
        }
        add(frames, pins, images)
        return out
    }

    /// 「126 筆筆跡、3 張圖、2 個方塊」
    var summary: String {
        var parts: [String] = []
        if !strokes.isEmpty { parts.append("\(strokes.count) 筆筆跡") }
        if !images.isEmpty { parts.append("\(images.count) 張圖") }
        if !texts.isEmpty { parts.append("\(texts.count) 個方塊") }
        if !frames.isEmpty { parts.append("\(frames.count) 個區塊") }
        if !pins.isEmpty { parts.append("\(pins.count) 個圖釘") }
        return parts.joined(separator: "、")
    }

    /// 用到的圖檔（收合的區塊裡面的也算）
    var files: Set<String> {
        func inside(_ frames: [BoardFrame]) -> [String] { frames.compactMap(\.stash).flatMap { ImageBox.everything($0.images).map(\.file) + inside($0.frames) } }
        return Set(ImageBox.everything(images).map(\.file) + inside(frames))         // 收在小標籤裡的也算（v12.19.0）
    }
}

/// 子白板裡有什麼：拿來比「收進去之後有沒有改過」。兩邊都是從磁碟讀回來的，不會因為小數誤差看起來不一樣
struct StashPrint: @unchecked Sendable {
    private struct Mark {
        let rect: CGRect
        let ink: String
        let color: [CGFloat]
        let holes: Int
        func same(as o: Mark) -> Bool {
            holes == o.holes && ink == o.ink && zip(color, o.color).allSatisfy { abs($0 - $1) < 0.02 }
                // 系統給的外框是整數：存檔時座標差一點點（0.001）就可能進位，差 1 點不算
                && abs(rect.minX - o.rect.minX) < 1.6 && abs(rect.minY - o.rect.minY) < 1.6
                && abs(rect.maxX - o.rect.maxX) < 1.6 && abs(rect.maxY - o.rect.maxY) < 1.6
        }
    }
    private struct Key: Hashable { let time: Int; let points: Int }        // 幾點幾分寫的（毫秒）、幾個點
    private var strokes: [Key: [Mark]] = [:]
    private var texts: [UUID: TextBox] = [:]
    private var images: [UUID: ImageBox] = [:]
    private var links: [UUID: BoxLink] = [:]
    private var frames: [UUID: BoardFrame] = [:]
    private var pins: [UUID: BoardPin] = [:]
    private var tapes = 0
    private(set) var strokeCount = 0
    private static let light = UITraitCollection(userInterfaceStyle: .light)

    init(_ notebook: NotebookData, ink: PKDrawing) {
        for stroke in ink.strokes {
            strokeCount += 1
            var holes = 0                                            // 橡皮擦擦掉一部分：遮罩的點數會變
            stroke.mask?.cgPath.applyWithBlock { _ in holes += 1 }
            // 顏色比 RGB 差多少：系統色、廣色域的顏色存檔讀回來就不是同一個物件，用 == 比會說不一樣
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            stroke.ink.color.resolvedColor(with: Self.light).getRed(&r, green: &g, blue: &b, alpha: &a)
            strokes[Key(time: Int((stroke.path.creationDate.timeIntervalSinceReferenceDate * 1000).rounded()), points: stroke.path.count), default: []]
                .append(Mark(rect: stroke.renderBounds, ink: stroke.ink.inkType.rawValue, color: [r, g, b, a], holes: holes))
        }
        let page = notebook.rows.first?.pages.first
        for var t in page?.texts ?? [] {
            t.width = 0                                              // 打開之後自己量的，不是使用者改的
            t.tallNew = nil
            t.tie = nil                                              // 筆跡是誰的：拖一下就會重算
            texts[t.id] = t
        }
        for var b in page?.images ?? [] {
            b.miniPart = nil
            b.tie = nil
            if b.isTag { b.file = ""; b.caption = nil; b.width = 0 }     // 小標籤照那張白板的名稱自己重畫
            images[b.id] = b
        }
        for l in page?.links ?? [] { links[l.id] = l }
        for f in notebook.frames ?? [] { frames[f.id] = f }
        for p in notebook.pins ?? [] { pins[p.id] = p }
        tapes = page?.tapes?.count ?? 0
    }

    /// other 裡有的，這裡全部都有、而且一樣
    func covers(_ other: StashPrint) -> Bool { missing(other) == nil }

    /// other 裡有、這裡沒有（或不一樣）的第一樣東西；都有就是 nil
    func missing(_ other: StashPrint) -> String? {
        if strokeCount < other.strokeCount { return "筆跡 \(other.strokeCount) 筆變 \(strokeCount) 筆" }
        if tapes < other.tapes { return "紙膠帶" }
        if let t = other.texts.first(where: { texts[$0.key] != $0.value }) { return "方塊「\(t.value.text.prefix(12))」" }
        if other.images.contains(where: { images[$0.key] != $0.value }) { return "圖" }
        if other.links.contains(where: { links[$0.key] != $0.value }) { return "連線" }
        if let f = other.frames.first(where: { frames[$0.key] != $0.value }) { return "區塊「\(f.value.name)」" }
        if let p = other.pins.first(where: { pins[$0.key] != $0.value }) { return "圖釘「\(p.value.name)」" }
        for (key, wanted) in other.strokes {
            guard var here = strokes[key] else { return "一筆筆跡不見了" }
            for w in wanted {
                guard let i = here.firstIndex(where: { $0.same(as: w) }) else {
                    #if targetEnvironment(simulator)
                    print("　　核對：要 \(w)，有 \(here.first.map { "\($0)" } ?? "沒有")")
                    #endif
                    return "一筆筆跡不一樣"
                }
                here.remove(at: i)
            }
        }
        return nil
    }

    func same(as other: StashPrint) -> Bool { covers(other) && other.covers(self) }
}

/// 一次「收進子白板」：上一步、重做要知道的
final class StashRecord {
    let board: UUID                       // 新的子白板
    let page: UUID
    let name: String
    let original: StashPrint              // 剛收進去的樣子
    let clips: Set<UUID>                  // 從筆記本剪過來的圖（筆記本那邊的框要留著）
    var quiet = false                     // 重做不成馬上退回去：那一次不要再跳提示

    init(board: UUID, page: UUID, name: String, original: StashPrint, clips: Set<UUID>) {
        self.board = board
        self.page = page
        self.name = name
        self.original = original
        self.clips = clips
    }

    /// 子白板現在的樣子（開著的先存好）
    @MainActor
    func now() -> StashPrint {
        for v in NotebookView.openViews.allObjects where v.model.meta.id == board && v.window != nil && !v.isReplaced {
            v.endTextSelection()
            v.dismissShapeEditor()
            v.flushAll()
            v.model.save()
        }
        return StashPrint(Store.peekNotebook(board), ink: Store.loadDrawing(page))
    }
}

/// 背景要做的：抄圖、寫筆跡、存檔、讀回來核對
private struct StashJob: @unchecked Sendable {
    let from: UUID                        // 原本那一頁
    let board: UUID
    let page: UUID
    let strokes: [PKStroke]               // 還在原本的位置
    let move: CGAffineTransform           // 搬到子白板的哪裡
    let files: Set<String>
    let data: NotebookData

    /// 全部存好、核對過：回傳子白板現在的樣子；不對：回傳原因
    func write() -> Result<StashPrint, StashFailure> {
        let ink = PKDrawing(strokes: strokes.map { $0.moved(by: move) })
        if let why = Self.breakForTest { return .failure(StashFailure(why)) }
        let fm = FileManager.default
        Store.finishPendingSaves()                                   // 剛放上去的圖可能還在排隊存檔
        let source = Store.imagesDir(from), target = Store.imagesDir(page)
        if !files.isEmpty { Store.ensureDir(target) }
        for file in files {
            let src = source.appendingPathComponent(file), dst = target.appendingPathComponent(file)
            guard Store.exists(src) else {
                if Store.waitingImage(file) != nil { return .failure(StashFailure("有一張圖還沒存好（iPad 空間不夠？）")) }
                continue                                             // 圖檔本來就不見了：跟原本一樣是空的
            }
            do { if !Store.exists(dst) { try fm.copyItem(at: src, to: dst) } } catch {
                return .failure(StashFailure("圖抄不過去（\(error.localizedDescription)）"))
            }
        }
        if let why = BoardTiles.enable(page, drawing: ink) { return .failure(StashFailure(why)) }     // 裡面每一格都讀回來核對過筆數
        Store.finishPendingSaves()
        // 從磁碟讀回來，跟要收的比對
        guard let saved = try? Data(contentsOf: Store.notebookURL(board)), let back = try? JSONDecoder().decode(NotebookData.self, from: saved),
              let there = back.rows.first?.pages.first, there.id == page else { return .failure(StashFailure("子白板存不進去")) }
        let now = StashPrint(back, ink: Store.loadDrawing(page))
        if now.strokeCount != strokes.count { return .failure(StashFailure("子白板存好之後少了筆跡")) }
        if let lost = now.missing(StashPrint(data, ink: ink)) { return .failure(StashFailure("存好之後核對不過（\(lost)）")) }
        return .success(now)
    }

    nonisolated(unsafe) static var breakForTest: String?             // 自動測試：假裝存不進去
}

private struct StashFailure: Error {
    let why: String
    init(_ why: String) { self.why = why }
}

/// 自動測試：讓「收進去」那一步假裝失敗
enum StashTest {
    static func fail(_ why: String?) { StashJob.breakForTest = why }
    @MainActor static var steps = ""                                 // 拿掉那一下，每一步各花多久
    @MainActor static var why = ""                                   // 上一次沒有收進去的原因
    @MainActor static var commitMs: Double = 0                       // 主執行緒：從外面拿掉那一下花多久
    @MainActor static var prepareMs: Double = 0                      // 主執行緒：按確定到開始背景寫檔
    @MainActor static var totalMs: Double = 0                        // 從按確定到收好
}

extension NotebookView {
    // MARK: 子白板多大

    /// 跟使用者說好的：縮到 5% 剛好一整個畫面——15 張橫的 A4 寬、30 張高。圈的東西更大就放大到裝得下（四邊各留兩張 A4）
    static func stashBoardSize(for content: CGRect) -> CGSize {
        let g = PaperRenderer.gridUnit
        func fit(_ usual: CGFloat, _ need: CGFloat) -> CGFloat { need + 2400 <= usual ? usual : ((need + 2400) / g).rounded(.up) * g }
        return CGSize(width: fit(15 * 842, content.width), height: fit(30 * 595, content.height))
    }

    // MARK: 按下去

    /// 工具列的「收進子白板」：先問名稱（使用者：每次先問我；已經填好一個）
    func askStash(_ editor: SelectionEditorView) {
        guard isBoard, !readOnly, shapeEditor === editor, stashShield == nil, let pv = boardPV else { return }
        let pick = editor.picked
        let content = stashContent(pick, on: pv)
        guard !content.isEmpty else { return }
        TextPrompt.show(title: "收進子白板", initial: Self.stashName(content), confirm: "收進去",
                        message: "\(content.summary)會搬進一張新的白板，這裡留下名稱，點一下就打開。") { [weak self] name in
            self?.stash(pick, name: name)
        }
    }

    /// 先填好的名稱：裡面的區塊名稱、最大的那個方塊的第一行；都沒有就是「草稿」加時間
    static func stashName(_ content: StashContent) -> String {
        if let frame = content.frames.max(by: { $0.width * $0.height < $1.width * $1.height }), !frame.name.isEmpty { return frame.name }
        var best: (size: CGFloat, y: CGFloat, title: String)?
        for t in content.texts where t.sticky != true && t.jump == nil && t.url == nil {
            guard let (title, size) = Self.headline(t) else { continue }
            if let b = best, b.size > size + 0.5 || (abs(b.size - size) <= 0.5 && b.y <= t.y) { continue }
            best = (size, t.y, title.count > 16 ? String(title.prefix(16)) : title)
        }
        if let best { return best.title }
        let format = DateFormatter()
        format.dateFormat = "M-d HH:mm"
        return "草稿 " + format.string(from: Date())
    }

    /// 一個方塊的開頭那一行，和它看起來多大（標題比內文大）。記號、數學式拿掉；整行都是數學式就看下一行
    static func headline(_ t: TextBox) -> (title: String, size: CGFloat)? {
        for line in t.text.split(separator: "\n").lazy.filter({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }).prefix(4) {
            let level = line.prefix { $0 == "#" }.count
            var title = ""
            for (i, part) in line.replacingOccurrences(of: "$$", with: "$").split(separator: "$", omittingEmptySubsequences: false).enumerated() where i % 2 == 0 {
                title += part                                    // 兩個 $ 中間的是數學式
            }
            for mark in ["**", "==", "++", "`"] { title = title.replacingOccurrences(of: mark, with: "") }
            title = title.trimmingCharacters(in: CharacterSet(charactersIn: "#>-*•|:： \t"))
            guard !title.isEmpty, !title.contains("\\") else { continue }
            return (title, t.fontSize * (level == 0 ? 1 : max(1.6 - CGFloat(level) * 0.15, 1.1)))
        }
        return nil
    }

    /// 要收進去的東西：套索選到的，加上心智圖裡跟著收起來的分支、兩頭都在裡面的連線、整個在圈裡的區塊和圖釘（鎖住的不收）
    func stashContent(_ pick: StashPick, on pv: NotePageView) -> StashContent {
        var c = StashContent()
        let id = pv.page.id
        let all = pv.canvas.drawing.strokes
        c.indices = pick.strokes.filter { all.indices.contains($0) }.sorted()
        c.strokes = c.indices.map { all[$0] }
        let links = model.links(of: id)
        let picked = model.texts(of: id).filter { pick.texts.contains($0.id) }
        let boxes = pick.images.union(pick.texts).union(MindFold.hidden(texts: picked, links: links))
        c.images = model.images(of: id).filter { boxes.contains($0.id) }
        c.texts = model.texts(of: id).filter { boxes.contains($0.id) }
        c.links = links.filter { boxes.contains($0.from) && boxes.contains($0.to) }
        if let lasso = pick.lasso {
            c.frames = boardFrames.filter { f in
                let r = f.rect
                return !f.isLocked && [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.minX, y: r.maxY),
                                       CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.midX, y: r.midY)].allSatisfy { lasso.contains($0) }
            }
            c.pins = boardPins.filter { lasso.contains(CGPoint(x: $0.x, y: $0.y)) }
        }
        for s in c.strokes { c.bounds = c.bounds.union(s.renderBounds) }
        for b in c.images { c.bounds = c.bounds.union(SelectionEditorView.imageBounds(of: b)) }
        for t in c.texts {
            c.bounds = c.bounds.union(pv.linkEndRect(t.id) ?? CGRect(x: t.x, y: t.y, width: t.width, height: t.fontSize * 1.5))
        }
        for f in c.frames { c.bounds = c.bounds.union(f.rect.insetBy(dx: 0, dy: -20)) }
        for p in c.pins { c.bounds = c.bounds.union(CGRect(x: p.x - 20, y: p.y - 44, width: 40, height: 48)) }
        return c
    }

    // MARK: 收進去

    func stash(_ pick: StashPick, name: String) {
        guard isBoard, !readOnly, stashShield == nil, let library = model.library, let pv = boardPV else { return }
        let started = CFAbsoluteTimeGetCurrent()
        endTextSelection()
        var picked = stashContent(pick, on: pv)
        picked.tieInk(on: pv)                                  // 哪幾筆是誰的先記好（v12.20.0；InkTie.swift）
        let content = picked
        guard !content.isEmpty, !content.bounds.isNull else { return }

        // 這段時間（通常不到一秒）不能寫、不能動：看到的跟收進去的才會一樣
        let shield = UIView(frame: bounds)
        shield.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(shield)
        stashShield = shield
        showMessage("tray.and.arrow.down", "正在收進「\(name)」…")

        // 子白板：紙張跟外面一樣，東西放在正中間（位移是整格，格線對得上）
        let size = Self.stashBoardSize(for: content.bounds)
        let g = PaperRenderer.gridUnit
        let dx = ((size.width / 2 - content.bounds.midX) / g).rounded() * g
        let dy = ((size.height / 2 - content.bounds.midY) / g).rounded() * g
        var spec = PageSpec(width: size.width, height: size.height)
        spec.flat = true
        var page = NotePage(spec: spec, paper: pv.page.paperStyle)
        page.links = content.links
        let along = content.landmarks, newPage = page.id, main = model.meta.id
        let redirect: (inout TextBox) -> Void = { n in
            guard let j = n.jump, j.notebook == nil || j.notebook == main else { return }      // 跳到同一張白板的捷徑
            n.jump = (j.pin ?? j.frame).map(along.contains) ?? false ? PageJump(notebook: nil, page: newPage, pin: j.pin, frame: j.frame)
                                                                     : PageJump(notebook: main, page: j.page, pin: j.pin, frame: j.frame)
        }
        page.images = content.images.map { var n = $0; n.x += dx; n.y += dy; n.eachPacked(text: redirect); return n }      // 收在小標籤裡的捷徑也要改（v12.19.0）
        page.texts = content.texts.map { var n = $0; n.x += dx; n.y += dy; redirect(&n); return n }
        var data = NotebookData(rows: [PageRow(pages: [page])])
        data.board = true
        data.frames = content.frames.map { var n = $0; n.x += dx; n.y += dy; return n }
        data.pins = content.pins.map { var n = $0; n.x += dx; n.y += dy; return n }
        let groups = content.pins.compactMap(\.group)
        data.pinGroups = groups.isEmpty ? nil : (model.notebook.pinGroups ?? []).filter { groups.contains($0) }
        let move = CGAffineTransform(translationX: dx, y: dy)
        let meta = library.addBoard(filled: data, title: name, home: model.meta)
        // 第一次打開剛好看得到整坨（restoreBoardView）
        let shown = content.bounds.offsetBy(dx: dx, dy: dy)
        UserDefaults.standard.set([shown.minX, shown.minY, shown.width, shown.height].map { Double($0) }, forKey: "boardView." + meta.id.uuidString)

        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let region = content.bounds
        let clear = min(s * max(traitCollection.displayScale, 1), 2600 / max(region.width, region.height, 1))
        let from = pv.page.id
        let job = StashJob(from: from, board: meta.id, page: page.id, strokes: content.strokes, move: move, files: content.files, data: data)
        let pageID = page.id
        StashTest.prepareMs = (CFAbsoluteTimeGetCurrent() - started) * 1000
        StashTest.why = ""
        Task { @MainActor [weak self] in
            let (result, ghost) = await Task.detached(priority: .userInitiated) { () -> (Result<StashPrint, StashFailure>, UIImage?) in
                let done = job.write()
                guard case .success = done, !job.strokes.isEmpty else { return (done, nil) }
                return (done, NotebookView.renderInkOffMain(PKDrawing(strokes: job.strokes), region: region, pxPerPt: clear))
            }.value
            var why: String?
            switch result {
            case .failure(let f): why = f.why
            case .success(let print):
                if let self, await self.stillOpen() {
                    let begin = CFAbsoluteTimeGetCurrent()
                    if self.takeOut(content, into: meta, page: pageID, print: print, ghost: ghost) {
                        StashTest.commitMs = (CFAbsoluteTimeGetCurrent() - begin) * 1000
                    } else {
                        why = "這中間東西又動過了，再圈一次就好"
                    }
                } else {
                    why = "白板已經關掉了"
                }
            }
            if let why {                                             // 外面完全沒動，做到一半的子白板拿掉
                library.deleteNotebook(meta.id)
                UserDefaults.standard.removeObject(forKey: "boardView." + meta.id.uuidString)
                self?.showMessage("exclamationmark.triangle", "沒有收進去，外面的都還在：\(why)")
                StashTest.why = why
            }
            self?.stashShield?.removeFromSuperview()
            self?.stashShield = nil
            StashTest.totalMs = (CFAbsoluteTimeGetCurrent() - started) * 1000
        }
    }

    /// 子白板存好、核對過了：從外面拿掉，放上小標籤。全部是同一步，按一次上一步就回來
    private func takeOut(_ content: StashContent, into meta: NotebookMeta, page: UUID, print: StashPrint, ghost: UIImage?) -> Bool {
        guard let pv = boardPV else { return false }
        let id = pv.page.id
        var mark = CFAbsoluteTimeGetCurrent()
        StashTest.steps = ""
        func lap(_ name: String) {
            let now = CFAbsoluteTimeGetCurrent()
            StashTest.steps += "\(name) \(Int((now - mark) * 1000))、"
            mark = now
        }
        // 還是剛剛那些嗎（這段時間擋著觸控，但 Claude 連線、工具列的上一步還是可能改到）
        let all = pv.canvas.drawing.strokes
        guard zip(content.indices, content.strokes).allSatisfy({ all.indices.contains($0) && StrokeKey(all[$0]) == StrokeKey($1) }) else { return false }
        let images = model.images(of: id), texts = model.texts(of: id)
        guard content.images.allSatisfy({ b in images.contains { var n = $0; n.tie = b.tie; return n == b } }), content.texts.allSatisfy({ t in texts.contains { $0.id == t.id && $0.text == t.text && $0.x == t.x && $0.y == t.y } }),
              content.frames.allSatisfy(boardFrames.contains), content.pins.allSatisfy(boardPins.contains) else { return false }

        lap("核對")
        // 小標籤：高 1.8 格；縮得很小的時候放大一點，不然收完看不到在哪裡（最多三倍）
        let look = CardCover.tag(meta.title)
        guard let file = Store.saveImage(look, pageID: id) else { return false }
        var tag = labelBox(file: file, size: look.size, at: content.bounds, on: pv)
        tag.link = meta.id
        tag.caption = meta.title
        tag.slim = true
        let spot = CGRect(x: tag.x, y: tag.y, width: tag.width, height: tag.height)

        lap("小標籤")
        let inside = content.boxes
        let rest = linksOntoLabel(tag.id, spot, inside: inside, on: pv).links
        let pinIDs = Set(content.pins.map(\.id)), frameIDs = Set(content.frames.map(\.id)), along = content.landmarks
        let ghostView = stashGhost(content, ink: ghost, on: pv)
        lap("拍照")

        dismissShapeEditor()
        deselectLink()
        history.beginUndoGrouping()
        if !content.indices.isEmpty { pv.setDrawingRecorded(pv.canvas.drawing.removingStrokes(content.indices)) }
        lap("筆跡")
        setImagesRecorded(images.filter { !inside.contains($0.id) } + [tag], pageID: id)
        lap("圖")
        setTextsRecorded(texts.filter { !inside.contains($0.id) }.map { t in
            // 外面跳到被收走的圖釘、區塊的捷徑：改成打開子白板
            guard let j = t.jump, j.notebook == nil || j.notebook == model.meta.id,
                  (j.pin ?? j.frame).map(along.contains) ?? false else { return t }
            var n = t
            n.jump = PageJump(notebook: meta.id, page: page, pin: j.pin, frame: j.frame)
            return n
        }, pageID: id)
        lap("方塊")
        setLinksRecorded(rest, pageID: id)
        lap("連線")
        setBoardMarks(frames: boardFrames.filter { !frameIDs.contains($0.id) }, pins: boardPins.filter { !pinIDs.contains($0.id) })
        let record = StashRecord(board: meta.id, page: page, name: meta.title, original: print,
                                 clips: Set(ImageBox.everything(content.images).filter { $0.sourceNotebook != nil }.map(\.id)))
        history.registerUndo(withTarget: self) { $0.unstash(record) }
        history.endUndoGrouping()
        lap("區塊圖釘")
        ClipSync.update(removed: [], added: record.clips)            // 圖沒有刪掉，只是搬家：筆記本那邊「剪去白板」的框留著
        pv.flush()
        pv.imageViews[tag.id]?.image = look
        lap("存檔")
        shrink(ghostView, to: tag, on: pv)
        showMessage("tray.and.arrow.down", "收進「\(meta.title)」了，點一下名稱就打開")
        return true
    }

    // MARK: 上一步、重做

    /// 上一步：外面的已經照原樣放回來了。子白板沒動過就移到最近刪除，動過就留著
    private func unstash(_ r: StashRecord) {
        history.registerUndo(withTarget: self) { $0.restash(r) }
        guard let library = model.library, let meta = library.notebook(r.board), meta.deletedAt == nil else { return }
        guard meta.boardID == model.meta.id, r.now().same(as: r.original) else {
            guard !r.quiet else { return }
            let place = meta.boardID == model.meta.id ? "在首頁長按這張白板 →「白板裡的檔案」" : "在首頁"
            sayLater("tray.full", "放回來了。「\(meta.title)」裡面改過，所以留著：\(place)")
            return
        }
        Self.closeWindows(of: r.board)
        library.moveToTrash(.notebook(r.board))
        guard !r.quiet else { return }
        sayLater("tray.and.arrow.up", "放回來了，「\(meta.title)」移到最近刪除")
    }

    /// 重做：再收進去一次。子白板已經沒有、或裡面少了東西，就馬上退回來（不然外面拿掉了、裡面也沒有）
    private func restash(_ r: StashRecord) {
        history.registerUndo(withTarget: self) { $0.unstash(r) }
        var why: String?
        if model.library?.notebook(r.board) == nil {
            why = "子白板已經永久刪掉了"
        } else if !r.now().covers(r.original) {
            why = "「\(r.name)」裡面的東西後來改過，再收一次會少東西"
        }
        if why == nil, let library = model.library, library.notebook(r.board)?.deletedAt != nil {
            library.restore(.notebook(r.board))
            if library.notebook(r.board)?.deletedAt != nil { why = "子白板放不回來" }
        }
        if let why {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                r.quiet = true
                self.history.undo()
                r.quiet = false
                self.sayLater("exclamationmark.triangle", "沒有重做，外面的都還在：\(why)")
            }
            return
        }
        ClipSync.update(removed: [], added: r.clips)
        // 從最近刪除拿回來時名稱可能變了（同名的多一個 2）：小標籤跟著換
        DispatchQueue.main.async { [weak self] in
            guard let self, let meta = self.model.library?.notebook(r.board), let pv = self.boardPV,
                  self.model.images(of: pv.page.id).contains(where: { $0.isTag && $0.link == r.board && $0.caption != meta.title }) else { return }
            self.updateCards(for: meta, caption: nil)
        }
    }

    /// 上一步自己也會跳提示、捲畫面：等它做完再講
    private func sayLater(_ symbol: String, _ text: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.showMessage(symbol, text) }
    }

    /// 關掉某一張白板的浮動視窗（視窗都是最外面那張白板開的）
    static func closeWindows(of id: UUID) {
        for v in openViews.allObjects where v.window != nil && v.isBoard && !v.model.embedded { v.model.cardRequest = CardRequest.closeWindow(id) }
    }

    // MARK: 小標籤

    /// 放在那一坨中間的小標籤：高 1.8 格；縮得很小的時候放大一點，不然收完看不到在哪裡（最多三倍）
    func labelBox(file: String, size: CGSize, at r: CGRect, on pv: NotePageView) -> ImageBox {
        let s = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
        var tag = ImageBox(file: file)
        tag.height = min(max(CardCover.tagHeight, 24 / s), CardCover.tagHeight * 3)
        tag.width = tag.height * size.width / size.height
        tag.x = min(max(r.midX - tag.width / 2, 0), max(pv.page.spec.width - tag.width, 0))
        tag.y = min(max(r.midY - tag.height / 2, 0), max(pv.page.spec.height - tag.height, 0))
        return tag
    }

    /// 一頭在裡面、一頭在外面的連線：改接到小標籤。外面那一頭不動；同一個方塊接進來好幾條的併成一條。
    /// crossing：改接的那幾條原本的樣子
    func linksOntoLabel(_ tag: UUID, _ spot: CGRect, inside: Set<UUID>, on pv: NotePageView) -> (links: [BoxLink], crossing: [BoxLink]) {
        var rest: [BoxLink] = [], crossing: [BoxLink] = []
        var joined: [String: Int] = [:]
        for l in model.links(of: pv.page.id) {
            let a = inside.contains(l.from), b = inside.contains(l.to)
            if a && b { continue }
            guard a || b else { rest.append(l); continue }
            let other = a ? l.to : l.from
            guard let r = pv.linkEndRect(other) else { continue }
            crossing.append(l)
            let key = (a ? "出" : "進") + other.uuidString
            if let i = joined[key] {
                if rest[i].label == nil { rest[i].label = l.label }
                if rest[i].trunkLabel == nil { rest[i].trunkLabel = l.trunkLabel }
                continue
            }
            var n = l
            let side = BoxLinkPath.facingSides(spot, r).0
            if a { n.from = tag; n.fromSide = side } else { n.to = tag; n.toSide = side }
            joined[key] = rest.count
            rest.append(n)
        }
        return (rest, crossing)
    }

    func openTag(_ box: ImageBox) {
        if box.pack != nil { return peek(box.id) }               // 收起來的（v12.19.0）：原地看
        guard let link = box.link else { return }
        flushAll()
        model.openCard(link)
    }

    /// 改名：子白板真的改名，每一張白板上連到它的小標籤一起換
    func renameTag(_ meta: NotebookMeta, to name: String) {
        guard let library = model.library, !name.isEmpty else { return }
        endImageSelection()
        if library.notebook(meta.id)?.title != name { library.renameNotebook(meta.id, to: name) }
        guard let now = library.notebook(meta.id) else { return }
        for v in Self.openViews.allObjects where v.window != nil && v.isBoard && !v.isReplaced { v.updateCards(for: now, caption: nil) }
    }

    /// 照現在的名稱重畫：左邊、高度不動，寬度跟著字。圖存成新的檔（按上一步回到以前的樣子時，圖才不會被拉長）
    func redrawTag(_ card: UUID, meta: NotebookMeta) {
        guard let pv = boardPV else { return }
        var images = model.images(of: pv.page.id)
        guard let i = images.firstIndex(where: { $0.id == card }) else { return }
        let look = CardCover.tag(meta.title)
        guard let file = Store.saveImage(look, pageID: pv.page.id) else { return }
        images[i].file = file
        images[i].caption = meta.title
        images[i].width = images[i].height * look.size.width / look.size.height
        model.setImages(images, pageID: pv.page.id)
        pv.syncImages(images)
        pv.imageViews[card]?.image = look
        pv.layoutLinks()
    }

    /// 這張圖被收進哪一張子白板（筆記本「剪去白板」的框 → 白板上找不到時）
    func stashedPlace(of image: UUID) -> (board: UUID, page: UUID, rect: CGRect)? {
        guard let pv = boardPV else { return nil }
        for tag in model.images(of: pv.page.id) where tag.isTag {
            guard let link = tag.link, let page = Store.peekNotebook(link).rows.first?.pages.first,
                  let b = page.images?.first(where: { $0.id == image }) else { continue }
            return (link, page.id, CGRect(x: b.x, y: b.y, width: b.width, height: b.height))
        }
        return nil
    }

    // MARK: 縮進小標籤的動畫

    /// 那一坨現在的樣子，蓋在原本的位置上面（底下真的那些已經拿掉了）
    func stashGhost(_ content: StashContent, ink: UIImage?, on pv: NotePageView) -> UIView {
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let r = content.bounds
        let box = UIView(frame: pv.convert(CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s), to: self))
        box.isUserInteractionEnabled = false
        let origin = CGPoint(x: r.minX * s, y: r.minY * s)
        let screen = pv.convert(bounds, from: self)
        var count = 0
        // 一個東西拍一次：東西很多時最多拍 0.1 秒，剩下的直接不見（只有動畫少幾個，內容不受影響）
        let began = CFAbsoluteTimeGetCurrent()
        /// 把 source 的 part 那一塊的照片放在原本的位置
        func add(_ v: UIView?, part: CGRect, of source: UIView) {
            guard let v, count < 120 else { return }
            count += 1
            let c = source.convert(CGPoint(x: part.midX, y: part.midY), to: pv)
            v.bounds = CGRect(origin: .zero, size: part.size)
            v.center = CGPoint(x: c.x - origin.x, y: c.y - origin.y)
            v.transform = source.transform
            box.addSubview(v)
        }
        func shoot(_ v: UIView?, _ part: CGRect? = nil) {
            guard let v, v.frame.intersects(screen), !v.isHidden,
                  StashTest.slow > 1 || CFAbsoluteTimeGetCurrent() - began < 0.1 else { return }
            let part = part ?? v.bounds
            add(v.resizableSnapshotView(from: part, afterScreenUpdates: false, withCapInsets: .zero), part: part, of: v)
        }
        for f in content.frames { shoot(pv.frameBodies[f.id]) }
        for b in content.images {
            guard let v = pv.imageViews[b.id], v.frame.intersects(screen), !v.isHidden, let image = v.image else { continue }
            add(UIImageView(image: image), part: v.bounds, of: v)
        }
        if let ink {
            let v = UIImageView(image: ink)
            v.frame = box.bounds
            box.addSubview(v)
        }
        for t in content.texts {
            guard let v = pv.textViews[t.id] else { continue }
            shoot(v, v.bounds.union(v.frameRect).insetBy(dx: -2, dy: -2))        // 框畫在方塊外面一點
        }
        for f in content.frames { shoot(pv.frameTitles[f.id]) }
        for p in content.pins { shoot(pv.pinViews[p.id]) }
        insertSubview(box, aboveSubview: outer)
        return box
    }

    /// 整坨縮進小標籤，標籤接著浮出來
    func shrink(_ ghost: UIView, to tag: ImageBox, on pv: NotePageView) {
        guard let label = pv.imageViews[tag.id] else { ghost.removeFromSuperview(); return }
        let target = label.convert(label.bounds, to: self)
        let k = max(min(target.width / max(ghost.bounds.width, 1), target.height / max(ghost.bounds.height, 1)), 0.02)
        let to = CGAffineTransform(translationX: target.midX - ghost.center.x, y: target.midY - ghost.center.y).scaledBy(x: k, y: k)
        let slow = StashTest.slow
        label.alpha = 0
        // 畫布換掉筆跡要一兩格才畫好：先蓋著一下再動，才不會看到兩份
        UIView.animate(withDuration: 0.42 * slow, delay: 0.06 * slow, options: [.curveEaseInOut]) { ghost.transform = to }
        UIView.animate(withDuration: 0.16 * slow, delay: 0.32 * slow, options: [.curveEaseIn]) { ghost.alpha = 0 } completion: { _ in ghost.removeFromSuperview() }
        UIView.animate(withDuration: 0.2 * slow, delay: 0.3 * slow, options: [.curveEaseOut]) { label.alpha = 1 }
    }
}

extension StashTest {
    @MainActor static var slow: Double = 1                           // 自動測試：動畫放慢幾倍，拍中間幾格
}

extension BoxLink {
    /// 兩頭都有新的編號（複製、貼上）：多一條接著新的那一份
    func between(_ fresh: [UUID: UUID]) -> BoxLink? {
        guard let a = fresh[from], let b = fresh[to] else { return nil }
        var n = self
        n.id = UUID()
        n.from = a
        n.to = b
        return n
    }
}
