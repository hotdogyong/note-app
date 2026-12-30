import UIKit

/// 卡頓紀錄（v12.17.48，使用者：縮放、移動、回首頁都很卡，模擬器沒有顯示卡量不出來）：
/// 畫面每一格檢查一次，主執行緒停超過 50 毫秒就記下來：什麼時候、停多久、那時在做什麼（activity）、
/// 那段時間裡量過的工作（measure／note）。Mac 上的 Claude 用 GET /perf 讀（noteapp.py perf）。
/// 只記在記憶體裡（最近 300 筆），不存檔。
/// v12.17.85：碰螢幕、捲動、縮放之後 3 秒內才每一格都看，平常停著（以前一直開著，光是停在畫面上每秒也把處理器叫醒 60 次）；
/// 停著的時候主執行緒忙超過 50 毫秒，由每一輪的觀察記下來
@MainActor
enum PerfLog {
    struct Work {
        let at: CFTimeInterval
        let name: String
        let ms: Double
        let detail: String?
    }
    struct Hitch {
        let at: Date
        let ms: Double
        let activity: String
        let busyMs: Double
        let works: [Work]
    }

    private static var works: [Work] = []
    private static var hitches: [Hitch] = []
    private static var totals: [String: (count: Int, ms: Double, max: Double)] = [:]
    private static var link: CADisplayLink?
    private static var last: CFTimeInterval = 0
    private static var frames = 0
    private static var since = Date()
    /// 現在在做什麼（白板縮放、白板捲動、首頁…）：卡的時候一起記
    static var activity = "" { didSet { wake() } }
    /// 在方塊裡滑之前在做什麼（滑完換回來）
    static var before = ""
    // 每一種動作有幾格、超過 20／33 毫秒的幾格（v12.17.76：沒到 50 毫秒、但看得出不順的也要知道）
    private static var paces: [String: (frames: Int, over20: Int, over33: Int, busy: Double)] = [:]
    // 主執行緒真的在忙多久：卡住但不忙＝不是我們的程式（顯示卡、系統）
    private static var busySince: CFTimeInterval = 0
    private static var busy = 0.0
    private static var commitAt: CFTimeInterval = 0

    /// 主執行緒每一輪：從醒來到睡著＝在忙；睡著前系統把畫面送出去（Core Animation 的排在 2000000）
    private static func watchLoop() {
        func add(_ when: CFRunLoopActivity, _ order: CFIndex, _ body: @escaping () -> Void) {
            let o = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, when.rawValue, true, order) { _, _ in body() }
            CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
        }
        add(.afterWaiting, -3_000_000) { busySince = CACurrentMediaTime() }
        add(.beforeWaiting, 1_999_000) { commitAt = CACurrentMediaTime() }
        add(.beforeWaiting, 3_000_000) {
            let now = CACurrentMediaTime()
            if commitAt > 0, now - commitAt > 0.004 { record("送出畫面", ms: (now - commitAt) * 1000, detail: nil) }
            commitAt = 0
            if busySince > 0 {
                let one = now - busySince
                busy += one
                if one > 0.05, link?.isPaused == true { sleepy(one, now) }
            }
            busySince = 0
        }
    }

    // MARK: 有在動才看（v12.17.85）

    /// 自動測試照舊一直看（很多場景在程式裡捲動、縮放，沒有真的碰螢幕）；量花多少力氣的場景要跟平常一樣
    private static let always = SelfTest.scene != nil && SelfTest.scene != "petpower"
    private static var until: CFTimeInterval = 0
    /// 每一種動作跑了幾格（PowerLog 每分鐘拿走一次）
    private static var tally: [String: Int] = [:]

    /// 碰了螢幕、換了一件事做：接下來 3 秒每一格都看（捲動時每一格都會叫到，不要在這裡做別的事）
    static func wake() {
        until = CACurrentMediaTime() + 3
        guard let link = link, link.isPaused else { return }
        last = 0
        busy = 0
        link.isPaused = false
    }

    /// 停著的時候卡了一下
    private static func sleepy(_ seconds: Double, _ now: CFTimeInterval) {
        guard UIApplication.shared.applicationState == .active else { return }
        let inside = works.filter { $0.at >= now - seconds - 0.002 }
        hitches.append(Hitch(at: Date(), ms: seconds * 1000, activity: activity + "（沒在動）", busyMs: seconds * 1000, works: inside))
        if hitches.count > 300 { hitches.removeFirst(hitches.count - 300) }
    }

    static func takeTally() -> [String: Int] {
        defer { tally = [:] }
        return tally
    }

    static func start() {
        guard link == nil else { return }
        since = Date()
        let target = Tick()
        let l = CADisplayLink(target: target, selector: #selector(Tick.tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
        ticker = target
        watchLoop()
    }
    /// 最近拖進來的 HTML（型別、讀到多少、錯誤）：拖不進來時 Mac 上的 Claude 用 /perf 看原因（v12.17.67）
    static var drops: [String] = []
    private static var ticker: Tick?

    private final class Tick: NSObject {
        @objc func tick(_ l: CADisplayLink) {
            let now = l.timestamp
            MainActor.assumeIsolated { PerfLog.frame(now) }
        }
    }

    private static func frame(_ now: CFTimeInterval) {
        let last = Self.last
        Self.last = now
        let clock = CACurrentMediaTime()
        if !always, clock > until { link?.isPaused = true }     // 3 秒沒動了：這一格看完就休息
        let worked = (busy + (busySince > 0 ? clock - busySince : 0)) * 1000
        busy = 0
        if busySince > 0 { busySince = clock }
        guard last > 0 else { return }
        frames += 1
        tally[activity, default: 0] += 1
        let gap = (now - last) * 1000
        if gap < 1000 {
            var p = paces[activity] ?? (0, 0, 0, 0)
            p.frames += 1
            if gap > 20 { p.over20 += 1 }
            if gap > 33 { p.over33 += 1 }
            p.busy = max(p.busy, worked)
            paces[activity] = p
        }
        guard gap > 50 else { return }
        // App 剛回前景、剛解鎖的那一格不算
        guard UIApplication.shared.applicationState == .active else { return }
        let inside = works.filter { $0.at >= last - 0.002 && $0.at <= now + 0.002 }
        hitches.append(Hitch(at: Date(), ms: gap, activity: activity, busyMs: worked, works: inside))
        if hitches.count > 300 { hitches.removeFirst(hitches.count - 300) }
    }

    /// 量一段主執行緒的工作（超過 2 毫秒才記）
    @discardableResult
    static func measure<T>(_ name: String, detail: String? = nil, _ body: () -> T) -> T {
        let t0 = CACurrentMediaTime()
        let result = body()
        let ms = (CACurrentMediaTime() - t0) * 1000
        if ms > 2 { record(name, ms: ms, detail: detail) }
        return result
    }

    /// 已經量好的時間（例如背景做完、回主執行緒貼上的那一段）
    static func note(_ name: String, ms: Double, detail: String? = nil) {
        record(name, ms: ms, detail: detail)
    }

    private static func record(_ name: String, ms: Double, detail: String?) {
        works.append(Work(at: CACurrentMediaTime(), name: name, ms: ms, detail: detail))
        if works.count > 2000 { works.removeFirst(works.count - 2000) }
        var t = totals[name] ?? (0, 0, 0)
        t.count += 1
        t.ms += ms
        t.max = max(t.max, ms)
        totals[name] = t
    }

    static func report(clear: Bool) -> [String: Any] {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss.SSS"
        let seconds = Date().timeIntervalSince(since)
        var out: [String: Any] = [
            "seconds": Int(seconds),
            "frames": frames,
            "hitchCount": hitches.count,
            "hitchMs": Int(hitches.reduce(0) { $0 + $1.ms }),
            "memoryMB": Int(footprintMB()),
            "hitches": hitches.suffix(120).map { h -> [String: Any] in
                [
                    "at": fmt.string(from: h.at),
                    "ms": Int(h.ms),
                    "activity": h.activity,
                    "busyMs": Int(h.busyMs),
                    "works": h.works.map { w -> String in
                        "\(w.name) \(Int(w.ms)) ms" + (w.detail.map { "（\($0)）" } ?? "")
                    }
                ]
            },
            "works": totals.sorted { $0.value.ms > $1.value.ms }.prefix(40).map { (name, t) -> [String: Any] in
                ["name": name, "count": t.count, "totalMs": Int(t.ms), "maxMs": Int(t.max)]
            }
        ]
        out["paces"] = paces.sorted { $0.value.frames > $1.value.frames }.map { (name, p) -> [String: Any] in
            ["activity": name, "frames": p.frames, "over20ms": p.over20, "over33ms": p.over33, "maxBusyMs": Int(p.busy)]
        }
        if !drops.isEmpty { out["drops"] = drops }
        if !VoiceLog.items.isEmpty { out["voice"] = VoiceLog.items }       // 最近聽寫的（v12.17.70）
        out["note"] = "hitches：主執行緒停超過 50 ms 的那幾格；works：那一格裡量到的工作。沒有 works 的卡頓＝沒量到的地方（PencilKit、系統排版、圖片上傳顯示卡…）；busyMs：那一格主執行緒真的在忙多久，比 ms 小很多＝不是 App 的程式在忙。v12.17.85 起碰螢幕後 3 秒內才每一格都看，frames 是有在動的格數；activity 後面寫（沒在動）的是停著的時候主執行緒忙了那麼久。paces：每一種動作的格數、超過 20／33 ms 的格數"
        if clear {
            works = []
            hitches = []
            totals = [:]
            paces = [:]
            frames = 0
            since = Date()
        }
        return out
    }

    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
}

/// 背景傳圖用（UIImage 本身不能直接跨過 Swift 6 的檢查）
struct ImageBoxSendable: @unchecked Sendable { let image: UIImage }
