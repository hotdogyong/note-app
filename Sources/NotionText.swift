import Foundation

// NotionText.swift：Notion 的內文（官方叫 Notion-flavored Markdown，markdown_version=v2）→ 這個 App 看得懂的 Markdown
// 只處理字，不碰畫面和網路（Mac 上可以單獨測）。格式照 2026-12-24 的官方文件：
//   https://developers.notion.com/guides/data-apis/notion-flavored-markdown
//   https://developers.notion.com/guides/data-apis/migrate-to-notion-flavored-markdown
// 帶得過來的：公式、條列（含巢狀、待辦）、表格、引用、提示框、程式碼、粗體斜體底線刪除線、螢光底色、連結
// 帶不過來的：文字顏色（App 的 Markdown 沒有）、分欄（變成由上往下）、圖片和檔案（只算張數、留說明文字）

enum NotionText {
    struct Result: Equatable, Sendable {
        var text: String
        var images = 0               // 幾張圖沒帶過來
        var missing = 0              // 有幾塊 Notion 沒有給內容（不支援、沒有權限、太長）
    }

    /// 一頁最多帶這麼多字：再長的排成一張圖會太高，後面的看 Notion 原文
    static let limit = 8000

    static func convert(_ source: String, limit: Int = limit) -> Result {
        var p = NotionParser()
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let blocks = p.blocks(lines)
        var parts: [String] = []
        var count = 0
        var cut = false
        var glue = false             // 上一塊是小標題：下面直接接，不空行
        for b in blocks {
            for chunk in NotionParser.render(b) {
                if count > 0, count + chunk.count > limit {
                    cut = true
                    break
                }
                if parts.isEmpty { parts.append(chunk) } else { parts.append((glue ? "\n" : "\n\n") + chunk) }
                count += chunk.count
                glue = NotionParser.isHeading(b)
            }
            if cut { break }
        }
        if cut { parts.append("\n\n（後面還有很長，看 Notion 原文）") }
        return Result(text: parts.joined(), images: p.images, missing: p.missing)
    }

    /// 方塊裡的字：標題＋內文
    static func compose(title: String, body: String) -> String {
        let t = title.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let head = "### " + (t.isEmpty ? "（沒有標題）" : t)
        let b = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return b.isEmpty ? head : head + "\n" + b
    }

    /// 內文開頭就是標題自己（小標題那一行）：拿掉，不然標題會出現兩次
    static func withoutTitle(_ body: String, title: String) -> String {
        let t = title.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let end = body.firstIndex(of: "\n") ?? body.endIndex
        let first = body[..<end]
        guard !t.isEmpty, first.hasPrefix("#"), first.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces) == t else { return body }
        return body[end...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 文字的指紋：存起來，之後比對原文有沒有真的改過
    static func stamp(_ text: String) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in text.utf8 {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01b3
        }
        return String(h, radix: 16)
    }

    /// 從欄位來的純文字（標題、選項）放進 Markdown：不要被當成公式、粗體
    static func plain(_ s: String) -> String {
        NotionParser.safe(s.components(separatedBy: .newlines).joined(separator: " "), cell: false)
    }
}

// MARK: - 讀

struct NotionParser {
    indirect enum Block: Equatable {
        case text(String)            // 一段字（行內格式已經換好，可能有換行）
        case heading(String)
        case list([Item])
        case quote([Block])
        case code(String)
        case math(String)
        case table([[String]])
        case rule
    }

    struct Item: Equatable {
        enum Mark: Equatable { case bullet, number(Int), todo(Bool) }
        var mark: Mark
        var text: String
        var children: [Block] = []
    }

    struct Element {
        var name: String
        var attrs: [String: String] = [:]
        var inner: [String] = []
    }

    var images = 0
    var missing = 0

    /// 自己佔一塊的標籤（v2 為主；v1 的舊寫法也認得，免得哪天混進來變成一堆原始碼）
    static let blockTags: Set<String> = [
        "p", "h1", "h2", "h3", "h4", "quote", "callout", "toggle", "ul", "ol", "li", "todo", "equation",
        "table", "columns", "column", "tabs", "tab", "synced-block", "synced-block-reference",
        "page", "database", "folder", "image", "video", "audio", "file", "pdf", "bookmark", "embed",
        "external_object_instance", "meeting-notes", "meeting-notes-section-notes", "meeting-notes-section-summary",
        "meeting-notes-section-transcript", "mail", "custom-block", "unknown", "table-of-contents",
        "details", "synced_block", "synced_block_reference", "table_of_contents", "empty-block",
    ]

    mutating func blocks(_ source: [String]) -> [Block] {
        var ls = source
        var out: [Block] = []
        func isStart(_ line: String) -> Bool { Self.startsBlock(line) }
        var i = 0
        while i < ls.count {
            let t = ls[i].trimmingCharacters(in: .whitespaces)
            if t.isEmpty { i += 1; continue }
            // 程式碼
            if let fence = Self.fence(t) {
                let pad = Self.indent(ls[i])
                var code: [String] = []
                i += 1
                while i < ls.count, !Self.closes(ls[i], fence) {
                    code.append(Self.dedent(ls[i], pad))
                    i += 1
                }
                i += 1
                out.append(.code(code.joined(separator: "\n")))
                continue
            }
            // 獨立公式
            if t.hasPrefix("$$") {
                var body = String(t.dropFirst(2))
                i += 1
                if body.hasSuffix("$$") {
                    body.removeLast(2)
                } else {
                    while i < ls.count {
                        let s = ls[i].trimmingCharacters(in: .whitespaces)
                        i += 1
                        if s.hasSuffix("$$") {
                            body += "\n" + s.dropLast(2)
                            break
                        }
                        body += "\n" + s
                    }
                }
                let m = Self.oneLineMath(body)
                if !m.isEmpty { out.append(.math(m)) }
                continue
            }
            // Notion 的標籤
            if t.hasPrefix("<"), let e = element(&ls, &i) {
                for b in convert(e) { Self.append(b, to: &out) }
                continue
            }
            // 小標題（內文裡的一律用小的，方塊的標題才是大的）
            if t.hasPrefix("#") {
                let hashes = t.prefix(while: { $0 == "#" }).count
                let rest = t.dropFirst(hashes)
                if hashes <= 6, rest.first == " " {
                    let h = oneLine(inline(String(rest).trimmingCharacters(in: .whitespaces)))
                    if !h.isEmpty { out.append(.heading(h)) }
                    i += 1
                    continue
                }
            }
            if Self.isRule(t) {
                out.append(.rule)
                i += 1
                continue
            }
            if t.hasPrefix(">") {
                var q: [String] = []
                while i < ls.count {
                    let s = ls[i].trimmingCharacters(in: .whitespaces)
                    if s.hasPrefix(">") {
                        let r = s.dropFirst()
                        q.append(String(r.first == " " ? r.dropFirst() : r))
                    } else if !s.isEmpty, !isStart(ls[i]) {
                        q.append(s)      // 緊接著的下一行也算同一段引用
                    } else {
                        break
                    }
                    i += 1
                }
                let inner = blocks(q)
                if !inner.isEmpty { out.append(.quote(inner)) }
                continue
            }
            if t.hasPrefix("|"), i + 1 < ls.count, Self.isTableRule(ls[i + 1]) {
                let n = Self.cells(ls[i + 1]).count
                var rows = [Self.cells(t, expect: n)]
                i += 2
                while i < ls.count {
                    let s = ls[i].trimmingCharacters(in: .whitespaces)
                    guard s.hasPrefix("|") else { break }
                    rows.append(Self.cells(s, expect: n))
                    i += 1
                }
                out.append(.table(rows.map { row in row.map { oneLine(inline($0, cell: true)) } }))
                continue
            }
            if Self.marker(ls[i]) != nil {
                let items = list(ls, &i)
                if !items.isEmpty { Self.append(.list(items), to: &out) }
                continue
            }
            // 一般一段
            var para: [String] = [t]
            i += 1
            while i < ls.count {
                let s = ls[i].trimmingCharacters(in: .whitespaces)
                if s.isEmpty || isStart(ls[i]) { break }
                para.append(s)
                i += 1
            }
            let text = inline(para.joined(separator: "\n")).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { out.append(.text(text)) }
        }
        return out
    }

    /// 同一種清單接在一起（中間不空一行）
    private static func append(_ b: Block, to out: inout [Block]) {
        if case .list(let more) = b, case .list(let have)? = out.last, numbered(have.last) == numbered(more.first) {
            out[out.count - 1] = .list(have + more)
        } else {
            out.append(b)
        }
    }

    private static func numbered(_ i: Item?) -> Bool {
        if case .number? = i?.mark { return true }
        return false
    }

    /// 這一行會不會開始新的一塊（一段字、引用讀到這裡要停）
    private static func startsBlock(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.isEmpty || fence(t) != nil || t.hasPrefix("$$") || t.hasPrefix(">") || isRule(t) || marker(line) != nil { return true }
        if t.hasPrefix("#"), let r = t.drop(while: { $0 == "#" }).first, r == " " { return true }
        if t.hasPrefix("<") {
            let c = Array(t)
            let k = c.count > 1 && c[1] == "/" ? 2 : 1
            let name = String(c[k...].prefix(while: { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })).lowercased()
            return blockTags.contains(name)
        }
        return false
    }

    // MARK: 一塊一塊的標籤

    /// 從這一行開始的一個標籤（到對應的結尾標籤）；不是自己佔一塊的標籤就 nil
    private mutating func element(_ ls: inout [String], _ i: inout Int) -> Element? {
        let c = Array(ls[i].trimmingCharacters(in: .whitespaces))
        if c.count > 1, c[1] == "/" {
            // 多出來的結尾標籤：拿掉，後面的字留著
            guard let tag = Self.tag(c, at: 0), Self.blockTags.contains(tag.name) || tag.name == "tr" || tag.name == "td" else { return nil }
            Self.leave(String(c[tag.end...]), &ls, &i)
            return Element(name: "")
        }
        guard let tag = Self.tag(c, at: 0), Self.blockTags.contains(tag.name) else { return nil }
        var e = Element(name: tag.name, attrs: tag.attrs)
        let rest = String(c[tag.end...])
        if tag.closed {
            Self.leave(rest, &ls, &i)
            return e
        }
        guard let found = Self.close(ls, from: i, first: rest, name: tag.name) else {
            // 找不到結尾：當作沒有這個標籤，裡面的東西照樣讀
            Self.leave(rest, &ls, &i)
            return Element(name: "")
        }
        e.inner = found.inner
        i = found.line
        Self.leave(found.after, &ls, &i)
        return e
    }

    /// 標籤後面還有字就留在這一行繼續讀，沒有就換下一行
    private static func leave(_ rest: String, _ ls: inout [String], _ i: inout Int) {
        if rest.trimmingCharacters(in: .whitespaces).isEmpty { i += 1 } else { ls[i] = rest }
    }

    /// 找對應的結尾標籤（裡面可以再包同樣的標籤；程式碼區塊裡的不算）
    private static func close(_ ls: [String], from start: Int, first: String, name: String) -> (inner: [String], line: Int, after: String)? {
        var depth = 1
        var inner: [String] = []
        var inFence: String?
        var k = start
        while k < ls.count {
            let line = k == start ? first : ls[k]
            let t = line.trimmingCharacters(in: .whitespaces)
            if let f = inFence {
                if closes(t, f) { inFence = nil }
                inner.append(line)
                k += 1
                continue
            }
            if let f = fence(t) {
                inFence = f
                inner.append(line)
                k += 1
                continue
            }
            let c = Array(line)
            var p = 0
            while p < c.count {
                if c[p] == "\\" { p += 2; continue }
                guard c[p] == "<", let tag = tag(c, at: p) else { p += 1; continue }
                if tag.name == "code", !tag.ending, !tag.closed {      // 行內程式碼裡面寫的標籤不算
                    p = find("</code>", c, from: tag.end).map { $0 + 7 } ?? tag.end
                    continue
                }
                if tag.name == name {
                    if tag.ending {
                        depth -= 1
                        if depth == 0 {
                            inner.append(String(c[..<p]))
                            return (trimEnds(inner), k, String(c[tag.end...]))
                        }
                    } else if !tag.closed {
                        depth += 1
                    }
                }
                p = tag.end
            }
            inner.append(line)
            k += 1
        }
        return nil
    }

    private static func trimEnds(_ ls: [String]) -> [String] {
        var a = ls[...]
        while let f = a.first, f.trimmingCharacters(in: .whitespaces).isEmpty { a = a.dropFirst() }
        while let l = a.last, l.trimmingCharacters(in: .whitespaces).isEmpty { a = a.dropLast() }
        return Array(a)
    }

    /// 標籤裡第一段是標題，空一行之後是底下的內容
    private static func split(_ inner: [String]) -> (title: [String], rest: [String]) {
        let end = inner.firstIndex { $0.trimmingCharacters(in: .whitespaces).isEmpty } ?? inner.count
        return (Array(inner[..<end]), Array(inner[end...]))
    }

    private mutating func titled(_ inner: [String]) -> (title: String, children: [Block]) {
        let (head, rest) = Self.split(inner)
        if let f = head.first, f.trimmingCharacters(in: .whitespaces).hasPrefix("<p"), let tag = Self.tag(Array(f.trimmingCharacters(in: .whitespaces)), at: 0), tag.name == "p", tag.closed {
            return ("", blocks(Array(head.dropFirst()) + rest))
        }
        // 標題那段其實是一塊別的東西（清單、公式…）：沒有標題，全部當內容
        if let f = head.first, Self.startsBlock(f) { return ("", blocks(inner)) }
        let title = inline(head.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n"))
        return (title.trimmingCharacters(in: .whitespacesAndNewlines), blocks(rest))
    }

    private mutating func convert(_ e: Element) -> [Block] {
        func caption() -> String { e.inner.joined(separator: " ").trimmingCharacters(in: .whitespaces) }
        switch e.name {
        case "h1", "h2", "h3", "h4":
            let h = oneLine(inline(e.inner.joined(separator: " ")))
            return h.isEmpty ? [] : [.heading(h)]
        case "quote", "callout":
            var inner = blocks(e.inner)
            if e.name == "callout", let icon = e.attrs["icon"], !icon.isEmpty, icon.count <= 3, !icon.allSatisfy(\.isASCII) {
                if case .text(let t)? = inner.first { inner[0] = .text(icon + " " + t) } else { inner.insert(.text(icon), at: 0) }
            }
            return inner.isEmpty ? [] : [.quote(inner)]
        case "toggle":
            let (title, children) = titled(e.inner)
            if title.isEmpty { return children }
            return [e.attrs["heading"] == nil ? .text("▸ " + title) : .heading(oneLine(title))] + children
        case "details":
            var inner = e.inner
            var title = ""
            if let f = inner.first?.trimmingCharacters(in: .whitespaces), f.hasPrefix("<summary>") {
                title = inline(f.replacingOccurrences(of: "<summary>", with: "").replacingOccurrences(of: "</summary>", with: ""))
                inner.removeFirst()
            }
            let children = blocks(inner.map { $0.hasPrefix("\t") ? String($0.dropFirst()) : $0 })
            return title.isEmpty ? children : [.text("▸ " + title)] + children
        case "tab":
            let (title, children) = titled(e.inner)
            return title.isEmpty ? children : [.heading(oneLine(title))] + children
        case "ul", "ol":
            var items: [Item] = []
            var ls = e.inner
            var i = 0
            while i < ls.count {
                if ls[i].trimmingCharacters(in: .whitespaces).isEmpty { i += 1; continue }
                guard let li = element(&ls, &i) else { i += 1; continue }
                guard li.name == "li" else { continue }
                let (title, children) = titled(li.inner)
                items.append(Item(mark: e.name == "ol" ? .number(items.count + 1) : .bullet, text: title, children: children))
            }
            return items.isEmpty ? [] : [.list(items)]
        case "li":
            let (title, children) = titled(e.inner)
            return [.list([Item(mark: .bullet, text: title, children: children)])]
        case "todo":
            let (title, children) = titled(e.inner)
            return [.list([Item(mark: .todo(e.attrs["checked"] == "true"), text: title, children: children)])]
        case "equation":
            let m = Self.oneLineMath(e.inner.joined(separator: "\n"))
            return m.isEmpty ? [] : [.math(m)]
        case "table":
            return table(e.inner)
        case "page", "folder":
            let name = oneLine(inline(caption()))
            return [.text("📄 " + Self.link(name.isEmpty ? "頁面" : name, e.attrs["url"] ?? ""))]
        case "database":
            let name = oneLine(inline(caption()))
            return [.text(name.isEmpty ? "〔資料庫〕" : "〔資料庫：\(name)〕")]
        case "image":
            images += 1
            let name = oneLine(inline(caption()))
            return name.isEmpty ? [] : [.text("〔圖：\(name)〕")]
        case "video", "audio", "file", "pdf":
            let kind = ["video": "影片", "audio": "錄音", "file": "檔案", "pdf": "PDF"][e.name] ?? "檔案"
            let name = oneLine(inline(caption()))
            return [.text(name.isEmpty ? "〔\(kind)〕" : "〔\(kind)：\(name)〕")]
        case "bookmark", "embed":
            let url = e.attrs["source"] ?? e.attrs["url"] ?? e.attrs["src"] ?? ""
            let name = oneLine(inline(caption()))
            return url.isEmpty && name.isEmpty ? [] : [.text(Self.link(name.isEmpty ? Self.host(url) : name, url))]
        case "external_object_instance":
            let name = oneLine(inline(caption()))
            return name.isEmpty ? [] : [.text("〔\(name)〕")]
        case "unknown", "custom-block":
            missing += 1
            return []
        case "table-of-contents", "table_of_contents", "empty-block", "meeting-notes-section-transcript":
            return []
        case "":
            return []
        default:                     // p、columns、column、tabs、synced-block、會議記錄…：裡面的東西照順序放
            return blocks(e.inner)
        }
    }

    /// 有顏色、有標題欄的表格（<table><tr><td>…）
    private mutating func table(_ inner: [String]) -> [Block] {
        let c = Array(inner.joined(separator: "\n"))
        var rows: [[String]] = []
        var p = 0
        while p < c.count {
            if c[p] == "\\" { p += 2; continue }
            guard c[p] == "<", let tag = Self.tag(c, at: p) else { p += 1; continue }
            if tag.name == "tr", !tag.ending { rows.append([]) }
            if tag.name == "td" || tag.name == "th", !tag.ending {
                if tag.closed {
                    if !rows.isEmpty { rows[rows.count - 1].append("") }
                    p = tag.end
                    continue
                }
                let end = Self.find("</" + tag.name + ">", c, from: tag.end) ?? c.count
                let cell = String(c[tag.end ..< end]).trimmingCharacters(in: .whitespacesAndNewlines)
                if rows.isEmpty { rows.append([]) }
                rows[rows.count - 1].append(oneLine(inline(cell, cell: true)))
                p = min(end + tag.name.count + 3, c.count)
                continue
            }
            p = tag.end
        }
        rows.removeAll { $0.isEmpty }
        return rows.isEmpty ? [] : [.table(rows)]
    }

    // MARK: 清單

    /// 行首的清單記號：縮排多少、內容從第幾個字開始、什麼記號
    private static func marker(_ line: String) -> (indent: Int, content: Int, mark: Item.Mark)? {
        let c = Array(line)
        var k = 0
        var ind = 0
        while k < c.count, c[k] == " " || c[k] == "\t" {
            ind += c[k] == "\t" ? 4 : 1
            k += 1
        }
        guard k < c.count else { return nil }
        if "-*+".contains(c[k]), k + 1 < c.count, c[k + 1] == " " {
            var p = k + 2
            if p + 2 < c.count, c[p] == "[", " xX".contains(c[p + 1]), c[p + 2] == "]", p + 3 == c.count || c[p + 3] == " " {
                let on = c[p + 1] != " "
                p = min(p + 4, c.count)
                return (ind, p, .todo(on))
            }
            return (ind, p, .bullet)
        }
        var d = k
        while d < c.count, c[d].isASCII, c[d].isNumber { d += 1 }
        if d > k, d - k <= 9, d + 1 < c.count, c[d] == "." || c[d] == ")", c[d + 1] == " " {
            return (ind, d + 2, .number(Int(String(c[k ..< d])) ?? 1))
        }
        return nil
    }

    private mutating func list(_ ls: [String], _ i: inout Int) -> [Item] {
        var items: [Item] = []
        guard let first = Self.marker(ls[i]) else { return [] }
        let base = first.indent
        while i < ls.count, let m = Self.marker(ls[i]), m.indent < base + 2, m.indent >= base {
            // 有編號的跟沒編號的不是同一個清單
            if let l = items.last, Self.numbered(l) != Self.numbered(Item(mark: m.mark, text: "")) { break }
            let line = Array(ls[i])
            var text = [m.content < line.count ? String(line[m.content...]).trimmingCharacters(in: .whitespaces) : ""]
            i += 1
            // 底下縮進去的都是這一項的（中間可以空行）
            var inner: [String] = []
            var blank = 0
            while i < ls.count {
                if ls[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    blank += 1
                    i += 1
                    continue
                }
                let ind = Self.indent(ls[i])
                if ind < base + 2 {
                    // 沒縮排、緊接著的下一行：同一段字換行
                    if blank == 0, inner.isEmpty, !Self.startsBlock(ls[i]) {
                        text.append(ls[i].trimmingCharacters(in: .whitespaces))
                        i += 1
                        continue
                    }
                    break
                }
                if blank == 0, inner.isEmpty, !Self.startsBlock(ls[i]) {
                    text.append(ls[i].trimmingCharacters(in: .whitespaces))
                    i += 1
                    continue
                }
                inner += Array(repeating: "", count: blank)
                blank = 0
                inner.append(Self.dedent(ls[i], base + 2))
                i += 1
            }
            var item = Item(mark: m.mark, text: inline(text.joined(separator: "\n")).trimmingCharacters(in: .whitespacesAndNewlines))
            if !inner.isEmpty { item.children = blocks(inner) }
            items.append(item)
            if blank > 0, i < ls.count {
                // 空一行之後還是同一種清單就接著讀
                guard let n = Self.marker(ls[i]), n.indent >= base, n.indent < base + 2 else { break }
            }
        }
        return items
    }

    // MARK: 一行裡面

    private struct Style: Equatable {
        var bold = false, italic = false, strike = false, under = false, mark = false
        var plain: Bool { self == Style() }
    }

    private struct Run {
        enum Kind { case text, solid, link }     // solid：公式、程式碼（原樣）；link：連結（不再套粗體之類的）
        var text: String
        var style: Style
        var kind: Kind
    }

    /// 讀一段字時的狀態
    private struct Line {
        var runs: [Run] = []
        var style = Style()
        var stack: [(String, Style)] = []
        var text = ""

        mutating func flush() {
            if !text.isEmpty { runs.append(Run(text: text, style: style, kind: .text)) }
            text = ""
        }

        mutating func put(_ s: String, _ kind: Run.Kind) {
            flush()
            if !s.isEmpty { runs.append(Run(text: s, style: style, kind: kind)) }
        }
    }

    /// 一段字裡的格式。cell：表格裡（不能換行、不能有直線）
    mutating func inline(_ source: String, cell: Bool = false) -> String {
        let c = Array(cell ? source.replacingOccurrences(of: "\\|", with: "|") : source)
        var b = Line()
        var i = 0
        while i < c.count {
            let ch = c[i]
            if ch == "\\" {
                if i + 1 >= c.count { i += 1; continue }                  // 行尾的反斜線＝換行（後面沒字了就不用）
                let n = c[i + 1]
                if n == "\n" { b.text.append("\n"); i += 2; continue }
                if n.isASCII, n.isPunctuation || n.isSymbol { b.text.append(n); i += 2; continue }
                b.text.append(ch)
                i += 1
                continue
            }
            if ch == "&", let (s, end) = Self.entity(c, at: i) {
                b.text += s
                i = end
                continue
            }
            if ch == "`" {
                var n = 0
                while i + n < c.count, c[i + n] == "`" { n += 1 }
                if let end = Self.find(String(repeating: "`", count: n), c, from: i + n) {
                    b.put(Self.code(String(c[(i + n) ..< end]), cell: cell), .solid)
                    i = end + n
                    continue
                }
                b.text += String(repeating: "`", count: n)
                i += n
                continue
            }
            if ch == "$", let end = Self.mathEnd(c, from: i + 1) {
                b.put("$" + Self.oneLineMath(String(c[(i + 1) ..< end])) + "$", .solid)
                i = end + 1
                continue
            }
            if ch == "[" || (ch == "!" && i + 1 < c.count && c[i + 1] == "[") {
                let image = ch == "!"
                if let l = Self.linkParts(c, at: image ? i + 1 : i) {
                    if image {
                        images += 1
                        let name = oneLine(inline(l.label))
                        if !name.isEmpty { b.put("〔圖：\(name)〕", .link) }
                    } else {
                        let name = oneLine(inline(l.label, cell: cell))
                        b.put(Self.link(name.isEmpty ? Self.host(l.url) : name, l.url), .link)
                    }
                    i = l.end
                    continue
                }
                if !image, i + 1 < c.count, c[i + 1] == "^", let end = Self.find("]", c, from: i + 2) {      // [^網址] 引用出處：不帶
                    i = end + 1
                    continue
                }
            }
            if ch == "<", let tag = Self.tag(c, at: i), inlineTag(tag, c, &i, &b, cell: cell) { continue }
            // v1 的寫法（**粗體**、*斜體*、~~刪除~~）：v2 不會這樣給，貼進來的才有
            if ch == "*" || ch == "~", let (n, end) = Self.pair(c, at: i) {
                b.flush()
                let old = b.style
                if ch == "~" { b.style.strike = true } else if n == 2 { b.style.bold = true } else { b.style.italic = true }
                b.put(inline(String(c[(i + n) ..< end]), cell: cell), .solid)
                b.style = old
                i = end + n
                continue
            }
            b.text.append(ch)
            i += 1
        }
        b.flush()
        return Self.assemble(b.runs, cell: cell)
    }

    /// 行內的標籤；處理掉了就回傳 true（i 移到後面）
    private mutating func inlineTag(_ tag: Tag, _ c: [Character], _ i: inout Int, _ b: inout Line, cell: Bool) -> Bool {
        func label() -> String {
            guard !tag.closed, let end = Self.find("</" + tag.name + ">", c, from: tag.end) else {
                i = tag.end
                return ""
            }
            i = end + tag.name.count + 3
            return String(c[tag.end ..< end])
        }
        switch tag.name {
        case "b", "strong", "i", "em", "s", "del", "u", "span":
            b.flush()
            if tag.ending {
                if let k = b.stack.lastIndex(where: { $0.0 == tag.name }) {
                    b.style = b.stack[k].1
                    b.stack.removeSubrange(k...)
                }
            } else if !tag.closed {
                b.stack.append((tag.name, b.style))
                switch tag.name {
                case "b", "strong": b.style.bold = true
                case "i", "em": b.style.italic = true
                case "s", "del": b.style.strike = true
                case "u": b.style.under = true
                default:
                    if tag.attrs["color"]?.hasSuffix("_bg") == true || tag.attrs["color"]?.hasSuffix("_background") == true { b.style.mark = true }
                    if tag.attrs["underline"] == "true" { b.style.under = true }
                }
            }
            i = tag.end
            return true
        case "code":
            if tag.ending { i = tag.end; return true }
            b.put(Self.code(label(), cell: cell), .solid)
            return true
        case "equation":
            if tag.ending { i = tag.end; return true }
            let m = Self.oneLineMath(label())
            if !m.isEmpty { b.put("$" + m + "$", .solid) }
            return true
        case "br":
            b.text.append(cell ? " " : "\n")
            i = tag.end
            return true
        case "mention", "mention-user", "mention-page", "mention-database", "mention-data-source", "mention-agent":
            if tag.ending { i = tag.end; return true }
            let url = tag.attrs["url"] ?? ""
            let name = Self.decoded(label()).trimmingCharacters(in: .whitespacesAndNewlines)
            if url.hasPrefix("user://") || tag.name == "mention-user" {
                b.put(Self.safe(name.isEmpty ? "@成員" : (name.hasPrefix("@") ? name : "@" + name), cell: cell), .link)
            } else if url.hasPrefix("http") {
                b.put(Self.link(Self.safe(name.isEmpty ? "頁面" : name, cell: cell), url), .link)
            } else if !name.isEmpty {
                b.put(Self.safe(name, cell: cell), .link)
            }
            return true
        case "date", "mention-date":
            if tag.ending { i = tag.end; return true }
            b.put(Self.date(tag.attrs), .link)
            _ = label()
            return true
        case "link-preview":
            let url = tag.attrs["url"] ?? tag.attrs["source"] ?? ""
            if !url.isEmpty { b.put(Self.link(Self.host(url), url), .link) }
            _ = label()
            return true
        case "unknown":
            missing += 1
            _ = label()
            return true
        case "image":
            images += 1
            let name = oneLine(inline(label()))
            if !name.isEmpty { b.put("〔圖：\(name)〕", .link) }
            return true
        default:
            guard Self.blockTags.contains(tag.name) else { return false }     // 不認得的當一般的字
            i = tag.end                                                        // 認得的：標籤拿掉、裡面的字留著
            return true
        }
    }

    // MARK: 零件

    struct Tag {
        var name: String
        var attrs: [String: String]
        var ending: Bool             // </…>
        var closed: Bool             // <… />
        var end: Int                 // 標籤後面第一個字
    }

    /// 從 c[i]（一定是 <）讀一個標籤；不像標籤就 nil
    static func tag(_ c: [Character], at i: Int) -> Tag? {
        var p = i + 1
        guard p < c.count else { return nil }
        let ending = c[p] == "/"
        if ending { p += 1 }
        let s = p
        while p < c.count, c[p].isASCII, c[p].isLetter || c[p].isNumber || c[p] == "-" || c[p] == "_" { p += 1 }
        guard p > s, c[s].isLetter else { return nil }
        let name = String(c[s ..< p]).lowercased()
        guard p < c.count, c[p] == ">" || c[p] == "/" || c[p] == " " || c[p] == "\n" || c[p] == "\t" else { return nil }
        var attrs: [String: String] = [:]
        while p < c.count {
            while p < c.count, c[p] == " " || c[p] == "\n" || c[p] == "\t" { p += 1 }
            guard p < c.count else { return nil }
            if c[p] == ">" { return Tag(name: name, attrs: attrs, ending: ending, closed: false, end: p + 1) }
            if c[p] == "/" {
                guard p + 1 < c.count, c[p + 1] == ">" else { return nil }
                return Tag(name: name, attrs: attrs, ending: ending, closed: true, end: p + 2)
            }
            let k = p
            while p < c.count, c[p].isASCII, c[p].isLetter || c[p].isNumber || c[p] == "-" || c[p] == "_" || c[p] == ":" { p += 1 }
            guard p > k else { return nil }
            let key = String(c[k ..< p]).lowercased()
            guard p < c.count, c[p] == "=" else { attrs[key] = ""; continue }
            p += 1
            guard p < c.count else { return nil }
            if c[p] == "\"" || c[p] == "'" {
                let quote = c[p]
                let v = p + 1
                p = v
                while p < c.count, c[p] != quote { p += 1 }
                guard p < c.count else { return nil }
                attrs[key] = decoded(String(c[v ..< p]))
                p += 1
            } else {
                let v = p
                while p < c.count, c[p] != " ", c[p] != ">", c[p] != "\n" { p += 1 }
                attrs[key] = decoded(String(c[v ..< p]))
            }
        }
        return nil
    }

    static func find(_ s: String, _ c: [Character], from: Int) -> Int? {
        let t = Array(s)
        guard from >= 0, !t.isEmpty, from + t.count <= c.count else { return nil }
        var i = from
        while i + t.count <= c.count {
            if c[i] == t[0], c[i ..< i + t.count].elementsEqual(t) { return i }
            i += 1
        }
        return nil
    }

    /// 行內公式的另一個 $：同一段裡、裡面不能是空的；「$5 和 $10」這種不算
    private static func mathEnd(_ c: [Character], from: Int) -> Int? {
        guard from < c.count, c[from] != "$" else { return nil }
        var i = from
        while i < c.count {
            if c[i] == "\\" { i += 2; continue }
            if c[i] == "$" {
                let s = c[from ..< i]
                guard let a = s.first, let b = s.last else { return nil }
                let tight = !a.isWhitespace && !b.isWhitespace
                let math = s.contains { "\\^_={}".contains($0) }
                let money = a.isNumber && i + 1 < c.count && c[i + 1].isNumber
                return (tight && !money) || math ? i : nil
            }
            i += 1
        }
        return nil
    }

    /// 公式換成一行（App 的引用、清單裡公式不能跨行）；LaTeX 的註解拿掉，不然後面全部被當成註解
    static func oneLineMath(_ s: String) -> String {
        s.components(separatedBy: "\n").map { line -> String in
            let c = Array(line)
            var k = 0
            while k < c.count {
                if c[k] == "\\" { k += 2; continue }
                if c[k] == "%" { return String(c[..<k]) }
                k += 1
            }
            return line
        }
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
        .joined(separator: " ")
        .replacingOccurrences(of: "$$", with: "")
    }

    /// v1 的 **粗體**、*斜體*、~~刪除~~：找同一段裡的另一半（記號後面要緊接著字）
    private static func pair(_ c: [Character], at i: Int) -> (Int, Int)? {
        let ch = c[i]
        let n = i + 1 < c.count && c[i + 1] == ch ? 2 : 1
        if ch == "~", n < 2 { return nil }
        let from = i + n
        guard from < c.count, !c[from].isWhitespace, c[from] != ch else { return nil }
        var p = from
        while p < c.count, c[p] != "\n" {
            if c[p] == "\\" { p += 2; continue }
            if c[p] == ch {
                var k = 0
                while p + k < c.count, c[p + k] == ch { k += 1 }
                if k == n, !c[p - 1].isWhitespace { return (n, p) }
                p += k
                continue
            }
            p += 1
        }
        return nil
    }

    /// [字](網址)：從 [ 開始
    private static func linkParts(_ c: [Character], at i: Int) -> (label: String, url: String, end: Int)? {
        var depth = 0
        var p = i
        while p < c.count {
            if c[p] == "\\" { p += 2; continue }
            if c[p] == "[" { depth += 1 }
            if c[p] == "]" {
                depth -= 1
                if depth == 0 { break }
            }
            p += 1
        }
        guard p + 1 < c.count, c[p + 1] == "(" else { return nil }
        let label = String(c[(i + 1) ..< p])
        var q = p + 2
        let s = q
        if q < c.count, c[q] == "<" {
            guard let end = find(">", c, from: q), let close = find(")", c, from: end) else { return nil }
            return (label, String(c[(q + 1) ..< end]), close + 1)
        }
        var open = 1
        while q < c.count {
            if c[q] == "\\" { q += 2; continue }
            if c[q] == "(" { open += 1 }
            if c[q] == ")" {
                open -= 1
                if open == 0 { break }
            }
            if c[q] == "\n" { return nil }
            q += 1
        }
        guard q < c.count else { return nil }
        var url = String(c[s ..< q]).trimmingCharacters(in: .whitespaces)
        if let sp = url.firstIndex(of: " ") { url = String(url[..<sp]) }     // [字](網址 "說明")
        return (label, url.replacingOccurrences(of: "\\", with: ""), q + 1)
    }

    static func link(_ label: String, _ url: String) -> String {
        let l = label.replacingOccurrences(of: "[", with: "［").replacingOccurrences(of: "]", with: "］")
        let u = url.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29").replacingOccurrences(of: " ", with: "%20")
        return u.isEmpty ? l : "[\(l)](\(u))"
    }

    static func host(_ url: String) -> String {
        guard let h = URL(string: url)?.host(), !h.isEmpty else { return url.isEmpty ? "連結" : String(url.prefix(40)) }
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    private static func date(_ a: [String: String]) -> String {
        func one(_ d: String?, _ t: String?) -> String? {
            guard let d, !d.isEmpty else { return nil }
            let day = d.replacingOccurrences(of: "-", with: "/")
            guard let t, !t.isEmpty else { return day }
            return day + " " + t
        }
        let from = one(a["start"], a["start-time"] ?? a["starttime"])
        let to = one(a["end"], a["end-time"] ?? a["endtime"])
        return [from, to].compactMap { $0 }.joined(separator: " ～ ")
    }

    private static func code(_ s: String, cell: Bool) -> String {
        let t = s.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "`", with: "ˋ")
        let u = cell ? t.replacingOccurrences(of: "|", with: "｜") : t
        return u.trimmingCharacters(in: .whitespaces).isEmpty ? u : "`" + u + "`"
    }

    private static let entities: [(String, String)] = [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " "), ("&amp;", "&")]

    private static func entity(_ c: [Character], at i: Int) -> (String, Int)? {
        for (k, v) in entities where i + k.count <= c.count && String(c[i ..< i + k.count]) == k { return (v, i + k.count) }
        return nil
    }

    static func decoded(_ s: String) -> String {
        guard s.contains("&") else { return s }
        return entities.reduce(s) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    /// 純文字放進 App 的 Markdown：錢的符號不要被當成公式、兩個星號不要變成斜體…（沒有跳脫寫法，塞一個看不見的字隔開）
    static func safe(_ s: String, cell: Bool) -> String {
        var t = s.replacingOccurrences(of: "$", with: "＄")
        if cell { t = t.replacingOccurrences(of: "|", with: "｜") }
        for m in ["**", "__", "~~", "==", "++"] where t.components(separatedBy: m).count > 2 {
            t = t.replacingOccurrences(of: m, with: String(m.first!) + "\u{2060}" + String(m.last!))
        }
        if t.filter({ $0 == "*" }).count > 1 {
            var u = ""
            var prev: Character?
            for ch in t {
                if prev == "*", !ch.isWhitespace, ch != "\u{2060}" { u.append("\u{FEFF}") }
                u.append(ch)
                prev = ch
            }
            t = u
        }
        if t.filter({ $0 == "`" }).count > 1 { t = t.replacingOccurrences(of: "`", with: "ˋ") }
        return t
    }

    /// 一段一段接起來：同樣的樣式併在一起，記號緊貼著字、不跨行
    private static func assemble(_ runs: [Run], cell: Bool) -> String {
        var merged: [Run] = []
        for r in runs {
            var one = r
            if r.kind == .text { one.text = safe(r.text, cell: cell) }
            if let last = merged.last, last.style == one.style, last.kind != .link, one.kind != .link {
                merged[merged.count - 1].text += one.text
                if one.kind == .text { merged[merged.count - 1].kind = .text }
            } else {
                merged.append(one)
            }
        }
        var out = ""
        for r in merged {
            if r.style.plain || r.kind == .link {
                out += r.text
                continue
            }
            let lines = r.text.components(separatedBy: "\n").map { line -> String in
                let core = line.trimmingCharacters(in: .whitespaces)
                guard !core.isEmpty else { return line }
                let head = line.prefix(while: { $0 == " " || $0 == "\t" })
                let tail = line.reversed().prefix(while: { $0 == " " || $0 == "\t" })
                var t = core
                if r.style.italic { t = "*" + t + "*" }
                if r.style.bold { t = "**" + t + "**" }
                if r.style.strike { t = "~~" + t + "~~" }
                if r.style.under { t = "++" + t + "++" }
                if r.style.mark { t = "==" + t + "==" }
                return head + t + String(tail.reversed())
            }
            out += lines.joined(separator: "\n")
        }
        return out
    }

    /// 資料庫的文字欄位（rich_text：一段一段的 JSON）→ 方塊的 Markdown。
    /// 粗體、斜體、底線、刪除線、螢光底色、程式碼、連結、公式都帶；空行最多留一行
    static func prose(_ items: [[String: Any]]) -> String {
        var runs: [Run] = []
        for item in items {
            let look = item["annotations"] as? [String: Any] ?? [:]
            func on(_ key: String) -> Bool { look[key] as? Bool == true }
            let color = look["color"] as? String ?? ""
            let style = Style(bold: on("bold"), italic: on("italic"), strike: on("strikethrough"), under: on("underline"),
                              mark: color.hasSuffix("_background") || color.hasSuffix("_bg"))
            let text = item["plain_text"] as? String ?? ""
            if item["type"] as? String == "equation", let e = (item["equation"] as? [String: Any])?["expression"] as? String {
                let m = oneLineMath(e)
                if !m.isEmpty { runs.append(Run(text: "$" + m + "$", style: style, kind: .solid)) }
            } else if on("code") {
                runs.append(Run(text: code(text, cell: false), style: style, kind: .solid))
            } else if let url = item["href"] as? String, !url.isEmpty {
                let name = safe(text.components(separatedBy: .newlines).joined(separator: " "), cell: false)
                runs.append(Run(text: link(name.isEmpty ? host(url) : name, url.hasPrefix("/") ? "https://www.notion.so" + url : url), style: style, kind: .link))
            } else if !text.isEmpty {
                runs.append(Run(text: text, style: style, kind: .text))
            }
        }
        var out: [String] = []
        for line in assemble(runs, cell: false).components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if out.last?.isEmpty == false { out.append("") }
            } else {
                out.append(line)
            }
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func oneLine(_ s: String) -> String {
        s.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func fence(_ t: String) -> String? {
        for ch in ["`", "~"] {
            let n = t.prefix(while: { String($0) == ch }).count
            if n >= 3 {
                if ch == "`", t.dropFirst(n).contains("`") { return nil }      // ```x``` 是一行裡的
                return String(repeating: ch, count: n)
            }
        }
        return nil
    }

    private static func closes(_ line: String, _ fence: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard let f = fence.first, t.hasPrefix(fence) else { return false }
        return t.allSatisfy { $0 == f }
    }

    private static func isRule(_ t: String) -> Bool {
        guard t.count >= 3, let f = t.first, f == "-" || f == "*" || f == "_" else { return false }
        return t.allSatisfy { $0 == f }
    }

    private static func isTableRule(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("-"), t.contains("|") else { return false }
        return t.allSatisfy { "|-: ".contains($0) }
    }

    /// 表格的一列（\| 是格子裡的直線，不是分隔）。比該有的格數多：公式裡有沒跳脫的直線（|ψ|²），$…$ 裡面的不算分隔再切一次
    private static func cells(_ line: String, expect: Int? = nil, math: Bool = false) -> [String] {
        var out: [String] = []
        var one = ""
        var prev: Character = " "
        var inside = false
        for ch in line {
            if math, ch == "$", prev != "\\" { inside.toggle() }
            if ch == "|", prev != "\\", !inside {
                out.append(one)
                one = ""
            } else {
                one.append(ch)
            }
            prev = ch
        }
        if !one.trimmingCharacters(in: .whitespaces).isEmpty { out.append(one) }
        if !out.isEmpty, out[0].trimmingCharacters(in: .whitespaces).isEmpty { out.removeFirst() }
        if let expect, !math, out.count > expect {
            let again = cells(line, math: true)
            if again.count == expect { return again }
        }
        return out.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func indent(_ line: String) -> Int {
        var n = 0
        for ch in line {
            if ch == " " { n += 1 } else if ch == "\t" { n += 4 } else { break }
        }
        return n
    }

    private static func dedent(_ line: String, _ n: Int) -> String {
        var left = n
        var out = Substring(line)
        while left > 0, let f = out.first {
            if f == " " { left -= 1 } else if f == "\t" { left -= 4 } else { break }
            out = out.dropFirst()
        }
        return left < 0 ? String(repeating: " ", count: -left) + out : String(out)
    }

    // MARK: 寫

    static func isHeading(_ b: Block) -> Bool {
        if case .heading = b { return true }
        return false
    }

    /// 一塊變成幾段字（清單裡夾著表格、程式碼時會拆成好幾段）
    static func render(_ b: Block) -> [String] {
        switch b {
        case .text(let t): return [t]
        case .heading(let t): return ["#### " + t]
        case .math(let m): return ["$$" + m + "$$"]
        case .rule: return ["---"]
        case .code(let s):
            let body = s.components(separatedBy: "\n").map { $0.hasPrefix("```") ? " " + $0 : $0 }.joined(separator: "\n")
            return ["```\n" + body + "\n```"]
        case .table(let rows):
            let n = rows.map(\.count).max() ?? 0
            guard n > 0 else { return [] }
            func line(_ r: [String]) -> String { "| " + (0 ..< n).map { $0 < r.count && !r[$0].isEmpty ? r[$0] : " " }.joined(separator: " | ") + " |" }
            return [([line(rows[0]), "|" + String(repeating: " --- |", count: n)] + rows.dropFirst().map(line)).joined(separator: "\n")]
        case .quote(let inner):
            var lines: [String] = []
            var glue = true
            for x in inner {
                for chunk in render(x) {
                    if !glue { lines.append("") }
                    lines += chunk.components(separatedBy: "\n")
                    glue = isHeading(x)
                }
            }
            return [lines.map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")]
        case .list(let items):
            var chunks: [String] = []
            var lines: [String] = []
            list(items, indent: "", lines: &lines, chunks: &chunks)
            if !lines.isEmpty { chunks.append(lines.joined(separator: "\n")) }
            return chunks
        }
    }

    private static func list(_ items: [Item], indent: String, lines: inout [String], chunks: inout [String]) {
        for item in items {
            let mark: String
            switch item.mark {
            case .bullet: mark = "- "
            case .number(let n): mark = "\(n). "
            case .todo(let on): mark = on ? "- [x] " : "- [ ] "
            }
            let text = item.text.isEmpty ? [" "] : item.text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            lines.append(indent + mark + (text.first ?? " "))
            let deeper = indent + "  "
            for t in text.dropFirst() { lines.append(deeper + t.trimmingCharacters(in: .whitespaces)) }
            for child in item.children {
                switch child {
                case .list(let more):
                    list(more, indent: indent + (numbered(item) ? "   " : "  "), lines: &lines, chunks: &chunks)
                case .code, .table:                    // App 的清單裡放不下表格、程式碼：清單在這裡斷開，自己一塊
                    if !lines.isEmpty { chunks.append(lines.joined(separator: "\n")) }
                    lines = []
                    chunks += render(child)
                case .rule:
                    break
                case .heading(let t):
                    lines.append(deeper + "**" + t.replacingOccurrences(of: "*", with: "") + "**")
                case .quote, .text, .math:
                    for chunk in render(child) {
                        for s in chunk.components(separatedBy: "\n") {
                            let t = s.trimmingCharacters(in: CharacterSet(charactersIn: "> ").union(.whitespaces))
                            if !t.isEmpty { lines.append(deeper + t) }
                        }
                    }
                }
            }
        }
    }
}
