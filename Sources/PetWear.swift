import SwiftUI
import UIKit

// PetWear.swift（v12.17.74，使用者：寵物戴東西）：越熟解鎖越多。
// 每一格的頭頂在哪裡由 PetSheet.tops 自己找（網友畫的圖每隻都不一樣），所以跑、跳的時候也跟著頭動；
// 還是不準的話，設定裡可以自己調大小、位置（每一隻分開記）。

struct PetHat: Identifiable, Sendable {
    let id: String
    let face: String                  // 小圖；聖誕帽沒有這個小圖，自己畫
    let name: String
    /// 要多熟才能戴（1～5）
    let level: Int
    /// 蓋住頭多少（自己高度的幾分之幾）
    var sink: CGFloat = 0.22
    var scale: CGFloat = 1

    static let all: [PetHat] = [
        PetHat(id: "santa", face: "🎅", name: "聖誕帽", level: 1, sink: 0.24, scale: 1.25),
        PetHat(id: "sprout", face: "🌱", name: "小芽", level: 1, sink: 0.12, scale: 0.75),
        PetHat(id: "flower", face: "🌸", name: "小花", level: 1, sink: 0.4, scale: 0.7),
        PetHat(id: "bow", face: "🎀", name: "蝴蝶結", level: 1, sink: 0.34, scale: 0.8),
        PetHat(id: "cap", face: "🧢", name: "棒球帽", level: 2, sink: 0.36),
        PetHat(id: "straw", face: "👒", name: "草帽", level: 2, sink: 0.3, scale: 1.1),
        PetHat(id: "butterfly", face: "🦋", name: "蝴蝶", level: 2, sink: 0.24, scale: 0.7),
        PetHat(id: "tophat", face: "🎩", name: "高禮帽", level: 3),
        PetHat(id: "star", face: "🌟", name: "星星", level: 3, sink: 0.08, scale: 0.75),
        PetHat(id: "chick", face: "🐣", name: "小雞", level: 3, sink: 0.12, scale: 0.8),
        PetHat(id: "crown", face: "👑", name: "皇冠", level: 4),
        PetHat(id: "rainbow", face: "🌈", name: "彩虹", level: 4, sink: 0.1, scale: 1.1),
        PetHat(id: "saturn", face: "🪐", name: "土星", level: 5, sink: 0.05, scale: 0.95),
        PetHat(id: "grad", face: "🎓", name: "學士帽", level: 5, sink: 0.36, scale: 1.15),
    ]

    static func find(_ id: String) -> PetHat? { all.first { $0.id == id } }
}

/// 現在戴什麼、自己調過的位置和大小（位置是一格的幾分之幾）
struct PetWear: Codable, Equatable, Sendable {
    var hat = ""                      // 空的＝說好了不戴
    var dx = 0.0
    var dy = 0.0
    var size = 1.0
}

@MainActor
enum PetHatArt {
    private static var made: [String: UIImage] = [:]

    /// 一張正方形、背景透明的圖
    static func image(_ hat: PetHat) -> UIImage {
        if let done = made[hat.id] { return done }
        let side: CGFloat = 168
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            if hat.id == "santa" {
                santa(side)
            } else {
                let text = NSAttributedString(string: hat.face, attributes: [.font: UIFont.systemFont(ofSize: side / 1.2)])
                let size = text.size()
                text.draw(at: CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2))
            }
        }
        made[hat.id] = image
        return image
    }

    private static func santa(_ s: CGFloat) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
        let cone = UIBezierPath()
        cone.move(to: p(0.16, 0.76))
        cone.addCurve(to: p(0.60, 0.13), controlPoint1: p(0.20, 0.42), controlPoint2: p(0.40, 0.13))
        cone.addCurve(to: p(0.90, 0.46), controlPoint1: p(0.76, 0.13), controlPoint2: p(0.88, 0.28))
        cone.addCurve(to: p(0.71, 0.38), controlPoint1: p(0.84, 0.40), controlPoint2: p(0.78, 0.37))
        cone.addCurve(to: p(0.82, 0.76), controlPoint1: p(0.76, 0.50), controlPoint2: p(0.80, 0.62))
        cone.close()
        UIColor(red: 0.86, green: 0.13, blue: 0.16, alpha: 1).setFill()
        cone.fill()
        let line = UIColor(red: 0.35, green: 0.05, blue: 0.08, alpha: 1)
        line.setStroke()
        cone.lineWidth = s * 0.022
        cone.lineJoinStyle = .round
        cone.stroke()
        for shape in [UIBezierPath(roundedRect: CGRect(x: 0.09 * s, y: 0.70 * s, width: 0.80 * s, height: 0.19 * s), cornerRadius: 0.095 * s),
                      UIBezierPath(ovalIn: CGRect(x: 0.80 * s, y: 0.40 * s, width: 0.18 * s, height: 0.18 * s))] {
            UIColor.white.setFill()
            shape.fill()
            shape.lineWidth = s * 0.02
            line.withAlphaComponent(0.55).setStroke()
            shape.stroke()
        }
    }

    /// 帽子的大小（照頭的寬度）
    static func side(_ hat: PetHat, _ wear: PetWear, _ sheet: PetSheet, width: CGFloat) -> CGFloat {
        min(sheet.head * 0.86, 0.54) * hat.scale * CGFloat(wear.size) * width
    }

    /// 帽子的中心（在寵物那一格裡）
    static func center(_ hat: PetHat, _ wear: PetWear, _ sheet: PetSheet, _ action: PetAction, _ frame: Int, in size: CGSize) -> CGPoint {
        let row = sheet.tops.indices.contains(action.rawValue) ? sheet.tops[action.rawValue] : []
        let top = row.indices.contains(frame) ? row[frame] : CGPoint(x: 0.5, y: 0.1)
        let side = side(hat, wear, sheet, width: size.width)
        return CGPoint(x: (top.x + CGFloat(wear.dx)) * size.width, y: (top.y + CGFloat(wear.dy)) * size.height - side * (0.5 - hat.sink))
    }

    /// 一格不會動的圖，連帽子一起（設定頁的預覽、合照）。上面多留一塊給帽子
    static func still(_ sheet: PetSheet, _ action: PetAction, _ frame: Int, wear: PetWear?, width: CGFloat) -> UIImage? {
        guard let figure = sheet.frame(action, frame) else { return nil }
        let size = CGSize(width: width, height: width * PetSheet.cell.height / PetSheet.cell.width)
        // 上面照戴的東西留地方（跳起來那格最高）
        var room: CGFloat = 0
        if let w = wear, let hat = PetHat.find(w.hat) {
            room = max(0, side(hat, w, sheet, width: size.width) / 2 - center(hat, w, sheet, action, frame, in: size).y) + 2
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(size: CGSize(width: size.width, height: size.height + room), format: format).image { _ in
            UIImage(cgImage: figure).draw(in: CGRect(x: 0, y: room, width: size.width, height: size.height))
            guard let w = wear, let hat = PetHat.find(w.hat) else { return }
            let side = side(hat, w, sheet, width: size.width)
            let c = center(hat, w, sheet, action, frame, in: size)
            image(hat).draw(in: CGRect(x: c.x - side / 2, y: c.y - side / 2 + room, width: side, height: side))
        }
    }
}
