#if DEBUG
import Foundation
import UIKit
import Darwin

/// Measurement harness (DEBUG only): launch with -autoRecord <seconds>. Logs process CPU time, thermal state and
/// battery every 5 s to Documents/stats.log so a run can be pulled with devicectl and compared before/after.
enum DebugStats {
    private static var timer: DispatchSourceTimer?
    private static var t0 = Date()
    private static var cpu0 = 0.0

    /// Kernel power accounting for this process (the same counters Instruments' energy tools read): billed energy in
    /// nanojoules, GPU time in ns and CPU wake-ups. Struct mirrors XNU's task_power_info_v2 (arm64).
    struct PowerInfoV2 {
        var total_user: UInt64 = 0, total_system: UInt64 = 0
        var task_interrupt_wakeups: UInt64 = 0, task_platform_idle_wakeups: UInt64 = 0
        var task_timer_wakeups_bin_1: UInt64 = 0, task_timer_wakeups_bin_2: UInt64 = 0
        var task_gpu_utilisation: UInt64 = 0, gpu_r0: UInt64 = 0, gpu_r1: UInt64 = 0, gpu_r2: UInt64 = 0, gpu_r3: UInt64 = 0
        var task_energy: UInt64 = 0
        var task_ptime: UInt64 = 0, task_pset_switches: UInt64 = 0
    }
    static func power() -> PowerInfoV2? {
        var info = PowerInfoV2()
        var count = mach_msg_type_number_t(MemoryLayout<PowerInfoV2>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, 26, $0, &count) }
        }
        return kr == KERN_SUCCESS ? info : nil
    }
    private static var p0: PowerInfoV2?

    static func cpuSeconds() -> Double {
        var u = rusage(); getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec) + Double(u.ru_utime.tv_usec) / 1e6 + Double(u.ru_stime.tv_sec) + Double(u.ru_stime.tv_usec) / 1e6
    }
    private static var url: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("stats.log") }
    private static func append(_ s: String) {
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data((s + "\n").utf8)); try? h.close() }
        else { try? s.write(to: url, atomically: true, encoding: .utf8) }
    }

    static func begin(label: String) {
        try? FileManager.default.removeItem(at: url)
        UIDevice.current.isBatteryMonitoringEnabled = true
        t0 = Date(); cpu0 = cpuSeconds(); p0 = power()
        append("begin \(label) \(Date())")
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        t.schedule(deadline: .now() + 5, repeating: 5)
        t.setEventHandler {
            let el = Date().timeIntervalSince(t0), cpu = cpuSeconds() - cpu0
            var extra = ""
            if let p = power(), let q = p0 {
                extra = String(format: " energy_mJ=%.0f gpu_s=%.2f wakeups_irq=%llu idle=%llu timer1=%llu timer2=%llu",
                               Double(p.task_energy &- q.task_energy) / 1e6, Double(p.task_gpu_utilisation &- q.task_gpu_utilisation) / 1e9,
                               p.task_interrupt_wakeups &- q.task_interrupt_wakeups, p.task_platform_idle_wakeups &- q.task_platform_idle_wakeups,
                               p.task_timer_wakeups_bin_1 &- q.task_timer_wakeups_bin_1, p.task_timer_wakeups_bin_2 &- q.task_timer_wakeups_bin_2)
            }
            append(String(format: "t=%.0fs cpu=%.1fs avgCPU=%.1f%% thermal=%d batt=%.2f", el, cpu, cpu / max(el, 1) * 100,
                          ProcessInfo.processInfo.thermalState.rawValue, UIDevice.current.batteryLevel) + extra)
        }
        t.resume(); timer = t
    }

    /// Deletes clips recorded at or after 'since' (cleans up after a measurement run on a real phone).
    static func purge(since: Date) {
        let fm = FileManager.default
        let root = ClipStore.shared.root
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        var n = 0
        for f in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            guard let d = try? Data(contentsOf: f.appendingPathComponent("meta.json")), let m = try? dec.decode(ClipMeta.self, from: d), m.start >= since else { continue }
            try? fm.removeItem(at: f); n += 1
        }
        append("purged \(n) clips since \(since)")
        ClipStore.shared.reload()
    }
    static func end() { timer?.cancel(); timer = nil; append("end \(Date())") }
}
#endif
