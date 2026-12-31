import ObjectiveC
import PencilKit
import UIKit
import UIKit.UIGestureRecognizerSubclass

// FakePencil.swift（v12.17.85，自動測試用）：假裝 Pencil 在畫面上寫。平常使用時什麼都不會做，實機上整個不能用。
// 做一個假的觸控交給 App，走的是系統手寫畫布（PencilKit）真正的那條路：下筆、移動、抬筆、收成一筆、通知筆記本。
// 以前的測試都是直接把畫布的內容換掉，寫字那條路上的東西壞了測不出來。

@MainActor
enum FakePencil {
    /// 找不到的方法（系統改版了）
    static private(set) var missing: Set<String> = []

    /// 假的觸控怎麼交給畫布。系統改版常常會擋掉其中一種，choose() 會一種一種試，寫得進去的就用它
    enum Way: String, CaseIterable {
        case event = "照系統的順序送進 App"
        case direct = "直接交給畫布寫字的手勢"
        case finger = "當成手指送進 App"
    }
    static var way: Way = .event

    #if targetEnvironment(simulator)
    private typealias Hand = @convention(c) (UnsafeRawPointer?, UInt64, UInt32, UInt32, UInt32, UInt32, UInt32, Double, Double, Double, Double, Double, Bool, Bool, UInt32) -> UnsafeMutableRawPointer?
    private typealias Finger = @convention(c) (UnsafeRawPointer?, UInt64, UInt32, UInt32, UInt32, Double, Double, Double, Double, Double, Bool, Bool, UInt32) -> UnsafeMutableRawPointer?
    private typealias Append = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UInt32) -> Void
    private typealias SetInt = @convention(c) (UnsafeMutableRawPointer, UInt32, Int) -> Void

    private static func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        guard let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { missing.insert(name); return nil }
        return unsafeBitCast(p, to: type)
    }

    private static func imp<T>(_ o: NSObject, _ name: String, _ type: T.Type) -> (T, Selector)? {
        let s = NSSelectorFromString(name)
        guard let m = class_getInstanceMethod(Swift.type(of: o), s) else { missing.insert(name); return nil }
        return (unsafeBitCast(method_getImplementation(m), to: type), s)
    }

    private static func set(_ o: NSObject, _ name: String, int v: Int) {
        if let (f, s) = imp(o, name, (@convention(c) (AnyObject, Selector, Int) -> Void).self) { f(o, s, v) }
    }
    private static func set(_ o: NSObject, _ name: String, flag v: Bool) {
        if let (f, s) = imp(o, name, (@convention(c) (AnyObject, Selector, ObjCBool) -> Void).self) { f(o, s, ObjCBool(v)) }
    }
    private static func set(_ o: NSObject, _ name: String, time v: Double) {
        if let (f, s) = imp(o, name, (@convention(c) (AnyObject, Selector, Double) -> Void).self) { f(o, s, v) }
    }
    private static func set(_ o: NSObject, _ name: String, object v: AnyObject?) {
        if let (f, s) = imp(o, name, (@convention(c) (AnyObject, Selector, AnyObject?) -> Void).self) { f(o, s, v) }
    }
    private static func set(_ o: NSObject, _ name: String, raw v: UnsafeMutableRawPointer?) {
        if let (f, s) = imp(o, name, (@convention(c) (AnyObject, Selector, UnsafeMutableRawPointer?) -> Void).self) { f(o, s, v) }
    }
    private static func move(_ t: UITouch, to p: CGPoint, fresh: Bool) {
        let last = t.location(in: nil)
        if let (f, s) = imp(t, "_setLocationInWindow:resetPrevious:", (@convention(c) (AnyObject, Selector, CGPoint, ObjCBool) -> Void).self) { f(t, s, p, ObjCBool(fresh)) }
        // Pencil 看的是比較準的那一組位置，上面那個方法不會改到它
        poke(t, "_preciseLocationInWindow", "{CGPoint", p)
        poke(t, "_precisePreviousLocationInWindow", "{CGPoint", fresh ? p : last)
    }

    /// 變數直接寫進去（型別要對）
    private static func poke<T>(_ o: NSObject, _ name: String, _ type: String, _ v: T) {
        guard let i = class_getInstanceVariable(Swift.type(of: o), name), ivar_getTypeEncoding(i).map({ String(cString: $0) })?.hasPrefix(type) == true else { missing.insert(name); return }
        Unmanaged.passUnretained(o).toOpaque().advanced(by: ivar_getOffset(i)).storeBytes(of: v, as: T.self)
    }

    private static func hid(_ p: CGPoint, _ phase: UITouch.Phase) -> UnsafeMutableRawPointer? {
        guard let hand = symbol("IOHIDEventCreateDigitizerEvent", Hand.self), let finger = symbol("IOHIDEventCreateDigitizerFingerEvent", Finger.self),
              let append = symbol("IOHIDEventAppendEvent", Append.self), let setInt = symbol("IOHIDEventSetIntegerValue", SetInt.self) else { return nil }
        let now = mach_absolute_time()
        let on = phase != .ended && phase != .cancelled
        let mask: UInt32 = phase == .moved ? 4 : 3
        guard let h = hand(nil, now, 3, 0, 0, 2, 0, 0, 0, 0, 0, 0, false, true, 0),
              let f = finger(nil, now, 1, 2, mask, Double(p.x), Double(p.y), 0, on ? 0.5 : 0, 0, on, on, 0) else { return nil }
        setInt(h, 0xB0019, 1)
        setInt(f, 0xB0019, 1)
        append(h, f, 0)
        return h
    }

    private static var coalesced = false
    /// 假的觸控沒有「中間那幾點」，系統要的時候給它自己
    private static func fixCoalesced() {
        guard !coalesced else { return }
        coalesced = true
        let s = #selector(UIEvent.coalescedTouches(for:))
        for name in ["UITouchesEvent", "UIEvent"] {
            guard let c = NSClassFromString(name), let m = class_getInstanceMethod(c, s) else { continue }
            let old = unsafeBitCast(method_getImplementation(m), to: (@convention(c) (AnyObject, Selector, UITouch) -> NSArray?).self)
            let new: @convention(block) (AnyObject, UITouch) -> NSArray? = { me, t in
                if let list = old(me, s, t), list.count > 0 { return list }
                return [t] as NSArray
            }
            let imp = imp_implementationWithBlock(new)
            if !class_addMethod(c, s, imp, method_getTypeEncoding(m)) { method_setImplementation(m, imp) }
            break
        }
    }

    private static func send(_ t: UITouch, _ phase: UITouch.Phase, _ p: CGPoint, to g: UIGestureRecognizer?) -> Bool {
        set(t, "setTimestamp:", time: ProcessInfo.processInfo.systemUptime)
        if phase != .began { move(t, to: p, fresh: false) }
        set(t, "setPhase:", int: phase.rawValue)
        let h = hid(p, phase)
        set(t, "_setHidEvent:", raw: h)
        // 每個視窗有自己的那一份（舊的系統只有共用的）
        let mine = NSSelectorFromString("_touchesEventForWindow:"), shared = NSSelectorFromString("_touchesEvent")
        let clear = NSSelectorFromString("_clearTouches"), add = "_addTouch:forDelayedDelivery:"
        let app = UIApplication.shared
        var found = app.responds(to: mine) ? app.perform(mine, with: t.window)?.takeUnretainedValue() as? UIEvent : nil
        if found == nil, app.responds(to: shared) { found = app.perform(shared)?.takeUnretainedValue() as? UIEvent }
        guard let e = found else { missing.insert("_touchesEvent"); return false }
        if e.responds(to: clear) { e.perform(clear) } else { missing.insert("_clearTouches") }
        set(e, "_setHIDEvent:", raw: h)
        if let (f, s) = imp(e, add, (@convention(c) (AnyObject, Selector, AnyObject, ObjCBool) -> Void).self) { f(e, s, t, ObjCBool(false)) }
        if let g {
            switch phase {
            case .began: g.touchesBegan([t], with: e)
            case .moved: g.touchesMoved([t], with: e)
            default: g.touchesEnded([t], with: e)
            }
        } else {
            app.sendEvent(e)
        }
        if let h { Unmanaged<AnyObject>.fromOpaque(h).release() }
        return true
    }

    /// 寫一筆（點是視窗座標）
    static func write(_ points: [CGPoint], on canvas: PKCanvasView, look: ((String, UITouch) -> Void)? = nil) async -> Bool {
        guard let window = canvas.window, let first = points.first else { return false }
        fixCoalesced()
        let g = way == .direct ? canvas.drawingGestureRecognizer : nil
        let policy = canvas.drawingPolicy
        if way == .finger { canvas.drawingPolicy = .anyInput }
        defer {
            if way == .finger { canvas.drawingPolicy = policy }
            // 自己交給手勢的，系統不會幫它歸位
            if let g, g.state != .possible { g.isEnabled = false; g.isEnabled = true }
        }
        let t = UITouch()
        set(t, "setWindow:", object: window)
        set(t, "setTapCount:", int: 1)
        move(t, to: first, fresh: true)
        // 寫字的手勢掛在畫布裡面的某一層：交給那一層，手勢才會收到
        let target = canvas.drawingGestureRecognizer.view ?? canvas
        set(t, "setView:", object: target)
        set(t, "_setIsFirstTouchForView:", flag: true)
        poke(t, "_type", "q", Int((way == .finger ? UITouch.TouchType.direct : .pencil).rawValue))
        poke(t, "_pressure", "d", Double(0.5))
        poke(t, "_maxObservedPressure", "d", Double(0.5))
        poke(t, "_maximumPossiblePressure", "d", Double(1))
        poke(t, "_altitudeAngle", "d", Double(1))
        guard send(t, .began, first, to: g) else { return false }
        look?("下筆", t)
        for (k, p) in points.dropFirst().enumerated() {
            try? await Task.sleep(for: .milliseconds(8))
            _ = send(t, .moved, p, to: g)
            if k == 0 || k == 6 { look?("移動 \(k + 1)", t) }
        }
        try? await Task.sleep(for: .milliseconds(8))
        let done = send(t, .ended, points.last ?? first, to: g)
        look?("抬筆", t)
        return done
    }

    /// 這個位置的觸控該交給誰。iOS 18 起 SwiftUI 的手勢不掛在 UIView 上，要用系統新的問法才問得到（做法參考開源的測試工具 KIF）
    private static func receiver(_ hit: UIView, _ p: CGPoint, in window: UIWindow) -> NSObject {
        let make = NSSelectorFromString("contextWithPoint:radius:"), ask = "_hitTestWithContext:"
        guard let c: AnyClass = NSClassFromString("_UIHitTestContext"), let m = class_getClassMethod(c, make) else { missing.insert("_UIHitTestContext"); return hit }
        let create = unsafeBitCast(method_getImplementation(m), to: (@convention(c) (AnyClass, Selector, CGPoint, CGFloat) -> AnyObject?).self)
        // SwiftUI 的捲動區自己不知道裡面的按鈕（會說「就是我」），要再往外問到裝整個畫面的那一層（v12.17.87）
        func inside(_ x: UIView) -> Bool {
            let name = NSStringFromClass(type(of: x))
            return name.contains("PlatformGroupContainer") || name.contains("HostingScrollView") || name.contains("PlatformContainer") || name.contains("_UIInheritedView")
        }
        var v: UIView? = hit, first: NSObject?
        while let now = v {
            if let (f, s) = imp(now, ask, (@convention(c) (AnyObject, Selector, AnyObject) -> AnyObject?).self),
               let context = create(c, make, window.convert(p, to: now), 0), let found = f(now, s, context) as? NSObject {
                if !(found is UIView) { return found }
                first = first ?? found
            }
            if !inside(now) { break }
            v = now.superview
        }
        return first ?? hit
    }

    /// 上一次手指碰到的是誰（寫進測試結果用）
    static private(set) var touched = ""

    /// 上一次按住的時候，系統把觸控交給了哪些手勢、各到什麼狀態（0 還在看、1 開始、2 有動、3 完成、5 失敗）
    static private(set) var gestures = ""

    /// 手指按下、滑、放開（點是視窗座標，後面的數字是走到那一點之前等幾秒），走系統真正的手勢判斷（v12.17.86）。
    /// holding：按下去之後停多久；then：停完才決定要滑到哪裡（例如等東西出現）；cancel：最後是被系統打斷，不是放開
    static func finger(_ path: [(CGPoint, Double)], in window: UIWindow, holding: Double = 0.05, cancel: Bool = false,
                       then: () -> [(CGPoint, Double)] = { [] }) async -> Bool {
        guard let first = path.first?.0, let hit = window.hitTest(first, with: nil) else { return false }
        fixCoalesced()
        let t = UITouch()
        set(t, "setWindow:", object: window)
        set(t, "setTapCount:", int: 1)
        move(t, to: first, fresh: true)
        let target = receiver(hit, first, in: window)
        touched = NSStringFromClass(type(of: hit)) + " → " + NSStringFromClass(type(of: target))
        set(t, "setView:", object: target)
        if t.responds(to: NSSelectorFromString("setGestureView:")) { set(t, "setGestureView:", object: target) }
        set(t, "_setIsFirstTouchForView:", flag: true)
        poke(t, "_type", "q", Int(UITouch.TouchType.direct.rawValue))
        guard send(t, .began, first, to: nil) else { return false }
        try? await Task.sleep(for: .seconds(holding))
        gestures = (t.gestureRecognizers ?? []).map { "\(type(of: $0)) \($0.state.rawValue)" }.joined(separator: "、")
        var last = first
        for (p, after) in path.dropFirst() + then() {
            // 一段分成幾小步走，跟手指一樣
            for k in 1 ... 4 {
                try? await Task.sleep(for: .seconds(after / 4))
                _ = send(t, .moved, CGPoint(x: last.x + (p.x - last.x) * CGFloat(k) / 4, y: last.y + (p.y - last.y) * CGFloat(k) / 4), to: nil)
            }
            last = p
        }
        try? await Task.sleep(for: .milliseconds(16))
        return send(t, cancel ? .cancelled : .ended, last, to: nil)
    }

    // MARK: 寫不進去的時候：看卡在哪一步

    /// 掛在視窗上、只看不搶：觸控有沒有真的走到手勢
    private final class Sniffer: UIGestureRecognizer, UIGestureRecognizerDelegate {
        var log: [String] = []
        private func note(_ s: String, _ t: Set<UITouch>) { if log.count < 6 { log.append("\(s)（型 \(t.first?.type.rawValue ?? -1)）") } }
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { note("下", touches) }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { note("移", touches) }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { note("抬", touches); state = .failed }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { note("取消", touches); state = .failed }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }

    private static func family(_ c: AnyClass) -> String {
        var out: [String] = [], k: AnyClass? = c
        while let x = k, x != NSObject.self { out.append(NSStringFromClass(x)); k = class_getSuperclass(x) }
        return out.joined(separator: " → ")
    }

    private static func methods(_ c: AnyClass, _ keep: (String) -> Bool) -> String {
        var n: UInt32 = 0
        guard let list = class_copyMethodList(c, &n) else { return "" }
        defer { free(list) }
        return (0 ..< Int(n)).map { NSStringFromSelector(method_getName(list[$0])) }.filter(keep).sorted().joined(separator: "、")
    }

    /// 觸控底下一層一層的畫面，各掛了哪些手勢
    private static func tree(_ from: UIView) -> [String] {
        var out: [String] = [], v: UIView? = from
        while let x = v {
            let list = (x.gestureRecognizers ?? []).map { "\(type(of: $0))\($0.isEnabled ? "" : "（關）")[\($0.allowedTouchTypes.map(\.stringValue).joined(separator: ","))]" }
            out.append("   \(type(of: x))：" + (list.isEmpty ? "—" : list.joined(separator: "、")))
            v = x.superview
        }
        return out
    }

    /// 不用手指、直接按下這個位置的 SwiftUI 按鈕（輔助使用的「啟用」，跟旁白點兩下一樣）。
    /// 彈出面板裡的捲動區，假的手指碰不到（平常用得好好的「卡片樣式」也一樣），只能這樣試。回傳按到的名稱
    static func activate(_ p: CGPoint, in root: UIView) -> String? {
        if !axOn, let lib = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW), let f = dlsym(lib, "_AXSSetAutomationEnabled") {
            unsafeBitCast(f, to: (@convention(c) (Int32) -> Void).self)(1)
        }
        axOn = true
        var best: NSObject?, area = CGFloat.greatestFiniteMagnitude, seen = Set<ObjectIdentifier>()
        func look(_ x: NSObject, _ depth: Int) {
            guard depth < 40, seen.insert(ObjectIdentifier(x)).inserted else { return }
            let f = x.accessibilityFrame
            if x.isAccessibilityElement, x.accessibilityTraits.contains(.button), f.contains(p), f.width * f.height < area {
                best = x
                area = f.width * f.height
            }
            for case let e as NSObject in x.accessibilityElements ?? [] { look(e, depth + 1) }
            for v in (x as? UIView)?.subviews ?? [] { look(v, depth + 1) }
        }
        look(root, 0)
        axSeen = seen.count
        guard let b = best, b.accessibilityActivate() else { return nil }
        return b.accessibilityLabel ?? "（沒有名稱）"
    }
    private static var axOn = false
    static private(set) var axSeen = 0

    /// 這一塊裡面每隔 12 點問一次，有幾個地方碰得到 SwiftUI 的按鈕
    static func targets(in r: CGRect, _ window: UIWindow) -> String {
        var hit = 0, all = 0
        for x in stride(from: r.minX + 6, to: r.maxX, by: 12) {
            for y in stride(from: r.minY + 6, to: r.maxY, by: 12) {
                let p = CGPoint(x: x, y: y)
                guard let v = window.hitTest(p, with: nil) else { continue }
                all += 1
                if !(receiver(v, p, in: window) is UIView) { hit += 1 }
            }
        }
        return "\(all) 個點裡 \(hit) 個碰得到"
    }

    /// 這個位置碰到誰、一層一層往外各掛了哪些手勢（點了沒反應的時候印出來看）
    static func under(_ p: CGPoint, in window: UIWindow) -> String {
        guard let hit = window.hitTest(p, with: nil) else { return "什麼都沒碰到" }
        let r = receiver(hit, p, in: window)
        let own = (r.responds(to: NSSelectorFromString("gestureRecognizers")) ? r.value(forKey: "gestureRecognizers") as? [UIGestureRecognizer] ?? [] : []).map { "\(type(of: $0))" }.joined(separator: "、")
        // SwiftUI 的手勢掛在一層一層的「容器」上，不在 UIView 上
        var chain: [String] = [], c: NSObject? = r
        let up = NSSelectorFromString("_parentGestureRecognizerContainer")
        while let x = c, chain.count < 14 {
            let list = x.responds(to: NSSelectorFromString("gestureRecognizers")) ? x.value(forKey: "gestureRecognizers") as? [UIGestureRecognizer] ?? [] : []
            chain.append("   容器 \(type(of: x))：" + list.map { "\(type(of: $0))" }.joined(separator: "、"))
            c = x.responds(to: up) ? x.perform(up)?.takeUnretainedValue() as? NSObject : (x as? UIResponder)?.next
        }
        return "\(type(of: hit)) → \(type(of: r))（\(own)）\n" + chain.joined(separator: "\n") + "\n" + tree(hit).joined(separator: "\n")
    }

    /// 一種一種試，寫得進去的就用它；試的過程都印出來
    static func choose(on canvas: PKCanvasView, at p: CGPoint) async -> String {
        guard let window = canvas.window else { return "畫布不在畫面上" }
        let g = canvas.drawingGestureRecognizer
        var out = ["寫字的手勢 \(family(type(of: g)))，開 \(g.isEnabled)，狀態 \(g.state.rawValue)，掛在 \(g.view.map { NSStringFromClass(type(of: $0)) } ?? "沒有")"]
        let words = ["ouch", "rawing", "encil", "arget"]
        out.append("它的方法：" + methods(type(of: g)) { s in words.contains { s.contains($0) } })
        out.append("觸控的方法：" + methods(UITouch.self) { $0.hasPrefix("_set") || $0.hasPrefix("set") })
        out.append("App 的方法：" + methods(UIApplication.self) { $0.contains("ouchesEvent") || $0.contains("EventEnvironment") })
        out.append("碰到的是")
        out += tree(g.view ?? canvas)
        for w in Way.allCases {
            way = w
            let sniff = Sniffer(target: nil, action: nil)
            sniff.cancelsTouchesInView = false
            sniff.delaysTouchesEnded = false
            sniff.delegate = sniff
            window.addGestureRecognizer(sniff)
            let before = canvas.drawing.strokes.count
            var steps: [String] = []
            let sent = await write(scribble(at: p, size: 60, turn: 1), on: canvas) { name, t in
                let who = (t.gestureRecognizers ?? []).map { "\(type(of: $0))" }
                steps.append("\(name)：狀態 \(g.state.rawValue)、\(g.numberOfTouches) 點、型 \(t.type.rawValue)、位置 \(t.preciseLocation(in: canvas))、掛著 \(who.count) 個手勢\(name == "下筆" ? "（\(who.joined(separator: "、"))）" : "")")
            }
            try? await Task.sleep(for: .seconds(1.2))
            window.removeGestureRecognizer(sniff)
            let more = canvas.drawing.strokes.count - before
            out.append("【\(w.rawValue)】送出 \(sent)，多了 \(more) 筆；視窗的手勢看到：\(sniff.log.isEmpty ? "什麼都沒有" : sniff.log.joined(separator: "、"))")
            out += steps.map { "   " + $0 }
            if more == 1 { out.append("用這一種"); return out.joined(separator: "\n") }
        }
        way = .event
        out.append("三種都寫不進去")
        return out.joined(separator: "\n")
    }

    /// 觸控物件裡面有哪些變數（第一次跑看名字用）
    static func ivars() -> String {
        var n: UInt32 = 0
        guard let list = class_copyIvarList(UITouch.self, &n) else { return "" }
        defer { free(list) }
        return (0 ..< Int(n)).map { i in
            (ivar_getName(list[i]).map { String(cString: $0) } ?? "?") + " " + (ivar_getTypeEncoding(list[i]).map { String(cString: $0) } ?? "?").prefix(12)
        }.joined(separator: "、")
    }
    #else
    static func write(_ points: [CGPoint], on canvas: PKCanvasView, look: ((String, UITouch) -> Void)? = nil) async -> Bool { false }
    static let touched = "只有模擬器能用"
    static let gestures = ""
    static func targets(in r: CGRect, _ window: UIWindow) -> String { "" }
    static func activate(_ p: CGPoint, in root: UIView) -> String? { nil }
    static let axSeen = 0
    static func under(_ p: CGPoint, in window: UIWindow) -> String { "" }
    static func finger(_ path: [(CGPoint, Double)], in window: UIWindow, holding: Double = 0.05, cancel: Bool = false,
                       then: () -> [(CGPoint, Double)] = { [] }) async -> Bool { false }
    static func choose(on canvas: PKCanvasView, at p: CGPoint) async -> String { "只有模擬器能用" }
    static func ivars() -> String { "" }
    #endif

    /// 像寫一個字的彎曲筆畫
    static func scribble(at p: CGPoint, size: CGFloat, turn: Int) -> [CGPoint] {
        (0 ..< 16).map { k in
            let a = CGFloat(k) / 15
            return CGPoint(x: p.x + a * size, y: p.y + sin(a * 7 + CGFloat(turn)) * size * 0.35)
        }
    }
}
