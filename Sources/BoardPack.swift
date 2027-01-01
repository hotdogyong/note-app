import PencilKit
import UIKit

// BoardPack.swift（v12.19.0，使用者：三個文字方塊放在白板太冗長、但偶爾會看，開一張子白板又太大；圈起來變成一個收起來的東西）
// （筆記 App 的一部分；版本號與檔案清單在 ContentView.swift 開頭）
//
// 套索圈起來 → 工具列最後一顆 →「收起來」→ 問名稱 → 原位只剩一個小標籤（ImageBox.pack）。
//   點一下：在旁邊浮出來看（PackPeek），大小剛好包住內容，不會推開別的東西；點旁邊就收回去。
//   攤回白板：照原本的排法放回來；小標籤搬到哪裡，東西就跟到哪裡。
// 內容直接記在小標籤裡，跟白板存在同一個檔：不會多一張白板；沒打開看的時候只畫小標籤那一張圖。
// 要一直寫、會長大的用「收進子白板」（BoardStash.swift）。

/// 收在小標籤裡的東西，都是原本那張白板的座標
struct BoardPack: Codable, Hashable, Sendable {
    var id = UUID()
    var rect: CGRect                      // 收之前佔的範圍
    var spot: CGPoint                     // 剛收好的時候小標籤的中心：攤回時差多少，東西就平移多少
    var drawing: Data? = nil              // PKDrawing 的資料
    var images: [ImageBox] = []
    var texts: [TextBox] = []
    var links: [BoxLink] = []             // 兩頭都在裡面的連線
    var outer: [BoxLink] = []             // 一頭在外面的連線原本的樣子（收著的時候改接在小標籤上）
    var frames: [BoardFrame] = []
    var pins: [BoardPin] = []
    var label: PackLabel? = nil           // 只有檔案裡才有（v12.20.1；PackPicture.swift）：舊版看到攤開的圖，小標籤的樣子記在這裡

    /// 全部的編號
    var ids: Set<UUID> {
        Set(images.map(\.id)).union(texts.map(\.id)).union(frames.map(\.id)).union(pins.map(\.id))
    }

    /// 裡面打字的內容，由上到下
    var words: String {
        texts.sorted { abs($0.y - $1.y) > 8 ? $0.y < $1.y : $0.x < $1.x }.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// 編號全部換新：拷貝出來的那一份攤開時，不可以跟原本那一份同一個編號
    func renumbered() -> BoardPack {
        var new: [UUID: UUID] = [:], groups: [UUID: UUID] = [:]
        for old in ids { new[old] = UUID() }
        for g in Set(images.compactMap(\.groupID)) { groups[g] = UUID() }
        var p = self
        p.id = UUID()
        for i in p.images.indices {
            p.images[i].id = new[images[i].id] ?? UUID()
            p.images[i].groupID = images[i].groupID.flatMap { groups[$0] }
        }
        for i in p.texts.indices {
            p.texts[i].id = new[texts[i].id] ?? UUID()
            if let pin = texts[i].jump?.pin, let n = new[pin] { p.texts[i].jump?.pin = n }
            if let frame = texts[i].jump?.frame, let n = new[frame] { p.texts[i].jump?.frame = n }
        }
        p.links = links.compactMap { $0.between(new) }
        p.outer = []                                      // 外面那一頭是接原本那一份的
        for i in p.frames.indices { p.frames[i].id = new[frames[i].id] ?? UUID() }
        for i in p.pins.indices { p.pins[i].id = new[pins[i].id] ?? UUID() }
        return p
    }
}

extension ImageBox {
    /// 只有名稱的小標籤：子白板的、收起來的。點一下就打開，不當成圖片（不接起來、不縮成小圖、不認字）
    var isLabel: Bool { isTag || pack != nil }
    /// 一般的圖：不是卡片、影片、HTML、小標籤
    var isPlain: Bool { link == nil && url == nil && pack == nil }

    /// 連同收在小標籤裡的（一層一層都算）：找圖檔、找編號用
    static func everything(_ images: [ImageBox]) -> [ImageBox] {
        images.flatMap { b -> [ImageBox] in
            guard let p = b.pack else { return [b] }
            return [b] + everything(p.images) + p.frames.flatMap { everything($0.stash?.images ?? []) }
        }
    }

    /// 改收在小標籤裡的每一個方塊、每一張圖（換編號的時候用）
    mutating func eachPacked(text: (inout TextBox) -> Void, image: (inout ImageBox) -> Void = { _ in }) {
        guard var p = pack else { return }
        for i in p.texts.indices { text(&p.texts[i]) }
        for i in p.images.indices {
            image(&p.images[i])
            p.images[i].eachPacked(text: text, image: image)
        }
        pack = p
    }
}

extension NotebookView {
    // MARK: 收起來

    /// 工具列的「收起來」：先問名稱（已經填好一個；剛攤開的那一坨填原本的名稱）
    func askPack(_ editor: SelectionEditorView) {
        guard isBoard, !readOnly, shapeEditor === editor, stashShield == nil, let pv = boardPV else { return }
        let pick = editor.picked
        let content = stashContent(pick, on: pv)
        guard !content.isEmpty else { return }
        let ids = content.boxes
        let known = Self.packNames.last { !$0.ids.isDisjoint(with: ids) }?.name
        TextPrompt.show(title: "收起來", initial: known ?? Self.stashName(content), confirm: "收起來",
                        message: "\(content.summary)會縮成一個名稱，點一下就在原地看。") { [weak self] name in
            self?.pack(pick, name: name)
        }
    }

    /// 攤開過的那幾坨叫什麼：看完再收起來的時候不用重打
    static var packNames: [(ids: Set<UUID>, name: String)] = []

    @discardableResult
    func pack(_ pick: StashPick, name: String) -> Bool {
        guard isBoard, !readOnly, stashShield == nil, let pv = boardPV else { return false }
        closePeek(animated: false)
        endTextSelection()
        var picked = stashContent(pick, on: pv)
        picked.tieInk(on: pv)                             // 哪幾筆是誰的先記好（v12.20.0；InkTie.swift）
        let content = picked
        guard !content.isEmpty, !content.bounds.isNull else { return false }
        func refuse(_ why: String) -> Bool {
            showMessage("exclamationmark.triangle", "沒有收起來，外面的都還在：\(why)")
            return false
        }
        // 筆跡先變成資料、讀回來數過，才從外面拿掉
        var ink: Data?
        if !content.strokes.isEmpty {
            let data = PKDrawing(strokes: content.strokes).dataRepresentation()
            guard (try? PKDrawing(data: data))?.strokes.count == content.strokes.count else { return refuse("筆跡存不起來") }
            // 每次存白板都會連它一起寫：太多的另外開一張比較好
            guard data.count < 3_000_000 else { return refuse("筆跡太多了，請用「收進子白板」") }
            ink = data
        }
        let id = pv.page.id
        let images = model.images(of: id), texts = model.texts(of: id)
        let look = CardCover.tag(name, folded: true)
        guard let file = Store.saveImage(look, pageID: id) else { return refuse("小標籤存不進去，iPad 的空間可能不夠") }
        var tag = labelBox(file: file, size: look.size, at: content.bounds, on: pv)
        tag.caption = name
        let spot = CGRect(x: tag.x, y: tag.y, width: tag.width, height: tag.height)
        let inside = content.boxes
        let (rest, crossing) = linksOntoLabel(tag.id, spot, inside: inside, on: pv)
        tag.pack = BoardPack(rect: content.bounds, spot: CGPoint(x: spot.midX, y: spot.midY), drawing: ink, images: content.images,
                             texts: content.texts, links: content.links, outer: crossing, frames: content.frames, pins: content.pins)
        let ghostInk = content.strokes.isEmpty ? nil : packGhost(content, on: pv)
        let ghost = stashGhost(content, ink: ghostInk, on: pv)

        dismissShapeEditor()
        deselectLink()
        // 小標籤（連同裡面的東西）先寫進檔案，筆跡才從外面拿掉：中間 App 被關掉，最多是多一份、不會少（NotebookModel.setImages）
        history.beginUndoGrouping()
        setImagesRecorded(images.filter { !inside.contains($0.id) } + [tag], pageID: id)
        setTextsRecorded(texts.filter { !inside.contains($0.id) }, pageID: id)
        setLinksRecorded(rest, pageID: id)
        let frameIDs = Set(content.frames.map(\.id)), pinIDs = Set(content.pins.map(\.id))
        setBoardMarks(frames: boardFrames.filter { !frameIDs.contains($0.id) }, pins: boardPins.filter { !pinIDs.contains($0.id) })
        if !content.indices.isEmpty { pv.setDrawingRecorded(pv.canvas.drawing.removingStrokes(content.indices)) }
        history.endUndoGrouping()
        pv.flush()
        pv.imageViews[tag.id]?.image = look
        shrink(ghost, to: tag, on: pv)
        showMessage("tray.and.arrow.down", "收起來了，點一下「\(name)」就看得到")
        return true
    }

    /// 縮進去的動畫用的筆跡圖（只拍畫面上看得到的清楚度）
    private func packGhost(_ content: StashContent, on pv: NotePageView) -> UIImage? {
        let s = pv.bounds.width / max(pv.page.spec.width, 1), r = content.bounds
        guard content.strokes.count < 1500 else { return nil }        // 很多筆：動畫少了筆跡，但不要停住
        return Self.renderInkOffMain(PKDrawing(strokes: content.strokes), region: r,
                                     pxPerPt: min(s * max(traitCollection.displayScale, 1), 1600 / max(r.width, r.height, 1)))
    }

    // MARK: 攤回白板

    /// 照原本的排法放回來，選起來（那裡已經寫了別的東西的話，直接拖開）
    func unpack(_ tagID: UUID) {
        guard isBoard, !readOnly, let pv = boardPV else { return }
        let id = pv.page.id
        endImageSelection()
        guard let tag = model.images(of: id).first(where: { $0.id == tagID }), var pack = tag.pack else { return }
        if tag.isLocked {
            showMessage("lock.fill", "這個小標籤固定住了，先解開才能攤回來")
            return
        }
        var strokes: [PKStroke] = []
        if let data = pack.drawing {
            guard let saved = try? PKDrawing(data: data) else {       // 讀不出來不可以當成沒有
                showMessage("exclamationmark.triangle", "裡面的筆跡讀不出來，先不攤開（東西還收在小標籤裡）")
                return
            }
            strokes = saved.strokes
        }
        closePeek(animated: false)
        let images = model.images(of: id), texts = model.texts(of: id), links = model.links(of: id)
        let taken = Set(images.map(\.id)).union(texts.map(\.id)).union(boardFrames.map(\.id)).union(boardPins.map(\.id))
        if !taken.isDisjoint(with: pack.ids) {                                   // 拷貝出來的那一份
            pack = pack.renumbered()
            let old = strokes
            strokes = old.map(\.reseeded)
            for i in pack.texts.indices { pack.texts[i].tie = Self.retied(pack.texts[i].tie, from: old, to: strokes) }
            for i in pack.images.indices { pack.images[i].tie = Self.retied(pack.images[i].tie, from: old, to: strokes) }
        }
        // 圖檔在貼上的時候就抄過來了；位移照小標籤搬了多遠
        let w = pv.page.spec.width, h = pv.page.spec.height
        var dx = tag.x + tag.width / 2 - pack.spot.x, dy = tag.y + tag.height / 2 - pack.spot.y
        if abs(dx) < 0.01, abs(dy) < 0.01 { (dx, dy) = (0, 0) }                  // 沒搬過：一點都不差
        if dx != 0 || dy != 0 {                                                  // 搬到邊邊：整坨留在白板裡
            dx = min(max(dx, -pack.rect.minX), max(w - pack.rect.maxX, -pack.rect.minX))
            dy = min(max(dy, -pack.rect.minY), max(h - pack.rect.maxY, -pack.rect.minY))
        }
        let backImages = pack.images.map { var n = $0; n.x += dx; n.y += dy; n.again(); return n }
        let backTexts = pack.texts.map { var n = $0; n.x += dx; n.y += dy; n.again(); return n }
        let backFrames = pack.frames.map { var n = $0; n.x += dx; n.y += dy; return n }
        let backPins = pack.pins.map { var n = $0; n.x += dx; n.y += dy; return n }

        // 連線：接在小標籤上的拿掉，原本的接回去；收著的時候才接上小標籤的，改接到最大的那一塊
        let outside = Set(images.map(\.id)).union(texts.map(\.id)).subtracting([tagID])
        let mine = Set(pack.images.map(\.id)).union(pack.texts.map(\.id))
        var back = links.filter { $0.from != tagID && $0.to != tagID }
        let onTag = links.filter { $0.from == tagID || $0.to == tagID }
        func other(_ l: BoxLink, _ me: Set<UUID>) -> String { me.contains(l.from) ? "出" + l.to.uuidString : "進" + l.from.uuidString }
        let still = Set(onTag.map { other($0, [tagID]) })                        // 收著的時候刪掉的，不要又跑回來
        let returning = pack.outer.filter { l in
            outside.contains(mine.contains(l.from) ? l.to : l.from) && still.contains(other(l, mine))
        }
        back += pack.links + returning
        let came = Set(returning.map { other($0, mine) })
        let biggest = pack.texts.max { $0.text.count < $1.text.count }?.id ?? pack.images.max { $0.width * $0.height < $1.width * $1.height }?.id
        for l in onTag where !came.contains(other(l, [tagID])) {
            guard let to = biggest else { continue }
            var n = l
            if l.from == tagID { n.from = to } else { n.to = to }
            back.append(n)
        }

        deselectLink()
        dismissShapeEditor()
        history.beginUndoGrouping()
        // 筆跡先放回來、排進存檔，小標籤才拿掉
        let count = pv.canvas.drawing.strokes.count
        if !strokes.isEmpty {
            let move = CGAffineTransform(translationX: dx, y: dy)
            pv.setDrawingRecorded(pv.canvas.drawing.addingStrokes(dx == 0 && dy == 0 ? strokes : strokes.map { $0.moved(by: move) }))
            pv.flush()
        }
        setImagesRecorded(images.filter { $0.id != tagID } + backImages, pageID: id)
        setTextsRecorded(texts + backTexts, pageID: id)
        setLinksRecorded(back, pageID: id)
        setBoardMarks(frames: boardFrames + backFrames, pins: boardPins + backPins)
        history.endUndoGrouping()
        Self.packNames.removeAll { !$0.ids.isDisjoint(with: mine) }
        Self.packNames.append((mine, tag.caption ?? ""))
        if Self.packNames.count > 40 { Self.packNames.removeFirst() }

        let picked = backTexts.compactMap { t -> SelectionEditorView.PickedText? in
            guard !t.isLocked, let r = pv.linkEndRect(t.id) else { return nil }
            return SelectionEditorView.PickedText(box: t, rect: r)
        }
        let loose = backImages.filter { !$0.isLocked }
        let now = pv.canvas.drawing.strokes.count
        showMessage("tray.and.arrow.up", "攤回來了：拖一下就能移開，點旁邊結束")
        guard now > count || !loose.isEmpty || !picked.isEmpty else { return }
        showSelection(on: pv, indices: Array(count ..< now), images: loose, texts: picked)
    }

    // MARK: 小標籤

    /// 改名：重畫小標籤，寬度跟著字；可以上一步
    func renamePack(_ tagID: UUID, to name: String) {
        guard let pv = boardPV, !name.isEmpty else { return }
        endImageSelection()
        closePeek(animated: false)
        let id = pv.page.id
        var images = model.images(of: id)
        guard let i = images.firstIndex(where: { $0.id == tagID }), images[i].pack != nil, images[i].caption != name else { return }
        let look = CardCover.tag(name, folded: true)
        guard let file = Store.saveImage(look, pageID: id) else { return }
        images[i].file = file
        images[i].caption = name
        images[i].width = images[i].height * look.size.width / look.size.height
        setImagesRecorded(images, pageID: id)
        pv.imageViews[tagID]?.image = look
        pv.layoutLinks()
    }

    /// 這個圖釘、區塊、圖收在哪一個小標籤裡
    func packHolding(_ item: UUID) -> ImageBox? {
        guard let pv = boardPV else { return nil }
        return model.images(of: pv.page.id).first { b in
            guard let p = b.pack else { return false }
            return p.ids.contains(item)
        }
    }

    /// 跳到收起來的東西：小標籤放到畫面中間、打開來看
    func showPacked(_ tag: ImageBox) {
        rememberPlace(before: nil)
        boardShow(center: CGPoint(x: tag.x + tag.width / 2, y: tag.y + tag.height / 2), zoom: zoom)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.peek(tag.id) }
    }

    /// 貼上的小標籤：裡面用到的圖檔也抄一份到這張白板
    static func copyPackFiles(_ box: ImageBox, from source: UUID?, to page: UUID) {
        guard box.pack != nil, let source, source != page else { return }
        let from = Store.imagesDir(source), to = Store.imagesDir(page)
        Store.finishPendingSaves()                                    // 剛放上去的圖可能還在排隊存檔
        Store.ensureDir(to)
        for file in ImageBox.files([box]) where file != box.file {
            let a = from.appendingPathComponent(file), b = to.appendingPathComponent(file)
            guard Store.exists(a), !Store.exists(b) else { continue }
            do { try FileManager.default.copyItem(at: a, to: b) } catch { Store.reportWriteFailure(error) }
        }
    }

    // MARK: 原地看

    func peek(_ tagID: UUID) {
        guard isBoard, let pv = boardPV, let tag = model.images(of: pv.page.id).first(where: { $0.id == tagID }),
              let pack = tag.pack, let label = pv.imageViews[tagID] else { return }
        closePeek(animated: false)
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let view = PackPeek(tag: tag, pack: pack, page: pv.page, host: self,
                            from: label.convert(label.bounds, to: self), perPoint: s / max(zoom, 0.0001))
        addSubview(view)
        packPeek = view
        view.open()
    }

    func closePeek(animated: Bool = true) {
        guard let view = packPeek else { return }
        packPeek = nil
        view.close(animated: animated)
    }
}

/// 收起來的東西打開看的時候怎麼排：固定高度、在裡面滑的長方塊整個攤開，下面的東西跟著往下移
struct PackLayout {
    var texts: [TextBox]
    var images: [ImageBox]
    var frames: [BoardFrame]
    var pins: [BoardPin]
    var area: CGRect
    let grown: PackGrown

    @MainActor init(_ pack: BoardPack, page: NotePage) {
        texts = pack.texts
        images = pack.images
        frames = pack.frames
        pins = pack.pins
        var tall: [(rect: CGRect, more: CGFloat)] = []
        for i in texts.indices where texts[i].viewHeight != nil {
            var full = texts[i]
            full.airy = texts[i].isAiry                       // 攤開也用在裡面滑的時候那種寬鬆的排版
            full.viewHeight = nil
            full.viewOver = nil
            let now = PageRenderer.textFrameRect(texts[i], page: page), all = PageRenderer.textFrameRect(full, page: page)
            texts[i] = full
            if all.height > now.height + 1 { tall.append((now, all.height - now.height)) }
        }
        var g = PackGrown()
        for t in tall.sorted(by: { $0.rect.minY < $1.rect.minY }) { g.list.append((t.rect, g.push(t.rect) + t.more)) }
        grown = g
        var r = pack.rect
        if !g.list.isEmpty {
            for i in images.indices { images[i].y += g.push(SelectionEditorView.imageBounds(of: images[i])) }
            for i in texts.indices { texts[i].y += g.push(PageRenderer.textFrameRect(texts[i], page: page)) }
            for i in pins.indices { pins[i].y += g.push(CGRect(x: pins[i].x - 8, y: pins[i].y - 8, width: 16, height: 16)) }
            for i in frames.indices {
                let old = frames[i].rect, top = g.push(old)
                let deepest = g.list.filter { old.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }.map(\.push).max() ?? top
                frames[i].y += top
                frames[i].height += max(deepest - top, 0)
            }
            r.size.height += g.list.map(\.push).max() ?? 0
        }
        for t in texts where !t.text.isEmpty { r = r.union(PageRenderer.textFrameRect(t, page: page)) }
        area = r.insetBy(dx: -PackPeek.edge, dy: -PackPeek.edge)
    }
}

/// 攤開的長方塊原本在哪裡、它下面的東西要往下移多少
struct PackGrown: Sendable {
    var list: [(rect: CGRect, push: CGFloat)] = []

    /// 原本在 r 的東西要往下移多少：上面、左右有重疊到的方塊長高了多少
    func push(_ r: CGRect) -> CGFloat {
        list.filter { $0.rect.maxY <= r.minY + 6 && $0.rect.minX < r.maxX && $0.rect.maxX > r.minX }.map(\.push).max() ?? 0
    }

    func moved(_ drawing: PKDrawing) -> PKDrawing {
        guard !list.isEmpty else { return drawing }
        return PKDrawing(strokes: drawing.strokes.map { s in
            let d = push(s.renderBounds)
            return d == 0 ? s : s.moved(by: CGAffineTransform(translationX: 0, y: d))
        })
    }
}

/// 小標籤旁邊浮出來的那一塊：上面一條名稱和按鈕，下面是內容（只能看；兩指放大、太長可以滑）。點旁邊就收回去
final class PackPeek: UIView, UIScrollViewDelegate {
    let tagID: UUID
    private let pack: BoardPack
    private let page: NotePage
    private weak var host: NotebookView?
    private let from: CGRect                         // 小標籤在畫面上的位置：從這裡長出來、縮回這裡
    private let usual: CGFloat                       // 白板 100% 的時候，頁面上一點是畫面上幾點
    private let shadow = UIView()
    let panel = UIView()
    let scroll = UIScrollView()
    private let bar = UIView(), name = UILabel()
    private var buttons: [UIButton] = []             // 由右到左
    private let sheet = UIView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var layout: PackLayout
    private var k: CGFloat = 1                       // 頁面上一點畫成幾點
    private(set) var isReady = false                 // 內容畫好了（自動測試看）
    private(set) var isTypeset = true                // 數學式、Markdown 都排好了；沒排好的（逾時）不留著，下次打開再排
    private var work: Task<Void, Never>?
    static let head: CGFloat = 44
    static let edge: CGFloat = 16                    // 內容四邊留白
    static let tint = UIColor(red: 1, green: 0.76, blue: 0.36, alpha: 1)

    init(tag: ImageBox, pack: BoardPack, page: NotePage, host: NotebookView, from: CGRect, perPoint: CGFloat) {
        tagID = tag.id
        self.pack = pack
        self.page = page
        self.host = host
        self.from = from
        usual = min(max(perPoint, 0.8), 1.5)
        layout = PackLayout(pack, page: page)
        super.init(frame: host.bounds)
        autoresizingMask = [.flexibleWidth, .flexibleHeight]

        shadow.backgroundColor = UIColor(white: 0.16, alpha: 1)
        shadow.layer.cornerRadius = 14
        shadow.layer.shadowColor = UIColor.black.cgColor
        shadow.layer.shadowOpacity = 0.45
        shadow.layer.shadowRadius = 18
        shadow.layer.shadowOffset = CGSize(width: 0, height: 6)
        addSubview(shadow)
        panel.backgroundColor = PaperRenderer.plate(1, paper: page.paperStyle)
        panel.layer.cornerRadius = 14
        panel.layer.borderWidth = 1.5
        panel.layer.borderColor = Self.tint.cgColor
        panel.clipsToBounds = true
        shadow.addSubview(panel)

        bar.backgroundColor = UIColor(white: 0.16, alpha: 1)
        panel.addSubview(bar)
        addButton("xmark", nil, "收回去") { [weak self] in self?.host?.closePeek() }
        if !host.readOnly {
            addButton("rectangle.expand.vertical", "攤回白板", "攤回白板") { [weak self] in
                guard let self else { return }
                self.host?.unpack(self.tagID)
            }
        }
        name.text = tag.caption
        name.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
        name.textColor = .white
        bar.addSubview(name)

        scroll.delegate = self
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 3
        scroll.contentInsetAdjustmentBehavior = .never
        panel.addSubview(scroll)
        scroll.addSubview(sheet)
        spinner.color = page.isDarkBackground ? .white : .darkGray
        spinner.hidesWhenStopped = true
        panel.addSubview(spinner)
        place()
        draw()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { work?.cancel() }

    private func addButton(_ symbol: String, _ title: String?, _ label: String, _ action: @escaping () -> Void) {
        var c = UIButton.Configuration.plain()
        c.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        c.imagePadding = 5
        c.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10)
        if let title {
            c.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 15, weight: .semibold)]))
        }
        c.baseForegroundColor = title == nil ? .white : Self.tint
        let b = UIButton(configuration: c)
        b.accessibilityLabel = label
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        bar.addSubview(b)
        buttons.append(b)
    }

    /// 多大、放在哪裡
    private func place() {
        guard let host else { return }
        let area = layout.area
        // 平常照 100% 的大小；放不下就縮小一點，再放不下就用滑的
        let top = host.topReserved + 10, bottom = max(host.safeAreaInsets.bottom, 12) + 8
        let wide = min(bounds.width - 32, 980), tall = min(bounds.height - top - bottom, bounds.height * 0.82)
        k = max(min(usual, wide / area.width, max((tall - Self.head) / area.height, usual * 0.6)), usual * 0.45)
        let content = CGSize(width: area.width * k, height: area.height * k)
        let size = CGSize(width: min(max(content.width, 236), wide), height: min(content.height + Self.head, tall))

        // 放在小標籤下面；下面不夠就上面；都不夠就挑比較大的那一邊、蓋過去一點
        let below = bounds.height - bottom - from.maxY - 8, above = from.minY - 8 - top
        var y = size.height <= below || below >= above ? from.maxY + 8 : from.minY - 8 - size.height
        y = min(max(y, top), max(bounds.height - bottom - size.height, top))
        var r = CGRect(x: min(max(from.midX - size.width / 2, 16), max(bounds.width - 16 - size.width, 16)), y: y, width: size.width, height: size.height)
        let clear = host.clearOfPens(r)
        if clear.minX >= 8, clear.maxX <= bounds.width - 8, clear.minY >= top, clear.maxY <= bounds.height - 8 { r = clear }
        r = r.integral

        shadow.bounds = CGRect(origin: .zero, size: r.size)
        shadow.center = CGPoint(x: r.midX, y: r.midY)
        shadow.layer.shadowPath = UIBezierPath(roundedRect: shadow.bounds, cornerRadius: 14).cgPath
        panel.frame = shadow.bounds
        bar.frame = CGRect(x: 0, y: 0, width: r.width, height: Self.head)
        var right = r.width - 2
        for b in buttons {
            let w = max(ceil(b.sizeThatFits(CGSize(width: 200, height: Self.head)).width), 44)
            b.frame = CGRect(x: right - w, y: 0, width: w, height: Self.head)
            right -= w
        }
        name.frame = CGRect(x: 14, y: 0, width: max(right - 18, 0), height: Self.head)
        scroll.zoomScale = 1
        scroll.frame = CGRect(x: 0, y: Self.head, width: r.width, height: r.height - Self.head)
        scroll.alwaysBounceVertical = content.height > scroll.bounds.height + 1
        sheet.frame = CGRect(origin: .zero, size: content)
        scroll.contentSize = content
        center()
        spinner.center = CGPoint(x: scroll.frame.midX, y: scroll.frame.midY)
    }

    /// 內容比框窄（只有幾個字）：放在中間
    private func center() {
        let dx = max((scroll.bounds.width - scroll.contentSize.width) / 2, 0), dy = max((scroll.bounds.height - scroll.contentSize.height) / 2, 0)
        scroll.contentInset = UIEdgeInsets(top: dy, left: dx, bottom: dy, right: dx)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { sheet }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { center() }

    // MARK: 畫內容

    /// 畫好的留幾份：同一個再打開就不用等
    private static let made: NSCache<NSString, NSArray> = {
        let c = NSCache<NSString, NSArray>()
        c.totalCostLimit = 80 * 1_048_576
        return c
    }()

    /// 一點畫幾個像素：放大看也清楚；很大的不要吃掉太多記憶體
    private var pixels: CGFloat {
        let area = layout.area
        return min(k * max(traitCollection.displayScale, 2) * 1.5, sqrt(12_000_000 / (area.width * area.height)), 8000 / area.width)
    }

    /// 很長的切成幾段：一張圖太高，顯示卡放不下
    private func parts(_ px: CGFloat) -> [CGRect] {
        let area = layout.area, step = min(4000 / px, area.height)
        var out: [CGRect] = []
        var y = area.minY
        while y < area.maxY - 0.5 {
            out.append(CGRect(x: area.minX, y: y, width: area.width, height: min(step, area.maxY - y)))
            y += step
        }
        return out
    }

    private func key(_ px: CGFloat) -> NSString {
        "\(pack.id)-\(Int(px * 100))-\(Int(layout.area.height))-\(page.paperStyle.color)" as NSString
    }

    private func show(_ images: [UIImage], _ parts: [CGRect]) {
        for (r, image) in zip(parts, images) {
            let v = UIImageView(image: image)
            v.frame = CGRect(x: 0, y: (r.minY - layout.area.minY) * k, width: r.width * k, height: r.height * k)
            sheet.addSubview(v)
        }
        spinner.stopAnimating()
        isReady = true
    }

    /// 用匯出的那一套畫（字、數學式、連線、區塊都一樣）
    private func draw() {
        let px = pixels
        if let have = Self.made.object(forKey: key(px)) as? [UIImage] { return show(have, parts(px)) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            if let self, !self.isReady { self.spinner.startAnimating() }
        }
        work = Task { [weak self] in await self?.make() }
    }

    private func make() async {
        // 數學式還沒排好的先排；排好之後才知道真的多高，框跟著變
        await RemoteAPI.renderMath(layout.texts, wrap: textWrapWidth(page.spec))
        let now = PackLayout(pack, page: page)
        if Task.isCancelled { return }
        let resized = abs(now.area.height - layout.area.height) > 1 || abs(now.area.width - layout.area.width) > 1
        layout = now
        if resized { UIView.animate(withDuration: 0.2) { self.place() } }
        isTypeset = layout.texts.allSatisfy {
            $0.text.isEmpty || !MathRenderer.needsRender($0) || MathRenderer.shared.available(MathRenderer.request(for: $0, pageWidth: textWrapWidth(page.spec)))
        }
        let px = pixels, parts = parts(px)
        guard let images = await Self.paint(pack, layout, page: page, folder: Store.imagesDir(page.id), parts: parts, px: px) else { return }
        if isTypeset { Self.made.setObject(images as NSArray, forKey: key(px), cost: Int(layout.area.width * layout.area.height * px * px * 4)) }
        show(images, parts)
    }

    /// 照攤開的排法畫成圖，一段一張（存檔時給舊版看的那一張也用它：PackPicture.swift）。被取消了＝nil；edge：外面畫一圈框
    static func paint(_ pack: BoardPack, _ layout: PackLayout, page: NotePage, folder: URL, parts: [CGRect], px: CGFloat, edge: Bool = false) async -> [UIImage]? {
        var p = page
        p.id = UUID()                                    // 不是真的那一頁：不要去讀整張白板的筆跡
        p.pdf = nil
        p.tapes = nil
        p.images = layout.images
        p.texts = layout.texts
        p.links = pack.links
        let grown = layout.grown, data = pack.drawing
        let boxes = layout.images.map { ($0.file, $0.shownSide) }
        let made = await Task.detached(priority: .userInitiated) { () -> (pictures: [String: UIImage], ink: [UIImage]) in
            var out: [String: UIImage] = [:]
            for (file, side) in boxes where out[file] == nil {
                out[file] = ImageDisplay.decode(folder.appendingPathComponent(file), maxPixel: min(max(64, Int(side * px * 1.2)), 3000))
            }
            guard let data, let saved = try? PKDrawing(data: data) else { return (out, []) }
            let drawing = grown.moved(saved)
            return (out, parts.map { Exporter.picture(drawing, $0, px: px) })
        }.value
        if Task.isCancelled { return nil }
        var ready = Exporter.Parts()
        ready.pictures = made.pictures
        ready.ink = zip(parts, made.ink).map { (rect: $0, image: $1) }
        var style = ExportStyle()
        style.grid = false
        style.label = false
        let format = UIGraphicsImageRendererFormat()
        format.scale = px
        format.opaque = true
        format.preferredRange = .standard
        var paper = p.paperStyle
        paper.pattern = 0                                // 不畫格線，看得清楚
        p.paper = paper
        var images: [UIImage] = []
        for r in parts {
            let item = ExportItem(id: "pack", page: p, region: r, frames: layout.frames)
            images.append(UIGraphicsImageRenderer(size: r.size, format: format).image { c in
                Exporter.draw(item, page: p, parts: ready, style: style, in: c.cgContext, rect: CGRect(origin: .zero, size: r.size))
                for pin in layout.pins { draw(pin, offset: r.origin) }
                if edge {
                    tint.setStroke()
                    let line = UIBezierPath(rect: CGRect(origin: .zero, size: r.size).insetBy(dx: 1, dy: 1))
                    line.lineWidth = 2
                    line.stroke()
                }
            })
            await Task.yield()                           // 很長的：一段畫完先讓畫面動一下
            if Task.isCancelled { return nil }
        }
        return images
    }

    /// 圖釘：一顆圓點加名稱
    private static func draw(_ pin: BoardPin, offset: CGPoint) {
        let p = CGPoint(x: pin.x - offset.x, y: pin.y - offset.y)
        tint.setFill()
        UIBezierPath(ovalIn: CGRect(x: p.x - 7, y: p.y - 14, width: 14, height: 14)).fill()
        (pin.name as NSString).draw(at: CGPoint(x: p.x + 11, y: p.y - 16),
                                    withAttributes: [.font: UIFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: tint])
    }

    // MARK: 打開、收回去

    static var slow: Double = 1                          // 自動測試：動畫放慢幾倍

    /// 縮成小標籤那麼大、放在它的位置：從這裡長出來、縮回這裡
    private var folded: CGAffineTransform {
        let r = shadow.bounds, k = max(from.width / max(r.width, 1), 0.08)
        let up = shadow.center.y > from.midY             // 在小標籤下面：上緣貼著它長出來；在上面就反過來
        let y = from.midY - shadow.center.y + (up ? 1 : -1) * (r.height * k / 2 - from.height / 2)
        return CGAffineTransform(translationX: from.midX - shadow.center.x, y: y).scaledBy(x: k, y: k)
    }

    func open() {
        shadow.transform = folded
        shadow.alpha = 0
        UIView.animate(withDuration: 0.12 * Self.slow, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { self.shadow.alpha = 1 }
        UIView.animate(withDuration: 0.34 * Self.slow, delay: 0, usingSpringWithDamping: 0.88, initialSpringVelocity: 0, options: [.allowUserInteraction]) {
            self.shadow.transform = .identity
        }
    }

    func close(animated: Bool) {
        isUserInteractionEnabled = false
        work?.cancel()
        guard animated, window != nil else { return removeFromSuperview() }
        UIView.animate(withDuration: 0.2 * Self.slow, delay: 0, options: [.curveEaseIn, .beginFromCurrentState]) { self.shadow.transform = self.folded }
        UIView.animate(withDuration: 0.1 * Self.slow, delay: 0.1 * Self.slow, options: [.curveEaseIn, .beginFromCurrentState]) { self.shadow.alpha = 0 } completion: { _ in
            self.removeFromSuperview()
        }
    }

    /// Pencil 在外面寫：直接寫得下去，這一塊自己收起來
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if !shadow.frame.contains(point), event?.allTouches?.contains(where: { $0.type == .pencil }) == true {
            DispatchQueue.main.async { [weak self] in
                if let self, self.host?.packPeek === self { self.host?.closePeek() }
            }
            return nil
        }
        return super.hitTest(point, with: event)
    }

    private var pressed: CGPoint?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let p = touches.first?.location(in: self), !shadow.frame.contains(p) else { return }
        pressed = p
    }

    /// 點旁邊：收回去；點到另一個小標籤就換成看那一個
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let start = pressed, let p = touches.first?.location(in: self) else { return }
        pressed = nil
        let next = hypot(p.x - start.x, p.y - start.y) < 12 ? host?.labelHit(at: p) : nil
        host?.closePeek()
        if let next, next.id != tagID { host?.openTag(next) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard pressed != nil else { return }
        pressed = nil
        host?.closePeek()
    }
}
