import PencilKit
import SwiftUI
import UIKit

// PenInkSelfTest.swift（v12.17.86）：筆盒的顏色鈕。平常使用時什麼都不會做。
//   pencolor：假的手指真的按（點、按住滑過去、往外拉、按住放開、被系統打斷），假的 Pencil 真的寫，看寫出來是什麼顏色；存檔、別本；最後是動畫拍幾格
//   pencolordock：停在右、左、上、下，整排拿出來的樣子；十二個顏色；反過來排
//   pencolorpick：挑顏色的視窗、筆的設定（截圖停在挑顏色的視窗）
//   pencolorwide：iPad 橫放，十一支筆、整排拿出來（截圖是橫的）
//   penstrip（v12.17.87）：十支筆、工具真的用手指滑，點看得到的那一支、長按換順序，直放和橫放；百分比留在左下角；旗子的長按

@MainActor
enum PenInkSelfTest {
    static let scenes = ["pencolor", "pencolordock", "pencolorpick", "pencolorwide", "penstrip"]

    private static var lines: [String] = []
    private static func say(_ ok: Bool, _ text: String) {
        lines.append((ok ? "對：" : "不對：") + text)
        print(lines.last ?? "")
    }
    private static func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    private static let mix = PenInk(PenPreset.black, dark: PenPreset.white)
    private static let red = PenInk([1, 0.42, 0.42]), blue = PenInk([0.45, 0.72, 1]), yellow = PenInk([1, 0.85, 0.2]), green = PenInk([0.45, 0.85, 0.45])

    static func run(_ library: LibraryModel) {
        Task { @MainActor in
            let first = library.addNotebook(in: nil, title: "換顏色"), other = library.addNotebook(in: nil, title: "另一本")
            library.openNotebook = library.notebook(first.id) ?? first
            await wait(4)
            guard let v = NotebookView.openViews.allObjects.first(where: { $0.window != nil && $0.model.meta.id == first.id }), let window = v.window else {
                return SelfTest.show("不對：筆記本沒有打開")
            }
            let box = PenBoxModel.shared
            box.minimized = false
            box.dock = .trailing
            box.setInkTray(false)
            for p in box.presets { box.setInks(p.id, []) }
            box.select(.preset(box.presets[0].id))
            await wait(0.6)
            switch SelfTest.scene {
            case "pencolordock": await docks(window)
            case "pencolorpick": await pick(window)
            case "pencolorwide": await wide(window)
            case "penstrip": await strip(v, window)
            default: await steps(v, window, library, first, other)
            }
        }
    }

    // MARK: 真的按

    private static func finger(_ path: [(CGPoint, Double)], _ window: UIWindow) async {
        _ = await FakePencil.finger(path, in: window)
        await wait(0.55)
    }
    private static func tap(_ p: CGPoint, _ window: UIWindow) async { await finger([(p, 0)], window) }
    private static var button: CGPoint { CGPoint(x: InkButton.onScreen.midX, y: InkButton.onScreen.midY) }

    /// 點旁邊空白的地方收掉彈出的視窗（直接叫系統收，SwiftUI 會以為還開著）
    private static func closePopover(_ window: UIWindow) async {
        await tap(CGPoint(x: 60, y: window.bounds.height * 0.62), window)
        await wait(0.6)
    }

    private static func rgb(_ c: UIColor?) -> [Int] {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        c?.getRed(&r, green: &g, blue: &b, alpha: nil)
        return [r, g, b].map { Int(($0 * 255).rounded()) }
    }
    private static func near(_ c: UIColor?, _ ink: [Double]) -> Bool {
        c != nil && zip(rgb(c), ink).allSatisfy { abs($0 - Int(($1 * 255).rounded())) <= 2 }
    }

    private static func steps(_ v: NotebookView, _ window: UIWindow, _ library: LibraryModel, _ first: NotebookMeta, _ other: NotebookMeta) async {
        let box = PenBoxModel.shared
        let pen = box.presets[0].id
        guard let pv = v.pageViews.values.first else { return SelfTest.show("不對：沒有頁面") }
        var now: PenInk? { box.currentPreset.map { PenInk($0) } }
        func isNow(_ ink: PenInk) -> Bool { now.map { $0.same(ink) } ?? false }
        func hand() -> UIColor? { (pv.canvas.tool as? PKInkingTool)?.color }
        let darkPaper = pv.page.isDarkBackground
        func want(_ ink: PenInk) -> [Double] { darkPaper ? ink.dark ?? ink.rgb : ink.rgb }     // 萬用照紙的深淺

        // 還沒有常用顏色：點一下是挑顏色的視窗
        await tap(button, window)
        await wait(0.6)
        let popped = window.rootViewController?.presentedViewController
        say(popped != nil, "還沒有常用顏色，點一下：打開挑顏色的視窗")
        print("　　按的地方 \(button)，碰到 \(FakePencil.touched)；找不到的：\(FakePencil.missing.sorted())")
        say(box.inkList(pen).count == 1, "現在的顏色自動放在第一個")
        await closePopover(window)
        say(window.rootViewController?.presentedViewController == nil, "點旁邊：視窗收起來")

        // 三個以內：點一下換下一個
        box.setInks(pen, [mix, red, blue])
        box.useInk(mix)
        await wait(0.3)
        say(near(hand(), darkPaper ? PenPreset.white : PenPreset.black), "萬用：\(darkPaper ? "深色紙上拿的是白色" : "淺色紙上拿的是黑色")（\(rgb(hand()))）")
        var seen: [String] = []
        for ink in [red, blue, mix, red] {
            await tap(button, window)
            seen.append(now?.name ?? "—")
            say(isNow(ink) && near(hand(), want(ink)), "點一下：換成\(ink.name)，畫布上拿的也是（\(rgb(hand()))）")
        }
        say(!box.inkTray, "三個以內點一下不會跑出整排（\(seen.joined(separator: "、"))）")

        // 按住、滑過去、放開
        let start = button
        var watch: [String] = []
        let path = Task { @MainActor in
            await wait(0.45)
            watch.append("按住 0.45 秒：整排\(box.showsInkTray ? "出來了" : "沒出來")")
        }
        // 先按住，等整排出來才知道要滑到哪裡
        _ = await FakePencil.finger([(start, 0)], in: window, holding: 0.6) {
            [(InkButton.center(1, of: 3, vertical: true), 0.12), (InkButton.center(2, of: 3, vertical: true), 0.12)]
        }
        await path.value
        await wait(0.5)
        say(isNow(blue), "按住、滑到第三個放開：換成\(now?.name ?? "—")（\(watch.joined())）")
        say(!box.inkTray, "滑著選好之後自己收回去")

        // 按住放開、沒有選：留在外面；點裡面的顏色；寫字的時候也留著
        _ = await FakePencil.finger([(button, 0)], in: window, holding: 0.6) { [] }
        await wait(0.5)
        say(box.showsInkTray && isNow(blue), "按住放開、沒有選：整排留在外面，顏色不變")
        await tap(InkButton.center(1, of: 3, vertical: true), window)
        say(isNow(red) && box.inkTray, "點整排裡的第二個：換成\(now?.name ?? "—")，整排還在")
        let mid = pv.convert(CGPoint(x: pv.bounds.midX - 60, y: pv.bounds.midY), to: nil)
        print(await FakePencil.choose(on: pv.canvas, at: mid).split(separator: "\n").last ?? "")
        let before = pv.canvas.drawing.strokes.count
        _ = await FakePencil.write(FakePencil.scribble(at: CGPoint(x: mid.x - 60, y: mid.y + 80), size: 90, turn: 2), on: pv.canvas)
        await wait(1)
        let written = pv.canvas.drawing.strokes
        say(written.count == before + 1 && near(written.last?.ink.color, red.rgb), "真的寫一筆：多了 \(written.count - before) 筆，顏色 \(rgb(written.last?.ink.color))")
        say(box.showsInkTray, "寫完字整排還在外面")
        await tap(InkButton.center(4, of: 3, vertical: true), window)
        say(!box.inkTray, "點箭頭：收回去")

        // 往畫面裡面一拉：不用等
        let p = button
        _ = await FakePencil.finger([(p, 0), (CGPoint(x: p.x - 8, y: p.y), 0.02), (CGPoint(x: p.x - 26, y: p.y + 2), 0.02)], in: window)
        await wait(0.5)
        say(box.inkTray && isNow(red), "往畫面裡面一拉：整排出來，顏色不變")
        await tap(InkButton.center(4, of: 3, vertical: true), window)
        // 拉得又快又遠，手指已經停在整排上面：也只是拿出來
        _ = await FakePencil.finger([(p, 0), (CGPoint(x: p.x - 60, y: p.y), 0.06)], in: window)
        await wait(0.5)
        say(box.inkTray && isNow(red), "拉得又快又遠：整排出來，沒有誤選（\(now?.name ?? "—")）")
        await tap(button, window)
        say(!box.inkTray && isNow(red), "整排在外面，再點一下顏色鈕：收回去，顏色不變")

        // 按到一半被系統打斷：不可以卡在「按著」
        _ = await FakePencil.finger([(button, 0)], in: window, holding: 0.08, cancel: true) { [] }
        await wait(0.6)
        say(!box.inkTray && isNow(red), "按到一半被打斷：什麼都沒發生")
        await tap(button, window)
        say(isNow(blue), "打斷之後再點一下：照樣換下一個（\(now?.name ?? "—")）")

        // 四個以上：點一下整排拿出來
        box.setInks(pen, [mix, red, blue, yellow, green])
        await wait(0.3)
        await tap(button, window)
        say(box.showsInkTray && isNow(blue), "五個顏色，點一下：整排拿出來，顏色不變")
        await tap(InkButton.center(3, of: 5, vertical: true), window)
        say(isNow(yellow), "點第四個：\(now?.name ?? "—")")

        // 換成橡皮擦、別支筆：整排先不見，換回來還在
        box.select(.eraser)
        await wait(0.3)
        say(!box.showsInkTray && box.inkTray, "拿橡皮擦：整排先不見")
        box.select(.preset(box.presets[1].id))
        await wait(0.3)
        say(!box.showsInkTray, "別支筆沒有常用顏色：也沒有整排")
        box.select(.preset(pen))
        await wait(0.3)
        say(box.showsInkTray, "拿回這支筆：整排還在")
        say(abs(box.sideCover - 136) < 1, "文字工具列要讓開 \(Int(box.sideCover)) 點")

        // 縮在角落：Pencil 握一下還是可以換
        withAnimation(PenBoxView.motion) { box.tuck() }
        await wait(0.6)
        box.tapInk()
        say(isNow(green) && box.inkTray, "筆盒縮在角落時換下一個：\(now?.name ?? "—")")
        withAnimation(PenBoxView.motion) { box.minimized = false }
        await wait(0.6)

        // 存檔：重新讀一次；備份的名單裡有；別本看得到同樣的常用顏色，現在的顏色各自記
        let kept = box.inks
        box.save()
        box.inks = [:]
        box.inkTray = false
        box.reloadFromDefaults()
        say(box.inks == kept && box.inkTray, "重新讀設定：常用顏色、整排在外面都還在")
        say(Store.settingsPrefixes.contains { PenBoxModel.inkKey.hasPrefix($0) }, "跟著設定一起備份")
        box.enterNotebook(first.id)
        say(isNow(green), "回到這一本：還是剛剛的顏色（\(now?.name ?? "—")）")
        library.openNotebook = library.notebook(other.id) ?? other
        await wait(3)
        box.select(.preset(pen))
        say(box.currentInks.count == 5, "另一本：同一支筆也有這五個常用顏色")
        say(!isNow(green), "另一本：現在的顏色是它自己的（\(now?.name ?? "—")）")
        box.duplicate(pen)
        say(box.currentPreset?.id != pen && box.currentInks.count == 5, "複製一支筆：常用顏色一起帶過去")
        if let copy = box.currentPreset?.id { box.delete(copy); box.setInks(copy, []) }
        box.select(.preset(pen))

        // 動畫：放慢拍幾格
        box.setInkTray(false)
        await wait(0.8)
        PenBoxView.slow = 10
        var rows: [(String, [UIImage])] = []
        let c = InkButton.onScreen
        let area = CGRect(x: window.bounds.width - 190, y: c.midY - 190, width: 190, height: 380)
        box.setInkTray(true)
        rows.append(("拿出來（放慢 10 倍：0.03、0.08、0.14、0.22、0.35、0.6 秒）", await film(window, area, [0.03, 0.08, 0.14, 0.22, 0.35, 0.6])))
        await wait(2)
        box.setInkTray(false)
        rows.append(("收回去（0.03、0.08、0.14、0.22、0.35 秒）", await film(window, area, [0.03, 0.08, 0.14, 0.22, 0.35])))
        await wait(2)
        PenBoxView.slow = 1
        box.setInkTray(true)
        await wait(0.6)

        let bad = lines.filter { $0.hasPrefix("不對") }
        SelfTest.show("筆盒的顏色鈕（v12.17.86）：\(lines.count) 項，不對的 \(bad.count) 項" + (bad.isEmpty ? "" : "\n") + bad.joined(separator: "\n"))
        paste(rows, on: window, from: 330)
    }

    private static func film(_ window: UIWindow, _ area: CGRect, _ times: [Double]) async -> [UIImage] {
        let start = CACurrentMediaTime()
        var out: [UIImage] = []
        for t in times {
            let left = start + t * PenBoxView.slow - CACurrentMediaTime()
            if left > 0 { await wait(left) }
            out.append(shot(window, area, 0.66))
        }
        return out
    }

    private static func shot(_ window: UIWindow, _ area: CGRect, _ k: CGFloat) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: area.width * k, height: area.height * k)).image { _ in
            window.drawHierarchy(in: CGRect(x: -area.minX * k, y: -area.minY * k, width: window.bounds.width * k, height: window.bounds.height * k), afterScreenUpdates: false)
        }
    }

    private static func paste(_ rows: [(String, [UIImage])], on window: UIWindow, from top: CGFloat) {
        var y = top
        for (title, images) in rows {
            let label = UILabel(frame: CGRect(x: 12, y: y, width: window.bounds.width - 24, height: 20))
            label.text = title
            label.font = .systemFont(ofSize: 13, weight: .semibold)
            label.textColor = .black
            label.backgroundColor = .systemYellow
            window.addSubview(label)
            y += 22
            var x: CGFloat = 12
            for image in images {
                let v = UIImageView(image: image)
                v.frame = CGRect(origin: CGPoint(x: x, y: y), size: image.size)
                v.layer.borderWidth = 1
                v.layer.borderColor = UIColor.systemOrange.cgColor
                window.addSubview(v)
                x += image.size.width + 6
            }
            y += (images.map(\.size.height).max() ?? 0) + 10
        }
    }

    /// 左下角的百分比沒有被筆盒、整排顏色蓋住，也沒有被擠走（v12.17.87，使用者：百分比要留在左下角）
    private static func corners(_ name: String, _ window: UIWindow) {
        let box = PenBoxModel.shared
        let r = InkButton.trayOnScreen
        let known = box.inkCover.rect
        say(!box.showsInkTray || hypot(r.midX - known.midX, r.midY - known.midY) < 2, "\(name)：算的位置跟畫面上一樣（\(Int(known.minX)),\(Int(known.minY))）")
        let covers = [box.boxCover.rect, box.showsInkTray ? r : .zero].filter { !$0.isEmpty }
        for v in NotebookView.openViews.allObjects where v.window != nil {
            for (i, c) in v.cornerFrames.enumerated() {
                let home = i > 0 || (abs(c.minX - 16) < 1 && abs(c.maxY - (window.bounds.height - 28)) < 1)      // 第一個是百分比
                say(home && !covers.contains { $0.intersects(c) }, "\(name)：\(i == 0 ? "百分比在左下角" : "位置預覽")，沒有被蓋住（\(Int(c.minX)),\(Int(c.minY))）")
            }
        }
    }

    // MARK: 樣子

    private static func docks(_ window: UIWindow) async {
        let box = PenBoxModel.shared
        let pen = box.presets[0].id
        var shots: [UIImage] = []
        let look = [mix, red, blue, yellow, green]
        let many = [mix, PenInk(PenPreset.blue3F53D9, dark: PenPreset.white)] + PenSettingsView.swatches.prefix(10).map { PenInk($0) }
        box.useInk(red)
        for (dock, list, reversed) in [(PenDock.trailing, look, false), (.leading, look, false), (.top, look, false), (.bottom, look, false), (.trailing, many, true), (.bottom, many, true)] {
            box.dock = dock
            box.reversed = reversed
            box.setInks(pen, list)
            box.setInkTray(true)
            await wait(1.2)
            shots.append(shot(window, window.bounds, 0.32))
            let r = InkButton.trayOnScreen
            say(window.bounds.insetBy(dx: 2, dy: 2).contains(r) && !r.intersects(InkButton.onScreen), "停在 \(dock.rawValue)、\(list.count) 個：整排在 \(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))×\(Int(r.height))")
            corners("停在 \(dock.rawValue)、\(list.count) 個", window)
        }
        box.reversed = false
        box.dock = .trailing
        box.setInks(pen, look)
        await wait(0.6)
        let bad = lines.filter { $0.hasPrefix("不對") }
        SelfTest.show("停在四邊、十二個顏色、反過來排：不對的 \(bad.count) 項" + bad.map { "\n" + $0 }.joined())
        paste([("停在右、左｜最右邊：十二個顏色、筆盒反過來排（停在右、下）", Array(shots[0 ..< 2])), ("停在上、下", Array(shots[2 ..< 4]))], on: window, from: 210)
        // 右半邊放十二個的
        var y: CGFloat = 232
        for image in shots.suffix(2) {
            let v = UIImageView(image: image)
            v.frame = CGRect(origin: CGPoint(x: window.bounds.width - image.size.width - 8, y: y), size: image.size)
            v.layer.borderWidth = 1
            v.layer.borderColor = UIColor.systemTeal.cgColor
            window.addSubview(v)
            y += image.size.height + 32
        }
    }

    private static func pick(_ window: UIWindow) async {
        let box = PenBoxModel.shared
        let pen = box.presets[0].id
        // 先拍筆的設定（最下面多一排常用顏色）
        box.setInks(pen, [mix, red, blue])
        box.useInk(red)
        box.requestSettings()
        await wait(1.5)
        let settings = shot(window, CGRect(x: window.bounds.width - 460, y: 60, width: 460, height: 860), 0.8)
        await closePopover(window)
        box.setInks(pen, [mix, red, blue, yellow])
        box.setInkTray(true)
        await wait(0.6)
        await tap(InkButton.center(4, of: 4, vertical: true), window)      // 整排最後面的 ＋
        await wait(1.2)
        say(window.rootViewController?.presentedViewController != nil, "整排後面的 ＋：打開挑顏色的視窗")
        print(lines.joined(separator: "\n"))
        let v = UIImageView(image: settings)
        v.frame = CGRect(origin: CGPoint(x: 8, y: 150), size: settings.size)
        v.layer.borderWidth = 1
        v.layer.borderColor = UIColor.systemOrange.cgColor
        window.addSubview(v)
        print("[場景結果]")
    }

    // MARK: 用滑的（v12.17.87）

    /// 筆盒裡用滑的那一段，還有一格多長（照長度找：六支筆 286、三個工具 154；縫縮小的時候 276、150）
    private static func scroller(_ window: UIWindow, _ cells: Int) -> (UIScrollView, CGFloat)? {
        func look(_ v: UIView, _ length: CGFloat) -> UIScrollView? {
            if let s = v as? UIScrollView, abs(max(s.bounds.width, s.bounds.height) - length) < 1.5, min(s.bounds.width, s.bounds.height) < 70 { return s }
            for x in v.subviews.reversed() { if let s = look(x, length) { return s } }
            return nil
        }
        for gap in [PenCell.gap, PenCell.tight] {
            let step = PenCell.button + gap
            if let s = look(window, CGFloat(cells) * step - gap + PenCell.peek) { return (s, step) }
        }
        return nil
    }

    private static func strip(_ v: NotebookView, _ window: UIWindow) async {
        let box = PenBoxModel.shared
        // 旗子：長按出清單；清單收起來之後點一下要馬上有反應
        let flag = CGPoint(x: PlaceMarkButton.place.midX, y: PlaceMarkButton.place.midY)
        _ = await FakePencil.finger([(flag, 0)], in: window, holding: 0.7) { [] }
        await wait(0.8)
        say(v.model.placeMarkListShown && v.model.placeMarks.isEmpty, "長按旗子：清單出來，沒有順便插旗（碰到 \(FakePencil.touched)）")
        if !v.model.placeMarkListShown { print("　　旗子交給：" + FakePencil.gestures + "\n　　旗子那裡：" + FakePencil.under(flag, in: window)) }
        await closePopover(window)
        await tap(flag, window)
        say(!v.model.placeMarkListShown && v.model.placeMarks.count == 1, "清單收起來之後點一下旗子：插了一面（\(v.model.placeMarks.count)）")

        while box.presets.count < 14 { box.add(.pen) }
        for i in box.presets.indices { box.presets[i].rgba = PenSettingsView.swatches[(i + 3) % 15] + [1] }
        var shots: [UIImage] = []
        let old = window.frame
        for wide in [false, true] {
            let name = wide ? "橫放" : "直放"
            if wide { window.frame = CGRect(x: 0, y: 0, width: 1180, height: 820) }
            box.dock = .trailing
            box.select(.preset(box.presets[0].id))
            await wait(1.5)
            let see = wide ? 6 : PenBoxView.tallPens             // 直放看得到比較多支（v12.19.0）
            guard let (s, step) = scroller(window, see) else { say(false, "\(name)：找不到 \(see) 支筆那一段（筆盒 \(box.boxCover.rect)）"); continue }
            func top() -> CGPoint { let r = s.convert(s.bounds, to: nil); return CGPoint(x: r.midX, y: r.minY + 20) }      // 第一格的中間
            func cell(_ k: Int) -> CGPoint { CGPoint(x: top().x, y: top().y + CGFloat(k) * step) }
            func still() -> Bool { window.rootViewController?.presentedViewController == nil }
            say(abs(s.contentOffset.y) < 1, "\(name)：十四支筆，看得到 \(see) 支，停在最前面（裡面全長 \(Int(s.contentSize.height))、一格 \(Int(step))，筆盒 \(Int(box.boxCover.rect.minY))…\(Int(box.boxCover.rect.maxY))）")
            corners(name, window)
            shots.append(shot(window, window.bounds, 0.33))
            // 往上滑
            _ = await FakePencil.finger([(cell(4), 0), (CGPoint(x: cell(4).x, y: cell(4).y - 120), 0.25)], in: window)
            var last = -1.0, calm = 0                            // 等它自己停下來（雲端機器慢的時候一秒還在滑）
            for _ in 0 ..< 50 where calm < 4 {
                await wait(0.1)
                calm = s.contentOffset.y == last ? calm + 1 : 0
                last = s.contentOffset.y
            }
            let first = Int((s.contentOffset.y / step).rounded())
            say(first > 0 && abs(s.contentOffset.y - CGFloat(first) * step) < 1.5, "\(name)：在筆上面往上滑：捲到第 \(first + 1) 支，停在整格（\(s.contentOffset.y)）")
            say(box.selection == .preset(box.presets[0].id) && still(), "\(name)：滑的時候沒有選到別支、沒有打開設定")
            shots.append(shot(window, window.bounds, 0.33))
            // 點看得到的第三支
            let want = min(first + 2, 13)
            await tap(cell(2), window)
            say(box.selection == .preset(box.presets[want].id), "\(name)：點看得到的第三支：選到第 \(want + 1) 支（現在是第 \((box.presets.firstIndex { .preset($0.id) == box.selection } ?? -1) + 1) 支）")
            say(Int((s.contentOffset.y / step).rounded()) == first, "\(name)：看得到的筆點了不會再捲")
            // 長按拖一格
            let moving = box.presets[want].id
            _ = await FakePencil.finger([(cell(2), 0)], in: window, holding: 0.6) { [(CGPoint(x: cell(2).x, y: cell(2).y + 46), 0.3)] }
            await wait(0.6)
            if box.presets.firstIndex(where: { $0.id == moving }) == want { print("　　筆交給：" + FakePencil.gestures + "\n　　筆那裡：" + FakePencil.under(cell(2), in: window)) }
            say(box.presets.firstIndex { $0.id == moving } == want + 1, "\(name)：長按往下拖一格：從第 \(want + 1) 支換到第 \((box.presets.firstIndex { $0.id == moving } ?? -1) + 1) 支")
            say(still() && box.selection == .preset(moving), "\(name)：放開沒有打開設定")
            // 長按不動、放開：什麼都不做
            let order = box.presets.map(\.id)
            _ = await FakePencil.finger([(cell(3), 0)], in: window, holding: 0.6) { [] }
            await wait(0.6)
            say(still() && box.presets.map(\.id) == order, "\(name)：長按不動再放開：順序沒變、沒有打開設定")
            await tap(cell(3), window)
            await wait(0.5)
            say(!still(), "\(name)：再點一下選中的那支：打開設定")
            await closePopover(window)
            // 選到看不到的：自己捲過去
            box.select(.preset(box.presets[13].id))
            await wait(0.8)
            say(abs(s.contentOffset.y - CGFloat(14 - see) * step) < 1.5, "\(name)：選最後一支：捲到最後（\(s.contentOffset.y)）")
            shots.append(shot(window, window.bounds, 0.33))
            box.select(.preset(box.presets[0].id))
            await wait(0.8)
            say(abs(s.contentOffset.y) < 1.5, "\(name)：選第一支：捲回最前面（\(s.contentOffset.y)）")
            // 工具：直放全部看得到，橫放看得到三個、其他用滑的
            if !wide {
                let r = box.boxCover.rect
                box.select(.eraser)
                await tap(CGPoint(x: r.midX, y: r.maxY - 26), window)
                say(scroller(window, 3) == nil && box.selection == (box.onBoard ? .frame : .cutter), "\(name)：工具全部看得到，點得到最後一個（\(box.selection)）")
                await closePopover(window)
                box.select(.preset(box.presets[0].id))
                await wait(0.5)
            } else if let (t, step) = scroller(window, 3) {
                let r = t.convert(t.bounds, to: nil)
                _ = await FakePencil.finger([(CGPoint(x: r.midX, y: r.maxY - 40), 0), (CGPoint(x: r.midX, y: r.maxY - 110), 0.2)], in: window)
                await wait(0.8)
                say(abs(t.contentOffset.y - step) < 1.5, "\(name)：工具往上滑：看得到第四個（\(t.contentOffset.y)）")
            } else { say(false, "\(name)：找不到三個工具那一段") }
        }
        // 縮在左下角：圓鈕在百分比上面，百分比不動
        window.frame = old
        await wait(1)
        box.corner = .bottomLeading
        box.minimized = true
        await wait(1)
        corners("縮在左下角", window)
        shots.append(shot(window, CGRect(x: 0, y: window.bounds.height - 300, width: 300, height: 300), 0.8))
        box.minimized = false
        await wait(0.8)
        let bad = lines.filter { $0.hasPrefix("不對") }
        paste([("直放：十支筆、往上滑、選最後一支", Array(shots.prefix(3))), ("橫放", Array(shots.dropFirst(3).prefix(3)))], on: window, from: 260)
        if let last = shots.last {
            let i = UIImageView(image: last)
            i.frame = CGRect(origin: CGPoint(x: 200, y: window.bounds.height - last.size.height - 20), size: last.size)
            window.addSubview(i)
        }
        SelfTest.show("筆盒用滑的（v12.17.87）：\(lines.count) 項，不對的 \(bad.count) 項" + bad.map { "\n" + $0 }.joined())
    }

    private static func wide(_ window: UIWindow) async {
        let box = PenBoxModel.shared
        let pen = box.presets[0].id
        while box.presets.count < 11 { box.add(.pen) }
        box.select(.preset(pen))
        box.setInks(pen, [mix, red, blue, yellow, green])
        // iPad 的視窗模式不讓程式轉向：直接把視窗撐成橫的大小來排
        let old = window.frame
        window.frame = CGRect(x: 0, y: 0, width: 1180, height: 820)
        await wait(2)
        box.setInks(pen, [mix, PenInk(PenPreset.blue3F53D9, dark: PenPreset.white)] + PenSettingsView.swatches.prefix(10).map { PenInk($0) })
        var shots: [UIImage] = []
        for dock in [PenDock.trailing, .leading, .bottom] {
            box.dock = dock
            box.setInkTray(false)
            await wait(1)
            say(window.bounds.contains(InkButton.onScreen), "橫放 \(window.bounds.size)、停在 \(dock.rawValue)：顏色鈕在 \(InkButton.onScreen)")
            corners("停在 \(dock.rawValue)、收回去", window)
            shots.append(shot(window, window.bounds, 0.33))
            box.setInkTray(true)
            await wait(1.2)
            say(window.bounds.contains(InkButton.trayOnScreen), "整排在 \(InkButton.trayOnScreen)")
            corners("停在 \(dock.rawValue)、整排拿出來", window)
            shots.append(shot(window, window.bounds, 0.33))
        }
        window.frame = old
        box.dock = .trailing
        box.setInkTray(false)
        await wait(1)
        print(lines.joined(separator: "\n"))
        paste([("橫放，停在右邊：收回去、整排拿出來", Array(shots[0 ..< 2])), ("停在左邊", Array(shots[2 ..< 4])), ("停在下面", Array(shots[4 ..< 6]))], on: window, from: 230)
        SelfTest.show("橫放、十一支筆、十二個顏色：不對的 \(lines.filter { $0.hasPrefix("不對") }.count) 項")
        print("[場景結果]")
    }
}
