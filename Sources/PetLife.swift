import SwiftUI
import UIKit

// PetLife.swift（v12.17.74，使用者：「1 3 4 其他可以做的全採納」）：PetCenter 的後半。
// 兩隻一起出來講話、出門帶東西回來、節日、寫日記、躲貓貓、雷射筆。台詞和規則在 PetFun.swift。

extension PetDays {
    /// 說哪一種台詞
    var line: PetTalk.Kind {
        switch kind {
        case .xmas: return .xmas
        case .newyear: return .newyear
        case .lunar: return .lunar
        case .examEve: return .examEve
        case .examDay: return .examDay
        case .examDone: return .examDone
        case .day: return .day
        }
    }
}

extension PetCenter {
    // MARK: 節日

    var special: PetDays? { PetDays.of(SelfTest.scene == nil ? Date() : PetCenter.testDay ?? Date(), exams: data.exams.map(\.day)) }

    /// 每天第一次打開的招呼：等帶回來的東西看完、沒在講話再說
    func greetWhenQuiet(_ today: String, tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (tries == 0 ? 1.6 : 3)) { [weak self] in
            guard let self = self, tries < 60 else { return }
            if self.waitingGift != nil || self.host == nil || self.host?.isTalking == true || self.host?.isMoving == true {
                self.greetWhenQuiet(today, tries: tries + 1)
            } else {
                self.greet(today)
            }
        }
    }

    // MARK: 戴東西

    /// 這一隻現在戴什麼。沒選過的，聖誕節自動戴聖誕帽
    func wear(of id: String?) -> PetWear? {
        guard let id = id else { return nil }
        if let own = data.wear[id] { return own }
        return special?.kind == .xmas ? PetWear(hat: "santa") : nil
    }

    func dressAll() {
        host?.pet.dress(wear(of: data.current))
        if host?.paired == true { host?.buddy.dress(wear(of: data.friend)) }
    }

    func setWear(_ id: String, _ wear: PetWear) {
        let new = data.wear[id]?.hat != wear.hat
        data.wear[id] = wear
        dressAll()
        guard new, !wear.hat.isEmpty, let host = host else { return }
        let buddy = id == data.friend && host.paired
        (buddy ? host.buddy : host.pet).play(.jump, times: 1)
        say(PetSay(text: line(.wear, of: id), seconds: 5, buddy: buddy))
    }

    // MARK: 兩隻一起

    /// 第一次：輝夜跟彩葉湊一對（設定裡可以換、可以不要）
    func pairUp() {
        guard !data.friendSet, data.friend == nil, let now = data.current else { return }
        let other = now == "iroha" ? "kaguya-2" : "iroha"
        guard data.pets.contains(where: { $0.id == other }) else { return }
        data.friendSet = true
        data.friend = other
        refreshBuddy()
    }

    /// 「兩隻一起出來」的開關（v12.17.76，使用者）：關掉記得是誰，再打開還是同一隻
    func setPaired(_ on: Bool) {
        data.friendSet = true
        if on {
            let others = data.pets.map { $0.id }.filter { $0 != data.current }
            let usual = data.current == "iroha" ? "kaguya-2" : "iroha"
            data.friend = [data.friend, data.lastFriend, usual].compactMap { $0 }.first { others.contains($0) } ?? others.first
        } else {
            data.lastFriend = data.friend ?? data.lastFriend
            data.friend = nil
        }
        refreshBuddy()
    }

    func refreshBuddy() {
        guard let host = host else { return }
        let height = Self.heights[min(max(data.size, 0), 2)]
        guard data.on, let id = data.friend, id != data.current, place == "home" || data.friendInNote,
              let info = data.pets.first(where: { $0.id == id }) else {
            host.setBuddy(nil, height: height, wear: nil)
            return
        }
        if let sheet = friendSheet, sheet.id == id {
            host.setBuddy(sheet, height: height, wear: wear(of: id))
            return
        }
        let url = Self.url(info)
        Task { @MainActor in
            let read = await Task.detached(priority: .userInitiated) { PetSheet.read(url, id: id) }.value
            guard let read = read, data.friend == id else { return }
            friendSheet = read
            refreshBuddy()
        }
    }

    func buddyTapped() {
        touchedAt = Self.now()
        guard let host = host, host.paired, let id = data.friend else { return }
        host.stopPlaying()
        host.buddy.play([PetAction.wave, .jump].randomElement() ?? .wave, times: 1)
        var choices: [PetSay.Choice] = []
        if !StudyCenter.shared.focusing {
            choices = [.init(title: "聽牠們聊天") { [weak self] in self?.chatTogether() },
                       .init(title: "換牠當主角") { [weak self] in self?.choose(id) }]
        }
        say(PetSay(text: line(.cheer, of: id), choices: choices, seconds: SelfTest.scene == nil ? 8 : 200, equal: true, buddy: true))
    }

    /// 一來一往講幾句；使用者點了牠們、開始寫字就停
    func chatTogether() {
        guard let host = host, host.paired, !chatting, let a = data.current, let b = data.friend else { return }
        let talks = PetDuo.talks(PetRole.of(a), PetRole.of(b))
        guard !talks.isEmpty else { return }
        let key = "duo/\(a)/\(b)"
        var left = (bags[key] ?? []).compactMap { Int($0) }.filter { $0 < talks.count }
        if left.isEmpty { left = Array(talks.indices).shuffled() }
        let talk = talks[left.removeLast()]
        bags[key] = left.map(String.init)
        chatting = true
        let touched = touchedAt, busy = max(Self.penAt, Self.readAt), where_ = place
        Task { @MainActor in
            defer { chatting = false }
            for one in talk {
                guard host.paired, touchedAt == touched, max(Self.penAt, Self.readAt) == busy, place == where_, !StudyCenter.shared.focusing else {
                    if touchedAt == touched { host.close() }
                    return
                }
                let mine = one.who == 0
                (mine ? host.pet : host.buddy).play(.wave, times: 1)
                let text = PetDuo.fill(one.text, me: me(of: mine ? a : b), other: name(of: mine ? b : a))
                let long = 1.7 + Double(text.count) * 0.085
                say(PetSay(text: text, seconds: long + 1.2, buddy: !mine))
                try? await Task.sleep(for: .seconds(long))
            }
        }
    }

    // MARK: 出門帶東西回來

    /// 回到 App：離開夠久，而且今天還沒帶滿
    func checkTrip(_ now: Double) {
        let left = data.leftAt
        data.leftAt = 0
        let today = ActivityLog.dayKey(Date())
        if data.giftDay != today {
            data.giftDay = today
            data.giftCount = 0
        }
        guard data.on, data.trips, waitingGift == nil, coming == nil, left > 0, now - left >= PetTreasure.trip, data.giftCount < PetTreasure.perDay else { return }
        waitingGift = PetTreasure.pick(owned: Set(data.treasures.keys), hours: (StudyCenter.shared.together - data.giftBase) / 3600) { Double.random(in: 0 ..< 1) }
        data.giftCount += 1
    }

    func bringGift(_ gift: PetTreasure) {
        guard let host = host, !host.isHidden else {
            waitingGift = gift                                 // 現在看不到牠：下次再給
            return
        }
        coming = gift
        host.arrive { [weak self] in
            guard let self = self, let host = self.host else { return }
            self.coming = nil
            let first = self.data.treasures[gift.id] == nil
            self.data.treasures[gift.id, default: 0] += 1
            self.data.giftBase = StudyCenter.shared.together
            self.jot { $0.gifts.append(gift.name) }
            host.pet.play(.jump, times: 2)
            host.pet.shower(gift.face, 3 + 3 * gift.rank)
            self.touchedAt = Self.now()
            self.say(PetSay(text: self.line(.gift), small: "「\(gift.name)」・\(PetTreasure.ranks[gift.rank])\(first ? "・第一次拿到" : "")\n\(gift.story)", choices: [
                .init(title: "收下") {},
                .init(title: "看圖鑑") { PetBagPage.present() },
            ], seconds: SelfTest.scene == nil ? 30 : 200, face: gift.face))
        }
    }

    // MARK: 日記

    private static var journalFile: URL { folder.appendingPathComponent("寵物日記.json") }

    func loadJournal() {
        if let saved = Store.decodeKeeping([String: PetDayNote].self, Self.journalFile) { journal = saved }
    }

    private func saveJournal() {
        guard SelfTest.scene == nil else { return }
        Store.encodeLater(journal, to: Self.journalFile)
    }

    /// 記一筆今天跟牠做了什麼
    func jot(_ change: (inout PetDayNote) -> Void) {
        let key = ActivityLog.dayKey(Date())
        var note = journal[key] ?? PetDayNote()
        change(&note)
        if host?.paired == true { note.friend = name(of: data.friend) }
        journal[key] = note
        saveJournal()
    }

    private func compose(_ key: String, _ id: String) -> String {
        let day = StudyCenter.shared.day(key)
        let top = day.shown.first { !$0.key.isEmpty }
        let book = top.flatMap { UUID(uuidString: $0.key) }.flatMap { library?.notebook($0)?.title }
        var note = journal[key] ?? PetDayNote()
        if note.friend == name(of: id) { note.friend = nil }
        return PetDiary.write(day: key, role: PetRole.of(id), me: me(of: id), seconds: day.seconds, goal: day.goal, mood: day.mood?.rawValue, book: book, note: note)
    }

    /// 前幾天的還沒寫：補起來（那天有念書、有跟牠玩、或有記心情才寫）
    func writeDiaries() {
        guard data.diary, let id = data.current else { return }
        var changed = false
        for back in 1 ... 7 {
            guard let date = Calendar.current.date(byAdding: .day, value: -back, to: Date()) else { continue }
            let key = ActivityLog.dayKey(date)
            var note = journal[key] ?? PetDayNote()
            let day = StudyCenter.shared.day(key)
            guard note.text == nil, day.seconds >= 60 || day.mood != nil || note.fed + note.balls + note.petted + note.gifts.count > 0 else { continue }
            note.text = compose(key, id)
            note.writer = name(of: id)
            journal[key] = note
            changed = true
        }
        if changed { saveJournal() }
    }

    /// 那天的日記。今天的晚上 8 點以後才看得到（還會照後來的事更新）；還沒有就回 nil
    func diary(_ key: String) -> (text: String, writer: String)? {
        if let note = journal[key], let text = note.text { return (text, note.writer ?? name) }
        guard data.diary, let id = data.current, key == ActivityLog.dayKey(Date()),
              Calendar.current.component(.hour, from: Date()) >= 20 || SelfTest.scene != nil else { return nil }
        return (compose(key, id), name)
    }

    func showDiary() {
        guard let page = diary(ActivityLog.dayKey(Date())) else {
            say(PetSay(text: "還沒寫完，晚上 8 點以後再來看", seconds: 5))
            return
        }
        host?.pet.play(.review, times: 2)
        say(PetSay(text: page.text, small: "收在日誌裡，每一天都有", choices: [.init(title: "好") {}], seconds: 60))
    }

    // MARK: 躲貓貓

    func startHide() {
        touchedAt = Self.now()
        guard let host = host else { return }
        host.stopPlaying()
        say(PetSay(text: line(.hide), seconds: 2.6))
        counting = true
        hideTurn += 1
        let turn = hideTurn
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.6))
            guard turn == hideTurn else { return }
            UIView.animate(withDuration: 0.3) { host.pet.alpha = 0 }
            try? await Task.sleep(for: .seconds(2.2))
            guard turn == hideTurn else { return }
            counting = false
            hinted = false
            hideAt = Self.now()
            host.hide()
        }
    }

    /// 換地方了、不玩了：不管躲到哪一步都收回來
    func stopHiding() {
        hideTurn += 1
        counting = false
        host?.unhide()
        host?.pet.alpha = 1
    }

    /// 找太久：先動一動給提示，再找不到就自己出來
    func hideTick(_ now: Double) {
        if now - hideAt > 55 {
            hideOver(found: false)
        } else if now - hideAt > 20, !hinted {
            hinted = true
            host?.pet.play(.wave, times: 4)
        }
    }

    func hideOver(found: Bool) {
        guard let host = host, host.hiding != nil else { return }
        touchedAt = Self.now()
        let seconds = Self.now() - hideAt
        stopHiding()
        host.pet.play(.jump, times: 2)
        if found { host.pet.shower("♥", 7) }
        say(PetSay(text: line(found ? .found : .hidden), small: found ? String(format: "%.1f 秒就找到了", seconds) : nil,
                   choices: [.init(title: "再躲一次") { [weak self] in self?.startHide() }, .init(title: "好") {}], seconds: SelfTest.scene == nil ? 8 : 200))
    }

    // MARK: 雷射筆

    func playLaser() {
        touchedAt = Self.now()
        host?.toys.startLaser()
    }

    func caughtLight(_ count: Int, by s: PetSprite) {
        touchedAt = Self.now()
        guard count % 4 == 1 else { return }
        say(PetSay(text: line(.laser, of: s.sheet?.id), seconds: 2.2, buddy: s === host?.buddy))
    }

    func laserDone(_ count: Int?) {
        guard let host = host, host.toys.phase == .laser else { return }
        let n = count ?? host.toys.caught
        host.stopPlaying()
        say(PetSay(text: n > 0 ? "抓到 \(n) 次！" : "下次一定抓到！", seconds: 4))
    }
}
