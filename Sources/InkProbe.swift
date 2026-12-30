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
                print(out.suffix(5).joined(separator: "\n"))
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
}
