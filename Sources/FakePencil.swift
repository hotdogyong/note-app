import ObjectiveC
import PencilKit
import UIKit

// FakePencil.swift（v12.17.85，自動測試用）：假裝 Pencil 在畫面上寫。平常使用時什麼都不會做，實機上整個不能用。
// 做一個假的觸控交給 App，走的是系統手寫畫布（PencilKit）真正的那條路：下筆、移動、抬筆、收成一筆、通知筆記本。
// 以前的測試都是直接把畫布的內容換掉，寫字那條路上的東西壞了測不出來。

@MainActor
enum FakePencil {
    /// 找不到的方法（系統改版了）
    static private(set) var missing: Set<String> = []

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
        if let (f, s) = imp(t, "_setLocationInWindow:resetPrevious:", (@convention(c) (AnyObject, Selector, CGPoint, ObjCBool) -> Void).self) { f(t, s, p, ObjCBool(fresh)) }
    }

    /// 變數直接寫進去（型別要對）
    private static func poke<T>(_ o: NSObject, _ name: String, _ type: String, _ v: T) {
        guard let i = class_getInstanceVariable(Swift.type(of: o), name), ivar_getTypeEncoding(i).map({ String(cString: $0) }) == type else { missing.insert(name); return }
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

    private static func send(_ t: UITouch, _ phase: UITouch.Phase, _ p: CGPoint) -> Bool {
        set(t, "setTimestamp:", time: ProcessInfo.processInfo.systemUptime)
        if phase != .began { move(t, to: p, fresh: false) }
        set(t, "setPhase:", int: phase.rawValue)
        let h = hid(p, phase)
        set(t, "_setHidEvent:", raw: h)
        let get = NSSelectorFromString("_touchesEvent"), clear = NSSelectorFromString("_clearTouches"), add = "_addTouch:forDelayedDelivery:"
        guard UIApplication.shared.responds(to: get), let e = UIApplication.shared.perform(get)?.takeUnretainedValue() as? UIEvent else { missing.insert("_touchesEvent"); return false }
        if e.responds(to: clear) { e.perform(clear) } else { missing.insert("_clearTouches") }
        set(e, "_setHIDEvent:", raw: h)
        if let (f, s) = imp(e, add, (@convention(c) (AnyObject, Selector, AnyObject, ObjCBool) -> Void).self) { f(e, s, t, ObjCBool(false)) }
        UIApplication.shared.sendEvent(e)
        if let h { Unmanaged<AnyObject>.fromOpaque(h).release() }
        return true
    }

    /// 寫一筆（點是視窗座標）
    static func write(_ points: [CGPoint], on canvas: PKCanvasView) async -> Bool {
        guard let window = canvas.window, let first = points.first else { return false }
        fixCoalesced()
        let t = UITouch()
        set(t, "setWindow:", object: window)
        set(t, "setTapCount:", int: 1)
        move(t, to: first, fresh: true)
        let target = canvas.hitTest(canvas.convert(first, from: nil), with: nil) ?? canvas
        set(t, "setView:", object: target)
        set(t, "_setIsFirstTouchForView:", flag: true)
        set(t, "setIsTap:", flag: false)
        set(t, "setGestureView:", object: target)
        poke(t, "_type", "q", Int(UITouch.TouchType.pencil.rawValue))
        poke(t, "_pressure", "d", Double(0.5))
        poke(t, "_maximumPossiblePressure", "d", Double(1))
        poke(t, "_altitudeAngle", "d", Double(1))
        guard send(t, .began, first) else { return false }
        for p in points.dropFirst() {
            try? await Task.sleep(for: .milliseconds(8))
            _ = send(t, .moved, p)
        }
        try? await Task.sleep(for: .milliseconds(8))
        return send(t, .ended, points.last ?? first)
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
    static func write(_ points: [CGPoint], on canvas: PKCanvasView) async -> Bool { false }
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
