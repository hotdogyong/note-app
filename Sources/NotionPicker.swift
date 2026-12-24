import SwiftUI

// NotionPicker.swift：選想法的面板背後的資料（Notion 匯入分支；畫面在 NotionPanel.swift）
//   - 選資料庫（記住上次的）→ 清單一批一批進來 → 搜尋、篩選、勾選 → 抓全文 → 放上白板
//   - 全文只抓有勾的；抓過的留著，取消、斷線再來一次不用從頭抓

/// 打開選想法的面板
struct NotionPickRequest: Identifiable {
    let id = UUID()
}

@MainActor
final class NotionPicker: ObservableObject {
    /// 一列跟這張白板的關係
    enum Mark: Equatable, Sendable { case new, here, newer, gone }

    /// 清單上只看哪些
    enum Scope: Int, CaseIterable, Identifiable, Sendable {
        case all, new, here, newer, gone
        var id: Int { rawValue }
        var name: String {
            switch self {
            case .all: return "全部"
            case .new: return "還沒放過的"
            case .here: return "已經在白板上的"
            case .newer: return "原文有更新的"
            case .gone: return "放過、後來刪掉的"
            }
        }
    }

    struct Work: Equatable, Sendable {
        var text: String
        var part: Double
    }

    /// 抓不到全文的
    struct Miss: Identifiable, Sendable {
        var row: NotionRow
        var why: String
        var id: String { row.id }
    }

    private(set) weak var host: NotebookView?
    private let link = NotionLink.shared

    @Published private(set) var sources: [NotionSource] = []
    @Published private(set) var finding = false              // 正在找有哪些資料庫
    @Published private(set) var source: NotionSource?
    @Published private(set) var fields: [NotionField] = []
    @Published private(set) var rows: [NotionRow] = []
    @Published private(set) var shown: [NotionRow] = []      // 搜尋、篩選之後的
    @Published private(set) var marks: [String: Mark] = [:]
    @Published private(set) var loading = false              // 清單還在一批一批進來
    @Published private(set) var cutOff = false               // 超過 Notion 一次能給的 10,000 個，後面的沒拿到
    @Published private(set) var problem: String?
    @Published private(set) var keyRefused = false           // 金鑰不對：要重新貼
    /// 抓全文、排版的進度。做的時候螢幕不要自己關掉（關了 App 就停在一半）
    @Published private(set) var work: Work? {
        didSet {
            if (work == nil) != (oldValue == nil) { UIApplication.shared.isIdleTimerDisabled = work != nil }
        }
    }
    @Published private(set) var misses: [Miss] = []
    @Published var asking = false                            // 有抓不到的：問要不要先放其他的
    @Published private(set) var finished: String?            // 放好了，要跟使用者說的話

    @Published var search = "" { didSet { if search != oldValue { refilter() } } }
    @Published var filters: [String: Set<String>] = [:] { didSet { if filters != oldValue { refilter() } } }      // 欄位 → 標籤（空字串＝沒有填）
    @Published var scope = Scope.all { didSet { if scope != oldValue { refilter() } } }
    @Published var picked: Set<String> = []
    @Published var group = NotionGroup.none
    @Published var links = true
    @Published var peek: Int? = 3                            // 標題以外顯示幾行；nil＝全部

    private var ids = Set<String>()
    private var cards: [String: NotionCard] = [:]            // 抓好全文的
    private var chosen: [NotionRow] = []                     // 這次要放的
    private var seen: String?                                // 上次放的時候，最新的想法是什麼時候寫的
    private var finder: Task<Void, Never>?
    private var loader: Task<Void, Never>?
    private var checker: Task<Void, Never>?
    private var runner: Task<Void, Never>?

    init(host: NotebookView) {
        self.host = host
        Self.current = self
    }

    // MARK: 上次怎麼放的（每張白板自己記；新的白板照整個 App 上次的）

    private static let lastKey = "notionLast"
    static var last: NotionBoard? {
        get { UserDefaults.standard.data(forKey: lastKey).flatMap { try? JSONDecoder().decode(NotionBoard.self, from: $0) } }
        set {
            if let n = newValue, let data = try? JSONEncoder().encode(n) {
                UserDefaults.standard.set(data, forKey: lastKey)
            } else {
                UserDefaults.standard.removeObject(forKey: lastKey)
            }
        }
    }

    // MARK: 選資料庫

    /// 面板打開（或剛貼好金鑰）：上次那個資料庫直接打開，同時看看有哪些可以選
    func start() {
        guard finder == nil, source == nil, let client = link.client() else { return }
        problem = nil
        keyRefused = false
        finding = true
        let remembered = host?.model.notebook.notion?.source ?? Self.last?.source
        finder = Task { [weak self] in
            if let remembered, let got = try? await client.open(remembered), !Task.isCancelled {
                self?.choose(got.source, fields: got.fields)
            }
            await self?.find(client)
        }
    }

    /// 重新看一次有哪些資料庫（剛加進連線的要等一下才查得到）
    func reloadSources() {
        guard let client = link.client() else { return }
        finder?.cancel()
        problem = nil
        keyRefused = false
        finding = true
        finder = Task { [weak self] in await self?.find(client) }
    }

    private func find(_ client: NotionClient) async {
        do {
            let list = try await client.sources()
            guard !Task.isCancelled else { return }
            sources = list
            finding = false
            if source == nil, list.count == 1 { choose(list[0]) }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            finding = false
            if source == nil { fail(error) }                 // 已經打開上次那個的話，清單拿不到不用吵
        }
        finder = nil
    }

    /// 打開一個資料庫：先拿欄位，清單一批一批進來
    func choose(_ s: NotionSource, fields known: [NotionField]? = nil) {
        guard work == nil, let client = link.client() else { return }
        loader?.cancel()
        checker?.cancel()
        source = s
        fields = []
        rows = []
        ids = []
        shown = []
        cards = [:]
        chosen = []
        picked = []
        filters = [:]
        scope = .all
        search = ""
        problem = nil
        keyRefused = false
        cutOff = false
        loading = true
        let id = s.id
        loader = Task { [weak self] in
            do {
                let fields: [NotionField]
                if let known { fields = known } else { fields = try await client.fields(of: id) }
                self?.opened(fields)
                let whole = try await client.rows(of: id, fields: fields) { [weak self] batch in await self?.add(batch, to: id) }
                self?.loaded(id, whole: whole)
            } catch is CancellationError {
                return
            } catch {
                self?.stopped(id, error)
            }
        }
    }

    /// 重新讀一次清單（剛在 Notion 寫了新的）。勾好的、篩選都留著
    func reload() {
        guard work == nil, let s = source, let client = link.client() else {
            if source == nil { reloadSources() }
            return
        }
        loader?.cancel()
        checker?.cancel()
        problem = nil
        keyRefused = false
        loading = true
        let id = s.id
        loader = Task { [weak self] in
            do {
                let fields = try await client.fields(of: id)
                let pile = NotionRowPile()
                let whole = try await client.rows(of: id, fields: fields) { await pile.add($0) }
                let all = await pile.rows
                guard !Task.isCancelled else { return }
                self?.replace(all, fields: fields, id: id, whole: whole)
            } catch is CancellationError {
                return
            } catch {
                self?.stopped(id, error)
            }
        }
    }

    /// 面板關掉：還在跑的都停
    func stop() {
        for t in [finder, loader, checker, runner] { t?.cancel() }
        finder = nil
        runner = nil
        work = nil
        if Self.current === self { Self.current = nil }
    }

    private func opened(_ f: [NotionField]) {
        guard let source else { return }
        fields = f
        refreshMarks()
        let mine = host?.model.notebook.notion
        seen = mine?.seen?[source.id]
        let before = mine?.source == source.id ? mine : (Self.last?.source == source.id ? Self.last : nil)
        links = before?.links ?? true
        if let r = before?.rows { peek = r < 0 ? nil : r } else { peek = 3 }
        let tags = tagFields
        if let g = before?.group, g.isEmpty || tags.contains(where: { $0.id == g }) {
            group = g.isEmpty ? .none : .field(g)
        } else if let best = tags.first(where: { $0.kind != .checkbox }) {
            group = .field(best.id)
        } else {
            group = .none
        }
        // 這張白板已經有這個資料庫的想法：新的集中放一個「新加入」區塊，不去動排好的
        if host?.notionOnBoard().values.contains(where: { $0.notion?.source == source.id }) ?? false { group = .fresh }
    }

    private func add(_ batch: [NotionRow], to id: String) {
        guard source?.id == id else { return }
        let new = batch.filter { ids.insert($0.id).inserted }
        rows += new
        pickNew(new)
        refilter()
    }

    /// 上次放過之後才寫的想法：先幫他勾起來（第一次打開、以前就有的不自動勾）
    private func pickNew(_ new: [NotionRow]) {
        guard let seen else { return }
        for r in new where r.created > seen && mark(r.id) == .new { picked.insert(r.id) }
    }

    private func loaded(_ id: String, whole: Bool) {
        guard source?.id == id, !Task.isCancelled else { return }
        cutOff = !whole
        loading = false
        check()
    }

    private func replace(_ all: [NotionRow], fields f: [NotionField], id: String, whole: Bool) {
        guard source?.id == id else { return }
        fields = f
        let old = ids
        ids = []
        rows = all.filter { ids.insert($0.id).inserted }
        refreshMarks()
        picked.formIntersection(ids)
        pickNew(rows.filter { !old.contains($0.id) })
        for key in filters.keys where !f.contains(where: { $0.id == key }) { filters[key] = nil }
        if case .field(let g) = group, !f.contains(where: { $0.id == g }) { group = .none }
        refilter()
        cutOff = !whole
        loading = false
        check()
    }

    private func stopped(_ id: String, _ error: Error) {
        guard source?.id == id, !Task.isCancelled else { return }
        loading = false
        fail(error)
    }

    private func fail(_ error: Error) {
        problem = NotionLink.words(error)
        if let e = error as? NotionError, e == .badKey || e == .noKey { keyRefused = true }
    }

    /// 白板上已經有的，原文有沒有改過（只在面板打開時查，不在背景連線）
    private func check() {
        guard let host, let client = link.client(), marks.values.contains(where: { $0 != .gone }) else { return }
        let rows = rows, fields = fields
        checker = Task { [weak self, weak host] in
            guard let host else { return }
            _ = try? await NotionChecker.check(rows, fields: fields, client: client, host: host)
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    // MARK: 清單

    /// 白板上變了（比對畫面換過、剛檢查完）
    func refresh() {
        refreshMarks()
        refilter()
    }

    private func refreshMarks() {
        guard let host else { return }
        var out: [String: Mark] = [:]
        for id in host.model.notebook.notion?.placed ?? [] { out[id] = .gone }
        for (id, box) in host.notionOnBoard() { out[id] = box.notion?.newer == nil ? .here : .newer }
        if out != marks { marks = out }
        let keep = picked.filter { canPick($0) }
        if keep != picked { picked = keep }
        if out.isEmpty, scope != .all { scope = .all }
    }

    func mark(_ id: String) -> Mark { marks[id] ?? .new }

    /// 已經在白板上的不能再放一次；放過又刪掉的可以
    func canPick(_ id: String) -> Bool {
        let m = mark(id)
        return m == .new || m == .gone
    }

    func toggle(_ id: String) {
        guard canPick(id) else { return }
        if picked.contains(id) { picked.remove(id) } else { picked.insert(id) }
    }

    /// 全選、全不選只管現在看得到的（篩選之後的）
    var allPicked: Bool {
        let list = shown.lazy.filter { self.canPick($0.id) }
        return !list.isEmpty && list.allSatisfy { self.picked.contains($0.id) }
    }

    var anyPickable: Bool { shown.contains { canPick($0.id) } }

    func toggleAll() {
        let list = shown.map(\.id).filter { canPick($0) }
        if allPicked { picked.subtract(list) } else { picked.formUnion(list) }
    }

    var filtering: Bool { scope != .all || filters.values.contains { !$0.isEmpty } }

    func clearFilters() {
        filters = [:]
        scope = .all
    }

    private func refilter() {
        let words = search.split(whereSeparator: \.isWhitespace).map(String.init)
        let wanted = filters.filter { !$0.value.isEmpty }
        shown = rows.filter { r in
            for w in words where !r.plain.localizedStandardContains(w) { return false }
            for (field, names) in wanted {
                let mine = r.tags[field] ?? []
                if mine.isEmpty ? !names.contains("") : !mine.contains(where: { names.contains($0.name) }) { return false }
            }
            switch scope {
            case .all: return true
            case .new: return mark(r.id) == .new
            case .here: return mark(r.id) == .here || mark(r.id) == .newer
            case .newer: return mark(r.id) == .newer
            case .gone: return mark(r.id) == .gone
            }
        }
    }

    /// 可以拿來分群、篩選的欄位
    var tagFields: [NotionField] { fields.filter { $0.isTag && !$0.options.isEmpty } }

    /// 清單上的小標籤（沒打勾的不用寫）
    func tags(_ r: NotionRow) -> [NotionOption] {
        var out: [NotionOption] = []
        for f in tagFields {
            for t in r.tags[f.id] ?? [] where !out.contains(t) && !(f.kind == .checkbox && t == f.options.last) { out.append(t) }
        }
        return out
    }

    var hasRelations: Bool { fields.contains { $0.kind == .relation } }

    var countText: String {
        if loading { return rows.isEmpty ? "讀取中…" : "讀取中，已經有 \(rows.count) 個" }
        var out = shown.count == rows.count ? "\(rows.count) 個想法" : "符合 \(shown.count) 個（共 \(rows.count) 個）"
        guard !picked.isEmpty else { return out }
        out += "，勾了 \(picked.count) 個"
        if shown.count < rows.count {
            let hidden = picked.count - shown.lazy.filter { self.picked.contains($0.id) }.count
            if hidden > 0 { out += "（其中 \(hidden) 個被篩掉了）" }
        }
        return out
    }

    /// 關聯連到的資料庫沒有加進連線：那些線畫不出來
    var linkHint: String? {
        guard links, !sources.isEmpty else { return nil }
        let known = Set(sources.map { NotionParse.id($0.id) })
        let lost = fields.filter { f in f.kind == .relation && (f.target.map { !known.contains($0) } ?? false) }.map(\.name)
        return lost.isEmpty ? nil : "「" + lost.joined(separator: "」「") + "」連到的資料庫沒有加進連線，那些線畫不出來"
    }

    /// 勾很多的時候大概要多久（一篇全文一次連線，再加上排版）
    var longWait: String? {
        guard picked.count > 60 else { return nil }
        let minutes = max(Int((Double(picked.count) * 0.7 / 60).rounded()), 1)
        return "要抓 \(picked.count) 篇全文，大約 \(minutes) 分鐘；中途可以取消，抓好的會留著"
    }

    // MARK: 抓全文、放上白板

    func place() {
        guard work == nil, source != nil else { return }
        let list = rows.filter { picked.contains($0.id) && canPick($0.id) }
        fetch(list)
    }

    /// 再試一次：抓好的不用重抓
    func retry() { fetch(chosen) }

    /// 抓不到的先不管，放其他的
    func placeRest() {
        guard work == nil else { return }
        work = Work(text: "準備放上白板", part: 0)
        runner = Task { [weak self] in await self?.put() }
    }

    func cancel() {
        runner?.cancel()
        runner = nil
        work = nil
    }

    /// 要畫成線的關聯欄位（不畫線就不用拿）
    private var lineFields: [String] { links ? NotionField.lines(fields).map(\.id) : [] }

    private func ready(_ r: NotionRow) -> Bool {
        guard let c = cards[r.id] else { return false }
        return c.row.edited == r.edited && c.row.more.isDisjoint(with: lineFields)
    }

    private func fetch(_ list: [NotionRow]) {
        guard work == nil, !list.isEmpty, let client = link.client() else { return }
        chosen = list
        problem = nil                                        // misses 先不清：提示正在關掉，清了會閃一下「有 0 個」
        checker?.cancel()                                    // 讓路給要放的
        let need = list.filter { !ready($0) }
        let relations = lineFields
        let total = list.count, have = total - need.count
        step(have, of: total, start: true)
        runner = Task { [weak self] in
            do {
                let lost = try await NotionChecker.each(need, done: { [weak self] n in await self?.step(have + n, of: total) }) { [weak self] row -> Miss? in
                    do {
                        let card = try await NotionPicker.card(row, relations: relations, client: client)
                        await self?.keep(card)
                        return nil
                    } catch let e as NotionError where !e.stopsAll {
                        return Miss(row: row, why: e == .notShared ? "已經刪掉，或沒有分享給這個連線" : e.text)
                    }
                }.compactMap { $0 }
                guard !Task.isCancelled else { return }
                if lost.isEmpty { await self?.put() } else { self?.ask(lost) }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self?.work = nil
                self?.fail(error)
            }
        }
    }

    /// 一個想法的全文；關聯太多、清單上沒給完的一起補齊
    private nonisolated static func card(_ row: NotionRow, relations: [String], client: NotionClient) async throws -> NotionCard {
        var row = row
        let body = try await client.body(of: row.id)
        for f in relations where row.more.contains(f) {
            row.links[f] = try await client.links(of: row.id, field: f)
            row.more.remove(f)
        }
        return NotionCard(row: row, body: body)
    }

    private func keep(_ card: NotionCard) { cards[card.row.id] = card }

    private func step(_ n: Int, of total: Int, start: Bool = false) {
        guard start || work != nil else { return }           // 取消了
        work = Work(text: "抓全文 \(n)／\(total)", part: Double(n) / Double(max(total, 1)))
    }

    private func ask(_ lost: [Miss]) {
        misses = lost
        work = nil
        asking = true
    }

    private func put() async {
        let list = chosen.compactMap { cards[$0.id] }
        guard let host, let source, !list.isEmpty else {
            work = nil
            return
        }
        var plan = NotionPlan(source: source, fields: fields)
        plan.group = group
        plan.links = links
        plan.rows = peek
        plan.related = rows
        plan.newest = rows.map(\.created).max()
        let said = await host.placeNotion(list, plan: plan) { [weak self] text, part in self?.work = Work(text: text, part: part) }
        guard !Task.isCancelled else { return }
        work = nil
        if let said {
            Self.last = host.model.notebook.notion.map { NotionBoard(source: $0.source, group: $0.group, links: $0.links, rows: $0.rows) }
            finished = said
        } else {
            problem = "沒有放上去，再按一次試試看"
        }
    }

    /// 重新貼好金鑰：接著剛剛的地方
    func reconnected() {
        if source == nil { start() } else { reload() }
    }

    var chosenCount: Int { chosen.count }

    /// 自動測試用：現在開著的面板、有沒有在忙
    private(set) static weak var current: NotionPicker?
    var idle: Bool { work == nil && !loading && !finding }
}

extension NotionError {
    /// 其他的也一定抓不到：不用一個一個試
    var stopsAll: Bool {
        switch self {
        case .noKey, .badKey, .noPermission, .offline: return true
        case .notShared, .busy, .other: return false
        }
    }
}
