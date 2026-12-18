// SPDX-License-Identifier: GPL-3.0-only
// Spike 1d: dump coalition_resource_usage words for a pid's resource coalition (layout probe).
import Foundation
@_silgen_name("coalition_info_resource_usage")
func coalition_info_resource_usage(_ cid: UInt64, _ buf: UnsafeMutableRawPointer, _ sz: Int) -> Int32
let pid = pid_t(CommandLine.arguments[1])!
var ids = [UInt64](repeating: 0, count: 5)
_ = proc_pidinfo(pid, 20, 0, &ids, 40)
var b = [UInt64](repeating: 0xDEAD_BEEF, count: 128)
_ = b.withUnsafeMutableBytes { coalition_info_resource_usage(ids[0], $0.baseAddress!, 1024) }
for (i, v) in b.enumerated() where v != 0xDEAD_BEEF && v != 0 { print(i, v, String(format: "%.1f MB", Double(v) / 1_048_576)) }
let end = b.firstIndex(of: 0xDEAD_BEEF) ?? 128
print("struct words written: \(end)")
