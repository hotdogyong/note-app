import AVFoundation
import Foundation
// voicecli <模型> <斷句模型> <app 資料夾> <聲音資料夾> <輸出.json> <第幾份> <共幾份> <組別,組別>：跟 App 走一樣的流程
setvbuf(stdout, nil, _IOLBF, 0)
let a = CommandLine.arguments
let app = URL(fileURLWithPath: a[3]), audio = URL(fileURLWithPath: a[4])
struct Item: Codable { var id: String; var set: String; var ref: String }
let sets = Set(a[8].split(separator: ",").map(String.init)), k = Int(a[6])!, n = Int(a[7])!
let items = try JSONDecoder().decode([Item].self, from: Data(contentsOf: audio.appendingPathComponent("items.json"))).filter { sets.contains($0.set) }
let lines = try String(contentsOf: app.appendingPathComponent("tools/voice_terms.txt"), encoding: .utf8).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
let fixes = lines.filter { $0.contains("→") }.map { l -> (String, String) in let p = l.components(separatedBy: "→"); return (p[0].trimmingCharacters(in: .whitespaces), p[1].trimmingCharacters(in: .whitespaces)) }
let src = try String(contentsOf: app.appendingPathComponent("Sources/VoiceInput.swift"), encoding: .utf8)
let block = src.components(separatedBy: "static let terms = [")[1].components(separatedBy: "]")[0]
let english = block.components(separatedBy: "\"").enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
let words = english + lines.filter { !$0.contains("→") } + fixes.map(\.1) + VoiceGlossary.parse(app.appendingPathComponent("tools/voice_glossary.txt"))
let pick = VoicePick(words: words)
let engine = VoiceEngine(table: HantTable(url: app.appendingPathComponent("tools/s2t.txt")))
let recent = (ProcessInfo.processInfo.environment["RECENT"] ?? "").split(separator: "|").map(String.init)      // 試：一開始就給的詞
let cpu = ProcessInfo.processInfo.environment["CPU"] == "1"
let t0 = Date()
let backend = try await engine.load(a[1], cpu: cpu)
print("載入 \(backend)", String(format: "%.1f 秒", Date().timeIntervalSince(t0)))
func read(_ u: URL) throws -> [Float] {
    let f = try AVAudioFile(forReading: u)
    let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
    try f.read(into: b)
    precondition(f.processingFormat.sampleRate == 16000)
    return Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
}
var out: [String: String] = [:]
var total = 0.0, cost = 0, twice = 0, count = 0
for (i, item) in items.enumerated() where i % n == k {
    let pcm = try read(audio.appendingPathComponent(item.id + ".wav")) + [Float](repeating: 0, count: 16000)
    let s = try VoiceSplitter(modelPath: a[2])
    var clips: [VoiceClip] = []
    var at = 0
    while at < pcm.count { let e = min(at + 1365, pcm.count); clips += try s.feed(Array(pcm[at ..< e])); at = e }
    clips += s.finish()
    var parts: [String] = []
    for c in clips {
        let h = try await engine.hear(c, pick: pick, recent: recent)
        total += c.seconds; cost += h.ms; count += 1
        if h.second != nil { twice += 1 }
        if h.text.isEmpty { continue }
        parts.append(h.text)
        print(item.id, String(format: "%.1f秒", c.seconds), "\(h.ms)ms", h.first, h.second.map { "｜再聽（\(h.words.joined(separator: "、"))）\($0)" } ?? "")
    }
    var t = parts.map { $0.hasSuffix("。") ? String($0.dropLast()) : $0 }.joined(separator: "，")
    for (x, y) in fixes { t = t.replacingOccurrences(of: x, with: y) }
    if clips.count != 1 { print("  ", item.id, "切成", clips.count, "段") }
    out[item.id] = t
}
print("共 \(count) 段、聲音 \(Int(total)) 秒、花 \(cost / 1000) 秒、平均一段 \(cost / max(count, 1)) ms、再聽一次的 \(twice) 段")
try JSONEncoder().encode(out).write(to: URL(fileURLWithPath: a[5]))
