import UIKit
import PencilKit

// InkTie.swift：寫在文字方塊、照片上的筆跡是誰的（v12.20.0）
// （筆記 App 的一部分；版本號與檔案清單在 ContentView.swift 開頭）
//
// v12.17.31、.35 起，拖照片、方塊時，蓋住六成以上的筆跡一起搬，不管是先寫的還是後寫的。
// 使用者：貼上去碰到本來就在那裡的筆跡，再移動就把它們也帶走，很麻煩。選的做法是「時間加按鈕」：
//  1. 每個方塊、照片記住「什麼時候放在這裡的」，之後才寫上去的筆跡才是它的，才跟著走。
//  2. 搬到新的地方，時間重新算，跟著來的那幾筆記下來（mine），不然它們會變成「比較早寫的」。
//  3. 判斷錯的時候，工具列的「筆跡」鈕按一下切換，也是記在這裡。
// 沒有記錄的（這版以前就在的）：不知道誰先誰後，照舊全部帶著走；搬過一次、或按過那顆鈕之後就有記錄了。

/// 這個方塊（照片）什麼時候放在現在的位置；比那時候早、但也是它的筆跡
struct InkTie: Codable, Hashable, Sendable {
    var since: Double                     // 2001 年起算的秒數，跟筆跡的下筆時間同一種
    var mine: [Int64]? = nil

    static func now(_ mine: [Int64] = []) -> InkTie {
        InkTie(since: Date().timeIntervalSinceReferenceDate, mine: mine.isEmpty ? nil : mine)
    }

    /// 寫回資料的時候（NotebookModel）：剛放上來、沒有記錄的，記下現在；同一個方塊的記錄掉了就補回來。
    /// 以前就在這一本裡、本來就沒有記錄的不動（不可以把跟著走的變成不跟）。exact：上一步放回來的，照給的
    static func stamp<T: InkTied>(_ items: inout [T], previous: [T], seen: inout Set<UUID>, exact: Bool) {
        var had: [UUID: InkTie] = [:]
        for b in previous {
            if let t = b.tie { had[b.id] = t } else { seen.insert(b.id) }
        }
        for i in items.indices where items[i].tie == nil {
            if let t = had[items[i].id] {
                if exact { seen.insert(items[i].id) } else { items[i].tie = t }
            } else if !seen.contains(items[i].id) {
                items[i].tie = .now()
            }
        }
    }
}

protocol InkTied {
    var id: UUID { get }
    var tie: InkTie? { get set }
    var x: CGFloat { get }
    var y: CGFloat { get }
}

extension TextBox: InkTied { }
extension ImageBox: InkTied { }

extension InkTie {
    /// 除了筆跡是誰的，其他都一樣：只按了「筆跡」鈕，不要多一步按了看不出差別的上一步
    static func alike<T: InkTied & Equatable>(_ a: [T], _ b: [T]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { p, q in
            var p = p
            p.tie = q.tie
            return p == q
        }
    }

    /// 沒打開的筆記本裡，Claude 把方塊換了地方：筆跡沒有跟著，時間重新算
    static func moved<T: InkTied>(_ items: [T], from old: [T]) -> [T] {
        let was = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return items.map { b in
            guard let o = was[b.id], let t = b.tie, o.tie == t, abs(o.x - b.x) > 0.5 || abs(o.y - b.y) > 0.5 else { return b }
            var n = b
            n.tie = .now(t.mine ?? [])
            return n
        }
    }
}

extension PKStroke {
    /// 真正的下筆時間。螢光筆的時間換成了記號（Models.swift），真的藏在記號的小數裡；這版以前畫的螢光筆沒有，當成很久以前
    var writtenAt: Double {
        let t = path.creationDate.timeIntervalSinceReferenceDate
        guard hasHighlighterStamp(self) else { return t }
        let hidden = t - highlighterStampTime
        return abs(hidden) < 1e-7 ? 0 : highlighterEpoch + hidden * highlighterSqueeze
    }

    /// 複製出來的那一筆：下筆時間跟原本的一樣，換一個種子才分得出來是哪一份（虛線的種子記著是哪一種，不能換）
    var reseeded: PKStroke {
        guard InkDash.of(self) == .solid else { return self }
        return PKStroke(ink: ink, path: path, transform: transform, mask: mask, randomSeed: UInt32.random(in: 1 ... 0xDA5D_FFFF))
    }

    /// 認得這一筆的鑰匙：下筆時間（毫秒）＋種子的後 22 位。搬動、存檔、擦掉一部分都不變
    var tieKey: Int64 { InkMark.key(time: writtenAt, seed: randomSeed) }
}

/// 一筆筆跡裡，判斷是誰的要用到的部分
struct InkMark: Sendable {
    let index: Int                        // 在畫布上是第幾筆
    let rect: CGRect
    let time: Double
    let seed: UInt32

    init(_ stroke: PKStroke, index: Int) {
        self.index = index
        rect = stroke.renderBounds
        time = stroke.writtenAt
        seed = stroke.randomSeed
    }

    var key: Int64 { Self.key(time: time, seed: seed) }

    static func key(time: Double, seed: UInt32) -> Int64 {
        Int64((max(time, 0) * 1000).rounded()) << 22 | Int64(seed & 0x3F_FFFF)
    }

    static func all(_ strokes: [PKStroke]) -> [InkMark] {
        strokes.enumerated().map { InkMark($1, index: $0) }
    }

    /// 這一筆有多少在這個範圍裡（0～1）
    func share(in area: CGRect, turned angle: CGFloat = 0) -> CGFloat {
        guard angle != 0 else {
            guard rect.intersects(area) else { return 0 }
            let both = rect.intersection(area)
            return both.width * both.height / max(rect.width * rect.height, 0.0001)
        }
        // 轉過的照片：取 25 個點，看幾個在裡面
        let c = CGPoint(x: area.midX, y: area.midY)
        var inside = 0
        for i in 0 ..< 5 {
            for j in 0 ..< 5 {
                let dx = rect.minX + rect.width * (CGFloat(i) + 0.5) / 5 - c.x
                let dy = rect.minY + rect.height * (CGFloat(j) + 0.5) / 5 - c.y
                let x = dx * cos(angle) + dy * sin(angle), y = dy * cos(angle) - dx * sin(angle)
                if abs(x) <= area.width / 2, abs(y) <= area.height / 2 { inside += 1 }
            }
        }
        return CGFloat(inside) / 25
    }
}

/// 方塊、照片在頁面上佔的地方
struct InkHolder {
    let id: UUID
    var area: CGRect
    var angle: CGFloat = 0
    var tie: InkTie?

    /// 是它的筆跡嗎。among：同一個地方的筆跡（複製出來的兩份時間一樣，要看種子是哪一份）
    func claims(among marks: [InkMark]) -> (InkMark) -> Bool {
        guard let tie else { return { _ in true } }           // 沒有記錄：照舊全部
        let mine = Set(tie.mine ?? [])
        if mine.isEmpty { return { $0.time > tie.since } }
        let here = Set(marks.map(\.key))
        var loose: [Int64: Bool] = [:]                        // 哪一毫秒 → 那一筆找不到原本的種子（換過虛線的樣子，種子會變）
        for k in mine where k >> 22 > 0 && !here.contains(k) { loose[k >> 22] = true }
        return { m in
            if m.time > tie.since || mine.contains(m.key) { return true }
            let ms = m.key >> 22
            return ms > 0 && (loose[ms] ?? loose[ms - 1] ?? loose[ms + 1]) != nil
        }
    }
}

enum InkFollow {
    /// 六成以上在裡面才算寫在上面
    static let enough: CGFloat = 0.6

    struct Result {
        var under: [InkMark] = []                             // 底下的全部
        var mine: [UUID: [InkMark]] = [:]                     // 會跟著走的，分別是誰的
        var follow: [InkMark] { mine.values.flatMap { $0 }.sorted { $0.index < $1.index } }
        var count: Int { mine.values.reduce(0) { $0 + $1.count } }
        func keys(_ id: UUID) -> [Int64] { (mine[id] ?? []).map(\.key) }
        /// 底下的全部算它們的（按「筆跡」鈕）
        var everyone: [UUID: [Int64]] = [:]
    }

    /// 這些東西一起動：底下有哪些筆跡、哪些跟著走。
    /// whole：整組照片的外框（中間縫裡的也算在上面）；others：留在原地的方塊、照片——比較晚放的、說是它的，就不帶走
    static func sort(_ marks: [InkMark], moving: [InkHolder], whole: CGRect? = nil, others: [InkHolder] = []) -> Result {
        var out = Result()
        var owner: [Int] = []
        for m in marks {
            var best = -1
            var most: CGFloat = 0
            for (i, h) in moving.enumerated() {
                let s = m.share(in: h.area, turned: h.angle)
                if s > most { most = s; best = i }
            }
            guard most >= enough || (whole.map { m.share(in: $0) >= enough } ?? false) else { continue }
            out.under.append(m)
            owner.append(max(best, 0))
        }
        guard !out.under.isEmpty, !moving.isEmpty else { return out }
        let claims = moving.map { $0.claims(among: out.under) }
        let rivals = others.filter { o in o.tie != nil && moving.contains { $0.area.intersects(o.area) } }
            .map { (holder: $0, claims: $0.claims(among: out.under)) }
        for (m, i) in zip(out.under, owner) {
            out.everyone[moving[i].id, default: []].append(m.key)
            // 照片中間的縫：不在哪一張上面，有一張說是它的就算
            let onOne = m.share(in: moving[i].area, turned: moving[i].angle) > 0
            guard let mine = onOne ? (claims[i](m) ? i : nil) : claims.indices.first(where: { claims[$0](m) }) else { continue }
            let since = moving[mine].tie?.since ?? -.infinity
            if rivals.contains(where: { ($0.holder.tie?.since ?? 0) > since
                && m.share(in: $0.holder.area, turned: $0.holder.angle) >= enough && $0.claims(m) }) { continue }
            out.mine[moving[mine].id, default: []].append(m)
        }
        return out
    }

    /// 方塊、照片跟筆跡一起搬、複製、剪貼的時候：哪一筆是誰的（在 marks 裡第幾個）。
    /// 記在 mine 裡的一定算；不在上面太多（一半以上）的不算
    static func shares(_ marks: [InkMark], _ holders: [InkHolder]) -> [UUID: [Int]] {
        guard !marks.isEmpty, !holders.isEmpty else { return [:] }
        let claims = holders.map { $0.claims(among: marks) }
        let known = holders.map { Set($0.tie?.mine ?? []) }
        var out: [UUID: [Int]] = [:]
        for (k, m) in marks.enumerated() {
            if let i = known.firstIndex(where: { $0.contains(m.key) }) {
                out[holders[i].id, default: []].append(k)
                continue
            }
            var best = -1
            var most: CGFloat = 0
            for (i, h) in holders.enumerated() {
                let s = m.share(in: h.area, turned: h.angle)
                if s > most { most = s; best = i }
            }
            if best >= 0, most >= 0.5, claims[best](m) { out[holders[best].id, default: []].append(k) }
        }
        return out
    }
}
