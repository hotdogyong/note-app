import CryptoKit
import Foundation
import Network
import SwiftUI
import UIKit

// VoiceModels.swift（v12.17.70）：新語音引擎的模型檔——下載（背景、斷掉可以接著下載）、檢查、選哪一個、刪掉。
// 檔案放在 App 內部的 Application Support／語音模型（不在「我的 iPad／筆記軟體」裡，備份的 zip 不會包進去、也不進系統備份）。
// 模型：Qwen3-ASR（阿里巴巴，Apache 2.0）的台灣國語微調版，Maxkuo 做的，CC BY-SA 4.0。
// 網址釘在固定的版本，下載完要核對 SHA-256，對不上就不用。

struct VoiceModelSpec: Identifiable, Sendable, Equatable {
    let id: String
    let title: String
    let note: String
    let file: String
    let url: String
    let bytes: Int64
    let sha256: String

    var sizeText: String { String(format: "%.1f GB", Double(bytes) / 1_000_000_000) }
}

@MainActor
final class VoiceModels: ObservableObject {
    static let shared = VoiceModels()

    nonisolated static let large = VoiceModelSpec(
        id: "large", title: "大的（建議）", note: "最準；吵一點、離麥克風遠一點也聽得懂，英文術語、數學式比較不會錯",
        file: "Qwen3-ASR-1.7B-zh-TW-Q5_K_M.gguf",
        url: "https://huggingface.co/Maxkuo/Qwen3-ASR-1.7B-zh-TW-GGUF/resolve/f8c9aef94329e30f6c408a6d5c9255d83367a406/Qwen3-ASR-1.7B-zh-TW-Q5_K_M.gguf",
        bytes: 1_517_300_000, sha256: "9dc8ca41e160b56848a882f3e3a3a6f8f3dbd2e5760936685d3e2829864ad126")
    nonisolated static let small = VoiceModelSpec(
        id: "small", title: "小的", note: "省空間、快一倍；安靜的地方差不多準，吵的時候錯比較多",
        file: "Qwen3-ASR-0.6B-zh-TW-Q6_K.gguf",
        url: "https://huggingface.co/Maxkuo/Qwen3-ASR-0.6B-zh-TW-GGUF/resolve/a520190e2edf9d0065cfaed69318842addf9d5c6/Qwen3-ASR-0.6B-zh-TW-Q6_K.gguf",
        bytes: 690_400_000, sha256: "48852bdfaaccf55ef20de9d48dd602b861f5550670bcbd99bc2903257c133ba1")
    nonisolated static let all = [large, small]

    enum Phase: Equatable {
        case none
        case downloading(Double)
        case checking
        case ready
    }

    @Published private(set) var phase: [String: Phase] = [:]
    @Published private(set) var problem: [String: String] = [:]          // 沒下載成功的原因
    @Published var chosen: String { didSet { UserDefaults.standard.set(chosen, forKey: "voiceModelChoice") } }

    nonisolated static let sessionID = "com.yuan.noteapp.voice-model"
    private static let busyKey = "asrDownloading"                         // 正在下載的（App 重開後接回來）
    private lazy var downloader = VoiceModelDownloader()

    private init() {
        chosen = UserDefaults.standard.string(forKey: "voiceModelChoice") ?? "large"
        for s in Self.all { phase[s.id] = Self.exists(s) ? .ready : Phase.none }
        // 上次下載完、核對到一半 App 就被關掉：接著核對（不然 1.5 GB 白白占著空間，還要重新下載）
        for s in Self.all where phase[s.id] == Phase.none && FileManager.default.fileExists(atPath: Self.part(s).path) { arrived(s.id, Self.part(s)) }
        let busy = UserDefaults.standard.stringArray(forKey: Self.busyKey) ?? []
        if !busy.isEmpty {
            for id in busy where phase[id] == Phase.none { phase[id] = .downloading(0) }
            downloader.reconnect()
        }
    }

    /// App 打開時：上次還沒下載完的要早點接回來，才收得到結果
    static func wakeIfBusy() {
        if !(UserDefaults.standard.stringArray(forKey: busyKey) ?? []).isEmpty { _ = shared }
    }

    /// 自動測試的截圖：一個下載到一半、一個用著
    func fakeForScreenshot() {
        phase = ["large": .downloading(0.43), "small": .ready]
        problem = [:]
    }

    // MARK: 檔案

    nonisolated static func spec(_ id: String) -> VoiceModelSpec? { all.first { $0.id == id } }

    nonisolated static var dir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var d = base.appendingPathComponent("語音模型", isDirectory: true)
        if !FileManager.default.fileExists(atPath: d.path) {
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            var v = URLResourceValues()
            v.isExcludedFromBackup = true
            try? d.setResourceValues(v)
        }
        return d
    }

    nonisolated static func location(_ s: VoiceModelSpec) -> URL { dir.appendingPathComponent(s.file) }

    /// 下載完、還沒核對的
    nonisolated static func part(_ s: VoiceModelSpec) -> URL { location(s).appendingPathExtension("part") }

    private static func exists(_ s: VoiceModelSpec) -> Bool { FileManager.default.fileExists(atPath: location(s).path) }

    /// 現在用哪一個：選的那個；它沒下載就用有的
    var usable: VoiceModelSpec? {
        let ready = Self.all.filter { phase[$0.id] == .ready }
        return ready.first { $0.id == chosen } ?? ready.first
    }

    var downloading: Bool { phase.values.contains { if case .downloading = $0 { return true } else { return $0 == .checking } } }

    // MARK: 下載

    /// 用手機分享的網路時先問（檔案很大）
    func download(_ s: VoiceModelSpec) {
        guard phase[s.id] == Phase.none else { return }
        let need = s.bytes + 600_000_000                                  // 留一點給筆記存檔
        if let free = Store.freeSpace(), free < need {
            problem[s.id] = "iPad 空間不夠：要 \(s.sizeText)，還要留 0.6 GB 給筆記存檔，現在只剩 \(Self.gb(free))"
            return
        }
        problem[s.id] = nil
        phase[s.id] = .downloading(0)
        Task {
            if await Self.expensiveNetwork(), await !Self.agreeExpensive(s) { phase[s.id] = Phase.none; return }
            setBusy(s.id, true)
            downloader.start(s)
        }
    }

    func cancel(_ s: VoiceModelSpec) {
        downloader.cancel(s.id)
        setBusy(s.id, false)
        phase[s.id] = Phase.none
    }

    func delete(_ s: VoiceModelSpec) {
        VoiceEngine.shared.release()
        try? FileManager.default.removeItem(at: Self.location(s))
        phase[s.id] = Phase.none
    }

    private func setBusy(_ id: String, _ on: Bool) {
        var list = Set(UserDefaults.standard.stringArray(forKey: Self.busyKey) ?? [])
        if on { list.insert(id) } else { list.remove(id) }
        UserDefaults.standard.set(Array(list), forKey: Self.busyKey)
    }

    fileprivate func progress(_ id: String, _ p: Double) {
        if case .downloading = phase[id] { phase[id] = .downloading(p) }
    }

    fileprivate func failed(_ id: String, _ why: String) {
        guard phase[id] != Phase.none else { return }                    // 使用者自己按取消的
        setBusy(id, false)
        phase[id] = Phase.none
        problem[id] = why
        Self.tell("語音模型：" + why)
    }

    /// 下載好了、失敗了：開著的筆記本跳一行提示
    static let news = Notification.Name("VoiceModelNews")
    private static func tell(_ text: String) { NotificationCenter.default.post(name: news, object: text) }

    /// 下載完：核對內容（1.5 GB 大約要幾秒），對了才放進去
    fileprivate func arrived(_ id: String, _ part: URL) {
        guard let s = Self.all.first(where: { $0.id == id }) else { return }
        problem[id] = nil
        phase[id] = .checking
        Task {
            let ok = await Task.detached(priority: .userInitiated) { Self.sha256(part) == s.sha256 }.value
            setBusy(id, false)
            do {
                guard ok else { throw DriveError("下載到的檔案不完整，再按一次重新下載") }
                let to = Self.location(s)
                try? FileManager.default.removeItem(at: to)
                try FileManager.default.moveItem(at: part, to: to)
                phase[id] = .ready
                chosen = id                                               // 剛下載的就是要用的
                VoiceGuard.reset()
                Self.tell("語音模型下載好了，按麥克風就會用新的")
                PetCenter.shared.cheer("語音模型下載好了")
                warmUp(s)
            } catch {
                try? FileManager.default.removeItem(at: part)
                phase[id] = Phase.none
                let why = (error as? DriveError)?.message ?? error.localizedDescription
                problem[id] = why
                Self.tell("語音模型：" + why)
            }
        }
    }

    /// 下載完先載入一次：第一次要現場編譯顯示卡的程式（十幾秒，之後系統會記住），先做掉，第一次按麥克風才不用等
    private func warmUp(_ s: VoiceModelSpec) {
        guard let mode = VoiceGuard.mode, UIApplication.shared.applicationState == .active, !VoiceInput.shared.running else { return }
        Task {
            VoiceEngine.shared.resume()
            VoiceGuard.begin(mode)
            let t0 = Date()
            let backend = try? await VoiceEngine.shared.load(Self.location(s).path, cpu: mode == .cpu)
            VoiceGuard.ended()
            VoiceLog.note("下載完先載入一次：\(backend ?? "失敗")，\(String(format: "%.1f", Date().timeIntervalSince(t0))) 秒")
            if !VoiceInput.shared.running { VoiceEngine.shared.release(after: 120) }
        }
    }

    nonisolated static func sha256(_ url: URL) -> String {
        guard let f = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? f.close() }
        var h = SHA256()
        while autoreleasepool(invoking: {
            guard let d = try? f.read(upToCount: 4 << 20), !d.isEmpty else { return false }
            h.update(data: d)
            return true
        }) {}
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func gb(_ n: Int64) -> String { String(format: "%.1f GB", Double(n) / 1_000_000_000) }

    // MARK: 網路

    /// 行動網路、手機分享的網路（要錢或有流量限制）
    private nonisolated static func expensiveNetwork() async -> Bool {
        let monitor = NWPathMonitor()
        defer { monitor.cancel() }
        return await withCheckedContinuation { c in
            let once = OnceFlag()
            monitor.pathUpdateHandler = { path in
                if once.take() { c.resume(returning: path.isExpensive || path.isConstrained) }
            }
            monitor.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if once.take() { c.resume(returning: false) } }
        }
    }

    private static func agreeExpensive(_ s: VoiceModelSpec) async -> Bool {
        await withCheckedContinuation { c in
            let alert = UIAlertController(title: "現在是手機分享的網路", message: "語音模型有 \(s.sizeText)，會用掉手機的流量。等連上 Wi-Fi 再下載比較好。",
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "之後再下載", style: .cancel) { _ in c.resume(returning: false) })
            alert.addAction(UIAlertAction(title: "還是要下載", style: .default) { _ in c.resume(returning: true) })
            Presenter.present(alert)
        }
    }

    // MARK: 第一次按麥克風：問要不要下載

    private static let askedKey = "asrAsked"

    /// 還沒有新模型：問一次。選「先用舊的」就不再問（設定裡隨時可以下載）。
    /// 有跳出來問就回 true，等使用者選了才叫 then（true＝先用舊的、false＝去下載了）
    func askIfNeeded(_ then: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard usable == nil, !downloading, !UserDefaults.standard.bool(forKey: Self.askedKey) else { return false }
        let free = Store.freeSpace().map { "\n這台 iPad 還有 \(Self.gb($0)) 可以用。" } ?? ""
        let alert = UIAlertController(
            title: "換成新的語音輸入？",
            message: "新的模型聽國語夾英文術語準很多，整個在 iPad 上跑，不用網路、不會上傳。要先下載一次，下載時可以繼續寫筆記。\(free)",
            preferredStyle: .alert)
        for s in Self.all {
            alert.addAction(UIAlertAction(title: "下載\(s.title)　\(s.sizeText)", style: .default) { [weak self] _ in
                self?.download(s)
                then(false)
            })
        }
        alert.addAction(UIAlertAction(title: "先用舊的", style: .cancel) { _ in
            UserDefaults.standard.set(true, forKey: Self.askedKey)
            then(true)
        })
        Presenter.present(alert)
        return true
    }
}

/// 只回一次
private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func take() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if used { return false }
        used = true
        return true
    }
}

/// 背景下載（離開 App 也會繼續）；系統會在別的執行緒叫，自己保護狀態
private final class VoiceModelDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var shown: [String: Date] = [:]
    private var again = Set<String>()                          // 網站不給、已經自動從頭來過一次的
    private var session: URLSession!

    override init() {
        super.init()
        let config = URLSessionConfiguration.background(withIdentifier: VoiceModels.sessionID)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    private func resumeFile(_ id: String) -> URL { VoiceModels.dir.appendingPathComponent(id + ".接著下載") }

    func start(_ s: VoiceModelSpec, retry: Bool = false) {
        guard let url = URL(string: s.url) else { return }
        if !retry { lock.lock(); again.remove(s.id); lock.unlock() }
        let task: URLSessionDownloadTask
        if !retry, let data = try? Data(contentsOf: resumeFile(s.id)) {             // 上次斷掉的地方接著下載
            try? FileManager.default.removeItem(at: resumeFile(s.id))
            task = session.downloadTask(withResumeData: data)
        } else {
            task = session.downloadTask(with: url)
        }
        task.taskDescription = s.id
        lock.lock(); tasks[s.id] = task; lock.unlock()
        task.resume()
    }

    func cancel(_ id: String) {
        lock.lock(); let t = tasks.removeValue(forKey: id); lock.unlock()
        let file = resumeFile(id)
        t?.cancel { data in if let d = data { try? d.write(to: file) } }
    }

    private func idle(_ id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return tasks[id] == nil
    }

    /// App 重開：接回還在下載的
    func reconnect() {
        session.getAllTasks { all in
            var alive = Set<String>()
            self.lock.lock()
            for t in all { if let id = t.taskDescription, let d = t as? URLSessionDownloadTask { self.tasks[id] = d; alive.insert(id) } }
            self.lock.unlock()
            let running = alive
            Task { @MainActor in
                // App 沒開的時候就下載好的，系統晚一點才會交過來：等一下再決定是不是真的斷了
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                for s in VoiceModels.all where !running.contains(s.id) && self.idle(s.id) {
                    if case .downloading = VoiceModels.shared.phase[s.id] { VoiceModels.shared.failed(s.id, "下載中斷了，再按一次會接著下載") }
                }
            }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = downloadTask.taskDescription, let s = VoiceModels.spec(id) else { return }
        lock.lock()
        let due = Date().timeIntervalSince(shown[id] ?? .distantPast) > 0.3
        if due { shown[id] = Date() }
        lock.unlock()
        guard due else { return }
        let p = Double(totalBytesWritten) / Double(max(totalBytesExpectedToWrite, s.bytes))
        Task { @MainActor in VoiceModels.shared.progress(id, min(p, 1)) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = downloadTask.taskDescription, let s = VoiceModels.spec(id) else { return }
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 || code == 206 else {
            // 接著下載用的是上次的網址，過一小時就失效（403）：自動從頭下載一次
            lock.lock()
            let first = (400 ..< 500).contains(code) && again.insert(id).inserted
            lock.unlock()
            if first { start(s, retry: true); return }
            Task { @MainActor in VoiceModels.shared.failed(id, "下載不了（網站回 \(code)），等一下再試") }
            return
        }
        // 這個函式一結束系統就會刪掉暫存檔，要馬上搬走
        let part = VoiceModels.part(s)
        try? FileManager.default.removeItem(at: part)
        do {
            try FileManager.default.moveItem(at: location, to: part)
            Task { @MainActor in VoiceModels.shared.arrived(id, part) }
        } catch {
            let why = error.localizedDescription
            Task { @MainActor in VoiceModels.shared.failed(id, "存不進去：\(why)") }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let id = task.taskDescription else { return }
        lock.lock()
        if tasks[id] === task { tasks[id] = nil }              // 已經換成重新下載的那個就不要動
        lock.unlock()
        guard let e = error as NSError? else { return }
        if let data = e.userInfo[NSURLSessionDownloadTaskResumeData] as? Data { try? data.write(to: resumeFile(id)) }
        if e.code == NSURLErrorCancelled { return }
        let why = e.localizedDescription
        Task { @MainActor in VoiceModels.shared.failed(id, "下載中斷（\(why)），再按一次會接著下載") }
    }
}

// MARK: - 保險：載入時閃退過就換保守的方式

/// 載入模型、第一次用顯示卡的時候，如果整個 App 被系統關掉（記憶體不夠、顯示卡出錯），下次改用處理器跑（比較慢）；
/// 再不行就停用，回到舊的語音辨識。設定裡可以按「再試一次」
@MainActor
enum VoiceGuard {
    enum Mode: String { case gpu, cpu }
    private static let tryingKey = "asrTrying", crashKey = "asrCrashes"
    private static var checked = false

    /// 上次開始載入之後就沒有下文＝被關掉了
    private static func check() {
        guard !checked else { return }
        checked = true
        let d = UserDefaults.standard
        guard let mode = d.string(forKey: tryingKey) else { return }
        var n = d.dictionary(forKey: crashKey) as? [String: Int] ?? [:]
        n[mode, default: 0] += 1
        d.set(n, forKey: crashKey)
        d.removeObject(forKey: tryingKey)
    }

    static var mode: Mode? {
        #if targetEnvironment(simulator)
        return .cpu                                         // 模擬器沒有顯示卡
        #else
        check()
        let n = UserDefaults.standard.dictionary(forKey: crashKey) as? [String: Int] ?? [:]
        if (n["gpu"] ?? 0) < 2 { return .gpu }
        return (n["cpu"] ?? 0) < 2 ? .cpu : nil
        #endif
    }

    static func begin(_ m: Mode) {
        UserDefaults.standard.set(m.rawValue, forKey: tryingKey)
        UserDefaults.standard.synchronize()                 // 馬上會用很多記憶體，先確定記下來了
    }

    static func ended() { UserDefaults.standard.removeObject(forKey: tryingKey) }

    static func reset() {
        UserDefaults.standard.removeObject(forKey: tryingKey)
        UserDefaults.standard.removeObject(forKey: crashKey)
    }
}

// MARK: - 設定畫面

/// 設定 → 語音輸入
struct VoiceModelSection: View {
    @ObservedObject private var models = VoiceModels.shared
    @State private var mode = VoiceGuard.mode

    var body: some View {
        Section {
            ForEach(VoiceModels.all) { VoiceModelRow(spec: $0, models: models) }
            if mode != .gpu {
                HStack {
                    Text(mode == nil ? "載入模型時 App 被系統關掉好幾次，先停用，改用舊的辨識" : "載入模型時 App 被系統關掉過，改用比較慢的方式跑")
                        .font(.footnote).foregroundStyle(.orange)
                    Spacer()
                    Button("再試一次") { VoiceGuard.reset(); mode = VoiceGuard.mode }.buttonStyle(.bordered)
                }
            }
        } header: {
            Text("語音輸入的模型")
        } footer: {
            Text("下載一個就好，之後不用網路，聲音只在這台 iPad 上處理、不存檔。沒下載的話用 iPad 內建的辨識（比較不準）。\n模型：Qwen3-ASR 台灣國語微調版，Maxkuo，CC BY-SA 4.0；斷句：Silero VAD，MIT；執行：transcribe.cpp，MIT；簡轉繁：OpenCC，Apache 2.0。")
        }
    }
}

private struct VoiceModelRow: View {
    let spec: VoiceModelSpec
    @ObservedObject var models: VoiceModels
    @State private var askDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(spec.title)　\(spec.sizeText)").font(.body.weight(.medium))
                    Text(spec.note).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                control
            }
            if case .downloading(let p) = models.phase[spec.id] {
                ProgressView(value: p)
                Text("下載中 \(Int(p * 100))%　可以離開這個畫面，App 退到背景也會繼續").font(.footnote).foregroundStyle(.secondary)
            }
            if let why = models.problem[spec.id] {
                Text(why).font(.footnote).foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 2)
        .confirmationDialog("刪掉這個語音模型？", isPresented: $askDelete, titleVisibility: .visible) {
            Button("刪掉（空出 \(spec.sizeText)）", role: .destructive) { models.delete(spec) }
        } message: {
            Text("之後要用再重新下載")
        }
    }

    @ViewBuilder private var control: some View {
        switch models.phase[spec.id] ?? VoiceModels.Phase.none {
        case .none:
            Button("下載") { models.download(spec) }.buttonStyle(.borderedProminent)
        case .downloading:
            Button("取消") { models.cancel(spec) }.buttonStyle(.bordered)
        case .checking:
            HStack(spacing: 6) { ProgressView(); Text("檢查檔案").font(.footnote).foregroundStyle(.secondary) }
        case .ready:
            HStack(spacing: 10) {
                if models.usable == spec {
                    Label("使用中", systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(.green)
                } else {
                    Button("用這個") { models.chosen = spec.id }.buttonStyle(.bordered)
                }
                Button { askDelete = true } label: { Image(systemName: "trash") }.buttonStyle(.borderless).tint(.red)
            }
        }
    }
}
