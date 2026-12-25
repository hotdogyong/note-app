import Foundation

// StudyLog.swift（v12.17.73，使用者：番茄鐘、行事曆看得到讀書時長和心情）
// 只有資料和算時間，不用 UIKit，可以在 Mac 上單獨編譯測試。計時、通知、存檔在 StudyCenter.swift。
// ・讀書時間＝番茄鐘在跑的時間＋沒開番茄鐘時真的在寫、在翻的時間；兩個不會重複算。
// ・存在 _App資料/讀書紀錄.json：{ "2026-12-25": { books: { 筆記本 id: 秒 }, rounds: […], mood: 0…2 } }

/// 一種番茄鐘：念幾分鐘、休息幾分鐘
struct StudyMode: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var focus: Int
    var rest: Int

    var title: String { "\(focus)／\(rest)" }
    /// 使用者要的兩種預設
    static let starters = [StudyMode(focus: 25, rest: 5), StudyMode(focus: 50, rest: 10)]
}

/// 念完（或提早結束）的一輪
struct StudyRound: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var start: Date
    var focus: Int                    // 預定念幾分鐘
    var seconds: Double               // 真的念了多久
    var done: Bool                    // 有念到時間到
    var book: String?                 // 開始時開著哪一本
}

enum StudyMood: Int, Codable, CaseIterable, Sendable {
    case good = 2, soso = 1, tired = 0

    static let allCases: [StudyMood] = [.good, .soso, .tired]
    var face: String { self == .good ? "😆" : self == .soso ? "🙂" : "😩" }
    var title: String { self == .good ? "很順" : self == .soso ? "普通" : "很累" }
}

struct StudyDay: Codable, Sendable {
    /// 筆記本 id → 念了幾秒；沒開筆記本（看紙本課本、別的 App）是空字串
    var books: [String: Double] = [:]
    /// 其中開著番茄鐘念的（每一本幾秒）
    var timed: [String: Double] = [:]
    var rounds: [StudyRound] = []
    var mood: StudyMood?
    /// 那天有念到目標
    var goal = false

    /// 一本一天不到 10 分鐘的不記（v12.17.74，使用者）：只是翻一下。秒數還是留著，念滿 10 分鐘就整段算進來
    static let least = 600.0
    /// 要列出來的，久的在前面
    var shown: [(key: String, value: Double)] { books.filter { $0.value >= Self.least }.sorted { $0.value > $1.value }.map { (key: $0.key, value: $0.value) } }
    /// 這天念了幾秒。不到 10 分鐘的那幾本不算；但是開著番茄鐘念的一定算（一輪裡換好幾本也不會變成 0）
    var seconds: Double { books.reduce(0) { $0 + ($1.value >= Self.least ? $1.value : timed[$1.key] ?? 0) } }
    var fullRounds: Int { rounds.filter(\.done).count }

    init() {}

    /// 以後加了新的欄位，舊的檔案照樣讀得出來
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        books = ((try? c.decodeIfPresent([String: Double].self, forKey: .books)) ?? nil) ?? [:]
        timed = ((try? c.decodeIfPresent([String: Double].self, forKey: .timed)) ?? nil) ?? [:]
        rounds = ((try? c.decodeIfPresent([StudyRound].self, forKey: .rounds)) ?? nil) ?? []
        mood = (try? c.decodeIfPresent(StudyMood.self, forKey: .mood)) ?? nil
        goal = ((try? c.decodeIfPresent(Bool.self, forKey: .goal)) ?? nil) ?? false
    }
}

/// 正在跑的那一輪。只記「什麼時候結束」，切到別的 App、關掉再打開都算得出來
struct StudyClock: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable { case focus, rest }

    var phase: Phase
    var mode: StudyMode
    /// 這一輪的編號（結束後又多念 5 分鐘，記在同一輪）
    var round = UUID()
    var began: Date
    var end: Date
    /// 多加了幾分鐘
    var added = 0
    var pausedAt: Date?
    var book: String?

    static func focus(_ mode: StudyMode, now: Date, book: String?) -> StudyClock {
        StudyClock(phase: .focus, mode: mode, began: now, end: now.addingTimeInterval(Double(mode.focus) * 60), book: book)
    }

    var total: Double { Double((phase == .focus ? mode.focus : mode.rest) + added) * 60 }
    func left(_ now: Date) -> Double { min(max(end.timeIntervalSince(pausedAt ?? now), 0), total) }
    /// 已經念了（休息了）幾秒，暫停的時間不算
    func done(_ now: Date) -> Double { total - left(now) }
    var running: Bool { pausedAt == nil }

    mutating func pause(_ now: Date) {
        if pausedAt == nil { pausedAt = min(now, end) }
    }

    mutating func resume(_ now: Date) {
        guard let p = pausedAt else { return }
        pausedAt = nil
        end = end.addingTimeInterval(now.timeIntervalSince(p))
    }

    mutating func add(_ minutes: Int) {
        added += minutes
        end = end.addingTimeInterval(Double(minutes) * 60)
    }

    /// 念完了又想多念幾分鐘：接著同一輪
    func again(_ minutes: Int, now: Date) -> StudyClock {
        var c = self
        c.added += minutes
        c.pausedAt = nil
        c.end = now.addingTimeInterval(Double(minutes) * 60)
        return c
    }

    enum Event: Equatable, Sendable {
        case focusDone(StudyClock)
        case restDone(StudyClock)
    }

    /// 時間到了就往下一段走。隔很久才回來的話，念書、休息都已經結束，一次走完
    static func advance(_ clock: StudyClock?, now: Date) -> (clock: StudyClock?, events: [Event]) {
        var clock = clock
        var events: [Event] = []
        while let c = clock, c.running, now >= c.end {
            if c.phase == .focus {
                events.append(.focusDone(c))
                clock = StudyClock(phase: .rest, mode: c.mode, round: c.round, began: c.end,
                                   end: c.end.addingTimeInterval(Double(c.mode.rest) * 60), book: c.book)
            } else {
                events.append(.restDone(c))
                clock = nil
            }
        }
        return (clock, events)
    }

    /// 寵物腳邊那一格：平常只跳分鐘，最後一分鐘才跳秒
    func text(_ now: Date) -> String {
        guard running else { return "暫停" }
        let s = left(now)
        return s > 60 ? "\(Int((s / 60).rounded(.up))) 分" : "\(Int(s.rounded(.up))) 秒"
    }
}

/// 沒開番茄鐘時的讀書時間（v12.17.76，使用者：超過五分鐘版面沒動就不算）。
/// 停下來的時候先記著不算；limit 秒以內又動了就整段算進去，超過就整段不要
struct StudyStill: Sendable {
    private(set) var waiting = 0.0
    private(set) var book: String?

    /// 每秒叫一次。now＝現在開著哪一本（沒開、不在 App 裡是 nil）；still＝多久沒動了。回傳要算進去的
    mutating func count(gap: Double, book now: String?, still: Double, limit: Double) -> (book: String, seconds: Double)? {
        if now != book {                                       // 換一本、關掉、離開 App：前一本等著的先結清
            let before = book, seconds = waiting
            book = now
            waiting = 0
            if let b = before, seconds > 0, still <= limit { return (b, seconds) }
            return nil
        }
        guard let b = book else { return nil }
        if gap > 0, gap < 3 { waiting += gap }
        if still > limit {
            waiting = 0
        } else if still < 1.5, waiting > 0 {
            defer { waiting = 0 }
            return (b, waiting)
        }
        return nil
    }
}

enum StudyText {
    /// 「3 小時 25 分」
    static func long(_ seconds: Double) -> String {
        let m = Int(seconds / 60)
        if m < 1 { return seconds > 0 ? "不到 1 分鐘" : "0 分鐘" }
        if m < 60 { return "\(m) 分鐘" }
        return m % 60 == 0 ? "\(m / 60) 小時" : "\(m / 60) 小時 \(m % 60) 分"
    }

    /// 月曆格子裡的：「2.5h」「40m」；不到 1 分鐘不寫
    static func short(_ seconds: Double) -> String {
        let m = Int(seconds / 60)
        if m < 1 { return "" }
        if m < 60 { return "\(m)m" }
        let h = (seconds / 360).rounded() / 10
        return h == h.rounded() ? "\(Int(h))h" : "\(h)h"
    }

    /// 月曆格子的深淺（0…1）：念越久越深，8 小時最深
    static func shade(_ seconds: Double) -> Double {
        guard seconds >= 60 else { return 0 }
        return min(0.14 + 0.76 * (seconds / 3600 / 8).squareRoot(), 0.9)
    }
}
