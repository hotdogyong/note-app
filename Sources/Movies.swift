import AVFoundation
import CryptoKit
import UIKit

// Movies.swift（v12.17.80，使用者：白板可以放自己的影片檔）：影片檔放哪裡、讀資料、壓小、畫卡片。
// ・卡片就是一張圖（ImageBox，url = "video:<編號>.<副檔名>"），跟 YouTube 卡片一樣點了開浮動視窗（MoviePanel.swift）。
//   時間戳記是文字方塊，url 後面多 "?t=秒"。
// ・影片檔放在 App 自己的地方（Application Support/影片），不在「我的 iPad／筆記軟體」裡：
//   每天的備份是整個資料夾壓成 zip、雲端留 7 份，影片放在裡面就會重複傳 7 次。影片另外一部只傳一次（MovieCloud.swift）。
//   整份還原也只換筆記的資料夾，影片不會被動到。
// ・編號＝整個檔案內容的雜湊：同一部放很多次只存一份；從雲端抓回來也用它核對有沒有壞。
// ・名稱、長度另外存一個小檔（_App資料/影片/<編號>.json），跟著備份走：影片不在這台 iPad 時還知道是哪一部。
// ・刪掉卡片不會刪影片（上一步、歷史版本、別本可能還在用）；要省空間到 設定 → 影片。

struct MovieInfo: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var ext: String
    var name: String
    var seconds: Double
    var width: Double
    var height: Double
    var bytes: Int64
    var added = Date()

    var file: String { id + "." + ext }
    var link: String { Movies.prefix + file }
    /// 寬比高；怪的數字當作 16:9
    var ratio: Double { width > 0 && height > 0 ? min(max(width / height, 0.3), 4) : 16.0 / 9 }
}

struct MovieProblem: Error, Sendable { let message: String }

enum Movies {
    static let prefix = "video:"
    /// 放進影片之後，iPad 至少要剩這麼多
    static let spare: Int64 = 500_000_000

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("影片", isDirectory: true)
    }
    static var notes: URL { Store.systemDir.appendingPathComponent("影片", isDirectory: true) }

    // MARK: 連結

    static func parse(_ url: String?) -> (id: String, ext: String, at: Int?)? {
        guard let url = url, url.hasPrefix(prefix) else { return nil }
        let parts = url.dropFirst(prefix.count).components(separatedBy: "?t=")
        let name = parts[0].split(separator: ".", maxSplits: 1).map(String.init)
        guard name.count == 2, HTMLCard.isID(name[0]), !name[1].isEmpty, name[1].allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return (name[0], name[1], parts.count > 1 ? Int(parts[1]) : nil)
    }

    static func isMovie(_ url: URL) -> Bool {
        ["mp4", "mov", "m4v", "avi", "mkv", "webm", "mpg", "mpeg", "3gp", "wmv", "flv", "ts"].contains(url.pathExtension.lowercased())
    }

    // MARK: 存、讀

    /// 這台 iPad 上有沒有；沒有回 nil
    static func local(_ id: String, _ ext: String) -> URL? {
        let url = folder.appendingPathComponent(id + "." + ext)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func info(_ id: String) -> MovieInfo? {
        for dir in [notes, folder] {
            if let d = try? Data(contentsOf: dir.appendingPathComponent(id + ".json")), let i = try? JSONDecoder().decode(MovieInfo.self, from: d) { return i }
        }
        return nil
    }

    static func saveInfo(_ i: MovieInfo) throws {
        let data = try JSONEncoder().encode(i)
        for dir in [folder, notes] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: dir.appendingPathComponent(i.id + ".json"), options: .atomic)
        }
    }

    /// 放過的影片，新的在前面（檔案不在這台 iPad 的也算）
    static func all() -> [MovieInfo] {
        var ids = Set<String>()
        for dir in [notes, folder] {
            for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "json" {
                ids.insert(f.deletingPathExtension().lastPathComponent)
            }
        }
        return ids.compactMap { info($0) }.sorted { $0.added > $1.added }
    }

    static func prepareFolder() throws {
        var dir = folder
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var v = URLResourceValues()
        v.isExcludedFromBackup = true                          // 不要跟著 iPad 的 iCloud 備份走（使用者的 iCloud 滿了）
        try? dir.setResourceValues(v)
    }

    /// 整個檔的雜湊（幾 GB 也只用幾 MB 記憶體）
    static func hash(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var sha = SHA256()
        while try autoreleasepool(invoking: { () throws -> Bool in
            guard let d = try file.read(upToCount: 4 << 20), !d.isEmpty else { return false }
            sha.update(data: d)
            return true
        }) { try Task.checkCancellation() }
        return sha.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static func size(_ url: URL) -> Int64 { Int64((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0) }

    /// 把準備好的檔案收進來（搬過去，不是複製）
    /// fresh：檔案是這次才放進來的；first：以前連名稱都沒有記過
    static func keep(_ url: URL, name: String, _ p: MovieProbe) throws -> (info: MovieInfo, fresh: Bool, first: Bool) {
        let bytes = size(url), id = try hash(url), ext = url.pathExtension.lowercased()
        try prepareFolder()
        // 同一部以前放過（檔案還在）：用原本那一份
        let old = info(id)
        if let old = old, local(old.id, old.ext) != nil {
            try? FileManager.default.removeItem(at: url)
            return (old, false, false)
        }
        let i = MovieInfo(id: id, ext: ext, name: name, seconds: p.seconds, width: p.width, height: p.height, bytes: bytes)
        let to = folder.appendingPathComponent(i.file)
        try? FileManager.default.removeItem(at: to)
        try FileManager.default.moveItem(at: url, to: to)
        do { try saveInfo(i) } catch {
            try? FileManager.default.removeItem(at: to)
            throw error
        }
        return (i, true, old == nil)
    }

    // MARK: 看裡面是什麼

    static func probe(_ url: URL) async throws -> MovieProbe {
        let asset = AVURLAsset(url: url)
        do {
            let (playable, length) = try await asset.load(.isPlayable, .duration)
            guard playable, let track = try await asset.loadTracks(withMediaType: .video).first else { throw MovieProblem(message: "") }
            let (raw, turn) = try await track.load(.naturalSize, .preferredTransform)
            let shown = CGRect(origin: .zero, size: raw).applying(turn)
            var date: Date?
            if let item = try? await asset.load(.creationDate) { date = try? await item.load(.dateValue) }
            return MovieProbe(seconds: length.seconds.isFinite ? length.seconds : 0, width: abs(shown.width), height: abs(shown.height), date: date)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MovieProblem(message: "iPad 播不了這種影片（常見的是 mkv、avi、wmv），要先在電腦上轉成 mp4")
        }
    }

    /// 某一秒的畫面
    static func still(_ url: URL, at seconds: Double, side: CGFloat = 1280) async -> UIImage? {
        let maker = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        maker.appliesPreferredTrackTransform = true
        maker.maximumSize = CGSize(width: side, height: side)
        guard let got = try? await maker.image(at: CMTime(seconds: seconds, preferredTimescale: 600)) else { return nil }
        return UIImage(cgImage: got.image)
    }

    /// 卡片用哪一秒：太前面常常是黑的
    static func posterTime(_ seconds: Double) -> Double { min(max(seconds * 0.1, min(1, seconds / 2)), 60) }

    // MARK: 卡片的圖

    /// 上面是影片的畫面（照影片的比例），下面深色一條寫名稱；右下角寫多長
    @MainActor
    static func cardImage(_ info: MovieInfo, still: UIImage?) -> UIImage {
        // 直的影片：卡片跟著窄，兩邊不留黑邊
        let w = min(max(760 * CGFloat(info.ratio), 400), 640).rounded(), videoH = min(max(w / info.ratio, 270), 760).rounded(), barH: CGFloat = 72
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: w, height: videoH + barH), format: format).image { ctx in
            let cg = ctx.cgContext, area = CGRect(x: 0, y: 0, width: w, height: videoH)
            UIColor.black.setFill()
            cg.fill(area)
            if let s = still {
                let k = min(w / s.size.width, videoH / s.size.height)
                let size = CGSize(width: s.size.width * k, height: s.size.height * k)
                s.draw(in: CGRect(x: (w - size.width) / 2, y: (videoH - size.height) / 2, width: size.width, height: size.height))
            }
            UIColor(white: 0.12, alpha: 1).setFill()
            cg.fill(CGRect(x: 0, y: videoH, width: w, height: barH))
            // 播放鈕
            let middle = CGPoint(x: area.midX, y: area.midY)
            UIColor(white: 0, alpha: 0.55).setFill()
            UIBezierPath(ovalIn: CGRect(x: middle.x - 42, y: middle.y - 42, width: 84, height: 84)).fill()
            let tri = UIBezierPath()
            tri.move(to: CGPoint(x: middle.x - 12, y: middle.y - 19))
            tri.addLine(to: CGPoint(x: middle.x + 21, y: middle.y))
            tri.addLine(to: CGPoint(x: middle.x - 12, y: middle.y + 19))
            tri.close()
            UIColor.white.setFill()
            tri.fill()
            // 多長
            let time = YouTube.timeText(Int(info.seconds.rounded())) as NSString
            let small: [NSAttributedString.Key: Any] = [.font: UIFont.monospacedDigitSystemFont(ofSize: 22, weight: .semibold), .foregroundColor: UIColor.white]
            let t = time.size(withAttributes: small)
            let chip = CGRect(x: w - t.width - 32, y: videoH - t.height - 20, width: t.width + 18, height: t.height + 8)
            UIColor(white: 0, alpha: 0.7).setFill()
            UIBezierPath(roundedRect: chip, cornerRadius: 8).fill()
            time.draw(at: CGPoint(x: chip.minX + 9, y: chip.minY + 4), withAttributes: small)
            // 名稱
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail
            (info.name as NSString).draw(with: CGRect(x: 20, y: videoH + 19, width: w - 40, height: 36), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                         attributes: [.font: UIFont.systemFont(ofSize: 27, weight: .semibold), .foregroundColor: UIColor.white, .paragraphStyle: para], context: nil)
        }
    }

    /// 相機錄的檔名（IMG_1234）看不出是什麼：改成日期
    static func title(_ file: String, date: Date?) -> String {
        let base = (file as NSString).deletingPathExtension.trimmingCharacters(in: .whitespaces)
        let plain = base.isEmpty || base.range(of: "^(IMG|MOV|VID|DSC|RPReplay|FullSizeRender|[0-9A-F]{8}-)[-_0-9A-Za-z() ]*$", options: .regularExpression) != nil
        guard plain else { return base }
        guard let d = date else { return "影片" }
        return d.formatted(.dateTime.year().month(.defaultDigits).day().hour(.twoDigits(amPM: .omitted)).minute().locale(Locale(identifier: "zh_TW"))) + " 的影片"
    }
}

struct MovieProbe: Sendable {
    var seconds: Double
    var width: Double
    var height: Double
    var date: Date?
}

// MARK: - 壓小

/// 重新壓一份比較小的（HEVC，一秒最多 30 格）。自己讀、自己寫，才能決定壓到多大；系統現成的「720p」反而常常比原本還大
enum MovieSqueezer {
    struct Plan: Hashable, Sendable {
        var side: Double              // 長的那一邊最多幾點
        var bits: Int                 // 畫面一秒幾個位元
        var name: String
        func bytes(_ seconds: Double) -> Int64 { Int64(seconds * Double(bits + 96_000) / 8) }
    }
    static let clear = Plan(side: 1920, bits: 2_800_000, name: "壓小，字還要看得清楚（1080p）")
    static let small = Plan(side: 1280, bits: 1_400_000, name: "壓到最小（720p）")

    /// 值得問的：原本超過 150 MB，而且壓了至少少三成
    static func plans(_ p: MovieProbe, bytes: Int64) -> [Plan] {
        guard bytes > 150_000_000 else { return [] }
        return [clear, small].filter { Double($0.bytes(p.seconds)) < Double(bytes) * 0.7 && ($0 == small || max(p.width, p.height) > small.side) }
    }

    static func run(_ from: URL, to: URL, plan: Plan, progress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: from)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw MovieProblem(message: "裡面沒有畫面") }
        let sound = try await asset.loadTracks(withMediaType: .audio).first
        let length = try await asset.load(.duration).seconds
        // 轉正、HDR 換成一般的顏色，都交給它
        let look = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: asset)
        look.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        look.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        look.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        let slow = CMTime(value: 1, timescale: 30)
        if look.frameDuration < slow { look.frameDuration = slow }
        let work = try Work(asset: asset, video: video, sound: sound, look: look, to: to, plan: plan, length: length, progress: progress)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                DispatchQueue(label: "movie.squeeze", qos: .userInitiated).async { work.run(c) }
            }
        } onCancel: { work.stop() }
    }

    /// 全部在同一條執行緒上做；別的執行緒只會叫 stop
    private final class Work: @unchecked Sendable {
        private let reader: AVAssetReader, writer: AVAssetWriter
        private var pipes: [(from: AVAssetReaderOutput, to: AVAssetWriterInput, done: Bool)] = []
        private let to: URL, length: Double, progress: @Sendable (Double) -> Void
        private let lock = NSLock()
        private var stopped = false

        init(asset: AVAsset, video: AVAssetTrack, sound: AVAssetTrack?, look: AVVideoComposition, to: URL, plan: Plan, length: Double,
             progress: @escaping @Sendable (Double) -> Void) throws {
            self.to = to
            self.length = length
            self.progress = progress
            try? FileManager.default.removeItem(at: to)
            reader = try AVAssetReader(asset: asset)
            writer = try AVAssetWriter(outputURL: to, fileType: .mp4)
            writer.shouldOptimizeForNetworkUse = true
            let size = look.renderSize, k = min(1, plan.side / max(size.width, size.height, 1))
            func even(_ x: Double) -> Int { max(2, Int((x * k / 2).rounded()) * 2) }
            func settings(_ codec: AVVideoCodecType, _ bits: Int) -> [String: Any] {
                [AVVideoCodecKey: codec, AVVideoWidthKey: even(size.width), AVVideoHeightKey: even(size.height),
                 AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
                 AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                             AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                             AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
                 AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bits, AVVideoMaxKeyFrameIntervalDurationKey: 3,
                                                   AVVideoExpectedSourceFrameRateKey: 30]]
            }
            var out = settings(.hevc, plan.bits)
            if !writer.canApply(outputSettings: out, forMediaType: .video) { out = settings(.h264, plan.bits) }
            let picture = AVAssetReaderVideoCompositionOutput(videoTracks: [video], videoSettings:
                [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
            picture.videoComposition = look
            try join(picture, AVAssetWriterInput(mediaType: .video, outputSettings: out))
            if let sound = sound {
                let hear = AVAssetReaderAudioMixOutput(audioTracks: [sound], audioSettings:
                    [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
                     AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
                try join(hear, AVAssetWriterInput(mediaType: .audio, outputSettings:
                    [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 96_000]))
            }
        }

        private func join(_ from: AVAssetReaderOutput, _ to: AVAssetWriterInput) throws {
            from.alwaysCopiesSampleData = false
            to.expectsMediaDataInRealTime = false
            guard reader.canAdd(from), writer.canAdd(to) else { throw MovieProblem(message: "這種影片壓不了，可以照原本放") }
            reader.add(from)
            writer.add(to)
            pipes.append((from, to, false))
        }

        func stop() { lock.lock(); stopped = true; lock.unlock() }
        private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

        func run(_ c: CheckedContinuation<Void, Error>) {
            func fail(_ e: Error) {
                reader.cancelReading()
                if writer.status == .writing { writer.cancelWriting() }
                try? FileManager.default.removeItem(at: to)
                c.resume(throwing: e)
            }
            guard reader.startReading() else { return fail(reader.error ?? MovieProblem(message: "讀不出來")) }
            guard writer.startWriting() else { return fail(writer.error ?? MovieProblem(message: "寫不進去")) }
            writer.startSession(atSourceTime: .zero)
            var told = 0.0
            while pipes.contains(where: { !$0.done }) {
                if isStopped { return fail(CancellationError()) }
                if writer.status == .failed { return fail(writer.error ?? MovieProblem(message: "寫不進去")) }
                var moved = false
                for i in pipes.indices where !pipes[i].done && pipes[i].to.isReadyForMoreMediaData {
                    moved = true
                    autoreleasepool {
                        guard let b = pipes[i].from.copyNextSampleBuffer() else {
                            pipes[i].to.markAsFinished()
                            pipes[i].done = true
                            return
                        }
                        _ = pipes[i].to.append(b)
                        if i == 0, length > 0 {
                            let p = CMSampleBufferGetPresentationTimeStamp(b).seconds / length
                            if p - told > 0.005 { told = p; progress(min(p, 1)) }
                        }
                    }
                }
                if !moved { usleep(4000) }
            }
            guard reader.status == .completed else { return fail(reader.error ?? MovieProblem(message: "讀到一半斷掉了")) }
            writer.finishWriting {
                if self.writer.status == .completed { c.resume() } else {
                    try? FileManager.default.removeItem(at: self.to)
                    c.resume(throwing: self.writer.error ?? MovieProblem(message: "寫不進去"))
                }
            }
        }
    }
}
