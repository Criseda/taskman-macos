// SPDX-License-Identifier: GPL-3.0-only

/// View → Update Speed (SPEC 4.0): Windows' choices. The budgets in SPEC §5 are measured at Normal.
public enum UpdateSpeed: String, CaseIterable, Sendable {
    case high, normal, low, paused

    public static let defaultsKey = "updateSpeed"

    public var title: String {
        switch self {
        case .high: "High"
        case .normal: "Normal"
        case .low: "Low"
        case .paused: "Paused"
        }
    }

    /// The sampler's interval; nil when Paused, which stops the sampler.
    public var interval: Duration? {
        switch self {
        case .high: .milliseconds(500)
        case .normal: .seconds(1)
        case .low: .seconds(4)
        case .paused: nil
        }
    }
}
