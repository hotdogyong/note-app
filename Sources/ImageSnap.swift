import UIKit

// ImageSnap.swift（v12.17.12，使用者：白板上好幾張課程影片截圖要上下接成一長條，每張都要自己調大小、對不齊）
// 拖圖片時（頁面座標）：
// ・靠近另一張的下緣／上緣（左右大致重疊）→ 預覽「同寬、等比例、左邊對齊，緊接在下面／上面」
// ・靠近左緣／右緣（上下大致重疊）→「同高，接在左邊／右邊，上緣對齊」
// ・都沒有 → 一般對齊：邊緣或中心跟附近的圖片、文字方塊差一點點就吸過去，畫細線
// 真的套用、畫預覽、復原在 NotebookView（imageSnapMove／imageSnapEnd／arrangeImages）。

enum ImageSnap {
    static let onKey = "imageSnapOn"
    static let gapKey = "imageSnapGap"

    static var enabled: Bool { UserDefaults.standard.object(forKey: onKey) as? Bool ?? true }
    /// 接起來時留的縫（頁面座標的點；白板設定可以改，預設 0）
    static var gap: CGFloat { CGFloat(UserDefaults.standard.double(forKey: gapKey)) }

    /// 接到另一張旁邊：回傳縮放後的位置大小、接的是哪一張
    static func attach(_ m: CGRect, others: [CGRect], threshold t: CGFloat, gap: CGFloat) -> (rect: CGRect, target: CGRect)? {
        guard m.width > 0.5, m.height > 0.5 else { return nil }
        let aspect = m.height / m.width
        var best: (d: CGFloat, rect: CGRect, target: CGRect)?
        func consider(_ d: CGFloat, _ rect: CGRect, _ target: CGRect) {
            if best == nil || d < best!.d { best = (d, rect, target) }
        }
        for r in others where r.width > 0.5 && r.height > 0.5 {
            let ox = min(m.maxX, r.maxX) - max(m.minX, r.minX)
            let oy = min(m.maxY, r.maxY) - max(m.minY, r.minY)
            if ox > min(m.width, r.width) * 0.3 {
                let h = r.width * aspect
                let below = abs(m.minY - r.maxY)
                if below < t { consider(below, CGRect(x: r.minX, y: r.maxY + gap, width: r.width, height: h), r) }
                let above = abs(m.maxY - r.minY)
                if above < t { consider(above, CGRect(x: r.minX, y: r.minY - gap - h, width: r.width, height: h), r) }
            }
            if oy > min(m.height, r.height) * 0.3 {
                let w = r.height / aspect
                let right = abs(m.minX - r.maxX)
                if right < t { consider(right, CGRect(x: r.maxX + gap, y: r.minY, width: w, height: r.height), r) }
                let left = abs(m.maxX - r.minX)
                if left < t { consider(left, CGRect(x: r.minX - gap - w, y: r.minY, width: w, height: r.height), r) }
            }
        }
        return best.map { ($0.rect, $0.target) }
    }

    /// 縮放時的對齊（v12.17.25）：對角固定，拖的那個角的橫、直兩條邊靠近別的東西的邊或中線 → 等比例調成剛好對齊
    static func alignScale(_ m: CGRect, fixed f: CGPoint, others: [CGRect], threshold t: CGFloat) -> (rect: CGRect, lines: [(CGPoint, CGPoint)]) {
        // 拖的那個角＝離固定角最遠的那個（v12.17.33：以前用「剛好等於」判斷，小數差一點就判錯，圖跳到固定角的另一邊）
        let mc = CGPoint(x: abs(f.x - m.minX) <= abs(f.x - m.maxX) ? m.maxX : m.minX,
                         y: abs(f.y - m.minY) <= abs(f.y - m.maxY) ? m.maxY : m.minY)
        let ratio = m.height / max(m.width, 0.001)
        var best: (d: CGFloat, width: CGFloat)?
        for r in others {
            for b in [r.minX, r.midX, r.maxX] where abs(mc.x - b) < t && abs(b - f.x) > 20 && (b - f.x) * (mc.x - f.x) > 0 {
                if best == nil || abs(mc.x - b) < best!.d { best = (abs(mc.x - b), abs(b - f.x)) }
            }
            for b in [r.minY, r.midY, r.maxY] where abs(mc.y - b) < t && abs(b - f.y) > 20 && (b - f.y) * (mc.y - f.y) > 0 {
                if best == nil || abs(mc.y - b) < best!.d { best = (abs(mc.y - b), abs(b - f.y) / ratio) }
            }
        }
        var out = m
        if let b = best {
            let w = b.width, h = w * ratio
            out = CGRect(x: mc.x > f.x ? f.x : f.x - w, y: mc.y > f.y ? f.y : f.y - h, width: w, height: h)
        }
        // 畫線：調好之後拖的那個角的兩條邊，跟哪個東西剛好對齊就畫
        let nc = CGPoint(x: mc.x > f.x ? out.maxX : out.minX, y: mc.y > f.y ? out.maxY : out.minY)
        var lines: [(CGPoint, CGPoint)] = []
        if let r = others.first(where: { o in [o.minX, o.midX, o.maxX].contains { abs($0 - nc.x) < 0.5 } }) {
            lines.append((CGPoint(x: nc.x, y: min(out.minY, r.minY) - 12), CGPoint(x: nc.x, y: max(out.maxY, r.maxY) + 12)))
        }
        if let r = others.first(where: { o in [o.minY, o.midY, o.maxY].contains { abs($0 - nc.y) < 0.5 } }) {
            lines.append((CGPoint(x: min(out.minX, r.minX) - 12, y: nc.y), CGPoint(x: max(out.maxX, r.maxX) + 12, y: nc.y)))
        }
        return (out, lines)
    }

    /// 一般對齊：要平移多少、要畫哪幾條細線（線的兩端，頁面座標）
    static func align(_ m: CGRect, others: [CGRect], threshold t: CGFloat) -> (dx: CGFloat, dy: CGFloat, lines: [(CGPoint, CGPoint)]) {
        var bestX: (d: CGFloat, shift: CGFloat, at: CGFloat, r: CGRect)?
        var bestY: (d: CGFloat, shift: CGFloat, at: CGFloat, r: CGRect)?
        let mx = [m.minX, m.midX, m.maxX]
        let my = [m.minY, m.midY, m.maxY]
        for r in others {
            for a in mx {
                for b in [r.minX, r.midX, r.maxX] where abs(a - b) < t {
                    if bestX == nil || abs(a - b) < bestX!.d { bestX = (abs(a - b), b - a, b, r) }
                }
            }
            for a in my {
                for b in [r.minY, r.midY, r.maxY] where abs(a - b) < t {
                    if bestY == nil || abs(a - b) < bestY!.d { bestY = (abs(a - b), b - a, b, r) }
                }
            }
        }
        let dx = bestX?.shift ?? 0
        let dy = bestY?.shift ?? 0
        let moved = m.offsetBy(dx: dx, dy: dy)
        var lines: [(CGPoint, CGPoint)] = []
        if let x = bestX {
            lines.append((CGPoint(x: x.at, y: min(moved.minY, x.r.minY) - 12), CGPoint(x: x.at, y: max(moved.maxY, x.r.maxY) + 12)))
        }
        if let y = bestY {
            lines.append((CGPoint(x: min(moved.minX, y.r.minX) - 12, y: y.at), CGPoint(x: max(moved.maxX, y.r.maxX) + 12, y: y.at)))
        }
        return (dx, dy, lines)
    }
}
