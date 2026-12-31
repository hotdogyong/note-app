import Darwin
import Foundation

// StackGauge.swift（v12.17.86）：主執行緒的堆疊最多用到哪裡。
// v12.17.84、v12.17.85 在使用者的 iPad 上一打開就閃退：筆記本的畫面外面接了四十幾層，系統解開那個型別就把堆疊用完。
// iPad 上 App 的主執行緒只有 1 MB，模擬器是 8 MB，所以自動測試一直都是好的。現在：
// ・模擬器的版本也只給 1 MB（project.yml），用完會跟 iPad 一樣閃退；每個場景結束時印用了多少，超過六成就算「不對」
// ・裝到 iPad 上的版本給 4 MB 當保險；用了多少在 /perf 的 stack 看得到
// 只看、不改任何東西：問系統哪幾頁用過（沒用過的不會因為問了就佔記憶體）

enum StackGauge {
    /// iPad 上沒有另外設的時候，主執行緒有多少
    static let usual = 1008 * 1024

    /// 最多用到幾 bytes、上限多少（要在主執行緒上叫；問不到就是 nil）
    @MainActor static func most() -> (used: Int, limit: Int)? {
        let me = pthread_self()
        let top = Int(bitPattern: pthread_get_stackaddr_np(me)), limit = pthread_get_stacksize_np(me), page = Int(getpagesize())
        guard limit > page, limit < 64 << 20 else { return nil }
        let low = (top - limit + page - 1) / page * page, count = (top - low) / page
        guard count > 0, let start = UnsafeRawPointer(bitPattern: low) else { return nil }
        var pages = [CChar](repeating: 0, count: count)
        guard mincore(start, count * page, &pages) == 0,
              let first = pages.firstIndex(where: { Int32($0) & (MINCORE_INCORE | MINCORE_PAGED_OUT) != 0 }) else { return nil }
        return (top - low - first * page, limit)
    }

    @MainActor static var text: String {
        guard let m = most() else { return "堆疊：問不到" }
        let part = Double(m.used) / Double(usual)
        return "堆疊最多用到 \(m.used / 1024) KB（上限 \(m.limit / 1024) KB；iPad 平常是 1008 KB 的 \(Int(part * 100))%）" + (part > 0.6 ? "：不對，太多了" : "")
    }
}
