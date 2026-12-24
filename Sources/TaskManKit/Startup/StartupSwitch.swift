// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// Turns startup items on and off with `launchctl`, the only way macOS has for other apps' items (SPEC 4.4).
///
/// Off keeps launchd from loading an item again; what runs now goes on, as in Windows. On also loads it, which starts it
/// now if it runs at login. If launchd will not load it, as when it is off in System Settings too, it is turned off again:
/// otherwise it would start by itself later, with no switch here to stop it.
public enum StartupSwitch {
    public enum Outcome: Sendable, Equatable {
        case done
        /// The user closed the password dialog. Nothing was changed.
        case cancelled
        /// launchd would not load some of them, so those are still off.
        case heldBack
        /// macOS refused; its own words, if it gave any.
        case failed(String)
    }

    /// A program to run, with its arguments.
    struct Command: Equatable {
        var program: String
        var arguments: [String]
    }

    /// Labels are free text; these are the ones that name one job in `launchctl`'s "domain/label".
    static func accepts(_ label: String) -> Bool {
        !label.isEmpty
            && !label.unicodeScalars.contains { $0 == "/" || CharacterSet.controlCharacters.contains($0) }
    }

    /// The commands, in order. Root's comes first: if the user cancels its password dialog, nothing has been changed.
    static func commands(_ on: Bool, _ items: [StartupItem], name: String, uid: uid_t) -> [Command] {
        var commands: [Command] = []
        let root = items.filter(\.needsAdmin)
        if !root.isEmpty {
            // The password dialog is macOS's own: TaskMan never sees the password.
            commands.append(
                Command(
                    program: "/usr/bin/osascript",
                    arguments: [
                        "-e", "on run argv",
                        "-e",
                        "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges",
                        "-e", "end run", script(on, root, domain: "system"),
                        "TaskMan wants to turn \(on ? "on" : "off") “\(name)” for the whole Mac.",
                    ]))
        }
        let own = items.filter { !$0.needsAdmin }
        if !own.isEmpty {
            commands.append(Command(program: "/bin/sh", arguments: ["-c", script(on, own, domain: "gui/\(uid)")]))
        }
        return commands
    }

    /// The shell script that turns the items of one domain on or off. Loading an item also fails when it is loaded already,
    /// so `print` tells whether launchd has it.
    static func script(
        _ on: Bool, _ items: [StartupItem], domain: String, launchctl: String = "/bin/launchctl"
    ) -> String {
        items.map { item in
            let job = quoted("\(domain)/\(item.label)")
            guard on else { return "\(launchctl) disable \(job)" }
            return "\(launchctl) enable \(job) && { \(launchctl) bootstrap \(quoted(domain)) \(quoted(item.plist))"
                + " || \(launchctl) print \(job) >/dev/null || \(launchctl) disable \(job); }"
        }
        .joined(separator: " && ")
    }

    /// One word to the shell, whatever is in it.
    static func quoted(_ text: String) -> String { "'\(text.replacingOccurrences(of: "'", with: #"'\''"#))'" }

    /// Turns the items on or off and waits until launchd has recorded it.
    /// - name: the app's, for the password dialog.
    @concurrent
    public static func set(_ on: Bool, _ items: [StartupItem], name: String) async -> Outcome {
        let items = items.filter { accepts($0.label) }
        for command in commands(on, items, name: name, uid: getuid()) {
            let (status, message) = await run(command)
            guard status != 0 else { continue }
            // AppleScript's number for "User canceled".
            return message.contains("(-128)") ? .cancelled : .failed(message)
        }
        for _ in 0..<20 {
            let record = DisabledRecord.current()
            if items.allSatisfy({ record.isOff($0) != on }) { return .done }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return on ? .heldBack : .failed("")
    }

    static func run(_ command: Command) async -> (status: Int32, message: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command.program)
        process.arguments = command.arguments
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        return await withCheckedContinuation { done in
            process.terminationHandler = { process in
                // A few lines at most, which the pipe holds until the program has ended.
                let data = (try? errors.fileHandleForReading.readToEnd()) ?? nil
                let text = String(decoding: data ?? Data(), as: UTF8.self)
                done.resume(
                    returning: (process.terminationStatus, text.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            do { try process.run() } catch {
                process.terminationHandler = nil
                done.resume(returning: (-1, error.localizedDescription))
            }
        }
    }
}
