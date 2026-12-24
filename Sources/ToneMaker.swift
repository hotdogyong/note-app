import AVFoundation
import Foundation

// ToneMaker.swift（v12.17.74）：做提示音。不用 UIKit，可以在 Mac 上單獨編譯測試。
// iPad 的通知只能放 30 秒以內、沒壓縮的聲音檔（放在 Library/Sounds），所以選來的音檔、影片都先轉成 WAV。

struct ToneProblem: Error, Sendable {
    let message: String
}

enum ToneMaker {
    static let rate = 44100.0
    /// 通知的聲音超過 30 秒，系統會改放預設的
    static let longest = 29.5

    /// 讀音檔或影片的聲音（最多前 10 分鐘），轉成單聲道
    static func read(_ url: URL) async throws -> [Int16] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw ToneProblem(message: "這個檔案裡沒有聲音") }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        guard reader.canAdd(output) else { throw ToneProblem(message: "這種聲音讀不出來") }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: 600, preferredTimescale: 600))
        guard reader.startReading() else { throw ToneProblem(message: "讀不出來，檔案可能有版權保護") }
        var samples: [Int16] = []
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let bytes = CMBlockBufferGetDataLength(block) / 2 * 2
            guard bytes > 0 else { continue }
            let old = samples.count
            samples.append(contentsOf: repeatElement(0, count: bytes / 2))
            samples.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return }
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: base + old * 2)
            }
        }
        guard reader.status != .failed else { throw ToneProblem(message: "讀不出來，檔案可能壞了或有版權保護") }
        guard samples.contains(where: { abs(Int($0)) > 60 }) else { throw ToneProblem(message: "這個檔案是靜音的") }
        return samples
    }

    /// 剪一段出來：太小聲的放大一點，頭尾淡入淡出（不然會有「啪」一聲）
    static func cut(_ samples: [Int16], from: Double, seconds: Double) -> [Int16] {
        let start = min(max(Int(from * rate), 0), samples.count)
        let end = min(start + Int(min(max(seconds, 0.1), longest) * rate), samples.count)
        guard end > start else { return [] }
        let part = samples[start ..< end]
        let peak = part.reduce(1) { max($0, abs(Int($1))) }
        let gain = min(29000.0 / Double(peak), 8)
        let fade = min(Int(rate * 0.008), part.count / 2)
        return part.enumerated().map { i, s in
            let edge = fade > 0 ? min(Double(min(i, part.count - 1 - i)) / Double(fade), 1) : 1
            return Int16(max(min(Double(s) * gain * edge, 32767), -32768))
        }
    }

    /// 畫波形用：分成幾格，每格最大聲多少（0～1）
    static func bars(_ samples: [Int16], _ count: Int) -> [Double] {
        guard !samples.isEmpty, count > 0 else { return [] }
        let top = Double(samples.reduce(1) { max($0, abs(Int($1))) })
        return (0 ..< count).map { i in
            let a = samples.count * i / count, b = max(samples.count * (i + 1) / count, a + 1)
            return Double(samples[a ..< min(b, samples.count)].reduce(0) { max($0, abs(Int($1))) }) / top
        }
    }

    static func wav(_ samples: [Int16]) -> Data {
        var data = Data()
        func text(_ s: String) { data.append(contentsOf: s.utf8) }
        func number<T: FixedWidthInteger>(_ n: T) { withUnsafeBytes(of: n.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        text("RIFF"); number(36 + bytes); text("WAVEfmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(rate)); number(UInt32(rate) * 2); number(UInt16(2)); number(UInt16(16)); text("data"); number(bytes)
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    // MARK: 內附的幾種（用算的，不是別人的音檔）

    static let builtIn: [(id: String, name: String)] = [("chime", "輕鈴"), ("wood", "木琴"), ("bubble", "泡泡"), ("alarm", "鬧鐘（比較吵）")]

    static func make(_ id: String) -> [Int16] {
        /// 一個音：幾秒開始、頻率、多久變小聲、泛音（倍數、大小）
        func mix(_ long: Double, _ notes: [(at: Double, hz: Double, fall: Double, parts: [(Double, Double)])]) -> [Int16] {
            var sound = [Double](repeating: 0, count: Int(long * rate))
            for n in notes {
                for i in Int(n.at * rate) ..< sound.count {
                    let t = Double(i) / rate - n.at
                    let rise = min(t / 0.004, 1)
                    for (k, size) in n.parts { sound[i] += sin(2 * .pi * n.hz * k * t) * size * exp(-t / n.fall * k.squareRoot()) * rise }
                }
            }
            let peak = sound.reduce(0.001) { max($0, abs($1)) }
            let out = sound.map { Int16($0 / peak * 26000) }
            return cut(out, from: 0, seconds: long)
        }
        let bell: [(Double, Double)] = [(1, 1), (2.0, 0.55), (2.76, 0.32), (5.4, 0.14)]
        let wood: [(Double, Double)] = [(1, 1), (3.93, 0.28), (9.2, 0.07)]
        switch id {
        case "wood":
            return mix(1.5, [523.25, 659.25, 783.99, 1046.5].enumerated().map { (at: Double($0) * 0.14, hz: $1, fall: 0.22, parts: wood) })
        case "bubble":
            var out: [Double] = []
            for (from, to) in [(420.0, 900.0), (520.0, 1200.0), (680.0, 1500.0)] {
                var turn = 0.0
                let n = Int(0.13 * rate)
                for i in 0 ..< n {
                    let x = Double(i) / Double(n)
                    turn += 2 * .pi * (from + (to - from) * x * x) / rate
                    out.append(sin(turn) * sin(.pi * x))
                }
                out += [Double](repeating: 0, count: Int(0.05 * rate))
            }
            return out.map { Int16($0 * 26000) }
        case "alarm":
            return mix(3.2, (0 ..< 4).flatMap { r in (0 ..< 3).map { (at: Double(r) * 0.8 + Double($0) * 0.16, hz: 1318.5, fall: 0.09, parts: [(1, 1), (2, 0.5), (3, 0.35)]) } })
        default:
            return mix(2.6, [(at: 0, hz: 880, fall: 0.8, parts: bell), (at: 0.22, hz: 1174.66, fall: 0.9, parts: bell)])
        }
    }
}
