// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Starts a program with its output discarded. The caller terminates it.
func spawn(_ path: String, _ arguments: [String]) throws -> Process {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = arguments
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
    return p
}

extension Process {
    /// Use this, never `waitUntilExit`: that waits on a run loop, on a thread the tests share, and is the suspect in a
    /// CI run that stood still for 6 hours. This gives up instead, so the test fails and is named.
    func waitForExit(seconds: Double = 60) throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while isRunning {
            guard ContinuousClock.now < deadline else {
                kill(processIdentifier, SIGKILL)
                throw StillRunning(program: executableURL?.path ?? "?")
            }
            usleep(10_000)
        }
    }

    struct StillRunning: Error {
        let program: String
    }
}

/// Runs a program to the end and returns its standard output.
func run(_ path: String, _ arguments: [String]) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = arguments
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    try p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    try p.waitForExit()
    return String(decoding: data, as: UTF8.self)
}

/// True on GitHub's shared runners, which are too noisy for comparisons with `top` and have no physical disks.
let onCI = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] != nil
