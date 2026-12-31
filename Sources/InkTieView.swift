import UIKit
import PencilKit

// InkTieView.swift：畫面上怎麼用「筆跡是誰的」（v12.20.0；規則在 InkTie.swift）
// （筆記 App 的一部分；版本號與檔案清單在 ContentView.swift 開頭）
//
// 拖之前：這個方塊（照片）底下有哪些筆跡、哪些跟著走 → 拖的時候那幾筆亮起來 → 放開後時間重新算。
// 其他會搬動、複製方塊的地方（套索、剪貼、區塊、收起來…）也都在搬的時候把記錄換好，不然下一次拖就判斷錯。

/// 工具列上「筆跡」那一顆的樣子
struct InkChoice: Equatable {
    var show = false                      // 底下真的有筆跡才出現
    var on = false                        // 有筆跡會跟著走
    static let onIcon = "pencil.and.scribble"
    static let offIcon = "pencil.slash"

    @MainActor
    func dress(_ button: UIButton) {
        button.setImage(UIImage(systemName: on ? Self.onIcon : Self.offIcon), for: .normal)
        button.tintColor = on ? .systemYellow : .white
        button.accessibilityLabel = on ? "寫在上面的筆跡跟著走" : "底下的筆跡留在原地"
    }
}

private struct InkPage: @unchecked Sendable { let drawing: PKDrawing }

extension ImageBox {
    /// 寫在上面的筆跡會跟著它動的（卡片、小標籤、縮小的不會）
    var holdsInk: Bool { !isMini && link == nil && pack == nil && file != ImageBox.groupProxyFile }
}

extension TextBox {
    /// 便利貼有自己的手寫；整頁的 Markdown 不算
    var holdsInk: Bool { sticky != true && !isMarkdownPage }
}

extension StashContent {
    /// 收起來、搬到別張白板之前：哪幾筆是哪個方塊的先記好（攤開、打開之後沒有原本的位置可以比）
    @MainActor
    mutating func tieInk(on pv: NotePageView) {
        let ties = NotebookView.ties(strokes, texts: texts.map { ($0, pv.linkEndRect($0.id) ?? NotebookView.clipTextRect($0)) }, images: images)
        for i in texts.indices { if let t = ties[texts[i].id] { texts[i].tie = t } }
        for i in images.indices { if let t = ties[images[i].id] { images[i].tie = t } }
    }

    var ties: [UUID: InkTie] {
        Dictionary(texts.compactMap { t in t.tie.map { (t.id, $0) } } + images.compactMap { b in b.tie.map { (b.id, $0) } }, uniquingKeysWith: { a, _ in a })
    }
}

extension InkTied {
    /// 收著的東西放回來：收著的時候寫在這裡的不算它的，本來記著的留著
    mutating func again() {
        if let t = tie { tie = .now(t.mine ?? []) }
    }
}

extension NotebookView {
    // MARK: 誰的筆跡

    /// 這一頁每一筆的位置、時間（筆跡沒變就不重算；幾千筆算一次要幾十毫秒）
    func inkMarks(_ pv: NotePageView) -> [InkMark] {
        if let c = inkMarkCache, c.page == pv.page.id, c.moves == pv.inkMoves { return c.marks }
        let marks = PerfLog.measure("筆跡是誰的") { InkMark.all(pv.canvas.drawing.strokes) }
        inkMarkCache = (pv.page.id, pv.inkMoves, marks)
        return marks
    }

    static func holder(_ b: ImageBox) -> InkHolder {
        InkHolder(id: b.id, area: CGRect(x: b.x, y: b.y, width: b.width, height: b.height), angle: b.rotation, tie: b.tie)
    }

    /// 這些東西一起動的時候，底下的筆跡怎麼分
    func inkUnder(texts: [TextBox] = [], images: [ImageBox] = [], on pv: NotePageView) -> InkFollow.Result {
        let moving = texts.filter(\.holdsInk).map { InkHolder(id: $0.id, area: pv.linkEndRect($0.id) ?? Self.clipTextRect($0), tie: $0.tie) }
            + images.filter(\.holdsInk).map { Self.holder($0) }
        guard !moving.isEmpty else { return InkFollow.Result() }
        let marks = inkMarks(pv)
        guard !marks.isEmpty else { return InkFollow.Result() }
        let ids = Set(moving.map(\.id))
        let whole = moving.reduce(CGRect.null) { $0.union($1.area) }
        var others = model.images(of: pv.page.id).filter { !ids.contains($0.id) && $0.holdsInk && $0.tie != nil }.map { Self.holder($0) }
        for t in model.texts(of: pv.page.id) where !ids.contains(t.id) && t.holdsInk && t.tie != nil {
            guard let tv = pv.textViews[t.id], !tv.isHidden else { continue }
            others.append(InkHolder(id: t.id, area: tv.linkRect, tie: t.tie))
        }
        return InkFollow.sort(marks, moving: moving, whole: images.count > 1 ? whole : nil, others: others)
    }

    /// 方塊、照片跟這些筆跡一起搬（複製）的時候：搬完之後的記錄。rect：搬之前佔的地方
    static func ties(_ strokes: [PKStroke], texts: [(box: TextBox, rect: CGRect)] = [], images: [ImageBox] = []) -> [UUID: InkTie] {
        let holders = texts.map { InkHolder(id: $0.box.id, area: $0.rect, tie: $0.box.tie) } + images.map { holder($0) }
        let marks = InkMark.all(strokes)
        let solid = Set(texts.filter { $0.box.holdsInk }.map(\.box.id)).union(images.filter(\.holdsInk).map(\.id))
        let shares = InkFollow.shares(marks, holders.filter { solid.contains($0.id) })
        var out: [UUID: InkTie] = [:]
        for h in holders {
            // 筆跡不在上面的（便利貼、縮小的照片）：以前記下來的照樣留著
            let kept = solid.contains(h.id) ? [] : (h.tie?.mine ?? [])
            out[h.id] = .now(kept + (shares[h.id] ?? []).map { marks[$0].key })
        }
        return out
    }

    /// 複製出來的筆跡換了種子：記錄裡的鑰匙也換成新的那一份
    static func retied(_ tie: InkTie?, from old: [PKStroke], to new: [PKStroke]) -> InkTie {
        guard let mine = tie?.mine, !mine.isEmpty else { return .now() }
        var map: [Int64: Int64] = [:]
        for (a, b) in zip(old, new) { map[a.tieKey] = b.tieKey }
        return .now(mine.compactMap { map[$0] })
    }

    /// 換記錄（不另外登記上一步）：資料、畫面上的方塊、選取框一起
    func setTies(_ ties: [UUID: InkTie], on pageID: UUID) {
        guard !ties.isEmpty else { return }
        var texts = model.texts(of: pageID)
        var changed = false
        for i in texts.indices {
            guard let t = ties[texts[i].id] else { continue }
            texts[i].tie = t
            pageViews[pageID]?.textViews[texts[i].id]?.setTie(t)
            changed = true
        }
        if changed { model.setTexts(texts, pageID: pageID) }
        var images = model.images(of: pageID)
        changed = false
        for i in images.indices {
            guard let t = ties[images[i].id] else { continue }
            images[i].tie = t
            changed = true
        }
        if changed { model.setImages(images, pageID: pageID) }
        if let editor = imageEditor, let t = ties[editor.box.id] { editor.setTie(t) }
        if let g = proxyGroup {
            proxyGroup?.start = g.start.map { m in
                var m = m
                if let t = ties[m.id] { m.tie = t }
                return m
            }
        }
    }

    /// 筆跡沒有跟著動的搬動（排整齊、心智圖整理、拉回區塊裡、Claude 改位置）：時間重新算，本來是它的筆跡記下來。
    /// 要在畫面更新之前叫（方塊還在原本的地方）
    func retie(_ now: inout [TextBox], old: [TextBox], on pageID: UUID) {
        let was = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let moved = now.indices.filter { i in
            guard let o = was[now[i].id], let t = o.tie else { return false }
            return now[i].tie == t && (abs(o.x - now[i].x) > 0.5 || abs(o.y - now[i].y) > 0.5)
        }
        guard !moved.isEmpty else { return }
        let ties = settled(texts: moved.compactMap { was[now[$0].id] }, images: [], on: pageID)
        for i in moved { now[i].tie = ties[now[i].id] ?? now[i].tie }
    }

    func retie(_ now: inout [ImageBox], old: [ImageBox], on pageID: UUID) {
        let was = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let moved = now.indices.filter { i in
            guard let o = was[now[i].id], let t = o.tie else { return false }
            return now[i].tie == t && (abs(o.x - now[i].x) > 0.5 || abs(o.y - now[i].y) > 0.5)
        }
        guard !moved.isEmpty else { return }
        let ties = settled(texts: [], images: moved.compactMap { was[now[$0].id] }, on: pageID)
        for i in moved { now[i].tie = ties[now[i].id] ?? now[i].tie }
    }

    func settled(texts: [TextBox], images: [ImageBox], on pageID: UUID) -> [UUID: InkTie] {
        guard let pv = pageViews[pageID] else {                // 沒有畫出來的頁：記過的留著
            return Dictionary((texts.map { ($0.id, $0.tie) } + images.map { ($0.id, $0.tie) }).map { ($0.0, InkTie.now($0.1?.mine ?? [])) },
                              uniquingKeysWith: { a, _ in a })
        }
        let holders = texts.filter(\.holdsInk).map { InkHolder(id: $0.id, area: pv.linkEndRect($0.id) ?? Self.clipTextRect($0), tie: $0.tie) }
            + images.filter(\.holdsInk).map { Self.holder($0) }
        let marks = inkMarks(pv)
        let shares = InkFollow.shares(marks, holders)
        var out: [UUID: InkTie] = [:]
        for (id, tie) in texts.map({ ($0.id, $0.tie) }) + images.map({ ($0.id, $0.tie) }) {
            out[id] = .now(holders.contains { $0.id == id } ? (shares[id] ?? []).map { marks[$0].key } : tie?.mine ?? [])
        }
        return out
    }

    /// 只搬筆跡，放到一個方塊、照片上面：算是它的了（比較早寫的也一樣）
    func adoptInk(_ strokes: [PKStroke], on pv: NotePageView) {
        guard !strokes.isEmpty else { return }
        let id = pv.page.id
        let area = strokes.reduce(CGRect.null) { $0.union($1.renderBounds) }
        var holders = model.images(of: id).filter { $0.holdsInk && $0.tie != nil }.map { Self.holder($0) }
        for t in model.texts(of: id) where t.holdsInk && t.tie != nil {
            guard let tv = pv.textViews[t.id], !tv.isHidden else { continue }
            holders.append(InkHolder(id: t.id, area: tv.linkRect, tie: t.tie))
        }
        holders = holders.filter { $0.angle != 0 || $0.area.intersects(area) }
        guard !holders.isEmpty else { return }
        let marks = InkMark.all(strokes)
        let claims = holders.map { $0.claims(among: marks) }
        var add: [UUID: [Int64]] = [:]
        for m in marks {
            let on = holders.indices.filter { m.share(in: holders[$0].area, turned: holders[$0].angle) >= InkFollow.enough }
            guard let top = on.max(by: { (holders[$0].tie?.since ?? 0) < (holders[$1].tie?.since ?? 0) }), !claims[top](m) else { continue }
            add[holders[top].id, default: []].append(m.key)
        }
        var ties: [UUID: InkTie] = [:]
        for h in holders {
            guard let more = add[h.id], var t = h.tie else { continue }
            t.mine = (t.mine ?? []) + more
            ties[h.id] = t
        }
        setTies(ties, on: id)
    }

    // MARK: 工具列的「筆跡」

    /// 現在選取的：一個文字方塊，或一張（一組）照片
    private var inkSubject: (pv: NotePageView, texts: [TextBox], images: [ImageBox])? {
        if let tv = activeText {
            guard let pv = pageViews[tv.pageID], let t = model.texts(of: tv.pageID).first(where: { $0.id == tv.box.id }),
                  t.holdsInk, !t.isLocked else { return nil }
            return (pv, [t], [])
        }
        guard let editor = imageEditor, let pv = editor.pageView, !editor.box.isLocked else { return nil }
        let group = inkGroup(of: editor.box, on: pv)
        return group.isEmpty ? nil : (pv, [], group)
    }

    /// 拖這一張會一起動的（整組選取、接成一組的：整組）
    func inkGroup(of box: ImageBox, on pv: NotePageView) -> [ImageBox] {
        let all = model.images(of: pv.page.id)
        if box.file == ImageBox.groupProxyFile {
            guard let g = proxyGroup else { return [] }
            return all.filter { $0.groupID == g.gid && $0.holdsInk }
        }
        return all.filter { ($0.id == box.id || box.groupID != nil && $0.groupID == box.groupID) && $0.holdsInk }
    }

    /// 選取的東西換了、搬過、改過大小：那一顆要不要出現、是什麼樣子
    func refreshInkChoice() {
        inkChoiceTask?.cancel()
        inkChoiceTask = nil
        guard let s = inkSubject else { return setInkChoice(InkChoice()) }
        let pv = s.pv
        let ready = inkMarkCache.map { $0.page == pv.page.id && $0.moves == pv.inkMoves } ?? false
        if ready || pv.inkCount <= 1200 { return setInkChoice(choice(s)) }
        // 筆跡很多：背景看過一遍再讓那一顆出現，選取的時候不要停住
        setInkChoice(InkChoice())
        let page = InkPage(drawing: pv.canvas.drawing), moves = pv.inkMoves, id = pv.page.id
        inkChoiceTask = Task { [weak self, weak pv] in
            let marks = await Task.detached(priority: .userInitiated) { InkMark.all(page.drawing.strokes) }.value
            guard !Task.isCancelled, let self, let pv, pv.inkMoves == moves else { return }
            self.inkMarkCache = (id, moves, marks)
            if let s = self.inkSubject { self.setInkChoice(self.choice(s)) }
        }
    }

    private func choice(_ s: (pv: NotePageView, texts: [TextBox], images: [ImageBox])) -> InkChoice {
        let r = inkUnder(texts: s.texts, images: s.images, on: s.pv)
        return InkChoice(show: !r.under.isEmpty, on: r.count > 0)
    }

    private func setInkChoice(_ c: InkChoice) {
        inkChoice = c
        refreshTextBarInk()
        imageEditor?.setInkChoice(c)
    }

    /// 按「筆跡」：有幾筆會留著 → 全部跟著走；全部都會跟著走 → 全部留在原地
    func toggleInkFollow() {
        guard let s = inkSubject else { return }
        let r = inkUnder(texts: s.texts, images: s.images, on: s.pv)
        guard !r.under.isEmpty else { return refreshInkChoice() }
        let take = r.count < r.under.count
        var ties: [UUID: InkTie] = [:]
        for id in s.texts.map(\.id) + s.images.map(\.id) { ties[id] = .now(take ? r.everyone[id] ?? [] : []) }
        setTies(ties, on: s.pv.page.id)
        setInkChoice(InkChoice(show: true, on: take))
        flashInk(r.under, on: s.pv, on: take)
        let n = r.under.count
        showMessage(take ? InkChoice.onIcon : InkChoice.offIcon,
                    take ? "底下的 \(n) 筆都會跟著走" : "底下的 \(n) 筆留在原地，搬的時候不帶走")
    }

    /// 搬完了：時間重新算，跟著走的那幾筆記下來
    func settleCarried() {
        guard let c = inkCarried else { return }
        inkCarried = nil
        var ties: [UUID: InkTie] = [:]
        for id in c.ids { ties[id] = .now(c.keys[id] ?? []) }
        setTies(ties, on: c.pageID)
        refreshInkChoice()
        // 前幾次有筆跡留在原地時講一聲，不然會以為漏掉了
        let told = UserDefaults.standard.integer(forKey: "inkTieTold")
        if c.left > 0, told < 3 {
            UserDefaults.standard.set(told + 1, forKey: "inkTieTold")
            showMessage(InkChoice.offIcon, c.took > 0 ? "本來就在那裡的 \(c.left) 筆留在原地。要一起搬：按工具列的「筆跡」那一顆"
                                                     : "本來就在那裡的筆跡留在原地。要一起搬：按工具列的「筆跡」那一顆")
        }
    }

    /// 打字變長、拉寬、字變大：範圍蓋到旁邊的筆跡，那些不算寫在它上面的
    func settleGrown(_ tv: TextBoxView) {
        guard let from = tieArea, from.id == tv.box.id, let pv = pageViews[tv.pageID], tv.box.holdsInk else { return }
        let now = tv.linkRect
        guard !from.area.insetBy(dx: -3, dy: -3).contains(now) else { return }
        tieArea = (tv.box.id, now, from.at)
        guard let t = model.texts(of: tv.pageID).first(where: { $0.id == tv.box.id }), pv.inkCount > 0 else { return }
        let marks = inkMarks(pv).filter { $0.rect.intersects(now) }
        let claims = InkHolder(id: t.id, area: now, tie: t.tie).claims(among: marks)
        let mine = marks.filter { claims($0) }
        let grabbed = mine.contains { $0.time <= from.at && $0.share(in: now) >= InkFollow.enough && $0.share(in: from.area) < InkFollow.enough }
        guard grabbed else { return }
        setTies([t.id: .now(mine.filter { $0.time > from.at || $0.share(in: from.area) >= InkFollow.enough }.map(\.key))], on: tv.pageID)
    }

    // MARK: 亮起來

    /// 頁面上一點在螢幕上是幾個像素（真的量；以前用 s × zoom，白板的 s 已經含縮放，小小一塊筆跡畫成 4096 像素寬）
    func inkPixels(_ pv: NotePageView) -> CGFloat { (window?.screen.scale ?? 2) / max(pagePerScreenPoint(pv), 0.0001) }

    /// 光暈要多大的地方（頁面座標；畫面上 14 點，縮放到多少都一樣）
    func glowRoom(_ pv: NotePageView) -> CGFloat { 14 * pagePerScreenPoint(pv) }

    /// 這幾筆外面一圈藍光（背景畫，畫好才淡入）。範圍比筆跡大一圈
    func inkGlow(_ strokes: [PKStroke], rect: CGRect, on pv: NotePageView) -> UIImageView {
        let view = UIImageView()
        view.layer.anchorPoint = .zero
        view.alpha = 0
        let px = min(inkPixels(pv) * 0.75, 1200 / max(rect.width, rect.height, 1))     // 光暈本來就是糊的，不用畫到最清楚
        let page = InkPage(drawing: PKDrawing(strokes: strokes)), dot = px * pagePerScreenPoint(pv), start = CACurrentMediaTime()
        Task { [weak view] in
            let image = await Task.detached(priority: .userInitiated) { NotebookView.glowImage(page.drawing, rect: rect, pxPerPt: px, dot: dot) }.value
            if SelfTest.scene != nil { print(String(format: "亮起來的圖：%.0f×%.0f，%.0f 毫秒", image.size.width, image.size.height, (CACurrentMediaTime() - start) * 1000)) }
            guard let view else { return }
            view.image = image
            UIView.animate(withDuration: 0.16, delay: 0, options: .allowUserInteraction) { view.alpha = 1 }
        }
        return view
    }

    /// 筆跡外面描一圈亮邊、再加光暈；裡面挖空，不會從半透明的螢光筆底下透出來變色。dot：畫面上一點是幾個像素
    nonisolated static func glowImage(_ drawing: PKDrawing, rect: CGRect, pxPerPt: CGFloat, dot: CGFloat) -> UIImage {
        let ink = renderInkOffMain(drawing, region: rect, pxPerPt: pxPerPt)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: max(1, (rect.width * pxPerPt).rounded()), height: max(1, (rect.height * pxPerPt).rounded()))
        let all = CGRect(origin: .zero, size: size)
        let blue = UIColor(red: 0.36, green: 0.74, blue: 1, alpha: 1)
        // 整塊填滿的形狀（螢光筆是半透明的，疊幾次變成實心）
        let solid = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            for _ in 0 ..< 6 { ink.draw(in: all) }
            blue.setFill()
            UIRectFillUsingBlendMode(all, .sourceIn)
        }
        let edge = max(2.2 * dot, 1)
        let rim = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            for i in 0 ..< 12 {
                let a = CGFloat(i) / 12 * 2 * .pi
                solid.draw(in: all.offsetBy(dx: cos(a) * edge, dy: sin(a) * edge))
            }
        }
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            ctx.cgContext.setShadow(offset: .zero, blur: max(8 * dot, 3), color: blue.cgColor)
            for _ in 0 ..< 2 { rim.draw(in: all) }
            ctx.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
            solid.draw(in: all, blendMode: .destinationOut, alpha: 1)
        }
    }

    /// 按「筆跡」之後那幾筆閃一下。on：要跟著走（留在原地的淡一點）
    private func flashInk(_ marks: [InkMark], on pv: NotePageView, on take: Bool) {
        let all = pv.canvas.drawing.strokes
        let strokes = marks.compactMap { all.indices.contains($0.index) ? all[$0.index] : nil }
        let rect = marks.reduce(CGRect.null) { $0.union($1.rect) }.insetBy(dx: -glowRoom(pv), dy: -glowRoom(pv))
        guard !strokes.isEmpty, !rect.isNull else { return }
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        let holder = UIView(frame: CGRect(x: rect.minX * s, y: rect.minY * s, width: rect.width * s, height: rect.height * s))
        holder.isUserInteractionEnabled = false
        let glow = inkGlow(strokes, rect: rect, on: pv)
        glow.bounds = holder.bounds
        glow.layer.position = .zero
        holder.addSubview(glow)
        if !take { holder.alpha = 0.45 }
        pv.insertSubview(holder, belowSubview: pv.canvas)
        UIView.animate(withDuration: 0.45, delay: take ? 1.1 : 0.5, options: .allowUserInteraction) { holder.alpha = 0 } completion: { _ in holder.removeFromSuperview() }
    }
}
