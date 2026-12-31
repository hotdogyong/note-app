import PencilKit
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

// InkDash.swift（v12.18.0，使用者：長壓直線可以多一個換成虛線那些的選項嗎）
// （筆記 App 的一部分；版本號與檔案清單在 ContentView.swift 開頭；只用 PencilKit，可以在 Mac 上單獨編譯測試）
//
// 一筆還是一筆（照樣長按選取、拖兩端、換顏色、擦），只是加上一層遮罩（PKStroke.mask），看得到的只剩一段一段。
// 沿著線的中間切成一段一段、描粗，就是遮罩；圓、曲線也一樣。換回實線＝把遮罩拿掉。
// 是哪一種記在 randomSeed（筆畫紋路的亂數種子，只有鉛筆、蠟筆用得到）：存檔、搬動、複製都跟著那一筆，不用另外存。
// 所以重新做一筆的地方都要照抄 randomSeed（用 PKStroke.moved(by:)），不然搬一次就認不出是虛線。

enum InkDash: Int, CaseIterable {
    case solid = 0, dashed, dotted, dashDot

    var name: String { ["實線", "虛線", "點線", "一點一劃"][rawValue] }

    // 種子：前 16 位是記號、接著 4 位是哪一種、最後 12 位是遮罩有幾個點（拿來看有沒有被橡皮擦擦過）
    private static let mark: UInt32 = 0xDA5E_0000

    static func of(_ stroke: PKStroke) -> InkDash {
        guard stroke.mask != nil, stroke.randomSeed & 0xFFFF_0000 == mark else { return .solid }
        return InkDash(rawValue: Int((stroke.randomSeed >> 12) & 0xF)) ?? .solid
    }

    /// 換成這一種。橡皮擦擦掉的地方照樣空著
    func apply(_ stroke: PKStroke) -> PKStroke {
        let old = Self.of(stroke)
        var gone: CGPath?                                     // 擦掉的地方
        if let mask = stroke.mask?.cgPath, !Self.untouched(stroke) {
            let whole = old == .solid ? Self.body(of: stroke) : old.cut(stroke) ?? Self.body(of: stroke)
            gone = whole?.subtracting(mask)
        }
        guard self != .solid else {
            guard let gone, let body = Self.body(of: stroke) else {
                return PKStroke(ink: stroke.ink, path: stroke.path, transform: stroke.transform, mask: nil)
            }
            return PKStroke(ink: stroke.ink, path: stroke.path, transform: stroke.transform, mask: Outline(cgPath: body.subtracting(gone)))
        }
        guard var made = cut(stroke) else { return stroke }   // 太短，切不出兩段
        if let gone { made = made.subtracting(gone) }
        func build(_ count: UInt32) -> PKStroke {
            PKStroke(ink: stroke.ink, path: stroke.path, transform: stroke.transform, mask: Outline(cgPath: made),
                     randomSeed: Self.mark | UInt32(rawValue) << 12 | count)
        }
        // 系統收下遮罩時會把曲線換成很多小直線（之後存檔、讀回來都不再變），所以做好才數得準
        let once = build(0xFFF)
        guard gone == nil, let kept = once.mask?.cgPath else { return once }
        return build(Self.points(kept))
    }

    /// 只有沿著線的方向拉長、縮短的（直線拖兩端）：照現在的樣子重新切，不然每一段跟著變長。
    /// 等比例放大縮小、搬動、旋轉的不用；擦過一部分的不重切（擦掉的會跑回來）
    static func refreshed(_ stroke: PKStroke, after t: CGAffineTransform) -> PKStroke {
        let kind = of(stroke)
        guard kind != .solid, abs(t.a - t.d) + abs(t.b + t.c) > 1e-4, untouched(stroke) else { return stroke }
        return kind.apply(stroke)
    }

    // MARK: 怎麼切

    /// 每一段多長、中間空多少（跟線的粗細有關；w：線的粗細）
    private func lengths(_ w: CGFloat) -> [CGFloat] {
        // 很細的線照 1.2 點算，不然密到看起來還是實線；螢光筆很粗，短一點
        let u = max(w, 1.2)
        let thick = u > 10
        switch self {
        case .solid: return [1, 0]
        case .dashed: return thick ? [u * 2.4, u * 1.6] : [u * 4, u * 2.6]
        case .dotted: return [0.01, u * 2.3]
        case .dashDot: return [u * (thick ? 3 : 5), u * 2.2, 0.01, u * 2.2]
        }
    }

    private struct Line { var points: [CGPoint]; var width: CGFloat; var length: CGFloat; var toStroke: CGAffineTransform }

    /// 線的中間（頁面上看到的樣子：拉長過的線，每一段的長度才對）
    private static func line(_ stroke: PKStroke) -> Line? {
        let t = stroke.transform
        guard abs(t.a * t.d - t.b * t.c) > 1e-9, stroke.path.count > 1 else { return nil }
        let k = across(stroke)
        var points: [CGPoint] = []
        var widths: [CGFloat] = []
        for p in stroke.path.interpolatedPoints(by: .distance(1.5)) {
            points.append(p.location.applying(t))
            widths.append(min(p.size.width, p.size.height) * k)
        }
        if let end = stroke.path.last?.location.applying(t), let now = points.last, hypot(end.x - now.x, end.y - now.y) > 0.01 { points.append(end) }
        guard points.count > 1 else { return nil }
        var total: CGFloat = 0
        for i in 1 ..< points.count { total += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y) }
        widths.sort()
        return Line(points: points, width: max(widths[widths.count / 2], 0.3), length: total, toStroke: t.inverted())
    }

    /// 看得到的那幾段（筆畫自己的座標）；太短放不下兩段就沒有
    private func cut(_ stroke: PKStroke) -> CGPath? {
        guard self != .solid, let line = Self.line(stroke) else { return nil }
        var parts = lengths(line.width)
        // 頭尾都要是一段（一點）：把中間空的調一點點，剛好排滿
        let first = parts[0], cycle = parts.reduce(0, +)
        guard line.length > first * 2 + parts[1] * 0.6 else { return nil }
        let k = (line.length - first) / max(((line.length - first) / cycle).rounded(), 1)
        let drawn = stride(from: 0, to: parts.count, by: 2).reduce(0) { $0 + parts[$1] }
        let gap = max((k - drawn) / (cycle - drawn), 0.3)
        for i in stride(from: 1, to: parts.count, by: 2) { parts[i] *= gap }
        let path = CGMutablePath()
        path.addLines(between: line.points)
        // 虛線：兩頭切平，遮罩比線寬（邊緣是筆畫自己的，才乾淨）。點線、一點一劃：點是圓的，遮罩跟線一樣寬、兩頭圓
        let round = self != .dashed
        var back = line.toStroke
        return path.copy(dashingWithPhase: 0, lengths: parts)
            .copy(strokingWithWidth: round ? line.width * 1.06 : line.width * 3 + 2, lineCap: round ? .round : .butt, lineJoin: .round, miterLimit: 4)
            .copy(using: &back)
    }

    /// 整筆的範圍（比線寬一點）
    private static func body(of stroke: PKStroke) -> CGPath? {
        guard let line = line(stroke) else { return nil }
        let path = CGMutablePath()
        path.addLines(between: line.points)
        var back = line.toStroke
        return path.copy(strokingWithWidth: line.width * 3 + 2, lineCap: .round, lineJoin: .round, miterLimit: 4).copy(using: &back)
    }

    /// 線的粗細放大了幾倍（直線拉長只有沿著線的方向變長，粗細沒變）
    private static func across(_ stroke: PKStroke) -> CGFloat {
        let t = stroke.transform
        let area = abs(t.a * t.d - t.b * t.c)
        guard let a = stroke.path.first?.location, let b = stroke.path.last?.location else { return sqrt(area) }
        let d = CGPoint(x: b.x - a.x, y: b.y - a.y), long = hypot(d.x, d.y)
        guard long > 1 else { return sqrt(area) }
        let u = CGPoint(x: d.x / long, y: d.y / long)
        let along = hypot(u.x * t.a + u.y * t.c, u.x * t.b + u.y * t.d)
        return along > 1e-6 ? area / along : sqrt(area)
    }

    /// 沒有被橡皮擦擦過：沒有遮罩，或虛線的遮罩還是切好時的那一個
    private static func untouched(_ stroke: PKStroke) -> Bool {
        guard let mask = stroke.mask else { return true }
        guard of(stroke) != .solid else { return false }
        let made = stroke.randomSeed & 0xFFF
        return made != 0xFFF && made == points(mask.cgPath)
    }

    private static func points(_ path: CGPath) -> UInt32 {
        var n: UInt32 = 0
        path.applyWithBlock { if $0.pointee.type != .closeSubpath { n += 1 } }
        return n % 0xFFF
    }

    #if canImport(UIKit)
    typealias Outline = UIBezierPath
    #else
    typealias Outline = NSBezierPath
    #endif
}
