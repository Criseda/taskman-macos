// SPDX-License-Identifier: GPL-3.0-only
// Spike 1c: can we map other users' pids to coalitions, and read coalition CPU/disk?
import Darwin
import Foundation

@_silgen_name("coalition_info_resource_usage")
func coalition_info_resource_usage(_ cid: UInt64, _ buf: UnsafeMutableRawPointer, _ sz: Int) -> Int32

let PROC_PIDCOALITIONINFO: Int32 = 20
func coalitionIDs(_ pid: pid_t) -> (UInt64, UInt64)? {
    var buf = [UInt64](repeating: 0, count: 5)
    let r = proc_pidinfo(pid, PROC_PIDCOALITIONINFO, 0, &buf, 40)
    return r == 40 ? (buf[0], buf[1]) : nil
}
func usage(_ cid: UInt64) -> [UInt64]? {
    var b = [UInt64](repeating: 0, count: 128)
    let r = b.withUnsafeMutableBytes { coalition_info_resource_usage(cid, $0.baseAddress!, 1024) }
    return r == 0 ? b : nil
}
func name(_ pid: pid_t) -> String {
    var n = [CChar](repeating: 0, count: 256); proc_name(pid, &n, 256); return String(cString: n)
}

for pidName in ["launchd", "WindowServer", "mds_stores", "logd", "kernel_task"] {
    let p: pid_t = pidName == "launchd" ? 1 : pidName == "kernel_task" ? 0 : {
        let o = Process(); let pipe = Pipe(); o.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep"); o.arguments = ["-x", pidName]; o.standardOutput = pipe
        try? o.run(); o.waitUntilExit(); return pid_t(String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)!.split(separator: "\n").first ?? "0") ?? 0 }()
    if let (res, jet) = coalitionIDs(p) {
        let u = usage(res)
        print("\(pidName)(\(p)) resource coal=\(res) jetsam=\(jet) usage: \(u.map { "tasks_started=\($0[0]) cpu_time=\($0[3]) bytesread=\($0[6]) byteswritten=\($0[7])" } ?? "FAIL errno \(errno)")")
    } else {
        print("\(pidName)(\(p)) PROC_PIDCOALITIONINFO failed errno=\(errno)")
    }
}
// own process for comparison: cpu_time units check
if let (res, _) = coalitionIDs(getpid()), let u = usage(res) {
    var ru = rusage_info_v6()
    _ = withUnsafeMutablePointer(to: &ru) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0) } }
    print("self coal cpu_time=\(u[3]) vs rusage user+sys=\(ru.ri_user_time + ru.ri_system_time) (coalition may include shell parents)")
}
