// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// One entry of the Performance page's list, in Windows' order (SPEC 4.3): the processor, the memory, then each disk,
/// each connected network interface and the graphics processor.
public enum PerformanceResource: Hashable, Sendable, Identifiable {
    case cpu, memory
    /// By `SystemSample.disks`' key, which is new each time a disk is plugged in.
    case disk(UInt64)
    /// By BSD name.
    case network(String)
    case gpu

    public var id: Self { self }

    /// Those the Mac has now. A card reader without a card, an adapter without a cable, and a GPU that does not report its
    /// use are left out.
    public static func all(in system: SystemSample?) -> [PerformanceResource] {
        guard let system else { return [.cpu, .memory] }
        let disks = system.diskInfo.sorted { $0.value.number < $1.value.number }.map(\.key)
        let interfaces = system.interfaces.filter { name, counters in
            counters.linkSpeed > 0 || system.addresses[name]?.ipv4.isEmpty == false
        }.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return [.cpu, .memory] + disks.map(Self.disk) + interfaces.map(Self.network)
            + (system.gpu == nil ? [] : [.gpu])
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

/// What the chip is: its core types side by side, or the GPU's one column, which has no heading.
public struct CoreTable: Sendable, Equatable {
    public struct Row: Sendable, Equatable, Identifiable {
        public var label: String
        /// One for each type.
        public var values: [String]
        public var id: String { label }
    }

    /// "Performance", "Efficiency". Empty for a single column.
    public var types: [String]
    public var rows: [Row]
}

extension MemoryPressure {
    public var title: String {
        switch self {
        case .normal: "Normal"
        case .warning: "Warning"
        case .critical: "Critical"
        }
    }
}

/// The text of the Performance page's figures. "—" stands for a number that could not be read.
public enum PerformanceFigures {
    private static let unknown = ProcessFormat.unavailable

    /// "CPU", "Memory", "Disk 0 (Macintosh HD)". A network interface goes by `networkName`, what System Settings calls it.
    /// - inList: the short form, for the list, where the line below names the volume.
    public static func title(
        _ resource: PerformanceResource, _ s: Snapshot?, networkName: String? = nil, inList: Bool = false
    ) -> String {
        switch resource {
        case .cpu: return "CPU"
        case .memory: return "Memory"
        case .disk(let id):
            guard let disk = s?.system.diskInfo[id] else { return "Disk" }
            return "Disk \(disk.number)" + (inList ? "" : disk.volumes.first.map { " (\($0))" } ?? "")
        case .network(let interface): return networkName ?? interface
        case .gpu: return "GPU"
        }
    }

    /// What the hardware is, at the top right as in Windows: "Apple M3 Pro", "18 GB", the disk's model, "en0".
    public static func hardware(_ resource: PerformanceResource, _ s: Snapshot) -> String? {
        switch resource {
        case .cpu: s.system.cpu?.name
        case .memory: s.system.memory.map { gigabytes($0.totalBytes) }
        case .disk(let id): s.system.diskInfo[id]?.model
        case .network(let interface): interface
        case .gpu: s.system.gpu?.name
        }
    }

    /// The lines under the name in the list beside the graph.
    public static func summary(_ resource: PerformanceResource, _ s: Snapshot) -> [String] {
        switch resource {
        case .cpu: return [percent(s.systemRates?.totalCPUPercent)]
        case .memory:
            guard let memory = s.system.memory else { return [unknown] }
            return ["\(gigabytes(memory.usedBytes)) of \(gigabytes(memory.totalBytes))", percent(memory.usedPercent)]
        case .disk(let id):
            let rates = s.systemRates?.disks[id]
            let disk = s.system.diskInfo[id]
            return [
                [disk?.volumes.first, disk?.type].compactMap { $0 }.joined(separator: " · "),
                "R \(rate(rates?.readBytesPerSecond))  W \(rate(rates?.writeBytesPerSecond))",
            ]
        case .network(let interface):
            let rates = s.systemRates?.interfaces[interface]
            return ["S \(rate(rates?.sentBytesPerSecond))  R \(rate(rates?.receivedBytesPerSecond))"]
        case .gpu: return [percent(s.system.gpu?.percent)]
        }
    }

    /// The figures below the graph. `now` is in seconds since 1970, as the boot time is.
    public static func figures(_ resource: PerformanceResource, _ s: Snapshot, now: Int) -> [PerformanceFigure] {
        let system = s.system
        switch resource {
        case .cpu:
            return [.init("Utilisation", percent(s.systemRates?.totalCPUPercent))] + speeds(s) + [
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
        case .disk(let id):
            let rates = s.systemRates?.disks[id]
            let disk = system.diskInfo[id]
            var figures: [PerformanceFigure] = [
                .init("Read", rate(rates?.readBytesPerSecond)),
                .init("Write", rate(rates?.writeBytesPerSecond)),
                .init(
                    "Average response time",
                    rates?.responseMilliseconds.map { String(format: $0 < 10 ? "%.2f ms" : "%.0f ms", $0) } ?? unknown),
                .init("Type", disk?.type ?? unknown),
                .init("Capacity", disk.map { diskSize($0.capacityBytes) } ?? unknown),
                .init("Available", disk?.availableBytes.map(diskSize) ?? unknown),
            ]
            if let volumes = disk?.volumes, volumes.count > 1 {
                figures.append(.init("Volumes", volumes.joined(separator: ", ")))
            }
            return figures
        case .network(let interface):
            let rates = s.systemRates?.interfaces[interface]
            let speed = system.interfaces[interface]?.linkSpeed ?? 0
            let addresses = system.addresses[interface]
            return [
                .init("Send", rate(rates?.sentBytesPerSecond)),
                .init("Receive", rate(rates?.receivedBytesPerSecond)),
                .init("Link speed", speed > 0 ? linkSpeed(speed) : unknown),
                .init("IPv4 address", list(addresses?.ipv4)),
                .init("IPv6 address", list(addresses?.ipv6)),
            ]
        case .gpu:
            let gpu = system.gpu
            var figures: [PerformanceFigure] = [.init("Utilisation", percent(gpu?.percent))]
            if let graphics = gpu?.graphicsPercent { figures.append(.init("Graphics", percent(graphics))) }
            if gpu?.speedTimes != nil {
                figures.append(.init("Speed", s.systemRates?.gpuMegahertz.map(gigahertz) ?? "Idle"))
            }
            figures.append(.init("Memory in use", gpu?.memoryBytes.map(ProcessFormat.memory) ?? unknown))
            return figures
        }
    }

    /// "P-core speed": how fast each core type runs now. A type whose speed cannot be read is left out.
    private static func speeds(_ s: Snapshot) -> [PerformanceFigure] {
        guard let rates = s.systemRates else { return [] }
        return (s.system.cpu?.levels ?? []).filter { s.system.speedTimes[$0.kind] != nil }.map { level in
            .init("\(level.kind.rawValue)-core speed", rates.megahertz[level.kind].map(gigahertz) ?? "Idle")
        }
    }

    /// What the chip is, beside what it does now. Nil for the other resources.
    public static func specifications(_ resource: PerformanceResource, _ s: Snapshot) -> CoreTable? {
        switch resource {
        case .cpu: cores(s)
        case .gpu: graphics(s)
        case .memory, .disk, .network: nil
        }
    }

    /// What the chip has of each core type, fastest first. Caches are totals, as in Windows.
    public static func cores(_ s: Snapshot) -> CoreTable? {
        guard let levels = s.system.cpu?.levels, !levels.isEmpty else { return nil }
        var rows: [CoreTable.Row] = [.init(label: "Cores", values: levels.map { $0.cores.formatted() })]
        func add(_ label: String, _ values: [String?]) {
            if values.contains(where: { $0 != nil }) {
                rows.append(.init(label: label, values: values.map { $0 ?? unknown }))
            }
        }
        add("Maximum speed", levels.map { $0.maxMegahertz.map(gigahertz) })
        add("L1 cache", levels.map { $0.l1TotalBytes.map(cacheSize) })
        add("L2 cache", levels.map { $0.l2TotalBytes.map(cacheSize) })
        return CoreTable(types: levels.map(\.kind.name), rows: rows)
    }

    /// What the graphics processor is. Its memory is the Mac's.
    public static func graphics(_ s: Snapshot) -> CoreTable? {
        guard let gpu = s.system.gpu else { return nil }
        let rows: [(String, String?)] = [
            ("Cores", gpu.cores?.formatted()), ("Maximum speed", gpu.speeds.max().map(gigahertz)),
            ("Shared memory", s.system.memory.map { gigabytes($0.totalBytes) }),
        ]
        return CoreTable(
            types: [], rows: rows.compactMap { label, value in value.map { .init(label: label, values: [$0]) } })
    }

    /// Everything the page says about a resource, for Copy.
    public static func text(
        _ resource: PerformanceResource, _ s: Snapshot, now: Int, networkName: String? = nil
    ) -> String {
        var lines = [title(resource, s, networkName: networkName)]
        if let hardware = hardware(resource, s) { lines.append(hardware) }
        lines.append("")
        lines += figures(resource, s, now: now).map {
            "\($0.label)\t\($0.value.replacingOccurrences(of: "\n", with: ", "))"
        }
        if resource == .memory, let pressure = s.system.memory?.pressure {
            lines.append("Memory pressure\t\(pressure.title)")
        }
        if let table = specifications(resource, s) {
            lines.append("")
            if !table.types.isEmpty { lines.append((["Core type"] + table.types).joined(separator: "\t")) }
            lines += table.rows.map { ([$0.label] + $0.values).joined(separator: "\t") }
        }
        return lines.joined(separator: "\n")
    }

    public static func percent(_ value: Double?) -> String { value.map { String(format: "%.0f%%", $0) } ?? unknown }

    /// "3:07:42:09": days, hours, minutes and seconds, as Windows writes it.
    public static func uptime(seconds: Int) -> String {
        let s = max(0, seconds)
        return String(format: "%d:%02d:%02d:%02d", s / 86_400, s / 3_600 % 24, s / 60 % 60, s % 60)
    }

    private static func rate(_ value: Double?) -> String { value.map(ProcessFormat.rate) ?? unknown }

    /// A step of a throughput graph's scale: "200 KB/s", "4.5 GB/s".
    public static func scaleRate(_ value: Double) -> String {
        value >= 999.5e6
            ? "\(short(value / 1e9)) GB/s"
            : value >= 999.5e3 ? "\(short(value / 1e6)) MB/s" : "\(short(value / 1e3)) KB/s"
    }

    private static func list(_ values: [String]?) -> String {
        guard let values, !values.isEmpty else { return unknown }
        return values.joined(separator: "\n")
    }

    private static func gigahertz(_ megahertz: Double) -> String { String(format: "%.2f GHz", megahertz / 1_000) }

    private static func cacheSize(_ bytes: Int) -> String {
        bytes >= 1_048_576 ? "\(short(Double(bytes) / 1_048_576)) MB" : "\(short(Double(bytes) / 1_024)) KB"
    }

    /// Decimal units, as Finder and the disk's maker count.
    static func diskSize(_ bytes: UInt64) -> String {
        let value = Double(bytes)
        return value >= 999.5e9
            ? "\(short(value / 1e12)) TB"
            : value >= 999.5e6
                ? "\(short(value / 1e9)) GB" : "\(short(value / 1e6)) MB"
    }

    static func linkSpeed(_ bits: UInt64) -> String {
        let value = Double(bits)
        return value >= 999.5e6 ? "\(short(value / 1e9)) Gbps" : "\(short(value / 1e6)) Mbps"
    }

    /// "1", "2.5", "500": one decimal below 100, and none if it is zero.
    private static func short(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        return String(format: rounded >= 100 || rounded == rounded.rounded() ? "%.0f" : "%.1f", rounded)
    }

    public static func gigabytes(_ bytes: UInt64) -> String {
        let value = Double(bytes) / 1_073_741_824
        return String(format: value == value.rounded() ? "%.0f GB" : "%.1f GB", value)
    }
}
