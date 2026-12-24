import UIKit

// PetPlay.swift（v12.17.73，使用者：寵物還能多弄一些功能嗎，好玩）：跟寵物玩。
// ・點心：念書每 25 分鐘多一個。拖著點心走牠會追，放開（或點一下）就跑過來吃。
// ・丟球：手指甩出去會滑、會撞牆彈回來，牠追過去叼回來，可以一直丟。
// ・猜拳在 Pet.swift（只有泡泡和按鈕）。
// 只有手指碰得到；Pencil 一下筆就全部收起來，不擋寫字。

final class PetToy: UILabel {
    enum Kind: Equatable { case ball, snack }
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
    }

    required init?(coder: NSCoder) { fatalError() }
}

@MainActor
final class PetToyBox: NSObject {
    /// 放著等手指、手指拿著、球在滾、牠跑過去、叼回來、正在吃、吃完走回去
    enum Phase: String { case ready, held, rolling, fetch, carry, eating, back }

    private unowned let host: PetHostView
    private(set) var toy: PetToy?
    private(set) var phase = Phase.ready
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var v = CGVector.zero
    private var side: CGFloat = 1
    private var token = 0
    private(set) var throwsDone = 0

    init(_ host: PetHostView) {
        self.host = host
        super.init()
    }

    var isOut: Bool { toy != nil || phase == .back }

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
        t.center = beside()
        t.transform = CGAffineTransform(scaleX: 0.2, y: 0.2)
        UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.55, initialSpringVelocity: 0, options: [.allowUserInteraction]) { t.transform = .identity }
        rest()
    }

    /// 牠旁邊靠畫面中間那一側、腳的高度
    private func beside() -> CGPoint {
        let b = host.pet.bodyFrame
        let right = b.midX < host.bounds.midX
        return inside(CGPoint(x: right ? b.maxX + 46 : b.minX - 46, y: b.maxY - 22))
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
            if t.kind == .snack { self.go(.fetch) } else { self.clear() }
        }
    }

    func clear() {
        token += 1
        link?.invalidate()
        link = nil
        if phase == .fetch || phase == .carry || phase == .back { host.pet.walk(nil) }
        phase = .ready
        guard let t = toy else { return }
        toy = nil
        UIView.animate(withDuration: 0.2, animations: {
            t.alpha = 0
            t.transform = CGAffineTransform(scaleX: 0.4, y: 0.4)
        }, completion: { _ in t.removeFromSuperview() })
    }

    // MARK: 手指

    @objc private func drag(_ g: UIPanGestureRecognizer) {
        guard let t = toy, phase != .eating else { return }
        let p = g.location(in: host)
        switch g.state {
        case .began:
            host.close()
            t.center = inside(p)
            go(.held)
        case .changed:
            if phase == .held { t.center = inside(p) }
        case .ended, .cancelled, .failed:
            guard phase == .held else { return }
            let speed = g.velocity(in: host)
            if t.kind == .ball { roll(CGVector(dx: speed.x, dy: speed.y)) } else { go(.fetch) }
        default: break
        }
    }

    @objc func tapped() {
        guard let t = toy, phase == .ready else { return }
        host.close()
        if t.kind == .snack {
            go(.fetch)
        } else {                                               // 點一下：隨便往一個方向丟
            let angle = CGFloat.random(in: 0.15 ... 0.85) * .pi
            roll(CGVector(dx: cos(angle) * 1500, dy: -sin(angle) * 1100))
        }
    }

    /// 丟出去
    func roll(_ speed: CGVector) {
        let size = hypot(speed.dx, speed.dy)
        let k = size > 2600 ? 2600 / size : 1
        v = CGVector(dx: speed.dx * k, dy: speed.dy * k)
        throwsDone += 1
        go(.rolling)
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
        link?.isPaused = false
    }

    // MARK: 每一格

    private func step(_ now: CFTimeInterval) {
        let dt = CGFloat(last == 0 ? 1.0 / 60 : min(now - last, 0.05))
        last = now
        switch phase {
        case .ready, .eating: link?.isPaused = true
        case .held:
            // 拿著點心走：牠會跟過來，但是比手指慢，可以逗牠
            guard let t = toy, t.kind == .snack else { return }
            let far = hypot(t.center.x - host.pet.center.x, t.center.y - host.pet.center.y) > 120
            if far { walk(to: stand(by: t.center), 250, dt) } else { host.pet.walk(nil) }
        case .rolling:
            slide(dt)
            guard let t = toy else { return }
            walk(to: stand(by: t.center), 420, dt)
            if hypot(v.dx, v.dy) < 30 { phase = .fetch }
        case .fetch:
            guard let t = toy else { return }
            guard walk(to: stand(by: t.center), 460, dt) else { return }
            if t.kind == .snack { eat(t) } else { phase = .carry }
        case .carry:
            let done = walk(to: host.home, 340, dt)
            hold()
            if done { putDown() }
        case .back:
            if walk(to: host.home, 340, dt) { finish() }
        }
    }

    /// 球滑行：慢慢停，碰到邊彈回來
    private func slide(_ dt: CGFloat) {
        guard let t = toy else { return }
        var p = CGPoint(x: t.center.x + v.dx * dt, y: t.center.y + v.dy * dt)
        let r = room
        if p.x < r.minX || p.x > r.maxX { v.dx *= -0.72; p.x = min(max(p.x, r.minX), r.maxX) }
        if p.y < r.minY || p.y > r.maxY { v.dy *= -0.72; p.y = min(max(p.y, r.minY), r.maxY) }
        let slow = exp(-1.9 * dt)
        v = CGVector(dx: v.dx * slow, dy: v.dy * slow)
        t.center = p
        t.transform = t.transform.rotated(by: v.dx * dt / 20)
    }

    /// 站在東西旁邊：東西在牠前面、腳的高度
    private func stand(by p: CGPoint) -> CGPoint {
        let pet = host.pet
        let b = pet.sheet?.body ?? CGRect(x: 0.2, y: 0.05, width: 0.6, height: 0.95)
        let reach = b.width * pet.bounds.width * 0.5 + 10
        if abs(p.x - pet.center.x) > 6 { side = p.x > pet.center.x ? 1 : -1 }
        return host.clamp(CGPoint(x: p.x - side * reach, y: p.y + 22 - (b.maxY - 0.5) * pet.bounds.height))
    }

    /// 往那裡走一格；到了回 true
    @discardableResult
    private func walk(to target: CGPoint, _ speed: CGFloat, _ dt: CGFloat) -> Bool {
        let pet = host.pet
        let dx = target.x - pet.center.x, dy = target.y - pet.center.y
        let far = hypot(dx, dy)
        guard far > 2 else {
            pet.walk(nil)
            return true
        }
        let part = min(speed * dt / far, 1)
        pet.center = CGPoint(x: pet.center.x + dx * part, y: pet.center.y + dy * part)
        if abs(dx) > 5 { pet.walk(dx > 0 ? .runRight : .runLeft) } else { pet.walk(side > 0 ? .runRight : .runLeft) }
        host.moved()
        return false
    }

    /// 叼在前面
    private func hold() {
        guard let t = toy else { return }
        let pet = host.pet
        let b = pet.sheet?.body ?? CGRect(x: 0.2, y: 0.05, width: 0.6, height: 0.95)
        let forward: CGFloat = host.home.x >= pet.center.x ? 1 : -1
        t.center = CGPoint(x: pet.center.x + forward * b.width * pet.bounds.width * 0.42, y: pet.center.y + pet.bounds.height * 0.17)
    }

    private func putDown() {
        guard let t = toy else { return }
        host.pet.play(.jump, times: 1)
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.6, initialSpringVelocity: 0, options: [.allowUserInteraction]) {
            t.transform = .identity
            t.center = self.beside()
        }
        rest()
        PetCenter.shared.fetched(throwsDone)
    }

    // MARK: 吃

    private func eat(_ t: PetToy) {
        phase = .eating
        token += 1
        let mine = token
        let pet = host.pet
        pet.play(.jump, times: 2)
        let mouth = CGPoint(x: pet.center.x + side * 8, y: pet.center.y + pet.bounds.height * 0.06)
        UIView.animateKeyframes(withDuration: 1.25, delay: 0, options: [.calculationModeCubic]) {
            UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.25) { t.center = mouth }
            for (i, k) in [0.72, 0.42, 0.01].enumerated() {    // 三口吃完
                UIView.addKeyframe(withRelativeStartTime: 0.3 + 0.23 * Double(i), relativeDuration: 0.12) { t.transform = CGAffineTransform(scaleX: k, y: k) }
            }
        }
        for i in 0 ..< 5 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7 + 0.2 * Double(i)) { [weak pet] in pet?.heart() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self = self, self.token == mine else { return }
            t.removeFromSuperview()
            self.toy = nil
            self.go(.back)
        }
    }

    private func finish() {
        clear()
        PetCenter.shared.ate()
    }
}

/// 給 CADisplayLink 用：不要抓住整個玩具箱不放
private final class PetLink: NSObject {
    private let run: @MainActor (CFTimeInterval) -> Void
    init(_ run: @escaping @MainActor (CFTimeInterval) -> Void) { self.run = run }
    @MainActor @objc func fire(_ l: CADisplayLink) { run(l.timestamp) }
}
