import Foundation

// TextSplit.swift（v12.17.12，使用者：文字方塊要能切開、合併；割刀用筆直接劃開）
// 只決定「字要從哪裡切」：不能從表格、$$…$$、``` 程式碼區塊的中間切斷，要找最近的安全切點（行與行之間）。
// 真的切開、排位置、連線、復原在 NotebookView（splitText、mergeTexts、割刀）。

enum TextSplit {
    /// 一行一行（保留空行）
    static func lines(_ text: String) -> [String] {
        text.components(separatedBy: "\n")
    }

    /// safe[i]：第 i 行的前面能不能切（i = 1…count-1；0 永遠不切）
    static func safeBefore(_ lines: [String]) -> [Bool] {
        var safe = [Bool](repeating: false, count: lines.count)
        var inCode = false
        var inMath = false
        for (i, line) in lines.enumerated() {
            if i > 0 {
                let prev = lines[i - 1].trimmingCharacters(in: .whitespaces)
                let cur = line.trimmingCharacters(in: .whitespaces)
                let inTable = prev.hasPrefix("|") && cur.hasPrefix("|")
                safe[i] = !inCode && !inMath && !inTable
            }
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") || t.hasPrefix("~~~") { inCode.toggle(); continue }
            if inCode { continue }
            // $$ 出現奇數次 → 進入／離開顯示數學式
            let count = line.components(separatedBy: "$$").count - 1
            if count % 2 == 1 { inMath.toggle() }
            // \begin{…} … \end{…} 也不切
            if t.contains("\\begin{") && !t.contains("\\end{") { inMath = true }
            if t.contains("\\end{") && !t.contains("\\begin{") { inMath = false }
        }
        return safe
    }

    private static func join(_ lines: ArraySlice<String>) -> String {
        lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    /// 在這些行的前面切開（會自動去掉不安全的切點）
    static func split(_ text: String, before cuts: [Int]) -> [String] {
        let ls = lines(text)
        let safe = safeBefore(ls)
        let points = Array(Set(cuts.filter { $0 > 0 && $0 < ls.count && safe[$0] })).sorted()
        var out: [String] = []
        var start = 0
        for c in points {
            out.append(join(ls[start ..< c]))
            start = c
        }
        out.append(join(ls[start ..< ls.count]))
        return out.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// 每一段一塊（空行分段）
    static func paragraphs(_ text: String) -> [String] {
        let ls = lines(text)
        var cuts: [Int] = []
        for i in 1 ..< max(ls.count, 1) {
            let blankBefore = ls[i - 1].trimmingCharacters(in: .whitespaces).isEmpty
            let blankHere = ls[i].trimmingCharacters(in: .whitespaces).isEmpty
            if blankBefore && !blankHere { cuts.append(i) }
        }
        return split(text, before: cuts)
    }

    static func isHeading(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("#") else { return false }
        let hashes = t.prefix { $0 == "#" }.count
        guard hashes <= 6, t.count > hashes else { return false }
        return t[t.index(t.startIndex, offsetBy: hashes)] == " "
    }

    /// 每個標題一塊（# ## ### …）
    static func headings(_ text: String) -> [String] {
        let ls = lines(text)
        let cuts = ls.indices.filter { $0 > 0 && isHeading(ls[$0]) }
        return split(text, before: cuts)
    }

    /// 字元位置（UTF-16）落在哪一行；回傳最近的安全切點（行號），沒有就 nil
    static func nearestSafeLine(_ text: String, utf16Offset: Int) -> Int? {
        let ls = lines(text)
        let safe = safeBefore(ls)
        // 每一行開頭的位置
        var starts: [Int] = []
        var pos = 0
        for l in ls {
            starts.append(pos)
            pos += (l as NSString).length + 1
        }
        // 游標在這一行的哪裡：在前半就切在這一行前面，後半切在下一行前面
        var line = 0
        for (i, s) in starts.enumerated() where s <= utf16Offset { line = i }
        let len = (ls[line] as NSString).length
        let want = (utf16Offset - starts[line]) * 2 < len ? line : line + 1
        let candidates = safe.indices.filter { $0 > 0 && safe[$0] }
        return candidates.min { abs($0 - want) < abs($1 - want) }
    }

    /// 游標處切開：游標剛好在行首或行尾就照行切（同樣不切表格、數學式中間）；在一行中間就直接從那裡切
    static func atCursor(_ text: String, utf16Offset: Int) -> [String]? {
        let ns = text as NSString
        let o = min(max(utf16Offset, 0), ns.length)
        guard o > 0, o < ns.length else { return nil }
        let before = ns.substring(to: o)
        // 在一行中間：那一行不能在不安全的區塊裡
        let lineIndex = before.components(separatedBy: "\n").count - 1
        let ls = lines(text)
        let safe = safeBefore(ls)
        let lineSafe = lineIndex == 0 || safe[lineIndex] || (lineIndex + 1 < ls.count && safe[lineIndex + 1])
        if lineSafe, !ls[lineIndex].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
            let a = before.trimmingCharacters(in: .whitespacesAndNewlines)
            let b = ns.substring(from: o).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !a.isEmpty, !b.isEmpty else { return nil }
            // 再檢查切開後兩邊的 $$、``` 都是成對的
            if a.components(separatedBy: "$$").count % 2 == 1, a.components(separatedBy: "```").count % 2 == 1 {
                return [a, b]
            }
        }
        guard let line = nearestSafeLine(text, utf16Offset: o) else { return nil }
        let parts = split(text, before: [line])
        return parts.count >= 2 ? parts : nil
    }

    // MARK: 割刀的切點（v12.17.78，使用者：要精準一點）
    // 以前只能切在原文的換行，自動折成好幾行的一段從中間劃會跳到段頭或段尾；現在畫面上看得到的行與行之間都能切

    enum Cut: Equatable {
        case line(Int)                 // 在第幾行的前面切
        case inside(Int)               // 一段的中間（自動折行的地方）：原文第幾個字（UTF-16）
    }

    /// 方塊上可以切的一道縫
    struct Spot {
        var y: CGFloat
        var cut: Cut
        var soft: Bool { if case .inside = cut { return true } else { return false } }
    }

    /// 縫的上面到原文第 end 個字、下面從第 next 個字開始 → 從哪裡切；表格、式子、程式碼、標題的中間不能切＝nil
    static func cut(_ text: String, end: Int, next: Int, markdown: Bool) -> Cut? {
        let ls = lines(text)
        var starts: [Int] = []
        var pos = 0
        for l in ls {
            starts.append(pos)
            pos += (l as NSString).length + 1
        }
        guard end >= 0, next >= end, next < pos else { return nil }
        let a = starts.lastIndex { $0 <= end } ?? 0
        let b = starts.lastIndex { $0 <= next } ?? 0
        let safe = safeBefore(ls)
        if a < b { return (a + 1 ... b).first { safe[$0] }.map { .line($0) } }
        // 同一行（自動折的）
        let line = ls[a]
        let t = line.trimmingCharacters(in: .whitespaces)
        if inBlock(ls, a) || t.hasPrefix("|") || (markdown && isHeading(line)) { return nil }
        let at = seam(line as NSString, end: end - starts[a], next: next - starts[a])
        // 連結的中間不切
        let head = (line as NSString).substring(to: at), tail = (line as NSString).substring(from: at)
        if let open = head.range(of: "[", options: .backwards), !head[open.upperBound...].contains("]"), tail.contains("](") || tail.contains("]]") { return nil }
        return .inside(starts[a] + at)
    }

    /// 這一行在 $$…$$、``` 裡面
    private static func inBlock(_ ls: [String], _ i: Int) -> Bool {
        var code = false, math = false
        for l in ls[0 ..< i] {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") || t.hasPrefix("~~~") { code.toggle(); continue }
            if !code, (l.components(separatedBy: "$$").count - 1) % 2 == 1 { math.toggle() }
        }
        return code || math
    }

    private static let marks = ["**", "__", "~~", "==", "++", "`"]

    private static func odd(_ mark: String, _ s: String) -> Bool { s.components(separatedBy: mark).count % 2 == 0 }

    /// 折行的地方附近（幾個字以內）剛好是一句的結尾就切在那裡，不要留一兩個字在另一塊；
    /// 沒有就照折行的地方，粗體這些的記號歸給它自己那一邊
    private static func seam(_ line: NSString, end: Int, next: Int) -> Int {
        for (stops, reach) in [("。！？；", 6), ("，、：", 3)] {
            for d in 0 ... reach {
                for p in [end - d, next + d] where p > 0 && p < line.length {
                    let from = min(p, end), to = max(p, next)
                    guard stops.contains(line.substring(with: NSRange(location: p - 1, length: 1))) else { continue }
                    // 中間隔著式子、粗體的記號就不要移
                    if line.substring(with: NSRange(location: from, length: to - from)).contains(where: { "$*_~=+`[]()".contains($0) }) { continue }
                    return p
                }
            }
        }
        var p = end
        while p < next {
            if line.substring(with: NSRange(location: p, length: 1)) == " " { p += 1; continue }
            guard let m = marks.first(where: { p + $0.count <= next && line.substring(with: NSRange(location: p, length: $0.count)) == $0 }),
                  odd(m, line.substring(to: p)) else { break }
            p += m.count                                       // 上面那一邊的粗體到這裡結束
        }
        return p
    }

    /// 真的切成兩塊
    static func apply(_ cut: Cut, to text: String, markdown: Bool) -> [String] {
        switch cut {
        case .line(let i):
            return split(text, before: [i])
        case .inside(let at):
            let ns = text as NSString
            guard at > 0, at < ns.length else { return [text] }
            var up = ns.substring(to: at).trimmingCharacters(in: .whitespacesAndNewlines)
            var low = ns.substring(from: at).trimmingCharacters(in: .whitespacesAndNewlines)
            if markdown {
                let line = up.components(separatedBy: "\n").last ?? ""
                // 粗體、螢光…切成兩半：上面補結尾、下面補開頭
                for m in marks where odd(m, line) && low.contains(m) {
                    up += m
                    low = m + low
                }
                if line.trimmingCharacters(in: .whitespaces).hasPrefix(">") { low = "> " + low }
            }
            return up.isEmpty || low.isEmpty ? [text] : [up, low]
        }
    }

    /// 離筆劃最近的縫。一段的中間要離得明顯比較近才選（row：一行多高），劃在段落之間時不會切進旁邊那一段
    static func nearest(_ spots: [Spot], y: CGFloat, row: CGFloat) -> Spot? {
        spots.min { abs($0.y - y) + ($0.soft ? row * 0.25 : 0) < abs($1.y - y) + ($1.soft ? row * 0.25 : 0) }
    }

    /// 合成一塊：照順序接起來，中間空一行
    static func merge(_ texts: [String]) -> String {
        texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}
