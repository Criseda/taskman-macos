// SPDX-License-Identifier: GPL-3.0-only
import Darwin

/// Reads resource-coalition totals for the Apps tab's group rows.
///
/// The struct layout behind `PrivateAPI.coalitionUsageWords` is undocumented, so the reader checks it
/// once against numbers it can verify (this process's own) and turns itself off if they don't fit.
/// Not thread-safe; own it from one task.
public final class CoalitionReader {
    private var words = [UInt64](repeating: 0, count: PrivateAPI.CoalitionWord.count)

    /// False when the coalition call is missing or its layout failed the startup check; group rows then
    /// fall back to the sum of the member processes that can be read.
    public private(set) var isAvailable = false

    public init() {
        isAvailable = Self.layoutLooksRight(&words)
    }

    public func usage(of id: UInt64) -> CoalitionUsage? {
        guard isAvailable, PrivateAPI.coalitionUsageWords(id, into: &words) else { return nil }
        typealias W = PrivateAPI.CoalitionWord
        return CoalitionUsage(
            cpuTimeNanos: MachTime.nanos(fromTicks: words[W.cpuTime]),
            footprintBytes: words[W.footprint],
            diskBytesRead: words[W.bytesRead],
            diskBytesWritten: words[W.bytesWritten])
    }

    /// Checks the layout against our own coalition, whose members we can usually read one by one.
    /// If every member is readable (an app launched from Finder), the coalition's footprint must match
    /// the sum of the members' footprints. If some member belongs to another user (an app started from a
    /// terminal includes the root `login`), it must at least cover the readable ones and stay below
    /// physical memory. In both cases CPU and disk must cover (most of) this process's own.
    private static func layoutLooksRight(_ words: inout [UInt64]) -> Bool {
        guard let id = PrivateAPI.resourceCoalitionID(of: getpid()) else { return false }
        var memberFootprint: UInt64 = 0
        var allMembersReadable = true
        for pid in Self.allPids() where PrivateAPI.resourceCoalitionID(of: pid) == id {
            if let ru = Self.rusage(pid) { memberFootprint += ru.ri_phys_footprint } else { allMembersReadable = false }
        }
        guard let own = Self.rusage(getpid()), PrivateAPI.coalitionUsageWords(id, into: &words) else { return false }
        var memsize: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        sysctlbyname("hw.memsize", &memsize, &size, nil, 0)

        typealias W = PrivateAPI.CoalitionWord
        return Self.footprintFits(
            words[W.footprint], memberFootprint: memberFootprint, allMembersReadable: allMembersReadable,
            memsize: memsize)
            // The coalition's CPU total trails a live task's own counter by a few ms, so only half is required.
            && words[W.cpuTime] >= (own.ri_user_time + own.ri_system_time) / 2
            // …and at most every core busy since boot, so a large unrelated word fails too.
            && words[W.cpuTime] <= mach_continuous_time() * UInt64(max(sysconf(_SC_NPROCESSORS_ONLN), 1))
            && words[W.bytesRead] >= own.ri_diskio_bytesread
            && words[W.bytesWritten] >= own.ri_diskio_byteswritten
    }

    /// Whether the word read as the coalition's footprint fits the members' footprint. `footprint` comes from an
    /// undocumented layout and may be any value on a future macOS, so nothing here may overflow: a wrong layout
    /// must turn coalition totals off, not crash. `memberFootprint` is a sum of real footprints, far from overflow.
    static func footprintFits(
        _ footprint: UInt64, memberFootprint: UInt64, allMembersReadable: Bool, memsize: UInt64
    ) -> Bool {
        let slack = memberFootprint / 20 + (512 << 10)  // memory moves between the reads
        let low = memberFootprint > slack ? memberFootprint - slack : 0
        let high = allMembersReadable ? memberFootprint + slack : memsize
        return footprint >= low && footprint <= high
    }

    private static func rusage(_ pid: pid_t) -> rusage_info_v6? {
        var ru = rusage_info_v6()
        let r = withUnsafeMutablePointer(to: &ru) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
        }
        return r == 0 ? ru : nil
    }

    private static func allPids() -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 8192)
        let n = pids.withUnsafeMutableBufferPointer {
            proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.size))
        }
        return pids.prefix(Int(max(n, 0))).filter { $0 > 0 }
    }
}
