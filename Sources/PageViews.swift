import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import PencilKit
import ObjectiveC
import PDFKit
import UniformTypeIdentifiers
import WebKit
import ImageIO

// PageViews.swift：頁面：PageRowView（一列）、NoteCanvas、NotePageView（一頁）、紙膠帶、紙張與封面的畫法、拉動新增的圓圈、PDF、匯出與縮圖
// （筆記 App 的一部分；版本號與檔案清單在 ContentView.swift 開頭）

// MARK: - 6. 一列：主頁 + 旁頁，左右滑動、往左右拉新增

final class PageRowView: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g === panGestureRecognizer, ImageTextOverlay.wantsDrag(g) || BoxReel.wants(g) { return false }   // 圖上的字按住再拖＝選字（v12.17.28）；在方塊裡滑（v12.17.74）
        return super.gestureRecognizerShouldBegin(g)
    }
    /// 開始打字時，系統會把游標捲進畫面。方塊排到一半（TextBoxView.relayout）算出來的游標位置是錯的，
    /// 白板第一次點進某個方塊打字就往旁邊跳一下（v12.17.52～.86）→ 排版中先記著，排好再看一次（TextBoxView.revealCaret）
    override func scrollRectToVisible(_ rect: CGRect, animated: Bool) {
        guard !TextBoxView.arranging else { TextBoxView.scrollLater = true; return }
        super.scrollRectToVisible(rect, animated: animated)
    }

    let rowID: UUID
    weak var host: NotebookView?
    var pages: [NotePage] = []                                     // 這一列的頁面資料（由左到右）
    private(set) var pageFrames: [CGRect] = []                     // 每一頁在這一列裡的位置
    private(set) var ranges: [(lo: CGFloat, hi: CGFloat)] = []   // 每一頁可停留的水平範圍
    var currentIndex = 0
    var mainIndex = 0

    private var dragStartX: CGFloat = 0
    private var dragStartIndex = 0
    private var pendingAdd = 0          // -1 = 左邊新增，+1 = 右邊新增
    private var startedAtLeftEnd = false
    private var startedAtRightEnd = false
    // 拉動新增旁頁的圓圈：真的在拉才建（v12.17.69；以前每一列先建兩個，716 頁的書一打開就先建 1432 個）
    private var leftPull: PullIndicator?
    private var rightPull: PullIndicator?

    init(rowID: UUID, host: NotebookView) {
        self.rowID = rowID
        self.host = host
        super.init(frame: .zero)
        delegate = self
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        alwaysBounceHorizontal = true
        alwaysBounceVertical = false
        scrollsToTop = false                         // 一排旁頁是左右捲的，點狀態列不要動它
        decelerationRate = .fast
        delaysContentTouches = false
        clipsToBounds = false
        panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
    }

    /// 更新拉動的圓圈；沒在拉、也還沒建過就什麼都不做
    private func showPull(left: Bool, progress: CGFloat) {
        if let have = left ? leftPull : rightPull {
            have.progress = progress
            return
        }
        guard progress > 0 else { return }
        let pull = PullIndicator(text: "新增旁頁", width: 100)
        if left { leftPull = pull } else { rightPull = pull }
        addSubview(pull)
        placePulls()
        pull.progress = progress
    }

    private func placePulls() {
        let midY = bounds.height / 2
        if let f = ranges.first { leftPull?.center = CGPoint(x: f.lo - 50, y: midY) }
        if let l = ranges.last { rightPull?.center = CGPoint(x: l.hi + bounds.width + 50, y: midY) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // 白板（v12.3）：這一列的左右捲動可以跟外層的上下捲動同時進行，斜著拖也可以。一般筆記本照舊（一次只捲一個方向）
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === panGestureRecognizer, let host = host, host.isBoard else { return false }
        return host.isOuterPan(other)
    }

    // 頁面上的選取框超出這一列時，超出的部分也要能點
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) { return true }
        return subviews.contains { $0 is NotePageView && $0.point(inside: convert(point, to: $0), with: event) }
    }

    /// 依頁面尺寸排版；已經載入的頁面視圖順便放到正確位置
    func layoutPages(scale s: CGFloat, margin m: CGFloat) {
        let viewWidth = bounds.width
        var x = m
        var newRanges: [(lo: CGFloat, hi: CGFloat)] = []
        var frames: [CGRect] = []
        for page in pages {
            let w = page.spec.width * s
            let h = page.spec.height * s
            let frame = CGRect(x: x, y: 0, width: w, height: h)
            frames.append(frame)
            if let pv = host?.loadedPageView(page.id) {
                pv.frame = frame
                PerfLog.measure("頁面重排") { pv.apply(scale: s) }
            }
            var lo = x - m
            var hi = x + w + m - viewWidth
            if lo > hi {                         // 頁面比畫面窄：置中
                let c = x + w / 2 - viewWidth / 2
                lo = c
                hi = c
            }
            newRanges.append((lo: lo, hi: hi))
            x += w + 2 * m
        }
        ranges = newRanges
        pageFrames = frames
        let contentWidth = x - m
        contentSize = CGSize(width: max(contentWidth, viewWidth), height: bounds.height)
        let leftInset = max(0, -(ranges.first?.lo ?? 0))
        let rightInset = max(0, (ranges.last?.hi ?? 0) + viewWidth - contentSize.width)
        contentInset = UIEdgeInsets(top: 0, left: leftInset, bottom: 0, right: rightInset)
        placePulls()
    }

    func offsetFor(_ index: Int, inPage: CGFloat) -> CGFloat {
        guard ranges.indices.contains(index) else { return 0 }
        let r = ranges[index]
        return min(max(r.lo + inPage, r.lo), r.hi)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        host?.rowScrollBegan()
        dragStartX = contentOffset.x
        dragStartIndex = currentIndex
        // 開始拖的時候，是否已經停在最左邊／最右邊那一張的邊緣
        startedAtLeftEnd = currentIndex == 0 && abs(contentOffset.x - (ranges.first?.lo ?? 0)) < 6
        startedAtRightEnd = currentIndex == ranges.count - 1 && abs(contentOffset.x - (ranges.last?.hi ?? 0)) < 6
        if host?.allowsPagePull == false {                     // 白板：往左、往右拉不新增旁頁
            startedAtLeftEnd = false
            startedAtRightEnd = false
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard let first = ranges.first, let last = ranges.last, let host = host else { return }
        let x = contentOffset.x
        showPull(left: true, progress: (isTracking && startedAtLeftEnd) ? (first.lo - x) / host.pullThreshold : 0)
        showPull(left: false, progress: (isTracking && startedAtRightEnd) ? (x - last.hi) / host.pullThreshold : 0)
        host.rowOffsetChanged(self)
        if isDragging || isDecelerating { host.rowDidScroll(self) }
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard let host = host, ranges.indices.contains(dragStartIndex),
              let first = ranges.first, let last = ranges.last else { return }
        let x = contentOffset.x
        let viewWidth = bounds.width
        pendingAdd = 0

        // 先停在最邊緣、再慢慢往外拉到圓圈跑滿 → 新增旁頁；一路甩過去不算
        let slowEnough = abs(velocity.x) < host.pullMaxVelocity
        if startedAtLeftEnd && slowEnough && first.lo - x >= host.pullThreshold {
            pendingAdd = -1
            targetContentOffset.pointee.x = first.lo
            return
        }
        if startedAtRightEnd && slowEnough && x - last.hi >= host.pullThreshold {
            pendingAdd = 1
            targetContentOffset.pointee.x = last.hi
            return
        }

        // 換頁：從頁面邊緣開始滑才換頁；放大時在頁面中間滑，只會在這一頁內移動
        let i = dragStartIndex
        let r = ranges[i]
        let proposed = targetContentOffset.pointee.x
        var newIndex = i
        var target = min(max(proposed, r.lo), r.hi)
        // 靈敏度：輕輕一撥（速度 0.12）或拖過畫面寬度的 7% 就換頁
        let startedAtLeftEdge = dragStartX <= r.lo + 8
        let startedAtRightEdge = dragStartX >= r.hi - 8
        let goLeft = (startedAtLeftEdge && (velocity.x < -0.12 || proposed < r.lo - viewWidth * 0.07))
            || x < r.lo - viewWidth * 0.25
        let goRight = (startedAtRightEdge && (velocity.x > 0.12 || proposed > r.hi + viewWidth * 0.07))
            || x > r.hi + viewWidth * 0.25
        if i > 0 && goLeft {
            newIndex = i - 1
            target = ranges[newIndex].hi
        } else if i < ranges.count - 1 && goRight {
            newIndex = i + 1
            target = ranges[newIndex].lo
        }
        targetContentOffset.pointee.x = target
        if newIndex != currentIndex {
            currentIndex = newIndex
            host.rowPageChanged(self)
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { host?.rowScrollEnded() }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { host?.rowScrollEnded() }
        guard pendingAdd != 0 else { return }
        let left = pendingAdd < 0
        pendingAdd = 0
        Task { @MainActor [weak self] in
            guard let self = self, let host = self.host else { return }
            host.addSidePage(rowID: self.rowID, left: left)
        }
    }
}


// MARK: - 7. 一張頁面：方格底 + 手寫層，自動存檔

/// 能寫字的畫布都要用這個：PencilKit 自己的復原紀錄一律忽略（筆跡被程式換掉時它會失效），改由筆記本統一記錄。
/// v12.17.85：便利貼的小畫布以前是系統原本的 PKCanvasView，每寫一筆系統就往筆記本的紀錄多登記一個自己的，
/// 按上一步會有一步什麼都沒變（v12.15.12 起就有；場景 inkback）
class QuietCanvas: PKCanvasView {
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    private static let ignoredUndo: UndoManager = {
        let manager = UndoManager()
        manager.disableUndoRegistration()
        return manager
    }()

    override var undoManager: UndoManager? { Self.ignoredUndo }
}

final class NoteCanvas: QuietCanvas {
    // PencilKit 自己的選單（插入空間、全選、貼上…）一律不要
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool { false }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        stripSystemMenus()
        // PencilKit 有些東西是之後才加上去的，晚一點再清一次
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.stripSystemMenus() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.stripSystemMenus() }
    }

    // 畫布只需要 Pencil：手指的觸碰不交給 PencilKit（它的選單是手指點出來的）
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        stripSystemMenus()
        let pencil = touches.filter { $0.type == .pencil }
        if !pencil.isEmpty { super.touchesBegan(pencil, with: event) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let pencil = touches.filter { $0.type == .pencil }
        if !pencil.isEmpty { super.touchesMoved(pencil, with: event) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let pencil = touches.filter { $0.type == .pencil }
        if !pencil.isEmpty { super.touchesEnded(pencil, with: event) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        let pencil = touches.filter { $0.type == .pencil }
        if !pencil.isEmpty { super.touchesCancelled(pencil, with: event) }
    }

    // PencilKit 之後才要加上的選單功能，直接擋掉
    override func addInteraction(_ interaction: UIInteraction) {
        if interaction is UIEditMenuInteraction || interaction is UIContextMenuInteraction { return }
        super.addInteraction(interaction)
    }

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g !== drawingGestureRecognizer, g is UITapGestureRecognizer || g is UILongPressGestureRecognizer {
            return false
        }
        return super.gestureRecognizerShouldBegin(g)
    }

    /// 畫布裡面（包含內部的子視圖）手指點一下、長按會跳出的選單都關掉；Pencil 書寫不受影響
    private func stripSystemMenus() {
        func walk(_ v: UIView) {
            for interaction in v.interactions
            where interaction is UIEditMenuInteraction || interaction is UIContextMenuInteraction {
                v.removeInteraction(interaction)
            }
            for g in v.gestureRecognizers ?? [] where g !== drawingGestureRecognizer {
                if g is UITapGestureRecognizer || g is UILongPressGestureRecognizer {
                    g.isEnabled = false
                } else if !(g is UIPanGestureRecognizer || g is UIPinchGestureRecognizer || g is UIHoverGestureRecognizer) {
                    g.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]   // 其他不明的手勢：手指不能觸發
                }
            }
            v.subviews.forEach(walk)
        }
        walk(self)
    }
}

/// 縮放時墊在畫布底下的筆跡圖（v12.17.85）：上、下、左、右四條拼起來，中間空著的那一塊就是畫布。
/// v12.8.7 以前用遮罩挖空，每一格都要另外算一次；之後改成另外做一張挖了洞的圖，可是每次捲動停下來畫布換了位置就要重做
/// （三千多像素高、30 幾 MB）。四條都指到同一張圖，換位置只要改四個框
private final class PinchInkView: UIView {
    private let strips = [CALayer(), CALayer(), CALayer(), CALayer()]

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        for l in strips { layer.addSublayer(l) }
    }
    required init?(coder: NSCoder) { nil }

    var image: CGImage? {
        didSet {
            guard image !== oldValue else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)              // 不然系統會自己淡入 0.25 秒
            for l in strips { l.contents = image }
            CATransaction.commit()
        }
    }

    /// region、hole 是頁面座標
    func layout(region r: CGRect, hole: CGRect?, scale s: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        frame = CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s)
        var parts = [r, CGRect.zero, CGRect.zero, CGRect.zero]
        if let h = hole?.intersection(r), !h.isNull, h.width > 0, h.height > 0 {
            parts = [CGRect(x: r.minX, y: r.minY, width: r.width, height: h.minY - r.minY),
                     CGRect(x: r.minX, y: h.maxY, width: r.width, height: r.maxY - h.maxY),
                     CGRect(x: r.minX, y: h.minY, width: h.minX - r.minX, height: h.height),
                     CGRect(x: h.maxX, y: h.minY, width: r.maxX - h.maxX, height: h.height)]
        }
        for (l, p) in zip(strips, parts) {
            l.isHidden = p.width <= 0 || p.height <= 0
            guard !l.isHidden, r.width > 0, r.height > 0 else { continue }
            l.frame = CGRect(x: (p.minX - r.minX) * s, y: (p.minY - r.minY) * s, width: p.width * s, height: p.height * s)
            l.contentsRect = CGRect(x: (p.minX - r.minX) / r.width, y: (p.minY - r.minY) / r.height,
                                    width: p.width / r.width, height: p.height / r.height)
        }
    }
}

final class NotePageView: UIView, PKCanvasViewDelegate {
    private(set) var page: NotePage
    private(set) var canvas = NoteCanvas()
    // PDF 頁有螢光筆的時候分兩層：下面那層用「相乘」疊在課本上（黑字不會被蓋淡），
    // 手寫（螢光筆以外）再畫一次在最上層、正常顯示，課本的字不會疊在你的字上面。
    // v12.17.69：沒有螢光筆的頁不用分（一張畫布、正常顯示，看起來一樣）。以前每張 PDF 頁都開兩張畫布，
    // 而且每寫一筆就把上面那層整張換掉，翻頁、寫字都要多花一倍
    private var inkOverlay: PKCanvasView?
    private var layered = false                        // 現在有沒有分兩層（沒分的時候上面那層藏著、不更新）
    private var syncedCount = 0                        // 上次對齊上面那層時，整頁有幾筆
    private var markerTool = false                     // 現在拿的是螢光筆
    private var inkUnchanged = false                   // 這次換掉的筆跡只動到螢光筆（移到最下面）：上面那層不用重畫
    weak var host: NotebookView?
    private let grid = GridView()
    private let pdfView = UIImageView()
    private var renderedPixelWidth: CGFloat = 0
    private var saveTask: Task<Void, Never>?
    private var dirty = false
    private(set) var strokeCountAtBegin = 0
    private(set) var committedDrawing = PKDrawing() { didSet { committedCount = nil } }   // 上一次登記復原時的筆跡
    private var committedCount: Int?                   // 上面那份有幾筆（數一次要把整頁的筆跡轉一遍，記起來不重數）
    private var silent = false
    private var toolActive = false                     // 筆正在紙上（一次擦好幾筆也只算一步）
    private var changedDuringTool = false
    private var inkBase: PKDrawing?                   // 這一筆開始寫的時候畫布上的筆跡（v12.15.7：檢查舊的筆跡有沒有被吃掉）
    private(set) var toolUses = 0                      // 下筆的次數（判斷變形後有沒有又寫了新的一筆）
    private(set) var loadMillis = 0                    // 打開這一頁時讀筆跡花了多久（v12.11.0：白板齒輪面板顯示，比較分區前後）

    /// 白板的大頁面（v12.5）：畫布、格線只蓋住這一塊（頁面座標），由筆記本畫面依捲動位置更新。
    /// PencilKit 的畫布跟整張白板一樣大的話會吃光記憶體（v12.3 只好限制白板大小和放大倍數）；
    /// 改成畫布只跟畫面附近一樣大，用畫布自己的捲動位置對到白板上的位置，座標換算跟以前一樣
    var canvasWindow: CGRect?
    /// 這一頁是白板的大頁面
    var isFlat: Bool { page.spec.flat == true }
    /// 筆正在紙上（這時候不要移動畫布）
    var isDrawing: Bool { toolActive }

    init(page: NotePage) {
        self.page = page
        super.init(frame: .zero)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = page.spec.flat == true ? 0 : 0.2       // 白板不畫陰影（整張白板的陰影很耗資源）
        if page.spec.flat == true {
            backgroundColor = PaperRenderer.background(page.paperStyle)   // 格線只畫畫面附近，其他地方用紙的底色
        }
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 2)
        if page.pdf != nil {
            pdfView.backgroundColor = .white
            pdfView.contentMode = .scaleToFill
            addSubview(pdfView)                 // PDF 頁：背景是課本內容
        } else {
            grid.paper = page.paperStyle
            grid.cover = page.cover
            grid.pageWidth = page.spec.width
            addSubview(grid)                    // 一般頁：紙張（或封面）
        }

        configureCanvas(canvas)
        let loadStart = CACurrentMediaTime()
        canvas.drawing = Store.loadDrawing(page.id)
        loadMillis = Int((CACurrentMediaTime() - loadStart) * 1000)
        committedDrawing = canvas.drawing
        canvas.delegate = self
        addSubview(canvas)
        syncOverlay()                                // PDF 頁有螢光筆才會分兩層
        syncImages(page.images ?? [])
        clipView.isUserInteractionEnabled = false
        addSubview(clipView)                         // 剪去白板的範圍（v12.15.1）：灰色虛線框（v12.15.3：每個框自己的顏色）
        clips = page.clips ?? []
        DispatchQueue.main.async { [weak self] in   // host 接上之後才知道要不要放 →、哪些框的圖已經在白板刪掉了
            guard let self else { return }
            if let host = self.host { self.clips = host.model.clips(of: self.page.id) }
            self.layoutClips()
        }
        linkView.isUserInteractionEnabled = false
        addSubview(linkView)                         // 文字方塊之間的連線（v12.13.0）：在筆跡上面、文字方塊下面
        links = page.links ?? []
        syncTexts(page.texts ?? [])
        syncTapes(page.tapes ?? [])
    }

    // MARK: 白板的區塊、圖釘（v12.7）

    private(set) var frameBodies: [UUID: BoardFrameBodyView] = [:]
    private(set) var frameTitles: [UUID: BoardFrameTitleView] = [:]
    private var frameHandle: BoardFrameHandleView?
    private(set) var pinViews: [UUID: BoardPinView] = [:]
    private var boardFrames: [BoardFrame] = []
    private var boardPins: [BoardPin] = []
    private(set) var selectedFrameID: UUID?
    private(set) var editingFrameID: UUID?             // 「編輯裡面」中的區塊（v12.17.63）
    private var hiddenMarks = Set<UUID>()              // 拖曳區塊時暫時藏起來的

    /// 依資料更新區塊、圖釘（新增、更新、移除）
    func syncBoardMarks(frames: [BoardFrame], pins: [BoardPin]) {
        boardFrames = frames
        boardPins = pins
        let frameIDs = Set(frames.map { $0.id })
        for (id, view) in frameBodies where !frameIDs.contains(id) {
            view.removeFromSuperview()
            frameBodies[id] = nil
        }
        for (id, view) in frameTitles where !frameIDs.contains(id) {
            view.removeFromSuperview()
            frameTitles[id] = nil
        }
        for f in frames {
            if frameBodies[f.id] == nil {
                let body = BoardFrameBodyView()
                insertSubview(body, aboveSubview: grid)               // 在筆跡、圖片下面
                frameBodies[f.id] = body
            }
            if frameTitles[f.id] == nil {
                let title = BoardFrameTitleView(frameID: f.id)
                title.host = host
                addSubview(title)                                     // 在筆跡上面（才點得到）
                frameTitles[f.id] = title
            }
            frameBodies[f.id]?.colorIndex = f.color
            frameBodies[f.id]?.fillColor = f.fillUIColor
            frameBodies[f.id]?.collapsed = f.isCollapsed
            frameTitles[f.id]?.configure(name: f.name, color: f.color, locked: f.isLocked, collapsed: f.isCollapsed)
        }
        let pinIDs = Set(pins.map { $0.id })
        for (id, view) in pinViews where !pinIDs.contains(id) {
            view.removeFromSuperview()
            pinViews[id] = nil
        }
        for p in pins {
            let view: BoardPinView
            if let existing = pinViews[p.id] {
                view = existing
            } else {
                view = BoardPinView(pinID: p.id)
                view.host = host
                addSubview(view)
                pinViews[p.id] = view
            }
            view.configure(p)
        }
        if let id = selectedFrameID, !frameIDs.contains(id) { selectedFrameID = nil }
        layoutBoardMarks()
    }

    /// 區塊、圖釘的位置（縮放、捲動、資料改了都要重排）。overrides：拖曳中暫時用的位置
    /// 拖曳圖釘時只移動那一顆（v12.9.7）；tip 是這個頁面視圖的座標
    func movePin(_ id: UUID, tip: CGPoint) {
        pinViews[id]?.place(tip: tip)
    }

    func layoutBoardMarks(overrides: [UUID: CGRect] = [:]) {
        let s = bounds.width / max(page.spec.width, 1)
        guard s > 0 else { return }
        for f in boardFrames {
            let r = overrides[f.id] ?? f.rect
            let body = CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s)
            if let view = frameBodies[f.id] {
                view.frame = body
                view.selected = f.id == selectedFrameID
                view.editing = f.id == editingFrameID
                view.isHidden = hiddenMarks.contains(f.id)
            }
            if let title = frameTitles[f.id] {
                // v12.17.8：縮小時標題不要被擠成「…」（以前最寬只到區塊在畫面上的寬度）
                let w = title.fittingWidth(max: max(body.width, 320))
                title.frame = CGRect(x: body.minX, y: body.minY - 34, width: w, height: 30)
                title.isHidden = hiddenMarks.contains(f.id)
                bringSubviewToFront(title)
            }
        }
        for p in boardPins {
            guard let view = pinViews[p.id] else { continue }
            view.place(tip: overrides[p.id].map { CGPoint(x: $0.minX * s, y: $0.minY * s) } ?? CGPoint(x: p.x * s, y: p.y * s))
            view.isHidden = p.isHidden || hiddenMarks.contains(p.id)
            bringSubviewToFront(view)
        }
        // 選取中的區塊：右下角的把手
        if let id = selectedFrameID, let f = boardFrames.first(where: { $0.id == id }), !hiddenMarks.contains(id) {
            let r = overrides[id] ?? f.rect
            if frameHandle?.frameID != id {
                frameHandle?.removeFromSuperview()
                let handle = BoardFrameHandleView(frameID: id)
                handle.host = host
                addSubview(handle)
                frameHandle = handle
            }
            frameHandle?.center = CGPoint(x: r.maxX * s, y: r.maxY * s)
            if let handle = frameHandle { bringSubviewToFront(handle) }
        } else {
            frameHandle?.removeFromSuperview()
            frameHandle = nil
        }
    }

    func setSelectedFrame(_ id: UUID?) {
        selectedFrameID = id
        layoutBoardMarks()
    }

    func setEditingFrame(_ id: UUID?) {
        editingFrameID = id
        layoutBoardMarks()
    }

    /// 拖曳區塊時：暫時藏起來的區塊、圖釘
    func setHiddenMarks(_ ids: Set<UUID>) {
        hiddenMarks = ids
        layoutBoardMarks()
    }

    // MARK: 紙膠帶

    private(set) var tapeViews: [UUID: TapeView] = [:]

    func syncTapes(_ tapes: [TapeBox]) {
        let ids = Set(tapes.map { $0.id })
        for (id, view) in tapeViews where !ids.contains(id) {
            view.removeFromSuperview()
            tapeViews[id] = nil
        }
        for t in tapes {
            let view: TapeView
            if let existing = tapeViews[t.id] {
                view = existing
            } else {
                view = TapeView()
                tapeViews[t.id] = view
                addSubview(view)
            }
            view.box = t
            view.revealed = host?.isTapeRevealed(t.id) ?? false
            bringSubviewToFront(view)                    // 蓋在筆跡、圖片、文字上面
        }
        layoutTapes()
        for case let editor as SelectionEditorView in subviews { bringSubviewToFront(editor) }
        for case let editor as ImageEditorView in subviews { bringSubviewToFront(editor) }
    }

    func layoutTapes() {
        let s = bounds.width / max(page.spec.width, 1)
        guard s > 0 else { return }
        for view in tapeViews.values {
            let t = view.box
            view.frame = CGRect(x: t.x * s, y: t.y * s, width: t.width * s, height: t.height * s)
        }
    }

    /// 打開、遮住的狀態（記在筆記本畫面，不存檔：每次打開筆記本都是遮住的）
    func refreshTapeStates() {
        for (id, view) in tapeViews { view.revealed = host?.isTapeRevealed(id) ?? false }
    }

    // MARK: 圖片

    private(set) var imageViews: [UUID: UIImageView] = [:]
    private var imageBoxes: [UUID: ImageBox] = [:]
    private(set) var decodedSize: [UUID: Int] = [:]          // 每張圖現在解碼到多大（v12.17.16）

    /// 頁面座標 1 點在螢幕上是幾個像素（含白板、筆記本的縮放和 Retina）；還沒放上畫面就 nil
    func screenPixelFactor() -> CGFloat? {
        guard let w = window, bounds.width > 0, page.spec.width > 0 else { return nil }
        let r = convert(bounds, to: nil)
        guard r.width > 0 else { return nil }
        return r.width / page.spec.width * w.screen.scale
    }

    /// 圖上的字（v12.17.22）：看得到的圖蓋一層透明的選字層（ImageText.swift）
    private var textOverlays: [UUID: ImageTextOverlay] = [:]

    private func syncOverlay(_ o: ImageTextOverlay, to view: UIImageView) {
        o.transform = .identity
        o.bounds = view.bounds
        o.center = view.center
        o.transform = view.transform
        o.isHidden = view.isHidden
    }

    private func ensureTextOverlay(_ box: ImageBox, view: UIImageView) {
        guard textOverlays[box.id] == nil, !box.isMini, box.isPlain else { return }
        let o = ImageTextOverlay()
        o.file = box.file
        textOverlays[box.id] = o
        // 放在畫布（和畫布上面那層）上面、文字方塊和選取框底下
        insertSubview(o, aboveSubview: inkOverlay ?? canvas)
        syncOverlay(o, to: view)
        let url = Store.imagesDir(page.id).appendingPathComponent(box.file)
        ImageTextCache.analysis(file: box.file, url: url) { [weak o] analysis in
            guard let o = o, let analysis = analysis else { return }
            o.interaction.analysis = analysis
            o.interaction.preferredInteractionTypes = .textSelection
            o.interaction.isSupplementaryInterfaceHidden = true
        }
    }

    /// 縮放放手後、白板捲到別的地方時：看得到的圖照現在的大小重新解碼（舊的那張先留著，不閃）
    /// v12.17.46（使用者：圖多的白板縮放、移動都卡）：
    /// - 以前「縮小不降」：放大看過的圖一直留著 3072、4096 像素的大圖（一張 20～40 MB），165 張的白板逛一圈就好幾 GB，
    ///   記憶體一緊，畫面就卡、最後閃退。現在離畫面遠的降到 512；看得到但已經縮很小的（大了 4 倍以上）也降
    /// - 以前每張看得到的圖都先用 Vision 找字（長按選字用），開白板後背景一直在跑、跟畫面搶顯示卡；
    ///   現在長按時才找（第一次長按會等一下）
    static var adaptiveImages = true
    func refreshImageResolution() {
        guard let f = screenPixelFactor() else { return }
        let seen = convert(window?.bounds ?? .zero, from: nil).insetBy(dx: -200, dy: -200)
        let far = seen.insetBy(dx: -seen.width, dy: -seen.height)
        let adaptive = Self.adaptiveImages
        for (id, box) in imageBoxes {
            guard let view = imageViews[id] else { continue }
            let have = decodedSize[id] ?? 0
            let parked = isParked(id)
            if !parked, view.frame.intersects(seen) {
                if !adaptive, !box.isMini, box.isPlain {
                    ImageGlyphCache.read(file: box.file, url: Store.imagesDir(page.id).appendingPathComponent(box.file))
                }
                let size = ImageDisplay.pixelSize(box, factor: f)
                if size > have || (adaptive && have >= size * 4) {
                    ImageDisplay.show(box, pageID: page.id, in: view, size: size)
                    decodedSize[id] = size
                }
            } else if adaptive, have > 512, parked || !view.frame.intersects(far) {
                ImageDisplay.show(box, pageID: page.id, in: view, size: 512)
                decodedSize[id] = 512
            }
        }
    }

    /// 自動測試：現在所有圖片解碼後一共多大（MB）、幾張是 2048 像素以上
    func decodedImageStats() -> (mb: Int, big: Int) {
        var bytes = 0, big = 0
        for v in imageViews.values {
            guard let cg = v.image?.cgImage else { continue }
            bytes += cg.bytesPerRow * cg.height
            if max(cg.width, cg.height) >= 2048 { big += 1 }
        }
        return (bytes / 1_048_576, big)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            DispatchQueue.main.async { [weak self] in self?.refreshImageResolution() }
        }
    }

    /// 依資料更新這一頁的圖片（新增、更新、移除、上下層）
    func syncImages(_ given: [ImageBox]) {
        var boxes = given
        ImageBox.fitGroupMinis(&boxes)                       // 整組縮成的小圖（v12.17.85）
        let ids = Set(boxes.map { $0.id })
        for (id, view) in imageViews where !ids.contains(id) {
            view.removeFromSuperview()
            imageViews[id] = nil
            imageBoxes[id] = nil
            parkedImages.remove(id)
            textOverlays[id]?.removeFromSuperview()
            textOverlays[id] = nil
        }
        for box in boxes {
            let view: UIImageView
            if let existing = imageViews[box.id] {
                view = existing
                // 換了圖檔（裁剪、復原裁剪；v12.15.1）：重新讀圖
                // v12.17.12：放大（吸附成同寬、拉大）後要的解析度變大：用原圖重新解碼，不然會糊
                let size = ImageDisplay.pixelSize(box, factor: screenPixelFactor())
                if let old = imageBoxes[box.id], old.file != box.file || size > (decodedSize[box.id] ?? 0) {
                    ImageDisplay.show(box, pageID: page.id, in: view, size: size)
                    decodedSize[box.id] = size
                }
            } else {
                view = UIImageView()
                view.isUserInteractionEnabled = false        // 不攔觸控：Pencil 照常可以在圖片上寫
                view.contentMode = .scaleToFill
                let size = ImageDisplay.pixelSize(box, factor: screenPixelFactor())
                ImageDisplay.show(box, pageID: page.id, in: view, size: size)   // v12.17.7：背景解碼、照顯示大小縮小
                decodedSize[box.id] = size
                imageViews[box.id] = view
            }
            let layerChanged = imageBoxes[box.id]?.above != box.above || view.superview == nil
            imageBoxes[box.id] = box
            if layerChanged {
                view.removeFromSuperview()
                if box.above {
                    insertSubview(view, aboveSubview: inkOverlay ?? canvas)
                } else {
                    insertSubview(view, belowSubview: canvas)
                }
            }
            placeImage(view, box)
            view.isHidden = foldHidden.contains(box.id)      // 心智圖收起來的分支（v12.16.0）
            if let o = textOverlays[box.id] {
                if o.file != box.file || box.isMini || !box.isPlain {
                    o.removeFromSuperview()
                    textOverlays[box.id] = nil
                } else {
                    syncOverlay(o, to: view)
                }
            }
        }
        layoutLinks()                                    // 接在圖片上的線（v12.15.1）
    }

    /// 只更新位置大小（拖曳中用，不寫檔）
    func layoutImage(_ box: ImageBox) {
        guard let view = imageViews[box.id] else { return }
        imageBoxes[box.id] = box
        placeImage(view, box)
        if links.contains(where: { $0.from == box.id || $0.to == box.id }) { layoutLinks() }   // 接在圖片上的線跟著動
    }

    /// 線的兩頭：文字方塊或圖片（卡片）的外框（頁面座標）
    func linkEndRect(_ id: UUID) -> CGRect? {
        if let tv = textViews[id] { return tv.linkRect }
        if let b = imageBoxes[id] { return b.isMini ? b.miniRect : CGRect(x: b.x, y: b.y, width: b.width, height: b.height) }
        return nil
    }

    // 離畫面很遠的圖（v12.17.76，使用者的微積分白板 258 張圖，縮放放手停 0.1 秒）：以前每次縮放全部重新擺一次。
    // 現在遠的先藏起來（透明）、不擺，畫面移過去、縮小到看得到了再擺
    static var cullImages = true                          // 自動測試會關掉比較快慢
    private var parkedImages = Set<UUID>()
    /// 這張圖現在沒有擺在對的位置（離畫面很遠）：點圖片、換清楚度的時候不能看它的 frame
    func isParked(_ id: UUID) -> Bool { parkedImages.contains(id) }

    private func park(_ id: UUID, _ view: UIImageView) {
        if parkedImages.insert(id).inserted { view.alpha = 0 }
    }

    /// 遠的圖有進到 area（頁面座標）的，擺回去；nil＝全部
    func unparkImages(in area: CGRect? = nil) {
        guard !parkedImages.isEmpty else { return }
        for id in parkedImages {
            guard let view = imageViews[id], let box = imageBoxes[id] else { parkedImages.remove(id); continue }
            if area?.intersects(SelectionEditorView.imageBounds(of: box)) ?? true { placeImage(view, box) }
        }
    }

    /// 這一塊（頁面座標）裡先藏起來的圖和方塊通通拿出來；有拿出來的回 true
    func showFar(in area: CGRect) -> Bool {
        let before = parkedImages.count
        unparkImages(in: area)
        var some = parkedImages.count != before
        for v in textViews.values where v.alpha == 0 && area.intersects(v.approxPageRect) {
            v.conceal(false)
            some = true
        }
        return some
    }

    private func placeImage(_ view: UIImageView, _ box: ImageBox) {
        let s = bounds.width / max(page.spec.width, 1)
        guard s > 0 else { return }
        if parkedImages.remove(box.id) != nil { view.alpha = 1 }
        if view.transform != .identity { view.transform = .identity }
        let badgeTag = 4242
        if box.isMini {
            // 縮成小圖（v12.8.3）：圓角、白框、右下角一個放大的小記號；點了彈出大圖
            let r = box.miniRect
            view.bounds = CGRect(x: 0, y: 0, width: r.width * s, height: r.height * s)
            view.center = CGPoint(x: r.midX * s, y: r.midY * s)
            let part = box.miniPart != nil                    // 整組縮成一張（v12.17.85）：一塊一塊接起來，不要各自圓角、白框
            view.layer.cornerRadius = part ? 0 : min(8, r.width * s * 0.15)
            view.layer.borderWidth = part ? 0 : 1.5
            view.layer.borderColor = UIColor(white: 1, alpha: 0.85).cgColor
            view.clipsToBounds = true
            if part, box.miniPart?.mark != true { view.viewWithTag(badgeTag)?.removeFromSuperview(); return }
            let badge = (view.viewWithTag(badgeTag) as? UIImageView) ?? UIImageView()
            if badge.superview == nil {
                badge.tag = badgeTag
                badge.image = UIImage(systemName: "arrow.up.left.and.arrow.down.right.circle.fill")
                badge.tintColor = UIColor.white
                badge.backgroundColor = UIColor(white: 0, alpha: 0.45)
                badge.layer.cornerRadius = 8
                badge.clipsToBounds = true
                view.addSubview(badge)
            }
            let side = min(16, view.bounds.width * 0.4, max(view.bounds.height - 4, 4))
            badge.frame = CGRect(x: view.bounds.width - side - 2, y: view.bounds.height - side - 2, width: side, height: side)
            badge.layer.cornerRadius = side / 2
            return
        }
        if view.clipsToBounds {                                // 剛剛還是小圖：拿掉小圖的樣子
            view.viewWithTag(badgeTag)?.removeFromSuperview()
            view.layer.cornerRadius = 0
            view.layer.borderWidth = 0
            view.clipsToBounds = false
        }
        view.bounds = CGRect(x: 0, y: 0, width: box.width * s, height: box.height * s)
        view.center = CGPoint(x: (box.x + box.width / 2) * s, y: (box.y + box.height / 2) * s)
        if box.rotation != 0 { view.transform = CGAffineTransform(rotationAngle: box.rotation) }
    }

    /// 變更範本：換紙張或封面
    func updatePaper(_ newPage: NotePage) {
        page.paper = newPage.paper
        page.cover = newPage.cover
        grid.paper = page.paperStyle
        grid.cover = page.cover
        if isFlat { backgroundColor = PaperRenderer.background(page.paperStyle) }   // 白板換底色（v12.8）
        let s = bounds.width / max(page.spec.width, 1)
        for v in textViews.values where v.box.back != nil && s > 0 { v.apply(scale: s) }               // 方塊的底跟著紙（v12.17.78）
    }

    // MARK: 文字方塊

    private(set) var textViews: [UUID: TextBoxView] = [:]

    /// 依資料更新這一頁的文字方塊（新增、更新、移除）
    /// 便利貼的小畫布跟著頁面換筆、停用（v12.15.12）
    func syncStickyInk() {
        for view in textViews.values where view.box.sticky == true {
            view.inkTool = canvas.tool
            view.inkEnabled = canvas.drawingGestureRecognizer.isEnabled
        }
    }

    func syncTexts(_ texts: [TextBox]) {
        let ids = Set(texts.map { $0.id })
        for (id, view) in textViews where !ids.contains(id) {
            view.removeFromSuperview()
            textViews[id] = nil
        }
        let s = bounds.width / max(page.spec.width, 1)
        linkLayoutPaused = true
        for t in texts {
            if let view = textViews[t.id] {
                if view.box != t {
                    view.setTie(t.tie)
                    if view.box != t { view.update(t) }
                }
            } else {
                let view = TextBoxView(box: t, pageID: page.id, pageWidth: page.spec.width,
                                       pageHeight: page.spec.height)
                view.wrapWidth = textWrapWidth(page.spec)            // 白板：換行的寬度不照整張白板算
                view.sizeFactor = pageScaleFactor(page.spec)
                view.distant = isFarText(CGRect(x: t.x, y: t.y, width: max(t.fixedWidth ?? t.width, 40), height: 400))
                view.onRelayout = { [weak self] in self?.layoutLinks() }
                view.plate = { [weak self] b in self.flatMap { PaperRenderer.plate(b, page: $0.page) } }
                view.onTall = { [weak self, weak view] in
                    guard let view = view else { return }
                    self?.host?.adoptTallStyle(view)
                }
                view.inkTool = canvas.tool                            // 便利貼的手寫跟頁面用同一支筆（v12.15.12）
                view.inkEnabled = canvas.drawingGestureRecognizer.isEnabled
                view.onInk = { [weak self, weak view] _ in
                    guard let self = self, let view = view else { return }
                    self.host?.stickyInkChanged(view)
                }
                if let editor = subviews.first(where: { $0 is SelectionEditorView }) {
                    insertSubview(view, belowSubview: editor)
                } else {
                    addSubview(view)
                }
                textViews[t.id] = view
                if s > 0 { view.apply(scale: s) }
            }
        }
        if isFlat, s > 0 { refreshStaleTexts(scale: s) }       // 搬到畫面附近的（例如 Claude 改位置）排好；搬遠的放掉圖
        linkLayoutPaused = false
        markLinked()
        applyFolds()                                           // 心智圖收起來的分支（v12.16.0）
    }

    // MARK: 剪去白板的範圍（v12.15.1）

    private let clipView = UIView()
    private var clipLayers: [UUID: CAShapeLayer] = [:]
    private(set) var clips: [PageClip] = []
    private(set) var selectedClipID: UUID?               // 點了的框（v12.15.3：點一下才出現 → 和顏色）
    private var clipButtons: [UIButton] = []
    private var clipButtonsFor: PageClip?                // 按鈕是為哪個框做的（一樣的話只移位置，不重做：選單開著時不會被關掉）
    static let clipButtonTag = 4343

    /// 框可以選的顏色（nil＝灰色）
    static let clipColors: [(String, UInt32?)] = [("灰色", nil), ("紅色", 0xE0584F), ("橘色", 0xEE9A3A), ("黃色", 0xE8C43A),
                                                   ("綠色", 0x5BB36A), ("藍色", 0x4A8FE0), ("紫色", 0x9B6BD6)]

    static func clipColor(_ rgb: UInt32?) -> UIColor {
        guard let rgb else { return UIColor.systemGray }
        return UIColor(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                       blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }

    func syncClips(_ list: [PageClip]) {
        clips = list
        if let id = selectedClipID, !list.contains(where: { $0.id == id }) { selectedClipID = nil }
        layoutClips()
    }

    /// 頁面座標的這一點落在哪個框裡（後畫的在上面）
    func clip(atPagePoint q: CGPoint) -> PageClip? {
        clips.last(where: { $0.rect.insetBy(dx: -4, dy: -4).contains(q) })
    }

    func selectClip(_ id: UUID?) {
        guard selectedClipID != id else { return }
        selectedClipID = id
        layoutClips()
    }

    private func layoutClips() {
        let s = bounds.width / max(page.spec.width, 1)
        guard s > 0 else { return }
        clipView.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var alive = Set<UUID>()
        for clip in clips {
            alive.insert(clip.id)
            let layer: CAShapeLayer
            if let existing = clipLayers[clip.id] {
                layer = existing
            } else {
                layer = CAShapeLayer()
                layer.lineDashPattern = [6, 4]
                clipView.layer.addSublayer(layer)
                clipLayers[clip.id] = layer
            }
            let color = Self.clipColor(clip.rgb)
            let selected = clip.id == selectedClipID
            let r = clip.rect
            layer.path = UIBezierPath(rect: CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s)).cgPath
            layer.strokeColor = color.cgColor
            layer.fillColor = color.withAlphaComponent(selected ? 0.16 : 0.08).cgColor
            layer.lineWidth = selected ? 2.5 : 1.5
        }
        for (id, layer) in clipLayers where !alive.contains(id) {
            layer.removeFromSuperlayer()
            clipLayers[id] = nil
        }
        CATransaction.commit()
        // 選了的框：右下角 → （在白板的浮動視窗裡：白板跳到那張圖）和 ● 顏色（v12.15.3，使用者要求：點了框才出現）
        let chosen = selectedClipID.flatMap { id in clips.first(where: { $0.id == id }) }
        if chosen == nil || chosen != clipButtonsFor {
            for button in clipButtons { button.removeFromSuperview() }
            clipButtons = []
            clipButtonsFor = nil
        }
        guard let clip = chosen else { return }
        let id = clip.id
        let r = clip.rect
        var x = r.maxX * s - 30
        let y = r.maxY * s - 30
        if !clipButtons.isEmpty {
            for button in clipButtons {
                button.frame = CGRect(x: x, y: y, width: 26, height: 26)
                bringSubviewToFront(button)
                x -= 32
            }
            return
        }
        clipButtonsFor = clip
        if host?.model.revealOnBoard != nil, let imageID = clip.imageID {
            let button = clipButton("arrow.right")
            button.addAction(UIAction { [weak self] _ in
                self?.selectClip(nil)
                self?.host?.model.revealOnBoard?(imageID)
            }, for: .touchUpInside)
            button.frame = CGRect(x: x, y: y, width: 26, height: 26)
            x -= 32
        }
        let paint = clipButton("paintpalette.fill")
        let pageID = page.id
        var items: [UIMenuElement] = Self.clipColors.map { name, rgb in
            UIAction(title: name, image: UIImage(systemName: "circle.fill")?
                        .withTintColor(Self.clipColor(rgb), renderingMode: .alwaysOriginal),
                     state: clip.rgb == rgb ? .on : .off) { [weak self] _ in
                self?.host?.setClipColor(id, rgb: rgb, pageID: pageID)
            }
        }
        items.append(UIMenu(options: .displayInline, children: [
            UIAction(title: "拿掉這個框", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.host?.removeClipMark(id, pageID: pageID)
            }
        ]))
        paint.menu = UIMenu(children: items)
        paint.showsMenuAsPrimaryAction = true
        paint.frame = CGRect(x: x, y: y, width: 26, height: 26)
    }

    private func clipButton(_ symbol: String) -> UIButton {
        let button = UIButton(type: .system)
        button.tag = Self.clipButtonTag
        button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold)),
                        for: .normal)
        button.tintColor = UIColor.white
        button.backgroundColor = UIColor(white: 0.35, alpha: 0.92)
        button.layer.cornerRadius = 13
        addSubview(button)
        bringSubviewToFront(button)
        clipButtons.append(button)
        return button
    }

    // MARK: 文字方塊之間的連線（v12.13.0；TextLinks.swift）

    private let linkView = UIView()
    private(set) var links: [BoxLink] = []
    private var linkLayers: [UUID: CAShapeLayer] = [:]
    private let linkPreview = CAShapeLayer()
    private var linkLayoutPaused = false             // 一次改很多個方塊時先不要每個都重畫
    private var linkPaths: [UUID: CGPath] = [:]      // 每一條線目前的樣子（這個視圖的座標；判斷點到哪一條用）
    /// 每一條線上次畫的樣子（v12.17.85）
    private struct LinkLook: Equatable {
        let path: CGPath
        let scale: CGFloat
        let color: UIColor
        let width: Double?
        let dash: Bool, chosen: Bool
    }
    private var linkLooks: [UUID: LinkLook] = [:]
    static var keepLinks = true                      // 自動測試會關掉比較
    private(set) var laidLinks: [UUID: LaidLink] = [:]   // 排好的線（主幹、字的位置；v12.17.20）
    private var linkLabels: [String: UILabel] = [:]   // 線上的字："線id"＝自己的、"線id-t"＝主幹的

    /// 點到線上的字（p：這個視圖的座標）→ 哪一條線、是不是主幹的字
    func linkLabelHit(at p: CGPoint) -> (BoxLink, Bool)? {
        for link in links.reversed() {
            guard let laid = laidLinks[link.id] else { continue }
            if let r = laid.label, r.insetBy(dx: -6, dy: -6).contains(p) { return (link, false) }
            if let r = laid.trunkLabel, r.insetBy(dx: -6, dy: -6).contains(p) { return (link, true) }
        }
        return nil
    }
    var selectedLink: UUID? {                        // 選取中的線：外面一圈藍色的光
        didSet { if selectedLink != oldValue { layoutLinks() } }
    }

    /// 點到哪一條線（p：這個視圖的座標）；線很細，旁邊 14 點以內都算
    func linkHit(at p: CGPoint) -> BoxLink? {
        for link in links.reversed() {
            guard let path = linkPaths[link.id] else { continue }
            let fat = path.copy(strokingWithWidth: 28, lineCap: .round, lineJoin: .round, miterLimit: 2)
            if fat.contains(p) { return link }
        }
        return nil
    }

    func syncLinks(_ list: [BoxLink]) {
        links = list
        markLinked()
        applyFolds()
    }

    // MARK: 心智圖的折疊（v12.16.0；TextLinks.swift 的 MindFold）
    // 收起來的方塊旁邊：橘色圓圈寫藏了幾個，點了展開。選取一個有連線的方塊時，那一整棵樹有分支的方塊旁邊多一個「−」，點了收起來。
    // 兩種圓圈都可以長按：只展開到第 1、2、3 層／全部展開

    private(set) var foldHidden: Set<UUID> = []
    var shownLinkCount: Int { linkLayers.count }             // 自動測試用：畫出來幾條線
    /// 要顯示「−」的方塊（選取中的方塊連著的那一整棵樹；NotebookView 設）
    var foldHandles: Set<UUID> = [] {
        didSet { if foldHandles != oldValue { layoutFoldButtons() } }
    }
    /// 選取中的那一個方塊（它四邊有拉新方塊的灰點：「−」要讓開，放在灰點再外面；v12.16.1）
    var foldActive: UUID? {
        didSet { if foldActive != oldValue { layoutFoldButtons() } }
    }
    private var foldButtons: [UUID: UIButton] = [:]
    static let foldButtonTag = 4344

    /// 重新算哪些要藏起來
    func applyFolds() {
        let texts = textViews.values.map { $0.box }
        let hidden = MindFold.hidden(texts: texts, links: links)
        foldHidden = hidden
        for (id, view) in textViews { view.isHidden = hidden.contains(id) }
        for (id, view) in imageViews { view.isHidden = hidden.contains(id) }
        layoutLinks()
    }

    private func layoutFoldButtons() {
        let s = bounds.width / max(page.spec.width, 1)
        let kids = MindFold.children(links.filter { linkEndRect($0.from) != nil && linkEndRect($0.to) != nil })
        var alive = Set<UUID>()
        if s > 0 {
            for (id, view) in textViews where !foldHidden.contains(id) {
                guard let first = links.first(where: { $0.from == id && kids[id]?.contains($0.to) == true }),
                      let rect = linkEndRect(id) else { continue }
                let folded = view.box.branchFolded == true
                guard folded || foldHandles.contains(id) else { continue }
                let count = folded ? MindFold.descendants(of: id, children: kids).count : 0
                let button = foldButton(id)
                style(button, folded: folded, count: count)
                // 放在第一條往下的線出去的那一邊，再往外一點。
                // v12.16.1（使用者：「−」不好點，很容易變成在拉線）：以前剛好疊在選取方塊四邊的灰點上（拉新方塊用的），
                // 一按就變成拉線。選取中的方塊：放到灰點再外面（灰點在邊外 20 點、摸得到的範圍半徑 16）；
                // 其他方塊沒有灰點，放近一點。圓圈也加大（30 點，摸得到的範圍再外擴 8 點）
                let r = rect.applying(CGAffineTransform(scaleX: s, y: s))
                let a = BoxLinkPath.anchor(r, side: first.fromSide)
                let side: CGFloat = 30
                let out: CGFloat = id == foldActive ? 20 + 16 + 4 + side / 2 : side / 2 + 4
                let d: CGPoint = [CGPoint(x: 0, y: -out), CGPoint(x: out, y: 0), CGPoint(x: 0, y: out), CGPoint(x: -out, y: 0)][max(0, min(3, first.fromSide))]
                let width: CGFloat = folded ? max(side, 20 + CGFloat(String(count).count) * 9) : side
                button.frame = CGRect(x: a.x + d.x - width / 2, y: a.y + d.y - side / 2, width: width, height: side)
                button.layer.cornerRadius = side / 2
                bringSubviewToFront(button)
                alive.insert(id)
            }
        }
        for (id, button) in foldButtons where !alive.contains(id) {
            button.removeFromSuperview()
            foldButtons[id] = nil
        }
    }

    private func foldButton(_ id: UUID) -> UIButton {
        if let b = foldButtons[id] { return b }
        let b = FoldButton(type: .custom)
        b.tag = Self.foldButtonTag
        b.titleLabel?.font = UIFont.systemFont(ofSize: 15, weight: .bold)
        b.layer.borderWidth = 1.5
        b.layer.shadowColor = UIColor.black.cgColor
        b.layer.shadowOpacity = 0.18
        b.layer.shadowRadius = 2
        b.layer.shadowOffset = CGSize(width: 0, height: 1)
        let pageID = page.id
        b.addAction(UIAction { [weak self] _ in self?.host?.toggleBranch(id, pageID: pageID) }, for: .touchUpInside)
        let levels: [(String, Int?)] = [("只展開到第 1 層", 1), ("只展開到第 2 層", 2), ("只展開到第 3 層", 3), ("全部展開", nil)]
        b.menu = UIMenu(title: "這一支往下", children: levels.map { item in
            UIAction(title: item.0, image: UIImage(systemName: item.1 == nil ? "arrow.up.left.and.arrow.down.right" : "list.bullet.indent")) { [weak self] _ in
                self?.host?.expandBranch(id, pageID: pageID, level: item.1)
            }
        })
        b.showsMenuAsPrimaryAction = false                     // 點一下：收起／展開；長按：選單
        addSubview(b)
        foldButtons[id] = b
        return b
    }

    private func style(_ b: UIButton, folded: Bool, count: Int) {
        if folded {
            b.backgroundColor = UIColor.systemOrange
            b.layer.borderColor = UIColor.white.cgColor
            b.setTitle("\(count)", for: .normal)
            b.setTitleColor(.white, for: .normal)
            b.setImage(nil, for: .normal)
        } else {
            b.backgroundColor = UIColor.systemBackground
            b.layer.borderColor = UIColor.systemGray3.cgColor
            b.setTitle(nil, for: .normal)
            b.setImage(UIImage(systemName: "minus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold)), for: .normal)
            b.tintColor = UIColor.secondaryLabel
        }
    }

    /// 告訴每個文字方塊有沒有線接著它（有的話，空的也留著、顯示「輸入文字」）
    private func markLinked() {
        var ends = Set<UUID>()
        for link in links where textViews[link.from] != nil && textViews[link.to] != nil {
            ends.insert(link.from)
            ends.insert(link.to)
        }
        for (id, view) in textViews { view.linked = ends.contains(id) }
    }

    private func styleLinkLayer(_ shape: CAShapeLayer, scale s: CGFloat) {
        shape.fillColor = nil
        shape.strokeColor = UIColor(white: 0.62, alpha: 1).cgColor
        shape.lineWidth = max(2 * s, 1)
        shape.lineJoin = .round
        shape.lineCap = .round
    }

    /// 每一條線各自一個小圖層（白板很大，不要用一個跟白板一樣大的圖層）
    func layoutLinks() {
        if linkLayoutPaused { return }
        if links.isEmpty && linkLayers.isEmpty { return }
        let s = bounds.width / max(page.spec.width, 1)
        guard s > 0 else { return }
        linkView.frame = bounds
        var alive = Set<UUID>()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // v12.17.20：整頁一起排（同一束的線用同一個轉彎點、線上的字）
        var rects: [UUID: CGRect] = [:]
        let shown = links.filter { !foldHidden.contains($0.from) && !foldHidden.contains($0.to) }   // 收起來的分支（v12.16.0）
        for link in shown {
            for id in [link.from, link.to] where rects[id] == nil {
                if let r = linkEndRect(id) { rects[id] = r.applying(CGAffineTransform(scaleX: s, y: s)) }
            }
        }
        laidLinks = BoxLinkPath.layout(shown, rects: rects, scale: s)
        var aliveLabels = Set<String>()
        let paper = PaperRenderer.background(page.paperStyle)
        for link in shown {
            guard let laid = laidLinks[link.id] else { continue }
            let path = laid.path
            for (key, text, rect) in [("\(link.id)", link.label, laid.label), ("\(link.id)-t", link.trunkLabel, laid.trunkLabel)] {
                guard let text = text, !text.isEmpty, let rect = rect else { continue }
                let label = linkLabels[key] ?? {
                    let l = UILabel()
                    l.numberOfLines = 0
                    l.textAlignment = .center
                    l.layer.cornerRadius = 4
                    l.clipsToBounds = true
                    l.layer.zPosition = 2
                    linkView.addSubview(l)
                    linkLabels[key] = l
                    return l
                }()
                label.text = text
                label.font = BoxLinkPath.labelFont(scale: s, size: link.labelPoint)
                label.textColor = BoxLinkPath.labelColor(link, dark: page.isDarkBackground)
                label.backgroundColor = paper
                label.frame = rect
                aliveLabels.insert(key)
            }
            linkPaths[link.id] = path
            let shape: CAShapeLayer
            if let existing = linkLayers[link.id] {
                shape = existing
            } else {
                shape = CAShapeLayer()
                linkView.layer.addSublayer(shape)
                linkLayers[link.id] = shape
            }
            alive.insert(link.id)
            let chosen = link.id == selectedLink
            // 沒變的線不要再設（v12.17.85）：拖一個方塊時每動一格整頁的線都會來這裡，設一次系統就重畫一次
            let look = LinkLook(path: path, scale: s, color: BoxLinkPath.color(link, dark: page.isDarkBackground), width: link.width.map { Double($0) }, dash: link.dash == true, chosen: chosen)
            if Self.keepLinks, linkLooks[link.id] == look { continue }
            linkLooks[link.id] = look
            styleLinkLayer(shape, scale: s)
            shape.strokeColor = look.color.cgColor
            shape.lineWidth = max(CGFloat(link.width ?? 2) * s, 1)
            shape.lineDashPattern = link.dash == true ? [NSNumber(value: Double(7 * s)), NSNumber(value: Double(6 * s))] : nil
            shape.shadowColor = UIColor.systemBlue.cgColor
            shape.shadowOffset = CGSize.zero
            shape.shadowRadius = 5
            shape.shadowOpacity = chosen ? 1 : 0
            let box = path.boundingBoxOfPath.insetBy(dx: -6 * s - 8, dy: -6 * s - 8)
            shape.frame = box
            var shift = CGAffineTransform(translationX: -box.minX, y: -box.minY)
            shape.path = path.copy(using: &shift)
        }
        for (id, shape) in linkLayers where !alive.contains(id) {
            shape.removeFromSuperlayer()
            linkLayers[id] = nil
            linkPaths[id] = nil
            linkLooks[id] = nil
        }
        for (key, label) in linkLabels where !aliveLabels.contains(key) {
            label.removeFromSuperview()
            linkLabels[key] = nil
        }
        CATransaction.commit()
        layoutFoldButtons()
    }

    /// 從點往外拉的時候：先畫出線（跟放開後會多出來的方塊的位置）。座標都是頁面座標
    func showLinkPreview(from start: CGPoint, fromSide: Int, to end: CGPoint, toSide: Int, ghost: CGRect?) {
        let s = bounds.width / max(page.spec.width, 1)
        guard s > 0 else { return }
        linkView.frame = bounds
        if linkPreview.superlayer == nil { linkView.layer.addSublayer(linkPreview) }
        let a = CGPoint(x: start.x * s, y: start.y * s)
        let b = CGPoint(x: end.x * s, y: end.y * s)
        let path = CGMutablePath()
        path.addPath(BoxLinkPath.path(from: a, fromSide: fromSide, to: b, toSide: toSide, scale: s))
        if let ghost = ghost {
            let r = ghost.applying(CGAffineTransform(scaleX: s, y: s))
            path.addPath(UIBezierPath(roundedRect: r, cornerRadius: 9 * s).cgPath)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        styleLinkLayer(linkPreview, scale: s)
        linkPreview.strokeColor = UIColor.systemBlue.cgColor
        let box = path.boundingBoxOfPath.insetBy(dx: -4 * s - 2, dy: -4 * s - 2)
        linkPreview.frame = box
        var shift = CGAffineTransform(translationX: -box.minX, y: -box.minY)
        linkPreview.path = path.copy(using: &shift)
        CATransaction.commit()
    }

    func hideLinkPreview() {
        linkPreview.removeFromSuperlayer()
        linkPreview.path = nil
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 依縮放倍率排版；筆跡維持頁面座標，所以縮放後依然清晰
    // MARK: 選取 PDF 的文字（v12.15.11）
    // 選取文字的時候，課本那一層換成系統的 PDF 視圖（只有這一頁），長按文字就能選、拷貝；筆跡還是畫在它上面，
    // 畫布暫時不收觸控，手指、Pencil 都交給底下的 PDF
    private var textLayer: PDFView?

    func setTextLayer(_ document: PDFDocument?) {
        textLayer?.removeFromSuperview()
        textLayer = nil
        canvas.isUserInteractionEnabled = document == nil
        guard let document = document else { return }
        let v = PDFView(frame: bounds)
        v.displayMode = .singlePage
        v.displaysPageBreaks = false
        v.pageShadowsEnabled = false
        v.backgroundColor = .white
        v.autoScales = true
        v.document = document
        v.minScaleFactor = v.scaleFactorForSizeToFit
        v.maxScaleFactor = v.scaleFactorForSizeToFit
        for case let scroll as UIScrollView in v.subviews {
            scroll.isScrollEnabled = false                   // 捲動、縮放還是交給筆記本自己
            scroll.pinchGestureRecognizer?.isEnabled = false
            scroll.bouncesZoom = false
        }
        insertSubview(v, aboveSubview: pdfView)
        textLayer = v
    }

    // MARK: 頁面反相（v12.15.11，使用者：黑轉白，有一個按鈕隨時切換）
    // 頁面最上面蓋一層白色、用「差值」混合：底下的課本、筆跡、文字、圖片全部反相（白底黑字 → 黑底白字）。
    // 只是顯示，存檔、匯出、縮圖都不變。選取框、按鈕放在這一層上面，不跟著反相
    // v12.16.0（使用者：反相要比較好看的顏色）：純黑底配純白字太刺眼，改成深灰底、柔和的米白字。
    // v12.19.0：有好幾種可以選，顏色和怎麼疊在 PageInvert.swift
    private var invertViews: [UIView] = []
    private var invertView: UIView? { invertViews.first }
    private(set) var invertLook: InvertLook?

    func setInverted(_ look: InvertLook?) {
        guard look != invertLook else { return }
        invertLook = look
        for v in invertViews { v.removeFromSuperview() }
        invertViews = look?.layers(bounds) ?? []
        for v in invertViews { addSubview(v) }
        keepInvertOnTop()
    }

    /// 反相那一層放在內容上面、選取框和按鈕下面
    func keepInvertOnTop() {
        guard !invertViews.isEmpty else { return }
        for v in invertViews {                               // 照順序疊
            v.frame = bounds
            bringSubviewToFront(v)
        }
        for sub in subviews where sub is SelectionEditorView || sub is ImageEditorView || sub.tag == Self.clipButtonTag {
            bringSubviewToFront(sub)
        }
    }

    override func didAddSubview(_ subview: UIView) {
        super.didAddSubview(subview)
        if invertView != nil, !invertViews.contains(where: { $0 === subview }), !(subview is SelectionEditorView), !(subview is ImageEditorView),
           subview.tag != Self.clipButtonTag {
            keepInvertOnTop()
        }
    }

    /// 自動測試會關掉比較快慢（v12.17.43）
    static var cullTexts = true
    /// 離畫面很遠的方塊整個藏起來（v12.17.85）
    static var hideFar = true

    /// 畫面移到附近了：先前只縮放、沒重排的方塊現在排好（v12.17.43）
    /// v12.17.66：順便管排好的圖——離開附近的放掉、進到附近的載入（以前 800 多個方塊的圖全部留著，iEM 白板 4.4 GB）
    func refreshStaleTexts(scale s: CGFloat) {
        if applyingScale { return }
        if isFlat, let near = nearTextRect { unparkImages(in: near) }
        guard isFlat, Self.cullTexts, let near = nearTextRect else { return }
        var stale: [TextBoxView] = []
        for view in textViews.values {
            let far = !near.intersects(view.approxPageRect)
            view.distant = far
            if far {
                if !view.isActive { view.releaseMathImage() }
            } else if view.staleScale || view.laidDistant {
                stale.append(view)
            } else if view.mathImageMissing {
                view.loadMathImage()
            }
        }
        guard !stale.isEmpty else { return }
        let paused = linkLayoutPaused
        linkLayoutPaused = true
        // v12.17.76：先排看得到的，一次最多 8 毫秒（已經有在排隊的就 2 毫秒），其他的接下來幾格再排
        let budget = !Self.spreadTexts ? 1000 : refineScheduled ? 0.002 : 0.008
        PerfLog.measure("文字方塊重排（進到附近）", detail: "\(stale.count) 個") {
            let t0 = CACurrentMediaTime()
            for view in seenFirst(stale) {
                view.apply(scale: s)
                if CACurrentMediaTime() - t0 > budget { break }
            }
        }
        refineSoon()
        linkLayoutPaused = paused
        if !paused { layoutLinks() }
    }

    /// 正在整頁重排（apply）：方塊由那邊排，不要在這裡先排一次（v12.17.76）
    private var applyingScale = false
    /// 縮放放手那一下排不完的方塊，分到後面幾格排（自動測試會關掉比較快慢）
    static var spreadTexts = true
    private var refineScheduled = false

    /// 看得到、又還是空白的（剛從畫面外進來）最先，再來是看得到的，最後是畫面旁邊的（canvasWindow 是畫面四周各多 45%）
    private func seenFirst(_ views: [TextBoxView]) -> [TextBoxView] {
        guard let w = canvasWindow else { return views }
        let seen = w.insetBy(dx: w.width * 0.45 / 1.9, dy: w.height * 0.45 / 1.9)
        var groups: [[TextBoxView]] = [[], [], []]
        for v in views { groups[!seen.intersects(v.approxPageRect) ? 2 : v.laidDistant ? 0 : 1].append(v) }
        return groups[0] + groups[1] + groups[2]
    }

    /// 附近、但還沒照現在的大小排的
    private func needsRefine(_ v: TextBoxView) -> Bool { !v.distant && (v.staleScale || v.laidDistant) }

    /// 附近還沒真的重排的方塊（放手時先縮放著的）：每格排一點：在捲動一格最多 4 毫秒、停著 9 毫秒，縮放中先等
    private func refineSoon() {
        guard isFlat, !refineScheduled, textViews.values.contains(where: { needsRefine($0) }) else { return }
        refineScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.017) { [weak self] in
            guard let self = self else { return }
            self.refineScheduled = false
            guard self.window != nil else { return }
            if self.host?.isZooming != true { self.refineTexts(budget: self.host?.isMoving == true ? 0.004 : 0.009) }
            self.refineSoon()
        }
    }

    private func refineTexts(budget: Double) {
        let s = bounds.width / max(page.spec.width, 1)
        guard s > 0 else { return }
        let paused = linkLayoutPaused
        linkLayoutPaused = true
        let t0 = CACurrentMediaTime()
        for view in seenFirst(textViews.values.filter { needsRefine($0) }) {
            view.apply(scale: s)
            if CACurrentMediaTime() - t0 > budget { break }
        }
        linkLayoutPaused = paused
        if !paused { layoutLinks() }
    }

    /// 自動測試：附近還有幾個沒排好
    var unrefinedTexts: Int { textViews.values.filter { needsRefine($0) }.count }

    /// 自動測試：area（頁面座標）裡的圖，藏著的、位置或大小不對的有幾張
    func misplacedImages(in area: CGRect) -> Int {
        let s = bounds.width / max(page.spec.width, 1)
        return imageBoxes.filter { id, box in
            let r = SelectionEditorView.imageBounds(of: box)
            guard area.intersects(r), let v = imageViews[id] else { return false }
            let f = v.frame
            return isParked(id) || v.alpha < 1 || abs(f.minX - r.minX * s) > 1 || abs(f.minY - r.minY * s) > 1 || abs(f.width - r.width * s) > 1
        }.count
    }
    var parkedCount: Int { parkedImages.count }

    /// 白板上「畫面附近」的範圍（頁面座標）；還不知道畫面在哪就 nil
    private var nearTextRect: CGRect? {
        canvasWindow.map { $0.insetBy(dx: -$0.width * 0.25, dy: -$0.height * 0.25) }
    }

    /// 這一塊離畫面很遠（一般頁一律不算遠）。剛打開、還不知道畫面在哪：全部先當作遠的，
    /// 等筆記本畫面告訴我位置再排附近的（以前 800 多個方塊全部完整排一次，卡好幾秒）
    private func isFarText(_ r: CGRect) -> Bool {
        guard isFlat, Self.cullTexts else { return false }
        guard let near = nearTextRect else { return true }
        return !near.intersects(r)
    }

    /// 白板縮放中（v12.17.66）：從畫面外進來的方塊補上內容。visible：現在看得到的範圍（頁面座標）、
    /// f：跟排版時比放大幾倍。每次只做幾個，手指才不會頓；看不清楚的字畫灰條就好
    func fillTextsWhilePinching(visible: CGRect, zoom f: CGFloat) {
        if isFlat { unparkImages(in: visible.insetBy(dx: -visible.width * 0.15, dy: -visible.height * 0.15)) }
        guard isFlat, Self.cullTexts else { return }
        let s = bounds.width / max(page.spec.width, 1)
        guard s > 0 else { return }
        for view in textViews.values where view.distant && visible.intersects(view.approxPageRect) { view.conceal(false) }
        var bars = 0, full = 0
        let paused = linkLayoutPaused
        linkLayoutPaused = true
        for view in textViews.values where !view.isHidden && (view.laidDistant || view.mathImageMissing) {
            guard visible.intersects(view.approxPageRect) else { continue }
            if view.box.fontSize * s * f < TextBoxView.greekBelow {
                if bars < 40 { view.showBarsWhilePinching(); bars += 1 }
            } else if full < 5 {
                view.liveZoom = f
                view.distant = false
                view.apply(scale: s)
                view.liveZoom = 1
                full += 1
            }
        }
        linkLayoutPaused = paused
    }

    func apply(scale s: CGFloat) {
        if page.pdf != nil { pdfView.frame = bounds }
        for v in invertViews { v.frame = bounds }
        if let t = textLayer, t.frame != bounds {
            t.frame = bounds
            t.autoScales = true
            t.minScaleFactor = t.scaleFactorForSizeToFit
            t.maxScaleFactor = t.scaleFactorForSizeToFit
        }
        // v12.17.76：以前這裡面先把附近的方塊排一次，下面又全部排一次
        applyingScale = true
        PerfLog.measure("重排：畫布") { layoutCanvasWindow(scale: s) }
        applyingScale = false
        if !isFlat { layer.shadowPath = UIBezierPath(rect: bounds).cgPath }
        linkLayoutPaused = true
        PerfLog.measure("重排：方塊") {
            // v12.17.43（使用者：白板東西多了變卡）：白板上離畫面很遠的方塊不重排，等畫面移過去（layoutCanvasWindow）再排
            var near: [TextBoxView] = []
            for view in textViews.values {
                view.distant = isFarText(view.approxPageRect)
                if view.distant {
                    view.applyQuick(scale: s)
                    if !view.isActive { view.releaseMathImage() }
                } else {
                    near.append(view)
                }
            }
            // v12.17.76：放手那一下只排看得到的，最多 8 毫秒；其他的先整個縮放（樣子跟縮放中一樣），接下來幾格再排（refineTexts）
            if isFlat, Self.spreadTexts, near.count > 1 { near = seenFirst(near) }
            let t0 = CACurrentMediaTime()
            for view in near {
                if isFlat, Self.spreadTexts, CACurrentMediaTime() - t0 > 0.008 {
                    view.applyQuick(scale: s)
                    if view.mathImageMissing { view.loadMathImage() }
                } else {
                    view.apply(scale: s)
                }
            }
        }
        linkLayoutPaused = false
        refineSoon()
        PerfLog.measure("重排：線") { layoutLinks() }
        if !clips.isEmpty { layoutClips() }
        PerfLog.measure("重排：圖") {
            let near = isFlat && Self.cullImages ? nearTextRect : nil
            for (id, view) in imageViews {
                guard let box = imageBoxes[id] else { continue }
                if let near = near, !near.intersects(SelectionEditorView.imageBounds(of: box)) { park(id, view) } else { placeImage(view, box) }
            }
        }
        layoutTapes()
        layoutBoardMarks()
        host?.positionTextBar()
        for case let editor as SelectionEditorView in subviews {
            editor.frame = bounds
            editor.setNeedsLayout()
        }
        // 圖片的選取框也要跟著重排（v12.1：以前放大縮小時，框會留在原本的位置）
        for case let editor as ImageEditorView in subviews {
            editor.frame = bounds
            editor.setNeedsLayout()
        }
    }

    /// 畫布（和格線）放在哪裡（v12.5）。一般頁：蓋住整頁。
    /// 白板：只蓋住 canvasWindow 那一塊；畫布的捲動位置等於它在頁面上的位置，所以畫布裡的座標跟整頁時一模一樣
    func layoutCanvasWindow(scale s: CGFloat) {
        let full = bounds
        var area = full
        if isFlat {
            if let w = canvasWindow {
                area = CGRect(x: w.minX * s, y: w.minY * s, width: w.width * s, height: w.height * s).intersection(full)
            } else {
                area = CGRect(x: 0, y: 0, width: 1, height: 1)         // 還不知道畫面在哪：先不畫，等筆記本畫面告訴我
            }
            if area.isNull || area.width < 1 || area.height < 1 { area = CGRect(x: 0, y: 0, width: 1, height: 1) }
            // 保險：畫布最多是畫面的 2.6 倍大（放大到一半、位置還沒更新時，不會一下子變得很大）
            let screen = host?.bounds.size ?? CGSize(width: 1200, height: 900)
            let maxW = max(screen.width, 300) * 2.6
            let maxH = max(screen.height, 300) * 2.6
            if area.width > maxW || area.height > maxH {
                let w = min(area.width, maxW)
                let h = min(area.height, maxH)
                area = CGRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h)
            }
            area = area.integral
        }
        placeCanvas(canvas, in: area, full: full, scale: s)
        if let overlay = inkOverlay { placeCanvas(overlay, in: area, full: full, scale: s) }
        refreshStaleTexts(scale: s)
        layoutPinchInk()
        if isFlat {
            // 格線：對齊格子（格線的起點跟整頁時一樣）
            let step = max(PaperRenderer.gridUnit * s, 0.5)
            let gx = floor(area.minX / step) * step
            let gy = floor(area.minY / step) * step
            grid.stepScale = s
            grid.frame = CGRect(x: gx, y: gy, width: area.maxX - gx, height: area.maxY - gy)
        } else {
            grid.stepScale = nil
            grid.frame = full
        }
    }

    // MARK: 白板縮放中（v12.8.3）：畫布外面的筆跡用一張低解析度的圖補；格線先鋪大一點

    private var pinchInkView: PinchInkView?
    private var pinchInkRegion: CGRect?
    private var pinchInkHole: CGRect?

    /// 筆跡圖放在畫布底下（頁面座標的 region）。aroundCanvas：畫布那一塊不墊（畫布自己畫的比較清楚，兩份疊在一起會變粗）
    func showPinchInk(_ image: UIImage, region: CGRect, aroundCanvas: Bool = false) {
        let v = pinchInkView ?? PinchInkView()
        let s = max(bounds.width / max(page.spec.width, 1), 0.0001)
        let c = canvas.frame
        v.image = image.cgImage
        v.layer.removeAllAnimations()
        v.alpha = 1
        if v.superview == nil { insertSubview(v, belowSubview: canvas) }
        pinchInkView = v
        pinchInkRegion = region
        pinchInkHole = aroundCanvas ? CGRect(x: c.minX / s, y: c.minY / s, width: c.width / s, height: c.height / s) : nil
        layoutPinchInk()
    }

    func layoutPinchInk() {
        guard let v = pinchInkView, v.superview != nil, let region = pinchInkRegion else { return }
        v.layout(region: region, hole: pinchInkHole, scale: bounds.width / max(page.spec.width, 1))
    }

    /// 放手後過一下再淡出拿掉（等畫布換好位置、畫好）
    func hidePinchInk(after delay: Double) {
        guard let v = pinchInkView else { return }
        UIView.animate(withDuration: 0.25, delay: delay, options: [], animations: {
            v.alpha = 0
        }, completion: { _ in
            if v.alpha == 0 { v.removeFromSuperview() }
        })
    }

    /// 縮放中：格線先鋪到 area（頁面座標）那麼大，縮小時外圍也有格線
    func pinchGrid(area: CGRect) {
        guard isFlat else { return }
        let s = bounds.width / max(page.spec.width, 1)
        let r = CGRect(x: area.minX * s, y: area.minY * s, width: area.width * s, height: area.height * s).intersection(bounds)
        guard !r.isNull, r.width > 1, r.height > 1 else { return }
        let step = max(PaperRenderer.gridUnit * s, 0.5)
        let gx = floor(r.minX / step) * step
        let gy = floor(r.minY / step) * step
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        grid.frame = CGRect(x: gx, y: gy, width: r.maxX - gx, height: r.maxY - gy)
        grid.layoutIfNeeded()
        CATransaction.commit()
    }

    /// 縮放中：畫面上的格子變小就跟著淡出（跟放手後的規則一樣：小於 9 點變淡、小於 5 點不畫）
    func pinchGridFade(_ f: CGFloat) {
        guard isFlat else { return }
        let step = PaperRenderer.gridUnit * bounds.width / max(page.spec.width, 1)
        let base = min(max((step - 5) / 4, 0), 1)
        let now = min(max((step * f - 5) / 4, 0), 1)
        grid.alpha = base > 0.01 ? min(now / base, 1) : 0
    }

    func endPinchGrid() {
        grid.alpha = 1
    }

    /// 一張畫布放在 area（這一頁的座標）；畫布裡的內容大小是整頁，捲動位置對到 area 的左上角
    private func placeCanvas(_ view: PKCanvasView, in area: CGRect, full: CGRect, scale s: CGFloat) {
        if abs(view.zoomScale - s) > 0.0001 || view.minimumZoomScale != s || view.maximumZoomScale != s {
            view.minimumZoomScale = s
            view.maximumZoomScale = s
            view.zoomScale = s
        }
        view.pinchGestureRecognizer?.isEnabled = false
        view.frame = area
        view.contentSize = full.size
        view.contentOffset = area.origin
    }

    /// PDF 背景依目前大小重畫（放大後才清楚）；一般頁不用做事
    func refreshBackground() {
        guard let pdf = page.pdf, bounds.width > 0 else { return }
        let screenScale = window?.screen.scale ?? 2
        let wanted = min(bounds.width * screenScale, 2400)
        guard abs(wanted - renderedPixelWidth) > renderedPixelWidth * 0.25 || renderedPixelWidth == 0 else { return }
        renderedPixelWidth = wanted
        let aspect = page.spec.height / max(page.spec.width, 1)
        if PDFBackgroundRenderer.syncForTest {
            pdfView.image = PDFStore.image(pdf, aspect: aspect, pixelWidth: wanted)
            return
        }
        // v12.17.36（使用者：716 頁的工數滑動一頓一頓）：以前在主執行緒畫整頁（掃描的課本一頁幾十～一百多毫秒），
        // 每滑到新的一頁就卡一下 → 改到背景畫、畫好再換上；畫好的留在快取。舊的圖（別的大小）先放著
        let px = PDFBackgroundRenderer.bucket(wanted)
        if let cached = PDFBackgroundRenderer.shared.cached(pdf, pixelWidth: px) {
            pdfView.image = cached
            return
        }
        let token = UUID()
        cancelBackground()                                     // 上一次要的大小還在排隊：不用畫了
        pdfRenderToken = token
        PDFBackgroundRenderer.shared.render(url: Store.pdfURL(pdf.file), ref: pdf, aspect: aspect, pixelWidth: px, ticket: token) { [weak self] image in
            guard let self = self, self.pdfRenderToken == token else { return }
            self.pdfRenderToken = nil
            if let image = image { self.pdfView.image = image }
        }
    }
    private var pdfRenderToken: UUID?

    /// 還在排隊的 PDF 背景不用畫了（頁面要拆掉、換了大小；v12.17.69）
    func cancelBackground() {
        if let old = pdfRenderToken { PDFBackgroundRenderer.shared.cancel(old) }
        pdfRenderToken = nil
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        inkMoves += 1
        dropSpare()                                     // 下筆了：底下準備的那張不用了，等停手再說（v12.17.84）
        host?.pencilActivity(down: true)               // 手掌防誤觸（v12.16.2）
        PetCenter.pen(at: canvasView.drawingGestureRecognizer.location(in: nil))   // 寵物：跟著忙、寫到牠旁邊就跑開（v12.17.71）
        host?.dismissShapeEditor()                     // 開始寫下一筆：結束調整
        host?.endTextSelection()
        // v12.15.6（使用者：寫完很久的一筆，寫下一筆後按上一步，那一筆跟著不見）：
        // 上一次下筆如果沒收到「放開」（手勢被中斷：長按螢光筆選取、換畫布、畫到一半被其他手勢搶走…），
        // toolActive 會一直是 true，那時寫的筆跡只記成「下筆中的變化」、沒有登記復原，
        // 結果跟下一筆合成同一步，上一步就連它一起退掉。開始下一筆之前，沒登記到的變化先自己登記一步
        // v12.17.69：下筆這一刻只數一次（以前整頁的筆跡來回轉三遍，筆跡多的頁下筆會慢半拍）
        let now = canvasView.drawing
        let count = now.strokes.count
        let unrecorded = changedDuringTool || count != (committedCount ?? committedDrawing.strokes.count)
        if unrecorded && !silent {
            host?.recordUndo(pageID: page.id, old: committedDrawing)
            committedDrawing = now
        }
        if !(unrecorded && silent) { committedCount = count }
        changedDuringTool = false
        inkBase = canvasView.tool is PKInkingTool ? now : nil
        strokeCountAtBegin = count
        toolUses += 1
        toolActive = true
        changedDuringTool = false
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        host?.pencilActivity(down: false)
        PowerLog.strokes += 1
        if host?.isBoard == false { host?.inkWatch.touched(canvasView.tool is PKInkingTool ? "寫字" : "橡皮擦") }
        let usedMarker = (canvasView.tool as? PKInkingTool).map { isHighlighterInk($0.inkType, $0.color) } ?? false
        toolActive = false
        if changedDuringTool {                         // 這一次下筆的所有變化合成一步
            changedDuringTool = false
            host?.recordUndo(pageID: page.id, old: committedDrawing)
            committedDrawing = canvasView.drawing
        }
        let before = strokeCountAtBegin
        let usedInk = canvasView.tool is PKInkingTool
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)   // 等這一筆存進畫布
            if usedMarker {
                self?.host?.finishMarkerStroke(on: self, countBefore: before)
            } else if usedInk {
                self?.host?.finishPenStroke(on: self, countBefore: before)       // 停住過：換成標準圖形；虛線筆：切段
            }
        }
    }

    /// 換筆：PDF 頁拿起螢光筆，先分成兩層（寫的當下黑字就不會被蓋淡）；放下螢光筆、頁上也沒有螢光筆的筆跡就合回一層。
    /// delay：畫面外的頁晚一點再分（一次開好幾張畫布會頓一下）
    func applyTool(_ tool: PKTool, delay: Double = 0) {
        canvas.tool = tool
        guard page.pdf != nil else { return }
        let marker = (tool as? PKInkingTool).map { isHighlighterInk($0.inkType, $0.color) } ?? false
        guard marker != markerTool else { return }
        markerTool = marker
        guard marker || layered else { return }
        if delay <= 0 {
            syncOverlay()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.syncOverlay() }
        }
    }

    /// 最上層只放手寫（不含螢光筆）。appended：剛用筆寫完一筆（其他筆都沒變），只補那一筆，不用整層重畫
    private func syncOverlay(strokes given: [PKStroke]? = nil, appended: Bool = false) {
        guard page.pdf != nil else { return }
        let strokes = given ?? canvas.drawing.strokes
        if appended, strokes.count == syncedCount + 1, let last = strokes.last {
            let marker = isHighlighter(last)
            if layered || !marker {
                syncedCount = strokes.count
                // 沒分層又不是螢光筆：不用分；多的是螢光筆：上面那層不變
                if layered, !marker, let overlay = inkOverlay {
                    overlay.drawing = overlay.drawing.appending(PKDrawing(strokes: [last]))
                }
                return
            }
        }
        // 其他的（貼上好幾筆、帶進螢光筆…）整頁看一次要不要分層
        let ink = strokes.filter { !isHighlighter($0) }
        syncedCount = strokes.count
        guard markerTool || ink.count < strokes.count else {
            setLayered(false)                              // 沒有螢光筆：一張畫布正常顯示就好
            return
        }
        setLayered(true)
        inkOverlay?.drawing = PKDrawing(strokes: ink)
    }

    private func setLayered(_ on: Bool) {
        guard layered != on else { return }
        layered = on
        let overlay = inkOverlay ?? (on ? makeOverlay() : nil)
        overlay?.isHidden = !on
        if !on { overlay?.drawing = PKDrawing() }
        canvas.layer.compositingFilter = on ? "multiplyBlendMode" : nil
    }

    private func makeOverlay() -> PKCanvasView {
        let overlay = PKCanvasView()
        overlay.isUserInteractionEnabled = false
        overlay.backgroundColor = .clear
        overlay.isOpaque = false
        overlay.overrideUserInterfaceStyle = .light
        overlay.isScrollEnabled = false
        overlay.showsVerticalScrollIndicator = false
        overlay.showsHorizontalScrollIndicator = false
        overlay.contentInsetAdjustmentBehavior = .never
        overlay.drawingGestureRecognizer.isEnabled = false
        insertSubview(overlay, aboveSubview: canvas)           // 圖片（放在筆跡上面的）、文字方塊都在它上面，順序不變
        inkOverlay = overlay
        let s = bounds.width / max(page.spec.width, 1)
        if s > 0 { placeCanvas(overlay, in: canvas.frame, full: bounds, scale: s) }
        return overlay
    }

    /// 自動測試：這一頁現在是不是分兩層
    var hasInkOverlay: Bool { layered }
    var overlayStrokeCount: Int { inkOverlay?.drawing.strokes.count ?? 0 }

    /// v12.15.7（使用者：寫下一筆，之前寫好的筆跡會不見，按上一步也救不回來）：
    /// 用筆寫字只會「多」筆跡，不會少。寫完這一筆如果畫布上比開始寫時少了舊的筆跡，就把少掉的放回去
    private func restoreDroppedStrokes(_ canvasView: PKCanvasView, now: [PKStroke]) -> Bool {
        guard let base = inkBase, canvasView.tool is PKInkingTool else { return false }
        // 開始寫的時候有幾筆已經數過了（strokeCountAtBegin），平常寫字在這裡就結束，不用把整頁再轉一次
        guard now.count < strokeCountAtBegin + 1 else { return false }
        let old = base.strokes
        let nowKeys = Set(now.map { StrokeKey($0) })
        let missing = old.filter { !nowKeys.contains(StrokeKey($0)) }
        guard !missing.isEmpty else { return false }
        let oldKeys = Set(old.map { StrokeKey($0) })
        let fixed = canvasView.drawing.withStrokes(old + now.filter { !oldKeys.contains(StrokeKey($0)) })
        silent = true
        canvasView.drawing = fixed
        silent = false
        host?.showMessage("bandage", "剛剛有 \(missing.count) 筆舊的筆跡被吃掉，已經補回來了")
        return true
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        inkMoves += 1
        if toolActive && !silent { host?.pencilActivity(down: nil) }   // 程式自己改筆跡（白板載入）不算 Pencil 在寫
        // v12.17.69：寫一筆只把整頁的筆跡轉一次（以前要轉兩、三次，PDF 頁還要把上面那層整張換掉）
        var count: Int?
        if !silent, canvasView.tool is PKInkingTool {
            let strokes = canvasView.drawing.strokes
            if !restoreDroppedStrokes(canvasView, now: strokes) {
                syncOverlay(strokes: strokes, appended: strokes.count > syncedCount)
                count = strokes.count
            }
        } else if silent ? !inkUnchanged : layered {               // 橡皮擦：沒分層的頁不會擦出螢光筆，不用管
            syncOverlay()
        }
        scheduleSave()
        guard !silent else { return }
        if toolActive {
            // 橡皮擦擦的過程會一直改筆跡：等放開再合成一步。
            // v12.15.6（使用者：按上一步會連其他筆跡一起消失）：寫字很快時，上一筆要等一下才真的放進畫布，
            // 那時下一筆已經開始了，以前就跟下一筆合成同一步（上一步一次退掉兩筆以上）。
            // 筆、螢光筆這類寫字的工具，下筆中途進來的變化就是上一筆：馬上自己登記一步
            if canvasView.tool is PKInkingTool {
                host?.recordUndo(pageID: page.id, old: committedDrawing)
                committedDrawing = canvasView.drawing
                committedCount = count
                return
            }
            changedDuringTool = true
            return
        }
        host?.recordUndo(pageID: page.id, old: committedDrawing)
        committedDrawing = canvasView.drawing
        committedCount = count
    }

    // 選取框可能超出頁面：超出的部分也要能點
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) { return true }
        return subviews.contains { v in
            (v is SelectionEditorView || v is ImageEditorView) && v.point(inside: convert(point, to: v), with: event)
        }
    }

    private func configureCanvas(_ c: NoteCanvas) {
        c.backgroundColor = .clear
        c.isOpaque = false
        c.drawingPolicy = .pencilOnly          // 只有 Pencil 能寫
        c.overrideUserInterfaceStyle = .light  // 顏色照實顯示
        c.isScrollEnabled = false
        c.scrollsToTop = false
        c.showsVerticalScrollIndicator = false
        c.showsHorizontalScrollIndicator = false
        c.bouncesZoom = false
        c.contentInsetAdjustmentBehavior = .never
        if layered {
            // PDF 頁有螢光筆：筆跡用「相乘」疊在課本上，螢光筆底下的黑字不會被蓋淡（手寫再畫一次在上面那層）
            c.layer.compositingFilter = "multiplyBlendMode"
        }
    }

    /// 復原、重做（v12.17.45）：PencilKit 有時會殘留已經復原掉的筆跡畫面，要換一張新的畫布。
    /// 以前整頁重建（每張圖重新解碼、每個文字方塊和數學式重排，白板上幾百個）→ 圖多的頁按上一步很卡。
    /// 現在只換畫布這一層，圖片、文字方塊都不動
    ///
    /// v12.17.84（使用者：按上一步筆跡都在跳一下跳一下）：以前 0.25 秒後就把舊的那張拿掉，新的還沒畫好 → 整片筆跡不見一下。
    /// 量過：直接在原本那張上換內容，不會閃、那一筆馬上不見。所以上一步就直接換內容；
    /// 清殘影的新畫布等停手之後才在底下準備，準備好、這段時間什麼都沒動過，才換過去（refreshCanvasWhenIdle）
    /// ⚠️ 傳進來的要是「現在這一份改成那些筆」（canvas.drawing.withStrokes），不可以是以前留著的那一份，看 putBack
    func swapCanvas(showing drawing: PKDrawing) {
        if Self.oldSwap { swapCanvasOld(showing: drawing); return }
        replaceSilently(drawing, updateBaseline: true)
        syncOverlay()
        scheduleSave()
        refreshCanvasWhenIdle()
    }

    private var spare: NoteCanvas?                               // 在底下準備的那一張（看不到、摸不到）
    private var spareTask: Task<Void, Never>?
    /// 自動測試：這條線畫成什麼顏色
    func testLinkColor(_ id: UUID) -> CGColor? { linkLayers[id]?.strokeColor }
    private(set) var inkMoves = 0                                // 筆跡動過幾次（換上去之前看有沒有變）
    /// 有幾筆（數過就記著，不用把整頁再轉一遍）
    var inkCount: Int {
        if let n = committedCount { return n }
        let n = committedDrawing.strokes.count
        committedCount = n
        return n
    }
    static var oldSwap = false                                   // 自動測試比較用
    static var oldCanvasOrder = false                            // 自動測試比較用：v12.20.3 以前換畫布的順序
    private var spareHolder: UIView?

    /// 在底下準備一張新畫布。v12.20.4：放在幾乎透明的盒子裡，畫布自己不透明，檢查有沒有畫好才看得準
    private func makeSpare() -> NoteCanvas {
        let fresh = makeCanvas(like: canvas, showing: canvas.drawing)
        let holder = UIView(frame: bounds)
        holder.alpha = 0.02                                      // 看不到，但系統照樣會畫
        holder.isUserInteractionEnabled = false
        holder.addSubview(fresh)
        insertSubview(holder, belowSubview: canvas)
        spareHolder = holder
        spare = fresh
        return fresh
    }
    static var spareSwaps = 0

    private func refreshCanvasWhenIdle() {
        spareTask?.cancel()
        dropSpare()
        spareTask = Task { @MainActor [weak self] in
            for _ in 0 ..< 40 {                                  // 一直在寫就一直往後延
                guard let start = self?.inkMoves else { return }
                try? await Task.sleep(for: .seconds(1.2))
                guard !Task.isCancelled, let self else { return }
                guard self.inkMoves == start, !self.toolActive, self.window != nil, !self.canvas.isHidden,
                      self.pinchInkView?.superview == nil else { continue }
                let fresh = self.makeSpare()
                let made = self.inkMoves
                try? await Task.sleep(for: .seconds(2.5))        // 系統沒有可靠的「畫好了」：模擬器上最久 1.3 秒
                guard !Task.isCancelled else { return }
                // v12.20.2（使用者：筆跡有時候突然不見、動一下才回來）：時間到了不代表畫好了。筆記本先看一次，沒畫好再等，還是沒有就不換
                if let host = self.host, !host.isBoard, !Self.oldCanvasOrder, self.inkMoves == made, self.spare === fresh {
                    let r = await host.inkUndrawn(self, on: fresh) { [weak self] in self?.inkMoves == made }
                    guard !Task.isCancelled else { return }
                    if r.isGone {
                        try? await Task.sleep(for: .seconds(2.5))
                        guard !Task.isCancelled else { return }
                        let again = await host.inkUndrawn(self, on: fresh) { [weak self] in self?.inkMoves == made }
                        guard !Task.isCancelled else { return }
                        guard self.inkMoves == made, self.spare === fresh else { self.dropSpare(); continue }    // 又寫了：重新等
                        let ok = !again.isGone
                        InkWatch.lateSpare(r, swapped: ok)
                        if !ok { self.dropSpare(); return }
                    }
                }
                if self.inkMoves == made, !self.toolActive, self.spare === fresh, self.window != nil, !self.canvas.isHidden,
                   fresh.frame == self.canvas.frame, fresh.zoomScale == self.canvas.zoomScale, fresh.contentOffset == self.canvas.contentOffset {
                    self.useSpare(fresh)
                    return
                }
                self.dropSpare()
            }
        }
    }

    private func dropSpare() {
        spareHolder?.removeFromSuperview()
        spareHolder = nil
        spare = nil
    }

    private func useSpare(_ fresh: NoteCanvas) {
        let old = canvas
        spare = nil
        Self.spareSwaps += 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fresh.tool = old.tool
        fresh.drawingGestureRecognizer.isEnabled = old.drawingGestureRecognizer.isEnabled
        fresh.layer.compositingFilter = old.layer.compositingFilter
        fresh.isUserInteractionEnabled = old.isUserInteractionEnabled
        fresh.alpha = old.alpha
        fresh.delegate = self
        old.delegate = nil
        insertSubview(fresh, belowSubview: old)
        canvas = fresh
        old.removeFromSuperview()
        spareHolder?.removeFromSuperview()
        spareHolder = nil
        CATransaction.commit()
        if host?.isBoard == false { host?.inkWatch.touched("換了清殘影的畫布") }
    }

    /// 正在寫
    var isInking: Bool { toolActive }

    /// 現在就換一張新的畫布（筆跡沒畫出來、動一下也沒用的時候；v12.20.2）。這段時間又動過就不換
    func renewCanvas() async -> Bool {
        spareTask?.cancel()
        dropSpare()
        let made = inkMoves
        let fresh = makeSpare()
        for _ in 0 ..< 4 {                                       // 畫好就換，最多等 2 秒左右
            try? await Task.sleep(for: .milliseconds(350))
            guard spare === fresh, inkMoves == made else { break }
            if let host, await !host.inkUndrawn(self, on: fresh, carry: { [weak self] in self?.inkMoves == made }).isGone { break }
        }
        guard spare === fresh else { return false }
        guard inkMoves == made, !toolActive, window != nil, fresh.frame == canvas.frame, fresh.zoomScale == canvas.zoomScale else {
            dropSpare()
            return false
        }
        useSpare(fresh)
        return true
    }

    /// 畫布自己捲半點再捲回來：系統只有在畫布自己捲動、縮放時才會看有沒有哪一格還沒畫（v12.20.4）
    func nudgeCanvas() {
        for c in [canvas, inkOverlay].compactMap({ $0 }) {
            let at = c.contentOffset
            c.contentOffset = CGPoint(x: at.x, y: at.y + 0.5)
            c.layoutIfNeeded()
            c.contentOffset = at
        }
    }

    private func makeCanvas(like old: NoteCanvas, showing drawing: PKDrawing) -> NoteCanvas {
        let fresh = NoteCanvas()
        configureCanvas(fresh)
        fresh.tool = old.tool
        fresh.drawingGestureRecognizer.isEnabled = old.drawingGestureRecognizer.isEnabled
        fresh.isHidden = old.isHidden
        fresh.transform = old.transform
        // v12.20.4（使用者：筆跡突然不見，縮放一下才回來；v12.17.45 起就有）：一定要先設縮放、再設大小。
        // 反過來的話，系統把縮放後的寬高當成整頁的寬高：縮到 84% 時右邊、下面各 16% 的筆跡都不畫，要等下次縮放才會算對
        if Self.oldCanvasOrder {
            fresh.frame = old.frame
            fresh.minimumZoomScale = old.minimumZoomScale
            fresh.maximumZoomScale = old.maximumZoomScale
            fresh.zoomScale = old.zoomScale
            fresh.drawing = drawing                              // 要在設內容大小之前放，才跟 v12.20.3 一樣
            fresh.contentSize = old.contentSize
        } else {
            placeCanvas(fresh, in: old.frame, full: CGRect(origin: .zero, size: old.contentSize), scale: old.zoomScale)
        }
        fresh.contentOffset = old.contentOffset
        if !Self.oldCanvasOrder { fresh.drawing = drawing }
        return fresh
    }

    /// v12.17.45～.83 的做法（只有自動測試拿來比）
    private func swapCanvasOld(showing drawing: PKDrawing) {
        let old = canvas
        replaceSilently(drawing, updateBaseline: true)
        let fresh = makeCanvas(like: old, showing: drawing)
        fresh.alpha = old.alpha
        fresh.delegate = self
        insertSubview(fresh, belowSubview: old)
        canvas = fresh
        committedDrawing = drawing
        old.delegate = nil
        old.isUserInteractionEnabled = false
        old.drawingGestureRecognizer.isEnabled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { old.removeFromSuperview() }
        syncOverlay()
        scheduleSave()
    }

    /// 程式改筆跡並登記一步復原；undoTo 可以指定復原要回到哪個狀態
    func setDrawingRecorded(_ drawing: PKDrawing, undoTo old: PKDrawing? = nil) {
        let previous = old ?? committedDrawing
        silent = true
        canvas.drawing = drawing
        silent = false
        committedDrawing = drawing
        toolActive = false                             // 正在畫的那一筆被中斷了（例如變形）
        changedDuringTool = false
        host?.recordUndo(pageID: page.id, old: previous)
    }

    /// 換掉筆跡但不登記復原（拖曳中途、整理順序、復原本身）。
    /// updateBaseline = true：之後的復原以這個狀態為準。
    /// inkSame = true：只動到螢光筆（換順序、拉直），手寫的筆跡完全沒變（PDF 頁上面那層就不用重畫）
    func replaceSilently(_ drawing: PKDrawing, updateBaseline: Bool, inkSame: Bool = false) {
        silent = true
        inkUnchanged = inkSame && layered
        canvas.drawing = drawing
        inkUnchanged = false
        silent = false
        if updateBaseline {
            committedDrawing = drawing
            changedDuringTool = false
        }
    }

    /// 放回之前的樣子（拖到一半取消）。v12.17.85：不可以把以前留著的那一份直接放回畫布——
    /// PencilKit 手上還有比較新的那一份，再寫一筆就把兩份合在一起，已經拿掉的筆跡會跑回來
    /// （v12.17.84 的上一步就是這樣：收回幾筆、再寫一筆，收回的全部回來）。一律把「現在這一份」改成那些筆
    func putBack(_ old: PKDrawing, updateBaseline: Bool) {
        replaceSilently(canvas.drawing.withStrokes(old.strokes), updateBaseline: updateBaseline)
    }

    // 停筆 0.6 秒後自動存檔；上次存很久的頁（幾萬筆的白板）等久一點，最多 4 秒（v12.17.69）
    private func scheduleSave() {
        dirty = true
        saveTask?.cancel()
        let wait = UInt64(Store.saveDelay(page.id) * 1_000_000_000)
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: wait)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    func flush() {
        guard dirty else { return }
        dirty = false
        let drawing = canvas.drawing
        Store.saveDrawingLater(drawing, pageID: page.id)   // v12.17.45：一律丟到背景存（以前 1500 筆以下在主執行緒存，停筆後會頓一下）
        ActivityLog.touch(pageID: page.id)                     // 修改紀錄（v12.9.5）
    }

    func discard() {
        saveTask?.cancel()
        cancelBackground()
        dirty = false
    }
}

/// 深色方格：每條線是一個細長的圖層，放大後線條粗細不變、也不吃記憶體
// MARK: - 文字方塊

/// 一條紙膠帶：遮住時是灰色，打開時只剩虛線框
final class TapeView: UIView {
    var box = TapeBox()
    var revealed = false { didSet { updateLook() } }
    private let border = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false                   // 點擊由筆記本判斷
        layer.cornerRadius = 4
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.shadowRadius = 2
        border.fillColor = nil
        border.strokeColor = UIColor(white: 0.55, alpha: 1).cgColor
        border.lineWidth = 1.5
        border.lineDashPattern = [6, 4]
        layer.addSublayer(border)
        updateLook()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        border.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerRadius: 4).cgPath
    }

    private func updateLook() {
        backgroundColor = revealed ? UIColor.clear : UIColor(red: 0.66, green: 0.68, blue: 0.71, alpha: 1)
        border.isHidden = !revealed
        layer.shadowOpacity = revealed ? 0 : 0.18
    }
}


/// 頁面的紙張：用重複圖層畫格線、點、橫線（放大縮小都不會吃太多記憶體）
final class GridView: UIView {
    var paper = PaperStyle() { didSet { setNeedsLayout() } }
    var cover: Int? { didSet { setNeedsLayout() } }
    var pageWidth: CGFloat = referencePageWidth { didSet { setNeedsLayout() } }   // 頁面實際寬度：格子大小照實際尺寸
    /// 白板（v12.5）：格線只畫一塊，格子大小不能用這一塊的寬度算，直接給縮放倍率
    var stepScale: CGFloat? { didSet { if stepScale != oldValue { setNeedsLayout() } } }
    private var coverLines: [CALayer] = []

    private let columnsRep = CAReplicatorLayer()     // 直線（往右重複）
    private let vLine = CALayer()
    private let rowsRep = CAReplicatorLayer()        // 橫線（往下重複）
    private let hLine = CALayer()
    private let dotRowsRep = CAReplicatorLayer()     // 點：一排往下重複
    private let dotColsRep = CAReplicatorLayer()     //     一個點往右重複
    private let dot = CALayer()
    private let spine = CALayer()                    // 封面左邊的深色帶子

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        columnsRep.addSublayer(vLine)
        rowsRep.addSublayer(hLine)
        dotColsRep.addSublayer(dot)
        dotRowsRep.addSublayer(dotColsRep)
        layer.addSublayer(columnsRep)
        layer.addSublayer(rowsRep)
        layer.addSublayer(dotRowsRep)
        layer.addSublayer(spine)
        for _ in 0..<6 {
            let line = CALayer()
            layer.addSublayer(line)
            coverLines.append(line)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        // 封面
        let showCover = cover != nil
        let template = coverTemplate(cover ?? 0)
        backgroundColor = showCover ? uiColor(hex: template.color) : PaperRenderer.background(paper)
        spine.isHidden = !showCover
        spine.backgroundColor = template.spine.map { uiColor(hex: $0).cgColor } ?? UIColor(white: 0, alpha: 0.22).cgColor
        spine.frame = CGRect(x: w * 0.08, y: 0, width: w * 0.035, height: h)
        let decoColor: UIColor = coverIsLight(template) ? UIColor(white: 0, alpha: 0.15) : UIColor(white: 1, alpha: 0.25)
        let k = stepScale ?? (w / max(pageWidth, 1))           // 頁面座標 → 畫面
        for (i, line) in coverLines.enumerated() {
            line.isHidden = !(showCover && template.lines)
            line.backgroundColor = decoColor.cgColor
            line.frame = PaperRenderer.coverLineRect(i, width: w, height: h, thickness: max(0.6, k))
        }

        let pattern = showCover ? 0 : paper.pattern
        let lineColor = PaperRenderer.lineColor(paper).cgColor
        let lw = max(0.5, 0.5 * k)
        let gridStep = PaperRenderer.gridUnit * k               // 格子實際大小固定（A3 會比 A4 多格）
        // 縮得很小時格線淡出（v12.5）：格子在畫面上小於 9 點開始變淡，小於 5 點就不畫（不然整片都是線）
        let fade = Float(min(max((gridStep - 5) / 4, 0), 1))
        columnsRep.opacity = fade
        rowsRep.opacity = fade
        dotRowsRep.opacity = fade
        if fade == 0 {
            columnsRep.isHidden = true
            rowsRep.isHidden = true
            dotRowsRep.isHidden = true
            return
        }
        columnsRep.isHidden = pattern != 2
        rowsRep.isHidden = !(pattern == 2 || pattern == 3 || pattern == 4)
        dotRowsRep.isHidden = pattern != 1

        // 方格的直線
        vLine.backgroundColor = lineColor
        vLine.frame = CGRect(x: 0, y: 0, width: lw, height: h)
        columnsRep.frame = bounds
        columnsRep.instanceCount = Int(w / gridStep) + 1
        columnsRep.instanceTransform = CATransform3DMakeTranslation(gridStep, 0, 0)

        // 橫線：方格每一格；直線紙留上方空白
        let rowStep: CGFloat
        let top: CGFloat
        if pattern == 3 {
            rowStep = PaperRenderer.narrowLine * k
            top = rowStep * 3
        } else if pattern == 4 {
            rowStep = PaperRenderer.wideLine * k
            top = rowStep * 2
        } else {
            rowStep = gridStep
            top = 0
        }
        let topGap = stepScale == nil ? top : 0                // 白板只畫一塊：不留上方空白
        hLine.backgroundColor = lineColor
        hLine.frame = CGRect(x: 0, y: topGap, width: w, height: lw)
        rowsRep.frame = bounds
        rowsRep.instanceCount = max(Int((h - topGap) / rowStep) + 1, 1)
        rowsRep.instanceTransform = CATransform3DMakeTranslation(0, rowStep, 0)

        // 點狀紙
        let r = max(0.9, gridStep * 0.06)
        dot.backgroundColor = PaperRenderer.dotColor(paper).cgColor
        dot.cornerRadius = r
        dot.frame = CGRect(x: gridStep - r, y: gridStep - r, width: r * 2, height: r * 2)
        dotColsRep.frame = bounds
        dotColsRep.instanceCount = max(Int(w / gridStep) - 1, 1)
        dotColsRep.instanceTransform = CATransform3DMakeTranslation(gridStep, 0, 0)
        dotRowsRep.frame = bounds
        dotRowsRep.instanceCount = max(Int(h / gridStep) - 1, 1)
        dotRowsRep.instanceTransform = CATransform3DMakeTranslation(0, gridStep, 0)
    }
}

/// 紙張、封面的畫法（匯出 PDF、縮圖、新建畫面的預覽用）
@MainActor
enum PaperRenderer {
    /// 格子、橫線的實際間距（頁面座標；A4 寬約 30 格，約 7 公釐）
    static let gridUnit: CGFloat = referencePageWidth / 30
    static let narrowLine: CGFloat = referencePageWidth / 30
    static let wideLine: CGFloat = referencePageWidth / 22

    /// 封面右邊的橫線：上面兩條、下面四條
    static func coverLineRect(_ i: Int, width w: CGFloat, height h: CGFloat, thickness: CGFloat) -> CGRect {
        let ys: [CGFloat] = [0.10, 0.13, 0.62, 0.66, 0.70, 0.74]
        let y = h * ys[min(max(i, 0), ys.count - 1)]
        return CGRect(x: w * 0.55, y: y, width: w * 0.45, height: thickness)
    }

    static func background(_ paper: PaperStyle) -> UIColor {
        switch paper.color {
        case 1: return UIColor.white
        case 2: return UIColor(red: 0.99, green: 0.97, blue: 0.89, alpha: 1)
        default: return UIColor(white: 0.19, alpha: 1)
        }
    }

    /// 文字方塊的底（v12.17.78）：1 跟紙一樣、2 比紙深一點（深色紙＝接近 Claude 對話的底）；0＝沒有
    static func plate(_ level: Int, paper: PaperStyle) -> UIColor? {
        switch level {
        case 1: return background(paper)
        case 2: return paper.isDark ? UIColor(white: 0.12, alpha: 1)
            : paper.color == 2 ? UIColor(red: 0.95, green: 0.92, blue: 0.82, alpha: 1) : UIColor(white: 0.94, alpha: 1)
        default: return nil
        }
    }

    /// 這一頁上的方塊的底；課本 PDF 是白紙、封面是深色。整個填滿的不用底
    static func plate(_ box: TextBox, page: NotePage) -> UIColor? {
        guard let level = box.back, level > 0, box.fill == nil || (box.fillMode ?? 0) != 0 else { return nil }
        let paper = page.pdf != nil ? PaperStyle(pattern: 0, color: 1) : page.cover != nil ? PaperStyle(pattern: 0, color: 0) : page.paperStyle
        return plate(level, paper: paper)
    }

    static func lineColor(_ paper: PaperStyle) -> UIColor {
        paper.isDark ? UIColor(white: 0.32, alpha: 1) : UIColor(red: 0.78, green: 0.81, blue: 0.86, alpha: 1)
    }

    static func dotColor(_ paper: PaperStyle) -> UIColor {
        paper.isDark ? UIColor(white: 0.45, alpha: 1) : UIColor(white: 0.62, alpha: 1)
    }

    /// 畫進目前的繪圖區（UIGraphicsImageRenderer、PDF 匯出裡都能用）；pageWidth：頁面實際寬度
    static func draw(_ paper: PaperStyle, cover: Int?, in rect: CGRect, pageWidth: CGFloat) {
        let w = rect.width
        let k = w / max(pageWidth, 1)
        if let c = cover {
            let t = coverTemplate(c)
            uiColor(hex: t.color).setFill()
            UIRectFill(rect)
            let spineColor: UIColor = t.spine.map { uiColor(hex: $0) } ?? UIColor(white: 0, alpha: 0.22)
            spineColor.setFill()
            UIRectFill(CGRect(x: rect.minX + w * 0.08, y: rect.minY, width: w * 0.035, height: rect.height))
            if t.lines {
                let deco: UIColor = coverIsLight(t) ? UIColor(white: 0, alpha: 0.15) : UIColor(white: 1, alpha: 0.25)
                deco.setFill()
                for i in 0..<6 {
                    UIRectFill(coverLineRect(i, width: w, height: rect.height, thickness: max(0.5, k))
                        .offsetBy(dx: rect.minX, dy: rect.minY))
                }
            }
            return
        }
        background(paper).setFill()
        UIRectFill(rect)
        let lw = max(0.3, 0.5 * k)
        let step = gridUnit * k
        // v12.9.1 修閃退：白板的縮圖（整張 100×100 張 A4 縮成 200 點寬）每一格不到 0.1 點，
        // 點狀紙會一次做出幾百萬個小圓，記憶體吃光，主畫面一畫封面就閃退。
        // 現在：只畫看得到的範圍（畫布裁切的那一塊），格子小於 3 點或數量太多就不畫紋理（反正看不出來）
        var area = rect
        if let clip = UIGraphicsGetCurrentContext()?.boundingBoxOfClipPath {
            area = rect.intersection(clip)
        }
        guard !area.isNull, area.width > 0, area.height > 0, step >= 3,
              (area.width / step) * (area.height / step) <= 40_000 else { return }
        // 從看得到的範圍開始畫，但格子仍對齊整頁的原點
        func first(_ lo: CGFloat, _ origin: CGFloat, _ s: CGFloat) -> CGFloat {
            origin + max(0, ((lo - origin) / s).rounded(.down)) * s
        }
        let path = UIBezierPath()
        switch paper.pattern {
        case 1:
            let r = max(0.5, step * 0.06)
            var y = max(rect.minY + step, first(area.minY, rect.minY, step))
            while y < min(rect.maxY - 1, area.maxY + step) {
                var x = max(rect.minX + step, first(area.minX, rect.minX, step))
                while x < min(rect.maxX - 1, area.maxX + step) {
                    path.append(UIBezierPath(ovalIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)))
                    x += step
                }
                y += step
            }
            dotColor(paper).setFill()
            path.fill()
            return
        case 2:
            var x = first(area.minX, rect.minX, step)
            while x <= min(rect.maxX, area.maxX + step) {
                path.move(to: CGPoint(x: x, y: area.minY))
                path.addLine(to: CGPoint(x: x, y: area.maxY))
                x += step
            }
            var y = first(area.minY, rect.minY, step)
            while y <= min(rect.maxY, area.maxY + step) {
                path.move(to: CGPoint(x: area.minX, y: y))
                path.addLine(to: CGPoint(x: area.maxX, y: y))
                y += step
            }
        case 3, 4:
            let rowStep = (paper.pattern == 3 ? narrowLine : wideLine) * k
            let y0 = rect.minY + rowStep * (paper.pattern == 3 ? 3 : 2)
            var y = max(y0, y0 + ((area.minY - y0) / rowStep).rounded(.down) * rowStep)
            while y <= min(rect.maxY, area.maxY + rowStep) {
                path.move(to: CGPoint(x: area.minX, y: y))
                path.addLine(to: CGPoint(x: area.maxX, y: y))
                y += rowStep
            }
        default:
            return
        }
        lineColor(paper).setStroke()
        path.lineWidth = lw
        path.stroke()
    }

    /// 小預覽圖（新建筆記本畫面用）
    static func preview(_ paper: PaperStyle, cover: Int?, size: CGSize, pageWidth: CGFloat) -> UIImage {
        UIGraphicsImageRenderer(size: size).image { _ in
            draw(paper, cover: cover, in: CGRect(origin: .zero, size: size), pageWidth: pageWidth)
        }
    }

    /// 「無封面」的預覽：淺灰虛線框
    static func noCover(size: CGSize) -> UIImage {
        UIGraphicsImageRenderer(size: size).image { _ in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2)
            UIColor(white: 0.97, alpha: 1).setFill()
            UIRectFill(rect)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: 6)
            path.lineWidth = 2
            path.setLineDash([6, 5], count: 2, phase: 0)
            UIColor(white: 0.78, alpha: 1).setStroke()
            path.stroke()
        }
    }
}


// MARK: - 9. 小元件：拉動新增的圓圈、概覽縮圖

final class PullIndicator: UIView {
    private let ring = CAShapeLayer()
    private let track = CAShapeLayer()
    private let icon = UIImageView(image: UIImage(systemName: "plus"))
    private let label = UILabel()
    private let text: String

    var progress: CGFloat = 0 {
        didSet {
            let p = min(max(progress, 0), 1)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ring.strokeEnd = p
            CATransaction.commit()
            alpha = p > 0.02 ? 1 : 0
            let full = p >= 1
            icon.tintColor = full ? .systemBlue : .gray
            label.text = full ? "放開以新增" : text
        }
    }

    init(text: String, width: CGFloat) {
        self.text = text
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: 84))
        isUserInteractionEnabled = false
        alpha = 0
        let circle = UIBezierPath(arcCenter: CGPoint(x: width / 2, y: 26), radius: 20,
                                  startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: true)
        for shape in [track, ring] {
            shape.path = circle.cgPath
            shape.fillColor = UIColor.clear.cgColor
            shape.lineWidth = 3
            shape.lineCap = .round
            layer.addSublayer(shape)
        }
        track.strokeColor = UIColor(white: 0.75, alpha: 1).cgColor
        ring.strokeColor = UIColor.systemBlue.cgColor
        ring.strokeEnd = 0
        icon.frame = CGRect(x: width / 2 - 11, y: 15, width: 22, height: 22)
        icon.contentMode = .scaleAspectFit
        icon.tintColor = .gray
        addSubview(icon)
        label.frame = CGRect(x: 0, y: 54, width: width, height: 22)
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 13)
        label.textColor = .gray
        label.text = text
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// 在背景畫 PDF 頁（v12.17.36）：自己一份 PDFDocument（只在這條佇列用），畫好的圖放進快取
final class PDFBackgroundRenderer: @unchecked Sendable {
    static let shared = PDFBackgroundRenderer()
    nonisolated(unsafe) static var syncForTest = false     // 自動測試：比較以前在主執行緒畫的樣子
    private let queue = DispatchQueue(label: "pdf.render", qos: .userInitiated)
    private var docs: [URL: PDFDocument] = [:]             // 只在 queue 裡用
    private let cache = NSCache<NSString, UIImage>()
    /// 排隊中、還有頁面在等的（v12.17.69）：快速翻過去的頁已經拆掉了，輪到時就不用畫，後面真的要看的才不會等很久
    private let waiting = LockedMap<UUID, Bool>()

    init() { cache.totalCostLimit = 180 * 1024 * 1024 }
    /// 記憶體不夠：畫好的圖和打開的 PDF 都放掉（PDF 自己也會越畫越吃記憶體），要用再打開
    func purge() {
        cache.removeAllObjects()
        queue.async { [self] in docs = [:] }
    }
    func cancel(_ ticket: UUID) { waiting[ticket] = nil }

    /// 寬度取整到 128 像素，縮放一點點不用重畫
    static func bucket(_ w: CGFloat) -> CGFloat { max(128, (w / 128).rounded(.up) * 128) }

    private func key(_ ref: PDFRef, _ w: CGFloat) -> NSString { "\(ref.file)#\(ref.index)#\(Int(w))" as NSString }

    func cached(_ ref: PDFRef, pixelWidth: CGFloat) -> UIImage? { cache.object(forKey: key(ref, pixelWidth)) }

    /// ticket：這次要畫的編號，不要了就 cancel
    func render(url: URL, ref: PDFRef, aspect: CGFloat, pixelWidth: CGFloat, ticket: UUID,
                done: @escaping @MainActor @Sendable (UIImage?) -> Void) {
        let k = key(ref, pixelWidth)
        waiting[ticket] = true
        queue.async { [self] in
            guard waiting.take(ticket) != nil else { return }
            let result: UIImage? = PowerLog.job("畫 PDF") { autoreleasepool {
                if let have = cache.object(forKey: k) { return have }
                let doc = docs[url] ?? PDFDocument(url: url)
                if let d = doc { docs[url] = d }
                guard let page = doc?.page(at: ref.index) else { return nil }
                let size = CGSize(width: pixelWidth, height: pixelWidth * aspect)
                let image = page.thumbnail(of: size, for: .mediaBox)
                cache.setObject(image, forKey: k, cost: Int(size.width * size.height * 4))
                return image
            } }
            Task { @MainActor in done(result) }
        }
    }

    /// 等畫好再繼續（縮圖用；v12.17.69）
    func image(url: URL, ref: PDFRef, aspect: CGFloat, pixelWidth: CGFloat) async -> UIImage? {
        await withCheckedContinuation { next in
            render(url: url, ref: ref, aspect: aspect, pixelWidth: pixelWidth, ticket: UUID()) { next.resume(returning: $0) }
        }
    }
}

/// 打開過的 PDF 留在記憶體裡，不用每次重讀
@MainActor
enum PDFStore {
    private static var cache: [String: PDFDocument] = [:]
    /// 記憶體不夠、App 進背景：打開過的課本都放掉，要用再打開（v12.17.69；以前打開過的一直留著，匯出、看目錄越多本越吃記憶體）
    static func purge() { cache = [:] }

    static func document(_ file: String) -> PDFDocument? {
        if let doc = cache[file] { return doc }
        guard let doc = PDFDocument(url: Store.pdfURL(file)) else { return nil }
        cache[file] = doc
        return doc
    }

    static func page(_ ref: PDFRef) -> PDFPage? {
        if let doc = cache[ref.file] { return doc.page(at: ref.index) }
        guard let doc = PDFDocument(url: Store.pdfURL(ref.file)) else { return nil }
        cache[ref.file] = doc
        return doc.page(at: ref.index)
    }

    /// PDF 那一頁的圖片；pixelWidth 是想要的像素寬度（PDFKit 會自動處理頁面方向）
    static func image(_ ref: PDFRef, aspect: CGFloat, pixelWidth: CGFloat) -> UIImage? {
        guard let page = page(ref) else { return nil }
        let w = max(pixelWidth, 1)
        return page.thumbnail(of: CGSize(width: w, height: w * aspect), for: .mediaBox)
    }

    /// 把 PDF 的某一頁畫進 rect（白底）
    static func draw(_ ref: PDFRef, in cg: CGContext, rect: CGRect, pixelWidth: CGFloat) {
        UIColor.white.setFill()
        cg.fill(rect)
        image(ref, aspect: rect.height / max(rect.width, 1), pixelWidth: pixelWidth)?.draw(in: rect)
    }
}

/// 畫一整張頁面（背景 + 筆跡），給概覽縮圖和匯出 PDF 用
@MainActor
enum PageRenderer {
    /// 首頁封面（v12.17.48，使用者：回首頁、進資料夾卡住）：筆跡圖、圖片、數學式先在背景準備好，
    /// 主執行緒畫封面時只貼上去，不讀檔、不畫筆跡。nil＝一般的畫法（匯出、概覽）
    struct CoverAssets: @unchecked Sendable {
        var images: [String: UIImage] = [:]
        var ink: UIImage?
        var pdf: UIImage?                // 課本那一頁（v12.17.69；以前只有這個還在主執行緒畫）
        var skipTexts = false            // 超大的白板：文字方塊小到看不見，不畫（以前 800 多個方塊每個都量字）
    }
    static var coverAssets: CoverAssets?

    static func drawGrid(in cg: CGContext, rect: CGRect) {
        UIColor(white: 0.19, alpha: 1).setFill()
        cg.fill(rect)
        let step = rect.width / 30
        let grid = UIBezierPath()
        var x = rect.minX
        while x <= rect.maxX {
            grid.move(to: CGPoint(x: x, y: rect.minY))
            grid.addLine(to: CGPoint(x: x, y: rect.maxY))
            x += step
        }
        var y = rect.minY
        while y <= rect.maxY {
            grid.move(to: CGPoint(x: rect.minX, y: y))
            grid.addLine(to: CGPoint(x: rect.maxX, y: y))
            y += step
        }
        UIColor(white: 0.32, alpha: 1).setStroke()
        grid.lineWidth = 0.5
        grid.stroke()
    }

    /// region：只需要頁面上的這一塊（頁面座標；截圖、白板匯出用）。筆跡只畫這一塊，不然白板會畫出一張超大的圖
    static func draw(_ page: NotePage, in cg: CGContext, rect: CGRect, inkScale: CGFloat,
                     drawing override: PKDrawing? = nil, region: CGRect? = nil) {
        if let pdf = page.pdf {
            if let assets = coverAssets {
                UIColor.white.setFill()
                cg.fill(rect)
                assets.pdf?.draw(in: rect)
            } else {
                PDFStore.draw(pdf, in: cg, rect: rect, pixelWidth: page.spec.width * inkScale)
            }
        } else {
            PaperRenderer.draw(page.paperStyle, cover: page.cover, in: rect, pageWidth: page.spec.width)
        }
        drawImages(page, rect: rect, above: false)
        if let assets = coverAssets {
            if let ink = assets.ink {
                ink.draw(in: rect, blendMode: page.pdf != nil ? .multiply : .normal, alpha: 1)
            }
            drawImages(page, rect: rect, above: true)
            if !assets.skipTexts { drawTexts(page, rect: rect) }
            return
        }
        let drawing = override ?? Store.loadDrawing(page.id)
        if !drawing.strokes.isEmpty {
            let fullPage = CGRect(x: 0, y: 0, width: page.spec.width, height: page.spec.height)
            let area = (region ?? fullPage).intersection(fullPage)
            if !area.isNull, area.width > 0, area.height > 0 {
                var ink = UIImage()
                UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                    ink = drawing.image(from: area, scale: inkScale)
                }
                let k = rect.width / max(page.spec.width, 1)
                let target = CGRect(x: rect.minX + area.minX * k, y: rect.minY + area.minY * k,
                                    width: area.width * k, height: area.height * k)
                if page.pdf != nil {
                    ink.draw(in: target, blendMode: .multiply, alpha: 1)
                } else {
                    ink.draw(in: target)
                }
            }
        }
        drawImages(page, rect: rect, above: true)
        drawTexts(page, rect: rect)
    }

    /// 圖片（匯出、縮圖、截圖用）
    static func drawImages(_ fullPage: NotePage, rect: CGRect, above: Bool) {
        let page = MindFold.visible(fullPage)                  // 心智圖收起來的分支不畫（v12.16.0）
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let k = rect.width / max(page.spec.width, 1)
        for box in page.images ?? [] where box.above == above {
            if let assets = coverAssets {                          // 封面：只用背景讀好的小圖
                guard let image = assets.images[box.file] else { continue }
                let f = box.isMini ? box.miniRect : CGRect(x: box.x, y: box.y, width: box.width, height: box.height)
                ctx.saveGState()
                ctx.translateBy(x: rect.minX + f.midX * k, y: rect.minY + f.midY * k)
                if !box.isMini { ctx.rotate(by: box.rotation) }
                image.draw(in: CGRect(x: -f.width * k / 2, y: -f.height * k / 2, width: f.width * k, height: f.height * k))
                ctx.restoreGState()
                continue
            }
            // v12.17.44：首頁封面、小縮圖不讀原圖（以前白板封面會把板上每張原圖讀進記憶體而且一直留著）
            let need = box.shownSide * k * 3
            let small: UIImage? = need < 1024 && Store.imageCache[box.file] == nil
                ? ImageDisplay.decode(Store.imagesDir(page.id).appendingPathComponent(box.file), maxPixel: max(64, Int(need)))
                : nil
            guard let image = small ?? Store.loadImage(box.file, pageID: page.id) else { continue }
            if box.isMini {                                       // 縮成小圖：匯出、縮圖也畫小圖
                let r = box.miniRect
                let target = CGRect(x: rect.minX + r.minX * k, y: rect.minY + r.minY * k, width: r.width * k, height: r.height * k)
                if box.miniPart != nil { image.draw(in: target); continue }      // 整組的一塊（v12.17.85）
                let clip = UIBezierPath(roundedRect: target, cornerRadius: min(8 * k, target.width * 0.15))
                ctx.saveGState()
                clip.addClip()
                image.draw(in: target)
                ctx.restoreGState()
                UIColor(white: 1, alpha: 0.85).setStroke()
                clip.lineWidth = max(1.5 * k, 0.5)
                clip.stroke()
                continue
            }
            ctx.saveGState()
            ctx.translateBy(x: rect.minX + (box.x + box.width / 2) * k, y: rect.minY + (box.y + box.height / 2) * k)
            ctx.rotate(by: box.rotation)
            image.draw(in: CGRect(x: -box.width * k / 2, y: -box.height * k / 2, width: box.width * k, height: box.height * k))
            ctx.restoreGState()
        }
    }

    /// 截圖：把頁面的某一塊（頁面座標）畫成一張圖
    static func renderCrop(_ page: NotePage, crop: CGRect) -> UIImage {
        let scale: CGFloat = max(1.5, min(3, 2000 / max(page.spec.width, 1)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: crop.size, format: format).image { ctx in
            ctx.cgContext.translateBy(x: -crop.minX, y: -crop.minY)
            draw(page, in: ctx.cgContext, rect: CGRect(x: 0, y: 0, width: page.spec.width, height: page.spec.height),
                 inkScale: scale, region: crop)
        }
    }

    /// 文字方塊（匯出、縮圖用）
    /// 一個文字方塊的範圍（頁面座標，含留白）：資料裡只存寬度，高度要用字算出來
    static func textContentRect(_ t: TextBox, page: NotePage) -> CGRect {
        if t.sticky == true {
            // 便利貼（v12.15.12）：展開會擋到別的東西就畫成小圖示
            return stickyExpanded(t, page: page) ? stickyFullRect(t, page: page)
                : CGRect(x: t.x, y: t.y, width: TextBoxView.foldedSide, height: TextBoxView.foldedSide)
        }
        return plainContentRect(t, page: page)
    }

    /// 便利貼展開的範圍（含手寫要的高度）
    static func stickyFullRect(_ t: TextBox, page: NotePage) -> CGRect {
        var r = plainContentRect(t, page: page)
        var bottom = TextBoxView.stickyMinHeight
        if let data = t.ink, let ink = try? PKDrawing(data: data), !ink.strokes.isEmpty { bottom = max(bottom, ink.bounds.maxY + 10) }
        r.size.height = max(r.height, bottom)
        return r
    }

    /// 匯出、縮圖時便利貼要不要展開（v12.15.12，使用者：看會不會擋到其他字，不會擋到就展開）：
    /// 展開的範圍碰到課本上的字、筆跡、其他文字方塊或圖片，就畫成小圖示
    static func stickyExpanded(_ t: TextBox, page: NotePage) -> Bool {
        if let known = stickyMemo?[t.id] { return known }
        let open = stickyFits(t, page: page)
        stickyMemo?[t.id] = open
        return open
    }

    /// 畫一頁的文字方塊時，每張便利貼展不展開只算一次（v12.17.69；以前畫一次要算 4 次，每次都重讀整頁的筆跡、
    /// 重看整頁 PDF 的每個字：筆跡多的頁匯出、出縮圖很慢）
    private static var stickyMemo: [UUID: Bool]?

    /// 這一頁每一筆的範圍：同一段程式裡只讀一次，做完就丟
    private static var inkRectsNow: [UUID: [CGRect]] = [:]

    private static func inkRects(_ pageID: UUID) -> [CGRect] {
        if let known = inkRectsNow[pageID] { return known }
        let rects = Store.loadDrawing(pageID).strokes.map { $0.renderBounds }
        if inkRectsNow.isEmpty { DispatchQueue.main.async { inkRectsNow = [:] } }
        inkRectsNow[pageID] = rects
        return rects
    }

    private static func stickyFits(_ t: TextBox, page: NotePage) -> Bool {
        let f = stickyFullRect(t, page: page)
        for o in page.texts ?? [] where o.id != t.id && o.sticky != true {
            if textFrameRect(o, page: page).intersects(f) { return false }
        }
        for b in page.images ?? [] {
            let r = b.isMini ? b.miniRect : CGRect(x: b.x, y: b.y, width: b.width, height: b.height)
            if r.intersects(f) { return false }
        }
        if inkRects(page.id).contains(where: { $0.intersects(f) }) { return false }
        if let ref = page.pdf, let pdf = PDFStore.page(ref) {
            let box = pdf.bounds(for: .cropBox)
            let sx = box.width / max(page.spec.width, 1)
            let sy = box.height / max(page.spec.height, 1)
            let r = CGRect(x: box.minX + f.minX * sx, y: box.minY + (page.spec.height - f.maxY) * sy,
                           width: f.width * sx, height: f.height * sy)
            // 掃描的課本（整頁是圖）：看那一塊有沒有深色的東西
            if pdfHasMarks(ref, page: page, in: f) { return false }
            // 一個字一個字看：字的範圍碰到便利貼就算擋到（selection(for:) 只選到整個在裡面的字，蓋一半的會漏掉）
            if let text = pdf.string as NSString? {
                for i in 0 ..< pdf.numberOfCharacters {
                    if i < text.length, let scalar = UnicodeScalar(text.character(at: i)),
                       CharacterSet.whitespacesAndNewlines.contains(scalar) { continue }
                    if pdf.characterBounds(at: i).intersects(r) { return false }
                }
            }
        }
        return true
    }

    /// PDF 頁的某一塊（頁面座標）有沒有字、圖（深色的點超過一點點就算有）
    private static func pdfHasMarks(_ ref: PDFRef, page: NotePage, in f: CGRect) -> Bool {
        guard let cg = PDFStore.image(ref, aspect: page.spec.height / max(page.spec.width, 1), pixelWidth: 400)?.cgImage else {
            return false
        }
        let sx = CGFloat(cg.width) / max(page.spec.width, 1)
        let sy = CGFloat(cg.height) / max(page.spec.height, 1)
        let r = CGRect(x: f.minX * sx, y: f.minY * sy, width: f.width * sx, height: f.height * sy).integral
            .intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        guard !r.isEmpty, let crop = cg.cropping(to: r) else { return false }
        let w = min(Int(r.width), 80)
        let h = min(Int(r.height), 80)
        guard w > 0, h > 0 else { return false }
        var pixels = [UInt8](repeating: 255, count: w * h * 4)
        let drew: Bool = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drew else { return false }
        var dark = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let lum = (Int(pixels[i]) * 3 + Int(pixels[i + 1]) * 6 + Int(pixels[i + 2])) / 10
            if lum < 150 { dark += 1 }
        }
        return Double(dark) / Double(w * h) > 0.004
    }

    private static func plainContentRect(_ t: TextBox, page: NotePage) -> CGRect {
        var w = t.width
        var h: CGFloat
        if !t.text.isEmpty, MathRenderer.needsRender(t),
           let size = MathRenderer.shared.size(MathRenderer.request(for: t, pageWidth: textWrapWidth(page.spec))) {
            h = size.height / MathRenderer.scaleFactor
            if t.fixedWidth == nil { w = max(16, size.width / MathRenderer.scaleFactor) }
        } else {
            let size = TextSizes.size(t.text.isEmpty ? "輸入文字" : t.text, fontSize: t.fontSize, bold: t.bold, width: t.width + 2)
            h = max(ceil(size.height), TextBoxView.font(for: t, scale: 1).lineHeight)
        }
        let full = h + TextBoxView.insetY * 2
        return CGRect(x: t.x, y: t.y, width: w + TextBoxView.insetX * 2, height: t.window(full) ?? full)   // 固定高度的只有那麼高（v12.17.74）
    }

    /// 文字方塊的外框（有樣式的比文字大一圈）
    static func textFrameRect(_ t: TextBox, page: NotePage) -> CGRect {
        let content = textContentRect(t, page: page)
        return !t.hasPlate ? content : TextBoxStyle.frame(content: content, shape: t.shape ?? 1, scale: 1)
    }

    /// 文字方塊的外框樣式、方塊之間的連線（v12.13.0；匯出、縮圖用）
    static func drawTextStyles(_ page: NotePage, rect: CGRect) {
        let texts = page.texts ?? []
        guard texts.contains(where: { $0.hasPlate }) || !(page.links ?? []).isEmpty,
              let ctx = UIGraphicsGetCurrentContext() else { return }
        let k = rect.width / max(page.spec.width, 1)
        var frames: [UUID: CGRect] = [:]
        var linked: Set<UUID> = []                             // 有連線的方塊、圖片（v12.17.69：不用每個都把連線找一遍）
        for link in page.links ?? [] {
            linked.insert(link.from)
            linked.insert(link.to)
        }
        for t in texts where t.hasPlate || linked.contains(t.id) {
            let f = textFrameRect(t, page: page)
            frames[t.id] = CGRect(x: rect.minX + f.minX * k, y: rect.minY + f.minY * k, width: f.width * k, height: f.height * k)
        }
        for b in page.images ?? [] where linked.contains(b.id) {
            let f = b.isMini ? b.miniRect : CGRect(x: b.x, y: b.y, width: b.width, height: b.height)
            frames[b.id] = CGRect(x: rect.minX + f.minX * k, y: rect.minY + f.minY * k, width: f.width * k, height: f.height * k)
        }
        ctx.saveGState()
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        let laid = BoxLinkPath.layout(page.links ?? [], rects: frames, scale: k)
        for link in page.links ?? [] {
            guard let one = laid[link.id] else { continue }
            ctx.setStrokeColor(BoxLinkPath.color(link, dark: page.isDarkBackground).cgColor)
            ctx.setLineWidth(max(CGFloat(link.width ?? 2) * k, 0.5))
            ctx.setLineDash(phase: 0, lengths: link.dash == true ? [7 * k, 6 * k] : [])
            ctx.addPath(one.path)
            ctx.strokePath()
        }
        ctx.restoreGState()
        // 線上的字（v12.17.20）
        let paper = PaperRenderer.background(page.paperStyle)
        for link in page.links ?? [] {
            guard let one = laid[link.id] else { continue }
            let color = BoxLinkPath.labelColor(link, dark: page.isDarkBackground)
            if let text = link.label, !text.isEmpty, let r = one.label { BoxLinkPath.drawLabel(text, in: r, color: color, paper: paper, scale: k, size: link.labelPoint) }
            if let text = link.trunkLabel, !text.isEmpty, let r = one.trunkLabel { BoxLinkPath.drawLabel(text, in: r, color: color, paper: paper, scale: k, size: link.labelPoint) }
        }
        for t in texts where t.hasPlate {
            guard let f = frames[t.id] else { continue }
            if t.sticky == true && !stickyExpanded(t, page: page) {
                drawFoldedSticky(t, rect: f, scale: k)
            } else {
                TextBoxStyle.draw(t, rect: f, scale: k, plate: PaperRenderer.plate(t, page: page))
            }
        }
    }

    /// 收成小圖示的便利貼（匯出、縮圖）
    static func drawFoldedSticky(_ t: TextBox, rect: CGRect, scale k: CGFloat) {
        let side = TextBoxView.foldedSide * k
        let r = CGRect(x: rect.minX, y: rect.minY, width: side, height: side)
        let path = UIBezierPath(roundedRect: r, cornerRadius: 5 * k)
        (t.fill.map { TextBoxStyle.color($0) } ?? UIColor(red: 1, green: 0.9, blue: 0.45, alpha: 1)).setFill()
        path.fill()
        UIColor(white: 0, alpha: 0.18).setStroke()
        path.lineWidth = max(k, 0.5)
        path.stroke()
        if let icon = UIImage(systemName: "note.text")?.withTintColor(UIColor(white: 0.25, alpha: 1), renderingMode: .alwaysOriginal) {
            icon.draw(in: r.insetBy(dx: side * 0.2, dy: side * 0.22))
        }
    }

    static func drawTexts(_ fullPage: NotePage, rect: CGRect) {
        let page = MindFold.visible(fullPage)                  // 心智圖收起來的分支不畫（v12.16.0）
        let k = rect.width / max(page.spec.width, 1)
        let memoBefore = stickyMemo
        stickyMemo = [:]
        defer { stickyMemo = memoBefore }
        drawTextStyles(page, rect: rect)
        for t in page.texts ?? [] where t.sticky == true && stickyExpanded(t, page: page) {
            // 便利貼上的手寫（v12.15.12）
            guard let data = t.ink, let ink = try? PKDrawing(data: data), !ink.strokes.isEmpty else { continue }
            let b = ink.bounds
            var image = UIImage()
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                image = ink.image(from: b, scale: max(k * 2, 1))
            }
            image.draw(in: CGRect(x: rect.minX + (t.x + b.minX) * k, y: rect.minY + (t.y + b.minY) * k,
                                  width: b.width * k, height: b.height * k))
        }
        for t in page.texts ?? [] where !t.text.isEmpty {
            if t.sticky == true && !stickyExpanded(t, page: page) { continue }   // 收成小圖示的便利貼：字不畫
            // 固定高度的（v12.17.74）：畫最上面那一段，超出方塊的不畫
            let cut = t.viewHeight == nil ? nil : UIGraphicsGetCurrentContext()
            cut?.saveGState()
            defer { cut?.restoreGState() }
            if let c = cut {
                let r = plainContentRect(t, page: page)
                c.clip(to: CGRect(x: rect.minX + r.minX * k, y: rect.minY + r.minY * k, width: (r.width + 4) * k, height: r.height * k))
            }
            // 數學式：有排好的圖片就畫圖片
            if MathRenderer.needsRender(t),
               let image = MathRenderer.shared.cached(MathRenderer.request(for: t, pageWidth: textWrapWidth(page.spec))) {
                let f = MathRenderer.scaleFactor
                image.draw(in: CGRect(x: rect.minX + (t.x + TextBoxView.insetX) * k,
                                      y: rect.minY + (t.y + TextBoxView.insetY) * k,
                                      width: image.size.width / f * k, height: image.size.height / f * k))
                continue
            }
            let para = NSMutableParagraphStyle()
            para.alignment = TextBoxView.alignment(t.align)
            var attributes: [NSAttributedString.Key: Any] = [
                .font: TextBoxView.font(for: t, scale: k),
                .foregroundColor: t.color,
                .paragraphStyle: para
            ]
            if !t.isMarkdown { attributes.merge(UnderlineMark.attributes(t)) { _, new in new } }
            let box = CGRect(x: rect.minX + (t.x + TextBoxView.insetX) * k,
                             y: rect.minY + (t.y + TextBoxView.insetY) * k,
                             width: (t.width + 2) * k, height: 100_000)
            (t.text as NSString).draw(with: box, options: [.usesLineFragmentOrigin, .usesFontLeading],
                                      attributes: attributes, context: nil)
        }
    }
}

@MainActor
enum Thumbnail {
    /// 同時最多準備兩張（圖片很大時一起解碼會吃很多記憶體）
    private static let gate = DecodeGate(limit: 2)

    /// 縮圖（v12.17.48 首頁封面；v12.17.69 起概覽、縮略圖面板、選位置、歷史版本、白板卡片都用這個，以前那些在主執行緒
    /// 一張一張整頁畫，筆跡、圖片多的本子捲一下停一下）：讀檔、畫筆跡、解碼圖片、PDF 都在背景做，主執行緒只貼圖（幾毫秒）。
    /// load：筆跡從哪裡讀（歷史版本讀它自己的）。等的時候格子捲走了（工作取消）就不畫，回傳 nil
    static func make(for page: NotePage, width: CGFloat, load: (@Sendable () -> PKDrawing)? = nil) async -> UIImage? {
        let k = width / max(page.spec.width, 1)
        let inkScale = k * 2
        let skipTexts = k * 16 < 1.2                         // 一般字級畫出來不到 1 像素多：白板封面
        // 數學式：主執行緒只算檔名（不讀檔），背景讀進來放進記憶體
        var mathFiles: [(String, URL)] = []
        if !skipTexts {
            for t in page.texts ?? [] where !t.text.isEmpty && MathRenderer.needsRender(t) {
                if let file = MathRenderer.shared.uncachedFile(MathRenderer.request(for: t, pageWidth: textWrapWidth(page.spec))) {
                    mathFiles.append(file)
                }
            }
        }
        let pageID = page.id
        let spec = page.spec
        let boxes = (page.images ?? []).map { ($0.file, $0.shownSide) }
        let screenScale = UIScreen.main.scale
        let pdf = page.pdf
        let started = CFAbsoluteTimeGetCurrent()
        let needMath = mathFiles
        let ready: (PageRenderer.CoverAssets, [(String, UIImage)])? = await gate.run {
            if Task.isCancelled { return nil }
            var a = PageRenderer.CoverAssets()
            a.skipTexts = skipTexts
            if let ref = pdf {
                a.pdf = await PDFBackgroundRenderer.shared.image(url: Store.pdfURL(ref.file), ref: ref,
                                                                 aspect: spec.height / max(spec.width, 1), pixelWidth: width * 2)
            }
            let dir = Store.imagesDir(pageID)
            for (file, side) in boxes where a.images[file] == nil {
                let need = max(64, Int(side * k * 3))
                if let image = ImageDisplay.decode(dir.appendingPathComponent(file), maxPixel: min(need, 1024)) { a.images[file] = image }
            }
            let drawing = load?() ?? Store.loadDrawing(pageID)
            if !drawing.strokes.isEmpty {
                let full = CGRect(x: 0, y: 0, width: spec.width, height: spec.height)
                var ink = UIImage()
                UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                    ink = NotebookView.renderInkOffMain(drawing, region: full, pxPerPt: inkScale)
                }
                a.ink = ink
            }
            var math: [(String, UIImage)] = []
            for (key, url) in needMath {
                if let data = try? Data(contentsOf: url), let image = UIImage(data: data, scale: screenScale) { math.append((key, image)) }
            }
            return (a, math)
        }
        guard let assets = ready else { return nil }
        for (key, image) in assets.1 { MathRenderer.shared.remember(key, image) }
        let mainStart = CFAbsoluteTimeGetCurrent()
        PageRenderer.coverAssets = assets.0
        defer { PageRenderer.coverAssets = nil }
        let image = Self.image(for: page, width: width)
        PerfLog.note("縮圖", ms: (CFAbsoluteTimeGetCurrent() - mainStart) * 1000,
                     detail: "背景 \(Int((mainStart - started) * 1000)) ms")
        return image
    }

    static func image(for page: NotePage, width: CGFloat, drawing: PKDrawing? = nil) -> UIImage {
        let size = CGSize(width: width, height: width * page.spec.height / max(page.spec.width, 1))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true                     // 頁面一定有底色
        format.preferredRange = .standard        // 一個點 4 位元組就夠（iPad 的螢幕預設會用 8）
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            PageRenderer.draw(page, in: ctx.cgContext, rect: CGRect(origin: .zero, size: size),
                              inkScale: width / max(page.spec.width, 1) * 2, drawing: drawing)
        }
    }
}

/// 心智圖折疊的圓圈（v12.16.1）：摸得到的範圍比看到的大一圈
final class FoldButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -8, dy: -8).contains(point)
    }
}


/// 頁面上的圖片怎麼顯示（v12.17.7，使用者：筆跡、圖片多的筆記本變慢）。
/// 以前每張圖都用原圖（最大 2400 像素）在主執行緒讀、第一次畫的時候才解碼，快取也沒上限：
/// 圖一多，捲動、打開頁面都會卡，記憶體也越吃越多。現在：
/// - 在背景讀、解碼好才放上去（主執行緒不等）
/// - 照圖片在頁面上的大小縮小（夠放大 3 倍看），小卡片不會解碼一張大圖
/// - 快取有上限（約 160 MB），用不到的自己清掉
/// 匯出、裁剪、選取時的大圖還是用 Store.loadImage 的原圖
/// 同時最多幾件事（解碼圖片用；v12.17.44）
actor DecodeGate {
    private let limit: Int
    private var running = 0
    private var queue: [CheckedContinuation<Void, Never>] = []
    init(limit: Int) { self.limit = limit }

    func run<T: Sendable>(_ work: @Sendable () async -> T) async -> T {
        if running >= limit {
            await withCheckedContinuation { queue.append($0) }
        } else {
            running += 1
        }
        let result = await work()
        if queue.isEmpty { running -= 1 } else { queue.removeFirst().resume() }   // 名額直接交給下一個
        return result
    }
}

/// App 進背景（v12.17.46，閃退報告：App 在背景時記憶體 2.3 GB、配置失敗）：
/// 排隊中的存檔寫完，快取的圖全部放掉（畫面上的圖片、數學式自己還拿著，回來不用重讀）
@MainActor
enum MemoryTrim {
    static func enteredBackground() {
        VoiceGuard.ended()                             // 在背景被系統關掉很平常，不算語音模型的錯（v12.17.70）
        Store.finishSavesInBackground()                // v12.17.69：不讓主執行緒等（筆跡多的白板要好幾秒），跟系統要時間在背景寫完
        warned()
        NotificationCenter.default.post(name: trimmed, object: nil)
    }

    /// 記憶體不夠的警告：只放掉可以重讀的快取
    static func warned() {
        ImageDisplay.purge()
        Store.imageCache.removeAll()
        MathRenderer.shared.purgeMemory()
        PDFBackgroundRenderer.shared.purge()
        PDFStore.purge()
        if !VoiceInput.shared.running { VoiceEngine.shared.release() }     // 語音模型很大（v12.17.70）
    }
    static let trimmed = Notification.Name("MemoryTrimmed")
}

enum ImageDisplay {
    static func purge() { cache.removeAllObjects() }
    /// 同一個檔名換了內容（白板卡片的封面）：各種大小的舊圖都不要了（v12.17.69；以前縮放之後會變回舊的封面）
    static func forget(_ file: String) { for level in levels { cache.removeObject(forKey: "\(file)@\(level)" as NSString) } }
    nonisolated(unsafe) private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = 160 * 1024 * 1024
        return c
    }()

    /// 這張圖要解碼到多大（長邊像素）。v12.17.16（使用者：白板上的截圖字糊）：照實際在螢幕上的像素算
    /// （長邊 × 頁面→螢幕倍率 × 螢幕 scale × 1.25），量化成幾個級距，最大 4096（原圖比較小就不會放大）。
    /// factor＝頁面座標 1 點在螢幕上幾個像素；不知道（還沒放上畫面）就照舊的 ×3
    static let levels = [256, 512, 1024, 2048, 3072, 4096]
    static func pixelSize(_ box: ImageBox, factor: CGFloat? = nil) -> Int {
        let side = box.shownSide
        let need = side * (factor ?? 3) * (factor == nil ? 1 : 1.25)
        return levels.first { CGFloat($0) >= need } ?? 4096
    }

    @MainActor
    static func show(_ box: ImageBox, pageID: UUID, in view: UIImageView, size: Int) {
        let key = "\(box.file)@\(size)" as NSString
        view.accessibilityIdentifier = key as String              // 記著這個 view 現在要的是哪一張（換圖之後舊的結果不要放上去）
        if let hit = cache.object(forKey: key) {
            view.image = hit
            return
        }
        if let full = Store.imageCache[box.file] {              // 剛貼上、剛裁剪的：記憶體裡已經有原圖，先用
            view.image = full
        }
        let url = Store.imagesDir(pageID).appendingPathComponent(box.file)
        let file = box.file
        let wanted = key as String
        // v12.17.44（閃退報告：打開白板時 8 條執行緒同時在解碼大 PNG，記憶體用完 → 當掉）：
        // 同一張同一個大小只解碼一次，其他的等它；全部排隊，同時最多 2 張；輪到時已經不要了就跳過
        let waiter = Waiter(view: view, file: file, pageID: pageID)
        if inFlight[wanted] != nil { inFlight[wanted]?.append(waiter); return }
        inFlight[wanted] = [waiter]
        Task { @MainActor in
            let image: UIImage? = await gate.run {
                let wantedNow = await MainActor.run { stillWanted(wanted) }
                return wantedNow ? decode(url, maxPixel: size) : nil
            }
            let waiters = inFlight.removeValue(forKey: wanted) ?? []
            if let image = image {
                let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
                cache.setObject(image, forKey: wanted as NSString, cost: cost)
            }
            for w in waiters {
                guard let view = w.view, view.accessibilityIdentifier == wanted else { continue }
                if let image = image {
                    view.image = image
                } else if view.image == nil {
                    view.image = Store.loadImage(w.file, pageID: w.pageID)     // 讀不到就照舊的方法
                }
            }
        }
    }

    private struct Waiter {
        weak var view: UIImageView?
        let file: String
        let pageID: UUID
    }
    @MainActor private static var inFlight: [String: [Waiter]] = [:]
    private static let gate = DecodeGate(limit: 2)

    /// 排隊期間頁面關掉、換圖了：還有沒有哪個 view 要這張
    @MainActor private static func stillWanted(_ key: String) -> Bool {
        (inFlight[key] ?? []).contains { $0.view?.accessibilityIdentifier == key }
    }

    /// 讀成總像素不超過 maxPixels 的圖（給 Vision 用；v12.17.44）
    nonisolated static func decodeLimited(_ url: URL, maxPixels: CGFloat) -> CGImage? {
        if let fresh = Store.waitingImage(url.lastPathComponent), let cg = fresh.cgImage {   // 還沒寫進檔案（v12.17.69）
            let k = min(1, sqrt(maxPixels / CGFloat(max(cg.width * cg.height, 1))))
            return shrink(fresh, maxPixel: Int(CGFloat(max(cg.width, cg.height)) * k))?.cgImage
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? CGFloat, let h = props[kCGImagePropertyPixelHeight] as? CGFloat,
              w > 0, h > 0 else { return nil }
        let k = min(1, sqrt(maxPixels / (w * h)))
        return decode(url, maxPixel: Int(max(w, h) * k))?.cgImage
    }

    /// 記憶體裡的圖縮小（照圖的方向畫正；v12.17.69）
    nonisolated static func shrink(_ image: UIImage, maxPixel: Int) -> UIImage? {
        let w = image.size.width * image.scale, h = image.size.height * image.scale
        guard w >= 1, h >= 1 else { return nil }
        let k = min(1, CGFloat(max(maxPixel, 1)) / max(w, h))
        if k >= 1, image.imageOrientation == .up { return image.preparingForDisplay() ?? image }
        let size = CGSize(width: max(1, (w * k).rounded()), height: max(1, (h * k).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }

    /// 匯入的圖（相簿、「檔案」、拖進來、Claude 放的）：直接讀成長邊最多 maxSide 像素、轉正的圖（在背景叫；v12.17.69）
    nonisolated static func importable(_ data: Data, maxSide: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else {
            return UIImage(data: data).map { downscaled($0, maxSide: CGFloat(maxSide)) }
        }
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return UIImage(data: data).map { downscaled($0, maxSide: CGFloat(maxSide)) }
        }
        let image = UIImage(cgImage: cg)
        // 照片沒有透明就存成 JPEG；縮過的截圖（PNG）照舊存成 PNG，字的邊緣不會糊
        let type = (CGImageSourceGetType(source) as String?) ?? ""
        let clear = (props[kCGImagePropertyHasAlpha] as? Bool ?? false) || (type == "public.png" && max(w, h) > maxSide)
        return clear == hasAlpha(image) ? image : redraw(image, size: image.size, opaque: !clear)
    }

    nonisolated static func hasAlpha(_ image: UIImage) -> Bool {
        switch image.cgImage?.alphaInfo {
        case CGImageAlphaInfo.none?, .noneSkipFirst?, .noneSkipLast?: return false
        default: return true
        }
    }

    /// 長邊超過 maxSide 像素就等比例縮小（順便把照片的方向轉正）。
    /// v12.17.69：照片縮小後維持沒有透明。以前縮過的一律變成「有透明」、存成 PNG，一張照片八、九 MB（JPEG 約十分之一）
    nonisolated static func downscaled(_ image: UIImage, maxSide: CGFloat, lossless: Bool = false) -> UIImage {
        let w = image.size.width * image.scale
        let h = image.size.height * image.scale
        let longest = max(w, h)
        guard longest > maxSide, longest > 0 else { return image }
        let k = maxSide / longest
        return redraw(image, size: CGSize(width: max(1, floor(w * k)), height: max(1, floor(h * k))), opaque: !lossless && !hasAlpha(image))
    }

    private nonisolated static func redraw(_ image: UIImage, size: CGSize, opaque: Bool) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = opaque
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }

    /// 用 ImageIO 直接讀成縮小、已解碼的圖（不會先把整張大圖讀進記憶體）
    nonisolated static func decode(_ url: URL, maxPixel: Int) -> UIImage? { PowerLog.job("讀圖片") { read(url, maxPixel: maxPixel) } }

    nonisolated private static func read(_ url: URL, maxPixel: Int) -> UIImage? {
        if let fresh = Store.waitingImage(url.lastPathComponent) { return shrink(fresh, maxPixel: maxPixel) }   // 還沒寫進檔案（v12.17.69）
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        // 系統做不出縮圖（v12.17.69，模擬器上遇到）：整張讀進來自己縮。以前就回傳失敗 → 畫面直接放整張原圖，圖多的白板會一直留著大圖
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            decodeFallbacks += 1
            return UIImage(contentsOfFile: url.path).flatMap { shrink($0, maxPixel: maxPixel) }
        }
        return UIImage(cgImage: cg)
    }
    /// 自動測試：系統縮圖失敗、改用自己縮的有幾次（只是統計，不用很準）
    nonisolated(unsafe) static var decodeFallbacks = 0

    /// 自動測試（imageboard）：同一個檔案用幾種讀法各讀一次，看哪一種失敗
    nonisolated static func decodeReport(_ url: URL) -> String {
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return "檔案 \(bytes ?? -1) 位元組，開不起來"
        }
        func thumb(_ size: Int, now: Bool) -> String {
            let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                      kCGImageSourceShouldCacheImmediately: now, kCGImageSourceThumbnailMaxPixelSize: size]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, o as CFDictionary).map { "\($0.width)×\($0.height)" } ?? "失敗"
        }
        let whole = CGImageSourceCreateImageAtIndex(source, 0, nil).map { "\($0.width)×\($0.height)" } ?? "失敗"
        let ui = UIImage(contentsOfFile: url.path).map { "\(Int($0.size.width))×\(Int($0.size.height))" } ?? "失敗"
        let type = (CGImageSourceGetType(source) as String?) ?? "?"
        let status = CGImageSourceGetStatus(source).rawValue
        let parts: [String] = ["檔案 \(bytes ?? -1) 位元組、\(type)、狀態 \(status)", "縮圖 512：\(thumb(512, now: true))",
                               "縮圖 512 晚點解碼：\(thumb(512, now: false))", "縮圖 2048：\(thumb(2048, now: true))", "整張：\(whole)", "UIImage：\(ui)"]
        return parts.joined(separator: "；")
    }
}
