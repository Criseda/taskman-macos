// SPDX-License-Identifier: GPL-3.0-only
import Darwin

/// The figures under the CPU graph (SPEC 4.3).
public struct SystemCounts: Sendable, Equatable {
    public var processes: Int
    public var threads: Int

    /// The kernel's own totals, of every user: what `top` prints, for one call instead of one per process.
    static func read(host: host_t) -> SystemCounts? {
        var set: processor_set_name_t = 0
        guard processor_set_default(host, &set) == KERN_SUCCESS else { return nil }
        defer { mach_port_deallocate(mach_task_self_, set) }
        var info = processor_set_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<processor_set_load_info>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                processor_set_statistics(set, PROCESSOR_SET_LOAD_INFO, $0, &count)
            }
        }
        return r == KERN_SUCCESS ? SystemCounts(processes: Int(info.task_count), threads: Int(info.thread_count)) : nil
    }

    /// When the Mac started, in seconds since 1970, as `uptime` reads it: time asleep counts, as in Windows.
    static func bootTime() -> Int? {
        var time = timeval()
        var size = MemoryLayout<timeval>.size
        return sysctlbyname("kern.boottime", &time, &size, nil, 0) == 0 && time.tv_sec > 0 ? time.tv_sec : nil
    }
}
