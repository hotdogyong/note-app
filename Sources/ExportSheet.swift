import SwiftUI
import UIKit

// 匯出的畫面（v12.17.79，使用者：連選頁數都不行；常用的放外面、有些跳出彈窗再調整，跟別的 App 匯出 PDF 差不多）
//   ExportSource：這一本有哪些頁、旁頁、章節、哪天改過
//   ExportSheet：彈窗。左邊是照選的樣子畫的縮圖（點一下選、不選），右邊是頁數、樣子、檔名
//   ExportMenuItems：外面的按鈕（工具列的分享圖示、⋯ 選單）：這一頁、整本、今天改過的旁頁、調整…

/// 打開匯出面板：pages 有值＝先選好這幾頁（概覽勾的）；parts＝白板先選好哪幾塊
@MainActor
struct ExportRequest: Identifiable {
    nonisolated let id = UUID()
    let source: ExportSource                 // 打開的時候讀一次（幾百頁要看每個檔案的時間，不能每次畫面更新都讀）
    let pages: Set<UUID>?
    let parts: Set<String>?

    init(_ model: NotebookModel, pages: Set<UUID>? = nil, parts: Set<String>? = nil) {
        source = ExportSource(model)
        self.pages = pages
        self.parts = parts
    }
}

@MainActor
struct ExportSource {
    struct Heading: Identifiable {
        let id: UUID
        let title: String
        let depth: Int
        let key: PageKey
        let rows: ClosedRange<Int>
        let hasChildren: Bool
    }

    let title: String
    let rows: [PageRow]
    let sides: [[Int]]                        // 每一頁有哪幾張（0 主頁、右 1、2…、左 -1、-2…）
    let headings: [Heading]
    private let changed: [UUID: Date]
    private let written: Set<UUID>
    let lastExport: Date?

    /// outline：要不要讀大綱（只匯出一頁用不到）
    init(_ model: NotebookModel, outline: Bool = true) {
        // 課本自帶的目錄還沒併進大綱（沒打開過左邊的面板）：先併，跟打開面板時一樣
        if outline, !model.isBoard, model.chapter == nil, model.notebook.pdfOutlineImported != true, (model.notebook.outline ?? []).isEmpty {
            let entries = PDFOutlineReader.entries(for: model.notebook)
            if !entries.isEmpty { _ = model.importPDFOutline(entries, folded: []) }
        }
        let data = model.notebook
        title = model.displayTitle
        rows = data.rows
        sides = data.rows.map { row in row.pages.indices.map { $0 - row.mainIndex } }
        var dates: [UUID: Date] = [:]
        var used = Set<UUID>()
        for row in data.rows { for page in row.pages {
            let (d, ink) = Self.touched(page)
            dates[page.id] = d
            if ink || !(page.texts ?? []).isEmpty || !(page.images ?? []).isEmpty || !(page.tapes ?? []).isEmpty { used.insert(page.id) }
        } }
        changed = dates
        written = used
        let places = model.pageLocations()
        let pageOf = Dictionary((data.outline ?? []).map { ($0.id, $0.pageID) }, uniquingKeysWith: { a, _ in a })
        headings = !outline || model.isBoard ? [] : Chapters.entries(data).compactMap { e in
            guard let id = pageOf[e.id], let at = places[id] else { return nil }
            return Heading(id: e.id, title: e.title, depth: e.depth, key: PageKey(row: at.row, side: at.page - data.rows[at.row].mainIndex),
                           rows: e.rows, hasChildren: e.hasChildren)
        }
        lastExport = UserDefaults.standard.object(forKey: "lastSideExport." + model.meta.id.uuidString) as? Date
    }

    /// 最後改的時間（文字、圖片、紙膠帶看頁面記的，筆跡看檔案）、有沒有手寫
    private static func touched(_ page: NotePage) -> (Date, Bool) {
        var d = page.modified ?? Date.distantPast
        var ink = false
        if let a = try? FileManager.default.attributesOfItem(atPath: Store.drawingURL(page.id).path) {
            if let m = a[.modificationDate] as? Date { d = max(d, m) }
            ink = (a[.size] as? Int ?? 0) > 120                       // 擦光的頁檔案還在，只剩幾十個位元組
        }
        if BoardTiles.isTiled(page.id), let m = BoardTiles.modified(page.id) { d = max(d, m); ink = true }
        return (d, ink)
    }

    func page(_ k: PageKey) -> NotePage? {
        guard rows.indices.contains(k.row) else { return nil }
        let i = rows[k.row].mainIndex + k.side
        return rows[k.row].pages.indices.contains(i) ? rows[k.row].pages[i] : nil
    }

    var all: Set<PageKey> {
        var out = Set<PageKey>()
        for (r, list) in sides.enumerated() { for s in list { out.insert(PageKey(row: r, side: s)) } }
        return out
    }

    func key(of id: UUID) -> PageKey? {
        for (r, row) in rows.enumerated() {
            if let p = row.pages.firstIndex(where: { $0.id == id }) { return PageKey(row: r, side: p - row.mainIndex) }
        }
        return nil
    }

    var hasSides: Bool { sides.contains { $0.count > 1 } }
    var hasTapes: Bool { rows.contains { $0.pages.contains { !($0.tapes ?? []).isEmpty } } }
    var hasPaper: Bool { rows.contains { $0.pages.contains { $0.pdf == nil } } }

    enum Filter: Int, CaseIterable { case all, written, today, week, sinceExport }

    /// 可以選的：每一頁有哪幾張（照「旁頁」「只要改過的」過濾，還沒排順序）
    func candidates(_ which: Int, _ filter: Filter) -> [[Int]] {
        let since: Date
        switch filter {
        case .today: since = Calendar.current.startOfDay(for: Date())
        case .week: since = Calendar.current.date(byAdding: .day, value: -6, to: Calendar.current.startOfDay(for: Date())) ?? Date()
        case .sinceExport: since = lastExport ?? .distantPast
        default: since = .distantPast
        }
        return sides.enumerated().map { r, list in
            list.filter { s in
                if which == 1, s != 0 { return false }
                if which == 2, s == 0 { return false }
                if filter == .all { return true }
                guard let id = page(PageKey(row: r, side: s))?.id else { return false }
                if filter == .written { return written.contains(id) }
                return changed[id].map { $0 >= since && $0 > .distantPast } ?? false
            }
        }
    }

    /// 照順序排成一張一張
    static func list(_ sides: [[Int]], order: Int) -> [PageKey] {
        var out: [PageKey] = []
        for (r, some) in sides.enumerated() { for s in PageRange.ordered(some, order: order) { out.append(PageKey(row: r, side: s)) } }
        return out
    }

    func item(_ k: PageKey) -> ExportItem? {
        guard let page = page(k) else { return nil }
        // 旁頁標上對應的課本頁碼，檢查的時候知道是哪一題（v12.9.2）
        let book = rows[k.row].pages[rows[k.row].mainIndex].pdf.map { "（課本 p.\($0.index + 1)）" } ?? ""
        let side = k.side == 0 ? "" : (k.side < 0 ? "　左 \(-k.side)" : "　右 \(k.side)")
        return ExportItem(id: page.id.uuidString, page: page, label: "第 \(k.row + 1) 頁" + book + side,
                          name: "第\(k.row + 1)頁" + side.replacingOccurrences(of: "　", with: "").replacingOccurrences(of: " ", with: ""))
    }

    /// PDF 的目錄：這次有輸出的那幾項
    func outline(_ keys: [PageKey]) -> [ExportHeading] {
        var place: [PageKey: Int] = [:]
        for (i, k) in keys.enumerated() { place[k] = i + 1 }
        return ExportOutline.keep(headings.map { h in
            // 大綱指到的那張沒輸出（例如只要旁頁）：同一頁裡有輸出的第一張
            let key = place[h.key] != nil ? h.key : keys.first(where: { $0.row == h.key.row }) ?? h.key
            return (h.title, h.depth, key)
        }, place: place)
    }
}

// MARK: - 外面的按鈕

@MainActor
enum QuickExport {
    /// 現在看的這一張（主頁或旁頁）
    static func currentPage(_ model: NotebookModel, image: Bool) {
        guard ready(model), let id = model.currentPageID else { return }
        let source = ExportSource(model, outline: false)
        guard let key = source.key(of: id), let item = source.item(key) else { return }
        var style = ExportStyle.saved
        style.image = image
        style.per = 1
        ExportCenter.shared.start([item], style: style, name: source.title + "-" + item.name, model: model)
    }

    static func whole(_ model: NotebookModel) {
        guard ready(model) else { return }
        let source = ExportSource(model)
        var style = ExportStyle.saved
        style.image = false
        style.sides = 0
        let keys = ExportSource.list(source.candidates(0, .all), order: style.order)
        ExportCenter.shared.start(keys.compactMap { source.item($0) }, style: style, name: source.title,
                                  headings: source.outline(keys), model: model, made: { mark(model) })
    }

    static func todaysSides(_ model: NotebookModel) {
        guard ready(model) else { return }
        let source = ExportSource(model)
        var style = ExportStyle.saved
        style.image = false
        style.sides = 2
        let keys = ExportSource.list(source.candidates(2, .today), order: style.order)
        guard !keys.isEmpty else {
            model.documentView?.showMessage("calendar", "今天沒有改過旁頁")
            return
        }
        ExportCenter.shared.start(keys.compactMap { source.item($0) }, style: style, name: source.title + "-今天改過的旁頁", model: model, made: { mark(model) })
    }

    /// 記住這次匯出旁頁的時間（「上次匯出之後改過的」用）
    static func mark(_ model: NotebookModel) {
        UserDefaults.standard.set(Date(), forKey: "lastSideExport." + model.meta.id.uuidString)
    }

    /// 白板：目前畫面、全部、區塊。ids：BoardPart.id
    static func board(_ model: NotebookModel, parts ids: [String], image: Bool = false) {
        guard ready(model) else { return }
        Task {
            let list = await BoardPart.all(model)
            let picked = list.filter { ids.contains($0.id) }
            guard !picked.isEmpty else { return }
            var style = ExportStyle.saved
            style.image = image
            style.per = 1
            let suffix = picked.count == 1 ? (picked[0].id == "all" ? "" : "-" + picked[0].name) : "-所有區塊"
            ExportCenter.shared.start(picked.compactMap { $0.item(model, style) }, style: style, name: model.displayTitle + suffix, model: model)
        }
    }

    static func allFrames(_ model: NotebookModel) {
        let frames = model.notebook.frames ?? []
        let open = frames.filter { !$0.isCollapsed }
        guard !open.isEmpty else {
            model.documentView?.showMessage("rectangle.dashed", frames.isEmpty ? "還沒有區塊" : "區塊都收起來了，先展開才有東西可以匯出")
            return
        }
        if open.count < frames.count { model.documentView?.showMessage("rectangle.compress.vertical", "收起來的 \(frames.count - open.count) 個區塊是空的，沒有匯出") }
        board(model, parts: open.map(\.id.uuidString))
    }

    /// 寫到一半的先存好（匯出讀的是檔案）；正在匯出就不重複按
    static func ready(_ model: NotebookModel) -> Bool {
        guard !ExportCenter.shared.busy else {
            model.documentView?.showMessage("hourglass", "還在匯出上一份")
            return false
        }
        model.documentView?.flushAll()
        Store.finishPendingSaves()
        return true
    }
}

/// 白板可以匯出的一塊
struct BoardPart: Identifiable {
    let id: String                       // view、all、或區塊的編號
    let name: String
    let area: CGRect
    var frame: BoardFrame?

    /// 目前畫面、全部內容、每個區塊
    @MainActor static func all(_ model: NotebookModel) async -> [BoardPart] {
        guard let page = model.notebook.rows.first?.pages.first else { return [] }
        let frames = model.notebook.frames ?? []
        let ink = await Exporter.inkBounds(page.id)
        var out: [BoardPart] = []
        if let view = model.documentView?.boardVisibleRect() {
            let r = view.intersection(CGRect(x: 0, y: 0, width: page.spec.width, height: page.spec.height))
            if r.width > 1, r.height > 1 { out.append(BoardPart(id: "view", name: "目前畫面", area: r)) }
        }
        out.append(BoardPart(id: "all", name: "全部內容", area: Exporter.contentArea(page, ink: ink, frames: frames)))
        out += frames.map { BoardPart(id: $0.id.uuidString, name: $0.name.isEmpty ? "區塊" : $0.name, area: $0.rect, frame: $0) }
        return out
    }

    @MainActor func item(_ model: NotebookModel, _ style: ExportStyle) -> ExportItem? {
        guard let page = model.notebook.rows.first?.pages.first else { return nil }
        let r = frame.map { Exporter.area(of: $0, page: page, style: style) } ?? area
        return ExportItem(id: id, page: page, name: name, region: r, frames: (model.notebook.frames ?? []).filter { $0.rect.insetBy(dx: -40, dy: -160).intersects(r) })
    }
}

/// 選單裡的那幾項（工具列的分享圖示、⋯ 選單共用）
struct ExportMenuItems: View {
    let model: NotebookModel

    private var header: String {
        let note = ExportStyle.saved.note
        return note.isEmpty ? "匯出" : "匯出（照上次的：\(note)）"
    }

    var body: some View {
        Section(header) {
            if model.isBoard {
                Button { QuickExport.board(model, parts: ["view"]) } label: { Label("目前畫面（PDF）", systemImage: "rectangle.dashed") }
                Button { QuickExport.board(model, parts: ["view"], image: true) } label: { Label("目前畫面（圖片）", systemImage: "photo") }
                Button { QuickExport.board(model, parts: ["all"]) } label: { Label("白板上所有內容", systemImage: "square.on.square.dashed") }
                if !(model.notebook.frames ?? []).isEmpty {
                    Button { QuickExport.allFrames(model) } label: { Label("所有區塊（一個區塊一頁）", systemImage: "rectangle.stack") }
                }
                Button { open() } label: { Label("選區塊、調整…", systemImage: "slider.horizontal.3") }
            } else {
                Button { QuickExport.currentPage(model, image: false) } label: { Label("這一頁（PDF）", systemImage: "doc") }
                Button { QuickExport.currentPage(model, image: true) } label: { Label("這一頁（圖片）", systemImage: "photo") }
                Button { QuickExport.whole(model) } label: { Label(model.chapter == nil ? "整本" : "整個分冊", systemImage: "doc.on.doc") }
                Button { QuickExport.todaysSides(model) } label: { Label("今天改過的旁頁", systemImage: "calendar") }
                Button { open() } label: { Label("選頁數、調整…", systemImage: "slider.horizontal.3") }
            }
        }
    }

    private func open() {
        guard QuickExport.ready(model) else { return }
        model.exportRequest = ExportRequest(model)
    }
}

/// 上面工具列的分享圖示
struct ExportToolButton: View {
    let model: NotebookModel

    var body: some View {
        Menu {
            ExportMenuItems(model: model)
        } label: {
            Image(systemName: "square.and.arrow.up")
        }
    }
}

// MARK: - 彈窗

/// 面板裡的縮圖：照選的樣子畫，畫好的留著（最多 80 MB）
@MainActor
final class ExportThumbs: ObservableObject {
    private let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = 80 * 1024 * 1024
        return c
    }()

    static func key(_ item: ExportItem, _ style: ExportStyle, _ width: CGFloat) -> String {
        "\(item.id) \(Int(width)) \(style.white)\(style.grid)\(style.tapes)\(style.label)\(style.frames)"
    }

    func cached(_ key: String) -> UIImage? { cache.object(forKey: key as NSString) }

    func make(_ item: ExportItem, _ style: ExportStyle, _ width: CGFloat) async -> UIImage? {
        let key = Self.key(item, style, width)
        if let image = cached(key) { return image }
        guard let image = await Exporter.preview(item, style: style, width: width) else { return nil }
        cache.setObject(image, forKey: key as NSString, cost: Int(image.size.width * image.size.height * 16))
        return image
    }
}

private struct ExportThumb: View {
    let item: ExportItem
    let style: ExportStyle
    let width: CGFloat
    let store: ExportThumbs
    @State private var image: UIImage?

    var body: some View {
        let key = ExportThumbs.key(item, style, width)
        Group {
            if let shown = store.cached(key) ?? image {
                Image(uiImage: shown).resizable().scaledToFit()
            } else {
                Rectangle().fill(Color.gray.opacity(0.15))
                    .aspectRatio(max(item.size.width, 1) / max(item.size.height, 1), contentMode: .fit)
            }
        }
        .task(id: key) {
            if let made = await store.make(item, style, width) { image = made }
        }
    }
}

struct ExportSheet: View {
    @ObservedObject var model: NotebookModel
    let request: ExportRequest
    @ObservedObject private var center = ExportCenter.shared
    @Environment(\.dismiss) private var dismiss
    @StateObject private var thumbs = ExportThumbs()

    @State private var source: ExportSource
    @State private var style: ExportStyle
    @State private var filter = ExportSource.Filter.all
    @State private var selected: Set<PageKey>
    @State private var rangeText = ""
    @State private var bad: [String] = []
    @FocusState private var typing: Bool
    @State private var name = ""
    @State private var showOutline = false
    @State private var scrollTo: Int?
    // 白板
    @State private var parts: [BoardPart] = []
    @State private var picked: Set<String>

    init(model: NotebookModel, request: ExportRequest) {
        self.model = model
        self.request = request
        let s = request.source
        var look = ExportStyle.saved
        if request.pages != nil { look.sides = 0 }                 // 概覽勾好的：主頁、旁頁照勾的
        _source = State(initialValue: s)
        _style = State(initialValue: look)
        _selected = State(initialValue: request.pages.map { ids in Set(ids.compactMap { s.key(of: $0) }) } ?? s.all)
        _picked = State(initialValue: request.parts ?? ["view"])
    }

    // MARK: 算出來的

    private var sidesMode: Int { source.hasSides ? style.sides : 0 }
    private var candidateSides: [[Int]] { source.candidates(sidesMode, filter) }
    private var ready: Bool { model.isBoard ? !picked.isEmpty && !parts.isEmpty : !chosen(candidateSides).isEmpty }

    private func chosen(_ sides: [[Int]]) -> [PageKey] {
        ExportSource.list(sides, order: style.order).filter { selected.contains($0) }
    }

    private var defaultName: String {
        if model.isBoard {
            let on = parts.filter { picked.contains($0.id) }
            if on.count == 1 { return on[0].id == "all" ? source.title : source.title + "-" + on[0].name }
            return on.isEmpty ? source.title : source.title + "-\(on.count) 塊"
        }
        let sides = candidateSides
        let total = sides.reduce(0) { $0 + $1.count }
        let list = chosen(sides)
        var out = source.title
        if sidesMode == 2 { out += "-旁頁" }
        if filter == .today { out += "-今天改過的" }
        if !list.isEmpty, list.count < total {
            let text = PageRange.describe(selected, pages: sides).replacingOccurrences(of: ", ", with: "、")
            if text.count <= 24 { out += "-第\(text)頁" }
        }
        return out
    }

    // MARK: 畫面

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                if geo.size.width >= 620 {
                    HStack(spacing: 0) {
                        gallery(width: geo.size.width - 340).frame(maxWidth: .infinity)
                        Divider()
                        options.frame(width: 340)
                    }
                } else {
                    VStack(spacing: 0) {                            // 窄的時候（分割畫面）：縮圖在上面
                        gallery(width: geo.size.width).frame(height: max(geo.size.height * 0.36, 180))
                        Divider()
                        options
                    }
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("匯出")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }.disabled(running)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        }
        .interactiveDismissDisabled(running)
        .task {
            if model.isBoard {
                parts = await BoardPart.all(model)
                if picked == ["view"], !parts.contains(where: { $0.id == "view" }) { picked = ["all"] }
            } else {
                rangeText = PageRange.describe(selected, pages: candidateSides)
                let first = request.pages == nil ? model.focusRow : selected.min()?.row ?? 0
                try? await Task.sleep(for: .milliseconds(250))      // 等格子排好再捲
                scrollTo = first
            }
        }
        .onChange(of: selected) { _, _ in if !typing { rewrite() } }
        .onChange(of: style) { _, new in
            var keep = new
            if request.pages != nil { keep.sides = ExportStyle.saved.sides }
            ExportStyle.saved = keep
            if !typing { rewrite() }
        }
        .onChange(of: filter) { _, _ in if !typing { rewrite() } }
        .onChange(of: typing) { _, on in if !on { rewrite() } }
        .onChange(of: rangeText) { _, text in
            guard typing else { return }
            let read = PageRange.parse(text, pages: source.sides)
            selected = read.keys
            bad = read.bad
        }
    }

    private var running: Bool { center.busy && center.inPanel }

    /// 頁數那一格改成現在選的
    private func rewrite() {
        rangeText = PageRange.describe(selected, pages: candidateSides)
        bad = []
    }

    // MARK: 左邊：縮圖

    @ViewBuilder
    private func gallery(width: CGFloat) -> some View {
        if model.isBoard { boardGallery(width: width) } else { pageGallery(width: width) }
    }

    private func pageGallery(width: CGFloat) -> some View {
        let sides = candidateSides
        let list = ExportSource.list(sides, order: style.order)
        return ScrollViewReader { proxy in
            ScrollView {
                if list.isEmpty {
                    ContentUnavailableView("沒有符合的頁", systemImage: "doc", description: Text(filter == .all ? "這本沒有旁頁" : "把「只要」改成「全部都要」就會列出來"))
                        .padding(.top, 60)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 130), spacing: 14)], spacing: 16) {
                        ForEach(list, id: \.self) { key in cell(key) }
                    }
                    .padding(16)
                }
            }
            .onChange(of: scrollTo) { _, row in
                guard let row, let key = list.first(where: { $0.row >= row }) else { return }
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(key, anchor: .center) }
                scrollTo = nil
            }
        }
    }

    @ViewBuilder
    private func cell(_ key: PageKey) -> some View {
        let on = selected.contains(key)
        if let item = source.item(key) {
            Button {
                typing = false
                if on { selected.remove(key) } else { selected.insert(key) }
            } label: {
                VStack(spacing: 5) {
                    frame(ExportThumb(item: item, style: style, width: 124, store: thumbs), on: on)
                    Text(key.name)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(on ? Color.accentColor : Color.secondary)
                }
            }
            .buttonStyle(.plain)
            .id(key)
        }
    }

    private func frame<V: View>(_ thumb: V, on: Bool) -> some View {
        thumb
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(on ? Color.accentColor : Color.gray.opacity(0.4), lineWidth: on ? 2.5 : 1))
            .opacity(on ? 1 : 0.45)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(on ? Color.accentColor : Color.gray)
                    .background(Circle().fill(Color(uiColor: .systemBackground)))
                    .padding(5)
            }
    }

    private func boardGallery(width: CGFloat) -> some View {
        ScrollView {
            if parts.isEmpty {
                ProgressView().padding(.top, 80)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 260), spacing: 16)], alignment: .leading, spacing: 18) {
                    ForEach(parts) { part in
                        if let item = part.item(model, style) {
                            let on = picked.contains(part.id)
                            Button {
                                if on { picked.remove(part.id) } else { picked.insert(part.id) }
                            } label: {
                                VStack(spacing: 6) {
                                    frame(ExportThumb(item: item, style: style, width: 240, store: thumbs), on: on)
                                        .frame(maxHeight: 220)
                                    Text(part.name + (part.frame?.isCollapsed == true ? "（收起來了，是空的）" : ""))
                                        .font(.caption)
                                        .lineLimit(2)
                                        .foregroundStyle(on ? Color.accentColor : Color.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(16)
            }
        }
    }

    // MARK: 右邊：選項

    private var options: some View {
        Form {
            if model.isBoard { boardParts } else { pagesSection }
            Section("檔案") {
                Picker("格式", selection: $style.image) {
                    Text("PDF").tag(false)
                    Text("圖片").tag(true)
                }
                .pickerStyle(.segmented)
                TextField(defaultName, text: $name)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
            }
            look
        }
        .scrollDismissesKeyboard(.interactively)
        .disabled(running)
    }

    @ViewBuilder
    private var boardParts: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                chip("目前畫面") { picked = ["view"] }
                chip("全部內容") { picked = ["all"] }
                if parts.contains(where: { $0.frame != nil }) {
                    chip("所有區塊") { picked = Set(parts.filter { $0.frame.map { !$0.isCollapsed } ?? false }.map(\.id)) }
                }
            }
            }
        } header: {
            Text("要匯出哪幾塊")
        } footer: {
            Text("點左邊的縮圖選，可以選好幾塊，一塊一頁。")
        }
    }

    @ViewBuilder
    private var pagesSection: some View {
        Section {
            HStack {
                TextField("例如 1-5, 8, 12-", text: $rangeText)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                    .focused($typing)
                    .submitLabel(.done)
                if typing, !rangeText.isEmpty {
                    Button {
                        rangeText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    chip("這一頁") {
                        if let id = model.currentPageID, let key = source.key(of: id) {
                            selected = [key]
                            filter = .all
                            if (key.side == 0 && style.sides == 2) || (key.side != 0 && style.sides == 1) { style.sides = 0 }
                            scrollTo = key.row
                        }
                    }
                    chip("全部") { selected = source.all }
                    chip("不選") { selected = [] }
                    if !source.headings.isEmpty {
                        chip("照大綱…") { showOutline = true }
                            .popover(isPresented: $showOutline) { outlinePicker }
                    }
                }
            }
            Picker("只要", selection: $filter) {
                Text("全部都要").tag(ExportSource.Filter.all)
                Text("有寫東西的").tag(ExportSource.Filter.written)
                Text("今天改過的").tag(ExportSource.Filter.today)
                Text("7 天內改過的").tag(ExportSource.Filter.week)
                if let d = source.lastExport {
                    Text("上次匯出（\(d.formatted(.dateTime.month(.defaultDigits).day()))）後改過的").tag(ExportSource.Filter.sinceExport)
                }
            }
            if source.hasSides {
                Picker("旁頁", selection: $style.sides) {
                    Text("主頁和旁頁").tag(0)
                    Text("只要主頁").tag(1)
                    Text("只要旁頁").tag(2)
                }
                if style.sides != 1 {
                    Picker("旁頁順序", selection: $style.order) {
                        Text("先右後左").tag(0)
                        Text("先左後右").tag(1)
                        Text("照畫面由左到右").tag(2)
                    }
                }
            }
        } header: {
            Text("頁數（共 \(source.rows.count) 頁）")
        } footer: {
            if !bad.isEmpty {
                Text("看不懂或沒有這一頁：\(bad.joined(separator: "、"))").foregroundStyle(.red)
            } else {
                Text("打頁數，或點左邊的縮圖選。「12-」是到最後，「3右1」是第 3 頁右邊第 1 張旁頁。")
            }
        }
    }

    private var look: some View {
        Section {
            if model.isBoard || source.hasPaper {
                Toggle("換成白底", isOn: $style.white)
                Toggle("格線", isOn: $style.grid)
            }
            if model.isBoard {
                Toggle("區塊的框和名字", isOn: $style.frames)
            } else {
                Toggle("左上角標頁碼", isOn: $style.label)
            }
            if source.hasTapes { Toggle("紙膠帶照樣遮住", isOn: $style.tapes) }
            if !style.image, !model.isBoard {
                Picker("一張紙放", selection: $style.per) {
                    Text("1 頁").tag(1)
                    Text("2 頁").tag(2)
                    Text("4 頁").tag(4)
                }
                if !source.headings.isEmpty { Toggle("附上大綱當目錄", isOn: $style.outline) }
            }
        } header: {
            Text("樣子")
        } footer: {
            if style.white, model.isBoard || source.hasPaper { Text("深色的紙換成白紙，白色、淡色的筆跡和字變深，適合列印。照片不變。") }
        }
    }

    private func chip(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title) {
            typing = false
            action()
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .font(.subheadline)
        .lineLimit(1)
        .fixedSize()
    }

    /// 照大綱選：點一章＝選那一章（再點一次拿掉），可以選好幾章
    private var outlinePicker: some View {
        List(source.headings) { h in
            let keys = Set(h.rows.flatMap { r in source.sides[r].map { PageKey(row: r, side: $0) } })
            let whole = keys.isSubset(of: selected)
            let some = !whole && !keys.isDisjoint(with: selected)
            Button {
                if selected == source.all {
                    selected = keys                                 // 本來是全部：點一章就是只要這一章
                } else if whole {
                    selected.subtract(keys)
                } else {
                    selected.formUnion(keys)
                }
                scrollTo = h.rows.lowerBound
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: whole ? "checkmark.circle.fill" : (some ? "minus.circle" : "circle"))
                        .foregroundStyle(whole || some ? Color.accentColor : Color.secondary)
                    Text(h.title).foregroundStyle(Color.primary).lineLimit(2)
                    Spacer()
                    Text(h.rows.count == 1 ? "\(h.rows.lowerBound + 1)" : "\(h.rows.lowerBound + 1)-\(h.rows.upperBound + 1)")
                        .font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                }
                .padding(.leading, CGFloat(h.depth) * 18)
            }
        }
        .listStyle(.plain)
        .frame(width: 360, height: 460)
        .presentationCompactAdaptation(.popover)
    }

    // MARK: 下面：匯出

    private var count: Int { model.isBoard ? parts.filter { picked.contains($0.id) }.count : chosen(candidateSides).count }

    private var bottomBar: some View {
        HStack(spacing: 16) {
            if running {
                ProgressView(value: Double(center.done), total: Double(max(center.total, 1)))
                Text("\(center.done)／\(center.total)").monospacedDigit().font(.callout)
                Button("停止", role: .destructive) { center.cancel() }
                    .buttonStyle(.bordered)
            } else {
                Text(count == 0 ? "還沒選" : summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button {
                    export()
                } label: {
                    Text(model.isBoard ? "匯出 \(count) 塊" : "匯出 \(count) 頁")
                        .font(.headline)
                        .monospacedDigit()
                        .padding(.horizontal, 22)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .disabled(!ready || center.busy)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private var summary: String {
        if style.image { return "\(count) 張圖片" }
        if model.isBoard { return "PDF，\(count) 頁" }
        let sheets = (count + style.per - 1) / max(style.per, 1)
        return style.per == 1 ? "PDF" : "PDF，\(sheets) 張紙"
    }

    private func export() {
        typing = false
        var use = style
        use.sides = sidesMode
        let title = name.trimmingCharacters(in: .whitespaces).isEmpty ? defaultName : name
        if model.isBoard {
            use.per = 1
            let items = parts.filter { picked.contains($0.id) }.compactMap { $0.item(model, use) }
            center.start(items, style: use, name: title, model: model, inPanel: true, finished: { if $0 { dismiss() } })
        } else {
            let sides = candidateSides
            let keys = chosen(sides)
            let everything = keys.count == sides.reduce(0) { $0 + $1.count }
            center.start(keys.compactMap { source.item($0) }, style: use, name: title, headings: source.outline(keys), model: model, inPanel: true,
                         made: { if everything, use.sides != 1 { QuickExport.mark(model) } }, finished: { if $0 { dismiss() } })
        }
    }
}
