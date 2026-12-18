// SPDX-License-Identifier: GPL-3.0-only
// Debug for CoalitionReader's startup check: print what it compares, from inside a fresh coalition.
import Foundation
@_silgen_name("coalition_info_resource_usage")
func coalition_info_resource_usage(_ cid: UInt64, _ buf: UnsafeMutableRawPointer, _ sz: Int) -> Int32
func coal(_ p: pid_t) -> UInt64? { var c = [UInt64](repeating: 0, count: 5); return proc_pidinfo(p, 20, 0, &c, 40) == 40 ? c[0] : nil }
func ru(_ p: pid_t) -> rusage_info_v6? { var r = rusage_info_v6(); let x = withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(p, RUSAGE_INFO_V6, $0) } }; return x == 0 ? r : nil }
let id = coal(getpid())!
var pids = [pid_t](repeating: 0, count: 8192); let n = Int(proc_listallpids(&pids, 32768))
var sum: UInt64 = 0
for p in pids.prefix(n) where p > 0 && coal(p) == id {
    let r = ru(p); sum += r?.ri_phys_footprint ?? 0
    var path = [CChar](repeating: 0, count: 4096); proc_pidpath(p, &path, 4096)
    print("member \(p) \(String(cString: path)) footprint=\(r.map { String($0.ri_phys_footprint) } ?? "unreadable")")
}
var w = [UInt64](repeating: 0, count: 64); _ = coalition_info_resource_usage(id, &w, 512)
let me = ru(getpid())!
print("coalition \(id): w40=\(w[40]) sum=\(sum) cpu w3=\(w[3]) own=\(me.ri_user_time + me.ri_system_time) read w6=\(w[6]) own=\(me.ri_diskio_bytesread) written w7=\(w[7]) own=\(me.ri_diskio_byteswritten)")
