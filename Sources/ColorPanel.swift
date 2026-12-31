import SwiftUI
import UIKit

// ColorPanel.swift（v12.17.87）：選起來的筆跡、文字方塊換顏色的面板。
// 使用者：「套索後改字的顏色可以跟正常的一樣，而不是出幾個顏色而已」（以前是六個顏色的選單）。
// 筆盒裡的顏色、跟筆的設定一樣的色格、自訂顏色、色碼；點了馬上換，面板留著，不滿意可以再點別的。

struct ColorPanel: View {
    let pens: [[Double]]                                 // 筆盒裡現在有的顏色
    let pick: ([Double]) -> Void
    let standard: Standard?                              // 有「預設顏色」的東西（連線；v12.20.0）：最上面多一排
    @State private var onStandard: Bool
    @State private var standardColor: [Double]
    @State private var now: [Double]?                    // 現在的顏色；選到的不只一種就沒有
    @State private var pending: [Double]?                // 自訂顏色還在拖：停下來才真的換，不會一路登記一堆上一步
    @State private var wait: Task<Void, Never>?

    static let width: CGFloat = 274                      // 一排六個

    /// 跟著預設走，或把現在這個顏色設成預設
    struct Standard {
        let color: [Double]
        let using: Bool                                  // 現在就是跟著預設
        let note: String
        let use: () -> Void
        let save: ([Double]) -> Void
    }

    init(now: [Double]?, pens: [[Double]], standard: Standard? = nil, pick: @escaping ([Double]) -> Void) {
        self.pens = pens
        self.pick = pick
        self.standard = standard
        _onStandard = State(initialValue: standard?.using ?? false)
        _standardColor = State(initialValue: standard?.color ?? [])
        _now = State(initialValue: now)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let standard {
                standardRow(standard)
                Divider()
            }
            if !pens.isEmpty {
                Text("筆盒裡的顏色")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                grid(pens)
                Divider()
            }
            grid(PenSettingsView.swatches)
            HStack {
                ColorPicker("自訂顏色", selection: custom, supportsOpacity: false)
                Button {
                    askHex()
                } label: {
                    Text((pending ?? now).map { "#" + PenSettingsView.hex($0) } ?? "色碼")
                        .font(.callout.monospaced())
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(16)
        .frame(width: Self.width)
        .onDisappear { flush() }                         // 顏色還沒停就關掉面板：最後那個照樣算
    }

    private func standardRow(_ s: Standard) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    wait?.cancel()
                    pending = nil
                    onStandard = true
                    now = standardColor
                    s.use()
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color(uiColor: PenPreset.color(standardColor)))
                            .overlay(Circle().stroke(Color.gray.opacity(0.5), lineWidth: 1))
                            .frame(width: 18, height: 18)
                        Text("預設")
                        if onStandard { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(Color.accentColor) }
                    }
                    .modifier(Pill(on: onStandard))
                }
                .accessibilityAddTraits(onStandard ? .isSelected : [])
                Spacer(minLength: 0)
                Button {
                    flush()
                    guard let c = now else { return }
                    standardColor = c
                    onStandard = true
                    s.save(c)
                } label: {
                    Text("設成預設").modifier(Pill(on: false))
                }
                .disabled(onStandard || (now ?? pending) == nil)
            }
            .buttonStyle(.plain)
            .font(.callout)
            Text(s.note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 看得出來是按鈕的底
    private struct Pill: ViewModifier {
        let on: Bool
        @Environment(\.isEnabled) private var enabled
        func body(content: Content) -> some View {
            content
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(on ? Color.accentColor.opacity(0.14) : Color.gray.opacity(0.16), in: Capsule())
                .contentShape(Capsule())
                .opacity(enabled ? 1 : 0.4)
        }
    }

    private func grid(_ list: [[Double]]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(stride(from: 0, to: list.count, by: 6)), id: \.self) { start in
                HStack(spacing: 10) {
                    ForEach(start ..< min(start + 6, list.count), id: \.self) { cell(list[$0]) }
                }
            }
        }
    }

    private func cell(_ c: [Double]) -> some View {
        let on = now.map { Self.same($0, c) } ?? false
        return Button {
            use(c)
        } label: {
            Circle()
                .fill(Color(uiColor: PenPreset.color(c)))
                .overlay(Circle().stroke(on ? Color.accentColor : Color.gray.opacity(0.5), lineWidth: on ? 3 : 1))
                .padding(1)
                .frame(width: 32, height: 32)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(PenInk(c).name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func use(_ c: [Double]) {
        wait?.cancel()
        pending = nil
        guard onStandard || !(now.map { Self.same($0, c) } ?? false) else { return }
        onStandard = false
        now = c
        pick(c)
    }

    private func flush() {
        if let c = pending { use(c) }
    }

    private var custom: Binding<Color> {
        Binding(
            get: { Color(uiColor: PenPreset.color(pending ?? now ?? [0.45, 0.72, 1])) },
            set: { picked in
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
                UIColor(picked).getRed(&r, green: &g, blue: &b, alpha: nil)
                pending = [r, g, b].map { Double(min(max($0, 0), 1)) }      // 廣色域挑到的顏色會超出 0～1
                wait?.cancel()
                wait = Task {
                    try? await Task.sleep(for: .milliseconds(250))
                    if !Task.isCancelled { flush() }
                }
            }
        )
    }

    private func askHex() {
        TextPrompt.show(title: "輸入色碼（例如 3F53D9）", initial: (pending ?? now).map { PenSettingsView.hex($0) } ?? "") { text in
            if let c = PenSettingsView.parseHex(text) { use(c) }
        }
    }

    /// 看起來一樣就算同一個（存進筆跡再讀出來會差一點點）
    static func same(_ a: [Double], _ b: [Double]) -> Bool {
        a.count >= 3 && b.count >= 3 && (0 ..< 3).allSatisfy { abs(a[$0] - b[$0]) < 0.01 }
    }

    /// 筆盒裡每支筆現在的顏色、常用顏色，照筆的順序；「萬用」的看這一頁是深色還是淺色
    @MainActor
    static func penColors(dark: Bool) -> [[Double]] {
        let box = PenBoxModel.shared
        var out: [[Double]] = []
        for pen in box.presets {
            for ink in [PenInk(pen)] + box.inkList(pen.id) {
                let c = dark ? ink.dark ?? ink.rgb : ink.rgb
                if !out.contains(where: { same($0, c) }) { out.append(c) }
            }
        }
        return out
    }

    /// 從按鈕旁邊跳出來。now：現在的顏色（不只一種就給 nil）；dark：這一頁是不是深色
    @MainActor
    static func show(from button: UIView, now: [Double]?, dark: Bool, standard: Standard? = nil, pick: @escaping ([Double]) -> Void) {
        let panel = ColorPanel(now: now, pens: penColors(dark: dark), standard: standard, pick: pick)
        let vc = UIHostingController(rootView: ScrollView { panel }.scrollBounceBehavior(.basedOnSize))
        vc.modalPresentationStyle = .popover
        // 高度先量好（放不下的時候系統會縮小它，裡面可以滑）
        let fit = UIHostingController(rootView: panel).sizeThatFits(in: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        vc.preferredContentSize = CGSize(width: width, height: ceil(fit.height))
        if let pop = vc.popoverPresentationController {
            pop.sourceView = button
            pop.sourceRect = button.bounds
            pop.permittedArrowDirections = [.up, .down]
        }
        Presenter.present(vc)
    }
}
