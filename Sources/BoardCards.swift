import SwiftUI
import UIKit
import PencilKit
import UniformTypeIdentifiers

// BoardCards.swift：白板上的筆記本（v12.12.0）
// （筆記 App 的一部分；版本號與檔案清單在 ContentView.swift 開頭）
//
// 卡片：白板上的一張「帶連結的圖片」（ImageBox.link＝筆記本的編號；圖是封面＋標題）。
//   所以移動、縮放、刪除、復原、跟著區塊搬、匯出都跟一般圖片一樣，不用另外寫一套。
//   v12.12.3（照 GUGA，使用者給了截圖）：平常卡片上沒有按鈕；點一下（或長按）選取，選取後左上角才出現兩顆——
//   第一顆開浮動視窗、第二顆直接在卡片上預覽（可以翻頁；再按一次回到封面）。按鈕畫在選取框 ImageEditorView 上。
// 浮動視窗：固定在畫面上（不跟著白板捲動），裡面是完整的筆記本（NotebookEditorView 的內嵌模式）。
//   可以同時開好幾個（最多 3 個，超過會收掉最早開的）；抓上面那一條移動、右下角拉大小、可以開成分頁。
//   筆盒用白板的那一個：選什麼筆，視窗裡就用什麼筆。
// 筆記本的「家」：NotebookMeta.boardID 有值＝家在那張白板裡，首頁不列出來
//   （檔案還是放在白板所在的資料夾裡，只是首頁不顯示）。首頁長按白板 →「白板裡的檔案」可以單獨打開、搬回首頁。

/// 白板要放卡片的請求（NotebookView 提出；NotebookEditorView 手上有 LibraryModel，由它完成）
enum CardRequest: Equatable {
    case newNotebook       // 新筆記本（家在這張白板裡）
    case importExisting    // 現有的筆記本（只是連結，家不變）
    case importPDF         // 匯入一份 PDF（家在這張白板裡）
    case newBoard          // 子白板（v12.14.0）：新的白板，家在這張白板裡
    case importBoard       // 現有的白板（只是連結，家不變）
    case closeWindow(UUID) // 關掉這一本的浮動視窗（v12.18.0：上一步把子白板收回去）
}

/// 要打開哪一本的浮動視窗（stamp 每次加一，同一本連點兩次也會通知）
struct CardOpen: Equatable {
    let notebookID: UUID
    let stamp: Int
    var jump: WindowJump? = nil       // 打開後跳到哪一頁的哪一塊（白板上剪下來的圖的 ‹；v12.15.0）
    var chapter: ChapterRef? = nil    // 章節分冊的卡片（v12.17.36）
    var card: UUID? = nil             // 哪一張卡片（分冊的範圍改了要記回卡片）
}

/// 浮動視窗裡的筆記本要跳到哪裡（stamp 每次不一樣，同一個地方按兩次也會跳）
struct WindowJump: Equatable {
    let page: UUID
    let rect: CGRect
    let stamp: Int
}

/// 書籤面板裡一個「剪去白板的」範圍（v12.15.1）
struct ClipLine: Identifiable {
    let row: Int
    let page: Int
    let pageID: UUID
    let clip: PageClip
    var id: UUID { clip.id }
}

/// 浮動視窗的樣子（v12.15.0）：浮著、整個白板（全屏）、左半邊（分屏）
enum BoardWindowMode: Equatable {
    case float, full, split
}

/// 一個開著的浮動視窗
struct BoardWindow: Identifiable, Equatable {
    let id = UUID()
    var meta: NotebookMeta
    var chapter: ChapterRef? = nil   // 章節分冊（v12.17.36）：只開大本的這一段
    var card: UUID? = nil            // 從哪一張卡片開的（分冊的範圍改了記回卡片）
    var frame: CGRect?          // 在白板畫面上的位置、大小；nil：還沒擺過，用預設的
    var mode = BoardWindowMode.float
    var jump: WindowJump? = nil
    var aspect: CGFloat? = nil  // 第一頁的高÷寬（v12.15.1：預設的視窗照這個比例，之後直接放大縮小就好）；白板：nil
    var split: CGFloat = 0.5    // 分屏時佔左邊多少（v12.15.2：右下角的 ‹› 可以拉）

    static func == (a: BoardWindow, b: BoardWindow) -> Bool {
        a.id == b.id && a.frame == b.frame && a.meta == b.meta && a.mode == b.mode && a.jump == b.jump
            && a.chapter == b.chapter && a.card == b.card
            && a.split == b.split && a.aspect == b.aspect     // v12.15.3：以前漏了 split，拉分隔線 SwiftUI 以為沒變、不重畫
    }
}

/// 卡片的圖：筆記本第一頁的縮圖（或正在預覽的那一頁），下面是標題；四個角是圓的
@MainActor
enum CardCover {
    static let width: CGFloat = 240
    static let captionHeight: CGFloat = 52
    /// 卡片的樣子改版就加一（打開白板時全部重畫一次；平常只重畫改過的那幾本；v12.17.69）
    static let revision = 1

    /// 子白板的小標籤（v12.18.0，使用者選的樣子：只有一條名稱）：圖示＋名稱＋↗。寬度照名稱長短，太長的後面「…」
    static let tagHeight: CGFloat = 36
    /// folded：收起來的那一種（v12.19.0；BoardPack.swift）：橘黃色、右邊是向下的箭頭（在原地打開）
    static func tag(_ caption: String, folded: Bool = false) -> UIImage {
        let tint = folded ? PackPeek.tint : UIColor(red: 0.45, green: 0.72, blue: 1, alpha: 1)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 17, weight: .semibold),
                                                    .foregroundColor: UIColor(white: 0.95, alpha: 1), .paragraphStyle: style]
        let words = (caption as NSString).size(withAttributes: attrs)
        let textWidth = min(max(words.width.rounded(.up), 34), 270)
        let size = CGSize(width: 12 + 23 + 8 + textWidth + 8 + 13 + 12, height: tagHeight)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 4                                         // 放大看也清楚
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let edge = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1), cornerRadius: 10)
            UIColor(white: 0.22, alpha: 1).setFill()
            edge.fill()
            edge.lineWidth = 1.6
            tint.setStroke()
            edge.stroke()
            func symbol(_ name: String, _ points: CGFloat, _ color: UIColor, centerX: CGFloat) {
                guard let image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: points, weight: .semibold))?
                    .withTintColor(color, renderingMode: .alwaysOriginal) else { return }
                image.draw(at: CGPoint(x: centerX - image.size.width / 2, y: (size.height - image.size.height) / 2))
            }
            symbol(folded ? "tray.full" : "rectangle.on.rectangle", 15, tint, centerX: 12 + 11.5)
            (caption as NSString).draw(in: CGRect(x: 43, y: (size.height - words.height) / 2, width: textWidth, height: words.height), withAttributes: attrs)
            symbol(folded ? "chevron.down" : "arrow.up.right", 11, UIColor(white: 0.68, alpha: 1), centerX: size.width - 12 - 6.5)
        }
    }

    /// 每一列的主頁（卡片上預覽翻頁用的頁）
    static func mainPages(_ data: NotebookData) -> [NotePage] {
        data.rows.compactMap { row in
            row.pages.indices.contains(row.mainIndex) ? row.pages[row.mainIndex] : row.pages.first
        }
    }

    /// 卡片看到的那一份：分冊只有那一段（v12.17.36）
    static func data(_ meta: NotebookMeta, _ chapter: ChapterRef?) -> NotebookData {
        let full = Store.loadNotebook(meta.id)
        guard let ref = chapter else { return full }
        return Chapters.subset(full, ref) ?? full
    }

    static func pageCount(_ meta: NotebookMeta, chapter: ChapterRef? = nil) -> Int {
        mainPages(data(meta, chapter)).count
    }

    /// 上次看到第幾頁（開始預覽時從這一頁看起）
    static func lastPageIndex(_ data: NotebookData) -> Int {
        guard let last = data.lastPage else { return 0 }
        return data.rows.firstIndex(where: { row in row.pages.contains(where: { $0.id == last }) }) ?? 0
    }

    /// 卡片上要畫的那一頁（白板沒有）；previewPage：在卡片上預覽第幾頁（從 0 開始），nil：封面（第一頁）
    private static func shownPage(_ data: NotebookData, _ pages: [NotePage], _ previewPage: Int?) -> NotePage? {
        guard data.board != true else { return nil }
        if let k = previewPage, pages.indices.contains(k) { return pages[k] }
        return pages.first
    }

    /// 當場畫（剛放上卡片時要用圖的大小）
    static func image(for meta: NotebookMeta, caption: String, previewPage: Int? = nil, chapter: ChapterRef? = nil) -> UIImage {
        let data = data(meta, chapter)
        let shown = shownPage(data, mainPages(data), previewPage)
        return compose(data, caption: caption, previewPage: previewPage, thumb: shown.map { Thumbnail.image(for: $0, width: width) })
    }

    /// 在背景準備（v12.17.69）：讀那一本、筆跡、圖片、PDF 都不在主執行緒。以前打開白板之後，板上每張卡片都在主執行緒
    /// 把那本整本讀一次、第一頁整頁畫一次，一張停一下。工作取消了回傳 nil
    static func make(for meta: NotebookMeta, caption: String, previewPage: Int? = nil, chapter: ChapterRef? = nil) async -> UIImage? {
        let id = meta.id
        let data = await Task.detached(priority: .userInitiated) { () -> NotebookDataBox in
            let full = Store.peekNotebook(id)
            return NotebookDataBox(data: chapter.flatMap { Chapters.subset(full, $0) } ?? full)
        }.value.data
        Store.register(data, id: id)
        var thumb: UIImage?
        if let page = shownPage(data, mainPages(data), previewPage) {
            thumb = await Thumbnail.make(for: page, width: width)
            if thumb == nil { return nil }
        }
        return compose(data, caption: caption, previewPage: previewPage, thumb: thumb)
    }

    private static func compose(_ data: NotebookData, caption: String, previewPage: Int?, thumb: UIImage?) -> UIImage {
        let pages = mainPages(data)
        let isBoard = data.board == true
        var coverHeight = width * 842 / 595
        if let first = pages.first, !isBoard {
            // 太長的頁（Markdown 頁會往下長）只取上面一段
            coverHeight = min(width * first.spec.height / max(first.spec.width, 1), width * 1.5)
        }
        let size = CGSize(width: width, height: coverHeight + captionHeight)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let full = CGRect(origin: CGPoint.zero, size: size)
            UIBezierPath(roundedRect: full, cornerRadius: 16).addClip()
            UIColor(white: 0.27, alpha: 1).setFill()                   // 標題那一條比白板的底色亮一點
            ctx.fill(full)
            let coverRect = CGRect(x: 0, y: 0, width: width, height: coverHeight)
            if let thumb = thumb {
                ctx.cgContext.saveGState()
                ctx.cgContext.clip(to: coverRect)
                let h = width * thumb.size.height / max(thumb.size.width, 1)
                if previewPage == nil || h <= coverHeight {
                    thumb.draw(in: CGRect(x: 0, y: 0, width: width, height: h))            // 寬度填滿、從上面開始
                } else {
                    let w = width * coverHeight / h                                         // 預覽：整頁縮到放得進去、置中
                    thumb.draw(in: CGRect(x: (width - w) / 2, y: 0, width: w, height: coverHeight))
                }
                ctx.cgContext.restoreGState()
            } else {
                let symbol = UIImage(systemName: isBoard ? "rectangle.dashed" : "book.closed",
                                     withConfiguration: UIImage.SymbolConfiguration(pointSize: 64, weight: .regular))?
                    .withTintColor(UIColor(white: 0.7, alpha: 1), renderingMode: .alwaysOriginal)
                if let symbol = symbol {
                    symbol.draw(at: CGPoint(x: coverRect.midX - symbol.size.width / 2, y: coverRect.midY - symbol.size.height / 2))
                }
            }
            // 預覽中：右上角寫第幾頁
            if let k = previewPage, !pages.isEmpty {
                let text = "\(min(k, pages.count - 1) + 1)/\(pages.count)" as NSString
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
                    .foregroundColor: UIColor.white
                ]
                let textSize = text.size(withAttributes: attrs)
                let pill = CGRect(x: width - textSize.width - 30, y: 10, width: textSize.width + 20, height: 24)
                UIColor(white: 0.1, alpha: 0.8).setFill()
                UIBezierPath(roundedRect: pill, cornerRadius: 12).fill()
                text.draw(at: CGPoint(x: pill.minX + 10, y: pill.midY - textSize.height / 2), withAttributes: attrs)
            }
            // 標題：靠左，最多兩行。v12.15.11（使用者：PDF 卡片名第二行不要變「…」）：
            // 以前段落設成 byTruncatingTail，整段只畫一行就「…」。改成換行；兩行放不下就把字縮小一點再試
            let style = NSMutableParagraphStyle()
            style.alignment = .left
            style.lineBreakMode = .byCharWrapping
            let box = CGRect(x: 12, y: coverHeight + 6, width: width - 24, height: captionHeight - 10)
            var attrs: [NSAttributedString.Key: Any] = [:]
            for size in [CGFloat(14), 12.5, 11] {
                attrs = [
                    .font: UIFont.systemFont(ofSize: size, weight: .medium),
                    .foregroundColor: UIColor(white: 0.92, alpha: 1),
                    .paragraphStyle: style
                ]
                let needed = (caption as NSString).boundingRect(with: CGSize(width: box.width, height: .greatestFiniteMagnitude),
                                                                options: [.usesLineFragmentOrigin], attributes: attrs, context: nil)
                if needed.height <= box.height { break }
            }
            (caption as NSString).draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                       attributes: attrs, context: nil)
            // 一圈亮一點的邊（v12.13.0）：空白的深色筆記本放在深色白板上，以前跟背景幾乎一樣，看起來像卡片不見了
            ctx.cgContext.resetClip()
            let edge = UIBezierPath(roundedRect: full.insetBy(dx: 1.5, dy: 1.5), cornerRadius: 14.5)
            edge.lineWidth = 3
            UIColor(white: 0.62, alpha: 1).setStroke()
            edge.stroke()
        }
    }
}

// MARK: - 浮動視窗

/// 浮動視窗交給裡面那本筆記本的動作：它工具列最左邊的「關閉、放大」
struct BoardWindowActions {
    let close: () -> Void
    let expand: () -> Void             // 全屏（v12.15.0：在白板上放大，不是開成分頁）
    let back: () -> Void               // 全屏、分屏時左上角的 ‹：回到浮著的大小
    let mode: BoardWindowMode
    let openCard: (UUID, WindowJump?) -> Void   // 視窗裡是白板：按它上面的卡片，交給外面的白板再開一個視窗（v12.13.0）
    // 剪刀「貼到白板」（v12.15.0）：圖、哪一本、哪一頁、頁面上的範圍、這個視窗現在在畫面上的位置；回傳貼上的那張圖
    let pasteToBoard: (UIImage, UUID, UUID, CGRect, CGRect) -> UUID?
    let revealOnBoard: (UUID, CGRect) -> Void   // 剪去白板的框 → 白板跳到那張圖（v12.15.2）
    let frame: CGRect                           // 這個視窗現在在畫面上的位置（v12.15.2：以前只記得剛開時的位置）；v12.15.3：螢幕（window）座標
    var tabsShown = false                       // 全屏時白板的分頁那一排有沒有叫回來（v12.15.3）
    var toggleTabs: (() -> Void)? = nil         // 全屏時左上的 ﹀／︿：叫回、收起分頁那一排
}

/// 視窗靠到哪一邊
enum BoardWindowSnap {
    case left, right, top, bottom, mini
}

/// 左下角那顆「收起視窗」（v12.17.85，使用者：收起、出現的動畫順一點）：視窗縮進那顆按鈕，再從那顆按鈕長出來。
/// 以前是在原地淡掉，跟按鈕看不出關係；而且每按一次，整個編輯畫面和視窗裡的筆記本都重算一次，第一格會頓。
/// 所以收起來的狀態自己放一個物件，只有 TuckFlight 在看，按下去只有「縮放、位移、透明度」在變
@MainActor
final class WindowTuck: ObservableObject {
    struct Look: Equatable {
        var ids: Set<UUID> = []                     // 收著的是哪幾個（收著的時候又開一個新的：新的照常彈出來）
        var small = false                           // 縮在按鈕那裡
        var faded = false                           // 看不到
        var moves = false                           // 這次的改變要不要動畫
    }
    @Published private(set) var look = Look()
    private(set) var tucked = false
    private(set) var point = CGPoint.zero           // 那顆按鈕的中心（螢幕座標）
    private var turn = 0

    static var slow: Double = 1                     // 自動測試：放慢幾倍，才拍得到中間幾格
    // v12.19.0：短一點（以前 0.36、0.4）
    static var into: Animation { .spring(response: 0.29 * slow, dampingFraction: 1) }
    static var outOf: Animation { .spring(response: 0.33 * slow, dampingFraction: 0.88) }
    static var fadeOut: Animation { .easeIn(duration: 0.1 * slow).delay(0.14 * slow) }
    static var fadeIn: Animation { .easeOut(duration: 0.1 * slow) }

    func set(_ on: Bool, windows: [UUID], at point: CGPoint, animated: Bool) {
        guard on != tucked else { return }
        tucked = on
        self.point = point
        turn += 1
        guard animated else {
            look = on ? Look(ids: Set(windows), faded: true) : Look()
            return
        }
        if UIAccessibility.isReduceMotionEnabled {  // 系統設定「減少動態效果」：只淡出、淡入
            look = Look(ids: on ? Set(windows) : look.ids, faded: on, moves: true)
        } else if on {
            look = Look(ids: Set(windows), small: true, faded: true, moves: true)
            // 縮好、看不到之後把大小放回來：收著的筆記本照樣用實際大小算圖片要多清楚、看得到哪裡
            after(0.5) { [self] in look = Look(ids: look.ids, faded: true) }
        } else if look.small {
            grow()                                  // 還在往裡面縮就按了：從現在的樣子回頭
        } else {
            look = Look(ids: look.ids, small: true, faded: true)      // 還看不到，先擺到按鈕那裡，下一格再長出來
            after(0.02, stretch: false) { [self] in grow() }
        }
    }

    private func grow() {
        look = Look(ids: look.ids, moves: true)
        after(0.75) { [self] in look = Look() }
    }

    /// 過一下再做；這中間又按了就不做
    private func after(_ seconds: Double, stretch: Bool = true, _ work: @escaping @MainActor () -> Void) {
        let mine = turn
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds * (stretch ? Self.slow : 1)) { [weak self] in
            guard let self, self.turn == mine else { return }
            work()
        }
    }
}

/// 縮放和位移合成一個變形，一起動。分開寫 .scaleEffect＋.offset 放進 .animation(_:body:) 的話，
/// 只有縮放會慢慢變，位移一下就跳到最後的位置（Mac 上量過）：視窗會先跳到畫面下面，拿出來時從左上角長出來
private struct TuckShape: GeometryEffect {
    var k: CGFloat
    var x: CGFloat
    var y: CGFloat

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(k, AnimatablePair(x, y)) }
        set {
            k = newValue.first
            x = newValue.second.first
            y = newValue.second.second
        }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: x, ty: y))
    }
}

/// 白板分屏時上面的工具列讓到右半邊；那個視窗先收到左下角的時候，工具列回到整個畫面寬（v12.17.86；以前還停在右半邊）。
/// 只有這裡在看「收起來沒有」，按下去整個編輯畫面才不用重算
struct SplitPad: ViewModifier {
    @ObservedObject var tuck: WindowTuck
    let window: UUID?                               // 分屏的是哪一個
    let pad: CGFloat

    static var width: CGFloat = 0                   // 自動測試用：工具列現在多寬

    func body(content: Content) -> some View {
        let look = tuck.look
        let away = look.faded && (window.map { look.ids.contains($0) } ?? false)
        return content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { Self.width = $0 }
            .modifier(SlidingPad(pad: away ? 0 : pad))
            .animation(look.moves ? WindowTuck.into : nil, value: away)
    }
}

/// 左邊的留白慢慢變，每一格真的照當下的寬度排。
/// 直接對 .padding 做動畫的話，版面一下子就排成最後的樣子，只有「前後都在」的東西會慢慢移；
/// 工具列寬、窄用的是不同的排法（ViewThatFits），換了一份就直接出現在最後的位置，看起來是用跳的（Mac 上量過）
private struct SlidingPad: ViewModifier, Animatable {
    var pad: CGFloat

    nonisolated var animatableData: CGFloat {
        get { pad }
        set { pad = newValue }
    }

    func body(content: Content) -> some View {
        content.padding(.leading, pad)
    }
}

/// 一個浮動視窗縮進左下角那顆按鈕、從那裡長出來
struct TuckFlight: ViewModifier {
    @ObservedObject var tuck: WindowTuck
    let id: UUID
    let center: CGPoint                             // 視窗的中心（這一層的座標）
    let width: CGFloat
    let origin: CGPoint                             // 這一層在螢幕上的左上角

    func body(content: Content) -> some View {
        let look = tuck.look
        let mine = look.ids.contains(id)
        let small = mine && look.small
        let hidden = mine && look.faded
        let k: CGFloat = small ? 40 / max(width, 40) : 1
        let x = small ? tuck.point.x - origin.x - center.x * k : 0
        let y = small ? tuck.point.y - origin.y - center.y * k : 0
        return content
            .animation(look.moves ? (look.faded ? WindowTuck.into : WindowTuck.outOf) : nil) { v in
                v.modifier(TuckShape(k: k, x: x, y: y))
            }
            .animation(look.moves ? (look.faded ? WindowTuck.fadeOut : WindowTuck.fadeIn) : nil) { v in
                v.opacity(hidden ? 0 : 1)
            }
            .allowsHitTesting(!hidden)
    }
}

/// 白板上所有開著的浮動視窗（蓋在白板上面、筆盒下面）
struct BoardWindowsLayer: View {
    @Binding var windows: [BoardWindow]
    let tuck: WindowTuck                           // 全部先收起來（還開著，只是看不到）；只有 TuckFlight 在看它
    let topExtend: CGFloat                         // 分屏時往上多蓋多少（白板工具列那一條的高度）
    let floatTop: CGFloat                          // 浮著的視窗最高可以到哪（v12.17.84：螢幕最上面，蓋過分頁和工具列）
    let snapTop: CGFloat                           // 選單「靠左半邊」這些：讓開工具列
    let tabsShown: Bool
    let toggleTabs: () -> Void
    let openCard: (UUID, WindowJump?) -> Void
    let pasteToBoard: (UIImage, UUID, UUID, CGRect, CGRect) -> UUID?   // 最後一個：那個視窗在畫面上的位置（貼的時候讓開）
    let revealOnBoard: (UUID, CGRect) -> Void
    let close: (BoardWindow) -> Void
    let openAsTab: (BoardWindow) -> Void
    let renameCard: (BoardWindow) -> Void
    let moveHome: (BoardWindow) -> Void
    let isInBoard: (BoardWindow) -> Bool

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                ForEach($windows) { $window in
                    BoardWindowView(window: $window, tuck: tuck, container: geo.size,
                                    origin: geo.frame(in: .global).origin,
                                    index: windows.firstIndex(where: { $0.id == window.id }) ?? 0,
                                    inBoard: isInBoard(window),
                                    topExtend: topExtend,
                                    floatTop: floatTop,
                                    snapTop: snapTop,
                                    tabsShown: tabsShown,
                                    toggleTabs: toggleTabs,
                                    openCard: openCard,
                                    pasteToBoard: pasteToBoard,
                                    revealOnBoard: revealOnBoard,
                                    close: { close(window) },
                                    toFront: { bringToFront(window.id) },
                                    openAsTab: { openAsTab(window) },
                                    renameCard: { renameCard(window) },
                                    moveHome: { moveHome(window) })
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            // 「收起視窗」在白板左下角那一排的第一顆（v12.15.0，照 GUGA；NotebookView.windowsButton）
        }
        // 下面一路到螢幕底（v12.15.3，使用者：分屏、全屏下面沒有滿版）
        .ignoresSafeArea(.container, edges: .bottom)
    }

    private func bringToFront(_ id: UUID) {
        guard let i = windows.firstIndex(where: { $0.id == id }), i != windows.count - 1 else { return }
        let w = windows.remove(at: i)
        windows.append(w)
    }
}

/// 一個浮動視窗（v12.12.3 照 GUGA 重排）：
/// 最上面中間三個點的小把手（點一下出選單：位置、模式、關閉；按住拖著移動），下面直接是筆記本（它的工具列最左邊是關閉、放大），
/// 右下角一小段弧線拉大小
struct BoardWindowView: View {
    @Binding var window: BoardWindow
    let tuck: WindowTuck
    let container: CGSize
    let origin: CGPoint                            // 這一層在螢幕上的左上角（貼到白板時換算視窗的位置）
    let index: Int
    let inBoard: Bool
    let topExtend: CGFloat
    let floatTop: CGFloat
    let snapTop: CGFloat
    let tabsShown: Bool
    let toggleTabs: () -> Void
    let openCard: (UUID, WindowJump?) -> Void
    let pasteToBoard: (UIImage, UUID, UUID, CGRect, CGRect) -> UUID?
    let revealOnBoard: (UUID, CGRect) -> Void
    let close: () -> Void
    let toFront: () -> Void
    let openAsTab: () -> Void
    let renameCard: () -> Void
    let moveHome: () -> Void
    @GestureState private var moveBy: CGSize = .zero
    @GestureState private var growBy: CGSize = .zero
    @State private var splitStart: CGFloat?
    @GestureState private var splitting = false    // 拉到一半被系統打斷也會自己歸零（v12.17.69）
    @State private var showMenu = false
    @State private var shown = false               // 打開時彈出來、關掉時縮回去

    static let minSize = CGSize(width: 440, height: 360)
    static let gripHeight: CGFloat = 26
    static let corner: CGFloat = 18
    static let spring = Animation.spring(response: 0.32, dampingFraction: 0.86)

    /// 還沒擺過的視窗：靠右、一個比一個往左下錯開
    static func defaultFrame(_ container: CGSize, _ index: Int, aspect: CGFloat? = nil) -> CGRect {
        var w = min(max(container.width * 0.6, minSize.width), 620, container.width - 24)
        var h = min(max(container.height * 0.62, minSize.height), container.height - 150)
        if let a = aspect, a > 0 {
            // 照頁面的比例（v12.15.1）：頁面寬約是視窗寬的 94%，上面加三個點那一條和工具列
            let chrome = gripHeight + 54
            let maxH = max(container.height - 50, minSize.height)
            w = min(max(container.width * 0.5, minSize.width), 600, container.width - 24)
            h = w * 0.94 * a + chrome + 20
            if h > maxH {
                h = maxH
                w = max((h - chrome - 20) / (0.94 * a), minSize.width)
            }
        }
        let shift = CGFloat(index) * 44
        let x = max(container.width - w - 84 - shift, 12)
        let y = min(24 + shift, max(container.height - h - 20, 12))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private func clamped(_ rect: CGRect) -> CGRect {
        var r = rect
        r.size.width = min(max(r.width, Self.minSize.width), max(container.width, Self.minSize.width))
        r.size.height = min(max(r.height, Self.minSize.height), max(container.height - floatTop - 4, Self.minSize.height))
        // 上面的把手至少留在畫面裡，才抓得回來；最高到螢幕上緣（v12.17.84：蓋在分頁、工具列上面）
        r.origin.x = min(max(r.minX, 160 - r.width), container.width - 160)
        r.origin.y = min(max(r.minY, floatTop), container.height - Self.gripHeight - 8)
        return r
    }

    private func snapFrame(_ snap: BoardWindowSnap, from base: CGRect) -> CGRect {
        let top: CGFloat = snapTop                 // 讓開最上面的分頁和工具列
        let margin: CGFloat = 10
        let fullH = max(container.height - top - margin, Self.minSize.height)
        let fullW = max(container.width - margin * 2, Self.minSize.width)
        let halfW = max((container.width - margin * 3) / 2, Self.minSize.width)
        let halfH = max((container.height - top - margin * 2) / 2, Self.minSize.height)
        switch snap {
        case .left: return CGRect(x: margin, y: top, width: halfW, height: fullH)
        case .right: return CGRect(x: container.width - margin - halfW, y: top, width: halfW, height: fullH)
        case .top: return CGRect(x: margin, y: top, width: fullW, height: halfH)
        case .bottom: return CGRect(x: margin, y: container.height - margin - halfH, width: fullW, height: halfH)
        case .mini: return CGRect(x: base.minX, y: base.minY, width: Self.minSize.width, height: Self.minSize.height)
        }
    }

    /// 縮回去再關（動畫做完才真的拿掉）
    private func animateOut(_ then: @escaping () -> Void) {
        withAnimation(.easeIn(duration: 0.16)) { shown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.17) { then() }
    }

    /// 浮著的時候的位置、大小
    private var floatFrame: CGRect { clamped(window.frame ?? Self.defaultFrame(container, index, aspect: window.aspect)) }

    /// 現在畫面上的位置、大小：全屏＝整個白板（白板的工具列下面）；分屏＝左半邊
    private var shownFrame: CGRect {
        switch window.mode {
        case .float: return floatFrame
        case .full:
            // 分頁那一排收著：往上蓋到螢幕最上面（白板上面留的那一點距離也蓋過去，v12.15.5）
            let up = tabsShown ? 0 : NotebookEditorView.topGap
            return CGRect(x: 0, y: -up, width: container.width, height: container.height + up)
        case .split:
            // 左半邊吃滿（v12.15.1，照 GUGA）：分頁那一排先收起來，往上蓋過白板工具列那一條（白板的工具列移到右半邊）
            return CGRect(x: 0, y: -topExtend, width: (container.width * window.split).rounded(), height: container.height + topExtend)
        }
    }

    private func setMode(_ mode: BoardWindowMode) {
        toFront()
        withAnimation(Self.spring) { window.mode = mode }
    }

    var body: some View {
        let floating = window.mode == .float
        let base = shownFrame
        let shape = RoundedRectangle(cornerRadius: floating ? Self.corner : 0, style: .continuous)
        let frameNow = base.offsetBy(dx: origin.x, dy: origin.y)     // 螢幕座標（白板那邊換算，v12.15.3）
        return VStack(spacing: 0) {
            if floating { grip(base).zIndex(1) }           // 在最上面：視窗拖到螢幕上緣時，下面工具列的黑底會往上長、蓋住把手（v12.17.84）
            NotebookEditorView(meta: window.meta, embedded: true, chapter: window.chapter, chapterCard: window.card,
                               windowActions: BoardWindowActions(close: { animateOut(close) },
                                                                 expand: { setMode(.full) },
                                                                 back: { setMode(.float) },
                                                                 mode: window.mode,
                                                                 openCard: openCard,
                                                                 pasteToBoard: pasteToBoard,
                                                                 revealOnBoard: revealOnBoard,
                                                                 frame: frameNow,
                                                                 tabsShown: tabsShown,
                                                                 toggleTabs: toggleTabs),
                               jump: window.jump)
                .id(window.meta.id)
        }
        .frame(width: base.width, height: base.height)
        .clipShape(shape)
        // 影子畫在後面那塊單純的圓角方塊上（畫在整個視窗上的話，拖的時候每一格都要重算，會頓）
        .background(shape.fill(Color.black).shadow(color: Color.black.opacity(0.45), radius: 12, y: 5))
        .overlay(shape.stroke(Color.white.opacity(0.2), lineWidth: 1))
        .overlay(alignment: .topLeading) {
            // 拉大小的時候只畫一個虛線框，放手才真的改（筆記本重排很花時間）
            if growBy != .zero {
                shape
                    .stroke(Color.orange, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .frame(width: max(base.width + growBy.width, Self.minSize.width),
                           height: max(base.height + growBy.height, Self.minSize.height))
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if floating { resizeHandle(base) }
        }
        .overlay(alignment: .trailing) {
            if window.mode == .split {
                // 分屏：右邊一條分隔線
                Rectangle().fill(Color.white.opacity(0.25)).frame(width: 1)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if window.mode == .split { splitHandle(base) }
        }
        .transaction { $0.animation = nil }        // 大小的改變不做動畫（裡面的筆記本每一格都重排會頓）；位置、彈出才做
        .scaleEffect(shown ? 1 : 0.9)
        .opacity(shown ? 1 : 0)
        .offset(x: base.minX + moveBy.width, y: base.minY + moveBy.height)
        .modifier(TuckFlight(tuck: tuck, id: window.id, center: CGPoint(x: base.midX, y: base.midY), width: base.width, origin: origin))
        .onAppear {
            withAnimation(Self.spring) { shown = true }
        }
    }

    /// 分屏時右下角的 ‹›（v12.15.2，照 GUGA）：左右拉改變兩邊的寬度。
    /// v12.15.3（使用者：邊拖邊改）：拉的時候兩邊直接跟著變（每 0.5% 才更新一次，不要每一格都重排）
    private func splitHandle(_ base: CGRect) -> some View {
        HStack(spacing: 2) {
            Image(systemName: "chevron.left")
            Image(systemName: "chevron.right")
        }
        .font(.system(size: 13, weight: .bold))
        .foregroundStyle(Color.primary)
        .frame(width: 52, height: 40)
        .background(Capsule().fill(.regularMaterial))
        .shadow(color: Color.black.opacity(0.25), radius: 4)
        .contentShape(Capsule())
        .offset(x: 26, y: -60)
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .updating($splitting) { _, state, _ in state = true }
                .onChanged { value in
                    let start = splitStart ?? window.split
                    if splitStart == nil { splitStart = start }
                    let width = max(container.width, 1)
                    let k = min(max(start + value.translation.width / width, 0.3), 0.75)
                    let q = (k * 200).rounded() / 200
                    if q != window.split { window.split = q }
                }
                .onEnded { _ in splitStart = nil }
        )
        .onChange(of: splitting) { _, on in if !on { splitStart = nil } }
    }

    /// 最上面那一條：中間三個點的小把手。點一下：選單；按住拖：移動視窗
    private func grip(_ base: CGRect) -> some View {
        ZStack {
            Color.black
            HStack(spacing: 4) {
                ForEach(0 ..< 3, id: \.self) { _ in
                    Circle()
                        .fill(Color.white.opacity(0.95))
                        .frame(width: 5, height: 5)
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 14)
            .background(Capsule().fill(Color(white: 0.48)))
        }
        .frame(height: Self.gripHeight)
        .contentShape(Rectangle())
        .onTapGesture {
            toFront()
            showMenu = true
        }
        .gesture(
            DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .updating($moveBy) { value, state, _ in state = value.translation }
                .onEnded { value in
                    window.frame = clamped(base.offsetBy(dx: value.translation.width, dy: value.translation.height))
                    toFront()
                }
        )
        .popover(isPresented: $showMenu, arrowEdge: .top) {
            BoardWindowMenu(inBoard: inBoard,
                            snap: { snap in
                                showMenu = false
                                withAnimation(Self.spring) { window.frame = clamped(snapFrame(snap, from: base)) }
                            },
                            fullScreen: {
                                showMenu = false
                                setMode(.full)
                            },
                            split: {
                                showMenu = false
                                setMode(.split)
                            },
                            openTab: {
                                showMenu = false
                                animateOut(openAsTab)
                            },
                            rename: {
                                showMenu = false
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { renameCard() }
                            },
                            moveHome: {
                                showMenu = false
                                moveHome()
                            },
                            close: {
                                showMenu = false
                                animateOut(close)
                            })
        }
    }

    /// 右下角：沿著圓角的一小段粗弧線（照 GUGA），拖它改大小
    private func resizeHandle(_ base: CGRect) -> some View {
        Path { path in
            path.addArc(center: CGPoint(x: 12, y: 12), radius: 14,
                        startAngle: Angle.degrees(12), endAngle: Angle.degrees(78), clockwise: false)
        }
        .stroke(Color.white.opacity(0.92), style: StrokeStyle(lineWidth: 5, lineCap: .round))
        .shadow(color: Color.black.opacity(0.7), radius: 1.5)
        .frame(width: 30, height: 30)
        .padding(.trailing, 4)
        .padding(.bottom, 4)
        .frame(width: 50, height: 50, alignment: .bottomTrailing)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .updating($growBy) { value, state, _ in state = value.translation }
                .onEnded { value in
                    var r = base
                    r.size.width += value.translation.width
                    r.size.height += value.translation.height
                    window.frame = clamped(r)
                    toFront()
                }
        )
    }
}

/// 點視窗上面三個點跳出來的選單（照 GUGA）：位置、模式、卡片、關閉
struct BoardWindowMenu: View {
    let inBoard: Bool
    let snap: (BoardWindowSnap) -> Void
    let fullScreen: () -> Void
    let split: () -> Void
    let openTab: () -> Void
    let rename: () -> Void
    let moveHome: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            title("位置")
            HStack(spacing: 10) {
                tile("左", "rectangle.lefthalf.inset.filled") { snap(BoardWindowSnap.left) }
                tile("右", "rectangle.righthalf.inset.filled") { snap(BoardWindowSnap.right) }
            }
            HStack(spacing: 10) {
                tile("頂", "rectangle.tophalf.inset.filled") { snap(BoardWindowSnap.top) }
                tile("底", "rectangle.bottomhalf.inset.filled") { snap(BoardWindowSnap.bottom) }
            }
            Divider()
            title("模式")
            tile("全屏", "arrow.up.left.and.arrow.down.right", action: fullScreen)
            tile("Mini 浮窗", "arrow.down.right.and.arrow.up.left") { snap(BoardWindowSnap.mini) }
            tile("分屏模式", "rectangle.lefthalf.inset.filled", action: split)
            tile("開成分頁", "macwindow.on.rectangle", action: openTab)
            Divider()
            title("卡片")
            tile("改卡片上的標題", "pencil", action: rename)
            if inBoard {
                tile("搬到首頁", "house", action: moveHome)
            }
            Divider()
            Button(action: close) {
                HStack {
                    Text("關閉浮窗")
                    Spacer()
                    Image(systemName: "xmark")
                }
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.red)
                .padding(.horizontal, 14)
                .frame(height: 44)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.red.opacity(0.12)))
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(width: 270)
        .presentationCompactAdaptation(.popover)
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
    }

    private func tile(_ text: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(text)
                Spacer(minLength: 6)
                Image(systemName: symbol)
            }
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 14)
            .frame(height: 44)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.gray.opacity(0.16)))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 匯入現有的筆記本

/// 選現有的筆記本、白板放到白板上（只是連結；還是在原本的資料夾）。v12.17.84：圖形的，可以一次選好幾本
struct CardNotebookPicker: View {
    @ObservedObject var library: LibraryModel
    let boardID: UUID
    var boards = false                     // true：列白板（子白板「匯入現有的」；v12.14.0）
    let pick: ([NotebookMeta]) -> Void
    var pickChapters: ((NotebookMeta, [ChapterRef]) -> Void)? = nil   // 選好一本後勾章（v12.17.36）
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State var picked: [UUID] = []
    @State private var chapterOf: NotebookMeta?

    private var chosen: [NotebookMeta] { picked.compactMap { library.notebook($0) } }

    var body: some View {
        NavigationStack {
            NoteBrowser(library: library, allow: { ($0.isBoard == true) == boards && $0.id != boardID }, multi: true, picked: $picked,
                        search: searchText, empty: boards ? "這裡沒有別的白板" : "這裡沒有筆記本", choose: { _ in })
                .safeAreaInset(edge: .bottom, spacing: 0) { if !picked.isEmpty { bottom.transition(.move(edge: .bottom)) } }
                .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: boards ? "搜尋白板" : "搜尋筆記本")
                .navigationTitle(boards ? "放哪一張白板到這裡？" : "放哪一本到白板上？")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                }
                .navigationDestination(item: $chapterOf) { meta in
                    ChapterPickView(meta: meta) { whole, refs in
                        dismiss()
                        if whole { pick([meta]) } else if !refs.isEmpty { pickChapters?(meta, refs) }
                    }
                }
        }
        .presentationSizing(.page)
    }

    /// 選了哪幾本、放上去
    private var bottom: some View {
        HStack(spacing: 14) {
            HStack(spacing: -16) {
                ForEach(chosen.suffix(4)) { ShelfCover(library: library, meta: $0, small: true).frame(width: 34, height: 44) }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(chosen.count == 1 ? chosen[0].title : "選了 \(chosen.count) \(boards ? "張" : "本")").font(.headline).lineLimit(1)
                Button("全部不選") { withAnimation { picked = [] } }.font(.footnote)
            }
            Spacer(minLength: 8)
            if !boards, pickChapters != nil, chosen.count == 1 {
                Button { chapterOf = chosen[0] } label: { Label("只放幾章", systemImage: "book.pages") }
                    .buttonStyle(.bordered)
            }
            Button {
                dismiss()
                pick(chosen)
            } label: {
                Label(chosen.count > 1 ? "放 \(chosen.count) \(boards ? "張" : "本")到白板" : boards ? "放到白板" : "整本放到白板", systemImage: "plus.rectangle.on.rectangle")
            }
            .buttonStyle(.borderedProminent)
        }
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.bar)
        .overlay(alignment: .top) { HairLine() }
    }
}

// MARK: - 首頁：白板裡的檔案

/// 首頁長按白板 →「白板裡的檔案」：家在這張白板裡的筆記本（首頁平常不列出來）。可以單獨打開，或搬回首頁
struct BoardFilesSheet: View {
    @ObservedObject var library: LibraryModel
    let board: NotebookMeta
    @Environment(\.dismiss) private var dismiss
    // v12.17.43（使用者：能不能多一個全選，然後全部搬到外面）：選取模式
    @State private var selecting = false
    @State private var selected: [UUID] = []

    var body: some View {
        let files = library.boardFiles(board.id)
        return NavigationStack {
            Group {
                if files.isEmpty {
                    ContentUnavailableView("這張白板裡還沒有筆記本", systemImage: "books.vertical",
                                           description: Text("在白板上長按空白處 →「新筆記本」，或右上角 ＋ 就可以加。"))
                } else {
                    NoteBrowser(library: library, allow: { _ in true }, fixed: files, multi: selecting, picked: $selected, menu: { m in
                        AnyView(Group {
                            Button { open(m) } label: { Label("打開", systemImage: "book") }
                            Button { library.setBoardHome(m.id, board: nil) } label: { Label("搬到首頁", systemImage: "house") }
                        })
                    }, choose: open)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        VStack(spacing: 8) {
                            if selecting {
                                Button {
                                    for id in selected where files.contains(where: { $0.id == id }) { library.setBoardHome(id, board: nil) }
                                    selected = []
                                    selecting = false
                                } label: {
                                    Label(selected.isEmpty ? "先選要搬的筆記本" : "把選到的 \(selected.count) 本搬到首頁", systemImage: "house.fill")
                                        .frame(maxWidth: 320)
                                }
                                .buttonStyle(.borderedProminent)
                                .buttonBorderShape(.capsule)
                                .controlSize(.large)
                                .disabled(selected.isEmpty)
                            }
                            Text(selecting ? "會出現在白板所在的資料夾裡；白板上的卡片還是連得到。" : "點一下打開，長按可以搬到首頁。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity)
                        .background(.bar)
                    }
                }
            }
            .navigationTitle("「\(board.title)」裡的檔案")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    if !files.isEmpty {
                        if selecting {
                            Button(selected.count == files.count ? "全不選" : "全選") {
                                selected = selected.count == files.count ? [] : files.map { $0.id }
                            }
                            Button("取消") {
                                selecting = false
                                selected = []
                            }
                        } else {
                            Button("選取") { selecting = true }
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationSizing(.page)
    }

    private func open(_ meta: NotebookMeta) {
        dismiss()
        library.openRequest = meta
    }
}
