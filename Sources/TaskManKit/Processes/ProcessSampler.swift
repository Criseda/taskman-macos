// SPDX-License-Identifier: GPL-3.0-only
import Darwin

/// Reads every process in one pass.
///
/// What does not change while a process lives (user, parent, name, path, coalition, responsible pid) is read
/// once and cached by pid. Per pass, only the current user's processes cost a call, `proc_pid_rusage`, whose
/// start time also tells a reused pid from the process that had it before. Other users' processes cost nothing
/// per pass: a pid listed in two passes a second apart is the same process, since macOS hands out pids in turn
/// and comes back to one only after about 100,000 new processes. Every pass also re-reads a tenth of the cache,
/// so a process that calls exec, or moves to a new parent when its own exits, is seen within 10 passes.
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
        /// From `proc_pid_rusage`, for the current user's processes: a different start time means a reused pid.
        var startTime: UInt64?
        // Read when first asked for, and again every `detailsPeriod` passes: `exec` changes them, and can keep the name.
        var commandLine: String?
        var isTranslated: Bool?
    }

    /// Re-reads each cached process every `recheckPeriod` passes (see the type's comment).
    static let recheckPeriod: UInt32 = 10
    /// Once a minute at Normal, a multiple of `recheckPeriod`. At every recheck, reading command lines and kinds again added
    /// 1.6 ms to a pass (2026-12-24, 504 processes).
    static let detailsPeriod: UInt32 = 60

    private var pidBuffer: [pid_t] = []
    private var pidCount = 0
    private var cache: [pid_t: StaticInfo] = [:]
    private let currentUID = getuid()
    private var pass: UInt32 = 0
    private let responsiveness = AppResponsiveness()
    /// Made when a column first shows them.
    private var gpuTime: GPUTime?
    private var connectionBytes: ConnectionBytes?

    public init() {}

    /// Between streams of snapshots nothing may run, and following connections costs time for each one.
    func stopFollowingConnections() {
        connectionBytes = nil
    }

    /// Drops what is known about every pid. Call after a gap in sampling: pids freed during the gap may
    /// have been reused by processes that happen to share uid, parent and name with the old ones.
    func forgetProcesses() {
        cache.removeAll(keepingCapacity: true)
    }

    /// Reads every process.
    /// - details: what to read beyond the numbers every list shows.
    /// - apps: the apps with a Dock icon, the ones that can be "not responding".
    public func sample(details: ProcessDetails = .threadCounts, apps: Set<pid_t> = []) -> [ProcessSample] {
        let threadCounts = details.contains(.threadCounts)
        let awake = details.contains(.sleepPrevention) ? SleepPrevention.pids() : nil
        let hung = details.contains(.state) ? responsiveness.notResponding(among: apps) : []
        if !details.contains(.network) {
            connectionBytes = nil
        } else if connectionBytes == nil {
            connectionBytes = ConnectionBytes()
        }
        // Answered while the processes are read.
        connectionBytes?.ask()
        listPids()
        pass &+= 1
        var out: [ProcessSample] = []
        out.reserveCapacity(pidCount)
        var seen = Set<pid_t>(minimumCapacity: pidCount)

        // pid 0 is kernel_task: a row of its own (as in Activity Monitor), and a member of launchd's coalition.
        for pid in pidBuffer[..<pidCount] where pid >= 0 {
            let recheck = (UInt32(bitPattern: pid) &+ pass) % Self.recheckPeriod == 0
            guard var info = (recheck ? nil : cache[pid]) ?? staticInfo(pid) else { continue }
            var usage: ProcessUsage?
            if info.uid == currentUID {
                usage = readUsage(pid, threadCounts: threadCounts)
                if usage == nil || (info.startTime != nil && info.startTime != usage?.startTime) {
                    // Exited, or its pid was reused: read it again, as a new process if it is one.
                    if usage != nil { cache[pid] = nil }
                    guard let fresh = staticInfo(pid) else { continue }
                    info = fresh
                    if usage == nil, info.uid == currentUID { usage = readUsage(pid, threadCounts: threadCounts) }
                }
                if let start = usage?.startTime, info.startTime != start, info.uid == currentUID {
                    info.startTime = start
                    cache[pid] = info
                }
            }
            if details.contains(.commandLine), info.uid == currentUID, info.commandLine == nil {
                info.commandLine = CommandLines.read(pid)
                cache[pid] = info
            }
            if details.contains(.translation), info.isTranslated == nil {
                info.isTranslated = Self.isTranslated(pid)
                cache[pid] = info
            }
            seen.insert(pid)
            var sample = ProcessSample(
                pid: pid, ppid: info.ppid, uid: info.uid, name: info.name, path: info.path,
                coalitionID: info.coalitionID, responsiblePID: info.responsiblePID,
                usage: info.uid == currentUID ? usage : nil)
            if details.contains(.state) {
                sample.state = Self.state(pid)
                // An app that is stopped cannot respond either: "Suspended" says why.
                if sample.state == .running, hung.contains(pid) { sample.state = .notResponding }
            }
            if details.contains(.commandLine) { sample.commandLine = info.commandLine }
            if details.contains(.translation) { sample.isTranslated = info.isTranslated }
            sample.preventsSleep = awake?.contains(pid)
            out.append(sample)
        }
        if cache.count > seen.count { cache = cache.filter { seen.contains($0.key) } }
        if details.contains(.gpu) { addGPU(to: &out, alive: seen) } else { gpuTime = nil }
        if details.contains(.network) { addNetwork(to: &out, alive: seen) }
        return out
    }

    private func addGPU(to samples: inout [ProcessSample], alive: Set<pid_t>) {
        if gpuTime == nil { gpuTime = GPUTime() }
        var cpuNanos: [pid_t: UInt64] = [:]
        cpuNanos.reserveCapacity(samples.count)
        for sample in samples { cpuNanos[sample.pid] = sample.usage?.cpuTimeNanos }
        let nanos = gpuTime?.read(alive: alive, cpuNanos: cpuNanos)
        for i in samples.indices {
            if let nanos { samples[i].gpuNanos = nanos[samples[i].pid] ?? 0 } else { samples[i].gpu = .unavailable }
        }
    }

    /// macOS tells only of the current user's connections.
    private func addNetwork(to samples: inout [ProcessSample], alive: Set<pid_t>) {
        let bytes = connectionBytes?.read(alive: alive)
        for i in samples.indices {
            if let bytes, samples[i].uid == currentUID {
                samples[i].networkBytes = bytes[samples[i].pid] ?? 0
            } else {
                samples[i].network = .unavailable
            }
        }
    }

    /// `process` with everything that only some columns show (`ProcessDetails`), read now, for the inspector. Nil when it has
    /// exited.
    func inspect(_ process: ProcessSample, isApp: Bool) -> ProcessSample? {
        let pid = process.pid
        guard let state = Self.state(pid) else { return nil }
        var sample = process
        if let usage = process.usage {
            // A different start time means a reused pid.
            guard let now = readUsage(pid, threadCounts: true), now.startTime == usage.startTime else { return nil }
            sample.usage?.threadCount = now.threadCount
            sample.commandLine = CommandLines.read(pid)
        }
        let isHung = state == .running && isApp && responsiveness.isNotResponding(pid)
        sample.state = isHung ? .notResponding : state
        sample.isTranslated = Self.isTranslated(pid)
        sample.preventsSleep = SleepPrevention.pids().contains(pid)
        return sample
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

    /// Nil when it has exited.
    private static func state(_ pid: pid_t) -> ProcessState? {
        var info = proc_bsdshortinfo()
        guard
            proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdshortinfo>.size)) > 0
        else { return nil }
        return info.pbsi_status == UInt32(SSTOP) ? .suspended : .running
    }

    /// From the flags `ps` shows; for processes of every user.
    static func isTranslated(_ pid: pid_t) -> Bool? {
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_proc.p_flag & P_TRANSLATED != 0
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
            // Reads that failed once are retried at each recheck, so a row does not keep a cut-down name or miss
            // its coalition.
            var changed = false
            // `exec` can keep all of the above.
            if (UInt32(bitPattern: pid) &+ pass) % Self.detailsPeriod == 0,
                cached.commandLine != nil || cached.isTranslated != nil
            {
                cached.commandLine = nil
                cached.isTranslated = nil
                changed = true
            }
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

    /// Version 2 is the newest with nothing TaskMan does not use. From version 4 the kernel also reads the
    /// process's instruction and cycle counters: 5.5 ms instead of 3.4 ms for 620 processes, at one pass a second.
    private func readUsage(_ pid: pid_t, threadCounts: Bool) -> ProcessUsage? {
        var ru = rusage_info_v2()
        let r = withUnsafeMutablePointer(to: &ru) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        guard r == 0 else { return nil }
        return ProcessUsage(
            cpuTimeNanos: MachTime.nanos(fromTicks: ru.ri_user_time + ru.ri_system_time),
            footprintBytes: ru.ri_phys_footprint,
            diskBytesRead: ru.ri_diskio_bytesread,
            diskBytesWritten: ru.ri_diskio_byteswritten,
            threadCount: threadCounts ? threadCount(pid) : nil,
            startTime: ru.ri_proc_start_abstime)
    }

    private var threadIDs = [UInt64](repeating: 0, count: 1024)

    /// Counts the thread ids the kernel lists: 1.7 ms for 620 processes, against 2.8 ms for `PROC_PIDTASKINFO`,
    /// which also adds up every thread's times. A process with more threads than the buffer holds is counted
    /// with `PROC_PIDTASKINFO`.
    private func threadCount(_ pid: pid_t) -> Int32? {
        let bytes = threadIDs.withUnsafeMutableBytes {
            proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, $0.baseAddress, Int32($0.count))
        }
        let count = Int(bytes) / MemoryLayout<UInt64>.size
        if bytes > 0 && count < threadIDs.count { return Int32(count) }
        var ti = proc_taskinfo()
        return proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, Int32(MemoryLayout<proc_taskinfo>.size)) > 0
            ? ti.pti_threadnum : nil
    }
}
