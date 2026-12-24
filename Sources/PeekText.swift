import CoreGraphics
import Foundation

// PeekText.swift：很長的方塊「只顯示標題和前幾行」要切在哪裡（Notion 匯入分支）
// 只算字，不碰畫面（Mac 上可以單獨測）。規則：
//   - 標題（第一行）整個留著
//   - 內文照「畫面上大概會排成幾行」留前幾行，不是照換行算：一整段很長的字也會收起來
//   - 公式、表格、程式碼區塊不切一半：放得下就整個放，放不下就停在它前面
//   - 切在一段字中間：不切斷 $…$、連結、英文單字；粗體這類記號補上另一半，最後加「…」

struct PeekText: Equatable, Sendable {
    var text: String                 // 收起來時顯示的字
    var cut: Bool                    // 下面還有沒顯示的

    /// rows：標題以外留幾行；columns：一行放得下幾個中文字
    static func short(_ text: String, rows limit: Int, columns: CGFloat, markdown: Bool) -> PeekText {
        let ls = text.components(separatedBy: "\n")
        var i = 0
        while i < ls.count, ls[i].trimmingCharacters(in: .whitespaces).isEmpty { i += 1 }
        guard i < ls.count else { return PeekText(text: text, cut: false) }
        var out: [String] = []
        var left = CGFloat(max(limit, 0))
        // 第一行是標題，或只是短短一兩行：當標題整個留。一整段很長的（沒有標題）就直接當內文收
        var after = i
        let head = unit(ls, &after, columns: columns, markdown: markdown)
        if head.whole || heading(head.lines[0], markdown: markdown) != nil || head.rows <= 2 {
            out = head.lines
            i = after
        }
        var gap: [String] = []       // 空行：後面真的還有東西要放才放
        var shown = 0
        var cut = false
        while i < ls.count {         // 夠了就停，很長的文章不用整篇看完
            let u = unit(ls, &i, columns: columns, markdown: markdown)
            if u.blank {
                gap += u.lines
                continue
            }
            let blankRows: CGFloat = markdown ? 0 : CGFloat(gap.count) * 0.6
            let room = left - blankRows
            let fits = u.rows <= room + 0.01
            // 公式、表格差一點點放不下、或是內文的第一樣東西：寧可多顯示一點，也不要只剩標題
            let stretch = u.whole && limit > 0 && ((room >= 1 && u.rows <= room + 1.5) || (shown == 0 && u.rows <= CGFloat(limit) + 3))
            if fits || stretch {
                out += gap + u.lines
                gap = []
                left = room - u.rows
                shown += 1
                continue
            }
            if !u.whole, room >= 1, let part = clip(u.lines[0], rows: Int(room + 0.01), columns: columns, markdown: markdown) {
                out += gap + [part]
            }
            cut = true
            break
        }
        return cut ? PeekText(text: out.joined(separator: "\n"), cut: true) : PeekText(text: text, cut: false)
    }

    // MARK: 一段一段

    struct Unit: Equatable {
        var lines: [String]
        var rows: CGFloat            // 畫面上大概幾行高
        var whole = false            // 不能切一半（公式、表格、程式碼）
        var blank = false
    }

    /// 從第 i 行開始的一段（i 會移到下一段的開頭）
    static func unit(_ ls: [String], _ i: inout Int, columns: CGFloat, markdown: Bool) -> Unit {
        let line = ls[i]
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.isEmpty {
            i += 1
            return Unit(lines: [line], rows: 0, blank: true)
        }
        if markdown, t.hasPrefix("```") {
            var end = i + 1
            while end < ls.count, !ls[end].trimmingCharacters(in: .whitespaces).hasPrefix("```") { end += 1 }
            end = min(end, ls.count - 1)
            let part = Array(ls[i ... end])
            i = end + 1
            return Unit(lines: part, rows: CGFloat(max(part.count - 2, 1)) * 1.1 + 0.6, whole: true)
        }
        if let end = mathEnd(ls, from: i) {
            let part = Array(ls[i ... end])
            i = end + 1
            return Unit(lines: part, rows: mathRows(part.joined(separator: "\n")), whole: true)
        }
        if markdown, t.hasPrefix("|"), i + 1 < ls.count, isTableRule(ls[i + 1]) {
            var end = i + 1
            while end + 1 < ls.count, ls[end + 1].trimmingCharacters(in: .whitespaces).hasPrefix("|") { end += 1 }
            let part = Array(ls[i ... end])
            i = end + 1
            return Unit(lines: part, rows: CGFloat(part.count - 1) * 1.35, whole: true)
        }
        i += 1
        return Unit(lines: [line], rows: rows(line, columns: columns, markdown: markdown))
    }

    /// 從第 i 行開始的獨立公式（$$…$$、\[…\]、\begin{…}…\end{…}）到第幾行結束；不是公式就 nil
    static func mathEnd(_ ls: [String], from i: Int) -> Int? {
        func count(_ s: String, _ mark: String) -> Int { s.components(separatedBy: mark).count - 1 }
        let line = ls[i]
        let dollars = count(line, "$$")
        if dollars > 0 {
            if dollars % 2 == 0 { return i }
            var j = i + 1
            while j < ls.count {
                if count(ls[j], "$$") % 2 == 1 { return j }
                j += 1
            }
            return ls.count - 1
        }
        if line.contains("\\[") {
            var j = i
            while j < ls.count {
                if ls[j].contains("\\]") { return j }
                j += 1
            }
            return ls.count - 1
        }
        if line.contains("\\begin{") {
            var depth = 0
            var j = i
            while j < ls.count {
                depth += count(ls[j], "\\begin{") - count(ls[j], "\\end{")
                if depth <= 0 { return j }
                j += 1
            }
            return ls.count - 1
        }
        return nil
    }

    static func mathRows(_ s: String) -> CGFloat {
        let n = CGFloat(s.components(separatedBy: "\\\\").count)
        let tall = ["\\frac", "\\dfrac", "\\int", "\\sum", "\\prod", "\\sqrt", "\\begin{", "\\lim"].contains { s.contains($0) }
        return n * (tall ? 2.3 : 1.4) + 0.6
    }

    static func isTableRule(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("---") else { return false }
        return t.allSatisfy { "|-: ".contains($0) }
    }

    /// Markdown 標題的層級（1～6）；不是標題就 nil
    static func heading(_ line: String, markdown: Bool) -> Int? {
        guard markdown, line.hasPrefix("#") else { return nil }
        let n = line.prefix { $0 == "#" }.count
        guard n <= 6, line.count > n, line[line.index(line.startIndex, offsetBy: n)] == " " else { return nil }
        return n
    }

    // MARK: 一行字

    /// 一行開頭的記號（縮排、條列、引用、標題的 #）、剩下的字、剩下的字一行放得下幾個字、字比內文大幾倍
    static func lead(_ line: String, columns: CGFloat, markdown: Bool) -> (mark: String, body: String, columns: CGFloat, scale: CGFloat) {
        guard markdown else { return ("", line, max(columns, 1), 1) }
        if let n = heading(line, markdown: true) {
            let scale: CGFloat = [1.7, 1.4, 1.2, 1.05, 1.05, 1.05][n - 1]
            return (String(repeating: "#", count: n) + " ", String(line.dropFirst(n + 1)), max(columns / scale, 1), scale)
        }
        let indent = line.prefix { $0 == " " || $0 == "\t" }
        let rest = line.dropFirst(indent.count)
        var mark = ""
        if let c = rest.first, "-*+".contains(c), rest.dropFirst().first == " " {
            mark = String(rest.prefix(2))
            for task in ["[ ] ", "[x] ", "[X] "] where rest.dropFirst(2).hasPrefix(task) { mark += task }
        } else if rest.hasPrefix(">") {
            mark = rest.hasPrefix("> ") ? "> " : ">"
        } else {
            let digits = rest.prefix { $0.isNumber }
            let after = rest.dropFirst(digits.count)
            if !digits.isEmpty, after.hasPrefix(". ") || after.hasPrefix(") ") { mark = String(rest.prefix(digits.count + 2)) }
        }
        guard !mark.isEmpty else { return ("", line, max(columns, 1), 1) }
        let depth = CGFloat(indent.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }) / 4
        return (String(indent) + mark, String(rest.dropFirst(mark.count)), max(columns - 1.5 * (depth + 1), 4), 1)
    }

    static func rows(_ line: String, columns: CGFloat, markdown: Bool) -> CGFloat {
        let l = lead(line, columns: columns, markdown: markdown)
        var x: CGFloat = 0
        var n: CGFloat = 1
        for p in pieces(l.body, markdown: markdown) where !p.mark { step(p.width, &x, &n, l.columns) }
        return n * l.scale + (l.scale > 1 ? 0.3 : 0)
    }

    /// 往右放一塊；放不下就換行
    private static func step(_ w: CGFloat, _ x: inout CGFloat, _ n: inout CGFloat, _ columns: CGFloat) {
        if x > 0, x + w > columns {
            n += 1
            x = 0
        }
        if w > columns {
            let more = (w / columns).rounded(.down)
            n += more
            x = w - more * columns
        } else {
            x += w
        }
    }

    /// 不能再切的一小塊：公式、連結、行內程式碼、英文單字整個算一塊；中文一個字一塊
    struct Piece: Equatable {
        var text: String
        var width: CGFloat           // 幾個中文字寬
        var mark = false             // 粗體、螢光這些記號：不佔寬度，要成對
    }

    static func pieces(_ line: String, markdown: Bool) -> [Piece] {
        let c = Array(line)
        var out: [Piece] = []
        var i = 0
        func find(_ s: String, from k: Int) -> Int? {
            let want = Array(s)
            var j = k
            while j + want.count <= c.count {
                if Array(c[j ..< j + want.count]) == want { return j }
                j += 1
            }
            return nil
        }
        while i < c.count {
            let ch = c[i]
            if ch == "$", i + 1 < c.count, c[i + 1] != "$", let end = find("$", from: i + 1) {
                out.append(Piece(text: String(c[i ... end]), width: mathWidth(String(c[(i + 1) ..< end]))))
                i = end + 1
                continue
            }
            if ch == "\\", i + 1 < c.count, c[i + 1] == "(", let end = find("\\)", from: i + 2) {
                out.append(Piece(text: String(c[i ... (end + 1)]), width: mathWidth(String(c[(i + 2) ..< end]))))
                i = end + 2
                continue
            }
            if markdown, ch == "`", let end = find("`", from: i + 1), end > i + 1 {
                out.append(Piece(text: String(c[i ... end]), width: CGFloat(end - i - 1) * 0.55 + 0.5))
                i = end + 1
                continue
            }
            if markdown, ch == "[", let mid = find("](", from: i + 1), let end = find(")", from: mid + 2),
               !c[(i + 1) ..< mid].contains("[") {
                out.append(Piece(text: String(c[i ... end]), width: c[(i + 1) ..< mid].reduce(0) { $0 + width($1) }))
                i = end + 1
                continue
            }
            if markdown, i + 1 < c.count, c[i + 1] == ch, "*_~=+".contains(ch) {
                out.append(Piece(text: String([ch, ch]), width: 0, mark: true))
                i += 2
                continue
            }
            if markdown, ch == "*" {
                out.append(Piece(text: "*", width: 0, mark: true))
                i += 1
                continue
            }
            if ch.isASCII, ch.isLetter || ch.isNumber {
                var j = i
                var w: CGFloat = 0
                while j < c.count, c[j].isASCII, c[j].isLetter || c[j].isNumber || c[j] == "'" || c[j] == "-" {
                    w += width(c[j])
                    j += 1
                }
                out.append(Piece(text: String(c[i ..< j]), width: w))
                i = j
                continue
            }
            out.append(Piece(text: String(ch), width: width(ch)))
            i += 1
        }
        return out
    }

    static func width(_ ch: Character) -> CGFloat {
        guard let u = ch.unicodeScalars.first else { return 0 }
        if u.value > 0x2E80 { return 1 }
        if ch == " " || ch == "\t" { return 0.28 }
        if ch.isUppercase { return 0.68 }
        if ch.isNumber { return 0.6 }
        if ch.isLetter { return "iljtfr".contains(ch) ? 0.34 : (ch == "m" || ch == "w" ? 0.82 : 0.55) }
        return u.value > 0x2000 ? 0.9 : 0.4
    }

    /// 行內公式大概多寬：指令算一個符號，大括號、上下標記號不算
    static func mathWidth(_ s: String) -> CGFloat {
        var w: CGFloat = 0
        var inCommand = false
        for ch in s {
            if ch == "\\" {
                inCommand = true
                w += 0.6
                continue
            }
            if inCommand, ch.isLetter { continue }
            inCommand = false
            if "{}^_ $".contains(ch) { continue }
            w += ch.isASCII ? 0.55 : 1
        }
        return max(w, 0.6)
    }

    /// 留前面幾行，後面換成「…」
    static func clip(_ line: String, rows: Int, columns: CGFloat, markdown: Bool) -> String? {
        let l = lead(line, columns: columns, markdown: markdown)
        let last = CGFloat(max(rows, 1))
        var x: CGFloat = 0
        var n: CGFloat = 1
        var out = ""
        var open: [String] = []
        for p in pieces(l.body, markdown: markdown) {
            if p.mark {
                if open.last == p.text { open.removeLast() } else { open.append(p.text) }
                out += p.text
                continue
            }
            var x2 = x
            var n2 = n
            step(p.width, &x2, &n2, l.columns)
            if n2 > last || (n2 == last && x2 > l.columns - 1.2) { break }     // 最後一行留一個字給「…」
            x = x2
            n = n2
            out += p.text
        }
        let trim = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "，、；：,;:（(「"))
        while let u = out.unicodeScalars.last, trim.contains(u) { out.unicodeScalars.removeLast() }
        for m in open.reversed() {
            if out.hasSuffix(m) { out.removeLast(m.count) } else { out += m }
        }
        while let u = out.unicodeScalars.last, CharacterSet.whitespaces.contains(u) { out.unicodeScalars.removeLast() }
        guard !out.isEmpty else { return nil }
        return l.mark + out + "…"
    }
}
