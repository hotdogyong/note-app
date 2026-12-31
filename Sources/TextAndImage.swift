import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import PencilKit
import ObjectiveC
import PDFKit
import UniformTypeIdentifiers
import WebKit

// TextAndImage.swift：圖片選取框、文字方塊、數學式（KaTeX）、文字工具列
// （筆記 App 的一部分；版本號與檔案清單在 ContentView.swift 開頭）

/// 圖片的選取框（v12.15.1 照 GUGA 改樣子）：拖中間移動；四個角（黑色中空點）等比例縮放；右邊外面的 ⟳ 旋轉；
/// 四邊中間的灰點往外拉＝拉出一條線和一個文字方塊（卡片也一樣）；右下角「裁剪」「放大看」；下面有工具列
final class ImageEditorView: UIView, EdgeDragging {
    weak var host: NotebookView?
    weak var pageView: NotePageView?
    private(set) var box: ImageBox
    private let outline = CAShapeLayer()
    private let handleLayer = CAShapeLayer()            // 四個角
    private let dotLayer = CAShapeLayer()               // 四邊中間的灰點
    private let cropShade = CAShapeLayer()              // 裁剪中：框外面變暗
    private let cropBorder = CAShapeLayer()
    private let bar = UIView()
    var testBar: CGRect { bar.convert(bar.bounds, to: nil) }             // 自動測試用：工具列在螢幕的哪裡
    private var barItems: [UIView] = []
    private let cropBar = UIView()                      // 裁剪中：取消、完成
    private let press = UILongPressGestureRecognizer()
    private let yield = ScrollYield()

    private enum Mode: Equatable {
        case idle, move, scale, rotate, cardOpen, cardPreview, cardPrev, cardNext, sourceOpen, crop, expand
        case link(Int)                                  // 從四邊中間的點拉線：0 上、1 右、2 下、3 左
        case cropCorner(Int), cropMove
    }

    private static func icon(_ name: String, size: CGFloat, weight: UIImage.SymbolWeight = .semibold) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight))
    }

    // 右邊外面的旋轉鈕（灰色圓、⟳）
    private let rotateIcon: UIImageView = {
        let view = UIImageView(image: ImageEditorView.icon("arrow.clockwise", size: 15, weight: .bold))
        view.contentMode = .center
        view.tintColor = UIColor.white
        view.backgroundColor = UIColor(white: 0.5, alpha: 0.9)
        view.layer.cornerRadius = 15
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        return view
    }()
    // 右下角：裁剪、放大看
    private let toolPill = UIView()
    private let cropIcon = UIImageView(image: ImageEditorView.icon("crop", size: 17))
    private let expandIcon = UIImageView(image: ImageEditorView.icon("arrow.up.left.and.arrow.down.right", size: 16))
    private static let pillSize = CGSize(width: 84, height: 38)

    // 從浮動視窗剪下來的圖（v12.15.0）：選取後左下角一顆 ‹，按了回到剪下來的地方。大小跟著圖在畫面上的大小（v12.15.1）
    private let sourceButton: UIImageView = {
        let view = UIImageView(image: ImageEditorView.icon("chevron.left", size: 13, weight: .bold))
        view.contentMode = .center
        view.tintColor = UIColor.white
        view.backgroundColor = UIColor(white: 0.35, alpha: 0.9)
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        view.isHidden = true
        return view
    }()

    private var hasSourceButton: Bool { box.link == nil && box.sourceNotebook != nil && !box.isLocked && !cropping }

    /// 圖在畫面上比較短的那一邊有多長（點）
    private var shownSide: CGFloat { min(box.width, box.height) * scale }

    /// ‹ 的直徑（點）：圖小就跟著小，22～30
    private var sourceSide: CGFloat { min(max(shownSide * 0.2, 22), 30) }

    /// ‹ 的中心（頁面座標）：圖片裡面的左下角
    private var sourceButtonCenter: CGPoint {
        let s = max(scale, 0.0001)
        let side = sourceSide / s
        let gap = 8 / s
        return rotated(CGPoint(x: -box.width / 2 + gap + side / 2, y: box.height / 2 - gap - side / 2))
    }

    /// 右下角的裁剪、放大看：一般圖片才有，而且圖在畫面上要夠大
    /// 整組的代表框（v12.17.23）：點成組的圖第一下選到的是整組，框在最外面；只能移動、等比例縮放
    var isGroupProxy: Bool { box.file == ImageBox.groupProxyFile }

    /// HTML 卡片（v12.17.81）：右下角是名片上的「打開」；裁剪、改名、顏色在工具列
    private var isHTML: Bool { HTMLCard.parse(box.url) != nil }

    private var hasToolPill: Bool {
        !isGroupProxy && !isHTML && box.link == nil && box.pack == nil && !box.isLocked && !cropping && box.width * scale > 150 && box.height * scale > 80
    }

    /// 右下角那一塊的中心（頁面座標）
    private var toolPillCenter: CGPoint {
        let s = max(scale, 0.0001)
        let gap = 8 / s
        return rotated(CGPoint(x: box.width / 2 - gap - Self.pillSize.width / 2 / s,
                               y: box.height / 2 - gap - Self.pillSize.height / 2 / s))
    }

    private static let cardModes: [Mode] = [.cardOpen, .cardPreview, .cardPrev, .cardNext]
    // 白板上的筆記本卡片（v12.12.3，照 GUGA）：選取之後左上角才出現兩顆按鈕——開浮動視窗、在卡片上預覽；
    // 預覽中，封面下緣左右各多一顆翻頁。按鈕只是圖，按到哪一顆由 modeAt 判斷（跟拖曳用同一個手勢）
    private static let cardButtonSide: CGFloat = 38
    private let cardButtons: [UIImageView] = ["macwindow.on.rectangle", "book", "chevron.left", "chevron.right"].map { name in
        let view = UIImageView(image: ImageEditorView.icon(name, size: 17))
        view.contentMode = .center
        view.tintColor = UIColor.white
        view.backgroundColor = UIColor(white: 0.08, alpha: 0.86)
        view.layer.cornerRadius = 10
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        view.isHidden = true
        return view
    }
    private var mode = Mode.idle
    private var startBox: ImageBox
    private var startPoint = CGPoint.zero
    private var startAngle: CGFloat = 0
    private var startDistance: CGFloat = 1
    private var fixedCorner = CGPoint.zero        // 拖角縮放：對角固定不動（頁面座標）
    private var startDiagonal = CGPoint.zero      // 從固定的角到被拖的角
    private let lockButton = UIButton(type: .system)
    let inkButton = UIButton(type: .system)                  // 寫在上面的筆跡要不要跟著走（v12.20.0）
    // 裁剪（v12.15.1）：範圍用圖片自己的比例座標（0～1，不管旋轉）
    private var cropping = false
    private var cropRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    private var cropStart = CGRect(x: 0, y: 0, width: 1, height: 1)

    init(box: ImageBox, pageView: NotePageView, host: NotebookView) {
        self.box = box
        self.startBox = box
        super.init(frame: pageView.bounds)
        self.pageView = pageView
        self.host = host
        backgroundColor = .clear
        outline.fillColor = nil
        outline.strokeColor = UIColor.systemBlue.cgColor
        outline.lineWidth = 1.5
        layer.addSublayer(outline)
        cropShade.fillColor = UIColor(white: 0, alpha: 0.5).cgColor
        cropShade.fillRule = .evenOdd
        layer.addSublayer(cropShade)
        cropBorder.fillColor = nil
        cropBorder.strokeColor = UIColor.white.cgColor
        cropBorder.lineWidth = 2
        layer.addSublayer(cropBorder)
        dotLayer.fillColor = UIColor(white: 0.62, alpha: 1).cgColor
        dotLayer.strokeColor = UIColor(white: 1, alpha: 0.85).cgColor
        dotLayer.lineWidth = 1
        layer.addSublayer(dotLayer)
        handleLayer.fillColor = UIColor.white.cgColor          // 黑色中空點（照 GUGA）
        handleLayer.strokeColor = UIColor.black.cgColor
        handleLayer.lineWidth = 2.5
        layer.addSublayer(handleLayer)
        press.minimumPressDuration = 0
        press.delegate = yield
        press.addTarget(self, action: #selector(handlePress(_:)))
        addGestureRecognizer(press)
        for button in cardButtons { addSubview(button) }
        addSubview(sourceButton)
        addSubview(rotateIcon)
        toolPill.backgroundColor = UIColor(white: 0.12, alpha: 0.82)
        toolPill.layer.cornerRadius = Self.pillSize.height / 2
        toolPill.isUserInteractionEnabled = false
        for v in [cropIcon, expandIcon] {
            v.tintColor = UIColor.white
            v.contentMode = .center
            toolPill.addSubview(v)
        }
        addSubview(toolPill)
        setUpBar()
        setUpCropBar()
    }

    /// 卡片按鈕的中心（頁面座標）。0、1：左上角由左到右；2、3：封面下緣的左、右
    private func cardButtonCenter(_ index: Int) -> CGPoint {
        let s = max(scale, 0.0001)
        let side = Self.cardButtonSide / s
        let gap = 8 / s
        let w = box.width / 2
        let h = box.height / 2
        let caption = CardCover.captionHeight * box.width / CardCover.width      // 標題那一條在頁面上的高度
        switch index {
        case 0: return rotated(CGPoint(x: -w + gap + side / 2, y: -h + gap + side / 2))
        case 1: return rotated(CGPoint(x: -w + gap * 2 + side * 1.5, y: -h + gap + side / 2))
        case 2: return rotated(CGPoint(x: -w + gap + side / 2, y: h - caption - gap - side / 2))
        default: return rotated(CGPoint(x: w - gap - side / 2, y: h - caption - gap - side / 2))
        }
    }

    private func openTag() {
        let tag = box, host = host
        host?.endImageSelection()
        host?.openTag(tag)
    }

    /// 現在有幾顆卡片按鈕（不是卡片、或固定住：0）
    private var cardButtonCount: Int {
        guard box.link != nil, !box.isLocked, !box.isTag else { return 0 }
        return box.previewPage != nil ? 4 : 2
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ newBox: ImageBox) {
        box = newBox
        refreshLock()
        setNeedsLayout()
    }

    /// 筆跡的歸屬變了（v12.20.0）
    func setTie(_ tie: InkTie?) { box.tie = tie }

    /// 工具列的「筆跡」：底下有筆跡才出現
    func setInkChoice(_ c: InkChoice) {
        c.dress(inkButton)
        guard inkButton.isHidden == c.show else { return }
        inkButton.isHidden = !c.show
        setNeedsLayout()
    }

    private var scale: CGFloat {
        guard let pv = pageView else { return 1 }
        return pv.bounds.width / max(pv.page.spec.width, 1)
    }

    private var imageCenter: CGPoint { CGPoint(x: box.x + box.width / 2, y: box.y + box.height / 2) }

    private func rotated(_ p: CGPoint) -> CGPoint {
        let c = cos(box.rotation)
        let s = sin(box.rotation)
        return CGPoint(x: imageCenter.x + p.x * c - p.y * s, y: imageCenter.y + p.x * s + p.y * c)
    }

    /// 頁面座標 → 圖片自己的座標（以中心為原點、轉回沒旋轉的方向）
    private func local(_ p: CGPoint) -> CGPoint {
        let dx = p.x - imageCenter.x
        let dy = p.y - imageCenter.y
        let c = cos(-box.rotation)
        let s = sin(-box.rotation)
        return CGPoint(x: dx * c - dy * s, y: dx * s + dy * c)
    }

    /// 圖片的比例座標（0～1）→ 頁面座標
    private func fromUnit(_ u: CGPoint) -> CGPoint {
        rotated(CGPoint(x: (u.x - 0.5) * box.width, y: (u.y - 0.5) * box.height))
    }

    /// 四個角（頁面座標）
    private var corners: [CGPoint] {
        let w = box.width / 2
        let h = box.height / 2
        return [rotated(CGPoint(x: -w, y: -h)), rotated(CGPoint(x: w, y: -h)),
                rotated(CGPoint(x: w, y: h)), rotated(CGPoint(x: -w, y: h))]
    }

    /// 四邊中間的灰點（頁面座標）：在邊的外面一點
    private var sideDots: [CGPoint] {
        let d = 20 / max(scale, 0.0001)
        let w = box.width / 2
        let h = box.height / 2
        return [rotated(CGPoint(x: 0, y: -h - d)), rotated(CGPoint(x: w + d, y: 0)),
                rotated(CGPoint(x: 0, y: h + d)), rotated(CGPoint(x: -w - d, y: 0))]
    }

    /// 旋轉鈕（頁面座標）：右邊那個灰點的再外面
    private var rotateHandle: CGPoint {
        rotated(CGPoint(x: box.width / 2 + 58 / max(scale, 0.0001), y: 0))
    }

    private var canEdit: Bool { !box.isLocked && !cropping }

    private func toView(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * scale, y: p.y * scale) }

    private func setUpBar() {
        bar.backgroundColor = UIColor(white: 0.16, alpha: 0.96)
        bar.layer.cornerRadius = 22
        // 寫在上面的筆跡要不要跟著走（v12.20.0）：底下真的有筆跡才出現
        inkButton.isHidden = true
        inkButton.addAction(UIAction { [weak self] _ in self?.host?.toggleInkFollow() }, for: .touchUpInside)
        // 第一個：固定（鎖住後不能移動、縮放、旋轉，再按一次解開）
        if isGroupProxy {
            bar.addSubview(inkButton)
            barItems.append(inkButton)
            // 整組：拆開、拷貝、剪下、複製一份、疊放、刪除整組（v12.17.27）
            for (symbol, tint, action) in [("rectangle.badge.minus", UIColor.systemTeal, { [weak self] in self?.host?.ungroupWholeGroup() }),
                                           ("scissors", UIColor.white, { [weak self] in self?.host?.copyWholeGroup(cut: true) }),
                                           ("doc.on.doc", UIColor.white, { [weak self] in self?.host?.copyWholeGroup(cut: false) }),
                                           ("plus.square.on.square", UIColor.white, { [weak self] in self?.host?.duplicateWholeGroup() }),
                                           ("square.3.layers.3d", UIColor.white, { [weak self] in self?.host?.toggleWholeGroupLayer() }),
                                           ("arrow.down.right.and.arrow.up.left", UIColor.white, { [weak self] in self?.host?.miniWholeGroup() }),   // 整組縮成一張小圖（v12.17.85）
                                           ("trash", UIColor.systemRed, { [weak self] in self?.host?.deleteWholeGroup() })] as [(String, UIColor, () -> Void)] {
                let b = UIButton(type: .system)
                b.setImage(UIImage(systemName: symbol), for: .normal)
                b.tintColor = tint
                b.addAction(UIAction { _ in action() }, for: .touchUpInside)
                bar.addSubview(b)
                barItems.append(b)
            }
            addSubview(bar)
            return
        }
        lockButton.addAction(UIAction { [weak self] _ in self?.host?.toggleImageLock() }, for: .touchUpInside)
        bar.addSubview(lockButton)
        barItems.append(lockButton)
        let items: [(String, UIColor, () -> Void)] = [
            ("scissors", .white, { [weak self] in self?.host?.copyImage(cut: true) }),     // v12.17.51：照剪下、拷貝、複製（跟文字一樣）
            ("doc.on.doc", .white, { [weak self] in self?.host?.copyImage(cut: false) }),
            ("plus.square.on.square", .white, { [weak self] in self?.host?.duplicateImage() }),
            ("square.3.layers.3d", .white, { [weak self] in self?.host?.toggleImageLayer() }),
            ("arrow.down.right.and.arrow.up.left", .white, { [weak self] in self?.host?.miniImage() }),   // 縮成小圖（v12.8.3）
            ("trash", .systemRed, { [weak self] in self?.host?.deleteImage() })
        ]
        var all = items
        if box.groupID != nil {
            // 接起來的一組（v12.17.12）：拆開＝這張離開這一組
            all.insert(("rectangle.badge.minus", .systemTeal, { [weak self] in self?.host?.ungroupImage() }), at: 0)
        }
        if box.pack != nil {
            // 收起來的（v12.19.0）：打開、改名、攤回白板；不能縮成小圖
            all.remove(at: all.count - 2)
            all.insert(("eye", .systemYellow, { [weak self] in self?.openTag() }), at: 0)
            all.insert(("rectangle.expand.vertical", .systemYellow, { [weak self] in
                guard let self else { return }
                self.host?.unpack(self.box.id)
            }), at: 1)
            all.insert(("pencil", .white, { [weak self] in self?.host?.editCardCaption() }), at: 2)
        }
        if box.link != nil {
            // 卡片（v12.12.4）：拿掉「縮成小圖」。那顆的圖示看起來像「打開」，使用者按了之後卡片縮成一小塊、
            // 再點只會彈出封面的大圖，以為卡片不見、視窗打不開
            all.remove(at: 4)
            // 卡片的拷貝、剪下（v12.17.38，使用者：白板上的書要能剪下貼上，比較好移動）：
            // 剪貼簿放的是整張卡片（連到哪本、分冊範圍、名稱），貼到白板上還是卡片；貼不進一般筆記本
            // 卡片（v12.12.3）：改卡片下面顯示的名稱（不會改到筆記本的檔名）
            all.insert(("pencil", .white, { [weak self] in self?.host?.editCardCaption() }), at: 0)
            if box.isTag {                                       // 子白板的小標籤（v12.18.0）：第一顆是打開；沒有章節可以分
                all.insert(("arrow.up.left.and.arrow.down.right", .systemYellow, { [weak self] in self?.openTag() }), at: 0)
            } else {
                // 章節分冊（v12.17.36）：選章，每章一張卡片
                all.insert(("book.pages", .systemOrange, { [weak self] in self?.host?.makeChapterFromCard() }), at: 1)
            }
        }
        if isHTML { all.remove(at: all.count - 2) }                  // 「縮成小圖」：圖示像「打開」，也不需要
        if box.link == nil, box.pack == nil, !isHTML {
            // 圖片上的字（v12.17.21）：選字（原況文字）、變成文字方塊
            let b = UIButton(type: .system)
            b.setImage(UIImage(systemName: "text.viewfinder"), for: .normal)
            b.tintColor = .systemYellow
            b.showsMenuAsPrimaryAction = true
            b.menu = UIMenu(title: "圖片上的字", children: [
                UIAction(title: "選字（長按選取、拷貝）", image: UIImage(systemName: "character.cursor.ibeam")) { [weak self] _ in self?.host?.imageLiveText() },
                UIAction(title: "變成文字方塊…", image: UIImage(systemName: "text.badge.plus")) { [weak self] _ in self?.host?.imageTextToBoxes() }
            ])
            bar.addSubview(b)
            barItems.append(b)
        }
        if isHTML {
            // 打開、改名、顏色、裁剪
            all.insert(("arrow.up.left.and.arrow.down.right", .systemYellow, { [weak self] in self?.host?.openSelectedHTMLCard() }), at: 0)
            all.insert(("pencil", .white, { [weak self] in self?.host?.renameHTMLCard() }), at: 1)
            all.insert(("crop", .white, { [weak self] in self?.startCrop() }), at: 2)
            let b = UIButton(type: .system)
            b.setImage(UIImage(systemName: "paintpalette"), for: .normal)
            b.tintColor = .white
            b.showsMenuAsPrimaryAction = true
            b.menu = UIMenu(title: "卡片的顏色", children: [UIDeferredMenuElement.uncached { [weak self] done in done(self?.tintMenu() ?? []) }])
            bar.addSubview(b)
            barItems.append(b)
        }
        for item in all {
            let b = UIButton(type: .system)
            b.setImage(UIImage(systemName: item.0), for: .normal)
            b.tintColor = item.1
            let action = item.2
            b.addAction(UIAction { _ in action() }, for: .touchUpInside)
            bar.addSubview(b)
            barItems.append(b)
        }
        if isHTML, barItems.count > 5 {                                // 打開、改名、顏色、裁剪、固定、其他
            barItems = [2, 3, 1, 4, 0].map { barItems[$0] } + barItems[5...]
        }
        if box.holdsInk {                                              // 接在鎖頭後面
            bar.addSubview(inkButton)
            barItems.insert(inkButton, at: min((barItems.firstIndex(of: lockButton) ?? 0) + 1, barItems.count))
        }
        addSubview(bar)
        refreshLock()
    }

    /// HTML 卡片的顏色（v12.17.81）
    private func tintMenu() -> [UIMenuElement] {
        let id = box.id, now = box.strip
        let colors = HTMLCard.tints.enumerated().map { i, t in
            UIAction(title: t.name, image: UIImage(systemName: "circle.fill")?.withTintColor(t.color, renderingMode: .alwaysOriginal),
                     state: i == now ? .on : .off) { [weak self] _ in self?.host?.changeHTMLStrip(id, caption: nil, strip: i) }
        }
        let same = now == HTMLCard.defaultStrip
        let keep = UIAction(title: same ? "之後新貼的也是這個顏色" : "之後新貼的都用這個顏色", image: UIImage(systemName: "pin"),
                            attributes: same ? .disabled : [], state: same ? .on : .off) { [weak self] _ in
            guard let i = self?.box.strip else { return }
            HTMLCard.defaultStrip = i
            self?.host?.showMessage("pin", "之後新貼的 HTML 卡片都用\(HTMLCard.tint(i).name)色")
        }
        return [UIMenu(options: .displayInline, children: colors), UIMenu(options: .displayInline, children: [keep])]
    }

    private func setUpCropBar() {
        cropBar.backgroundColor = UIColor(white: 0.16, alpha: 0.96)
        cropBar.layer.cornerRadius = 22
        let items: [(String, UIColor, () -> Void)] = [
            ("取消", .white, { [weak self] in self?.endCrop(apply: false) }),
            ("完成", .systemYellow, { [weak self] in self?.endCrop(apply: true) })
        ]
        for (i, item) in items.enumerated() {
            let b = UIButton(type: .system)
            b.setTitle(item.0, for: .normal)
            b.titleLabel?.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
            b.tintColor = item.1
            let action = item.2
            b.addAction(UIAction { _ in action() }, for: .touchUpInside)
            b.frame = CGRect(x: CGFloat(i) * 80, y: 0, width: 80, height: 44)
            cropBar.addSubview(b)
        }
        cropBar.isHidden = true
        addSubview(cropBar)
    }

    /// 固定鈕的樣子；固定時框變橘色虛線、沒有控制點
    private func refreshLock() {
        let locked = box.isLocked
        lockButton.setImage(UIImage(systemName: locked ? "lock.fill" : "lock.open"), for: .normal)
        lockButton.tintColor = locked ? .systemOrange : .white
        outline.strokeColor = (locked ? UIColor.systemOrange : UIColor.systemBlue).cgColor
        outline.lineDashPattern = locked ? [6, 4] : nil
    }

    // MARK: 裁剪

    /// 內容佔整張圖高度的多少（HTML 卡片下面那條名片不能裁）
    private var contentShare: CGFloat {
        box.strip != nil && isHTML ? max(1 - box.width * HTMLCard.stripRatio / max(box.height, 1), 0.1) : 1
    }

    private func startCrop() {
        cropping = true
        cropRect = CGRect(x: 0, y: 0, width: 1, height: contentShare)
        setNeedsLayout()
    }

    /// 結束裁剪：apply = true 就把框外面切掉（存成一張新的圖，原本的檔案留著，復原回得去）
    private func endCrop(apply: Bool) {
        var r = cropRect
        let share = contentShare
        r.size.height = min(r.height, share - r.minY)
        cropping = false
        defer { setNeedsLayout() }
        guard apply, r.height > 0.01, r.width < 0.995 || r.height < share * 0.995, let pv = pageView,
              let image = Store.loadImage(box.file, pageID: pv.page.id) else { return }
        let size = CGSize(width: max(image.size.width * r.width, 1), height: max(image.size.height * r.height, 1))
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = box.file.hasSuffix(".jpg")             // 照片裁剪後還是照片：不要變成有透明的 PNG（大十倍；v12.17.69）
        let cropped = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(at: CGPoint(x: -image.size.width * r.minX, y: -image.size.height * r.minY))
        }
        let dressed = share < 1 ? HTMLCard.dress(cropped, title: HTMLCard.name(box), strip: box.strip ?? 0) : cropped     // 名片接回去
        guard let file = Store.saveImage(dressed, pageID: pv.page.id) else { return }
        var changed = box
        let center = fromUnit(CGPoint(x: r.midX, y: r.midY))
        changed.width = box.width * r.width
        changed.height = box.height * r.height
        changed.x = center.x - changed.width / 2
        changed.y = center.y - changed.height / 2
        changed.file = file
        if share < 1 { changed.height = changed.width * dressed.size.height / max(dressed.size.width, 1) }
        if let source = box.sourceRect {                      // 剪下來的範圍也跟著縮
            changed.sourceRect = CGRect(x: source.minX + source.width * r.minX, y: source.minY + source.height * r.minY,
                                        width: source.width * r.width, height: source.height * r.height)
        }
        box = changed
        host?.imageEdited(box, commit: true)
    }

    /// 自動測試：按在這一點會做什麼；裁剪
    func selfTestMode(at v: CGPoint) -> String { "\(modeAt(v))" }
    func selfTestCrop(_ r: CGRect) { startCrop(); cropRect = r; endCrop(apply: true) }
    var selfTestBar: CGRect { layoutIfNeeded(); return convert(bar.frame, to: nil) }

    private func toUnit(_ p: CGPoint) -> CGPoint {
        let l = local(p)
        return CGPoint(x: min(max(l.x / max(box.width, 1) + 0.5, 0), 1), y: min(max(l.y / max(box.height, 1) + 0.5, 0), 1))
    }

    private var cropCorners: [CGPoint] {
        let r = cropRect
        return [fromUnit(CGPoint(x: r.minX, y: r.minY)), fromUnit(CGPoint(x: r.maxX, y: r.minY)),
                fromUnit(CGPoint(x: r.maxX, y: r.maxY)), fromUnit(CGPoint(x: r.minX, y: r.maxY))]
    }

    // MARK: 版面

    override func layoutSubviews() {
        super.layoutSubviews()
        host?.refreshGroupOutline(box)                      // 縮放、捲動後一組的虛線框跟著重畫（v12.17.13）
        if let pv = pageView { frame = pv.bounds }
        let s = max(scale, 0.0001)
        let pts = corners.map { toView($0) }
        let path = UIBezierPath()
        path.move(to: pts[0])
        for q in pts.dropFirst() { path.addLine(to: q) }
        path.close()
        let handles = UIBezierPath()
        let dots = UIBezierPath()
        if canEdit {
            for q in pts where true { handles.append(UIBezierPath(ovalIn: CGRect(x: q.x - 8, y: q.y - 8, width: 16, height: 16))) }
            for d in sideDots.map({ toView($0) }) where !isGroupProxy { dots.append(UIBezierPath(ovalIn: CGRect(x: d.x - 6.5, y: d.y - 6.5, width: 13, height: 13))) }
        }
        let shade = UIBezierPath()
        let border = UIBezierPath()
        if cropping {
            shade.append(path)
            let c = cropCorners.map { toView($0) }
            border.move(to: c[0])
            for q in c.dropFirst() { border.addLine(to: q) }
            border.close()
            shade.append(border)
            for q in c { handles.append(UIBezierPath(ovalIn: CGRect(x: q.x - 9, y: q.y - 9, width: 18, height: 18))) }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outline.path = path.cgPath
        handleLayer.path = handles.cgPath
        dotLayer.path = dots.cgPath
        cropShade.path = cropping ? shade.cgPath : nil
        cropBorder.path = cropping ? border.cgPath : nil
        CATransaction.commit()
        // 旋轉鈕
        rotateIcon.isHidden = !canEdit || isGroupProxy
        rotateIcon.bounds = CGRect(x: 0, y: 0, width: 30, height: 30)
        rotateIcon.center = toView(rotateHandle)
        // 工具列放在圖片下面（裁剪中換成「取消、完成」）
        var maxY = max(pts.map { $0.y }.max() ?? 0, toView(sideDots[2]).y + 8)
        var midX = pts.map { $0.x }.reduce(0, +) / 4
        let shownItems = barItems.filter { !$0.isHidden }
        let w: CGFloat = CGFloat(shownItems.count) * 50
        bar.isHidden = cropping
        var barY = maxY + 14
        // v12.17.20（使用者：成組的圖，工具列壓在組裡另一張圖上）：照整組的外框放，下面放不下就放整組上面
        // v12.17.85：選整組的時候也一樣（以前整組比畫面高，工具列就跑到畫面外面）
        let groupRect = isGroupProxy ? CGRect(x: box.x * s, y: box.y * s, width: box.width * s, height: box.height * s)
            : box.groupID != nil ? host?.groupRectInPage : nil
        if let g = groupRect, !cropping {
            midX = g.midX
            maxY = g.maxY + 4
            barY = maxY + 14
            if let host = host, host.window != nil {
                let low = host.bounds.height - host.bottomObstruction
                let bottom = convert(CGPoint(x: 0, y: barY + 44), to: host).y
                if bottom > low - 20 { barY = g.minY - 4 - 14 - 44 }
                // 整組比畫面還大（上下都放不下）：放在畫面下緣上面，至少看得到
                let top = convert(CGPoint(x: 0, y: barY), to: host).y
                if top < host.topReserved + 8 || top > low - 64 {
                    barY = convert(CGPoint(x: 0, y: low - 120), from: host).y
                }
            }
        }
        // 靠近畫面邊邊、筆盒的時候往裡面挪，不要跑出去、不要壓在筆盒底下（v12.17.87；以前只有按鈕多的那幾種會挪）
        let pill = groupRect != nil && hasToolPill ? 10 + Self.pillSize.width : 0      // 成組的圖：裁剪那一顆接在右邊，一起算
        var place = CGRect(x: midX - w / 2, y: barY, width: w + pill, height: 44)
        if let host = host { place = host.keepBar(place, in: self) }
        bar.frame = CGRect(x: place.minX, y: place.minY, width: w, height: 44)
        for (i, b) in shownItems.enumerated() {
            b.frame = CGRect(x: CGFloat(i) * 50, y: 0, width: 50, height: 44)
        }
        cropBar.isHidden = !cropping
        cropBar.frame = CGRect(x: midX - 80, y: maxY + 14, width: 160, height: 44)
        if cropping, let host = host { cropBar.frame = host.keepBar(cropBar.frame, in: self) }
        // 卡片的按鈕
        let visible = cropping ? 0 : cardButtonCount
        for (i, button) in cardButtons.enumerated() {
            button.isHidden = i >= visible
            guard i < visible else { continue }
            button.bounds = CGRect(x: 0, y: 0, width: Self.cardButtonSide, height: Self.cardButtonSide)
            button.center = toView(cardButtonCenter(i))
            bringSubviewToFront(button)
        }
        // ‹（剪下來的圖）
        sourceButton.isHidden = !hasSourceButton
        if hasSourceButton {
            let side = sourceSide
            sourceButton.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            sourceButton.layer.cornerRadius = side / 2
            sourceButton.center = toView(sourceButtonCenter)
            bringSubviewToFront(sourceButton)
        }
        // 右下角的裁剪、放大看
        toolPill.isHidden = !hasToolPill
        if hasToolPill {
            toolPill.bounds = CGRect(origin: CGPoint.zero, size: Self.pillSize)
            toolPill.center = toView(toolPillCenter)
            if groupRect != nil {
                // 成組：裁剪、放大看接在工具列右邊，不疊在圖上
                toolPill.center = CGPoint(x: bar.frame.maxX + 10 + Self.pillSize.width / 2, y: bar.frame.midY)
            }
            cropIcon.frame = CGRect(x: 4, y: 0, width: 38, height: Self.pillSize.height)
            expandIcon.frame = CGRect(x: 42, y: 0, width: 38, height: Self.pillSize.height)
            bringSubviewToFront(toolPill)
        }
        _ = s
        bringSubviewToFront(bar)
        bringSubviewToFront(cropBar)
    }

    /// 只有圖片、控制點、工具列的地方才攔觸控；其他地方照常（寫字、捲動）
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if !bar.isHidden && bar.frame.contains(point) { return true }
        if !cropBar.isHidden && cropBar.frame.contains(point) { return true }
        if !toolPill.isHidden && toolPill.frame.contains(point) { return true }
        return modeAt(point) != Mode.idle
    }

    private func modeAt(_ v: CGPoint) -> Mode {
        let s = max(scale, 0.0001)
        let p = CGPoint(x: v.x / s, y: v.y / s)
        if cropping {
            for (i, c) in cropCorners.enumerated() where hypot((p.x - c.x) * s, (p.y - c.y) * s) < 26 { return .cropCorner(i) }
            let u = local(p)
            let r = cropRect
            let ux = u.x / max(box.width, 1) + 0.5
            let uy = u.y / max(box.height, 1) + 0.5
            if r.contains(CGPoint(x: ux, y: uy)) { return .cropMove }
            return .idle
        }
        if box.isLocked { return .idle }                 // 固定：圖片上照常寫字、捲動
        if !isGroupProxy {
            if hypot((p.x - rotateHandle.x) * s, (p.y - rotateHandle.y) * s) < 22 { return .rotate }
            for (i, d) in sideDots.enumerated() where hypot((p.x - d.x) * s, (p.y - d.y) * s) < 17 { return .link(i) }
        }
        // 卡片的按鈕要比角先判斷（v12.13.0）：「開視窗」那一顆就在左上角旁邊
        for i in 0 ..< cardButtonCount {
            let c = cardButtonCenter(i)
            if abs((p.x - c.x) * s) <= 23 && abs((p.y - c.y) * s) <= 23 { return Self.cardModes[i] }
        }
        if hasSourceButton {
            let c = sourceButtonCenter
            if hypot((p.x - c.x) * s, (p.y - c.y) * s) <= max(sourceSide / 2 + 6, 18) { return .sourceOpen }
        }
        if hasToolPill, box.groupID != nil, host?.groupRectInPage != nil, !toolPill.isHidden {
            // 成組時膠囊在工具列旁邊（畫面座標）
            if toolPill.frame.contains(v) { return v.x < toolPill.frame.midX ? .crop : .expand }
        } else if hasToolPill {
            let c = toolPillCenter
            let dx = (p.x - c.x) * s
            let dy = (p.y - c.y) * s
            if abs(dx) <= Self.pillSize.width / 2 && abs(dy) <= Self.pillSize.height / 2 { return dx < 0 ? .crop : .expand }
        }
        // HTML 卡片名片上的「打開」；最角落的那一點點留給拉大小
        if hypot((p.x - corners[2].x) * s, (p.y - corners[2].y) * s) > 15, HTMLCard.opens(box, at: p, scale: s) { return .expand }
        for c in corners where hypot((p.x - c.x) * s, (p.y - c.y) * s) < 24 { return .scale }
        let l = local(p)
        let pad = 8 / s
        if abs(l.x) <= box.width / 2 + pad && abs(l.y) <= box.height / 2 + pad { return .move }
        return .idle
    }

    // 拖著圖片到畫面邊緣、自動捲動時（v12.16.2）：手指沒動，畫面捲了，圖片要跟著手指
    func scrolled(by dy: CGFloat) {
        guard mode == .move else { return }
        box.y += dy / max(scale, 0.0001)
        setNeedsLayout()
        host?.imageEdited(box, commit: false)
    }

    func scrolledSideways(by dx: CGFloat) {
        guard mode == .move else { return }
        box.x += dx / max(scale, 0.0001)
        setNeedsLayout()
        host?.imageEdited(box, commit: false)
    }

    func prepareForRelayout() { }

    @objc private func handlePress(_ g: UILongPressGestureRecognizer) {
        let s = max(scale, 0.0001)
        let v = g.location(in: self)
        let p = CGPoint(x: v.x / s, y: v.y / s)
        switch g.state {
        case .began:
            mode = modeAt(v)
            startBox = box
            startPoint = p
            cropStart = cropRect
            startAngle = atan2(p.y - imageCenter.y, p.x - imageCenter.x)
            startDistance = max(hypot(p.x - imageCenter.x, p.y - imageCenter.y), 1)
            host?.imageGroupBegin(box)                          // 一組的其他張記下開始的位置（v12.17.12）
            if mode == .move || mode == .scale { host?.inkOnImageBegin(box) }   // 寫在圖上的筆跡一起動（v12.17.31）
            if case .link(let side) = mode { host?.imageLinkDrag(box, side: side, state: .began, at: v) }
            if mode == .scale {
                // 按到哪個角：它的對角固定不動（拉右下角時左上角不動）
                let cs = corners
                var grabbed = 0
                var best = CGFloat.greatestFiniteMagnitude
                for (i, c) in cs.enumerated() {
                    let d = hypot(p.x - c.x, p.y - c.y)
                    if d < best { best = d; grabbed = i }
                }
                fixedCorner = cs[(grabbed + 2) % 4]
                startDiagonal = CGPoint(x: cs[grabbed].x - fixedCorner.x, y: cs[grabbed].y - fixedCorner.y)
            }
        case .changed:
            let c = CGPoint(x: startBox.x + startBox.width / 2, y: startBox.y + startBox.height / 2)
            switch mode {
            case .move:
                box.x = startBox.x + p.x - startPoint.x
                box.y = startBox.y + p.y - startPoint.y
                host?.imageSnapMove(&box)                     // v12.17.12：靠近別張圖的邊 → 預覽接起來；或對齊
                // 拖到畫面邊緣停一下：自動捲動、換到左右的旁頁（v12.16.2，使用者：圖片不能左右頁移動）
                if let host = host {
                    let r = CGRect(x: box.x * s, y: box.y * s, width: box.width * s, height: box.height * s)
                    host.selectionDragged(to: g.location(in: host), box: convert(r, to: host))
                }
            case .scale:
                // 對角固定，等比例縮放：手指投影到對角線上，算出變成幾倍
                let minK = 20 / max(min(startBox.width, startBox.height), 1)
                let d = startDiagonal
                let lengthSquared = max(d.x * d.x + d.y * d.y, 1)
                let k = max(minK, ((p.x - fixedCorner.x) * d.x + (p.y - fixedCorner.y) * d.y) / lengthSquared)
                box.width = startBox.width * k
                box.height = startBox.height * k
                // 新的中心＝固定的角往被拖的角走一半
                let nc = CGPoint(x: fixedCorner.x + d.x * k / 2, y: fixedCorner.y + d.y * k / 2)
                box.x = nc.x - box.width / 2
                box.y = nc.y - box.height / 2
                host?.imageSnapScale(&box, fixed: fixedCorner)   // v12.17.25：放大縮小也出對齊線、吸過去
            case .rotate:
                var angle = startBox.rotation + atan2(p.y - c.y, p.x - c.x) - startAngle
                // 接近 0°、90°、180°、270° 自動對齊
                let quarter = CGFloat.pi / 2
                let nearest = (angle / quarter).rounded() * quarter
                if abs(angle - nearest) < 0.06 { angle = nearest }
                box.rotation = angle
            case .link(let side):
                host?.imageLinkDrag(box, side: side, state: .changed, at: v)
                return
            case .cropCorner(let i):
                let u = toUnit(p)
                var r = cropRect
                let minSide: CGFloat = 0.06
                if i == 0 || i == 3 { let x = min(u.x, r.maxX - minSide); r.size.width = r.maxX - x; r.origin.x = x }
                if i == 1 || i == 2 { r.size.width = max(u.x - r.minX, minSide) }
                if i == 0 || i == 1 { let y = min(u.y, r.maxY - minSide); r.size.height = r.maxY - y; r.origin.y = y }
                if i == 2 || i == 3 { r.size.height = max(u.y - r.minY, minSide) }
                cropRect = r
                setNeedsLayout()
                return
            case .cropMove:
                let a = toUnit(startPoint)
                let b = toUnit(p)
                var r = cropStart
                r.origin.x = min(max(r.minX + b.x - a.x, 0), 1 - r.width)
                r.origin.y = min(max(r.minY + b.y - a.y, 0), 1 - r.height)
                cropRect = r
                setNeedsLayout()
                return
            case .idle, .cardOpen, .cardPreview, .cardPrev, .cardNext, .sourceOpen, .crop, .expand:
                return
            }
            setNeedsLayout()
            host?.imageEdited(box, commit: false)
            if mode == .move || mode == .scale {
                host?.imageGroupFollow(start: startBox, now: box, anchor: mode == .scale ? fixedCorner : nil, commit: false)
                host?.inkOnImageFollow(box, commit: false)
            }
        case .ended, .cancelled, .failed:
            let pressed = mode
            mode = .idle
            if pressed == .move { host?.stopAutoScroll() }
            switch pressed {
            case .link(let side):
                host?.imageLinkDrag(box, side: side, state: g.state == .ended ? .ended : .cancelled, at: v)
                return
            case .cropCorner, .cropMove:
                return
            case .sourceOpen:
                if g.state == .ended, modeAt(v) == .sourceOpen { host?.openImageSource(box) }
                return
            case .crop:
                if g.state == .ended, modeAt(v) == .crop { startCrop() }
                return
            case .expand:
                if g.state == .ended, modeAt(v) == .expand, let pv = pageView, let host = host {
                    let shown = box
                    if isHTML { host.openSelectedHTMLCard(); return }
                    host.endImageSelection()
                    host.showImageViewer(shown, on: pv)
                }
                return
            default:
                break
            }
            // 整組選取中，點一下（沒有拖動）：選點到的那一張（v12.17.23）
            if isGroupProxy, pressed == .move, g.state == .ended, hypot(p.x - startPoint.x, p.y - startPoint.y) * s < 8 {
                if box != startBox { host?.imageEdited(box, commit: true) }
                host?.selectGroupMember(at: p)
                return
            }
            // 選取中的小標籤：再點一下＝打開（v12.18.0）
            if box.isLabel, pressed == .move, g.state == .ended, hypot(p.x - startPoint.x, p.y - startPoint.y) * s < 8 {
                if box != startBox { host?.imageEdited(box, commit: true) }
                openTag()
                return
            }
            // 選取中的卡片：點標題那一條（沒有拖動）＝改卡片名稱（v12.15.0，使用者要求）
            if pressed == .move, g.state == .ended, box.link != nil,
               hypot(p.x - startPoint.x, p.y - startPoint.y) * s < 8 {
                let ly = local(p).y
                let caption = CardCover.captionHeight * box.width / CardCover.width
                if ly > box.height / 2 - caption {
                    if box != startBox { host?.imageEdited(box, commit: true) }
                    host?.editCardCaption()
                    return
                }
            }
            // 選取中的 HTML 卡片：點名片上的名稱＝改名（跟筆記本卡片一樣；v12.17.81）
            if pressed == .move, g.state == .ended, contentShare < 1, hypot(p.x - startPoint.x, p.y - startPoint.y) * s < 8,
               local(p).y > box.height * (contentShare - 0.5) {
                if box != startBox { host?.imageEdited(box, commit: true) }
                host?.inkOnImageCancel()
                host?.renameHTMLCard()
                return
            }
            if let index = Self.cardModes.firstIndex(of: pressed) {
                // 卡片的按鈕：手指放開時還在同一顆上才算按到
                if g.state == .ended, modeAt(v) == pressed { host?.cardButton(index, box: box) }
                return
            }
            if pressed == .scale { host?.clearImageSnap() }
            if pressed == .move, let host = host {
                if let snapped = host.imageSnapEnd(box, ended: g.state == .ended) {
                    box = snapped                             // 同寬（同高）、等比例、緊接著（v12.17.12）
                    setNeedsLayout()
                }
            }
            if pressed != .idle, box != startBox {
                // 放到別頁（上下、左右的旁頁）：搬過去（v12.16.2）
                if pressed == .move, let host = host, host.transferImage(box) { host.inkOnImageCancel(); return }
                host?.imageEdited(box, commit: true)
                if pressed == .move || pressed == .scale {
                    host?.imageGroupFollow(start: startBox, now: box, anchor: pressed == .scale ? fixedCorner : nil, commit: true)
                    host?.inkOnImageFollow(box, commit: true)
                }
            }
            host?.inkOnImageCancel()                          // 沒動到（或拖回原位）：筆跡放回去
            if pressed == .move || pressed == .scale, box != startBox { host?.settleCarried() }   // 時間重新算（v12.20.0）
        default:
            break
        }
    }
}

/// 讓頁面捲動等某個手勢先判斷（拖文字方塊時頁面不會跟著捲）
@MainActor
final class ScrollYield: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other.view is UIScrollView || other is UIPinchGestureRecognizer
    }

    // 按在文字方塊的角上：只交給那個角，整個方塊不跟著拖
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let v = touch.view, v.tag == TextBoxView.handleTag, gestureRecognizer.view !== v { return false }
        if touch.view is UIControl { return false }               // 按鈕自己處理
        return true
    }
}

/// 文字方塊用的輸入框（v12.1）。
/// 從網頁、AI 的回覆選一小段拷貝時，剪貼簿裡「純文字」的那一份常常沒有條列的編號（1. 2. 3. 是畫出來的，不是字）；
/// 帶格式的那一份才有。貼上時先看帶格式的那一份有沒有條列，有的話把編號補回來再貼。
final class PasteTextView: UITextView {
    override func paste(_ sender: Any?) {
        var found = ClipboardText.listAwareString()
        // AI 的「拷貝」鈕給的是 Markdown 原文：也自己貼（整理空行），才能順便把方塊改成 Markdown
        if found == nil, let plain = UIPasteboard.general.string { found = HTMLListText.tidyBlankLines(plain) }
        if let text = found, !text.isEmpty {
            // v12.17.10（使用者：表格貼不了）：貼進來的有表格 → 這個方塊打開 Markdown 排版，輸入完就排成表格
            // v12.17.14：有標題、粗體這些也打開
            if HTMLListText.wantsMarkdown(text),
               let owner = sequence(first: superview, next: { $0?.superview }).compactMap({ $0 as? TextBoxView }).first {
                owner.pastedMarkdown()
            }
            sequence(first: superview, next: { $0?.superview }).compactMap { $0 as? TextBoxView }.first?.pastedLong(text)
            insertText(text)                         // 取代選取的文字，或插在游標的位置
            delegate?.textViewDidChange?(self)       // 確定文字方塊有收到（重複通知也沒關係）
            return
        }
        super.paste(sender)
    }
}

/// 把剪貼簿裡帶格式的內容（網頁、RTF）轉成純文字，保留條列的編號和符號
@MainActor
enum ClipboardText {
    /// 剪貼簿裡帶格式的那一份有條列時，回傳補回編號的文字；沒有條列（或沒有帶格式的內容）回傳 nil，照原本的方式貼
    static func listAwareString() -> String? {
        let board = UIPasteboard.general
        // 1. 網頁格式（v12.2）：自己讀 <ol>、<ul>、<li>，把編號補回來。v12.1 只靠系統轉換，實測補不回來
        for html in htmlCandidates(board) {
            if let text = HTMLListText.convert(html) { return HTMLListText.tidyBlankLines(text) }
        }
        // 2. RTF：交給系統轉成文字，條列的每一行會是「（Tab）1.（Tab）內容」
        let kinds: [(String, NSAttributedString.DocumentType)] = [
            ("public.rtf", NSAttributedString.DocumentType.rtf),
            ("com.apple.flat-rtfd", NSAttributedString.DocumentType.rtfd)
        ]
        for kind in kinds {
            guard let data = board.data(forPasteboardType: kind.0), !data.isEmpty else { continue }
            var options: [NSAttributedString.DocumentReadingOptionKey: Any] = [:]
            options[NSAttributedString.DocumentReadingOptionKey.documentType] = kind.1
            guard let rich = try? NSAttributedString(data: data, options: options, documentAttributes: nil) else { continue }
            if let text = tidyLists(rich.string) { return HTMLListText.tidyBlankLines(text) }
        }
        return nil
    }

    /// 剪貼簿裡的網頁內容：public.html，或網頁封存檔（從網頁畫面拷貝時會有）裡的主要內容
    static func htmlCandidates(_ board: UIPasteboard) -> [String] {
        var result: [String] = []
        if let value = board.value(forPasteboardType: "public.html") {
            if let text = value as? String {
                result.append(text)
            } else if let data = value as? Data, let text = decode(data) {
                result.append(text)
            }
        }
        if result.isEmpty, let data = board.data(forPasteboardType: "public.html"), let text = decode(data) {
            result.append(text)
        }
        let archives = ["com.apple.webarchive", "Apple Web Archive pasteboard type"]
        for type in archives {
            guard let data = board.data(forPasteboardType: type) else { continue }
            guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else { continue }
            guard let root = plist as? [String: Any], let main = root["WebMainResource"] as? [String: Any],
                  let body = main["WebResourceData"] as? Data, let text = decode(body) else { continue }
            result.append(text)
        }
        return result
    }

    private static func decode(_ data: Data) -> String? {
        if let text = String(data: data, encoding: String.Encoding.utf8) { return text }
        if let text = String(data: data, encoding: String.Encoding.utf16) { return text }
        return nil
    }

    /// 帶格式的文字轉出來，條列的每一行長得像「（Tab）1.（Tab）內容」。整理成「1. 內容」，巢狀的往內縮兩格。
    /// 完全沒有這種行就回傳 nil
    static func tidyLists(_ raw: String) -> String? {
        var found = false
        var lines: [String] = []
        for piece in raw.components(separatedBy: CharacterSet.newlines) {
            var tabs = 0
            var index = piece.startIndex
            while index < piece.endIndex, piece[index] == "\t" {
                tabs += 1
                index = piece.index(after: index)
            }
            if tabs > 0, let end = piece[index...].firstIndex(of: "\t") {
                let marker = String(piece[index..<end])
                if isListMarker(marker) {
                    let rest = String(piece[piece.index(after: end)...])
                    let indent = String(repeating: "  ", count: tabs - 1)
                    let mark = marker.allSatisfy({ $0.isNumber }) ? marker + "." : marker   // 只有數字：補上句點
                    lines.append(indent + mark + " " + rest)
                    found = true
                    continue
                }
            }
            lines.append(piece)
        }
        guard found else { return nil }
        return lines.joined(separator: "\n").trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
    }

    /// 像不像條列的開頭：「1.」「12.」「3」「a)」「•」「◦」「-」這類
    private static func isListMarker(_ marker: String) -> Bool {
        if marker.isEmpty || marker.count > 6 { return false }
        if marker.hasSuffix(".") || marker.hasSuffix(")") { return true }
        if marker.allSatisfy({ $0.isNumber }) { return true }
        if marker.count == 1, let scalar = marker.unicodeScalars.first {
            return !CharacterSet.alphanumerics.contains(scalar)
        }
        return false
    }

    /// 除錯用（首頁「設定 → 剪貼簿內容」）：剪貼簿裡有哪些格式、轉出來長什麼樣子。貼上的結果不對時，截這一頁的圖就知道原因
    static func debugSummary() -> String {
        let board = UIPasteboard.general
        var out: [String] = []
        out.append("App 版本：" + appVersion)
        out.append("格式：" + board.types.joined(separator: "、"))
        let plain = board.string ?? ""
        out.append("純文字（前 150 字）：\n" + String(plain.prefix(150)))
        let htmls = htmlCandidates(board)
        out.append("網頁內容：\(htmls.count) 份")
        if let first = htmls.first {
            out.append("網頁內容（前 400 字）：\n" + String(first.prefix(400)))
        }
        if let text = listAwareString() {
            out.append("補回編號後（前 300 字）：\n" + String(text.prefix(300)))
        } else {
            out.append("補回編號：找不到條列")
        }
        return out.joined(separator: "\n\n")
    }
}

/// 很簡單的「網頁 → 純文字」（v12.2）：只為了把條列的編號補回來；粗體、連結這些格式都丟掉，只留文字和換行
enum HTMLListText {
    /// 一行一行組出文字
    private struct Builder {
        var lines: [String] = []
        var line = ""
        var markerOnly = false               // 這一行目前只有條列的編號（緊接著的段落標籤不要再換行）
        var quote = 0                        // 在幾層 <blockquote> 裡：每行前面加「> 」（v12.17.14）
        var glue = false                     // 剛放了 ** 這類開頭記號：後面的空白不要

        /// Markdown 的開頭記號（**、*、`、## ）
        mutating func openMark(_ m: String) {
            if line.isEmpty && quote > 0 { line = String(repeating: "> ", count: quote) }
            line += m
            glue = true
        }

        /// 結尾記號：前面的空白移到記號後面；裡面沒有字就把開頭記號拿掉
        mutating func closeMark(_ m: String) {
            if glue, line.hasSuffix(m) {
                line.removeLast(m.count)
                glue = false
                return
            }
            var spaced = false
            while line.hasSuffix(" ") { line.removeLast(); spaced = true }
            line += m + (spaced ? " " : "")
            glue = false
        }

        /// 把目前這一行收進去，開新的一行
        mutating func flush() {
            var text = line
            while text.hasSuffix(" ") { text.removeLast() }
            lines.append(text)
            line = ""
            markerOnly = false
        }

        /// 換行；這一行是空的、或只有編號，就不換
        mutating func newline() {
            if markerOnly || line.isEmpty { return }
            flush()
        }

        /// 段落之間空一行
        mutating func paragraph() {
            if markerOnly { return }
            newline()
            if let last = lines.last, !last.isEmpty { lines.append("") }
        }

        /// 條列的一項開始：新的一行，先放編號
        mutating func startItem(_ prefix: String) {
            if !line.isEmpty { flush() }
            line = prefix
            markerOnly = true
        }

        /// 條列的一項結束
        mutating func endItem() {
            if !line.isEmpty { flush() }
        }

        /// <br>：一定換行
        mutating func forceBreak() {
            flush()
        }

        /// 加文字。keep = true（在 <pre> 裡）：空白、換行照原樣
        mutating func add(_ text: String, keep: Bool) {
            if keep {
                let parts = text.components(separatedBy: "\n")
                for (k, part) in parts.enumerated() {
                    if k > 0 { flush() }
                    line += part
                    if !part.isEmpty { markerOnly = false }
                }
                return
            }
            var piece = ""
            if line.isEmpty && quote > 0 && text.contains(where: { !$0.isWhitespace }) {
                line = String(repeating: "> ", count: quote)
            }
            var lastSpace = line.isEmpty || line.hasSuffix(" ") || glue
            for ch in text {
                if ch.isWhitespace {
                    if !lastSpace { piece.append(" ") }
                    lastSpace = true
                } else {
                    piece.append(ch)
                    lastSpace = false
                }
            }
            if piece.isEmpty { return }
            line += piece
            if piece != " " { markerOnly = false; glue = false }
        }
    }

    /// 沒有條列（<li>）就回傳 nil，照原本的方式貼
    static func convert(_ html: String) -> String? {
        let lower = html.lowercased()
        // v12.17.10（使用者：貼 AI 回覆的表格貼不了）：有表格也自己轉，表格變成 Markdown 的 | 表格
        // v12.17.14（使用者：貼上後標題層級沒了）：有標題、粗體、斜體、程式碼、分隔線、引言、數學式（KaTeX）也自己轉成 Markdown
        let rich = ["<h1", "<h2", "<h3", "<h4", "<h5", "<h6", "<strong", "<b>", "<b ", "<em>", "<em ", "<i>",
                    "<hr", "<code", "<blockquote", "katex", "<math"].contains { lower.contains($0) }
        guard lower.contains("<li") || lower.contains("<table") || rich else { return nil }
        let md = rich || lower.contains("<table")       // 輸出 Markdown（條列用「- 」）
        var heading = 0                       // 在 <hN> 裡：粗體記號不要再加
        var katexHTML = 0                     // 在 KaTeX 排好的那一份（.katex-html）裡：字一個一個的，不要
        var inMath = false                    // 在 <math> 裡：只要 <annotation encoding="application/x-tex"> 的 TeX
        var tex: String?
        var displayMath = false               // 這個式子是獨立一行的（.katex-display）
        let chars = Array(html)
        let count = chars.count
        var builder = Builder()
        var orderedStack: [Bool] = []         // 目前在幾層條列裡；true = 有編號的（<ol>）
        var numberStack: [Int] = []           // 每一層下一項的編號
        var skip = 0                          // 在 <style>、<script>、<head>、<title> 裡：內容不要
        var pre = 0                           // 在 <pre> 裡：空白、換行照原樣
        var tableRows: [[String]] = []        // 表格：收好的每一列
        var row: [String]?                    // 正在收的這一列
        var cell: String?                     // 正在收的這一格
        var tableDepth = 0
        var i = 0
        while i < count {
            if chars[i] != "<" {
                var j = i
                while j < count, chars[j] != "<" { j += 1 }
                if inMath || katexHTML > 0 {
                    if tex != nil { tex! += decodeEntities(String(chars[i..<j])) }
                } else if skip == 0 {
                    let piece = decodeEntities(String(chars[i..<j]))
                    if cell != nil {
                        cell! += piece                 // 表格的一格：先收起來，整列收完再排成「| a | b |」
                    } else {
                        builder.add(piece, keep: pre > 0)
                    }
                }
                i = j
                continue
            }
            // 註解 <!-- … -->
            if i + 3 < count, chars[i + 1] == "!", chars[i + 2] == "-", chars[i + 3] == "-" {
                var j = i + 4
                while j + 2 < count, !(chars[j] == "-" && chars[j + 1] == "-" && chars[j + 2] == ">") { j += 1 }
                i = min(j + 3, count)
                continue
            }
            var j = i + 1
            while j < count, chars[j] != ">" { j += 1 }
            if j >= count { break }
            let tag = String(chars[(i + 1)..<j]).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).lowercased()
            i = j + 1
            var rest = Substring(tag)
            var closing = false
            if rest.hasPrefix("/") {
                closing = true
                rest = rest.dropFirst()
            }
            var name = ""
            for ch in rest {
                if ch.isLetter || ch.isNumber { name.append(ch) } else { break }
            }
            let attributes = String(rest.dropFirst(name.count))
            // 數學式（KaTeX：.katex-mathml 裡的 TeX 原文＋.katex-html 排好的字）→ 只取 TeX，包成 $…$／$$…$$
            if katexHTML > 0 {
                if name == "span" {
                    if closing { katexHTML -= 1 } else if !attributes.hasSuffix("/") { katexHTML += 1 }
                }
                continue
            }
            if name == "span", !closing, attributes.contains("katex-display") { displayMath = true }
            if name == "span", !closing, attributes.contains("katex-html") { katexHTML = 1; continue }
            if name == "math" {
                inMath = !closing
                if closing { tex = nil; displayMath = false }
                continue
            }
            if inMath {
                if name == "annotation" {
                    if !closing, attributes.contains("x-tex") {
                        tex = ""
                    } else if closing, let t = tex?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                        if cell != nil {
                            cell! += "$" + t.replacingOccurrences(of: "\n", with: " ") + "$"
                        } else if displayMath {
                            if orderedStack.isEmpty { builder.paragraph() } else { builder.newline() }
                            builder.add("$$" + t + "$$", keep: true)
                            builder.flush()
                            if orderedStack.isEmpty { builder.paragraph() }
                        } else {
                            builder.add("$" + t.replacingOccurrences(of: "\n", with: " ") + "$", keep: false)
                        }
                        tex = nil
                        displayMath = false
                    }
                }
                continue
            }
            if name == "style" || name == "script" || name == "head" || name == "title" {
                if closing { skip = max(0, skip - 1) } else if !attributes.hasSuffix("/") { skip += 1 }
                continue
            }
            if skip > 0 { continue }
            let inList = !orderedStack.isEmpty
            if tableDepth > 0 || name == "table" {
                switch name {
                case "table":
                    if closing {
                        tableDepth = max(0, tableDepth - 1)
                        if tableDepth == 0 {
                            if let r = row, !r.isEmpty { tableRows.append(r) }
                            row = nil
                            cell = nil
                            builder.paragraph()
                            for line in markdownTable(tableRows) {
                                builder.add(line, keep: true)
                                builder.flush()
                            }
                            builder.paragraph()
                            tableRows = []
                        }
                    } else {
                        tableDepth += 1
                    }
                case "tr":
                    if let r = row, !r.isEmpty { tableRows.append(r) }
                    row = closing ? nil : []
                case "td", "th":
                    if closing {
                        if let c = cell { row = (row ?? []) + [c] }
                        cell = nil
                    } else {
                        if let c = cell { row = (row ?? []) + [c] }   // 上一格沒有關
                        cell = ""
                    }
                case "br", "p", "div", "li":
                    if cell != nil, !(cell!.hasSuffix(" ")) { cell! += " " }   // 格子裡不能換行：換成空白
                default:
                    break
                }
                continue
            }
            if md {
                var handled = true
                switch name {
                case "h1", "h2", "h3", "h4", "h5", "h6":
                    if inList { builder.newline() } else { builder.paragraph() }
                    if closing {
                        heading = 0
                    } else {
                        heading = Int(String(name.dropFirst())) ?? 2
                        builder.openMark(String(repeating: "#", count: heading) + " ")
                    }
                case "strong", "b":
                    if heading == 0 && pre == 0 { closing ? builder.closeMark("**") : builder.openMark("**") }
                case "em", "i":
                    if heading == 0 && pre == 0 { closing ? builder.closeMark("*") : builder.openMark("*") }
                case "code":
                    if pre == 0 { closing ? builder.closeMark("`") : builder.openMark("`") }
                case "hr":
                    builder.paragraph()
                    builder.add("---", keep: true)
                    builder.flush()
                    builder.paragraph()
                case "blockquote":
                    builder.paragraph()
                    builder.quote = max(0, builder.quote + (closing ? -1 : 1))
                case "pre":
                    if closing {
                        if !builder.line.isEmpty { builder.flush() }
                        builder.add("```", keep: true)
                        builder.flush()
                        pre = max(0, pre - 1)
                        builder.paragraph()
                    } else {
                        if inList { builder.newline() } else { builder.paragraph() }
                        builder.add("```", keep: true)
                        builder.flush()
                        pre += 1
                    }
                default:
                    handled = false
                }
                if handled { continue }
            }
            switch name {
            case "br":
                builder.forceBreak()
            case "pre":
                if closing { pre = max(0, pre - 1) } else { pre += 1 }
                if inList { builder.newline() } else { builder.paragraph() }
            case "ol", "ul":
                if closing {
                    if !orderedStack.isEmpty {
                        orderedStack.removeLast()
                        numberStack.removeLast()
                    }
                    builder.newline()
                    if orderedStack.isEmpty { builder.paragraph() }
                } else {
                    if inList { builder.newline() } else { builder.paragraph() }
                    orderedStack.append(name == "ol")
                    numberStack.append(startNumber(attributes))
                }
            case "li":
                if closing {
                    builder.endItem()
                } else {
                    let depth = max(orderedStack.count, 1)
                    var prefix = String(repeating: "  ", count: depth - 1)
                    if let ordered = orderedStack.last, ordered, let number = numberStack.last {
                        prefix += "\(number). "
                        numberStack[numberStack.count - 1] = number + 1
                    } else {
                        prefix += md ? "- " : "• "
                    }
                    builder.startItem(prefix)
                }
            case "p", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "table", "hr":
                if inList { builder.newline() } else { builder.paragraph() }
            case "div", "tr", "section", "article", "header", "footer", "dt", "dd":
                builder.newline()
            case "td", "th":
                if closing { builder.add("  ", keep: true) }
            default:
                break
            }
        }
        builder.flush()
        // 連續的空行併成一行，頭尾的空行拿掉
        var cleaned: [String] = []
        for raw in builder.lines {
            let text = raw.trimmingCharacters(in: Self.blank).isEmpty ? "" : raw   // 只有空白（含 nbsp、全形空白）＝空行
            if text.isEmpty, cleaned.last?.isEmpty ?? true { continue }
            cleaned.append(text)
        }
        while let last = cleaned.last, last.isEmpty { cleaned.removeLast() }
        let result = cleaned.joined(separator: "\n")
        return result.isEmpty ? nil : result
    }

    static let blank = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\u{200B}\u{FEFF}"))

    /// 貼上的文字整理空行（v12.17.14；使用者：網頁的空段落 <p>&nbsp;</p> 貼上變成空三行）：
    /// 只有空白的行當成空行、連續的空行留一行、頭尾的空行拿掉；``` 程式碼和 $$ 裡面不動
    static func tidyBlankLines(_ text: String) -> String {
        var out: [String] = []
        var fence = false
        var display = false
        for raw in text.components(separatedBy: "\n") {
            var line = raw
            if line.hasSuffix("\r") { line.removeLast() }
            let t = line.trimmingCharacters(in: blank)
            if fence || display {
                out.append(line)
            } else if t.isEmpty {
                if let last = out.last, !last.isEmpty { out.append("") }
            } else {
                out.append(line)
            }
            if t.hasPrefix("```") {
                fence.toggle()
            } else if !fence, line.components(separatedBy: "$$").count % 2 == 0 {
                display.toggle()
            }
        }
        while let last = out.last, last.trimmingCharacters(in: blank).isEmpty { out.removeLast() }
        return out.joined(separator: "\n")
    }

    /// 貼上的文字要不要打開 Markdown 排版：有表格、# 標題、**粗體**、分隔線、引言、程式碼區塊
    static func wantsMarkdown(_ text: String) -> Bool {
        if hasMarkdownTable(text) { return true }
        for l in text.components(separatedBy: "\n") {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.range(of: #"^#{1,6} \S"#, options: .regularExpression) != nil { return true }
            if t == "---" || t.hasPrefix("```") || t.hasPrefix("> ") { return true }
        }
        return text.range(of: #"\*\*[^*\n]+\*\*"#, options: .regularExpression) != nil
    }

    /// 收好的表格 → Markdown 表格：第一列當標題，下面一列 | --- |；格子裡的 | 換成全形
    static func markdownTable(_ rows: [[String]]) -> [String] {
        let clean = rows.map { r in
            r.map { c -> String in
                let t = c.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "|", with: "｜")
                return t.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            }
        }.filter { !$0.isEmpty }
        guard let width = clean.map({ $0.count }).max(), width > 0 else { return [] }
        func line(_ r: [String]) -> String {
            let padded = r + Array(repeating: "", count: width - r.count)
            return "| " + padded.joined(separator: " | ") + " |"
        }
        var out = [line(clean[0]), "|" + Array(repeating: " --- |", count: width).joined()]
        for r in clean.dropFirst() { out.append(line(r)) }
        return out
    }

    /// 文字裡有沒有 Markdown 表格（一行 | 開頭，下一行是 | --- |）：有的話貼成 Markdown 方塊才排得出表格
    static func hasMarkdownTable(_ text: String) -> Bool {
        let lines = text.components(separatedBy: "\n")
        guard lines.count >= 2 else { return false }
        for k in 0 ..< lines.count - 1 {
            let a = lines[k].trimmingCharacters(in: .whitespaces)
            let b = lines[k + 1].trimmingCharacters(in: .whitespaces)
            guard a.hasPrefix("|"), b.contains("---") else { continue }
            if b.allSatisfy({ "|-: ".contains($0) }) { return true }
        }
        return false
    }

    /// <ol start="3"> 的 3；沒寫就是 1
    private static func startNumber(_ attributes: String) -> Int {
        guard let range = attributes.range(of: "start=") else { return 1 }
        var digits = ""
        for ch in attributes[range.upperBound...] {
            if ch == "\"" || ch == "'" {
                if digits.isEmpty { continue }
                break
            }
            if ch.isNumber { digits.append(ch) } else { break }
        }
        return Int(digits) ?? 1
    }

    /// &amp; &lt; &nbsp; &#8226; 這類寫法換回原本的字
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        var rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            out.append(contentsOf: rest[..<amp])
            let after = rest[amp...]
            if let semi = after.firstIndex(of: ";"), after.distance(from: after.startIndex, to: semi) <= 10 {
                let name = String(after[after.index(after: after.startIndex)..<semi])
                if let decoded = entity(name) {
                    out.append(decoded)
                    rest = after[after.index(after: semi)...]
                    continue
                }
            }
            out.append("&")
            rest = after.dropFirst()
        }
        out.append(contentsOf: rest)
        return out
    }

    private static func entity(_ name: String) -> String? {
        switch name {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "nbsp": return " "
        default: break
        }
        var code: UInt32?
        if name.hasPrefix("#x") || name.hasPrefix("#X") {
            code = UInt32(String(name.dropFirst(2)), radix: 16)
        } else if name.hasPrefix("#") {
            code = UInt32(String(name.dropFirst()))
        }
        if let value = code, let scalar = Unicode.Scalar(value) { return String(Character(scalar)) }
        return nil
    }
}

/// 頁面上的一個文字方塊（用 UITextView 顯示；選取時可以用 Apple Pencil 直接寫字，iPad 會轉成文字）
final class TextBoxView: UIView, UITextViewDelegate {
    private(set) var box: TextBox
    /// 貼上有表格時打開 Markdown 排版（v12.17.10；PasteTextView 呼叫）
    /// 空的方塊整段貼進來的用寬鬆的排版（v12.17.77）；本來就有字的照舊，不要改到原本的樣子
    func pastedMarkdown() {
        if currentText.isEmpty { box.airy = true }
        if !box.isMarkdown { box.markdown = true }
    }
    /// 貼進來的很長：排好後固定高度、在裡面滑（v12.17.74）
    func pastedLong(_ text: String) { TallPaste.mark(&box, pasted: text, k: sizeFactor, fresh: currentText.isEmpty) }
    /// 底的顏色（v12.17.78；NotePageView 給，跟著那一頁的紙）
    var plate: ((TextBox) -> UIColor?)?
    /// 剛貼上的真的變成在裡面滑了：套長方塊的預設（NotebookView.adoptTallStyle）
    var onTall: (() -> Void)?
    /// 這一頁跟 A4 比放大幾倍（NotePageView 設）
    var sizeFactor: CGFloat = 1
    let pageID: UUID
    private let pageWidth: CGFloat
    var wrapWidth: CGFloat?                          // 自動換行以多寬的頁面為準（白板用；沒設定就是頁寬）
    private var wrapPage: CGFloat { wrapWidth ?? pageWidth }
    private let pageHeight: CGFloat
    /// 輸入框（貼上時會把條列的「1.」「•」補回來，v12.1）。v12.17.66：用到才建——白板上 800 多個方塊，
    /// 大部分顯示的是排好的圖或根本在畫面外，以前每個都建一個 UITextView，打開白板要卡好幾秒
    private var madeTextView: PasteTextView?
    var textView: PasteTextView {
        if let v = madeTextView { return v }
        let v = PasteTextView()
        v.backgroundColor = .clear
        v.isScrollEnabled = false
        v.textContainer.lineFragmentPadding = 0
        v.text = box.text
        v.overrideUserInterfaceStyle = .light
        v.delegate = self
        madeTextView = v
        insertSubview(v, belowSubview: placeholder)
        pencilOnlyTextGestures()
        return v
    }
    /// 正在輸入（不會為了問這件事就把輸入框建出來）
    var isTyping: Bool { madeTextView?.isFirstResponder ?? false }
    /// 直接用輸入框顯示的（沒有數學式、不是 Markdown）：畫面上每一行之間的縫（v12.17.78，割刀）。y 是這個方塊裡的高度
    func plainGaps() -> [(y: CGFloat, end: Int, next: Int)] {
        guard let v = madeTextView, !v.isHidden, mathView.isHidden else { return [] }
        let ns = v.text as NSString
        let lm = v.layoutManager
        lm.ensureLayout(for: v.textContainer)
        var rows: [(top: CGFloat, bottom: CGFloat, from: Int, to: Int)] = []
        lm.enumerateLineFragments(forGlyphRange: lm.glyphRange(for: v.textContainer)) { _, used, _, glyphs, _ in
            let r = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let s = ns.substring(with: r) as NSString
            let first = s.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted)
            guard first.location != NSNotFound else { return }          // 空的行
            let last = s.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted, options: .backwards)
            rows.append((used.minY, used.maxY, r.location + first.location, r.location + last.location + last.length))
        }
        return zip(rows, rows.dropFirst()).map { a, b in
            (v.convert(CGPoint(x: 0, y: (a.bottom + b.top) / 2 + v.textContainerInset.top), to: self).y, a.to, b.from)
        }
    }

    /// 現在的字（輸入框還沒建就是資料裡的）
    private var currentText: String { madeTextView?.text ?? box.text }
    private let placeholder = UILabel()
    private let mathView = UIImageView()             // 數學式排好的樣子（不在編輯時）
    private var mathPending: String?                 // 正在等排版的那一份
    private var mathTries = 0                        // 排版失敗後自己重試了幾次
    /// 有數學式但畫面上還是原文（還沒排好或排版失敗）：大小不準（v12.17.1，Claude 量實際大小用）
    var mathNotShown: Bool { MathRenderer.needsRender(box) && mathView.isHidden }
    /// 在畫面外、只粗估大小（v12.17.66；Claude 量實際大小時不能用這個）
    private(set) var laidDistant = false
    /// 離畫面很遠（NotePageView 設）：不建輸入框、不載入排好的圖；整個先藏起來
    var distant = false { didSet { conceal(distant) } }
    /// 看不到的方塊，畫面系統每一格還是要一層一層走過（八百多個方塊就是七、八千層；v12.17.85）。
    /// 用 alpha：isHidden 是心智圖收起分支、拖區塊在用的
    private var concealed = false
    func conceal(_ on: Bool) {
        let want = on && NotePageView.hideFar && !isActive
        guard want != concealed else { return }
        concealed = want
        alpha = want ? 0 : 1
    }
    /// 排好的圖在方塊裡的位置（沒有用排好的圖就 nil；割刀用來對準高度，v12.17.13）
    /// 自動測試：畫面上這張數學式圖佔多少位元組
    var hasTextView: Bool { madeTextView != nil }
    /// 整張解開要多少記憶體（以前每個方塊都這樣留著）
    var fullMathBytes: Int {
        guard MathRenderer.needsRender(box),
              let px = MathRenderer.shared.pixelSize(MathRenderer.key(MathRenderer.request(for: box, pageWidth: wrapPage))) else { return 0 }
        return Int(px.width * px.height) * 4
    }
    var shownMathBytes: Int {
        guard !mathView.isHidden, let cg = mathView.image?.cgImage else { return 0 }
        return cg.bytesPerRow * cg.height
    }
    var renderedFrame: CGRect? { mathView.isHidden ? nil : convert(mathView.frame, from: mathView.superview) }
    private var scale: CGFloat = 1
    var onChange: (() -> Void)?
    var onEditingChanged: (() -> Void)?
    // 外框樣式、連線（v12.13.0；TextLinks.swift）
    private let styleLayer = CAShapeLayer()          // 外框（填滿或只有線）
    private let bandLayer = CAShapeLayer()           // 「上面一條」
    private let greekLayer = CAShapeLayer()          // 字太小時代替字的灰條（v12.17.8）
    private var lastHeight: (key: String, h: CGFloat)?   // 上一次真的排版出來的高度（頁面座標）：灰條時沿用，不用再排版
    /// 畫面上的字小於這個（點）就畫灰條、不排版（v12.17.8，照 Heptabase：縮小時看不清楚的字不要真的畫）
    static let greekBelow: CGFloat = 5.5
    /// v12.17.43：有排好的圖時不排底下的 UITextView（自動測試會關掉比較快慢）
    static var fastLayout = true
    private var dots: [UIView] = []                  // 四邊的點：0 上、1 右、2 下、3 左；往外拉＝連到另一個文字方塊
    var onLink: ((Int, UIGestureRecognizer.State, CGPoint) -> Void)?   // 哪一邊、手勢的狀態、手指在頁面視圖上的位置
    var onRelayout: (() -> Void)?                    // 位置、大小變了（連線要跟著重畫）
    var linked = false {                             // 有連線接著它：空的也留著、顯示「輸入文字」
        didSet { if linked != oldValue { refreshPlaceholder() } }
    }
    /// 外框的範圍（這個視圖自己的座標）：有樣式的比文字大一圈；沒有樣式就是文字的範圍
    private(set) var frameRect = CGRect.zero
    /// 外框的範圍（頁面座標）：連線接在它四邊的中點
    var linkRect: CGRect {
        let s = max(laidScale, 0.0001)                   // v12.17.43：畫面外先用縮放的樣子時，框還是上次排版的大小
        return CGRect(x: box.x + (frameRect.minX - contentRect.minX) / s, y: box.y + (frameRect.minY - contentRect.minY) / s,
                      width: frameRect.width / s, height: frameRect.height / s)
    }

    private func refreshPlaceholder() {
        let wanted = (isActive || box.hasPlate || linked) && box.ink == nil   // 便利貼只有手寫：不顯示「輸入文字」
        placeholder.isHidden = !wanted || !currentText.isEmpty
    }

    // MARK: 固定高度、在裡面滑（v12.17.74；BoxReel.swift）

    private(set) var reel: BoxReel?
    private let thumb = CALayer()                    // 右邊那一條：看到哪裡了
    /// 全部內容多高（頁面座標，含留白）
    private(set) var fullHeight: CGFloat = 0
    /// 現在只顯示一段（可以滑）
    var isReeled: Bool { box.window(fullHeight) != nil }
    /// 點過一下，手指在裡面滑（v12.17.76）；沒點過的時候手指照樣捲白板
    private(set) var isReeling = false
    /// 點一下可以開始滑：固定高度、圖排好了；跳轉、網址捷徑點一下是打開
    var canReel: Bool { reel != nil && !isActive && box.jump == nil && box.url == nil }

    func setReeling(_ on: Bool) {
        guard isReeling != on, !on || canReel else { return }
        isReeling = on
        reel?.isUserInteractionEnabled = on
        refreshTouch()
        drawBorder(max(laidScale, 0.0001))
        layoutThumb()
    }

    /// 選取的藍框、在裡面滑的亮框（有外框樣式的，框在外框的外面一點）
    private func drawBorder(_ s: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if isActive || isReeling {
            borderLayer.path = !box.hasPlate
                ? UIBezierPath(roundedRect: contentRect, cornerRadius: 4).cgPath
                : TextBoxStyle.path(frameRect.insetBy(dx: -3, dy: -3), shape: box.shape ?? 1, scale: s).cgPath
        } else {
            borderLayer.path = nil
        }
        let sliding = isReeling && !isActive
        borderLayer.lineWidth = sliding ? 3 : 1.5
        borderLayer.strokeColor = (sliding ? UIColor.systemTeal : box.isLocked ? UIColor.systemOrange : UIColor.systemBlue).cgColor   // 固定：橘色虛線
        borderLayer.lineDashPattern = box.isLocked && !sliding ? [6, 4] : nil
        CATransaction.commit()
    }

    /// 每個方塊滑到哪裡（頁面座標）：畫面重建之後還在原本的地方，不存檔
    private static var spots: [UUID: CGFloat] = [:]

    /// on：看得到的那一段放進捲動視圖；full：全部多高（畫面上的點）
    private func layoutReel(_ on: Bool, full: CGFloat, scale s: CGFloat) {
        guard on else {
            isReeling = false
            if let r = reel {
                reel = nil
                insertSubview(mathView, belowSubview: r)
                r.removeFromSuperview()
                thumb.removeFromSuperlayer()
            }
            return
        }
        let r: BoxReel
        if let made = reel {
            r = made
        } else {
            r = BoxReel(frame: contentRect)
            insertSubview(r, aboveSubview: mathView)
            r.addSubview(mathView)
            thumb.cornerCurve = .continuous
            layer.addSublayer(thumb)
            reel = r
        }
        r.delegate = nil
        r.isUserInteractionEnabled = isReeling               // 點過一下才在裡面滑；選取中：拖是移動方塊
        if r.frame != contentRect { r.frame = contentRect }
        let size = CGSize(width: contentRect.width, height: full)
        if r.contentSize != size { r.contentSize = size }
        let y = min(max((Self.spots[box.id] ?? 0) * s, 0), max(full - contentRect.height, 0))
        if abs(r.contentOffset.y - y) > 0.5 { r.contentOffset = CGPoint(x: 0, y: y) }
        r.delegate = self
        layoutThumb()
    }

    private func layoutThumb() {
        guard let r = reel, r.contentSize.height > 0 else { return }
        let s = max(laidScale, 0.0001)
        let w = max((isReeling ? 5 : 3.5) * s, isReeling ? 4 : 2), gap = 5 * s
        let track = max(contentRect.height - gap * 2, 1)
        let long = min(max(track * r.bounds.height / r.contentSize.height, 16), track)
        let far = max(r.contentSize.height - r.bounds.height, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        thumb.backgroundColor = (isReeling ? UIColor.systemTeal : box.color.withAlphaComponent(0.38)).cgColor
        thumb.cornerRadius = w / 2
        thumb.frame = CGRect(x: contentRect.maxX - w - 0.5 * s, y: contentRect.minY + gap + (track - long) * min(max(r.contentOffset.y / far, 0), 1),
                             width: w, height: long)
        CATransaction.commit()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === reel else { return }            // 便利貼的畫布、輸入框也會叫這個
        if scrollView.isDragging || scrollView.isDecelerating { reel?.slidAt = CACurrentMediaTime() }
        Self.spots[box.id] = scrollView.contentOffset.y / max(laidScale, 0.0001)
        layoutThumb()
    }

    // 卡頓紀錄：這段時間是在方塊裡滑（v12.17.76）
    private static let slidingName = "方塊裡滑"
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard scrollView === reel, PerfLog.activity != Self.slidingName else { return }
        PerfLog.before = PerfLog.activity
        PerfLog.activity = Self.slidingName
    }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if scrollView === reel, !decelerate { slideEnded() }
    }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        if scrollView === reel { slideEnded() }
    }
    private func slideEnded() {
        if PerfLog.activity == Self.slidingName { PerfLog.activity = PerfLog.before }
    }

    /// 自動測試：滑到哪裡（0 最上面、1 最下面）
    func testReel(to f: CGFloat) {
        guard let r = reel else { return }
        r.contentOffset = CGPoint(x: 0, y: max(r.contentSize.height - r.bounds.height, 0) * f)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let r = reel, !isActive, !isTyping else { return super.hitTest(point, with: event) }
        // 點過一下：只有手指在裡面滑；Pencil 照常寫在頁面上
        guard isReeling, !isHidden, contentRect.contains(point),
              event?.allTouches?.contains(where: { $0.type == .pencil }) != true else { return nil }
        BoxReel.touched = r
        return r
    }

    private func refreshTouch() {
        // 便利貼（v12.15.12）：沒選取也要收 Pencil（寫在便利貼上的字跟著便利貼走）；手指的點擊照常往上交給筆記本
        isUserInteractionEnabled = isActive || (box.sticky == true && !box.isFolded) || isReeling
    }

    static let insetX: CGFloat = 4      // 留白（頁面座標）

    /// 自動寬度最寬到多寬（頁面座標）：整頁扣掉左右留白，跟方塊在哪裡無關
    static let fixedWidthLimit: CGFloat = 4000          // 拖出來的寬度最多多寬（白板）

    static func maxTextWidth(pageWidth: CGFloat) -> CGFloat {
        max(pageWidth - 16 - insetX * 2, 20)
    }
    static let insetY: CGFloat = 3

    /// 底線、螢光筆（v12.17.5／12.17.6）：整段字套上；之後打的字也照這個。Markdown 方塊的畫記只畫在標題上（排好的圖裡），這裡不畫
    private func applyUnderline(_ box: TextBox) {
        let attrs = box.isMarkdown ? [:] : UnderlineMark.attributes(box)
        var typing = textView.typingAttributes
        for k in UnderlineMark.keys { typing[k] = attrs[k] }
        textView.typingAttributes = typing
        let text = textView.attributedText ?? NSAttributedString()
        guard text.length > 0 else { return }
        let current = text.attributes(at: 0, effectiveRange: nil)
        let same = UnderlineMark.keys.allSatisfy { k in
            String(describing: current[k] ?? "-") == String(describing: attrs[k] ?? "-")
        }
        guard !same else { return }
        let selection = textView.selectedRange
        let m = NSMutableAttributedString(attributedString: text)
        let all = NSRange(location: 0, length: m.length)
        for k in UnderlineMark.keys {
            if let v = attrs[k] { m.addAttribute(k, value: v, range: all) } else { m.removeAttribute(k, range: all) }
        }
        textView.attributedText = m
        textView.selectedRange = selection
    }

    /// 灰條（v12.17.8）：每一行一條圓角條，長度照那一行大概的字數；最後一行短一點
    static func greekBars(in rect: CGRect, inset: CGPoint, box: TextBox, scale s: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let lineH = max(box.fontSize * s * 1.4, 0.5)
        let barH = max(box.fontSize * s * 0.55, 0.5)
        let usable = max(rect.width - inset.x * 2, 1)
        let rows = max(1, Int(((rect.height - inset.y * 2) / lineH).rounded()))
        // 每一段（換行分開）大概多寬：中日文一個字約 1 個字高，英數約 0.55 個
        var widths: [CGFloat] = []
        for para in box.text.components(separatedBy: "\n") {
            var w: CGFloat = 0
            for ch in para.unicodeScalars { w += ch.value > 0x2E80 ? 1 : 0.55 }
            w *= box.fontSize * s
            if w <= usable { widths.append(max(w, usable * 0.15)) } else {
                var rest = w
                while rest > usable { widths.append(usable); rest -= usable }
                widths.append(max(rest, usable * 0.15))
            }
        }
        for i in 0 ..< rows {
            let w = i < widths.count ? widths[i] : usable * 0.6
            let y = rect.minY + inset.y + CGFloat(i) * lineH + (lineH - barH) / 2
            let bar = CGRect(x: rect.minX + inset.x, y: y, width: min(w, usable), height: barH)
            path.addRoundedRect(in: bar, cornerWidth: barH / 2, cornerHeight: barH / 2)
        }
        return path
    }

    static func font(for box: TextBox, scale: CGFloat) -> UIFont {
        let size = max(box.fontSize * scale, 1)
        return box.bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size)
    }

    static func alignment(_ a: Int) -> NSTextAlignment {
        switch a {
        case 1: return .center
        case 2: return .right
        default: return .left
        }
    }

    init(box: TextBox, pageID: UUID, pageWidth: CGFloat, pageHeight: CGFloat) {
        self.box = box
        self.pageID = pageID
        self.pageWidth = pageWidth
        self.pageHeight = pageHeight
        super.init(frame: .zero)
        placeholder.text = Self.emptyHint
        placeholder.textColor = UIColor.systemGray
        placeholder.isUserInteractionEnabled = false
        addSubview(placeholder)
        mathView.isUserInteractionEnabled = false
        mathView.contentMode = .scaleToFill
        mathView.isHidden = true
        addSubview(mathView)
        zoneLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.05).cgColor
        zoneLayer.strokeColor = nil
        layer.insertSublayer(zoneLayer, at: 0)
        styleLayer.lineJoin = .round
        layer.insertSublayer(styleLayer, at: 1)                    // 在字的下面
        bandLayer.strokeColor = nil
        layer.insertSublayer(bandLayer, at: 2)
        greekLayer.strokeColor = nil
        layer.addSublayer(greekLayer)
        borderLayer.fillColor = nil
        borderLayer.strokeColor = UIColor.systemBlue.cgColor
        borderLayer.lineWidth = 1.5
        layer.addSublayer(borderLayer)
        // v12.17.66：這裡不排版（以前會先用錯的寬度排一次：白板的換行寬度這時候還沒設，數學式也多排一份用不到的）。
        // 加到頁面上之後 apply(scale:) 才排
        isUserInteractionEnabled = box.sticky == true && !box.isFolded
        refreshPlaceholder()
    }

    private let zoneLayer = CAShapeLayer()       // 輸入中：整頁淡淡上色
    private let foldIcon = UIImageView()         // 收起來的便利貼（v12.15.11）：只剩一個小圖示
    private(set) var isActive = false            // 選取中（以前用 isUserInteractionEnabled 判斷；便利貼沒選取也要收 Pencil）
    // 便利貼的手寫（v12.15.12，使用者：便利貼要能手寫也能打字）：便利貼自己一張小畫布，座標是便利貼左上角起算的頁面座標
    private(set) var inkCanvas: PKCanvasView?
    private var inkSilent = false
    private var inkBottom: CGFloat = 0           // 手寫最下面到哪（頁面座標）：便利貼至少這麼高
    var onInk: ((Data) -> Void)?
    var inkTool: PKTool = PKInkingTool(.pen, color: .black, width: 2) {
        didSet { inkCanvas?.tool = inkTool }
    }
    var inkEnabled = true {
        didSet { inkCanvas?.drawingGestureRecognizer.isEnabled = inkEnabled }
    }
    /// 新的便利貼至少多高（頁面座標）：留地方手寫
    static let stickyMinHeight: CGFloat = 90
    /// 收起來的便利貼在頁面上多大（頁面座標）
    static let foldedSide: CGFloat = 30
    static let handleTag = 777
    private var handles: [UIView] = []           // 四個角：0 左上、1 右上、2 右下、3 左下
    private var resizeStart: TextBox?
    private let handleYield = ScrollYield()
    var onResize: ((CGFloat, CGFloat, Bool) -> Void)?  // 拖角時：新的 x、新的寬度（頁面座標）、拖的是右邊嗎
    var onResizeEnd: (() -> Void)?
    var onResizeHeight: ((CGFloat) -> Void)?           // 固定高度的（v12.17.74）：拖下面的角時新的高度（頁面座標）
    private var resizeHeight: CGFloat?                 // 開始拖的時候多高；nil＝沒有固定高度
    private var resizeAxis = 0                         // 0 還沒決定、1 只改寬、2 只改高、3 都改

    private func makeHandles() {
        guard handles.isEmpty else { return }
        for i in 0..<4 {
            let h = UIView(frame: CGRect(x: 0, y: 0, width: 22, height: 22))
            h.tag = Self.handleTag
            h.backgroundColor = .white
            h.layer.cornerRadius = 11
            h.layer.borderColor = UIColor.systemBlue.cgColor
            h.layer.borderWidth = 2.5
            h.isHidden = true
            let pan = UIPanGestureRecognizer(target: self, action: #selector(dragHandle(_:)))
            pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            pan.delegate = handleYield
            h.addGestureRecognizer(pan)
            h.accessibilityIdentifier = "\(i)"
            addSubview(h)
            handles.append(h)
        }
    }

    private func makeDots() {
        guard dots.isEmpty else { return }
        for i in 0 ..< 4 {
            let d = UIView(frame: CGRect(x: 0, y: 0, width: 32, height: 32))     // 摸得到的範圍比看到的點大
            d.tag = Self.handleTag
            d.backgroundColor = .clear
            let dot = CALayer()
            dot.frame = CGRect(x: 9.5, y: 9.5, width: 13, height: 13)
            dot.cornerRadius = 6.5
            dot.backgroundColor = UIColor(white: 0.62, alpha: 1).cgColor
            dot.borderColor = UIColor(white: 1, alpha: 0.85).cgColor
            dot.borderWidth = 1
            d.layer.addSublayer(dot)
            d.isHidden = true
            let pan = UIPanGestureRecognizer(target: self, action: #selector(dragDot(_:)))
            pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            pan.delegate = handleYield
            d.addGestureRecognizer(pan)
            d.accessibilityIdentifier = "\(i)"
            addSubview(d)
            dots.append(d)
        }
    }

    /// 從四邊的點往外拉：交給 NotebookView（畫預覽的線；放開時多一個文字方塊，或連到已經有的那一個）
    @objc private func dragDot(_ g: UIPanGestureRecognizer) {
        guard let d = g.view, let i = Int(d.accessibilityIdentifier ?? ""), let sv = superview else { return }
        onLink?(i, g.state, g.location(in: sv))
    }

    /// 拖右邊的角：右邊跟著手指（改寬度）；拖左邊的角：左邊跟著手指；字的大小不變，只改換行的位置
    @objc private func dragHandle(_ g: UIPanGestureRecognizer) {
        guard let h = g.view, let i = Int(h.accessibilityIdentifier ?? ""), let sv = superview, !box.isLocked else { return }
        let s = max(scale, 0.0001)
        switch g.state {
        case .began:
            resizeStart = box
            resizeHeight = i >= 2 ? box.window(fullHeight) : nil
            resizeAxis = resizeHeight == nil ? 1 : 0
        case .changed:
            guard let start = resizeStart else { return }
            let t = g.translation(in: sv)
            if resizeAxis == 0 {
                // 一開始往哪邊拖就只改那邊（只想調高度的時候寬度不要跟著動，字才不會一直重新換行）
                guard hypot(t.x, t.y) > 8 else { return }
                resizeAxis = abs(t.y) > abs(t.x) * 2 ? 2 : (abs(t.x) > abs(t.y) * 2 ? 1 : 3)
            }
            if resizeAxis >= 2, let h = resizeHeight {
                onResizeHeight?(min(max(h + t.y / s, 80 * sizeFactor), max(fullHeight, 80 * sizeFactor)))
                if resizeAxis == 2 { return }
            }
            let dx = t.x / s
            let minW: CGFloat = 16
            if i == 1 || i == 2 {
                onResize?(start.x, max(minW, min(start.width + dx, pageWidth - start.x - 8 - Self.insetX * 2)), true)
            } else {
                let newX = min(max(start.x + dx, 0), start.x + start.width - minW)
                onResize?(newX, start.width + (start.x - newX), false)
            }
        default:
            resizeStart = nil
            resizeHeight = nil
            onResizeEnd?()
        }
    }

    // 角在框外面一點點，也要點得到
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) { return true }
        if isActive, frameRect.contains(point) { return true }      // 有外框的：框比視圖大一圈
        if isTyping, typedTextRect().contains(point) { return true }   // v12.17.52：輸入中，字跑到框外也點得到
        if dots.contains(where: { !$0.isHidden && $0.frame.contains(point) }) { return true }
        return handles.contains { !$0.isHidden && $0.frame.insetBy(dx: -8, dy: -8).contains(point) }
    }
    /// 自動測試（editwrap）：輸入中字的範圍、方塊的範圍、最後一個字點不點得到
    func selfTestTypedOverflow() -> (text: CGRect, box: CGRect, lastHit: Bool) {
        let t = typedTextRect().insetBy(dx: 6, dy: 6)
        let end = textView.endOfDocument
        let caret = textView.caretRect(for: end)
        let p = textView.convert(CGPoint(x: caret.minX - 4, y: caret.midY), to: self)
        return (t, contentRect, point(inside: p, with: nil))
    }

    /// 輸入中實際排出來的字的範圍（這個視圖的座標）
    private func typedTextRect() -> CGRect {
        let used = textView.layoutManager.usedRect(for: textView.textContainer)
        let inset = textView.textContainerInset
        let r = used.offsetBy(dx: inset.left - textView.contentOffset.x, dy: inset.top - textView.contentOffset.y)
        return textView.convert(r, to: self).insetBy(dx: -6, dy: -6)
    }
    private let borderLayer = CAShapeLayer()     // 藍框：只框住實際的文字
    /// 實際文字的範圍（這個視圖自己的座標）；輸入中整個視圖會比它大（多了書寫區）
    private(set) var contentRect = CGRect.zero

    /// 手指只用來拖曳、點選，不在文字裡放游標（沒有鍵盤，游標用不到；也才能點書寫區退出）
    private func pencilOnlyTextGestures() {
        for g in madeTextView?.gestureRecognizers ?? [] {
            g.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 筆跡的歸屬變了：畫面上沒有差別，不用重排（v12.20.0）
    func setTie(_ tie: InkTie?) { box.tie = tie }

    func update(_ newBox: TextBox) {
        box = newBox
        if let v = madeTextView, v.text != newBox.text {
            v.text = newBox.text
            dress = nil                              // 換了字，樣子要重新套
        }
        relayout()
    }

    func apply(scale s: CGFloat) {
        scale = s
        relayout()
    }

    // MARK: 排好的圖（v12.17.66，使用者：iEM 白板一打開就 4.4 GB、閃退）
    // 以前每個方塊都自己拿著一張 4 倍解析度的圖，系統會把畫面樹上的圖全部解開（畫面外的也算）：
    // 800 多個方塊就是 4～5 GB。現在大小另外記（MathRenderer.size），圖只有畫面附近的方塊才載入，
    // 在背景照「螢幕上需要的像素」解碼（1、1/2、1/4…），離開畫面就放掉

    /// 上次套到輸入框上的樣子、排出來多高（v12.17.85）
    private struct Dress: Equatable {
        var text: String
        var scale: CGFloat, size: CGFloat
        var bold: Bool
        var rgba: [Double]
        var align: Int
        var mark: String
        var clear: Bool
    }
    private var dress: Dress?
    private var fitted: (width: CGFloat, height: CGFloat, oneLine: CGFloat?)?
    /// 自動測試會關掉比較快慢、比較排出來的樣子
    static var keepDress = true
    private static let emptyHint = "輸入文字"

    private var shownMathKey: String?                // mathView 現在這張圖是哪一段排出來的
    private var shownMathLevel = 0                   // 這張圖是原圖的 1/2^level
    private var mathKey: String?                     // 這個方塊該顯示哪一段（nil：不用排好的圖）
    private var mathLoading: (key: String, level: Int)?
    /// 縮放中：實際畫在螢幕上的倍率（跟排版時的 scale 比）
    var liveZoom: CGFloat = 1
    var mathImageMissing: Bool { mathKey != nil && !mathView.isHidden && mathView.image == nil }

    func releaseMathImage() {
        mathLoading = nil
        guard mathView.image != nil else { return }
        mathView.image = nil
        shownMathKey = nil
    }

    /// 載入這個方塊的圖（已經有夠清楚的就不動）
    func loadMathImage() {
        guard let k = mathKey, !mathView.isHidden, mathView.bounds.width > 0,
              let px = MathRenderer.shared.pixelSize(k) else { return }
        let shown = mathView.bounds.width * max(liveZoom, 0.0001) * UIScreen.main.scale
        let level = MathRenderer.level(needed: shown, full: px.width)
        if shownMathKey == k, mathView.image != nil, shownMathLevel == level { return }
        if let l = mathLoading, l.key == k, l.level == level { return }
        if let fresh = MathRenderer.shared.freshImage(k), shownMathKey != k,    // 剛排好的：先直接用，不要閃一下
           max(px.width, px.height) <= MathRenderer.safePixels {                // 太大張的顯示卡不收，走下面縮小
            showMath(fresh, key: k, level: 0)
            if level == 0 { return }
        }
        mathLoading = (k, level)
        MathRenderer.shared.load(k, level: level) { [weak self] image in
            guard let self = self, let l = self.mathLoading, l.key == k, l.level == level else { return }
            self.mathLoading = nil
            guard self.mathKey == k else { return }
            if let image = image {
                self.showMath(image, key: k, level: level)
            } else {
                MathRenderer.shared.discard(k)           // 快取檔不見了：重排一次
                self.relayout()
            }
        }
    }

    private func showMath(_ image: UIImage, key: String, level: Int) {
        mathView.image = image
        shownMathKey = key
        shownMathLevel = level
        if greekLayer.path != nil, !laidGreek {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            greekLayer.path = nil
            CATransaction.commit()
        }
    }
    private var laidGreek = false

    /// 縮放中從畫面外進來、字又小到看不清楚的：先畫灰條（不建輸入框、不讀圖）
    func showBarsWhilePinching() {
        guard greekLayer.path == nil, mathView.image == nil else { return }
        let s = max(laidScale, 0.0001)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        greekLayer.path = Self.greekBars(in: contentRect, inset: CGPoint(x: Self.insetX * s, y: Self.insetY * s), box: box, scale: s)
        greekLayer.fillColor = box.color.withAlphaComponent(0.38).cgColor
        CATransaction.commit()
    }

    /// 上次真的排版時的縮放（v12.17.43）
    private var laidScale: CGFloat = 1
    /// 自動測試（textsame）：這個方塊是在哪一種狀態、哪個大小排的
    var testState: String { String(format: "%@%@%@@%.5f", distant ? "遠" : "近", laidDistant ? "估" : "排", staleScale ? "縮" : "", laidScale) }
    /// 縮放換了、但還沒重排（畫面外的方塊先整個縮放，進到畫面附近才重排）
    private(set) var staleScale = false
    private var laidOnce = false

    /// 頁面座標的大概範圍（照上次排版的大小）
    var approxPageRect: CGRect {
        let k = max(laidScale, 0.0001)
        return CGRect(x: box.x, y: box.y, width: max(bounds.width / k, 20), height: max(bounds.height / k, 20))
    }

    /// v12.17.43（使用者：iEM 白板 800 多個方塊，縮放變卡）：離畫面很遠的方塊不重排，整個視圖照比例縮放、移到新位置；
    /// 選取中、輸入中、還沒排過的照常排
    func applyQuick(scale s: CGFloat) {
        guard laidOnce, !isTyping, !isActive, laidScale > 0 else {
            apply(scale: s)
            return
        }
        scale = s
        let k = s / laidScale
        transform = abs(k - 1) < 0.0001 ? .identity : CGAffineTransform(scaleX: k, y: k)
        center = CGPoint(x: box.x * s + bounds.width * k / 2, y: box.y * s + bounds.height * k / 2)
        staleScale = abs(k - 1) >= 0.0001
    }

    /// 選取中：藍框、可以點進去編輯或用 Pencil 寫；沒選取：不攔觸控（Pencil 照常在上面畫）
    func setActive(_ on: Bool) {
        isActive = on
        if on { isReeling = false }
        refreshTouch()
        refreshPlaceholder()
        pencilOnlyTextGestures()
        PerfLog.measure("選取方塊") { relayout() }
    }

    static private(set) var arranging = false            // 正在排版：框和輸入區還沒擺好（看 PageRowView.scrollRectToVisible；v12.17.87）
    static var scrollLater = false                       // 排版中系統想把游標捲進畫面

    /// 游標真的在畫面外（一直往右打字）才左右捲過去。等這一輪做完再看：剛點進去的時候游標還沒移到手指點的地方
    private func revealCaret() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let tv = self.madeTextView, tv.isFirstResponder, let end = tv.selectedTextRange?.end else { return }
            var v = self.superview
            while let now = v, !(now is PageRowView) { v = now.superview }
            let caret = tv.caretRect(for: end)
            guard let row = v as? PageRowView, !caret.isNull, !caret.isInfinite else { return }
            row.scrollRectToVisible(row.convert(caret, from: tv).insetBy(dx: -12, dy: 0), animated: false)
        }
    }

    private func relayout() {
        let outerPass = Self.arranging
        Self.arranging = true
        defer {
            Self.arranging = outerPass
            if !outerPass, Self.scrollLater {
                Self.scrollLater = false
                revealCaret()
            }
        }
        let s = max(scale, 0.0001)
        if transform != .identity { transform = .identity }   // 畫面外先縮放過（applyQuick）：先還原再排
        laidScale = s
        staleScale = false
        laidOnce = true
        // 便利貼收起來（v12.15.11）：只畫一個小小的便利貼圖示，點一下展開
        let foldedNow = box.isFolded && !isTyping
        madeTextView?.isHidden = foldedNow
        foldIcon.isHidden = !foldedNow
        inkCanvas?.isHidden = foldedNow
        if foldedNow {
            layoutReel(false, full: 0, scale: s)
            layoutFolded(s)
            return
        }
        let font = Self.font(for: box, scale: s)
        // 實際文字的大小
        let editing = isTyping
        // 畫面外（v12.17.66）：大小用排好的圖的大小、上次量的或粗估的，不建輸入框、不載入圖；進到附近再真的排
        let far = distant && !editing && !isActive && box.sticky != true
        laidDistant = far
        // 字小到看不清楚（縮得很小的白板）：畫灰條，不排版、不排數學式（v12.17.8）
        let greek = !editing && !isActive && box.sticky != true && box.fontSize * s < Self.greekBelow
        laidGreek = greek
        // 數學式：不在編輯時，有排好的圖片就用圖片的大小
        var mathSize: CGSize?
        var newMathKey: String?
        // Markdown 方塊也用排好的圖（v12.9）；螢光筆也是（v12.17.6）
        if !greek && !editing && (MathRenderer.needsRender(box) || MathRenderer.containsMath(currentText)) {
            let request = MathRenderer.request(for: box, pageWidth: wrapPage)
            let k = MathRenderer.key(request)
            if let size = MathRenderer.shared.size(request, key: k) {
                mathSize = size
                newMathKey = k
            } else if !far {
                if mathPending != k {
                    mathPending = k
                    MathRenderer.shared.render(request) { [weak self] image in
                        guard let self = self, self.mathPending == k else { return }
                        self.mathPending = nil
                        if image != nil {
                            self.mathTries = 0
                            self.relayout()
                        } else if self.mathTries < 3 {
                            // v12.17.66：排版失敗（網頁卡住、逾時）以前要等下次動到這個方塊才會再排，畫面一直是原始的 $…$ →
                            // 過 31 秒（render 失敗 30 秒內不重試）自己再試，最多 3 次
                            self.mathTries += 1
                            DispatchQueue.main.asyncAfter(deadline: .now() + 31) { [weak self] in
                                guard let self = self, self.mathNotShown, !self.distant, !self.isTyping else { return }
                                self.relayout()
                            }
                        }
                    }
                }
            }
        }
        mathKey = newMathKey
        // 灰條時：有排好的圖就照它的大小（不然原始的 LaTeX 比排好的長很多，框會變太高）
        var barSize: CGSize?
        if greek, MathRenderer.needsRender(box) {
            barSize = MathRenderer.shared.size(MathRenderer.request(for: box, pageWidth: wrapPage))
        }
        // v12.17.43（使用者：iEM 白板東西多了變卡）：畫面上是排好的圖、沒選取也沒在輸入 → 底下的 UITextView 看不到，
        // 不換字型、不量字（以前 800 多個方塊每次縮放都把 18 萬字重排一次）；選取或輸入時再照常排
        let skipText = far || greek || (Self.fastLayout && mathSize != nil && !editing && !isActive && box.sticky != true)
        if skipText { madeTextView?.isHidden = true } else { textView.isHidden = false }
        // v12.17.85：字、字級、顏色都跟上次套的一樣就不要再設——每設一次，系統就把整段重排、重畫一次
        // （拖方塊時每動一格都會來這裡；270 個字排一次要 2～3 毫秒）。輸入中一律照常做
        let look = skipText || editing ? nil
            : Dress(text: currentText, scale: s, size: box.fontSize, bold: box.bold, rgba: box.rgba, align: box.align,
                    mark: box.isMarkdown ? "" : UnderlineMark.css(box), clear: mathSize != nil)
        let dressed = look != nil && Self.keepDress && dress == look
        if !skipText && !dressed {
            textView.font = font
            textView.textColor = box.color
            textView.textAlignment = Self.alignment(box.align)
            applyUnderline(box)
            dress = look
            fitted = nil
        }
        placeholder.font = font
        // 寬度依內容自動決定；最寬是整頁的寬度（v11.30 起跟位置無關：移動時不會重新換行、越拉越長）
        let maxWidth = Self.maxTextWidth(pageWidth: wrapPage)
        var measuredCache: CGSize?
        func measured() -> CGSize {
            if let m = measuredCache { return m }
            let m = TextSizes.size(currentText.isEmpty ? Self.emptyHint : currentText, fontSize: box.fontSize, bold: box.bold,
                                   width: maxWidth, keep: !editing)
            measuredCache = m
            return m
        }
        if let fixed = box.fixedWidth {
            // 拖過角：用拖出來的寬度換行。v12.17.40（使用者：有些方塊拉不長了）：白板以前也被自動換行的 700 點卡住 →
            // 拖出來的寬度只受真正的頁寬限制（最多 4000 點）
            let fixedMax = max(maxWidth, min(Self.maxTextWidth(pageWidth: pageWidth), Self.fixedWidthLimit))
            box.width = max(16, min(fixed, fixedMax))
        } else if let size = mathSize ?? barSize {
            box.width = max(16, size.width / MathRenderer.scaleFactor)
        } else {
            box.width = min(maxWidth, ceil(measured().width) + 2)
        }
        let ix = Self.insetX * s
        let iy = Self.insetY * s
        if !skipText && !dressed { textView.textContainerInset = UIEdgeInsets(top: iy, left: ix, bottom: iy, right: ix) }
        var displayW = box.width * s
        var oneLine: CGFloat?
        // v12.17.8（使用者：本來排好的字縮小之後跑到第二行）：寬度是照 100% 量的，字變小時系統的字寬不完全照比例，
        // 一行剛好放得下的字就被擠到下一行。自動寬度、本來就是一行裝得下的方塊：照畫面上的字再量一次
        if !greek, !far, mathSize == nil, box.fixedWidth == nil, abs(s - 1) > 0.01, measured().width < maxWidth - 2 {
            if dressed, let w = fitted?.oneLine {
                oneLine = w
                displayW = max(displayW, w)
            } else {
                let shown = ((currentText.isEmpty ? Self.emptyHint : currentText) as NSString)
                    .boundingRect(with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                                  options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil)
                oneLine = ceil(shown.width) + 2
                displayW = max(displayW, ceil(shown.width) + 2)
            }
        }
        var contentW = displayW + ix * 2
        var contentH: CGFloat
        let heightKey = "\(box.text.hashValue)|\(box.width)|\(box.fontSize)|\(box.isMarkdown)|\(box.isAiry)"
        if mathSize != nil {
            contentH = 0                                       // 下面照圖的高度
        } else if greek || far {
            // 灰條、畫面外：高度用上一次真的排版的；沒有就用字粗估（不經過 UITextView，快很多）
            if let size = barSize {
                contentH = size.height / MathRenderer.scaleFactor * s + iy * 2
            } else if let last = lastHeight, last.key == heightKey {
                contentH = last.h * s
            } else {
                let est = TextSizes.size(box.text, fontSize: box.fontSize, bold: box.bold, width: max(box.width, 1)).height
                contentH = max(est, box.fontSize * 1.2) * s + iy * 2
            }
        } else {
            let fit: CGFloat
            if dressed, let last = fitted, last.width == contentW {
                fit = last.height
            } else {
                fit = textView.sizeThatFits(CGSize(width: contentW, height: .greatestFiniteMagnitude)).height
                fitted = editing ? nil : (contentW, fit, oneLine)
            }
            contentH = max(fit, font.lineHeight + iy * 2)
        }
        if box.sticky == true {
            loadInkIfNeeded()
            contentH = max(contentH, (inkBottom + 10) * s, Self.stickyMinHeight * s)   // 手寫的地方
        }
        if let size = mathSize {
            contentH = size.height / MathRenderer.scaleFactor * s + iy * 2
        }
        if !greek && !editing && (!far || mathSize != nil) { lastHeight = (heightKey, contentH / s) }
        // 固定高度、在裡面滑（v12.17.74）：方塊只有那麼高；輸入中整個展開
        let full = contentH
        fullHeight = full / s
        let window = editing ? nil : box.window(fullHeight)
        if let h = window { contentH = h * s }
        if !skipText && !dressed { textView.textColor = mathSize == nil ? box.color : .clear }
        mathView.isHidden = mathSize == nil
        if editing {
            // 輸入中：整張頁面都是書寫區，文字用留白推到方塊的位置（寫到頁面右邊才換行）。
            // 白板（v12.5）：整張白板太大，書寫區只到方塊附近（左、上多留一點，右邊到換行的寬度，往下約 900 點）
            var area = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)
            if wrapWidth != nil {
                let left = max(0, box.x - 60)
                let top = max(0, box.y - 160)
                let right = min(pageWidth, box.x + maxWidth + Self.insetX * 2 + 8)
                // v12.17.57（使用者：編輯時下面的字不見、字多的方塊不顯示）：以前固定往下 900 點，長的方塊超過的部分輸入時被切掉
                // → 照字真正需要的高度再多留 400 點
                let wrapW = max(box.fixedWidth ?? maxWidth, 40)
                let need = (textView.text as NSString).boundingRect(with: CGSize(width: wrapW, height: .greatestFiniteMagnitude),
                                                                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                                    attributes: [.font: Self.font(for: box, scale: 1)], context: nil).height
                let bottom = min(pageHeight, box.y + max(900, ceil(need) + Self.insetY * 2 + 400, (lastHeight?.h ?? 0) + 400))
                area = CGRect(x: left, y: top, width: max(right - left, 40), height: max(bottom - top, 40))
            }
            // v12.17.52（使用者：輸入中點不到框外面的字）：固定寬度的方塊以前輸入時照頁面右邊換行，
            // 原始字（LaTeX）比框寬就跑到框外、點不到 → 固定寬度照方塊自己的右邊換行
            var rightInset = (8 + Self.insetX) * s
            if box.fixedWidth != nil {
                rightInset = max(rightInset, (area.maxX - box.x) * s - contentW + ix)
            } else if !box.isMarkdownPage {
                // 自動寬度：照量寬度用的 maxWidth 換行（框和字一樣寬）
                rightInset = max(rightInset, (area.maxX - box.x - maxWidth - 2) * s - ix)
            }
            textView.textContainerInset = UIEdgeInsets(top: (box.y - area.minY) * s + iy, left: (box.x - area.minX) * s + ix,
                                                       bottom: iy, right: rightInset)
            // 框照真的排出來的字（以前照 100% 的字量，畫面上的字寬一點就多一行，最後一行掉到框外）
            if !box.isMarkdownPage {
                if textView.bounds.size != CGSize(width: area.width * s, height: area.height * s) {
                    textView.bounds.size = CGSize(width: area.width * s, height: area.height * s)
                }
                textView.layoutManager.ensureLayout(for: textView.textContainer)
                let used = textView.layoutManager.usedRect(for: textView.textContainer)
                contentW = max(contentW, ceil(used.maxX) + ix * 2 - textView.textContainer.lineFragmentPadding)
                contentH = max(contentH, ceil(used.height) + iy * 2)
            }
            // v12.14.0（使用者：基本上都用鍵盤，手寫的範圍不用那麼大）：淡藍色的書寫區（Pencil 寫了會變成字、手指點了算在方塊裡的範圍）
            // 只留方塊附近一圈；文字本身的排版還是照整塊 area 算（換行的位置不變），只是這個視圖變小了。
            // Markdown 頁那一整頁的方塊照舊（整頁都是打字的地方）
            var zone = area
            if !box.isMarkdownPage {
                // v12.15.0：預設沒有手寫區（使用者基本上都用鍵盤）：範圍就是方塊本身；設定裡「文字方塊的手寫區」打開才多一圈
                let handwriting = TextDefaults.handwriting
                let near = handwriting
                    ? CGRect(x: box.x - 14, y: box.y - 14, width: contentW / s + 14 + 70, height: contentH / s + 14 + 44)
                    : CGRect(x: box.x, y: box.y, width: contentW / s, height: contentH / s)
                if !near.intersection(area).isNull, near.width > 1, near.height > 1 { zone = near.intersection(area) }
            }
            frame = CGRect(x: zone.minX * s, y: zone.minY * s, width: zone.width * s, height: zone.height * s)
            contentRect = CGRect(x: (box.x - zone.minX) * s, y: (box.y - zone.minY) * s, width: contentW, height: contentH)
            textView.frame = CGRect(x: (area.minX - zone.minX) * s, y: (area.minY - zone.minY) * s,
                                    width: area.width * s, height: area.height * s)
        } else {
            frame = CGRect(x: box.x * s, y: box.y * s, width: contentW, height: contentH)
            contentRect = CGRect(x: 0, y: 0, width: contentW, height: contentH)
            if !skipText { textView.frame = bounds }
        }
        placeholder.frame = contentRect.inset(by: UIEdgeInsets(top: iy, left: ix, bottom: iy, right: ix))
        if let size = mathSize {
            let w = size.width / MathRenderer.scaleFactor * s
            let h = size.height / MathRenderer.scaleFactor * s
            mathView.frame = CGRect(x: contentRect.minX + ix, y: contentRect.minY + iy, width: w, height: h)
        }
        layoutReel(window != nil && mathSize != nil && !far && !greek, full: full, scale: s)
        refreshTouch()
        if far || greek || mathSize == nil {
            releaseMathImage()
        } else {
            loadMathImage()
        }
        refreshPlaceholder()
        layoutInk(s)
        // 外框樣式（v12.13.0）
        let styleShape = box.shape ?? 1
        // 排好的圖還在背景讀：先用灰條墊著（通常不到 0.1 秒）
        let bars = greek || (!far && mathSize != nil && mathView.image == nil)
        let greekPath: CGPath? = bars ? Self.greekBars(in: contentRect, inset: CGPoint(x: ix, y: iy), box: box, scale: s) : nil
        frameRect = !box.hasPlate ? contentRect : TextBoxStyle.frame(content: contentRect, shape: styleShape, scale: s)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        greekLayer.path = greekPath
        greekLayer.fillColor = box.color.withAlphaComponent(0.38).cgColor
        if let rgb = box.fill {
            let outline = TextBoxStyle.path(frameRect, shape: styleShape, scale: s).cgPath
            let tint = TextBoxStyle.color(rgb).cgColor
            let mode = box.fillMode ?? 0
            styleLayer.path = outline
            styleLayer.fillColor = mode == 0 ? tint : plate?(box)?.cgColor      // 底（v12.17.78）
            styleLayer.strokeColor = mode == 0 ? nil : tint
            styleLayer.lineWidth = max(2 * s, 1)
            if mode == 1 {
                let band = CGRect(x: frameRect.minX, y: frameRect.minY, width: frameRect.width, height: TextBoxStyle.bandHeight(s))
                bandLayer.path = outline.intersection(CGPath(rect: band, transform: nil))
                bandLayer.fillColor = tint
            } else {
                bandLayer.path = nil
            }
        } else if box.hasPlate {                                               // 沒有框、只有底
            styleLayer.path = TextBoxStyle.path(frameRect, shape: styleShape, scale: s).cgPath
            styleLayer.fillColor = plate?(box)?.cgColor
            styleLayer.strokeColor = nil
            bandLayer.path = nil
        } else {
            styleLayer.path = nil
            bandLayer.path = nil
        }
        // 淡淡上色：表示這一塊寫的都會變成文字（沒開手寫區就不上色，只有方塊本身）
        zoneLayer.path = editing && (TextDefaults.handwriting || box.isMarkdownPage) ? UIBezierPath(rect: bounds).cgPath : nil
        CATransaction.commit()
        drawBorder(s)
        // 選取（沒在輸入）時才顯示四個角
        let showHandles = isActive && !editing && !box.isLocked
        if showHandles { makeHandles() }                       // v12.17.66：選取時才建（以前每個方塊都先建 8 個控制點、8 個手勢）
        let corners = [CGPoint(x: frameRect.minX, y: frameRect.minY), CGPoint(x: frameRect.maxX, y: frameRect.minY),
                       CGPoint(x: frameRect.maxX, y: frameRect.maxY), CGPoint(x: frameRect.minX, y: frameRect.maxY)]
        for (i, h) in handles.enumerated() {
            h.isHidden = !showHandles
            h.center = corners[i]
            bringSubviewToFront(h)
        }
        // 四邊的點（v12.13.0）：選取（沒在輸入）時才有；Markdown 頁那一整頁的方塊沒有
        let showDots = showHandles && !box.isMarkdownPage
        if showDots { makeDots() }
        let out: CGFloat = 20
        let middles = [CGPoint(x: frameRect.midX, y: frameRect.minY - out), CGPoint(x: frameRect.maxX + out, y: frameRect.midY),
                       CGPoint(x: frameRect.midX, y: frameRect.maxY + out), CGPoint(x: frameRect.minX - out, y: frameRect.midY)]
        for (i, d) in dots.enumerated() {
            d.isHidden = !showDots
            d.center = middles[i]
            bringSubviewToFront(d)
        }
        onRelayout?()
        if box.tallNew == true, reel != nil {
            DispatchQueue.main.async { [weak self] in self?.onTall?() }
        }
    }

    // MARK: 便利貼的手寫

    private var loadedInk: Data?

    private func loadInkIfNeeded() {
        guard box.sticky == true else { return }
        let fresh = inkCanvas == nil
        if fresh {
            let c = QuietCanvas()
            c.backgroundColor = .clear
            c.isOpaque = false
            c.drawingPolicy = .pencilOnly
            c.overrideUserInterfaceStyle = .light
            c.isScrollEnabled = false
            c.showsVerticalScrollIndicator = false
            c.showsHorizontalScrollIndicator = false
            c.contentInsetAdjustmentBehavior = .never
            c.tool = inkTool
            c.drawingGestureRecognizer.isEnabled = inkEnabled
            c.delegate = self
            addSubview(c)
            inkCanvas = c
        }
        guard let c = inkCanvas, loadedInk != box.ink else { return }
        loadedInk = box.ink
        let drawing = box.ink.flatMap { try? PKDrawing(data: $0) } ?? PKDrawing()
        if c.drawing.dataRepresentation() != box.ink ?? Data() {
            inkSilent = true
            // 上一步（v12.17.85）：把現在這一份改成那些筆，不然再寫一筆，收回的會跑回來（看 NotePageView.putBack）
            c.drawing = fresh ? drawing : c.drawing.withStrokes(drawing.strokes)
            inkSilent = false
        }
        inkBottom = drawing.strokes.isEmpty ? 0 : drawing.bounds.maxY
    }

    private func layoutInk(_ s: CGFloat) {
        guard let c = inkCanvas else { return }
        guard box.sticky == true else {
            c.removeFromSuperview()
            inkCanvas = nil
            return
        }
        // 畫布跟頁面的畫布一樣用縮放：裡面的座標是頁面座標（從便利貼左上角算起）
        if abs(c.zoomScale - s) > 0.0001 || c.minimumZoomScale != s || c.maximumZoomScale != s {
            c.minimumZoomScale = s
            c.maximumZoomScale = s
            c.zoomScale = s
        }
        c.pinchGestureRecognizer?.isEnabled = false
        c.frame = contentRect
        c.contentSize = contentRect.size
        c.contentOffset = .zero
        bringSubviewToFront(c)
        for h in handles { bringSubviewToFront(h) }
    }

    private func layoutFolded(_ s: CGFloat) {
        let side = Self.foldedSide * s
        frame = CGRect(x: box.x * s, y: box.y * s, width: side, height: side)
        contentRect = CGRect(x: 0, y: 0, width: side, height: side)
        frameRect = contentRect
        placeholder.isHidden = true
        mathView.isHidden = true
        mathKey = nil
        laidDistant = false
        releaseMathImage()
        if foldIcon.superview == nil {
            foldIcon.contentMode = .scaleAspectFit
            foldIcon.image = UIImage(systemName: "note.text")
            foldIcon.isUserInteractionEnabled = false
            addSubview(foldIcon)
        }
        foldIcon.tintColor = UIColor(white: 0.25, alpha: 1)
        foldIcon.frame = contentRect.insetBy(dx: side * 0.18, dy: side * 0.18)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let tint = box.fill.map { TextBoxStyle.color($0) } ?? UIColor(red: 1, green: 0.9, blue: 0.45, alpha: 1)
        styleLayer.path = UIBezierPath(roundedRect: contentRect, cornerRadius: 5 * s).cgPath
        styleLayer.fillColor = tint.cgColor
        styleLayer.strokeColor = UIColor(white: 0, alpha: 0.18).cgColor
        styleLayer.lineWidth = max(1 * s, 0.5)
        bandLayer.path = nil
        zoneLayer.path = nil
        borderLayer.path = isActive
            ? UIBezierPath(roundedRect: contentRect.insetBy(dx: -3, dy: -3), cornerRadius: 7 * s).cgPath : nil
        borderLayer.lineDashPattern = nil
        borderLayer.lineWidth = 1.5
        CATransaction.commit()
        for h in handles { h.isHidden = true }
        for d in dots { d.isHidden = true }
        onRelayout?()
    }

    /// 在某個位置放游標（沒在輸入的話先進入輸入）
    func placeCursor(at p: CGPoint, from view: UIView) {
        if !isTyping { textView.becomeFirstResponder() }   // 進入輸入後版面會變，所以之後再換算位置
        let local = textView.convert(p, from: view)
        if let pos = textView.closestPosition(to: local) {
            textView.selectedTextRange = textView.textRange(from: pos, to: pos)
        }
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        pencilOnlyTextGestures()
        relayout()                                  // 展開書寫區
        onEditingChanged?()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        relayout()                                  // 收起書寫區
        onEditingChanged?()
    }

    func textViewDidChange(_ tv: UITextView) {
        pencilOnlyTextGestures()                    // 手寫轉文字後系統可能又加回手指的點擊
        box.text = tv.text
        relayout()
        onChange?()
    }
}

extension TextBoxView: PKCanvasViewDelegate {
    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !inkSilent, canvasView === inkCanvas else { return }
        let data = canvasView.drawing.strokes.isEmpty ? nil : canvasView.drawing.dataRepresentation()
        box.ink = data
        loadedInk = data
        let bottom = canvasView.drawing.strokes.isEmpty ? 0 : canvasView.drawing.bounds.maxY
        if bottom > inkBottom - 1 || bottom < inkBottom - 20 {
            inkBottom = bottom
            relayout()                              // 寫到下面：便利貼跟著變高
        } else {
            inkBottom = bottom
        }
        onInk?(data ?? Data())
    }
}

// MARK: - 文字方塊裡的數學式（v11.28）：用 KaTeX 排好，存成圖片顯示

/// 文字方塊裡有 $…$、$$…$$、\(…\)、\[…\] 時，不在編輯中就顯示 KaTeX 排好的樣子。
/// 第一次用時從網路下載 KaTeX（存在 _App資料/KaTeX，之後離線也能用）；排好的圖片存在 _App資料/數學式快取。
/// 排版在一個看不到的網頁視圖裡做（放在畫面最底層），一次排一個，排好拍成圖片。
@MainActor
/// 底線、螢光筆的畫記（v12.17.6，使用者：要像框一樣有選單選；藍色不顯眼）
/// 一般方塊：整段字；Markdown 方塊：# ～ ### 標題（沒設定過＝黃色螢光筆）
enum UnderlineMark {
    static let styleNames = ["底線", "粗底線", "雙底線", "螢光筆"]
    static let colors: [(name: String, rgb: [Double]?)] = [
        ("跟字一樣", nil), ("黃", [0.97, 0.78, 0.31]), ("橘", [0.94, 0.6, 0.29]), ("紅", [0.93, 0.4, 0.4]),
        ("綠", [0.5, 0.82, 0.42]), ("天藍", [0.451, 0.722, 1.0])
    ]
    static let headingDefault: (style: Int, rgb: [Double]?) = (3, [0.97, 0.78, 0.31])
    static let keys: [NSAttributedString.Key] = [.underlineStyle, .underlineColor, .backgroundColor]

    /// 這個方塊實際的畫記；nil＝沒有
    static func effective(_ box: TextBox) -> (style: Int, rgb: [Double]?)? {
        if box.underline == false { return nil }
        if box.underline == true { return (min(max(box.underlineStyle ?? 0, 0), 3), box.underlineRGB) }
        return box.isMarkdown ? headingDefault : nil
    }

    static func uiColor(_ rgb: [Double]?, box: TextBox, alpha: CGFloat) -> UIColor {
        let c = rgb ?? Array(box.rgba.prefix(3))
        return UIColor(red: c.count > 0 ? c[0] : 1, green: c.count > 1 ? c[1] : 1, blue: c.count > 2 ? c[2] : 1, alpha: alpha)
    }

    /// 一般方塊（畫面、匯出）用的字的屬性
    static func attributes(_ box: TextBox) -> [NSAttributedString.Key: Any] {
        guard let mark = effective(box) else { return [:] }
        // 螢光筆：平常顯示排好的圖（只塗下半截）；系統的字只會整行塗滿，而且會從圖後面透出來，所以這裡不畫
        if mark.style == 3 { return [:] }
        let style: NSUnderlineStyle = mark.style == 1 ? .thick : (mark.style == 2 ? .double : .single)
        var a: [NSAttributedString.Key: Any] = [.underlineStyle: style.rawValue]
        if mark.rgb != nil { a[.underlineColor] = uiColor(mark.rgb, box: box, alpha: 1) }
        return a
    }

    /// 排版網頁用：「樣子|CSS 顏色」；沒有畫記是空字串
    static func css(_ box: TextBox) -> String {
        guard let mark = effective(box) else { return "" }
        let c = mark.rgb ?? Array(box.rgba.prefix(3))
        let r = Int(((c.count > 0 ? c[0] : 1) * 255).rounded())
        let g = Int(((c.count > 1 ? c[1] : 1) * 255).rounded())
        let b = Int(((c.count > 2 ? c[2] : 1) * 255).rounded())
        let alpha = mark.style == 3 ? 0.62 : 1              // 0.45 在深色紙上看起來是暗暗的橄欖色
        return "\(mark.style)|rgba(\(r),\(g),\(b),\(alpha))"
    }

    /// 選單上的小色塊
    static func swatch(_ rgb: [Double]?) -> UIImage? {
        guard let c = rgb else { return UIImage(systemName: "textformat") }
        let color = UIColor(red: c[0], green: c[1], blue: c[2], alpha: 1)
        return UIGraphicsImageRenderer(size: CGSize(width: 18, height: 18)).image { ctx in
            color.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 1, y: 1, width: 16, height: 16))
        }.withRenderingMode(.alwaysOriginal)
    }
}

final class MathRenderer: NSObject, WKNavigationDelegate {
    static let shared = MathRenderer()
    static let katexVersion = "0.16.11"
    static let layoutRevision = "11"          // 排版方式改了就換：舊的快取圖片不再使用（11：v12.17.48 固定寬度的方塊裡第一段的上邊距漏到外面、下面被切；10：v12.17.40 太寬的獨立式子縮小；4、5：v12.14.0 等字型、等畫完才拍，避開頂端的邊緣效果；6：v12.17.3 行內分數上下留空；7：v12.17.4 上下標也留、Markdown 段落間距加大；8：v12.17.5 標題底線；9：v12.17.6 畫記選單、標題預設黃色螢光筆）
    static let webTop: CGFloat = 160          // 看不到的網頁放在離畫面頂端這麼遠的地方（避開狀態列底下的邊緣效果）
    /// 排版時放大的倍數（圖片比較清楚）：頁面上 1 點 = 網頁裡 2 px
    static let scaleFactor: CGFloat = 2
    /// v12.17.61（使用者：白板上很寬的方塊字不顯示）：方塊很寬時（例如 3520 點），網頁寬 7000 多、拍出來的圖一萬多像素寬，
    /// 超過拍照和顯示卡的上限 → 拍不出來，整塊只剩框。太寬的改用比較小的倍數排（排出來的樣子一樣，只是解析度低一點），
    /// 拍好再把圖的 scale 調回來，大小照舊用 scaleFactor 換算
    static let maxLayoutWidth: CGFloat = 3800
    static var testForceFactor: CGFloat?      // 自動測試：強制用某個倍數（比較舊的做法）
    /// v12.17.74（使用者：白板上很長的方塊只剩框）：系統一次拍的圖超過 8192 像素就整張空白（2080 點高的方塊是 8288）。
    /// 高的分段拍再接起來；拍到空白的不存、當作失敗，讀到以前存的空白圖就丟掉重排
    static let safePixels: CGFloat = 8192
    private static let sliceHeight: CGFloat = 1400       // 一段多高（網頁的點）
    static var testWhole = false                          // 自動測試：照舊的方法整張一次拍
    static func renderFactor(_ width: CGFloat) -> CGFloat {
        if let f = testForceFactor { return f }
        return min(scaleFactor, maxLayoutWidth / max(width, 1))
    }
    /// 用 renderFactor 排的圖：把 scale 調成「跟用 scaleFactor 排的一樣大」
    static func normalized(_ image: UIImage, factor: CGFloat) -> UIImage {
        guard factor < scaleFactor, let cg = image.cgImage else { return image }
        return UIImage(cgImage: cg, scale: image.scale * factor / scaleFactor, orientation: .up)
    }

    struct Request {
        var text: String
        var width: CGFloat          // 換行寬度（頁面座標）
        var fixed: Bool             // true：寬度固定；false：最寬到 width，實際寬度照內容
        var fontSize: CGFloat
        var color: String           // CSS 顏色
        var bold: Bool
        var align: String           // left / center / right
        var markdown = false        // Markdown 排版（v12.9）
        var underline = ""          // 畫記（v12.17.6）：「樣子|顏色」；空字串＝沒有（UnderlineMark.css）
        var table = ""              // 表格的線（v12.17.80）：TableLook.css；空字串＝沒有表格
        var airy = false            // 寬鬆的排版（v12.17.77）：四周的留白也排在圖裡，方塊的大小照舊跟著圖
    }

    /// 這個文字方塊要不要用排好的圖片顯示：有數學式，或是 Markdown 方塊（v12.9）
    static func needsRender(_ box: TextBox) -> Bool {
        // v12.17.6：螢光筆也用排好的圖（網頁才畫得出「只塗下半截」，系統的字只能整行塗滿）
        // v12.17.74：固定高度、在裡面滑的也用圖（滑的時候只是移動一張圖，也不會碰到輸入框）
        box.isMarkdown || containsMath(box.text) || UnderlineMark.effective(box)?.style == 3 || (box.viewHeight != nil && !box.text.isEmpty)
    }

    /// 有沒有數學式的記號
    static func containsMath(_ text: String) -> Bool {
        // 也認沒有 $$ 包起來、直接寫 \begin{aligned}…\end{aligned} 的（v12.16.3，使用者：從 AI 貼過來的常常是這樣）。
        // v12.17.85：一次掃完（以前從頭找 17 遍，每個方塊每次重排都要）
        TextScan.math(text)
    }

    /// 文字方塊要怎麼排（畫面上和匯出用同一套，排出來的圖片才會一樣）
    static func request(for box: TextBox, pageWidth: CGFloat) -> Request {
        let maxWidth = TextBoxView.maxTextWidth(pageWidth: pageWidth)
        let width = box.fixedWidth.map { max(16, min($0, max(maxWidth, TextBoxView.fixedWidthLimit))) } ?? maxWidth   // v12.17.40：拖出來的寬度不受 700 點限制
        let c = box.rgba
        let r = Int(((c.count > 0 ? c[0] : 1) * 255).rounded())
        let g = Int(((c.count > 1 ? c[1] : 1) * 255).rounded())
        let b = Int(((c.count > 2 ? c[2] : 1) * 255).rounded())
        let align = box.align == 1 ? "center" : (box.align == 2 ? "right" : "left")
        return Request(text: box.text, width: width, fixed: box.fixedWidth != nil, fontSize: box.fontSize,
                       color: "rgb(\(r),\(g),\(b))", bold: box.bold, align: align, markdown: box.isMarkdown,
                       underline: UnderlineMark.css(box), table: TableLook.css(box), airy: box.isAiry)
    }

    static func key(_ r: Request) -> String {
        var parts = [katexVersion + "-" + layoutRevision, r.text, "\(Int(r.width * 10))", r.fixed ? "f" : "a", "\(Int(r.fontSize * 10))",
                     r.color, r.bold ? "b" : "n", r.align]
        if r.markdown { parts.append("md2") }
        if !r.table.isEmpty { parts.append("t1" + r.table) }  // 有表格的另外存；改了表格的樣式就換號碼
        if r.airy { parts.append("airy1") }                  // 寬鬆的另外存；改了 #box.airy 的樣式就換號碼
        let rf = renderFactor(r.width)
        if rf < scaleFactor { parts.append("rf\(Int(rf * 1000))") }         // v12.17.61：太寬用小倍數排的另外存（以前拍壞的空白圖不再用）
        if !r.underline.isEmpty { parts.append("u" + r.underline) }               // 有底線的另外存（沒底線的快取不受影響）               // Markdown 的另外存（一般的快取不受影響）；md2：v12.9.3 修好長頁空白後重排
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in parts.joined(separator: "\u{1}").utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }

    private var dir: URL { Store.systemDir.appendingPathComponent("KaTeX", isDirectory: true) }
    private var cacheDir: URL { Store.systemDir.appendingPathComponent("數學式快取", isDirectory: true) }
    private var readyMarker: URL { dir.appendingPathComponent("ok-\(Self.katexVersion)") }

    /// v12.17.43：以前是沒有上限的字典（800 多個方塊的白板，排好的圖全部留在記憶體）→ 有上限的快取，滿了自動丟舊的
    /// （畫面上的方塊自己還拿著圖；丟掉的下次從磁碟讀回來）
    private let memory = ImageMemory()
    /// 最近放掉的（離開畫面附近、關掉白板）：馬上又看到時不用從檔案重讀、重解（v12.17.85；進背景、記憶體不夠時清掉）
    private let recent = ImageMemory(limitMB: 64)
    /// 自動測試會關掉比較
    static var keepRecent = true
    private static func recentKey(_ k: String, _ level: Int) -> String { "\(k)#\(level)" }
    func purgeMemory() {
        memory.removeAll()
        recent.removeAll()
    }
    // v12.16.3：失敗的不再永遠記著（以前排版失敗一次，那一段就一直顯示原文，要重開 App 才會再排）；30 秒後可以再試
    private var failedAt: [String: Date] = [:]
    private var renderToken = UUID()               // 這一次排版的編號：逾時或網頁當掉之後，舊的回覆不要再算
    private var waiting: [String: [(UIImage?) -> Void]] = [:]
    private var queue: [(key: String, request: Request)] = []
    private var busy = false
    private var downloading = false
    private var lastDownloadFailure: Date?
    private var webView: WKWebView?
    private var pageLoaded = false

    /// 已經排好的圖片（記憶體或磁碟）；沒有就 nil，不會開始排
    /// 自動測試（bigboard）：放一張假的排好的圖
    func seedForTest(_ r: Request, image: UIImage, png: Data? = nil) {
        let k = Self.key(r)
        loadSizes()
        if let cg = image.cgImage { setSize(k, CGSize(width: cg.width, height: cg.height)) }
        if let data = png ?? image.pngData() {             // 跟真的一樣也存一份在磁碟（記憶體快取滿了會丟）
            Store.ensureDir(cacheDir)
            try? data.write(to: cacheDir.appendingPathComponent(k + ".png"), options: .atomic)
        }
    }

    // MARK: 大小另外記、圖照需要的清楚度在背景讀（v12.17.66）

    /// 每張排好的圖有多少像素（存在快取資料夾的 大小.json）：排版只要知道大小，不用把圖讀進來
    private var pixelSizes: [String: CGSize] = [:]
    private var sizesLoaded = false
    private var sizesDirty = false
    /// 剛排好、檔案還在背景寫的圖
    private var fresh: [String: UIImage] = [:]
    private static let loadGate = DecodeGate(limit: 3)
    private var sizesURL: URL { cacheDir.appendingPathComponent("大小.json") }

    private func loadSizes() {
        guard !sizesLoaded else { return }
        sizesLoaded = true
        guard let data = try? Data(contentsOf: sizesURL),
              let raw = try? JSONDecoder().decode([String: [Double]].self, from: data), raw.count < 40_000 else { return }
        for (k, v) in raw where v.count == 2 { pixelSizes[k] = CGSize(width: v[0], height: v[1]) }
    }

    private func setSize(_ k: String, _ size: CGSize) {
        pixelSizes[k] = size
        guard !sizesDirty else { return }
        sizesDirty = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self = self else { return }
            self.sizesDirty = false
            let all = self.pixelSizes.mapValues { [Double($0.width), Double($0.height)] }
            let url = self.sizesURL
            DispatchQueue.global(qos: .utility).async {
                // 只是快取：寫不進去下次再從圖檔讀大小
                if let data = try? JSONEncoder().encode(all) { try? data.write(to: url, options: .atomic) }
            }
        }
    }

    func pixelSize(_ k: String) -> CGSize? { pixelSizes[k] }
    func freshImage(_ k: String) -> UIImage? { fresh[k] }

    func forget(_ k: String) {
        pixelSizes[k] = nil
        memory[k] = nil
        for level in 0 ... 5 { recent[Self.recentKey(k, level)] = nil }
    }

    /// 快取檔不見了、或壞掉解不開：整個丟掉重排（只是快取；v12.17.69：以前壞掉的檔會一直重讀、永遠排不出來）
    func discard(_ k: String) {
        forget(k)
        try? FileManager.default.removeItem(at: cacheDir.appendingPathComponent(k + ".png"))
    }

    /// 排好的圖有多大（跟 cached(r)?.size 一樣）；還沒排過就 nil。只看索引或圖檔的檔頭，不解碼
    func size(_ r: Request, key given: String? = nil) -> CGSize? {
        loadSizes()
        let k = given ?? Self.key(r)
        let scale = UIScreen.main.scale * Self.renderFactor(r.width) / Self.scaleFactor
        if let px = pixelSizes[k] {
            touchLater(k)
            return CGSize(width: px.width / scale, height: px.height / scale)
        }
        let url = cacheDir.appendingPathComponent(k + ".png")
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? CGFloat, let h = props[kCGImagePropertyPixelHeight] as? CGFloat,
              w > 0, h > 0 else { return nil }
        setSize(k, CGSize(width: w, height: h))
        return CGSize(width: w / scale, height: h / scale)
    }

    /// 用到的圖記一下「最近用過」（清理只刪 30 天沒用到的）：攢起來在背景一次寫，7 天內記過的不用再記
    private var touched = Set<String>()
    private var touchedNow = Set<String>()
    private func touchLater(_ k: String) {
        guard touched.insert(k).inserted else { return }
        if touchedNow.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                guard let self = self else { return }
                let keys = self.touchedNow
                self.touchedNow = []
                let dir = self.cacheDir
                DispatchQueue.global(qos: .utility).async {
                    for key in keys {
                        let url = dir.appendingPathComponent(key + ".png")
                        guard let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                              Date().timeIntervalSince(date) > 7 * 24 * 3600 else { continue }
                        try? FileManager.default.setAttributes([FileAttributeKey.modificationDate: Date()], ofItemAtPath: url.path)
                    }
                }
            }
        }
        touchedNow.insert(k)
    }

    /// 真的有排好的圖（檔案還在）
    func available(_ r: Request) -> Bool {
        let k = Self.key(r)
        return fresh[k] != nil || memory[k] != nil
            || FileManager.default.fileExists(atPath: cacheDir.appendingPathComponent(k + ".png").path)
    }

    /// 螢幕上要 needed 像素寬、原圖 full 像素寬：讀原圖的 1/2^level 就夠清楚
    static func level(needed: CGFloat, full: CGFloat) -> Int {
        guard needed > 0, full > needed else { return 0 }
        return min(max(Int(floor(log2(full / needed) + 0.001)), 0), 5)
    }

    /// 在背景把圖讀成原圖的 1/2^level（同時最多 3 張）
    func load(_ k: String, level: Int, done: @escaping @MainActor (UIImage?) -> Void) {
        guard let px = pixelSizes[k] else { done(nil); return }
        let kept = Self.recentKey(k, level)
        if Self.keepRecent, let image = recent[kept] { done(image); return }
        let long = max(px.width, px.height)
        // 給畫面用的最長 8192 像素（再大顯示卡不收）；畫的時候照方塊的大小拉開
        let maxPixel = max(Int(min(long / CGFloat(1 << level), Self.safePixels).rounded(.up)), 8)
        let url = cacheDir.appendingPathComponent(k + ".png")
        if let image = fresh[k] {                                  // 檔案還沒寫好：從記憶體縮小
            let f = CGFloat(maxPixel) / max(long, 1)
            let size = CGSize(width: max(px.width * f, 1), height: max(px.height * f, 1))
            image.prepareThumbnail(of: size) { small in
                Task { @MainActor in done(small ?? image) }
            }
            return
        }
        Task { @MainActor in
            let image: UIImage? = await Self.loadGate.run {
                let got = ImageDisplay.decode(url, maxPixel: maxPixel)
                if long > 8192, let cg = got?.cgImage, Self.isBlank(cg) { return nil }   // 以前拍壞的：外面會丟掉重排
                return got
            }
            if let image, Self.keepRecent, self.pixelSizes[k] == px { self.recent[kept] = image }
            done(image)
        }
    }

    func cached(_ r: Request) -> UIImage? {
        let k = Self.key(r)
        if let image = fresh[k] { return image }
        if let image = memory[k] { return image }
        let url = cacheDir.appendingPathComponent(k + ".png")
        if let data = try? Data(contentsOf: url),
           let image = UIImage(data: data, scale: UIScreen.main.scale * Self.renderFactor(r.width) / Self.scaleFactor) {
            if let cg = image.cgImage, CGFloat(max(cg.width, cg.height)) > Self.safePixels, Self.isBlank(cg) {
                discard(k)                                 // 以前拍壞的空白圖
                return nil
            }
            memory[k] = image
            // 記下「最近用過」（v12.6）：清理時只刪 30 天沒用到的。v12.17.48：改到背景寫（以前每讀一張就在主執行緒寫一次檔案資訊）
            let path = url.path
            DispatchQueue.global(qos: .utility).async {
                try? FileManager.default.setAttributes([FileAttributeKey.modificationDate: Date()], ofItemAtPath: path)
            }
            return image
        }
        return nil
    }

    /// 封面（v12.17.48）：記憶體裡沒有的話，回傳快取檔的位置讓背景去讀
    func uncachedFile(_ r: Request) -> (String, URL)? {
        let k = Self.key(r)
        if fresh[k] != nil || memory[k] != nil { return nil }
        return (k, cacheDir.appendingPathComponent(k + ".png"))
    }
    func remember(_ key: String, _ image: UIImage) { memory[key] = image }

    /// 清理數學式快取（v12.6）：刪掉 30 天沒用到的圖片。同一段數學式換了字級、寬度就會多存一張，不清理會越來越多。
    /// 刪掉的下次用到時會重新排版，不會影響內容
    func cleanCache() {
        // v12.17.66：改在背景掃（幾千個檔案，以前打開 App 時在主執行緒掃）
        let dir = cacheDir
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            let keys: [URLResourceKey] = [URLResourceKey.contentModificationDateKey]
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return }
            let limit = Date().addingTimeInterval(-30 * 24 * 3600)
            var gone: [String] = []
            for file in files where file.pathExtension == "png" {
                let date = (try? file.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? Date()
                if date < limit, (try? fm.removeItem(at: file)) != nil { gone.append(file.deletingPathExtension().lastPathComponent) }
            }
            let names = gone
            guard !names.isEmpty else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    MathRenderer.shared.loadSizes()
                    for k in names { MathRenderer.shared.forget(k) }
                }
            }
        }
    }

    /// 要一張排好的圖片：有快取直接給；沒有就排隊排版，好了再呼叫 done（失敗給 nil）
    func render(_ r: Request, done: @escaping (UIImage?) -> Void) {
        if let image = cached(r) {
            done(image)
            return
        }
        let k = Self.key(r)
        if let t = failedAt[k], Date().timeIntervalSince(t) < 30 {
            done(nil)
            return
        }
        if waiting[k] != nil {
            waiting[k]?.append(done)
            return
        }
        waiting[k] = [done]
        queue.append((k, r))
        pump()
    }

    private func finish(_ k: String, _ image: UIImage?) {
        if let image = image {
            // v12.17.66：壓成 PNG、寫檔改到背景（以前在主執行緒，一次排很多段時會一直頓）
            loadSizes()
            if let cg = image.cgImage { setSize(k, CGSize(width: cg.width, height: cg.height)) }
            fresh[k] = image
            Store.ensureDir(cacheDir)
            let url = cacheDir.appendingPathComponent(k + ".png")
            let box = ImageBoxSendable(image: image)
            DispatchQueue.global(qos: .utility).async {
                if let data = box.image.pngData() { try? data.write(to: url, options: .atomic) }
                DispatchQueue.main.async { MainActor.assumeIsolated { MathRenderer.shared.written(k) } }
            }
        } else {
            failedAt[k] = Date()
        }
        let callbacks = waiting.removeValue(forKey: k) ?? []
        for c in callbacks { c(image) }
    }

    private func written(_ k: String) { fresh[k] = nil }

    /// 全部排隊的都放棄（KaTeX 下載不了）
    private func failAll() {
        let items = queue
        queue = []
        for item in items {
            let callbacks = waiting.removeValue(forKey: item.key) ?? []
            for c in callbacks { c(nil) }
        }
    }

    private func pump() {
        guard !busy, !queue.isEmpty else { return }
        guard FileManager.default.fileExists(atPath: readyMarker.path) else {
            if let t = lastDownloadFailure, Date().timeIntervalSince(t) < 30 {
                failAll()                                    // 剛下載失敗：先不重試，照原文顯示
                return
            }
            download()
            return
        }
        guard let web = ensureWebView() else {
            failAll()
            return
        }
        guard pageLoaded else { return }                     // 頁面載入好會再呼叫
        busy = true
        let item = queue.removeFirst()
        renderNow(item.key, item.request, in: web)
    }

    // MARK: 下載 KaTeX（一次）

    private static let fontNames = [
        "KaTeX_AMS-Regular", "KaTeX_Caligraphic-Bold", "KaTeX_Caligraphic-Regular", "KaTeX_Fraktur-Bold",
        "KaTeX_Fraktur-Regular", "KaTeX_Main-Bold", "KaTeX_Main-BoldItalic", "KaTeX_Main-Italic",
        "KaTeX_Main-Regular", "KaTeX_Math-BoldItalic", "KaTeX_Math-Italic", "KaTeX_SansSerif-Bold",
        "KaTeX_SansSerif-Italic", "KaTeX_SansSerif-Regular", "KaTeX_Script-Regular", "KaTeX_Size1-Regular",
        "KaTeX_Size2-Regular", "KaTeX_Size3-Regular", "KaTeX_Size4-Regular", "KaTeX_Typewriter-Regular"
    ]

    private func download() {
        guard !downloading else { return }
        downloading = true
        let base = "https://cdn.jsdelivr.net/npm/katex@\(Self.katexVersion)/dist/"
        var files: [(remote: String, local: String)] = [
            ("katex.min.js", "katex.min.js"),
            ("katex.min.css", "katex.min.css"),
            ("contrib/auto-render.min.js", "auto-render.min.js")
        ]
        for name in Self.fontNames { files.append(("fonts/\(name).woff2", "fonts/\(name).woff2")) }
        let target = dir
        let marker = readyMarker
        Task { @MainActor in
            var ok = true
            Store.ensureDir(target.appendingPathComponent("fonts", isDirectory: true))
            for file in files {
                guard let url = URL(string: base + file.remote) else { ok = false; break }
                do {
                    let (data, response) = try await URLSession.shared.data(from: url)
                    if let http = response as? HTTPURLResponse, http.statusCode != 200 { ok = false; break }
                    try data.write(to: target.appendingPathComponent(file.local), options: .atomic)
                } catch {
                    ok = false
                    break
                }
            }
            if ok {
                try? Data("ok".utf8).write(to: marker)
            } else {
                self.lastDownloadFailure = Date()
            }
            self.downloading = false
            if ok { self.pump() } else { self.failAll() }
        }
    }

    /// Markdown 轉成 HTML（v12.9，自己寫的小轉換器，不用下載）：標題、粗體、斜體、刪除線、行內程式碼、程式碼區塊、
    /// 條列（可以縮排成好幾層、待辦 [ ] [x]）、引用、分隔線、表格、連結（只顯示文字）。數學式先保護起來，最後交給 KaTeX
    static let markdownJS = #"""
    function mdEsc(s){return s.replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;');}
    function mdInline(t){
      t = mdEsc(t);
      t = t.replace(/`([^`]+)`/g,'<code>$1</code>');
      t = t.replace(/\*\*([^*]+)\*\*/g,'<strong>$1</strong>').replace(/__([^_]+)__/g,'<strong>$1</strong>');
      t = t.replace(/\*([^*\s][^*]*)\*/g,'<em>$1</em>');
      t = t.replace(/~~([^~]+)~~/g,'<del>$1</del>');
      t = t.replace(/==([^=]+)==/g,'<mark>$1</mark>');
      t = t.replace(/\+\+([^+]+)\+\+/g,'<u>$1</u>');
      t = t.replace(/!\[([^\]]*)\]\(([^)]+)\)/g,'[$1]');
      t = t.replace(/\[([^\]]+)\]\(([^)]+)\)/g,'<u>$1</u>');
      t = t.replace(/\[\[([^\]|]+)(\|([^\]]+))?\]\]/g,function(m,a,b,c){return '<u>'+(c||a)+'</u>';});
      return t;
    }
    var mdBlockStart = /^(#{1,6}\s|```|\s*>|\s*([-*+]|\d+[.)])\s+|\s*(-{3,}|\*{3,}|_{3,})\s*$|\|)/;
    function mdList(lines,i){
      var html='', stack=[];
      while(i<lines.length){
        var m=lines[i].match(/^(\s*)([-*+]|\d+[.)])\s+(.*)$/);
        if(!m){
          if(stack.length && lines[i].trim()!=='' && /^\s{2,}/.test(lines[i])){ html+='<br>'+mdInline(lines[i].trim()); i++; continue; }
          break;
        }
        var ind=m[1].replace(/\t/g,'    ').length, type=/\d/.test(m[2])?'ol':'ul';
        while(stack.length && ind < stack[stack.length-1].ind){ html+='</li></'+stack.pop().type+'>'; }
        if(!stack.length || ind > stack[stack.length-1].ind){
          var start=''; if(type==='ol'){ var n=parseInt(m[2]); if(n!==1){ start=' start="'+n+'"'; } }
          html+='<'+type+start+'>'; stack.push({ind:ind,type:type});
        } else { html+='</li>'; }
        var t=m[3], task=t.match(/^\[([ xX])\]\s+(.*)$/);
        if(task){ t=(task[1]===' '?'☐ ':'☑ ')+task[2]; }
        html+='<li>'+mdInline(t); i++;
      }
      while(stack.length){ html+='</li></'+stack.pop().type+'>'; }
      return [html,i];
    }
    function mdTable(lines,i){
      function cells(l){ l=l.trim().replace(/^\|/,'').replace(/\|$/,''); return l.split('|').map(function(c){return c.trim();}); }
      var head=cells(lines[i]); i+=2;
      var html='<table><tr>'+head.map(function(c){return '<th>'+mdInline(c)+'</th>';}).join('')+'</tr>';
      while(i<lines.length && /^\s*\|/.test(lines[i])){
        html+='<tr>'+cells(lines[i]).map(function(c){return '<td>'+mdInline(c)+'</td>';}).join('')+'</tr>'; i++;
      }
      return [html+'</table>',i];
    }
    function mdBlocks(src){
      var lines=src.split('\n'), out=[], i=0;
      while(i<lines.length){
        var l=lines[i];
        if(/^```/.test(l)){ var code=[]; i++; while(i<lines.length && !/^```/.test(lines[i])){ code.push(mdEsc(lines[i])); i++; } i++;
          out.push('<pre><code>'+code.join('\n')+'</code></pre>'); continue; }
        var h=l.match(/^(#{1,6})\s+(.*)$/);
        if(h){ out.push('<h'+h[1].length+'>'+mdInline(h[2])+'</h'+h[1].length+'>'); i++; continue; }
        if(/^\s*(-{3,}|\*{3,}|_{3,})\s*$/.test(l)){ out.push('<hr>'); i++; continue; }
        if(/^\s*>/.test(l)){ var q=[]; while(i<lines.length && /^\s*>/.test(lines[i])){ q.push(lines[i].replace(/^\s*>\s?/,'')); i++; }
          out.push('<blockquote>'+mdBlocks(q.join('\n'))+'</blockquote>'); continue; }
        if(/^\s*([-*+]|\d+[.)])\s+/.test(l)){ var r=mdList(lines,i); out.push(r[0]); i=r[1]; continue; }
        if(/^\s*\|/.test(l) && i+1<lines.length && /^\s*\|?\s*:?-{3,}/.test(lines[i+1])){ var t=mdTable(lines,i); out.push(t[0]); i=t[1]; continue; }
        if(l.trim()===''){ i++; continue; }
        var p=[]; while(i<lines.length && lines[i].trim()!=='' && (p.length===0 || !mdBlockStart.test(lines[i]))){ p.push(mdInline(lines[i])); i++; }
        out.push('<p>'+p.join('<br>')+'</p>');
      }
      return out.join('');
    }
    function mdToHtml(src){
      var math=[];
      src = src.replace(/\$\$[\s\S]+?\$\$|\\\[[\s\S]+?\\\]|\\\([\s\S]+?\\\)|\$[^$\n]+?\$/g, function(m){ math.push(m); return '\u0001'+(math.length-1)+'\u0001'; });
      var html = mdBlocks(src);
      return html.replace(/\u0001(\d+)\u0001/g, function(m,n){ return mdEsc(math[parseInt(n)]); });
    }
    // 割刀（v12.17.78，使用者：要精準一點）：排好之後，畫面上每一行（含自動折的行）在原文的哪裡、行與行之間的高度。
    // 傳回 [整段高度, 縫的高度, 上一行結束在原文第幾個字, 下一行從第幾個字開始, 縫的高度, …]
    async function measureRows(text, width, fixed, size, color, bold, align, md, underline, airy, table) {
      var full = await renderBox(text, width, fixed, size, color, bold, align, md, underline, airy, table);
      var box = document.getElementById('box'), top = full[3], items = [], pos = 0, ids = 0, range = document.createRange();
      function push(a, b, r, id) {
        if (r.height < 1) return;
        var last = items[items.length-1];
        if (last && last.id === id && Math.abs(last.t-r.top) < 1 && Math.abs(last.e-r.bottom) < 1) { last.b = b; return; }
        items.push({a:a, b:b, t:r.top, e:r.bottom, id:id});
      }
      function words(node) {
        var s = node.data, at = text.indexOf(s, pos), map = null;
        if (!s.trim()) return;
        if (at < 0) {                                   // 跟原文不完全一樣（例如待辦的方框）：一個字一個字往後找
          map = []; var p = pos;
          for (var i=0; i<s.length; i++) { var q = text.indexOf(s[i], p); if (q >= 0 && q-p < 200) { map.push(q); p = q+1; } else { map.push(-1); } }
          pos = p;
        } else { pos = at+s.length; }
        var id = ++ids;
        for (var j=0; j<s.length; j++) {
          if (/\s/.test(s[j]) || (map && map[j] < 0)) continue;
          var n = /[\uD800-\uDBFF]/.test(s[j]) && j+1 < s.length ? 2 : 1, a = map ? map[j] : at+j;
          range.setStart(node, j); range.setEnd(node, j+n);
          push(a, a+n, range.getBoundingClientRect(), 't'+id);
          j += n-1;
        }
      }
      function math(el) {
        var note = el.querySelector('annotation'), tex = note ? note.textContent : '', a = text.indexOf(tex, pos);
        if (a < 0) a = pos;
        var b = a+tex.length;
        while (a > 0 && text[a-1] === '$') a--;
        while (b < text.length && text[b] === '$' && b < a+tex.length+4) b++;
        if (text.substr(a-2, 2) === '\\(' || text.substr(a-2, 2) === '\\[') { a -= 2; b += 2; }
        pos = b;
        var id = 'm'+(++ids), parts = el.querySelectorAll('.katex-html > .base, .katex-html > .tag, .katex-html > .newline');
        for (var i=0; i<parts.length; i++) push(a, b, parts[i].getBoundingClientRect(), id);
      }
      function walk(node) {
        if (node.nodeType === 3) { words(node); return; }
        if (node.nodeType !== 1) return;
        if (node.classList.contains('katex')) { math(node); return; }
        if (node.tagName === 'HR') {
          var re = /^[ \t]*(-{3,}|\*{3,}|_{3,})[ \t]*$/gm; re.lastIndex = pos;
          var m = re.exec(text), r = node.getBoundingClientRect();
          if (m) { items.push({a:m.index, b:m.index+m[0].length, t:r.top-1, e:r.bottom+1, id:'h'+(++ids)}); pos = m.index+m[0].length; }
          return;
        }
        for (var c=node.firstChild; c; c=c.nextSibling) walk(c);
      }
      walk(box);
      // 上下有重疊的是同一行（表格的一列、式子旁邊的字）
      var rows = [];
      items.forEach(function(it) {
        var row = {a:it.a, b:it.b, t:it.t, e:it.e, first:it.id, last:it.id};
        while (rows.length) {
          var up = rows[rows.length-1];
          if (row.t >= up.e - 0.35*Math.min(up.e-up.t, row.e-row.t)) break;
          row = {a:Math.min(up.a, row.a), b:Math.max(up.b, row.b), t:Math.min(up.t, row.t), e:Math.max(up.e, row.e), first:up.first, last:row.last};
          rows.pop();
        }
        rows.push(row);
      });
      var out = [full[1]];
      for (var k=1; k<rows.length; k++) {
        if (rows[k].first === rows[k-1].last && rows[k].first[0] === 'm') continue;      // 同一個式子折成兩行：不切
        out.push((rows[k-1].e+rows[k].t)/2 - top, rows[k-1].b, rows[k].a);
      }
      return out;
    }
    """#

    // MARK: 排版

    private static let shellHTML = """
    <!DOCTYPE html><html><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <link rel="stylesheet" href="katex.min.css">
    <script src="katex.min.js"></script>
    <script src="auto-render.min.js"></script>
    <style>
    html, body { margin: 0; padding: 0; background: transparent; }
    #box { white-space: pre-wrap; overflow-wrap: break-word; line-height: 1.55;
           font-family: -apple-system, "PingFang TC", sans-serif; }
    .katex { font-size: 1.1em; }
    .katex-display { margin: 0.55em 0; }
    /* v12.17.3（使用者：有分數的那一行跟上下行貼太近）：寫在一般行裡的高的式子（分數、根號、上下限、矩陣、大括號）上下多留一點 */
    /* 加在每一段（.base）上：長的式子照樣能在行尾換行。v12.17.4：有上標、下標的也留（少一點），e^{-iEt/ℏ} 那種行以前也貼太近 */
    :not(.katex-display) > .katex .base:has(.msupsub) { margin: 0.18em 0; }
    :not(.katex-display) > .katex .base:has(.mfrac, .sqrt, .op-limits, .mtable, .delimsizing, .delimcenter) {
        margin: 0.32em 0; }
    .katex-html:has(> .tag) { padding-right: 2.6em; }
    #box.md { white-space: normal; line-height: 1.5; }
    #box.md > :first-child { margin-top: 0; }
    #box.md > :last-child { margin-bottom: 0; }
    #box.md h1 { font-size: 1.7em; margin: 0.5em 0 0.3em; }
    #box.md h2 { font-size: 1.4em; margin: 0.5em 0 0.3em; }
    #box.md h3 { font-size: 1.2em; margin: 0.45em 0 0.25em; }
    #box.md h4, #box.md h5, #box.md h6 { font-size: 1.05em; margin: 0.4em 0 0.2em; }
    /* v12.17.6 畫記：一般方塊整段（.u）、Markdown 的 # ～ ### 標題（.hm）；樣子、顏色由 renderBox 設的變數決定。
       數學式是一塊一塊的，外面的底線進不去，所以 .base 也要寫 */
    #box.u, #box.u .katex-html .base, #box.hm :is(h1, h2, h3), #box.hm :is(h1, h2, h3) .katex-html .base {
        text-decoration-line: underline; text-decoration-color: var(--uc); text-decoration-style: var(--us);
        text-decoration-thickness: var(--ut); text-underline-offset: var(--uo); text-decoration-skip-ink: none; }
    #box.md p { margin: 0.42em 0; }
    #box.md ul, #box.md ol { margin: 0.3em 0; padding-left: 1.5em; }
    #box.md li { margin: 0.12em 0; }
    #box.md blockquote { margin: 0.4em 0; padding-left: 0.8em; border-left: 3px solid currentColor; opacity: 0.8; }
    #box.md blockquote > :first-child { margin-top: 0; }
    #box.md blockquote > :last-child { margin-bottom: 0; }
    #box.md code { font-family: Menlo, monospace; font-size: 0.9em; background: rgba(127,127,127,0.22); padding: 0 0.25em; border-radius: 4px; }
    #box.md pre { background: rgba(127,127,127,0.16); padding: 0.5em 0.7em; border-radius: 6px; white-space: pre-wrap; }
    #box.md pre code { background: none; padding: 0; }
    #box.md hr { border: none; border-top: 1px solid currentColor; opacity: 0.4; margin: 0.6em 0; }
    #box.md table { border-collapse: collapse; margin: 0.4em 0; }
    #box.md th, #box.md td { border: var(--tw, 1px) solid var(--tc, rgba(127,127,127,0.6)); padding: 0.2em 0.55em; }
    #box.md mark { background: rgba(255,214,10,0.45); color: inherit; }
    /* v12.17.77（使用者：貼上的有點擠，要像 Claude 對話看到的那樣）：間距照 Claude 桌面版的畫面量的（以字的大小為單位）。
       標題的大小也照它（只比內文大一點），標題上面空得比下面多。留白放在這裡，方塊的程式不用知道 */
    #box.airy { box-sizing: border-box; padding: 0.9em 1.2em 1em; line-height: 1.62; }
    #box.airy h1 { font-size: 1.32em; line-height: 1.4; margin: 2em 0 0.95em; }
    #box.airy h2 { font-size: 1.22em; line-height: 1.4; margin: 2em 0 0.95em; }
    #box.airy h3 { font-size: 1.12em; line-height: 1.4; margin: 2em 0 0.9em; }
    #box.airy h4, #box.airy h5, #box.airy h6 { font-size: 1em; line-height: 1.5; margin: 1.5em 0 0.7em; }
    #box.airy p { margin: 0.78em 0; }
    #box.airy .katex-display { margin: 1em 0; }
    #box.airy ul, #box.airy ol { margin: 0.78em 0 1.25em; padding-left: 1.7em; }
    #box.airy li { margin: 0.2em 0; padding-left: 0.2em; }
    #box.airy li > ul, #box.airy li > ol { margin: 0.2em 0 0.35em; }
    #box.airy blockquote { margin: 1.1em 0; padding-left: 1.1em; }
    #box.airy pre { margin: 1.1em 0; padding: 0.9em 1.1em; border-radius: 10px; }
    #box.airy hr { margin: 1.9em 0; opacity: 0.25; }
    #box.airy table { margin: 1.1em 0; }
    #box.airy th, #box.airy td { padding: 0.55em 1.1em 0.55em 0; text-align: left; }
    #box.trows th, #box.trows td { border: none; border-bottom: var(--tw) solid var(--tc); }
    #box.tgrid.airy th, #box.tgrid.airy td { padding: 0.55em 0.9em; }
    </style></head><body><div id="box"></div>
    <script>
    async function renderBox(text, width, fixed, size, color, bold, align, md, underline, airy, table) {
      var b = document.getElementById('box');
      // v12.17.48（使用者：開頭是引用的 Markdown 方塊下面被切到）：以前固定寬度用 block，裡面第一段（引用裡的段落、$$ 式子）的上邊距
      // 會穿出方塊、把整塊往下推，量到的高度卻不含這段，從最上面拍就切掉最下面那截 → flow-root 讓邊距留在方塊裡
      if (fixed) { b.style.display = 'flow-root'; b.style.width = width + 'px'; b.style.maxWidth = ''; }
      else { b.style.display = 'inline-block'; b.style.width = 'auto'; b.style.maxWidth = width + 'px'; }
      b.style.fontSize = size + 'px';
      b.style.color = color;
      b.style.fontWeight = bold ? 'bold' : 'normal';
      b.style.textAlign = align;
      if (md) { b.className = 'md'; b.innerHTML = mdToHtml(text); }
      else { b.className = ''; b.textContent = text; }
      if (airy) { b.classList.add('airy'); }
      if (table) {
        var tl = table.split('|');
        b.classList.add(tl[2] === 'g' ? 'tgrid' : 'trows');
        b.style.setProperty('--tw', Math.max(1, Math.round(size * parseFloat(tl[0]))) + 'px');
        b.style.setProperty('--tc', tl[1]);
      }
      if (underline) {
        var parts = underline.split('|');
        var look = {'0': ['solid', '0.07em', '0.14em'], '1': ['solid', '0.15em', '0.12em'],
                    '2': ['double', '0.07em', '0.12em'], '3': ['solid', '0.52em', '-0.38em']}[parts[0]] || ['solid', '0.07em', '0.14em'];
        b.classList.add(md ? 'hm' : 'u');
        b.style.setProperty('--uc', parts[1]);
        b.style.setProperty('--us', look[0]);
        b.style.setProperty('--ut', look[1]);
        b.style.setProperty('--uo', look[2]);
      }
      renderMathInElement(b, {
        delimiters: [
          {left: '$$', right: '$$', display: true},
          {left: '\\\\[', right: '\\\\]', display: true},
          {left: '$', right: '$', display: false},
          {left: '\\\\(', right: '\\\\)', display: false},
          {left: '\\\\begin{aligned}', right: '\\\\end{aligned}', display: true},
          {left: '\\\\begin{align}', right: '\\\\end{align}', display: true},
          {left: '\\\\begin{align*}', right: '\\\\end{align*}', display: true},
          {left: '\\\\begin{equation}', right: '\\\\end{equation}', display: true},
          {left: '\\\\begin{equation*}', right: '\\\\end{equation*}', display: true},
          {left: '\\\\begin{gather}', right: '\\\\end{gather}', display: true},
          {left: '\\\\begin{gather*}', right: '\\\\end{gather*}', display: true},
          {left: '\\\\begin{gathered}', right: '\\\\end{gathered}', display: true},
          {left: '\\\\begin{cases}', right: '\\\\end{cases}', display: true},
          {left: '\\\\begin{pmatrix}', right: '\\\\end{pmatrix}', display: true},
          {left: '\\\\begin{bmatrix}', right: '\\\\end{bmatrix}', display: true},
          {left: '\\\\begin{vmatrix}', right: '\\\\end{vmatrix}', display: true},
          {left: '\\\\begin{matrix}', right: '\\\\end{matrix}', display: true},
          {left: '\\\\begin{array}', right: '\\\\end{array}', display: true}
        ],
        throwOnError: false,
        macros: {'\\\\arraystretch': '1.35'}
      });
      // v12.14.0：先排一次版（這時候網頁才知道要哪些字型、開始載入），等字型都到了，再等兩個畫面更新才量、才拍。
      // 以前直接等 fonts.ready：字型還沒開始載入就算「好了」，拍到的式子少了斜體的字母（E、A、q…）；
      // 第一行的大標題上面也會多一條黑色、殘留的舊內容（網頁還沒畫完就拍）
      b.getBoundingClientRect();
      await document.fonts.ready;
      await new Promise(function(done) { requestAnimationFrame(function() { requestAnimationFrame(done); }); });
      // v12.17.40（使用者：獨立一行的式子比方塊寬，右邊被切掉）：放不下就把那一行的式子縮小到剛好放得下（最小縮到 45%）
      var shrunk = false;
      b.querySelectorAll('.katex-display').forEach(function(d) {
        var k = d.querySelector(':scope > .katex');
        if (!k) return;
        var avail = d.clientWidth, w = k.scrollWidth;
        if (avail > 0 && w > avail + 1) {
          k.style.fontSize = (1.1 * Math.max(0.45, avail / w * 0.98)) + 'em';
          shrunk = true;
        }
      });
      if (shrunk) { await new Promise(function(done) { requestAnimationFrame(function() { requestAnimationFrame(done); }); }); }
      var r = b.getBoundingClientRect();
      // 方塊不一定在網頁的最左上角：連位置一起回傳，照真的位置拍
      return [Math.ceil(r.width + (r.left - Math.floor(r.left))), Math.ceil(r.height + (r.top - Math.floor(r.top))),
              Math.floor(r.left), Math.floor(r.top)];
    }
    // 割刀（v12.17.13）：每個切點前面那一段排出來有多高（第一個是整段），用來把筆劃的高度對到真的行
    async function measureCuts(text, cuts, width, fixed, size, color, bold, align, md, underline, airy, table) {
      var lines = text.split('\\n');
      var out = [];
      var full = await renderBox(text, width, fixed, size, color, bold, align, md, underline, airy, table);
      out.push(full[1]);
      // 寬鬆的排版下面有留白：切點前面那一段的高度不能把它算進去
      var pad = parseFloat(getComputedStyle(document.getElementById('box')).paddingBottom) || 0;
      for (var i = 0; i < cuts.length; i++) {
        var pre = lines.slice(0, cuts[i]).join('\\n');
        var r = await renderBox(pre, width, fixed, size, color, bold, align, md, underline, airy, table);
        out.push(r[1] - pad);
      }
      return out;
    }
    </script></body></html>
    """

    private func ensureWebView() -> WKWebView? {
        if let web = webView, web.window != nil { return web }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first else { return nil }
        let web = webView ?? {
            let config = WKWebViewConfiguration()
            let w = WKWebView(frame: CGRect(x: 0, y: Self.webTop, width: 1200, height: 1600), configuration: config)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.scrollView.backgroundColor = .clear
            w.scrollView.isScrollEnabled = false
            w.scrollView.contentInsetAdjustmentBehavior = .never   // 不要因為狀態列往下推（v11.28 排好的式子被切掉下半）
            w.insetsLayoutMarginsFromSafeArea = false
            w.scrollView.topEdgeEffect.isHidden = true          // iPadOS 26 的頂端邊緣效果（見 renderNow）
            w.scrollView.bottomEdgeEffect.isHidden = true
            w.isUserInteractionEnabled = false
            w.navigationDelegate = self
            return w
        }()
        window.insertSubview(web, at: 0)                 // 最底層：被 App 畫面蓋住，看不到
        if webView == nil {
            webView = web
            let html = dir.appendingPathComponent("render.html")
            // Markdown 的轉換器（v12.9）放進同一頁
            let page = Self.shellHTML.replacingOccurrences(of: "</body>", with: "<script>" + Self.markdownJS + "</script></body>")
            try? Data(page.utf8).write(to: html, options: .atomic)
            pageLoaded = false
            web.loadFileURL(html, allowingReadAccessTo: dir)
        }
        return web
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            self.pageLoaded = true
            self.pump()
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.failAll() }
    }

    /// iPadOS 在記憶體不夠、App 放到背景時會把網頁關掉（v12.16.3）：以前之後每一段都排不出來、只顯示原文。
    /// 現在丟掉這個網頁，下一段重開一個新的
    nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Task { @MainActor in
            self.resetWebView()
            if self.busy {
                self.busy = false
                self.renderToken = UUID()
            }
            self.pump()
        }
    }

    /// 割刀用：量每個切點以前的高度（像素，跟整段的高度比就是比例）。網頁在排別的東西時先等一下
    func measureCuts(_ r: Request, cuts: [Int]) async -> [CGFloat]? {
        for _ in 0 ..< 80 {
            if !busy, pageLoaded, webView != nil { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        guard !busy, pageLoaded, let web = ensureWebView() else { return nil }
        busy = true
        defer {
            busy = false
            pump()
        }
        let f = Self.renderFactor(r.width)
        let layoutWidth = r.width * f
        web.frame = CGRect(x: 0, y: Self.webTop, width: layoutWidth + 40, height: 3000)
        let args: [String: Any] = [
            "text": r.text, "cuts": cuts, "width": Double(layoutWidth), "fixed": r.fixed,
            "size": Double(r.fontSize * f), "color": r.color, "bold": r.bold, "align": r.align, "md": r.markdown,
            "underline": r.underline, "airy": r.airy, "table": r.table
        ]
        guard let value = try? await web.callAsyncJavaScript(
            "return await measureCuts(text, cuts, width, fixed, size, color, bold, align, md, underline, airy, table);",
            arguments: args, in: nil, contentWorld: .page),
              let arr = value as? [Any] else { return nil }
        return arr.map { CGFloat(($0 as? NSNumber)?.doubleValue ?? 0) }
    }

    /// 割刀用（v12.17.78）：排好之後行與行之間的縫。height：整段多高；y：縫的高度（都是方塊的點，從排版的最上面算）；
    /// end、next：上一行到原文第幾個字、下一行從第幾個字開始
    struct Rows {
        var height: CGFloat
        var gaps: [(y: CGFloat, end: Int, next: Int)]
    }
    private var rowsCache: [String: Rows] = [:]

    func measureRows(_ r: Request) async -> Rows? {
        let k = Self.key(r)
        if let done = rowsCache[k] { return done }
        for _ in 0 ..< 80 {
            if !busy, pageLoaded, webView != nil { break }
            if webView == nil { _ = ensureWebView() }          // 全部都從快取讀的時候，排版的網頁還沒開過
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        guard !busy, pageLoaded, let web = ensureWebView() else { return nil }
        busy = true
        defer {
            busy = false
            pump()
        }
        let f = Self.renderFactor(r.width)
        let layoutWidth = r.width * f
        web.frame = CGRect(x: 0, y: Self.webTop, width: layoutWidth + 40, height: 3000)
        let args: [String: Any] = [
            "text": r.text, "width": Double(layoutWidth), "fixed": r.fixed,
            "size": Double(r.fontSize * f), "color": r.color, "bold": r.bold, "align": r.align, "md": r.markdown,
            "underline": r.underline, "airy": r.airy, "table": r.table
        ]
        guard let value = try? await web.callAsyncJavaScript(
            "return await measureRows(text, width, fixed, size, color, bold, align, md, underline, airy, table);",
            arguments: args, in: nil, contentWorld: .page),
              let n = (value as? [Any])?.map({ ($0 as? NSNumber)?.doubleValue ?? 0 }), let first = n.first, first > 0 else { return nil }
        var rows = Rows(height: CGFloat(first) / f, gaps: [])
        for i in stride(from: 1, to: n.count - 2, by: 3) {
            rows.gaps.append((CGFloat(n[i]) / f, Int(n[i + 1]), Int(n[i + 2])))
        }
        if rowsCache.count > 30 { rowsCache.removeAll() }
        rowsCache[k] = rows
        return rows
    }

    private func resetWebView() {
        webView?.removeFromSuperview()
        webView = nil
        pageLoaded = false
    }

    private func renderNow(_ k: String, _ r: Request, in web: WKWebView) {
        let f = Self.renderFactor(r.width)
        let layoutWidth = r.width * f
        // v12.14.0：網頁不要放在畫面最上面（狀態列底下）。iPadOS 26 會在捲動畫面的頂端加一層模糊、變暗的邊緣效果，
        // 拍出來第一行（Markdown 的大標題）上面就多一條黑色、糊掉的字
        web.frame = CGRect(x: 0, y: Self.webTop, width: layoutWidth + 40, height: 3000)
        web.scrollView.contentInset = .zero
        web.scrollView.contentOffset = .zero
        let args: [String: Any] = [
            "text": r.text, "width": Double(layoutWidth), "fixed": r.fixed,
            "size": Double(r.fontSize * f), "color": r.color, "bold": r.bold, "align": r.align, "md": r.markdown,
            "underline": r.underline, "airy": r.airy, "table": r.table
        ]
        let token = UUID()
        renderToken = token
        // 逾時（v12.16.3）：12 秒還沒排好（網頁卡住、被系統關掉），這一段先放棄、換一個新的網頁，排隊的繼續排
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self = self, self.busy, self.renderToken == token else { return }
            print("數學式排版逾時（12 秒），換一個網頁再試")
            self.renderToken = UUID()
            self.resetWebView()
            self.finish(k, nil)
            self.busy = false
            self.pump()
        }
        web.callAsyncJavaScript("return await renderBox(text, width, fixed, size, color, bold, align, md, underline, airy, table);",
                                arguments: args, in: nil, in: .page) { result in
            // 先在這裡把結果換成數字，再回到主執行緒處理
            var w: Double = 0
            var h: Double = 0
            var x: Double = 0
            var y: Double = 0
            if case .success(let value) = result, let dims = value as? [Any], dims.count >= 2 {
                w = (dims[0] as? NSNumber)?.doubleValue ?? 0
                h = (dims[1] as? NSNumber)?.doubleValue ?? 0
                if dims.count >= 4 {
                    x = max(0, (dims[2] as? NSNumber)?.doubleValue ?? 0)
                    y = max(0, (dims[3] as? NSNumber)?.doubleValue ?? 0)
                }
            }
            let width = w
            let height = h
            let origin = CGPoint(x: x, y: y)
            Task { @MainActor in
                guard self.renderToken == token else { return }      // 已經逾時放棄了
                self.snapshot(k, web: web, origin: origin, width: width, height: height, factor: f, token: token)
            }
        }
    }

    private func snapshot(_ k: String, web: WKWebView, origin: CGPoint, width w: Double, height h: Double, factor: CGFloat, token: UUID) {
        guard w > 0, h > 0 else {
            resetWebView()                                   // 多半是網頁出問題了：下一段換一個新的
            renderToken = UUID()
            finish(k, nil)
            busy = false
            pump()
            return
        }
        // v12.9.3 修正：排出來比網頁的高度（3000）還高時，超出的部分截不到，整張變空白（長的 Markdown 頁）
        let needHeight = origin.y + CGFloat(h) + 20
        if web.frame.height < needHeight { web.frame.size.height = needHeight }
        let rect = CGRect(x: origin.x, y: origin.y, width: w, height: h)
        Task { @MainActor in
            var image = await self.shoot(web, rect, token: token)
            guard self.renderToken == token else { return }
            self.renderToken = UUID()
            // 大張的看一下是不是空白：空白的不能存，不然那個方塊以後都只剩框
            if let cg = image?.cgImage, max(cg.width, cg.height) > 4096, Self.isBlank(cg) {
                print("排版拍到空白：\(cg.width)×\(cg.height)")
                image = nil
            }
            self.finish(k, image.map { Self.normalized($0, factor: factor) })
            self.busy = false
            self.pump()
        }
    }

    /// 拍一塊。太高的分段拍、接成一張
    private func shoot(_ web: WKWebView, _ rect: CGRect, token: UUID) async -> UIImage? {
        guard rect.height > Self.sliceHeight * 1.4, !Self.testWhole else { return await Self.take(web, rect) }
        let top = floor(rect.minY), bottom = ceil(rect.maxY)       // 切在整數的位置，接縫才不會糊
        var parts: [CGImage] = []
        var scale: CGFloat = 1
        var y = top
        while y < bottom {
            guard renderToken == token else { return nil }          // 逾時放棄了
            let tall = min(Self.sliceHeight, bottom - y)
            guard let part = await Self.take(web, CGRect(x: rect.minX, y: y, width: rect.width, height: tall)),
                  let cg = part.cgImage else { return nil }
            scale = part.scale
            parts.append(cg)
            y += tall
        }
        let wide = parts.map(\.width).max() ?? 0
        let high = parts.reduce(0) { $0 + $1.height }
        guard wide > 0, high > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        var left = high
        for p in parts {
            left -= p.height
            ctx.draw(p, in: CGRect(x: 0, y: left, width: p.width, height: p.height))
        }
        return ctx.makeImage().map { UIImage(cgImage: $0, scale: scale, orientation: .up) }
    }

    private static func take(_ web: WKWebView, _ rect: CGRect) async -> UIImage? {
        await withCheckedContinuation { (c: CheckedContinuation<UIImage?, Never>) in
            let config = WKSnapshotConfiguration()
            config.rect = rect
            config.afterScreenUpdates = true
            web.takeSnapshot(with: config) { image, _ in c.resume(returning: image) }
        }
    }

    /// 整張都是透明的（縮小了看，很快）
    nonisolated static func isBlank(_ cg: CGImage) -> Bool {
        let w = min(cg.width, 160), h = max(min(cg.height * w / max(cg.width, 1), 2000), 1)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let drew = px.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drew else { return false }
        return !stride(from: 3, to: px.count, by: 4).contains { px[$0] > 2 }
    }
}

/// 文字方塊下面的工具列：移動、顏色、大小、粗體、對齊、複製、刪除
final class TextBar: UIView, UIScrollViewDelegate {
    /// 選單裡某個開關的打勾狀態（選單開著時更新用）
    static func setState(_ menu: UIMenu, title: String, on: Bool) -> UIMenu {
        menu.replacingChildren(menu.children.map { el -> UIMenuElement in
            if let sub = el as? UIMenu { return setState(sub, title: title, on: on) }
            if let act = el as? UIAction, act.title == title { act.state = on ? .on : .off }
            return el
        })
    }

    private weak var host: NotebookView?
    private var items: [UIView] = []
    private let sizeButton = UIButton(type: .system)      // 字級：點了選常用的、或輸入數字（v12.16.6）
    let colorButton = UIButton(type: .system)
    private let boldButton = UIButton(type: .system)
    private let underlineButton = UIButton(type: .system)
    private let alignButton = UIButton(type: .system)
    private let lockButton = UIButton(type: .system)
    private let markdownButton = UIButton(type: .system)     // Markdown 排版（v12.9）
    let styleButton = UIButton(type: .system)                // 卡片樣式（v12.13.0）
    private let stickyButton = UIButton(type: .system)       // 便利貼：收起來／變成便利貼（v12.15.11）
    private let voiceButton = UIButton(type: .system)        // 語音：講的話打進這個方塊（v12.16.0）
    private let foldButton = UIButton(type: .system)         // 便利貼收起來（v12.17.12：跟便利貼開關分開，只有便利貼時出現）
    private let splitButton = UIButton(type: .system)        // 切割（v12.17.12）：游標處、每一段、每個標題
    private let tallButton = UIButton(type: .system)         // 很長的：固定高度在裡面滑／全部顯示（v12.17.74；夠長才出現）
    let inkButton = UIButton(type: .system)                  // 寫在上面的筆跡要不要跟著走（v12.20.0；底下有筆跡才出現）
    private let stripBox = UIView()                          // 中間那一段（移動、刪除、完成在它兩邊，不會滑走）
    let strip = BarStrip()
    private let fade = CAGradientLayer()                     // 後面還有：那一邊淡掉

    /// 手指按在按鈕上開始滑，一樣滑得動
    final class BarStrip: UIScrollView {
        override func touchesShouldCancel(in view: UIView) -> Bool { true }
    }

    init(host: NotebookView) {
        self.host = host
        super.init(frame: .zero)
        backgroundColor = UIColor(white: 0.16, alpha: 0.96)
        layer.cornerRadius = 22

        // 把手：按住拖曳移動文字方塊
        let move = UIImageView(image: UIImage(systemName: "arrow.up.and.down.and.arrow.left.and.right"))
        move.tintColor = .white
        move.contentMode = .center
        move.isUserInteractionEnabled = true
        move.addGestureRecognizer(UIPanGestureRecognizer(target: host, action: #selector(NotebookView.textMovePan(_:))))
        items.append(move)
        inkButton.addAction(UIAction { [weak host] _ in host?.toggleInkFollow() }, for: .touchUpInside)
        inkButton.isHidden = true
        items.append(inkButton)
        // 貼上（v12.17.10，使用者：點兩下方塊後工具列就要有貼上，不用等出現游標再長按）：貼在游標的位置，沒在輸入就接在最後面
        items.append(button("doc.on.clipboard") { [weak host] in host?.pasteIntoActiveText() })

        // 顏色（v12.17.87）：跟套索一樣的面板，什麼顏色都可以選（以前是六個顏色的選單）
        colorButton.addAction(UIAction { [weak host, weak colorButton] _ in
            if let colorButton { host?.showTextColors(from: colorButton) }
        }, for: .touchUpInside)
        items.append(colorButton)

        items.append(button("textformat.size.smaller") { [weak host] in host?.changeTextSize(-2) })
        sizeButton.tintColor = .white
        sizeButton.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        // v12.16.6（使用者：字級要能點數字選、也能輸入）：點一下跳出常用字級，最下面「輸入數字…」
        let presets: [Int] = [16, 18, 20, 22, 24, 28, 32, 36, 40, 48, 56, 64, 72, 88, 104, 128, 160, 200]   // v12.17.10：上限加大
        sizeButton.menu = UIMenu(title: "字級（以 A4 為準）", children: [
            UIMenu(options: .displayInline, children: presets.map { n in
                UIAction(title: "\(n)") { [weak host] _ in host?.setTextSize(CGFloat(n)) }
            }),
            UIAction(title: "輸入數字…", image: UIImage(systemName: "number")) { [weak host] _ in host?.promptTextSize() }
        ])
        sizeButton.showsMenuAsPrimaryAction = true
        items.append(sizeButton)
        items.append(button("textformat.size.larger") { [weak host] in host?.changeTextSize(2) })

        boldButton.addAction(UIAction { [weak host] _ in host?.toggleTextBold() }, for: .touchUpInside)
        boldButton.setImage(UIImage(systemName: "bold"), for: .normal)
        items.append(boldButton)
        underlineButton.setImage(UIImage(systemName: "underline"), for: .normal)
        underlineButton.showsMenuAsPrimaryAction = true            // 底線、螢光筆的選單（v12.17.6；選單在 refresh 裡照目前的樣子重做）
        items.append(underlineButton)
        alignButton.addAction(UIAction { [weak host] _ in host?.cycleTextAlign() }, for: .touchUpInside)
        items.append(alignButton)
        markdownButton.addAction(UIAction { [weak host] _ in host?.toggleTextMarkdown() }, for: .touchUpInside)
        markdownButton.setImage(UIImage(systemName: "doc.richtext"), for: .normal)
        markdownButton.showsMenuAsPrimaryAction = false            // 長按：寬鬆的排版（v12.17.77；選單在 refresh 裡做）
        items.append(markdownButton)                               // Markdown 排版開關（v12.9）
        styleButton.addAction(UIAction { [weak host] _ in host?.showTextStyle() }, for: .touchUpInside)
        styleButton.setImage(UIImage(systemName: "paintpalette"), for: .normal)
        items.append(styleButton)                                  // 卡片樣式：外框的顏色、形狀（v12.13.0）
        stickyButton.addAction(UIAction { [weak host] _ in host?.toggleSticky() }, for: .touchUpInside)
        stickyButton.setImage(UIImage(systemName: "note.text"), for: .normal)
        items.append(stickyButton)                                 // 便利貼 開／關（v12.17.12）
        foldButton.addAction(UIAction { [weak host] _ in host?.foldSticky() }, for: .touchUpInside)
        foldButton.setImage(UIImage(systemName: "arrow.down.right.and.arrow.up.left"), for: .normal)
        foldButton.tintColor = .systemYellow
        items.append(foldButton)                                   // 便利貼收起來（只有便利貼時）
        splitButton.setImage(UIImage(systemName: "square.split.1x2"), for: .normal)
        splitButton.tintColor = .white
        splitButton.showsMenuAsPrimaryAction = true                // 選單在 refresh 裡做（自動連線的開關要顯示目前狀態）
        items.append(splitButton)
        tallButton.addAction(UIAction { [weak host] _ in host?.toggleTall() }, for: .touchUpInside)
        tallButton.setImage(UIImage(systemName: "arrow.up.and.down.text.horizontal"), for: .normal)
        // 長按：貼上很長的內容時要不要自動這樣
        tallButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { done in
            done([UIAction(title: "貼上很長的內容時自動可以滑", image: UIImage(systemName: "doc.on.clipboard"),
                           state: TallPaste.on ? .on : .off) { _ in TallPaste.on.toggle() }])
        }])
        tallButton.showsMenuAsPrimaryAction = false
        tallButton.isHidden = true
        items.append(tallButton)
        voiceButton.addAction(UIAction { [weak host] _ in host?.toggleVoiceForActiveText() }, for: .touchUpInside)
        // 長按麥克風：語音詞庫（v12.16.2）
        voiceButton.menu = UIMenu(children: [UIAction(title: "語音詞庫…", image: UIImage(systemName: "character.book.closed")) { _ in
            VoiceWordsSheet.present()
        }])
        voiceButton.showsMenuAsPrimaryAction = false
        items.append(voiceButton)                                  // 語音轉文字（v12.16.0）

        // 分隔線：前面是文字樣式，後面是剪下、拷貝、複製、刪除
        let divider = UIView()
        divider.backgroundColor = UIColor(white: 1, alpha: 0.3)
        divider.tag = 900
        items.append(divider)

        lockButton.addAction(UIAction { [weak host] _ in host?.toggleTextLock() }, for: .touchUpInside)
        items.append(lockButton)                                   // 固定：不能拖動、拉寬度
        items.append(button("scissors") { [weak host] in host?.cutText() })
        items.append(button("doc.on.doc") { [weak host] in host?.copyText() })
        items.append(button("plus.square.on.square") { [weak host] in host?.duplicateText() })
        let delete = button("trash") { [weak host] in host?.deleteText() }
        delete.tintColor = .systemRed
        items.append(delete)

        // 完成：輸入中 → 選取；選取 → 結束
        let done = button("checkmark.circle.fill") { [weak host] in host?.finishTextStep() }
        done.tintColor = .systemGreen
        items.append(done)

        // 中間那一段放不下的時候用滑的（v12.20.0；以前最右邊的刪除、完成會鑽到筆盒底下、按不到）
        strip.delegate = self
        strip.showsHorizontalScrollIndicator = false
        strip.scrollsToTop = false
        strip.contentInsetAdjustmentBehavior = .never
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        stripBox.addSubview(strip)
        addSubview(stripBox)
        for (i, item) in items.enumerated() { (i == 0 || i >= items.count - 2 ? self : strip).addSubview(item) }
        foldButton.isHidden = true
        setVoice(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 語音聽寫中：麥克風變紅
    func setVoice(_ on: Bool) {
        voiceButton.setImage(UIImage(systemName: on ? "mic.fill" : "mic"), for: .normal)
        voiceButton.tintColor = on ? UIColor.systemRed : UIColor.white
    }

    private func button(_ symbol: String, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setImage(UIImage(systemName: symbol), for: .normal)
        b.tintColor = .white
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }

    func setInkChoice(_ c: InkChoice) {
        c.dress(inkButton)
        guard inkButton.isHidden == c.show else { return }
        inkButton.isHidden = !c.show
        host?.setNeedsLayout()
        setNeedsLayout()
    }

    private var lastBox: TextBox?
    private var lastSize = 20

    /// 照顯示中的按鈕數算的寬度（每顆約 37.5 點，分隔線 12 點）
    var preferredWidth: CGFloat {
        let shown = items.filter { !$0.isHidden && $0.tag != 900 }.count
        return CGFloat(shown) * 37.5 + 12
    }

    /// 依目前文字方塊的樣式更新按鈕（size：以 A4 為準的字級）
    func refresh(_ box: TextBox, size: Int) {
        sizeButton.setTitle("\(size)", for: .normal)
        boldButton.tintColor = box.bold ? .systemYellow : .white
        let mark = UnderlineMark.effective(box)
        underlineButton.tintColor = mark != nil ? .systemYellow : .white
        let styles: [UIMenuElement] = [UIAction(title: "沒有", state: mark == nil ? .on : .off) { [weak host = self.host] _ in
            host?.setTextUnderline(style: nil)
        }] + UnderlineMark.styleNames.enumerated().map { i, name in
            UIAction(title: name, state: mark?.style == i ? .on : .off) { [weak host = self.host] _ in host?.setTextUnderline(style: i) }
        }
        let colors: [UIMenuElement] = UnderlineMark.colors.map { item in
            UIAction(title: item.name, image: UnderlineMark.swatch(item.rgb),
                     state: mark != nil && mark?.rgb == item.rgb ? .on : .off) { [weak host = self.host] _ in
                host?.setTextUnderlineColor(item.rgb)
            }
        }
        underlineButton.menu = UIMenu(title: box.isMarkdown ? "標題的畫記（# ～ ### 標題）" : "底線、螢光筆", children: [
            UIMenu(title: "樣子", options: .displayInline, children: styles),
            UIMenu(title: "顏色", options: .displayInline, children: colors)
        ])
        markdownButton.tintColor = box.isMarkdown ? .systemYellow : .white
        markdownButton.menu = box.sticky == true || !MathRenderer.needsRender(box) ? nil : UIMenu(children: [
            UIAction(title: "寬鬆的排版（像 Claude）", image: UIImage(systemName: "arrow.up.and.down.text.horizontal"),
                     state: box.isAiry ? .on : .off) { [weak host = self.host] _ in host?.toggleTextAiry() }
        ])
        styleButton.tintColor = box.hasPlate ? .systemYellow : .white
        stickyButton.setImage(UIImage(systemName: "note.text"), for: .normal)
        stickyButton.tintColor = box.sticky == true ? .systemYellow : .white
        if foldButton.isHidden != (box.sticky != true) {
            foldButton.isHidden = box.sticky != true
            host?.setNeedsLayout()
            setNeedsLayout()
        }
        let tall = host?.tallState ?? (show: false, on: false)
        tallButton.tintColor = tall.on ? .systemYellow : .white
        if tallButton.isHidden == tall.show {
            tallButton.isHidden = !tall.show
            host?.setNeedsLayout()
            setNeedsLayout()
        }
        let link = NotebookView.splitAutoLink
        splitButton.menu = UIMenu(title: "切開這個方塊", children: [
            UIAction(title: "在游標處切開", image: UIImage(systemName: "text.cursor")) { [weak host = self.host] _ in host?.splitActiveText(.cursor) },
            UIAction(title: "每一段切一塊（空行分段）", image: UIImage(systemName: "text.justify.left")) { [weak host = self.host] _ in host?.splitActiveText(.paragraphs) },
            UIAction(title: "每個標題切一塊（# ## ###）", image: UIImage(systemName: "number")) { [weak host = self.host] _ in host?.splitActiveText(.headings) },
            UIMenu(options: .displayInline, children: [
                // v12.17.18（使用者：按了這個選單就關掉）：開關不關選單，打勾直接更新
                UIAction(title: "切完依順序自動連線", image: UIImage(systemName: "arrow.down.to.line"),
                         attributes: .keepsMenuPresented, state: link ? .on : .off) { [weak self] _ in
                    NotebookView.splitAutoLink.toggle()
                    let on = NotebookView.splitAutoLink
                    self?.splitButton.contextMenuInteraction?.updateVisibleMenu { menu in
                        TextBar.setState(menu, title: "切完依順序自動連線", on: on)
                    }
                }
            ])
        ])
        lastBox = box
        lastSize = size
        let alignSymbol = ["text.alignleft", "text.aligncenter", "text.alignright"][min(max(box.align, 0), 2)]
        alignButton.setImage(UIImage(systemName: alignSymbol), for: .normal)
        alignButton.tintColor = .white
        lockButton.setImage(UIImage(systemName: box.isLocked ? "lock.fill" : "lock.open"), for: .normal)
        lockButton.tintColor = box.isLocked ? .systemOrange : .white
        let size = CGSize(width: 24, height: 24)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            let circle = UIBezierPath(ovalIn: CGRect(origin: .zero, size: size).insetBy(dx: 1.5, dy: 1.5))
            box.color.setFill()
            circle.fill()
            UIColor(white: 0.85, alpha: 1).setStroke()
            circle.lineWidth = 1.5
            circle.stroke()
        }
        colorButton.setImage(image.withRenderingMode(.alwaysOriginal), for: .normal)
    }

    /// 每顆至少這麼寬；放不下就滑，不要再擠
    private static let least: CGFloat = 37.5

    override func layoutSubviews() {
        super.layoutSubviews()
        let shown = items.filter { !$0.isHidden }
        guard shown.count > 3 else { return }
        let gap: CGFloat = 12, high = bounds.height, over = bounds.width < preferredWidth - 1
        let count = shown.filter { $0.tag != 900 }.count
        let w = over ? Self.least : (bounds.width - CGFloat(shown.count - count) * gap) / CGFloat(max(count, 1))
        shown[0].frame = CGRect(x: 0, y: 0, width: w, height: high)
        shown[shown.count - 2].frame = CGRect(x: bounds.width - 2 * w, y: 0, width: w, height: high)
        shown[shown.count - 1].frame = CGRect(x: bounds.width - w, y: 0, width: w, height: high)
        stripBox.frame = CGRect(x: w, y: 0, width: max(bounds.width - 3 * w, 0), height: high)
        strip.frame = stripBox.bounds
        var x: CGFloat = 0
        for item in shown[1 ..< shown.count - 2] {
            if item.tag == 900 {
                item.frame = CGRect(x: x + gap / 2 - 0.5, y: 10, width: 1, height: high - 20)
                x += gap
            } else {
                item.frame = CGRect(x: x, y: 0, width: w, height: high)
                x += w
            }
        }
        strip.contentSize = CGSize(width: over ? x : stripBox.bounds.width, height: high)
        strip.isScrollEnabled = over
        strip.delaysContentTouches = over                    // 不用滑的時候，按鈕一碰就有反應
        let most = max(strip.contentSize.width - strip.bounds.width, 0)
        if strip.contentOffset.x > most || strip.contentOffset.x < 0, !strip.isTracking { strip.contentOffset.x = min(max(strip.contentOffset.x, 0), most) }
        refreshFade()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { refreshFade() }

    private func refreshFade() {
        let most = strip.contentSize.width - strip.bounds.width, wide = max(stripBox.bounds.width, 1)
        guard most > 1 else { stripBox.layer.mask = nil; return }
        let edge = NSNumber(value: Double(min(26 / wide, 0.4))), far = NSNumber(value: 1 - edge.doubleValue)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = stripBox.bounds
        fade.locations = [0, edge, far, 1]
        fade.colors = [strip.contentOffset.x > 1 ? 0.0 : 1, 1, 1, strip.contentOffset.x < most - 1 ? 0.0 : 1].map { UIColor(white: 0, alpha: $0).cgColor }
        if stripBox.layer.mask !== fade { stripBox.layer.mask = fade }
        CATransaction.commit()
    }
}
