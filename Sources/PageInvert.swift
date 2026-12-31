import SwiftUI
import UIKit

// PageInvert.swift（v12.19.0）：筆記本的頁面反相有好幾種。
// 使用者：「筆記本反相有分幾種能長壓選嗎」。工具列那顆：點一下開、關（用上次選的那一種），長按出清單。
// 只是顯示：存檔、匯出、縮圖都不變。開不開每一本自己記（pageInverted.<編號>），哪一種全部的筆記本一起用。

/// 反相之後白紙、黑字變成什麼顏色
struct InvertStyle: Identifiable, Equatable {
    let id: String
    let name: String
    let paper: [Double]                                  // 白紙變成的顏色
    let ink: [Double]                                    // 黑字變成的顏色

    static let all = [
        InvertStyle(id: "gray", name: "深灰", paper: [0.1125, 0.110, 0.1134], ink: [0.90, 0.88, 0.84]),    // v12.16.0 起原本的那一種
        InvertStyle(id: "black", name: "純黑", paper: [0, 0, 0], ink: [0.93, 0.93, 0.93]),
        InvertStyle(id: "brown", name: "暖棕", paper: [0.165, 0.129, 0.098], ink: [0.92, 0.86, 0.75]),
        InvertStyle(id: "blue", name: "深藍", paper: [0.070, 0.110, 0.180], ink: [0.85, 0.89, 0.95]),
        InvertStyle(id: "green", name: "黑板綠", paper: [0.086, 0.180, 0.160], ink: [0.91, 0.94, 0.88]),
    ]
}

/// 現在用的反相：哪一種、彩色要不要照原本的
struct InvertLook: Equatable {
    var style = InvertStyle.all[0]
    var keepsColor = false                               // 紅筆還是紅的；關著＝整個反過來，紅的變青的

    static let styleKey = "pageInvertStyle"
    static let keepKey = "pageInvertKeepsColor"
    static let toldKey = "pageInvertTold"                // 打開過清單了，不用再提醒可以長按

    static var saved: InvertLook {
        let d = UserDefaults.standard
        return InvertLook(style: InvertStyle.all.first { $0.id == d.string(forKey: styleKey) } ?? InvertStyle.all[0], keepsColor: d.bool(forKey: keepKey))
    }

    @MainActor
    func save() {
        UserDefaults.standard.set(style.id, forKey: Self.styleKey)
        UserDefaults.standard.set(keepsColor, forKey: Self.keepKey)
        for v in NotebookView.openViews.allObjects where v.pagesInverted { v.setPagesInverted(true) }      // 開著的每一本馬上換
    }

    /// 抬黑的那一層：白紙反過來是 0，要變成 paper
    private var lift: [Double] { zip(style.paper, style.ink).map { $0 / $1 } }

    /// 一個顏色反相之後（0～1）。清單上的小樣、自動測試用；畫面上是下面那幾層做的，算法一樣
    func map(_ c: [Double]) -> [Double] {
        let shift = 1 - 2 * (c[0] + c[1] + c[2]) / 3
        return (0 ..< 3).map { i in
            let v = keepsColor ? c[i] + shift : 1 - c[i]
            return min(max(style.ink[i] * (lift[i] + (1 - lift[i]) * v), 0), 1)
        }
    }

    // MARK: 蓋在頁面最上面的那幾層

    @MainActor
    func layers(_ frame: CGRect) -> [UIView] {
        if keepsColor, let v = InvertBackdrop(frame: frame, matrix: matrix) { return [v] }
        // 疊三層：白色「差值」＝反相；「濾色」把黑抬成紙的顏色；「色彩增值」把白壓成字的顏色
        var list: [([Double], String)] = [([1, 1, 1], "differenceBlendMode")]
        if style.paper.contains(where: { $0 > 0 }) { list.append((lift, "screenBlendMode")) }
        list.append((style.ink, "multiplyBlendMode"))
        return list.map { c, filter in
            let v = UIView(frame: frame)
            v.backgroundColor = UIColor(red: c[0], green: c[1], blue: c[2], alpha: 1)
            v.isUserInteractionEnabled = false
            v.layer.compositingFilter = filter
            return v
        }
    }

    /// 彩色照原本的：只把「多亮」反過來，紅、綠、藍一起往上或往下移一樣多，所以還是同一種顏色。
    /// 三個顏色算一樣重：照人眼的亮度算的話，藍筆會變成快要白的
    private var matrix: [Float] {
        (0 ..< 3).flatMap { i -> [Float] in
            let k = style.ink[i] * (1 - lift[i])
            return (0 ..< 3).map { j in Float(k * ((i == j ? 1 : 0) - 2.0 / 3)) } + [Float(style.ink[i]), 0]
        } + [0, 0, 0, 1, 0]
    }
}

/// 把底下已經畫好的整頁拿來換顏色（系統的毛玻璃用的那一種圖層）。系統改版、找不到的話就沒有這一層，用三層的那種
private final class InvertBackdrop: UIView {
    override class var layerClass: AnyClass { NSClassFromString("CABackdropLayer") ?? CALayer.self }

    init?(frame: CGRect, matrix: [Float]) {
        guard NSClassFromString("CABackdropLayer") is CALayer.Type, matrix.count == 20, let filter = Self.filter(matrix) else { return nil }
        super.init(frame: frame)
        isUserInteractionEnabled = false
        if layer.responds(to: NSSelectorFromString("setScale:")) { layer.setValue(1, forKey: "scale") }      // 照原本的清楚度，不要縮小
        layer.filters = [filter]
    }

    required init?(coder: NSCoder) { nil }

    private static func filter(_ matrix: [Float]) -> NSObject? {
        let make = NSSelectorFromString("filterWithType:")
        guard let c = NSClassFromString("CAFilter") as? NSObject.Type, c.responds(to: make),
              let f = c.perform(make, with: "colorMatrix")?.takeUnretainedValue() as? NSObject else { return nil }
        let value = matrix.withUnsafeBytes { NSValue(bytes: $0.baseAddress!, objCType: "{CAColorMatrix=ffffffffffffffffffff}") }
        f.setValue(value, forKey: "inputColorMatrix")
        return f
    }
}

// MARK: 工具列的按鈕、長按的清單

/// 頁面反相（v12.15.11，使用者：黑轉白，隨時可以切換）：點一下開、關；長按 0.35 秒選哪一種（v12.19.0）
struct InvertButton: View {
    @ObservedObject var model: NotebookModel
    @State private var picking = false
    @State private var holding = false
    @State private var heldAt = Date.distantPast             // 長按放開的時間（放開不要又算一次點）

    static var place = CGRect.zero                       // 自動測試用：這顆在螢幕上的哪裡

    var body: some View {
        Button {
            guard !holding, Date().timeIntervalSince(heldAt) > 0.3 else { return }
            model.inverted.toggle()
            model.documentView?.showMessage("circle.lefthalf.filled", model.inverted ? "頁面反相：" + InvertLook.saved.style.name + tip : "頁面回到原本的顏色")
        } label: {
            Image(systemName: model.inverted ? "circle.lefthalf.filled.inverse" : "circle.lefthalf.filled")
        }
        .accessibilityLabel("頁面反相")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { Self.place = $0 }
        .gesture(OutlineLongPress(onButton: true) { state, _ in
            if state == .began {
                holding = true
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                UserDefaults.standard.set(true, forKey: InvertLook.toldKey)
                picking = true
            } else if state != .changed {
                holding = false
                heldAt = Date()
            }
        })
        .popover(isPresented: $picking) { InvertPanel(model: model) }
    }

    /// 還沒打開過清單的人才提醒
    private var tip: String { UserDefaults.standard.bool(forKey: InvertLook.toldKey) ? "" : "（長按可以換別種）" }
}

/// 長按出來的清單：看得到白紙、黑字、紅筆、藍筆會變成什麼樣子；點了馬上換，清單留著可以比較
struct InvertPanel: View {
    @ObservedObject var model: NotebookModel
    @State private var look = InvertLook.saved

    static let width: CGFloat = 250

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            row(nil)
            ForEach(InvertStyle.all) { row($0) }
            Divider()
                .padding(.vertical, 6)
            Toggle(isOn: Binding(get: { look.keepsColor }, set: { on in
                look.keepsColor = on
                look.save()
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("彩色照原本的")
                    Text("紅筆還是紅的，螢光筆、照片也是")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 6)
        }
        .padding(12)
        .frame(width: Self.width)
    }

    private func row(_ style: InvertStyle?) -> some View {
        let on = style.map { model.inverted && $0 == look.style } ?? !model.inverted
        return Button {
            pick(style)
        } label: {
            HStack(spacing: 12) {
                sample(style)
                Text(style?.name ?? "不反相")
                Spacer(minLength: 0)
                if on {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(6)
            .background(on ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// 小樣：紙、字、紅筆、藍筆
    private func sample(_ style: InvertStyle?) -> some View {
        let this = style.map { InvertLook(style: $0, keepsColor: look.keepsColor) }
        func color(_ c: [Double]) -> Color {
            let v = this?.map(c) ?? c
            return Color(.sRGB, red: v[0], green: v[1], blue: v[2])
        }
        return HStack(spacing: 6) {
            Text("字")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(color([0, 0, 0]))
            Circle().fill(color(Self.red)).frame(width: 9, height: 9)
            Circle().fill(color(Self.blue)).frame(width: 9, height: 9)
        }
        .frame(width: 64, height: 34)
        .background(color([1, 1, 1]), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.gray.opacity(0.4), lineWidth: 1))
    }

    static let red = [0.90, 0.20, 0.18]
    static let blue = [0.10, 0.35, 0.90]

    private func pick(_ style: InvertStyle?) {
        guard let style else {
            model.inverted = false
            return
        }
        look.style = style
        look.save()
        if !model.inverted { model.inverted = true }
    }
}
