import Foundation
import Speech
import AVFoundation

struct Item: Codable { var id: String; var set: String; var ref: String; var terms: [String] }

@main struct Main {
    static let tw = Locale(identifier: "zh-TW")

    static func ensure(_ m: [any SpeechModule], _ name: String) async throws {
        print(name, "模型狀態：", await AssetInventory.status(forModules: m))
        if let r = try await AssetInventory.assetInstallationRequest(supporting: m) {
            print(name, "下載模型…"); try await r.downloadAndInstall(); print(name, "下載好了")
        }
    }
    static func run(_ a: SpeechAnalyzer, _ url: URL, _ hints: [String], _ reader: Task<String, Error>) async throws -> String {
        if !hints.isEmpty {
            let c = AnalysisContext(); c.contextualStrings[.general] = hints
            try await a.setContext(c)
        }
        let file = try AVAudioFile(forReading: url)
        if let last = try await a.analyzeSequence(from: file) { try await a.finalizeAndFinish(through: last) } else { await a.cancelAndFinishNow() }
        return try await reader.value
    }
    static func speech(_ url: URL, hints: [String]) async throws -> String {
        guard let loc = await SpeechTranscriber.supportedLocale(equivalentTo: tw) else { return "（不支援）" }
        let t = SpeechTranscriber(locale: loc, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        let reader = Task { () throws -> String in var s = ""; for try await r in t.results where r.isFinal { s += String(r.text.characters) }; return s }
        return try await run(SpeechAnalyzer(modules: [t]), url, hints, reader)
    }
    static func dictationModule(_ lm: SFSpeechLanguageModel.Configuration?) async -> DictationTranscriber? {
        guard let loc = await DictationTranscriber.supportedLocale(equivalentTo: tw) else { return nil }
        let p = DictationTranscriber.Preset.longDictation
        var h = p.contentHints
        if let lm { h.insert(.customizedLanguage(modelConfiguration: lm)) }
        return DictationTranscriber(locale: loc, contentHints: h, transcriptionOptions: p.transcriptionOptions,
                                    reportingOptions: p.reportingOptions, attributeOptions: p.attributeOptions)
    }
    static func dictation(_ url: URL, hints: [String], lm: SFSpeechLanguageModel.Configuration?) async throws -> String {
        guard let t = await dictationModule(lm) else { return "（不支援）" }
        let reader = Task { () throws -> String in var s = ""; for try await r in t.results where r.isFinal { s += String(r.text.characters) }; return s }
        return try await run(SpeechAnalyzer(modules: [t]), url, hints, reader)
    }
    static func makeLM(_ phrases: [String]) async throws -> SFSpeechLanguageModel.Configuration {
        let data = SFCustomLanguageModelData(locale: Locale(identifier: "zh_TW"), identifier: "com.yuan.noteapp.bench", version: "1.0")
        for p in phrases { data.insert(phraseCount: SFCustomLanguageModelData.PhraseCount(phrase: p, count: 100)) }
        let dir = FileManager.default.temporaryDirectory
        let asset = dir.appendingPathComponent("lm-in.bin")
        try await data.export(to: asset)
        let conf = SFSpeechLanguageModel.Configuration(languageModel: dir.appendingPathComponent("lm-out"), vocabulary: dir.appendingPathComponent("vocab-out"))
        try await SFSpeechLanguageModel.prepareCustomLanguageModel(for: asset, configuration: conf)
        return conf
    }
    static func main() async {
        let dir = URL(fileURLWithPath: CommandLine.arguments[1]), outDir = URL(fileURLWithPath: CommandLine.arguments[2])
        let items = try! JSONDecoder().decode([Item].self, from: Data(contentsOf: dir.appendingPathComponent("items.json")))
        let hints = Array(Set(items.flatMap(\.terms))).sorted()
        let all = (try? String(contentsOfFile: "bench/terms.txt", encoding: .utf8))?.components(separatedBy: "\n").filter { !$0.isEmpty } ?? []
        print("SpeechTranscriber 可以用：", SpeechTranscriber.isAvailable, "；提示詞", hints.count, "；整份詞庫", all.count)
        print("SpeechTranscriber 支援的中文：", await SpeechTranscriber.supportedLocales.map(\.identifier).filter { $0.hasPrefix("zh") || $0.hasPrefix("yue") })
        print("DictationTranscriber 支援的中文：", await DictationTranscriber.supportedLocales.map(\.identifier).filter { $0.hasPrefix("zh") || $0.hasPrefix("yue") })
        print("中文可以自訂發音的音素數：", SFCustomLanguageModelData.supportedPhonemes(locale: Locale(identifier: "zh_TW")).count)
        var speechOK = false, dictOK = false, lm: SFSpeechLanguageModel.Configuration?
        do { if let l = await SpeechTranscriber.supportedLocale(equivalentTo: tw) { try await ensure([SpeechTranscriber(locale: l, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])], "Speech"); speechOK = SpeechTranscriber.isAvailable } } catch { print("Speech 不能用：", error) }
        do { if let m = await dictationModule(nil) { try await ensure([m], "Dictation"); dictOK = true } } catch { print("Dictation 不能用：", error) }
        do { lm = try await makeLM(all + hints); print("自訂語言模型：做好了") } catch { print("自訂語言模型做不出來：", error) }
        var res: [String: [String: String]] = [:]
        func go(_ name: String, _ list: [Item], _ f: @escaping (URL) async throws -> String) async {
            let t0 = Date(); var bad = 0
            for it in list {
                do { res[name, default: [:]][it.id] = try await f(dir.appendingPathComponent(it.id + ".wav")) }
                catch { bad += 1; if bad <= 2 { print(name, it.id, "錯誤：", error) }; if bad > 5 { break } }
            }
            print(name, "跑完", res[name]?.count ?? 0, "句，", String(format: "%.1f", Date().timeIntervalSince(t0)), "秒，錯", bad)
        }
        let ph = items.filter { $0.set == "ph" }
        if speechOK {
            await go("speech", items) { try await speech($0, hints: []) }
            await go("speech+詞庫", ph) { try await speech($0, hints: hints) }
        }
        if dictOK {
            await go("dictation", items) { try await dictation($0, hints: [], lm: nil) }
            await go("dictation+詞庫", ph) { try await dictation($0, hints: hints, lm: nil) }
            if let lm { await go("dictation+自訂模型", ph) { try await dictation($0, hints: [], lm: lm) }
                        await go("dictation+兩個都用", ph) { try await dictation($0, hints: hints, lm: lm) } }
        }
        for (k, v) in res { try! JSONEncoder().encode(v).write(to: outDir.appendingPathComponent("hyp-\(k).json")) }
    }
}
