// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

extension ProcessSample {
    /// Whether its command line says more than its path, which the inspector shows too.
    public var hasArguments: Bool { commandLine != nil && commandLine != path.map(CommandLines.quoted) }
}

/// The Command line column (SPEC 4.2). Arguments can hold passwords: they are shown, never saved.
enum CommandLines {
    /// Of a process of the current user; macOS refuses the others.
    static func read(_ pid: pid_t) -> String? {
        var name = [CTL_KERN, KERN_PROCARGS2, pid]
        // As large as arguments and environment can be; only what the kernel fills in takes memory.
        var size = Self.limit
        return withUnsafeTemporaryAllocation(byteCount: size, alignment: MemoryLayout<Int32>.alignment) { buffer in
            guard sysctl(&name, 3, buffer.baseAddress, &size, nil, 0) == 0 else { return nil }
            return parse(UnsafeRawBufferPointer(rebasing: buffer[..<size]))
        }
    }

    private static let limit: Int = {
        var name = [CTL_KERN, KERN_ARGMAX]
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctl(&name, 2, &value, &size, nil, 0) == 0 && value > 0 ? Int(value) : 1 << 20
    }()

    /// The kernel's reply: the number of arguments, the executable's path with zeros up to a multiple of 8 bytes, the
    /// arguments, then the environment, which often holds secrets: stops after the arguments.
    ///
    /// The zeros are counted, not skipped: a first argument that is empty would look like one more of them, and the first
    /// variable of the environment would pass for the last argument.
    static func parse(_ bytes: UnsafeRawBufferPointer) -> String? {
        guard bytes.count > MemoryLayout<Int32>.size else { return nil }
        let count = Int(bytes.loadUnaligned(as: Int32.self))
        let strings = UnsafeRawBufferPointer(rebasing: bytes[MemoryLayout<Int32>.size...])
        guard count > 0, let pathEnd = strings.firstIndex(of: 0) else { return nil }
        let start = (pathEnd + 8) / 8 * 8
        guard start < strings.count, strings[pathEnd..<start].allSatisfy({ $0 == 0 }) else { return nil }
        var rest = strings[start...]
        var arguments: [String] = []
        while arguments.count < count, !rest.isEmpty {
            // Without a zero at its end the reply was cut off.
            let end = rest.firstIndex(of: 0) ?? rest.endIndex
            arguments.append(String(decoding: rest[..<end], as: UTF8.self))
            rest = end < rest.endIndex ? rest[(end + 1)...] : rest[end...]
        }
        let program = String(decoding: strings[..<pathEnd], as: UTF8.self)
        if let first = arguments.first, name(first) != name(program) {
            // Some programs write a title over their arguments. One that fills their room leaves fewer strings than were
            // counted, and the next ones are the environment's: nothing from the first that may be a variable is shown,
            // even if that cuts off arguments of a program started under another name.
            if let variable = arguments.dropFirst().firstIndex(where: isVariable) {
                arguments.removeSubrange(variable...)
            }
        }
        // What is left of the arguments after a shorter title.
        while arguments.count > 1, arguments.last!.isEmpty { arguments.removeLast() }
        return arguments.map(quoted).joined(separator: " ")
    }

    /// A program's name: the end of its path, without the "-" of a login shell.
    private static func name(_ path: String) -> Substring {
        let name = path[(path.lastIndex(of: "/").map(path.index(after:)) ?? path.startIndex)...]
        return name.first == "-" ? name.dropFirst() : name
    }

    /// Whether it reads "NAME=value" and is no option ("--name=value"). Names can hold any character: exported bash
    /// functions are "BASH_FUNC_name%%".
    private static func isVariable(_ text: String) -> Bool {
        text.first != "-" && text.dropFirst().contains("=")
    }

    /// In quotation marks when it would otherwise read as several, or as none.
    fileprivate static func quoted(_ argument: String) -> String {
        argument.isEmpty || argument.contains(where: \.isWhitespace) ? "\"\(argument)\"" : argument
    }
}
