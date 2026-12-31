import PencilKit
import SwiftUI
import UIKit

// InvertSelfTest.swift（v12.19.0）：筆記本的頁面反相。平常使用時什麼都不會做。
//   invert：白紙上放黑、紅、藍、綠、螢光筆和字，五種反相各量幾個點的顏色，跟算出來的比；彩色照原本的也量一次；
//   假的手指點一下（開、關）、長按（出清單、放開不算點）、按清單上的一種；選取框不跟著反相。截圖停在清單開著，左下角是每一種的樣子

@MainActor
enum InvertSelfTest {
    private static var lines: [String] = []
    private static func say(_ ok: Bool, _ text: String) {
        lines.append((ok ? "對：" : "不對：") + text)
        print(lines.last ?? "")
    }
    private static func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    /// 要量的筆跡：名稱、顏色、粗細
    private static let inks: [(String, PKInk, CGFloat)] = [
        ("黑", PKInk(.pen, color: UIColor(red: 0, green: 0, blue: 0, alpha: 1)), 16),
        ("紅", PKInk(.pen, color: UIColor(red: 0.90, green: 0.20, blue: 0.18, alpha: 1)), 16),
        ("藍", PKInk(.pen, color: UIColor(red: 0.10, green: 0.35, blue: 0.90, alpha: 1)), 16),
        ("綠", PKInk(.pen, color: UIColor(red: 0.10, green: 0.60, blue: 0.25, alpha: 1)), 16),
        ("螢光筆", PKInk(.marker, color: .systemYellow), 24),
    ]
    private static func spot(_ i: Int) -> CGPoint { CGPoint(x: 150 + CGFloat(i) * 72, y: 260) }

    static func run(_ library: LibraryModel) {
        Task { @MainActor in
            for key in [InvertLook.styleKey, InvertLook.keepKey, InvertLook.toldKey] { UserDefaults.standard.removeObject(forKey: key) }
            var data = NotebookData(rows: [PageRow()])
            data.rows[0].pages[0].paper = PaperStyle(pattern: 0, color: 1)
            var black = TextBox(), red = TextBox()
            black.text = "黑字：波函數要歸一化"
            red.text = "紅字：這裡會考"
            var texts: [TextBox] = []
            for (i, y) in [90.0, 140.0].enumerated() {
                var t = i == 0 ? black : red
                t.fontSize = 24
                t.rgba = i == 0 ? [0, 0, 0, 1] : [0.85, 0.15, 0.15, 1]
                t.x = 60
                t.y = y
                t.width = 460
                texts.append(t)
            }
            data.rows[0].pages[0].texts = texts
            let made = library.addNotebook(in: nil, title: "反相測試", data: data)
            let page = Store.loadNotebook(made.id).rows[0].pages[0].id
            Store.saveDrawing(PKDrawing(strokes: inks.enumerated().map { (i, k) -> PKStroke in
                let p = spot(i)
                let pts = (0 ... 20).map { (j: Int) -> PKStrokePoint in
                    let y: CGFloat = p.y - 40 + CGFloat(j) * 4
                    return PKStrokePoint(location: CGPoint(x: p.x, y: y), timeOffset: Double(j) * 0.01, size: CGSize(width: k.2, height: k.2),
                                         opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
                }
                return PKStroke(ink: k.1, path: PKStrokePath(controlPoints: pts, creationDate: Date()))
            }), pageID: page)
            library.openNotebook = library.notebook(made.id) ?? made
            await wait(4)
            guard let v = NotebookView.openViews.allObjects.first(where: { $0.window != nil && $0.model.meta.id == made.id }), let window = v.window, let pv = v.pageViews[page] else {
                return SelfTest.show("不對：筆記本沒有打開")
            }
            await steps(v, window, pv)
            // 清單開著給截圖看：結果只印出來，不蓋在畫面上
            print("反相：不對的 \(lines.filter { $0.hasPrefix("不對") }.count) 項")
            print(StackGauge.text)
            print("[場景結果]")
        }
    }

    /// 畫面現在的樣子（一點一個像素）
    private static func shot(_ window: UIWindow) -> UIImage {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.preferredRange = .standard
        return UIGraphicsImageRenderer(size: window.bounds.size, format: f).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: false) }
    }

    /// 那幾個點附近 5×5 的平均顏色
    private static func colors(_ image: UIImage, _ at: [CGPoint]) -> [[Double]] {
        guard let cg = image.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return [] }
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { b in
            CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return at.map { p in
            var sum = [0.0, 0.0, 0.0], n = 0.0
            for y in Int(p.y) - 2 ... Int(p.y) + 2 {
                for x in Int(p.x) - 2 ... Int(p.x) + 2 where x >= 0 && y >= 0 && x < w && y < h {
                    for k in 0 ..< 3 { sum[k] += Double(px[(y * w + x) * 4 + k]) / 255 }
                    n += 1
                }
            }
            return sum.map { $0 / max(n, 1) }
        }
    }

    private static func hex(_ c: [Double]) -> String { "#" + c.map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined() }

    private static func steps(_ v: NotebookView, _ window: UIWindow, _ pv: NotePageView) async {
        let s = pv.bounds.width / max(pv.page.spec.width, 1)
        func screen(_ p: CGPoint) -> CGPoint { pv.convert(CGPoint(x: p.x * s, y: p.y * s), to: nil) }
        let names = ["白紙"] + inks.map(\.0)
        let at = [screen(CGPoint(x: 100, y: 330))] + inks.indices.map { screen(spot($0)) }
        let a = screen(CGPoint(x: 50, y: 70)), b = screen(CGPoint(x: 480, y: 320))
        let area = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
        var samples: [(String, UIImage)] = []
        func keep(_ name: String, _ image: UIImage) {
            let k = 170 / area.width
            samples.append((name, UIGraphicsImageRenderer(size: CGSize(width: 170, height: area.height * k)).image { _ in
                image.draw(in: CGRect(x: -area.minX * k, y: -area.minY * k, width: image.size.width * k, height: image.size.height * k))
            }))
        }
        await wait(0.5)
        let first = shot(window), plain = colors(first, at)
        keep("不反相", first)
        lines.append("　　原本：" + zip(names, plain).map { $0 + " " + hex($1) }.joined(separator: "　"))

        // 每一種量一次，跟算出來的比
        v.model.inverted = true
        for keepsColor in [false, true] {
            for style in InvertStyle.all {
                let look = InvertLook(style: style, keepsColor: keepsColor)
                look.save()
                await wait(0.35)
                let image = shot(window), got = colors(image, at)
                keep(style.name + (keepsColor ? "・彩色照原本" : ""), image)
                let want = plain.map { look.map($0) }
                let off = zip(got, want).map { g, w in zip(g, w).map { abs($0 - $1) }.max() ?? 1 }
                say(got.count == names.count && off.allSatisfy { $0 < 0.05 } && pv.invertLook == look,
                    "\(style.name)\(keepsColor ? "、彩色照原本的" : "")：" + zip(names, got).map { $0 + " " + hex($1) }.joined(separator: "　") + "（最多差 \(Int((off.max() ?? 1) * 100))%）")
                if keepsColor, got.count > 3 {
                    say(got[2][0] > got[2][1] + 0.2 && got[2][0] > got[2][2] + 0.2 && got[3][2] > got[3][0] + 0.2, "\(style.name)：紅筆還是紅的、藍筆還是藍的")
                }
            }
        }

        // 選取框、控制點在反相的上面，顏色不變
        InvertLook().save()
        v.showSelection(on: pv, indices: [1])
        await wait(0.5)
        let order = pv.subviews
        let top = order.lastIndex { $0 is SelectionEditorView } ?? -1, cover = order.lastIndex { $0.layer.compositingFilter != nil } ?? 99
        say(top > cover, "選取框在反相那幾層上面")
        v.dismissShapeEditor()
        await wait(0.3)

        // 真的點、長按
        let place = CGPoint(x: InvertButton.place.midX, y: InvertButton.place.midY)
        func panel() -> UIViewController? { window.rootViewController?.presentedViewController }
        _ = await FakePencil.finger([(place, 0)], in: window)
        await wait(0.6)
        say(!v.model.inverted && pv.invertLook == nil, "點一下：關掉")
        _ = await FakePencil.finger([(place, 0)], in: window)
        await wait(0.6)
        say(v.model.inverted && pv.invertLook == InvertLook.saved, "再點一下：打開，用上次選的那一種")
        _ = await FakePencil.finger([(place, 0)], in: window, holding: 0.7)
        await wait(1)
        say(panel() != nil && v.model.inverted, "長按：出清單，放開不算點（\(FakePencil.touched)）")
        if let view = panel()?.view {
            let r = view.convert(view.safeAreaLayoutGuide.layoutFrame, to: nil)
            func press(_ i: Int) async -> String { FakePencil.activate(CGPoint(x: r.midX, y: r.minY + 12 + 23 + CGFloat(i) * 50), in: view) ?? "沒按到" }
            let blue = await press(4)
            await wait(0.5)
            say(v.model.inverted && InvertLook.saved.style.id == "blue" && pv.invertLook?.style.id == "blue" && panel() != nil, "清單按「深藍」：馬上換、清單留著（按到 \(blue)）")
            let none = await press(0)
            await wait(0.5)
            say(!v.model.inverted && pv.invertLook == nil, "清單按「不反相」（按到 \(none)）")
            let gray = await press(1)
            await wait(0.5)
            say(v.model.inverted && pv.invertLook?.style.id == "gray", "再按「深灰」：打開（按到 \(gray)）")
            lines.append("　　清單 \(Int(r.width))×\(Int(r.height))")
        }

        // 左下角貼每一種的樣子
        var x: CGFloat = 12, y = window.bounds.height - 470
        for (name, image) in samples {
            if x + 170 > window.bounds.width { x = 12; y += image.size.height + 24 }
            let label = UILabel(frame: CGRect(x: x, y: y, width: 170, height: 16))
            label.text = name
            label.font = .systemFont(ofSize: 11, weight: .semibold)
            label.textColor = .black
            label.backgroundColor = .systemYellow
            let picture = UIImageView(image: image)
            picture.frame = CGRect(x: x, y: y + 16, width: 170, height: image.size.height)
            window.addSubview(label)
            window.addSubview(picture)
            x += 178
        }
    }
}
