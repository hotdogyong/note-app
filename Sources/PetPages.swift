import FoundationModels
import Photos
import SwiftUI
import UIKit

// PetPages.swift（v12.17.74）：寵物的幾個畫面——日誌裡的日記、圖鑑、戴東西、合照、聊天。

private let petOrange = Color(red: 0.96, green: 0.55, blue: 0.2)

/// 從泡泡叫出來的那一頁：外面包一層，有「完成」
private struct PetShell<Inside: View>: View {
    @Environment(\.dismiss) private var dismiss
    let inside: Inside

    var body: some View {
        NavigationStack {
            inside.toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

@MainActor
private func petSheet<Inside: View>(_ inside: Inside) {
    let vc = UIHostingController(rootView: PetShell(inside: inside))
    vc.modalPresentationStyle = .formSheet
    Presenter.present(vc)
}

@MainActor enum PetBagPage { static func present() { petSheet(PetBagList()) } }
@MainActor enum PetWearPage { static func present() { petSheet(PetWearForm()) } }
@MainActor enum PetPhotoPage { static func present() { petSheet(PetPhotoView()) } }
@MainActor enum PetChatPage { static func present() { petSheet(PetChatView()) } }

// MARK: 日記

/// 日誌面板裡「這一天」下面：牠寫的
struct PetDiaryCard: View {
    let day: Date
    @ObservedObject private var pet = PetCenter.shared
    @ObservedObject private var study = StudyCenter.shared

    var body: some View {
        let key = ActivityLog.dayKey(day)
        if let page = pet.diary(key) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    if let face = pet.data.pets.first(where: { $0.name == page.writer }).flatMap({ pet.faces[$0.id] }) {
                        Image(uiImage: face).resizable().scaledToFit().frame(width: 34, height: 38)
                    }
                    Text("\(page.writer)的日記").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.secondary)
                }
                Text(page.text)
                    .font(.system(size: 16, design: .rounded))
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color(uiColor: .systemBackground)))
        } else if key == ActivityLog.dayKey(Date()), pet.data.on, pet.data.diary, pet.data.current != nil {
            Text("晚上 8 點以後，\(pet.name(of: pet.data.current))會在這裡寫今天的日記")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}

// MARK: 圖鑑

struct PetBagList: View {
    @ObservedObject private var pet = PetCenter.shared
    @State private var shown: PetTreasure?

    static func tint(_ rank: Int) -> Color {
        [Color.gray, Color.blue, Color.purple, petOrange][min(max(rank, 0), 3)]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("收集到 \(pet.data.treasures.count)／\(PetTreasure.all.count) 種").font(.title3.bold())
                    Text("你離開 App 超過 40 分鐘，牠就會出門逛逛，回來時帶一樣東西給你，一天最多 \(PetTreasure.perDay) 次。上次到這次之間念得越久，越容易帶到稀有的。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(PetTreasure.ranks.indices.reversed()), id: \.self) { rank in
                    let all = PetTreasure.all.filter { $0.rank == rank }
                    let got = all.filter { pet.data.treasures[$0.id] != nil }.count
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(PetTreasure.ranks[rank]).font(.headline).foregroundStyle(Self.tint(rank))
                            Text("\(got)／\(all.count)").font(.subheadline).foregroundStyle(.secondary)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 10)], spacing: 10) {
                            ForEach(all) { cell($0) }
                        }
                    }
                }
            }
            .padding(22)
        }
        .navigationTitle("圖鑑")
        .navigationBarTitleDisplayMode(.inline)
        .alert(shown.map { "\($0.face) \($0.name)" } ?? "", isPresented: Binding(get: { shown != nil }, set: { if !$0 { shown = nil } }), presenting: shown) { _ in
            Button("好") {}
        } message: { one in
            Text("\(one.story)\n\n\(PetTreasure.ranks[one.rank])・拿到 \(pet.data.treasures[one.id] ?? 0) 個")
        }
    }

    private func cell(_ one: PetTreasure) -> some View {
        let count = pet.data.treasures[one.id] ?? 0
        return Button { if count > 0 { shown = one } } label: {
            VStack(spacing: 5) {
                Text(count > 0 ? one.face : "?")
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.secondary.opacity(0.35))
                    .frame(height: 46)
                Text(count > 0 ? one.name : "還沒有")
                    .font(.system(size: 12))
                    .foregroundStyle(count > 0 ? Color.primary : Color.secondary.opacity(0.6))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 14).fill(count > 0 ? Self.tint(one.rank).opacity(0.13) : Color(uiColor: .secondarySystemFill).opacity(0.5)))
            .overlay(alignment: .topTrailing) {
                if count > 1 { Text("×\(count)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(6) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(count > 0 ? "\(one.name)，\(count) 個" : "還沒有收集到")
    }
}

// MARK: 戴東西

struct PetWearForm: View {
    @ObservedObject private var pet = PetCenter.shared
    @ObservedObject private var study = StudyCenter.shared
    @State private var second = false

    private var id: String? { second ? pet.data.friend : pet.data.current }
    private var sheet: PetSheet? { second ? pet.friendSheet : pet.sheet }
    private var wear: PetWear { pet.wear(of: id) ?? PetWear() }

    var body: some View {
        Form {
            Section {
                if pet.data.friend != nil {
                    Picker("誰要戴", selection: $second) {
                        Text(pet.name(of: pet.data.current)).tag(false)
                        Text(pet.name(of: pet.data.friend)).tag(true)
                    }
                    .pickerStyle(.segmented)
                }
                preview
            }
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 10)], spacing: 10) {
                    choice(nil)
                    ForEach(PetHat.all) { choice($0) }
                }
                .padding(.vertical, 6)
            } footer: {
                Text("越熟能戴的越多：跟牠一起念書，熟度就會升。每一隻分開算、分開記。")
            }
            if !wear.hat.isEmpty {
                Section {
                    row("大小", \.size, 0.5 ... 1.8)
                    row("上下", \.dy, -0.25 ... 0.25)
                    row("左右", \.dx, -0.3 ... 0.3)
                    Button("調回原本的位置") { change { $0.dx = 0; $0.dy = 0; $0.size = 1 } }
                } header: {
                    Text("戴歪了就調一下")
                } footer: {
                    Text("位置是 App 自己從每一格圖找頭頂算出來的，跑跑跳跳會跟著動；有耳朵、有角的可能要自己調。")
                }
            }
        }
        .navigationTitle("戴東西")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// 站著、跑、跳：調的時候三種都看得到
    @ViewBuilder
    private var preview: some View {
        if let sheet = sheet {
            HStack(alignment: .bottom, spacing: 18) {
                Spacer(minLength: 0)
                ForEach([(PetAction.idle, 0), (.runRight, 2), (.jump, 2)], id: \.0.rawValue) { one in
                    if let image = PetHatArt.still(sheet, one.0, one.1, wear: wear, width: 120) {
                        Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: 120)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 8)
        }
    }

    private func change(_ edit: (inout PetWear) -> Void) {
        guard let id = id else { return }
        var new = wear
        edit(&new)
        pet.setWear(id, new)
    }

    private func row(_ title: String, _ key: WritableKeyPath<PetWear, Double>, _ range: ClosedRange<Double>) -> some View {
        HStack {
            Text(title).frame(width: 44, alignment: .leading)
            Slider(value: Binding(get: { wear[keyPath: key] }, set: { new in change { $0[keyPath: key] = new } }), in: range)
        }
    }

    private func choice(_ hat: PetHat?) -> some View {
        let level = PetTalk.bondLevel(study.bond(id ?? ""))
        let open = hat.map { $0.level <= level } ?? true
        let on = wear.hat == (hat?.id ?? "")
        return Button {
            if open { change { $0.hat = hat?.id ?? "" } }
        } label: {
            VStack(spacing: 4) {
                Group {
                    if let hat = hat {
                        Image(uiImage: PetHatArt.image(hat)).resizable().scaledToFit()
                    } else {
                        Image(systemName: "nosign").font(.system(size: 26)).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 44, height: 44)
                .grayscale(open ? 0 : 1)
                .opacity(open ? 1 : 0.3)
                Text(open ? hat?.name ?? "不戴" : "\(PetTalk.bondNames[(hat?.level ?? 1) - 1])才能戴")
                    .font(.system(size: 11))
                    .foregroundStyle(open ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 3)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 12).fill(on ? petOrange.opacity(0.2) : Color(uiColor: .tertiarySystemFill)))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(petOrange, lineWidth: on ? 2 : 0))
        }
        .buttonStyle(.plain)
    }
}

// MARK: 合照

/// 今天的成績＋寵物，做成一張圖
@MainActor
enum PetPhoto {
    static let colors: [(Color, Color)] = [
        (Color(red: 1, green: 0.93, blue: 0.80), Color(red: 1, green: 0.76, blue: 0.62)),
        (Color(red: 0.84, green: 0.92, blue: 1), Color(red: 0.66, green: 0.76, blue: 0.98)),
        (Color(red: 0.88, green: 0.97, blue: 0.88), Color(red: 0.62, green: 0.86, blue: 0.76)),
        (Color(red: 0.21, green: 0.23, blue: 0.36), Color(red: 0.09, green: 0.10, blue: 0.19)),
    ]

    static func make(color: Int, books: Bool, words: String) -> UIImage? {
        let render = ImageRenderer(content: PetPhotoCard(color: color, books: books, words: words).frame(width: 540, height: 720))
        render.scale = 2
        render.isOpaque = true
        return render.uiImage
    }

    /// 存到「照片」。只要「加入照片」的權限，看不到使用者的照片
    nonisolated static func save(_ data: Data) async -> String {
        let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard access == .authorized || access == .limited else { return "沒有存照片的權限（設定 → Notee → 照片）" }
        do {
            try await PHPhotoLibrary.shared().performChanges { @Sendable in
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
            }
            return "存到照片了"
        } catch {
            return "存不進照片：\(error.localizedDescription)"
        }
    }
}

struct PetPhotoCard: View {
    let color: Int
    let books: Bool
    let words: String

    var body: some View {
        let pet = PetCenter.shared, study = StudyCenter.shared
        let key = ActivityLog.dayKey(StudyCenter.now())
        let day = study.day(key)
        let dark = color == 3
        let ink = dark ? Color.white : Color(red: 0.17, green: 0.15, blue: 0.20)
        let list = day.books.filter { $0.value >= 60 && !$0.key.isEmpty }.sorted { $0.value > $1.value }.prefix(3)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(StudyCenter.now().formatted(.dateTime.locale(Locale(identifier: "zh_Hant_TW")).year().month().day().weekday(.wide)))
                        .font(.system(size: 19, weight: .medium))
                        .opacity(0.65)
                    Text("今天念了").font(.system(size: 22, weight: .semibold)).padding(.top, 16)
                    Text(StudyText.long(day.seconds)).font(.system(size: 54, weight: .heavy, design: .rounded)).lineLimit(1).minimumScaleFactor(0.6)
                }
                Spacer()
                if let mood = day.mood { Text(mood.face).font(.system(size: 52)) }
            }
            HStack(spacing: 10) {
                if day.fullRounds > 0 { tag("🍅 番茄鐘 \(day.fullRounds) 輪", ink) }
                if day.goal { tag("✅ 達成目標", ink) }
            }
            .padding(.top, 14)
            if books, !list.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(list), id: \.key) { one in
                        HStack {
                            Text(UUID(uuidString: one.key).flatMap { pet.library?.notebook($0)?.title } ?? "筆記本").lineLimit(1)
                            Spacer()
                            Text(StudyText.long(one.value)).monospacedDigit().opacity(0.65)
                        }
                        .font(.system(size: 19, weight: .medium))
                    }
                }
                .padding(18)
                .background(RoundedRectangle(cornerRadius: 18).fill((dark ? Color.white : Color.white).opacity(dark ? 0.1 : 0.5)))
                .padding(.top, 18)
            }
            Spacer(minLength: 12)
            if !words.isEmpty {
                Text(words)
                    .font(.system(size: 21, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color(red: 0.17, green: 0.15, blue: 0.20))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 13)
                    .background(RoundedRectangle(cornerRadius: 22).fill(Color.white))
                    .frame(maxWidth: .infinity)
            }
            HStack(alignment: .bottom, spacing: 6) {
                Spacer(minLength: 0)
                figure(pet.sheet, pet.wear(of: pet.data.current), pet.data.friend == nil ? 210 : 180, .wave)
                if pet.data.friend != nil { figure(pet.friendSheet, pet.wear(of: pet.data.friend), 180, .jump) }
                Spacer(minLength: 0)
            }
            HStack {
                Text(pet.countdown() ?? "")
                Spacer()
                Text("Notee")
            }
            .font(.system(size: 16, weight: .medium))
            .opacity(0.6)
            .padding(.top, 10)
        }
        .foregroundStyle(ink)
        .padding(34)
        .background(LinearGradient(colors: [PetPhoto.colors[color].0, PetPhoto.colors[color].1], startPoint: .top, endPoint: .bottom))
    }

    private func tag(_ text: String, _ ink: Color) -> some View {
        Text(text).font(.system(size: 17, weight: .semibold)).padding(.horizontal, 14).padding(.vertical, 7).background(Capsule().fill(ink.opacity(0.1)))
    }

    @ViewBuilder
    private func figure(_ sheet: PetSheet?, _ wear: PetWear?, _ width: CGFloat, _ action: PetAction) -> some View {
        if let sheet = sheet, let image = PetHatArt.still(sheet, action, 1, wear: wear, width: width) {
            Image(uiImage: image).resizable().scaledToFit().frame(width: width)
        }
    }
}

struct PetPhotoView: View {
    @State private var color = 0
    @State private var books = true
    @State private var words = PetCenter.shared.line(.photo)
    @State private var image: UIImage?
    @State private var file: URL?
    @State private var note: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                if let image = image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 20))
                        .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
                        .frame(maxHeight: 520)
                }
                HStack(spacing: 14) {
                    ForEach(PetPhoto.colors.indices, id: \.self) { i in
                        Button { color = i } label: {
                            Circle()
                                .fill(LinearGradient(colors: [PetPhoto.colors[i].0, PetPhoto.colors[i].1], startPoint: .top, endPoint: .bottom))
                                .frame(width: 36, height: 36)
                                .overlay(Circle().strokeBorder(petOrange, lineWidth: color == i ? 3 : 0))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("底色 \(i + 1)")
                    }
                    Spacer()
                    Button("換一句話") { words = PetCenter.shared.line(.photo) }
                }
                Toggle("寫出念了哪幾本", isOn: $books)
                HStack(spacing: 12) {
                    Button {
                        guard let data = image?.pngData() else { return }
                        Task { note = await PetPhoto.save(data) }
                    } label: {
                        Label("存到照片", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(petOrange)
                    if let file = file {
                        ShareLink(item: file) { Label("分享", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
                            .buttonStyle(.bordered)
                    }
                }
                .controlSize(.large)
                if let note = note { Text(note).font(.callout).foregroundStyle(.secondary) }
            }
            .padding(22)
        }
        .navigationTitle("合照")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(color)\(books)\(words)") { draw() }
    }

    private func draw() {
        image = PetPhoto.make(color: color, books: books, words: words)
        note = nil
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("今天的合照.png")
        file = (try? image?.pngData()?.write(to: url, options: .atomic)) == nil ? nil : url
    }
}

// MARK: 聊天

/// 用 iPad 內建的 Apple 智慧（不連網路、不用帳號）。每一句都開新的 session、帶前面幾句：不會越講越長塞爆
@MainActor
final class PetChat: ObservableObject {
    struct Message: Identifiable {
        let id = UUID()
        let mine: Bool
        var text: String
    }

    @Published var messages: [Message] = []
    @Published private(set) var busy = false
    private var job: Task<Void, Never>?

    /// 個性：自己寫的描述，不引用作品裡的台詞
    private static func nature(_ role: PetRole) -> String {
        switch role {
        case .kaguya: return "活潑、愛撒嬌、什麼都覺得新鮮有趣的女孩，有點任性但很貼心，講話熱情"
        case .anya: return "小小孩，句子很短很簡單，好奇心很強，喜歡花生和冒險，常常驚訝"
        case .pochita: return "像小狗一樣的夥伴，溫柔、話很少，句子短短的，會一直陪在旁邊"
        case .iroha: return "認真、可靠、會照顧人的高中女生，喜歡音樂，講話冷靜但其實很關心你"
        case .pikachu: return "精力充沛的小夥伴，常常在句子開頭或結尾加「皮卡」，直接又熱血"
        case .reze: return "溫柔又愛逗人的女孩，講話輕輕的、有點神祕，偶爾開玩笑"
        case .anyone: return "可愛、親切、會幫人加油的小夥伴"
        }
    }

    static func rules() -> String {
        let pet = PetCenter.shared, study = StudyCenter.shared
        let id = pet.data.current ?? ""
        let day = study.day(ActivityLog.dayKey(Date()))
        var facts = ["現在是 \(Date().formatted(.dateTime.locale(Locale(identifier: "zh_Hant_TW")).month().day().weekday(.wide).hour().minute()))",
                     "他今天念了 \(StudyText.long(day.seconds))"]
        if study.saved.goal > 0 { facts.append("今天的目標是 \(StudyText.long(Double(study.saved.goal) * 60))，\(day.goal ? "已經達到了" : "還沒達到")") }
        if let mood = day.mood { facts.append("他今天的心情：\(mood.title)") }
        if let next = pet.countdown() { facts.append(next) }
        if let friend = pet.data.friend { facts.append("旁邊還有一隻寵物叫\(pet.name(of: friend))") }
        let me = pet.me(of: id)
        return """
        你是使用者 iPad 筆記 App 裡的寵物，名字叫「\(pet.name(of: id))」。個性：\(nature(PetRole.of(id)))。\(me == "我" ? "" : "你用「\(me)」稱呼自己。")
        使用者是正在準備研究所考試的學生，你陪他念書、跟他聊天。
        規則：
        1. 用繁體中文、台灣用語，口語，一次只說一到三句，最多 60 個字。不要條列、不要用 Markdown。
        2. 他累了、煩了，先聽他說、安慰他，不要說教。
        3. 他問功課：會就簡短講，最後提醒他自己再驗算；不確定就老實說不知道。
        4. 不要編造他沒說過的事，也不要說你是 AI 或語言模型。
        你知道的事：\(facts.joined(separator: "；"))。
        """
    }

    func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        messages.append(Message(mine: true, text: text))
        busy = true
        let rules = Self.rules()
        let talk = messages.suffix(9).map { ($0.mine ? "他：" : "你：") + $0.text }.joined(separator: "\n") + "\n你："
        let start = messages.count
        job = Task { @MainActor in
            let error = await Self.reply(rules, talk) { [weak self] part in
                guard let self = self, !Task.isCancelled else { return }
                let clean = Self.clean(part)
                guard !clean.isEmpty else { return }
                if self.messages.count == start { self.messages.append(Message(mine: false, text: clean)) } else { self.messages[start].text = clean }
            }
            if messages.count == start { messages.append(Message(mine: false, text: error ?? "……")) }
            busy = false
        }
    }

    func stop() {
        job?.cancel()
        busy = false
    }

    static func clean(_ s: String) -> String {
        var t = HantTable.shared.convert(s).replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        for head in ["你：", "你:"] where t.hasPrefix(head) { t = String(t.dropFirst(head.count)) }
        if let cut = t.range(of: "\n他：") { t = String(t[..<cut.lowerBound]) }       // 自己接著演兩個人
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 回覆一句，邊想邊給；失敗回給使用者看的話
    private nonisolated static func reply(_ rules: String, _ talk: String, _ part: @escaping @MainActor @Sendable (String) -> Void) async -> String? {
        let session = LanguageModelSession(instructions: rules)
        do {
            for try await one in session.streamResponse(to: talk, options: GenerationOptions(temperature: 0.8)) {
                if Task.isCancelled { return nil }
                await part(one.content)
            }
            return nil
        } catch let error as LanguageModelSession.GenerationError {
            if case .guardrailViolation = error { return "這個話題 Apple 智慧不讓我聊，換一個好不好？" }
            return "剛剛恍神了，再說一次好不好？"
        } catch {
            return "剛剛恍神了，再說一次好不好？"
        }
    }
}

struct PetChatView: View {
    @StateObject private var chat = PetChat()
    @State private var text = ""
    @State private var blocked: String?
    @FocusState private var typing: Bool

    var body: some View {
        let pet = PetCenter.shared
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 12) {
                        hello(pet)
                        ForEach(chat.messages) { bubble($0, pet) }
                        if chat.busy, chat.messages.last?.mine == true {
                            HStack { ProgressView().padding(14).background(RoundedRectangle(cornerRadius: 18).fill(Color(uiColor: .secondarySystemBackground))); Spacer() }
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(18)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: chat.messages.last?.text) { _, _ in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end") } }
            }
            Divider()
            HStack(alignment: .bottom, spacing: 10) {
                TextField("跟\(pet.name(of: pet.data.current))說…", text: $text, axis: .vertical)
                    .lineLimit(1 ... 4)
                    .focused($typing)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 20).fill(Color(uiColor: .secondarySystemBackground)))
                Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.system(size: 34)) }
                    .tint(petOrange)
                    .disabled(chat.busy || blocked != nil || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("送出")
            }
            .padding(14)
            .disabled(blocked != nil)
        }
        .navigationTitle("跟\(pet.name(of: pet.data.current))聊天")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { blocked = VoicePolish.unavailableReason() }
        .onDisappear { chat.stop() }
    }

    private func send() {
        chat.send(text)
        text = ""
    }

    @ViewBuilder
    private func hello(_ pet: PetCenter) -> some View {
        VStack(spacing: 10) {
            if let sheet = pet.sheet, let image = PetHatArt.still(sheet, .wave, 1, wear: pet.wear(of: pet.data.current), width: 110) {
                Image(uiImage: image).resizable().scaledToFit().frame(width: 110)
            }
            if let why = blocked {
                Text("現在還不能聊：\(why)").font(.callout.weight(.semibold)).multilineTextAlignment(.center)
                Text("聊天用的是 iPad 內建的 Apple 智慧，要先在 iPad 的設定裡打開，等它下載完模型。").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else {
                Text("在這台 iPad 上想的，不會傳出去；關掉這一頁就忘記了。牠不是老師，問功課的答案要自己驗算。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                if chat.messages.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(["今天好累", "幫我加油", "陪我聊天"], id: \.self) { one in
                            Button(one) { chat.send(one) }.buttonStyle(.bordered).buttonBorderShape(.capsule)
                        }
                    }
                }
            }
        }
        .padding(.bottom, 8)
    }

    private func bubble(_ one: PetChat.Message, _ pet: PetCenter) -> some View {
        HStack(alignment: .bottom, spacing: 8) {
            if one.mine { Spacer(minLength: 60) } else if let face = pet.data.current.flatMap({ pet.faces[$0] }) {
                Image(uiImage: face).resizable().scaledToFit().frame(width: 30, height: 34)
            }
            Text(one.text)
                .textSelection(.enabled)
                .foregroundStyle(one.mine ? Color.white : Color.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 18).fill(one.mine ? petOrange : Color(uiColor: .secondarySystemBackground)))
            if !one.mine { Spacer(minLength: 60) }
        }
    }
}
