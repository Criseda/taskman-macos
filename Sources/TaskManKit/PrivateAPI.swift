// SPDX-License-Identifier: GPL-3.0-only
import Darwin

/// Every macOS call TaskMan uses that is not in the public SDK, in one place so it is easy to audit.
///
/// TaskMan ships outside the Mac App Store, so these are allowed. Each function is looked up at run time
/// with `dlsym` and cast to a `@convention(c)` type (never `@_silgen_name`), so a macOS release that
/// removes one turns off only the feature it backs instead of stopping the app from launching.
/// Layouts below were found by probing on macOS 26/27, arm64 (docs/spikes.md).
public enum PrivateAPI {
    private static let responsibleSymbol = "responsibility_get_pid_responsible_for_pid"
    private static let coalitionUsageSymbol = "coalition_info_resource_usage"

    /// Every symbol looked up below, with the feature that is lost without it. `PrivateAPITests` checks
    /// that all of them resolve; add each new symbol here.
    public static let allSymbols: [(name: String, feature: String)] = [
        (responsibleSymbol, "grouping step 1: responsible pid"),
        (coalitionUsageSymbol, "coalition totals on Apps-tab rows"),
    ]

    /// True when `name` can be found in the loaded system libraries.
    public static func resolves(_ name: String) -> Bool {
        dlsym(rtldDefault, name) != nil
    }

    // MARK: Responsibility

    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
    private static let responsibleFn: ResponsibleFn? = symbol(responsibleSymbol)

    /// The pid macOS holds responsible for `pid`: the app, for its helpers and XPC services.
    /// Returns nil for processes of other users (macOS refuses) or when the call is unavailable.
    public static func responsiblePID(for pid: pid_t) -> pid_t? {
        guard let fn = responsibleFn else { return nil }
        let r = fn(pid)
        return r > 0 ? r : nil
    }

    // MARK: Coalitions

    /// `proc_pidinfo` flavor returning a pid's coalition ids (`PROC_PIDCOALITIONINFO`).
    /// Works for every pid without privileges. Reply: `uint64_t coalition_id[2]` then 3 reserved words.
    private static let procPidCoalitionInfo: Int32 = 20
    private static let coalitionTypeResource = 0

    /// The id of the resource coalition `pid` belongs to (its app, or its launchd job). Fixed for the
    /// lifetime of the process.
    public static func resourceCoalitionID(of pid: pid_t) -> UInt64? {
        var reply: (UInt64, UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0, 0)
        let size = Int32(MemoryLayout.size(ofValue: reply))
        guard proc_pidinfo(pid, procPidCoalitionInfo, 0, &reply, size) == size else { return nil }
        let id = coalitionTypeResource == 0 ? reply.0 : reply.1
        return id == 0 ? nil : id
    }

    private typealias CoalitionUsageFn = @convention(c) (UInt64, UnsafeMutableRawPointer?, Int) -> Int32
    private static let coalitionUsageFn: CoalitionUsageFn? = symbol(coalitionUsageSymbol)

    /// Word offsets into `struct coalition_resource_usage`, which the SDK does not declare.
    public enum CoalitionWord {
        /// CPU time of every task that has been in the coalition, in Mach ticks.
        public static let cpuTime = 3
        public static let bytesRead = 6
        public static let bytesWritten = 7
        /// Current physical footprint of the live tasks, in bytes.
        public static let footprint = 40
        /// Number of words to read; the kernel fills 50 on macOS 27.
        public static let count = 64
    }

    /// Reads the raw usage words of a coalition into `words` (at least `CoalitionWord.count` long).
    /// Works for every coalition without privileges.
    public static func coalitionUsageWords(_ id: UInt64, into words: inout [UInt64]) -> Bool {
        guard let fn = coalitionUsageFn, words.count >= CoalitionWord.count else { return false }
        return words.withUnsafeMutableBytes { fn(id, $0.baseAddress, $0.count) } == 0
    }

    // MARK: Lookup

    /// `RTLD_DEFAULT`: search every image loaded in the process.
    private static var rtldDefault: UnsafeMutableRawPointer? { UnsafeMutableRawPointer(bitPattern: -2) }

    private static func symbol<T>(_ name: String) -> T? {
        guard let p = dlsym(rtldDefault, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }
}
