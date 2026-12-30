import Foundation
import UIKit
import AVFoundation
import Speech
import SwiftUI

// VoiceInput.swift（v12.16.0）：語音轉文字（使用者：白板腦力激盪時不讓想法消失、加快輸出；中文夾英文物理術語；不留錄音檔）。
// v12.17.70（使用者：效果太爛，直接換掉）：下載過新模型的話，麥克風 → VoiceFeed 斷句 → VoiceEngine 一句一句聽（VoiceEngine.swift）；
// iPad 內建的 SpeechTranscriber 只拿來顯示「邊講邊出來」的字，講完一句就換成新模型聽到的。
// 還沒下載模型、模型載入失敗的話照舊：SpeechAnalyzer／SpeechTranscriber，再不行退回 SFSpeechRecognizer。
// 聲音只在記憶體裡轉成文字，不存檔。

@MainActor
final class VoiceInput {
    static let shared = VoiceInput()

    /// 邊講邊出來的字（還會變）
    var onPartial: ((String) -> Void)?
    /// 定稿的一句；數字＝開始講這一句的時候是第幾個目標（setMark）
    var onFinal: ((String, Int) -> Void)?
    /// 狀態文字（下載模型中、哪個引擎）或錯誤
    var onStatus: ((String) -> Void)?
    var onError: ((String) -> Void)?
    /// 麥克風被打斷（來電、別的 App 用麥克風）、App 退到背景：先停下來
    var onInterrupted: (() -> Void)?

    /// 開始之前給：附近寫過的字、整本寫過的字。拿來挑「可能會講到的術語」，不會送出 iPad
    var near = ""
    var book = ""
    /// 停多久算講完一句（秒）：一句一個方塊的時候長一點，想一下再接著講才不會被切成兩個方塊
    var pause = 0.75

    private(set) var running = false { didSet { Self.active = running } }
    /// 正在講話輸入（讀書時間用：不用為了問這個就先建好麥克風，v12.17.76）
    private(set) static var active = false
    private var ending: Task<Void, Never>?                  // 正在收尾（聽最後一句）
    private var round = 0                                   // 第幾次開始：上一次開到一半的不要跑進這一次
    private func alive(_ me: Int) -> Bool { running && round == me }
    private var stopped = false                             // 還沒真的開始就按了完成：不要再開麥克風（v12.17.80；以前會在背景開著、畫面上看不到）
    private var dropped = false                             // 筆記本關掉了：還沒聽完的不要送出去（不然會跑進下一本）
    private func deliver(_ text: String, _ mark: Int) { if !dropped { onFinal?(text, mark) } }
    // 講到一半換方塊（v12.17.80，使用者：按了第二個方塊，字還是跑進第一個）：每一句記住開始講的時候要放哪裡
    private(set) var mark = 0
    private var hearing: Int?                               // 正在聽的那一句的
    private var liveMark: Int?                              // 內建辨識：還會變的那一段的

    /// 接下來講的放到第 n 個目標；講到一半的，到這裡先算一句（還是放原本那個）
    func setMark(_ n: Int) {
        mark = n
        if let feed = feed { feed.setMark(n) } else if running, let analyzer = analyzer {
            Task { try? await analyzer.finalize(through: nil) }
        }
    }
    private(set) var engineName = ""

    private var audio = AVAudioEngine()                     // 每次開始、換麥克風都用新的：舊的會記著上一支麥克風的格式，裝上去會當掉（v12.17.70）
    private var tapBox: TapBox?
    // 新的（iPadOS 26）
    private var analyzer: SpeechAnalyzer?
    private var resultsTask: Task<Void, Never>?
    // 新模型（v12.17.70）
    private var feed: VoiceFeed?
    private var modelTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var recent: [String] = []                       // 剛剛講過的術語
    private var fixed = "", live = "", base = 0, cuts: [Int] = []   // 內建辨識的即時字；base＝已經換成正式文字的長度
    private var talking = false                             // 現在有沒有人在講話
    /// 自動測試：不開麥克風，改餵這幾段聲音
    var testAudio: [[Float]]?
    var testModel: String?
    var testSwitch: Int?                                    // 餵到第幾段時換方塊
    // 舊的
    private var recognizer: SFSpeechRecognizer?
    private var recognitionTask: SFSpeechRecognitionTask?

    /// 英文的物理常用詞（只有舊的 SFSpeechRecognizer 會當提示；現在用的 SpeechTranscriber 不看 contextualStrings，2026-12-24 查官方說明確認）。
    /// 中文的譯名、常用詞改放在預設詞庫 tools/voice_terms.txt（第一次啟動合併進使用者的詞庫，VoiceWords.ensureDefaults）
    static let terms = [
        "Griffiths", "Jackson", "Goldstein", "Sakurai", "Lagrangian", "Hamiltonian", "eigenvalue", "eigenstate",
        "eigenvector", "divergence", "curl", "gradient", "Laplacian", "Maxwell", "Schrödinger", "Heisenberg",
        "Fourier", "Legendre", "Bessel", "Hermite", "Gauss", "Stokes", "Green's function", "boundary condition",
        "harmonic oscillator", "angular momentum", "spin", "operator", "commutator", "perturbation", "WKB",
        "Lorentz", "tensor", "entropy", "partition function", "Boltzmann", "Fermi", "Bose", "dipole",
        "electric field", "magnetic field", "potential", "wave function", "Hilbert space", "matrix", "vector",
    ]

    // MARK: 開始、結束

    func start() async {
        stopped = false
        await ending?.value                                 // 上一次還在收尾：等它做完，兩次才不會打架（v12.17.70）
        guard !running else { return }
        if testAudio == nil {
            guard await Self.microphoneAllowed() else {
                onError?("沒有麥克風權限。請到「設定 → Notee → 麥克風」打開")
                return
            }
        }
        guard !running, !stopped, onFinal != nil else { return }      // 問權限、等上一次收尾的時候，已經按了完成或關掉筆記本
        running = true
        dropped = false
        (hearing, liveMark) = (nil, nil)
        round += 1
        let me = round
        let path = testModel ?? VoiceModels.shared.usable.map { VoiceModels.location($0).path }
        let mode = VoiceGuard.mode
        let new = path != nil && mode != nil
        if testAudio == nil {
            do {
                let session = AVAudioSession.sharedInstance()
                // 新模型：讓系統照平常的方式調麥克風音量，離遠一點也聽得清楚
                try session.setCategory(.record, mode: new ? .default : .measurement, options: [.duckOthers])
                try session.setActive(true, options: .notifyOthersOnDeactivation)
            } catch {
                fail("麥克風開不起來：\(error.localizedDescription)")
                return
            }
            audio = AVAudioEngine()
            ScreenAwake.hold("聽寫", true)                       // 邊想邊講、一直沒碰螢幕時不要自己鎖起來（鎖了就會停）
        }
        if let path = path, let mode = mode {
            if await startModel(path, mode, me) { return }
            if !alive(me) { return }
            onStatus?("新模型開不起來，改用內建的辨識")
        }
        if await startAnalyzer(me) { return }
        if !alive(me) { return }                               // 新的那條路已經回報錯誤了
        await startRecognizer(me)
    }

    /// 停下來：講到一半的那句也會定稿送出
    func stop() async {
        stopped = true
        await end()?.value
    }

    /// 上一次收尾做完了（自動測試用）
    func settled() async { await ending?.value }

    private func end() -> Task<Void, Never>? {
        if let t = ending { return t }
        guard running else { return nil }
        let t = Task {
            await self.finish()
            self.ending = nil
        }
        ending = t
        return t
    }

    private func finish() async {
        running = false
        audio.inputNode.removeTap(onBus: 0)
        audio.stop()
        tapBox?.finish()
        if let feed = feed {                                // 新模型：講到一半的那句也聽完
            feed.finish()
            await modelTask?.value
            previewTask?.cancel()
            await analyzer?.cancelAndFinishNow()
            cleanUp()
            return
        }
        if let analyzer = analyzer {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
        }
        await resultsTask?.value
        recognitionTask?.finish()
        cleanUp()
    }

    /// 不等了（再按一次「完成」）：還沒聽完的，用即時字頂著馬上送出去。
    /// 模型一句聽到一半不能打斷（要一兩秒），讓它在背景聽完丟掉
    func hurry() {
        guard ending != nil, !dropped else { return }
        let rest = preview(upTo: nil)
        if !rest.isEmpty { deliver(rest, hearing ?? liveMark ?? mark) }
        dropped = true
        VoiceEngine.shared.cancel()
    }

    /// 筆記本關掉了：麥克風馬上關（v12.17.70；以前會一直開著）
    func abandon() {
        (onPartial, onFinal, onStatus, onError, onInterrupted) = (nil, nil, nil, nil, nil)
        stopped = true
        guard running || ending != nil else { return }
        dropped = true
        VoiceEngine.shared.cancel()
        _ = end()
    }

    private func cleanUp() {
        analyzer = nil
        resultsTask = nil
        tapBox = nil
        recognitionTask = nil
        recognizer = nil
        if feed != nil { VoiceEngine.shared.release(after: 180) }       // 三分鐘內再講就不用重新載入
        feed = nil
        modelTask = nil
        previewTask = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        testAudio = nil
        testSwitch = nil
        ScreenAwake.hold("聽寫", false)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func fail(_ message: String) {
        if running {
            running = false
            audio.inputNode.removeTap(onBus: 0)
            audio.stop()
            tapBox?.finish()
            resultsTask?.cancel()
            recognitionTask?.cancel()
            feed?.finish()
            modelTask?.cancel()
            previewTask?.cancel()
            cleanUp()
        }
        onError?(message)
    }

    // MARK: 新模型（v12.17.70）

    /// 麥克風馬上開，模型在背景載入：載入中講的話先留著，載好再聽
    private func startModel(_ path: String, _ mode: VoiceGuard.Mode, _ me: Int) async -> Bool {
        guard let vad = Bundle.main.path(forResource: "silero-vad", ofType: "gguf") else { return false }
        let pause = self.pause
        let made = try? await Task.detached(priority: .userInitiated) {
            VoiceFeed(try VoiceSplitter(modelPath: vad, pause: pause),
                      onSpeaking: { on in Task { @MainActor in VoiceInput.shared.speaking(on) } },
                      onCut: { Task { @MainActor in VoiceInput.shared.cut() } },
                      onBroken: { why in Task { @MainActor in VoiceInput.shared.splitterBroke(why) } })
        }.value
        guard alive(me), let feed = made else { return !alive(me) }
        self.feed = feed
        feed.setMark(mark)
        (fixed, live, base, cuts, recent, talking) = ("", "", 0, [], [], false)
        VoiceEngine.shared.resume()                         // 上一次按了「不等」：這次重新開始
        if let audio = testAudio {
            for (i, pcm) in audio.enumerated() {
                if i == testSwitch { feed.setMark(mark + 1) }      // 上一句後面沒有停就換方塊
                feed.push(pcm)
                if i + 1 != testSwitch { feed.push([Float](repeating: 0, count: 16000)) }
            }
        } else {
            guard openMic(feed) else { return true }
            watch()
            previewTask = Task { [weak self] in await self?.startPreview(feed) }
        }
        onStatus?("載入語音模型中…可以先講，都會記下來")
        let words = VoiceWords.modelWords, near = self.near, book = self.book
        let picking = Task.detached(priority: .userInitiated) { VoicePick(words: words, near: near, book: book) }
        modelTask = Task { [weak self] in await self?.listen(feed, path, mode, picking) }
        return true
    }

    private func openMic(_ feed: VoiceFeed) -> Bool {
        let input = audio.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, feed.use(format) else {
            fail("麥克風現在不能用（可能被通話或別的 App 占用）")
            return false
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: format, block: Self.makeTap(feed))
        do {
            audio.prepare()
            try audio.start()
        } catch {
            fail("麥克風開不起來：\(error.localizedDescription)")
            return false
        }
        return true
    }

    /// 接上耳機、來電、退到背景
    private func watch() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil) { _ in
            Task { @MainActor in VoiceInput.shared.micChanged() }       // 官方說明：在通知裡面直接把引擎拆掉會卡死，換一拍再做
        })
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
            let kind = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            MainActor.assumeIsolated {
                if kind == AVAudioSession.InterruptionType.began.rawValue, VoiceInput.shared.running { VoiceInput.shared.onInterrupted?() }
            }
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if VoiceInput.shared.running { VoiceInput.shared.onInterrupted?() } }
        })
        // 退到背景就不能用顯示卡：先停，回來再從那一句重新聽
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            VoiceEngine.shared.pause()
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            VoiceEngine.shared.resume()
        })
    }

    /// 換了麥克風（接上、拔掉耳機）：引擎自己停了，用新的格式重開。剛換的那一下可能還沒有麥克風，等一下再試
    private func micChanged(_ left: Int = 5) {
        guard running, let feed = feed, !audio.isRunning else { return }
        audio.inputNode.removeTap(onBus: 0)
        audio = AVAudioEngine()
        let f = audio.inputNode.outputFormat(forBus: 0)
        if left > 0, f.sampleRate == 0 || f.channelCount == 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { VoiceInput.shared.micChanged(left - 1) }
            return
        }
        _ = openMic(feed)
    }

    /// 一句一句照順序聽
    private func listen(_ feed: VoiceFeed, _ path: String, _ mode: VoiceGuard.Mode, _ picking: Task<VoicePick, Never>) async {
        let engine = VoiceEngine.shared
        let t0 = Date()
        do {
            VoiceGuard.begin(mode)
            let backend = try await engine.load(path, cpu: mode == .cpu)
            VoiceGuard.ended()
            engineName = "新模型"
            VoiceLog.note("載入 \(backend)，\(String(format: "%.1f", Date().timeIntervalSince(t0))) 秒，記憶體 \(Int(PerfLog.footprintMB())) MB")
        } catch {
            VoiceGuard.ended()
            VoiceLog.note("載入失敗：\(error.localizedDescription)")
            await useBuiltIn("新模型載入失敗，改用內建的辨識", keep: true)
            return
        }
        let pick = await picking.value
        if running { onStatus?("聽寫中　講完一句停一下") }
        var firstOne = true
        for await (clip, place) in feed.clips {
            hearing = place
            onStatus?("整理這一句…")
            var text = ""
            if firstOne { VoiceGuard.begin(mode) }                  // 第一次真的聽一句，記憶體用最多：這時候被系統關掉也要記得
            defer { if firstOne { VoiceGuard.ended(); firstOne = false } }
            do {
                let h = try await engine.hear(clip, pick: pick, recent: recent)
                VoiceLog.add(h)
                text = h.text
                let said = pick.terms(in: text)
                recent = Array((said + recent.filter { !said.contains($0) }).prefix(8))
            } catch VoiceEngineError.stopped {
                let rest = preview(upTo: nil)
                if !rest.isEmpty { deliver(rest, place) }
                break
            } catch {
                VoiceLog.note("這一句聽不出來：\(error.localizedDescription)")
                text = preview(upTo: cuts.first)                    // 至少留下內建辨識聽到的
            }
            // 沒有人在講、後面也沒有排隊的：晚一點才跑出來的即時字尾巴也一起收掉
            let all = (fixed + live).count
            let end = cuts.count > 1 || talking ? (cuts.first ?? all) : all
            if !cuts.isEmpty { cuts.removeFirst() }
            base = max(base, end)
            if !text.isEmpty { deliver(text, place) }
            hearing = nil
            onPartial?(preview(upTo: nil))
            if running { onStatus?("聽寫中　講完一句停一下") }
        }
    }

    /// 新模型不能用：同一次就換成內建的辨識，不用使用者重按。keep：已經講的，用即時字留下來
    private func useBuiltIn(_ why: String, keep: Bool) async {
        audio.inputNode.removeTap(onBus: 0)
        audio.stop()
        previewTask?.cancel()
        await analyzer?.cancelAndFinishNow()
        analyzer = nil
        feed?.finish()
        feed = nil
        VoiceEngine.shared.release(after: 60)
        let heard = preview(upTo: nil)
        if keep, !heard.isEmpty { deliver(heard, hearing ?? mark) }
        guard running else { return }
        let me = round
        onStatus?(why)
        if await startAnalyzer(me) { return }
        if alive(me) { await startRecognizer(me) }
    }

    /// 內建辨識的即時字（只給人看的；還沒裝語音模型就不要）
    private func startPreview(_ feed: VoiceFeed) async {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "zh-TW")) else { return }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
        do {
            if try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) != nil { return }
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { return }
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            let (stream, builder) = AsyncStream<AnalyzerInput>.makeStream()
            try await analyzer.start(inputSequence: stream)
            guard running, self.feed === feed, let converter = feed.previewConverter(to: format) else {
                builder.finish()
                await analyzer.cancelAndFinishNow()
                return
            }
            self.analyzer = analyzer
            feed.attach(TapBox(converter: converter, format: format, builder: builder, request: nil))
            for try await r in transcriber.results {
                let s = Self.hant.convert(String(r.text.characters))
                if r.isFinal { fixed += s; live = "" } else { live = s }
                onPartial?(preview(upTo: nil))
            }
        } catch { }                                                 // 沒有即時字也沒關係
    }

    private static let hant = HantTable.shared

    private func preview(upTo end: Int?) -> String {
        let all = fixed + live
        return String(all.prefix(end ?? all.count).dropFirst(base)).trimmingCharacters(in: CharacterSet(charactersIn: "，。 "))
    }

    fileprivate func cut() { cuts.append((fixed + live).count) }

    /// 斷句的小模型出錯：再等也不會有字出來，換成內建的辨識（前面講完的照樣會聽完）
    fileprivate func splitterBroke(_ why: String) {
        guard running, feed != nil else { return }
        VoiceLog.note("斷句出錯：\(why)")
        Task { await useBuiltIn("斷句出錯，改用內建的辨識", keep: false) }
    }

    fileprivate func speaking(_ on: Bool) {
        talking = on
        guard running, on, preview(upTo: nil).isEmpty else { return }
        onPartial?("…")
    }

    /// 用內建辨識的時候，順便講新模型的狀況
    private static var modelHint: String {
        let models = VoiceModels.shared
        return models.downloading ? "；新的模型還在下載" : (models.usable == nil ? "；新的模型還沒下載" : "")
    }

    /// 內建辨識聽到的：定稿的送出去；還會變的先顯示，記著（按「不等」時用它頂著）
    private func builtIn(_ text: String, _ isFinal: Bool) {
        live = isFinal ? "" : text
        if liveMark == nil, !text.isEmpty { liveMark = mark }
        if isFinal {
            deliver(text, liveMark ?? mark)
            liveMark = nil
        } else { onPartial?(text) }
    }

    // MARK: 內建的：SpeechAnalyzer（iPadOS 26）

    private func startAnalyzer(_ me: Int) async -> Bool {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "zh-TW")) else { return false }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults], attributeOptions: [])
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                onStatus?("第一次使用：下載中文語音模型中…（要網路，只下載一次）")
                try await request.downloadAndInstall()
            }
        } catch {
            onStatus?("語音模型下載不了，改用舊的辨識")
            return false
        }
        guard alive(me) else { return true }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { return false }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer
        (fixed, live, base, cuts) = ("", "", 0, [])
        let (stream, builder) = AsyncStream<AnalyzerInput>.makeStream()
        resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    self?.builtIn(String(result.text.characters), result.isFinal)
                }
            } catch {
                self?.onError?("辨識中斷：\(error.localizedDescription)")
            }
        }
        // 詞庫（v12.16.2）：常用詞當成提示
        let context = AnalysisContext()
        context.contextualStrings[.general] = VoiceWords.hints
        try? await analyzer.setContext(context)
        do {
            try await analyzer.start(inputSequence: stream)
            guard alive(me) else {                           // 還在準備就按了完成：麥克風不要再打開（v12.17.69）
                builder.finish()
                return true
            }
            let input = audio.inputNode
            let micFormat = input.outputFormat(forBus: 0)
            guard micFormat.sampleRate > 0, micFormat.channelCount > 0 else {   // 麥克風被占用時裝上去會直接當掉（v12.17.69）
                fail("麥克風現在不能用（可能被通話或別的 App 占用）")
                return true
            }
            let box = TapBox(converter: AVAudioConverter(from: micFormat, to: format), format: format, builder: builder, request: nil)
            tapBox = box
            input.installTap(onBus: 0, bufferSize: 4096, format: micFormat, block: Self.makeTap(box))
            audio.prepare()
            try audio.start()
        } catch {
            fail("語音辨識開不起來：\(error.localizedDescription)")
            return true
        }
        engineName = "iPad 內建的辨識"
        onStatus?("聽寫中（\(engineName)\(Self.modelHint)）")
        return true
    }

    // MARK: 舊的：SFSpeechRecognizer

    private func startRecognizer(_ me: Int) async {
        guard await Self.speechAllowed() else {
            fail("沒有語音辨識權限。請到「設定 → Notee → 語音辨識」打開")
            return
        }
        guard alive(me) else { return }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-TW")), recognizer.isAvailable else {
            fail("這台 iPad 現在不能用中文語音辨識")
            return
        }
        self.recognizer = recognizer
        (fixed, live, base, cuts) = ("", "", 0, [])
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.contextualStrings = VoiceWords.hints
        let input = audio.inputNode
        let micFormat = input.outputFormat(forBus: 0)
        guard micFormat.sampleRate > 0, micFormat.channelCount > 0 else {
            fail("麥克風現在不能用（可能被通話或別的 App 占用）")
            return
        }
        let box = TapBox(converter: nil, format: micFormat, builder: nil, request: request)
        tapBox = box
        recognitionTask = recognizer.recognitionTask(with: request, resultHandler: Self.makeHandler(self))
        input.installTap(onBus: 0, bufferSize: 4096, format: micFormat, block: Self.makeTap(box))
        do {
            audio.prepare()
            try audio.start()
        } catch {
            fail("麥克風開不起來：\(error.localizedDescription)")
            return
        }
        engineName = "iPad 內建的舊辨識"
        onStatus?("聽寫中（\(engineName)\(Self.modelHint)）")
    }

    /// 舊的辨識器回報（在別的執行緒）：換回主執行緒處理
    fileprivate func handleRecognizer(text: String?, isFinal: Bool, failed: String?) {
        if let text = text { builtIn(text, isFinal) }
        if let failed = failed, running {
            fail("辨識中斷：\(failed)")
        }
    }

    nonisolated private static func makeHandler(_ owner: VoiceInput) -> @Sendable (SFSpeechRecognitionResult?, Error?) -> Void {
        return { result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failed = error.map { $0.localizedDescription }
            Task { @MainActor in owner.handleRecognizer(text: text, isFinal: isFinal, failed: failed) }
        }
    }

    // MARK: 麥克風的聲音（在音訊的執行緒；不能碰主執行緒的東西）

    nonisolated private static func makeTap(_ box: TapBox) -> AVAudioNodeTapBlock {
        return { buffer, _ in box.feed(buffer) }
    }

    nonisolated private static func makeTap(_ feed: VoiceFeed) -> AVAudioNodeTapBlock {
        return { buffer, _ in feed.push(buffer) }
    }

    // MARK: 權限

    nonisolated static func microphoneAllowed() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    nonisolated static func speechAllowed() async -> Bool {
        let status: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
        }
        return status == .authorized
    }
}

/// 麥克風的聲音交給辨識器（音訊執行緒用；裡面的東西只在那條執行緒碰）
private final class TapBox: @unchecked Sendable {
    let converter: AVAudioConverter?
    let format: AVAudioFormat
    let builder: AsyncStream<AnalyzerInput>.Continuation?
    let request: SFSpeechAudioBufferRecognitionRequest?
    private let lock = NSLock()
    private var finished = false

    init(converter: AVAudioConverter?, format: AVAudioFormat, builder: AsyncStream<AnalyzerInput>.Continuation?,
         request: SFSpeechAudioBufferRecognitionRequest?) {
        self.converter = converter
        self.format = format
        self.builder = builder
        self.request = request
    }

    func finish() {
        lock.lock()
        finished = true
        lock.unlock()
        builder?.finish()
        request?.endAudio()
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let done = finished
        lock.unlock()
        guard !done else { return }
        if let request = request {
            request.append(buffer)
            return
        }
        guard let builder = builder else { return }
        guard let converter = converter else {
            builder.yield(AnalyzerInput(buffer: buffer))
            return
        }
        let ratio = format.sampleRate / max(buffer.format.sampleRate, 1)
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
        let source = OneShot(buffer)
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if let b = source.take() {
                status.pointee = .haveData
                return b
            }
            status.pointee = .noDataNow
            return nil
        }
        if error == nil, out.frameLength > 0 {
            builder.yield(AnalyzerInput(buffer: out))
        }
    }
}

/// 麥克風 → 16 kHz → 斷句 → 一句一句排隊等模型聽（v12.17.70）
private final class VoiceFeed: @unchecked Sendable {
    typealias Item = (clip: VoiceClip, mark: Int)
    let clips: AsyncStream<Item>
    private let out: AsyncStream<Item>.Continuation
    private var mark = 0                                       // 這一句要放哪個目標；只在 queue 上碰
    private let queue = DispatchQueue(label: "voice.split", qos: .userInitiated)
    private let splitter: VoiceSplitter                        // 只在 queue 上碰
    private let onSpeaking: @Sendable (Bool) -> Void
    private let onCut: @Sendable () -> Void
    private let onBroken: @Sendable (String) -> Void
    private var broken = false                                 // 只在 queue 上碰
    private let lock = NSLock()
    private var input: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var preview: TapBox?
    private var finished = false
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)

    init(_ splitter: VoiceSplitter, onSpeaking: @escaping @Sendable (Bool) -> Void, onCut: @escaping @Sendable () -> Void,
         onBroken: @escaping @Sendable (String) -> Void) {
        self.splitter = splitter
        self.onSpeaking = onSpeaking
        self.onCut = onCut
        self.onBroken = onBroken
        (clips, out) = AsyncStream<Item>.makeStream()
    }

    /// 麥克風的格式（換麥克風會變）
    func use(_ f: AVAudioFormat) -> Bool {
        guard let to = format, let c = AVAudioConverter(from: f, to: to) else { return false }
        lock.lock()
        if input != nil, input != f { preview?.finish(); preview = nil }        // 即時字的轉檔器是舊格式的，不要了
        input = f
        converter = c
        lock.unlock()
        return true
    }

    func previewConverter(to f: AVAudioFormat) -> AVAudioConverter? {
        lock.lock()
        defer { lock.unlock() }
        return input.flatMap { AVAudioConverter(from: $0, to: f) }
    }

    func attach(_ t: TapBox) {
        lock.lock()
        preview = t
        lock.unlock()
    }

    /// 音訊的執行緒
    func push(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let c = converter, p = preview, done = finished
        lock.unlock()
        guard !done else { return }
        p?.feed(buffer)
        guard let c = c, let to = format else { return }
        let room = AVAudioFrameCount(Double(buffer.frameLength) * 16000 / max(buffer.format.sampleRate, 1)) + 1024
        guard let b = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: room) else { return }
        let source = OneShot(buffer)
        var error: NSError?
        c.convert(to: b, error: &error) { _, status in
            if let x = source.take() { status.pointee = .haveData; return x }
            status.pointee = .noDataNow
            return nil
        }
        guard error == nil, b.frameLength > 0, let data = b.floatChannelData?[0] else { return }
        push(Array(UnsafeBufferPointer(start: data, count: Int(b.frameLength))))
    }

    func push(_ pcm: [Float]) {
        queue.async {
            guard !self.broken else { return }
            let before = self.splitter.speaking
            do {
                for clip in try self.splitter.feed(pcm) {
                    self.onCut()
                    self.out.yield((clip, self.mark))
                }
            } catch {
                self.broken = true
                self.onBroken(error.localizedDescription)
                return
            }
            if before != self.splitter.speaking { self.onSpeaking(!before) }
        }
    }

    /// 換方塊：講到一半的先切成一句，用原本的目標
    func setMark(_ n: Int) {
        queue.async {
            guard n != self.mark else { return }
            let before = self.splitter.speaking
            if let clip = self.splitter.breakHere() {
                self.onCut()
                self.out.yield((clip, self.mark))
            }
            if before { self.onSpeaking(false) }
            self.mark = n
        }
    }

    func finish() {
        lock.lock()
        let already = finished
        finished = true
        let p = preview
        preview = nil
        lock.unlock()
        guard !already else { return }
        p?.finish()
        queue.async {
            for clip in self.splitter.finish() {
                self.onCut()
                self.out.yield((clip, self.mark))
            }
            self.out.finish()
        }
    }
}

/// 最近聽寫的紀錄（只在記憶體，最多 30 句；使用者說「聽錯」時，Mac 上的 Claude 用 /perf 看模型到底聽到什麼）
@MainActor
enum VoiceLog {
    private(set) static var items: [[String: Any]] = []

    static func add(_ h: VoiceHeard) {
        var d: [String: Any] = ["seconds": (h.seconds * 10).rounded() / 10, "ms": h.ms, "first": h.first, "text": h.text]
        if let s = h.second { d["second"] = s; d["words"] = h.words }
        append(d)
    }

    static func note(_ s: String) { append(["note": s]) }

    private static func append(_ d: [String: Any]) {
        items.append(d)
        if items.count > 30 { items.removeFirst(items.count - 30) }
    }
}

/// 轉檔時只餵一次
private final class OneShot: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?
    init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
    func take() -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        return buffer
    }
}

/// 畫面下面的黑色膠囊：紅點（一閃一閃）、正在聽到的字、「完成」
final class VoiceBar: UIView {
    private let dot = UIView()
    private let label = UILabel()
    private let status = UILabel()
    private let done = UIButton(type: .system)
    private let words = UIButton(type: .system)             // 詞庫（v12.16.2）
    private var hint = ""

    init(onDone: @escaping () -> Void, onWords: @escaping () -> Void) {
        super.init(frame: .zero)
        backgroundColor = UIColor(white: 0.12, alpha: 0.96)
        layer.cornerRadius = 32
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.3
        layer.shadowRadius = 10
        dot.backgroundColor = UIColor.systemRed
        dot.layer.cornerRadius = 7
        addSubview(dot)
        label.textColor = .white
        label.font = UIFont.systemFont(ofSize: 17, weight: .medium)
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingHead                    // 講很長：看得到最後講的
        addSubview(label)
        status.textColor = UIColor(white: 1, alpha: 0.55)
        status.font = UIFont.systemFont(ofSize: 12)
        addSubview(status)
        var config = UIButton.Configuration.filled()
        config.title = "完成"
        config.baseBackgroundColor = UIColor.systemOrange
        config.baseForegroundColor = .white
        config.cornerStyle = .capsule
        done.configuration = config
        done.addAction(UIAction { _ in onDone() }, for: .touchUpInside)
        addSubview(done)
        words.setImage(UIImage(systemName: "character.book.closed",
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)), for: .normal)
        words.tintColor = UIColor(white: 1, alpha: 0.8)
        words.addAction(UIAction { _ in onWords() }, for: .touchUpInside)
        addSubview(words)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func reset(hint: String) {
        self.hint = hint
        label.text = hint
        label.textColor = UIColor(white: 1, alpha: 0.6)
        status.text = "準備中…"
        dot.layer.removeAllAnimations()
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.25
        pulse.duration = 0.7
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 20)
        dot.layer.add(pulse, forKey: "pulse")
    }

    func show(text: String) {
        if text.isEmpty {
            label.text = hint
            label.textColor = UIColor(white: 1, alpha: 0.6)
        } else {
            label.text = text
            label.textColor = .white
        }
    }

    func show(status text: String) {
        status.text = text
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height
        dot.frame = CGRect(x: 22, y: (h - 14) / 2, width: 14, height: 14)
        done.frame = CGRect(x: bounds.width - 96, y: (h - 40) / 2, width: 80, height: 40)
        words.frame = CGRect(x: bounds.width - 146, y: (h - 44) / 2, width: 44, height: 44)
        let x: CGFloat = 50
        let w = max(bounds.width - x - 160, 40)
        label.frame = CGRect(x: x, y: 10, width: w, height: 26)
        status.frame = CGRect(x: x, y: 36, width: w, height: 16)
    }
}

/// 語音詞庫（v12.16.2，使用者：有沒有像辭典的地方可以存）。存在這台 iPad（UserDefaults），不上傳。
/// 畫面在 VoiceWordsPage.swift（v12.17.71 起一個一個的，看不到這裡的寫法）；存檔還是一行一個（Claude 連線、備份照舊）：
/// ・只寫一個詞（例如「標準矩陣」）＝提示辨識器這個詞常出現
/// ・「聽錯的 → 正確的」（也可以用 = 或 ->）＝辨識出來後自動改掉，最確實
@MainActor
enum VoiceWords {
    static let key = "voiceDictionary"

    static var text: String {
        get {
            ensureDefaults()
            return UserDefaults.standard.string(forKey: key) ?? ""
        }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    /// 預設詞庫的版本（tools/voice_terms.txt 改了要加一，才會再合併一次）
    static let defaultsVersion = 2              // 2：v12.17.18 加了偏微分、常微分、齊性的聽錯改正
    static let defaultsKey = "voiceDefaultsMerged"
    /// 使用者刪掉的內建詞：預設詞庫改版時不要又加回來（v12.17.71）
    static let removedKey = "voiceRemovedWords"

    private static var defaults: String {
        Bundle.main.url(forResource: "voice_terms", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    /// 第一次（或預設詞庫改版）：把預設詞庫合併進使用者的詞庫：不重複、保留他自己加的
    static func ensureDefaults() {
        let d = UserDefaults.standard
        guard d.integer(forKey: defaultsKey) < defaultsVersion else { return }
        let gone = Set(d.stringArray(forKey: removedKey) ?? [])
        let def = defaults.components(separatedBy: "\n").filter { !gone.contains($0.trimmingCharacters(in: .whitespaces)) }.joined(separator: "\n")
        guard !def.isEmpty else { return }
        d.set(merged(user: d.string(forKey: key) ?? "", defaults: def), forKey: key)
        d.set(defaultsVersion, forKey: defaultsKey)
    }

    static func merged(user: String, defaults: String) -> String {
        let mine = user.trimmingCharacters(in: .whitespacesAndNewlines)
        var have = Set(mine.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        var add: [String] = []
        for raw in defaults.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { add.append(line); continue }
            if have.insert(line).inserted { add.append(line) }
        }
        let extra = add.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if mine.isEmpty { return extra }
        return mine + "\n\n" + extra
    }

    /// Claude 連線加詞（不重複）／拿掉某幾行
    static func add(_ lines: [String]) -> Int {
        var t = text
        var have = Set(t.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) })
        var n = 0
        for l in lines.map({ $0.trimmingCharacters(in: .whitespaces) }) where !l.isEmpty && have.insert(l).inserted {
            t += (t.isEmpty || t.hasSuffix("\n") ? "" : "\n") + l
            n += 1
        }
        text = t
        return n
    }

    static func remove(_ lines: [String]) -> Int {
        let gone = Set(lines.map { $0.trimmingCharacters(in: .whitespaces) })
        let before = text.components(separatedBy: "\n")
        let after = before.filter { !gone.contains($0.trimmingCharacters(in: .whitespaces)) }
        text = after.joined(separator: "\n")
        // 內建的拿掉了：改版時不要又合併回來（v12.17.71）
        let d = UserDefaults.standard, base = Set(defaults.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
        d.set(Array(Set(d.stringArray(forKey: removedKey) ?? []).union(gone.filter { !$0.isEmpty && base.contains($0) })).sorted(), forKey: removedKey)
        return before.count - after.count
    }

    private static func lines() -> [String] {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    /// 「聽錯 → 正確」
    static var fixes: [(String, String)] { lines().compactMap(fix) }

    private static func fix(_ line: String) -> (String, String)? {
        for sep in ["→", "->", "＝", "="] where line.contains(sep) {
            let parts = line.components(separatedBy: sep)
            guard parts.count >= 2 else { continue }
            let from = parts[0].trimmingCharacters(in: .whitespaces)
            let to = parts[1...].joined(separator: sep).trimmingCharacters(in: .whitespaces)
            return from.isEmpty ? nil : (from, to)
        }
        return nil
    }

    // MARK: 一個一個的（v12.17.71，使用者：改成一個一個、可以增加刪除，不要像 md）

    /// 詞庫裡的一個：只有詞；或「聽成 heard，一律改成 word」
    struct Item: Identifiable, Hashable {
        var heard: String?
        var word: String
        /// App 本來就有的（不是使用者加的）
        var builtIn = false
        var id: String { (heard ?? "") + "→" + word }
        var line: String { heard.map { $0 + " → " + word } ?? word }
    }

    static func parse(_ text: String) -> [Item] {
        text.components(separatedBy: .newlines).flatMap { raw -> [Item] in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { return [] }
            if let f = fix(line) { return [Item(heard: f.0, word: f.1)] }
            return line.components(separatedBy: CharacterSet(charactersIn: "、,，"))
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map { Item(heard: nil, word: $0) }
        }
    }

    /// 現在有的，照存的順序（自己加的在前面）
    static func items() -> [Item] {
        let base = Set(parse(defaults).map(\.id))
        var seen = Set<String>()
        let all = parse(text).filter { seen.insert($0.id).inserted }.map { Item(heard: $0.heard, word: $0.word, builtIn: base.contains($0.id)) }
        return all.filter { !$0.builtIn } + all.filter(\.builtIn)
    }

    static func insert(_ item: Item) {
        // 同一個「聽錯的」只留最後加的那一個，不然前面的會先改掉
        if let h = item.heard { for old in items() where old.heard == h && old.word != item.word { delete(old) } }
        _ = add([item.line])
        let d = UserDefaults.standard
        d.set((d.stringArray(forKey: removedKey) ?? []).filter { $0 != item.line }, forKey: removedKey)
    }

    static func delete(_ item: Item) {
        let left = text.components(separatedBy: "\n").compactMap { raw -> String? in
            let found = parse(raw)
            guard found.contains(where: { $0.id == item.id }) else { return raw }
            // 一行寫了好幾個詞（、隔開）的，只拿掉那一個
            let rest = found.filter { $0.id != item.id }.map(\.word)
            return rest.isEmpty ? nil : rest.joined(separator: "、")
        }
        text = left.joined(separator: "\n")
        guard item.builtIn else { return }
        let d = UserDefaults.standard
        d.set((d.stringArray(forKey: removedKey) ?? []).filter { $0 != item.line } + [item.line], forKey: removedKey)
    }

    /// 給辨識器的提示：內建的物理詞＋詞庫裡的詞＋改正後的詞＋從筆記自動學到的（VoiceLearn）
    static var hints: [String] {
        var seen = Set<String>()
        return (own + (UserDefaults.standard.stringArray(forKey: "voiceAutoTerms") ?? [])).filter { seen.insert($0).inserted }
    }

    /// 內建的英文術語、使用者詞庫裡的詞、改正後的詞
    static var own: [String] {
        var list = VoiceInput.terms
        for line in lines() where !["→", "->", "＝", "="].contains(where: { line.contains($0) }) {
            list.append(contentsOf: line.components(separatedBy: CharacterSet(charactersIn: "、,，")).map {
                $0.trimmingCharacters(in: .whitespaces)
            }.filter { !$0.isEmpty })
        }
        return list + fixes.map { $0.1 }.filter { !$0.isEmpty }
    }

    /// 新模型（v12.17.70）拿來改同音字、挑詞的：使用者的詞庫、從筆記學到的（像句子、像標題的不要）、內建常用詞
    static var modelWords: [String] {
        let auto = UserDefaults.standard.stringArray(forKey: "voiceAutoTerms") ?? []
        return own + auto.filter(isTerm) + VoiceGlossary.words
    }

    private static let notTerms = ["的", "是", "了", "嗎", "什麼", "如何", "怎麼", "為何", "整理", "重點", "練習", "題目", "例題", "解法", "筆記",
                                   "章", "節", "今天", "補充", "常見", "錯誤", "比較", "總結", "步驟", "結論", "複習", "考古", "作業"]

    private static func isTerm(_ s: String) -> Bool {
        (2 ... 8).contains(s.count) && s.allSatisfy { Syllable.isHan($0) } && !notTerms.contains { s.contains($0) }
    }

    /// 定稿的一句：照詞庫改字；句號拿掉（使用者：句子通常不用句號，逗號照留）——句尾的去掉，中間的換成逗號
    static func clean(_ raw: String, math: Bool = true) -> String {
        var t = raw
        for (from, to) in fixes { t = t.replacingOccurrences(of: from, with: to) }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = t.last, "。．".contains(last) || (last == "." && !(t.dropLast().last?.isNumber ?? false)) {
            t.removeLast()
            t = t.trimmingCharacters(in: .whitespaces)
        }
        t = t.replacingOccurrences(of: "。", with: "，")
        if math && SpokenMath.enabled { t = SpokenMath.convert(t) }      // 口述的數學式轉 LaTeX（v12.17.15）
        return t
    }
}
