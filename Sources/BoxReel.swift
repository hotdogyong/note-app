import UIKit

// BoxReel.swift（v12.17.74，使用者：AI 貼過來的很長，預設可以在框裡滑；工具列有開關切換全部顯示；高度可以隨時調）
// 固定高度的文字方塊：TextBox.viewHeight 記看得到多高，內容照樣排成一整張圖，放進這個捲動視圖裡上下滑。
// 只收手指；Pencil 穿過去寫在頁面上。
// v12.17.76（使用者：滑到底會變成滑白板，要不要先點一下）：先點一下方塊才能在裡面滑（框變亮），滑到底也不會動到白板；
// 再點一下是選取，點旁邊結束。沒點的時候手指在方塊上照樣捲白板。
// 以前每一下都要判斷方向、還有沒有得滑：連續快滑的第二下一碰到還沒有方向，就被判成不滑，整下丟給白板

final class BoxReel: UIScrollView {
    /// 手指最後碰到的那一個（白板、頁面的捲動要問它）
    static weak var touched: BoxReel?
    /// 最後一次被手指帶著動（含放手後的慣性）的時間（v12.17.77）
    var slidAt: CFTimeInterval = 0
    /// 正在滑、慣性還沒停、或剛停下來：這時候碰到是要讓它停、或接著滑，不是「點一下」
    var isSliding: Bool { isDragging || isDecelerating || CACurrentMediaTime() - slidAt < 0.35 }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true
        alwaysBounceVertical = true
        alwaysBounceHorizontal = false
        showsVerticalScrollIndicator = false             // 自己畫一條一直看得到的（TextBoxView.thumb）
        showsHorizontalScrollIndicator = false
        scrollsToTop = false
        contentInsetAdjustmentBehavior = .never
        delaysContentTouches = false
        panGestureRecognizer.maximumNumberOfTouches = 1
        panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue),
                                                  NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 白板、頁面要開始捲動之前問：這一下是不是從正在滑的方塊裡面開始的。是的話整下都留在方塊裡，滑到底也不會變成捲白板
    static func wants(_ g: UIGestureRecognizer) -> Bool {
        guard let r = touched, r.window != nil, r.isUserInteractionEnabled, let pan = g as? UIPanGestureRecognizer,
              pan.numberOfTouches <= 1 else { return false }
        return r.holds(from: pan.location(in: r), moved: pan.translation(in: r))
    }

    /// 手指從方塊裡面開始滑的嗎（現在的位置扣掉移動的距離）
    func holds(from p: CGPoint, moved t: CGPoint) -> Bool {
        bounds.insetBy(dx: -2, dy: -2).contains(CGPoint(x: p.x - t.x, y: p.y - t.y))
    }
}

/// 貼上很長的內容：自動固定高度（頁面座標，以 A4 為準）
enum TallPaste {
    static let over: CGFloat = 900          // 排好超過這麼高才固定（v12.17.77：排版變寬鬆，一起加高；以前 800、560）
    static let height: CGFloat = 640
    static var on: Bool {
        get { UserDefaults.standard.object(forKey: "tallPasteScroll") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "tallPasteScroll") }
    }

    /// 貼進這個方塊的字夠長就記下來；真的多高要等排好才知道，所以記的是「超過 over 就只顯示 height」
    /// fresh：整個方塊都是剛貼的（本來有字的不換樣子），排好真的要滑時套長方塊的預設（v12.17.78）
    static func mark(_ box: inout TextBox, pasted: String, k: CGFloat, fresh: Bool) {
        guard on, pasted.count > 300, box.viewHeight == nil, box.sticky != true, !box.isMarkdownPage else { return }
        box.viewHeight = height * k
        box.viewOver = over * k
        if fresh, TallStyle.load(dark: true) != nil || TallStyle.load(dark: false) != nil { box.tallNew = true }
    }

    /// 粗估就知道一定很長（超過門檻一倍半）：貼上那一刻就用長方塊的樣子，不用等排好才換
    static func surelyTall(_ box: TextBox) -> Bool {
        guard let over = box.viewOver, let width = box.fixedWidth else { return false }
        let perLine = max(width / max(box.fontSize * 0.7, 1), 1)          // 中英文混著、LaTeX 原文比排好的長：抓少一點
        let lines = box.text.split(separator: "\n").reduce(CGFloat(0)) { $0 + max((CGFloat($1.count) / perLine).rounded(.up), 1) }
        return lines * box.fontSize * 1.6 > over * 1.5
    }
}

extension TextBox {
    /// 全部內容有 full 高（含留白，頁面座標）：要固定高度的話看得到多高；全部顯示就是 nil
    func window(_ full: CGFloat) -> CGFloat? {
        guard let h = viewHeight, sticky != true, !isMarkdownPage, full > max(viewOver ?? 0, h + 24) else { return nil }
        return h
    }

    /// 整個方塊放大縮小：固定的高度跟著
    mutating func scaleView(_ k: CGFloat) {
        viewHeight = viewHeight.map { $0 * k }
        viewOver = viewOver.map { $0 * k }
    }
}
