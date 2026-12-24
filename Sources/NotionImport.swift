import PencilKit
import UIKit

// NotionImport.swift：把 Notion 的想法放上白板、認重複、標記原文有更新（Notion 匯入分支）
//   - 一個想法一個方塊（預設模板、一樣寬），同一群包一個區塊，關聯變成連線；全部一次放上，按一次上一步整批收回
//   - 每個方塊記著 Notion 的頁面編號（TextBox.notion）：再匯入時已經在白板上的不會再放，也不會被動到
//   - 原文改過只在方塊上做記號（NotionRef.newer），換不換由使用者決定

/// 一個抓完全文、準備放上白板的想法
struct NotionCard: Sendable {
    var row: NotionRow
    var body: NotionBody

    var text: String { NotionText.compose(title: row.title, body: body.text) }
}

/// 怎麼分群
enum NotionGroup: Hashable {
    case none
    case field(String)           // 照哪個欄位（欄位編號）
    case fresh                   // 全部放進一個「新加入」區塊（這張白板已經有同一個資料庫的想法時的預設）
}

struct NotionPlan {
    var source: NotionSource
    var fields: [NotionField]
    var group: NotionGroup = .none
    var links = true
    var rows: Int? = 3           // 標題以外顯示幾行；nil＝全部
    var related: [NotionRow] = []   // 清單上的其他列：已經在白板上的那些也可能指到新的
    var newest: String?             // 清單上最新的那個是什麼時候寫的：下次打開面板，比這個新的先勾起來
}

enum NotionColor {
    /// 區塊外框：App 的六種顏色裡最接近的
    static func frame(_ c: String) -> Int {
        switch c {
        case "blue": return 0
        case "orange", "yellow", "brown": return 1
        case "green": return 2
        case "purple": return 3
        case "red", "pink": return 4
        default: return 5
        }
    }

    /// 區塊裡面：外框那六種分不出來的（黃、粉紅、咖啡）用 Notion 自己的顏色
    static func fill(_ c: String) -> [Double]? {
        switch c {
        case "yellow": return [0.95, 0.78, 0.22]
        case "pink": return [0.90, 0.48, 0.68]
        case "brown": return [0.62, 0.45, 0.34]
        default: return nil
        }
    }
}

extension NotebookView {
    // MARK: 白板上已經有哪些

    /// 這張白板上的想法（Notion 頁面編號 → 方塊），含收合在區塊裡的
    func notionOnBoard() -> [String: TextBox] {
        var out: [String: TextBox] = [:]
        func add(_ texts: [TextBox]) {
            for t in texts { if let id = t.notion?.page, out[id] == nil { out[id] = t } }
        }
        func open(_ frames: [BoardFrame]) {
            for f in frames {
                guard let s = f.stash else { continue }
                add(s.texts)
                open(s.frames)
            }
        }
        if let page = model.notebook.rows.first?.pages.first { add(page.texts ?? []) }
        open(model.notebook.frames ?? [])
        return out
    }

    /// 放過哪些（跟著上一步一起回復：收回匯入之後不會說「之前放過」）
    private func setNotionPlaced(_ ids: [String]) {
        let old = model.notebook.notion?.placed ?? []
        guard old != ids else { return }
        var n = model.notebook.notion ?? NotionBoard()
        n.placed = ids
        model.notebook.notion = n
        model.save()
        history.registerUndo(withTarget: self) { $0.setNotionPlaced(old) }
    }

    /// 這張白板上次怎麼匯入的（不算一步）
    func rememberNotion(_ plan: NotionPlan) {
        var n = model.notebook.notion ?? NotionBoard()
        n.source = plan.source.id
        if case .field(let id) = plan.group { n.group = id } else if plan.group == .none { n.group = "" }
        n.links = plan.links
        n.rows = plan.rows ?? -1
        if let t = plan.newest { n.seen = (n.seen ?? [:]).merging([plan.source.id: t], uniquingKeysWith: max) }
        guard n != model.notebook.notion else { return }
        model.notebook.notion = n
        model.save()
    }

    // MARK: 放上去

    /// 新方塊的樣子：跟點兩下新增的一樣（預設模板、字級、顏色、框）
    private func notionBox(on page: NotePage) -> TextBox {
        var box = TextBox()
        box.markdown = true
        box.fontSize = TextDefaults.size(model.meta.id) * pageScaleFactor(page.spec)
        box.bold = TextDefaults.bold(model.meta.id)
        let dark = page.isDarkBackground
        box.rgba = TextDefaults.rgba(model.meta.id) ?? defaultTextRGBA(pdf: !dark)
        let style = TextStyleDefault.load(dark: dark)
        if style.fill != nil {
            box.fill = style.fill
            box.fillMode = style.fillMode
            box.shape = style.shape
            box.rgba = TextBoxStyle.readable(text: box.rgba, fill: box.fill, mode: box.fillMode)
        }
        applyDefaultTemplate(&box, page: page)
        let wide = (box.fontSize * 17).rounded()             // 大約 17 個中文字寬
        box.width = wide
        box.fixedWidth = wide
        return box
    }

    /// 一批想法放上白板。progress：（說明, 0～1）。回傳要跟使用者說的話；nil＝沒有放（關掉了、取消了）
    func placeNotion(_ cards: [NotionCard], plan: NotionPlan, progress: @escaping @MainActor (String, Double) -> Void) async -> String? {
        guard isBoard, !readOnly, let first = boardPV, !cards.isEmpty else { return nil }
        let pageID = first.page.id
        // 1. 每個方塊的字和樣子
        let style = notionBox(on: first.page)
        let now = Date()
        var boxes: [String: TextBox] = [:]
        for c in cards {
            var b = style
            b.id = UUID()
            b.text = c.text
            b.peek = plan.rows
            var field: String?
            if case .field(let f) = plan.group { field = f }
            b.notion = NotionRef(page: c.row.id, source: plan.source.id, url: c.row.url, edited: NotionParse.settled(c.row.edited, now: now),
                                 stamp: NotionText.stamp(c.text), tags: c.row.tagNames(plan.fields, grouped: field), group: field,
                                 images: c.body.images == 0 ? nil : c.body.images)
            boxes[c.row.id] = b
        }
        // 2. 先排好版，量出真正的高度（一次幾個，才看得到進度）
        let order = cards.map(\.row.id)
        let all = order.compactMap { boxes[$0] }
        let wrap = textWrapWidth(first.page.spec)
        for start in stride(from: 0, to: all.count, by: 6) {
            progress("排版 \(min(start + 6, all.count))／\(all.count)", Double(start) / Double(all.count))
            await RemoteAPI.renderMath(Array(all[start ..< min(start + 6, all.count)]), wrap: wrap, timeout: 20)
            if Task.isCancelled { return nil }
        }
        progress("找空的地方", 1)
        // 3. 白板上的筆跡在哪裡（很多的時候在背景算）
        let ink = await Self.inkRects(DrawingBox(drawing: first.canvas.drawing))
        guard !Task.isCancelled, await stillOpen(), !readOnly, let pv = boardPV, pv.page.id == pageID else { return nil }

        // 從這裡開始不能再等別的事：資料拿最新的，一次放上
        let have = notionOnBoard()
        let ids = order.filter { have[$0] == nil }
        guard !ids.isEmpty else { return nil }
        var groups = notionGroups(ids, cards: cards, plan: plan)
        let page = pv.page
        func outer(_ id: String) -> CGRect { boxes[id].map { PageRenderer.textFrameRect($0, page: page) } ?? .zero }
        let sizes = groups.map { $0.ids.map { outer($0).size } }
        let framed = plan.group != .none
        var look = NotionLayout.Look(width: sizes.joined().map(\.width).max() ?? 280, framed: framed)
        look.gap = (style.fontSize * 1.1).rounded()
        look.pad = (style.fontSize * 1.1).rounded()
        look.between = (style.fontSize * 2.4).rounded()
        let spec = page.spec
        // 整批剛好放進畫面時的縮放；區塊的標題在畫面上固定 34 點高，縮小時要留多一點
        func fit(_ size: CGSize) -> CGFloat {
            min(bounds.width * 0.92 / max(size.width, 1), bounds.height * 0.76 / max(size.height, 1), boardScale)
        }
        look.aspect = max(bounds.width * 0.92 / max(bounds.height * 0.76, 1), 0.6)
        var laid = NotionLayout.arrange(sizes, look: look)
        var title: CGFloat = 0
        if framed {
            title = 40 / max(fit(laid.size), 0.05)
            look.row = title + look.gap
            laid = NotionLayout.arrange(sizes, look: look)
        }
        // 4. 找離目前畫面最近的空地
        let total = CGSize(width: laid.size.width, height: laid.size.height + title)
        let seen = boardVisibleRect() ?? CGRect(x: 0, y: 0, width: spec.width, height: spec.height)
        let whole = CGRect(x: 0, y: 0, width: spec.width, height: spec.height)
        let margin = max(look.between, 24 / max(fit(laid.size), 0.05))
        let spot = NotionLayout.room(for: total, near: CGPoint(x: seen.midX, y: seen.midY), in: whole.insetBy(dx: 12, dy: 12),
                                     avoiding: notionTaken(pv) + ink, margin: margin)
        let corner = spot ?? CGPoint(x: min(max(seen.midX - total.width / 2, 12), max(spec.width - total.width - 12, 12)),
                                     y: min(max(seen.midY - total.height / 2, 12), max(spec.height - total.height - 12, 12)))
        let origin = CGPoint(x: corner.x, y: corner.y + title)
        // 5. 位置寫進去
        var frames = model.notebook.frames ?? []
        var place: [String: CGRect] = [:]
        for (g, p) in laid.placed.enumerated() {
            for (i, o) in p.origins.enumerated() {
                let id = groups[g].ids[i]
                guard var b = boxes[id] else { continue }
                let r = outer(id)                              // 方塊在 (0,0) 時外框在哪裡
                b.x = (origin.x + o.x - r.minX).rounded()
                b.y = (origin.y + o.y - r.minY).rounded()
                boxes[id] = b
                place[id] = r.offsetBy(dx: b.x, dy: b.y)
            }
            if framed {
                let r = p.frame.offsetBy(dx: origin.x, dy: origin.y)
                var f = BoardFrame(name: groups[g].name, x: r.minX.rounded(), y: r.minY.rounded(), width: r.width.rounded(.up), height: r.height.rounded(.up))
                f.color = NotionColor.frame(groups[g].color)
                f.fill = NotionColor.fill(groups[g].color)
                f.fillAlpha = f.fill == nil ? nil : 0.12
                frames.append(f)
                groups[g].frame = f.id
            }
        }
        var texts = model.texts(of: pageID)
        for (id, t) in have where place[id] == nil { place[id] = PageRenderer.textFrameRect(t, page: page) }
        texts += ids.compactMap { boxes[$0] }
        // 6. 關聯
        let owners = Dictionary(have.map { ($0.key, $0.value.id) } + ids.compactMap { id in boxes[id].map { (id, $0.id) } }, uniquingKeysWith: { a, _ in a })
        let onPage = Set(texts.map(\.id))
        let more = plan.links ? notionLinks(cards.map(\.row), plan: plan, fresh: Set(ids), owners: owners.filter { onPage.contains($0.value) }, place: place, old: model.links(of: pageID)) : []
        // 7. 一次放上（一步）
        history.beginUndoGrouping()
        setBoardMarks(frames: frames, pins: model.notebook.pins ?? [])
        remoteApply(pageID: pageID, texts: texts, links: model.links(of: pageID) + more, focus: nil, message: nil)
        setNotionPlaced((model.notebook.notion?.placed ?? []) + ids.filter { !(model.notebook.notion?.placed ?? []).contains($0) })
        history.endUndoGrouping()
        rememberNotion(plan)
        // 8. 看整批。原本看的地方跑到畫面外才插旗子（還看得到的話，旗子只會擋住東西）
        let look2 = fit(total)
        let middle = CGPoint(x: corner.x + total.width / 2, y: corner.y + total.height / 2)
        let window = CGRect(x: middle.x, y: middle.y, width: 0, height: 0).insetBy(dx: -bounds.width / look2 / 2, dy: -bounds.height / look2 / 2)
        if !window.contains(CGPoint(x: seen.midX, y: seen.midY)) { rememberPlace(before: nil) }
        boardShow(center: middle, zoom: look2 / max(baseScale, 0.0001))
        var said = "放了 \(ids.count) 個想法"
        var extra: [String] = []
        if framed { extra.append("\(groups.count) 個區塊") }
        if !more.isEmpty { extra.append("\(more.count) 條線") }
        if !extra.isEmpty { said += "（" + extra.joined(separator: "、") + "）" }
        if spot == nil { said += "，白板太滿，疊在別的東西上面了" }
        return said + "。按一次上一步整批收回"
    }

    /// 100% 時一點白板是幾點畫面
    private var boardScale: CGFloat { baseScale * boardZoom100 }

    private struct NotionBunch {
        var name: String
        var color: String
        var ids: [String]
        var frame: UUID?
    }

    /// 分群：照欄位選項在 Notion 裡的順序；好幾個標籤的放第一個；沒有標籤的「未分類」放最後
    private func notionGroups(_ ids: [String], cards: [NotionCard], plan: NotionPlan) -> [NotionBunch] {
        switch plan.group {
        case .none:
            return [NotionBunch(name: "", color: "default", ids: ids)]
        case .fresh:
            let c = Calendar.current.dateComponents([.month, .day], from: Date())
            return [NotionBunch(name: "新加入 \(c.month ?? 1)/\(c.day ?? 1)", color: "blue", ids: ids)]
        case .field(let key):
            let rows = Dictionary(cards.map { ($0.row.id, $0.row) }, uniquingKeysWith: { a, _ in a })
            var out: [NotionBunch] = []
            var rest: [String] = []
            for o in plan.fields.first(where: { $0.id == key })?.options ?? [] { out.append(NotionBunch(name: o.name, color: o.color, ids: [])) }
            for id in ids {
                guard let tag = rows[id]?.first(key) else {
                    rest.append(id)
                    continue
                }
                if let i = out.firstIndex(where: { $0.name == tag.name }) {
                    out[i].ids.append(id)
                } else {
                    out.append(NotionBunch(name: tag.name, color: tag.color, ids: [id]))
                }
            }
            out.removeAll { $0.ids.isEmpty }
            if !rest.isEmpty { out.append(NotionBunch(name: "未分類", color: "default", ids: rest)) }
            return out
        }
    }

    /// 白板上已經有東西的地方（文字、圖片、區塊連標題、圖釘）
    private func notionTaken(_ pv: NotePageView) -> [CGRect] {
        var out: [CGRect] = []
        for t in model.texts(of: pv.page.id) {
            if let v = pv.textViews[t.id] {
                let r = v.linkRect                             // 畫面上量好的（頁面座標；展開中的也是收起來的大小）
                if r.width > 1, r.height > 1 {
                    out.append(r)
                    continue
                }
            }
            out.append(PageRenderer.textFrameRect(t, page: pv.page))
        }
        for b in model.images(of: pv.page.id) { out.append(SelectionEditorView.imageBounds(of: b)) }
        for f in model.notebook.frames ?? [] { out.append(CGRect(x: f.x, y: f.y - 44, width: f.width, height: f.height + 44)) }
        for p in model.notebook.pins ?? [] where !p.isHidden { out.append(CGRect(x: p.x - 20, y: p.y - 40, width: 40, height: 44)) }
        return out
    }

    /// 每一筆的範圍；很多筆就在背景算
    private nonisolated static func inkRects(_ ink: DrawingBox) async -> [CGRect] {
        await Task.detached(priority: .userInitiated) {
            // 一筆一筆的範圍併成一格一格的，幾萬筆也只有幾百塊
            var cells = Set<SIMD2<Int32>>()
            let side: CGFloat = 200
            for s in ink.drawing.strokes {
                let b = s.renderBounds
                guard !b.isNull, !b.isInfinite else { continue }
                let x0 = Int32(max(b.minX / side, 0)), x1 = Int32(max(b.maxX / side, 0))
                let y0 = Int32(max(b.minY / side, 0)), y1 = Int32(max(b.maxY / side, 0))
                guard x1 >= x0, y1 >= y0 else { continue }
                for y in y0 ... y1 { for x in x0 ... x1 { cells.insert(SIMD2(x, y)) } }
            }
            return cells.map { CGRect(x: CGFloat($0.x) * side, y: CGFloat($0.y) * side, width: side, height: side) }
        }.value
    }

    /// 關聯變成連線：兩邊都在白板上才畫；互相指的只畫一條（沒有箭頭），單向的有箭頭。已經有線的不再畫
    private func notionLinks(_ rows: [NotionRow], plan: NotionPlan, fresh: Set<String>, owners: [String: UUID], place: [String: CGRect], old: [BoxLink]) -> [BoxLink] {
        struct Pair: Hashable { var a: String; var b: String }
        let fields = plan.fields.filter { $0.kind == .relation }
        let named = fields.count > 1                           // 好幾種關聯才寫是哪一種
        var out: [BoxLink] = []
        var index: [Pair: Int] = [:]
        var linked = Set(old.flatMap { [Pair(a: $0.from.uuidString, b: $0.to.uuidString), Pair(a: $0.to.uuidString, b: $0.from.uuidString)] })
        var known = Set<String>()
        for r in rows + plan.related where known.insert(r.id).inserted {
            guard let from = owners[r.id], let ra = place[r.id] else { continue }
            for f in fields {
                for target in r.links[f.id] ?? [] where target != r.id {
                    guard fresh.contains(r.id) || fresh.contains(target), let to = owners[target], let rb = place[target] else { continue }
                    if let i = index[Pair(a: target, b: r.id)] {           // 對方已經指過來：互相的，不用箭頭
                        out[i].arrow = 1
                        continue
                    }
                    guard index[Pair(a: r.id, b: target)] == nil, !linked.contains(Pair(a: from.uuidString, b: to.uuidString)) else { continue }
                    let side = NotionLayout.sides(ra, rb)
                    var l = BoxLink(from: from, fromSide: side.from, to: to, toSide: side.to)
                    l.route = 2
                    l.under = true                             // 從別的方塊底下經過，不會劃過字
                    if named { l.label = f.name }
                    index[Pair(a: r.id, b: target)] = out.count
                    out.append(l)
                    linked.insert(Pair(a: to.uuidString, b: from.uuidString))
                    if out.count >= 600 { return out }
                }
            }
        }
        return out
    }

    // MARK: 原文有更新

    /// 查到的結果記在方塊上。不算一步、不動方塊的字；收合在區塊裡的也記
    func markNotion(_ news: [NotionNews]) {
        guard !news.isEmpty, let row = model.notebook.rows.first, let page = row.pages.first else { return }
        if activeText != nil { endTextSelection() }            // 正在打字的那塊先寫進資料，才不會蓋掉
        let by = Dictionary(news.map { ($0.page, $0) }, uniquingKeysWith: { a, _ in a })
        var changed = false
        func mark(_ texts: inout [TextBox]) {
            for i in texts.indices {
                guard var ref = texts[i].notion, let n = by[ref.page] else { continue }
                ref.newer = n.update
                if n.update == nil { ref.edited = n.edited }
                if let s = n.same { ref.stamp = s }
                guard ref != texts[i].notion else { continue }
                texts[i].notion = ref
                changed = true
            }
        }
        func open(_ frames: inout [BoardFrame]) {
            for i in frames.indices {
                guard var s = frames[i].stash else { continue }
                mark(&s.texts)
                open(&s.frames)
                frames[i].stash = s
            }
        }
        var texts = model.texts(of: page.id)
        mark(&texts)
        var frames = model.notebook.frames ?? []
        open(&frames)
        guard changed else { return }
        // 只是做記號，不算「今天改過這張白板」（修改紀錄），所以直接寫進資料
        if model.notebook.rows.first?.pages.first?.id == page.id { model.notebook.rows[0].pages[0].texts = texts }
        if model.notebook.frames != nil { model.notebook.frames = frames }
        model.save()
        pageViews[page.id]?.syncTexts(texts)
    }

    /// 比對畫面選「換成新的」：字換掉、記號拿掉（一步）
    func takeNotionUpdate(_ boxID: UUID) {
        guard !readOnly, let pageID = model.notebook.rows.first?.pages.first?.id else { return }
        endTextSelection()
        var texts = model.texts(of: pageID)
        guard let i = texts.firstIndex(where: { $0.id == boxID }), var ref = texts[i].notion, let new = ref.newer else { return }
        texts[i].text = new.text
        ref.edited = new.edited
        ref.stamp = NotionText.stamp(new.text)
        ref.tags = new.tags
        ref.images = new.images
        ref.newer = nil
        ref.kept = nil
        texts[i].notion = ref
        setTextsRecorded(texts, pageID: pageID)
        showMessage("checkmark.circle", "換成 Notion 現在的內容了")
    }

    /// 比對畫面選「保留我的」：這一版不再提醒，原文再改才會又出現
    func keepNotionMine(_ boxID: UUID) {
        guard !readOnly, let pageID = model.notebook.rows.first?.pages.first?.id else { return }
        endTextSelection()
        var texts = model.texts(of: pageID)
        guard let i = texts.firstIndex(where: { $0.id == boxID }), var ref = texts[i].notion, let new = ref.newer else { return }
        ref.kept = NotionText.stamp(new.text)
        ref.edited = new.edited
        ref.newer = nil
        texts[i].notion = ref
        setTextsRecorded(texts, pageID: pageID)
    }
}

// MARK: - 檢查更新

/// 查到的結果。update：原文真的改過（nil＝沒有，把時間記下來就好）；same：方塊裡的字已經跟原文一樣了（使用者自己改成一樣的）
struct NotionNews: Sendable {
    var page: String
    var edited: String
    var update: NotionUpdate?
    var same: String?
}

enum NotionChecker {
    /// 一次最多同時抓幾頁內文
    static let lanes = 4

    /// 每一列做一件事，同時最多 lanes 個；照原本的順序回傳
    static func each<T: Sendable, R: Sendable>(_ items: [T], done: @escaping @Sendable (Int) async -> Void = { _ in },
                                               _ work: @escaping @Sendable (T) async throws -> R) async throws -> [R] {
        try await withThrowingTaskGroup(of: (Int, R).self) { group in
            var out = [R?](repeating: nil, count: items.count)
            var next = 0
            var finished = 0
            while next < min(lanes, items.count) {
                let i = next
                group.addTask { (i, try await work(items[i])) }
                next += 1
            }
            while let (i, r) = try await group.next() {
                out[i] = r
                finished += 1
                await done(finished)
                if next < items.count {
                    let k = next
                    group.addTask { (k, try await work(items[k])) }
                    next += 1
                }
            }
            return out.compactMap { $0 }
        }
    }

    /// 白板上的這些想法，原文有沒有真的改過：時間比較新的才抓內文，內容真的不一樣才做記號。回傳現在有幾個等使用者決定
    @MainActor
    static func check(_ rows: [NotionRow], fields: [NotionField], client: NotionClient, host: NotebookView) async throws -> Int {
        let on = host.notionOnBoard()
        let suspects = rows.filter { r in
            guard let ref = on[r.id]?.notion else { return false }
            return r.edited > (ref.newer?.edited ?? ref.edited ?? "")
        }
        guard !suspects.isEmpty else { return waiting(host) }
        let bodies = try await each(suspects) { row -> NotionBody? in
            do { return try await client.body(of: row.id) } catch NotionError.notShared { return nil }
        }
        guard await host.stillOpen() else { return 0 }
        let now = host.notionOnBoard()
        let time = Date()
        var news: [NotionNews] = []
        for (row, body) in zip(suspects, bodies) {
            guard let body, let box = now[row.id], let ref = box.notion else { continue }
            let text = NotionText.compose(title: row.title, body: body.text)
            let stamp = NotionText.stamp(text)
            let edited = NotionParse.settled(row.edited, now: time)               // 才剛改的：下次還要再看一次
            if stamp == ref.stamp || stamp == ref.kept {
                news.append(NotionNews(page: row.id, edited: edited))              // 只改了標籤之類的，或又改回來了：不用提醒
            } else if stamp == NotionText.stamp(box.text) {
                news.append(NotionNews(page: row.id, edited: edited, same: stamp))
            } else {
                news.append(NotionNews(page: row.id, edited: edited,
                                       update: NotionUpdate(edited: edited, text: text, tags: row.tagNames(fields, grouped: ref.group),
                                                            images: body.images == 0 ? nil : body.images)))
            }
        }
        host.markNotion(news)
        return waiting(host)
    }

    @MainActor
    static func waiting(_ host: NotebookView) -> Int { host.notionOnBoard().values.filter { $0.notion?.newer != nil }.count }

    /// 「＋ → 檢查 Notion 更新」：不用打開面板，把這張白板上每個資料庫最近改過的看一遍
    @MainActor
    static func checkAll(client: NotionClient, host: NotebookView) async throws -> Int {
        var oldest: [String: String] = [:]                     // 每個資料庫裡，最舊的那個方塊是什麼時候的
        for b in host.notionOnBoard().values {
            guard let ref = b.notion, let s = ref.source else { continue }
            let t = ref.newer?.edited ?? ref.edited ?? ""
            oldest[s] = min(oldest[s] ?? t, t)
        }
        for (source, since) in oldest.sorted(by: { $0.key < $1.key }) {
            let fields = try await client.fields(of: source)
            let found = NotionRowPile()
            try await client.rows(of: source, fields: fields, since: since) { await found.add($0) }
            _ = try await check(await found.rows, fields: fields, client: client, host: host)
        }
        return waiting(host)
    }
}

/// 一批一批進來的列先收在這裡
actor NotionRowPile {
    private(set) var rows: [NotionRow] = []
    func add(_ more: [NotionRow]) { rows += more }
}
