import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Vision

// PetSheet.swift（v12.17.71，使用者：做個寵物；「不要內建的，petdex.dev 這種」）
// 寵物的圖和從哪裡來。照 petdex／Codex 寵物的格式：一張圖 8 欄 × 9 列（新版 11 列），每格 192×208，一列一種動作。
// ・petdex 給其他 App 用的公開清單是 https://petdex.dev/api/manifest（它的 README 寫明可以拿來做別的 App），圖在 assets.petdex.dev。
// ・圖是網友畫的，只下載到這台 iPad 的 _App資料/寵物/，不放進 App、也不放進 GitHub。
// ・自己的圖：格式一樣的直接用；只有一張圖的，去背後用程式做出每一種動作。
// 這個檔案不用 UIKit，可以在 Mac 上單獨編譯測試。

/// 一種動作＝圖上的第幾列
enum PetAction: Int, CaseIterable, Sendable {
    case idle = 0, runRight, runLeft, wave, jump, failed, waiting, running, review

    /// 每一格停幾秒（照 petdex 桌面版）
    var times: [Double] {
        func even(_ count: Int, _ each: Double, _ last: Double) -> [Double] {
            Array(repeating: each, count: count - 1) + [last]
        }
        switch self {
        case .idle: return [0.28, 0.11, 0.11, 0.14, 0.14, 0.32]
        case .runRight, .runLeft: return even(8, 0.12, 0.22)
        case .wave: return even(4, 0.14, 0.28)
        case .jump: return even(5, 0.14, 0.28)
        case .failed: return even(8, 0.14, 0.24)
        case .waiting: return even(6, 0.15, 0.26)
        case .running: return even(6, 0.12, 0.22)
        case .review: return even(6, 0.15, 0.28)
        }
    }

    /// 一直重複的時候，每一輪中間停一下再動：在旁邊動個不停會分心
    var pause: Double {
        switch self {
        case .idle: return 2.4
        case .waiting: return 1.8
        case .running: return 0.9
        case .review: return 1.8
        case .failed: return 1.2
        case .runRight, .runLeft, .wave, .jump: return 0
        }
    }
}

/// 讀進來的一張動作圖
struct PetSheet: @unchecked Sendable {
    static let columns = 8
    static let cell = CGSize(width: 192, height: 208)
    /// 官方的規定是 20 MB 以內
    static let maxBytes = 20_000_000

    let id: String
    let image: CGImage
    let rows: Int
    /// 一格裡真的有畫東西的範圍（0～1）：點到這裡才算點到、對話框的位置也照這個
    let body: CGRect
    /// 每種動作的每一格實際用圖上的哪一格（列 × 8 + 欄）。網友的圖有時候少一格、放錯一格（reze 打招呼的第二格是一條示意圖），用旁邊的補
    let cells: [[Int]]
    /// 每種動作的每一格，頭頂在哪裡（一格裡的幾分之幾）：戴帽子用（v12.17.74）
    var tops: [[CGPoint]] = []
    /// 頭有多寬（一格的幾分之幾）
    var head: CGFloat = 0.4

    /// 這個大小是幾列的圖；不是這種格式回 nil
    static func rows(width: Int, height: Int) -> Int? {
        guard width > 0, height > 0, width % columns == 0 else { return nil }
        for rows in [9, 11] where height % rows == 0 {
            // 寬 : 高要剛好是 8×192 : 列數×208（等比例放大、縮小的也收）
            if width * rows * Int(cell.height) == height * columns * Int(cell.width) { return rows }
        }
        return nil
    }

    static func read(_ url: URL, id: String) -> PetSheet? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return read(source, id: id)
    }

    static func read(_ source: CGImageSource, id: String) -> PetSheet? {
        guard let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
              w <= 6144, h <= 9152, let rows = rows(width: w, height: h),
              let raw = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        // 畫成標準大小、顯示卡直接能用的格式（播的時候不用再轉）
        let width = columns * Int(cell.width), height = rows * Int(cell.height)
        guard let ctx = bitmap(width, height) else { return nil }
        ctx.interpolationQuality = w == width ? .none : .high
        ctx.draw(raw, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = ctx.makeImage() else { return nil }
        let cells = usable(ctx)
        let (tops, head) = crowns(ctx, cells)
        return PetSheet(id: id, image: image, rows: rows, body: visible(ctx), cells: cells, tops: tops, head: head)
    }

    /// 比同一列其他格少很多（或整格空白）的不要用，拿前面最近的一格來補；整列都空的用平常站著的那一列
    private static func usable(_ ctx: CGContext) -> [[Int]] {
        let plain = PetAction.allCases.map { a in a.times.indices.map { a.rawValue * columns + $0 } }
        guard let data = ctx.data else { return plain }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        let line = ctx.bytesPerRow, w = Int(cell.width), h = Int(cell.height)
        func ink(_ index: Int) -> Int {
            let left = index % columns * w, top = index / columns * h
            var n = 0
            for y in stride(from: top, to: top + h, by: 2) {
                for x in stride(from: left, to: left + w, by: 2) where bytes[y * line + x * 4 + 3] > 24 { n += 1 }
            }
            return n
        }
        var out: [[Int]] = []
        for row in plain {
            let inks = row.map(ink)
            let usual = inks.sorted()[inks.count / 2]
            let good = zip(row, inks).filter { $0.1 > 60 && Double($0.1) > Double(usual) * 0.33 }.map(\.0)
            guard let first = good.first else {
                let stand = out.first ?? row                   // 平常站著是第一列，已經整理好了
                out.append(row.indices.map { stand[$0 % stand.count] })
                continue
            }
            out.append(row.map { i in good.last { $0 <= i } ?? first })
        }
        return out
    }

    /// 找每一格的頭頂：先看上面三成大概在哪個左右位置，再從那裡往下找第一個有顏色的地方（耳朵、頭髮翹起來的不算）
    private static func crowns(_ ctx: CGContext, _ cells: [[Int]]) -> ([[CGPoint]], CGFloat) {
        guard let data = ctx.data else { return ([], 0.4) }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        let line = ctx.bytesPerRow, w = Int(cell.width), h = Int(cell.height)
        func find(_ index: Int, at fixed: CGFloat? = nil) -> (top: CGPoint, width: CGFloat) {
            let left = index % columns * w, top = index / columns * h
            func ink(_ x: Int, _ y: Int) -> Bool { bytes[(top + y) * line + (left + x) * 4 + 3] > 90 }
            var counts = [Int](repeating: 0, count: h), sums = counts
            for y in stride(from: 0, to: h, by: 2) {
                for x in stride(from: 0, to: w, by: 2) where ink(x, y) {
                    counts[y] += 1
                    sums[y] += x
                }
            }
            guard let first = counts.firstIndex(where: { $0 >= 5 }), let last = counts.lastIndex(where: { $0 >= 5 }) else { return (CGPoint(x: 0.5, y: 0.1), 0.4) }
            let band = first ... min(first + max((last - first) * 3 / 10, 8), h - 1)
            let n = band.reduce(0) { $0 + counts[$1] }
            let x = min(max(fixed.map { Int($0 * CGFloat(w)) } ?? band.reduce(0) { $0 + sums[$1] } / max(n, 1), 8), w - 9)
            var y = first
            while y < last, (x - 7 ... x + 7).filter({ ink($0, y) }).count < 8 { y += 1 }
            let wide = band.map { counts[$0] * 2 }.max() ?? w / 3
            return (CGPoint(x: CGFloat(x) / CGFloat(w), y: CGFloat(y) / CGFloat(h)), CGFloat(wide) / CGFloat(w))
        }
        var seen: [Int: (top: CGPoint, width: CGFloat)] = [:]
        let tops = cells.map { row in
            let own = row.map { i -> CGPoint in
                if seen[i] == nil { seen[i] = find(i) }
                return seen[i]?.top ?? CGPoint(x: 0.5, y: 0.1)
            }
            // 尾巴翹得比頭還高的那幾格會找錯：左右差同一列其他格太多的，改用大家的位置
            let usual = own.map(\.x).sorted()[own.count / 2]
            return zip(row, own).map { abs($1.x - usual) > 0.16 ? find($0, at: usual).top : $1 }
        }
        return (tops, cells.first?.first.flatMap { seen[$0]?.width } ?? 0.4)
    }

    static func bitmap(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }

    /// 第一格裡有顏色的範圍
    private static func visible(_ ctx: CGContext) -> CGRect {
        guard let data = ctx.data else { return CGRect(x: 0.2, y: 0.05, width: 0.6, height: 0.95) }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        let line = ctx.bytesPerRow, w = Int(cell.width), h = Int(cell.height)
        var minX = w, maxX = -1, minY = h, maxY = -1
        for y in 0 ..< h {
            for x in 0 ..< w where bytes[y * line + x * 4 + 3] > 24 {      // 小端的 BGRA：透明度在第 4 個
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX >= minX, maxY >= minY else { return CGRect(x: 0.2, y: 0.05, width: 0.6, height: 0.95) }
        return CGRect(x: CGFloat(minX) / CGFloat(w), y: CGFloat(minY) / CGFloat(h),
                      width: CGFloat(maxX - minX + 1) / CGFloat(w), height: CGFloat(maxY - minY + 1) / CGFloat(h))
    }

    /// 某個動作的第幾格（清單上的小圖用）
    func frame(_ action: PetAction, _ column: Int = 0) -> CGImage? {
        let i = cells[action.rawValue][column]
        return image.cropping(to: CGRect(x: CGFloat(i % Self.columns) * Self.cell.width, y: CGFloat(i / Self.columns) * Self.cell.height,
                                         width: Self.cell.width, height: Self.cell.height))
    }

    /// 圖層要顯示的那一格（0～1）
    func rect(_ action: PetAction, _ column: Int) -> CGRect {
        let i = cells[action.rawValue][column]
        return CGRect(x: CGFloat(i % Self.columns) / CGFloat(Self.columns), y: CGFloat(i / Self.columns) / CGFloat(rows),
                      width: 1 / CGFloat(Self.columns), height: 1 / CGFloat(rows))
    }
}

struct PetProblem: Error, Sendable {
    let message: String
    /// petdex 上已經沒有這一隻（再試也沒用）
    let gone: Bool
    init(_ m: String, gone: Bool = false) {
        message = m
        self.gone = gone
    }
}

/// petdex.dev：找寵物、下載
enum PetDex {
    static let home = URL(string: "https://petdex.dev")!
    static let manifest = URL(string: "https://petdex.dev/api/manifest")!

    struct Entry: Decodable, Sendable {
        let slug: String
        let displayName: String?
        let submittedBy: String?
        let spritesheetUrl: String
    }

    /// 全站的清單（約 2 MB）：讀過一次先留著，連續加好幾隻不用每次重抓
    private actor Shelf {
        private struct List: Decodable { let pets: [Loose] }
        /// 有一隻的資料怪怪的，不要整份都讀不了
        private struct Loose: Decodable {
            let entry: Entry?
            init(from decoder: Decoder) throws { entry = try? Entry(from: decoder) }
        }
        private var pets: [String: Entry] = [:]
        private var at = Date.distantPast

        func find(_ slug: String) async throws -> Entry? {
            let age = Date().timeIntervalSince(at)
            if let found = pets[slug], age < 3600 { return found }
            if !pets.isEmpty, age < 60 { return nil }
            var request = URLRequest(url: PetDex.manifest)
            request.timeoutInterval = 40
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw PetProblem("petdex 現在沒有回應，等一下再試") }
            guard let list = try? JSONDecoder().decode(List.self, from: data) else { throw PetProblem("petdex 的清單讀不懂，可能改版了") }
            pets = Dictionary(list.pets.compactMap(\.entry).map { ($0.slug, $0) }, uniquingKeysWith: { a, _ in a })
            at = Date()
            return pets[slug]
        }
    }

    private static let shelf = Shelf()

    static func isPetdex(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased() else { return false }
        return host == "petdex.dev" || host.hasSuffix(".petdex.dev")
    }

    /// 寵物那一頁的網址（或只打代號）→ 代號：https://petdex.dev/pets/kaguya-2 → kaguya-2
    static func slug(from text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        func ok(_ s: String) -> Bool { s.range(of: "^[A-Za-z0-9][A-Za-z0-9_-]{0,100}$", options: .regularExpression) != nil }
        let full = t.contains("://") ? t : (t.lowercased().hasPrefix("petdex.dev/") ? "https://" + t : t)
        if let url = URL(string: full), url.host() != nil {
            guard isPetdex(url) else { return nil }
            let parts = url.path.split(separator: "/").map(String.init)
            guard let i = parts.firstIndex(of: "pets"), i + 1 < parts.count, ok(parts[i + 1]) else { return nil }
            return parts[i + 1]
        }
        return ok(t) ? t : nil
    }

    static func find(_ slug: String) async throws -> Entry {
        do {
            guard let entry = try await shelf.find(slug) else { throw PetProblem("petdex 上找不到「\(slug)」這一隻", gone: true) }
            return entry
        } catch let e as PetProblem {
            throw e
        } catch {
            throw PetProblem("連不到 petdex.dev（\(error.localizedDescription)）")
        }
    }

    /// 下載動作圖，回傳檔案內容（只收 petdex 自己的網站、20 MB 以內）
    static func download(_ entry: Entry) async throws -> Data {
        guard let url = URL(string: entry.spritesheetUrl), url.scheme == "https", isPetdex(url) else {
            throw PetProblem("這一隻的圖不在 petdex 的網站上，先不下載")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw PetProblem("圖下載不下來，等一下再試") }
            guard data.count <= PetSheet.maxBytes else { throw PetProblem("這一隻的圖太大（超過 20 MB）") }
            return data
        } catch let e as PetProblem {
            throw e
        } catch {
            throw PetProblem("圖下載到一半斷了（\(error.localizedDescription)）")
        }
    }
}

/// 自己的一張圖 → 做成動作圖
enum PetMaker {
    /// 已經是動作圖就原樣回傳；不是就去背、做出每一種動作
    static func sheet(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int else { return nil }
        if PetSheet.rows(width: w, height: h) != nil, w >= 768 { return data.count <= PetSheet.maxBytes ? data : nil }
        // 縮到 900 像素以內再處理（照片的方向也一起轉正）
        guard let small = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 900, kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary) else { return nil }
        let figure = trimmed(hasClearCorners(small) ? small : (cutOut(small) ?? small)) ?? small
        return draw(figure)
    }

    /// 四個角都是透明的：已經去過背了
    private static func hasClearCorners(_ image: CGImage) -> Bool {
        guard let ctx = PetSheet.bitmap(image.width, image.height) else { return false }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let data = ctx.data else { return false }
        let bytes = data.assumingMemoryBound(to: UInt8.self), line = ctx.bytesPerRow
        let corners = [(1, 1), (image.width - 2, 1), (1, image.height - 2), (image.width - 2, image.height - 2)]
        return corners.allSatisfy { x, y in x >= 0 && y >= 0 && bytes[y * line + x * 4 + 3] < 24 }
    }

    /// 系統的去背（跟相簿裡長按主體一樣）
    private static func cutOut(_ image: CGImage) -> CGImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([request])) != nil, let result = request.results?.first, !result.allInstances.isEmpty,
              let buffer = try? result.generateMaskedImage(ofInstances: result.allInstances, from: handler,
                                                           croppedToInstancesExtent: true) else { return nil }
        let ci = CIImage(cvPixelBuffer: buffer)
        return CIContext().createCGImage(ci, from: ci.extent)
    }

    /// 把旁邊透明的地方裁掉
    private static func trimmed(_ image: CGImage) -> CGImage? {
        guard let ctx = PetSheet.bitmap(image.width, image.height) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let data = ctx.data else { return nil }
        let bytes = data.assumingMemoryBound(to: UInt8.self), line = ctx.bytesPerRow
        var minX = image.width, maxX = -1, minY = image.height, maxY = -1
        for y in 0 ..< image.height {
            for x in 0 ..< image.width where bytes[y * line + x * 4 + 3] > 24 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX > minX, maxY > minY else { return nil }
        return ctx.makeImage()?.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
    }

    /// 一格的樣子：往上多少、轉多少、寬高各放大多少、要不要左右翻
    private struct Move {
        var up: CGFloat = 0, turn: CGFloat = 0, wide: CGFloat = 1, tall: CGFloat = 1, flip = false
    }

    private static func move(_ action: PetAction, _ i: Int, of n: Int) -> Move {
        let u = Double(i) / Double(n) * 2 * Double.pi
        let s = CGFloat(sin(u)), c = CGFloat(cos(u))
        switch action {
        case .idle: return Move(wide: 1 - 0.006 * s, tall: 1 + 0.014 * s)
        case .runRight: return Move(up: 9 * abs(s), turn: 0.07 + 0.05 * c)
        case .runLeft: return Move(up: 9 * abs(s), turn: 0.07 + 0.05 * c, flip: true)
        case .wave: return Move(up: 3 * abs(s), turn: 0.12 * s)
        case .jump: return [Move(wide: 1.08, tall: 0.88), Move(up: 18, wide: 0.95, tall: 1.05), Move(up: 32),
                            Move(up: 16, wide: 0.97, tall: 1.03), Move(wide: 1.05, tall: 0.93)][min(i, 4)]
        case .failed: return Move(turn: -0.1 + 0.02 * s, wide: 1.03, tall: 0.95)
        case .waiting: return Move(turn: 0.045 * s)
        case .running: return Move(up: 3.5 * abs(s), wide: 1 + 0.012 * c, tall: 1 - 0.012 * c)
        case .review: return Move(up: 1.5 * abs(s), turn: 0.08)
        }
    }

    private static func draw(_ figure: CGImage) -> Data? {
        let cell = PetSheet.cell
        let width = PetSheet.columns * Int(cell.width), height = 9 * Int(cell.height)
        guard let ctx = PetSheet.bitmap(width, height) else { return nil }
        ctx.interpolationQuality = .high
        // 站在格子下緣、左右留一點（轉動、跳起來才不會被切到）
        let k = min(142 / CGFloat(figure.width), 158 / CGFloat(figure.height))
        let w = CGFloat(figure.width) * k, h = CGFloat(figure.height) * k
        for action in PetAction.allCases {
            let count = action.times.count
            for i in 0 ..< count {
                let m = move(action, i, of: count)
                ctx.saveGState()
                let left = CGFloat(i) * cell.width
                let bottom = CGFloat(height) - CGFloat(action.rawValue + 1) * cell.height      // 畫布的 y 往上
                ctx.clip(to: CGRect(x: left, y: bottom, width: cell.width, height: cell.height))
                ctx.translateBy(x: left + cell.width / 2, y: bottom + 6 + m.up)
                ctx.rotate(by: m.flip ? m.turn : -m.turn)
                ctx.scaleBy(x: m.flip ? -m.wide : m.wide, y: m.tall)
                ctx.draw(figure, in: CGRect(x: -w / 2, y: 0, width: w, height: h))
                ctx.restoreGState()
            }
        }
        guard let image = ctx.makeImage() else { return nil }
        let out = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(file, image, nil)
        return CGImageDestinationFinalize(file) ? out as Data : nil
    }
}
