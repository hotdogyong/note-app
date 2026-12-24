import SwiftUI
import UIKit

// VoiceWordsPage.swift（v12.17.71，使用者：語音詞庫改成一個一個、可以增加刪除，不要像 md）
// 詞庫的畫面：上面加，下面一個一個的小標籤；點一下可以改、按 × 刪掉（刪錯可以復原）。改了就存，沒有「儲存」。
// 資料、存檔的格式在 VoiceInput.swift 的 VoiceWords。

struct VoiceWordsSheet: View {
    @State private var items = VoiceWords.items()
    @State private var autoTerms = VoiceLearn.autoTerms
    @State private var word = ""
    @State private var heard = ""
    @State private var editing: VoiceWords.Item?
    @State private var query = ""
    @State private var showBuiltIn = false
    @State private var showAuto = false
    @State private var scanning = false
    @State private var gone: Gone?
    @FocusState private var focus: Field?
    @AppStorage(SpokenMath.key) private var mathOn = true
    @AppStorage(VoicePolish.key) private var aiOn = true
    @ObservedObject private var models = VoiceModels.shared
    let close: () -> Void

    private enum Field { case word, heard }

    /// 剛刪掉的，可以復原
    private struct Gone: Equatable {
        let id = UUID()
        let item: VoiceWords.Item
        let auto: Bool
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                Form {
                    addSection.id("add")
                    mySection(scroll)
                    fixSection(scroll)
                    autoSection
                    builtInSection(scroll)
                    settingSection
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "找一個詞")
            .navigationTitle("語音詞庫")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成", action: close) }
            }
            .overlay(alignment: .bottom) { undoBar }
            .animation(.spring(response: 0.3, dampingFraction: 0.86), value: gone)
        }
    }

    // MARK: 加、改

    private var addSection: some View {
        Section {
            HStack(spacing: 10) {
                box("詞", hint: "哈密頓量", text: $word)
                    .focused($focus, equals: .word)
                    .onSubmit(save)
                box("常聽錯成（可以不填）", hint: "哈密頓亮", text: $heard)
                    .focused($focus, equals: .heard)
                    .onSubmit(save)
                VStack(spacing: 6) {
                    Button(editing == nil ? "加入" : "改好", action: save)
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .disabled(word.trimmingCharacters(in: .whitespaces).isEmpty)
                    if editing != nil {
                        Button("不改了", action: stopEditing)
                            .font(.footnote)
                            .buttonStyle(.borderless)
                    }
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text(editing == nil ? "加一個" : "修改「\(editing?.word ?? "")」")
        } footer: {
            Text("只填詞：聽起來像它的時候就用它。兩格都填：聽到右邊那個，一定改成左邊的詞。")
        }
    }

    private func box(_ title: String, hint: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(hint, text: text)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.done)
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(uiColor: .tertiarySystemFill)))
        }
    }

    private func save() {
        let w = word.trimmingCharacters(in: .whitespacesAndNewlines), h = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty else { return }
        if let old = editing { VoiceWords.delete(old) }
        if h.isEmpty || h == w {
            // 一次打好幾個（、隔開）也可以
            for item in VoiceWords.parse(w) { VoiceWords.insert(item) }
        } else {
            VoiceWords.insert(VoiceWords.Item(heard: h, word: w))
        }
        editing = nil
        word = ""
        heard = ""
        query = ""
        focus = .word
        withAnimation(.easeOut(duration: 0.2)) { items = VoiceWords.items() }
    }

    private func edit(_ item: VoiceWords.Item, _ scroll: ScrollViewProxy) {
        editing = item
        word = item.word
        heard = item.heard ?? ""
        withAnimation(.easeInOut(duration: 0.25)) { scroll.scrollTo("add", anchor: .top) }
        focus = .word
    }

    private func stopEditing() {
        editing = nil
        word = ""
        heard = ""
        focus = nil
    }

    private func delete(_ item: VoiceWords.Item) {
        if editing == item { stopEditing() }
        VoiceWords.delete(item)
        withAnimation(.easeOut(duration: 0.2)) { items.removeAll { $0.id == item.id } }
        gone = Gone(item: item, auto: false)
    }

    private func deleteAuto(_ word: String) {
        VoiceLearn.removeAuto(word)
        withAnimation(.easeOut(duration: 0.2)) { autoTerms.removeAll { $0 == word } }
        gone = Gone(item: VoiceWords.Item(heard: nil, word: word), auto: true)
    }

    // MARK: 清單

    private func matches(_ item: VoiceWords.Item) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty || item.word.localizedCaseInsensitiveContains(q) || (item.heard?.localizedCaseInsensitiveContains(q) ?? false)
    }

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    private func fixSection(_ scroll: ScrollViewProxy) -> some View {
        let list = items.filter { $0.heard != nil && matches($0) }
        return Section {
            if list.isEmpty {
                Text(searching ? "沒有符合的" : "還沒有").foregroundStyle(.secondary)
            } else {
                chips(list, scroll)
            }
        } header: {
            Text("聽錯自動改（\(list.count)）")
        }
    }

    private func mySection(_ scroll: ScrollViewProxy) -> some View {
        let list = items.filter { $0.heard == nil && !$0.builtIn && matches($0) }
        return Section {
            if list.isEmpty {
                Text(searching ? "沒有符合的" : "還沒有。在上面加常講的專有名詞、人名").foregroundStyle(.secondary)
            } else {
                chips(list, scroll)
            }
        } header: {
            Text("你加的詞（\(list.count)）")
        }
    }

    private var autoSection: some View {
        let list = autoTerms.filter { matches(VoiceWords.Item(heard: nil, word: $0)) }
        return Section {
            DisclosureGroup("從筆記學到的（\(list.count)）", isExpanded: Binding(get: { showAuto || (searching && !list.isEmpty) }, set: { showAuto = $0 })) {
                if list.isEmpty {
                    Text("還沒有。每天會自動從筆記裡的「中文（英文）」和標題找一次").foregroundStyle(.secondary)
                } else {
                    WordFlow {
                        ForEach(list, id: \.self) { term in
                            WordChip(heard: nil, word: term, edit: nil) { deleteAuto(term) }
                        }
                    }
                    .padding(.vertical, 6)
                }
                Button {
                    scanning = true
                    Task { @MainActor in
                        await VoiceLearn.scanNow()
                        autoTerms = VoiceLearn.autoTerms
                        scanning = false
                    }
                } label: {
                    HStack {
                        Label("現在重新找一次", systemImage: "arrow.clockwise")
                        if scanning { Spacer(); ProgressView() }
                    }
                }
                .disabled(scanning)
            }
        }
    }

    private func builtInSection(_ scroll: ScrollViewProxy) -> some View {
        let list = items.filter { $0.heard == nil && $0.builtIn && matches($0) }
        return Section {
            DisclosureGroup("內建的詞（\(list.count)）", isExpanded: Binding(get: { showBuiltIn || (searching && !list.isEmpty) }, set: { showBuiltIn = $0 })) {
                if list.isEmpty {
                    Text("沒有符合的").foregroundStyle(.secondary)
                } else {
                    chips(list, scroll)
                }
            }
        } footer: {
            Text("物理、數學常用的詞，照你筆記的譯名。用不到的也可以刪。")
        }
    }

    private func chips(_ list: [VoiceWords.Item], _ scroll: ScrollViewProxy) -> some View {
        WordFlow {
            ForEach(list) { item in
                WordChip(heard: item.heard, word: item.word, edit: { edit(item, scroll) }) { delete(item) }
            }
        }
        .padding(.vertical, 6)
    }

    // MARK: 設定

    private var settingSection: some View {
        Section {
            NavigationLink {
                Form { VoiceModelSection() }
                    .navigationTitle("語音輸入的模型")
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                HStack {
                    Text("語音輸入的模型")
                    Spacer()
                    Text(models.usable?.title ?? (models.downloading ? "下載中" : "還沒下載")).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $mathOn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("講數學式自動變成式子")
                    Text("例如「x 平方加 y 平方」").font(.footnote).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $aiOn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Apple 智慧幫忙整理")
                    Text(aiNote).font(.footnote).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("設定")
        }
    }

    private var aiNote: String {
        if aiOn, let why = VoicePolish.unavailableReason() { return "現在不能用：\(why)。會用內建的規則整理" }
        return "講錯改口、贅字、比較長的式子才會用到"
    }

    // MARK: 復原

    @ViewBuilder
    private var undoBar: some View {
        if let g = gone {
            HStack(spacing: 14) {
                Text("刪掉了「\(g.item.word)」").lineLimit(1)
                Button("復原") {
                    if g.auto {
                        VoiceLearn.restoreAuto(g.item.word)
                        autoTerms = VoiceLearn.autoTerms
                    } else {
                        VoiceWords.insert(g.item)
                        items = VoiceWords.items()
                    }
                    gone = nil
                }
                .fontWeight(.semibold)
            }
            .font(.callout)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Capsule().fill(.regularMaterial).shadow(color: .black.opacity(0.15), radius: 8, y: 2))
            .padding(.bottom, 18)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: g.id) {
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                if gone?.id == g.id { gone = nil }
            }
        }
    }

    /// 開詞庫（語音的黑色膠囊、麥克風長按）
    static func present() {
        var holder: UIViewController?
        let sheet = VoiceWordsSheet(close: { holder?.dismiss(animated: true) })
        let vc = UIHostingController(rootView: sheet)
        vc.modalPresentationStyle = .formSheet
        vc.preferredContentSize = CGSize(width: 640, height: 780)
        holder = vc
        Presenter.present(vc)
    }
}

/// 一個詞的小標籤：點字可以改，按 × 刪掉
private struct WordChip: View {
    let heard: String?
    let word: String
    let edit: (() -> Void)?
    let delete: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button {
                edit?()
            } label: {
                HStack(spacing: 6) {
                    if let heard = heard {
                        Text(heard).foregroundStyle(.secondary)
                        Image(systemName: "arrow.right").font(.caption2.weight(.bold)).foregroundStyle(.tertiary)
                    }
                    Text(word).foregroundStyle(Color.primary)
                }
                .font(.callout)
                .lineLimit(1)
                .padding(.leading, 14)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .disabled(edit == nil)
            Button(action: delete) {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 36)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("刪掉「\(word)」")
        }
        .buttonStyle(.plain)
        .background(Capsule().fill(Color(uiColor: .tertiarySystemFill)))
    }
}

/// 一個接一個往右排，放不下就換行
private struct WordFlow: Layout {
    var gap: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        arrange(subviews, width: proposal.width ?? 520).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        let spots = arrange(subviews, width: bounds.width).spots
        for (view, spot) in zip(subviews, spots) {
            view.place(at: CGPoint(x: bounds.minX + spot.x, y: bounds.minY + spot.y), proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (spots: [CGPoint], size: CGSize) {
        var spots: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + size.width > width {
                x = 0
                y += line + gap
                line = 0
            }
            spots.append(CGPoint(x: x, y: y))
            x += size.width + gap
            line = max(line, size.height)
            widest = max(widest, x - gap)
        }
        return (spots, CGSize(width: min(widest, width), height: y + line))
    }
}
