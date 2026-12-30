import ObjectiveC
import PencilKit
import UIKit

// InkProbe.swift（v12.17.85，自動測試用）：不讓系統在背景辨識手寫（InkRecognition.swift）之後，
// 省多少（場景 inkrec）、寫字上一步橡皮擦存檔正不正常（場景 inkpen，假的 Pencil 走系統手寫畫布真正收筆的那條路）。平常不會跑。

@MainActor
enum InkProbe {
    private static func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    private static func ok(_ b: Bool) -> String { b ? "對" : "不對" }
    private static func title(_ skip: Bool) -> String { skip ? "不做背景辨識" : "照系統的" }

    /// 系統跟辨識有關的方法（名稱、參數型別）。iPadOS 改版、InkRecognition 找不到方法的時候，從這裡找新的名字
    private static func names() -> String {
        var out = ["系統 \(ProcessInfo.processInfo.operatingSystemVersionString)｜換掉的方法：\(InkRecognition.blocked ?? "沒有找到")"]
        for cls in ["PKAttachmentView", "PKRecognitionController", "PKRecognitionSessionManager", "PKDrawing"] {
            guard let k = NSClassFromString(cls) else { out.append("== 沒有 \(cls)"); continue }
            var n: UInt32 = 0
            guard let list = class_copyMethodList(k, &n) else { continue }
            defer { free(list) }
            let rows = (0 ..< Int(n)).map { i in
                "   \(NSStringFromSelector(method_getName(list[i])))　\((method_getTypeEncoding(list[i]).map { String(cString: $0) } ?? "?").filter { !$0.isNumber })"
            }.filter { cls.hasPrefix("PKRecog") || $0.contains("ecogni") || $0.contains("nscreen") }
            out.append("== \(cls)：\(rows.count) 個\n" + rows.sorted().joined(separator: "\n"))
        }
        return out.joined(separator: "\n")
    }

    /// 場景 inkrec：同一串動作（打開停著、寫、捲、縮放），照系統的、不做的輪流各兩次，比主執行緒以外花多少
    static func run(_ library: LibraryModel) {
        Task { @MainActor in
            print(names())
            var out = ["換掉的方法：\(InkRecognition.blocked ?? "沒有找到") \(ok(InkRecognition.blocked != nil))"]
            let board = PowerSelfTest.testBoard(library)
            for round in 1 ... 2 {
                for skip in [false, true] {
                    InkRecognition.skip = skip
                    let line = await PowerSelfTest.inkCost(library, board).map { "\($0.0) \($0.1)" }.joined(separator: "、")
                    out.append("第 \(round) 輪　\(title(skip))，其他執行緒用掉幾毫秒：\(line)")
                    print(out.last ?? "")
                }
            }
            InkRecognition.skip = true
            out.append(InkRecognition.text)
            print("====== 結果")
            print(out.joined(separator: "\n"))
            print("[場景結果]")
        }
    }

    /// 場景 inkpen：假的 Pencil 寫 24 筆，看筆跡有沒有少、上一步和橡皮擦對不對、存進檔案的筆數
    static func pen(_ library: LibraryModel) {
        Task { @MainActor in
            print("觸控裡面的變數：" + FakePencil.ivars())
            var out = ["換掉的方法：\(InkRecognition.blocked ?? "沒有找到") \(ok(InkRecognition.blocked != nil))"]
            let board = PowerSelfTest.testBoard(library)
            var tried = false
            for skip in [false, true] {
                InkRecognition.skip = skip
                library.openNotebook = nil
                await wait(1)
                library.openNotebook = library.notebook(board.id) ?? board
                await wait(4)
                guard let v = NotebookView.openViews.allObjects.first(where: { $0.window != nil }), let pv = v.pageViews.values.first, let window = v.window else { continue }
                v.selfTestZoom(percent: 0.6)
                await wait(5)
                let mid = CGPoint(x: window.bounds.midX - 200, y: window.bounds.midY - 150)
                @MainActor func count() -> Int { pv.canvas.drawing.strokes.count }
                if !tried {
                    tried = true
                    print(await FakePencil.choose(on: pv.canvas, at: CGPoint(x: mid.x + 20, y: mid.y - 120)))
                    out.append("假的 Pencil：\(FakePencil.way.rawValue)")
                    await wait(1)
                }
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
                out.append("\(title(skip))：寫 24 筆，送出 \(sent)，多了 \(wrote) 筆 \(ok(wrote == 24))；主執行緒 \(Int(used.main * 1000)) ms、其他 \(Int((used.cpu - used.main) * 1000)) ms（\(String(format: "%.1f", used.at)) 秒）")
                print(out.last ?? "")
                for _ in 0 ..< 5 { v.performUndo(); await wait(0.25) }
                let undone = count()
                v.performRedo()
                await wait(0.4)
                out.append("　　上一步 5 次剩 \(undone - before) \(ok(undone - before == wrote - 5))，重做一次 \(count() - before) \(ok(count() - before == wrote - 4))，上一步按鈕 \(v.model.canUndo)")
                // 上一步之後馬上再寫：只能多一筆，收回的不能跑回來（v12.17.84 會）
                let here = count()
                _ = await FakePencil.write(FakePencil.scribble(at: CGPoint(x: mid.x + 40, y: mid.y + 260), size: 44, turn: 5), on: pv.canvas)
                for _ in 0 ..< 40 where count() == here { await wait(0.05) }
                await wait(0.3)
                let more = count() - here
                v.performUndo()
                await wait(0.4)
                out.append("　　上一步之後馬上再寫，多了 \(more) 筆 \(ok(more == 1))；再按上一步 \(ok(count() == here))")
                // 橡皮擦：從第一排中間劃過去
                let tool = pv.canvas.tool
                pv.canvas.tool = PKEraserTool(.vector)
                let left = count()
                _ = await FakePencil.write((0 ..< 40).map { CGPoint(x: mid.x - 6 + CGFloat($0) * 9.6, y: mid.y + 2) }, on: pv.canvas)
                await wait(0.8)
                pv.canvas.tool = tool
                let erased = left - count()
                out.append("　　橡皮擦劃過一排，少了 \(erased) 筆 \(ok(erased >= 4))")
                v.performUndo()
                await wait(0.5)
                out.append("　　上一步：擦掉的回來 \(ok(count() == left))")
                // 停筆後過 0.6～4 秒才存（上次存很久就等久一點）：等它自己存，看要多久
                let stopped = CACurrentMediaTime()
                var saved = -1
                while CACurrentMediaTime() - stopped < 12 {
                    await wait(0.3)
                    guard Store.waitingCount == 0 else { continue }
                    saved = Store.loadDrawing(pv.page.id).strokes.count
                    if saved == count() { break }
                }
                out.append(String(format: "　　停筆 %.1f 秒後檔案裡有 %d 筆 %@", CACurrentMediaTime() - stopped + 0.5, saved, ok(saved == count())))
                // 寫一筆馬上關掉：不能掉
                _ = await FakePencil.write(FakePencil.scribble(at: CGPoint(x: mid.x + 20, y: mid.y - 60), size: 40, turn: 3), on: pv.canvas)
                for _ in 0 ..< 40 where count() == left { await wait(0.05) }        // 等 PencilKit 收進畫布，收進去就馬上關
                let last = count(), page = pv.page.id
                library.openNotebook = nil
                await wait(1.5)
                Store.finishPendingSaves()
                saved = Store.loadDrawing(page).strokes.count
                out.append("　　寫一筆馬上關掉，檔案裡有 \(saved) 筆（多了 \(last - left)） \(ok(saved == last && last == left + 1))")
                print(out.suffix(6).joined(separator: "\n"))
            }
            InkRecognition.skip = true
            // 再打開來拍：剛剛寫的都還在
            library.openNotebook = library.notebook(board.id) ?? board
            await wait(4)
            NotebookView.openViews.allObjects.first(where: { $0.window != nil })?.selfTestZoom(percent: 0.6)
            await wait(3)
            if !FakePencil.missing.isEmpty { out.append("找不到：" + FakePencil.missing.sorted().joined(separator: "、")) }
            out.append(InkRecognition.text)
            print("====== 結果")
            print(out.joined(separator: "\n"))
            print("[場景結果]")
        }
    }

    /// 場景 inkback（v12.17.85）：收回、重做、刪掉、搬走、擦掉、拖到一半取消之後馬上再寫一筆：
    /// 只能多那一筆，其他的要跟剛剛一模一樣；再按上一步又回到剛剛。
    /// v12.17.84 的上一步直接把以前那一份放回畫布，再寫一筆，收回的全部跑回來。以前的測試都沒有「上一步之後再寫」
    static func back(_ library: LibraryModel) {
        Task { @MainActor in
            var out: [String] = []
            let board = PowerSelfTest.testBoard(library)
            library.openNotebook = board
            await wait(4)
            guard let v = NotebookView.openViews.allObjects.first(where: { $0.window != nil }), let pv = v.pageViews.values.first, let window = v.window else {
                print("不對：白板沒有打開\n[場景結果]")
                return
            }
            v.selfTestZoom(percent: 0.6)
            await wait(4)
            let mid = CGPoint(x: window.bounds.midX - 200, y: window.bounds.midY - 150)
            print(await FakePencil.choose(on: pv.canvas, at: CGPoint(x: mid.x + 20, y: mid.y - 120)))
            await wait(1)
            var n = 0
            @MainActor func keys() -> [StrokeKey] { pv.canvas.drawing.strokes.map { StrokeKey($0) } }
            @MainActor func write() async {
                let before = pv.canvas.drawing.strokes.count
                let p = CGPoint(x: mid.x + CGFloat(n % 6) * 62, y: mid.y + CGFloat(n / 6 % 6) * 50)
                n += 1
                _ = await FakePencil.write(FakePencil.scribble(at: p, size: 44, turn: n), on: pv.canvas)
                for _ in 0 ..< 40 where pv.canvas.drawing.strokes.count == before { await wait(0.05) }
                await wait(0.2)
            }
            var slow = 0.0
            @MainActor func undo(_ times: Int = 1) async {
                for _ in 0 ..< times {
                    let t = CACurrentMediaTime()
                    v.performUndo()
                    slow = max(slow, (CACurrentMediaTime() - t) * 1000)
                    await wait(0.3)
                }
            }
            /// 現在要是 want；馬上再寫一筆，只多那一筆；按上一步，又是 want
            @MainActor func check(_ name: String, _ want: [StrokeKey]) async {
                let a = keys() == want
                await write()
                let after = keys()
                let b = after.count == want.count + 1 && Array(after.prefix(want.count)) == want
                await undo()
                let c = keys() == want
                out.append("\(a && b && c ? "對" : "不對")：\(name)，再寫一筆多了 \(after.count - want.count) 筆"
                    + (a ? "" : "；寫之前就不一樣") + (b || after.count != want.count + 1 ? "" : "；舊的筆跡變了") + (c ? "" : "；按上一步沒有回到剛剛的樣子"))
                print(out.last ?? "")
            }
            for _ in 0 ..< 8 { await write() }
            let full = keys()
            await undo(3)
            await check("收回 3 筆", Array(full.dropLast(3)))
            await undo(3)
            for _ in 0 ..< 2 { v.performRedo(); await wait(0.3) }
            await check("收回 3 筆、重做 2 筆", Array(full.dropLast(4)))
            for _ in 0 ..< 5 { await write() }
            let base = keys()
            let end = base.count
            // 選取：刪掉、搬走、拖到一半取消
            v.showSelection(on: pv, indices: [end - 3, end - 2, end - 1])
            await wait(0.3)
            v.shapeEditor?.selfTestDelete()
            await wait(0.3)
            await check("選 3 筆刪掉", Array(base.dropLast(3)))
            await undo()
            v.dismissShapeEditor()
            await check("刪掉之後按上一步", base)
            v.showSelection(on: pv, indices: [end - 4, end - 2])
            await wait(0.3)
            _ = v.shapeEditor?.selfTestMove(by: CGPoint(x: 30, y: 240), steps: 4)
            await wait(0.5)
            v.dismissShapeEditor()
            await wait(0.2)
            let moved = keys()
            out.append("\(ok(zip(moved, base).filter { $0 != $1 }.count == 2))：搬了 2 筆")
            await check("選 2 筆搬走", moved)
            await undo()
            v.dismissShapeEditor()
            await check("搬走之後按上一步", base)
            v.showSelection(on: pv, indices: [end - 4, end - 2])
            await wait(0.3)
            v.shapeEditor?.selfTestHold(by: CGPoint(x: 50, y: 200))
            await wait(0.4)
            let held = pv.canvas.drawing.strokes.count
            v.dismissShapeEditor()
            await wait(0.3)
            await check("拖到一半取消（拖的時候畫布上少 \(end - held) 筆）", base)
            // 橡皮擦：第一排劃過去
            let tool = pv.canvas.tool
            pv.canvas.tool = PKEraserTool(.vector)
            _ = await FakePencil.write((0 ..< 40).map { CGPoint(x: mid.x - 6 + CGFloat($0) * 9.6, y: mid.y + 2) }, on: pv.canvas)
            await wait(0.8)
            pv.canvas.tool = tool
            let left = keys()
            await check("橡皮擦擦掉 \(end - left.count) 筆", left)
            await undo()
            await check("擦掉之後按上一步", base)
            await undo(2)
            let swaps = NotePageView.spareSwaps
            await wait(6)
            await check("收回 2 筆、停 6 秒（換過 \(NotePageView.spareSwaps - swaps) 次新畫布）", Array(base.dropLast(2)))
            for _ in 0 ..< 3 { await write() }
            let later = keys(), before = NotePageView.spareSwaps
            await undo(2)
            await wait(6)
            for _ in 0 ..< 2 { v.performRedo(); await wait(0.3) }
            await check("收回 2 筆、停 6 秒（換過 \(NotePageView.spareSwaps - before) 次新畫布）、重做 2 次", later)
            out.append("\(base.count) 筆的白板，按一次上一步主執行緒最久 \(Int(slow)) ms")
            // 便利貼裡的手寫
            var note = TextBox()
            note.sticky = true
            note.fill = [1, 0.9, 0.45]
            note.fillMode = 0
            note.fixedWidth = 420
            let s = pv.bounds.width / max(pv.page.spec.width, 1)
            let at = pv.convert(CGPoint(x: mid.x, y: mid.y + 330), from: nil)
            note.x = at.x / s
            note.y = at.y / s
            v.setTextsRecorded(v.model.texts(of: pv.page.id) + [note], pageID: pv.page.id)
            await wait(1)
            if let small = pv.textViews[note.id], let c = small.inkCanvas {
                @MainActor func jot(_ k: Int) async {
                    let before = small.inkCanvas?.drawing.strokes.count ?? 0
                    let p = c.convert(CGPoint(x: c.bounds.minX + 24 + CGFloat(k) * 42, y: c.bounds.minY + 26), to: nil)
                    _ = await FakePencil.write(FakePencil.scribble(at: p, size: 30, turn: k), on: c)
                    for _ in 0 ..< 30 where (small.inkCanvas?.drawing.strokes.count ?? 0) == before { await wait(0.05) }
                    await wait(0.3)
                }
                for k in 0 ..< 4 { await jot(k) }
                let four = c.drawing.strokes.count
                await undo(3)
                let one = c.drawing.strokes.count
                await jot(1)
                let two = c.drawing.strokes.count
                await undo()
                out.append("\(four == 4 && one == 1 && two == 2 && c.drawing.strokes.count == 1 ? "對" : "不對")：便利貼寫 4 筆（\(four)）、收回 3 筆（\(one)）、再寫一筆（\(two)）、上一步（\(c.drawing.strokes.count)）")
                v.performRedo()
                await wait(0.3)
                let again = c.drawing.strokes.count
                await jot(2)
                let three = c.drawing.strokes.count
                await undo(3)
                let none = c.drawing.strokes.count
                for _ in 0 ..< 3 { v.performRedo(); await wait(0.3) }
                out.append("\(again == 2 && three == 3 && none == 0 && c.drawing.strokes.count == 3 ? "對" : "不對")：便利貼重做（\(again)）、再寫一筆（\(three)）、收回 3 次（\(none)）、重做 3 次（\(c.drawing.strokes.count)）")
            } else {
                out.append("不對：便利貼沒有手寫的畫布")
            }
            out.append(contentsOf: await ways(window))
            print("====== 結果")
            print(out.joined(separator: "\n"))
            SelfTest.show(out.joined(separator: "\n"))
        }
    }

    /// 單獨一張系統的畫布：以前留著的那一份直接放回去（舊）、把現在這一份改成那些筆（新），系統各會怎麼樣
    private static func ways(_ window: UIWindow) async -> [String] {
        var out: [String] = []
        for direct in [true, false] {
            var c = PKCanvasView()
            @MainActor func fresh() async {
                c.removeFromSuperview()
                c = PKCanvasView(frame: CGRect(x: 60, y: 200, width: 640, height: 420))
                c.drawingPolicy = .pencilOnly
                c.tool = PKInkingTool(.pen, color: .black, width: 4)
                window.addSubview(c)
                await wait(0.6)
            }
            @MainActor func write(_ k: Int) async {
                let before = c.drawing.strokes.count
                _ = await FakePencil.write(FakePencil.scribble(at: c.convert(CGPoint(x: 20 + CGFloat(k % 8) * 74, y: 60 + CGFloat(k / 8) * 70), to: nil), size: 50, turn: k), on: c)
                for _ in 0 ..< 30 where c.drawing.strokes.count == before { await wait(0.05) }
                await wait(0.15)
            }
            @MainActor func put(_ old: PKDrawing) async {
                c.drawing = direct ? old : c.drawing.withStrokes(old.strokes)
                await wait(0.2)
            }
            await fresh()
            var steps = [c.drawing]
            for k in 0 ..< 4 { await write(k); steps.append(c.drawing) }
            for i in [3, 2, 1] { await put(steps[i]) }
            await write(5)
            let a = c.drawing.strokes.count
            await fresh()
            for k in 0 ..< 4 { await write(k) }
            let all = c.drawing
            c.drawing = all.removingStrokes([1, 2])
            await wait(0.2)
            await put(all)
            await write(5)
            let b = c.drawing.strokes.count
            await fresh()
            for k in 0 ..< 3 { await write(k) }
            let three = c.drawing, pen = c.tool
            c.tool = PKEraserTool(.vector)
            _ = await FakePencil.write((0 ..< 40).map { c.convert(CGPoint(x: 10 + CGFloat($0) * 7, y: 62), to: nil) }, on: c)
            await wait(0.6)
            c.tool = pen
            let gone = 3 - c.drawing.strokes.count
            await put(three)
            await write(5)
            out.append("\(direct ? "系統（直接放舊的）" : "系統（改現在這份）")：收回到 1 筆再寫＝\(a)（應該 2）、刪 2 筆放回再寫＝\(b)（應該 5）、擦掉 \(gone) 筆放回再寫＝\(c.drawing.strokes.count)（應該 4）")
            print(out.last ?? "")
            c.removeFromSuperview()
        }
        return out
    }
}
