import UIKit

// TextSizes.swift（v12.17.85）：一般文字量過的大小記下來。
// 量一次 270 個字要 2～3 毫秒（Intel Mac 量的），白板打開時每個方塊都要量兩次（畫面外的也要，才知道它在哪裡），
// 每次縮放放手，附近的又全部再量。字、字級、粗細、寬度都一樣，結果就一樣 → 記起來，也存檔，下次打開不用再量。
// 存在 Caches（不佔備份；系統清掉也沒關係，再量一次就好）
@MainActor
enum TextSizes {
    private static var rows: [UInt64: SIMD2<Double>] = [:]
    private static var loaded = false
    private static var saving = false
    private static let limit = 20_000
    private static var url: URL { URL.cachesDirectory.appendingPathComponent("字的大小.bin") }
    /// 自動測試：關掉就每次都真的量（比較用）；量了幾次、直接用上次的幾次
    static var on = true
    static var measured = 0, reused = 0

    /// 照 100% 量：最寬 width，換行之後多大。keep：false＝正在打字，每個字都不一樣，不要記
    static func size(_ text: String, fontSize: CGFloat, bold: Bool, width: CGFloat, keep: Bool = true) -> CGSize {
        let use = on && keep
        let k = use ? key(text, fontSize, bold, width) : 0
        if use {
            load()
            if let r = rows[k] {
                reused += 1
                return CGSize(width: r.x, height: r.y)
            }
        }
        measured += 1
        let points = max(fontSize, 1)
        let font = bold ? UIFont.boldSystemFont(ofSize: points) : UIFont.systemFont(ofSize: points)
        let size = (text as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                                   options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                   attributes: [.font: font], context: nil).size
        if use {
            rows[k] = SIMD2(size.width, size.height)
            save()
        }
        return size
    }

    private static func key(_ text: String, _ fontSize: CGFloat, _ bold: Bool, _ width: CGFloat) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        func mix(_ v: UInt64) { hash = (hash ^ v) &* 0x100000001b3 }
        var t = text
        t.withUTF8 { p in for b in p { hash = (hash ^ UInt64(b)) &* 0x100000001b3 } }
        mix(Double(fontSize).bitPattern)
        mix(Double(width).bitPattern)
        mix((bold ? 2 : 1) + (UIAccessibility.isBoldTextEnabled ? 4 : 0))       // 系統的「粗體文字」會換字型
        return hash
    }

    // MARK: 存檔：開頭 8 個位元組是系統版本（換版本字型可能不一樣，整份不用），接著一筆 24 個位元組

    private static var stamp: UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for b in ("1|" + UIDevice.current.systemVersion).utf8 { hash = (hash ^ UInt64(b)) &* 0x100000001b3 }
        return hash
    }

    private static func load() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: url), data.count >= 8, (data.count - 8) % 24 == 0,
              data.count <= 8 + limit * 24 else { return }
        data.withUnsafeBytes { p in
            guard p.loadUnaligned(fromByteOffset: 0, as: UInt64.self) == stamp else { return }
            let n = (data.count - 8) / 24
            rows.reserveCapacity(n + 256)
            for i in 0 ..< n {
                let at = 8 + i * 24
                rows[p.loadUnaligned(fromByteOffset: at, as: UInt64.self)] =
                    SIMD2(p.loadUnaligned(fromByteOffset: at + 8, as: Double.self), p.loadUnaligned(fromByteOffset: at + 16, as: Double.self))
            }
        }
    }

    /// 攢 5 秒一次寫（背景寫）
    private static func save() {
        guard !saving else { return }
        saving = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            saving = false
            if rows.count > limit { rows = [:] }               // 太多了（改過的字也都留著）：從頭來
            let copy = rows, head = stamp, to = url
            DispatchQueue.global(qos: .utility).async {
                var data = Data(capacity: 8 + copy.count * 24)
                withUnsafeBytes(of: head) { data.append(contentsOf: $0) }
                for (k, v) in copy {
                    withUnsafeBytes(of: k) { data.append(contentsOf: $0) }
                    withUnsafeBytes(of: v.x) { data.append(contentsOf: $0) }
                    withUnsafeBytes(of: v.y) { data.append(contentsOf: $0) }
                }
                try? data.write(to: to, options: .atomic)      // 只是快取：寫不進去下次再量就好
            }
        }
    }

    /// 自動測試：忘掉、重新從檔案讀
    static func testReset(file: Bool) {
        rows = [:]
        loaded = false
        measured = 0
        reused = 0
        if file { try? FileManager.default.removeItem(at: url) }
    }
}
