// SPDX-License-Identifier: GPL-3.0-only
// Spike 5: for each running GUI app, which processes does each method attribute to it?
//   R = responsibility_get_pid_responsible_for_pid, C = same resource coalition, P = parent-pid chain.
import AppKit
import Darwin
@_silgen_name("responsibility_get_pid_responsible_for_pid")
func responsible(_ pid: pid_t) -> pid_t

var pids = [pid_t](repeating: 0, count: 4096)
let n = Int(proc_listallpids(&pids, 16384)); pids = Array(pids.prefix(n)).filter { $0 > 0 }
func coal(_ p: pid_t) -> UInt64 { var c = [UInt64](repeating: 0, count: 5); _ = proc_pidinfo(p, 20, 0, &c, 40); return c[0] }
func ppid(_ p: pid_t) -> pid_t { var s = proc_bsdshortinfo(); _ = proc_pidinfo(p, PROC_PIDT_SHORTBSDINFO, 0, &s, Int32(MemoryLayout<proc_bsdshortinfo>.size)); return pid_t(s.pbsi_ppid) }
func name(_ p: pid_t) -> String { var b = [CChar](repeating: 0, count: 4096); return proc_pidpath(p, &b, 4096) > 0 ? (String(cString: b) as NSString).lastPathComponent : "?" }
func descends(_ p: pid_t, from a: pid_t) -> Bool { var x = p; for _ in 0..<32 { if x == a { return true }; if x <= 1 { return false }; x = ppid(x) }; return false }

let filter = CommandLine.arguments.dropFirst()
for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
    let a = app.processIdentifier, name0 = app.localizedName ?? "?"
    if !filter.isEmpty && !filter.contains(name0) { continue }
    let ca = coal(a)
    let r = Set(pids.filter { $0 != a && responsible($0) == a })
    let c = Set(pids.filter { $0 != a && coal($0) == ca })
    let p = Set(pids.filter { $0 != a && descends($0, from: a) })
    print("\(name0) (pid \(a)): R=\(r.count) C=\(c.count) P=\(p.count)  R∩C=\(r.intersection(c).count)")
    let diff = r.symmetricDifference(c).union(p.subtracting(r))
    for d in diff.sorted().prefix(8) { print("   \(r.contains(d) ? "R" : "-")\(c.contains(d) ? "C" : "-")\(p.contains(d) ? "P" : "-") \(d) \(name(d))") }
}
