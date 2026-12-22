// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The Performance page's resources, in Windows' order (SPEC 4.3).
public enum PerformanceResource: String, CaseIterable, Sendable, Identifiable {
    case cpu, memory, disk, network

    public var id: Self { self }

    public var title: String {
        switch self {
        case .cpu: "CPU"
        case .memory: "Memory"
        case .disk: "Disk"
        case .network: "Network"
        }
    }
}

/// One figure under a graph.
public struct PerformanceFigure: Sendable, Equatable, Identifiable {
    public var label: String
    public var value: String
    public var id: String { label }

    public init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }
}

/// The text of the Performance page's figures. "—" stands for a number that could not be read.
public enum PerformanceFigures {
    private static let unknown = ProcessFormat.unavailable

    /// The current value, in the list beside the graph.
    public static func summary(_ resource: PerformanceResource, _ s: Snapshot) -> String {
        switch resource {
        case .cpu: percent(s.systemRates?.totalCPUPercent)
        case .memory:
            s.system.memory.map {
                "\(gigabytes($0.usedBytes)) of \(gigabytes($0.totalBytes)) (\(percent($0.usedPercent)))"
            }
                ?? unknown
        case .disk:
            "R \(rate(s.systemRates?.diskReadBytesPerSecond))\nW \(rate(s.systemRates?.diskWriteBytesPerSecond))"
        case .network:
            "S \(rate(s.systemRates?.networkSentBytesPerSecond))\nR \(rate(s.systemRates?.networkReceivedBytesPerSecond))"
        }
    }

    /// The figures below the graph. `now` is in seconds since 1970, as the boot time is.
    public static func figures(_ resource: PerformanceResource, _ s: Snapshot, now: Int) -> [PerformanceFigure] {
        let system = s.system
        let rates = s.systemRates
        switch resource {
        case .cpu:
            return [
                .init("Utilisation", percent(rates?.totalCPUPercent)),
                .init("Processes", system.counts.map { $0.processes.formatted() } ?? unknown),
                .init("Threads", system.counts.map { $0.threads.formatted() } ?? unknown),
                .init("Up time", system.bootTime.map { uptime(seconds: now - $0) } ?? unknown),
            ]
        case .memory:
            func part(_ value: (MemorySample) -> UInt64) -> String {
                system.memory.map { ProcessFormat.memory(value($0)) } ?? unknown
            }
            return [
                .init("Used", part(\.usedBytes)),
                .init("App", part(\.appBytes)),
                .init("Wired", part(\.wiredBytes)),
                .init("Compressed", part(\.compressedBytes)),
                .init("Cached", part(\.cachedBytes)),
                .init("Swap used", system.memory?.swapUsedBytes.map(ProcessFormat.memory) ?? unknown),
            ]
        case .disk:
            return [
                .init("Read", rate(rates?.diskReadBytesPerSecond)),
                .init("Write", rate(rates?.diskWriteBytesPerSecond)),
            ]
        case .network:
            return [
                .init("Send", rate(rates?.networkSentBytesPerSecond)),
                .init("Receive", rate(rates?.networkReceivedBytesPerSecond)),
            ]
        }
    }

    public static func percent(_ value: Double?) -> String { value.map { String(format: "%.0f%%", $0) } ?? unknown }

    /// "3:07:42:09": days, hours, minutes and seconds, as Windows writes it.
    public static func uptime(seconds: Int) -> String {
        let s = max(0, seconds)
        return String(format: "%d:%02d:%02d:%02d", s / 86_400, s / 3_600 % 24, s / 60 % 60, s % 60)
    }

    private static func rate(_ value: Double?) -> String { value.map(ProcessFormat.rate) ?? unknown }

    private static func gigabytes(_ bytes: UInt64) -> String {
        let value = Double(bytes) / 1_073_741_824
        return String(format: value == value.rounded() ? "%.0f GB" : "%.1f GB", value)
    }
}
