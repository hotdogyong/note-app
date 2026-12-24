import UIKit

// PetPlay.swift（v12.17.73，使用者：寵物還能多弄一些功能嗎，好玩）：跟寵物玩。
// ・點心：念書每 25 分鐘多一個。拖著點心走牠會追，放開（或點一下）就跑過來吃。
// ・丟球：手指甩出去會滑、會撞牆彈回來，牠追過去叼回來，可以一直丟。
// ・雷射筆（v12.17.74）：這時 Pencil 是光點，不會寫字；躲貓貓在 PetView.swift。
// ・猜拳在 Pet.swift（只有泡泡和按鈕）。
// ・兩隻一起出來時會一起搶。
// 只有手指碰得到；Pencil 一下筆就全部收起來，不擋寫字。

final class PetToy: UILabel {
    enum Kind: Equatable { case ball, snack, laser }
    let kind: Kind

    init(_ kind: Kind, _ face: String) {
        self.kind = kind
        super.init(frame: CGRect(x: 0, y: 0, width: 48, height: 48))
        text = face
        font = .systemFont(ofSize: kind == .ball ? 32 : 36)
        textAlignment = .center
        isUserInteractionEnabled = true
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 3)
        isAccessibilityElement = true
        accessibilityLabel = kind == .ball ? "球，點一下丟出去" : "點心，點一下給牠吃"
        accessibilityTraits = .button
        if kind == .laser {                                    // 紅色的光點
            bounds = CGRect(x: 0, y: 0, width: 26, height: 26)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            let dot = CAGradientLayer()
            dot.type = .radial
            dot.frame = bounds
            dot.startPoint = CGPoint(x: 0.5, y: 0.5)
            dot.endPoint = CGPoint(x: 1, y: 1)
            dot.colors = [UIColor.white.cgColor, UIColor(red: 1, green: 0.15, blue: 0.2, alpha: 1).cgColor, UIColor(red: 1, green: 0.1, blue: 0.15, alpha: 0).cgColor]
            dot.locations = [0, 0.36, 1]
            layer.addSublayer(dot)
            layer.shadowOpacity = 0
        }
    }

    required init?(coder: NSCoder) { fatalError() }
}

@MainActor
final class PetToyBox: NSObject {
    /// 放著等手指、手指拿著、牠們跑過去（球可能還在滾）、叼起來、叼回來、正在吃、走回去、追光點
    enum Phase: String { case ready, held, fetch, grab, carry, eating, back, laser }

    private unowned let host: PetHostView
    private(set) var toy: PetToy?
    private(set) var phase = Phase.ready
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var token = 0
    private(set) var throwsDone = 0
    /// 球接下來的路：一丟出去就先算好，牠們直接跑到會停的地方（v12.17.74：以前邊追邊改方向，球快停時動作一直從頭播）
    private var path: [CGPoint] = []
    private var pathAt = 0.0
    private var speeds: [ObjectIdentifier: CGFloat] = [:]
    /// 要站在球的哪一邊：丟出去就決定，跑到一半不改（一改目標就換邊，會左右來回跳針）
    private var sides: [ObjectIdentifier: CGFloat] = [:]
    /// 現在往哪邊跑：差很多才轉身
    private var heading: [ObjectIdentifier: PetAction] = [:]
    /// 撿到、吃到的那一隻
    private(set) var winner: PetSprite?

    init(_ host: PetHostView) {
        self.host = host
        super.init()
    }

    var isOut: Bool { toy != nil || phase == .back || phase == .laser }

    // MARK: 拿出來、收起來

    func bring(_ kind: PetToy.Kind, _ face: String) {
        clear()
        let t = PetToy(kind, face)
        let fingers = [NSNumber(value: UITouch.TouchType.direct.rawValue), NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        let pan = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
        pan.allowedTouchTypes = fingers
        pan.maximumNumberOfTouches = 1
        t.addGestureRecognizer(pan)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.allowedTouchTypes = fingers
        t.addGestureRecognizer(tap)
        toy = t
        throwsDone = 0
        host.addSubview(t)
        t.center = beside(host.pet)
        t.transform = CGAffineTransform(scaleX: 0.2, y: 0.2)
        UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.55, initialSpringVelocity: 0, options: [.allowUserInteraction]) { t.transform = .identity }
        rest()
    }

    /// 牠旁邊靠畫面中間那一側、腳的高度；那一側有另一隻就放在另一隻的外面
    private func beside(_ sprite: PetSprite) -> CGPoint {
        let b = host.pack
        let right = b.midX < host.bounds.midX
        return inside(CGPoint(x: right ? b.maxX + 46 : b.minX - 46, y: sprite.bodyFrame.maxY - 22))
    }

    private var room: CGRect { host.toyRoom }

    private func inside(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, room.minX), room.maxX), y: min(max(p.y, room.minY), room.maxY))
    }

    /// 放著等：一直沒人理，球自己收起來、點心牠自己走過去吃掉
    private func rest() {
        phase = .ready
        link?.isPaused = true
        token += 1
        let mine = token
        DispatchQueue.main.asyncAfter(deadline: .now() + (toy?.kind == .ball ? 30 : 15)) { [weak self] in
            guard let self = self, self.token == mine, self.phase == .ready, let t = self.toy else { return }
            if t.kind == .snack { self.fetch() } else { self.clear() }
        }
    }

    func clear() {
        token += 1
        link?.invalidate()
        link = nil
        path = []
        heading = [:]
        if ![Phase.ready, .eating, .grab].contains(phase) { host.sprites.forEach { $0.walk(nil) } }
        phase = .ready
        host.setPad(false)
        guard let t = toy else { return }
        toy = nil
        UIView.animate(withDuration: 0.2, animations: {
            t.alpha = 0
            t.transform = CGAffineTransform(scaleX: 0.4, y: 0.4)
        }, completion: { _ in t.removeFromSuperview() })
    }

    // MARK: 手指

    @objc private func drag(_ g: UIPanGestureRecognizer) {
        guard let t = toy, phase != .eating, phase != .laser else { return }
        let p = g.location(in: host)
        switch g.state {
        case .began:
            path = []
            t.layer.removeAllAnimations()
            t.center = inside(p)
            go(.held)
        case .changed:
            if phase == .held { t.center = inside(p) }
        case .ended, .cancelled, .failed:
            guard phase == .held else { return }
            let speed = g.velocity(in: host)
            if t.kind == .ball { roll(CGVector(dx: speed.x, dy: speed.y)) } else { fetch() }
        default: break
        }
    }

    @objc func tapped() {
        guard let t = toy, phase == .ready else { return }
        if t.kind == .snack {
            fetch()
        } else {                                               // 點一下：隨便往一個方向丟
            let angle = CGFloat.random(in: 0.15 ... 0.85) * .pi
            roll(CGVector(dx: cos(angle) * 1500, dy: -sin(angle) * 1100))
        }
    }

    /// 丟出去：先把整段路算好（慢慢停、碰到邊彈回來），牠們往會停的地方跑
    func roll(_ speed: CGVector) {
        guard let t = toy else { return }
        let size = hypot(speed.dx, speed.dy)
        let k = size > 2600 ? 2600 / size : 1
        var v = CGVector(dx: speed.dx * k, dy: speed.dy * k)
        var p = t.center
        let r = room, dt: CGFloat = 1.0 / 120, slow = exp(-1.9 * dt)
        path = [p]
        while hypot(v.dx, v.dy) > 24, path.count < 960 {
            p.x += v.dx * dt
            p.y += v.dy * dt
            if p.x < r.minX || p.x > r.maxX { v.dx *= -0.72; p.x = min(max(p.x, r.minX), r.maxX) }
            if p.y < r.minY || p.y > r.maxY { v.dy *= -0.72; p.y = min(max(p.y, r.minY), r.maxY) }
            v = CGVector(dx: v.dx * slow, dy: v.dy * slow)
            path.append(p)
        }
        throwsDone += 1
        fetch()
    }

    /// 牠們跑去撿（吃）。球差不多停的時候剛好跑到；兩隻快慢差一點，誰先到不一定
    private func fetch() {
        guard toy != nil else { return }
        let time = CGFloat(path.count) / 120
        pathAt = 0
        go(.fetch)
        let end = path.last ?? toy?.center ?? .zero
        for s in host.sprites {
            sides[ObjectIdentifier(s)] = end.x >= s.center.x ? 1 : -1
            let to = target(s)
            let far = hypot(to.x - s.center.x, to.y - s.center.y)
            let pace = CGFloat.random(in: 0.92 ... 1.08)
            speeds[ObjectIdentifier(s)] = path.isEmpty ? 460 * pace : min(max(far / max(time * 0.92, 0.3), 240), 640) * pace
        }
    }

    private func go(_ next: Phase) {
        phase = next
        token += 1
        host.leaveSpot()
        if link == nil {
            let l = CADisplayLink(target: PetLink { [weak self] in self?.step($0) }, selector: #selector(PetLink.fire(_:)))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 60)
            l.add(to: .main, forMode: .common)
            link = l
        }
        last = 0
        heading = [:]
        link?.isPaused = false
    }

    // MARK: 每一格

    private func step(_ now: CFTimeInterval) {
        let dt = CGFloat(last == 0 ? 1.0 / 60 : min(now - last, 0.05))
        last = now
        switch phase {
        case .ready, .eating, .grab: link?.isPaused = true
        case .held:
            // 拿著點心走：牠會跟過來，但是比手指慢，可以逗牠
            guard let t = toy, t.kind == .snack else { return }
            for s in host.sprites { tease(s, t.center, 250, dt) }
        case .fetch:
            guard let t = toy else { return }
            slide(t, dt)
            for s in host.sprites where walk(s, to: target(s), speeds[ObjectIdentifier(s)] ?? 420, dt) && path.isEmpty {
                winner = s
                if t.kind == .snack { eat(t, s) } else { grab(t, s) }
                return
            }
        case .carry:
            guard let s = winner, let t = toy else { return }
            var done = true
            for one in host.sprites where !walk(one, to: host.home(of: one), 340, dt) { if one === s { done = false } }
            t.center = mouth(s)
            if done { putDown(t, s) }
        case .back:
            if host.sprites.map({ walk($0, to: host.home(of: $0), 340, dt) }).allSatisfy({ $0 }) { finish() }
        case .laser: chase(dt)
        }
    }

    /// 球照算好的路滑
    private func slide(_ t: PetToy, _ dt: CGFloat) {
        guard !path.isEmpty else { return }
        pathAt += Double(dt) * 120
        let i = Int(pathAt)
        let old = t.center
        t.center = i < path.count ? path[i] : path[path.count - 1]
        t.transform = t.transform.rotated(by: (t.center.x - old.x) / 20)
        if i >= path.count { path = [] }
    }

    /// 要站到哪裡：東西會停的地方旁邊，從哪一邊過去就站哪一邊
    private func target(_ s: PetSprite) -> CGPoint {
        guard let end = path.last ?? toy?.center else { return s.center }
        let b = body(s)
        let reach = b.width * s.bounds.width * 0.5 + 10
        let side = sides[ObjectIdentifier(s)] ?? 1
        return host.clamp(CGPoint(x: end.x - side * reach, y: end.y + 22 - (b.maxY - 0.5) * s.bounds.height))
    }

    private func body(_ s: PetSprite) -> CGRect { s.sheet?.body ?? CGRect(x: 0.2, y: 0.05, width: 0.6, height: 0.95) }

    /// 往那裡走一格；到了回 true。方向差很多才轉身，不會在原地左右來回換動作
    @discardableResult
    private func walk(_ s: PetSprite, to target: CGPoint, _ speed: CGFloat, _ dt: CGFloat) -> Bool {
        let dx = target.x - s.center.x, dy = target.y - s.center.y
        let far = hypot(dx, dy)
        guard far > 2 else {
            s.walk(nil)
            return true
        }
        let key = ObjectIdentifier(s)
        let want: PetAction = dx >= 0 ? .runRight : .runLeft
        if heading[key] == nil || (heading[key] != want && abs(dx) > 30) { heading[key] = want }
        s.walk(heading[key])
        let part = min(speed * dt / far, 1)
        s.center = CGPoint(x: s.center.x + dx * part, y: s.center.y + dy * part)
        if s === host.pet { host.moved() }
        return false
    }

    /// 追著一個會動的點：離遠了才開始追，追到旁邊就停
    private func tease(_ s: PetSprite, _ p: CGPoint, _ speed: CGFloat, _ dt: CGFloat) {
        let key = ObjectIdentifier(s)
        let far = hypot(p.x - s.center.x, p.y - s.center.y)
        guard far > (heading[key] == nil ? 130 : 84) else {
            heading[key] = nil
            s.walk(nil)
            return
        }
        walk(s, to: host.clamp(p), speed, dt)
    }

    // MARK: 撿球

    /// 嘴巴前面（往家的那一邊）
    private func mouth(_ s: PetSprite) -> CGPoint {
        let forward: CGFloat = heading[ObjectIdentifier(s)].map { $0 == .runRight ? 1 : -1 } ?? (host.home(of: s).x >= s.center.x ? 1 : -1)
        return CGPoint(x: s.center.x + forward * body(s).width * s.bounds.width * 0.42, y: s.center.y + s.bounds.height * 0.17)
    }

    /// 叼起來：停一下，再轉身回去
    private func grab(_ t: PetToy, _ s: PetSprite) {
        phase = .grab
        token += 1
        heading = [:]
        host.sprites.forEach { $0.walk(nil) }
        let mine = token
        UIView.animate(withDuration: 0.26, delay: 0.06, options: [.curveEaseInOut, .allowUserInteraction]) {
            t.center = self.mouth(s)
            t.transform = .identity
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) { [weak self] in
            guard let self = self, self.token == mine else { return }
            self.go(.carry)
        }
    }

    private func putDown(_ t: PetToy, _ s: PetSprite) {
        host.sprites.forEach { $0.walk(nil) }
        s.play(.jump, times: 1)
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.6, initialSpringVelocity: 0, options: [.allowUserInteraction]) {
            t.transform = .identity
            t.center = self.beside(s)
        }
        rest()
        PetCenter.shared.fetched(throwsDone, by: s)
    }

    // MARK: 吃

    private func eat(_ t: PetToy, _ s: PetSprite) {
        phase = .eating
        token += 1
        let mine = token
        let side: CGFloat = t.center.x >= s.center.x ? 1 : -1
        host.sprites.forEach { $0.walk(nil) }
        s.play(.jump, times: 2)
        let mouth = CGPoint(x: s.center.x + side * 8, y: s.center.y + s.bounds.height * 0.06)
        UIView.animateKeyframes(withDuration: 1.25, delay: 0, options: [.calculationModeCubic]) {
            UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.25) { t.center = mouth }
            for (i, k) in [0.72, 0.42, 0.01].enumerated() {    // 三口吃完
                UIView.addKeyframe(withRelativeStartTime: 0.3 + 0.23 * Double(i), relativeDuration: 0.12) { t.transform = CGAffineTransform(scaleX: k, y: k) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak s] in s?.shower("♥", 5) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self = self, self.token == mine else { return }
            t.removeFromSuperview()
            self.toy = nil
            self.go(.back)
        }
    }

    private func finish() {
        clear()
        PetCenter.shared.ate(by: winner ?? host.pet)
    }

    // MARK: 雷射筆（v12.17.74）：Pencil 或手指在畫面上晃，牠們追著光點跑

    private var light = CGPoint.zero
    private var lightAt = 0.0
    private var caughtAt = 0.0
    private(set) var caught = 0

    func startLaser() {
        clear()
        let t = PetToy(.laser, "")
        toy = t
        caught = 0
        host.insertSubview(t, at: 0)
        t.center = CGPoint(x: host.bounds.midX, y: host.bounds.midY)
        light = t.center
        lightAt = CACurrentMediaTime()
        host.setPad(true)
        go(.laser)
    }

    /// 光點到這裡了
    func shine(_ p: CGPoint) {
        guard phase == .laser else { return }
        light = p
        lightAt = CACurrentMediaTime()
    }

    private func chase(_ dt: CGFloat) {
        guard let t = toy else { return }
        let now = CACurrentMediaTime()
        if now - lightAt > 15 {                                // 不玩了：放著不動 15 秒自己結束，寫字才不會一直寫不出來
            PetCenter.shared.laserDone(caught)
            return
        }
        t.center = CGPoint(x: t.center.x + (light.x - t.center.x) * min(dt * 26, 1), y: t.center.y + (light.y - t.center.y) * min(dt * 26, 1))
        for (i, s) in host.sprites.enumerated() {
            // 兩隻一左一右圍著光點，不要疊在一起
            let aside = host.paired ? body(s).width * s.bounds.width * 0.62 * (i == 0 ? 1 : -1) : 0
            let feet = CGPoint(x: light.x + aside, y: light.y - s.bounds.height * 0.3)
            let far = hypot(feet.x - s.center.x, feet.y - s.center.y)
            if far < 46 {                                      // 撲到了
                heading[ObjectIdentifier(s)] = nil
                s.walk(nil)
                if now - caughtAt > 1.6 {
                    caughtAt = now
                    caught += 1
                    s.play(.jump, times: 1)
                    PetCenter.shared.caughtLight(caught, by: s)
                }
            } else if now - caughtAt > 0.7 || far > 160 {
                walk(s, to: host.clamp(feet), min(max(far * 2.2, 200), 620) * (i == 0 ? 1 : 0.86), dt)
            }
        }
    }
}

/// 給 CADisplayLink 用：不要抓住整個玩具箱不放
private final class PetLink: NSObject {
    private let run: @MainActor (CFTimeInterval) -> Void
    init(_ run: @escaping @MainActor (CFTimeInterval) -> Void) { self.run = run }
    @MainActor @objc func fire(_ l: CADisplayLink) { run(l.timestamp) }
}
