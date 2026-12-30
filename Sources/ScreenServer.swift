import Darwin
import UIKit

// ScreenServer.swift（v12.17.85，自動測試用）：畫面系統（backboardd）花了多少處理器時間。
// 動畫一直掛著、圖層太多，力氣是花在它那邊，App 自己的數字看不出來。只有模擬器看得到別的程序，實機一律是 nil。

enum ScreenServer {
    #if targetEnvironment(simulator)
    private typealias List = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Int32
    private typealias Name = @convention(c) (Int32, UnsafeMutableRawPointer, UInt32) -> Int32
    private typealias Usage = @convention(c) (Int32, Int32, UnsafeMutableRawPointer) -> Int32

    private static func find<T>(_ name: String, _ type: T.Type) -> T? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: type) }
    }

    private static let pid: Int32? = {
        guard let list = find("proc_listallpids", List.self), let name = find("proc_name", Name.self) else { return nil }
        var ids = [Int32](repeating: 0, count: 8192)
        let n = ids.withUnsafeMutableBytes { list($0.baseAddress, Int32($0.count)) }
        guard n > 0 else { return nil }
        for id in ids.prefix(Int(n)) {
            var text = [UInt8](repeating: 0, count: 256)
            let k = text.withUnsafeMutableBytes { name(id, $0.baseAddress!, 256) }
            if k > 0, String(decoding: text.prefix(Int(k)), as: UTF8.self) == "backboardd" { return id }
        }
        return nil
    }()

    /// 到現在一共用了幾毫秒
    static var ms: Double? {
        guard let pid, let usage = find("proc_pid_rusage", Usage.self) else { return nil }
        var info = [UInt64](repeating: 0, count: 64)               // rusage_info_v0：16 位元組的編號、使用者時間、系統時間…
        guard info.withUnsafeMutableBytes({ usage(pid, 0, $0.baseAddress!) }) == 0 else { return nil }
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return Double(info[2] + info[3]) * Double(base.numer) / Double(max(base.denom, 1)) / 1e6
    }
    #else
    static var ms: Double? { nil }
    #endif

    /// 做一件事，畫面系統每秒花幾毫秒
    @MainActor static func cost(_ work: @MainActor () async -> Void) async -> Double? {
        let a = ms, t = CACurrentMediaTime()
        await work()
        return rate(from: a, at: t)
    }

    /// 從那時候到現在，畫面系統每秒花幾毫秒
    static func rate(from old: Double?, at t: CFTimeInterval) -> Double? {
        guard let old, let now = ms else { return nil }
        return (now - old) / max(CACurrentMediaTime() - t, 0.001)
    }

    static func text(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "量不到" }

    /// 這棵樹底下有幾個圖層、其中畫面系統每一格都要走到的有幾個（藏起來的、全透明的連同底下都跳過）
    @MainActor static func layers(_ root: CALayer) -> (all: Int, walked: Int) {
        var all = 0, walked = 0
        func go(_ l: CALayer, _ seen: Bool) {
            let on = seen && !l.isHidden && l.opacity > 0
            all += 1
            if on { walked += 1 }
            for s in l.sublayers ?? [] { go(s, on) }
        }
        go(root, true)
        return (all, walked)
    }
}
