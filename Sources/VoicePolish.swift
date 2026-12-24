import Foundation
import FoundationModels
import UIKit

/// AI 整理語音（v12.17.16；使用者選 Apple 智慧，像 Typeless）：交給 iPad 內建的模型拿掉贅字、處理改口、口述數學式轉 $…$。
/// v12.17.70：新的語音模型本來就聽得準，只有規則處理不了的句子才叫它（worthIt），而且改壞了（術語不見、多出內容）就不用（sane）。
/// 不能用（沒開 Apple 智慧、不支援、模型還沒下載）或超過 3 秒就照規則的結果。全部在 iPad 上跑，不上傳。
@Generable
struct PolishedSentence {
    @Guide(description: "整理好的這一句（繁體中文台灣用語；數學式用 $…$ 包起來）")
    var text: String
}

@MainActor
enum VoicePolish {
    static let key = "voiceAIPolish"
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
    static var warned = false                      // 不能用的原因只在膠囊上提示一次

    /// nil＝可以用；不然是不能用的原因
    static func unavailableReason() -> String? {
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available:
            if !model.supportedLanguages.contains(where: { $0.languageCode?.identifier == "zh" }) {
                return "Apple 智慧還不支援中文"
            }
            return nil
        case .unavailable(let why):
            switch why {
            case .appleIntelligenceNotEnabled: return "沒開 Apple 智慧（設定 → Apple 智慧與 Siri）"
            case .deviceNotEligible: return "這台 iPad 不支援 Apple 智慧"
            case .modelNotReady: return "Apple 智慧的模型還在下載"
            @unknown default: return "Apple 智慧現在不能用"
            }
        }
    }

    /// 規則處理不了、值得請 Apple 智慧看一下的：還留著改口、贅字，或是有口述數學式卻沒轉成 $…$
    static func worthIt(_ s: String) -> Bool {
        // 「這樣不對，因為…」「不對稱」不是改口，不要問；清楚的改口規則已經處理掉了
        if ["啊不", "不對不對", "不是不是", "說錯", "我是說", "然後然後", "對對"].contains(where: { s.contains($0) }) { return true }
        guard !s.contains("$") else { return false }
        let math = ["平方", "次方", "分之", "根號", "除以", "乘以", "積分從", "下標", "偏微分"].filter { s.contains($0) }.count
        return math >= 2 && s.contains { $0.isASCII && $0.isLetter }
    }

    /// 改得合不合理：術語、英文字、數字都還在（改口的句子本來就會少掉一段，只看有沒有多出東西）
    static func sane(from: String, to: String) -> Bool {
        let old = Set(words(from)), new = Set(words(to))
        let latex: Set<String> = ["frac", "sqrt", "int", "sum", "partial", "hbar", "infty", "cdot", "times", "left", "right", "sin", "cos", "tan", "exp", "ln", "log",
                                  "alpha", "beta", "gamma", "delta", "epsilon", "theta", "lambda", "mu", "nu", "pi", "rho", "sigma", "tau", "phi", "psi", "omega", "vec", "dot", "text"]
        guard new.subtracting(old).subtracting(latex).allSatisfy({ $0.count <= 2 }) else { return false }     // 多出沒講過的英文字
        let han = { (s: String) in s.filter { Syllable.isHan($0) }.count }
        if han(to) > han(from) + 2 { return false }
        let fixing = ["不對", "不是", "說錯", "我是說", "啊不"].contains { from.contains($0) }
        if fixing { return Double(han(to) + new.count) >= Double(han(from) + old.count) * 0.25 }
        // 本來就會不見的不算：贅字；變成數學式的話，念數學的那些字
        var rest = from
        for w in ["那個", "就是說", "然後", "對"] { rest = rest.replacingOccurrences(of: w, with: "") }
        if to.contains("$") {
            for w in ["大於等於", "小於等於", "等於", "加上", "乘以", "除以", "平方", "立方", "次方", "分之", "根號", "積分", "下標", "偏微分", "微分"] { rest = rest.replacingOccurrences(of: w, with: "") }
            rest = rest.filter { !"加減乘負的從到對偏零一二兩三四五六七八九十".contains($0) }
        }
        let names = old.filter { $0.count > 3 && !latex.contains($0) }
        return names.isSubset(of: new) && (han(rest) < 4 || Double(han(to)) >= Double(han(rest)) * 0.7)
    }

    private static func words(_ s: String) -> [String] {
        s.lowercased().split(whereSeparator: { !($0.isASCII && $0.isLetter) }).map(String.init)
    }

    static let instructions = """
        你負責整理語音聽寫的一句話，使用者是物理系學生，在寫物理、數學筆記。
        規則：
        1. 拿掉贅字和口頭禪（嗯、呃、那個、就是說、然後然後、對對對）。
        2. 處理改口：「答案是三，不對，是四」只留「答案是四」；「先算 x，啊不是，先算 y」只留「先算 y」。
        3. 口述的數學式改成 LaTeX，用 $…$ 包起來。例：「x 平方加 y 平方」→ $x^2+y^2$；「E 等於 q 除以四 pi epsilon 零 r 平方」→ $E=\\frac{q}{4\\pi\\epsilon_0 r^2}$。不是數學式的字照留。
        4. 其他的字一個都不要改：術語、英文照抄。不要改意思、不要加內容、不要回答問題、不要加句號。用繁體中文台灣用語。
        """

    /// 整理一句；不能用、失敗、超過 3 秒就回 nil（呼叫的人照規則轉換的結果）
    static func polish(_ sentence: String) async -> String? {
        guard enabled, unavailableReason() == nil else { return nil }
        let rules = instructions
        let result: String? = await withTaskGroup(of: String?.self) { group in
            group.addTask {
                // session 只在這個工作裡建立、用完就丟，不跨 actor 傳
                let session = LanguageModelSession(instructions: rules)
                do {
                    let r = try await session.respond(to: sentence, generating: PolishedSentence.self)
                    return r.content.text
                } catch {
                    return nil
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard var t = result?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        // 太離譜（比原文長很多＝自己加了內容；術語不見了）就不用
        if t.count > sentence.count * 2 + 24 || !sane(from: sentence, to: t) { return nil }
        while let last = t.last, "。．".contains(last) { t.removeLast() }
        return t
    }

    /// 沒有 AI 時的小規則（v12.17.18：使用者實測「偏尾分方程呃，不對是呃長尾分方程」）：
    /// 「呃」「嗯」整句拿掉（筆記裡不會用到這兩個字），再處理改口。
    /// v12.17.70：停頓用的「那個，」「就是說，」也拿掉（後面要有逗號才算；「那個方程」照留）
    static func dropFillers(_ s: String) -> String {
        var t = s
        if let r = try? NSRegularExpression(pattern: "(^|[，。？！])(?:(?:那個|就是說|就是|欸|啊|呃|嗯)[，、])+") {
            t = r.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "$1")
        }
        // 只拿掉字、留逗號（「方程呃，不對是」要留下「，不對是」給改口用），再把連續逗號併成一個
        for f in ["呃", "嗯"] { t = t.replacingOccurrences(of: f, with: "") }
        while t.contains("，，") { t = t.replacingOccurrences(of: "，，", with: "，") }
        t = t.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "，")))
        return selfCorrect(t)
    }

    /// 改口：「A，不對，是 B」→ 把 A 結尾跟 B 一樣長的那段換成 B（「答案是三，不對，是四」→「答案是四」；
    /// 「偏微分方程，不對是常微分方程」→「常微分方程」）。前面一定要有逗號，避免「這樣不對是因為…」被誤改
    static func selfCorrect(_ s: String) -> String {
        for m in ["，啊不對，是", "，啊不是，是", "，啊不，是", "，啊不對，", "，啊不是，", "，啊不，", "，不對不對，是", "，不對不對，",
                  "，不對，是", "，不對是", "，不對，", "，不是不是，", "，不是，是", "，我是說", "，我說錯了，"] {
            guard let r = s.range(of: m) else { continue }
            let before = String(s[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
            var after = String(s[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            if after.hasPrefix("是") { after.removeFirst() }
            guard !after.isEmpty else { return s }
            // 「…是 A，不對，是 B」：從最後一個「是」換起（A、B 差不多長才算）；不然換掉結尾一樣長的那段
            var fixed = before.count >= after.count ? String(before.dropLast(after.count)) + after : after
            if let i = before.lastIndex(of: "是"), abs(before.distance(from: i, to: before.endIndex) - 1 - after.count) <= 2 {
                fixed = String(before[...i]) + after
            }
            return selfCorrect(fixed)
        }
        // 前面沒停頓：「偏微分方程不對，是常微分方程」。兩邊最後兩個字以上一樣才算改口（「這樣不對，是因為…」不算）
        for m in ["不對，是", "不對是", "不是，是"] {
            guard let r = s.range(of: m) else { continue }
            let before = String(s[..<r.lowerBound]), after = String(s[r.upperBound...])
            let same = zip(before.reversed(), after.reversed()).prefix { $0.0 == $0.1 }.count
            guard same >= 2, same < after.count, before.count >= after.count else { continue }
            return selfCorrect(String(before.dropLast(after.count)) + after)
        }
        return s
    }
}

// MARK: - 自動學習（全部存在 iPad）

@MainActor
enum VoiceLearn {
    // 從修改學：語音打出來的字（方塊 → 語音產生的片段），使用者之後改掉 → 問要不要加進詞庫
    private static var produced: [UUID: [String]] = [:]
    private static var snapshot: [UUID: String] = [:]
    static let ignoredKey = "voiceLearnIgnored"

    static func record(box: UUID, inserted: String, fullText: String) {
        produced[box, default: []].append(inserted)
        snapshot[box] = fullText
    }

    static func forget(_ box: UUID) {
        produced[box] = nil
        snapshot[box] = nil
    }

    /// 整理好之後換掉了：記的是換過的
    static func replace(box: UUID, old: String, new: String, fullText: String) {
        if var list = produced[box], let i = list.lastIndex(of: old) { list[i] = new; produced[box] = list }
        snapshot[box] = fullText
    }

    /// 編輯結束：跟語音打完時比，找出被換掉的片段（1～8 字）
    static func suggestion(box: UUID, now: String) -> (String, String)? {
        guard let before = snapshot[box], let pieces = produced[box], before != now else { return nil }
        snapshot[box] = now
        let a = Array(before), b = Array(now)
        var pre = 0
        while pre < a.count, pre < b.count, a[pre] == b[pre] { pre += 1 }
        var suf = 0
        while suf < a.count - pre, suf < b.count - pre, a[a.count - 1 - suf] == b[b.count - 1 - suf] { suf += 1 }
        var from = Array(a[pre ..< (a.count - suf)])
        var to = Array(b[pre ..< (b.count - suf)])
        // 擴到詞的邊界：前後各補到中文字（只換一個字時，「特徵直」→「特徵值」要整個詞）
        let stops: Set<Character> = ["的", "是", "在", "和", "與", "了", "也", "就", "都", "把", "被", "從", "對", "向", "為", "而", "及", "或", "跟"]
        var lo = pre
        while lo > 0, from.count < 3, isWordChar(a[lo - 1]), !stops.contains(a[lo - 1]) {
            lo -= 1; from.insert(a[lo], at: 0); to.insert(a[lo], at: 0)
        }
        var hiA = a.count - suf
        while hiA < a.count, from.count < 2, isWordChar(a[hiA]), !stops.contains(a[hiA]) {
            from.append(a[hiA]); to.append(a[hiA]); hiA += 1
        }
        let f = String(from).trimmingCharacters(in: .whitespaces)
        let t = String(to).trimmingCharacters(in: .whitespaces)
        guard (1...8).contains(f.count), (1...8).contains(t.count), f != t,
              f.contains(where: isWordChar), t.contains(where: isWordChar),
              !f.contains("$"), !t.contains("$"),
              pieces.contains(where: { $0.contains(f) }) else { return nil }
        let ignored = UserDefaults.standard.stringArray(forKey: ignoredKey) ?? []
        if ignored.contains("\(f)→\(t)") { return nil }
        if VoiceWords.fixes.contains(where: { $0.0 == f }) { return nil }
        return (f, t)
    }

    static func isWordChar(_ c: Character) -> Bool {
        c.isLetter && !c.isWhitespace
    }

    static func ignore(_ f: String, _ t: String) {
        var list = UserDefaults.standard.stringArray(forKey: ignoredKey) ?? []
        list.append("\(f)→\(t)")
        UserDefaults.standard.set(list, forKey: ignoredKey)
    }

    /// 跳小提示：以後「f」自動改成「t」？
    static func ask(_ f: String, _ t: String) {
        let alert = UIAlertController(title: "語音詞庫", message: "以後「\(f)」自動改成「\(t)」？", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "不要", style: .cancel) { _ in ignore(f, t) })
        alert.addAction(UIAlertAction(title: "好", style: .default) { _ in _ = VoiceWords.add(["\(f) → \(t)"]) })
        Presenter.present(alert)
    }

    // 從筆記學：所有文字方塊的「中文（英文）」和 Markdown 標題 → 自動的提示清單（跟使用者自己的詞庫分開存）
    static let autoKey = "voiceAutoTerms"
    static let autoDateKey = "voiceAutoTermsDate"

    static var autoTerms: [String] {
        get { UserDefaults.standard.stringArray(forKey: autoKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: autoKey) }
    }

    /// 一個一個刪掉的（v12.17.71）：之後重新掃描也不要再加回來
    static let autoSkipKey = "voiceAutoSkipped"

    static func removeAuto(_ word: String) {
        autoTerms.removeAll { $0 == word }
        let d = UserDefaults.standard
        d.set((d.stringArray(forKey: autoSkipKey) ?? []).filter { $0 != word } + [word], forKey: autoSkipKey)
    }

    static func restoreAuto(_ word: String) {
        let d = UserDefaults.standard
        d.set((d.stringArray(forKey: autoSkipKey) ?? []).filter { $0 != word }, forKey: autoSkipKey)
        if !autoTerms.contains(word) { autoTerms.insert(word, at: 0) }
    }

    static func clearAuto() {
        autoTerms = []
        UserDefaults.standard.removeObject(forKey: autoDateKey)
    }

    /// 一天最多一次（App 進背景時）
    static func scanIfDue() {
        if let last = UserDefaults.standard.object(forKey: autoDateKey) as? Date, Date().timeIntervalSince(last) < 20 * 3600 { return }
        let hold = BackgroundHold("語音術語")
        Task { @MainActor in
            await scanNow()
            hold.end()
        }
    }

    /// v12.17.69：讀檔、找詞都在背景。以前每天第一次離開 App 時，在主執行緒把每一本都讀一遍（筆記本多的時候要好幾秒，
    /// 系統會覺得 App 沒反應、直接關掉）
    @discardableResult
    static func scanNow() async -> Int {
        let ids = Store.libraryCache.notebooks.filter { $0.deletedAt == nil }.map(\.id)
        let found = await Task.detached(priority: .utility) { () -> [String] in
            var found: [String] = []
            var seen = Set<String>()
            for id in ids {
                autoreleasepool {
                    for row in Store.peekNotebook(id).rows {
                        for page in row.pages {
                            for t in page.texts ?? [] {
                                for term in terms(in: t.text) where seen.insert(term).inserted { found.append(term) }
                            }
                        }
                    }
                }
            }
            return found
        }.value
        // v12.17.71：只排掉詞庫裡本來就有的。以前連上次學到的也排掉，每掃一次就整批不見、下一次才又回來
        let mine = Set(VoiceWords.own).union(UserDefaults.standard.stringArray(forKey: autoSkipKey) ?? [])
        autoTerms = Array(found.filter { !mine.contains($0) }.prefix(400))
        UserDefaults.standard.set(Date(), forKey: autoDateKey)
        return autoTerms.count
    }

    /// 一段文字裡的術語：「中文（英文）」的中文、Markdown 標題（# ～ ###，去掉符號、括號裡的英文）
    private nonisolated static let bilingual =
        try? NSRegularExpression(pattern: "([\\p{Han}]{2,10})\\s*[（(]\\s*[A-Za-z][A-Za-z0-9 '\\-]{1,40}[）)]")

    nonisolated static func terms(in text: String) -> [String] {
        var out: [String] = []
        let ns = text as NSString
        if let re = bilingual {
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                // 「超導體的庫柏對（Cooper pair）」只要「庫柏對」（v12.17.71）
                var term = ns.substring(with: m.range(at: 1))
                for lead in ["的", "稱為", "叫做", "就是"] {
                    if let r = term.range(of: lead, options: .backwards) { term = String(term[r.upperBound...]) }
                }
                if term.count >= 2 { out.append(term) }
            }
        }
        for line in text.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("#") else { continue }
            var h = t.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
            h = h.replacingOccurrences(of: "▍", with: "").replacingOccurrences(of: "*", with: "")
            if let p = h.firstIndex(where: { $0 == "（" || $0 == "(" }) { h = String(h[..<p]) }
            h = h.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "？?：:。")))
            if (2...12).contains(h.count), !h.contains("$"), h.contains(where: { ("\u{4E00}"..."\u{9FFF}").contains(String($0)) }) {
                out.append(h)
            }
        }
        return out
    }
}
