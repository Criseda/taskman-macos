// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// Turns startup items on and off with `launchctl`, the only way macOS has for other apps' items (SPEC 4.4).
///
/// Off keeps launchd from loading an item again; what runs now goes on, as in Windows. On also loads it, which starts it
/// now if it runs at login: that is the only way to see whether System Settings still holds it back.
public enum StartupSwitch {
    public enum Outcome: Sendable, Equatable {
        case done
        /// The user closed the password dialog. Nothing was changed.
        case cancelled
        /// macOS refused; its own words, if it gave any.
        case failed(String)
    }

    /// A program to run, with its arguments: no shell sees them.
    struct Command: Equatable {
        var program: String
        var arguments: [String]
        /// Whether its failure means that the switch failed. Loading an item fails when it is loaded already, or held back
        /// in System Settings, which its state shows afterwards.
        var mustWork = true
    }

    /// Labels are free text; these are the ones that name one job in `launchctl`'s "domain/label".
    static func accepts(_ label: String) -> Bool {
        !label.isEmpty
            && !label.unicodeScalars.contains { $0 == "/" || CharacterSet.controlCharacters.contains($0) }
    }

    /// The commands, in order. Those for root come first and in one: they ask for the password once, and if the user
    /// cancels, nothing has been changed.
    static func commands(_ on: Bool, _ items: [StartupItem], name: String, uid: uid_t) -> [Command] {
        let launchctl = "/bin/launchctl"
        let verb = on ? "enable" : "disable"
        var commands: [Command] = []
        let root = items.filter(\.needsAdmin)
        if !root.isEmpty {
            var script = root.map { "\(launchctl) \(verb) \(quoted("system/\($0.label)"))" }.joined(separator: " && ")
            if on {
                let load = root.map { "\(launchctl) bootstrap system \(quoted($0.plist));" }.joined(separator: " ")
                script += " && { \(load) true; }"
            }
            // The password dialog is macOS's own: TaskMan never sees the password.
            commands.append(
                Command(
                    program: "/usr/bin/osascript",
                    arguments: [
                        "-e", "on run argv",
                        "-e",
                        "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges",
                        "-e", "end run", script,
                        "TaskMan wants to turn \(on ? "on" : "off") “\(name)” for the whole Mac.",
                    ]))
        }
        for item in items where !item.needsAdmin {
            commands.append(Command(program: launchctl, arguments: [verb, "gui/\(uid)/\(item.label)"]))
            if on {
                commands.append(
                    Command(program: launchctl, arguments: ["bootstrap", "gui/\(uid)", item.plist], mustWork: false))
            }
        }
        return commands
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
            guard status != 0, command.mustWork else { continue }
            // AppleScript's number for "User canceled".
            return message.contains("(-128)") ? .cancelled : .failed(message)
        }
        for _ in 0..<20 {
            let record = DisabledRecord.current()
            if items.allSatisfy({ record.isOff($0) != on }) { return .done }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return .failed("")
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
