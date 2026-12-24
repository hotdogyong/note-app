import AudioToolbox
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

// StudyTone.swift（v12.17.74，使用者：提示音想用自己的音檔；離開 5 分鐘的那個要能單獨設定）
// 內附幾種，或選自己的音檔、影片，在 App 裡剪一小段（最長 29.5 秒）。
// 原本的放 _App資料/提示音（備份得到），另外抄一份到 Library/Sounds：iPad 的通知只會去那裡找。

/// 自己加的提示音
struct StudyTone: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
}

@MainActor
final class ToneBox {
    static let shared = ToneBox()

    static let system = "system"
    static let none = "none"

    private var player: AVAudioPlayer?

    private static var keep: URL { Store.systemDir.appendingPathComponent("提示音", isDirectory: true) }
    private static var sounds: URL { FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Sounds", isDirectory: true) }
    private static func file(_ id: String) -> String { "notee-\(id).wav" }

    static func name(_ id: String) -> String {
        if id == system { return "iPad 預設" }
        if id == none { return "不出聲" }
        return ToneMaker.builtIn.first { $0.id == id }?.name ?? StudyCenter.shared.saved.tones.first { $0.id == id }?.name ?? "iPad 預設"
    }

    /// 通知用的聲音；檔案不見了就用 iPad 預設的
    func sound(_ id: String) -> UNNotificationSound? {
        if id == Self.none { return nil }
        guard id != Self.system, ready(id) else { return .default }
        return UNNotificationSound(named: UNNotificationSoundName(Self.file(id)))
    }

    /// 確定 Library/Sounds 裡有：內附的第一次用到才算出來，自己加的從 _App資料 抄過去
    @discardableResult
    private func ready(_ id: String) -> Bool {
        let fm = FileManager.default
        let to = Self.sounds.appendingPathComponent(Self.file(id))
        if fm.fileExists(atPath: to.path) { return true }
        do {
            try fm.createDirectory(at: Self.sounds, withIntermediateDirectories: true)
            if ToneMaker.builtIn.contains(where: { $0.id == id }) {
                try ToneMaker.wav(ToneMaker.make(id)).write(to: to, options: .atomic)
            } else {
                try fm.copyItem(at: Self.keep.appendingPathComponent(Self.file(id)), to: to)
            }
            return true
        } catch {
            print("提示音放不進去：\(error.localizedDescription)")
            return false
        }
    }

    /// 加一個自己的。回傳出了什麼問題
    func add(_ samples: [Int16], name: String) -> String? {
        let tone = StudyTone(id: UUID().uuidString, name: name)
        do {
            try FileManager.default.createDirectory(at: Self.keep, withIntermediateDirectories: true)
            try ToneMaker.wav(samples).write(to: Self.keep.appendingPathComponent(Self.file(tone.id)), options: .atomic)
        } catch {
            return "存不進去：\(error.localizedDescription)"
        }
        StudyCenter.shared.saved.tones.append(tone)
        return nil
    }

    func remove(_ tone: StudyTone) {
        stop()
        for dir in [Self.keep, Self.sounds] { try? FileManager.default.removeItem(at: dir.appendingPathComponent(Self.file(tone.id))) }
        let study = StudyCenter.shared
        study.saved.tones.removeAll { $0.id == tone.id }
        if study.saved.tone == tone.id { study.saved.tone = Self.system }
        if study.saved.awayTone == tone.id { study.saved.awayTone = Self.system }
    }

    // MARK: 試聽

    func play(_ id: String) {
        stop()
        if id == Self.none { return }
        guard id != Self.system, ready(id) else {
            AudioServicesPlaySystemSound(1007)
            return
        }
        play(try? AVAudioPlayer(contentsOf: Self.sounds.appendingPathComponent(Self.file(id))))
    }

    func play(_ samples: [Int16]) {
        stop()
        play(try? AVAudioPlayer(data: ToneMaker.wav(samples)))
    }

    private func play(_ new: AVAudioPlayer?) {
        guard SelfTest.scene == nil else { return }
        // 正在放的音樂不要停
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers])
        player = new
        player?.play()
    }

    func stop() {
        player?.stop()
        player = nil
    }
}

/// 選鈴聲。點一下就選起來、順便放一次
struct TonePage: View {
    let title: String
    @Binding var chosen: String
    var silent = false
    @ObservedObject private var study = StudyCenter.shared
    @State private var picking = false
    @State private var cutting: ToneCut?
    @State private var reading = false
    @State private var problem: String?

    var body: some View {
        List {
            Section {
                if silent { row(ToneBox.none) }
                row(ToneBox.system)
                ForEach(ToneMaker.builtIn, id: \.id) { row($0.id) }
            } footer: {
                Text("音量跟著 iPad 的通知走，靜音、專注模式時不會響。")
            }
            Section {
                ForEach(study.saved.tones) { tone in
                    row(tone.id)
                        .swipeActions { Button("刪除", role: .destructive) { ToneBox.shared.remove(tone) } }
                }
                Button { picking = true } label: {
                    if reading {
                        HStack { ProgressView(); Text("正在讀…") }
                    } else {
                        Label("用自己的音檔或影片", systemImage: "plus")
                    }
                }
                .disabled(reading)
                if let p = problem { Text(p).font(.callout).foregroundStyle(.red) }
            } header: {
                Text("自己的")
            } footer: {
                Text("選了之後可以剪出一小段，最長 \(Int(ToneMaker.longest)) 秒。只留在這台 iPad。Apple Music 的歌有保護，不能用。往左滑可以刪除。")
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.audio, .movie]) { result in
            if case .success(let url) = result { read(url) }
        }
        .sheet(item: $cutting) { ToneCutPage(cut: $0) { chosen = $0 } }
        .onDisappear {
            ToneBox.shared.stop()
            study.toneChanged()
        }
    }

    private func row(_ id: String) -> some View {
        Button {
            chosen = id
            ToneBox.shared.play(id)
        } label: {
            HStack {
                Text(ToneBox.name(id)).foregroundStyle(Color.primary)
                Spacer()
                if chosen == id { Image(systemName: "checkmark").fontWeight(.semibold) }
            }
        }
        .accessibilityAddTraits(chosen == id ? .isSelected : [])
    }

    private func read(_ url: URL) {
        problem = nil
        reading = true
        Task { @MainActor in
            defer { reading = false }
            let open = url.startAccessingSecurityScopedResource()
            defer { if open { url.stopAccessingSecurityScopedResource() } }
            do {
                let samples = try await Task.detached(priority: .userInitiated) { try await ToneMaker.read(url) }.value
                cutting = ToneCut(name: url.deletingPathExtension().lastPathComponent, samples: samples)
            } catch {
                problem = (error as? ToneProblem)?.message ?? "讀不出來，換一個檔案試試（檔案可能壞了，或有版權保護）"
            }
        }
    }
}

struct ToneCut: Identifiable {
    let id = UUID()
    var name: String
    let samples: [Int16]
    var seconds: Double { Double(samples.count) / ToneMaker.rate }
}

/// 剪一段：拖兩邊的把手，中間可以整段拖
struct ToneCutPage: View {
    let cut: ToneCut
    let done: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var from = 0.0
    @State private var to = 1.0
    @State private var bars: [Double] = []
    @State private var grip: (from: Double, to: Double)?
    @State private var problem: String?

    private var total: Double { max(cut.seconds, 0.1) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    wave.frame(height: 110).padding(.vertical, 8)
                    HStack {
                        Text(String(format: "從 %.1f 秒開始，長 %.1f 秒", from, to - from)).monospacedDigit().foregroundStyle(.secondary)
                        Spacer()
                        Button { ToneBox.shared.play(part) } label: { Label("聽聽看", systemImage: "play.fill") }.buttonStyle(.bordered)
                    }
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                    nudge("開頭", { from = min(max(from + $0, 0), to - 0.1) })
                    nudge("結尾", { to = min(max(to + $0, from + 0.1), min(total, from + ToneMaker.longest)) })
                } footer: {
                    Text("拖兩邊的橘色把手選要哪一段，拖中間可以整段移動，下面的按鈕一次調 0.1 秒。")
                }
                Section("名稱") { TextField("名稱", text: $name) }
                if let p = problem { Text(p).foregroundStyle(.red) }
            }
            .navigationTitle("剪一段")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("用這段") { keep() } }
            }
        }
        .onAppear {
            name = cut.name
            to = min(total, 3)
            let samples = cut.samples
            Task { bars = await Task.detached { ToneMaker.bars(samples, 90) }.value }
        }
        .onDisappear { ToneBox.shared.stop() }
    }

    private var part: [Int16] { ToneMaker.cut(cut.samples, from: from, seconds: to - from) }

    private func keep() {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let p = ToneBox.shared.add(part, name: title.isEmpty ? "我的提示音" : title) {
            problem = p
            return
        }
        if let new = StudyCenter.shared.saved.tones.last { done(new.id) }
        dismiss()
    }

    private func nudge(_ title: String, _ move: @escaping (Double) -> Void) -> some View {
        HStack {
            Text(title)
            Spacer()
            Button { move(-0.1) } label: { Image(systemName: "minus").frame(width: 34, height: 26) }
            Button { move(0.1) } label: { Image(systemName: "plus").frame(width: 34, height: 26) }
        }
        .buttonStyle(.bordered)
    }

    private var wave: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let a = from / total * w, b = to / total * w
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    let step = size.width / CGFloat(max(bars.count, 1))
                    for (i, v) in bars.enumerated() {
                        let x = (CGFloat(i) + 0.5) * step
                        let tall = max(CGFloat(v) * size.height * 0.9, 2)
                        let on = x >= a && x <= b
                        ctx.fill(Path(roundedRect: CGRect(x: x - step * 0.32, y: (size.height - tall) / 2, width: step * 0.64, height: tall), cornerRadius: step * 0.3),
                                 with: .color(on ? .orange : .secondary.opacity(0.35)))
                    }
                }
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.orange.opacity(0.12))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange, lineWidth: 2))
                    .frame(width: max(b - a, 4), height: h)
                    .contentShape(Rectangle())
                    .offset(x: a)
                    .gesture(drag(w) { start, d in
                        let long = start.to - start.from
                        from = min(max(start.from + d, 0), total - long)
                        to = from + long
                    })
                handle(h).offset(x: a - 22).gesture(drag(w) { start, d in from = min(max(start.from + d, max(0, to - ToneMaker.longest)), to - 0.1) })
                handle(h).offset(x: b - 22).gesture(drag(w) { start, d in to = min(max(start.to + d, from + 0.1), min(total, from + ToneMaker.longest)) })
            }
        }
    }

    private func handle(_ h: CGFloat) -> some View {
        Capsule().fill(Color.orange).frame(width: 7, height: 44).frame(width: 44, height: h).contentShape(Rectangle())
    }

    private func drag(_ width: CGFloat, _ move: @escaping ((from: Double, to: Double), Double) -> Void) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { v in
                let start = grip ?? (from, to)
                grip = start
                move(start, Double(v.translation.width / max(width, 1)) * total)
            }
            .onEnded { _ in grip = nil }
    }
}
