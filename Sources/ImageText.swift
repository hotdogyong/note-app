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
