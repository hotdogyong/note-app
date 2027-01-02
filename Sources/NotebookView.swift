import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import PencilKit
import ObjectiveC
import PDFKit
import UniformTypeIdentifiers
import WebKit
import AVFoundation

// NotebookView.swift：NotebookView：筆記本的 UIKit 主體（捲動、縮放、手勢、復原、選取、文字、圖片、截圖、貼上）
// （筆記 App 的一部分；版本號與檔案清單在 ContentView.swift 開頭）

// MARK: - 5. 筆記本主體（UIKit）：上下捲動、縮放、拉動新增、工具列

final class NotebookView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate, PKToolPickerObserver,
                          UIPencilInteractionDelegate {
    let model: NotebookModel
    let toolPicker = NotebookView.makeToolPicker()

    let outer = PalmScrollView()             // v12.16.2：寫字時手掌碰到不捲動
    private let container = UIView()
    private let topPull = PullIndicator(text: "拉動以在最前面增加頁面", width: 200)
    private let bottomPull = PullIndicator(text: "拉動以增加頁面", width: 160)
    private let holdTracker = PencilHoldTracker()
    private var rowViews: [UUID: PageRowView] = [:]
    private(set) var pageViews: [UUID: NotePageView] = [:]
    private(set) var shapeEditor: SelectionEditorView?
    var packPeek: PackPeek?                            // 收起來的東西正在原地看（v12.19.0；BoardPack.swift）
    var stashShield: UIView?                           // 正在收進子白板：這段時間擋著觸控（v12.18.0；BoardStash.swift）
    let history = UndoManager()                         // 這本筆記本的復原紀錄（雙指、三指點、工具列都用它）
    static var clipboard: [PKStroke] = []               // 剪貼簿：所有筆記本共用
    static var textClipboard: TextBox?                  // 剪貼簿裡的文字方塊（跟筆跡二選一）
    static var imageClipboard: UIImage?                 // App 裡拷貝的圖片
    // 套索一起拷貝的圖片、文字方塊（v12.9.2）：跟 clipboard 的筆跡一起貼上
    static var clipImages: [(box: ImageBox, image: UIImage)] = []
    static var clipTexts: [TextBox] = []
    static var clipPage: UUID?                          // 從哪一頁拷貝的：收起來的小標籤，裡面的圖檔要去那裡拿（v12.19.0）
    static var clipLinks: [BoxLink] = []                // 兩頭都拷貝到的連線（v12.18.0；以前貼上之後線就不見了）
    static var hasClipboard: Bool {
        !clipboard.isEmpty || textClipboard != nil || imageClipboard != nil || !clipImages.isEmpty || !clipTexts.isEmpty
    }
    static func clearMixedClipboard() {
        clipImages = []
        clipTexts = []
        clipLinks = []
    }
    /// App 自己最後一次寫系統剪貼簿（或拷貝筆跡）時的編號；系統剪貼簿比這個新，代表是從別的地方拷貝的（例如截圖）
    static var ownPasteboardChange = -1
    static var clipboardScale: CGFloat = 1              // 拷貝來源頁面的大小比例（貼到不同大小的頁面時換算）
    private let dismissTap = UITapGestureRecognizer()
    private let textTap = UITapGestureRecognizer()           // 手指點兩下：新增文字方塊
    private let selectPress = UILongPressGestureRecognizer()
    // 自己的套索：圈完直接出現選取框（有旋轉、縮放、顏色等）
    private let lassoPan = UIPanGestureRecognizer()
    private let lassoLayer = CAShapeLayer()
    private var lassoPoints: [CGPoint] = []
    private(set) var lassoMode = false
    // 螢光筆停住：先畫一條預覽直線，放開後再用真正畫完的那一筆拉直
    private var pendingMarkerLine: (pageID: UUID, a: CGPoint, b: CGPoint)?
    private let markerGuide = CAShapeLayer()
    private var lastTool: PKTool = PKInkingTool(.pen, color: .white, width: 3)

    private(set) var zoom: CGFloat = 1
    private var focusRow = 0
    private var sharedInPageX: CGFloat = 0     // 放大時，各列主頁共用的水平位置
    private var rowSpans: [(top: CGFloat, bottom: CGFloat)] = []   // 每一列的上下緣（v12.17.69：幾百頁的書捲動時不用一列一列找）
    private var lastWidth: CGFloat = 0
    private var pendingTopAdd = false
    private var pendingBottomAdd = false
    private var startedAtTop = false          // 開始拖的時候已經在最上面
    private var startedAtBottom = false       // 開始拖的時候已經在最下面

    // 縮放：記住手指下方是哪一頁的哪個位置，縮放時一直把它留在手指下方
    private var isPinching = false
    private var pinchStartZoom: CGFloat = 1
    private var zoomAnchors: [(UUID, Int, CGFloat)] = []
    private var zoomVerticalAnchor: (UUID, CGFloat)?

    let margin: CGFloat = 24
    let rowGap: CGFloat = 28
    let topInset: CGFloat = 20
    let bottomInset: CGFloat = 140             // 留空間給底部工具列
    let pullThreshold: CGFloat = 130           // 拉動新增的距離；數字越大越不容易誤觸
    let pullMaxVelocity: CGFloat = 0.8         // 放手時速度要低於這個值（甩過去不算）
    /// 在最近刪除裡打開的筆記本（v12.6）：只能看，不能寫、不能改
    var readOnly: Bool { model.meta.deletedAt != nil }

    // MARK: 便利貼（v12.15.11，使用者：課本頁面空間不夠）

    static let stickyFill: [Double] = [1.0, 0.9, 0.45]

    /// 長按空白處的「便利貼」：黃底的方塊，直接開始打字
    func createSticky(at p: CGPoint) {
        createText(at: p)
        guard let tv = activeText, tv.box.text.isEmpty else { return }
        let k = pageScaleFactor(model.page(tv.pageID)?.spec ?? PageSpec())
        updateActive { box in
            box.sticky = true
            box.fill = Self.stickyFill
            box.fillMode = 0
            box.shape = 1
            box.rgba = [0.12, 0.12, 0.12, 1]
            box.fixedWidth = 200 * k
        }
        if let tv = activeText {
            tv.placeCursor(at: tv.convert(CGPoint(x: tv.bounds.midX, y: tv.bounds.midY), to: self), from: self)
            textEditingChanged(tv)
        }
    }

    /// 文字工具列的便利貼鈕（v12.17.12 改成開關，使用者：變成便利貼後沒辦法變回來）：
    /// 一般方塊 → 便利貼（記住原本的外框、顏色、寬度）；便利貼 → 變回一般方塊（還原；沒記到就用預設的樣子）
    func toggleSticky() {
        guard let tv = activeText else { return }
        if tv.box.sticky == true {
            let dark = model.page(tv.pageID)?.isDarkBackground ?? true
            let plainRGBA = TextDefaults.rgba(model.meta.id) ?? defaultTextRGBA(pdf: !dark)
            let style = TextStyleDefault.load(dark: dark)
            updateActive { box in
                box.sticky = nil
                box.folded = nil
                if let look = box.lookBeforeSticky {
                    box.fill = look.fill
                    box.fillMode = look.fillMode
                    box.shape = look.shape
                    box.rgba = look.rgba
                    box.fixedWidth = look.fixedWidth
                } else {
                    box.rgba = plainRGBA
                    style.dress(&box)
                }
                box.lookBeforeSticky = nil
            }
            showMessage("note.text", tv.box.ink != nil ? "變回一般方塊（便利貼上的手寫先藏起來，再變回便利貼會出現）" : "變回一般方塊")
        } else {
            updateActive { box in
                box.lookBeforeSticky = SavedLook(fill: box.fill, fillMode: box.fillMode, shape: box.shape,
                                                 rgba: box.rgba, fixedWidth: box.fixedWidth)
                box.sticky = true
                box.fill = Self.stickyFill
                box.fillMode = 0
                box.shape = 1
                box.rgba = TextBoxStyle.readable(text: box.rgba, fill: box.fill, mode: 0)
            }
        }
    }

    /// 選取中的方塊：要不要出現「在裡面滑／全部顯示」那一顆、現在是不是在滑（v12.17.74）
    var tallState: (show: Bool, on: Bool) {
        guard let tv = activeText, tv.box.sticky != true, !tv.box.isMarkdownPage else { return (false, false) }
        return (tv.isReeled || tv.fullHeight > 300 * tv.sizeFactor, tv.isReeled)
    }

    /// 很長的方塊：固定高度在裡面滑 ↔ 全部顯示
    func toggleTall() {
        guard let tv = activeText else { return }
        if tv.isReeled {
            updateActive { box in
                if box.isAiry { box.airy = true }        // 全部顯示之後間距不要變回擠的（v12.17.77）
                box.viewHeight = nil
                box.viewOver = nil
            }
            showMessage("arrow.up.and.down", "全部顯示")
        } else {
            let h = min(TallPaste.height * tv.sizeFactor, tv.fullHeight * 0.6)
            updateActive { box in
                box.viewHeight = h
                box.viewOver = nil
            }
            showMessage("arrow.up.and.down.text.horizontal", "固定高度了，拉下面的角可以調。點旁邊結束選取，再點一下方塊就能在裡面滑")
        }
    }

    // MARK: 在很長的方塊裡滑（v12.17.76，使用者：先點一下才能滑，不然滑到底會變成滑白板）

    /// 現在手指在哪一個方塊裡滑
    private weak var reelingText: TextBoxView?
    private var reelTappedAt: CFTimeInterval = 0
    private let reelTap = UITapGestureRecognizer()
    private var reelTouchDown: CGPoint?                    // 這一下是從正在滑的方塊裡面按下去的：按在哪裡（v12.17.77）

    /// v12.17.77（使用者：滑動的時候有時候會不小心進到編輯模式）：這一下其實是在滑，不能當成點——
    /// 正在滑（點完馬上接著滑，點的那一下晚 0.3 秒才到），或手指按下去之後有移動
    private func reelTapIsSlide(_ p: CGPoint) -> Bool {
        guard let r = reelingText?.reel, let down = reelTouchDown else { return false }
        return r.isSliding || hypot(p.x - down.x, p.y - down.y) > 6
    }

    /// 這一點是不是「開始在方塊裡滑」（剪刀、選字、畫區塊的時候不算）
    private func reelTarget(at p: CGPoint) -> TextBoxView? {
        guard !textSelectMode, !cropMode, !frameMode, imageTextSel == nil, shapeEditor == nil,
              let tv = textBox(at: p), tv.canReel, !tv.isReeling else { return nil }
        return tv
    }

    /// 馬上開始（dismissTap 要等 0.3 秒確定不是點兩下，點完接著滑就來不及）
    @objc private func handleReelTap(_ g: UITapGestureRecognizer) {
        guard let tv = reelTarget(at: g.location(in: self)) else { return }
        NotificationCenter.default.post(name: NotebookView.surfaceTapped, object: self)
        startReeling(tv)
    }

    private func startReeling(_ tv: TextBoxView) {
        hidePasteButton()
        hideTapeDelete()
        deselectClips(except: nil)
        deselectLink()
        endTextSelection()
        endImageSelection()
        if selectedPinID != nil { hidePinBar() }
        if selectedFrameID != nil { deselectFrame() }
        stopReeling()
        tv.setReeling(true)
        reelingText = tv
        reelTappedAt = CACurrentMediaTime()
        let told = UserDefaults.standard.integer(forKey: "reelTold")
        if told < 3 {
            UserDefaults.standard.set(told + 1, forKey: "reelTold")
            showMessage("arrow.up.and.down.text.horizontal", "可以在框裡滑了。再點一下是選取，點旁邊結束")
        }
    }

    private func stopReeling() {
        reelingText?.setReeling(false)
        reelingText = nil
    }

    /// 便利貼「收起來」（只有便利貼時出現，在便利貼鈕旁邊）
    func foldSticky() {
        guard let tv = activeText, tv.box.sticky == true else { return }
        if tv.box.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && tv.box.ink == nil {
            showMessage("note.text", "便利貼還沒寫東西，先寫字或打字再收起來")
            return
        }
        updateActive { $0.folded = true }
        endTextSelection()
        showMessage("note.text", "便利貼收起來了，點一下小圖示打開")
    }

    // MARK: 切開、合成文字方塊（v12.17.12；切點在 TextSplit.swift）

    enum SplitMode { case cursor, paragraphs, headings }

    /// 「切完依順序自動連線」（切割選單裡的開關，記住上次的選擇）
    static var splitAutoLink: Bool {
        get { UserDefaults.standard.bool(forKey: "splitAutoLink") }
        set { UserDefaults.standard.set(newValue, forKey: "splitAutoLink") }
    }

    /// 文字工具列的「切割」選單
    func splitActiveText(_ mode: SplitMode) {
        guard !readOnly, let tv = activeText, !tv.box.isMarkdownPage else { return }
        let text = tv.textView.text ?? tv.box.text
        var parts: [String]?
        switch mode {
        case .cursor:
            guard tv.textView.isFirstResponder else {
                showMessage("square.split.1x2", "先點進方塊、把游標放在要切的地方")
                return
            }
            parts = TextSplit.atCursor(text, utf16Offset: tv.textView.selectedRange.location)
        case .paragraphs:
            parts = TextSplit.paragraphs(text)
        case .headings:
            parts = TextSplit.headings(text)
        }
        guard let pieces = parts, pieces.count >= 2 else {
            showMessage("square.split.1x2", mode == .headings ? "找不到可以切的標題（# 開頭的行）" :
                        mode == .paragraphs ? "只有一段（段落之間要空一行）" : "這裡不能切（表格、數學式、程式碼的中間不切）")
            return
        }
        let id = tv.box.id
        let pageID = tv.pageID
        tv.textView.resignFirstResponder()
        endTextSelection()                                     // 之前打的字先記成一步
        let ids = splitBox(id, pageID: pageID, into: pieces, link: Self.splitAutoLink)
        showMessage("square.split.1x2", "切成 \(ids.count) 塊" + (Self.splitAutoLink ? "，依順序連好線" : ""))
    }

    /// 估一個方塊的高度（頁面座標；排好之後會用畫面上量到的再排一次）
    private func estimatedHeight(_ b: TextBox) -> CGFloat {
        let w = max(b.fixedWidth ?? max(b.width, 240), 40)
        let perLine = max(1, Int(w / max(b.fontSize * 0.95, 1)))
        var lines = 0
        for l in TextSplit.lines(b.text) { lines += max(1, Int(ceil(Double(l.count) / Double(perLine)))) }
        return CGFloat(lines) * b.fontSize * 1.45 + 10
    }

    /// 把一個方塊切成幾塊，由上往下排；回傳每一塊的 id（第一塊是原本那塊，原本的連線留在它身上）
    @discardableResult
    func splitBox(_ id: UUID, pageID: UUID, into parts: [String], link: Bool) -> [UUID] {
        guard let pv = pageViews[pageID] else { return [] }
        var texts = model.texts(of: pageID)
        guard let i = texts.firstIndex(where: { $0.id == id }), parts.count >= 2 else { return [] }
        let beforeTexts = texts
        let beforeLinks = model.links(of: pageID)
        let original = texts[i]
        let gap = max(original.fontSize * 0.7, 10)
        var y = original.y
        var made: [TextBox] = []
        // 原本寫在上面的筆跡，切開之後在哪一塊上面就跟哪一塊（v12.20.0）
        let tie = original.holdsInk ? InkTie.now(inkUnder(texts: [original], on: pv).keys(original.id)) : original.tie
        for (k, part) in parts.enumerated() {
            var b = original
            b.tie = tie
            if k > 0 {
                b.id = UUID()
                b.jump = nil
                b.url = nil
                b.folded = nil
                b.ink = nil
                b.branchFolded = nil
                b.tidyLevel = nil
            }
            b.text = part
            b.y = y
            y += estimatedHeight(b) + gap
            made.append(b)
        }
        texts[i] = made[0]
        texts.insert(contentsOf: made.dropFirst(), at: i + 1)
        model.setTexts(texts, pageID: pageID)
        pv.syncTexts(texts)
        var links = beforeLinks
        if link {
            for k in 0 ..< made.count - 1 {
                links.append(BoxLink(from: made[k].id, fromSide: 2, to: made[k + 1].id, toSide: 0))
            }
            model.setLinks(links, pageID: pageID)
            pv.syncLinks(links)
        }
        history.registerUndo(withTarget: self) { notebook in
            notebook.restoreTextsAndLinks(pageID: pageID, texts: beforeTexts, links: beforeLinks)
        }
        let ids = made.map { $0.id }
        // 排版好之後照畫面上量到的高度再排一次（數學式、Markdown 要等網頁排好）
        for delay in [0.15, 0.9] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.restack(ids, pageID: pageID, gap: gap) }
        }
        return ids
    }

    /// 照畫面上的實際高度，一塊接一塊往下排（不另外記復原：屬於切開那一步）
    private func restack(_ ids: [UUID], pageID: UUID, gap: CGFloat) {
        guard let pv = pageViews[pageID], ids.count >= 2 else { return }
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        guard s > 0 else { return }
        var texts = model.texts(of: pageID)
        guard let first = texts.first(where: { $0.id == ids[0] }) else { return }
        var y = first.y
        var changed = false
        for id in ids {
            guard let i = texts.firstIndex(where: { $0.id == id }) else { return }
            if abs(texts[i].y - y) > 0.5 { texts[i].y = y; changed = true }
            let h = pv.textViews[id].map { $0.frame.height / s } ?? estimatedHeight(texts[i])
            y += h + gap
        }
        guard changed else { return }
        model.setTexts(texts, pageID: pageID)
        pv.syncTexts(texts)
    }

    /// 文字和連線一起復原
    func restoreTextsAndLinks(pageID: UUID, texts: [TextBox], links: [BoxLink]) {
        endTextSelection()
        dismissShapeEditor()
        deselectLink()
        let curTexts = model.texts(of: pageID)
        let curLinks = model.links(of: pageID)
        model.setTexts(texts, pageID: pageID, exact: true)
        pageViews[pageID]?.syncTexts(texts)
        model.setLinks(links, pageID: pageID)
        pageViews[pageID]?.syncLinks(links)
        history.registerUndo(withTarget: self) { notebook in
            notebook.restoreTextsAndLinks(pageID: pageID, texts: curTexts, links: curLinks)
        }
    }

    /// 套索圈好幾個方塊 →「合成一塊」：照由上到下（同高度由左到右）接起來，中間空一行；連線都接到合成的那塊
    func mergeTexts(_ ids: Set<UUID>, pageID: UUID) {
        guard !readOnly else { return }
        endTextSelection()
        dismissShapeEditor()
        deselectLink()
        var texts = model.texts(of: pageID)
        let chosen = texts.filter { ids.contains($0.id) && !$0.isMarkdownPage && $0.jump == nil && $0.url == nil }
            .sorted { abs($0.y - $1.y) > 4 ? $0.y < $1.y : $0.x < $1.x }
        guard chosen.count >= 2, let pv = pageViews[pageID] else {
            showMessage("rectangle.compress.vertical", "要圈到兩個以上的文字方塊才能合成")
            return
        }
        let beforeTexts = texts
        let beforeLinks = model.links(of: pageID)
        var merged = chosen[0]
        merged.text = TextSplit.merge(chosen.map { $0.text })
        if chosen.contains(where: { $0.isMarkdown }) { merged.markdown = true }
        if chosen.contains(where: { $0.isAiry }) { merged.airy = true }
        merged.table = chosen.compactMap(\.table).first
        // 每一塊上面的筆跡都算合成那塊的（v12.20.0）
        let marks = inkMarks(pv)
        let shares = InkFollow.shares(marks, chosen.filter(\.holdsInk).map { InkHolder(id: $0.id, area: pv.linkEndRect($0.id) ?? Self.clipTextRect($0), tie: $0.tie) })
        merged.tie = .now(shares.values.flatMap { $0 }.sorted().map { marks[$0].key })
        merged.x = chosen.map { $0.x }.min() ?? merged.x
        if merged.fixedWidth != nil { merged.fixedWidth = chosen.compactMap { $0.fixedWidth }.max() }
        let removed = Set(chosen.dropFirst().map { $0.id })
        texts = texts.compactMap { t in
            if removed.contains(t.id) { return nil }
            return t.id == merged.id ? merged : t
        }
        var seen = Set<String>()
        let links = beforeLinks.compactMap { l -> BoxLink? in
            var l = l
            if removed.contains(l.from) { l.from = merged.id }
            if removed.contains(l.to) { l.to = merged.id }
            if l.from == l.to { return nil }
            let key = "\(l.from)-\(l.to)"
            if seen.contains(key) { return nil }
            seen.insert(key)
            return l
        }
        model.setTexts(texts, pageID: pageID)
        pv.syncTexts(texts)
        model.setLinks(links, pageID: pageID)
        pv.syncLinks(links)
        history.registerUndo(withTarget: self) { notebook in
            notebook.restoreTextsAndLinks(pageID: pageID, texts: beforeTexts, links: beforeLinks)
        }
        if let tv = pv.textViews[merged.id] { activate(tv, edit: false) }
        showMessage("rectangle.compress.vertical", "\(chosen.count) 塊合成一塊了")
    }

    /// 便利貼上寫了一筆（v12.15.12）：選取中的照一般輸入記（結束時合成一步復原），沒選取的直接登記一步
    func stickyInkChanged(_ tv: TextBoxView) {
        if tv === activeText {
            commit(tv)
            return
        }
        var texts = model.texts(of: tv.pageID)
        guard let i = texts.firstIndex(where: { $0.id == tv.box.id }) else { return }
        texts[i].ink = tv.box.ink
        setTextsRecorded(texts, pageID: tv.pageID)
    }

    private func unfoldSticky(_ tv: TextBoxView) {
        var texts = model.texts(of: tv.pageID)
        guard let i = texts.firstIndex(where: { $0.id == tv.box.id }) else { return }
        texts[i].folded = false
        endTextSelection()
        dismissShapeEditor()
        setTextsRecorded(texts, pageID: tv.pageID)
        if let again = pageViews[tv.pageID]?.textViews[tv.box.id] { activate(again, edit: false) }
    }

    // MARK: 跳轉捷徑（v12.15.11，使用者：頁面上放跳到其他頁、其他本的捷徑）

    /// 放一個捷徑：藍色圓頭的方塊，字是「→ 第 12 頁」
    func placeJump(_ jump: PageJump, label: String, at p: CGPoint?) {
        let point = p ?? CGPoint(x: bounds.midX, y: bounds.midY)
        createText(at: point)
        guard activeText != nil else { return }
        updateActive { box in
            box.text = label
            box.jump = jump
            box.fill = [0.26, 0.5, 0.92]
            box.fillMode = 0
            box.shape = 2
            box.rgba = [1, 1, 1, 1]
            box.bold = true
        }
        endTextSelection()
        showMessage("arrow.turn.down.right", "放好了：點一下就會跳過去（要移動或刪掉用套索圈它）")
    }

    // MARK: 網址捷徑（v12.17.10，使用者：白板上放開 GPT、Claude App 對話的捷徑）

    /// 整段只有一個 http(s) 網址才算
    static func linkURL(_ text: String) -> URL? {
        guard !text.isEmpty, !text.contains(where: { $0.isWhitespace }),
              let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else { return nil }
        return url
    }

    /// 捷徑上的字：認得的 AI 對話寫名字，其他寫網域
    static func linkLabel(_ url: URL) -> String {
        let host = (url.host ?? "").lowercased()
        let first = url.pathComponents.filter { $0 != "/" }.first ?? ""
        // v12.17.12（使用者實測：/chat/ 的原對話網址會直接開 Claude App 的那個對話；/share/ 是唯讀副本）
        if host.hasSuffix("chatgpt.com") || host.hasSuffix("openai.com") {
            return first == "share" ? "ChatGPT 分享副本" : first == "g" ? "ChatGPT GPT" : "ChatGPT 對話"
        }
        if host.hasSuffix("claude.ai") {
            switch first {
            case "share": return "Claude 分享副本（唯讀）"
            case "project": return "Claude 專案"
            default: return "Claude 對話"
            }
        }
        if host.hasSuffix("gemini.google.com") { return "Gemini 對話" }
        if host.hasSuffix("notion.so") || host.hasSuffix("notion.site") { return "Notion" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// 捷徑的底色：ChatGPT 綠、Claude 橘、其他藍綠
    static func linkColor(_ url: URL) -> [Double] {
        let host = (url.host ?? "").lowercased()
        if host.hasSuffix("chatgpt.com") || host.hasSuffix("openai.com") { return [0.06, 0.64, 0.5] }
        if host.hasSuffix("claude.ai") { return [0.85, 0.47, 0.34] }
        return [0.2, 0.55, 0.62]
    }

    func placeLink(_ url: URL, label: String, at p: CGPoint?) {
        let point = p ?? CGPoint(x: bounds.midX, y: bounds.midY)
        createText(at: point)
        guard activeText != nil else { return }
        updateActive { box in
            box.text = "↗ " + label
            box.url = url.absoluteString
            box.fill = Self.linkColor(url)
            box.fillMode = 0
            box.shape = 2
            box.rgba = [1, 1, 1, 1]
            box.bold = true
        }
        endTextSelection()
        if url.pathComponents.contains("share"),
           let host = url.host?.lowercased(), host.hasSuffix("claude.ai") || host.hasSuffix("chatgpt.com") {
            let alert = UIAlertController(title: "這是分享副本，只能看",
                                          message: "要回到原對話（可以繼續聊），請在 Safari 或 Mac 開 \(host.hasSuffix("claude.ai") ? "claude.ai" : "chatgpt.com")，從網址列拷貝 \(host.hasSuffix("claude.ai") ? "/chat/" : "/c/") 開頭的網址再貼一次",
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            Presenter.present(alert)
            return
        }
        showMessage("link", "放好了：點一下就會打開（長按選取可以移動、改名字）")
    }

    /// 點網址捷徑：有裝 App 的（ChatGPT、Claude）系統會直接開 App，沒有就開 Safari
    func openLink(_ text: String) {
        if Movies.parse(text) != nil { return openMovie(text) }        // 自己的影片（v12.17.80）
        guard let url = URL(string: text) else { return }
        if let vid = YouTube.videoID(url) {                    // YouTube（含時間戳記）：App 裡浮動播放
            showVideo(vid, start: YouTube.startSeconds(url))
            return
        }
        UIApplication.shared.open(url, options: [:]) { [weak self] ok in
            if !ok { self?.showMessage("exclamationmark.triangle", "打不開這個網址") }
        }
    }

    /// 長按「跳轉」外圈的「網址」：自己輸入（剪貼簿裡是網址就先填好）
    func promptLink(at p: CGPoint) {
        let alert = UIAlertController(title: "網址捷徑",
                                      message: "貼上 ChatGPT、Claude 等的對話連結（App 裡「分享 → 拷貝連結」），點捷徑就會打開",
                                      preferredStyle: .alert)
        let clip = UIPasteboard.general.hasStrings ? UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        alert.addTextField { field in
            field.placeholder = "https://…"
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            if let c = clip, Self.linkURL(c) != nil { field.text = c }
        }
        alert.addTextField { field in field.placeholder = "名字（可以不填）" }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "放上去", style: .default) { [weak self, weak alert] _ in
            guard let self = self else { return }
            let raw = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let fixed = raw.lowercased().hasPrefix("http") ? raw : "https://" + raw
            guard let url = Self.linkURL(fixed) else {
                self.showMessage("link", "網址看起來不對")
                return
            }
            let name = alert?.textFields?.last?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.placeLink(url, label: name.isEmpty ? Self.linkLabel(url) : name, at: p)
        })
        Presenter.present(alert)
    }

    // MARK: YouTube 影片卡片、浮動播放（v12.17.11；Video.swift）

    private(set) weak var videoPanel: VideoPlayerPanel?
    /// 自己的影片（v12.17.80；MoviePanel.swift、MovieImporter.swift）
    weak var moviePanel: MoviePanel?
    /// 打開中的 HTML 卡片（v12.17.66；HTMLCard.swift）
    weak var htmlPanel: HTMLCardPanel?

    /// 貼上 YouTube 連結：先查標題、縮圖（最多幾秒），畫成卡片貼在 p
    func placeVideoCard(_ url: URL, at p: CGPoint) {
        guard let pv = pasteTarget(p) else { return }
        let pageID = pv.page.id
        let center = pagePoint(p, on: pv)                        // 等網路的時候捲走了，也放在剛剛按的地方（v12.17.69）
        showMessage("play.rectangle", "讀取影片資訊…")
        Task { @MainActor [weak self] in
            let info = await YouTube.info(url)
            guard let self = self, await self.stillOpen() else { return }      // 已經離開那一本：連結還在剪貼簿，回去再貼一次
            let image = YouTube.cardImage(title: info?.title, thumb: info?.thumb, url: url)
            guard let file = Store.saveImage(image, pageID: pageID) else { return }
            self.placeImage(file: file, size: image.size, pageID: pageID, center: center, url: url.absoluteString)
            self.showMessage("play.rectangle", info == nil ? "沒網路：先放網址卡片，點了照樣能播" : "點卡片播放；長按可以移動、拉大小")
        }
    }

    /// 打開浮動播放視窗；同一部已經開著就跳到那一秒
    func showVideo(_ id: String, start: Int?) {
        if let panel = videoPanel, panel.videoID == id {
            if let t = start { panel.seek(to: t) }
            panel.superview?.bringSubviewToFront(panel)
            return
        }
        videoPanel?.removeFromSuperview()
        moviePanel?.close()
        let from = start ?? YouTube.savedTime(id)
        let panel = VideoPlayerPanel(videoID: id, start: from)
        let w = min(max(bounds.width * 0.42, 320), 560)
        // v12.17.22（使用者：放大後被好多按鈕擋到、關不掉）：視窗放在整個 App 的最上層（window），工具列蓋不到
        let host: UIView = window ?? self
        let origin = host.convert(CGPoint(x: bounds.width - w - 24, y: safeAreaInsets.top + 70), from: self)
        panel.frame = CGRect(x: origin.x, y: origin.y,
                             width: w, height: w * 9 / 16 + VideoPlayerPanel.barHeight)
        panel.onClose = { [weak self, weak panel] in
            panel?.removeFromSuperview()
            if self?.videoPanel === panel { self?.videoPanel = nil }
        }
        panel.onTimestamp = { [weak self] vid, t in self?.insertTimestamp(vid, seconds: t) }
        panel.onCannotEmbed = { [weak self] _, _ in
            // v12.17.13：不再跳出 App：同一個視窗改開 YouTube 網頁（要登入按視窗上的人像）
            self?.showMessage("play.rectangle", "這部影片禁止嵌入：改用 YouTube 網頁播放（要登入點視窗上的人像）")
        }
        host.addSubview(panel)
        videoPanel = panel
        if from > 5 { showMessage("play.rectangle", "從上次看到的 \(YouTube.timeText(from)) 開始") }
    }

    /// ⏱：畫面中間插一個「⏱ 12:34」，點了跳到那一秒
    func insertTimestamp(_ id: String, seconds: Int) { insertTimestamp(link: "https://youtu.be/\(id)?t=\(seconds)", seconds: seconds) }

    func insertTimestamp(link: String, seconds: Int) {
        let p = CGPoint(x: bounds.midX - 40, y: bounds.midY)
        createText(at: p)
        guard activeText != nil else { return }
        updateActive { box in
            box.text = "⏱ " + YouTube.timeText(seconds)
            box.url = link
            box.fill = [0.86, 0.2, 0.2]
            box.fillMode = 0
            box.shape = 2
            box.rgba = [1, 1, 1, 1]
            box.bold = true
        }
        endTextSelection()
        showMessage("timer", "放了時間戳記：點一下跳到 \(YouTube.timeText(seconds))")
    }

    /// 某一頁是第幾頁（主頁）；旁頁寫「第 N 頁的旁頁」
    static func pageLabel(_ pageID: UUID, in rows: [PageRow]) -> String {
        for (i, row) in rows.enumerated() {
            guard let k = row.pages.firstIndex(where: { $0.id == pageID }) else { continue }
            return k == row.mainIndex ? "第 \(i + 1) 頁" : "第 \(i + 1) 頁的旁頁"
        }
        return "那一頁"
    }

    private weak var jumpBackButton: UIButton?

    func followJump(_ jump: PageJump) {
        if let other = jump.notebook, other != model.meta.id {
            flushAll()
            if isBoard {
                model.openCard(other, jumpTo: (jump.page, jump.spot(in: other)))   // 白板：開成浮動視窗，跳到那一頁（v12.15.12）、那個圖釘或區塊（v12.18.0）
            } else {
                model.openJump = jump                          // 別本：開成分頁再跳（NotebookEditorView 接手）
            }
            return
        }
        if let pin = jump.pin {                                // 白板上的圖釘、區塊（v12.15.12）
            if boardPins.contains(where: { $0.id == pin }) || packHolding(pin) != nil { jumpToPin(pin) } else { showMessage("questionmark.circle", "找不到那個圖釘（可能被刪掉了）") }
            return
        }
        if let frame = jump.frame {
            if boardFrames.contains(where: { $0.id == frame }) || packHolding(frame) != nil { jumpToFrame(frame) } else { showMessage("questionmark.circle", "找不到那個區塊（可能被刪掉了）") }
            return
        }
        guard model.page(jump.page) != nil else {
            showMessage("questionmark.square.dashed", "找不到那一頁（可能被刪掉了）")
            return
        }
        let back = model.currentPageID
        rememberPlace(before: jump.page)                       // v12.16.0：跳之前的位置記成跳回記號
        reveal(pageID: jump.page, pageRect: CGRect.null)
        // 跳過去之後，下面出現「‹ 回到原本那頁」幾秒
        jumpBackButton?.removeFromSuperview()
        guard let from = back, from != jump.page else { return }
        let button = UIButton(type: .system)
        var config = UIButton.Configuration.filled()
        config.title = "回到" + Self.pageLabel(from, in: model.notebook.rows)
        config.image = UIImage(systemName: "chevron.left")
        config.imagePadding = 6
        config.cornerStyle = .capsule
        config.baseBackgroundColor = UIColor(white: 0.18, alpha: 0.95)
        config.baseForegroundColor = .white
        button.configuration = config
        button.addAction(UIAction { [weak self, weak button] _ in
            button?.removeFromSuperview()
            self?.reveal(pageID: from, pageRect: CGRect.null)
        }, for: .touchUpInside)
        button.sizeToFit()
        button.center = CGPoint(x: bounds.midX, y: bounds.height - 70)
        addSubview(button)
        jumpBackButton = button
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak button] in
            UIView.animate(withDuration: 0.3, animations: { button?.alpha = 0 }, completion: { _ in button?.removeFromSuperview() })
        }
    }

    // MARK: 跳回記號（v12.16.0，使用者：暫時書籤，記號越多越好，但只有一個的時候要最方便按）
    // 工具列的 🚩：沒有記號 → 在這裡放一個；有記號 → 跳回最新的那個，剛剛的位置變成新的記號（再按一次又跳回來，
    // 像在兩頁之間來回翻）。用大綱、書籤、縮略圖、概覽、捷徑、圖釘、區塊跳過去之前，也會自動把原本的位置記下來。
    // 長按 🚩 列出全部記號。只記到關掉這一本（暫時的，不進書籤）。
    // v12.16.1（使用者：頁面上要看得到暫時的記號，用完就消失；白板也要；圖示不要像上一步）：
    // 記號在頁面上是一個橘色的小旗子（筆記本：那一頁左邊、那個高度；白板：那時畫面正中間的位置）。
    // 跳回去用掉的那一個就消失，剛剛離開的地方插一個新的（就是下一次按 🚩 會回去的地方）

    /// 一個位置：筆記本只記哪一頁的哪個高度；白板另外記左右位置和縮放
    struct Place {
        var page: UUID
        var x: CGFloat?
        var y: CGFloat
        var zoom: CGFloat?
    }

    /// 畫面正中間是哪一頁、那一頁的哪個高度（頁面座標）；白板：畫面正中間在白板上的哪一點、縮放
    func currentPlace() -> Place? {
        if isBoard {
            guard let row = model.notebook.rows.first, let page = row.pages.first, let rv = rowViews[row.id],
                  rv.pageFrames.indices.contains(0) else { return nil }
            let s = max(scale, 0.0001)
            let pf = rv.pageFrames[0]
            let x = (rv.contentOffset.x + rv.bounds.width / 2 - pf.minX) / s
            let y = (outer.contentOffset.y + outer.bounds.height / 2 - rv.frame.minY - pf.minY) / s
            return Place(page: page.id, x: x, y: y, zoom: zoom)
        }
        let cy = outer.contentOffset.y + outer.bounds.height / 2
        var best: (page: UUID, y: CGFloat, gap: CGFloat)?
        for row in model.notebook.rows {
            guard let rv = rowViews[row.id], rv.pageFrames.indices.contains(rv.currentIndex),
                  row.pages.indices.contains(rv.currentIndex) else { continue }
            let pf = rv.pageFrames[rv.currentIndex]
            let page = row.pages[rv.currentIndex]
            let top = rv.frame.minY + pf.minY
            let bottom = top + pf.height
            let k = pf.width / max(page.spec.width, 1)
            guard k > 0 else { continue }
            let gap = cy < top ? top - cy : (cy > bottom ? cy - bottom : 0)
            let y = (min(max(cy, top), bottom) - top) / k
            if best == nil || gap < best!.gap { best = (page.id, y, gap) }
            if gap == 0 { break }
        }
        return best.map { Place(page: $0.page, x: nil, y: $0.y, zoom: nil) }
    }

    /// 跳到一個記號（筆記本：那一頁的那個高度放在畫面中間；白板：那一點放在畫面中間、回到那時的縮放）
    private func showPlace(_ mark: PlaceMark) -> Bool {
        if isBoard {
            guard model.notebook.rows.first?.pages.first?.id == mark.page else { return false }
            boardShow(center: CGPoint(x: mark.x ?? 0, y: mark.y), zoom: mark.zoom ?? zoom)
            refreshPlaceFlags()
            return true
        }
        guard let row = model.notebook.rows.first(where: { $0.pages.contains { $0.id == mark.page } }),
              let index = row.pages.firstIndex(where: { $0.id == mark.page }),
              let rv = rowViews[row.id], rv.pageFrames.indices.contains(index) else { return false }
        endTextSelection()
        dismissShapeEditor()
        let pf = rv.pageFrames[index]
        let k = pf.width / max(row.pages[index].spec.width, 1)
        if rv.currentIndex != index {
            rv.currentIndex = index
            rv.setContentOffset(CGPoint(x: rv.offsetFor(index, inPage: 0), y: 0), animated: true)
        }
        let target = rv.frame.minY + pf.minY + mark.y * k
        outer.setContentOffset(CGPoint(x: outer.contentOffset.x, y: clampOuterY(target - outer.bounds.height / 2)), animated: true)
        return true
    }

    /// 兩個位置算不算同一個地方（筆記本：同一頁、高度差不多；白板：畫面上離不到 150 點）
    private func samePlace(_ a: PlaceMark, _ b: Place) -> Bool {
        guard a.page == b.page else { return false }
        if let ax = a.x, let bx = b.x {
            return hypot(ax - bx, a.y - b.y) * scale < 150
        }
        return abs(a.y - b.y) < 200
    }

    private func makeMark(_ p: Place, auto: Bool) -> PlaceMark {
        PlaceMark(page: p.page, x: p.x, y: p.y, zoom: p.zoom, auto: auto)
    }

    /// 白板的旗子叫什麼（v12.19.0，使用者：抓附近最大的文字方塊的前幾個字）：插的時候畫面上看得到的方塊裡，字最大的那一個，
    /// 離旗子越遠越吃虧。幾面旗子搶同一個名稱：分數高（比較近）的拿走，其他的用下一個。
    /// 沒有字就用所在的區塊、旁邊的小標籤或圖釘的名稱；都沒有就不在結果裡。每次看清單才算，字改了名稱也跟著改
    func placeTitles(_ marks: [PlaceMark]) -> [UUID: String] {
        guard isBoard, let pv = boardPV, zoom > 0, bounds.width > 0 else { return [:] }
        let whole = pv.bounds.width / max(pv.page.spec.width, 1) / zoom              // 100% 的時候，頁面上一點是畫面上幾點
        let lines = model.texts(of: pv.page.id).compactMap { t -> (rect: CGRect, title: String, size: CGFloat)? in
            guard t.jump == nil, t.url == nil, let r = pv.linkEndRect(t.id), let (title, size) = Self.headline(t) else { return nil }
            return (r, title.count > 14 ? String(title.prefix(14)) + "…" : title, size)
        }
        var found: [(mark: UUID, title: String, score: CGFloat)] = []
        for mark in marks {
            let s = whole * (mark.zoom ?? zoom)
            guard mark.page == pv.page.id, let x = mark.x, s > 0 else { continue }
            let half = CGSize(width: bounds.width / s / 2, height: bounds.height / s / 2)
            /// 離旗子多遠：0＝就在上面，1＝在畫面邊邊，更大＝看不到
            func far(_ r: CGRect) -> CGFloat {
                max(max(r.minX - x, x - r.maxX, 0) / half.width, max(r.minY - mark.y, mark.y - r.maxY, 0) / half.height)
            }
            var mine = lines.compactMap { l -> (mark: UUID, title: String, score: CGFloat)? in
                let d = far(l.rect)
                return d < 1 ? (mark.id, l.title, l.size * (1 - 0.5 * d)) : nil
            }
            if mine.isEmpty {                                                       // 沒有打字：區塊、小標籤、圖釘
                let point = CGPoint(x: x, y: mark.y)
                let inside = boardFrames.filter { $0.rect.contains(point) && !$0.name.isEmpty }.min { $0.width * $0.height < $1.width * $1.height }
                if let inside { mine.append((mark.id, inside.name, 1)) }
                let names = model.images(of: pv.page.id).compactMap { b in b.caption.map { (CGRect(x: b.x, y: b.y, width: b.width, height: b.height), $0) } }
                    + boardPins.map { (CGRect(x: $0.x, y: $0.y, width: 1, height: 1), $0.name) }
                mine += names.filter { far($0.0) < 1 && !$0.1.isEmpty }.map { (mark.id, $0.1, 0.9 - 0.5 * far($0.0)) }
            }
            found += mine
        }
        found.sort { $0.score > $1.score }
        var out: [UUID: String] = [:]
        var used = Set<String>()
        for f in found where out[f.mark] == nil && !used.contains(f.title) {
            out[f.mark] = f.title
            used.insert(f.title)
        }
        for f in found where out[f.mark] == nil { out[f.mark] = f.title }             // 附近就只有那幾個字：同名就同名
        return out
    }

    /// 插好旗子的提示裡寫的名稱
    private var newFlagName: String { model.placeMarks.last.flatMap { placeTitles(model.placeMarks)[$0.id] }.map { "「\($0)」" } ?? "" }

    private func addPlaceMark(_ p: Place, auto: Bool) {
        var marks = model.placeMarks
        marks.removeAll { samePlace($0, p) }                  // 同一個地方不重複
        marks.append(makeMark(p, auto: auto))
        if marks.count > 30 { marks.removeFirst(marks.count - 30) }
        model.placeMarks = marks
    }

    /// 要跳到別的地方之前：把現在的位置記下來（筆記本跳到同一頁就不用；白板 destination 給 nil）
    func rememberPlace(before destination: UUID?) {
        guard positionRestored, let here = currentPlace() else { return }
        if !isBoard, let d = destination, d == here.page { return }
        addPlaceMark(here, auto: true)
    }

    /// 跳到了 p：那裡原本的旗子拿掉（人已經在那裡了；v12.17.38，來回跳不會越插越多）
    func dropPlaceMarks(at p: Place) {
        let marks = model.placeMarks.filter { !samePlace($0, p) }
        if marks.count != model.placeMarks.count { model.placeMarks = marks }
    }

    /// 從面板、概覽跳到某一頁：先記住現在的位置
    func navigate(toRow r: Int, page p: Int) {
        let rows = model.notebook.rows
        guard rows.indices.contains(r), rows[r].pages.indices.contains(p) else { return }
        rememberPlace(before: rows[r].pages[p].id)
        dropPlaceMarks(at: Place(page: rows[r].pages[p].id, x: nil, y: 0, zoom: nil))
        jump(toRow: r, page: p)
    }

    /// 工具列的 🚩（點一下）
    func placeMarkTapped() {
        guard let here = currentPlace() else { return }
        var marks = model.placeMarks
        marks.removeAll { mark in !model.notebook.rows.contains { $0.pages.contains { $0.id == mark.page } } }   // 頁被刪掉的記號不要了
        guard let last = marks.last else {
            model.placeMarks = marks
            addPlaceMark(here, auto: false)
            showMessage("flag.fill", "在這裡插了旗子。到別的地方，再按一次 🚩 就跳回來")
            return
        }
        if samePlace(last, here) {
            // 就在最新的記號上：有更早的就跳到那個（輪流），沒有就提醒
            guard marks.count >= 2 else {
                model.placeMarks = marks
                showMessage("flag.fill", "你就在旗子這裡。到別的地方，再按一次 🚩 就跳回來")
                return
            }
            let previous = marks.remove(at: marks.count - 2)
            marks.removeAll { m in samePlace(m, Place(page: previous.page, x: previous.x, y: previous.y, zoom: previous.zoom)) }
            marks.append(previous)
            model.placeMarks = marks
            _ = showPlace(previous)
            return
        }
        marks.removeLast()                                     // 用掉的旗子拿掉
        marks.removeAll { samePlace($0, here) }                // v12.17.38（使用者：a b a b 跳會有很多旗子）：同一個地方只留一面
        marks.append(makeMark(here, auto: last.auto))          // 剛剛的位置插一個新的：再按一次跳回來
        model.placeMarks = marks
        _ = showPlace(last)
    }

    /// 長按選單：在這裡放記號
    /// 畫面上某一點在哪一頁的哪裡（長按圓盤「插旗子」用）
    func place(at p: CGPoint) -> Place? {
        for (id, pv) in pageViews where pv.window != nil {
            let q = pv.convert(p, from: self)
            guard pv.bounds.contains(q) else { continue }
            let s = pv.bounds.width / max(pv.page.spec.width, 1)
            guard s > 0 else { continue }
            return isBoard ? Place(page: id, x: q.x / s, y: q.y / s, zoom: zoom) : Place(page: id, x: nil, y: q.y / s, zoom: nil)
        }
        return nil
    }

    /// 長按圓盤的「插旗子」（白板在圖釘外圈）：插在按的地方
    func addPlaceMark(at p: CGPoint) {
        guard let here = place(at: p) ?? currentPlace() else { return }
        addPlaceMark(here, auto: false)
        refreshPlaceFlags()
        showMessage("flag.fill", "插了旗子\(newFlagName)（共 \(model.placeMarks.count) 個）。按上面的 🚩 跳回來")
    }

    func addPlaceMarkHere() {
        guard let here = currentPlace() else { return }
        addPlaceMark(here, auto: false)
        showMessage("flag.fill", "插了旗子\(newFlagName)（共 \(model.placeMarks.count) 個）")
    }

    /// 長按選單：跳到某一個記號（用掉的那個拿掉；現在的位置記成一個）
    func goToPlaceMark(_ id: UUID) {
        guard let mark = model.placeMarks.first(where: { $0.id == id }) else { return }
        var marks = model.placeMarks
        marks.removeAll { $0.id == id }
        if let here = currentPlace(), !samePlace(mark, here) {
            marks.removeAll { samePlace($0, here) }
            marks.append(makeMark(here, auto: true))
        }
        model.placeMarks = marks
        if !showPlace(mark) {
            showMessage("questionmark.square.dashed", "找不到那一頁（可能被刪掉了）")
        }
    }

    // 頁面上的小旗子
    private var placeFlags: [UUID: PlaceFlagView] = [:]

    /// 旗子要不要畫在頁面上（v12.17.38，🚩 清單的開關；每本都一樣）
    static var placeFlagsShown: Bool {
        get { UserDefaults.standard.object(forKey: "placeFlagsShown") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "placeFlagsShown") }
    }

    func setPlaceFlagsShown(_ on: Bool) {
        Self.placeFlagsShown = on
        for view in NotebookView.openViews.allObjects { view.refreshPlaceFlags() }
    }

    /// 點旗子：跳到它（白板上回到它的位置）；按住拖：移動（v12.17.38，使用者：要像圖釘一樣能移動）
    @objc private func placeFlagTapped(_ g: UITapGestureRecognizer) {
        guard let flag = g.view as? PlaceFlagView, let id = flag.markID else { return }
        goToPlaceMark(id)
    }

    private var flagDragStart: CGPoint?

    @objc private func placeFlagDragged(_ g: UILongPressGestureRecognizer) {
        guard let flag = g.view as? PlaceFlagView, let id = flag.markID, let rv = flag.superview else { return }
        let p = g.location(in: rv)
        switch g.state {
        case .began:
            flagDragStart = CGPoint(x: flag.center.x - p.x, y: flag.center.y - p.y)
            setScrolling(false)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            UIView.animate(withDuration: 0.15) { flag.transform = CGAffineTransform(scaleX: 1.25, y: 1.25) }
        case .changed:
            guard let d = flagDragStart else { return }
            flag.center = CGPoint(x: p.x + d.x, y: p.y + d.y)
        case .ended:
            setScrolling(true)
            UIView.animate(withDuration: 0.15) { flag.transform = .identity }
            guard let d = flagDragStart else { return }
            flagDragStart = nil
            moveFlag(id, to: CGPoint(x: p.x + d.x, y: p.y + d.y), in: rv)
        default:
            setScrolling(true)
            flag.transform = .identity
            flagDragStart = nil
            refreshPlaceFlags()
        }
    }

    /// 旗子放到 rv 裡的 c 點：換算成那一頁的座標（放到別頁就換到那一頁；頁外面就留在最近的頁邊）
    func moveFlag(_ id: UUID, to c: CGPoint, in rv: UIView) {
        guard let i = model.placeMarks.firstIndex(where: { $0.id == id }) else { return }
        let q = convert(c, from: rv)
        var best: (page: UUID, x: CGFloat, y: CGFloat, gap: CGFloat)?
        for (pid, pv) in pageViews where pv.window != nil {
            let r = pv.convert(pv.bounds, to: self)
            let k = pv.bounds.width / max(pv.page.spec.width, 1)
            guard k > 0 else { continue }
            let cx = min(max(q.x, r.minX), r.maxX), cy = min(max(q.y, r.minY), r.maxY)
            let gap = hypot(q.x - cx, q.y - cy)
            if best == nil || gap < best!.gap { best = (pid, (cx - r.minX) / k, (cy - r.minY) / k, gap) }
        }
        guard let b = best else { refreshPlaceFlags(); return }
        var marks = model.placeMarks
        marks[i].page = b.page
        marks[i].x = b.x
        marks[i].y = b.y
        if isBoard, marks[i].zoom == nil { marks[i].zoom = zoom }
        model.placeMarks = marks                                  // didSet 會重擺旗子
    }

    private func makePlaceFlag() -> PlaceFlagView {
        let v = PlaceFlagView(frame: CGRect(x: 0, y: 0, width: 30, height: 30))
        v.backgroundColor = UIColor.systemOrange
        v.layer.cornerRadius = 15
        v.layer.borderColor = UIColor.white.cgColor
        v.layer.borderWidth = 2
        v.layer.shadowColor = UIColor.black.cgColor
        v.layer.shadowOpacity = 0.3
        v.layer.shadowRadius = 3
        v.layer.shadowOffset = CGSize(width: 0, height: 1)
        v.layer.zPosition = 20                                  // 在頁面、筆跡上面
        // v12.17.38：點一下跳過去、按住拖移動（以前只是看的）。只收手指，Pencil 照常寫字
        let tap = UITapGestureRecognizer(target: self, action: #selector(placeFlagTapped(_:)))
        tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        v.addGestureRecognizer(tap)
        let drag = UILongPressGestureRecognizer(target: self, action: #selector(placeFlagDragged(_:)))
        drag.minimumPressDuration = 0.2
        drag.allowableMovement = .greatestFiniteMagnitude
        drag.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        v.addGestureRecognizer(drag)
        let icon = UIImageView(image: UIImage(systemName: "flag.fill",
                                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)))
        icon.tintColor = .white
        icon.frame = v.bounds
        icon.contentMode = .center
        v.addSubview(icon)
        return v
    }

    /// 記號變了、版面變了：重新擺旗子
    func refreshPlaceFlags() {
        let marks = Self.placeFlagsShown ? model.placeMarks : []
        var alive = Set<UUID>()
        for (i, mark) in marks.enumerated() {
            guard let row = model.notebook.rows.first(where: { $0.pages.contains { $0.id == mark.page } }),
                  let index = row.pages.firstIndex(where: { $0.id == mark.page }),
                  let rv = rowViews[row.id], rv.pageFrames.indices.contains(index) else { continue }
            let pf = rv.pageFrames[index]
            let k = pf.width / max(row.pages[index].spec.width, 1)
            let flag = placeFlags[mark.id] ?? makePlaceFlag()
            placeFlags[mark.id] = flag
            flag.markID = mark.id
            if flag.superview !== rv { rv.addSubview(flag) }
            if flagDragStart != nil, flag.transform != .identity { alive.insert(mark.id); continue }   // 正在拖的不要被拉回去
            let center: CGPoint
            if let x = mark.x {
                center = CGPoint(x: pf.minX + x * k, y: pf.minY + mark.y * k)          // 白板：那時畫面的正中間
            } else {
                center = CGPoint(x: pf.minX + 22, y: pf.minY + min(max(mark.y * k, 22), pf.height - 22))   // 筆記本：頁面左邊
            }
            flag.center = center
            flag.alpha = i == marks.count - 1 ? 1 : 0.5            // 最新的（按 🚩 會回去的）最清楚
            alive.insert(mark.id)
        }
        for (id, flag) in placeFlags where !alive.contains(id) {
            flag.removeFromSuperview()
            placeFlags[id] = nil
        }
    }

    // MARK: 選取 PDF 的文字（v12.15.11，使用者：左上一個編輯符號，選文字拷貝；不要跟長按衝突）

    private(set) var textSelectMode = false

    func setTextSelectMode(_ on: Bool) {
        guard on != textSelectMode else { return }
        if on {
            if cropMode { setCropMode(false) }
            endTextSelection()
            dismissShapeEditor()
            hidePasteButton()
        }
        textSelectMode = on
        model.textSelectActive = on
        selectPress.isEnabled = !on && !cropMode           // 長按不跳一圈按鈕
        for pv in pageViews.values {
            if on { attachTextLayer(pv) } else { pv.setTextLayer(nil) }
        }
        applyCanvasDrawingAllowed()
        if on {
            let hasPDF = model.notebook.rows.contains { $0.pages.contains { $0.pdf != nil } }
            showMessage("character.cursor.ibeam", hasPDF ? "長按課本上的字開始選，拖藍點調整範圍，選好按「拷貝」"
                                                         : "這本沒有 PDF 的頁：可以用下面的「辨識這頁的文字」")
        }
    }

    private func attachTextLayer(_ pv: NotePageView) {
        guard let ref = pv.page.pdf, let page = PDFStore.page(ref), let copy = page.copy() as? PDFPage else {
            pv.setTextLayer(nil)
            return
        }
        let single = PDFDocument()
        single.insert(copy, at: 0)
        pv.setTextLayer(single)
    }

    /// 辨識這一頁的文字（掃描的 PDF、手寫、照片都可以；用 iPad 內建的辨識，不用網路）
    func recognizeCurrentPage() {
        guard let id = model.currentPageID, let page = model.page(id) else { return }
        showMessage("text.viewfinder", "辨識中…")
        var image: UIImage?
        if let ref = page.pdf {
            image = PDFStore.image(ref, aspect: page.spec.height / max(page.spec.width, 1), pixelWidth: 2200)
        }
        if image == nil || pageViews[id]?.canvas.drawing.strokes.isEmpty == false {
            image = Thumbnail.image(for: page, width: 1100)          // 有筆跡：連手寫一起辨識（縮圖是 2 倍，約 2200 px）
        }
        guard let cg = image?.cgImage else { return }
        let label = Self.pageLabel(id, in: model.notebook.rows)
        Task { [weak self] in
            let text = await TextRecognizer.recognize(cg)
            await MainActor.run {
                guard let self = self else { return }
                if text.isEmpty {
                    self.showMessage("text.viewfinder", "這頁辨識不到文字")
                } else {
                    self.model.ocrResult = OCRResult(title: label, text: text)
                }
            }
        }
    }

    /// 頁面反相（v12.15.11）：所有載入的頁一起換；之後載入的頁在 makePageView 裡套上
    private(set) var pagesInverted = false

    func setPagesInverted(_ on: Bool) {
        pagesInverted = on && !isBoard
        let look = pagesInverted ? InvertLook.saved : nil
        for pv in pageViews.values { pv.setInverted(look) }
    }

    /// 白板（v12.3）：一本只有一張大頁面的筆記本。不能加頁；左右、上下可以同時捲；縮放範圍照白板的大小算
    var isBoard: Bool { model.notebook.board ?? false }
    /// 往旁邊、往上下拉可以新增頁面（白板不行）
    var allowsPagePull: Bool { !isBoard }
    /// 是不是外層（上下捲動）的拖曳手勢：白板的那一列要跟它同時捲
    func isOuterPan(_ g: UIGestureRecognizer) -> Bool { g === outer.panGestureRecognizer }
    /// 白板的 100%（v12.5）：格子、字的大小跟筆記本 100% 一樣（一張 A4 的寬度剛好放滿畫面）。
    /// zoom 是「整張白板放滿畫面」的倍數，所以白板的 100% 換算成 zoom 是這個數字
    var boardZoom100: CGFloat {
        let s100 = max(0.05, (bounds.width - 2 * margin) / referencePageWidth)
        return s100 / max(baseScale, 0.0001)
    }

    /// 白板：5%～300%（以白板的 100% 為準；v12.17.69 使用者：200% 太少，要到 300%）；筆記本：35%～400%
    var minZoom: CGFloat { isBoard ? boardZoom100 * 0.05 : 0.35 }
    var maxZoom: CGFloat { isBoard ? boardZoom100 * 3 : 4 }

    /// 白板現在的百分比（之後左下角要顯示）
    var boardPercent: CGFloat { (boardPinching ? pinchLastZoom : zoom) / max(boardZoom100, 0.0001) }

    // MARK: 白板的畫布跟著畫面（v12.5）

    /// 畫面移動或縮放後：白板的畫布還蓋得住畫面就不動；蓋不住、或比需要的大太多，就換到畫面附近（四周多留 35%）
    func updateBoardWindow(force: Bool = false) {
        PerfLog.measure("白板位置提示") { updateBoardHUD() }   // 左下角的百分比、位置條、位置預覽
        guard isBoard, let row = model.notebook.rows.first, let page = row.pages.first,
              let pv = pageViews[page.id], bounds.width > 0 else { return }
        let s = pv.bounds.width / max(page.spec.width, 1)
        guard s > 0 else { return }
        if !force, pv.isDrawing { return }                    // 正在寫字：寫完再說
        if !boardPinching { refreshInkOverview() }             // 縮得很小：筆跡用預先畫好的圖（v12.17.8）
        let v = pv.convert(bounds, from: self)
        let visible = CGRect(x: v.minX / s, y: v.minY / s, width: v.width / s, height: v.height / s)
        if !force, let current = pv.canvasWindow, current.contains(visible),
           current.width < visible.width * 2.5, current.height < visible.height * 2.5 { return }
        // 四周各多留 45%（v12.8.1：以前 35%，捲快一點畫布就要換位置，換的時候字會閃一下）
        pv.canvasWindow = visible.insetBy(dx: -visible.width * Self.boardMargin, dy: -visible.height * Self.boardMargin)
        PerfLog.measure("畫布換位置") { pv.layoutCanvasWindow(scale: s) }
        // v12.17.46：捲到別的地方，新進畫面的圖換成夠清楚的、遠離的圖降下來（以前只有縮放放手才換，捲過去的圖會糊）
        if NotePageView.adaptiveImages, !boardPinching, !isPinching { PerfLog.measure("圖片換清楚度") { pv.refreshImageResolution() } }
    }

    /// 白板的畫布比畫面大多少（四周各幾倍的畫面）
    static var boardMargin: CGFloat = 0.45

    private static let fingerOnly = [NSNumber(value: UITouch.TouchType.direct.rawValue)]

    /// 工具列：白色、黑色、紅色、藍色鋼筆、白色鉛筆、黃色螢光筆、橡皮擦、套索、尺
    static func makeToolPicker() -> PKToolPicker {
        if #available(iOS 18.0, *) {
            let items: [PKToolPickerItem] = [
                PKToolPickerInkingItem(type: .pen, color: .white),
                PKToolPickerInkingItem(type: .pen, color: .black),          // 寫在 PDF 白底上用
                PKToolPickerInkingItem(type: .pen, color: UIColor(red: 1.0, green: 0.45, blue: 0.45, alpha: 1)),
                PKToolPickerInkingItem(type: .pen, color: UIColor(red: 0.45, green: 0.72, blue: 1.0, alpha: 1)),
                PKToolPickerInkingItem(type: .pencil, color: .white),
                PKToolPickerInkingItem(type: .marker, color: .systemYellow),
                PKToolPickerEraserItem(type: .vector),
                PKToolPickerLassoItem(),
                PKToolPickerRulerItem()
            ]
            return PKToolPicker(toolItems: items)
        }
        return PKToolPicker()
    }

    /// 開著的筆記本畫面（v12.17.0：Mac 上的 Claude 連進來時，改打開中的那本要走畫面，不然會被畫面存檔蓋掉）
    static let openViews = NSHashTable<NotebookView>.weakObjects()
    private let born = CACurrentMediaTime()

    /// 這是關掉的舊畫面，同一本（同一個分冊）已經重新打開了（v12.17.69）：不可以再存檔，舊的資料會把新的改動蓋掉
    var isReplaced: Bool {
        Self.openViews.allObjects.contains { other in
            other !== self && other.window != nil && other.born > born
                && other.model.meta.id == model.meta.id && other.model.chapter == model.chapter
        }
    }

    /// 背景的事（讀照片、HTML 排版、查 YouTube）做完，要放回這一本之前問：還開著嗎（v12.17.69）。
    /// 相機是蓋滿整個畫面的，收起來之前這個畫面暫時不在視窗上，最多等 3 秒
    func stillOpen() async -> Bool {
        for _ in 0 ..< 60 where window == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
        return window != nil && !isReplaced
    }

    init(model: NotebookModel) {
        self.model = model
        super.init(frame: .zero)
        Self.openViews.add(self)
        addInteraction(UIDropInteraction(delegate: self))        // 從 Mac（通用控制）、檔案 App 拖 PDF、圖片進來（v12.17.2）
        applyBackdrop()

        outer.delegate = self
        outer.host = self
        outer.alwaysBounceVertical = true
        outer.showsHorizontalScrollIndicator = false
        outer.contentInsetAdjustmentBehavior = .never
        outer.delaysContentTouches = false
        outer.contentInset.bottom = bottomInset
        outer.panGestureRecognizer.allowedTouchTypes = Self.fingerOnly
        addSubview(outer)
        outer.addSubview(container)
        container.addSubview(topPull)
        container.addSubview(bottomPull)

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.allowedTouchTypes = Self.fingerOnly
        outer.addGestureRecognizer(pinch)
        pinchGesture = pinch

        let undoTap = UITapGestureRecognizer(target: self, action: #selector(undoAction))
        undoTap.numberOfTouchesRequired = 2
        undoTap.allowedTouchTypes = Self.fingerOnly
        addGestureRecognizer(undoTap)

        let redoTap = UITapGestureRecognizer(target: self, action: #selector(redoAction))
        redoTap.numberOfTouchesRequired = 3
        redoTap.allowedTouchTypes = Self.fingerOnly
        addGestureRecognizer(redoTap)

        // 隨手記（v12.16.0）：從右邊緣（下半段，含右下角）往內滑，拉出來。手指、Pencil 都可以
        if !model.embedded {
            let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleRightEdge(_:)))
            edge.edges = .right
            addGestureRecognizer(edge)
        }

        // 手指點一下：點到筆跡就選取它，點到空白就結束選取
        dismissTap.addTarget(self, action: #selector(handleSingleTap(_:)))
        dismissTap.allowedTouchTypes = Self.fingerOnly
        dismissTap.cancelsTouchesInView = false
        dismissTap.delegate = self
        dismissTap.require(toFail: undoTap)            // 雙指、三指點的時候，不要被當成單指點（選取筆跡）
        dismissTap.require(toFail: redoTap)
        addGestureRecognizer(dismissTap)

        // 手指點兩下：在那裡新增文字方塊（點在文字方塊上就編輯它）
        textTap.addTarget(self, action: #selector(handleDoubleTap(_:)))
        textTap.numberOfTapsRequired = 2
        textTap.allowedTouchTypes = Self.fingerOnly
        textTap.cancelsTouchesInView = false
        textTap.delegate = self
        addGestureRecognizer(textTap)
        dismissTap.require(toFail: textTap)

        // 很長、固定高度的方塊：點一下馬上可以在裡面滑（v12.17.76）
        reelTap.addTarget(self, action: #selector(handleReelTap(_:)))
        reelTap.allowedTouchTypes = Self.fingerOnly
        reelTap.cancelsTouchesInView = false
        reelTap.delegate = self
        addGestureRecognizer(reelTap)

        // 復原紀錄有變化時，更新右上角復原、重做按鈕能不能按。
        // v12.17.85：不可以聽 NSUndoManagerCheckpoint。問「能不能重做」（canRedo）自己就會發一次 Checkpoint，
        // 收到又去問、問了又收到：寫過一筆之後，主執行緒就一直空轉到這個畫面放掉為止（最早的版本就有；
        // 使用者：開這個 App 螢幕會像過熱那樣變暗）。這四個通知已經包含全部的變化
        for name in [NSNotification.Name.NSUndoManagerDidOpenUndoGroup, .NSUndoManagerDidCloseUndoGroup,
                     .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(historyChanged), name: name, object: history)
        }
        // 打完字：文字框會把打字時的每一步從紀錄裡拿掉，這件事沒有通知
        NotificationCenter.default.addObserver(self, selector: #selector(historyChanged), name: UITextView.textDidEndEditingNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(otherSurfaceTapped(_:)), name: Self.surfaceTapped, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(clipSyncChanged), name: ClipSync.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(storeWriteFailed(_:)), name: Store.writeFailed, object: nil)

        selectPress.addTarget(self, action: #selector(handleSelectPress(_:)))
        selectPress.minimumPressDuration = 0.25          // v12.9.8：0.4 → 0.25（使用者：按下去到跳出來要短一點）
        selectPress.allowedTouchTypes = Self.fingerOnly
        selectPress.cancelsTouchesInView = false
        selectPress.delegate = self
        addGestureRecognizer(selectPress)

        lassoPan.addTarget(self, action: #selector(handleLasso(_:)))
        lassoPan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        lassoPan.delegate = self
        lassoPan.isEnabled = false
        addGestureRecognizer(lassoPan)
        setUpCrop()
        setUpTape()
        lassoLayer.fillColor = nil
        lassoLayer.strokeColor = UIColor.systemBlue.cgColor
        lassoLayer.lineWidth = 2
        lassoLayer.lineDashPattern = [6, 5]
        layer.addSublayer(lassoLayer)
        markerGuide.strokeColor = UIColor.systemBlue.cgColor
        markerGuide.lineWidth = 2
        markerGuide.lineDashPattern = [8, 6]
        markerGuide.fillColor = nil
        layer.addSublayer(markerGuide)
        addSubview(pasteButton)

        holdTracker.delegate = self
        holdTracker.cancelsTouchesInView = false
        holdTracker.delaysTouchesEnded = false
        holdTracker.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        holdTracker.onHold = { [weak self] points in
            self?.snapWhileHolding(points) ?? false
        }
        holdTracker.onTouchDown = { [weak self] in
            self?.enforceLassoMode()
        }
        addGestureRecognizer(holdTracker)

        // 工具列與畫布都用淺色模式：選什麼顏色就顯示什麼顏色
        toolPicker.overrideUserInterfaceStyle = .light
        toolPicker.colorUserInterfaceStyle = .light
        // Apple 的工具列不再顯示，全部改用筆盒；Pencil 點兩下由這裡處理
        let pencilInteraction = UIPencilInteraction()
        pencilInteraction.delegate = self
        addInteraction(pencilInteraction)

        NotificationCenter.default.addObserver(self, selector: #selector(leavingForeground),
                                               name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(drawingRecovered(_:)),
                                               name: Store.drawingRecovered, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(memoryTrimmed), name: MemoryTrim.trimmed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(cameBack), name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(voiceModelNews(_:)), name: VoiceModels.news, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardFrameChanged(_:)),
                                               name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        rebuild()
    }

    // MARK: 鍵盤（v12.9.8：正式安裝後鍵盤叫得出來了）

    /// 鍵盤蓋住畫面下面多少
    private(set) var keyboardOverlap: CGFloat = 0

    @objc private func keyboardFrameChanged(_ note: Notification) {
        guard let value = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue,
              let screen = window?.screen else { return }
        let end = value.cgRectValue
        let screenHeight = screen.bounds.height
        let overlap: CGFloat = end.minY >= screenHeight ? 0 : max(0, screenHeight - end.minY)
        guard abs(overlap - keyboardOverlap) > 0.5 else { return }
        keyboardOverlap = overlap
        outer.contentInset.bottom = bottomInset + overlap      // 下面多留一塊，最後一頁的字也捲得上來
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.revealActiveText()
            self?.positionTextBar()
        }
    }

    /// 正在打字的地方被鍵盤蓋住：往上捲到看得到
    private func revealActiveText() {
        guard keyboardOverlap > 0, let tv = activeText, tv.textView.isFirstResponder else { return }
        var r = tv.convert(tv.contentRect, to: self)
        if let range = tv.textView.selectedTextRange {
            let caret = tv.textView.caretRect(for: range.end)
            if !caret.isNull, !caret.isInfinite { r = tv.textView.convert(caret, to: self) }
        }
        let limit = bounds.height - keyboardOverlap - 28
        let delta = r.maxY - limit
        guard delta > 0 else { return }
        outer.setContentOffset(CGPoint(x: outer.contentOffset.x, y: outer.contentOffset.y + delta), animated: true)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // 讓工具列跟著這個畫面出現；並關掉系統的三指編輯手勢
    // 不再需要 Apple 工具列，筆記本也不接收「全選、插入空間」這類選單指令
    override var canBecomeFirstResponder: Bool { false }
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool { false }
    override var undoManager: UndoManager? { history }

    /// 某一頁的筆跡改變了：登記一步，復原時換回 old（頁面已經捲走、被釋放了也沒關係）
    /// 選取框做的改動（移動、縮放、換色、刪除、搬到別頁）：復原後要把選取框叫回來
    private(set) var recordingSelectionEdit = false

    func recordingSelection(_ body: () -> Void) {
        recordingSelectionEdit = true
        body()
        recordingSelectionEdit = false
    }

    func recordUndo(pageID: UUID, old: PKDrawing) {
        let reselect = recordingSelectionEdit
        history.registerUndo(withTarget: self) { notebook in
            notebook.restoreDrawing(pageID: pageID, to: old, reselect: reselect)
        }
    }

    func restoreDrawing(pageID: UUID, to drawing: PKDrawing, reselect: Bool = false) {
        if !isBoard { inkWatch.touched("上一步、重做") }
        dismissShapeEditor()
        let current: PKDrawing
        let now = drawing.strokes                                 // 兩邊的筆跡各拿一次（每讀一次都是整頁重新轉一遍）
        if let pv = pageViews[pageID] {
            current = pv.canvas.drawing
            // v12.17.85：把現在這一份改成那些筆，不可以把舊的那一份直接放回去（看 NotePageView.putBack）
            let back = current.withStrokes(now)
            if pv.superview is PageRowView {
                pv.swapCanvas(showing: back)                      // 直接換內容，停手之後才換一張新畫布清殘影（v12.17.84）
            } else {
                pv.replaceSilently(back, updateBaseline: true)
            }
        } else {
            current = Store.loadDrawing(pageID)
            Store.saveDrawingLater(drawing, pageID: pageID)
        }
        let was = current.strokes
        history.registerUndo(withTarget: self) { notebook in       // 重做
            notebook.restoreDrawing(pageID: pageID, to: current, reselect: reselect)
        }
        reveal(pageID: pageID, pageRect: Self.changedRect(was, now))   // 跳回改動的地方
        if reselect {
            // 回來的那幾筆重新選起來。v12.17.69：以前迴圈裡每一筆都把整頁的筆跡重新轉一次（筆數的平方），
            // 幾千筆的白板搬完東西按上一步要等好幾秒
            let old = Set(was.map { StrokeRectKey($0) })
            var back = now.indices.filter { !old.contains(StrokeRectKey(now[$0])) }
            if back.isEmpty, was.count == now.count {             // 位置都一樣：換顏色的那一步（v12.17.87；以前選取框不會回來）
                back = now.indices.filter { was[$0].ink.color != now[$0].ink.color }
            }
            guard let last = back.last else { return }
            let single = back.count == 1 && isHighlighter(now[back[0]])
            let select: () -> Bool = { [weak self] in
                guard let self = self, let pv = self.pageViews[pageID],
                      pv.canvas.drawing.strokes.count > last else { return false }
                self.showSelection(on: pv, indices: back, allowLine: single)
                return true
            }
            if !select() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { _ = select() }   // 捲過去之後頁面才載入
            }
        }
    }

    /// 兩個狀態之間有變動的筆跡範圍（頁面座標）
    private static func changedRect(_ a: [PKStroke], _ b: [PKStroke]) -> CGRect {
        // v12.17.45：以前兩邊逐一比（幾千筆就是幾百萬次比較），改成查表；v12.17.69：兩邊的筆跡各拿一次
        let ra = a.map { $0.renderBounds }
        let rb = b.map { $0.renderBounds }
        let ka = Set(ra.map { StrokeRectKey($0) })
        let kb = Set(rb.map { StrokeRectKey($0) })
        var u = CGRect.null
        for r in ra where !kb.contains(StrokeRectKey(r)) { u = u.union(r) }
        for r in rb where !ka.contains(StrokeRectKey(r)) { u = u.union(r) }
        if u.isNull, a.count == b.count {                         // 位置都一樣：換顏色的那一步（v12.17.87）
            for i in a.indices where a[i].ink.color != b[i].ink.color { u = u.union(rb[i]) }
        }
        return u
    }

    static let surfaceTapped = Notification.Name("NotebookViewSurfaceTapped")

    /// 別的畫面（白板或浮動視窗）被點了：這裡選取中的文字方塊、圖片、選取框都結束
    @objc private func otherSurfaceTapped(_ note: Notification) {
        guard let other = note.object as? NotebookView, other !== self else { return }
        stopReeling()
        if activeText != nil { endTextSelection() }
        if imageEditor != nil { endImageSelection() }
        dismissShapeEditor()
    }

    /// 存檔失敗（v12.15.8）：iPad 空間滿了的時候筆跡、筆記本都存不進去，一定要讓使用者知道
    @objc private func storeWriteFailed(_ note: Notification) {
        guard window != nil else { return }
        let full = (note.userInfo?["full"] as? Bool) ?? false
        showMessage("exclamationmark.triangle.fill",
                    full ? "iPad 空間不夠，剛剛寫的沒辦法存檔！先不要關 App，到「設定 → 一般 → iPad 儲存空間」清出空間，會自動再存"
                         : "存檔失敗，剛剛寫的可能沒存進去（先不要關 App）")
    }

    /// 白板上從筆記本剪過來的圖刪掉／拿回來了：這一本的框重新整理（v12.15.3）
    @objc private func clipSyncChanged() {
        guard !isBoard else { return }
        for pv in pageViews.values { pv.syncClips(model.clips(of: pv.page.id)) }
    }

    /// 點框裡面：選取那個框（右下角出現 → 和顏色）；點別的地方：取消
    private func clipHit(at p: CGPoint) -> (NotePageView, PageClip)? {
        guard !isBoard else { return nil }
        for pv in pageViews.values {
            let local = pv.convert(p, from: self)
            guard pv.bounds.contains(local), !pv.clips.isEmpty else { continue }
            let s = pv.bounds.width / max(pv.page.spec.width, 1)
            guard s > 0 else { continue }
            if let clip = pv.clip(atPagePoint: CGPoint(x: local.x / s, y: local.y / s)) { return (pv, clip) }
        }
        return nil
    }

    private func deselectClips(except keep: NotePageView? = nil) {
        for pv in pageViews.values where pv !== keep && pv.selectedClipID != nil { pv.selectClip(nil) }
    }

    /// 框的顏色（框旁邊的 🎨）
    func setClipColor(_ id: UUID, rgb: UInt32?, pageID: UUID) {
        var clips = model.clips(of: pageID)
        guard let i = clips.firstIndex(where: { $0.id == id }) else { return }
        clips[i].rgb = rgb
        model.setClips(clips, pageID: pageID)
        pageViews[pageID]?.syncClips(clips)
    }

    /// 浮動視窗裡剪去白板的框按 →（v12.15.2）：白板跳到那張圖（放在視窗旁邊空著的地方）並選取它
    func revealBoardImage(_ id: UUID, avoiding windowOnScreen: CGRect) {
        let window = convert(windowOnScreen, from: nil)          // 螢幕座標 → 白板畫面座標（v12.15.3）
        guard isBoard, let pv = boardPV, let box = model.images(of: pv.page.id).first(where: { $0.id == id }) else {
            if let tag = packHolding(id) { return showPacked(tag) }     // 收在小標籤裡（v12.19.0）
            if isBoard, let there = stashedPlace(of: id) {               // 收進子白板了（v12.18.0）：打開那一張
                model.openCard(there.board, jumpTo: (there.page, there.rect))
                return
            }
            showMessage("questionmark.square.dashed", "白板上找不到這張圖（可能被刪掉了）")
            return
        }
        let s = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
        let leftRoom = window.minX
        let rightRoom = bounds.width - window.maxX
        var targetX = bounds.midX
        if max(leftRoom, rightRoom) > 160 {
            targetX = rightRoom >= leftRoom ? window.maxX + rightRoom / 2 : leftRoom / 2
        }
        let center = CGPoint(x: box.x + box.width / 2 - (targetX - bounds.midX) / s, y: box.y + box.height / 2)
        boardShow(center: center, zoom: zoom)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self = self, let pv = self.boardPV,
                  let now = self.model.images(of: pv.page.id).first(where: { $0.id == id }) else { return }
            self.endTextSelection()
            self.selectImage(now, on: pv)
        }
    }

    /// 跳到某一頁的某一塊（白板上剪下來的圖的 ‹；v12.15.0），那一塊閃一下黃框
    func jumpTo(pageID: UUID, rect: CGRect) {
        guard model.page(pageID) != nil else {
            showMessage("questionmark.square.dashed", "找不到剪下來的那一頁（可能被刪掉了）")
            return
        }
        endTextSelection()
        dismissShapeEditor()
        reveal(pageID: pageID, pageRect: rect)
        guard !rect.isNull, rect.width > 0 else { return }     // 跳到整頁（捷徑）：不用閃框
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
            guard let self = self, let pv = self.pageViews[pageID] else { return }
            let s = pv.bounds.width / max(pv.page.spec.width, 1)
            let local = CGRect(x: rect.minX * s, y: rect.minY * s, width: rect.width * s, height: rect.height * s)
            let flash = UIView(frame: pv.convert(local, to: self).insetBy(dx: -4, dy: -4))
            flash.isUserInteractionEnabled = false
            flash.layer.borderColor = UIColor.systemYellow.cgColor
            flash.layer.borderWidth = 3
            flash.layer.cornerRadius = 6
            flash.backgroundColor = UIColor.systemYellow.withAlphaComponent(0.12)
            self.addSubview(flash)
            UIView.animate(withDuration: 0.5, delay: 1.2, options: [], animations: { flash.alpha = 0 },
                           completion: { _ in flash.removeFromSuperview() })
        }
    }

    /// 改動的地方不在畫面上時，捲過去（旁頁也會切過去）
    private func reveal(pageID: UUID, pageRect: CGRect) {
        guard let row = model.notebook.rows.first(where: { $0.pages.contains { $0.id == pageID } }),
              let index = row.pages.firstIndex(where: { $0.id == pageID }),
              let rv = rowViews[row.id], rv.pageFrames.indices.contains(index) else { return }
        let pf = rv.pageFrames[index]
        let k = pf.width / max(row.pages[index].spec.width, 1)
        let target = pageRect.isNull ? CGRect(x: 0, y: 0, width: pf.width, height: pf.height)
            : CGRect(x: pageRect.minX * k, y: pageRect.minY * k, width: pageRect.width * k, height: pageRect.height * k)
        if rv.currentIndex != index {
            rv.currentIndex = index
            rv.setContentOffset(CGPoint(x: rv.offsetFor(index, inPage: 0), y: 0), animated: true)
        }
        let top = rv.frame.minY + pf.minY + target.minY
        let bottom = rv.frame.minY + pf.minY + target.maxY
        let visibleTop = outer.contentOffset.y
        let visibleBottom = visibleTop + outer.bounds.height
        if top >= visibleTop && bottom <= visibleBottom { return }            // 已經看得到就不動
        // v12.17.84：看得到一部分也不動（寫在畫面邊邊、一筆很長時，每按一次上一步整個畫面就捲一下）
        let seen = min(bottom, visibleBottom) - max(top, visibleTop)
        if seen > min(40, (bottom - top) * 0.3) { return }
        let y = clampOuterY((top + bottom) / 2 - outer.bounds.height / 2)
        outer.setContentOffset(CGPoint(x: outer.contentOffset.x, y: y), animated: true)
    }
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    /// 白板離開時看到的畫面當首頁封面（v12.17.50；CoverStore）：只拍捲動區（不含左下角的按鈕），寬 440 像素
    func saveLeaveCover() {
        guard isBoard, window != nil, !model.embedded, model.meta.deletedAt == nil,
              outer.bounds.width > 50, outer.bounds.height > 50 else { return }
        let size = outer.bounds.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = 440 / size.width
        format.opaque = true
        let image = PerfLog.measure("封面（離開白板）") {
            UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                (backgroundColor ?? .systemBackground).setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                outer.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: false)
            }
        }
        CoverStore.saveView(image, id: model.meta.id)
    }

    private var shownAt: CFTimeInterval = 0                  // 什麼時候放到畫面上的（v12.19.0）

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            shownAt = CACurrentMediaTime()
            refocus()
            if !waitingPages.isEmpty { startPageBuilder() }
        }
        // 筆記本關掉：放在最上層的影片視窗也一起關（v12.17.22）
        if window == nil, let panel = videoPanel, panel.superview !== self { panel.close() }
        if window == nil { moviePanel?.close(); htmlPanel?.close(); closeVoice(); HTMLSweep.soon() }
    }

    func refocus() {
        Task { @MainActor [weak self] in
            guard let self = self, self.window != nil else { return }
            self.becomeFirstResponder()
            if let tool = PenBoxModel.shared.currentTool {                    // 筆盒的工具優先
                self.setTool(tool, adaptive: PenBoxModel.shared.currentAdaptive)
            }
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === holdTracker { return true }
        // 點一下開始在方塊裡滑之後，點兩下還是可以直接編輯（v12.17.76）
        if (gestureRecognizer === reelTap && other === textTap) || (gestureRecognizer === textTap && other === reelTap) { return true }
        // 白板（v12.8.5）：雙指縮放可以跟捲動同時開始（開始縮放時才把捲動停掉），
        // 不然手指一動，捲動先接走，縮放就出不來，變成在移動
        if isBoard, gestureRecognizer === pinchGesture, other is UIPanGestureRecognizer {
            return true
        }
        // 文字框自己的點擊（手寫轉文字後系統會加回來）不能搶走「點旁邊退出」。
        // 拖曳不算（v12.20.0）：以前也放行，方塊只拖一小段（不到 45 點）放開時又算成點一下，跳進打字、方塊停在半路
        if gestureRecognizer === dismissTap, !(other is UIPanGestureRecognizer), let v = other.view,
           sequence(first: v, next: { $0.superview }).contains(where: { $0 is TextBoxView }) {
            return true
        }
        return false
    }

    // MARK: 手掌防誤觸（v12.16.2；v12.16.4 改成只管一圈按鈕）
    // 使用者真正要的是：手掌碰到時不要跳出長按的一圈按鈕。v12.16.2 擋太多（縮放、捲動、點兩下都擋），白板還一直被當成
    // 「Pencil 正在寫」，結果白板不能縮放、點兩下新增文字方塊變難。現在只擋長按：
    // ・Pencil 正在寫、剛放開 0.8 秒內：長按不跳一圈按鈕
    // ・很大一片的觸碰（手掌、手側）：長按不跳
    // ・手掌先放著、接著用 Pencil 寫：正在等的長按取消
    private var pencilDown = false
    private var pencilLastActivity: CFTimeInterval = 0
    private var pencilUpAt: CFTimeInterval = 0

    /// Pencil 開始寫（true）、寫的時候（nil）、放開（false）（NotePageView 的畫布叫；程式自己改筆跡的時候不叫）
    func pencilActivity(down: Bool?) {
        let now = CACurrentMediaTime()
        if let d = down {
            if !d && pencilDown { pencilUpAt = now }
            if d && radialMenu == nil && selectPress.isEnabled {
                selectPress.isEnabled = false                  // 手掌先按著在等長按：取消
                selectPress.isEnabled = true
            }
            pencilDown = d
        }
        pencilLastActivity = now
    }

    /// Pencil 正在寫（沒收到「放開」時最多算 1 秒，不會一直擋住）
    var pencilBusy: Bool {
        pencilDown && CACurrentMediaTime() - pencilLastActivity < 1
    }

    private weak var pressTouch: UITouch?              // 長按的那一隻手指（跳出來那一刻再看一次是不是手掌）

    private func isPalm(_ touch: UITouch, for g: UIGestureRecognizer) -> Bool {
        guard g === selectPress, touch.type == .direct else { return false }
        pressTouch = touch
        // v12.17.7（使用者：長按圓盤很難出來）：手指用力按 majorRadius 常常超過 32 → 改 40；放開 Pencil 後 0.8 → 0.45 秒
        // v12.17.10（使用者：圓盤很難壓出來）：一碰到就看面積太嚴，手指用力按也會超過 → 碰到時只看 Pencil，面積到跳出來那一刻再看
        return pencilBusy || CACurrentMediaTime() - pencilUpAt < 0.45
    }

    /// 觸碰的半徑超過這個就當成手掌（v12.17.10：40 → 60；手指按著滑動時會壓扁變大，40 常常被誤認）
    static let palmRadius: CGFloat = 60

    /// 長按就要跳一圈按鈕的那一刻：手掌一開始碰到的面積常常很小、之後才變大，所以再看一次
    private var pressLooksLikePalm: Bool {
        if pencilBusy || CACurrentMediaTime() - pencilUpAt < 0.45 { return true }
        if let t = pressTouch, t.majorRadius > Self.palmRadius { return true }
        return false
    }

    /// 自動測試用：照以前那樣，按鈕也等第二下（比較快了多少）
    static var buttonsWait = false

    /// 按在按鈕上（v12.19.0，使用者：左下角收起視窗按完停太久）：左下角、右下角那幾顆，還有選取框、線這些跟著東西走的工具列。
    /// 「點兩下新增方塊」也收到這根手指的話，系統會先等約三分之一秒看是不是要點第二下，才告訴按鈕手指放開了；
    /// 而且很快按兩次會在按鈕底下多一個方塊，按久一點會跳出一圈按鈕
    private func onButton(_ touch: UITouch) -> Bool {
        guard !Self.buttonsWait, let v = touch.view else { return false }
        var up: UIView? = v
        while let x = up, x !== self {
            if x is UIControl || x === minimap || cornerHUDs.contains(where: { $0 === x }) { return true }
            up = x.superview
        }
        return false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if isPalm(touch, for: gestureRecognizer) { return false }   // 手掌（v12.16.2）
        if let peek = packPeek, let v = touch.view, v.isDescendant(of: peek.panel) { return false }     // 正在原地看的那一塊：自己捲、自己放大（v12.19.0）
        if gestureRecognizer === pinchGesture { return true }   // 縮放：手指按在哪都算
        if gestureRecognizer === textTap || gestureRecognizer === dismissTap || gestureRecognizer === reelTap || gestureRecognizer === selectPress,
           onButton(touch) { return false }
        // 小標籤（v12.19.0）：點一下就打開，不用等「是不是要點第二下」的三分之一秒
        if gestureRecognizer === textTap, let hit = labelHit(at: touch.location(in: self)), imageEditor?.box.id != hit.id { return false }
        // 正在滑的方塊裡面（v12.17.77）：還在動的時候按下去是要讓它停，不算點
        if gestureRecognizer === dismissTap || gestureRecognizer === textTap {
            if let r = touch.view as? BoxReel {
                if r.isSliding { return false }
                reelTouchDown = touch.location(in: self)
            } else {
                reelTouchDown = nil
            }
        }
        // 正在滑的方塊裡面：按著停一下再滑，不要跳出一圈按鈕（v12.17.76）
        if touch.view is BoxReel, gestureRecognizer === selectPress || gestureRecognizer === lassoPan { return false }
        if gestureRecognizer === reelTap, reelTarget(at: touch.location(in: self)) == nil { return false }
        // 白板的圖釘、區塊標題、區塊的把手和工具列：自己處理觸控（v12.7）
        if let v = touch.view, sequence(first: v, next: { $0.superview }).contains(where: { $0 is BoardMarkView }) {
            return false
        }
        if let v = touch.view, v.isDescendant(of: pasteButton) { return false }
        if let pill = imageTextPill, let v = touch.view, v.isDescendant(of: pill) { return false }   // 圖上選字的拷貝鈕
        if let viewer = imageViewer, let v = touch.view, v.isDescendant(of: viewer) { return false }   // 彈出的大圖
        if let peek = packPeek, let v = touch.view, v.isDescendant(of: peek) { return false }           // 收起來的東西正在看
        if let menu = radialMenu, let v = touch.view, v.isDescendant(of: menu) { return false }   // 長按跳出的一圈按鈕
        if let v = touch.view, v.isDescendant(of: cropBar) { return false }      // 截圖選單上的按鈕
        if let v = touch.view, v.isDescendant(of: tapeDeleteButton) { return false }
        if let v = touch.view, v.isDescendant(of: regretBar) { return false }
        if let v = touch.view, v.isDescendant(of: textBar) { return false }      // 文字工具列上的按鈕
        // 語音的黑色膠囊（v12.16.2）：以前按「完成」會被當成點外面，空的新方塊先被收掉，最後一句就沒地方放
        if let v = touch.view, v.isDescendant(of: voiceBar) { return false }
        if let v = touch.view, v.isDescendant(of: linkBar) { return false }      // 連線的小工具列（v12.14.0）
        if touch.view?.tag == TextBoxView.handleTag { return false }            // 文字方塊的角
        // 圖上的字（v12.17.28）：長按、拖曳交給系統的選字，筆記本的長按、套索、停筆不要搶
        if touch.view is ImageTextOverlay, gestureRecognizer !== dismissTap, gestureRecognizer !== textTap { return false }
        if touch.view?.tag == NotePageView.clipButtonTag { return false }       // 剪去白板的框的 →（v12.15.2）
        if touch.view?.tag == NotePageView.foldButtonTag { return false }       // 心智圖折疊的圓圈（v12.16.1）
        // Pencil 在文字方塊裡寫字（手寫轉文字）：不要當成畫線、停筆變形或套索
        if gestureRecognizer === holdTracker || gestureRecognizer === lassoPan,
           let v = touch.view, sequence(first: v, next: { $0.superview }).contains(where: { $0 is TextBoxView }) {
            return false
        }
        // 點在調整框上（控制點、圖形、操作列）的不算「點外面」
        if gestureRecognizer === dismissTap || gestureRecognizer === selectPress || gestureRecognizer === lassoPan,
           let editor = shapeEditor {
            return !editor.point(inside: touch.location(in: editor), with: nil)
        }
        if gestureRecognizer === dismissTap || gestureRecognizer === selectPress || gestureRecognizer === textTap || gestureRecognizer === reelTap,
           let editor = imageEditor, editor.point(inside: touch.location(in: editor), with: nil) {
            return false
        }
        return true
    }

    /// 選取某一頁上的幾筆筆跡，出現選取框
    /// allowLine：單獨一條直線（螢光筆、變形出來的直線）用兩端點的直線模式；套索一律用四角框
    /// images、texts：套索一起圈到的圖片、文字方塊，跟筆跡一起移動、縮放
    func showSelection(on pv: NotePageView, indices: [Int], allowLine: Bool = false, images: [ImageBox] = [],
                       texts: [SelectionEditorView.PickedText] = []) {
        stopReeling()
        dismissShapeEditor()
        endTextSelection()
        guard let editor = SelectionEditorView(pageView: pv, host: self, indices: indices,
                                               allowLine: allowLine, images: images, texts: texts) else { return }
        pv.addSubview(editor)
        shapeEditor = editor
        // 拖到別頁時選取框不會被蓋住：這一頁放到這一列的最上層（左右跨頁，v12.2），這一列放到所有列的最上層（上下跨頁）
        if let rv = pv.superview {
            rv.bringSubviewToFront(pv)
            rv.superview?.bringSubviewToFront(rv)
        }
    }

    // MARK: 拖著選取框到畫面上下邊緣：停一下就自動捲動

    private var autoScrollLink: CADisplayLink?
    private let scrollHint = UIImageView()                    // 自動捲動提示：出現 = 偵測到靠邊；變深 = 正在捲
    private var autoScrollSpeed: CGFloat = 0
    private var autoScrollSide = 0                            // 拖到左右邊緣：-1 捲到左邊那一頁、+1 右邊那一頁（v12.1）
    private var autoScrollAdds = false                        // 那個方向已經沒有頁面：停久一點就新增一張旁頁（v12.2）
    private var edgeSince: Date?

    func selectionDragged(to p: CGPoint, box r: CGRect) {
        let zone: CGFloat = 80                                  // 手指離上下邊緣 80 點以內
        let top = outer.frame.minY
        let bottom = outer.frame.maxY
        // 框碰到邊緣也算（框的上緣先碰到頂端時，手指通常還離邊緣很遠）；框比畫面還高時只看手指
        let box = r.isNull ? CGRect(origin: p, size: .zero) : r
        let useBox = box.height < outer.bounds.height * 0.8
        let up = max(useBox ? (top + 8 - box.minY) / 80 : 0, 1 - (p.y - top) / zone)
        let down = max(useBox ? (box.maxY - (bottom - 8)) / 80 : 0, 1 - (bottom - p.y) / zone)
        var speed: CGFloat = 0
        if up > 0 {
            speed = -min(1, max(0.35, up))
        } else if down > 0 {
            speed = min(1, max(0.35, down))
        }
        // 左右邊緣（v12.1）：手指離畫面左右邊緣 44 點以內，而且這一列那個方向還有頁面 → 停一下就捲到那一頁，放開就搬過去
        // 那個方向已經是這一列的最後一頁（v12.2）：停久一點（1.2 秒）就新增一張旁頁，再捲過去
        var side = 0
        var adds = false
        if speed == 0, isBoard, frameScroller != nil {          // 拖區塊（v12.17.63）：白板左右邊緣也捲
            if p.x < 44 { side = -1 } else if p.x > bounds.width - 44 { side = 1 }
        } else if speed == 0, !isBoard, let pv = edgeDragTarget?.pageView, let rv = pv.superview as? PageRowView {
            if p.x < 44 {
                side = -1
            } else if p.x > bounds.width - 44 {
                side = 1
            }
            if side != 0, !rv.ranges.indices.contains(rv.currentIndex + side) { adds = true }
        }
        guard speed != 0 || side != 0 else {
            stopAutoScroll()
            return
        }
        if side != autoScrollSide { edgeSince = nil }           // 換了方向：重新計時
        autoScrollSide = side
        autoScrollAdds = adds
        autoScrollSpeed = speed
        if edgeSince == nil { edgeSince = Date() }
        let config = UIImage.SymbolConfiguration(pointSize: 26, weight: .bold)
        scrollHint.tintColor = .systemBlue
        if side != 0 {
            let symbol = adds ? "plus.circle.fill" : (side < 0 ? "chevron.left.circle.fill" : "chevron.right.circle.fill")
            scrollHint.image = UIImage(systemName: symbol, withConfiguration: config)
            // 放在手指上方一點的那一側邊緣，不會被手擋住
            let hintY = min(max(p.y - 90, top + 8), bottom - 52)
            scrollHint.frame = CGRect(x: side < 0 ? 8 : bounds.width - 52, y: hintY, width: 44, height: 44)
        } else {
            scrollHint.image = UIImage(systemName: speed < 0 ? "chevron.up.circle.fill" : "chevron.down.circle.fill",
                                       withConfiguration: config)
            // 放在手指旁邊（預設左邊，手指太靠左就放右邊），不會被手擋住
            let hintX = p.x > 160 ? p.x - 100 : p.x + 100
            let clampedX = min(max(hintX, 30), bounds.width - 30)
            scrollHint.frame = CGRect(x: clampedX - 22, y: speed < 0 ? top + 8 : bottom - 52, width: 44, height: 44)
        }
        if scrollHint.superview == nil { addSubview(scrollHint) }
        bringSubviewToFront(scrollHint)
        scrollHint.isHidden = false
        scrollHint.alpha = 0.45
        if autoScrollLink == nil {
            let link = CADisplayLink(target: self, selector: #selector(autoScrollStep))
            link.add(to: .main, forMode: .common)
            autoScrollLink = link
        }
    }

    func stopAutoScroll() {
        autoScrollLink?.invalidate()
        autoScrollLink = nil
        edgeSince = nil
        autoScrollSide = 0
        autoScrollAdds = false
        scrollHint.isHidden = true
    }

    @objc private func autoScrollStep() {
        // 上下停 0.4 秒才開始；左右換頁停久一點（0.6 秒）；要新增旁頁再久一點（1.2 秒）
        let wait: TimeInterval = autoScrollSide == 0 ? 0.4 : (autoScrollAdds ? 1.2 : 0.6)
        guard let since = edgeSince, Date().timeIntervalSince(since) > wait else { return }
        guard let editor = edgeDragTarget else {
            stopAutoScroll()
            return
        }
        if autoScrollSide != 0 {
            stepSideScroll(editor)
            return
        }
        let step = autoScrollSpeed * 16                         // 越靠邊越快，每格最多 16 點
        let oldY = outer.contentOffset.y
        let newY = clampOuterY(oldY + step)
        guard abs(newY - oldY) > 0.01 else { return }
        scrollHint.alpha = 1
        outer.setContentOffset(CGPoint(x: outer.contentOffset.x, y: newY), animated: false)
        editor.scrolled(by: newY - oldY)
    }

    /// 選取框拖到左右邊緣（v12.1）：這一列一格一格捲到隔壁那一頁（主頁、旁頁都可以），到了就停。
    /// 選取框跟著手指留在原地，放開後由 transferSelection 搬到那一頁
    private func stepSideScroll(_ editor: EdgeDragging) {
        guard let pv = editor.pageView, let rv = pv.superview as? PageRowView else {
            stopAutoScroll()
            return
        }
        if isBoard {
            // 白板（v12.8）：沒有旁頁，拖到邊緣就是白板本身往那邊捲，到白板的邊為止
            guard rv.ranges.indices.contains(rv.currentIndex) else {
                stopAutoScroll()
                return
            }
            let r = rv.ranges[rv.currentIndex]
            let oldX = rv.contentOffset.x
            let newX = min(max(oldX + CGFloat(autoScrollSide) * 28, r.lo), r.hi)
            if newX == oldX {
                stopAutoScroll()
                return
            }
            scrollHint.alpha = 1
            rv.contentOffset.x = newX
            editor.scrolledSideways(by: newX - oldX)
            updateBoardWindow()
            return
        }
        if !rv.ranges.indices.contains(rv.currentIndex + autoScrollSide) {
            // 已經是最旁邊那一頁：新增一張旁頁（畫面先留在原地），下一格開始捲過去
            let rowID = rv.rowID
            guard autoScrollAdds, let r = model.notebook.rows.firstIndex(where: { $0.id == rowID }) else {
                stopAutoScroll()
                return
            }
            autoScrollAdds = false
            let row = model.notebook.rows[r]
            let main = row.pages[row.mainIndex]
            let page = NotePage(spec: main.spec, paper: main.paper)
            editor.prepareForRelayout()
            insertSidePage(rowID: rowID, at: autoScrollSide < 0 ? 0 : row.pages.count, page: page, jump: false)
            rv.bringSubviewToFront(pv)                          // 新的那一頁會蓋在上面：選取框所在的頁再放回最上層
            return
        }
        let target = rv.currentIndex + autoScrollSide
        guard rv.ranges.indices.contains(target) else {
            stopAutoScroll()
            return
        }
        // 往左：停在左邊那一頁的右緣；往右：停在右邊那一頁的左緣
        let goal: CGFloat = autoScrollSide < 0 ? rv.ranges[target].hi : rv.ranges[target].lo
        let oldX = rv.contentOffset.x
        var newX = oldX + CGFloat(autoScrollSide) * 28
        var arrived = false
        if autoScrollSide < 0, newX <= goal {
            newX = goal
            arrived = true
        }
        if autoScrollSide > 0, newX >= goal {
            newX = goal
            arrived = true
        }
        scrollHint.alpha = 1
        rv.contentOffset.x = newX
        editor.scrolledSideways(by: newX - oldX)
        if arrived {
            rv.currentIndex = target
            rowPageChanged(rv)
            stopAutoScroll()                                    // 到了；還要再往下一頁，手指動一下會重新計時
        }
    }

    /// 這一頁現在的圖片（選取框要用）
    func imagesNow(_ pageID: UUID) -> [ImageBox] {
        model.images(of: pageID)
    }

    /// 這一頁現在的文字方塊（選取框要用）
    func textsNow(_ pageID: UUID) -> [TextBox] {
        model.texts(of: pageID)
    }

    /// 選取框改了文字方塊（跟筆跡一起移動、縮放、刪除、複製）：寫進資料、更新畫面、登記復原
    func setTextsRecorded(_ given: [TextBox], pageID: UUID) {
        let old = model.texts(of: pageID)
        guard old != given else { return }
        var texts = given
        retie(&texts, old: old, on: pageID)                      // 筆跡沒有跟著搬的（v12.20.0；InkTieView.swift）
        model.setTexts(texts, pageID: pageID)
        pageViews[pageID]?.syncTexts(texts)
        history.registerUndo(withTarget: self) { notebook in
            notebook.restoreTexts(pageID: pageID, to: old)
        }
    }

    /// 選取框改了圖片（跟筆跡一起移動、縮放、刪除、複製）：寫進資料、更新畫面、登記復原
    func setImagesRecorded(_ given: [ImageBox], pageID: UUID) {
        let old = model.images(of: pageID)
        guard old != given else { return }
        var images = given
        retie(&images, old: old, on: pageID)
        model.setImages(images, pageID: pageID)
        pageViews[pageID]?.syncImages(images)
        history.registerUndo(withTarget: self) { notebook in
            notebook.restoreImages(pageID: pageID, to: old)
        }
    }

    /// 正在拖到畫面邊緣的東西：選取框，或選取中的圖片（v12.16.2）
    private var edgeDragTarget: EdgeDragging? { shapeEditor ?? imageEditor ?? frameScroller }

    /// 選取中的圖片拖到另一頁（上下、左右的旁頁）放開：搬過去，位置、大小照兩頁的比例換算（v12.16.2）
    func transferImage(_ moved: ImageBox) -> Bool {
        guard let src = imageEditor?.pageView, !isBoard, moved.file != ImageBox.groupProxyFile else { return false }
        let s1 = src.bounds.width / max(src.page.spec.width, 1)
        let center = src.convert(CGPoint(x: (moved.x + moved.width / 2) * s1, y: (moved.y + moved.height / 2) * s1), to: self)
        if src.bounds.contains(src.convert(center, from: self)) { return false }       // 還在原本這一頁
        guard let dst = pageViews.values.first(where: {
            $0 !== src && $0.bounds.contains($0.convert(center, from: self))
        }) else { return false }
        let s2 = dst.bounds.width / max(dst.page.spec.width, 1)
        let o = src.convert(CGPoint.zero, to: dst)
        let k = s1 / s2
        let t = CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: o.x / s2, ty: o.y / s2)
        var copy = moved
        let c = CGPoint(x: moved.x + moved.width / 2, y: moved.y + moved.height / 2).applying(t)
        copy.width = moved.width * k
        copy.height = moved.height * k
        copy.x = c.x - copy.width / 2
        copy.y = c.y - copy.height / 2
        copy.tie = .now()                                       // 筆跡留在原本那一頁（v12.20.0）
        inkCarried = nil
        endImageSelection()                                     // 之前的改動先登記
        let srcImages = model.images(of: src.page.id).filter { $0.id != moved.id }
        let dstImages = model.images(of: dst.page.id) + [copy]
        history.beginUndoGrouping()
        setImagesRecorded(srcImages, pageID: src.page.id)
        setImagesRecorded(dstImages, pageID: dst.page.id)
        history.endUndoGrouping()
        src.syncImages(srcImages)
        selectImage(copy, on: dst)
        showMessage("photo", "圖片搬到這一頁了")
        return true
    }

    /// 選取的東西拖到另一頁：搬過去（兩頁的變化合成一步復原）
    func transferSelection(_ editor: SelectionEditorView) -> Bool {
        guard let src = editor.pageView else { return false }
        let strokes = editor.currentStrokes()
        let pickedImages = editor.currentImages()                // 一起選到的圖片（v12.1）
        let pickedTexts = editor.currentTexts()                  // 一起選到的文字方塊（v12.2）
        var union = strokes.reduce(CGRect.null) { $0.union($1.renderBounds) }
        for box in pickedImages { union = union.union(SelectionEditorView.imageBounds(of: box)) }
        for item in pickedTexts { union = union.union(item.rect) }
        guard !union.isNull else { return false }
        let s1 = src.bounds.width / max(src.page.spec.width, 1)
        let center = src.convert(CGPoint(x: union.midX * s1, y: union.midY * s1), to: self)
        if src.bounds.contains(src.convert(center, from: self)) { return false }       // 還在原本這一頁
        guard let dst = pageViews.values.first(where: {
            $0 !== src && $0.bounds.contains($0.convert(center, from: self))
        }) else { return false }
        let s2 = dst.bounds.width / max(dst.page.spec.width, 1)
        // 來源頁座標 → 目標頁座標：p × s1 換成畫面位置，平移到目標頁，再 ÷ s2
        let o = src.convert(CGPoint.zero, to: dst)
        let k = s1 / s2
        let t = CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: o.x / s2, ty: o.y / s2)
        let movedStrokes = strokes.map {
            $0.moved(by: t)
        }
        let ties = editor.inkTies()                              // 跟著一起過去的筆跡是誰的（v12.20.0）
        let srcDrawing = (editor.fullDrawing ?? src.canvas.drawing).removingStrokes(editor.indices)
        editor.endMovePreview(restore: false)
        var newIndices: [Int] = []
        let markers = movedStrokes.filter { isHighlighter($0) }
        let others = movedStrokes.filter { !isHighlighter($0) }
        let inkBelow = markers + dst.canvas.drawing.strokes                    // 螢光筆放最下面
        newIndices.append(contentsOf: 0..<markers.count)
        let start = inkBelow.count
        let dstDrawing = dst.canvas.drawing.withStrokes(inkBelow + others)
        newIndices.append(contentsOf: start..<(start + others.count))
        // 圖片：換算成目標頁的座標（位置、大小都照比例），從來源頁拿掉、加到目標頁
        let movedImages = pickedImages.map { (box: ImageBox) -> ImageBox in
            var copy = box
            let c = CGPoint(x: box.x + box.width / 2, y: box.y + box.height / 2).applying(t)
            copy.width = box.width * k
            copy.height = box.height * k
            copy.x = c.x - copy.width / 2
            copy.y = c.y - copy.height / 2
            copy.tie = ties[box.id] ?? .now()
            return copy
        }
        let movedIDs = Set(movedImages.map { $0.id })
        let srcImages = model.images(of: src.page.id).filter { !movedIDs.contains($0.id) }
        let dstImages = model.images(of: dst.page.id) + movedImages
        // 文字方塊：位置、字級、寬度照比例換算，從來源頁拿掉、加到目標頁
        let movedTexts = pickedTexts.map { (item: SelectionEditorView.PickedText) -> SelectionEditorView.PickedText in
            var copy = item
            let origin = CGPoint(x: item.box.x, y: item.box.y).applying(t)
            copy.box.x = origin.x
            copy.box.y = origin.y
            copy.box.tie = ties[item.box.id] ?? .now()
            copy.box.fontSize = item.box.fontSize * k
            copy.box.width = item.box.width * k
            if let fixed = item.box.fixedWidth { copy.box.fixedWidth = fixed * k }
            copy.box.scaleView(k)
            copy.rect = item.rect.applying(t)
            return copy
        }
        let movedTextIDs = Set(movedTexts.map { $0.box.id })
        let srcTexts = model.texts(of: src.page.id).filter { !movedTextIDs.contains($0.id) }
        let dstTexts = model.texts(of: dst.page.id) + movedTexts.map { $0.box }
        let hasStrokes = !editor.indices.isEmpty
        history.beginUndoGrouping()
        if hasStrokes {
            recordingSelection {
                src.setDrawingRecorded(srcDrawing)
                dst.setDrawingRecorded(dstDrawing)
            }
        }
        if !movedImages.isEmpty {
            setImagesRecorded(srcImages, pageID: src.page.id)
            setImagesRecorded(dstImages, pageID: dst.page.id)
        }
        if !movedTexts.isEmpty {
            setTextsRecorded(srcTexts, pageID: src.page.id)
            setTextsRecorded(dstTexts, pageID: dst.page.id)
        }
        history.endUndoGrouping()
        dismissShapeEditor()
        showSelection(on: dst, indices: newIndices.sorted(), allowLine: editor.lineMode, images: movedImages,
                      texts: movedTexts)
        return true
    }

    /// 找出某個位置（這個畫面的座標）下的筆跡
    private func stroke(at p: CGPoint) -> (NotePageView, Int)? {
        for pv in pageViews.values {
            let local = pv.convert(p, from: self)
            guard pv.bounds.contains(local) else { continue }
            let s = pv.bounds.width / max(pv.page.spec.width, 1)
            let pagePoint = CGPoint(x: local.x / s, y: local.y / s)
            if let i = StrokeHitTest.index(at: pagePoint, in: pv.canvas.drawing, tolerance: 14 / s) {
                return (pv, i)
            }
        }
        return nil
    }

    // 手指點一下：點到筆跡就選取，點到空白就退出編輯
    // 手指點一下：點到文字方塊就選取它；其他地方收起選取框和文字方塊（選取筆跡要長按或用套索）
    @objc private func handleSingleTap(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        if reelTapIsSlide(p) { return }
        singleTap(at: p)
    }

    /// 手指點一下（自動測試也直接呼叫這裡）
    func singleTap(at p: CGPoint) {
        // 告訴其他開著的畫面（白板 ↔ 浮動視窗）：點了這裡，它們選取中的東西要結束（v12.15.2：視窗裡的空文字方塊點白板不會消失）
        NotificationCenter.default.post(name: NotebookView.surfaceTapped, object: self)
        hidePasteButton()
        if imageTextSel != nil { clearImageTextSelection(); return }   // 圖上選字中：點別的地方＝取消
        if textSelectMode { return }                           // 選取文字中（v12.15.11）：點擊交給 PDF 的文字
        if cropMode {
            if let r = cropRectView, r.insetBy(dx: -12, dy: -12).contains(p) { return }
            clearCropRect()                                    // 點框外面：拿掉框，繼續截下一張（再按剪刀才離開）
            return
        }
        hideTapeDelete()
        let clipTap = clipHit(at: p)
        deselectClips(except: clipTap?.0)                      // 選著剪去白板的框：點別的地方就取消
        deselectLink()                                         // 選著一條連線：點別的地方就取消（點到線會在下面重新選）
        if frameMode, !frameToolOn {                           // 按了「新區塊」又不想拉了：手指點一下取消（筆盒的區塊工具不算）
            endFrameMode()
            showMessage("rectangle.dashed", "取消新區塊")
            return
        }
        // 「編輯裡面」中點到那個區塊外面＝結束（v12.17.63；跑出邊界的東西拉回區塊裡）
        if let e = editingFrameID, !frameContains(e, p) {
            finishFrameEditing()
        }
        // 很長、固定高度的方塊（v12.17.76）：第一下＝在裡面滑，第二下才照平常的（選取方塊；在區塊裡就是選取區塊）
        if let tv = reelTarget(at: p) {
            startReeling(tv)
            return
        }
        if let tv = reelingText, tv.isReeling, CACurrentMediaTime() - reelTappedAt < 1, textBox(at: p) === tv {
            reelTappedAt = 0                                   // 剛剛那一下已經算過了（handleReelTap）；下一下才是選取
            return
        }
        stopReeling()
        // HTML 卡片名片上的「打開」（v12.17.81）：直接打開，不用先選取；在區塊裡也可以。點卡片其他地方照一般圖片（選取、移動）
        if !readOnly, textBox(at: p) == nil, let hit = imageHit(at: p), HTMLCard.opens(hit.1, at: pagePoint(p, on: hit.0), scale: hit.0.bounds.width / max(hit.0.page.spec.width, 1)) {
            endTextSelection()
            endImageSelection()
            openHTMLCard(hit.1, pageID: hit.0.page.id)
            return
        }
        // 子白板的小標籤（v12.18.0）：點一下就打開，在區塊裡也一樣；要移動、改名用長按選取
        if !readOnly, let tag = labelHit(at: p), imageEditor?.box.id != tag.id {
            endTextSelection()
            endImageSelection()
            openTag(tag)
            return
        }
        // v12.17.63（使用者選：區塊設好之後裡面的東西通常不動）：點區塊裡任何地方（包括裡面的字、圖）＝選取整個區塊（再點一次取消）；
        // 要改裡面的東西按區塊工具列的「編輯裡面」。以前只有縮到 30% 以下才這樣
        if isBoard, !readOnly, let id = frameAt(p), id != editingFrameID, !tapKeepsCurrentSelection(at: p) {
            hidePinBar()
            if selectedFrameID == id { deselectFrame() } else { selectFrame(id) }
            return
        }
        if selectedPinID != nil {                              // 白板：圖釘的工具列開著時點別的地方＝收起來
            hidePinBar()
            return
        }
        if selectedFrameID != nil {                            // 白板：選著區塊時點別的地方＝取消選取
            deselectFrame()
            return
        }
        // 點到紙膠帶：打開或遮住
        if let hit = tapeHit(at: p) {
            toggleTape(hit.1.id)
            return
        }
        if readOnly { return }                                 // 最近刪除裡打開的：文字、圖片都不能選
        if let tv = textBox(at: p) {
            // 收起來的便利貼：點一下展開；跳轉捷徑：點一下跳過去（v12.15.11）
            if tv.box.isFolded {
                unfoldSticky(tv)
                return
            }
            if tv !== activeText, let jump = tv.box.jump {
                endTextSelection()
                followJump(jump)
                return
            }
            if tv !== activeText, let link = tv.box.url {
                endTextSelection()
                openLink(link)
                return
            }
            if tv !== activeText {
                dismissShapeEditor()
                activate(tv, edit: false)
                if tv.box.isMarkdownPage {                     // Markdown 頁：點一下直接打字（v12.9.2）
                    tv.placeCursor(at: p, from: self)
                    textEditingChanged(tv)
                }
            } else {
                // 已經選取的方塊再點一下：在點的位置放游標，進入輸入（輸入中點也會移動游標）
                tv.placeCursor(at: p, from: self)
                textEditingChanged(tv)
            }
            return
        }
        // 點到圖片：選取它（可以移動、縮放、旋轉）；縮成小圖的：彈出大圖（v12.8.3）
        if let hit = imageHit(at: p) {
            // 白板上的筆記本卡片（v12.12.3）：點一下跟圖片一樣是選取；選取後左上角出現的按鈕才是打開（見 ImageEditorView）
            if hit.1.isMini {
                endTextSelection()
                endImageSelection()
                if hit.1.link != nil {
                    expandMiniImage(hit.1.id, pageID: hit.0.page.id)     // 被縮成小圖的卡片（v12.12.4）：點一下變回卡片
                    return
                }
                showImageViewer(hit.1, on: hit.0)
                return
            }
            // 自己的影片（v12.17.80）
            if imageEditor?.box.id != hit.1.id, let link = hit.1.url, Movies.parse(link) != nil {
                endTextSelection()
                endImageSelection()
                openMovie(link)
                return
            }
            // 影片卡片（v12.17.11）：點一下播放；要移動、拉大小用長按選取
            if imageEditor?.box.id != hit.1.id, let link = hit.1.url, let url = URL(string: link),
               let vid = YouTube.videoID(url) {
                endTextSelection()
                endImageSelection()
                showVideo(vid, start: YouTube.startSeconds(url))
                return
            }
            // 成組的圖（v12.17.23，使用者：點哪裡都先選整組，再點一下才選那一張）
            if let gid = hit.1.groupID {
                let inGroup = proxyGroup?.gid == gid || (imageEditor?.box.groupID == gid)
                if !inGroup {
                    endTextSelection()
                    selectImageGroup(gid, on: hit.0)
                } else if imageEditor?.box.id != hit.1.id {
                    endTextSelection()
                    selectImage(hit.1, on: hit.0)
                }
                return
            }
            if imageEditor?.box.id != hit.1.id {
                endTextSelection()
                selectImage(hit.1, on: hit.0)
            }
            return
        }
        // 點到線上的字（v12.17.20）：選取那條線、直接改字
        for pv in pageViews.values {
            let local = pv.convert(p, from: self)
            guard pv.bounds.contains(local), let hit = pv.linkLabelHit(at: local) else { continue }
            endTextSelection()
            dismissShapeEditor()
            selectLink(hit.0, on: pv, at: p)
            editSelectedLinkLabel(trunk: hit.1)
            return
        }
        // 點到文字方塊之間的連線（v12.14.0）：選取它，跳出小工具列（顏色、樣子、箭頭、走法、刪除）
        if let hit = linkHit(at: p) {
            endTextSelection()
            dismissShapeEditor()
            selectLink(hit.1, on: hit.0, at: p)
            return
        }
        // 剪去白板的框（v12.15.3，使用者要求）：點一下選取，右下角才出現 → 和顏色；再點一次取消
        if let hit = clipTap {
            endTextSelection()
            dismissShapeEditor()
            hit.0.selectClip(hit.0.selectedClipID == hit.1.id ? nil : hit.1.id)
            return
        }
        // Markdown 頁的空白處（文字下面）：接著最後面打字（v12.9.2）
        if markdownPageTap(at: p) { return }
        // 文字方塊：點旁邊直接結束（v12.11.0）。以前輸入中點旁邊會先退到「選取」（還留著外框和工具列），
        // 不小心點兩下跑出文字方塊的時候要再點一次才消得掉。要移動方塊：結束後點它一下（選取）再拖
        endTextSelection()
        dismissShapeEditor()
    }

    /// 點到 Markdown 頁的空白處：進入那一頁的 Markdown 方塊，游標放在最後面（像一般的文件）
    private func markdownPageTap(at p: CGPoint) -> Bool {
        guard !isBoard, let pv = pageViews.values.first(where: { $0.bounds.contains($0.convert(p, from: self)) }),
              let box = model.texts(of: pv.page.id).first(where: { $0.isMarkdownPage }),
              let tv = pv.textViews[box.id] else { return false }
        // 已經在打這一頁：照一般的規則（點旁邊 → 停止輸入 → 再點一次 → 看排好的樣子）
        if tv === activeText { return false }
        dismissShapeEditor()
        activate(tv, edit: true)
        let end = (tv.textView.text ?? "").utf16.count
        tv.textView.selectedRange = NSRange(location: end, length: 0)
        textEditingChanged(tv)
        return true
    }

    /// Markdown 頁寫超過頁底：這一頁往下長（每次半張 A4），結束輸入才長，不會打到一半整頁重排。
    /// v12.9.3 修正：以前拿輸入中的方塊大小算（輸入中方塊是整頁那麼大），每結束一次輸入就多長半頁。
    /// 現在用文字本身的高度；排好的圖出來之後（標題、表格的高度跟原文不一樣）再對一次
    private func growMarkdownPageIfNeeded(_ tv: TextBoxView) {
        guard !isBoard, tv.box.isMarkdownPage else { return }
        let pageID = tv.pageID
        let boxID = tv.box.id
        Task { @MainActor [weak self] in
            self?.checkMarkdownPageHeight(pageID: pageID, boxID: boxID)
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            self?.checkMarkdownPageHeight(pageID: pageID, boxID: boxID)
            // v12.9.7：長頁排版可能超過 2.5 秒，再對一次（那時排好的圖應該出來了）
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            self?.checkMarkdownPageHeight(pageID: pageID, boxID: boxID)
        }
    }

    private func checkMarkdownPageHeight(pageID: UUID, boxID: UUID) {
        guard let loc = model.location(of: pageID),
              let box = model.texts(of: pageID).first(where: { $0.id == boxID }) else { return }
        if let tv = activeText, tv.pageID == pageID, tv.textView.isFirstResponder { return }   // 又在打字了：等下次結束再算
        let spec = model.notebook.rows[loc.row].pages[loc.page].spec
        let k = pageScaleFactor(spec)
        var textHeight = (box.text as NSString).boundingRect(
            with: CGSize(width: max(box.width, 20), height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: TextBoxView.font(for: box, scale: 1)], context: nil).height
        if let size = MathRenderer.shared.size(MathRenderer.request(for: box, pageWidth: spec.width)) {
            textHeight = size.height / MathRenderer.scaleFactor          // 排好的圖比較準
        }
        let unit = 421 * k
        var needed = box.y + textHeight + TextBoxView.insetY * 2 + 48 * k
        // 頁上的筆跡、圖片也要留著（縮短時不能切到）
        let page = model.notebook.rows[loc.row].pages[loc.page]
        let drawing = pageViews[pageID]?.canvas.drawing ?? Store.loadDrawing(pageID)
        if !drawing.strokes.isEmpty { needed = max(needed, drawing.bounds.maxY + 24 * k) }
        for image in page.images ?? [] { needed = max(needed, image.y + image.height + 24 * k) }
        // v12.9.7：紙膠帶、其他文字方塊、釘在這一頁的圖釘也不能被切到
        for tape in page.tapes ?? [] { needed = max(needed, tape.y + tape.height + 24 * k) }
        for other in page.texts ?? [] where other.id != boxID { needed = max(needed, other.y + other.fontSize * 2 * k + 24 * k) }
        for pin in model.notebook.pins ?? [] where pin.pageID == pageID { needed = max(needed, pin.y + 40 * k) }
        // 最短一張 A4 的比例；超過就以半張 A4 為單位長（文字刪短了也會縮回來，v12.9.3）
        let minHeight = round(spec.width * 842 / 595)
        let newHeight = max(minHeight, (needed / unit).rounded(.up) * unit)
        guard abs(newHeight - spec.height) > 1 else { return }
        let growing = newHeight > spec.height
        model.notebook.rows[loc.row].pages[loc.page].spec.height = newHeight
        model.save()
        unloadPageView(pageID)
        rebuild()
        showMessage(growing ? "arrow.down.to.line" : "arrow.up.to.line", growing ? "Markdown 頁往下長了一些" : "Markdown 頁縮回來了一些")
    }

    /// 輸入中不能直接拖方塊（要拖工具列的四向箭頭）；只選取時可以直接拖
    func textEditingChanged(_ tv: TextBoxView) {
        guard tv === activeText else { return }
        let editing = tv.textView.isFirstResponder
        if !editing { refreshInkChoice() }
        textDrag.isEnabled = !editing && !tv.box.isLocked    // 選取：直接拖方塊（固定的不行）
        textCursorPress.isEnabled = editing              // 輸入中：按住拖動游標
        positionTextBar()
        // v12.17.16 從修改學：語音打出來的字被使用者改掉 → 問要不要加進語音詞庫
        if !editing, voiceMode == nil, let s = VoiceLearn.suggestion(box: tv.box.id, now: tv.box.text) {
            VoiceLearn.ask(s.0, s.1)
        }
    }

    @objc private func handleDoubleTap(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        if reelTapIsSlide(p) { return }
        doubleTap(at: p)
    }

    /// 手指點兩下（自動測試也直接呼叫這裡）
    func doubleTap(at p: CGPoint) {
        if readOnly { return }                                 // 最近刪除裡打開的：只能看
        if cropMode { return }                                 // 剪刀開著（v12.15.2）：點兩下不新增文字方塊
        if textSelectMode { return }                           // 選取文字中（v12.15.11）
        NotificationCenter.default.post(name: NotebookView.surfaceTapped, object: self)
        stopReeling()
        // 區塊裡的方塊（v12.17.63）：沒有在「編輯裡面」時點兩下也是選取整個區塊（點兩下空白處照樣新增方塊）
        if isBoard, let tv = textBox(at: p), tv !== activeText, let id = frameAt(p), id != editingFrameID {
            hidePinBar()
            selectFrame(id)
            return
        }
        if let tv = textBox(at: p) {
            // 點兩下文字方塊：直接進入輸入，游標放在點的位置
            if tv !== activeText {
                let reel = tv.canReel
                dismissShapeEditor()
                activate(tv, edit: false)
                // 在裡面滑的方塊（v12.17.77）：點兩下只選取，選取之後再點才打字（滑的時候連點兩下很容易誤進編輯）
                if reel { return }
            }
            tv.placeCursor(at: p, from: self)
            textEditingChanged(tv)
            return
        }
        dismissShapeEditor()
        createText(at: p)
    }

    // MARK: 文字方塊

    private(set) weak var activeText: TextBoxView?
    private var textSnapshot: (pageID: UUID, texts: [TextBox])?   // 選取前的樣子（結束時合成一步復原）
    private lazy var textBar = TextBar(host: self)
    private var moveStart = CGPoint.zero

    private func textBox(at p: CGPoint) -> TextBoxView? {
        for pv in pageViews.values {
            for tv in pv.textViews.values where !tv.isHidden {   // 心智圖收起來的不算（v12.16.0）
                if tv.convert(tv.frameRect, to: self).insetBy(dx: -6, dy: -6).contains(p) { return tv }
            }
        }
        return nil
    }

    /// 新文字的顏色看背景：淺色紙、課本用黑色；深色紙、封面用白色（pdf = true 代表淺色背景）
    private func defaultTextRGBA(pdf: Bool) -> [Double] {
        pdf ? [0, 0, 0, 1] : [1, 1, 1, 1]
    }

    private func createText(at p: CGPoint) {
        guard let pv = pageViews.values.first(where: { $0.bounds.contains($0.convert(p, from: self)) }) else { return }
        if model.texts(of: pv.page.id).contains(where: { $0.isMarkdownPage }) {
            _ = markdownPageTap(at: p)                         // Markdown 頁不另外加方塊，直接在整頁的方塊裡打字
            return
        }
        endTextSelection()
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let local = pv.convert(p, from: self)
        var box = TextBox()
        // 預設字級、顏色（「⋯ → 文字方塊預設」可以改）；大頁面的字跟著放大，看起來一樣大
        box.fontSize = TextDefaults.size(model.meta.id, dark: pv.page.isDarkBackground) * pageScaleFactor(pv.page.spec)
        box.bold = TextDefaults.bold(model.meta.id)
        box.x = min(max(local.x / s, 0), max(pv.page.spec.width - 40, 0))
        box.y = min(max(local.y / s - box.fontSize * 0.7, 0), max(pv.page.spec.height - 30, 0))
        let darkPage = pv.page.isDarkBackground
        box.rgba = TextDefaults.rgba(model.meta.id) ?? defaultTextRGBA(pdf: !darkPage)
        // 存成預設的外框樣式（v12.13.0；「卡片樣式」面板的「存成預設」）
        // v12.16.2：深色紙、淺色紙各一個預設；沒存過＝淡紫藍圓角外框
        let style = TextStyleDefault.load(dark: darkPage)
        style.dress(&box)
        // 設成新方塊預設的模板（v12.17.56）：字級、顏色、框都照模板
        if let t = TextTemplates.defaultTemplate {
            let auto = TextDefaults.rgba(model.meta.id) ?? defaultTextRGBA(pdf: !darkPage)
            t.apply(to: &box, scale: pageScaleFactor(pv.page.spec), autoRGBA: auto)
            box.y = min(max(local.y / s - box.fontSize * 0.7, 0), max(pv.page.spec.height - 30, 0))
        }
        let before = model.texts(of: pv.page.id)
        model.setTexts(before + [box], pageID: pv.page.id)
        pv.syncTexts(model.texts(of: pv.page.id))
        guard let tv = pv.textViews[box.id] else { return }
        textSnapshot = (pv.page.id, before)
        // v12.12.3（使用者要求，照 GUGA）：點兩下只建一個空白的框（裡面有「輸入文字」的提示），先是選取的狀態；
        // 再點一下框裡面才開始輸入。點旁邊：空的框自動消失
        activate(tv, edit: false)
    }

    private func activate(_ tv: TextBoxView, edit: Bool) {
        stopReeling()
        deselectLink()
        if activeText !== tv {
            if activeText != nil { endTextSelection() }
            if textSnapshot?.pageID != tv.pageID || textSnapshot == nil {
                textSnapshot = (tv.pageID, model.texts(of: tv.pageID))
            }
        }
        activeText = tv
        voiceFollow(tv)
        tv.onChange = { [weak self, weak tv] in
            guard let self = self, let tv = tv else { return }
            self.commit(tv)
        }
        tv.setActive(true)
        // 心智圖（v12.16.0）：選到有連線的方塊，那一整棵樹有分支的方塊旁邊出現「−」
        pageViews[tv.pageID]?.foldActive = tv.box.id
        pageViews[tv.pageID]?.foldHandles = tv.linked ? connectedTexts(from: tv.box.id, pageID: tv.pageID) : []
        if edit { tv.textView.becomeFirstResponder() }
        if textBar.superview == nil { addSubview(textBar) }
        bringSubviewToFront(textBar)
        textBar.refresh(tv.box, size: displaySize(tv))
        positionTextBar()
        // 只選取（沒在輸入）時可以直接拖方塊移動；輸入中按住拖動游標
        if textDrag.view !== tv {
            textDrag.view?.removeGestureRecognizer(textDrag)
            tv.addGestureRecognizer(textDrag)
        }
        if textCursorPress.view !== tv {
            textCursorPress.view?.removeGestureRecognizer(textCursorPress)
            tv.addGestureRecognizer(textCursorPress)
        }
        tv.onEditingChanged = { [weak self, weak tv] in
            guard let self = self, let tv = tv else { return }
            self.textEditingChanged(tv)
        }
        tv.onResize = { [weak self, weak tv] x, width, right in
            guard let self = self, let tv = tv else { return }
            // v12.17.27（使用者：文字方塊縮放也要有輔助線）：拖的那一邊靠近別的方塊、圖片的邊或中線 → 吸過去、畫粉紅線
            let snapped = self.textResizeSnap(tv, x: x, width: width, right: right)
            self.updateActive { box in
                box.x = snapped.x
                box.fixedWidth = snapped.width
            }
        }
        tv.onResizeEnd = { [weak self] in self?.clearImageSnap() }
        tv.onResizeHeight = { [weak self] h in
            self?.updateActive { box in
                box.viewHeight = h
                box.viewOver = nil
            }
        }
        tv.onLink = { [weak self, weak tv] side, state, point in
            guard let self = self, let tv = tv else { return }
            self.handleLink(tv, side: side, state: state, at: point)
        }
        textDrag.isEnabled = !edit && !tv.textView.isFirstResponder && !tv.box.isLocked
        textCursorPress.isEnabled = edit || tv.textView.isFirstResponder
        if tieArea?.id != tv.box.id { tieArea = (tv.box.id, tv.linkRect, Date().timeIntervalSinceReferenceDate) }
        refreshInkChoice()                                       // 工具列的「筆跡」（v12.20.0）
    }

    /// 輸入中：手指按住一下再拖，移動游標
    private lazy var textCursorPress: UILongPressGestureRecognizer = {
        let g = UILongPressGestureRecognizer(target: self, action: #selector(handleCursorPress(_:)))
        g.minimumPressDuration = 0.25
        g.allowedTouchTypes = NotebookView.fingerOnly
        g.delegate = textDragYield
        return g
    }()

    @objc private func handleCursorPress(_ g: UILongPressGestureRecognizer) {
        guard let tv = activeText, tv.textView.isFirstResponder else { return }
        switch g.state {
        case .began, .changed:
            tv.placeCursor(at: g.location(in: self), from: self)
        default:
            break
        }
    }

    /// 文字方塊的拖曳（手指）：捲動要等它先判斷
    private lazy var textDrag: UIPanGestureRecognizer = {
        let g = UIPanGestureRecognizer(target: self, action: #selector(textMovePan(_:)))
        g.allowedTouchTypes = NotebookView.fingerOnly
        g.delegate = textDragYield
        return g
    }()
    private let textDragYield = ScrollYield()
    private var textInkStart: ImageBox?                  // 拖文字方塊開始時方塊的範圍（筆跡跟著動）

    /// 結束文字方塊的選取：空的方塊拿掉；這段期間的所有改動合成一步復原
    func endTextSelection() {
        guard let tv = activeText else { return }
        settleGrown(tv)
        tieArea = nil
        activeText = nil
        inkCarried = nil
        refreshInkChoice()
        tv.onChange = nil
        tv.textView.resignFirstResponder()
        tv.setActive(false)
        textBar.removeFromSuperview()
        tv.removeGestureRecognizer(textDrag)
        tv.removeGestureRecognizer(textCursorPress)
        tv.onEditingChanged = nil
        tv.onResize = nil
        tv.onResizeEnd = nil
        tv.onResizeHeight = nil
        tv.onLink = nil
        pageViews[tv.pageID]?.hideLinkPreview()
        pageViews[tv.pageID]?.foldHandles = []
        pageViews[tv.pageID]?.foldActive = nil
        var texts = model.texts(of: tv.pageID)
        growMarkdownPageIfNeeded(tv)
        // 空的方塊拿掉；有線接著的留著（v12.13.0：從點拉出來的新方塊還沒打字，也要看得到）
        // 正在用語音打進這個方塊（v12.16.2）：還沒講完、字還沒進來，先留著
        let voiceTarget = voicePlaces.contains { if case .box(let id, _) = $0 { return id == tv.box.id } else { return false } }
        if !voiceTarget, let i = texts.firstIndex(where: { $0.id == tv.box.id }), !texts[i].isMarkdownPage,   // Markdown 頁的方塊空了也留著
           !tv.linked, texts[i].sticky != true,                                           // 便利貼空的也留著（可能只有手寫）
           texts[i].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            texts.remove(at: i)
            model.setTexts(texts, pageID: tv.pageID)
            pageViews[tv.pageID]?.syncTexts(texts)
        }
        inkOnImageCancel()
        let inkU = inkUndo
        inkUndo = nil
        if let snap = textSnapshot, snap.pageID == tv.pageID, !InkTie.alike(snap.texts, texts) || inkU != nil {
            let pageID = snap.pageID
            let old = snap.texts
            history.registerUndo(withTarget: self) { notebook in
                notebook.restoreTexts(pageID: pageID, to: old)
                if let u = inkU { notebook.restoreDrawing(pageID: u.pageID, to: u.original) }   // 跟著方塊動的筆跡一起回去
            }
        }
        textSnapshot = nil
    }

    /// 復原、重做文字方塊
    func restoreTexts(pageID: UUID, to texts: [TextBox]) {
        endTextSelection()
        if let editor = shapeEditor, editor.hasTexts {          // 選取框裡的文字方塊要變回去了：先收起來（v12.2）
            editor.removeFromSuperview()
            shapeEditor = nil
        }
        let current = model.texts(of: pageID)
        model.setTexts(texts, pageID: pageID, exact: true)
        pageViews[pageID]?.syncTexts(texts)
        history.registerUndo(withTarget: self) { notebook in
            notebook.restoreTexts(pageID: pageID, to: current)
        }
        // 跳回改動的地方
        var rect = CGRect.null
        for t in texts where !current.contains(t) { rect = rect.union(CGRect(x: t.x, y: t.y, width: t.width + 10, height: t.fontSize * 1.5)) }
        for t in current where !texts.contains(t) { rect = rect.union(CGRect(x: t.x, y: t.y, width: t.width + 10, height: t.fontSize * 1.5)) }
        reveal(pageID: pageID, pageRect: rect)
    }

    /// 文字方塊的內容改了：寫回資料
    private func commit(_ tv: TextBoxView) {
        keepInsidePage(tv)
        var texts = model.texts(of: tv.pageID)
        if let i = texts.firstIndex(where: { $0.id == tv.box.id }) {
            let tie = texts[i].tie                               // 筆跡是誰的，以資料裡的為準（v12.20.0）
            texts[i] = tv.box
            texts[i].tie = tie
        } else {
            texts.append(tv.box)
        }
        model.setTexts(texts, pageID: tv.pageID)
        textBar.refresh(tv.box, size: displaySize(tv))
        positionTextBar()
    }

    /// 文字方塊超出頁面右邊（v12.16.2，使用者：超出線的時候要往內收）：
    /// 右邊還有地方就在頁邊換行（改成固定寬度，之後移動也不會再重新換行）；太靠右、放不下幾個字就整個往左移
    private func keepInsidePage(_ tv: TextBoxView) {
        guard !isBoard, let pv = pageViews[tv.pageID], !tv.box.isMarkdownPage, tv.box.sticky != true,
              tv.box.jump == nil, tv.box.url == nil else { return }
        let pageW = pv.page.spec.width
        let frame = tv.linkRect
        let limit = pageW - 6
        let over = frame.maxX - limit
        guard over > 0.5 else { return }
        var box = tv.box
        let extra = max(frame.width - box.width, 0)            // 外框、留白
        let room = limit - frame.minX - extra
        if room >= max(120, box.fontSize * 5) {
            box.fixedWidth = room
            box.width = room
        } else {
            box.x = max(0, box.x - over)
        }
        tv.update(box)
    }

    func updateActive(_ change: (inout TextBox) -> Void) {
        guard let tv = activeText else { return }
        var box = tv.box
        change(&box)
        tv.update(box)
        commit(tv)
    }

    /// 捲到看不到文字方塊那一頁：自動結束（跟按完成到底一樣，改動合成一步復原）
    private func endTextIfScrolledAway() {
        guard let tv = activeText else { return }
        guard let pv = pageViews[tv.pageID], pv.window != nil else {
            endTextSelection()
            return
        }
        let page = pv.convert(pv.bounds, to: self)
        if !page.intersects(bounds) { endTextSelection() }
    }

    /// 文字工具列放在方塊下面（下面放不下就放上面）
    /// 畫面下面被擋住多少（v12.9.8）：筆盒停在下面時約 110 點。選取框、文字方塊的工具列用它決定要不要改放上面
    var bottomObstruction: CGFloat {
        let box = PenBoxModel.shared
        return (box.dock == .bottom && !box.minimized) ? 34 + box.sideCover : 0        // 110；整排顏色拿出來時再多一排
    }

    func positionTextBar() {
        positionLinkBar()
        guard let tv = activeText, textBar.superview != nil else { return }
        let r = tv.convert(tv.frameRect, to: self)
        // v12.13.0：多了「卡片樣式」一顆（630 → 674）；v12.16.0 多了麥克風（→ 718）；畫面比較窄（浮動視窗裡）就縮到放得下
        // v12.17.12：多了切割、便利貼收起來（只有便利貼時）：寬度照實際顯示的按鈕數算
        // v12.13.0：筆盒停在左邊或右邊時，工具列不要鑽到筆盒底下（最後面的刪除、完成會按不到）。
        // 只有這個畫面真的貼著螢幕那一邊才算（浮動視窗裡的不算）
        var left: CGFloat = 8
        var right: CGFloat = 8
        let pens = PenBoxModel.shared
        if !pens.minimized, let w = window {
            let edges = convert(bounds, to: w)
            if pens.dock == .leading, edges.minX < 40 { left = pens.sideCover }
            if pens.dock == .trailing, edges.maxX > w.bounds.width - 40 { right = pens.sideCover }
        }
        // v12.20.0：讓開筆盒之後放不下就變短，裡面用滑的（以前鑽到筆盒底下，刪除、完成按不到）
        if bounds.width - left - right < 300 { left = 8; right = 8 }
        let size = CGSize(width: min(textBar.preferredWidth, max(bounds.width - left - right, 200)), height: 44)
        var x = min(max(r.midX - size.width / 2, left), max(left, bounds.width - size.width - right))
        if x + size.width > bounds.width - right { x = max(8, bounds.width - size.width - 8) }   // 畫面太窄：讓不開就算了
        var y: CGFloat
        if tv.textView.isFirstResponder {
            // 輸入中：放在文字上面，盡量不擋到要寫字的地方
            y = r.minY - 12 - size.height
            if y < 8 { y = r.maxY + 12 }
        } else {
            // 選取中：方塊四邊外面有連線用的點，工具列再往外讓一點
            y = r.maxY + 36
            let above = r.minY - 36 - size.height
            if y + size.height > bounds.height - 8 - bottomObstruction { y = above }
            // v12.17.86：下面會碰到左下角的百分比、右下角的位置預覽（以前兩邊的按鈕被它們蓋住），上面放得下就放上面
            else if above >= 8, cornerHUDs.contains(where: { $0.frame.insetBy(dx: -6, dy: -6).intersects(CGRect(origin: CGPoint(x: x, y: y), size: size)) }) { y = above }
        }
        // v12.9.8：鍵盤出來時不要被鍵盤蓋住
        if keyboardOverlap > 0 { y = min(y, bounds.height - keyboardOverlap - size.height - 8) }
        textBar.frame = CGRect(x: x, y: max(8, y), width: size.width, height: size.height)
    }

    // MARK: 文字方塊的外框樣式、連線（v12.13.0；TextLinks.swift）

    /// 工具列的調色盤：跳出「卡片樣式」面板（顏色的用法、顏色、形狀；套用預設、存成預設、清除）
    func showTextStyle() {
        guard let tv = activeText else { return }
        if tv.textView.isFirstResponder {                       // 輸入中：先退到選取（面板出來時鍵盤收起來）
            tv.textView.resignFirstResponder()
            textEditingChanged(tv)
        }
        let box = tv.box
        // 有連線的方塊：面板多一顆「一鍵整理」（跟它連在一起的全部）
        var tidy: (() -> Void)?
        var align: (() -> Void)?
        if tv.linked {
            let pageID = tv.pageID
            let start = box.id
            tidy = { [weak self] in
                guard let self = self else { return }
                self.stylePanel?.dismiss(animated: true)
                self.tidyTexts(self.connectedTexts(from: start, pageID: pageID), pageID: pageID)
            }
            align = { [weak self] in
                guard let self = self else { return }
                self.stylePanel?.dismiss(animated: true)
                self.alignTexts(self.connectedTexts(from: start, pageID: pageID), pageID: pageID)
            }
        }
        let dark = pageViews[tv.pageID]?.page.isDarkBackground ?? false
        let panel = TextStylePanel(fill: box.fill, mode: box.fillMode ?? 0, shape: box.shape ?? 1, back: box.back ?? 0, dark: dark,
                                   tall: tv.isReeled, tidy: tidy, align: align,
                                   applyTemplate: { [weak self] t in self?.applyTextTemplate(t) },
                                   currentTemplate: { [weak self] in self?.activeTextTemplate() },
                                   scrollToTemplates: SelfTest.scene == "templates",
                                   applySize: { [weak self] size in self?.applyDefaultSize(size) },
                                   table: tableLook(of: box),
                                   changeTable: { [weak self] look, all in self?.applyTableLook(look, everywhere: all) }) { [weak self] fill, mode, shape, back in
            self?.applyTextStyle(fill: fill, mode: mode, shape: shape, back: back)
        }
        let vc = UIHostingController(rootView: panel)
        stylePanel = vc
        vc.modalPresentationStyle = .popover
        // v12.16.2：以前太矮，上下被切掉；放不下時面板裡可以滑。v12.17.56 下面多了模板
        vc.preferredContentSize = CGSize(width: 300, height: min(tidy == nil ? 700 : 780, max(bounds.height - 120, 400)))
        if let pop = vc.popoverPresentationController {
            pop.sourceView = textBar.styleButton
            pop.sourceRect = textBar.styleButton.bounds
            pop.permittedArrowDirections = [.up, .down]
        }
        Presenter.present(vc)
    }

    private weak var stylePanel: UIViewController?

    // MARK: 語音轉文字（v12.16.0；VoiceInput.swift）
    // 兩種用法：① 文字方塊工具列的麥克風：講的話打進這個方塊（游標的地方）。
    // ② 長按空白處那一圈的「語音」：從長按的地方開始，每講完一句就變成一個新的文字方塊，往下排（白板腦力激盪用）。
    // 下面一條黑色的膠囊：紅點、正在聽的字、「完成」

    private enum VoiceMode {
        case box(UUID, pageID: UUID)                   // 打進這個方塊
        case notes(pageID: UUID, x: CGFloat, y: CGFloat)   // 每句一個新方塊，下一個放在 (x, y)（頁面座標）
    }
    private var voiceMode: VoiceMode?
    private var voicePlaces: [VoiceMode] = []          // 這一次講話選過的方塊（v12.17.80）：每一句放到「開始講的時候」選的那一個
    private var voiceLastBox: UUID?                    // 一句一個方塊：上一句的方塊
    private var voiceStopping = false                  // 按了完成，還在聽最後一句
    private var voiceRound = 0                         // 第幾次：上一次收尾晚回來，不要把這一次的膠囊收掉
    private var voiceNext: VoiceMode?                  // 收完之後接著開始的
    private var voiceTyped: (box: UUID, end: Int)?     // 打進方塊：剛剛那一句打到哪裡（下一句前面補逗號）
    private lazy var voiceBar = VoiceBar(onDone: { [weak self] in self?.stopVoice() },
                                         onWords: { VoiceWordsSheet.present() })

    var voiceRunning: Bool { voiceMode != nil }

    /// 文字方塊工具列的麥克風
    func toggleVoiceForActiveText() {
        if voiceMode != nil { stopVoice(); return }
        guard let tv = activeText, !readOnly else { return }
        startVoice(.box(tv.box.id, pageID: tv.pageID))
    }

    /// 長按空白處的「語音」：從那裡開始一句一個方塊
    private func startVoiceNotes(at p: CGPoint) {
        guard !readOnly, let pv = pageViews.values.first(where: { $0.bounds.contains($0.convert(p, from: self)) }) else { return }
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        guard s > 0 else { return }
        let local = pv.convert(p, from: self)
        let mode = VoiceMode.notes(pageID: pv.page.id, x: local.x / s, y: local.y / s)
        if voiceMode != nil {                               // 上一個還在聽：先把它收完再開始（v12.17.70；以前兩個會打架）
            voiceNext = mode
            if !voiceStopping { stopVoice() }
            return
        }
        endTextSelection()
        startVoice(mode)
    }

    private func startVoice(_ mode: VoiceMode) {
        voiceRound += 1
        voiceMode = mode
        voicePlaces = [mode]
        voiceLastBox = nil
        voiceTyped = nil
        let voice = VoiceInput.shared
        voice.setMark(0)
        (voice.near, voice.book) = voiceContext(mode)
        if case .notes = mode { voice.pause = 0.95 } else { voice.pause = 0.75 }
        voice.onInterrupted = { [weak self] in
            self?.stopVoice()
            self?.showMessage("mic.slash", "語音輸入停下來了（離開 App，或麥克風被別的東西用走）")
        }
        voice.onPartial = { [weak self] text in self?.voiceBar.show(text: text) }
        voice.onFinal = { [weak self] text, mark in self?.voiceFinal(text, mark: mark) }
        voice.onStatus = { [weak self] text in self?.voiceBar.show(status: text) }
        voice.onError = { [weak self] text in
            guard let self = self else { return }
            self.voiceMode = nil
            self.voicePlaces = []
            self.voiceStopping = false
            self.voiceNext = nil
            self.voiceBar.removeFromSuperview()
            self.textBar.setVoice(false)
            self.showMessage("mic.slash", text)
        }
        if voiceBar.superview == nil { addSubview(voiceBar) }
        var hint = "講的話會打進這個方塊"
        if case .notes = mode { hint = "講完一句停一下，就會變成一個方塊" }
        voiceBar.reset(hint: hint)
        layoutVoiceBar()
        bringSubviewToFront(voiceBar)
        textBar.setVoice(true)
        // 還沒下載新的語音模型：先問一次，選了才開麥克風（v12.17.70）
        let asking = voice.testAudio == nil && VoiceModels.shared.askIfNeeded { [weak self] old in
            guard let self = self, self.voiceMode != nil else { return }
            if old { Task { await voice.start() }; return }
            self.stopVoice()
            self.showMessage("arrow.down.circle", VoiceModels.shared.problem.values.first ?? "語音模型下載中（設定裡看得到進度），好了會跳提示")
        }
        if asking { voiceBar.show(status: "先選要用哪一種") } else { Task { await voice.start() } }
    }

    /// 語音模型下載好了、下載失敗（VoiceModels）
    @objc private func voiceModelNews(_ note: Notification) {
        guard window != nil, !model.embedded, let text = note.object as? String else { return }
        showMessage("waveform", text)
    }

    /// 語音用（v12.17.70）：這附近寫過的字、整本寫過的字，拿來挑可能會講到的術語（只在 iPad 上用）
    private func voiceContext(_ mode: VoiceMode) -> (String, String) {
        let page: UUID, p: CGPoint
        switch mode {
        case .box(let id, let pageID):
            page = pageID
            p = model.texts(of: pageID).first { $0.id == id }.map { CGPoint(x: $0.x, y: $0.y) } ?? .zero
        case .notes(let pageID, let x, let y):
            page = pageID
            p = CGPoint(x: x, y: y)
        }
        let near = model.texts(of: page).sorted { hypot($0.x - p.x, $0.y - p.y) < hypot($1.x - p.x, $1.y - p.y) }.prefix(30).map(\.text)
        var book = [model.meta.title] + (model.notebook.outline ?? []).map(\.title)
        var size = 0
        outer: for row in model.notebook.rows {
            for sheet in row.pages {
                for t in sheet.texts ?? [] {
                    book.append(t.text)
                    size += t.text.utf16.count
                    if size > 60_000 { break outer }
                }
            }
        }
        return (near.joined(separator: "\n"), book.joined(separator: "\n"))
    }

    func stopVoice() {
        guard voiceMode != nil else { return }
        if voiceStopping {                                  // 又按了一次：不等模型了，膠囊馬上收掉
            VoiceInput.shared.hurry()
            voiceEnded()
            return
        }
        voiceStopping = true
        voiceBar.show(status: "整理最後一句…（再按一次「完成」就不等）")
        let me = voiceRound
        Task { [weak self] in
            await VoiceInput.shared.stop()
            guard let self = self, self.voiceRound == me, self.voiceMode != nil else { return }
            self.voiceEnded()
        }
    }

    /// 收完了：空方塊、膠囊收掉，有排隊的就接著開始
    private func voiceEnded() {
        voiceStopping = false
        voiceTidy(voicePlaces)
        voiceMode = nil
        voicePlaces = []
        voiceBar.removeFromSuperview()
        textBar.setVoice(false)
        if let next = voiceNext {
            voiceNext = nil
            endTextSelection()
            startVoice(next)
        }
    }

    /// 打進方塊的：已經不在選取中、又沒講到字的空方塊，收掉（跟平常一樣）
    private func voiceTidy<S: Sequence>(_ places: S) where S.Element == VoiceMode {
        for place in places {
            guard case .box(let id, let pageID) = place, activeText?.box.id != id else { continue }
            var texts = model.texts(of: pageID)
            guard let i = texts.firstIndex(where: { $0.id == id }),
                  texts[i].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  pageViews[pageID]?.textViews[id]?.linked != true, texts[i].sticky != true, !texts[i].isMarkdownPage else { continue }
            texts.remove(at: i)
            model.setTexts(texts, pageID: pageID)
            pageViews[pageID]?.syncTexts(texts)
        }
    }

    /// 講話時選了另一個方塊（v12.17.80，使用者：按了第二個方塊，語音還是在第一個）：接下來講的打進新的這一個
    private func voiceFollow(_ tv: TextBoxView) {
        guard case .box(let id, _) = voiceMode, id != tv.box.id, !voiceStopping, tv.box.jump == nil, tv.box.url == nil else { return }
        let mode = VoiceMode.box(tv.box.id, pageID: tv.pageID)
        voiceMode = mode
        voicePlaces.append(mode)
        VoiceInput.shared.setMark(voicePlaces.count - 1)
    }

    /// 上一個方塊講的那一句現在才聽完：寫進那個方塊，不搶走現在選的
    private func voiceAppend(_ text: String, to id: UUID, pageID: UUID, polish base: String?) {
        var texts = model.texts(of: pageID)
        guard let i = texts.firstIndex(where: { $0.id == id }) else { return }
        let old = texts[i].text
        texts[i].text = old + (old.last.map { $0.isLetter || $0.isNumber || "$)）".contains($0) } ?? false ? "，" : "") + text
        setTextsRecorded(texts, pageID: pageID)
        voiceKeep(texts[i], pageID: pageID)
        VoiceLearn.record(box: id, inserted: text, fullText: texts[i].text)
        guard let base = base else { return }
        Task { [weak self] in
            guard let new = await VoicePolish.polish(base) else { return }
            self?.voiceSwap(text, new, in: id, pageID: pageID)
        }
    }

    /// AI 整理好了，但那個方塊已經沒有選取：直接改資料裡的那一句
    private func voiceSwap(_ old: String, _ new: String, in id: UUID, pageID: UUID) {
        var texts = model.texts(of: pageID)
        guard new != old, activeText?.box.id != id, let i = texts.firstIndex(where: { $0.id == id }),
              let r = texts[i].text.range(of: old, options: .backwards) else { return }
        texts[i].text.replaceSubrange(r, with: new)
        model.setTexts(texts, pageID: pageID)
        pageViews[pageID]?.syncTexts(texts)
        voiceKeep(texts[i], pageID: pageID)
        VoiceLearn.replace(box: id, old: old, new: new, fullText: texts[i].text)
    }

    /// 正在改另一個方塊時，它的「上一步」記的是整頁：剛剛補進去的那一句也要算在裡面，不然上一步會一起不見
    private func voiceKeep(_ box: TextBox, pageID: UUID) {
        guard textSnapshot?.pageID == pageID else { return }
        if let i = textSnapshot?.texts.firstIndex(where: { $0.id == box.id }) { textSnapshot?.texts[i] = box } else { textSnapshot?.texts.append(box) }
    }

    /// 筆記本關掉、換分頁：麥克風馬上關（v12.17.70；以前會一直聽下去）
    func closeVoice() {
        guard voiceMode != nil else { return }
        VoiceInput.shared.abandon()
        voiceMode = nil
        voicePlaces = []
        voiceNext = nil
        voiceStopping = false
        voiceBar.removeFromSuperview()
        textBar.setVoice(false)
    }

    private func layoutVoiceBar() {
        let w = min(560, bounds.width - 32)
        voiceBar.frame = CGRect(x: (bounds.width - w) / 2, y: bounds.height - safeAreaInsets.bottom - 86, width: w, height: 64)
    }

    /// 定稿的一句
    private func voiceFinal(_ raw: String, mark: Int? = nil) {
        // 詞庫改字、拿掉句號 → 拿掉贅字、處理改口 → 數學式。規則處理不了的才請 Apple 智慧看（v12.17.70；以前每一句都叫它）：
        // 先放規則整理的字（淡淡的），整理好再換掉
        let base = VoiceWords.clean(raw, math: false)
        let text = SpokenMath.convertIfOn(VoicePolish.dropFillers(base))
        let aiOn = VoicePolish.enabled && VoicePolish.worthIt(text) && VoicePolish.unavailableReason() == nil
        voiceBar.show(text: "")
        guard !text.isEmpty, let now = voiceMode else { return }
        let late = mark.map { $0 < voicePlaces.count - 1 } ?? false     // 換方塊之前講的
        let mode = late ? voicePlaces[mark ?? 0] : now
        if let m = mark, m > 0 { voiceTidy(voicePlaces.prefix(min(m, voicePlaces.count))) }     // 更早那幾個不會再有字了
        switch mode {
        case .box(let id, let pageID):
            // 換方塊之前講的；或講話時捲到很遠的頁，方塊不在畫面上（v12.17.70）：直接寫進資料，那一句才不會不見
            guard !late || activeText?.box.id == id, let tv = pageViews[pageID]?.textViews[id] else {
                voiceAppend(text, to: id, pageID: pageID, polish: aiOn ? base : nil)
                return
            }
            if activeText !== tv { activate(tv, edit: true) }
            if !tv.textView.isFirstResponder { tv.textView.becomeFirstResponder() }
            let before = tv.textView.text ?? ""
            // 接在剛剛講的那句後面：補逗號（以前直接黏在一起）；接在別的字後面、開頭是英文：空一格
            let at = tv.textView.selectedRange.location
            let last = at > 0 && at <= (before as NSString).length ? (before as NSString).substring(to: at).last : nil
            var glue = ""
            if let c = last, !c.isWhitespace {
                if let typed = voiceTyped, typed.box == id, typed.end == at, c.isLetter || c.isNumber || "$)）".contains(c) { glue = "，" }
                else if text.first?.isASCII ?? false { glue = " " }
            }
            let start = at + (glue as NSString).length
            let normal = tv.textView.typingAttributes
            tv.textView.insertText(glue + text)
            voiceTyped = (id, start + (text as NSString).length)
            let range = NSRange(location: start, length: (text as NSString).length)
            VoiceLearn.record(box: id, inserted: text, fullText: tv.textView.text ?? "")
            if aiOn, NSMaxRange(range) <= tv.textView.textStorage.length {
                tv.textView.textStorage.addAttribute(.foregroundColor, value: UIColor.systemGray, range: range)
                tv.textView.typingAttributes = normal
                Task { [weak self, weak tv] in
                    let polished = await VoicePolish.polish(base)
                    guard let self = self, let tv = tv else { return }
                    self.voiceReplaceInBox(tv, range: range, old: text, new: polished ?? text, normal: normal)
                }
            }
        case .notes(let pageID, let x, let y):
            guard let page = model.page(pageID) else { return }
            let pv = pageViews[pageID]                          // 講話時捲到很遠的頁就是 nil：一樣寫進資料（v12.17.70；以前那一句會不見）
            // 太長的話換行：最寬到畫面的一半（白板放大縮小時也不會伸到筆盒底下）
            let s = max((pv?.bounds.width ?? bounds.width) / max(page.spec.width, 1), 0.0001)
            let gap = 14 * pageScaleFactor(page.spec)
            // v12.16.2：上一句的方塊已經排在畫面上了，用它真正的外框決定這一句放哪（以前用估的，兩行的方塊會被下一個疊到）
            var top = y
            var below = false                               // 接在上一句下面：位置就是方塊的上緣，不用再往上挪
            if let last = voiceLastBox, let prevBox = model.texts(of: pageID).first(where: { $0.id == last }) {
                // 剛放上去的方塊會晚一點才換行：估的高度和畫出來的高度取大的，才不會疊到
                var bottom = PageRenderer.textFrameRect(prevBox, page: page).maxY
                if let prev = pv?.textViews[last] { bottom = max(bottom, prev.linkRect.maxY) }
                top = max(top, bottom + gap)
                below = true
            }
            let box = voiceNoteBox(text, at: CGPoint(x: x, y: top), page: page, maxWidth: bounds.width * 0.5 / s,
                                   topEdge: below)
            var texts = model.texts(of: pageID)
            texts.append(box)
            setTextsRecorded(texts, pageID: pageID)            // 每一句一步復原
            voiceLastBox = box.id
            VoiceLearn.record(box: box.id, inserted: text, fullText: text)
            if aiOn {
                pv?.textViews[box.id]?.alpha = 0.45                 // 整理中：淡淡的
                let maxW = bounds.width * 0.5 / s
                Task { [weak self] in
                    let polished = await VoicePolish.polish(base)
                    self?.voiceReplaceNote(box.id, pageID: pageID, old: text, new: polished ?? text, maxWidth: maxW)
                }
            }
            let frame = PageRenderer.textFrameRect(box, page: page)
            voiceMode = .notes(pageID: pageID, x: x, y: frame.maxY + gap)
            reveal(pageID: pageID, pageRect: frame)
        }
    }

    /// AI 整理好了（或逾時退回規則）：一句一個方塊的那個方塊換字
    private func voiceReplaceNote(_ id: UUID, pageID: UUID, old: String, new: String, maxWidth: CGFloat) {
        guard let pv = pageViews[pageID] else { return }
        pv.textViews[id]?.alpha = 1
        var texts = model.texts(of: pageID)
        guard new != old, let i = texts.firstIndex(where: { $0.id == id }), texts[i].text == old else { return }
        var box = voiceNoteBox(new, at: CGPoint(x: texts[i].x, y: texts[i].y), page: pv.page, maxWidth: maxWidth, topEdge: true)
        box.id = id
        box.x = texts[i].x
        texts[i] = box
        model.setTexts(texts, pageID: pageID)
        pv.syncTexts(texts)
        VoiceLearn.replace(box: id, old: old, new: new, fullText: new)
    }

    /// AI 整理好了：打進方塊的那一段換掉（使用者已經改過那一段就不動），顏色恢復
    private func voiceReplaceInBox(_ tv: TextBoxView, range: NSRange, old: String, new: String, normal: [NSAttributedString.Key: Any]) {
        let tvw = tv.textView
        guard NSMaxRange(range) <= tvw.textStorage.length else { return }
        let color = normal[.foregroundColor] ?? UIColor.label
        tvw.textStorage.addAttribute(.foregroundColor, value: color, range: range)
        guard activeText === tv else {                         // 已經換到別的方塊（v12.17.80）：以前改了畫面、資料沒改到
            voiceSwap(old, new, in: tv.box.id, pageID: tv.pageID)
            return
        }
        guard new != old, (tvw.text as NSString).substring(with: range) == old else { return }
        let sel = tvw.selectedRange
        tvw.selectedRange = range
        tvw.typingAttributes = normal
        tvw.insertText(new)
        let delta = (new as NSString).length - range.length
        if sel.location >= NSMaxRange(range) {
            tvw.selectedRange = NSRange(location: sel.location + delta, length: 0)
        }
        if let typed = voiceTyped, typed.box == tv.box.id, typed.end >= NSMaxRange(range) { voiceTyped?.end += delta }
        VoiceLearn.replace(box: tv.box.id, old: old, new: new, fullText: tvw.text ?? "")
    }

    /// 一句話變成一個方塊：字級、顏色、外框跟點兩下新增的一樣；太長的話換行
    private func voiceNoteBox(_ text: String, at p: CGPoint, page: NotePage, maxWidth: CGFloat, topEdge: Bool = false) -> TextBox {
        var box = TextBox()
        box.text = text
        box.fontSize = TextDefaults.size(model.meta.id, dark: page.isDarkBackground) * pageScaleFactor(page.spec)
        box.bold = TextDefaults.bold(model.meta.id)
        box.rgba = TextDefaults.rgba(model.meta.id) ?? defaultTextRGBA(pdf: !page.isDarkBackground)
        let style = TextStyleDefault.load(dark: page.isDarkBackground)
        style.dress(&box)
        applyDefaultTemplate(&box, page: page)
        let font = TextBoxView.font(for: box, scale: 1)
        let natural = ceil((text as NSString).size(withAttributes: [.font: font]).width) + 2
        let limit = min(420 * pageScaleFactor(page.spec), maxWidth, max(page.spec.width - p.x - 20, 120))
        if natural > limit {
            box.fixedWidth = limit
            box.width = limit
        } else {
            box.width = natural
        }
        box.x = min(max(p.x, 0), max(page.spec.width - box.width - 10, 0))
        // 第一句：長按的地方是字的中間，往上挪一點；後面的：p 就是方塊的上緣（v12.16.2：以前也往上挪，吃掉間距、疊到上一個）
        box.y = min(max(topEdge ? p.y : p.y - box.fontSize * 0.7, 0), max(page.spec.height - 30, 0))
        return box
    }

    // MARK: 隨手記（v12.16.0；Drafts.swift）

    /// 從右邊緣往內滑：拉出隨手記（NotebookEditorView 接）。v12.16.1：一路把手指的位置（螢幕座標的 x）、放開時的速度交出去，
    /// 抽屜跟著手指出來，放手的地方決定寬度
    var onRightEdgePan: ((UIGestureRecognizer.State, CGFloat, CGFloat) -> Void)?
    private var rightEdgeActive = false

    @objc private func handleRightEdge(_ g: UIScreenEdgePanGestureRecognizer) {
        let x = g.location(in: nil).x
        switch g.state {
        case .began:
            // 下半段才算（上半段留給系統、筆盒）
            rightEdgeActive = g.location(in: self).y > bounds.height * 0.45
            if rightEdgeActive { onRightEdgePan?(.began, x, 0) }
        case .changed:
            if rightEdgeActive { onRightEdgePan?(.changed, x, 0) }
        case .ended:
            if rightEdgeActive { onRightEdgePan?(.ended, x, g.velocity(in: nil).x) }
            rightEdgeActive = false
        default:
            if rightEdgeActive { onRightEdgePan?(.cancelled, x, 0) }
            rightEdgeActive = false
        }
    }

    /// 隨手記的抽屜開著時，從這本畫到抽屜底下（v12.16.1，使用者：畫到交界就該停，被蓋住的地方不要留筆跡）：
    /// 放開後把這一筆從第一次越過交界的地方切斷，後面不要。回傳 true＝切過了（就不再做停筆變形）
    private func trimUnderDrawer(_ pv: NotePageView, countBefore: Int) -> Bool {
        guard Drafts.parentDoc === self, let edge = Drafts.edgeX, window != nil else { return false }
        var drawing = pv.canvas.drawing
        let all = drawing.strokes
        guard all.count > countBefore else { return false }
        let canvas = pv.canvas
        let z = max(canvas.zoomScale, 0.0001)
        // 交界（螢幕座標）換成頁面座標的 x
        let edgeX = canvas.convert(CGPoint(x: edge, y: 0), from: nil).x / z
        var changed = false
        var kept: [PKStroke] = []
        for stroke in all[countBefore...] {
            let path = stroke.path
            var cut: Int?
            for i in 0 ..< path.count where path[i].location.applying(stroke.transform).x > edgeX {
                cut = i
                break
            }
            guard let c = cut else {
                kept.append(stroke)
                continue
            }
            changed = true
            guard c >= 2 else { continue }                       // 一開始就在抽屜底下：整筆不要
            let points = Array(path[0 ..< c])
            var piece = stroke
            piece.path = PKStrokePath(controlPoints: points, creationDate: path.creationDate)
            kept.append(piece)
        }
        guard changed else { return false }
        drawing.strokes = Array(all[..<countBefore]) + kept
        pv.replaceSilently(drawing, updateBaseline: true)
        return true
    }

    /// 隨手記整頁放進來：插在目前這頁後面（筆跡、文字、圖片一起複製過來；這一步不能用「上一步」復原）
    func receiveRows(_ rows: [PageRow]) {
        guard !readOnly, !isBoard else {
            showMessage("rectangle.dashed", isBoard ? "白板不能加頁：用套索圈起來，按「放進筆記本」" : "這本是唯讀的")
            return
        }
        endTextSelection()
        dismissShapeEditor()
        flushAll()
        model.save()
        Store.finishPendingSaves()
        let at = min(focusRow + 1, model.notebook.rows.count)
        guard Store.transferRows(rows, to: model.meta.id, at: model.fullRowIndex(at)) else {
            showMessage("exclamationmark.triangle", "放不進去（存檔失敗）")
            return
        }
        model.reloadFromDisk()                                   // 分冊（v12.17.36）：照範圍重新拿那一段
        clearHistory()
        rebuild()
        layoutDocument()
        jump(toRow: at, page: 0)
        updateLoadedPages()
        updateFocus(force: true)
        showMessage("doc.badge.plus", "放進來了：第 \(at + 1) 頁")
    }

    // MARK: Mac 上的 Claude 連進來改東西（v12.17.0；RemoteAccess.swift）

    /// 一頁的文字方塊、連線（和圖片）一起換掉（一步復原），捲過去讓使用者看到，跳一句提示
    func remoteApply(pageID: UUID, texts: [TextBox], links: [BoxLink], images: [ImageBox]? = nil,
                     focus: CGRect?, message: String?) {
        endTextSelection()
        dismissShapeEditor()
        deselectLink()
        let oldTexts = model.texts(of: pageID)
        let oldLinks = model.links(of: pageID)
        let oldImages = model.images(of: pageID)
        guard oldTexts != texts || oldLinks != links || (images != nil && images != oldImages) else { return }
        let back = history.isUndoing || history.isRedoing
        var texts = texts, images = images
        if !back {                                              // 筆跡不會跟著搬：時間重新算（v12.20.0）
            retie(&texts, old: oldTexts, on: pageID)
            if var list = images { retie(&list, old: oldImages, on: pageID); images = list }
        }
        model.setTexts(texts, pageID: pageID, exact: back)
        model.setLinks(links, pageID: pageID)
        pageViews[pageID]?.syncTexts(texts)
        pageViews[pageID]?.syncLinks(links)
        if let images = images, images != oldImages {
            model.setImages(images, pageID: pageID, exact: back)
            pageViews[pageID]?.syncImages(images)
        }
        let restoreImages: [ImageBox]? = images == nil ? nil : oldImages
        history.registerUndo(withTarget: self) { notebook in
            notebook.remoteApply(pageID: pageID, texts: oldTexts, links: oldLinks, images: restoreImages, focus: nil, message: nil)
        }
        if let rect = focus, !rect.isNull { reveal(pageID: pageID, pageRect: rect) }
        if let message = message { showMessage("sparkles", message) }
    }

    /// Claude 連線換一頁的紙張（v12.17.14；可以按上一步復原）
    func remoteSetPaper(pageID: UUID, paper: PaperStyle) {
        endTextSelection()
        dismissShapeEditor()
        let before = model.notebook
        var notebook = model.notebook
        for r in notebook.rows.indices {
            if let i = notebook.rows[r].pages.firstIndex(where: { $0.id == pageID }) {
                notebook.rows[r].pages[i].paper = paper
                notebook.rows[r].pages[i].templated = true
            }
        }
        model.notebook = notebook
        model.save()
        if let page = model.page(pageID) { pageViews[pageID]?.updatePaper(page) }
        registerStructureUndo(before, drawings: [:], name: "變更範本")
        showMessage("sparkles", "Claude 換了紙張")
    }

    /// 插幾列新的頁（這一步不能用「上一步」復原，跟隨手記整頁放進來一樣）
    func remoteInsertRows(_ rows: [PageRow], at index: Int, message: String? = nil) -> Int {
        endTextSelection()
        dismissShapeEditor()
        flushAll()
        let at = min(max(index, 0), model.notebook.rows.count)
        model.notebook.rows.insert(contentsOf: rows, at: at)
        model.save()
        for row in rows { for page in row.pages { ActivityLog.touch(pageID: page.id) } }
        clearHistory()
        rebuild()
        layoutDocument()
        jump(toRow: at, page: 0)
        updateLoadedPages()
        updateFocus(force: true)
        if let m = message {
            showMessage("doc.badge.plus", m)
        } else {
            showMessage("sparkles", "Claude 加了 \(rows.count) 頁：從第 \(at + 1) 頁開始")
        }
        return at
    }

    /// 畫面上每個文字方塊實際的範圍（頁面座標，含外框；數學式是排好之後的大小）。只有載入的頁有
    func remoteMeasured(_ pageID: UUID) -> [UUID: CGRect] {
        guard let pv = pageViews[pageID] else { return [:] }
        layoutIfNeeded()
        var result: [UUID: CGRect] = [:]
        for (id, tv) in pv.textViews where !tv.isHidden && !tv.mathNotShown && !tv.laidDistant {
            let r = tv.linkRect
            if r.width > 0 && r.height > 0 { result[id] = r }
        }
        return result
    }

    /// 捲到某一頁的某一塊（白板：把那一塊放在畫面正中間）
    func remoteShow(pageID: UUID, rect: CGRect?) {
        if isBoard {
            guard let r = rect else { return }
            rememberPlace(before: nil)
            _ = showPlace(PlaceMark(page: pageID, x: r.midX, y: r.midY, zoom: nil, auto: true))
            return
        }
        guard let loc = model.location(of: pageID) else { return }
        navigate(toRow: loc.row, page: loc.page)                 // 跳之前自動插旗，使用者可以跳回來
        if let r = rect {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.reveal(pageID: pageID, pageRect: r)
            }
        }
    }

    /// 存下還沒寫進檔案的筆跡（Claude 要看頁面的圖之前）
    func remoteFlush() {
        flushAll()
        Store.finishPendingSaves()
    }

    /// 畫面上看得到的範圍（頁面座標）：白板是看得到的那一塊；筆記本是目前那頁看得到的部分
    func remoteVisibleRect() -> (page: UUID, rect: CGRect)? {
        let rows = model.notebook.rows
        let r = isBoard ? 0 : model.focusRow
        guard rows.indices.contains(r), let rv = rowViews[rows[r].id] else { return nil }
        let index = isBoard ? 0 : rv.currentIndex
        guard rows[r].pages.indices.contains(index), rv.pageFrames.indices.contains(index) else { return nil }
        let page = rows[r].pages[index]
        let pf = rv.pageFrames[index]
        let k = max(pf.width / max(page.spec.width, 1), 0.0001)
        let left = (rv.contentOffset.x - pf.minX) / k
        let top = (outer.contentOffset.y - rv.frame.minY - pf.minY) / k
        let view = CGRect(x: left, y: top, width: rv.bounds.width / k, height: outer.bounds.height / k)
        let full = CGRect(x: 0, y: 0, width: page.spec.width, height: page.spec.height)
        let seen = view.intersection(full)
        return (page.id, seen.isNull ? full : seen)
    }

    // MARK: 心智圖的折疊（v12.16.0；TextLinks.swift 的 MindFold、NotePageView 的圓圈）

    /// 點方塊旁邊的圓圈：收起／展開底下的分支（一步復原）
    func toggleBranch(_ id: UUID, pageID: UUID) {
        guard !readOnly else { return }
        let keep = activeText?.box.id
        endTextSelection()
        var texts = model.texts(of: pageID)
        guard let i = texts.firstIndex(where: { $0.id == id }) else { return }
        texts[i].branchFolded = texts[i].branchFolded == true ? nil : true
        setTextsRecorded(texts, pageID: pageID)
        reselect(keep, pageID: pageID)
    }

    /// 長按圓圈：從這個方塊往下只展開到第 level 層（nil＝全部展開）
    func expandBranch(_ id: UUID, pageID: UUID, level: Int?) {
        guard !readOnly else { return }
        let keep = activeText?.box.id
        endTextSelection()
        let texts = MindFold.expand(model.texts(of: pageID), links: model.links(of: pageID), from: id, level: level)
        setTextsRecorded(texts, pageID: pageID)
        reselect(keep, pageID: pageID)
    }

    /// 收起／展開之後：原本選著的方塊還看得到的話再選回來（「−」才會留著）
    private func reselect(_ id: UUID?, pageID: UUID) {
        guard let id = id, let tv = pageViews[pageID]?.textViews[id], !tv.isHidden else { return }
        activate(tv, edit: false)
    }

    // MARK: 選取一條連線、改它的樣子（v12.14.0）

    private var selectedLink: (pageID: UUID, id: UUID, at: CGPoint)?   // at：點到的地方（頁面座標），小工具列放在它上面
    private lazy var linkBar = LinkBar(host: self)

    private func linkHit(at p: CGPoint) -> (NotePageView, BoxLink)? {
        for pv in pageViews.values {
            let local = pv.convert(p, from: self)
            guard pv.bounds.contains(local) else { continue }
            if let link = pv.linkHit(at: local) { return (pv, link) }
        }
        return nil
    }

    private func selectLink(_ link: BoxLink, on pv: NotePageView, at p: CGPoint) {
        let s = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
        let local = pv.convert(p, from: self)
        selectedLink = (pv.page.id, link.id, CGPoint(x: local.x / s, y: local.y / s))
        pv.selectedLink = link.id
        if linkBar.superview == nil { addSubview(linkBar) }
        bringSubviewToFront(linkBar)
        linkBar.refresh(link, dark: pv.page.isDarkBackground)
        positionLinkBar()
    }

    func deselectLink() {
        guard let chosen = selectedLink else { return }
        selectedLink = nil
        pageViews[chosen.pageID]?.selectedLink = nil
        linkBar.removeFromSuperview()
    }

    private func positionLinkBar() {
        guard let chosen = selectedLink, linkBar.superview != nil else { return }
        guard let pv = pageViews[chosen.pageID], pv.window != nil else {
            deselectLink()
            return
        }
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let p = convert(CGPoint(x: chosen.at.x * s, y: chosen.at.y * s), from: pv)
        let size = LinkBar.size
        var y = p.y - 26 - size.height
        if y < 8 { y = p.y + 26 }
        let x = min(max(p.x - size.width / 2, 8), max(8, bounds.width - size.width - 8))
        linkBar.frame = clearOfPens(CGRect(x: x, y: y, width: size.width, height: size.height))
    }

    /// 改連線並登記一步復原
    func setLinksRecorded(_ links: [BoxLink], pageID: UUID) {
        let old = model.links(of: pageID)
        guard old != links else { return }
        model.setLinks(links, pageID: pageID)
        pageViews[pageID]?.syncLinks(links)
        history.registerUndo(withTarget: self) { notebook in
            notebook.deselectLink()
            notebook.setLinksRecorded(old, pageID: pageID)
        }
    }

    /// 小工具列改選取中那一條線的樣子
    func updateSelectedLink(_ change: (inout BoxLink) -> Void) {
        guard let chosen = selectedLink else { return }
        var links = model.links(of: chosen.pageID)
        guard let i = links.firstIndex(where: { $0.id == chosen.id }) else { return }
        change(&links[i])
        setLinksRecorded(links, pageID: chosen.pageID)
        linkBar.refresh(links[i], dark: model.page(chosen.pageID)?.isDarkBackground ?? false)
    }

    /// 線的顏色（v12.20.0）：跟筆、文字同一個面板，多一排「預設」
    func showLinkColors(from button: UIView) {
        guard let chosen = selectedLink, let link = model.links(of: chosen.pageID).first(where: { $0.id == chosen.id }) else { return }
        let dark = model.page(chosen.pageID)?.isDarkBackground ?? false
        let standard = ColorPanel.Standard(
            color: BoxLinkPath.standard(dark: dark), using: link.rgb == nil,
            note: "「設成預設」：\(dark ? "深色" : "淺色")的紙上，沒有另外選過顏色的線都跟著換。",
            use: { [weak self] in self?.recolorLink(chosen.id, nil) },
            save: { [weak self] rgb in
                UserDefaults.standard.set(Array(rgb.prefix(3)), forKey: BoxLinkPath.standardKey(dark: dark))
                self?.recolorLink(chosen.id, nil)
                for view in Self.openViews.allObjects { view.refreshLinks() }
            })
        ColorPanel.show(from: button, now: link.rgb ?? BoxLinkPath.standard(dark: dark), dark: dark, standard: standard) { [weak self] rgb in
            self?.recolorLink(chosen.id, Array(rgb.prefix(3)))
        }
    }

    private func recolorLink(_ id: UUID, _ rgb: [Double]?) {
        guard selectedLink?.id == id else { return }                    // 已經換成別條線了
        updateSelectedLink { $0.rgb = rgb }
    }

    /// 預設顏色換了：打開著的頁重畫線
    private func refreshLinks() {
        for (id, pv) in pageViews { pv.syncLinks(model.links(of: id)) }
        if let chosen = selectedLink, let link = model.links(of: chosen.pageID).first(where: { $0.id == chosen.id }) {
            linkBar.refresh(link, dark: model.page(chosen.pageID)?.isDarkBackground ?? false)
        }
    }

    /// 點的位置在主幹上嗎；這條線的那一束；主幹的字存在哪一條
    private func selectedLinkContext(trunk given: Bool?) -> (link: BoxLink, trunk: Bool, bundle: [BoxLink], owner: BoxLink, pageID: UUID)? {
        guard let chosen = selectedLink, let pv = pageViews[chosen.pageID],
              let link = model.links(of: chosen.pageID).first(where: { $0.id == chosen.id }) else { return nil }
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let laid = pv.laidLinks[link.id]
        let trunk = given ?? laid.map { BoxLinkPath.onTrunk($0, CGPoint(x: chosen.at.x * s, y: chosen.at.y * s)) } ?? false
        // 同一束（同一個方塊、同一邊出來）：主幹的字存在畫出來的那一條（沒有就存在點到的這條）
        let bundle = model.links(of: chosen.pageID).filter { $0.from == link.from && $0.fromSide == link.fromSide && ($0.route ?? 0) == 0 }
        let owner = trunk ? (bundle.first { $0.trunkLabel?.isEmpty == false } ?? link) : link
        return (link, trunk, bundle, owner, chosen.pageID)
    }

    /// 改線上的字（v12.17.20）。trunk：nil＝看點的位置在主幹還是自己那段
    func editSelectedLinkLabel(trunk given: Bool? = nil) {
        guard !readOnly, let c = selectedLinkContext(trunk: given) else { return }
        let current = c.trunk ? (c.owner.trunkLabel ?? "") : (c.link.label ?? "")
        let alert = UIAlertController(title: c.trunk ? "主幹上的字" : "這條線上的字",
                                      message: c.trunk ? "同一個方塊、同一邊出來的幾條線，分岔前共用的那段。清空＝拿掉" : "清空＝拿掉",
                                      preferredStyle: .alert)
        alert.addTextField { field in
            field.text = current
            field.placeholder = c.trunk ? "例如：依據判別式" : "例如：Δ>0"
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "好", style: .default) { [weak self, weak alert] _ in
            let raw = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let value: String? = raw.isEmpty ? nil : raw.replacingOccurrences(of: "\\n", with: "\n")   // 打 \n 換行
            if let v = value { LinkLabelRecent.add(v) }
            self?.setSelectedLinkLabel(value, trunk: c.trunk)
        })
        Presenter.present(alert)
    }

    /// 線上的字直接設成這個（選單的常用、最近用過；nil＝拿掉）
    /// preset＝選單上的常用字：線換成那個字的固定顏色；不是主幹的話改成直線（v12.17.33）
    func setSelectedLinkLabel(_ value: String?, trunk given: Bool? = nil, preset: Bool = false) {
        guard !readOnly, let c = selectedLinkContext(trunk: given) else { return }
        let color = preset ? value.flatMap { LinkBar.presetColors[$0] } : nil
        changeSelectedLinkLabel(c) { links in
            for i in links.indices {
                if c.trunk {
                    if links[i].id == c.owner.id { links[i].trunkLabel = value }
                    else if c.bundle.contains(where: { $0.id == links[i].id }) { links[i].trunkLabel = nil }
                    if let color = color, c.bundle.contains(where: { $0.id == links[i].id }) { links[i].rgb = color }
                } else if links[i].id == c.link.id {
                    links[i].label = value
                    if preset, value != nil {
                        if let color = color { links[i].rgb = color }
                        links[i].route = 1
                        links[i].arrow = nil                                   // 尾端箭頭
                        if value == "範例", links[i].labelFontSize == nil { links[i].labelFontSize = 17 }   // 跟使用者的範例截圖一樣大
                    }
                }
            }
        }
    }

    /// 線上字的大小（主幹的字跟著存字的那一條）
    func setSelectedLinkLabelSize(_ size: Double?) {
        guard !readOnly, let c = selectedLinkContext(trunk: nil) else { return }
        let target = c.link.label?.isEmpty == false ? c.link.id : (c.bundle.first { $0.trunkLabel?.isEmpty == false }?.id ?? c.link.id)
        changeSelectedLinkLabel(c) { links in
            for i in links.indices where links[i].id == target || links[i].id == c.link.id { links[i].labelFontSize = size }
        }
    }

    /// 改完字：主幹、分支放不下字時，把這一束的目標（連同後面的分支）往外推。一步復原
    private func changeSelectedLinkLabel(_ c: (link: BoxLink, trunk: Bool, bundle: [BoxLink], owner: BoxLink, pageID: UUID),
                                         _ change: (inout [BoxLink]) -> Void) {
        var links = model.links(of: c.pageID)
        change(&links)
        // v12.17.22（使用者：寫了「依據判別式」之後根據字的大小移動一下）
        let newBundle = links.filter { l in c.bundle.contains { $0.id == l.id } }
        if let page = model.page(c.pageID),
           let moved = pushBundleForLabel(from: c.link.from, side: c.link.fromSide, bundle: newBundle.isEmpty ? [c.link] : newBundle, page: page) {
            let keep = selectedLink
            restoreTextsAndLinks(pageID: c.pageID, texts: moved, links: links)
            if let k = keep, let pv = pageViews[k.pageID], let l = links.first(where: { $0.id == k.id }) {   // 選取留著，方便再改
                let s = pv.bounds.width / max(pv.page.spec.width, 1)
                selectLink(l, on: pv, at: convert(CGPoint(x: k.at.x * s, y: k.at.y * s), from: pv))
            }
        } else {
            setLinksRecorded(links, pageID: c.pageID)
            if let l = links.first(where: { $0.id == c.link.id }) { linkBar.refresh(l, dark: model.page(c.pageID)?.isDarkBackground ?? false) }
        }
    }

    /// 主幹的字要多長：字寬＋左右各留一點＋兩頭的短線。目標方塊比這個近 → 整束（和後面接的）往外推。回傳推過的方塊；不用推＝nil
    private func pushBundleForLabel(from: UUID, side: Int, bundle: [BoxLink], page: NotePage) -> [TextBox]? {
        var texts = model.texts(of: page.id)
        guard let src = texts.first(where: { $0.id == from }) else { return nil }
        let k = pageScaleFactor(page.spec)
        let a = BoxLinkPath.anchor(PageRenderer.textFrameRect(src, page: page), side: side)
        let n = BoxLinkPath.normal(side)
        func long(_ t: String?, _ pt: CGFloat) -> CGFloat {
            guard let t = t, !t.isEmpty else { return 0 }
            let size = BoxLinkPath.labelSize(t, scale: 1, size: pt)
            return (n.x != 0 ? size.width : size.height) + 16
        }
        // 主幹的字＋分岔後最長的那個字（各留一點空白）＋兩頭短線＋一小段
        let trunk = bundle.map { long($0.trunkLabel, $0.labelPoint) }.max() ?? 0
        let branch = bundle.map { long($0.label, $0.labelPoint) }.max() ?? 0
        guard trunk + branch > 0 else { return nil }
        let need = trunk + branch + 8 + 16 * 2 + 24 * k
        var nearest = CGFloat.greatestFiniteMagnitude
        for l in bundle {
            guard let t = texts.first(where: { $0.id == l.to }) else { continue }
            let r = PageRenderer.textFrameRect(t, page: page)
            let edge = n.x > 0 ? r.minX - a.x : n.x < 0 ? a.x - r.maxX : n.y > 0 ? r.minY - a.y : a.y - r.maxY
            nearest = min(nearest, edge)
        }
        guard nearest < need, nearest > -10000 else { return nil }
        let push = need - nearest
        // 整束的目標和後面接的全部（不含起點自己）
        let links = model.links(of: page.id)
        var moving = Set(bundle.map { $0.to })
        var stack = Array(moving)
        while let id = stack.popLast() {
            for l in links where l.from == id && l.to != from && moving.insert(l.to).inserted { stack.append(l.to) }
        }
        moving.remove(from)
        for i in texts.indices where moving.contains(texts[i].id) {
            texts[i].x = max(texts[i].x + n.x * push, 0)
            texts[i].y = max(texts[i].y + n.y * push, 0)
        }
        return texts
    }

    func deleteSelectedLink() {
        guard let chosen = selectedLink else { return }
        var links = model.links(of: chosen.pageID)
        links.removeAll { $0.id == chosen.id }
        deselectLink()
        setLinksRecorded(links, pageID: chosen.pageID)
    }

    // MARK: 一鍵整理（v12.14.0，使用者要求：畫很大的時候圈選起來一鍵校正——連線多的給顏色、字放大）

    /// 跟某個方塊連在一起的全部方塊（順著線一直找）
    private func connectedTexts(from start: UUID, pageID: UUID) -> Set<UUID> {
        let links = model.links(of: pageID)
        var seen: Set<UUID> = [start]
        var queue = [start]
        while let id = queue.popLast() {
            for link in links where link.from == id || link.to == id {
                let other = link.from == id ? link.to : link.from
                if seen.insert(other).inserted { queue.append(other) }
            }
        }
        return seen
    }

    /// 整理一群文字方塊（套索圈到的，或跟某個方塊連在一起的全部）。v12.15.0（使用者：要考慮更多層、也要整理位置）：
    ///   1. 層級：每一群連在一起的方塊找一個「根」（沒有線指向它、接最多線的那個），從根順著線一層一層往外算第幾層。
    ///   2. 樣子照層級：第 0 層深藍填滿、粗體、字 1.5 倍；第 1 層淡紫藍填滿、粗體、1.25 倍；第 2 層淡紫藍外框、1.1 倍；
    ///      第 3 層以後灰色外框、原本大小。沒有接線的只換成灰色外框。字的大小以這一群裡最小的為準（再整理一次結果一樣）。
    ///   3. 位置：排成一棵樹。原本的線大多是左右接的就往右（或往左）長，大多是上下接的就往下（或往上）長；
    ///      同一層對齊成一欄（一列），下一層的方塊照原本的上下（左右）順序排在上一層的旁邊，根留在原本的位置。
    ///   4. 線改接到兩個方塊互相面對的那兩邊。整個算一步復原
    func tidyTexts(_ ids: Set<UUID>, pageID: UUID) {
        guard !readOnly, let page = model.page(pageID) else { return }
        endTextSelection()
        dismissShapeEditor()
        deselectLink()
        var texts = model.texts(of: pageID)
        var links = model.links(of: pageID)
        let chosen = Set(texts.filter { ids.contains($0.id) && !$0.isMarkdownPage }.map { $0.id })
        let inner = links.filter { chosen.contains($0.from) && chosen.contains($0.to) && $0.from != $0.to }
        guard chosen.count >= 2, !inner.isEmpty else {
            showMessage("wand.and.stars", "圈到的文字方塊之間沒有連線，沒有東西可以整理")
            return
        }
        var neighbors: [UUID: [UUID]] = [:]
        var indegree: [UUID: Int] = [:]
        var degree: [UUID: Int] = [:]
        var sideVotes = 0                                          // 左右接的線 +1、上下接的 -1
        for link in inner {
            neighbors[link.from, default: []].append(link.to)
            neighbors[link.to, default: []].append(link.from)
            indegree[link.to, default: 0] += 1
            degree[link.from, default: 0] += 1
            degree[link.to, default: 0] += 1
            sideVotes += (link.fromSide == 1 || link.fromSide == 3) ? 1 : -1
        }
        var index: [UUID: Int] = [:]
        for (i, t) in texts.enumerated() { index[t.id] = i }
        var original: [UUID: CGRect] = [:]
        for t in texts where chosen.contains(t.id) { original[t.id] = PageRenderer.textFrameRect(t, page: page) }
        let horizontal = true                                     // 心智圖：一律往左右長（v12.15.1）
        _ = sideVotes
        func mainCenter(_ r: CGRect) -> CGFloat { horizontal ? r.midX : r.midY }
        func crossCenter(_ r: CGRect) -> CGFloat { horizontal ? r.midY : r.midX }

        // 1. 每一群：找根，從根往外一層一層（BFS）
        var depth: [UUID: Int] = [:]
        var children: [UUID: [UUID]] = [:]
        var roots: [UUID] = []
        var unvisited = Set(chosen.filter { (degree[$0] ?? 0) > 0 })
        while let start = unvisited.first {
            var group: Set<UUID> = [start]
            var stack = [start]
            while let id = stack.popLast() {
                for other in neighbors[id] ?? [] where group.insert(other).inserted { stack.append(other) }
            }
            unvisited.subtract(group)
            let root = group.max { a, b in
                let ka = ((indegree[a] ?? 0) == 0 ? 1 : 0, degree[a] ?? 0)
                let kb = ((indegree[b] ?? 0) == 0 ? 1 : 0, degree[b] ?? 0)
                return ka.0 != kb.0 ? ka.0 < kb.0 : ka.1 < kb.1
            } ?? start
            roots.append(root)
            depth[root] = 0
            var queue = [root]
            var head = 0
            while head < queue.count {
                let id = queue[head]
                head += 1
                let next = (neighbors[id] ?? []).filter { depth[$0] == nil }
                let ordered = Array(Set(next)).sorted { a, b in
                    crossCenter(original[a] ?? CGRect.zero) < crossCenter(original[b] ?? CGRect.zero)
                }
                for child in ordered {
                    depth[child] = (depth[id] ?? 0) + 1
                    children[id, default: []].append(child)
                    queue.append(child)
                }
            }
        }
        let maxDepth = depth.values.max() ?? 0

        // 2. 樣子
        let hubFill: [Double] = [0.27, 0.33, 0.83]
        let midFill: [Double] = [0.53, 0.58, 0.95]
        let leafFill: [Double] = [0.5, 0.5, 0.5]
        func factor(_ level: Int?) -> CGFloat {
            switch level {
            case 0?: return 1.5
            case 1?: return 1.25
            case 2?: return 1.1
            default: return 1
            }
        }
        func styleFill(_ level: Int?) -> ([Double], Int) {
            switch level {
            case 0?: return (hubFill, 0)
            case 1?: return (midFill, 0)
            case 2?: return (midFill, 2)
            default: return (leafFill, 2)
            }
        }
        // 原本的字級：整理過的方塊（tidyLevel 記著當時排在第幾層）先除掉當時放大的倍數，所以再整理一次結果一樣
        var base = CGFloat.greatestFiniteMagnitude
        for t in texts where chosen.contains(t.id) {
            let before: Int? = (t.tidyLevel ?? -1) >= 0 ? t.tidyLevel : nil
            base = min(base, t.fontSize / factor(before))
        }
        if base == CGFloat.greatestFiniteMagnitude { base = 16 }
        base = (base * 100).rounded() / 100                    // 去掉除法的小誤差，再整理一次才會一模一樣
        let plain: [Double] = page.isDarkBackground ? [1, 1, 1, 1] : [0, 0, 0, 1]
        for i in texts.indices where chosen.contains(texts[i].id) {
            let level = depth[texts[i].id]
            var size = base
            var bold = false
            var fill = leafFill
            var mode = 2
            switch level {
            case 0?:
                size = base * 1.5
                bold = true
                fill = hubFill
                mode = 0
            case 1?:
                size = base * 1.25
                bold = true
                fill = midFill
                mode = 0
            case 2?:
                size = base * 1.1
                fill = midFill
            default:
                break
            }
            let ratio = size / max(texts[i].fontSize, 1)
            texts[i].tidyLevel = level ?? -1
            texts[i].fontSize = size
            texts[i].bold = bold
            texts[i].fill = fill
            texts[i].fillMode = mode
            texts[i].shape = texts[i].shape ?? 1
            texts[i].rgba = TextBoxStyle.readable(text: plain, fill: fill, mode: mode)
            texts[i].width *= ratio
            if let fixed = texts[i].fixedWidth { texts[i].fixedWidth = fixed * ratio }
            texts[i].scaleView(ratio)
        }
        var sizes: [UUID: CGSize] = [:]
        for t in texts where chosen.contains(t.id) { sizes[t.id] = PageRenderer.textFrameRect(t, page: page).size }
        func mainSize(_ id: UUID) -> CGFloat { horizontal ? (sizes[id]?.width ?? 0) : (sizes[id]?.height ?? 0) }
        func crossSize(_ id: UUID) -> CGFloat { horizontal ? (sizes[id]?.height ?? 0) : (sizes[id]?.width ?? 0) }

        // 3. 位置（v12.15.1，使用者：要有心智圖的感覺、太擠）：根留在原本的位置，第一層分到左右兩邊
        //    （原本就在根左邊的放左邊，其他的讓兩邊差不多一樣多），每一邊往外一層一層長、同一層對齊成一欄；間距比較寬
        let gapMain = base * 4.5
        let gapCross = base * 1.6
        func width(_ id: UUID) -> CGFloat { sizes[id]?.width ?? 0 }
        func height(_ id: UUID) -> CGFloat { sizes[id]?.height ?? 0 }
        var target: [UUID: CGRect] = [:]
        var sideOf: [UUID: CGFloat] = [:]                          // 在根的右邊 +1、左邊 −1、根 0
        var membersOf: [UUID: [UUID]] = [:]                        // 每一群有哪些方塊
        for root in roots {
            guard let rootRect = original[root] else { continue }
            var span: [UUID: CGFloat] = [:]
            func measure(_ id: UUID) -> CGFloat {
                let kids = children[id] ?? []
                var total: CGFloat = 0
                for (k, child) in kids.enumerated() { total += measure(child) + (k > 0 ? gapCross : 0) }
                let value = max(height(id), total)
                span[id] = value
                return value
            }
            let firsts = (children[root] ?? []).sorted { (original[$0]?.midY ?? 0) < (original[$1]?.midY ?? 0) }
            for c in firsts { _ = measure(c) }
            let half = firsts.reduce(CGFloat(0)) { $0 + (span[$1] ?? 0) } / 2
            var right: [UUID] = []
            var left: [UUID] = []
            var rightSpan: CGFloat = 0
            var leftSpan: CGFloat = 0
            var pending: [UUID] = []
            for c in firsts {
                if (original[c]?.midX ?? 0) < rootRect.minX {
                    left.append(c)
                    leftSpan += span[c] ?? 0
                } else {
                    pending.append(c)
                }
            }
            for c in pending {
                let size = span[c] ?? 0
                if rightSpan + size / 2 <= half || leftSpan >= half || pending.count == 1 {
                    right.append(c)
                    rightSpan += size
                } else {
                    left.append(c)
                    leftSpan += size
                }
            }
            left.sort { (original[$0]?.midY ?? 0) < (original[$1]?.midY ?? 0) }
            let rootSize = sizes[root] ?? rootRect.size
            target[root] = CGRect(x: rootRect.midX - rootSize.width / 2, y: rootRect.midY - rootSize.height / 2,
                                  width: rootSize.width, height: rootSize.height)
            sideOf[root] = 0
            membersOf[root] = [root]
            for (kids, dir) in [(right, CGFloat(1)), (left, CGFloat(-1))] where !kids.isEmpty {
                // 這一邊每一層最寬多少 → 每一層靠根那一邊離根中心多遠
                var levelW: [Int: CGFloat] = [:]
                var stack = kids
                while let id = stack.popLast() {
                    let d = depth[id] ?? 1
                    levelW[d] = max(levelW[d] ?? 0, width(id))
                    stack.append(contentsOf: children[id] ?? [])
                }
                var edge: [Int: CGFloat] = [:]
                var cursor = rootSize.width / 2 + gapMain
                for d in 1 ... max(levelW.keys.max() ?? 1, 1) {
                    edge[d] = cursor
                    cursor += (levelW[d] ?? 0) + gapMain
                }
                func put(_ id: UUID, _ top: CGFloat) {
                    let mine = span[id] ?? height(id)
                    let w = width(id)
                    let h = height(id)
                    let near = rootRect.midX + dir * (edge[depth[id] ?? 1] ?? 0)
                    target[id] = CGRect(x: dir > 0 ? near : near - w, y: top + mine / 2 - h / 2, width: w, height: h)
                    sideOf[id] = dir
                    membersOf[root, default: []].append(id)
                    let sub = children[id] ?? []
                    var total: CGFloat = 0
                    for (k, child) in sub.enumerated() { total += (span[child] ?? 0) + (k > 0 ? gapCross : 0) }
                    var y = top + (mine - total) / 2
                    for child in sub {
                        put(child, y)
                        y += (span[child] ?? 0) + gapCross
                    }
                }
                var sideTotal: CGFloat = 0
                for (k, c) in kids.enumerated() { sideTotal += (span[c] ?? 0) + (k > 0 ? gapCross : 0) }
                var y = rootRect.midY - sideTotal / 2
                for c in kids {
                    put(c, y)
                    y += (span[c] ?? 0) + gapCross
                }
            }
        }
        // 不同群之間不要疊在一起（v12.15.2）：照原本的上下順序，後面的群跟前面的重疊就往下移
        var placedBoxes: [CGRect] = []
        let orderedRoots = roots.sorted { (original[$0]?.midY ?? 0) < (original[$1]?.midY ?? 0) }
        for root in orderedRoots {
            let members = membersOf[root] ?? []
            var box = CGRect.null
            for id in members { if let r = target[id] { box = box.union(r) } }
            guard !box.isNull else { continue }
            var shift: CGFloat = 0
            var moved = true
            var guardCount = 0
            while moved && guardCount < 50 {
                moved = false
                guardCount += 1
                let now = box.offsetBy(dx: 0, dy: shift)
                for other in placedBoxes where now.insetBy(dx: -gapCross, dy: -gapCross).intersects(other) {
                    shift += other.maxY + gapCross * 2 - now.minY
                    moved = true
                    break
                }
            }
            if shift != 0 {
                for id in members { if let r = target[id] { target[id] = r.offsetBy(dx: 0, dy: shift) } }
            }
            placedBoxes.append(box.offsetBy(dx: 0, dy: shift))
        }
        for (id, rect) in target {
            guard let i = index[id] else { continue }
            let now = PageRenderer.textFrameRect(texts[i], page: page)
            texts[i].x = (max(texts[i].x + rect.minX - now.minX, 0) * 2).rounded() / 2   // 對齊半點：再整理一次位置一模一樣
            texts[i].y = (max(texts[i].y + rect.minY - now.minY, 0) * 2).rounded() / 2
        }
        // 沒接線的：中心不動
        for i in texts.indices where chosen.contains(texts[i].id) && target[texts[i].id] == nil {
            guard let before = original[texts[i].id] else { continue }
            let after = PageRenderer.textFrameRect(texts[i], page: page)
            texts[i].x = max(texts[i].x + before.midX - after.midX, 0)
            texts[i].y = max(texts[i].y + before.midY - after.midY, 0)
        }
        // 4. 線接到互相面對的兩邊
        var frames: [UUID: CGRect] = [:]
        for t in texts where chosen.contains(t.id) { frames[t.id] = PageRenderer.textFrameRect(t, page: page) }
        // 心智圖（v12.15.2）：線一律接左右兩邊。上下排在同一欄的兩個，從外側繞（不要穿過中間的方塊）
        for i in links.indices {
            guard let a = frames[links[i].from], let b = frames[links[i].to] else { continue }
            if a.minX < b.maxX && b.minX < a.maxX {
                let s = sideOf[links[i].from] ?? sideOf[links[i].to] ?? 1
                let outer = (s != 0 ? s : (sideOf[links[i].to] ?? 1)) < 0 ? 3 : 1
                links[i].fromSide = outer
                links[i].toSide = outer
            } else if b.midX > a.midX {
                links[i].fromSide = 1
                links[i].toSide = 3
            } else {
                links[i].fromSide = 3
                links[i].toSide = 1
            }
        }
        setTextsRecorded(texts, pageID: pageID)
        setLinksRecorded(links, pageID: pageID)
        showMessage("wand.and.stars", "整理了 \(chosen.count) 個方塊：分成 \(maxDepth + 1) 層，照層級排好位置。不喜歡按復原 ↶")
    }

    /// 排整齊（v12.17.20，使用者：只想排整齊，例如 PDE 跟中間的 Neumann 對齊，不要改格式）：
    /// 根不動；每個方塊的子方塊照原本在哪一側（左右或上下）各排成一欄（一列），靠父方塊那一邊對齊，
    /// 跟父方塊的距離照原本最近的那個；上下順序照原本、間距平均（保留原本的總長，最少 8 點）；
    /// 子方塊是奇數個時中間那個跟父方塊同高，偶數個時整群的中間跟父方塊同高。字、顏色、外框、寬度、線接的邊都不動。一步復原
    func alignTexts(_ ids: Set<UUID>, pageID: UUID) {
        guard !readOnly, let page = model.page(pageID) else { return }
        endTextSelection()
        dismissShapeEditor()
        deselectLink()
        var texts = model.texts(of: pageID)
        let links = model.links(of: pageID)
        let chosen = Set(texts.filter { ids.contains($0.id) && !$0.isMarkdownPage }.map { $0.id })
        let inner = links.filter { chosen.contains($0.from) && chosen.contains($0.to) && $0.from != $0.to }
        guard chosen.count >= 2, !inner.isEmpty else {
            showMessage("align.horizontal.left", "圈到的文字方塊之間沒有連線，沒有東西可以排")
            return
        }
        var original: [UUID: CGRect] = [:]
        for t in texts where chosen.contains(t.id) { original[t.id] = PageRenderer.textFrameRect(t, page: page) }
        var neighbors: [UUID: [UUID]] = [:]
        var indegree: [UUID: Int] = [:]
        var outLinks: [UUID: [BoxLink]] = [:]
        for link in inner {
            neighbors[link.from, default: []].append(link.to)
            neighbors[link.to, default: []].append(link.from)
            indegree[link.to, default: 0] += 1
            outLinks[link.from, default: []].append(link)
        }
        // 每一群找根（沒有線指向它、接最多線），從根往外一層一層
        var children: [UUID: [UUID]] = [:]
        var roots: [UUID] = []
        var seen = Set<UUID>()
        for id in chosen.sorted(by: { (original[$0]?.minY ?? 0) < (original[$1]?.minY ?? 0) }) where neighbors[id] != nil && !seen.contains(id) {
            var group: Set<UUID> = [id]
            var stack = [id]
            while let x = stack.popLast() {
                for o in neighbors[x] ?? [] where group.insert(o).inserted { stack.append(o) }
            }
            seen.formUnion(group)
            let root = group.max { a, b in
                let ka = ((indegree[a] ?? 0) == 0 ? 1 : 0, neighbors[a]?.count ?? 0)
                let kb = ((indegree[b] ?? 0) == 0 ? 1 : 0, neighbors[b]?.count ?? 0)
                return ka.0 != kb.0 ? ka.0 < kb.0 : ka.1 < kb.1
            } ?? id
            roots.append(root)
            var visited: Set<UUID> = [root]
            var queue = [root]
            var head = 0
            while head < queue.count {
                let x = queue[head]
                head += 1
                for o in neighbors[x] ?? [] where visited.insert(o).inserted {
                    children[x, default: []].append(o)
                    queue.append(o)
                }
            }
        }
        var placed: [UUID: CGRect] = [:]
        func place(_ parent: UUID) {
            guard let p = placed[parent], let p0 = original[parent] else { return }
            let kids = children[parent] ?? []
            // 這個方塊的線大多是上下接的 → 子方塊排成一列；不然排成一欄
            let vertical = (outLinks[parent] ?? []).filter { $0.fromSide == 0 || $0.fromSide == 2 }.count * 2 > (outLinks[parent] ?? []).count
            var sides: [CGFloat: [UUID]] = [:]
            for k in kids {
                guard let r = original[k] else { continue }
                let side: CGFloat = vertical ? (r.midY >= p0.midY ? 1 : -1) : (r.midX >= p0.midX ? 1 : -1)
                sides[side, default: []].append(k)
            }
            for (side, group) in sides {
                let ordered = group.sorted { vertical ? original[$0]!.midX < original[$1]!.midX : original[$0]!.midY < original[$1]!.midY }
                let rects = ordered.map { original[$0]! }
                // 跟父方塊的距離：原本最近的那個
                let gap: CGFloat = vertical
                    ? (side > 0 ? rects.map { $0.minY - p0.maxY }.min()! : rects.map { p0.minY - $0.maxY }.min()!)
                    : (side > 0 ? rects.map { $0.minX - p0.maxX }.min()! : rects.map { p0.minX - $0.maxX }.min()!)
                let gapMain = max(gap, 16)
                let lengths = rects.map { vertical ? $0.width : $0.height }
                let total = lengths.reduce(0, +)
                let first = vertical ? rects.map { $0.minX }.min()! : rects.map { $0.minY }.min()!
                let last = vertical ? rects.map { $0.maxX }.max()! : rects.map { $0.maxY }.max()!
                let between = ordered.count > 1 ? max((last - first - total) / CGFloat(ordered.count - 1), 8) : 0
                var offsets: [CGFloat] = []
                var cursor: CGFloat = 0
                for l in lengths {
                    offsets.append(cursor)
                    cursor += l + between
                }
                let span = cursor - between
                let pivot: CGFloat
                if ordered.count % 2 == 1 {
                    let m = ordered.count / 2
                    pivot = offsets[m] + lengths[m] / 2
                } else {
                    pivot = span / 2
                }
                let center = vertical ? p.midX : p.midY
                for (i, k) in ordered.enumerated() {
                    let r = rects[i]
                    let along = center - pivot + offsets[i]
                    let rect: CGRect
                    if vertical {
                        let y = side > 0 ? p.maxY + gapMain : p.minY - gapMain - r.height
                        rect = CGRect(x: along, y: y, width: r.width, height: r.height)
                    } else {
                        let x = side > 0 ? p.maxX + gapMain : p.minX - gapMain - r.width
                        rect = CGRect(x: x, y: along, width: r.width, height: r.height)
                    }
                    placed[k] = rect
                    place(k)
                }
            }
        }
        for root in roots {
            placed[root] = original[root]
            place(root)
        }
        var moved = 0
        for i in texts.indices {
            guard let target = placed[texts[i].id], let before = original[texts[i].id] else { continue }
            let dx = target.minX - before.minX
            let dy = target.minY - before.minY
            if abs(dx) < 0.25 && abs(dy) < 0.25 { continue }
            texts[i].x = ((max(texts[i].x + dx, 0)) * 2).rounded() / 2
            texts[i].y = ((max(texts[i].y + dy, 0)) * 2).rounded() / 2
            moved += 1
        }
        setTextsRecorded(texts, pageID: pageID)
        showMessage("align.horizontal.left", moved == 0 ? "已經是整齊的了" : "排整齊了 \(moved) 個方塊（樣子沒改）。不喜歡按復原 ↶")
    }

    /// 模板（v12.17.56；TextTemplates.swift）：整個套到選取的方塊（框、字級、粗體、顏色、對齊、畫記），一步復原
    func applyTextTemplate(_ t: TextTemplate) {
        guard let tv = activeText, let page = model.page(tv.pageID) else { return }
        let k = pageScaleFactor(page.spec)
        let auto = TextDefaults.rgba(model.meta.id) ?? defaultTextRGBA(pdf: !page.isDarkBackground)
        updateActive { t.apply(to: &$0, scale: k, autoRGBA: auto) }
    }

    /// 選取的方塊現在的樣子（新增模板時先照它填）
    func activeTextTemplate() -> TextTemplate? {
        guard let tv = activeText, let page = model.page(tv.pageID) else { return nil }
        return TextTemplate(name: "", box: tv.box, scale: pageScaleFactor(page.spec))
    }

    /// 「套用預設」：字級（A4 為準）也照預設（v12.17.77）
    private func applyDefaultSize(_ size: Double) {
        guard let tv = activeText, let page = model.page(tv.pageID) else { return }
        let k = pageScaleFactor(page.spec)
        updateActive { $0.fontSize = CGFloat(size) * k }
    }

    /// 卡片樣式面板一打開要顯示的表格樣子（沒有表格＝nil，面板就沒有那一段）
    private func tableLook(of box: TextBox) -> TableLook? {
        guard TableLook.applies(to: box) else { return nil }
        var look = box.table ?? TableLook.saved(for: box.rgba)
        if look.lines == nil { look.lines = box.isAiry ? 2 : 1 }
        return look
    }

    /// 表格的線（v12.17.80）。everywhere：存成預設，沒有另外選過的表格都跟著換
    private func applyTableLook(_ look: TableLook, everywhere: Bool) {
        guard everywhere, let tv = activeText else {
            updateActive { $0.table = look }
            return
        }
        TableLook.save(look, for: tv.box.rgba)
        updateActive { $0.table = nil }
        for view in Self.openViews.allObjects { view.refreshTables() }
    }

    private func refreshTables() {
        for pv in pageViews.values {
            for tv in pv.textViews.values where TableLook.applies(to: tv.box) { tv.update(tv.box) }
        }
    }

    /// 自動測試（tablelook）：預設、顏色、粗細、格子和橫線、全部套用；最後打開面板截圖
    func selfTestTableLook() async -> [String] {
        func ok(_ b: Bool) -> String { b ? "對" : "不對" }
        guard let pv = boardPV else { return ["白板沒有打開：不對"] }
        var out: [String] = []
        let text = "| 力 | 傳遞粒子 | 範圍 |\n|---|---|---|\n| 強 | 膠子 | $10^{-15}$ m |\n| 電磁 | 光子 | 無限 |\n| 弱 | W、Z | $10^{-18}$ m |"
        @MainActor func ready(_ id: UUID) async -> TextBoxView? {
            for _ in 0 ..< 60 {
                if let tv = pv.textViews[id], tv.renderedFrame != nil, MathRenderer.shared.cached(MathRenderer.request(for: tv.box, pageWidth: pv.page.spec.width)) != nil { break }
                try? await Task.sleep(for: .seconds(0.5))
            }
            try? await Task.sleep(for: .seconds(0.4))
            return pv.textViews[id]
        }
        @MainActor func add(_ x: CGFloat, _ y: CGFloat, airy: Bool, _ look: TableLook?) async -> TextBoxView? {
            endTextSelection()
            try? await Task.sleep(for: .seconds(0.3))
            pasteNewText(text, at: CGPoint(x: x, y: y))
            guard let id = activeText?.box.id else { return nil }
            updateActive {
                $0.airy = airy
                $0.table = look
            }
            return await ready(id)
        }
        /// 匯出的樣子裡，這種顏色有幾個點
        @MainActor func count(_ tv: TextBoxView, _ rgb: [Double]) -> Int {
            let now = model.page(pv.page.id) ?? pv.page
            guard let cg = PageRenderer.renderCrop(now, crop: PageRenderer.textFrameRect(tv.box, page: now)).cgImage else { return 0 }
            var px = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            CGContext(data: &px, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            return stride(from: 0, to: px.count, by: 4).filter { i in
                (0 ..< 3).allSatisfy { abs(Int(px[i + $0]) - Int(rgb[$0] * 255)) < 14 }
            }.count
        }
        let red = [0.94, 0.44, 0.29], blue = [0.451, 0.722, 1.0]
        guard let plain = await add(30, 330, airy: false, nil), let thin = await add(30, 560, airy: false, TableLook(rgb: red, width: 0, lines: 1)),
              let thick = await add(30, 790, airy: false, TableLook(rgb: red, width: 2, lines: 1)),
              let rows = await add(420, 330, airy: true, nil), let grid = await add(420, 640, airy: true, TableLook(rgb: red, width: 1, lines: 1)) else { return out + ["沒有貼上：不對"] }
        let a = count(thin, red), b = count(thick, red), g = count(grid, red)
        out.append("選紅色：細 \(a) 點、粗 \(b) 點、寬鬆的格子 \(g) 點：\(ok(a > 200 && b > a * 2 && g > 200))")
        out.append("沒選過：一般是格子、寬鬆只有橫線：\(ok(TableLook.css(plain.box).hasSuffix("|g") && TableLook.css(rows.box).hasSuffix("|r") && count(plain, red) < 20))")
        var other = TextBox()
        other.text = "沒有表格 $x$"
        other.markdown = true
        out.append("沒有表格的方塊不受影響：\(ok(TableLook.css(other).isEmpty && tableLook(of: other) == nil))")
        activate(plain, edit: false)
        let id = plain.box.id, rowsID = rows.box.id
        applyTableLook(TableLook(rgb: blue, width: 2, lines: nil), everywhere: true)
        _ = await ready(id)
        _ = await ready(rowsID)
        let p2 = pv.textViews[id].map { count($0, blue) } ?? 0, r2 = pv.textViews[rowsID].map { count($0, blue) } ?? 0, t2 = count(thin, red)
        out.append("所有表格都用藍色粗線：另一個也變了 \(p2)、\(r2) 點，選過紅色的不變 \(t2) 點：\(ok(p2 > 200 && r2 > 200 && abs(t2 - a) < 20))")
        TableLook.save(nil, for: plain.box.rgba)
        refreshTables()
        _ = await ready(id)
        updateActive { $0.table = TableLook(rgb: blue, width: 1, lines: 1) }
        endTextSelection()
        try? await Task.sleep(for: .seconds(0.4))
        history.undo()
        try? await Task.sleep(for: .seconds(0.6))
        let undone = pv.textViews[id]?.box.table == nil
        history.redo()
        try? await Task.sleep(for: .seconds(0.6))
        out.append("上一步、重做：\(ok(undone && pv.textViews[id]?.box.table?.rgb == blue))")
        if let tv = await ready(id) {
            activate(tv, edit: false)
            try? await Task.sleep(for: .seconds(0.6))
            showTextStyle()
        }
        try? await Task.sleep(for: .seconds(2))
        return out
    }

    private func applyTextStyle(fill: [Double]?, mode: Int, shape: Int, back: Int) {
        updateActive { box in
            box.tallNew = nil                                  // 自己選了樣子，就不要再換成長方塊的預設
            TextStyleDefault(fill: fill, fillMode: mode, shape: shape, back: back).dress(&box)
        }
    }

    /// 剛貼上的方塊排好了、真的要在裡面滑：換成長方塊的預設（v12.17.78）。跟貼上同一步，按一次上一步就整個拿掉
    func adoptTallStyle(_ tv: TextBoxView) {
        guard tv.box.tallNew == true, tv.isReeled, !tv.isTyping, let page = model.page(tv.pageID) else { return }
        var box = tv.box
        applyTallDefault(&box, page: page)
        tv.update(box)
        if activeText === tv {
            commit(tv)
        } else {
            model.setTexts(model.texts(of: tv.pageID).map { $0.id == box.id ? box : $0 }, pageID: tv.pageID)
        }
    }

    private func applyTallDefault(_ box: inout TextBox, page: NotePage) {
        box.tallNew = nil
        let plain = TextDefaults.rgba(model.meta.id) ?? defaultTextRGBA(pdf: !page.isDarkBackground)
        TallStyle.load(dark: page.isDarkBackground)?.apply(to: &box, k: pageScaleFactor(page.spec), plain: plain)
    }

    /// 從點拉出來的新方塊：字跟來源一樣；外框跟來源一樣（來源沒有外框：淡紫藍的圓角外框）。
    /// 位置：線接到的那一邊的中點剛好在手指放開的地方（pp，頁面座標）
    /// 設成新方塊預設的模板（v12.17.56；v12.17.57 拉出來、貼上、語音、圖上的字也用）：有就套上去
    @discardableResult
    private func applyDefaultTemplate(_ box: inout TextBox, page: NotePage) -> Bool {
        guard let t = TextTemplates.defaultTemplate else { return false }
        let auto = TextDefaults.rgba(model.meta.id) ?? defaultTextRGBA(pdf: !page.isDarkBackground)
        t.apply(to: &box, scale: pageScaleFactor(page.spec), autoRGBA: auto)
        return true
    }

    private func newLinkedBox(like source: TextBox, arrival: Int, at pp: CGPoint, page: NotePage) -> TextBox {
        var box = TextBox()
        box.fontSize = source.fontSize
        box.bold = source.bold
        box.rgba = source.rgba
        box.align = source.align
        if source.fill != nil {
            box.fill = source.fill
            box.fillMode = source.fillMode
            box.shape = source.shape
        } else {
            box.fill = TextBoxStyle.linkedFill
            box.fillMode = 2
            box.shape = 1
        }
        box.back = source.back
        applyDefaultTemplate(&box, page: page)                // v12.17.57：設了預設模板就照模板（不照來源）
        let font = TextBoxView.font(for: box, scale: 1)
        box.width = ceil(("輸入文字" as NSString).size(withAttributes: [.font: font]).width) + 2
        let content = PageRenderer.textContentRect(box, page: page)
        let frame = PageRenderer.textFrameRect(box, page: page)
        let padX = (frame.width - content.width) / 2
        let padY = (frame.height - content.height) / 2
        switch arrival {
        case 3:
            box.x = pp.x + padX
            box.y = pp.y - content.height / 2
        case 1:
            box.x = pp.x - padX - content.width
            box.y = pp.y - content.height / 2
        case 0:
            box.x = pp.x - content.width / 2
            box.y = pp.y + padY
        default:
            box.x = pp.x - content.width / 2
            box.y = pp.y - padY - content.height
        }
        box.x = min(max(box.x, 0), max(page.spec.width - 40, 0))
        box.y = min(max(box.y, 0), max(page.spec.height - 30, 0))
        return box
    }

    /// 連線的起點（v12.15.1：文字方塊或圖片、卡片都可以）：id、外框（頁面座標）、新方塊照誰的字和外框
    private struct LinkSource {
        let id: UUID
        let rect: CGRect
        let style: TextBox?
    }

    /// 從圖片、卡片新拉出來的方塊：這一本預設的字，淡紫藍圓角外框
    private func plainLinkedStyle(_ pv: NotePageView) -> TextBox {
        var box = TextBox()
        box.fontSize = TextDefaults.size(model.meta.id, dark: pv.page.isDarkBackground) * pageScaleFactor(pv.page.spec)
        box.bold = TextDefaults.bold(model.meta.id)
        box.rgba = TextDefaults.rgba(model.meta.id) ?? defaultTextRGBA(pdf: !pv.page.isDarkBackground)
        return box
    }

    /// 頁面上可以接線的東西（文字方塊、圖片、卡片）裡，pp 落在哪一個上面（頁面座標）
    /// v12.17.10（使用者：拉到另一個方塊的點上也要能接線）：以前要放在方塊裡面（外擴 8 點）才算，放在邊上的點常常沒接到 →
    /// 外擴到畫面上 32 點（含四邊的點），好幾個都在範圍內時選離手指最近的
    private func linkTarget(at pp: CGPoint, on pv: NotePageView, except: UUID) -> (id: UUID, rect: CGRect)? {
        let s = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
        let pad = max(8, 32 / s)
        var best: (id: UUID, rect: CGRect, d: CGFloat)?
        func consider(_ id: UUID, _ r: CGRect) {
            guard r.insetBy(dx: -pad, dy: -pad).contains(pp) else { return }
            let dx = max(r.minX - pp.x, 0, pp.x - r.maxX)
            let dy = max(r.minY - pp.y, 0, pp.y - r.maxY)
            let d = hypot(dx, dy)
            if best == nil || d < best!.d { best = (id, r, d) }
        }
        for other in pv.textViews.values where other.box.id != except && !other.box.isMarkdownPage {
            consider(other.box.id, other.linkRect)
        }
        for image in model.images(of: pv.page.id).reversed() where image.id != except {
            let r = image.isMini ? image.miniRect : CGRect(x: image.x, y: image.y, width: image.width, height: image.height)
            consider(image.id, r)
        }
        return best.map { ($0.id, $0.rect) }
    }

    /// 從四邊的點往外拉（文字方塊、圖片共用）。point：手指在那一頁視圖上的位置
    private func linkDrag(_ src: LinkSource, side: Int, state: UIGestureRecognizer.State, at point: CGPoint,
                          on pv: NotePageView) {
        let s = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
        let pp = CGPoint(x: point.x / s, y: point.y / s)
        let start = BoxLinkPath.anchor(src.rect, side: side)
        let target = linkTarget(at: pp, on: pv, except: src.id)
        let style = src.style ?? plainLinkedStyle(pv)
        // v12.17.11（使用者：拉線時文字工具列擋住）：拉的時候工具列先藏起來，放手再出現
        switch state {
        case .began, .changed:
            textBar.isHidden = true
        default:
            textBar.isHidden = false
        }
        switch state {
        case .began, .changed:
            if let target = target {
                let toSide = BoxLinkPath.dropSide(target.rect, at: pp)
                pv.showLinkPreview(from: start, fromSide: side, to: BoxLinkPath.anchor(target.rect, side: toSide),
                                   toSide: toSide, ghost: nil)
            } else {
                let toSide = BoxLinkPath.arrivalSide(from: start, fromSide: side, to: pp)
                let ghost = PageRenderer.textFrameRect(newLinkedBox(like: style, arrival: toSide, at: pp, page: pv.page), page: pv.page)
                pv.showLinkPreview(from: start, fromSide: side, to: pp, toSide: toSide, ghost: ghost)
            }
        case .ended:
            pv.hideLinkPreview()
            if let target = target {
                toggleLink(from: src, side: side, to: target, toSide: BoxLinkPath.dropSide(target.rect, at: pp), on: pv)
                return
            }
            // 拉得太短（還在點的旁邊）：不算
            guard hypot(pp.x - start.x, pp.y - start.y) * s > 48 else { return }
            addLinkedText(from: src, side: side, at: pp, on: pv)
        default:
            pv.hideLinkPreview()
        }
    }

    /// 從文字方塊四邊的點往外拉（TextBoxView 呼叫）
    private func handleLink(_ tv: TextBoxView, side: Int, state: UIGestureRecognizer.State, at point: CGPoint) {
        guard let pv = pageViews[tv.pageID], tv === activeText else { return }
        linkDrag(LinkSource(id: tv.box.id, rect: tv.linkRect, style: tv.box), side: side, state: state, at: point, on: pv)
    }

    /// 從選取中的圖片、卡片四邊的點往外拉（ImageEditorView 呼叫；v12.15.1）
    func imageLinkDrag(_ box: ImageBox, side: Int, state: UIGestureRecognizer.State, at point: CGPoint) {
        guard let pv = imageEditor?.pageView else { return }
        let rect = box.isMini ? box.miniRect : CGRect(x: box.x, y: box.y, width: box.width, height: box.height)
        linkDrag(LinkSource(id: box.id, rect: rect, style: nil), side: side, state: state, at: point, on: pv)
    }

    /// 兩個東西之間：沒有線就連起來；已經有同方向的線、但這次接的邊不一樣 → 改接到這兩邊（v12.17.62）；
    /// 接的邊一樣（或方向相反）就拿掉。都登記一步復原（v12.17.62，使用者：上一步要能讓箭頭消失）
    private func toggleLink(from src: LinkSource, side: Int, to target: (id: UUID, rect: CGRect), toSide: Int, on pv: NotePageView) {
        let id = pv.page.id
        var links = model.links(of: id)
        let a = src.id
        let b = target.id
        if let i = links.firstIndex(where: { $0.from == a && $0.to == b }), links[i].fromSide != side || links[i].toSide != toSide {
            links[i].fromSide = side
            links[i].toSide = toSide
            showMessage("arrow.triangle.turn.up.right.diamond", "線改接到這兩邊了")
        } else if let i = links.firstIndex(where: { ($0.from == a && $0.to == b) || ($0.from == b && $0.to == a) }) {
            links.remove(at: i)
            showMessage("minus.circle", "這兩個之間的線拿掉了")
        } else {
            links.append(BoxLink(from: a, fromSide: side, to: b, toSide: toSide))
        }
        setLinksRecorded(links, pageID: id)
    }

    private func addLinkedText(from tv: TextBoxView, side: Int, at pp: CGPoint, on pv: NotePageView) {
        addLinkedText(from: LinkSource(id: tv.box.id, rect: tv.linkRect, style: tv.box), side: side, at: pp, on: pv)
    }

    /// 放開的地方多一個文字方塊，跟來源連起來；新的方塊變成選取的（再點一下就能打字）
    private func addLinkedText(from src: LinkSource, side: Int, at pp: CGPoint, on pv: NotePageView) {
        let id = pv.page.id
        let start = BoxLinkPath.anchor(src.rect, side: side)
        let arrival = BoxLinkPath.arrivalSide(from: start, fromSide: side, to: pp)
        let box = newLinkedBox(like: src.style ?? plainLinkedStyle(pv), arrival: arrival, at: pp, page: pv.page)
        let beforeTexts = model.texts(of: id)
        let beforeLinks = model.links(of: id)
        var links = beforeLinks
        links.append(BoxLink(from: src.id, fromSide: side, to: box.id, toSide: arrival))
        model.setLinks(links, pageID: id)
        model.setTexts(model.texts(of: id) + [box], pageID: id)
        pv.syncLinks(links)
        pv.syncTexts(model.texts(of: id))
        // v12.17.62：拉出新方塊＋線一步復原（以前沒登記，上一步拿不掉）
        history.registerUndo(withTarget: self) { notebook in
            notebook.restoreTextsAndLinks(pageID: id, texts: beforeTexts, links: beforeLinks)
        }
        endImageSelection()
        if let created = pv.textViews[box.id] { activate(created, edit: false) }
    }

    /// 自動測試（textlinks、textstyle 場景）：放四個文字方塊（三種外框、一個沒有外框）、三條線，選取其中一個。
    /// panel：順便打開「卡片樣式」面板
    func selfTestLinks(panel: Bool) {
        guard let pv = boardPV ?? pageViews.values.first else { return }
        let id = pv.page.id
        let s = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
        let c = pv.convert(CGPoint(x: bounds.midX, y: bounds.midY), from: self)
        let center = CGPoint(x: c.x / s, y: c.y / s)
        let k = pageScaleFactor(pv.page.spec)
        func make(_ text: String, _ dx: CGFloat, _ dy: CGFloat, fill: [Double]?, mode: Int, shape: Int) -> TextBox {
            var box = TextBox()
            box.text = text
            box.fontSize = 20 * k
            box.x = center.x + dx * k
            box.y = center.y + dy * k
            box.rgba = pv.page.isDarkBackground ? [1, 1, 1, 1] : [0, 0, 0, 1]
            if let fill = fill {
                box.fill = fill
                box.fillMode = mode
                box.shape = shape
                box.rgba = TextBoxStyle.readable(text: box.rgba, fill: fill, mode: mode)
            }
            return box
        }
        let a = make("電磁學", -60, -150, fill: TextBoxStyle.palette[5], mode: 0, shape: 1)
        let b = make("靜電學\n第二行", 160, -60, fill: TextBoxStyle.palette[11], mode: 2, shape: 1)
        let d = make("靜磁學", -260, -40, fill: TextBoxStyle.palette[7], mode: 1, shape: 0)
        let e = make("沒有外框的字", -40, 60, fill: nil, mode: 0, shape: 1)
        let f = make("圓頭", 170, 90, fill: TextBoxStyle.palette[10], mode: 0, shape: 2)
        model.setTexts(model.texts(of: id) + [a, b, d, e, f], pageID: id)
        let links = [BoxLink(from: a.id, fromSide: 1, to: b.id, toSide: 0),
                     BoxLink(from: a.id, fromSide: 3, to: d.id, toSide: 0),
                     BoxLink(from: a.id, fromSide: 2, to: e.id, toSide: 0),
                     BoxLink(from: b.id, fromSide: 2, to: f.id, toSide: 0)]
        model.setLinks(links, pageID: id)
        pv.syncLinks(links)
        pv.syncTexts(model.texts(of: id))
        if let tv = pv.textViews[b.id] {
            activate(tv, edit: false)
            // 從下面的點往左下拉出一個新的（跟手指拉的走同一段程式）
            let from = BoxLinkPath.anchor(tv.linkRect, side: 3)
            addLinkedText(from: tv, side: 3, at: CGPoint(x: from.x - 70 * k, y: from.y + 190 * k), on: pv)
        }
        if let tv = pv.textViews[b.id] { activate(tv, edit: false) }
        if panel {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.showTextStyle() }
        }
    }

    /// 自動測試（frametap 場景，v12.17.63）：點區塊裡的方塊＝選取整個區塊；「編輯裡面」才能選到方塊；
    /// 結束時超出邊界的方塊拉回來；區塊裡面的顏色（黃、中）
    func selfTestFrameTap(done: @escaping @MainActor (String) -> Void) {
        guard let pv = boardPV else { done("沒有白板"); return }
        let id = pv.page.id
        let s = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
        let c = pv.convert(CGPoint(x: bounds.midX, y: bounds.midY), from: self)
        let center = CGPoint(x: c.x / s, y: c.y / s)
        let rect = CGRect(x: center.x - 220, y: center.y - 160, width: 440, height: 300)
        var newFrame = BoardFrame(name: "第二章", x: rect.minX, y: rect.minY, width: rect.width, height: rect.height, color: 0)
        newFrame.fill = [0.97, 0.78, 0.31]
        newFrame.fillAlpha = 0.25
        let frame = newFrame
        func make(_ text: String, _ x: CGFloat, _ y: CGFloat) -> TextBox {
            var b = TextBox()
            b.text = text
            b.fontSize = 18
            b.x = x
            b.y = y
            b.rgba = [1, 1, 1, 1]
            b.fill = [0.53, 0.58, 0.95]
            b.fillMode = 2
            b.shape = 1
            return b
        }
        let inside = make("區塊裡的方塊", rect.minX + 40, rect.minY + 50)
        let outside = make("外面的方塊", rect.minX + 40, rect.maxY + 80)
        model.setTexts(model.texts(of: id) + [inside, outside], pageID: id)
        pv.syncTexts(model.texts(of: id))
        setBoardMarks(frames: boardFrames + [frame], pins: boardPins)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard let self else { return }
            var lines = ["點區塊＝選整個區塊（v12.17.63）"]
            var oks = 0
            @MainActor func check(_ ok: Bool, _ text: String) { if ok { oks += 1 }; lines.append((ok ? "✅ " : "❌ ") + text) }
            @MainActor func screen(_ q: CGPoint) -> CGPoint { pv.convert(CGPoint(x: q.x * s, y: q.y * s), to: self) }
            @MainActor func boxCenter(_ bid: UUID) -> CGPoint {
                let r = pv.textViews[bid]?.linkRect ?? .zero
                return screen(CGPoint(x: r.midX, y: r.midY))
            }
            print("frametap：開始")
            self.singleTap(at: boxCenter(inside.id))
            check(self.selectedFrameID == frame.id && self.activeText == nil, "點區塊裡的方塊 → 選到整個區塊")
            self.singleTap(at: boxCenter(outside.id))
            check(self.selectedFrameID == nil && self.activeText?.box.id == outside.id, "點區塊外的方塊 → 照舊選方塊")
            self.endTextSelection()
            self.singleTap(at: screen(CGPoint(x: rect.maxX - 30, y: rect.maxY - 30)))
            check(self.selectedFrameID == frame.id, "點區塊裡的空白 → 選到區塊")
            self.startFrameEditing()
            self.singleTap(at: boxCenter(inside.id))
            check(self.activeText?.box.id == inside.id && self.editingFrameID == frame.id, "按「編輯裡面」後點方塊 → 選到方塊")
            // 假裝把方塊往右拖到一半超出邊界
            self.endTextSelection()
            var texts = self.model.texts(of: id)
            if let i = texts.firstIndex(where: { $0.id == inside.id }) { texts[i].x = rect.maxX - 60 }
            self.setTextsRecorded(texts, pageID: id)
            try? await Task.sleep(nanoseconds: 400_000_000)
            self.singleTap(at: screen(CGPoint(x: rect.maxX + 300, y: rect.minY - 200)))
            let r = pv.textViews[inside.id]?.linkRect ?? .zero
            check(self.editingFrameID == nil && rect.contains(r), "點區塊外面結束 → 超出的方塊拉回裡面（右緣 \(Int(r.maxX)) ≤ \(Int(rect.maxX))）")
            print("frametap：點擊的部分跑完")
            // Claude 連線的新指令（v12.17.63）：裡面顏色、連內容一起移動、上一步、重做、模板
            let x0 = self.boardFrames.first { $0.id == frame.id }?.x ?? 0
            let tx0 = self.model.texts(of: id).first { $0.id == inside.id }?.x ?? 0
            do {
                _ = try RemoteAPI.editMarks("current", ["frames": ["update": [["id": frame.id.uuidString, "fill": "天藍", "fillLevel": "中", "dx": 60]]]])
                let f1 = self.boardFrames.first { $0.id == frame.id }
                let tx1 = self.model.texts(of: id).first { $0.id == inside.id }?.x ?? 0
                check(abs((f1?.x ?? 0) - x0 - 60) < 0.5 && abs(tx1 - tx0 - 60) < 0.5 && f1?.fill != nil,
                      "連線：天藍底色＋連裡面一起右移 60（框 \(Int((f1?.x ?? 0) - x0))、方塊 \(Int(tx1 - tx0))）")
                let u = try RemoteAPI.undo("current", redo: false, [:])
                let f2 = self.boardFrames.first { $0.id == frame.id }
                check(abs((f2?.x ?? 0) - x0) < 0.5 && (u["done"] as? Int) == 1, "連線：上一步一次全部還原")
                _ = try RemoteAPI.undo("current", redo: true, [:])
                check(abs((self.boardFrames.first { $0.id == frame.id }?.x ?? 0) - x0 - 60) < 0.5, "連線：重做")
                let tl = (RemoteAPI.templateList()["templates"] as? [Any])?.count ?? 0
                check(tl > 0, "連線：列出模板 \(tl) 個")
            } catch {
                check(false, "連線出錯：\(error)")
            }
            lines.insert("\(oks)／9 通過；區塊底色應該是天藍色", at: 1)
            print("frametap：測試跑完 " + lines.joined(separator: " / "))
            self.selectFrame(frame.id)
            print("frametap：選好區塊")
            done(lines.joined(separator: "\n"))
            print("frametap：結果顯示了")
            for n in 1 ... 12 {                                   // 看主執行緒有沒有卡住（2026-12-19 模擬器截圖一直卡住）
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                print("frametap：還活著 \(n)")
            }
        }
    }

    /// 自動測試（linkdrop 場景，v12.17.62）：像使用者 griffiths 白板那樣，上面一個方塊、左下一個又寬又扁的方塊。
    /// 從上面方塊下緣的點拉到下面方塊的上緣附近 → 要接到上面（以前接到側邊）；上一步線消失、重做回來；
    /// 再拉一次到側邊 → 改接側邊；拉到空白處新增方塊 → 上一步方塊和線一起消失
    func selfTestLinkDrop(done: @escaping @MainActor (String) -> Void) {
        guard let pv = boardPV ?? pageViews.values.first else { done("沒有頁面"); return }
        let id = pv.page.id
        let s = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
        let c = pv.convert(CGPoint(x: bounds.midX, y: bounds.midY), from: self)
        let center = CGPoint(x: c.x / s, y: c.y / s)
        func make(_ text: String, x: CGFloat, y: CGFloat, w: CGFloat) -> TextBox {
            var b = TextBox()
            b.text = text
            b.markdown = true
            b.fontSize = 11
            b.fixedWidth = w
            b.width = w
            b.x = x
            b.y = y
            b.rgba = [1, 1, 1, 1]
            b.fill = [0.5, 0.56, 0.65]
            b.fillMode = 2
            b.shape = 1
            return b
        }
        let top = make("**分離變數**\n\n先找能寫成 $R(r)Y(\\theta,\\phi)$ 的解", x: center.x - 150, y: center.y - 260, w: 520)
        let wide = make("**徑向 → F**\n\n$\\displaystyle \\frac{1}{R}\\frac{d}{dr}\\left(r^2\\frac{dR}{dr}\\right)=\\ell(\\ell+1)$", x: center.x - 650, y: center.y, w: 520)
        model.setTexts(model.texts(of: id) + [top, wide], pageID: id)
        pv.syncTexts(model.texts(of: id))
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)       // 等數學式排好
            guard let self, let tv = pv.textViews[top.id], let target = pv.textViews[wide.id] else { done("方塊沒建好"); return }
            self.activate(tv, edit: false)
            var lines = ["拉線接到哪一邊、上一步（v12.17.62）"]
            var oks = 0
            @MainActor func check(_ ok: Bool, _ text: String) { if ok { oks += 1 }; lines.append((ok ? "✅ " : "❌ ") + text) }
            @MainActor func drag(to p: CGPoint) {
                let src = LinkSource(id: tv.box.id, rect: tv.linkRect, style: tv.box)
                let v = CGPoint(x: p.x * s, y: p.y * s)
                self.linkDrag(src, side: 2, state: .began, at: v, on: pv)
                self.linkDrag(src, side: 2, state: .changed, at: v, on: pv)
                self.linkDrag(src, side: 2, state: .ended, at: v, on: pv)
            }
            @MainActor func link() -> BoxLink? { self.model.links(of: id).first { $0.from == top.id && $0.to == wide.id } }
            let r = target.linkRect
            // 下面方塊的上緣、偏右的地方（以前離起點最近的是右邊的中點 → 接到右邊）
            drag(to: CGPoint(x: r.maxX - 60, y: r.minY + 6))
            check(link()?.toSide == 0, "放在上緣附近 → 接到上面（toSide \(link().map { "\($0.toSide)" } ?? "沒有線")）")
            try? await Task.sleep(nanoseconds: 300_000_000)
            self.history.undo()
            check(link() == nil, "上一步 → 線消失")
            try? await Task.sleep(nanoseconds: 300_000_000)
            self.history.redo()
            check(link()?.toSide == 0, "重做 → 線回來")
            try? await Task.sleep(nanoseconds: 300_000_000)
            if let tv2 = pv.textViews[top.id] { self.activate(tv2, edit: false) }
            drag(to: CGPoint(x: r.maxX - 4, y: r.midY))
            check(link()?.toSide == 1, "再拉到右邊緣 → 改接右邊（toSide \(link().map { "\($0.toSide)" } ?? "沒有線")）")
            try? await Task.sleep(nanoseconds: 300_000_000)
            self.history.undo()
            check(link()?.toSide == 0, "上一步 → 回到接上面")
            try? await Task.sleep(nanoseconds: 300_000_000)
            let before = self.model.texts(of: id).count
            let linksBefore = self.model.links(of: id).count
            if let tv2 = pv.textViews[top.id] { self.activate(tv2, edit: false) }
            let src2 = pv.textViews[top.id]?.linkRect ?? tv.linkRect
            drag(to: CGPoint(x: src2.maxX + 200, y: src2.maxY + 250))
            check(self.model.texts(of: id).count == before + 1 && self.model.links(of: id).count == linksBefore + 1, "拉到空白處 → 多一個方塊和一條線")
            try? await Task.sleep(nanoseconds: 300_000_000)
            self.endTextSelection()
            try? await Task.sleep(nanoseconds: 300_000_000)
            self.history.undo()
            check(self.model.texts(of: id).count == before && self.model.links(of: id).count == linksBefore, "上一步 → 新方塊和線一起消失")
            lines.insert("\(oks)／7 通過", at: 1)
            done(lines.joined(separator: "\n"))
        }
    }

    /// 自動測試（templates 場景，v12.17.56）：套模板、從方塊新增模板、設成預設後點兩下新增的方塊照模板；最後打開卡片樣式面板看模板那一段
    func selfTestTemplates(done: @escaping @MainActor (String) -> Void) {
        UserDefaults.standard.removeObject(forKey: TextTemplates.key)
        UserDefaults.standard.removeObject(forKey: TextTemplates.defaultKey)
        selfTestLinks(panel: false)
        guard let tv = activeText, let page = model.page(tv.pageID) else { done("沒有選到方塊"); return }
        let k = pageScaleFactor(page.spec)
        var lines: [String] = []
        var oks = 0
        func check(_ ok: Bool, _ text: String) {
            lines.append((ok ? "✅ " : "❌ ") + text)
            if ok { oks += 1 }
        }
        let starters = TextTemplates.all
        check(starters.map(\.name) == ["標題", "藍框", "重點"], "一開始有三個模板：" + starters.map(\.name).joined(separator: "、"))
        applyTextTemplate(starters[0])
        var b = activeText?.box ?? TextBox()
        check(abs(b.fontSize - 28 * k) < 0.01 && b.bold && b.fill == nil && b.underline == true && b.underlineStyle == 3,
              String(format: "套「標題」：字級 %.0f、粗體 %@、沒有框、螢光筆", b.fontSize / k, b.bold ? "是" : "否"))
        applyTextTemplate(starters[2])
        b = activeText?.box ?? TextBox()
        check(b.fill == TextBoxStyle.palette[7] && b.fillMode == 0 && b.rgba == [0, 0, 0, 1] && b.underline == false,
              String(format: "套「重點」：黃色填滿、黑字、字級 %.0f、畫記拿掉", b.fontSize / k))
        guard var mine = activeTextTemplate() else { done("拿不到方塊的樣子"); return }
        mine.name = "我的模板"
        mine.fontSize = 36
        mine.fill = TextBoxStyle.palette[12]
        mine.fillMode = 2
        TextTemplates.upsert(mine)
        TextTemplates.defaultID = mine.id
        check(TextTemplates.all.count == 4 && TextTemplates.defaultTemplate?.name == "我的模板", "新增「我的模板」（字級 36、天藍框），設成新方塊的預設")
        endTextSelection()
        createText(at: CGPoint(x: bounds.midX + 260, y: bounds.midY + 260))
        b = activeText?.box ?? TextBox()
        check(abs(b.fontSize - 36 * k) < 0.01 && b.fill == TextBoxStyle.palette[12] && b.fillMode == 2 && b.bold,
              String(format: "點兩下新增的方塊：字級 %.0f、天藍框、粗體", b.fontSize / k))
        // v12.17.57：從灰點拉出來、圓盤貼上的也照預設模板
        if let pv = pageViews[page.id], let newTV = activeText {
            let from = BoxLinkPath.anchor(newTV.linkRect, side: 2)
            addLinkedText(from: newTV, side: 2, at: CGPoint(x: from.x, y: from.y + 160 * k), on: pv)
            b = activeText?.box ?? TextBox()
            check(abs(b.fontSize - 36 * k) < 0.01 && b.fill == TextBoxStyle.palette[12],
                  String(format: "拉出來的方塊：字級 %.0f、天藍框", b.fontSize / k))
        }
        pasteNewText("貼上的字", at: CGPoint(x: bounds.midX - 300, y: bounds.midY + 300))
        b = activeText?.box ?? TextBox()
        check(b.text == "貼上的字" && abs(b.fontSize - 36 * k) < 0.01 && b.fill == TextBoxStyle.palette[12],
              String(format: "貼上的方塊：字級 %.0f、天藍框", b.fontSize / k))
        TextStyleDefault.setChoice(.blue, dark: page.isDarkBackground)
        check(TextTemplates.defaultID == nil, "白板設定選「藍框」→ 不再用模板")
        // 存成預設連字級一起（v12.17.77）
        let darkPaper = page.isDarkBackground
        TextStyleDefault.save(TextStyleDefault(fill: TextBoxStyle.palette[7], fillMode: 2, shape: 1, fontSize: 26,
                                               sizeAt: Date().timeIntervalSince1970), dark: darkPaper)
        endTextSelection()
        createText(at: CGPoint(x: bounds.midX - 320, y: bounds.midY + 120))
        b = activeText?.box ?? TextBox()
        check(abs(b.fontSize - 26 * k) < 0.01 && b.fill == TextBoxStyle.palette[7],
              String(format: "存成預設（字級 26、黃框）→ 新增的方塊字級 %.0f", b.fontSize / k))
        TextStyleDefault.setChoice(.none, dark: darkPaper)
        check(TextDefaults.size(model.meta.id, dark: darkPaper) == 26 && TextStyleDefault.choice(dark: darkPaper) == .none,
              "改選「沒有框」：字級還是 26")
        NotebookPrefs.set(18.0, TextDefaults.sizeKey, model.meta.id)
        check(TextDefaults.size(model.meta.id, dark: darkPaper) == 18 && TextDefaults.size(UUID(), dark: darkPaper) == 26,
              "之後在設定改成 18：這一本 18，別本還是 26")
        TextStyleDefault.setChoice(.blue, dark: darkPaper)
        TextTemplates.defaultID = mine.id
        endTextSelection()
        TextTemplates.defaultID = nil
        // v12.17.57：很長的方塊（約 1500 點高）在白板上輸入：最後一行要在打字區裡面（以前往下只留 900 點）
        var long = TextBox()
        long.text = (1...60).map { "第 \($0) 行：很長的方塊輸入時下面的字不能不見" }.joined(separator: "\n")
        long.fontSize = 16 * k
        long.rgba = [1, 1, 1, 1]
        if let pv = pageViews[page.id] {
            let sc = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
            let corner = pv.convert(CGPoint(x: bounds.maxX - 380, y: bounds.minY + 120), from: self)
            long.x = corner.x / sc
            long.y = corner.y / sc
        }
        model.setTexts(model.texts(of: page.id) + [long], pageID: page.id)
        pageViews[page.id]?.syncTexts(model.texts(of: page.id))
        let longID = long.id
        let mineID = mine.id
        let summary = (lines, oks)
        Task { @MainActor in
            var (lines, oks) = summary
            if let ltv = self.pageViews[page.id]?.textViews[longID] {
                self.activate(ltv, edit: true)
                try? await Task.sleep(nanoseconds: 600_000_000)
                let t = ltv.textView
                let caret = t.caretRect(for: t.endOfDocument)
                let ok = t.isFirstResponder && caret.maxY <= t.bounds.height + 1 && t.contentOffset.y < 1
                lines.append((ok ? "✅ " : "❌ ") + String(format: "60 行的長方塊輸入中：最後一行底 %.0f、打字區高 %.0f（畫面點）", caret.maxY, t.bounds.height))
                if ok { oks += 1 }
                self.endTextSelection()
            } else {
                lines.append("❌ 長方塊沒出來")
            }
            TextTemplates.defaultID = mineID
            if let first = self.model.texts(of: page.id).first(where: { $0.text == "靜電學\n第二行" }),
               let ftv = self.pageViews[page.id]?.textViews[first.id] {
                self.activate(ftv, edit: false)
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
            self.showTextStyle()
            done((oks == lines.count ? "全部通過\n" : "有沒過的\n") + lines.joined(separator: "\n"))
        }
    }

    /// 自動測試（linkedit、texttidy 場景）：先放跟 selfTestLinks 一樣的東西。
    /// tidy = false：兩條線改樣子（紅色虛線、曲線兩端箭頭），再選取一條線（看藍色的光和小工具列）；
    /// tidy = true：全部圈起來一鍵整理，回報每個方塊的字級
    func selfTestLinkEdit(tidy: Bool) -> String {
        selfTestLinks(panel: false)
        endTextSelection()
        guard let pv = boardPV ?? pageViews.values.first else { return "沒有頁面" }
        let id = pv.page.id
        var links = model.links(of: id)
        guard links.count >= 4 else { return "連線沒有放上去（\(links.count) 條）" }
        if tidy {
            tidyTexts(Set(model.texts(of: id).map { $0.id }), pageID: id)
            let k = pageScaleFactor(pv.page.spec)
            let lines = model.texts(of: id).map { t -> String in
                let name = t.text.isEmpty ? "（空的）" : t.text.replacingOccurrences(of: "\n", with: " ")
                return "\(name)：字級 \(Int((t.fontSize / k).rounded()))\(t.bold ? " 粗體" : "")、樣式 \(t.fillMode ?? -1)"
            }
            let once = model.texts(of: id)
            tidyTexts(Set(once.map { $0.id }), pageID: id)
            let same = model.texts(of: id) == once
            return (lines + [same ? "再整理一次：結果一樣（對）" : "再整理一次：結果不一樣（不對）"]).joined(separator: "\n")
        }
        links[0].rgb = [1.0, 0.45, 0.45]
        links[0].dash = true
        links[1].route = 2
        links[1].arrow = 2
        links[1].rgb = [0.97, 0.78, 0.31]
        links[2].route = 1
        links[2].width = 4
        setLinksRecorded(links, pageID: id)
        let s = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
        if let from = pv.textViews[links[3].from], let to = pv.textViews[links[3].to] {
            // 第四條線中間的一點：照「手指點一下」的路走（先找點到哪一條，再選取）
            let a = BoxLinkPath.anchor(from.linkRect, side: links[3].fromSide)
            let b = BoxLinkPath.anchor(to.linkRect, side: links[3].toSide)
            let middle = convert(CGPoint(x: (a.x + b.x) / 2 * s, y: (a.y + b.y) / 2 * s), from: pv)
            if let hit = linkHit(at: middle) {
                selectLink(hit.1, on: hit.0, at: middle)
                return hit.1.id == links[3].id ? "點線的中間：選到了那一條（對）" : "點線的中間：選到別條"
            }
            return "點線的中間：沒有選到（不對）"
        }
        return "找不到第四條線的兩個方塊"
    }

    // 工具列的功能

    /// 文字工具列的顏色鈕：跟套索一樣的面板（v12.17.87）
    func showTextColors(from button: UIView) {
        guard let tv = activeText else { return }
        let id = tv.box.id
        ColorPanel.show(from: button, now: tv.box.rgba, dark: pageViews[tv.pageID]?.page.isDarkBackground ?? false) { [weak self] rgb in
            guard let self, self.activeText?.box.id == id else { return }      // 已經換成別的方塊了
            self.updateActive { $0.rgba = [rgb[0], rgb[1], rgb[2], 1] }
        }
    }

    /// 文字工具列的「貼上」（v12.17.10）：還沒在輸入就先進入輸入、游標放最後面，再照輸入框的貼上（條列補編號、表格變 Markdown）
    func pasteIntoActiveText() {
        guard let tv = activeText else { return }
        let board = UIPasteboard.general
        guard board.hasStrings else {
            showMessage("doc.on.clipboard", "剪貼簿裡沒有文字")
            return
        }
        let field = tv.textView
        if !field.isFirstResponder {
            field.becomeFirstResponder()
            let end = field.endOfDocument
            field.selectedTextRange = field.textRange(from: end, to: end)
            // 接在最後面：原本有字就先換一行（不然會黏在最後一行，例如表格的最後一列）
            if !field.text.isEmpty, !field.text.hasSuffix("\n") { field.insertText("\n") }
        }
        field.paste(nil)
    }

    func changeTextSize(_ delta: CGFloat) {
        guard let tv = activeText, let page = model.page(tv.pageID) else { return }
        let k = pageScaleFactor(page.spec)
        updateActive { $0.fontSize = min(max($0.fontSize + delta * k, 8 * k), 400 * k) }
    }

    /// 直接設成某個字級（以 A4 為準；v12.16.6）
    func setTextSize(_ size: CGFloat) {
        guard let tv = activeText, let page = model.page(tv.pageID) else { return }
        let k = pageScaleFactor(page.spec)
        updateActive { $0.fontSize = min(max(size, 4), 400) * k }
    }

    /// 字級「輸入數字…」：數字鍵盤，可以有小數（v12.16.6）
    func promptTextSize() {
        guard let tv = activeText else { return }
        let current = displaySize(tv)
        let alert = UIAlertController(title: "字級", message: "以 A4 的大小為準，4～400", preferredStyle: .alert)
        alert.addTextField { field in
            field.text = "\(current)"
            field.keyboardType = .decimalPad
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "確定", style: .default) { [weak self, weak alert] _ in
            let text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            guard let value = Double(text.replacingOccurrences(of: "，", with: ".")), value > 0 else {
                self?.showMessage("textformat.size", "請輸入數字")
                return
            }
            self?.setTextSize(CGFloat(value))
        })
        Presenter.present(alert)
    }

    /// 工具列上顯示的字級（以 A4 為準）
    private func displaySize(_ tv: TextBoxView) -> Int {
        let k = model.page(tv.pageID).map { pageScaleFactor($0.spec) } ?? 1
        return Int((tv.box.fontSize / k).rounded())
    }

    func toggleTextBold() {
        updateActive { $0.bold.toggle() }
    }

    /// 自動測試（underline）：選取第一頁的第一個方塊（看工具列上的按鈕）
    func selfTestSelectFirstText() {
        guard let page = model.notebook.rows.first?.pages.first, let first = page.texts?.first,
              let tv = pageViews[page.id]?.textViews[first.id] else { return }
        activate(tv, edit: false)
    }

    /// 畫記的樣子（v12.17.6）：nil＝沒有；0 底線、1 粗底線、2 雙底線、3 螢光筆。從預設（Markdown 標題的黃色螢光筆）改的話顏色照舊
    func setTextUnderline(style: Int?) {
        updateActive { b in
            guard let s = style else {
                b.underline = false
                return
            }
            if b.underline != true { b.underlineRGB = UnderlineMark.effective(b)?.rgb }
            b.underline = true
            b.underlineStyle = s == 0 ? nil : s
        }
    }

    /// 畫記的顏色（nil＝跟字一樣）；還沒有畫記的話順便打開（一般方塊：底線；Markdown：螢光筆）
    func setTextUnderlineColor(_ rgb: [Double]?) {
        updateActive { b in
            if b.underline != true {
                b.underlineStyle = UnderlineMark.effective(b)?.style ?? (b.isMarkdown ? 3 : nil)
                b.underline = true
            }
            b.underlineRGB = rgb
        }
    }

    /// Markdown 排版開關（v12.9）：打開後，不在輸入時用標題、條列、粗體、表格、數學式排好顯示
    func toggleTextMarkdown() {
        guard let tv = activeText else { return }
        updateActive { $0.markdown = $0.isMarkdown ? nil : true }
        showMessage("doc.richtext", tv.box.isMarkdown ? "Markdown 排版：開（輸入完才會排好）" : "Markdown 排版：關")
    }

    /// 寬鬆的排版 開／關（v12.17.77，使用者：貼上的有點擠，要像 Claude 對話看到的那樣）
    func toggleTextAiry() {
        guard let tv = activeText else { return }
        updateActive { $0.airy = !$0.isAiry }
        showMessage("arrow.up.and.down.text.horizontal", tv.box.isAiry ? "寬鬆的排版：開" : "寬鬆的排版：關")
    }

    /// 新增 Markdown 頁（v12.9）：在目前這一頁下面加一頁，裡面是一個整頁寬的 Markdown 方塊
    func insertMarkdownPage() {
        guard !readOnly, !isBoard else { return }
        let at = min(focusRow + 1, model.notebook.rows.count)
        insertRow(at: at)
        guard model.notebook.rows.indices.contains(at), let page = model.notebook.rows[at].pages.first else { return }
        if model.texts(of: page.id).contains(where: { $0.isMarkdownPage }) { return }   // Markdown 筆記本：新頁已經有了
        let rgba = TextDefaults.rgba(model.meta.id) ?? defaultTextRGBA(pdf: !page.isDarkBackground)
        var box = markdownPageBox(spec: page.spec, text: "", fontSize: TextDefaults.size(model.meta.id), rgba: rgba)
        box.text = "# 標題\n\n在這裡貼上或寫 Markdown：\n\n- 條列\n- **粗體**、*斜體*、`程式碼`\n- 數學式 $E = mc^2$\n\n$$\\int_0^1 x\\,dx = \\frac{1}{2}$$"
        model.setTexts(model.texts(of: page.id) + [box], pageID: page.id)
        pageViews[page.id]?.syncTexts(model.texts(of: page.id))
        showMessage("doc.richtext", "新增了 Markdown 頁：點一下就能打字，貼上的內容會照 Markdown 排好")
    }

    /// 文字工具列的鎖頭：固定後不能拖動、不能拉寬度（內容照樣可以改）
    func toggleTextLock() {
        guard let tv = activeText else { return }
        updateActive { $0.locked = $0.isLocked ? nil : true }
        refreshInkChoice()
        textDrag.isEnabled = !tv.box.isLocked && !tv.textView.isFirstResponder
        showMessage(tv.box.isLocked ? "lock.fill" : "lock.open", tv.box.isLocked ? "已固定文字" : "已解開固定")
    }

    func cycleTextAlign() {
        updateActive { $0.align = ($0.align + 1) % 3 }
    }

    func duplicateText() {
        guard let tv = activeText, let pv = pageViews[tv.pageID] else { return }
        var copy = tv.box
        copy.id = UUID()
        copy.tie = .now()                                        // 上面的筆跡沒有一起複製（v12.20.0）
        copy.x = min(copy.x + 14, max(pv.page.spec.width - 40, 0))
        copy.y = min(copy.y + 14, max(pv.page.spec.height - 30, 0))
        var texts = model.texts(of: tv.pageID)
        texts.append(copy)
        model.setTexts(texts, pageID: tv.pageID)
        pv.syncTexts(texts)
        if let newView = pv.textViews[copy.id] { activate(newView, edit: false) }
    }

    /// 工具列的「完成」：輸入中先退到選取，選取中就結束
    func finishTextStep() {
        guard let tv = activeText else { return }
        if tv.textView.isFirstResponder {
            tv.textView.resignFirstResponder()
            textEditingChanged(tv)
        } else {
            endTextSelection()
        }
    }

    func copyText() {
        guard let tv = activeText else { return }
        Self.textClipboard = tv.box
        Self.clipboard = []
        Self.clearMixedClipboard()
        Self.imageClipboard = nil
        Self.clipboardScale = model.page(tv.pageID).map { pageScaleFactor($0.spec) } ?? 1
        UIPasteboard.general.string = tv.box.text              // 也能貼到別的 App
        Self.ownPasteboardChange = UIPasteboard.general.changeCount
        model.canPaste = true
        showMessage("doc.on.doc", "已拷貝")
        endTextSelection()
    }

    func cutText() {
        guard let tv = activeText else { return }
        Self.textClipboard = tv.box
        Self.clipboard = []
        Self.clearMixedClipboard()
        Self.imageClipboard = nil
        Self.clipboardScale = model.page(tv.pageID).map { pageScaleFactor($0.spec) } ?? 1
        UIPasteboard.general.string = tv.box.text
        Self.ownPasteboardChange = UIPasteboard.general.changeCount
        model.canPaste = true
        showMessage("scissors", "已剪下")
        deleteText()
    }

    /// 貼上文字方塊：長按的位置，或目前這一頁（往右下錯開一點）
    private func pasteText(_ text: TextBox, at viewPoint: CGPoint?) {
        var target: NotePageView?
        var anchor: CGPoint?
        if let vp = viewPoint,
           let pv = pageViews.values.first(where: { $0.bounds.contains($0.convert(vp, from: self)) }) {
            let s = pv.bounds.width / max(pv.page.spec.width, 1)
            let local = pv.convert(vp, from: self)
            target = pv
            anchor = CGPoint(x: local.x / s, y: local.y / s)
        } else {
            let rows = model.notebook.rows
            if rows.indices.contains(focusRow), let rv = rowViews[rows[focusRow].id],
               rv.pages.indices.contains(rv.currentIndex) {
                target = pageViews[rv.pages[rv.currentIndex].id]
            }
        }
        guard let pv = target else { return }
        endTextSelection()
        var copy = text
        copy.id = UUID()
        copy.tie = .now()
        let dstScale = pageScaleFactor(pv.page.spec)
        copy.fontSize *= dstScale / max(Self.clipboardScale, 0.0001)   // 換算成這一頁看起來一樣大
        if let a = anchor {
            copy.x = a.x
            copy.y = max(0, a.y - copy.fontSize * 0.7)
        } else {
            copy.x += 20
            copy.y += 20
            Self.textClipboard = copy                         // 從選單連續貼上會一直往右下錯開
            Self.clipboardScale = dstScale
        }
        copy.x = min(max(copy.x, 0), max(pv.page.spec.width - 40, 0))
        copy.y = min(max(copy.y, 0), max(pv.page.spec.height - 30, 0))
        let before = model.texts(of: pv.page.id)
        model.setTexts(before + [copy], pageID: pv.page.id)
        pv.syncTexts(model.texts(of: pv.page.id))
        guard let tv = pv.textViews[copy.id] else { return }
        textSnapshot = (pv.page.id, before)
        activate(tv, edit: false)
    }

    func deleteText() {
        guard let tv = activeText else { return }
        var texts = model.texts(of: tv.pageID)
        texts.removeAll { $0.id == tv.box.id }
        model.setTexts(texts, pageID: tv.pageID)
        pageViews[tv.pageID]?.syncTexts(texts)
        endTextSelection()
    }

    /// 拖工具列最左邊的把手：移動文字方塊
    @objc func textMovePan(_ g: UIPanGestureRecognizer) {
        guard let tv = activeText, let pv = pageViews[tv.pageID], !tv.box.isLocked else { return }
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        switch g.state {
        case .began:
            settleGrown(tv)
            moveStart = CGPoint(x: tv.box.x, y: tv.box.y)
            textInkStart = textInkFrame(tv, on: pv)
            // 寫在方塊上的筆跡跟著動（v12.17.35）；放在這裡之前就有的不跟（v12.20.0）
            if let f = textInkStart, let t = model.texts(of: tv.pageID).first(where: { $0.id == tv.box.id }) {
                inkFollowBegin(f, inkUnder(texts: [t], on: pv), ids: [t.id], on: pv)
            }
        case .changed:
            let t = g.translation(in: self)
            let w = pv.page.spec.width, h = pv.page.spec.height
            let raw = (x: min(max(moveStart.x + t.x / s, 0), max(w - 20, 0)), y: min(max(moveStart.y + t.y / s, 0), max(h - 10, 0)))
            let snapped = textMoveSnap(tv, on: pv, x: raw.x, y: raw.y)
            updateActive { box in
                box.x = snapped.x
                box.y = snapped.y
            }
            if var f = textInkStart {
                f.x += tv.box.x - moveStart.x; f.y += tv.box.y - moveStart.y
                inkOnImageFollow(f, commit: false)
            }
        case .ended:
            guideLayer.path = nil
            if var f = textInkStart {
                f.x += tv.box.x - moveStart.x; f.y += tv.box.y - moveStart.y
                inkOnImageFollow(f, commit: true)
            }
            inkOnImageCancel()
            textInkStart = nil
            if abs(tv.box.x - moveStart.x) > 0.01 || abs(tv.box.y - moveStart.y) > 0.01 { settleCarried() } else { inkCarried = nil }
            tieArea = (tv.box.id, tv.linkRect, Date().timeIntervalSinceReferenceDate)
        case .cancelled, .failed:
            // 被系統打斷：方塊跟筆跡一起回原位（以前方塊停在半路、筆跡回去）
            if SelfTest.scene != nil { print("拖方塊被打斷：\(g.state.rawValue)、開著 \(textDrag.isEnabled)、在打字 \(tv.textView.isFirstResponder)") }
            guideLayer.path = nil
            if textInkStart != nil { updateActive { $0.x = moveStart.x; $0.y = moveStart.y } }
            inkOnImageCancel()
            inkCarried = nil
            textInkStart = nil
        default:
            break
        }
    }

    // 手指長按筆跡：選取（隨時都可以重新叫出選取框）
    // 手指長按：按在筆跡上 → 選取；按在空白處 → 跳出「貼上」
    @objc private func handleSelectPress(_ g: UILongPressGestureRecognizer) {
        // 圖上選字中（v12.17.30）：拖曳延伸、放手出現拷貝
        if imageTextPressing {
            switch g.state {
            case .changed:
                if let sel = imageTextSel, let v = sel.view { sel.extend(to: v.convert(g.location(in: self), from: self)) }
            default:
                imageTextPressing = false
                setScrolling(true)
                if g.state == .ended { showImageTextPill() } else { clearImageTextSelection() }
            }
            return
        }
        if cropMode && radialMenu == nil { return }       // 剪刀開著（v12.15.1）：長按不跳一圈按鈕，免得拉框時跳出來
        // 一圈按鈕開著（v12.4）：手指不放開，滑到哪一顆就選哪一顆；放開就執行或收起來
        if let menu = radialMenu {
            // v12.17.7（使用者：手掌壓著跳出圓盤，放開時誤觸「匯入檔案」）：圓盤開著時發現是手掌
            // （碰到的面積變大、多一個接觸點），放開只收起來，不執行任何一顆
            // v12.17.10（使用者：滑不到圓盤上的按鈕）：以前面積超過 40 就停止跟著手指 → 門檻 60；
            // 認定是手掌時直接把圓盤收起來（看得出來被取消了），不會停在那裡滑不動
            if !radialPalm, g.numberOfTouches > 1 || (pressTouch?.majorRadius ?? 0) > Self.palmRadius {
                radialPalm = true
                setScrolling(true)
                radialMenu = nil
                menu.close()
                return
            }
            switch g.state {
            case .changed:
                menu.track(g.location(in: self))
            case .ended:
                setScrolling(true)
                radialMenu = nil
                if radialPalm {
                    menu.close()
                } else {
                    menu.finish(at: g.location(in: self))
                }
            case .cancelled, .failed:
                setScrolling(true)
                radialMenu = nil
                menu.close()
            default:
                break
            }
            return
        }
        guard g.state == .began, g.numberOfTouches == 1 else { return }    // 只認單指長按
        if pressLooksLikePalm { return }                                   // 手掌（v12.16.4）
        if readOnly {
            showMessage("lock", "最近刪除裡的筆記本只能看，要改請先復原")
            return
        }
        if activeText?.textView.isFirstResponder == true { return }         // 輸入文字中：長按是移動游標
        let p = g.location(in: self)
        // 選取中的文字方塊旁邊（拉四個角改大小、拉灰點）：不要跳一圈按鈕（v12.16.2，使用者：收縮的時候會跳圓盤）
        if let tv = activeText, tv.convert(tv.bounds, to: self).insetBy(dx: -44, dy: -44).contains(p) { return }
        // 跳轉捷徑、收起來的便利貼（v12.15.12，使用者：捷徑要可以移動）：點一下是跳過去／打開，長按才是選取（選取後可以拖）
        if let tv = textBox(at: p), tv !== activeText, tv.box.jump != nil || tv.box.url != nil || tv.box.isFolded {
            hidePasteButton()
            dismissShapeEditor()
            activate(tv, edit: false)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            showMessage("hand.draw", "選取了：拖它就能移動，點旁邊結束")
            return
        }
        // 長按紙膠帶：跳出「刪除紙膠帶」
        if let hit = tapeHit(at: p) {
            hidePasteButton()
            showTapeDelete(at: p, pageID: hit.0.page.id, id: hit.1.id)
            return
        }
        // 長按白板上的筆記本卡片（v12.12.0）：選取它（跟圖片一樣可以搬、拉大小、刪除）；點一下也是選取（v12.12.3）
        if let hit = imageHit(at: p), !hit.1.isPlain {
            hidePasteButton()
            endTextSelection()
            dismissShapeEditor()
            selectImage(hit.1, on: hit.0)
            return
        }
        // 長按小圖（v12.17.85）：選起來，拖著就能搬（以前跑去選字，要用套索圈才搬得動）
        if let hit = imageHit(at: p), hit.1.isMini {
            hidePasteButton()
            selectMini(hit.1, on: hit.0)
            return
        }
        // 長按一般圖片（v12.17.22，使用者：圖上不要跳圓盤，直接長壓往右選字）：選手指下面那個字，拖曳延伸
        if let hit = imageHit(at: p), stroke(at: p) == nil {
            hidePasteButton()
            beginImageTextSelection(hit, at: p)
            return
        }
        if let hit = stroke(at: p) {
            // 手指長按任何一筆（v12.3；以前只有螢光筆）：選取它。直的線用兩端點的直線模式，其他用四角框
            hidePasteButton()
            showSelection(on: hit.0, indices: [hit.1], allowLine: true)
        } else {
            // 長按空白處：跳出一圈按鈕（貼上、照片、相機、檔案、文字）
            dismissShapeEditor()
            showRadialMenu(at: p)
        }
    }

    // MARK: 長按空白處的一圈按鈕（v12.3，仿 GUGA）

    private weak var radialMenu: RadialMenuView?
    private var radialPalm = false                          // 這次的圓盤被手掌碰過：放開不執行（v12.17.7）
    private(set) var insertLocation: CGPoint?                    // 長按的位置：選到的圖片、貼上的東西放在這裡

    private func showRadialMenu(at p: CGPoint) {
        guard let middle = RadialMenuView.center(for: p, in: bounds.size) else { return }      // 四邊最旁邊不出（v12.17.83）
        radialPalm = false
        radialMenu?.removeFromSuperview()
        hidePasteButton()
        insertLocation = p
        // 八格，順時針：貼上、圖釘、文件、相冊（外圈：相機）、錄音、新筆記本、子白板、新卡片（照使用者在 GUGA 習慣的順序）。
        // 筆記本裡「新筆記本」「子白板」那兩格空著
        let filesBlue = UIColor(red: 0.20, green: 0.56, blue: 0.98, alpha: 1)
        let pinBlue = UIColor(red: 0.33, green: 0.40, blue: 0.96, alpha: 1)
        var items: [RadialMenuView.Item?] = []
        items.append(RadialMenuView.Item(symbol: "doc.on.clipboard.fill", title: "貼上", tint: UIColor.black,
                                         action: { [weak self] in self?.pasteFromMenu(at: p) }))
        let flagAction: () -> Void = { [weak self] in self?.addPlaceMark(at: p) }
        if isBoard {
            // 外圈：在這裡插旗子（v12.17.35，使用者要求）
            items.append(RadialMenuView.Item(symbol: "mappin.circle.fill", title: "圖釘", tint: pinBlue,
                                             action: { [weak self] in self?.createPin(at: p) },
                                             outerSymbol: "flag.fill", outerTitle: "插旗子", outerTint: UIColor.systemOrange,
                                             outerAction: flagAction))
        } else {
            // 筆記本不放圖釘了，這一格就是旗子（v12.20.1，使用者）
            items.append(RadialMenuView.Item(symbol: "flag.fill", title: "插旗子", tint: UIColor.systemOrange, action: flagAction))
        }
        items.append(RadialMenuView.Item(symbol: "folder.fill", title: "文件", tint: filesBlue,
                                         action: { [weak self] in self?.requestInsert(InsertKind.files) }))
        items.append(RadialMenuView.Item(symbol: "photo.fill", title: "相冊", tint: UIColor.systemPink,
                                         action: { [weak self] in self?.requestInsert(InsertKind.photos) },
                                         outerSymbol: "camera.fill", outerTitle: "相機", outerTint: UIColor.darkGray,
                                         outerAction: { [weak self] in self?.requestInsert(InsertKind.camera) }))
        // v12.16.0：錄音那一格改成「語音」：從這裡開始，講一句就變成一個文字方塊（不存錄音檔）
        items.append(RadialMenuView.Item(symbol: "mic.fill", title: "語音", tint: UIColor.systemRed,
                                         action: { [weak self] in self?.startVoiceNotes(at: p) }))
        if isBoard {
            items.append(RadialMenuView.Item(symbol: "book.closed.fill", title: "新筆記本", tint: UIColor.brown,
                                             action: { [weak self] in self?.model.cardRequest = CardRequest.newNotebook },
                                             outerSymbol: "square.and.arrow.down.fill", outerTitle: "匯入現有的",
                                             outerTint: UIColor.brown,
                                             outerAction: { [weak self] in self?.model.cardRequest = CardRequest.importExisting }))
        } else {
            // 筆記本裡（v12.15.11）：便利貼
            items.append(RadialMenuView.Item(symbol: "note.text", title: "便利貼", tint: UIColor.systemYellow,
                                             action: { [weak self] in self?.createSticky(at: p) }))
        }
        if isBoard {
            // 子白板（v12.14.0）：新的白板／外圈「匯入現有的」白板，都變成這張白板上的一張卡片
            items.append(RadialMenuView.Item(symbol: "rectangle.on.rectangle.angled", title: "子白板", tint: UIColor.systemTeal,
                                             action: { [weak self] in self?.model.cardRequest = CardRequest.newBoard },
                                             outerSymbol: "square.and.arrow.down.fill", outerTitle: "匯入現有的",
                                             outerTint: UIColor.systemTeal,
                                             outerAction: { [weak self] in self?.model.cardRequest = CardRequest.importBoard }))
        } else {
            // 筆記本裡（v12.15.11）：跳轉捷徑（這一本的別頁，或別本）
            items.append(RadialMenuView.Item(symbol: "arrow.turn.down.right", title: "跳轉", tint: UIColor.systemBlue,
                                             action: { [weak self] in self?.model.jumpRequest = JumpPick(point: p) },
                                             outerSymbol: "link", outerTitle: "網址", outerTint: UIColor.systemTeal,
                                             outerAction: { [weak self] in self?.promptLink(at: p) }))
        }
        if isBoard {
            // 白板（v12.15.12，使用者：新卡片那一格拿掉，換成跳轉）：跳到這張白板的圖釘、區塊，或別本的某一頁（開成浮動視窗）
            items.append(RadialMenuView.Item(symbol: "arrow.turn.down.right", title: "跳轉", tint: UIColor.systemBlue,
                                             action: { [weak self] in self?.model.jumpRequest = JumpPick(point: p) },
                                             outerSymbol: "link", outerTitle: "網址", outerTint: UIColor.systemTeal,
                                             outerAction: { [weak self] in self?.promptLink(at: p) }))
        } else {
            items.append(RadialMenuView.Item(symbol: "character.textbox", title: "新卡片", tint: UIColor.systemOrange,
                                             action: { [weak self] in self?.createText(at: p) }))
        }
        let menu = RadialMenuView(frame: bounds, at: p, middle: middle, items: items)
        addSubview(menu)
        radialMenu = menu
        setScrolling(false)                                    // 手指滑去選按鈕時，頁面不要跟著捲
    }

    /// 一圈按鈕裡的「貼上」：別的 App 拷貝來的文字（例如 AI 的回覆）變成一個文字方塊；其他照原本的貼上
    private func pasteFromMenu(at p: CGPoint) {
        let board = UIPasteboard.general
        let external = board.changeCount != Self.ownPasteboardChange
        if external, !board.hasImages, board.hasStrings {
            // v12.17.10（使用者：白板上放開 ChatGPT、Claude 對話的捷徑）：拷貝的是一個網址 → 變成網址捷徑
            if let plain = board.string?.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines),
               let link = Self.linkURL(plain) {
                if YouTube.videoID(link) != nil {
                    placeVideoCard(link, at: p)                // v12.17.11：YouTube → 影片卡片
                } else {
                    placeLink(link, label: Self.linkLabel(link), at: p)
                }
                return
            }
            // v12.17.66（使用者：白板可以貼上 Claude 回覆的 HTML）：整段都是 HTML／SVG 原始碼 → 排版好的卡片
            if let source = board.string.flatMap({ HTMLCard.source(from: $0) }) {
                placeHTMLCard(source, at: p)
                return
            }
            if let whole = board.string, pasteMixed(whole, at: p) { return }      // 整則回覆裡夾著 HTML（v12.17.67）
            // 條列的編號補回來、標題轉成 Markdown、多餘的空行拿掉（v12.17.14）
            let text = ClipboardText.listAwareString() ?? HTMLListText.tidyBlankLines(board.string ?? "")
            let trimmed = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
            if !trimmed.isEmpty {
                pasteNewText(trimmed, at: p)
                return
            }
        }
        pasteClipboard(at: p)
    }

    /// 在 p 的位置新增一個文字方塊，內容是 string（選取著，可以直接拖、改字級）
    private func pasteNewText(_ string: String, at p: CGPoint) {
        guard let pv = pageViews.values.first(where: { $0.bounds.contains($0.convert(p, from: self)) }) else { return }
        endTextSelection()
        dismissShapeEditor()
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let local = pv.convert(p, from: self)
        let box = pastedBox(string, page: pv.page, at: CGPoint(x: local.x / s, y: local.y / s), markdown: HTMLListText.wantsMarkdown(string))
        let before = model.texts(of: pv.page.id)
        model.setTexts(before + [box], pageID: pv.page.id)
        pv.syncTexts(model.texts(of: pv.page.id))
        guard let tv = pv.textViews[box.id] else { return }
        textSnapshot = (pv.page.id, before)
        activate(tv, edit: false)
    }

    /// 貼上的一段文字變成的方塊（還沒放進頁面；at：頁面座標）
    private func pastedBox(_ string: String, page: NotePage, at: CGPoint, markdown: Bool) -> TextBox {
        var box = TextBox()
        box.text = string
        box.fontSize = TextDefaults.size(model.meta.id, dark: page.isDarkBackground) * pageScaleFactor(page.spec)
        box.bold = TextDefaults.bold(model.meta.id)
        box.x = min(max(at.x, 0), max(page.spec.width - 40, 0))
        box.y = min(max(at.y, 0), max(page.spec.height - 30, 0))
        box.rgba = TextDefaults.rgba(model.meta.id) ?? defaultTextRGBA(pdf: !page.isDarkBackground)
        // v12.17.40（使用者：圓盤貼上的文字也要照預設格式，例如框）：跟點兩下新增的一樣套「新文字方塊的框」
        let style = TextStyleDefault.load(dark: page.isDarkBackground)
        style.dress(&box)
        applyDefaultTemplate(&box, page: page)
        // v12.17.10（使用者：貼 AI 回覆的表格貼不了）：有表格 → Markdown 方塊（排成表格），寬度固定、不超出頁面
        if markdown {
            let k = pageScaleFactor(page.spec)
            box.markdown = true
            // v12.17.77：寬鬆的排版，左右的留白另外加寬（一行的字數跟以前一樣）
            box.airy = true
            box.fixedWidth = max(min(page.spec.width - box.x - 20 * k, 640 * k + box.fontSize * 2.4), 120 * k)
            box.width = box.fixedWidth ?? box.width
            if box.underline == false { box.underline = nil }   // Markdown 的標題照它的預設畫記
        }
        TallPaste.mark(&box, pasted: string, k: pageScaleFactor(page.spec), fresh: true)   // 很長的：排好後固定高度、在裡面滑（v12.17.74）
        if box.tallNew == true, TallPaste.surelyTall(box) { applyTallDefault(&box, page: page) }
        return box
    }

    /// 貼上的整則回覆裡夾著 HTML／SVG 程式碼（v12.17.67，使用者：希望複製對話就能貼進來）：
    /// 文字變 Markdown 方塊、HTML 變卡片，照順序往下排；整個算一步復原。白板才拆（A4 頁放不下）
    private func pasteMixed(_ string: String, at p: CGPoint) -> Bool {
        guard isBoard, !readOnly, let parts = HTMLCard.split(string), let pv = boardPV else { return false }
        let page = pv.page
        let s = max(pv.bounds.width / max(page.spec.width, 1), 0.0001)
        let local = pv.convert(p, from: self)
        let start = CGPoint(x: min(max(local.x / s, 0), page.spec.width - 40), y: min(max(local.y / s, 0), page.spec.height - 30))
        let k = pageScaleFactor(page.spec)
        let dark = page.isDarkBackground
        showMessage("chevron.left.forwardslash.chevron.right", "正在排版文字和 HTML…")
        Task { @MainActor [weak self] in
            // 先把每張卡片拍好、每段字量好，最後一次放上去
            enum Ready { case text(TextBox), card(UIImage, String) }
            var ready: [Ready] = []
            for part in parts {
                guard let self = self else { return }
                switch part {
                case .text(let t):
                    ready.append(.text(self.pastedBox(t, page: page, at: start, markdown: true)))
                case .html(let source, let raw):
                    if SelfTest.scene != nil { print("貼整則回覆：開始拍 HTML") }
                    let saved = HTMLCard.save(source)
                    if let id = saved { HTMLSweep.keep(id) }     // 剛刪掉過同樣的：不要清（v12.17.81）
                    if let id = saved, let image = await HTMLCardRenderer.shared.snapshot(source, dark: dark) {
                        ready.append(.card(HTMLCard.dress(image, title: HTMLCard.title(source), strip: HTMLCard.defaultStrip), id))
                    } else {                                    // 排不出來：留著原始碼，不要不見
                        ready.append(.text(self.pastedBox(raw, page: page, at: start, markdown: true)))
                    }
                }
            }
            let boxes = ready.compactMap { r -> TextBox? in if case .text(let b) = r { return b } else { return nil } }
            if SelfTest.scene != nil { print("貼整則回覆：拍完 \(HTMLCardRenderer.shared.steps)，排數學式") }
            // 沒排好就只能估高度，下面的卡片會疊到框上（第一次用要先下載排版程式，8 秒不夠）
            await RemoteAPI.renderMath(boxes, wrap: textWrapWidth(page.spec), timeout: 25)
            if SelfTest.scene != nil { print("貼整則回覆：數學式排完，放上去") }
            guard let self = self, await self.stillOpen(), self.model.location(of: page.id) != nil else {
                Store.tell("剛剛貼的回覆沒有放進去", "排版還沒好就離開了那一本。內容還在剪貼簿裡，回去再貼一次就好。", always: true)
                return
            }
            self.endTextSelection()
            self.dismissShapeEditor()
            var y = start.y
            var texts = self.model.texts(of: page.id)
            for r in ready {
                switch r {
                case .text(var box):
                    let f = PageRenderer.textFrameRect(box, page: page)
                    box.y += y - f.minY
                    texts.append(box)
                    y += f.height + 14 * k
                case .card(let image, let id):
                    var size = HTMLCard.cardSize(image, page: page.spec, seen: nil)
                    if size.width > 720 * k { size = CGSize(width: 720 * k, height: size.height * 720 * k / size.width) }
                    let x = min(start.x, max(page.spec.width - size.width, 0))
                    if self.addHTMLCard(image, id: id, dark: dark, pageID: page.id,
                                        frame: CGRect(origin: CGPoint(x: x, y: y), size: size)) == nil {
                        self.showMessage("exclamationmark.triangle", "有一張卡片存不進去（iPad 空間不夠？）")
                        continue
                    }
                    y += size.height + 14 * k
                }
            }
            self.setTextsRecorded(texts, pageID: page.id)
            self.showMessage("chevron.left.forwardslash.chevron.right", "放好了：HTML 的部分是卡片，點右下角打開來操作")
        }
        return true
    }

    func selfTestPasteMixed(_ string: String, at p: CGPoint) -> Bool { pasteMixed(string, at: p) }

    /// 自動測試（airy，v12.17.77）：貼上的用寬鬆的排版（像 Claude 對話），舊的方塊不可以跟著變高
    func selfTestAiry() async -> [String] {
        func ok(_ b: Bool) -> String { b ? "對" : "不對" }
        var out: [String] = []
        let text = #"""
        先講結論：可以，但不是用化學反應，是要改變原子核裡的**質子數**。

        $$\boxed{\text{嬗變}\iff Z\ \text{改變}}$$

        這裡說的方法是指**核反應或放射性衰變**，不是課本前面講的狀態變化。冰融化、鐵熔化都沒有動到原子核，所以不算。

        # 有哪些方法？

        **一、自然發生：放射性衰變**

        不穩定的原子核會自己改變：

        - $\alpha$ 衰變：放出 ${}^4_2\mathrm{He}$，$Z$ 減 2
        - $\beta^-$ 衰變：中子變成質子，$Z$ 加 1
        - $\beta^+$ 衰變或電子捕獲：質子變成中子，$Z$ 減 1
        - $\gamma$ 衰變：只放出能量，$Z$ 不變，**不算嬗變**

        例如鈾會變成釷：

        $${}^{238}_{92}\mathrm{U}\ \to\ {}^{234}_{90}\mathrm{Th}+{}^4_2\mathrm{He}$$

        **二、人工製造：用粒子撞原子核**

        - **帶電粒子**（質子、$\alpha$ 粒子）：會被原子核的正電排斥，要用加速器提高動能。
        - **中子**：不帶電，沒有庫侖位能障，慢中子也能進入原子核。

        核融合與核分裂也會產生新元素，能量是 $E=\frac{Z_1Z_2e^2}{4\pi\varepsilon_0 r}$ 這個量級。

        ## 比較

        | 種類 | 每個原子的能量 | 例子 |
        | --- | --- | --- |
        | 化學反應 | $1\sim10$ eV | 鐵生鏽 |
        | 核反應 | $1\sim10$ MeV | $\alpha$ 撞氮核 |

        > 能量差大約 $10^6$ 倍，所以火焰做不到。

        1. 先看 $Z$ 有沒有變
        2. 再看總能量夠不夠
           - 不夠就要加速

        ---

        ### 小結

        看 $Z$ 就好。
        """#
        guard let pv = boardPV else { return ["白板沒有打開：不對"] }
        let page = pv.page
        @MainActor func ready(_ id: UUID) async -> TextBoxView? {
            for _ in 0 ..< 60 {
                if let tv = pv.textViews[id], tv.renderedFrame != nil { return tv }
                try? await Task.sleep(for: .seconds(0.5))
            }
            return nil
        }
        // 1. 圓盤貼上
        pasteNewText(text, at: CGPoint(x: 40, y: 390))
        guard let id = activeText?.box.id, let tv = await ready(id) else { return ["沒有貼上、沒排好：不對"] }
        let width = tv.box.fixedWidth ?? 0
        out.append("貼上：寬鬆、在裡面滑，全部 \(Int(tv.fullHeight))、看得到 \(Int(tv.linkRect.height))、寬 \(Int(width))：\(ok(tv.box.airy == true && tv.isReeled))")
        // 2. 四周真的有留白（圖的左邊、上面那一條沒有字）
        let r = MathRenderer.request(for: tv.box, pageWidth: textWrapWidth(page.spec))
        if let cg = MathRenderer.shared.cached(r)?.cgImage {
            let em = CGFloat(cg.width) / width * tv.box.fontSize
            let left = cg.cropping(to: CGRect(x: 0, y: 0, width: em, height: CGFloat(cg.height)))
            let top = cg.cropping(to: CGRect(x: 0, y: 0, width: CGFloat(cg.width), height: em * 0.7))
            out.append("左邊、上面有留白：\(ok(left.map { MathRenderer.isBlank($0) } == true && top.map { MathRenderer.isBlank($0) } == true && !MathRenderer.isBlank(cg)))")
        } else {
            out.append("讀不到排好的圖：不對")
        }
        // 3. 以前的方塊
        var old = tv.box
        old.airy = nil
        let slide = old.isAiry
        old.viewHeight = nil
        old.viewOver = nil
        let plain = MathRenderer.request(for: old, pageWidth: textWrapWidth(page.spec))
        out.append("以前的：全部顯示的照舊、在裡面滑的變寬鬆：\(ok(!old.isAiry && !plain.airy && slide))")
        var sticky = tv.box
        sticky.sticky = true
        out.append("便利貼不變：\(ok(!sticky.isAiry))")
        // 4. 長按 Markdown 那一顆的開關、上一步
        let loose = tv.fullHeight
        endTextSelection()
        try? await Task.sleep(for: .seconds(0.4))
        activate(tv, edit: false)
        toggleTextAiry()
        _ = await ready(id)
        for _ in 0 ..< 20 where tv.fullHeight >= loose { try? await Task.sleep(for: .seconds(0.5)) }
        let tight = tv.fullHeight
        endTextSelection()
        try? await Task.sleep(for: .seconds(0.4))
        history.undo()
        try? await Task.sleep(for: .seconds(1))
        out.append("開關：寬鬆 \(Int(loose))、關掉 \(Int(tight))，上一步變回來：\(ok(tight < loose * 0.9 && pv.textViews[id]?.box.isAiry == true))")
        // 5. 全部顯示之後還是寬鬆的
        if let v = pv.textViews[id] {
            activate(v, edit: false)
            toggleTall()
            let still = v.box.isAiry && !v.isReeled
            endTextSelection()
            try? await Task.sleep(for: .seconds(0.4))
            history.undo()
            try? await Task.sleep(for: .seconds(1))
            out.append("全部顯示也是寬鬆的：\(ok(still && pv.textViews[id]?.isReeled == true))")
        }
        // 6. 割刀量的高度：不含下面的留白，越後面越高
        let cuts = [2, 6, 10]
        if let h = await MathRenderer.shared.measureCuts(r, cuts: cuts), h.count == 4 {
            out.append("割刀量高度 \(h.map { Int($0) })：\(ok(h[1] > 0 && h[1] < h[2] && h[2] < h[3] && h[3] < h[0]))")
        } else {
            out.append("割刀量不到高度：不對")
        }
        // 留給截圖：上面那個滑到中間、亮框；下面一個短的（全部顯示）
        let short = "## 短的回覆\n\n先看 $Z$ 有沒有變，再看能量夠不夠。\n\n- 化學反應：$1\\sim10$ eV\n- 核反應：$1\\sim10$ MeV\n\n所以火焰做不到。"
        pasteNewText(short, at: CGPoint(x: 40, y: 1050))
        if let s = activeText?.box.id, let v = await ready(s) {
            out.append("短的：寬鬆、全部顯示：\(ok(v.box.isAiry && !v.isReeled))")
        }
        endTextSelection()
        if let v = pv.textViews[id] {
            v.testReel(to: 0.16)
            startReeling(v)
        }
        try? await Task.sleep(for: .seconds(2))
        return out
    }

    /// 自動測試（tallstyle、tallpanel，v12.17.78）：方塊的底、可以滑的長方塊自己的預設。panel：最後打開卡片樣式面板截圖
    func selfTestTallStyle(panel: Bool) async -> [String] {
        func ok(_ b: Bool) -> String { b ? "對" : "不對" }
        guard let pv = boardPV else { return ["白板沒有打開：不對"] }
        let page = pv.page
        let dark = page.isDarkBackground
        let k = pageScaleFactor(page.spec)
        var out: [String] = []
        TextTemplates.defaultID = nil
        TallStyle.save(nil, dark: dark)
        TextStyleDefault.setChoice(.blue, dark: dark)
        // 自己編的：一看就很長的、要排好才知道很長的（式子高、原文短）、短的
        let long = "## 測試用的長回覆\n\n" + (1 ... 40).map { "第 \($0) 段：一般的說明文字，中間有 $a_{\($0)}^2+b^2=c^2$ 這種式子，看格線會不會從字的後面透出來。" }.joined(separator: "\n\n")
        let hidden = "## 式子很高\n\n" + (1 ... 18).map { "$$\\frac{\\dfrac{a_{\($0)}}{b}}{\\dfrac{c}{d}}$$" }.joined(separator: "\n\n")
        @MainActor func paste(_ text: String, x: CGFloat, y: CGFloat) async -> TextBoxView? {
            endTextSelection()
            try? await Task.sleep(for: .seconds(0.4))
            pasteNewText(text, at: CGPoint(x: x, y: y))
            guard let id = activeText?.box.id else { return nil }
            for _ in 0 ..< 60 {
                if let tv = pv.textViews[id], tv.renderedFrame != nil { break }
                try? await Task.sleep(for: .seconds(0.5))
            }
            try? await Task.sleep(for: .seconds(0.6))
            return pv.textViews[id]
        }
        /// 方塊左上角裡面那一塊（只有底、沒有字）有幾種深淺：有底只有一種，沒有底看得到格線
        @MainActor func shades(_ t: TextBox) -> Set<Int> {
            let now = model.page(page.id) ?? page
            let r = PageRenderer.textFrameRect(t, page: now)
            let strip = CGRect(x: r.minX + 5 * k, y: r.minY + 40 * k, width: 8 * k, height: 200 * k)      // 左邊留白的地方
            guard let cg = PageRenderer.renderCrop(now, crop: strip).cgImage else { return [] }
            var px = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            CGContext(data: &px, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            return Set(stride(from: 0, to: px.count, by: 4).map { Int(px[$0]) / 4 })
        }
        // 1. 沒選過：跟以前一樣，沒有底、格線看得到
        guard let a = await paste(long, x: 30, y: 420) else { return ["沒有貼上：不對"] }
        let bare = shades(a.box)
        out.append("沒選過：藍框、沒有底、看得到格線（\(bare.count) 種深淺）：\(ok(a.isReeled && a.box.back == nil && a.box.fill == TextBoxStyle.linkedFill && bare.count > 1))")
        // 2. 卡片樣式選「深一點」、「跟紙一樣」
        activate(a, edit: false)
        applyTextStyle(fill: a.box.fill, mode: a.box.fillMode ?? 2, shape: a.box.shape ?? 1, back: 1)
        let same = shades(a.box)
        applyTextStyle(fill: a.box.fill, mode: a.box.fillMode ?? 2, shape: a.box.shape ?? 1, back: 2)
        let deep = shades(a.box)
        out.append("底：跟紙一樣 \(same.sorted())、深一點 \(deep.sorted())，格線遮住、外框還在：\(ok(same.count == 1 && deep.count == 1 && (deep.first ?? 99) < (same.first ?? 0) && a.box.fillMode == 2))")
        // 3. 沒有框、只有底
        applyTextStyle(fill: nil, mode: 2, shape: 1, back: 2)
        out.append("沒有框、只有底：\(ok(a.box.fill == nil && a.box.hasPlate && shades(a.box).count == 1 && a.linkRect.width > a.contentRect.width / max(pv.bounds.width / page.spec.width, 0.0001) + 8))")
        applyTextStyle(fill: TextBoxStyle.linkedFill, mode: 2, shape: 1, back: 2)
        // 4. 長方塊的預設：一般的框加一層底；短的不受影響
        TallStyle.save(.withBack, dark: dark)
        let b = await paste(long, x: 430, y: 420)
        out.append("長方塊「加一層底」：框照一般的、有底：\(ok(b?.isReeled == true && b?.box.back == 2 && b?.box.fill == TextBoxStyle.linkedFill && b?.box.tallNew == nil))")
        let short = await paste("## 短的\n\n- 這個不用滑\n- 不應該有底", x: 430, y: 330)
        out.append("短的不受影響：\(ok(short?.isReeled == false && short?.box.back == nil))")
        // 5. 長方塊自己的樣子（天藍框、字級 20、跟紙一樣的底），要排好才知道很長的也會換
        TallStyle.save(TallStyle(style: TextStyleDefault(fill: TextBoxStyle.palette[12], fillMode: 2, shape: 1, fontSize: 20, back: 1)), dark: dark)
        let count = model.texts(of: page.id).count
        let c = await paste(hidden, x: 830, y: 420)
        for _ in 0 ..< 40 where c?.box.tallNew == true || c?.renderedFrame == nil { try? await Task.sleep(for: .seconds(0.5)) }   // 換了字級要重排
        out.append("排好才知道很長（全部 \(Int(c?.fullHeight ?? 0))）：天藍框、字級 \(Int((c?.box.fontSize ?? 0) / k))、有底：\(ok(c?.isReeled == true && c?.box.fill == TextBoxStyle.palette[12] && abs((c?.box.fontSize ?? 0) - 20 * k) < 0.01 && c?.box.back == 1))")
        out.append("存進資料裡的也是：\(ok(model.texts(of: page.id).first(where: { $0.id == c?.box.id })?.back == 1))")
        endTextSelection()
        try? await Task.sleep(for: .seconds(0.4))
        history.undo()
        try? await Task.sleep(for: .seconds(0.6))
        let gone = model.texts(of: page.id).count == count
        history.redo()
        try? await Task.sleep(for: .seconds(1))
        let again = model.texts(of: page.id).first { $0.id == c?.box.id }
        out.append("按一次上一步整個拿掉、重做回來樣子一樣：\(ok(gone && again?.back == 1 && again?.fill == TextBoxStyle.palette[12]))")
        // 6. 取消：回到跟一般的一樣；一般的預設也可以有底
        TallStyle.save(nil, dark: dark)
        TextStyleDefault.save(TextStyleDefault(fill: TextBoxStyle.palette[7], fillMode: 2, shape: 1, back: 2), dark: dark)
        let d = await paste("一般的新方塊", x: 830, y: 330)
        out.append("一般的預設有底：新方塊黃框、有底：\(ok(d?.box.back == 2 && d?.box.fill == TextBoxStyle.palette[7] && TextStyleDefault.choice(dark: dark) == .custom))")
        TextStyleDefault.setChoice(.blue, dark: dark)
        out.append("改選「藍框」：底一起拿掉：\(ok(TextStyleDefault.load(dark: dark).back == nil && TextStyleDefault.choice(dark: dark) == .blue))")
        endTextSelection()
        a.testReel(to: 0.1)
        if panel {
            TallStyle.save(.withBack, dark: dark)
            activate(a, edit: false)
            try? await Task.sleep(for: .seconds(0.5))
            showTextStyle()
        }
        try? await Task.sleep(for: .seconds(2))
        return out
    }

    /// 自動測試（tallbox、tallbar，v12.17.74）：太高的排版拍不拍得出來、貼上很長的內容在框裡滑
    func selfTestTall(bar: Bool) async -> [String] {
        func ok(_ b: Bool) -> String { b ? "對" : "不對" }
        var out: [String] = []
        // 自己編的長內容（排好約 2750 點高＝11000 像素：一定要超過 8192，才重現得出「只剩框」）
        var parts = ["# 測試用的長回覆", "先講結論：這一段是自動測試產生的。"]
        for i in 1 ... 22 {
            parts.append("**▍第 \(i) 小節**")
            parts.append("一般的說明文字，中間有 $a_{\(i)}^2+b^2=c^2$ 這種行內的式子。")
            parts.append("$$\\int_0^{\(i)}x^{\(i)}\\,dx=\\frac{\(i)^{\(i + 1)}}{\(i + 1)}\\tag{\(i)}$$")
        }
        let long = parts.joined(separator: "\n\n")

        /// 分成 12 段，每一段都要有字
        func bands(_ cg: CGImage) -> [Int] {
            (0 ..< 12).map { i in
                let h = cg.height / 12
                guard let c = cg.cropping(to: CGRect(x: 0, y: i * h, width: cg.width, height: h)) else { return 0 }
                return MathRenderer.isBlank(c) ? 0 : 1
            }
        }
        @MainActor func shoot(_ text: String, whole: Bool) async -> String {
            MathRenderer.testWhole = whole
            let r = MathRenderer.Request(text: text, width: 640, fixed: true, fontSize: 16, color: "#FFFFFF",
                                         bold: false, align: "left", markdown: true, underline: "")
            let image: UIImage? = await withCheckedContinuation { c in MathRenderer.shared.render(r) { c.resume(returning: $0) } }
            MathRenderer.testWhole = false
            guard let cg = image?.cgImage else { return "拍不出來" }
            return "\(cg.width)×\(cg.height)，有字的段 \(bands(cg).reduce(0, +))／12"
        }
        if !bar {
            out.append("舊做法（整張一次拍）：" + (await shoot(long + " ", whole: true)))
            let new = await shoot(long + "  ", whole: false)
            out.append("新做法（分段接起來）：\(new)：\(ok(new.hasSuffix("12／12")))")
        }

        guard let pv = boardPV else { return out + ["白板沒有打開：不對"] }
        pasteNewText(long, at: CGPoint(x: 50, y: 500))
        guard let id = activeText?.box.id else { return out + ["沒有貼上：不對"] }
        for _ in 0 ..< 60 {
            if pv.textViews[id]?.renderedFrame != nil { break }
            try? await Task.sleep(for: .seconds(0.5))
        }
        guard let tv = pv.textViews[id] else { return out + ["方塊不見了：不對"] }
        let page = pv.page
        out.append("貼上長內容：全部 \(Int(tv.fullHeight)) 點、看得到 \(Int(tv.linkRect.height))：\(ok(tv.isReeled && tv.fullHeight > 1500 && tv.contentRect.height / max(pv.bounds.width / page.spec.width, 0.0001) < TallPaste.height + 1))")
        let inside = CGPoint(x: tv.contentRect.midX, y: tv.contentRect.midY)
        out.append("選取中拖是移動方塊：\(ok(!(tv.hitTest(inside, with: nil) is BoxReel)))")
        out.append("工具列有那一顆、是開的：\(ok(tallState.show && tallState.on))")
        // 拉下面的角
        tv.onResizeHeight?(700)
        let taller = tv.box.window(tv.fullHeight) ?? 0
        tv.onResizeHeight?(420)
        out.append("調高度 700、420：\(ok(taller == 700 && tv.box.window(tv.fullHeight) == 420))")
        endTextSelection()

        // 先點一下才滑（v12.17.76）
        try? await Task.sleep(for: .seconds(0.3))
        let spot = tv.convert(inside, to: self)
        out.append("沒點：手指穿過去（捲白板）：\(ok(tv.hitTest(inside, with: nil) == nil && !tv.isUserInteractionEnabled && reelTarget(at: spot) === tv))")
        startReeling(tv)                                       // 真的點一下：馬上開始，0.3 秒後 singleTap 才來
        singleTap(at: spot)
        out.append("點一下：手指在裡面滑、框亮、沒有被選取：\(ok(tv.isReeling && tv.hitTest(inside, with: nil) is BoxReel && activeText == nil))")
        if let r = tv.reel {
            let mid = CGPoint(x: r.bounds.midX, y: r.bounds.midY)
            var held = true
            for f in [0.0, 0.4, 1.0] {
                tv.testReel(to: f)
                let m = CGPoint(x: r.bounds.midX, y: r.bounds.midY)
                for d in [CGPoint(x: 0, y: -40), CGPoint(x: 0, y: 40), CGPoint(x: 40, y: 3)] {
                    held = held && r.holds(from: CGPoint(x: m.x + d.x, y: m.y + d.y), moved: d)
                }
            }
            let outside = r.holds(from: mid, moved: CGPoint(x: 0, y: r.bounds.height * 2))
            out.append("滑到頂、滑到底、左右滑都留在方塊裡，從外面滑進來的不算：\(ok(held && !outside && r.alwaysBounceVertical))")
            tv.testReel(to: 0.4)
            let before = r.contentOffset.y / max(r.contentSize.height, 1)
            tv.apply(scale: pv.bounds.width / page.spec.width)
            out.append("重排之後還在原本的地方：\(ok(abs(r.contentOffset.y / max(r.contentSize.height, 1) - before) < 0.002))")
        } else {
            out.append("沒有捲動視圖：不對")
        }
        singleTap(at: spot)
        out.append("再點一下＝選取：\(ok(activeText === tv && !tv.isReeling))")
        endTextSelection()
        // 滑的時候不小心點到（v12.17.77）
        startReeling(tv)
        doubleTap(at: spot)
        out.append("點兩下＝選取，不會直接打字：\(ok(activeText === tv && !tv.textView.isFirstResponder))")
        doubleTap(at: spot)
        out.append("選取之後再點才打字：\(ok(activeText === tv && tv.textView.isFirstResponder))")
        tv.textView.resignFirstResponder()
        endTextSelection()
        try? await Task.sleep(for: .seconds(0.3))
        startReeling(tv)
        if let r = tv.reel {
            reelTouchDown = spot
            let still = reelTapIsSlide(CGPoint(x: spot.x + 2, y: spot.y + 3))
            let moved = reelTapIsSlide(CGPoint(x: spot.x, y: spot.y + 12))
            r.slidAt = CACurrentMediaTime()
            let sliding = reelTapIsSlide(spot)
            try? await Task.sleep(for: .seconds(0.5))
            let rest = reelTapIsSlide(spot)
            reelTouchDown = nil
            out.append("手指有移動、還在滑的不算點，停好了才算：\(ok(!still && moved && sliding && !rest && tv.isReeling))")
        }
        stopReeling()
        startReeling(tv)
        reelTappedAt = 0
        singleTap(at: CGPoint(x: spot.x, y: max(tv.convert(tv.frameRect, to: self).minY - 60, 70)))
        out.append("點旁邊＝結束，也不會選到東西：\(ok(!tv.isReeling && activeText == nil && tv.hitTest(inside, with: nil) == nil))")
        // 在區塊裡：第一下滑、第二下選區塊
        let mark = BoardFrame(name: "測試", x: tv.box.x - 60, y: tv.box.y - 60, width: 900, height: 700)
        let old = boardFrames
        model.notebook.frames = old + [mark]
        pv.syncBoardMarks(frames: boardFrames, pins: model.notebook.pins ?? [])
        let first = reelTarget(at: spot) === tv
        startReeling(tv)
        reelTappedAt = 0
        singleTap(at: spot)
        out.append("在區塊裡：第一下滑、第二下選區塊：\(ok(first && selectedFrameID == mark.id && !tv.isReeling))")
        deselectFrame()
        model.notebook.frames = old
        pv.syncBoardMarks(frames: boardFrames, pins: model.notebook.pins ?? [])

        // 開關、上一步
        try? await Task.sleep(for: .seconds(0.3))            // 同一輪裡的改動會併成一步
        activate(tv, edit: false)
        toggleTall()
        let all = tv.contentRect.height
        endTextSelection()
        try? await Task.sleep(for: .seconds(0.3))
        history.undo()
        try? await Task.sleep(for: .seconds(0.5))
        let back = pv.textViews[id]
        out.append("全部顯示、按上一步變回來：\(ok(all > 1500 && back?.isReeled == true && back?.box.viewHeight == 420))")

        // 匯出：方塊下面不可以有跑出來的字
        if let t = model.texts(of: page.id).first(where: { $0.id == id }) {
            let now = model.page(page.id) ?? page
            @MainActor func white(_ crop: CGRect) -> Int {
                guard let cg = PageRenderer.renderCrop(now, crop: crop).cgImage else { return -1 }
                var px = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
                CGContext(data: &px, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                    .draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
                return stride(from: 0, to: px.count, by: 4).filter { px[$0] > 200 && px[$0 + 1] > 200 }.count
            }
            let inBox = white(CGRect(x: t.x, y: t.y, width: 600, height: 400))
            let below = white(CGRect(x: t.x, y: t.y + 440, width: 600, height: 500))
            out.append("匯出：框裡有字 \(inBox)、框下面 \(below)：\(ok(inBox > 500 && below == 0))")
        }

        // 留給截圖
        if bar {
            if let v = pv.textViews[id] { activate(v, edit: false) }
            // 方塊的下緣在畫面的各個高度：工具列都不可以被左下角、右下角那幾顆蓋住
            let start = outer.contentOffset
            var covered = 0, over = 0
            for k in 0 ..< 24 {
                outer.contentOffset.y = start.y + CGFloat(k) * 40 - 480
                setNeedsLayout()
                layoutIfNeeded()
                positionTextBar()
                setNeedsLayout()
                layoutIfNeeded()
                if textBarCovered { covered += 1 }
                if cornerHUDs.contains(where: { $0.frame.intersects(textBar.frame) }) { over += 1 }
            }
            outer.contentOffset = start
            positionTextBar()
            out.append("工具列沒有被角落那幾顆蓋住（24 個高度，碰到的 \(over) 個）：\(ok(covered == 0))")
        } else {
            pv.textViews[id]?.testReel(to: 0.4)
            if let v = pv.textViews[id] { startReeling(v) }    // 截圖看亮框和提示
            // 旁邊放一個全部顯示的（看接起來的地方齊不齊：約 700 點的地方）
            var texts = model.texts(of: page.id)
            if var copy = texts.first(where: { $0.id == id }) {
                copy.id = UUID()
                copy.x += 700
                copy.y -= 60
                copy.viewHeight = nil
                copy.viewOver = nil
                texts.append(copy)
                setTextsRecorded(texts, pageID: page.id)
            }
        }
        try? await Task.sleep(for: .seconds(2))
        return out
    }

    /// 一圈按鈕裡的照片、相機、檔案：請外面的 SwiftUI 畫面打開選取畫面（InsertPickers）
    /// 白板右上角的 ＋（v12.8）：插入的東西放在畫面中間
    func insertFromToolbar(_ kind: InsertKind) {
        insertLocation = CGPoint(x: bounds.midX, y: bounds.midY)
        requestInsert(kind)
    }

    // MARK: 白板上的筆記本卡片（v12.12.0；說明在 BoardCards.swift）

    /// 右上角 ＋ 選的：卡片放在畫面中間
    func requestCard(_ request: CardRequest) {
        guard isBoard, !readOnly else { return }
        insertLocation = CGPoint(x: bounds.midX, y: bounds.midY)
        model.cardRequest = request
    }

    /// 浮動視窗裡剪刀的「貼到白板」（v12.15.0）：貼在視窗旁邊空著的地方，記住從哪裡剪的
    /// （選取這張圖，左下角的 ‹ 會打開那一本並跳回那裡）。avoiding：那個視窗在畫面上的位置
    @discardableResult
    func placeClip(_ image: UIImage, notebook: UUID, page: UUID, rect: CGRect, avoiding windowOnScreen: CGRect) -> UUID? {
        guard isBoard, !readOnly, let pv = boardPV else { return nil }
        // v12.15.1（使用者：貼到沒開視窗那邊、比較空的地方的中間）：視窗旁邊比較大的那一塊空地，
        // 在裡面找一個跟已經有的東西重疊最少、又靠近中間的位置。
        // v12.15.3：視窗的位置從螢幕座標換過來（以前直接拿 SwiftUI 那一層的座標，上下差了工具列那一段，圖會貼到視窗後面、畫面外面）
        let window = convert(windowOnScreen, from: nil)
        let top = safeAreaInsets.top + topBarHeight + 16
        let bottom = bounds.height - max(safeAreaInsets.bottom, 0) - 76      // 讓開左下、右下那兩排按鈕
        let height = max(bottom - top, 120)
        let leftRoom = max(window.minX, 0)
        let rightRoom = max(bounds.width - window.maxX, 0)
        var region = CGRect(x: 0, y: top, width: bounds.width, height: height)
        if window.width > 0, max(leftRoom, rightRoom) >= 160 {
            region = rightRoom >= leftRoom
                ? CGRect(x: window.maxX, y: top, width: rightRoom, height: height)
                : CGRect(x: 0, y: top, width: leftRoom, height: height)
        }
        region = region.insetBy(dx: 16, dy: 0)
        endImageSelection()
        pasteImage(image, at: CGPoint(x: region.midX, y: region.midY))
        guard let editor = imageEditor, editor.pageView === pv else { return nil }
        var box = editor.box
        let s = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
        // 空地放不下：縮小到放得下
        let fit = min((region.width - 16) / max(box.width * s, 1), (region.height - 16) / max(box.height * s, 1), 1)
        if fit < 1 {
            box.width *= max(fit, 0.1)
            box.height *= max(fit, 0.1)
        }
        let w = box.width * s
        let h = box.height * s
        // 已經有的東西（畫面座標）
        func onScreen(_ r: CGRect) -> CGRect {
            pv.convert(CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s), to: self)
        }
        var taken: [CGRect] = []
        for other in model.images(of: pv.page.id) where other.id != box.id {
            taken.append(onScreen(other.isMini ? other.miniRect : CGRect(x: other.x, y: other.y, width: other.width, height: other.height)))
        }
        for t in model.texts(of: pv.page.id) { taken.append(onScreen(PageRenderer.textFrameRect(t, page: pv.page))) }
        taken = taken.filter { $0.intersects(region) }
        let spanX = max(region.width - w, 0)
        let spanY = max(region.height - h, 0)
        var best = CGPoint(x: region.midX, y: region.midY)
        var bestScore = CGFloat.greatestFiniteMagnitude
        let steps = 8
        for iy in 0 ... steps {
            for ix in 0 ... steps {
                let cx = region.minX + w / 2 + spanX * CGFloat(ix) / CGFloat(steps)
                let cy = region.minY + h / 2 + spanY * CGFloat(iy) / CGFloat(steps)
                let r = CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h).insetBy(dx: -8, dy: -8)
                var overlap: CGFloat = 0
                for t in taken {
                    let i = r.intersection(t)
                    if !i.isNull { overlap += i.width * i.height }
                }
                let dx = (cx - region.midX) / max(region.width, 1)
                let dy = (cy - region.midY) / max(region.height, 1)
                let score = overlap + (dx * dx + dy * dy) * w * h * 0.6
                if score < bestScore {
                    bestScore = score
                    best = CGPoint(x: cx, y: cy)
                }
            }
        }
        // 整張都留在空地裡（放不下的那一邊就置中）
        best.x = spanX > 0 ? min(max(best.x, region.minX + w / 2), region.maxX - w / 2) : region.midX
        best.y = spanY > 0 ? min(max(best.y, region.minY + h / 2), region.maxY - h / 2) : region.midY
        let c = pv.convert(best, from: self)
        box.x = min(max(c.x / s - box.width / 2, 0), max(pv.page.spec.width - box.width, 0))
        box.y = min(max(c.y / s - box.height / 2, 0), max(pv.page.spec.height - box.height, 0))
        box.sourceNotebook = notebook
        box.sourcePage = page
        box.sourceRect = rect
        var images = model.images(of: pv.page.id)
        if let i = images.firstIndex(where: { $0.id == box.id }) { images[i] = box }
        model.setImages(images, pageID: pv.page.id)
        pv.syncImages(images)
        editor.update(box)
        lastClipScreenRect = onScreen(CGRect(x: box.x, y: box.y, width: box.width, height: box.height))
        showMessage("square.and.arrow.down.on.square", "已貼到白板：選取這張圖，按左下角的 ‹ 會回到剪下來的地方")
        return box.id
    }

    /// 自動測試用：最近一次貼到白板的圖在畫面上的位置
    private(set) var lastClipScreenRect: CGRect?

    /// 選取中的圖片左下角的 ‹（ImageEditorView 呼叫）：開剪下來的那一本的浮動視窗，跳到那一塊
    func openImageSource(_ box: ImageBox) {
        guard let notebook = box.sourceNotebook, let page = box.sourcePage else { return }
        guard Store.libraryCache.notebooks.contains(where: { $0.id == notebook && $0.deletedAt == nil }) else {
            showMessage("questionmark.folder", "找不到剪下來的那一本（可能被刪掉了）")
            return
        }
        endImageSelection()
        model.openCard(notebook, jumpTo: (page, box.sourceRect ?? CGRect.null))
    }

    /// 自動測試（tidytree）：11 個方塊、四層，位置亂放，用一鍵整理排好
    func selfTestTidyTree() -> String {
        guard let pv = boardPV else { return "沒有白板" }
        let id = pv.page.id
        let s = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
        let c = pv.convert(CGPoint(x: bounds.midX, y: bounds.midY), from: self)
        let center = CGPoint(x: c.x / s, y: c.y / s)
        let k = pageScaleFactor(pv.page.spec)
        let names = ["電磁學", "靜電學", "靜磁學", "電磁波", "高斯定律", "電位", "安培定律", "法拉第定律", "馬克士威方程", "電容", "例題 1"]
        let parents = [-1, 0, 0, 0, 1, 1, 2, 2, 3, 5, 9]
        var boxes: [TextBox] = []
        for (i, name) in names.enumerated() {
            var box = TextBox()
            box.text = name
            box.fontSize = 16 * k
            box.rgba = pv.page.isDarkBackground ? [1, 1, 1, 1] : [0, 0, 0, 1]
            box.x = i == 0 ? center.x - 40 * k : center.x - 300 * k + CGFloat((i * 137) % 520) * k
            box.y = i == 0 ? center.y : center.y - 260 * k + CGFloat((i * 89) % 430) * k
            boxes.append(box)
        }
        var links: [BoxLink] = []
        for (i, p) in parents.enumerated() where p >= 0 {
            links.append(BoxLink(from: boxes[p].id, fromSide: 1, to: boxes[i].id, toSide: 3))
        }
        model.setTexts(model.texts(of: id) + boxes, pageID: id)
        model.setLinks(model.links(of: id) + links, pageID: id)
        pv.syncLinks(model.links(of: id))
        pv.syncTexts(model.texts(of: id))
        tidyTexts(Set(boxes.map { $0.id }), pageID: id)
        let after = model.texts(of: id)
        var lines: [String] = []
        for name in ["電磁學", "靜電學", "高斯定律", "電容", "例題 1"] {
            if let t = after.first(where: { $0.text == name }) {
                lines.append(String(format: "%@：x %.0f、字級 %.0f", name, Double(t.x), Double(t.fontSize / max(k, 0.01))))
            }
        }
        return lines.joined(separator: "\n")
    }

    /// 自動測試（mindfold，v12.16.0）：SCAMPER 七個分支，「C 結合」收起來，再選中間的方塊（看「−」和橘色的數字）
    func selfTestMindFold() -> String {
        guard let pv = boardPV else { return "沒有白板" }
        let id = pv.page.id
        let s = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
        let c = pv.convert(CGPoint(x: bounds.midX * 0.7, y: bounds.midY), from: self)
        let center = CGPoint(x: c.x / s, y: c.y / s)
        let k = pageScaleFactor(pv.page.spec)
        let names = ["SCAMPER：讀書方法", "S 替代", "C 結合", "A 調整", "M 修改", "P 他用", "E 刪除", "R 重排",
                     "換一本課本", "用影片代替", "例題＋公式卡", "跟同學對答案", "先看習題"]
        let parents = [-1, 0, 0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 7]
        var boxes: [TextBox] = []
        for (i, name) in names.enumerated() {
            var box = TextBox()
            box.text = name
            box.fontSize = 16 * k
            box.rgba = pv.page.isDarkBackground ? [1, 1, 1, 1] : [0, 0, 0, 1]
            box.x = center.x + CGFloat(i * 61 % 300) * k
            box.y = center.y + CGFloat(i * 47 % 260) * k - 130 * k
            let font = TextBoxView.font(for: box, scale: 1)
            box.width = ceil((name as NSString).size(withAttributes: [.font: font]).width) + 2
            boxes.append(box)
        }
        var links: [BoxLink] = []
        for (i, p) in parents.enumerated() where p >= 0 {
            links.append(BoxLink(from: boxes[p].id, fromSide: 1, to: boxes[i].id, toSide: 3))
        }
        model.setTexts(model.texts(of: id) + boxes, pageID: id)
        model.setLinks(model.links(of: id) + links, pageID: id)
        pv.syncLinks(model.links(of: id))
        pv.syncTexts(model.texts(of: id))
        tidyTexts(Set(boxes.map { $0.id }), pageID: id)
        toggleBranch(boxes[2].id, pageID: id)                     // 「C 結合」收起來
        if let tv = pv.textViews[boxes[0].id] { activate(tv, edit: false) }
        let hiddenNow = pv.foldHidden.count
        // 再試「只展開到第 1 層」算出來對不對（不寫回去）
        let level1 = MindFold.expand(model.texts(of: id), links: model.links(of: id), from: boxes[0].id, level: 1)
        let folded1 = level1.filter { $0.branchFolded == true }.map { $0.text }.sorted().joined(separator: "、")
        let hidden1 = MindFold.hidden(texts: level1, links: model.links(of: id)).count
        return "收起「C 結合」：藏了 \(hiddenNow) 個（應該 2），畫出來的線 \(pv.shownLinkCount) 條（應該 10）\n只展開到第 1 層：收起 \(folded1)，藏 \(hidden1) 個（應該 S、C、R，5 個）"
    }

    /// 自動測試（voice，v12.16.0）：語音的膠囊（不開麥克風），假裝講了三句，看「一句一個方塊」排得怎樣
    func selfTestVoice() -> String {
        guard let pv = boardPV else { return "沒有白板" }
        let s = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
        let local = pv.convert(CGPoint(x: bounds.width * 0.3, y: bounds.height * 0.3), from: self)
        voiceMode = .notes(pageID: pv.page.id, x: local.x / s, y: local.y / s)
        voiceLastBox = nil
        VoiceWords.text = "特徵直 → 特徵值"                // v12.16.2：詞庫改字、拿掉句號
        if voiceBar.superview == nil { addSubview(voiceBar) }
        voiceBar.reset(hint: "講完一句停一下，就會變成一個方塊")
        voiceBar.show(status: "聽寫中（裝置上的新模型）")
        layoutVoiceBar()
        bringSubviewToFront(voiceBar)
        // 一句一句隔一下（像真的在講），下一個方塊才看得到上一個排好的樣子
        let sentences = ["高斯定律什麼時候可以用？要有足夠的對稱性。",
                         "球對稱、柱對稱、平面對稱三種。先畫 Gaussian surface。",
                         "特徵直怎麼求，先寫特徵方程式。"]
        for (i, sentence) in sentences.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6 * Double(i)) { [weak self] in
                self?.voiceFinal(sentence)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6 * Double(sentences.count) + 0.4) { [weak self] in
            guard let self = self else { return }
            self.voiceBar.show(text: "那電位的邊界條件呢")
            let texts = self.model.texts(of: pv.page.id)
            let periods = texts.contains { $0.text.contains("。") }
            let rects = texts.compactMap { pv.textViews[$0.id]?.linkRect }.sorted { $0.minY < $1.minY }
            var overlap = false
            for i in 1 ..< max(rects.count, 1) where rects[i].minY < rects[i - 1].maxY { overlap = true }
            let notes = "假裝講了三句：\(texts.count) 個方塊（應該 3）；" + (overlap ? "有疊到（錯）" : "沒有疊到（對）")
                + "；" + (periods ? "還有句號（錯）" : "沒有句號（對）") + "\n第三句：" + (texts.last?.text ?? "")
            // v12.17.70：同一個方塊連續講三句，中間要補逗號、數學式照樣轉
            var box = TextBox()
            box.x = local.x / s; box.y = (rects.map(\.maxY).max() ?? 0) + 60; box.width = 420; box.fontSize = 18; box.rgba = [1, 1, 1, 1]
            let all = texts + [box]
            self.model.setTexts(all, pageID: pv.page.id)
            pv.syncTexts(all)
            self.voiceTyped = nil
            self.voiceMode = .box(box.id, pageID: pv.page.id)
            for (i, sentence) in ["先看邊界條件。", "Boundary condition 要代在r等於a的地方。", "再解特徵直。"].enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6 * Double(i)) { [weak self] in self?.voiceFinal(sentence) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in
                guard let self = self else { return }
                VoiceWords.text = ""
                self.endTextSelection()
                let got = self.model.texts(of: pv.page.id).first { $0.id == box.id }?.text ?? "不見了"
                let want = "先看邊界條件，Boundary condition 要代在$r = a$的地方，再解特徵值"
                let same = "\n同一個方塊講三句：" + got + (got == want ? "（對）" : "（錯，應該是「\(want)」）")
                SelfTest.show(notes + same + self.selfTestVoiceSwitch(pv, x: local.x / s + 460, y: local.y / s))
            }
        }
        return "講三句中…"
    }

    /// 語音講到一半換方塊（v12.17.80）：先講的一句晚回來，要進第一個、不搶走第二個的選取；之後講的進第二個
    private func selfTestVoiceSwitch(_ pv: NotePageView, x: CGFloat, y: CGFloat) -> String {
        var a = TextBox(), b = TextBox(), c = TextBox()
        for (i, k) in [CGFloat(0), 90, 180].enumerated() {
            var t = TextBox()
            t.x = x; t.y = y + k; t.width = 300; t.fontSize = 18; t.rgba = [1, 1, 1, 1]
            if i == 0 { a = t } else if i == 1 { b = t } else { c = t }
        }
        let id = pv.page.id
        model.setTexts(model.texts(of: id) + [a, b, c], pageID: id)
        pv.syncTexts(model.texts(of: id))
        func text(_ t: TextBox) -> String { model.texts(of: id).first { $0.id == t.id }?.text ?? "收掉了" }
        guard let ta = pv.textViews[a.id], let tb = pv.textViews[b.id], let tc = pv.textViews[c.id] else { return "\n換方塊：方塊沒出來" }
        activate(ta, edit: true)
        voiceMode = .box(a.id, pageID: id)
        voicePlaces = [.box(a.id, pageID: id)]
        voiceFinal("晶體結構", mark: 0)
        activate(tc, edit: false)                              // 經過第三個，什麼都沒講
        activate(tb, edit: true)
        voiceFinal("晶格", mark: 0)
        let stay = activeText === tb
        voiceFinal("基底", mark: 2)
        voiceFinal("兩個合起來", mark: 2)
        let third = text(c)
        voiceEnded()
        let kept = textSnapshot?.texts.first { $0.id == a.id }?.text ?? "沒有"
        endTextSelection()
        let after = "\(text(a))／\(text(b))／\(third)"
        let good = after == "晶體結構，晶格／基底，兩個合起來／收掉了" && stay && kept == "晶體結構，晶格"
        return "\n講到一半換方塊：\(after)；選取\(stay ? "沒有被搶走" : "被搶走")；上一步會回到 \(kept)" + (good ? "（對）" : "（錯）")
    }

    /// 自動測試（mathpaste，v12.16.3）：使用者白板上沒排出來的兩段數學式（從 AI 貼過來的）原樣放上去，看排不排得出來
    func selfTestMathPaste(_ done: @escaping (String) -> Void) {
        guard let pv = boardPV else { done("沒有白板"); return }
        let a = #"$\text{rank}(A)\le m<n$，所以 $\text{nullity}(A)=n-\text{rank}(A)\ge n-m>0$。一定有方向被壓到 $\vec 0$，永遠不可能一對一，但有可能是滿射。"# + "\n\n"
            + #"$$B=\begin{pmatrix}1&0&1\\0&1&1\end{pmatrix}$$"# + "\n\n"
            + #"　　前兩行已經是 $\mathbb R^2$ 的標準基底，所以 $\text{rank}(B)=2=m$，$B$ 是滿射。代價是 $\text{nullity}(B)=3-2=1$：解 $x_1+x_3=0,\ x_2+x_3=0$ 得 $\text{Null}(B)=\text{span}\{(-1,-1,1)^T\}$。"#
        let b = #"""
        \begin{aligned}
        &\text{rank}(A)\le m<n\text{，所以 }\text{nullity}(A)=n-\text{rank}(A)\ge n-m>0\text{。}\\
        &\text{一定有方向被壓到 }\vec 0\text{，永遠不可能一對一，但有可能是滿射。}\\[1em]
        &B=\begin{pmatrix}1&0&1\\0&1&1\end{pmatrix}\\[1em]
        &\text{前兩行已經是 }\mathbb R^2\text{ 的標準基底，所以 }\text{rank}(B)=2=m\text{，}B\text{ 是滿射。}\\
        &\text{代價是 }\text{nullity}(B)=3-2=1\text{：解 }x_1+x_3=0,\ x_2+x_3=0\\
        &\text{得 }\text{Null}(B)=\text{span}\{(-1,-1,1)^T\}\text{。}
        \end{aligned}
        """#
        let center = pv.convert(CGPoint(x: bounds.width * 0.08, y: bounds.height * 0.22), from: self)
        let k = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
        var boxes: [TextBox] = []
        for (i, text) in [a, b].enumerated() {
            var box = TextBox()
            box.text = text
            box.fontSize = 16 / k
            box.rgba = [1, 1, 1, 1]
            box.fixedWidth = 640 / k
            box.width = 640 / k
            box.x = center.x / k
            box.y = center.y / k + CGFloat(i) * 380 / k
            boxes.append(box)
        }
        model.setTexts(model.texts(of: pv.page.id) + boxes, pageID: pv.page.id)
        pv.syncTexts(model.texts(of: pv.page.id))
        DispatchQueue.main.asyncAfter(deadline: .now() + 9) { [weak pv] in
            guard let pv = pv else { return }
            let width = textWrapWidth(pv.page.spec)
            let result = boxes.enumerated().map { i, box -> String in
                let req = MathRenderer.request(for: box, pageWidth: width)
                let ok = MathRenderer.shared.cached(req) != nil
                return "第 \(i + 1) 段：" + (ok ? "排出來了" : "沒排出來") + (MathRenderer.needsRender(box) ? "" : "（沒被當成數學式）")
            }
            done(result.joined(separator: "；"))
        }
    }

    /// 自動測試（textedge，v12.16.2）：頁面右邊放一個方塊、打一長句，看有沒有收在頁面裡面；再打開卡片樣式面板
    func selfTestTextEdge() -> String {
        guard let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id] else { return "沒有頁面" }
        var box = TextBox()
        box.fontSize = 22
        box.rgba = [0.1, 0.1, 0.1, 1]
        box.x = page.spec.width - 230
        box.y = 160
        let style = TextStyleDefault.load(dark: page.isDarkBackground)
        box.fill = style.fill
        box.fillMode = style.fillMode
        box.shape = style.shape
        model.setTexts([box], pageID: page.id)
        pv.syncTexts([box])
        guard let tv = pv.textViews[box.id] else { return "方塊沒出來" }
        activate(tv, edit: false)
        updateActive { $0.text = "用將個別基底代入轉換的那個公式，再排成矩陣的行" }
        let r = tv.linkRect
        showTextStyle()
        return String(format: "方塊右邊 %.0f，頁面寬 %.0f（應該 ≤ 頁寬）；固定寬度 %.0f；預設樣式 %@",
                      r.maxX, page.spec.width, tv.box.fixedWidth ?? -1, style.fill == nil ? "沒有" : "淡紫藍外框")
    }

    /// 自動測試（editwrap，v12.17.52）：固定寬度、自動寬度的方塊打長長的 LaTeX 原文，輸入中字會不會跑到框外、最後一個字點不點得到
    func selfTestEditWrap(_ done: @escaping (String) -> Void) {
        guard let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id] else { return done("沒有頁面") }
        let raw = "$F_\\theta$ 穿過的面，有一邊沿著緯線，長度 $r\\sin\\theta\\,d\\phi$。越靠近赤道，緯線圈越大，所以截面正比於 $\\sin\\theta$，要綁進微分裡、外面除回 $\\sin\\theta$。另外，沿 $\\theta$ 走一步的實際長度是 $r\\,d\\theta$，所以還要再除一個 $r$"
        var fixed = TextBox()
        fixed.text = raw
        fixed.fontSize = 16
        fixed.x = 60; fixed.y = 80
        fixed.fixedWidth = 300; fixed.width = 300
        fixed.fill = [0.45, 0.72, 1.0]; fixed.fillMode = 2; fixed.shape = 1
        var auto = TextBox()
        auto.text = raw
        auto.fontSize = 16
        auto.x = 60; auto.y = 460
        model.setTexts([fixed, auto], pageID: page.id)
        pv.syncTexts([fixed, auto])
        var lines: [String] = []
        func check(_ id: UUID, _ name: String, next: @escaping () -> Void) {
            guard let tv = pv.textViews[id] else { lines.append(name + "：方塊沒出來"); return next() }
            activate(tv, edit: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                let r = tv.selfTestTypedOverflow()
                lines.append(String(format: "%@：字右邊 %.0f、框右邊 %.0f；字下緣 %.0f、框下緣 %.0f（字都應該 ≤ 框）；最後一個字點得到：%@",
                                    name, r.text.maxX, r.box.maxX, r.text.maxY, r.box.maxY, r.lastHit ? "是" : "否"))
                next()
            }
        }
        check(fixed.id, "固定寬度 300") {
            self.endTextSelection()
            check(auto.id, "自動寬度") { done(lines.joined(separator: "\n")) }
        }
    }

    /// 自動測試（placemarks，v12.16.0）：六頁；從第 1 頁用大綱跳到第 5 頁（自動記號），按 ↩︎ 回第 1 頁，
    /// 再跳到第 3 頁、放一個記號
    func selfTestPlaceMarks(_ done: @escaping (String) -> Void) {
        while model.notebook.rows.count < 6 { insertRow(at: model.notebook.rows.count) }
        jump(toRow: 0, page: 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self = self else { return }
            self.navigate(toRow: 4, page: 0)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self = self else { return }
                let afterJump = self.model.focusRow + 1
                self.placeMarkTapped()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                    guard let self = self else { return }
                    let afterBack = self.model.focusRow + 1
                    self.navigate(toRow: 2, page: 0)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                        guard let self = self else { return }
                        self.addPlaceMarkHere()
                        let rows = self.model.notebook.rows
                        let list = self.model.placeMarks.map { Self.pageLabel($0.page, in: rows) + ($0.auto ? "（自動）" : "（自己放的）") }
                        done("跳到第 \(afterJump) 頁（應該 5）→ 按 ↩︎ 回到第 \(afterBack) 頁（應該 1）\n記號：" + list.joined(separator: "、"))
                    }
                }
            }
        }
    }

    /// 自動測試（draftpull，v12.16.1）：抽屜開著時，在外面這本畫一條橫過交界的線，看放開後有沒有切在交界
    func selfTestTrim() -> String {
        guard let row = model.notebook.rows.first, let page = row.pages.first, let pv = pageViews[page.id],
              let edge = Drafts.edgeX else { return "抽屜沒開或找不到頁面（edgeX=\(Drafts.edgeX.map { "\($0)" } ?? "nil")）" }
        let ink = PKInk(.pen, color: .systemRed)
        let y: CGFloat = 260
        var points: [PKStrokePoint] = []
        var x: CGFloat = 40
        while x < page.spec.width - 20 {
            points.append(PKStrokePoint(location: CGPoint(x: x, y: y), timeOffset: TimeInterval(points.count) * 0.01,
                                        size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2))
            x += 6
        }
        let stroke = PKStroke(ink: ink, path: PKStrokePath(controlPoints: points, creationDate: Date()))
        let before = pv.canvas.drawing.strokes.count
        var drawing = pv.canvas.drawing
        drawing.strokes.append(stroke)
        pv.setDrawingRecorded(drawing)
        finishPenStroke(on: pv, countBefore: before)
        guard let last = pv.canvas.drawing.strokes.last else { return "沒有筆跡" }
        let maxX = last.path.map { $0.location.applying(last.transform).x }.max() ?? 0
        let z = max(pv.canvas.zoomScale, 0.0001)
        let endOnScreen = pv.canvas.convert(CGPoint(x: maxX * z, y: 0), to: nil).x
        return String(format: "抽屜左邊緣 %.0f；紅線畫到頁面 %.0f，切完停在螢幕 %.0f（應該 ≤ 交界）", edge, page.spec.width - 20, endOnScreen)
    }

    /// 自動測試（clip）：浮動視窗裡的筆記本，第一頁左上角剪一塊貼到白板
    func selfTestClip() {
        guard let page = model.notebook.rows.first?.pages.first else { return }
        cropResult = (page.id, CGRect(x: 20, y: 20, width: min(420, page.spec.width - 40), height: 240))
        cropToBoard()
        // v12.15.3：再剪第二塊（使用者：第二塊進不了白板），然後選第一個框（右下角出現 → 和顏色）
        cropResult = (page.id, CGRect(x: 40, y: 300, width: min(300, page.spec.width - 80), height: 160))
        cropToBoard()
        if let pv = pageViews[page.id], let first = model.clips(of: page.id).first {
            setClipColor(first.id, rgb: 0x4A8FE0, pageID: page.id)
            pv.selectClip(first.id)
        }
    }

    /// 自動測試（cropside，v12.17.51）：格線紙上貼一張四色的大圖，剪刀只框左上那一塊 → 往右新建旁頁，
    /// 新旁頁上應該只有左上那一塊（紅色），不是整張
    func selfTestCropSide() -> (String, UIImage?) {
        guard let page = model.notebook.rows.first?.pages.first else { return ("沒有頁面", nil) }
        let quad = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 400)).image { ctx in
            UIColor.systemRed.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
            UIColor.systemGreen.setFill(); ctx.fill(CGRect(x: 200, y: 0, width: 200, height: 200))
            UIColor.systemBlue.setFill(); ctx.fill(CGRect(x: 0, y: 200, width: 200, height: 200))
            UIColor.systemYellow.setFill(); ctx.fill(CGRect(x: 200, y: 200, width: 200, height: 200))
        }
        guard let file = Store.saveImage(quad, pageID: page.id) else { return ("存圖失敗", nil) }
        var box = ImageBox(file: file)
        box.x = 60; box.y = 100; box.width = 400; box.height = 400
        model.setImages([box], pageID: page.id)
        pageViews[page.id]?.syncImages([box])
        // 框：圖的左上那一塊（頁面 60～260、100～300）再往外多 10 點
        cropResult = (page.id, CGRect(x: 50, y: 90, width: 210, height: 210))
        cropToSidePage(left: false)
        guard let row = model.notebook.rows.first, row.pages.count > 1, let side = row.pages.last,
              let images = side.images, let copy = images.first,
              let piece = Store.loadImage(copy.file, pageID: side.id) else { return ("旁頁沒有圖", nil) }
        let text = String(format: "旁頁 %d 張圖；位置 (%.0f, %.0f) 大小 %.0f×%.0f（應該 200×200）；圖 %.0f×%.0f 像素",
                          images.count, copy.x, copy.y, copy.width, copy.height,
                          piece.size.width * piece.scale, piece.size.height * piece.scale)
        return (text, piece)
    }

    /// 自動測試（undoink，v12.15.7）：照 PencilKit 叫代理的順序假裝寫字（開始 → 筆跡改變 → 放開；
    /// 也試「開始 → 放開 → 筆跡改變」），中間按上一步、重做、再寫，每一步記下畫布和檔案裡各有幾筆
    func selfTestUndoInk(_ done: @escaping (String) -> Void) {
        guard let first = model.notebook.rows.first?.pages.first else { return done("沒有頁面") }
        let pageID = first.id
        let strokes = BoardTileCheck.makeStrokes(count: 12, markers: 0, origin: CGPoint(x: 80, y: 120),
                                                 spread: CGSize(width: 400, height: 500))
        var lines: [String] = []
        var next = 0
        func pv() -> NotePageView? { pageViews[pageID] }
        func count() -> String {
            Store.finishPendingSaves()
            let canvas = pv()?.canvas.drawing.strokes.count ?? -1
            let file = Store.loadDrawing(pageID).strokes.count
            return "畫布 \(canvas)／檔案 \(file)"
        }
        func write(endFirst: Bool) {
            guard let pv = pv(), next < strokes.count else { return }
            pv.canvasViewDidBeginUsingTool(pv.canvas)
            var d = pv.canvas.drawing
            d.strokes.append(strokes[next])
            next += 1
            if endFirst {
                pv.canvasViewDidEndUsingTool(pv.canvas)
                pv.canvas.drawing = d
            } else {
                pv.canvas.drawing = d
                pv.canvasViewDidEndUsingTool(pv.canvas)
            }
        }
        let steps: [(String, () -> Void)] = [
            ("寫第 1 筆", { write(endFirst: false) }),
            ("寫第 2 筆", { write(endFirst: false) }),
            ("寫第 3 筆（先放開）", { write(endFirst: true) }),
            ("上一步", { self.history.undo() }),
            ("寫第 4 筆", { write(endFirst: false) }),
            ("上一步", { self.history.undo() }),
            ("上一步", { self.history.undo() }),
            ("重做", { self.history.redo() }),
            ("寫第 5 筆", { write(endFirst: false) }),
            ("寫第 6 筆", { write(endFirst: true) }),
            ("上一步", { self.history.undo() }),
            ("寫第 7 筆，假裝第 1 筆被吃掉", {
                guard let pv = pv(), next < strokes.count else { return }
                pv.canvasViewDidBeginUsingTool(pv.canvas)
                var d = pv.canvas.drawing
                if !d.strokes.isEmpty { d.strokes.removeFirst() }
                d.strokes.append(strokes[next])
                next += 1
                pv.canvas.drawing = d
                pv.canvasViewDidEndUsingTool(pv.canvas)
            }),
            ("上一步", { self.history.undo() }),
        ]
        func run(_ i: Int) {
            guard i < steps.count else {
                lines.append("預期：吃掉後補回＝4；最後上一步＝3（第 1、2、5 筆）")
                return done(lines.joined(separator: "\n"))
            }
            steps[i].1()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                self.flushAll()
                lines.append("\(steps[i].0)：\(count())")
                run(i + 1)
            }
        }
        run(0)
    }

    /// 自動測試（notetools，v12.15.11）：一張展開的便利貼、一張收起來的、一個跳到第 3 頁的捷徑
    func selfTestNoteTools() {
        guard let pv = pageViews.values.first(where: { $0.page.id == model.currentPageID }) ?? pageViews.values.first else { return }
        func at(_ fx: CGFloat, _ fy: CGFloat) -> CGPoint {
            pv.convert(CGPoint(x: pv.bounds.width * fx, y: pv.bounds.height * fy), to: self)
        }
        createSticky(at: at(0.15, 0.3))
        updateActive { $0.text = "補充：高斯面要選對稱的，\n電場才能提出積分外面" }
        endTextSelection()
        createSticky(at: at(0.6, 0.3))
        updateActive { $0.text = "收起來的便利貼" }
        foldSticky()
        if model.notebook.rows.count > 2, let page = model.notebook.rows[2].pages.first {
            placeJump(PageJump(notebook: nil, page: page.id), label: "→ 第 3 頁", at: at(0.15, 0.55))
        }
        // v12.15.12：便利貼上的手寫；一張蓋在課本的字上（匯出時應該收成小圖示）
        createSticky(at: at(0.55, 0.62))
        updateActive { box in
            let strokes = BoardTileCheck.makeStrokes(count: 6, markers: 0, origin: CGPoint(x: 20, y: 20),
                                                     spread: CGSize(width: 150, height: 50))
            box.ink = PKDrawing(strokes: strokes).dataRepresentation()
        }
        endTextSelection()
        createSticky(at: at(0.3, 0.12))
        updateActive { $0.text = "蓋住課本的字" }
        endTextSelection()
        // 右下角放一張這一頁的縮圖（跟匯出一樣的畫法）
        if let page = model.page(pv.page.id) {
            let thumb = UIImageView(image: Thumbnail.image(for: page, width: 260))
            thumb.layer.borderColor = UIColor.systemRed.cgColor
            thumb.layer.borderWidth = 2
            thumb.frame = CGRect(x: bounds.width - 300, y: bounds.height - 420, width: 260, height: 260 * page.spec.height / page.spec.width)
            addSubview(thumb)
        }
    }

    /// 自動測試（textzone）：新增一個文字方塊、打字中（看手寫區有沒有關掉）
    func selfTestTextZone() {
        guard let pv = pageViews.values.first else { return }
        let p = pv.convert(CGPoint(x: pv.bounds.width * 0.25, y: pv.bounds.height * 0.25), to: self)
        createText(at: p)
        updateActive { $0.text = "用鍵盤打的字" }
        if let tv = activeText {
            tv.placeCursor(at: p, from: self)
            textEditingChanged(tv)
        }
    }

    /// 自動測試：指定接下來放卡片的位置
    func insertLocationForTest(_ p: CGPoint) {
        insertLocation = p
    }

    /// 一次放好幾張卡片（匯入文件）：從剛剛長按的位置往右排，一列 4 張
    func placeCards(for metas: [NotebookMeta]) {
        guard isBoard, !metas.isEmpty else { return }
        let base = insertLocation ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let step = PaperRenderer.gridUnit * 8 * scale
        for (i, meta) in metas.enumerated() {
            placeCard(for: meta, at: CGPoint(x: base.x + CGFloat(i % 4) * step, y: base.y + CGFloat(i / 4) * step * 1.6))
        }
        showMessage("doc.badge.plus", metas.count == 1 ? "已匯入「\(metas[0].title)」：點卡片選取，再按左上角打開"
                                                       : "已匯入 \(metas.count) 份文件")
    }

    /// 在白板上放一張筆記本的卡片：一張帶連結的圖片（封面＋標題），放在剛剛長按的位置（或畫面中間）。可以復原
    func placeCard(for meta: NotebookMeta, at viewPoint: CGPoint? = nil) {
        guard isBoard, !readOnly, let pv = boardPV else { return }
        let id = pv.page.id
        let image = CardCover.image(for: meta, caption: meta.title)
        guard let file = Store.saveImage(image, pageID: id) else { return }
        let w = PaperRenderer.gridUnit * 7                       // 卡片寬 7 格
        let h = w * image.size.height / max(image.size.width, 1)
        var box = ImageBox(file: file)
        box.width = w
        box.height = h
        box.link = meta.id
        box.caption = meta.title
        let vp = viewPoint ?? insertLocation ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let local = pv.convert(vp, from: self)
        box.x = min(max(local.x / max(s, 0.0001) - w / 2, 0), max(pv.page.spec.width - w, 0))
        box.y = min(max(local.y / max(s, 0.0001) - h / 2, 0), max(pv.page.spec.height - h, 0))
        endTextSelection()
        dismissShapeEditor()
        endImageSelection()
        let before = model.images(of: id)
        model.setImages(before + [box], pageID: id)
        pv.syncImages(model.images(of: id))
        history.registerUndo(withTarget: self) { notebook in
            notebook.restoreImages(pageID: id, to: before)
        }
    }

    /// 章節分冊的卡片（v12.17.36）：大本的幾章各放一張，排成一列，放在剛剛長按的位置（或畫面中間）。一步復原
    func placeChapterCards(for meta: NotebookMeta, _ refs: [ChapterRef], at viewPoint: CGPoint? = nil) {
        guard isBoard, !readOnly, let pv = boardPV, !refs.isEmpty else { return }
        let id = pv.page.id
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let vp = viewPoint ?? insertLocation ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let local = pv.convert(vp, from: self)
        let w = PaperRenderer.gridUnit * 7
        let gap = PaperRenderer.gridUnit
        var x = local.x / max(s, 0.0001) - w / 2
        let y0 = local.y / max(s, 0.0001)
        endTextSelection()
        dismissShapeEditor()
        endImageSelection()
        let before = model.images(of: id)
        var added: [ImageBox] = []
        for ref in refs {
            let caption = Chapters.caption(meta, ref)
            let image = CardCover.image(for: meta, caption: caption, chapter: ref)
            guard let file = Store.saveImage(image, pageID: id) else { continue }
            let h = w * image.size.height / max(image.size.width, 1)
            var box = ImageBox(file: file)
            box.width = w
            box.height = h
            box.link = meta.id
            box.chapter = ref
            box.caption = caption
            box.x = min(max(x, 0), max(pv.page.spec.width - w, 0))
            box.y = min(max(y0 - h / 2, 0), max(pv.page.spec.height - h, 0))
            added.append(box)
            x += w + gap
        }
        guard !added.isEmpty else { return }
        model.setImages(before + added, pageID: id)
        pv.syncImages(model.images(of: id))
        history.registerUndo(withTarget: self) { notebook in
            notebook.restoreImages(pageID: id, to: before)
        }
        showMessage("book.pages", added.count == 1 ? "放了「\(added[0].caption ?? "")」：只會打開這一章，寫的東西就寫在大本裡"
                                                   : "放了 \(added.count) 本分冊：每本只打開那一章，寫的東西都寫在大本裡")
    }

    /// 選取中的卡片 →「做成章節分冊」：選章之後在旁邊放分冊的卡片（原本的卡片留著）
    func makeChapterFromCard() {
        guard let box = imageEditor?.box, let link = box.link,
              let meta = Store.libraryCache.notebooks.first(where: { $0.id == link && $0.deletedAt == nil }) else { return }
        guard Store.loadNotebook(meta.id).board != true else {
            showMessage("rectangle.dashed", "白板沒有章節，不能做成分冊")
            return
        }
        let s = boardPV.map { $0.bounds.width / max($0.page.spec.width, 1) } ?? 1
        let right = boardPV.map { convert(CGPoint(x: (box.x + box.width * 1.5 + PaperRenderer.gridUnit) * s, y: (box.y + box.height / 2) * s), from: $0) }
        endImageSelection()
        model.chapterPick = ChapterPickRequest(meta: meta, at: right)
    }

    /// 分冊：大本在別的地方改過，照範圍重新拿那一段、重排
    /// saveFirst：false＝大本剛寫進新的內容，這邊只把筆跡寫完，不要拿這一段舊的去蓋（v12.17.69）
    func reloadChapter(saveFirst: Bool = true) {
        guard model.chapter != nil else { return }
        if saveFirst { flushAll() } else { for pv in pageViews.values { pv.flush() } }
        model.reloadFromDisk()
        clearHistory()
        rebuild()
        layoutDocument()
    }

    /// 正在打的字、選取中的東西先收好（存進這一本）
    func settle() {
        endTextSelection()
        dismissShapeEditor()
        endImageSelection()
        deselectLink()
    }

    /// 自動測試：直接改某一頁的文字方塊
    func selfTestSetTexts(_ texts: [TextBox], pageID: UUID) {
        model.setTexts(texts, pageID: pageID)
        pageViews[pageID]?.syncTexts(texts)
    }

    /// 分冊視窗的 ⋯「前面多一頁」等（v12.17.36）：存好、換範圍、整份重排（復原紀錄清掉）
    func adjustChapter(before db: Int, after da: Int) {
        guard model.chapter != nil else { return }
        endTextSelection()
        dismissShapeEditor()
        endImageSelection()
        flushAll()
        let keep = model.currentPageID
        guard model.adjustChapter(before: db, after: da) else {
            showMessage("book.pages", db + da < 0 ? "只剩一頁了，不能再少" : "已經到大本的頭（或尾）了")
            return
        }
        clearHistory()
        rebuild()
        layoutDocument()
        let rows = model.notebook.rows
        if let k = keep, let r = rows.firstIndex(where: { $0.pages.contains { $0.id == k } }) { jump(toRow: r, page: 0) }
        else { jump(toRow: db > 0 ? 0 : max(rows.count - 1, 0), page: 0) }
        if let ref = model.chapter {
            showMessage("book.pages", Chapters.describe(ref, in: Store.loadNotebook(model.meta.id)))
        }
    }

    /// 分冊視窗裡前後加減頁之後：那張卡片記住新的範圍、封面重畫
    func updateChapterCard(_ card: UUID, ref: ChapterRef) {
        guard isBoard, let pv = boardPV else { return }
        let id = pv.page.id
        var images = model.images(of: id)
        guard let i = images.firstIndex(where: { $0.id == card }), let link = images[i].link,
              let meta = Store.libraryCache.notebooks.first(where: { $0.id == link }) else { return }
        images[i].chapter = ref
        images[i].previewPage = nil
        if imageEditor != nil { endImageSelection() }
        model.setImages(images, pageID: id)
        pv.syncImages(images)
        Task { @MainActor [weak self] in await self?.redrawCard(card, meta: meta) }
    }

    /// 重畫一張卡片的封面（v12.17.69：背景畫好再換上去）；畫的時候又翻頁、改名、刪掉了就不要這張
    private func redrawCard(_ card: UUID, meta: NotebookMeta) async {
        guard let id = boardPV?.page.id, let box = model.images(of: id).first(where: { $0.id == card }) else { return }
        if box.isTag {
            redrawTag(card, meta: meta)
            return
        }
        let title = box.chapter.map { Chapters.caption(meta, $0) } ?? meta.title
        guard let image = await CardCover.make(for: meta, caption: box.caption ?? title, previewPage: box.previewPage, chapter: box.chapter),
              let pv = boardPV, pv.page.id == id, let now = model.images(of: id).first(where: { $0.id == card }),
              now.previewPage == box.previewPage, now.caption == box.caption, now.chapter == box.chapter, now.file == box.file else { return }
        Store.overwriteImage(image, file: now.file, pageID: id)
        pv.imageViews[card]?.image = image
        cardCoversDrawn += 1
    }
    private(set) var cardCoversDrawn = 0                 // 重畫了幾張（場景用）

    /// 打開白板之後：每張卡片的封面重畫一次（筆記本在別的地方改過、或卡片是舊版做的沒有左上角的按鈕）。
    /// 一張一張慢慢做，不要卡住畫面
    func refreshCardCovers() {
        guard isBoard, let pv = boardPV else { return }
        mendPackLabels()
        if model.images(of: pv.page.id).contains(where: { $0.pack != nil }) || PackPicture.behind[model.meta.id] == true { PackPicture.keep(model.meta.id) }
        // 之前被縮成小圖的卡片（v12.12.2 以前按到「縮成小圖」）：放回原本的大小（v12.12.4）
        var images = model.images(of: pv.page.id)
        var restored = 0
        for i in images.indices where images[i].link != nil && images[i].isMini {
            images[i].mini = nil
            restored += 1
        }
        if restored > 0 {
            model.setImages(images, pageID: pv.page.id)
            pv.syncImages(images)
            showMessage("rectangle.portrait.on.rectangle.portrait", "有 \(restored) 張被縮成小圖的卡片，已經放回原本的大小")
        }
        // v12.17.69：一張一張在背景畫；上次畫好之後那一本沒再改過的不用畫（以前每次打開白板全部重畫，都在主執行緒）
        let board = pv.page.id
        let cards = model.images(of: board).filter { $0.link != nil }
        guard !cards.isEmpty else { return }
        let dir = Store.imagesDir(board)
        let revisionKey = "cardCoverRevision." + board.uuidString
        let sameLook = UserDefaults.standard.integer(forKey: revisionKey) == CardCover.revision
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            for card in cards {
                guard let self = self, self.window != nil else { return }        // 白板關掉了：剩下的下次再說
                guard let link = card.link,
                      let meta = Store.libraryCache.notebooks.first(where: { $0.id == link && $0.deletedAt == nil }) else { continue }
                if card.isTag {                                                 // 只有名稱：在別的地方改過名才重畫
                    if !sameLook || card.caption != meta.title { self.redrawTag(card.id, meta: meta) }
                    continue
                }
                if sameLook {
                    let url = dir.appendingPathComponent(card.file)
                    let drawn = await Task.detached(priority: .utility) {
                        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
                    }.value
                    if let drawn = drawn, drawn >= meta.modified { continue }
                }
                await self.redrawCard(card.id, meta: meta)
            }
            UserDefaults.standard.set(CardCover.revision, forKey: revisionKey)
        }
    }

    /// 選取中的卡片上的按鈕（ImageEditorView 呼叫）：0 開浮動視窗、1 在卡片上預覽／回到封面、2 上一頁、3 下一頁
    func cardButton(_ index: Int, box: ImageBox) {
        guard isBoard, let link = box.link, let pv = boardPV else { return }
        if index == 0 {
            endImageSelection()
            model.openCard(link, chapter: box.chapter, card: box.id)
            return
        }
        guard let meta = Store.libraryCache.notebooks.first(where: { $0.id == link && $0.deletedAt == nil }) else {
            showMessage("questionmark.folder", "找不到這本筆記本（可能被刪掉了）")
            return
        }
        var changed = box
        switch index {
        case 1: changed.previewPage = box.previewPage == nil ? CardCover.lastPageIndex(CardCover.data(meta, box.chapter)) : nil
        case 2: changed.previewPage = max((box.previewPage ?? 0) - 1, 0)
        default: changed.previewPage = min((box.previewPage ?? 0) + 1, max(CardCover.pageCount(meta, chapter: box.chapter) - 1, 0))
        }
        guard changed != box else { return }
        let id = pv.page.id
        var images = model.images(of: id)
        guard let i = images.firstIndex(where: { $0.id == box.id }) else { return }
        images[i] = changed
        model.setImages(images, pageID: id)
        pv.syncImages(images)
        imageEditor?.update(changed)
        imageSnapshot = (id, images)                     // 預覽、翻頁不算一步復原
        Task { @MainActor [weak self] in await self?.redrawCard(changed.id, meta: meta) }
    }

    var isSelectingImage: Bool { imageEditor != nil }

    /// 工具列的「打開」：選取中的 HTML 卡片
    func openSelectedHTMLCard() {
        guard let box = imageEditor?.box, let pageID = imageEditor?.pageView?.page.id else { return }
        endImageSelection()
        openHTMLCard(box, pageID: pageID)
    }

    /// 改 HTML 卡片的名稱（v12.17.81）
    func renameHTMLCard() {
        guard let box = imageEditor?.box else { return }
        TextPrompt.show(title: "卡片的名稱", initial: HTMLCard.name(box)) { [weak self] text in
            self?.changeHTMLStrip(box.id, caption: text, strip: nil)
        }
    }

    /// 選取中的 HTML 卡片換名稱、換顏色：名片重畫（跟這次選取的其他改動合成一步復原）
    func changeHTMLStrip(_ id: UUID, caption: String?, strip: Int?) {
        guard let editor = imageEditor, editor.box.id == id, let pageID = editor.pageView?.page.id,
              let image = Store.loadImage(editor.box.file, pageID: pageID) else { return }
        var box = editor.box
        if let c = caption { box.caption = c }
        let fresh = box.strip == nil
        box.strip = strip ?? box.strip ?? HTMLCard.defaultStrip
        let made = HTMLCard.dress(fresh ? image : HTMLCard.bare(image), title: HTMLCard.name(box), strip: box.strip ?? 0)
        guard let file = Store.saveImage(made, pageID: pageID) else { return }
        box.file = file
        box.height = box.width * made.size.height / max(made.size.width, 1)
        editor.update(box)
        imageEdited(box, commit: true)
    }

    /// 選取中的卡片：改卡片下面顯示的名稱（不會改到筆記本的檔名）
    func editCardCaption() {
        if let box = imageEditor?.box, box.pack != nil {          // 收起來的小標籤（v12.19.0）
            TextPrompt.show(title: "改名稱", initial: box.caption ?? "") { [weak self] text in self?.renamePack(box.id, to: text) }
            return
        }
        guard let box = imageEditor?.box, let link = box.link,
              let meta = Store.libraryCache.notebooks.first(where: { $0.id == link }) else { return }
        if box.isTag {
            TextPrompt.show(title: "子白板的名稱", initial: meta.title) { [weak self] text in self?.renameTag(meta, to: text) }
            return
        }
        TextPrompt.show(title: "卡片下面的名稱（不會改到筆記本的檔名）", initial: box.caption ?? meta.title) { [weak self] text in
            self?.updateCards(for: meta, caption: text, only: box.id)
        }
    }

    /// 自動測試：選取連到這一本的卡片（看選取後左上角的按鈕）
    /// 場景 flagcard（v12.17.38）：旗子清單／開關／拖曳；書本卡片剪下、貼上
    func selfTestFlagCard(_ meta: NotebookMeta, _ done: @escaping (String) -> Void) {
        var out: [String] = []
        print("flagcard 開始")
        model.placeMarks = []
        addPlaceMark(at: CGPoint(x: bounds.midX - 250, y: bounds.midY - 200))
        addPlaceMark(at: CGPoint(x: bounds.midX - 50, y: bounds.midY - 200))
        refreshPlaceFlags()
        out.append("插兩個旗子：畫面上 \(placeFlags.count) 個（應該 2）")
        print("flagcard 步驟 1")
        if let first = model.placeMarks.first, let flag = placeFlags[first.id], let rv = flag.superview {
            let y0 = first.y
            moveFlag(first.id, to: CGPoint(x: flag.center.x, y: flag.center.y + 150), in: rv)
            let y1 = model.placeMarks.first(where: { $0.id == first.id })?.y ?? y0
            out.append(String(format: "拖第一個往下 150 點：頁面上移了 %.0f（應該 %.0f）", y1 - y0, 150 / max(scale, 0.0001)))
        }
        // 旗子的名稱（v12.19.0）：附近最大的字；遠的大標題、數學式、捷徑不算；字改了跟著改
        if let pv = boardPV, let here = place(at: CGPoint(x: bounds.midX, y: bounds.midY)), let hx = here.x {
            let old = model.texts(of: pv.page.id)
            func text(_ words: String, _ dx: CGFloat, _ dy: CGFloat, _ size: CGFloat) -> TextBox {
                var t = TextBox()
                t.text = words
                t.fontSize = size
                t.x = hx + dx
                t.y = here.y + dy
                t.width = 260
                t.rgba = [1, 1, 1, 1]
                return t
            }
            var link = text("很大的捷徑", -40, 0, 60)
            link.url = "https://example.com"
            var title = text("## $\\nabla^2 u=0$ **分離變數法**的條件", -220, -160, 22)
            title.markdown = true
            func put(_ list: [TextBox]) { model.setTexts(old + list, pageID: pv.page.id); pv.syncTexts(old + list) }
            put([text("旁邊的小字", 10, 10, 16), title, link, text("遠遠的大標題", 9000, 0, 90)])
            let mark = PlaceMark(page: pv.page.id, x: hx, y: here.y, zoom: zoom, auto: false)
            func name(_ m: PlaceMark) -> String? { placeTitles([m])[m.id] }
            let a = name(mark) ?? "沒有"
            title.text = "改過的標題"
            put([text("旁邊的小字", 10, 10, 16), title])
            let b = name(mark) ?? "沒有"
            put([])
            let c = name(PlaceMark(page: pv.page.id, x: hx + 9000, y: here.y, zoom: zoom, auto: false))
            let start = CFAbsoluteTimeGetCurrent()
            _ = placeTitles((0 ..< 30).map { _ in PlaceMark(page: pv.page.id, x: hx, y: here.y, zoom: zoom, auto: false) })
            out.append("旗子的名稱：「\(a)」（應該「分離變數法的條件」）；字改了：「\(b)」（應該「改過的標題」）；附近沒有字：\(c ?? "沒有")（應該沒有）；\(a == "分離變數法的條件" && b == "改過的標題" && c == nil ? "對" : "不對")")
            print("　　算 30 個 \(Int((CFAbsoluteTimeGetCurrent() - start) * 1000)) 毫秒")
            put([title, text("第二個", 60, 120, 18)])
            let near = PlaceMark(page: pv.page.id, x: hx - 150, y: here.y - 150, zoom: zoom, auto: false), low = PlaceMark(page: pv.page.id, x: hx + 60, y: here.y + 130, zoom: zoom, auto: false)
            let two = placeTitles([low, near])
            out.append("兩面旗子很近：「\(two[near.id] ?? "沒有")」「\(two[low.id] ?? "沒有")」（應該「改過的標題」「第二個」）；\(two[near.id] == "改過的標題" && two[low.id] == "第二個" ? "對" : "不對")")
        }
        setPlaceFlagsShown(false)
        let hidden = placeFlags.count
        setPlaceFlagsShown(true)
        out.append("不顯示：\(hidden) 個（應該 0）；再顯示：\(placeFlags.count) 個（應該 2）")
        print("flagcard 步驟 2")
        // a b a b 來回跳：旗子不會越來越多
        let flagsBefore = model.placeMarks
        model.placeMarks = []
        if let here = currentPlace() {
            rememberPlace(before: nil)
            boardShow(center: CGPoint(x: (here.x ?? 0) + 3000, y: here.y + 2000), zoom: zoom)
            var counts: [Int] = []
            for _ in 0 ..< 4 {
                placeMarkTapped()
                counts.append(model.placeMarks.count)
            }
            out.append("A、B 來回跳 4 次，旗子數：" + counts.map(String.init).joined(separator: "、") + "（應該都是 1）")
            boardShow(center: CGPoint(x: here.x ?? 0, y: here.y), zoom: zoom)
        }
        model.placeMarks = flagsBefore
        // 拉長的方塊（v12.17.40）：白板上拖成 1100 點寬，不再被 700 點卡住
        if let pv = boardPV, let here = currentPlace() {
            var wide = TextBox()
            wide.text = "白板上拉得很長的方塊（1100 點）"
            wide.fontSize = 20
            wide.x = (here.x ?? 0) - 550
            wide.y = here.y + 250
            wide.fixedWidth = 1100
            wide.rgba = [1, 1, 1, 1]
            model.setTexts(model.texts(of: pv.page.id) + [wide], pageID: pv.page.id)
            pv.syncTexts(model.texts(of: pv.page.id))
            out.append(String(format: "拉長的方塊：寬 %.0f（應該 1100）", pv.textViews[wide.id]?.box.width ?? -1))
        }
        // 書本卡片
        placeCard(for: meta, at: CGPoint(x: bounds.midX + 200, y: bounds.midY + 100))
        guard let pv = boardPV, let card = model.images(of: pv.page.id).first(where: { $0.link == meta.id }) else {
            done(out.joined(separator: "\n") + "\n沒有放上卡片"); return
        }
        selectImage(card, on: pv)
        copyImage(cut: true)
        let afterCut = model.images(of: pv.page.id).filter { $0.link == meta.id }.count
        pasteClipboard(at: CGPoint(x: bounds.midX - 150, y: bounds.midY + 200))
        let pasted = model.images(of: pv.page.id).filter { $0.link == meta.id }
        out.append("卡片剪下後：\(afterCut) 張（應該 0）；貼上後：\(pasted.count) 張（應該 1），還是卡片：\(pasted.first?.link == meta.id ? "是" : "否")")
        print("flagcard 步驟 3")
        done(out.joined(separator: "\n"))
    }

    func selfTestSelectCard(_ link: UUID, preview: Bool) {
        guard let pv = boardPV, let box = model.images(of: pv.page.id).first(where: { $0.link == link }) else { return }
        selectImage(box, on: pv)
        if preview { cardButton(1, box: box) }
    }

    /// 連到這一本的卡片：封面換成最新的。caption 有值：順便改卡片上的標題（only 有值：只改那一張）
    func updateCards(for meta: NotebookMeta, caption: String?, only: UUID? = nil) {
        guard isBoard, let pv = boardPV else { return }
        let id = pv.page.id
        var images = model.images(of: id)
        let mine = images.indices.filter { images[$0].link == meta.id }
        guard !mine.isEmpty else { return }
        if let caption = caption, images[mine[0]].isTag {             // 小標籤的名稱就是那張白板的名稱
            renameTag(meta, to: caption)
            return
        }
        if let caption = caption {
            for i in mine where only == nil || only == images[i].id { images[i].caption = caption }
            if imageEditor != nil { endImageSelection() }
            model.setImages(images, pageID: id)
            pv.syncImages(images)
        }
        let cards = mine.map { images[$0].id }
        Task { @MainActor [weak self] in
            for card in cards { await self?.redrawCard(card, meta: meta) }
        }
    }

    private func requestInsert(_ kind: InsertKind) {
        if kind == InsertKind.camera {
            guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
                showMessage("camera", "這台裝置沒有相機可以用")
                return
            }
            // 沒有在 App 設定裡加上相機的用途說明就打開相機，App 會直接被系統關掉：先檢查
            guard Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil else {
                showMessage("camera", "要先在 App 設定的「功能」加上「相機」")
                return
            }
        }
        model.insertRequest = kind
    }

    /// 選到的圖從哪裡來：相簿給的資料、「檔案」裡的檔、相機拍的
    enum PickedSource: Sendable {
        case data(Data)
        case file(URL)
        case image(UIImage)

        /// 讀成最長 2400 像素、轉正的圖（在背景叫）
        nonisolated func load() -> UIImage? {
            switch self {
            case .data(let data): return ImageDisplay.importable(data, maxSide: 2400)
            case .image(let image): return ImageDisplay.downscaled(image, maxSide: 2400)
            case .file(let url):
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else { return nil }
                return ImageDisplay.importable(data, maxSide: 2400)
            }
        }
    }

    /// 匯入選到的圖（一張或很多張；v12.10）：白板上排成格狀（一列最多 4 張），筆記本裡一張一張稍微錯開。
    /// v12.17.69：解開、縮小、存檔都在背景一張一張做，都好了再一次放上去（一樣是一步復原）。
    /// 以前都在主執行緒：一次選 40 張照片，畫面會停好幾秒
    func insertPicked(_ sources: [PickedSource], unreadable: Int = 0) {
        guard !sources.isEmpty else {
            showMessage("exclamationmark.triangle", "沒有讀到圖片")
            return
        }
        let one = sources.count + unreadable == 1
        let spot = insertLocation ?? (one && !isBoard ? nil : CGPoint(x: bounds.midX, y: bounds.midY))
        guard let pv = pasteTarget(spot) else { return }
        // 位置先換成頁面座標：背景在讀的時候捲走、縮放了，也會放在選的那個地方
        let pageID = pv.page.id
        let base = spot.map { pagePoint($0, on: pv) }
        let step = isBoard ? PaperRenderer.gridUnit * 12 : 36 / max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
        if sources.count > 3 { showMessage("photo.on.rectangle", "正在讀 \(sources.count) 張圖…") }
        Task { @MainActor [weak self] in
            var ready: [(file: String, size: CGSize)] = []
            for source in sources {
                let made = await Task.detached(priority: .userInitiated) { () -> (file: String, size: CGSize)? in
                    autoreleasepool {
                        guard let image = source.load(), let file = Store.saveImage(image, pageID: pageID) else { return nil }
                        return (file, image.size)
                    }
                }.value
                if let made = made { ready.append(made) }
            }
            guard let self = self, await self.stillOpen(), self.model.page(pageID) != nil else {
                Store.tell("剛剛選的圖沒有放進去", "圖還沒讀完就離開了那一本，請回去再選一次。", always: true)
                return
            }
            self.placePicked(ready, pageID: pageID, base: base, step: step, failed: sources.count - ready.count + unreadable)
        }
    }

    private func placePicked(_ ready: [(file: String, size: CGSize)], pageID: UUID, base: CGPoint?, step: CGFloat, failed: Int) {
        let columns = max(min(ready.count, 4), 1)
        for (i, item) in ready.enumerated() {
            var center = base
            if let b = base {
                // 白板：一張最大 10 × 10 格（v12.11.1），每張之間留 2 格
                center = isBoard ? CGPoint(x: b.x + (CGFloat(i % columns) - CGFloat(columns - 1) / 2) * step, y: b.y + CGFloat(i / columns) * step)
                                 : CGPoint(x: b.x + CGFloat(i) * step, y: b.y + CGFloat(i) * step)
            }
            placeImage(file: item.file, size: item.size, pageID: pageID, center: center)
        }
        if failed > 0 {
            showMessage("exclamationmark.triangle", ready.isEmpty ? "讀不出來（不是圖片，或檔案壞了）" : "放了 \(ready.count) 張，有 \(failed) 張讀不出來")
        } else if ready.count > 1 {
            showMessage("photo.on.rectangle", "已匯入 \(ready.count) 張")
        }
    }

    func copyToClipboard(_ strokes: [PKStroke], from page: NotePage? = nil, message: String = "已拷貝",
                         images: [ImageBox] = [], texts: [TextBox] = []) {
        Self.clipboard = strokes
        // 哪幾筆是誰的先記下來（v12.20.0）：貼上之後那幾筆才會跟著方塊、照片走
        let pv = page.flatMap { pageViews[$0.id] }
        let ties = Self.ties(strokes, texts: texts.map { ($0, pv?.linkEndRect($0.id) ?? Self.clipTextRect($0)) }, images: images)
        let images = images.map { b in var b = b; b.tie = ties[b.id]; return b }
        let texts = texts.map { t in var t = t; t.tie = ties[t.id]; return t }
        // 圖片：連圖檔一起記住（貼到別本筆記本時要另存一份）
        Self.clipImages = []
        if let page = page {
            for box in images {
                if let image = Store.loadImage(box.file, pageID: page.id) { Self.clipImages.append((box: box, image: image)) }
            }
        }
        Self.clipPage = page?.id
        Self.clipTexts = texts
        let ends = Set(images.map(\.id)).union(texts.map(\.id))
        Self.clipLinks = page.map { model.links(of: $0.id).filter { ends.contains($0.from) && ends.contains($0.to) } } ?? []
        Self.textClipboard = nil
        Self.imageClipboard = nil
        // v12.17.18（使用者：要能拷貝純文字貼給 Claude）：套索選到的文字方塊也放一份純文字（由上而下、由左而右，空一行隔開）
        let words = texts.sorted { abs($0.y - $1.y) > 8 ? $0.y < $1.y : $0.x < $1.x }.map(\.text) + images.compactMap(\.pack?.words).filter { !$0.isEmpty }
        if !words.isEmpty { UIPasteboard.general.string = words.joined(separator: "\n\n") }
        Self.ownPasteboardChange = UIPasteboard.general.changeCount
        Self.clipboardScale = page.map { pageScaleFactor($0.spec) } ?? 1
        model.canPaste = Self.hasClipboard
        showMessage(message == "已剪下" ? "scissors" : "doc.on.doc", message)
    }

    /// 貼上。viewPoint 有值：貼在那個位置（長按的地方）；沒有：貼在目前這一頁，往右下錯開一點
    func pasteClipboard(at viewPoint: CGPoint? = nil) {
        if readOnly { return }
        var viewPoint = viewPoint
        if viewPoint == nil, isBoard { viewPoint = CGPoint(x: bounds.midX, y: bounds.midY) }   // 白板：沒指定位置就貼在畫面中間
        // 系統剪貼簿比 App 裡拷貝的還新（例如剛從 Mac、iPad 截圖）：貼那張圖
        let board = UIPasteboard.general
        if board.changeCount != Self.ownPasteboardChange, board.hasImages, let image = board.image {
            pasteImage(image, at: viewPoint)
            return
        }
        if Self.clipboard.isEmpty, Self.textClipboard == nil, let image = Self.imageClipboard {
            pasteImage(image, at: viewPoint)
            return
        }
        if Self.clipboard.isEmpty, Self.textClipboard == nil, Self.clipImages.isEmpty, Self.clipTexts.isEmpty,
           board.changeCount != Self.ownPasteboardChange, board.hasStrings,
           let source = board.string.flatMap({ HTMLCard.source(from: $0) }) {      // HTML 卡片（v12.17.66）
            placeHTMLCard(source, at: viewPoint)
            return
        }
        if Self.clipboard.isEmpty, Self.textClipboard == nil, Self.clipImages.isEmpty, Self.clipTexts.isEmpty,
           board.changeCount != Self.ownPasteboardChange, board.hasStrings, let whole = board.string,
           pasteMixed(whole, at: viewPoint ?? CGPoint(x: bounds.midX, y: bounds.midY)) { return }
        if Self.clipboard.isEmpty, let text = Self.textClipboard {
            pasteText(text, at: viewPoint)
            return
        }
        guard !Self.clipboard.isEmpty || !Self.clipImages.isEmpty || !Self.clipTexts.isEmpty else { return }
        if !isBoard, Self.clipboard.isEmpty, Self.clipTexts.isEmpty, Self.clipImages.allSatisfy({ $0.box.link != nil || $0.box.pack != nil }) {
            showMessage("rectangle.on.rectangle.slash", Self.clipImages.contains { $0.box.pack != nil } ? "收起來的東西只能貼在白板上" : "書本卡片只能貼在白板上")
            return
        }
        var target: NotePageView?
        var anchor: CGPoint?
        if let vp = viewPoint,
           let pv = pageViews.values.first(where: { $0.bounds.contains($0.convert(vp, from: self)) }) {
            let local = pv.convert(vp, from: self)
            let s = pv.bounds.width / max(pv.page.spec.width, 1)
            target = pv
            anchor = CGPoint(x: local.x / s, y: local.y / s)
        } else {
            let rows = model.notebook.rows
            if rows.indices.contains(focusRow), let rv = rowViews[rows[focusRow].id],
               rv.pages.indices.contains(rv.currentIndex) {
                target = pageViews[rv.pages[rv.currentIndex].id]
            }
        }
        guard let pv = target else { return }
        var box = CGRect.null
        for stroke in Self.clipboard { box = box.union(stroke.renderBounds) }
        for item in Self.clipImages { box = box.union(SelectionEditorView.imageBounds(of: item.box)) }
        for t in Self.clipTexts { box = box.union(Self.clipTextRect(t)) }
        guard !box.isNull else { return }
        // 從大頁面（iEM）貼到小頁面（A4）：等比例縮放，看起來一樣大
        let dstScale = pageScaleFactor(pv.page.spec)
        let f = dstScale / max(Self.clipboardScale, 0.0001)
        let resize = CGAffineTransform(translationX: -box.midX, y: -box.midY)
            .concatenating(CGAffineTransform(scaleX: f, y: f))
            .concatenating(CGAffineTransform(translationX: box.midX, y: box.midY))
        let offset = anchor.map { CGAffineTransform(translationX: $0.x - box.midX, y: $0.y - box.midY) }
            ?? CGAffineTransform(translationX: 20, y: 20)
        let copies = Self.clipboard.map { stroke in
            stroke.moved(by: resize.concatenating(offset)).reseeded      // 跟原本那一份分得開（v12.20.0）
        }
        let move = resize.concatenating(offset)
        // 圖片、文字方塊（v12.9.2）：位置跟筆跡一樣搬，大小跟著換算；圖檔在這一頁另存一份
        var newImages: [ImageBox] = []
        var keptImages: [(box: ImageBox, image: UIImage)] = []
        var regroup: [UUID: UUID] = [:]                       // 一組貼上去是新的一組（不會跟原本那組連在一起）
        var fresh: [UUID: UUID] = [:]                         // 原本的編號 → 新的（連線要接到貼上的這一份）
        for item in Self.clipImages {
            if item.box.link != nil || item.box.pack != nil, !isBoard { continue }          // 書本卡片只放白板（v12.17.38）
            guard let file = Store.saveImage(item.image, pageID: pv.page.id) else { continue }
            var b = item.box
            let c = CGPoint(x: b.x + b.width / 2, y: b.y + b.height / 2).applying(move)
            b.id = UUID()
            b.tie = Self.retied(b.tie, from: Self.clipboard, to: copies)
            fresh[item.box.id] = b.id
            b.file = file
            Self.copyPackFiles(b, from: Self.clipPage, to: pv.page.id)
            if let g = b.groupID {
                if regroup[g] == nil { regroup[g] = UUID() }
                b.groupID = regroup[g]
            }
            b.width *= f
            b.height *= f
            b.x = c.x - b.width / 2
            b.y = c.y - b.height / 2
            newImages.append(b)
            var kept = item
            kept.box = b
            keptImages.append(kept)
        }
        var newTexts: [TextBox] = []
        for t in Self.clipTexts {
            var b = t
            let p = CGPoint(x: b.x, y: b.y).applying(move)
            b.id = UUID()
            b.tie = Self.retied(b.tie, from: Self.clipboard, to: copies)
            fresh[t.id] = b.id
            b.x = p.x
            b.y = p.y
            b.fontSize *= f
            b.width *= f
            if let w = b.fixedWidth { b.fixedWidth = w * f }
            newTexts.append(b)
        }
        let newLinks = Self.clipLinks.compactMap { $0.between(fresh) }
        let pageID = pv.page.id
        if !newImages.isEmpty || !newTexts.isEmpty {
            // 文字、圖片、筆跡三樣合成一步復原
            history.beginUndoGrouping()
            if !newImages.isEmpty { setImagesRecorded(model.images(of: pageID) + newImages, pageID: pageID) }
            if !newTexts.isEmpty { setTextsRecorded(model.texts(of: pageID) + newTexts, pageID: pageID) }
            if !newLinks.isEmpty { setLinksRecorded(model.links(of: pageID) + newLinks, pageID: pageID) }
        }
        let updated = pv.canvas.drawing.addingStrokes(copies)
        let first = copies.isEmpty ? 0 : updated.strokes.count - copies.count
        if !copies.isEmpty { ShapeSnapper.setDrawing(updated, on: pv.canvas) }
        if !newImages.isEmpty || !newTexts.isEmpty { history.endUndoGrouping() }
        if anchor == nil {                                  // 從選單連續貼上會一直往右下錯開
            Self.clipboard = copies
            Self.clipImages = keptImages
            Self.clipPage = pv.page.id
            Self.clipTexts = newTexts
            Self.clipLinks = newLinks
            Self.clipboardScale = dstScale
        }
        let picked = newTexts.map { SelectionEditorView.PickedText(box: $0, rect: Self.clipTextRect($0)) }
        showSelection(on: pv, indices: Array(first..<(first + copies.count)), images: newImages, texts: picked)
        refocus()
    }

    /// 文字方塊大概佔的範圍（頁面座標；貼上時算外框用）
    static func clipTextRect(_ t: TextBox) -> CGRect {
        let lines = CGFloat(max(t.text.components(separatedBy: "\n").count, 1))
        return CGRect(x: t.x, y: t.y, width: (t.fixedWidth ?? t.width) + TextBoxView.insetX * 2,
                      height: t.fontSize * 1.4 * lines + 8)
    }

    // 長按空白處跳出的「貼上」
    private lazy var pasteButton: UIButton = {
        let button = UIButton(type: .system)
        button.setTitle(" 貼上", for: .normal)
        button.setImage(UIImage(systemName: "doc.on.clipboard"), for: .normal)
        button.tintColor = .white
        button.backgroundColor = UIColor(white: 0.16, alpha: 0.96)
        button.layer.cornerRadius = 20
        button.isHidden = true
        button.addTarget(self, action: #selector(pasteButtonTapped), for: .touchUpInside)
        return button
    }()
    private var pasteLocation: CGPoint?

    private func showPasteButton(at p: CGPoint) {
        pasteLocation = p
        let size = CGSize(width: 104, height: 40)
        let x = min(max(p.x - size.width / 2, 8), bounds.width - size.width - 8)
        let y = max(p.y - 70, 8)
        pasteButton.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        pasteButton.isHidden = false
        bringSubviewToFront(pasteButton)
    }

    private func hidePasteButton() {
        pasteButton.isHidden = true
        pasteLocation = nil
    }

    @objc private func pasteButtonTapped() {
        let location = pasteLocation
        hidePasteButton()
        pasteClipboard(at: location)
    }

    @objc func dismissShapeEditor() {
        shapeEditor?.removeFromSuperview()
        shapeEditor = nil
        endImageSelection()
    }

    // MARK: 圖片

    private(set) weak var imageEditor: ImageEditorView?
    // 筆跡是誰的（v12.20.0；InkTieView.swift）
    var inkMarkCache: (page: UUID, moves: Int, marks: [InkMark])?
    var inkChoice = InkChoice()
    var inkChoiceTask: Task<Void, Never>?
    /// 正在拖的東西：跟著走的筆跡、留下來幾筆
    var inkCarried: (pageID: UUID, ids: [UUID], keys: [UUID: [Int64]], took: Int, left: Int)?
    /// 選取的文字方塊本來佔的地方（打字變長、拉寬之後，旁邊的筆跡不算它的）
    var tieArea: (id: UUID, area: CGRect, at: Double)?
    func refreshTextBarInk() { textBar.setInkChoice(inkChoice) }
    private var imageSnapshot: (pageID: UUID, images: [ImageBox])?    // 選取前的樣子（結束時合成一步復原）

    /// 點到哪一張圖片（上層的先）
    /// 這裡有沒有小標籤（子白板的、收起來的；上面蓋著方塊的不算）
    func labelHit(at p: CGPoint) -> ImageBox? {
        guard isBoard, let hit = imageHit(at: p), hit.1.isLabel, textBox(at: p) == nil else { return nil }
        return hit.1
    }

    private func imageHit(at p: CGPoint) -> (NotePageView, ImageBox)? {
        var below: (NotePageView, ImageBox)?
        for pv in pageViews.values {
            for box in model.images(of: pv.page.id).reversed() {
                guard let view = pv.imageViews[box.id], !pv.isParked(box.id) else { continue }
                if view.bounds.contains(view.convert(p, from: self)) {
                    if box.above { return (pv, box) }
                    if below == nil { below = (pv, box) }
                }
            }
        }
        return below
    }

    func selectImage(_ box: ImageBox, on pv: NotePageView) {
        shapeEditor?.removeFromSuperview()
        shapeEditor = nil
        endImageSelection()
        if imageSnapshot == nil || imageSnapshot?.pageID != pv.page.id {
            imageSnapshot = (pv.page.id, model.images(of: pv.page.id))
        }
        let editor = ImageEditorView(box: box, pageView: pv, host: self)
        pv.addSubview(editor)
        imageEditor = editor
        refreshGroupOutline(box)
        if box.file != ImageBox.groupProxyFile { refreshInkChoice() }
        // 拖到別頁時圖片不會被蓋住（v12.16.2）：這一頁放到這一列最上層，這一列放到所有列最上層
        if !isBoard, let rv = pv.superview {
            rv.bringSubviewToFront(pv)
            rv.superview?.bringSubviewToFront(rv)
        }
    }

    /// 整組選取中（v12.17.23）：哪一組、每一張開始的樣子、代表框開始的樣子
    var proxyGroup: (gid: UUID, start: [ImageBox], startBox: ImageBox)?

    /// 選整組：選取框框住整組（最外面的點），拖、等比例縮放整組一起
    func selectImageGroup(_ gid: UUID, on pv: NotePageView) {
        let members = model.images(of: pv.page.id).filter { $0.groupID == gid }
        guard let first = members.first else { return }
        guard members.count > 1 else { selectImage(first, on: pv); return }
        var union = CGRect.null
        for m in members { union = union.union(CGRect(x: m.x, y: m.y, width: m.width, height: m.height)) }
        var proxy = ImageBox(file: ImageBox.groupProxyFile)
        proxy.x = union.minX
        proxy.y = union.minY
        proxy.width = union.width
        proxy.height = union.height
        selectImage(proxy, on: pv)
        proxyGroup = (gid, members, proxy)
        refreshInkChoice()
    }

    /// 整組選取中點一下：改選點到的那一張（p：頁面座標）
    func selectGroupMember(at p: CGPoint) {
        guard let g = proxyGroup, let pv = imageEditor?.pageView,
              let hit = model.images(of: pv.page.id).last(where: { $0.groupID == g.gid && CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height).contains(p) })
        else { return }
        DispatchQueue.main.async { [weak self] in self?.selectImage(hit, on: pv) }   // 等這個選取框的手勢結束再換
    }

    /// 整組：拆開（每一張都不再成組）
    func ungroupWholeGroup() {
        guard let g = proxyGroup, let pv = imageEditor?.pageView else { return }
        var images = model.images(of: pv.page.id)
        for i in images.indices where images[i].groupID == g.gid { images[i].groupID = nil }
        model.setImages(images, pageID: pv.page.id)
        pv.syncImages(images)
        endImageSelection()
        showMessage("rectangle.badge.minus", "拆開了，每一張可以各自移動")
    }

    /// 整組（v12.17.27，使用者：選整組時也要有拷貝、貼上那些）
    private func groupMembers() -> (pv: NotePageView, images: [ImageBox], members: [ImageBox])? {
        guard let g = proxyGroup, let pv = imageEditor?.pageView else { return nil }
        let images = model.images(of: pv.page.id)
        let members = images.filter { $0.groupID == g.gid }
        return members.isEmpty ? nil : (pv, images, members)
    }

    /// 整組拼成一張圖（放進系統剪貼簿，可以貼到別的 App、貼給 Claude）
    private func groupPicture(_ members: [ImageBox], pageID: UUID) -> UIImage? {
        let union = members.reduce(CGRect.null) { $0.union(CGRect(x: $1.x, y: $1.y, width: $1.width, height: $1.height)) }
        guard union.width > 0, union.height > 0 else { return nil }
        // 照最清楚那張的解析度，最長邊不超過 4096
        let density = members.compactMap { m -> CGFloat? in
            guard let img = Store.loadImage(m.file, pageID: pageID) else { return nil }
            return img.size.width * img.scale / max(m.width, 1)
        }.max() ?? 2
        let k = min(density, 4096 / max(union.width, union.height))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: union.width * k, height: union.height * k), format: format).image { _ in
            for m in members {
                guard let img = Store.loadImage(m.file, pageID: pageID) else { continue }
                img.draw(in: CGRect(x: (m.x - union.minX) * k, y: (m.y - union.minY) * k, width: m.width * k, height: m.height * k))
            }
        }
    }

    /// 整組拷貝／剪下：App 裡貼上是一樣的一組；系統剪貼簿放拼好的一張圖
    func copyWholeGroup(cut: Bool) {
        guard let (pv, _, members) = groupMembers() else { return }
        copyToClipboard([], from: pv.page, message: cut ? "已剪下" : "已拷貝", images: members)
        if let pic = groupPicture(members, pageID: pv.page.id) {
            UIPasteboard.general.image = pic
            Self.ownPasteboardChange = UIPasteboard.general.changeCount
        }
        if cut { deleteWholeGroup() } else { endImageSelection() }
    }

    /// 整組複製一份（往右下錯開，變成新的一組，選起來）
    func duplicateWholeGroup() {
        guard let (pv, images, members) = groupMembers() else { return }
        let newGroup = UUID()
        var all = images
        for m in members {
            var c = m
            c.id = UUID()
            c.groupID = newGroup
            c.tie = .now()
            c.x += 20
            c.y += 20
            all.append(c)
        }
        model.setImages(all, pageID: pv.page.id)
        pv.syncImages(all)
        endImageSelection()
        selectImageGroup(newGroup, on: pv)
    }

    /// 整組放到筆跡上面／下面
    func toggleWholeGroupLayer() {
        guard let (pv, images, members) = groupMembers() else { return }
        let above = !members.allSatisfy { $0.above }
        var all = images
        for i in all.indices where members.contains(where: { $0.id == all[i].id }) { all[i].above = above }
        model.setImages(all, pageID: pv.page.id)
        pv.syncImages(all)
        showMessage(above ? "square.3.layers.3d.top.filled" : "square.3.layers.3d.bottom.filled", above ? "整組放到筆跡上面" : "整組放到筆跡下面")
    }

    /// 整組縮成一張小圖（v12.17.85，使用者：一組照片的不能縮小嗎）：每一張排成小圖裡的一塊，點一下彈出整組的大圖
    func miniWholeGroup() {
        guard let (pv, images, members) = groupMembers() else { return }
        guard !members.contains(where: { $0.link != nil || $0.pack != nil }) else {      // 筆記本卡片縮成小圖，打開白板時會自己放回來，整組就散了
            showMessage("exclamationmark.circle", "這一組裡有筆記本卡片，先把卡片拆開才能縮成小圖")
            return
        }
        inkOnImageCancel()
        let ties = settled(texts: [], images: members, on: pv.page.id)
        var all = images
        for i in all.indices where members.contains(where: { $0.id == all[i].id }) {
            all[i].tie = ties[all[i].id]
            all[i].mini = true
            all[i].miniPart = ImageBox.MiniPart(rect: .zero, mark: false)      // 真的位置由 fitGroupMinis 算
        }
        model.setImages(all, pageID: pv.page.id)
        pv.syncImages(all)
        endImageSelection()
        showMessage("arrow.down.right.and.arrow.up.left", "整組縮成一張小圖了：點一下看大圖，長按可以搬")
    }

    /// 這張小圖一起的有哪幾張：整組縮的就是整組，不然只有自己
    private func miniMembers(_ box: ImageBox, pageID: UUID) -> [ImageBox] {
        guard box.miniPart != nil, let gid = box.groupID else { return [box] }
        return model.images(of: pageID).filter { $0.groupID == gid && $0.miniPart != nil }
    }

    /// 選取小圖（整組縮的就是整組）：用套索那種框，可以拖、刪、拷貝
    private func selectMini(_ box: ImageBox, on pv: NotePageView) {
        endTextSelection()
        endImageSelection()
        showSelection(on: pv, indices: [], images: miniMembers(box, pageID: pv.page.id))
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// 整組：刪掉（可以按上一步復原）
    func deleteWholeGroup() {
        guard let g = proxyGroup, let pv = imageEditor?.pageView else { return }
        inkOnImageCancel()
        var images = model.images(of: pv.page.id)
        removeInk(of: images.filter { $0.groupID == g.gid && $0.holdsInk }, on: pv)      // 整組上的筆跡一起刪（先寫好的留著；v12.20.0）
        images.removeAll { $0.groupID == g.gid }
        model.setImages(images, pageID: pv.page.id)
        pv.syncImages(images)
        endImageSelection()
    }

    /// 圖片被拖動、縮放、旋轉：commit = 放開手（寫進資料）
    func imageEdited(_ box: ImageBox, commit: Bool) {
        guard let pv = imageEditor?.pageView else { return }
        if box.file == ImageBox.groupProxyFile {
            // 整組：照代表框從開始到現在的位移、倍數，每一張跟著
            guard let g = proxyGroup, g.startBox.width > 0.001 else { return }
            let k = box.width / g.startBox.width
            let moved = g.start.map { m0 -> ImageBox in
                var m = m0
                m.x = box.x + (m0.x - g.startBox.x) * k
                m.y = box.y + (m0.y - g.startBox.y) * k
                m.width = m0.width * k
                m.height = m0.height * k
                return m
            }
            if commit {
                var images = model.images(of: pv.page.id)
                for m in moved {
                    guard let i = images.firstIndex(where: { $0.id == m.id }) else { continue }
                    let tie = images[i].tie
                    images[i] = m
                    images[i].tie = tie
                }
                model.setImages(images, pageID: pv.page.id)
                pv.syncImages(images)
                proxyGroup = (g.gid, moved, box)
            } else {
                for m in moved { pv.layoutImage(m) }
            }
            return
        }
        if commit {
            var images = model.images(of: pv.page.id)
            if let i = images.firstIndex(where: { $0.id == box.id }) {
                let tie = images[i].tie                           // 筆跡是誰的，以資料裡的為準（v12.20.0）
                images[i] = box
                images[i].tie = tie
            }
            model.setImages(images, pageID: pv.page.id)
            pv.syncImages(images)
        } else {
            pv.layoutImage(box)
        }
    }

    // MARK: 拖圖片的吸附、對齊（v12.17.12；計算在 ImageSnap.swift）

    private let snapLayer: CAShapeLayer = {
        let l = CAShapeLayer()
        l.strokeColor = UIColor.systemBlue.cgColor
        l.fillColor = UIColor.systemBlue.withAlphaComponent(0.12).cgColor
        l.lineWidth = 2
        l.zPosition = 50
        return l
    }()
    private let guideLayer: CAShapeLayer = {
        let l = CAShapeLayer()
        l.strokeColor = UIColor.systemPink.cgColor
        l.fillColor = nil
        l.lineWidth = 1
        l.zPosition = 50
        return l
    }()
    private var pendingSnap: CGRect?
    private var pendingSnapTarget: UUID?
    private var groupStart: [UUID: ImageBox] = [:]          // 拖、縮放一組時：其他張開始時的樣子
    private let groupOutline: CAShapeLayer = {
        let l = CAShapeLayer()
        l.strokeColor = UIColor.systemTeal.cgColor
        l.fillColor = nil
        l.lineWidth = 1.5
        l.lineDashPattern = [5, 4]
        l.zPosition = 49
        return l
    }()

    /// 頁面座標 → 這個畫面
    private func screenRect(_ r: CGRect, in pv: NotePageView) -> CGRect {
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        return pv.convert(CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s), to: self)
    }

    private func screenPoint(_ p: CGPoint, in pv: NotePageView) -> CGPoint {
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        return pv.convert(CGPoint(x: p.x * s, y: p.y * s), to: self)
    }

    /// 螢幕上 1 點＝頁面上幾點
    func pagePerScreenPoint(_ pv: NotePageView) -> CGFloat {
        let a = screenPoint(.zero, in: pv)
        let b = screenPoint(CGPoint(x: 100, y: 0), in: pv)
        return 100 / max(hypot(b.x - a.x, b.y - a.y), 0.0001)
    }

    /// 拖圖片中（每一格）：靠近別張的邊 → 藍色預覽框；不然做一般對齊（直接吸過去、畫細線）
    func imageSnapMove(_ box: inout ImageBox) {
        guard ImageSnap.enabled, box.file != ImageBox.groupProxyFile, let pv = imageEditor?.pageView, box.rotation == 0, !box.isMini else { clearImageSnap(); return }
        let k = pagePerScreenPoint(pv)
        let group = box.groupID
        let near = snapFrames(pv, except: box.id)                 // 只跟看得到的對齊（v12.20.0）
        let candidates = near.images.filter { group == nil || $0.groupID != group }
        let others = candidates.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
        let m = CGRect(x: box.x, y: box.y, width: box.width, height: box.height)
        // 拖的是一組（還有別張跟著動）：只對齊，不接（接上會縮放，整組對不起來）
        // 小標籤也只對齊，不跟圖接在一起（v12.19.0）
        let dragsGroup = !groupStart.isEmpty || box.isLabel
        let joinable = candidates.filter { !$0.isLabel }.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
        if !dragsGroup, let hit = ImageSnap.attach(m, others: joinable, threshold: 40 * k, gap: ImageSnap.gap * pageScaleFactor(pv.page.spec)) {
            pendingSnap = hit.rect
            pendingSnapTarget = candidates.first { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) == hit.target }?.id
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if snapLayer.superlayer == nil { layer.addSublayer(snapLayer) }
            snapLayer.path = UIBezierPath(roundedRect: screenRect(hit.rect, in: pv), cornerRadius: 3).cgPath
            snapLayer.lineDashPattern = [6, 4]
            guideLayer.path = nil
            CATransaction.commit()
            return
        }
        pendingSnap = nil
        // 一般對齊：圖片＋文字方塊（畫面上 8 點內）
        let a = ImageSnap.align(m, others: others + near.texts, threshold: 8 * k)
        box.x += a.dx
        box.y += a.dy
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        snapLayer.path = nil
        CATransaction.commit()
        drawGuides(a.lines, on: pv)
    }

    /// 放手：有藍框就變成那個位置大小（同寬或同高、等比例）；回傳 nil＝不用改
    func imageSnapEnd(_ box: ImageBox, ended: Bool) -> ImageBox? {
        if box.file == ImageBox.groupProxyFile { clearImageSnap(); return nil }
        let target = pendingSnap
        let targetID = pendingSnapTarget
        clearImageSnap()
        guard ended, let r = target else { return nil }
        var b = box
        b.x = r.minX
        b.y = r.minY
        b.width = r.width
        b.height = r.height
        // 接上＝變成同一組（v12.17.12）：接到一組裡的哪一張，就加入那一組
        if let tid = targetID, let pv = imageEditor?.pageView {
            var images = model.images(of: pv.page.id)
            if let ti = images.firstIndex(where: { $0.id == tid }) {
                let gid = images[ti].groupID ?? UUID()
                images[ti].groupID = gid
                b.groupID = gid
                if let mi = images.firstIndex(where: { $0.id == b.id }) { images[mi] = b }
                model.setImages(images, pageID: pv.page.id)
                pv.syncImages(images)
                showMessage("rectangle.split.1x2", "接起來了，變成一組（拖一張整組一起動；工具列可以拆開）")
                DispatchQueue.main.async { [weak self] in self?.refreshGroupOutline(b) }
            }
        }
        return b
    }

    // MARK: 一組圖片（v12.17.12）

    func imageGroupBegin(_ box: ImageBox) {
        groupStart = [:]
        guard let gid = box.groupID, let pv = imageEditor?.pageView else { return }
        for m in model.images(of: pv.page.id) where m.groupID == gid && m.id != box.id { groupStart[m.id] = m }
    }

    /// 拖或縮放一組裡的一張：其他張跟著平移（或對同一個固定角等比例縮放）
    func imageGroupFollow(start: ImageBox, now: ImageBox, anchor: CGPoint?, commit: Bool) {
        guard let pv = imageEditor?.pageView else { return }
        if !groupStart.isEmpty {
            var moved: [ImageBox] = []
            for (_, m0) in groupStart {
                var m = m0
                if let f = anchor, start.width > 0.001 {
                    let k = now.width / start.width
                    m.x = f.x + (m0.x - f.x) * k
                    m.y = f.y + (m0.y - f.y) * k
                    m.width = m0.width * k
                    m.height = m0.height * k
                } else {
                    m.x = m0.x + now.x - start.x
                    m.y = m0.y + now.y - start.y
                }
                moved.append(m)
            }
            if commit {
                var images = model.images(of: pv.page.id)
                for m in moved { if let i = images.firstIndex(where: { $0.id == m.id }) { images[i] = m } }
                model.setImages(images, pageID: pv.page.id)
                pv.syncImages(images)
            } else {
                for m in moved { pv.layoutImage(m) }
                groupLive = (start, now, anchor)
            }
        }
        if commit { groupStart = [:]; groupLive = nil }
        refreshGroupOutline(now, live: commit ? nil : groupStart.isEmpty ? nil : (start, now, anchor))
    }

    /// 選取框框住整組（細的藍綠虛線）
    private var groupLive: (ImageBox, ImageBox, CGPoint?)?

    /// 選到的圖所在那一組的外框（頁面 view 的座標；沒有組＝nil），工具列照這個放（v12.17.20）
    private(set) var groupRectInPage: CGRect?

    func refreshGroupOutline(_ box: ImageBox?, live given: (ImageBox, ImageBox, CGPoint?)? = nil) {
        let live = given ?? (groupStart.isEmpty ? nil : groupLive)     // 拖動中重排版：沿用最後一次的位置
        guard let b = box, let gid = b.groupID, let pv = imageEditor?.pageView else { groupOutline.path = nil; groupRectInPage = nil; return }
        var union = CGRect(x: b.x, y: b.y, width: b.width, height: b.height)
        for m in model.images(of: pv.page.id) where m.groupID == gid && m.id != b.id {
            var r = CGRect(x: m.x, y: m.y, width: m.width, height: m.height)
            if let lv = live, let m0 = groupStart[m.id] {
                let start = lv.0, now = lv.1
                if let f = lv.2, start.width > 0.001 {
                    let k = now.width / start.width
                    r = CGRect(x: f.x + (m0.x - f.x) * k, y: f.y + (m0.y - f.y) * k, width: m0.width * k, height: m0.height * k)
                } else {
                    r = CGRect(x: m0.x + now.x - start.x, y: m0.y + now.y - start.y, width: m0.width, height: m0.height)
                }
            }
            union = union.union(r)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // v12.17.13（使用者截圖：虛線框跑到旁邊）：框畫在頁面裡（跟著捲動、縮放），以前畫在螢幕上，捲動後就留在原地
        // v12.17.20：虛線框放在選取框底下（以前蓋在工具列、把手上面）；選取框一律在頁面最上層
        if let editor = imageEditor, editor.superview === pv {
            if groupOutline.superlayer !== pv.layer || (pv.layer.sublayers?.firstIndex(of: groupOutline) ?? 0) > (pv.layer.sublayers?.firstIndex(of: editor.layer) ?? 0) {
                groupOutline.removeFromSuperlayer()
                pv.layer.insertSublayer(groupOutline, below: editor.layer)
            }
            if pv.subviews.last !== editor { pv.bringSubviewToFront(editor) }
        } else if groupOutline.superlayer !== pv.layer {
            pv.layer.addSublayer(groupOutline)
        }
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let r = CGRect(x: union.minX * s, y: union.minY * s, width: union.width * s, height: union.height * s)
        groupRectInPage = r
        groupOutline.path = UIBezierPath(rect: r.insetBy(dx: -4, dy: -4)).cgPath
        CATransaction.commit()
    }

    /// 圖片工具列的「拆開」：這張離開這一組（剩一張的組也解散）
    func ungroupImage() {
        guard let editor = imageEditor, let pv = editor.pageView, let gid = editor.box.groupID else { return }
        var images = model.images(of: pv.page.id)
        if let i = images.firstIndex(where: { $0.id == editor.box.id }) { images[i].groupID = nil }
        let rest = images.indices.filter { images[$0].groupID == gid }
        if rest.count == 1 { images[rest[0]].groupID = nil }
        model.setImages(images, pageID: pv.page.id)
        pv.syncImages(images)
        if let mine = images.first(where: { $0.id == editor.box.id }) { selectImage(mine, on: pv) }
        showMessage("rectangle.badge.minus", "拆開了：這張不再跟著那一組動")
    }

    /// 拉角放大縮小（v12.17.25，使用者：圖片放大的時候也要有輔助線）：拖的那個角對齊別張圖、文字方塊的邊或中線
    func imageSnapScale(_ box: inout ImageBox, fixed: CGPoint) {
        guard ImageSnap.enabled, let pv = imageEditor?.pageView, box.rotation == 0, !box.isMini else { clearImageSnap(); return }
        let k = pagePerScreenPoint(pv)
        let group = box.file == ImageBox.groupProxyFile ? proxyGroup?.gid : box.groupID
        let others = model.images(of: pv.page.id).filter {
            $0.id != box.id && $0.rotation == 0 && !$0.isMini && (group == nil || $0.groupID != group)
        }.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let texts = pv.textViews.values.filter { !$0.isHidden }.map { v -> CGRect in
            let f = v.frame
            return CGRect(x: f.minX / s, y: f.minY / s, width: f.width / s, height: f.height / s)
        }
        let m = CGRect(x: box.x, y: box.y, width: box.width, height: box.height)
        let a = ImageSnap.alignScale(m, fixed: fixed, others: others + texts, threshold: 10 * k)
        box.x = a.rect.minX; box.y = a.rect.minY; box.width = a.rect.width; box.height = a.rect.height
        lastScaleGuides = a.lines.count
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        snapLayer.path = nil
        pendingSnap = nil
        if a.lines.isEmpty {
            guideLayer.path = nil
        } else {
            if guideLayer.superlayer == nil { layer.addSublayer(guideLayer) }
            let path = UIBezierPath()
            for line in a.lines {
                path.move(to: screenPoint(line.0, in: pv))
                path.addLine(to: screenPoint(line.1, in: pv))
            }
            guideLayer.path = path.cgPath
        }
        CATransaction.commit()
    }
    var lastScaleGuides = 0
    // 寫在圖上的筆跡跟著圖移動、縮放（v12.17.31，使用者：圖移動的時候上面的筆跡可以一起移嗎）
    private var inkOnImage: (pageID: UUID, indices: [Int], start: ImageBox, rect: CGRect)?
    private var inkPreview: UIImageView?
    private var inkPreviewRect = CGRect.zero
    private var inkGlowView: UIImageView?
    private var inkGlowRect = CGRect.zero
    /// 自動測試：亮起來的圖、對齊線、連線的工具列
    var testGlow: (UIImage?, CGFloat)? { inkGlowView.map { ($0.image, $0.alpha) } }
    var testGuide: CGPath? { guideLayer.path }
    var testLinkBar: LinkBar { linkBar }

    private func fadeInkGlow() {
        guard let glow = inkGlowView else { return }
        inkGlowView = nil
        UIView.animate(withDuration: 0.35, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) { glow.alpha = 0 } completion: { _ in glow.removeFromSuperview() }
    }
    private var inkBase: PKDrawing?
    private var inkUndo: (pageID: UUID, original: PKDrawing)?   // 這次選取期間第一次動之前的筆跡（跟圖片合成一步復原）
    // 圖上選字（v12.17.30）
    private var imageTextSel: ImageTextSelection?
    private var imageTextPressing = false
    private var imageTextPill: UIView?

    /// 文字方塊拉寬窄時對齊（v12.17.27）：回傳吸過去之後的 x、寬度
    func textResizeSnap(_ tv: TextBoxView, x: CGFloat, width: CGFloat, right: Bool) -> (x: CGFloat, width: CGFloat) {
        guard ImageSnap.enabled, let pv = pageViews.values.first(where: { tv.isDescendant(of: $0) }) else { return (x, width) }
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let k = pagePerScreenPoint(pv)
        // 方塊畫出來的框跟 x、寬度差多少（留白、外框）
        let cur = CGRect(x: tv.frame.minX / s, y: tv.frame.minY / s, width: tv.frame.width / s, height: tv.frame.height / s)
        let lead = tv.box.x - cur.minX
        let trail = cur.maxX - (tv.box.x + (tv.box.fixedWidth ?? tv.box.width))
        let edge = right ? x + width + trail : x - lead
        let texts = pv.textViews.values.filter { !$0.isHidden && $0 !== tv }.map { v -> CGRect in
            CGRect(x: v.frame.minX / s, y: v.frame.minY / s, width: v.frame.width / s, height: v.frame.height / s)
        }
        let images = model.images(of: pv.page.id).filter { $0.rotation == 0 && !$0.isMini }.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
        var best: (d: CGFloat, at: CGFloat, r: CGRect)?
        for r in texts + images {
            for b in [r.minX, r.midX, r.maxX] where abs(b - edge) < 10 * k {
                if best == nil || abs(b - edge) < best!.d { best = (abs(b - edge), b, r) }
            }
        }
        var nx = x, nw = width
        if let b = best {
            if right { nw = max(16, b.at - trail - x) } else {
                nx = b.at + lead
                nw = max(16, width + (x - nx))
            }
        }
        lastScaleGuides = best == nil ? 0 : 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        snapLayer.path = nil
        if let b = best {
            if guideLayer.superlayer == nil { layer.addSublayer(guideLayer) }
            let path = UIBezierPath()
            path.move(to: screenPoint(CGPoint(x: b.at, y: min(cur.minY, b.r.minY) - 12), in: pv))
            path.addLine(to: screenPoint(CGPoint(x: b.at, y: max(cur.maxY, b.r.maxY) + 12), in: pv))
            guideLayer.path = path.cgPath
        } else {
            guideLayer.path = nil
        }
        CATransaction.commit()
        return (nx, nw)
    }

    /// 拖的時候可以對齊的：畫面上看得到的（大白板有幾百個方塊，全部都算的話停在哪裡都會被吸住）
    func snapFrames(_ pv: NotePageView, except id: UUID) -> (images: [ImageBox], texts: [CGRect]) {
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let seen = pv.convert(bounds, from: self).applying(CGAffineTransform(scaleX: 1 / max(s, 0.0001), y: 1 / max(s, 0.0001)))
        let images = model.images(of: pv.page.id).filter {
            $0.id != id && $0.rotation == 0 && !$0.isMini && seen.intersects(CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height))
        }
        let texts = pv.textViews.filter { $0.key != id && !$0.value.isHidden }.map(\.value.linkRect).filter { seen.intersects($0) }
        return (images, texts)
    }

    private func drawGuides(_ lines: [(CGPoint, CGPoint)], on pv: NotePageView) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if lines.isEmpty {
            guideLayer.path = nil
        } else {
            if guideLayer.superlayer == nil { layer.addSublayer(guideLayer) }
            let path = UIBezierPath()
            for line in lines {
                path.move(to: screenPoint(line.0, in: pv))
                path.addLine(to: screenPoint(line.1, in: pv))
            }
            guideLayer.path = path.cgPath
        }
        CATransaction.commit()
    }

    /// 拖文字方塊的對齊，畫粉紅線：
    /// 有連線的（v12.17.36，使用者：上下調位置時線能變直）：左右接的線 → 中線靠近另一頭的中線（畫面 12 點內）就吸成同高；上下接的線 → 同一條直的中線。
    /// 其他（v12.20.0，使用者：跟圖片一樣有對齊）：左中右、上中下靠近別的方塊、照片的邊或中線（畫面 8 點內）就吸過去
    func textMoveSnap(_ tv: TextBoxView, on pv: NotePageView, x: CGFloat, y: CGFloat) -> (x: CGFloat, y: CGFloat) {
        guard ImageSnap.enabled else { return (x, y) }
        let k = pagePerScreenPoint(pv)
        let cur = tv.linkRect
        let offX = tv.box.x - cur.minX, offY = tv.box.y - cur.minY
        let want = CGRect(x: x - offX, y: y - offY, width: cur.width, height: cur.height)
        var bestY: (d: CGFloat, at: CGFloat, r: CGRect)?
        var bestX: (d: CGFloat, at: CGFloat, r: CGRect)?
        for l in model.links(of: pv.page.id) where l.from == tv.box.id || l.to == tv.box.id {
            let other = l.from == tv.box.id ? l.to : l.from
            guard other != tv.box.id, let ov = pv.textViews[other], !ov.isHidden else { continue }
            let r = ov.linkRect
            let horizontal = [1, 3].contains(l.fromSide) && [1, 3].contains(l.toSide)
            let vertical = [0, 2].contains(l.fromSide) && [0, 2].contains(l.toSide)
            let dy = abs(r.midY - want.midY), dx = abs(r.midX - want.midX)
            if horizontal, dy < 12 * k, dy < bestY?.d ?? .infinity { bestY = (dy, r.midY, r) }
            if vertical, dx < 12 * k, dx < bestX?.d ?? .infinity { bestX = (dx, r.midX, r) }
        }
        let near = snapFrames(pv, except: tv.box.id)
        let others = near.images.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) } + near.texts
        let a = ImageSnap.align(want, others: others, threshold: 8 * k)
        let dx = bestX.map { $0.at - want.midX } ?? a.dx
        let dy = bestY.map { $0.at - want.midY } ?? a.dy
        let me = want.offsetBy(dx: dx, dy: dy)
        // 線照最後停的位置畫（兩個方向可能是跟不同的東西對齊）
        var lines = ImageSnap.align(me, others: others, threshold: 0.01).lines.filter { line in
            let upright = abs(line.0.x - line.1.x) < 0.001
            return upright ? bestX == nil : bestY == nil
        }
        if let b = bestY { lines.append((CGPoint(x: min(me.minX, b.r.minX) - 12, y: b.at), CGPoint(x: max(me.maxX, b.r.maxX) + 12, y: b.at))) }
        if let b = bestX { lines.append((CGPoint(x: b.at, y: min(me.minY, b.r.minY) - 12), CGPoint(x: b.at, y: max(me.maxY, b.r.maxY) + 12))) }
        drawGuides(lines, on: pv)
        lastMoveGuides = lines.count
        return (x + dx, y + dy)
    }
    var lastMoveGuides = 0

    func clearImageSnap() {
        pendingSnap = nil
        pendingSnapTarget = nil
        snapLayer.path = nil
        guideLayer.path = nil
    }

    /// 套索選好幾張圖 →「排成一欄（同寬）」／「排成一列（同高）」：照目前上下（左右）的順序，從第一張開始接起來
    func arrangeImages(_ ids: Set<UUID>, pageID: UUID, column: Bool) {
        guard !readOnly, let pv = pageViews[pageID] else { return }
        dismissShapeEditor()
        endImageSelection()
        var images = model.images(of: pageID)
        let chosen = images.filter { ids.contains($0.id) && $0.rotation == 0 && !$0.isMini }
            .sorted { column ? ($0.y, $0.x) < ($1.y, $1.x) : ($0.x, $0.y) < ($1.x, $1.y) }
        guard chosen.count >= 2 else {
            showMessage("rectangle.split.1x2", "要圈到兩張以上沒有旋轉的圖")
            return
        }
        let before = images
        let gap = ImageSnap.gap * pageScaleFactor(pv.page.spec)
        let first = chosen[0]
        var cursor = column ? first.y + first.height + gap : first.x + first.width + gap
        for b in chosen.dropFirst() {
            guard let i = images.firstIndex(where: { $0.id == b.id }) else { continue }
            let aspect = b.height / max(b.width, 0.001)
            if column {
                images[i].width = first.width
                images[i].height = first.width * aspect
                images[i].x = first.x
                images[i].y = cursor
                cursor += images[i].height + gap
            } else {
                images[i].height = first.height
                images[i].width = first.height / max(aspect, 0.001)
                images[i].y = first.y
                images[i].x = cursor
                cursor += images[i].width + gap
            }
        }
        model.setImages(images, pageID: pageID)
        pv.syncImages(images)
        history.registerUndo(withTarget: self) { notebook in
            notebook.restoreImages(pageID: pageID, to: before)
        }
        showMessage("rectangle.split.1x2", column ? "排成一欄（同寬）" : "排成一列（同高）")
    }

    /// 場景 linklabel（v12.17.20）：上面「二階 PDE」連三條線（主幹寫「依據判別式」、一條分支寫「Δ>0」），三條要共用一個轉彎點；
    /// 下面 PDE → Dirichlet／Neumann／Robin（都在右邊、間距不平均、有底色）做「排整齊」，樣子不能變、PDE 跟 Neumann 同高
    func selfTestLinkLabel(_ done: @escaping (String) -> Void) {
        guard let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id],
              let visible = boardVisibleRect() else { done("找不到白板"); return }
        let id = page.id
        let k = pageScaleFactor(page.spec)
        let ox = visible.minX + 60 * k, oy = visible.minY + 140 * k
        func make(_ text: String, _ dx: CGFloat, _ dy: CGFloat, fill: [Double]? = nil) -> TextBox {
            var box = TextBox()
            box.text = text
            box.fontSize = 20 * k
            box.x = ox + dx * k
            box.y = oy + dy * k
            box.rgba = page.isDarkBackground ? [1, 1, 1, 1] : [0, 0, 0, 1]
            if let fill = fill {
                box.fill = fill
                box.fillMode = 2
                box.shape = 1
            }
            return box
        }
        let blue = TextBoxStyle.palette[12]
        let root = make("二階 PDE", 0, 120, fill: blue)
        let kids = [make("雙曲線型", 170, 0, fill: blue), make("拋物線型", 190, 120, fill: blue), make("橢圓型", 180, 260, fill: blue)]   // 故意太近：寫主幹字後要被推開
        let pde = make("PDE", 0, 560, fill: blue)
        let bc = [make("Dirichlet", 220, 450, fill: blue), make("Neumann", 280, 540, fill: blue), make("Robin", 230, 700, fill: blue)]
        var links = kids.map { BoxLink(from: root.id, fromSide: 1, to: $0.id, toSide: 3) }
        links[1].trunkLabel = "依據判別式"
        links[0].label = "Δ>0"
        links += bc.map { BoxLink(from: pde.id, fromSide: 1, to: $0.id, toSide: 3) }
        model.setTexts(model.texts(of: id) + [root] + kids + [pde] + bc, pageID: id)
        model.setLinks(links, pageID: id)
        pv.syncTexts(model.texts(of: id))
        pv.syncLinks(links)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self = self, let page = self.model.page(id) else { return }
            var out: [String] = []
            let x0 = self.model.texts(of: id).first { $0.id == kids[1].id }?.x ?? 0
            if let moved = self.pushBundleForLabel(from: root.id, side: 1, bundle: Array(links.prefix(3)), page: page) {
                self.restoreTextsAndLinks(pageID: id, texts: moved, links: self.model.links(of: id))
            }
            let x1 = self.model.texts(of: id).first { $0.id == kids[1].id }?.x ?? 0
            out.append(String(format: "主幹寫字後子方塊往右推了 %.0f 點", x1 - x0))
            pv.layoutLinks()
            let bends = Set(links.prefix(3).compactMap { pv.laidLinks[$0.id]?.trunkEnd.map { Int($0.x.rounded()) } })
            out.append("上面三條的轉彎點：\(bends.count) 個（應該 1 個）；主幹字：\(links.prefix(3).contains { pv.laidLinks[$0.id]?.trunkLabel != nil } ? "有" : "沒有")；Δ>0：\(pv.laidLinks[links[0].id]?.label != nil ? "有" : "沒有")")
            let before = self.model.texts(of: id).filter { t in ([pde] + bc).contains { $0.id == t.id } }
            self.alignTexts(Set(([pde] + bc).map { $0.id }), pageID: id)
            let after = self.model.texts(of: id).filter { t in ([pde] + bc).contains { $0.id == t.id } }
            func strip(_ t: TextBox) -> TextBox { var c = t; c.x = 0; c.y = 0; return c }
            let same = InkTie.alike(before.map(strip), after.map(strip))
            let rects = Dictionary(uniqueKeysWithValues: after.map { ($0.id, PageRenderer.textFrameRect($0, page: page)) })
            if let p = rects[pde.id], let d = rects[bc[0].id], let n = rects[bc[1].id], let r = rects[bc[2].id] {
                out.append("排整齊：樣子\(same ? "沒變（對）" : "變了（不對）")；三個都在右邊：\([d, n, r].allSatisfy { $0.minX > p.maxX } ? "是" : "不是")")
                out.append(String(format: "左邊 x：%.1f、%.1f、%.1f；間距 %.1f、%.1f；PDE 中線 %.1f、Neumann 中線 %.1f", d.minX, n.minX, r.minX,
                                  n.minY - d.maxY, r.minY - n.maxY, p.midY, n.midY))
            }
            // v12.17.24：選 PDE→Robin 那條（點在分岔後那段），用常用的「範例」、字放大
            pv.layoutLinks()
            if let laid = pv.laidLinks[links[5].id], let last = laid.points.last, laid.points.count >= 2 {
                let q = laid.points[laid.points.count - 2]
                let mid = CGPoint(x: (q.x + last.x) / 2 - 20, y: (q.y + last.y) / 2)
                self.selectLink(links[5], on: pv, at: self.convert(mid, from: pv))
                self.setSelectedLinkLabel("範例", preset: true)
                let l = self.model.links(of: id).first { $0.id == links[5].id }
                out.append("常用「範例」：\(l?.label ?? "沒有")、大小 \(Int(l?.labelFontSize ?? 0))、藍色 \(l?.rgb == LinkBar.presetColors["範例"] ? "是" : "否")、直線 \(l?.route == 1 ? "是" : "否")")
            }
            // 右下角放匯出的樣子（線、字也要畫）
            let export = PageRenderer.renderCrop(self.model.page(id) ?? page, crop: CGRect(x: ox - 20 * k, y: oy - 20 * k, width: 640 * k, height: 860 * k))
            let iv = UIImageView(image: export)
            iv.contentMode = .scaleAspectFit
            iv.frame = CGRect(x: self.bounds.width - 330, y: self.bounds.height - 470, width: 300, height: 400)
            iv.layer.borderColor = UIColor.systemYellow.cgColor
            iv.layer.borderWidth = 2
            self.addSubview(iv)
            done(out.joined(separator: "\n"))
        }
    }

    /// 場景 imagesnap：三張 16:9 大小不一樣的圖，假裝把第二、第三張拖到第一張下面
    func selfTestImageSnap(_ done: @escaping (String) -> Void) {
        guard let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id],
              let visible = boardVisibleRect() else { done("找不到白板"); return }
        let colors: [UIColor] = [.systemTeal, .systemOrange, .systemPurple]
        let widths: [CGFloat] = [520, 300, 420]
        var boxes: [ImageBox] = []
        for (i, w) in widths.enumerated() {
            let img = UIGraphicsImageRenderer(size: CGSize(width: 1600, height: 900)).image { ctx in
                colors[i].setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 1600, height: 900))
                let t = "截圖 \(i + 1)（16:9）" as NSString
                t.draw(at: CGPoint(x: 80, y: 360), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 140), .foregroundColor: UIColor.white])
            }
            guard let file = Store.saveImage(img, pageID: page.id) else { continue }
            var b = ImageBox(file: file)
            b.width = w
            b.height = w * 9 / 16
            b.x = visible.minX + 60 + CGFloat(i) * 560
            b.y = visible.minY + 60 + CGFloat(i) * 40
            boxes.append(b)
        }
        model.setImages(boxes, pageID: page.id)
        pv.syncImages(boxes)
        var out: [String] = []
        // 拖第二張到第一張下面（差 18 點、往右偏 30 點），再拖第三張到第二張下面
        for k in 1 ... 2 {
            let images = model.images(of: page.id)
            guard let target = images.first(where: { $0.id == boxes[k - 1].id }),
                  let me = images.first(where: { $0.id == boxes[k].id }) else { continue }
            selectImage(me, on: pv)
            var moved = me
            moved.x = target.x + 30
            moved.y = target.y + target.height + 18
            imageSnapMove(&moved)
            let snapped = imageSnapEnd(moved, ended: true) ?? moved
            imageEdited(snapped, commit: true)
            endImageSelection()
        }
        // 接好後拖第一張往右 100、往下 50：三張要一起動
        let beforeDrag = model.images(of: page.id)
        if let first = beforeDrag.first(where: { $0.id == boxes[0].id }) {
            selectImage(first, on: pv)
            imageGroupBegin(first)
            var moved = first
            moved.x += 100
            moved.y += 50
            imageEdited(moved, commit: true)
            imageGroupFollow(start: first, now: moved, anchor: nil, commit: true)
            endImageSelection()
        }
        let afterDrag = model.images(of: page.id)
        let shifted = boxes.map { b -> String in
            guard let a = beforeDrag.first(where: { $0.id == b.id }), let c = afterDrag.first(where: { $0.id == b.id }) else { return "?" }
            return String(format: "(%.0f,%.0f)", c.x - a.x, c.y - a.y)
        }
        out.append("同一組：\(Set(afterDrag.compactMap { $0.groupID }).count == 1 && afterDrag.allSatisfy { $0.groupID != nil } ? "是" : "不是")；拖第一張後每張移動 \(shifted.joined(separator: "、"))（應該都 (100,50)）")
        // v12.17.23：點成組的圖第一下＝選整組（代表框在最外面），拖它整組一起動；再點一下＝選那一張
        if let gid = afterDrag.first?.groupID {
            selectImageGroup(gid, on: pv)
            if let editor = imageEditor, editor.isGroupProxy, var proxy = Optional(editor.box) {
                let union = afterDrag.reduce(CGRect.null) { $0.union(CGRect(x: $1.x, y: $1.y, width: $1.width, height: $1.height)) }
                out.append(String(format: "點一下：選整組，框 %.0f×%.0f（整組 %.0f×%.0f）", proxy.width, proxy.height, union.width, union.height))
                proxy.x += 40
                imageEdited(proxy, commit: true)
                let after = model.images(of: page.id)
                let dx = boxes.compactMap { b in after.first { $0.id == b.id }.map { $0.x - (afterDrag.first { $0.id == b.id }?.x ?? 0) } }
                out.append("拖整組往右 40：每張移動 " + dx.map { String(format: "%.0f", $0) }.joined(separator: "、"))
                if let second = after.first(where: { $0.id == boxes[1].id }) {
                    selectGroupMember(at: CGPoint(x: second.x + 10, y: second.y + 10))
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    guard let self = self else { return }
                    out.append("再點一下：選到 \(self.imageEditor?.box.id == boxes[1].id ? "第二張（對）" : "不是第二張")")
                    // 截圖要看整組的框：再選回整組
                    self.endImageSelection()
                    self.selectImageGroup(gid, on: pv)
                    // v12.17.27：整組拷貝 → 貼上是新的一組；複製一份也是新的一組
                    self.copyWholeGroup(cut: false)
                    let clip = Self.clipImages.count
                    self.selectImageGroup(gid, on: pv)               // 拷貝完選取會收起來，再選一次
                    self.duplicateWholeGroup()
                    let groups = Set(self.model.images(of: page.id).compactMap { $0.groupID })
                    out.append("整組拷貝：剪貼簿 \(clip) 張、系統剪貼簿有圖：\(UIPasteboard.general.hasImages ? "是" : "否")；複製一份後 \(groups.count) 組、\(self.model.images(of: page.id).count) 張（應該 2 組 6 張）")
                    self.endImageSelection()
                    self.selectImageGroup(gid, on: pv)
                    done(out.joined(separator: "\n"))
                }
                return
            }
        }
        let final = afterDrag
        let r = boxes.compactMap { b in final.first { $0.id == b.id } }
        if r.count == 3 {
            out.append(String(format: "寬度：%.1f、%.1f、%.1f（應該都一樣）", r[0].width, r[1].width, r[2].width))
            out.append(String(format: "縫：%.2f、%.2f（應該 0）", r[1].y - (r[0].y + r[0].height), r[2].y - (r[1].y + r[1].height)))
            out.append(String(format: "左邊：%.1f、%.1f、%.1f", r[0].x, r[1].x, r[2].x))
            out.append(String(format: "比例：%.4f、%.4f（16:9 = 0.5625）", r[1].height / r[1].width, r[2].height / r[2].width))
        }
        done(out.joined(separator: "\n"))
    }

    /// 場景 imageink（v12.17.31）：圖上畫兩筆、圖外一筆，拖圖往右 160、往下 60，再拉大 1.5 倍；圖上的跟著動，圖外的不動；上一步一次回去
    func selfTestImageInk(_ done: @escaping (String) -> Void) {
        guard let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id],
              let visible = boardVisibleRect() else { done("找不到白板"); return }
        let img = UIGraphicsImageRenderer(size: CGSize(width: 1600, height: 900)).image { ctx in
            UIColor.systemTeal.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 1600, height: 900))
        }
        guard let file = Store.saveImage(img, pageID: page.id) else { done("圖存不了"); return }
        var b = ImageBox(file: file)
        b.width = 320; b.height = 180
        b.x = visible.minX + 80; b.y = visible.minY + 180
        model.setImages([b], pageID: page.id)
        pv.syncImages([b])
        func line(_ a: CGPoint, _ c: CGPoint, _ color: UIColor) -> PKStroke {
            var pts: [PKStrokePoint] = []
            for i in 0 ... 30 {
                let t = CGFloat(i) / 30
                pts.append(PKStrokePoint(location: CGPoint(x: a.x + (c.x - a.x) * t, y: a.y + (c.y - a.y) * t), timeOffset: TimeInterval(i) * 0.01,
                                         size: CGSize(width: 5, height: 5), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2))
            }
            return PKStroke(ink: PKInk(.pen, color: color), path: PKStrokePath(controlPoints: pts, creationDate: Date()))
        }
        var d = pv.canvas.drawing
        d.strokes.append(line(CGPoint(x: b.x + 30, y: b.y + 40), CGPoint(x: b.x + 280, y: b.y + 60), .systemRed))
        d.strokes.append(line(CGPoint(x: b.x + 40, y: b.y + 140), CGPoint(x: b.x + 200, y: b.y + 100), .systemYellow))
        d.strokes.append(line(CGPoint(x: b.x + 30, y: b.y + 230), CGPoint(x: b.x + 300, y: b.y + 230), .white))   // 圖外面
        pv.replaceSilently(d, updateBaseline: true)   // 不記復原（同一個事件裡會跟拖圖併成一步，上一步會連筆跡一起拿掉）
        print("imageink 第 1 步完成：pv.setDrawingRecorded(d)")
        let before = pv.canvas.drawing.strokes.map { $0.renderBounds }
        selectImage(b, on: pv)
        print("imageink 第 2 步完成：selectImage(b, on: pv)")
        // 拖
        inkOnImageBegin(b)
        print("imageink 第 3 步完成：inkOnImageBegin(b)")
        var m = b
        m.x += 160; m.y += 60
        inkOnImageFollow(m, commit: false)
        print("imageink 第 4 步完成：inkOnImageFollow(m, commit: false)")
        let previewOK = inkPreview != nil && pv.canvas.drawing.strokes.count == 1
        imageEdited(m, commit: true)
        print("imageink 第 5 步完成：imageEdited(m, commit: true)")
        inkOnImageFollow(m, commit: true)
        print("imageink 第 6 步完成：inkOnImageFollow(m, commit: true)")
        // 拉大 1.5 倍（左上角固定）
        inkOnImageBegin(m)
        print("imageink 第 7 步完成：inkOnImageBegin(m)")
        var big = m
        big.width *= 1.5; big.height *= 1.5
        inkOnImageFollow(big, commit: false)
        print("imageink 第 8 步完成：inkOnImageFollow(big, commit: false)")
        imageEdited(big, commit: true)
        print("imageink 第 9 步完成：imageEdited(big, commit: true)")
        inkOnImageFollow(big, commit: true)
        print("imageink 第 10 步完成：inkOnImageFollow(big, commit: true)")
        endImageSelection()
        print("imageink 第 11 步完成：endImageSelection()")
        let after = pv.canvas.drawing.strokes.map { $0.renderBounds }
        var out = ["拖的時候：拿出來變成圖跟著動 \(previewOK ? "是" : "否")"]
        if after.count == 3 {
            // 預期：圖上的點 p → big.origin + (p - b.origin) * 1.5 + (160,60)*... 先平移再以新左上角放大
            func expect(_ p: CGPoint) -> CGPoint { CGPoint(x: big.x + (p.x + 160 - m.x) * 1.5, y: big.y + (p.y + 60 - m.y) * 1.5) }
            let e0 = expect(CGPoint(x: before[0].midX, y: before[0].midY))
            out.append(String(format: "紅線中心 (%.0f, %.0f)，應該 (%.0f, %.0f)", after[0].midX, after[0].midY, e0.x, e0.y))
            out.append(String(format: "紅線長度 %.0f（原本 %.0f，×1.5 ≈ %.0f）", after[0].width, before[0].width, before[0].width * 1.5))
            out.append(String(format: "圖外的白線沒動：%@", abs(after[2].midX - before[2].midX) < 0.5 && abs(after[2].midY - before[2].midY) < 0.5 ? "是" : "否"))
        } else {
            out.append("筆跡數量不對：\(after.count)")
        }
        // 上一步一次：圖和筆跡都回去；再重做（要等這一輪事件結束，復原紀錄才會關好，不然系統會當掉）
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self = self else { return }
            self.history.undo()
            let pv2 = self.pageViews[page.id]
            let undone = pv2?.canvas.drawing.strokes.map { $0.renderBounds } ?? []
            pv2?.flush()                                        // 平常停 0.6 秒才存，測試不等
            print("上一步後筆跡：\(undone.map { "(\(Int($0.midX)),\(Int($0.midY)))" })；原本 \(before.map { "(\(Int($0.midX)),\(Int($0.midY)))" })；存檔 \(Store.loadDrawing(page.id).strokes.map { Int($0.renderBounds.midX) })")
            let imgBack = self.model.images(of: page.id).first.map { abs($0.x - b.x) < 0.5 && abs($0.width - b.width) < 0.5 } ?? false
            out.append("上一步一次：圖回去 \(imgBack ? "是" : "否")、紅線回去 \(undone.count == 3 && abs(undone[0].midX - before[0].midX) < 0.5 ? "是" : "否")")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.history.redo()
                done(out.joined(separator: "\n"))
            }
        }
    }

    /// 場景 inkmore（v12.17.35）：文字方塊上的筆跡跟著方塊動、上一步／下一步；刪圖片連筆跡一起刪、上一步／下一步；圓盤插旗子、旗子清單
    func selfTestInkMore(_ done: @escaping (String) -> Void) {
        guard let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id],
              let visible = boardVisibleRect() else { done("找不到白板"); return }
        let k = pageScaleFactor(page.spec)
        var box = TextBox()
        box.text = "文字方塊上的筆跡"
        box.fontSize = 28 * k
        box.x = visible.minX + 60 * k; box.y = visible.minY + 160 * k
        box.rgba = [1, 1, 1, 1]
        model.setTexts([box], pageID: page.id)
        pv.syncTexts([box])
        let img = UIGraphicsImageRenderer(size: CGSize(width: 1600, height: 900)).image { ctx in
            UIColor.systemTeal.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 1600, height: 900))
        }
        guard let file = Store.saveImage(img, pageID: page.id) else { done("圖存不了"); return }
        var b = ImageBox(file: file)
        b.width = 300 * k; b.height = 168 * k
        b.x = visible.minX + 60 * k; b.y = visible.minY + 420 * k
        model.setImages([b], pageID: page.id)
        pv.syncImages([b])
        func line(_ a: CGPoint, _ c: CGPoint, _ color: UIColor) -> PKStroke {
            var pts: [PKStrokePoint] = []
            for i in 0 ... 30 {
                let t = CGFloat(i) / 30
                pts.append(PKStrokePoint(location: CGPoint(x: a.x + (c.x - a.x) * t, y: a.y + (c.y - a.y) * t), timeOffset: TimeInterval(i) * 0.01,
                                         size: CGSize(width: 4 * k, height: 4 * k), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2))
            }
            return PKStroke(ink: PKInk(.pen, color: color), path: PKStrokePath(controlPoints: pts, creationDate: Date()))
        }
        var out: [String] = []
        func mid(_ i: Int) -> CGPoint {
            let d = self.pageViews[page.id]?.canvas.drawing.strokes ?? []
            guard d.indices.contains(i) else { return CGPoint(x: -1, y: -1) }
            return CGPoint(x: d[i].renderBounds.midX, y: d[i].renderBounds.midY)
        }
        func count() -> Int { self.pageViews[page.id]?.canvas.drawing.strokes.count ?? -1 }
        func near(_ a: CGPoint, _ c: CGPoint) -> Bool { abs(a.x - c.x) < 1 && abs(a.y - c.y) < 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self = self, let pv = self.pageViews[page.id], let tv = pv.textViews[box.id] else { done("找不到方塊"); return }
            let f = self.textInkFrame(tv, on: pv)
            var d = pv.canvas.drawing
            d.strokes.append(line(CGPoint(x: f.x + 10 * k, y: f.y + f.height * 0.8), CGPoint(x: f.x + f.width - 10 * k, y: f.y + f.height * 0.8), .systemRed))   // 方塊上的底線
            d.strokes.append(line(CGPoint(x: b.x + 30 * k, y: b.y + 60 * k), CGPoint(x: b.x + 250 * k, y: b.y + 110 * k), .systemYellow))   // 圖上
            d.strokes.append(line(CGPoint(x: f.x, y: f.y + f.height + 120 * k), CGPoint(x: f.x + 200 * k, y: f.y + f.height + 120 * k), .white))   // 外面
            pv.replaceSilently(d, updateBaseline: true)
            let red0 = mid(0)
            // 1. 拖文字方塊往右 200、往下 40（照 textMovePan 的順序）
            self.activate(tv, edit: false)
            self.moveStart = CGPoint(x: tv.box.x, y: tv.box.y)
            self.textInkStart = self.textInkFrame(tv, on: pv)
            if let s = self.textInkStart, let t = self.model.texts(of: pv.page.id).first(where: { $0.id == tv.box.id }) {
                self.inkFollowBegin(s, self.inkUnder(texts: [t], on: pv), ids: [t.id], on: pv)
            }
            self.updateActive { $0.x += 200 * k; $0.y += 40 * k }
            if var s = self.textInkStart {
                s.x += tv.box.x - self.moveStart.x; s.y += tv.box.y - self.moveStart.y
                self.inkOnImageFollow(s, commit: false)
                self.inkOnImageFollow(s, commit: true)
            }
            self.textInkStart = nil
            self.endTextSelection()
            let red1 = mid(0)
            out.append(String(format: "方塊上的紅線跟著動：(%.0f, %.0f)（應該 +%.0f, +%.0f）；白線沒動：%@",
                              red1.x - red0.x, red1.y - red0.y, 200 * k, 40 * k, near(mid(2), CGPoint(x: f.x + 100 * k, y: f.y + f.height + 120 * k)) ? "是" : "否"))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.history.undo()
                let t = self.model.texts(of: page.id).first
                out.append("上一步：方塊回去 \(abs((t?.x ?? 0) - box.x) < 0.5 ? "是" : "否")、紅線回去 \(near(mid(0), red0) ? "是" : "否")")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    self.history.redo()
                    let t2 = self.model.texts(of: page.id).first
                    out.append("下一步：方塊又過去 \(abs((t2?.x ?? 0) - box.x - 200 * k) < 0.5 ? "是" : "否")、紅線又過去 \(near(mid(0), red1) ? "是" : "否")")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        // 2. 刪圖片：圖上的黃線一起刪
                        guard let pv = self.pageViews[page.id] else { done(out.joined(separator: "\n")); return }
                        let n0 = count()
                        self.selectImage(b, on: pv)
                        self.deleteImage()
                        out.append("刪圖片：圖 \(self.model.images(of: page.id).isEmpty ? "刪了" : "還在")、筆跡 \(n0) → \(count())（應該少 1）")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            self.history.undo()
                            out.append("上一步：圖 \(self.model.images(of: page.id).count == 1 ? "回來" : "沒回來")、筆跡 \(count())（應該 \(n0)）")
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                self.history.redo()
                                out.append("下一步：圖 \(self.model.images(of: page.id).isEmpty ? "又刪了" : "還在")、筆跡 \(count())（應該 \(n0 - 1)）")
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                    self.history.undo()
                                    // v12.17.36：右邊加一個方塊用線接上，拖它到比原本方塊低 6 點的地方 → 吸成同高（線變直）
                                    if let pv = self.pageViews[page.id], let tv0 = pv.textViews[box.id] {
                                        var b2 = TextBox()
                                        b2.text = "接上的方塊"
                                        b2.fontSize = 28 * k
                                        b2.rgba = [1, 1, 1, 1]
                                        let s = pv.bounds.width / max(pv.page.spec.width, 1)
                                        b2.x = tv0.frame.maxX / s + 160 * k
                                        b2.y = tv0.box.y + 40 * k
                                        var texts = self.model.texts(of: page.id)
                                        texts.append(b2)
                                        self.model.setTexts(texts, pageID: page.id)
                                        pv.syncTexts(texts)
                                        let link = BoxLink(from: box.id, fromSide: 1, to: b2.id, toSide: 3)
                                        self.model.setLinks([link], pageID: page.id)
                                        pv.syncLinks([link])
                                        if let tv2 = pv.textViews[b2.id] {
                                            let a = tv0.frame.midY / s
                                            let target = b2.y + (a - tv2.frame.midY / s) + 5 * self.pagePerScreenPoint(pv)   // 差畫面 5 點
                                            let got = self.textMoveSnap(tv2, on: pv, x: b2.x, y: target)
                                            let c = (tv2.frame.midY / s) + (got.y - b2.y)
                                            out.append(String(format: "拖接上的方塊：吸過去 %@、中線差 %.2f（應該 0）、對齊線 %d 條",
                                                              abs(got.y - target) > 0.01 ? "是" : "否", c - a, self.lastMoveGuides))
                                            self.guideLayer.path = nil
                                        }
                                    }
                                    // 3. 圓盤圖釘外圈插旗子 → 旗子清單
                                    let spot = CGPoint(x: self.bounds.midX + 120, y: self.bounds.midY + 200)
                                    self.addPlaceMark(at: spot)
                                    out.append("插旗子：共 \(self.model.placeMarks.count) 個")
                                    self.model.placeMarkListShown = true
                                    done(out.joined(separator: "\n"))
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// 場景 groupmini（v12.17.85）：一組 4 張拉角縮小、整組縮成小圖、點開、放回、搬動、上一步；groupminiview：停在整組的大圖
    func selfTestGroupMini(viewer: Bool, _ done: @escaping (String) -> Void) {
        guard let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id],
              let visible = boardVisibleRect() else { done("找不到白板"); return }
        let pageID = page.id
        var boxes: [ImageBox] = []
        let gid = UUID()
        var y = visible.minY + 40
        for (i, c) in [UIColor.systemTeal, .systemOrange, .systemIndigo, .systemGreen].enumerated() {
            let high: CGFloat = [500, 300, 700, 400][i]
            let img = UIGraphicsImageRenderer(size: CGSize(width: 1000, height: high)).image { ctx in
                c.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 1000, height: high))
                ("第 \(i + 1) 張" as NSString).draw(at: CGPoint(x: 60, y: high / 2 - 80), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 130), .foregroundColor: UIColor.white])
            }
            guard let file = Store.saveImage(img, pageID: pageID) else { done("圖存不了"); return }
            var b = ImageBox(file: file)
            b.width = 300
            b.height = 300 * high / 1000
            b.x = visible.minX + 60
            b.y = y
            b.groupID = gid
            y += b.height
            boxes.append(b)
        }
        model.setImages(boxes, pageID: pageID)
        pv.syncImages(boxes)
        var out: [String] = []
        func now() -> [ImageBox] { model.images(of: pageID).filter { $0.groupID == gid } }
        /// 小圖一塊一塊有沒有緊接著、長邊是不是 120
        func tight(_ list: [ImageBox]) -> String {
            let rects = list.map(\.miniRect).sorted { $0.minY < $1.minY }
            var gap: CGFloat = 0
            for i in rects.indices.dropFirst() { gap = max(gap, abs(rects[i].minY - rects[i - 1].maxY), abs(rects[i].minX - rects[0].minX)) }
            let u = rects.reduce(CGRect.null) { $0.union($1) }
            return String(format: "%.0f×%.0f、最大的縫 %.2f、記號 %d 個", u.width, u.height, gap, list.filter { $0.miniPart?.mark == true }.count)
        }
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        // 1. 拉角縮小
        selectImageGroup(gid, on: pv)
        if let editor = imageEditor {
            let b = editor.box
            let corners = [CGPoint(x: b.x, y: b.y), CGPoint(x: b.x + b.width, y: b.y), CGPoint(x: b.x + b.width, y: b.y + b.height), CGPoint(x: b.x, y: b.y + b.height)]
            out.append("四個角按下去：" + corners.map { editor.selfTestMode(at: CGPoint(x: $0.x * s, y: $0.y * s)) }.joined(separator: "、") + "（應該都 scale）")
            var half = b
            half.width *= 0.5
            half.height *= 0.5
            imageEdited(half, commit: true)
            out.append("拉到一半大：每張寬 " + now().map { String(format: "%.0f", $0.width) }.joined(separator: "、") + "（應該都 150）")
        }
        endImageSelection()
        history.undo()
        out.append("上一步：\(InkTie.alike(now(), boxes) ? "回到原本（對）" : "沒有回到原本")")
        // 2. 整組縮成小圖
        selectImageGroup(gid, on: pv)
        miniWholeGroup()
        out.append("縮成小圖：\(now().filter(\.isMini).count) 張一起，\(tight(now()))（應該 4 張、長邊 120、縫 0、記號 1）")
        let shown = now().compactMap { pv.imageViews[$0.id]?.frame }.reduce(CGRect.null) { $0.union($1) }
        out.append(String(format: "畫面上：%.0f×%.0f（頁面 1 點＝%.2f）", shown.width, shown.height, s))
        history.undo()
        out.append("上一步：\(InkTie.alike(now(), boxes) ? "回到原本（對）" : "沒有回到原本")")
        history.redo()
        out.append("重做：\(now().allSatisfy { $0.isMini && $0.miniPart != nil } ? "又是小圖（對）" : "不對")")
        let coded = (try? JSONEncoder().encode(now())).flatMap { try? JSONDecoder().decode([ImageBox].self, from: $0) }
        out.append("存檔再讀回來：\(coded?.map { $0.miniPart?.mark } == now().map { $0.miniPart?.mark } && coded?.count == 4 ? "一樣" : "不一樣")")
        // 3. 點一下
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self = self else { return }
            let mid = now().map(\.miniRect).reduce(CGRect.null) { $0.union($1) }
            self.singleTap(at: self.convert(CGPoint(x: mid.midX * s, y: mid.midY * s), from: pv))
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                guard let self = self else { return }
                if let iv = self.imageViewerImage {
                    out.append(String(format: "點一下：大圖 %d 張、%.0f×%.0f（寬高比 %.3f，應該 %.3f）", iv.subviews.count, iv.frame.width, iv.frame.height, iv.frame.width / max(iv.frame.height, 1), 300 / 570.0))
                } else { out.append("點一下：大圖沒有出來") }
                if viewer { done(out.joined(separator: "\n")); return }
                self.closeImageViewer(to: nil)
                self.expandMiniImage(boxes[1].id, pageID: pageID)
                out.append("放回原本的大小：\(InkTie.alike(now(), boxes) ? "整組都回來（對）" : "不對")")
                // 4. 再縮一次，選起來搬；整組放大 1.5 倍（套索）也不會散開
                self.selectImageGroup(gid, on: pv)
                self.miniWholeGroup()
                if let one = now().first { self.selectMini(one, on: pv) }
                out.append("長按小圖：選取框 \(self.shapeEditor == nil ? "沒有" : "有")、裡面 \(self.shapeEditor?.currentImages().count ?? 0) 張")
                self.dismissShapeEditor()
                var moved = self.model.images(of: pageID)
                for i in moved.indices {
                    moved[i].x += 420
                    moved[i].y = visible.minY + 60 + (moved[i].y - visible.minY - 40) * 1.5
                    moved[i].width *= 1.5
                    moved[i].height *= 1.5
                }
                self.setImagesRecorded(moved, pageID: pageID)
                out.append("搬走、放大 1.5 倍之後：\(tight(now()))")
                // 5. 旁邊放一組沒縮的選起來（看工具列），右下角放匯出的樣子
                var other = boxes
                let g2 = UUID()
                for i in other.indices { other[i].id = UUID(); other[i].groupID = g2 }
                self.setImagesRecorded(self.model.images(of: pageID) + other, pageID: pageID)
                self.selectImageGroup(g2, on: pv)
                if let full = self.model.notebook.rows.first?.pages.first {
                    let m = now().map(\.miniRect).reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -30, dy: -30)
                    let iv = UIImageView(image: PageRenderer.renderCrop(full, crop: m))
                    iv.contentMode = .scaleAspectFit
                    iv.frame = CGRect(x: self.bounds.width - 190, y: self.bounds.height - 330, width: 170, height: 260)
                    iv.layer.borderWidth = 2
                    iv.layer.borderColor = UIColor.systemYellow.cgColor
                    self.addSubview(iv)
                }
                done(out.joined(separator: "\n"))
            }
        }
    }

    /// 場景 imagescale（v12.17.25）：左邊一張大圖，右邊一張小圖；拉小圖右下角，下緣離大圖下緣 5 點 → 吸到剛好對齊、出輔助線
    func selfTestImageScale(_ done: @escaping (String) -> Void) {
        guard let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id],
              let visible = boardVisibleRect() else { done("找不到白板"); return }
        var boxes: [ImageBox] = []
        for (i, c) in [UIColor.systemTeal, .systemOrange].enumerated() {
            let img = UIGraphicsImageRenderer(size: CGSize(width: 1600, height: 900)).image { ctx in
                c.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 1600, height: 900))
                ("圖 \(i + 1)" as NSString).draw(at: CGPoint(x: 80, y: 360), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 160), .foregroundColor: UIColor.white])
            }
            guard let file = Store.saveImage(img, pageID: page.id) else { continue }
            var b = ImageBox(file: file)
            b.width = i == 0 ? 480 : 240
            b.height = b.width * 9 / 16
            b.x = visible.minX + 80 + CGFloat(i) * 540
            b.y = visible.minY + 160
            boxes.append(b)
        }
        guard boxes.count == 2 else { done("圖存不了"); return }
        model.setImages(boxes, pageID: page.id)
        pv.syncImages(boxes)
        let big = boxes[0]
        selectImage(boxes[1], on: pv)
        // 左上角固定，拉到下緣比大圖下緣高 3 點
        var b = boxes[1]
        let fixed = CGPoint(x: b.x + 0.0007, y: b.y - 0.0004)   // 實機的固定角常常差一點點小數（v12.17.33 跳走的原因）
        let wantH = big.y + big.height - 3 - b.y
        b.height = wantH; b.width = wantH * 16 / 9
        imageSnapScale(&b, fixed: fixed)
        imageEdited(b, commit: true)
        endImageSelection()
        if let now = model.images(of: page.id).first(where: { $0.id == b.id }) {
            selectImage(now, on: pv)
            var again = now
            imageSnapScale(&again, fixed: fixed)   // 截圖看得到輔助線
        }
        let bottom = b.y + b.height, bigBottom = big.y + big.height
        var out = [String(format: "拉角放大：下緣 %.1f、大圖下緣 %.1f（差 %.1f，應該 0）", bottom, bigBottom, bottom - bigBottom)]
        out.append(String(format: "比例 %.4f（16:9 = 0.5625）；左上角沒動：%@", b.height / b.width, (abs(b.x - fixed.x) < 0.01 && abs(b.y - fixed.y) < 0.01) ? "是" : "否"))
        out.append("輔助線：\(lastScaleGuides) 條（應該至少 1 條）")
        // v12.17.27：大圖下面一個固定寬度的文字方塊，把右邊拉到比大圖右緣少 4 點 → 吸到對齊
        endImageSelection()
        var t = TextBox()
        t.text = "文字方塊拉寬窄也有對齊線"
        t.x = big.x; t.y = big.y + big.height + 40
        t.fixedWidth = 260; t.width = 260
        model.setTexts(model.texts(of: page.id) + [t], pageID: page.id)
        pv.syncTexts(model.texts(of: page.id))
        pv.layoutIfNeeded()
        if let tv = pv.textViews[t.id] {
            let s = pv.bounds.width / max(pv.page.spec.width, 1)
            let trail = tv.frame.maxX / s - (t.x + 260)
            let want = big.x + big.width - 4 - trail - t.x
            let r = textResizeSnap(tv, x: t.x, width: want, right: true)
            out.append(String(format: "文字方塊拉右邊：右緣 %.1f、大圖右緣 %.1f（差 %.1f，應該 0）；線 %d 條",
                              r.x + r.width + trail, big.x + big.width, r.x + r.width + trail - big.x - big.width, lastScaleGuides))
            var all = model.texts(of: page.id)
            if let i = all.firstIndex(where: { $0.id == t.id }) { all[i].fixedWidth = r.width; all[i].width = r.width }
            model.setTexts(all, pageID: page.id)
            pv.syncTexts(all)
        } else {
            out.append("文字方塊沒出現")
        }
        done(out.joined(separator: "\n"))
    }

    // MARK: 圖片上的字（v12.17.21；ImageText.swift）

    /// 選字：收起選取框、說明怎麼用（v12.17.30 起長按圖片就是選字）
    func imageLiveText() {
        endImageSelection()
        showMessage("text.viewfinder", "在圖上的字長按、往右拉就能選取，放手按「拷貝」")
    }

    /// 長按圖片：選手指下面那個字（還沒辨識好就先辨識，手指還按著的話好了就開始）
    private func beginImageTextSelection(_ hit: (NotePageView, ImageBox), at p: CGPoint) {
        clearImageTextSelection()
        let (pv, box) = hit
        guard !box.isMini, box.isPlain, let view = pv.imageViews[box.id] else { return }
        endImageSelection()
        dismissShapeEditor()
        imageTextPressing = true
        setScrolling(false)
        let start = { [weak self, weak view] (lines: [[ImageGlyph]]) in
            guard let self = self, let view = view, self.imageTextPressing, self.imageTextSel == nil else { return }
            if lines.isEmpty {
                self.imageTextPressing = false
                self.setScrolling(true)
                self.showMessage("text.viewfinder", "這張圖上找不到字")
                return
            }
            guard let sel = ImageTextSelection(view: view, boxID: box.id, lines: lines, at: view.convert(p, from: self)) else {
                self.imageTextPressing = false
                self.setScrolling(true)
                self.showMessage("text.viewfinder", "長按在字上面才會選字")
                return
            }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self.imageTextSel = sel
        }
        if let lines = ImageGlyphCache.cached(box.file) {
            start(lines)
        } else {
            showMessage("text.viewfinder", "正在找圖上的字…")
            ImageGlyphCache.read(file: box.file, url: Store.imagesDir(pv.page.id).appendingPathComponent(box.file), start)
        }
    }

    /// 放手：選取的上面出現「拷貝」「全選」
    private func showImageTextPill() {
        imageTextPill?.removeFromSuperview()
        guard let sel = imageTextSel, let v = sel.view else { return }
        let union = sel.rects.reduce(CGRect.null) { $0.union($1) }
        guard !union.isNull else { return }
        let r = v.convert(union, to: self)
        let pill = UIView()
        pill.backgroundColor = UIColor(white: 0.16, alpha: 0.96)
        pill.layer.cornerRadius = 20
        pill.layer.shadowOpacity = 0.3
        pill.layer.shadowRadius = 8
        pill.layer.shadowOffset = CGSize(width: 0, height: 3)
        var x: CGFloat = 6
        for (title, action) in [("拷貝", { [weak self] in self?.copyImageText() }),
                                ("全選", { [weak self] in self?.imageTextSel?.selectAll(); self?.showImageTextPill() }),
                                ("變成文字方塊", { [weak self] in self?.imageTextToBox() })] as [(String, () -> Void)] {
            let b = UIButton(type: .system)
            b.setTitle(title, for: .normal)
            b.setTitleColor(.white, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: 16, weight: .medium)
            b.addAction(UIAction { _ in action() }, for: .touchUpInside)
            let w = b.intrinsicContentSize.width + 22
            b.frame = CGRect(x: x, y: 0, width: w, height: 40)
            x += w
            pill.addSubview(b)
        }
        let size = CGSize(width: x + 6, height: 40)
        var y = r.minY - size.height - 10
        if y < safeAreaInsets.top + 60 { y = r.maxY + 10 }
        let px = min(max(r.midX - size.width / 2, 10), bounds.width - size.width - 10)
        pill.frame = CGRect(origin: CGPoint(x: px, y: y), size: size)
        addSubview(pill)
        imageTextPill = pill
    }

    private func copyImageText() {
        guard let text = imageTextSel?.text, !text.isEmpty else { return }
        UIPasteboard.general.string = text
        Self.ownPasteboardChange = UIPasteboard.general.changeCount
        clearImageTextSelection()
        showMessage("doc.on.doc", "已拷貝：" + (text.count > 24 ? String(text.prefix(24)) + "…" : text))
    }

    /// 選到的字放成一個文字方塊（圖的右邊）
    private func imageTextToBox() {
        guard let sel = imageTextSel, !sel.text.isEmpty else { return }
        let text = sel.text
        for pv in pageViews.values {
            if let box = model.images(of: pv.page.id).first(where: { $0.id == sel.boxID }) {
                clearImageTextSelection()
                placeRecognized([RecognizedLine(text: text, height: 0.05, top: 0, left: 0)], beside: box, pageID: pv.page.id)
                return
            }
        }
    }

    func clearImageTextSelection() {
        imageTextSel?.remove()
        imageTextSel = nil
        imageTextPill?.removeFromSuperview()
        imageTextPill = nil
    }

    /// 變成文字方塊：辨識整張圖，勾選要的行
    func imageTextToBoxes() {
        guard let editor = imageEditor, let pv = editor.pageView,
              let original = Store.loadImage(editor.box.file, pageID: pv.page.id), let cg = original.cgImage else { return }
        let box = editor.box
        let pageID = pv.page.id
        showMessage("text.viewfinder", "辨識圖上的字…")
        Task { @MainActor [weak self] in
            let lines = await ImageTextReader.lines(cg)
            guard let self = self else { return }
            guard !lines.isEmpty else { self.showMessage("text.viewfinder", "這張圖上找不到字"); return }
            let sheet = UIHostingController(rootView: ImageTextSheet(lines: lines) { [weak self] chosen in
                self?.placeRecognized(chosen, beside: box, pageID: pageID)
            })
            sheet.modalPresentationStyle = .formSheet
            Presenter.present(sheet)
        }
    }

    /// 勾好的行排在圖右邊，由上而下；用預設的框、字級、顏色。一步復原
    func placeRecognized(_ lines: [RecognizedLine], beside image: ImageBox, pageID: UUID) {
        guard !readOnly, !lines.isEmpty, let page = model.page(pageID) else { return }
        let k = pageScaleFactor(page.spec)
        let dark = page.isDarkBackground
        let style = TextStyleDefault.load(dark: dark)
        var texts = model.texts(of: pageID)
        var y = image.y
        let x = min(image.x + image.width + 24 * k, max(page.spec.width - 120 * k, 0))
        for line in lines {
            var box = TextBox()
            box.text = line.text
            box.fontSize = TextDefaults.size(model.meta.id, dark: dark) * k
            box.bold = TextDefaults.bold(model.meta.id)
            box.rgba = TextDefaults.rgba(model.meta.id) ?? defaultTextRGBA(pdf: !dark)
            style.dress(&box)
            applyDefaultTemplate(&box, page: page)
            box.x = x
            box.y = y
            texts.append(box)
            y += box.fontSize * 2.2
        }
        setTextsRecorded(texts, pageID: pageID)
        showMessage("text.badge.plus", "加了 \(lines.count) 個文字方塊。不要的話按復原 ↶")
    }

    /// 場景 imagetext（v12.17.21）：白板放一張畫出來的課程截圖，辨識 → 把標題和第一行變成方塊，再打開勾選列表截圖
    func selfTestImageText(_ done: @escaping (String) -> Void) {
        guard let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id],
              let visible = boardVisibleRect() else { done("找不到白板"); return }
        let shot = UIGraphicsImageRenderer(size: CGSize(width: 1600, height: 900), format: {
            let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }()).image { ctx in
            UIColor(red: 0.1, green: 0.2, blue: 0.15, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1600, height: 900))
            ("二階常係數PDE的求解" as NSString).draw(at: CGPoint(x: 80, y: 70),
                withAttributes: [.font: UIFont.boldSystemFont(ofSize: 96), .foregroundColor: UIColor.white])
            for (i, t) in ["1. 先假設解的形式 u = e^(ax+by)", "2. 代入得到特徵方程", "3. 依判別式分成三種情況"].enumerated() {
                (t as NSString).draw(at: CGPoint(x: 100, y: 280 + CGFloat(i) * 110),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 54), .foregroundColor: UIColor(white: 0.92, alpha: 1)])
            }
        }
        guard let file = Store.saveImage(shot, pageID: page.id), let cg = shot.cgImage else { done("存不了圖"); return }
        var b = ImageBox(file: file)
        b.width = 560
        b.height = 315
        b.x = visible.minX + 60
        b.y = visible.minY + 140
        model.setImages([b], pageID: page.id)
        pv.syncImages([b])
        Task { @MainActor [weak self] in
            let lines = await ImageTextReader.lines(cg)
            guard let self = self else { return }
            var out = ["辨識到 \(lines.count) 行：" + lines.map { $0.text }.joined(separator: "／")]
            self.placeRecognized(Array(lines.prefix(2)), beside: b, pageID: page.id)
            let added = self.model.texts(of: page.id).map { $0.text }
            out.append("加進白板的方塊：" + added.joined(separator: "、"))
            // v12.17.30：自己做的選字。長按標題開頭 → 拖到標題後面 → 放手出現拷貝
            ImageGlyphCache.read(file: file, url: Store.imagesDir(page.id).appendingPathComponent(file)) { [weak self] glyphs in
                guard let self = self, let view = pv.imageViews[b.id] else { done(out.joined(separator: "\n")); return }
                out.append("找到 \(glyphs.count) 行、\(glyphs.reduce(0) { $0 + $1.count }) 個字的位置")
                let size = view.bounds.size
                func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { self.convert(CGPoint(x: x * size.width, y: y * size.height), from: view) }
                self.beginImageTextSelection((pv, b), at: at(0.07, 0.15))
                if let sel = self.imageTextSel, let v = sel.view {
                    out.append("長按：選到「\(sel.text)」")
                    sel.extend(to: v.convert(at(0.62, 0.15), from: self))
                    out.append("拖到標題後面：「\(sel.text)」")
                    sel.extend(to: v.convert(at(0.45, 0.47), from: self))
                    out.append("再往下拖到第二行中間（跨行）：「\(sel.text.replacingOccurrences(of: "\n", with: "⏎"))」")
                    sel.extend(to: v.convert(at(0.62, 0.15), from: self))
                    self.imageTextPressing = false
                    self.setScrolling(true)
                    self.showImageTextPill()
                    out.append("放手：拷貝鈕 \(self.imageTextPill == nil ? "沒有" : "有")")
                } else {
                    out.append("長按沒有選到字")
                }
                done(out.joined(separator: "\n"))
            }
        }
    }

    /// 開始拖（或縮放）圖片：記下大部分畫在圖上的筆跡（至少六成在圖裡面；一組的整組一起看）
    func inkOnImageBegin(_ box: ImageBox) {
        inkOnImageCancel()
        inkCarried = nil
        guard let pv = imageEditor?.pageView else { return }
        let group = inkGroup(of: box, on: pv)
        // 卡片、縮小的照片沒有筆跡跟著，搬過之後時間也要重新算
        guard !group.isEmpty else { inkCarried = (pv.page.id, [box.id], [box.id: box.tie?.mine ?? []], 0, 0); return }
        inkFollowBegin(box, inkUnder(images: group, on: pv), ids: group.map(\.id), on: pv)
    }

    /// 開始跟著一個範圍動（圖片、文字方塊；v12.17.35 文字方塊也有）。found：底下的筆跡哪些跟著走（v12.20.0）
    func inkFollowBegin(_ box: ImageBox, _ found: InkFollow.Result, ids: [UUID], on pv: NotePageView) {
        inkOnImageCancel()
        let follow = found.follow
        inkCarried = (pv.page.id, ids, found.mine.mapValues { $0.map(\.key) }, follow.count, found.under.count - follow.count)
        guard !follow.isEmpty else { return }
        inkOnImage = (pv.page.id, follow.map(\.index), box, follow.reduce(CGRect.null) { $0.union($1.rect) })
    }

    /// 文字方塊在頁面上的範圍（頁面座標），包成 ImageBox 給跟著動的程式用
    func textInkFrame(_ tv: TextBoxView, on pv: NotePageView) -> ImageBox {
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let f = tv.convert(tv.bounds, to: pv)
        var b = ImageBox(file: "")
        b.x = f.minX / s; b.y = f.minY / s; b.width = f.width / s; b.height = f.height / s
        return b
    }

    /// 刪照片時：寫在上面的筆跡一起刪（跟照片同一步復原）；先寫好的留著（v12.20.0）
    private func removeInk(of images: [ImageBox], on pv: NotePageView) {
        let found = inkUnder(images: images, on: pv)
        let gone = found.follow
        if !gone.isEmpty {
            let full = pv.canvas.drawing
            pv.replaceSilently(full.removingStrokes(gone.map(\.index)), updateBaseline: true)
            if inkUndo == nil { inkUndo = (pv.page.id, full) }
        }
        let left = found.under.count - gone.count
        guard !found.under.isEmpty else { return }
        showMessage("trash", gone.isEmpty ? "照片刪掉了，本來就在那裡的 \(left) 筆筆跡留著"
            : "照片和寫在上面的 \(gone.count) 筆一起刪掉了" + (left > 0 ? "，本來就在那裡的 \(left) 筆留著" : "") + "。按復原 ↶ 放回來")
    }

    private func inkTransform(_ s: ImageBox, _ n: ImageBox) -> CGAffineTransform {
        let k = s.width > 0.001 ? n.width / s.width : 1
        return CGAffineTransform(translationX: n.x, y: n.y).scaledBy(x: k, y: k).translatedBy(x: -s.x, y: -s.y)
    }

    /// 拖曳中：那幾筆拿出來變成一張圖跟著動（整張畫布不用一直重畫）；放手：寫回新的位置
    func inkOnImageFollow(_ now: ImageBox, commit: Bool) {
        guard let ink = inkOnImage, let pv = pageViews[ink.pageID] else { return }
        let t = inkTransform(ink.start, now)
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        if !commit {
            if inkPreview == nil {
                let full = pv.canvas.drawing
                let (hidden, taken) = full.takingStrokes(ink.indices)     // v12.17.69：以前每一筆都把整頁重轉一次
                guard taken.count == ink.indices.count else { inkOnImage = nil; return }
                let d = PKDrawing(strokes: taken)
                let rect = ink.rect.insetBy(dx: -2, dy: -2)
                let base = inkPixels(pv) * 1.5                             // 留一點：拉大照片的時候不會糊（v12.20.0）
                // 最長邊不超過 4096 像素（v12.17.33：以前白板放大時倍數變 93、圖寬 16384 超過顯示卡上限，App 直接被關掉）
                let scale = max(0.05, min(base, 4096 / max(rect.width, rect.height, 1)))
                if SelfTest.scene != nil { print("筆跡預覽：範圍 \(rect)、倍數 \(scale)") }
                var image = UIImage()
                UITraitCollection(userInterfaceStyle: .light).performAsCurrent { image = d.image(from: rect, scale: scale) }
                inkBase = full
                if inkUndo == nil { inkUndo = (ink.pageID, full) }
                pv.replaceSilently(hidden, updateBaseline: false)
                let iv = UIImageView(image: image)
                iv.layer.anchorPoint = .zero
                pv.insertSubview(iv, aboveSubview: pv.canvas)
                inkPreview = iv
                inkPreviewRect = rect
                // 跟著走的亮起來（v12.20.0，使用者選的「時間加按鈕」：看得出來帶走了哪幾筆）
                let glowRect = rect.insetBy(dx: -glowRoom(pv), dy: -glowRoom(pv))
                let glow = inkGlow(taken, rect: glowRect, on: pv)
                pv.insertSubview(glow, belowSubview: iv)
                inkGlowView = glow
                inkGlowRect = glowRect
            }
            let r = inkPreviewRect.applying(t), g = inkGlowRect.applying(t)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            inkPreview?.bounds = CGRect(x: 0, y: 0, width: r.width * s, height: r.height * s)
            inkPreview?.layer.position = CGPoint(x: r.minX * s, y: r.minY * s)
            inkGlowView?.bounds = CGRect(x: 0, y: 0, width: g.width * s, height: g.height * s)
            inkGlowView?.layer.position = CGPoint(x: g.minX * s, y: g.minY * s)
            CATransaction.commit()
            return
        }
        guard let base = inkBase else { inkOnImage = nil; return }
        fadeInkGlow()
        pv.replaceSilently(base.movingStrokes(ink.indices, by: t), updateBaseline: true)
        let preview = inkPreview
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { preview?.removeFromSuperview() }   // 畫布畫好之前先蓋著，不閃
        inkPreview = nil
        inkBase = nil
        inkOnImage = nil
    }

    /// 沒放成（搬到別頁、拖回原位）：筆跡放回原本的地方
    func inkOnImageCancel() {
        if let base = inkBase, let ink = inkOnImage, let pv = pageViews[ink.pageID] {
            pv.putBack(base, updateBaseline: false)
        }
        fadeInkGlow()
        inkPreview?.removeFromSuperview()
        inkPreview = nil
        inkBase = nil
        inkOnImage = nil
    }

    /// 結束圖片選取：這段期間的改動合成一步復原
    func endImageSelection() {
        inkOnImageCancel()
        let inkU = inkUndo
        inkUndo = nil
        if SelfTest.scene != nil { print("結束圖片選取：筆跡復原紀錄 \(inkU == nil ? "沒有" : "有 \(inkU!.original.strokes.count) 筆")") }
        proxyGroup = nil
        inkCarried = nil
        inkChoiceTask?.cancel()
        groupOutline.path = nil
        groupStart = [:]
        if let editor = imageEditor {
            editor.removeFromSuperview()
            imageEditor = nil
        }
        guard let snap = imageSnapshot else { return }
        imageSnapshot = nil
        let now = model.images(of: snap.pageID)
        if !InkTie.alike(now, snap.images) || inkU != nil {
            let pageID = snap.pageID
            let old = snap.images
            history.registerUndo(withTarget: self) { notebook in
                notebook.restoreImages(pageID: pageID, to: old)
                if let u = inkU { notebook.restoreDrawing(pageID: u.pageID, to: u.original) }   // 跟著圖動的筆跡一起回去
            }
        }
    }

    func restoreImages(pageID: UUID, to images: [ImageBox]) {
        if let editor = imageEditor {
            editor.removeFromSuperview()
            imageEditor = nil
        }
        if let editor = shapeEditor, editor.hasImages {         // 選取框裡的圖片要變回去了：先收起來（v12.1）
            editor.removeFromSuperview()
            shapeEditor = nil
        }
        imageSnapshot = nil
        let current = model.images(of: pageID)
        // 收起來的小標籤要不見了（上一步、重做攤開）：剛放回外面的筆跡先排去存（v12.19.0）
        if current.contains(where: { $0.pack != nil }) || images.contains(where: { $0.pack != nil }) {
            closePeek(animated: false)
            pageViews[pageID]?.flush()
        }
        model.setImages(images, pageID: pageID, exact: true)
        pageViews[pageID]?.syncImages(images)
        history.registerUndo(withTarget: self) { notebook in
            notebook.restoreImages(pageID: pageID, to: current)
        }
        // 這一步復原／重做讓白板上的筆記本卡片不見了（v12.13.0）：說清楚，不然看起來像卡片自己消失。
        // 最常見：放了卡片之後一直在浮動視窗裡寫字，白板自己的「上一步」還停在「放卡片」，這時候在白板上兩指點一下就會收回卡片
        let lost = current.filter { old in old.link != nil && !old.isTag && !images.contains(where: { $0.id == old.id }) }
        if let first = lost.first {
            let name = first.caption ?? "筆記本"
            let undoing = history.isUndoing
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.showMessage("exclamationmark.triangle",
                                  undoing ? "這一步復原把卡片「\(name)」收回去了（筆記本還在）。要放回來：按重做 ↷，或三指點一下"
                                       : "這一步重做把卡片「\(name)」拿掉了（筆記本還在）。要放回來：按復原 ↶")
            }
        }
        var rect = CGRect.null
        for b in images where !current.contains(b) { rect = rect.union(CGRect(x: b.x, y: b.y, width: b.width, height: b.height)) }
        for b in current where !images.contains(b) { rect = rect.union(CGRect(x: b.x, y: b.y, width: b.width, height: b.height)) }
        reveal(pageID: pageID, pageRect: rect)
    }

    /// 貼上圖片：長按的位置，或目前這一頁的上方中間；太大會縮到頁寬的八成
    func pasteImage(_ image: UIImage, at viewPoint: CGPoint?, url: String? = nil) {
        var viewPoint = viewPoint
        if viewPoint == nil, isBoard { viewPoint = CGPoint(x: bounds.midX, y: bounds.midY) }   // 白板：沒指定位置就貼在畫面中間
        guard let pv = pasteTarget(viewPoint), let file = Store.saveImage(image, pageID: pv.page.id) else { return }
        placeImage(file: file, size: image.size, pageID: pv.page.id, center: viewPoint.map { pagePoint($0, on: pv) }, url: url)
    }

    /// 畫面上的一點 → 那一頁的頁面座標
    func pagePoint(_ p: CGPoint, on pv: NotePageView) -> CGPoint {
        let s = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
        let local = pv.convert(p, from: self)
        return CGPoint(x: local.x / s, y: local.y / s)
    }

    /// 要貼在哪一頁：那個位置底下的頁，沒有就是目前這一頁
    func pasteTarget(_ viewPoint: CGPoint?) -> NotePageView? {
        var target: NotePageView?
        if let vp = viewPoint {
            target = pageViews.values.first(where: { $0.bounds.contains($0.convert(vp, from: self)) })
        }
        if target == nil {
            let rows = model.notebook.rows
            if rows.indices.contains(focusRow), let rv = rowViews[rows[focusRow].id],
               rv.pages.indices.contains(rv.currentIndex) {
                target = pageViews[rv.pages[rv.currentIndex].id]
            }
        }
        return target
    }

    /// 存好的圖放到頁面上並選取它。center：圖的中心（頁面座標）；沒給就放在這一頁的上方中間
    func placeImage(file: String, size: CGSize, pageID id: UUID, center: CGPoint?, url: String? = nil) {
        let pv = pageViews[id]
        guard let spec = pv?.page.spec ?? model.page(id)?.spec else { return }
        let pw = spec.width
        let ph = spec.height
        var w = max(size.width, 1)
        var h = max(size.height, 1)
        // 太大會縮到頁寬、頁高的八成。
        // 白板（v12.11.1，使用者要求）：貼上來差不多 6 × 10 格（橫的圖 10 × 6），之後自己再拉大小；本來就比較小的圖不放大。
        // 以前是最多 480 × 640 點，每張圖貼上來大小差很多
        let flat = spec.flat == true
        let unit = PaperRenderer.gridUnit
        let boardW: CGFloat = (w >= h ? 10 : 6) * unit
        let boardH: CGFloat = (w >= h ? 6 : 10) * unit
        // 筆記本（v12.15.1，使用者：貼照片不要太大）：最寬半頁、最高四成頁高；本來就比較小的圖不放大
        let capW: CGFloat = flat ? min(pw * 0.8, boardW) : pw * 0.5
        let capH: CGFloat = flat ? min(ph * 0.8, boardH) : ph * 0.4
        if w > capW { h *= capW / w; w = capW }
        if h > capH { w *= capH / h; h = capH }
        var box = ImageBox(file: file)
        box.width = w
        box.height = h
        box.url = url
        if url != nil {                                        // 影片卡片：白板 8 格寬、筆記本 220 點寬
            var cw: CGFloat = flat ? 8 * unit : 220 * pageScaleFactor(spec)
            if h > w { cw *= max(w / h * 1.1, 0.5) }             // 直的影片（v12.17.80）：高度差不多就好
            h = h * cw / w
            w = cw
            box.width = w
            box.height = h
        }
        if let c = center {
            box.x = c.x - w / 2
            box.y = c.y - h / 2
        } else {
            box.x = (pw - w) / 2
            box.y = 40 * pageScaleFactor(spec)
        }
        box.x = min(max(box.x, 0), max(pw - w, 0))
        box.y = min(max(box.y, 0), max(ph - h, 0))
        endTextSelection()
        dismissShapeEditor()
        let before = model.images(of: id)
        guard let pv = pv else {                               // 那一頁已經捲走、拆掉了：只改資料（可以復原）
            setImagesRecorded(before + [box], pageID: id)
            return
        }
        model.setImages(before + [box], pageID: id)
        pv.syncImages(model.images(of: id))
        imageSnapshot = (id, before)
        selectImage(box, on: pv)
    }

    // 圖片工具列

    func copyImage(cut: Bool) {
        guard let editor = imageEditor, let pv = editor.pageView,
              let image = Store.loadImage(editor.box.file, pageID: pv.page.id) else { return }
        if !editor.box.isPlain {
            // v12.17.66：影片、HTML 卡片也整張拷貝（以前只剩一張圖，點了打不開）；圖另外放系統剪貼簿，可以貼到別的 App
            if let pack = editor.box.pack {                          // 收起來的（v12.19.0）：打的字可以直接貼到別的 App
                if !pack.words.isEmpty { UIPasteboard.general.string = pack.words }
            } else if editor.box.link == nil {
                UIPasteboard.general.image = image
            }
            // 白板上的書（卡片，v12.17.38）：剪貼簿放整張卡片，長按白板 →「貼上」還是同一張卡片
            Self.clipboard = []
            Self.textClipboard = nil
            Self.imageClipboard = nil
            Self.clipTexts = []
            Self.clipLinks = []
            Self.clipImages = [(editor.box, image)]
            Self.clipPage = pv.page.id
            Self.clipboardScale = pageScaleFactor(pv.page.spec)
            Self.ownPasteboardChange = UIPasteboard.general.changeCount   // 系統剪貼簿裡舊的東西不要搶先貼
            model.canPaste = true
            showMessage(cut ? "scissors" : "doc.on.doc", (cut ? "已剪下" : "已拷貝") + (editor.box.pack != nil ? "「\(editor.box.caption ?? "")」" : "卡片") + (editor.box.link != nil || editor.box.pack != nil ? "。到白板上長按 →「貼上」" : "。長按空白處 →「貼上」"))
            if cut { deleteImage(withInk: false, quiet: true) } else { endImageSelection() }
            return
        }
        Self.imageClipboard = image
        Self.clipboard = []
        Self.clearMixedClipboard()
        Self.textClipboard = nil
        UIPasteboard.general.image = image                      // 也能貼到別的 App
        Self.ownPasteboardChange = UIPasteboard.general.changeCount
        model.canPaste = true
        showMessage(cut ? "scissors" : "doc.on.doc", cut ? "已剪下" : "已拷貝")
        if cut { deleteImage(withInk: false) } else { endImageSelection() }
    }

    func duplicateImage() {
        guard let editor = imageEditor, let pv = editor.pageView else { return }
        var copy = editor.box
        copy.id = UUID()
        copy.tie = .now()
        copy.x += 20
        copy.y += 20
        var images = model.images(of: pv.page.id)
        // 一組（v12.17.12）：整組一起複製，變成新的一組
        if let gid = editor.box.groupID {
            let newGroup = UUID()
            copy.groupID = newGroup
            for m in images where m.groupID == gid && m.id != editor.box.id {
                var c = m
                c.id = UUID()
                c.tie = .now()
                c.groupID = newGroup
                c.x += 20
                c.y += 20
                images.append(c)
            }
        }
        images.append(copy)
        model.setImages(images, pageID: pv.page.id)
        pv.syncImages(images)
        editor.removeFromSuperview()
        imageEditor = nil
        let newEditor = ImageEditorView(box: copy, pageView: pv, host: self)
        pv.addSubview(newEditor)
        imageEditor = newEditor
        refreshInkChoice()
    }

    /// 圖片工具列的鎖頭：固定／解開
    /// 圖片縮成小圖（v12.8.3）：頁面上只留一個小縮圖，點了彈出大圖
    func miniImage() {
        guard let editor = imageEditor, let pv = editor.pageView else { return }
        var box = editor.box
        setTies(settled(texts: [], images: model.images(of: pv.page.id).filter { $0.id == box.id }, on: pv.page.id), on: pv.page.id)   // 上面的筆跡先記好（v12.20.0）
        box.mini = true
        imageEdited(box, commit: true)
        endImageSelection()
        showMessage("arrow.down.right.and.arrow.up.left", "縮成小圖了，點一下就會彈出大圖")
    }

    /// 小圖放回原本的大小
    func expandMiniImage(_ id: UUID, pageID: UUID) {
        guard !readOnly, let pv = pageViews[pageID] else { return }
        var images = model.images(of: pageID)
        guard let i = images.firstIndex(where: { $0.id == id }) else { return }
        let ids = Set(miniMembers(images[i], pageID: pageID).map(\.id))     // 整組縮的：整組放回去（v12.17.85）
        for j in images.indices where ids.contains(images[j].id) {
            images[j].mini = nil
            images[j].miniPart = nil
            if let t = images[j].tie { images[j].tie = .now(t.mine ?? []) }     // 縮小的時候寫在這裡的不算（v12.20.0）
        }
        setImagesRecorded(images, pageID: pageID)
        pv.syncImages(images)
    }

    // MARK: 小圖點開：彈出大圖（v12.8.3）

    private var imageViewer: UIView?

    func showImageViewer(_ box: ImageBox, on pv: NotePageView) {
        imageViewer?.removeFromSuperview()
        let members = miniMembers(box, pageID: pv.page.id)
        let group = members.count > 1
        let content: UIView, contentSize: CGSize, start: CGRect
        if group {
            // 整組的大圖（v12.17.85）：照原本的樣子接起來；先放頁面上那張小的，清楚的在背景讀好再換
            let u = members.reduce(CGRect.null) { $0.union(CGRect(x: $1.x, y: $1.y, width: $1.width, height: $1.height)) }
            guard u.width > 0, u.height > 0 else { return }
            content = UIView(frame: CGRect(origin: .zero, size: u.size))
            contentSize = u.size
            var from = CGRect.null
            for m in members {
                let part = UIImageView(frame: CGRect(x: m.x - u.minX, y: m.y - u.minY, width: m.width, height: m.height))
                part.contentMode = .scaleToFill
                part.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleWidth, .flexibleTopMargin, .flexibleBottomMargin, .flexibleHeight]
                content.addSubview(part)
                if let thumb = pv.imageViews[m.id] {
                    part.image = thumb.image
                    from = from.union(thumb.convert(thumb.bounds, to: self))
                }
                ImageDisplay.show(m, pageID: pv.page.id, in: part, size: 2048)
            }
            guard !from.isNull else { return }
            start = from
        } else {
            guard let image = Store.loadImage(box.file, pageID: pv.page.id), let thumb = pv.imageViews[box.id] else { return }
            let single = UIImageView(image: image)
            single.contentMode = .scaleAspectFit
            content = single
            contentSize = image.size
            start = thumb.convert(thumb.bounds, to: self)
        }
        let overlay = UIView(frame: bounds)
        overlay.backgroundColor = UIColor(white: 0, alpha: 0)
        let iv = content
        iv.clipsToBounds = true
        iv.layer.cornerRadius = 8
        overlay.addSubview(iv)
        // 兩指放大、放大之後一指移動（v12.17.85：一組常常很長，整張放進畫面字會太小）
        overlay.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(imageViewerPinched(_:))))
        let drag = UIPanGestureRecognizer(target: self, action: #selector(imageViewerDragged(_:)))
        drag.maximumNumberOfTouches = 1
        overlay.addGestureRecognizer(drag)
        // 下面兩個按鈕：放回原本的大小、關閉
        let bar = UIStackView()
        bar.axis = .horizontal
        bar.spacing = 12
        func button(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> UIButton {
            var config = UIButton.Configuration.filled()
            config.title = title
            config.image = UIImage(systemName: symbol)
            config.imagePadding = 6
            config.cornerStyle = .capsule
            config.baseBackgroundColor = UIColor(white: 0.2, alpha: 0.95)
            config.baseForegroundColor = UIColor.white
            let b = UIButton(configuration: config)
            b.addAction(UIAction { _ in action() }, for: .touchUpInside)
            return b
        }
        let pageID = pv.page.id
        let id = box.id
        if !readOnly {
            bar.addArrangedSubview(button("放回原本的大小", "arrow.up.left.and.arrow.down.right") { [weak self] in
                self?.closeImageViewer(to: nil)
                self?.expandMiniImage(id, pageID: pageID)
            })
        }
        bar.addArrangedSubview(button("關閉", "xmark") { [weak self] in
            self?.closeImageViewer(to: start)
        })
        overlay.addSubview(bar)
        let size = bar.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        bar.frame = CGRect(x: (bounds.width - size.width) / 2, y: bounds.height - size.height - 40,
                           width: size.width, height: size.height)
        let tap = UITapGestureRecognizer(target: self, action: #selector(imageViewerTapped(_:)))
        overlay.addGestureRecognizer(tap)
        addSubview(overlay)
        imageViewer = overlay
        viewerStart = start
        // 從小圖的位置彈出來
        let maxW = bounds.width * 0.86
        let maxH = (bounds.height - topReserved) * 0.78
        let k = min(maxW / max(contentSize.width, 1), maxH / max(contentSize.height, 1))
        let w = contentSize.width * k
        let h = contentSize.height * k
        let target = CGRect(x: (bounds.width - w) / 2, y: topReserved + (bounds.height - topReserved - h) / 2 - 20,
                            width: w, height: h)
        iv.frame = start
        bar.alpha = 0
        UIView.animate(withDuration: 0.42, delay: 0, usingSpringWithDamping: 0.78, initialSpringVelocity: 0.2,
                       options: [], animations: {
            iv.frame = target
            overlay.backgroundColor = UIColor(white: 0, alpha: 0.72)
            bar.alpha = 1
        }, completion: nil)
        imageViewerImage = iv
    }

    private var viewerStart: CGRect = .zero
    private weak var imageViewerImage: UIView?

    @objc private func imageViewerPinched(_ g: UIPinchGestureRecognizer) {
        guard let iv = imageViewerImage, let overlay = imageViewer else { return }
        if g.state == .began || g.state == .changed {
            let old = iv.transform.a
            let f = min(max(old * g.scale, 0.8), 6) / max(old, 0.01)
            g.scale = 1
            let c = g.location(in: overlay)
            let p = CGPoint(x: c.x - iv.center.x, y: c.y - iv.center.y)          // 兩指中間的那一點不動
            iv.transform = iv.transform.concatenating(CGAffineTransform(translationX: -p.x, y: -p.y))
                .concatenating(CGAffineTransform(scaleX: f, y: f)).concatenating(CGAffineTransform(translationX: p.x, y: p.y))
        } else {
            settleImageViewer()
        }
    }

    @objc private func imageViewerDragged(_ g: UIPanGestureRecognizer) {
        guard let iv = imageViewerImage, let overlay = imageViewer, iv.transform.a > 1.01 else { return }
        if g.state == .began || g.state == .changed {
            let d = g.translation(in: overlay)
            g.setTranslation(.zero, in: overlay)
            iv.transform = iv.transform.concatenating(CGAffineTransform(translationX: d.x, y: d.y))
        } else {
            settleImageViewer()
        }
    }

    /// 放手：比原本小就彈回原本；拖過頭就回到邊邊
    private func settleImageViewer() {
        guard let iv = imageViewerImage, let overlay = imageViewer else { return }
        var t = iv.transform
        if t.a <= 1.01 {
            t = .identity
        } else {
            let slackX = max(0, (iv.bounds.width * t.a - overlay.bounds.width * 0.86) / 2)
            let slackY = max(0, (iv.bounds.height * t.a - overlay.bounds.height * 0.7) / 2)
            t.tx = min(max(t.tx, -slackX), slackX)
            t.ty = min(max(t.ty, -slackY), slackY)
        }
        guard t != iv.transform else { return }
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { iv.transform = t }
    }

    /// 點大圖外面的暗處：收回小圖（點在大圖上不動）
    @objc private func imageViewerTapped(_ g: UITapGestureRecognizer) {
        guard let iv = imageViewerImage else { return }
        if !iv.bounds.contains(g.location(in: iv)) { closeImageViewer(to: viewerStart) }
    }

    /// 收回：縮回小圖的位置再消失（to = nil：直接淡出）
    private func closeImageViewer(to rect: CGRect?) {
        guard let overlay = imageViewer, let iv = imageViewerImage else { return }
        imageViewer = nil
        UIView.animate(withDuration: 0.28, delay: 0, options: [.curveEaseIn], animations: {
            if let r = rect { iv.transform = .identity; iv.frame = r } else { iv.alpha = 0 }
            overlay.backgroundColor = UIColor(white: 0, alpha: 0)
            for v in overlay.subviews where v !== iv { v.alpha = 0 }
        }, completion: { _ in
            overlay.removeFromSuperview()
        })
    }

    func toggleImageLock() {
        guard let editor = imageEditor else { return }
        var box = editor.box
        box.locked = box.isLocked ? nil : true
        editor.update(box)
        imageEdited(box, commit: true)
        refreshInkChoice()                                     // 固定住就不會動：「筆跡」那一顆收起來（v12.20.0）
        showMessage(box.isLocked ? "lock.fill" : "lock.open", box.isLocked ? "已固定圖片" : "已解開固定")
    }

    func toggleImageLayer() {
        guard let editor = imageEditor else { return }
        var box = editor.box
        box.above.toggle()
        editor.update(box)
        imageEdited(box, commit: true)
        showMessage(box.above ? "square.3.layers.3d.top.filled" : "square.3.layers.3d.bottom.filled",
                    box.above ? "放到筆跡上面" : "放到筆跡下面")
    }

    /// withInk：畫在圖上的筆跡一起刪（v12.17.35，使用者：刪圖片通常筆跡要一起刪）；剪下不刪（筆跡沒跟著拷貝）
    func deleteImage(withInk: Bool = true, quiet: Bool = false) {
        guard let editor = imageEditor, let pv = editor.pageView else { return }
        let wasCard = editor.box.link != nil
        let wasTag = editor.box.isTag
        let b = editor.box
        if withInk, b.holdsInk, inkUndo == nil || inkUndo?.pageID == pv.page.id {
            inkOnImageCancel()
            removeInk(of: model.images(of: pv.page.id).filter { $0.id == b.id }, on: pv)
        }
        var images = model.images(of: pv.page.id)
        images.removeAll { $0.id == editor.box.id }
        model.setImages(images, pageID: pv.page.id)
        pv.syncImages(images)
        endImageSelection()
        if b.pack != nil, !quiet {
            showMessage("trash", "「\(b.caption ?? "")」連裡面的東西一起刪掉了。按復原 ↶ 放回來")
        }
        if wasCard, !quiet {                                   // 卡片（v12.13.0）：只是拿掉卡片，筆記本沒有刪
            showMessage("trash", wasTag ? "名稱拿掉了，子白板還在（首頁長按這張白板 →「白板裡的檔案」）。按復原 ↶ 放回來"
                                        : "卡片拿掉了，筆記本還在。按復原 ↶ 放回來；或長按白板 →「匯入現有的」再放一張")
        }
    }

    // MARK: 版面

    override func layoutSubviews() {
        super.layoutSubviews()
        outer.frame = bounds
        // 剛打開、換到這一張：左下、右下那幾顆直接放好，不要跟著換頁的動畫滑過來（v12.19.0）
        if CACurrentMediaTime() - shownAt < 0.6 { UIView.performWithoutAnimation { layoutBoardHUD() } } else { layoutBoardHUD() }
        guard bounds.width > 0, abs(bounds.width - lastWidth) > 0.5 else { return }
        let first = lastWidth == 0
        lastWidth = bounds.width
        closePeek(animated: false)
        // v12.10：寬度變了（轉向、分割畫面、滑去別的 App 時系統用別的大小拍縮圖）會整份重排。
        // 以前重排後捲動位置的數字不變，但每一頁的高度變了，回來就停在別頁（使用者：滑去別的 App 再回來，從第三頁跳回第二頁）。
        // 現在先記住「畫面最上面是哪一列的幾分之幾」，重排後回到同一個地方
        var anchor: (row: UUID, fraction: CGFloat)?
        if !first, !isBoard {
            let top = outer.contentOffset.y
            for row in model.notebook.rows {
                guard let f = rowViews[row.id]?.frame, f.height > 0 else { continue }
                if f.maxY > top {
                    anchor = (row.id, (top - f.minY) / f.height)
                    break
                }
            }
        }
        layoutDocument()
        if let a = anchor, let f = rowViews[a.row]?.frame {
            let maxY = max(0, outer.contentSize.height + outer.contentInset.bottom - outer.bounds.height)
            outer.contentOffset.y = min(max(f.minY + a.fraction * f.height, 0), maxY)
        }
        for rv in rowViews.values where !rv.ranges.isEmpty {
            if first { rv.currentIndex = rv.mainIndex }
            let inPage = rv.currentIndex == rv.mainIndex ? sharedInPageX : 0
            rv.contentOffset.x = rv.offsetFor(rv.currentIndex, inPage: inPage)
        }
        Task { @MainActor [weak self] in
            if first { self?.restoreLastPosition() }       // 打開筆記本：回到上次看到的那一頁
            self?.updateLoadedPages()
            self?.updateFocus(force: true)
        }
    }

    // MARK: 歷史版本

    /// 自動保存（變更範本前、刪除頁面前）：兩分鐘內同一種原因已經存過就不再存
    /// （連續刪好幾頁時，保留的是刪第一頁之前的樣子）
    func autoSnapshot(reason: String) {
        let id = model.meta.id
        if let last = Store.snapshots(id).first(where: { !$0.manual }),
           last.reason.contains(reason), Date().timeIntervalSince(last.date) < 120 { return }
        flushAll()
        if sameAsLatest(addReason: reason) { return }
        Store.makeSnapshot(model.wholeNotebook, id: id, manual: false, reason: reason)
    }

    /// 有打開筆記本的那天，第一次打開時存一份（等於上一次用完的樣子）；內容沒變就不存
    /// v12.17.69：在背景做（以前打開時在主執行緒把整本的筆跡檔讀一遍、再一個一個複製，每天第一次打開會停住）
    private func dailySnapshotIfNeeded() {
        guard !Store.snapshotCheckedToday(model.meta.id) else { return }
        Store.dailySnapshotLater(model.wholeNotebook, id: model.meta.id)
    }

    /// 內容跟最新一份歷史版本一樣：不重複存。addReason 有值時，在那一份（自動保存）的原因後面補上這次的原因
    private func sameAsLatest(addReason: String?) -> Bool {
        let id = model.meta.id
        guard let latest = Store.snapshots(id).first, let saved = latest.fingerprint,
              saved == Store.fingerprint(model.wholeNotebook, id: id) else { return false }
        if let reason = addReason, !latest.manual, !latest.reason.contains(reason) {
            var updated = latest
            updated.reason += "、" + reason
            Store.updateSnapshot(updated, notebook: id)
        }
        return true
    }

    func manualSnapshot() {
        flushAll()
        guard Store.makeSnapshot(model.wholeNotebook, id: model.meta.id, manual: true, reason: "手動保存") != nil else {
            showMessage("exclamationmark.triangle", "沒有保存成功（iPad 空間不夠？）")
            return
        }
        showMessage("clock.arrow.circlepath", "已保存目前版本")
    }

    /// 恢復歷史版本：先把目前的樣子存一份「恢復前」，再整本換掉；backup = false：反悔時用，不另外存
    func restoreSnapshot(_ snapshot: SnapshotInfo, backup: Bool = true) {
        hideRegret()
        if cropMode { setCropMode(false) }
        endTextSelection()
        dismissShapeEditor()
        hideTapeDelete()
        flushAll()
        let id = model.meta.id
        // 分冊（v12.17.69）：歷史版本存的是整本。那個版本裡沒有這一章就不要恢復（會連大本一起換掉，這個視窗又沒東西可以看）
        if let ref = model.chapter {
            guard let old = Store.snapshotNotebook(snapshot, notebook: id), Chapters.subset(old, ref) != nil else {
                showMessage("exclamationmark.triangle", "那個版本裡沒有這一章，請到整本裡恢復")
                return
            }
        }
        // 先不清舊的自動保存：要恢復的那一份可能剛好是最舊的
        // v12.17.69：存的是整本（分冊以前只存到這一章）；存不起來就不恢復，免得現在的樣子回不去
        var backupInfo: SnapshotInfo?
        if backup {
            backupInfo = Store.makeSnapshot(model.wholeNotebook, id: id, manual: false, reason: "恢復前", trim: false)
            guard backupInfo != nil else {
                showMessage("exclamationmark.triangle", "空間不夠，沒辦法先留一份現在的樣子，所以沒有恢復")
                return
            }
        }
        overviewCache = nil                                    // 白板縮放時墊的低解析度圖：內容整個換了
        // 不存檔地拿掉所有頁面（不然會把現在的筆跡寫回去）
        for (_, pv) in pageViews {
            pv.discard()
            toolPicker.removeObserver(pv.canvas)
            pv.removeFromSuperview()
        }
        pageViews = [:]
        guard let whole = Store.restoreSnapshot(snapshot, notebook: id) else {
            rebuild()
            updateLoadedPages()
            showMessage("exclamationmark.triangle", "恢復失敗，現在的內容沒有動")
            return
        }
        if model.chapter != nil { model.reloadFromDisk() } else { model.notebook = whole }   // 分冊：只拿這一章（v12.17.69）
        let data = model.notebook
        clearHistory()
        revealedTapes = []
        rebuild()
        for row in data.rows { rowViews[row.id]?.currentIndex = row.mainIndex }   // 每一列先回到主頁
        layoutDocument()
        if let pid = data.lastPage, let loc = model.location(of: pid) {
            jump(toRow: loc.row, page: loc.page)
        } else {
            jump(toRow: 0, page: data.rows.first?.mainIndex ?? 0)
        }
        savedLastPage = data.lastPage
        updateLoadedPages()
        updateFocus(force: true)
        Store.trimAutoSnapshots(id, protecting: snapshot.id)
        if let b = backupInfo {
            showRegret(b, restoredTitle: snapshot.displayTitle)
        } else {
            showMessage("arrow.uturn.backward", "已回到恢復之前")
        }
    }

    // MARK: 恢復後的「反悔」（倒數 10 秒）

    private let regretBar = UIView()
    private let regretLabel = UILabel()
    private let regretButton = UIButton(type: .system)
    private var regretSnapshot: SnapshotInfo?
    private var regretCount = 0
    private var regretToken = 0

    private func setUpRegretBar() {
        regretBar.backgroundColor = UIColor(white: 0.14, alpha: 0.96)
        regretBar.layer.cornerRadius = 26
        regretBar.layer.shadowColor = UIColor.black.cgColor
        regretBar.layer.shadowOpacity = 0.3
        regretBar.layer.shadowRadius = 8
        regretLabel.textColor = .white
        regretLabel.font = UIFont.systemFont(ofSize: 15, weight: .medium)
        regretLabel.lineBreakMode = .byTruncatingMiddle
        regretBar.addSubview(regretLabel)
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = .systemOrange
        config.baseForegroundColor = .white
        config.cornerStyle = .capsule
        regretButton.configuration = config
        regretButton.addAction(UIAction { [weak self] _ in self?.undoRestore() }, for: .touchUpInside)
        regretBar.addSubview(regretButton)
        regretBar.isHidden = true
        addSubview(regretBar)
    }

    private func showRegret(_ backup: SnapshotInfo, restoredTitle: String) {
        if regretBar.superview == nil { setUpRegretBar() }
        regretSnapshot = backup
        regretCount = 10
        regretToken += 1
        regretLabel.text = "已恢復到「\(restoredTitle)」"
        updateRegretButton()
        let w: CGFloat = min(460, bounds.width - 40)
        let h: CGFloat = 52
        regretBar.frame = CGRect(x: (bounds.width - w) / 2, y: bounds.height - safeAreaInsets.bottom - h - 24, width: w, height: h)
        regretButton.frame = CGRect(x: w - 132, y: 7, width: 124, height: 38)
        regretLabel.frame = CGRect(x: 20, y: 0, width: w - 160, height: h)
        regretBar.isHidden = false
        bringSubviewToFront(regretBar)
        scheduleRegretTick(regretToken)
    }

    private func updateRegretButton() {
        regretButton.configuration?.title = "反悔（\(regretCount)）"
    }

    private func scheduleRegretTick(_ token: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self = self, self.regretToken == token, self.regretSnapshot != nil else { return }
            self.regretCount -= 1
            if self.regretCount <= 0 {
                self.hideRegret()
            } else {
                self.updateRegretButton()
                self.scheduleRegretTick(token)
            }
        }
    }

    private func hideRegret() {
        regretToken += 1
        regretSnapshot = nil
        regretBar.isHidden = true
    }

    /// 反悔：回到恢復之前（用剛剛自動存的「恢復前」），那一份用完就刪掉
    private func undoRestore() {
        guard let backup = regretSnapshot else { return }
        hideRegret()
        restoreSnapshot(backup, backup: false)
        Store.deleteSnapshot(backup, notebook: model.meta.id)
    }

    // MARK: 上次看到的位置

    private var positionRestored = false     // 回到上次位置之前，不記錄目前頁（避免先被第一頁蓋掉）
    var isReady: Bool { positionRestored }   // 打開好了（Claude 連線叫 iPad 打開某本、再跳到某處時要等；v12.17.69）
    private var savedLastPage: UUID?

    private func restoreLastPosition() {
        defer {
            positionRestored = true
            dailySnapshotIfNeeded()                        // 每天第一次打開：存一份歷史版本
            SelfTest.notebookOpened(self)                  // 自動測試的場景才會做事
            if isBoard { refreshCardCovers() }             // 白板上的卡片：封面換成最新的（v12.12.2）
            dressOldHTMLCards()                            // 以前貼的 HTML 卡片補上名片（v12.17.81）
            if model.meta.draftOf != nil { Drafts.drawerDoc = self }   // 抽屜裡的隨手記（v12.16.0）
        }
        if isBoard {
            restoreBoardView()                                 // 白板：回到上次的位置和縮放
            return
        }
        guard let pid = model.notebook.lastPage, let loc = model.location(of: pid) else { return }
        savedLastPage = pid
        jump(toRow: loc.row, page: loc.page)
    }

    // MARK: 白板的位置和縮放（v12.3）：每張白板各自記在 UserDefaults 的 boardView.<編號>（縮放、左上角在白板上的位置）

    private var boardViewKey: String { "boardView." + model.meta.id.uuidString }

    private func saveBoardView() {
        guard let row = model.notebook.rows.first, let rv = rowViews[row.id], rv.ranges.indices.contains(0) else { return }
        guard bounds.width > 50, bounds.height > 50 else { return }   // 畫面正在收起來（大小不正常）：不要把錯的位置存進去（v12.12.3）
        let s = max(scale, 0.0001)
        let x = (rv.contentOffset.x - rv.ranges[0].lo) / s
        let y = outer.contentOffset.y / s
        UserDefaults.standard.set([Double(zoom), Double(x), Double(y)], forKey: boardViewKey)
    }

    private func restoreBoardView() {
        guard let row = model.notebook.rows.first, let page = row.pages.first, let rv = rowViews[row.id] else { return }
        var z = clampZoom(boardZoom100)                        // 第一次打開：100%，在白板的正中間
        let s100 = baseScale * z
        var x: CGFloat = max(0, page.spec.width / 2 - bounds.width / max(s100, 0.0001) / 2)
        var y: CGFloat = max(0, page.spec.height / 2 - bounds.height / max(s100, 0.0001) / 2)
        if let saved = UserDefaults.standard.array(forKey: boardViewKey) as? [Double], saved.count == 3 {
            z = clampZoom(CGFloat(saved[0]))
            x = CGFloat(saved[1])
            y = CGFloat(saved[2])
        } else if let saved = UserDefaults.standard.array(forKey: boardViewKey) as? [Double], saved.count == 4 {
            // 剛收進來的子白板（v12.18.0；BoardStash.swift）：記的是那一坨在哪裡，第一次打開剛好整坨看得到（最大 100%）
            let r = CGRect(x: saved[0], y: saved[1], width: saved[2], height: saved[3])
            let fit = min(bounds.width / max(r.width * 1.12, 1), bounds.height / max(r.height * 1.12, 1))
            z = clampZoom(min(fit / max(baseScale, 0.0001), boardZoom100))
            let s = max(baseScale * z, 0.0001)
            x = max(0, r.midX - bounds.width / s / 2)
            y = max(0, r.midY - bounds.height / s / 2)
        }
        zoom = z
        layoutDocument()
        let s = scale
        if rv.ranges.indices.contains(0) {
            let r = rv.ranges[0]
            rv.contentOffset.x = min(max(r.lo + x * s, r.lo), r.hi)
        }
        outer.contentOffset.y = clampOuterY(y * s)
        finishZoom()
        updateBoardWindow(force: true)
    }

    // MARK: 白板左下角：位置預覽、百分比、鎖定縮放；位置條（v12.6）

    private let hud = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
    private let mapButton = UIButton(type: .system)
    // v12.15.0（使用者要求，照 GUGA）：位置預覽的按鈕改到右下角；左下角第一顆換成「收起視窗」（有浮動視窗時才出現）
    private let mapHUD = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
    private let windowsButton = UIButton(type: .system)
    /// 白板上開著幾個浮動視窗、是不是都收起來了（NotebookEditorView 告訴它）
    var boardWindowCount = 0 {
        didSet {
            guard boardWindowCount != oldValue else { return }
            // 第一個視窗打開、最後一個關掉：那一排慢慢變長、變短（v12.17.85；以前百分比、鎖頭突然往旁邊跳）
            moveBoardHUD(animated: oldValue == 0 || boardWindowCount == 0) { [self] in layoutBoardHUD() }
        }
    }
    var boardWindowsTucked = false {
        didSet { if boardWindowsTucked != oldValue { refreshWindowsButton() } }
    }
    var onToggleWindows: (() -> Void)?
    private var windowsTuckTurn = 0

    /// 視窗收起來時要縮進去的地方：左下角那一排第一顆的中心（螢幕座標）。收著的時候那一排一定在最左邊，分屏也一樣
    var windowsTuckPoint: CGPoint {
        convert(CGPoint(x: hud.frame.minX - boardLeftInset + 31, y: hud.frame.midY), to: nil)
    }

    /// 左下角那一排換位置、變長變短：跟視窗一起動（v12.17.85）
    func moveBoardHUD(animated: Bool, _ change: @escaping () -> Void) {
        guard animated, window != nil else { return change() }
        UIView.animate(withDuration: 0.36 * WindowTuck.slow, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction], animations: change)
    }

    /// 視窗收好、拿出來：換那顆的圖。收進來的那一下（視窗到了）按鈕彈一下
    func setWindowsTucked(_ on: Bool, animated: Bool) {
        windowsTuckTurn += 1
        guard animated, on != boardWindowsTucked else { boardWindowsTucked = on; return }
        let mine = windowsTuckTurn
        DispatchQueue.main.asyncAfter(deadline: .now() + (on ? 0.16 : 0) * WindowTuck.slow) { [weak self] in
            guard let self, self.windowsTuckTurn == mine else { return }     // 這中間又按了一次
            UIView.transition(with: self.windowsButton, duration: 0.16 * WindowTuck.slow, options: [.transitionCrossDissolve, .allowUserInteraction]) {
                self.boardWindowsTucked = on
            }
            let pop = CAKeyframeAnimation(keyPath: "transform.scale")
            pop.values = [1, on ? 1.22 : 0.86, 1]
            pop.keyTimes = [0, 0.4, 1]
            pop.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
            pop.duration = 0.26 * WindowTuck.slow
            self.windowsButton.layer.add(pop, forKey: "pop")
        }
    }

    private func refreshWindowsButton() {
        let config = UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
        windowsButton.setImage(UIImage(systemName: boardWindowsTucked ? "rectangle.on.rectangle" : "rectangle.dashed",
                                       withConfiguration: config), for: .normal)
        windowsButton.tintColor = boardWindowsTucked ? UIColor.systemOrange : UIColor.label
    }

    @objc private func windowsTapped() {
        onToggleWindows?()
    }
    private let percentButton = UIButton(type: .system)
    private let lockButton = UIButton(type: .system)
    private let minimap = UIView()
    private let minimapImage = UIImageView()
    private let minimapFrame = CAShapeLayer()
    private let vBar = UIView()                               // 右邊的位置條（上下）
    private let hBar = UIView()                               // 下面的位置條（左右）
    private var barsLastMove: CFTimeInterval = 0
    private var barsHideScheduled = false
    private var shownPercent = -1

    /// 白板鋪到工具列下面（v12.8）：上面這一段被工具列蓋住，工具列、提示要放在它下面
    var topReserved: CGFloat {
        guard isBoard else { return 0 }
        if topBarHeight > 0 { return (window?.safeAreaInsets.top ?? 24) + topBarHeight }   // 狀態列＋上面兩排（SwiftUI 量好告訴我）
        return max(safeAreaInsets.top, (window?.safeAreaInsets.top ?? 24) + 104)   // 還不知道：分頁（44）＋工具那一排（58）
    }

    /// 上面分頁＋工具那兩排的高度（v12.8.8：編輯畫面量好傳進來）
    var topBarHeight: CGFloat = 0

    /// 白板（v12.8.8）：白板鋪到上面兩排的底下，那一塊的觸控不要收，交給上面的按鈕。
    /// 以前（v12.8.4 起上面兩排改成 SwiftUI 自己排）白板的點一下、長按等手勢會先搶走觸控，工具列點不了
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if isBoard, point.y < topReserved { return false }
        return super.point(inside: point, with: event)
    }

    private var zoomLockKey: String { "boardLock." + model.meta.id.uuidString }
    /// 鎖定縮放：只能平移，不能縮放（每張白板各自記住）
    private var zoomLocked: Bool {
        get { UserDefaults.standard.bool(forKey: zoomLockKey) }
        set { UserDefaults.standard.set(newValue, forKey: zoomLockKey) }
    }

    /// 給白板的設定面板用的開關（v12.9.2）：跟左下角的鎖頭同一個設定
    var zoomLockSetting: Bool {
        get { zoomLocked }
        set {
            zoomLocked = newValue
            pinchGesture?.isEnabled = !newValue
            refreshLockButton()
        }
    }

    private func setUpBoardHUD() {
        guard hud.superview == nil else { return }
        hud.layer.cornerRadius = 24
        hud.clipsToBounds = true
        let config = UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
        mapButton.setImage(UIImage(systemName: "map", withConfiguration: config), for: .normal)
        mapButton.addTarget(self, action: #selector(toggleMinimap), for: .touchUpInside)
        percentButton.titleLabel?.font = UIFont.monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
        percentButton.addTarget(self, action: #selector(percentTapped), for: .touchUpInside)
        lockButton.addTarget(self, action: #selector(lockTapped), for: .touchUpInside)
        windowsButton.addTarget(self, action: #selector(windowsTapped), for: .touchUpInside)
        refreshWindowsButton()
        for b in [windowsButton, percentButton, lockButton] {
            b.tintColor = UIColor.label
            hud.contentView.addSubview(b)
        }
        windowsButton.tintColor = UIColor.label
        addSubview(hud)
        mapHUD.layer.cornerRadius = 24
        mapHUD.clipsToBounds = true
        mapButton.tintColor = UIColor.label
        mapHUD.contentView.addSubview(mapButton)
        addSubview(mapHUD)
        // 位置預覽
        minimap.backgroundColor = UIColor(white: 0.12, alpha: 0.95)
        minimap.layer.cornerRadius = 12
        minimap.layer.borderColor = UIColor(white: 1, alpha: 0.25).cgColor
        minimap.layer.borderWidth = 1
        minimap.clipsToBounds = true
        minimap.isHidden = true
        minimapImage.contentMode = .scaleToFill
        minimap.addSubview(minimapImage)
        minimapFrame.fillColor = UIColor.systemOrange.withAlphaComponent(0.15).cgColor
        minimapFrame.strokeColor = UIColor.systemOrange.cgColor
        minimapFrame.lineWidth = 2
        minimap.layer.addSublayer(minimapFrame)
        let drag = UILongPressGestureRecognizer(target: self, action: #selector(minimapTouched(_:)))
        drag.minimumPressDuration = 0
        minimap.addGestureRecognizer(drag)
        addSubview(minimap)
        // 位置條
        for bar in [vBar, hBar] {
            bar.backgroundColor = UIColor(white: 0.85, alpha: 0.7)
            bar.layer.cornerRadius = 2.5
            bar.alpha = 0
            bar.isUserInteractionEnabled = false
            addSubview(bar)
        }
        pinchGesture?.isEnabled = !zoomLocked
        refreshLockButton()
        // 白板的手勢分工（v12.8.5）：一根手指＝捲動；兩根手指＝縮放（縮放時跟著兩指中心移動）。
        // 以前兩根手指也會被捲動接走，縮放常常變成移動。v12.8.6 拿掉單純的雙指移動（使用者用不到，還可能讓縮放一開始先動一下）
        outer.panGestureRecognizer.maximumNumberOfTouches = 1
        for rv in rowViews.values { rv.panGestureRecognizer.maximumNumberOfTouches = 1 }
        pinchGesture?.delegate = self
        // 區塊：用 Pencil 拉方框（只有按了「新區塊」之後才開）
        framePan.addTarget(self, action: #selector(handleFramePan(_:)))
        framePan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        framePan.isEnabled = false
        addGestureRecognizer(framePan)
        framePreview.fillColor = UIColor.systemBlue.withAlphaComponent(0.08).cgColor
        framePreview.strokeColor = UIColor.systemBlue.cgColor
        framePreview.lineWidth = 2
        framePreview.lineDashPattern = [8, 6]
        layer.addSublayer(framePreview)
        setUpFrameBar()
        setUpFrameBodyPress()
        layoutBoardHUD()
        updateBoardHUD()
    }

    private func refreshLockButton() {
        let config = UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
        lockButton.setImage(UIImage(systemName: zoomLocked ? "lock.fill" : "lock.open", withConfiguration: config), for: .normal)
        lockButton.tintColor = zoomLocked ? UIColor.systemOrange : UIColor.label
        // 筆記本左下角的鎖頭（v12.9.1）
        let small = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        pageLockButton.setImage(UIImage(systemName: zoomLocked ? "lock.fill" : "lock.open", withConfiguration: small), for: .normal)
        pageLockButton.tintColor = zoomLocked ? UIColor.systemOrange : UIColor.label
    }

    // MARK: 筆記本左下角的百分比（v12.8.4）：顯示現在的大小，點一下跳到「預設的大小」（⋯ → 檢視 可以改）

    private let pageZoomHUD = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
    private let pageZoomButton = UIButton(type: .system)
    private let pageLockButton = UIButton(type: .system)       // 鎖定縮放（v12.9.1，跟白板一樣）
    private var shownPageZoom = -1
    static let zoomPresetKey = "notebookZoomPreset"           // "page"＝貼合整頁、"width"＝貼合寬度、數字＝自訂（zoom）

    private func setUpPageZoomHUD() {
        // 浮動視窗裡的筆記本（v12.15.0，使用者要求）：不放左下角的百分比和鎖頭
        guard !isBoard, !model.embedded, pageZoomHUD.superview == nil else { return }
        pageZoomHUD.layer.cornerRadius = 22
        pageZoomHUD.clipsToBounds = true
        pageZoomButton.titleLabel?.font = UIFont.monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
        pageZoomButton.tintColor = UIColor.label
        pageZoomButton.addTarget(self, action: #selector(pageZoomTapped), for: .touchUpInside)
        pageZoomHUD.contentView.addSubview(pageZoomButton)
        pageLockButton.addTarget(self, action: #selector(lockTapped), for: .touchUpInside)
        pageZoomHUD.contentView.addSubview(pageLockButton)
        addSubview(pageZoomHUD)
        pinchGesture?.isEnabled = !zoomLocked
        refreshLockButton()
        layoutPageZoomHUD()
        updatePageZoomHUD()
    }

    private func layoutPageZoomHUD() {
        guard pageZoomHUD.superview != nil else { return }
        // v12.17.87（使用者：百分比要留在左下角，不要被擠過去）：筆盒停在哪一邊、縮在左下角，都是筆盒讓它（PenBoxView.corner、leftCorner）
        pageZoomHUD.frame = clearOfPens(CGRect(x: 16, y: bounds.height - 28 - 44, width: 140, height: 44))
        pageZoomButton.frame = CGRect(x: 4, y: 0, width: 88, height: 44)
        pageLockButton.frame = CGRect(x: 90, y: 0, width: 46, height: 44)
        bringSubviewToFront(pageZoomHUD)
        raiseBars()
    }

    /// 碰到筆盒、或拿出來的整排顏色（v12.17.86）：停在下面的往上讓，停在兩邊的往裡面讓。
    /// 跟著東西走的工具列（線、圖釘、區塊、套索、圖片）也用它，最後面的按鈕才按得到（v12.17.87）。
    /// 角落的百分比平常不會碰到（筆盒往上、往右移）：分屏、視窗很小放不下，才輪到它讓。
    /// 右下角的位置預覽在 iPad 直放、筆盒停在下面的時候會往上一排
    func clearOfPens(_ r: CGRect) -> CGRect {
        let pens = PenBoxModel.shared
        guard window != nil, !pens.minimized else { return r }
        var out = r
        for cover in [pens.boxCover, pens.inkCover] where cover.dock == pens.dock && !cover.rect.isEmpty {
            let c = convert(cover.rect, from: nil).insetBy(dx: -8, dy: -8)
            guard c.intersects(out) else { continue }
            switch pens.dock {
            case .bottom: out.origin.y = c.minY - out.height
            case .leading: out.origin.x = max(8, min(c.maxX, bounds.width - 8 - out.width))
            case .trailing: out.origin.x = max(8, c.minX - out.width)
            case .top: out.origin.y = c.maxY
            }
        }
        return out
    }

    /// 套索、圖片的工具列（它們在頁面裡面，r 是 view 的座標）：留在看得到的範圍裡、讓開筆盒（v12.17.87）
    func keepBar(_ r: CGRect, in view: UIView) -> CGRect {
        guard window != nil, view.window != nil, r.width < bounds.width - 16 else { return r }
        var out = view.convert(r, to: self)
        out.origin.x = min(max(out.minX, 8), bounds.width - 8 - out.width)
        return view.convert(clearOfPens(out), from: self)
    }

    /// 捲動停下來、筆盒換了地方：套索、圖片的工具列重新擺一次，不然會壓在筆盒底下、或留在畫面外面
    func settleBars() {
        let open: [UIView] = [shapeEditor, imageEditor].compactMap { $0 }
        guard !open.isEmpty else { return }
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            for v in open {
                v.setNeedsLayout()
                v.layoutIfNeeded()
            }
        }
    }

    /// 左下角的百分比、右下角的位置預覽（有放的那幾個）
    private var cornerHUDs: [UIView] { [pageZoomHUD, hud, mapHUD].filter { $0.superview === self } }

    /// 角落那幾顆每次排版都會放到最上層：正開著的工具列要在它們上面，按鈕才按得到（v12.17.86）
    private func raiseBars() {
        if activeText != nil, textBar.superview === self { bringSubviewToFront(textBar) }
        if selectedLink != nil, linkBar.superview === self { bringSubviewToFront(linkBar) }
        for bar in [pinBar, frameBar] where bar.superview === self && !bar.isHidden { bringSubviewToFront(bar) }
        if let peek = packPeek { bringSubviewToFront(peek) }
    }

    /// 自動測試用：左下角、右下角那幾顆在螢幕的哪裡；文字工具列有沒有被它們蓋住
    var cornerFrames: [CGRect] { cornerHUDs.map { convert($0.frame, to: nil) } }
    var textBarCovered: Bool {
        guard activeText != nil, let mine = subviews.firstIndex(of: textBar) else { return false }
        return cornerHUDs.contains { $0.frame.intersects(textBar.frame) && (subviews.firstIndex(of: $0) ?? -1) > mine }
    }

    private func updatePageZoomHUD() {
        guard pageZoomHUD.superview != nil else { return }
        let percent = Int(((boardPinching ? pinchLastZoom : zoom) * 100).rounded())   // 貼合寬度＝100%；縮放中顯示手指的大小
        guard percent != shownPageZoom else { return }
        shownPageZoom = percent
        UIView.performWithoutAnimation {
            pageZoomButton.setTitle("\(percent)%", for: .normal)
            pageZoomButton.layoutIfNeeded()
        }
    }

    /// 現在的大小（「記住目前的大小」用）
    var currentZoom: CGFloat { zoom }

    @objc private func pageZoomTapped() {
        zoomToPreset()
    }

    /// 跳到預設的大小：貼合整頁（整張頁面放進畫面、置中）、貼合寬度、或自己記住的大小
    func zoomToPreset() {
        let preset = UserDefaults.standard.string(forKey: Self.zoomPresetKey) ?? "width"     // 預設 100%（v12.8.7）
        var target: CGFloat = 1
        if preset == "page" {
            target = fitPageZoom()
        } else if preset != "width", let v = Double(preset) {
            target = CGFloat(v)
        }
        // v12.10：連續地縮放過去（以前一下跳過去）
        animateZoom(to: clampZoom(target)) { [weak self] in
            guard let self = self, preset == "page" else { return }
            self.centerFocusedPage()
            self.finishZoom()
        }
    }

    // MARK: 連續縮放的動畫（v12.10）：左下角的 % 用。做法跟雙指縮放一樣：過程中只把整個畫面放大縮小，最後才真的重排一次

    private var zoomAnimLink: CADisplayLink?
    private var zoomAnimStart: CFTimeInterval = 0
    private var zoomAnimFrom: CGFloat = 1
    private var zoomAnimTo: CGFloat = 1
    private var zoomAnimThen: (() -> Void)?

    private func animateZoom(to target: CGFloat, then: (() -> Void)? = nil) {
        finishZoomAnimation()                                  // 上一段還沒跑完：先直接跳到終點
        guard abs(target - zoom) > 0.005, !isPinching else {
            then?()
            return
        }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        pinchStartZoom = zoom
        captureZoomAnchors(at: center)
        if isBoard {
            startBoardPinch(at: center)
        } else {
            startPagePinch(at: center)
        }
        zoomAnimFrom = zoom
        zoomAnimTo = target
        zoomAnimThen = then
        zoomAnimStart = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(zoomAnimStep(_:)))
        link.add(to: RunLoop.main, forMode: RunLoop.Mode.common)
        zoomAnimLink = link
    }

    @objc private func zoomAnimStep(_ link: CADisplayLink) {
        let t = CGFloat(min(1, (CACurrentMediaTime() - zoomAnimStart) / 0.3))
        let eased = 1 - pow(1 - t, 3)                          // 先快後慢
        let ratio = zoomAnimTo / max(zoomAnimFrom, 0.0001)
        let z = zoomAnimFrom * pow(ratio, eased)               // 照倍率走，放大和縮小感覺一樣快
        moveBoardPinch(zoom: z, at: CGPoint(x: bounds.midX, y: bounds.midY))
        if t >= 1 { finishZoomAnimation() }
    }

    /// 動畫跑完（或被打斷）：真的換到新的大小
    private func finishZoomAnimation() {
        guard let link = zoomAnimLink else { return }
        link.invalidate()
        zoomAnimLink = nil
        moveBoardPinch(zoom: zoomAnimTo, at: CGPoint(x: bounds.midX, y: bounds.midY))
        endPinchTogether()
        let then = zoomAnimThen
        zoomAnimThen = nil
        then?()
    }

    /// 目前這一頁整張放進畫面的大小
    private func fitPageZoom() -> CGFloat {
        guard let id = model.currentPageID, let page = model.page(id) else { return 1 }
        let availW = bounds.width - 2 * margin
        let availH = bounds.height - safeAreaInsets.top - 2 * topInset
        let zw = availW / max(page.spec.width * baseScale, 1)
        let zh = availH / max(page.spec.height * baseScale, 1)
        return min(zw, zh)
    }

    /// 目前這一頁放到畫面正中間
    private func centerFocusedPage() {
        let rows = model.notebook.rows
        guard rows.indices.contains(focusRow), let rv = rowViews[rows[focusRow].id],
              rv.ranges.indices.contains(rv.currentIndex) else { return }
        let r = rv.ranges[rv.currentIndex]
        rv.contentOffset.x = (r.lo + r.hi) / 2
        if rv.currentIndex == rv.mainIndex { sharedInPageX = rv.contentOffset.x - r.lo }   // 其他列跟著置中（v12.17.69）
        outer.contentOffset.y = clampOuterY(rv.frame.midY - outer.bounds.height / 2)
    }

    /// 左下角的位置：筆盒停在下面時往上讓開
    /// 白板上有分屏的浮動視窗（v12.15.0）：左半邊被視窗蓋住，左下角的按鈕往右讓這麼多
    var boardLeftInset: CGFloat = 0 {
        didSet {
            guard boardLeftInset != oldValue else { return }
            // v12.16.0：跟著視窗收起／分屏一起滑過去，不要一下子跳
            UIView.animate(withDuration: 0.25 * WindowTuck.slow, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]) { self.layoutBoardHUD() }
        }
    }

    func layoutBoardHUD() {
        layoutPageZoomHUD()                                    // 筆記本的百分比（v12.8.4）也一起
        guard hud.superview != nil else { return }
        let box = PenBoxModel.shared
        let y = bounds.height - 28 - 48                                // 筆盒會讓開；真的放不下才往上（clearOfPens）
        // 左下角：［收起視窗］百分比　鎖頭（收起視窗只有開著浮動視窗時才有）
        let lead: CGFloat = boardWindowCount > 0 ? 50 : 0
        windowsButton.alpha = boardWindowCount == 0 ? 0 : 1            // 0 就點不到；不用 isHidden，才能淡出來（v12.17.85）
        hud.frame = clearOfPens(CGRect(x: 16 + boardLeftInset, y: y, width: 146 + lead, height: 48))
        windowsButton.transform = boardWindowCount == 0 ? CGAffineTransform(scaleX: 0.4, y: 0.4) : .identity
        windowsButton.bounds.size = CGSize(width: 50, height: 48)
        windowsButton.center = CGPoint(x: 31, y: 24)
        percentButton.frame = CGRect(x: 6 + lead, y: 0, width: 84, height: 48)
        lockButton.frame = CGRect(x: 90 + lead, y: 0, width: 50, height: 48)
        // 右下角：位置預覽（筆盒停在右邊時往左讓開）
        let penRight = box.minimized ? box.corner == .bottomTrailing : box.dock == .trailing
        mapHUD.frame = clearOfPens(CGRect(x: bounds.width - 16 - 52 - (penRight ? 76 : 0), y: y, width: 52, height: 48))
        mapButton.frame = mapHUD.bounds
        bringSubviewToFront(hud)
        bringSubviewToFront(mapHUD)
        layoutMinimap()
        bringSubviewToFront(minimap)
        raiseBars()
    }

    /// 位置預覽的大小：最寬 260、最高 260，比例跟白板一樣
    private func layoutMinimap() {
        guard let page = model.notebook.rows.first?.pages.first else { return }
        let ratio = page.spec.height / max(page.spec.width, 1)
        var w: CGFloat = 260
        var h = w * ratio
        if h > 260 {
            h = 260
            w = h / max(ratio, 0.01)
        }
        minimap.frame = CGRect(x: mapHUD.frame.maxX - w, y: mapHUD.frame.minY - 12 - h, width: w, height: h)
        minimapImage.frame = minimap.bounds
    }

    /// 現在畫面上看得到白板的哪一塊（頁面座標）
    func boardVisibleRect() -> CGRect? {
        guard isBoard, let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id] else { return nil }
        let s = pv.bounds.width / max(page.spec.width, 1)
        guard s > 0 else { return nil }
        let v = pv.convert(bounds, from: self)
        return CGRect(x: v.minX / s, y: v.minY / s, width: v.width / s, height: v.height / s)
    }

    /// 捲動、縮放時：更新百分比、位置條、位置預覽上的框
    func updateBoardHUD() {
        guard isBoard, hud.superview != nil, let page = model.notebook.rows.first?.pages.first else { return }
        positionFrameBar()
        positionPinBar()
        // v12.15.4（使用者）：點第一次 → 100%，按鈕寫「100%」；再點一次 → 回原點，按鈕寫「原點」。
        // 只有真的在原點（100%、畫面中間是白板的正中間）才寫「原點」；捲開了就寫百分比
        var atOrigin = false
        if abs(boardPercent - 1) <= 0.01, let v = boardVisibleRect() {
            let tolerance = max(v.width, v.height) * 0.02
            atOrigin = abs(v.midX - page.spec.width / 2) <= tolerance && abs(v.midY - page.spec.height / 2) <= tolerance
        }
        let percent = atOrigin ? -100 : Int((boardPercent * 100).rounded())
        if percent != shownPercent {                          // 捲動時每一格都會呼叫：數字沒變就不要重設（按鈕換字會閃）
            shownPercent = percent
            UIView.performWithoutAnimation {
                percentButton.setTitle(atOrigin ? "原點" : "\(percent)%", for: .normal)
                percentButton.layoutIfNeeded()
            }
        }
        guard let visible = boardVisibleRect() else { return }
        let W = max(page.spec.width, 1)
        let H = max(page.spec.height, 1)
        // 位置預覽上的框
        if !minimap.isHidden {
            let k = minimap.bounds.width / W
            let r = CGRect(x: visible.minX * k, y: visible.minY * k, width: visible.width * k, height: visible.height * k)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            minimapFrame.path = UIBezierPath(rect: r.intersection(minimap.bounds).isNull ? r : r.intersection(minimap.bounds)).cgPath
            CATransaction.commit()
        }
        // 位置條：捲動時出現，停 1 秒後淡出
        let top: CGFloat = 110
        let bottom = bounds.height - 110
        let trackH = max(bottom - top, 40)
        let vh = max(30, min(trackH, trackH * visible.height / H))
        let vy = top + (trackH - vh) * min(max(visible.minY / max(H - visible.height, 1), 0), 1)
        vBar.frame = CGRect(x: bounds.width - 9, y: vy, width: 5, height: vh)
        let left: CGFloat = 230
        let right = bounds.width - 40
        let trackW = max(right - left, 40)
        let hw = max(30, min(trackW, trackW * visible.width / W))
        let hx = left + (trackW - hw) * min(max(visible.minX / max(W - visible.width, 1), 0), 1)
        hBar.frame = CGRect(x: hx, y: bounds.height - 12, width: hw, height: 5)
        if !isPinching {
            vBar.alpha = 1
            hBar.alpha = 1
            barsLastMove = CACurrentMediaTime()
            if !barsHideScheduled { scheduleBarsHide(after: 1.0) }
        }
    }

    /// 位置條停 1 秒後淡出。以前捲動時每一格都重新排一次計時（一秒幾十次）；現在只排一個，到時間再看要不要延後
    private func scheduleBarsHide(after delay: Double) {
        barsHideScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self else { return }
            let idle = CACurrentMediaTime() - self.barsLastMove
            if idle < 1.0 {
                self.scheduleBarsHide(after: 1.0 - idle + 0.02)
                return
            }
            self.barsHideScheduled = false
            UIView.animate(withDuration: 0.3) {
                self.vBar.alpha = 0
                self.hBar.alpha = 0
            }
        }
    }

    private func hideBoardIndicators() {
        vBar.alpha = 0
        hBar.alpha = 0
    }

    /// 左下角的百分比（v12.8.7）：不是 100% → 回到 100%（畫面中間不動）；已經是 100% → 回到原點（白板的正中間，新建時打開的位置）
    @objc private func percentTapped() {
        if abs(boardPercent - 1) > 0.01 {
            resetZoom()
        } else if let page = model.notebook.rows.first?.pages.first {
            boardShow(center: CGPoint(x: page.spec.width / 2, y: page.spec.height / 2), zoom: boardZoom100)
            showMessage("scope", "回到原點")
        }
        updateBoardHUD()
    }

    @objc private func lockTapped() {
        zoomLocked.toggle()
        pinchGesture?.isEnabled = !zoomLocked
        refreshLockButton()
        showMessage(zoomLocked ? "lock.fill" : "lock.open", zoomLocked ? "鎖定縮放：只能移動" : "可以縮放了")
    }

    /// 位置預覽：打開時畫一張整張白板的縮圖
    @objc private func toggleMinimap() {
        if !minimap.isHidden {
            minimap.isHidden = true
            mapButton.tintColor = UIColor.label
            return
        }
        guard let row = model.notebook.rows.first, let page = row.pages.first else { return }
        layoutMinimap()
        let drawing = pageViews[page.id]?.canvas.drawing ?? Store.loadDrawing(page.id)
        let current = model.page(page.id) ?? page
        // v12.8.1：以前用縮圖的畫法，會把整張白板的格線（幾千條）都畫一次，很慢
        let full = CGRect(x: 0, y: 0, width: current.spec.width, height: current.spec.height)
        minimapImage.image = Self.renderOverview(current, drawing: drawing, region: full,
                                                 pxPerPt: minimap.bounds.width * 2 / max(current.spec.width, 1))
        minimap.isHidden = false
        mapButton.tintColor = UIColor.systemOrange
        bringSubviewToFront(minimap)
        updateBoardHUD()
    }

    /// 在位置預覽上點、拖：畫面跳到那裡
    @objc private func minimapTouched(_ g: UILongPressGestureRecognizer) {
        guard let page = model.notebook.rows.first?.pages.first, minimap.bounds.width > 0 else { return }
        let p = g.location(in: minimap)
        let k = max(page.spec.width, 1) / minimap.bounds.width
        boardJump(to: CGPoint(x: p.x * k, y: p.y * k))
    }

    /// 畫面中間移到白板上的 q（頁面座標）
    func boardJump(to q: CGPoint) {
        guard isBoard, let row = model.notebook.rows.first, let rv = rowViews[row.id],
              rv.pageFrames.indices.contains(0), rv.ranges.indices.contains(0) else { return }
        let s = scale
        let pf = rv.pageFrames[0]
        let r = rv.ranges[0]
        rv.contentOffset.x = min(max(pf.minX + q.x * s - rv.bounds.width / 2, r.lo), r.hi)
        outer.contentOffset.y = clampOuterY(rv.frame.minY + pf.minY + q.y * s - outer.bounds.height / 2)
        updateBoardWindow(force: true)
    }

    // MARK: 白板的圖釘、區塊（v12.7）

    var boardPV: NotePageView? {
        guard isBoard, let page = model.notebook.rows.first?.pages.first else { return nil }
        return pageViews[page.id]
    }

    /// 壓力測試（v12.9.7）：在畫面左上角附近產生假筆跡（一張 A4 約 1,500 筆，接著上一次的排下去），用來量白板撐得住多少。
    /// 可以雙指點復原。請在測試用的白板上按
    private var stressCount = 0
    private var stressOrigin = CGPoint.zero
    private var stressTemplates: [PKStroke] = []

    func addStressStrokes(_ count: Int) {
        guard isBoard, !readOnly, let pv = boardPV, let visible = boardVisibleRect() else { return }
        // v12.9.9：拿真的筆跡當範本複製（自己組的筆畫點放大後畫不出來）
        if stressTemplates.isEmpty { stressTemplates = Array(pv.canvas.drawing.strokes.prefix(20)) }
        if stressTemplates.isEmpty {
            showMessage("pencil", "請先用 Pencil 在白板上寫幾個字，再按一次")
            return
        }
        if stressCount == 0 { stressOrigin = CGPoint(x: visible.minX + 40, y: visible.minY + 220) }
        let added = StressStrokes.clones(of: stressTemplates, count: count, origin: stressOrigin, startIndex: stressCount)
        stressCount += count
        var drawing = pv.canvas.drawing
        drawing.strokes.append(contentsOf: added)
        let t0 = CACurrentMediaTime()
        pv.setDrawingRecorded(drawing)
        let t1 = CACurrentMediaTime()
        Store.saveDrawing(drawing, pageID: pv.page.id)
        let t2 = CACurrentMediaTime()
        let total = drawing.strokes.count
        let setMs = Int((t1 - t0) * 1000)
        let saveMs = Int((t2 - t1) * 1000)
        let points = stressTemplates.reduce(0) { $0 + $1.path.count } / max(stressTemplates.count, 1)
        showMessage("flask", "共 \(total) 筆（每筆約 \(points) 點）｜換上去 \(setMs) ms｜存檔 \(saveMs) ms"
                    + (boardTiled ? "（分區）" : ""))
    }

    // MARK: 分區儲存（v12.11.0，實驗）

    /// 這張白板的筆跡是不是分區儲存
    var boardTiled: Bool {
        guard isBoard, let page = model.notebook.rows.first?.pages.first else { return false }
        return BoardTiles.isTiled(page.id)
    }

    /// 齒輪面板上的說明：現在幾筆、分成幾格、這次打開讀筆跡花多久
    var boardInkInfo: String {
        guard let pv = boardPV else { return "" }
        let count = pv.canvas.drawing.strokes.count
        let tiles = boardTiled ? "，分成 \(BoardTiles.allKeys(pv.page.id).count) 格" : ""
        return "目前 \(count) 筆\(tiles)；這次打開讀筆跡花了 \(pv.loadMillis) ms。"
    }

    /// 開、關分區儲存。開：把整份筆跡拆成格子檔（原本的單一檔留著當備份）；關：合回單一檔。
    /// 畫布上的筆跡不變，只是換存法；每一格寫完都會讀回來核對筆數，不對就不換
    func setBoardTiled(_ on: Bool) {
        guard isBoard, !readOnly, let pv = boardPV, on != boardTiled else { return }
        pv.flush()
        Store.finishPendingSaves()
        let drawing = pv.canvas.drawing
        let count = drawing.strokes.count
        let t0 = CACurrentMediaTime()
        let problem = on ? BoardTiles.enable(pv.page.id, drawing: drawing) : BoardTiles.disable(pv.page.id, drawing: drawing)
        let ms = Int((CACurrentMediaTime() - t0) * 1000)
        if let problem = problem {
            showMessage("exclamationmark.triangle", "沒有換成功，筆跡沒有動：" + problem)
        } else if on {
            showMessage("square.grid.3x3", "已改用分區儲存（\(count) 筆，\(ms) ms）")
        } else {
            showMessage("square", "已改回單一檔案（\(count) 筆，\(ms) ms）")
        }
    }

    /// 自動測試（boardimage 場景）：一次貼三張圖（橫的、直的、很小的），回報每一張在白板上佔幾格；
    /// 再一次放 12 張 1200 萬像素的照片，量主執行緒停多久、存成什麼格式（v12.17.69）
    func selfTestImages() async -> String {
        guard let pv = boardPV else { return "沒有白板" }
        let id = pv.page.id
        func wait(_ count: Int) async -> Bool {
            for _ in 0 ..< 300 where model.images(of: id).count < count { try? await Task.sleep(nanoseconds: 100_000_000) }
            return model.images(of: id).count == count
        }
        insertPicked([.image(SelfTest.testImage(1600, 900, UIColor.systemTeal)),
                      .image(SelfTest.testImage(900, 1600, UIColor.systemOrange)),
                      .image(SelfTest.testImage(100, 60, UIColor.systemPink))])
        var ok = await wait(3)
        let unit = PaperRenderer.gridUnit
        var lines: [String] = []
        for box in model.images(of: id) {
            lines.append(String(format: "寬 %.1f 格 × 高 %.1f 格", Double(box.width / unit), Double(box.height / unit)))
        }
        lines.append("（應該是：橫的 10.0 × 5.6、直的 5.6 × 10.0、小的 5.0 × 3.0 不放大）")
        // 照片（JPEG）、大張截圖（PNG、沒有透明）、有透明的 PNG
        let made = await Task.detached { SelfTest.photoSamples() }.value
        insertLocation = CGPoint(x: bounds.midX, y: bounds.midY)
        _ = PerfLog.report(clear: true)
        let t = CACurrentMediaTime()
        insertPicked(Array(repeating: NotebookView.PickedSource.data(made.photo), count: 12) + [.data(made.shot), .data(made.clear)])
        let call = (CACurrentMediaTime() - t) * 1000
        ok = await wait(17) && ok
        let all = CACurrentMediaTime() - t
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        let hitches = (PerfLog.report(clear: false)["hitches"] as? [[String: Any]] ?? []).compactMap { $0["ms"] as? Int }
        Store.finishPendingSaves()
        func info(_ box: ImageBox) -> String {
            let url = Store.imagesDir(id).appendingPathComponent(box.file)
            let bytes = (try? Data(contentsOf: url))?.count ?? 0
            let size = Store.loadImage(box.file, pageID: id)?.size ?? .zero
            return "\(url.pathExtension) \(Int(size.width))×\(Int(size.height)) \(bytes / 1024) KB"
        }
        let boxes = model.images(of: id)
        lines.append(String(format: "一次放 14 張大圖：呼叫 %.1f ms、全部放好 %.1f 秒；主執行緒停超過 50 ms 的 %d 次，最久 %d ms",
                            call, all, hitches.count, hitches.max() ?? 0))
        if boxes.count == 17 {
            lines.append("照片：\(info(boxes[3]))（應該是 jpg 2400×1800）")
            lines.append("大張截圖：\(info(boxes[15]))（應該是 png 2400×1600）")
            lines.append("有透明的：\(info(boxes[16]))（應該是 png）")
            ok = ok && info(boxes[3]).hasPrefix("jpg 2400×1800") && info(boxes[15]).hasPrefix("png 2400×1600") && info(boxes[16]).hasPrefix("png")
        } else {
            lines.append("張數不對：\(boxes.count)（應該 17）")
        }
        endImageSelection()
        history.undo()
        let left = model.images(of: id).count
        lines.append("按一次上一步：剩 \(left) 張（應該 3）")
        history.redo()
        ok = ok && left == 3 && model.images(of: id).count == 17
        // 同一本又重新打開了：舊的畫面不可以再存檔（v12.17.69）
        func saved() -> Int { Store.loadNotebook(model.meta.id).rows.first?.pages.first?.images?.count ?? -1 }
        let now = model.images(of: id)
        let newer = NotebookView(model: NotebookModel(meta: model.meta))
        window?.insertSubview(newer, at: 0)
        let before = saved()
        model.setImages([], pageID: id)
        let after = saved()
        newer.removeFromSuperview()
        model.setImages(now, pageID: id)                       // 新的關掉了：可以存
        let safe = before == 17 && after == 17 && saved() == 17
        lines.append("同一本重新打開後，舊畫面再存檔：檔案裡 \(before) → \(after) 張" + (safe ? "，沒有蓋掉" : "（不對）"))
        ok = ok && safe
        lines.append(ok ? "放圖：全部正確" : "放圖：有不對的")
        // 以前的做法：主執行緒解開、縮小、編碼
        let t2 = CACurrentMediaTime()
        let old = UIImage(data: made.photo).map { image -> Data? in
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(size: CGSize(width: 2400, height: 1800), format: format).image { _ in
                image.draw(in: CGRect(x: 0, y: 0, width: 2400, height: 1800))
            }.pngData()
        }
        lines.append(String(format: "以前：一張照片在主執行緒 %.0f ms、存成 %d KB", (CACurrentMediaTime() - t2) * 1000, ((old ?? nil)?.count ?? 0) / 1024))
        return lines.joined(separator: "\n")
    }

    /// 自動測試（tiledboard 場景）：在開著的白板上關、開分區，加筆跡存檔，再復原；回報每一步畫布上和檔案裡的筆數
    func selfTestTiles() -> String {
        guard let pv = boardPV else { return "沒有白板" }
        let id = pv.page.id
        var lines: [String] = []
        let opened = pv.canvas.drawing.strokes.count
        lines.append("打開：畫布 \(opened) 筆，分區 \(boardTiled)。" + boardInkInfo)
        setBoardTiled(false)
        let off = Store.loadDrawing(id).strokes.count
        lines.append("關掉分區：分區 \(boardTiled)，檔案裡 \(off) 筆")
        setBoardTiled(true)
        let on = Store.loadDrawing(id).strokes.count
        lines.append("再打開分區：分區 \(boardTiled)，檔案裡 \(on) 筆，\(BoardTiles.allKeys(id).count) 格")
        var drawing = pv.canvas.drawing
        let center = CGPoint(x: pv.page.spec.width / 2, y: pv.page.spec.height / 2)
        drawing.strokes.append(contentsOf: BoardTileCheck.makeStrokes(count: 50, markers: 0,
                                                                     origin: CGPoint(x: center.x - 300, y: center.y + 200),
                                                                     spread: CGSize(width: 600, height: 200)))
        pv.setDrawingRecorded(drawing)
        Store.saveDrawingLater(drawing, pageID: id)
        Store.finishPendingSaves()
        let added = Store.loadDrawing(id).strokes.count
        lines.append("加 50 筆、背景存檔：畫布 \(pv.canvas.drawing.strokes.count) 筆，檔案裡 \(added) 筆")
        history.undo()
        boardPV?.flush()                                        // 平常是停 0.6 秒才存（v12.17.45 起），測試不等
        Store.finishPendingSaves()
        let undone = Store.loadDrawing(id).strokes.count
        let canvasNow = boardPV?.canvas.drawing.strokes.count ?? -1
        lines.append("復原：畫布 \(canvasNow) 筆，檔案裡 \(undone) 筆")
        let ok = opened > 0 && off == opened && on == opened && added == opened + 50 && undone == opened
            && canvasNow == opened && boardTiled
        lines.append(ok ? "結果：全部正確" : "結果：有問題")
        return lines.joined(separator: "\n")
    }

    /// 畫面上的一點（這個畫面的座標）→ 白板的頁面座標
    private func boardPoint(_ p: CGPoint) -> CGPoint? {
        guard let pv = boardPV else { return nil }
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        guard s > 0 else { return nil }
        let local = pv.convert(p, from: self)
        return CGPoint(x: local.x / s, y: local.y / s)
    }

    private func syncBoardMarks() {
        if isBoard {
            boardPV?.syncBoardMarks(frames: model.notebook.frames ?? [], pins: model.notebook.pins ?? [])
        } else {
            // 筆記本的圖釘（v12.9）：每一頁只放釘在那一頁的
            for pv in pageViews.values {
                pv.syncBoardMarks(frames: [], pins: boardPins.filter { $0.pageID == pv.page.id })
            }
        }
    }

    /// 這個圖釘所在的頁面視圖（白板：那一張大頁面；筆記本：釘的那一頁，沒載入就是 nil）
    private func pinPV(_ id: UUID) -> NotePageView? {
        if isBoard { return boardPV }
        guard let pid = boardPins.first(where: { $0.id == id })?.pageID else { return nil }
        return pageViews[pid]
    }

    /// 改區塊、圖釘：寫進資料、更新畫面、登記復原（復原時再呼叫自己，所以重做也可以）
    func setBoardMarks(frames: [BoardFrame], pins: [BoardPin]) {
        if readOnly { return }
        let oldFrames = model.notebook.frames ?? []
        let oldPins = model.notebook.pins ?? []
        guard oldFrames != frames || oldPins != pins else { return }
        model.notebook.frames = frames
        model.notebook.pins = pins
        model.save()
        if let id = selectedFrameID, !frames.contains(where: { $0.id == id }) { deselectFrame() }
        syncBoardMarks()
        positionFrameBar()
        refreshFrameBar()
        if let id = selectedPinID, !pins.contains(where: { $0.id == id && !$0.isHidden }) { hidePinBar() }
        positionPinBar()
        history.registerUndo(withTarget: self) { notebook in
            notebook.setBoardMarks(frames: oldFrames, pins: oldPins)
        }
    }

    var boardFrames: [BoardFrame] { model.notebook.frames ?? [] }
    var boardPins: [BoardPin] { model.notebook.pins ?? [] }

    // 圖釘

    /// 一圈按鈕的「圖釘」：釘在長按的位置
    func createPin(at viewPoint: CGPoint) {
        guard !readOnly else { return }
        if isBoard {
            guard let q = boardPoint(viewPoint) else { return }
            addPin(at: q)
        } else {
            // 筆記本（v12.9）：釘在按的那一頁的那個位置
            guard let pv = pageViews.values.first(where: { $0.bounds.contains($0.convert(viewPoint, from: self)) }) else { return }
            let s = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
            let local = pv.convert(viewPoint, from: self)
            addPin(at: CGPoint(x: local.x / s, y: local.y / s), pageID: pv.page.id)
        }
    }

    /// 右上角的 ＋ 或圖釘清單的 ＋：釘在畫面中間
    func addPinAtCenter() {
        createPin(at: CGPoint(x: bounds.midX, y: bounds.midY))
    }

    /// 新增圖釘（v12.8）：先跳出卡片選名稱、顏色、符號（沿用上一個圖釘的顏色、符號）
    private func addPin(at q: CGPoint, pageID: UUID? = nil) {
        let percent = isBoard ? boardPercent : zoom          // 筆記本存當時的 zoom
        var pin = BoardPin(name: "圖釘 \(boardPins.count + 1)", x: q.x, y: q.y, percent: percent)
        pin.pageID = pageID
        if let last = boardPins.last {
            pin.color = last.color
            pin.symbol = last.symbol
        }
        PinEditor.show(pin: pin, isNew: true) { [weak self] result in
            guard let self = self else { return }
            var pins = self.boardPins
            pins.append(result)
            self.setBoardMarks(frames: self.boardFrames, pins: pins)
        }
    }

    /// 編輯圖釘：名稱、顏色、符號
    func editPin(_ id: UUID) {
        guard !readOnly, let pin = boardPins.first(where: { $0.id == id }) else { return }
        hidePinBar()
        PinEditor.show(pin: pin, isNew: false) { [weak self] result in
            guard let self = self else { return }
            var pins = self.boardPins
            if let i = pins.firstIndex(where: { $0.id == id }) { pins[i] = result }
            self.setBoardMarks(frames: self.boardFrames, pins: pins)
        }
    }

    // 點圖釘：上面出現黑色的小工具列（v12.8，照 GUGA）

    private(set) var selectedPinID: UUID?
    private let pinBar = BoardMarkView()
    private let pinGroupButton = UIButton(type: .system)

    func pinTapped(_ id: UUID) {
        if readOnly {
            jumpToPin(id)
            return
        }
        if selectedPinID == id {
            hidePinBar()
            return
        }
        deselectFrame()
        endTextSelection()
        dismissShapeEditor()
        selectedPinID = id
        if pinBar.subviews.isEmpty { buildPinBar() }
        pinGroupButton.menu = pinGroupMenu(id)
        pinBar.isHidden = false
        bringSubviewToFront(pinBar)
        positionPinBar()
    }

    func hidePinBar() {
        selectedPinID = nil
        pinBar.isHidden = true
    }

    private func buildPinBar() {
        pinBar.backgroundColor = UIColor(white: 0.04, alpha: 0.96)
        pinBar.layer.cornerRadius = 12
        pinBar.isHidden = true
        let config = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        let specs: [(String, Selector?)] = [("square.and.pencil", #selector(pinBarEdit)), ("folder", nil),
                                            ("eye.slash", #selector(pinBarHide)), ("trash", #selector(pinBarDelete))]
        for (i, spec) in specs.enumerated() {
            let b = spec.1 == nil ? pinGroupButton : UIButton(type: .system)
            b.setImage(UIImage(systemName: spec.0, withConfiguration: config), for: .normal)
            b.tintColor = UIColor.white
            b.frame = CGRect(x: 6 + CGFloat(i) * 50, y: 2, width: 50, height: 44)
            if let action = spec.1 {
                b.addTarget(self, action: action, for: .touchUpInside)
            } else {
                b.showsMenuAsPrimaryAction = true
            }
            pinBar.addSubview(b)
            if i > 0 {
                let line = UIView(frame: CGRect(x: 6 + CGFloat(i) * 50, y: 13, width: 1, height: 22))
                line.backgroundColor = UIColor(white: 1, alpha: 0.25)
                line.isUserInteractionEnabled = false
                pinBar.addSubview(line)
            }
        }
        pinBar.frame = CGRect(x: 0, y: 0, width: CGFloat(specs.count) * 50 + 12, height: 48)
        addSubview(pinBar)
    }

    private func pinGroupMenu(_ id: UUID) -> UIMenu {
        let current = boardPins.first(where: { $0.id == id })?.group
        var items: [UIMenuElement] = []
        items.append(UIAction(title: "不分組", state: current == nil ? .on : .off) { [weak self] _ in
            self?.movePin(id, toGroup: nil)
        })
        for group in model.notebook.allPinGroups {
            items.append(UIAction(title: group, state: current == group ? .on : .off) { [weak self] _ in
                self?.movePin(id, toGroup: group)
            })
        }
        items.append(UIAction(title: "新增分組…", image: UIImage(systemName: "folder.badge.plus")) { [weak self] _ in
            TextPrompt.show(title: "新增圖釘分組", initial: "") { text in
                guard let self = self else { return }
                let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                self.addPinGroup(name)
                self.movePin(id, toGroup: name)
            }
        })
        return UIMenu(title: "移到分組", children: items)
    }

    @objc private func pinBarEdit() {
        if let id = selectedPinID { editPin(id) }
    }

    @objc private func pinBarHide() {
        guard let id = selectedPinID else { return }
        hidePinBar()
        setPinHidden(id, true)
        showMessage("eye.slash", "圖釘藏起來了；右上角的圖釘清單可以再打開")
    }

    @objc private func pinBarDelete() {
        guard let id = selectedPinID else { return }
        hidePinBar()
        deletePin(id)
    }

    /// 工具列放在圖釘上面（圖釘在畫面最上面時放下面）
    func positionPinBar() {
        guard let id = selectedPinID, !pinBar.isHidden else { return }
        guard let pv = pinPV(id), let view = pv.pinViews[id], !view.isHidden else {
            pinBar.isHidden = true
            return
        }
        let r = pv.convert(view.frame, to: self)
        var y = r.minY - 8 - pinBar.bounds.height
        if y < topReserved + 8 { y = r.maxY + 8 }
        let x = min(max(r.midX - pinBar.bounds.width / 2, 8), max(8, bounds.width - pinBar.bounds.width - 8))
        pinBar.frame.origin = clearOfPens(CGRect(origin: CGPoint(x: x, y: y), size: pinBar.bounds.size)).origin
    }

    /// 按住圖釘拖：移動（放手才寫進資料，可以復原）
    private var pinDragStart: (point: CGPoint, pin: BoardPin)?

    func pinDragged(_ id: UUID, gesture g: UILongPressGestureRecognizer) {
        guard !readOnly, let pv = pinPV(id) else { return }
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        guard s > 0 else { return }
        let p = g.location(in: pv)
        switch g.state {
        case .began:
            // v12.15.3（使用者）：圖釘要先點一下（出現工具列）才能拖；沒選著的按住不會動
            guard selectedPinID == id, let pin = boardPins.first(where: { $0.id == id }) else {
                g.isEnabled = false
                g.isEnabled = true
                return
            }
            hidePinBar()
            // v12.9.8：以「水滴的正中間」當作抓住的點，所以一開始拖，圖釘就吸到手指正下方。
            // 以前用開始拖那一刻手指的位置：按住的那段時間手指已經移開了，圖釘就一直跟手指隔著那段距離
            let anchor = CGPoint(x: pin.x * s, y: pin.y * s - BoardPinView.markerSize.height / 2)
            pinDragStart = (anchor, pin)
            pv.movePin(id, tip: CGPoint(x: pin.x * s + p.x - anchor.x, y: pin.y * s + p.y - anchor.y))
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            setScrolling(false)
        case .changed:
            guard let start = pinDragStart else { return }
            let q = CGPoint(x: start.pin.x + (p.x - start.point.x) / s, y: start.pin.y + (p.y - start.point.y) / s)
            pv.movePin(id, tip: CGPoint(x: q.x * s, y: q.y * s))    // v12.9.7：只移動這一顆（以前每一格都重排所有區塊和圖釘）
        case .ended:
            setScrolling(true)
            guard let start = pinDragStart else { return }
            pinDragStart = nil
            var pins = boardPins
            if let i = pins.firstIndex(where: { $0.id == id }) {
                pins[i].x = min(max(start.pin.x + (p.x - start.point.x) / s, 0), pv.page.spec.width)
                pins[i].y = min(max(start.pin.y + (p.y - start.point.y) / s, 0), pv.page.spec.height)
            }
            setBoardMarks(frames: boardFrames, pins: pins)
            pv.layoutBoardMarks()
        default:
            setScrolling(true)
            pinDragStart = nil
            pv.layoutBoardMarks()
        }
    }

    /// 跳到圖釘：回到放的時候的縮放，圖釘在畫面中間
    func jumpToPin(_ id: UUID) {
        guard let pin = boardPins.first(where: { $0.id == id }) else {
            if let tag = packHolding(id) { showPacked(tag) }         // 收在小標籤裡（v12.19.0）
            return
        }
        rememberPlace(before: isBoard ? nil : pin.pageID)            // 跳回記號（v12.16.1：白板也記）
        if let page = isBoard ? model.notebook.rows.first?.pages.first?.id : pin.pageID {
            dropPlaceMarks(at: Place(page: page, x: isBoard ? pin.x : nil, y: pin.y, zoom: nil))
        }
        // v12.17.36（使用者：跳過去維持現在的縮放就好）：只移過去，不換成插圖釘時的縮放（以前有的 5%、有的 71%）
        if isBoard {
            boardShow(center: CGPoint(x: pin.x, y: pin.y), zoom: zoom)
        } else if let pid = pin.pageID {
            pageShow(pageID: pid, center: CGPoint(x: pin.x, y: pin.y), zoom: zoom)
        }
    }

    /// 筆記本（v12.9）：跳到某一頁的某一點（頁面座標）放在畫面中間，縮放換成 z
    func pageShow(pageID: UUID, center q: CGPoint, zoom z: CGFloat) {
        guard let loc = model.location(of: pageID), model.notebook.rows.indices.contains(loc.row) else {
            showMessage("exclamationmark.triangle", "找不到這個圖釘的頁面（可能刪掉了）")
            return
        }
        endTextSelection()
        dismissShapeEditor()
        zoom = clampZoom(z)
        layoutDocument()
        let row = model.notebook.rows[loc.row]
        if let rv = rowViews[row.id], rv.pageFrames.indices.contains(loc.page), rv.ranges.indices.contains(loc.page) {
            let s = scale
            let pf = rv.pageFrames[loc.page]
            let r = rv.ranges[loc.page]
            rv.currentIndex = loc.page
            rv.contentOffset.x = min(max(pf.minX + q.x * s - rv.bounds.width / 2, r.lo), r.hi)
            if loc.page == rv.mainIndex { sharedInPageX = rv.contentOffset.x - r.lo }   // 其他列跟著對齊這裡（v12.17.69）
            zoomVerticalAnchor = nil
            outer.contentOffset.y = clampOuterY(rv.frame.minY + pf.minY + q.y * s - outer.bounds.height / 2)
            rowPageChanged(rv)
        }
        finishZoom()
        updateLoadedPages()
        syncBoardMarks()
        updateFocus(force: true)
        publishFocus()
    }

    func renamePin(_ id: UUID) {
        guard let pin = boardPins.first(where: { $0.id == id }) else { return }
        TextPrompt.show(title: "圖釘的名稱", initial: pin.name) { [weak self] text in
            guard let self = self else { return }
            var pins = self.boardPins
            if let i = pins.firstIndex(where: { $0.id == id }) { pins[i].name = text }
            self.setBoardMarks(frames: self.boardFrames, pins: pins)
        }
    }

    func setPinHidden(_ id: UUID, _ hidden: Bool) {
        var pins = boardPins
        guard let i = pins.firstIndex(where: { $0.id == id }) else { return }
        pins[i].hidden = hidden ? true : nil
        setBoardMarks(frames: boardFrames, pins: pins)
    }

    func deletePin(_ id: UUID) {
        setBoardMarks(frames: boardFrames, pins: boardPins.filter { $0.id != id })
    }

    func movePin(_ id: UUID, toGroup group: String?) {
        var pins = boardPins
        guard let i = pins.firstIndex(where: { $0.id == id }) else { return }
        pins[i].group = group
        setBoardMarks(frames: boardFrames, pins: pins)
    }

    func addPinGroup(_ name: String) {
        var groups = model.notebook.pinGroups ?? []
        guard !groups.contains(name) else { return }
        groups.append(name)
        model.notebook.pinGroups = groups
        model.save()
    }

    /// 白板：畫面中間移到 q（頁面座標），縮放換成 z
    func boardShow(center q: CGPoint, zoom z: CGFloat) {
        guard isBoard else { return }
        endTextSelection()
        dismissShapeEditor()
        zoom = clampZoom(z)
        if let pv = boardPV, scale > 0 {                      // 畫布一次就擺到要去的地方（v12.17.76）
            let more = 1 + Self.boardMargin * 2
            let w = bounds.width / scale * more, h = bounds.height / scale * more
            pv.canvasWindow = CGRect(x: q.x - w / 2, y: q.y - h / 2, width: w, height: h)
        }
        layoutDocument()
        boardJump(to: q)
        finishZoom()
    }

    // 區塊

    private(set) var frameMode = false
    private let framePan = UIPanGestureRecognizer()
    private let framePreview = CAShapeLayer()
    private var frameStart = CGPoint.zero
    private(set) var selectedFrameID: UUID?
    private let frameBar = BoardMarkView()                     // 選取區塊時的工具列

    /// 右上角 ＋ →「新區塊」：接下來用 Pencil 拉一個方框
    /// 筆盒選著「區塊」工具（v12.10）：可以連續拉方框，不問名稱；換別的工具才停
    private var frameToolOn: Bool { PenBoxModel.shared.selection == .frame }

    /// 筆盒換到別的工具：離開拉方框的狀態
    func leaveFrameTool() {
        guard frameMode else { return }
        frameMode = false
        framePan.isEnabled = false
        framePreview.path = nil
        applyCanvasDrawingAllowed()
    }

    func startFrameMode() {
        guard isBoard, !readOnly, !frameMode else { return }
        deselectFrame()
        endTextSelection()
        dismissShapeEditor()
        frameMode = true
        framePan.isEnabled = true
        applyCanvasDrawingAllowed()
        showMessage("rectangle.dashed", "用 Pencil 拉一個方框，建立區塊（手指點一下取消）")
    }

    private func endFrameMode() {
        framePreview.path = nil
        if frameToolOn, isBoard, !readOnly { return }          // 區塊工具選著：留在拉方框的狀態
        frameMode = false
        framePan.isEnabled = false
        applyCanvasDrawingAllowed()
    }

    // 區塊的新操作（v12.8.2）：
    // ・選取中的區塊：手指在區塊裡任何地方按住一下再拖，就能搬（以前只能抓左上角的標題，縮小時很難按到）
    // ・縮到 30% 以下：手指點區塊裡面就選取它（縮那麼小時本來就不會在裡面寫字）
    // ・套索選一堆東西 → 選取框的工具列「建立區塊」：用選到的範圍建立區塊

    private let frameBodyPress = GatedLongPress()
    private var bodyDragID: UUID?

    private func setUpFrameBodyPress() {
        frameBodyPress.addTarget(self, action: #selector(handleFrameBodyPress(_:)))
        frameBodyPress.minimumPressDuration = 0.25
        frameBodyPress.allowableMovement = 12
        frameBodyPress.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        frameBodyPress.gate = { [weak self] p in self?.frameBodyCanStart(at: p) ?? false }
        addGestureRecognizer(frameBodyPress)
    }

    /// 只有：白板、有選取中的區塊、按在那個區塊裡面、不是按在圖釘或標題這些記號上、沒有其他選取框
    private func frameBodyCanStart(at p: CGPoint) -> Bool {
        guard isBoard, !readOnly, !frameMode, shapeEditor == nil, let id = selectedFrameID,
              let f = boardFrames.first(where: { $0.id == id }), !f.isLocked, let q = boardPoint(p), f.rect.contains(q) else { return false }
        if let v = hitTest(p, with: nil), sequence(first: v, next: { $0.superview }).contains(where: { $0 is BoardMarkView }) {
            return false
        }
        return true
    }

    @objc private func handleFrameBodyPress(_ g: UILongPressGestureRecognizer) {
        if g.state == .began { bodyDragID = selectedFrameID }
        guard let id = bodyDragID else { return }
        frameTitleDragged(id, gesture: g)
        if g.state == .ended || g.state == .cancelled || g.state == .failed { bodyDragID = nil }
    }

    /// 這一點（畫面座標）在哪個區塊裡（好幾個疊在一起時選最小的那個）
    private func frameAt(_ p: CGPoint) -> UUID? {
        guard let q = boardPoint(p) else { return nil }
        return boardFrames.filter { $0.rect.contains(q) }
            .min(by: { $0.width * $0.height < $1.width * $1.height })?.id
    }

    /// 用一塊範圍（頁面座標）建立區塊：四周留一點空白，問名稱，建好後選取它
    func createFrame(around content: CGRect) {
        guard isBoard, !readOnly, let pv = boardPV, !content.isNull else { return }
        let full = CGRect(x: 0, y: 0, width: pv.page.spec.width, height: pv.page.spec.height)
        let rect = content.insetBy(dx: -40, dy: -40).intersection(full)
        guard !rect.isNull, rect.width > 1, rect.height > 1 else { return }
        let n = boardFrames.count + 1
        TextPrompt.show(title: "區塊的名稱", initial: "區塊 \(n)") { [weak self] text in
            guard let self = self else { return }
            var frames = self.boardFrames
            let frame = BoardFrame(name: text, x: rect.minX, y: rect.minY, width: rect.width, height: rect.height,
                                   color: (n - 1) % BoardFrame.palette.count)
            frames.append(frame)
            self.setBoardMarks(frames: frames, pins: self.boardPins)
            self.selectFrame(frame.id)
        }
    }

    @objc private func handleFramePan(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            let t = g.translation(in: self)
            frameStart = CGPoint(x: p.x - t.x, y: p.y - t.y)
            framePreview.path = nil
        case .changed:
            framePreview.path = UIBezierPath(rect: Self.rect(frameStart, p)).cgPath
        case .ended:
            framePreview.path = nil
            let r = Self.rect(frameStart, p)
            endFrameMode()
            guard let a = boardPoint(CGPoint(x: r.minX, y: r.minY)), let b = boardPoint(CGPoint(x: r.maxX, y: r.maxY)),
                  b.x - a.x > 40, b.y - a.y > 30 else {
                showMessage("rectangle.dashed", "方框太小，沒有建立區塊")
                return
            }
            let rect = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
            let n = boardFrames.count + 1
            if frameToolOn {                                   // 筆盒的區塊工具：不問名稱，直接建立（點標題可以改名）
                var frames = boardFrames
                frames.append(BoardFrame(name: "區塊 \(n)", x: rect.minX, y: rect.minY, width: rect.width, height: rect.height,
                                         color: (n - 1) % BoardFrame.palette.count))
                setBoardMarks(frames: frames, pins: boardPins)
                return
            }
            TextPrompt.show(title: "區塊的名稱", initial: "區塊 \(n)") { [weak self] text in
                guard let self = self else { return }
                var frames = self.boardFrames
                let frame = BoardFrame(name: text, x: rect.minX, y: rect.minY, width: rect.width, height: rect.height,
                                       color: (n - 1) % BoardFrame.palette.count)
                frames.append(frame)
                self.setBoardMarks(frames: frames, pins: self.boardPins)
                self.selectFrame(frame.id)
            }
        default:
            framePreview.path = nil
            endFrameMode()
        }
    }

    private static func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// 點區塊的標題：選取（出現工具列和右下角的把手）
    func selectFrame(_ id: UUID) {
        if readOnly { return }
        if editingFrameID != nil { finishFrameEditing() }
        hidePinBar()
        endTextSelection()
        dismissShapeEditor()
        selectedFrameID = id
        boardPV?.setSelectedFrame(id)
        frameBar.isHidden = false
        bringSubviewToFront(frameBar)
        refreshFrameBar()
        positionFrameBar()
    }

    func deselectFrame() {
        selectedFrameID = nil
        boardPV?.setSelectedFrame(nil)
        frameBar.isHidden = true
    }

    private func setUpFrameBar() {
        // v12.8.3：黑底小圓角（跟圖釘的一樣）；改名、顏色、放進畫面、收合／展開、鎖定、⋯（貼合內容、匯出、從這裡依序看）、刪除
        frameBar.backgroundColor = UIColor(white: 0.04, alpha: 0.96)
        frameBar.layer.cornerRadius = 12
        frameBar.isHidden = true
        let config = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        func make(_ symbol: String, tint: UIColor = UIColor.white) -> UIButton {
            let b = UIButton(type: .system)
            b.setImage(UIImage(systemName: symbol, withConfiguration: config), for: .normal)
            b.tintColor = tint
            frameBar.addSubview(b)
            return b
        }
        let rename = make("pencil")
        rename.addAction(UIAction { [weak self] _ in self?.renameSelectedFrame() }, for: .touchUpInside)
        let color = make("paintpalette")
        color.showsMenuAsPrimaryAction = true
        var colorActions: [UIMenuElement] = []
        for i in 0..<BoardFrame.palette.count {
            let swatch = UIImage(systemName: "circle.fill")?.withTintColor(BoardFrame.uiColor(i), renderingMode: .alwaysOriginal)
            colorActions.append(UIAction(title: BoardFrame.palette[i].name, image: swatch) { [weak self] _ in
                self?.recolorSelectedFrame(i)
            })
        }
        // 裡面的顏色（v12.17.63）
        var fillActions: [UIMenuElement] = [
            UIAction(title: "預設（外框色淡淡的）", image: UIImage(systemName: "circle.dashed")) { [weak self] _ in
                self?.refillSelectedFrame { $0.fill = nil; $0.fillAlpha = nil }
            },
            UIAction(title: "沒有底色", image: UIImage(systemName: "circle.slash")) { [weak self] _ in
                self?.refillSelectedFrame { $0.fillAlpha = 0 }
            }
        ]
        for (k, rgb) in TextBoxStyle.palette.compactMap({ $0 }).enumerated() {
            let swatch = UIImage(systemName: "circle.fill")?.withTintColor(TextBoxStyle.color(rgb), renderingMode: .alwaysOriginal)
            let name = k < BoardFrame.fillNames.count ? BoardFrame.fillNames[k] : "顏色 \(k + 1)"
            fillActions.append(UIAction(title: name, image: swatch) { [weak self] _ in
                self?.refillSelectedFrame { f in
                    f.fill = rgb
                    if f.fillAlpha == 0 { f.fillAlpha = nil }
                }
            })
        }
        let levels: [UIMenuElement] = BoardFrame.fillLevels.map { level in
            UIAction(title: level.name) { [weak self] _ in self?.refillSelectedFrame { $0.fillAlpha = level.alpha } }
        }
        color.menu = UIMenu(title: "顏色", children: [
            UIMenu(title: "外框", image: UIImage(systemName: "square"), children: colorActions),
            UIMenu(title: "裡面", image: UIImage(systemName: "square.fill"), children: fillActions),
            UIMenu(title: "裡面的深淺", image: UIImage(systemName: "circle.lefthalf.filled"), children: levels)
        ])
        let fit = make("arrow.up.left.and.arrow.down.right")
        fit.addAction(UIAction { [weak self] _ in
            if let id = self?.selectedFrameID { self?.jumpToFrame(id) }
        }, for: .touchUpInside)
        frameCollapseButton = make("rectangle.compress.vertical")
        frameCollapseButton.addAction(UIAction { [weak self] _ in self?.toggleCollapseSelectedFrame() }, for: .touchUpInside)
        frameLockButton = make("lock.open")
        frameLockButton.addAction(UIAction { [weak self] _ in self?.toggleLockSelectedFrame() }, for: .touchUpInside)
        let editInside = make("hand.point.up.left")             // 編輯裡面（v12.17.63）
        editInside.addAction(UIAction { [weak self] _ in self?.startFrameEditing() }, for: .touchUpInside)
        let more = make("ellipsis.circle")
        more.showsMenuAsPrimaryAction = true
        more.menu = UIMenu(children: [
            UIAction(title: "大小貼合裡面的東西", image: UIImage(systemName: "arrow.down.forward.and.arrow.up.backward")) { [weak self] _ in
                self?.fitSelectedFrameToContent()
            },
            UIAction(title: "匯出這個區塊（PDF）", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                self?.exportSelectedFrame()
            },
            UIAction(title: "從這裡開始依序看", image: UIImage(systemName: "play.rectangle")) { [weak self] _ in
                guard let self = self, let id = self.selectedFrameID,
                      let i = self.boardFrames.firstIndex(where: { $0.id == id }) else { return }
                self.startFrameTour(at: i)
            }
        ])
        frameDeleteButton = make("trash", tint: UIColor.systemRed)
        frameDeleteButton.showsMenuAsPrimaryAction = true
        frameDeleteButton.menu = UIMenu(title: "刪除區塊", children: [
            UIAction(title: "只刪方框（裡面的東西留著）", image: UIImage(systemName: "rectangle.dashed")) { [weak self] _ in
                self?.deleteSelectedFrame(withContent: false)
            },
            UIAction(title: "連裡面的東西一起刪", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.deleteSelectedFrame(withContent: true)
            }
        ])
        let buttons = [rename, color, editInside, fit, frameCollapseButton, frameLockButton, more, frameDeleteButton]
        for (i, b) in buttons.enumerated() {
            b.frame = CGRect(x: CGFloat(i) * 50 + 6, y: 2, width: 50, height: 44)
            if i > 0 {
                let line = UIView(frame: CGRect(x: CGFloat(i) * 50 + 6, y: 13, width: 1, height: 22))
                line.backgroundColor = UIColor(white: 1, alpha: 0.25)
                line.isUserInteractionEnabled = false
                frameBar.addSubview(line)
            }
        }
        frameBar.frame = CGRect(x: 0, y: 0, width: CGFloat(buttons.count) * 50 + 12, height: 48)
        addSubview(frameBar)
    }

    private var frameCollapseButton = UIButton(type: .system)
    private var frameLockButton = UIButton(type: .system)
    private var frameDeleteButton = UIButton(type: .system)

    /// 工具列上收合、鎖定鈕的樣子跟著選取中的區塊
    private func refreshFrameBar() {
        guard let id = selectedFrameID, let f = boardFrames.first(where: { $0.id == id }) else { return }
        let config = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        frameCollapseButton.setImage(UIImage(systemName: f.isCollapsed ? "rectangle.expand.vertical" : "rectangle.compress.vertical",
                                             withConfiguration: config), for: .normal)
        frameLockButton.setImage(UIImage(systemName: f.isLocked ? "lock.fill" : "lock.open", withConfiguration: config), for: .normal)
        frameLockButton.tintColor = f.isLocked ? UIColor.systemOrange : UIColor.white
        frameDeleteButton.isEnabled = !f.isLocked
        frameDeleteButton.alpha = f.isLocked ? 0.35 : 1
    }

    /// 鎖定的區塊不能拖、改大小、刪除、收合
    private func frameIsLocked(_ id: UUID) -> Bool {
        guard let f = boardFrames.first(where: { $0.id == id }), f.isLocked else { return false }
        showMessage("lock.fill", "這個區塊鎖住了（工具列的鎖頭可以解開）")
        return true
    }

    private func toggleLockSelectedFrame() {
        guard let id = selectedFrameID else { return }
        var frames = boardFrames
        guard let i = frames.firstIndex(where: { $0.id == id }) else { return }
        frames[i].locked = frames[i].isLocked ? nil : true
        setBoardMarks(frames: frames, pins: boardPins)
        refreshFrameBar()
        showMessage(frames[i].isLocked ? "lock.fill" : "lock.open", frames[i].isLocked ? "區塊鎖住了" : "區塊解鎖了")
    }

    /// 大小貼合裡面的東西（四周留 40）
    private func fitSelectedFrameToContent() {
        guard let id = selectedFrameID, !frameIsLocked(id), let f = boardFrames.first(where: { $0.id == id }),
              let pv = boardPV else { return }
        let m = members(of: f)
        var r = CGRect.null
        let strokes = pv.canvas.drawing.strokes
        for i in m.strokes where strokes.indices.contains(i) { r = r.union(strokes[i].renderBounds) }
        for box in model.images(of: pv.page.id) where m.images.contains(box.id) {
            r = r.union(SelectionEditorView.imageBounds(of: box))
        }
        let s = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
        for t in model.texts(of: pv.page.id) where m.texts.contains(t.id) {
            let shown = (pv.textViews[t.id]?.bounds.height ?? 0) / s           // 文字方塊在畫面上的高度換回頁面座標
            r = r.union(CGRect(x: t.x, y: t.y, width: t.width + 10, height: max(shown, t.fontSize * 1.6)))
        }
        for other in boardFrames where other.id != id && m.frames.contains(other.id) { r = r.union(other.rect) }
        for p in boardPins where m.pins.contains(p.id) { r = r.union(CGRect(x: p.x - 10, y: p.y - 30, width: 20, height: 30)) }
        guard !r.isNull else {
            showMessage("rectangle.dashed", "區塊裡沒有東西")
            return
        }
        let fitted = r.insetBy(dx: -40, dy: -40)
        var frames = boardFrames
        if let i = frames.firstIndex(where: { $0.id == id }) {
            frames[i].x = fitted.minX
            frames[i].y = fitted.minY
            frames[i].width = max(fitted.width, 80)
            frames[i].height = max(fitted.height, 60)
        }
        setBoardMarks(frames: frames, pins: boardPins)
    }

    /// 收合：裡面的東西收進區塊（白板上看不到、也不會被畫出來）；展開：放回來（區塊搬過的話跟著平移）。都可以復原
    private func toggleCollapseSelectedFrame() {
        guard let id = selectedFrameID, let f = boardFrames.first(where: { $0.id == id }), let pv = boardPV else { return }
        if f.isLocked {
            _ = frameIsLocked(id)
            return
        }
        let pageID = pv.page.id
        if let stash = f.stash {
            // 展開
            let dx = f.x - stash.originX
            let dy = f.y - stash.originY
            let move = CGAffineTransform(translationX: dx, y: dy)
            let saved = try? PKDrawing(data: stash.drawing)
            if saved == nil, !stash.drawing.isEmpty {             // v12.17.69：以前讀不出來也照樣展開，裡面的筆跡就跟著不見
                showMessage("exclamationmark.triangle", "區塊裡的筆跡讀不出來，先不展開（東西還收在區塊裡）")
                return
            }
            history.beginUndoGrouping()
            if let inside = saved?.strokes, !inside.isEmpty {
                let d = pv.canvas.drawing.addingStrokes(inside.map { $0.moved(by: move) })
                recordingSelection { pv.setDrawingRecorded(d) }
            }
            if !stash.images.isEmpty {
                let moved = stash.images.map { (b: ImageBox) -> ImageBox in
                    var n = b
                    n.x += dx
                    n.y += dy
                    n.again()
                    return n
                }
                let images = model.images(of: pageID) + moved
                setImagesRecorded(images, pageID: pageID)
                pv.syncImages(images)
            }
            if !stash.texts.isEmpty {
                let moved = stash.texts.map { (t: TextBox) -> TextBox in
                    var n = t
                    n.x += dx
                    n.y += dy
                    n.again()
                    return n
                }
                setTextsRecorded(model.texts(of: pageID) + moved, pageID: pageID)
            }
            var frames = boardFrames
            if let i = frames.firstIndex(where: { $0.id == id }) { frames[i].stash = nil }
            frames += stash.frames.map { (g: BoardFrame) -> BoardFrame in
                var n = g
                n.x += dx
                n.y += dy
                return n
            }
            let pins = boardPins + stash.pins.map { (p: BoardPin) -> BoardPin in
                var n = p
                n.x += dx
                n.y += dy
                return n
            }
            setBoardMarks(frames: frames, pins: pins)
            history.endUndoGrouping()
            showMessage("rectangle.expand.vertical", "區塊展開了")
        } else {
            // 收合
            let m = members(of: f)
            let (kept, taken) = pv.canvas.drawing.takingStrokes(m.strokes)
            let images = model.images(of: pageID)
            let texts = model.texts(of: pageID)
            var stash = FrameStash(originX: f.x, originY: f.y, drawing: PKDrawing(strokes: taken).dataRepresentation())
            var inside = StashContent()
            inside.strokes = taken
            inside.images = images.filter { m.images.contains($0.id) }
            inside.texts = texts.filter { m.texts.contains($0.id) }
            inside.tieInk(on: pv)                                 // 哪幾筆是誰的先記好（v12.20.0）
            stash.images = inside.images
            stash.texts = inside.texts
            stash.frames = boardFrames.filter { $0.id != id && m.frames.contains($0.id) }
            stash.pins = boardPins.filter { m.pins.contains($0.id) }
            history.beginUndoGrouping()
            if !taken.isEmpty { recordingSelection { pv.setDrawingRecorded(kept) } }
            if !stash.images.isEmpty {
                let rest = images.filter { !m.images.contains($0.id) }
                setImagesRecorded(rest, pageID: pageID)
                pv.syncImages(rest)
            }
            if !stash.texts.isEmpty { setTextsRecorded(texts.filter { !m.texts.contains($0.id) }, pageID: pageID) }
            var frames = boardFrames.filter { $0.id == id || !m.frames.contains($0.id) }
            if let i = frames.firstIndex(where: { $0.id == id }) { frames[i].stash = stash }
            setBoardMarks(frames: frames, pins: boardPins.filter { !m.pins.contains($0.id) })
            history.endUndoGrouping()
            let count = taken.count + stash.images.count + stash.texts.count + stash.frames.count + stash.pins.count
            showMessage("rectangle.compress.vertical", count == 0 ? "區塊收合了（裡面沒有東西）" : "區塊收合了，裡面的東西收起來了")
        }
        refreshFrameBar()
    }

    // 依序看區塊（像投影片；v12.8.3）：照區塊清單的順序，上面出現 ◀ 第幾個／名稱 ▶ ✕

    private var tourIndex: Int?
    private let tourBar = BoardMarkView()
    private let tourLabel = UILabel()

    func startFrameTour(at index: Int) {
        guard isBoard, !boardFrames.isEmpty else {
            showMessage("play.rectangle", "還沒有區塊")
            return
        }
        if tourBar.subviews.isEmpty { buildTourBar() }
        deselectFrame()
        hidePinBar()
        tourIndex = min(max(index, 0), boardFrames.count - 1)
        tourBar.isHidden = false
        bringSubviewToFront(tourBar)
        showTourFrame()
    }

    private func buildTourBar() {
        tourBar.backgroundColor = UIColor(white: 0.04, alpha: 0.92)
        tourBar.layer.cornerRadius = 24
        tourBar.isHidden = true
        let config = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        let prev = UIButton(type: .system)
        prev.setImage(UIImage(systemName: "chevron.left", withConfiguration: config), for: .normal)
        prev.addAction(UIAction { [weak self] _ in self?.stepFrameTour(-1) }, for: .touchUpInside)
        let next = UIButton(type: .system)
        next.setImage(UIImage(systemName: "chevron.right", withConfiguration: config), for: .normal)
        next.addAction(UIAction { [weak self] _ in self?.stepFrameTour(1) }, for: .touchUpInside)
        let close = UIButton(type: .system)
        close.setImage(UIImage(systemName: "xmark", withConfiguration: config), for: .normal)
        close.addAction(UIAction { [weak self] _ in self?.endFrameTour() }, for: .touchUpInside)
        for b in [prev, next, close] {
            b.tintColor = UIColor.white
            tourBar.addSubview(b)
        }
        tourLabel.textColor = UIColor.white
        tourLabel.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        tourLabel.textAlignment = .center
        tourBar.addSubview(tourLabel)
        prev.frame = CGRect(x: 6, y: 0, width: 48, height: 48)
        tourLabel.frame = CGRect(x: 54, y: 0, width: 220, height: 48)
        next.frame = CGRect(x: 274, y: 0, width: 48, height: 48)
        close.frame = CGRect(x: 328, y: 0, width: 48, height: 48)
        tourBar.frame = CGRect(x: 0, y: 0, width: 382, height: 48)
        addSubview(tourBar)
    }

    private func stepFrameTour(_ step: Int) {
        guard let i = tourIndex, !boardFrames.isEmpty else { return }
        tourIndex = (i + step + boardFrames.count) % boardFrames.count       // 最後一個的下一個回到第一個
        showTourFrame()
    }

    private func showTourFrame() {
        guard let i = tourIndex, boardFrames.indices.contains(i) else {
            endFrameTour()
            return
        }
        let f = boardFrames[i]
        tourLabel.text = "\(i + 1)／\(boardFrames.count)　\(f.name.isEmpty ? "區塊" : f.name)"
        tourBar.frame.origin = CGPoint(x: (bounds.width - tourBar.bounds.width) / 2, y: topReserved + 10)
        jumpToFrame(f.id)
    }

    func endFrameTour() {
        tourIndex = nil
        tourBar.isHidden = true
    }

    /// 區塊清單拖曳排順序（v12.8.3）：順序就是「依序看」、「匯出所有區塊」的順序
    func moveFrames(from source: IndexSet, to destination: Int) {
        var frames = boardFrames
        frames.move(fromOffsets: source, toOffset: destination)
        setBoardMarks(frames: frames, pins: boardPins)
    }

    /// 區塊照位置排（由上到下、由左到右）
    func sortFramesByPosition() {
        let frames = boardFrames.sorted { (a: BoardFrame, b: BoardFrame) -> Bool in
            if abs(a.y - b.y) > 1 { return a.y < b.y }
            return a.x < b.x
        }
        setBoardMarks(frames: frames, pins: boardPins)
    }

    /// 匯出所有區塊：照清單的順序，一個區塊一頁（v12.8.3；v12.17.79 改用 Exporter）
    func exportAllFrames() { QuickExport.allFrames(model) }

    private func positionFrameBar() {
        guard let id = selectedFrameID, !frameBar.isHidden, let pv = boardPV,
              let title = pv.frameTitles[id] else { return }
        let t = pv.convert(title.frame, to: self)
        var y = t.minY - 10 - frameBar.bounds.height
        if y < topReserved + 8, let f = boardFrames.first(where: { $0.id == id }) {
            let s = pv.bounds.width / max(pv.page.spec.width, 1)
            let bottom = pv.convert(CGPoint(x: 0, y: f.rect.maxY * s), to: self).y
            y = min(bottom + 16, bounds.height - 60)
        }
        let x = min(max(t.minX, 8), max(8, bounds.width - frameBar.bounds.width - 8))
        frameBar.frame.origin = clearOfPens(CGRect(origin: CGPoint(x: x, y: max(y, topReserved + 8)), size: frameBar.bounds.size)).origin
    }

    private func renameSelectedFrame() {
        guard let id = selectedFrameID, let f = boardFrames.first(where: { $0.id == id }) else { return }
        TextPrompt.show(title: "區塊的名稱", initial: f.name) { [weak self] text in
            guard let self = self else { return }
            var frames = self.boardFrames
            if let i = frames.firstIndex(where: { $0.id == id }) { frames[i].name = text }
            self.setBoardMarks(frames: frames, pins: self.boardPins)
        }
    }

    // MARK: Claude 連線用（v12.17.63）

    /// 區塊連裡面的東西一起移動（跟拖標題一樣，一步上一步）
    func remoteMoveFrame(_ id: UUID, by delta: CGPoint) throws {
        guard let pv = boardPV, let f = boardFrames.first(where: { $0.id == id }) else { throw RemoteError(404, "找不到區塊") }
        if f.isLocked { throw RemoteError(400, "區塊「\(f.name)」鎖住了，要先 locked:false") }
        if f.isCollapsed { throw RemoteError(400, "區塊「\(f.name)」收合著，要先 collapsed:false") }
        let d = FrameDrag(id: id, start: .zero, members: members(of: f), original: pv.canvas.drawing, shot: nil, shotOrigin: .zero)
        applyFrameMove(d, delta: delta, on: pv)
    }

    /// 區塊收合／展開、大小貼合裡面的東西
    func remoteFrameAction(_ id: UUID, collapse: Bool?, fit: Bool) throws {
        guard let f = boardFrames.first(where: { $0.id == id }) else { throw RemoteError(404, "找不到區塊") }
        if f.isLocked { throw RemoteError(400, "區塊「\(f.name)」鎖住了，要先 locked:false") }
        let keep = selectedFrameID
        selectedFrameID = id
        if let c = collapse, c != f.isCollapsed { toggleCollapseSelectedFrame() }
        if fit, !(boardFrames.first(where: { $0.id == id })?.isCollapsed ?? false) { fitSelectedFrameToContent() }
        selectedFrameID = keep
        if keep != nil { refreshFrameBar(); positionFrameBar() }
    }

    /// 上一步／重做（回傳做完後還能不能再上一步、重做）
    func remoteUndo(redo: Bool, times: Int) -> (done: Int, canUndo: Bool, canRedo: Bool) {
        endTextSelection()
        dismissShapeEditor()
        var n = 0
        for _ in 0 ..< max(1, min(times, 50)) {
            if redo {
                guard history.canRedo else { break }
                history.redo()
            } else {
                guard history.canUndo else { break }
                history.undo()
            }
            n += 1
        }
        return (n, history.canUndo, history.canRedo)
    }

    private func refillSelectedFrame(_ change: (inout BoardFrame) -> Void) {
        guard let id = selectedFrameID else { return }
        var frames = boardFrames
        guard let i = frames.firstIndex(where: { $0.id == id }) else { return }
        change(&frames[i])
        setBoardMarks(frames: frames, pins: boardPins)
    }

    // MARK: 區塊「編輯裡面」（v12.17.63）
    // 平常點區塊裡任何地方都是選取整個區塊；按工具列的手指鈕才能點、拖裡面的東西。點區塊外面結束：
    // 這段時間動過、新加的東西，沒整個拉出去但超出邊界的，拉回區塊裡（整個拉出去的當作拿出來，不動）

    private(set) var editingFrameID: UUID?
    private var editingBefore: (texts: [TextBox], images: [ImageBox])?

    func startFrameEditing() {
        guard let id = selectedFrameID, let pv = boardPV else { return }
        deselectFrame()
        editingFrameID = id
        editingBefore = (model.texts(of: pv.page.id), model.images(of: pv.page.id))
        pv.setEditingFrame(id)
        showMessage("hand.point.up.left", "可以點、拖區塊裡的東西了（點區塊外面結束）")
    }

    /// 結束「編輯裡面」；回傳拉回區塊裡幾個（自動測試用）
    @discardableResult
    func finishFrameEditing() -> Int {
        guard let id = editingFrameID, let pv = boardPV else { return 0 }
        editingFrameID = nil
        pv.setEditingFrame(nil)
        let before = editingBefore
        editingBefore = nil
        endTextSelection()
        endImageSelection()
        guard let f = boardFrames.first(where: { $0.id == id }), !f.isCollapsed, let before else { return 0 }
        let r = f.rect
        let oldTexts = Dictionary(before.texts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let oldImages = Dictionary(before.images.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func pulled(_ rect: CGRect) -> CGPoint? {
            guard rect.intersects(r), !r.contains(rect) else { return nil }      // 整個在裡面、整個在外面：不動
            var dx: CGFloat = 0
            var dy: CGFloat = 0
            if rect.width > r.width - 8 { dx = r.minX + 4 - rect.minX }
            else if rect.minX < r.minX + 4 { dx = r.minX + 4 - rect.minX }
            else if rect.maxX > r.maxX - 4 { dx = r.maxX - 4 - rect.maxX }
            if rect.height > r.height - 8 { dy = r.minY + 4 - rect.minY }
            else if rect.minY < r.minY + 4 { dy = r.minY + 4 - rect.minY }
            else if rect.maxY > r.maxY - 4 { dy = r.maxY - 4 - rect.maxY }
            return dx == 0 && dy == 0 ? nil : CGPoint(x: dx, y: dy)
        }
        var count = 0
        var texts = model.texts(of: pv.page.id)
        for i in texts.indices where oldTexts[texts[i].id] != texts[i] {
            let rect = pv.textViews[texts[i].id]?.linkRect ?? CGRect(x: texts[i].x, y: texts[i].y, width: 40, height: 20)
            if let d = pulled(rect) {
                texts[i].x += d.x
                texts[i].y += d.y
                count += 1
            }
        }
        var images = model.images(of: pv.page.id)
        for i in images.indices where oldImages[images[i].id] != images[i] && images[i].file != ImageBox.groupProxyFile {
            if let d = pulled(SelectionEditorView.imageBounds(of: images[i])) {
                images[i].x += d.x
                images[i].y += d.y
                count += 1
            }
        }
        guard count > 0 else { return 0 }
        history.beginUndoGrouping()
        setTextsRecorded(texts, pageID: pv.page.id)
        setImagesRecorded(images, pageID: pv.page.id)
        history.endUndoGrouping()
        showMessage("rectangle.inset.filled", "\(count) 個超出邊界的東西拉回區塊裡了")
        return count
    }

    private func frameContains(_ id: UUID, _ p: CGPoint) -> Bool {
        guard let f = boardFrames.first(where: { $0.id == id }), let q = boardPoint(p) else { return false }
        return f.rect.contains(q)
    }

    /// 點的地方是目前選取中的文字方塊、圖片：照舊交給它們（例如剛點兩下新增、正在打字的方塊）
    private func tapKeepsCurrentSelection(at p: CGPoint) -> Bool {
        if let tv = activeText, textBox(at: p) === tv { return true }
        if let editor = imageEditor, let hit = imageHit(at: p), hit.1.id == editor.box.id { return true }
        return false
    }

    private func recolorSelectedFrame(_ color: Int) {
        guard let id = selectedFrameID else { return }
        var frames = boardFrames
        guard let i = frames.firstIndex(where: { $0.id == id }) else { return }
        frames[i].color = color
        setBoardMarks(frames: frames, pins: boardPins)
    }

    /// 點區塊清單：整個區塊放進畫面
    func jumpToFrame(_ id: UUID) {
        guard let f = boardFrames.first(where: { $0.id == id }), bounds.width > 0 else {
            if let tag = packHolding(id) { showPacked(tag) }
            return
        }
        rememberPlace(before: nil)                                   // 跳回記號（v12.16.1）
        let s = min((bounds.width * 0.9) / max(f.width, 1), (bounds.height * 0.8) / max(f.height, 1))
        boardShow(center: CGPoint(x: f.rect.midX, y: f.rect.midY), zoom: s / max(baseScale, 0.0001))
    }

    /// 區塊裡有哪些東西：筆跡（中心在裡面）、圖片（中心在裡面）、文字方塊（左上角在裡面）、整個在裡面的區塊、圖釘
    private struct FrameMembers {
        var strokes: [Int] = []
        var images = Set<UUID>()
        var texts = Set<UUID>()
        var frames = Set<UUID>()
        var pins = Set<UUID>()
    }

    private func members(of f: BoardFrame) -> FrameMembers {
        var m = FrameMembers()
        guard let pv = boardPV else { return m }
        let r = f.rect
        for (i, stroke) in pv.canvas.drawing.strokes.enumerated() {
            let b = stroke.renderBounds
            if r.contains(CGPoint(x: b.midX, y: b.midY)) { m.strokes.append(i) }
        }
        for box in model.images(of: pv.page.id) {
            let b = SelectionEditorView.imageBounds(of: box)                  // 縮成小圖的用小圖的位置（v12.8.3）
            if r.contains(CGPoint(x: b.midX, y: b.midY)) { m.images.insert(box.id) }
        }
        for t in model.texts(of: pv.page.id) where r.contains(CGPoint(x: t.x, y: t.y)) { m.texts.insert(t.id) }
        for other in boardFrames where r.contains(other.rect) { m.frames.insert(other.id) }
        for p in boardPins where r.contains(CGPoint(x: p.x, y: p.y)) { m.pins.insert(p.id) }
        m.frames.insert(f.id)
        return m
    }

    private func deleteSelectedFrame(withContent: Bool) {
        guard let id = selectedFrameID, !frameIsLocked(id), let f = boardFrames.first(where: { $0.id == id }),
              let pv = boardPV else { return }
        deselectFrame()
        guard withContent else {
            setBoardMarks(frames: boardFrames.filter { $0.id != id }, pins: boardPins)
            return
        }
        let m = members(of: f)
        history.beginUndoGrouping()
        if !m.strokes.isEmpty {
            let d = pv.canvas.drawing.removingStrokes(m.strokes)
            recordingSelection { pv.setDrawingRecorded(d) }
        }
        if !m.images.isEmpty { setImagesRecorded(model.images(of: pv.page.id).filter { !m.images.contains($0.id) }, pageID: pv.page.id) }
        if !m.texts.isEmpty { setTextsRecorded(model.texts(of: pv.page.id).filter { !m.texts.contains($0.id) }, pageID: pv.page.id) }
        setBoardMarks(frames: boardFrames.filter { !m.frames.contains($0.id) }, pins: boardPins.filter { !m.pins.contains($0.id) })
        history.endUndoGrouping()
    }

    private func exportSelectedFrame() {
        guard let id = selectedFrameID else { return }
        QuickExport.board(model, parts: [id.uuidString])
    }

    // 拖區塊的標題：整個區塊連裡面的東西一起移動。拖曳中只移動一張截圖，放手才真的搬

    private struct FrameDrag {
        var id: UUID
        var start: CGPoint                 // 按下去的位置（頁面視圖的座標）
        var members: FrameMembers
        var original: PKDrawing
        var shot: UIView?
        var shotOrigin: CGPoint
    }
    private var frameDrag: FrameDrag?
    private var frameScroller: FrameDragScroller?         // 拖區塊到畫面邊緣自動捲動（v12.17.63）
    private var frameDragFinger = CGPoint.zero             // 手指在這個畫面上的位置（捲動時重新換算到頁面）

    /// 自動捲動後：截圖跟著手指（手指在畫面上沒動，但頁面捲走了）
    fileprivate func frameDragFollowScroll() {
        guard let d = frameDrag, let pv = boardPV else { return }
        let p = pv.convert(frameDragFinger, from: self)
        d.shot?.frame.origin = CGPoint(x: d.shotOrigin.x + p.x - d.start.x, y: d.shotOrigin.y + p.y - d.start.y)
    }

    func frameTitleDragged(_ id: UUID, gesture g: UILongPressGestureRecognizer) {
        guard !readOnly, let pv = boardPV else { return }
        let p = g.location(in: pv)
        switch g.state {
        case .began:
            guard !frameIsLocked(id), let f = boardFrames.first(where: { $0.id == id }) else { return }
            let s = pv.bounds.width / max(pv.page.spec.width, 1)
            let m = members(of: f)
            let area = CGRect(x: f.rect.minX * s, y: f.rect.minY * s - 36, width: f.rect.width * s, height: f.rect.height * s + 36)
            let woke = pv.showFar(in: f.rect)                  // 很大的區塊：遠的圖、方塊也要在截圖裡（剛拿出來的要先畫一次）
            let shot = pv.resizableSnapshotView(from: area, afterScreenUpdates: woke, withCapInsets: UIEdgeInsets.zero)
            shot?.frame = area
            shot?.isUserInteractionEnabled = false
            shot?.alpha = 0.92
            let original = pv.canvas.drawing
            // 原本的東西先藏起來
            if !m.strokes.isEmpty { pv.replaceSilently(original.removingStrokes(m.strokes), updateBaseline: false) }
            for id in m.images { pv.imageViews[id]?.isHidden = true }
            for id in m.texts { pv.textViews[id]?.isHidden = true }
            pv.setHiddenMarks(m.frames.union(m.pins))
            if let shot = shot { pv.addSubview(shot) }
            frameDrag = FrameDrag(id: id, start: p, members: m, original: original, shot: shot, shotOrigin: area.origin)
            frameScroller = FrameDragScroller(host: self, pageView: pv)
            frameDragFinger = g.location(in: self)
            frameBar.isHidden = true
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .changed:
            guard let d = frameDrag else { return }
            d.shot?.frame.origin = CGPoint(x: d.shotOrigin.x + p.x - d.start.x, y: d.shotOrigin.y + p.y - d.start.y)
            frameDragFinger = g.location(in: self)
            selectionDragged(to: frameDragFinger, box: .null)
        case .ended, .cancelled, .failed:
            guard let d = frameDrag else { return }
            frameDrag = nil
            stopAutoScroll()
            frameScroller = nil
            d.shot?.removeFromSuperview()
            for id in d.members.images { pv.imageViews[id]?.isHidden = false }
            for id in d.members.texts { pv.textViews[id]?.isHidden = false }
            pv.setHiddenMarks([])
            if selectedFrameID != nil { frameBar.isHidden = false }
            let s = pv.bounds.width / max(pv.page.spec.width, 1)
            let delta = CGPoint(x: (p.x - d.start.x) / max(s, 0.0001), y: (p.y - d.start.y) / max(s, 0.0001))
            if g.state != .ended || hypot(delta.x * s, delta.y * s) < 2 {
                if !d.members.strokes.isEmpty { pv.putBack(d.original, updateBaseline: false) }
                positionFrameBar()
                return
            }
            applyFrameMove(d, delta: delta, on: pv)
        default:
            break
        }
    }

    /// 真的把區塊和裡面的東西搬過去（合成一步復原）
    private func applyFrameMove(_ d: FrameDrag, delta: CGPoint, on pv: NotePageView) {
        let move = CGAffineTransform(translationX: delta.x, y: delta.y)
        // 裡面的方塊、照片上的筆跡一起搬：時間重新算（v12.20.0）
        var inside = StashContent()
        let all = d.original.strokes
        inside.strokes = d.members.strokes.filter { all.indices.contains($0) }.map { all[$0] }
        inside.texts = model.texts(of: pv.page.id).filter { d.members.texts.contains($0.id) }
        inside.images = model.images(of: pv.page.id).filter { d.members.images.contains($0.id) }
        inside.tieInk(on: pv)
        let ties = inside.ties
        history.beginUndoGrouping()
        if !d.members.strokes.isEmpty {
            let drawing = d.original.movingStrokes(d.members.strokes, by: move)
            recordingSelection { pv.setDrawingRecorded(drawing, undoTo: d.original) }
        }
        if !d.members.images.isEmpty {
            let images = model.images(of: pv.page.id).map { (box: ImageBox) -> ImageBox in
                guard d.members.images.contains(box.id) else { return box }
                var b = box
                b.x += delta.x
                b.y += delta.y
                b.tie = ties[b.id]
                return b
            }
            setImagesRecorded(images, pageID: pv.page.id)
        }
        if !d.members.texts.isEmpty {
            let texts = model.texts(of: pv.page.id).map { (t: TextBox) -> TextBox in
                guard d.members.texts.contains(t.id) else { return t }
                var b = t
                b.x += delta.x
                b.y += delta.y
                b.tie = ties[b.id]
                return b
            }
            setTextsRecorded(texts, pageID: pv.page.id)
        }
        let frames = boardFrames.map { (f: BoardFrame) -> BoardFrame in
            guard d.members.frames.contains(f.id) else { return f }
            var g = f
            g.x += delta.x
            g.y += delta.y
            return g
        }
        let pins = boardPins.map { (p: BoardPin) -> BoardPin in
            guard d.members.pins.contains(p.id) else { return p }
            var q = p
            q.x += delta.x
            q.y += delta.y
            return q
        }
        setBoardMarks(frames: frames, pins: pins)
        history.endUndoGrouping()
        positionFrameBar()
    }

    // 拖右下角的把手：調整區塊大小（裡面的東西不動）
    private var resizeStart: (rect: CGRect, point: CGPoint)?

    func frameHandleDragged(_ id: UUID, gesture g: UILongPressGestureRecognizer) {
        guard !readOnly, let pv = boardPV, let f = boardFrames.first(where: { $0.id == id }) else { return }
        let p = g.location(in: pv)
        let s = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
        switch g.state {
        case .began:
            if frameIsLocked(id) { return }
            resizeStart = (f.rect, p)
            frameBar.isHidden = true
        case .changed:
            guard let start = resizeStart else { return }
            let w = max(80, start.rect.width + (p.x - start.point.x) / s)
            let h = max(60, start.rect.height + (p.y - start.point.y) / s)
            pv.layoutBoardMarks(overrides: [id: CGRect(x: start.rect.minX, y: start.rect.minY, width: w, height: h)])
        case .ended, .cancelled, .failed:
            guard let start = resizeStart else { return }
            resizeStart = nil
            frameBar.isHidden = selectedFrameID == nil
            let w = max(80, start.rect.width + (p.x - start.point.x) / s)
            let h = max(60, start.rect.height + (p.y - start.point.y) / s)
            var frames = boardFrames
            if g.state == .ended, let i = frames.firstIndex(where: { $0.id == id }) {
                frames[i].width = w
                frames[i].height = h
                setBoardMarks(frames: frames, pins: boardPins)
            } else {
                pv.layoutBoardMarks()
            }
            positionFrameBar()
        default:
            break
        }
    }

    /// 加大白板（v12.5）：往右、往下各加一倍，已經寫的東西不動。沒有復原（要的話從歷史版本恢復）
    /// 白板的格線、底色（v12.8：取代「變更範本」，大小不會動到）。深淺換了：黑白筆跡跟著對調，才看得到
    func setBoardPaper(_ paper: PaperStyle) {
        guard isBoard, !readOnly, let page = model.notebook.rows.first?.pages.first, page.paperStyle != paper else { return }
        flushAll()
        overviewCache = nil                                    // 縮放時墊的低解析度圖也要換底色
        applyTemplate(paper: paper, cover: nil, toAll: true, size: nil, swapInk: page.paperStyle.isDark != paper.isDark)
        updateBoardWindow(force: true)
    }

    func enlargeBoard() {
        guard isBoard, let row = model.notebook.rows.first, let page = row.pages.first else { return }
        guard page.spec.width < 400 * 595 else {
            showMessage("exclamationmark.triangle", "白板已經是最大了")
            return
        }
        flushAll()
        autoSnapshot(reason: "加大白板前")
        endTextSelection()
        dismissShapeEditor()
        endImageSelection()
        model.notebook.rows[0].pages[0].spec.width = page.spec.width * 2
        model.notebook.rows[0].pages[0].spec.height = page.spec.height * 2
        model.save()
        // 頁面的大小變了：舊的頁面視圖拿掉，重新建立
        if let pv = pageViews[page.id] {
            pv.discard()
            toolPicker.removeObserver(pv.canvas)
            pv.removeFromSuperview()
            pageViews[page.id] = nil
        }
        rebuild()
        updateBoardWindow(force: true)
        showMessage("arrow.up.left.and.arrow.down.right", "白板加大了（往右、往下各加一倍）")
    }

    private var baseScale: CGFloat {
        let widest = model.notebook.rows.flatMap { $0.pages }.map { $0.spec.width }.max() ?? 595
        return max(0.05, (bounds.width - 2 * margin) / widest)
    }

    private var scale: CGFloat { baseScale * zoom }

    private func layoutDocument() {
        guard bounds.width > 0 else { return }
        let s = scale
        let viewWidth = bounds.width
        var y = topInset
        var spans: [(top: CGFloat, bottom: CGFloat)] = []
        for row in model.notebook.rows {
            guard let rv = rowViews[row.id] else { continue }
            let h = (row.pages.map { $0.spec.height }.max() ?? 842) * s
            spans.append((y, y + h))
            rv.frame = CGRect(x: 0, y: y, width: viewWidth, height: h)
            rv.mainIndex = row.mainIndex
            rv.layoutPages(scale: s, margin: margin)
            y += h + rowGap
        }
        rowSpans = spans.count == model.notebook.rows.count ? spans : []      // 下面改 contentSize 會觸發捲動，要先放好
        let contentHeight = y - rowGap + topInset
        container.frame = CGRect(x: 0, y: 0, width: viewWidth, height: contentHeight)
        outer.contentSize = CGSize(width: viewWidth, height: contentHeight)
        topPull.center = CGPoint(x: viewWidth / 2, y: -55)
        bottomPull.center = CGPoint(x: viewWidth / 2, y: contentHeight + 60)
        if !model.placeMarks.isEmpty || !placeFlags.isEmpty { refreshPlaceFlags() }   // 跳回記號的旗子跟著頁面
    }

    /// 依照資料重新整理所有列；頁面視圖只建立畫面附近的（見 updateLoadedPages）
    func rebuild() {
        var liveRows = Set<UUID>()
        var livePages = Set<UUID>()
        for row in model.notebook.rows {
            liveRows.insert(row.id)
            let rv: PageRowView
            if let existing = rowViews[row.id] {
                rv = existing
            } else {
                rv = PageRowView(rowID: row.id, host: self)
                rv.currentIndex = row.mainIndex
                rv.showsHorizontalScrollIndicator = false             // 白板的位置條自己畫（v12.6）
                if isBoard {
                    rv.decelerationRate = .normal
                    rv.panGestureRecognizer.maximumNumberOfTouches = 1     // 白板：兩根手指留給縮放（v12.8.5）
                }
                rv.panGestureRecognizer.minimumNumberOfTouches = cropMode ? 2 : 1     // 截圖中：兩指捲動
                rowViews[row.id] = rv
                container.addSubview(rv)
            }
            rv.pages = row.pages
            for page in row.pages {
                livePages.insert(page.id)
                // 旁頁搬到別列（概覽裡拖）：頁面視圖也要搬過去，不然還留在原本那一列上（v12.17.69）
                if let pv = pageViews[page.id], pv.superview !== rv { rv.addSubview(pv) }
            }
            if !row.pages.indices.contains(rv.currentIndex) { rv.currentIndex = row.mainIndex }
        }
        for (id, rv) in rowViews where !liveRows.contains(id) {
            rv.removeFromSuperview()
            rowViews[id] = nil
        }
        for (id, pv) in pageViews where !livePages.contains(id) {
            if shapeEditor?.pageView === pv { dismissShapeEditor() }
            pv.discard()
            toolPicker.removeObserver(pv.canvas)
            pv.removeFromSuperview()
            pageViews[id] = nil
        }
        container.bringSubviewToFront(topPull)
        container.bringSubviewToFront(bottomPull)
        outer.showsVerticalScrollIndicator = false                     // 白板的位置條自己畫（v12.6，系統的會跑錯位置）
        // 白板：點最上面（狀態列、左上的名稱附近）不要捲到最上面（v12.15.4，使用者：點名稱會跳到白板別的地方）
        outer.scrollsToTop = !isBoard
        if isBoard { setUpBoardHUD() } else { setUpPageZoomHUD() }
        layoutDocument()
        updateLoadedPages()
        updateBoardWindow(force: true)
    }

    func loadedPageView(_ id: UUID) -> NotePageView? { pageViews[id] }

    private func makePageView(_ page: NotePage, in rv: PageRowView) -> NotePageView {
        let pv = NotePageView(page: page)
        pv.host = self
        pv.refreshTapeStates()
        pageViews[page.id] = pv
        rv.addSubview(pv)
        pv.applyTool(scaledTool(lastTool, for: page))
        pv.canvas.drawingGestureRecognizer.isEnabled = canvasDrawingAllowed && !readOnly
        if pagesInverted { pv.setInverted(InvertLook.saved) }
        if textSelectMode { attachTextLayer(pv) }
        pv.syncStickyInk()
        if isBoard {                                           // 白板：區塊、圖釘（v12.7）
            pv.syncBoardMarks(frames: model.notebook.frames ?? [], pins: model.notebook.pins ?? [])
        } else if boardPins.contains(where: { $0.pageID == page.id }) {   // 筆記本的圖釘（v12.9）
            pv.syncBoardMarks(frames: [], pins: boardPins.filter { $0.pageID == page.id })
        }
        return pv
    }

    /// 離畫面太遠的頁面：先存檔，再釋放記憶體
    private func unloadPageView(_ id: UUID) {
        guard let pv = pageViews[id] else { return }
        if activeText?.pageID == id { endTextSelection() }      // 正在輸入的那一頁要釋放：先結束文字方塊
        if shapeEditor?.pageView === pv { dismissShapeEditor() }
        pv.flush()
        pv.cancelBackground()
        toolPicker.removeObserver(pv.canvas)
        pv.removeFromSuperview()
        pageViews[id] = nil
    }

    /// 上下緣碰到 lo～hi 的那幾列（二分搜尋；沒有排版資料時才一列一列看）
    private func rows(from lo: CGFloat, to hi: CGFloat) -> Range<Int> {
        let spans = rowSpans
        guard spans.count == model.notebook.rows.count, !spans.isEmpty else {
            let hit = model.notebook.rows.indices.filter { i in
                guard let f = rowViews[model.notebook.rows[i].id]?.frame else { return false }
                return f.maxY >= lo && f.minY <= hi
            }
            guard let a = hit.first, let b = hit.last else { return 0..<0 }
            return a..<(b + 1)
        }
        var a = 0, b = spans.count                              // 第一列「下緣 >= lo」
        while a < b {
            let m = (a + b) / 2
            if spans[m].bottom >= lo { b = m } else { a = m + 1 }
        }
        var end = a
        while end < spans.count, spans[end].top <= hi { end += 1 }
        return a..<end
    }

    /// 只保留畫面上下各一個畫面範圍內的頁面；一本幾百頁的 PDF 也不會一次全部載入。
    /// v12.17.69（使用者：筆跡、圖片多的時候要順）：看得到的馬上建；上下一個畫面裡還看不到的排隊、一格建一頁
    /// （以前一列有幾張旁頁就在捲動的那一格一次全建，那一格就頓住；打開筆記本時也要等附近的頁全部建完才看得到）
    private func updateLoadedPages() {
        guard bounds.width > 0, !isPinching else { return }
        let h = max(outer.bounds.height, 1)
        let top = outer.contentOffset.y
        // 1. 離太遠的拆掉（多留四分之一個畫面：在邊界來回捲不會一直拆了又建）
        for (id, pv) in Array(pageViews) {
            guard let rv = pv.superview as? PageRowView else { continue }
            if rv.frame.maxY >= top - h * 1.25, rv.frame.minY <= top + h * 2.25 { continue }
            if shapeEditor?.pageView === pv { continue }        // 正在拖的選取框所在的頁先留著
            unloadPageView(id)
        }
        // 2. 看得到的馬上建，其他的排隊（近的在前面；同一列的旁頁排在各列目前那一頁後面）
        var later: [(cost: CGFloat, item: WaitingPage)] = []
        let list = model.notebook.rows
        for r in rows(from: top - h, to: top + h * 2) {
            guard let rv = rowViews[list[r].id] else { continue }
            let pages = list[r].pages
            let gap = max(0, rv.frame.minY - (top + h), top - rv.frame.maxY)
            // 畫面外的、剛跳過來的列：主頁的左右位置跟其他列對齊
            if gap > 0 || !pages.contains(where: { pageViews[$0.id] != nil }) { alignRow(rv) }
            guard pages.contains(where: { pageViews[$0.id] == nil }) else { continue }
            buildVisiblePages(in: rv, pages: pages)
            for (i, page) in pages.enumerated() where pageViews[page.id] == nil {
                let aside = abs(i - rv.currentIndex)
                later.append((gap + CGFloat(aside) * h, WaitingPage(row: list[r].id, page: page.id, aside: aside > 0)))
            }
        }
        waitingPages = later.sorted { $0.cost < $1.cost }.map { $0.item }
        if Self.buildAllForTest {                              // 自動測試：照以前的做法一次全建，比較用
            for w in waitingPages {
                guard let rv = rowViews[w.row], let row = list.first(where: { $0.id == w.row }),
                      let i = row.pages.firstIndex(where: { $0.id == w.page }) else { continue }
                buildPage(row.pages[i], index: i, in: rv)
            }
            waitingPages = []
        }
        preloadWaiting()
        if waitingPages.isEmpty { stopPageBuilder() } else { startPageBuilder() }
    }

    /// 排在前面的幾頁，筆跡先在背景讀（每一頁只要求一次；捲走的放掉）
    private func preloadWaiting() {
        let all = Set(waitingPages.map { $0.page })
        if !preloadAsked.isSubset(of: all) {
            preloadAsked.formIntersection(all)
            Store.keepPreloaded(all)
        }
        for w in waitingPages.prefix(6) where preloadAsked.insert(w.page).inserted { Store.preloadDrawing(w.page) }
    }

    /// 這一列看得到的頁還沒建的話馬上建
    private func buildVisiblePages(in rv: PageRowView, pages: [NotePage]) {
        let top = outer.contentOffset.y
        let rowSeen = rv.frame.maxY >= top - 40 && rv.frame.minY <= top + outer.bounds.height + 40
        guard isBoard || rowSeen else { return }
        let left = rv.contentOffset.x - 40
        let right = rv.contentOffset.x + rv.bounds.width + 40
        for (i, page) in pages.enumerated() where pageViews[page.id] == nil {
            guard isBoard || (rv.pageFrames.indices.contains(i) && rv.pageFrames[i].maxX >= left && rv.pageFrames[i].minX <= right) else { continue }
            buildPage(page, index: i, in: rv)
        }
    }

    private func buildPage(_ page: NotePage, index i: Int, in rv: PageRowView) {
        let t0 = CACurrentMediaTime()
        let pv = makePageView(page, in: rv)
        if rv.pageFrames.indices.contains(i) { pv.frame = rv.pageFrames[i] }
        PerfLog.measure("頁面重排") { pv.apply(scale: scale) }
        let t1 = CACurrentMediaTime()
        pv.refreshBackground()
        PerfLog.note("建一頁", ms: (t1 - t0) * 1000)
        if scrollProbe != nil {
            scrollProbe?.make.append((t1 - t0) * 1000)
            scrollProbe?.pdf.append((CACurrentMediaTime() - t1) * 1000)
        }
        if isBoard { DispatchQueue.main.async { [weak self] in self?.updateBoardWindow(force: true) } }
    }

    /// 這一列要開始顯示了：主頁的水平位置對齊其他列（v12.17.69：以前左右滑的每一格都把整本幾百列一起移動）
    private func alignRow(_ rv: PageRowView) {
        guard positionRestored, !isBoard, rv.currentIndex == rv.mainIndex, !rv.ranges.isEmpty,
              !rv.isTracking, !rv.isDecelerating else { return }
        let x = rv.offsetFor(rv.mainIndex, inPage: sharedInPageX)
        if abs(rv.contentOffset.x - x) > 0.5 { rv.contentOffset.x = x }
    }

    /// 一列左右移動了（手指拖、動畫、程式設的都會來）：露出來的旁頁馬上建
    func rowOffsetChanged(_ rv: PageRowView) {
        if !isBoard, positionRestored, !isPinching { inkWatch.touched("左右換頁") }
        guard positionRestored, !isBoard, !isPinching, !waitingPages.isEmpty,
              waitingPages.contains(where: { $0.row == rv.rowID }),
              let row = model.notebook.rows.first(where: { $0.id == rv.rowID }) else { return }
        buildVisiblePages(in: rv, pages: row.pages)            // 一定拿資料裡最新的（rv.pages 是上次排版時的，字和圖可能是舊的）
    }

    // MARK: 排隊建頁（v12.17.69）

    private struct WaitingPage {
        let row: UUID
        let page: UUID
        let aside: Bool                // 旁頁（現在這一列停在別張）：捲動停下來才建
    }
    private var waitingPages: [WaitingPage] = []
    private var preloadAsked = Set<UUID>()
    private var pageBuilder: CADisplayLink?

    private func startPageBuilder() {
        guard pageBuilder == nil, window != nil else { return }
        let link = CADisplayLink(target: PageBuilderTarget(self), selector: #selector(PageBuilderTarget.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 60, preferred: 30)
        link.add(to: .main, forMode: .common)
        pageBuilder = link
    }

    private func stopPageBuilder() {
        pageBuilder?.invalidate()
        pageBuilder = nil
    }

    /// 一次只建一頁；Pencil 正在寫、正在縮放就先等
    fileprivate func buildNextPage() {
        waitingPages.removeAll { pageViews[$0.page] != nil }
        guard !waitingPages.isEmpty, window != nil else { return stopPageBuilder() }
        guard !isPinching, !pencilBusy, zoomAnimLink == nil else { return }
        let moving = outer.isDragging || outer.isDecelerating
        for (k, w) in waitingPages.enumerated() {
            if moving, w.aside { continue }                    // 捲動中先不管旁頁
            if Store.isPreloading(w.page) { continue }         // 筆跡還在背景讀：先建別頁
            waitingPages.remove(at: k)
            if let rv = rowViews[w.row], let row = model.notebook.rows.first(where: { $0.id == w.row }),
               let i = row.pages.firstIndex(where: { $0.id == w.page }) {
                buildPage(row.pages[i], index: i, in: rv)
            }
            preloadWaiting()
            return
        }
    }

    /// 自動測試：還有幾頁在排隊
    var waitingPageCount: Int { waitingPages.count }

    // MARK: 自動測試：捲動順不順（v12.17.36，場景 scroll716）

    struct ScrollProbe {
        var frames: [Double] = []          // 每一格的間隔（毫秒）
        var make: [Double] = []            // 建一頁（畫布、讀筆跡）
        var pdf: [Double] = []             // 畫 PDF（背景畫的話只是送出去）
        var start: CFTimeInterval = 0
        var last: CFTimeInterval = 0
        var seconds: Double = 6
        var speed: CGFloat = 40
        var done: ((ScrollProbe) -> Void)?
    }
    private var scrollProbe: ScrollProbe?
    private var scrollLink: CADisplayLink?

    /// 每一格往下捲 speed 點，捲 seconds 秒，量每一格的間隔
    func selfTestScroll(seconds: Double, speed: CGFloat, done: @escaping (ScrollProbe) -> Void) {
        var p = ScrollProbe()
        p.seconds = seconds
        p.speed = speed
        p.done = done
        scrollProbe = p
        let link = CADisplayLink(target: self, selector: #selector(scrollTick(_:)))
        link.add(to: .main, forMode: .common)
        scrollLink = link
    }

    @objc private func scrollTick(_ link: CADisplayLink) {
        guard var p = scrollProbe else { link.invalidate(); return }
        let now = link.timestamp
        if p.start == 0 { p.start = now } else { p.frames.append((now - p.last) * 1000) }
        p.last = now
        scrollProbe = p
        outer.contentOffset.y = clampOuterY(outer.contentOffset.y + p.speed)
        if now - p.start >= p.seconds {
            link.invalidate()
            scrollLink = nil
            let result = scrollProbe ?? p
            scrollProbe = nil
            result.done?(result)
        }
    }

    private func clampOuterY(_ y: CGFloat) -> CGFloat {
        let maxY = max(0, outer.contentSize.height + outer.contentInset.bottom - outer.bounds.height)
        return min(max(y, 0), maxY)
    }

    // MARK: 目前所在的頁

    private func updateFocus(force: Bool = false) {
        let rows = model.notebook.rows
        guard !rows.isEmpty else { return }
        let centerY = outer.contentOffset.y + outer.bounds.height / 2
        var best = 0
        var bestDistance = CGFloat.greatestFiniteMagnitude
        // 只看中間附近的幾列（v12.17.69）；附近沒有（捲到最外面）才全部看
        var near = self.rows(from: centerY - rowGap - 1, to: centerY + rowGap + 1)
        if near.isEmpty { near = 0..<rows.count }
        for i in near {
            guard let f = rowViews[rows[i].id]?.frame else { continue }
            let d = centerY < f.minY ? f.minY - centerY : max(0, centerY - f.maxY)
            if d < bestDistance {
                bestDistance = d
                best = i
            }
        }
        if best != focusRow {
            focusRow = best                    // 旁頁不再自動收回主頁（要回主頁用右上角「⋯ → 回到主頁」）
        } else if force {
            focusRow = best
        }
        publishFocus()
    }

    /// 離開某一列時，把它收回主頁
    private func returnOtherRowsToMain() {
        for (i, row) in model.notebook.rows.enumerated() where i != focusRow {
            guard let rv = rowViews[row.id], !rv.ranges.isEmpty, rv.currentIndex != rv.mainIndex else { continue }
            rv.currentIndex = rv.mainIndex
            rv.setContentOffset(CGPoint(x: rv.offsetFor(rv.mainIndex, inPage: sharedInPageX), y: 0), animated: true)
        }
    }

    private func publishFocus() {
        let rows = model.notebook.rows
        guard rows.indices.contains(focusRow), let rv = rowViews[rows[focusRow].id] else { return }
        if model.focusRow != focusRow { model.focusRow = focusRow }
        if model.focusPage != rv.currentIndex { model.focusPage = rv.currentIndex }
        // 記住目前這一頁（離開筆記本或 App 進背景時存檔）
        let pages = rows[focusRow].pages
        if positionRestored, pages.indices.contains(rv.currentIndex), model.notebook.lastPage != pages[rv.currentIndex].id {
            model.notebook.lastPage = pages[rv.currentIndex].id
        }
    }

    /// 左右捲（卡頓紀錄用，v12.17.76：以前只有上下捲會記，白板左右捲的卡頓看不出來在做什麼）
    func rowScrollBegan() { PerfLog.activity = isBoard ? "白板捲動" : "筆記本捲動" }
    func rowScrollEnded() {
        if !outer.isDragging, !outer.isDecelerating { scrollSettled() }
    }

    /// 放大時在主頁上左右移動，其他列的主頁跟著對齊
    func rowDidScroll(_ rv: PageRowView) {
        updateBoardWindow()                                    // 白板：畫布跟著畫面（左右捲動）
        if !isBoard, selectedPinID != nil { positionPinBar() }  // 筆記本的圖釘工具列跟著走
        if cropMode, rv.isDragging, cropRectView != nil { clearCropRect() }
        endTextIfScrolledAway()
        positionTextBar()
        guard rv.currentIndex == rv.mainIndex, rv.ranges.indices.contains(rv.mainIndex) else { return }
        let r = rv.ranges[rv.mainIndex]
        let x = rv.contentOffset.x
        guard r.hi > r.lo, x >= r.lo, x <= r.hi else { return }
        sharedInPageX = x - r.lo
        // v12.17.69：只移動附近的列；其他的等捲過去、要建頁的時候再對齊（alignRow）
        let h = outer.bounds.height
        for i in rows(from: outer.contentOffset.y - h, to: outer.contentOffset.y + h * 2) {
            guard let other = rowViews[model.notebook.rows[i].id], other !== rv,
                  other.currentIndex == other.mainIndex, !other.ranges.isEmpty else { continue }
            other.contentOffset.x = other.offsetFor(other.mainIndex, inPage: sharedInPageX)
        }
    }

    func rowPageChanged(_ rv: PageRowView) { publishFocus() }

    // MARK: 上下捲動，以及往上、往下拉新增

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard scrollView === outer else { return }
        PerfLog.activity = isBoard ? "白板捲動" : "筆記本捲動"
        let maxY = clampOuterY(.greatestFiniteMagnitude)
        startedAtTop = outer.contentOffset.y <= 6
        startedAtBottom = outer.contentOffset.y >= maxY - 6
        if !allowsPagePull {                                   // 白板：往上、往下拉不新增頁面
            startedAtTop = false
            startedAtBottom = false
        }
    }

    /// 點螢幕最上面（狀態列）會捲回第一頁（v12.16.2，使用者：很容易誤觸）：捲之前先插一面旗子，按 🚩 就回得來
    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        guard scrollView === outer, !isBoard else { return true }
        if let here = currentPlace(), let first = model.notebook.rows.first?.pages.first?.id, here.page != first {
            rememberPlace(before: first)
            showMessage("flag.fill", "回到第一頁了。剛剛的地方插了旗子，按 🚩 回去")
        }
        return true
    }

    /// 停手之後看筆跡有沒有真的畫出來（v12.20.2，InkWatch.swift）
    private(set) lazy var inkWatch = InkWatch(self)
    /// 現在沒有在縮放、圈選、拖東西
    var inkWatchCalm: Bool { !isPinching && !boardPinching && shapeEditor == nil && !outer.isTracking && !outer.isDecelerating }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView === outer, !isBoard { inkWatch.touched("捲動") }
        if imageTextPill != nil, !imageTextPressing { clearImageTextSelection() }   // 捲動了：拷貝鈕會對不上，收起來
        guard scrollView === outer else { return }
        if outer.isTracking || outer.isDecelerating {          // 寵物：在翻頁（v12.17.71）；讀書時間：有在動（v12.17.76）
            PetCenter.readAt = PetCenter.now()
            StudyCenter.shared.moved()
        }
        if cropMode, outer.isDragging, cropRectView != nil { clearCropRect() }   // 截圖中捲動：框跟不上，拿掉
        endTextIfScrolledAway()
        positionTextBar()
        let maxY = clampOuterY(.greatestFiniteMagnitude)
        // 只有「先停在最上面／最下面，再往外拉」才顯示圓圈；一路滑過來的不算
        topPull.progress = (outer.isTracking && startedAtTop) ? -outer.contentOffset.y / pullThreshold : 0
        bottomPull.progress = (outer.isTracking && startedAtBottom)
            ? (outer.contentOffset.y - maxY) / pullThreshold : 0
        if !isPinching {
            PerfLog.measure("目前頁") { updateFocus() }
            PerfLog.measure("載入附近的頁") { updateLoadedPages() }
        }
        updateBoardWindow()                                    // 白板：畫布跟著畫面
        if !isBoard, selectedPinID != nil { positionPinBar() }  // 筆記本的圖釘工具列跟著走
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard scrollView === outer else { return }
        let maxY = clampOuterY(.greatestFiniteMagnitude)
        let slowEnough = abs(velocity.y) < pullMaxVelocity
        if startedAtTop && slowEnough && -outer.contentOffset.y >= pullThreshold { pendingTopAdd = true }
        if startedAtBottom && slowEnough && outer.contentOffset.y - maxY >= pullThreshold { pendingBottomAdd = true }
        startedAtTop = false
        startedAtBottom = false
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === outer else { return }
        scrollSettled()
    }

    /// 捲動停下來（v12.17.48）：記錄用的狀態換回來；白板先準備好縮放要用的筆跡圖
    private func scrollSettled() {
        PerfLog.activity = isBoard ? "白板" : "筆記本"
        settleBars()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.preparePinchInk() }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard scrollView === outer else { return }
        if !decelerate { scrollSettled() }
        if pendingTopAdd {
            pendingTopAdd = false
            Task { @MainActor [weak self] in self?.insertRow(at: 0) }
        }
        if pendingBottomAdd {
            pendingBottomAdd = false
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.insertRow(at: self.model.notebook.rows.count)
            }
        }
    }

    func scrollToRow(_ i: Int, animated: Bool = true) {
        let rows = model.notebook.rows
        guard rows.indices.contains(i), let rv = rowViews[rows[i].id] else { return }
        outer.setContentOffset(CGPoint(x: 0, y: clampOuterY(rv.frame.minY - topInset)), animated: animated)
        if !animated { updateFocus() }
    }

    /// 頁面後面的底色：深灰（預設，比深灰紙再深一點）或淺灰
    func applyBackdrop() {
        let light = (NotebookPrefs.object("notebookBackdrop", model.meta.id) as? String) == "light"   // 每本各自記住（v12.9）
        backgroundColor = light ? UIColor(white: 0.80, alpha: 1) : UIColor(white: 0.11, alpha: 1)
    }

    /// 變更範本：這一頁（或整本的一般頁）換紙張；這一頁是封面就換封面
    func applyTemplate(paper: PaperStyle, cover: Int?, toAll: Bool, size: CGSize?, swapInk: Bool) {
        autoSnapshot(reason: "變更範本前")
        guard let current = model.currentPageID else { return }
        endTextSelection()
        dismissShapeEditor()
        flushAll()
        // 復原用（v12.9）：原本的頁面設定，和會被改到的筆跡（換深淺時黑白對調、改小時等比例縮小）
        let before = model.notebook
        var oldDrawings: [UUID: PKDrawing] = [:]
        if swapInk || size != nil {
            for row in model.notebook.rows {
                for page in row.pages where page.pdf == nil && (toAll || page.id == current) {
                    oldDrawings[page.id] = pageViews[page.id]?.canvas.drawing ?? Store.loadDrawing(page.id)
                }
            }
        }
        defer { registerStructureUndo(before, drawings: oldDrawings, name: "變更範本") }
        var notebook = model.notebook
        var papered: [UUID] = []          // 換了紙張的頁
        var touched: [UUID] = []          // 有變動的頁
        var resized: [UUID] = []          // 換了大小的頁
        var shrink: [UUID: CGFloat] = [:] // 變小的頁：內容要縮小的倍率
        for r in notebook.rows.indices {
            for p in notebook.rows[r].pages.indices {
                let page = notebook.rows[r].pages[p]
                if page.pdf != nil { continue }                   // PDF 頁不能換
                let isCurrent = page.id == current
                guard isCurrent || toAll else { continue }
                if isCurrent, let c = cover {
                    notebook.rows[r].pages[p].cover = c
                } else if page.cover == nil {
                    notebook.rows[r].pages[p].paper = paper
                    papered.append(page.id)
                }
                if let size = size {
                    let old = page.spec
                    let k: CGFloat = min(size.width / max(old.width, 1), size.height / max(old.height, 1))
                    if k < 0.999 { shrink[page.id] = k }          // 改小：內容等比例縮小
                    notebook.rows[r].pages[p].spec = PageSpec(width: size.width, height: size.height)
                    notebook.rows[r].pages[p].spec.flat = old.flat           // 白板的大頁面還是白板
                    resized.append(page.id)
                }
                notebook.rows[r].pages[p].templated = true
                touched.append(page.id)
            }
        }
        model.notebook = notebook
        model.save()
        if swapInk {
            for id in papered { swapBlackWhite(pageID: id) }
        }
        for id in touched where !resized.contains(id) {
            if let page = model.page(id) { pageViews[id]?.updatePaper(page) }
        }
        if adaptiveInk { setTool(lastTool, adaptive: true) }      // 紙換了深淺：萬用筆跟著換顏色
        if !resized.isEmpty {
            for id in resized { unloadPageView(id) }       // 大小變了：重新建立那幾頁（先存檔）
            for (id, k) in shrink { scaleContent(pageID: id, by: k) }
            rebuild()
        }
    }

    /// 頁面改小：筆跡、文字方塊等比例縮小（以左上角為準）
    private func scaleContent(pageID: UUID, by k: CGFloat) {
        var drawing = Store.loadDrawing(pageID)
        let t = CGAffineTransform(scaleX: k, y: k)
        drawing.strokes = drawing.strokes.map { (stroke: PKStroke) -> PKStroke in
            stroke.moved(by: t)
        }
        Store.saveDrawing(drawing, pageID: pageID)
        var texts = model.texts(of: pageID)
        for i in texts.indices {
            texts[i].x *= k
            texts[i].y *= k
            texts[i].width *= k
            texts[i].fontSize *= k
            if let fixed = texts[i].fixedWidth { texts[i].fixedWidth = fixed * k }
            texts[i].scaleView(k)
        }
        if !texts.isEmpty { model.setTexts(texts, pageID: pageID) }
    }

    /// 黑白筆跡互換：白色（很淺）的筆跡、文字變黑，黑色（很深）的變白；其他顏色不動
    private func swapBlackWhite(pageID: UUID) {
        func swapped(_ color: UIColor) -> UIColor? {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.getRed(&r, green: &g, blue: &b, alpha: &a)
            if r > 0.85 && g > 0.85 && b > 0.85 { return UIColor(white: 0, alpha: a) }
            if r < 0.15 && g < 0.15 && b < 0.15 { return UIColor(white: 1, alpha: a) }
            return nil
        }
        var drawing = pageViews[pageID]?.canvas.drawing ?? Store.loadDrawing(pageID)
        var changed = false
        var strokes = drawing.strokes                          // v12.17.69：只拿一次、只寫回一次
        for i in strokes.indices {
            let ink = strokes[i].ink
            if let c = swapped(ink.color) {
                strokes[i].ink = PKInk(ink.inkType, color: c)
                changed = true
            }
        }
        if changed { drawing.strokes = strokes }
        if changed {
            if let pv = pageViews[pageID] { pv.replaceSilently(drawing, updateBaseline: true) }
            Store.saveDrawing(drawing, pageID: pageID)
        }
        var texts = model.texts(of: pageID)
        var textChanged = false
        for i in texts.indices {
            if let c = swapped(texts[i].color) {
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                c.getRed(&r, green: &g, blue: &b, alpha: &a)
                texts[i].rgba = [Double(r), Double(g), Double(b), 1]
                textChanged = true
            }
        }
        if textChanged {
            model.setTexts(texts, pageID: pageID)
            pageViews[pageID]?.syncTexts(texts)
        }
    }

    /// 「⋯ → 回到主頁」
    func returnToMain(row r: Int) {
        let rows = model.notebook.rows
        guard rows.indices.contains(r), let rv = rowViews[rows[r].id], !rv.ranges.isEmpty else { return }
        rv.currentIndex = rv.mainIndex
        rv.setContentOffset(CGPoint(x: rv.offsetFor(rv.mainIndex, inPage: sharedInPageX), y: 0), animated: true)
        publishFocus()
    }

    /// 從面板（縮略圖、書籤、大綱）跳到某一頁
    func jump(toPage id: UUID) {
        guard let loc = model.location(of: id) else { return }
        jump(toRow: loc.row, page: loc.page)
    }

    /// 從概覽點某一張縮圖跳過去
    func jump(toRow r: Int, page p: Int) {
        let rows = model.notebook.rows
        guard rows.indices.contains(r), let rv = rowViews[rows[r].id], rv.ranges.indices.contains(p) else { return }
        rv.currentIndex = p                                    // 先左右、再上下（v12.17.69）：不會先建一張馬上要離開的主頁
        rv.contentOffset.x = rv.offsetFor(p, inPage: p == rv.mainIndex ? sharedInPageX : 0)
        scrollToRow(r, animated: false)
        publishFocus()
    }

    // MARK: 縮放（雙指，可以放大也可以縮小，過程中即時重新排版）

    private func setScrolling(_ enabled: Bool) {
        outer.isScrollEnabled = enabled
        for rv in rowViews.values { rv.isScrollEnabled = enabled }
        reelingText?.reel?.isScrollEnabled = enabled           // 在方塊裡用兩指縮放：方塊裡面不要跟著滑（v12.17.76）
    }

    private func clampZoom(_ z: CGFloat) -> CGFloat { min(max(z, minZoom), maxZoom) }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began:
            finishZoomAnimation()                              // 縮放動畫跑到一半又用手指縮放：先讓動畫到終點
            isPinching = true
            if cropMode { clearCropRect() }
            pinchStartZoom = zoom
            captureZoomAnchors(at: g.location(in: self))
            setScrolling(false)
            if isBoard {
                startBoardPinch(at: g.location(in: self))
            } else {
                startPagePinch(at: g.location(in: self))
            }
        case .changed:
            // 放手時兩根手指通常不會同時離開：先離開一根時，位置會突然跳到剩下那根手指上，
            // 放開後畫面就跟著位移（v12.8.2）。少於兩根手指就不再更新，維持最後兩指時的位置和大小
            guard g.numberOfTouches >= 2 else { return }
            let z = clampZoom(pinchStartZoom * g.scale)
            // 縮放中只把畫面整個放大縮小（GPU 做），放開才重排一次（白板 v12.8.7；筆記本 v12.9 起也一樣）
            moveBoardPinch(zoom: z, at: g.location(in: self))
        case .ended, .cancelled, .failed:
            setScrolling(true)
            endPinchTogether()
        default:
            break
        }
    }

    // MARK: 白板的縮放（v12.6 → v12.8.3）
    // v12.5：每一格都重排整張白板，不順。v12.6：只縮放一張畫面截圖，但截圖外面是空的（縮小時「白板不見」）；
    // v12.8 在截圖下面墊一張模糊的白板，接縫很明顯（格線、區塊只在截圖裡，使用者說有「斷裂感」）。
    // v12.8.3：縮放中直接把真正的畫面（outer）整個放大縮小（GPU 縮放已經畫好的東西，不重畫），
    // 縮放時暫時不裁切，所以畫面外面的圖片、文字方塊、區塊、圖釘都是真的；格線先鋪大一點；
    // 只有畫布外面的筆跡用一張低解析度的「筆跡圖」補（放在畫布底下、畫布那一塊挖空）。放手才真的換到新的大小、重排一次

    private weak var pinchGesture: UIPinchGestureRecognizer?
    private var boardPinching = false

    private var pinchStartPoint = CGPoint.zero
    private var pinchLastPoint = CGPoint.zero
    private var pinchLastZoom: CGFloat = 1
    private var overviewCache: (image: UIImage, region: CGRect, pxPerPt: CGFloat)?   // 筆跡圖（透明底）
    private var overviewDirty = true
    private var inkEdits = 0                         // 內容改過幾次（畫到一半又改了要知道）
    private var observingHistory = false

    /// 白板的內容改了（任何能復原的動作）：筆跡圖要重畫（找空檔再畫，見 refreshOverviewWhenIdle）
    @objc private func boardContentChanged() {
        overviewDirty = true
        inkEdits += 1
        if inkOverview { refreshInkOverview(force: true) }    // 縮很小時復原、重做：筆跡圖重畫
    }

    // MARK: 縮得很小時筆跡用預先畫好的圖（v12.17.8，照 Heptabase：縮小時不要真的重畫每一筆）
    // 白板縮到 15% 以下：畫布藏起來，換成一張在背景畫好的筆跡圖（清楚度剛好夠這個大小）。
    // 移動到圖外面、復原重做：重畫一張；放大到 15% 以上：畫布回來。藏起來時不能寫字，Pencil 一碰就切回來並提示

    static let overviewBelow: CGFloat = 0.15
    private(set) var inkOverview = false
    private var overviewRegion: CGRect?                       // 目前那張清楚的筆跡圖的範圍（頁面座標）
    private var overviewPending: CGRect?                      // 正在背景畫的那一張的範圍（畫面一直重排時不要一直重來）
    private var overviewToken = 0
    private lazy var overviewPencil: UILongPressGestureRecognizer = {
        let g = UILongPressGestureRecognizer(target: self, action: #selector(overviewPencilDown(_:)))
        g.minimumPressDuration = 0
        g.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        g.cancelsTouchesInView = false
        g.isEnabled = false
        addGestureRecognizer(g)
        return g
    }()

    /// 自動測試（bigboard，v12.17.75）：縮放完一秒內最久的一格（真的畫到螢幕上那一下），來回八次
    func selfTestZoomFrames() async -> String {
        var worst: [Int: [Int]] = [50: [], 70: []]
        for k in 0 ..< 16 {
            let percent = k % 2 == 0 ? 50 : 70
            selfTestZoom(percent: CGFloat(percent) / 100)
            layoutIfNeeded()
            var last = CACurrentMediaTime(), long = 0.0
            let end = last + 1
            while last < end {
                try? await Task.sleep(for: .milliseconds(4))
                let now = CACurrentMediaTime()
                long = max(long, now - last)
                last = now
            }
            worst[percent]?.append(Int(long * 1000))
        }
        return "縮放完最久的一格：50% \((worst[50] ?? []).map(String.init).joined(separator: " "))；70% \((worst[70] ?? []).map(String.init).joined(separator: " ")) ms"
    }

    /// 自動測試（bigboard，v12.17.43）：822 個方塊的白板，量縮放放手那一下要多久（舊的做法、新的做法）和捲動
    func selfTestBigBoard(_ done: @escaping (String) -> Void) {
        guard let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id] else { done("沒有頁面"); return }
        var out: [String] = ["方塊 \(pv.textViews.count) 個"]
        // v12.17.66：打開花多久、記憶體多少；以前每張排好的圖都整張留著要多少
        let report = PerfLog.report(clear: false)
        let works = (report["works"] as? [[String: Any]] ?? []).prefix(3).map { "\($0["name"] ?? "") \($0["maxMs"] ?? 0) ms" }
        let full = pv.textViews.values.reduce(0) { $0 + $1.fullMathBytes } / 1_048_576
        out.append("剛打開：記憶體 \(report["memoryMB"] ?? 0) MB；最久：\(works.joined(separator: "、"))；以前全部的圖都留著要 \(full) MB")
        func zoomTime(_ percent: CGFloat) -> Double {
            let t0 = CACurrentMediaTime()
            selfTestZoom(percent: percent)
            layoutIfNeeded()
            let ms = (CACurrentMediaTime() - t0) * 1000
            print(String(format: "bigboard 縮到 %.0f%%（fast=%@）：%.0f ms", percent * 100, TextBoxView.fastLayout ? "是" : "否", ms))
            return ms
        }
        func imageMB() -> Int {
            var bytes = 0
            for v in pv.textViews.values { bytes += v.shownMathBytes }
            return bytes / 1_048_576
        }
        _ = zoomTime(0.5)                                     // 暖機
        _ = zoomTime(0.45)
        // 舊的做法（v12.17.66 拿掉，量過：放手 4.3～7 秒）會把 800 多張圖整張載入，後面的捲動就量不準
        for (label, fast) in [("新的做法", true), ("新的做法", true)] {
            TextBoxView.fastLayout = fast
            NotePageView.cullTexts = fast
            let a = zoomTime(0.5)
            let b = zoomTime(0.3)
            let c = zoomTime(0.45)
            out.append(String(format: "%@：縮放放手 50%% %.0f ms、30%% %.0f ms、45%% %.0f ms", label, a, b, c))
        }
        TextBoxView.fastLayout = true
        NotePageView.cullTexts = true
        let stale = pv.textViews.values.filter { $0.staleScale }.count
        out.append("真的建了輸入框的方塊 \(pv.textViews.values.filter { $0.hasTextView }.count) 個")
        out.append("畫面外先不重排的方塊 \(stale) 個；畫面上的數學式圖 \(imageMB()) MB")
        _ = zoomTime(0.7)                                     // 字看得清楚的大小（不是灰條）才會真的載入圖
        _ = PerfLog.report(clear: true)
        selfTestScroll(seconds: 3, speed: 30) { p in
            let slow = p.frames.filter { $0 > 25 }.count
            // 卡住的那幾格在做什麼（v12.17.75）
            for h in PerfLog.report(clear: true)["hitches"] as? [[String: Any]] ?? [] {
                out.append("卡住 \(h["ms"] ?? 0) ms（\(h["at"] ?? "")）：\((h["works"] as? [String] ?? []).joined(separator: "、"))")
            }
            if let k = p.frames.indices.max(by: { p.frames[$0] < p.frames[$1] }) { out.append("最久的是第 \(k) 格") }
            let missing = pv.textViews.values.filter { !$0.distant && $0.mathImageMissing }.count
            out.append("捲完：附近還沒有圖的方塊 \(missing) 個；數學式圖 \(imageMB()) MB；記憶體 \(Int(PerfLog.footprintMB())) MB")
            out.append(String(format: "捲動 3 秒：%d 格，超過 25 ms 的 %d 格，最久 %.0f ms；第一格（前面縮放完才畫上去的）%.0f ms",
                              p.frames.count, slow, p.frames.dropFirst().max() ?? 0, p.frames.first ?? 0))
            // v12.17.45（使用者：圖、排版多的時候按上一步很卡）：畫面上放 3000 筆，寫一筆、上一步、重做
            guard let pv = self.pageViews[page.id] else { return done(out.joined(separator: "\n")) }
            let c = pv.canvasWindow.map { CGPoint(x: $0.midX, y: $0.midY) } ?? .zero
            let base = BoardTileCheck.makeStrokes(count: 3000, markers: 0, origin: CGPoint(x: c.x - 600, y: c.y - 400),
                                                  spread: CGSize(width: 1200, height: 800))
            pv.replaceSilently(PKDrawing(strokes: base), updateBaseline: true)
            let one = BoardTileCheck.makeStrokes(count: 1, markers: 0, origin: c, spread: CGSize(width: 50, height: 50))
            pv.setDrawingRecorded(PKDrawing(strokes: base + one))
            let oldCanvas = pv.canvas
            var t0 = CACurrentMediaTime()
            self.history.undo()
            let undoMs = (CACurrentMediaTime() - t0) * 1000
            let afterUndo = pv.canvas.drawing.strokes.count
            t0 = CACurrentMediaTime()
            self.history.redo()
            let redoMs = (CACurrentMediaTime() - t0) * 1000
            let afterRedo = pv.canvas.drawing.strokes.count
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                Store.finishPendingSaves()
                let file = Store.loadDrawing(page.id).strokes.count
                out.append(String(format: "上一步 %.0f ms（剩 %d 筆，應該 3000）、重做 %.0f ms（%d 筆，應該 3001）；換了新畫布：%@；方塊還是 %d 個；檔案 %d 筆",
                                  undoMs, afterUndo, redoMs, afterRedo, pv.canvas !== oldCanvas ? "是" : "否",
                                  pv.textViews.count, file))
                print(out.last ?? "")
                // v12.17.46（使用者：拖卡片、改東西都卡）：放手寫進資料（以前在主執行緒整本存檔）要多久
                let imgs = self.model.images(of: page.id)
                var moves: [Double] = []
                for i in 0..<5 where !imgs.isEmpty {
                    var changed = imgs
                    changed[0].x += CGFloat(i + 1) * 3
                    let t = CACurrentMediaTime()
                    self.model.setImages(changed, pageID: page.id)
                    moves.append((CACurrentMediaTime() - t) * 1000)
                }
                let t1 = CACurrentMediaTime()
                let json = (try? JSONEncoder().encode(self.model.notebook))?.count ?? 0
                let encodeMs = (CACurrentMediaTime() - t1) * 1000
                Store.finishPendingSaves()
                let saved = Store.peekNotebook(self.model.meta.id).rows.first?.pages.first?.images?.first?.x
                out.append(String(format: "放手寫進資料（現在）：平均 %.1f ms；整本 JSON %d KB 在主執行緒編碼一次（以前每次都要）%.0f ms；寫進檔案的位置對：%@",
                                  moves.isEmpty ? 0 : moves.reduce(0, +) / Double(moves.count), json / 1024, encodeMs,
                                  saved == (imgs.first.map { $0.x + 15 }) ? "是" : "否"))
                print(out.last ?? "")
                done(out.joined(separator: "\n"))
            }
        }
    }

    /// 自動測試（lod22、lod8，v12.17.8）：以畫面中間為準縮到白板的 percent
    /// 場景 pastetable（v12.17.10）：AI 回覆的表格（網頁格式、Markdown 原文）、網址捷徑、文字工具列的貼上、備份
    func selfTestPasteTable(_ done: @escaping (String) -> Void) {
        guard let pv = pageViews.values.first else { done("沒有頁面"); return }
        var out: [String] = []
        let html = "<p>比較三種方法：</p><table><thead><tr><th>方法</th><th>優點</th><th>缺點</th></tr></thead><tbody><tr><td>分離變數</td><td>簡單</td><td>只適用<br>規則邊界</td></tr><tr><td>格林函數</td><td>通用</td><td>積分難算</td></tr></tbody></table><p>結論：先試分離變數。</p>"
        UIPasteboard.general.items = [["public.html": html, "public.utf8-plain-text": "方法 優點 缺點"]]
        let p1 = pv.convert(CGPoint(x: 40, y: 40), to: self)
        pasteFromMenu(at: p1)
        let t1 = model.texts(of: pv.page.id).last
        out.append("網頁表格 → Markdown 方塊：\(t1?.isMarkdown == true ? "是" : "不是")")
        // Markdown 原文（Claude、ChatGPT 的「拷貝」鈕）
        UIPasteboard.general.string = "| 量 | 符號 |\n| --- | --- |\n| 能量 | $E$ |\n| 動量 | $p$ |"
        let p2 = pv.convert(CGPoint(x: 40, y: 330), to: self)
        pasteFromMenu(at: p2)
        let t2 = model.texts(of: pv.page.id).last
        out.append("Markdown 原文表格 → Markdown 方塊：\(t2?.isMarkdown == true ? "是" : "不是")")
        // 網址 → 捷徑
        UIPasteboard.general.string = "https://claude.ai/chat/0f1e2d3c-test"
        let p3 = pv.convert(CGPoint(x: 330, y: 330), to: self)
        pasteFromMenu(at: p3)
        let t3 = model.texts(of: pv.page.id).last
        out.append("網址 → 捷徑：\(t3?.url != nil ? "是（\(t3?.text ?? "")）" : "不是")")
        // 文字工具列的貼上：選一個方塊，按貼上
        UIPasteboard.general.string = "（貼上鈕貼進來的）"
        if let id = t2?.id, let tv = pv.textViews[id] {
            activate(tv, edit: false)
            pasteIntoActiveText()
            let now = tv.textView.text ?? ""
            out.append("工具列貼上：\(now.hasSuffix("\n（貼上鈕貼進來的）") ? "有貼進去、在新的一行" : "不對：…" + String(now.suffix(20)))")
            tv.textView.resignFirstResponder()
        }
        // 備份：壓整個資料夾放到暫存的一個資料夾
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("備份測試", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Store.finishPendingSaves()
        // 測試：直接在這裡做（App 裡是背景做）
        let r = BackupManager.makeBackup(source: Store.dir, folder: folder)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        switch r {
        case .success(let info): out.append("備份：成功，\(info)；資料夾裡 \(files.count) 個檔：\(files.joined(separator: "、"))")
        case .failure(let m): out.append("備份：失敗 \(m)")
        }
        done(out.joined(separator: "\n"))
    }

    /// 場景 imagesharp（v12.17.16）：白板貼一張字很細的 2400×1600 截圖，100% 和 200% 各看解碼多大；左下角＝100% 時畫面上的樣子，右下角＝原圖同一塊
    func selfTestImageSharp(_ done: @escaping (String) -> Void) {
        guard let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id],
              let visible = boardVisibleRect() else { done("找不到白板"); return }
        let original = UIGraphicsImageRenderer(size: CGSize(width: 2400, height: 1600), format: {
            let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }()).image { ctx in
            UIColor(white: 0.12, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 2400, height: 1600))
            let line = "在晶體中，延展態的標準形式是布洛赫波 ψk(r) = e^{ik·r} uk(r)，其中 uk(r+R) = uk(r) 跟晶格同週期。" as NSString
            for k in 0 ..< 40 {
                line.draw(at: CGPoint(x: 30, y: 20 + CGFloat(k) * 38),
                          withAttributes: [.font: UIFont.systemFont(ofSize: 26), .foregroundColor: UIColor.white])
            }
        }
        guard let file = Store.saveImage(original, pageID: page.id) else { done("存不了圖"); return }
        var b = ImageBox(file: file)
        b.width = 600
        b.height = 400
        b.x = visible.minX + 80
        b.y = visible.minY + 120
        model.setImages([b], pageID: page.id)
        pv.syncImages([b])
        var out: [String] = []
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self = self else { return }
            let f100 = pv.screenPixelFactor() ?? 0
            out.append(String(format: "100%%：每點 %.2f 像素，要 %d，解碼 %d（以前固定 1800）", f100,
                              ImageDisplay.pixelSize(b, factor: f100), pv.decodedSize[b.id] ?? 0))
            // 100% 時畫面上那張圖的左上角一塊，放大 2 倍貼在左下角
            if let iv = pv.imageViews[b.id] {
                let r = iv.convert(CGRect(x: 0, y: 0, width: iv.bounds.width * 0.3, height: iv.bounds.height * 0.15), to: self)
                let shot = UIGraphicsImageRenderer(bounds: r).image { _ in
                    self.drawHierarchy(in: CGRect(x: -r.minX, y: -r.minY, width: self.bounds.width, height: self.bounds.height), afterScreenUpdates: true)
                }
                self.selfTestCorner(shot, at: CGRect(x: 20, y: self.bounds.height - 330, width: 380, height: 190), title: "100% 畫面上（放大）")
            }
            self.boardShow(center: CGPoint(x: b.x + 120, y: b.y + 60), zoom: self.boardZoom100 * 2)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                let f200 = pv.screenPixelFactor() ?? 0
                out.append(String(format: "200%%：每點 %.2f 像素，要 %d，解碼 %d；畫面上的圖 %@", f200,
                                  ImageDisplay.pixelSize(b, factor: f200), pv.decodedSize[b.id] ?? 0,
                                  "\(Int(pv.imageViews[b.id]?.image?.size.width ?? 0))×\(Int(pv.imageViews[b.id]?.image?.size.height ?? 0))"))
                if let cg = original.cgImage?.cropping(to: CGRect(x: 0, y: 0, width: 720, height: 240)) {
                    self.selfTestCorner(UIImage(cgImage: cg), at: CGRect(x: self.bounds.width - 420, y: self.bounds.height - 330, width: 380, height: 127),
                                        title: "原圖同一塊")
                }
                done(out.joined(separator: "\n"))
            }
        }
    }

    /// 自動測試（imageboard，v12.17.46）：165 張 1920×1080 截圖的白板（像使用者的微積分白板），
    /// 舊做法（圖一直留大圖、每張都先找字）和新做法各走一遍：縮小 → 放大到 300% → 往下捲 → 跳到遠處 → 縮回 30%
    func selfTestImageBoard(_ done: @escaping (String) -> Void) {
        guard let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id],
              let visible = boardVisibleRect() else { done("找不到白板"); return }
        var out: [String] = []
        let t0 = CACurrentMediaTime()
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        let origin = CGPoint(x: visible.minX + 40, y: visible.minY + 40)
        var boxes: [ImageBox] = []
        for i in 0 ..< 165 {
            let img = UIGraphicsImageRenderer(size: CGSize(width: 1920, height: 1080), format: fmt).image { ctx in
                UIColor(hue: CGFloat(i % 12) / 12, saturation: 0.35, brightness: 0.3, alpha: 1).setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
                let t = "截圖 \(i)：∫ tan⁴x dx = ∫ tan²x sec²x dx − ∫ tan²x dx" as NSString
                for k in 0 ..< 6 {
                    t.draw(at: CGPoint(x: 60, y: 80 + CGFloat(k) * 150),
                           withAttributes: [.font: UIFont.systemFont(ofSize: 56), .foregroundColor: UIColor.white])
                }
            }
            guard let file = Store.saveImage(img, pageID: page.id) else { continue }
            Store.imageCache[file] = nil                       // 剛存的原圖不要留在記憶體（實際使用時是從檔案讀）
            var b = ImageBox(file: file)
            b.width = 300
            b.height = 168.75
            b.x = origin.x + CGFloat(i % 15) * 320
            b.y = origin.y + CGFloat(i / 15) * 190
            boxes.append(b)
        }
        for j in stride(from: 0, to: boxes.count - 1, by: 3) where j % 15 != 14 {   // 兩張一組（像接起來的截圖）
            let g = UUID()
            boxes[j].groupID = g
            boxes[j + 1].groupID = g
        }
        Store.imageCache.removeAll()
        model.setImages(boxes, pageID: page.id)
        pv.syncImages(boxes)
        out.append(String(format: "%d 張圖存好 %.1f 秒", boxes.count, CACurrentMediaTime() - t0))
        Store.finishPendingSaves()
        if let b = boxes.first { out.append(ImageDisplay.decodeReport(Store.imagesDir(page.id).appendingPathComponent(b.file))) }
        print(out.joined(separator: "\n"))
        let near = CGPoint(x: origin.x + 600, y: origin.y + 300)
        let farPoint = CGPoint(x: origin.x + 4200, y: origin.y + 1800)
        func stats(_ tag: String) -> String {
            let s = pv.decodedImageStats()
            return String(format: "%@：圖解碼後共 %d MB、2048 以上 %d 張；App 記憶體 %d MB；找過字 %d 張；系統縮圖失敗 %d 次", tag, s.mb, s.big,
                          Self.footprintMB(), ImageGlyphCache.doneCount, ImageDisplay.decodeFallbacks)
        }
        func run(_ label: String, adaptive: Bool, then next: @escaping () -> Void) {
            NotePageView.adaptiveImages = adaptive
            self.boardShow(center: near, zoom: self.boardZoom100 * 0.3)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                var t = CACurrentMediaTime()
                self.boardShow(center: near, zoom: self.boardZoom100 * 3)
                let zoomIn = (CACurrentMediaTime() - t) * 1000
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    self.selfTestScroll(seconds: 4, speed: 14) { p in
                        let slow = p.frames.filter { $0 > 25 }.count
                        out.append(String(format: "%@：放大到 300%% %.0f ms；300%% 往下捲 4 秒 %d 格，超過 25 ms 的 %d 格，最久 %.0f ms",
                                          label, zoomIn, p.frames.count, slow, p.frames.max() ?? 0))
                        self.boardShow(center: farPoint, zoom: self.boardZoom100 * 3)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                            out.append(stats(label + "，跳到遠處 300%"))
                            t = CACurrentMediaTime()
                            self.boardShow(center: farPoint, zoom: self.boardZoom100 * 0.3)
                            let zoomOut = (CACurrentMediaTime() - t) * 1000
                            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                                out.append(stats(String(format: "%@，縮回 30%%（%.0f ms）", label, zoomOut)))
                                print(out.suffix(3).joined(separator: "\n"))
                                next()
                            }
                        }
                    }
                }
            }
        }
        run("舊的做法", adaptive: false) {
            run("新的做法", adaptive: true) {
                Task { @MainActor in
                    out += await self.selfTestPinchCost(center: near)
                    done(out.joined(separator: "\n"))
                }
            }
        }
    }

    /// 自動測試（imageboard，v12.17.76）：微積分白板那樣的內容（很多圖、幾十個一般文字方塊、幾千筆），
    /// 用跟兩指縮放同一條路量「捏下去」「放手」主執行緒各停多久；舊做法、新做法輪流，各四次
    func selfTestPinchCost(center: CGPoint) async -> [String] {
        guard let pv = boardPV else { return ["找不到白板：不對"] }
        func ok(_ b: Bool) -> String { b ? "對" : "不對" }
        var out: [String] = []
        var texts = model.texts(of: pv.page.id)
        for i in 0 ..< 94 {
            var t = TextBox()
            t.x = center.x - 900 + CGFloat(i % 12) * 240
            t.y = center.y - 500 + CGFloat(i / 12) * 150
            t.text = "第 \(i) 個方塊：這是一般的說明文字，沒有數學式。\n第二行寫得長一點，看會不會換行，再多寫幾個字。"
            t.fontSize = 14
            t.fixedWidth = 220
            texts.append(t)
        }
        model.setTexts(texts, pageID: pv.page.id)
        pv.syncTexts(texts)
        pv.replaceSilently(PKDrawing(strokes: BoardTileCheck.makeStrokes(count: 3000, markers: 0, origin: CGPoint(x: center.x - 900, y: center.y - 500),
                                                                         spread: CGSize(width: 2600, height: 1300))), updateBaseline: true)
        boardShow(center: center, zoom: boardZoom100 * 0.6)
        try? await Task.sleep(for: .seconds(2))
        let p = CGPoint(x: bounds.midX, y: bounds.midY)
        @MainActor func ms(_ body: () -> Void) -> Int {
            let t = CACurrentMediaTime()
            body()
            return Int((CACurrentMediaTime() - t) * 1000)
        }
        var inkAfter: [String] = []                            // 捏下去幾秒後，外圍的筆跡圖墊好
        /// 縮放一次；fresh：筆跡圖還沒準備好（剛打開、剛捲過）
        @MainActor func pinch(_ f: CGFloat, fresh: Bool) async -> (start: Int, end: Int, wrong: Int) {
            if fresh { overviewCache = nil }
            isPinching = true
            pinchStartZoom = zoom
            let z0 = zoom
            captureZoomAnchors(at: p)
            let start = ms { startBoardPinch(at: p) }
            var wrong = 0
            let began = CACurrentMediaTime()
            var laid: Double?
            for k in 1 ... 10 {
                if laid == nil, pinchInkLaid == .good { laid = CACurrentMediaTime() - began }
                moveBoardPinch(zoom: clampZoom(z0 * pow(f, CGFloat(k) / 10)), at: p)
                try? await Task.sleep(for: .milliseconds(60))
                // 縮小時從畫面外進來的圖都要在對的地方
                let w = bounds.width / scale / pow(f, CGFloat(k) / 10), h = bounds.height / scale / pow(f, CGFloat(k) / 10)
                if let v = pinchStartVisible { wrong = max(wrong, pv.misplacedImages(in: CGRect(x: v.midX - w / 2, y: v.midY - h / 2, width: w, height: h))) }
            }
            inkAfter.append(laid.map { String(format: "%.1f", $0) } ?? "沒趕上")
            let end = ms { endPinchTogether() }
            if let v = boardVisibleRect() { wrong = max(wrong, pv.misplacedImages(in: v)) }
            return (start, end, wrong)
        }
        var wrongs = 0, left = 0, slowest = 0.0
        for round in 0 ..< 4 {
            let new = round % 2 == 1
            NotePageView.cullImages = new
            NotePageView.spreadTexts = new
            _ = PerfLog.report(clear: true)
            var starts: [Int] = [], ends: [Int] = []
            for f in [0.3, 1 / 0.3, 1.6, 1 / 1.6] as [CGFloat] {
                let r = await pinch(f, fresh: true)
                starts.append(r.start)
                ends.append(r.end)
                wrongs += r.wrong
                // 分幾格排的：最多等 6 秒，全部要排好
                let t = CACurrentMediaTime()
                while pv.unrefinedTexts > 0, CACurrentMediaTime() - t < 6 { try? await Task.sleep(for: .milliseconds(20)) }
                slowest = max(slowest, CACurrentMediaTime() - t)
                left = max(left, pv.unrefinedTexts)
                try? await Task.sleep(for: .seconds(1))
            }
            let works = (PerfLog.report(clear: true)["works"] as? [[String: Any]] ?? []).filter { w in ["重排", "送出", "放手"].contains { "\(w["name"] ?? "")".hasPrefix($0) } }
                .map { "\($0["name"] ?? "") 最久 \($0["maxMs"] ?? 0)" }
            out.append("\(new ? "新" : "舊")做法：捏下去 \(starts) ms、放手 \(ends) ms（\(works.joined(separator: "、"))）")
        }
        out.append("看得到的圖都在對的地方：\(ok(wrongs == 0))；方塊最久 \(String(format: "%.1f", slowest)) 秒全部排好：\(ok(left == 0))；筆跡圖墊好 \(inkAfter.joined(separator: "、")) 秒；遠的圖藏著 \(pv.parkedCount) 張")
        print(out.joined(separator: "\n"))
        return out
    }

    /// 場景 textsame（v12.17.85；TextSelfTest.swift）：選取（edit＝開始輸入）、改（拖就是改 x、y），跟工具列、手勢走同一條路
    func selfTestText(_ id: UUID, edit: Bool = false, change: ((inout TextBox) -> Void)? = nil) {
        guard let tv = pageViews.values.lazy.compactMap({ $0.textViews[id] }).first else { return }
        if activeText !== tv || edit { activate(tv, edit: edit) }
        if let change = change { updateActive(change) }
    }

    // 場景 petpower（v12.17.85；PowerSelfTest.swift）：照真的手勢、PencilKit 會走的路做一次

    /// 兩指縮放一次，每格動一點
    func selfTestPinch(_ f: CGFloat, steps: Int = 30) async {
        guard isBoard else { return }
        let p = CGPoint(x: bounds.midX, y: bounds.midY)
        isPinching = true
        pinchStartZoom = zoom
        let z0 = zoom
        captureZoomAnchors(at: p)
        startBoardPinch(at: p)
        for k in 1 ... steps {
            moveBoardPinch(zoom: clampZoom(z0 * pow(f, CGFloat(k) / CGFloat(steps))), at: p)
            try? await Task.sleep(for: .milliseconds(16))
        }
        endPinchTogether()
    }

    /// 假裝寫一筆：下筆 → 筆跡進畫布 → 放開（n：第幾筆，寫在畫面中間一排一排）
    func selfTestWrite(near n: Int) {
        guard let pv = boardPV ?? pageViews.values.first else { return }
        let v = boardVisibleRect() ?? CGRect(x: 0, y: 0, width: pv.page.spec.width, height: pv.page.spec.height)
        let c = pv.canvas
        let at = CGRect(x: v.midX - 200 + CGFloat(n % 20) * 18, y: v.midY - 100 + CGFloat(n / 20 % 8) * 28, width: 4, height: 4)
        let one = PowerSelfTest.strokes(1, in: at, seed: UInt64(n) &* 7919 &+ 17)
        pv.canvasViewDidBeginUsingTool(c)
        c.drawing = c.drawing.appending(PKDrawing(strokes: one))
        pv.canvasViewDidEndUsingTool(c)
    }

    /// 新增一個文字方塊、打字、點旁邊收起來
    func selfTestType(_ text: String) async {
        createText(at: CGPoint(x: bounds.midX, y: bounds.midY + 120))
        try? await Task.sleep(nanoseconds: 500_000_000)
        if let tv = activeText { activate(tv, edit: true) }
        try? await Task.sleep(nanoseconds: 500_000_000)
        activeText?.textView.insertText(text)
        try? await Task.sleep(nanoseconds: 500_000_000)
        endTextSelection()
    }

    /// 遠的方塊重新判斷一次要不要藏
    func selfTestRefreshFar() {
        guard let pv = boardPV else { return }
        for t in pv.textViews.values { t.conceal(t.distant) }
    }

    /// 捲動停下來（selfTestScroll 自己改捲動位置，系統不會叫這個）
    func selfTestScrollEnded() { scrollSettled() }

    /// App 現在用了多少記憶體（跟系統算的一樣：phys_footprint）
    static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return r == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
    }

    private func selfTestCorner(_ image: UIImage, at r: CGRect, title: String) {
        let iv = UIImageView(image: image)
        iv.frame = r
        iv.contentMode = .scaleAspectFit
        iv.layer.borderColor = UIColor.systemYellow.cgColor
        iv.layer.borderWidth = 2
        iv.backgroundColor = .black
        addSubview(iv)
        let l = UILabel(frame: CGRect(x: r.minX, y: r.minY - 26, width: r.width, height: 24))
        l.text = title
        l.textColor = .systemYellow
        l.font = .boldSystemFont(ofSize: 15)
        addSubview(l)
    }

    /// 場景 voicepolish（v12.17.16）：AI 整理（模擬器多半沒有 Apple 智慧 → 確認退回規則）、從修改學、從筆記學
    func selfTestVoicePolish(_ done: @escaping (String) -> Void) {
        guard let pv = pageViews.values.first else { done("沒有頁面"); return }
        let samples = ["嗯，這一題先算電場", "答案是三，不對，是四", "那個 x 平方加 y 平方等於 r 平方",
                       "呃 E 等於 q 除以四 pi epsilon 零 r 平方", "漢米爾頓量的特徵直",
                       "偏尾分方程呃，不對是呃長尾分方程", "非其性偏為分方程求解", "這樣不對是因為少了負號"]
        Task { [weak self] in
            guard let self = self else { return }
            var out: [String] = ["Apple 智慧：" + (VoicePolish.unavailableReason() ?? "可以用")]
            for raw in samples {
                let base = VoiceWords.clean(raw, math: false)
                let ai = await VoicePolish.polish(base)
                let shown = ai ?? SpokenMath.convertIfOn(VoicePolish.dropFillers(base))
                out.append("\(raw) ⇒ \(shown)\(ai == nil ? "（規則）" : "（AI）")")
            }
            // 從修改學：語音打出「量子力學的能代結構」，使用者改成「能帶」
            var b = TextBox()
            b.text = "量子力學的能代結構"
            b.x = 30; b.y = 420; b.width = 300; b.fontSize = 18; b.rgba = [1, 1, 1, 1]
            var texts = self.model.texts(of: pv.page.id)
            texts.append(b)
            self.model.setTexts(texts, pageID: pv.page.id)
            pv.syncTexts(texts)
            VoiceLearn.record(box: b.id, inserted: b.text, fullText: b.text)
            if let s = VoiceLearn.suggestion(box: b.id, now: "量子力學的能帶結構") {
                out.append("改字 → 提示：以後「\(s.0)」自動改成「\(s.1)」？")
                _ = VoiceWords.add(["\(s.0) → \(s.1)"])
                out.append("按「好」之後詞庫有：\(VoiceWords.fixes.contains { $0.0 == s.0 && $0.1 == s.1 } ? "有" : "沒有")；「量子力學的能代」⇒ \(VoiceWords.clean("量子力學的能代"))")
                VoiceLearn.ask(s.0, s.1)                     // 截圖看提示的樣子
            } else {
                out.append("改字 → 沒有提示（不對）")
            }
            // 從筆記學
            let t = VoiceLearn.terms(in: "## 延展電子態是什麼？\n### ▍延展態（extended state）\n布洛赫波（Bloch wave）是…")
            out.append("從筆記抽詞：" + t.joined(separator: "、"))
            done(out.joined(separator: "\n"))
        }
    }

    /// 場景 voicestop（v12.17.80）：按兩次完成、馬上再開、又馬上按完成 → 不可以在背景開始聽；之後再開還是正常
    func selfTestVoiceStop(_ done: @escaping (String) -> Void) {
        guard let pv = boardPV, let dir = ProcessInfo.processInfo.environment["VOICE_TEST_DIR"] else { done("沒有 VOICE_TEST_DIR"); return }
        let base = URL(fileURLWithPath: dir)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".flac") }.sorted()
        guard names.count > 2, let f = try? AVAudioFile(forReading: base.appendingPathComponent(names[2])),
              let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
              (try? f.read(into: b)) != nil, let d = b.floatChannelData?[0] else { done("讀不到錄音：不對"); return }
        let sound = Array(UnsafeBufferPointer(start: d, count: Int(b.frameLength)))
        let boxes = (0 ..< 3).map { i -> TextBox in
            var t = TextBox()
            t.x = 60; t.y = 500 + CGFloat(i) * 120; t.width = 380; t.fixedWidth = 380; t.fontSize = 18; t.rgba = [1, 1, 1, 1]
            return t
        }
        let page = pv.page.id, voice = VoiceInput.shared
        @MainActor func put(_ t: TextBox) {
            let texts = model.texts(of: page) + [t]
            model.setTexts(texts, pageID: page)
            pv.syncTexts(texts)
        }
        @MainActor func begin(_ t: TextBox) {
            put(t)
            voice.testAudio = [sound]
            voice.testModel = base.appendingPathComponent("model.gguf").path
            startVoice(.box(t.id, pageID: page))
        }
        Task { [weak self] in
            guard let self = self else { return }
            var out: [String] = []
            begin(boxes[0])
            try? await Task.sleep(for: .seconds(3))
            self.stopVoice()
            self.stopVoice()                                             // 不等了
            begin(boxes[1])                                              // 上一次還在收尾，馬上再開
            try? await Task.sleep(for: .milliseconds(100))
            let waiting = !voice.running
            self.stopVoice()                                             // 又馬上按完成
            await voice.settled()
            try? await Task.sleep(for: .seconds(2))
            out.append("馬上再開又馬上按完成（那時候\(waiting ? "還沒" : "已經")開始）：沒有在背景聽：\(!voice.running && self.voiceMode == nil && self.voiceBar.superview == nil ? "對" : "不對")")
            let t0 = CACurrentMediaTime()
            begin(boxes[2])
            try? await Task.sleep(for: .seconds(2))
            self.stopVoice()
            while self.voiceMode != nil, CACurrentMediaTime() - t0 < 240 { try? await Task.sleep(for: .milliseconds(200)) }
            self.endTextSelection()
            let got = self.model.texts(of: page).first { $0.id == boxes[2].id }?.text ?? "不見了"
            out.append("之後再開，照樣打進方塊（\(Int(CACurrentMediaTime() - t0)) 秒）：\(got)：\(got.contains("歸一化") ? "對" : "不對")")
            done(out.joined(separator: "\n"))
        }
    }

    /// 場景 voicefile（v12.17.70）：不開麥克風，把錄音檔餵進去，走跟真的講話一樣的流程。
    /// 一次一句一個方塊、一次全部打進同一個方塊
    func selfTestVoiceFile(_ done: @escaping (String) -> Void) {
        guard let pv = boardPV, let dir = ProcessInfo.processInfo.environment["VOICE_TEST_DIR"] else { done("沒有 VOICE_TEST_DIR"); return }
        let base = URL(fileURLWithPath: dir)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".flac") }.sorted()
        let sounds = names.compactMap { name -> [Float]? in
            guard let f = try? AVAudioFile(forReading: base.appendingPathComponent(name)),
                  let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
                  (try? f.read(into: b)) != nil, let d = b.floatChannelData?[0] else { return nil }
            return Array(UnsafeBufferPointer(start: d, count: Int(b.frameLength)))
        }
        // 旁邊先寫一點筆記：跟真的一樣，附近的術語會拿去當提示
        let s = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
        let at = pv.convert(CGPoint(x: bounds.width * 0.12, y: bounds.height * 0.42), from: self)
        var note = TextBox()
        note.text = "球諧函數（spherical harmonics）：角度的部分"
        note.x = at.x / s; note.y = at.y / s - 60; note.width = 400; note.fontSize = 18; note.rgba = [1, 1, 1, 1]
        var texts = model.texts(of: pv.page.id)
        texts.append(note)
        model.setTexts(texts, pageID: pv.page.id)
        pv.syncTexts(texts)
        Task { [weak self] in
            guard let self = self else { return }
            var out = ["錄音 \(sounds.count) 段"]
            @MainActor func run(_ mode: VoiceMode, _ part: ArraySlice<[Float]>) async -> Double {
                await VoiceInput.shared.settled()                     // 上一次收尾會清掉 testAudio
                let t0 = CACurrentMediaTime()
                VoiceInput.shared.testAudio = Array(part)
                VoiceInput.shared.testModel = base.appendingPathComponent("model.gguf").path
                self.startVoice(mode)
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                self.stopVoice()
                while self.voiceMode != nil, CACurrentMediaTime() - t0 < 150 { try? await Task.sleep(nanoseconds: 200_000_000) }
                let used = CACurrentMediaTime() - t0
                if self.voiceMode != nil {                             // 太久：再按一次「完成」，膠囊要馬上收掉
                    self.stopVoice()
                    out.append(self.voiceMode == nil && self.voiceBar.superview == nil ? "（太久，按了不等：膠囊馬上收掉，對）" : "（按了不等，膠囊還在，錯）")
                }
                return used
            }
            let a = await run(.notes(pageID: pv.page.id, x: at.x / s, y: at.y / s), sounds.prefix(4))
            let boxes = self.model.texts(of: pv.page.id).filter { $0.id != note.id }
            out.append("一句一個方塊：\(boxes.count) 個，\(String(format: "%.1f", a)) 秒")
            out += boxes.map { "・" + $0.text }
            var box = TextBox()
            box.x = at.x / s + 480; box.y = at.y / s; box.width = 380; box.fixedWidth = 380; box.fontSize = 18; box.rgba = [1, 1, 1, 1]
            texts = self.model.texts(of: pv.page.id)
            texts.append(box)
            self.model.setTexts(texts, pageID: pv.page.id)
            pv.syncTexts(texts)
            let b = await run(.box(box.id, pageID: pv.page.id), sounds.dropFirst(4))
            self.endTextSelection()
            out.append("打進同一個方塊（\(String(format: "%.1f", b)) 秒）：" + (self.model.texts(of: pv.page.id).first { $0.id == box.id }?.text ?? "不見了"))
            // 講到一半換方塊（v12.17.80）：第 5 段後面沒有停，直接換到第二個方塊再講第 6 段
            var left = TextBox(), right = TextBox()
            for (i, k) in [CGFloat(0), 120].enumerated() {
                var t = TextBox()
                t.x = at.x / s + 480; t.y = at.y / s + 200 + k; t.width = 380; t.fixedWidth = 380; t.fontSize = 18; t.rgba = [1, 1, 1, 1]
                if i == 0 { left = t } else { right = t }
            }
            texts = self.model.texts(of: pv.page.id) + [left, right]
            self.model.setTexts(texts, pageID: pv.page.id)
            pv.syncTexts(texts)
            await VoiceInput.shared.settled()
            VoiceInput.shared.testAudio = Array(sounds.dropFirst(4).prefix(2))
            VoiceInput.shared.testSwitch = 1
            VoiceInput.shared.testModel = base.appendingPathComponent("model.gguf").path
            self.startVoice(.box(left.id, pageID: pv.page.id))
            self.voicePlaces.append(.box(right.id, pageID: pv.page.id))
            self.voiceMode = .box(right.id, pageID: pv.page.id)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            self.stopVoice()
            let t1 = CACurrentMediaTime()
            while self.voiceMode != nil, CACurrentMediaTime() - t1 < 150 { try? await Task.sleep(nanoseconds: 200_000_000) }
            self.endTextSelection()
            out.append("講到一半換方塊：" + [left, right].map { t in self.model.texts(of: pv.page.id).first { $0.id == t.id }?.text ?? "收掉了" }.joined(separator: "／"))
            for i in VoiceLog.items { print("紀錄", i) }
            done(out.joined(separator: "\n"))
        }
    }

    /// 場景 voicemodel、voiceask（v12.17.70）：設定裡的模型那一段、第一次按麥克風時的詢問
    func selfTestVoiceModel(ask: Bool) {
        if ask {
            startVoiceNotes(at: CGPoint(x: bounds.midX, y: bounds.midY))       // 真的按「語音」：先問、還不開麥克風
            return
        }
        VoiceModels.shared.fakeForScreenshot()
        let vc = UIHostingController(rootView: NavigationStack {
            Form { VoiceModelSection() }.navigationTitle("設定").navigationBarTitleDisplayMode(.inline)
        })
        vc.modalPresentationStyle = .formSheet
        Presenter.present(vc)
    }

    /// 場景 voicewords（v12.17.71）：詞庫一個一個加、刪、復原；從筆記學兩次結果要一樣；最後打開畫面
    func selfTestVoiceWords() {
        var out = PetSelfTest.voiceWords()
        if let pv = pageViews.values.first {
            var b = TextBox()
            b.text = "# 態疊加\n超導體（superconductor）的庫柏對（Cooper pair）"
            b.x = 60
            b.y = 60
            model.setTexts([b], pageID: pv.page.id)
        }
        Task { @MainActor in
            let first = await VoiceLearn.scanNow(), words = VoiceLearn.autoTerms
            let second = await VoiceLearn.scanNow()
            out.append("\(first > 0 && first == second && words == VoiceLearn.autoTerms ? "對" : "不對")：從筆記學兩次，結果一樣（\(words.joined(separator: "、"))，\(first)、\(second) 個）")
            VoiceWordsSheet.present()
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            print(out.joined(separator: "\n"))
            print("[場景結果]")
        }
    }

    /// 場景 googleset、googlelogin（v12.17.70）：設定裡備份那一段；真的按「用 Google 帳號登入」會跳出什麼。googlefull：雲端空間不夠的提示
    func selfTestGoogle(login: Bool, full: Bool = false) {
        if !login { GoogleDrive.shared.fakeForScreenshot() }
        // 雲端放不放得下（GB）：還剩、這一份 → 傳不傳（v12.17.72：不夠就不傳，也不刪舊的）
        let g: (Double) -> Int64 = { Int64($0 * 1_000_000_000) }
        for c in [(10, 1, true), (1.5, 1, true), (1.4, 1, false), (0.2, 1, false), (0, 2, false), (-1, 0.1, false)] as [(Double, Double, Bool)] {
            let ok = GoogleDrive.fits(left: g(c.0), need: g(c.1))
            print("\(ok == c.2 ? "對" : "不對")：剩 \(c.0)、要 \(c.1) → \(ok ? "傳" : "不傳、跳提示")")
        }
        // 自動備份：同一種問題一天只說一次；自己按的每次都說
        let b = BackupManager.shared
        b.testForgetTold()
        let told = [b.shouldTell(automatic: true, noSpace: true), b.shouldTell(automatic: true, noSpace: true), b.shouldTell(automatic: false, noSpace: true)]
        print("\(told == [true, false, true] ? "對" : "不對")：自動第一次說、第二次不說、自己按的說")
        b.testForgetTold()
        if full {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                b.driveFailed(GoogleDrive.noSpaceText(need: g(1.8), left: g(1.2), old: 3), automatic: true, noSpace: true)
                print("[場景結果]")
            }
        }
        let vc = UIHostingController(rootView: NavigationStack {
            Form { BackupSection() }.navigationTitle("設定").navigationBarTitleDisplayMode(.inline)
        })
        vc.modalPresentationStyle = .formSheet
        Presenter.present(vc)
        if login { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { GoogleDrive.shared.signIn() } }
    }

    /// 場景 voicemath（v12.17.15）：一串假的辨識結果 → VoiceWords.clean（詞庫改字＋數學式轉 LaTeX），結果放進一個方塊排版
    func selfTestVoiceMath(_ done: @escaping (String) -> Void) {
        guard let pv = pageViews.values.first else { done("沒有頁面"); return }
        let samples = SpokenMath.samples + ["漢米爾頓量作用在本正態上"]
        let lines = samples.map { "• " + VoiceWords.clean($0) }
        var b = TextBox()
        b.text = lines.joined(separator: "\n")
        b.fontSize = 15
        b.x = 30
        b.y = 30
        b.fixedWidth = 535
        b.width = 535
        b.rgba = [1, 1, 1, 1]
        var texts = model.texts(of: pv.page.id)
        texts.append(b)
        model.setTexts(texts, pageID: pv.page.id)
        pv.syncTexts(texts)
        let words = VoiceWords.text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasPrefix("#") }
        var out = ["詞庫 \(words.count) 行、有哈密頓量：\(words.contains("哈密頓量") ? "是" : "不是")、提示 \(VoiceWords.hints.count) 個"]
        out += zip(samples, lines).map { "\($0) ⇒ \($1.dropFirst(2))" }
        done(out.joined(separator: "\n"))
    }

    /// 自動測試（htmldrop，v12.17.67）：拖 .html（只有檔案、像 Finder 多附檔名）、拖一段選取的字、貼夾著 HTML 的整則回覆
    func selfTestHTMLDrop(_ done: @escaping (String) -> Void) {
        let saved = """
        <!doctype html>
        <html data-saved="" lang="zh-Hant"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <link rel="stylesheet" href="https://cdn.jsdelivr.net/npm/@tabler/icons-webfont@3.42.0/dist/tabler-icons.min.css" media="print" onload="this.media='all'">
        <style>:root{--p:light-dark(#111,#eee)}body{margin:0;padding:16px;font-family:sans-serif;color:var(--p)}</style></head><body><div id="vis-container">
        <link rel="stylesheet" href="https://cdnjs.cloudflare.com/ajax/libs/KaTeX/0.16.9/katex.min.css">
        <svg viewBox="0 0 680 200" width="100%"><circle cx="340" cy="100" r="80" fill="none" stroke="#878787"/><line x1="340" y1="100" x2="396" y2="43" stroke="#7F77DD" stroke-width="3"/></svg>
        <input type="range" min="0" max="180" value="60"><div id="eq"></div>
        <script src="https://cdnjs.cloudflare.com/ajax/libs/KaTeX/0.16.9/katex.min.js"></script>
        <script>katex.render('|\\\\psi\\\\rangle=\\\\cos\\\\frac{\\\\theta}{2}|+\\\\rangle+e^{i\\\\phi}\\\\sin\\\\frac{\\\\theta}{2}|-\\\\rangle',document.getElementById('eq'))</script></div></body></html>
        """
        guard let page = model.notebook.rows.first?.pages.first else { done("沒有頁面"); return }
        var out: [String] = [] { didSet { if let l = out.last { print("htmldrop：" + l) } } }
        func provider(_ html: String, plain: String?, name: String?) -> NSItemProvider {
            let p = NSItemProvider()
            p.registerDataRepresentation(forTypeIdentifier: UTType.html.identifier, visibility: .all) { finish in
                finish(Data(html.utf8), nil)
                return nil
            }
            if let plain = plain {
                p.registerDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier, visibility: .all) { finish in
                    finish(Data(plain.utf8), nil)
                    return nil
                }
            }
            p.suggestedName = name
            return p
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("bloch_test.html")
        try? Data(saved.utf8).write(to: file)
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            @MainActor func cards() -> Int { self.model.images(of: page.id).filter { HTMLCard.parse($0.url) != nil }.count }
            @MainActor func wait(_ n: Int) async {
                let t0 = CACurrentMediaTime()
                while cards() < n, CACurrentMediaTime() - t0 < 70 { try? await Task.sleep(nanoseconds: 200_000_000) }
            }
            let left = CGPoint(x: self.bounds.width * 0.25, y: self.bounds.height * 0.3)
            let onlyPaste = SelfTest.scene == "pastemix"           // 只測貼整則回覆，不拖東西
            HTMLCardRenderer.shared.pretendTimeouts = onlyPaste ? 2 : 1       // 第一次（貼上的那個場景前兩次）假裝逾時，看重試
            if SelfTest.scene == "htmldrop" {
            if let p = NSItemProvider(contentsOf: file) { self.receiveDropped([p], at: left) }
            await wait(1)
            out.append("拖檔案：\(cards()) 張卡片（應該 1）；\(PerfLog.drops.last ?? "")；步驟 \(HTMLCardRenderer.shared.steps)")
            self.receiveDropped([provider(saved, plain: "bloch_test.html", name: "bloch_test")], at: CGPoint(x: self.bounds.width * 0.7, y: self.bounds.height * 0.3))
            await wait(2)
            out.append("像 Finder 多附檔名：\(cards()) 張卡片（應該 2）；\(PerfLog.drops.last ?? "")；步驟 \(HTMLCardRenderer.shared.steps)")
            }
            if !onlyPaste {
            let all = self.model.images(of: page.id).count
            self.receiveDropped([provider("<p>選取的一段字，<b>重點</b></p>", plain: "選取的一段字，重點", name: nil)], at: left)
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            out.append("拖一段選取的字：HTML 卡片還是 \(cards()) 張（應該 2），多了 \(self.model.images(of: page.id).count - all) 張筆記本卡片（應該 1）")
            }
            let had = cards()
            let reply = "### 布洛赫球\n\n任意自旋態可以寫成\n$$|\\psi\\rangle=\\cos\\frac{\\theta}{2}|+\\rangle+e^{i\\phi}\\sin\\frac{\\theta}{2}|-\\rangle$$\n\n下面拖拖看：\n\n```html\n" + saved
                + "\n```\n\n- $\\theta$ 決定機率\n- $\\phi$ 是相對相位\n\n```python\nprint(1 < 2)\n```"
            let texts = self.model.texts(of: page.id).count
            let started = self.selfTestPasteMixed(reply, at: CGPoint(x: self.bounds.width * 0.15, y: self.bounds.height * 0.5))
            await wait(had + 1)
            try? await Task.sleep(nanoseconds: 500_000_000)
            out.append("貼整則回覆：\(started ? "有拆" : "沒拆（不對）")；多 \(self.model.texts(of: page.id).count - texts) 個方塊（應該 2）、共 \(cards()) 張卡片（應該 \(had + 1)）")
            self.history.undo()
            try? await Task.sleep(nanoseconds: 300_000_000)
            out.append("上一步一次：多 \(self.model.texts(of: page.id).count - texts) 個方塊（應該 0）、共 \(cards()) 張卡片（應該 \(had)）")
            self.history.redo()
            try? await Task.sleep(nanoseconds: 300_000_000)
            let plainCode = HTMLCard.split("說明\n```swift\nlet a = 1\n```\n結束") == nil
            out.append("沒有 HTML 的回覆不拆：\(plainCode ? "對" : "不對")")
            done(out.joined(separator: "\n"))
        }
    }

    /// 自動測試（htmlcard，v12.17.66）：認 HTML、貼上變卡片、打開操作、擋換頁、相機更新、上一步
    func selfTestHTMLCard(_ done: @escaping (String) -> Void) {
        let widget = """
        <div style="display:flex;align-items:center;gap:12px;margin:0 0 1rem"><label style="font-size:14px;color:var(--text-secondary)">量子數 n</label>
        <input type="range" id="n" min="1" max="6" value="1" step="1" style="flex:1" oninput="draw(this.value)"><span id="out" style="font-weight:500">1</span>
        <button onclick="sendPrompt('無限深方井的能階為什麼跟 n 平方成正比？')">問 Claude ↗</button></div>
        <svg width="100%" viewBox="0 0 680 260" role="img"><title>無限深方井</title>
        <g class="c-blue"><rect x="40" y="20" width="180" height="56" rx="8" stroke-width="0.5"/><text class="th" x="130" y="40" text-anchor="middle" dominant-baseline="central">無限深方井</text><text class="ts" x="130" y="58" text-anchor="middle" dominant-baseline="central">寬度 a</text></g>
        <g class="c-amber"><rect x="460" y="20" width="180" height="56" rx="8" stroke-width="0.5"/><text class="th" x="550" y="40" text-anchor="middle" dominant-baseline="central">能量</text><text class="ts" x="550" y="58" text-anchor="middle" dominant-baseline="central">跟 n² 成正比</text></g>
        <line x1="222" y1="48" x2="456" y2="48" class="arr" marker-end="url(#arrow)"/>
        <line x1="40" y1="170" x2="640" y2="170" class="leader"/><path id="wave" fill="none" stroke="#185FA5" stroke-width="2"/></svg>
        <script>function draw(n){document.getElementById('out').textContent=n;var d='M40 170';for(var i=0;i<=120;i++){d+=' L'+(40+i*5)+' '+(170-70*Math.sin(n*Math.PI*i/120)).toFixed(1);}document.getElementById('wave').setAttribute('d',d);}draw(1);</script>
        """
        let document = """
        <!DOCTYPE html><html><head><title>複利試算</title><style>body{font-family:sans-serif;margin:24px;background:#fdf6e3}h1{color:#b58900}</style></head>
        <body><h1>複利試算</h1><p>本金 1000，年利率 5%</p><table border="1" cellpadding="8"><tr><th>年</th><th>金額</th></tr><tr><td>10</td><td>1629</td></tr></table>
        <p id="net">還沒試</p><script>fetch('https://example.com/').then(function(){document.getElementById('net').textContent='連得出去（不對）';}).catch(function(){document.getElementById('net').textContent='連別的網站：擋住了（對）';});
        setTimeout(function(){location.href='https://example.com/';},300);</script></body></html>
        """
        var out: [String] = [] { didSet { if let l = out.last { print("htmlcard：" + l) } } }
        let yes = [widget, document, "```html\n" + widget + "\n```", "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 10 10\"><rect width=\"5\" height=\"5\"/></svg>"]
        let no = ["若 a < b 且 b > c，則 a 和 c 的大小不能確定，要另外判斷才行", "<b>重點</b>", "可以用 <div> 標籤包起來，最後記得寫 </div>，不然版面會亂掉",
                  "```swift\nlet a = 1\nlet b: Array<Int> = [1, 2, 3]\nprint(a, b)\n```", "$x<y$ 而且 $y>z$ 的時候，這個不等式才會成立，記得檢查邊界條件"]
        out.append("認得出 HTML \(yes.filter { HTMLCard.source(from: $0) != nil }.count)／4；一般文字不會誤認 \(no.filter { HTMLCard.source(from: $0) == nil }.count)／5")
        guard let page = model.notebook.rows.first?.pages.first else { done("沒有頁面"); return }
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            @MainActor func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
            @MainActor func waitCards(_ n: Int) async -> Double {
                let t0 = CACurrentMediaTime()
                while self.model.images(of: page.id).count < n, CACurrentMediaTime() - t0 < 25 { await pause(0.1) }
                return CACurrentMediaTime() - t0
            }
            UIPasteboard.general.string = widget
            self.pasteFromMenu(at: CGPoint(x: self.bounds.width * 0.27, y: self.bounds.height * 0.62))
            let t1 = await waitCards(1)
            out.append("第一張：" + HTMLCardRenderer.shared.steps.joined(separator: "、"))
            UIPasteboard.general.string = document
            self.pasteFromMenu(at: CGPoint(x: self.bounds.width * 0.76, y: self.bounds.height * 0.62))
            let t2 = await waitCards(2)
            out.append("第二張：" + HTMLCardRenderer.shared.steps.joined(separator: "、"))
            let cards = self.model.images(of: page.id)
            out.append(String(format: "貼上：%d 張卡片（應該 2），%.1f 秒、%.1f 秒；大小 %@", cards.count, t1, t2,
                              cards.map { "\(Int($0.width))×\(Int($0.height))" }.joined(separator: "、")))
            let blocked = HTMLCardRenderer.shared.lastBlocked
            out.append("網頁想自己跳走：\(blocked.contains { $0.hasPrefix("https://example.com") } ? "擋住了（對）" : "沒擋到（不對）\(blocked)")")
            guard let first = cards.first else { done(out.joined(separator: "\n")); return }
            let before = first.file
            await pause(0.5)
            self.openHTMLCard(first, pageID: page.id)
            await pause(2.5)
            guard let panel = self.htmlPanel else { done((out + ["浮動視窗沒打開"]).joined(separator: "\n")); return }
            let r = await panel.selfTestRun("var e=document.getElementById('n'); e.value=4; e.dispatchEvent(new Event('input')); return document.getElementById('out').textContent;")
            out.append("打開操作：滑桿拉到 4 → 網頁顯示 \(r ?? "沒反應")")
            panel.selfTestShoot()
            await pause(1.5)
            let after = self.model.images(of: page.id).first { $0.id == first.id }
            out.append("相機更新卡片：\(after?.file != before ? "換了（對）" : "沒換（不對）")")
            self.history.undo()
            await pause(0.3)
            out.append("上一步：\(self.model.images(of: page.id).first { $0.id == first.id }?.file == before ? "變回原本（對）" : "沒變回（不對）")")
            self.history.redo()
            await pause(0.3)
            // 拷貝整張卡片再貼上
            if let pv = self.pageViews[page.id], let box = self.model.images(of: page.id).first(where: { $0.id == first.id }) {
                self.selectImage(box, on: pv)
                self.copyImage(cut: false)
                self.pasteFromMenu(at: CGPoint(x: self.bounds.width * 0.5, y: self.bounds.height * 0.3))
                await pause(0.5)
                let all = self.model.images(of: page.id)
                out.append("拷貝貼上：\(all.count) 張（應該 3），還是 HTML 卡片：\(HTMLCard.parse(all.last?.url) != nil ? "是" : "否")")
                self.history.undo()
            }
            done(out.joined(separator: "\n"))
        }
    }

    /// 場景 htmllook（v12.17.81）：舊卡片補名片、點一下選取、右下角打開、區塊裡也打得開、改名、換顏色、裁剪、上一步
    func selfTestHTMLLook(_ done: @escaping (String) -> Void) {
        guard let pv = boardPV else { done("沒有白板"); return }
        let page = pv.page
        func ok(_ b: Bool) -> String { b ? "對" : "不對" }
        let source = """
        <!DOCTYPE html><html><head><title>無限深方井的能階</title><style>body{font-family:sans-serif;margin:24px;background:#fff;color:#222}
        .r{display:flex;gap:12px;margin:14px 0}.b{flex:1;padding:18px;border-radius:10px;background:#eef2ff;text-align:center}</style></head>
        <body><h2>無限深方井的能階</h2><div class="r"><div class="b">n = 1<br>E</div><div class="b">n = 2<br>4E</div><div class="b">n = 3<br>9E</div></div>
        <button style="padding:10px 18px">下一個能階</button><p>能量跟 n 的平方成正比。</p></body></html>
        """
        let plain = "<div style=\"padding:20px;font-size:20px\"><style>.a{color:red}</style><p>沒有標題的小工具，名片寫第一段字</p><button>按我</button></div>"
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            var out: [String] = [] { didSet { if let l = out.last { print("htmllook：" + l) } } }
            @MainActor func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
            HTMLCard.defaultStrip = 0
            guard let id = HTMLCard.save(source), let id2 = HTMLCard.save(plain),
                  let shot = await HTMLCardRenderer.shared.snapshot(source, dark: false),
                  let shot2 = await HTMLCardRenderer.shared.snapshot(plain, dark: true) else { done("拍不到：不對"); return }
            out.append("名稱：\(HTMLCard.title(source))／\(HTMLCard.title(plain))：\(ok(HTMLCard.title(plain).hasPrefix("沒有標題的小工具")))")
            let a = self.pagePoint(CGPoint(x: 0, y: 0), on: pv), b = self.pagePoint(CGPoint(x: self.bounds.width, y: self.bounds.height), on: pv)
            let seen = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
            @MainActor func card(_ image: UIImage, _ link: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, dark: Bool) -> ImageBox {
                var c = ImageBox(file: Store.saveImage(image, pageID: page.id) ?? "")
                c.x = seen.minX + seen.width * x
                c.y = seen.minY + seen.height * y
                c.width = seen.width * w
                c.height = c.width * image.size.height / image.size.width
                c.url = HTMLCard.link(link, dark: dark)
                return c
            }
            // 舊的卡片：一張下面是空的、一張下面緊接著字
            let free = card(shot, id, 0.05, 0.16, 0.4, dark: false), tight = card(shot2, id2, 0.5, 0.16, 0.34, dark: true)
            var under = TextBox()
            under.text = "緊接在下面的字"
            under.x = tight.x + 20
            under.y = tight.y + tight.height + 6
            under.fontSize = 18
            under.rgba = [1, 1, 1, 1]
            self.model.setImages([free, tight], pageID: page.id)
            self.model.setTexts([under], pageID: page.id)
            pv.syncImages([free, tight])
            pv.syncTexts([under])
            self.dressOldHTMLCards()
            for _ in 0 ..< 60 where self.model.images(of: page.id).contains(where: { $0.strip == nil }) { await pause(0.1) }
            await pause(0.4)
            @MainActor func now(_ i: UUID) -> ImageBox? { self.model.images(of: page.id).first { $0.id == i } }
            guard let f1 = now(free.id), let t1 = now(tight.id) else { done("卡片不見：不對"); return }
            out.append("舊卡片補名片：下面空的往下長 \(ok(f1.strip == 0 && f1.width == free.width && f1.height > free.height))；下面有字的不壓到 \(ok(t1.strip == 0 && abs(t1.height - tight.height) < 0.5 && t1.width < tight.width))")
            // 點一下：選取，不打開
            @MainActor func spot(_ box: ImageBox, _ x: CGFloat, _ y: CGFloat) -> CGPoint {
                let s = pv.bounds.width / page.spec.width
                return self.convert(CGPoint(x: (box.x + box.width * x) * s, y: (box.y + box.height * y) * s), from: pv)
            }
            self.singleTap(at: spot(f1, 0.5, 0.4))
            await pause(0.3)
            out.append("點中間：選取 \(ok(self.imageEditor?.box.id == f1.id))、沒有打開 \(ok(self.htmlPanel?.superview == nil))")
            if let e = self.imageEditor {
                let bar = e.selfTestBar, win = self.window?.bounds ?? .zero
                @MainActor func mode(_ x: CGFloat, _ y: CGFloat) -> String { e.selfTestMode(at: e.convert(spot(f1, x, y), from: self)) }
                out.append("選取後：中間＝\(mode(0.5, 0.4))、右下角的鈕＝\(mode(0.94, 0.955))、最角落＝\(mode(1, 1))：\(ok(mode(0.5, 0.4) == "move" && mode(0.94, 0.955) == "expand" && mode(1, 1) == "scale"))；工具列在畫面裡 \(ok(win.insetBy(dx: -1, dy: -1).contains(bar)))")
            }
            // 改名、換顏色、裁剪、上一步
            self.changeHTMLStrip(f1.id, caption: "方井能階（自己取的名字）", strip: 4)
            let c1 = now(f1.id)
            out.append("改名換顏色：\(ok(c1?.strip == 4 && c1?.file != f1.file && abs((c1?.height ?? 0) - f1.height) < 1 && c1.map { HTMLCard.name($0) } == "方井能階（自己取的名字）"))")
            self.imageEditor?.selfTestCrop(CGRect(x: 0, y: 0.1, width: 0.7, height: 0.6))
            let c2 = now(f1.id)
            let want = f1.width * 0.7 * HTMLCard.stripRatio + f1.height * 0.6
            out.append(String(format: "裁剪：高 %.1f（應該 %.1f）：", c2?.height ?? 0, want) + ok(abs((c2?.height ?? 0) - want) < 2 && c2?.strip == 4))
            self.endImageSelection()
            self.history.undo()
            await pause(0.3)
            out.append("上一步：\(ok(now(f1.id) == f1))")
            // 沒選取，直接按右下角
            self.singleTap(at: spot(f1, 0.94, 0.955))
            await pause(0.5)
            out.append("沒選取直接按右下角：打開 \(ok(self.htmlPanel?.superview != nil && self.htmlPanel?.imageID == f1.id))")
            self.htmlPanel?.close()
            // 在區塊裡：點中間選到區塊，右下角照樣打開
            self.setBoardMarks(frames: [BoardFrame(name: "區塊", x: t1.x - 20, y: t1.y - 20, width: t1.width + 40, height: t1.height + 90)], pins: self.boardPins)
            await pause(0.3)
            self.singleTap(at: spot(t1, 0.5, 0.4))
            await pause(0.3)
            let framed = self.selectedFrameID != nil && self.htmlPanel?.superview == nil
            self.deselectFrame()
            self.singleTap(at: spot(t1, 0.94, 0.93))
            await pause(0.5)
            out.append("在區塊裡：點中間選到區塊 \(ok(framed))、右下角打開 \(ok(self.htmlPanel?.superview != nil && self.htmlPanel?.imageID == t1.id))")
            self.htmlPanel?.close()
            // 看樣子：八個顏色，選取其中一張
            var show = self.model.images(of: page.id)
            for i in 0 ..< 8 {
                var c = card(HTMLCard.dress(i % 2 == 0 ? shot : shot2, title: "\(HTMLCard.tint(i).name)：" + HTMLCard.title(i % 2 == 0 ? source : plain), strip: i),
                             i % 2 == 0 ? id : id2, 0.03 + CGFloat(i % 4) * 0.22, i < 4 ? 0.46 : 0.7, 0.2, dark: i % 2 == 1)
                c.strip = i
                show.append(c)
            }
            self.model.setImages(show, pageID: page.id)
            pv.syncImages(show)
            await pause(0.3)
            self.singleTap(at: spot(f1, 0.5, 0.4))
            done(out.joined(separator: "\n"))
        }
    }

    /// 場景 htmlsweep（v12.17.81）：刪掉卡片之後原始碼什麼時候清
    func selfTestHTMLSweep() async -> String {
        guard let pv = boardPV else { return "沒有白板：不對" }
        func ok(_ b: Bool) -> String { b ? "對" : "不對" }
        let page = pv.page.id
        var out: [String] = [] { didSet { if let l = out.last { print("htmlsweep：" + l) } } }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 120)).image { c in UIColor.systemTeal.setFill(); c.fill(CGRect(x: 0, y: 0, width: 300, height: 120)) }
        @MainActor func put(_ id: String, _ x: CGFloat) -> UUID? { addHTMLCard(image, id: id, dark: false, pageID: page, frame: CGRect(x: x, y: 300, width: 200, height: 94)) }
        @MainActor func remove(_ id: UUID?) { setImagesRecorded(model.images(of: page).filter { $0.id != id }, pageID: page) }
        func there(_ id: String) -> Bool { HTMLCard.source(id) != nil }
        guard let a = HTMLCard.save("<p>要刪的 \(UUID())</p>"), let other = HTMLCard.save("<p>沒人用、但沒刪過卡片的 \(UUID())</p>") else { return "存不進去：不對" }
        @MainActor func beat() async { try? await Task.sleep(for: .milliseconds(300)) }      // 每一步分開，上一步才會一步一步退
        let one = put(a, 100)
        await beat()
        let file = model.images(of: page).first { $0.id == one }?.file ?? ""
        let place = Store.imagesDir(page).appendingPathComponent(file)
        Store.finishPendingSaves()
        let had = Store.exists(place)
        let two = put(a, 400)
        await beat()
        remove(one)
        await beat()
        let held = Store.exists(place)
        model.selfTestForgetDropped()
        await HTMLSweep.run(all: true)
        out.append("兩張同樣的只刪一張：原始碼還在 \(ok(there(a)))；刪掉那張的圖檔 還開著時在 \(ok(had && held))、之後清掉 \(ok(!Store.exists(place)))")
        let place2 = Store.imagesDir(page).appendingPathComponent(model.images(of: page).first { $0.id == two }?.file ?? "")
        remove(two)
        await beat()
        await HTMLSweep.run(all: true)
        let kept = there(a)
        history.undo()
        try? await Task.sleep(for: .milliseconds(300))
        out.append("全刪掉、還開著：還在 \(ok(kept))；上一步卡片回來、打得開 \(ok(model.images(of: page).contains { $0.id == two } && there(a)))")
        // 歷史版本裡還有
        let snap = Store.makeSnapshot(model.notebook, id: model.meta.id, manual: true, reason: "測試")
        history.redo()
        try? await Task.sleep(for: .milliseconds(300))
        model.selfTestForgetDropped()                               // 假裝關掉了，不能再上一步
        await HTMLSweep.run(all: true)
        out.append("歷史版本還有：還在 \(ok(snap != nil && there(a) && model.images(of: page).isEmpty))、圖檔也在 \(ok(Store.exists(place2)))")
        if let s = snap { Store.deleteSnapshot(s, notebook: model.meta.id) }
        // 剪貼簿裡
        var box = ImageBox(file: "x")
        box.url = HTMLCard.link(a, dark: false)
        Self.clipImages = [(box, image)]
        await HTMLSweep.run(all: true)
        out.append("剪貼簿裡還有：還在 \(ok(there(a)))")
        Self.clipImages = []
        // 有一本讀不出來（只剩半截）
        let broken = Store.systemDir.appendingPathComponent("測試壞掉", isDirectory: true)
        Store.ensureDir(broken)
        try? Data("{\"rows\":[{".utf8).write(to: broken.appendingPathComponent("notebook.json"))
        await HTMLSweep.run(all: true)
        out.append("有一本壞掉：這次不清 \(ok(there(a)))")
        try? FileManager.default.removeItem(at: broken)
        let gone = await HTMLSweep.run(all: true)
        out.append("都沒有了：清掉 \(ok(gone.contains(a) && !there(a)))；沒刪過卡片的不碰 \(ok(there(other)))")
        out.append("第二張的圖檔一起清掉 \(ok(!Store.exists(place2)))")
        // 換顏色換下來的圖檔：還開著就留著，之後清掉；現在在用的不碰。一般照片刪掉也不碰
        let c = put(other, 100)
        await beat()
        var photo = ImageBox(file: Store.saveImage(image, pageID: page) ?? "")
        photo.x = 600; photo.y = 300; photo.width = 100; photo.height = 40
        setImagesRecorded(model.images(of: page) + [photo], pageID: page)
        await beat()
        let old = model.images(of: page).first { $0.id == c }?.file ?? ""
        if let c = c, let b = model.images(of: page).first(where: { $0.id == c }) {
            selectImage(b, on: pv)
            await beat()
            changeHTMLStrip(c, caption: "換個名字", strip: 3)
            await beat()
            endImageSelection()
        }
        await beat()
        remove(photo.id)
        await beat()
        Store.finishPendingSaves()
        let now = model.images(of: page).first { $0.id == c }?.file ?? ""
        func disk(_ f: String) -> Bool { !f.isEmpty && Store.exists(Store.imagesDir(page).appendingPathComponent(f)) }
        await HTMLSweep.run(all: true)
        let still = disk(old)
        model.selfTestForgetDropped()
        await HTMLSweep.run(all: true)
        out.append("換顏色：還開著舊圖還在 \(ok(still && old != now))、之後清掉 \(ok(!disk(old)))；現在的圖還在 \(ok(disk(now)))；一般照片不碰 \(ok(disk(photo.file)))")
        // 剛記下要清、又貼了同樣的內容
        let again = HTMLCard.save("<p>又貼一次</p>") ?? ""
        HTMLSweep.dropped([again])
        _ = HTMLCard.save("<p>又貼一次</p>")
        HTMLSweep.keep(again)
        await HTMLSweep.run(all: true)
        out.append("又貼了同樣的：不清 \(ok(there(again)))")
        return out.joined(separator: "\n")
    }

    /// 場景 pastehtml（v12.17.14）：模擬 Claude 網頁回覆的 HTML（h2、h3、粗體、空段落、KaTeX）→ Markdown 方塊；純文字的空白行
    func selfTestPasteHTML(_ done: @escaping (String) -> Void) {
        guard let pv = pageViews.values.first else { done("沒有頁面"); return }
        func katex(_ tex: String, _ shown: String, display: Bool) -> String {
            let k = "<span class=\"katex\"><span class=\"katex-mathml\"><math xmlns=\"http://www.w3.org/1998/Math/MathML\"><semantics><mrow><mi>\(shown)</mi></mrow><annotation encoding=\"application/x-tex\">\(tex)</annotation></semantics></math></span><span class=\"katex-html\" aria-hidden=\"true\"><span class=\"base\"><span class=\"strut\"></span><span class=\"mord mathnormal\">\(shown)</span><span class=\"msupsub\"><span class=\"vlist\">k</span></span></span></span></span>"
            return display ? "<span class=\"katex-display\">" + k + "</span>" : k
        }
        let html = "<meta charset='utf-8'><div class=\"font-claude-response\"><h2>延展電子態是什麼？</h2><p>&nbsp;</p>"
            + "<h3>▍延展態（extended state）</h3><p>電子的波函數<strong>不集中</strong>在某一個原子附近，而是遍布整個晶體。</p><p>&nbsp;</p><p> </p>"
            + "<p>在晶體中，延展態的標準形式是布洛赫波：</p>"
            + katex(#"\psi_k(\vec r) = e^{i\vec k\cdot\vec r} u_k(\vec r)"#, "ψ", display: true)
            + "<p>其中 " + katex(#"u_k(\vec r)"#, "u", display: false) + " 跟晶格同週期，<em>重點</em>是 <code>k</code>。</p>"
            + "<hr><blockquote><p>考試常考</p></blockquote><ul><li>能帶</li><li>能隙</li></ul></div>"
        UIPasteboard.general.items = [["public.html": html, "public.utf8-plain-text": "延展電子態是什麼？"]]
        pasteFromMenu(at: pv.convert(CGPoint(x: 30, y: 30), to: self))
        let t1 = model.texts(of: pv.page.id).last
        var out: [String] = []
        out.append("網頁 → Markdown 方塊：\(t1?.isMarkdown == true ? "是" : "不是")")
        out.append("轉出來的原文：\n" + (t1?.text ?? "").replacingOccurrences(of: "\n", with: "⏎\n"))
        // 純文字（Markdown 原文）裡只有空白的行
        UIPasteboard.general.string = "\n第一段\n\n \n\n\u{3000}\n第二段\n\n$$\na\n\nb\n$$\n\n"
        pasteFromMenu(at: pv.convert(CGPoint(x: 330, y: 620), to: self))
        let t2 = model.texts(of: pv.page.id).last
        out.append("純文字空行：" + (t2?.text ?? "").replacingOccurrences(of: "\n", with: "⏎"))
        done(out.joined(separator: "\n"))
    }

    /// 場景 video（v12.17.11）：網址解析、貼上 YouTube 連結變卡片、點卡片浮動播放、看到第幾秒、⏱ 時間戳記
    func selfTestVideo(_ done: @escaping (String) -> Void) {
        guard let pv = pageViews.values.first else { done("沒有頁面"); return }
        var out: [String] = []
        let cases = ["https://www.youtube.com/watch?v=jNQXAC9IVRw&t=12s", "https://youtu.be/jNQXAC9IVRw?t=1m5s",
                     "https://youtube.com/shorts/abcDEF12345", "https://claude.ai/chat/x"]
        out.append("網址：" + cases.map { u -> String in
            let url = URL(string: u)!
            return (YouTube.videoID(url) ?? "不是") + (YouTube.startSeconds(url).map { "@\($0)" } ?? "")
        }.joined(separator: "、"))
        UIPasteboard.general.string = "https://youtu.be/vKNloeiccCc"     // 使用者的課程影片（禁止嵌入）
        pasteFromMenu(at: pv.convert(CGPoint(x: 60, y: 60), to: self))
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self = self else { return }
            let card = self.model.images(of: pv.page.id).last
            out.append("卡片：\(card?.url != nil ? "有（\(Int(card!.width))×\(Int(card!.height))）" : "沒有")")
            if let c = card {
                let center = pv.convert(CGPoint(x: (c.x + c.width / 2) * pv.bounds.width / pv.page.spec.width,
                                                y: (c.y + c.height / 2) * pv.bounds.width / pv.page.spec.width), to: self)
                out.append("點卡片的位置找到卡片：\(self.imageHit(at: center)?.1.id == c.id ? "是" : "不是")")
                if let link = c.url, let url = URL(string: link), let vid = YouTube.videoID(url) {
                    self.showVideo(vid, start: nil)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                guard let self = self else { return }
                if let panel = self.videoPanel {
                    out.append("播放視窗：開著，\(panel.webMode ? "網頁模式" : "嵌入")，看到 \(panel.current) 秒、錯誤碼 \(panel.lastError) \(panel.errorText.prefix(30))")
                    self.insertTimestamp(panel.videoID, seconds: 754)
                    let t = self.model.texts(of: pv.page.id).last
                    out.append("時間戳記：\(t?.text ?? "沒有")，\(t?.url ?? "")")
                } else {
                    out.append("播放視窗：沒有開（可能不能嵌入、改開 App）")
                }
                done(out.joined(separator: "\n"))
            }
        }
    }

    // 場景 lassocolor（v12.17.87，ColorSelfTest.swift）用的
    /// 沿著這個範圍（這個畫面的座標）畫一圈套索
    func selfTestLasso(_ r: CGRect) {
        lassoPoints = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
        finishLasso()
    }
    func selfTestActivate(_ id: UUID, edit: Bool) {
        for pv in pageViews.values { if let tv = pv.textViews[id] { activate(tv, edit: edit) } }
    }
    var selfTestTextBar: TextBar { textBar }
    var selfTestImageBar: CGRect? { imageEditor?.testBar }

    /// 場景 selresize：選畫面中間一小塊的筆跡，假裝拖右下角放大 1.6 倍
    func selfTestSelectionResize(_ done: @escaping (String) -> Void) {
        guard let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id],
              let visible = boardVisibleRect() else { done("找不到白板"); return }
        let box = CGRect(x: visible.midX - visible.width * 0.2, y: visible.midY - visible.height * 0.15,
                         width: visible.width * 0.2, height: visible.height * 0.15)
        let strokes = pv.canvas.drawing.strokes
        let picked = strokes.indices.filter { box.contains(strokes[$0].renderBounds) }
        guard !picked.isEmpty else { done("畫面中間沒有筆跡（全部 \(strokes.count) 筆）"); return }
        showSelection(on: pv, indices: picked)
        guard let editor = shapeEditor else { done("選取框沒出來"); return }
        editor.layoutIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak editor] in
            editor?.selfTestResize(to: 1.6, steps: 40) { done("選了 \(picked.count) 筆／白板共 \(strokes.count) 筆。" + $0) }
        }
    }

    // MARK: 自動測試（v12.17.69）：筆跡很多、PDF 頁分層、翻頁、放大到 300%

    /// 場景 inkheavy：8000 筆的白板圈幾百筆：選取、外框、移動、放手、上一步、複製、刪除、搬區塊、收合各花多久，結果對不對；
    /// 跟以前「一筆一筆改」的寫法比
    func selfTestInkHeavy(_ done: @escaping (String) -> Void) {
        guard let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id] else { return done("找不到白板") }
        var out: [String] = []
        var bad: [String] = []
        func ms(_ body: () -> Void) -> Double {
            let t = CACurrentMediaTime()
            body()
            return (CACurrentMediaTime() - t) * 1000
        }
        func check(_ ok: Bool, _ what: String) { if !ok { bad.append(what) } }
        func near(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) < 0.6 && abs(a.minY - b.minY) < 0.6 && abs(a.width - b.width) < 0.6 && abs(a.height - b.height) < 0.6
        }
        func rects() -> [CGRect] { pv.canvas.drawing.strokes.map { $0.renderBounds } }
        /// 每一筆的位置：picked 的多了 d，其他的沒動
        func matches(_ now: [CGRect], _ base: [CGRect], picked: Set<Int>, d: CGPoint) -> Bool {
            now.count == base.count && now.indices.allSatisfy {
                near(now[$0], picked.contains($0) ? base[$0].offsetBy(dx: d.x, dy: d.y) : base[$0])
            }
        }
        func circle(_ w: CGFloat, _ h: CGFloat) {
            lassoPoints = (0 ... 72).map { i in
                let a = CGFloat(i) / 72 * 2 * .pi
                return CGPoint(x: bounds.midX + cos(a) * w / 2, y: bounds.midY + sin(a) * h / 2)
            }
            finishLasso()
        }
        let base = rects()
        // 1. 套索
        let lasso = ms { circle(620, 460) }
        guard let editor = shapeEditor else { return done("套索沒有選到東西（全部 \(base.count) 筆）") }
        let picked = editor.indices
        let set = Set(picked)
        let strokes = pv.canvas.drawing.strokes
        let chosen = picked.map { strokes[$0] }
        out.append(String(format: "白板 %d 筆，套索圈到 %d 筆：放開到選取框出來 %.0f ms", base.count, picked.count, lasso))
        // 2. 外框：新舊算法
        var path: CGPath?
        let fast = ms { path = SelectionEditorView.outline(of: chosen, pad: 8) }
        SelectionOutline.offForTest = true
        let some = Array(chosen.prefix(120))
        let slow = ms { _ = SelectionEditorView.outline(of: some, pad: 8) }
        SelectionOutline.offForTest = false
        let outside = chosen.filter { s in
            !(path?.contains(CGPoint(x: s.renderBounds.midX, y: s.renderBounds.midY), using: .winding) ?? false)
        }.count
        out.append(String(format: "外框：現在 %.0f ms；以前的算法光 %d 筆就要 %.0f ms；沒包到的筆 %d", fast, some.count, slow, outside))
        check(outside == 0, "外框漏掉 \(outside) 筆")
        // 3. 拿掉選到的筆（移動一開始要做的）：以前一筆一筆
        let n = min(picked.count, 40)
        let whole = pv.canvas.drawing
        let oldWay = ms {
            var d = whole
            for i in picked.prefix(n).reversed() { d.strokes.remove(at: i) }
        }
        let newWay = ms { _ = whole.removingStrokes(picked) }
        out.append(String(format: "從畫布拿掉選到的筆：現在 %.0f ms；以前 %d 筆就要 %.0f ms（全部約 %.0f ms）",
                          newWay, n, oldWay, oldWay / Double(max(n, 1)) * Double(picked.count)))
        // 4. 移動、放手、上一步、重做
        let d = CGPoint(x: 90, y: 60)
        let m = editor.selfTestMove(by: d, steps: 12)
        out.append(String(format: "移動：第一下 %.0f ms、之後每格最慢 %.1f ms、放手 %.0f ms", m.first, m.slowest, m.drop))
        check(matches(rects(), base, picked: set, d: d), "移動後位置不對")
        let undo = ms { history.undo() }
        check(matches(rects(), base, picked: [], d: .zero), "上一步沒有回到原位")
        let redo = ms { history.redo() }
        check(matches(rects(), base, picked: set, d: d), "重做後位置不對")
        history.undo()
        out.append(String(format: "上一步 %.0f ms、重做 %.0f ms", undo, redo))
        // 5. 複製一份、刪除
        showSelection(on: pv, indices: picked)
        let copy = ms { shapeEditor?.selfTestDuplicate() }
        let copied = rects()
        check(copied.count == base.count + picked.count, "複製後 \(copied.count) 筆")
        check(zip(copied.suffix(picked.count), picked).allSatisfy { near($0, base[$1].offsetBy(dx: 20, dy: 20)) }, "複製的位置不對")
        let delete = ms { shapeEditor?.selfTestDelete() }
        check(matches(rects(), base, picked: [], d: .zero), "刪掉複製的之後，跟原本不一樣")
        out.append(String(format: "複製一份 %.0f ms、刪除 %.0f ms", copy, delete))
        // 6. 區塊：搬、收合、展開（裡面的筆跡一起）
        let area = chosen.reduce(CGRect.null) { $0.union($1.renderBounds) }
        var f = BoardFrame(name: "測試區塊", x: area.minX, y: area.minY, width: area.width, height: area.height)
        f.color = 1
        setBoardMarks(frames: boardFrames + [f], pins: boardPins)
        let inside = Set(base.indices.filter { f.rect.contains(CGPoint(x: base[$0].midX, y: base[$0].midY)) })
        let moveFrame = ms { try? remoteMoveFrame(f.id, by: CGPoint(x: 0, y: 40)) }
        check(matches(rects(), base, picked: inside, d: CGPoint(x: 0, y: 40)), "搬區塊後位置不對")
        // 用上一步回原位。（直接搬回來的話，新位置本來就有的筆也算「在區塊裡」，會跟著一起動：區塊本來的規則）
        let moveBack = ms { history.undo() }
        check(matches(rects(), base, picked: [], d: .zero), "搬區塊按上一步，沒有回到原位")
        // 測試裡一口氣做的事會併成一步，剛加的區塊也跟著收回去：放回來
        if !boardFrames.contains(where: { $0.id == f.id }) { setBoardMarks(frames: boardFrames + [f], pins: boardPins) }
        let fold = ms { try? remoteFrameAction(f.id, collapse: true, fit: false) }
        let folded = pv.canvas.drawing.strokes.count
        check(folded == base.count - inside.count, "收合後剩 \(folded) 筆，應該 \(base.count - inside.count)")
        let open = ms { try? remoteFrameAction(f.id, collapse: false, fit: false) }
        let opened = rects()
        check(opened.count == base.count, "展開後 \(opened.count) 筆")
        out.append(String(format: "區塊（裡面 %d 筆）：搬 %.0f ms、上一步 %.0f ms、收合 %.0f ms、展開 %.0f ms",
                          inside.count, moveFrame, moveBack, fold, open))
        setBoardMarks(frames: boardFrames.filter { $0.id != f.id }, pins: boardPins)
        // 7. 存檔
        let queue = ms { pv.flush() }
        Store.finishPendingSaves()
        let file = Store.loadDrawing(page.id).strokes.count
        check(file == opened.count, "檔案裡 \(file) 筆")
        out.append(String(format: "存檔（主執行緒）%.1f ms、檔案 %d 筆", queue, file))
        out.append(bad.isEmpty ? "結果全部正確" : "有錯：" + bad.joined(separator: "；"))
        circle(620, 460)                                      // 截圖看外框的樣子
        done(out.joined(separator: "\n"))
    }

    /// 場景 pageflip：一列三張、每張幾百筆的筆記本往下捲：分幾格建 vs 以前一次全建
    static var buildAllForTest = false
    func selfTestPageFlip(_ done: @escaping (String) -> Void) {
        func summary(_ name: String, _ p: ScrollProbe) -> String {
            let slow = p.frames.filter { $0 > 25 }.count
            let very = p.frames.filter { $0 > 50 }.count
            let make = p.make.isEmpty ? 0 : p.make.reduce(0, +) / Double(p.make.count)
            return String(format: "%@：%d 格，超過 25 ms 的 %d 格、超過 50 ms 的 %d 格，最慢 %.0f ms；建了 %d 頁，一頁平均 %.1f ms",
                          name, p.frames.count, slow, very, p.frames.max() ?? 0, p.make.count, make)
        }
        func run(_ all: Bool, _ next: @escaping (ScrollProbe) -> Void) {
            Self.buildAllForTest = all
            outer.setContentOffset(.zero, animated: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.selfTestScroll(seconds: 5, speed: 30, done: next)
            }
        }
        run(false) { _ in                                     // 第一輪暖機（檔案讀過一次）
            run(true) { old in
                _ = PerfLog.report(clear: true)
                run(false) { new in
                    Self.buildAllForTest = false
                    var out = ["一列三張、每張約 700 筆，每格往下捲 30 點", summary("以前（整列一次建）", old), summary("現在（看得到的先建）", new)]
                    // 停最久的幾格在做什麼
                    let hitches = PerfLog.report(clear: false)["hitches"] as? [[String: Any]] ?? []
                    for h in hitches.sorted(by: { ($0["ms"] as? Int ?? 0) > ($1["ms"] as? Int ?? 0) }).prefix(4) {
                        out.append("  停 \(h["ms"] as? Int ?? 0) ms：\((h["works"] as? [String] ?? []).joined(separator: "、"))")
                    }
                    // 停下來之後，附近的頁要全部建好
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                        guard let self = self else { return }
                        out.append("停下來 2.5 秒後還在排隊的頁：\(self.waitingPageCount)（應該 0）")
                        // 往旁邊滑：露出來的旁頁馬上要在
                        let h = self.outer.bounds.height
                        let y = self.outer.contentOffset.y + h + 40
                        self.outer.contentOffset.y = self.clampOuterY(y + h)       // 跳到沒去過的地方
                        let list = self.model.notebook.rows
                        let top = self.outer.contentOffset.y
                        if let r = self.rows(from: top + 80, to: top + h - 80).first, let rv = self.rowViews[list[r].id], rv.pageFrames.count > 1 {
                            let side = list[r].pages[1].id
                            let was = self.pageViews[side] != nil
                            rv.contentOffset.x = rv.offsetFor(1, inPage: 0)
                            let now = self.pageViews[side]
                            out.append("滑到旁頁：滑之前\(was ? "已經建了" : "還沒建")、滑過去當下\(now != nil ? "有" : "沒有（不對）")，筆跡 \(now?.canvas.drawing.strokes.count ?? 0) 筆")
                        } else {
                            out.append("找不到可以往旁邊滑的列")
                        }
                        done(out.joined(separator: "\n"))
                    }
                }
            }
        }
    }

    /// 場景 pdfink：PDF 頁有螢光筆才分兩層（寫、貼上、上一步、換筆都要對），黑字不會被螢光筆蓋淡
    func selfTestPDFInk(_ done: @escaping (String) -> Void) {
        guard let page = model.notebook.rows.first?.pages.first, page.pdf != nil, let pv = pageViews[page.id] else { return done("第一頁不是 PDF") }
        var out: [String] = []
        var bad: [String] = []
        func step(_ name: String, layered: Bool, ink: Int) {
            let ok = pv.hasInkOverlay == layered && (!layered || pv.overlayStrokeCount == ink)
            out.append("\(name)：\(pv.hasInkOverlay ? "兩層（上面 \(pv.overlayStrokeCount) 筆）" : "一層")\(ok ? "" : " ← 不對")")
            if !ok { bad.append(name) }
        }
        func line(_ y: CGFloat, _ width: CGFloat, _ ink: PKInk, from x0: CGFloat = 60, to x1: CGFloat = 420) -> PKStroke {
            let pts = stride(from: x0, through: x1, by: 12).enumerated().map { k, x in
                PKStrokePoint(location: CGPoint(x: x, y: y + (width < 6 ? sin(x / 14) * 7 : 0)), timeOffset: Double(k) * 0.02,
                              size: CGSize(width: width, height: width), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
            }
            return PKStroke(ink: ink, path: PKStrokePath(controlPoints: pts, creationDate: Date()))
        }
        let pen = PKInk(.pen, color: .black)
        let marker = PKInk(.marker, color: UIColor.systemYellow.withAlphaComponent(0.8))
        setTool(PKInkingTool(.pen, color: .black, width: 3))
        step("剛打開", layered: false, ink: 0)
        let a = (0 ..< 3).map { line(300 + CGFloat($0) * 60, 3, pen) }
        pv.setDrawingRecorded(PKDrawing(strokes: a))
        step("寫三筆黑字", layered: false, ink: 3)
        pv.setDrawingRecorded(PKDrawing(strokes: [line(300, 22, marker)] + a))
        step("加一筆螢光筆", layered: true, ink: 3)
        history.undo()
        step("上一步", layered: false, ink: 3)
        history.redo()
        step("重做", layered: true, ink: 3)
        // 貼上兩筆（一筆螢光筆、一筆黑字）
        let all = pv.canvas.drawing.strokes
        pv.setDrawingRecorded(PKDrawing(strokes: all + [line(360, 22, marker), line(480, 3, pen)]))
        step("貼上一筆螢光筆、一筆黑字", layered: true, ink: 4)
        pv.setDrawingRecorded(PKDrawing(strokes: a))
        step("螢光筆都擦掉", layered: false, ink: 3)
        // 沒分層時只接一筆螢光筆在最後（貼上、拖進來）
        pv.setDrawingRecorded(PKDrawing(strokes: a + [line(420, 22, marker)]))
        step("只貼一筆螢光筆", layered: true, ink: 3)
        pv.setDrawingRecorded(PKDrawing(strokes: a))
        setTool(PKInkingTool(.marker, color: .systemYellow, width: 20))
        step("拿起螢光筆", layered: true, ink: 3)
        setTool(PKInkingTool(.pen, color: .black, width: 3))
        step("換回鋼筆", layered: false, ink: 3)
        // 截圖：PDF 的字、手寫的黑字在螢光筆上都要一樣黑
        pv.setDrawingRecorded(PKDrawing(strokes: [line(120, 60, marker), line(300, 22, marker), line(420, 22, marker)] + a))
        out.append(bad.isEmpty ? "全部正確" : "有錯：" + bad.joined(separator: "、"))
        done(out.joined(separator: "\n"))
    }

    /// 場景 zoom300：白板放大到 300%（v12.17.69，使用者：200% 太少）
    func selfTestZoom300(_ done: @escaping (String) -> Void) {
        var out: [String] = []
        for p in [1.0, 2.0, 3.0, 5.0] as [CGFloat] {
            let t = CACurrentMediaTime()
            selfTestZoom(percent: p)
            layoutIfNeeded()
            out.append(String(format: "要 %.0f%% → 停在 %.0f%%（%.0f ms）", p * 100, boardPercent * 100, (CACurrentMediaTime() - t) * 1000))
        }
        guard let pv = boardPV else { return done("找不到白板") }
        // 300% 時寫一筆在畫面正中間：座標對不對
        if let v = boardVisibleRect() {
            let more = BoardTileCheck.makeStrokes(count: 1, markers: 0, origin: CGPoint(x: v.midX, y: v.midY + 40), spread: CGSize(width: 1, height: 1))
            pv.setDrawingRecorded(pv.canvas.drawing.addingStrokes(more))
            out.append(String(format: "畫面看得到 %.0f × %.0f 點的範圍；畫布 %.0f × %.0f", v.width, v.height,
                              pv.canvas.frame.width, pv.canvas.frame.height))
        }
        out.append("記憶體 \(Int(PerfLog.footprintMB())) MB")
        out.append(abs(boardPercent - 3) < 0.01 ? "最多 300%：正確" : "不對：停在 \(boardPercent)")
        done(out.joined(separator: "\n"))
    }

    /// 場景 cardperf：白板上放幾張卡片、開一個浮動視窗：視窗重畫時不可以一直重讀整本；封面在背景畫
    func selfTestCardPerf(_ metas: [NotebookMeta], _ done: @escaping (String) -> Void) {
        var out: [String] = []
        for (i, meta) in metas.enumerated() {
            placeCard(for: meta, at: CGPoint(x: bounds.width * (0.12 + 0.17 * CGFloat(i % 5)), y: bounds.height * 0.78))
        }
        guard let first = metas.first, let pid = Store.loadNotebook(first.id).rows.first?.pages.first?.id else { return done("沒有筆記本") }
        model.openCard(first.id)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            let made = SelfTest.modelsMade
            // 換跳去的地方 20 次＝外面那層重畫 20 次（跟拖視窗一樣會重跑視窗裡那本的 init）
            for n in 0 ..< 20 {
                self.model.openCard(first.id, jumpTo: (pid, CGRect(x: 60, y: 60 + CGFloat(n), width: 200, height: 80)))
                try? await Task.sleep(nanoseconds: 80_000_000)
            }
            out.append("視窗重畫 20 次，整本多讀了 \(SelfTest.modelsMade - made) 次（應該 0；以前每次都讀）")
            _ = PerfLog.report(clear: true)
            UserDefaults.standard.removeObject(forKey: "cardCoverRevision." + (self.boardPV?.page.id.uuidString ?? ""))
            let drawn = self.cardCoversDrawn
            let t = CACurrentMediaTime()
            self.refreshCardCovers()
            let call = (CACurrentMediaTime() - t) * 1000
            try? await Task.sleep(nanoseconds: 9_000_000_000)
            let hitches = (PerfLog.report(clear: false)["hitches"] as? [[String: Any]] ?? []).compactMap { $0["ms"] as? Int }
            out.append(String(format: "重畫 %d 張封面：呼叫 %.1f ms、畫了 %d 張；這段時間主執行緒停超過 50 ms 的 %d 次，最久 %d ms",
                              metas.count, call, self.cardCoversDrawn - drawn, hitches.count, hitches.max() ?? 0))
            let before = self.cardCoversDrawn
            self.refreshCardCovers()                           // 再開一次：沒改過的不用畫
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            out.append("再打開一次白板：又畫了 \(self.cardCoversDrawn - before) 張（應該 0）")
            done(out.joined(separator: "\n"))
        }
    }

    /// 場景 undojump（v12.17.84）：1500 筆的白板按 6 次上一步，每一格都拍下來。
    /// 前後都一樣的那些點，中間不應該變；變了幾個點＝筆跡在跳。舊、新做法各跑一輪
    func selfTestUndoJump(_ done: @escaping (String) -> Void) {
        guard let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id], let seen = boardVisibleRect() else { done("找不到白板"); return }
        let area = CGRect(x: outer.bounds.midX - 300, y: outer.bounds.midY - 250, width: 600, height: 500)
        func shot() -> [UInt8] {
            let w = Int(area.width), h = Int(area.height)
            var out = [UInt8](repeating: 0, count: w * h)
            let f = UIGraphicsImageRendererFormat()
            f.scale = 1
            f.opaque = true
            let image = UIGraphicsImageRenderer(size: area.size, format: f).image { _ in
                outer.drawHierarchy(in: CGRect(x: -(area.minX - outer.bounds.minX), y: -(area.minY - outer.bounds.minY), width: outer.bounds.width, height: outer.bounds.height),
                                    afterScreenUpdates: false)
            }
            out.withUnsafeMutableBytes { raw in
                guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue), let cg = image.cgImage else { return }
                c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            return out
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            var lines: [String] = [], jumped: [Int] = []
            @MainActor func tryUndo(_ name: String, old: Bool, times: Int, watch: Double) async {
                NotePageView.oldSwap = old
                NotePageView.spareSwaps = 0
                let start = PKDrawing(strokes: BoardTileCheck.makeStrokes(count: 1500, markers: 0, origin: seen.origin, spread: seen.size, seed: 5))
                pv.replaceSilently(start, updateBaseline: true)
                try? await Task.sleep(for: .seconds(2))
                for k in 0 ..< times {
                    let more = BoardTileCheck.makeStrokes(count: 3, markers: 0, origin: CGPoint(x: seen.midX - 60, y: seen.midY - 60), spread: CGSize(width: 120, height: 120), seed: UInt64(70 + k))
                    pv.setDrawingRecorded(pv.canvas.drawing.appending(PKDrawing(strokes: more)))
                    try? await Task.sleep(for: .milliseconds(300))
                }
                try? await Task.sleep(for: .seconds(1))
                var worst = 0, bad = 0, frames = 0, late: [Int] = []
                for _ in 0 ..< times {
                    let before = shot(), t0 = Date()
                    self.undoManager?.undo()
                    var list: [(Int, [UInt8])] = []
                    while Date().timeIntervalSince(t0) < watch {
                        try? await Task.sleep(for: .milliseconds(12))
                        list.append((Int(Date().timeIntervalSince(t0) * 1000), shot()))
                    }
                    guard let after = list.last?.1 else { continue }
                    var same: [Int] = [], gone: [Int] = []
                    for i in after.indices {
                        let d = abs(Int(after[i]) - Int(before[i]))
                        if d <= 2 { same.append(i) } else if d > 40 { gone.append(i) }
                    }
                    for (_, f) in list {
                        frames += 1
                        let n = same.reduce(0) { $0 + (abs(Int(f[$1]) - Int(after[$1])) > 20 ? 1 : 0) }
                        worst = max(worst, n)
                        if n > 60 { bad += 1 }
                    }
                    if let t = list.first(where: { _, f in gone.filter { abs(Int(f[$0]) - Int(after[$0])) > 20 }.count * 10 < max(gone.count, 1) })?.0 { late.append(t) }
                }
                jumped.append(worst)
                lines.append("\(name)：拍了 \(frames) 格，有在跳的 \(bad) 格，最多 \(worst) 個點；那一筆多久不見 \(late.map { "\($0)" }.joined(separator: "、")) ms；清殘影換了 \(NotePageView.spareSwaps) 次")
            }
            await tryUndo("舊做法", old: true, times: 2, watch: 2)
            await tryUndo("新做法，連按", old: false, times: 3, watch: 0.7)
            await tryUndo("新做法，按完停著（含換畫布）", old: false, times: 2, watch: 5.5)
            NotePageView.oldSwap = false
            let swapped = NotePageView.spareSwaps
            // 按完馬上又寫：準備到一半的那張要丟掉，寫的不能不見
            self.undoManager?.redo()
            try? await Task.sleep(for: .seconds(2))                  // 底下那張已經放進去了
            let mine = BoardTileCheck.makeStrokes(count: 2, markers: 0, origin: CGPoint(x: seen.midX, y: seen.midY), spread: CGSize(width: 80, height: 80), seed: 99)
            pv.setDrawingRecorded(pv.canvas.drawing.appending(PKDrawing(strokes: mine)))
            try? await Task.sleep(for: .seconds(2.2))
            let early = pv.canvas.drawing.strokes.count
            try? await Task.sleep(for: .seconds(4))
            let n = pv.canvas.drawing.strokes.count, c = pv.subviews.filter { $0 is NoteCanvas }.count
            let ok = early == 1505 && n == 1505 && c == 1 && pv.canvas.alpha == 1 && pv.canvas.isUserInteractionEnabled && pv.canvas.delegate === pv
            lines.append((ok ? "對：" : "不對：") + "準備到一半又寫：\(early)、\(n) 筆（應該 1505）、畫布 \(c) 張、透明度 \(pv.canvas.alpha)")
            lines.append((swapped == 2 ? "對：" : "不對：") + "停著的時候換了 \(swapped) 次（應該 2）")
            lines.append(jumped.dropFirst().allSatisfy { $0 <= 60 } ? "對：新做法沒有跳" : "不對：新做法還在跳")
            done(lines.joined(separator: "\n"))
        }
    }

    /// 場景 pinchjump（v12.17.12）：假裝雙指放大 1.8 倍再放手：比較縮放最後一格和放手後幾格，某個方塊在螢幕上的位置差多少
    func selfTestPinchJump(_ done: @escaping (String) -> Void) {
        guard let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id] else { done("找不到白板"); return }
        let mid = CGPoint(x: bounds.midX, y: bounds.midY)
        var best: (UUID, CGFloat)?
        for v in pv.textViews.values where !v.isHidden {
            let c = v.convert(CGPoint(x: v.bounds.midX, y: v.bounds.midY), to: self)
            let d = hypot(c.x - mid.x, c.y - mid.y)
            if best == nil || d < best!.1 { best = (v.box.id, d) }
        }
        guard let id = best?.0 else { done("沒有文字方塊"); return }
        let pageID = page.id
        let before = pinchJumpRect(id, pageID: pageID)
        let start = CGPoint(x: bounds.midX - 60, y: bounds.midY - 40)
        let z0 = zoom
        isPinching = true
        pinchStartZoom = zoom
        captureZoomAnchors(at: start)
        startBoardPinch(at: start)
        for step in 1 ... 12 {
            let t = CGFloat(step) / 12
            moveBoardPinch(zoom: z0 * pow(1.8, t), at: CGPoint(x: start.x + 30 * t, y: start.y + 20 * t))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self = self else { return }
            let last = self.pinchJumpRect(id, pageID: pageID)
            self.endPinchTogether()
            let first = self.pinchJumpRect(id, pageID: pageID)
            var deltas = [Self.rectDelta(first, last)]
            for k in 1 ... 6 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.017 * Double(k)) { [weak self] in
                    guard let self = self else { return }
                    deltas.append(Self.rectDelta(self.pinchJumpRect(id, pageID: pageID), last))
                    guard k == 6 else { return }
                    let text = deltas.map { String(format: "%.2f", $0) }.joined(separator: "、")
                    done(String(format: "縮放前方塊寬 %.0f → 最後一格 %.0f\n放手當下＋之後 6 格跟最後一格差（點）：%@\n%@",
                                before.width, last.width, text, (deltas.max() ?? 99) <= 1 ? "都在 1 點內：沒有跳" : "有跳！"))
                }
            }
        }
    }

    /// 方塊在螢幕上的位置（含縮放中的 sublayerTransform）
    private func pinchJumpRect(_ id: UUID, pageID: UUID) -> CGRect {
        guard let v = pageViews[pageID]?.textViews[id] else { return .zero }
        return v.layer.convert(v.layer.bounds, to: layer)
    }

    private static func rectDelta(_ a: CGRect, _ b: CGRect) -> CGFloat {
        max(abs(a.minX - b.minX), abs(a.minY - b.minY), abs(a.width - b.width))
    }

    func selfTestZoom(percent: CGFloat) {
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        captureZoomAnchors(at: c)
        zoomLive(to: clampZoom(boardZoom100 * percent), at: c)      // 跟兩指縮放一樣有上下限
        finishZoom()
    }

    /// 自動測試：第一列推到最左、最右
    func selfTestRowEdge(right: Bool) {
        guard let id = model.notebook.rows.first?.id, let rv = rowViews[id], let r = rv.ranges.first else { return }
        rv.contentOffset.x = right ? r.hi : r.lo
    }

    /// 自動測試：兩根手指縮放的每一步（跟 handlePinch 一樣），放在 p 那一點
    func selfTestPinch(to z: CGFloat, at p: CGPoint, steps: Int = 12) async {
        isPinching = true
        pinchStartZoom = zoom
        captureZoomAnchors(at: p)
        setScrolling(false)
        startPagePinch(at: p)
        let from = zoom, to = clampZoom(z)
        for k in 1 ... steps {
            moveBoardPinch(zoom: from + (to - from) * CGFloat(k) / CGFloat(steps), at: p)
            try? await Task.sleep(for: .milliseconds(16))
        }
        setScrolling(true)
        endPinchTogether()
    }

    /// 自動測試：跟點兩下、雙指縮放一樣走動畫縮過去
    func selfTestZoom(to z: CGFloat) { animateZoom(to: clampZoom(z)) }

    /// 看現在的縮放決定要不要用筆跡圖；要的話，圖蓋不住畫面就在背景重畫一張
    func refreshInkOverview(force: Bool = false) {
        guard isBoard, let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id],
              let visible = boardVisibleRect() else { return }
        guard boardPercent < Self.overviewBelow else {
            if inkOverview { exitInkOverview(pv) }
            return
        }
        if inkOverview, !force, let r = overviewRegion, r.contains(visible) { return }
        if !force, let p = overviewPending, p.contains(visible) { return }   // 蓋得住的那張已經在畫了
        let s = pv.bounds.width / max(page.spec.width, 1)
        guard s > 0 else { return }
        let full = CGRect(x: 0, y: 0, width: page.spec.width, height: page.spec.height)
        let region = visible.insetBy(dx: -visible.width * 0.4, dy: -visible.height * 0.4).intersection(full)
        guard !region.isNull, region.width > 1, region.height > 1 else { return }
        let px = min(s * 2, 1)                                 // 螢幕上 1 點 = 2 像素，夠清楚
        overviewToken += 1
        let token = overviewToken
        overviewPending = region
        let ink = DrawingBox(drawing: pv.canvas.drawing)
        overviewPencil.isEnabled = true
        Task { @MainActor [weak self, weak pv] in
            let image = await Task.detached(priority: .userInitiated) {
                NotebookView.renderInkOffMain(ink.drawing, region: region, pxPerPt: px)
            }.value
            guard let self = self, let pv = pv, self.overviewToken == token else { return }
            self.overviewPending = nil
            guard self.boardPercent < Self.overviewBelow, !self.boardPinching else { return }
            pv.showPinchInk(image, region: region)
            pv.canvas.isHidden = true
            self.inkOverview = true
            self.overviewRegion = region
        }
    }

    private func exitInkOverview(_ pv: NotePageView) {
        overviewToken += 1                                     // 還在畫的圖不要了
        overviewPending = nil
        inkOverview = false
        overviewRegion = nil
        overviewPencil.isEnabled = false
        pv.canvas.isHidden = false
        pv.hidePinchInk(after: 0.3)
    }

    /// 縮很小時 Pencil 碰到：畫布回來（這一筆寫不進去），請使用者再寫一次
    @objc private func overviewPencilDown(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, inkOverview, let page = model.notebook.rows.first?.pages.first,
              let pv = pageViews[page.id] else { return }
        exitInkOverview(pv)
        showMessage("pencil.tip", "白板縮得很小時是預覽：已經可以寫了，再寫一次")
    }

    /// 背景畫筆跡圖（PKDrawing 本身可以在背景產生圖片）
    nonisolated static func renderInkOffMain(_ drawing: PKDrawing, region: CGRect, pxPerPt: CGFloat) -> UIImage {
        PowerLog.job("畫筆跡圖") { inkImage(drawing, region: region, pxPerPt: pxPerPt) }
    }

    nonisolated private static func inkImage(_ drawing: PKDrawing, region: CGRect, pxPerPt: CGFloat) -> UIImage {
        let size = CGSize(width: max(1, (region.width * pxPerPt).rounded()), height: max(1, (region.height * pxPerPt).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            guard !drawing.strokes.isEmpty else { return }
            drawing.image(from: region, scale: max(pxPerPt, 0.02)).draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// 縮放放手 1.5 秒後：內容改過的話，趁沒在寫字、捲動、縮放時重畫筆跡圖
    /// v12.17.46（閃退報告：App 在背景時這裡在主執行緒畫大張筆跡圖，記憶體不夠閃退）：
    /// App 不在前景、白板不在畫面上就不畫；改在背景畫，畫好時內容又改了就丟掉
    private func refreshOverviewWhenIdle() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self = self, self.isBoard, self.overviewDirty, !self.overviewIdleBusy, self.window != nil,
                  UIApplication.shared.applicationState == .active,
                  !self.boardPinching, !self.isPinching,
                  !self.outer.isTracking, !self.outer.isDecelerating,
                  let page = self.model.notebook.rows.first?.pages.first, let pv = self.pageViews[page.id],
                  !pv.isDrawing, let old = self.overviewCache else { return }
            self.overviewDirty = false
            self.overviewIdleBusy = true
            let ink = DrawingBox(drawing: pv.canvas.drawing)
            let region = old.region, px = old.pxPerPt
            Task { @MainActor [weak self] in
                let image = await Task.detached(priority: .utility) {
                    NotebookView.renderInkOffMain(ink.drawing, region: region, pxPerPt: px)
                }.value
                guard let self = self else { return }
                self.overviewIdleBusy = false
                guard !self.overviewDirty, self.overviewCache != nil else { return }   // 畫的時候又改了（或快取被清掉）：不要這張
                self.overviewCache = (image, region, px)
            }
        }
    }
    private var overviewIdleBusy = false

    /// App 進背景（MemoryTrim）：縮放用的筆跡圖放掉，下次縮放再畫
    @objc private func memoryTrimmed() {
        overviewCache = nil
        overviewDirty = true
    }

    @objc private func cameBack() {
        if !isBoard, window != nil { inkWatch.touched("回到 App") }
    }

    /// 白板的內容改了要重畫筆跡圖：第一次縮放時開始聽
    private func watchHistory() {
        guard !observingHistory else { return }
        observingHistory = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(boardContentChanged), name: .NSUndoManagerDidCloseUndoGroup, object: history)
        center.addObserver(self, selector: #selector(boardContentChanged), name: .NSUndoManagerDidUndoChange, object: history)
        center.addObserver(self, selector: #selector(boardContentChanged), name: .NSUndoManagerDidRedoChange, object: history)
    }

    /// 縮放中外圍的筆跡墊上去（v12.17.76）。畫布本來就蓋到畫面四周 45%，縮小超過那麼多才看得到這張，
    /// 所以沒準備好就先不墊、背景做好馬上補。以前沒準備好就在主執行緒當場畫、當場挖洞，兩指一捏下去停 0.05～0.16 秒。
    /// 舊的圖蓋得住就用舊的：剛寫的字在畫布那一塊（清楚的蓋在上面），看不出來；放手後再找空檔重畫
    private func layPinchInk(_ pv: NotePageView) {
        guard boardPinching, pinchInkLaid != .good else { return }
        if let c = overviewCache, let n = pinchNeed(pv: pv, page: pv.page) {
            let fits = Self.cacheFits(c, n)
            if fits || (pinchInkLaid == .none && c.region.intersects(n.need)) {
                // 畫布那一塊空著（免得兩份疊在一起）；已經是「筆跡用圖」（畫布藏起來了）就整張照用
                pv.showPinchInk(c.image, region: c.region, aroundCanvas: !inkOverview)
                pinchInkLaid = fits ? .good : .old
            }
        }
        if pinchInkLaid != .good, pinchInkTries < 3 {
            pinchInkTries += 1
            preparePinchInk(force: true)
        }
    }
    private var pinchInkTries = 0
    private enum PinchInk { case none, old, good }
    private var pinchInkLaid = PinchInk.none

    /// 縮放時外圍要墊的筆跡圖：要蓋住的範圍、畫的範圍（再大一點）、清楚度
    private func pinchNeed(pv: NotePageView, page: NotePage) -> (need: CGRect, region: CGRect, px: CGFloat)? {
        // 縮放中 boardVisibleRect 會把放大縮小算進去：用捏下去那一刻的
        guard let visible = boardPinching ? pinchStartVisible : boardVisibleRect() else { return nil }
        let s = pv.bounds.width / max(page.spec.width, 1)
        guard s > 0 else { return nil }
        let full = CGRect(x: 0, y: 0, width: page.spec.width, height: page.spec.height)
        let k = max(zoom / max(minZoom, 0.0001), 1) * 1.35
        let need = CGRect(x: visible.midX - visible.width * k / 2, y: visible.midY - visible.height * k / 2,
                          width: visible.width * k, height: visible.height * k).intersection(full)
        guard !need.isNull, need.width > 1, need.height > 1 else { return nil }
        let pxPerPt = s * (minZoom / max(zoom, 0.0001)) * 1.5
        let more = need.insetBy(dx: -need.width * 0.25, dy: -need.height * 0.25).intersection(full)
        return (need, more.isNull ? need : more, pxPerPt)
    }

    private static func cacheFits(_ c: (image: UIImage, region: CGRect, pxPerPt: CGFloat),
                                  _ n: (need: CGRect, region: CGRect, px: CGFloat)) -> Bool {
        c.region.contains(n.need) && c.pxPerPt >= n.px * 0.6 && c.pxPerPt <= n.px * 3
    }

    /// 縮放的筆跡圖先準備好（v12.17.48）：捲動停下來、縮放放手後，在背景畫好蓋得住的筆跡圖，
    /// 畫布那一塊空著（以前兩指一捏下去才在主執行緒畫、挖洞，筆跡多的白板每次縮放開頭都會頓一下）
    func preparePinchInk(force: Bool = false) {
        guard isBoard, !pinchPrepBusy, window != nil, UIApplication.shared.applicationState == .active,
              let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id],
              !pv.isDrawing, let n = pinchNeed(pv: pv, page: page) else { return }
        if !force, boardPinching || outer.isTracking || outer.isDecelerating { return }
        watchHistory()
        if let c = overviewCache, Self.cacheFits(c, n) { return }              // 已經準備好了
        pinchPrepBusy = true
        let rush: TaskPriority = force ? .userInitiated : .utility             // 手指已經在縮放了：快點
        let ink = DrawingBox(drawing: pv.canvas.drawing)
        let made = inkEdits
        Task { @MainActor [weak self] in
            let region = n.region, px = n.px
            let image = await Task.detached(priority: rush) { () -> UIImage in
                var out = UIImage()
                UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                    out = NotebookView.renderInkOffMain(ink.drawing, region: region, pxPerPt: px)
                }
                return out
            }.value
            guard let self = self else { return }
            self.pinchPrepBusy = false
            self.overviewCache = (image, region, px)
            self.overviewDirty = made != self.inkEdits         // 畫的時候又寫了字：之後找空檔再畫一次
            self.layPinchInk(pv)                               // 還在縮放：馬上墊上去
        }
    }
    private var pinchPrepBusy = false

    /// 白板一塊範圍的低解析度圖：底色、圖片、筆跡、文字（不畫格線：縮小時格線本來就會淡掉）
    private static func renderOverview(_ page: NotePage, drawing: PKDrawing, region: CGRect, pxPerPt: CGFloat) -> UIImage {
        let size = CGSize(width: max(1, (region.width * pxPerPt).rounded()), height: max(1, (region.height * pxPerPt).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            PaperRenderer.background(page.paperStyle).setFill()
            cg.fill(CGRect(origin: CGPoint.zero, size: size))
            cg.scaleBy(x: pxPerPt, y: pxPerPt)
            cg.translateBy(x: -region.minX, y: -region.minY)
            let full = CGRect(x: 0, y: 0, width: page.spec.width, height: page.spec.height)
            var near = page
            near.images = page.images?.filter { SelectionEditorView.imageBounds(of: $0).intersects(region) }
            near.texts = page.texts?.filter {
                CGRect(x: $0.x, y: $0.y - 40, width: $0.width + 40, height: 6000).intersects(region)
            }
            PageRenderer.drawImages(near, rect: full, above: false)
            if !drawing.strokes.isEmpty {
                var ink = UIImage()
                UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                    ink = drawing.image(from: region, scale: max(pxPerPt, 0.02))
                }
                ink.draw(in: region)
            }
            PageRenderer.drawImages(near, rect: full, above: true)
            PageRenderer.drawTexts(near, rect: full)
        }
    }

    /// 筆記本的縮放（v12.9）：跟白板一樣，縮放中只放大縮小畫面，放手才重排。
    /// 以前每動一下就重排所有頁面（畫布、文字方塊、圖片、PDF），頁面多、內容多就很卡。
    /// 附近的頁（上下各一個畫面）本來就載入了，縮小時看得到；更遠的放手後才出現
    private func startPagePinch(at p: CGPoint) {
        pinchStartPoint = p
        pinchLastPoint = p
        pinchLastZoom = zoom
        boardPinching = true
        outer.clipsToBounds = false
    }

    private func startBoardPinch(at p: CGPoint) {
        PerfLog.activity = "白板縮放"
        let t0 = CACurrentMediaTime()
        defer { PerfLog.note("縮放開始", ms: (CACurrentMediaTime() - t0) * 1000) }
        pinchStartPoint = p
        pinchLastPoint = p
        pinchLastZoom = zoom
        pinchStartVisible = boardVisibleRect()
        boardPinching = true
        hideBoardIndicators()
        frameBar.isHidden = true                               // 這兩個工具列不在 outer 裡，縮放中會對不上：先藏起來
        pinBar.isHidden = true
        outer.clipsToBounds = false                            // 縮小時，原本在畫面外的東西也看得到
        guard let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id] else { return }
        watchHistory()
        pinchInkLaid = .none
        pinchInkTries = 0
        layPinchInk(pv)
        // 格線只先鋪到畫面四周各一個畫面那麼大（v12.8.9：以前鋪到縮到最小時的整個範圍，線太多、太長，iPad 的畫面系統吃不消）
        if let v = pinchStartVisible { pv.pinchGrid(area: v.insetBy(dx: -v.width, dy: -v.height)) }
    }

    private var pinchStartVisible: CGRect?            // 縮放開始時看得到的範圍（頁面座標）
    private var pinchFilledAt: CFTimeInterval = 0

    /// 縮放中看得到的範圍變大、移動了：從畫面外進來的方塊補上內容（v12.17.66；最多每 0.05 秒一次）
    private func fillTextsWhilePinching(f: CGFloat, tx: CGFloat, ty: CGFloat) {
        guard isBoard, let start = pinchStartVisible, bounds.width > 0, f > 0,
              CACurrentMediaTime() - pinchFilledAt > 0.05,
              let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id] else { return }
        let s = pv.bounds.width / max(page.spec.width, 1)
        guard s > 0 else { return }
        // 螢幕的四邊換回「縮放前」這個畫面的座標，再換成頁面座標
        let c = outer.center
        let x0 = (bounds.minX - tx - c.x) / f + c.x
        let y0 = (bounds.minY - ty - c.y) / f + c.y
        let visible = CGRect(x: start.minX + (x0 - bounds.minX) / s, y: start.minY + (y0 - bounds.minY) / s,
                             width: bounds.width / f / s, height: bounds.height / f / s)
        PerfLog.measure("縮放中補方塊") { pv.fillTextsWhilePinching(visible: visible, zoom: f) }
        pinchFilledAt = CACurrentMediaTime()
    }

    private func moveBoardPinch(zoom z: CGFloat, at p: CGPoint) {
        pinchLastZoom = z
        pinchLastPoint = p
        guard boardPinching else {
            zoomLive(to: z, at: p)
            return
        }
        // 按下去時手指下的那一點跟著手指走：outer 以自己的中心放大 f 倍，再平移
        let f = z / max(pinchStartZoom, 0.0001)
        let c = outer.center
        let tx = p.x - c.x - f * (pinchStartPoint.x - c.x)
        let ty = p.y - c.y - f * (pinchStartPoint.y - c.y)
        // v12.8.7：改用 sublayerTransform。以前直接設 outer.transform，可是 layoutSubviews 每次都會
        // outer.frame = bounds，在有 transform 時設 frame 會把縮放「吃掉」、還改到捲動範圍：縮放中畫面不動、放手亂跳、一片空白
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outer.layer.sublayerTransform = CATransform3DMakeAffineTransform(CGAffineTransform(a: f, b: 0, c: 0, d: f, tx: tx, ty: ty))
        CATransaction.commit()
        if isBoard, let page = model.notebook.rows.first?.pages.first { pageViews[page.id]?.pinchGridFade(f) }
        fillTextsWhilePinching(f: f, tx: tx, ty: ty)
        updateBoardHUD()
        updatePageZoomHUD()                                    // 筆記本左下角的 %
    }

    /// 放手（v12.17.12，使用者：白板放大放手那一刻先閃回縮放前的畫面，才跳到新的大小）：
    /// 以前 endBoardPinch 一開始用「自己一個」CATransaction 把放大歸位並 commit：放手時通常沒有別的交易開著，
    /// 這個 commit 就是最外層、馬上送上螢幕 → 有一格是「沒放大、還沒重排」的舊畫面。
    /// 現在歸位、重排、捲動位置、finishZoom 全部包在同一個交易裡，做完才一起送出
    private func endPinchTogether() {
        let t0 = CACurrentMediaTime()
        defer {
            PerfLog.note("縮放放手", ms: (CACurrentMediaTime() - t0) * 1000)
            PerfLog.activity = isBoard ? "白板" : "筆記本"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.preparePinchInk() }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        endBoardPinch()
        finishZoom()
        PerfLog.measure("放手：送出") {
            layoutIfNeeded()
            CATransaction.commit()
        }
    }

    private func endBoardPinch() {
        guard boardPinching else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outer.layer.sublayerTransform = CATransform3DIdentity
        CATransaction.commit()
        outer.clipsToBounds = true
        // v12.17.8：放手時縮得很小：先把畫布藏起來、用整張筆跡圖（不挖洞），畫布就不用重畫一大片筆跡
        let toOverview = isBoard && pinchLastZoom / max(boardZoom100, 0.0001) < Self.overviewBelow
        if toOverview, let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id], let c = overviewCache {
            pv.showPinchInk(c.image, region: c.region)
            pv.canvas.isHidden = true
            inkOverview = true
            overviewRegion = nil                               // 這張是縮放用的低解析度圖：等一下換清楚的
        }
        zoomLive(to: pinchLastZoom, at: pinchLastPoint)        // 真的換到新的大小（只重排這一次）
        boardPinching = false
        if isBoard, let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id] {
            pv.endPinchGrid()
            if !inkOverview { pv.hidePinchInk(after: 0.35) }  // 畫布換好位置、畫好之前，外圍先用筆跡圖墊著
        }
        if selectedFrameID != nil { frameBar.isHidden = false }
        if selectedPinID != nil { pinBar.isHidden = false }
        if overviewDirty { refreshOverviewWhenIdle() }
    }

    /// p 是螢幕上的位置（這個畫面的座標）
    private func captureZoomAnchors(at p: CGPoint) {
        zoomAnchors = []
        for (id, rv) in rowViews where rv.pageFrames.indices.contains(rv.currentIndex) {
            let pf = rv.pageFrames[rv.currentIndex]
            zoomAnchors.append((id, rv.currentIndex, (rv.contentOffset.x + p.x - pf.minX) / max(pf.width, 1)))
        }
        let contentY = p.y + outer.contentOffset.y
        zoomVerticalAnchor = nil
        for row in model.notebook.rows {
            guard let rf = rowViews[row.id]?.frame else { continue }
            if contentY <= rf.maxY + rowGap {
                zoomVerticalAnchor = (row.id, (contentY - rf.minY) / max(rf.height, 1))
                break
            }
        }
        if zoomVerticalAnchor == nil, let last = model.notebook.rows.last, let rf = rowViews[last.id]?.frame {
            zoomVerticalAnchor = (last.id, (contentY - rf.minY) / max(rf.height, 1))
        }
    }

    /// 白板換到現在的 zoom、手指下（p）那一點不動之後，看得到的範圍（頁面座標；靠邊時會差一點，之後 updateBoardWindow 會再對）
    private func boardVisible(after p: CGPoint) -> CGRect? {
        guard isBoard, let row = model.notebook.rows.first, let page = row.pages.first, scale > 0, bounds.width > 0,
              let x = zoomAnchors.first(where: { $0.0 == row.id })?.2, let y = zoomVerticalAnchor, y.0 == row.id else { return nil }
        return CGRect(x: x * page.spec.width - p.x / scale, y: y.1 * page.spec.height - p.y / scale,
                      width: bounds.width / scale, height: bounds.height / scale)
    }

    /// 正在捲動（手指在捲或還在滑）
    var isMoving: Bool {
        outer.isTracking || outer.isDecelerating || rowViews.values.contains { $0.isTracking || $0.isDecelerating }
    }

    /// 兩指縮放中（或左下角 % 的縮放動畫）
    var isZooming: Bool { boardPinching || isPinching }

    private func zoomLive(to z: CGFloat, at p: CGPoint) {
        zoom = z
        updatePageZoomHUD()
        // v12.17.76：先算好放手後看得到哪裡。以前先照舊的位置擺一次畫布、排一次方塊，捲到對的地方之後又一次
        if let pv = boardPV, let v = boardVisible(after: p) {
            pv.canvasWindow = v.insetBy(dx: -v.width * Self.boardMargin, dy: -v.height * Self.boardMargin)
        }
        PerfLog.measure("整本重排") { layoutDocument() }
        for (id, index, fraction) in zoomAnchors {
            guard let rv = rowViews[id], rv.pageFrames.indices.contains(index),
                  rv.ranges.indices.contains(index) else { continue }
            let pf = rv.pageFrames[index]
            let r = rv.ranges[index]
            rv.contentOffset.x = min(max(pf.minX + fraction * pf.width - p.x, r.lo), r.hi)
        }
        if let anchor = zoomVerticalAnchor, let rf = rowViews[anchor.0]?.frame {
            outer.contentOffset.y = clampOuterY(rf.minY + anchor.1 * rf.height - p.y)
        }
        updateBoardWindow()                                    // 白板：畫布換到畫面附近
    }

    private func finishZoom() {
        if isBoard { PerfLog.measure("縮小筆跡預覽") { refreshInkOverview() } }
        PerfLog.measure("圖片換清楚度") { for pv in pageViews.values { pv.refreshImageResolution() } }      // v12.17.16：放大後圖片重新解碼得更清楚
        updatePageZoomHUD()
        isPinching = false
        if !isBoard { inkWatch.touched("縮放") }
        // v12.17.69：共用的水平位置照手指下那一列（以前是隨便一列）；要在建新進來的頁之前算好，那些頁才會對齊
        let rows = model.notebook.rows
        let ids = [zoomVerticalAnchor?.0, rows.indices.contains(focusRow) ? rows[focusRow].id : nil].compactMap { $0 }
        func atMain(_ rv: PageRowView) -> Bool { rv.currentIndex == rv.mainIndex && rv.ranges.indices.contains(rv.mainIndex) }
        if let rv = ids.compactMap({ rowViews[$0] }).first(where: atMain) ?? rowViews.values.first(where: atMain) {
            sharedInPageX = rv.contentOffset.x - rv.ranges[rv.mainIndex].lo
        }
        PerfLog.measure("放手：收尾") {
            updateLoadedPages()
            updateBoardWindow(force: true)
            for pv in pageViews.values { pv.refreshBackground() }
            updateFocus()
        }
    }

    func resetZoom() {
        // 白板：回到白板的 100%。v12.10：連續地縮放過去
        animateZoom(to: isBoard ? boardZoom100 : 1) { [weak self] in
            self?.refocus()
            self?.updateBoardHUD()
        }
    }

    // MARK: 新增、刪除、移動頁面

    /// 在第 position 個位置插入一張新的主頁（0 = 最前面）
    func insertRow(at position: Int) {
        if isBoard { return }                                  // 白板不加頁
        let rows = model.notebook.rows
        let at = min(max(position, 0), rows.count)
        var row = PageRow()
        let refIndex = min(max(at - 1, 0), rows.count - 1)
        if rows.indices.contains(refIndex) {
            let ref = rows[refIndex]
            row.pages[0].spec = ref.pages[ref.mainIndex].spec
            row.pages[0].paper = ref.pages[ref.mainIndex].paper      // 沿用旁邊那一頁的紙張
            if model.notebook.markdown == true {
                // Markdown 筆記本（v12.9.2）：新頁是空的 Markdown 頁（長高過的頁，新頁回到一張 A4 的比例）
                row.pages[0].spec.height = round(row.pages[0].spec.width * 842 / 595)
                let dark = row.pages[0].isDarkBackground
                let rgba = TextDefaults.rgba(model.meta.id) ?? defaultTextRGBA(pdf: !dark)
                row.pages[0].texts = [markdownPageBox(spec: row.pages[0].spec, text: "",
                                                      fontSize: TextDefaults.size(model.meta.id), rgba: rgba)]
            }
        }
        placeRow(row, at: at)
    }

    /// 把準備好的一列插在第 position 列前面，跳過去；按一次上一步就拿掉（新增頁面、貼上拷貝的頁共用；v12.17.85）
    func placeRow(_ row: PageRow, at position: Int) {
        let rows = model.notebook.rows
        let at = min(max(position, 0), rows.count)
        let returnRow = focusRow
        let returnPage = rows.indices.contains(focusRow) ? (rowViews[rows[focusRow].id]?.currentIndex ?? 0) : 0
        model.notebook.rows.insert(row, at: at)
        model.save()
        rebuild()
        if let rv = rowViews[row.id] {
            rv.currentIndex = row.mainIndex
            rv.contentOffset.x = rv.offsetFor(row.mainIndex, inPage: sharedInPageX)
        }
        scrollToRow(at)
        refocus()
        // 復原：拿掉這一頁，回到原本那一頁
        let rowID = row.id
        let back = returnRow >= at ? returnRow + 1 : returnRow
        history.registerUndo(withTarget: self) { notebook in
            notebook.undoInsertRow(rowID: rowID, returnRow: back, returnPage: returnPage)
        }
    }

    // MARK: 新增頁面的復原、重做

    /// 復原「新增一頁（上下）」：拿掉那一列，跳回新增之前所在的那一頁
    func undoInsertRow(rowID: UUID, returnRow: Int, returnPage: Int) {
        endTextSelection()
        dismissShapeEditor()
        guard let r = model.notebook.rows.firstIndex(where: { $0.id == rowID }), model.notebook.rows.count > 1 else { return }
        let snapshot = model.notebook.rows[r]
        for page in snapshot.pages { unloadPageView(page.id) }          // 先存檔，重做時還在
        model.notebook.rows.remove(at: r)
        model.save()
        rebuild()
        let target = returnRow > r ? returnRow - 1 : returnRow
        let row = min(max(target, 0), model.notebook.rows.count - 1)
        jump(toRow: row, page: min(returnPage, model.notebook.rows[row].pages.count - 1))
        history.registerUndo(withTarget: self) { notebook in
            notebook.redoInsertRow(snapshot, at: r, returnRow: returnRow, returnPage: returnPage)
        }
    }

    func redoInsertRow(_ row: PageRow, at position: Int, returnRow: Int, returnPage: Int) {
        let at = min(max(position, 0), model.notebook.rows.count)
        model.notebook.rows.insert(row, at: at)
        model.save()
        rebuild()
        jump(toRow: at, page: row.mainIndex)
        history.registerUndo(withTarget: self) { notebook in
            notebook.undoInsertRow(rowID: row.id, returnRow: returnRow, returnPage: returnPage)
        }
    }

    /// 復原「新增旁頁」：拿掉那一張，跳回新增之前看的那一張
    func undoInsertSidePage(rowID: UUID, pageID: UUID, returnIndex: Int) {
        endTextSelection()
        dismissShapeEditor()
        guard let r = model.notebook.rows.firstIndex(where: { $0.id == rowID }),
              let p = model.notebook.rows[r].pages.firstIndex(where: { $0.id == pageID }),
              model.notebook.rows[r].pages.count > 1 else { return }
        let page = model.notebook.rows[r].pages[p]
        unloadPageView(pageID)                                         // 先存檔，重做時還在
        model.notebook.rows[r].pages.remove(at: p)
        if p < model.notebook.rows[r].mainIndex { model.notebook.rows[r].mainIndex -= 1 }
        model.save()
        rebuild()
        jump(toRow: r, page: min(max(returnIndex, 0), model.notebook.rows[r].pages.count - 1))
        history.registerUndo(withTarget: self) { notebook in
            notebook.redoInsertSidePage(rowID: rowID, page: page, at: p, returnIndex: returnIndex)
        }
    }

    func redoInsertSidePage(rowID: UUID, page: NotePage, at position: Int, returnIndex: Int) {
        guard let r = model.notebook.rows.firstIndex(where: { $0.id == rowID }) else { return }
        let pos = min(max(position, 0), model.notebook.rows[r].pages.count)
        model.notebook.rows[r].pages.insert(page, at: pos)
        if pos <= model.notebook.rows[r].mainIndex { model.notebook.rows[r].mainIndex += 1 }
        model.save()
        rebuild()
        jump(toRow: r, page: pos)
        history.registerUndo(withTarget: self) { notebook in
            notebook.undoInsertSidePage(rowID: rowID, pageID: page.id, returnIndex: returnIndex)
        }
    }

    func addSidePage(row r: Int, left: Bool) {
        guard model.notebook.rows.indices.contains(r) else { return }
        addSidePage(rowID: model.notebook.rows[r].id, left: left)
    }

    /// 新增旁頁到最外側（拉到邊緣、概覽、截圖用）
    func addSidePage(rowID: UUID, left: Bool) {
        guard let r = model.notebook.rows.firstIndex(where: { $0.id == rowID }) else { return }
        let ref = model.notebook.rows[r]
        let page = NotePage(spec: ref.pages[ref.mainIndex].spec, paper: ref.pages[ref.mainIndex].paper)
        insertSidePage(rowID: rowID, at: left ? 0 : ref.pages.count, page: page)
    }

    /// 長按拖曳：把某一列移到 target 的位置
    func moveRow(id: UUID, toIndex target: Int) {
        guard let from = model.notebook.rows.firstIndex(where: { $0.id == id }),
              from != target, model.notebook.rows.indices.contains(target) else { return }
        flushAll()
        registerStructureUndo(model.notebook, drawings: [:], name: "調整頁面順序")   // 可以復原（v12.9.2）
        let row = model.notebook.rows.remove(at: from)
        model.notebook.rows.insert(row, at: target)
        model.save()
        rebuild()
        updateFocus(force: true)
    }

    /// 概覽裡把一張旁頁拖到別列（v12.17.53，使用者：旁頁沒辦法移去其他頁；以前會把整列搬過去）。
    /// 放在 target 那張上：它換到那張的位置，那張往外推（主頁上＝變成右 1）；target 是 nil＝接在那列最右邊。
    /// 原本那列少一張；主頁不變。
    @discardableResult
    func moveSidePage(pageID: UUID, toRow targetRowID: UUID, beside targetPageID: UUID?) -> Bool {
        guard let from = model.notebook.rows.firstIndex(where: { $0.pages.contains { $0.id == pageID } }),
              let p = model.notebook.rows[from].pages.firstIndex(where: { $0.id == pageID }),
              p != model.notebook.rows[from].mainIndex,
              model.notebook.rows[from].id != targetRowID,
              model.notebook.rows.contains(where: { $0.id == targetRowID }) else { return false }
        flushAll()
        registerStructureUndo(model.notebook, drawings: [:], name: "搬移旁頁")
        let page = model.notebook.rows[from].pages.remove(at: p)
        if p < model.notebook.rows[from].mainIndex { model.notebook.rows[from].mainIndex -= 1 }
        guard let to = model.notebook.rows.firstIndex(where: { $0.id == targetRowID }) else { return false }
        var row = model.notebook.rows[to]
        let main = row.mainIndex
        var at = row.pages.count
        if let targetPageID, let q = row.pages.firstIndex(where: { $0.id == targetPageID }) {
            at = q < main ? q + 1 : (q == main ? main + 1 : q)
        }
        // 左邊的旁頁：放在那張靠主頁那一側（那張往左推）
        if at <= main { row.mainIndex += 1; at = min(at, row.mainIndex - 1) }
        row.pages.insert(page, at: at)
        model.notebook.rows[to] = row
        model.save()
        rebuild()
        updateFocus(force: true)
        return true
    }

    /// 概覽裡把一整列（主頁連同它的旁頁）放到另一頁上：變成那一列的旁頁（v12.20.3，使用者：第二頁放到第一頁要能變成它的旁頁，
    /// 不是要換位置）。左右順序不變；放的位置跟 moveSidePage 一樣：主頁上＝右 1、某張旁頁上＝換到那張的位置、nil＝最右邊
    @discardableResult
    func joinRow(id: UUID, toRow targetRowID: UUID, beside targetPageID: UUID?) -> Bool {
        guard id != targetRowID, let from = model.notebook.rows.firstIndex(where: { $0.id == id }),
              model.notebook.rows.contains(where: { $0.id == targetRowID }) else { return false }
        flushAll()
        let now = model.notebook.rows.indices.contains(focusRow) ? model.notebook.rows[focusRow] : nil
        let seeing = now.flatMap { row in
            rowViews[row.id].flatMap { row.pages.indices.contains($0.currentIndex) ? row.pages[$0.currentIndex].id : nil }
        }
        registerStructureUndo(model.notebook, drawings: [:], name: "變成旁頁")
        let moving = model.notebook.rows.remove(at: from).pages
        guard let to = model.notebook.rows.firstIndex(where: { $0.id == targetRowID }) else { return false }
        var row = model.notebook.rows[to].withValidMain
        let main = row.mainIndex
        var at = row.pages.count
        if let targetPageID, let q = row.pages.firstIndex(where: { $0.id == targetPageID }) { at = q <= main ? q + 1 : q }
        if at <= main { row.mainIndex += moving.count }
        row.pages.insert(contentsOf: moving, at: at)
        model.notebook.rows[to] = row
        model.save()
        rebuild()
        focusRow = min(focusRow, max(model.notebook.rows.count - 1, 0))
        // 本來看著哪一頁，關掉概覽還是看著那一頁（少了一列，不跳回去會變成看著下一頁）
        if let seeing, let r = model.notebook.rows.firstIndex(where: { $0.pages.contains { $0.id == seeing } }),
           let p = model.notebook.rows[r].pages.firstIndex(where: { $0.id == seeing }) {
            jump(toRow: r, page: p)
        }
        updateFocus(force: true)
        publishFocus()
        return true
    }

    /// 概覽裡放手的地方：某一張上、那一列的空白處、兩列中間（第幾列前面）
    enum OverviewSpot: Equatable {
        case page(UUID), blank(row: UUID), gap(Int)
    }

    /// 概覽拖曳放手（v12.20.3）。text 是「列 ID|頁 ID」（拖縮圖）或只有「列 ID」（拖左邊的頁碼：整列，只換順序）。
    /// 回傳要告訴使用者的話；nil＝什麼都沒做
    func overviewDrop(_ text: String, on spot: OverviewSpot) -> String? {
        let parts = text.split(separator: "|").compactMap { UUID(uuidString: String($0)) }
        let rows = model.notebook.rows
        guard let first = parts.first else { return nil }
        let pageID = parts.count > 1 ? parts[1] : nil
        guard let from = rows.firstIndex(where: { row in pageID.map { id in row.pages.contains { $0.id == id } } ?? (row.id == first) }) else { return nil }
        let side = pageID != nil && rows[from].pages.firstIndex(where: { $0.id == pageID }) != rows[from].mainIndex
        let to: Int
        let beside: UUID?
        switch spot {
        case .gap(let k):
            if side, let pageID {
                return movePagesWithin([pageID], insertAt: k) > 0 ? "變成獨立的一頁了" : nil
            }
            let target = k > from ? k - 1 : k
            guard target != from, rows.indices.contains(target) else { return nil }
            moveRow(id: rows[from].id, toIndex: target)
            return "移到第 \(target + 1) 頁了"
        case .page(let id):
            guard let r = rows.firstIndex(where: { $0.pages.contains { $0.id == id } }) else { return nil }
            (to, beside) = (r, id)
        case .blank(let id):
            guard let r = rows.firstIndex(where: { $0.id == id }) else { return nil }
            (to, beside) = (r, nil)
        }
        guard let pageID else {                                  // 拖頁碼：換到那一列的位置
            guard to != from else { return nil }
            moveRow(id: rows[from].id, toIndex: to)
            return "移到第 \(to + 1) 頁了"
        }
        if to == from {                                          // 同一列：兩張交換（放在主頁上的那張變成主頁）
            guard let beside, beside != pageID else { return nil }
            swapPages(rowID: rows[to].id, pageID: pageID, with: beside)
            return "交換位置了"
        }
        let done = side ? moveSidePage(pageID: pageID, toRow: rows[to].id, beside: beside)
                        : joinRow(id: rows[from].id, toRow: rows[to].id, beside: beside)
        guard done, let at = model.notebook.rows.firstIndex(where: { $0.id == rows[to].id }) else { return nil }
        return "變成第 \(at + 1) 頁的旁頁了"
    }

    /// 場景 sidemove：旁頁拖到別列的主頁上、右邊旁頁上、列的空白處；主頁不算旁頁；上一步。
    /// 每一步隔 0.3 秒（同一個事件裡的復原紀錄會併成一步）
    func selfTestSideMove(done: @escaping @MainActor (String) -> Void) {
        func pg() -> NotePage { NotePage(spec: model.notebook.rows[0].pages[0].spec, paper: model.notebook.rows[0].pages[0].paper) }
        model.notebook.rows = [PageRow(pages: [pg(), pg(), pg()], mainIndex: 0),
                               PageRow(pages: [pg(), pg()], mainIndex: 0),
                               PageRow(pages: [pg()], mainIndex: 0),
                               PageRow(pages: [pg()], mainIndex: 0)]
        model.save(); rebuild()
        let r = model.notebook.rows
        let a1 = r[0].pages[1].id, a2 = r[0].pages[2].id, b0 = r[1].pages[0].id, b1 = r[1].pages[1].id
        Task { @MainActor in
            func pause() async { try? await Task.sleep(nanoseconds: 300_000_000) }
            var lines: [String] = []
            var oks: [Bool] = []
            @MainActor func shape() -> String {
                self.model.notebook.rows.map { row in
                    row.pages.enumerated().map { i, pg in
                        let n = pg.id == a1 ? "A1" : pg.id == a2 ? "A2" : pg.id == b0 ? "B" : pg.id == b1 ? "B1" : "x"
                        return i == row.mainIndex ? "[\(n)]" : n
                    }.joined(separator: " ")
                }.joined(separator: " | ")
            }
            await pause()
            // 1. A1 拖到第 2 列的主頁上 → 變成第 2 列的右 1
            self.moveSidePage(pageID: a1, toRow: r[1].id, beside: b0)
            lines.append("1 A1→第2列主頁：" + shape())
            oks.append(self.model.notebook.rows[1].pages.map(\.id) == [b0, a1, b1] && self.model.notebook.rows[0].pages.count == 2)
            await pause()
            // 2. A2 拖到第 2 列的 B1（右 2）上 → 換到那個位置，B1 往外推
            self.moveSidePage(pageID: a2, toRow: r[1].id, beside: b1)
            lines.append("2 A2→第2列 B1：" + shape())
            oks.append(self.model.notebook.rows[1].pages.map(\.id) == [b0, a1, a2, b1] && self.model.notebook.rows[0].pages.count == 1)
            await pause()
            // 3. B1 拖到第 4 列空白處 → 接在最右邊
            self.moveSidePage(pageID: b1, toRow: r[3].id, beside: nil)
            lines.append("3 B1→第4列空白：" + shape())
            oks.append(self.model.notebook.rows[3].pages.last?.id == b1 && self.model.notebook.rows[3].mainIndex == 0)
            // 4. 主頁不是旁頁：不動（整列搬走另外走 moveRow）
            let ok4 = !self.moveSidePage(pageID: b0, toRow: r[2].id, beside: nil)
            lines.append("4 主頁不能當旁頁搬：\(ok4 ? "對" : "錯")")
            oks.append(ok4)
            await pause()
            // 5. 上一步回到 3 之前
            self.history.undo()
            lines.append("5 上一步：" + shape())
            oks.append(self.model.notebook.rows[1].pages.last?.id == b1 && self.model.notebook.rows[3].pages.count == 1)
            await pause()
            // 6.～12. v12.20.3：照概覽放手的判斷，主頁放到別頁上變旁頁
            func pgs(_ n: Int) -> [NotePage] { (0 ..< n).map { _ in pg() } }
            let p = pgs(6)
            let names = Dictionary(uniqueKeysWithValues: zip(p.map(\.id), ["a", "b", "b1", "c0", "c", "d"]))
            let fresh = [PageRow(pages: [p[0]], mainIndex: 0), PageRow(pages: [p[1], p[2]], mainIndex: 0),
                         PageRow(pages: [p[3], p[4]], mainIndex: 1), PageRow(pages: [p[5]], mainIndex: 0)]
            @MainActor func look() -> String {
                self.model.notebook.rows.map { row in
                    row.pages.enumerated().map { $0 == row.mainIndex ? "[\(names[$1.id] ?? "?")]" : (names[$1.id] ?? "?") }.joined(separator: " ")
                }.joined(separator: " | ")
            }
            @MainActor func drag(_ i: Int, _ whole: Bool = false) -> String {
                let row = fresh.first { $0.pages.contains { $0.id == p[i].id } }!
                return whole ? row.id.uuidString : "\(row.id.uuidString)|\(p[i].id.uuidString)"
            }
            let start = "[a] | [b] b1 | c0 [c] | [d]"
            let cases: [(String, String, OverviewSpot, String, Bool)] = [
                ("第 2 頁放到第 1 頁上（旁頁一起）", drag(1), .page(p[0].id), "[a] b b1 | c0 [c] | [d]", true),
                ("第 4 頁放到第 1 頁的空白處", drag(5), .blank(row: fresh[0].id), "[a] d | [b] b1 | c0 [c]", true),
                ("第 1 頁放到左邊的旁頁上", drag(0), .page(p[3].id), "[b] b1 | c0 a [c] | [d]", true),
                ("第 3 頁放到右邊的旁頁上", drag(4), .page(p[2].id), "[a] | [b] c0 c b1 | [d]", true),
                ("第 4 頁放到兩頁中間", drag(5), .gap(1), "[a] | [d] | [b] b1 | c0 [c]", true),
                ("第 1 頁放到最後面", drag(0), .gap(4), "[b] b1 | c0 [c] | [d] | [a]", true),
                ("第 1 頁放回原位", drag(0), .gap(1), start, false),
                ("旁頁放到兩頁中間", drag(2), .gap(1), "[a] | [b1] | [b] | c0 [c] | [d]", true),
                ("拖頁碼放到別頁上：只換順序", drag(5, true), .page(p[0].id), "[d] | [a] | [b] b1 | c0 [c]", true),
                ("同一列：交換", drag(2), .page(p[1].id), "[a] | [b1] b | c0 [c] | [d]", true)]
            for (i, c) in cases.enumerated() {
                self.model.notebook.rows = fresh
                self.model.save(); self.rebuild()
                self.clearHistory()
                await pause()
                self.jump(toRow: 3, page: 0)                     // 看著 d
                let said = self.overviewDrop(c.1, on: c.2)
                let got = look()
                // 畫面上每一頁都掛在自己那一列上
                let hung = self.model.notebook.rows.allSatisfy { row in
                    self.rowViews[row.id] != nil && row.pages.allSatisfy { self.pageViews[$0.id].map { $0.superview === self.rowViews[row.id] } ?? true }
                } && self.rowViews.count == self.model.notebook.rows.count
                let saved = Store.loadNotebook(self.model.meta.id).rows == self.model.notebook.rows
                let rows = self.model.notebook.rows
                let kept = !c.0.contains("放到第 1 頁") && !c.0.contains("旁頁上") || (rows.indices.contains(self.focusRow)
                    && rows[self.focusRow].pages[self.rowViews[rows[self.focusRow].id]?.currentIndex ?? 0].id == p[5].id)
                await pause()
                if c.4 { self.history.undo() }
                let back = look()
                let ok = got == c.3 && (said != nil) == c.4 && hung && saved && kept && back == start
                lines.append("\(i + 6) \(c.0)：\(got)「\(said ?? "沒動")」\(ok ? "對" : "不對（應該 \(c.3)；掛對 \(hung)、存檔 \(saved)、還看著那頁 \(kept)、上一步 \(back)）")")
                oks.append(ok)
                await pause()
            }
            let all = oks.allSatisfy { $0 }
            lines.insert("旁頁搬到別列：" + (all ? "全部通過" : "有錯 \(oks)"), at: 0)
            done(lines.joined(separator: "\n"))
        }
    }

    /// 概覽裡長按拖曳：同一列的兩張頁面交換位置。主頁的「位置」不變，
    /// 所以把旁頁拖到主頁上，那張旁頁就會變成主頁，原本的主頁移到它原來的位置。
    func swapPages(rowID: UUID, pageID: UUID, with otherID: UUID) {
        guard let r = model.notebook.rows.firstIndex(where: { $0.id == rowID }),
              let a = model.notebook.rows[r].pages.firstIndex(where: { $0.id == pageID }),
              let b = model.notebook.rows[r].pages.firstIndex(where: { $0.id == otherID }),
              a != b else { return }
        flushAll()
        registerStructureUndo(model.notebook, drawings: [:], name: "調整頁面順序")   // 可以復原（v12.9.2）
        model.notebook.rows[r].pages.swapAt(a, b)
        model.save()
        rebuild()
        if let rv = rowViews[model.notebook.rows[r].id] {
            let m = model.notebook.rows[r].mainIndex
            rv.currentIndex = m
            rv.contentOffset.x = rv.offsetFor(m, inPage: sharedInPageX)
        }
        publishFocus()
    }

    /// 旁頁和主頁交換位置：這張旁頁變成主頁，原本的主頁移到這張旁頁的位置
    func swapWithMain(row r: Int, page p: Int) {
        guard model.notebook.rows.indices.contains(r) else { return }
        let main = model.notebook.rows[r].mainIndex
        guard model.notebook.rows[r].pages.indices.contains(p), p != main else { return }
        flushAll()
        registerStructureUndo(model.notebook, drawings: [:], name: "換主頁")         // 可以復原（v12.9.2）
        model.notebook.rows[r].pages.swapAt(p, main)
        model.save()
        rebuild()
        if let rv = rowViews[model.notebook.rows[r].id] {
            rv.currentIndex = main
            rv.contentOffset.x = rv.offsetFor(main, inPage: sharedInPageX)
        }
        publishFocus()
    }

    /// 旁頁往左或往右移一格（by = -1 或 +1）；主頁仍然是主頁
    func moveSidePage(row r: Int, page p: Int, by delta: Int) {
        guard model.notebook.rows.indices.contains(r) else { return }
        let q = p + delta
        let pages = model.notebook.rows[r].pages
        guard pages.indices.contains(p), pages.indices.contains(q) else { return }
        model.notebook.rows[r].pages.swapAt(p, q)
        let main = model.notebook.rows[r].mainIndex
        if main == p {
            model.notebook.rows[r].mainIndex = q
        } else if main == q {
            model.notebook.rows[r].mainIndex = p
        }
        model.save()
        rebuild()
        if let rv = rowViews[model.notebook.rows[r].id] {
            let m = model.notebook.rows[r].mainIndex
            rv.currentIndex = m
            rv.contentOffset.x = rv.offsetFor(m, inPage: sharedInPageX)
        }
        publishFocus()
    }

    // MARK: 頁面結構的復原（v12.9）：刪頁、變更範本

    /// 登記一步復原：回到 data（頁面、範本），drawings 裡的頁面筆跡也換回去。復原時再登記一步（所以可以重做）
    private func registerStructureUndo(_ data: NotebookData, drawings: [UUID: PKDrawing], name: String) {
        history.registerUndo(withTarget: self) { view in
            view.restoreStructure(data, drawings: drawings, name: name)
        }
        history.setActionName(name)
    }

    private func restoreStructure(_ data: NotebookData, drawings: [UUID: PKDrawing], name: String) {
        endTextSelection()
        dismissShapeEditor()
        flushAll()
        let now = model.notebook
        var nowDrawings: [UUID: PKDrawing] = [:]
        for id in drawings.keys { nowDrawings[id] = pageViews[id]?.canvas.drawing ?? Store.loadDrawing(id) }
        // 頁面的大小、紙張可能都變了：已經載入的頁面視圖全部重建
        for id in Array(pageViews.keys) { unloadPageView(id) }
        for (id, d) in drawings { Store.saveDrawing(d, pageID: id) }
        model.notebook = data
        model.save()
        rebuild()
        focusRow = min(focusRow, max(model.notebook.rows.count - 1, 0))
        outer.contentOffset.y = clampOuterY(outer.contentOffset.y)
        updateFocus(force: true)
        publishFocus()
        registerStructureUndo(now, drawings: nowDrawings, name: name)
        showMessage("arrow.uturn.backward", name)
    }

    func deleteCurrentPage() {
        let rows = model.notebook.rows
        guard rows.indices.contains(focusRow), let rv = rowViews[rows[focusRow].id] else { return }
        if rv.currentIndex == rows[focusRow].mainIndex {
            deleteRow(focusRow)
        } else {
            deleteSidePage(row: focusRow, page: rv.currentIndex)
        }
    }

    func deleteSidePage(row r: Int, page p: Int) {
        guard model.notebook.rows.indices.contains(r) else { return }
        let row = model.notebook.rows[r]
        guard row.pages.indices.contains(p), p != row.mainIndex else { return }
        autoSnapshot(reason: "刪除頁面前")
        let rv = rowViews[row.id]
        let oldCurrent = rv?.currentIndex ?? row.mainIndex
        flushAll()
        trashIfWorthKeeping([PageRow(pages: [row.pages[p]], mainIndex: 0)])
        let before = model.notebook
        model.notebook.rows[r].pages.remove(at: p)
        if p < row.mainIndex { model.notebook.rows[r].mainIndex -= 1 }
        // v12.9：筆跡檔先不刪，雙指點一下可以復原（以前直接刪掉，只能從歷史版本整本恢復）
        model.save()
        clearHistory()
        registerStructureUndo(before, drawings: [:], name: "刪除頁面")
        rebuild()

        if let rv = rv {
            let newMain = model.notebook.rows[r].mainIndex
            var next = oldCurrent
            if oldCurrent == p {
                next = p < row.mainIndex ? p : p - 1      // 刪的就是正在看的這張：往主頁方向移一張
            } else if oldCurrent > p {
                next = oldCurrent - 1
            }
            rv.currentIndex = min(max(next, 0), rv.pages.count - 1)
            let inPage = rv.currentIndex == newMain ? sharedInPageX : 0
            rv.setContentOffset(CGPoint(x: rv.offsetFor(rv.currentIndex, inPage: inPage), y: 0), animated: true)
        }
        publishFocus()
        refocus()
    }

    /// 刪掉的頁有寫東西（筆跡、文字、圖片）才放進最近刪除；空白頁、沒寫過的課本頁就不放（v12.9.2）
    private func trashIfWorthKeeping(_ rows: [PageRow]) {
        guard !isBoard, !readOnly else { return }
        let worth = rows.contains { row in
            row.pages.contains { page in
                !(page.texts ?? []).isEmpty || !(page.images ?? []).isEmpty || !Store.loadDrawing(page.id).strokes.isEmpty
            }
        }
        if worth { model.trashPages?(rows) }
    }

    func deleteRow(_ r: Int) {
        guard model.notebook.rows.indices.contains(r) else { return }
        autoSnapshot(reason: "刪除頁面前")
        flushAll()
        trashIfWorthKeeping([model.notebook.rows[r]])
        let before = model.notebook
        model.notebook.rows.remove(at: r)
        // v12.9：筆跡檔先不刪，雙指點一下可以復原
        if model.notebook.rows.isEmpty { model.notebook.rows.append(PageRow()) }
        model.save()
        clearHistory()
        registerStructureUndo(before, drawings: [:], name: "刪除頁面")
        rebuild()
        focusRow = min(r, model.notebook.rows.count - 1)
        outer.contentOffset.y = clampOuterY(outer.contentOffset.y)
        updateFocus(force: true)
        refocus()
    }

    /// 清除所有頁面（v12.17.55，使用者：有一本專門寫題目、寫完傳給 Claude 看，寫完要整本清掉）：
    /// 只留一張空白頁（照第一頁的紙張、大小）；大綱、書籤、旗子一起清掉。
    /// 清之前存一份歷史版本「清除所有頁面前」、有內容的頁放進最近刪除；可以按上一步（筆跡檔不刪）
    func clearAllPages() {
        guard !isBoard, !readOnly, model.chapter == nil else { return }
        flushAll()
        // 不用 autoSnapshot：它 2 分鐘內同一個原因只存一次，連清兩次第二次會沒存到
        if !sameAsLatest(addReason: "清除所有頁面前"),
           Store.makeSnapshot(model.wholeNotebook, id: model.meta.id, manual: false, reason: "清除所有頁面前") == nil {
            showMessage("exclamationmark.triangle", "空間不夠，沒辦法先留一份，所以沒有清除")
            return
        }
        trashIfWorthKeeping(model.notebook.rows)
        let before = model.notebook
        let first = model.notebook.rows.first.flatMap { $0.pages.indices.contains($0.mainIndex) ? $0.pages[$0.mainIndex] : nil }
        let blank = first.map { NotePage(spec: $0.pdf == nil ? $0.spec : PageSpec(), paper: $0.paper) } ?? NotePage()
        model.notebook.rows = [PageRow(pages: [blank], mainIndex: 0)]
        model.notebook.outline = nil
        model.notebook.outlineManual = nil
        model.notebook.bookmarks = nil
        model.notebook.pins = nil
        model.notebook.lastPage = nil
        model.placeMarks = []
        model.save()
        clearHistory()
        registerStructureUndo(before, drawings: [:], name: "清除所有頁面")
        rebuild()
        focusRow = 0
        outer.contentOffset.y = clampOuterY(0)
        updateFocus(force: true)
        refreshPlaceFlags()
        refocus()
    }

    /// 場景 inkhit、inkhitboard（v12.17.58，使用者：筆跡寫不出來）：畫面中間（和四個角附近）Pencil 落下時最上面是誰、畫布的狀態、
    /// 假裝寫一筆有沒有進資料。筆記本另外做一次「清除所有頁面」再查
    func selfTestInkHit(label: String) -> String {
        guard let win = window else { return label + "：沒有 window" }
        let pv: NotePageView? = boardPV ?? pageViews.values.min(by: {
            abs($0.convert($0.bounds, to: self).midY - bounds.midY) < abs($1.convert($1.bounds, to: self).midY - bounds.midY)
        })
        guard let pv = pv else { return label + "：沒有頁面" }
        let c = pv.canvas
        var out = [label + String(format: "：readOnly %@、畫布 hidden %@、alpha %.2f、觸控 %@、筆劃手勢 %@、policy %ld、在畫面上 %@",
                                  readOnly ? "是" : "否", c.isHidden ? "是" : "否", c.alpha, c.isUserInteractionEnabled ? "開" : "關",
                                  c.drawingGestureRecognizer.isEnabled ? "開" : "關", c.drawingPolicy.rawValue,
                                  c.window == nil ? "否" : "是")]
        let visible = pv.convert(pv.bounds, to: self).intersection(bounds)
        let pts = [CGPoint(x: visible.midX, y: visible.midY),
                   CGPoint(x: visible.minX + 120, y: visible.minY + 160),
                   CGPoint(x: visible.maxX - 160, y: visible.maxY - 200)]
        for (i, p) in pts.enumerated() {
            let wp = convert(p, to: win)
            let hit = win.hitTest(wp, with: nil)
            var chain: [String] = []
            var v = hit
            var onCanvas = false
            while let x = v, chain.count < 4 {
                if x === c { onCanvas = true }
                chain.append(String(describing: type(of: x)))
                v = x.superview
            }
            var u = hit
            while let x = u { if x === c { onCanvas = true }; u = x.superview }
            out.append("點 \(i + 1)：" + (onCanvas ? "✅ 畫布" : "❌ 被擋：") + (onCanvas ? "" : chain.joined(separator: " < ")))
        }
        // 擋在上面、會收 Pencil 的手勢
        var blockers: [String] = []
        var v: UIView? = c
        while let x = v {
            for g in x.gestureRecognizers ?? [] where g.isEnabled && g !== c.drawingGestureRecognizer {
                let pencil = g.allowedTouchTypes.contains(NSNumber(value: UITouch.TouchType.pencil.rawValue))
                if pencil, g.cancelsTouchesInView, !(g is UIPanGestureRecognizer && (x is UIScrollView)) {
                    blockers.append(String(describing: type(of: g)) + "@" + String(describing: type(of: x)))
                }
            }
            v = x.superview
        }
        out.append("路上會收 Pencil 的手勢：" + (blockers.isEmpty ? "沒有" : blockers.prefix(8).joined(separator: "、")))
        // 假裝寫一筆
        let before = c.drawing.strokes.count
        let stroke = BoardTileCheck.makeStrokes(count: 1, markers: 0, origin: CGPoint(x: 100, y: 140), spread: CGSize(width: 200, height: 100))
        pv.canvasViewDidBeginUsingTool(c)
        var d = c.drawing
        d.strokes.append(contentsOf: stroke)
        c.drawing = d
        pv.canvasViewDidEndUsingTool(c)
        Store.finishPendingSaves()
        out.append("假裝寫一筆：畫布 \(before) → \(c.drawing.strokes.count)、檔案 \(Store.loadDrawing(pv.page.id).strokes.count)")
        return out.joined(separator: "\n")
    }

    /// 場景 clearall：3 列（含旁頁、文字方塊、大綱、書籤）→ 清除 → 只剩一張空白頁、歷史版本多一份 → 上一步回來
    func selfTestClearAll(done: @escaping @MainActor (String) -> Void) {
        let spec = model.notebook.rows[0].pages[0].spec
        let paper = model.notebook.rows[0].pages[0].paper
        func pg(_ text: String) -> NotePage {
            var p = NotePage(spec: spec, paper: paper)
            var box = TextBox(); box.text = text; box.x = 60; box.y = 80; box.fontSize = 24
            p.texts = [box]
            return p
        }
        model.notebook.rows = [PageRow(pages: [pg("第一題"), pg("旁頁")], mainIndex: 0),
                               PageRow(pages: [pg("第二題")], mainIndex: 0),
                               PageRow(pages: [pg("第三題")], mainIndex: 0)]
        model.notebook.bookmarks = [model.notebook.rows[1].pages[0].id]
        model.save(); rebuild()
        model.addOutline(title: "第二題", pageID: model.notebook.rows[1].pages[0].id)
        let snapsBefore = Store.snapshots(model.meta.id).count
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            self.clearAllPages()
            let rows = self.model.notebook.rows
            let blank = rows.count == 1 && rows[0].pages.count == 1 && (rows[0].pages[0].texts ?? []).isEmpty
            let cleared = (self.model.notebook.outline ?? []).isEmpty && (self.model.notebook.bookmarks ?? []).isEmpty
            let snaps = Store.snapshots(self.model.meta.id)
            let snapOK = snaps.count == snapsBefore + 1 && snaps.first?.reason.contains("清除所有頁面前") == true
            var lines = ["清除後：\(rows.count) 列、\(rows.first?.pages.count ?? 0) 張、空白：\(blank ? "是" : "否")（應該 1、1、是）",
                         "大綱、書籤清掉：\(cleared ? "是" : "否")",
                         "歷史版本：\(snapsBefore) → \(snaps.count)，最新的原因「\(snaps.first?.reason ?? "")」"]
            try? await Task.sleep(nanoseconds: 600_000_000)
            self.history.undo()
            let back = self.model.notebook.rows
            let undoOK = back.count == 3 && back[0].pages.count == 2 && back[1].pages[0].texts?.first?.text == "第二題"
            lines.append("上一步：\(back.count) 列、第一列 \(back.first?.pages.count ?? 0) 張、第二頁的字「\(back.count > 1 ? (back[1].pages[0].texts?.first?.text ?? "") : "")」")
            let all = blank && cleared && snapOK && undoOK
            lines.insert("清除所有頁面：" + (all ? "全部通過" : "有錯 \([blank, cleared, snapOK, undoOK])"), at: 0)
            done(lines.joined(separator: "\n"))
        }
    }

    /// 移出頁面（v11.23；v11.24 改成「選哪幾張就搬哪幾張」）。搬到 targetID 那本筆記本的最後面。
    /// 同一列裡：主頁有搬 → 在目的地還是一列，主頁＋一起搬的旁頁；主頁沒搬 → 搬的旁頁各自變成一張主頁。
    /// 原本那列：主頁被搬走、還剩旁頁時，最靠近的旁頁變成新的主頁（右邊優先）。
    /// 搬之前自動存一份歷史版本（「移出頁面前」）。回傳搬了幾頁
    @discardableResult
    /// 複製頁面到另一本（v12.15.6，使用者要求）：跟「移出」一樣的分法（整列、主頁＋旁頁一列、單張旁頁各自一列），
    /// 放到那本的最後面；這一本不動。Store.transferRows 會給新的 ID、複製筆跡、圖片和用到的 PDF 頁
    func copyPages(_ pageIDs: [UUID], to targetID: UUID, at: Int? = nil) -> Int {
        guard targetID != model.meta.id else { return 0 }
        let selected = Set(pageIDs)
        flushAll()
        var outRows: [PageRow] = []
        var count = 0
        for stored in model.notebook.rows {
            let original = stored.withValidMain
            let picked = original.pages.filter { selected.contains($0.id) }
            if picked.isEmpty { continue }
            count += picked.count
            let mainID = original.pages[original.mainIndex].id
            if picked.count == original.pages.count {
                outRows.append(original)
            } else if selected.contains(mainID) {
                var out = PageRow(pages: picked, mainIndex: 0)
                out.mainIndex = picked.firstIndex(where: { $0.id == mainID }) ?? 0
                outRows.append(out)
            } else {
                for page in picked { outRows.append(PageRow(pages: [page], mainIndex: 0)) }
            }
        }
        guard !outRows.isEmpty else { return 0 }
        guard Store.transferRows(outRows, to: targetID, at: at) else {
            showMessage("exclamationmark.triangle", "沒有複製過去：檔案存不進去（iPad 空間不夠？）")
            return 0
        }
        return count
    }

    /// 同一本裡移動頁面（v12.15.10，使用者：400 多頁拖不動）：選好的頁照「移出」的分法拿出來，
    /// 插在原本第 insertAt 列前面（0＝最前面，列數＝最後面）。可以復原
    func movePagesWithin(_ pageIDs: [UUID], insertAt k: Int) -> Int {
        let selected = Set(pageIDs)
        flushAll()
        var out: [PageRow] = []
        var remaining: [(row: PageRow, origin: Int)] = []
        var count = 0
        for (i, original) in model.notebook.rows.enumerated() {
            let moving = original.pages.filter { selected.contains($0.id) }
            guard !moving.isEmpty, original.pages.indices.contains(original.mainIndex) else {
                remaining.append((original, i))
                continue
            }
            count += moving.count
            let mainID = original.pages[original.mainIndex].id
            if moving.count == original.pages.count {
                out.append(original)
                continue
            }
            if selected.contains(mainID) {
                var row = PageRow(pages: moving, mainIndex: 0)
                row.mainIndex = moving.firstIndex(where: { $0.id == mainID }) ?? 0
                out.append(row)
            } else {
                for page in moving { out.append(PageRow(pages: [page], mainIndex: 0)) }
            }
            var row = original
            row.pages = original.pages.filter { !selected.contains($0.id) }
            if let m = row.pages.firstIndex(where: { $0.id == mainID }) {
                row.mainIndex = m
            } else {
                let m = original.mainIndex
                let right = original.pages.indices.first { $0 > m && !selected.contains(original.pages[$0].id) }
                let left = original.pages.indices.last { $0 < m && !selected.contains(original.pages[$0].id) }
                let newMainID = (right ?? left).map { original.pages[$0].id }
                row.mainIndex = newMainID.flatMap { id in row.pages.firstIndex(where: { $0.id == id }) } ?? 0
            }
            remaining.append((row, i))
        }
        guard !out.isEmpty else { return 0 }
        registerStructureUndo(model.notebook, drawings: [:], name: "移動頁面")
        let at = remaining.filter { $0.origin < k }.count
        var rows = remaining.map { $0.row }
        rows.insert(contentsOf: out, at: min(at, rows.count))
        model.notebook.rows = rows
        model.save()
        rebuild()
        updateFocus(force: true)
        publishFocus()
        if let first = out.first, first.pages.indices.contains(first.mainIndex) {
            let id = first.pages[first.mainIndex].id
            DispatchQueue.main.async { [weak self] in self?.reveal(pageID: id, pageRect: CGRect.null) }
        }
        return count
    }

    func movePages(_ pageIDs: [UUID], to targetID: UUID, at: Int? = nil) -> Int {
        guard targetID != model.meta.id else { return 0 }
        let selected = Set(pageIDs)
        flushAll()
        let any = model.notebook.rows.contains { row in row.pages.contains { selected.contains($0.id) } }
        guard any else { return 0 }
        autoSnapshot(reason: "移出頁面前")

        var outRows: [PageRow] = []
        var remaining: [PageRow] = []
        var changedRows: [UUID] = []
        var movedIDs: [UUID] = []
        for stored in model.notebook.rows {
            let original = stored.withValidMain                 // 主頁的位置不對的列以前會整列不見（v12.17.69）
            let moving = original.pages.filter { selected.contains($0.id) }
            if moving.isEmpty {
                remaining.append(original)
                continue
            }
            movedIDs.append(contentsOf: moving.map { $0.id })
            let mainID = original.pages[original.mainIndex].id
            if moving.count == original.pages.count {
                outRows.append(original)                                   // 整列都搬
                continue
            }
            if selected.contains(mainID) {
                // 主頁＋部分旁頁：在目的地維持一列
                var out = PageRow(pages: moving, mainIndex: 0)
                out.mainIndex = moving.firstIndex(where: { $0.id == mainID }) ?? 0
                outRows.append(out)
            } else {
                for page in moving { outRows.append(PageRow(pages: [page], mainIndex: 0)) }
            }
            // 原本那列留下的頁
            var row = original
            row.pages = original.pages.filter { !selected.contains($0.id) }
            if let i = row.pages.firstIndex(where: { $0.id == mainID }) {
                row.mainIndex = i
            } else {
                // 主頁搬走了：右邊最近的旁頁變成主頁，沒有右邊就用左邊最近的
                let m = original.mainIndex
                let right = original.pages.indices.filter { $0 > m && !selected.contains(original.pages[$0].id) }.first
                let left = original.pages.indices.filter { $0 < m && !selected.contains(original.pages[$0].id) }.last
                let pick = right ?? left
                let newMainID = pick.map { original.pages[$0].id }
                row.mainIndex = newMainID.flatMap { id in row.pages.firstIndex(where: { $0.id == id }) } ?? 0
            }
            changedRows.append(row.id)
            remaining.append(row)
        }
        guard Store.transferRows(outRows, to: targetID, at: at) else {
            showMessage("exclamationmark.triangle", "沒有移過去：檔案存不進去（iPad 空間不夠？）。這一本的頁都還在")
            return 0
        }

        if remaining.isEmpty { remaining.append(PageRow()) }
        let movedSet = Set(movedIDs)
        let oldFocus = focusRow
        model.notebook.rows = remaining
        model.notebook.bookmarks?.removeAll { movedSet.contains($0) }
        model.notebook.outline?.removeAll { movedSet.contains($0.pageID) }
        if let last = model.notebook.lastPage, movedSet.contains(last) { model.notebook.lastPage = nil }
        model.save()
        clearHistory()
        rebuild()
        for id in movedIDs { Store.deleteDrawing(id) }        // 歷史版本裡還留著一份
        // 少了頁的那幾列：回到（新的）主頁
        for rowID in changedRows {
            guard let rv = rowViews[rowID], let row = model.notebook.rows.first(where: { $0.id == rowID }) else { continue }
            rv.currentIndex = row.mainIndex
            rv.contentOffset.x = rv.offsetFor(row.mainIndex, inPage: sharedInPageX)
        }
        focusRow = min(oldFocus, model.notebook.rows.count - 1)
        outer.contentOffset.y = clampOuterY(outer.contentOffset.y)
        updateFocus(force: true)
        publishFocus()
        refocus()
        return movedIDs.count
    }

    /// 還沒存的都交出去存。v12.17.69：只排進背景，不等寫完（以前打開清單、離開筆記本都要停在這裡等，
    /// 筆跡多的白板一次好幾秒）。要直接碰檔案的（歷史版本、搬頁、備份…）在 Store 裡自己會先等寫完
    @objc func flushAll() {
        for pv in pageViews.values { pv.flush() }
        if positionRestored, isBoard { saveBoardView() }       // 白板：記住現在的位置和縮放
        Store.backupSettings()                                 // 設定在資料位置留一份備份（v12.4）
        ActivityLog.saveNow()                                  // 修改紀錄（v12.9.5）
        if positionRestored, model.notebook.lastPage != savedLastPage {
            savedLastPage = model.notebook.lastPage
            model.save()                                   // 上次看到的位置
        }
    }

    /// App 要離開前景：存檔排好之後跟系統要時間，在背景寫完（v12.17.69）
    @objc private func leavingForeground() {
        flushAll()
        Store.finishSavesInBackground()
    }

    /// 剛剛讀不出來的筆跡檔讀到了（v12.17.69）：放回畫布，這段時間新寫的接在上面
    @objc private func drawingRecovered(_ note: Notification) {
        guard let id = note.userInfo?["page"] as? UUID, let old = note.userInfo?["drawing"] as? DrawingBox,
              let pv = pageViews[id] else { return }
        pv.replaceSilently(old.drawing.combined(with: pv.canvas.drawing), updateBaseline: true)
        overviewCache = nil
        showMessage("checkmark.circle", "剛剛讀不出來的筆跡，現在讀到了")
    }

    /// 螢光筆放開：有停住過就拉直，然後移到最下面
    func finishMarkerStroke(on pv: NotePageView?, countBefore: Int) {
        guard let pv = pv else { return }
        if trimUnderDrawer(pv, countBefore: countBefore) {
            pendingMarkerLine = nil
            markerGuide.path = nil
            return
        }
        let pending = pendingMarkerLine
        pendingMarkerLine = nil
        markerGuide.path = nil
        guard let line = pending, line.pageID == pv.page.id else {
            sendMarkerToBack(on: pv, countBefore: countBefore)
            return
        }
        let drawing = pv.canvas.drawing
        let all = drawing.strokes
        guard all.count == countBefore + 1, let last = all.last,
              isHighlighter(last) else { return }
        // 停住之後如果又繼續拉，以放開時整筆的頭尾為準
        var a = line.a
        var b = line.b
        let pts = last.path.map { $0.location.applying(last.transform) }
        if let shape = ShapeSnapper.markerLine(for: pts), let a2 = shape.points.first, let b2 = shape.points.last {
            a = a2
            b = b2
        }
        let fixed: PKStroke
        if let uniform = ShapeSnapper.straightenUniform(last, from: a, to: b) {
            fixed = uniform                                     // 整條一樣粗、完全直
        } else if last.ink.inkType != .marker {
            fixed = ShapeSnapper.straightenRebuilt(last, from: a, to: b)   // 無壓感螢光筆：直接重建，粗細本來就固定
        } else if canRebuildPointsFully || PointExtras.supported {
            // 每個點投影到直線上，點本身的所有數值都保留
            fixed = ShapeSnapper.straighten(last, from: a, to: b)
        } else {
            // 開發環境不夠新：不重建筆畫點，只把整筆轉正、拉到兩端對齊（粗細一定一樣，但保留些微彎曲）
            fixed = ShapeSnapper.align(last, from: a, to: b)
        }
        // 放到所有筆跡下面，蓋上螢光筆記號。復原：直接回到畫這筆之前
        pv.replaceSilently(drawing.withStrokes([stampedHighlighter(fixed)] + all.dropLast()), updateBaseline: true, inkSame: true)
        if snapOn(.markerEditor) { showSelection(on: pv, indices: [0], allowLine: true) }
    }

    /// 螢光筆畫完：把它移到這一頁所有筆跡的最下面，才不會蓋住字（GoodNotes 使用者一直想要的做法）
    func sendMarkerToBack(on pv: NotePageView?, countBefore: Int) {
        guard let pv = pv, shapeEditor?.pageView !== pv else { return }
        let drawing = pv.canvas.drawing
        let all = drawing.strokes
        guard all.count == countBefore + 1, let last = all.last, isHighlighter(last) else { return }
        // 蓋上螢光筆記號（重開也認得出來）。只是換順序：不另外登記，復原時直接回到畫這筆之前
        pv.replaceSilently(drawing.withStrokes([stampedHighlighter(last)] + all.dropLast()), updateBaseline: true, inkSame: true)
    }

    // MARK: 截圖（左上角剪刀）

    private(set) var cropMode = false
    private let cropPan = UIPanGestureRecognizer()
    private let cropUnder = CAShapeLayer()          // 白色底線：深色頁面上也看得到
    private let cropLayer = CAShapeLayer()          // 黑色虛線
    private let cropHandles = CAShapeLayer()        // 四個角的圓點
    private var cropRectView: CGRect?               // 目前的框（筆記本畫面座標）
    private var cropResult: (pageID: UUID, rect: CGRect)?      // 框到的範圍（頁面座標）
    private let cropBar = UIView()

    private enum CropDrag {
        case new(CGPoint)                // 拉一個新的框（起點）
        case move(CGRect, CGPoint)       // 拖中間移動（原本的框、起點）
        case corner(CGPoint)             // 拖角改大小（對角固定）
    }
    private var cropDrag: CropDrag?

    private func setUpCrop() {
        cropPan.addTarget(self, action: #selector(handleCrop(_:)))
        cropPan.isEnabled = false
        cropPan.maximumNumberOfTouches = 1
        cropPan.delegate = self
        addGestureRecognizer(cropPan)
        cropUnder.fillColor = nil
        cropUnder.strokeColor = UIColor(white: 1, alpha: 0.85).cgColor
        cropUnder.lineWidth = 4
        layer.addSublayer(cropUnder)
        cropLayer.fillColor = nil
        cropLayer.strokeColor = UIColor.black.cgColor
        cropLayer.lineWidth = 2
        cropLayer.lineDashPattern = [8, 6]
        layer.addSublayer(cropLayer)
        cropHandles.fillColor = UIColor.white.cgColor
        cropHandles.strokeColor = UIColor.black.cgColor
        cropHandles.lineWidth = 2
        layer.addSublayer(cropHandles)

        cropBar.backgroundColor = UIColor(white: 0.16, alpha: 0.96)
        cropBar.layer.cornerRadius = 16
        let items: [(String, String, () -> Void)] = [
            ("arrow.left.square", "往左新建旁頁", { [weak self] in self?.cropToSidePage(left: true) }),
            ("arrow.right.square", "往右新建旁頁", { [weak self] in self?.cropToSidePage(left: false) }),
            ("doc.on.doc", "拷貝圖片", { [weak self] in self?.cropCopy() })
        ] + (model.pasteToBoard == nil ? [] : [
            // 開在白板浮動視窗裡的（v12.15.0，照 GUGA）：直接貼到外面的白板上
            ("square.and.arrow.down.on.square", "貼到白板", { [weak self] in self?.cropToBoard() })
        ])
        let w: CGFloat = 132
        for (i, item) in items.enumerated() {
            var config = UIButton.Configuration.plain()
            config.image = UIImage(systemName: item.0)
            config.title = item.1
            config.imagePlacement = .top
            config.imagePadding = 6
            config.baseForegroundColor = .white
            config.titleLineBreakMode = .byClipping
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = UIFont.systemFont(ofSize: 14, weight: .medium)
                return outgoing
            }
            let action = item.2
            let b = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
            b.frame = CGRect(x: CGFloat(i) * w, y: 0, width: w, height: 72)
            cropBar.addSubview(b)
        }
        cropBar.frame = CGRect(x: 0, y: 0, width: CGFloat(items.count) * w, height: 72)
    }

    /// 剪刀：開關截圖模式。開著時不能寫字；一指拉框、兩指捲動和縮放。
    /// 截完一張不會離開（可以連續截好幾題），再按一次剪刀才離開（v11.17）
    func setCropMode(_ on: Bool) {
        cropMode = on
        model.cropActive = on
        cropPan.isEnabled = on
        selectPress.isEnabled = !on                       // 剪刀開著：長按不跳一圈按鈕（v12.15.1）
        clearCropRect()
        if on {
            endTextSelection()
            dismissShapeEditor()
            hidePasteButton()
            showMessage("scissors", "拉框截圖，兩指捲動；再按剪刀離開")
        }
        outer.isScrollEnabled = true
        for rv in rowViews.values { rv.isScrollEnabled = true }
        applyScrollTouches()
        tapePan.isEnabled = tapeMode && !on
        tapeTap.isEnabled = tapeMode && !on
        applyCanvasDrawingAllowed()
    }

    /// 拿掉目前的框和選單（還在截圖模式裡）
    private func clearCropRect() {
        cropDrag = nil
        cropResult = nil
        cropRectView = nil
        drawCrop(nil)
        cropBar.removeFromSuperview()
    }

    /// 截圖中一指留給拉框，捲動要兩指；平常一指就能捲動
    private func applyScrollTouches() {
        let n = cropMode ? 2 : 1
        if outer.panGestureRecognizer.minimumNumberOfTouches != n { outer.panGestureRecognizer.minimumNumberOfTouches = n }
        for rv in rowViews.values where rv.panGestureRecognizer.minimumNumberOfTouches != n {
            rv.panGestureRecognizer.minimumNumberOfTouches = n
        }
    }

    private func drawCrop(_ rect: CGRect?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let r = rect else {
            cropUnder.path = nil
            cropLayer.path = nil
            cropHandles.path = nil
            return
        }
        let frame = UIBezierPath(rect: r).cgPath
        cropUnder.path = frame
        cropLayer.path = frame
        let dots = UIBezierPath()
        for c in cropCorners(r) {
            dots.append(UIBezierPath(ovalIn: CGRect(x: c.x - 8, y: c.y - 8, width: 16, height: 16)))
        }
        cropHandles.path = dots.cgPath
    }

    private func cropCorners(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
         CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
    }

    private func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    @objc private func handleCrop(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            let t = g.translation(in: self)
            let start = CGPoint(x: p.x - t.x, y: p.y - t.y)
            cropBar.removeFromSuperview()
            if let r = cropRectView {
                let corners = cropCorners(r)
                if let i = corners.firstIndex(where: { hypot($0.x - start.x, $0.y - start.y) < 30 }) {
                    cropDrag = .corner(corners[(i + 2) % 4])          // 拖角：對角固定
                } else if r.insetBy(dx: -6, dy: -6).contains(start) {
                    cropDrag = .move(r, start)                        // 拖中間：移動
                } else {
                    cropDrag = .new(start)
                }
            } else {
                cropDrag = .new(start)
            }
            updateCrop(to: p)
        case .changed:
            updateCrop(to: p)
        case .ended, .cancelled:
            updateCrop(to: p)
            finishCrop()
        default:
            break
        }
    }

    private func updateCrop(to p: CGPoint) {
        guard let drag = cropDrag else { return }
        let r: CGRect
        switch drag {
        case .new(let start):
            r = rect(from: start, to: p)
        case .move(let original, let start):
            r = original.offsetBy(dx: p.x - start.x, dy: p.y - start.y)
        case .corner(let fixed):
            r = rect(from: fixed, to: p)
        }
        cropRectView = r
        drawCrop(r)
    }

    /// 放開：框限制在那一頁裡面，跳出選單
    private func finishCrop() {
        cropDrag = nil
        guard let r0 = cropRectView else { return }
        var best: NotePageView?
        var bestArea: CGFloat = 0
        for pv in pageViews.values {
            let overlap = pv.convert(pv.bounds, to: self).intersection(r0)
            if overlap.isNull { continue }
            let area = overlap.width * overlap.height
            if area > bestArea {
                best = pv
                bestArea = area
            }
        }
        guard let pv = best else {
            cropRectView = nil
            drawCrop(nil)
            return
        }
        let r = r0.intersection(pv.convert(pv.bounds, to: self))
        guard r.width > 20, r.height > 20 else {
            cropRectView = nil
            cropResult = nil
            drawCrop(nil)
            return
        }
        cropRectView = r
        drawCrop(r)
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let local = pv.convert(r, from: self)
        cropResult = (pv.page.id, CGRect(x: local.minX / s, y: local.minY / s, width: local.width / s, height: local.height / s))
        // 選單放在框的下面，放不下就放上面
        let size = cropBar.bounds.size
        var y = r.maxY + 16
        if y + size.height > bounds.height - 12 { y = max(12, r.minY - 16 - size.height) }
        let x = min(max(r.midX - size.width / 2, 12), max(12, bounds.width - size.width - 12))
        cropBar.frame.origin = CGPoint(x: x, y: y)
        if cropBar.superview == nil { addSubview(cropBar) }
        bringSubviewToFront(cropBar)
    }

    /// 截下來的圖（頁面內容、筆跡、文字、圖片都在）
    private func croppedImage() -> (image: UIImage, page: NotePage, rect: CGRect)? {
        guard let r = cropResult, let page = model.page(r.pageID), r.rect.width > 1, r.rect.height > 1 else { return nil }
        flushAll()                                              // 先把筆跡存檔
        return (PageRenderer.renderCrop(page, crop: r.rect), page, r.rect)
    }

    private func cropCopy() {
        guard let result = croppedImage() else { return }
        Self.imageClipboard = result.image
        Self.clipboard = []
        Self.clearMixedClipboard()
        Self.textClipboard = nil
        UIPasteboard.general.image = result.image
        Self.ownPasteboardChange = UIPasteboard.general.changeCount
        model.canPaste = true
        clearCropRect()                                         // 留在截圖模式，可以接著截下一張
        showMessage("doc.on.doc", "已拷貝")
    }

    /// 浮動視窗裡：框到的範圍貼到外面的白板上（記住從哪裡剪的）
    private func cropToBoard() {
        guard let result = croppedImage(), let paste = model.pasteToBoard else { return }
        let imageID = paste(result.image, model.meta.id, result.page.id, result.rect)
        // 這一頁記下剪去的範圍（v12.15.1，照 GUGA）：頁面上一個灰色虛線框，書籤面板「剪去白板的」也列出來
        let pageID = result.page.id
        let clips = model.clips(of: pageID) + [PageClip(rect: result.rect, imageID: imageID)]
        model.setClips(clips, pageID: pageID)
        pageViews[pageID]?.syncClips(clips)
        clearCropRect()                                         // 留在截圖模式，可以接著剪下一塊
    }

    /// 拿掉頁面上剪去白板的虛線框（書籤面板長按）
    func removeClipMark(_ id: UUID, pageID: UUID) {
        let clips = model.clips(of: pageID).filter { $0.id != id }
        model.setClips(clips, pageID: pageID)
        pageViews[pageID]?.syncClips(clips)
    }

    /// 在截圖那一頁旁邊新建一頁，把截圖貼在左上角（大小跟原本一樣）
    private func cropToSidePage(left: Bool) {
        if isBoard {
            showMessage("scissors", "白板沒有旁頁：截圖請用「拷貝」，再長按空白處貼上")
            return
        }
        // v12.10：沒有課本 PDF 的頁（格線紙上的筆記）不貼圖片，直接把框裡的筆跡、文字方塊、圖片搬一份過去
        if let r = cropResult, let page = model.page(r.pageID), page.pdf == nil, r.rect.width > 1, r.rect.height > 1,
           let loc = model.location(of: page.id) {
            cropInkToSidePage(source: page, rect: r.rect, row: model.notebook.rows[loc.row], left: left)
            return
        }
        guard let result = croppedImage(), let loc = model.location(of: result.page.id) else { return }
        let row = model.notebook.rows[loc.row]
        let main = row.pages[row.mainIndex]
        let source = result.page
        let newPage = NotePage(spec: source.spec, paper: source.pdf == nil ? source.paper : main.paper)
        clearCropRect()
        // 加在最外側（已經有右 1 就變右 2）；還在截圖模式，所以畫面留在原本這一頁，可以接著截下一題
        guard let newID = insertSidePage(rowID: row.id, at: left ? 0 : row.pages.count, page: newPage, jump: false),
              let file = Store.saveImage(result.image, pageID: newID) else { return }
        showMessage(left ? "arrow.left.square" : "arrow.right.square", left ? "已貼到最左邊的新旁頁" : "已貼到最右邊的新旁頁")
        let margin = 24 * pageScaleFactor(newPage.spec)
        var w = result.rect.width
        var h = result.rect.height
        let maxW = newPage.spec.width - margin * 2
        if w > maxW {
            h *= maxW / w
            w = maxW
        }
        var box = ImageBox(file: file)
        box.x = margin
        box.y = margin
        box.width = w
        box.height = h
        model.setImages([box], pageID: newID)
        pageViews[newID]?.syncImages([box])
    }

    /// 剪刀框到的是筆記（v12.10）：新旁頁用同一種紙，把框裡的筆跡、文字方塊、圖片複製過去。
    /// 往左上角靠，但只移動「整數格」，所以新頁上的字跟格線的相對位置和原本一樣（貼圖片的話格線會對不上）
    private func cropInkToSidePage(source: NotePage, rect: CGRect, row: PageRow, left: Bool) {
        flushAll()
        let drawing = pageViews[source.id]?.canvas.drawing ?? Store.loadDrawing(source.id)
        let picked = drawing.strokes.filter { rect.contains(CGPoint(x: $0.renderBounds.midX, y: $0.renderBounds.midY)) }
        let texts = (source.texts ?? []).filter { rect.contains(CGPoint(x: $0.x, y: $0.y)) }
        // v12.17.51（使用者：剪題目貼到旁頁變成整張照片）：以前圖片中心在框裡就整張搬過去。
        // 現在框只蓋到圖的一部分 → 只剪框裡那一塊（新的一張圖）；整張都在框裡才整張搬；旋轉過的、卡片照舊看中心
        let images = (source.images ?? []).filter { box in
            let frame = CGRect(x: box.x, y: box.y, width: box.width, height: box.height)
            if box.rotation != 0 || box.link != nil || box.isMini || box.url != nil {
                return rect.contains(CGPoint(x: frame.midX, y: frame.midY))
            }
            let inter = frame.intersection(rect)
            return !inter.isNull && inter.width > 2 && inter.height > 2
        }
        guard !picked.isEmpty || !texts.isEmpty || !images.isEmpty else {
            showMessage("scissors", "框裡沒有筆跡")
            return
        }
        let newPage = NotePage(spec: source.spec, paper: source.paper)
        clearCropRect()
        guard let newID = insertSidePage(rowID: row.id, at: left ? 0 : row.pages.count, page: newPage, jump: false) else { return }
        let unitX = PaperRenderer.gridUnit
        let unitY = source.paperStyle.pattern == 4 ? PaperRenderer.wideLine : PaperRenderer.gridUnit
        let dx = -floor(max(0, rect.minX - unitX) / unitX) * unitX
        let dy = -floor(max(0, rect.minY - unitY) / unitY) * unitY
        let move = CGAffineTransform(translationX: dx, y: dy)
        let from = pageViews[source.id]
        let ties = Self.ties(picked, texts: texts.map { ($0, from?.linkEndRect($0.id) ?? Self.clipTextRect($0)) }, images: images)
        let moved = PKDrawing(strokes: picked.map {
            $0.moved(by: move)
        })
        Store.saveDrawing(moved, pageID: newID)
        pageViews[newID]?.replaceSilently(moved, updateBaseline: true)
        if !texts.isEmpty {
            var copies = texts
            for i in copies.indices {
                copies[i].tie = ties[copies[i].id]
                copies[i].id = UUID()
                copies[i].x += dx
                copies[i].y += dy
            }
            model.setTexts(copies, pageID: newID)
            pageViews[newID]?.syncTexts(copies)
        }
        if !images.isEmpty {
            var copies: [ImageBox] = []
            for box in images {
                guard let image = Store.loadImage(box.file, pageID: source.id) else { continue }
                let frame = CGRect(x: box.x, y: box.y, width: box.width, height: box.height)
                let inter = frame.intersection(rect)
                let partial = box.rotation == 0 && box.link == nil && !box.isMini && box.url == nil
                    && !rect.insetBy(dx: -1, dy: -1).contains(frame)
                var copy = box
                if partial {
                    let frac = CGRect(x: (inter.minX - frame.minX) / frame.width, y: (inter.minY - frame.minY) / frame.height,
                                      width: inter.width / frame.width, height: inter.height / frame.height)
                    guard let piece = Self.cropImage(image, fraction: frac, photo: box.file.hasSuffix(".jpg")),
                          let file = Store.saveImage(piece, pageID: newID) else { continue }
                    copy.file = file
                    copy.x = inter.minX
                    copy.y = inter.minY
                    copy.width = inter.width
                    copy.height = inter.height
                    copy.groupID = nil
                    copy.sourceNotebook = nil
                    copy.sourcePage = nil
                    copy.sourceRect = nil
                } else {
                    guard let file = Store.saveImage(image, pageID: newID) else { continue }
                    copy.file = file
                }
                copy.tie = ties[box.id]
                copy.id = UUID()
                copy.x += dx
                copy.y += dy
                copies.append(copy)
            }
            model.setImages(copies, pageID: newID)
            pageViews[newID]?.syncImages(copies)
        }
        showMessage(left ? "arrow.left.square" : "arrow.right.square", left ? "筆跡已貼到最左邊的新旁頁" : "筆跡已貼到最右邊的新旁頁")
    }

    /// 剪出圖的一部分（fraction：0～1，照圖的方向；v12.17.51）
    static func cropImage(_ image: UIImage, fraction f: CGRect, photo: Bool = false) -> UIImage? {
        let size = image.size
        let out = CGSize(width: max(1, (f.width * size.width).rounded()), height: max(1, (f.height * size.height).rounded()))
        guard out.width >= 1, out.height >= 1 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = photo                                  // 照片（jpg）裁剪後還是照片（v12.17.69）
        return UIGraphicsImageRenderer(size: out, format: format).image { _ in
            image.draw(in: CGRect(x: -f.minX * size.width, y: -f.minY * size.height, width: size.width, height: size.height))
        }
    }

    /// 新增旁頁：插在某一張（index）的左邊或右邊（在右 1 往左新增，新頁插在主頁和右 1 中間）
    @discardableResult
    func insertSidePage(rowID: UUID, nextTo index: Int, left: Bool, page: NotePage) -> UUID? {
        insertSidePage(rowID: rowID, at: left ? index : index + 1, page: page)
    }

    /// 在這一列的第 position 張插入一頁，跳過去；可以復原（復原會回到原本看的那一張）
    /// jump = false：新增後畫面留在原本那一張（截圖模式連續截圖用）
    @discardableResult
    func insertSidePage(rowID: UUID, at position: Int, page: NotePage, jump: Bool = true) -> UUID? {
        if isBoard { return nil }                              // 白板只有一張頁面（v12.8：所有新增旁頁的路都擋在這裡）
        guard let r = model.notebook.rows.firstIndex(where: { $0.id == rowID }),
              let rv = rowViews[rowID] else { return nil }
        let oldIndex = rv.currentIndex
        let oldInPage = rv.ranges.indices.contains(oldIndex) ? rv.contentOffset.x - rv.ranges[oldIndex].lo : 0
        let count = model.notebook.rows[r].pages.count
        let pos = min(max(position, 0), count)
        model.notebook.rows[r].pages.insert(page, at: pos)
        if pos <= model.notebook.rows[r].mainIndex { model.notebook.rows[r].mainIndex += 1 }
        model.save()
        rebuild()
        // 畫面先停在原本那張，再滑到新的那張
        let shown = oldIndex >= pos ? oldIndex + 1 : oldIndex
        if !jump {
            rv.currentIndex = shown
            rv.contentOffset.x = rv.offsetFor(shown, inPage: oldInPage)
            publishFocus()
            let newID = page.id
            history.registerUndo(withTarget: self) { notebook in
                notebook.undoInsertSidePage(rowID: rowID, pageID: newID, returnIndex: oldIndex)
            }
            return newID
        }
        rv.contentOffset.x = rv.offsetFor(shown, inPage: 0)
        rv.currentIndex = pos
        if r != focusRow { scrollToRow(r, animated: false) }
        rv.setContentOffset(CGPoint(x: rv.offsetFor(pos, inPage: 0), y: 0), animated: true)
        publishFocus()
        refocus()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.jump(toRow: r, page: pos)                       // 保險：一定停在新的那張
        }
        let pageID = page.id
        history.registerUndo(withTarget: self) { notebook in
            notebook.undoInsertSidePage(rowID: rowID, pageID: pageID, returnIndex: oldIndex)
        }
        return pageID
    }

    /// 「⋯ → 往左／往右新增旁頁」：以目前這一頁為準
    func addSidePageNextToCurrent(left: Bool) {
        let rows = model.notebook.rows
        guard rows.indices.contains(focusRow), let rv = rowViews[rows[focusRow].id] else { return }
        let row = rows[focusRow]
        let main = row.pages[row.mainIndex]
        let page = NotePage(spec: main.spec, paper: main.paper)
        insertSidePage(rowID: row.id, nextTo: rv.currentIndex, left: left, page: page)
    }

    // MARK: 割刀（v12.17.12，使用者：要用筆直接劃開文字方塊的感覺；v12.17.78：要精準一點）
    // 筆盒選割刀 → Pencil 劃過文字方塊：上半留在原本這塊、下半變新的方塊放在正下方。
    // 切在畫面上離筆劃最近的兩行之間（自動折的行也可以；不切表格、數學式、程式碼中間），劃的時候就用紅色實線顯示會切在哪裡，
    // 放手切的就是那一條。一筆劃過好幾塊就每塊都切；割刀本身不留筆跡；一步復原

    private(set) var cutterMode = false
    private let cutterPan = UIPanGestureRecognizer()
    private let cutterPreview = CAShapeLayer()                 // 筆劃（淡的虛線）
    private let cutterMark = CAShapeLayer()                    // 真的會切的地方
    private var cutterPoints: [CGPoint] = []
    private var cutterSpots: [UUID: [TextSplit.Spot]] = [:]    // 這一筆碰到的方塊可以切的縫（y：方塊裡的高度）
    private var cutterWaiting = Set<UUID>()                    // 還在量的

    func setCutterMode(_ on: Bool) {
        if cutterPan.view == nil {
            cutterPan.addTarget(self, action: #selector(handleCutterPan(_:)))
            cutterPan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
            cutterPan.delegate = self
            cutterPan.isEnabled = false                        // v12.17.13：以前一開始就是開著的，選套索也會變割刀
            addGestureRecognizer(cutterPan)
            cutterPreview.strokeColor = UIColor.systemRed.withAlphaComponent(0.45).cgColor
            cutterPreview.fillColor = nil
            cutterPreview.lineWidth = 1.5
            cutterPreview.lineDashPattern = [5, 5]
            layer.addSublayer(cutterPreview)
            cutterMark.strokeColor = UIColor.systemRed.cgColor
            cutterMark.fillColor = nil
            cutterMark.lineWidth = 2.5
            cutterMark.lineCap = .round
            layer.addSublayer(cutterMark)
        }
        guard on != cutterMode else { return }
        cutterMode = on
        cutterPan.isEnabled = on
        drawCutter(nil)
        if on {
            dismissShapeEditor()
            endTextSelection()
            showMessage("scissors", "割刀：用 Pencil 橫著劃過文字方塊，紅色實線是會切開的地方")
        }
        applyCanvasDrawingAllowed()
    }

    @objc private func handleCutterPan(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            let t = g.translation(in: self)
            cutterSpots = [:]
            cutterPoints = [CGPoint(x: p.x - t.x, y: p.y - t.y), p]
        case .changed:
            cutterPoints.append(p)
        case .ended:
            cutterPoints.append(p)
            let pts = cutterPoints
            cutterPoints = []
            drawCutter(nil)
            cutWithStroke(pts)
            return
        default:
            cutterPoints = []
            drawCutter(nil)
            return
        }
        drawCutter(cutterPoints)
    }

    /// 筆劃和「會切在哪裡」的線
    private func drawCutter(_ pts: [CGPoint]?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let pts = pts, let first = pts.first else {
            cutterPreview.path = nil
            cutterMark.path = nil
            return
        }
        let path = UIBezierPath()
        path.move(to: first)
        for q in pts.dropFirst() { path.addLine(to: q) }
        cutterPreview.path = path.cgPath
        let marks = UIBezierPath()
        for t in cutTargets(pts) {
            loadSpots(t.view)
            guard let spot = bestSpot(t) else { continue }
            let r = t.view.frameRect
            marks.move(to: t.view.convert(CGPoint(x: r.minX, y: spot.y), to: self))
            marks.addLine(to: t.view.convert(CGPoint(x: r.maxX, y: spot.y), to: self))
        }
        cutterMark.path = marks.cgPath
        if cutterPreview.superlayer != nil {                    // 放到最上面
            layer.addSublayer(cutterPreview)
            layer.addSublayer(cutterMark)
        }
    }

    /// 這一筆劃過哪些方塊、在方塊裡多高的地方
    private func cutTargets(_ raw: [CGPoint]) -> [(view: TextBoxView, pageID: UUID, y: CGFloat)] {
        guard !readOnly, raw.count >= 2 else { return [] }
        // 劃得快時點很稀：每 4 點補一個，才不會整個跳過方塊
        var pts: [CGPoint] = [raw[0]]
        for q in raw.dropFirst() {
            let p0 = pts[pts.count - 1]
            let n = Int(hypot(q.x - p0.x, q.y - p0.y) / 4)
            if n > 1 { for k in 1 ..< n { let t = CGFloat(k) / CGFloat(n); pts.append(CGPoint(x: p0.x + (q.x - p0.x) * t, y: p0.y + (q.y - p0.y) * t)) } }
            pts.append(q)
        }
        let xs = pts.map(\.x), ys = pts.map(\.y)
        let around = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!).insetBy(dx: -1, dy: -1)
        var out: [(view: TextBoxView, pageID: UUID, y: CGFloat)] = []
        for pv in pageViews.values {
            let near = pv.convert(around, from: self)
            for tv in pv.textViews.values where !tv.isHidden && tv.frame.intersects(near) && !tv.box.isMarkdownPage && tv.box.url == nil
                && tv.box.jump == nil && !tv.box.isFolded {
                let rect = tv.convert(tv.bounds, to: self)
                let inside = pts.filter { rect.contains($0) }
                guard inside.count >= 2 else { continue }
                let xs = inside.map { $0.x }
                // 要「劃過」：橫向至少走過方塊寬度的三成（或 60 點）
                guard (xs.max()! - xs.min()!) >= min(rect.width * 0.3, 60) else { continue }
                let y = inside.map { $0.y }.sorted()[inside.count / 2]     // 中間值：頭尾鉤一下也不會偏掉
                out.append((tv, pv.page.id, tv.convert(CGPoint(x: 0, y: y), from: self).y))
            }
        }
        return out
    }

    private func bestSpot(_ t: (view: TextBoxView, pageID: UUID, y: CGFloat)) -> TextSplit.Spot? {
        guard let spots = cutterSpots[t.view.box.id] else { return nil }
        let s = t.view.bounds.width / max(t.view.linkRect.width, 1)
        return TextSplit.nearest(spots, y: t.y, row: t.view.box.fontSize * 1.5 * s)
    }

    /// 量這個方塊可以切的縫。一般的字馬上有；排成圖的（Markdown、數學式）請排版網頁量，好了再把線補畫上去
    private func loadSpots(_ tv: TextBoxView) {
        let id = tv.box.id
        guard cutterSpots[id] == nil, !cutterWaiting.contains(id) else { return }
        let text = tv.box.text, md = tv.box.isMarkdown
        func spots(_ gaps: [(y: CGFloat, end: Int, next: Int)], _ place: (CGFloat) -> CGFloat) -> [TextSplit.Spot] {
            gaps.compactMap { g in
                TextSplit.cut(text, end: g.end, next: g.next, markdown: md).map { TextSplit.Spot(y: place(g.y), cut: $0) }
            }
        }
        guard let rf = tv.renderedFrame, let page = model.page(tv.pageID) else {
            cutterSpots[id] = spots(tv.plainGaps()) { $0 }
            return
        }
        cutterWaiting.insert(id)
        let request = MathRenderer.request(for: tv.box, pageWidth: textWrapWidth(page.spec))
        Task { @MainActor [weak self] in
            let rows = await MathRenderer.shared.measureRows(request)
            guard let self = self else { return }
            self.cutterWaiting.remove(id)
            self.cutterSpots[id] = rows.map { r in spots(r.gaps) { rf.minY + $0 / max(r.height, 1) * rf.height } } ?? []
            if !self.cutterPoints.isEmpty { self.drawCutter(self.cutterPoints) }
        }
    }

    private func cutWithStroke(_ raw: [CGPoint]) {
        let targets = cutTargets(raw)
        for t in targets { loadSpots(t.view) }
        func finish() {
            var cuts: [(UUID, UUID, [String])] = []
            for t in targets {
                guard let spot = bestSpot(t) else { continue }
                let parts = TextSplit.apply(spot.cut, to: t.view.box.text, markdown: t.view.box.isMarkdown)
                if parts.count >= 2 { cuts.append((t.view.box.id, t.pageID, parts)) }
            }
            cutterSpots = [:]
            guard !cuts.isEmpty else {
                showMessage("scissors", "沒有切到：要橫著劃過方塊，而且那裡要有行與行之間可以切（字太小時先放大）")
                return
            }
            endTextSelection()
            applyCuts(cuts)
        }
        if !targets.contains(where: { cutterWaiting.contains($0.view.box.id) }) {
            finish()
            return
        }
        Task { @MainActor [weak self] in                       // 劃得很快，還沒量好就放手了
            for _ in 0 ..< 120 {
                guard let self = self else { return }
                if !targets.contains(where: { self.cutterWaiting.contains($0.view.box.id) }) { break }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            guard self?.window != nil else { return }
            finish()
        }
    }

    private func applyCuts(_ cuts: [(UUID, UUID, [String])]) {
        history.beginUndoGrouping()                            // 一筆切好幾塊＝一步復原
        for c in cuts { splitBox(c.0, pageID: c.1, into: c.2, link: false) }
        history.endUndoGrouping()
        showMessage("scissors", cuts.count == 1 ? "切開了" : "切開 \(cuts.count) 個方塊")
    }

    /// 場景 cutrow（v12.17.78）：割刀準不準。很長的回覆從上到下劃很多刀，上半單獨排出來的高度要剛好停在劃的地方
    func selfTestCutRows() async -> [String] {
        func ok(_ b: Bool) -> String { b ? "對" : "不對" }
        guard let pv = boardPV else { return ["白板沒有打開：不對"] }
        let page = pv.page
        var out: [String] = []
        var parts = ["## 割刀測試的長回覆"]
        for i in 1 ... 24 {
            parts.append("### 第 \(i) 節")
            parts.append("這一段自動折成好幾行：" + String(repeating: "算符是厄米的，本徵值就是實數，", count: 6) + "中間有**粗體的字也會折到下一行去**，還有 $a_{\(i)}^2$。")
            parts.append(i % 3 == 0 ? "| 名稱 | 值 |\n| --- | --- |\n| 甲 | \(i) |\n| 乙 | $x^\(i)$ |" : i % 3 == 1 ? "- 第一項\n- 第二項比較長：" + String(repeating: "期望值不隨時間改變，", count: 6) + "\n- 第三項" : "$$\\int_0^{\(i)}x\\,dx=\\frac{\(i)^2}{2}$$")
        }
        pasteNewText(parts.joined(separator: "\n\n"), at: CGPoint(x: 40, y: 420))
        guard let id = activeText?.box.id else { return ["沒有貼上：不對"] }
        for _ in 0 ..< 60 where pv.textViews[id]?.renderedFrame == nil { try? await Task.sleep(for: .seconds(0.5)) }
        endTextSelection()
        guard let tv = pv.textViews[id], let rf = tv.renderedFrame else { return ["沒排好：不對"] }
        let t0 = CACurrentMediaTime()
        loadSpots(tv)
        for _ in 0 ..< 200 where cutterWaiting.contains(id) { try? await Task.sleep(for: .seconds(0.05)) }
        let took = CACurrentMediaTime() - t0
        let spots = cutterSpots[id] ?? []
        let s = tv.bounds.width / max(tv.linkRect.width, 1)
        let k = rf.height / max(tv.fullHeight - 2 * TextBoxView.insetY, 1)            // 畫面的點／方塊的點
        let row = tv.box.fontSize * 1.62
        out.append("量到 \(spots.count) 道縫（一段中間的 \(spots.filter { $0.soft }.count) 道），花 \(String(format: "%.2f", took)) 秒：\(ok(spots.count > 150 && spots.contains { $0.soft }))")
        var worstStroke: CGFloat = 0, worstHeight: CGFloat = 0, joined = true, n = 0
        for i in 1 ..< 24 {
            let y = rf.minY + rf.height * CGFloat(i) / 24
            guard let spot = TextSplit.nearest(spots, y: y, row: row * s) else { continue }
            let two = TextSplit.apply(spot.cut, to: tv.box.text, markdown: true)
            guard two.count == 2 else { out.append("第 \(i) 刀沒切成兩塊：不對"); continue }
            func bare(_ t: String) -> String { t.filter { !" \n*".contains($0) } }
            if bare(two[0] + two[1]) != bare(tv.box.text) { joined = false }
            var up = tv.box
            up.text = two[0]
            guard let r = await MathRenderer.shared.measureRows(MathRenderer.request(for: up, pageWidth: textWrapWidth(page.spec))) else { continue }
            n += 1
            let bottom = r.height - up.fontSize                                    // 扣掉下面的留白（1em）
            worstHeight = max(worstHeight, abs(bottom - (spot.y - rf.minY) / k))
            worstStroke = max(worstStroke, abs(spot.y - y) / k)
        }
        out.append("\(n) 刀：離筆劃最遠 \(String(format: "%.1f", worstStroke / row)) 行、上半的高度跟切線最多差 \(String(format: "%.1f", worstHeight / row)) 行：\(ok(n == 23 && worstStroke < row * 3 && worstHeight < row * 1.6))")
        out.append("字沒有少：\(ok(joined))")
        // 一般的字（不是 Markdown）：自動折成好幾行，從第二、三行中間切
        var plain = TextBox()
        plain.text = String(repeating: "一般的方塊自動折行也要能切", count: 8)
        plain.fontSize = 16
        plain.fixedWidth = 300
        plain.width = 300
        plain.rgba = [1, 1, 1, 1]
        plain.x = tv.box.x                                     // 放在長方塊上面，不要疊到（疊到就會兩塊一起切）
        plain.y = tv.box.y - 190
        setTextsRecorded(model.texts(of: page.id) + [plain], pageID: page.id)
        try? await Task.sleep(for: .seconds(0.6))
        if let p = pv.textViews[plain.id] {
            loadSpots(p)
            let g = cutterSpots[plain.id] ?? []
            let count = model.texts(of: page.id).count
            if g.count >= 3 {
                let at = p.convert(CGPoint(x: 0, y: g[1].y + 3), to: self).y         // 第二、三行中間，故意偏 3 點
                selfTestCutAt(plain.id, pageID: page.id, screenY: at)
                let up = model.texts(of: page.id).first { $0.id == plain.id }?.text ?? ""
                try? await Task.sleep(for: .seconds(0.8))
                let left = pv.textViews[plain.id]?.plainGaps().count ?? -1
                out.append("一般的字從第二、三行中間切：上半剩 \(left + 1) 行、\(up.count) 個字：\(ok(model.texts(of: page.id).count == count + 1 && left == 1))")
                history.undo()
                try? await Task.sleep(for: .seconds(0.4))
                out.append("按一次上一步變回來：\(ok(model.texts(of: page.id).first { $0.id == plain.id }?.text == plain.text))")
            } else { out.append("一般的字只量到 \(g.count) 道縫：不對") }
        }
        // 固定高度的長方塊滑到中間，真的劃一刀（沒有先量好，放手才量）
        cutterSpots = [:]
        tv.testReel(to: 0.5)
        try? await Task.sleep(for: .seconds(0.3))
        let count = model.texts(of: page.id).count
        let window = tv.convert(tv.bounds, to: self)
        let y = window.minY + window.height * 0.5
        let want = (tv.convert(CGPoint(x: 0, y: y), from: self).y - (tv.renderedFrame?.minY ?? 0)) / k
        selfTestCutAt(id, pageID: page.id, screenY: y)
        for _ in 0 ..< 60 where model.texts(of: page.id).count == count { try? await Task.sleep(for: .seconds(0.1)) }
        if let up = model.texts(of: page.id).first(where: { $0.id == id }),
           let r = await MathRenderer.shared.measureRows(MathRenderer.request(for: up, pageWidth: textWrapWidth(page.spec))) {
            let off = abs(r.height - up.fontSize - want) / row
            out.append("滑到一半的長方塊真的切：差 \(String(format: "%.1f", off)) 行：\(ok(model.texts(of: page.id).count == count + 1 && off < 3))")
        }
        try? await Task.sleep(for: .seconds(1.5))
        history.undo()
        try? await Task.sleep(for: .seconds(1.5))
        // 留給截圖：正在劃的樣子（淡的虛線＝筆劃、實線＝會切的地方）
        if let v = pv.textViews[id] {
            v.testReel(to: 0.02)
            let r = v.convert(v.bounds, to: self)
            cutterPreview.removeFromSuperlayer()
            layer.addSublayer(cutterPreview)
            cutterPreview.strokeColor = UIColor.systemRed.withAlphaComponent(0.45).cgColor
            cutterPreview.fillColor = nil
            cutterPreview.lineDashPattern = [5, 5]
            cutterMark.strokeColor = UIColor.systemRed.cgColor
            cutterMark.lineWidth = 2.5
            cutterPoints = [CGPoint(x: r.minX - 20, y: r.minY + 176), CGPoint(x: r.midX, y: r.minY + 168), CGPoint(x: r.maxX + 20, y: r.minY + 180)]
            drawCutter(cutterPoints)
        }
        try? await Task.sleep(for: .seconds(2))
        return out
    }

    /// 自動測試（textsplit）：割刀從某個方塊中間劃過
    func selfTestCut(_ id: UUID, pageID: UUID, fraction: CGFloat) {
        guard let tv = pageViews[pageID]?.textViews[id] else { return }
        let r = tv.convert(tv.bounds, to: self)
        let y = r.minY + r.height * fraction
        cutWithStroke([CGPoint(x: r.minX - 10, y: y), CGPoint(x: r.midX, y: y + 2), CGPoint(x: r.maxX + 10, y: y)])
    }

    /// 場景 cutmd（v12.17.13）：兩個一樣的 Markdown 方塊，左邊畫一條紅線（割的位置），右邊真的在同一個高度割
    func selfTestCutMarkdown(_ done: @escaping (String) -> Void) {
        guard let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id],
              let visible = boardVisibleRect() else { done("找不到白板"); return }
        let md = """
        固體中的原子分成兩群：被牢牢綁在原地的「離子實」，和不屬於任何單一原子的「延展電子」。

        ### 離子實（ion core）

        原子把外層的價電子放出去之後，剩下的原子核加上內層緊束電子，就是離子實。

        $$\\mathrm{Na}: 1s^2 2s^2 2p^6 3s^1 \\longrightarrow \\underbrace{\\mathrm{Na}^+}_{\\text{離子實}} + \\underbrace{e^-}_{3s}$$

        內層電子被核束縛得很緊；最外層的 3s 電子被放出去，成為整個晶體共有的電子。

        ### 延展態（extended state）

        電子的波函數不集中在某一個原子附近，而是遍布整個晶體。

        $$\\psi_k(\\vec r) = e^{i\\vec k\\cdot\\vec r} u_k(\\vec r)$$

        這個式子是考試重點。
        """
        var ids: [UUID] = []
        for i in 0 ..< 2 {
            var b = TextBox()
            b.text = md
            b.markdown = true
            b.fontSize = 16
            b.fixedWidth = 420
            b.rgba = [1, 1, 1, 1]
            b.fill = [0.45, 0.72, 1.0]
            b.fillMode = 2
            b.shape = 1
            b.x = visible.minX + 40 + CGFloat(i) * 480
            b.y = visible.minY + 120
            ids.append(b.id)
            var texts = model.texts(of: page.id)
            texts.append(b)
            model.setTexts(texts, pageID: page.id)
            pv.syncTexts(texts)
        }
        cutMarkdownWait(ids, pageID: page.id, tries: 0, done)
    }

    /// cutmd：等兩個方塊都排好（模擬器第一次排版很慢）再割
    private func cutMarkdownWait(_ ids: [UUID], pageID: UUID, tries: Int, _ done: @escaping (String) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self = self, let pv = self.pageViews[pageID] else { return }
            guard let left = pv.textViews[ids[0]], let right = pv.textViews[ids[1]],
                  let rf = left.renderedFrame, right.renderedFrame != nil else {
                if tries < 14 { self.cutMarkdownWait(ids, pageID: pageID, tries: tries + 1, done) } else { done("還沒排好") }
                return
            }
            // 割在「延展態」標題上方一點：用左邊方塊的排版找到標題那一行的高度，往上 6 點
            let leftRect = left.convert(rf, to: self)
            let y = leftRect.minY + leftRect.height * 0.60
            let line = CALayer()
            line.backgroundColor = UIColor.systemRed.cgColor
            line.frame = CGRect(x: leftRect.minX - 20, y: y - 1, width: leftRect.width + 40, height: 2)
            line.zPosition = 60
            self.layer.addSublayer(line)
            let rr = right.convert(right.renderedFrame ?? right.bounds, to: self)
            let ry = rr.minY + rr.height * 0.60
            let line2 = CALayer()
            line2.backgroundColor = UIColor.systemRed.cgColor
            line2.frame = CGRect(x: rr.minX - 20, y: ry - 1, width: rr.width + 40, height: 2)
            line2.zPosition = 60
            self.layer.addSublayer(line2)
            self.selfTestCutAt(ids[1], pageID: pageID, screenY: ry)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                let texts = self.model.texts(of: pageID)
                let top = texts.first { $0.id == ids[1] }?.text ?? ""
                let lastLine = top.components(separatedBy: "\n").last { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
                done("割在 60% 高度（紅線）\n上半最後一行：\(lastLine.prefix(30))\n方塊數：\(texts.count)")
            }
        }
    }

    /// 割刀劃在畫面上某個高度（自動測試 cutmd 用）
    func selfTestCutAt(_ id: UUID, pageID: UUID, screenY y: CGFloat) {
        guard let tv = pageViews[pageID]?.textViews[id] else { return }
        let r = tv.convert(tv.bounds, to: self)
        cutWithStroke([CGPoint(x: r.minX - 10, y: y), CGPoint(x: r.maxX + 10, y: y)])
    }

    /// 場景 textsplit（v12.17.12）：切割（每一段＋自動連線、每個標題、不切表格／數學式）、割刀、合成一塊、便利貼開關
    func selfTestTextSplit(_ done: @escaping (String) -> Void) {
        guard let pv = pageViews.values.first else { done("沒有頁面"); return }
        let pid = pv.page.id
        var out: [String] = []
        // 純文字的切點
        let md = "# 第一章\n動量守恆\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n## 第二節\n$$\nE = mc^2\n\np = mv\n$$\n結尾"
        out.append("標題切：\(TextSplit.headings(md).count) 塊（應該 2）")
        out.append("段落切：\(TextSplit.paragraphs(md).count) 塊（應該 3：表格、$$ 裡的空行不切）")
        func make(_ text: String, x: CGFloat, y: CGFloat, markdown: Bool = false) -> UUID? {
            createText(at: pv.convert(CGPoint(x: x * pv.bounds.width / pv.page.spec.width, y: y * pv.bounds.width / pv.page.spec.width), to: self))
            guard activeText != nil else { return nil }
            updateActive { box in
                box.text = text
                box.fontSize = 14
                if markdown { box.markdown = true }
            }
            let id = activeText?.box.id
            endTextSelection()
            return id
        }
        // 1. 每一段切一塊＋自動連線
        if let id = make("第一段：電場\n\n第二段：磁場\n\n第三段：電磁波", x: 30, y: 40), let tv = pv.textViews[id] {
            activate(tv, edit: false)
            Self.splitAutoLink = true
            splitActiveText(.paragraphs)
            Self.splitAutoLink = false
            let texts = model.texts(of: pid)
            out.append("每一段切：方塊 \(texts.count) 個、連線 \(model.links(of: pid).count) 條（應該 3、2）")
        }
        // 2. 割刀從中間劃過
        let cutID = make("上面：牛頓第一定律\n上面：慣性\n下面：牛頓第二定律\n下面：F = ma", x: 320, y: 40)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self = self else { return }
            let before = self.model.texts(of: pid).count
            if let id = cutID { self.selfTestCut(id, pageID: pid, fraction: 0.5) }
            let after = self.model.texts(of: pid)
            let top = after.first { $0.id == cutID }?.text ?? ""
            out.append("割刀：\(before) → \(after.count) 個；上半「\(top.replacingOccurrences(of: "\n", with: "／"))」")
            // 3. 合成一塊：把每一段切出來的三塊合回去
            let three = Set(after.filter { $0.text.hasPrefix("第") }.map { $0.id })
            self.mergeTexts(three, pageID: pid)
            let merged = self.model.texts(of: pid).first { $0.text.hasPrefix("第一段") }?.text ?? ""
            out.append("合成：\(merged.components(separatedBy: "\n\n").count) 段接成一塊，連線剩 \(self.model.links(of: pid).count) 條")
            // 4. 便利貼開關：藍框方塊 → 便利貼 → 變回來（外框要還原）
            if let id = make("藍框方塊", x: 320, y: 420), let tv = pv.textViews[id] {
                self.activate(tv, edit: false)
                self.updateActive { $0.fill = [0.45, 0.72, 1.0]; $0.fillMode = 2; $0.shape = 1 }
                self.toggleSticky()
                let wasSticky = self.activeText?.box.sticky == true
                self.toggleSticky()
                let b = self.activeText?.box
                out.append("便利貼開關：變成便利貼 \(wasSticky ? "是" : "不是")；變回來外框 \(b?.fill == [0.45, 0.72, 1.0] && b?.sticky != true ? "還原了" : "沒還原")")
                self.toggleSticky()                                // 留一個便利貼給截圖看工具列（收起來那顆）
            }
            // 5. 一步復原：上一步（便利貼開關不算）之前先記數量
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { done(out.joined(separator: "\n")) }
        }
    }

    // MARK: 紙膠帶

    private(set) var tapeMode = false
    private let tapePan = UIPanGestureRecognizer()          // 紙膠帶工具：Pencil 拉一個矩形
    private let tapeTap = UITapGestureRecognizer()          // 紙膠帶工具：Pencil 點一下打開／遮住
    private let tapePreview = CAShapeLayer()
    private var tapeStart = CGPoint.zero
    private(set) var revealedTapes = Set<UUID>()           // 打開中的紙膠帶（不存檔）
    private let tapeDeleteButton = UIButton(type: .system)
    private var tapeToDelete: (pageID: UUID, id: UUID)?

    func isTapeRevealed(_ id: UUID) -> Bool { revealedTapes.contains(id) }
    /// 紙膠帶都遮著（沒有打開的）（v12.9.2，白板設定面板的開關）
    var allTapesCovered: Bool { revealedTapes.isEmpty }

    private func setUpTape() {
        let pencil = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        tapePan.addTarget(self, action: #selector(handleTapePan(_:)))
        tapePan.allowedTouchTypes = pencil
        tapePan.delegate = self
        tapePan.isEnabled = false
        addGestureRecognizer(tapePan)
        tapeTap.addTarget(self, action: #selector(handleTapeTap(_:)))
        tapeTap.allowedTouchTypes = pencil
        tapeTap.isEnabled = false
        addGestureRecognizer(tapeTap)
        tapePreview.fillColor = UIColor(red: 0.62, green: 0.64, blue: 0.67, alpha: 0.6).cgColor
        tapePreview.strokeColor = nil
        layer.addSublayer(tapePreview)

        var config = UIButton.Configuration.filled()
        config.title = "刪除紙膠帶"
        config.image = UIImage(systemName: "trash")
        config.imagePadding = 6
        config.baseBackgroundColor = UIColor(white: 0.16, alpha: 0.96)
        config.baseForegroundColor = .systemRed
        config.cornerStyle = .capsule
        tapeDeleteButton.configuration = config
        tapeDeleteButton.addAction(UIAction { [weak self] _ in self?.deleteTape() }, for: .touchUpInside)
        tapeDeleteButton.isHidden = true
        tapeDeleteButton.sizeToFit()
        addSubview(tapeDeleteButton)
    }

    /// 筆盒選了紙膠帶：畫布暫停書寫，Pencil 改成拉紙膠帶
    func setTapeMode(_ on: Bool) {
        tapeMode = on
        tapePan.isEnabled = on && !cropMode
        tapeTap.isEnabled = on && !cropMode
        tapePreview.path = nil
        if on {
            dismissShapeEditor()
            endTextSelection()
        }
        applyCanvasDrawingAllowed()
    }

    @objc private func handleTapePan(_ g: UIPanGestureRecognizer) {
        if readOnly { return }
        let p = g.location(in: self)
        switch g.state {
        case .began:
            let t = g.translation(in: self)
            tapeStart = CGPoint(x: p.x - t.x, y: p.y - t.y)
            tapePreview.path = UIBezierPath(rect: rect(from: tapeStart, to: p)).cgPath
        case .changed:
            tapePreview.path = UIBezierPath(rect: rect(from: tapeStart, to: p)).cgPath
        case .ended:
            tapePreview.path = nil
            createTape(rect(from: tapeStart, to: p))
        default:
            tapePreview.path = nil
        }
    }

    @objc private func handleTapeTap(_ g: UITapGestureRecognizer) {
        if let hit = tapeHit(at: g.location(in: self)) { toggleTape(hit.1.id) }
    }

    /// 點到哪一條紙膠帶
    private func tapeHit(at p: CGPoint) -> (NotePageView, TapeBox)? {
        for pv in pageViews.values {
            for view in pv.tapeViews.values where view.convert(view.bounds, to: self).contains(p) {
                return (pv, view.box)
            }
        }
        return nil
    }

    func toggleTape(_ id: UUID) {
        if revealedTapes.contains(id) { revealedTapes.remove(id) } else { revealedTapes.insert(id) }
        for pv in pageViews.values { pv.refreshTapeStates() }
    }

    /// 「⋯ → 紙膠帶」：整本全部打開或全部遮住
    func setAllTapes(revealed: Bool) {
        revealedTapes = []
        if revealed {
            for row in model.notebook.rows {
                for page in row.pages {
                    for t in page.tapes ?? [] { revealedTapes.insert(t.id) }
                }
            }
        }
        for pv in pageViews.values { pv.refreshTapeStates() }
    }

    /// 拉完：貼在框到最多的那一頁
    private func createTape(_ r0: CGRect) {
        var best: NotePageView?
        var bestArea: CGFloat = 0
        for pv in pageViews.values {
            let overlap = pv.convert(pv.bounds, to: self).intersection(r0)
            if overlap.isNull { continue }
            let area = overlap.width * overlap.height
            if area > bestArea {
                best = pv
                bestArea = area
            }
        }
        guard let pv = best else { return }
        let r = r0.intersection(pv.convert(pv.bounds, to: self))
        guard r.width > 12, r.height > 8 else { return }
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let local = pv.convert(r, from: self)
        var tape = TapeBox()
        tape.x = local.minX / s
        tape.y = local.minY / s
        tape.width = local.width / s
        tape.height = local.height / s
        let id = pv.page.id
        let old = model.tapes(of: id)
        let new = old + [tape]
        model.setTapes(new, pageID: id)
        pv.syncTapes(new)
        history.registerUndo(withTarget: self) { notebook in
            notebook.restoreTapes(pageID: id, to: old)
        }
    }

    func restoreTapes(pageID: UUID, to tapes: [TapeBox]) {
        hideTapeDelete()
        let current = model.tapes(of: pageID)
        model.setTapes(tapes, pageID: pageID)
        pageViews[pageID]?.syncTapes(tapes)
        history.registerUndo(withTarget: self) { notebook in
            notebook.restoreTapes(pageID: pageID, to: current)
        }
        var rect = CGRect.null
        for t in tapes where !current.contains(t) { rect = rect.union(CGRect(x: t.x, y: t.y, width: t.width, height: t.height)) }
        for t in current where !tapes.contains(t) { rect = rect.union(CGRect(x: t.x, y: t.y, width: t.width, height: t.height)) }
        reveal(pageID: pageID, pageRect: rect)
    }

    private func showTapeDelete(at p: CGPoint, pageID: UUID, id: UUID) {
        tapeToDelete = (pageID, id)
        tapeDeleteButton.sizeToFit()
        let size = tapeDeleteButton.bounds.size
        tapeDeleteButton.frame = CGRect(x: p.x - size.width / 2, y: p.y - size.height - 24,
                                        width: size.width, height: size.height)
        tapeDeleteButton.isHidden = false
        bringSubviewToFront(tapeDeleteButton)
    }

    private func hideTapeDelete() {
        tapeDeleteButton.isHidden = true
        tapeToDelete = nil
    }

    private func deleteTape() {
        guard let target = tapeToDelete else { return }
        hideTapeDelete()
        let old = model.tapes(of: target.pageID)
        let new = old.filter { $0.id != target.id }
        model.setTapes(new, pageID: target.pageID)
        pageViews[target.pageID]?.syncTapes(new)
        let pageID = target.pageID
        history.registerUndo(withTarget: self) { notebook in
            notebook.restoreTapes(pageID: pageID, to: old)
        }
    }

    // MARK: 套索

    /// 筆盒選了套索：畫布暫停書寫，Pencil 改成畫套索
    func setLassoMode(_ on: Bool) {
        lassoMode = on
        lassoPan.isEnabled = on && !readOnly
        applyCanvasDrawingAllowed()
        if !on {
            lassoPoints = []
            lassoLayer.path = nil
        }
    }

    /// PencilKit 有時會自己把畫布的書寫打開：每次 Pencil 碰到螢幕都重新確認一次
    private func enforceLassoMode() {
        applyCanvasDrawingAllowed()
        if lassoPan.isEnabled != (lassoMode && !readOnly) { lassoPan.isEnabled = lassoMode && !readOnly }
    }

    @objc private func handleLasso(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            dismissShapeEditor()
            let t = g.translation(in: self)
            lassoPoints = [CGPoint(x: p.x - t.x, y: p.y - t.y), p]   // 補回手勢開始前移動的那一小段
        case .changed:
            lassoPoints.append(p)
        case .ended:
            lassoPoints.append(p)
            finishLasso()
        default:
            lassoPoints = []
        }
        if let first = lassoPoints.first, lassoPoints.count > 1 {
            // 畫的時候只顯示畫出來的線；放開時才自動接起頭尾、處理頁面邊緣
            let path = UIBezierPath()
            path.move(to: first)
            for q in lassoPoints.dropFirst() { path.addLine(to: q) }
            lassoLayer.path = path.cgPath
        } else {
            lassoLayer.path = nil
        }
    }

    /// 放開時：找出圈內的筆跡（一筆有一半以上的點在圈內就算），出現選取框
    private func finishLasso() {
        defer {
            lassoPoints = []
            lassoLayer.path = nil
        }
        guard lassoPoints.count >= 3 else { return }
        endTextSelection()                              // 正在輸入的文字方塊先收起來（它的範圍才是對的）
        let settings = PenBoxModel.shared
        // 套索大部分落在哪一頁，就選那一頁（從頁面外的灰色區域開始畫也沒關係）
        var target: NotePageView?
        var bestCount = 0
        for pv in pageViews.values {
            let count = lassoPoints.filter { pv.bounds.insetBy(dx: -40, dy: -40).contains(pv.convert($0, from: self)) }.count
            if count > bestCount {
                bestCount = count
                target = pv
            }
        }
        guard let pv = target else { return }
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let w = pv.page.spec.width
        let h = pv.page.spec.height
        // 超出頁面或碰到頁面邊緣的部分壓回邊緣：畫 C 字碰到最旁邊，就會沿著邊緣圍起來
        let polygon = UIBezierPath()
        var pagePoints: [CGPoint] = []                  // 套索經過的點（頁面座標）
        for (i, q) in lassoPoints.enumerated() {
            let local = pv.convert(q, from: self)
            var x = local.x / s
            var y = local.y / s
            let edge: CGFloat = 12 / s                      // 離邊緣 12 點以內就算碰到邊緣
            if x < edge { x = 0 }
            if x > w - edge { x = w }
            if y < edge { y = 0 }
            if y > h - edge { y = h }
            let pagePoint = CGPoint(x: min(max(x, 0), w), y: min(max(y, 0), h))
            if i == 0 { polygon.move(to: pagePoint) } else { polygon.addLine(to: pagePoint) }
            pagePoints.append(pagePoint)
        }
        polygon.close()                                 // 頭尾自動接起來
        var hits: [Int] = []
        let strokesNow = pv.canvas.drawing.strokes
        let lassoArea = polygon.bounds.insetBy(dx: -1, dy: -1)
        for (i, stroke) in strokesNow.enumerated() {
            // v12.17.69：外框碰不到套索的直接跳過。以前整頁每一筆都一點一點檢查有沒有在圈裡，
            // 白板幾千筆、只圈幾個字也要等
            guard stroke.renderBounds.intersects(lassoArea) else { continue }
            let isMarker = isHighlighter(stroke)
            if isMarker && !settings.lassoHighlighter { continue }
            if !isMarker && !settings.lassoHandwriting { continue }
            let pts = stroke.path.interpolatedPoints(by: .distance(4)).map { $0.location.applying(stroke.transform) }
            guard !pts.isEmpty else { continue }
            // 圈到什麼就選什麼：一筆只要有一部分在圈內就算
            if pts.contains(where: { polygon.contains($0) }) { hits.append(i) }
        }
        // 圖片：圈到一點就算（v12.2；v12.1 要圈住一半以上，使用者覺得選不到）。固定住的圖片不選
        var pickedImages: [ImageBox] = []
        if settings.lassoImages {
            for box in model.images(of: pv.page.id) where !box.isLocked {
                if Self.imageTouched(box, polygon: polygon, points: pagePoints) { pickedImages.append(box) }
            }
        }
        // 文字方塊（v12.2）：圈到一點就算；固定住的不選
        var pickedTexts: [SelectionEditorView.PickedText] = []
        if settings.lassoTexts {
            for box in model.texts(of: pv.page.id) where !box.isLocked {
                guard let view = pv.textViews[box.id] else { continue }
                let fr = view.frame
                let rect = CGRect(x: fr.minX / s, y: fr.minY / s, width: fr.width / s, height: fr.height / s)
                if Self.rectTouched(rect, polygon: polygon, points: pagePoints) {
                    pickedTexts.append(SelectionEditorView.PickedText(box: box, rect: rect))
                }
            }
        }
        guard !hits.isEmpty || !pickedImages.isEmpty || !pickedTexts.isEmpty else { return }
        if hits.isEmpty, pickedTexts.isEmpty, pickedImages.count == 1 {
            selectImage(pickedImages[0], on: pv)                         // 只圈到一張圖片：用圖片自己的選取框
            return
        }
        if hits.isEmpty, pickedImages.isEmpty, pickedTexts.count == 1, let view = pv.textViews[pickedTexts[0].box.id] {
            dismissShapeEditor()
            activate(view, edit: false)                                  // 只圈到一個文字方塊：用文字方塊自己的選取
            return
        }
        let single = pickedImages.isEmpty && pickedTexts.isEmpty && hits.count == 1
            && strokesNow.indices.contains(hits[0]) && isHighlighter(strokesNow[hits[0]])
        showSelection(on: pv, indices: hits, allowLine: single, images: pickedImages,   // 單獨一條螢光筆：預設兩端點
                      texts: pickedTexts)
        shapeEditor?.lassoPath = polygon
    }

    /// 一個矩形範圍有沒有被套索碰到：套索的線經過它，或它有一部分在圈起來的範圍裡
    private static func rectTouched(_ rect: CGRect, polygon: UIBezierPath, points: [CGPoint]) -> Bool {
        for p in points where rect.contains(p) { return true }
        for i in 0..<5 {
            for j in 0..<5 {
                let p = CGPoint(x: rect.minX + rect.width * CGFloat(i) / 4, y: rect.minY + rect.height * CGFloat(j) / 4)
                if polygon.contains(p) { return true }
            }
        }
        return false
    }

    /// 圖片有沒有被套索碰到（圖片可能轉過角度）：套索的線經過它，或它有一部分在圈起來的範圍裡
    private static func imageTouched(_ box: ImageBox, polygon: UIBezierPath, points: [CGPoint]) -> Bool {
        let quad = SelectionEditorView.quad(of: box)
        for p in points where quad.contains(p) { return true }
        let cx = box.x + box.width / 2
        let cy = box.y + box.height / 2
        let c = cos(box.rotation)
        let s = sin(box.rotation)
        for i in 0..<7 {
            for j in 0..<7 {
                let lx = (CGFloat(i) / 6 - 0.5) * box.width
                let ly = (CGFloat(j) / 6 - 0.5) * box.height
                let p = CGPoint(x: cx + lx * c - ly * s, y: cy + lx * s + ly * c)
                if polygon.contains(p) { return true }
            }
        }
        return false
    }

    // MARK: 工具（筆盒和 Apple 工具列都可以換筆）

    /// 筆盒選了工具：套用到所有已載入的畫布，之後新載入的頁面也會用它
    private var adaptiveInk = false            // 萬用筆：每一頁依背景決定顏色
    private var adaptiveLight = UIColor.black  // 萬用筆在淺色頁面的顏色
    private var adaptiveDark = UIColor.white   // 萬用筆在深色頁面的顏色

    func setTool(_ tool: PKTool, adaptive: Bool = false) {
        lastTool = tool
        adaptiveInk = adaptive
        if adaptive {
            let pair = PenBoxModel.shared.currentAdaptiveColors
            adaptiveLight = pair.light
            adaptiveDark = pair.dark
        }
        var later = 0.0
        for pv in pageViews.values {
            // 看得到的頁馬上換；畫面外的錯開一點（PDF 頁拿起螢光筆要多開一層，一次全開會頓一下）
            let visible = pv.convert(pv.bounds, to: self).intersects(bounds)
            if !visible { later += 0.06 }
            pv.applyTool(scaledTool(tool, for: pv.page), delay: visible ? 0 : later)
            pv.syncStickyInk()
        }
    }

    /// 筆盒的粗細以 A4 為準，換算成這一頁實際的粗細；萬用筆依這一頁的背景換成黑或白
    private func scaledTool(_ tool: PKTool, for page: NotePage) -> PKTool {
        let k = pageScaleFactor(page.spec)
        if let ink = tool as? PKInkingTool {
            if !adaptiveInk && abs(k - 1) < 0.01 { return tool }
            var color = ink.color
            if adaptiveInk {
                let alpha = ink.color.cgColor.alpha
                color = (page.isDarkBackground ? adaptiveDark : adaptiveLight).withAlphaComponent(alpha)
            }
            return PKInkingTool(ink.inkType, color: color, width: ink.width * k)
        }
        if abs(k - 1) < 0.01 { return tool }
        if let eraser = tool as? PKEraserTool, #available(iOS 16.4, *),
           eraser.eraserType == .bitmap || eraser.eraserType == .vector {
            return PKEraserTool(eraser.eraserType, width: eraser.width * k)
        }
        return tool
    }

    /// 現在畫布能不能用筆寫（套索模式不行；文字方塊選取中，框外照樣可以畫）
    private var canvasDrawingAllowed: Bool { !lassoMode && !cropMode && !tapeMode && !frameMode && !textSelectMode && !cutterMode }

    private func applyCanvasDrawingAllowed() {
        let allowed = canvasDrawingAllowed && !readOnly
        for pv in pageViews.values where pv.canvas.drawingGestureRecognizer.isEnabled != allowed {
            pv.canvas.drawingGestureRecognizer.isEnabled = allowed
            pv.syncStickyInk()
        }
    }

    /// 在 Apple 工具列上換了筆：記下來，筆盒取消選取
    private func appleToolChosen() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard let self = self else { return }
            if let tool = self.pageViews.values.first?.canvas.tool { self.lastTool = tool }
            self.adaptiveInk = false
            self.setLassoMode(false)
            PenBoxModel.shared.useApple()
        }
    }

    // MARK: Apple Pencil 點兩下：依照「設定 > Apple Pencil」裡選的動作

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        handlePencilDoubleTap()
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        guard Self.firstToHear(tap.timestamp) else { return }
        handlePencilDoubleTap()
    }

    /// 開著浮動視窗的時候有好幾個筆記本的畫面，同一下只做一次（v12.17.86）
    private static var pencilHeard: TimeInterval = 0
    private static func firstToHear(_ time: TimeInterval) -> Bool {
        defer { pencilHeard = time }
        return time != pencilHeard
    }

    /// Apple Pencil Pro 握一下（v12.17.86）：照「設定 > Apple Pencil」選的動作。
    /// 系統預設是「顯示工具」：跟點一下筆盒的顏色鈕一樣（換下一個顏色，四個以上就整排拿出來、收回去）
    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended, Self.firstToHear(squeeze.timestamp) else { return }
        let box = PenBoxModel.shared
        switch UIPencilInteraction.preferredSqueezeAction {
        case .switchEraser:
            box.toggleEraser()
        case .switchPrevious:
            box.togglePrevious()
        case .showInkAttributes:
            box.requestSettings()
        case .showColorPalette, .showContextualPalette:
            box.tapInk()
        default:
            break
        }
    }

    private func handlePencilDoubleTap() {
        let box = PenBoxModel.shared
        switch UIPencilInteraction.preferredTapAction {
        case .switchEraser:
            box.toggleEraser()
        case .switchPrevious:
            box.togglePrevious()
        case .showColorPalette, .showInkAttributes:
            box.requestSettings()
        default:
            break
        }
    }

    func toolPickerSelectedToolDidChange(_ toolPicker: PKToolPicker) {
        appleToolChosen()
    }

    @available(iOS 18.0, *)
    func toolPickerSelectedToolItemDidChange(_ toolPicker: PKToolPicker) {
        appleToolChosen()
    }

    // MARK: 復原、重做、停筆變形

    @objc private func historyChanged() {
        guard !historyAsking else { return }                     // 同一下的好幾個通知，問一次就好
        historyAsking = true
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.historyAsking = false
            self.historyAsks += 1
            let u = self.history.canUndo
            let r = self.history.canRedo
            if self.model.canUndo != u { self.model.canUndo = u }
            if self.model.canRedo != r { self.model.canRedo = r }
        }
    }
    private var historyAsking = false
    /// 自動測試：問了幾次（放著不動的時候不可以一直增加）
    private(set) var historyAsks = 0

    /// 上一步的紀錄整個清掉（頁加進來、搬走、恢復版本之後，舊的紀錄不能用了）。
    /// 清掉的時候系統不會通知，兩個按鈕要自己關
    func clearHistory() {
        history.removeAllActions()
        if model.canUndo { model.canUndo = false }
        if model.canRedo { model.canRedo = false }
    }

    /// 右上角的復原、重做按鈕（跟雙指、三指點一樣）
    func performUndo() { undoAction() }
    func performRedo() { redoAction() }

    @objc private func undoAction() {
        endTextSelection()
        dismissShapeEditor()
        guard history.canUndo else { return historyChanged() }
        undoManager?.undo()
        showToast("arrow.uturn.backward")
    }

    @objc private func redoAction() {
        endTextSelection()
        dismissShapeEditor()
        guard history.canRedo else { return historyChanged() }
        undoManager?.redo()
        showToast("arrow.uturn.forward")
    }

    // 復原、重做時在畫面上方閃一下圖示
    private let toast = UIImageView()

    private func showToast(_ symbol: String) {
        toast.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 30, weight: .bold))
        toast.tintColor = .white
        toast.contentMode = .center
        toast.backgroundColor = UIColor(white: 0.25, alpha: 0.9)
        toast.layer.cornerRadius = 16
        toast.clipsToBounds = true
        toast.frame = CGRect(x: bounds.midX - 40, y: 16, width: 80, height: 80)
        if toast.superview == nil { addSubview(toast) }
        bringSubviewToFront(toast)
        toast.layer.removeAllAnimations()
        toast.alpha = 1
        UIView.animate(withDuration: 0.35, delay: 0.45, options: [.curveEaseOut]) {
            self.toast.alpha = 0
        }
    }

    // 拷貝、剪下時在畫面上方跳一下「圖示 + 已拷貝」
    private let messageToast = UIView()
    private let messageIcon = UIImageView()
    private let messageLabel = UILabel()

    func showMessage(_ symbol: String, _ text: String) {
        if messageToast.superview == nil {
            messageToast.backgroundColor = UIColor(white: 0.2, alpha: 0.92)
            messageToast.layer.cornerRadius = 22
            messageIcon.tintColor = .white
            messageIcon.contentMode = .scaleAspectFit
            messageLabel.textColor = .white
            messageLabel.font = .systemFont(ofSize: 16, weight: .semibold)
            messageToast.addSubview(messageIcon)
            messageToast.addSubview(messageLabel)
            addSubview(messageToast)
        }
        messageIcon.image = UIImage(systemName: symbol)
        messageLabel.text = text
        messageLabel.sizeToFit()
        let width = 16 + 22 + 8 + messageLabel.bounds.width + 18
        messageToast.frame = CGRect(x: bounds.midX - width / 2, y: topReserved + 16, width: width, height: 44)  // 白板鋪到工具列下面（v12.8）
        messageIcon.frame = CGRect(x: 16, y: 11, width: 22, height: 22)
        messageLabel.frame = CGRect(x: 46, y: 0, width: messageLabel.bounds.width, height: 44)
        bringSubviewToFront(messageToast)
        messageToast.layer.removeAllAnimations()
        messageToast.alpha = 1
        UIView.animate(withDuration: 0.35, delay: 0.9, options: [.curveEaseOut]) {
            self.messageToast.alpha = 0
        }
    }

    /// Pencil 一碰到筆跡就按住不動：中斷正在畫的點，選取那一筆
    private func selectByPencilHold(at start: CGPoint, on pv: NotePageView) -> Bool {
        let countBefore = pv.strokeCountAtBegin
        let local = pv.convert(start, from: self)
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let pagePoint = CGPoint(x: local.x / s, y: local.y / s)
        guard let index = StrokeHitTest.index(at: pagePoint, in: pv.canvas.drawing, tolerance: 14 / s),
              index < countBefore, case let now = pv.canvas.drawing.strokes, now.indices.contains(index),
              isHighlighter(now[index]) else { return false }  // 只有螢光筆
        let canvas = pv.canvas
        canvas.drawingGestureRecognizer.isEnabled = false
        canvas.drawingGestureRecognizer.isEnabled = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            if canvas.drawing.strokes.count > countBefore {        // 按住時畫出的小點拿掉
                var cleaned = canvas.drawing
                cleaned.strokes = Array(cleaned.strokes.prefix(countBefore))
                pv.replaceSilently(cleaned, updateBaseline: true)
            }
            self.showSelection(on: pv, indices: [index], allowLine: true)
        }
        return true
    }

    /// Pencil 停住時呼叫：判斷這一筆像什麼圖形，像的話當下就換成標準圖形
    private func snapWhileHolding(_ viewPoints: [CGPoint]) -> Bool {
        guard !lassoMode, !cropMode, !tapeMode, let start = viewPoints.first else { return false }
        // 找出這一筆畫在哪一頁
        guard let pv = pageViews.values.first(where: { $0.bounds.contains($0.convert(start, from: self)) }),
              let tool = pv.canvas.tool as? PKInkingTool else { return false }
        let canvas = pv.canvas
        // 筆是從調整框上開始的（正在拖控制點），不算畫線
        if let editor = shapeEditor, editor.point(inside: editor.convert(start, from: self), with: nil) {
            return false
        }
        // 筆一碰到就按住不動：如果按在筆跡上，就選取那一筆（不是畫圖形）
        let moved = viewPoints.map { hypot($0.x - start.x, $0.y - start.y) }.max() ?? 0
        if moved < 8 {
            return false            // v12.3：拿掉「Pencil 按住筆跡來選取」，改成手指長按（handleSelectPress）
        }
        guard snapOn(.shapes) else { return false }        // 「⋯ → 停筆」關掉了：照原樣留下手畫的線
        let z = max(canvas.zoomScale, 0.0001)
        let pts = viewPoints.map { p -> CGPoint in
            let q = canvas.convert(p, from: self)
            return CGPoint(x: q.x / z, y: q.y / z)              // 換成頁面座標
        }
        let isMarker = isHighlighterInk(tool.inkType, tool.color)
        // 螢光筆停住只會變直線；其他筆才判斷圖形
        guard let shape = isMarker ? ShapeSnapper.markerLine(for: pts) : snapShape(pts, on: pv, strokes: canvas.drawing.strokes)
        else { return false }

        if isMarker, let a = shape.points.first, let b = shape.points.last {
            // 螢光筆不中斷：顯示預覽直線，等放開再處理（PencilKit 被中斷時常常不會留下那一筆）
            pendingMarkerLine = (pv.page.id, a, b)
            let s = pv.bounds.width / max(pv.page.spec.width, 1)
            let guide = UIBezierPath()
            guide.move(to: pv.convert(CGPoint(x: a.x * s, y: a.y * s), to: self))
            guide.addLine(to: pv.convert(CGPoint(x: b.x * s, y: b.y * s), to: self))
            markerGuide.path = guide.cgPath
            return true
        }

        // 其他筆（v11.18 起）：不中斷正在畫的這一筆，先畫一個預覽，放開筆之後再用真正畫完的那一筆換成標準圖形。
        // 以前會當場中斷，PencilKit 有時不會留下那一筆，只能借別的筆跡的數值來畫；
        // 頁面上沒有可借的筆跡時（例如剛新增的空白旁頁），畫出來的圖形會看不見。
        pendingShape = (pv.page.id, shape.points, pts.last ?? CGPoint.zero, shape.kind == ShapeKind.line, shape.isFrame)
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let guide = UIBezierPath()
        for (i, q) in shape.points.enumerated() {
            let v = pv.convert(CGPoint(x: q.x * s, y: q.y * s), to: self)
            if i == 0 { guide.move(to: v) } else { guide.addLine(to: v) }
        }
        markerGuide.path = guide.cgPath
        return true
    }

    /// 停住時像什麼圖形。v12.17.82（使用者：長方形的左上角留給標題）：框的缺口裡有東西、或左上角空一段，缺口留著只拉直；
    /// 其他的照舊（ShapeSnapper）
    func snapShape(_ pts: [CGPoint], on pv: NotePageView, strokes: [PKStroke]) -> SnappedShape? {
        let page = pv.page
        // 方塊的大小以畫面上排好的為準，還沒排到的才用算的
        let laid = remoteMeasured(page.id)
        let things = model.texts(of: page.id).map { laid[$0.id] ?? PageRenderer.textFrameRect($0, page: page) }
            + model.images(of: page.id).map { SelectionEditorView.imageBounds(of: $0) } + strokes.map(\.renderBounds)
        if let f = FrameSnapper.frame(for: pts, content: things), f.open { return SnappedShape(kind: .closed, points: f.points, isFrame: true) }
        return ShapeSnapper.shapePoints(for: pts)
    }

    /// 停住時判斷出的圖形（頁面座標）；放開筆時換上去。holdEnd：停住那一刻筆尖的位置；isLine：是直線（不是圖形）
    private var pendingShape: (pageID: UUID, points: [CGPoint], holdEnd: CGPoint, isLine: Bool, isFrame: Bool)?

    /// 手寫（不是螢光筆）放開筆之後：停住過就換成標準圖形；虛線筆切成一段一段
    func finishPenStroke(on pv: NotePageView?, countBefore: Int) {
        guard let pv = pv else { return }
        if trimUnderDrawer(pv, countBefore: countBefore) {              // 畫進隨手記底下的部分切掉（v12.16.1）
            pendingShape = nil
            markerGuide.path = nil
            return
        }
        let pending = pendingShape
        pendingShape = nil
        if pending != nil { markerGuide.path = nil }
        let dash = PenBoxModel.shared.currentDash
        let drawing = pv.canvas.drawing
        let all = drawing.strokes                                   // v12.17.69：每寫一筆都會來這裡，整頁的筆跡只拿一次
        guard all.count == countBefore + 1, let drawn = all.last,
              !isHighlighter(drawn) else { return }
        // v12.17.7（使用者：分數線畫不夠長，延長要能直接接上）：接在一條直線的端點、方向一樣的短直線 → 兩條併成一條
        if dash == 0, snapOn(.shapes), let merged = Self.mergedLine(drawn, in: all, before: countBefore) {
            var joined = Array(all.dropLast())
            joined[merged.index] = merged.stroke
            ShapeSnapper.setDrawing(drawing.withStrokes(joined), on: pv.canvas)       // 一步：雙指點一下回到兩條分開的樣子
            return
        }
        var points: [CGPoint]?
        var isFrame = false
        var isLine = false                                          // 變出來的是直線還是圖形（決定要不要跳出調整框）
        if let p = pending, p.pageID == pv.page.id {
            let pts = drawn.path.interpolatedPoints(by: .distance(3)).map { $0.location.applying(drawn.transform) }
            let end = pts.last ?? p.holdEnd
            // 縮得很小時，抬筆晃一點點在頁面上就是很大一段：至少容許畫面上 10 點（v12.17.82）
            let shake = max(15, 10 * pv.page.spec.width / max(pv.convert(pv.bounds, to: self).width, 1))
            if hypot(end.x - p.holdEnd.x, end.y - p.holdEnd.y) < shake {
                points = p.points                                   // 停住之後就放開：用停住時的圖形
                isLine = p.isLine
                isFrame = p.isFrame
            } else if let again = snapShape(pts, on: pv, strokes: Array(all.dropLast())) {
                points = again.points                               // 停住之後又繼續畫：以整筆重新判斷
                isLine = again.kind == ShapeKind.line
                isFrame = again.isFrame
            }
        }
        guard let shape = points else {
            // 沒有變形：虛線筆把這一筆切段（只是換個樣子，復原時直接回到畫這筆之前）
            guard dash != 0 else { return }
            let pieces = DashMaker.dashed(drawn, style: dash)
            guard pieces.count > 1 else { return }
            pv.replaceSilently(drawing.withStrokes(all.dropLast() + pieces), updateBaseline: true)
            return
        }
        // 標準圖形的每一點都照「真正畫出來的這一筆」的數值，粗細一定跟這支筆一樣
        let shapeStroke = ShapeSnapper.makeStroke(points: shape, ink: drawn.ink, template: drawn, width: 4)
        let pieces: [PKStroke] = dash == 0 ? [shapeStroke] : DashMaker.dashed(shapeStroke, style: dash)
        ShapeSnapper.setDrawing(drawing.withStrokes(all.dropLast() + pieces), on: pv.canvas)   // 登記一步：雙指點一下會回到手畫的線
        // 直線通常畫完就繼續寫，圖形才需要調整：兩種各自有開關（v12.1）
        if !isFrame, snapOn(isLine ? SnapSettings.Item.lineEditor : SnapSettings.Item.shapeEditor) {
            showSelection(on: pv, indices: Array(countBefore..<(countBefore + pieces.count)), allowLine: pieces.count == 1)
        }
    }

    /// 場景 ringedge（v12.17.83）：四邊最旁邊不出圓盤；出得來的地方手指不會在按鈕上
    func selfTestRingEdge() -> String {
        func ok(_ b: Bool) -> String { b ? "對" : "不對" }
        let w = bounds.width, h = bounds.height
        @MainActor func shows(_ x: CGFloat, _ y: CGFloat) -> Bool {
            radialMenu?.removeFromSuperview()
            showRadialMenu(at: CGPoint(x: x, y: y))
            return radialMenu?.superview != nil
        }
        var out: [String] = []
        let edges = [(20, h / 2), (w - 20, h / 2), (w / 2, 20), (w / 2, h - 20), (80, h / 2), (w - 80, h / 2), (30, 30), (w - 30, 30), (30, h - 30), (w - 30, h - 30)]
        out.append("最旁邊（四邊、四角 \(edges.count) 個位置）：都不出 \(ok(!edges.contains { shows($0.0, $0.1) }))")
        out.append("頁面照樣可以捲 \(ok(outer.isScrollEnabled))")
        let inside = [(w / 2, h / 2), (100, h / 2), (w - 100, h / 2), (w / 2, 100), (w / 2, h - 100)]
        out.append("裡面（離邊 100 點、正中間）：都出 \(ok(inside.allSatisfy { shows($0.0, $0.1) }))")
        // 整個畫面每 12 點試一次
        var count = 0, touched = 0, cut = 0, nearest = CGFloat.greatestFiniteMagnitude
        for x in stride(from: CGFloat(2), to: w, by: 12) {
            for y in stride(from: CGFloat(2), to: h, by: 12) {
                let p = CGPoint(x: x, y: y)
                guard let c = RadialMenuView.center(for: p, in: bounds.size) else { continue }
                count += 1
                let menu = RadialMenuView(frame: bounds, at: p, middle: c, items: Array(repeating: RadialMenuView.Item(symbol: "circle", title: "", action: {}), count: 8))
                menu.track(p)
                if menu.selfTestPicked != nil { touched += 1 }
                for s in menu.selfTestSpots {
                    nearest = min(nearest, hypot(s.x - x, s.y - y))
                    if !bounds.insetBy(dx: 30, dy: 30).contains(s) { cut += 1 }
                }
            }
        }
        out.append("出得來的 \(count) 個位置：一跳出來就選到按鈕的 \(touched) 個 \(ok(touched == 0))、超出畫面的 \(cut) 顆 \(ok(cut == 0))；手指離最近的按鈕中心 \(Int(nearest)) 點")
        out.append("圖上是離右邊 95 點長按的樣子（灰圈＝手指） \(ok(shows(w - 95, h * 0.6)))")
        return out.joined(separator: "\n")
    }

    /// 場景 framesnap（v12.17.82）：左上角是標題的框，停住再放開
    func selfTestFrameSnap() async -> String {
        guard let pv = boardPV else { return "沒有白板：不對" }
        func ok(_ b: Bool) -> String { b ? "對" : "不對" }
        let v = pv.convert(CGPoint(x: bounds.minX + 90, y: bounds.minY + 420), from: self)
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let o = CGPoint(x: v.x / s, y: v.y / s), k = 0.52 / max(pv.convert(pv.bounds, to: self).width / pv.page.spec.width, 0.001)
        // 使用者截圖上畫的那個框（座標減掉左上角）
        let hand: [(CGFloat, CGFloat)] = [(228, 23), (242, 19), (257, 19), (277, 17), (297, 11), (322, 6), (377, 5), (442, 12), (542, 22), (692, 35), (812, 42), (932, 54), (1032, 60), (1127, 59), (1147, 75), (1156, 100), (1161, 185), (1160, 285), (1154, 395), (1149, 485), (1145, 595), (1142, 675), (1142, 735), (1137, 770), (1122, 790), (1092, 802), (1042, 807), (992, 804), (932, 795), (832, 784), (762, 779), (632, 788), (492, 789), (352, 793), (292, 796), (172, 795), (132, 788), (97, 779), (79, 769), (73, 740), (75, 685), (78, 535), (76, 435), (78, 315), (80, 185), (83, 53)]
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: o.x + x * k, y: o.y + y * k) }
        let path = hand.map { at($0.0, $0.1) }
        let ink = PKInk(.pen, color: .white)
        @MainActor func draw(_ pts: [CGPoint], hold: Bool) -> PKStroke? {
            let before = pv.canvas.drawing.strokes
            if hold {
                let view = pts.map { convert(CGPoint(x: $0.x * pv.canvas.zoomScale, y: $0.y * pv.canvas.zoomScale), from: pv.canvas) }
                pv.canvas.tool = PKInkingTool(.pen, color: .white, width: 3)
                _ = snapWhileHolding(view)
            }
            let raw = ShapeSnapper.makeStroke(points: ShapeSnapper.resample(pts, step: 8 * k), ink: ink, template: nil, width: 3 * k)
            pv.canvas.drawing = PKDrawing(strokes: before + [raw])
            finishPenStroke(on: pv, countBefore: before.count)
            return pv.canvas.drawing.strokes.last
        }
        func ends(_ st: PKStroke?) -> (CGPoint, CGPoint)? {
            guard let a = st?.path.first?.location, let b = st?.path.last?.location else { return nil }
            return (CGPoint(x: (a.x - o.x) / k, y: (a.y - o.y) / k), CGPoint(x: (b.x - o.x) / k, y: (b.y - o.y) / k))
        }
        func straight(_ st: PKStroke?) -> Bool {
            guard let p = st?.path.map(\.location) else { return false }
            return zip(p, p.dropFirst()).allSatisfy { min(abs($0.x - $1.x), abs($0.y - $1.y)) < 0.5 }
        }
        var out: [String] = []
        let free = draw(path, hold: false)
        out.append("沒有停住：照原樣 \(ok(!straight(free)))")
        history.removeAllActions()
        pv.replaceSilently(PKDrawing(), updateBaseline: true)
        // 還沒寫標題就先畫框
        let empty = draw(path, hold: true), e0 = ends(empty)
        out.append("左上角還沒寫字：拉直、缺口留著 \(ok(straight(empty) && (e0.map { $0.0.x > 200 && $0.1.y > 40 } ?? false)))")
        pv.replaceSilently(PKDrawing(), updateBaseline: true)
        // 左上角有標題
        var title = TextBox()
        title.text = "布拉格繞射 反射"
        title.x = at(0, 0).x
        title.y = at(0, 0).y
        title.fontSize = 30 * k
        model.setTexts([title], pageID: pv.page.id)
        pv.syncTexts([title])
        try? await Task.sleep(for: .milliseconds(500))
        let t = remoteMeasured(pv.page.id)[title.id] ?? .zero, mid = (t.midY - o.y) / k
        let done = draw(path, hold: true), e1 = ends(done)
        out.append("左上角有標題：拉直、缺口留著 \(ok(straight(done) && (e1.map { $0.0.x > 200 && $0.1.y > 40 } ?? false)))；上面那條（\(Int(e1?.0.y ?? 0))）對齊標題中間（\(Int(mid))，標題高 \(Int(t.height / k))）\(ok(abs((e1?.0.y ?? 0) - mid) < 3))；不跳調整框 \(ok(shapeEditor == nil))")
        // 接好的框照舊是完整的長方形
        let box = draw([at(300, 250), at(700, 256), at(702, 520), at(296, 516), at(302, 262)], hold: true), e2 = ends(box)
        out.append("一般的長方形照舊接起來：\(ok(e2.map { hypot($0.0.x - $0.1.x, $0.0.y - $0.1.y) < 2 } ?? false))")
        return out.joined(separator: "\n")
    }

    /// 自動測試（fracmerge，v12.17.7）：一條太短的分數線，從右端再畫一小段延長 → 應該併成一條；
    /// 另外一條旁邊的斜線（方向不一樣）不能被併進去
    func selfTestFractionMerge() -> String {
        guard let page = model.notebook.rows.first?.pages.first, let pv = pageViews[page.id] else { return "沒有頁面" }
        let ink = PKInk(.pen, color: .white)
        let bar = ShapeSnapper.makeStroke(points: ShapeSnapper.linePoints(CGPoint(x: 100, y: 200), CGPoint(x: 160, y: 200)),
                                          ink: ink, template: nil, width: 3)
        let slant = ShapeSnapper.makeStroke(points: ShapeSnapper.linePoints(CGPoint(x: 100, y: 320), CGPoint(x: 160, y: 300)),
                                            ink: ink, template: nil, width: 3)
        pv.canvas.drawing = PKDrawing(strokes: [bar, slant])
        // 延長分數線：從右端（165, 201）畫到（230, 199）
        let more = ShapeSnapper.makeStroke(points: ShapeSnapper.linePoints(CGPoint(x: 165, y: 201), CGPoint(x: 230, y: 199)),
                                           ink: ink, template: nil, width: 3)
        pv.canvas.drawing = PKDrawing(strokes: [bar, slant, more])
        finishPenStroke(on: pv, countBefore: 2)
        let after1 = pv.canvas.drawing.strokes
        let ends1 = Self.straightEnds(after1[0], minLength: 1)
        // 斜線旁邊畫一條水平線（方向差太多）：不能併
        let flat = ShapeSnapper.makeStroke(points: ShapeSnapper.linePoints(CGPoint(x: 165, y: 300), CGPoint(x: 230, y: 300)),
                                           ink: ink, template: nil, width: 3)
        pv.canvas.drawing = PKDrawing(strokes: after1 + [flat])
        finishPenStroke(on: pv, countBefore: after1.count)
        let after2 = pv.canvas.drawing.strokes
        // 「得」的彳：一撇接著一撇，幾乎在同一條斜線上、頭尾碰到：不能併（v12.17.9）
        let pie1 = ShapeSnapper.makeStroke(points: ShapeSnapper.linePoints(CGPoint(x: 330, y: 400), CGPoint(x: 310, y: 420)),
                                           ink: ink, template: nil, width: 3)
        let pie2 = ShapeSnapper.makeStroke(points: ShapeSnapper.linePoints(CGPoint(x: 312, y: 423), CGPoint(x: 288, y: 447)),
                                           ink: ink, template: nil, width: 3)
        pv.canvas.drawing = PKDrawing(strokes: after2 + [pie1, pie2])
        finishPenStroke(on: pv, countBefore: after2.count + 1)
        let after3 = pv.canvas.drawing.strokes
        let e = ends1.map { String(format: "%.0f→%.0f", min($0.0.x, $0.1.x), max($0.0.x, $0.1.x)) } ?? "?"
        return "分數線延長：3 筆 → \(after1.count) 筆（應該 2），第一條變成 x \(e)（應該 100→230）\n"
            + "方向不一樣的：\(after1.count + 1) 筆 → \(after2.count) 筆（應該不變）\n"
            + "「得」的兩撇（斜的、頭尾相接）：\(after2.count + 2) 筆 → \(after3.count) 筆（應該不變）"
    }

    /// 一筆幾乎是直線的話回傳兩端（頁面座標）；minLength 以下不算
    static func straightEnds(_ stroke: PKStroke, minLength: CGFloat) -> (CGPoint, CGPoint)? {
        let pts = stroke.path.interpolatedPoints(by: .distance(2)).map { $0.location.applying(stroke.transform) }
        guard let a = pts.first, let b = pts.last else { return nil }
        let length = hypot(b.x - a.x, b.y - a.y)
        guard length >= minLength else { return nil }
        let deviation = pts.map { ShapeSnapper.distance($0, lineFrom: a, to: b) }.max() ?? 0
        return deviation <= max(2.5, 0.08 * length) ? (a, b) : nil
    }

    /// 剛畫的這一筆能不能接到某一條直線的延長線上：回傳那一條的位置和併好的整條（頁面座標）。
    /// 條件：剛畫的是直線、顏色一樣、兩端都在那條直線的延長線附近、碰到（或很接近）它的端點、真的往外延伸
    static func mergedLine(_ drawn: PKStroke, in strokes: [PKStroke], before count: Int) -> (index: Int, stroke: PKStroke)? {
        guard count > 0, let (p, q) = straightEnds(drawn, minLength: 4) else { return nil }
        // v12.17.9（使用者：寫「得」左邊的彳，兩撇被當成接筆併成一條）：只併接近水平的線（分數線），
        // 兩條都要在水平 ±6° 以內；斜的、直的筆畫一律不併
        let flat: CGFloat = 0.105                              // tan 6°
        guard abs(q.y - p.y) <= flat * abs(q.x - p.x) else { return nil }
        let color = drawn.ink.color.cgColor.components ?? []
        func sameColor(_ c: UIColor) -> Bool {
            let o = c.cgColor.components ?? []
            guard o.count == color.count else { return false }
            return zip(o, color).allSatisfy { abs($0 - $1) < 0.12 }
        }
        // v12.17.69：以前這一圈每次都把整頁的筆跡重新拿一次（最多 120 次），寫中文每一個橫畫都會跑，筆跡多就頓一下。
        // 現在整頁只拿一次，而且離得遠的（外框沒碰到）直接跳過，不用一點一點量
        let near = drawn.renderBounds.insetBy(dx: -30, dy: -30)
        for i in stride(from: min(count, strokes.count) - 1, through: max(0, count - 120), by: -1) {
            let old = strokes[i]
            guard old.renderBounds.intersects(near),
                  !isHighlighter(old), old.ink.inkType == drawn.ink.inkType, sameColor(old.ink.color),
                  let (a, b) = straightEnds(old, minLength: 10) else { continue }
            let len = hypot(b.x - a.x, b.y - a.y)
            let ux = (b.x - a.x) / len, uy = (b.y - a.y) / len
            guard abs(uy) <= flat, len >= 15 else { continue }  // 原本那條也要是水平、不能太短（字裡的短橫）
            func along(_ r: CGPoint) -> CGFloat { (r.x - a.x) * ux + (r.y - a.y) * uy }
            func side(_ r: CGPoint) -> CGFloat { (r.x - a.x) * uy - (r.y - a.y) * ux }
            let width = old.path.isEmpty ? 3 : old.path[old.path.count / 2].size.width
            let tolerance = max(5, width * 1.2)
            guard abs(side(p)) <= tolerance, abs(side(q)) <= tolerance * 1.5 else { continue }
            let t1 = along(p), t2 = along(q)
            let lo = min(t1, t2), hi = max(t1, t2)
            let gap = max(lo - len, -hi)                     // > 0：兩條沒碰到，中間空多少
            guard gap <= 8 else { continue }
            guard hi > len + 3 || lo < -3 else { continue }  // 要真的往外延伸（畫在原本那條上面不算）
            let tilt = abs(side(q) - side(p)) / max(hi - lo, 1)
            guard tilt < 0.2 else { continue }               // 方向差不多（約 11° 以內）
            let start = min(0, lo), end = max(len, hi)
            let A = CGPoint(x: a.x + ux * start, y: a.y + uy * start)
            let B = CGPoint(x: a.x + ux * end, y: a.y + uy * end)
            let stroke = ShapeSnapper.makeStroke(points: ShapeSnapper.linePoints(A, B), ink: old.ink, template: old, width: 4)
            return (i, InkDash.of(old).apply(stroke))          // 虛線接長了還是虛線（v12.18.0）
        }
        return nil
    }

    /// 停筆的設定（「⋯ → 停筆」或首頁的設定）：這本筆記本有自己的設定就用它，沒有用共用的
    private func snapOn(_ item: SnapSettings.Item) -> Bool {
        SnapSettings.value(item, notebook: model.meta.id)
    }


}

/// 筆記本最外層的上下捲動（v12.16.2）：Pencil 寫字時手掌碰到不要捲
final class PalmScrollView: UIScrollView {
    weak var host: NotebookView?

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g === panGestureRecognizer, ImageTextOverlay.wantsDrag(g) || BoxReel.wants(g) { return false }   // 在圖上的字按住再拖＝選字；在方塊裡滑（v12.17.74）
        return super.gestureRecognizerShouldBegin(g)       // v12.16.4：捲動不再因為 Pencil 擋住
    }
}

/// 拖到畫面邊緣會自動捲動、換到旁頁的東西：套索的選取框、選取中的圖片（v12.16.2）
@MainActor
protocol EdgeDragging: AnyObject {
    var pageView: NotePageView? { get }
    func scrolled(by dy: CGFloat)
    func scrolledSideways(by dx: CGFloat)
    func prepareForRelayout()
}

/// 拖區塊時的自動捲動（v12.17.63）：捲了之後讓截圖跟著手指
@MainActor
final class FrameDragScroller: EdgeDragging {
    private weak var host: NotebookView?
    weak var pageView: NotePageView?
    init(host: NotebookView, pageView: NotePageView) {
        self.host = host
        self.pageView = pageView
    }
    func scrolled(by dy: CGFloat) { host?.frameDragFollowScroll() }
    func scrolledSideways(by dx: CGFloat) { host?.frameDragFollowScroll() }
    func prepareForRelayout() {}
}

// MARK: - 從外面拖進來（v12.17.2，使用者：在 Mac 上用通用控制把 PDF 拖進白板）
// 白板：PDF、Markdown、純文字 → 一本「家在這張白板裡」的筆記本，卡片放在放手的地方（跟「檔案」選的一樣）；圖片 → 貼在放手的地方
// 筆記本：圖片 → 貼在放手的地方；PDF → 問一下，插在目前這頁後面（每一頁 PDF 一張課本頁；這一步不能復原）

/// 拖進來的 HTML：幾種讀法的結果收在一起，都回來（或等太久）就交出去一次
@MainActor
final class DroppedWeb {
    private(set) var datas: [Data] = []
    private(set) var plain: String?
    private(set) var errors: [String] = []
    private var left: Int
    private var done: ((DroppedWeb) -> Void)?
    init(count: Int, done: @escaping (DroppedWeb) -> Void) {
        left = count
        self.done = done
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { self.finish() }
    }
    func add(data: Data? = nil, plain text: String? = nil, why: String? = nil) {
        if let data = data, !data.isEmpty { datas.append(data) }
        if let text = text { plain = text }
        if let why = why { errors.append(why) }
        left -= 1
        if left <= 0 { finish() }
    }
    private func finish() {
        let call = done
        done = nil
        call?(self)
    }
}

extension NotebookView: UIDropInteractionDelegate {
    private static var dropDocumentTypes: [UTType] { importableDocumentTypes }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        guard !readOnly, session.localDragSession == nil else { return false }   // App 裡面自己的拖曳不收
        let ids = ([UTType.image, UTType.html, UTType.movie] + Self.dropDocumentTypes).map { $0.identifier }
        return session.hasItemsConforming(toTypeIdentifiers: ids)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: .copy)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        receiveDropped(session.items.map { $0.itemProvider }, at: session.location(in: self))
    }

    /// 拖進來的每一樣東西：文件先存一份到暫存（系統給的檔案在回呼結束就會刪掉），回到主執行緒再放
    func receiveDropped(_ providers: [NSItemProvider], at point: CGPoint) {
        insertLocation = point
        // 影片（v12.17.80）：一放手就要跟系統拿檔案，讀好的排隊放
        let clips = providers.compactMap { p in Self.droppedMovieType(p).map { (p, $0) } }
        insertMovies(clips.map { Self.arrivingMovie($0.0, type: $0.1) }, at: point)
        let providers = providers.filter { Self.droppedMovieType($0) == nil }
        let docTypes = Self.dropDocumentTypes
        // 圖片最寬 10 格、文件的卡片 7 格：有圖片就隔 12 格，不然左右會疊到（v12.17.69；以前一律 8 格）
        let withImages = providers.contains { $0.canLoadObject(ofClass: UIImage.self) }
        for (i, provider) in providers.enumerated() {
            // 好幾樣一起拖進來：白板上一張一張往右排（一列 4 張），筆記本裡稍微錯開
            let stepX = isBoard ? PaperRenderer.gridUnit * (withImages ? 12 : 8) * scale : 40
            let stepY = isBoard ? PaperRenderer.gridUnit * 12.8 * scale : 40
            let p = CGPoint(x: point.x + CGFloat(i % 4) * stepX, y: point.y + CGFloat(i / 4) * stepY)
            // .html、.svg 檔 → HTML 卡片。v12.17.67（使用者：把 html 拖進白板說讀不進來）：Mac 的 Finder 拖檔案會多附一份「檔名」的純文字，
            // 以前看到 HTML＋純文字就當成網頁上選取的一段字 → 走文件匯入 → 失敗。現在每種都讀，讀到再判斷
            if let web = Self.droppedWebType(provider) {
                receiveDroppedWeb(provider, type: web, at: p)
                continue
            }
            let docType = provider.registeredTypeIdentifiers.first { id in
                guard let t = UTType(id) else { return false }
                return docTypes.contains { t.conforms(to: $0) } && !t.conforms(to: .image)
            }
            if let type = docType {
                let suggested = provider.suggestedName
                provider.loadFileRepresentation(forTypeIdentifier: type) { [weak self] url, _ in
                    let copy = url.flatMap { Self.keepDroppedFile($0, name: suggested) }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let self = self else { return }
                            if let copy = copy {
                                self.placeDroppedDocument(copy, at: p)
                            } else {
                                self.showMessage("exclamationmark.triangle", "這份文件讀不進來")
                            }
                        }
                    }
                }
            } else if provider.canLoadObject(ofClass: UIImage.self) {
                let png = provider.registeredTypeIdentifiers.contains { UTType($0)?.conforms(to: .png) == true }
                provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
                    // 縮小在這裡做（不是主執行緒；v12.17.69）
                    let image = (object as? UIImage).map { ImageDisplay.downscaled($0, maxSide: 2400, lossless: png) }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let self = self else { return }
                            if let image = image {
                                self.pasteImage(image, at: p)
                            } else {
                                self.showMessage("exclamationmark.triangle", "這張圖讀不進來")
                            }
                        }
                    }
                }
            }
        }
    }

    private static func droppedMovieType(_ provider: NSItemProvider) -> String? {
        let ids = provider.registeredTypeIdentifiers
        if ids.contains(where: { UTType($0)?.conforms(to: .image) == true }) { return nil }       // 原況照片：當照片
        if let id = ids.first(where: { UTType($0)?.conforms(to: .movie) == true }) { return id }
        guard let name = provider.suggestedName, Movies.isMovie(URL(fileURLWithPath: name)) else { return nil }
        return ids.first { UTType($0)?.conforms(to: .data) == true }
    }

    private static func arrivingMovie(_ provider: NSItemProvider, type: String) -> MovieSource {
        let (stream, out) = AsyncStream<Result<URL, MovieProblem>>.makeStream()
        let name = provider.suggestedName
        provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
            // 這個檔案回呼結束就會被系統刪掉：先抄到自己的暫存夾（同一顆硬碟，不會真的多佔一份）
            if let url = url {
                do { out.yield(.success(try MovieImporter.take(url, move: false, name: name))) } catch {
                    out.yield(.failure(MovieProblem(message: MovieImporter.words(error))))
                }
            } else {
                out.yield(.failure(MovieProblem(message: "系統沒有把影片交過來。" + (error?.localizedDescription ?? ""))))
            }
            out.finish()
        }
        return .arriving(stream)
    }

    /// 拖進來的是不是 HTML／SVG：回傳要讀哪一種型別
    private static func droppedWebType(_ provider: NSItemProvider) -> String? {
        let ids = provider.registeredTypeIdentifiers
        func first(_ type: UTType) -> String? { ids.first { UTType($0)?.conforms(to: type) == true } }
        if let id = first(.svg) ?? first(.html) { return id }
        // 只給了檔名、型別看不出來的（例如 public.data）
        guard let name = provider.suggestedName, HTMLCard.isFile(URL(fileURLWithPath: name)) else { return nil }
        return first(.text) ?? first(.data)
    }

    /// 內容、檔案、附帶的純文字一起讀，都回來了再決定（最多等 15 秒）
    private func receiveDroppedWeb(_ provider: NSItemProvider, type id: String, at p: CGPoint) {
        let ids = provider.registeredTypeIdentifiers
        let name = provider.suggestedName
        let plainID = ids.first { $0 != id && UTType($0)?.conforms(to: .plainText) == true }
        let got = DroppedWeb(count: plainID == nil ? 2 : 3) { [weak self] got in
            self?.placeDroppedWeb(got, name: name, types: ids, at: p)
        }
        provider.loadDataRepresentation(forTypeIdentifier: id) { data, error in
            let why = error?.localizedDescription
            DispatchQueue.main.async { MainActor.assumeIsolated { got.add(data: data, why: why) } }
        }
        provider.loadFileRepresentation(forTypeIdentifier: id) { url, error in
            let data = url.flatMap { try? Data(contentsOf: $0) }      // 這個檔案回呼結束就會被系統刪掉，要在這裡讀完
            let why = error?.localizedDescription
            DispatchQueue.main.async { MainActor.assumeIsolated { got.add(data: data, why: why) } }
        }
        if let plainID = plainID {
            provider.loadDataRepresentation(forTypeIdentifier: plainID) { data, _ in
                let text = data.flatMap { String(data: $0, encoding: .utf8) ?? String(data: $0, encoding: .utf16) }
                DispatchQueue.main.async { MainActor.assumeIsolated { got.add(plain: text) } }
            }
        }
    }

    private func placeDroppedWeb(_ got: DroppedWeb, name: String?, types: [String], at p: CGPoint) {
        let texts = got.datas.filter { $0.count < 4_000_000 }
            .compactMap { String(data: $0, encoding: .utf8) ?? String(data: $0, encoding: .utf16) }
        let source = texts.first { $0.contains("<") && $0.contains(">") }
        let plain = got.plain?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        PerfLog.drops.append("\(name ?? "沒有檔名")｜\(types.joined(separator: ", "))｜內容 \(got.datas.map { $0.count })｜文字 \(plain.count) 字｜\(got.errors.joined(separator: "；"))")
        if PerfLog.drops.count > 10 { PerfLog.drops.removeFirst() }
        // 附帶的純文字是檔名（或沒有）＝拖的是檔案；是一段內文＝從網頁、別的 App 拖一段選取的字
        let isFile = plain.isEmpty || name.map { HTMLCard.isFile(URL(fileURLWithPath: $0)) || $0 == plain } == true
            || (!plain.contains("\n") && plain.count < 1000 && [".html", ".htm", ".svg"].contains { plain.lowercased().hasSuffix($0) })
        if let source = source, isFile || source.contains("<script") {
            placeHTMLCard(HTMLCard.source(from: source) ?? source, at: p)
            return
        }
        if !isFile {                                              // 一段字：跟以前一樣當文字檔匯入
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("拖進來-" + UUID().uuidString, isDirectory: true)
            let title = name.flatMap { $0.isEmpty ? nil : $0.replacingOccurrences(of: "/", with: "-") } ?? "拖進來的文字"
            let file = folder.appendingPathComponent(title + ".txt")
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data(plain.utf8).write(to: file)
                placeDroppedDocument(file, at: p)
            } catch {
                showMessage("exclamationmark.triangle", "這段文字存不進去（iPad 空間不夠？）")
            }
            return
        }
        let big = got.datas.contains { $0.count >= 4_000_000 }
        showMessage("exclamationmark.triangle", "「\(name ?? "這個檔案")」讀不進來：" + (big ? "太大了（最多 4 MB）" : (got.errors.first ?? "系統沒有把內容交過來")))
    }

    /// 系統給的暫存檔複製一份到自己的暫存資料夾（保留原本的檔名，筆記本才會用它當名稱）
    nonisolated private static func keepDroppedFile(_ url: URL, name: String?) -> URL? {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("拖進來-" + UUID().uuidString, isDirectory: true)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            var fileName = url.lastPathComponent
            if let n = name, !n.isEmpty {
                fileName = (n as NSString).pathExtension.isEmpty ? n + "." + url.pathExtension : n
            }
            let target = folder.appendingPathComponent(fileName)
            try fm.copyItem(at: url, to: target)
            return target
        } catch {
            return nil
        }
    }

    private func placeDroppedDocument(_ url: URL, at p: CGPoint) {
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }   // 匯入完暫存的不要了
        if isBoard {
            guard let meta = model.importDocument?(url) else {
                showMessage("exclamationmark.triangle", "「\(url.lastPathComponent)」讀不進來")
                return
            }
            placeCard(for: meta, at: p)
            showMessage("doc.badge.plus", "已匯入「\(meta.title)」：點卡片選取，再按左上角打開")
            return
        }
        guard url.pathExtension.lowercased() == "pdf" else {
            showMessage("doc.text", "Markdown、文字檔請拖到白板（會變成一本筆記），筆記本裡只收 PDF 和圖片")
            return
        }
        guard let document = PDFDocument(url: url), document.pageCount > 0 else {
            showMessage("exclamationmark.triangle", "這份 PDF 打不開")
            return
        }
        let count = document.pageCount
        let at = min(focusRow + 1, model.notebook.rows.count)
        // PDF 要先存進筆記本的資料夾，問完再存（取消就不留檔）：先把暫存檔多複製一份給 alert 之後用
        guard let keep = Self.keepDroppedFile(url, name: url.lastPathComponent) else { return }
        let alert = UIAlertController(title: "插入「\(url.deletingPathExtension().lastPathComponent)」？",
                                      message: "\(count) 頁會插在第 \(at) 頁後面，每一頁 PDF 一張課本頁。這一步不能用「上一步」復原。",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in
            try? FileManager.default.removeItem(at: keep.deletingLastPathComponent())
        })
        alert.addAction(UIAlertAction(title: "插入", style: .default) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.insertDroppedPDF(keep, at: at)
                try? FileManager.default.removeItem(at: keep.deletingLastPathComponent())
            }
        })
        Presenter.present(alert)
    }

    /// PDF 存進這本的資料夾，每一頁變成一列（尺寸照 PDF；轉過的頁寬高對調）
    private func insertDroppedPDF(_ url: URL, at index: Int) {
        guard let file = Store.importPDF(from: url, notebook: model.meta.id),
              let document = PDFDocument(url: Store.pdfURL(file)) else {
            showMessage("exclamationmark.triangle", "PDF 存不進去（空間不夠？）")
            return
        }
        var rows: [PageRow] = []
        for i in 0 ..< document.pageCount {
            guard let page = document.page(at: i) else { continue }
            let box = page.bounds(for: .mediaBox)
            let rotated = page.rotation % 180 != 0
            var row = PageRow()
            row.pages = [NotePage(spec: PageSpec(width: rotated ? box.height : box.width, height: rotated ? box.width : box.height),
                                  pdf: PDFRef(file: file, index: i))]
            rows.append(row)
        }
        guard !rows.isEmpty else { return }
        _ = remoteInsertRows(rows, at: index, message: "插入了 \(rows.count) 頁：從第 \(index + 1) 頁開始")
    }
}


/// CADisplayLink 會一直抓著它的 target：隔一層，筆記本關掉才放得掉（v12.17.69）
@MainActor
private final class PageBuilderTarget: NSObject {
    private weak var view: NotebookView?
    init(_ view: NotebookView) { self.view = view }

    @objc func tick(_ link: CADisplayLink) {
        if let view = view { view.buildNextPage() } else { link.invalidate() }
    }
}

/// PKDrawing 交給背景畫圖用（只讀，不會被改）
struct DrawingBox: @unchecked Sendable {
    let drawing: PKDrawing
}

/// 頁面上的旗子（v12.17.38：記得是哪一個，點、拖才知道要動哪個；摸得到的範圍外擴一點）
final class PlaceFlagView: UIView {
    var markID: UUID?
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -8, dy: -8).contains(point)
    }
}
