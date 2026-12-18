// SPDX-License-Identifier: GPL-3.0-only
import Testing

extension Tag {
    /// Compares with the running system (`top`, `sysctl`, `footprint`). CI may skip these if a runner restricts them.
    @Tag static var liveSystem: Self
}
