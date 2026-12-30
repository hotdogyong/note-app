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
        case "petduo": duo(library)
        case "petaway": away()
        case "petstill": still(library)
        case "petsong": songs()
        case "pettone", "petcut": tones(cut: scene == "petcut")
        case "petgift", "petxmas": gift(xmas: scene == "petxmas")
        case "pethide": hide(library)
        case "petlaser": laser()
        case "petwear", "petbag", "petphoto", "petchat": sheet(scene, library)
        case "petdiary": diary(library)
        case "petdrag": drag(library)
        case "pettuck": tuck(library)
        case "petpower": PowerSelfTest.run(library)
        case "petlayers": PowerSelfTest.layers(library)
        case "petsleep": sleep(library)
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

    /// v12.17.85：站著、靜靜睡的時候身上沒有動畫；睡著的樣子放大三張給人看
    private static func sleep(_ library: LibraryModel) {
        for title in ["量子力學 上", "電磁學"] { _ = library.addNotebook(in: nil, title: title) }
        Task { @MainActor in
            var out = [await oneGhost()]
            await wait(1.5)
            guard let host = PetCenter.shared.host, let window = host.window else { return report(out + ["寵物沒有出現在畫面上：不對"]) }
            let pet = host.pet
            /// 接下來幾秒，有幾成的時間身上有動畫
            @MainActor func moving(_ seconds: Double) async -> Int {
                var yes = 0
                let n = Int(seconds / 0.05)
                for _ in 0 ..< n {
                    if pet.testMoving { yes += 1 }
                    await wait(0.05)
                }
                return yes * 100 / max(n, 1)
            }
            var shots: [(String, UIImage)] = []
            @MainActor func shoot(_ name: String) {
                let area = host.convert(pet.frame, to: window).insetBy(dx: -34, dy: -34)
                let f = UIGraphicsImageRendererFormat()
                f.scale = 3
                let all = UIGraphicsImageRenderer(size: window.bounds.size, format: f).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: false) }
                let r = CGRect(x: area.minX * 3, y: area.minY * 3, width: area.width * 3, height: area.height * 3)
                if let cut = all.cgImage?.cropping(to: r) { shots.append((name, UIImage(cgImage: cut, scale: 2, orientation: .up))) }
            }
            let idle = await moving(10.5)
            out.append("站著 10 秒：\(idle)% 的時間在動（以前 100%；應該 25～45%）\(idle >= 20 && idle <= 50 ? "：對" : "：不對")")
            // 畫面系統每秒花幾毫秒：以前（動畫一直掛著）和現在輪流各三次，最後拿掉寵物當底
            var before: [String] = [], after: [String] = []
            for _ in 0 ..< 3 {
                for old in [true, false] {
                    PetSprite.oldLoop = old
                    pet.resume()
                    await wait(0.5)
                    let v = await ScreenServer.cost { await wait(7) }
                    if old { before.append(ScreenServer.text(v)) } else { after.append(ScreenServer.text(v)) }
                }
            }
            pet.isHidden = true
            await wait(0.5)
            let none = await ScreenServer.cost { await wait(7) }
            pet.isHidden = false
            out.append("站著，畫面系統每秒幾毫秒：以前 \(before.joined(separator: "、"))｜現在 \(after.joined(separator: "、"))｜沒有寵物 \(ScreenServer.text(none))")
            pet.sleep()
            await wait(4.5)
            shoot("剛睡著，Z 往上飄")
            let first = await moving(14)
            await wait(9)                                      // 25 秒多：第一段結束
            let used = ScreenServer.ms, from = CACurrentMediaTime()
            let still = await moving(6)
            let quiet = ScreenServer.rate(from: used, at: from)
            shoot("靜靜睡")
            out.append("剛睡著：\(first)%（應該 100%）\(first > 95 ? "：對" : "：不對")；之後靜靜睡 \(still)%（應該 0%）\(still == 0 ? "：對" : "：不對")，畫面系統每秒 \(ScreenServer.text(quiet)) 毫秒")
            await wait(26)
            shoot("過一會兒又呼吸")
            out.append("過一會兒又動：\(pet.testMoving ? "對" : "不對")")
            pet.stay(.waiting)
            await wait(0.3)
            let awake = await moving(6)
            out.append("醒來：Z 不見了、會動 \(awake)%\(awake > 20 && awake < 80 ? "：對" : "：不對")")
            PowerLog.testHeat = 2
            await wait(4)
            let hot = await moving(5)
            PowerLog.testHeat = nil
            await wait(6)
            let cool = await moving(6)
            out.append("太熱時站著不動 \(hot)%\(hot == 0 ? "：對" : "：不對")；涼了又會動 \(cool)%\(cool > 20 ? "：對" : "：不對")")
            var x: CGFloat = 40
            for (name, image) in shots {
                let v = UIImageView(image: image)
                v.frame = CGRect(origin: CGPoint(x: x, y: window.bounds.height - image.size.height - 120), size: image.size)
                v.layer.borderWidth = 1
                v.layer.borderColor = UIColor.gray.cgColor
                let l = UILabel(frame: CGRect(x: x, y: v.frame.minY - 24, width: image.size.width, height: 20))
                l.text = name
                l.font = .systemFont(ofSize: 14)
                window.addSubview(v)
                window.addSubview(l)
                x += image.size.width + 14
            }
            report(out)
        }
    }

    /// 別的場景要一隻站在旁邊（petpower）
    static func oneGhost() async -> String { await add("ghost", "小幽靈", UIColor(red: 0.72, green: 0.86, blue: 1, alpha: 1)) }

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
            out.append("走一走：移動了 \(Int(abs(walked.midX - first.midX))) 點，高度差 \(Int(abs(walked.midY - first.midY)))，正在走或剛走到：\(host.isMoving || abs(walked.midX - first.midX) >= 65 ? "對" : "不對")")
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

    // MARK: v12.17.74：兩隻一起、帶東西回來、躲貓貓、雷射筆、戴東西、合照、聊天、日記

    private static func blue() async -> String { await add("iroha", "小夜曲", UIColor(red: 0.72, green: 0.78, blue: 1, alpha: 1)) }

    private static func pair() async -> [String] {
        let out = [await orange(), await blue()]
        PetCenter.shared.data.friendSet = true
        PetCenter.shared.data.friend = "iroha"
        PetCenter.shared.refreshBuddy()
        await wait(2.5)
        return out
    }

    /// 每一格看兩隻各換了幾次動作：折返點跳針就會換很多次（使用者回報的）
    private static func throwBall(_ host: PetHostView, _ v: CGVector) async -> (seconds: Double, turns: [Int], jump: CGFloat) {
        host.toys.roll(v)
        var turns = host.sprites.map { _ in 0 }
        var last = host.sprites.map(\.testAction)
        var places = host.sprites.map(\.center)
        var jump: CGFloat = 0
        let start = Date()
        while host.toys.phase != .ready, Date().timeIntervalSince(start) < 25 {
            await wait(0.016)
            for (i, s) in host.sprites.enumerated() {
                if s.testAction != last[i] { turns[i] += 1; last[i] = s.testAction }
                jump = max(jump, hypot(s.center.x - places[i].x, s.center.y - places[i].y))
                places[i] = s.center
            }
        }
        return (Date().timeIntervalSince(start), turns, jump)
    }

    /// 點寵物 → 音樂：兩個歌單挑一個（模擬器沒有音樂資料庫，只測選單和狀態）
    private static func songs() {
        Task { @MainActor in
            var out = [await orange()]
            await wait(2)
            guard let host = PetCenter.shared.host else { report(out + ["寵物沒有出來"]); return }
            let pet = PetCenter.shared, music = StudyMusic.shared, study = StudyCenter.shared
            pet.musicMenu()
            await wait(0.5)
            out.append("還沒選歌單：「\(host.testText)」：\(ok(!music.on))")
            study.saved.songs = [StudySong(id: "2", name: "讀書用的鋼琴", count: 48), StudySong(id: "5", name: "平常聽的", count: 210)]
            pet.musicMenu()
            await wait(0.5)
            out.append("兩個歌單：「\(host.testText)」")
            host.testChoose(0)
            await wait(0.3)
            out.append("選第一個：\(ok(music.playing && study.saved.song?.id == "2"))，「\(host.testText)」")
            pet.musicMenu()
            await wait(0.5)
            out.append("正在放的時候：「\(host.testText)」")
            host.testChoose(2)
            out.append("換成另一個：\(ok(music.playing && study.saved.song?.id == "5"))")
            pet.musicMenu()
            await wait(0.5)
            host.testChoose(0)
            out.append("停：\(ok(!music.on))")
            pet.musicMenu()                                    // 留給截圖
            await wait(1)
            report(out)
        }
    }

    /// 提示音：內附的、自己的（用算出來的聲音當檔案，走一樣的流程）、剪一段
    private static func tones(cut: Bool) {
        Task { @MainActor in
            var out = [await orange()]
            let study = StudyCenter.shared
            for one in ToneMaker.builtIn { out.append("\(one.name)：\(ok(ToneBox.shared.sound(one.id) != nil && ToneBox.shared.sound(one.id) != .default))") }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("測試的聲音.wav")
            try? ToneMaker.wav(ToneMaker.make("chime") + ToneMaker.make("wood") + ToneMaker.make("alarm")).write(to: file)
            do {
                let samples = try await Task.detached { try await ToneMaker.read(file) }.value
                let part = ToneMaker.cut(samples, from: 2.6, seconds: 1.5)
                out.append("讀檔 \(String(format: "%.1f", Double(samples.count) / ToneMaker.rate)) 秒、剪 \(part.count) 格：\(ok(abs(samples.count - 321_930) < 3000 && part.count == 66150))")
                let bad = ToneBox.shared.add(part, name: "剪好的木琴")
                study.saved.tone = study.saved.tones.last?.id ?? "system"
                out.append("加自己的：\(bad ?? "好了")、\(ToneBox.name(study.saved.tone))：\(ok(bad == nil && ToneBox.shared.sound(study.saved.tone) != .default))")
                out.append(await study.testNote())
                if cut {
                    Presenter.present(UIHostingController(rootView: ToneCutPage(cut: ToneCut(name: "測試的聲音", samples: samples)) { _ in }))
                } else {
                    Presenter.present(UIHostingController(rootView: NavigationStack { TonePage(title: "念完、休息完的聲音", chosen: .constant(study.saved.tone)) }))
                }
            } catch {
                out.append("讀不出來：不對，\((error as? ToneProblem)?.message ?? error.localizedDescription)")
            }
            await wait(2.5)
            report(out)
        }
    }

    /// 番茄鐘念到一半離開 App
    /// 版面沒動（v12.17.76）：5 分鐘以內整段算、超過整段不算，番茄鐘停住、有動自己接著數、可以補算；沒開番茄鐘也一樣
    private static func still(_ library: LibraryModel) {
        let book = library.addNotebook(in: nil, title: "量子力學 上")
        library.openNotebook = book
        Task { @MainActor in
            var out = [await orange()]
            await wait(3)
            guard let host = PetCenter.shared.host else { report(out + ["寵物沒有出來"]); return }
            let study = StudyCenter.shared
            let key = ActivityLog.dayKey(Date()), id = book.id.uuidString
            @MainActor func minutes() -> Int { Int((study.day(key).books.values.reduce(0, +) / 60).rounded()) }
            @MainActor func clock() -> String { host.testClock?.text ?? "沒有" }
            out.append("碰螢幕看得到：\(ok(study.testWatching))")
            // 沒開番茄鐘
            study.look()
            let zero = study.day(key).books[id] ?? 0
            study.testStill(240, step: 1)
            let held = (study.day(key).books[id] ?? 0) - zero
            study.look()
            let four = (study.day(key).books[id] ?? 0) - zero
            out.append("沒開番茄鐘，看 4 分鐘沒動：先記著 \(Int(held)) 秒，動了算進去 \(Int(four)) 秒：\(ok(held < 5 && abs(four - 240) < 8))")
            study.testStill(400, step: 1)
            study.look()
            let more = (study.day(key).books[id] ?? 0) - zero - four
            out.append("沒動 400 秒：多算 \(Int(more)) 秒：\(ok(more < 8))")
            // 番茄鐘
            study.start(StudyMode(focus: 25, rest: 5))
            host.close()
            let base = minutes()
            study.testSkip(5 * 60)
            study.testStill(4 * 60)
            let quiet = minutes() - base
            study.look()
            out.append("番茄鐘念 5 分鐘、停 4 分鐘：先 \(quiet)、動了 \(minutes() - base) 分鐘，\(clock())：\(ok(quiet == 5 && minutes() - base == 9 && clock() == "16 分"))")
            study.testStill(8 * 60)
            await wait(0.3)
            out.append("停 8 分鐘：\(clock())、\(minutes() - base) 分鐘：\(ok(study.stopped && clock() == "沒動" && minutes() - base == 9))")
            study.look()
            await wait(1.8)
            out.append("又動了：\(clock())、\(minutes() - base) 分鐘，「\(host.testText)」：\(ok(!study.stopped && clock() == "16 分" && minutes() - base == 9 && host.testText.contains("沒動")))")
            let mine = study.day(key).books[id] ?? 0, none = study.day(key).books[""] ?? 0
            host.testChoose(0)
            await wait(0.4)
            let got = (study.day(key).books[id] ?? 0) - mine, stray = (study.day(key).books[""] ?? 0) - none
            out.append("有在念：補算，\(clock())、\(minutes() - base) 分鐘、那一本多 \(Int(got)) 秒、沒開筆記本多 \(Int(stray)) 秒：\(ok(clock() == "8 分" && minutes() - base == 17 && abs(got - 480) < 4 && stray < 1))")
            // 停住的時候按暫停、繼續
            study.testStill(6 * 60)
            study.resume()
            let went = study.focusing
            study.pause()
            study.testStill(10 * 60)
            out.append("停住時按繼續就接著數，自己按的暫停不會自己跑掉：\(ok(went && !study.focusing && !study.stopped && clock() == "暫停"))")
            study.resume()
            // 最後幾分鐘沒動：時間到照樣念完
            study.testSkip(4 * 60)
            study.testStill(4 * 60 + 5)
            await wait(0.6)
            out.append("最後 4 分鐘沒動：時間到算念完，\(minutes() - base) 分鐘、\(study.day(key).fullRounds) 輪：\(ok(study.resting && minutes() - base == 25 && study.day(key).fullRounds == 1))")
            // 停住很久、停住的時候離開
            study.start(StudyMode(focus: 25, rest: 5))
            host.close()
            study.testSkip(10 * 60)
            study.testStill(3 * 3600)
            study.look()
            await wait(1.6)
            out.append("停 3 小時：那一輪記 10 分鐘，\(minutes() - base) 分鐘、\(study.day(key).rounds.count) 輪：\(ok(study.clock == nil && minutes() - base == 35 && study.day(key).rounds.count == 2))")
            study.start(StudyMode(focus: 25, rest: 5))
            host.close()
            study.testSkip(2 * 60)
            study.testStill(6 * 60)
            study.testAway(4 * 60)
            await wait(1.6)
            out.append("停住之後又離開 4 分鐘：回來接著數，\(clock())，「\(host.testText)」：\(ok(clock() == "23 分" && minutes() - base == 37 && host.testText.contains("10 分鐘")))")
            study.saved.still = 0
            study.testStill(9 * 60)
            out.append("設成照樣算：\(clock())、\(minutes() - base) 分鐘：\(ok(!study.stopped && clock() == "14 分" && minutes() - base == 46))")
            study.look()
            study.saved.still = 5
            study.testStill(7 * 60)
            study.look()
            await wait(1.8)                                    // 截圖：泡泡和倒數
            report(out)
        }
    }

    private static func away() {
        Task { @MainActor in
            var out = [await orange()]
            await wait(2)
            guard let host = PetCenter.shared.host else { report(out + ["寵物沒有出來"]); return }
            let study = StudyCenter.shared
            let key = ActivityLog.dayKey(Date())
            @MainActor func minutes() -> Int { Int((study.day(key).seconds / 60).rounded()) }
            study.start(StudyMode(focus: 25, rest: 5))
            study.testSkip(7 * 60)
            study.testAway(60)
            out.append("離開 1 分鐘：照算，\(host.testClock?.text ?? "沒有")、\(minutes()) 分鐘：\(ok(study.away == nil && host.testClock?.text == "17 分" && minutes() == 8))")
            study.testAway(12 * 60)
            await wait(1.6)
            out.append("離開 12 分鐘：先不算，\(host.testClock?.text ?? "沒有")、\(minutes()) 分鐘，「\(host.testText)」：\(ok(host.testClock?.text == "17 分" && minutes() == 8 && host.testText.contains("是在念書嗎")))")
            host.testChoose(0)
            await wait(0.4)
            out.append("有在念：算進去，\(host.testClock?.text ?? "沒有")、\(minutes()) 分鐘：\(ok(study.away == nil && host.testClock?.text == "5 分" && minutes() == 20))")
            study.testAway(8 * 60)                             // 剩 5 分鐘的時候離開 8 分鐘
            await wait(1.6)
            out.append("剩 5 分鐘時離開 8 分鐘：還是停在那裡，\(host.testClock?.text ?? "沒有")、\(minutes()) 分鐘：\(ok(host.testClock?.text == "5 分" && minutes() == 20 && study.day(key).fullRounds == 0))")
            host.testChoose(0)
            await wait(0.6)
            out.append("有在念：那一輪念完，\(minutes()) 分鐘、\(study.day(key).fullRounds) 輪，「\(host.testText)」：\(ok(study.resting && minutes() == 25 && study.day(key).fullRounds == 1))")
            study.start(StudyMode(focus: 25, rest: 5))
            study.testSkip(10 * 60)
            study.testAway(3 * 3600)
            await wait(1.6)
            out.append("離開 3 小時：那一輪收掉，\(minutes()) 分鐘、\(study.day(key).rounds.count) 輪（念完 \(study.day(key).fullRounds)），「\(host.testText)」：\(ok(study.clock == nil && minutes() == 35 && study.day(key).fullRounds == 1))")
            study.saved.awayRule = 2
            study.start(StudyMode(focus: 25, rest: 5))
            study.testAway(600)
            await wait(1.6)
            out.append("設成都不算：\(host.testClock?.text ?? "沒有")、不問：\(ok(host.testClock?.text == "25 分" && minutes() == 35 && !host.testText.contains("是在念書嗎")))")
            study.saved.awayRule = 1
            study.testAway(600)
            await wait(1.2)
            out.append("設成都算：\(host.testClock?.text ?? "沒有")、\(minutes()) 分鐘：\(ok(host.testClock?.text == "15 分" && minutes() == 45))")
            // 一本不到 10 分鐘的不記；開著番茄鐘念的照算
            var some = StudyDay()
            some.books = ["a": 300, "b": 900, "c": 599]
            let plain = some.seconds
            some.timed = ["a": 240]
            out.append("不到 10 分鐘的不記：\(Int(plain)) 秒、列出 \(some.shown.count) 本，番茄鐘裡的 \(Int(some.seconds)) 秒：\(ok(plain == 900 && some.shown.count == 1 && some.seconds == 1140))")
            // 音樂：不會自己放，按了才放；暫停跟著停、繼續接著放；新的一輪不自己放
            let music = StudyMusic.shared
            study.saved.songs = [StudySong(id: "2", name: "讀書用的鋼琴", count: 48), StudySong(id: "5", name: "平常聽的", count: 210)]
            study.start(StudyMode(focus: 25, rest: 5))
            let quiet = music.on
            await wait(0.6)
            let asked = host.testText
            host.testChoose(1)                                 // 開始的泡泡直接列兩個歌單：選第二個
            let on = music.on && study.saved.song?.id == "5"
            study.pause()
            let held = music.on
            study.resume()
            let again = music.on
            study.stop()
            study.start(StudyMode(focus: 25, rest: 5))
            out.append("音樂不會自己放：\(ok(!quiet && !music.on))，按了才放：\(ok(on))，跟著暫停、繼續：\(ok(!held && again))，「\(asked)」")
            study.saved.awayRule = 0                           // 留給截圖
            study.testAway(600)
            await wait(2)
            report(out)
        }
    }

    private static func duo(_ library: LibraryModel) {
        for title in ["量子力學 上", "電磁學", "線性代數"] { _ = library.addNotebook(in: nil, title: title) }
        Task { @MainActor in
            var out = await pair()
            guard let host = PetCenter.shared.host, let w = host.window else { report(out + ["寵物沒有出來"]); return }
            let a = host.pet.bodyFrame, b = host.buddy.bodyFrame
            out.append("兩隻站在 \(text(a))、\(text(b))，沒疊在一起、都在畫面裡：\(ok(host.paired && !a.insetBy(dx: 3, dy: 0).intersects(b) && w.bounds.contains(a) && w.bounds.contains(b)))")
            let hit = w.hitTest(CGPoint(x: b.midX, y: b.midY), with: nil)
            out.append("點得到第二隻：\(ok(hit === host.buddy))")
            host.wander()
            await wait(4)
            let a2 = host.pet.bodyFrame, b2 = host.buddy.bodyFrame
            out.append("一起走：主角 \(Int(a2.midX - a.midX))、第二隻 \(Int(b2.midX - b.midX))，沒疊在一起：\(ok(!a2.insetBy(dx: 3, dy: 0).intersects(b2)))")
            // 丟球：從不同方向丟，看折返有沒有一直換動作
            for v in [CGVector(dx: -1900, dy: -900), CGVector(dx: -700, dy: -1500), CGVector(dx: 1200, dy: -1300), CGVector(dx: -300, dy: -260), CGVector(dx: -2600, dy: 300)] {
                host.stopPlaying()
                await wait(0.3)
                host.toys.bring(.ball, "🎾")
                await wait(0.6)
                let r = await throwBall(host, v)
                out.append(String(format: "丟 (%.0f, %.0f)：%.1f 秒，換動作 %@ 次，一格最多移動 %.0f 點：", v.dx, v.dy, r.seconds, r.turns.map(String.init).joined(separator: "、"), r.jump) + ok(r.seconds < 20 && r.turns.allSatisfy { $0 <= 8 } && r.jump < 60))
            }
            host.stopPlaying()
            await wait(4)
            PetCenter.shared.chatTogether()
            var said: [String] = []
            for _ in 0 ..< 60 {
                await wait(0.25)
                if !host.testText.isEmpty, said.last != host.testText { said.append(host.testText) }
                if !PetCenter.shared.chatting { break }
            }
            out.append("聊天：\(said.joined(separator: "／"))：\(ok(said.count >= 2 && !said.contains { $0.contains("{") }))")
            PetCenter.shared.buddyTapped()
            await wait(1)
            if let bubble = host.testState.bubble {
                out.append("點第二隻：「\(host.testText)」，泡泡在牠那邊：\(ok(abs(bubble.midX - host.buddy.bodyFrame.midX) < 220 && !bubble.insetBy(dx: PetBubble.edge, dy: PetBubble.edge).intersects(host.buddy.bodyFrame.insetBy(dx: 6, dy: 6))))")
            }
            let away = CGPoint(x: host.bounds.midX, y: 200)
            let own = host.testState.bubble.map { CGPoint(x: $0.midX, y: $0.midY) } ?? .zero
            out.append("點旁邊算外面、點泡泡不算：\(ok(host.isOutside(away) && !host.isOutside(own) && !host.isOutside(host.pet.center)))，裝在視窗上：\(ok(w.gestureRecognizers?.contains { $0.delegate === host } == true))")
            host.tappedOutside()
            await wait(0.4)
            out.append("收起來了：\(ok(!host.isTalking && !host.isOutside(away)))")
            PetCenter.shared.buddyTapped()                     // 留給截圖
            await wait(1)
            report(out)
        }
    }

    private static func gift(xmas: Bool) {
        Task { @MainActor in
            if xmas { PetCenter.testDay = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 10)) }
            var out = await pair()
            guard let host = PetCenter.shared.host else { report(out + ["寵物沒有出來"]); return }
            let pet = PetCenter.shared
            if xmas {
                pet.dressAll()
                out.append("聖誕節自己戴上聖誕帽：\(ok(pet.wear(of: "kaguya-2")?.hat == "santa" && host.pet.testHat != nil))")
                pet.greet("測試")
                await wait(1)
                out.append("招呼：「\(host.testText)」")
                if let b = host.testState.bubble?.insetBy(dx: PetBubble.edge, dy: PetBubble.edge), let hat = host.pet.testHat {
                    out.append("泡泡 \(text(b)) 沒蓋到帽子 \(text(hat))：\(ok(!b.intersects(hat.insetBy(dx: 4, dy: 4))))")
                } else {
                    out.append("泡泡或帽子沒有出來：不對")
                }
            } else {
                pet.data.leftAt = PetCenter.now() - 1000
                pet.checkTrip(PetCenter.now())
                out.append("離開 17 分鐘：沒有出門：\(ok(pet.waitingGift == nil))")
                pet.data.leftAt = PetCenter.now() - 5000
                pet.checkTrip(PetCenter.now())
                out.append("離開 83 分鐘：有出門：\(ok(pet.waitingGift != nil))")
                pet.waitingGift = nil
                if let one = PetTreasure.all.first(where: { $0.rank == 2 }) { pet.bringGift(one) }
                await wait(5)
                out.append("帶回來：「\(host.testText)」，圖鑑 \(pet.data.treasures.count) 種：\(ok(pet.data.treasures.count == 1 && host.isTalking))")
                pet.data.giftCount = PetTreasure.perDay
                pet.data.leftAt = PetCenter.now() - 5000
                pet.checkTrip(PetCenter.now())
                out.append("一天最多 3 次：\(ok(pet.waitingGift == nil))")
            }
            report(out)
        }
    }

    private static func hide(_ library: LibraryModel) {
        for title in ["量子力學 上", "電磁學", "線性代數", "工程數學", "近代物理"] { _ = library.addNotebook(in: nil, title: title) }
        Task { @MainActor in
            var out = [await orange()]
            await wait(4)
            guard let host = PetCenter.shared.host, let w = host.window else { report(out + ["寵物沒有出來"]); return }
            out.append("首頁的封面 \(PetSpots.cards.count) 個：\(ok(PetSpots.cards.count >= 5))")
            for i in 0 ..< 3 {
                PetCenter.shared.startHide()
                await wait(6)
                guard let r = host.hiding else { out.append("第 \(i + 1) 次沒有躲起來：不對"); continue }
                let behind = PetSpots.cards.values.contains { abs(host.convert($0, from: nil).minY - r.maxY) < 2 }
                let hit = w.hitTest(CGPoint(x: r.midX, y: r.midY), with: nil)
                let card = w.hitTest(CGPoint(x: r.midX, y: r.maxY + 40), with: nil)
                out.append("躲在 \(text(r))，在封面後面：\(ok(behind))，在畫面裡：\(ok(w.bounds.contains(r)))，點得到：\(ok(hit === host.pet))，沒擋到封面：\(ok(card !== host.pet))")
                PetCenter.shared.tapped()
                await wait(1)
                out.append("找到了：「\(host.testText)」，回復原狀：\(ok(host.hiding == nil && host.pet.layer.mask == nil))")
                await wait(4)
            }
            // 開始寫字、換地方：都要自己出來
            PetCenter.shared.startHide()
            await wait(6)
            PetCenter.shared.roomChanged()
            await wait(0.5)
            out.append("換地方就出來：\(ok(host.hiding == nil && host.pet.alpha == 1))")
            PetCenter.shared.startHide()                       // 留給截圖
            await wait(6)
            report(out)
        }
    }

    private static func laser() {
        Task { @MainActor in
            var out = await pair()
            guard let host = PetCenter.shared.host, let w = host.window else { report(out + ["寵物沒有出來"]); return }
            PetCenter.shared.playLaser()
            await wait(0.4)
            let mid = CGPoint(x: host.bounds.midX, y: host.bounds.midY)
            out.append("筆落在畫面上給光點用：\(ok(w.hitTest(host.convert(mid, to: nil), with: nil) is PetLightPad))")
            var turns = 0
            var stacked = 0
            var last = host.pet.testAction
            for i in 0 ..< 360 {
                let t = Double(i) / 60
                host.toys.shine(CGPoint(x: mid.x + 330 * cos(t * 1.1), y: mid.y + 190 * sin(t * 1.7)))
                await wait(0.016)
                if host.pet.testAction != last { turns += 1; last = host.pet.testAction }
                if i > 90, host.pet.bodyFrame.insetBy(dx: 12, dy: 0).intersects(host.buddy.bodyFrame.insetBy(dx: 12, dy: 0)) { stacked += 1 }
            }
            out.append("兩隻疊在一起的時間：\(stacked * 100 / 270)%：\(ok(stacked < 60))")
            let far = hypot(host.pet.center.x - (host.toys.toy?.center.x ?? 0), host.pet.center.y - (host.toys.toy?.center.y ?? 0))
            out.append("追了 6 秒：離光點 \(Int(far))、換動作 \(turns) 次、撲到 \(host.toys.caught) 次：\(ok(far < 320 && turns < 40))")
            host.toys.shine(CGPoint(x: host.pet.center.x, y: host.pet.center.y + 30))
            await wait(2)
            out.append("光點停住：撲到 \(host.toys.caught) 次：\(ok(host.toys.caught > 0))")
            PetCenter.shared.laserDone(nil)
            await wait(0.6)
            out.append("不玩了：「\(host.testText)」，筆又能寫字：\(ok(!(w.hitTest(host.convert(mid, to: nil), with: nil) is PetLightPad)))")
            await wait(4)
            PetCenter.shared.playLaser()                       // 留給截圖
            for i in 0 ..< 60 {
                host.toys.shine(CGPoint(x: mid.x + CGFloat(i) * 3, y: mid.y - 60))
                await wait(0.016)
            }
            report(out)
        }
    }

    private static func sheet(_ scene: String, _ library: LibraryModel) {
        fake(library)
        Task { @MainActor in
            var out = await pair()
            let pet = PetCenter.shared
            pet.setWear("kaguya-2", PetWear(hat: "santa"))
            pet.setWear("iroha", PetWear(hat: "bow"))
            for (i, one) in PetTreasure.all.enumerated() where i % 3 != 1 { pet.data.treasures[one.id] = 1 + i % 4 }
            StudyCenter.shared.setMood(.good, day: ActivityLog.dayKey(Date()))
            await wait(1)
            switch scene {
            case "petwear": PetWearPage.present()
            case "petbag": PetBagPage.present()
            case "petphoto": PetPhotoPage.present()
            default: PetChatPage.present()
            }
            await wait(4)
            if scene == "petchat" {
                out.append("Apple 智慧：\(VoicePolish.unavailableReason() ?? "可以用")")
                out.append("給模型的說明 \(PetChat.rules().count) 個字，沒有漏換的：\(ok(!PetChat.rules().contains("{")))")
                out.append("整理回覆：\(ok(PetChat.clean("你：**没关系**，休息一下\n他：好") == "沒關係，休息一下"))")
            }
            if scene == "petphoto", let image = PetPhoto.make(color: 3, books: true, words: "測試") {
                out.append("合照 \(Int(image.size.width * image.scale))×\(Int(image.size.height * image.scale))：\(ok(image.size.width * image.scale == 1080))")
            }
            report(out)
        }
    }

    private static func diary(_ library: LibraryModel) {
        UserDefaults.standard.set("record", forKey: "logbookMode")
        fake(library)
        Task { @MainActor in
            var out = await pair()
            let pet = PetCenter.shared
            pet.jot { $0.fed = 2; $0.balls = 5; $0.petted = 3; $0.gifts = ["貝殼"] }
            StudyCenter.shared.setMood(.good, day: ActivityLog.dayKey(Date()))
            pet.writeDiaries()
            let old = pet.journal.values.filter { $0.text != nil }.count
            out.append("補寫前幾天的：\(old) 篇：\(ok(old >= 5))")
            out.append("今天的：\(pet.diary(ActivityLog.dayKey(Date()))?.text ?? "沒有")")
            library.logbookOpen = true
            await wait(3)
            report(out)
        }
    }

    /// 首頁拖曳的判斷（真的手指拖只能實機測）：照系統的順序叫同一套程式
    private static func drag(_ library: LibraryModel) {
        let folder = library.addFolder(in: nil, name: "物理").id
        let other = library.addFolder(in: nil, name: "數學").id
        let books = ["量子力學", "電磁學", "線性代數"].map { library.addNotebook(in: nil, title: $0).id }
        Task { @MainActor in
            await wait(2)
            var out: [String] = []
            let size = CGSize(width: 180, height: 230)
            @MainActor func on(_ id: UUID, folder isFolder: Bool) -> ReorderDropDelegate { ReorderDropDelegate(target: id, folderID: nil, library: library, isFolder: isFolder, size: size) }
            @MainActor func order() -> [UUID] { library.items(in: nil).map(\.id) }
            // 1. 資料夾拖進資料夾：從邊緣慢慢進去，資料夾不可以跑掉
            HomeDrag.shared.lift(other)
            let before = order()
            var moves = 0, flips = 0, lit = false
            for i in 0 ..< 60 {
                on(folder, folder: true).handle(CGPoint(x: 6 + CGFloat(i) * 2, y: 90))
                await wait(0.016)
                if order() != before { moves += 1 }
                if (HomeDrag.shared.hover == folder) != lit { lit.toggle(); flips += 1 }
            }
            out.append("從邊緣拖進資料夾：排列沒有動 \(ok(moves == 0))，亮起來 \(flips) 次：\(ok(flips == 1 && lit))")
            // 2. 亮著的時候手指晃到邊緣、名稱上：還是亮的
            for p in [CGPoint(x: 10, y: 90), CGPoint(x: 170, y: 100), CGPoint(x: 90, y: 215)] { on(folder, folder: true).handle(p); await wait(0.1) }
            out.append("晃一下還是亮的：\(ok(HomeDrag.shared.hover == folder))")
            on(folder, folder: true).drop(CGPoint(x: 90, y: 90))
            await wait(0.5)
            out.append("放進去了：\(ok(library.folder(other)?.parentID == folder && HomeDrag.shared.active == nil))")
            // 3. 快速掃過：不換位置；停一下才換
            HomeDrag.shared.lift(books[0])
            let start = order()
            for id in [books[1], books[2]] { on(id, folder: false).handle(CGPoint(x: 90, y: 90)); await wait(0.06); on(id, folder: false).dropLeft() }
            out.append("快速掃過不換位置：\(ok(order() == start))")
            on(books[2], folder: false).handle(CGPoint(x: 90, y: 90))
            await wait(0.5)
            let moved = order()
            out.append("停一下就讓開：\(ok(moved != start && moved.firstIndex(of: books[0]) == start.firstIndex(of: books[2])))")
            // 4. 資料夾邊緣停久一點：換位置；中間停久：打開
            on(folder, folder: true).handle(CGPoint(x: 8, y: 90))
            await wait(0.25)
            let early = order() == moved
            await wait(0.5)
            out.append("資料夾邊緣：停久一點才換位置：\(ok(early && order() != moved))")
            on(books[1], folder: false).dropLeft()
            on(folder, folder: true).handle(CGPoint(x: 90, y: 90))
            await wait(2)
            out.append("中間停久就打開：\(ok(library.springRequest?.openFolder == folder))")
            library.clearDrag()
            // 5. 只是長按看選單：東西收掉後自己收尾
            HomeDrag.shared.lift(books[1])
            do { _ = HomeDragItem(object: "x" as NSString) }
            await wait(1.2)
            out.append("放在別的地方也會收尾：\(ok(HomeDrag.shared.id == nil))")
            // 只是長按：不出現「放到最後」；拖到一半沒了消息：6 秒後收掉，再拖還接得起來
            HomeDrag.shared.lift(books[1])
            await wait(0.5)
            out.append("只是長按，沒有出現「放到最後」：\(ok(HomeDrag.shared.active == nil))")
            on(books[1], folder: false).handle(CGPoint(x: 90, y: 90))
            let shown = HomeDrag.shared.active != nil
            await wait(HomeDrag.quiet + 1.2)
            let gone = HomeDrag.shared.active == nil
            on(books[1], folder: false).handle(CGPoint(x: 90, y: 90))
            out.append("沒動靜會自己收掉、再拖接得起來：\(ok(shown && gone && HomeDrag.shared.active != nil))")
            library.clearDrag()
            // 留給截圖：拖著一本，資料夾亮著
            library.springRequest = LibraryModel.SpringRequest(openFolder: nil)
            await wait(1)
            HomeDrag.shared.lift(books[1])
            on(folder, folder: true).handle(CGPoint(x: 90, y: 90))
            await wait(0.6)
            report(out)
        }
    }

    /// 筆盒三條線：縮到最近的角落
    private static func tuck(_ library: LibraryModel) {
        library.openNotebook = library.addBoard(in: nil, title: "考研", width: 20 * 842, height: 20 * 595)
        Task { @MainActor in
            await wait(4)
            let box = PenBoxModel.shared
            var out: [String] = []
            for (dock, corner) in [(PenDock.trailing, PenCorner.topTrailing), (.top, .topLeading), (.bottom, .bottomLeading), (.leading, .topLeading)] {
                box.minimized = false
                box.dock = dock
                await wait(0.4)
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { box.tuck() }
                await wait(0.6)
                out.append("停在 \(dock.rawValue)：縮到 \(box.corner.rawValue)：\(ok(box.minimized && box.corner == corner && box.dock == dock))")
            }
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
            StudyCenter.shared.saved.songs = [StudySong(id: "2", name: "讀書用的鋼琴", count: 48), StudySong(id: "4", name: "電影配樂", count: 73)]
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
            // 「兩隻一起出來」的開關（v12.17.76）：關掉記得是誰；沒選過就先用彩葉，沒有彩葉就別的一隻
            let pet = PetCenter.shared
            pet.data.friend = "ghost3"
            pet.setPaired(false)
            let off = pet.data.friend == nil
            pet.setPaired(true)
            let back = pet.data.friend == "ghost3"
            out.append(await add("iroha", "檸檬", UIColor(red: 1, green: 0.93, blue: 0.6, alpha: 1)))
            pet.data.friend = nil
            pet.data.lastFriend = nil
            pet.setPaired(true)
            let usual = pet.data.friend == "iroha"
            pet.data.pets.removeAll { $0.id == "iroha" }
            pet.setPaired(true)
            let other = pet.data.friend != nil && pet.data.friend != "iroha" && pet.data.friend != pet.data.current
            out.append("開關：關掉 \(ok(off))、再開是同一隻 \(ok(back))、第一次是彩葉 \(ok(usual))、沒有彩葉就換別隻 \(ok(other))")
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
