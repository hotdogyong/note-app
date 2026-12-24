import Foundation

/// 口述數學式轉 LaTeX（v12.17.15；使用者同意）：語音定稿的一句裡，找出數學的那幾段，用規則轉成 $…$，其他中文照留。
/// 例：「x 平方加 y 平方」→ $x^{2} + y^{2}$；「E 等於 q 除以四 pi epsilon 零 r 平方」→ $E = \frac{q}{4 \pi \epsilon_{0} r^{2}}$。
/// 原則：不確定就不轉（這一段至少要有一個英文字母、希臘字母或阿拉伯數字，加上運算；整段要能完整解析）。
enum SpokenMath {
    static let key = "voiceMathLaTeX"
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    enum Tok: Equatable {
        case operand(String, strong: Bool)   // LaTeX；strong＝英文字母、希臘字母（不是中文數字）
        case num(String, ascii: Bool)
        case op(String)          // = + - \times \cdot
        case div                 // 除以
        case over                // 分之
        case pow(String)         // 平方、立方、²
        case ofWord              // 的
        case powWord             // 次方
        case sub                 // 下標
        case pre(String)         // \sqrt、\vec、負號、\sin…
        case integral            // 積分
        case from, to            // 從、到
        case wrt                 // 對
        case diff(Bool)          // 微分／偏微分
        case partial             // 偏 f 偏 x
        case mark(String)        // 接在後面的記號：x dot、A transpose（v12.17.70）
        case caret               // ^
        case open, close         // ( )
        case space
        case other

        /// 一個英文字母、希臘字母，或已經加過記號的字母
        var isLetter: Bool {
            if case .operand(let s, let strong) = self { return strong && (s.count == 1 || s.hasPrefix("\\")) }
            if case .mark = self { return true }
            return false
        }
    }

    private struct Piece { var tok: Tok; var start: Int; var end: Int }


    private static let greek = ["alpha", "beta", "gamma", "delta", "epsilon", "varepsilon", "zeta", "eta", "theta",
                                "iota", "kappa", "lambda", "mu", "nu", "xi", "pi", "rho", "sigma", "tau", "phi",
                                "varphi", "chi", "psi", "omega", "Gamma", "Delta", "Theta", "Lambda", "Xi", "Pi",
                                "Sigma", "Phi", "Psi", "Omega"]
    private static let functions = ["sin", "cos", "tan", "cot", "sec", "csc", "exp", "ln", "log", "sinh", "cosh", "tanh"]
    private static let spelled = ["sine": "sin", "cosine": "cos", "tangent": "tan"]
    /// 接在字母後面的記號
    private static let marks = ["dot": "\\dot", "ddot": "\\ddot", "hat": "\\hat", "bar": "\\bar", "tilde": "\\tilde", "prime": "'",
                                "transpose": "^{T}", "dagger": "^{\\dagger}", "inverse": "^{-1}", "star": "^{*}"]

    /// 中文、符號的詞（長的先比）
    private static let words: [(String, Tok)] = {
        var w: [(String, Tok)] = [
            ("大於等於", .op("\\ge")), ("小於等於", .op("\\le")), ("不等於", .op("\\ne")), ("約等於", .op("\\approx")),
            ("正比於", .op("\\propto")), ("大於", .op(">")), ("小於", .op("<")), ("≥", .op("\\ge")), ("≤", .op("\\le")),
            ("≠", .op("\\ne")), ("≈", .op("\\approx")), (">", .op(">")), ("<", .op("<")),
            ("偏", .partial), ("轉置", .mark("^{T}")), ("一撇", .mark("'")), ("^", .caret), ("(", .open), (")", .close),
            ("（", .open), ("）", .close), ("叉乘", .op("\\times")), ("叉", .op("\\times")), ("點乘", .op("\\cdot")),
            ("等於", .op("=")), ("加上", .op("+")), ("加", .op("+")), ("減掉", .op("-")), ("減去", .op("-")), ("減", .op("-")),
            ("乘以", .op("\\times")), ("乘上", .op("\\times")), ("乘", .op("\\times")), ("點積", .op("\\cdot")),
            ("內積", .op("\\cdot")), ("叉積", .op("\\times")), ("除以", .div), ("分之", .over),
            ("平方", .pow("2")), ("立方", .pow("3")), ("次方", .powWord), ("的", .ofWord), ("下標", .sub),
            ("根號", .pre("\\sqrt")), ("向量", .pre("\\vec")), ("負", .pre("-")), ("積分", .integral),
            ("從", .from), ("到", .to), ("對", .wrt), ("偏微分", .diff(true)), ("微分", .diff(false)),
            ("無限大", .operand("\\infty", strong: true)), ("無窮大", .operand("\\infty", strong: true)),
            ("=", .op("=")), ("+", .op("+")), ("-", .op("-")), ("−", .op("-")), ("×", .op("\\times")), ("*", .op("\\times")),
            ("·", .op("\\cdot")), ("/", .div), ("÷", .div), ("²", .pow("2")), ("³", .pow("3")), ("∞", .operand("\\infty", strong: true)),
            ("ℏ", .operand("\\hbar", strong: true)), ("ħ", .operand("\\hbar", strong: true)),
        ]
        let names: [(String, String)] = [
            ("阿爾法", "alpha"), ("阿法", "alpha"), ("貝塔", "beta"), ("伽瑪", "gamma"), ("伽馬", "gamma"), ("嘎瑪", "gamma"),
            ("德爾塔", "delta"), ("得爾塔", "delta"), ("艾普西隆", "epsilon"), ("伊普西隆", "epsilon"), ("埃普西隆", "epsilon"),
            ("西塔", "theta"), ("希塔", "theta"), ("拉姆達", "lambda"), ("蘭姆達", "lambda"), ("蘭布達", "lambda"),
            ("繆", "mu"), ("謬", "mu"), ("派", "pi"), ("西格瑪", "sigma"), ("斐", "phi"), ("普賽", "psi"), ("普西", "psi"),
            ("歐米伽", "omega"), ("歐米加", "omega"), ("歐美嘎", "omega"),
            ("α", "alpha"), ("β", "beta"), ("γ", "gamma"), ("δ", "delta"), ("ε", "epsilon"), ("θ", "theta"), ("λ", "lambda"),
            ("μ", "mu"), ("π", "pi"), ("σ", "sigma"), ("φ", "phi"), ("ψ", "psi"), ("ω", "omega"), ("Δ", "Delta"),
            ("Ω", "Omega"), ("Φ", "Phi"), ("Ψ", "Psi"), ("Σ", "Sigma"),
        ]
        for (k, v) in names { w.append((k, .operand("\\" + v, strong: true))) }
        return w.sorted { $0.0.count > $1.0.count }
    }()

    private static let cnDigits: [Character: Int] = ["零": 0, "一": 1, "二": 2, "兩": 2, "三": 3, "四": 4, "五": 5,
                                                    "六": 6, "七": 7, "八": 8, "九": 9]

    private static func cnNumber(_ s: [Character]) -> String {
        if let i = s.firstIndex(of: "十") {
            let tens = i == 0 ? 1 : (cnDigits[s[i - 1]] ?? 1)
            let ones = i + 1 < s.count ? (cnDigits[s[i + 1]] ?? 0) : 0
            return String(tens * 10 + ones)
        }
        return s.compactMap { cnDigits[$0] }.map(String.init).joined()
    }

    /// 三個字母、像英文單字的（tap、the）不是變數；k x t、mgh、ikx 這種才是
    private static func isWord(_ w: String) -> Bool {
        if ["the", "and", "for", "are", "was", "its", "all", "one", "two"].contains(w) { return true }
        let c = Array(w)
        guard c.count == 3 else { return false }
        return !"aeiouy".contains(c[0]) && "aeou".contains(c[1]) && !"aeiouy".contains(c[2])
    }

    private static func lex(_ c: [Character]) -> [Piece] {
        var out: [Piece] = []
        var i = 0
        let n = c.count
        func isLetter(_ ch: Character) -> Bool { ch.isASCII && ch.isLetter }
        outer: while i < n {
            let ch = c[i]
            if ch == " " || ch == "\u{3000}" {
                var j = i
                while j < n, c[j] == " " || c[j] == "\u{3000}" { j += 1 }
                out.append(Piece(tok: .space, start: i, end: j)); i = j; continue
            }
            if ch.isASCII && ch.isNumber {
                var j = i
                while j < n, (c[j].isASCII && c[j].isNumber) || (c[j] == "." && j + 1 < n && c[j + 1].isNumber) { j += 1 }
                out.append(Piece(tok: .num(String(c[i..<j]), ascii: true), start: i, end: j)); i = j; continue
            }
            if isLetter(ch) {
                var j = i
                while j < n, isLetter(c[j]) { j += 1 }
                var word = String(c[i..<j])
                var end = j
                // h bar → ℏ
                if word.lowercased() == "h" {
                    var k = j
                    while k < n, c[k] == " " { k += 1 }
                    if k + 3 <= n, String(c[k..<(k + 3)]).lowercased() == "bar", !(k + 3 < n && isLetter(c[k + 3])) {
                        word = "hbar"; end = k + 3
                    }
                }
                let tok: Tok
                let low = word.lowercased()
                if low == "hbar" {
                    tok = .operand("\\hbar", strong: true)
                } else if let m = marks[low], let last = out.last(where: { $0.tok != .space }), last.tok.isLetter {
                    tok = .mark(m)                        // 前面是字母才算（x dot）
                } else if let f = spelled[low] {
                    tok = .pre("\\" + f)
                } else if greek.contains(word) {
                    tok = .operand("\\" + word, strong: true)
                } else if greek.contains(word.lowercased()) {
                    tok = .operand("\\" + word.lowercased(), strong: true)
                } else if functions.contains(word.lowercased()) {
                    tok = .pre("\\" + word.lowercased())
                } else if word.count <= 3, !isWord(low) {
                    tok = .operand(word, strong: true)
                } else {
                    tok = .other                          // 長的英文字（Lagrangian 這種）不當成數學
                }
                out.append(Piece(tok: tok, start: i, end: end)); i = end; continue
            }
            for (w, tok) in words {
                let wc = Array(w)
                if i + wc.count <= n, Array(c[i..<(i + wc.count)]) == wc {
                    out.append(Piece(tok: tok, start: i, end: i + wc.count)); i += wc.count; continue outer
                }
            }
            if cnDigits[ch] != nil || ch == "十" {
                var j = i
                while j < n, cnDigits[c[j]] != nil || c[j] == "十" { j += 1 }
                // 「分之」前後、「零」這種都算；「一個」「十分」這種詞照樣切出來，靠後面的檢查擋掉
                out.append(Piece(tok: .num(cnNumber(Array(c[i..<j])), ascii: false), start: i, end: j)); i = j; continue
            }
            out.append(Piece(tok: .other, start: i, end: i + 1)); i += 1
        }
        return out
    }

    /// 同一句聽了兩次，哪一次比較像完整的式子：轉完還露在 $…$ 外面的英文字母、沒轉到的「平方、分之」越少越好。
    /// 一樣就用第二次（帶著常用念法聽的）（v12.17.70）
    static func better(_ first: String, _ second: String) -> String { leftover(second) <= leftover(first) ? second : first }

    private static func leftover(_ s: String) -> Int {
        let parts = convert(s).components(separatedBy: "$")
        let outside = stride(from: 0, to: parts.count, by: 2).map { parts[$0] }.joined(separator: " ")
        let marks = ["平方", "次方", "分之", "根號", "除以", "乘以"].reduce(0) { $0 + outside.components(separatedBy: $1).count - 1 }
        return outside.filter { $0.isASCII && $0.isLetter }.count + marks * 3
    }

    /// 開關開著才轉（AI 逾時退回規則時用）
    static func convertIfOn(_ text: String) -> String { enabled ? convert(text) : text }

    /// 說之前先整理：積分的上下限後面會停一下（多一個逗號）；「大寫 E」「小寫 v」
    private static func prepare(_ text: String) -> String {
        var t = text.replacingOccurrences(of: "double dot", with: "ddot", options: .caseInsensitive)
        // 「偏 f 偏 x」有時候會聽成「πf πx」
        if let r = try? NSRegularExpression(pattern: "π\\s?([A-Za-z])\\s?π\\s?([A-Za-z])(?![A-Za-z])") {
            t = r.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "偏$1偏$2")
        }
        if let r = try? NSRegularExpression(pattern: "(積分從[^，。]{1,8}到[^，。]{1,6})，") {
            t = r.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "$1 ")
        }
        for (word, upper) in [("大寫", true), ("小寫", false)] where t.contains(word) {
            guard let r = try? NSRegularExpression(pattern: word + "\\s?的?\\s?([A-Za-z])(?![A-Za-z])") else { continue }
            while let m = r.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
                  let whole = Range(m.range, in: t), let one = Range(m.range(at: 1), in: t) {
                t.replaceSubrange(whole, with: upper ? t[one].uppercased() : t[one].lowercased())
            }
        }
        return t
    }

    /// 一句話：數學的那幾段換成 $…$
    static func convert(_ raw: String) -> String {
        guard !raw.contains("$") else { return raw }         // 已經有數學式就不動
        let text = prepare(raw)
        let chars = Array(text)
        let pieces = lex(chars)
        var result = ""
        var cursor = 0
        var i = 0
        while i < pieces.count {
            guard pieces[i].tok != .other else { i += 1; continue }
            var j = i
            while j < pieces.count, pieces[j].tok != .other { j += 1 }
            if let found = trySegment(Array(pieces[i..<j])) {
                result += String(chars[cursor..<found.0])
                result += "$" + found.2 + "$"
                cursor = found.1
            }
            i = j
        }
        result += String(chars[cursor...])
        return result
    }

    private static func isLeadJunk(_ t: Tok) -> Bool {
        switch t {
        case .op, .div, .over, .pow, .ofWord, .powWord, .sub, .from, .to, .wrt, .diff, .space, .mark, .caret, .close: return true
        default: return false
        }
    }

    private static func isTailJunk(_ t: Tok) -> Bool {
        switch t {
        case .op, .div, .over, .ofWord, .sub, .from, .to, .wrt, .pre, .integral, .space, .partial, .caret, .open: return true
        default: return false
        }
    }

    private static func trySegment(_ seg: [Piece]) -> (Int, Int, String)? {
        var s = seg
        while let f = s.first, isLeadJunk(f.tok) { s.removeFirst() }
        while let l = s.last, isTailJunk(l.tok) { s.removeLast() }
        var toks = s.map { $0.tok }.filter { $0 != .space }
        // 「delta x」是 Δx（位移、不確定性）；後面接兩個字母的「delta m n」才是 δ
        func one(_ i: Int) -> Bool {
            if i < toks.count, case .operand(let x, true) = toks[i] { return x.count == 1 }
            return false
        }
        for i in toks.indices where toks[i] == .operand("\\delta", strong: true) && one(i + 1) && !one(i + 2) { toks[i] = .operand("\\Delta", strong: true) }
        guard toks.count >= 2, let a = s.first?.start, let b = s.last?.end else { return nil }
        let strong = toks.contains { t in
            if case .operand(_, let st) = t { return st }
            if case .num(_, let ascii) = t { return ascii }
            return t == .pre("\\sqrt")                     // 「根號二」本身就是數學
        }
        let operation = toks.contains { t in
            switch t {
            case .operand, .num, .space, .other: return false
            default: return true
            }
        }
        guard strong, operation else { return nil }
        var parser = Parser(toks: toks)
        guard let latex = parser.expr(), parser.p == toks.count else { return nil }
        return (a, b, latex)
    }

    private struct Parser {
        let toks: [Tok]
        var p = 0
        init(toks: [Tok]) { self.toks = toks }

        var peek: Tok? { p < toks.count ? toks[p] : nil }

        mutating func expr() -> String? {
            guard var s = term() else { return nil }
            while case .op(let o)? = peek, o != "\\times", o != "\\cdot" {
                p += 1
                guard let t = term() else { return nil }
                s += " \(o) " + t
            }
            return s
        }

        mutating func term() -> String? {
            var parts: [String] = []
            while let t = peek {
                switch t {
                case .op(let o) where o == "\\times" || o == "\\cdot":
                    guard !parts.isEmpty else { return nil }
                    p += 1
                    guard let f = factor() else { return nil }
                    parts.append(o)
                    parts.append(f)
                case .div:
                    guard !parts.isEmpty else { return nil }
                    p += 1
                    guard let d = term() else { return nil }
                    return "\\frac{\(parts.joined(separator: " "))}{\(d)}"
                case .over:
                    // 「B 分之 A」：分母是前面的，分子是後面一個因子
                    guard !parts.isEmpty else { return nil }
                    p += 1
                    guard let num = factor() else { return nil }
                    parts = ["\\frac{\(num)}{\(parts.joined(separator: " "))}"]
                default:
                    let save = p
                    guard let f = factor() else {
                        p = save
                        return parts.isEmpty ? nil : parts.joined(separator: " ")
                    }
                    parts.append(f)
                }
            }
            return parts.isEmpty ? nil : parts.joined(separator: " ")
        }

        /// e 的…：一直收到 d x、運算符號或結尾
        mutating func exponent() -> String? {
            var parts: [String] = []
            while let t = peek {
                if case .operand(let v, _) = t, v.hasPrefix("d"), v.count == 2 || (v == "d" && p + 1 < toks.count) { break }
                if case .op = t { break }
                if case .div = t { break }
                guard let f = factor() else { break }
                parts.append(f)
            }
            return parts.isEmpty ? nil : parts.joined(separator: " ")
        }

        static func sup(_ base: String, _ e: String) -> String {
            base.contains("^") ? "{\(base)}^{\(e)}" : "\(base)^{\(e)}"
        }

        mutating func factor() -> String? {
            guard let t = peek else { return nil }
            var base: String
            switch t {
            case .pre(let c):
                p += 1
                var head = c
                if c != "-", c != "\\sqrt", c != "\\vec", case .pow(let e)? = peek {   // sin 平方 θ
                    p += 1
                    head += "^{\(e)}"
                }
                guard let f = factor() else { return nil }
                switch head {
                case "-": return "-" + f
                case "\\sqrt": return "\\sqrt{\(f)}"
                case "\\vec": return "\\vec{\(f)}"
                default: return "\(head) \(f)"
                }
            case .partial:                                  // 偏 f 偏 x
                p += 1
                guard case .operand(let top, _)? = peek else { return nil }
                p += 1
                if peek == .div { p += 1 }
                guard peek == .partial, p + 1 < toks.count, case .operand(let bottom, _) = toks[p + 1] else { return nil }
                p += 2
                return "\\frac{\\partial \(top)}{\\partial \(bottom)}"
            case .open:
                p += 1
                guard let e = expr(), peek == .close else { return nil }
                p += 1
                base = "(\(e))"
            case .integral:
                p += 1
                var s = "\\int"
                if peek == .from {
                    p += 1
                    guard let a = expr(), peek == .to else { return nil }
                    p += 1
                    guard let b = factor() else { return nil }
                    s += "_{\(a)}^{\(b)}"
                }
                return s
            case .operand(let s, _):
                p += 1
                base = s
                if s.hasPrefix("\\"), SpokenMath.greek.contains(String(s.dropFirst())), case .num(let d, _)? = peek {
                    p += 1
                    base += "_{\(d)}"                       // epsilon 零 → \epsilon_{0}
                }
            case .num(let d, _):
                p += 1
                base = d
            default:
                return nil
            }
            while let t = peek {
                switch t {
                case .pow(let e):
                    p += 1
                    base = Self.sup(base, e)
                case .mark(let m):
                    p += 1
                    base = m.hasPrefix("\\") ? "\(m){\(base)}" : base + m
                case .caret:
                    p += 1
                    if peek == .open {
                        p += 1
                        guard let e = expr(), peek == .close else { return nil }
                        p += 1
                        base = Self.sup(base, e)
                    } else if case .num(let d, _)? = peek {
                        p += 1
                        base = Self.sup(base, d)
                    } else if case .operand(let v, _)? = peek {
                        p += 1
                        base = Self.sup(base, v)
                    } else { return nil }
                    if peek == .powWord { p += 1 }              // e^(iπ)次方：多寫的
                case .open where base.count <= 2 || base.hasPrefix("\\"):   // f(x)
                    let save = p
                    p += 1
                    guard let e = expr(), peek == .close else { p = save; return base }
                    p += 1
                    base += "(\(e))"
                case .sub:
                    p += 1
                    guard let f = factor() else { return nil }
                    base += "_{\(f)}"
                case .ofWord:
                    let save = p
                    p += 1
                    if case .pow(let e)? = peek {               // x 的平方
                        p += 1
                        base = Self.sup(base, e)
                        continue
                    }
                    let inside = p
                    if let e = expr(), peek == .powWord {       // e 的 i k x 次方
                        p += 1
                        base = Self.sup(base, e)
                        continue
                    }
                    p = inside
                    if base == "e", let e = exponent() {        // e 的負 x 平方 d x（沒說「次方」）
                        base = Self.sup(base, e)
                        continue
                    }
                    p = save
                    return base
                case .num(let d, _) where p + 1 < toks.count && toks[p + 1] == .powWord:
                    p += 2
                    base = Self.sup(base, d)                    // x 三次方
                case .wrt:
                    let save = p
                    p += 1
                    if case .operand(let v, _)? = peek {
                        p += 1
                        if case .diff(let partial)? = peek {
                            p += 1
                            base = partial ? "\\frac{\\partial \(base)}{\\partial \(v)}" : "\\frac{d \(base)}{d \(v)}"
                            continue
                        }
                    }
                    p = save
                    return base
                default:
                    return base
                }
            }
            return base
        }
    }

    /// 自動測試（場景 voicemath）用的一串假的辨識結果
    static let samples = [
        "x 平方加 y 平方",
        "E 等於 q 除以四 pi epsilon 零 r 平方",
        "所以 F 等於 m a",
        "波函數是 e 的 i k x 次方",
        "動能等於二分之一 m v 平方",
        "H 等於 p 平方除以二 m 加 V",
        "f 對 x 偏微分",
        "積分從 0 到無限大 e 的負 x 次方 d x",
        "h bar 乘以 omega",
        "E等於q除以4πε0r平方",
        "這一題的答案是第三個",
        "電場的方向向外",
        "x 的值要先求",
        "Lagrangian 等於 T 減 V",
        "sin平方θ加cos平方θ等於1",
        "積分從零到無限大，e的負x平方dx",
        "Δx乘以Δp大於等於二分之h bar",
        "x dot等於p除以m",
        "偏f偏x等於零",
        "f(x)等於x三次方減2x",
        "根號二分之一",
        "e^(iπ)次方加一等於零",
        "大寫 E 等於大寫 V 加小寫 v",
        "這個偏差不大",
        "他叉腰站在那邊",
    ]
}
