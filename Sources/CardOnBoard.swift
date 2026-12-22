import SwiftUI
import UIKit

// CardOnBoard.swift：白板上的概念卡（雛形；設計寫在 docs/概念卡設計.md）
// 白板只存「哪張卡、位置、大小、顏色、只露標題」，放在 ImageBox.url（CardPlace）。
// CardFaceView：畫卡片；CardBoardKeeper：高度跟著內容、同步、工具列的動作、右邊的面板

// MARK: - 白板上的一張卡片

/// 取代那張圖原本的 UIImageView。底色、框、圓角自己畫，字和圖是背景畫好的一張透明圖
final class CardFaceView: UIImageView {
    private let clip = UIView()
    private let bodyView = UIImageView()
    private let head = UIView()                          // 內容捲動時標題留在上面
    private let headImage = UIImageView()
    private let fade = CAGradientLayer()                 // 下面還有內容：淡掉
    private let note = UILabel()
    private(set) var box: ImageBox?
    private(set) var place: CardPlace?
    private weak var pageView: NotePageView?
    private var shown: CardFaces.Want?
    private var asked: CardFaces.Want?
    private var waitingWeb = false
    private var scale: CGFloat = 1
    private(set) var contentHeight: CGFloat = 0          // 內容全部有多高（頁面座標）
    private(set) var titleHeight: CGFloat = 0
    var frozen = false                                   // 拉大小中：先不重排
    var scrollY: CGFloat = 0 { didSet { if scrollY != oldValue { layoutContent() } } }

    init() {
        super.init(frame: .zero)
        layer.cornerCurve = .continuous
        clip.clipsToBounds = true
        clip.layer.cornerCurve = .continuous
        clip.isUserInteractionEnabled = false
        addSubview(clip)
        clip.addSubview(bodyView)
        head.clipsToBounds = true
        head.addSubview(headImage)
        head.isHidden = true
        clip.addSubview(head)
        fade.isHidden = true
        clip.layer.addSublayer(fade)
        note.textAlignment = .center
        note.numberOfLines = 0
        note.isHidden = true
        clip.addSubview(note)
        for v in [bodyView, headImage] { v.contentMode = .scaleToFill }
    }
    required init?(coder: NSCoder) { fatalError() }

    private var dark: Bool { pageView?.page.isDarkBackground ?? true }
    var theme: CardTheme { CardTheme(dark: dark, color: place?.color ?? 0) }
    var maxScroll: CGFloat { max(0, contentHeight - (box?.height ?? 0)) }

    /// 位置、大小、縮放變了（NotePageView.placeImage 每次都會叫）
    func configure(_ newBox: ImageBox, scale s: CGFloat, in pv: NotePageView) {
        box = newBox
        pageView = pv
        scale = s
        place = CardPlace(newBox.url)
        let t = theme
        backgroundColor = t.background
        layer.cornerRadius = 12 * s
        layer.borderWidth = max(1.2 * s, 0.5)
        layer.borderColor = t.border.cgColor
        clip.layer.cornerRadius = 12 * s
        guard let p = place, let card = CardStore.shared.card(p.card), card.deleted == nil else {
            bodyView.image = nil
            headImage.image = nil
            shown = nil
            asked = nil
            note.isHidden = false
            note.text = !CardStore.shared.loaded ? "" : place.flatMap { CardStore.shared.card($0.card) } != nil ? "這張卡片在最近刪除裡" : "找不到這張卡片"
            note.font = .systemFont(ofSize: 15 * s)
            note.textColor = t.secondary
            layoutContent()
            return
        }
        note.isHidden = true
        if !frozen {
            titleHeight = CardFaces.shared.height(card, width: newBox.width, titleOnly: true).height
            contentHeight = p.titleOnly ? newBox.height : p.fixedHeight ? CardFaces.shared.height(card, width: newBox.width, titleOnly: false).height : newBox.height
            if p.version != card.version { pv.host?.cardKeeper.later() }           // 內容改過了：高度要重算
            if scrollY > maxScroll { scrollY = maxScroll }
            refresh()
        }
        layoutContent()
    }

    private func layoutContent() {
        guard let b = box else { return }
        let size = CGSize(width: b.width * scale, height: b.height * scale)
        clip.frame = CGRect(origin: .zero, size: size)
        note.frame = clip.bounds.insetBy(dx: 12 * scale, dy: 8 * scale)
        if let w = shown {
            bodyView.frame = CGRect(x: 0, y: -scrollY * scale, width: w.width * scale, height: w.height * scale)
            headImage.frame = CGRect(x: 0, y: 0, width: w.width * scale, height: w.height * scale)
        }
        head.isHidden = scrollY <= 0.5 || shown == nil
        head.backgroundColor = backgroundColor
        head.frame = CGRect(x: 0, y: 0, width: size.width, height: titleHeight * scale)
        let more = !frozen && place?.titleOnly == false && maxScroll - scrollY > 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.isHidden = !more
        if more, let c = backgroundColor {
            let h = min(36 * scale, size.height / 2)
            fade.colors = [c.withAlphaComponent(0).cgColor, c.cgColor]
            fade.frame = CGRect(x: 0, y: size.height - h, width: size.width, height: h)
        }
        CATransaction.commit()
    }

    /// 離畫面多近：0＝看得到（多半個畫面）、1＝附近、2＝很遠
    private var distance: Int {
        guard let w = window else { return 2 }
        let r = convert(bounds, to: nil), b = w.bounds
        if r.intersects(b.insetBy(dx: -b.width * 0.4, dy: -b.height * 0.4)) { return 0 }
        return r.intersects(b.insetBy(dx: -b.width * 1.5, dy: -b.height * 1.5)) ? 1 : 2
    }

    /// 看得到的照現在的大小畫清楚，很遠的把圖放掉
    func refresh() {
        guard !frozen, let b = box, let p = place, let card = CardStore.shared.card(p.card), card.deleted == nil, let pv = pageView else { return }
        let d = distance
        if d == 2 {
            if bodyView.image != nil { bodyView.image = nil; headImage.image = nil }
            shown = nil
            asked = nil
            return
        }
        guard d == 0, let factor = pv.screenPixelFactor() else { return }
        let want = CardFaces.Want(card: card.id, version: card.version, width: b.width, height: max(contentHeight, b.height), dark: dark,
                                  titleOnly: p.titleOnly, px: CardFaces.level(factor))
        guard want != shown || waitingWeb, want != asked else { return }
        if let hit = CardFaces.shared.cached(want) { put(hit, want); waitingWeb = false; return }
        asked = want
        Task { [weak self] in
            let made = await CardFaces.shared.render(card, want)
            guard let self = self, self.asked == want else { return }
            self.asked = nil
            guard let made = made else { return }
            self.put(made.image, want)
            self.waitingWeb = made.waiting
            if made.waiting { self.webReady() } else { self.lastReady = -1 }     // 畫的途中剛好排好：通知已經過去了，自己再看一次
        }
    }

    private func put(_ image: UIImage, _ want: CardFaces.Want) {
        let new = shown == nil
        shown = want
        bodyView.image = image
        headImage.image = image
        layoutContent()
        if new, window != nil {                            // 剛出現：淡入，不要突然跳出來
            bodyView.alpha = 0
            UIView.animate(withDuration: 0.16) { self.bodyView.alpha = 1 }
        }
    }

    /// 數學式排好了：還在等的重畫
    func webReady() {
        guard waitingWeb, let b = box, let p = place, let card = CardStore.shared.card(p.card) else { return }
        guard let n = CardFaces.shared.readyCount(card, width: b.width, titleOnly: p.titleOnly), n != lastReady else { return }
        lastReady = n
        refresh()
    }
    private var lastReady = -1

    /// 自動測試看
    var isDrawn: Bool { bodyView.image != nil && !waitingWeb && asked == nil }
    var pixels: Int { bodyView.image?.cgImage.map { $0.width * $0.height } ?? 0 }
}

// MARK: - 選取時：卡片裡面捲動

/// 蓋在選取中的卡片上（內容比卡片長的時候）。標題那一條、四個角不蓋：留給移動、拉大小
final class CardScroller: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    weak var face: CardFaceView?
    private var k: CGFloat = 1
    var onTap: ((CGPoint) -> Void)?

    init() {
        super.init(frame: .zero)
        tag = TextBoxView.handleTag                        // 筆記本、選取框的手勢看到這個 tag 就讓開
        delegate = self
        alwaysBounceVertical = true
        contentInsetAdjustmentBehavior = .never
        scrollsToTop = false
        panGestureRecognizer.allowedTouchTypes = [UITouch.TouchType.direct, .indirect, .indirectPointer].map { NSNumber(value: $0.rawValue) }
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    }
    required init?(coder: NSCoder) { fatalError() }

    func layout(_ face: CardFaceView, scale: CGFloat, origin: CGPoint) {
        guard let b = face.box else { return }
        self.face = face
        k = scale
        let top = face.titleHeight * scale
        frame = CGRect(x: origin.x, y: origin.y + top, width: b.width * scale, height: max(b.height * scale - top, 0))
        let size = CGSize(width: frame.width, height: frame.height + face.maxScroll * scale)
        if contentSize != size { contentSize = size }
        if !isDragging, !isDecelerating, abs(contentOffset.y - face.scrollY * scale) > 0.5 { contentOffset = CGPoint(x: 0, y: face.scrollY * scale) }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let p = CGPoint(x: point.x, y: point.y - contentOffset.y)
        guard CGRect(origin: .zero, size: frame.size).contains(p) else { return false }
        for x in [0, frame.width] where hypot(p.x - x, p.y - frame.height) < 26 { return false }
        return true
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard isDragging || isDecelerating || isTracking else { return }
        face?.scrollY = min(max(contentOffset.y / max(k, 0.0001), 0), face?.maxScroll ?? 0)
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) { onTap?(g.location(in: superview)) }
}

// MARK: - 一張白板管自己的卡片

@MainActor
final class CardBoardKeeper: NSObject {
    private weak var host: NotebookView?
    private(set) weak var panel: CardPanel?
    private var scheduled = false
    private var pending = false                             // 有卡片的高度在等數學式排好
    private var stale: Set<UUID> = []                       // 預覽圖要重畫的
    private var previewWork: DispatchWorkItem?

    init(_ host: NotebookView) {
        self.host = host
        super.init()
        let n = NotificationCenter.default
        n.addObserver(self, selector: #selector(changed(_:)), name: CardStore.changed, object: nil)
        n.addObserver(self, selector: #selector(webReady), name: CardFaces.webReady, object: nil)
    }

    private var pv: NotePageView? { host?.boardPV }
    private var faces: [CardFaceView] { pv?.imageViews.values.compactMap { $0 as? CardFaceView } ?? [] }

    @objc private func changed(_ n: Notification) {
        let id = n.object as? UUID
        guard let pv = pv, let host = host, faces.contains(where: { id == nil || $0.place?.card == id }) else { return }
        pv.syncImages(host.model.images(of: pv.page.id))
        later()
    }

    @objc private func webReady() {
        for f in faces { f.webReady() }
        if pending { later() }
    }

    func later() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.scheduled = false
            self?.sync()
        }
    }

    /// 每張卡片的高度跟內容對起來（內容改過、在別張白板改了寬度以外的東西都不影響這裡）
    private func sync() {
        guard let host = host, let pv = pv, CardStore.shared.loaded else { return }
        if host.imageEditor?.isResizing == true { return }
        var images = host.model.images(of: pv.page.id)
        var touched = false
        pending = false
        for i in images.indices {
            guard var place = CardPlace(images[i].url), let card = CardStore.shared.card(place.card), card.deleted == nil,
                  place.version != card.version else { continue }
            let m = CardFaces.shared.height(card, width: images[i].width, titleOnly: place.titleOnly)
            if m.waiting { pending = true; continue }
            if place.titleOnly || !place.fixedHeight || images[i].height >= m.height - 1 {
                images[i].height = m.height
                if !place.titleOnly { place.fixedHeight = false }
            }
            place.version = card.version
            images[i].url = place.url
            stale.insert(images[i].id)
            touched = true
        }
        guard touched else { return }
        host.adoptCardHeights(images, pageID: pv.page.id)
        host.model.setImages(images, pageID: pv.page.id)
        UIView.animate(withDuration: host.window == nil || SelfTest.scene != nil ? 0 : 0.18) { pv.syncImages(images) }
        if let e = host.imageEditor, let b = images.first(where: { $0.id == e.box.id }) { e.update(b) }
        previewLater()
    }

    // MARK: 預覽圖（舊版 App、匯出、縮圖、拷貝到別的 App 看的是這張圖檔）

    func needsPreview(_ id: UUID) { stale.insert(id); previewLater() }

    private func previewLater() {
        previewWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.makePreviews() }
        previewWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    func makePreviews() {
        guard let host = host, let pv = pv, !stale.isEmpty else { return }
        let boxes = host.model.images(of: pv.page.id).filter { stale.contains($0.id) }
        stale = []
        let pageID = pv.page.id, dark = pv.page.isDarkBackground
        Task { for b in boxes { await Self.writePreview(b, pageID: pageID, dark: dark) } }
    }

    static func writePreview(_ box: ImageBox, pageID: UUID, dark: Bool) async {
        guard let place = CardPlace(box.url), let card = CardStore.shared.card(place.card) else { return }
        let want = CardFaces.Want(card: card.id, version: card.version, width: box.width, height: box.height, dark: dark, titleOnly: place.titleOnly, px: 2)
        guard let made = await CardFaces.shared.render(card, want) else { return }
        let theme = CardTheme(dark: dark, color: place.color)
        let url = Store.imagesDir(pageID).appendingPathComponent(box.file)
        let ink = made.image, size = CGSize(width: box.width, height: box.height)
        let result: (UIImage?, Error?) = await Task.detached(priority: .utility) {
            let f = UIGraphicsImageRendererFormat()
            f.scale = 2
            f.opaque = true
            let image = UIGraphicsImageRenderer(size: size, format: f).image { _ in
                theme.background.setFill()
                UIRectFill(CGRect(origin: .zero, size: size))
                ink.draw(in: CGRect(origin: .zero, size: size))
                theme.border.setStroke()
                let line = UIBezierPath(rect: CGRect(origin: .zero, size: size).insetBy(dx: 0.75, dy: 0.75))
                line.lineWidth = 1.5
                line.stroke()
            }
            guard let data = url.pathExtension == "png" ? image.pngData() : image.jpegData(compressionQuality: 0.88) else { return (nil, nil) }
            do { try data.write(to: url, options: .atomic); return (image, nil) } catch { return (nil, error) }
        }.value
        if let e = result.1 { Store.reportWriteFailure(e) }
        if result.0 != nil { Store.imageCache[box.file] = nil }              // 記憶體裡的舊圖不要再用
    }

    // MARK: 工具列的動作（選取中的那一張）

    private func change(animated: Bool = true, _ f: (inout ImageBox, inout CardPlace, NoteCard) -> Void) {
        guard let host = host, let e = host.imageEditor, var place = CardPlace(e.box.url), let card = CardStore.shared.card(place.card) else { return }
        var b = e.box
        f(&b, &place, card)
        b.url = place.url
        stale.insert(b.id)
        UIView.animate(withDuration: animated ? 0.24 : 0, delay: 0, options: [.allowUserInteraction]) { host.imageEdited(b, commit: true) }
        e.update(b)
        previewLater()
    }

    func toggleTitleOnly() {
        change { b, p, card in
            if p.titleOnly {
                p.titleOnly = false
                b.height = p.fixedHeight ? CGFloat(p.fullHeight ?? 300) : CardFaces.shared.height(card, width: b.width, titleOnly: false).height
                p.fullHeight = nil
            } else {
                p.titleOnly = true
                p.fullHeight = Double(b.height)
                b.height = CardFaces.shared.height(card, width: b.width, titleOnly: true).height
            }
            p.version = 0
        }
    }

    func setColor(_ n: Int) { change(animated: false) { _, p, _ in p.color = n } }

    /// 高度變回跟著內容
    func fitHeight() {
        change { b, p, card in
            p.fixedHeight = false
            p.titleOnly = false
            p.version = 0
            b.height = CardFaces.shared.height(card, width: b.width, titleOnly: false).height
        }
    }

    // MARK: 拉大小

    /// 從哪個角拉、拉到哪裡 → 新的外框。寬高各自算；高度拉到差不多跟內容一樣就變回自動
    static func resized(_ start: ImageBox, fixed: CGPoint, diagonal d: CGPoint, to p: CGPoint, scale s: CGFloat) -> ImageBox {
        guard var place = CardPlace(start.url), let card = CardStore.shared.card(place.card) else { return start }
        var b = start
        let sx: CGFloat = d.x >= 0 ? 1 : -1, sy: CGFloat = d.y >= 0 ? 1 : -1
        let w = min(max(((p.x - fixed.x) * sx / 10).rounded() * 10, 180), 1200)
        let wanted = (p.y - fixed.y) * sy
        let live = !hasWeb(card)
        b.width = w
        if place.titleOnly {
            b.height = live ? CardFaces.shared.height(card, width: w, titleOnly: true).height : start.height
        } else {
            // 沒有數學式的一邊拉一邊重排；有的先估，放手再量準（不然每一格都要請網頁重排）
            let full = live ? CardFaces.shared.height(card, width: w, titleOnly: false).height
                            : (place.fixedHeight ? CardFaces.shared.height(card, width: start.width, titleOnly: false).height : start.height)
            let moved = abs(wanted - start.height) * s
            if !place.fixedHeight && moved < 26 || wanted > full - 14 / max(s, 0.0001) {
                place.fixedHeight = false
                b.height = full
            } else {
                place.fixedHeight = true
                b.height = max(wanted, 90)
            }
        }
        b.x = sx > 0 ? fixed.x : fixed.x - b.width
        b.y = sy > 0 ? fixed.y : fixed.y - b.height
        b.url = place.url
        return b
    }

    static func hasWeb(_ card: NoteCard) -> Bool {
        CardText.hasMath(card.title) || CardText.blocks(card.body).contains { CardText.needsWeb($0, CardText.kind($0)) }
    }

    /// 放手：標成「高度要重量」
    static func settled(_ box: ImageBox) -> ImageBox {
        var b = box
        if var p = CardPlace(b.url) { p.version = 0; b.url = p.url }
        return b
    }

    // MARK: 右邊的面板

    func open(_ id: UUID, editTitle: Bool = false) {
        guard let host = host, let window = host.window else { return }
        if let p = panel {
            if p.page.cardID == id { return }
            p.close(animated: false)
        }
        let p = CardPanel(card: id)
        p.overrideUserInterfaceStyle = pv?.page.isDarkBackground == true ? .dark : .unspecified       // 深色白板旁邊不要一片白
        p.page.onOpenSource = { [weak host] s in host?.followJump(PageJump(notebook: s.notebook, page: s.page)) }
        p.page.onOpenBoard = { [weak self] meta in self?.goTo(meta, card: id) }
        p.show(in: window)
        panel = p
        if editTitle { p.page.focusTitle() }
    }

    func closePanel() { panel?.close(animated: false) }

    private func goTo(_ meta: NotebookMeta, card: UUID) {
        guard let host = host else { return }
        CardNav.shared.focus = card
        if meta.id == host.model.meta.id { focusIfNeeded(); return }
        guard let page = Store.peekNotebook(meta.id).rows.first?.pages.first?.id else { return }
        host.followJump(PageJump(notebook: meta.id, page: page))
    }

    /// 從卡片庫、面板的「出現在哪幾張白板」過來的：畫面移到那張卡片
    func focusIfNeeded() {
        guard let id = CardNav.shared.focus, let host = host, let pv = pv,
              let b = host.model.images(of: pv.page.id).first(where: { CardPlace($0.url)?.card == id }) else { return }
        CardNav.shared.focus = nil
        host.jumpTo(pageID: pv.page.id, rect: CGRect(x: b.x, y: b.y, width: b.width, height: b.height))
    }

    func windowChanged(_ on: Bool) {
        if on {
            later()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in self?.focusIfNeeded() }
        } else {
            closePanel()
            makePreviews()
        }
    }
}

// MARK: - 放上白板

extension NotebookView {
    /// 白板上長按圓盤的「概念卡」：挑一張或新增一張
    func pickNoteCard(at p: CGPoint) {
        let vc = UIHostingController(rootView: CardPickSheet(pick: { [weak self] id, isNew in
            guard let self = self else { return }
            self.placeNoteCard(id, at: p)
            if isNew { DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in self?.cardKeeper.open(id, editTitle: true) } }
        }))
        vc.modalPresentationStyle = .formSheet
        vc.preferredContentSize = CGSize(width: 560, height: 640)
        Presenter.present(vc)
    }

    /// 放一張卡片（中心在 p；可以復原）
    @discardableResult
    func placeNoteCard(_ id: UUID, at p: CGPoint, width: CGFloat = 380) -> ImageBox? {
        guard isBoard, !readOnly, let pv = boardPV, let card = CardStore.shared.card(id) else { return nil }
        let pageID = pv.page.id
        // 先放一張小的色塊當預覽，兩秒後換成畫好的
        let color = CardTheme(dark: pv.page.isDarkBackground).background
        let blank = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).image { _ in color.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 16, height: 16)) }
        guard let file = Store.saveImage(blank, pageID: pageID) else { return nil }
        let m = CardFaces.shared.height(card, width: width, titleOnly: false)
        var place = CardPlace(card: id)
        place.version = m.waiting ? 0 : card.version
        var box = ImageBox(file: file)
        box.width = width
        box.height = m.height
        box.url = place.url
        let s = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
        let local = pv.convert(p, from: self)
        box.x = min(max(local.x / s - width / 2, 0), max(pv.page.spec.width - width, 0))
        box.y = min(max(local.y / s - min(m.height / 2, 160), 0), max(pv.page.spec.height - m.height, 0))
        endTextSelection()
        dismissShapeEditor()
        endImageSelection()
        let before = model.images(of: pageID)
        model.setImages(before + [box], pageID: pageID)
        pv.syncImages(model.images(of: pageID))
        history.registerUndo(withTarget: self) { notebook in notebook.restoreImages(pageID: pageID, to: before) }
        cardKeeper.needsPreview(box.id)
        return box
    }
}

/// 挑一張卡片放上白板
struct CardPickSheet: View {
    var pick: (UUID, Bool) -> Void
    @ObservedObject private var store = CardStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        let cards = store.list(search: search)
        NavigationStack {
            List {
                Button {
                    let c = store.add(title: search.trimmingCharacters(in: .whitespaces))
                    dismiss()
                    pick(c.id, true)
                } label: {
                    Label(search.isEmpty ? "新卡片" : "新卡片「\(search)」", systemImage: "plus")
                }
                ForEach(cards) { c in
                    Button {
                        dismiss()
                        pick(c.id, false)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(c.shownTitle).font(.body.weight(.semibold)).foregroundStyle(Color.primary).lineLimit(1)
                                Spacer(minLength: 8)
                                Text(c.tags.map { "#" + $0 }.joined(separator: " ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            let text = CardText.plain(c.body, limit: 90)
                            if !text.isEmpty { Text(text).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                        }
                    }
                }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜尋卡片")
            .navigationTitle("放一張概念卡")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}

// MARK: - 右邊的面板

final class CardPanel: UIView {
    let page: CardPageView
    private let grip = UIView()
    private static var width: CGFloat {
        get { let w = UserDefaults.standard.double(forKey: "cardPanelWidth"); return w > 100 ? w : 480 }
        set { UserDefaults.standard.set(Double(newValue), forKey: "cardPanelWidth") }
    }

    init(card: UUID) {
        page = CardPageView(card: card, compact: true)
        super.init(frame: .zero)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.3
        layer.shadowRadius = 18
        layer.cornerRadius = 18
        page.layer.cornerRadius = 18
        page.layer.cornerCurve = .continuous
        page.clipsToBounds = true
        addSubview(page)
        page.onClose = { [weak self] in self?.close(animated: true) }
        // 左邊那條：拖寬窄，往右拖到底就關掉
        grip.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(drag(_:))))
        let bar = UIView(frame: CGRect(x: 9, y: 0, width: 5, height: 44))
        bar.backgroundColor = UIColor.systemGray.withAlphaComponent(0.7)
        bar.layer.cornerRadius = 2.5
        bar.autoresizingMask = [.flexibleTopMargin, .flexibleBottomMargin]
        bar.isUserInteractionEnabled = false
        grip.addSubview(bar)
        addSubview(grip)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func place(in w: UIView) {
        let width = min(max(Self.width, 340), w.bounds.width - 60)
        let top = max(w.safeAreaInsets.top, 20) + 6
        frame = CGRect(x: w.bounds.width - width - 10, y: top, width: width, height: w.bounds.height - top - 12)
    }

    func show(in window: UIView) {
        window.addSubview(self)
        place(in: window)
        layoutIfNeeded()
        transform = CGAffineTransform(translationX: bounds.width + 30, y: 0)
        UIView.animate(withDuration: 0.38, delay: 0, usingSpringWithDamping: 0.92, initialSpringVelocity: 0, options: [.allowUserInteraction]) { self.transform = .identity }
        NotificationCenter.default.addObserver(self, selector: #selector(turned), name: UIDevice.orientationDidChangeNotification, object: nil)
    }

    @objc private func turned() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in if let s = self, let w = s.superview { s.place(in: w) } }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        page.frame = bounds
        grip.frame = CGRect(x: -14, y: bounds.midY - 60, width: 28, height: 120)
        grip.subviews.first?.center = CGPoint(x: 11, y: 60)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { bounds.contains(point) || grip.frame.contains(point) }

    private var startWidth: CGFloat = 0
    @objc private func drag(_ g: UIPanGestureRecognizer) {
        guard let w = superview else { return }
        let x = g.translation(in: w).x
        switch g.state {
        case .began: startWidth = bounds.width
        case .changed:
            let want = startWidth - x
            transform = CGAffineTransform(translationX: max(0, 340 - want), y: 0)
            Self.width = min(max(want, 340), w.bounds.width * 0.75)
            let t = transform
            transform = .identity
            place(in: w)
            transform = t
        case .ended, .cancelled:
            if startWidth - x < 220 || g.velocity(in: w).x > 1200 { page.finish(); close(animated: true) } else {
                UIView.animate(withDuration: 0.2) { self.transform = .identity }
            }
        default: break
        }
    }

    func close(animated: Bool) {
        page.finish()
        guard animated else { removeFromSuperview(); return }
        UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseIn]) {
            self.transform = CGAffineTransform(translationX: self.bounds.width + 30, y: 0)
        } completion: { _ in self.removeFromSuperview() }
    }
}
