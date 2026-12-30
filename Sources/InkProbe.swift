import ObjectiveC
import PencilKit
import UIKit

// InkProbe.swift（v12.17.85，自動測試用）：PencilKit 在背景把整頁手寫拿去做辨識，花多少力氣、有沒有辦法關掉。
// 場景 inkrec：列出相關的方法、誰在叫，再用三種做法各跑同一串動作比處理器時間。平常不會跑。

/// 0：照系統的；1：把 PKDrawing 的 recognitionEnabled 固定成關；2：不把筆跡交給辨識
enum InkHook {
    nonisolated(unsafe) static var mode = 0
    nonisolated(unsafe) static var calls: [String: Int] = [:]
    nonisolated(unsafe) static var stacks: [String: [String]] = [:]
    private static let lock = NSLock()

    static func note(_ name: String) {
        lock.lock()
        defer { lock.unlock() }
        calls[name, default: 0] += 1
        if stacks[name] == nil { stacks[name] = Array(Thread.callStackSymbols.dropFirst(2).prefix(14)) }
    }

    /// 換掉一個方法，回傳原本的
    static func swap(_ cls: String, _ name: String, _ make: (IMP, Selector) -> Any) -> String {
        guard let c = NSClassFromString(cls) else { return "\(cls)：沒有這個類別" }
        let sel = NSSelectorFromString(name)
        guard let m = class_getInstanceMethod(c, sel) else { return "\(cls) \(name)：沒有" }
        let type = method_getTypeEncoding(m).map { String(cString: $0) } ?? "?"
        method_setImplementation(m, imp_implementationWithBlock(make(method_getImplementation(m), sel)))
        return "\(cls) \(name)：有（\(type)）"
    }

    static func install() -> [String] {
        typealias One = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        typealias Two = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?) -> Void
        typealias Flag = @convention(c) (AnyObject, Selector, ObjCBool) -> Void
        var out: [String] = []
        out.append(swap("PKDrawing", "setRecognitionEnabled:") { imp, sel in
            let old = unsafeBitCast(imp, to: Flag.self)
            let new: @convention(block) (AnyObject, ObjCBool) -> Void = { me, on in
                note("setRecognitionEnabled:\(on.boolValue ? 1 : 0)")
                old(me, sel, mode == 1 ? false : on)
            }
            return new
        })
        out.append(swap("PKRecognitionSessionManager", "setDrawing:withVisibleOnscreenStrokes:") { imp, sel in
            let old = unsafeBitCast(imp, to: Two.self)
            let new: @convention(block) (AnyObject, AnyObject?, AnyObject?) -> Void = { me, a, b in
                note("setDrawing:withVisibleOnscreenStrokes:")
                if mode != 2 { old(me, sel, a, b) }
            }
            return new
        })
        for name in ["setDrawing:", "setVisibleOnscreenStrokes:"] {
            out.append(swap("PKRecognitionSessionManager", name) { imp, sel in
                let old = unsafeBitCast(imp, to: One.self)
                let new: @convention(block) (AnyObject, AnyObject?) -> Void = { me, a in
                    note("PKRecognitionSessionManager \(name)")
                    if mode != 2 { old(me, sel, a) }
                }
                return new
            })
        }
        return out
    }

    /// 名稱裡有「recogni」的方法、變數（PencilKit 整個掃一遍）
    static func names() -> [String] {
        guard let c = NSClassFromString("PKCanvasView"), let image = class_getImageName(c) else { return ["找不到 PencilKit"] }
        var n: UInt32 = 0
        guard let list = objc_copyClassNamesForImage(image, &n) else { return [] }
        defer { free(UnsafeMutableRawPointer(mutating: list)) }
        var out: [String] = []
        for i in 0 ..< Int(n) {
            let name = String(cString: list[i])
            guard let k = NSClassFromString(name) else { continue }
            var found: [String] = []
            var m: UInt32 = 0
            if let ms = class_copyMethodList(k, &m) {
                for j in 0 ..< Int(m) {
                    let s = NSStringFromSelector(method_getName(ms[j]))
                    if s.lowercased().contains("recogni"), !s.contains("estureRecogni"), !s.contains("shapeRecogni") { found.append(s) }
                }
                free(ms)
            }
            var v: UInt32 = 0
            if let vs = class_copyIvarList(k, &v) {
                for j in 0 ..< Int(v) {
                    let s = ivar_getName(vs[j]).map { String(cString: $0) } ?? ""
                    if s.lowercased().contains("recogni"), !s.contains("estureRecogni") { found.append("〔\(s)〕") }
                }
                free(vs)
            }
            if !found.isEmpty { out.append("\(name)：" + found.joined(separator: " ")) }
        }
        return out
    }
}

@MainActor
enum InkProbe {
    static func run(_ library: LibraryModel) {
        Task { @MainActor in
            var out: [String] = []
            print("== 名稱裡有 recogni 的\n" + InkHook.names().joined(separator: "\n"))
            out += InkHook.install()
            let board = PowerSelfTest.testBoard(library)
            let titles = ["照系統的", "recognitionEnabled 關掉", "不交給辨識"]
            var rows: [[String]] = [[], [], []]
            for _ in 0 ..< 2 {
                for mode in 0 ..< 3 {
                    InkHook.mode = mode
                    var line: [String] = []
                    for (name, ms) in await PowerSelfTest.inkCost(library, board) { line.append("\(name) \(ms)") }
                    rows[mode].append(line.joined(separator: "、"))
                    print("\(titles[mode])：" + line.joined(separator: "、"))
                }
            }
            for (name, stack) in InkHook.stacks.sorted(by: { $0.key < $1.key }) {
                print("== 誰叫 \(name)\n" + stack.joined(separator: "\n"))
            }
            out.append("叫了幾次：" + InkHook.calls.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: "、"))
            for mode in 0 ..< 3 { out.append("\(titles[mode])，其他執行緒用掉幾毫秒：\n  " + rows[mode].joined(separator: "\n  ")) }
            print("====== 結果")
            print(out.joined(separator: "\n"))
            print("[場景結果]")
        }
    }
}
