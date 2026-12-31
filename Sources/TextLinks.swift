import SwiftUI
import UIKit

// TextLinks.swift：文字方塊的外框樣式、方塊之間的連線（v12.13.0，照 GUGA；使用者給了截圖）
// （筆記 App 的一部分；版本號與檔案清單在 ContentView.swift 開頭）
//
// 外框樣式：TextBox.fill（顏色；nil＝沒有樣式）、fillMode（0 整個填滿、1 外框＋上面一條、2 只有外框）、shape（0 方、1 圓角、2 圓頭）。
//   選取文字方塊 → 下面工具列的調色盤 →「卡片樣式」面板；可以「存成預設」（之後新的文字方塊都用它）、「套用預設」、「清除」。
// 連線：選取文字方塊時四邊各有一個灰色的點；從點往外拉，放開的地方會多一個文字方塊，中間一條直角轉彎、有箭頭的線。
//   拉到另一個已經有的文字方塊上：直接連過去。資料在 NotePage.links；方塊搬動、改大小時線自己跟著。
//   刪掉其中一個方塊，線就不畫了（復原方塊，線會回來）。目前不能單獨選取、刪除一條線。

/// 兩個文字方塊之間的連線
struct BoxLink: Codable, Hashable, Identifiable {
    var id = UUID()
    var from: UUID
    var fromSide: Int          // 從哪一邊出來：0 上、1 右、2 下、3 左
    var to: UUID
    var toSide: Int            // 接到哪一邊
    // 線的樣子（v12.14.0；點一下線 → 跳出的小工具列可以改）。都是 nil＝預設：灰色、實線、粗細 2、箭頭在尾端、直角轉彎
    var rgb: [Double]? = nil
    var dash: Bool? = nil
    var width: Double? = nil
    var arrow: Int? = nil      // 0 尾端有箭頭、1 沒有箭頭、2 兩端都有
    var route: Int? = nil      // 0 直角轉彎、1 直線、2 曲線
    // 線上的字（v12.17.20）：label＝這條線自己的（畫在分岔後自己那段，沒有成束就畫在整條線中間）；
    // trunkLabel＝同一束（同一個方塊、同一邊出來、直角轉彎）共用主幹上的字，一束只畫第一個
    var label: String? = nil
    var trunkLabel: String? = nil
    var labelFontSize: Double? = nil   // 線上字的大小（v12.17.24；nil＝13）

    var labelPoint: CGFloat { CGFloat(labelFontSize ?? Double(BoxLinkPath.labelFontSize)) }
}

/// 一條線排好的樣子（畫面座標）
struct LaidLink {
    var path: CGPath
    var points: [CGPoint]                // 折線（判斷點在主幹還是分支、放字用）
    var trunkEnd: CGPoint? = nil         // 有成束：主幹從起點到這裡
    var label: CGRect? = nil             // 自己的字放在哪
    var trunkLabel: CGRect? = nil        // 這條負責畫主幹的字：放在哪
}

/// 存成預設的文字方塊樣式（存在 UserDefaults；名稱是 textDefault 開頭，會跟著設定備份）
struct TextStyleDefault: Codable, Equatable {
    var fill: [Double]?
    var fillMode: Int?
    var shape: Int?
    var fontSize: Double? = nil          // 字級（A4 為準；v12.17.77）；nil＝照設定裡的字級
    var sizeAt: Double? = nil            // 字級是什麼時候存的
    var back: Int? = nil                 // 底（v12.17.78；TextBox.back）

    static let key = "textDefaultStyle"

    /// v12.16.2（使用者：預設想要淺藍色；像筆一樣，深色紙、淺色紙各一個預設）
    private static func key(dark: Bool) -> String { key + (dark ? ".dark" : ".light") }

    /// 沒存過的時候：淡紫藍的圓角外框（使用者指定的那個）
    static let builtIn = TextStyleDefault(fill: TextBoxStyle.linkedFill, fillMode: 2, shape: 1)

    /// 這種紙的預設（fill 是 nil＝沒有樣式）。舊版存的（不分紙）還在的話先用它
    static func load(dark: Bool) -> TextStyleDefault {
        for k in [key(dark: dark), key] {
            if let data = UserDefaults.standard.data(forKey: k),
               let style = try? JSONDecoder().decode(TextStyleDefault.self, from: data) {
                return style
            }
        }
        return builtIn
    }

    /// 右上角設定裡的快速選擇（v12.16.4，使用者：最常用沒框的和藍框的，要能直接按）
    enum Choice: String { case none, blue, custom }

    @MainActor
    static func choice(dark: Bool) -> Choice {
        if TextTemplates.defaultID != nil, TextTemplates.defaultTemplate != nil { return .custom }
        let s = load(dark: dark)
        if s.fill == nil, (s.back ?? 0) == 0 { return .none }
        if s.sameFrame(as: builtIn) { return .blue }
        return .custom
    }

    @MainActor
    static func setChoice(_ c: Choice, dark: Bool) {
        TextTemplates.defaultID = nil                        // 選沒有框／藍框：不再用模板（v12.17.56）
        switch c {
        case .none: saveFrame(TextStyleDefault(fill: nil, fillMode: nil, shape: nil), dark: dark)
        case .blue: saveFrame(builtIn, dark: dark)
        case .custom: break                                  // 自訂的要在卡片樣式面板按「存成預設」
        }
    }

    func sameFrame(as o: TextStyleDefault) -> Bool { fill == o.fill && fillMode == o.fillMode && shape == o.shape && (back ?? 0) == (o.back ?? 0) }

    /// 套到方塊上（框、底）；字的顏色跟填滿的顏色太接近就換成看得到的
    func dress(_ box: inout TextBox) {
        box.fill = fill
        box.fillMode = fill == nil ? nil : fillMode
        box.shape = fill == nil ? nil : shape
        box.back = (back ?? 0) > 0 ? back : nil
        box.rgba = TextBoxStyle.readable(text: box.rgba, fill: box.fill, mode: box.fillMode)
    }

    /// 只換框，之前存的字級留著
    static func saveFrame(_ style: TextStyleDefault, dark: Bool) {
        var s = style
        let old = load(dark: dark)
        s.fontSize = old.fontSize
        s.sizeAt = old.sizeAt
        save(s, dark: dark)
    }

    static func save(_ style: TextStyleDefault, dark: Bool) {
        if let data = try? JSONEncoder().encode(style) {
            UserDefaults.standard.set(data, forKey: key(dark: dark))
        }
    }
}

/// 可以滑的長方塊自己的預設（v12.17.78，使用者：底色不用固定加，讓他選，長方塊也可以另外選要不要當預設）。
/// 沒存過＝跟一般的新方塊一樣。follow：框照一般的預設，只多加底
struct TallStyle: Codable, Equatable {
    var follow = false
    var style: TextStyleDefault

    private static func key(_ dark: Bool) -> String { "textDefaultTallStyle" + (dark ? ".dark" : ".light") }

    static func load(dark: Bool) -> TallStyle? {
        guard let data = UserDefaults.standard.data(forKey: key(dark)) else { return nil }
        return try? JSONDecoder().decode(TallStyle.self, from: data)
    }

    static func save(_ s: TallStyle?, dark: Bool) {
        if let s = s, let data = try? JSONEncoder().encode(s) {
            UserDefaults.standard.set(data, forKey: key(dark))
        } else {
            UserDefaults.standard.removeObject(forKey: key(dark))
        }
    }

    /// 「一般的框，加一層底」
    static let withBack = TallStyle(follow: true, style: TextStyleDefault(fill: nil, fillMode: nil, shape: nil, back: 2))

    /// k：這頁的放大倍數；plain：自動的字色（換框之後要重算，不然黃底的黑字會留在深色紙上）
    func apply(to box: inout TextBox, k: CGFloat, plain: [Double]) {
        box.tallNew = nil
        if follow {
            box.back = style.back
            return
        }
        box.rgba = plain
        style.dress(&box)
        if let size = style.fontSize, size > 0 { box.fontSize = CGFloat(size) * k }
    }
}

/// Markdown 表格的線（v12.17.80，使用者：預設的好淺，要能選顏色、粗細）
struct TableLook: Codable, Hashable {
    var rgb: [Double]? = nil         // nil＝跟字一樣（淡一點點）
    var width: Int? = nil            // 0 細、1 中、2 粗；nil＝中
    var lines: Int? = nil            // 1 格子、2 只有橫線；nil＝寬鬆的排版只有橫線，其他是格子

    /// 線多粗（字級的幾倍）：字放大，線跟著粗
    static let widths: [Double] = [0.03, 0.06, 0.115]

    /// 有沒有表格可以選（Markdown 方塊才會排成表格）
    static func applies(to box: TextBox) -> Bool { box.isMarkdown && TextScan.has(box.text, "---") && HTMLListText.hasMarkdownTable(box.text) }

    /// 「所有表格都用這個」：字是淺色的（深色紙）、深色的各存一個
    private static func key(_ rgba: [Double]) -> String {
        let l = rgba.count > 2 ? 0.3 * rgba[0] + 0.59 * rgba[1] + 0.11 * rgba[2] : 1
        return "textTableLook" + (l > 0.5 ? ".dark" : ".light")
    }

    static func saved(for rgba: [Double]) -> TableLook {
        guard let data = UserDefaults.standard.data(forKey: key(rgba)) else { return TableLook() }
        return (try? JSONDecoder().decode(TableLook.self, from: data)) ?? TableLook()
    }

    static func save(_ look: TableLook?, for rgba: [Double]) {
        if let look = look, look != TableLook(), let data = try? JSONEncoder().encode(look) {
            UserDefaults.standard.set(data, forKey: key(rgba))
        } else {
            UserDefaults.standard.removeObject(forKey: key(rgba))
        }
    }

    /// 給排版網頁的：「粗細|顏色|g 或 r」；沒有表格＝空字串（那些方塊的快取不受影響）
    static func css(_ box: TextBox) -> String {
        guard applies(to: box) else { return "" }
        let look = box.table ?? saved(for: box.rgba)
        func n(_ c: [Double], _ i: Int) -> Int { Int(((c.count > i ? c[i] : 1) * 255).rounded()) }
        let c = look.rgb ?? box.rgba
        let grid = look.lines.map { $0 == 1 } ?? !box.isAiry
        return "\(widths[min(max(look.width ?? 1, 0), 2)])|rgba(\(n(c, 0)),\(n(c, 1)),\(n(c, 2)),\(look.rgb == nil ? "0.75" : "1"))|" + (grid ? "g" : "r")
    }
}

enum TextBoxStyle {
    /// 面板上的 13 個顏色（第一個是「無」）
    static let palette: [[Double]?] = [
        nil, [0.05, 0.05, 0.05], [1, 1, 1], [0.5, 0.5, 0.5],
        [0.96, 0.76, 0.76], [0.27, 0.33, 0.83], [0.94, 0.44, 0.29], [0.97, 0.78, 0.31],
        [0.90, 0.65, 0.42], [0.92, 0.83, 0.42], [0.68, 0.82, 0.53], [0.53, 0.58, 0.95],
        [0.451, 0.722, 1.0]                                  // #73B8FF 天藍（v12.17.0，使用者要求）
    ]
    /// 從點拉出來的新方塊，來源沒有樣式時用這個（淡紫藍的圓角外框，照 GUGA）
    static let linkedFill: [Double] = [0.53, 0.58, 0.95]

    /// 外框比文字多出去多少（頁面座標）
    static let padX: CGFloat = 8
    static let padY: CGFloat = 5

    static func color(_ rgb: [Double]) -> UIColor {
        UIColor(red: rgb.count > 0 ? rgb[0] : 0.5, green: rgb.count > 1 ? rgb[1] : 0.5,
                blue: rgb.count > 2 ? rgb[2] : 0.5, alpha: 1)
    }

    /// 外框的範圍：文字的範圍往外多一圈（圓頭的左右再多留一點，字才不會頂到圓弧）
    static func frame(content: CGRect, shape: Int, scale: CGFloat) -> CGRect {
        let extra = shape == 2 ? content.height * 0.28 : 0
        return content.insetBy(dx: -padX * scale - extra, dy: -padY * scale)
    }

    /// 文字的顏色跟填滿的顏色太接近（白底白字）時，換成看得到的黑或白；其他情況不動
    static func readable(text: [Double], fill: [Double]?, mode: Int?) -> [Double] {
        guard let fill = fill, (mode ?? 0) == 0 else { return text }
        func light(_ c: [Double]) -> Double {
            0.299 * (c.count > 0 ? c[0] : 0) + 0.587 * (c.count > 1 ? c[1] : 0) + 0.114 * (c.count > 2 ? c[2] : 0)
        }
        if abs(light(fill) - light(text)) >= 0.3 { return text }
        return light(fill) > 0.55 ? [0.08, 0.08, 0.08, 1] : [1, 1, 1, 1]
    }

    static func path(_ rect: CGRect, shape: Int, scale: CGFloat) -> UIBezierPath {
        switch shape {
        case 0: return UIBezierPath(rect: rect)
        case 2: return UIBezierPath(roundedRect: rect, cornerRadius: min(rect.width, rect.height) / 2)
        default: return UIBezierPath(roundedRect: rect, cornerRadius: 9 * scale)
        }
    }

    /// 「上面一條」的高度
    static func bandHeight(_ scale: CGFloat) -> CGFloat { 7 * scale }

    /// 直接畫出來（匯出 PDF、縮圖用）。rect：外框的範圍
    static func draw(_ box: TextBox, rect: CGRect, scale: CGFloat, plate: UIColor?) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let shape = path(rect, shape: box.shape ?? 1, scale: scale)
        if let plate = plate {                                 // 底（v12.17.78）
            plate.setFill()
            shape.fill()
        }
        guard let rgb = box.fill else { return }
        let tint = color(rgb)
        switch box.fillMode ?? 0 {
        case 0:
            tint.setFill()
            shape.fill()
        case 1:
            ctx.saveGState()
            shape.addClip()
            tint.setFill()
            ctx.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: bandHeight(scale)))
            ctx.restoreGState()
            tint.setStroke()
            shape.lineWidth = 2 * scale
            shape.stroke()
        default:
            tint.setStroke()
            shape.lineWidth = 2 * scale
            shape.stroke()
        }
    }
}

enum BoxLinkPath {
    /// 某一邊的中點
    static func anchor(_ rect: CGRect, side: Int) -> CGPoint {
        switch side {
        case 0: return CGPoint(x: rect.midX, y: rect.minY)
        case 1: return CGPoint(x: rect.maxX, y: rect.midY)
        case 2: return CGPoint(x: rect.midX, y: rect.maxY)
        default: return CGPoint(x: rect.minX, y: rect.midY)
        }
    }

    /// 那一邊朝外的方向
    static func normal(_ side: Int) -> CGPoint {
        switch side {
        case 0: return CGPoint(x: 0, y: -1)
        case 1: return CGPoint(x: 1, y: 0)
        case 2: return CGPoint(x: 0, y: 1)
        default: return CGPoint(x: -1, y: 0)
        }
    }

    /// 從 start（fromSide 那一邊的中點）拉到 p：線要接到新方塊的哪一邊。
    /// 往前拉（順著出來的方向）：接對面那一邊；往旁邊、往回拉：接上面或下面（左邊或右邊）
    static func arrivalSide(from start: CGPoint, fromSide: Int, to p: CGPoint) -> Int {
        let n = normal(fromSide)
        let dx = p.x - start.x
        let dy = p.y - start.y
        let ahead = dx * n.x + dy * n.y
        if fromSide == 1 || fromSide == 3 {
            if ahead > 30 { return (fromSide + 2) % 4 }
            return dy >= 0 ? 0 : 2
        }
        if ahead > 30 { return (fromSide + 2) % 4 }
        return dx >= 0 ? 3 : 1
    }

    /// rect 的四邊裡，中點離 p 最近的那一邊
    /// 拉線放手時接到哪一邊（v12.17.62，使用者：接不到方塊的上面）：手指離哪一條邊最近就接哪一邊。
    /// 以前照「離起點最近的邊中點」，又扁又寬的方塊幾乎都接到側邊，想接上面接不到
    static func dropSide(_ rect: CGRect, at p: CGPoint) -> Int {
        let d = [abs(p.y - rect.minY), abs(p.x - rect.maxX), abs(p.y - rect.maxY), abs(p.x - rect.minX)]
        return d.indices.min { d[$0] < d[$1] } ?? 0
    }

    static func nearestSide(_ rect: CGRect, to p: CGPoint) -> Int {
        var best = 0
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for side in 0 ..< 4 {
            let a = anchor(rect, side: side)
            let d = hypot(a.x - p.x, a.y - p.y)
            if d < bestDistance {
                bestDistance = d
                best = side
            }
        }
        return best
    }

    static func color(_ link: BoxLink, dark: Bool) -> UIColor {
        TextBoxStyle.color(link.rgb ?? standard(dark: dark))
    }

    /// 沒有另外選過顏色的線用的（v12.20.0，使用者：預設可以是藍色嗎；以前是灰的）。深色紙、淺色紙各一個，可以改
    static func standard(dark: Bool) -> [Double] {
        savedStandard(dark: dark) ?? (dark ? [0.45, 0.72, 1.0] : [0.20, 0.48, 0.90])
    }

    static func savedStandard(dark: Bool) -> [Double]? {
        (UserDefaults.standard.array(forKey: standardKey(dark: dark)) as? [Double]).flatMap { $0.count >= 3 ? $0 : nil }
    }

    static func standardKey(dark: Bool) -> String { dark ? "linkColor.dark" : "linkColor.light" }

    /// 兩個方塊互相面對的那兩邊（一鍵整理用）：左右隔得比較開就接左右邊，上下隔得比較開就接上下邊
    static func facingSides(_ a: CGRect, _ b: CGRect) -> (Int, Int) {
        let gapX = max(b.minX - a.maxX, a.minX - b.maxX)
        let gapY = max(b.minY - a.maxY, a.minY - b.maxY)
        let dx = b.midX - a.midX
        let dy = b.midY - a.midY
        let horizontal = (gapX > 0 || gapY > 0) ? gapX >= gapY : abs(dx) >= abs(dy)
        if horizontal { return dx >= 0 ? (1, 3) : (3, 1) }
        return dy >= 0 ? (2, 0) : (0, 2)
    }

    /// 箭頭：尖端在 tip，指向 d（單位向量）
    static func addArrowPublic(to path: CGMutablePath, tip: CGPoint, direction d: CGPoint, scale: CGFloat) {
        addArrow(to: path, tip: tip, direction: d, scale: scale)
    }

    private static func addArrow(to path: CGMutablePath, tip: CGPoint, direction d: CGPoint, scale: CGFloat) {
        let size = 9 * scale
        let back = CGPoint(x: -d.x * size, y: -d.y * size)
        let side = CGPoint(x: -d.y * size * 0.6, y: d.x * size * 0.6)
        path.move(to: CGPoint(x: tip.x + back.x + side.x, y: tip.y + back.y + side.y))
        path.addLine(to: tip)
        path.addLine(to: CGPoint(x: tip.x + back.x - side.x, y: tip.y + back.y - side.y))
    }

    /// 一條連線：從 a（fromSide 那一邊）到 b（toSide 那一邊）。
    /// route：0 直角轉彎（轉角是圓的）、1 直線、2 曲線；arrow：0 b 那一頭有箭頭、1 沒有、2 兩頭都有
    static func path(from a: CGPoint, fromSide: Int, to b: CGPoint, toSide: Int, scale: CGFloat,
                     route: Int = 0, arrow: Int = 0) -> CGPath {
        let na = normal(fromSide)
        let nb = normal(toSide)
        let whole = CGMutablePath()
        var endDirection = CGPoint(x: -nb.x, y: -nb.y)
        var startDirection = CGPoint(x: -na.x, y: -na.y)
        if route == 1 {
            whole.move(to: a)
            whole.addLine(to: b)
            let length = max(hypot(b.x - a.x, b.y - a.y), 0.001)
            endDirection = CGPoint(x: (b.x - a.x) / length, y: (b.y - a.y) / length)
            startDirection = CGPoint(x: -endDirection.x, y: -endDirection.y)
        } else if route == 2 {
            let reach = max(40 * scale, hypot(b.x - a.x, b.y - a.y) * 0.4)
            whole.move(to: a)
            whole.addCurve(to: b, control1: CGPoint(x: a.x + na.x * reach, y: a.y + na.y * reach),
                           control2: CGPoint(x: b.x + nb.x * reach, y: b.y + nb.y * reach))
        } else {
            whole.addPath(elbow(from: a, fromSide: fromSide, to: b, toSide: toSide, scale: scale))
        }
        if arrow != 1 { addArrow(to: whole, tip: b, direction: endDirection, scale: scale) }
        if arrow == 2 { addArrow(to: whole, tip: a, direction: startDirection, scale: scale) }
        return whole
    }

    /// 直角轉彎的線（不含箭頭）
    private static func elbow(from a: CGPoint, fromSide: Int, to b: CGPoint, toSide: Int, scale: CGFloat) -> CGPath {
        rounded(elbowPoints(from: a, fromSide: fromSide, to: b, toSide: toSide, scale: scale), scale: scale)
    }

    static func elbowPoints(from a: CGPoint, fromSide: Int, to b: CGPoint, toSide: Int, scale: CGFloat) -> [CGPoint] {
        let lead = 16 * scale
        let na = normal(fromSide)
        let nb = normal(toSide)
        let p1 = CGPoint(x: a.x + na.x * lead, y: a.y + na.y * lead)
        let q = CGPoint(x: b.x + nb.x * lead, y: b.y + nb.y * lead)
        var points: [CGPoint] = [a, p1]
        let aHorizontal = na.x != 0
        let bHorizontal = nb.x != 0
        if aHorizontal && bHorizontal && na.x == nb.x {
            // 兩頭都從同一側出來（v12.15.2：心智圖裡同一欄上下兩個）：往外繞成ㄈ字形，不要穿過中間
            let x = na.x < 0 ? min(p1.x, q.x) : max(p1.x, q.x)
            points.append(CGPoint(x: x, y: p1.y))
            points.append(CGPoint(x: x, y: q.y))
        } else if aHorizontal && bHorizontal {
            if (q.x - p1.x) * na.x >= 0 && na.x != nb.x {
                let midX = (p1.x + q.x) / 2
                points.append(CGPoint(x: midX, y: p1.y))
                points.append(CGPoint(x: midX, y: q.y))
            } else {
                let midY = (p1.y + q.y) / 2
                points.append(CGPoint(x: p1.x, y: midY))
                points.append(CGPoint(x: q.x, y: midY))
            }
        } else if !aHorizontal && !bHorizontal {
            if (q.y - p1.y) * na.y >= 0 && na.y != nb.y {
                let midY = (p1.y + q.y) / 2
                points.append(CGPoint(x: p1.x, y: midY))
                points.append(CGPoint(x: q.x, y: midY))
            } else {
                let midX = (p1.x + q.x) / 2
                points.append(CGPoint(x: midX, y: p1.y))
                points.append(CGPoint(x: midX, y: q.y))
            }
        } else if aHorizontal {
            points.append(CGPoint(x: q.x, y: p1.y))
        } else {
            points.append(CGPoint(x: p1.x, y: q.y))
        }
        points.append(q)
        points.append(b)
        return clean(points)
    }

    /// 拿掉重複的點、同一條線上中間的點
    static func clean(_ points: [CGPoint]) -> [CGPoint] {
        var clean: [CGPoint] = []
        for p in points {
            if let last = clean.last, hypot(last.x - p.x, last.y - p.y) < 0.5 { continue }
            if clean.count >= 2 {
                let p0 = clean[clean.count - 2]
                let p1 = clean[clean.count - 1]
                let cross = (p1.x - p0.x) * (p.y - p1.y) - (p1.y - p0.y) * (p.x - p1.x)
                let dot = (p1.x - p0.x) * (p.x - p1.x) + (p1.y - p0.y) * (p.y - p1.y)
                if abs(cross) < 0.5 && dot >= 0 { clean.removeLast() }
            }
            clean.append(p)
        }
        return clean
    }

    /// 折線，轉角是圓的
    static func rounded(_ clean: [CGPoint], scale: CGFloat) -> CGPath {
        let path = CGMutablePath()
        guard clean.count >= 2 else { return path }
        path.move(to: clean[0])
        let radius = 10 * scale
        for i in 1 ..< clean.count - 1 {
            let before = hypot(clean[i].x - clean[i - 1].x, clean[i].y - clean[i - 1].y)
            let after = hypot(clean[i + 1].x - clean[i].x, clean[i + 1].y - clean[i].y)
            path.addArc(tangent1End: clean[i], tangent2End: clean[i + 1], radius: min(radius, before / 2, after / 2))
        }
        path.addLine(to: clean[clean.count - 1])
        return path
    }
}

extension BoxLinkPath {
    static let labelFontSize: CGFloat = 13

    static func labelFont(scale: CGFloat, size: CGFloat = labelFontSize) -> UIFont { UIFont.systemFont(ofSize: max(size * scale, 1), weight: .medium) }

    /// 字（含左右上下一點空白）的大小
    static func labelSize(_ text: String, scale: CGFloat, size: CGFloat = labelFontSize) -> CGSize {
        let r = (text as NSString).boundingRect(with: CGSize(width: 100000, height: 100000), options: .usesLineFragmentOrigin,
                                                attributes: [.font: labelFont(scale: scale, size: size)], context: nil)
        return CGSize(width: ceil(r.width) + 10 * scale, height: ceil(r.height) + 4 * scale)
    }

    /// 把字放在一段線上：橫的段放在線上（線從字後面斷開），直的段橫著放在線旁邊
    private static func labelRect(on seg: (CGPoint, CGPoint), at t: CGFloat, size: CGSize, scale: CGFloat) -> CGRect {
        let p = CGPoint(x: seg.0.x + (seg.1.x - seg.0.x) * t, y: seg.0.y + (seg.1.y - seg.0.y) * t)
        let horizontal = abs(seg.1.x - seg.0.x) >= abs(seg.1.y - seg.0.y)
        if horizontal { return CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height) }
        return CGRect(x: p.x + 5 * scale, y: p.y - size.height / 2, width: size.width, height: size.height)
    }

    private static func length(_ seg: (CGPoint, CGPoint)) -> CGFloat { hypot(seg.1.x - seg.0.x, seg.1.y - seg.0.y) }

    /// 整條折線一半長度的地方
    private static func middle(of pts: [CGPoint]) -> ((CGPoint, CGPoint), CGFloat)? {
        guard pts.count >= 2 else { return nil }
        var segs: [(CGPoint, CGPoint)] = []
        for i in 1 ..< pts.count { segs.append((pts[i - 1], pts[i])) }
        var left = segs.reduce(CGFloat(0)) { $0 + length($1) } / 2
        for (i, seg) in segs.enumerated() {
            let l = length(seg)
            if left <= l || i == segs.count - 1 { return (seg, l > 0 ? min(left / l, 1) : 0.5) }
            left -= l
        }
        return nil
    }

    /// 把一頁的線一起排（v12.17.20）：同一個方塊、同一邊出來、直角轉彎、目標在前方的線成一束，
    /// 用同一個轉彎位置（各自中間點裡最靠近起點的那個，至少離起點 40 點；主幹有字再往外推到放得下字），
    /// 所以分岔點後面的垂直段只有一條。rects：每個方塊的框（畫面座標）
    static func layout(_ links: [BoxLink], rects: [UUID: CGRect], scale: CGFloat) -> [UUID: LaidLink] {
        var out: [UUID: LaidLink] = [:]
        let lead = 16 * scale
        var bundles: [String: [BoxLink]] = [:]
        var order: [String] = []
        for link in links where (link.route ?? 0) == 0 && rects[link.from] != nil && rects[link.to] != nil {
            let key = "\(link.from)-\(link.fromSide)"
            if bundles[key] == nil { order.append(key) }
            bundles[key, default: []].append(link)
        }
        var bundled = Set<UUID>()
        for key in order {
            guard let group = bundles[key], group.count >= 2, let ra = rects[group[0].from] else { continue }
            let na = normal(group[0].fromSide)
            let a = anchor(ra, side: group[0].fromSide)
            // 只有目標在前方的才成束
            var members: [(link: BoxLink, b: CGPoint, q: CGPoint, mid: CGFloat, reach: CGFloat)] = []
            for link in group {
                guard let rb = rects[link.to] else { continue }
                let b = anchor(rb, side: link.toSide)
                let nb = normal(link.toSide)
                let q = CGPoint(x: b.x + nb.x * lead, y: b.y + nb.y * lead)
                let reach = (q.x - a.x) * na.x + (q.y - a.y) * na.y
                guard reach > lead * 2 else { continue }
                members.append((link, b, q, (reach + lead) / 2, reach))
            }
            guard members.count >= 2 else { continue }
            var d = max(members.map { $0.mid }.min() ?? 0, 40 * scale)
            let trunkOwner = members.first { $0.link.trunkLabel?.isEmpty == false }?.link
            let trunkText = trunkOwner?.trunkLabel
            var trunkSize = CGSize.zero
            if let text = trunkText, let owner = trunkOwner {
                trunkSize = labelSize(text, scale: scale, size: owner.labelPoint)
                let need = (na.x != 0 ? trunkSize.width : trunkSize.height) + 16 * scale
                d = max(d, need + 8 * scale)
            }
            d = max(min(d, (members.map { $0.reach }.min() ?? d) - 4 * scale), lead)
            let bend = CGPoint(x: a.x + na.x * d, y: a.y + na.y * d)
            var trunkDrawn = false
            for m in members {
                let corner = na.x != 0 ? CGPoint(x: bend.x, y: m.q.y) : CGPoint(x: m.q.x, y: bend.y)
                let pts = clean([a, bend, corner, m.q, m.b])
                var laid = LaidLink(path: decorate(rounded(pts, scale: scale), a: a, b: m.b, fromSide: m.link.fromSide,
                                                   toSide: m.link.toSide, scale: scale, arrow: m.link.arrow ?? 0),
                                    points: pts, trunkEnd: bend)
                if let text = trunkText, !trunkDrawn, m.link.trunkLabel == text {
                    laid.trunkLabel = labelRect(on: (a, bend), at: 0.5, size: trunkSize, scale: scale)
                    trunkDrawn = true
                }
                if let text = m.link.label, !text.isEmpty {
                    // 分岔後自己那段：轉角之後最長的橫段（沒有就最長的一段）
                    var own: [(CGPoint, CGPoint)] = []
                    for i in 2 ..< max(pts.count, 2) where length((pts[i - 1], pts[i])) > 0.5 { own.append((pts[i - 1], pts[i])) }
                    let flat = own.filter { abs($0.1.y - $0.0.y) < 0.5 }
                    let pick = (na.x != 0 ? flat : own.filter { abs($0.1.x - $0.0.x) < 0.5 }).max { length($0) < length($1) }
                        ?? own.max { length($0) < length($1) }
                    if let seg = pick { laid.label = labelRect(on: seg, at: 0.5, size: labelSize(text, scale: scale, size: m.link.labelPoint), scale: scale) }
                }
                out[m.link.id] = laid
                bundled.insert(m.link.id)
            }
        }
        for link in links where !bundled.contains(link.id) {
            guard let ra = rects[link.from], let rb = rects[link.to] else { continue }
            let a = anchor(ra, side: link.fromSide)
            let b = anchor(rb, side: link.toSide)
            let route = link.route ?? 0
            let path = BoxLinkPath.path(from: a, fromSide: link.fromSide, to: b, toSide: link.toSide, scale: scale,
                                        route: route, arrow: link.arrow ?? 0)
            var pts: [CGPoint]
            if route == 1 {
                pts = [a, b]
            } else if route == 2 {
                let na = normal(link.fromSide), nb = normal(link.toSide)
                let reach = max(40 * scale, hypot(b.x - a.x, b.y - a.y) * 0.4)
                let c1 = CGPoint(x: a.x + na.x * reach, y: a.y + na.y * reach)
                let c2 = CGPoint(x: b.x + nb.x * reach, y: b.y + nb.y * reach)
                pts = (0 ... 16).map { i in
                    let t = CGFloat(i) / 16, u = 1 - t
                    let x = u * u * u * a.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * b.x
                    let y = u * u * u * a.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * b.y
                    return CGPoint(x: x, y: y)
                }
            } else {
                pts = elbowPoints(from: a, fromSide: link.fromSide, to: b, toSide: link.toSide, scale: scale)
            }
            var laid = LaidLink(path: path, points: pts)
            // 沒有成束：字放在整條線中間（自己的優先，沒有就用主幹的）
            let own = link.label?.isEmpty == false
            if let text = own ? link.label : link.trunkLabel, !text.isEmpty, let mid = middle(of: pts) {
                let r = labelRect(on: mid.0, at: mid.1, size: labelSize(text, scale: scale, size: link.labelPoint), scale: scale)
                if own { laid.label = r } else { laid.trunkLabel = r }
            }
            out[link.id] = laid
        }
        return out
    }

    /// 點在這條線的主幹上嗎（p：畫面座標）
    static func onTrunk(_ laid: LaidLink, _ p: CGPoint) -> Bool {
        guard let end = laid.trunkEnd, let a = laid.points.first else { return false }
        let horizontal = abs(end.x - a.x) >= abs(end.y - a.y)
        if horizontal { return (p.x - a.x) * (end.x - a.x) >= 0 && abs(p.x - a.x) <= abs(end.x - a.x) && abs(p.y - a.y) < 20 }
        return (p.y - a.y) * (end.y - a.y) >= 0 && abs(p.y - a.y) <= abs(end.y - a.y) && abs(p.x - a.x) < 20
    }

    /// 折線加上箭頭（成束的線用）
    private static func decorate(_ line: CGPath, a: CGPoint, b: CGPoint, fromSide: Int, toSide: Int, scale: CGFloat, arrow: Int) -> CGPath {
        let whole = CGMutablePath()
        whole.addPath(line)
        let na = normal(fromSide), nb = normal(toSide)
        if arrow != 1 { addArrowPublic(to: whole, tip: b, direction: CGPoint(x: -nb.x, y: -nb.y), scale: scale) }
        if arrow == 2 { addArrowPublic(to: whole, tip: a, direction: CGPoint(x: -na.x, y: -na.y), scale: scale) }
        return whole
    }

    /// 字的顏色：線有改過顏色就跟線一樣；預設顏色的線，字用紙上一般字的顏色（比較清楚）
    static func labelColor(_ link: BoxLink, dark: Bool) -> UIColor {
        if link.rgb != nil { return color(link, dark: dark) }
        return dark ? UIColor(white: 0.92, alpha: 1) : UIColor(white: 0.15, alpha: 1)
    }

    /// 畫線的字（匯出、縮圖）：底下墊紙的顏色，線就像從字後面斷開
    static func drawLabel(_ text: String, in r: CGRect, color: UIColor, paper: UIColor, scale: CGFloat, size: CGFloat = labelFontSize) {
        paper.setFill()
        UIBezierPath(roundedRect: r, cornerRadius: 4 * scale).fill()
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        (text as NSString).draw(in: r.insetBy(dx: 5 * scale, dy: 2 * scale),
                                withAttributes: [.font: labelFont(scale: scale, size: size), .foregroundColor: color, .paragraphStyle: style])
    }
}


/// 點一下連線跳出來的小工具列（v12.14.0）：顏色、粗細和虛實、箭頭、走法、刪除
final class LinkBar: UIView {
    private weak var host: NotebookView?
    private var items: [UIButton] = []
    static let size = CGSize(width: 306, height: 44)

    init(host: NotebookView) {
        self.host = host
        super.init(frame: CGRect(origin: CGPoint.zero, size: Self.size))
        backgroundColor = UIColor(white: 0.16, alpha: 0.96)
        layer.cornerRadius = 22

        // 顏色：跟筆、文字一樣的面板（v12.20.0，使用者：改成可以跟筆一樣的那種顏色；以前是九個顏色的選單）
        colorButton.setImage(UIImage(systemName: "circle.fill"), for: .normal)
        colorButton.accessibilityLabel = "線的顏色"
        colorButton.addAction(UIAction { [weak host, weak self] _ in
            if let self { host?.showLinkColors(from: self.colorButton) }
        }, for: .touchUpInside)
        items.append(colorButton)
        addSubview(colorButton)
        add("lineweight", UIMenu(title: "線的樣子", children: [
            UIAction(title: "實線", image: UIImage(systemName: "minus")) { [weak host] _ in host?.updateSelectedLink { $0.dash = nil } },
            UIAction(title: "虛線", image: UIImage(systemName: "ellipsis")) { [weak host] _ in host?.updateSelectedLink { $0.dash = true } },
            UIAction(title: "細") { [weak host] _ in host?.updateSelectedLink { $0.width = 1.2 } },
            UIAction(title: "中（預設）") { [weak host] _ in host?.updateSelectedLink { $0.width = nil } },
            UIAction(title: "粗") { [weak host] _ in host?.updateSelectedLink { $0.width = 4 } }
        ]))
        add("arrow.right", UIMenu(title: "箭頭", children: [
            UIAction(title: "尾端有箭頭", image: UIImage(systemName: "arrow.right")) { [weak host] _ in host?.updateSelectedLink { $0.arrow = nil } },
            UIAction(title: "兩端都有", image: UIImage(systemName: "arrow.left.and.right")) { [weak host] _ in host?.updateSelectedLink { $0.arrow = 2 } },
            UIAction(title: "沒有箭頭", image: UIImage(systemName: "minus")) { [weak host] _ in host?.updateSelectedLink { $0.arrow = 1 } },
            UIAction(title: "反過來（箭頭換到另一頭）", image: UIImage(systemName: "arrow.left.arrow.right")) { [weak host] _ in
                host?.updateSelectedLink { link in
                    let from = link.from
                    let side = link.fromSide
                    link.from = link.to
                    link.fromSide = link.toSide
                    link.to = from
                    link.toSide = side
                }
            }
        ]))
        add("point.topleft.down.curvedto.point.bottomright.up", UIMenu(title: "線怎麼走", children: [
            UIAction(title: "直角轉彎") { [weak host] _ in host?.updateSelectedLink { $0.route = nil } },
            UIAction(title: "直線") { [weak host] _ in host?.updateSelectedLink { $0.route = 1 } },
            UIAction(title: "曲線") { [weak host] _ in host?.updateSelectedLink { $0.route = 2 } }
        ]))
        // 線上的字（v12.17.20）：點在主幹上＝主幹的字，點在分岔後自己那段＝這條線自己的字
        // v12.17.24（使用者：線上的字做成常用的，有幾個預設款、可以選字的大小）：按了是選單
        textButton.setImage(UIImage(systemName: "textformat"), for: .normal)
        textButton.tintColor = .white
        textButton.showsMenuAsPrimaryAction = true
        items.append(textButton)
        addSubview(textButton)
        let trash = UIButton(type: .system)
        trash.setImage(UIImage(systemName: "trash"), for: .normal)
        trash.tintColor = .systemRed
        trash.addAction(UIAction { [weak host] _ in host?.deleteSelectedLink() }, for: .touchUpInside)
        items.append(trash)
        addSubview(trash)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func add(_ symbol: String, _ menu: UIMenu) {
        let b = UIButton(type: .system)
        b.setImage(UIImage(systemName: symbol), for: .normal)
        b.tintColor = .white
        b.menu = menu
        b.showsMenuAsPrimaryAction = true
        items.append(b)
        addSubview(b)
    }

    let colorButton = UIButton(type: .system)
    private let textButton = UIButton(type: .system)
    static let presets = ["範例", "例如", "因為", "所以", "推導", "證明", "定義", "比較", "注意", "應用", "⇒", "⇔"]
    /// 常用字的固定顏色（v12.17.33，使用者：「範例」這種要有固定顏色、預設直線）
    static let presetColors: [String: [Double]] = [
        "範例": [0.33, 0.62, 1.0], "例如": [0.20, 0.72, 0.70], "因為": [0.95, 0.60, 0.20], "所以": [0.95, 0.60, 0.20],
        "推導": [0.65, 0.45, 0.95], "證明": [0.35, 0.78, 0.40], "定義": [0.95, 0.80, 0.25], "比較": [0.95, 0.45, 0.70],
        "注意": [0.95, 0.30, 0.30], "應用": [0.30, 0.75, 0.95]
    ]
    static let sizes: [(String, Double?)] = [("小", 10), ("中（預設）", nil), ("大", 17), ("特大", 22)]

    /// 第一顆的顏色跟著線；字的選單（常用、最近用過、自己輸入、大小、拿掉）
    func refresh(_ link: BoxLink, dark: Bool) {
        colorButton.tintColor = BoxLinkPath.color(link, dark: dark)
        textButton.tintColor = (link.label ?? link.trunkLabel)?.isEmpty == false ? .systemYellow : .white
        let recent = LinkLabelRecent.list.filter { !Self.presets.contains($0) }
        func put(_ t: String) -> UIAction {
            UIAction(title: t, image: Self.presetColors[t].map { c in
                UIImage(systemName: "circle.fill")?.withTintColor(UIColor(red: c[0], green: c[1], blue: c[2], alpha: 1), renderingMode: .alwaysOriginal)
            } ?? nil) { [weak host] _ in host?.setSelectedLinkLabel(t, preset: true) }
        }
        var children: [UIMenuElement] = [
            UIAction(title: "自己輸入…", image: UIImage(systemName: "keyboard")) { [weak host] _ in host?.editSelectedLinkLabel() }
        ]
        if !recent.isEmpty { children.append(UIMenu(title: "最近用過", options: .displayInline, children: recent.map(put))) }
        children.append(UIMenu(title: "常用", options: .displayInline, children: Self.presets.map(put)))
        children.append(UIMenu(title: "字的大小", image: UIImage(systemName: "textformat.size"), children: Self.sizes.map { item in
            UIAction(title: item.0, state: link.labelFontSize == item.1 ? .on : .off) { [weak host] _ in
                host?.setSelectedLinkLabelSize(item.1)
            }
        }))
        if (link.label ?? link.trunkLabel)?.isEmpty == false {
            children.append(UIAction(title: "拿掉字", image: UIImage(systemName: "xmark"), attributes: .destructive) { [weak host] _ in
                host?.setSelectedLinkLabel(nil)
            })
        }
        textButton.menu = UIMenu(title: "線上的字（點在主幹上＝主幹的字）", children: children)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width / CGFloat(max(items.count, 1))
        for (i, item) in items.enumerated() {
            item.frame = CGRect(x: CGFloat(i) * w, y: 0, width: w, height: bounds.height)
        }
    }
}

/// 「卡片樣式」面板（照 GUGA）：顏色的用法、顏色、形狀；下面三顆：套用預設、存成預設、清除
struct TextStylePanel: View {
    @State private var fill: [Double]?
    @State private var mode: Int
    @State private var shape: Int
    @State private var back: Int                 // 底（v12.17.78）：0 沒有、1 跟紙一樣、2 深一點
    @State private var tallSaved: Bool           // 長方塊有自己的預設
    private let tall: Bool                       // 選取的是可以滑的長方塊：多一段「長方塊專用的預設」
    private let editingTall: Bool                // 改的是長方塊的預設（設定裡的「其他…」）
    private let change: ([Double]?, Int, Int, Int) -> Void
    private let tidy: (() -> Void)?              // 有值：這個方塊有連線，下面多一顆「一鍵整理」
    private let align: (() -> Void)?             // 排整齊（不改樣子；v12.17.20）
    private let dark: Bool                       // 這一頁是深色的紙（預設分深色、淺色紙各一個；v12.16.2）
    private let editingDefault: Bool             // 改的是「新文字方塊的預設」（v12.16.5，右上角設定的「其他…」）
    private let close: (() -> Void)?
    private let applyTemplate: ((TextTemplate) -> Void)?     // 模板（v12.17.56）：套到選取的方塊
    private let currentTemplate: () -> TextTemplate?         // 選取的方塊現在的樣子（新增模板時先照它）
    private let scrollToTemplates: Bool                      // 打開就捲到模板（自動測試截圖用）
    private let applySize: ((Double) -> Void)?               // 「套用預設」連字級一起（v12.17.77）
    @State private var note = ""
    @State private var table: TableLook                      // 表格的線（v12.17.80）
    private let hasTable: Bool
    private let changeTable: ((TableLook, Bool) -> Void)?    // true＝所有表格都用這個

    init(fill: [Double]?, mode: Int, shape: Int, back: Int = 0, dark: Bool, tall: Bool = false, editingTall: Bool = false, tidy: (() -> Void)? = nil, align: (() -> Void)? = nil,
         editingDefault: Bool = false, close: (() -> Void)? = nil,
         applyTemplate: ((TextTemplate) -> Void)? = nil, currentTemplate: @escaping () -> TextTemplate? = { nil },
         scrollToTemplates: Bool = false, applySize: ((Double) -> Void)? = nil,
         table: TableLook? = nil, changeTable: ((TableLook, Bool) -> Void)? = nil,
         change: @escaping ([Double]?, Int, Int, Int) -> Void) {
        _back = State(initialValue: back)
        _table = State(initialValue: table ?? TableLook())
        hasTable = table != nil
        self.changeTable = changeTable
        _tallSaved = State(initialValue: TallStyle.load(dark: dark) != nil)
        self.tall = tall
        self.editingTall = editingTall
        self.applyTemplate = applyTemplate
        self.currentTemplate = currentTemplate
        self.scrollToTemplates = scrollToTemplates
        self.applySize = applySize
        self.dark = dark
        self.editingDefault = editingDefault
        self.close = close
        _fill = State(initialValue: fill)
        _mode = State(initialValue: mode)
        _shape = State(initialValue: shape)
        self.tidy = tidy
        self.align = align
        self.change = change
    }

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)

    var body: some View {
        // v12.16.2（使用者截圖：上面的標題、下面的按鈕被切掉）：放不下就可以上下滑
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                content
            }
            .scrollBounceBehavior(.basedOnSize)
            .onAppear {
                if scrollToTemplates {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { proxy.scrollTo("templates", anchor: .bottom) }
                }
            }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(editingDefault ? (editingTall ? "可以滑的長方塊的樣式（" : "新文字方塊的樣式（") + (dark ? "深色紙" : "淺色紙") + "）" : "卡片樣式")
                .font(.headline)
                .frame(maxWidth: .infinity)
            Divider()
            if hasTable {
                tableRows
                Divider()
            }
            Text(hasTable ? "外框的顏色" : "顏色")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                choice("rectangle.fill", selected: mode == 0) { mode = 0; ensureColor(); push() }
                choice("rectangle.tophalf.inset.filled", selected: mode == 1) { mode = 1; ensureColor(); push() }
                choice("rectangle", selected: mode == 2) { mode = 2; ensureColor(); push() }
            }
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(TextBoxStyle.palette.indices, id: \.self) { i in
                    swatch(TextBoxStyle.palette[i])
                }
            }
            Divider()
            Text("形狀")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                choice("square.fill", selected: shape == 0) { shape = 0; ensureColor(); push() }
                choice("app.fill", selected: shape == 1) { shape = 1; ensureColor(); push() }
                choice("capsule.fill", selected: shape == 2) { shape = 2; ensureColor(); push() }
            }
            Divider()
            HStack {
                Text("底")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(covered ? "整個填滿本來就會遮住格線" : "遮住後面的格線")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                backPill("沒有", 0)
                backPill("跟紙一樣", 1)
                backPill("深一點", 2)
            }
            .opacity(covered ? 0.4 : 1)
            .disabled(covered)
            Divider()
            if editingDefault {
                Text(editingTall ? "之後貼上很長、可以在裡面滑的方塊用這個樣式，選完按完成。" : "這裡選的就是之後新文字方塊的樣式，選完按完成。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    action("沒有框") {
                        fill = nil
                        push()
                    }
                    action("完成") { close?() }
                }
            } else {
            HStack(spacing: 8) {
                action("套用預設") {
                    let saved = TextStyleDefault.load(dark: dark)
                    fill = saved.fill
                    mode = saved.fillMode ?? 0
                    shape = saved.shape ?? 1
                    back = saved.back ?? 0
                    note = "已套用"
                    push()
                    if let size = saved.fontSize { applySize?(size) }
                }
                action("存成預設") {
                    TextTemplates.defaultID = nil
                    let size = currentTemplate()?.fontSize               // 文字大小一起存（v12.17.77，使用者）
                    TextStyleDefault.save(TextStyleDefault(fill: fill, fillMode: mode, shape: shape, fontSize: size,
                                                           sizeAt: size == nil ? nil : Date().timeIntervalSince1970, back: back), dark: dark)
                    note = "之後\(paperName)上新的文字方塊：" + savedText(size)
                }
                action("清除") {
                    fill = nil
                    back = 0
                    note = ""
                    push()
                }
            }
            if tall { tallRows }
            if let align = align {
                action("排整齊（不改樣子）：跟它連在一起的全部", run: align)
            }
            if let tidy = tidy {
                action("心智圖整理（照層級換樣子）", run: tidy)
            }
            }
            if !note.isEmpty {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if !editingTall {
            Divider()
            TextTemplateSection(dark: dark, editingDefault: editingDefault, apply: { t in
                if editingDefault {
                    note = "新文字方塊用模板「\(t.name)」（字級、顏色、框都照模板）"
                } else {
                    fill = t.fill
                    mode = t.fillMode ?? 2
                    shape = t.shape ?? 1
                    back = t.back ?? 0
                    note = "已套用「\(t.name)」"
                    applyTemplate?(t)
                }
            }, current: currentTemplate)
            }
        }
        .padding(16)
        .frame(width: 300)
    }

    private func push() {
        change(fill, mode, shape, back)
    }

    /// 整個填滿：有沒有底都一樣
    private var covered: Bool { fill != nil && mode == 0 }
    private var paperName: String { dark ? "深色紙" : "淺色紙（課本、白紙）" }

    private func savedText(_ size: Double?) -> String {
        (fill == nil ? "沒有框" : "這個樣式") + (back > 0 && !covered ? "、有底" : "") + (size.map { "、字級 \($0.formatted())" } ?? "")
    }

    /// 表格的線（v12.17.80）：方塊裡有表格才出現，放最上面
    private var tableRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("表格的線")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(0 ..< 3, id: \.self) { i in
                    tablePill(selected: (table.width ?? 1) == i, name: ["細", "中", "粗"][i]) {
                        Capsule().fill(Color.primary).frame(width: 34, height: [1, 2.5, 5][i])
                    } tap: { table.width = i }
                }
            }
            HStack(spacing: 8) {
                tablePill(selected: table.lines == 1, name: "格子") { Label("格子", systemImage: "tablecells") } tap: { table.lines = 1 }
                tablePill(selected: table.lines == 2, name: "只有橫線") { Label("只有橫線", systemImage: "line.3.horizontal") } tap: { table.lines = 2 }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 8) {
                tableDot(nil)
                ForEach(TextBoxStyle.palette.indices.filter { TextBoxStyle.palette[$0] != nil }, id: \.self) { i in
                    tableDot(TextBoxStyle.palette[i])
                }
            }
            action("所有表格都用這個") {
                changeTable?(table, true)
                note = "\(paperName)上的表格都換成這樣，之後的也是（另外選過的不變）"
            }
        }
    }

    private func tablePill<V: View>(selected: Bool, name: String, @ViewBuilder label: () -> V, tap: @escaping () -> Void) -> some View {
        Button {
            tap()
            changeTable?(table, false)
        } label: {
            label()
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.gray.opacity(0.18)))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(selected ? 0.9 : 0), lineWidth: 2))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }

    /// nil＝跟字一樣
    private func tableDot(_ rgb: [Double]?) -> some View {
        Button {
            table.rgb = rgb
            changeTable?(table, false)
        } label: {
            ZStack {
                if let rgb = rgb {
                    Circle().fill(Color(uiColor: TextBoxStyle.color(rgb)))
                        .overlay(Circle().stroke(Color.gray.opacity(0.35), lineWidth: 1))
                } else {
                    Circle().stroke(Color.gray.opacity(0.5), lineWidth: 1)
                    Text("字").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.primary)
                }
            }
            .frame(width: 26, height: 26)
            .padding(3)
            .overlay(Circle().stroke(Color.primary.opacity(table.rgb == rgb ? 0.9 : 0), lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(rgb == nil ? "跟字一樣" : "線的顏色")
    }

    /// 可以滑的長方塊自己的預設（v12.17.78）：跟上面那三顆分開，不會動到一般的方塊
    private var tallRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tallSaved ? "可以滑的長方塊：有自己的預設" : "可以滑的長方塊：跟一般的預設一樣")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                action("存成長方塊的預設") {
                    let size = currentTemplate()?.fontSize
                    TallStyle.save(TallStyle(style: TextStyleDefault(fill: fill, fillMode: mode, shape: shape, fontSize: size, back: back)), dark: dark)
                    tallSaved = true
                    note = "之後\(paperName)上貼的長方塊：" + savedText(size)
                }
                if tallSaved {
                    action("取消") {
                        TallStyle.save(nil, dark: dark)
                        tallSaved = false
                        note = "長方塊改回跟一般的預設一樣"
                    }
                    .frame(width: 70)
                }
            }
        }
    }

    private func backPill(_ title: String, _ level: Int) -> some View {
        let color = PaperRenderer.plate(level, paper: PaperStyle(pattern: 0, color: dark ? 0 : 1))
        return Button {
            back = level
            push()
        } label: {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(level == 0 ? Color.primary : (dark ? Color.white : Color.black))
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(RoundedRectangle(cornerRadius: 9).fill(color.map { Color(uiColor: $0) } ?? Color.gray.opacity(0.18)))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.gray.opacity(0.35), lineWidth: 1))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(back == level ? 0.9 : 0), lineWidth: 2))
        }
        .buttonStyle(.plain)
    }

    /// 還沒選顏色就先按了用法、形狀：先給一個顏色，才看得出變化
    private func ensureColor() {
        if fill == nil { fill = TextBoxStyle.linkedFill }
    }

    private func choice(_ symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 22))
                .foregroundStyle(Color.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.gray.opacity(0.16)))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(selected ? 0.9 : 0), lineWidth: 2))
        }
        .buttonStyle(.plain)
    }

    private func swatch(_ rgb: [Double]?) -> some View {
        let selected = rgb == fill
        return Button {
            fill = rgb
            push()
        } label: {
            ZStack {
                if let rgb = rgb {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Color(uiColor: TextBoxStyle.color(rgb)))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.gray.opacity(0.35), lineWidth: 1))
                } else {
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(Color.gray.opacity(0.5), lineWidth: 1)
                    Image(systemName: "line.diagonal")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Color.red.opacity(0.8))
                }
            }
            .frame(height: 40)
            .padding(4)
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(selected ? 0.9 : 0), lineWidth: 2))
        }
        .buttonStyle(.plain)
    }

    private func action(_ title: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.gray.opacity(0.18)))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 心智圖的折疊（v12.16.0，使用者：SCAMPER 長出 7 個分支，要能一鍵收起來；很多層的時候也要方便）
// 方塊的 branchFolded = true：順著線（from → to）往下的全部方塊、圖片、線都藏起來；方塊旁邊一個橘色圓圈寫藏了幾個。
// 只是不顯示（匯出、縮圖也照目前的樣子），資料都還在。
enum MindFold {
    /// 每個方塊往下接到哪些（線的 from → to）
    static func children(_ links: [BoxLink]) -> [UUID: [UUID]] {
        var out: [UUID: [UUID]] = [:]
        for link in links where link.from != link.to { out[link.from, default: []].append(link.to) }
        return out
    }

    /// 某個方塊往下的全部（不含自己；有繞回來的線也不會卡住）
    static func descendants(of root: UUID, children: [UUID: [UUID]]) -> Set<UUID> {
        var seen: Set<UUID> = [root]
        var queue = children[root] ?? []
        var out = Set<UUID>()
        while let id = queue.popLast() {
            guard seen.insert(id).inserted else { continue }
            out.insert(id)
            queue.append(contentsOf: children[id] ?? [])
        }
        return out
    }

    /// 被收起來、不顯示的方塊和圖片
    static func hidden(texts: [TextBox], links: [BoxLink]) -> Set<UUID> {
        let folded = texts.filter { $0.branchFolded == true }
        guard !folded.isEmpty, !links.isEmpty else { return [] }
        let kids = children(links)
        var out = Set<UUID>()
        for t in folded { out.formUnion(descendants(of: t.id, children: kids)) }
        return out
    }

    /// 匯出、縮圖用：拿掉收起來的方塊、圖片和接著它們的線
    static func visible(_ page: NotePage) -> NotePage {
        let hide = hidden(texts: page.texts ?? [], links: page.links ?? [])
        guard !hide.isEmpty else { return page }
        var p = page
        p.texts = page.texts?.filter { !hide.contains($0.id) }
        p.images = page.images?.filter { !hide.contains($0.id) }
        p.links = page.links?.filter { !hide.contains($0.from) && !hide.contains($0.to) }
        return p
    }

    /// 從 root 往下，只展開到第 level 層（root 是第 0 層）：比 level 淺的全部打開，剛好第 level 層、底下還有的收起來。
    /// level = nil：全部展開
    static func expand(_ texts: [TextBox], links: [BoxLink], from root: UUID, level: Int?) -> [TextBox] {
        let kids = children(links)
        var depth: [UUID: Int] = [root: 0]
        var queue = [root]
        var head = 0
        while head < queue.count {                         // 一層一層往外（同一個方塊只算最淺的那層）
            let id = queue[head]
            head += 1
            for c in kids[id] ?? [] where depth[c] == nil {
                depth[c] = depth[id]! + 1
                queue.append(c)
            }
        }
        var out = texts
        for i in out.indices {
            guard let d = depth[out[i].id] else { continue }
            let hasKids = !(kids[out[i].id] ?? []).isEmpty
            if let level = level, d == level, hasKids {
                out[i].branchFolded = true
            } else {
                out[i].branchFolded = nil
            }
        }
        return out
    }
}

/// 新文字方塊的框：沒有框／藍框直接選，其他樣式按「其他…」打開卡片樣式面板來選（v12.16.4；v12.16.5 加「其他…」、改排版）
extension TextStyleDefault {
    /// 打開卡片樣式面板，改這種紙的新文字方塊預設樣式
    @MainActor
    static func presentEditor(dark: Bool, tall: Bool = false, done: @escaping () -> Void) {
        var s = load(dark: dark)
        if tall, let own = TallStyle.load(dark: dark) {
            if own.follow { s.back = own.style.back } else { s = own.style }
        }
        weak var holder: UIViewController?                       // v12.17.69：以前互相抓著，每打開一次就留一份在記憶體
        let panel = TextStylePanel(fill: s.fill, mode: s.fillMode ?? 2, shape: s.shape ?? 1, back: s.back ?? 0, dark: dark, editingTall: tall,
                                   editingDefault: true, close: { holder?.dismiss(animated: true) }) { fill, mode, shape, back in
            var picked = TextStyleDefault(fill: fill, fillMode: mode, shape: shape, back: back)
            if tall {
                if let own = TallStyle.load(dark: dark), !own.follow { picked.fontSize = own.style.fontSize }
                TallStyle.save(TallStyle(style: picked), dark: dark)
                return
            }
            TextTemplates.defaultID = nil
            saveFrame(picked, dark: dark)
        }
        // 按完成、往下滑關掉都要更新外面那一列（以前往下滑關掉，外面還顯示舊的）
        let vc = UIHostingController(rootView: panel.onDisappear(perform: done))
        vc.modalPresentationStyle = .formSheet
        vc.preferredContentSize = CGSize(width: 340, height: 680)
        holder = vc
        Presenter.present(vc)
    }
}

/// 白板設定面板裡的一列：上面一行字，下面三顆（沒有框、藍框、其他…）
struct TextFrameDefaultRow: View {
    let dark: Bool
    @State private var tick = 0

    var body: some View {
        let _ = tick
        let choice = TextStyleDefault.choice(dark: dark)
        let tall = TallStyle.load(dark: dark)
        VStack(alignment: .leading, spacing: 10) {
            Label("新文字方塊的框（" + (dark ? "深色紙" : "淺色紙") + "）", systemImage: "rectangle.dashed")
            HStack(spacing: 8) {
                pill("沒有框", selected: choice == .none) {
                    TextStyleDefault.setChoice(.none, dark: dark)
                    tick += 1
                }
                pill("藍框", selected: choice == .blue) {
                    TextStyleDefault.setChoice(.blue, dark: dark)
                    tick += 1
                }
                pill(choice == .custom ? (TextTemplates.defaultTemplate.map { "模板：" + $0.name } ?? "其他（已選）") : "其他…", selected: choice == .custom) {
                    TextStyleDefault.presentEditor(dark: dark) { tick += 1 }
                }
            }
            // 可以滑的長方塊（v12.17.78）
            Label("貼上很長、可以滑的方塊", systemImage: "arrow.up.and.down.text.horizontal")
                .padding(.top, 6)
            HStack(spacing: 8) {
                pill("跟上面一樣", selected: tall == nil) {
                    TallStyle.save(nil, dark: dark)
                    tick += 1
                }
                pill("加一層底", selected: tall?.follow == true) {
                    TallStyle.save(.withBack, dark: dark)
                    tick += 1
                }
                pill(tall?.follow == false ? "其他（已選）" : "其他…", selected: tall?.follow == false) {
                    TextStyleDefault.presentEditor(dark: dark, tall: true) { tick += 1 }
                }
            }
        }
        .padding(.vertical, 8)
    }

    private func pill(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 9).fill(selected ? Color.accentColor : Color.gray.opacity(0.18)))
        }
        .buttonStyle(.plain)
    }
}

/// 筆記本「⋯」選單裡：框的選擇＋「其他樣式…」
struct TextFrameDefaultMenuItems: View {
    let dark: Bool
    @State private var tick = 0

    var body: some View {
        let current: Binding<String> = Binding(get: {
            _ = tick
            return TextStyleDefault.choice(dark: dark).rawValue
        }, set: { value in
            if let c = TextStyleDefault.Choice(rawValue: value) { TextStyleDefault.setChoice(c, dark: dark) }
            tick += 1
        })
        Picker(selection: current) {
            Text("沒有框").tag(TextStyleDefault.Choice.none.rawValue)
            Text("藍框").tag(TextStyleDefault.Choice.blue.rawValue)
            if TextStyleDefault.choice(dark: dark) == .custom {
                Text(TextTemplates.defaultTemplate.map { "模板：" + $0.name } ?? "其他（卡片樣式選的）").tag(TextStyleDefault.Choice.custom.rawValue)
            }
        } label: {
            Label("框（" + (dark ? "深色紙" : "淺色紙") + "）", systemImage: "rectangle.dashed")
        }
        .pickerStyle(.menu)
        Button {
            TextStyleDefault.presentEditor(dark: dark) { tick += 1 }
        } label: {
            Label("其他框的樣式…", systemImage: "paintpalette")
        }
        // 可以滑的長方塊（v12.17.78）
        let tall: Binding<Int> = Binding(get: {
            _ = tick
            guard let t = TallStyle.load(dark: dark) else { return 0 }
            return t.follow ? 1 : 2
        }, set: { v in
            if v == 0 { TallStyle.save(nil, dark: dark) }
            if v == 1 { TallStyle.save(.withBack, dark: dark) }
            tick += 1
        })
        Picker(selection: tall) {
            Text("跟一般的一樣").tag(0)
            Text("加一層底").tag(1)
            if tall.wrappedValue == 2 { Text("其他（自己選的）").tag(2) }
        } label: {
            Label("可以滑的長方塊", systemImage: "arrow.up.and.down.text.horizontal")
        }
        .pickerStyle(.menu)
        Button {
            TextStyleDefault.presentEditor(dark: dark, tall: true) { tick += 1 }
        } label: {
            Label("長方塊的其他樣式…", systemImage: "paintpalette")
        }
    }
}

/// 線上的字最近自己輸入過的（最多 6 個，存在 UserDefaults）
@MainActor
enum LinkLabelRecent {
    static let key = "linkLabelRecent"
    static var list: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    static func add(_ t: String) {
        var l = list.filter { $0 != t }
        l.insert(t, at: 0)
        UserDefaults.standard.set(Array(l.prefix(6)), forKey: key)
    }
}
