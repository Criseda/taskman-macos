// SPDX-License-Identifier: GPL-3.0-only
// Spike 2: cost of each per-process call across all pids (µs per call, and ms per full pass).
import Foundation
@_silgen_name("coalition_info_resource_usage")
func coalition_info_resource_usage(_ cid: UInt64, _ buf: UnsafeMutableRawPointer, _ sz: Int) -> Int32

var pids = [pid_t](repeating: 0, count: 4096)
let n = Int(proc_listallpids(&pids, Int32(4096 * 4)))
pids = Array(pids.prefix(n)).filter { $0 > 0 }
let me = getuid()
var own: [pid_t] = [], other: [pid_t] = []
for p in pids {
    var s = proc_bsdshortinfo()
    if proc_pidinfo(p, PROC_PIDT_SHORTBSDINFO, 0, &s, Int32(MemoryLayout<proc_bsdshortinfo>.size)) > 0 {
        if s.pbsi_uid == me { own.append(p) } else { other.append(p) }
    }
}
let cold = CommandLine.arguments.contains("cold")
func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
func bench(_ label: String, _ set: [pid_t], _ f: (pid_t) -> Void) {
    // Cold mode (argument "cold"): one pass after a 1 s sleep, like the app's 1 Hz timer. Best of 3.
    var ns = Double.infinity
    if cold {
        for _ in 0..<3 { usleep(1_000_000); let t0 = now(); for p in set { f(p) }; ns = min(ns, Double(now() - t0)) }
    } else {
        for p in set { f(p) }
        let reps = 20, t0 = now()
        for _ in 0..<reps { for p in set { f(p) } }
        ns = Double(now() - t0) / Double(reps)
    }
    print(label.padding(toLength: 30, withPad: " ", startingAt: 0),
          String(format: "%6.2f µs/call  %5.2f ms/pass  (%d pids)", ns / Double(set.count) / 1000, ns / 1e6, set.count))
}
var buf = [pid_t](repeating: 0, count: 4096)
let t0 = now(); for _ in 0..<50 { _ = proc_listallpids(&buf, 16384) }
print("proc_listallpids".padding(toLength: 30, withPad: " ", startingAt: 0), String(format: "%6.2f ms/call", Double(now() - t0) / 50 / 1e6))

bench("shortbsdinfo (all)", pids) { var s = proc_bsdshortinfo(); _ = proc_pidinfo($0, PROC_PIDT_SHORTBSDINFO, 0, &s, Int32(MemoryLayout<proc_bsdshortinfo>.size)) }
var ru = rusage_info_v6()
bench("pid_rusage v6 (own)", own) { pid in
    _ = withUnsafeMutablePointer(to: &ru) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) } }
}
bench("pid_rusage v4 (own)", own) { pid in
    var r4 = rusage_info_v4()
    _ = withUnsafeMutablePointer(to: &r4) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) } }
}
bench("taskinfo (own)", own) { var t = proc_taskinfo(); _ = proc_pidinfo($0, PROC_PIDTASKINFO, 0, &t, Int32(MemoryLayout<proc_taskinfo>.size)) }
var path = [CChar](repeating: 0, count: 4096)
bench("pidpath (all)", pids) { _ = proc_pidpath($0, &path, 4096) }
var ci = [UInt64](repeating: 0, count: 5)
bench("coalitioninfo (other)", other) { _ = proc_pidinfo($0, 20, 0, &ci, 40) }
var cids = Set<UInt64>()
for p in other { _ = proc_pidinfo(p, 20, 0, &ci, 40); cids.insert(ci[0]) }
var cb = [UInt64](repeating: 0, count: 64)
let cidList = Array(cids)
let t1 = now(); for _ in 0..<20 { for c in cidList { _ = cb.withUnsafeMutableBytes { coalition_info_resource_usage(c, $0.baseAddress!, 512) } } }
print("coalition usage (unique)".padding(toLength: 30, withPad: " ", startingAt: 0),
      String(format: "%6.2f µs/call  %5.2f ms/pass  (%d coalitions)", Double(now() - t1) / 20 / Double(cidList.count) / 1000, Double(now() - t1) / 20 / 1e6, cidList.count))
