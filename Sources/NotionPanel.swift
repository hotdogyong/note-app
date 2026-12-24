import SwiftUI
import UIKit

// NotionPanel.swift：從 Notion 選想法、檢查更新的畫面（Notion 匯入分支）
//   - 選想法：NotionPickSheet（資料在 NotionPicker.swift）；新舊比對在 NotionCompare.swift；連線設定在 NotionLink.swift
//   - 筆記本外框只掛一個 NotionSheets（NotebookEditor.swift）

// MARK: - 筆記本外框要掛的

/// 選想法、新舊比對的面板，和「檢查更新」時下面那條膠囊
struct NotionSheets: ViewModifier {
    @ObservedObject var model: NotebookModel

    func body(content: Content) -> some View {
        content
            .sheet(item: $model.notionPick, onDismiss: { model.documentView?.refocus() }) { _ in
                if let view = model.documentView { NotionPickSheet(host: view) }
            }
            .sheet(item: $model.notionCompare, onDismiss: { model.documentView?.refocus() }) { request in
                if let view = model.documentView { NotionCompareSheet(host: view, boxes: request.boxes) }
            }
            .overlay(alignment: .bottom) {
                NotionCapsule(model: model)
                    .animation(.snappy(duration: 0.28), value: model.notionStatus)
            }
    }
}

/// 「檢查 Notion 更新」的進度和結果
struct NotionStatus: Equatable {
    var text: String
    var busy = false
    var boxes: [UUID] = []               // 原文改過的方塊
}

private struct NotionCapsule: View {
    @ObservedObject var model: NotebookModel
    @ObservedObject private var link = NotionLink.shared

    var body: some View {
        if let s = model.notionStatus {
            HStack(spacing: 14) {
                if s.busy {
                    ProgressView()
                } else {
                    Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.orange)
                }
                Text(s.busy && link.waiting > 0 ? "Notion 請我們等 \(link.waiting) 秒" : s.text)
                    .font(.callout.monospacedDigit())
                    .lineLimit(2)
                if s.busy {
                    Button("取消") { model.documentView?.stopNotionCheck() }
                        .buttonStyle(.bordered)
                } else {
                    if !s.boxes.isEmpty {
                        Button("看差別") {
                            model.notionStatus = nil
                            model.notionCompare = NotionCompareRequest(boxes: s.boxes)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Button {
                        model.notionStatus = nil
                    } label: {
                        Image(systemName: "xmark").font(.footnote.weight(.bold))
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .accessibilityLabel("關掉")
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .modifier(GlassCapsule())
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

extension NotebookView {
    /// 「＋ → 從 Notion 放想法」
    func openNotionPicker() {
        guard isBoard, !readOnly else { return }
        endTextSelection()
        model.notionStatus = nil
        model.notionPick = NotionPickRequest()
    }

    /// 等著決定要不要換的方塊，由上往下。folded：收合在區塊裡的有幾個（要先展開才換得了）
    func notionWaiting() -> (boxes: [UUID], folded: Int) {
        guard let id = model.notebook.rows.first?.pages.first?.id else { return ([], 0) }
        let here = model.texts(of: id).filter { $0.notion?.newer != nil }
        let pages = Set(here.compactMap { $0.notion?.page })
        let folded = notionOnBoard().filter { $0.value.notion?.newer != nil && !pages.contains($0.key) }.count
        return (here.sorted { ($0.y, $0.x) < ($1.y, $1.x) }.map(\.id), folded)
    }

    /// 「＋ → 檢查 Notion 更新」：這張白板上的想法，原文有沒有改過
    func checkNotionUpdates() {
        guard isBoard, !readOnly, model.notionCheck == nil else { return }
        guard let client = NotionLink.shared.client() else { return openNotionPicker() }       // 還沒連上：那裡有步驟
        endTextSelection()
        model.notionStatus = NotionStatus(text: "看看 Notion 上有沒有改過", busy: true)
        model.notionCheck = Task { @MainActor [weak self] in
            var problem: String?
            do {
                guard let host = self else { return }
                _ = try await NotionChecker.checkAll(client: client, host: host)
            } catch {
                problem = NotionLink.words(error)
            }
            guard let self, !Task.isCancelled else { return }
            self.model.notionCheck = nil
            if let problem {
                self.model.notionStatus = NotionStatus(text: problem)
                return
            }
            let (boxes, folded) = self.notionWaiting()
            if boxes.isEmpty, folded == 0 {
                self.model.notionStatus = nil
                self.showMessage("checkmark.circle", "Notion 上的原文都沒有改過", hold: 1.6)
            } else if boxes.isEmpty {
                self.model.notionStatus = NotionStatus(text: "\(folded) 個想法的原文有更新，收合在區塊裡，展開區塊後再看")
            } else {
                let more = folded > 0 ? "（另外 \(folded) 個收合在區塊裡）" : ""
                self.model.notionStatus = NotionStatus(text: "\(boxes.count) 個想法的原文有更新" + more, boxes: boxes)
            }
        }
    }

    func stopNotionCheck() {
        model.notionCheck?.cancel()
        model.notionCheck = nil
        model.notionStatus = nil
    }

    /// 跳到白板上的某個想法，閃一下（收合在區塊裡的就跳到那個區塊）
    func showNotionIdea(_ page: String) {
        guard let pv = boardPV else { return }
        guard let t = model.texts(of: pv.page.id).first(where: { $0.notion?.page == page }) else {
            func holds(_ f: BoardFrame) -> Bool {
                guard let s = f.stash else { return false }
                return s.texts.contains { $0.notion?.page == page } || s.frames.contains { holds($0) }
            }
            guard let f = (model.notebook.frames ?? []).first(where: { holds($0) }) else { return }
            jumpToFrame(f.id)
            showMessage("rectangle.compress.vertical", "收在「\(f.name)」這個區塊裡，展開就看得到", hold: 1.8)
            return
        }
        let r = PageRenderer.textFrameRect(t, page: pv.page)
        rememberPlace(before: nil)
        boardShow(center: CGPoint(x: r.midX, y: r.midY), zoom: min(max(zoom, boardZoom100 * 0.7), boardZoom100 * 1.6))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, let pv = self.boardPV else { return }
            let s = pv.bounds.width / max(pv.page.spec.width, 1)
            let local = CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s)
            let ring = UIView(frame: pv.convert(local, to: self).insetBy(dx: -6, dy: -6))
            ring.isUserInteractionEnabled = false
            ring.layer.borderColor = UIColor.systemYellow.cgColor
            ring.layer.borderWidth = 3
            ring.layer.cornerRadius = 12
            self.addSubview(ring)
            UIView.animate(withDuration: 0.5, delay: 1.2, options: [], animations: { ring.alpha = 0 }, completion: { _ in ring.removeFromSuperview() })
        }
    }
}

// MARK: - 選想法

struct NotionPickSheet: View {
    @StateObject private var picker: NotionPicker
    @ObservedObject private var link = NotionLink.shared
    @Environment(\.dismiss) private var dismiss
    @State private var compare: NotionCompareRequest?

    init(host: NotebookView) {
        _picker = StateObject(wrappedValue: NotionPicker(host: host))
    }

    private var busy: Bool { picker.work != nil }

    var body: some View {
        NavigationStack {
            content
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { tools }
        }
        .presentationSizing(.page)
        .interactiveDismissDisabled(busy)
        .onAppear { picker.start() }
        .onDisappear { picker.stop() }
        .onChange(of: picker.finished) { _, said in
            guard let said else { return }
            let host = picker.host
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                host?.showMessage("tray.and.arrow.down", said, hold: 3)
            }
        }
        .sheet(item: $compare, onDismiss: { picker.refresh() }) { request in
            if let host = picker.host { NotionCompareSheet(host: host, boxes: request.boxes) }
        }
        .alert("有 \(picker.misses.count) 個抓不到", isPresented: $picker.asking) {
            Button("再試一次") { picker.retry() }
            if picker.restCount > 0 {
                Button("先放其他 \(picker.restCount) 個") { picker.placeRest() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(picker.missText)
        }
    }

    @ViewBuilder private var content: some View {
        if !link.hasKey {
            Form { NotionSetupSections(ready: { picker.reconnected() }) }
                .navigationTitle("從 Notion 放想法")
        } else if picker.source == nil {
            sourceList
                .navigationTitle("從哪個資料庫放想法？")
        } else {
            ideas
                .navigationTitle(picker.source?.name ?? "")
        }
    }

    @ToolbarContentBuilder private var tools: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("取消") { dismiss() }
                .disabled(busy)
        }
        if link.hasKey, picker.source != nil {
            ToolbarItem(placement: .principal) { sourceMenu }
        }
        if link.hasKey {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    picker.reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(busy || picker.loading || picker.finding)
                .accessibilityLabel("重新整理")
            }
        }
    }

    /// 中間的標題：點了換資料庫
    private var sourceMenu: some View {
        Menu {
            ForEach(picker.sources) { s in
                Button {
                    if s.id != picker.source?.id { picker.choose(s) }
                } label: {
                    if s.id == picker.source?.id {
                        Label(s.shown, systemImage: "checkmark")
                    } else {
                        Text(s.shown)
                    }
                }
            }
            Divider()
            Button {
                picker.reloadSources()
            } label: {
                Label("重新找一次資料庫", systemImage: "arrow.clockwise")
            }
        } label: {
            HStack(spacing: 6) {
                Text(picker.source?.shown ?? "")
                    .font(.headline)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(Color.primary)
            .contentShape(Rectangle())
        }
        .disabled(busy)
    }

    // MARK: 還沒選資料庫

    private var sourceList: some View {
        List {
            if let p = picker.problem { trouble(p) }
            Section {
                ForEach(picker.sources) { s in
                    Button {
                        picker.choose(s)
                    } label: {
                        HStack(spacing: 14) {
                            Group {
                                if let icon = s.icon { Text(icon) } else { Image(systemName: "tablecells").foregroundStyle(Color(.secondaryLabel)) }
                            }
                            .font(.title3)
                            .frame(width: 30)
                            Text(s.name).foregroundStyle(Color.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Color(.tertiaryLabel))
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                }
            } footer: {
                if !picker.sources.isEmpty {
                    Text("找不到想要的資料庫：到 Notion 開發者頁面，這個連線的 Content access → Edit access 把它勾起來，再按右上角重新整理。剛勾好的要等一下才會出現。")
                }
            }
        }
        .overlay {
            if picker.finding && picker.sources.isEmpty {
                ProgressView("看看有哪些資料庫…")
            } else if picker.sources.isEmpty && picker.problem == nil {
                ContentUnavailableView {
                    Label("還看不到任何資料庫", systemImage: "tablecells")
                } description: {
                    Text("到 Notion 開發者頁面，這個連線的 Content access → Edit access 勾選你記想法的資料庫。剛勾好的要等一下才會出現。")
                } actions: {
                    Link("打開 Notion 開發者頁面", destination: NotionSetupSections.portal)
                    Button("重新整理") { picker.reloadSources() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    // MARK: 清單

    private var ideas: some View {
        List {
            if let p = picker.problem { trouble(p) }
            if picker.newerCount > 0 { newsRow }
            ForEach(picker.shown) { r in
                NotionIdeaRow(row: r, mark: picker.mark(r.id), on: picker.picked.contains(r.id), tags: picker.tags(r),
                              toggle: { picker.toggle(r.id) }, look: { look(r.id) })
            }
            if picker.cutOff {
                Text("Notion 一次最多給 10,000 個，比較舊的沒有列出來。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .listStyle(.plain)
        .disabled(busy)
        .opacity(busy ? 0.45 : 1)
        .overlay { emptyNote }
        .searchable(text: $picker.search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜尋標題")
        .autocorrectionDisabled()
        .safeAreaInset(edge: .top, spacing: 0) { top }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottom }
        .animation(.snappy(duration: 0.25), value: busy)
    }

    private func look(_ id: String) {
        if picker.mark(id) == .newer, let box = picker.box(id) {
            compare = NotionCompareRequest(boxes: [box])
            return
        }
        let host = picker.host
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { host?.showNotionIdea(id) }
    }

    /// 篩選、全選、勾了幾個：固定在上面，捲到哪裡都看得到
    private var top: some View {
        VStack(spacing: 0) {
            chips
            if !picker.rows.isEmpty || picker.problem == nil {
                listHeader
                    .padding(.horizontal, 20)
                    .padding(.top, picker.tagFields.isEmpty && picker.marks.isEmpty ? 10 : 5)
                    .padding(.bottom, 10)
            }
        }
        .disabled(busy)
        .opacity(busy ? 0.45 : 1)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var listHeader: some View {
        HStack(spacing: 14) {
            Button(picker.allPicked ? "全不選" : "全選") { picker.toggleAll() }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderless)
                .disabled(!picker.anyPickable)
            Text(picker.countText)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if picker.loading { ProgressView().controlSize(.small) }
        }
    }

    /// 有方塊的原文改過了
    private var newsRow: some View {
        HStack(spacing: 14) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.title3)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(picker.newerCount) 個方塊的原文有更新")
                Text("白板上的還是你原本那份，要不要換由你決定")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("看差別") { compare = NotionCompareRequest(boxes: picker.newerBoxes) }
                .buttonStyle(.bordered)
                .disabled(picker.newerBoxes.isEmpty)
        }
        .padding(.vertical, 4)
    }

    private func trouble(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if picker.keyRefused {
                Button("重新貼金鑰") { link.disconnect() }.buttonStyle(.bordered)
            } else {
                Button("再試一次") { picker.reload() }.buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder private var emptyNote: some View {
        if picker.shown.isEmpty && picker.problem == nil {
            if picker.loading {
                ProgressView("讀取清單…")
            } else if picker.rows.isEmpty {
                ContentUnavailableView("這個資料庫裡還沒有東西", systemImage: "tray", description: Text("在 Notion 寫好之後，按右上角重新整理。"))
            } else {
                ContentUnavailableView {
                    Label("沒有符合的想法", systemImage: "magnifyingglass")
                } actions: {
                    Button("清掉搜尋和篩選") {
                        picker.search = ""
                        picker.clearFilters()
                    }
                }
            }
        }
    }

    // MARK: 篩選（一排放不下可以左右滑）

    @ViewBuilder private var chips: some View {
        if !picker.tagFields.isEmpty || !picker.marks.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if !picker.marks.isEmpty { scopeChip }
                    ForEach(picker.tagFields) { f in
                        NotionFilterChip(field: f, chosen: chosen(f.id))
                    }
                    if picker.filtering {
                        Button("清掉篩選") { picker.clearFilters() }
                            .font(.subheadline)
                            .padding(.horizontal, 6)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
            }
        }
    }

    private func chosen(_ field: String) -> Binding<Set<String>> {
        Binding(get: { picker.filters[field] ?? [] }, set: { picker.filters[field] = $0.isEmpty ? nil : $0 })
    }

    private var scopeChip: some View {
        Menu {
            Picker("白板", selection: $picker.scope) {
                ForEach(NotionPicker.Scope.allCases) { Text($0.name).tag($0) }
            }
        } label: {
            NotionChip(title: "白板", value: picker.scope == .all ? nil : picker.scope.name)
        }
    }

    // MARK: 怎麼放

    private var bottom: some View {
        Group {
            if let w = picker.work { progress(w) } else { options }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func progress(_ w: NotionPicker.Work) -> some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text(link.waiting > 0 ? "Notion 請我們等 \(link.waiting) 秒" : w.text)
                    .font(.subheadline.monospacedDigit())
                    .contentTransition(.numericText())
                ProgressView(value: min(max(w.part, 0), 1))
            }
            .animation(.easeOut(duration: 0.2), value: w)
            Button("取消") { picker.cancel() }
                .buttonStyle(.bordered)
                .controlSize(.large)
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let t = picker.linkHint { note(t, warn: true) }
            if let t = picker.longWait { note(t, warn: false) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    choices
                    Spacer(minLength: 20)
                    placeButton
                }
                VStack(spacing: 10) {
                    ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 8) { choices } }
                    placeButton
                }
            }
        }
    }

    private func note(_ text: String, warn: Bool) -> some View {
        Label(text, systemImage: warn ? "exclamationmark.triangle" : "clock")
            .font(.footnote)
            .foregroundStyle(warn ? Color.orange : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var choices: some View {
        Menu {
            Picker("分群", selection: $picker.group) {
                Text("不分群").tag(NotionGroup.none)
                Text("全部放進一個「新加入」區塊").tag(NotionGroup.fresh)
                ForEach(picker.tagFields) { f in Text("照「\(f.name)」").tag(NotionGroup.field(f.id)) }
            }
        } label: {
            NotionChip(title: "分群", value: groupName, icon: "rectangle.3.group")
        }
        .fixedSize()
        Menu {
            Picker("顯示", selection: $picker.peek) {
                ForEach(TextPeek.choices, id: \.name) { c in Text(c.name).tag(c.rows) }
            }
        } label: {
            NotionChip(title: "顯示", value: TextPeek.choices.first { $0.rows == picker.peek }?.name ?? "標題＋\(picker.peek ?? 0) 行", icon: "text.alignleft")
        }
        .fixedSize()
        if picker.hasRelations {
            Button {
                picker.links.toggle()
            } label: {
                NotionChip(title: picker.links ? "關聯畫成線" : "關聯不畫線", value: nil, icon: "point.topleft.down.to.point.bottomright.curvepath",
                           on: picker.links, arrow: false)
            }
            .fixedSize()
        }
    }

    private var groupName: String {
        switch picker.group {
        case .none: return "不分"
        case .fresh: return "新加入"
        case .field(let id): return picker.fields.first { $0.id == id }?.name ?? "不分"
        }
    }

    private var placeButton: some View {
        Button {
            picker.place()
        } label: {
            Text(picker.picked.isEmpty ? "先勾想法" : "放上白板（\(picker.picked.count)）")
                .fontWeight(.semibold)
                .monospacedDigit()
                .padding(.horizontal, 10)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .disabled(picker.picked.isEmpty)
        .keyboardShortcut(.return, modifiers: .command)
        .fixedSize()
    }
}

extension NotionPicker {
    var restCount: Int { max(chosenCount - misses.count, 0) }

    var missText: String {
        var lines = misses.prefix(5).map { "「\($0.row.plain.isEmpty ? "沒有標題" : String($0.row.plain.prefix(24)))」\($0.why)" }
        if misses.count > 5 { lines.append("還有 \(misses.count - 5) 個") }
        return lines.joined(separator: "\n")
    }

    var newerCount: Int { marks.values.lazy.filter { $0 == .newer }.count }
    var newerBoxes: [UUID] { host?.notionWaiting().boxes ?? [] }

    /// 這個想法在白板上的方塊（收合在區塊裡的不算）
    func box(_ page: String) -> UUID? {
        guard let host, let id = host.model.notebook.rows.first?.pages.first?.id else { return nil }
        return host.model.texts(of: id).first { $0.notion?.page == page && $0.notion?.newer != nil }?.id
    }
}

// MARK: - 一列

private struct NotionIdeaRow: View {
    let row: NotionRow
    let mark: NotionPicker.Mark
    let on: Bool
    let tags: [NotionOption]
    let toggle: () -> Void
    let look: () -> Void

    private var free: Bool { mark == .new || mark == .gone }

    var body: some View {
        HStack(spacing: 14) {
            Button(action: toggle) {
                HStack(spacing: 14) {
                    Image(systemName: on ? "checkmark.circle.fill" : (free ? "circle" : "checkmark"))
                        .font(free ? .title2 : .body.weight(.semibold))
                        .foregroundStyle(on ? Color.accentColor : Color(.tertiaryLabel))
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 6) {
                        title
                        if !tags.isEmpty { NotionTags(tags: tags) }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!free)
            state
        }
        .padding(.vertical, 5)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var title: some View {
        Text((row.icon.map { $0 + " " } ?? "") + (row.plain.isEmpty ? "沒有標題" : row.plain))
            .foregroundStyle(row.plain.isEmpty || !free ? Color.secondary : Color.primary)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
    }

    @ViewBuilder private var state: some View {
        switch mark {
        case .new:
            date
        case .gone:
            VStack(alignment: .trailing, spacing: 3) {
                Text("之前放過").font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                date
            }
        case .here:
            Button("在白板上", action: look)
                .font(.footnote.weight(.medium))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
        case .newer:
            Button("原文有更新", action: look)
                .font(.footnote.weight(.medium))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(.orange)
        }
    }

    private var date: some View {
        Text(NotionDate.short(row.created))
            .font(.footnote.monospacedDigit())
            .foregroundStyle(.tertiary)
    }
}

/// 一排小標籤，太多的收成「＋3」
private struct NotionTags: View {
    let tags: [NotionOption]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(tags.prefix(5), id: \.self) { t in
                Text(t.name)
                    .font(.caption)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .foregroundStyle(NotionTint.ink(t.color))
                    .background(RoundedRectangle(cornerRadius: 5).fill(NotionTint.back(t.color)))
            }
            if tags.count > 5 {
                Text("＋\(tags.count - 5)").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// 標籤的顏色：跟 Notion 畫面上的一樣（淺色、深色各一套）
enum NotionTint {
    private static let table: [String: (light: UInt32, lightInk: UInt32, dark: UInt32)] = [
        "default": (0xEDECEA, 0x32302C, 0x3F3F3F), "gray": (0xE3E2E0, 0x32302C, 0x5A5A5A), "brown": (0xEEE0DA, 0x442A1E, 0x603B2C),
        "orange": (0xFADEC9, 0x49290E, 0x854C1D), "yellow": (0xFDECC8, 0x402C1B, 0x89632A), "green": (0xDBEDDB, 0x1C3829, 0x2B593F),
        "blue": (0xD3E5EF, 0x183347, 0x28456C), "purple": (0xE8DEEE, 0x412454, 0x492F64), "pink": (0xF5E0E9, 0x4C2337, 0x69314C),
        "red": (0xFFE2DD, 0x5D1715, 0x6E3630)
    ]

    private static func color(_ light: UInt32, _ dark: UInt32) -> Color {
        func ui(_ v: UInt32) -> UIColor {
            UIColor(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        }
        let l = ui(light), d = ui(dark)
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? d : l })
    }

    static func back(_ name: String) -> Color {
        let c = table[name] ?? table["default"]!
        return color(c.light, c.dark)
    }

    static func ink(_ name: String) -> Color {
        let c = table[name] ?? table["default"]!
        return color(c.lightInk, 0xF1EFEC)
    }
}

/// Notion 給的時間（2026-12-24T06:15:00.000Z）→ 看得懂的
@MainActor
enum NotionDate {
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func short(_ text: String, time: Bool = false) -> String {
        guard let d = iso.date(from: text) else { return "" }
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: d)
        let day = "\(c.month ?? 1)/\(c.day ?? 1)"
        if time { return day + String(format: " %d:%02d", c.hour ?? 0, c.minute ?? 0) }
        return c.year == Calendar.current.component(.year, from: Date()) ? day : "\(c.year ?? 0)/" + day
    }
}

// MARK: - 膠囊按鈕

/// 篩選、選項用的一顆：名稱＋現在選的
private struct NotionChip: View {
    let title: String
    let value: String?
    var icon: String?
    var on: Bool?                     // nil：有選東西就算亮
    var arrow = true

    private var lit: Bool { on ?? (icon == nil && value != nil) }

    var body: some View {
        HStack(spacing: 6) {
            if let icon { Image(systemName: icon).font(.footnote.weight(.semibold)) }
            Text(title)
            if let value {
                Text(value.count > 16 ? String(value.prefix(15)) + "…" : value).fontWeight(.semibold).lineLimit(1)
            }
            if arrow { Image(systemName: "chevron.down").font(.caption2.weight(.bold)).opacity(0.6) }
        }
        .font(.subheadline)
        .foregroundStyle(lit ? Color.accentColor : Color.primary)
        .padding(.horizontal, 13)
        .frame(height: 36)
        .background(Capsule().fill(lit ? Color.accentColor.opacity(0.16) : Color(.secondarySystemFill)))
        .contentShape(Capsule())
    }
}

/// 照一個欄位篩選（可以選好幾個；選單不會選一個就關掉）
private struct NotionFilterChip: View {
    let field: NotionField
    @Binding var chosen: Set<String>

    private var value: String? {
        let names = (field.options.map(\.name) + [""]).filter { chosen.contains($0) }.map { $0.isEmpty ? "沒有填" : $0 }
        guard !names.isEmpty else { return nil }
        return names.count <= 2 ? names.joined(separator: "、") : "\(names[0]) 等 \(names.count) 個"
    }

    var body: some View {
        Menu {
            ForEach(field.options, id: \.self) { o in item(o.name, o.name) }
            if field.kind != .checkbox {
                Divider()
                item("", "沒有填的")
            }
        } label: {
            NotionChip(title: field.name, value: value)
        }
        .menuActionDismissBehavior(.disabled)
    }

    private func item(_ key: String, _ name: String) -> some View {
        Toggle(name, isOn: Binding(get: { chosen.contains(key) }, set: { on in
            if on { chosen.insert(key) } else { chosen.remove(key) }
        }))
    }
}
