import SwiftUI
import UIKit
import PencilKit

// PetSelfTest.swift（v12.17.71）：寵物的自動測試場景（pet、petnote、petpage、petnet）；平常不會跑。
// 截圖會放到公開的 GitHub，所以畫面上只用這裡自己畫的小幽靈；petdex 的圖只下載來核對，不出現在截圖裡。

@MainActor
enum PetSelfTest {
    static func run(_ scene: String, _ library: LibraryModel) {
        switch scene {
        case "pet": home(library)
        case "petnote": note(library)
        case "petpage": page()
        case "petnet": net()
        case "petclock": clock(library)
        case "petclocknote": clockNote(library)
        case "petplay": play()
        case "petlog", "petmood": log(library, mood: scene == "petmood")
        case "petstudy", "petmusic": study(music: scene == "petmusic")
        default: break
        }
    }

    /// 印出來、不蓋在畫面上（截圖要看得到寵物）
    private static func report(_ lines: [String]) {
        print(lines.joined(separator: "\n"))
        print("[場景結果]")
    }

    private static func text(_ r: CGRect) -> String { "(\(Int(r.minX)), \(Int(r.minY)), \(Int(r.width))×\(Int(r.height)))" }

    private static func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    /// 自己畫的小幽靈（背景透明）
    static func ghost(_ color: UIColor) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 360, height: 400), format: format).image { ctx in
            let c = ctx.cgContext
            let body = UIBezierPath()
            body.move(to: CGPoint(x: 50, y: 370))
            body.addLine(to: CGPoint(x: 50, y: 180))
            body.addArc(withCenter: CGPoint(x: 180, y: 170), radius: 130, startAngle: .pi, endAngle: 0, clockwise: true)
            body.addLine(to: CGPoint(x: 310, y: 370))
            for i in 0 ..< 4 {
                let x = 310 - CGFloat(i) * 65
                body.addQuadCurve(to: CGPoint(x: x - 65, y: 370), controlPoint: CGPoint(x: x - 32, y: i % 2 == 0 ? 330 : 400))
            }
            body.close()
            color.setFill()
            body.fill()
            UIColor(white: 0.15, alpha: 1).setStroke()
            body.lineWidth = 10
            body.stroke()
            UIColor(white: 0.12, alpha: 1).setFill()
            c.fillEllipse(in: CGRect(x: 118, y: 150, width: 34, height: 46))
            c.fillEllipse(in: CGRect(x: 208, y: 150, width: 34, height: 46))
            UIColor(red: 1, green: 0.55, blue: 0.6, alpha: 0.8).setFill()
            c.fillEllipse(in: CGRect(x: 84, y: 200, width: 40, height: 24))
            c.fillEllipse(in: CGRect(x: 236, y: 200, width: 40, height: 24))
            UIColor.white.setFill()
            c.fillEllipse(in: CGRect(x: 134, y: 158, width: 11, height: 14))
            c.fillEllipse(in: CGRect(x: 224, y: 158, width: 11, height: 14))
        }.pngData() ?? Data()
    }

    private static func add(_ id: String, _ name: String, _ color: UIColor) async -> String {
        let picture = ghost(color)
        let made = await Task.detached { PetMaker.sheet(from: picture) }.value
        guard let made = made else { return "\(name)：動作圖做不出來" }
        await PetCenter.shared.testAdd(made, id: id, name: name)
        let info = PetCenter.shared.data.pets.first { $0.id == id }
        return "\(name)：動作圖 \(made.count / 1024) KB，\(info == nil ? "沒有加進來" : "加進來了")"
    }

    // MARK: 首頁

    private static func home(_ library: LibraryModel) {
        for title in ["量子力學 上", "電磁學", "線性代數"] { _ = library.addNotebook(in: nil, title: title) }
        Task { @MainActor in
            var out = [await add("ghost", "小幽靈", UIColor(red: 0.72, green: 0.86, blue: 1, alpha: 1))]
            await wait(1)
            guard let host = PetCenter.shared.host, let window = host.window else { return report(out + ["寵物沒有出現在畫面上"]) }
            let first = host.testState.pet
            out.append("站在 \(text(first))，視窗 \(text(window.bounds))，在畫面裡：\(window.bounds.contains(first) ? "對" : "不對")")
            // 點得到牠、點得到牠後面
            let onPet = window.hitTest(CGPoint(x: first.midX, y: first.midY), with: nil)
            let beside = window.hitTest(CGPoint(x: first.minX - 60, y: first.midY - 120), with: nil)
            out.append("點牠點得到：\(onPet is PetSprite ? "對" : "不對")；點旁邊點到後面：\(beside != nil && !(beside?.isDescendant(of: host) ?? true) ? "對" : "不對")")
            // 自己走一走
            host.wander()
            await wait(1.2)
            let walked = host.testState.pet
            out.append("走一走：移動了 \(Int(abs(walked.midX - first.midX))) 點，高度差 \(Int(abs(walked.midY - first.midY)))，正在走：\(host.isMoving ? "對" : "不對")")
            // 摸牠、甩牠
            host.startStroking()
            await wait(1.1)
            let hearts = host.pet.hearts
            host.stopStroking(happy: false)
            out.append("摸牠：冒了 \(hearts) 顆愛心，\(hearts >= 2 ? "對" : "不對")")
            let before = host.testState.pet
            host.toss(CGVector(dx: -1500, dy: -900))
            await wait(1.6)
            let after = host.testState.pet
            out.append("往左上甩：移動 (\(Int(after.midX - before.midX)), \(Int(after.midY - before.midY)))，\(after.midX < before.midX - 200 && after.midY < before.midY - 100 && window.bounds.contains(after) ? "對" : "不對")")
            host.toss(CGVector(dx: 4000, dy: 4000))
            await wait(1.6)
            out.append("往右下用力甩：停在 \(text(host.testState.pet))，在畫面裡：\(window.bounds.contains(host.testState.pet) ? "對" : "不對")")
            // 泡泡
            PetCenter.shared.data.exams = [PetExam(name: "台大物理所", day: Calendar.current.date(byAdding: .day, value: 32, to: Date()) ?? Date())]
            // 點一下：說一句，再點換一句（圖還是小幽靈，口吻用輝夜的）
            _ = await add("kaguya-2", "輝夜姬", UIColor(red: 1, green: 0.86, blue: 0.6, alpha: 1))
            PetCenter.shared.choose("kaguya-2")
            await wait(1)
            var said: [String] = []
            for _ in 0 ..< 4 {
                PetCenter.shared.tapped()
                await wait(0.5)
                said.append(host.testText)
            }
            out.append("點 4 下：\(said.joined(separator: "／"))，每次不一樣：\(Set(said).count == 4 && !said.contains { $0.isEmpty || $0.contains("{") } ? "對" : "不對")；泡泡還在：\(host.isTalking ? "對" : "不對")")
            await wait(1)
            let now = host.testState
            if let b = now.bubble {
                let box = b.insetBy(dx: PetBubble.edge, dy: PetBubble.edge)
                out.append("泡泡 \(text(box))，在畫面裡：\(window.bounds.contains(box) ? "對" : "不對")；沒蓋到牠：\(box.intersects(now.pet.insetBy(dx: 6, dy: 6)) ? "不對" : "對")")
            } else {
                out.append("泡泡沒有出來")
            }
            report(out)
        }
    }

    // MARK: 筆記本

    private static func note(_ library: LibraryModel) {
        // 一本三天前寫過的
        let old = library.addNotebook(in: nil, title: "量子力學 上")
        var data = Store.loadNotebook(old.id)
        var lines: [(String, CGFloat, CGFloat)] = [("2.2 無限深方位能井", 26, 50), ("允許能量是分立的，基態能量不是零", 17, 110), ("波函數在井外是零，邊界要連續", 17, 150), ("n 愈大，節點愈多", 17, 190)]
        if !data.rows.isEmpty, !data.rows[0].pages.isEmpty {
            data.rows[0].pages[0].texts = lines.map { line in
                var t = TextBox()
                t.text = line.0
                t.fontSize = line.1
                t.x = 50
                t.y = line.2
                t.width = 460
                t.rgba = [1, 1, 1, 1]
                return t
            }
            let id = data.rows[0].pages[0].id
            let ink = BoardTileCheck.makeStrokes(count: 60, markers: 0, origin: CGPoint(x: 60, y: 260), spread: CGSize(width: 420, height: 160))
            Store.saveDrawing(PKDrawing(strokes: ink), pageID: id)
            Store.saveNotebook(data, id: old.id)
            ActivityLog.testTouched(page: id, notebook: old.id, daysAgo: 3)
        }
        lines = []
        Task { @MainActor in
            var out = [await add("ghost", "小幽靈", UIColor(red: 0.72, green: 0.86, blue: 1, alpha: 1))]
            library.openNotebook = library.addNotebook(in: nil, title: "今天的筆記")
            await wait(4)
            guard let host = PetCenter.shared.host, let window = host.window else { return report(out + ["寵物沒有出現在畫面上"]) }
            let stand = host.testState.pet
            out.append("進筆記本後站在 \(text(stand))，走過來了：\(host.isMoving ? "還在走" : "對")")
            // 在牠左邊下筆
            let pen = CGPoint(x: stand.minX - 10, y: stand.midY)
            PetCenter.pen(at: pen)
            await wait(1.5)
            let ran = host.testState.pet
            out.append("在旁邊下筆：跑到 \(text(ran))，離筆 \(Int(hypot(ran.midX - pen.x, ran.midY - pen.y))) 點，沒擋到：\(ran.insetBy(dx: -46, dy: -40).contains(pen) ? "不對" : "對")")
            // 離很遠下筆：不用動
            PetCenter.pen(at: CGPoint(x: window.bounds.midX, y: 300))
            await wait(0.4)
            out.append("在遠的地方下筆：\(host.isMoving ? "不對，又跑了" : "沒有動，對")")
            host.goBack()
            await wait(4)
            out.append("停筆後走回來：差 \(Int(hypot(host.testState.pet.midX - stand.midX, host.testState.pet.midY - stand.midY))) 點")
            // 拿一頁回來複習
            await PetCenter.shared.bringPage(asked: true)
            await wait(1)
            let state = host.testState
            if let b = state.bubble {
                let box = b.insetBy(dx: PetBubble.edge, dy: PetBubble.edge)
                out.append("複習的泡泡 \(text(box))，在畫面裡：\(window.bounds.contains(box) ? "對" : "不對")")
            } else {
                out.append("複習的泡泡沒有出來")
            }
            report(out)
        }
    }

    // MARK: 番茄鐘、目標、心情（v12.17.73）

    private static func orange() async -> String { await add("kaguya-2", "輝夜姬", UIColor(red: 1, green: 0.86, blue: 0.6, alpha: 1)) }

    private static func ok(_ good: Bool) -> String { good ? "對" : "不對" }

    private static func clock(_ library: LibraryModel) {
        Task { @MainActor in
            var out = [await orange()]
            await wait(3)
            guard let host = PetCenter.shared.host else { report(out + ["寵物沒有出來"]); return }
            let study = StudyCenter.shared
            let key = ActivityLog.dayKey(Date())
            PetCenter.shared.data.exams = [PetExam(name: "台大物理所", day: Calendar.current.date(byAdding: .day, value: 31, to: Date()) ?? Date())]
            PetCenter.shared.pickMode()
            await wait(0.6)
            out.append("選時間：「\(host.testText)」：\(ok(host.testText.contains("多久")))")
            host.testChoose(0)
            await wait(0.8)
            out.append("開始：「\(host.testText)」，倒數 \(host.testClock?.text ?? "沒有")：\(ok(study.focusing && host.testClock?.text == "25 分"))")
            study.testSkip(7 * 60)
            out.append("7 分鐘後：\(host.testClock?.text ?? "沒有")，今天 \(StudyText.long(study.day(key).seconds))：\(ok(host.testClock?.text == "18 分" && abs(study.day(key).seconds - 420) < 5))")
            study.pause()
            study.testSkip(600)
            out.append("暫停 10 分鐘：\(host.testClock?.text ?? "沒有")，今天 \(StudyText.long(study.day(key).seconds))：\(ok(host.testClock?.text == "暫停" && study.day(key).seconds < 430))")
            study.resume()
            study.add(minutes: 5)
            out.append("繼續、多 5 分鐘：\(host.testClock?.text ?? "沒有")：\(ok(host.testClock?.text == "23 分"))")
            study.testSkip(22.5 * 60)
            out.append("最後一分鐘跳秒：\(host.testClock?.text ?? "沒有")：\(ok(host.testClock?.text.hasSuffix("秒") == true))")
            study.testSkip(60)
            await wait(0.8)
            out.append("念完：「\(host.testText)」，倒數 \(host.testClock?.text ?? "沒有")，記了 \(study.day(key).fullRounds) 輪、\(StudyText.long(study.day(key).seconds))：\(ok(study.resting && study.day(key).fullRounds == 1 && abs(study.day(key).seconds - 1800) < 5))")
            host.testChoose(1)                                 // 再念 5 分鐘
            out.append("再念 5 分鐘：\(host.testClock?.text ?? "沒有")：\(ok(study.focusing && host.testClock?.text == "5 分"))")
            study.testSkip(300)
            out.append("還是同一輪：\(study.day(key).rounds.count) 輪、\(Int((study.day(key).rounds.first?.seconds ?? 0) / 60)) 分鐘：\(ok(study.day(key).rounds.count == 1 && Int((study.day(key).rounds.first?.seconds ?? 0) / 60) == 35))")
            await wait(0.6)
            study.testSkip(301)
            await wait(0.8)
            out.append("休息完：「\(host.testText)」，沒有自己開始：\(ok(study.clock == nil && host.testClock == nil))")
            out.append(await study.testNote())
            // 目標、變熟
            study.saved.goal = 60
            study.start(StudyMode(focus: 50, rest: 10))
            study.testSkip(50 * 60)
            await wait(0.8)
            out.append("念到目標：「\(host.testText)」：\(ok(study.day(key).goal))")
            study.testFill([key: study.day(key)], bond: 3 * 3600 - 30)
            host.testChoose(2)                                 // 跳過休息
            study.testSkip(90)
            out.append("念滿 3 小時：第 \(study.bondLevel) 級（\(PetTalk.bondNames[study.bondLevel - 1])）：\(ok(study.bondLevel == 2))")
            study.stop()
            PetCenter.shared.celebrate()
            await wait(0.8)
            out.append("變熟：「\(host.testText)」，愛心 \(host.pet.hearts) 顆")
            // 留給截圖：念到一半，點一下倒數
            study.start(StudyMode(focus: 25, rest: 5))
            study.testSkip(7 * 60)
            host.close()
            await wait(0.6)
            PetCenter.shared.clockTapped()
            await wait(1)
            let now = host.testState
            if let c = host.testClock?.frame, let w = host.window, let b = now.bubble {
                out.append("倒數 \(text(c))，在畫面裡：\(ok(w.bounds.contains(c)))；沒蓋到牠：\(ok(!c.intersects(now.pet.insetBy(dx: 3, dy: 0))))；沒蓋到泡泡：\(ok(!c.intersects(b.insetBy(dx: PetBubble.edge, dy: PetBubble.edge))))")
                let hit = w.hitTest(host.convert(CGPoint(x: c.midX, y: c.midY), to: nil), with: nil)
                out.append("點得到倒數：\(ok(hit is PetSprite))")
            } else {
                out.append("不對：倒數或泡泡沒有出來")
            }
            report(out)
        }
    }

    private static func clockNote(_ library: LibraryModel) {
        library.openNotebook = library.addNotebook(in: nil, title: "今天的筆記")
        Task { @MainActor in
            var out = [await orange()]
            await wait(5)
            guard let host = PetCenter.shared.host else { report(out + ["寵物沒有出來"]); return }
            let study = StudyCenter.shared
            study.start(StudyMode(focus: 50, rest: 10))
            study.testSkip(13 * 60)
            host.close()
            await wait(1)
            let book = library.openNotebook?.id.uuidString ?? ""
            let key = ActivityLog.dayKey(Date())
            out.append("算在這一本：\(StudyText.long(study.day(key).books[book] ?? 0))、沒開筆記本 \(StudyText.long(study.day(key).books[""] ?? 0))（切出去 13 分鐘算沒開）")
            let start = host.testState.pet
            if let c = host.testClock?.frame {
                out.append("倒數 \(text(c))")
                PetCenter.pen(at: host.convert(CGPoint(x: c.maxX + 12, y: c.minY - 10), to: nil))
                await wait(1.6)
                let ran = host.testState.pet
                out.append("寫到倒數旁邊也會跑開：\(ok(hypot(ran.midX - start.midX, ran.midY - start.midY) > 100))")
                host.goBack()
                await wait(4)
            }
            report(out)
        }
    }

    /// 丟球、餵點心、猜拳
    private static func play() {
        Task { @MainActor in
            var out = [await orange()]
            await wait(3)
            guard let host = PetCenter.shared.host else { report(out + ["寵物沒有出來"]); return }
            let study = StudyCenter.shared
            let home = host.home
            func away() -> Int { Int(hypot(host.pet.center.x - home.x, host.pet.center.y - home.y)) }
            PetCenter.shared.playMenu()
            await wait(0.6)
            out.append("選單：「\(host.testText)」")
            host.testChoose(1)
            await wait(0.8)
            out.append("球在旁邊：\(ok(host.toys.toy.map { host.bounds.contains($0.frame) && !$0.frame.insetBy(dx: 10, dy: 10).intersects(host.pet.bodyFrame) } == true))")
            if let t = host.toys.toy, let w = host.window {
                out.append("手指碰得到球：\(ok(w.hitTest(host.convert(t.center, to: nil), with: nil) === t))")
            }
            host.toys.roll(CGVector(dx: -1900, dy: -900))
            await wait(1)
            out.append("球在滾，牠追過去：離原位 \(away())，球 \(text(host.toys.toy?.frame ?? .zero))：\(ok(away() > 100))")
            var waited = 0.0
            while host.toys.phase != .ready, waited < 25 { await wait(0.25); waited += 0.25 }
            await wait(0.6)
            out.append("撿回來花 \(waited) 秒，離原位 \(away())，「\(host.testText)」：\(ok(host.toys.phase == .ready && away() < 6 && host.toys.toy != nil))")
            host.toys.tapped()
            await wait(0.6)
            PetCenter.pen(at: CGPoint(x: 200, y: 300))         // 丟到一半開始寫字
            await wait(0.6)
            out.append("一下筆球就收起來：\(ok(host.toys.toy == nil))")
            host.goBack()
            await wait(6)
            out.append("走回原位：離 \(away())：\(ok(away() < 6))")
            // 點心
            let before = study.saved.snacks
            PetCenter.shared.feed()
            await wait(0.6)
            host.toys.toy?.center = CGPoint(x: host.bounds.midX, y: host.bounds.midY)
            host.toys.tapped()
            waited = 0
            while host.isPlaying, waited < 25 { await wait(0.25); waited += 0.25 }
            await wait(0.6)
            out.append("吃完回來花 \(waited) 秒，點心 \(before) → \(study.saved.snacks)，「\(host.testText)」：\(ok(study.saved.snacks == before - 1 && away() < 6))")
            study.start(StudyMode(focus: 50, rest: 10))
            study.testSkip(50 * 60 + 5)
            out.append("念 50 分鐘多 2 個點心：\(study.saved.snacks)：\(ok(study.saved.snacks == before + 1))")
            study.stop()
            // 猜拳
            let right = (0 ..< 3).allSatisfy { PetCenter.judge($0, $0) == 0 && PetCenter.judge(($0 + 1) % 3, $0) == 1 && PetCenter.judge($0, ($0 + 1) % 3) == -1 }
            out.append("猜拳的輸贏：\(ok(right))")
            PetCenter.shared.playHands()
            await wait(0.5)
            PetCenter.shared.show(hand: 1, pet: 0)
            await wait(0.6)
            out.append("石頭贏剪刀：「\(host.testText)」")
            PetCenter.shared.feed()                            // 留給截圖：點心在旁邊
            await wait(1)
            report(out)
        }
    }

    /// 假的一個月：讀書時間、心情、番茄鐘（日誌面板的三種看法）
    private static func fake(_ library: LibraryModel) {
        let titles = ["量子力學", "線性代數", "電磁學"]
        let ids = titles.map { library.addNotebook(in: nil, title: $0).id.uuidString }
        var days: [String: StudyDay] = [:]
        let calendar = Calendar.current
        let hours: [Double] = [2.6, 5.2, 4.1, 0, 3.3, 6.4, 1.2, 4.6, 0.6, 7.5, 3.9, 0, 5.8, 4.4, 2.1, 3.7, 6.9, 0.4, 4.9, 5.5, 3.1, 0, 4.2, 2.8, 6.1]
        for (i, h) in hours.enumerated() where h > 0 {
            guard let date = calendar.date(byAdding: .day, value: -i, to: Date()) else { continue }
            var day = StudyDay()
            day.books = [ids[i % 3]: h * 2100, ids[(i + 1) % 3]: h * 1100, "": h * 400]
            day.goal = h >= 4
            day.mood = i == 0 ? nil : StudyMood(rawValue: [2, 1, 2, 0, 1, 1, 2][i % 7])
            day.rounds = (0 ..< Int(h * 1.4)).map { n in StudyRound(start: date, focus: 25, seconds: n == 1 ? 700 : 1500, done: n != 1) }
            days[ActivityLog.dayKey(date)] = day
        }
        StudyCenter.shared.saved.goal = 240
        StudyCenter.shared.testFill(days, bond: 14 * 3600)
        PetCenter.shared.data.exams = [PetExam(name: "台大物理所", day: calendar.date(byAdding: .day, value: 5, to: Date()) ?? Date())]
    }

    private static func log(_ library: LibraryModel, mood: Bool) {
        UserDefaults.standard.set(mood ? "mood" : "time", forKey: "logbookMode")
        fake(library)
        Task { @MainActor in
            var out = [await orange()]
            await wait(2.5)
            library.logbookOpen = true
            await wait(3)
            guard let host = PetCenter.shared.host, let w = host.window else { report(out + ["寵物沒有出來"]); return }
            let pet = host.testState.pet
            out.append("站在 \(text(pet))，沒擋到日誌面板：\(ok(pet.maxX <= w.bounds.maxX - LogbookPanel.width + 2))")
            if mood {
                PetCenter.shared.askMood()
                await wait(1)
                out.append("問心情：「\(host.testText)」")
                host.testChoose(0)
                await wait(0.8)
                out.append("選很順：「\(host.testText)」，記下來了：\(ok(StudyCenter.shared.day(ActivityLog.dayKey(Date())).mood == .good))")
                PetCenter.shared.askMood()
                await wait(1)
            }
            report(out)
        }
    }

    private static func study(music: Bool) {
        Task { @MainActor in
            var out = [await orange()]
            await wait(1)
            StudyCenter.shared.saved.song = StudySong(id: "2", name: "讀書用的鋼琴", count: 48)
            if music {
                StudyMusic.shared.testLists([StudySong(id: "1", name: "Lo-fi", count: 120), StudySong(id: "2", name: "讀書用的鋼琴", count: 48),
                                             StudySong(id: "3", name: "雨聲", count: 6), StudySong(id: "4", name: "電影配樂", count: 73)])
                Presenter.present(UIHostingController(rootView: NavigationStack { StudyMusicPage() }))
            } else {
                StudyPage.present()
            }
            await wait(2.5)
            out.append("設定：\(StudyCenter.shared.saved.modes.map(\.title).joined(separator: "、"))、目標 \(StudyCenter.shared.saved.goal) 分鐘")
            report(out)
        }
    }

    // MARK: 設定

    private static func page() {
        Task { @MainActor in
            var out: [String] = []
            out.append(await add("ghost", "小幽靈", UIColor(red: 0.72, green: 0.86, blue: 1, alpha: 1)))
            out.append(await add("ghost2", "抹茶", UIColor(red: 0.74, green: 0.9, blue: 0.68, alpha: 1)))
            out.append(await add("ghost3", "桃子", UIColor(red: 1, green: 0.8, blue: 0.78, alpha: 1)))
            let c = Calendar.current
            PetCenter.shared.data.exams = [PetExam(name: "台大物理所", day: c.date(byAdding: .day, value: 32, to: Date()) ?? Date()),
                                           PetExam(name: "清大物理所", day: c.date(byAdding: .day, value: 40, to: Date()) ?? Date())]
            PetPage.present()
            await wait(3)
            out.append("設定頁：\(PetCenter.shared.data.pets.count) 隻、小圖 \(PetCenter.shared.faces.count) 張")
            if let host = PetCenter.shared.host, let window = host.window {
                let p = host.testState.pet
                let hit = window.hitTest(host.convert(CGPoint(x: p.midX, y: p.midY), to: nil), with: nil)
                out.append("設定開著的時候在牠上面：\(hit is PetSprite ? "不對，還點得到寵物" : "對")")
                // 在設定裡關掉再打開，也不可以跑到設定上面
                PetCenter.shared.data.on = false
                PetCenter.shared.refresh()
                PetCenter.shared.data.on = true
                PetCenter.shared.refresh()
                await wait(1.5)
                let again = window.hitTest(CGPoint(x: p.midX, y: p.midY), with: nil)
                out.append("關掉再打開：\(PetCenter.shared.host == nil ? "不對，沒有回來" : again is PetSprite ? "不對，蓋在設定上面" : "對")")
            }
            report(out)
        }
    }

    // MARK: 真的從 petdex 下載（只核對，不顯示）

    private static func net() {
        Task { @MainActor in
            var out: [String] = []
            for slug in PetCenter.starters {
                let t = Date()
                do {
                    let entry = try await PetDex.find(slug)
                    let data = try await PetDex.download(entry)
                    let sheet = await Task.detached { () -> PetSheet? in
                        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                        return PetSheet.read(source, id: slug)
                    }.value
                    out.append("\(slug)：\(data.count / 1024) KB，\(sheet.map { "\($0.rows) 列，讀得到，補了 \(patched($0)) 格" } ?? "讀不出來")，\(String(format: "%.1f", Date().timeIntervalSince(t))) 秒")
                } catch {
                    out.append("\(slug)：\((error as? PetProblem)?.message ?? error.localizedDescription)")
                }
            }
            let wrong = await PetCenter.shared.adopt("https://example.com/pets/abc")
            out.append("別的網站的連結：\(wrong ?? "收下了，不對")")
            let missing = await PetCenter.shared.adopt("https://petdex.dev/pets/this-pet-does-not-exist-0000")
            out.append("沒有的寵物：\(missing ?? "收下了，不對")")
            SelfTest.show(out.joined(separator: "\n"))
        }
    }

    /// 有幾格是用旁邊的補的
    private static func patched(_ sheet: PetSheet) -> Int {
        PetAction.allCases.reduce(0) { n, a in n + sheet.cells[a.rawValue].enumerated().filter { $0.element != a.rawValue * PetSheet.columns + $0.offset }.count }
    }

    // MARK: 詞庫

    /// 場景 voicewords：一個一個加、刪、改、復原；最後把詞庫換回預設的，加幾個自己的給截圖看
    static func voiceWords() -> [String] {
        let saved = VoiceWords.text
        func has(_ line: String) -> Bool { VoiceWords.items().contains { $0.line == line } }
        var out: [String] = []
        func check(_ name: String, _ ok: Bool) { out.append("\(ok ? "對" : "不對")：\(name)") }
        VoiceWords.text = "# 註解\n自己的詞\n甲、乙，丙\n聽錯 → 正確\n特徵直 → 特徵值\n哈密頓量"
        let items = VoiceWords.items()
        check("拆成一個一個（\(items.map(\.line).joined(separator: "｜"))）", items.count == 7 && !items.contains { $0.word.contains("#") })
        check("分得出自己加的和內建的", items.filter(\.builtIn).map(\.line) == ["特徵直 → 特徵值", "哈密頓量"])
        if let b = items.first(where: { $0.word == "乙" }) { VoiceWords.delete(b) }
        check("刪掉同一行裡的一個，其他的還在", !has("乙") && has("甲") && has("丙"))
        if let f = items.first(where: { $0.heard == "特徵直" }) {
            VoiceWords.delete(f)
            check("刪掉內建的，記得不要再加回來", !has("特徵直 → 特徵值") && (UserDefaults.standard.stringArray(forKey: VoiceWords.removedKey) ?? []).contains("特徵直 → 特徵值"))
            VoiceWords.insert(f)
            check("復原", has("特徵直 → 特徵值") && VoiceWords.clean("特徵直", math: false) == "特徵值")
        }
        VoiceWords.insert(VoiceWords.Item(heard: "波函式子", word: "波函數"))
        check("加一個聽錯的，馬上有用", VoiceWords.clean("這是波函式子", math: false) == "這是波函數")
        VoiceWords.insert(VoiceWords.Item(heard: "波函式子", word: "波函數值"))
        check("同一個聽錯的再加一次，用新的", VoiceWords.clean("這是波函式子", math: false) == "這是波函數值")
        check("註解還在（Claude 連線看得到）", VoiceWords.text.hasPrefix("# 註解"))
        VoiceWords.text = saved
        for item in [VoiceWords.Item(heard: nil, word: "辛格"), .init(heard: nil, word: "索利斯"), .init(heard: nil, word: "超精細分裂"), .init(heard: "黎曼幾合", word: "黎曼幾何")] { VoiceWords.insert(item) }
        return out
    }
}
