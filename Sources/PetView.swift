import UIKit

// PetView.swift（v12.17.71）：畫面上的那一隻、牠說話的泡泡。
// ・放在整個視窗的最上面一層，只有寵物和泡泡接得到手指，其他地方照常點得到後面。
// ・Pencil 永遠穿過去：寫字不會點到牠。寫到牠旁邊，牠自己跑開；停筆一陣子再走回來。
// ・換格子的動畫交給系統在背景播（CALayer），不占主執行緒，寫字不會變慢。

/// 會動的那一隻：圖層裡放整張動作圖，一次只露出其中一格
final class PetSprite: UIView {
    private let figure = CALayer()
    private let snore = CALayer()
    /// 戴在頭上的（v12.17.74；PetWear.swift）：每一格跟著頭頂走
    private let hat = CALayer()
    private var item: PetHat?
    private var wear = PetWear()
    private(set) var sheet: PetSheet?
    private var staying = PetAction.idle
    private var walking: PetAction?
    private var playing = false
    private var sleeping = false
    private var token = 0
    private var turn = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        let still: [String: CAAction] = ["contents": NSNull(), "contentsRect": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
        figure.actions = still
        figure.contentsGravity = .resize
        figure.anchorPoint = CGPoint(x: 0.5, y: 1)             // 呼吸的時候腳不動
        layer.addSublayer(figure)
        hat.actions = still
        hat.contentsGravity = .resizeAspect
        hat.isHidden = true
        figure.addSublayer(hat)                                // 睡覺時一起呼吸
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 換一張動作圖、換大小（腳的位置不動）
    func show(_ sheet: PetSheet, height: CGFloat) {
        let feet = CGPoint(x: frame.midX, y: frame.maxY)
        let size = CGSize(width: (height * PetSheet.cell.width / PetSheet.cell.height).rounded(), height: height)
        self.sheet = sheet
        bounds = CGRect(origin: .zero, size: size)
        center = CGPoint(x: feet.x, y: feet.y - size.height / 2)
        figure.bounds = bounds
        figure.position = CGPoint(x: size.width / 2, y: size.height)
        figure.contents = sheet.image
        fitHat()
        resume()
    }

    /// 戴上、拿掉
    func dress(_ new: PetWear?) {
        wear = new ?? PetWear()
        item = PetHat.find(wear.hat)
        hat.isHidden = item == nil
        hat.contents = item.map { PetHatArt.image($0).cgImage } ?? nil
        fitHat()
        resume()
    }

    private func fitHat() {
        guard let item = item, let sheet = sheet else { return }
        let side = PetHatArt.side(item, wear, sheet, width: bounds.width)
        hat.bounds = CGRect(x: 0, y: 0, width: side, height: side)
    }

    private func hatPoint(_ action: PetAction, _ frame: Int) -> CGPoint {
        guard let item = item, let sheet = sheet else { return .zero }
        return PetHatArt.center(item, wear, sheet, action, frame, in: bounds.size)
    }

    /// 停在某個動作的第一格
    private func pose(_ action: PetAction) {
        guard let sheet = sheet else { return }
        figure.removeAnimation(forKey: "act")
        hat.removeAnimation(forKey: "act")
        figure.contentsRect = sheet.rect(action, 0)
        hat.position = hatPoint(action, 0)
    }

    /// 開始播；帽子照同樣的時間換位置。回傳一輪幾秒。keep：做完停在最後一格，等接下來的動作（play）
    @discardableResult
    private func start(_ action: PetAction, times: Float, keep: Bool = false) -> Double {
        guard let a = cycle(action) else { return 0 }
        a.repeatCount = times
        a.isRemovedOnCompletion = times == 1 && !keep          // 做一輪就好的：做完自己拿掉，回到站著的那一格
        let now = figure.convertTime(CACurrentMediaTime(), from: nil)
        a.beginTime = now
        figure.add(a, forKey: "act")
        guard item != nil else { return a.duration }
        let move = CAKeyframeAnimation(keyPath: "position")
        move.values = action.times.indices.map { NSValue(cgPoint: hatPoint(action, $0)) }
        move.keyTimes = a.keyTimes
        move.calculationMode = .discrete
        move.duration = a.duration
        move.repeatCount = times
        move.beginTime = now
        move.isRemovedOnCompletion = a.isRemovedOnCompletion
        move.preferredFrameRateRange = a.preferredFrameRateRange
        hat.add(move, forKey: "act")
        return a.duration
    }

    /// 真的有畫東西的範圍（在上一層的座標）；走路中用現在看得到的位置
    var bodyFrame: CGRect {
        let now = layer.presentation()?.frame ?? frame
        let b = sheet?.body ?? CGRect(x: 0.2, y: 0.05, width: 0.6, height: 0.95)
        return CGRect(x: now.minX + b.minX * now.width, y: now.minY + b.minY * now.height,
                      width: b.width * now.width, height: b.height * now.height)
    }

    // MARK: 動作

    private func cycle(_ action: PetAction) -> CAKeyframeAnimation? {
        guard let sheet = sheet else { return nil }
        let times = action.times
        let total = times.reduce(0, +)
        var rects: [NSValue] = []
        var keys: [NSNumber] = [0]
        var t = 0.0
        for (i, d) in times.enumerated() {
            rects.append(NSValue(cgRect: sheet.rect(action, i)))
            t += d
            keys.append(NSNumber(value: t / total))
        }
        keys[keys.count - 1] = 1
        let a = CAKeyframeAnimation(keyPath: "contentsRect")
        a.values = rects
        a.keyTimes = keys
        a.calculationMode = .discrete
        a.duration = total
        a.isRemovedOnCompletion = false
        a.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 30, preferred: 15)   // 一秒才換幾格，不用讓整個畫面跑 60、120
        return a
    }

    private func loop() {
        let action = walking ?? staying
        turn += 1
        pose(action)
        if walking != nil {
            start(action, times: .infinity)
        } else {
            again(action, turn)
        }
    }

    /// 做一輪、站一下、再做一輪。站著的時候動畫整個拿掉（v12.17.85）：以前動畫一直掛著，
    /// 就算這幾秒什麼都沒動，系統每秒還是要更新畫面 15 次，看書的時候螢幕和顯示卡都休息不到
    private func again(_ action: PetAction, _ mine: Int) {
        guard turn == mine, !UIAccessibility.isReduceMotionEnabled else { return }
        if PowerLog.hot || window == nil || superview?.isHidden == true {
            later(window == nil ? 1 : 5, mine) { $0.again(action, mine) }      // 太熱、藏起來了：先站著，過一下再看
            return
        }
        if Self.oldLoop {                                      // 自動測試比較用：以前一直掛著
            start(action, times: .infinity)
            return
        }
        // 做完要自己拿掉：系統等到下一次畫面有變動才會拿，這段時間照樣一直更新
        later(start(action, times: 1), mine) {
            $0.pose(action)
            $0.later(action.pause, mine) { $0.again(action, mine) }
        }
    }
    static var oldLoop = false

    /// 過幾秒做；這段時間換了動作就不做
    private func later(_ seconds: Double, _ mine: Int, _ work: @escaping @MainActor (PetSprite) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.turn == mine else { return }
            work(self)
        }
    }

    /// 一直做這個動作（同一個就不用重來）
    func stay(_ action: PetAction) {
        guard staying != action || sleeping else { return }
        staying = action
        wake()
        if !playing { loop() }
    }

    /// 走路中（nil：停下來）
    func walk(_ action: PetAction?) {
        guard walking != action else { return }
        walking = action
        token += 1
        playing = false
        wake()
        loop()
    }

    /// 做幾輪就回到原本的動作
    func play(_ action: PetAction, times: Int) {
        guard walking == nil, sheet != nil else { return }
        wake()
        token += 1
        turn += 1
        let mine = token
        playing = true
        pose(action)
        let once = start(action, times: Float(times), keep: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + once * Double(times)) { [weak self] in
            guard let self = self, self.token == mine else { return }
            self.playing = false
            self.loop()
        }
    }

    /// 睡著了：站著不動、慢慢呼吸、冒 Z
    func sleep() {
        guard !sleeping, walking == nil, !playing, sheet != nil else { return }
        sleeping = true
        turn += 1
        pose(.idle)
        showSnore()
        breathe(turn, times: 6, first: true)
    }

    /// 呼吸幾次、冒幾輪 Z，然後靜靜睡一陣子（頭上留著 z z z），過一會兒再呼吸兩次（v12.17.85）。
    /// 以前從睡著開始一直動：看書看半小時沒碰螢幕，畫面就半小時每秒更新 20 次
    private func breathe(_ mine: Int, times: Int, first: Bool = false) {
        guard sleeping, turn == mine else { return }
        guard !UIAccessibility.isReduceMotionEnabled, !PowerLog.hot, window != nil, superview?.isHidden != true else {
            later(20, mine) { $0.breathe(mine, times: 2) }
            return
        }
        let breath = CABasicAnimation(keyPath: "transform.scale.y")
        breath.fromValue = 1
        breath.toValue = 0.965
        breath.duration = 1.9
        breath.autoreverses = true
        breath.repeatCount = Float(times)
        breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        breath.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 30, preferred: 15)
        figure.add(breath, forKey: "breath")
        var end = 3.8 * Double(times)
        for (i, z) in (snore.sublayers ?? []).enumerated() { end = max(end, floatUp(z, i, times: times, first: first)) }
        later(end + 0.05, mine) {                              // 做完自己拿掉（同上）
            $0.figure.removeAnimation(forKey: "breath")
            $0.snore.sublayers?.forEach { $0.removeAnimation(forKey: "z") }
        }
        later(end + 34, mine) { $0.breathe(mine, times: 2) }
    }

    /// 一個 z 往上飄 times 輪；飄完回到頭上的位置慢慢出現。回傳一共幾秒
    private func floatUp(_ z: CALayer, _ i: Int, times: Int, first: Bool) -> Double {
        let b = sheet?.body ?? .zero
        let start = CGPoint(x: bounds.width * min(b.maxX, 0.82), y: bounds.height * max(b.minY, 0.04) + 12)
        let rise = CAKeyframeAnimation(keyPath: "position")
        rise.values = [NSValue(cgPoint: start), NSValue(cgPoint: CGPoint(x: start.x + 9, y: start.y - 14)), NSValue(cgPoint: CGPoint(x: start.x + 14, y: start.y - 32))]
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 0]
        let round = CAAnimationGroup()
        round.animations = [rise, fade]
        round.duration = 3.6
        round.repeatCount = Float(times)
        round.beginTime = 0.4 + Double(i) * 1.2
        let hide = CAKeyframeAnimation(keyPath: "opacity")     // 停在頭上的先淡掉；還沒輪到、剛飄完的看不見
        hide.duration = 3.6 * Double(times) + 2.8
        hide.values = [first ? 0 : z.opacity, 0, 0]
        hide.keyTimes = [0, NSNumber(value: 0.4 / hide.duration), 1]
        let back = CABasicAnimation(keyPath: "opacity")
        back.fromValue = 0
        back.toValue = z.opacity
        back.beginTime = hide.duration
        back.duration = 0.8
        let all = CAAnimationGroup()
        all.animations = [hide, round, back]
        all.duration = hide.duration + 0.8
        all.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 30, preferred: 15)
        z.add(all, forKey: "z")
        return all.duration
    }

    private func wake() {
        guard sleeping else { return }
        sleeping = false
        figure.removeAnimation(forKey: "breath")
        snore.removeFromSuperlayer()
        snore.sublayers?.forEach { $0.removeFromSuperlayer() }
    }

    private func showSnore() {
        let b = sheet?.body ?? .zero
        snore.frame = bounds
        layer.addSublayer(snore)
        for i in 0 ..< 3 {
            let z = CATextLayer()
            let size = bounds.height * (0.115 + 0.035 * CGFloat(i))
            z.string = "z"
            z.font = UIFont.systemFont(ofSize: size, weight: .heavy)
            z.fontSize = size
            z.contentsScale = 3
            z.foregroundColor = UIColor(red: 0.52, green: 0.56, blue: 0.93, alpha: 1).cgColor
            z.bounds = CGRect(x: 0, y: 0, width: size, height: size * 1.3)
            // 靜靜睡的時候停在這裡：三個 z 由小到大往右上排
            let step = CGFloat(i)
            z.position = CGPoint(x: bounds.width * min(b.maxX, 0.82) + 1 + step * 6, y: bounds.height * max(b.minY, 0.04) + 8 - step * 13)
            z.opacity = 0.9 - 0.12 * Float(i)
            snore.addSublayer(z)
        }
    }

    /// 冒一顆愛心（摸牠的時候）
    func heart() { pop("♥") }

    /// 冒一串（節日、帶東西回來）
    func shower(_ face: String, _ count: Int) {
        for i in 0 ..< count {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2 * Double(i)) { [weak self] in self?.pop(face) }
        }
    }

    func pop(_ face: String) {
        let b = sheet?.body ?? CGRect(x: 0.2, y: 0.05, width: 0.6, height: 0.95)
        let size = bounds.height * CGFloat.random(in: 0.13 ... 0.2)
        let h = CATextLayer()
        h.string = face
        h.font = UIFont.systemFont(ofSize: size)
        h.fontSize = size
        h.alignmentMode = .center
        h.contentsScale = 3
        h.foregroundColor = UIColor(red: 1, green: 0.36, blue: 0.5, alpha: 1).cgColor
        h.bounds = CGRect(x: 0, y: 0, width: size * 1.4, height: size * 1.4)
        let from = CGPoint(x: bounds.width * (b.midX + CGFloat.random(in: -0.24 ... 0.24)), y: bounds.height * (b.minY + 0.16))
        let to = CGPoint(x: from.x + CGFloat.random(in: -16 ... 16), y: from.y - bounds.height * 0.5)
        h.position = to
        h.opacity = 0
        layer.addSublayer(h)
        let rise = CABasicAnimation(keyPath: "position")
        rise.fromValue = NSValue(cgPoint: from)
        rise.toValue = NSValue(cgPoint: to)
        rise.timingFunction = CAMediaTimingFunction(name: .easeOut)
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.15, 0.6, 1]
        let group = CAAnimationGroup()
        group.animations = [rise, fade]
        group.duration = 1.3
        h.add(group, forKey: "heart")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { h.removeFromSuperlayer() }
    }

    /// 現在有幾顆愛心（自動測試用）
    /// 給自動測試看：現在在做什麼動作、戴著的東西在哪裡
    var testAction: PetAction { walking ?? staying }
    /// 這一刻身上有沒有動畫掛著（v12.17.85：站著、靜靜睡的時候要沒有）
    var testMoving: Bool { ([figure, hat] + (snore.sublayers ?? [])).contains { $0.animationKeys()?.isEmpty == false } }
    var testHat: CGRect? { hatFrame }

    /// 戴著的東西在畫面上的位置；沒戴是 nil
    var hatFrame: CGRect? {
        guard !hat.isHidden, sheet != nil else { return nil }
        return figure.convert(hat.frame, to: layer).offsetBy(dx: center.x - bounds.midX, dy: center.y - bounds.midY)
    }
    /// 連戴著的東西一起算（泡泡不要蓋到帽子）
    var fullFrame: CGRect { hatFrame.map { bodyFrame.union($0) } ?? bodyFrame }
    var hearts: Int { (layer.sublayers ?? []).filter { $0.animation(forKey: "heart") != nil }.count }

    /// 從頭開始播（換圖、App 從背景回來時系統會把動畫拿掉）
    func resume() {
        token += 1
        playing = false
        if sleeping {
            wake()
            sleep()
        } else {
            loop()
        }
    }
}

/// 寵物腳邊的倒數（v12.17.73）：一圈慢慢變短的環＋剩幾分鐘。念書橘色、休息綠色、暫停灰色
final class PetClock: UIView {
    enum Kind { case focus, rest, paused }
    struct State: Equatable {
        var text: String
        var left: Double                                       // 還剩幾分之幾
        var kind: Kind
    }

    private(set) var state: State?
    private static let height: CGFloat = 28
    private static let ring: CGFloat = 7.5
    private static let font = UIFont.monospacedDigitSystemFont(ofSize: 13.5, weight: .semibold)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        isHidden = true
        isUserInteractionEnabled = false                       // 點到這裡由寵物那邊分辨
        contentMode = .redraw
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.16
        layer.shadowRadius = 5
        layer.shadowOffset = CGSize(width: 0, height: 2)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: PetClock, _: UITraitCollection) in view.setNeedsDisplay() }
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(_ new: State?) {
        guard state != new else { return }
        state = new
        isHidden = new == nil
        guard let s = new else { return }
        let text = (s.text as NSString).size(withAttributes: [.font: Self.font])
        let size = CGSize(width: ceil(Self.height / 2 + Self.ring + 6 + text.width + 11), height: Self.height)
        if bounds.size != size {
            bounds = CGRect(origin: .zero, size: size)
            layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: size.height / 2).cgPath
        }
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let s = state else { return }
        let h = bounds.height
        let shape = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerRadius: h / 2)
        UIColor.secondarySystemGroupedBackground.setFill()
        shape.fill()
        UIColor.separator.setStroke()
        shape.lineWidth = 0.7
        shape.stroke()
        let center = CGPoint(x: h / 2, y: h / 2)
        let track = UIBezierPath(arcCenter: center, radius: Self.ring, startAngle: 0, endAngle: .pi * 2, clockwise: true)
        track.lineWidth = 3.4
        UIColor.systemFill.setStroke()
        track.stroke()
        if s.left > 0.002 {
            let arc = UIBezierPath(arcCenter: center, radius: Self.ring, startAngle: -.pi / 2, endAngle: -.pi / 2 + .pi * 2 * min(s.left, 1), clockwise: true)
            arc.lineWidth = 3.4
            arc.lineCapStyle = .round
            (s.kind == .focus ? UIColor.systemOrange : s.kind == .rest ? UIColor.systemGreen : UIColor.systemGray).setStroke()
            arc.stroke()
        }
        let text = s.text as NSString
        let size = text.size(withAttributes: [.font: Self.font])
        text.draw(at: CGPoint(x: h / 2 + Self.ring + 6, y: (h - size.height) / 2),
                  withAttributes: [.font: Self.font, .foregroundColor: s.kind == .paused ? UIColor.secondaryLabel : UIColor.label])
    }
}

/// 說話的泡泡：可以帶一張圖、幾顆按鈕
final class PetBubble: UIView {
    enum Tail { case down, left, right }

    /// 外面留一圈給尖角
    static let edge: CGFloat = 11
    private static let pad: CGFloat = 13

    private let label = UILabel()
    private let small = UILabel()
    /// 帶回來的東西：文字上面一個大大的圖
    private let face = UILabel()
    var words: String { label.text ?? "" }
    func testPress(_ i: Int) { if buttons.indices.contains(i) { buttons[i].sendActions(for: .primaryActionTriggered) } }
    private let picture = UIView()
    private var buttons: [UIButton] = []
    private var tail = Tail.down
    private var tailAt: CGFloat = 0

    init(_ say: PetSay, maxWidth: CGFloat, pick: @escaping (PetSay.Choice?) -> Void) {
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 9
        layer.shadowOffset = CGSize(width: 0, height: 3)

        label.text = say.text
        label.font = .systemFont(ofSize: 15.5, weight: .medium)
        label.textColor = .label
        label.numberOfLines = 0
        addSubview(label)
        small.text = say.small
        small.font = .systemFont(ofSize: 12.5)
        small.textColor = .secondaryLabel
        small.numberOfLines = 0
        addSubview(small)
        face.text = say.face
        face.font = .systemFont(ofSize: 46)
        addSubview(face)
        if let image = say.image?.cgImage {
            picture.layer.contents = image
            picture.layer.contentsGravity = .resize
            picture.layer.cornerRadius = 9
            picture.layer.masksToBounds = true
            picture.layer.borderWidth = 0.5
            picture.layer.borderColor = UIColor.gray.withAlphaComponent(0.5).cgColor
            addSubview(picture)
            if let first = say.choices.first {
                picture.addGestureRecognizer(PetTap { pick(first) })
            }
        }
        for (i, choice) in say.choices.enumerated() {
            var c = i == 0 && !say.equal ? UIButton.Configuration.filled() : UIButton.Configuration.tinted()
            c.cornerStyle = .capsule
            c.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 13, bottom: 7, trailing: 13)
            c.attributedTitle = AttributedString(choice.title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 14, weight: .semibold)]))
            let b = UIButton(configuration: c, primaryAction: UIAction { _ in pick(choice) })
            addSubview(b)
            buttons.append(b)
        }
        addGestureRecognizer(PetTap { pick(nil) })             // 點泡泡的空白處：收起來
        arrange(maxWidth, picture: say.image)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 排好裡面的東西，算出大小
    private func arrange(_ maxWidth: CGFloat, picture image: UIImage?) {
        let limit = maxWidth - 2 * Self.edge - 2 * Self.pad
        let gap: CGFloat = 8
        let text = label.sizeThatFits(CGSize(width: limit, height: 2000))
        let hasSmall = !(small.text ?? "").isEmpty
        let note = hasSmall ? small.sizeThatFits(CGSize(width: limit, height: 2000)) : .zero
        let sizes = buttons.map { $0.intrinsicContentSize }
        let oneLine = sizes.reduce(0) { $0 + $1.width } + gap * CGFloat(max(sizes.count - 1, 0))
        var width = max(text.width, note.width, min(oneLine, limit))
        if image != nil { width = limit }
        width = min(ceil(width), limit)
        let left = Self.edge + Self.pad
        var y = left
        if let image = image, image.size.width > 0 {
            // 整頁太高：只露上面那一段
            let full = width * image.size.height / image.size.width
            let shown = min(full, 215)
            picture.frame = CGRect(x: left, y: y, width: width, height: shown)
            picture.layer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: shown / max(full, 1))
            y += shown + 9
        }
        if !(face.text ?? "").isEmpty {
            let s = face.intrinsicContentSize
            face.frame = CGRect(x: left - 3, y: y - 4, width: s.width, height: s.height)
            y += s.height
        }
        label.frame = CGRect(x: left, y: y, width: width, height: ceil(text.height))
        y += ceil(text.height)
        if hasSmall {
            y += 5
            small.frame = CGRect(x: left, y: y, width: width, height: ceil(note.height))
            y += ceil(note.height)
        }
        if !buttons.isEmpty {
            y += 11
            var x = left
            var line: CGFloat = 0
            for (b, s) in zip(buttons, sizes) {
                if x > left, x + s.width > left + width + 0.5 {    // 一排放不下就換行
                    x = left
                    y += line + gap
                    line = 0
                }
                b.frame = CGRect(x: x, y: y, width: min(s.width, width), height: s.height)
                x += s.width + gap
                line = max(line, s.height)
            }
            y += line
        }
        bounds = CGRect(x: 0, y: 0, width: width + 2 * left, height: y + left)
    }

    /// 尖角朝哪裡、在那一邊的哪個位置（自己的座標）
    func point(_ side: Tail, at position: CGFloat) {
        tail = side
        let length = side == .down ? bounds.width : bounds.height
        tailAt = min(max(position, Self.edge + 28), length - Self.edge - 28)
        layer.shadowPath = outline().cgPath
        setNeedsDisplay()
    }

    private func outline() -> UIBezierPath {
        let r = bounds.insetBy(dx: Self.edge, dy: Self.edge)
        let path = UIBezierPath(roundedRect: r, cornerRadius: 18)
        let tip = UIBezierPath()
        switch tail {
        case .down:
            tip.move(to: CGPoint(x: tailAt - 9, y: r.maxY - 1))
            tip.addQuadCurve(to: CGPoint(x: tailAt, y: r.maxY + 9), controlPoint: CGPoint(x: tailAt - 2, y: r.maxY + 2))
            tip.addQuadCurve(to: CGPoint(x: tailAt + 9, y: r.maxY - 1), controlPoint: CGPoint(x: tailAt + 2, y: r.maxY + 2))
        case .left:
            tip.move(to: CGPoint(x: r.minX + 1, y: tailAt - 9))
            tip.addQuadCurve(to: CGPoint(x: r.minX - 9, y: tailAt), controlPoint: CGPoint(x: r.minX - 2, y: tailAt - 2))
            tip.addQuadCurve(to: CGPoint(x: r.minX + 1, y: tailAt + 9), controlPoint: CGPoint(x: r.minX - 2, y: tailAt + 2))
        case .right:
            tip.move(to: CGPoint(x: r.maxX - 1, y: tailAt - 9))
            tip.addQuadCurve(to: CGPoint(x: r.maxX + 9, y: tailAt), controlPoint: CGPoint(x: r.maxX + 2, y: tailAt - 2))
            tip.addQuadCurve(to: CGPoint(x: r.maxX - 1, y: tailAt + 9), controlPoint: CGPoint(x: r.maxX + 2, y: tailAt + 2))
        }
        tip.close()
        return UIBezierPath(cgPath: path.cgPath.union(tip.cgPath))
    }

    override func draw(_ rect: CGRect) {
        let path = outline()
        UIColor.secondarySystemGroupedBackground.setFill()
        path.fill()
        UIColor.separator.setStroke()
        path.lineWidth = 0.7
        path.stroke()
    }
}

/// 點一下做一件事
private final class PetTap: UITapGestureRecognizer {
    private let run: @MainActor () -> Void

    init(_ run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(target: nil, action: nil)
        addTarget(self, action: #selector(fire))
    }

    @objc private func fire() { run() }
}

/// 蓋在整個視窗上的那一層
final class PetHostView: UIView, UIGestureRecognizerDelegate {
    let pet = PetSprite(frame: CGRect(x: 0, y: 0, width: 96, height: 104))
    /// 一起出來的另一隻（v12.17.74）：站在旁邊、跟著走；沒有的時候藏起來
    let buddy = PetSprite(frame: CGRect(x: 0, y: 0, width: 96, height: 104))
    private var follower: UIViewPropertyAnimator?
    private weak var speaker: PetSprite?
    private let clock = PetClock()
    /// 右邊被日誌面板佔掉多寬
    private var inset: CGFloat = 0
    private var bubble: PetBubble?
    private var bubbleToken = 0
    private var mover: UIViewPropertyAnimator?
    private var dragging = false
    private var stroking: Timer?
    private var grip = CGPoint.zero
    /// 站的位置（可以站的範圍的幾分之幾）
    private var spot = CGPoint(x: 0.86, y: 1)
    private var laid = CGSize.zero
    /// 寫字時跑開了，停筆之後要走回去
    private(set) var away = false
    /// 球、點心（v12.17.73；PetPlay.swift）
    private(set) lazy var toys = PetToyBox(self)
    var isPlaying: Bool { toys.isOut }

    var isMoving: Bool { dragging || mover != nil || stroking != nil }
    var isTalking: Bool { bubble != nil }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        buddy.isHidden = true
        addSubview(buddy)
        addSubview(pet)
        pet.addSubview(clock)                                  // 跟著牠一起走
        let fingers = [NSNumber(value: UITouch.TouchType.direct.rawValue), NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.allowedTouchTypes = fingers
        pet.addGestureRecognizer(tap)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
        pan.allowedTouchTypes = fingers
        pan.maximumNumberOfTouches = 1
        pet.addGestureRecognizer(pan)
        let press = UILongPressGestureRecognizer(target: self, action: #selector(stroke(_:)))
        press.allowedTouchTypes = fingers
        press.minimumPressDuration = 0.35
        press.allowableMovement = 30
        press.delegate = self
        pet.addGestureRecognizer(press)
        let tap2 = UITapGestureRecognizer(target: self, action: #selector(buddyTapped))
        tap2.allowedTouchTypes = fingers
        buddy.addGestureRecognizer(tap2)
        let pan2 = UIPanGestureRecognizer(target: self, action: #selector(dragBuddy(_:)))
        pan2.allowedTouchTypes = fingers
        pan2.maximumNumberOfTouches = 1
        buddy.addGestureRecognizer(pan2)
    }

    /// 摸著摸著要拖走也可以
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        g === outside || g is UILongPressGestureRecognizer && other is UIPanGestureRecognizer && other.view === pet
    }

    // MARK: 點旁邊就收起泡泡（v12.17.74，使用者）

    /// 裝在整個視窗上，只看不搶：點到的東西照樣有反應
    private lazy var outside: UITapGestureRecognizer = {
        let g = UITapGestureRecognizer(target: self, action: #selector(tappedOutside))
        g.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue), NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        g.cancelsTouchesInView = false
        g.delaysTouchesEnded = false
        g.delegate = self
        return g
    }()

    override func willMove(toWindow new: UIWindow?) {
        super.willMove(toWindow: new)
        outside.view?.removeGestureRecognizer(outside)
        new?.addGestureRecognizer(outside)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        g !== outside || isOutside(touch.location(in: self))
    }

    /// 泡泡開著，而且不是點在泡泡、寵物、球上面
    func isOutside(_ p: CGPoint) -> Bool {
        guard let b = bubble, !isHidden, !b.frame.insetBy(dx: PetBubble.edge, dy: PetBubble.edge).contains(p) else { return false }
        if let t = toys.toy, t.frame.insetBy(dx: -12, dy: -12).contains(p) { return false }
        return !sprites.contains { $0.bodyFrame.insetBy(dx: -8, dy: -8).contains(p) }
    }

    @objc func tappedOutside() {
        close()
        PetCenter.shared.touchedAt = PetCenter.now()           // 兩隻聊到一半：一起停
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 只有寵物和泡泡接手指；Pencil 一律穿過去
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01 else { return nil }
        if let pad = pad {                                     // 雷射筆：Pencil 也給光點用，「不玩了」一定按得到
            if quit.frame.insetBy(dx: -10, dy: -10).contains(point) { return quit }
            return pad
        }
        if event?.allTouches?.contains(where: { $0.type == .pencil }) == true { return nil }
        if let b = bubble, b.frame.insetBy(dx: PetBubble.edge, dy: PetBubble.edge).contains(point) {
            return b.hitTest(convert(point, to: b), with: event) ?? b
        }
        if let t = toys.toy, t.frame.insetBy(dx: -8, dy: -8).contains(point) { return t }
        if let c = clockFrame, c.insetBy(dx: -6, dy: -8).contains(point) { return pet }
        if let cut = hiding { return cut.insetBy(dx: -12, dy: -12).contains(point) ? pet : nil }
        if pet.bodyFrame.insetBy(dx: -8, dy: -8).contains(point) { return pet }
        return paired && buddy.bodyFrame.insetBy(dx: -6, dy: -6).contains(point) ? buddy : nil
    }

    // MARK: 兩隻一起（v12.17.74）

    var paired: Bool { !buddy.isHidden }
    var sprites: [PetSprite] { paired ? [pet, buddy] : [pet] }
    /// 兩隻加起來的範圍
    var pack: CGRect { paired ? pet.bodyFrame.union(buddy.bodyFrame) : pet.bodyFrame }
    func home(of s: PetSprite) -> CGPoint { s === buddy ? beside(home) : home }

    /// 請另一隻出來、換一隻、回去
    func setBuddy(_ sheet: PetSheet?, height: CGFloat, wear: PetWear?) {
        guard let sheet = sheet else {
            buddy.isHidden = true
            follower?.stopAnimation(true)
            follower = nil
            return
        }
        let new = buddy.isHidden || buddy.sheet?.id != sheet.id
        buddy.show(sheet, height: height)
        buddy.dress(wear)
        guard new else { return }
        buddy.isHidden = false
        buddy.center = beside(pet.center)
        buddy.alpha = 0
        UIView.animate(withDuration: 0.3) { self.buddy.alpha = 1 }
    }

    /// 站在主角旁邊、靠畫面中間那一側；倒數在那一側就再過去一點
    private func beside(_ center: CGPoint) -> CGPoint {
        let a = pet.sheet?.body ?? CGRect(x: 0.2, y: 0.05, width: 0.6, height: 0.95)
        let b = buddy.sheet?.body ?? a
        let size = pet.bounds.size
        let side: CGFloat = center.x > area.midX ? -1 : 1
        var gap = (side > 0 ? a.maxX - 0.5 + 0.5 - b.minX : 0.5 - a.minX + b.maxX - 0.5) * size.width + 8
        if !clock.isHidden, (clock.center.x > size.width / 2) == (side > 0) { gap += clock.bounds.width + 6 }
        return clamp(CGPoint(x: center.x + side * gap, y: center.y + (a.maxY - b.maxY) * size.height))
    }

    /// 走到主角旁邊
    func callBuddy(speed: CGFloat = 220) {
        guard paired else { return }
        follow(to: beside(pet.center), speed: speed)
    }

    /// 站的地方不對（話講到一半停下來、主角被拖走）就走過去
    func tidyBuddy() {
        guard paired, follower == nil, !isMoving, !isTalking, hiding == nil else { return }
        let to = beside(pet.center)
        if hypot(to.x - buddy.center.x, to.y - buddy.center.y) > 8 { follow(to: to, speed: 130) }
    }

    private func follow(to: CGPoint, speed: CGFloat, curve: UIView.AnimationCurve = .linear) {
        follower?.stopAnimation(true)
        follower = nil
        let far = hypot(to.x - buddy.center.x, to.y - buddy.center.y)
        guard far > 3 else {
            buddy.walk(nil)
            return
        }
        buddy.walk(to.x >= buddy.center.x ? .runRight : .runLeft)
        let a = UIViewPropertyAnimator(duration: Double(far / speed), curve: curve) { [buddy] in buddy.center = to }
        a.addCompletion { [weak self] _ in
            self?.follower = nil
            self?.buddy.walk(nil)
        }
        follower = a
        a.startAnimation()
    }

    @objc private func buddyTapped() { PetCenter.shared.buddyTapped() }

    /// 拖另一隻：放開就自己走回主角旁邊
    @objc private func dragBuddy(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            follower?.stopAnimation(true)
            follower = nil
            stopPlaying()
            close()
            grip = CGPoint(x: buddy.center.x - p.x, y: buddy.center.y - p.y)
        case .changed:
            buddy.center = clamp(CGPoint(x: p.x + grip.x, y: p.y + grip.y))
            let v = g.velocity(in: self).x
            if v > 70 { buddy.walk(.runRight) } else if v < -70 { buddy.walk(.runLeft) }
        case .ended, .cancelled, .failed:
            buddy.walk(nil)
            callBuddy(speed: 330)
        default: break
        }
    }

    // MARK: 躲貓貓（v12.17.74）

    /// 躲著的時候露出來的那一塊；沒在躲是 nil
    private(set) var hiding: CGRect?
    private var hidBehind: UUID?
    private let cover = CALayer()

    /// 躲起來：首頁躲在某一本的封面後面，沒有封面（或在筆記本裡）就躲在畫面邊邊。露出多少＝peek
    func hide(peek: CGFloat = 0.45) {
        toys.clear()
        stopMoving()
        close()
        let b = body(pet), size = pet.bounds.size
        let tall = b.height * size.height
        let room = CGRect(x: 0, y: safeAreaInsets.top + 60, width: bounds.width - inset, height: bounds.height - safeAreaInsets.top - 120)
        let cards = PetSpots.cards.map { ($0.key, convert($0.value, from: nil)) }
            .filter { room.contains(CGPoint(x: $0.1.midX, y: $0.1.minY - tall * 0.3)) && room.contains(CGPoint(x: $0.1.midX, y: $0.1.midY)) && $0.1.width > b.width * size.width }
        hidBehind = nil
        if let (id, card) = cards.randomElement() {
            hidBehind = id
            let half = b.width * size.width / 2 + 4
            hideX = CGFloat.random(in: (card.minX + half) ... max(card.maxX - half, card.minX + half + 1)) - card.minX
            hide(behind: card, peek: peek)
        } else {
            let left = Bool.random()
            let y = CGFloat.random(in: (room.minY + size.height / 2) ... max(room.maxY - size.height / 2, room.minY + size.height / 2 + 1))
            let show = b.width * size.width * (peek + 0.1)
            pet.center = CGPoint(x: left ? show - (b.maxX - 0.5) * size.width : room.maxX - show + (0.5 - b.minX) * size.width, y: y)
            cover.frame = pet.bounds
            hiding = CGRect(x: left ? 0 : room.maxX - show, y: y + (b.minY - 0.5) * size.height, width: show, height: tall)
        }
        cover.backgroundColor = UIColor.black.cgColor
        pet.layer.mask = hidBehind == nil ? nil : cover
        pet.alpha = 0
        UIView.animate(withDuration: 0.35) { self.pet.alpha = 1 }
        away = true
    }

    private var hideX: CGFloat = 0

    private func hide(behind card: CGRect, peek: CGFloat) {
        let b = body(pet), size = pet.bounds.size
        let shown = b.height * size.height * peek
        let x = card.minX + hideX
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pet.center = CGPoint(x: x - (b.midX - 0.5) * size.width, y: card.minY - shown + (0.5 - b.minY) * size.height)
        // 帽子會超出去一點，上面和左右多留
        cover.frame = CGRect(x: -size.width, y: -size.height, width: size.width * 3, height: size.height + b.minY * size.height + shown)
        CATransaction.commit()
        hiding = CGRect(x: x - b.width * size.width / 2, y: card.minY - shown, width: b.width * size.width, height: shown)
    }

    /// 首頁捲動了：跟著那一本走；那一本不見了就自己出來
    func hideFollow(_ id: UUID, _ frame: CGRect?) {
        guard hiding != nil, hidBehind == id else { return }
        if let f = frame { hide(behind: convert(f, from: nil), peek: 0.45) } else { PetCenter.shared.hideOver(found: false) }
    }

    /// 出來了
    func unhide() {
        guard hiding != nil else { return }
        hiding = nil
        hidBehind = nil
        pet.layer.mask = nil
        pet.alpha = 1
        pet.center = clamp(pet.center)
        away = true
    }

    private func body(_ s: PetSprite) -> CGRect { s.sheet?.body ?? CGRect(x: 0.2, y: 0.05, width: 0.6, height: 0.95) }

    /// 從畫面外面跑回來（帶東西回來）
    func arrive(_ then: @escaping () -> Void) {
        stopMoving()
        close()
        let to = home, size = pet.bounds.size
        pet.center = CGPoint(x: to.x > bounds.midX ? bounds.maxX + size.width : -size.width, y: to.y)
        run(to: to, speed: 260, curve: .easeOut, then: then)
    }

    // MARK: 雷射筆（v12.17.74）

    private var pad: UIView?
    private lazy var quit: UIButton = {
        var c = UIButton.Configuration.filled()
        c.cornerStyle = .capsule
        c.baseBackgroundColor = UIColor(white: 0.12, alpha: 0.86)
        c.baseForegroundColor = .white
        c.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 18, bottom: 10, trailing: 18)
        c.attributedTitle = AttributedString("🔦 用 Pencil 或手指晃　・　不玩了", attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 15, weight: .semibold)]))
        return UIButton(configuration: c, primaryAction: UIAction { _ in PetCenter.shared.laserDone(nil) })
    }()

    func setPad(_ on: Bool) {
        guard on != (pad != nil) else { return }
        if on {
            let v = PetLightPad(frame: bounds)
            v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            v.moved = { [weak self] in self?.toys.shine($0) }
            insertSubview(v, at: 0)
            pad = v
            addSubview(quit)
            quit.sizeToFit()
            quit.center = CGPoint(x: bounds.midX, y: safeAreaInsets.top + 96)
        } else {
            pad?.removeFromSuperview()
            pad = nil
            quit.removeFromSuperview()
        }
    }

    // MARK: 腳邊的倒數

    /// 倒數現在在哪裡（走路中用看得到的位置）；沒在倒數回 nil
    private var clockFrame: CGRect? {
        guard !clock.isHidden else { return nil }
        let now = pet.layer.presentation()?.frame ?? pet.frame
        return clock.frame.offsetBy(dx: now.minX, dy: now.minY)
    }

    func setClock(_ state: PetClock.State?) {
        let shown = !clock.isHidden
        let width = clock.bounds.width
        clock.set(state)
        if !clock.isHidden, !shown || clock.bounds.width != width { placeClock(at: pet.center) }
        guard !shown, !clock.isHidden else { return }
        clock.transform = CGAffineTransform(scaleX: 0.5, y: 0.5)
        clock.alpha = 0
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0, options: [.allowUserInteraction]) {
            self.clock.transform = .identity
            self.clock.alpha = 1
        }
    }

    /// 放在牠右腳邊；右邊放不下（靠著畫面邊）就換到左邊
    private func placeClock(at petCenter: CGPoint) {
        guard !clock.isHidden, let b = pet.sheet?.body else { return }
        let size = pet.bounds.size, own = clock.bounds.size
        let left = petCenter.x - size.width / 2
        let fits = left + b.maxX * size.width + 5 + own.width <= bounds.maxX - inset - 4
        clock.center = CGPoint(x: fits ? b.maxX * size.width + 5 + own.width / 2 : b.minX * size.width - 5 - own.width / 2,
                               y: b.maxY * size.height - own.height / 2)
    }

    /// 日誌面板打開、收起來：站到面板旁邊，不要擋住
    func setInset(_ width: CGFloat) {
        guard inset != width else { return }
        inset = width
        guard !dragging, laid == bounds.size else { return }
        close()
        run(to: place(spot), speed: 560, curve: .easeOut)
    }

    /// 念到目標、變熟了：跳起來、冒一串愛心
    func celebrate() {
        pet.play(.jump, times: 4)
        for i in 0 ..< 9 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22 * Double(i)) { [weak self] in self?.pet.heart() }
        }
    }

    // MARK: 站在哪裡

    /// 中心點可以在的範圍：上面避開狀態列，腳可以踩到畫面下緣
    private var area: CGRect {
        let size = pet.bounds.size
        let body = pet.sheet?.body ?? CGRect(x: 0.2, y: 0.05, width: 0.6, height: 0.95)
        let left = bounds.minX + 8 + (0.5 - body.minX) * size.width
        let right = bounds.maxX - inset - 8 - (body.maxX - 0.5) * size.width
        let top = bounds.minY + safeAreaInsets.top + 6 + (0.5 - body.minY) * size.height
        let bottom = bounds.maxY - 8 - (body.maxY - 0.5) * size.height
        return CGRect(x: left, y: top, width: max(right - left, 1), height: max(bottom - top, 1))
    }

    private func place(_ spot: CGPoint) -> CGPoint {
        let a = area
        return CGPoint(x: a.minX + min(max(spot.x, 0), 1) * a.width, y: a.minY + min(max(spot.y, 0), 1) * a.height)
    }

    // 玩球、吃點心用的（PetPlay.swift）
    var home: CGPoint { place(spot) }
    /// 球和點心可以在的範圍
    var toyRoom: CGRect {
        CGRect(x: 26, y: safeAreaInsets.top + 26, width: max(bounds.width - inset - 52, 1), height: max(bounds.height - safeAreaInsets.top - 56, 1))
    }
    func leaveSpot() {
        stopMoving()
        close()
    }
    func moved() { placeClock(at: pet.center) }

    /// 不玩了：玩具收起來，牠等一下自己走回去
    func stopPlaying() {
        guard isPlaying else { return }
        toys.clear()
        away = true
    }

    func clamp(_ p: CGPoint) -> CGPoint {
        let a = area
        return CGPoint(x: min(max(p.x, a.minX), a.maxX), y: min(max(p.y, a.minY), a.maxY))
    }

    /// 換地方（首頁、筆記本）：跑到那裡的位置。沒拖過的話，首頁站右下角，筆記本站在左下角「100%」的旁邊
    func settle(spot saved: CGPoint?, place name: String, animated: Bool) {
        toys.clear()
        unhide()
        stopMoving()
        away = false
        spot = saved ?? CGPoint(x: name == "home" ? 0.9 : 0.25, y: 1)
        let target = place(spot)
        if animated, !isHidden, laid == bounds.size { run(to: target, speed: 430) } else { pet.center = target }
        placeClock(at: target)
        if paired, mover == nil { buddy.center = beside(target) }
        laid = bounds.size
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard laid != bounds.size else { return }              // 轉方向、分割畫面
        laid = bounds.size
        toys.clear()
        unhide()
        stopMoving()
        pet.center = place(spot)
        placeClock(at: pet.center)
        if paired { buddy.center = beside(pet.center) }
        if let b = bubble { put(b) }
    }

    // MARK: 走路

    private func run(to target: CGPoint, speed: CGFloat, curve: UIView.AnimationCurve = .linear, then: (() -> Void)? = nil) {
        stopMoving()
        let dx = target.x - pet.center.x
        let distance = hypot(dx, target.y - pet.center.y)
        guard distance > 3 else {
            pet.center = target
            return
        }
        close()
        placeClock(at: target)
        pet.walk(dx >= 0 ? .runRight : .runLeft)
        let a = UIViewPropertyAnimator(duration: Double(distance / speed), curve: curve) { [pet] in pet.center = target }
        a.addCompletion { [weak self] _ in
            self?.mover = nil
            self?.pet.walk(nil)
            then?()
        }
        mover = a
        a.startAnimation()
        if paired { follow(to: beside(target), speed: speed * 0.94, curve: curve) }
    }

    private func stopMoving() {
        if let f = follower {
            follower = nil
            f.stopAnimation(true)
            buddy.walk(nil)
        }
        guard let a = mover else { return }
        mover = nil
        a.stopAnimation(true)                                  // 停在現在看得到的地方
        pet.walk(nil)
    }

    /// 首頁沒事時，在自己站的地方附近走一走
    func wander() {
        guard !isMoving, !isTalking else { return }
        let a = area, home = place(spot)
        let low = max(a.minX, home.x - 230), high = min(a.maxX, home.x + 230)
        guard high - low > 90 else { return }
        var x = CGFloat.random(in: low ... high)
        if abs(x - pet.center.x) < 70 { x = pet.center.x - low > high - pet.center.x ? low : high }
        run(to: CGPoint(x: x, y: home.y), speed: 62)
    }

    /// Pencil 寫到旁邊了：往空的那邊跑開
    func dodge(_ screen: CGPoint) {
        guard !isHidden else { return }
        stopPlaying()                                          // 要寫字了：玩具收起來
        let point = convert(screen, from: nil)
        if let b = bubble, b.frame.insetBy(dx: -40, dy: -40).contains(point) { close() }
        if hiding != nil { return }
        let mine = clockFrame.map { pack.union($0) } ?? pack
        guard !dragging, mine.insetBy(dx: -46, dy: -40).contains(point) else { return }
        stopMoving()
        let from = pet.center
        var best = from
        var bestScore = -CGFloat.infinity
        for step in [CGVector(dx: 270, dy: 0), CGVector(dx: -270, dy: 0), CGVector(dx: 0, dy: -230), CGVector(dx: 0, dy: 230)] {
            let to = clamp(CGPoint(x: from.x + step.dx, y: from.y + step.dy))
            // 不要從筆的上面跑過去
            let across = step.dx * (point.x - from.x) + step.dy * (point.y - from.y) > 0
            let score = hypot(to.x - point.x, to.y - point.y) - (across ? 320 : 0)
            if score > bestScore {
                best = to
                bestScore = score
            }
        }
        away = true
        run(to: best, speed: 520, curve: .easeOut)
    }

    /// 停筆了：走回原本站的地方
    func goBack() {
        guard away, !isMoving, hiding == nil else { return }
        away = false
        run(to: place(spot), speed: 110)
    }

    // MARK: 手指

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        if !clock.isHidden, clock.frame.insetBy(dx: -6, dy: -8).contains(g.location(in: pet)), !pet.bodyFrame.contains(g.location(in: self)) {
            PetCenter.shared.clockTapped()
        } else {
            PetCenter.shared.tapped()
        }
    }

    /// 按住：摸牠，一直冒愛心，放開才停
    @objc private func stroke(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .began: startStroking()
        case .ended, .cancelled, .failed: stopStroking(happy: g.state == .ended)
        default: break
        }
    }

    func startStroking() {
        guard !dragging, stroking == nil, hiding == nil else { return }
        stopPlaying()
        stopMoving()
        close()
        pet.play(.wave, times: 60)
        pet.heart()
        stroking = Timer.scheduledTimer(withTimeInterval: 0.32, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pet.heart() }
        }
    }

    func stopStroking(happy: Bool) {
        guard let t = stroking else { return }
        t.invalidate()
        stroking = nil
        if happy { pet.play(.jump, times: 1) } else { pet.resume() }
        PetCenter.shared.stroked(happy: happy)
    }

    /// 甩出去：照甩的方向衝一段，撞到邊會難過一下
    func toss(_ v: CGVector) {
        let far = CGPoint(x: pet.center.x + min(max(v.dx * 0.24, -620), 620), y: pet.center.y + min(max(v.dy * 0.24, -620), 620))
        let end = clamp(far)
        let hit = abs(far.x - end.x) > 60                      // 撞到左右兩邊
        settleDown(at: end)
        run(to: end, speed: min(max(hypot(v.dx, v.dy) * 0.62, 520), 1500), curve: .easeOut) { [weak self] in
            self?.pet.play(hit ? .failed : .jump, times: 1)
            PetCenter.shared.tossed(hit: hit)
        }
    }

    /// 以後就站在這裡
    private func settleDown(at p: CGPoint) {
        let a = area
        spot = CGPoint(x: (p.x - a.minX) / a.width, y: (p.y - a.minY) / a.height)
        PetCenter.shared.dragged(to: spot)
    }

    @objc private func drag(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            stopStroking(happy: false)
            if hiding != nil { PetCenter.shared.hideOver(found: true) }
            toys.clear()
            stopMoving()
            close()
            dragging = true
            grip = CGPoint(x: pet.center.x - p.x, y: pet.center.y - p.y)
        case .changed:
            pet.center = clamp(CGPoint(x: p.x + grip.x, y: p.y + grip.y))
            placeClock(at: pet.center)
            let v = g.velocity(in: self).x
            if v > 70 { pet.walk(.runRight) } else if v < -70 { pet.walk(.runLeft) }
        case .ended, .cancelled, .failed:
            guard dragging else { return }
            dragging = false
            pet.walk(nil)
            away = false
            let v = g.velocity(in: self)
            if g.state == .ended, hypot(v.x, v.y) > 800 { toss(CGVector(dx: v.x, dy: v.y)) } else {
                settleDown(at: pet.center)
                callBuddy(speed: 330)
            }
        default: break
        }
    }

    // MARK: 泡泡

    func show(_ say: PetSay) {
        stopMoving()
        speaker = say.buddy && paired ? buddy : pet
        bubble?.removeFromSuperview()
        let b = PetBubble(say, maxWidth: min(330, bounds.width - 24)) { [weak self] choice in
            self?.close()
            choice?.run()
        }
        bubble = b
        addSubview(b)
        put(b)
        b.alpha = 0
        b.transform = CGAffineTransform(scaleX: 0.86, y: 0.86)
        UIView.animate(withDuration: 0.32, delay: 0, usingSpringWithDamping: 0.78, initialSpringVelocity: 0, options: [.allowUserInteraction]) {
            b.alpha = 1
            b.transform = .identity
        }
        bubbleToken += 1
        let mine = bubbleToken
        DispatchQueue.main.asyncAfter(deadline: .now() + say.seconds) { [weak self] in
            guard let self = self, self.bubbleToken == mine else { return }
            self.close()
        }
        UIAccessibility.post(notification: .announcement, argument: say.text)
    }

    func close() {
        guard let b = bubble else { return }
        bubble = nil
        bubbleToken += 1
        UIView.animate(withDuration: 0.18, animations: {
            b.alpha = 0
            b.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
        }, completion: { _ in b.removeFromSuperview() })
    }

    /// 泡泡放頭上；上面放不下就放旁邊
    private func put(_ b: PetBubble) {
        let body = hiding ?? (speaker ?? pet).fullFrame
        let size = b.bounds.size
        let room = CGRect(x: 4, y: safeAreaInsets.top + 2, width: bounds.width - inset - 8, height: bounds.height - safeAreaInsets.top - 6)
        var center: CGPoint
        let above = body.minY - size.height / 2 + PetBubble.edge - 10
        let onTop = above - size.height / 2 >= room.minY
        let toRight = room.maxX - body.maxX >= size.width
        if onTop {
            center = CGPoint(x: body.midX, y: above)
        } else {
            let shift = size.width / 2 - PetBubble.edge + 10
            center = CGPoint(x: toRight ? body.maxX + shift : body.minX - shift, y: body.minY + size.height / 2 - 20)
        }
        center.x = min(max(center.x, room.minX + size.width / 2), room.maxX - size.width / 2)
        center.y = min(max(center.y, room.minY + size.height / 2), room.maxY - size.height / 2)
        b.center = center
        if onTop {
            b.point(.down, at: body.midX - (center.x - size.width / 2))
        } else {
            b.point(toRight ? .left : .right, at: body.minY + body.height * 0.35 - (center.y - size.height / 2))
        }
    }

    // MARK: 測試

    /// 泡泡和寵物現在的位置（自動測試用）
    var testState: (pet: CGRect, bubble: CGRect?) { (pet.bodyFrame, bubble?.frame) }
    var testText: String { bubble?.words ?? "" }
    var testClock: (frame: CGRect, text: String)? { clockFrame.map { ($0, clock.state?.text ?? "") } }
    func testChoose(_ i: Int) { bubble?.testPress(i) }
}

/// 首頁每一本封面在畫面上的位置（躲貓貓用；LibraryViews.swift 回報）
@MainActor
enum PetSpots {
    private(set) static var cards: [UUID: CGRect] = [:]

    static func set(_ id: UUID, _ frame: CGRect?) {
        cards[id] = frame
        if PetCenter.shared.host?.hiding != nil { PetCenter.shared.host?.hideFollow(id, frame) }
    }
}

/// 雷射筆的時候鋪在整個畫面上：Pencil、手指、Pencil 懸在上面都算
final class PetLightPad: UIView {
    var moved: ((CGPoint) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func hover(_ g: UIHoverGestureRecognizer) {
        if g.state == .began || g.state == .changed { moved?(g.location(in: self)) }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { touchesMoved(touches, with: event) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let t = touches.first { moved?(t.location(in: self)) }
    }
}
