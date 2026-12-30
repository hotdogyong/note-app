import ObjectiveC
import PencilKit
import UIKit

// InkProbe.swift（v12.17.85，自動測試用）：PencilKit 在背景把整頁手寫拿去做辨識，花多少力氣、有沒有辦法關掉。
// 場景 inkrec：列出相關的方法、誰在叫，再用幾種做法各跑同一串動作比處理器時間。平常不會跑。

/// 0：照系統的；1：不讓畫布啟動辨識；2：不把筆跡交給辨識；3：筆跡變了不通知辨識
enum InkHook {
    nonisolated(unsafe) static var mode = 0
    nonisolated(unsafe) static var calls: [String: Int] = [:]
    nonisolated(unsafe) static var stacks: [String: [String]] = [:]
    private static let lock = NSLock()

    static func note(_ name: String) {
        lock.lock()
        defer { lock.unlock() }
        calls["\(mode)｜\(name)", default: 0] += 1
        if stacks[name] == nil { stacks[name] = Array(Thread.callStackSymbols.dropFirst(2).prefix(16)) }
    }

    /// 這個類別自己的方法（名稱、參數型別）
    static func methods(_ cls: String) -> [(name: String, type: String, method: Method)] {
        guard let k = NSClassFromString(cls) else { return [] }
        var n: UInt32 = 0
        guard let list = class_copyMethodList(k, &n) else { return [] }
        defer { free(list) }
        return (0 ..< Int(n)).map { i in
            let type = method_getTypeEncoding(list[i]).map { String(cString: $0) } ?? "?"
            return (NSStringFromSelector(method_getName(list[i])), type.filter { !$0.isNumber }, list[i])
        }
    }

    /// 這個方法在哪一種做法不要做（nil＝只數幾次）
    private static func blockedIn(_ cls: String, _ name: String) -> Int? {
        if cls == "PKAttachmentView", name.hasPrefix("_initializeRecognition") { return 1 }
        if cls == "PKRecognitionController" || cls == "PKRecognitionSessionManager",
           name.hasPrefix("setDrawing") || name.contains("isibleOnscreenStrokes") { return 2 }
        if cls == "PKDrawing", ["setNeedsRecognitionUpdate", "_updateRecognitionSession"].contains(name) { return 3 }
        return nil
    }

    /// 參數簡單的方法換成「數一下再照做」；擋的那幾種做法就不照做
    static func watch(_ cls: String, only: ((String) -> Bool)? = nil) -> [String] {
        typealias F0 = @convention(c) (AnyObject, Selector) -> Void
        typealias F1 = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        typealias F2 = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?) -> Void
        typealias F2B = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?, ObjCBool) -> Void
        typealias F1B = @convention(c) (AnyObject, Selector, AnyObject?, ObjCBool) -> Void
        typealias FB = @convention(c) (AnyObject, Selector, ObjCBool) -> Void
        var out: [String] = []
        for (name, type, m) in methods(cls) {
            if name == "dealloc" || name.hasPrefix(".") || name.hasPrefix("init") { continue }
            if let only, !only(name) { continue }
            let block = blockedIn(cls, name)
            let sel = method_getName(m)
            let imp = method_getImplementation(m)
            let full = "\(cls) \(name)"
            let make: Any?
            switch type {
            case "v@:":
                let old = unsafeBitCast(imp, to: F0.self)
                let new: @convention(block) (AnyObject) -> Void = { me in note(full); if mode == 0 || mode != block { old(me, sel) } }
                make = new
            case "v@:@":
                let old = unsafeBitCast(imp, to: F1.self)
                let new: @convention(block) (AnyObject, AnyObject?) -> Void = { me, a in note(full); if mode == 0 || mode != block { old(me, sel, a) } }
                make = new
            case "v@:@@":
                let old = unsafeBitCast(imp, to: F2.self)
                let new: @convention(block) (AnyObject, AnyObject?, AnyObject?) -> Void = { me, a, b in
                    note(full)
                    if mode == 0 || mode != block { old(me, sel, a, b) }
                }
                make = new
            case "v@:@@B":
                let old = unsafeBitCast(imp, to: F2B.self)
                let new: @convention(block) (AnyObject, AnyObject?, AnyObject?, ObjCBool) -> Void = { me, a, b, c in
                    note(full)
                    if mode == 0 || mode != block { old(me, sel, a, b, c) }
                }
                make = new
            case "v@:@B":
                let old = unsafeBitCast(imp, to: F1B.self)
                let new: @convention(block) (AnyObject, AnyObject?, ObjCBool) -> Void = { me, a, c in
                    note(full)
                    if mode == 0 || mode != block { old(me, sel, a, c) }
                }
                make = new
            case "v@:B":
                let old = unsafeBitCast(imp, to: FB.self)
                let new: @convention(block) (AnyObject, ObjCBool) -> Void = { me, c in note(full); if mode == 0 || mode != block { old(me, sel, c) } }
                make = new
            default:
                make = nil
            }
            if let make { method_setImplementation(m, imp_implementationWithBlock(make)) }
            if let block { out.append("做法 \(block) 擋 \(full)（\(type)）：\(make == nil ? "型別不一樣，沒換" : "換好了")") }
        }
        return out
    }

    /// 相關類別的方法全部印出來
    static func dump() -> String {
        var out = ["系統 \(ProcessInfo.processInfo.operatingSystemVersionString)"]
        for cls in ["PKRecognitionController", "PKRecognitionSessionManager", "PKAttachmentView", "CHRecognitionSession"] {
            let list = methods(cls)
            out.append("== \(cls)：\(list.count) 個" + (NSClassFromString(cls) == nil ? "（沒有這個類別）" : ""))
            out += list.map { "   \($0.name)　\($0.type)" }.sorted()
        }
        for cls in ["PKCanvasView", "PKTiledView", "PKTiledCanvasView", "PKDrawing", "PKSelectionController", "PKSmartSelectionController", "PKStrokeProvider"] {
            let list = methods(cls).filter {
                let s = $0.name.lowercased()
                return s.contains("recogni") || s.contains("handwriting") || s.contains("onscreen") || s.contains("visiblestroke") || s.contains("detector")
                    || s.contains("strokeprovider") || s.contains("attachment")
            }
            out.append("== \(cls)（挑過）：\(list.count) 個")
            out += list.map { "   \($0.name)　\($0.type)" }.sorted()
        }
        return out.joined(separator: "\n")
    }

    static func install() -> [String] {
        var out: [String] = []
        out += watch("PKAttachmentView") { $0.contains("ecogni") || $0.contains("nscreen") }
        out += watch("PKRecognitionController")
        out += watch("PKRecognitionSessionManager")
        out += watch("PKDrawing") { $0.contains("ecogni") }
        return out
    }
}

@MainActor
enum InkProbe {
    private static func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    /// 場景 inkpen：假裝 Pencil 真的在寫（走 PencilKit 自己收筆的那條路），四種做法各寫 24 筆：
    /// 筆跡有沒有少、上一步和橡皮擦對不對、其他執行緒花多少
    static func pen(_ library: LibraryModel) {
        Task { @MainActor in
            print("觸控裡面的變數：" + FakePencil.ivars())
            var out = InkHook.install()
            let titles = ["照系統的", "不讓畫布啟動辨識", "不把筆跡交給辨識", "筆跡變了不通知辨識"]
            let board = PowerSelfTest.testBoard(library)
            func ok(_ b: Bool) -> String { b ? "對" : "不對" }
            for mode in 0 ..< 4 {
                InkHook.mode = mode
                library.openNotebook = nil
                await wait(1)
                library.openNotebook = library.notebook(board.id) ?? board
                await wait(4)
                guard let v = NotebookView.openViews.allObjects.first(where: { $0.window != nil }), let pv = v.pageViews.values.first, let window = v.window else { continue }
                v.selfTestZoom(percent: 0.6)
                await wait(5)
                let mid = CGPoint(x: window.bounds.midX - 200, y: window.bounds.midY - 150)
                @MainActor func count() -> Int { pv.canvas.drawing.strokes.count }
                let before = count()
                let a = PowerMark.now()
                var sent = 0
                for i in 0 ..< 24 {
                    let p = CGPoint(x: mid.x + CGFloat(i % 6) * 62, y: mid.y + CGFloat(i / 6) * 56)
                    if await FakePencil.write(FakePencil.scribble(at: p, size: 44, turn: i), on: pv.canvas) { sent += 1 }
                    await wait(0.12)
                }
                await wait(1.5)
                let used = PowerMark.now().since(a)
                let wrote = count() - before
                out.append("\(titles[mode])：寫 24 筆，送出 \(sent)，多了 \(wrote) 筆 \(ok(wrote == 24))；主執行緒 \(Int(used.main * 1000)) ms、其他 \(Int((used.cpu - used.main) * 1000)) ms（\(String(format: "%.1f", used.at)) 秒）")
                print(out.last ?? "")
                for _ in 0 ..< 5 { v.performUndo(); await wait(0.25) }
                let undone = count()
                v.performRedo()
                await wait(0.4)
                out.append("　　上一步 5 次剩 \(undone - before) \(ok(undone - before == wrote - 5))，重做一次 \(count() - before) \(ok(count() - before == wrote - 4))，上一步按鈕 \(v.model.canUndo)")
                // 橡皮擦：從第一排中間劃過去
                let tool = pv.canvas.tool
                pv.canvas.tool = PKEraserTool(.vector)
                let left = count()
                _ = await FakePencil.write((0 ..< 40).map { CGPoint(x: mid.x - 6 + CGFloat($0) * 9.6, y: mid.y + 2) }, on: pv.canvas)
                await wait(0.8)
                pv.canvas.tool = tool
                let erased = left - count()
                out.append("　　橡皮擦劃過一排，少了 \(erased) 筆 \(ok(erased >= 4))")
                print(out.suffix(2).joined(separator: "\n"))
                v.performUndo()
                await wait(0.5)
                out.append("　　上一步：擦掉的回來 \(ok(count() == left))")
                Store.finishPendingSaves()
                await wait(1)
                let saved = Store.loadDrawing(pv.page.id).strokes.count
                out.append("　　存進檔案的 \(saved) 筆 \(ok(saved == count()))")
            }
            if !FakePencil.missing.isEmpty { out.append("找不到：" + FakePencil.missing.sorted().joined(separator: "、")) }
            out.append("叫了幾次（做法｜方法）：\n  " + InkHook.calls.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: "\n  "))
            print("====== 結果")
            print(out.joined(separator: "\n"))
            print("[場景結果]")
        }
    }

    static func run(_ library: LibraryModel) {
        Task { @MainActor in
            print(InkHook.dump())
            var out = InkHook.install()
            let board = PowerSelfTest.testBoard(library)
            let titles = ["照系統的", "不讓畫布啟動辨識", "不把筆跡交給辨識", "筆跡變了不通知辨識"]
            var rows: [[String]] = [[], [], [], []]
            for _ in 0 ..< 2 {
                for mode in 0 ..< 4 {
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
            out.append("叫了幾次（做法｜方法）：\n  " + InkHook.calls.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: "\n  "))
            for mode in 0 ..< 4 { out.append("\(titles[mode])，其他執行緒用掉幾毫秒：\n  " + rows[mode].joined(separator: "\n  ")) }
            print("====== 結果")
            print(out.joined(separator: "\n"))
            print("[場景結果]")
        }
    }
}
