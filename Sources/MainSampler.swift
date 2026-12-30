@preconcurrency import Darwin
import Foundation
import QuartzCore

// MainSampler.swift（v12.17.85）：每毫秒看一次主執行緒停在哪個函式（其他執行緒每 5 毫秒看一次），錄幾秒之後整理成一棵樹。
// 用來找「明明停著卻一直在忙」的地方：模擬器自動測試（petpower）用；實機上連續很忙時 PowerLog 也會錄一小段，讀 /perf 看得到。
// 只看、不改任何東西；沒有在錄的時候完全不花力氣。

enum MainSampler {
    private static let depth = 56

    /// 主執行緒的號碼（要在主執行緒上叫）
    @MainActor private static let port: thread_t = mach_thread_self()
    @MainActor private static let task: mach_port_t = mach_task_self_

    /// 一條執行緒到現在用掉幾毫秒：在程式裡、在系統核心裡；這一刻是不是正在跑
    private static func spent(_ t: thread_t) -> (user: Double, kernel: Double, running: Bool) {
        var info = thread_basic_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(t, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return (0, 0, false) }
        func ms(_ v: time_value_t) -> Double { Double(v.seconds) * 1000 + Double(v.microseconds) / 1000 }
        return (ms(info.user_time), ms(info.system_time), info.run_state == TH_STATE_RUNNING)
    }

    /// 主執行緒在系統核心裡用掉幾秒（不是我們的程式在算，是叫系統做事）
    @MainActor static var kernel: Double { spent(port).kernel / 1000 }

    struct Tree: Sendable {
        var samples = 0
        /// 停在「等事情來」以外的有幾次
        var busy = 0
        /// 系統說主執行緒正在跑的有幾次；這段時間主執行緒用掉幾毫秒：在程式裡、在系統核心裡
        var running = 0
        var user = 0.0
        var kernel = 0.0
        var lines: [String] = []
        /// 其他執行緒加在一起：看了幾輪、忙的有幾次（兩條同時忙就算兩次）
        var otherRounds = 0
        var otherBusy = 0
        var otherLines: [String] = []

        var text: String {
            "主執行緒 \(samples) 次裡 \(busy) 次在忙（系統說正在跑 \(running) 次）；用掉：程式 \(Int(user)) ms、系統核心 \(Int(kernel)) ms\n"
                + lines.joined(separator: "\n")
                + "\n其他執行緒 \(otherRounds) 輪裡 \(otherBusy) 次在忙\n" + otherLines.joined(separator: "\n")
        }
    }

    /// 錄 seconds 秒；least：佔不到這個比例的分支不列
    @MainActor static func record(_ seconds: Double, least: Double = 0.04) async -> Tree {
        #if arch(arm64)
        let main = port, task = task
        return await withCheckedContinuation { (done: CheckedContinuation<Tree, Never>) in
            let t = Thread {
                let most = max(Int(seconds * 1000), 1)
                let room = UnsafeMutablePointer<UInt>.allocate(capacity: most * depth)
                room.initialize(repeating: 0, count: most * depth)
                let many = max(most * 2, 64)                       // 其他執行緒：平均一輪 10 條
                let side = UnsafeMutablePointer<UInt>.allocate(capacity: many * depth)
                side.initialize(repeating: 0, count: many * depth)
                let me = mach_thread_self()
                var n = 0, k = 0, rounds = 0, running = 0
                let end = CACurrentMediaTime() + seconds, before = spent(main)
                while n < most, CACurrentMediaTime() < end {
                    if spent(main).running { running += 1 }
                    grab(main, task, room + n * depth)
                    n += 1
                    if n % 5 == 0 {
                        rounds += 1
                        var list: thread_act_array_t?
                        var count: mach_msg_type_number_t = 0
                        if task_threads(task, &list, &count) == KERN_SUCCESS, let list = list {
                            for i in 0 ..< Int(count) {
                                if list[i] != main, list[i] != me, k < many {
                                    grab(list[i], task, side + k * depth)
                                    k += 1
                                }
                                mach_port_deallocate(task, list[i])
                            }
                            vm_deallocate(task, vm_address_t(UInt(bitPattern: list)), vm_size_t(Int(count) * MemoryLayout<thread_t>.stride))
                        }
                    }
                    usleep(1000)
                }
                let after = spent(main)
                var tree = Tree()
                tree.running = running
                tree.user = after.user - before.user
                tree.kernel = after.kernel - before.kernel
                (tree.busy, tree.lines) = build(room, n, max(Int(Double(n) * least), 2))
                (tree.otherBusy, tree.otherLines) = build(side, k, max(Int(Double(rounds) * least), 2))
                tree.samples = n
                tree.otherRounds = rounds
                room.deallocate()
                side.deallocate()
                mach_port_deallocate(task, me)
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
    /// 停住那條執行緒、把呼叫的順序抄下來、再放開。這中間不可以要記憶體（它可能正拿著那把鎖）
    private static func grab(_ thread: thread_t, _ task: mach_port_t, _ out: UnsafeMutablePointer<UInt>) {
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
                    vm_read_overwrite(task, vm_address_t(frame), 16, vm_address_t(UInt(bitPattern: $0)), &got)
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

    /// 停在這些函式＝在等，不算忙
    private static let waits = ["mach_msg", "semwait", "semaphore_", "kernreturn", "psynch", "ulock_wait", "kevent", "__select", "poll", "sigsuspend"]

    private static func build(_ room: UnsafeMutablePointer<UInt>, _ n: Int, _ few: Int) -> (Int, [String]) {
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
        var busy = 0
        var lines: [String] = []
        for k in 0 ..< n {
            let row = room + k * depth
            guard row[0] != 0 else { continue }
            let top = name(row[0])
            if waits.contains(where: { top.contains($0) }) { continue }
            busy += 1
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
        func walk(_ node: Node, _ level: Int) {
            for (s, kid) in node.kids.sorted(by: { $0.value.count > $1.value.count }) where kid.count >= few {
                let next = kid.kids.values.map(\.count).max() ?? 0
                let mine = s.hasPrefix("NoteApp`") || s.hasPrefix("NoteApp+")
                let show = mine || Double(next) < Double(kid.count) * 0.9
                if show, lines.count < 220 { lines.append(String(repeating: " ", count: min(level, 40)) + "\(kid.count) \(s)") }
                walk(kid, show ? level + 1 : level)
            }
        }
        walk(root, 0)
        return (busy, lines)
    }
    #endif
}
