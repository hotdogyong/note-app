import Foundation
import NaturalLanguage

// VoiceText.swift（v12.17.70）：新的語音模型聽完一句之後的文字處理，全部在 iPad 上、不用網路。
// ・HantTable：模型有時會吐簡體字，轉成台灣的繁體（對照表 tools/s2t.txt，從 OpenCC 挑出來的）
// ・SoundIndex：詞庫裡的詞被聽成同音字（「流數定理」「折機定理」）就改回來；也找「聽起來很像」的詞，再聽一次時當提示
// ・VoicePick：挑這一句用得到的幾十個詞給模型。整份詞庫一次給，一句會慢十倍、一般的句子反而變差（2026-12-24 量過）
// 這個檔案只用 Foundation、NaturalLanguage，可以在 Mac 上單獨編譯測試。

// MARK: - 簡體轉繁體

struct HantTable: Sendable {
    private var only: [Character: Character] = [:]        // 只有簡體才有的字
    private var both: [Character: Character] = [:]        // 繁體也有的字（后、里、几）：整句有簡體字才轉
    private var taiwan: [Character: Character] = [:]      // 裏→裡、爲→為：每句都轉
    private var phrases: [String: String] = [:]
    private static let longest = 5

    static let shared = HantTable(url: Bundle.main.url(forResource: "s2t", withExtension: "txt"))

    init(url: URL?) {
        guard let url = url, let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        var part = ""
        for line in text.split(separator: "\n") {
            if line.hasPrefix("#") { part = String(line.dropFirst()); continue }
            if part == "phrase" {
                let p = line.split(separator: "\t")
                if p.count == 2 { phrases[String(p[0])] = String(p[1]) }
                continue
            }
            let c = Array(line)
            guard c.count == 2 else { continue }
            switch part {
            case "only": only[c[0]] = c[1]
            case "both": both[c[0]] = c[1]
            case "tw": taiwan[c[0]] = c[1]
            default: break
            }
        }
    }

    var isEmpty: Bool { only.isEmpty }

    func convert(_ s: String) -> String {
        var c = Array(s)
        if c.contains(where: { only[$0] != nil }) {
            var out: [Character] = []
            out.reserveCapacity(c.count)
            var i = 0
            outer: while i < c.count {
                var n = min(Self.longest, c.count - i)
                while n >= 2 {
                    if let t = phrases[String(c[i ..< i + n])] {
                        out.append(contentsOf: t)
                        i += n
                        continue outer
                    }
                    n -= 1
                }
                out.append(only[c[i]] ?? both[c[i]] ?? c[i])
                i += 1
            }
            c = out
        }
        // 「于」整句都是繁體時分不出來（等于、大于）：筆記裡不會是姓氏，一律改。夸克的夸本來就是這個字
        let t = String(c.map { $0 == "于" ? "於" : (taiwan[$0] ?? $0) }).replacingOccurrences(of: "誇克", with: "夸克")
        return Self.taiwanTerms(t)
    }

    /// 大陸的物理譯名 → 使用者筆記裡用的（模型偶爾會這樣寫）
    private static let terms: [(String, String)] = [
        ("概率", "機率"), ("幾率", "機率"), ("薛定諤", "薛丁格"), ("薛定鄂", "薛丁格"), ("哈密爾頓", "哈密頓"), ("漢密爾頓", "哈密頓"),
        ("麥克斯韋", "馬克士威"), ("麥克斯威", "馬克士威"), ("馬克斯威爾", "馬克士威"), ("玻爾茲曼", "波茲曼"), ("波爾茲曼", "波茲曼"),
        ("洛倫茲", "勞侖茲"), ("洛侖茲", "勞侖茲"), ("勞倫茲", "勞侖茲"), ("勞倫斯變換", "勞侖茲變換"), ("傅里葉", "傅立葉"), ("傅利葉", "傅立葉"),
        ("泡利", "包立"), ("泊松", "帕松"), ("斯托克斯", "史托克斯"), ("本征", "本徵"), ("特征", "特徵"), ("幺正", "么正"), ("厄密", "厄米"),
        ("矢量", "向量"), ("標量", "純量"), ("勢阱", "位能井"), ("勢壘", "位能障"), ("勢能", "位能"), ("電勢", "電位"), ("隧穿", "穿隧"),
        ("坐標", "座標"), ("占據", "佔據"), ("恒等", "恆等"), ("守恒", "守恆"), ("永恒", "永恆"),
    ]

    static func taiwanTerms(_ s: String) -> String {
        var t = s
        for (a, b) in terms where t.contains(a) { t = t.replacingOccurrences(of: a, with: b) }
        return t.replacingOccurrences(of: "史史托克斯", with: "史托克斯")
    }
}

// MARK: - 同音改字

/// 一個字的讀音
struct Syllable: Sendable, Equatable {
    var toned: String        // 有聲調（liú）
    var plain: String        // 沒有聲調，捲舌、前後鼻音不分（台灣口音常混在一起）
    var initial: String
    var final: String

    init?(_ c: Character) {
        guard Self.isHan(c) else { return nil }
        let m = NSMutableString(string: String(c))
        guard CFStringTransform(m, nil, kCFStringTransformMandarinLatin, false) else { return nil }
        toned = (m as String).lowercased()
        CFStringTransform(m, nil, kCFStringTransformStripDiacritics, false)
        var p = (m as String).lowercased()
        guard let f = p.first, f.isASCII, f.isLetter else { return nil }
        for (a, b) in [("zh", "z"), ("ch", "c"), ("sh", "s")] where p.hasPrefix(a) { p = b + p.dropFirst(2) }
        for (a, b) in [("ing", "in"), ("eng", "en")] where p.hasSuffix(a) { p = p.dropLast(3) + b }
        plain = p
        let cut = p.firstIndex(where: { "aeiouv".contains($0) }) ?? p.endIndex
        initial = String(p[..<cut])
        final = String(p[cut...])
    }

    static func isHan(_ c: Character) -> Bool {
        guard let u = c.unicodeScalars.first else { return false }
        return (0x4E00...0x9FFF).contains(u.value)
    }

    /// 0＝同音、0.5＝聲母或韻母一樣、1＝不像
    static func cost(_ a: Syllable?, _ b: Syllable?) -> Double {
        guard let a = a, let b = b else { return 1 }
        if a.plain == b.plain { return 0 }
        if a.final == b.final || (!a.initial.isEmpty && a.initial == b.initial) { return 0.5 }
        return 1
    }
}

/// 詞庫的讀音表：開始講話時建一次
struct SoundIndex: Sendable {
    struct Entry: Sendable {
        var text: String
        var chars: [Character]
        var sounds: [Syllable]
    }
    let entries: [Entry]                 // 全部是中文、兩個字以上的詞，長的在前面
    let known: Set<String>

    init(terms: [String]) {
        var seen = Set<String>()
        var list: [Entry] = []
        for t in terms where seen.insert(t).inserted {
            let c = Array(t)
            guard c.count >= 2, c.count <= 12 else { continue }
            let s = c.compactMap { Syllable($0) }
            guard s.count == c.count else { continue }
            list.append(Entry(text: t, chars: c, sounds: s))
        }
        entries = list.sorted { $0.chars.count > $1.chars.count }
        known = Set(list.map(\.text))
    }

    /// 本來就常單獨用的字：剩下的部分自己是一個詞的話就不改（「這個數和函數」不可以變成「這個數核函數」）
    private static let plainWords = Set("的是在和與及跟就不為以可會要這那一二兩三四五六七八九十百千零半了也有到從對把被讓給很都又或而且但所因此其幾個我你他她它們嗎呢吧啊喔呀先再還只用當做叫說看去來上下裡外中")

    /// 把聽成同音字的詞改回來。context：這一頁、這一本裡有寫到的詞（兩個字的詞要更確定才改）
    func repair(_ s: String, context: Set<String> = []) -> String {
        var c = Array(s)
        guard c.count >= 2 else { return s }
        let sounds = c.map { Syllable($0) }
        let (starts, ends) = Self.wordEdges(s, count: c.count)
        var locked = right(c)                                      // 本來就對的詞、改過的地方不再動
        for e in entries {
            let n = e.chars.count
            guard n <= c.count else { continue }
            var i = 0
            while i + n <= c.count {
                defer { i += 1 }
                let r = i ..< i + n
                guard starts.contains(i), ends.contains(i + n), zip(r, e.sounds).allSatisfy({ sounds[$0]?.plain == $1.plain }) else { continue }
                let diff = r.filter { c[$0] != e.chars[$0 - i] }
                guard !diff.isEmpty, diff.allSatisfy({ !locked[$0] }) else { continue }
                // 五個字以上整串同音不會是碰巧（其一直分解＝奇異值分解）；短的不敢直接改，交給 similar 再聽一次
                if n < 5, diff.contains(where: { Self.plainWords.contains(c[$0]) }), Self.restIsWord(r, without: diff, starts: starts, ends: ends) { continue }
                if n == 2 {
                    let sameTone = zip(r, e.sounds).allSatisfy { sounds[$0]?.toned == $1.toned }
                    let isWord = !(starts.contains(i + 1))          // 斷詞覺得這兩個字是一個詞
                    let near = context.contains(e.text)
                    guard isWord ? (sameTone && near) : (sameTone || near) else { continue }
                    if diff.contains(where: { Self.plainWords.contains(c[$0]) }) { continue }
                }
                for k in r { c[k] = e.chars[k - i]; locked[k] = true }
            }
        }
        return String(c)
    }

    /// 哪些字在「本來就寫對的詞」裡面
    private func right(_ c: [Character]) -> [Bool] {
        var out = [Bool](repeating: false, count: c.count)
        for e in entries {
            var i = 0
            while i + e.chars.count <= c.count {
                if c[i] == e.chars[0], Array(c[i ..< i + e.chars.count]) == e.chars {
                    for k in i ..< i + e.chars.count { out[k] = true }
                    i += e.chars.count
                } else { i += 1 }
            }
        }
        return out
    }

    /// 斷詞的邊界（第幾個字開始、結束）
    private static func wordEdges(_ s: String, count: Int) -> (Set<Int>, Set<Int>) {
        let t = NLTokenizer(unit: .word)
        t.string = s
        t.setLanguage(.traditionalChinese)
        var a = Set<Int>(), b = Set<Int>()
        var at = s.startIndex
        var n = 0
        t.enumerateTokens(in: s.startIndex ..< s.endIndex) { r, _ in
            n += s.distance(from: at, to: r.lowerBound)
            a.insert(n)
            n += s.distance(from: r.lowerBound, to: r.upperBound)
            b.insert(n)
            at = r.upperBound
            return true
        }
        return (a, b)
    }

    /// 拿掉改的那幾個字，剩下連在一起的（兩個字以上）是不是斷詞裡的一個詞
    private static func restIsWord(_ r: Range<Int>, without diff: [Int], starts: Set<Int>, ends: Set<Int>) -> Bool {
        var i = r.lowerBound
        while i < r.upperBound {
            if diff.contains(i) { i += 1; continue }
            var j = i
            while j < r.upperBound, !diff.contains(j) { j += 1 }
            if j - i >= 2, starts.contains(i), ends.contains(j), !(i + 1 ..< j).contains(where: { starts.contains($0) }) { return true }
            i = j
        }
        return false
    }

    /// 聽起來很像、但字不一樣的詞：再聽一次的時候當提示。最像的在前面
    func similar(to s: String, limit: Int = 12) -> [String] {
        let chars = Array(s)
        let sounds = chars.map { Syllable($0) }
        guard sounds.count >= 2 else { return [] }
        let (starts, ends) = Self.wordEdges(s, count: chars.count)
        // 斷詞斷成單獨一個字、又不是平常會單獨用的字：那裡多半聽錯了
        //（已經寫對的詞裡面的字不算：拉普拉斯方程的「斯」）
        let fine = right(chars)
        let odd = chars.indices.filter { !fine[$0] && starts.contains($0) && ends.contains($0 + 1) && sounds[$0] != nil && !Self.plainWords.contains(chars[$0]) }
        var found: [(String, Double)] = []
        for e in entries where !s.contains(e.text) {
            let n = e.sounds.count
            guard n <= sounds.count else { continue }
            let most = n == 2 ? 0 : (n == 3 ? 0.5 : (n == 4 ? 1.0 : Double(n) * 0.3))   // 越短的詞要越像
            var best = most + 0.01
            for i in 0 ... sounds.count - n {
                var d = 0.0
                for k in 0 ..< n {
                    d += Syllable.cost(sounds[i + k], e.sounds[k])
                    if d >= best { break }
                }
                // 那一段本來就是詞庫裡的另一個詞（線積分／面積分）：不算聽錯
                // 三個字以上整串同音、repair 又不敢直接改的（化學是＝化學勢）：也再聽一次
                guard d < best, !known.contains(String(chars[i ..< i + n])) else { continue }
                if odd.contains(where: { $0 >= i && $0 < i + n }) || (d == 0 && n >= 3 && !(i ..< i + n).allSatisfy { fine[$0] }) { best = d }
            }
            if best <= most { found.append((e.text, best / Double(n) - Double(n) * 0.01)) }
        }
        return found.sorted { $0.1 < $1.1 }.prefix(limit).map(\.0)
    }
}

// MARK: - 英文術語：比子音

/// 英文聽錯時母音常常亂掉，子音的順序大致還在：eigenvalue（knfl）↔ token value（tknfl）
struct EnglishIndex: Sendable {
    struct Entry: Sendable { var text: String; var key: [Character]; var letters: [Character]; var words: Int }
    let entries: [Entry]
    let byLength: [String]               // 小寫、長的在前面
    let known: Set<String>

    init(terms: [String]) {
        var seen = Set<String>()
        let list: [Entry] = terms.compactMap { t in
            guard t.contains(where: { $0.isASCII && $0.isLetter }), !t.contains(where: { Syllable.isHan($0) }),
                  seen.insert(t.lowercased()).inserted else { return nil }
            let k = Self.key(t)
            guard k.count >= 4 else { return nil }           // 太短的（spin、curl）很難比，模型自己也聽得懂
            return Entry(text: t, key: k, letters: Self.letters(t), words: Self.words(t).count)
        }
        entries = list
        byLength = seen.sorted { $0.count > $1.count }
        known = seen
    }

    static func words(_ s: String) -> [String] {
        s.split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0 == "'")) }).map(String.init)
    }

    static func letters(_ s: String) -> [Character] { s.lowercased().filter { $0.isASCII && $0.isLetter } }

    /// 子音骨架：發音接近的算同一個（b p、d t、g k、v f、z s）
    static func key(_ s: String) -> [Character] {
        var t = s.lowercased().filter { $0.isASCII && $0.isLetter }
        for (a, b) in [("sch", "s"), ("tion", "sn"), ("sion", "sn"), ("tch", "k"), ("sh", "s"), ("ch", "k"), ("ph", "f"), ("gh", "g"),
                       ("th", "t"), ("ck", "k"), ("dge", "k"), ("kn", "n"), ("wr", "r"), ("qu", "k"), ("x", "ks"), ("ce", "s"), ("ci", "s"), ("cy", "s")] {
            t = t.replacingOccurrences(of: a, with: b)
        }
        var out: [Character] = []
        for c in t {
            let m: Character
            switch c {
            case "a", "e", "i", "o", "u", "y", "w", "h": continue
            case "b": m = "p"
            case "d": m = "t"
            case "g", "c", "q", "j": m = "k"
            case "v": m = "f"
            case "z": m = "s"
            default: m = c
            }
            if out.last != m { out.append(m) }
        }
        return out
    }

    func similar(to s: String, limit: Int = 6) -> [String] {
        let low = s.lowercased()
        // 已經聽對的術語先遮掉（boundary condition 不用再拿去跟 initial condition 比）
        var rest = low
        for e in byLength where rest.contains(e) { rest = rest.replacingOccurrences(of: e, with: "，") }
        // 連在一起的英文字（中間沒有中文）各自比
        var runs: [[String]] = []
        for part in rest.split(whereSeparator: { Syllable.isHan($0) || "，。、！？,.!?；：$".contains($0) }) {
            runs.append(Self.words(String(part)))
        }
        var found: [(text: String, score: Double, at: ClosedRange<Int>)] = []
        for e in entries where !low.contains(e.text.lowercased()) {
            var best = 1.0, at = 0 ... 0
            for (r, w) in runs.enumerated() where !w.isEmpty {
                for a in 0 ..< w.count {
                    for b in a ..< min(w.count, a + e.words + 1) {
                        let text = w[a ... b].joined()
                        let k = Self.key(text)
                        guard abs(k.count - e.key.count) <= e.key.count / 2 else { continue }
                        // 子音像、拼字也要有一點像（只看子音的話 network 會像 entropy）
                        let sound = Double(Self.distance(k, e.key)) / Double(e.key.count)
                        guard sound < 0.51 else { continue }
                        let spell = Double(Self.distance(Self.letters(text), e.letters)) / Double(e.letters.count)
                        // 子音幾乎一樣的，拼字差多一點也算（Grafix＝Griffiths）
                        let score = sound <= 0.2 && spell <= 0.6 ? min((sound + spell) / 2, 0.36) : (sound + spell) / 2
                        if score < best { best = score; at = r * 1000 + a ... r * 1000 + b }
                    }
                }
            }
            if best <= 0.36 { found.append((e.text, best, at)) }
        }
        // 「clubs golden」像 Clebsch-Gordan，裡面的 golden 就不要再拿去當 Goldstein
        let kept = found.filter { x in !found.contains { $0.score <= x.score && $0.at != x.at && $0.at.lowerBound <= x.at.lowerBound && $0.at.upperBound >= x.at.upperBound } }
        return kept.sorted { $0.score < $1.score }.prefix(limit).map(\.text)
    }

    static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var p = Array(0 ... b.count)
        for (i, x) in a.enumerated() {
            var q = [i + 1]
            for (j, y) in b.enumerated() { q.append(min(p[j + 1] + 1, q[j] + 1, p[j] + (x == y ? 0 : 1))) }
            p = q
        }
        return p[b.count]
    }
}

// MARK: - 內建的常用詞

enum VoiceGlossary {
    /// tools/voice_glossary.txt：物理、數學的常用詞（使用者看不到；他自己的詞庫是 VoiceWords）
    static let words: [String] = parse(Bundle.main.url(forResource: "voice_glossary", withExtension: "txt"))

    static func parse(_ url: URL?) -> [String] {
        guard let url = url, let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").filter { !$0.hasPrefix("#") }.flatMap { $0.split(separator: "、") }
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

// MARK: - 一段文字裡有哪些詞

/// 整段只掃一次：看每個位置開頭的兩個字對不對得到某個詞。
/// 一個詞一個詞去找的話，整本 6 萬字的筆記要 11 秒（2026-12-24 量的），第一句會等很久
struct TermFinder: Sendable {
    private var heads: [UInt32: [(units: [UInt16], index: Int)]] = [:]

    init(_ terms: [String]) {
        for (i, t) in terms.enumerated() {
            let u = Self.units(t)
            guard u.count >= 2 else { continue }
            heads[UInt32(u[0]) << 16 | UInt32(u[1]), default: []].append((u, i))
        }
    }

    func found(in text: String) -> Set<Int> {
        let u = Self.units(text)
        var out = Set<Int>()
        guard u.count >= 2 else { return out }
        for i in 0 ..< u.count - 1 {
            guard let list = heads[UInt32(u[i]) << 16 | UInt32(u[i + 1])] else { continue }
            for (w, k) in list where !out.contains(k) && i + w.count <= u.count && w.indices.allSatisfy({ w[$0] == u[i + $0] }) { out.insert(k) }
        }
        return out
    }

    /// 英文不分大小寫
    private static func units(_ s: String) -> [UInt16] { s.utf16.map { $0 >= 65 && $0 <= 90 ? $0 + 32 : $0 } }
}

// MARK: - 挑詞

/// 這一次講話用到的詞：開始時建一次（在背景），之後每一句拿來挑
struct VoicePick: Sendable {
    let sound: SoundIndex
    let english: EnglishIndex
    let nearby: [String]                 // 這一頁、這一本裡寫過的詞，近的在前面
    let context: Set<String>

    /// words：整份詞庫；near：附近寫的字；book：整本寫的字
    init(words: [String], near: String = "", book: String = "") {
        let mined = Self.englishTerms(in: near, limit: 12)
        let all = words + mined
        let han = SoundIndex(terms: all), latin = EnglishIndex(terms: all)
        let candidates = han.entries.map(\.text) + latin.entries.map(\.text)
        let finder = TermFinder(candidates)
        let here = finder.found(in: near), there = finder.found(in: book)
        var picked: [String] = []
        // 長的先看（「無限深方位能井」在的時候不用再放「位能井」）
        func take(_ found: Set<Int>, _ limit: Int) {
            for i in found.sorted() where picked.count < limit {
                let t = candidates[i]
                if !picked.contains(where: { $0.contains(t) }) { picked.append(t) }
            }
        }
        take(here, 16)
        take(there, 24)
        sound = han
        english = latin
        nearby = picked
        context = Set(here.union(there).filter { $0 < han.entries.count }.map { candidates[$0] })
    }

    /// 第一次聽：剛剛講過的、附近寫過的詞
    func first(recent: [String] = []) -> [String] {
        Array((recent + nearby.filter { !recent.contains($0) }).prefix(24))
    }

    /// 一句話裡有哪些術語（下一句當提示）
    func terms(in text: String) -> [String] {
        let low = text.lowercased()
        var out: [String] = []
        for t in sound.entries.map(\.text) + english.entries.map(\.text) where low.contains(t.lowercased()) && !out.contains(where: { $0.contains(t) }) {
            out.append(t)
        }
        return out
    }

    /// 第一次聽完：有「聽起來很像、但字不一樣」的詞才需要再聽一次。回空的＝不用
    func second(heard: String) -> [String] {
        let more = (aboutBook(heard) ? Self.authors : []) + sound.similar(to: heard) + english.similar(to: heard)
        var seen = Set(nearby)
        let new = more.filter { seen.insert($0).inserted }
        if Self.spokenMath(heard) { return new + Self.mathWords + Array(nearby.prefix(8)) }
        return new.isEmpty ? [] : new + nearby.prefix(16)
    }

    /// 「Great Fifth 第四章」：英文後面接第幾章、第幾題就是在講課本，帶著常見的作者名字再聽一次（Griffiths 很常聽錯）
    static let authors = ["Griffiths", "Jackson", "Goldstein", "Sakurai", "Marion", "Boas", "Kreyszig", "Reif", "Kittel", "Shankar"]

    private func aboutBook(_ s: String) -> Bool {
        guard let r = s.range(of: "[A-Za-z][A-Za-z' -]* ?的?(第[一二三四五六七八九十百0-9]+[章節題頁]|課本|習題)", options: .regularExpression) else { return false }
        let name = EnglishIndex.words(String(s[r])).joined(separator: " ").lowercased()
        return name.count >= 3 && !english.known.contains(name) && !Self.authors.contains { name.hasSuffix($0.lowercased()) }
    }

    /// 念數學式時希臘字母、函數名最容易聽錯（theta 聽成 tap）：帶著常用的念法再聽一次。
    /// 要給整段念法才有用，只給單字差很多（2026-12-24 比過：小模型 18 句多對 5 句，大模型錯的那句也對了）
    static let mathWords = ["sin 平方 theta", "cos 平方 theta", "四 pi epsilon 零", "h bar omega", "偏 f 偏 x", "e 的 i k x 次方", "x dot", "delta x"]

    /// 聽起來像在念數學式
    static func spokenMath(_ s: String) -> Bool {
        let marks = ["平方", "次方", "分之", "根號", "積分從", "除以", "乘以"].reduce(0) { $0 + s.components(separatedBy: $1).count - 1 }
        let names: Set<String> = ["sin", "cos", "tan", "exp", "log", "theta", "phi", "psi", "omega", "lambda", "epsilon", "delta", "alpha", "beta", "gamma", "sigma", "bar", "dot"]
        let symbol = EnglishIndex.words(s).contains { $0.count <= 2 || names.contains($0.lowercased()) } || s.contains { "αβγδεθλμπσφψωΔΩℏ²³".contains($0) }
        return marks >= 2 || (symbol && (marks == 1 || s.contains("等於")))
    }

    func repair(_ s: String) -> String { sound.repair(s, context: context) }

    /// 兩次聽的合在一起：照第二次的，但第一次已經聽對的術語、標點照第一次（給了提示會把「鏡像法」聽成「徑向法」）
    func merge(first: String, second: String) -> String {
        let a = Self.tokens(first), b = Self.tokens(second)
        guard !a.isEmpty, !b.isEmpty, b.count <= a.count * 3 / 2 + 8, a.count < 400, b.count < 400 else { return first }
        let kept = knownTokens(a)
        // 最長共同的部分
        var l = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                l[i][j] = Self.same(a[i], b[j]) ? l[i + 1][j + 1] + 1 : max(l[i + 1][j], l[i][j + 1])
            }
        }
        var out = "", i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, Self.same(a[i], b[j]) {
                out += kept[i] ? a[i] : b[j]
                i += 1; j += 1
                continue
            }
            // 不一樣的一段：a[i0..<i] ↔ b[j0..<j]
            let i0 = i, j0 = j
            while i < a.count || j < b.count {
                if i < a.count, j < b.count, Self.same(a[i], b[j]) { break }
                if j >= b.count || (i < a.count && l[i + 1][j] >= l[i][j + 1]) { i += 1 } else { j += 1 }
            }
            let was = a[i0 ..< i], now = b[j0 ..< j]
            let marksOnly = (was + now).allSatisfy { $0.allSatisfy { !$0.isLetter && !$0.isNumber } }
            // 只多出幾個字、緊接在已經聽對的術語後面（電偶極→電偶極矩）也不要
            let known = (i0 ..< i).contains { kept[$0] } || (was.isEmpty && i0 > 0 && kept[i0 - 1])
            out += (marksOnly || known ? was : now).joined()
        }
        return out
    }

    private static func same(_ a: String, _ b: String) -> Bool { a == b || a.lowercased() == b.lowercased() }

    /// 英文、數字一個字一塊，中文、標點一個一塊
    private static func tokens(_ s: String) -> [String] {
        var out: [String] = []
        var word = ""
        for c in s {
            if c.isASCII, c.isLetter || c.isNumber { word.append(c); continue }
            if !word.isEmpty { out.append(word); word = "" }
            out.append(String(c))
        }
        if !word.isEmpty { out.append(word) }
        return out
    }

    /// 每一塊是不是在詞庫的詞裡面
    private func knownTokens(_ t: [String]) -> [Bool] {
        var flags = [Bool](repeating: false, count: t.count)
        for i in t.indices {
            var s = ""
            for j in i ..< min(t.count, i + 14) {
                s += t[j]
                if s.count >= 2, sound.known.contains(s) || english.known.contains(s.lowercased()) {
                    for k in i ... j { flags[k] = true }
                }
            }
        }
        return flags
    }

    /// 附近寫的英文術語（不含 $ 裡的數學式、網址）
    static func englishTerms(in text: String, limit: Int) -> [String] {
        var plain = ""
        for (i, part) in text.components(separatedBy: "$").enumerated() where i % 2 == 0 { plain += part + " " }
        var count: [String: Int] = [:]
        var order: [String] = []
        for line in plain.split(whereSeparator: { Syllable.isHan($0) || $0.isNewline || "，。、（）()；：:;,.!?/|*_#`[]{}<>=+".contains($0) }) {
            let w = line.split(separator: " ").map(String.init).filter { $0.allSatisfy { $0.isASCII && ($0.isLetter || "'-".contains($0)) } }
            guard !w.isEmpty, w.count <= 3, w.count == line.split(separator: " ").count else { continue }
            let t = w.joined(separator: " ")
            guard t.count >= 4, t.count <= 32, !["http", "https", "html", "frac", "text", "left", "right"].contains(t.lowercased()) else { continue }
            if count[t] == nil { order.append(t) }
            count[t, default: 0] += 1
        }
        return Array(order.prefix(limit))
    }
}
