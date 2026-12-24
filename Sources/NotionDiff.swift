import Foundation

// NotionDiff.swift：白板上的和 Notion 現在的，哪幾段不一樣（Notion 匯入分支）。只處理字，不碰畫面（Mac 上可以單獨測）

/// 一段一段比：公式、表格、程式碼整個算一段，其他一行一段；空行不比
enum NotionDiff {
    struct Piece: Identifiable, Equatable, Sendable {
        var id: Int
        var text: String
        var changed: Bool
    }

    static func split(_ mine: String, _ theirs: String) -> (mine: [Piece], theirs: [Piece]) {
        let a = units(mine), b = units(theirs)
        let ka = a.filter { !$0.isEmpty }, kb = b.filter { !$0.isEmpty }
        var gone = Set<Int>(), new = Set<Int>()
        for c in kb.difference(from: ka) {
            switch c {
            case .remove(let i, _, _): gone.insert(i)
            case .insert(let i, _, _): new.insert(i)
            }
        }
        return (pieces(a, gone), pieces(b, new))
    }

    /// 空行是空字串
    static func units(_ text: String) -> [String] {
        let ls = text.components(separatedBy: "\n")
        var i = 0
        var out: [String] = []
        while i < ls.count {
            let u = PeekText.unit(ls, &i, columns: 30, markdown: true)
            var s = u.blank ? "" : u.lines.joined(separator: "\n")
            while let c = s.last, c == " " || c == "\t" { s.removeLast() }
            out.append(s)
        }
        return out
    }

    /// 連著的、一樣（或都不一樣）的併成一段：條列、編號才接得起來
    private static func pieces(_ units: [String], _ marked: Set<Int>) -> [Piece] {
        var out: [Piece] = []
        var k = 0
        for u in units {
            if u.isEmpty {
                if !out.isEmpty { out[out.count - 1].text += "\n" }
                continue
            }
            let changed = marked.contains(k)
            k += 1
            if let last = out.last, last.changed == changed {
                out[out.count - 1].text += "\n" + u
            } else {
                out.append(Piece(id: out.count, text: u, changed: changed))
            }
        }
        for i in out.indices {
            while out[i].text.hasSuffix("\n") { out[i].text.removeLast() }
        }
        return out
    }
}
