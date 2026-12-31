import Foundation
import UIKit
import CoreImage

// RemoteTools.swift：Claude 連進來時比較進階的工具（v12.17.1；RemoteAccess.swift 的延伸）
// 使用者回饋：一般 Claude 整排往下移要 30 幾個方塊一個一個改、方塊高度是估的要一直看截圖 →
//   batch：一次加、改、移、刪很多方塊和連線（打開中的只算一步「上一步」）
//   measure：畫面上量到的實際大小（數學式排好之後）
//   images：從 Mac 放一張圖進來；search：所有筆記本找字；open：叫 iPad 打開某本、跳到某頁某塊；ocr：手寫變文字

extension RemoteAPI {

    // MARK: 實際大小

    /// 改完之後量畫面上的實際大小（等數學式排好；沒開著的筆記本量不到，回空的）
    /// 不另外叫數學式排版（排版一次只能排一個，多叫會拖慢畫面上的）；還沒排好的數學式方塊不算量到
    static func measuredAfterChange(_ t: Target, page: NotePage, only ids: Set<UUID>? = nil) async -> [UUID: CGRect] {
        await measureBoxes(t, page: page, ids: ids).rects
    }

    /// 量實際大小（v12.17.64：不用打開）：畫面上量到的優先（by＝screen）；其他的數學式、Markdown 方塊請排版網頁
    /// 排好（跟畫面上同一套，by＝layout）；一般的字用系統字型量（by＝text，跟畫面上的 UITextView 一樣）。
    /// 排版一次排一個，太多個時超過時間的就不算量到
    static func measureBoxes(_ t: Target, page: NotePage, ids: Set<UUID>?, timeout: Double = 25) async
        -> (rects: [UUID: CGRect], by: [UUID: String]) {
        var rects: [UUID: CGRect] = [:]
        var by: [UUID: String] = [:]
        let boxes = (page.texts ?? []).filter { ids?.contains($0.id) ?? true }
        if let view = t.view {
            try? await Task.sleep(nanoseconds: 500_000_000)     // 等畫面排好
            for (id, r) in view.remoteMeasured(page.id) where ids?.contains(id) ?? true {   // 數學式還是原文的不算（mathNotShown）
                rects[id] = r
                by[id] = "screen"
            }
        }
        let wrap = textWrapWidth(page.spec)
        let rest = boxes.filter { rects[$0.id] == nil }
        let math = rest.filter { !$0.text.isEmpty && MathRenderer.needsRender($0) }
        if !math.isEmpty { await renderMath(math, wrap: wrap, timeout: min(timeout, 3 + Double(math.count) * 0.8)) }
        for b in rest {
            if !b.text.isEmpty && MathRenderer.needsRender(b) {
                guard MathRenderer.shared.available(MathRenderer.request(for: b, pageWidth: wrap)) else { continue }
                by[b.id] = "layout"
            } else {
                by[b.id] = "text"
            }
            rects[b.id] = PageRenderer.textFrameRect(b, page: page)
        }
        return (rects, by)
    }

    /// GET /notebooks/{id}/measure?page=&x=&y=&w=&h=（或 visible=1、ids=a,b）：方塊的實際範圍（v12.17.64 起不用打開）
    static func measure(_ key: String, query: [String: String]) async throws -> [String: Any] {
        let t = try target(key)
        let loc = try page(query["page"], in: t)
        let page = t.data.rows[loc.row].pages[loc.index]
        var ids: Set<UUID>? = nil
        if let list = query["ids"], !list.isEmpty {
            ids = Set(list.split(separator: ",").compactMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespaces)) })
        }
        let region = queryRegion(query, view: t.view, pageID: page.id)
        if let region = region {
            let hit = Set((page.texts ?? []).filter { PageRenderer.textFrameRect($0, page: page).intersects(region) }.map { $0.id })
            ids = ids.map { $0.intersection(hit) } ?? hit
        }
        let m = await measureBoxes(t, page: page, ids: ids)
        let boxes = (page.texts ?? []).filter { ids?.contains($0.id) ?? true }.map { b -> [String: Any] in
            var d = boxDict(b, page: page, measured: m.rects[b.id])
            if let w = m.by[b.id] { d["by"] = w }
            return d
        }
        var result: [String: Any] = ["page": loc.row + 1, "pageID": page.id.uuidString, "boxes": boxes,
                                     "note": "x、y、w、h 是外框；by：screen＝畫面上量的、layout＝排版網頁排好的、text＝系統字型量的；measured＝false 是排版逾時，過幾秒再量一次"]
        if let region = region { result["region"] = rectDict(region) }
        return result
    }

    // MARK: 批次

    /// POST /notebooks/{id}/batch：同一頁一次做很多事，打開中的筆記本只算一步「上一步」。順序：
    /// delete（方塊 id）→ deleteImages → update（[{id, …}]；id 是圖片就改圖）→ group／ungroup（圖）→ updateLinks
    /// → move（{ids 或 rect:{x,y,w,h}, dx, dy}；rect＝中心點在範圍裡的方塊和圖片）→ unlink（連線 id）
    /// → add（跟 texts 的 boxes 一樣）→ links（key 或 id）
    static func batch(_ key: String, _ body: [String: Any]) async throws -> [String: Any] {
        var t = try target(key)
        if t.meta.deletedAt != nil { throw RemoteError(400, "這本在最近刪除裡") }
        // 沒給 page：從要改的方塊找它在哪一頁
        var loc: (row: Int, index: Int)
        if body["page"] == nil, let first = firstBoxID(body), let found = try? findBox(t, first) {
            loc = (found.row, found.index)
        } else {
            loc = try page(body["page"], in: t)
        }
        var page = t.data.rows[loc.row].pages[loc.index]
        let board = t.isBoard
        let k = pageScaleFactor(page.spec)
        var texts = page.texts ?? []
        var links = page.links ?? []
        var images = page.images ?? []
        var imagesChanged = false
        var touched = Set<UUID>()
        var summary: [String] = []

        func index(_ s: String) throws -> Int {
            guard let id = UUID(uuidString: s), let i = texts.firstIndex(where: { $0.id == id }) else {
                throw RemoteError(404, "這頁沒有方塊 \(s)")
            }
            return i
        }

        if let list = body["delete"] as? [String], !list.isEmpty {
            for s in list {
                let gone = texts.remove(at: try index(s))
                links.removeAll { $0.from == gone.id || $0.to == gone.id }
            }
            summary.append("刪了 \(list.count) 個方塊")
        }
        if let list = body["deleteImages"] as? [String], !list.isEmpty {
            let ids = Set(list.compactMap { UUID(uuidString: $0) })
            let before = images.count
            images.removeAll { ids.contains($0.id) }
            links.removeAll { ids.contains($0.from) || ids.contains($0.to) }
            imagesChanged = true
            summary.append("刪了 \(before - images.count) 張圖")
        }
        if let list = body["update"] as? [[String: Any]], !list.isEmpty {
            page.texts = texts
            for change in list {
                guard let s = change["id"] as? String else { throw RemoteError(400, "update 每一項要有 id") }
                // v12.17.14：id 是圖片 → 改圖（x、y、width 等比例、locked）
                if let u = UUID(uuidString: s), let j = images.firstIndex(where: { $0.id == u }) {
                    applyImageChanges(&images[j], change)
                    imagesChanged = true
                    continue
                }
                let i = try index(s)
                try applyChanges(&texts[i], change, page: page, board: board)
                touched.insert(texts[i].id)
            }
            summary.append("改了 \(list.count) 個方塊")
        }
        if let move = body["move"] as? [String: Any] {
            let dx = number(move["dx"]) ?? 0
            let dy = number(move["dy"]) ?? 0
            var ids = Set((move["ids"] as? [String] ?? []).compactMap { UUID(uuidString: $0) })
            if let r = move["rect"] as? [String: Any], let x = number(r["x"]), let y = number(r["y"]),
               let w = number(r["w"]), let h = number(r["h"]) {
                let rect = CGRect(x: x, y: y, width: w, height: h)
                page.texts = texts
                for b in texts {
                    let f = PageRenderer.textFrameRect(b, page: page)
                    if rect.contains(CGPoint(x: f.midX, y: f.midY)) { ids.insert(b.id) }
                }
                for img in images where rect.contains(CGPoint(x: img.x + img.width / 2, y: img.y + img.height / 2)) {
                    ids.insert(img.id)
                }
            }
            var moved = 0
            for i in texts.indices where ids.contains(texts[i].id) && !texts[i].isLocked {
                texts[i].x += dx
                texts[i].y += dy
                touched.insert(texts[i].id)
                moved += 1
            }
            for i in images.indices where ids.contains(images[i].id) && !images[i].isLocked {
                images[i].x += dx
                images[i].y += dy
                imagesChanged = true
                moved += 1
            }
            summary.append("移了 \(moved) 個")
        }
        // v12.17.14：圖片成一組／拆開（跟吸附接起來的一組一樣：拖一張整組一起動）
        if let g = body["group"] as? [Any], !g.isEmpty {
            let sets: [[String]] = (g as? [[String]]) ?? [(g as? [String]) ?? []]
            for set in sets {
                let ids = Set(set.compactMap { UUID(uuidString: $0) })
                guard ids.count >= 2 else { throw RemoteError(400, "group 一組至少兩張圖") }
                let gid = UUID()
                var n = 0
                for j in images.indices where ids.contains(images[j].id) { images[j].groupID = gid; n += 1 }
                guard n == ids.count else { throw RemoteError(404, "group 裡有不在這頁的圖") }
                summary.append("\(n) 張圖成一組")
            }
            imagesChanged = true
        }
        if let list = body["ungroup"] as? [String], !list.isEmpty {
            let ids = Set(list.compactMap { UUID(uuidString: $0) })
            for j in images.indices where ids.contains(images[j].id) { images[j].groupID = nil }
            // 只剩一張的組也拆掉
            var count: [UUID: Int] = [:]
            for img in images { if let g = img.groupID { count[g, default: 0] += 1 } }
            for j in images.indices { if let g = images[j].groupID, count[g] == 1 { images[j].groupID = nil } }
            imagesChanged = true
            summary.append("拆開 \(ids.count) 張圖")
        }
        if let list = body["updateLinks"] as? [[String: Any]], !list.isEmpty {
            for d in list {
                guard let s = d["id"] as? String, let u = UUID(uuidString: s),
                      let j = links.firstIndex(where: { $0.id == u }) else { throw RemoteError(404, "這頁沒有連線 \(d["id"] ?? "")") }
                applyLinkChanges(&links[j], d)
            }
            summary.append("改了 \(list.count) 條線")
        }
        if let list = body["unlink"] as? [String], !list.isEmpty {
            let ids = Set(list.compactMap { UUID(uuidString: $0) })
            links.removeAll { ids.contains($0.id) }
            summary.append("拿掉 \(list.count) 條線")
        }
        var keys: [String: UUID] = [:]
        var created: [(String?, UUID)] = []
        if let list = body["add"] as? [[String: Any]], !list.isEmpty {
            page.texts = texts
            var cursor = autoStart(page, view: t.view, board: board)
            if let x = number(body["x"]) { cursor.x = x }
            if let y = number(body["y"]) { cursor.y = y }
            let gap = number(body["gap"]) ?? 20 * k
            for d in list {
                let box = try makeBox(d, page: page, notebookID: t.meta.id, board: board, at: cursor)
                texts.append(box)
                page.texts = texts
                if let key = d["key"] as? String { keys[key] = box.id }
                created.append((d["key"] as? String, box.id))
                touched.insert(box.id)
                if d["x"] == nil && d["y"] == nil { cursor.y = PageRenderer.textFrameRect(box, page: page).maxY + gap }
            }
            summary.append("加了 \(list.count) 個方塊")
        }
        if let list = body["links"] as? [[String: Any]], !list.isEmpty {
            page.texts = texts
            links += try makeLinks(list, keys: keys, page: page)
            summary.append("加了 \(list.count) 條線")
        }
        guard !summary.isEmpty else { throw RemoteError(400, "batch 裡沒有要做的事（delete、deleteImages、update、move、group、ungroup、updateLinks、unlink、add、links）") }

        page.texts = texts
        var focus = CGRect.null
        for b in texts where touched.contains(b.id) { focus = focus.union(PageRenderer.textFrameRect(b, page: page)) }
        let grown = commit(&t, row: loc.row, index: loc.index, texts: texts, links: links, images: imagesChanged ? images : nil,
                           focus: focus.isNull ? nil : focus, message: summary.joined(separator: "、"))
        let saved = t.data.rows[loc.row].pages[loc.index]
        let sizes = await measuredAfterChange(t, page: saved, only: touched)
        let keyOf = Dictionary(created.compactMap { k, id in k.map { (id, $0) } }, uniquingKeysWith: { a, _ in a })
        let boxes: [[String: Any]] = (saved.texts ?? []).filter { touched.contains($0.id) }.map { b in
            var d = boxDict(b, page: saved, measured: sizes[b.id])
            if let key = keyOf[b.id] { d["key"] = key }
            return d
        }
        let bottom = (saved.texts ?? []).map { PageRenderer.textFrameRect($0, page: saved).maxY }.max() ?? 0
        return ["page": loc.row + 1, "pageID": saved.id.uuidString, "done": summary, "boxes": boxes, "framesGrown": grown,
                "overflow": bottom > saved.spec.height]
    }

    /// batch 沒給 page 時，用第一個提到的方塊找頁
    private static func firstBoxID(_ body: [String: Any]) -> String? {
        if let d = body["delete"] as? [String], let f = d.first { return f }
        if let u = body["update"] as? [[String: Any]], let f = u.first?["id"] as? String { return f }
        if let m = body["move"] as? [String: Any], let ids = m["ids"] as? [String], let f = ids.first { return f }
        return nil
    }

    // MARK: 圖片

    /// POST /notebooks/{id}/images：{page, data（base64 的 PNG／JPEG）, x, y, width, height, above}
    static func addImage(_ key: String, _ body: [String: Any]) async throws -> [String: Any] {
        guard var b64 = body["data"] as? String else { throw RemoteError(400, "要有 data（base64 的圖）") }
        if let comma = b64.firstIndex(of: ","), b64.hasPrefix("data:") { b64 = String(b64[b64.index(after: comma)...]) }
        // 解開、縮小（存檔空間有限，最長 2400 像素）在背景做，不卡住正在寫的畫面（v12.17.69）；做完才拿筆記本現在的內容
        let text = b64
        guard let image = await Task.detached(priority: .userInitiated, operation: { () -> UIImage? in
            Data(base64Encoded: text, options: .ignoreUnknownCharacters).flatMap { ImageDisplay.importable($0, maxSide: 2400) }
        }).value else { throw RemoteError(400, "看不懂這張圖（要 PNG 或 JPEG）") }
        var t = try target(key)
        let loc = try page(body["page"], in: t)
        let page = t.data.rows[loc.row].pages[loc.index]
        let k = pageScaleFactor(page.spec)
        let start = autoStart(page, view: t.view, board: t.isBoard)
        let x = number(body["x"]) ?? start.x
        let y = number(body["y"]) ?? start.y
        let aspect = image.size.height / max(image.size.width, 1)
        var width = number(body["width"]) ?? min(image.size.width, 360 * k, page.spec.width - x - 20 * k)
        var height = number(body["height"]) ?? width * aspect
        if body["width"] == nil, let h = number(body["height"]) { width = h / max(aspect, 0.0001); height = h }
        guard let file = Store.saveImage(image, pageID: page.id) else { throw RemoteError(500, "圖存不進去（空間不夠？）") }
        var box = ImageBox(file: file)
        box.tie = .now()
        box.x = x
        box.y = y
        box.width = max(width, 8)
        box.height = max(height, 8)
        if body["above"] as? Bool == true { box.above = true }
        let images = (page.images ?? []) + [box]
        commit(&t, row: loc.row, index: loc.index, texts: page.texts ?? [], links: page.links ?? [], images: images,
               focus: CGRect(x: box.x, y: box.y, width: box.width, height: box.height), message: "放了 1 張圖")
        return ["page": loc.row + 1, "id": box.id.uuidString,
                "x": round1(box.x), "y": round1(box.y), "w": round1(box.width), "h": round1(box.height)]
    }

    /// POST /notebooks/{id}/html（v12.17.66）：{page, html, x, y, width, dark, replace（卡片 id：換掉那張的內容，位置、寬度不變）}
    static func addHTML(_ key: String, _ body: [String: Any]) async throws -> [String: Any] {
        guard let raw = body["html"] as? String, raw.contains("<") else { throw RemoteError(400, "要有 html（原始碼）") }
        guard raw.utf8.count < 4_000_000 else { throw RemoteError(400, "HTML 太大（最多 4 MB）") }
        let source = HTMLCard.source(from: raw) ?? raw
        let first = try target(key)
        let firstLoc = try page(body["page"], in: first)
        let firstPage = first.data.rows[firstLoc.row].pages[firstLoc.index]
        let old = try (body["replace"] as? String).map { s -> ImageBox in
            guard let id = UUID(uuidString: s), let b = firstPage.images?.first(where: { $0.id == id }), HTMLCard.parse(b.url) != nil else {
                throw RemoteError(404, "這一頁沒有這張 HTML 卡片：\(s)")
            }
            return b
        }
        let dark = body["dark"] as? Bool ?? HTMLCard.parse(old?.url)?.dark ?? firstPage.isDarkBackground
        guard let id = HTMLCard.save(source) else { throw RemoteError(500, "存不進去（空間不夠？）") }
        HTMLSweep.keep(id)
        guard let shot = await HTMLCardRenderer.shared.snapshot(source, dark: dark) else {
            throw RemoteError(500, "這段 HTML 排不出來（程式卡住，或 App 不在前景）")
        }
        // 下面的名片（v12.17.81）：title 自己取名、color 顏色
        let named = (body["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let caption = named.map { $0.isEmpty ? nil : String($0.prefix(80)) } ?? old?.caption
        var strip = old?.strip ?? HTMLCard.defaultStrip
        if let c = body["color"] as? String {
            guard let i = HTMLCard.tints.firstIndex(where: { $0.name == c || $0.name + "色" == c }) else {
                throw RemoteError(400, "color 要是：" + HTMLCard.tints.map(\.name).joined(separator: "、"))
            }
            strip = i
        }
        let image = HTMLCard.dress(shot, title: caption ?? HTMLCard.title(source), strip: strip)
        // 排版等了幾秒：這段時間使用者可能改過東西，重新拿一次再放
        var t = try target(key)
        let loc = try page(firstPage.id.uuidString, in: t)
        let page = t.data.rows[loc.row].pages[loc.index]
        guard let file = Store.saveImage(image, pageID: page.id) else { throw RemoteError(500, "圖存不進去（空間不夠？）") }
        let aspect = image.size.height / max(image.size.width, 1)
        var images = page.images ?? []
        var box = ImageBox(file: file)
        box.tie = .now()
        if let old = old {
            guard let i = images.firstIndex(where: { $0.id == old.id }) else { throw RemoteError(404, "那張卡片剛剛被刪掉了") }
            box = images[i]
            box.caption = caption
            box.strip = strip
            box.file = file
            if let w = number(body["width"]) { box.width = max(w, 40) }
            if let x = number(body["x"]) { box.x = x }
            if let y = number(body["y"]) { box.y = y }
            box.height = box.width * aspect
            box.url = HTMLCard.link(id, dark: dark)
            images[i] = box
        } else {
            let start = autoStart(page, view: t.view, board: t.isBoard)
            box.caption = caption
            box.strip = strip
            let size = HTMLCard.cardSize(image, page: page.spec, seen: nil)
            box.width = max(number(body["width"]) ?? size.width, 40)
            box.height = box.width * aspect
            box.x = number(body["x"]) ?? min(start.x, max(page.spec.width - box.width - 10, 0))
            box.y = number(body["y"]) ?? start.y
            box.url = HTMLCard.link(id, dark: dark)
            images.append(box)
        }
        commit(&t, row: loc.row, index: loc.index, texts: page.texts ?? [], links: page.links ?? [], images: images,
               focus: CGRect(x: box.x, y: box.y, width: box.width, height: box.height),
               message: old == nil ? "放了 1 張 HTML 卡片" : "換了 1 張 HTML 卡片")
        return ["page": loc.row + 1, "id": box.id.uuidString, "html": id, "title": caption ?? HTMLCard.title(source), "color": HTMLCard.tint(strip).name,
                "x": round1(box.x), "y": round1(box.y), "w": round1(box.width), "h": round1(box.height)]
    }

    // MARK: 搜尋

    /// GET /search?q=&limit=：所有筆記本的文字方塊、大綱、名稱裡找字
    /// 沒打開的本在背景讀（v12.17.69）：以前在主執行緒把每一本都讀一次，Claude 搜尋的時候正在寫字會卡住
    static func search(_ query: [String: String]) async throws -> [String: Any] {
        guard let q = query["q"]?.trimmingCharacters(in: .whitespaces), !q.isEmpty else { throw RemoteError(400, "要有 q") }
        let limit = min(max(Int(query["limit"] ?? "") ?? 60, 1), 300)
        var hits: [[String: Any]] = []
        var more = false
        func snippet(_ text: String) -> String {
            guard let r = text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else { return String(text.prefix(80)) }
            let start = text.index(r.lowerBound, offsetBy: -30, limitedBy: text.startIndex) ?? text.startIndex
            let end = text.index(r.upperBound, offsetBy: 50, limitedBy: text.endIndex) ?? text.endIndex
            return (start > text.startIndex ? "…" : "") + text[start ..< end].replacingOccurrences(of: "\n", with: " ")
                + (end < text.endIndex ? "…" : "")
        }
        outer: for meta in Store.libraryCache.notebooks where meta.deletedAt == nil && meta.draftOf == nil {
            let base: [String: Any] = ["notebook": meta.title, "notebookID": meta.id.uuidString]
            if meta.title.localizedCaseInsensitiveContains(q) {
                hits.append(base.merging(["kind": "名稱"]) { a, _ in a })
            }
            let data: NotebookData
            if let open = openView(meta.id)?.model.notebook {
                data = open
            } else {
                let id = meta.id
                data = await Task.detached(priority: .userInitiated) { NotebookDataBox(data: Store.peekNotebook(id)) }.value.data
            }
            var pageNumber: [UUID: Int] = [:]
            for (r, row) in data.rows.enumerated() {
                for p in row.pages {
                    pageNumber[p.id] = r + 1
                    for b in p.texts ?? [] where b.text.localizedCaseInsensitiveContains(q) {
                        if hits.count >= limit { more = true; break outer }
                        hits.append(base.merging(["kind": "方塊", "page": r + 1, "pageID": p.id.uuidString,
                                                  "box": b.id.uuidString, "x": round1(b.x), "y": round1(b.y),
                                                  "text": snippet(b.text)]) { a, _ in a })
                    }
                    for b in p.images ?? [] {                    // 收起來的（v12.19.0）：位置寫小標籤的
                        guard let words = b.pack?.words, words.localizedCaseInsensitiveContains(q) else { continue }
                        if hits.count >= limit { more = true; break outer }
                        hits.append(base.merging(["kind": "收起來的「\(b.caption ?? "")」", "page": r + 1, "pageID": p.id.uuidString,
                                                  "x": round1(b.x), "y": round1(b.y), "text": snippet(words)]) { a, _ in a })
                    }
                }
            }
            for o in data.outline ?? [] where o.title.localizedCaseInsensitiveContains(q) {
                if hits.count >= limit { more = true; break outer }
                hits.append(base.merging(["kind": "大綱", "page": pageNumber[o.pageID] ?? 0, "text": o.title]) { a, _ in a })
            }
        }
        return ["query": q, "hits": hits, "more": more,
                "note": "只找得到打字的文字方塊、大綱、名稱；手寫和課本 PDF 裡的字找不到（手寫可以用 ocr）"]
    }

    // MARK: 打開、跳頁

    /// POST /open：{notebook, page, rect:{x,y,w,h}}：iPad 打開那一本（開成分頁），跳到那一頁、把那一塊捲進畫面
    static func openNotebook(_ body: [String: Any]) throws -> [String: Any] {
        guard let library = library else { throw RemoteError(500, "首頁還沒準備好") }
        guard let key = body["notebook"] as? String else { throw RemoteError(400, "要有 notebook") }
        let t = try target(key)
        var rect: CGRect?
        if let r = body["rect"] as? [String: Any], let x = number(r["x"]), let y = number(r["y"]),
           let w = number(r["w"]), let h = number(r["h"]) {
            rect = CGRect(x: x, y: y, width: w, height: h)
        }
        var pageID: UUID?
        var pageNo: Int?
        if body["page"] != nil || (t.isBoard && rect != nil) {
            // 沒開著的時候 page("current") 不能用：先當第一頁
            let value: Any? = (body["page"] as? String) == "current" && t.view == nil ? (1 as Any?) : body["page"]
            let loc = try page(value ?? 1, in: t)
            pageID = t.data.rows[loc.row].pages[loc.index].id
            pageNo = loc.row + 1
        }
        let id = t.meta.id
        let front = frontView()?.model.meta.id == id
        if !front {
            library.openNotebook = library.notebook(id) ?? t.meta
        }
        if let pid = pageID {
            if front, let view = openView(id) {
                view.remoteShow(pageID: pid, rect: rect)
            } else {
                whenReady(id) { $0.remoteShow(pageID: pid, rect: rect) }     // 剛打開：等畫面排好、回到上次位置之後再跳
            }
        }
        RemoteAccess.shared.note("打開「\(t.meta.title)」" + (pageNo.map { " 第 \($0) 頁" } ?? ""))
        var result: [String: Any] = ["opened": t.meta.title, "id": id.uuidString]
        if let n = pageNo { result["page"] = n }
        if !front { result["note"] = "剛打開，過幾秒再讀 current（大白板要久一點）" }
        return result
    }

    // MARK: 手寫辨識

    /// GET /notebooks/{id}/ocr?page=&x&y&w&h：把那一塊（含手寫）畫成圖，用系統的文字辨識變成文字（中文、英文）
    static func ocr(_ key: String, query: [String: String]) async throws -> [String: Any] {
        let t = try target(key)
        t.view?.remoteFlush()
        let loc = try page(query["page"], in: t)
        let page = t.data.rows[loc.row].pages[loc.index]
        let region = try imageRegion(page, query: query, view: t.view, board: t.isBoard)
        let pixelWidth = min(max(region.width * 1.6, 800), 1200)  // 手寫認得出來就好；大白板畫太大很慢（模擬器裡 1600 要 20 幾秒）
        let image = try renderRegion(page, region: region, pixelWidth: pixelWidth)
        guard var cg = image.cgImage else { throw RemoteError(500, "畫不出來") }
        if page.isDarkBackground, let inverted = invert(cg) { cg = inverted }   // 深色紙白字 → 白底黑字比較好認
        let text = await TextRecognizer.recognize(cg)
        return ["page": loc.row + 1, "region": rectDict(region), "text": text,
                "note": "系統的文字辨識：中英文手寫還可以，數學式、符號常常認錯，要對照 image 看"]
    }

    static func invert(_ cg: CGImage) -> CGImage? {
        let input = CIImage(cgImage: cg)
        guard let filter = CIFilter(name: "CIColorInvert") else { return nil }
        filter.setValue(input, forKey: kCIInputImageKey)
        guard let out = filter.outputImage else { return nil }
        return CIContext().createCGImage(out, from: input.extent)
    }
}
