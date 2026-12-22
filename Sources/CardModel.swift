import Foundation

// CardModel.swift：概念卡的純資料（雛形；設計寫在 docs/概念卡設計.md）
// 檔案格式（檔頭＋md）、把內文切成一塊一塊、行內格式、白板上的記法。
// 只用 Foundation，本機可以單獨編譯測試（tools/cardtest.sh）

/// 一張概念卡＝一個 .md 檔
struct NoteCard: Identifiable, Hashable, Sendable {
    var id = UUID()
    var title = ""
    var tags: [String] = []
    var created = NoteCard.now()
    var modified = NoteCard.now()
    var body = ""                        // 標題下面的 md（不含「# 標題」那一行）
    var file = ""                        // 檔名（含 .md）
    var deleted: Date?                   // 有值：在最近刪除裡
    var level: Int?                      // 複習：記得幾次了（0＝不熟）
    var reviewed: Date?                  // 複習：上次什麼時候看
    var extra: [String] = []             // 檔頭裡不認得的行，原樣寫回去

    /// 現在（到秒：檔頭也只寫到秒，存檔再讀回來才會一模一樣）
    static func now() -> Date { Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)) }

    var shownTitle: String { title.isEmpty ? "沒有標題" : title }

    /// 預設的檔名（不含重複編號）
    static func fileStem(_ title: String) -> String {
        var t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        for (a, b) in [("/", "／"), (":", "："), ("\\", "＼"), ("?", "？"), ("*", "＊"), ("\"", "＂"), ("<", "＜"), (">", "＞"), ("|", "｜"),
                       ("\n", " "), ("$", "")] {
            t = t.replacingOccurrences(of: a, with: b)
        }
        while t.hasPrefix(".") { t = String(t.dropFirst()) }
        t = String(t.prefix(80)).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "未命名卡片" : t
    }

    // MARK: 檔案內容

    func fileText() -> String {
        var out = ["---", "id: " + id.uuidString]
        out.append("tags: [" + tags.map(Self.yamlQuoted).joined(separator: ", ") + "]")
        out.append("created: " + created.formatted(.iso8601))
        out.append("modified: " + modified.formatted(.iso8601))
        if let d = deleted { out.append("deleted: " + d.formatted(.iso8601)) }
        if let l = level { out.append("review_level: \(l)") }
        if let r = reviewed { out.append("reviewed: " + r.formatted(.iso8601)) }
        out += extra
        out.append("---")
        out.append("")
        out.append("# " + title)
        let b = body.trimmingCharacters(in: .newlines)
        if !b.isEmpty { out += ["", b] }
        return out.joined(separator: "\n") + "\n"
    }

    /// 讀一個 .md 檔。沒有檔頭的也收（hadID＝檔案裡本來就有編號）
    static func parse(_ raw: String, file: String, fileDate: Date) -> (card: NoteCard, hadID: Bool) {
        var card = NoteCard()
        card.file = file
        card.created = fileDate
        card.modified = fileDate
        var hadID = false
        var lines = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if let first = lines.first, first.hasPrefix("\u{FEFF}") { lines[0] = String(first.dropFirst()) }
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            var i = 1
            while i < end {
                let line = lines[i]
                i += 1
                guard let colon = line.firstIndex(of: ":"), !line.hasPrefix(" "), !line.hasPrefix("-"), !line.hasPrefix("#") else {
                    card.extra.append(line)
                    continue
                }
                let key = line[..<colon].trimmingCharacters(in: .whitespaces)
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                let date = { (try? Date(yamlUnquoted(value), strategy: .iso8601)) }
                switch key {
                case "id":
                    if let id = UUID(uuidString: yamlUnquoted(value)) { card.id = id; hadID = true } else { card.extra.append(line) }
                case "tags":
                    if value.isEmpty {                                       // 一行一個的寫法：「- 標籤」
                        while i < end, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("- ") {
                            card.tags.append(yamlUnquoted(String(lines[i].trimmingCharacters(in: .whitespaces).dropFirst(2))))
                            i += 1
                        }
                    } else {
                        card.tags = yamlList(value)
                    }
                case "created": if let d = date() { card.created = d }
                case "modified": if let d = date() { card.modified = d }
                case "deleted": card.deleted = date()
                case "review_level": card.level = Int(value)
                case "reviewed": card.reviewed = date()
                default: card.extra.append(line)
                }
            }
            lines.removeSubrange(0 ... end)
        }
        var seen = Set<String>()
        card.tags = card.tags.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0).inserted }
        // 標題＝第一個非空白行是「# 」；不是的話用檔名
        if let k = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
           lines[k].hasPrefix("# ") || lines[k] == "#" {
            card.title = String(lines[k].dropFirst(1)).trimmingCharacters(in: .whitespaces)
            lines.removeSubrange(0 ... k)
        } else {
            card.title = (file as NSString).deletingPathExtension
        }
        card.body = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
        return (card, hadID)
    }

    private static func yamlQuoted(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: ",[]{}:#\"'&*!|>%@`")
        guard s.rangeOfCharacter(from: bad) != nil else { return s }
        return "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func yamlUnquoted(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.count >= 2, t.hasPrefix("\""), t.hasSuffix("\"") {
            return String(t.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
        }
        if t.count >= 2, t.hasPrefix("'"), t.hasSuffix("'") { return String(t.dropFirst().dropLast()) }
        return t
    }

    private static func yamlList(_ s: String) -> [String] {
        var t = s
        if t.hasPrefix("["), t.hasSuffix("]") { t = String(t.dropFirst().dropLast()) }
        var out: [String] = []
        var cur = ""
        var quote: Character?
        var escaped = false
        for c in t {
            if escaped { cur.append(c); escaped = false; continue }
            if c == "\\", quote == "\"" { cur.append(c); escaped = true; continue }
            if let q = quote { cur.append(c); if c == q { quote = nil }; continue }
            if c == "\"" || c == "'" { quote = c; cur.append(c); continue }
            if c == "," { out.append(yamlUnquoted(cur)); cur = ""; continue }
            cur.append(c)
        }
        out.append(yamlUnquoted(cur))
        return out.filter { !$0.isEmpty }
    }

    /// 搜尋：空白隔開的每個詞都要有（標題、標籤、內文）
    func matches(_ query: String) -> Bool {
        let words = query.lowercased().split(whereSeparator: { $0.isWhitespace })
        guard !words.isEmpty else { return true }
        let all = (title + "\n" + tags.joined(separator: "\n") + "\n" + body).lowercased()
        return words.allSatisfy { all.contains($0) }
    }
}

// MARK: - 切成一塊一塊

enum CardBlockKind: Hashable, Sendable {
    case paragraph, list, quote, code, math, table, rule
    case heading(Int)
    case image(path: String, alt: String)
    case sketch(path: String)
    case link(title: String, url: String)

    /// 不是字：點了不會進入打字
    var isObject: Bool {
        switch self {
        case .image, .sketch, .link, .rule: return true
        default: return false
        }
    }
}

enum CardText {
    /// 切塊。回傳每一塊的原文和它在原文裡從第幾個字（UTF-16）開始
    static func split(_ text: String) -> [(text: String, start: Int)] {
        let lines = text.components(separatedBy: "\n")
        var out: [(String, Int)] = []
        var cur: [String] = []
        var curStart = 0
        var curType = 0                    // 0 段落、1 條列、2 引用、3 表格
        var pos = 0
        func flush() {
            if !cur.isEmpty { out.append((cur.joined(separator: "\n"), curStart)) }
            cur = []
        }
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let start = pos
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            func eat(_ n: Int) -> String {
                let part = lines[i ..< i + n]
                pos += part.reduce(0) { $0 + $1.utf16.count + 1 }
                i += n
                return part.joined(separator: "\n")
            }
            if trimmed.isEmpty { flush(); _ = eat(1); continue }
            // 程式碼、獨立的式子：一直到收尾那一行
            if trimmed.hasPrefix("```") {
                flush()
                let end = lines[(i + 1)...].firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("```") } ?? lines.count - 1
                out.append((eat(end - i + 1), start))
                continue
            }
            if trimmed.hasPrefix("$$") || trimmed.hasPrefix("\\[") {
                let close = trimmed.hasPrefix("$$") ? "$$" : "\\]"
                if trimmed.count > 2, trimmed.dropFirst(2).contains(close) {
                    // 一行寫完；後面還接著字的當一般段落
                    if trimmed.hasSuffix(close) { flush(); out.append((eat(1), start)); continue }
                } else if let end = lines[(i + 1)...].firstIndex(where: { $0.contains(close) }) {
                    flush()
                    out.append((eat(end - i + 1), start))
                    continue
                } else {
                    flush()
                    out.append((eat(lines.count - i), start))              // 還沒打完：後面全部算進來
                    continue
                }
            }
            if headingLevel(line) != nil || isRule(line) || isObjectLine(trimmed) {
                flush()
                out.append((eat(1), start))
                continue
            }
            let type: Int
            if trimmed.hasPrefix("|") { type = 3 }
            else if trimmed.hasPrefix(">") { type = 2 }
            else if listMarker(line) != nil { type = 1 }
            else if curType == 1, !cur.isEmpty, line.hasPrefix("  ") { type = 1 }          // 條列裡縮排的續行
            else { type = 0 }
            if type != curType { flush() }
            curType = type
            if cur.isEmpty { curStart = start }
            cur.append(eat(1))
        }
        flush()
        return out
    }

    static func blocks(_ text: String) -> [String] { split(text).map { $0.text } }

    static func join(_ blocks: [String]) -> String {
        blocks.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n\n")
    }

    static func kind(_ block: String) -> CardBlockKind {
        let t = block.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("```") { return .code }
        if let n = headingLevel(t) { return .heading(n) }
        if isRule(t) { return .rule }
        if !t.contains("\n") {
            if let (alt, path) = imageLine(t) {
                return (path as NSString).lastPathComponent.hasPrefix("sketch-") ? .sketch(path: path) : .image(path: path, alt: alt)
            }
            if let (title, url) = linkLine(t) { return .link(title: title, url: url) }
        }
        if (t.hasPrefix("$$") && t.count > 4 && t.hasSuffix("$$") && !t.dropFirst(2).dropLast(2).contains("$$"))
            || (t.hasPrefix("\\[") && t.hasSuffix("\\]")) { return .math }
        if t.hasPrefix("|") { return .table }
        if t.hasPrefix(">") { return .quote }
        if listMarker(block) != nil { return .list }
        return .paragraph
    }

    /// # 的層數（1～6）；不是標題回 nil
    static func headingLevel(_ line: String) -> Int? {
        let n = line.prefix(while: { $0 == "#" }).count
        guard (1 ... 6).contains(n) else { return nil }
        let rest = line.dropFirst(n)
        return rest.first == " " ? n : nil
    }

    static func isRule(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.count >= 3, let c = t.first, "-*_".contains(c) else { return false }
        return t.allSatisfy { $0 == c }
    }

    static func isObjectLine(_ t: String) -> Bool { imageLine(t) != nil || linkLine(t) != nil }

    /// 整行就是一張圖：![說明](路徑)
    static func imageLine(_ t: String) -> (alt: String, path: String)? {
        guard t.hasPrefix("!["), t.hasSuffix(")"), let mid = t.range(of: "](") else { return nil }
        let path = String(t[mid.upperBound...].dropLast())
        guard !path.isEmpty, !path.contains("](") else { return nil }
        return (String(t[t.index(t.startIndex, offsetBy: 2) ..< mid.lowerBound]), path)
    }

    /// 整行就是一個連結：[標題](網址)
    static func linkLine(_ t: String) -> (title: String, url: String)? {
        guard t.hasPrefix("["), !t.hasPrefix("[["), t.hasSuffix(")"), let mid = t.range(of: "](") else { return nil }
        let title = String(t[t.index(after: t.startIndex) ..< mid.lowerBound])
        let url = String(t[mid.upperBound...].dropLast())
        guard !title.isEmpty, !title.contains("]"), url.contains(":"), !url.contains(")"), !url.contains(" ") else { return nil }
        return (title, url)
    }

    /// 條列的開頭：縮排、記號（「-」「1.」…，待辦的 [ ] 也算在記號裡）、內容從第幾個字開始
    static func listMarker(_ line: String) -> (indent: Int, marker: String, content: Int)? {
        let first = line.prefix(while: { $0 != "\n" })
        let space = first.prefix(while: { $0 == " " || $0 == "\t" })
        let rest = first.dropFirst(space.count)
        var marker = ""
        if let c = rest.first, "-*+".contains(c) {
            marker = String(c)
        } else {
            let digits = rest.prefix(while: { $0.isASCII && $0.isNumber })
            guard !digits.isEmpty, digits.count <= 4, let dot = rest.dropFirst(digits.count).first, dot == "." || dot == ")" else { return nil }
            marker = String(digits) + String(dot)
        }
        let after = rest.dropFirst(marker.count)
        guard after.first == " " else { return nil }
        var content = space.count + marker.count + 1
        for box in ["[ ] ", "[x] ", "[X] "] where after.dropFirst().hasPrefix(box) {
            marker += " " + box.trimmingCharacters(in: .whitespaces)
            content += box.count
        }
        let indent = space.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        return (indent, marker, content)
    }

    /// 按 Return 之後新的一行開頭要放什麼（條列、引用接著下一項）；nil：不接
    static func continuation(of line: String) -> String? {
        if let m = listMarker(line) {
            let space = String(line.prefix(while: { $0 == " " || $0 == "\t" }))
            var mark = m.marker
            var box = ""
            if let r = mark.range(of: " [") { box = "[ ] "; mark = String(mark[..<r.lowerBound]) }
            if let n = Int(mark.dropLast()), let tail = mark.last { mark = "\(n + 1)" + String(tail) }
            return space + mark + " " + box
        }
        if line.trimmingCharacters(in: .whitespaces).hasPrefix(">") { return "> " }
        return nil
    }

    /// 這一行除了開頭的記號以外是空的（再按一次 Return 就結束條列）
    static func isEmptyItem(_ line: String) -> Bool {
        if let m = listMarker(line) { return line.dropFirst(m.content).allSatisfy { $0 == " " } }
        return line.trimmingCharacters(in: .whitespaces) == ">"
    }

    /// 有沒有數學式
    static func hasMath(_ t: String) -> Bool {
        if t.contains("\\(") || t.contains("\\[") || t.contains("\\begin{") { return true }
        guard let a = t.firstIndex(of: "$") else { return false }
        return t[t.index(after: a)...].contains("$")
    }

    /// 要用網頁排版的（數學式、表格）；其他用系統的字畫
    static func needsWeb(_ block: String, _ kind: CardBlockKind) -> Bool {
        switch kind {
        case .math, .table: return true
        case .paragraph, .list, .quote, .heading: return hasMath(block)
        default: return false
        }
    }

    /// 一段文字變成卡片：第一行是標題（# 開頭、或自己一行的短句），其他是內文。只有一段長的：標題留空
    static func titleAndBody(_ text: String) -> (title: String, body: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var lines = t.components(separatedBy: "\n")
        guard var first = lines.first else { return ("", "") }
        let level = headingLevel(first)
        if let n = level { first = String(first.dropFirst(n + 1)) }
        else if listMarker(first) != nil || first.count > 40 || first.hasPrefix("$$") || first.hasPrefix("|") || first.hasPrefix(">") || first.hasPrefix("```") { return ("", t) }
        lines.removeFirst()
        let title = runs(first).map { $0.text }.joined().trimmingCharacters(in: .whitespaces)
        return (title, lines.joined(separator: "\n").trimmingCharacters(in: .newlines))
    }

    // MARK: 行內格式

    struct Style: OptionSet, Hashable, Sendable {
        let rawValue: Int
        static let bold = Style(rawValue: 1), italic = Style(rawValue: 2), strike = Style(rawValue: 4)
        static let mark = Style(rawValue: 8), underline = Style(rawValue: 16), code = Style(rawValue: 32), link = Style(rawValue: 64)
        static let syntax = Style(rawValue: 128)          // 記號本身（編輯時變淡）
    }

    struct Run: Hashable, Sendable {
        var text: String
        var style: Style
    }

    private static let pairs: [(String, Style)] = [("**", .bold), ("__", .bold), ("==", .mark), ("++", .underline), ("~~", .strike), ("*", .italic)]

    /// keepSyntax：編輯時用，記號留著、標成 .syntax（所有段接起來＝原文）
    static func runs(_ text: String, keepSyntax: Bool = false) -> [Run] {
        var out: [Run] = []
        func add(_ s: String, _ style: Style) {
            guard !s.isEmpty else { return }
            if let last = out.last, last.style == style { out[out.count - 1].text += s } else { out.append(Run(text: s, style: style)) }
        }
        func walk(_ chars: ArraySlice<Character>, _ style: Style) {
            var i = chars.startIndex
            var plain = ""
            func flush() { add(plain, style); plain = "" }
            func find(_ token: [Character], from: Int) -> Int? {
                var k = from
                while k + token.count <= chars.endIndex {
                    if chars[k] == "\n", token.count == 1 { return nil }
                    if Array(chars[k ..< k + token.count]) == token { return k }
                    k += 1
                }
                return nil
            }
            scan: while i < chars.endIndex {
                let c = chars[i]
                if c == "\\", i + 1 < chars.endIndex, "*_=+~`[]$\\#".contains(chars[i + 1]) {
                    if keepSyntax { flush(); add("\\", style.union(.syntax)) }
                    plain.append(chars[i + 1])
                    i += 2
                    continue
                }
                if c == "`", let e = find(["`"], from: i + 1), e > i + 1 {
                    flush()
                    if keepSyntax { add("`", style.union(.syntax)) }
                    add(String(chars[i + 1 ..< e]), style.union(.code))
                    if keepSyntax { add("`", style.union(.syntax)) }
                    i = e + 1
                    continue
                }
                if c == "$", let e = find(["$"], from: i + 1) {            // 式子裡的記號不是格式
                    plain += String(chars[i ... e])
                    i = e + 1
                    continue
                }
                if c == "[", let mid = find(["]", "("], from: i + 1), mid > i + 1, let e = find([")"], from: mid + 2), e > mid + 2 {
                    flush()
                    if keepSyntax { add("[", style.union(.syntax)) }
                    walk(chars[i + 1 ..< mid], style.union(.link))
                    if keepSyntax { add(String(chars[mid ... e]), style.union(.syntax)) }
                    i = e + 1
                    continue
                }
                for (token, s) in pairs where c == token.first && !style.contains(s) {
                    let t = Array(token)
                    guard i + t.count < chars.endIndex, Array(chars[i ..< i + t.count]) == t, !chars[i + t.count].isWhitespace,
                          let e = find(t, from: i + t.count + (t.count == 1 ? 1 : 0)), e > i + t.count, !chars[e - 1].isWhitespace else { continue }
                    flush()
                    if keepSyntax { add(token, style.union(.syntax)) }
                    walk(chars[i + t.count ..< e], style.union(s))
                    if keepSyntax { add(token, style.union(.syntax)) }
                    i = e + t.count
                    continue scan
                }
                plain.append(c)
                i += 1
            }
            flush()
        }
        walk(ArraySlice(Array(text)), [])
        return out
    }

    /// 拿掉所有記號的純文字（清單的摘要用）
    static func plain(_ body: String, limit: Int = 200) -> String {
        var out = ""
        for b in blocks(body) {
            switch kind(b) {
            case .image, .sketch, .rule, .code, .table, .math: continue
            case .link(let title, _): out += title + " "
            case .heading(let n): out += runs(String(b.dropFirst(n + 1))).map { $0.text }.joined() + " "
            default:
                for raw in b.components(separatedBy: "\n") {
                    let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: "> "))
                    let m = listMarker(raw)
                    let t = m.map { String(raw.dropFirst($0.content)) } ?? line
                    out += runs(t).map { $0.text }.joined() + " "
                }
            }
            if out.count > limit { break }
        }
        return String(out.prefix(limit)).trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - 白板上的記法

/// 白板上的一張卡片：寫在 ImageBox.url 裡（不加新欄位，舊版 App 讀寫過也不會掉）
struct CardPlace: Hashable, Sendable {
    static let prefix = "notecard:"
    var card: UUID
    var color = 0                        // 顏色（CardTheme.colors 的第幾個）
    var titleOnly = false
    var fixedHeight = false              // 使用者拉過高度：不跟著內容長
    var fullHeight: Double?              // 只露標題之前的高度
    var version = 0                      // 量高度時卡片是哪一版（NoteCard.version）：對得上就不用重量

    init(card: UUID) { self.card = card }

    init?(_ url: String?) {
        guard let url = url, url.hasPrefix(Self.prefix) else { return nil }
        let rest = url.dropFirst(Self.prefix.count)
        let parts = rest.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        guard let id = UUID(uuidString: String(parts[0])) else { return nil }
        card = id
        guard parts.count > 1 else { return }
        for p in parts[1].split(separator: "&") {
            let kv = p.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            let v = String(kv[1])
            switch kv[0] {
            case "c": color = Int(v) ?? 0
            case "t": titleOnly = v == "1"
            case "h": fixedHeight = v == "1"
            case "f": fullHeight = Double(v)
            case "v": version = Int(v) ?? 0
            default: break
            }
        }
    }

    var url: String {
        var p: [String] = []
        if color != 0 { p.append("c=\(color)") }
        if titleOnly { p.append("t=1") }
        if fixedHeight { p.append("h=1") }
        if let f = fullHeight { p.append("f=\(Int(f.rounded()))") }
        if version != 0 { p.append("v=\(version)") }
        return Self.prefix + card.uuidString + (p.isEmpty ? "" : "#" + p.joined(separator: "&"))
    }
}

/// 出處連結：notee://page/<筆記本>/<頁>
struct CardSource: Hashable, Sendable {
    var notebook: UUID
    var page: UUID
    var url: String { "notee://page/\(notebook.uuidString)/\(page.uuidString)" }

    init(notebook: UUID, page: UUID) { self.notebook = notebook; self.page = page }

    init?(_ url: String) {
        let head = "notee://page/"
        guard url.hasPrefix(head) else { return nil }
        let p = url.dropFirst(head.count).split(separator: "/")
        guard p.count == 2, let n = UUID(uuidString: String(p[0])), let g = UUID(uuidString: String(p[1])) else { return nil }
        notebook = n
        page = g
    }
}

extension NoteCard {
    /// 內容的指紋（標題＋內文）：白板上記著量高度時是哪一版，對得上就不用重量。別的軟體改過也看得出來
    var version: Int {
        var h: UInt64 = 0xcbf29ce484222325
        for b in title.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        h = (h ^ 0xff) &* 0x100000001b3
        for b in body.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return Int(h >> 16) | 1
    }
}

// MARK: - 打字時的文字操作（純文字進、純文字出，位置都是 UTF-16）

enum CardEdit {
    typealias Result = (text: String, range: NSRange)

    /// 選起來的字加上／拿掉記號（**、==…）；沒選字：放一對記號、游標停在中間
    static func wrap(_ text: String, _ range: NSRange, _ token: String) -> Result {
        let ns = text as NSString
        let n = (token as NSString).length
        let r = NSRange(location: min(range.location, ns.length), length: min(range.length, max(0, ns.length - range.location)))
        let picked = ns.substring(with: r)
        // 記號包在裡面
        if r.length >= n * 2, picked.hasPrefix(token), picked.hasSuffix(token) {
            let inner = (picked as NSString).substring(with: NSRange(location: n, length: r.length - n * 2))
            return (ns.replacingCharacters(in: r, with: inner), NSRange(location: r.location, length: r.length - n * 2))
        }
        // 記號在外面
        if r.location >= n, r.location + r.length + n <= ns.length,
           ns.substring(with: NSRange(location: r.location - n, length: n)) == token,
           ns.substring(with: NSRange(location: r.location + r.length, length: n)) == token {
            let outer = NSRange(location: r.location - n, length: r.length + n * 2)
            return (ns.replacingCharacters(in: outer, with: picked), NSRange(location: r.location - n, length: r.length))
        }
        return (ns.replacingCharacters(in: r, with: token + picked + token), NSRange(location: r.location + n, length: r.length))
    }

    /// 這一段選取碰到的每一行，換成 change 的結果；選取範圍跟著走
    static func mapLines(_ text: String, _ range: NSRange, _ change: (Int, String) -> String) -> Result {
        let ns = text as NSString
        let lines = ns.lineRange(for: NSRange(location: min(range.location, ns.length), length: min(range.length, max(0, ns.length - range.location))))
        var body = ns.substring(with: lines)
        let tail = body.hasSuffix("\n")
        if tail { body.removeLast() }
        let old = body.components(separatedBy: "\n")
        let new = old.enumerated().map { change($0.offset, $0.element) }
        let text2 = ns.replacingCharacters(in: lines, with: new.joined(separator: "\n") + (tail ? "\n" : ""))
        let d0 = (new[0] as NSString).length - (old[0] as NSString).length
        let total = zip(new, old).reduce(0) { $0 + ($1.0 as NSString).length - ($1.1 as NSString).length }
        let start = max(lines.location, range.location + d0)
        let length = max(0, range.location + range.length + total - start)
        let max2 = (text2 as NSString).length
        return (text2, NSRange(location: min(start, max2), length: min(length, max(0, max2 - start))))
    }

    enum ListStyle { case bullet, number, todo, quote }

    static func toggleList(_ text: String, _ range: NSRange, _ style: ListStyle) -> Result {
        func has(_ line: String) -> Bool {
            if style == .quote { return line.hasPrefix(">") }
            guard let m = CardText.listMarker(line) else { return false }
            switch style {
            case .bullet: return !m.marker.contains("[") && "-*+".contains(m.marker.first ?? " ")
            case .todo: return m.marker.contains("[")
            case .number: return m.marker.first?.isNumber == true
            case .quote: return false
            }
        }
        let ns = text as NSString
        let picked = ns.substring(with: ns.lineRange(for: range)).components(separatedBy: "\n").filter { !$0.isEmpty }
        let off = !picked.isEmpty && picked.allSatisfy(has)
        return mapLines(text, range) { i, line in
            var space = String(line.prefix(while: { $0 == " " }))
            var rest = String(line.dropFirst(space.count))
            if let m = CardText.listMarker(line) { rest = String(line.dropFirst(m.content)) }
            else if rest.hasPrefix(">") { rest = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces) }
            else if let h = CardText.headingLevel(rest) { rest = String(rest.dropFirst(h + 1)) }
            if off { return style == .quote ? rest : space + rest }
            switch style {
            case .bullet: return space + "- " + rest
            case .number: return space + "\(i + 1). " + rest
            case .todo: return space + "- [ ] " + rest
            case .quote: space = ""; return "> " + rest
            }
        }
    }

    /// 0＝內文，1～3＝標題
    static func heading(_ text: String, _ range: NSRange, _ level: Int) -> Result {
        mapLines(text, NSRange(location: min(range.location, (text as NSString).length), length: 0)) { _, line in
            var rest = line
            if let h = CardText.headingLevel(line) { rest = String(line.dropFirst(h + 1)) }
            else if let m = CardText.listMarker(line) { rest = String(line.dropFirst(m.content)) }
            return (level > 0 ? String(repeating: "#", count: level) + " " : "") + rest
        }
    }

    static func indent(_ text: String, _ range: NSRange, out: Bool) -> Result {
        mapLines(text, range) { _, line in
            if out { return String(line.dropFirst(min(4, line.prefix(while: { $0 == " " }).count))) }
            return "    " + line
        }
    }

    /// 還沒收尾的 ``` 、$$ 補上收尾（不補的話後面的段落會全部被吃進去）
    static func closed(_ block: String) -> String {
        let t = block.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("```") {
            let lines = t.components(separatedBy: "\n")
            if lines.count < 2 || lines.last?.trimmingCharacters(in: .whitespaces).hasPrefix("```") != true { return block + "\n```" }
        } else if t.hasPrefix("$$"), !t.dropFirst(2).contains("$$") {
            return block + "\n$$"
        }
        return block
    }

    enum Return {
        case newline(String)                    // 換行，新的一行開頭放這個
        case replace(String, caret: Int)        // 整塊換掉（自動補收尾）
        case split(before: String, after: String)
        case ignore
    }

    /// 按下 Return 要做什麼
    static func onReturn(_ text: String, _ range: NSRange) -> Return {
        let ns = text as NSString
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("```"), !trimmed.contains("\n") {
            let head = trimmed + "\n"
            return .replace(head + "\n```", caret: (head as NSString).length)
        }
        if trimmed == "$$" || trimmed == "$$$$" { return .replace("$$\n\n$$", caret: 3) }
        switch CardText.kind(text) {
        case .code, .math, .table: return .newline("")
        case .list, .quote:
            let line = ns.lineRange(for: NSRange(location: range.location, length: 0))
            let current = ns.substring(with: line).trimmingCharacters(in: .newlines)
            if CardText.isEmptyItem(current) {
                // 空的項目再按一次：結束條列，後面的另外一塊
                return .split(before: ns.substring(to: line.location).trimmingCharacters(in: .newlines),
                              after: ns.substring(from: line.location + line.length))
            }
            return .newline(CardText.continuation(of: current) ?? "")
        default:
            if trimmed.hasPrefix("$$"), !trimmed.dropFirst(2).contains("$$") { return .newline("") }     // 式子還沒打完
            if trimmed.isEmpty { return .ignore }
            return .split(before: ns.substring(to: range.location), after: ns.substring(from: range.location + range.length))
        }
    }

    /// 按退格時要整個拿掉的開頭記號（游標剛好在記號後面）；nil：照平常刪一個字
    static func markerBefore(_ text: String, caret: Int) -> NSRange? {
        let ns = text as NSString
        guard caret > 0, caret <= ns.length else { return nil }
        let line = ns.lineRange(for: NSRange(location: caret, length: 0))
        let s = ns.substring(with: line).trimmingCharacters(in: .newlines)
        var n = 0
        if let m = CardText.listMarker(s) { n = m.content }
        else if let h = CardText.headingLevel(s) { n = h + 1 }
        else if s.hasPrefix("> ") { n = 2 }
        return n > 0 && caret - line.location == n ? NSRange(location: line.location, length: n) : nil
    }
}
