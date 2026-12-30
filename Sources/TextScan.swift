import Foundation

// TextScan.swift（v12.17.85；只用 Foundation，可在 Mac 上單獨編譯測試）：在文字裡找固定的記號，直接看 UTF-8、一次掃完。
// Swift 的 text.contains("…") 要先把字一個一個組好再比：270 個字的方塊找一遍有沒有數學式要 0.5 毫秒（Intel Mac 量的），
// 白板每次重排，每個方塊都要找一、兩遍，幾百個方塊就是幾百毫秒。這裡同一件事不到 0.001 毫秒。
// 每次重排、每一格都會叫到的地方不要再用 contains("…")
enum TextScan {
    /// 有沒有這一段（英文、記號）
    static func has(_ text: String, _ mark: StaticString) -> Bool {
        var t = text
        return t.withUTF8 { p in
            guard let base = p.baseAddress, mark.utf8CodeUnitCount > 0 else { return false }
            return memmem(base, p.count, mark.utf8Start, mark.utf8CodeUnitCount) != nil
        }
    }

    /// 沒有 $ 包起來、直接寫 \begin{…} 也要排的那幾種
    static let environments = ["aligned", "align", "align*", "equation", "equation*", "gather", "gather*", "gathered",
                               "cases", "pmatrix", "bmatrix", "vmatrix", "matrix", "array"]
    private static let begins: [[UInt8]] = environments.map { Array("begin{\($0)}".utf8) }

    /// 有沒有 \begin{aligned} 這類的（bare）；或再加上 $、\(、\[
    static func math(_ text: String, bareOnly: Bool = false) -> Bool {
        var t = text
        return t.withUTF8 { p in
            guard let base = p.baseAddress, p.count > 0 else { return false }
            let n = p.count
            if !bareOnly, memchr(base, 0x24, n) != nil { return true }                    // $
            var i = 0
            while i < n, let hit = memchr(base + i, 0x5C, n - i) {                        // 反斜線
                i = UnsafeRawPointer(hit) - UnsafeRawPointer(base) + 1                    // 反斜線的下一個
                guard i < n else { return false }
                if !bareOnly, p[i] == 0x28 || p[i] == 0x5B { return true }                // \( 或 \[
                guard p[i] == 0x62 else { continue }                                      // b
                for b in begins where i + b.count <= n && memcmp(base + i, b, b.count) == 0 { return true }
            }
            return false
        }
    }
}
