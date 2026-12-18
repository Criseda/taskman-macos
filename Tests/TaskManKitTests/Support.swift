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
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

/// True on GitHub's shared runners, which are too noisy for comparisons with `top` and have no physical disks.
let onCI = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] != nil
