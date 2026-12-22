import UIKit
import PencilKit

// CardSketch.swift：概念卡裡的手寫塊（雛形第 4 步；設計寫在 docs/概念卡設計.md）
// 一塊手寫＝md 裡一行圖片 ![手寫 版次](附件/編號/sketch-xxxx.png)，旁邊同名的 .drawing 是 Pencil 筆跡。
// 座標一律以 680 點寬為準，窄的地方整塊等比例縮小；換行、改字都不會讓筆跡跑掉（它自己是一塊）

struct CardInk: Equatable {
    var drawing: PKDrawing { didSet { rev = UUID() } }
    var height: CGFloat                     // 680 點寬時多高
    private(set) var rev = UUID()           // 筆跡換過就換一個：比這個就好，不用整張筆跡比

    init(drawing: PKDrawing, height: CGFloat) {
        self.drawing = drawing
        self.height = height
    }
    static func == (a: CardInk, b: CardInk) -> Bool { a.rev == b.rev && a.height == b.height }
}

enum CardSketchFile {
    static let width: CGFloat = 680
    static let minHeight: CGFloat = 150

    static func drawingURL(_ path: String) -> URL { CardFiles.url(path).deletingPathExtension().appendingPathExtension("drawing") }

    static func newPath(_ card: UUID) -> String { "附件/\(card.uuidString)/sketch-\(UUID().uuidString.prefix(8)).png" }

    static func block(_ path: String, rev: Int) -> String { "![手寫 \(rev)](\(path))" }

    static func rev(_ alt: String) -> Int { Int(alt.split(separator: " ").last ?? "") ?? 0 }

    /// 讀筆跡；沒有 .drawing（只剩圖）回 nil
    static func load(_ path: String) -> CardInk? {
        guard let data = try? Data(contentsOf: drawingURL(path)), let d = try? PKDrawing(data: data) else { return nil }
        let px = CardFiles.pixelSize(path)
        let h = px.map { width * $0.height / $0.width } ?? max(minHeight, d.bounds.maxY + 24)
        return CardInk(drawing: d, height: h)
    }

    static func image(_ d: PKDrawing, height: CGFloat, dark: Bool, scale: CGFloat) -> UIImage {
        var out = UIImage()
        UITraitCollection(userInterfaceStyle: dark ? .dark : .light).performAsCurrent {
            out = d.image(from: CGRect(x: 0, y: 0, width: width, height: height), scale: scale)
        }
        return out
    }

    private static let queue = DispatchQueue(label: "card.sketch", qos: .utility)

    /// 存一塊。圖（給別的軟體看、算高度）和筆跡都寫；失敗會跳警告、15 秒後再試
    static func save(_ ink: CardInk, path: String, done: (@MainActor @Sendable () -> Void)? = nil) {
        queue.async {
            let png = image(ink.drawing, height: ink.height, dark: false, scale: 2).pngData()
            let data = ink.drawing.dataRepresentation()
            do {
                try FileManager.default.createDirectory(at: CardFiles.url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: drawingURL(path), options: .atomic)
                if let png = png { try png.write(to: CardFiles.url(path), options: .atomic) }
            } catch {
                Store.reportWriteFailure(error)
                queue.asyncAfter(deadline: .now() + 15) { save(ink, path: path, done: done) }
                return
            }
            CardFiles.forgetSize(path)
            if let done = done { Task { @MainActor in done() } }
        }
    }

    static func flush() { queue.sync {} }

    /// 白板、卡片庫上畫手寫塊：照底色換顏色（黑筆在深色底上變白）
    static func picture(_ path: String, dark: Bool, maxPixel: Int) -> UIImage? {
        guard let ink = load(path) else { return ImageDisplay.decode(CardFiles.url(path), maxPixel: maxPixel) }
        let scale = min(CGFloat(maxPixel) / max(width, ink.height), 3)
        return image(ink.drawing, height: ink.height, dark: dark, scale: max(scale, 0.25))
    }
}

/// 手寫用的筆：自己一組（顏色跟著深淺色自動換，不跟白板的筆盒混）
enum CardPen: Int, CaseIterable {
    case black, blue, red, green, marker, eraser

    var name: String { ["黑筆", "藍筆", "紅筆", "綠筆", "螢光筆", "橡皮擦"][rawValue] }
    var symbol: String { self == .eraser ? "eraser.fill" : self == .marker ? "highlighter" : "pencil.tip" }
    var color: UIColor {
        switch self {
        case .black: return .black
        case .blue: return UIColor(red: 0.10, green: 0.42, blue: 0.93, alpha: 1)
        case .red: return UIColor(red: 0.90, green: 0.20, blue: 0.18, alpha: 1)
        case .green: return UIColor(red: 0.10, green: 0.60, blue: 0.32, alpha: 1)
        case .marker: return UIColor(red: 1, green: 0.80, blue: 0.10, alpha: 1)
        case .eraser: return .gray
        }
    }
    var tool: PKTool {
        switch self {
        case .eraser: return PKEraserTool(.vector)
        case .marker: return PKInkingTool(.marker, color: color, width: 14)
        default: return PKInkingTool(.pen, color: color, width: 3)
        }
    }
    @MainActor static var current = CardPen.black
}

/// 一塊手寫：一張只收 Pencil 的畫布
final class CardSketchView: UIView, PKCanvasViewDelegate {
    let canvas = PKCanvasView()
    private(set) var path: String
    private(set) var ink: CardInk
    private var shown: UUID?                        // 畫布上現在是哪一版
    private var touched = false                     // 放進去之後有沒有真的用筆碰過。PencilKit 會晚一拍才通知「變了」，程式放進去的不能當成使用者寫的
    var onBegin: ((CardSketchView) -> Void)?
    var onChange: ((CardSketchView, CardInk) -> Void)?
    var chosen = false { didSet { layer.borderWidth = chosen ? 1.5 : 0 } }

    init(path: String, ink: CardInk) {
        self.path = path
        self.ink = ink
        super.init(frame: .zero)
        layer.cornerRadius = 8
        layer.borderColor = UIColor.systemBlue.withAlphaComponent(0.6).cgColor
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.drawingPolicy = .pencilOnly
        canvas.isScrollEnabled = false
        canvas.tool = CardPen.current.tool
        canvas.layer.anchorPoint = .zero
        canvas.delegate = self
        addSubview(canvas)
        put(ink)
    }
    required init?(coder: NSCoder) { fatalError() }

    func put(_ new: CardInk) {
        ink = new
        setNeedsLayout()
        guard shown != new.rev else { return }
        shown = new.rev
        touched = false
        canvas.drawing = new.drawing
    }

    func writeForTest(_ d: PKDrawing) { touched = true; canvas.drawing = d }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 1 else { return }
        let k = bounds.width / CardSketchFile.width
        let size = CGSize(width: CardSketchFile.width, height: bounds.height / k)
        if abs(canvas.bounds.width - size.width) + abs(canvas.bounds.height - size.height) > 0.5 || abs(canvas.transform.a - k) > 0.0001 {
            canvas.transform = .identity
            canvas.bounds = CGRect(origin: .zero, size: size)
            canvas.contentSize = size
            canvas.transform = CGAffineTransform(scaleX: k, y: k)
            canvas.center = .zero
        }
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) { touched = true; onBegin?(self) }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard touched else { return }
        ink.drawing = canvas.drawing
        shown = ink.rev
        onChange?(self, ink)
    }
}
