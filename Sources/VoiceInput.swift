import Foundation
import UIKit
import AVFoundation
import Speech
import SwiftUI

// VoiceInput.swift（v12.16.0）：語音轉文字（使用者：白板腦力激盪時不讓想法消失、加快輸出；中文夾英文物理術語；不留錄音檔）。
// 優先用 iPadOS 26 新的 SpeechAnalyzer／SpeechTranscriber（裝置上的新模型，長一點的話也穩，邊講邊出字，講完一句就定稿一句）；
// 這台 iPad 或語言不支援的話，退回舊的 SFSpeechRecognizer（加了物理術語提示）。
// 聲音只在記憶體裡轉成文字，不存檔。

@MainActor
final class VoiceInput {
    static let shared = VoiceInput()

    /// 邊講邊出來的字（還會變）
    var onPartial: ((String) -> Void)?
    /// 定稿的一句
    var onFinal: ((String) -> Void)?
    /// 狀態文字（下載模型中、哪個引擎）或錯誤
    var onStatus: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private(set) var running = false
    private(set) var engineName = ""

    private let audio = AVAudioEngine()
    private var tapBox: TapBox?
    // 新的（iPadOS 26）
    private var analyzer: SpeechAnalyzer?
    private var resultsTask: Task<Void, Never>?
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
        guard !running else { return }
        guard await Self.microphoneAllowed() else {
            onError?("沒有麥克風權限。請到「設定 → 筆記 → 麥克風」打開")
            return
        }
        running = true
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            fail("麥克風開不起來：\(error.localizedDescription)")
            return
        }
        if await startAnalyzer() { return }
        if !running { return }                                 // 新的那條路已經回報錯誤了
        await startRecognizer()
    }

    /// 停下來：講到一半的那句也會定稿送出
    func stop() async {
        guard running else { return }
        running = false
        audio.inputNode.removeTap(onBus: 0)
        audio.stop()
        tapBox?.finish()
        if let analyzer = analyzer {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
        }
        await resultsTask?.value
        recognitionTask?.finish()
        cleanUp()
    }

    private func cleanUp() {
        analyzer = nil
        resultsTask = nil
        tapBox = nil
        recognitionTask = nil
        recognizer = nil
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
            cleanUp()
        }
        onError?(message)
    }

    // MARK: 新的：SpeechAnalyzer（iPadOS 26）

    private func startAnalyzer() async -> Bool {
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
        guard running else { return true }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { return false }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer
        let (stream, builder) = AsyncStream<AnalyzerInput>.makeStream()
        resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    if result.isFinal {
                        self?.onFinal?(text)
                    } else {
                        self?.onPartial?(text)
                    }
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
            guard running else {                             // 還在準備就按了完成：麥克風不要再打開（v12.17.69）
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
        engineName = "裝置上的新模型"
        onStatus?("聽寫中（\(engineName)）")
        return true
    }

    // MARK: 舊的：SFSpeechRecognizer

    private func startRecognizer() async {
        guard await Self.speechAllowed() else {
            fail("沒有語音辨識權限。請到「設定 → 筆記 → 語音辨識」打開")
            return
        }
        guard running else { return }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-TW")), recognizer.isAvailable else {
            fail("這台 iPad 現在不能用中文語音辨識")
            return
        }
        self.recognizer = recognizer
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
        engineName = "舊的辨識"
        onStatus?("聽寫中（\(engineName)）")
    }

    /// 舊的辨識器回報（在別的執行緒）：換回主執行緒處理
    fileprivate func handleRecognizer(text: String?, isFinal: Bool, failed: String?) {
        if let text = text {
            if isFinal { onFinal?(text) } else { onPartial?(text) }
        }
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
/// 一行一個：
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

    /// 第一次（或預設詞庫改版）：把預設詞庫合併進使用者的詞庫：不重複、保留他自己加的
    static func ensureDefaults() {
        let d = UserDefaults.standard
        guard d.integer(forKey: defaultsKey) < defaultsVersion else { return }
        guard let url = Bundle.main.url(forResource: "voice_terms", withExtension: "txt"),
              let def = try? String(contentsOf: url, encoding: .utf8) else { return }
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
        return before.count - after.count
    }

    private static func lines() -> [String] {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    /// 「聽錯 → 正確」
    static var fixes: [(String, String)] {
        lines().compactMap { line in
            for sep in ["→", "->", "＝", "="] where line.contains(sep) {
                let parts = line.components(separatedBy: sep)
                guard parts.count >= 2 else { continue }
                let from = parts[0].trimmingCharacters(in: .whitespaces)
                let to = parts[1...].joined(separator: sep).trimmingCharacters(in: .whitespaces)
                return from.isEmpty ? nil : (from, to)
            }
            return nil
        }
    }

    /// 給辨識器的提示：內建的物理詞＋詞庫裡的詞＋改正後的詞
    static var hints: [String] {
        var list = VoiceInput.terms
        for line in lines() where !["→", "->", "＝", "="].contains(where: { line.contains($0) }) {
            list.append(contentsOf: line.components(separatedBy: CharacterSet(charactersIn: "、,，")).map {
                $0.trimmingCharacters(in: .whitespaces)
            }.filter { !$0.isEmpty })
        }
        list.append(contentsOf: fixes.map { $0.1 }.filter { !$0.isEmpty })
        list.append(contentsOf: UserDefaults.standard.stringArray(forKey: "voiceAutoTerms") ?? [])   // 從筆記自動學到的（VoiceLearn）
        var seen = Set<String>()
        return list.filter { seen.insert($0).inserted }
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

/// 詞庫的編輯畫面
struct VoiceWordsSheet: View {
    @State private var text = VoiceWords.text
    @AppStorage(SpokenMath.key) private var mathOn = true
    @AppStorage(VoicePolish.key) private var aiOn = true
    @State private var autoTerms = VoiceLearn.autoTerms
    @State private var showAuto = false
    let close: () -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("AI 整理語音（Apple 智慧：拿掉贅字、改口、術語、數學式）", isOn: $aiOn)
                    .font(.callout)
                if aiOn, let why = VoicePolish.unavailableReason() {
                    Text("現在不能用：\(why)。會改用下面的規則轉換").font(.caption).foregroundStyle(.orange)
                }
                Toggle("數學式自動轉 LaTeX（「x 平方加 y 平方」→ $x^2+y^2$）", isOn: $mathOn)
                    .font(.callout)
                HStack {
                    Button(showAuto ? "收起" : "從筆記自動學到的詞：\(autoTerms.count) 個") { showAuto.toggle() }
                    Spacer()
                    Button("重新掃描") {
                        Task { @MainActor in
                            await VoiceLearn.scanNow()
                            autoTerms = VoiceLearn.autoTerms
                        }
                    }
                    Button("清掉", role: .destructive) { VoiceLearn.clearAuto(); autoTerms = [] }
                }
                .font(.callout)
                if showAuto {
                    ScrollView {
                        Text(autoTerms.isEmpty ? "（還沒有：App 進背景時一天掃一次所有方塊的「中文（英文）」和 Markdown 標題）" : autoTerms.joined(separator: "、"))
                            .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 120)
                }
                Text("一行一個。只寫一個詞：提醒辨識器這個詞常出現。寫「聽錯的 → 正確的」：辨識出來後自動改掉（最確實）。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("例如：\n標準矩陣\n高斯面\n特徵直 → 特徵值\n標準舉陣 → 標準矩陣")
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                TextEditor(text: $text)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color(uiColor: .secondarySystemBackground)))
            }
            .padding(16)
            .navigationTitle("語音詞庫")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: close)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") {
                        VoiceWords.text = text
                        close()
                    }
                }
            }
        }
    }

    /// 開詞庫（語音的黑色膠囊、麥克風長按）
    static func present() {
        var holder: UIViewController?
        let sheet = VoiceWordsSheet(close: { holder?.dismiss(animated: true) })
        let vc = UIHostingController(rootView: sheet)
        vc.modalPresentationStyle = .formSheet
        vc.preferredContentSize = CGSize(width: 520, height: 560)
        holder = vc
        Presenter.present(vc)
    }
}
