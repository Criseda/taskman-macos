// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import IOKit

/// Time the cores of one type have spent at each of their speeds, slowest first, added up over the cores. Idle time is
/// left out. The unit does not matter: only shares are used.
public typealias SpeedTimes = [CoreKind: [UInt64]]

/// The speeds each core type can run at, in MHz, slowest first, from the power manager's node in the I/O Registry.
struct ClockTables: Equatable {
    /// Of the chip's slower and faster cluster types.
    var lower: [Double]
    var upper: [Double]

    /// Eight bytes an entry: a little-endian frequency, then a voltage. M1 to M3 write hertz, later chips kilohertz.
    /// The size tells them apart: no core runs below 100 MHz or above 100 GHz.
    static func parse(_ data: Data) -> [Double] {
        let bytes = [UInt8](data)
        return stride(from: 0, to: bytes.count - bytes.count % 8, by: 8).map { i in
            let raw = (0..<4).reduce(0.0) { $0 + Double(bytes[i + $1]) * pow(256, Double($1)) }
            return raw >= 100_000_000 ? raw / 1_000_000 : raw / 1_000
        }
    }

    /// The tables have fixed names on M1 to M4. Later chips list their clusters in `acc-clusters`, eight bytes each: the
    /// table's number, then the cluster's type, higher for faster ones.
    init?(property: (String) -> Data?) {
        func table(_ number: Int) -> [Double]? { property("voltage-states\(number)-sram").map(Self.parse) }
        if let lower = table(1), let upper = table(5) {
            self.init(lower: lower, upper: upper)
            return
        }
        guard let bytes = property("acc-clusters").map({ [UInt8]($0) }) else { return nil }
        let clusters = stride(from: 0, to: bytes.count - bytes.count % 8, by: 8)
            .map { (number: Int(bytes[$0]), type: bytes[$0 + 1]) }.sorted { $0.type < $1.type }
        guard clusters.count >= 2, let lower = table(clusters[clusters.count - 2].number),
            let upper = table(clusters[clusters.count - 1].number)
        else { return nil }
        self.init(lower: lower, upper: upper)
    }

    init(lower: [Double], upper: [Double]) {
        self.lower = lower
        self.upper = upper
    }

    /// The table for one core type of a chip with these types. M6's performance cores share the super cores' cluster.
    func speeds(of kind: CoreKind, among kinds: [CoreKind]) -> [Double] {
        switch kind {
        case .super: upper
        case .efficiency: lower
        case .performance: kinds.contains(.super) && !kinds.contains(.efficiency) ? lower : upper
        }
    }

    static func read() -> ClockTables? { power { ClockTables(property: $0) } }

    /// What `body` finds in the power manager's nodes: the first answer that is not nil.
    static func power<Found>(_ body: ((String) -> Data?) -> Found?) -> Found? {
        var nodes: io_iterator_t = 0
        guard
            IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleARMIODevice"), &nodes)
                == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(nodes) }
        while case let node = IOIteratorNext(nodes), node != 0 {
            defer { IOObjectRelease(node) }
            var name = [CChar](repeating: 0, count: MemoryLayout<io_name_t>.size)
            guard IORegistryEntryGetName(node, &name) == KERN_SUCCESS else { continue }
            let text = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            guard text == "pmgr" || text == "pmgr-child" else { continue }
            let found = body { key in
                IORegistryEntryCreateCFProperty(node, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                    as? Data
            }
            if let found { return found }
        }
        return nil
    }
}

/// Reads how long the cores ran at each speed. Not thread-safe: `SystemSampler` owns it.
///
/// Checks itself: a core type whose number of speeds differs from its table's is left out, so a chip TaskMan does not
/// understand shows no speed rather than a wrong one. The speeds are the ones macOS asks for; a chip that slows itself
/// down against heat may run below them.
final class ClockReader {
    private let functions: PrivateAPI.IOReport.Functions
    private let subscription: CFTypeRef
    private let channels: CFMutableDictionary
    private let kinds: [CoreKind]
    /// In MHz, by core type.
    let speeds: [CoreKind: [Double]]

    init?(kinds: [CoreKind]) {
        guard !kinds.isEmpty, let functions = PrivateAPI.IOReport.functions(), let tables = ClockTables.read(),
            let all = functions.copyChannels(
                "CPU Stats" as CFString, "CPU Core Performance States" as CFString, 0, 0, 0)?
                .takeRetainedValue()
        else { return nil }
        var subscribed: Unmanaged<CFMutableDictionary>?
        guard let subscription = functions.subscribe(nil, all, &subscribed, 0, nil)?.takeRetainedValue(),
            let channels = subscribed?.takeRetainedValue()
        else { return nil }
        self.functions = functions
        self.subscription = subscription
        self.channels = channels
        self.kinds = kinds
        speeds = Dictionary(uniqueKeysWithValues: kinds.map { ($0, tables.speeds(of: $0, among: kinds)) })
    }

    func read() -> SpeedTimes {
        guard let sample = functions.createSamples(subscription, channels, nil)?.takeRetainedValue(),
            let list = (sample as NSDictionary)["IOReportChannels"] as? [CFDictionary]
        else { return [:] }
        var result: SpeedTimes = [:]
        var unknown = Set<CoreKind>()
        for channel in list {
            guard let name = functions.channelName(channel)?.takeUnretainedValue() as String?,
                let kind = Self.kind(channel: name, among: kinds)
            else { continue }
            let times = functions.activeTimes(channel)
            guard times.count == speeds[kind]?.count else {
                unknown.insert(kind)
                continue
            }
            result[kind] = result[kind].map { zip($0, times).map(+) } ?? times
        }
        return result.filter { !unknown.contains($0.key) }
    }

    /// "ECPU0", "PCPU3", "MCPU1", and on M6 "PACC0_MCPU2": the letter before "CPU".
    static func kind(channel: String, among kinds: [CoreKind]) -> CoreKind? {
        guard let cpu = channel.range(of: "CPU"), cpu.lowerBound > channel.startIndex else { return nil }
        return CoreKind.of(letter: channel[channel.index(before: cpu.lowerBound)], among: kinds)
    }

    /// The average speed in MHz of each core type while its cores were not idle. A type that was idle throughout, or
    /// was not read both times, is missing.
    static func averages(now: SpeedTimes, then: SpeedTimes, speeds: [CoreKind: [Double]]) -> [CoreKind: Double] {
        var result: [CoreKind: Double] = [:]
        for (kind, times) in now {
            result[kind] = average(now: times, then: then[kind], speeds: speeds[kind])
        }
        return result
    }

    static func average(now: [UInt64]?, then: [UInt64]?, speeds: [Double]?) -> Double? {
        guard let now, let then, let speeds, now.count == speeds.count, then.count == now.count else { return nil }
        let spent = zip(now, then).map { $0 >= $1 ? Double($0 - $1) : 0 }
        let total = spent.reduce(0, +)
        return total > 0 ? zip(spent, speeds).reduce(0) { $0 + $1.0 * $1.1 } / total : nil
    }
}

extension PrivateAPI.IOReport.Functions {
    /// The time a channel spent in each of its states, without those in which nothing runs.
    func activeTimes(_ channel: CFDictionary) -> [UInt64] {
        (0..<stateCount(channel)).compactMap { i in
            let state = stateName(channel, i)?.takeUnretainedValue() as String? ?? ""
            return ["IDLE", "DOWN", "OFF"].contains(state) ? nil : UInt64(max(0, stateResidency(channel, i)))
        }
    }
}
