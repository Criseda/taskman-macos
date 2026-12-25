// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Who installs a new version of TaskMan (SPEC 4.8).
public enum UpdateInstaller: Sendable, Equatable {
    /// TaskMan itself, with Sparkle.
    case taskMan
    /// Homebrew, which would not know of a version that TaskMan installed over its own.
    case homebrew

    public static let caskroom = "/opt/homebrew/Caskroom/taskman"
    public static let homebrewCommand = "brew upgrade --cask taskman"

    /// - caskroom: the folder Homebrew keeps for an installed cask; only tests pass another.
    public init(caskroom: String = Self.caskroom) {
        var isFolder: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: caskroom, isDirectory: &isFolder)
        self = exists && isFolder.boolValue ? .homebrew : .taskMan
    }
}

/// When TaskMan looks for a new version by itself, and which versions it tells of (SPEC 4.8).
public enum UpdateRules {
    /// Off only by the user's choice.
    public static let automaticKey = "updates.automatic"
    /// When the last check was made that counts (`counts(checkEndedWith:)`).
    public static let lastCheckKey = "updates.lastCheck"
    /// The new version the last check found, so that its notice is still there after a relaunch on the same day.
    public static let foundKey = "updates.found"

    /// At most one check a day. A last check in the future comes from a clock that was wrong: it does not count.
    public static func isDue(last: Date?, now: Date) -> Bool {
        guard let last else { return true }
        let age = now.timeIntervalSince(last)
        return age < 0 || age >= 24 * 60 * 60
    }

    /// Every check counts as the day's one, except one that reached no server: offline, the next opening tries again.
    public static func counts(checkEndedWith error: (any Error)?) -> Bool {
        var next = error as NSError?
        while let error = next {
            if error.domain == NSURLErrorDomain { return false }
            next = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return true
    }

    /// Whether `version` is newer than `current`, number by number: 0.10.0 is newer than 0.9.1.
    public static func isNewer(_ version: String, than current: String) -> Bool {
        version.compare(current, options: .numeric) == .orderedDescending
    }
}
