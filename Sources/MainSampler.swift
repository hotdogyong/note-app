import Darwin
import Foundation
import QuartzCore

// MainSampler.swift（v12.17.85）：每毫秒看一次主執行緒停在哪個函式，錄幾秒之後整理成一棵樹。
// 用來找「明明停著卻一直在忙」的地方：模擬器自動測試（petpower）用；實機上連續很忙時 PowerLog 也會錄一小段，讀 /perf 看得到。
// 只看、不改任何東西；沒有在錄的時候完全不花力氣。

enum MainSampler {
    private static let depth = 56

    /// 主執行緒的號碼（要在主執行緒上叫）
    @MainActor static let port: thread_t = mach_thread_self()

    struct Tree: Sendable {
        var samples = 0
        /// 停在「等事情來」以外的有幾次
        var busy = 0
        var lines: [String] = []
    }

    /// 錄 seconds 秒；least：佔不到這個比例的分支不列
    @MainActor static func record(_ seconds: Double, least: Double = 0.04) async -> Tree {
        #if arch(arm64)
        let main = port
        return await withCheckedContinuation { (done: CheckedContinuation<Tree, Never>) in
            let t = Thread {
                let most = max(Int(seconds * 1000), 1)
                let room = UnsafeMutablePointer<UInt>.allocate(capacity: most * depth)
                room.initialize(repeating: 0, count: most * depth)
                var n = 0
                let end = CACurrentMediaTime() + seconds
                while n < most, CACurrentMediaTime() < end {
                    grab(main, room + n * depth)
                    n += 1
                    usleep(1000)
                }
                let tree = build(room, n, least)
                room.deallocate()
                done.resume(returning: tree)
            }
            t.qualityOfService = .userInteractive
            t.stackSize = 1 << 20
            t.start()
        }
        #else
        return Tree()
        #endif
    }

    #if arch(arm64)
    /// 停住主執行緒、把呼叫的順序抄下來、再放開。這中間不可以要記憶體（主執行緒可能正拿著那把鎖）
    private static func grab(_ thread: thread_t, _ out: UnsafeMutablePointer<UInt>) {
        guard thread_suspend(thread) == KERN_SUCCESS else { return }
        var state = arm_thread_state64_t()
        var count = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &state) { p in
            p.withMemoryRebound(to: natural_t.self, capacity: Int(count)) { thread_get_state(thread, ARM_THREAD_STATE64, $0, &count) }
        }
        if kr == KERN_SUCCESS {
            let mask: UInt = 0x0000_000F_FFFF_FFFF
            out[0] = UInt(state.__pc) & mask
            var frame = UInt(state.__fp) & mask
            var i = 1
            var pair: (UInt, UInt) = (0, 0)
            while i < depth, frame > 0x1000, frame & 7 == 0 {
                var got: vm_size_t = 0
                let ok = withUnsafeMutablePointer(to: &pair) {
                    vm_read_overwrite(mach_task_self_, vm_address_t(frame), 16, vm_address_t(UInt(bitPattern: $0)), &got)
                }
                guard ok == KERN_SUCCESS, got == 16, pair.1 & mask > 0x1000 else { break }
                out[i] = (pair.1 & mask) - 4                      // 回來的位置前一個指令＝呼叫的那一行
                i += 1
                let next = pair.0 & mask
                guard next > frame else { break }
                frame = next
            }
        }
        thread_resume(thread)
    }

    private final class Node {
        var count = 0
        var kids: [String: Node] = [:]
    }

    private static func build(_ room: UnsafeMutablePointer<UInt>, _ n: Int, _ least: Double) -> Tree {
        var names: [UInt: String] = [:]
        func name(_ a: UInt) -> String {
            if let s = names[a] { return s }
            var info = Dl_info()
            var s = String(a, radix: 16)
            if dladdr(UnsafeRawPointer(bitPattern: a), &info) != 0 {
                let file = info.dli_fname.map { String(cString: $0).split(separator: "/").last.map(String.init) ?? "?" } ?? "?"
                let base = UInt(bitPattern: info.dli_fbase)
                if let p = info.dli_sname {
                    s = "\(file)`\(String(cString: p))"
                } else {
                    s = "\(file)+\(String(a - base, radix: 16))"
                }
            }
            names[a] = s
            return s
        }
        let root = Node()
        var tree = Tree(samples: n)
        for k in 0 ..< n {
            let row = room + k * depth
            guard row[0] != 0 else { continue }
            let top = name(row[0])
            if !top.contains("mach_msg") && !top.contains("semwait") { tree.busy += 1 } else { continue }
            var node = root
            var i = depth - 1
            while i >= 0 {
                if row[i] != 0 {
                    let s = name(row[i])
                    let next = node.kids[s] ?? Node()
                    next.count += 1
                    node.kids[s] = next
                    node = next
                }
                i -= 1
            }
        }
        // 一路只有一條的時候，只列 App 自己的和最後一個
        let few = max(Int(Double(n) * least), 2)
        func walk(_ node: Node, _ level: Int, _ parent: Int) {
            for (s, kid) in node.kids.sorted(by: { $0.value.count > $1.value.count }) where kid.count >= few {
                let next = kid.kids.values.map(\.count).max() ?? 0
                let mine = s.hasPrefix("NoteApp`") || s.hasPrefix("NoteApp+")
                let show = mine || Double(next) < Double(kid.count) * 0.9
                if show, tree.lines.count < 220 { tree.lines.append(String(repeating: " ", count: min(level, 40)) + "\(kid.count) \(s)") }
                walk(kid, show ? level + 1 : level, kid.count)
            }
        }
        walk(root, 0, n)
        return tree
    }
    #endif
}
