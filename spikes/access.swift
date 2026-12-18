// SPDX-License-Identifier: GPL-3.0-only
// Spike 1: which libproc/sysctl calls return data for processes owned by other users, unprivileged?
import Darwin
import Foundation

@_silgen_name("responsibility_get_pid_responsible_for_pid")
func responsibility_get_pid_responsible_for_pid(_ pid: pid_t) -> pid_t

let n = proc_listallpids(nil, 0)
var pids = [pid_t](repeating: 0, count: Int(n) + 64)
let got = pids.withUnsafeMutableBufferPointer { proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.size)) }
pids = Array(pids.prefix(Int(got)))
let me = getuid()

struct Tally { var ok = 0; var fail = 0 }
var t: [String: (own: Tally, other: Tally)] = [:]
func rec(_ k: String, _ own: Bool, _ ok: Bool) {
    var e = t[k] ?? (Tally(), Tally())
    if own { if ok { e.own.ok += 1 } else { e.own.fail += 1 } } else { if ok { e.other.ok += 1 } else { e.other.fail += 1 } }
    t[k] = e
}

for pid in pids where pid > 0 {
    var sbi = proc_bsdshortinfo()
    let sr = proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &sbi, Int32(MemoryLayout<proc_bsdshortinfo>.size))
    guard sr > 0 else { rec("shortbsdinfo", true, false); continue }
    let own = sbi.pbsi_uid == me
    rec("shortbsdinfo", own, true)

    var bi = proc_bsdinfo()
    rec("bsdinfo", own, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bi, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0)

    var ti = proc_taskinfo()
    rec("taskinfo (threads)", own, proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, Int32(MemoryLayout<proc_taskinfo>.size)) > 0)

    var ru = rusage_info_v6()
    let rr = withUnsafeMutablePointer(to: &ru) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) } }
    rec("pid_rusage v6", own, rr == 0)

    var path = [CChar](repeating: 0, count: 4096)
    rec("pidpath", own, proc_pidpath(pid, &path, 4096) > 0)

    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    let ar = sysctl(&mib, 3, nil, &size, nil, 0)
    var buf = [UInt8](repeating: 0, count: max(size, 1))
    rec("procargs2", own, ar == 0 && sysctl(&mib, 3, &buf, &size, nil, 0) == 0)

    rec("responsible_pid", own, responsibility_get_pid_responsible_for_pid(pid) > 0)
}
print("pids: \(pids.count), my uid: \(me)")
print("call".padding(toLength: 22, withPad: " ", startingAt: 0), "own ok/fail", "  other ok/fail")
for (k, v) in t.sorted(by: { $0.key < $1.key }) {
    print(k.padding(toLength: 22, withPad: " ", startingAt: 0), "\(v.own.ok)/\(v.own.fail)".padding(toLength: 12, withPad: " ", startingAt: 0), "  \(v.other.ok)/\(v.other.fail)")
}
