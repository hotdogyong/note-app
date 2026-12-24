import SwiftUI
import UIKit

// Pet.swift（v12.17.71，使用者：做個寵物，「雖然我不知道寵物該做哪些事」；樣子用 petdex.dev 那種）
// 寵物要做的事都在這裡；圖和下載在 PetSheet.swift，畫面上的那一隻和對話框在 PetView.swift，設定頁在 PetPage.swift。
// ・陪著念：寫字時跟著忙、翻頁時在想、停很久就等你、更久就睡著。寫到旁邊會自己跑開，Pencil 永遠不會點到。
// ・每天第一次打開打招呼：離考試幾天、上次寫到哪；拿一頁以前寫的回來給你複習（隔 1、3、7、14、30、60 天沒動過的頁）。
// ・連續念 50 分鐘叫你休息。東西存不進去、備份好了也會說。
// ・資料存在 _App資料/寵物/寵物.json（跟著備份走）。

struct PetInfo: Codable, Identifiable, Hashable, Sendable {
    var id: String                    // petdex 的代號；自己的圖是 "my-…"
    var name: String
    var author = ""
    var file: String                  // _App資料/寵物/ 裡的檔名
}

struct PetExam: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var day: Date
}

struct PetData: Codable, Sendable {
    var on = true
    var inNotebook = true
    /// 筆記本、白板裡也自己走來走去（預設不要，寫字時才不會分心）
    var walkInNote = false
    /// 0 小、1 中、2 大
    var size = 1
    var current: String?
    var pets: [PetInfo] = []
    var exams: [PetExam] = []
    /// 念多久提醒休息（分鐘）；0＝不要
    var restMinutes = 50
    var review = true
    var talk = true
    /// 一開始送的那幾隻，還沒下載到的
    var waiting: [String] = PetCenter.starters
    /// 哪一天打過招呼、哪一天拿過複習的頁、哪一天勸過早點睡
    var greeted = ""
    var reviewedDay = ""
    var lateDay = ""
    /// 頁面 → 最後一次拿給你複習是哪一天
    var shown: [String: String] = [:]
    /// 站的位置（畫面的幾分之幾）："home"、"note"
    var spots: [String: [Double]] = [:]
    /// 說過可以點牠了
    var introduced = false

    init() {}

    /// 以後加了新的欄位，舊的檔案照樣讀得出來
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback }
        on = get(.on, true)
        inNotebook = get(.inNotebook, true)
        walkInNote = get(.walkInNote, false)
        size = get(.size, 1)
        current = try? c.decodeIfPresent(String.self, forKey: .current)
        pets = get(.pets, [])
        exams = get(.exams, [])
        restMinutes = get(.restMinutes, 50)
        review = get(.review, true)
        talk = get(.talk, true)
        waiting = get(.waiting, [])
        greeted = get(.greeted, "")
        reviewedDay = get(.reviewedDay, "")
        lateDay = get(.lateDay, "")
        shown = get(.shown, [:])
        spots = get(.spots, [:])
        introduced = get(.introduced, false)
    }
}

/// 說的一句話：可以帶一張圖、幾顆按鈕
struct PetSay: Identifiable {
    struct Choice: Identifiable {
        let id = UUID()
        let title: String
        let run: @MainActor () -> Void
    }
    let id = UUID()
    var text: String
    /// 下面一行小字（考試倒數、今天寫了幾頁）
    var small: String?
    var image: UIImage?
    var choices: [Choice] = []
    /// 幾秒後自己收起來
    var seconds: Double = 7
}

@MainActor
final class PetCenter: ObservableObject {
    static let shared = PetCenter()

    /// 使用者指定的六隻（2026-12-24）；第一隻是預設
    nonisolated static let starters = ["kaguya-2", "anya-2", "pochita", "iroha", "capvolt", "reze"]
    /// petdex 上的名字是簡體、英文夾雜，這幾隻用台灣的叫法（可以自己改名）
    private static let starterNames = ["kaguya-2": "輝夜姬", "anya-2": "安妮亞", "pochita": "波奇塔", "iroha": "彩葉", "capvolt": "皮卡丘", "reze": "蕾潔"]

    @Published var data = PetData() { didSet { if booted { save() } } }
    @Published private(set) var sheet: PetSheet?
    /// 正在做的事、出了什麼問題（設定頁顯示）
    @Published private(set) var working: String?
    @Published private(set) var problem: String?
    /// 清單上的小圖
    @Published private(set) var faces: [String: UIImage] = [:]

    private weak var library: LibraryModel?
    private(set) var host: PetHostView?
    private var booted = false
    private var timer: Timer?
    private var starting = false

    // 筆記本那邊只記時間，不做別的事（捲動時每一格都會叫到）
    static var penAt: Double = 0
    static var readAt: Double = 0
    static func now() -> Double { CFAbsoluteTimeGetCurrent() }

    private var touchedAt = PetCenter.now()
    private var leftAt: Double = 0
    private var workStart: Double = 0
    private var lastWork: Double = 0
    private var nextWalk = PetCenter.now() + 14
    private var nextPlay = PetCenter.now() + 25

    static var folder: URL { Store.systemDir.appendingPathComponent("寵物", isDirectory: true) }
    private static var file: URL { folder.appendingPathComponent("寵物.json") }
    static func url(_ info: PetInfo) -> URL { folder.appendingPathComponent(info.file) }

    private func save() { Store.encodeLater(data, to: Self.file) }

    // MARK: 開始

    /// 測試別的東西的場景不要有寵物擋在畫面上
    private var allowed: Bool { SelfTest.scene == nil || SelfTest.scene?.hasPrefix("pet") == true }

    func boot(_ library: LibraryModel) {
        self.library = library
        guard !booted, allowed else { return }
        if let saved = Store.decodeKeeping(PetData.self, Self.file) { data = saved }
        if SelfTest.scene != nil { data = PetData(); data.waiting = [] }
        booted = true
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PetCenter.shared.cameBack() }
        }
        center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PetCenter.shared.leftAt = PetCenter.now() }
        }
        center.addObserver(forName: Store.writeFailed, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PetCenter.shared.trouble("有東西還沒存進去，先不要關 App") }
        }
        let t = Timer(timeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { PetCenter.shared.tick() }
        }
        t.tolerance = 0.4
        RunLoop.main.add(t, forMode: .common)
        timer = t
        refresh()
        cameBack()
    }

    private func cameBack() {
        let now = Self.now()
        let away = leftAt > 0 ? now - leftAt : 0
        touchedAt = now
        host?.pet.resume()                                 // 到背景時系統會把動畫拿掉
        if !data.waiting.isEmpty { fetchStarters() }
        guard SelfTest.scene == nil, data.current != nil else { return }
        let today = ActivityLog.dayKey(Date())
        if data.greeted != today {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in self?.greet(today) }
        } else if away > 1800 {
            host?.pet.play(.wave, times: 2)
        }
    }

    /// 照設定放上去、換一隻、拿掉
    func refresh() {
        guard booted else { return }
        guard data.on, let id = data.current, let info = data.pets.first(where: { $0.id == id }) else {
            host?.removeFromSuperview()
            host = nil
            sheet = nil
            return
        }
        if let sheet = sheet, sheet.id == id {
            attach(sheet)
            return
        }
        let url = Self.url(info)
        Task {
            let read = await Task.detached(priority: .userInitiated) { PetSheet.read(url, id: id) }.value
            guard data.current == id else { return }
            guard let read = read else {
                problem = "「\(info.name)」的圖讀不出來，長按牠「拿掉」，再重新加一次"
                return
            }
            problem = nil
            sheet = read
            attach(read)
        }
    }

    private func attach(_ sheet: PetSheet, tries: Int = 0) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first,
              let main = window.rootViewController?.view, let under = main.superview else {
            // 剛開 App，畫面還沒好
            if tries < 20 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    guard let self = self, self.sheet?.id == sheet.id else { return }
                    self.attach(sheet, tries: tries + 1)
                }
            }
            return
        }
        let view: PetHostView
        if let old = host, old.superview === under {
            view = old
        } else {
            host?.removeFromSuperview()
            view = PetHostView(frame: under.bounds)
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            // 緊接在 App 自己的畫面上面、跟它放在同一層：設定、選單、影片視窗都蓋得過牠。
            // （直接放在視窗裡會蓋在設定上面：系統把跳出來的視窗跟 App 畫面放在同一個容器裡）
            under.insertSubview(view, aboveSubview: main)
            host = view
        }
        view.pet.show(sheet, height: Self.heights[min(max(data.size, 0), 2)])
        placeChanged(animated: false)
        if !data.introduced, SelfTest.scene == nil {
            data.introduced = true
            data.greeted = ActivityLog.dayKey(Date())
            host?.pet.play(.wave, times: 3)
            say(PetSay(text: "嗨，我是\(name)！" + line(.hello), small: "點一下會幫你加油，按住可以摸，也可以拖著走、用力甩出去",
                       choices: [.init(title: "考試倒數、換一隻") { PetPage.present() }], seconds: 16))
        }
    }

    static let heights: [CGFloat] = [76, 104, 140]

    var name: String { data.pets.first { $0.id == data.current }?.name ?? "寵物" }

    /// 現在在哪裡：首頁、筆記本
    var place: String { library?.openNotebook == nil ? "home" : "note" }

    /// 開了、關了筆記本：站到那裡的位置
    func placeChanged(animated: Bool = true) {
        guard let host = host else { return }
        host.close()
        host.isHidden = place == "note" && !data.inNotebook
        // 筆記本是深色的紙：泡泡跟著用深色，不然一大塊白的很刺眼
        let dark = place == "note" && UserDefaults.standard.string(forKey: "notebookBackdrop") != "light"
        host.overrideUserInterfaceStyle = dark ? .dark : .unspecified
        nextWalk = Self.now() + 12
        host.settle(spot: data.spots[place].flatMap { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil }, place: place, animated: animated)
    }

    // MARK: 換一隻、加一隻

    func choose(_ id: String) {
        guard data.pets.contains(where: { $0.id == id }) else { return }
        data.current = id
        data.on = true
        refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.host?.pet.play(.wave, times: 2) }
    }

    func remove(_ info: PetInfo) {
        data.pets.removeAll { $0.id == info.id }
        faces[info.id] = nil
        try? FileManager.default.removeItem(at: Self.url(info))
        if data.current == info.id { data.current = data.pets.first?.id }
        refresh()
    }

    func rename(_ id: String, _ name: String) {
        guard let i = data.pets.firstIndex(where: { $0.id == id }) else { return }
        data.pets[i].name = name
    }

    /// 一開始送的那幾隻：一隻一隻下載，沒網路下次打開再接著
    func fetchStarters() {
        guard !starting else { return }
        starting = true
        Task {
            for slug in data.waiting {
                do {
                    try await fetch(slug, choose: false)
                    data.waiting.removeAll { $0 == slug }
                } catch {
                    guard (error as? PetProblem)?.gone == true else { break }     // 沒網路：下次再接著
                    data.waiting.removeAll { $0 == slug }
                }
            }
            starting = false
        }
    }

    /// 從 petdex 加一隻（貼連結、網頁上挑的）；失敗回傳原因
    func adopt(_ text: String) async -> String? {
        guard let slug = PetDex.slug(from: text) else { return "這不是 petdex 寵物的連結。要像 https://petdex.dev/pets/kaguya-2 這樣" }
        if data.pets.contains(where: { $0.id == slug }) {
            choose(slug)
            return nil
        }
        do {
            try await fetch(slug, choose: true)
            return nil
        } catch {
            return (error as? PetProblem)?.message ?? error.localizedDescription
        }
    }

    private func fetch(_ slug: String, choose pick: Bool) async throws {
        if data.pets.contains(where: { $0.id == slug }) { return }
        working = "正在 petdex 找「\(slug)」…"
        defer { working = nil }
        let entry = try await PetDex.find(slug)
        // 名字常常是簡體的：轉成繁體；看不見的字元拿掉
        let hidden: Set<UInt32> = [0x200B, 0x200C, 0x2060, 0xFEFF]
        var plain = String.UnicodeScalarView()
        plain.append(contentsOf: (entry.displayName ?? slug).unicodeScalars.filter { !hidden.contains($0.value) })
        let name = Self.starterNames[slug] ?? HantTable.shared.convert(String(plain)).trimmingCharacters(in: .whitespacesAndNewlines)
        working = "正在下載\(name)…"
        let image = try await PetDex.download(entry)
        try await keep(image, info: PetInfo(id: slug, name: name.isEmpty ? slug : name, author: entry.submittedBy ?? "", file: slug + ".img"), choose: pick)
    }

    /// 自己的圖（動作圖直接用，一張圖就做出動作）
    func addOwn(_ image: Data) async -> String? {
        working = "正在做成寵物…"
        defer { working = nil }
        let made = await Task.detached(priority: .userInitiated) { PetMaker.sheet(from: image) }.value
        guard let made = made else { return "這張圖讀不出來" }
        let id = "my-" + UUID().uuidString.prefix(8).lowercased()
        do {
            try await keep(made, info: PetInfo(id: id, name: "我的寵物", file: id + ".img"), choose: true)
            return nil
        } catch {
            return (error as? PetProblem)?.message ?? error.localizedDescription
        }
    }

    private func keep(_ image: Data, info: PetInfo, choose pick: Bool) async throws {
        let url = Self.url(info), id = info.id
        let sheet: PetSheet = try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try image.write(to: url, options: .atomic)
            guard let sheet = PetSheet.read(url, id: id) else {
                try? FileManager.default.removeItem(at: url)
                throw PetProblem("這一隻的圖格式不對，用不了")
            }
            return sheet
        }.value
        data.pets.removeAll { $0.id == id }
        data.pets.append(info)
        if let face = sheet.frame(.idle) { faces[id] = UIImage(cgImage: face) }
        if pick || data.current == nil {
            data.current = id
            self.sheet = sheet
            attach(sheet)
        }
    }

    /// 清單上的小圖：第一次看才讀
    func loadFaces() {
        guard !facing else { return }
        facing = true
        Task {
            // 一隻一隻讀：整張解開有 12 MB，不要好幾張一起
            for info in data.pets where faces[info.id] == nil {
                let url = Self.url(info), id = info.id
                let face = await Task.detached(priority: .userInitiated) { PetSheet.read(url, id: id)?.frame(.idle).map { UIImage(cgImage: $0) } }.value
                faces[id] = face ?? UIImage(systemName: "questionmark.square.dashed")
            }
            facing = false
        }
    }
    private var facing = false

    // MARK: 每一秒看一次在做什麼

    private func tick() {
        guard let host = host, !host.isHidden, UIApplication.shared.applicationState == .active, SelfTest.scene == nil else { return }
        let now = Self.now()
        countWork(now)
        guard !host.isMoving else { return }
        if host.away {
            if now - Self.penAt > 25 { host.goBack() }         // 停筆了，走回原本站的地方
            return
        }
        let quiet = now - max(Self.penAt, Self.readAt, touchedAt)
        if place == "note", now - Self.penAt < 5 {
            host.pet.stay(.running)
        } else if place == "note", now - Self.readAt < 6 {
            host.pet.stay(.review)
        } else if quiet < 90 {
            host.pet.stay(.idle)
        } else if quiet < 300 {
            host.pet.stay(.waiting)
        } else {
            host.pet.sleep()
        }
        guard quiet < 300, !host.isTalking, place == "home" || quiet > 12 else { return }
        // 沒事時自己走一走、做點小動作（筆記本裡：停筆、停止翻頁之後才動）
        if now > nextWalk, place == "home" || data.walkInNote {
            nextWalk = now + Double.random(in: 12 ... 30)
            host.wander()
        } else if now > nextPlay {
            nextPlay = now + Double.random(in: 25 ... 60)
            host.pet.play([PetAction.wave, .jump, .review].randomElement() ?? .wave, times: 1)
        }
    }

    /// 連續念了多久：中間停超過 5 分鐘就重新算
    private func countWork(_ now: Double) {
        let last = max(Self.penAt, Self.readAt)
        guard last > 0 else { return }
        if last - lastWork > 300 { workStart = last }
        lastWork = last
        let minutes = data.restMinutes
        if minutes > 0, now - last < 20, last - workStart >= Double(minutes) * 60 {
            workStart = last                               // 再念一輪才再提醒
            host?.pet.play(.jump, times: 2)
            speak(PetSay(text: PetTalk.fill(voice.rest, me: me, minutes: minutes), choices: [.init(title: "好") {}], seconds: 40))
        }
        let hour = Calendar.current.component(.hour, from: Date())
        let today = ActivityLog.dayKey(Date())
        if (1 ..< 5).contains(hour), now - last < 20, data.lateDay != today {
            data.lateDay = today
            speak(PetSay(text: PetTalk.fill(voice.late, me: me, hour: hour), seconds: 14))
        }
    }

    // MARK: 說話

    /// 牠的口吻
    private var voice: PetVoice { PetTalk.voice(data.current ?? "") }

    /// 牠叫自己什麼：輝夜、安妮亞用名字叫自己；使用者改過名字就用改過的
    private var me: String {
        guard let own = voice.selfName else { return "我" }
        guard let id = data.current, let first = Self.starterNames[id], name != first else { return own }
        return name
    }

    /// 這一種話還沒說過的（全部說過一輪才會重複）
    private var bags: [String: [String]] = [:]
    private var lastLine = ""

    func line(_ kind: PetTalk.Kind) -> String {
        let key = (data.current ?? "") + "/" + kind.rawValue
        var bag = bags[key] ?? []
        if bag.isEmpty {
            bag = PetTalk.lines(kind, voice).shuffled()
            if bag.count > 1, bag.last == lastLine { bag.swapAt(0, bag.count - 1) }
        }
        let next = bag.popLast() ?? ""
        bags[key] = bag
        lastLine = next
        return PetTalk.fill(next, me: me)
    }

    /// 自己開口（「會說話」關掉就不說）
    private func speak(_ say: PetSay) {
        guard data.talk else { return }
        self.say(say)
    }

    private func say(_ say: PetSay) {
        guard let host = host, !host.isHidden else { return }
        host.show(say)
    }

    /// 出問題了：難過的樣子
    func trouble(_ text: String) {
        host?.pet.play(.failed, times: 3)
        say(PetSay(text: text, seconds: 12))
    }

    /// 好事：跳一下
    func cheer(_ text: String) {
        guard let host = host, !host.isHidden else { return }
        host.pet.play(.jump, times: 2)
        speak(PetSay(text: text, seconds: 6))
    }

    /// 最近的那一場考試
    private var nextExam: (exam: PetExam, days: Int)? {
        let today = Calendar.current.startOfDay(for: Date())
        return data.exams.map { (exam: $0, days: Calendar.current.dateComponents([.day], from: today, to: Calendar.current.startOfDay(for: $0.day)).day ?? -1) }
            .filter { $0.days >= 0 }.min { $0.days < $1.days }
    }

    /// 還有幾天
    func countdown() -> String? {
        guard let next = nextExam else { return nil }
        let name = next.exam.name.isEmpty ? "考試" : next.exam.name
        return next.days == 0 ? "今天就是\(name)，加油！" : "離\(name)還有 \(next.days) 天"
    }

    private var todayPages: Int { ActivityLog.entries(on: Date()).values.reduce(0) { $0 + $1.count } }

    private func todayText(_ pages: Int) -> String {
        pages == 0 ? "今天還沒開始寫" : "今天改了 \(pages) 頁"
    }

    /// 每天第一次打開
    private func greet(_ today: String) {
        guard data.greeted != today, host != nil else { return }
        data.greeted = today
        host?.pet.play(.wave, times: 3)
        let hour = Calendar.current.component(.hour, from: Date())
        let hello = hour < 5 ? "這麼晚還在念書" : hour < 11 ? "早安" : hour < 18 ? "午安" : "晚安"
        var choices: [PetSay.Choice] = []
        var lines = [hello + "！" + (countdown() ?? "")]
        if library?.openNotebook == nil, let last = lastPage() {
            lines.append("上次寫到《\(last.meta.title)》")
            choices.append(.init(title: "接著寫") { [weak self] in self?.open(last.meta, page: last.page) })
        }
        if data.exams.isEmpty { choices.append(.init(title: "設考試倒數") { PetPage.present() }) }
        speak(PetSay(text: line(hour < 5 ? .night : .hello), small: lines.joined(separator: "\n"), choices: choices, seconds: 12))
        guard data.review, data.reviewedDay != today else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self] in
            guard let self = self, self.data.reviewedDay != today, self.host?.isTalking == false,
                  PetCenter.now() - max(PetCenter.penAt, PetCenter.readAt) > 20 else { return }   // 已經在寫、在翻了就不要打斷
            Task { await self.bringPage(asked: false) }
        }
    }

    /// 點了牠：說一句加油的話，再點一下換一句（點泡泡的空白處收起來）
    func tapped() {
        touchedAt = Self.now()
        guard let host = host else { return }
        host.pet.play([PetAction.wave, .jump].randomElement() ?? .wave, times: 1)
        let pages = todayPages
        let kind = PetTalk.kind(hour: Calendar.current.component(.hour, from: Date()), pages: pages, daysLeft: nextExam?.days, roll: Double.random(in: 0 ..< 1))
        let small = [countdown(), todayText(pages)].compactMap { $0 }.joined(separator: "・")
        var choices: [PetSay.Choice] = [.init(title: "複習一頁") { [weak self] in Task { await self?.bringPage(asked: true) } }]
        choices.append(.init(title: data.exams.isEmpty ? "考試倒數、換一隻" : "換一隻、設定") { PetPage.present() })
        say(PetSay(text: line(kind), small: small, choices: choices, seconds: SelfTest.scene == nil ? 10 : 200))   // 自動測試：留著給截圖拍
    }

    /// 被甩出去、撞到邊
    func tossed(hit: Bool) {
        touchedAt = Self.now()
        guard hit || Bool.random() else { return }
        speak(PetSay(text: line(hit ? .hit : .tossed), seconds: 3))
    }

    /// 摸完牠了：偶爾說一句
    func stroked(happy: Bool) {
        touchedAt = Self.now()
        guard happy, Bool.random() else { return }
        speak(PetSay(text: line(.petted), seconds: 3))
    }

    func dragged(to spot: CGPoint) {
        touchedAt = Self.now()
        data.spots[place] = [Double(spot.x), Double(spot.y)]
    }

    // MARK: 複習

    private func lastPage() -> (meta: NotebookMeta, page: UUID)? {
        guard let library = library else { return nil }
        let recent = ActivityLog.latest().sorted { $0.value.time > $1.value.time }
        for (page, item) in recent.prefix(40) {
            if let meta = library.notebook(item.notebook), meta.deletedAt == nil, meta.draftOf == nil { return (meta, page) }
        }
        return nil
    }

    /// 拿一頁以前寫的回來。先挑剛好隔 1、3、7、14、30、60 天沒動過的，沒有再從兩天以前的裡面挑
    func bringPage(asked: Bool) async {
        guard let library = library else { return }
        let today = ActivityLog.dayKey(Date())
        data.reviewedDay = today
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: Date())
        var due: [(page: UUID, meta: NotebookMeta, days: Int)] = [], older = due
        for (page, item) in ActivityLog.latest() {
            guard data.shown[page.uuidString] != today, let meta = library.notebook(item.notebook), meta.deletedAt == nil, meta.draftOf == nil else { continue }
            let day = calendar.startOfDay(for: Date(timeIntervalSince1970: item.time))
            let days = calendar.dateComponents([.day], from: day, to: start).day ?? 0
            if [1, 3, 7, 14, 30, 60].contains(days) { due.append((page, meta, days)) } else if days >= 2 { older.append((page, meta, days)) }
        }
        // 頁面可能已經刪掉了：最多試 8 頁
        for item in (due.shuffled() + older.shuffled()).prefix(8) {
            let id = item.meta.id
            let book = await Task.detached(priority: .userInitiated) { NotebookDataBox(data: Store.peekNotebook(id)) }.value.data
            guard let page = book.rows.lazy.flatMap(\.pages).first(where: { $0.id == item.page }) else { continue }
            let board = item.meta.isBoard == true
            var image: UIImage?
            if board {
                image = await CoverStore.load(CoverStore.viewURL(id, in: CoverStore.dir))
            } else {
                image = await Thumbnail.make(for: page, width: 260)
            }
            data.shown[item.page.uuidString] = today
            if data.shown.count > 3000 { data.shown = data.shown.filter { $0.value == today } }
            let label = board ? "" : NotebookView.pageLabel(item.page, in: book.rows)
            host?.pet.play(.jump, times: 1)
            let say = PetSay(text: "\(item.days) 天前寫的《\(item.meta.title)》\(label)，還記得在講什麼嗎？", image: image, choices: [
                .init(title: "打開") { [weak self] in self?.open(item.meta, page: item.page) },
                .init(title: "換一頁") { [weak self] in Task { await self?.bringPage(asked: true) } },
            ], seconds: 30)
            if asked { self.say(say) } else { speak(say) }
            return
        }
        if asked { say(PetSay(text: "還沒有可以複習的頁。寫過的頁隔幾天沒動，我會拿回來給你看", seconds: 8)) }
    }

    private func open(_ meta: NotebookMeta, page: UUID) {
        guard let library = library else { return }
        host?.close()
        if library.openNotebook?.id == meta.id {
            NotebookView.openViews.allObjects.first { $0.model.meta.id == meta.id && !$0.model.embedded }?
                .followJump(PageJump(notebook: nil, page: page))
            return
        }
        for view in NotebookView.openViews.allObjects { view.flushAll() }
        if meta.isBoard != true { library.pendingJump = PageJump(notebook: meta.id, page: page) }
        withAnimation(.easeInOut(duration: 0.25)) { library.openNotebook = meta }
    }

    // MARK: 筆記本回報的

    /// Pencil 下筆了（螢幕上的位置）：寫到旁邊就跑開
    static func pen(at point: CGPoint) {
        penAt = now()
        shared.host?.dodge(point)
    }

    // MARK: 測試

    func testAdd(_ image: Data, id: String, name: String) async {
        try? await keep(image, info: PetInfo(id: id, name: name, author: "測試", file: id + ".img"), choose: data.current == nil)
    }

    func testSay(_ say: PetSay) { self.say(say) }
}
