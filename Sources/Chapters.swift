import SwiftUI

// MARK: - 章節分冊（v12.17.36）
//
// 白板上的一張卡片連到大本筆記本的某一章：打開只看到那一章的頁，跟大本是同一份頁面（不複製）。
// 打開時只拿那一章的列（PageRow）出來；存檔時先讀大本最新的一份，把那一段換回原本的位置。
// 筆跡本來就是每頁一個檔；文字方塊、圖片在頁面資料裡，跟著列一起換回去。
// 範圍照大綱的一章：從這章的頁開始，到下一個同層（或更外層）的大綱項的前一頁；前後可以多加減幾頁（記成偏移，大綱變了還跟得上）。

/// 卡片的「做成章節分冊」：要選哪一本的章、卡片放在畫面上哪裡
struct ChapterPickRequest: Identifiable {
    let id = UUID()
    let meta: NotebookMeta
    let at: CGPoint?
}

/// 分冊連到大本的哪一段
struct ChapterRef: Codable, Hashable {
    var outline: UUID? = nil     // 大綱的哪一項；nil：照頁碼範圍（沒有大綱的書）
    var start: UUID              // 開頭那一頁（大綱項被刪掉時用這個）
    var end: UUID? = nil         // 照頁碼範圍時：最後一頁
    var before = 0               // 前面多幾頁（負的＝少幾頁）
    var after = 0                // 後面多幾頁
    var title: String            // 章名（卡片標題用）
}

/// 大綱裡的一章（選章畫面用）
struct ChapterEntry: Identifiable, Hashable {
    let id: UUID                 // 大綱項的 id
    let title: String
    let depth: Int
    let rows: ClosedRange<Int>   // 照大綱算的範圍（列的索引）
    let hasChildren: Bool
}

@MainActor
enum Chapters {
    /// 這一頁在第幾列
    nonisolated static func row(of pageID: UUID, in data: NotebookData) -> Int? {
        data.rows.firstIndex { $0.pages.contains { $0.id == pageID } }
    }

    /// 大綱每一項在第幾列、第幾層（v12.17.69：一次算好。以前每一項都把整份大綱、整本的頁重找一遍，
    /// 幾百項的課本目錄選章時會停住）
    struct Table {
        var rows: [UUID: Int] = [:]        // 頁面 → 第幾列
        var depths: [UUID: Int] = [:]      // 大綱項 → 第幾層

        init(_ data: NotebookData) {
            for (n, r) in data.rows.enumerated() { for p in r.pages { rows[p.id] = n } }
            let items = data.outline ?? []
            var parents: [UUID: UUID] = [:]
            for item in items { if let p = item.parentID { parents[item.id] = p } }
            let known = Set(items.map(\.id))
            for item in items {
                var d = 0
                var seen = Set<UUID>()
                var up = parents[item.id]
                while let p = up, known.contains(p), seen.insert(p).inserted {
                    d += 1
                    up = parents[p]
                }
                depths[item.id] = d
            }
        }
    }

    /// 照大綱算一項的範圍：這項的頁 → 下一個同層或更外層的項的前一頁
    nonisolated static func outlineRange(_ item: OutlineItem, in data: NotebookData, table: Table? = nil) -> ClosedRange<Int>? {
        let t = table ?? Table(data)
        guard let start = t.rows[item.pageID] else { return nil }
        let d = t.depths[item.id] ?? 0
        var next = data.rows.count
        for other in data.outline ?? [] where other.id != item.id && (t.depths[other.id] ?? 0) <= d {
            if let r = t.rows[other.pageID], r > start, r < next { next = r }
        }
        return start ... max(start, next - 1)
    }

    /// 分冊現在的範圍（列的索引），已經算進前後的偏移
    nonisolated static func range(_ ref: ChapterRef, in data: NotebookData) -> ClosedRange<Int>? {
        guard !data.rows.isEmpty else { return nil }
        var base: ClosedRange<Int>?
        if let o = ref.outline, let item = data.outline?.first(where: { $0.id == o }) {
            base = outlineRange(item, in: data)
        }
        if base == nil, let s = row(of: ref.start, in: data) {
            let e = ref.end.flatMap { row(of: $0, in: data) } ?? s
            base = s ... max(s, e)
        }
        guard let b = base else { return nil }
        let last = data.rows.count - 1
        let lo = min(max(b.lowerBound - ref.before, 0), last)
        let hi = min(max(b.upperBound + ref.after, lo), last)
        return lo ... hi
    }

    /// 分冊要顯示的那一份：只有那幾列、那幾頁的大綱、書籤、圖釘
    nonisolated static func subset(_ data: NotebookData, _ ref: ChapterRef) -> NotebookData? {
        guard let r = range(ref, in: data) else { return nil }
        var out = data
        out.rows = Array(data.rows[r])
        let pages = Set(out.rows.flatMap { $0.pages.map(\.id) })
        let items = data.outline?.filter { pages.contains($0.pageID) }
        let ids = Set((items ?? []).map(\.id))
        out.outline = items?.map { item -> OutlineItem in
            var i = item
            if let p = i.parentID, !ids.contains(p) { i.parentID = nil }       // 上一層不在這一段：在分冊裡當最外層（merge 會接回去）
            return i
        }
        out.bookmarks = data.bookmarks?.filter { pages.contains($0) }
        out.pins = data.pins?.filter { $0.pageID.map(pages.contains) ?? false }
        if let last = data.lastPage, !pages.contains(last) { out.lastPage = nil }
        return out
    }

    /// 把分冊的列換回大本：oldRows＝上次讀出來（或存檔）時分冊裡有哪些列
    static func merge(_ part: NotebookData, into full: NotebookData, oldRows: [UUID], fallbackAt: Int) -> NotebookData {
        var out = full
        let old = Set(oldRows)
        let at = full.rows.firstIndex { old.contains($0.id) } ?? min(max(fallbackAt, 0), full.rows.count)
        let oldPages = Set(full.rows.filter { old.contains($0.id) }.flatMap { $0.pages.map(\.id) })
        let newPages = Set(part.rows.flatMap { $0.pages.map(\.id) })
        let touched = oldPages.union(newPages)
        var rows = full.rows.filter { !old.contains($0.id) }
        rows.insert(contentsOf: part.rows, at: min(at, rows.count))
        out.rows = rows.isEmpty ? [PageRow()] : rows
        // 大綱：分冊裡那幾頁的項換成分冊的版本，放在原本第一個的位置
        var items = full.outline ?? []
        let firstIndex = items.firstIndex { touched.contains($0.pageID) } ?? items.count
        // v12.17.69：上一層不在這一段的項，在分冊裡暫時當最外層；存回去要接回原本的上一層
        // （以前從「2.1」這種分冊存一次檔，大本裡 2.1 就掉到最外層）
        let mine = Set((part.outline ?? []).map(\.id))
        let outside = Dictionary(items.compactMap { i in i.parentID.map { (i.id, $0) } }, uniquingKeysWith: { a, _ in a })
            .filter { !mine.contains($0.value) }
        items.removeAll { touched.contains($0.pageID) }
        let left = Set(items.map(\.id))
        let back = (part.outline ?? []).map { item -> OutlineItem in
            var i = item
            if i.parentID == nil, let p = outside[i.id], left.contains(p) { i.parentID = p }
            return i
        }
        items.insert(contentsOf: back, at: min(firstIndex, items.count))
        out.outline = (items.isEmpty && full.outline == nil) ? nil : items
        if part.outlineManual == true, full.outlineManual != true {
            // 在分冊裡第一次拖大綱：大本也改成照陣列順序，先照頁碼排好（以前拖了沒有用）
            var place: [UUID: (Int, Int)] = [:]
            for (r, row) in out.rows.enumerated() { for (p, page) in row.pages.enumerated() where place[page.id] == nil { place[page.id] = (r, p) } }
            let rest = items.filter { !mine.contains($0.id) }.enumerated().sorted { a, b in
                let x = place[a.element.pageID] ?? (Int.max, 0), y = place[b.element.pageID] ?? (Int.max, 0)
                return (x.0, x.1, a.offset) < (y.0, y.1, b.offset)
            }.map(\.element)
            let first = back.compactMap { place[$0.pageID] }.min { ($0.0, $0.1) < ($1.0, $1.1) }
            var sorted = rest
            let spot = first.flatMap { f in sorted.firstIndex { (place[$0.pageID] ?? (Int.max, 0)) > f } } ?? sorted.count
            sorted.insert(contentsOf: back, at: spot)
            out.outline = sorted
            out.outlineManual = true
        }
        // 圖釘（v12.17.69：以前在分冊裡插的、改的圖釘沒有存回大本，關掉分冊就不見）：那幾頁的照分冊的，順序盡量不動
        if full.pins != nil || part.pins != nil {
            var mineLeft = part.pins ?? []
            var merged: [BoardPin] = []
            for pin in full.pins ?? [] {
                guard let page = pin.pageID, touched.contains(page) else { merged.append(pin); continue }
                if let k = mineLeft.firstIndex(where: { $0.id == pin.id }) { merged.append(mineLeft.remove(at: k)) }
            }
            merged.append(contentsOf: mineLeft)
            out.pins = merged
        }
        out.pinGroups = part.pinGroups ?? full.pinGroups
        // 書籤
        var marks = (full.bookmarks ?? []).filter { !touched.contains($0) }
        marks.append(contentsOf: part.bookmarks ?? [])
        out.bookmarks = (marks.isEmpty && full.bookmarks == nil) ? nil : marks
        return out
    }

    /// 選章畫面列的每一章（照頁碼的順序）
    static func entries(_ data: NotebookData) -> [ChapterEntry] {
        let items = data.outline ?? []
        let table = Table(data)
        let parents = Set(items.compactMap(\.parentID))
        var list: [(row: Int, order: Int, entry: ChapterEntry)] = []
        for (n, item) in items.enumerated() {
            guard let r = outlineRange(item, in: data, table: table) else { continue }
            list.append((r.lowerBound, n, ChapterEntry(id: item.id, title: item.title, depth: table.depths[item.id] ?? 0, rows: r,
                                                       hasChildren: parents.contains(item.id))))
        }
        return list.sorted { ($0.row, $0.entry.depth, $0.order) < ($1.row, $1.entry.depth, $1.order) }.map(\.entry)
    }

    /// 選章之前：沒有自己的大綱、PDF 有目錄 → 先把目錄併進大綱（跟打開大綱面板時一樣），回傳最新的資料
    static func prepare(_ meta: NotebookMeta) -> NotebookData {
        var data = Store.loadNotebook(meta.id)
        if data.pdfOutlineImported != true, (data.outline ?? []).isEmpty {
            let pdf = PDFOutlineReader.entries(for: data)
            if !pdf.isEmpty {
                var items: [OutlineItem] = []
                var stack: [(depth: Int, id: UUID)] = []
                for entry in pdf {
                    while let last = stack.last, last.depth >= entry.depth { stack.removeLast() }
                    var item = OutlineItem(title: entry.title, pageID: entry.pageID)
                    item.parentID = stack.last?.id
                    items.append(item)
                    stack.append((entry.depth, item.id))
                }
                data.outline = items
                data.pdfOutlineImported = true
                Store.saveNotebook(data, id: meta.id)
            }
        }
        return data
    }

    /// 大綱一章 → 分冊
    static func ref(for entry: ChapterEntry, in data: NotebookData) -> ChapterRef? {
        guard let item = data.outline?.first(where: { $0.id == entry.id }) else { return nil }
        return ChapterRef(outline: item.id, start: item.pageID, title: shortTitle(item.title))
    }

    /// 照頁碼範圍（從 1 算）→ 分冊
    static func ref(fromPage a: Int, to b: Int, in data: NotebookData) -> ChapterRef? {
        let n = data.rows.count
        guard n > 0 else { return nil }
        let lo = min(max(min(a, b), 1), n) - 1, hi = min(max(max(a, b), 1), n) - 1
        guard let s = data.rows[lo].pages.first?.id, let e = data.rows[hi].pages.first?.id else { return nil }
        return ChapterRef(outline: nil, start: s, end: e, title: "p\(lo + 1)–\(hi + 1)")
    }

    /// 卡片上的章名不要太長
    static func shortTitle(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > 18 ? String(t.prefix(17)) + "…" : t
    }

    /// 卡片標題：「書名 章名」
    static func caption(_ meta: NotebookMeta, _ ref: ChapterRef) -> String { meta.title + " " + ref.title }

    /// 範圍的文字（第幾頁到第幾頁、共幾頁）
    static func describe(_ ref: ChapterRef, in data: NotebookData) -> String {
        guard let r = range(ref, in: data) else { return "找不到這一章" }
        return "大本第 \(r.lowerBound + 1)～\(r.upperBound + 1) 頁，共 \(r.count) 頁"
    }
}

// MARK: - 選章畫面

/// 「匯入現有的」選好一本之後、或卡片的「做成章節分冊」：最上面「整本」，下面是大綱每一章（小節可以收合），可以勾好幾章。
/// 沒有大綱的書：輸入頁碼範圍
struct ChapterPickView: View {
    let meta: NotebookMeta
    var allowWhole = true
    let done: (_ whole: Bool, _ refs: [ChapterRef]) -> Void
    @State private var data = NotebookData()
    @State private var entries: [ChapterEntry] = []
    @State private var picked: [UUID] = []                 // 照勾的順序
    @State private var whole = false
    @State private var folded: Set<UUID> = []
    @State private var fromPage = "1"
    @State private var toPage = "1"
    @State private var loaded = false

    private var visible: [ChapterEntry] {
        var out: [ChapterEntry] = []
        var hideBelow: Int?
        for e in entries {
            if let h = hideBelow { if e.depth > h { continue } else { hideBelow = nil } }
            out.append(e)
            if folded.contains(e.id) { hideBelow = e.depth }
        }
        return out
    }

    var body: some View {
        List {
            if allowWhole {
                Section {
                    Button {
                        whole.toggle()
                        if whole { picked = [] }
                    } label: {
                        HStack {
                            Image(systemName: whole ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(whole ? Color.accentColor : Color.secondary)
                            Text("整本").foregroundStyle(Color.primary)
                            Spacer()
                            Text("\(data.rows.count) 頁").foregroundStyle(.secondary).font(.footnote)
                        }
                    }
                }
            }
            if entries.isEmpty {
                Section {
                    HStack {
                        Text("第")
                        TextField("1", text: $fromPage).keyboardType(.numberPad).frame(width: 60).textFieldStyle(.roundedBorder)
                        Text("頁到第")
                        TextField("1", text: $toPage).keyboardType(.numberPad).frame(width: 60).textFieldStyle(.roundedBorder)
                        Text("頁")
                    }
                } header: {
                    Text("這本沒有大綱：輸入頁碼範圍")
                } footer: {
                    Text("在筆記本的大綱加上章節，之後就能直接選章，大本插頁、刪頁時範圍也會跟著變。")
                }
            } else {
                Section {
                    ForEach(visible) { e in
                        HStack(spacing: 8) {
                            if e.hasChildren {
                                Button {
                                    if folded.contains(e.id) { folded.remove(e.id) } else { folded.insert(e.id) }
                                } label: {
                                    Image(systemName: folded.contains(e.id) ? "chevron.right" : "chevron.down")
                                        .font(.footnote.weight(.semibold))
                                        .frame(width: 22)
                                }
                                .buttonStyle(.plain)
                            } else {
                                Color.clear.frame(width: 22, height: 1)
                            }
                            Button {
                                whole = false
                                if let i = picked.firstIndex(of: e.id) { picked.remove(at: i) } else { picked.append(e.id) }
                            } label: {
                                HStack {
                                    Image(systemName: picked.contains(e.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(picked.contains(e.id) ? Color.accentColor : Color.secondary)
                                    Text(e.title).foregroundStyle(Color.primary).lineLimit(2)
                                    Spacer()
                                    Text("p\(e.rows.lowerBound + 1)–\(e.rows.upperBound + 1)")
                                        .foregroundStyle(.secondary).font(.footnote).monospacedDigit()
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.leading, CGFloat(e.depth) * 18)
                    }
                } header: {
                    Text("章節（可以勾好幾章，每章一張卡片）")
                }
            }
        }
        .navigationTitle(meta.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(entries.isEmpty || whole ? "放到白板" : (picked.isEmpty ? "放到白板" : "放 \(picked.count) 張")) {
                    finish()
                }
                .disabled(!whole && entries.isEmpty == false && picked.isEmpty)
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            data = Chapters.prepare(meta)
            entries = Chapters.entries(data)
            toPage = "\(max(data.rows.count, 1))"
            // 小節先收起來：只看到最外層的章
            folded = Set(entries.filter { $0.hasChildren }.map(\.id))
            if SelfTest.scene == "chapters", let first = entries.first { picked = [first.id] }
        }
    }

    private func finish() {
        if whole { done(true, []); return }
        if entries.isEmpty {
            let a = Int(fromPage) ?? 1, b = Int(toPage) ?? a
            if let r = Chapters.ref(fromPage: a, to: b, in: data) { done(false, [r]) }
            return
        }
        let refs = picked.compactMap { id in entries.first { $0.id == id }.flatMap { Chapters.ref(for: $0, in: data) } }
        done(false, refs)
    }
}

/// 卡片的「做成章節分冊」：包一層 NavigationStack 的選章畫面
struct ChapterPickSheet: View {
    let meta: NotebookMeta
    let done: ([ChapterRef]) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ChapterPickView(meta: meta, allowWhole: false) { _, refs in
                dismiss()
                done(refs)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}
