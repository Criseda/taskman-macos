// SPDX-License-Identifier: GPL-3.0-only
import Testing

@testable import TaskManKit

@Suite("PrivateAPI")
struct PrivateAPITests {
    @Test(
        "every private symbol resolves on this macOS", .tags(.liveSystem),
        arguments: PrivateAPI.allSymbols.map(\.name))
    func resolves(_ name: String) {
        let feature = PrivateAPI.allSymbols.first { $0.name == name }?.feature ?? "?"
        #expect(PrivateAPI.resolves(name), "\(name) is missing, so this is lost: \(feature)")
    }

    @Test("a missing symbol reports as missing instead of crashing")
    func missingSymbol() {
        #expect(!PrivateAPI.resolves("taskman_symbol_that_does_not_exist"))
    }
}
