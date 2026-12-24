// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import IOKit

/// The graphics processor at one tick (SPEC 4.3).
public struct GPUSample: Sendable, Equatable {
    /// "Apple M3 Pro".
    public var name: String?
    public var cores: Int?
    /// The share of time it was at work, 0–100, as macOS measures it.
    public var percent: Double
    /// The share of time it was drawing, 0–100. The rest of `percent` is computing, as for machine learning.
    public var graphicsPercent: Double?
    /// The part of the Mac's memory it uses now: it has none of its own.
    public var memoryBytes: UInt64?
    /// Time spent at each of `speeds`. Only while the devices are asked for (`SamplingNeeds.devices`).
    public var speedTimes: [UInt64]?
    /// In MHz, in the order of `speedTimes`.
    public var speeds: [Double]

    public init(
        name: String? = nil, cores: Int? = nil, percent: Double, graphicsPercent: Double? = nil,
        memoryBytes: UInt64? = nil, speedTimes: [UInt64]? = nil, speeds: [Double] = []
    ) {
        self.name = name
        self.cores = cores
        self.percent = percent
        self.graphicsPercent = graphicsPercent
        self.memoryBytes = memoryBytes
        self.speedTimes = speedTimes
        self.speeds = speeds
    }
}

/// Reads the graphics processor's entry in the I/O Registry. Apple does not document its properties
/// (docs/system-apis.md). Not thread-safe: `SystemSampler` owns it.
final class GPUReader {
    private let accelerator: io_registry_entry_t
    private let name: String?
    private let cores: Int?
    /// Nil until the speed is first asked for; then nil inside if it cannot be read.
    private var clock: GPUClockReader??

    /// Nil on a Mac without a GPU that reports its use, such as some virtual machines.
    init?() {
        accelerator = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
        guard accelerator != 0 else { return nil }
        name = Self.property("model", of: accelerator) as? String
        cores = (Self.property("gpu-core-count", of: accelerator) as? NSNumber)?.intValue
    }

    deinit { if accelerator != 0 { IOObjectRelease(accelerator) } }

    func read(speed: Bool) -> GPUSample? {
        guard let statistics = Self.property("PerformanceStatistics", of: accelerator) as? [String: Any],
            var sample = Self.sample(statistics)
        else { return nil }
        sample.name = name
        sample.cores = cores
        if speed {
            if clock == nil { clock = .some(GPUClockReader()) }
            sample.speedTimes = (clock ?? nil)?.read()
        }
        sample.speeds = (clock ?? nil)?.speeds ?? []
        return sample
    }

    static func sample(_ statistics: [String: Any]) -> GPUSample? {
        func number(_ key: String) -> NSNumber? { statistics[key] as? NSNumber }
        func percent(_ key: String) -> Double? { number(key).map { min(100, max(0, $0.doubleValue)) } }
        guard let total = percent("Device Utilization %") else { return nil }
        return GPUSample(
            percent: total, graphicsPercent: percent("Renderer Utilization %").map { min($0, total) },
            memoryBytes: number("In use system memory")?.uint64Value)
    }

    private static func property(_ name: String, of entry: io_registry_entry_t) -> CFTypeRef? {
        IORegistryEntryCreateCFProperty(entry, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}

/// Reads how long the GPU ran at each of its speeds, from `libIOReport` as `ClockReader` does for the cores.
final class GPUClockReader {
    private let functions: PrivateAPI.IOReport.Functions
    private let subscription: CFTypeRef
    private let channels: CFMutableDictionary
    /// In MHz.
    let speeds: [Double]

    init?() {
        guard let functions = PrivateAPI.IOReport.functions(),
            let table = ClockTables.power({ $0("voltage-states9-sram") }),
            let all = functions.copyChannels(
                "GPU Stats" as CFString, "GPU Performance States" as CFString, 0, 0, 0)?.takeRetainedValue()
        else { return nil }
        var subscribed: Unmanaged<CFMutableDictionary>?
        guard let subscription = functions.subscribe(nil, all, &subscribed, 0, nil)?.takeRetainedValue(),
            let channels = subscribed?.takeRetainedValue()
        else { return nil }
        self.functions = functions
        self.subscription = subscription
        self.channels = channels
        // The first entry, 0 MHz, is the GPU switched off.
        speeds = ClockTables.parse(table).filter { $0 > 0 }
    }

    func read() -> [UInt64]? {
        guard let sample = functions.createSamples(subscription, channels, nil)?.takeRetainedValue(),
            let list = (sample as NSDictionary)["IOReportChannels"] as? [CFDictionary],
            let channel = list.first(where: {
                functions.channelName($0)?.takeUnretainedValue() as String? == "GPUPH"
            })
        else { return nil }
        return Self.times(functions.activeTimes(channel), speeds: speeds.count)
    }

    /// macOS counts more states than the chip has speeds (15 for the 13 of an M3 Pro). Time in one of the others means that
    /// the table is not understood: then no speed is shown rather than a wrong one.
    static func times(_ states: [UInt64], speeds: Int) -> [UInt64]? {
        guard speeds > 0, states.count >= speeds, states[speeds...].allSatisfy({ $0 == 0 }) else { return nil }
        return Array(states[..<speeds])
    }
}
