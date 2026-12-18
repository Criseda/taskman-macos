// SPDX-License-Identifier: GPL-3.0-only
import Darwin

/// Converts Mach absolute-time ticks (CPU times from the kernel) to nanoseconds.
/// On Apple Silicon one tick is 125/3 ns; leaving times in ticks is a common bug.
enum MachTime {
    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return (UInt64(tb.numer), UInt64(tb.denom))
    }()

    static func nanos(fromTicks ticks: UInt64) -> UInt64 {
        let (numer, denom) = timebase
        if numer == denom { return ticks }
        // Split to avoid overflow of ticks * numer, and saturate: coalition words come from an undocumented layout.
        let (whole, overflow) = (ticks / denom).multipliedReportingOverflow(by: numer)
        let (sum, overflow2) = whole.addingReportingOverflow(ticks % denom * numer / denom)
        return overflow || overflow2 ? .max : sum
    }
}
