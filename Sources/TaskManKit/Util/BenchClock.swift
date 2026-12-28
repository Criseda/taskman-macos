// SPDX-License-Identifier: GPL-3.0-only
import Darwin

/// Times for the bench harness (P6, P7), in nanoseconds of `mach_continuous_time`: the clock signposts use, shared
/// by every process, so times taken in the app and in `taskman-bench` can be subtracted (docs/benchmarks.md).
public enum BenchClock {
    public static func now() -> UInt64 { MachTime.nanos(fromTicks: mach_continuous_time()) }

    /// When this process, or another of the same user, was created, on the same clock: the start of P6. The kernel records the start in
    /// `mach_absolute_time`, which stops during sleep; shifting it by the two clocks' current gap gives the
    /// continuous time.
    public static func processStart(_ pid: pid_t = getpid()) -> UInt64? {
        var ru = rusage_info_v6()
        let r = withUnsafeMutablePointer(to: &ru) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
        }
        guard r == 0 else { return nil }
        let continuous = mach_continuous_time()
        let absolute = mach_absolute_time()
        guard absolute >= ru.ri_proc_start_abstime else { return nil }
        return MachTime.nanos(fromTicks: continuous - (absolute - ru.ri_proc_start_abstime))
    }
}
