import UIKit

// PowerLog.swift（v12.17.85，使用者：開這個 App 的時候螢幕容易像過熱那樣變暗）
// 量 App 到現在用掉多少處理器、顯示卡、把處理器叫醒幾次（系統自己的帳，不用另外算）

/// 某一刻的累計；兩個相減就是那段時間用掉的
struct PowerMark {
    var at = 0.0
    /// 全部執行緒用掉的處理器時間（秒）
    var cpu = 0.0
    /// 其中主執行緒（秒）
    var main = 0.0
    /// 顯示卡（秒）、處理器用掉的電（焦耳）：系統沒給就是 0
    var gpu = 0.0
    var energy = 0.0
    /// 把睡著的處理器叫醒幾次
    var wakes = 0

    @MainActor static func now() -> PowerMark {
        var m = PowerMark()
        m.at = CACurrentMediaTime()
        m.cpu = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1e9
        m.main = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9
        var info = task_power_info_v2_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_power_info_v2_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_POWER_INFO_V2), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return m }
        m.wakes = Int(truncatingIfNeeded: info.cpu_energy.task_interrupt_wakeups)
        m.gpu = Double(info.gpu_energy.task_gpu_utilisation) / 1e9
        #if arch(arm64)
        m.energy = Double(info.task_energy) / 1e9
        #endif
        return m
    }

    /// 從 old 到這一刻用掉的
    func since(_ old: PowerMark) -> PowerMark {
        PowerMark(at: at - old.at, cpu: cpu - old.cpu, main: main - old.main, gpu: gpu - old.gpu, energy: energy - old.energy, wakes: wakes - old.wakes)
    }

    /// 給人看的一行（相減之後的）
    var text: String {
        let s = max(at, 0.001)
        return String(format: "%.1f 秒，處理器 %.0f ms（主執行緒 %.0f、其他 %.0f）＝%.1f%%，叫醒每秒 %.0f 次，顯示卡 %.0f ms，%.2f 焦耳",
                      at, cpu * 1000, main * 1000, (cpu - main) * 1000, cpu / s * 100, Double(wakes) / s, gpu * 1000, energy)
    }
}
