import PencilKit
import SwiftUI
import UIKit

// NotionScenes.swift：從 Notion 匯入的自動測試場景（平常使用時什麼都不會做；資料全是編的，見 NotionFake.swift）
//   notionimport    25 個想法照主題分群、連線、不重疊、不蓋到原本的東西、一次上一步、重做、重新讀檔
//   notionlight     白紙、照類型分（好幾個標籤的只放第一個）
//   notionagain     再匯入：新的先勾好、放過的標出來、排好的不動、收合在區塊裡的也認得
//   notionupdate    原文有更新：標記、換成新的、保留我的；最後停在新舊比對
//   notionmark      方塊上的記號和「檢查更新」的膠囊
//   notionpanel     選想法的面板（在白板上、原文有更新、之前放過、新的都有）
//   notionwork      抓全文的進度
//   notionerror     抓不到、取消、沒網路、太頻繁、金鑰不對
//   notionsetup     還沒連上：步驟；notionsettings：設定裡的樣子（連上了）
//   notiondark      深色外觀的新舊比對（notionwork 也是深色）
//   notionmany      一次放 150 個：要多久、記憶體、放好後縮放和捲動順不順

@MainActor
enum NotionScenes {
    static func run(_ scene: String, _ view: NotebookView) async {
        NotionPicker.last = nil
        let fake = NotionFake(NotionFake.ideas, batch: 10)
        NotionLink.fake = scene == "notionsetup" ? nil : fake.transport
        let list = CheckList(scene)
        switch scene {
        case "notionimport": await first(view, fake, list)
        case "notionlight": await light(view, fake, list)
        case "notionagain": await again(view, fake, list)
        case "notionupdate": await update(view, fake, list)
        case "notionmark": await mark(view, fake, list)
        case "notionpanel": await panel(view, fake, list)
        case "notionwork": await work(view, fake, list)
        case "notionerror": await trouble(view, fake, list)
        case "notionsetup": await setup(view, list)
        case "notionsettings": await settings(list)
        case "notionmany": await many(view, list)
        case "notiondark":
            dark()
            if await changed(view, fake, list) {
                await check(view)
                view.model.notionStatus = nil
                view.model.notionCompare = NotionCompareRequest(boxes: view.notionWaiting().boxes)
                await pause(6)
            }
        default: list.check(false, "沒有這個場景")
        }
        finish(list)
    }

    /// 結果印出來，畫面上只放最下面一小條（截圖看得到整個畫面）
    static func finish(_ list: CheckList) {
        print(list.text)
        print("[場景結果]")                                  // sim.yml 等到這一行才截圖
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard let window = scene?.keyWindow else { return }
        let label = UILabel()
        label.text = list.summary
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .white
        label.textAlignment = .center
        label.backgroundColor = list.passed ? UIColor(red: 0.1, green: 0.5, blue: 0.25, alpha: 0.95) : UIColor.systemRed
        label.layer.cornerRadius = 10
        label.clipsToBounds = true
        let w = label.sizeThatFits(CGSize(width: 900, height: 40)).width + 24
        label.frame = CGRect(x: (window.bounds.width - w) / 2, y: window.bounds.height - 24, width: w, height: 20)
        window.addSubview(label)
    }

    // MARK: 共用的

    /// 換成深色外觀
    private static func dark() {
        for case let s as UIWindowScene in UIApplication.shared.connectedScenes { s.windows.forEach { $0.overrideUserInterfaceStyle = .dark } }
    }

    private static func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    /// 白板現在的樣子（比較動過沒有）
    private struct State: Equatable {
        var texts: [TextBox]
        var links: [BoxLink]
        var images: [ImageBox]
        var frames: [BoardFrame]
        var placed: [String]
        var strokes: Int
    }

    private static func state(_ view: NotebookView) -> State {
        let id = view.boardPV?.page.id ?? UUID()
        return State(texts: view.model.texts(of: id), links: view.model.links(of: id), images: view.model.images(of: id),
                     frames: view.model.notebook.frames ?? [], placed: view.model.notebook.notion?.placed ?? [],
                     strokes: view.boardPV?.canvas.drawing.strokes.count ?? -1)
    }

    private static func box(_ key: String, _ view: NotebookView) -> TextBox? {
        guard let id = view.boardPV?.page.id else { return nil }
        return view.model.texts(of: id).first { $0.notion?.page == NotionFake.page(key) }
    }

    /// 打開面板、等清單讀完
    private static func open(_ view: NotebookView, _ list: CheckList) async -> NotionPicker? {
        view.openNotionPicker()
        // 第一次：先選資料庫（之後會直接打開上次那個）
        _ = await NotionSelfTest.wait(40) { NotionPicker.current.map { $0.idle && ($0.source != nil || !$0.sources.isEmpty) } ?? false }
        if let p = NotionPicker.current, p.source == nil, let s = p.sources.first(where: { $0.id == NotionFake.source }) {
            await pause(0.4)
            p.choose(s)
        }
        let ok = await NotionSelfTest.wait(40) { NotionPicker.current.map { $0.idle && $0.source != nil && !$0.rows.isEmpty } ?? false }
        await pause(0.6)
        list.check(ok, "面板打開，清單讀得到")
        return ok ? NotionPicker.current : nil
    }

    /// 放上白板、等面板關掉。回傳跟使用者說的那句話
    private static func place(_ p: NotionPicker, _ view: NotebookView) async -> String? {
        p.place()
        return await placed(p, view)
    }

    private static func placed(_ p: NotionPicker, _ view: NotebookView, most: Double = 100) async -> String? {
        _ = await NotionSelfTest.wait(most) { p.finished != nil || (p.work == nil && (p.problem != nil || p.asking)) }
        guard let said = p.finished else { return nil }
        _ = await NotionSelfTest.wait(6) { view.model.notionPick == nil }
        await pause(0.9)
        return said
    }

    /// 勾這幾個放上去（後面的場景要用的底）
    private static func put(_ keys: [String], _ view: NotebookView, _ list: CheckList) async -> Bool {
        guard let p = await open(view, list) else { return false }
        for k in keys { p.toggle(NotionFake.page(k)) }
        let said = await place(p, view)
        list.check(said != nil && keys.allSatisfy { box($0, view) != nil }, "先放 \(keys.count) 個：" + (said ?? p.problem ?? "沒有放上去"))
        return said != nil
    }

    /// 白板上原本就有的東西：一個方塊、一張圖、幾筆手寫，都在畫面中間
    private static func seed(_ view: NotebookView, dark: Bool = true) {
        guard let pv = view.boardPV, let see = view.boardVisibleRect() else { return }
        let ink: [Double] = dark ? [1, 1, 1, 1] : [0.1, 0.1, 0.1, 1]
        var t = TextBox()
        t.text = "原本就在白板上的方塊：這週想把量子和電磁的衰減波放在一起看"
        t.fontSize = 17
        t.fixedWidth = 230
        t.width = 230
        t.x = see.midX - 200
        t.y = see.midY - 60
        t.rgba = ink
        view.setTextsRecorded([t], pageID: pv.page.id)
        let pen = PKInk(.pen, color: dark ? UIColor.white : UIColor.black)
        var strokes: [PKStroke] = []
        for row in 0 ..< 3 {
            var points: [PKStrokePoint] = []
            for k in 0 ..< 24 {
                let t = CGFloat(k)
                let wave: CGFloat = sin(t * 0.9) * 9
                let x: CGFloat = see.midX + 60 + t * 7
                let y: CGFloat = see.midY - 40 + CGFloat(row) * 34 + wave
                points.append(PKStrokePoint(location: CGPoint(x: x, y: y), timeOffset: Double(k) * 0.02, size: CGSize(width: 2.4, height: 2.4),
                                            opacity: 1, force: 1, azimuth: 0, altitude: CGFloat.pi / 2))
            }
            strokes.append(PKStroke(ink: pen, path: PKStrokePath(controlPoints: points, creationDate: Date())))
        }
        pv.setDrawingRecorded(PKDrawing(strokes: strokes))
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 360, height: 220)).image { c in
            UIColor(red: 0.96, green: 0.94, blue: 0.86, alpha: 1).setFill()
            c.fill(CGRect(x: 0, y: 0, width: 360, height: 220))
            UIColor(red: 0.2, green: 0.4, blue: 0.75, alpha: 1).setStroke()
            let wave = UIBezierPath()
            for k in 0 ... 80 {
                let x: CGFloat = 20 + CGFloat(k) * 4
                let fade: CGFloat = exp(-x / 160) * 70
                let p = CGPoint(x: x, y: 110 - sin(x / 18) * fade)
                if k == 0 { wave.move(to: p) } else { wave.addLine(to: p) }
            }
            wave.lineWidth = 5
            wave.stroke()
        }
        if let file = Store.saveImage(picture, pageID: pv.page.id) {
            var b = ImageBox(file: file)
            b.x = see.midX - 60
            b.y = see.midY + 70
            b.width = 180
            b.height = 110
            view.setImagesRecorded([b], pageID: pv.page.id)
            pv.syncImages([b])
        }
    }

    /// 縮放到整批都看得到（截圖用）
    private static func showAll(_ view: NotebookView) {
        guard let pv = view.boardPV else { return }
        var r = CGRect.null
        for f in view.model.notebook.frames ?? [] { r = r.union(f.rect.insetBy(dx: 0, dy: -60)) }
        for t in view.model.texts(of: pv.page.id) { r = r.union(PageRenderer.textFrameRect(t, page: pv.page)) }
        guard !r.isNull else { return }
        let s = min(view.bounds.width * 0.92 / r.width, view.bounds.height * 0.76 / r.height)
        view.boardShow(center: CGPoint(x: r.midX, y: r.midY), zoom: s / max(view.baseScale, 0.0001))
    }

    /// 方塊有沒有互相壓到、跑出區塊、蓋到原本的東西；畫面上量的和排版時算的一不一樣
    private static func tidy(_ view: NotebookView, _ list: CheckList, new: [TextBox], frames: [BoardFrame], old: [CGRect]) async {
        guard let pv = view.boardPV else { return }
        let id = pv.page.id
        let ids = new.map(\.id)
        let ready = await NotionSelfTest.wait(60) { let m = view.remoteMeasured(id); return ids.allSatisfy { m[$0] != nil } }
        let seen = view.remoteMeasured(id)
        list.check(ready, "方塊都排好了（\(ids.filter { seen[$0] != nil }.count)／\(ids.count)）")
        var worst: CGFloat = 0
        for b in new {
            guard let r = seen[b.id] else { continue }
            let w = PageRenderer.textFrameRect(b, page: pv.page)
            worst = max(worst, abs(w.height - r.height), abs(w.width - r.width), abs(w.minX - r.minX), abs(w.minY - r.minY))
        }
        list.check(worst < 2, String(format: "畫面上的大小、位置跟排版時算的一樣（最多差 %.1f）", worst))
        let rects = new.compactMap { seen[$0.id] }
        var hits = 0
        for i in rects.indices { for j in rects.indices where j > i && rects[i].insetBy(dx: 1, dy: 1).intersects(rects[j].insetBy(dx: 1, dy: 1)) { hits += 1 } }
        list.check(hits == 0, "方塊沒有互相壓到（\(hits)）")
        guard !frames.isEmpty else { return }
        let outside = rects.filter { r in !frames.contains { $0.rect.insetBy(dx: -1, dy: -1).contains(r) } }.count
        // 區塊的標題在畫面上固定 34 點高
        let s = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
        func whole(_ f: BoardFrame) -> CGRect { CGRect(x: f.x, y: f.y - 34 / s, width: f.width, height: f.height + 34 / s) }
        var crossed = 0
        for i in frames.indices { for j in frames.indices where j > i && whole(frames[i]).intersects(whole(frames[j])) { crossed += 1 } }
        list.check(outside == 0 && crossed == 0, "方塊都在區塊裡（外面 \(outside) 個）、區塊和標題沒有疊到（\(crossed)）")
        let covered = old.filter { o in frames.contains { whole($0).intersects(o) } }.count
        list.check(covered == 0, "沒有蓋到原本的 \(old.count) 樣東西（\(covered)）")
        if let v = view.boardVisibleRect() {
            let all = frames.reduce(CGRect.null) { $0.union(whole($1)) }
            list.check(v.insetBy(dx: -2, dy: -2).contains(all), String(format: "放好後看得到整批（縮放 %.0f%%）", view.boardPercent * 100))
        }
    }

    /// 關聯的線從方塊底下經過：畫出來的部分沒有一段壓在方塊上，兩端還是接著方塊
    private static func crossing(_ view: NotebookView, _ list: CheckList, links: [BoxLink]) {
        guard let pv = view.boardPV else { return }
        let s = max(pv.bounds.width / max(pv.page.spec.width, 1), 0.0001)
        let rects = view.remoteMeasured(pv.page.id)
        var over = 0, points = 0, loose = 0, none = 0
        for l in links {
            guard let path = pv.shownLinkPath(l.id) else { none += 1; continue }
            var spots: [CGPoint] = []
            path.flattened(threshold: 0.5).applyWithBlock { e in
                let p = e.pointee.points[0]
                if e.pointee.type == .addLineToPoint, let last = spots.last {
                    for k in 1 ... 8 { spots.append(CGPoint(x: last.x + (p.x - last.x) * CGFloat(k) / 8, y: last.y + (p.y - last.y) * CGFloat(k) / 8)) }
                } else if e.pointee.type == .moveToPoint {
                    spots.append(p)
                }
            }
            let mine = spots.map { CGPoint(x: $0.x / s, y: $0.y / s) }
            points += mine.count
            over += mine.filter { p in rects.values.contains { $0.insetBy(dx: 4, dy: 4).contains(p) } }.count
            for id in [l.from, l.to] {
                guard let r = rects[id]?.insetBy(dx: -4, dy: -4) else { continue }
                if !mine.contains(where: { r.contains($0) }) { loose += 1 }
            }
        }
        list.check(over == 0 && loose == 0 && none == 0 && points > 100, "關聯的線從方塊底下經過（\(links.count) 條，壓到字的 \(over)、沒接到方塊的 \(loose)、沒畫出來的 \(none)）")
    }

    /// 原本的方塊、圖、手寫在哪裡
    private static func things(_ view: NotebookView) -> [CGRect] {
        guard let pv = view.boardPV else { return [] }
        var out = view.model.texts(of: pv.page.id).map { PageRenderer.textFrameRect($0, page: pv.page) }
        out += view.model.images(of: pv.page.id).map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
        out += pv.canvas.drawing.strokes.map(\.renderBounds)
        return out
    }

    // MARK: 第一次匯入

    private static func first(_ view: NotebookView, _ fake: NotionFake, _ list: CheckList) async {
        fake.relationCap = 1                                 // 關聯多的那一列要另外再拿
        seed(view)
        await pause(1)
        let before = state(view), old = things(view)
        guard let p = await open(view, list) else { return }
        list.check(p.rows.count == 25 && fake.count("/query") == 3, "分三批讀到 \(p.rows.count) 個")
        list.check(p.picked.isEmpty && p.group == .field(NotionFake.topicField) && p.peek == 3 && p.links, "第一次打開：不自動勾、照主題分、顯示 3 行、畫線")
        p.search = "位能"
        let found = p.shown.count
        p.search = ""
        p.filters = [NotionFake.topicField: ["電磁學", ""]]
        let some = p.shown.count
        p.clearFilters()
        list.check(found == 2 && some == 8 && p.shown.count == 25, "搜尋「位能」\(found) 個、電磁學＋沒填的 \(some) 個、清掉後 \(p.shown.count) 個")
        p.toggleAll()
        let t0 = Date()
        let said = await place(p, view)
        list.check(said != nil, String(format: "放上去（%.0f 秒）：", Date().timeIntervalSince(t0)) + (said ?? p.problem ?? "沒有回應"))
        guard said != nil, view.boardPV != nil else { return }
        let after = state(view)
        let new = after.texts.filter { $0.notion != nil }
        list.check(new.count == 25 && Set(new.compactMap { $0.notion?.page }).count == 25, "一個想法一個方塊（\(new.count)）")
        list.check(after.frames.map(\.name) == ["量子力學", "電磁學", "熱統計", "數學方法", "未分類"] && after.frames.map(\.color) == [0, 4, 1, 2, 5],
                   "區塊：" + after.frames.map(\.name).joined(separator: "、"))
        var wrong = 0
        for i in NotionFake.ideas {
            guard let b = box(i.key, view), let f = after.frames.first(where: { $0.name == i.topic ?? "未分類" }) else { wrong += 1; continue }
            if !f.rect.contains(CGPoint(x: b.x + 10, y: b.y + 10)) { wrong += 1 }
        }
        list.check(wrong == 0, "每個想法都在自己主題的區塊（錯 \(wrong)）")
        list.check(after.links.count == 9 && after.links.filter { $0.arrow == 1 }.count == 2, "關聯變成 \(after.links.count) 條線，互相指的 \(after.links.filter { $0.arrow == 1 }.count) 條沒有箭頭")
        list.check(new.allSatisfy { $0.peek == 3 && $0.fixedWidth == new[0].fixedWidth && $0.markdown == true }, "都顯示標題＋3 行、一樣寬")
        let q1 = box("q1", view), q6 = box("q6", view), q4 = box("q4", view)
        list.check(q1?.notion?.tags == ["問題", "推導"] && q6?.notion?.images == 2 && q4?.notion?.tags == ["推導", "重要", "講過了"] && q1?.text.contains("推導") == false,
                   "其他標籤寫在小字：\(q6?.notion?.note ?? "")")
        list.check(box("n1", view)?.text.contains("老師說**對稱破缺**解釋不了這種相變") == true, "寫在資料庫文字欄位的也帶過來")
        list.check(q1?.notion?.url == "https://www.notion.so/" + NotionFake.page("q1") && q1?.url == nil, "有原文連結")
        list.check(fake.count("/markdown") == 25 && fake.count("/properties/") == 2 && fake.most <= 4, "只抓勾的 \(fake.count("/markdown")) 篇、同時最多 \(fake.most) 個")
        list.check(before.texts.allSatisfy { after.texts.contains($0) } && before.images == after.images && before.strokes == after.strokes, "原本的東西都沒動")
        await tidy(view, list, new: new, frames: after.frames, old: old)
        crossing(view, list, links: after.links)
        // 區塊裡的方塊：點箭頭是展開，不是選到整個區塊（整批都看得到時箭頭太小、不接觸控，所以先放大）
        if let b = box("q4", view) { view.boardShow(center: CGPoint(x: b.x + 140, y: b.y + 90), zoom: view.boardZoom100) }
        _ = await NotionSelfTest.wait(10) { box("q4", view).flatMap { view.boardPV?.textViews[$0.id]?.footerNow?.arrow } == 1 }
        await pause(0.5)
        if let b = box("q4", view), let v = view.boardPV?.textViews[b.id], let f = v.footerNow, let r = v.footerView?.frame {
            let q = TextPeek.parts(f, in: r, unit: v.box.fontSize * v.laidScale).arrow
            let tap = v.convert(CGPoint(x: q.midX, y: q.midY), to: view)
            view.singleTap(at: tap)
            let open = await NotionSelfTest.wait(20) { v.peekOpen && !v.peekLoading }
            await pause(0.5)
            list.check(open && view.selectedFrameID == nil && state(view) == after, "點區塊裡的箭頭：展開那一塊，沒有選到區塊")
            view.collapsePeeks(animated: false)
            await pause(0.5)
        } else {
            list.check(false, "找不到諧振子那一塊的箭頭")
        }
        showAll(view)
        await pause(0.5)
        // 一次上一步、重做
        _ = view.remoteUndo(redo: false, times: 1)
        await pause(0.5)
        list.check(state(view) == before && view.boardPV?.textViews.count == before.texts.count, "按一次上一步：方塊、區塊、線、放過的紀錄都收回")
        _ = view.remoteUndo(redo: true, times: 1)
        await pause(0.5)
        list.check(state(view) == after, "重做：全部回來")
        // 存檔再讀回來
        Store.finishPendingSaves()
        let back = Store.loadNotebook(view.model.meta.id)
        let kept = back.rows.first?.pages.first?.texts?.filter { $0.notion != nil }.count ?? 0
        list.check(kept == 25 && back.notion?.placed.count == 25 && back.notion?.group == NotionFake.topicField && back.frames?.count == 5, "重新讀檔：\(kept) 個方塊、放過 \(back.notion?.placed.count ?? 0) 個")
        // 匯出的圖也有這些方塊（藍色的區塊框、方塊的字）
        if let page = back.rows.first?.pages.first, let f = after.frames.first {
            let shot = PageRenderer.renderCrop(page, crop: f.rect)
            let light = pixels(shot) { r, g, b in r > 200 && g > 200 && b > 200 }
            list.check(light > 800, "匯出的圖有字（亮的像素 \(light)）")
        }
        _ = await NotionSelfTest.wait(30) { view.remoteMeasured(view.boardPV?.page.id ?? UUID()).count >= 25 }
        await pause(1.5)
    }

    /// 白紙、照「類型」分：好幾個標籤的只放第一個
    private static func light(_ view: NotebookView, _ fake: NotionFake, _ list: CheckList) async {
        guard let id = view.boardPV?.page.id else { return }
        view.remoteSetPaper(pageID: id, paper: PaperStyle(pattern: 2, color: 1))
        seed(view, dark: false)
        await pause(1)
        let old = things(view)
        guard let p = await open(view, list) else { return }
        p.group = .field(NotionFake.kindField)
        p.peek = 2
        p.toggleAll()
        let said = await place(p, view)
        list.check(said != nil, said ?? p.problem ?? "沒有回應")
        let after = state(view)
        let new = after.texts.filter { $0.notion != nil }
        list.check(after.frames.map(\.name) == ["問題", "類比", "推導", "重要", "待查", "未分類"], "區塊：" + after.frames.map(\.name).joined(separator: "、"))
        var wrong = 0
        for i in NotionFake.ideas {
            guard let b = box(i.key, view), let f = after.frames.first(where: { $0.name == i.kinds.first ?? "未分類" }) else { wrong += 1; continue }
            if !f.rect.contains(CGPoint(x: b.x + 10, y: b.y + 10)) { wrong += 1 }
        }
        list.check(new.count == 25 && wrong == 0, "好幾個標籤的只放第一個，沒有放兩份（\(new.count) 個、錯 \(wrong)）")
        list.check(box("q1", view)?.notion?.tags == ["量子力學", "推導"], "剩下的標籤寫在小字：" + (box("q1", view)?.notion?.note ?? ""))
        await tidy(view, list, new: new, frames: after.frames, old: old)
        // 截圖停在看得清楚字的大小（整批的樣子看 notionimport）
        if let f = after.frames.first {
            let fit = view.bounds.width * 0.86 / max(CGFloat(f.width), 1)
            view.boardShow(center: CGPoint(x: f.x + f.width / 2, y: f.y + f.height / 2), zoom: fit / max(view.baseScale, 0.0001))
        }
        await pause(2)
    }

    // MARK: 再匯入

    private static func again(_ view: NotebookView, _ fake: NotionFake, _ list: CheckList) async {
        let keys = ["q1", "q2", "q4", "q5", "e1", "e3", "e5", "t1", "t2", "m1", "m2", "n1"]
        guard await put(keys, view, list), let id = view.boardPV?.page.id else { return }
        // 使用者自己排過：搬一個、改一個的字、刪兩個、收合一個區塊
        var texts = view.model.texts(of: id)
        if let i = texts.firstIndex(where: { $0.notion?.page == NotionFake.page("q1") }) { texts[i].x += 24; texts[i].y += 6 }
        if let i = texts.firstIndex(where: { $0.notion?.page == NotionFake.page("e1") }) { texts[i].text += "\n\n我自己補的：球對稱最好用" }
        texts.removeAll { [NotionFake.page("q5"), NotionFake.page("t2")].contains($0.notion?.page ?? "") }
        view.setTextsRecorded(texts, pageID: id)
        if let f = view.model.notebook.frames?.first(where: { $0.name == "數學方法" }) { try? view.remoteFrameAction(f.id, collapse: true, fit: false) }
        await pause(0.8)
        let mine = state(view)
        list.check(box("m1", view) == nil && view.notionOnBoard()[NotionFake.page("m1")] != nil, "收合在區塊裡的也算在白板上")
        fake.add(NotionFake.later)
        guard let p = await open(view, list) else { return }
        let new = NotionFake.later.map { NotionFake.page($0.key) }
        list.check(p.picked == Set(new), "新寫的 3 個先勾好（勾了 \(p.picked.count) 個）")
        list.check(p.mark(NotionFake.page("q5")) == .gone && p.mark(NotionFake.page("m1")) == .here && p.mark(NotionFake.page("q1")) == .here && p.mark(NotionFake.page("q3")) == .new,
                   "刪掉的標「之前放過」、在白板上的（含收合的）標出來")
        list.check(!p.canPick(NotionFake.page("q1")) && p.canPick(NotionFake.page("q5")) && p.group == .fresh, "在白板上的不能再勾、新的放「新加入」區塊")
        list.check(p.newerCount == 0, "原文沒改過的沒有標")
        let said = await place(p, view)
        list.check(said != nil, said ?? p.problem ?? "沒有回應")
        let after = state(view)
        list.check(Array(after.texts.prefix(mine.texts.count)) == mine.texts && Array(after.frames.prefix(mine.frames.count)) == mine.frames
                   && Array(after.links.prefix(mine.links.count)) == mine.links, "原本排好、改過的完全沒動")
        let fresh = Array(after.frames.dropFirst(mine.frames.count))
        list.check(fresh.count == 1 && fresh[0].name.hasPrefix("新加入"), "多一個區塊：" + fresh.map(\.name).joined())
        list.check(after.links.count == mine.links.count + 3, "新的連到原本的、新的之間，多 \(after.links.count - mine.links.count) 條線")
        list.check(after.placed.count == keys.count + 3 && box("q5", view) == nil, "刪掉的沒有自己跑回來")
        let boxes = after.texts.filter { new.contains($0.notion?.page ?? "") }
        let taken = mine.frames.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
        await tidy(view, list, new: boxes, frames: fresh, old: taken)
        _ = view.remoteUndo(redo: false, times: 1)
        await pause(0.4)
        list.check(state(view) == mine, "按一次上一步：只收回這次的 3 個")
        _ = view.remoteUndo(redo: true, times: 1)
        await pause(0.4)
        list.check(state(view) == after, "重做")
        showAll(view)
        await pause(2)
    }

    // MARK: 原文有更新

    /// 放 5 個，Notion 上改三個（一個改內文、一個改標題和公式、一個只改標籤），白板上自己改一個
    private static func changed(_ view: NotebookView, _ fake: NotionFake, _ list: CheckList) async -> Bool {
        guard await put(["e1", "q4", "t1", "m1", "q5"], view, list), let id = view.boardPV?.page.id else { return false }
        fake.edit("e1") {
            $0.body = $0.body.replacingOccurrences(of: "平面對稱：藥盒", with: "平面對稱：藥盒要對稱放") + "\n先看對稱、再畫高斯面，順序不能反。\n"
            $0.edited = "2026-12-22T09:00:00.000Z"
        }
        fake.edit("q4") {
            $0.kinds = ["推導"]
            $0.edited = "2026-12-22T09:05:00.000Z"
        }
        fake.edit("t1") {
            $0.title = "熵是還缺多少資訊（單位是位元）"
            $0.body = "> 熵不是亂度，是你還不知道的東西。\n\n$$\nS=-\\sum_i p_i\\log_2 p_i\n$$\n\n差一個 $k_B\\ln 2$ 而已。"
            $0.edited = "2026-12-22T09:10:00.000Z"
        }
        var texts = view.model.texts(of: id)
        if let i = texts.firstIndex(where: { $0.notion?.page == NotionFake.page("t1") }) { texts[i].text += "\n\n我自己補的：跟壓縮檔案是同一件事" }
        view.setTextsRecorded(texts, pageID: id)
        await pause(0.4)
        return true
    }

    private static func check(_ view: NotebookView) async {
        view.checkNotionUpdates()
        _ = await NotionSelfTest.wait(40) { view.model.notionCheck == nil }
        await pause(0.4)
    }

    private static func update(_ view: NotebookView, _ fake: NotionFake, _ list: CheckList) async {
        guard await changed(view, fake, list) else { return }
        let mine = box("t1", view)?.text ?? ""
        let before = state(view)
        let asked = fake.count("/markdown")
        await check(view)
        list.check(box("e1", view)?.notion?.newer != nil && box("t1", view)?.notion?.newer != nil && box("m1", view)?.notion?.newer == nil, "改過內容的兩個有標")
        list.check(box("q4", view)?.notion?.newer == nil && box("q4", view)?.notion?.edited == "2026-12-22T09:05:00.000Z", "只改標籤的不標")
        list.check(fake.count("/markdown") == asked + 3, "只抓時間變過的 \(fake.count("/markdown") - asked) 篇")
        list.check(view.model.notionStatus?.text == "2 個想法的原文有更新" && view.model.notionStatus?.boxes.count == 2, "下面說：" + (view.model.notionStatus?.text ?? "沒有"))
        list.check(box("t1", view)?.text == mine && state(view).texts.map(\.text) == before.texts.map(\.text), "檢查不會動方塊的字")
        // 換成新的、上一步、重做
        guard let e1 = box("e1", view), let t1 = box("t1", view) else { return }
        view.takeNotionUpdate(e1.id)
        await pause(0.4)
        list.check(box("e1", view)?.text.contains("順序不能反") == true && box("e1", view)?.notion?.newer == nil, "換成新的：字換掉、記號拿掉")
        _ = view.remoteUndo(redo: false, times: 1)
        await pause(0.3)
        list.check(box("e1", view)?.text == e1.text && box("e1", view)?.notion?.newer != nil, "上一步：舊的字和記號回來")
        _ = view.remoteUndo(redo: true, times: 1)
        await pause(0.3)
        list.check(box("e1", view)?.text.contains("順序不能反") == true, "重做：又換成新的")
        // 保留我的
        view.keepNotionMine(t1.id)
        await check(view)
        list.check(box("t1", view)?.text == mine && box("t1", view)?.notion?.newer == nil && view.model.notionStatus == nil, "保留我的：字沒動、同一版不再標")
        fake.edit("t1") {
            $0.body += "\n\n再想想：為什麼是對數？"
            $0.edited = "2026-12-23T10:00:00.000Z"
        }
        await check(view)
        list.check(box("t1", view)?.notion?.newer != nil, "原文再改：又標出來")
        view.model.notionStatus = nil
        view.model.notionCompare = NotionCompareRequest(boxes: [t1.id, e1.id])
        await pause(6)
    }

    private static func mark(_ view: NotebookView, _ fake: NotionFake, _ list: CheckList) async {
        guard await changed(view, fake, list) else { return }
        await check(view)
        let boxes = view.notionWaiting().boxes
        list.check(boxes.count == 2, "兩個有記號")
        if let v = view.boardPV?.textViews[boxes.first ?? UUID()] {
            list.check(v.footerNow?.update == true && !v.updateDotRect.isNull, "方塊的小字列有「原文有更新」")
        }
        view.showNotionIdea(NotionFake.page("e1"))
        await pause(1)
    }

    // MARK: 一大批

    private static func many(_ view: NotebookView, _ list: CheckList) async {
        let fake = NotionFake(NotionFake.many(150))
        NotionLink.fake = fake.transport
        guard let p = await open(view, list) else { return }
        p.toggleAll()
        list.check(p.rows.count == 150 && p.longWait != nil, "150 個，分 \(fake.count("/query")) 批讀完：" + (p.longWait ?? "沒說要多久"))
        let start = Date()
        p.place()
        let said = await placed(p, view, most: 140)
        list.check(said != nil, String(format: "放上去（%.0f 秒）：", Date().timeIntervalSince(start)) + (said ?? p.problem ?? "沒有回應"))
        guard said != nil, let pv = view.boardPV else { return }
        list.note(String(format: "記憶體 %.0f MB", PerfLog.footprintMB()))
        func time(_ work: () -> Void) -> Double {
            let t = CACurrentMediaTime()
            work()
            return (CACurrentMediaTime() - t) * 1000
        }
        let links = state(view).links.count
        let one = time { pv.layoutLinks() }, two = time { pv.layoutLinks() }
        list.check(two < 40, String(format: "\(links) 條線重排一次 %.1f、%.1f ms", one, two))
        var zooms: [String] = []
        for percent in [0.5, 0.3, 0.7] as [CGFloat] {
            zooms.append(String(format: "%.0f%% %.0f ms", percent * 100, time { view.selfTestZoom(percent: percent); view.layoutIfNeeded() }))
        }
        list.note("縮放放手：" + zooms.joined(separator: "、"))
        let works = (PerfLog.report(clear: false)["works"] as? [[String: Any]] ?? []).prefix(8).map { "\($0["name"] ?? "") \($0["maxMs"] ?? 0) ms" }
        list.note("最久的：" + works.joined(separator: "、"))
        // 一個方塊重排一次，時間花在哪裡
        let near = pv.textViews.values.filter { !$0.distant && !$0.staleScale && $0.box.peek != nil }
        if let v = near.first(where: { !$0.mathImageMissing }) {
            let keep = v.onRelayout
            v.onRelayout = nil
            func each(_ n: Int, _ work: () -> Void) -> Double { time { for _ in 0 ..< n { work() } } / Double(n) }
            let b = v.box, page = v.wrapPage, w = MathRenderer.layoutWidth(b, pageWidth: page)
            let parts: [(String, Double)] = [
                ("整個方塊重排", each(40) { v.relayout() }),
                ("短的那份", each(200) { _ = TextPeek.short(b, width: w) }),
                ("小字列有什麼", each(200) { _ = TextPeek.footer(b, open: false, width: w) }),
                ("排版的鑰匙", each(100) { _ = MathRenderer.key(MathRenderer.request(for: b, pageWidth: page)) }),
                ("查大小", each(100) { _ = MathRenderer.shared.size(MathRenderer.request(for: b, pageWidth: page)) }),
                ("小圖示", each(50) { _ = TextPeek.symbol("n.square", size: 20, color: b.color) })
            ]
            v.onRelayout = keep
            list.note("附近 \(near.count) 個方塊，一個：" + parts.map { $0.0 + String(format: " %.2f ms", $0.1) }.joined(separator: "、"))
        }
        let frames = await withCheckedContinuation { (c: CheckedContinuation<[Double], Never>) in
            view.selfTestScroll(seconds: 3, speed: 30) { probe in
                let list = probe.frames
                c.resume(returning: list)
            }
        }
        let slow = frames.filter { $0 > 25 }.count
        list.note(String(format: "捲動 3 秒：%d 格，超過 25 ms 的 %d 格，最久 %.0f ms；捲完記憶體 %.0f MB", frames.count, slow, frames.max() ?? 0, PerfLog.footprintMB()))
        showAll(view)
        await pause(2)
    }

    // MARK: 面板

    private static func panel(_ view: NotebookView, _ fake: NotionFake, _ list: CheckList) async {
        guard await put(["q1", "m5", "m4", "t5"], view, list), let id = view.boardPV?.page.id else { return }
        view.setTextsRecorded(view.model.texts(of: id).filter { $0.notion?.page != NotionFake.page("t5") }, pageID: id)
        fake.edit("m4") {
            $0.body += "\n\n權重函數從哪裡來：把算符寫成自伴的形式。"
            $0.edited = "2026-12-22T09:00:00.000Z"
        }
        fake.add(NotionFake.later)
        guard let p = await open(view, list) else { return }
        let marked = await NotionSelfTest.wait(20) { p.newerCount == 1 }
        list.check(marked && p.mark(NotionFake.page("m4")) == .newer, "打開面板就查到原文有更新的")
        list.check(p.picked.count == 3 && p.mark(NotionFake.page("t5")) == .gone, "新的先勾好、刪掉的標「之前放過」")
        await pause(2)
    }

    private static func work(_ view: NotebookView, _ fake: NotionFake, _ list: CheckList) async {
        dark()
        guard let p = await open(view, list) else { return }
        p.toggleAll()
        fake.delay = 4
        p.place()
        let moving = await NotionSelfTest.wait(20) { (p.work?.part ?? 0) > 0 }
        list.check(moving, "進度：" + (p.work?.text ?? "沒有"))
    }

    private static func trouble(_ view: NotebookView, _ fake: NotionFake, _ list: CheckList) async {
        let before = state(view)
        let keys = ["q1", "q4", "e1", "t1", "m1", "m2", "e2", "t3"]
        guard let p = await open(view, list) else { return }
        for k in keys { p.toggle(NotionFake.page(k)) }
        // 抓到一半取消：什麼都沒放，抓好的留著
        fake.delay = 0.6
        p.place()
        _ = await NotionSelfTest.wait(20) { (p.work?.part ?? 0) >= 0.4 }
        p.cancel()
        await pause(1.2)
        let half = fake.count("/markdown")
        list.check(p.work == nil && p.problem == nil && state(view) == before, "抓到一半取消：白板上什麼都沒放")
        // 有一個讀不到（最舊的那個，剛剛還沒抓到它）：問要不要先放其他的
        fake.delay = 0.02
        fake.set("pages/" + NotionFake.page("q1"), .hidden)
        p.place()
        _ = await NotionSelfTest.wait(20) { p.asking || p.finished != nil }
        list.check(p.asking && p.misses.map(\.row.id) == [NotionFake.page("q1")] && p.restCount == 7 && state(view) == before, "有 1 個讀不到：先停下來問（\(p.missText)）")
        list.check(fake.count("/markdown") - half <= 5, "剛剛抓好的沒有重抓（又抓 \(fake.count("/markdown") - half) 篇）")
        p.asking = false
        await pause(0.6)
        p.placeRest()
        let said = await placed(p, view)
        list.check(said?.hasPrefix("放了 7 個") == true, "先放其他 7 個：" + (said ?? "沒有放"))
        _ = view.remoteUndo(redo: false, times: 1)
        await pause(0.4)
        list.check(state(view) == before, "上一步收回")
        // 沒有網路：整批都不放
        guard let q = await open(view, list) else { return }
        for k in ["q2", "e3", "t2"] { q.toggle(NotionFake.page(k)) }
        fake.set("/markdown", .offline)
        q.place()
        _ = await NotionSelfTest.wait(20) { q.problem != nil }
        list.check(q.problem?.contains("連不到 Notion") == true && q.work == nil && state(view) == before && q.picked.count == 3, "沒有網路：" + (q.problem ?? "沒說"))
        fake.set("/markdown", nil)
        // 太頻繁：等一下自己會好
        fake.set("/query", .tooFast(2))
        q.reload()
        _ = await NotionSelfTest.wait(20) { q.idle }
        list.check(q.rows.count == 25 && q.problem == nil && q.picked.count == 3, "太頻繁（429）：等一下再試就好，勾好的還在")
        // 金鑰不對
        fake.set("/query", .badKey)
        q.reload()
        _ = await NotionSelfTest.wait(20) { q.idle }
        list.check(q.keyRefused && q.problem != nil && q.rows.count == 25, "金鑰不對：" + (q.problem ?? "沒說"))
        fake.set("/query", nil)
        q.reload()
        _ = await NotionSelfTest.wait(20) { q.idle }
        // 最後停在「有幾個抓不到」的畫面
        fake.set("pages/" + NotionFake.page("e3"), .hidden)
        q.place()
        _ = await NotionSelfTest.wait(20) { q.asking }
        await pause(1.5)
    }

    // MARK: 設定

    private static func setup(_ view: NotebookView, _ list: CheckList) async {
        view.openNotionPicker()
        let shown = await NotionSelfTest.wait(10) { view.window?.rootViewController?.presentedViewController != nil }
        list.check(shown && !NotionLink.shared.hasKey, "還沒連上：出現步驟")
        let wrong = await NotionLink.shared.connect("https://www.notion.so/ 這不是金鑰")
        list.check(!wrong && NotionLink.shared.report?.ok == false && !NotionLink.shared.hasKey, "貼錯東西會擋下來")
        await pause(1.5)
    }

    private static func settings(_ list: CheckList) async {
        await NotionLink.shared.test()
        list.check(NotionLink.shared.report?.ok == true, NotionLink.shared.report?.text ?? "沒有結果")
        let vc = UIHostingController(rootView: NavigationStack {
            Form {
                NotionSettingsSection()
                NotionSetupSections()
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
        })
        vc.modalPresentationStyle = .formSheet
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        scene?.keyWindow?.rootViewController?.present(vc, animated: false)
        await pause(1.5)
    }

    // MARK: 看圖

    /// 縮到寬 600，數符合條件的像素
    static func pixels(_ image: UIImage?, _ ok: (Int, Int, Int) -> Bool) -> Int {
        guard let image, let cg = image.cgImage else { return 0 }
        let w = 600, h = max(Int(600 * CGFloat(cg.height) / CGFloat(max(cg.width, 1))), 1)
        var data = [UInt8](repeating: 0, count: w * h * 4)
        data.withUnsafeMutableBytes { p in
            let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            c?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var n = 0
        for i in stride(from: 0, to: data.count, by: 4) where ok(Int(data[i]), Int(data[i + 1]), Int(data[i + 2])) { n += 1 }
        return n
    }
}
