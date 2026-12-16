import UIKit
import UIKit.UIGestureRecognizerSubclass
import PencilKit

// InkDebug.swift：筆跡寫不出來的診斷（v12.17.58，使用者更新到 iPadOS 27.3 後 Pencil 寫不出來）
// 整個 window 掛一個只看不搶的手勢：Pencil 每次碰到，記下最上面是哪個畫面、哪些手勢收到這次觸控、0.4 秒後各自的狀態；
// 畫布的開始寫／寫完／筆跡變化也記。Mac 上 `python3 tools/noteapp.py raw GET "/debug/ink"`（?clear=1 讀完清掉）。只在記憶體。

@MainActor
enum InkDebug {
    private(set) static var events: [String] = []
    private static var installed = false

    static func log(_ text: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        events.append(f.string(from: Date()) + " " + text)
        if events.count > 120 { events.removeFirst(events.count - 120) }
    }

    /// App 打開時呼叫：等 window 出來再掛上
    static func install() {
        guard !installed else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            guard !windows.isEmpty else {
                install()
                return
            }
            installed = true
            for win in windows { win.addGestureRecognizer(InkProbe()) }
            log("診斷已掛上（\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)）；window \(windows.count) 個："
                + windows.map { name($0) + ($0.isKeyWindow ? "(key)" : "") + ($0.isHidden ? "(藏)" : "") }.joined(separator: "、"))
        }
    }

    static func report(clear: Bool) -> [String: Any] {
        var d: [String: Any] = ["system": UIDevice.current.systemVersion, "events": events,
                                "prefersPencilOnlyDrawing": UIPencilInteraction.prefersPencilOnlyDrawing]
        if let view = RemoteAPI.frontView() { d["canvases"] = view.inkDebugState() }
        if clear { events.removeAll() }
        return d
    }

    static func name(_ v: AnyObject) -> String { String(describing: type(of: v)) }

    static func toolName(_ tool: PKTool) -> String {
        if let t = tool as? PKInkingTool { return "ink(\(t.inkType.rawValue), 寬 \(String(format: "%.1f", t.width)))" }
        if tool is PKEraserTool { return "eraser" }
        if tool is PKLassoTool { return "lasso" }
        return name(tool as AnyObject)
    }
}

/// 只看不搶：不取消、不延遲任何觸控，自己永遠不會成立
final class InkProbe: UIGestureRecognizer, UIGestureRecognizerDelegate {
    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        commonInit()
    }
    convenience init() {
        self.init(target: nil, action: nil)
    }
    private func commonInit() {
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for t in touches {
            guard let win = view as? UIWindow else { continue }
            InkDebug.log(String(format: "觸控下：type %ld（0 手指、2 Pencil）、半徑 %.1f、壓力 %.2f／%.2f、高度角 %.2f",
                                t.type.rawValue, t.majorRadius, t.force, t.maximumPossibleForce, t.altitudeAngle))
            guard t.type == .pencil || t.majorRadius < 3 else { continue }
            let p = t.location(in: win)
            var chain: [String] = []
            var v = win.hitTest(p, with: event)
            while let x = v, chain.count < 6 {
                chain.append(InkDebug.name(x))
                v = x.superview
            }
            let grs = t.gestureRecognizers ?? []
            let names = grs.filter { $0 !== self }.map { InkDebug.name($0) + "@" + ($0.view.map(InkDebug.name) ?? "?") }
            InkDebug.log(String(format: "Pencil 下 (%.0f, %.0f)：最上面 ", p.x, p.y) + chain.joined(separator: " < ")
                         + "｜收到的手勢 " + names.joined(separator: "、"))
            let weakGRs = grs.filter { $0 !== self }.map { WeakGR($0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                let states = weakGRs.compactMap { w -> String? in
                    guard let g = w.g else { return nil }
                    let s: String
                    switch g.state {
                    case .possible: s = "possible"
                    case .began: s = "began"
                    case .changed: s = "changed"
                    case .ended: s = "ended"
                    case .cancelled: s = "cancelled"
                    case .failed: s = "failed"
                    @unknown default: s = "?"
                    }
                    return InkDebug.name(g) + "=" + s + (g.isEnabled ? "" : "(關)")
                }
                InkDebug.log("　0.4 秒後手勢狀態：" + states.joined(separator: "、"))
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        InkDebug.log("觸控放開（type " + touches.map { "\($0.type.rawValue)" }.joined(separator: ",") + "）")
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        InkDebug.log("觸控被取消（type " + touches.map { "\($0.type.rawValue)" }.joined(separator: ",") + "；被系統或別的手勢搶走）")
        state = .failed
    }

    override func reset() {
        super.reset()
    }
}

@MainActor
private final class WeakGR {
    weak var g: UIGestureRecognizer?
    init(_ g: UIGestureRecognizer) { self.g = g }
}
