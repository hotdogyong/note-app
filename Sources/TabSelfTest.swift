import UIKit

// TabSelfTest.swift（v12.20.1）：最上面那排分頁真的用手指滑。平常使用時什麼都不會做。
//   tabscroll：十個分頁，在分頁上面左右滑、點最後面的、換了之後這一排留在原地、長按換位置、滑的時候不會換到別本
//   noteflag：筆記本的工具列、長按圓盤沒有圖釘，那個位子是旗子；以前釘的還在、從 ⋯ 打開清單；截圖左下角是圓盤的樣子
@MainActor
enum TabSelfTest {
    private static var lines: [String] = []
    private static func say(_ ok: Bool, _ text: String) {
        lines.append((ok ? "對：" : "不對：") + text)
        print(lines.last ?? "")
    }
    private static func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    /// 那一排：最上面、裡面比看得到的寬很多的捲動區
    private static func strip(_ window: UIWindow) -> UIScrollView? {
        var todo: [UIView] = [window]
        while !todo.isEmpty {
            let v = todo.removeFirst()
            if let s = v as? UIScrollView, s.window != nil {
                let r = s.convert(s.bounds, to: nil)
                if r.minY < 60, r.height < 60, r.width > 300, s.contentSize.width > r.width + 200 { return s }
            }
            todo += v.subviews
        }
        return nil
    }
    private static func still(_ window: UIWindow) async -> CGFloat {
        var last: CGFloat = -1, calm = 0
        for _ in 0 ..< 60 where calm < 4 {
            await wait(0.1)
            let x = strip(window)?.contentOffset.x ?? -1
            calm = x == last ? calm + 1 : 0
            last = x
        }
        return last
    }

    static func run(_ library: LibraryModel) {
        Task { @MainActor in
            if SelfTest.scene == "noteflag" { await flags(library) } else { await steps(library) }
            print("====== 結果：\(lines.count) 項，不對的 \(lines.filter { $0.hasPrefix("不對") }.count) 項")
            print(StackGauge.text)
            print("[場景結果]")
        }
    }

    private static func steps(_ library: LibraryModel) async {
        for m in library.tabMetas { library.closeTab(m.id) }
        var made: [NotebookMeta] = []
        for i in 1 ... 10 {
            let m = library.addNotebook(in: nil, title: "分頁 \(i)")
            made.append(m)
            library.openNotebook = library.notebook(m.id) ?? m
            await wait(0.5)
        }
        library.switchTab(made[0].id)
        await wait(3)
        guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first, let s = strip(window) else {
            return say(false, "找不到分頁那一排")
        }
        let r = s.convert(s.bounds, to: nil), y = r.midY
        print("　　十個分頁，看得到 \(Int(r.width))、全長 \(Int(s.contentSize.width))，停在 \(Int(s.contentOffset.x))")
        say(library.tabMetas.count == 10 && s.contentOffset.x < 4, "換到第一個：這一排捲到看得到它")

        // 一段一段滑到最右邊
        var at: [Int] = []
        for _ in 0 ..< 5 {
            _ = await FakePencil.finger([(CGPoint(x: r.maxX - 60, y: y), 0), (CGPoint(x: r.minX + 60, y: y), 0.25)], in: window)
            at.append(Int(await still(window)))
        }
        let end = s.contentSize.width - r.width
        say((at.first ?? 0) > 100, "在分頁上往左滑一下：捲了 \(at.first ?? 0)")
        say(abs(CGFloat(at.last ?? 0) - end) < 3, "滑到最右邊：\(at)，最後面是 \(Int(end))")
        say(library.openNotebook?.id == made[0].id, "滑的時候沒有換到別本")

        // 點最後面那一個：換過去，這一排留在原地
        let lastTab = CGPoint(x: r.maxX - 34 - 4 - 6 - 130, y: y)
        _ = await FakePencil.finger([(lastTab, 0)], in: window)
        await wait(3)
        say(library.openNotebook?.id == made[9].id, "點最後面那一個：換到「\(library.openNotebook?.title ?? "")」")
        let kept = await still(window)
        say(abs(kept - end) < 3, "換過去之後這一排留在原地（\(Int(kept))）")

        // 慢慢滑（先停一下再動）也要能滑；往回滑
        _ = await FakePencil.finger([(CGPoint(x: r.minX + 100, y: y), 0), (CGPoint(x: r.maxX - 100, y: y), 0.8)], in: window)
        let back = await still(window)
        say(back < end - 100, "慢慢往回滑：到 \(Int(back))")

        // 長按換位置：按住看得到的第二個，往右拖一格
        guard let s2 = strip(window) else { return say(false, "那一排不見了") }
        let step: CGFloat = 214
        let i = Int(((s2.contentOffset.x + step) / step).rounded(.up))
        let p = CGPoint(x: r.minX + 6 + CGFloat(i) * step + 60 - s2.contentOffset.x, y: y)
        let order = library.tabMetas.map(\.id), open = library.openNotebook?.id
        guard order.indices.contains(i + 1) else { return say(false, "沒有地方可以拖（第 \(i + 1) 個）") }
        _ = await FakePencil.finger([(p, 0)], in: window, holding: 0.7) { [(CGPoint(x: p.x + 150, y: y), 0.4)] }
        await wait(0.8)
        var want = order
        want.swapAt(i, i + 1)
        say(library.tabMetas.map(\.id) == want, "長按第 \(i + 1) 個往右拖：跟右邊那個換位置")
        say(library.openNotebook?.id == open, "放開不會又算成點一下")
        let parked = await still(window)
        say(abs(parked - back) < 3, "換位置的時候這一排沒有跟著捲（\(Int(parked))）")
        _ = await FakePencil.finger([(CGPoint(x: r.maxX - 60, y: y), 0), (CGPoint(x: r.minX + 200, y: y), 0.25)], in: window)
        let after = await still(window)
        say(after > parked + 50, "換完位置還是滑得動（\(Int(after))）")
    }

    // MARK: noteflag

    private static func find(_ root: UIView, _ ok: (UIView) -> Bool) -> UIView? {
        if ok(root) { return root }
        for v in root.subviews { if let hit = find(v, ok) { return hit } }
        return nil
    }

    private static func flags(_ library: LibraryModel) async {
        var data = NotebookData(rows: [PageRow(), PageRow()])
        var pin = BoardPin(name: "以前釘的", x: 300, y: 300, percent: 1)
        pin.pageID = data.rows[0].pages[0].id
        data.pins = [pin]
        let meta = library.addNotebook(in: nil, title: "旗子測試", data: data)
        library.openNotebook = library.notebook(meta.id) ?? meta
        await wait(4)
        guard let v = NotebookView.openViews.allObjects.first(where: { $0.window != nil && $0.model.meta.id == meta.id }), let window = v.window else { return say(false, "筆記本沒有打開") }
        let flag = PlaceMarkButton.place
        say(flag.midX > window.bounds.midX && flag.width > 10, "旗子在右邊（\(Int(flag.midX)),\(Int(flag.midY))，畫面寬 \(Int(window.bounds.width))）")
        _ = await FakePencil.finger([(CGPoint(x: flag.midX, y: flag.midY), 0)], in: window)
        await wait(0.6)
        say(v.model.placeMarks.count == 1, "點一下旗子：插了一面")
        let first = v.model.placeMarks.first?.y ?? 0

        // 長按空白處 → 圓盤右上那一格
        let p = CGPoint(x: window.bounds.midX, y: window.bounds.height * 0.62)
        var wheel: UIImage?
        _ = await FakePencil.finger([(p, 0)], in: window, holding: 1.0) {
            if find(window, { $0 is RadialMenuView }) != nil {
                let r = CGRect(x: p.x - 190, y: p.y - 190, width: 380, height: 380)
                wheel = UIGraphicsImageRenderer(size: r.size).image { _ in
                    window.drawHierarchy(in: CGRect(x: -r.minX, y: -r.minY, width: window.bounds.width, height: window.bounds.height), afterScreenUpdates: false)
                }
                say(true, "圓盤出來了")
            } else {
                say(false, "圓盤沒有出來（\(FakePencil.touched)）")
            }
            return [(CGPoint(x: p.x + 69, y: p.y - 69), 0.3)]
        }
        await wait(0.8)
        // 離第一面很近，照規則換成新的這一面
        let now = v.model.placeMarks.last?.y ?? 0
        say(!v.model.placeMarks.isEmpty && now > first + 50, "滑到右上那一格放開：旗子插在按的地方（高度 \(Int(first)) → \(Int(now))，共 \(v.model.placeMarks.count) 面）")
        say(v.model.notebook.pins == [pin], "以前釘的還在、沒有多出圖釘")

        // ⋯ → 以前的圖釘
        let spot = CGPoint(x: window.bounds.width - 46, y: flag.midY)
        let more = find(window) { $0 is UIControl && $0.interactions.contains { $0 is UIContextMenuInteraction } && $0.convert($0.bounds, to: nil).insetBy(dx: -8, dy: -8).contains(spot) } as? UIControl
        more?.performPrimaryAction()
        await wait(1.2)
        let row = find(window, { ($0 as? UILabel)?.text?.hasPrefix("以前的圖釘") == true })
        say(row != nil, "⋯ 裡有「以前的圖釘」（\(more == nil ? "沒有找到 ⋯" : "按到 ⋯")）")
        if let row {
            let r = row.convert(row.bounds, to: nil)
            _ = await FakePencil.finger([(CGPoint(x: r.midX, y: r.midY), 0)], in: window)
            await wait(1.5)
            say(window.rootViewController?.presentedViewController != nil, "按了打開圖釘的清單")
        }
        if let wheel {
            let view = UIImageView(image: wheel)
            view.frame = CGRect(x: 20, y: window.bounds.height - 420, width: 380, height: 380)
            view.layer.borderWidth = 2
            window.addSubview(view)
        }
    }
}
