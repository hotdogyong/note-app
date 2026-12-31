import PDFKit
import PencilKit
import SwiftUI
import UIKit

// 匯出（v12.17.79 重做，使用者：匯出要可以選頁數，常用的放外面、其他的跳出彈窗調整）：
// 一頁一頁做，頁和頁之間讓畫面有空回應；看得到進度、可以取消。
// 以前：主執行緒一口氣做完（幾百頁的課本整個 App 停住）；課本頁先轉成圖，字不能選、檔案大。
// 現在：課本頁直接用原本 PDF 的內容（字可以選、可以搜尋、放大不糊）；筆跡在背景畫，只放有寫的那一塊。
// 規則（頁數怎麼讀、順序、目錄、換白底的顏色）在 ExportPlan.swift；畫面在 ExportSheet.swift

/// 匯出的樣子（記住上一次的，全部筆記本共用）
struct ExportStyle: Codable, Hashable {
    var image = false          // 存成圖片（不是 PDF）
    var white = false          // 深色紙、米黃紙換成白紙，白色的筆跡和字換成黑的
    var grid = true            // 格線
    var tapes = false          // 紙膠帶蓋住的地方照樣遮住（印出來自己考自己）
    var label = true           // 左上角標第幾頁、課本第幾頁
    var frames = true          // 白板：畫出區塊的框和名字
    var sides = 0              // 0 主頁和旁頁、1 只要主頁、2 只要旁頁
    var order = 0              // 旁頁：0 先右後左、1 先左後右、2 照畫面由左到右
    var per = 1                // 一張紙放幾頁
    var outline = true         // 附上大綱當 PDF 的目錄

    private static let key = "exportStyle"

    static var saved: ExportStyle {
        get {
            if let data = UserDefaults.standard.data(forKey: key), let s = try? JSONDecoder().decode(ExportStyle.self, from: data) { return s }
            var s = ExportStyle()
            switch UserDefaults.standard.string(forKey: "sideExportOrder") {        // 以前「匯出順序」選過的
            case SideOrder.leftFirst.rawValue: s.order = 1
            case SideOrder.visual.rawValue: s.order = 2
            default: break
            }
            return s
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data, forKey: key) }
        }
    }

    /// 外面的按鈕照上次的設定匯出：跟一般不一樣的地方寫出來
    var note: String {
        var out: [String] = []
        if white { out.append("白底") }
        if !grid { out.append("沒有格線") }
        if tapes { out.append("遮住紙膠帶") }
        if per > 1 { out.append("一張 \(per) 頁") }
        return out.joined(separator: "、")
    }
}

/// 要匯出的一頁（或白板上的一塊）
struct ExportItem: Identifiable, @unchecked Sendable {          // 都是值，縮圖在背景準備時要帶過去
    var id: String
    var page: NotePage
    var label = ""                     // 左上角的字
    var name = ""                      // 存成圖片時檔名後面加的
    var region: CGRect?                // 只要這一塊（白板）；nil：整頁
    var frames: [BoardFrame] = []

    var size: CGSize { region?.size ?? CGSize(width: page.spec.width, height: page.spec.height) }
}

enum ExportFailure: Error { case cannotWrite, incomplete }

@MainActor
enum Exporter {
    /// 背景先準備好的東西
    struct Parts: Sendable {
        var ink: [(rect: CGRect, image: UIImage)] = []       // 頁面座標
        var book: UIImage?                                  // 課本那一頁（縮圖、存成圖片、不能直接放的掃描檔）；沒有就直接畫 PDF
        var pictures: [String: UIImage]?                    // 縮圖用的小張圖片
    }

    // MARK: 頁面換裝

    /// 照選的樣子換紙、換字的顏色，只留這一塊看得到的東西
    static func dressed(_ item: ExportItem, _ style: ExportStyle) -> NotePage {
        var p = item.page
        if p.pdf == nil, p.cover == nil {
            var paper = p.paperStyle
            if style.white, paper.color != 0 { paper.color = 1 }
            if style.white, paper.isDark {
                paper.color = 1
                p.texts = p.texts?.map { onWhite($0) }
                p.links = p.links?.map { link in
                    var l = link
                    l.rgb = (link.rgb ?? BoxLinkPath.savedStandard(dark: true)).map { shade($0) }
                    return l
                }
            }
            if !style.grid { paper.pattern = 0 }
            p.paper = paper
        }
        if let area = item.region {
            // 白板：這一塊外面的不畫（不然整張白板的圖片、數學式都會包進檔案裡）；有連線的留著，線才畫得對
            let linked = Set((p.links ?? []).flatMap { [$0.from, $0.to] })
            p.images = p.images?.filter { linked.contains($0.id) || SelectionEditorView.imageBounds(of: $0).intersects(area) }
            p.texts = p.texts?.filter { linked.contains($0.id) || PageRenderer.textFrameRect($0, page: item.page).insetBy(dx: -20, dy: -20).intersects(area) }
        }
        return p
    }

    private static func onWhite(_ t: TextBox) -> TextBox {
        var b = t
        let solid = t.sticky == true || (t.fill != nil && (t.fillMode ?? 0) == 0)      // 自己有底色：字的顏色是配那個底的，不動
        if !solid { b.rgba = shade(t.rgba) }
        if let fill = t.fill, (t.fillMode ?? 0) != 0 { b.fill = shade(fill) }          // 外框的線
        return b
    }

    private static func shade(_ c: [Double]) -> [Double] {
        guard c.count >= 3, let n = PaperInk.onWhite(c[0], c[1], c[2]) else { return c }
        return [n.r, n.g, n.b] + c.dropFirst(3)
    }

    // MARK: 背景準備

    /// 筆跡（照換好的顏色）、課本頁。px：頁面上一點要幾個像素
    static func prepare(_ item: ExportItem, page: NotePage, style: ExportStyle, px: CGFloat, preview: Bool) async -> Parts {
        let full = CGRect(x: 0, y: 0, width: page.spec.width, height: page.spec.height)
        let area = (item.region ?? full).intersection(full)
        let whiten = style.white && item.page.pdf == nil && item.page.cover == nil && item.page.paperStyle.isDark
        var parts = Parts()
        if let ref = page.pdf {
            let bookPx = preview ? px : min(px, 2100 / max(page.spec.width, 1))
            if preview || style.image || PDFStore.page(ref).map({ PDFWeight.mustFlatten($0) }) == true {
                let image = await PDFBackgroundRenderer.shared.image(url: Store.pdfURL(ref.file), ref: ref,
                                                                     aspect: page.spec.height / max(page.spec.width, 1),
                                                                     pixelWidth: page.spec.width * bookPx)
                parts.book = preview || style.image ? image : await flatten(image)
            }
        }
        if preview {
            let dir = Store.imagesDir(page.id)
            let boxes = (page.images ?? []).map { ($0.file, $0.shownSide) }
            parts.pictures = await Task.detached(priority: .userInitiated) {
                var out: [String: UIImage] = [:]
                for (file, side) in boxes where out[file] == nil {
                    if Task.isCancelled { break }
                    out[file] = ImageDisplay.decode(dir.appendingPathComponent(file), maxPixel: min(max(64, Int(side * px * 1.2)), 900))
                }
                return out
            }.value
        }
        let id = page.id
        parts.ink = await Task.detached(priority: .userInitiated) { ink(id, area: area, px: px, whiten: whiten) }.value
        return parts
    }

    /// 掃描檔有一種圖（JPEG 2000）不能原封不動搬過去，直接畫會變成每頁幾十 MB：先轉成一般的 JPEG
    private static func flatten(_ image: UIImage?) async -> UIImage? {
        guard let image else { return nil }
        return await Task.detached(priority: .userInitiated) {
            image.jpegData(compressionQuality: 0.82).flatMap { UIImage(data: $0) } ?? image
        }.value
    }

    /// 這一塊的筆跡畫成圖（只到有寫的地方；很大的白板切成好幾塊，不會糊、也不會一張吃掉幾百 MB）
    nonisolated static func ink(_ id: UUID, area: CGRect, px wanted: CGFloat, whiten: Bool) -> [(rect: CGRect, image: UIImage)] {
        autoreleasepool {
            var drawing = Store.loadDrawing(id)
            guard !drawing.strokes.isEmpty else { return [] }
            if whiten { drawing = onWhite(drawing) }
            let used = drawing.bounds.insetBy(dx: -4, dy: -4).intersection(area)
            guard !used.isNull, used.width > 0.5, used.height > 0.5 else { return [] }
            // 全部最多一億五千萬個像素；一張最多 3600 萬
            let px = min(wanted, sqrt(150_000_000 / (used.width * used.height)))
            let single = used.width * used.height * px * px <= 36_000_000 && max(used.width, used.height) * px <= 8000
            let snapped = CGRect(x: (used.minX * px).rounded(.down) / px, y: (used.minY * px).rounded(.down) / px,
                                 width: ((used.width * px).rounded(.up) + 1) / px, height: ((used.height * px).rounded(.up) + 1) / px)
            let tiles = single ? [snapped] : SheetLayout.tiles(snapped, px: px, side: 4096)
            let boxes = single ? [] : drawing.strokes.map(\.renderBounds)
            var out: [(rect: CGRect, image: UIImage)] = []
            for tile in tiles {
                if Task.isCancelled { return [] }
                if !single, !boxes.contains(where: { $0.intersects(tile) }) { continue }
                autoreleasepool { out.append((tile, picture(drawing, tile, px: px))) }
            }
            return out
        }
    }

    nonisolated static func picture(_ drawing: PKDrawing, _ area: CGRect, px: CGFloat) -> UIImage {
        let size = CGSize(width: max(1, (area.width * px).rounded()), height: max(1, (area.height * px).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        format.preferredRange = .standard
        var out = UIImage()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            out = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                drawing.image(from: area, scale: px).draw(in: CGRect(origin: .zero, size: size))
            }
        }
        return out
    }

    /// 白紙上看不見的筆跡換顏色（螢光筆不動）
    nonisolated static func onWhite(_ drawing: PKDrawing) -> PKDrawing {
        var strokes = drawing.strokes
        var known: [String: PKInk] = [:]                       // 同一種墨水只算一次
        for i in strokes.indices {
            let ink = strokes[i].ink
            guard !isHighlighterInk(ink.inkType, ink.color),
                  let cg = ink.color.cgColor.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
                  let c = cg.components, c.count >= 3 else { continue }
            let key = "\(ink.inkType.rawValue) \(c)"
            if let have = known[key] { strokes[i].ink = have; continue }
            guard let n = PaperInk.onWhite(c[0], c[1], c[2]) else { continue }
            let made = PKInk(ink.inkType, color: UIColor(red: n.r, green: n.g, blue: n.b, alpha: c.count > 3 ? c[3] : 1))
            known[key] = made
            strokes[i].ink = made
        }
        return PKDrawing(strokes: strokes)
    }

    // MARK: 畫

    /// 把一頁（或一塊）畫進 rect；要在 UIKit 的方向（左上角是原點）、已經是目前的繪圖區
    static func draw(_ item: ExportItem, page: NotePage, parts: Parts, style: ExportStyle, in cg: CGContext, rect: CGRect, skipTexts: Bool = false) {
        let area = item.region ?? CGRect(x: 0, y: 0, width: page.spec.width, height: page.spec.height)
        let k = rect.width / max(area.width, 1)
        let full = CGRect(x: rect.minX - area.minX * k, y: rect.minY - area.minY * k, width: page.spec.width * k, height: page.spec.height * k)
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.clip(to: rect)
        func place(_ r: CGRect) -> CGRect {
            CGRect(x: full.minX + r.minX * k, y: full.minY + r.minY * k, width: r.width * k, height: r.height * k)
        }
        if let ref = page.pdf {
            UIColor.white.setFill()
            cg.fill(full)
            if let book = parts.book { book.draw(in: full) } else { drawBook(ref, in: cg, rect: full) }
        } else {
            PaperRenderer.draw(page.paperStyle, cover: page.cover, in: full, pageWidth: page.spec.width)
        }
        if style.frames { for f in item.frames { drawFrame(f, rect: place(f.rect), k: k) } }
        let before = PageRenderer.coverAssets
        if let small = parts.pictures {
            var a = PageRenderer.CoverAssets()
            a.images = small
            PageRenderer.coverAssets = a
        }
        defer { PageRenderer.coverAssets = before }
        PageRenderer.drawImages(page, rect: full, above: false)
        for piece in parts.ink { piece.image.draw(in: place(piece.rect), blendMode: page.pdf != nil ? .multiply : .normal, alpha: 1) }
        PageRenderer.drawImages(page, rect: full, above: true)
        if !skipTexts { PageRenderer.drawTexts(page, rect: full) }
        if style.frames { for f in item.frames { drawFrameName(f, rect: place(f.rect), k: k) } }
        if style.tapes {
            UIColor(red: 0.66, green: 0.68, blue: 0.71, alpha: 1).setFill()
            for t in page.tapes ?? [] {
                UIBezierPath(roundedRect: place(CGRect(x: t.x, y: t.y, width: t.width, height: t.height)), cornerRadius: 4 * k).fill()
            }
        }
        if style.label, !item.label.isEmpty {
            (item.label as NSString).draw(at: CGPoint(x: rect.minX + 8 * k, y: rect.minY + 6 * k),
                                          withAttributes: [.font: UIFont.systemFont(ofSize: 9 * k), .foregroundColor: UIColor.gray])
        }
    }

    /// 課本那一頁照原本的內容畫（不是圖）；PDFKit 會自己處理轉過的頁
    private static func drawBook(_ ref: PDFRef, in cg: CGContext, rect: CGRect) {
        guard let page = PDFStore.page(ref) else { return }
        let b = page.bounds(for: .mediaBox)
        let turned = page.rotation % 180 != 0
        let size = CGSize(width: max(turned ? b.height : b.width, 1), height: max(turned ? b.width : b.height, 1))
        cg.saveGState()
        cg.translateBy(x: rect.minX, y: rect.maxY)
        cg.scaleBy(x: rect.width / size.width, y: -rect.height / size.height)
        page.draw(with: .mediaBox, to: cg)
        cg.restoreGState()
    }

    private static func drawFrame(_ f: BoardFrame, rect: CGRect, k: CGFloat) {
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 10 * k)
        let c = BoardFrame.uiColor(f.color)
        (f.isCollapsed ? c.withAlphaComponent(0.04) : f.fillUIColor).setFill()
        path.fill()
        c.withAlphaComponent(0.55).setStroke()
        path.lineWidth = max(1.5 * k, 0.4)
        path.stroke()
    }

    /// 區塊的名字：左上角外面的小標籤（跟畫面上一樣；區塊很大時字也大一點，不然整張縮小後看不到）
    static func tagSize(_ f: BoardFrame) -> CGFloat { min(max(15, f.width * 0.022), 60) }

    private static func drawFrameName(_ f: BoardFrame, rect: CGRect, k: CGFloat) {
        let size = tagSize(f) * k
        guard size >= 1.5 else { return }
        let text = NSAttributedString(string: f.name.isEmpty ? "區塊" : f.name,
                                      attributes: [.font: UIFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: UIColor.white])
        let t = text.size()
        let tag = CGRect(x: rect.minX, y: rect.minY - t.height - size * 0.75, width: t.width + size * 1.3, height: t.height + size * 0.5)
        BoardFrame.uiColor(f.color).withAlphaComponent(0.92).setFill()
        UIBezierPath(roundedRect: tag, cornerRadius: size * 0.5).fill()
        text.draw(at: CGPoint(x: tag.minX + size * 0.65, y: tag.minY + size * 0.25))
    }

    /// 只匯出一個區塊時的範圍：有畫框的話，框和上面的名字也要在裡面
    static func area(of f: BoardFrame, page: NotePage, style: ExportStyle) -> CGRect {
        var r = f.rect
        if style.frames {
            let top = tagSize(f) * 2.2
            r = CGRect(x: r.minX - 14, y: r.minY - 10 - top, width: r.width + 28, height: r.height + 24 + top)
        }
        return r.intersection(CGRect(x: 0, y: 0, width: page.spec.width, height: page.spec.height))
    }

    /// 白板上有東西的範圍（四周留一點）
    static func contentArea(_ page: NotePage, ink: CGRect, frames: [BoardFrame]) -> CGRect {
        var area = ink
        for box in page.images ?? [] { area = area.union(SelectionEditorView.imageBounds(of: box)) }
        for t in page.texts ?? [] where !t.text.isEmpty { area = area.union(PageRenderer.textFrameRect(t, page: page)) }
        for f in frames { area = area.union(f.rect.insetBy(dx: 0, dy: -tagSize(f) * 2)) }
        if area.isNull { area = CGRect(x: 0, y: 0, width: 595, height: 842) }
        return area.insetBy(dx: -40, dy: -40).intersection(CGRect(x: 0, y: 0, width: page.spec.width, height: page.spec.height))
    }

    nonisolated static func inkBounds(_ id: UUID) async -> CGRect {
        await Task.detached(priority: .userInitiated) {
            let d = Store.loadDrawing(id)
            return d.strokes.isEmpty ? CGRect.null : d.bounds
        }.value
    }

    // MARK: 縮圖（面板裡，照選的樣子畫）

    private static let gate = DecodeGate(limit: 2)

    static func preview(_ item: ExportItem, style: ExportStyle, width: CGFloat) async -> UIImage? {
        let look = { var s = style; s.image = false; return s }()
        let page = dressed(item, look)
        let k = width / max(item.size.width, 1)
        let skip = k * 16 < 1.2
        if !skip { await RemoteAPI.renderMath(page, timeout: 4) }
        if Task.isCancelled { return nil }
        let drawn: Parts? = await gate.run {
            if Task.isCancelled { return nil }
            return await prepare(item, page: page, style: look, px: k * 2, preview: true)
        }
        guard let parts = drawn, !Task.isCancelled else { return nil }
        let size = CGSize(width: width, height: width * item.size.height / max(item.size.width, 1))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            draw(item, page: page, parts: parts, style: look, in: ctx.cgContext, rect: CGRect(origin: .zero, size: size), skipTexts: skip)
        }
    }

    // MARK: 做成檔案

    /// 一頁一頁做；progress 回報做好幾頁。中途取消會丟 CancellationError，做到一半的檔案刪掉
    static func run(_ items: [ExportItem], style: ExportStyle, name: String, headings: [ExportHeading] = [],
                    progress: (Int) -> Void) async throws -> [URL] {
        let folder = StorageReport.exportURL.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let clean = ExportName.clean(name)
            return style.image ? try await pictures(items, style: style, name: clean, folder: folder, progress: progress)
                : [try await pdf(items, style: style, url: folder.appendingPathComponent(clean + ".pdf"), headings: headings, progress: progress)]
        } catch {
            try? FileManager.default.removeItem(at: folder)            // 剛剛自己建的暫存資料夾
            throw error
        }
    }

    private static func pdf(_ items: [ExportItem], style: ExportStyle, url: URL, headings: [ExportHeading],
                            progress: (Int) -> Void) async throws -> URL {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let info: [CFString: Any] = [kCGPDFContextTitle: url.deletingPathExtension().lastPathComponent, kCGPDFContextCreator: "Notee"]
        guard let cg = CGContext(url as CFURL, mediaBox: &box, info as CFDictionary) else { throw ExportFailure.cannotWrite }
        var closed = false
        defer { if !closed { cg.closePDF() } }
        let per = max(style.per, 1)
        var sheets = 0
        var at = 0
        while at < items.count {
            let group = Array(items[at ..< min(at + per, items.count)])
            // PDF 一頁最大 14400 點，太大的白板整頁等比例縮小
            let first = group[0].size
            let shrink = min(1, 14_400 / max(first.width, first.height, 1))
            let plan = SheetLayout.cells(per: per, page: CGSize(width: first.width * shrink, height: first.height * shrink))
            var media = CGRect(origin: .zero, size: plan.sheet)
            let data = NSData(bytes: &media, length: MemoryLayout<CGRect>.size)
            cg.beginPDFPage([kCGPDFContextMediaBox: data] as CFDictionary)
            cg.translateBy(x: 0, y: plan.sheet.height)
            cg.scaleBy(x: 1, y: -1)
            for (i, item) in group.enumerated() {
                do {
                    try Task.checkCancellation()
                    let cell = per == 1 ? plan.cells[0] : SheetLayout.fit(item.size, in: plan.cells[i])
                    let k = cell.width / max(item.size.width, 1)
                    let page = dressed(item, style)
                    await RemoteAPI.renderMath(page)
                    let parts = await prepare(item, page: page, style: style, px: max(1.6, 3 * min(k, 1)), preview: false)
                    try Task.checkCancellation()
                    autoreleasepool {
                        UIGraphicsPushContext(cg)
                        draw(item, page: page, parts: parts, style: style, in: cg, rect: cell)
                        if per > 1 {
                            UIColor(white: 0.75, alpha: 1).setStroke()
                            let line = UIBezierPath(rect: cell)
                            line.lineWidth = 0.5
                            line.stroke()
                        }
                        UIGraphicsPopContext()
                    }
                } catch {
                    cg.endPDFPage()
                    throw error
                }
                at += 1
                progress(at)
                await Task.yield()
            }
            cg.endPDFPage()
            sheets += 1
        }
        if style.outline, let outline = ExportOutline.dictionary(headings.map { h in
            ExportHeading(title: h.title, depth: h.depth, page: (h.page - 1) / per + 1)
        }) {
            CGPDFContextSetOutline(cg, outline as CFDictionary)
        }
        closed = true
        cg.closePDF()
        // 空間不夠時系統不會說，寫出來的是壞的：打開數一次頁數
        guard let made = CGPDFDocument(url as CFURL), made.numberOfPages == sheets else { throw ExportFailure.incomplete }
        return url
    }

    /// 一頁畫成一張圖（存成圖片；v12.17.85 起「拷貝這頁」也用）。most：最多幾個像素。style.image 要是 true，課本頁才畫得出來
    static func picture(_ item: ExportItem, style: ExportStyle, most: CGFloat = 36_000_000) async throws -> UIImage {
        try Task.checkCancellation()
        let page = dressed(item, style)
        await RemoteAPI.renderMath(page)
        let side = max(item.size.width, item.size.height, 1)
        let px = min(3, 8000 / side, sqrt(most / max(item.size.width * item.size.height, 1)))
        let parts = await prepare(item, page: page, style: style, px: px, preview: false)
        try Task.checkCancellation()
        let size = CGSize(width: (item.size.width * px).rounded(), height: (item.size.height * px).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return autoreleasepool {
            UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                draw(item, page: page, parts: parts, style: style, in: ctx.cgContext, rect: CGRect(origin: .zero, size: size))
            }
        }
    }

    private static func pictures(_ items: [ExportItem], style: ExportStyle, name: String, folder: URL,
                                 progress: (Int) -> Void) async throws -> [URL] {
        var out: [URL] = []
        var used = Set<String>()
        for (i, item) in items.enumerated() {
            let image = try await picture(item, style: style)
            var file = items.count == 1 ? name : ExportName.clean(name + "-" + (item.name.isEmpty ? "\(i + 1)" : item.name))
            if !used.insert(file).inserted { file += "（\(i + 1)）"; used.insert(file) }        // 同名的區塊
            let url = folder.appendingPathComponent(file + ".png")
            try await Task.detached(priority: .userInitiated) {
                guard let data = image.pngData() else { throw ExportFailure.cannotWrite }
                try data.write(to: url)
            }.value
            out.append(url)
            progress(i + 1)
        }
        return out
    }
}

/// 課本那一頁能不能原封不動搬過去：裡面有大張的 JPEG 2000 圖片就不行（系統會把它解開、不壓縮地存）
enum PDFWeight {
    @MainActor static func mustFlatten(_ page: PDFPage) -> Bool {
        guard var dict = page.pageRef?.dictionary else { return false }
        var res: CGPDFDictionaryRef?
        for _ in 0 ..< 16 {                                    // 資源可能寫在上一層
            if CGPDFDictionaryGetDictionary(dict, "Resources", &res) { break }
            var up: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(dict, "Parent", &up), let parent = up else { return false }
            dict = parent
        }
        var objects: CGPDFDictionaryRef?
        guard let res, CGPDFDictionaryGetDictionary(res, "XObject", &objects), let list = objects else { return false }
        var found = false
        CGPDFDictionaryApplyBlock(list, { _, object, _ in
            var s: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &s), let stream = s, let d = CGPDFStreamGetDictionary(stream) else { return true }
            var w: CGPDFInteger = 0, h: CGPDFInteger = 0
            CGPDFDictionaryGetInteger(d, "Width", &w)
            CGPDFDictionaryGetInteger(d, "Height", &h)
            guard w * h > 300_000 else { return true }
            var name: UnsafePointer<CChar>?
            var array: CGPDFArrayRef?
            if CGPDFDictionaryGetName(d, "Filter", &name), let n = name {
                found = found || String(cString: n) == "JPXDecode"
            } else if CGPDFDictionaryGetArray(d, "Filter", &array), let a = array {
                for i in 0 ..< CGPDFArrayGetCount(a) {
                    var one: UnsafePointer<CChar>?
                    if CGPDFArrayGetName(a, i, &one), let n = one, String(cString: n) == "JPXDecode" { found = true }
                }
            }
            return !found
        }, nil)
        return found
    }
}

// MARK: - 進度、分享

/// 正在做的那一份（同時只做一份）；面板和外面的按鈕都用這個
@MainActor
final class ExportCenter: ObservableObject {
    static let shared = ExportCenter()
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    @Published private(set) var owner: UUID?                  // 哪一本在做（進度條顯示在那一本的畫面上）
    private(set) var inPanel = false                          // 面板裡按的：進度顯示在面板上
    private var task: Task<Void, Never>?
    var busy: Bool { owner != nil }

    /// finished：檔案交給分享選單之後（true＝真的分享、存了；false＝關掉沒存）；做失敗、取消就不叫
    func start(_ items: [ExportItem], style: ExportStyle, name: String, headings: [ExportHeading] = [], model: NotebookModel,
               inPanel: Bool = false, made: (() -> Void)? = nil, finished: ((Bool) -> Void)? = nil) {
        guard !busy, !items.isEmpty else { return }
        owner = model.meta.id
        self.inPanel = inPanel
        done = 0
        total = items.count
        task = Task { [weak self] in
            do {
                let urls = try await Exporter.run(items, style: style, name: name, headings: headings) { self?.done = $0 }
                self?.end()
                made?()
                Self.share(urls) { ok in
                    if !inPanel { model.documentView?.refocus() }
                    finished?(ok)
                }
            } catch is CancellationError {
                self?.end()
            } catch {
                self?.end()
                let alert = UIAlertController(title: "匯出失敗", message: "檔案沒有寫完，最常見的原因是 iPad 的空間不夠。\n（\(error.localizedDescription)）", preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "好", style: .default))
                Presenter.present(alert)
            }
        }
    }

    func cancel() { task?.cancel() }

    private func end() {
        owner = nil
        task = nil
    }

    /// 系統的分享選單：存到「檔案」、列印、AirDrop、傳給別的 App
    static func share(_ urls: [URL], done: @escaping (Bool) -> Void) {
        let vc = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        vc.completionWithItemsHandler = { _, ok, _, _ in done(ok) }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first else { return }
        vc.popoverPresentationController?.sourceView = window
        vc.popoverPresentationController?.sourceRect = CGRect(x: window.bounds.midX, y: window.bounds.midY, width: 1, height: 1)
        vc.popoverPresentationController?.permittedArrowDirections = []
        Presenter.present(vc)
    }
}

/// 外面的按鈕匯出時，畫面下面的小進度條
struct ExportProgressPill: View {
    @ObservedObject private var center = ExportCenter.shared
    let notebook: UUID

    var body: some View {
        if center.owner == notebook, !center.inPanel {
            HStack(spacing: 14) {
                ProgressView(value: Double(center.done), total: Double(max(center.total, 1)))
                    .frame(width: 130)
                Text("正在匯出 \(center.done)／\(center.total)")
                    .font(.callout)
                    .monospacedDigit()
                Button("取消") { center.cancel() }
                    .font(.callout.weight(.semibold))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Capsule().fill(.regularMaterial))
            .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
            .padding(.bottom, 26)
        }
    }
}
