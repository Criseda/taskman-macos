// SPDX-License-Identifier: GPL-3.0-only
import Darwin

/// Reads every process in one pass.
///
/// Processes of the current user get full numbers. Processes of other users (root, `_windowserver`, …)
/// get identity only: macOS refuses per-process numbers without the admin helper planned for v1.1.
/// Their usage is nil, and the Processes tab shows "—". Group totals for the Apps tab come from
/// `CoalitionReader` instead.
///
/// Not thread-safe: `Sampler` owns it.
public final class ProcessSampler {
    /// What does not change while a process lives. Read once per process, not once per pass.
    private struct StaticInfo {
        var uid: uid_t
        var ppid: pid_t
        /// The kernel's 16-byte process name. It changes on exec, so it tells a cached entry is stale.
        var comm: Comm
        var name: String
        var path: String?
        var coalitionID: UInt64?
        var responsiblePID: pid_t?
    }

    private var pidBuffer: [pid_t] = []
    private var pidCount = 0
    private var cache: [pid_t: StaticInfo] = [:]
    private let currentUID = getuid()

    public init() {}

    /// Drops what is known about every pid. Call after a gap in sampling: pids freed during the gap may
    /// have been reused by processes that happen to share uid, parent and name with the old ones.
    func forgetProcesses() {
        cache.removeAll(keepingCapacity: true)
    }

    public func sample() -> [ProcessSample] {
        listPids()
        var out: [ProcessSample] = []
        out.reserveCapacity(pidCount)
        var seen = Set<pid_t>(minimumCapacity: pidCount)

        // pid 0 is kernel_task: a row of its own (as in Activity Monitor), and a member of launchd's coalition.
        for pid in pidBuffer[..<pidCount] where pid >= 0 {
            guard let info = staticInfo(pid) else { continue }
            seen.insert(pid)
            out.append(
                ProcessSample(
                    pid: pid, ppid: info.ppid, uid: info.uid, name: info.name, path: info.path,
                    coalitionID: info.coalitionID, responsiblePID: info.responsiblePID,
                    usage: info.uid == currentUID ? readUsage(pid) : nil))
        }
        if cache.count > seen.count { cache = cache.filter { seen.contains($0.key) } }
        return out
    }

    /// Fills `pidBuffer` with the current pids. Sized with headroom so one call is usually enough.
    private func listPids() {
        while true {
            if pidBuffer.count < 2048 { pidBuffer = [pid_t](repeating: 0, count: 2048) }
            let capacity = pidBuffer.count
            let n = Int(
                pidBuffer.withUnsafeMutableBufferPointer {
                    proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.size))
                })
            if n < capacity {
                pidCount = max(n, 0)
                return
            }
            pidBuffer = [pid_t](repeating: 0, count: capacity * 2)
        }
    }

    private func staticInfo(_ pid: pid_t) -> StaticInfo? {
        var sbi = proc_bsdshortinfo()
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &sbi, Int32(MemoryLayout<proc_bsdshortinfo>.size)) > 0 else {
            return nil
        }
        let comm = Comm(sbi.pbsi_comm)
        // A changed uid, parent or name means the pid was reused, or the process called exec.
        if var cached = cache[pid], cached.uid == sbi.pbsi_uid, cached.ppid == pid_t(sbi.pbsi_ppid),
            cached.comm == comm
        {
            // Reads that failed once are retried, so a row does not keep a cut-down name or miss its coalition.
            // On the reference machine only kernel_task has no path, so this costs one failed call per tick.
            var changed = false
            if cached.path == nil, let path = Self.path(pid) {
                cached.path = path
                cached.name = Self.name(path: path, comm: sbi.pbsi_comm)
                changed = true
            }
            if cached.coalitionID == nil, let id = PrivateAPI.resourceCoalitionID(of: pid) {
                cached.coalitionID = id
                changed = true
            }
            if cached.responsiblePID == nil, cached.uid == currentUID, let r = PrivateAPI.responsiblePID(for: pid) {
                cached.responsiblePID = r
                changed = true
            }
            if changed { cache[pid] = cached }
            return cached
        }
        let path = Self.path(pid)
        let info = StaticInfo(
            uid: sbi.pbsi_uid, ppid: pid_t(sbi.pbsi_ppid), comm: comm, name: Self.name(path: path, comm: sbi.pbsi_comm),
            path: path,
            coalitionID: PrivateAPI.resourceCoalitionID(of: pid),
            responsiblePID: sbi.pbsi_uid == currentUID ? PrivateAPI.responsiblePID(for: pid) : nil)
        cache[pid] = info
        return info
    }

    /// The executable's file name, or the kernel's name (cut to 16 bytes) when there is no path.
    private static func name(path: String?, comm: Comm.Raw) -> String {
        path?.split(separator: "/").last.map(String.init)
            ?? withUnsafeBytes(of: comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// `pbsi_comm`'s 16 bytes, comparable.
    struct Comm: Equatable {
        typealias Raw = (
            CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
            CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar
        )
        var low: UInt64
        var high: UInt64

        init(_ raw: Raw) {
            (low, high) = withUnsafeBytes(of: raw) {
                (
                    $0.loadUnaligned(fromByteOffset: 0, as: UInt64.self),
                    $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self)
                )
            }
        }
    }

    private static func path(_ pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        let n = buffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        return n > 0 ? String(decoding: buffer.prefix(Int(n)), as: UTF8.self) : nil
    }

    private func readUsage(_ pid: pid_t) -> ProcessUsage? {
        var ru = rusage_info_v6()
        let r = withUnsafeMutablePointer(to: &ru) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
        }
        guard r == 0 else { return nil }
        var ti = proc_taskinfo()
        let threads =
            proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, Int32(MemoryLayout<proc_taskinfo>.size)) > 0
            ? ti.pti_threadnum : nil
        return ProcessUsage(
            cpuTimeNanos: MachTime.nanos(fromTicks: ru.ri_user_time + ru.ri_system_time),
            footprintBytes: ru.ri_phys_footprint,
            diskBytesRead: ru.ri_diskio_bytesread,
            diskBytesWritten: ru.ri_diskio_byteswritten,
            threadCount: threads,
            startTime: ru.ri_proc_start_abstime)
    }
}
