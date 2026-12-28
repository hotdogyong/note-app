import UIKit

// HTMLStrip.swift（v12.17.81，使用者：看不出來是 HTML；點一下要能移動，按右下角才放大）
// ・HTML 卡片下面多一條名片（像影片卡片）：「HTML」、名稱、右邊的打開鈕；顏色可以選，整張卡片的框也是那個顏色。
// ・名片直接畫在卡片的圖裡（匯出、縮圖、封面都看得到）。ImageBox.strip＝第幾個顏色；nil＝還沒有名片（以前貼的，打開時補上）。
// ・名稱：ImageBox.caption（自己改的），沒有就用網頁裡的標題。

extension HTMLCard {
    struct Tint {
        let name: String
        let color: UIColor
        /// 字用白的還是黑的
        var ink: UIColor {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.getRed(&r, green: &g, blue: &b, alpha: &a)
            return 0.299 * r + 0.587 * g + 0.114 * b > 0.62 ? UIColor(white: 0.08, alpha: 1) : .white
        }
    }

    static var tints: [Tint] {
        func c(_ hex: Int) -> UIColor {
            UIColor(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
        return [Tint(name: "靛藍", color: c(0x5A5FD6)), Tint(name: "天藍", color: c(0x73B8FF)), Tint(name: "綠", color: c(0x2F9C6E)),
                Tint(name: "黃", color: c(0xF0C24F)), Tint(name: "橘", color: c(0xDB7A3A)), Tint(name: "紅", color: c(0xCF4C5C)),
                Tint(name: "紫", color: c(0x9A5BC0)), Tint(name: "灰", color: c(0x5E646E))]
    }

    static func tint(_ i: Int) -> Tint {
        let all = tints
        return all[min(max(i, 0), all.count - 1)]
    }

    /// 新貼的卡片用哪個顏色
    static var defaultStrip: Int {
        get { UserDefaults.standard.integer(forKey: "htmlStripTint") }
        set { UserDefaults.standard.set(newValue, forKey: "htmlStripTint") }
    }

    /// 名片的高度是卡片寬度的幾倍
    static let stripRatio: CGFloat = 0.07

    /// 卡片上寫的名稱
    static func name(_ box: ImageBox) -> String {
        if let c = box.caption, !c.isEmpty { return c }
        return parse(box.url).flatMap { source($0.id) }.map { title($0) } ?? "HTML 卡片"
    }

    private static func stripPixels(_ width: Int) -> Int { Int((CGFloat(width) * stripRatio).rounded()) }

    /// 拿掉名片，剩原本的內容
    static func bare(_ image: UIImage) -> UIImage {
        guard let cg = image.cgImage else { return image }
        let h = cg.height - stripPixels(cg.width)
        guard h > 4, let cut = cg.cropping(to: CGRect(x: 0, y: 0, width: cg.width, height: h)) else { return image }
        return UIImage(cgImage: cut, scale: image.scale, orientation: .up)
    }

    /// 內容下面接一條名片。content 不可以已經有名片（先用 bare 拿掉）
    static func dress(_ content: UIImage, title: String, strip: Int) -> UIImage {
        let tint = Self.tint(strip), ink = tint.ink
        let scale = max(content.scale, 1)
        let pw = max(Int((content.size.width * scale).rounded()), 1), ph = max(Int((content.size.height * scale).rounded()), 1)
        let w = CGFloat(pw) / scale, contentH = CGFloat(ph) / scale, h = CGFloat(stripPixels(pw)) / scale
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        format.preferredRange = .standard
        let all = CGRect(x: 0, y: 0, width: w, height: contentH + h)
        let radius = w * 0.017
        return UIGraphicsImageRenderer(size: all.size, format: format).image { _ in
            UIBezierPath(roundedRect: all, cornerRadius: radius).addClip()
            tint.color.setFill()
            UIRectFill(all)
            content.draw(in: CGRect(x: 0, y: 0, width: w, height: contentH))
            // 框跟名片同一個顏色
            let line = w * 0.005
            let edge = UIBezierPath(roundedRect: all.insetBy(dx: line / 2, dy: line / 2), cornerRadius: max(radius - line / 2, 0))
            edge.lineWidth = line
            tint.color.setStroke()
            edge.stroke()
            // 左邊：</> HTML
            let midY = contentH + h / 2, pad = h * 0.36
            func icon(_ name: String, _ size: CGFloat) -> UIImage? {
                UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .bold))?
                    .withTintColor(ink, renderingMode: .alwaysOriginal)
            }
            let tag = NSAttributedString(string: "HTML", attributes: [.font: UIFont.systemFont(ofSize: h * 0.34, weight: .heavy), .foregroundColor: ink])
            let tagSize = tag.size()
            let mark = icon("chevron.left.forwardslash.chevron.right", h * 0.3)
            let markW = mark?.size.width ?? 0
            let chip = CGRect(x: pad, y: midY - h * 0.31, width: markW + tagSize.width + h * 0.58, height: h * 0.62)
            ink.withAlphaComponent(0.18).setFill()
            UIBezierPath(roundedRect: chip, cornerRadius: h * 0.16).fill()
            if let m = mark { m.draw(at: CGPoint(x: chip.minX + h * 0.2, y: midY - m.size.height / 2)) }
            tag.draw(at: CGPoint(x: chip.minX + h * 0.36 + markW, y: midY - tagSize.height / 2))
            // 右邊：打開
            let open = CGRect(x: w - pad - h * 1.15, y: midY - h * 0.36, width: h * 1.15, height: h * 0.72)
            ink.withAlphaComponent(0.24).setFill()
            UIBezierPath(roundedRect: open, cornerRadius: h * 0.18).fill()
            if let m = icon("arrow.up.left.and.arrow.down.right", h * 0.36) {
                m.draw(at: CGPoint(x: open.midX - m.size.width / 2, y: midY - m.size.height / 2))
            }
            // 名稱
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail
            let font = UIFont.systemFont(ofSize: h * 0.42, weight: .semibold)
            let x = chip.maxX + h * 0.3
            (title as NSString).draw(with: CGRect(x: x, y: midY - font.lineHeight / 2, width: max(open.minX - h * 0.3 - x, 0), height: font.lineHeight + 1),
                                     options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                     attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: para], context: nil)
        }
    }

    /// 名片右邊「打開」摸得到的範圍（以卡片中心為原點、沒旋轉的方向，頁面座標）；卡片在畫面上太小就沒有（只能選取，工具列也有打開）
    /// scale：頁面座標 1 點在畫面上是幾點
    static func openArea(_ box: ImageBox, scale: CGFloat) -> CGRect? {
        guard box.strip != nil, !box.isMini, parse(box.url) != nil else { return nil }
        let s = max(scale, 0.0001)
        guard box.width * s > 110, box.height * s > 60 else { return nil }
        let h = box.width * stripRatio
        let w = min(max(h * 1.9, 50 / s), box.width * 0.4), tall = min(max(h, 44 / s), box.height * 0.5)
        return CGRect(x: box.width / 2 - w, y: box.height / 2 - tall, width: w, height: tall)
    }

    /// 頁面上的一點是不是在「打開」上
    static func opens(_ box: ImageBox, at p: CGPoint, scale: CGFloat) -> Bool {
        guard let area = openArea(box, scale: scale) else { return false }
        let dx = p.x - box.x - box.width / 2, dy = p.y - box.y - box.height / 2
        let c = cos(-box.rotation), s = sin(-box.rotation)
        return area.contains(CGPoint(x: dx * c - dy * s, y: dx * s + dy * c))
    }

    /// 以前貼的卡片補上名片之後的框：下面有空位就往下長；會壓到別的東西就整張等比例縮一點，佔的地方不變
    @MainActor
    static func framed(_ old: ImageBox, page: NotePage, frames: [BoardFrame]) -> ImageBox {
        var box = old
        let extra = old.width * stripRatio
        let band = CGRect(x: old.x, y: old.y + old.height, width: old.width, height: extra)
        let texts = (page.texts ?? []).map { PageRenderer.textFrameRect($0, page: page) }
        let images = (page.images ?? []).filter { $0.id != old.id }.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
        let whole = CGRect(x: old.x, y: old.y, width: old.width, height: old.height)
        let leaves = frames.contains { f in
            let r = CGRect(x: f.x, y: f.y, width: f.width, height: f.height)
            return r.intersects(band) && !(r.contains(whole) && r.contains(band))
        }
        if old.rotation == 0, old.groupID == nil, band.maxY <= page.spec.height, !leaves, !(texts + images).contains(where: { $0.intersects(band) }) {
            box.height += extra
        } else {
            box.width = old.height / (old.height / max(old.width, 1) + stripRatio)
            box.x += (old.width - box.width) / 2
        }
        return box
    }
}

extension NotebookView {
    /// 打開之後：以前貼的 HTML 卡片補上名片（一張一張在背景畫）。不算修改，也不能上一步
    func dressOldHTMLCards() {
        guard !readOnly else { return }
        let old = model.notebook.rows.flatMap(\.pages).flatMap { page in
            (page.images ?? []).filter { $0.strip == nil && !$0.isMini && HTMLCard.parse($0.url) != nil }.map { (page.id, $0) }
        }
        guard !old.isEmpty else { return }
        Task { @MainActor [weak self] in
            for (pageID, box) in old {
                guard let image = Store.loadImage(box.file, pageID: pageID) else { continue }
                let title = HTMLCard.name(box), strip = HTMLCard.defaultStrip
                let made = await Task.detached(priority: .utility) { HTMLCard.dress(image, title: title, strip: strip) }.value
                guard let self = self, await self.stillOpen() else { return }
                // 畫的時候被改過、選取中的先不動，下次打開再補
                guard let loc = self.model.location(of: pageID), !self.isSelectingImage else { continue }
                let page = self.model.notebook.rows[loc.row].pages[loc.page]
                guard let i = (page.images ?? []).firstIndex(where: { $0.id == box.id }), page.images?[i] == box,
                      let file = Store.saveImage(made, pageID: pageID) else { continue }
                var new = HTMLCard.framed(box, page: page, frames: self.isBoard ? self.model.notebook.frames ?? [] : [])
                new.file = file
                new.strip = strip
                self.model.notebook.rows[loc.row].pages[loc.page].images?[i] = new      // 不走 setImages：不要算成今天改過這一頁
                self.model.save()
                HTMLSweep.droppedFiles(HTMLSweep.files([box]), notebook: self.model.meta.id)      // 換下來的圖檔（v12.17.82）
                self.pageViews[pageID]?.syncImages(self.model.images(of: pageID))
            }
        }
    }
}
