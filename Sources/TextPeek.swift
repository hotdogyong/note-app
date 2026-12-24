import UIKit

// TextPeek.swift：很長的方塊平常只顯示標題和前幾行（Notion 匯入分支；自己打的長方塊也能用）
//   - TextBox.peek＝標題以外顯示幾行（nil＝全部顯示）。切在哪裡看 PeekText.swift
//   - 收起來的方塊一律用排好的圖顯示短的那份（MathRenderer.request），輸入框裡永遠是全文 → 打字、拷貝、搜尋都是全文
//   - 展開只是「看一下」：蓋住下面的方塊、不推開，也不存檔（重新打開白板、匯出、封面都是收起來的樣子）
//   - 方塊最下面一條小字列：左邊其他標籤，右邊 Notion 原文的圖示、展開／收起的小箭頭。畫面上、匯出用同一個函式畫

/// 小字列上有什麼
struct TextFooter: Equatable {
    var note = ""                  // 左邊的小字（其他標籤、圖片幾張）
    var update = false             // Notion 原文改過了
    var link = false               // Notion 原文的圖示
    var arrow = 0                  // 0 沒有、1 展開、2 收起

    var isEmpty: Bool { note.isEmpty && !update && !link && arrow == 0 }
}

/// 小字列上點得到的東西
enum TextFooterPart { case arrow, link, update }

@MainActor
enum TextPeek {
    /// 工具列、匯入面板的選項（nil＝全部顯示）
    static let choices: [(rows: Int?, name: String)] = [(nil, "全部顯示"), (0, "只有標題"), (2, "標題＋2 行"), (3, "標題＋3 行"),
                                                       (5, "標題＋5 行"), (8, "標題＋8 行")]

    private struct Key: Hashable {
        var text: String
        var rows: Int
        var columns: Int
        var markdown: Bool
    }
    private static var cache: [Key: PeekText] = [:]

    /// 這個方塊有沒有在用「只顯示前幾行」（便利貼、捷徑、Markdown 頁有自己的樣子，不用）
    static func usable(_ box: TextBox) -> Bool { box.peek != nil && allowed(box) }

    static func allowed(_ box: TextBox) -> Bool {
        box.sticky != true && !box.isMarkdownPage && box.jump == nil && box.url == nil
    }

    /// 收起來的那一份。width：換行的寬度（MathRenderer.layoutWidth）
    static func short(_ box: TextBox, width: CGFloat) -> PeekText {
        guard usable(box), let rows = box.peek else { return PeekText(text: box.text, cut: false) }
        let columns = max(Int(width / max(box.fontSize, 1) * 4), 8)              // 四分之一個字為單位：寬度差一點點不用重算
        let key = Key(text: box.text, rows: rows, columns: columns, markdown: box.isMarkdown)
        if let known = cache[key] { return known }
        let made = PeekText.short(box.text, rows: rows, columns: CGFloat(columns) / 4, markdown: box.isMarkdown)
        if cache.count > 3000 { cache.removeAll() }
        cache[key] = made
        return made
    }

    static func shown(_ box: TextBox, width: CGFloat) -> String {
        usable(box) ? short(box, width: width).text : box.text
    }

    // MARK: 最下面的小字列

    static func footer(_ box: TextBox, open: Bool, width: CGFloat) -> TextFooter? {
        guard box.peek != nil || box.notion != nil, allowed(box) else { return nil }
        var f = TextFooter()
        if let n = box.notion {
            f.note = n.note
            f.update = n.newer != nil
            f.link = n.url != nil
        }
        if short(box, width: width).cut { f.arrow = open ? 2 : 1 }
        return f.isEmpty ? nil : f
    }

    /// 小字列多高（頁面座標）；沒有就是 0
    static func footerHeight(_ box: TextBox, width: CGFloat) -> CGFloat {
        footer(box, open: false, width: width) == nil ? 0 : (box.fontSize * 1.35).rounded()
    }

    /// 小字列在方塊裡的位置。content：方塊的範圍（含留白）、height：小字列多高、scale：放大幾倍
    static func strip(in content: CGRect, height: CGFloat, scale s: CGFloat) -> CGRect {
        let ix = TextBoxView.insetX * s
        return CGRect(x: content.minX + ix, y: content.maxY - TextBoxView.insetY * s - height,
                      width: max(content.width - ix * 2, 1), height: height)
    }

    /// 小字、原文圖示、箭頭各在哪裡（unit＝畫面上一個字多大）
    static func parts(_ f: TextFooter, in r: CGRect, unit u: CGFloat) -> (note: CGRect, link: CGRect, arrow: CGRect) {
        let side = u * 0.92
        var right = r.maxX
        var arrow = CGRect.null
        var link = CGRect.null
        if f.arrow != 0 {
            arrow = CGRect(x: right - side, y: r.midY - side / 2, width: side, height: side)
            right = arrow.minX - u * 0.55
        }
        if f.link {
            link = CGRect(x: right - side, y: r.midY - side / 2, width: side, height: side)
            right = link.minX - u * 0.55
        }
        return (CGRect(x: r.minX, y: r.minY, width: max(right - r.minX, 0), height: r.height), link, arrow)
    }

    /// 手指點在小字列的哪裡（圖示很小，摸得到的範圍放大到 40 點左右）
    static func hit(_ f: TextFooter, in r: CGRect, unit u: CGFloat, at p: CGPoint) -> TextFooterPart? {
        let q = parts(f, in: r, unit: u)
        func near(_ rect: CGRect) -> CGFloat? {
            guard !rect.isNull else { return nil }
            let big = rect.insetBy(dx: -max(5, (40 - rect.width) / 2), dy: -max(5, (40 - rect.height) / 2))
            return big.contains(p) ? hypot(p.x - rect.midX, p.y - rect.midY) : nil
        }
        var best: (TextFooterPart, CGFloat)?
        if let d = near(q.arrow) { best = (.arrow, d) }
        if let d = near(q.link), d < best?.1 ?? .greatestFiniteMagnitude { best = (.link, d) }
        if let best { return best.0 }
        if f.update, q.note.insetBy(dx: -4, dy: -6).contains(p) { return .update }
        return nil
    }

    /// 圖示做好留著用：同一個縮放倍數下每個方塊都一樣大，一次縮放只要做幾張（不然一百個方塊要做兩百張）
    private static var symbols: [String: UIImage] = [:]
    static func symbol(_ name: String, size: CGFloat, color: UIColor, weight: UIImage.SymbolWeight = .semibold) -> UIImage? {
        let point = max((size * 4).rounded() / 4, 1)
        var c: (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        color.getRed(&c.0, green: &c.1, blue: &c.2, alpha: &c.3)
        let key = "\(name)|\(point)|\(weight.rawValue)|\(Int(c.0 * 255))|\(Int(c.1 * 255))|\(Int(c.2 * 255))|\(Int(c.3 * 255))"
        if let known = symbols[key] { return known }
        let made = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: point, weight: weight))?
            .withTintColor(color, renderingMode: .alwaysOriginal)
        if symbols.count > 200 { symbols.removeAll() }
        symbols[key] = made
        return made
    }

    /// 畫小字列（畫面上的 TextFooterView、匯出、縮圖都用這個）。loading：全文還在排，箭頭先變成「…」
    static func draw(_ f: TextFooter, box: TextBox, in r: CGRect, unit u: CGFloat, loading: Bool = false) {
        let q = parts(f, in: r, unit: u)
        let soft = box.color.withAlphaComponent(0.6)
        func place(_ image: UIImage?, in rect: CGRect) {
            guard let image, image.size.width > 0, image.size.height > 0 else { return }
            let k = min(rect.width / image.size.width, rect.height / image.size.height)
            let size = CGSize(width: image.size.width * k, height: image.size.height * k)
            image.draw(in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
        }
        if !q.arrow.isNull {
            place(symbol(loading ? "ellipsis" : (f.arrow == 2 ? "chevron.up" : "chevron.down"), size: u, color: box.color.withAlphaComponent(0.8)),
                  in: q.arrow.insetBy(dx: q.arrow.width * 0.06, dy: q.arrow.height * 0.06))
        }
        if !q.link.isNull { place(symbol("n.square", size: u, color: soft, weight: .medium), in: q.link) }
        let text = f.update ? "原文有更新" : f.note
        guard !text.isEmpty, q.note.width > u else { return }
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let font = UIFont.systemFont(ofSize: max(u * 0.68, 1), weight: f.update ? .semibold : .regular)
        let line = CGRect(x: q.note.minX, y: r.midY - font.lineHeight / 2, width: q.note.width, height: font.lineHeight)
        (text as NSString).draw(with: line, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                attributes: [.font: font, .foregroundColor: f.update ? UIColor.systemOrange : soft, .paragraphStyle: para],
                                context: nil)
    }
}

/// 方塊最下面的小字列（畫面上）
final class TextFooterView: UIView {
    private var footer = TextFooter()
    private var box = TextBox()
    private var unit: CGFloat = 1
    private var loading = false

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false          // 點擊由筆記本統一處理（singleTap）
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func set(_ f: TextFooter, box b: TextBox, unit u: CGFloat, loading l: Bool) {
        let same = f == footer && u == unit && l == loading && b.rgba == box.rgba
        footer = f
        box = b
        unit = u
        loading = l
        if !same { setNeedsDisplay() }
    }

    override func draw(_ rect: CGRect) {
        TextPeek.draw(footer, box: box, in: bounds, unit: unit, loading: loading)
    }
}

// MARK: - 方塊本身：展開、收起

extension TextBoxView {
    /// 蓋住下面的方塊：展開中、正在收起來、或在輸入（輸入時看到的是全文）
    var coversBelow: Bool { TextPeek.usable(box) && (peekOpen || peekClosing || isTyping) }

    /// 小字列上這一點（這個視圖的座標）按到什麼。縮得很小、看不清楚時不算
    func footerHit(_ p: CGPoint) -> TextFooterPart? {
        guard let f = footerNow, let v = footerView, !v.isHidden, !isTyping else { return nil }
        let unit = box.fontSize * laidScale
        guard unit >= 7 else { return nil }
        if !updateDotRect.isNull, updateDotRect.insetBy(dx: -12, dy: -12).contains(p) { return .update }
        return TextPeek.hit(f, in: v.frame, unit: unit, at: p)
    }

    /// 展開全文：還沒排過的先排好（箭頭變成「…」），排好才一次長出來，不會閃一下原始的字
    func openPeek(animated: Bool = true, done: (() -> Void)? = nil) {
        guard TextPeek.usable(box), !peekOpen, !peekLoading, !isTyping else { return }
        let request = MathRenderer.request(for: box, pageWidth: wrapPage, full: true)
        let key = MathRenderer.key(request)
        peekLoading = true
        var late = false                          // 馬上就有的（排過了）不用畫「…」
        MathRenderer.shared.render(request) { [weak self] image in
            guard let self else { return }
            self.peekLoading = false
            if late { self.relayout() }
            self.setPeekOpen(true, image: image.map { (key, $0) }, animated: animated)
            done?()
        }
        late = true
        if peekLoading { relayout() }
    }

    func closePeek(animated: Bool = true) {
        guard peekOpen else { return }
        let request = MathRenderer.request(for: box, pageWidth: wrapPage)
        let key = MathRenderer.key(request)
        MathRenderer.shared.render(request) { [weak self] image in
            self?.setPeekOpen(false, image: image.map { (key, $0) }, animated: animated)
        }
    }

    private func setPeekOpen(_ on: Bool, image: (key: String, image: UIImage)?, animated: Bool) {
        guard on != peekOpen else { return }
        finishPeekMotion()
        let old = (frame: frameRect, math: mathView.frame, image: mathView.image, footer: footerView?.frame, marks: controlMarks.map(\.center))
        let moves = animated && window != nil && !UIAccessibility.isReduceMotionEnabled
        peekOpen = on
        peekClosing = !on && moves
        nextMathImage = image
        relayout()
        guard moves else { return }
        movePeek(opening: on, from: old)
    }

    /// 外框、底色、字、小字列一起從舊的高度長（縮）到新的高度
    private func movePeek(opening: Bool, from old: (frame: CGRect, math: CGRect, image: UIImage?, footer: CGRect?, marks: [CGPoint])) {
        let curve = CAMediaTimingFunction(controlPoints: 0.22, 0.9, 0.3, 1)
        let time: CFTimeInterval = 0.28
        func go(_ layer: CALayer, _ key: String, _ from: Any?, _ to: Any?) {
            let a = CABasicAnimation(keyPath: key)
            a.fromValue = from
            a.toValue = to
            a.duration = time
            a.timingFunction = curve
            layer.add(a, forKey: "peek." + key)
        }
        func clip(_ v: UIView, _ from: CGFloat, _ to: CGFloat) {
            let m = CALayer()
            m.backgroundColor = UIColor.black.cgColor
            m.anchorPoint = .zero
            m.position = .zero
            m.bounds = CGRect(x: 0, y: 0, width: v.bounds.width, height: to)
            v.layer.mask = m
            go(m, "bounds", CGRect(x: 0, y: 0, width: v.bounds.width, height: from), m.bounds)
        }
        peekMotion += 1
        let mine = peekMotion
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.peekMotion == mine else { return }
                self.finishPeekMotion()
            }
        }
        if box.fill != nil { go(styleLayer, "path", outlinePath(old.frame), outlinePath(frameRect)) }
        if let border = borderLayer.path { go(borderLayer, "path", borderPath(old.frame), border) }
        for (v, from) in zip(controlMarks, old.marks) where !v.isHidden {
            go(v.layer, "position", NSValue(cgPoint: from), NSValue(cgPoint: v.center))
        }
        if let b = backdrop {
            go(b, "path", outlinePath(old.frame), outlinePath(frameRect))
            go(b, "shadowPath", outlinePath(old.frame), outlinePath(frameRect))
            if opening { go(b, "shadowOpacity", 0, b.shadowOpacity) } else { go(b, "shadowOpacity", b.shadowOpacity, 0) }
        }
        if let f = footerView, let from = old.footer {
            go(f.layer, "position", NSValue(cgPoint: CGPoint(x: from.midX, y: from.midY)), NSValue(cgPoint: f.center))
        }
        if opening {
            clip(mathView, min(old.math.height, mathView.bounds.height), mathView.bounds.height)
        } else if let image = old.image {
            let ghost = UIImageView(image: image)                 // 收起來時先留著全文的圖往上收，收完才換成短的那張
            ghost.frame = old.math
            ghost.isUserInteractionEnabled = false
            insertSubview(ghost, aboveSubview: mathView)
            peekGhost = ghost
            mathView.alpha = 0
            clip(ghost, old.math.height, min(mathView.bounds.height, old.math.height))
        }
        CATransaction.commit()
    }

    /// 動畫做完（或被下一次打斷）：回到真正的樣子
    func finishPeekMotion() {
        peekMotion += 1
        for l in [styleLayer, borderLayer, backdrop, footerView?.layer].compactMap({ $0 }) + controlMarks.map(\.layer) {
            for key in ["path", "shadowPath", "shadowOpacity", "position"] { l.removeAnimation(forKey: "peek." + key) }
        }
        mathView.layer.mask = nil
        mathView.alpha = 1
        peekGhost?.removeFromSuperview()
        peekGhost = nil
        if peekClosing {
            peekClosing = false
            relayout()
        }
    }

    private func outlinePath(_ r: CGRect) -> CGPath {
        let s = laidScale
        guard box.fill != nil else { return UIBezierPath(roundedRect: r.insetBy(dx: -5 * s, dy: -4 * s), cornerRadius: 7 * s).cgPath }
        return TextBoxStyle.path(r, shape: box.shape ?? 1, scale: s).cgPath
    }

    private func borderPath(_ r: CGRect) -> CGPath {
        box.fill == nil ? UIBezierPath(roundedRect: r, cornerRadius: 4).cgPath
            : TextBoxStyle.path(r.insetBy(dx: -3, dy: -3), shape: box.shape ?? 1, scale: laidScale).cgPath
    }

    /// 排版的最後：小字列、蓋住下面用的底色、右上角的小點、上下順序（relayout 呼叫；座標都已經算好了）
    func layoutPeekParts(_ s: CGFloat, footer f: TextFooter?, height h: CGFloat, hidden: Bool) {
        footerNow = hidden ? nil : f
        if let f, !hidden {
            let v = footerView ?? {
                let made = TextFooterView()
                insertSubview(made, aboveSubview: mathView)
                footerView = made
                return made
            }()
            v.isHidden = false
            v.frame = TextPeek.strip(in: contentRect, height: h, scale: s)
            v.set(f, box: box, unit: box.fontSize * s, loading: peekLoading)
        } else {
            footerView?.isHidden = true
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let covers = coversBelow
        if covers {
            let b = backdrop ?? {
                let made = CAShapeLayer()
                made.shadowColor = UIColor.black.cgColor
                made.shadowOffset = CGSize(width: 0, height: 5)
                made.shadowRadius = 14
                layer.insertSublayer(made, at: 0)
                backdrop = made
                return made
            }()
            let color = paper?() ?? UIColor.systemBackground
            let path = outlinePath(isTyping ? frameRect.union(contentRect) : frameRect)
            b.isHidden = false
            b.path = path
            b.fillColor = color.cgColor
            // 沒有外框的方塊：蓋在別的字上面要看得出邊界
            b.strokeColor = box.fill == nil ? box.color.withAlphaComponent(0.35).cgColor : nil
            b.lineWidth = 1
            b.shadowPath = path
            b.shadowOpacity = peekClosing ? 0 : 0.4
        } else {
            backdrop?.isHidden = true
        }
        // 原文有更新：右上角的小點（縮小也看得到）
        if box.notion?.newer != nil, TextPeek.allowed(box), !isTyping {
            let d = updateDot ?? {
                let made = CAShapeLayer()
                made.fillColor = UIColor.systemOrange.cgColor
                made.lineWidth = 1.5
                layer.addSublayer(made)
                updateDot = made
                return made
            }()
            let side = min(max(13 * s, 7), 14)
            updateDotRect = CGRect(x: frameRect.maxX - side * 0.6, y: frameRect.minY - side * 0.4, width: side, height: side)
            d.isHidden = false
            d.strokeColor = (paper?() ?? UIColor.systemBackground).cgColor
            d.path = UIBezierPath(ovalIn: updateDotRect).cgPath
        } else {
            updateDot?.isHidden = true
            updateDotRect = .null
        }
        CATransaction.commit()
        raise(covers)
    }

    /// 展開的方塊移到最上面，收起來放回原本的順序
    private func raise(_ on: Bool) {
        guard on != raised, let sv = superview else { return }
        raised = on
        if on {
            if let i = sv.subviews.firstIndex(of: self), i + 1 < sv.subviews.count { aboveMe = sv.subviews[i + 1] } else { aboveMe = nil }
            sv.bringSubviewToFront(self)
        } else if let next = aboveMe, next.superview === sv {
            sv.insertSubview(self, belowSubview: next)
            aboveMe = nil
        }
    }
}

// MARK: - 筆記本：點小字列、收起展開中的

extension TextPeek {
    /// 工具列要不要出現「只顯示前幾行」：已經打開，或字真的多到收得起來
    static func worthIt(_ box: TextBox, pageWidth: CGFloat) -> Bool {
        guard allowed(box) else { return false }
        if box.peek != nil { return true }
        guard box.text.count > 40 || box.text.contains("\n") else { return false }
        var b = box
        b.peek = 3
        return short(b, width: b.fixedWidth == nil ? max(b.width, 60) : MathRenderer.layoutWidth(b, pageWidth: pageWidth)).cut
    }
}

extension NotebookView {
    /// 選取中的方塊那一頁自動換行照多寬算
    var wrapPageWidth: CGFloat {
        guard let tv = activeText, let page = model.page(tv.pageID) else { return 700 }
        return textWrapWidth(page.spec)
    }

    private var peekViews: [TextBoxView] {
        pageViews.values.flatMap { $0.textViews.values }.filter { $0.peekOpen }
    }

    /// 這一點上有沒有展開中的方塊（它蓋在別的上面，先算它的）
    func openPeek(at p: CGPoint) -> TextBoxView? {
        peekViews.first { !$0.isHidden && $0.convert($0.frameRect, to: self).insetBy(dx: -6, dy: -6).contains(p) }
    }

    /// 這一點按到哪個方塊的小字列、哪一個圖示
    func peekPart(at p: CGPoint) -> (box: TextBoxView, part: TextFooterPart)? {
        if let open = openPeek(at: p) {
            return open.footerHit(open.convert(p, from: self)).map { (open, $0) }
        }
        var best: (box: TextBoxView, part: TextFooterPart, inside: Bool)?
        for pv in pageViews.values {
            for tv in pv.textViews.values where !tv.isHidden && tv.footerNow != nil {
                guard let part = tv.footerHit(tv.convert(p, from: self)) else { continue }
                // 兩個方塊靠得很近：點在誰的框裡就算誰的
                let inside = tv.convert(tv.frameRect, to: self).contains(p)
                if best == nil || (inside && best?.inside == false) { best = (tv, part, inside) }
            }
        }
        return best.map { ($0.box, $0.part) }
    }

    /// 點一下：小字列上的圖示；點展開中的方塊外面＝收起來。true＝這一下用掉了
    func peekTap(at p: CGPoint) -> Bool {
        if let hit = peekPart(at: p) {
            switch hit.part {
            case .arrow: togglePeek(hit.box)
            case .link: if let url = hit.box.box.notion?.url { openLink(url) }
            case .update: showNotionUpdate(hit.box)
            }
            return true
        }
        let open = peekViews
        guard !open.isEmpty, openPeek(at: p) == nil else { return false }
        for tv in open { tv.closePeek() }
        // 沒有選取中的東西：這一下只是「收起來」；有的話照常往下走（順便取消選取）
        return activeText == nil && imageEditor == nil && shapeEditor == nil && selectedFrameID == nil && selectedPinID == nil
    }

    func togglePeek(_ tv: TextBoxView) {
        if tv.peekOpen { tv.closePeek() } else { tv.openPeek() }
    }

    /// 全部收起來（Pencil 開始寫、離開畫面）
    func collapsePeeks(animated: Bool = true) {
        for tv in peekViews { tv.closePeek(animated: animated) }
    }
}

extension NotebookView {
    /// Pencil 開始寫：寫的地方剛好是展開中的方塊 → 馬上收起來（筆跡畫在方塊下面，不收會看不到自己寫的）。
    /// 寫在旁邊的不收：可以攤著全文、在旁邊手寫
    func pencilOnPeek(_ g: UIGestureRecognizer) {
        guard !peekIsEmpty else { return }
        openPeek(at: g.location(in: self))?.closePeek(animated: false)
    }

    private var peekIsEmpty: Bool {
        !pageViews.values.contains { $0.textViews.values.contains { $0.peekOpen } }
    }
}
