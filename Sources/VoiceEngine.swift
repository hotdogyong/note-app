import Foundation
import os
import TranscribeCpp

// VoiceEngine.swift（v12.17.70，使用者：語音輸入效果太爛，直接換掉）
// 新的語音引擎，整個在 iPad 上跑、不用網路、不存錄音：
// ① VoiceSplitter：聽麥克風，判斷一句話從哪裡開始、到哪裡講完（Silero 小模型，1.2 MB，包在 App 裡）
// ② VoiceEngine：一句一句交給 Qwen3-ASR 台灣國語微調版（模型檔另外下載，VoiceModels.swift）
// ③ 聽完轉繁體、同音字改回術語；有「聽起來像某個術語」的地方，帶著那幾個詞再聽一次（VoiceText.swift）
// 這個檔案只用 Foundation 和 transcribe.cpp，可以在雲端的 Mac 上單獨編成指令測準確度。

/// 講完的一段（16 kHz、單聲道）
struct VoiceClip: Sendable {
    var pcm: [Float]
    var seconds: Double { Double(pcm.count) / 16000 }
}

/// 聽完一段的結果
struct VoiceHeard: Sendable {
    var text = ""                    // 轉好繁體、改好同音字的
    var first = ""                   // 第一次聽到的原文
    var second: String?              // 再聽一次的原文
    var words: [String] = []         // 再聽一次時給的詞
    var seconds = 0.0                // 聲音多長
    var ms = 0                       // 花了多久
}

enum VoiceEngineError: LocalizedError {
    case notLoaded, stopped
    var errorDescription: String? {
        switch self {
        case .notLoaded: return "語音模型還沒載入"
        case .stopped: return "停止了"
        }
    }
}

// MARK: - 斷句

/// 一格 32 毫秒，小模型給「這一格有沒有人在講話」的機率；停頓夠久就算講完一句。
/// 只能在同一條佇列上用
final class VoiceSplitter: @unchecked Sendable {
    private static let frame = 512
    private static let lead = 5600                   // 開頭多留 0.35 秒，第一個字才不會被切掉
    private static let tail = 4000                   // 結尾多留 0.25 秒
    private static let least = 6                     // 有聲音的不到 0.2 秒：咳嗽、碰到桌子，不要
    private static let most = 24 * 16000             // 一口氣講超過 24 秒：找最安靜的地方切

    private let vad: VadSession
    private let pause: Int                           // 安靜幾格算講完
    private var buffer: [Float] = []
    private var base = 0                             // buffer[0] 是第幾個取樣
    private var next = 0                             // 下一格的編號
    private(set) var speaking = false
    private var start = 0
    private var voiced = 0, silent = 0, onset = 0
    private var probs: [Float] = []
    private var peak: Float = 0

    init(modelPath: String, pause seconds: Double = 0.75) throws {
        vad = try Model(path: modelPath, options: ModelOptions(backend: .cpu)).vadSession(threads: 1)
        pause = Int((seconds * 16000 / Double(Self.frame)).rounded(.up))
    }

    func feed(_ pcm: [Float]) throws -> [VoiceClip] {
        guard !pcm.isEmpty else { return [] }
        buffer.append(contentsOf: pcm)
        // 離得遠、講得小聲：放大再給它判斷（量到音量是平常的 2% 時，不放大會漏掉一半）。只有判斷用放大的，模型聽原本的
        peak = max(pcm.reduce(0) { max($0, abs($1)) }, peak * pow(0.5, Float(pcm.count) / 48000))      // 每 3 秒減半
        let gain = min(max(0.3 / max(peak, 0.0001), 1), 20)
        return try vad.streamFeed(gain > 1.01 ? pcm.map { $0 * gain } : pcm).probs.compactMap { step($0) }
    }

    /// 不再有聲音了：講到一半的也算一句
    func finish() -> [VoiceClip] {
        var out = ((try? vad.streamFlush())?.probs ?? []).compactMap { step($0) }
        if speaking, voiced >= Self.least { out.append(clip(to: base + buffer.count)) }
        buffer = []; base = 0; next = 0; speaking = false; onset = 0; probs = []
        return out
    }

    /// 換方塊了（v12.17.80）：講到一半的到這裡算一句，後面的重新開始
    func breakHere() -> VoiceClip? {
        guard speaking else { return nil }
        let done = voiced >= Self.least ? clip(to: base + buffer.count) : nil
        base += buffer.count
        buffer = []
        speaking = false; onset = 0; silent = 0; voiced = 0; probs = []
        return done
    }

    private func step(_ p: Float) -> VoiceClip? {
        let f = next
        next += 1
        let here = (f + 1) * Self.frame              // 看到第幾個取樣
        if !speaking {
            onset = p >= 0.5 ? onset + 1 : 0
            guard onset >= 2 else {
                trim(before: here - Self.lead - 2 * Self.frame)
                return nil
            }
            speaking = true
            start = max(base, here - 2 * Self.frame - Self.lead)
            voiced = onset; silent = 0; probs = []
            return nil
        }
        probs.append(p)
        if p >= 0.5 { voiced += 1 }
        silent = p >= 0.35 ? 0 : silent + 1
        if silent >= pause {
            let done = voiced >= Self.least ? clip(to: here - silent * Self.frame + Self.tail) : nil
            speaking = false; onset = 0
            trim(before: here - Self.lead)
            return done
        }
        if here - start >= Self.most {
            // 最後 6 秒裡最安靜的地方
            let from = max(1, probs.count - 187)
            var cut = probs.count - 1, low = Float.infinity
            for i in from ..< max(from + 1, probs.count - 1) {
                let v = probs[i - 1] + probs[i] + probs[min(i + 1, probs.count - 1)]
                if v <= low { low = v; cut = i }
            }
            let at = here - (probs.count - 1 - cut) * Self.frame - Self.frame / 2
            let done = clip(to: at)
            start = at
            probs.removeFirst(cut + 1)
            voiced = probs.filter { $0 >= 0.5 }.count
            trim(before: at)
            return done
        }
        return nil
    }

    private func clip(to end: Int) -> VoiceClip {
        let a = max(0, start - base), b = min(buffer.count, end - base)
        return VoiceClip(pcm: a < b ? Array(buffer[a ..< b]) : [])
    }

    private func trim(before sample: Int) {
        let n = min(sample - base, buffer.count)
        guard n > 4096 else { return }               // 累積一點再一起丟
        buffer.removeFirst(n)
        base += n
    }
}

// MARK: - 語音模型

final class VoiceEngine: @unchecked Sendable {
    static let shared = VoiceEngine()

    // 下面這些只在 queue 上碰
    private let queue = DispatchQueue(label: "voice.engine", qos: .userInitiated)
    private var model: Model?
    private var session: Session?
    private var loaded = ""
    private var source: (path: String, cpu: Bool)?

    private struct State { var paused = false; var cancelled = false; var backend = ""; var last = Date() }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let token = CancellationToken()
    private let table: HantTable

    init(table: HantTable = .shared) { self.table = table }

    /// 現在用什麼跑（metal＝顯示卡、cpu）；空的＝還沒載入
    var backend: String { state.withLock { $0.backend } }

    // MARK: 載入、放掉

    /// 載入模型並先空跑一次（把模型從儲存空間讀進來、準備顯示卡），第一句才不會特別慢
    func load(_ path: String, cpu: Bool = false) async throws -> String {
        try await withCheckedThrowingContinuation { c in
            queue.async { c.resume(with: Result { try self.open(path, cpu: cpu) }) }
        }
    }

    private func open(_ path: String, cpu: Bool) throws -> String {
        let key = path + (cpu ? "#cpu" : "")
        if loaded == key, session != nil {
            state.withLock { $0.last = Date() }                  // 又開始用了：上次排的「三分鐘後放掉」不算
            return backend
        }
        close()
        source = (path, cpu)
        let m = try Model(path: path, options: ModelOptions(backend: cpu ? .cpuAccel : .auto))
        let s = try m.session()
        s.setCancellationToken(token)
        model = m; session = s
        do {
            _ = try run([Float](repeating: 0, count: 16000), [])
        } catch {
            close()
            throw error
        }
        loaded = key
        let name = m.backend
        state.withLock { $0.backend = name; $0.last = Date() }
        return name
    }

    private func close() {
        session = nil
        model = nil
        loaded = ""
        state.withLock { $0.backend = "" }
    }

    /// 沒在用了就放掉（模型很大）。after：過這麼多秒還沒再用到才放
    func release(after seconds: Double = 0) {
        let asked = Date()
        queue.asyncAfter(deadline: .now() + seconds) {
            if seconds > 0, self.state.withLock({ $0.last }) > asked { return }
            self.close()
        }
    }

    // MARK: 退到背景、取消

    /// App 退到背景時不能再用顯示卡（系統會讓它出錯）：正在聽的先停，回來再從頭聽那一句
    func pause() {
        state.withLock { $0.paused = true }
        token.cancel()
    }

    func resume() {
        state.withLock { $0.paused = false; $0.cancelled = false }
        token.reset()
    }

    /// 不要了：還沒聽的都丟掉
    func cancel() {
        state.withLock { $0.cancelled = true; $0.paused = false }
        token.cancel()
    }

    // MARK: 聽一句

    func hear(_ clip: VoiceClip, pick: VoicePick? = nil, recent: [String] = []) async throws -> VoiceHeard {
        try await withCheckedThrowingContinuation { c in
            queue.async {
                c.resume(with: Result {
                    do {
                        return try self.work(clip, pick, recent)
                    } catch VoiceEngineError.stopped {
                        throw VoiceEngineError.stopped
                    } catch {
                        // 顯示卡出過一次錯（例如剛好退到背景）之後就一直是壞的：整個重新載入，這一句再聽一次
                        guard let from = self.source else { throw error }
                        self.close()
                        _ = try self.open(from.path, cpu: from.cpu)
                        return try self.work(clip, pick, recent)
                    }
                })
            }
        }
    }

    private func work(_ clip: VoiceClip, _ pick: VoicePick?, _ recent: [String]) throws -> VoiceHeard {
        let t0 = Date()
        var h = VoiceHeard()
        h.seconds = clip.seconds
        let given = pick?.first(recent: recent) ?? []
        var raw = try run(clip.pcm, given)
        if !given.isEmpty, Self.echo(raw, given) || !Self.plausible(raw, clip.seconds) { raw = try run(clip.pcm, []) }
        guard Self.plausible(raw, clip.seconds) else { raw = ""; h.ms = Self.ms(t0); return h }
        h.first = raw
        var text = table.convert(raw)
        if let pick = pick, !text.isEmpty {
            text = pick.repair(text)
            let more = pick.second(heard: text)
            if !more.isEmpty, clip.seconds <= 20 {
                let again = try run(clip.pcm, more)
                h.words = more
                h.second = again
                if Self.plausible(again, clip.seconds), !Self.echo(again, more), !again.isEmpty {
                    let other = pick.repair(table.convert(again))
                    // 數學式不能一個字一個字混著用（會缺半邊括號）：整句二選一
                    text = VoicePick.spokenMath(text) ? SpokenMath.better(text, other) : pick.merge(first: text, second: other)
                }
            }
        }
        h.text = text
        h.ms = Self.ms(t0)
        state.withLock { $0.last = Date() }
        return h
    }

    private func run(_ pcm: [Float], _ words: [String]) throws -> String {
        guard let session = session else { throw VoiceEngineError.notLoaded }
        while true {
            while state.withLock({ $0.paused }) { Thread.sleep(forTimeInterval: 0.1) }
            if state.withLock({ $0.cancelled }) { throw VoiceEngineError.stopped }
            do {
                return Self.tidy(try session.run(pcm, options: RunOptions(vocabulary: words)).text)
            } catch let e as TranscribeError {
                if case .aborted = e {
                    if state.withLock({ $0.cancelled }) { throw VoiceEngineError.stopped }
                    continue                               // 剛剛退到背景：回來再聽一次
                }
                if e.isTruncated, let part = e.partial { return Self.tidy(part.text) }
                throw e
            }
        }
    }

    private static func ms(_ t: Date) -> Int { Int(Date().timeIntervalSince(t) * 1000) }

    /// 模型自己的記號拿掉；只有標點的當作沒聽到
    static func tidy(_ s: String) -> String {
        var t = s
        for mark in ["<asr_text>", "</asr_text>", "《", "》"] { t = t.replacingOccurrences(of: mark, with: "") }
        while let a = t.range(of: "<|"), let b = t.range(of: "|>", range: a.upperBound ..< t.endIndex) { t.removeSubrange(a.lowerBound ..< b.upperBound) }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.contains { $0.isLetter || $0.isNumber } ? t : ""
    }

    /// 字數不可能這麼多（一秒頂多講八九個字）＝模型自己編的
    static func plausible(_ s: String, _ seconds: Double) -> Bool { Double(s.count) <= seconds * 16 + 12 }

    /// 把給它的詞念了一遍
    static func echo(_ s: String, _ words: [String]) -> Bool {
        let low = s.lowercased()
        let hit = words.filter { low.contains($0.lowercased()) }
        guard hit.count >= 4 else { return false }
        return Double(hit.reduce(0) { $0 + $1.count }) > Double(s.filter { $0.isLetter || $0.isNumber }.count) * 0.8
    }
}
