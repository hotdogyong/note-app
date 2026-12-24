import SwiftUI
import UIKit

// NotionLink.swift：跟 Notion 的連線（Notion 匯入分支）：貼金鑰、測試、斷開。設定畫面和選想法的面板用同一份
// 金鑰只在 iPad 的鑰匙圈（NotionKey）：畫面上不會顯示、不會寫進紀錄，也不在 UserDefaults 裡（那些會跟著備份走）

@MainActor
final class NotionLink: ObservableObject {
    static let shared = NotionLink()

    struct Report: Equatable {
        var ok: Bool
        var text: String
    }

    @Published private(set) var hasKey = false
    @Published private(set) var busy = false
    @Published private(set) var report: Report?
    @Published private(set) var waiting = 0              // Notion 叫我們等幾秒（0＝沒有在等）

    /// 自動測試：換成假的 Notion（不連網路、不讀鑰匙圈）
    static var fake: NotionClient.Transport? {
        didSet {
            shared.live = nil
            shared.hasKey = fake != nil || NotionKey.load() != nil
        }
    }

    private var live: NotionClient?                      // 整個 App 共用一個：次數限制才算得準

    private init() { hasKey = NotionKey.load() != nil }

    /// 沒設定過就是 nil
    func client() -> NotionClient? {
        if let live { return live }
        if let fake = Self.fake {
            live = NotionClient(key: "test", transport: fake, onWait: Self.onWait,
                                sleep: { try await Task.sleep(nanoseconds: UInt64(min($0, 0.05) * 1_000_000_000)) })
        } else if let key = NotionKey.load() {
            live = NotionClient(key: key, onWait: Self.onWait)
        }
        return live
    }

    private static let onWait: @Sendable (Int) -> Void = { seconds in
        Task { @MainActor in NotionLink.shared.waiting = seconds }
    }

    /// 貼上金鑰：先問 Notion 對不對，對了才存進鑰匙圈
    func connect(_ pasted: String) async -> Bool {
        let key = NotionKey.clean(pasted)
        guard NotionKey.looksRight(key) else {
            report = Report(ok: false, text: "這看起來不是 Notion 的金鑰。金鑰是一長串英文和數字，開頭是 ntn_（比較舊的是 secret_），中間沒有空白")
            return false
        }
        busy = true
        defer { busy = false }
        do {
            let list = try await NotionClient(key: key).sources()
            if let problem = NotionKey.save(key) {
                report = Report(ok: false, text: problem)
                return false
            }
            live = nil
            hasKey = true
            report = Self.found(list)
            return true
        } catch {
            report = Report(ok: false, text: Self.words(error) + "。金鑰還沒有存起來")
            return false
        }
    }

    func test() async {
        guard let client = client() else {
            report = Report(ok: false, text: NotionError.noKey.text)
            return
        }
        busy = true
        defer { busy = false }
        do {
            report = Self.found(try await client.sources())
        } catch {
            report = Report(ok: false, text: Self.words(error))
        }
    }

    func disconnect() {
        NotionKey.delete()
        live = nil
        hasKey = Self.fake != nil
        report = nil
    }

    private static func found(_ list: [NotionSource]) -> Report {
        guard !list.isEmpty else {
            return Report(ok: false, text: "金鑰是對的，但還看不到任何資料庫。到 Notion 開發者頁面這個連線的 Content access → Edit access 勾選資料庫；剛勾好的要等一下才看得到")
        }
        let names = list.prefix(4).map(\.name).joined(separator: "、")
        return Report(ok: true, text: "連上了，看得到 \(list.count) 個資料庫：\(names)" + (list.count > 4 ? "…" : ""))
    }

    static func words(_ error: Error) -> String { (error as? NotionError)?.text ?? "連線出了問題：\(error.localizedDescription)" }
}

// MARK: - 設定

/// 首頁的設定裡那一格：點進去是下面的步驟
struct NotionSettingsSection: View {
    @ObservedObject private var link = NotionLink.shared

    var body: some View {
        Section {
            NavigationLink {
                Form { NotionSetupSections() }
                    .navigationTitle("Notion")
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                HStack {
                    Label("從 Notion 放想法", systemImage: "square.grid.2x2")
                    Spacer()
                    Text(link.hasKey ? "已連上" : "還沒設定")
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Notion")
        } footer: {
            Text("設定好之後，在白板右上角「＋ → 從 Notion 放想法」選資料庫，想法會一個一個變成方塊攤在白板上。")
        }
    }
}

/// 還沒連上：步驟＋貼金鑰；連上了：測試、斷開
struct NotionSetupSections: View {
    @ObservedObject private var link = NotionLink.shared
    @State private var pasted = ""
    @State private var askOff = false
    var ready: () -> Void = {}

    static let portal = URL(string: "https://app.notion.com/developers/connections")!

    var body: some View {
        if link.hasKey {
            connected
        } else {
            steps
            paste
        }
    }

    private var steps: some View {
        Section {
            NotionStep(1, "打開 Notion 的開發者頁面，按 New connection。取個名字（例如 Notee），Authentication method 選 API token，按 Create connection")
            Link(destination: Self.portal) {
                Label("打開 Notion 開發者頁面", systemImage: "safari")
            }
            NotionStep(2, "在 Configuration 分頁的 Capabilities 只留 Read content，其他的關掉。Notee 只需要讀")
            NotionStep(3, "在 Content access 分頁按 Edit access，勾選你記想法的資料庫。用「關聯」連到別的資料庫的話，那個也要勾")
            NotionStep(4, "回到 Configuration 分頁複製 API token，貼到下面")
        } header: {
            Text("連到 Notion（只要做一次）")
        }
    }

    private var paste: some View {
        Section {
            HStack(spacing: 12) {
                SecureField("貼上 API token", text: $pasted)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(save)
                PasteButton(payloadType: String.self) { strings in
                    let text = strings.first ?? ""
                    Task { @MainActor in pasted = NotionKey.clean(text) }
                }
                .buttonBorderShape(.capsule)
            }
            let empty = NotionKey.clean(pasted).isEmpty
            Button(action: save) {
                HStack {
                    Label("存起來並測試", systemImage: "link")
                        .foregroundStyle(empty ? Color(.tertiaryLabel) : Color.accentColor)
                    if link.busy {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(link.busy || empty)
            if let r = link.report { NotionReport(report: r) }
        } footer: {
            Text("金鑰只存在這台 iPad 的鑰匙圈，不會放進筆記的資料夾、備份，也不會傳到 Notion 以外的地方。Notee 只讀，不會改 Notion 裡的任何東西。")
        }
    }

    private var connected: some View {
        Section {
            Label("已連上 Notion", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Button {
                Task { await link.test() }
            } label: {
                HStack {
                    Label("測試連線", systemImage: "arrow.triangle.2.circlepath")
                    if link.busy {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(link.busy)
            if let r = link.report { NotionReport(report: r) }
            Link(destination: Self.portal) {
                Label("加別的資料庫（開發者頁面 → Content access）", systemImage: "safari")
            }
            Button("斷開 Notion", role: .destructive) { askOff = true }
                .confirmationDialog("斷開 Notion？", isPresented: $askOff, titleVisibility: .visible) {
                    Button("斷開", role: .destructive) { link.disconnect() }
                } message: {
                    Text("只會刪掉這台 iPad 裡的金鑰。白板上的方塊、原文連結都還在，要再匯入時重新貼一次金鑰。")
                }
        } header: {
            Text("連線")
        } footer: {
            Text("金鑰只存在這台 iPad 的鑰匙圈，不會放進筆記的資料夾、備份。Notee 只讀，不會改 Notion 裡的任何東西。")
        }
    }

    private func save() {
        guard !link.busy, !NotionKey.clean(pasted).isEmpty else { return }
        Task {
            if await link.connect(pasted) {
                pasted = ""
                ready()
            }
        }
    }
}

/// 一個步驟：數字＋說明
private struct NotionStep: View {
    let number: Int
    let text: String

    init(_ number: Int, _ text: String) {
        self.number = number
        self.text = text
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(.footnote.weight(.bold).monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.accentColor))
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

private struct NotionReport: View {
    let report: NotionLink.Report

    var body: some View {
        Label {
            Text(report.text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: report.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(report.ok ? Color.green : Color.orange)
        }
    }
}
