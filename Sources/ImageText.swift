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

/// 選字（原況文字）：一次只開一張
@MainActor
enum LiveTextOnImage {
    private static var interaction: ImageAnalysisInteraction?
    private static weak var view: UIImageView?
    private static let analyzer = ImageAnalyzer()

    static var isOn: Bool { view != nil }

    static func contains(_ p: CGPoint, in host: UIView) -> Bool {
        guard let v = view else { return false }
        return v.bounds.contains(v.convert(p, from: host))
    }

    /// 開始：分析原圖，加到畫面上那張圖。回傳不能用的原因（nil＝開始了）
    static func start(on imageView: UIImageView, original: UIImage, done: @escaping (String?) -> Void) {
        stop()
        guard ImageAnalyzer.isSupported else { done("這台 iPad 不支援原況文字"); return }
        let interaction = ImageAnalysisInteraction()
        interaction.preferredInteractionTypes = .textSelection
        imageView.addInteraction(interaction)
        imageView.isUserInteractionEnabled = true
        self.interaction = interaction
        self.view = imageView
        Task { @MainActor in
            do {
                let analysis = try await analyzer.analyze(original, configuration: ImageAnalyzer.Configuration([.text]))
                guard self.interaction === interaction else { return }
                interaction.analysis = analysis
                interaction.preferredInteractionTypes = .textSelection
                done(analysis.hasResults(for: .text) ? nil : "這張圖上找不到字")
            } catch {
                done("分析失敗：\(error.localizedDescription)")
                stop()
            }
        }
    }

    static func stop() {
        if let i = interaction, let v = view {
            v.removeInteraction(i)
            v.isUserInteractionEnabled = false
        }
        interaction = nil
        view = nil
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
