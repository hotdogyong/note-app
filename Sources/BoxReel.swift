import UIKit

// BoxReel.swift（v12.17.74，使用者：AI 貼過來的很長，預設可以在框裡滑；工具列有開關切換全部顯示；高度可以隨時調）
// 固定高度的文字方塊：TextBox.viewHeight 記看得到多高，內容照樣排成一整張圖，放進這個捲動視圖裡上下滑。
// 只收手指；Pencil 穿過去寫在頁面上。滑到底、滑到頂，或往左右滑的時候，讓給白板。

final class BoxReel: UIScrollView {
    /// 手指最後碰到的那一個（白板、頁面的捲動要問它）
    static weak var touched: BoxReel?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true
        bounces = false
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

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g === panGestureRecognizer { return canTake(panGestureRecognizer) }
        return super.gestureRecognizerShouldBegin(g)
    }

    /// 往這個方向還滑得動嗎（d：手指移動的方向）
    func hasRoom(_ d: CGPoint) -> Bool {
        guard abs(d.y) > abs(d.x) else { return false }
        return d.y < 0 ? contentOffset.y < contentSize.height - bounds.height - 0.5 : contentOffset.y > 0.5
    }

    private func canTake(_ g: UIPanGestureRecognizer) -> Bool {
        let t = g.translation(in: self)
        return hasRoom(abs(t.x) + abs(t.y) > 1 ? t : g.velocity(in: self))
    }

    /// 白板、頁面要開始捲動之前問：這一下是不是在滑方塊裡面
    static func wants(_ g: UIGestureRecognizer) -> Bool {
        guard let r = touched, r.window != nil, r.isUserInteractionEnabled, let pan = g as? UIPanGestureRecognizer,
              pan.numberOfTouches <= 1, r.bounds.contains(g.location(in: r)) else { return false }
        return r.canTake(pan)
    }
}

/// 貼上很長的內容：自動固定高度（頁面座標，以 A4 為準）
enum TallPaste {
    static let over: CGFloat = 800          // 排好超過這麼高才固定
    static let height: CGFloat = 560
    static var on: Bool {
        get { UserDefaults.standard.object(forKey: "tallPasteScroll") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "tallPasteScroll") }
    }

    /// 貼進這個方塊的字夠長就記下來；真的多高要等排好才知道，所以記的是「超過 over 就只顯示 height」
    static func mark(_ box: inout TextBox, pasted: String, k: CGFloat) {
        guard on, pasted.count > 300, box.viewHeight == nil, box.sticky != true, !box.isMarkdownPage else { return }
        box.viewHeight = height * k
        box.viewOver = over * k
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
