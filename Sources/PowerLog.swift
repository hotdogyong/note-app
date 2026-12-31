import MetricKit
import UIKit

// PowerLog.swift（v12.17.85，使用者：開這個 App 的時候螢幕容易像過熱那樣變暗；功能不變、效能想好一倍以上）
// ・每分鐘記一筆：處理器、顯示卡用了多少、把處理器叫醒幾次、iPad 的溫度等級、螢幕亮度、電量、那一分鐘在做什麼、背景做了哪些工作。
//   放在快取資料夾（最近 900 筆，不進備份），Mac 上的 Claude 用 GET /perf 讀：分得出是太熱，還是太久沒碰、自動鎖定前的調暗。
// ・系統說太熱（它會自己把螢幕調暗，App 擋不了）：寵物說一聲；自動備份先不做、寵物站著不動。
// ・ScreenAwake：看筆記時螢幕不要自己變暗。

/// 某一刻的累計（系統自己的帳，不用另外算）；兩個相減就是那段時間用掉的
struct PowerMark {
    var at = 0.0
    /// 全部執行緒用掉的處理器時間（秒）
    var cpu = 0.0
    /// 其中主執行緒（秒）；主執行緒花在系統核心裡的（秒）
    var main = 0.0
    var core = 0.0
    /// 顯示卡（秒）、處理器用掉的電（焦耳）：系統沒給就是 0
    var gpu = 0.0
    var energy = 0.0
    /// 把睡著的處理器叫醒幾次
    var wakes = 0

    @MainActor static func now() -> PowerMark {
        var m = PowerMark()
        m.at = CACurrentMediaTime()
        m.cpu = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1e9
        m.main = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9
        m.core = MainSampler.kernel
        var info = task_power_info_v2_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_power_info_v2_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_POWER_INFO_V2), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return m }
        m.wakes = Int(truncatingIfNeeded: info.cpu_energy.task_interrupt_wakeups)
        m.gpu = Double(info.gpu_energy.task_gpu_utilisation) / 1e9
        #if arch(arm64)
        m.energy = Double(info.task_energy) / 1e9
        #endif
        return m
    }

    /// 從 old 到這一刻用掉的
    func since(_ old: PowerMark) -> PowerMark {
        PowerMark(at: at - old.at, cpu: cpu - old.cpu, main: main - old.main, core: core - old.core, gpu: gpu - old.gpu,
                  energy: energy - old.energy, wakes: wakes - old.wakes)
    }

    /// 給人看的一行（相減之後的）
    var text: String {
        let s = max(at, 0.001)
        return String(format: "%.1f 秒，處理器 %.0f ms（主執行緒 %.0f，其中系統核心 %.0f；其他 %.0f）＝%.1f%%，叫醒每秒 %.0f 次，顯示卡 %.0f ms，%.2f 焦耳",
                      at, cpu * 1000, main * 1000, core * 1000, (cpu - main) * 1000, cpu / s * 100, Double(wakes) / s, gpu * 1000, energy)
    }
}

@MainActor
enum PowerLog {
    struct Note: Codable, Sendable {
        var at = 0.0
        var sec = 0.0
        /// 一顆核心全速＝100
        var cpu = 0.0
        var main = 0.0
        /// 主執行緒花在系統核心裡的
        var core = 0.0
        var gpu = 0.0
        var wakes = 0.0
        var watt = 0.0
        /// 0 正常、1 有點熱、2 很熱（系統開始把螢幕調暗）、3 太熱
        var heat = 0
        var light = 0.0
        var battery = 0
        var plugged = false
        var saver = false
        var memory = 0
        var what = ""
        var jobs = ""
    }

    private(set) static var notes: [Note] = []
    /// 停筆幾次（一筆一筆算）
    static var strokes = 0
    private static var mark = PowerMark()
    private static var born = PowerMark()
    private static var timer: Timer?
    private static var seenHeat = 0
    private static var toldHeat = Date.distantPast
    private static var metrics: MetricCatcher?
    /// 明明沒人在碰、卻一直很忙的時候，主執行緒停在哪些函式（最近 5 段）
    private static var stacks: [String] = []
    private static var stackAt = Date.distantPast
    private static let keep = 900
    nonisolated private static let file = URL.cachesDirectory.appendingPathComponent("耗電紀錄.json")

    // MARK: 溫度

    /// 自動測試：假裝很熱
    nonisolated(unsafe) static var testHeat: Int?
    nonisolated static var heat: Int { testHeat ?? ProcessInfo.processInfo.thermalState.rawValue }
    /// 系統說很熱：不急的事先不做
    nonisolated static var hot: Bool { heat >= 2 }
    nonisolated static func heatName(_ level: Int) -> String { ["正常", "有點熱", "很熱", "太熱"][min(max(level, 0), 3)] }

    // MARK: 開始

    static func start() {
        guard timer == nil, SelfTest.scene == nil else { return }
        if let data = try? Data(contentsOf: file), let old = try? JSONDecoder().decode([Note].self, from: data) { notes = old }
        UIDevice.current.isBatteryMonitoringEnabled = true
        mark = PowerMark.now()
        born = mark
        seenHeat = heat
        let t = Timer(timeInterval: 60, repeats: true) { _ in MainActor.assumeIsolated { sample() } }
        t.tolerance = 10
        RunLoop.main.add(t, forMode: .common)
        timer = t
        let center = NotificationCenter.default
        center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { heatChanged() }
        }
        center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                sample()
                save()
            }
        }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { sample(away: true) }
        }
        let m = MetricCatcher()
        MXMetricManager.shared.add(m)
        metrics = m
    }

    /// 自動測試：量幾秒，看記下來的那一行對不對
    static func testNote(_ seconds: Double) async -> String {
        mark = PowerMark.now()
        _ = PerfLog.takeTally()
        try? await Task.sleep(for: .seconds(seconds))
        sample()
        return (report(all: false)["notes"] as? [String])?.last ?? "沒有記到"
    }

    /// 變熱、變涼
    private static func heatChanged() {
        let now = heat, before = seenHeat
        seenHeat = now
        sample()                                               // 變熱之前在做什麼，記下來
        guard now >= 2, before < 2, UIApplication.shared.applicationState == .active, Date().timeIntervalSince(toldHeat) > 3600 else { return }
        toldHeat = Date()
        PetCenter.shared.trouble("iPad 現在很熱，系統會自己把螢幕調暗，涼一點就會亮回來。邊充電邊用、太陽底下最容易這樣")
    }

    // MARK: 每分鐘一筆

    private static func sample(away: Bool = false) {
        let now = PowerMark.now(), d = now.since(mark)
        mark = now
        let frames = PerfLog.takeTally(), wrote = strokes, work = takeJobs()
        strokes = 0
        guard d.at > (away ? 0 : 4), !away || d.cpu > 0.5 else { return }
        var n = Note()
        n.at = Date().timeIntervalSince1970
        n.sec = d.at
        n.cpu = d.cpu / d.at * 100
        n.main = d.main / d.at * 100
        n.core = d.core / d.at * 100
        n.gpu = d.gpu / d.at * 100
        n.wakes = Double(d.wakes) / d.at
        n.watt = d.energy / d.at
        n.heat = heat
        let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
        n.light = Double(screen?.brightness ?? 0)
        n.battery = Int(UIDevice.current.batteryLevel * 100)
        n.plugged = UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
        n.saver = ProcessInfo.processInfo.isLowPowerModeEnabled
        n.memory = Int(PerfLog.footprintMB())
        let open = NotebookView.openViews.allObjects.first { $0.window != nil }
        var parts = [away ? "離開的時候" : open.map { $0.model.isBoard ? "白板" : "筆記本" } ?? "首頁"]
        if wrote > 0 { parts.append("寫 \(wrote) 筆") }
        parts += frames.sorted { $0.value > $1.value }.prefix(4).map { "\($0.key.isEmpty ? "其他" : $0.key) \($0.value) 格" }
        n.what = parts.joined(separator: "、")
        n.jobs = work.sorted { $0.value.cpu > $1.value.cpu }.prefix(6)
            .map { "\($0.key) \($0.value.count) 次 \(Int($0.value.cpu * 1000)) ms" }.joined(separator: "、")
        notes.append(n)
        if notes.count > keep { notes.removeFirst(notes.count - keep) }
        if notes.count % 5 == 0 { save() }
        if !away { catchBusy(n) }
    }

    /// 這一分鐘主執行緒三成以上在忙、或整個 App 用掉一顆核心，而且 15 秒沒人碰：錄兩秒，之後才知道是誰。10 分鐘最多一次
    private static func catchBusy(_ n: Note) {
        guard n.main > 30 || n.cpu > 90, Date().timeIntervalSince(StudyCenter.shared.movedAt) > 15,
              Date().timeIntervalSince(stackAt) > 600, UIApplication.shared.applicationState == .active else { return }
        stackAt = Date()
        Task {
            let t = await MainSampler.record(2, least: 0.08)
            guard t.busy > t.samples / 5 || t.otherBusy > t.otherRounds / 3 else { return }     // 剛好停了：沒有東西好看
            stacks.append("\(n.what)（處理器 \(Int(n.cpu))%、主 \(Int(n.main))%）\n" + t.text)
            if stacks.count > 5 { stacks.removeFirst() }
        }
    }

    /// 只是紀錄：存不進去就算了，不用吵使用者
    private static func save() {
        let all = notes
        Task.detached(priority: .utility) { try? JSONEncoder().encode(all).write(to: file, options: .atomic) }
    }

    // MARK: 背景做的工作

    nonisolated private static let lock = NSLock()
    nonisolated(unsafe) private static var jobs: [String: (count: Int, cpu: Double)] = [:]

    /// 量一段工作用掉的處理器時間（從頭到尾在同一個執行緒做的才準）
    nonisolated static func job<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
        let t0 = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        defer {
            let used = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) &- t0) / 1e9
            lock.lock()
            let old = jobs[name] ?? (0, 0)
            jobs[name] = (old.count + 1, old.cpu + used)
            lock.unlock()
        }
        return try body()
    }

    nonisolated static func takeJobs() -> [String: (count: Int, cpu: Double)] {
        lock.lock()
        defer { lock.unlock() }
        let all = jobs
        jobs = [:]
        return all
    }

    // MARK: 給 Mac 上的 Claude 看

    static func report(all: Bool) -> [String: Any] {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        func line(_ n: Note) -> String {
            String(format: "%@｜%.0f 秒｜處理器 %.1f%%（主 %.1f，系統核心 %.1f）｜顯示卡 %.1f%%｜%.2f W｜叫醒 %.0f/秒｜%@｜亮度 %.2f｜電 %d%%%@%@｜%d MB｜%@",
                   f.string(from: Date(timeIntervalSince1970: n.at)), n.sec, n.cpu, n.main, n.core, n.gpu, n.watt, n.wakes, heatName(n.heat), n.light,
                   n.battery, n.plugged ? " 充電中" : "", n.saver ? " 低耗電模式" : "", n.memory, n.what) + (n.jobs.isEmpty ? "" : "｜背景：" + n.jobs)
        }
        return [
            "heat": heatName(heat),
            "saver": ProcessInfo.processInfo.isLowPowerModeEnabled,
            "sinceLaunch": PowerMark.now().since(born).text,
            "backup": BackupManager.shared.tryText,
            "awake": ScreenAwake.text,
            "ink": InkRecognition.text,
            "stack": StackGauge.text,
            "busyWhenStill": stacks,
            "notes": notes.suffix(all ? keep : 90).map(line)
        ]
    }

    /// 系統每天給的帳（原文）
    static func metricFiles() -> [String] {
        MetricCatcher.files().suffix(4).compactMap { try? String(contentsOf: $0, encoding: .utf8) }
    }
}

/// 系統每天算好給 App 的一份：處理器、顯示卡各用了多久，用太兇的時候卡在哪個函式。留最近 6 份
private final class MetricCatcher: NSObject, MXMetricManagerSubscriber {
    func didReceive(_ payloads: [MXMetricPayload]) { keep(payloads.map { $0.jsonRepresentation() }, "每日") }
    func didReceive(_ payloads: [MXDiagnosticPayload]) { keep(payloads.map { $0.jsonRepresentation() }, "診斷") }

    static var folder: URL { URL.cachesDirectory.appendingPathComponent("系統的帳", isDirectory: true) }
    static func files() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func keep(_ all: [Data], _ kind: String) {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        for (i, data) in all.enumerated() { try? data.write(to: Self.folder.appendingPathComponent("\(f.string(from: Date()))-\(i)-\(kind).json")) }
        for old in Self.files().dropLast(6) { try? FileManager.default.removeItem(at: old) }
    }
}

/// 螢幕先不要自己變暗、鎖起來。好幾個地方都會要（語音、影片壓小、還原、看筆記），全部放開了才還給系統
@MainActor
enum ScreenAwake {
    private static var wanted: Set<String> = []

    static func hold(_ who: String, _ on: Bool) {
        if on { wanted.insert(who) } else { wanted.remove(who) }
        if UIApplication.shared.isIdleTimerDisabled == wanted.isEmpty { UIApplication.shared.isIdleTimerDisabled = !wanted.isEmpty }
    }

    static var text: String { wanted.isEmpty ? "沒有擋" : "擋著：" + wanted.sorted().joined(separator: "、") }

    // MARK: 看筆記

    static let readingKey = "readingAwake"
    static var reading: Bool { UserDefaults.standard.object(forKey: readingKey) as? Bool ?? true }

    /// 開著筆記本，剛剛有動過（still 秒前）：先不要變暗。放著 10 分鐘沒碰（低耗電模式 4 分鐘）就照 iPad 自己的設定
    static func read(open: Bool, still: Double) {
        let limit: Double = ProcessInfo.processInfo.isLowPowerModeEnabled ? 240 : 600
        hold("看筆記", reading && open && still < limit)
    }
}
