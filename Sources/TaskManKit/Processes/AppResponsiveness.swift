// SPDX-License-Identifier: GPL-3.0-only
import Darwin

/// Which apps are "not responding" (SPEC 4.2): those that have left a click or a key unanswered, as macOS
/// itself judges it: 15 s after a click on a hung test app (2026-12-24, macOS 27.3). An app that hangs while nobody uses
/// it does not count until then.
///
/// Not thread-safe: `ProcessSampler` owns it.
final class AppResponsiveness {
    /// The window server knows apps by a serial number: 0.4 ms to look one up the first time, so kept.
    private var serials: [pid_t: PrivateAPI.AppEvents.Serial] = [:]
    private let functions = PrivateAPI.AppEvents.functions()

    /// About 7 µs an app.
    func notResponding(among apps: Set<pid_t>) -> Set<pid_t> {
        serials = serials.filter { apps.contains($0.key) }
        return apps.filter(isNotResponding)
    }

    func isNotResponding(_ app: pid_t) -> Bool {
        guard let functions, let serial = serials[app] ?? functions.serial(of: app) else { return false }
        serials[app] = serial
        return functions.isUnresponsive(serial)
    }
}
