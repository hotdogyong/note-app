import PDFKit
import PencilKit
import SwiftUI
import UIKit

/// 自動測試（v12.17.79）：
///   exportrun：真的匯出再讀回來（選頁數、順序、字能不能選、目錄、白底、紙膠帶、一張兩頁、圖片、中途停止、200 頁要多久）
///   exportpanel：匯出面板；exportpick：白底、選了幾頁；exportboard：白板匯出＋面板；tuckanim：筆盒收起來的動畫（放慢拍幾格）
@MainActor
enum ExportSelfTest {
    private static func ok(_ b: Bool) -> String { b ? "對" : "不對" }

    static func setUp(_ library: LibraryModel) {
        ExportStyle.saved = ExportStyle()
        if SelfTest.scene == "exportboard" || SelfTest.scene == "tuckanim" {
            let meta = library.addBoard(in: nil, title: "匯出測試白板", width: 20 * 842, height: 20 * 595)
            var data = Store.loadNotebook(meta.id)
            if SelfTest.scene == "exportboard", var page = data.rows.first?.pages.first {
                let x = page.spec.width / 2 - 500, y = page.spec.height / 2 - 380
                var texts: [TextBox] = []
                for (i, t) in ["## 高斯定律\n\n$$\\oint \\vec E\\cdot d\\vec A=\\frac{Q}{\\varepsilon_0}$$", "只有對稱的時候才好用", "安培定律", "很遠的角落"].enumerated() {
                    var b = TextBox()
                    b.text = t
                    b.fontSize = 22
                    b.markdown = i == 0 ? true : nil
                    b.x = x + [40, 60, 600, 2600][i]
                    b.y = y + [60, 330, 80, 1500][i]
                    b.width = 320
                    b.fixedWidth = i == 0 ? 320 : nil
                    if i == 1 { b.fill = [0.53, 0.58, 0.95]; b.fillMode = 2; b.shape = 1 }
                    texts.append(b)
                }
                page.texts = texts
                page.links = [BoxLink(from: texts[0].id, fromSide: 2, to: texts[1].id, toSide: 0)]
                data.rows[0].pages[0] = page
                data.frames = [BoardFrame(name: "第二章 靜電學", x: x, y: y, width: 460, height: 420, color: 0),
                               BoardFrame(name: "第五章 靜磁學", x: x + 560, y: y, width: 400, height: 300, color: 1)]
                Store.saveNotebook(data, id: meta.id)
                Store.saveDrawing(PKDrawing(strokes: [wave(CGPoint(x: x + 640, y: y + 200), .white)]), pageID: page.id)
            }
            library.openNotebook = meta
            return
        }
        guard let url = book(), library.importPDF(from: url, into: nil),
              let meta = library.library.notebooks.last(where: { $0.title.hasPrefix("匯出測試") }) else { return }
        var data = Store.loadNotebook(meta.id)
        // 第 1 頁：深色方格紙，白色的字、筆跡、數學式
        var first = NotePage()
        first.texts = [box("第一章的重點：能量守恆", 60, 60), box("$$\\hat H\\psi=E\\psi$$", 60, 130), box("黃色的字", 60, 230, [1, 0.9, 0.2, 1])]
        var row = PageRow()
        row.pages = [first]
        row.mainIndex = 0
        data.rows.insert(row, at: 0)
        // 第 2 頁（課本 p.1）：左 1、右 1、右 2；紙膠帶
        var right = NotePage(), right2 = NotePage(), left = NotePage()
        right.texts = [box("旁頁右一", 60, 80)]
        right2.texts = [box("旁頁右二", 60, 80)]
        left.texts = [box("旁頁左一", 60, 80)]
        let main = data.rows[1].pages[0]
        data.rows[1].pages = [left, main, right, right2]
        data.rows[1].mainIndex = 1
        data.rows[1].pages[1].tapes = [TapeBox(x: 60, y: 300, width: 300, height: 60)]
        data.outline = [OutlineItem(title: "第一章", pageID: first.id), OutlineItem(title: "第二章", pageID: main.id), OutlineItem(title: "第三章", pageID: data.rows[4].pages[0].id)]
        var child = OutlineItem(title: "2.1 位能井", pageID: data.rows[2].pages[0].id)
        child.parentID = data.outline?[1].id
        data.outline?.insert(child, at: 2)
        data.pdfOutlineImported = true
        Store.register(data, id: meta.id)                     // 先登記是哪一本的頁，筆跡才會放對地方
        Store.saveNotebook(data, id: meta.id)
        Store.saveDrawing(PKDrawing(strokes: [wave(CGPoint(x: 80, y: 400), .white), wave(CGPoint(x: 80, y: 520), UIColor(red: 0.45, green: 0.72, blue: 1, alpha: 1))]), pageID: first.id)
        Store.saveDrawing(PKDrawing(strokes: [wave(CGPoint(x: 90, y: 600), .systemRed)]), pageID: main.id)
        library.openNotebook = library.notebook(meta.id) ?? meta
    }

    private static func box(_ text: String, _ x: CGFloat, _ y: CGFloat, _ color: [Double] = [1, 1, 1, 1]) -> TextBox {
        var b = TextBox()
        b.text = text
        b.fontSize = 26
        b.x = x
        b.y = y
        b.width = 420
        b.rgba = color
        return b
    }

    private static func wave(_ o: CGPoint, _ color: UIColor) -> PKStroke {
        let pts = (0 ..< 60).map { CGPoint(x: o.x + CGFloat($0) * 4, y: o.y + 30 * sin(CGFloat($0) / 5)) }
        return ShapeSnapper.makeStroke(points: pts, ink: PKInk(.pen, color: color), template: nil, width: 4)
    }

    /// 6 頁的課本，每頁有真的字
    private static func book() -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("匯出測試.pdf")
        let r = CGRect(x: 0, y: 0, width: 595, height: 842)
        let data = UIGraphicsPDFRenderer(bounds: r).pdfData { ctx in
            for i in 1 ... 6 {
                ctx.beginPage()
                UIColor.white.setFill()
                UIRectFill(r)
                ("Quantum Mechanics page \(i)" as NSString).draw(at: CGPoint(x: 60, y: 60), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 24)])
                for l in 0 ..< 14 {
                    ("The expectation value of the energy is constant in time. (\(i).\(l))" as NSString)
                        .draw(at: CGPoint(x: 60, y: 130 + CGFloat(l) * 34), withAttributes: [.font: UIFont.systemFont(ofSize: 13)])
                }
            }
        }
        return (try? data.write(to: url)) == nil ? nil : url
    }

    static func opened(_ view: NotebookView) {
        Task { @MainActor [weak view] in
            try? await Task.sleep(for: .seconds(2))
            guard let view else { return }
            switch SelfTest.scene {
            case "exportrun":
                SelfTest.show("匯出（v12.17.79）\n" + (await run(view.model)).joined(separator: "\n"))
            case "exportpanel":
                view.model.exportRequest = ExportRequest(view.model)
                try? await Task.sleep(for: .seconds(9))
                print("[場景結果]")
            case "exportpick":
                var s = ExportStyle()
                s.white = true
                s.per = 2
                ExportStyle.saved = s
                let pages = view.model.notebook.rows
                view.model.exportRequest = ExportRequest(view.model, pages: Set([pages[0].pages[0].id, pages[1].pages[1].id, pages[1].pages[2].id, pages[2].pages[0].id, pages[3].pages[0].id]))
                try? await Task.sleep(for: .seconds(9))
                print("[場景結果]")
            case "exportboard":
                print("白板匯出（v12.17.79）\n" + (await runBoard(view.model)).joined(separator: "\n"))
                view.model.exportRequest = ExportRequest(view.model, parts: ["view", "all"])
                try? await Task.sleep(for: .seconds(9))
                print("[場景結果]")
            default:
                await tuck()
            }
        }
    }

    // MARK: 真的匯出

    /// 畫成像素：平均亮度、某一點的顏色
    private struct Pixels {
        let w: Int, h: Int
        var data: [UInt8]

        init(_ page: PDFPage, width: Int = 595) {
            let b = page.bounds(for: .mediaBox)
            w = width
            h = Int(CGFloat(width) * b.height / b.width)
            data = [UInt8](repeating: 0, count: w * h * 4)
            let image = page.thumbnail(of: CGSize(width: w, height: h), for: .mediaBox)
            let (ww, hh) = (w, h)
            data.withUnsafeMutableBytes { p in
                guard let c = CGContext(data: p.baseAddress, width: ww, height: hh, bitsPerComponent: 8, bytesPerRow: ww * 4,
                                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                      let cg = image.cgImage else { return }
                c.draw(cg, in: CGRect(x: 0, y: 0, width: ww, height: hh))
            }
        }

        func at(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let i = (min(max(y, 0), h - 1) * w + min(max(x, 0), w - 1)) * 4
            return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
        }

        /// 這一塊裡比 limit 暗的有幾點
        func dark(_ r: CGRect, below limit: Int = 90) -> Int {
            var n = 0
            for y in Int(r.minY) ..< Int(r.maxY) { for x in Int(r.minX) ..< Int(r.maxX) { let c = at(x, y); if c.0 + c.1 + c.2 < limit * 3 { n += 1 } } }
            return n
        }
    }

    private static func run(_ model: NotebookModel) async -> [String] {
        var out: [String] = []
        let source = ExportSource(model)
        out.append("共 \(source.rows.count) 頁、\(source.all.count) 張：\(ok(source.rows.count == 7 && source.all.count == 10))；大綱 \(source.headings.count) 項：\(ok(source.headings.count == 4))")
        var style = ExportStyle()
        func make(_ keys: [PageKey], _ s: ExportStyle, name: String = "測試") async -> (doc: PDFDocument, kb: Int)? {
            guard let url = try? await Exporter.run(keys.compactMap { source.item($0) }, style: s, name: name, headings: source.outline(keys), progress: { _ in }).first,
                  let doc = PDFDocument(url: url) else { return nil }
            return (doc, ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0 ?? 0) / 1024)
        }
        // 整本
        let all = ExportSource.list(source.candidates(0, .all), order: 0)
        guard let whole = await make(all, style) else { return out + ["整本做不出來：不對"] }
        let text = whole.doc.page(at: 1)?.string ?? ""
        out.append("整本 \(whole.doc.pageCount) 頁（\(whole.kb) KB）：\(ok(whole.doc.pageCount == 10))；課本的字能選：\(ok(text.contains("expectation value")))；標頁碼：\(ok(text.contains("第 2 頁（課本 p.1）")))")
        let root = whole.doc.outlineRoot
        let two = root?.child(at: 1)
        out.append("目錄 \(root?.numberOfChildren ?? 0) 項、第二章底下 \(two?.numberOfChildren ?? 0) 項：\(ok(root?.numberOfChildren == 3 && two?.numberOfChildren == 1))；點「2.1」到第 \((two?.child(at: 0)?.destination?.page).map { whole.doc.index(for: $0) + 1 } ?? 0) 頁：\(ok((two?.child(at: 0)?.destination?.page).map { whole.doc.index(for: $0) } == 5))")
        // 選頁數、順序
        let read = PageRange.parse("2-3, 6-", pages: source.sides)
        let picked = ExportSource.list(source.candidates(0, .all), order: 0).filter { read.keys.contains($0) }
        if let some = await make(picked, style) {
            let words = (0 ..< some.doc.pageCount).map { some.doc.page(at: $0)?.string ?? "" }
            let want = ["課本 p.1", "右 1", "右 2", "左 1", "課本 p.2", "課本 p.5", "課本 p.6"]
            out.append("選「2-3, 6-」：\(some.doc.pageCount) 頁，順序：\(ok(words.count == want.count && zip(words, want).allSatisfy { $0.contains($1) }))；目錄只剩有輸出的 \(some.doc.outlineRoot?.numberOfChildren ?? 0) 項：\(ok(some.doc.outlineRoot?.numberOfChildren == 1))")
        } else { out.append("選頁數：不對") }
        out.append("只要旁頁 \(ExportSource.list(source.candidates(2, .all), order: 0).count) 張：\(ok(ExportSource.list(source.candidates(2, .all), order: 0).count == 3))；有寫東西的 \(ExportSource.list(source.candidates(0, .written), order: 0).count) 張：\(ok(ExportSource.list(source.candidates(0, .written), order: 0).count == 5))")
        // 深色、白底
        let first = [PageKey(row: 0, side: 0)]
        let inkArea = CGRect(x: 70, y: 360, width: 260, height: 80), textArea = CGRect(x: 60, y: 60, width: 300, height: 34), mathArea = CGRect(x: 60, y: 130, width: 300, height: 70)
        if let dark = await make(first, style)?.doc.page(at: 0) {
            let p = Pixels(dark)
            out.append("原本的樣子：紙的亮度 \(p.at(300, 700).0)（深灰）：\(ok(p.at(303, 707).0 < 90))")
        }
        style.white = true
        style.grid = false
        var strip: [UIImage] = []
        if let white = await make(first, style)?.doc.page(at: 0) {
            let p = Pixels(white)
            strip.append(white.thumbnail(of: CGSize(width: 595, height: 842), for: .mediaBox))
            out.append("白底：紙 \(p.at(300, 700).0)、筆跡變黑 \(p.dark(inkArea)) 點、字變黑 \(p.dark(textArea)) 點、數學式變黑 \(p.dark(mathArea)) 點：\(ok(p.at(300, 700).0 > 250 && p.dark(inkArea) > 200 && p.dark(textArea) > 200 && p.dark(mathArea) > 200))")
        }
        // 紙膠帶
        style = ExportStyle()
        style.tapes = true
        let second = [PageKey(row: 1, side: 0)]
        if let open = await make(second, ExportStyle())?.doc.page(at: 0), let shut = await make(second, style)?.doc.page(at: 0) {
            let a = Pixels(open), b = Pixels(shut)
            strip.append(shut.thumbnail(of: CGSize(width: 595, height: 842), for: .mediaBox))
            let area = CGRect(x: 62, y: 304, width: 290, height: 50)
            out.append("紙膠帶：不遮看得到字 \(a.dark(area)) 點、遮住剩 \(b.dark(area)) 點：\(ok(a.dark(area) > 50 && b.dark(area) == 0))")
        }
        // 一張兩頁
        style = ExportStyle()
        style.per = 2
        if let pair = await make(all, style), let one = pair.doc.page(at: 0) {
            let b = one.bounds(for: .mediaBox)
            strip.append(one.thumbnail(of: CGSize(width: 842, height: 595), for: .mediaBox))
            let to = pair.doc.outlineRoot?.child(at: 1)?.destination?.page.map { pair.doc.index(for: $0) } ?? -1
            out.append("一張兩頁：\(pair.doc.pageCount) 張、紙 \(Int(b.width))×\(Int(b.height))：\(ok(pair.doc.pageCount == 5 && b.width > b.height))；目錄指到第 \(to + 1) 張：\(ok(to == 0))")
        }
        // 圖片
        style = ExportStyle()
        style.image = true
        if let urls = try? await Exporter.run([PageKey(row: 0, side: 0), PageKey(row: 1, side: 1)].compactMap { source.item($0) }, style: style, name: "測試/圖", progress: { _ in }) {
            let image = urls.last.flatMap { UIImage(contentsOfFile: $0.path) }
            out.append("圖片：\(urls.map(\.lastPathComponent).joined(separator: "、"))，\(Int(image?.size.width ?? 0))×\(Int(image?.size.height ?? 0))：\(ok(urls.count == 2 && (image?.size.width ?? 0) > 1700))")
        } else { out.append("圖片：不對") }
        // 200 頁：多久、主執行緒最久停多久、檔案多大
        let many = (0 ..< 200).compactMap { source.item(PageKey(row: 1 + $0 % 6, side: 0)) }
        var worst = 0.0, watching = true
        let watch = Task { @MainActor in
            var last = CACurrentMediaTime()
            while watching {
                try? await Task.sleep(for: .milliseconds(4))
                let now = CACurrentMediaTime()
                worst = max(worst, now - last)
                last = now
            }
        }
        let t0 = CACurrentMediaTime()
        let big = try? await Exporter.run(many, style: ExportStyle(), name: "很多頁", progress: { _ in }).first
        let took = CACurrentMediaTime() - t0
        watching = false
        await watch.value
        let kb = big.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? Int }.map { $0 / 1024 } ?? 0
        out.append("200 頁：\(String(format: "%.1f", took)) 秒、\(kb) KB、主執行緒最久停 \(Int(worst * 1000)) ms：\(ok(kb > 0))")
        // 中途停止
        let before = (try? FileManager.default.contentsOfDirectory(atPath: StorageReport.exportURL.path).count) ?? 0
        var stopped = false
        let job = Task { @MainActor in
            do { _ = try await Exporter.run(many, style: ExportStyle(), name: "停止", progress: { _ in }) } catch is CancellationError { stopped = true } catch { }
        }
        try? await Task.sleep(for: .milliseconds(300))
        job.cancel()
        await job.value
        let after = (try? FileManager.default.contentsOfDirectory(atPath: StorageReport.exportURL.path).count) ?? 0
        out.append("做到一半按停止：\(ok(stopped))、沒有留下檔案：\(ok(before == after))")
        showStrip(strip)
        return out
    }

    private static func runBoard(_ model: NotebookModel) async -> [String] {
        var out: [String] = []
        let parts = await BoardPart.all(model)
        out.append("可以選的：\(parts.map(\.name).joined(separator: "、"))：\(ok(parts.count == 4))")
        for (name, white) in [("深色", false), ("白底", true)] {
            var s = ExportStyle()
            s.white = white
            let items = parts.compactMap { $0.item(model, s) }
            guard let url = try? await Exporter.run(items, style: s, name: "白板", progress: { _ in }).first, let doc = PDFDocument(url: url) else {
                out.append("\(name)：做不出來：不對")
                continue
            }
            let kb = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0 ?? 0) / 1024
            let sizes = (0 ..< doc.pageCount).compactMap { doc.page(at: $0)?.bounds(for: .mediaBox).size }
            let last = doc.page(at: 2).map { Pixels($0) }
            let corner = last?.at(3, 3).0 ?? -1
            out.append("\(name)：\(doc.pageCount) 頁、\(kb) KB、大小 \(sizes.map { "\(Int($0.width))×\(Int($0.height))" }.joined(separator: " "))、第一個區塊角落亮度 \(corner)：\(ok(doc.pageCount == 4 && (white ? corner > 240 : corner < 90)))；標題的字：\(ok(doc.page(at: 2)?.string?.contains("第二章 靜電學") == true))")
        }
        return out
    }

    private static func showStrip(_ images: [UIImage]) {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.keyWindow else { return }
        var x: CGFloat = 30
        for image in images {
            let h: CGFloat = 330
            let v = UIImageView(image: image)
            v.frame = CGRect(x: x, y: window.bounds.height - h - 40, width: h * image.size.width / max(image.size.height, 1), height: h)
            if v.frame.width > 300 { v.frame.size = CGSize(width: 300, height: 300 * image.size.height / max(image.size.width, 1)) }
            v.layer.borderWidth = 1
            v.layer.borderColor = UIColor.gray.cgColor
            window.addSubview(v)
            x += v.frame.width + 12
        }
    }

    // MARK: 筆盒收起來的動畫：放慢 20 倍，拍幾格排成一排

    private static func tuck() async {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.keyWindow else { return }
        let box = PenBoxModel.shared
        PenBoxView.slow = 20
        var rows: [[UIImage]] = []
        for dock in [PenDock.trailing, .bottom] {
            PenBoxView.slow = 1                             // 換位置這一下用平常的速度，等上一顆圓鈕真的不見了再開始拍
            box.minimized = false
            box.dock = dock
            try? await Task.sleep(for: .seconds(2))
            PenBoxView.slow = 20
            var shots: [UIImage] = []
            withAnimation(PenBoxView.motion) { box.tuck() }
            for _ in 0 ..< 6 {
                try? await Task.sleep(for: .milliseconds(900))
                let size = CGSize(width: 125, height: 125 * window.bounds.height / window.bounds.width)
                shots.append(UIGraphicsImageRenderer(size: size).image { _ in window.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: false) })
            }
            rows.append(shots)
        }
        PenBoxView.slow = 1
        SelfTest.show("筆盒收起來（放慢 20 倍，每 0.9 秒拍一格）：上排停在右邊、下排停在下面")
        for (r, shots) in rows.enumerated() {
            for (i, image) in shots.enumerated() {
                let v = UIImageView(image: image)
                v.frame = CGRect(x: 24 + CGFloat(i) * 131, y: 260 + CGFloat(r) * (image.size.height + 20), width: image.size.width, height: image.size.height)
                v.layer.borderWidth = 1
                v.layer.borderColor = UIColor.systemOrange.cgColor
                window.addSubview(v)
            }
        }
    }
}
