import SwiftUI
import UIKit
import PhotosUI
import WebKit
import Combine
import UniformTypeIdentifiers

// PetPage.swift（v12.17.71）：寵物的設定：養哪一隻、加一隻（petdex 的連結、網站上挑、自己的圖）、考試倒數、牠要做哪些事。
// 點寵物 →「換一隻、設定」，或首頁的設定 → 寵物。

struct PetPage: View {
    let close: () -> Void

    var body: some View {
        NavigationStack {
            PetForm()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("完成", action: close) }
                }
        }
    }

    static func present() {
        var holder: UIViewController?
        let vc = UIHostingController(rootView: PetPage(close: { holder?.dismiss(animated: true) }))
        vc.modalPresentationStyle = .formSheet
        vc.preferredContentSize = CGSize(width: 620, height: 820)
        holder = vc
        Presenter.present(vc)
    }
}

struct PetForm: View {
    @ObservedObject private var pet = PetCenter.shared
    @ObservedObject private var study = StudyCenter.shared
    @State private var link = ""
    @State private var problem: String?
    @State private var busy = false
    @State private var showWeb = false
    @State private var photo: PhotosPickerItem?
    @State private var pickFile = false

    var body: some View {
        Form {
            petsSection
            Section {
                NavigationLink {
                    StudyForm()
                } label: {
                    Label("番茄鐘、每天的目標", systemImage: "timer")    // v12.17.73
                }
                NavigationLink { PetWearForm() } label: { Label("戴東西", systemImage: "crown") }
                NavigationLink { PetBagList() } label: { Label("圖鑑（\(pet.data.treasures.count)／\(PetTreasure.all.count)）", systemImage: "backpack") }
            } footer: {
                Text("\(study.saved.modes.map(\.title).joined(separator: "、"))（念書／休息）" + (study.saved.goal > 0 ? "，每天念 \(StudyText.long(Double(study.saved.goal) * 60))" : ""))
            }
            addSection
            examSection
            habitSection
        }
        .navigationTitle("寵物")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { pet.loadFaces() }
        .onChange(of: pet.data.pets.map(\.id)) { _, _ in pet.loadFaces() }
        .onChange(of: photo) { _, item in
            guard let item = item else { return }
            photo = nil
            work {
                guard let data = try? await item.loadTransferable(type: Data.self) else { return "這張照片讀不出來" }
                return await pet.addOwn(data)
            }
        }
        .sheet(isPresented: $showWeb) { PetWebSheet() }
        .fileImporter(isPresented: $pickFile, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            work {
                let ok = url.startAccessingSecurityScopedResource()
                defer { if ok { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else { return "這個檔案讀不出來" }
                return await pet.addOwn(data)
            }
        }
    }

    /// 做一件要等的事，失敗就把原因寫出來
    private func work(_ job: @escaping @MainActor () async -> String?) {
        guard !busy else { return }
        busy = true
        problem = nil
        Task { @MainActor in
            problem = await job()
            busy = false
        }
    }

    // MARK: 養哪一隻

    private var petsSection: some View {
        Section {
            if pet.data.pets.isEmpty {
                Text(pet.working ?? "還沒有寵物。連上網路會先下載 \(PetCenter.starters.count) 隻，也可以在下面自己加。")
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 106), spacing: 10)], spacing: 10) {
                    ForEach(pet.data.pets) { info in
                        PetCard(info: info, face: pet.faces[info.id], chosen: pet.data.current == info.id) { pet.choose(info.id) }
                            .contextMenu {
                                Button {
                                    TextPrompt.show(title: "叫牠什麼名字", initial: info.name) { pet.rename(info.id, $0) }
                                } label: {
                                    Label("改名字", systemImage: "pencil")
                                }
                                Button(role: .destructive) {
                                    pet.remove(info)
                                } label: {
                                    Label("拿掉這一隻", systemImage: "trash")
                                }
                            }
                    }
                }
                .padding(.vertical, 6)
                if let id = pet.data.current { bondRow(id) }
                if pet.data.pets.count > 1 {
                    Toggle("兩隻一起出來", isOn: Binding(get: { pet.data.friend != nil }, set: { pet.setPaired($0) }))
                    if pet.data.friend != nil {
                        Picker("另一隻是誰", selection: Binding(get: { pet.data.friend ?? "" }, set: { pet.data.friend = $0; pet.refreshBuddy() })) {
                            ForEach(pet.data.pets.filter { $0.id != pet.data.current }) { Text($0.name).tag($0.id) }
                        }
                        Toggle("筆記本、白板裡也兩隻一起", isOn: Binding(get: { pet.data.friendInNote }, set: { pet.data.friendInNote = $0; pet.refreshBuddy() }))
                    }
                }
            }
            if !pet.data.waiting.isEmpty, pet.working == nil, !pet.data.pets.isEmpty {
                Button {
                    pet.fetchStarters()
                } label: {
                    Label("還有 \(pet.data.waiting.count) 隻沒下載到，再試一次", systemImage: "arrow.down.circle")
                }
            }
        } header: {
            Text("養哪一隻")
        } footer: {
            Text("點一下就換。長按可以改名字、拿掉。")
        }
    }

    /// 跟現在這一隻多熟（v12.17.73）
    private func bondRow(_ id: String) -> some View {
        let seconds = study.bond(id)
        let level = PetTalk.bondLevel(seconds)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("跟\(pet.name)")
                HStack(spacing: 2) {
                    ForEach(1 ..< 6) { i in
                        Image(systemName: i <= level ? "heart.fill" : "heart")
                            .font(.system(size: 13))
                            .foregroundStyle(i <= level ? Color.pink : Color.secondary.opacity(0.5))
                    }
                }
                Spacer()
                Text(PetTalk.bondNames[level - 1]).foregroundStyle(.secondary)
            }
            Text(PetTalk.bondLeft(seconds).map { "再一起念 \(StudyText.long($0))就會更熟，牠會多說一些話" } ?? "一起念了 \(StudyText.long(seconds))")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    // MARK: 加一隻

    private var addSection: some View {
        Section {
            Button {
                showWeb = true
            } label: {
                Label("到 petdex 網站上挑", systemImage: "safari")
            }
            HStack(spacing: 10) {
                TextField("貼上寵物的連結（petdex.dev/pets/…）", text: $link)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .onSubmit(addLink)
                if link.isEmpty {
                    PasteButton(payloadType: String.self) { strings in
                        guard let text = strings.first else { return }
                        Task { @MainActor in
                            link = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            addLink()
                        }
                    }
                    .labelStyle(.titleOnly)
                    .buttonBorderShape(.capsule)
                } else {
                    Button("加進來", action: addLink)
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .disabled(busy)
                }
            }
            PhotosPicker(selection: $photo, matching: .images) {
                Label("用照片裡的一張圖", systemImage: "photo")
            }
            Button {
                pickFile = true
            } label: {
                Label("用「檔案」裡的圖", systemImage: "folder")
            }
            if busy || pet.working != nil {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(pet.working ?? "處理中…").foregroundStyle(.secondary)
                }
            }
            if let problem = problem ?? pet.problem {
                Text(problem).foregroundStyle(.red)
            }
        } header: {
            Text("加一隻")
        } footer: {
            Text("petdex 的圖是網友畫的，只會存在這台 iPad。自己的圖給一張就好：會自動去背景，再用程式讓牠走路、跳。要動作真的不一樣，就用 petdex 那種動作圖（8 欄 × 9 列、每格 192×208、背景透明）。")
        }
    }

    private func addLink() {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        work {
            let why = await pet.adopt(text)
            if why == nil { link = "" }
            return why
        }
    }

    // MARK: 考試倒數

    private var examSection: some View {
        Section {
            ForEach($pet.data.exams) { $exam in
                HStack {
                    TextField("名稱（例如 台大物理所）", text: $exam.name)
                    DatePicker("日期", selection: $exam.day, displayedComponents: .date).labelsHidden()
                    Button {
                        pet.data.exams.removeAll { $0.id == exam.id }
                    } label: {
                        Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("刪掉這一場")
                }
            }
            Button {
                let last = pet.data.exams.map(\.day).max() ?? Date()
                pet.data.exams.append(PetExam(name: "", day: Calendar.current.date(byAdding: .day, value: 7, to: last) ?? last))
            } label: {
                Label("加一場考試", systemImage: "plus")
            }
        } header: {
            Text("考試倒數")
        } footer: {
            Text("每天第一次打開、或點牠的時候，會說最近的一場還有幾天。")
        }
    }

    // MARK: 要做哪些事

    private var habitSection: some View {
        Section {
            Toggle("讓寵物出現", isOn: Binding(get: { pet.data.on }, set: { pet.data.on = $0; pet.refresh() }))
            Toggle("筆記本、白板裡也出現", isOn: Binding(get: { pet.data.inNotebook }, set: { pet.data.inNotebook = $0; pet.refresh() }))
            Toggle("筆記本、白板裡也自己走來走去", isOn: $pet.data.walkInNote)
                .disabled(!pet.data.inNotebook)
            Picker("大小", selection: Binding(get: { pet.data.size }, set: { pet.data.size = $0; pet.refresh() })) {
                Text("小").tag(0)
                Text("中").tag(1)
                Text("大").tag(2)
            }
            Toggle("自己會說話", isOn: $pet.data.talk)
            Toggle("每天拿一頁以前寫的來複習", isOn: $pet.data.review)
            Toggle("每天寫日記", isOn: $pet.data.diary)
            Toggle("我不在的時候出門帶東西回來", isOn: $pet.data.trips)
            Picker("連續念多久叫我休息", selection: $pet.data.restMinutes) {
                Text("不要").tag(0)
                Text("25 分鐘").tag(25)
                Text("50 分鐘").tag(50)
                Text("90 分鐘").tag(90)
            }
        } header: {
            Text("牠會做的事")
        } footer: {
            Text("點牠會幫你加油，再點一下換一句（6 隻各有自己的口吻）；按住可以摸牠，拖著走、用力甩出去都可以。寫字時跟著忙、翻頁時跟著看、太久沒動會睡著。寫到牠旁邊會自己跑開，Pencil 不會點到牠。複習的頁挑隔了 1、3、7、14、30、60 天沒動的。")
        }
    }
}

/// 一隻的卡片
private struct PetCard: View {
    let info: PetInfo
    let face: UIImage?
    let chosen: Bool
    let pick: () -> Void

    var body: some View {
        Button(action: pick) {
            VStack(spacing: 3) {
                Group {
                    if let face = face {
                        Image(uiImage: face).resizable().scaledToFit()
                    } else {
                        ProgressView()
                    }
                }
                .frame(width: 78, height: 84)
                Text(info.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                Text(info.author.isEmpty ? " " : info.author)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(chosen ? Color.accentColor.opacity(0.13) : Color(uiColor: .tertiarySystemFill)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(chosen ? Color.accentColor : Color.clear, lineWidth: 2.5))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(info.name + (chosen ? "，現在養的" : ""))
    }
}

// MARK: - 在網站上挑

/// petdex 的網站：點進某一隻，右上角的「養這一隻」就可以按
struct PetWebSheet: View {
    @StateObject private var web = PetWeb()
    @ObservedObject private var pet = PetCenter.shared
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            PetWebView(web: web)
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .bottom) {
                    if let text = busy ? (pet.working ?? "加進來…") : problem ?? (web.slug == nil ? "點進喜歡的那一隻，再按右上角「養這一隻」" : nil) {
                        Text(text)
                            .font(.callout.weight(.medium))
                            .padding(.horizontal, 18)
                            .padding(.vertical, 11)
                            .background(Capsule().fill(.regularMaterial))
                            .padding(.bottom, 26)
                            .allowsHitTesting(false)
                    }
                }
                .navigationTitle("petdex.dev")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("關閉") { dismiss() } }
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            web.view.goBack()
                        } label: {
                            Image(systemName: "chevron.backward")
                        }
                        .disabled(!web.canGoBack)
                        .accessibilityLabel("上一頁")
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("養這一隻", action: adopt)
                            .disabled(web.slug == nil || busy)
                    }
                }
        }
    }

    private func adopt() {
        guard let slug = web.slug else { return }
        busy = true
        problem = nil
        Task { @MainActor in
            problem = await pet.adopt(slug)
            busy = false
            if problem == nil { dismiss() }
        }
    }
}

@MainActor
final class PetWeb: ObservableObject {
    @Published private(set) var slug: String?
    @Published private(set) var canGoBack = false
    let view: WKWebView
    private var watching: [AnyCancellable] = []

    init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()             // 只是來挑圖，不留資料
        view = WKWebView(frame: .zero, configuration: config)
        view.allowsBackForwardNavigationGestures = true
        // 網站換頁不會整頁重新載入，所以看網址變了沒有
        view.publisher(for: \.url).sink { [weak self] url in
            self?.slug = url.flatMap { PetDex.isPetdex($0) ? PetDex.slug(from: $0.absoluteString) : nil }
        }.store(in: &watching)
        view.publisher(for: \.canGoBack).sink { [weak self] on in self?.canGoBack = on }.store(in: &watching)
        view.load(URLRequest(url: PetDex.home))
    }
}

private struct PetWebView: UIViewRepresentable {
    let web: PetWeb
    func makeUIView(context: Context) -> WKWebView { web.view }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
