import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
@preconcurrency import UserNotifications

// StudyCenter.swift（v12.17.73）：番茄鐘計時、記讀書時間、時間到的通知。
// 算時間的規則在 StudyLog.swift；倒數畫在寵物腳邊（PetView.swift 的 PetClock），行事曆在 Logbook.swift。
// ・倒數只記「幾點結束」：切到別的 App、鎖螢幕、App 被關掉再打開都接得回來；人不在 App 裡由 iPad 的通知提醒。
// ・讀書時間每秒加一次在記憶體，30 秒、離開 App、有事發生時才寫檔。

@MainActor
final class StudyCenter: NSObject, ObservableObject {
    static let shared = StudyCenter()

    struct Saved: Codable, Sendable {
        var modes = StudyMode.starters
        /// 每天想念幾分鐘；0＝不要目標
        var goal = 240
        /// 時間到響一聲
        var sound = true
        /// 休息完自動開始下一輪
        var autoNext = false
        /// 晚上問今天的心情；哪一天問過了
        var askMood = true
        var asked = ""
        var clock: StudyClock?
        /// 念書時放的歌單（Apple Music；StudyMusic.swift）、隨機、休息時要不要繼續放
        var song: StudySong?
        /// 選好的歌單，可以好幾個（讀書用的、平常聽的）；上面的 song 是最近放的那一個
        var songs: [StudySong] = []
        var shuffle = true
        var musicInRest = false
        /// 正在跑的這一輪，已經算進讀書時間的秒數
        var credited = 0.0
        /// 每一隻寵物陪你念了幾秒（越久越熟，換一隻各算各的）
        var bonds: [String: Double] = [:]
        /// 點心：一開始送 3 個，每念 25 分鐘多一個（PetPlay.swift）；離下一個已經念了幾秒
        var snacks = 3
        var snackTime = 0.0
        /// 番茄鐘念到一半離開 App（v12.17.74）：0 回來問我、1 都算（看紙本課本）、2 都不算；離開 5 分鐘叫我回來
        var awayRule = 0
        var awayCall = true
        /// 提示音（StudyTone.swift）：念完和休息完的、離開 5 分鐘叫我回來的；自己加的有哪些
        var tone = "system"
        var awayTone = "system"
        var tones: [StudyTone] = []
        /// 離開的時間（App 被關掉也接得起來）；在 App 裡是 0
        var leftAt = 0.0
        /// 版面幾分鐘沒動就不算（v12.17.76）；0＝照樣算。stillAt：因為沒動停住了，最後一次有動的時間
        var still = 5
        var stillAt = 0.0

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func get<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback }
            modes = get(.modes, StudyMode.starters)
            goal = get(.goal, 240)
            sound = get(.sound, true)
            autoNext = get(.autoNext, false)
            askMood = get(.askMood, true)
            asked = get(.asked, "")
            clock = (try? c.decodeIfPresent(StudyClock.self, forKey: .clock)) ?? nil
            song = (try? c.decodeIfPresent(StudySong.self, forKey: .song)) ?? nil
            songs = get(.songs, song.map { [$0] } ?? [])
            shuffle = get(.shuffle, true)
            musicInRest = get(.musicInRest, false)
            credited = get(.credited, 0)
            bonds = get(.bonds, [:])
            snacks = get(.snacks, 3)
            snackTime = get(.snackTime, 0)
            awayRule = get(.awayRule, 0)
            awayCall = get(.awayCall, true)
            tone = get(.tone, "system")
            awayTone = get(.awayTone, "system")
            tones = get(.tones, [])
            leftAt = get(.leftAt, 0)
            still = get(.still, 5)
            stillAt = get(.stillAt, 0)
        }
    }

    /// 設定（改了就存）
    @Published var saved = Saved() { didSet { if booted, !quiet { saveSettings() } } }
    @Published private(set) var clock: StudyClock?
    /// 紀錄變了（行事曆重畫用；每秒加時間不算）
    @Published private(set) var version = 0
    /// 通知被關掉了：切到別的 App 時提醒不到
    @Published private(set) var muted = false

    private var days: [String: StudyDay] = [:]
    private var credited = 0.0
    private var bonds: [String: Double] = [:]
    private var snackTime = 0.0
    private weak var library: LibraryModel?
    private var booted = false
    private var quiet = false
    private var dirty = false
    private var timer: Timer?
    private var lastTick = Date()
    private var lastSave = Date()

    private static var daysFile: URL { Store.systemDir.appendingPathComponent("讀書紀錄.json") }
    private static var settingsFile: URL { Store.systemDir.appendingPathComponent("番茄鐘.json") }

    /// 自動測試：把時間往後撥
    static var shift: TimeInterval = 0
    static func now() -> Date { Date().addingTimeInterval(shift) }

    private var testing: Bool { SelfTest.scene != nil }

    func boot(_ library: LibraryModel) {
        self.library = library
        guard !booted, !testing || SelfTest.scene?.hasPrefix("pet") == true else { return }
        if !testing {
            if let d = Store.decodeKeeping([String: StudyDay].self, Self.daysFile) { days = d }
            if let s = Store.decodeKeeping(Saved.self, Self.settingsFile) { saved = s }
            clock = saved.clock
            credited = saved.credited
            bonds = saved.bonds
            snackTime = saved.snackTime
        }
        booted = true
        lastTick = Self.now()
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { StudyCenter.shared.saveNow() }
        }
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { StudyCenter.shared.left() }
        }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                StudyCenter.shared.back()
                StudyCenter.shared.moved()
                StudyCenter.shared.tick()
                StudyCenter.shared.checkPermission()
            }
        }
        for name in [UITextView.textDidChangeNotification, UITextField.textDidChangeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { StudyCenter.shared.moved() }
            }
        }
        if !testing { UNUserNotificationCenter.current().delegate = self }
        let t = Timer(timeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                StudyCenter.shared.tick()
                PetCenter.shared.tick()                        // 兩個一起看，處理器每秒少醒一次（v12.17.85）
            }
        }
        t.tolerance = 0.15
        RunLoop.main.add(t, forMode: .common)
        timer = t
        checkPermission()
        back()
        moved()
        version += 1
    }

    // MARK: 番茄鐘念到一半離開 App（v12.17.74，使用者：有時候會出去看一下 YouTube）
    // iPad 不會告訴 App 使用者去了哪裡，所以回來時先當作沒在念：番茄鐘從離開的地方接著數，
    // 寵物問一句，有在念（看紙本、別的 App 的課本）再算進去。

    struct Away {
        let clock: StudyClock
        /// 離開的那段裡，本來應該在念書的有幾秒
        let seconds: Double
        /// 離開太久，那一輪已經收掉了
        let over: Bool
        /// 不是離開，是開著但是版面沒動（v12.17.76）；開著哪一本
        var still = false
        var book = ""
    }

    /// 剛剛離開、還沒算進去的那一段
    private(set) var away: Away?
    /// 離開不到 2 分鐘不管
    static let awayMin = 120.0

    private func left() {
        guard booted, saved.stillAt == 0 else { return }       // 已經因為沒動停住了：回來、有動再接著數
        moved()                                                // 離開之前看的那幾分鐘先結清
        tick()
        guard focusing else { return }
        saved.leftAt = Self.now().timeIntervalSince1970
        guard !testing else { return }
        if saved.awayRule == 2 { UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: Self.ids) }
        if saved.awayCall, saved.awayRule != 1, let c = clock, c.left(Self.now()) > 330 {
            note("study-away", after: 300, title: PetCenter.shared.name, text: "離開 5 分鐘了，我還在等你", tone: saved.awayTone)
        }
    }

    private func back() {
        let from = saved.leftAt
        guard from > 0 else { return }
        saved.leftAt = 0
        if !testing {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["study-away"])
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["study-away"])
        }
        let left = Date(timeIntervalSince1970: from), now = Self.now()
        guard let c = clock, c.phase == .focus, c.running, saved.awayRule != 1 else { return }
        let part = min(now, c.end).timeIntervalSince(left)
        guard part >= Self.awayMin else {
            if saved.awayRule == 2 { schedule() }
            return
        }
        let over = now.timeIntervalSince(c.end) > max(Double(c.mode.rest) * 60, 600)
        away = Away(clock: c, seconds: part, over: over)
        if over {                                              // 很久才回來：那一輪記到離開的時候為止
            record(c, at: left, done: false)
            clock = nil
            credited = 0
            StudyMusic.shared.stop()
        } else {
            clock?.end = c.end.addingTimeInterval(now.timeIntervalSince(left))
        }
        lastTick = now
        changed()
        schedule()
        if saved.awayRule == 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { PetCenter.shared.askAway(part, over: over) }
        }
    }

    /// 剛剛離開的那一段有在念：補回去
    func countAway() {
        guard let a = away else { return }
        away = nil
        add(a.seconds, book: a.book, key: ActivityLog.dayKey(a.clock.began))
        if a.over {
            record(a.clock, at: a.clock.end, done: true)
        } else if var c = clock, c.phase == .focus, c.round == a.clock.round {
            credited += a.seconds
            c.end = c.end.addingTimeInterval(-a.seconds)
            clock = c
            lastTick = Self.now()
        }
        changed()
        schedule()
        tick()
    }

    // MARK: 版面沒動（v12.17.76，使用者：超過五分鐘版面沒動的話讀書時間不算）
    // 讀書時間只算到最後一次有動的時候；5 分鐘以內又動了，中間那段（在看、在想）整段補上。
    // 超過了：番茄鐘停在最後一次有動的地方，碰一下自己接著數，寵物說一聲，真的在念可以按一下補算。
    // 有動＝碰螢幕（手指、Pencil）、打字、捲頁、語音輸入、影片在播。Claude 從 Mac 改筆記不算。

    private(set) var movedAt = Date()
    private var touch: TouchWatch?
    private var free = StudyStill()
    private var lastOpen: String?

    func moved() {
        movedAt = Self.now()
        PerfLog.wake()                                         // 有在動：卡頓紀錄開始看（v12.17.85）
    }

    /// 寵物、行事曆要顯示倒數之前：先看是不是又動了
    func look() {
        moved()
        tick()
    }

    /// 因為沒動停住了
    var stopped: Bool { saved.stillAt > 0 }

    private func watch() {
        if VoiceInput.active { moved() }
        guard touch?.view == nil,
              let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
        let g = touch ?? TouchWatch(target: nil, action: nil)
        touch = g
        window.addGestureRecognizer(g)
    }

    /// 太久沒動：停在最後一次有動的地方
    private func stopStill(_ seen: Date) {
        clock?.pause(seen)
        saved.stillAt = seen.timeIntervalSince1970
        changed()
        schedule()
    }

    /// 停住之後又動了：接著數。隔太久的話那一輪就記到停下來的時候
    private func wake(_ now: Date, book: String?) {
        let from = Date(timeIntervalSince1970: saved.stillAt)
        saved.stillAt = 0
        guard let c = clock, c.phase == .focus, !c.running else { return }
        var old = c
        old.pausedAt = nil
        let part = min(now, c.end).timeIntervalSince(from)
        let over = now.timeIntervalSince(c.end) > max(Double(c.mode.rest) * 60, 600)
        away = Away(clock: old, seconds: part, over: over, still: true, book: book ?? "")
        if over {
            record(c, at: from, done: false)
            clock = nil
            credited = 0
            StudyMusic.shared.stop()
        } else {
            clock?.resume(now)
            StudyMusic.shared.release()
        }
        changed()
        schedule()
        guard saved.awayRule != 2 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { PetCenter.shared.askStill(part, over: over) }
    }

    // MARK: 紀錄

    func day(_ key: String) -> StudyDay { days[key] ?? StudyDay() }
    private var today: String { ActivityLog.dayKey(Self.now()) }

    func setMood(_ mood: StudyMood?, day key: String) {
        days[key, default: StudyDay()].mood = mood
        changed()
    }

    private func add(_ seconds: Double, book: String, timed: Bool = true, key past: String? = nil) {
        guard seconds > 0 else { return }
        let key = past ?? today
        days[key, default: StudyDay()].books[book, default: 0] += seconds
        if timed { days[key, default: StudyDay()].timed[book, default: 0] += seconds }
        dirty = true
        // 念到今天的目標
        if saved.goal > 0, let day = days[key], !day.goal, day.seconds >= Double(saved.goal) * 60 {
            days[key]?.goal = true
            version += 1
            if key == today { PetCenter.shared.goalReached() }
        }
        snackTime += seconds
        let more = Int(snackTime / Self.snackEvery)
        if more > 0 {
            snackTime -= Double(more) * Self.snackEvery
            saved.snacks = min(saved.snacks + more, 30)
        }
        // 陪著念的那一隻：越來越熟
        if let pet = pet {
            let before = PetTalk.bondLevel(bonds[pet] ?? 0)
            bonds[pet, default: 0] += seconds
            if PetTalk.bondLevel(bonds[pet] ?? 0) > before { PetCenter.shared.closer() }
        }
    }

    static let snackEvery = 1500.0

    /// 現在陪著的那一隻；寵物關掉就沒有
    private var pet: String? { PetCenter.shared.data.on ? PetCenter.shared.data.current : nil }
    func bond(_ id: String) -> Double { bonds[id] ?? 0 }
    /// 跟寵物一起總共念了幾秒
    var together: Double { bonds.values.reduce(0, +) }
    var bondLevel: Int { pet.map { PetTalk.bondLevel(bond($0)) } ?? 1 }

    private func changed() {
        dirty = true
        version += 1
        saveNow()
    }

    private func saveSettings() {
        guard !testing else { return }
        Store.encodeLater(saved, to: Self.settingsFile)
    }

    private func saveNow() {
        lastSave = Self.now()
        guard booted, !testing else { return }
        if dirty {
            dirty = false
            Store.encodeLater(days, to: Self.daysFile)
        }
        guard saved.clock != clock || saved.credited != credited || saved.bonds != bonds || saved.snackTime != snackTime else { return }
        quiet = true                                           // 只是把正在跑的那一輪一起存，不用再繞一圈
        saved.clock = clock
        saved.credited = credited
        saved.bonds = bonds
        saved.snackTime = snackTime
        quiet = false
        saveSettings()
    }

    // MARK: 每一秒

    /// 正在念（沒暫停、不是休息）
    var focusing: Bool { clock?.phase == .focus && clock?.running == true }
    var resting: Bool { clock?.phase == .rest && clock?.running == true }

    private func tick() {
        guard booted, saved.leftAt == 0 else { return }        // 離開的時候不數，回來再決定（back）
        watch()
        let now = Self.now()
        ScreenAwake.read(open: library?.openNotebook != nil, still: now.timeIntervalSince(movedAt))   // 看筆記時螢幕不要自己變暗（v12.17.85）
        let gap = now.timeIntervalSince(lastTick)
        lastTick = now
        let open = library?.openNotebook?.id.uuidString
        let book = lastOpen                                    // 剛剛那段時間開著的（換一本的時候不要算到新的那本）
        lastOpen = open
        let seen = min(movedAt, now), still = now.timeIntervalSince(seen)
        if saved.stillAt > 0 {
            if clock?.phase != .focus || clock?.running == true {
                saved.stillAt = 0
            } else if seen.timeIntervalSince1970 > saved.stillAt + 0.01 {
                wake(now, book: book)
            } else if let c = clock, now >= c.end {
                StudyMusic.shared.hold()                       // 本來早就念完了：歌不要一直放
            }
        }
        let limit = Double(saved.still) * 60
        if let c = clock, c.phase == .focus, c.running {
            if limit > 0, still > limit, seen.addingTimeInterval(limit) < c.end {
                stopStill(seen)
            } else {
                // 時間到了就整段算；沒動的那幾分鐘先不算，又動了再補上
                let done = c.done(now >= c.end || limit == 0 ? now : seen)
                // 切出去、鎖螢幕很久才回來：那段時間不知道在念哪一本，算「沒開筆記本」
                add(done - credited, book: gap > 90 ? "" : book ?? "")
                credited = max(credited, done)
            }
        }
        // 沒開番茄鐘：開著筆記本、有在動才算
        let reading = !focusing && UIApplication.shared.applicationState == .active ? open : nil
        if let more = free.count(gap: gap, book: reading, still: still, limit: limit > 0 ? limit : 300) {
            add(more.seconds, book: more.book, timed: false)
        }
        let next = StudyClock.advance(clock, now: now)
        if !next.events.isEmpty {
            clock = next.clock
            for e in next.events {
                if case .focusDone(let c) = e { record(c, at: c.end, done: true) }
            }
            if clock == nil { credited = 0 }
            changed()
            switch next.events.last {
            case .focusDone(let c):
                if !saved.musicInRest { StudyMusic.shared.hold() }
                PetCenter.shared.focusDone(c, count: day(today).fullRounds)
            case .restDone(let c):
                if saved.autoNext, next.events.count == 1, UIApplication.shared.applicationState == .active {
                    start(c.mode, follow: true)
                } else {
                    StudyMusic.shared.hold()
                    PetCenter.shared.restDone(c)
                }
            case nil: break
            }
        }
        PetCenter.shared.showClock()
        if dirty, now.timeIntervalSince(lastSave) > 30 {
            version += 1
            saveNow()
        }
    }

    private func record(_ c: StudyClock, at end: Date, done: Bool) {
        let seconds = c.done(end)
        guard seconds >= 60 else { return }                    // 一分鐘都不到：按錯的，不記
        let key = ActivityLog.dayKey(c.began)
        var day = days[key] ?? StudyDay()
        let round = StudyRound(id: c.round, start: c.began, focus: c.mode.focus + c.added, seconds: seconds, done: done, book: c.book)
        if let i = day.rounds.firstIndex(where: { $0.id == c.round }) { day.rounds[i] = round } else { day.rounds.append(round) }
        days[key] = day
        last = c
    }

    /// 剛念完的那一輪（「再念 5 分鐘」用）
    private var last: StudyClock?

    // MARK: 開始、暫停、結束

    /// follow：休息完自動接著下一輪（剛剛有放音樂就接著放）
    func start(_ mode: StudyMode, follow: Bool = false) {
        look()
        if clock != nil { stop(music: false) }                 // 正在放的就讓它繼續放
        away = nil
        askPermission()
        credited = 0
        lastTick = Self.now()
        clock = .focus(mode, now: Self.now(), book: library?.openNotebook?.id.uuidString)
        changed()
        schedule()
        if follow { StudyMusic.shared.release() } else { StudyMusic.shared.forget() }
        PetCenter.shared.studyStarted()
    }

    func pause() {
        look()
        clock?.pause(Self.now())
        changed()
        schedule()
        StudyMusic.shared.hold()
        PetCenter.shared.showClock()
    }

    func resume() {
        let was = stopped
        look()
        guard !was else { return }                             // 因為沒動停住的：look 已經接著數了
        clock?.resume(Self.now())
        lastTick = Self.now()
        changed()
        schedule()
        StudyMusic.shared.release()
        PetCenter.shared.showClock()
    }

    func add(minutes: Int) {
        clock?.add(minutes)
        changed()
        schedule()
        PetCenter.shared.showClock()
    }

    /// 提早結束：念了多久照樣記下來
    func stop(music: Bool = true) {
        look()
        if let c = clock, c.phase == .focus { record(c, at: Self.now(), done: false) }
        clock = nil
        credited = 0
        changed()
        schedule()
        if music { StudyMusic.shared.stop() }
        PetCenter.shared.showClock()
    }

    /// 時間到了但還想把這題寫完：接著同一輪再念幾分鐘
    func again(_ minutes: Int) {
        guard let c = last else { return }
        moved()
        credited = c.total
        lastTick = Self.now()
        clock = c.again(minutes, now: Self.now())
        changed()
        schedule()
        StudyMusic.shared.release()
        PetCenter.shared.showClock()
    }

    // MARK: 通知（人在別的 App、鎖螢幕時）

    private static let ids = ["study-focus", "study-rest"]

    private func askPermission() {
        guard !testing else { return }                         // 詢問視窗會擋住後面的測試
        Task { @MainActor in
            let ok = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
            muted = !ok
            if ok { schedule() }                               // 第一次：按了允許之後才排得進去
        }
    }

    func checkPermission() {
        guard !testing else { return }
        Task { @MainActor in
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            muted = status == .denied
        }
    }

    /// 照現在的倒數重新排：念完一個、休息完一個
    private func schedule() {
        guard !testing else { return }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: Self.ids)
        center.removeDeliveredNotifications(withIdentifiers: Self.ids)
        guard let c = clock, c.running else { return }
        let left = c.left(Self.now())
        let name = PetCenter.shared.name
        if c.phase == .focus {
            note(Self.ids[0], after: left, title: "\(name)：念完 \(Int(c.total / 60)) 分鐘了", text: PetCenter.shared.line(.focusEnd))
            note(Self.ids[1], after: left + Double(c.mode.rest) * 60, title: "\(name)：休息時間結束", text: PetCenter.shared.line(.back))
        } else {
            note(Self.ids[1], after: left, title: "\(name)：休息時間結束", text: PetCenter.shared.line(.back))
        }
    }

    /// 換了提示音：排好的通知重新排
    func toneChanged() { schedule() }

    private func note(_ id: String, after seconds: Double, title: String, text: String, tone: String? = nil) {
        guard seconds > 0.5 else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = text
        // 離開的那個自己有自己的聲音；念完、休息完的看「時間到響一聲」
        if let own = tone { content.sound = ToneBox.shared.sound(own) } else if saved.sound { content.sound = ToneBox.shared.sound(saved.tone) }
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger)) { @Sendable error in
            if let e = error { print("通知排不進去：\(e.localizedDescription)") }    // 系統在別的執行緒叫
        }
    }

    // MARK: 自動測試

    /// 離開 App 幾秒再回來
    func testAway(_ seconds: Double) {
        left()
        Self.shift += seconds
        back()
        look()
    }

    /// 過了幾秒，人一直在動
    func testSkip(_ seconds: Double) {
        look()
        Self.shift += seconds
        look()
    }

    /// 過了幾秒，版面完全沒動（step：一次走幾秒）
    func testStill(_ seconds: Double, step: Double = 30) {
        var left = seconds
        while left > 0 {
            Self.shift += min(step, left)
            left -= step
            tick()
        }
    }

    /// 看碰螢幕的那個手勢裝在視窗上了
    var testWatching: Bool { touch?.view is UIWindow }

    /// 真的排一個通知（不問權限），看會不會當掉、排進去了沒
    func testNote() async -> String {
        note("study-test", after: 600, title: "\(PetCenter.shared.name)：測試", text: PetCenter.shared.line(.focusEnd))
        try? await Task.sleep(for: .seconds(1))
        let waiting = await UNUserNotificationCenter.current().pendingNotificationRequests().map(\.identifier)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["study-test"])
        return "排了通知，等著的有 \(waiting.count) 個"
    }

    func testFill(_ made: [String: StudyDay], bond seconds: Double = 0) {
        days = made
        if let pet = pet { bonds[pet] = seconds }
        version += 1
    }
}

extension StudyCenter: UNUserNotificationCenterDelegate {
    /// App 開著的時候時間到：寵物看得到就只響一聲（牠自己會說），看不到才跳橫幅
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let seen = Thread.isMainThread && MainActor.assumeIsolated { PetCenter.shared.visible }
        completionHandler(seen ? [.sound] : [.banner, .sound])
    }
}

/// 只看有沒有碰螢幕（手指、Pencil 都算），裝在整個視窗上，不搶任何手勢（v12.17.76）
final class TouchWatch: UIGestureRecognizer, UIGestureRecognizerDelegate {
    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { StudyCenter.shared.moved() }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { StudyCenter.shared.moved() }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { finish(event) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { finish(event) }

    /// 手都放開了才重來：手掌一直靠著的時候，Pencil 寫的也要看得到
    private func finish(_ event: UIEvent) {
        StudyCenter.shared.moved()
        if (event.touches(for: self) ?? []).allSatisfy({ $0.phase == .ended || $0.phase == .cancelled }) { state = .failed }
    }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
