import AVFoundation
import UIKit

// MoviePanel.swift（v12.17.80）：自己的影片的浮動播放視窗。樣子、拖拉的方式跟 YouTube 那個一樣（Video.swift）：
// 上面一條（拖著移動；點名稱可以改；⏱ 時間戳記、放大、✕），中間影片（點一下播放、暫停），
// 下面一條播放、倒退 10 秒、前進 10 秒、進度、速度，右下角拉大小。不用網路。

final class MoviePanel: UIView {
    private final class Screen: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var player: AVPlayer? {
            get { (layer as? AVPlayerLayer)?.player }
            set { (layer as? AVPlayerLayer)?.player = newValue }
        }
    }

    private(set) var info: MovieInfo
    var onTimestamp: ((Int) -> Void)?
    var onRename: ((MovieInfo) -> Void)?

    private let player: AVPlayer
    private let screen = Screen()
    private let bar = UIView(), controls = UIView()
    private let title = UIButton(type: .system)
    private let playButton = UIButton(type: .system), back = UIButton(type: .system), ahead = UIButton(type: .system), speed = UIButton(type: .system)
    private let slider = UISlider()
    private let time = UILabel()
    private let grip = UIImageView(image: UIImage(systemName: "arrow.up.left.and.arrow.down.right"))
    private var right: [UIButton] = []
    private var watch: Any?
    private var rateWatch: NSKeyValueObservation?
    private var ended: NSObjectProtocol?
    private var length: Double
    private var last = -1                                      // 上次記到第幾秒
    private var sliding = false, seeking = false, short = false
    private var target: Double?                                // 還沒跳到的位置：拉很快時只跳最後一個
    private var frameBeforeZoom: CGRect?
    private var closed = false
    private var readyWatch: NSKeyValueObservation?
    private var ready = false, wantsPlay = false               // 檔案打開之前不能跳、先記著

    static let barHeight: CGFloat = 40, controlHeight: CGFloat = 48, least: CGFloat = 320
    static let speeds: [Float] = [0.75, 1, 1.25, 1.5, 1.75, 2]
    private static let speedKey = "movieSpeed"

    /// 影片放得進 size 的最大視窗
    static func fit(_ ratio: Double, in size: CGSize) -> CGSize {
        let extra = barHeight + controlHeight, r = CGFloat(ratio)
        var w = size.width
        if w / r + extra > size.height { w = (size.height - extra) * r }
        w = max(w, least)
        return CGSize(width: w, height: min(w / r + extra, max(size.height, 260)))
    }

    init(info: MovieInfo, url: URL, start: Double) {
        self.info = info
        length = info.seconds
        let item = AVPlayerItem(url: url)
        item.audioTimePitchAlgorithm = .timeDomain             // 快轉時人聲不要變尖
        player = AVPlayer(playerItem: item)
        super.init(frame: .zero)
        backgroundColor = .black
        layer.cornerRadius = 12
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.45
        layer.shadowRadius = 14

        screen.backgroundColor = .black
        screen.player = player
        screen.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toggle)))
        addSubview(screen)

        for (v, corners) in [(bar, CACornerMask([.layerMinXMinYCorner, .layerMaxXMinYCorner])), (controls, CACornerMask([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]))] {
            v.backgroundColor = UIColor(white: 0.14, alpha: 1)
            v.layer.cornerRadius = 12
            v.layer.maskedCorners = corners
            addSubview(v)
        }
        bar.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragPanel(_:))))
        var look = UIButton.Configuration.plain()
        look.image = UIImage(systemName: "line.3.horizontal")
        look.imagePadding = 10
        look.baseForegroundColor = UIColor(white: 0.85, alpha: 1)
        look.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 4)
        look.titleLineBreakMode = .byTruncatingTail
        title.configuration = look
        title.contentHorizontalAlignment = .leading
        title.accessibilityHint = "改名稱"
        title.addAction(UIAction { [weak self] _ in self?.rename() }, for: .touchUpInside)
        bar.addSubview(title)
        showTitle()
        right = [button("xmark", "關掉", bar) { $0.close() },
                 button("arrow.up.left.and.arrow.down.right", "放大", bar) { $0.zoom() },
                 button("timer", "放時間戳記", bar) { $0.onTimestamp?(max(Int($0.now), 0)) }]

        setUp(playButton, "play.fill", "播放", controls) { $0.toggle() }
        setUp(back, "gobackward.10", "倒退 10 秒", controls) { $0.jump(to: ($0.target ?? $0.now) - 10) }
        setUp(ahead, "goforward.10", "前進 10 秒", controls) { $0.jump(to: ($0.target ?? $0.now) + 10) }
        speed.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        speed.tintColor = .white
        speed.showsMenuAsPrimaryAction = true
        controls.addSubview(speed)
        let saved = UserDefaults.standard.float(forKey: Self.speedKey)
        use(Self.speeds.contains(saved) ? saved : 1)
        slider.minimumTrackTintColor = .systemOrange
        slider.maximumTrackTintColor = UIColor(white: 1, alpha: 0.3)
        slider.setThumbImage(Self.thumb, for: .normal)
        slider.addAction(UIAction { [weak self] _ in self?.sliding = true }, for: .touchDown)
        slider.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.jump(to: Double(self.slider.value) * self.length)
        }, for: .valueChanged)
        slider.addAction(UIAction { [weak self] _ in self?.sliding = false }, for: [.touchUpInside, .touchUpOutside, .touchCancel])
        controls.addSubview(slider)
        time.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        time.textColor = UIColor(white: 0.85, alpha: 1)
        time.textAlignment = .center
        time.adjustsFontSizeToFitWidth = true
        controls.addSubview(time)

        grip.tintColor = UIColor(white: 1, alpha: 0.85)
        grip.contentMode = .center
        grip.isUserInteractionEnabled = true
        grip.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(resize(_:))))
        addSubview(grip)

        watch = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] t in
            let s = t.seconds
            MainActor.assumeIsolated { self?.tick(s) }
        }
        rateWatch = player.observe(\.timeControlStatus) { [weak self] _, _ in
            Task { @MainActor in self?.showPlaying() }
        }
        ended = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finished() }
        }
        if length <= 0 {                                       // 沒有資料的（只剩檔案）：問檔案
            Task { [weak self] in
                guard let p = try? await Movies.probe(url), let self = self else { return }
                self.length = p.seconds
                self.info.width = p.width
                self.info.height = p.height
                self.tick(self.now)
            }
        }
        readyWatch = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            guard item.status == .readyToPlay else { return }
            Task { @MainActor in self?.opened() }
        }
        if start > 0, length <= 0 || start < length - 2 { jump(to: start) }
        tick(start)
        play()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static let thumb = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).image { _ in
        UIColor.white.setFill()
        UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 16, height: 16)).fill()
    }

    private func setUp(_ b: UIButton, _ symbol: String, _ name: String, _ parent: UIView, _ act: @escaping (MoviePanel) -> Void) {
        b.setImage(UIImage(systemName: symbol), for: .normal)
        b.tintColor = .white
        b.accessibilityLabel = name
        b.addAction(UIAction { [weak self] _ in self.map(act) }, for: .touchUpInside)
        parent.addSubview(b)
    }

    private func button(_ symbol: String, _ name: String, _ parent: UIView, _ act: @escaping (MoviePanel) -> Void) -> UIButton {
        let b = UIButton(type: .system)
        setUp(b, symbol, name, parent, act)
        return b
    }

    // MARK: 播放

    var now: Double { let t = player.currentTime().seconds; return t.isFinite ? t : 0 }
    var playing: Bool { wantsPlay || player.timeControlStatus != .paused }
    /// 自動測試看的
    var problem: String? { player.currentItem?.error?.localizedDescription }
    var rate: Float { player.rate }

    func play() {
        if length > 0, now >= length - 0.3, target == nil { jump(to: 0) }
        // 語音輸入中不要動聲音的設定（會把麥克風關掉）
        if !VoiceInput.active {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .moviePlayback)
            try? session.setActive(true)
        }
        if ready { player.play() } else { wantsPlay = true }
    }

    func pause() {
        wantsPlay = false
        player.pause()
    }

    /// 檔案打開了：先跳到要的那一秒，再開始播（不會先閃一下開頭）
    private func opened() {
        guard !ready, !closed else { return }
        ready = true
        readyWatch = nil
        chase()
        if wantsPlay { player.play() }
        wantsPlay = false
    }

    @objc private func toggle() { if playing { pause() } else { play() } }

    func use(_ s: Float) {
        UserDefaults.standard.set(s, forKey: Self.speedKey)
        player.defaultRate = s
        if player.timeControlStatus != .paused { player.rate = s }
        speed.setTitle(Self.words(s), for: .normal)
        speed.accessibilityLabel = "速度 \(Self.words(s))"
        speed.menu = UIMenu(title: "速度", children: Self.speeds.reversed().map { v in
            UIAction(title: Self.words(v), state: v == s ? .on : .off) { [weak self] _ in self?.use(v) }
        })
    }

    private static func words(_ s: Float) -> String { s.formatted(.number.precision(.fractionLength(0 ... 2))) + "×" }

    /// 跳到第幾秒。拉進度條很快時不要每一格都跳，等上一次跳完再跳最新的
    func jump(to seconds: Double, play go: Bool = false) {
        target = max(0, length > 0 ? min(seconds, length) : seconds)
        chase()
        tick(target ?? 0)
        if go { play() }
    }

    private func chase() {
        guard ready, !seeking, let t = target else { return }
        seeking = true
        let near = CMTime(value: 1, timescale: sliding ? 2 : 10)
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: near, toleranceAfter: near) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                self.seeking = false
                if self.target == t { self.target = nil } else { self.chase() }
            }
        }
    }

    private func tick(_ raw: Double) {
        let s = target ?? (raw.isFinite ? raw : 0)
        writeTime(s)
        if !sliding, length > 0 { slider.value = Float(s / length) }
        guard Int(s) != last else { return }
        last = Int(s)
        guard playing else { return }
        StudyCenter.shared.moved()                             // 看影片也算在念
        YouTube.saveTime(info.id, last)
    }

    private func writeTime(_ s: Double) {
        time.text = YouTube.timeText(Int(s)) + (short ? "" : "／" + YouTube.timeText(Int(length.rounded())))
    }

    private func showPlaying() {
        playButton.setImage(UIImage(systemName: playing ? "pause.fill" : "play.fill"), for: .normal)
        playButton.accessibilityLabel = playing ? "暫停" : "播放"
    }

    private func finished() {
        pause()
        YouTube.saveTime(info.id, 0)                           // 看完了：下次從頭
        last = Int(length)
    }

    func close() {
        guard !closed else { return }
        closed = true
        if last > 0, length <= 0 || now < length - 2 { YouTube.saveTime(info.id, Int(target ?? now)) }
        player.pause()
        if let w = watch { player.removeTimeObserver(w) }
        watch = nil
        rateWatch = nil
        readyWatch = nil
        if let e = ended { NotificationCenter.default.removeObserver(e) }
        screen.player = nil
        player.replaceCurrentItem(with: nil)
        if !VoiceInput.active {                                // 原本在放的音樂接著放
            DispatchQueue.global(qos: .utility).async { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        }
        removeFromSuperview()
    }

    // MARK: 名稱

    private func showTitle() {
        var t = AttributedString(info.name)
        t.font = .systemFont(ofSize: 14, weight: .medium)
        title.configuration?.attributedTitle = t
    }

    private func rename() {
        TextPrompt.show(title: "影片的名稱", initial: info.name) { [weak self] text in
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let self = self, !name.isEmpty, name != self.info.name else { return }
            var new = self.info
            new.name = name
            do { try Movies.saveInfo(new) } catch {
                Store.reportWriteFailure(error)
                return
            }
            self.info = new
            self.showTitle()
            self.onRename?(new)
        }
    }

    // MARK: 位置、大小

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height, bh = Self.barHeight, ch = Self.controlHeight
        bar.frame = CGRect(x: 0, y: 0, width: w, height: bh)
        screen.frame = CGRect(x: 0, y: bh, width: w, height: max(h - bh - ch, 0))
        controls.frame = CGRect(x: 0, y: h - ch, width: w, height: ch)
        for (i, b) in right.enumerated() { b.frame = CGRect(x: w - CGFloat(i + 1) * 44, y: 0, width: 44, height: bh) }
        title.frame = CGRect(x: 0, y: 0, width: w - CGFloat(right.count) * 44, height: bh)
        for (i, b) in [playButton, back, ahead].enumerated() { b.frame = CGRect(x: 4 + CGFloat(i) * 42, y: 0, width: 42, height: ch) }
        grip.frame = CGRect(x: w - 36, y: h - ch, width: 34, height: ch)
        speed.frame = CGRect(x: w - 36 - 52, y: 0, width: 52, height: ch)
        // 窄的時候只寫現在幾分幾秒
        let from: CGFloat = 4 + 3 * 42 + 8, to = speed.frame.minX - 4
        let room = to - from
        short = room < 190
        time.isHidden = room < 110
        let tw: CGFloat = time.isHidden ? 0 : short ? 46 : 104
        time.frame = CGRect(x: to - tw, y: 0, width: tw, height: ch)
        writeTime(target ?? now)
        slider.frame = CGRect(x: from, y: 0, width: max(to - tw - from - 4, 20), height: ch)
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 12).cgPath
    }

    @objc private func dragPanel(_ g: UIPanGestureRecognizer) {
        guard let sv = superview, frameBeforeZoom == nil else { return }
        let d = g.translation(in: sv)
        g.setTranslation(.zero, in: sv)
        var f = frame.offsetBy(dx: d.x, dy: d.y)
        f.origin.x = min(max(f.origin.x, -f.width + 80), sv.bounds.width - 80)
        f.origin.y = min(max(f.origin.y, 0), sv.bounds.height - Self.barHeight)
        frame = f
    }

    @objc private func resize(_ g: UIPanGestureRecognizer) {
        guard let sv = superview, frameBeforeZoom == nil else { return }
        let d = g.translation(in: sv)
        g.setTranslation(.zero, in: sv)
        let r = CGFloat(info.ratio)
        let dw = abs(d.x) >= abs(d.y) ? d.x : d.y * r
        let w = min(max(frame.width + dw, Self.least), sv.bounds.width)
        frame.size = CGSize(width: w, height: min(w / r, sv.bounds.height - 120) + Self.barHeight + Self.controlHeight)
    }

    func zoom() {
        guard let sv = superview else { return }
        let old = frameBeforeZoom
        frameBeforeZoom = old == nil ? frame : nil
        grip.isHidden = old == nil
        right[1].setImage(UIImage(systemName: old == nil ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"), for: .normal)
        UIView.animate(withDuration: 0.25) {
            self.frame = old ?? sv.bounds.inset(by: UIEdgeInsets(top: max(sv.safeAreaInsets.top, 20), left: 0, bottom: 0, right: 0))
            self.layoutIfNeeded()
        }
    }
}
