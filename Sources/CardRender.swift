import UIKit

// CardRender.swift：概念卡怎麼排、怎麼畫（雛形；設計寫在 docs/概念卡設計.md）
// 白板上的卡片和單獨打開的卡片用同一套：一塊一塊量高度、一塊一塊畫。
// 一般的字用系統的字畫（背景執行緒可以做）；有數學式的、表格交給現有的 MathRenderer（整個 App 共用一個網頁）

/// 卡片的顏色
struct CardTheme: Hashable, Sendable {
    var dark: Bool
    var color = 0

    static let names = ["預設", "紅", "橘", "黃", "綠", "藍", "紫", "灰"]
    //                                      底（深）    框（深）    底（淺）    框（淺）
    private static let table: [(UInt32, UInt32, UInt32, UInt32)] = [
        (0x26272B, 0x4A4C54, 0xFFFFFF, 0xD9DBE0),
        (0x3A2729, 0x8A4F54, 0xFDF0EF, 0xF0B9B5),
        (0x3A2E22, 0x8F6A3E, 0xFEF3E6, 0xF2C893),
        (0x36321F, 0x857A3C, 0xFEF9DF, 0xE8D677),
        (0x24332A, 0x4C7F60, 0xEDF8EF, 0xA9D8B4),
        (0x222F3F, 0x4A78A8, 0xEAF3FD, 0xA6CBF0),
        (0x2F293D, 0x7360A3, 0xF4EFFC, 0xCDB9EE),
        (0x323338, 0x6B6E78, 0xF1F2F4, 0xC9CCD3)
    ]
    private static func rgb(_ v: UInt32) -> UIColor {
        UIColor(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
    private var row: (UInt32, UInt32, UInt32, UInt32) { Self.table[min(max(color, 0), Self.table.count - 1)] }

    var background: UIColor { Self.rgb(dark ? row.0 : row.2) }
    var border: UIColor { Self.rgb(dark ? row.1 : row.3) }
    var text: UIColor { dark ? UIColor(white: 0.93, alpha: 1) : UIColor(white: 0.13, alpha: 1) }
    var secondary: UIColor { dark ? UIColor(white: 0.66, alpha: 1) : UIColor(white: 0.42, alpha: 1) }
    var faint: UIColor { dark ? UIColor(white: 1, alpha: 0.09) : UIColor(white: 0, alpha: 0.055) }
    var link: UIColor { dark ? Self.rgb(0x73B8FF) : Self.rgb(0x1F6FD6) }
    var mark: UIColor { UIColor(red: 1, green: 0.84, blue: 0.04, alpha: dark ? 0.34 : 0.45) }
    /// 給網頁排數學式用（不管卡片底色，深色、淺色各一種，快取才共用得到）
    var css: String { dark ? "rgb(237,237,237)" : "rgb(33,33,33)" }
    /// 選單上的色塊
    var swatch: UIColor { Self.rgb(dark ? row.1 : row.3) }
}

/// 一塊要用多寬、多大的字排
struct CardStyle: Hashable, Sendable {
    var width: CGFloat
    var font: CGFloat
    var theme: CardTheme
}

/// 排好的一塊
struct CardItem: @unchecked Sendable {            // NSAttributedString 建好之後不再改
    enum Body {
        case text(NSAttributedString)
        case web(MathRenderer.Request)
        case picture(String)                       // 圖片、手寫：檔案的相對路徑
        case missing(String)                       // 找不到檔案
        case rule
        case link(String, url: String)
    }
    var kind: CardBlockKind
    var body: Body
    var size: CGSize                               // 內容本身（不含 inset）
    var inset = CGPoint.zero                       // 內容離這一塊左上角多遠（引用、程式碼）
    var height: CGFloat                            // 整塊多高
    var waiting = false                            // 數學式還在排，先放原文
}

enum CardLayout {
    static let headingScale: [CGFloat] = [1.7, 1.4, 1.2, 1.05, 1.05, 1.05]

    // MARK: 字

    static func paragraph(_ font: CGFloat) -> NSMutableParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = font * 0.3
        p.lineBreakMode = .byWordWrapping
        return p
    }

    static func attributes(_ style: CardText.Style, font: CGFloat, bold: Bool, color: UIColor, theme: CardTheme,
                           paragraph: NSParagraphStyle) -> [NSAttributedString.Key: Any] {
        var a: [NSAttributedString.Key: Any] = [.foregroundColor: color, .paragraphStyle: paragraph]
        let heavy = bold || style.contains(.bold)
        a[.font] = style.contains(.code) ? UIFont.monospacedSystemFont(ofSize: font * 0.9, weight: heavy ? .bold : .regular)
                                         : UIFont.systemFont(ofSize: font, weight: heavy ? .semibold : .regular)
        if style.contains(.italic) { a[.obliqueness] = 0.18 }                  // 中文沒有斜體字型，用傾斜的
        if style.contains(.strike) { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if style.contains(.underline) { a[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if style.contains(.mark) { a[.backgroundColor] = theme.mark }
        if style.contains(.code) { a[.backgroundColor] = theme.faint }
        if style.contains(.link) { a[.foregroundColor] = theme.link }
        if style.contains(.syntax) { a[.foregroundColor] = theme.secondary.withAlphaComponent(0.55) }
        return a
    }

    private static func inline(_ text: String, font: CGFloat, bold: Bool = false, color: UIColor, theme: CardTheme,
                               paragraph: NSParagraphStyle, into out: NSMutableAttributedString) {
        for r in CardText.runs(text) {
            out.append(NSAttributedString(string: r.text, attributes: attributes(r.style, font: font, bold: bold, color: color,
                                                                                 theme: theme, paragraph: paragraph)))
        }
    }

    /// 讀的時候的樣子（記號都拿掉）
    static func display(_ block: String, _ kind: CardBlockKind, _ s: CardStyle) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let t = s.theme
        switch kind {
        case .heading(let n):
            let size = s.font * headingScale[n - 1]
            let p = paragraph(size)
            p.lineSpacing = size * 0.15
            inline(String(block.dropFirst(n + 1)), font: size, bold: true, color: t.text, theme: t, paragraph: p, into: out)
        case .list:
            var stack: [Int] = []
            var first = true
            for line in block.components(separatedBy: "\n") {
                guard let m = CardText.listMarker(line) else {
                    // 縮排的續行：跟上一項同一段
                    if let last = out.length > 0 ? out.attribute(.paragraphStyle, at: out.length - 1, effectiveRange: nil) as? NSParagraphStyle : nil {
                        inline("\u{2028}" + line.trimmingCharacters(in: .whitespaces), font: s.font, color: t.text, theme: t, paragraph: last, into: out)
                    }
                    continue
                }
                while let top = stack.last, m.indent < top { stack.removeLast() }
                if stack.isEmpty || m.indent > stack[stack.count - 1] { stack.append(m.indent) }
                let level = CGFloat(min(stack.count - 1, 5))
                let unit = s.font * 1.55
                let p = paragraph(s.font)
                p.firstLineHeadIndent = level * unit
                p.headIndent = (level + 1) * unit
                p.tabStops = [NSTextTab(textAlignment: .left, location: (level + 1) * unit)]
                if !first { p.paragraphSpacingBefore = s.font * 0.2 }
                first = false
                var mark = m.marker
                var done = false
                if mark.contains("[ ]") { mark = "☐" } else if mark.contains("[") { mark = "☑\u{FE0E}"; done = true }
                let dot = mark.count == 1 && !done && mark != "☐"
                if dot { mark = ["●", "○", "■"][min(stack.count - 1, 2)] }
                if dot { p.firstLineHeadIndent += s.font * 0.62 } else if mark.count == 2 { p.firstLineHeadIndent += s.font * 0.5 }     // 跟網頁排的條列（有數學式的）對齊
                if out.length > 0 { out.append(NSAttributedString(string: "\n", attributes: [.font: UIFont.systemFont(ofSize: s.font), .paragraphStyle: p])) }
                var look = attributes([], font: s.font, bold: false, color: dot ? t.text : t.secondary, theme: t, paragraph: p)
                if dot { look[.font] = UIFont.systemFont(ofSize: s.font * 0.4); look[.baselineOffset] = s.font * 0.2 }
                out.append(NSAttributedString(string: mark, attributes: look))
                look[.baselineOffset] = nil
                look[.font] = UIFont.systemFont(ofSize: s.font)
                out.append(NSAttributedString(string: "\t", attributes: look))
                inline(String(line.dropFirst(m.content)), font: s.font, color: done ? t.secondary : t.text, theme: t, paragraph: p, into: out)
            }
        case .quote:
            let lines = block.components(separatedBy: "\n").map { line -> String in
                let l = line.drop(while: { $0 == " " }).dropFirst()
                return String(l.first == " " ? l.dropFirst() : l)
            }
            inline(lines.joined(separator: "\n"), font: s.font, color: t.secondary, theme: t, paragraph: paragraph(s.font), into: out)
        case .code:
            var lines = block.components(separatedBy: "\n")
            if !lines.isEmpty { lines.removeFirst() }
            if lines.last?.trimmingCharacters(in: .whitespaces).hasPrefix("```") == true { lines.removeLast() }
            let p = paragraph(s.font * 0.86)
            out.append(NSAttributedString(string: lines.joined(separator: "\n"), attributes: [
                .font: UIFont.monospacedSystemFont(ofSize: s.font * 0.86, weight: .regular), .foregroundColor: t.text, .paragraphStyle: p]))
        default:
            inline(block, font: s.font, color: t.text, theme: t, paragraph: paragraph(s.font), into: out)
        }
        return out
    }

    /// 編輯的時候：原文照舊，格式先看得到，記號變淡
    static func source(_ block: String, _ kind: CardBlockKind, _ s: CardStyle) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let t = s.theme
        switch kind {
        case .heading(let n):
            let size = s.font * headingScale[n - 1]
            let p = paragraph(size)
            p.lineSpacing = size * 0.15
            out.append(NSAttributedString(string: String(block.prefix(n + 1)), attributes: attributes(.syntax, font: size, bold: true, color: t.text, theme: t, paragraph: p)))
            for r in CardText.runs(String(block.dropFirst(n + 1)), keepSyntax: true) {
                out.append(NSAttributedString(string: r.text, attributes: attributes(r.style, font: size, bold: true, color: t.text, theme: t, paragraph: p)))
            }
        case .code, .math, .table:
            let p = paragraph(s.font * 0.9)
            out.append(NSAttributedString(string: block, attributes: [
                .font: UIFont.monospacedSystemFont(ofSize: s.font * 0.9, weight: .regular), .foregroundColor: t.text, .paragraphStyle: p]))
        case .list:
            for (i, line) in block.components(separatedBy: "\n").enumerated() {
                let p = paragraph(s.font)
                if i > 0 { p.paragraphSpacingBefore = s.font * 0.2 }
                let n = CardText.listMarker(line)?.content ?? 0
                let mark = String(line.prefix(n))
                p.headIndent = ceil((mark as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: s.font)]).width)
                if i > 0 { out.append(NSAttributedString(string: "\n", attributes: attributes([], font: s.font, bold: false, color: t.text, theme: t, paragraph: p))) }
                out.append(NSAttributedString(string: mark, attributes: attributes([], font: s.font, bold: false, color: t.secondary, theme: t, paragraph: p)))
                for r in CardText.runs(String(line.dropFirst(n)), keepSyntax: true) {
                    out.append(NSAttributedString(string: r.text, attributes: attributes(r.style, font: s.font, bold: false, color: t.text, theme: t, paragraph: p)))
                }
            }
        default:
            for r in CardText.runs(block, keepSyntax: true) {
                out.append(NSAttributedString(string: r.text, attributes: attributes(r.style, font: s.font, bold: false, color: t.text, theme: t, paragraph: paragraph(s.font))))
            }
        }
        return out
    }

    // MARK: 量

    static let drawing: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    static func measure(_ text: NSAttributedString, width: CGFloat) -> CGSize {
        guard text.length > 0 else { return CGSize(width: 0, height: 0) }
        let r = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: drawing, context: nil)
        return CGSize(width: ceil(r.width), height: ceil(r.height))
    }

    static func request(_ block: String, _ s: CardStyle) -> MathRenderer.Request {
        MathRenderer.Request(text: block, width: s.width, fixed: true, fontSize: s.font, color: s.theme.css, bold: false,
                             align: "left", markdown: true, underline: "")
    }

    /// 排一塊。web：這一塊排好的數學式有多大（頁面座標）；還沒排好給 nil
    static func item(_ block: String, _ s: CardStyle, web: CGSize?) -> CardItem {
        let kind = CardText.kind(block)
        switch kind {
        case .rule:
            return CardItem(kind: kind, body: .rule, size: CGSize(width: s.width, height: 1), height: s.font * 0.9)
        case .link(let title, let url):
            return CardItem(kind: kind, body: .link(title, url: url), size: CGSize(width: s.width, height: s.font * 2.1), height: s.font * 2.1)
        case .image(let path, _), .sketch(let path):
            guard let px = CardFiles.pixelSize(path) else {
                return CardItem(kind: kind, body: .missing((path as NSString).lastPathComponent), size: CGSize(width: s.width, height: s.font * 2.4), height: s.font * 2.4)
            }
            var w = s.width
            if case .image = kind { w = min(s.width, px.width / 2 * (s.font / 17)) }       // 圖比較小就照原本的大小（螢幕截圖一點兩個像素）
            let h = w * px.height / px.width
            return CardItem(kind: kind, body: .picture(path), size: CGSize(width: w, height: h), height: h)
        default: break
        }
        if CardText.needsWeb(block, kind) {
            if let web = web { return CardItem(kind: kind, body: .web(request(block, s)), size: web, height: web.height) }
            let raw = NSAttributedString(string: block, attributes: [.font: UIFont.systemFont(ofSize: s.font), .foregroundColor: s.theme.secondary,
                                                                     .paragraphStyle: paragraph(s.font)])
            let size = measure(raw, width: s.width)
            return CardItem(kind: kind, body: .text(raw), size: size, height: size.height, waiting: true)
        }
        var inset = CGPoint.zero
        var extra: CGFloat = 0
        if kind == .quote { inset.x = s.font * 0.95 }
        if kind == .code { inset = CGPoint(x: s.font * 0.75, y: s.font * 0.6); extra = s.font * 1.2 }
        let text = display(block, kind, s)
        var size = measure(text, width: s.width - inset.x * (kind == .code ? 2 : 1))
        size.width = s.width - inset.x * (kind == .code ? 2 : 1)
        return CardItem(kind: kind, body: .text(text), size: size, inset: inset, height: max(size.height, s.font * 1.2) + extra)
    }

    /// 上一塊和這一塊之間空多少
    static func gap(_ before: CardBlockKind?, _ now: CardBlockKind, font: CGFloat) -> CGFloat {
        guard let before = before else { return 0 }
        if case .heading(let n) = now { return font * (n <= 2 ? 1.25 : 1.0) }
        if case .heading = before { return font * 0.45 }
        if case .list = before, case .list = now { return font * 0.4 }
        return font * 0.72
    }

    // MARK: 畫

    /// 畫一塊（目前的繪圖區）。image：這一塊排好的數學式、圖片
    static func draw(_ item: CardItem, at origin: CGPoint, _ s: CardStyle, image: UIImage?) {
        let full = CGRect(x: origin.x, y: origin.y, width: s.width, height: item.height)
        switch item.kind {
        case .quote where !item.waiting:
            if case .text = item.body {
                s.theme.border.setFill()
                UIBezierPath(roundedRect: CGRect(x: full.minX, y: full.minY, width: max(s.font * 0.2, 2), height: full.height), cornerRadius: s.font * 0.1).fill()
            }
        case .code:
            s.theme.faint.setFill()
            UIBezierPath(roundedRect: full, cornerRadius: s.font * 0.45).fill()
        default: break
        }
        let rect = CGRect(x: origin.x + item.inset.x, y: origin.y + item.inset.y, width: item.size.width, height: item.size.height)
        switch item.body {
        case .text(let text):
            text.draw(with: CGRect(x: rect.minX, y: rect.minY, width: s.width - item.inset.x * (item.kind == .code ? 2 : 1), height: rect.height + 4), options: drawing, context: nil)
        case .web:
            image?.draw(in: rect)
        case .picture:
            guard let image = image, let cg = UIGraphicsGetCurrentContext() else {
                s.theme.faint.setFill()
                UIBezierPath(roundedRect: rect, cornerRadius: s.font * 0.35).fill()
                return
            }
            cg.saveGState()
            if case .image = item.kind { UIBezierPath(roundedRect: rect, cornerRadius: s.font * 0.35).addClip() }
            image.draw(in: rect)
            cg.restoreGState()
        case .missing(let name):
            s.theme.faint.setFill()
            UIBezierPath(roundedRect: rect, cornerRadius: s.font * 0.35).fill()
            label("找不到圖片：" + name, in: rect.insetBy(dx: s.font * 0.7, dy: 0), font: s.font * 0.85, color: s.theme.secondary)
        case .rule:
            s.theme.border.setFill()
            UIRectFill(CGRect(x: full.minX, y: full.midY - 0.5, width: full.width, height: 1))
        case .link(let title, let url):
            linkChip(title, url: url, in: rect, s)
        }
    }

    private static func label(_ text: String, in rect: CGRect, font: CGFloat, color: UIColor, weight: UIFont.Weight = .regular) {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        let a: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: font, weight: weight), .foregroundColor: color, .paragraphStyle: p]
        let h = ceil((text as NSString).size(withAttributes: a).height)
        (text as NSString).draw(in: CGRect(x: rect.minX, y: rect.midY - h / 2, width: rect.width, height: h), withAttributes: a)
    }

    /// 出處、網址：一條可以按的膠囊
    static func linkRect(_ title: String, in rect: CGRect, _ s: CardStyle) -> CGRect {
        let w = ceil((title as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: s.font * 0.9, weight: .medium)]).width)
        return CGRect(x: rect.minX, y: rect.minY, width: min(w + s.font * 3.1, rect.width), height: rect.height)
    }

    private static func linkChip(_ title: String, url: String, in rect: CGRect, _ s: CardStyle) {
        let r = linkRect(title, in: rect, s)
        s.theme.link.withAlphaComponent(s.theme.dark ? 0.16 : 0.1).setFill()
        UIBezierPath(roundedRect: r, cornerRadius: r.height * 0.32).fill()
        let side = s.font * 1.1
        let name = CardSource(url) != nil ? "book" : "link"
        if let icon = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: s.font * 0.85, weight: .semibold))?
            .withTintColor(s.theme.link, renderingMode: .alwaysOriginal) {
            let k = side / max(icon.size.width, icon.size.height, 1)
            let size = CGSize(width: icon.size.width * k, height: icon.size.height * k)
            icon.draw(in: CGRect(x: r.minX + s.font * 0.65 + (side - size.width) / 2, y: r.midY - size.height / 2, width: size.width, height: size.height))
        }
        label(title, in: CGRect(x: r.minX + s.font * 2.1, y: r.minY, width: r.width - s.font * 2.7, height: r.height), font: s.font * 0.9, color: s.theme.link, weight: .medium)
    }
}

// MARK: - 白板、卡片庫上的卡片圖

/// 整張卡片的版面（標題＋一塊一塊）
struct CardFaceLayout: @unchecked Sendable {
    var title: CardItem
    var items: [(item: CardItem, y: CGFloat)]
    var style: CardStyle
    var titleHeight: CGFloat                 // 只露標題時整張多高
    var height: CGFloat                      // 內容全部放得下要多高
    var waiting: Bool                        // 還有數學式在排

    static let padX: CGFloat = 16
    static let padY: CGFloat = 14
    static let font: CGFloat = 16

    static func style(width: CGFloat, theme: CardTheme) -> CardStyle {
        CardStyle(width: max(width - padX * 2, 60), font: font, theme: theme)
    }

    static func titleBlock(_ card: NoteCard) -> String { "## " + (card.title.isEmpty ? "沒有標題" : card.title) }

    /// web：每一塊排好的數學式多大（主執行緒先查好）。背景執行緒也可以叫
    static func make(_ card: NoteCard, width: CGFloat, theme: CardTheme, web: [String: CGSize], titleOnly: Bool = false) -> CardFaceLayout {
        let s = style(width: width, theme: theme)
        let head = titleBlock(card)
        let title = CardLayout.item(head, s, web: web[head])
        let titleHeight = ceil(padY * 2 + title.height)
        var y = padY + title.height
        var items: [(CardItem, CGFloat)] = []
        var waiting = title.waiting
        if !titleOnly {
            var last: CardBlockKind = .heading(2)
            for b in CardText.blocks(card.body) {
                let item = CardLayout.item(b, s, web: web[b])
                y += items.isEmpty ? s.font * 0.6 : CardLayout.gap(last, item.kind, font: s.font)
                items.append((item, y))
                y += item.height
                last = item.kind
                waiting = waiting || item.waiting
            }
        }
        return CardFaceLayout(title: title, items: items, style: s, titleHeight: titleHeight, height: ceil(y + padY), waiting: waiting)
    }
}

/// 畫好的卡片圖：背景畫、有上限的快取
@MainActor
final class CardFaces {
    static let shared = CardFaces()
    /// 有數學式排好了：還在等的卡片重畫
    static let webReady = Notification.Name("CardWebReady")

    private let cache = ImageMemory(limitMB: 96)
    static let gate = DecodeGate(limit: 2)
    private var asked = Set<String>()
    private var failed: [String: Date] = [:]
    private var announcing = false
    private(set) var drawn = 0                              // 自動測試看：畫了幾次
    private var heights: [String: CGFloat] = [:]

    func purge() { cache.removeAll() }

    /// 每一塊數學式排好了沒；還沒的順便請網頁排（排好會發 webReady）
    func webSizes(_ blocks: [String], _ s: CardStyle) -> [String: CGSize] {
        var out: [String: CGSize] = [:]
        for b in blocks where CardText.needsWeb(b, CardText.kind(b)) {
            let r = CardLayout.request(b, s)
            let k = MathRenderer.key(r)
            if let size = MathRenderer.shared.size(r, key: k) {
                out[b] = CGSize(width: size.width / MathRenderer.scaleFactor, height: size.height / MathRenderer.scaleFactor)
            } else {
                ask(r, key: k)
            }
        }
        return out
    }

    private func ask(_ r: MathRenderer.Request, key: String) {
        if let t = failed[key], Date().timeIntervalSince(t) < 40 { return }
        guard asked.insert(key).inserted else { return }
        MathRenderer.shared.render(r) { [weak self] image in
            guard let self = self else { return }
            self.asked.remove(key)
            if image == nil { self.failed[key] = Date() }          // 排不出來的也要通知：同一張卡的其他塊不用再等它
            self.announce()
        }
    }

    private func announce(after: Double = 0.12) {
        guard !announcing else { return }
        announcing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + after) {
            self.announcing = false
            NotificationCenter.default.post(name: Self.webReady, object: nil)
        }
    }

    /// 還在等數學式的卡片要不要重畫：自己的都排完了（或排不出來）才畫一次，不要每排好一段就整張重畫。
    /// 還在排回 nil，不然回排好幾段
    func readyCount(_ card: NoteCard, width: CGFloat, titleOnly: Bool) -> Int? {
        let s = CardFaceLayout.style(width: width, theme: CardTheme(dark: true)), light = CardFaceLayout.style(width: width, theme: CardTheme(dark: false))
        var n = 0
        for b in blocks(card, titleOnly: titleOnly) where CardText.needsWeb(b, CardText.kind(b)) {
            for style in [s, light] {
                let k = MathRenderer.key(CardLayout.request(b, style))
                if asked.contains(k) { return nil }
                if MathRenderer.shared.pixelSize(k) != nil { n += 1 }
            }
        }
        return n
    }

    /// 讀一段排好的圖。讀不到（檔案正在寫、被清掉）再試兩次；真的沒有就當成沒排過、重排
    func webImage(_ key: String, needed: CGFloat) async -> UIImage? {
        for wait in [0, 0.2, 0.6] {
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            guard let full = MathRenderer.shared.pixelSize(key) else { break }
            let level = MathRenderer.level(needed: needed, full: full.width)
            if let image: UIImage = await withCheckedContinuation({ c in MathRenderer.shared.load(key, level: level) { c.resume(returning: $0) } }) { return image }
        }
        MathRenderer.shared.forget(key)
        lost[key, default: 0] += 1
        if lost[key]! <= 3 { announce(after: 0.5) }
        return nil
    }
    private var lost: [String: Int] = [:]

    /// 還有幾段在排（自動測試等它歸零）
    var waitingCount: Int { asked.count }

    func blocks(_ card: NoteCard, titleOnly: Bool) -> [String] {
        [CardFaceLayout.titleBlock(card)] + (titleOnly ? [] : CardText.blocks(card.body))
    }

    /// 內容全部放得下要多高（主執行緒；同一版、同樣寬只量一次）
    func height(_ card: NoteCard, width: CGFloat, titleOnly: Bool) -> (height: CGFloat, waiting: Bool) {
        let key = "\(card.id)|\(card.version)|\(Int(width))|\(titleOnly)"
        if let h = heights[key] { return (h, false) }
        let theme = CardTheme(dark: true)
        let style = CardFaceLayout.style(width: width, theme: theme)
        let l = CardFaceLayout.make(card, width: width, theme: theme, web: webSizes(blocks(card, titleOnly: titleOnly), style), titleOnly: titleOnly)
        let h = titleOnly ? l.titleHeight : l.height
        if !l.waiting {
            if heights.count > 5000 { heights.removeAll() }
            heights[key] = h
        }
        return (h, l.waiting)
    }

    struct Want: Hashable {
        var card: UUID
        var version: Int
        var width: CGFloat
        var height: CGFloat                       // 露出來多高（頁面座標）
        var dark: Bool
        var titleOnly: Bool
        var px: CGFloat                           // 頁面座標 1 點畫幾個像素
        var key: String { "\(card)|\(version)|\(Int(width))|\(Int(height))|\(dark)|\(titleOnly)|\(px)" }
    }

    /// 清楚度分級：只有這幾種，縮放時不會每次都重畫
    static func level(_ need: CGFloat) -> CGFloat { [0.25, 0.5, 1, 2, 3, 4].first { $0 >= need * 0.9 } ?? 4 }

    func cached(_ w: Want) -> UIImage? { cache[w.key] }

    /// 畫一張（透明底，只有字和圖；底色和框由外面的 view 畫）
    func render(_ card: NoteCard, _ want: Want) async -> (image: UIImage, waiting: Bool)? {
        let theme = CardTheme(dark: want.dark)
        let style = CardFaceLayout.style(width: want.width, theme: theme)
        let web = webSizes(blocks(card, titleOnly: want.titleOnly), style)
        // 太長的卡片：最多畫 9000 像素高
        let px = min(want.px, 9000 / max(want.height, 1), 4096 / max(want.width, 1))
        let layout = await Task.detached(priority: .userInitiated) {
            CardFaceLayout.make(card, width: want.width, theme: theme, web: web, titleOnly: want.titleOnly)
        }.value
        // 看得到的那幾塊需要的圖
        var images: [Int: UIImage] = [:]
        var missing = false
        let all = [(item: layout.title, y: CardFaceLayout.padY)] + layout.items
        for (i, e) in all.enumerated() where e.y < want.height {
            switch e.item.body {
            case .web(let r):
                let k = MathRenderer.key(r)
                images[i] = await webImage(k, needed: e.item.size.width * px)
                if images[i] == nil { missing = true }
            case .picture(let path):
                let need = Int(max(e.item.size.width, e.item.size.height) * px)
                let sketch = (path as NSString).lastPathComponent.hasPrefix("sketch-"), dark = want.dark
                images[i] = await Self.gate.run {
                    sketch ? CardSketchFile.picture(path, dark: dark, maxPixel: max(need, 32)) : ImageDisplay.decode(CardFiles.url(path), maxPixel: max(need, 32))
                }
            default: break
            }
        }
        let pictures = images
        let image: UIImage = await Self.gate.run {
            let format = UIGraphicsImageRendererFormat()
            format.scale = px
            format.opaque = false
            return UIGraphicsImageRenderer(size: CGSize(width: want.width, height: want.height), format: format).image { _ in
                for (i, e) in all.enumerated() where e.y < want.height {
                    CardLayout.draw(e.item, at: CGPoint(x: CardFaceLayout.padX, y: e.y), layout.style, image: pictures[i])
                }
            }
        }
        drawn += 1
        let waiting = layout.waiting || missing                     // 少一段式子的不能當成畫好的存起來
        if !waiting { cache[want.key] = image }
        return (image, waiting)
    }
}
