import AVFoundation
import SwiftUI
import UIKit

/// 自動測試（v12.17.80）：影片都是自己畫的（會動的球、寫著第幾秒）
///   movie：放進來、同一部只存一份、直的、播不了的、拖進來、播放、跳、時間戳記、壓小、備份的 zip 不含影片、從備份資料夾拿回來、壞掉的不收
///   movielook：卡片（橫、直）＋播放視窗；movieask：太大的影片怎麼問；moviepage：設定裡的影片；moviebusy：壓小的進度
@MainActor
enum MovieSelfTest {
    private static var lines: [String] = []
    private static var bad = 0
    private static func check(_ ok: Bool, _ what: String) {
        lines.append((ok ? "對：" : "不對：") + what)
        if !ok { bad += 1 }
        print(lines.last!)
    }

    static let scenes: Set<String> = ["movie", "movielook", "movieask", "moviepage", "moviebusy"]

    static func setUp(_ library: LibraryModel) {
        library.openNotebook = library.addBoard(in: nil, title: "影片測試", width: 20 * 842, height: 20 * 595)
    }

    static func opened(_ view: NotebookView, _ library: LibraryModel) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            do {
                if SelfTest.scene == "movie" { try await all(view) } else { try await look(view, SelfTest.scene ?? "", library) }
            } catch { check(false, "中途失敗：\(MovieImporter.words(error))") }
            if SelfTest.scene == "movie" { SelfTest.show("影片\n" + lines.joined(separator: "\n") + "\n不對的 \(bad) 個") } else { print("[場景結果]") }
        }
    }

    // MARK: 做一部影片

    /// 有畫面、有聲音。turn：檔案裡是橫的、標著要轉 90 度（手機直著錄就是這樣）
    nonisolated static func make(_ name: String, seconds: Int = 6, size: CGSize = CGSize(width: 1280, height: 720), turn: Bool = false, seed: Int = 0) async throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("做影片-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        let writer = try AVAssetWriter(outputURL: url, fileType: name.hasSuffix("mov") ? .mov : .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
                                                                            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 6_000_000]])
        if turn { input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: size.height, ty: 0) }
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height)])
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000])
        writer.add(input)
        writer.add(sound)
        guard writer.startWriting() else { throw MovieProblem(message: "測試影片做不出來：\(writer.error?.localizedDescription ?? "")") }
        writer.startSession(atSourceTime: .zero)
        let fps = 10
        for s in 0 ..< seconds {
            for f in 0 ..< fps {
                while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
                guard let b = picture(size, Double(s) + Double(f) / Double(fps), seed, pixels.pixelBufferPool) else { throw MovieProblem(message: "測試影片的畫面做不出來") }
                pixels.append(b, withPresentationTime: CMTime(value: CMTimeValue(s * fps + f), timescale: CMTimeScale(fps)))
            }
            while !sound.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            if let a = tone(second: s) { sound.append(a) }
        }
        input.markAsFinished()
        sound.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(seconds), timescale: 1))
        await writer.finishWriting()
        guard writer.status == .completed else { throw MovieProblem(message: "測試影片做不出來：\(writer.error?.localizedDescription ?? "")") }
        return url
    }

    nonisolated private static func picture(_ size: CGSize, _ t: Double, _ seed: Int, _ pool: CVPixelBufferPool?) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        guard let pool = pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let b = made else { return nil }
        CVPixelBufferLockBaseAddress(b, [])
        defer { CVPixelBufferUnlockBaseAddress(b, []) }
        guard let cg = CGContext(data: CVPixelBufferGetBaseAddress(b), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b),
                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        cg.setFillColor(UIColor(hue: 0.58 + CGFloat(seed) * 0.17, saturation: 0.55, brightness: 0.32, alpha: 1).cgColor)
        cg.fill(CGRect(origin: .zero, size: size))
        cg.translateBy(x: 0, y: size.height)
        cg.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(cg)
        let r = size.height * 0.1
        UIColor.systemOrange.setFill()
        UIBezierPath(ovalIn: CGRect(x: size.width * 0.1 + size.width * 0.12 * t.truncatingRemainder(dividingBy: 6), y: size.height * 0.62 - abs(sin(t * 3)) * size.height * 0.3, width: r * 2, height: r * 2)).fill()
        ("第 \(Int(t)) 秒" as NSString).draw(at: CGPoint(x: size.width * 0.06, y: size.height * 0.08), withAttributes: [.font: UIFont.boldSystemFont(ofSize: size.height * 0.11), .foregroundColor: UIColor.white])
        UIGraphicsPopContext()
        return b
    }

    nonisolated private static func tone(second: Int) -> CMSampleBuffer? {
        let n = 44100
        var asbd = AudioStreamBasicDescription(mSampleRate: 44100, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                                               mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        let wave = (0 ..< n).map { Int16(3000 * sin(Double($0) * 2 * .pi * 440 / 44100)) }
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: n * 2, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: n * 2, flags: 0, blockBufferOut: &block)
        guard let b = block, let f = format else { return nil }
        _ = wave.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: b, offsetIntoDestination: 0, dataLength: n * 2) }
        var out: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: b, formatDescription: f, sampleCount: n,
                                                             presentationTimeStamp: CMTime(value: CMTimeValue(second * n), timescale: 44100), packetDescriptions: nil, sampleBufferOut: &out)
        return out
    }

    // MARK: 走一遍

    private static func settle(_ most: Double = 60) async {
        try? await Task.sleep(for: .milliseconds(300))
        let start = CACurrentMediaTime()
        while MovieImporter.shared.busy != nil, CACurrentMediaTime() - start < most { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .milliseconds(300))
    }

    private static func cards(_ v: NotebookView) -> [ImageBox] {
        v.model.notebook.rows.flatMap(\.pages).flatMap { v.model.images(of: $0.id) }.filter { Movies.parse($0.url) != nil }
    }

    /// 現在跳出來的提示寫什麼（看完收掉）
    private static func alert() async -> String {
        try? await Task.sleep(for: .milliseconds(700))
        guard let root = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.keyWindow?.rootViewController else { return "" }
        var top = root
        while let n = top.presentedViewController { top = n }
        guard let a = top as? UIAlertController else { return "" }
        a.dismiss(animated: false)
        try? await Task.sleep(for: .milliseconds(400))
        return "\(a.title ?? "")｜\(a.message ?? "")｜\(a.actions.compactMap(\.title).joined(separator: "、"))"
    }

    private static func all(_ v: NotebookView) async throws {
        let fm = FileManager.default
        for i in Movies.all() { Movies.remove(i, note: true) }
        // 橫的：從「檔案」
        let wide = try await make("第 3 講 高斯定律.mp4")
        let left = CGPoint(x: v.bounds.width * 0.25, y: v.bounds.height * 0.35), right = CGPoint(x: v.bounds.width * 0.7, y: v.bounds.height * 0.35)
        v.insertMovies([.file(wide)], at: left)
        await settle()
        let one = cards(v)
        check(one.count == 1, "放進來一張卡片")
        guard let card = one.first, let got = Movies.parse(card.url), let info = Movies.info(got.id) else { return check(false, "卡片沒有出來") }
        check(info.name == "第 3 講 高斯定律" && abs(info.seconds - 6) < 0.2 && info.width == 1280 && info.height == 720, "名稱「\(info.name)」、\(info.seconds) 秒、\(Int(info.width))×\(Int(info.height))")
        check(fm.fileExists(atPath: wide.path), "原本的檔案沒有被拿走")
        check(Movies.local(got.id, got.ext) != nil && Movies.size(Movies.local(got.id, got.ext)!) == Movies.size(wide), "存了一份，大小一樣（\(BackupManager.sizeText(info.bytes))）")
        // 同一部再放一次：兩張卡片、一個檔案
        v.insertMovies([.file(wide)], at: right)
        await settle()
        check(cards(v).count == 2 && Movies.all().count == 1, "同一部放兩次：\(cards(v).count) 張卡片、\(Movies.all().count) 個檔案")
        // 直的（檔案裡是橫的、標著要轉）＋拖進來
        let tall = try await make("IMG_0042.mov", seconds: 4, turn: true, seed: 2)
        if let p = NSItemProvider(contentsOf: tall) { v.receiveDropped([p], at: CGPoint(x: left.x, y: v.bounds.height * 0.7)) }
        try? await Task.sleep(for: .seconds(1))
        await settle()
        let t = cards(v).last, ti = t.flatMap { Movies.parse($0.url) }.flatMap { Movies.info($0.id) }
        check(cards(v).count == 3 && ti?.width == 720 && ti?.height == 1280, "拖進來直的：\(Int(ti?.width ?? 0))×\(Int(ti?.height ?? 0))、卡片 \(Int(t?.width ?? 0))×\(Int(t?.height ?? 0))、名稱「\(ti?.name ?? "")」")
        check(ti?.name.contains("IMG") == false, "相機的檔名換成日期")
        // 名稱
        check(Movies.title("DSC_0001.mp4", date: nil) == "影片" && Movies.title("第 1.2 節.mp4", date: nil) == "第 1.2 節", "檔名怎麼變成名稱")
        // 播不了的
        let junk = wide.deletingLastPathComponent().appendingPathComponent("壞的.mkv")
        try Data(repeating: 7, count: 50000).write(to: junk)
        v.insertMovies([.file(junk)], at: right)
        await settle()
        let why = await alert()
        check(cards(v).count == 3 && why.contains("播不了"), "播不了的：\(why)")
        // 播放
        v.openMovie(card.url!)
        try? await Task.sleep(for: .seconds(4))
        guard let panel = v.moviePanel else { return check(false, "播放視窗沒有開") }
        check(panel.problem == nil && panel.now > 0.5, "在播：第 \(String(format: "%.1f", panel.now)) 秒 \(panel.problem ?? "")")
        panel.jump(to: 4)
        try? await Task.sleep(for: .milliseconds(200))
        panel.pause()
        try? await Task.sleep(for: .seconds(1.5))
        check(panel.now > 3.8 && panel.now < 5.8 && !panel.playing, "跳到第 4 秒、暫停：\(String(format: "%.2f", panel.now))")
        panel.jump(to: panel.now - 10)
        try? await Task.sleep(for: .seconds(1))
        check(panel.now < 0.3, "倒退 10 秒，不夠就到開頭：\(String(format: "%.2f", panel.now))")
        panel.use(1.5)
        panel.play()
        try? await Task.sleep(for: .seconds(1.5))
        check(panel.rate == 1.5, "1.5 倍：\(panel.rate)")
        panel.use(1)
        panel.pause()
        // 時間戳記
        panel.onTimestamp?(3)
        try? await Task.sleep(for: .milliseconds(300))
        let stamp = v.model.notebook.rows.flatMap(\.pages).flatMap { v.model.texts(of: $0.id) }.first { Movies.parse($0.url)?.at != nil }
        check(stamp?.text == "⏱ 0:03" && stamp?.url == info.link + "?t=3", "時間戳記：\(stamp?.text ?? "沒有")")
        panel.close()
        if let s = stamp?.url { v.openLink(s) }
        try? await Task.sleep(for: .seconds(2))
        check(v.moviePanel != nil && (v.moviePanel?.now ?? 0) >= 2.9, "點時間戳記：從第 \(String(format: "%.1f", v.moviePanel?.now ?? -1)) 秒開始")
        v.moviePanel?.close()
        check(YouTube.savedTime(got.id) >= 3 && v.moviePanel?.superview == nil, "關掉之後記住第 \(YouTube.savedTime(got.id)) 秒")
        // 壓小（真的壓、直的要轉正）
        for (from, name, w, h) in [(wide, "橫的", 640.0, 360.0), (tall, "直的", 360.0, 640.0)] {
            let to = from.deletingLastPathComponent().appendingPathComponent("小.mp4"), start = CACurrentMediaTime()
            try await MovieSqueezer.run(from, to: to, plan: .init(side: 640, bits: 400_000, name: "測試"), progress: { _ in })
            let p = try await Movies.probe(to)
            let sound = try await AVURLAsset(url: to).loadTracks(withMediaType: .audio).count
            let still = await Movies.still(to, at: 2)
            check(p.width == w && p.height == h && abs(p.seconds - (name == "橫的" ? 6 : 4)) < 0.3 && sound == 1 && still != nil,
                  "壓小\(name)：\(BackupManager.sizeText(Movies.size(from))) → \(BackupManager.sizeText(Movies.size(to)))，\(Int(p.width))×\(Int(p.height))、\(String(format: "%.1f", p.seconds)) 秒、聲音 \(sound) 條，花 \(String(format: "%.1f", CACurrentMediaTime() - start)) 秒")
        }
        // 壓到一半取消：不留東西
        let long = try await make("長的.mp4", seconds: 25, size: CGSize(width: 1920, height: 1080), seed: 3)
        let half = long.deletingLastPathComponent().appendingPathComponent("半.mp4")
        let job = Task.detached { try await MovieSqueezer.run(long, to: half, plan: MovieSqueezer.small, progress: { _ in }) }
        try? await Task.sleep(for: .milliseconds(400))
        job.cancel()
        let end = await job.result
        var stopped = false
        if case .failure(let e) = end, e is CancellationError { stopped = true }
        check(stopped && !fm.fileExists(atPath: half.path), "壓到一半取消：停了，沒有留下檔案")
        // 匯入時選壓小
        MovieImporter.shared.testChoice = { _, _ in MovieSqueezer.small }
        v.insertMovies([.file(long)], at: CGPoint(x: right.x, y: v.bounds.height * 0.7))
        await settle(120)
        MovieImporter.shared.testChoice = nil
        let li = cards(v).last.flatMap { Movies.parse($0.url) }.flatMap { Movies.info($0.id) }
        check(li?.width == 1280 && li?.name == "長的", "匯入時壓到 720p：\(Int(li?.width ?? 0))×\(Int(li?.height ?? 0))、\(BackupManager.sizeText(li?.bytes ?? 0))（原本 \(BackupManager.sizeText(Movies.size(long)))）")
        check(((try? fm.contentsOfDirectory(atPath: MovieImporter.temp.path)) ?? []).isEmpty, "暫存夾清乾淨了")
        // 問法
        let big = MovieProbe(seconds: 3000, width: 1920, height: 1080)
        check(MovieSqueezer.plans(big, bytes: 3_000_000_000).count == 2 && MovieSqueezer.plans(big, bytes: 900_000_000) == [MovieSqueezer.small]
              && MovieSqueezer.plans(big, bytes: 600_000_000).isEmpty && MovieSqueezer.plans(big, bytes: 90_000_000).isEmpty, "多大才問")
        // 雲端的檔名
        check(MovieCloud.id(MovieCloud.fileName(info)) == info.id && !MovieCloud.fileName(info).hasPrefix(BackupManager.prefix), "雲端檔名認得回來：\(MovieCloud.fileName(info))")
        // 備份：zip 裡沒有影片、有說明；資料夾裡一部一份
        Store.finishPendingSaves()
        let folder = fm.temporaryDirectory.appendingPathComponent("假的備份資料夾-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let first = await Task.detached { BackupManager.makeBackup(source: Store.dir, folder: folder) }.value
        if case .success(let text) = first { check(text.contains("新放了 3 部影片"), "放進備份資料夾：\(text)") } else { check(false, "備份失敗 \(first)") }
        let second = MovieCloud.copyOut(to: folder)
        check(second.made == 0 && second.why == nil, "再備份一次：沒有重複放")
        let zips = (try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)).filter { $0.pathExtension == "zip" }
        let names = try zips.first.map { try ZipReader($0).entries.map(\.path) } ?? []
        check(!names.isEmpty && !names.contains { $0.hasSuffix(".mp4") || $0.hasSuffix(".mov") } && names.contains { $0.hasSuffix("影片/\(info.id).json") }, "每天的 zip：\(names.count) 個檔，沒有影片、有影片的名稱")
        // iPad 上的刪掉 → 從備份資料夾拿回來
        Movies.remove(info, note: false)
        check(Movies.local(info.id, info.ext) == nil && Movies.info(info.id)?.name == info.name, "只刪 iPad 上的：名稱還在")
        BackupManager.shared.chooseFolder(folder)
        v.openMovie(info.link)
        let offer = await alert()
        check(offer.contains("拿回來"), "點卡片：\(offer)")
        try await MovieCloud.shared.bring(info.id, info.ext, info)
        check(Movies.local(info.id, info.ext).map { Movies.size($0) } == info.bytes, "拿回來了，核對過")
        // 備份裡的壞掉
        Movies.remove(info, note: false)
        let clips = folder.appendingPathComponent("影片")
        if let f = try fm.contentsOfDirectory(at: clips, includingPropertiesForKeys: nil).first(where: { MovieCloud.id($0.lastPathComponent) == info.id }) {
            let h = try FileHandle(forWritingTo: f)
            try h.seek(toOffset: 2000)
            try h.write(contentsOf: Data([1, 2, 3, 4, 5, 6, 7, 8]))
            try h.close()
        }
        do {
            try await MovieCloud.shared.bring(info.id, info.ext, info)
            check(false, "壞掉的也收了")
        } catch { check(Movies.local(info.id, info.ext) == nil, "備份裡壞掉的不收：\(MovieImporter.words(error))") }
        BackupManager.shared.clearFolder()
        // 用在哪一本
        let places = Movies.places()
        check(places[info.id] == ["影片測試"], "用在：\(places[info.id]?.joined(separator: "、") ?? "沒有")")
    }

    // MARK: 畫面

    private static func look(_ v: NotebookView, _ scene: String, _ library: LibraryModel) async throws {
        let wide = try await make("第 3 講 高斯定律.mp4", seconds: 8), tall = try await make("直的.mov", seconds: 4, turn: true, seed: 2)
        v.insertMovies([.file(wide), .file(tall)], at: CGPoint(x: v.bounds.width * 0.2, y: v.bounds.height * 0.6))
        await settle()
        v.endImageSelection()
        switch scene {
        case "movielook":
            if let c = cards(v).first?.url { v.openMovie(c) }
            try? await Task.sleep(for: .seconds(2))
            v.moviePanel?.onTimestamp?(75)
            v.moviePanel?.pause()
        case "movieask":
            Task { _ = try? await MovieImporter.shared.ask("第 3 講 高斯定律", MovieProbe(seconds: 3010, width: 1920, height: 1080), 2_940_000_000, [MovieSqueezer.clear, MovieSqueezer.small]) }
        case "moviebusy":
            MovieImporter.shared.show("壓小「第 3 講 高斯定律」…", 0.42)
        default:
            let vc = UIHostingController(rootView: NavigationStack { MoviesPage() }.environmentObject(library))
            vc.modalPresentationStyle = .formSheet
            Presenter.present(vc)
        }
        try? await Task.sleep(for: .seconds(2))
    }
}
