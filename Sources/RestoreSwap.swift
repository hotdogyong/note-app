import Foundation

// RestoreSwap.swift（v12.17.75）：整份還原的最後一步——把現在的筆記換成備份裡的。只用 Foundation，可以在 Mac 上單獨編譯測試。
//
// 為什麼要等重開 App 才換：寵物、番茄鐘、詞庫這些把資料放在記憶體裡，App 開著的時候換，它們下次一存就把還原好的蓋掉。
// 所以先把備份解到旁邊、每個檔都核對過，記下「下次打開要換」；重開時在讀任何資料之前換。
// 換＝改名（不用複製，很快、不佔空間）。原本的整份搬到「還原前-日期」，不刪，可以再換回來。
// 每一步都先寫下做到哪：換到一半被關掉，下次打開接著做；有一個搬不動就整個退回原樣。

enum RestoreSwap {
    struct Plan: Codable, Equatable {
        /// out：把現在的搬出去、in：把備份的搬進來、undo：把搬進來的拿走、back：把原本的搬回來
        var phase = "out"
        var staged: String           // 要換上去的那個資料夾（在 home 裡）
        var keep: String             // 原本的搬到哪個資料夾（在 home 裡）
        var why: String?             // 退回的原因
    }

    enum Outcome: Equatable {
        case nothing                 // 沒有要換的
        case done(keep: String)
        case failed(String)          // 沒換成，已經是原本的樣子
        case stuck(String)           // 退回也沒做完（下次打開會再試）
    }

    static let keepPrefix = "還原前-"
    static let readyName = "準備好的備份"

    /// 系統自己的東西：不搬、也不從備份拿回來
    static func skip(_ top: String) -> Bool { top.hasPrefix(".") || top == "Inbox" }

    static func planURL(_ home: URL) -> URL { home.appendingPathComponent("要換的.json") }

    /// 記下「下次打開要換成這一份」
    static func schedule(_ staged: String, home: URL, now: Date = Date()) throws {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        let base = keepPrefix + f.string(from: now)
        var name = base, k = 2
        while FileManager.default.fileExists(atPath: home.appendingPathComponent(name).path) {      // 不可以跟已經留著的同名
            name = "\(base)-\(k)"
            k += 1
        }
        try save(Plan(staged: staged, keep: name), home)
    }

    static func cancel(home: URL) { try? FileManager.default.removeItem(at: planURL(home)) }

    static func plan(_ home: URL) -> Plan? {
        guard let d = try? Data(contentsOf: planURL(home)) else { return nil }
        return try? JSONDecoder().decode(Plan.self, from: d)
    }

    private static func save(_ p: Plan, _ home: URL) throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try JSONEncoder().encode(p).write(to: planURL(home), options: .atomic)
    }

    /// 資料夾裡的東西（「.」開頭的、Inbox 是系統的，不碰）
    private static func items(_ dir: URL) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: dir.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { !skip($0.lastPathComponent) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// 打開 App 最前面叫一次
    static func run(home: URL, documents: URL,
                    move: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }) -> Outcome {
        guard var p = plan(home) else { return .nothing }
        let fm = FileManager.default
        let staged = home.appendingPathComponent(p.staged, isDirectory: true)
        let keep = home.appendingPathComponent(p.keep, isDirectory: true)
        func all(from a: URL, to b: URL) throws {
            try fm.createDirectory(at: b, withIntermediateDirectories: true)
            for item in try items(a) { try move(item, b.appendingPathComponent(item.lastPathComponent)) }
        }
        func next(_ phase: String) throws { p.phase = phase; try save(p, home) }

        if p.phase == "out" || p.phase == "in" {
            do {
                if p.phase == "out" {
                    // 要換上去的不見了（或是空的）：什麼都不要動
                    guard fm.fileExists(atPath: staged.appendingPathComponent("_App資料/library.json").path) else {
                        cancel(home: home)
                        return .failed("準備好的備份不見了")
                    }
                    try all(from: documents, to: keep)
                    try next("in")
                }
                try all(from: staged, to: documents)
                cancel(home: home)
                if (try? items(staged))?.isEmpty == true { try? fm.removeItem(at: staged) }
                return .done(keep: p.keep)
            } catch {
                p.why = error.localizedDescription
                p.phase = p.phase == "in" ? "undo" : "back"
                try? save(p, home)
            }
        }
        // 退回原樣
        do {
            if p.phase == "undo" {
                try all(from: documents, to: staged)
                try next("back")
            }
            try all(from: keep, to: documents)
            cancel(home: home)
            if (try? items(keep))?.isEmpty == true { try? fm.removeItem(at: keep) }
            return .failed(p.why ?? "搬不動")
        } catch {
            return .stuck(p.why ?? error.localizedDescription)
        }
    }

    /// 留著的「還原前」有哪些，新的在前面
    static func kept(_ home: URL) -> [String] {
        ((try? items(home)) ?? []).map(\.lastPathComponent).filter { $0.hasPrefix(keepPrefix) }.sorted(by: >)
    }
}
