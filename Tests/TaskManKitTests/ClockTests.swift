// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing

@testable import TaskManKit

/// Core types and clock speeds. The layouts of chips other than the M3 Pro come from what others published about them
/// (macmon's source and issues, 2026-12-22): no such Mac was at hand.
@Suite("Core types and clock speeds")
struct ClockTests {
    private func table(_ raw: [UInt32]) -> Data {
        Data(
            raw.flatMap { value in
                [value, 700].flatMap { v in (0..<4).map { UInt8(truncatingIfNeeded: v >> ($0 * 8)) } }
            })
    }

    @Test("the device tree's letters, for each family's core types")
    func letters() {
        func kinds(_ letters: String, _ kinds: [CoreKind]) -> [CoreKind?] {
            letters.map { CoreKind.of(letter: $0, among: kinds) }
        }
        #expect(kinds("PE", [.performance, .efficiency]) == [.performance, .efficiency], "M1 to M4")
        #expect(kinds("PE", [.super, .efficiency]) == [.super, .efficiency], "M5")
        #expect(kinds("PM", [.super, .performance]) == [.super, .performance], "M5 Pro and Max")
        #expect(kinds("PME", [.super, .performance, .efficiency]) == [.super, .performance, .efficiency], "M6")
        #expect(kinds("EX", [.super, .performance]) == [nil, nil], "a type the chip does not have")
    }

    @Test("IOReport's channel names")
    func channels() {
        let all: [CoreKind] = [.super, .performance, .efficiency]
        #expect(ClockReader.kind(channel: "ECPU3", among: all) == .efficiency)
        #expect(ClockReader.kind(channel: "PACC0_PCPU1", among: all) == .super)
        #expect(ClockReader.kind(channel: "PACC0_MCPU2", among: all) == .performance)
        #expect(ClockReader.kind(channel: "PCPU0", among: [.performance, .efficiency]) == .performance)
        #expect(ClockReader.kind(channel: "CPU0", among: all) == nil)
        #expect(ClockReader.kind(channel: "GPUPH", among: all) == nil)
    }

    @Test("speed tables in hertz (M1 to M3) and in kilohertz (later chips)")
    func units() {
        #expect(ClockTables.parse(table([696_000_000, 4_056_000_000])) == [696, 4_056])
        #expect(ClockTables.parse(table([972_000, 4_788_000])) == [972, 4_788])
    }

    @Test("tables with fixed names, and those found through acc-clusters")
    func tables() throws {
        let (slow, fast) = (table([1_000_000]), table([4_000_000]))
        let fixed = ["voltage-states1-sram": slow, "voltage-states5-sram": fast]
        #expect(ClockTables { fixed[$0] } == ClockTables(lower: [1_000], upper: [4_000]))
        let clusters = Data([22, 2, 0, 0, 0, 0, 0, 0, 9, 1, 0, 0, 0, 0, 0, 0])
        let listed = ["acc-clusters": clusters, "voltage-states9-sram": slow, "voltage-states22-sram": fast]
        let tables = try #require(ClockTables { listed[$0] })
        #expect(tables == ClockTables(lower: [1_000], upper: [4_000]))
        #expect(tables.speeds(of: .performance, among: [.super, .performance]) == [1_000], "M5 Pro and Max")
        #expect(tables.speeds(of: .performance, among: [.super, .performance, .efficiency]) == [4_000], "M6")
        #expect(ClockTables { _ in nil } == nil)
    }

    @Test("average speeds; an idle type and a type that was not read before have none")
    func averages() {
        let speeds: [CoreKind: [Double]] = [.super: [1_000, 2_000], .performance: [500], .efficiency: [700]]
        let averages = ClockReader.averages(
            now: [.super: [20, 40], .performance: [7], .efficiency: [9]], then: [.super: [10, 10], .performance: [7]],
            speeds: speeds)
        #expect(averages == [.super: 1_750])
    }

    @Test("the chip's name and core types equal sysctl's", .tags(.liveSystem))
    func info() throws {
        let info = CPU.info()
        func sysctl(_ name: String) throws -> String {
            try run("/usr/sbin/sysctl", ["-n", name]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        #expect(info.name == (try sysctl("machdep.cpu.brand_string")))
        guard let fastest = sysctlString("hw.perflevel0.name"), CoreKind(name: fastest) != nil else {
            // Virtual machines, such as CI's, do not name their cores: then no core types are shown.
            #expect(info.levels.isEmpty)
            return
        }
        try #require(!info.levels.isEmpty)
        #expect(info.levels.map(\.cores).reduce(0, +) == Int(try sysctl("hw.logicalcpu")))
        #expect(info.levels[0].kind.name == (try sysctl("hw.perflevel0.name")))
        #expect(info.levels[0].l2Bytes == Int(try sysctl("hw.perflevel0.l2cachesize")))
    }

    @Test("a busy core's speed is read, and is within its table", .tags(.liveSystem))
    func speeds() async throws {
        guard let reader = ClockReader(kinds: CPU.info().levels.map(\.kind)) else {
            // Virtual machines, such as CI's, have no speed tables.
            return
        }
        let then = reader.read()
        let end = Date.now + 0.3
        while Date.now < end {}
        let averages = ClockReader.averages(now: reader.read(), then: then, speeds: reader.speeds)
        #expect(!averages.isEmpty)
        for (kind, speed) in averages {
            let table = try #require(reader.speeds[kind])
            #expect(speed >= table.min()! && speed <= table.max()! + 1, "\(kind) \(speed)")
        }
    }
}
