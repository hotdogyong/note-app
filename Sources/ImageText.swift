import SwiftUI
import UIKit
import Vision
import VisionKit

// 圖片上的字（v12.17.21，使用者：課程影片截圖的標題想拿出來變成文字方塊）。全部在 iPad 上跑，不上傳。
//   1. 選字：圖片工具列「文字」→「選字」：在畫面上那張圖加 VisionKit 的 ImageAnalysisInteraction（跟照片 App 的原況文字一樣），
//      可以長按選取、拷貝；點別的地方結束（平常不開，免得搶白板的拖曳、長按）。分析用原圖，位置照比例對到顯示的圖。
//   2. 變成方塊：Vision 辨識整張圖，每一行一個勾選（預設都不勾），勾好的排在圖右邊，用預設框和字級；字最高的那行標「可能是標題」。
//      公式辨識不成 LaTeX。

/// 辨識到的一行
struct RecognizedLine: Identifiable, Sendable, Equatable {
    let id = UUID()
    let text: String
    let height: CGFloat          // 字高（佔整張圖高的比例）
    let top: CGFloat             // 上緣（0＝圖的最上面）
    let left: CGFloat
}

enum ImageTextReader {
    /// 由上而下、由左而右的每一行
    static func lines(_ image: CGImage) async -> [RecognizedLine] {
        await Task.detached(priority: .userInitiated) { () -> [RecognizedLine] in
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["zh-Hant", "en-US"]
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            do { try handler.perform([request]) } catch { return [] }
            let found = (request.results ?? []).compactMap { o -> RecognizedLine? in
                guard let s = o.topCandidates(1).first?.string.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
                let b = o.boundingBox                              // Vision：左下角是原點
                return RecognizedLine(text: s, height: b.height, top: 1 - b.maxY, left: b.minX)
            }
            return found.sorted { abs($0.top - $1.top) > 0.01 ? $0.top < $1.top : $0.left < $1.left }
        }.value
    }
}

/// 選字（v12.17.22，使用者：圖上不要跳圓盤，直接長壓往右就選取）：每張看得到的圖上面蓋一層透明的 view，
/// 掛 VisionKit 的 ImageAnalysisInteraction。圖在畫布底下、手指碰不到，所以要另外蓋一層在畫布上面；
/// 這層只有手指碰到「字」的時候才接（hasInteractiveItem），其他地方、Pencil 都穿過去（寫字、捲動、拖圖照舊）
@MainActor
final class ImageTextOverlay: UIView {
    let interaction = ImageAnalysisInteraction()
    var file = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        interaction.preferredInteractionTypes = .textSelection
        // v12.17.28（使用者：縮小時每張圖都有一顆圓圓的鈕疊在一起）：系統的原況文字鈕不跟著縮放，藏起來；長按選字不需要它
        interaction.isSupplementaryInterfaceHidden = true
        addInteraction(interaction)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard interaction.analysis != nil, self.point(inside: point, with: event) else { return nil }
        if event?.allTouches?.contains(where: { $0.type == .pencil }) == true { return nil }
        if interaction.hasActiveTextSelection || interaction.hasInteractiveItem(at: point) {
            Self.touched = self
            Self.touchedAt = CACurrentMediaTime()
            return super.hitTest(point, with: event)
        }
        return nil
    }

    /// v12.17.28（使用者：長按圖上的字滑過去選不起來）：手指按在字上停住之後再拖，是要選字，捲動不要搶走
    static weak var touched: ImageTextOverlay?
    static var touchedAt: CFTimeInterval = 0
    static func wantsDrag(_ g: UIGestureRecognizer) -> Bool {
        guard let o = touched, o.window != nil else { return false }
        if o.interaction.hasActiveTextSelection { return o.bounds.contains(g.location(in: o)) }
        return CACurrentMediaTime() - touchedAt > 0.3 && o.bounds.contains(g.location(in: o))
    }
}

/// 圖片文字分析的快取（同一個檔只分析一次；一次只跑一張）
@MainActor
enum ImageTextCache {
    private static var done: [String: ImageAnalysis] = [:]
    private static var empty = Set<String>()
    private static var waiting: [String: [(ImageAnalysis?) -> Void]] = [:]
    private static var queue: [(String, URL)] = []
    private static var running = false
    private static let analyzer = ImageAnalyzer()

    static func analysis(file: String, url: URL, _ got: @escaping (ImageAnalysis?) -> Void) {
        guard ImageAnalyzer.isSupported else { got(nil); return }
        if let a = done[file] { got(a); return }
        if empty.contains(file) { got(nil); return }
        if waiting[file] != nil { waiting[file]?.append(got); return }
        waiting[file] = [got]
        queue.append((file, url))
        runNext()
    }

    private static func runNext() {
        guard !running, !queue.isEmpty else { return }
        running = true
        let (file, url) = queue.removeFirst()
        Task { @MainActor in
            var result: ImageAnalysis?
            if let a = try? await analyzer.analyze(imageAt: url, orientation: .up, configuration: ImageAnalyzer.Configuration([.text])),
               a.hasResults(for: .text) {
                result = a
                done[file] = a
            } else {
                empty.insert(file)
            }
            for f in waiting[file] ?? [] { f(result) }
            waiting[file] = nil
            running = false
            runNext()
        }
    }
}

/// 勾選要變成文字方塊的行
struct ImageTextSheet: View {
    let lines: [RecognizedLine]
    let add: ([RecognizedLine]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var picked: Set<UUID> = []

    private var titleID: UUID? {
        guard lines.count >= 2 else { return nil }
        let sorted = lines.sorted { $0.height > $1.height }
        return sorted[0].height > sorted[1].height * 1.25 ? sorted[0].id : nil
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(lines) { line in
                        Button {
                            if picked.contains(line.id) { picked.remove(line.id) } else { picked.insert(line.id) }
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Image(systemName: picked.contains(line.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(picked.contains(line.id) ? Color.accentColor : Color.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(line.text).foregroundStyle(.primary)
                                    if line.id == titleID {
                                        Text("可能是標題").font(.caption).foregroundStyle(.orange)
                                    }
                                }
                            }
                        }
                    }
                } header: {
                    Text("勾要拿出來的行，會排在圖的右邊。公式無法辨識成 LaTeX（會變亂碼）。")
                }
            }
            .navigationTitle("圖片上的字（\(lines.count) 行）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("加進來（\(picked.count)）") {
                        let chosen = lines.filter { picked.contains($0.id) }
                        dismiss()
                        add(chosen)
                    }
                    .disabled(picked.isEmpty)
                }
            }
        }
    }
}

// MARK: - 自己做的圖上選字（v12.17.30，使用者：長壓滑過去那行就選起來，再出現拷貝）
// 系統的原況文字層在白板上一直搶不到手指（畫布、捲動、長按都在它上面或旁邊），改成自己來：
// Vision 找出每一個字的位置（背景先做好、一個檔案一次），長按圖片 → 選到手指下面那個字，拖曳 → 延伸（可以跨行），放手 → 拷貝、全選。

/// 圖上的一個字：位置是佔整張圖的比例（左上角是 0,0）
struct ImageGlyph: Sendable {
    let ch: String
    let r: CGRect
}

enum ImageGlyphReader {
    /// 每一行的每一個字（由上而下）
    nonisolated static func read(_ cg: CGImage) -> [[ImageGlyph]] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hant", "en-US"]
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do { try handler.perform([request]) } catch { return [] }
        var lines: [[ImageGlyph]] = []
        for o in request.results ?? [] {
            guard let cand = o.topCandidates(1).first, !cand.string.isEmpty else { continue }
            let s = cand.string
            let lb = o.boundingBox
            let line = CGRect(x: lb.minX, y: 1 - lb.maxY, width: lb.width, height: lb.height)
            var glyphs: [ImageGlyph] = []
            var i = s.startIndex
            while i < s.endIndex {
                let j = s.index(after: i)
                var r: CGRect?
                if let b = (try? cand.boundingBox(for: i..<j))?.boundingBox {
                    r = CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
                }
                glyphs.append(ImageGlyph(ch: String(s[i..<j]), r: r ?? .null))
                i = j
            }
            // 上下一律用整行的範圍（Vision 每個字的框有時候上下亂跳，v12.17.30 截圖：第二行的字框伸到標題上）；
            // 左右照 Vision 的。拿不到位置、每個字都回整行（中文常這樣）、左右不是由左到右排的、跑出整行外面
            // → 照字寬比例平均分（中文 1、英數 0.55、空白 0.35）
            let n = glyphs.count
            let wide = glyphs.filter { !$0.r.isNull && $0.r.width > line.width * 0.6 }.count
            var ordered = true
            var lastMid = -CGFloat.greatestFiniteMagnitude
            for g in glyphs where !g.r.isNull {
                if g.r.midX < lastMid - 0.002 || g.r.minX < line.minX - 0.02 || g.r.maxX > line.maxX + 0.02 { ordered = false }
                lastMid = g.r.midX
            }
            if n > 1, glyphs.contains(where: { $0.r.isNull }) || wide > n / 2 || !ordered {
                func weight(_ c: String) -> CGFloat {
                    guard let u = c.unicodeScalars.first else { return 1 }
                    if c == " " { return 0.35 }
                    return u.isASCII ? 0.55 : 1
                }
                let total = glyphs.reduce(0) { $0 + weight($1.ch) }
                var x = line.minX
                glyphs = glyphs.map { g in
                    let w = line.width * weight(g.ch) / max(total, 0.001)
                    defer { x += w }
                    return ImageGlyph(ch: g.ch, r: CGRect(x: x, y: line.minY, width: w, height: line.height))
                }
            } else if n == 1, glyphs[0].r.isNull {
                glyphs = [ImageGlyph(ch: glyphs[0].ch, r: line)]
            } else {
                glyphs = glyphs.map { ImageGlyph(ch: $0.ch, r: CGRect(x: $0.r.minX, y: line.minY, width: $0.r.width, height: line.height)) }
            }
            lines.append(glyphs)
        }
        func box(_ l: [ImageGlyph]) -> CGRect { l.reduce(CGRect.null) { $0.union($1.r) } }
        return lines.sorted { a, b in
            let ra = box(a), rb = box(b)
            return abs(ra.midY - rb.midY) > min(ra.height, rb.height) / 2 ? ra.midY < rb.midY : ra.minX < rb.minX
        }
    }
}

/// 每個圖檔辨識一次（背景、一次一張）
@MainActor
enum ImageGlyphCache {
    private static var done: [String: [[ImageGlyph]]] = [:]
    private static var waiting: [String: [([[ImageGlyph]]) -> Void]] = [:]
    private static var queue: [(String, URL)] = []
    private static var running = false

    static func cached(_ file: String) -> [[ImageGlyph]]? { done[file] }
    static var doneCount: Int { done.count }

    static func read(file: String, url: URL, _ got: (([[ImageGlyph]]) -> Void)? = nil) {
        if let d = done[file] { got?(d); return }
        if let got = got { waiting[file, default: []].append(got) }
        if queue.contains(where: { $0.0 == file }) { return }
        queue.append((file, url))
        next()
    }

    private static func next() {
        guard !running, !queue.isEmpty else { return }
        running = true
        let (file, url) = queue.removeFirst()
        Task.detached(priority: .utility) {
            var result: [[ImageGlyph]] = []
            // v12.17.44（閃退報告：Vision 讀長截圖時配置記憶體失敗）：最多 800 萬像素，大的先等比例縮小
            if let cg = ImageDisplay.decodeLimited(url, maxPixels: 8_000_000) {
                result = ImageGlyphReader.read(cg)
            }
            await MainActor.run {
                done[file] = result
                running = false
                for f in waiting.removeValue(forKey: file) ?? [] { f(result) }
                next()
            }
        }
    }
}

/// 一次選字：選在哪張圖、從哪個字到哪個字；反白畫在圖片上
@MainActor
final class ImageTextSelection {
    typealias Caret = (line: Int, index: Int)
    let boxID: UUID
    weak var view: UIView?
    let lines: [[ImageGlyph]]
    var anchor: Caret
    var focus: Caret
    private let layer = CAShapeLayer()

    init?(view: UIView, boxID: UUID, lines: [[ImageGlyph]], at p: CGPoint) {
        self.view = view
        self.boxID = boxID
        self.lines = lines.filter { !$0.isEmpty }
        guard !self.lines.isEmpty else { return nil }
        anchor = (0, 0)
        focus = (0, 0)
        guard let c = Self.charAt(p, in: view.bounds.size, lines: self.lines) else { return nil }
        anchor = (c.line, c.index)
        focus = (c.line, c.index + 1)
        layer.fillColor = UIColor.systemBlue.withAlphaComponent(0.32).cgColor
        layer.strokeColor = UIColor.systemBlue.withAlphaComponent(0.8).cgColor
        layer.lineWidth = 1
        layer.zPosition = 5
        view.layer.addSublayer(layer)
        redraw()
    }

    private static func lineBox(_ l: [ImageGlyph]) -> CGRect { l.reduce(CGRect.null) { $0.union($1.r) } }

    /// 手指下面（或最近）的那一行
    private static func lineAt(_ n: CGPoint, lines: [[ImageGlyph]]) -> Int {
        var best = 0
        var bestD = CGFloat.greatestFiniteMagnitude
        for (i, l) in lines.enumerated() {
            let r = lineBox(l)
            let dy = n.y < r.minY ? r.minY - n.y : (n.y > r.maxY ? n.y - r.maxY : 0)
            let dx = n.x < r.minX ? r.minX - n.x : (n.x > r.maxX ? n.x - r.maxX : 0)
            let d = dy * 4 + dx
            if d < bestD { bestD = d; best = i }
        }
        return best
    }

    /// 長按時手指下面的字（離字太遠＝nil，不開始選）
    static func charAt(_ p: CGPoint, in size: CGSize, lines: [[ImageGlyph]]) -> Caret? {
        guard size.width > 0, size.height > 0 else { return nil }
        let n = CGPoint(x: p.x / size.width, y: p.y / size.height)
        let li = lineAt(n, lines: lines)
        let r = lineBox(lines[li])
        let pad = r.height * 0.8
        guard r.insetBy(dx: -pad, dy: -pad).contains(n) else { return nil }
        let i = lines[li].firstIndex { $0.r.maxX >= n.x } ?? lines[li].count - 1
        return (li, i)
    }

    /// 拖曳中：游標停在哪兩個字中間
    func caret(at p: CGPoint) -> Caret {
        guard let v = view, v.bounds.width > 0 else { return focus }
        let n = CGPoint(x: p.x / v.bounds.width, y: p.y / v.bounds.height)
        let li = Self.lineAt(n, lines: lines)
        let i = lines[li].filter { $0.r.midX < n.x }.count
        return (li, i)
    }

    func extend(to p: CGPoint) {
        var c = caret(at: p)
        // 往回拖越過起點：起點那個字也要留著
        if c.line == anchor.line, c.index == anchor.index { c.index = anchor.index + 1 }
        focus = c
        redraw()
    }

    private var range: (Caret, Caret) {
        let a = anchor, f = focus
        if f.line < a.line || (f.line == a.line && f.index < a.index) {
            return (f, (a.line, min(a.index + 1, lines[a.line].count)))
        }
        return (a, f)
    }

    func selectAll() {
        anchor = (0, 0)
        focus = (lines.count - 1, lines[lines.count - 1].count)
        redraw()
    }

    var text: String {
        let (lo, hi) = range
        var parts: [String] = []
        for l in lo.line ... hi.line {
            let s = l == lo.line ? lo.index : 0
            let e = l == hi.line ? hi.index : lines[l].count
            guard s < e else { continue }
            parts.append(lines[l][s ..< e].map { $0.ch }.joined())
        }
        return parts.joined(separator: "\n")
    }

    /// 反白的範圍（圖片的座標）
    var rects: [CGRect] {
        guard let v = view else { return [] }
        let (lo, hi) = range
        var out: [CGRect] = []
        for l in lo.line ... hi.line {
            let s = l == lo.line ? lo.index : 0
            let e = l == hi.line ? hi.index : lines[l].count
            guard s < e else { continue }
            let r = lines[l][s ..< e].reduce(CGRect.null) { $0.union($1.r) }
            out.append(CGRect(x: r.minX * v.bounds.width, y: r.minY * v.bounds.height,
                              width: r.width * v.bounds.width, height: r.height * v.bounds.height).insetBy(dx: -1.5, dy: -2))
        }
        return out
    }

    func redraw() {
        let path = UIBezierPath()
        for r in rects { path.append(UIBezierPath(roundedRect: r, cornerRadius: 3)) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.path = path.cgPath
        CATransaction.commit()
    }

    func remove() { layer.removeFromSuperlayer() }
}
