// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import IOKit.pwr_mgt

/// The Preventing sleep column (SPEC 4.2): which processes keep the Mac or its display awake.
enum SleepPrevention {
    /// One call for the whole Mac, about 0.13 ms.
    static func pids() -> Set<pid_t> {
        var reply: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&reply) == kIOReturnSuccess,
            let assertions = reply?.takeRetainedValue() as? [NSNumber: [[String: Any]]]
        else { return [] }
        return pids(in: assertions)
    }

    static func pids(in assertions: [NSNumber: [[String: Any]]]) -> Set<pid_t> {
        var pids = Set<pid_t>()
        for (owner, list) in assertions {
            for assertion in list {
                guard let type = assertion[kIOPMAssertionTypeKey] as? String, types.contains(type),
                    (assertion[kIOPMAssertionLevelKey] as? Int ?? 0) != 0
                else { continue }
                // Some hold it for another: while an app plays sound, coreaudiod does.
                pids.insert((assertion["AssertionOnBehalfOfPID"] as? NSNumber ?? owner).int32Value)
            }
        }
        return pids
    }

    /// Those that stop sleep. Others only tell macOS that the user is active, or that a background task may go on.
    private static let types: Set<String> = [
        kIOPMAssertPreventUserIdleSystemSleep, kIOPMAssertPreventUserIdleDisplaySleep,
        kIOPMAssertionTypePreventSystemSleep, kIOPMAssertionTypeNoIdleSleep, kIOPMAssertionTypeNoDisplaySleep,
    ]
}
