import SwiftUI
import UIKit
import PhotosUI
import PencilKit

// CardPage.swift：打開一張概念卡，讀和寫（雛形；設計寫在 docs/概念卡設計.md）
// 一塊一塊的 md：只有看得到的塊有 view；點哪一塊就原地變成原文可以打字（整頁共用一個輸入框）。
// 卡片庫（整個畫面）和白板（右邊的面板）用同一個 view

/// 畫一塊
final class CardBlockView: UIView {
    private(set) var item: CardItem?
    private var style = CardStyle(width: 10, font: 17, theme: CardTheme(dark: true))
    private var picture: UIImage?
    private var wanted = ""
    var chosen = false {                                  // 被選到的圖片、分隔線：框起來
        didSet {
            layer.borderWidth = chosen ? 2 : 0
            layer.borderColor = tintColor.cgColor
            layer.cornerRadius = chosen ? 6 : 0
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ item: CardItem, _ style: CardStyle) {
        self.item = item
        self.style = style
        let scale = max(traitCollection.displayScale, 2)
        var key = ""
        switch item.body {
        case .web(let r): key = MathRenderer.key(r)
        case .picture(let path): key = "\(path)|\(Int(item.size.width))"
        default: break
        }
        setNeedsDisplay()
        guard key != wanted else { return }
        wanted = key
        picture = nil
        guard !key.isEmpty else { return }
        switch item.body {
        case .web:
            let need = item.size.width * scale
            Task { [weak self] in
                let image = await CardFaces.shared.webImage(key, needed: need)
                guard let self = self, self.wanted == key else { return }
                if image == nil { self.wanted = "" }                     // 排好了會再叫一次 show
                self.picture = image
                self.setNeedsDisplay()
            }
        case .picture(let path):
            let need = Int(max(item.size.width, item.size.height) * scale)
            Task { [weak self] in
                let image = await CardFaces.gate.run { ImageDisplay.decode(CardFiles.url(path), maxPixel: need) }
                guard let self = self, self.wanted == key else { return }
                self.picture = image
                self.setNeedsDisplay()
            }
        default: break
        }
    }

    func reload() { wanted = ""; if let i = item { show(i, style) } }

    override func draw(_ rect: CGRect) {
        guard let item = item else { return }
        CardLayout.draw(item, at: .zero, style, image: picture)
    }
}

/// 打字的框：Return、退格、方向鍵交給外面決定
final class CardTextView: UITextView {
    var onKey: ((String) -> Void)?
    var onPaste: (() -> Bool)?
    override var undoManager: UndoManager? { nil }        // 復原由 CardPageView 記（一整份文件）

    private func line(_ position: UITextPosition) -> CGFloat { caretRect(for: position).midY }

    override var keyCommands: [UIKeyCommand]? {
        var out: [UIKeyCommand] = []
        func add(_ input: String, _ flags: UIKeyModifierFlags = [], _ name: String) {
            let c = UIKeyCommand(action: #selector(key(_:)), input: input, modifierFlags: flags, propertyList: name)
            c.wantsPriorityOverSystemBehavior = true
            out.append(c)
        }
        guard markedTextRange == nil else { return nil }                 // 注音選字中：方向鍵、Esc 留給輸入法
        if let r = selectedTextRange, r.isEmpty {
            if line(r.start) - line(beginningOfDocument) < 4 { add(UIKeyCommand.inputUpArrow, [], "up") }
            if line(endOfDocument) - line(r.start) < 4 { add(UIKeyCommand.inputDownArrow, [], "down") }
        }
        add("z", .command, "undo")
        add("z", [.command, .shift], "redo")
        add("b", .command, "bold")
        add("i", .command, "italic")
        add("u", .command, "underline")
        add("h", [.command, .shift], "mark")
        add("\t", [], "tab")
        add("\t", .shift, "untab")
        add(UIKeyCommand.inputEscape, [], "done")
        return out
    }

    @objc private func key(_ sender: UIKeyCommand) { if let n = sender.propertyList as? String { onKey?(n) } }

    override func paste(_ sender: Any?) { if onPaste?() != true { super.paste(sender) } }
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)), UIPasteboard.general.hasImages { return true }
        return super.canPerformAction(action, withSender: sender)
    }
}

final class CardPageView: UIView, UIScrollViewDelegate, UITextViewDelegate, UIGestureRecognizerDelegate {
    struct Block {
        var id = UUID()
        var text: String
        var item: CardItem?
        var y: CGFloat = 0
        var height: CGFloat = 0
    }

    let cardID: UUID
    private let compact: Bool
    var onClose: (() -> Void)?
    var onOpenBoard: ((NotebookMeta) -> Void)?
    var onOpenSource: ((CardSource) -> Void)?
    var onDeleted: (() -> Void)?

    private(set) var blocks: [Block] = []
    private let scroll = UIScrollView()
    private let content = UIView()
    private let titleView = CardTextView()
    private let titleHint = UILabel()
    private let tagRow = UIView()
    private let footer = UIView()
    private let bar = UIView()
    private let editor = CardTextView()
    private let editorBack = UIView()
    private let preview = CardBlockView()
    private var previewItem: CardItem?
    private var previewWork: DispatchWorkItem?
    private var views: [UUID: CardBlockView] = [:]
    private var pool: [CardBlockView] = []
    private(set) var editing: UUID?
    private(set) var chosen: UUID?
    private let tools = CardToolbar()
    private var toolsBottom: CGFloat = 0
    private var keyboard: CGRect = .null
    private var laidWidth: CGFloat = 0
    private var bodyTop: CGFloat = 0
    private var saveWork: DispatchWorkItem?
    private var dirty = false
    private var boards: [NotebookMeta]?
    private var picker: CardPhotoPicker?
    private var hint = UILabel()
    // 手寫塊（CardSketch.swift）
    private var inks: [String: CardInk] = [:]               // 路徑 → 筆跡（讀過的）
    private var sketches: [UUID: CardSketchView] = [:]      // 看得到的手寫塊
    private var tail: CardSketchView?                       // 最下面的空白：Pencil 一寫就變成新的手寫塊
    private var inkWork: [String: DispatchWorkItem] = [:]

    private var card: NoteCard { CardStore.shared.card(cardID) ?? NoteCard(id: cardID) }
    private var theme: CardTheme { CardTheme(dark: traitCollection.userInterfaceStyle == .dark) }
    private var column: CGFloat { min(bounds.width - (compact ? 40 : 64), 680) }
    private var style: CardStyle { CardStyle(width: max(column, 100), font: 17, theme: theme) }
    private var left: CGFloat { ((bounds.width - column) / 2).rounded() }
    private static let barHeight: CGFloat = 52

    init(card: UUID, compact: Bool) {
        cardID = card
        self.compact = compact
        super.init(frame: CGRect(x: 0, y: 0, width: 700, height: 900))
        setUp()
        loadBlocks()
        NotificationCenter.default.addObserver(self, selector: #selector(storeChanged(_:)), name: CardStore.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(webReady), name: CardFaces.webReady, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardMoved(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(leaving), name: UIApplication.willResignActiveNotification, object: nil)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (me: CardPageView, _: UITraitCollection) in me.laidWidth = 0; me.setNeedsLayout() }
        loadBoards()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: 外觀

    private func setUp() {
        addSubview(scroll)
        scroll.addSubview(content)
        scroll.delegate = self
        scroll.alwaysBounceVertical = true
        scroll.keyboardDismissMode = .interactive
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.delaysContentTouches = false                  // Pencil 一碰就寫
        scroll.panGestureRecognizer.allowedTouchTypes = [UITouch.TouchType.direct, .indirect, .indirectPointer].map { NSNumber(value: $0.rawValue) }

        for v in [titleView, editor] {
            v.delegate = self
            v.backgroundColor = .clear
            v.isScrollEnabled = false
            v.textContainerInset = .zero
            v.textContainer.lineFragmentPadding = 0
            v.autocorrectionType = .no
            v.smartDashesType = .no
            v.smartQuotesType = .no
        }
        titleView.font = .systemFont(ofSize: 30, weight: .bold)
        titleHint.text = "標題"
        titleHint.font = titleView.font
        content.addSubview(titleHint)
        content.addSubview(titleView)
        content.addSubview(tagRow)
        content.addSubview(footer)
        editorBack.layer.cornerRadius = 8
        editorBack.isHidden = true
        editorBack.isUserInteractionEnabled = false
        content.addSubview(editorBack)
        content.addSubview(editor)
        content.addSubview(preview)
        editor.isHidden = true
        preview.isHidden = true
        hint.text = "點這裡打字，或直接用 Pencil 寫"
        hint.font = .systemFont(ofSize: 17)
        content.addSubview(hint)

        addSubview(bar)
        addSubview(tools)
        tools.isHidden = true
        tools.act = { [weak self] in self?.tool($0) }
        titleView.onKey = { [weak self] in self?.key($0) }
        editor.onKey = { [weak self] in self?.key($0) }
        editor.onPaste = { [weak self] in self?.pasteSmart() ?? false }

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.delegate = self
        content.addGestureRecognizer(tap)
        buildBar()
    }

    private let undoButton = UIButton(type: .system)
    private let redoButton = UIButton(type: .system)
    private let moreButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)

    private func buildBar() {
        func icon(_ b: UIButton, _ name: String, _ label: String) {
            b.setImage(UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)), for: .normal)
            b.accessibilityLabel = label
            bar.addSubview(b)
        }
        icon(closeButton, compact ? "xmark" : "chevron.left", compact ? "關掉" : "回卡片庫")
        icon(undoButton, "arrow.uturn.backward", "上一步")
        icon(redoButton, "arrow.uturn.forward", "重做")
        icon(moreButton, "ellipsis.circle", "更多")
        closeButton.addAction(UIAction { [weak self] _ in self?.close() }, for: .touchUpInside)
        undoButton.addAction(UIAction { [weak self] _ in self?.undo() }, for: .touchUpInside)
        redoButton.addAction(UIAction { [weak self] _ in self?.redo() }, for: .touchUpInside)
        moreButton.showsMenuAsPrimaryAction = true
        moreButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in done(self?.moreMenu() ?? []) }])
    }

    private func moreMenu() -> [UIMenuElement] {
        let count = CardText.plain(card.body, limit: 100_000).count
        return [
            UIMenu(title: "\(count) 個字・\(card.modified.formatted(date: .abbreviated, time: .shortened)) 改過", options: .displayInline, children: [
                UIAction(title: "拷貝整張的 Markdown", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                    guard let self = self else { return }
                    self.saveNow()
                    UIPasteboard.general.string = "# " + self.card.title + "\n\n" + self.card.body
                },
                UIAction(title: "分享 .md 檔", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in self?.share() }
            ]),
            UIAction(title: "丟進最近刪除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                guard let self = self else { return }
                self.saveNow()
                CardStore.shared.moveToTrash(self.cardID)
                self.onDeleted?()
                self.onClose?()
            }
        ]
    }

    private func share() {
        saveNow()
        CardFiles.flush()
        let vc = UIActivityViewController(activityItems: [CardFiles.location(card)], applicationActivities: nil)
        vc.popoverPresentationController?.sourceView = moreButton
        vc.popoverPresentationController?.sourceRect = moreButton.bounds
        Presenter.present(vc)
    }

    /// 關掉：打到一半的收好、存起來，檔名換成標題
    func close() {
        finish()
        onClose?()
    }

    func finish() {
        endEditing(true)
        commitEditing()
        choose(nil)
        trimSketches()
        saveNow()
        CardStore.shared.settleName(cardID)
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { finish() }
    }

    @objc private func leaving() {
        for path in Array(inkWork.keys) { saveSketch(path, after: 0) }        // 剛寫的筆跡不等，馬上存
        saveNow()
        CardStore.shared.settleName(cardID)
    }

    // MARK: 內容 ↔ 卡片

    private func loadBlocks() {
        blocks = CardText.blocks(card.body).map { Block(text: $0) }
        titleView.text = card.title
        dirty = false
    }

    private var bodyText: String { CardText.join(blocks.map { CardEdit.closed($0.text) }) }

    private func changedSomething() {
        dirty = true
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    func saveNow() {
        saveWork?.cancel()
        saveWork = nil
        guard dirty else { return }
        dirty = false
        let title = (titleView.text ?? "").replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        let body = bodyText
        CardStore.shared.update(cardID) { $0.title = title; $0.body = body }
    }

    @objc private func storeChanged(_ n: Notification) {
        if let id = n.object as? UUID, id != cardID { return }
        guard !dirty, CardStore.shared.card(cardID) != nil else { return }
        if card.body != bodyText || card.title != titleView.text?.trimmingCharacters(in: .whitespaces) {   // 別的地方改了這張
            guard editing == nil, !titleView.isFirstResponder else { return }
            loadBlocks()
            inks = inks.filter { inkWork[$0.key] != nil }                     // 筆跡也可能改了：重新讀
            laidWidth = 0
        }
        setNeedsLayout()
    }

    @objc private func webReady() {
        var some = false
        for i in blocks.indices {
            guard let item = blocks[i].item else { continue }
            var redo = item.waiting
            if case .web(let r) = item.body, MathRenderer.shared.pixelSize(MathRenderer.key(r)) == nil { redo = true }     // 快取的圖不見了：重排
            if redo { blocks[i].item = nil; some = true }
        }
        if editing != nil, previewItem?.waiting == true || previewItem == nil { refreshPreview() }
        if some { relayout() }
    }

    private func loadBoards() {
        Task { [weak self] in
            guard let id = self?.cardID else { return }
            let found = await CardStore.shared.boards(of: id)
            self?.boards = found
            self?.relayout()
        }
    }

    // MARK: 排版

    override func layoutSubviews() {
        super.layoutSubviews()
        let top = compact ? 0 : safeAreaInsets.top
        backgroundColor = theme.dark ? UIColor(white: 0.105, alpha: 1) : .white
        bar.frame = CGRect(x: 0, y: top, width: bounds.width, height: Self.barHeight)
        bar.backgroundColor = backgroundColor
        closeButton.frame = CGRect(x: 10, y: 4, width: 44, height: 44)
        moreButton.frame = CGRect(x: bounds.width - 54, y: 4, width: 44, height: 44)
        redoButton.frame = CGRect(x: bounds.width - 98, y: 4, width: 44, height: 44)
        undoButton.frame = CGRect(x: bounds.width - 142, y: 4, width: 44, height: 44)
        scroll.frame = CGRect(x: 0, y: bar.frame.maxY, width: bounds.width, height: bounds.height - bar.frame.maxY)
        layoutTools()
        if laidWidth != bounds.width {
            laidWidth = bounds.width
            for i in blocks.indices { blocks[i].item = nil }
            relayout()
        }
    }

    private func layoutTools() {
        let show = editing != nil || chosen != nil
        tools.isHidden = !show
        var bottom = bounds.height - max(safeAreaInsets.bottom, 10)
        if !keyboard.isNull, let w = window {
            let k = convert(keyboard, from: w.screen.coordinateSpace)
            if k.minY < bounds.height, k.height > 60 { bottom = min(bottom, k.minY - 8) }
        }
        let w = min(bounds.width - 24, tools.idealWidth)
        tools.frame = CGRect(x: (bounds.width - w) / 2, y: bottom - 48, width: w, height: 48)
        toolsBottom = bottom
        let inset = bounds.height - bottom + (show ? 64 : 12)
        if scroll.contentInset.bottom != inset {
            scroll.contentInset.bottom = inset
            scroll.verticalScrollIndicatorInsets.bottom = inset
        }
        undoButton.isEnabled = !undoStack.isEmpty
        redoButton.isEnabled = !redoStack.isEmpty
    }

    @objc private func keyboardMoved(_ n: Notification) {
        keyboard = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .null
        let t = (n.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
        UIView.animate(withDuration: t) { self.layoutTools() } completion: { _ in self.showCaret() }
    }

    /// 重排：沒排過的塊量高度、從上到下放好。捲動位置跟著看得到的第一塊走，上面的塊變高時畫面不會跳
    func relayout() {
        guard bounds.width > 60 else { return }
        let s = style
        var anchor: (UUID, CGFloat)?
        if editing == nil, let b = blocks.first(where: { $0.height > 0 && $0.y + $0.height > scroll.contentOffset.y }), scroll.contentOffset.y > bodyTop {
            anchor = (b.id, b.y - scroll.contentOffset.y)
        }
        // 標題
        titleView.textColor = s.theme.text
        titleHint.textColor = s.theme.secondary.withAlphaComponent(0.5)
        titleHint.isHidden = !(titleView.text ?? "").isEmpty
        let th = max(titleView.sizeThatFits(CGSize(width: s.width, height: .greatestFiniteMagnitude)).height, 37)
        titleView.frame = CGRect(x: left, y: 14, width: s.width, height: ceil(th))
        titleHint.frame = CGRect(x: left, y: 14, width: s.width, height: 37)
        let tagsHeight = layoutTags(width: s.width)
        tagRow.frame = CGRect(x: left, y: titleView.frame.maxY + 8, width: s.width, height: tagsHeight)
        bodyTop = tagRow.frame.maxY + 18

        // 內文
        let missing = blocks.filter { $0.item == nil && $0.id != editing }.map { $0.text }
        let web = CardFaces.shared.webSizes(missing, s)
        var y = bodyTop
        var last: CardBlockKind?
        for i in blocks.indices {
            if blocks[i].id == editing {
                let kind = CardText.kind(blocks[i].text)
                y += CardLayout.gap(last, kind, font: s.font)
                blocks[i].y = y
                blocks[i].height = placeEditor(y: y, s)
                last = kind
            } else {
                if blocks[i].item == nil { blocks[i].item = CardLayout.item(blocks[i].text, s, web: web[blocks[i].text]) }
                if case .sketch(let path)? = blocks[i].item?.kind, let ink = inks[path] {        // 正在寫的：高度照畫布
                    let h = ink.height * s.width / CardSketchFile.width
                    blocks[i].item?.height = h
                    blocks[i].item?.size = CGSize(width: s.width, height: h)
                    blocks[i].item?.body = .picture(path)
                }
                let item = blocks[i].item!
                y += CardLayout.gap(last, item.kind, font: s.font)
                blocks[i].y = y
                blocks[i].height = item.height
                last = item.kind
            }
            y += blocks[i].height
        }
        if editing == nil { editor.isHidden = true; editorBack.isHidden = true; preview.isHidden = true }
        hint.isHidden = !blocks.isEmpty
        hint.textColor = s.theme.secondary.withAlphaComponent(0.6)
        hint.frame = CGRect(x: left, y: bodyTop, width: s.width, height: 24)

        // 下面空一塊可以點（接著寫），再下面是出現在哪幾張白板
        let blank: CGFloat = max(180, scroll.bounds.height * 0.3)
        placeTail(CGRect(x: left, y: y + 14, width: s.width, height: blank - 14))
        let fh = layoutFooter(width: s.width)
        let fy = max(y + blank, scroll.bounds.height - fh - 40)
        footer.frame = CGRect(x: left, y: fy, width: s.width, height: fh)
        let total = fy + fh + 24
        content.frame = CGRect(x: 0, y: 0, width: bounds.width, height: total)
        scroll.contentSize = content.frame.size
        if let (id, d) = anchor, let b = blocks.first(where: { $0.id == id }) {
            let to = min(max(0, b.y - d), max(0, total + scroll.contentInset.bottom - scroll.bounds.height))
            if abs(to - scroll.contentOffset.y) > 0.5 { scroll.contentOffset.y = to }
        }
        updateVisible()
        layoutTools()
    }

    private func placeEditor(y: CGFloat, _ s: CardStyle) -> CGFloat {
        let kind = CardText.kind(editor.text)
        let boxed: Bool
        switch kind {
        case .code, .math, .table: boxed = true
        default: boxed = editor.text.hasPrefix("$$") || editor.text.hasPrefix("```")
        }
        let pad: CGFloat = boxed ? 10 : 0
        let w = s.width - pad * 2
        let h = max(ceil(editor.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude)).height), 24)
        editor.isHidden = false
        let f = CGRect(x: left + pad, y: y + pad, width: w, height: h)
        if editor.frame != f { editor.frame = f }
        editorBack.isHidden = !boxed
        editorBack.backgroundColor = s.theme.faint
        var total = h + pad * 2
        editorBack.frame = CGRect(x: left, y: y, width: s.width, height: total)
        if let item = previewItem, CardText.needsWeb(editor.text, kind) {
            preview.isHidden = false
            preview.alpha = item.waiting ? 0.4 : 1
            preview.frame = CGRect(x: left, y: y + total + 8, width: s.width, height: item.height)
            total += item.height + 14
        } else {
            preview.isHidden = true
        }
        return total
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { updateVisible() }

    /// 只有看得到（多一點）的塊有 view
    private func updateVisible() {
        let s = style
        let top = scroll.contentOffset.y - 500, bottom = scroll.contentOffset.y + scroll.bounds.height + 500
        var keep = Set<UUID>()
        var shownSketches = Set<UUID>()
        for b in blocks where b.id != editing && b.y < bottom && b.y + b.height > top {
            guard let item = b.item else { continue }
            if case .sketch(let path) = item.kind, let ink = ink(path) {
                shownSketches.insert(b.id)
                showSketch(b, path, ink, s)
                continue
            }
            keep.insert(b.id)
            let v: CardBlockView
            if let old = views[b.id] { v = old } else {
                v = pool.popLast() ?? CardBlockView()
                views[b.id] = v
                content.insertSubview(v, at: 0)
                v.isHidden = false
            }
            let f = CGRect(x: left, y: b.y, width: s.width, height: b.height)
            if v.frame != f { v.frame = f }
            v.show(item, s)
            v.chosen = b.id == chosen
        }
        for (id, v) in views where !keep.contains(id) {
            views[id] = nil
            v.isHidden = true
            v.removeFromSuperview()
            if pool.count < 12 { pool.append(v) }
        }
        for (id, v) in sketches where !shownSketches.contains(id) {
            sketches[id] = nil
            v.removeFromSuperview()
        }
    }

    // MARK: 手寫塊

    private func ink(_ path: String) -> CardInk? {
        if let i = inks[path] { return i }
        guard let i = CardSketchFile.load(path) else { return nil }
        inks[path] = i
        return i
    }

    private func makeSketch(_ path: String, _ ink: CardInk) -> CardSketchView {
        let v = CardSketchView(path: path, ink: ink)
        v.canvas.overrideUserInterfaceStyle = theme.dark ? .dark : .light        // 黑筆在深色底上自動變白
        v.onBegin = { [weak self] v in self?.sketchBegan(v) }
        v.onChange = { [weak self] v, ink in self?.sketchChanged(v, ink) }
        content.insertSubview(v, at: 0)
        return v
    }

    private func showSketch(_ b: Block, _ path: String, _ ink: CardInk, _ s: CardStyle) {
        let v: CardSketchView
        if let old = sketches[b.id], old.path == path { v = old } else {
            sketches[b.id]?.removeFromSuperview()
            v = makeSketch(path, ink)
            sketches[b.id] = v
        }
        if v.ink != ink { v.put(ink) }
        v.canvas.overrideUserInterfaceStyle = s.theme.dark ? .dark : .light
        v.frame = CGRect(x: left, y: b.y, width: s.width, height: b.height)
        v.backgroundColor = s.theme.faint.withAlphaComponent(s.theme.dark ? 0.045 : 0.028)
        v.chosen = b.id == chosen
    }

    private func placeTail(_ f: CGRect) {
        let k = f.width / CardSketchFile.width
        let v = tail ?? makeSketch(CardSketchFile.newPath(cardID), CardInk(drawing: PKDrawing(), height: f.height / max(k, 0.01)))
        tail = v
        v.canvas.overrideUserInterfaceStyle = theme.dark ? .dark : .light
        v.frame = f
    }

    private func sketchBegan(_ v: CardSketchView) {
        guard let id = sketches.first(where: { $0.value === v })?.key else { return }
        if chosen != id, editing == nil { chosen = id; tools.show(.sketch); layoutTools() }
    }

    private func sketchChanged(_ v: CardSketchView, _ drawn: CardInk) {
        var ink = drawn
        remember()
        if v === tail {
            // 最下面的空白寫了第一筆：變成一塊手寫，下面再放一張新的空白
            guard !ink.drawing.strokes.isEmpty else { return }
            ink.height = max(CardSketchFile.minHeight, ink.drawing.bounds.maxY + 220)       // 留寬一點：接著往下寫還是同一塊，離開時會收掉
            let b = Block(text: CardSketchFile.block(v.path, rev: 1))
            blocks.append(b)
            sketches[b.id] = v
            tail = nil
            if editing != nil { endEditing(true); commitEditing() }
            chosen = b.id
            tools.show(.sketch)
        } else if ink.drawing.bounds.maxY > ink.height - 120 {
            ink.height = ink.drawing.bounds.maxY + 220                 // 快寫到底了：變高
        }
        inks[v.path] = ink
        v.put(ink)
        relayout()
        saveSketch(v.path)
    }

    /// 筆跡停一下再存；存好才把版次加一（白板上的卡片看到版次變了會重畫）
    private func saveSketch(_ path: String, after: Double = 0.7) {
        inkWork[path]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, let ink = self.inks[path] else { return }
            self.inkWork[path] = nil
            CardSketchFile.save(ink, path: path) { [weak self] in self?.bump(path) }
        }
        inkWork[path] = work
        if after <= 0 { work.perform() } else { DispatchQueue.main.asyncAfter(deadline: .now() + after, execute: work) }
    }

    private func bump(_ path: String) {
        guard let i = blocks.firstIndex(where: { $0.text.contains("](" + path + ")") }), let old = CardText.imageLine(blocks[i].text) else { return }
        blocks[i].text = CardSketchFile.block(path, rev: CardSketchFile.rev(old.alt) + 1)
        dirty = true
        saveNow()
    }

    /// 關掉時：手寫塊下面多的空白收掉、還沒存的存起來、擦到一筆都不剩的拿掉
    private func trimSketches() {
        var changed: [String] = []
        for (path, ink) in inks {
            guard let i = blocks.firstIndex(where: { $0.text.contains("](" + path + ")") }) else { continue }
            if ink.drawing.strokes.isEmpty { blocks.remove(at: i); dirty = true; continue }
            let h = max(60, ceil(ink.drawing.bounds.maxY + 20))
            guard abs(h - ink.height) > 1 || inkWork[path] != nil else { continue }
            inkWork[path]?.cancel()
            inkWork[path] = nil
            inks[path]?.height = h
            CardSketchFile.save(CardInk(drawing: ink.drawing, height: h), path: path)
            changed.append(path)
        }
        guard !changed.isEmpty else { return }
        CardSketchFile.flush()
        for path in changed { bump(path) }
    }

    /// 段落之間插一塊空的手寫
    private func insertSketch() {
        let path = CardSketchFile.newPath(cardID)
        let ink = CardInk(drawing: PKDrawing(), height: 220)
        inks[path] = ink
        CardSketchFile.save(ink, path: path)
        insertObject(CardSketchFile.block(path, rev: 1))
    }

    /// 自動測試用：假裝 Pencil 在最下面寫了幾筆
    func drawForTest(_ d: PKDrawing) { tail?.writeForTest(d) }

    /// 現在有幾個塊的 view（自動測試看）
    var liveViews: Int { views.count }

    // MARK: 標籤

    private func layoutTags(width: CGFloat) -> CGFloat {
        tagRow.subviews.forEach { $0.removeFromSuperview() }
        var x: CGFloat = 0, y: CGFloat = 0
        func place(_ b: UIButton) {
            let w = min(b.sizeThatFits(CGSize(width: width, height: 30)).width, width)
            if x > 0, x + w > width { x = 0; y += 36 }
            b.frame = CGRect(x: x, y: y, width: w, height: 30)
            x += w + 8
            tagRow.addSubview(b)
        }
        func button(_ title: String, _ symbol: String?, _ color: UIColor) -> UIButton {
            var c = UIButton.Configuration.filled()
            c.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 13, weight: .medium)]))
            if let s = symbol { c.image = UIImage(systemName: s, withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)); c.imagePadding = 4 }
            c.baseBackgroundColor = color.withAlphaComponent(0.16)
            c.baseForegroundColor = color
            c.cornerStyle = .capsule
            c.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 11, bottom: 5, trailing: 11)
            c.titleLineBreakMode = .byTruncatingTail
            return UIButton(configuration: c)
        }
        for t in card.tags {
            let b = button("#" + t, nil, theme.link)
            b.showsMenuAsPrimaryAction = true
            b.menu = UIMenu(children: [UIAction(title: "拿掉「\(t)」", image: UIImage(systemName: "xmark"), attributes: .destructive) { [weak self] _ in self?.setTag(t, false) }])
            place(b)
        }
        let add = button("標籤", "plus", theme.secondary)
        add.showsMenuAsPrimaryAction = true
        add.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
            guard let self = self else { return done([]) }
            let mine = Set(self.card.tags)
            let old = CardStore.shared.tags.map { $0.name }.prefix(30).map { name in
                UIAction(title: name, state: mine.contains(name) ? .on : .off) { [weak self] _ in self?.setTag(name, !mine.contains(name)) }
            }
            done([UIAction(title: "新標籤…", image: UIImage(systemName: "plus")) { [weak self] _ in self?.askTag() }, UIMenu(options: .displayInline, children: Array(old))])
        }])
        place(add)
        return y + 30
    }

    private func setTag(_ tag: String, _ on: Bool) {
        saveNow()
        CardStore.shared.update(cardID) { c in
            c.tags.removeAll { $0 == tag }
            if on { c.tags.append(tag) }
        }
        relayout()
    }

    private func askTag() {
        let a = UIAlertController(title: "新標籤", message: "一次加好幾個用逗號隔開", preferredStyle: .alert)
        a.addTextField { $0.placeholder = "例如：量子力學" }
        a.addAction(UIAlertAction(title: "取消", style: .cancel))
        a.addAction(UIAlertAction(title: "加上", style: .default) { [weak self, weak a] _ in
            for t in (a?.textFields?.first?.text ?? "").components(separatedBy: CharacterSet(charactersIn: ",，、#")) {
                let tag = t.trimmingCharacters(in: .whitespaces)
                if !tag.isEmpty { self?.setTag(tag, true) }
            }
        })
        Presenter.present(a)
    }

    // MARK: 最下面：出現在哪幾張白板

    private func layoutFooter(width: CGFloat) -> CGFloat {
        footer.subviews.forEach { $0.removeFromSuperview() }
        guard let boards = boards else { return 0 }
        let line = UIView(frame: CGRect(x: 0, y: 0, width: width, height: 1))
        line.backgroundColor = theme.border.withAlphaComponent(0.6)
        footer.addSubview(line)
        let label = UILabel(frame: CGRect(x: 0, y: 14, width: width, height: 18))
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = theme.secondary
        label.text = boards.isEmpty ? "還沒放到任何白板上" : "出現在 \(boards.count) 張白板"
        footer.addSubview(label)
        var y: CGFloat = 40
        for meta in boards {
            var c = UIButton.Configuration.gray()
            c.title = meta.title
            c.image = UIImage(systemName: "rectangle.on.rectangle.angled")
            c.imagePadding = 8
            c.titleLineBreakMode = .byTruncatingTail
            c.baseForegroundColor = theme.text
            let b = UIButton(configuration: c, primaryAction: UIAction { [weak self] _ in
                self?.finish()
                self?.onOpenBoard?(meta)
            })
            b.contentHorizontalAlignment = .leading
            b.frame = CGRect(x: 0, y: y, width: min(width, 420), height: 40)
            footer.addSubview(b)
            y += 48
        }
        return y
    }

    // MARK: 點

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let v = touch.view else { return true }
        if touch.type == .pencil {                              // Pencil 在手寫塊上是寫字，不是點
            var up: UIView? = v
            while let u = up { if u is CardSketchView { return false }; up = u.superview }
        }
        return !(v is UIControl) && !v.isDescendant(of: editor) && !v.isDescendant(of: titleView)
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) { tap(at: g.location(in: content)) }

    func tap(at p: CGPoint) {
        if p.y < bodyTop - 6 { _ = commitEditing(); titleView.becomeFirstResponder(); return }
        // 點到哪一塊（塊和塊之間的空隙算上面那一塊）
        guard let i = blocks.lastIndex(where: { p.y >= $0.y - 6 }), p.y < blocks[i].y + blocks[i].height + 8 else {
            if p.y < footer.frame.minY { writeAtEnd() }
            return
        }
        let b = blocks[i]
        guard b.id != editing else { return }
        switch b.item?.kind {
        case .link(let title, let url)?:
            let r = CardLayout.linkRect(title, in: CGRect(x: left, y: b.y, width: style.width, height: b.height), style)
            if r.contains(p) { open(url) } else { choose(b.id) }
        case .image?, .sketch?, .rule?:
            choose(b.id)
        case .list?:
            if p.x < left + 26, toggleTodo(b.id, at: p) { return }
            edit(b.id, at: CGPoint(x: p.x - left, y: p.y - b.y))
        default:
            edit(b.id, at: CGPoint(x: p.x - left, y: p.y - b.y))
        }
    }

    /// 點待辦前面的框框：打勾／取消（用每一行排出來的高度找是哪一行）
    private func toggleTodo(_ id: UUID, at p: CGPoint) -> Bool {
        guard let i = blocks.firstIndex(where: { $0.id == id }), blocks[i].text.contains("[") else { return false }
        var lines = blocks[i].text.components(separatedBy: "\n")
        var y = blocks[i].y
        for k in lines.indices {
            guard let m = CardText.listMarker(lines[k]), m.indent == 0 else {
                y += CardLayout.measure(CardLayout.display(lines[k], .list, style), width: style.width).height
                continue
            }
            let h = CardLayout.measure(CardLayout.display(lines[k], .list, style), width: style.width).height + (k > 0 ? style.font * 0.2 : 0)
            if p.y < y + h {
                guard m.marker.contains("[") else { return false }
                remember()
                lines[k] = m.marker.contains("[ ]") ? lines[k].replacingFirst("[ ]", "[x]") : lines[k].replacingFirst("[x]", "[ ]").replacingFirst("[X]", "[ ]")
                blocks[i].text = lines.joined(separator: "\n")
                blocks[i].item = nil
                changedSomething()
                relayout()
                return true
            }
            y += h
        }
        return false
    }

    private func open(_ url: String) {
        if let source = CardSource(url) {
            finish()
            onOpenSource?(source)
        } else if let u = URL(string: url) {
            UIApplication.shared.open(u)
        }
    }

    private func choose(_ id: UUID?) {
        if id != nil { endEditing(true); _ = commitEditing() }
        guard chosen != id else { return }
        chosen = id
        var mode = CardToolbar.Mode.object
        if let b = blocks.first(where: { $0.id == id }), case .sketch = CardText.kind(b.text) { mode = .sketch }
        tools.show(id == nil ? .text : mode)
        updateVisible()
        layoutTools()
    }

    /// 最下面的空白：接著寫新的一段
    func writeAtEnd() {
        _ = commitEditing()
        choose(nil)
        if let b = blocks.last, b.text.isEmpty { edit(b.id, caret: 0); return }
        let b = Block(text: "")
        blocks.append(b)
        edit(b.id, caret: 0)
    }

    // MARK: 打字

    func edit(_ id: UUID, at point: CGPoint) {
        startEditing(id)
        layoutIfNeeded()
        let p = CGPoint(x: point.x - (editor.frame.minX - left), y: point.y - (editorBack.isHidden ? 0 : 10))
        if let pos = editor.closestPosition(to: p) { editor.selectedTextRange = editor.textRange(from: pos, to: pos) }
        showCaret()
    }

    func edit(_ id: UUID, caret: Int) {
        startEditing(id)
        editor.selectedRange = NSRange(location: min(max(caret, 0), (editor.text as NSString).length), length: 0)
        showCaret()
    }

    private func startEditing(_ id: UUID) {
        if editing != id { commitEditing() }
        chosen = nil
        guard let i = blocks.firstIndex(where: { $0.id == id }) else { return }
        editing = id
        typed = now
        tools.show(.text)
        previewItem = nil
        editor.tintColor = theme.link
        editor.text = blocks[i].text
        highlight()
        blocks[i].item = nil
        if CardText.needsWeb(blocks[i].text, CardText.kind(blocks[i].text)) { refreshPreview() }
        relayout()
        if !editor.isFirstResponder { editor.becomeFirstResponder() }
    }

    /// 打完的這一塊收好：貼進來的好幾段拆開、空的拿掉
    @discardableResult
    private func commitEditing() -> Bool {
        guard let id = editing else { return false }
        editing = nil
        previewWork?.cancel()
        previewItem = nil
        guard let i = blocks.firstIndex(where: { $0.id == id }) else { return true }
        let text = CardEdit.closed(editor.text)
        let parts = CardText.blocks(text)
        if parts.count == 1 {
            blocks[i].text = parts[0]
            blocks[i].item = nil
        } else {
            blocks.replaceSubrange(i ... i, with: parts.map { Block(text: $0) })
        }
        relayout()
        return true
    }

    /// 上色（記號變淡、粗體看得到粗）。注音打到一半不動
    private func highlight() {
        guard editor.markedTextRange == nil else { return }
        let s = style
        let source = CardLayout.source(editor.text, CardText.kind(editor.text), s)
        guard source.string == editor.text else { return }
        let storage = editor.textStorage
        storage.beginEditing()
        source.enumerateAttributes(in: NSRange(location: 0, length: source.length)) { a, r, _ in storage.setAttributes(a, range: r) }
        storage.endEditing()
        if source.length == 0 || editor.selectedRange.location >= source.length {
            var a = CardLayout.attributes([], font: s.font, bold: false, color: s.theme.text, theme: s.theme, paragraph: CardLayout.paragraph(s.font))
            if source.length > 0 { a = source.attributes(at: source.length - 1, effectiveRange: nil) }
            editor.typingAttributes = a
        }
    }

    private func refreshPreview() {
        previewWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.editing != nil else { return }
            let text = CardEdit.closed(self.editor.text)
            let kind = CardText.kind(text)
            guard CardText.needsWeb(text, kind) else {
                if self.previewItem != nil { self.previewItem = nil; self.relayout() }
                return
            }
            let s = self.style
            guard let size = CardFaces.shared.webSizes([text], s)[text] else { return }       // 排好了 webReady 會再叫一次
            let item = CardLayout.item(text, s, web: size)
            self.previewItem = item
            self.preview.show(item, s)
            self.relayout()
        }
        previewWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (previewItem == nil ? 0.05 : 0.4), execute: work)
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        if textView === titleView { commitEditing(); chosen = nil; typed = now; updateVisible(); layoutTools() }
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        if textView === titleView { saveNow(); CardStore.shared.settleName(cardID) } else if editing != nil, !titleView.isFirstResponder {
            DispatchQueue.main.async { [weak self] in
                guard let self = self, !self.editor.isFirstResponder else { return }
                self.commitEditing()
                self.saveNow()
            }
        }
    }

    func textViewDidChange(_ textView: UITextView) {
        changedSomething()
        rememberTyping()
        if textView === titleView {
            if titleView.markedTextRange == nil, titleView.text.contains("\n") { titleView.text = titleView.text.replacingOccurrences(of: "\n", with: " ") }
            relayout()
            return
        }
        guard let id = editing, let i = blocks.firstIndex(where: { $0.id == id }) else { return }
        blocks[i].text = editor.text
        highlight()
        if CardText.needsWeb(editor.text, CardText.kind(editor.text)) || previewItem != nil { refreshPreview() }
        relayout()
        showCaret()
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        if textView.markedTextRange != nil { return true }                 // 注音選字中按 Return 是確定，不是換段
        if textView === titleView {
            guard text == "\n" else { return true }
            saveNow()
            if let b = blocks.first, !(CardText.kind(b.text).isObject) { edit(b.id, caret: 0) } else {
                let b = Block(text: "")
                blocks.insert(b, at: 0)
                edit(b.id, caret: 0)
            }
            return false
        }
        if text == "\n" { return returnKey(range) }
        if text.isEmpty, range.length == 1, range.location + 1 == textView.selectedRange.location, textView.selectedRange.length == 0,
           let r = CardEdit.markerBefore(textView.text, caret: textView.selectedRange.location) {
            apply(((textView.text as NSString).replacingCharacters(in: r, with: ""), NSRange(location: r.location, length: 0)))
            return false
        }
        if text.isEmpty, range.length == 0, range.location == 0 { mergeBack(); return false }
        return true
    }

    /// 換掉整塊的字（格式按鈕、自動接條列）
    private func apply(_ r: CardEdit.Result) {
        remember()
        editor.text = r.text
        editor.selectedRange = r.range
        textViewDidChange(editor)
    }

    private func returnKey(_ range: NSRange) -> Bool {
        guard let id = editing, let i = blocks.firstIndex(where: { $0.id == id }) else { return true }
        let ns = editor.text as NSString
        switch CardEdit.onReturn(editor.text, range) {
        case .ignore: return false
        case .newline(let head):
            if head.isEmpty { return true }
            apply((ns.replacingCharacters(in: range, with: "\n" + head), NSRange(location: range.location + 1 + (head as NSString).length, length: 0)))
        case .replace(let text, let caret):
            apply((text, NSRange(location: caret, length: 0)))
        case .split(let before, let after):
            remember()
            var new = Block(text: after)
            let rest = CardText.blocks(after)
            // 條列中間結束：後面剩的另外一塊，中間放一個空的段落
            if case .list = CardText.kind(editor.text), !rest.isEmpty { blocks.insert(contentsOf: rest.map { Block(text: $0) }, at: i + 1); new = Block(text: "") }
            blocks[i].text = before
            editor.text = before
            blocks.insert(new, at: i + 1)
            if before.isEmpty { editing = nil; blocks.remove(at: i) }
            changedSomething()
            edit(new.id, caret: 0)
        }
        return false
    }

    /// 在最前面按退格：接回上一段（上一塊是圖就選起來）
    private func mergeBack() {
        guard let id = editing, let i = blocks.firstIndex(where: { $0.id == id }) else { return }
        guard i > 0 else {
            if editor.text.isEmpty { titleView.becomeFirstResponder() }
            return
        }
        let before = blocks[i - 1]
        let kind = CardText.kind(before.text)
        let text = editor.text ?? ""
        remember()
        if kind.isObject || kind == .code || kind == .math || kind == .table {
            if text.isEmpty { editing = nil; blocks.remove(at: i); changedSomething() }
            if kind.isObject { choose(before.id) } else { edit(before.id, caret: (before.text as NSString).length) }
            return
        }
        var rest = text
        if let h = CardText.headingLevel(text) { rest = String(text.dropFirst(h + 1)) } else if CardText.listMarker(text) != nil { rest = "\n" + text }
        let caret = (before.text as NSString).length
        blocks[i - 1].text = before.text + rest
        blocks[i - 1].item = nil
        editing = nil
        blocks.remove(at: i)
        changedSomething()
        edit(before.id, caret: caret)
    }

    /// 貼上：圖片放成一塊；有好幾段的字直接拆成好幾塊
    private func pasteSmart() -> Bool {
        let board = UIPasteboard.general
        if board.hasImages, !board.hasStrings, let image = board.image { insertImages([image]); return true }
        guard let text = ClipboardText.listAwareString() ?? board.string, !text.isEmpty else { return false }
        insert(text)
        return true
    }

    func insert(_ text: String) {
        guard let id = editing, let i = blocks.firstIndex(where: { $0.id == id }) else { return }
        remember()
        let r = editor.selectedRange
        let clean = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\u{00A0}", with: " ")
        let all = (editor.text as NSString).replacingCharacters(in: r, with: clean)
        let caret = r.location + (clean as NSString).length
        let parts = CardText.split(CardEdit.closed(all))
        changedSomething()
        guard parts.count > 1 else {
            editor.text = all
            editor.selectedRange = NSRange(location: caret, length: 0)
            textViewDidChange(editor)
            return
        }
        let new = parts.map { Block(text: $0.text) }
        editing = nil
        blocks.replaceSubrange(i ... i, with: new)
        let k = parts.lastIndex { $0.start <= caret } ?? parts.count - 1
        if CardText.kind(parts[k].text).isObject { relayout(); choose(new[k].id) } else { edit(new[k].id, caret: caret - parts[k].start) }
    }

    private func showCaret() {
        guard editing != nil, editor.isFirstResponder, let r = editor.selectedTextRange else { return }
        var c = content.convert(editor.caretRect(for: r.end), from: editor)
        guard c.minY.isFinite, c.height < 200 else { return }
        c = CGRect(x: 0, y: c.minY - 30, width: 10, height: c.height + 60)
        scroll.scrollRectToVisible(c, animated: false)
    }

    private func key(_ name: String) {
        switch name {
        case "undo": undo()
        case "redo": redo()
        case "done": endEditing(true); commitEditing(); saveNow()
        case "up", "down":
            guard let id = editing, let i = blocks.firstIndex(where: { $0.id == id }) else {
                if name == "down", titleView.isFirstResponder { if let b = blocks.first { step(to: b, end: false) } else { writeAtEnd() } }
                return
            }
            let k = i + (name == "up" ? -1 : 1)
            if k < 0 { titleView.becomeFirstResponder(); return }
            guard k < blocks.count else { return }
            step(to: blocks[k], end: name == "up")
        case "tab", "untab":
            guard editing != nil else { return }
            if CardText.listMarker(editor.text) != nil { apply(CardEdit.indent(editor.text, editor.selectedRange, out: name == "untab")) }
            else if name == "tab" { apply(((editor.text as NSString).replacingCharacters(in: editor.selectedRange, with: "    "), NSRange(location: editor.selectedRange.location + 4, length: 0))) }
        case "bold": tool(.wrap("**"))
        case "italic": tool(.wrap("*"))
        case "underline": tool(.wrap("++"))
        case "mark": tool(.wrap("=="))
        default: break
        }
    }

    private func step(to b: Block, end: Bool) {
        if CardText.kind(b.text).isObject { choose(b.id) } else { edit(b.id, caret: end ? (b.text as NSString).length : 0) }
    }

    // MARK: 工具列

    private func tool(_ t: CardToolbar.Tool) {
        switch t {
        case .done: endEditing(true); commitEditing(); choose(nil); saveNow()
        case .photo: pickPhotos()
        case .paste: if editing != nil { _ = pasteSmart() }
        case .delete, .up, .down: changeBlock(t)
        case .rule: insertObject("---")
        case .sketch: insertSketch()
        case .pen(let p):
            CardPen.current = p
            for v in sketches.values { v.canvas.tool = p.tool }
            tail?.canvas.tool = p.tool
            tools.refreshPen()
        case .source: pickSource()
        case .url: askURL()
        case .insert(let text, let caret):
            guard editing != nil else { return }
            if editor.text.isEmpty { apply((text, NSRange(location: caret, length: 0))) } else {
                let b = Block(text: text)
                let at = (blocks.firstIndex { $0.id == editing } ?? blocks.count - 1) + 1
                remember()
                blocks.insert(b, at: at)
                changedSomething()
                edit(b.id, caret: caret)
            }
        case .wrap(let token):
            guard editing != nil else { return }
            apply(CardEdit.wrap(editor.text, editor.selectedRange, token))
        case .heading(let n):
            guard editing != nil else { return }
            apply(CardEdit.heading(editor.text, editor.selectedRange, n))
        case .list(let s):
            guard editing != nil else { return }
            apply(CardEdit.toggleList(editor.text, editor.selectedRange, s))
        }
    }

    /// 上移、下移、刪除（正在打字的那塊或選到的圖）
    private func changeBlock(_ t: CardToolbar.Tool) {
        guard let id = editing ?? chosen, let i = blocks.firstIndex(where: { $0.id == id }) else { return }
        remember()
        switch t {
        case .delete:
            editing = nil
            chosen = nil
            endEditing(true)
            blocks.remove(at: i)
        case .up where i > 0: blocks.swapAt(i, i - 1)
        case .down where i < blocks.count - 1: blocks.swapAt(i, i + 1)
        default: return
        }
        changedSomething()
        UIView.animate(withDuration: 0.22) { self.relayout() }
        if editing != nil { showCaret() }
    }

    /// 放一塊圖、分隔線：正在打字的那塊後面，不然最後面
    func insertObject(_ text: String, at given: Int? = nil) {
        let id = given == nil ? editing ?? chosen : nil
        remember()
        var at = min(given ?? blocks.count, blocks.count)
        if let id = id, let i = blocks.firstIndex(where: { $0.id == id }) {
            at = i + 1
            if editing == id, editor.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { editing = nil; blocks.remove(at: i); at = i }
        }
        let b = Block(text: text)
        blocks.insert(b, at: at)
        changedSomething()
        relayout()
        choose(b.id)
    }

    private func pickPhotos() {
        // 選照片的畫面一出來就不算在打字了：先記好要放在第幾塊
        var at: Int?
        if let id = editing ?? chosen, let i = blocks.firstIndex(where: { $0.id == id }) { at = blocks[i].text.isEmpty ? i : i + 1 }
        let p = CardPhotoPicker { [weak self] images in self?.insertImages(images, at: at); self?.picker = nil }
        picker = p
        Presenter.present(p.controller)
    }

    // MARK: 出處、網址

    private var placeHere: Int? {
        guard let id = editing ?? chosen, let i = blocks.firstIndex(where: { $0.id == id }) else { return nil }
        return blocks[i].text.isEmpty ? i : i + 1
    }

    /// 選筆記本、選頁 → 一條可以點的出處
    private func pickSource() {
        guard let library = CardNav.shared.library else { return }
        let at = placeHere
        let vc = UIHostingController(rootView: CardSourceSheet(library: library) { [weak self] source, label in
            self?.insertObject("[\(label)](\(source.url))", at: at)
        })
        vc.modalPresentationStyle = .formSheet
        Presenter.present(vc)
    }

    private func askURL() {
        let at = placeHere
        let a = UIAlertController(title: "放一個網址", message: nil, preferredStyle: .alert)
        a.addTextField { $0.placeholder = "https://…"; $0.keyboardType = .URL; $0.autocapitalizationType = .none
            if UIPasteboard.general.hasURLs { $0.text = UIPasteboard.general.url?.absoluteString } }
        a.addTextField { $0.placeholder = "顯示的名稱（可以空著）" }
        a.addAction(UIAlertAction(title: "取消", style: .cancel))
        a.addAction(UIAlertAction(title: "放上去", style: .default) { [weak self, weak a] _ in
            var url = (a?.textFields?[0].text ?? "").trimmingCharacters(in: .whitespaces)
            guard !url.isEmpty else { return }
            if !url.contains(":") { url = "https://" + url }
            url = url.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29").replacingOccurrences(of: " ", with: "%20")
            let name = (a?.textFields?[1].text ?? "").trimmingCharacters(in: .whitespaces)
            self?.insertObject("[\(Self.linkText(name.isEmpty ? URL(string: url)?.host() ?? url : name))](\(url))", at: at)
        })
        Presenter.present(a)
    }

    static func linkText(_ s: String) -> String { s.replacingOccurrences(of: "[", with: "［").replacingOccurrences(of: "]", with: "］") }

    func insertImages(_ images: [UIImage], at: Int? = nil) {
        for (k, image) in images.enumerated() {
            guard let path = CardFiles.saveImage(image, card: cardID) else { return }    // 寫不進去：Store 已經跳警告
            insertObject("![](\(path))", at: at.map { $0 + k })
        }
    }

    // MARK: 上一步

    private struct Snap: Equatable { var title: String; var texts: [String]; var inks: [String: CardInk] }
    private var undoStack: [Snap] = []
    private var redoStack: [Snap] = []
    private var lastTyping = Date.distantPast
    private var typed: Snap?                              // 這一陣打字之前的樣子

    private var now: Snap { Snap(title: titleView.text ?? "", texts: blocks.map { $0.text }.filter { !$0.isEmpty }, inks: inks) }

    /// 改之前記一份（跟上一份一樣就不記）
    private func remember() {
        let s = now
        typed = s
        push(s)
    }

    private func push(_ s: Snap) {
        if undoStack.last != s { undoStack.append(s) }
        if undoStack.count > 80 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    /// 打字：停 1.2 秒以上算新的一步
    private func rememberTyping() {
        let t = Date()
        if t.timeIntervalSince(lastTyping) > 1.2, let s = typed { push(s) }
        lastTyping = t
        DispatchQueue.main.async { [weak self] in guard let self = self else { return }; self.typed = self.now }
    }

    func undo() {
        let s = now
        while let u = undoStack.popLast() {
            if u != s { redoStack.append(s); restore(u); return }
        }
        layoutTools()
    }

    func redo() {
        guard let r = redoStack.popLast() else { return }
        undoStack.append(now)
        restore(r)
    }

    private func restore(_ s: Snap) {
        editing = nil
        chosen = nil
        editor.resignFirstResponder()
        titleView.text = s.title
        // 沒變的塊沿用（不用重量、不會閃）
        var old = blocks
        blocks = s.texts.map { t in
            if let k = old.firstIndex(where: { $0.text == t }) { return old.remove(at: k) }
            return Block(text: t)
        }
        typed = s
        for (path, ink) in s.inks where inks[path] != ink {      // 筆跡也回去（之後才讀進來的不動）
            inks[path] = ink
            saveSketch(path)
        }
        changedSomething()
        relayout()
    }

    /// 新卡片：直接打標題
    func focusTitle() { titleView.becomeFirstResponder() }

    /// 自動測試用：打字（跟真的鍵盤走一樣的檢查）
    func typeForTest(_ text: String) {
        for c in text {
            let r = editor.selectedRange
            if textView(editor, shouldChangeTextIn: r, replacementText: String(c)) {
                editor.insertText(String(c))
            }
        }
    }
}

extension String {
    func replacingFirst(_ a: String, _ b: String) -> String {
        guard let r = range(of: a) else { return self }
        return replacingCharacters(in: r, with: b)
    }
}

// MARK: - 下面浮著的工具列（放不下可以左右滑）

final class CardToolbar: UIView {
    enum Tool {
        case done, photo, paste, delete, up, down, rule, source, url, sketch, pen(CardPen)
        case wrap(String), heading(Int), list(CardEdit.ListStyle), insert(String, caret: Int)
    }
    enum Mode { case text, object, sketch }
    var act: ((Tool) -> Void)?
    private let back = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private let done = UIButton(type: .system)
    private var mode: Mode?
    private(set) var idealWidth: CGFloat = 400

    init() {
        super.init(frame: .zero)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 3)
        back.clipsToBounds = true
        addSubview(back)
        back.contentView.addSubview(scroll)
        scroll.showsHorizontalScrollIndicator = false
        scroll.addSubview(stack)
        stack.axis = .horizontal
        done.setTitle("完成", for: .normal)
        done.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        done.addAction(UIAction { [weak self] _ in self?.act?(.done) }, for: .touchUpInside)
        back.contentView.addSubview(done)
        show(.text)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ m: Mode) {
        guard mode != m else { return }
        mode = m
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        func add(_ symbol: String, _ label: String, _ tool: Tool? = nil, menu: UIMenu? = nil) {
            let b = UIButton(type: .system)
            b.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)), for: .normal)
            b.accessibilityLabel = label
            b.tintColor = .label
            if let t = tool { b.addAction(UIAction { [weak self] _ in self?.act?(t) }, for: .touchUpInside) }
            if let m = menu { b.menu = m; b.showsMenuAsPrimaryAction = true }
            b.widthAnchor.constraint(equalToConstant: 42).isActive = true
            b.heightAnchor.constraint(equalToConstant: 48).isActive = true
            stack.addArrangedSubview(b)
        }
        func item(_ title: String, _ symbol: String, _ tool: Tool) -> UIAction {
            UIAction(title: title, image: UIImage(systemName: symbol)) { [weak self] _ in self?.act?(tool) }
        }
        if m == .text {
            add("textformat.size", "標題", menu: UIMenu(children: [
                item("大標題", "1.square", .heading(1)), item("標題", "2.square", .heading(2)), item("小標題", "3.square", .heading(3)), item("內文", "text.alignleft", .heading(0))]))
            add("bold", "粗體", .wrap("**"))
            add("highlighter", "螢光筆", .wrap("=="))
            add("underline", "底線", .wrap("++"))
            add("list.bullet", "條列", .list(.bullet))
            add("list.number", "編號", .list(.number))
            add("checklist", "待辦", .list(.todo))
            add("text.quote", "引用", .list(.quote))
            add("function", "數學式", menu: UIMenu(children: [
                item("一行裡的式子 $…$", "x.squareroot", .wrap("$")), item("獨立一行的式子 $$", "sum", .insert("$$\n\n$$", caret: 3))]))
            add("photo", "圖片", .photo)
            add("plus", "插入", menu: UIMenu(children: [
                item("表格", "tablecells", .insert("| 欄位一 | 欄位二 |\n|---|---|\n|  |  |", caret: 2)),
                item("手寫", "scribble.variable", .sketch),
                item("課本的某一頁…", "book", .source),
                item("網址…", "link", .url),
                item("程式碼", "curlybraces", .insert("```\n\n```", caret: 4)),
                item("分隔線", "minus", .rule)]))
            add("doc.on.clipboard", "貼上", .paste)
        }
        pens = []
        if m == .sketch {
            for p in CardPen.allCases {
                add(p.symbol, p.name, .pen(p))
                if let b = stack.arrangedSubviews.last as? UIButton { pens.append((p, b)) }
            }
            refreshPen()
        }
        add("arrow.up", "上移", .up)
        add("arrow.down", "下移", .down)
        add("trash", "刪掉這一塊", .delete)
        idealWidth = CGFloat(stack.arrangedSubviews.count) * 42 + 16 + 64
        setNeedsLayout()
    }

    private var pens: [(CardPen, UIButton)] = []

    func refreshPen() {
        for (p, b) in pens {
            let on = p == CardPen.current
            b.tintColor = p == .black ? .label : p.color
            b.backgroundColor = on ? UIColor.label.withAlphaComponent(0.13) : .clear
            b.layer.cornerRadius = 12
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        back.frame = bounds
        back.layer.cornerRadius = bounds.height / 2
        done.frame = CGRect(x: bounds.width - 66, y: 0, width: 58, height: bounds.height)
        scroll.frame = CGRect(x: 10, y: 0, width: bounds.width - 78, height: bounds.height)
        let w = CGFloat(stack.arrangedSubviews.count) * 42
        stack.frame = CGRect(x: 0, y: 0, width: w, height: bounds.height)
        scroll.contentSize = CGSize(width: w, height: bounds.height)
    }
}

/// 選照片
@MainActor
final class CardPhotoPicker: NSObject, PHPickerViewControllerDelegate {
    let controller: PHPickerViewController
    private let done: ([UIImage]) -> Void

    init(done: @escaping ([UIImage]) -> Void) {
        self.done = done
        var c = PHPickerConfiguration()
        c.filter = .images
        c.selectionLimit = 10
        c.preferredAssetRepresentationMode = .compatible
        controller = PHPickerViewController(configuration: c)
        super.init()
        controller.delegate = self
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard !results.isEmpty else { done([]); return }
        Task { @MainActor in
            var out: [UIImage] = []
            for r in results {
                let image: UIImage? = await withCheckedContinuation { c in
                    r.itemProvider.loadDataRepresentation(forTypeIdentifier: "public.image") { data, _ in
                        c.resume(returning: data.flatMap { UIImage(data: $0) }?.cardSized)
                    }
                }
                if let i = image { out.append(i) }
            }
            done(out)
        }
    }
}

extension UIImage {
    /// 照片太大：縮到最長邊 2400 像素、方向轉正
    fileprivate var cardSized: UIImage {
        let long = max(size.width, size.height) * scale
        let k = min(1, 2400 / max(long, 1))
        guard k < 1 || imageOrientation != .up else { return self }
        let to = CGSize(width: (size.width * scale * k).rounded(), height: (size.height * scale * k).rounded())
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        return UIGraphicsImageRenderer(size: to, format: f).image { _ in draw(in: CGRect(origin: .zero, size: to)) }
    }
}
