import PencilKit
import UIKit

// InkWatch.swift（v12.20.2）：筆跡突然不見、動一下才回來（使用者，筆記本）。
// （筆記 App 的一部分；版本號與檔案清單在 ContentView.swift 開頭）
//
// 筆跡的資料一直都在，是系統的手寫畫布（PencilKit）有時候沒有把它畫出來，也不會通知 App。模擬器重現不出來。
// 所以停手之後自己看一次：挑幾塊有筆跡的地方，看畫布上有沒有東西；少了就先動一下（跟手指捲一點點一樣），
// 還是沒有就換一張新的畫布。每一次都記下當時剛做了什麼，`/perf` 的 inkGone 讀得到，才查得到是哪個動作造成的。
// 停手 1.2 秒（縮放完 0.5 秒）看一次、6 秒再看一次就停，不會一直耗電；白板不看（畫布自己會跟著畫面換位置）。
//
// v12.20.4（使用者的截圖：縮到 44%，右邊一整條沒畫，這裡卻說沒問題）：原因是換畫布時順序寫反（NotePageView.makeCanvas），已經修好。
// 這裡留著當保險：以前每一區只看最靠中間的一小塊，邊邊少了看不到；現在每一筆看三個點，從最邊邊的開始挑。
// 系統只看畫布「自己」有沒有捲動、縮放，捲整本筆記本它不知道，所以動一下要動畫布自己（NotePageView.nudgeCanvas）
@MainActor
final class InkWatch {
    /// 看了幾個點、幾個是空的、幾小塊整塊是空的
    struct Look {
        var all = 0, gone = 0, bad = 0
        var isGone: Bool { bad > 0 || (gone >= 2 && gone * 5 >= all) }
    }
    static var paused = false                                    // 自動測試：先不要自己救

    struct Note: Codable, Sendable {
        var at = Date()
        var what = ""                 // 剛做了什麼（新的在後面）
        var idle = 0.0                // 停手多久看到的
        var gone = 0
        var all = 0
        var zoom = 0.0
        var memory = 0
        var fixed = ""                // 怎麼救回來的
    }
    static private(set) var notes: [Note] = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Note].self, from: $0) } ?? []
    private static let file = URL.cachesDirectory.appendingPathComponent("筆跡沒畫出來.json")
    static var checks = 0
    static var worstMs = 0.0

    static var report: [String: Any] {
        let f = ISO8601DateFormatter()
        return ["checks": checks, "worstMs": Int(worstMs),
                "events": notes.suffix(30).map { n in
                    ["at": f.string(from: n.at), "what": n.what, "idle": n.idle, "gone": "\(n.gone)/\(n.all)", "zoom": n.zoom, "memoryMB": n.memory, "fixed": n.fixed] as [String: Any]
                }]
    }

    /// 自動測試：從頭算
    static func forget() { notes = [] }

    private static func keep(_ n: Note) {
        notes = Array((notes + [n]).suffix(60))
        do { try JSONEncoder().encode(notes).write(to: file, options: .atomic) } catch { print("筆跡沒畫出來的紀錄存不進去：\(error)") }
    }

    private weak var host: NotebookView?
    private var last = CACurrentMediaTime()
    private var recent: [String] = []
    private var job: Task<Void, Never>?
    private var stuck: [UUID: Int] = [:]                         // 換了畫布還是說沒有的頁（多半是看錯）：筆跡沒動過就不再換
    private var stage = 0                                        // 0：還沒看、1：看過一次、2：都看完了

    init(_ host: NotebookView) { self.host = host }
    deinit { job?.cancel() }

    /// 動過了：停手之後再看
    func touched(_ what: String) {
        last = CACurrentMediaTime()
        stage = 0
        if recent.last != what { recent = Array((recent + [what]).suffix(4)) }
        guard job == nil else { return }
        job = Task { [weak self] in
            while !Task.isCancelled {
                guard let stage = self?.stage, stage < 2, let last = self?.last else { break }
                let wait = stage > 0 ? 6.0 : self?.recent.last == "縮放" ? 0.5 : 1.2
                let left = wait - (CACurrentMediaTime() - last)
                if left > 0 { try? await Task.sleep(for: .seconds(max(left, 0.05))); continue }    // 這段時間不抓著筆記本
                self?.stage += 1
                await self?.check(idle: wait)
            }
            self?.job = nil
        }
    }

    private func check(idle: Double) async {
        guard !Self.paused, let host, UIApplication.shared.applicationState == .active else { return }
        let start = last
        for pv in host.inkWatchPages() {
            let r = await host.inkUndrawn(pv) { [weak self, weak host] in self?.last == start && host?.inkWatchCalm == true && !pv.isInking }
            Self.checks += 1
            guard r.isGone, stuck[pv.page.id] != pv.inkMoves else { continue }
            var n = Note(what: recent.joined(separator: " → "), idle: idle, gone: r.gone, all: r.all, zoom: Double(host.zoom), memory: Int(PerfLog.footprintMB()))
            n.fixed = await heal(pv)
            stuck[pv.page.id] = n.fixed == "換了畫布還是沒有" ? pv.inkMoves : nil
            Self.keep(n)
            print("筆跡沒畫出來：\(n.what)，停 \(idle) 秒，\(n.gone)/\(n.all)，\(n.fixed)")
        }
    }

    /// 清殘影的新畫布還沒畫好，先不換
    static func lateSpare(_ r: Look, swapped: Bool) {
        var n = Note(what: "準備清殘影的畫布", idle: 3.7, gone: r.gone, all: r.all, memory: Int(PerfLog.footprintMB()))
        n.fixed = swapped ? "多等一下就畫好了" : "一直沒畫好，不換"
        keep(n)
        print("清殘影的新畫布沒畫好：\(r.gone)/\(r.all)，\(n.fixed)")
    }

    /// 先動一下，不行再換一張畫布
    private func heal(_ pv: NotePageView) async -> String {
        guard let host else { return "關掉了" }
        let start = last
        pv.nudgeCanvas()
        try? await Task.sleep(for: .milliseconds(350))
        guard last == start, pv.window != nil else { return "又動了" }
        if await !host.inkUndrawn(pv).isGone { return "動一下就好" }
        guard await pv.renewCanvas() else { return "又動了，沒有換" }
        try? await Task.sleep(for: .milliseconds(300))
        return await host.inkUndrawn(pv).isGone ? "換了畫布還是沒有" : "換畫布就好"
    }
}

extension NotebookView {
    /// 現在看得到、可以檢查的頁
    func inkWatchPages() -> [NotePageView] {
        guard !isBoard, window != nil, inkWatchCalm else { return [] }
        return pageViews.values.filter { pv in
            pv.window != nil && !pv.canvas.isHidden && !pv.isInking && pv.convert(pv.bounds, to: outer).intersects(outer.bounds)
        }
    }

    /// 看得到的筆跡有沒有畫出來：挑幾小塊有筆跡的地方拍下來看（只拍畫布那一層，圖片、方塊、紙膠帶蓋住不影響）。
    /// 整個畫面一次拍會停很久（模擬器 60～90 毫秒），所以一次只拍一塊、中間讓畫面先動；carry 回 false 就不看了
    func inkUndrawn(_ pv: NotePageView, on other: PKCanvasView? = nil, carry: () -> Bool = { true }) async -> InkWatch.Look {
        let canvas = other ?? pv.canvas
        var out = InkWatch.Look()
        let seen = pv.convert(outer.bounds, from: outer).intersection(pv.bounds)
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        guard !seen.isNull, seen.width > 20, seen.height > 20, s > 0 else { return out }
        var spots: [CGPoint] = []
        let inner = seen.insetBy(dx: 6, dy: 6)
        let strokes = canvas.drawing.strokes
        let parts: [CGFloat] = strokes.count > 1500 ? [0.5] : [0.2, 0.5, 0.8]
        for stroke in strokes where stroke.mask == nil && stroke.path.count > 1 {
            let box = stroke.renderBounds
            guard inner.intersects(CGRect(x: box.minX * s, y: box.minY * s, width: box.width * s, height: box.height * s)) else { continue }
            for part in parts {
                let p = stroke.path.interpolatedPoint(at: CGFloat(stroke.path.count - 1) * part)
                guard p.opacity > 0.3 else { continue }
                let at = p.location.applying(stroke.transform)
                let q = CGPoint(x: at.x * s, y: at.y * s)
                if inner.contains(q) { spots.append(q) }
            }
        }
        // 從最邊邊的那一點開始，每次挑離看過的最遠的：漏一格的時候，四個邊一定先看到
        let side: CGFloat = 120
        var blocks: [CGRect] = []
        let mid = CGPoint(x: inner.midX, y: inner.midY)
        var far = spots.map { hypot($0.x - mid.x, $0.y - mid.y) }
        while blocks.count < 6, let k = far.indices.max(by: { far[$0] < far[$1] }), far[k] > (blocks.isEmpty ? -1 : side * 0.45) {
            let q = spots[k]
            blocks.append(CGRect(x: (q.x - side / 2).rounded(), y: (q.y - side / 2).rounded(), width: side, height: side))
            for i in far.indices {
                let d = hypot(spots[i].x - q.x, spots[i].y - q.y)
                far[i] = blocks.count == 1 ? d : min(far[i], d)
            }
        }
        for (k, b) in blocks.enumerated() {
            if k > 0 { try? await Task.sleep(for: .milliseconds(40)) }
            guard carry(), canvas.window != nil, !Task.isCancelled else { return InkWatch.Look() }
            let t = CACurrentMediaTime()
            let mine = spots.filter { b.insetBy(dx: 4, dy: 4).contains($0) }
            let missing = inkMissing(mine, in: b, on: canvas)
            InkWatch.worstMs = max(InkWatch.worstMs, (CACurrentMediaTime() - t) * 1000)
            out.all += mine.count
            out.gone += missing
            if missing >= 2, missing == mine.count || (missing >= 6 && missing * 3 >= mine.count) {
                out.bad += 1
                return out                                         // 找到一塊就夠了
            }
        }
        return out
    }

    /// 拍畫布的一小塊，看這幾個位置有幾個是空的
    private func inkMissing(_ spots: [CGPoint], in b: CGRect, on canvas: PKCanvasView) -> Int {
        let least = UInt8(max(8 * canvas.alpha, 1))                          // 底下準備的那張幾乎透明
        let w = Int(b.width), h = Int(b.height)
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = false
        f.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: b.size, format: f).image { _ in
            canvas.drawHierarchy(in: CGRect(x: -b.minX, y: -b.minY, width: canvas.bounds.width, height: canvas.bounds.height), afterScreenUpdates: false)
        }
        guard let cg = image.cgImage else { return 0 }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return spots.filter { q in
            let x0 = Int(q.x - b.minX), y0 = Int(q.y - b.minY)
            for y in max(y0 - 3, 0) ... min(y0 + 3, h - 1) {
                for x in max(x0 - 3, 0) ... min(x0 + 3, w - 1) where px[(y * w + x) * 4 + 3] > least { return false }
            }
            return true
        }.count
    }
}
