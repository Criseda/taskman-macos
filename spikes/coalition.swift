// SPDX-License-Identifier: GPL-3.0-only
// Spike 1b: unprivileged alternatives for other users' processes: kinfo_proc, coalitions.
import Darwin
import Foundation

// libproc private: int proc_listcoalitions(int flavor, int coaltype, void *buffer, int buffersize);
@_silgen_name("proc_listcoalitions")
func proc_listcoalitions(_ flavor: Int32, _ coaltype: Int32, _ buffer: UnsafeMutableRawPointer?, _ size: Int32) -> Int32
// libsyscall: int coalition_info_resource_usage(uint64_t cid, struct coalition_resource_usage *cru, size_t sz);
@_silgen_name("coalition_info_resource_usage")
func coalition_info_resource_usage(_ cid: UInt64, _ buf: UnsafeMutableRawPointer, _ sz: Int) -> Int32

// kinfo_proc for pid 1
var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, 1]
var kp = kinfo_proc(); var sz = MemoryLayout<kinfo_proc>.size
sysctl(&mib, 4, &kp, &sz, nil, 0)
print("kinfo_proc pid1: pctcpu=\(kp.kp_proc.p_pctcpu) estcpu=\(kp.kp_proc.p_estcpu) rtime=\(kp.kp_proc.p_rtime.tv_sec)")

// LISTCOALITIONS_ALL_COALS = 1, COALITION_TYPE_RESOURCE = 0. struct procinfo_coalinfo { uint64 coalition_id; uint32 coalition_type; uint32 coalition_tasks; } = 16 bytes
let need = proc_listcoalitions(1, 0, nil, 0)
print("proc_listcoalitions size probe: \(need) errno=\(errno)")
if need > 0 {
    let buf = UnsafeMutableRawPointer.allocate(byteCount: Int(need) * 2, alignment: 8)
    let got = proc_listcoalitions(1, 0, buf, need * 2)
    let count = Int(got) / 16
    print("coalitions: \(count)")
    var ok = 0, fail = 0, firstErr: Int32 = 0
    // coalition_resource_usage is ~ 30 uint64 fields; over-allocate
    let cru = UnsafeMutableRawPointer.allocate(byteCount: 1024, alignment: 8)
    for i in 0..<count {
        let cid = buf.load(fromByteOffset: i * 16, as: UInt64.self)
        if coalition_info_resource_usage(cid, cru, 1024) == 0 { ok += 1 } else { fail += 1; if firstErr == 0 { firstErr = errno } }
    }
    print("coalition_info_resource_usage ok=\(ok) fail=\(fail) errno=\(firstErr)")
}
