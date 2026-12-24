// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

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
    public static let allSymbols: [(name: String, feature: String)] =
        [
            (responsibleSymbol, "grouping step 1: responsible pid"),
            (coalitionUsageSymbol, "coalition totals on Apps-tab rows"),
        ] + IOReport.symbols.map { ($0, "clock speed on the Performance page") }
        + AppEvents.symbols.map { ($0, "Not responding in the Status column") }
        + NetworkStatistics.symbols.map { ($0, "the Network columns") }

    /// True when `name` can be found in the loaded system libraries.
    public static func resolves(_ name: String) -> Bool {
        _ = (IOReport.library, AppEvents.library, NetworkStatistics.library)
        return dlsym(rtldDefault, name) != nil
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

    // MARK: Core speeds

    /// `libIOReport`, which `powermetrics` reads too. Without privileges it gives the time each core spent at each of its
    /// speeds. Loaded only when a speed is first asked for.
    enum IOReport {
        nonisolated(unsafe) fileprivate static let library = dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY)
        fileprivate static let symbols = [
            "IOReportCopyChannelsInGroup", "IOReportCreateSubscription", "IOReportCreateSamples",
            "IOReportChannelGetChannelName", "IOReportStateGetCount", "IOReportStateGetNameForIndex",
            "IOReportStateGetResidency",
        ]

        typealias CopyChannels =
            @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFMutableDictionary>?
        typealias Subscribe =
            @convention(c) (
                UnsafeRawPointer?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64,
                CFTypeRef?
            ) -> Unmanaged<CFTypeRef>?
        typealias CreateSamples =
            @convention(c) (CFTypeRef, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
        typealias ChannelName = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
        typealias StateCount = @convention(c) (CFDictionary) -> Int32
        typealias StateName = @convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?
        typealias StateResidency = @convention(c) (CFDictionary, Int32) -> Int64

        struct Functions {
            let copyChannels: CopyChannels
            let subscribe: Subscribe
            let createSamples: CreateSamples
            let channelName: ChannelName
            let stateCount: StateCount
            let stateName: StateName
            let stateResidency: StateResidency
        }

        /// Nil if macOS no longer has any one of them.
        static func functions() -> Functions? {
            guard library != nil, let copyChannels: CopyChannels = symbol(symbols[0]),
                let subscribe: Subscribe = symbol(symbols[1]), let createSamples: CreateSamples = symbol(symbols[2]),
                let channelName: ChannelName = symbol(symbols[3]), let stateCount: StateCount = symbol(symbols[4]),
                let stateName: StateName = symbol(symbols[5]), let residency: StateResidency = symbol(symbols[6])
            else { return nil }
            return Functions(
                copyChannels: copyChannels, subscribe: subscribe, createSamples: createSamples,
                channelName: channelName, stateCount: stateCount, stateName: stateName, stateResidency: residency)
        }
    }

    // MARK: Apps that do not respond

    /// What macOS asks before it shows the spinning cursor. Needs no privileges, but a login session. The process serial
    /// numbers it takes are deprecated, with nothing in their place.
    enum AppEvents {
        /// Loaded in the app already; for the tests and the bench, which have no windows.
        nonisolated(unsafe) fileprivate static let library = dlopen(
            "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY)
        fileprivate static let symbols = ["CGSMainConnectionID", "GetProcessForPID", "CGSEventIsAppUnresponsive"]

        /// `ProcessSerialNumber`.
        struct Serial {
            var high: UInt32 = 0
            var low: UInt32 = 0
        }
        fileprivate typealias Connection = @convention(c) () -> Int32
        fileprivate typealias SerialForPID = @convention(c) (pid_t, UnsafeMutableRawPointer) -> Int32
        fileprivate typealias IsUnresponsive = @convention(c) (Int32, UnsafeRawPointer) -> Bool

        struct Functions {
            fileprivate let connection: Connection
            fileprivate let serialForPID: SerialForPID
            fileprivate let isUnresponsive: IsUnresponsive

            /// Nil for a process that is not an app.
            func serial(of pid: pid_t) -> Serial? {
                var serial = Serial()
                return serialForPID(pid, &serial) == 0 ? serial : nil
            }

            func isUnresponsive(_ serial: Serial) -> Bool {
                withUnsafeBytes(of: serial) { isUnresponsive(connection(), $0.baseAddress!) }
            }
        }

        /// Nil if macOS no longer has any one of them.
        static func functions() -> Functions? {
            guard library != nil, let connection: Connection = symbol(symbols[0]),
                let serialForPID: SerialForPID = symbol(symbols[1]),
                let isUnresponsive: IsUnresponsive = symbol(symbols[2])
            else { return nil }
            return Functions(connection: connection, serialForPID: serialForPID, isUnresponsive: isUnresponsive)
        }
    }

    // MARK: Network use

    /// The framework behind `nettop` and Activity Monitor's Network tab. Without privileges it tells of the current user's
    /// connections. Loaded only when a Network column is first shown.
    enum NetworkStatistics {
        nonisolated(unsafe) fileprivate static let library = dlopen(
            "/System/Library/PrivateFrameworks/NetworkStatistics.framework/NetworkStatistics", RTLD_LAZY)
        fileprivate static let symbols = [
            "NStatManagerCreate", "NStatManagerDestroy", "NStatManagerAddAllTCPWithFilter",
            "NStatManagerAddAllUDPWithFilter",
            "NStatManagerQueryAllSources", "NStatSourceSetCountsBlock", "NStatSourceSetDescriptionBlock",
            "NStatSourceQueryDescription",
        ]

        typealias Manager = UnsafeMutableRawPointer
        typealias Source = UnsafeMutableRawPointer
        /// The block is called on the queue with each connection, and a value TaskMan does not use.
        typealias Create =
            @convention(c) (
                CFAllocator?, DispatchQueue, @escaping @convention(block) (Source?, UnsafeMutableRawPointer?) -> Void
            ) -> Manager?
        typealias WithManager = @convention(c) (Manager) -> Void
        /// The kernel's filter flags, and the events to be told of.
        typealias AddAll = @convention(c) (Manager, UInt64, UInt64) -> Void
        /// `NSTAT_FILTER_PROVIDER_NOZEROBYTES` in the kernel's `ntstat.h`: an answer leaves out connections that never
        /// carried a byte, about two thirds of them. The framework makes a dictionary of 43 values for each in it.
        static let withoutSilent: UInt64 = 0x40_0000
        typealias Query = @convention(c) (Manager, @escaping @convention(block) () -> Void) -> Void
        /// Counts and descriptions have most keys in common.
        typealias SetFactsBlock =
            @convention(c) (Source, @escaping @convention(block) (CFDictionary?) -> Void) -> Void
        typealias WithSource = @convention(c) (Source) -> Void

        // Keys of both. The framework exports constants with these values.
        nonisolated(unsafe) static let pidKey = "processID" as CFString
        nonisolated(unsafe) static let receivedKey = "rxBytes" as CFString
        nonisolated(unsafe) static let sentKey = "txBytes" as CFString
        nonisolated(unsafe) static let loopbackKey = "ifLoopback" as CFString
        nonisolated(unsafe) static let interfaceKey = "interface" as CFString
        /// The parts of the bytes that went over each kind of network.
        nonisolated(unsafe) static let networkKeys = ["Wired", "WiFi", "Cellular"].flatMap {
            ["rx\($0)Bytes" as CFString, "tx\($0)Bytes" as CFString]
        }

        /// False when the kernel tells only programs with Apple's own entitlement: a setting, off on macOS 27.3.
        static var isAllowed: Bool {
            var check: Int32 = 0
            var size = MemoryLayout<Int32>.size
            return sysctlbyname("net.statistics_privcheck", &check, &size, nil, 0) != 0 || check == 0
        }

        struct Functions: Sendable {
            let create: Create
            let destroy: WithManager
            let addAllTCP: AddAll
            let addAllUDP: AddAll
            let queryAll: Query
            let setCountsBlock: SetFactsBlock
            let setDescriptionBlock: SetFactsBlock
            let queryDescription: WithSource
        }

        /// Nil if macOS no longer has any one of them.
        static func functions() -> Functions? {
            guard library != nil, let create: Create = symbol(symbols[0]),
                let destroy: WithManager = symbol(symbols[1]), let addAllTCP: AddAll = symbol(symbols[2]),
                let addAllUDP: AddAll = symbol(symbols[3]), let queryAll: Query = symbol(symbols[4]),
                let setCountsBlock: SetFactsBlock = symbol(symbols[5]),
                let setDescriptionBlock: SetFactsBlock = symbol(symbols[6]),
                let queryDescription: WithSource = symbol(symbols[7])
            else { return nil }
            return Functions(
                create: create, destroy: destroy, addAllTCP: addAllTCP, addAllUDP: addAllUDP, queryAll: queryAll,
                setCountsBlock: setCountsBlock, setDescriptionBlock: setDescriptionBlock,
                queryDescription: queryDescription)
        }
    }

    // MARK: Lookup

    /// `RTLD_DEFAULT`: search every image loaded in the process.
    private static var rtldDefault: UnsafeMutableRawPointer? { UnsafeMutableRawPointer(bitPattern: -2) }

    private static func symbol<T>(_ name: String) -> T? {
        guard let p = dlsym(rtldDefault, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }
}
