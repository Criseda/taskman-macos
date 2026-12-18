// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import TaskManKit
import os

/// Bench mode, for `scripts/bench.sh` (AGENTS.md "Benchmarks"). With `TASKMAN_BENCH=1` the app writes signposts
/// as JSON lines to stdout, `{"signpost":"<name>","t":<ns>,"pid":<pid>}` with `t` on `BenchClock`, and closes its
/// window on SIGUSR1, so the script can measure the window-closed budgets. Without it: no output, no handler.
///
/// Signposts:
/// - `launch`: the process's creation, the start of P6. It also carries `rendersData`.
/// - `firstFrame`: the window's first frame is committed and the window is on screen.
/// - `firstData`: the first frame that shows a snapshot is committed and on screen: the end of P6 (SPEC: "first
///   data rendered").
/// - `windowVisible`: each time the main window becomes visible, the end of P7.
@MainActor
enum BenchMode {
    static let isOn = ProcessInfo.processInfo.environment["TASKMAN_BENCH"] == "1"

    /// Whether the window shows sampled data and calls `dataRendered()`. While false, the script records P3, P4
    /// and P6 as baselines and does not wait for `firstData`. Ticket 5 sets it to true with its first call to
    /// `dataRendered()`.
    static let rendersData = false

    private static let signposter = OSSignposter(subsystem: "io.github.criseda.taskman", category: "bench")
    private static var closeSignal: DispatchSourceSignal?
    private static var windowShown = false

    /// The two first frames. Each is written once it is both committed and on screen, whichever comes last.
    private enum First: CaseIterable {
        case frame, data
        var signpost: StaticString { self == .frame ? "firstFrame" : "firstData" }
    }
    private static var asked: Set<First> = []
    private static var committed: Set<First> = []
    private static var written: Set<First> = []

    static func start() {
        guard isOn else { return }
        if let launch = BenchClock.processStart() {
            write("launch", at: launch, extra: ",\"rendersData\":\(rendersData)")
        }

        signal(SIGUSR1, SIG_IGN)  // the dispatch source receives it instead
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                // `canBecomeMain` leaves out panels and, from ticket 10, the menu-bar item's window.
                for window in NSApp.windows where window.isVisible && window.canBecomeMain { window.close() }
            }
        }
        source.resume()
        closeSignal = source

        NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main
        ) { note in
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                guard window.canBecomeMain && window.occlusionState.contains(.visible) else { return }
                mark("windowVisible")
                windowShown = true
                First.allCases.forEach(writeIfReady)
            }
        }
    }

    /// Call when the main window's content first appears.
    static func contentAppeared() { commitSoon(.frame) }

    /// Call when the window first shows data from a snapshot (ticket 5).
    static func dataRendered() {
        guard isOn else { return }
        // The script waits for `firstData` only when `rendersData` says so; stop rather than measure the wrong end.
        precondition(rendersData, "BenchMode.dataRendered() is called, so set BenchMode.rendersData to true")
        commitSoon(.data)
    }

    /// The frame counts as committed on the next turn of the main run loop, after Core Animation's commit.
    private static func commitSoon(_ first: First) {
        guard isOn, asked.insert(first).inserted else { return }
        DispatchQueue.main.async {
            committed.insert(first)
            writeIfReady(first)
        }
    }

    private static func writeIfReady(_ first: First) {
        guard committed.contains(first), windowShown, written.insert(first).inserted else { return }
        mark(first.signpost)
    }

    private static func mark(_ name: StaticString) {
        let t = BenchClock.now()
        signposter.emitEvent(name)
        write("\(name)", at: t)
    }

    /// One unbuffered write(2) per line, so the script sees each signpost as it happens.
    private static func write(_ name: String, at t: UInt64, extra: String = "") {
        let pid = ProcessInfo.processInfo.processIdentifier
        FileHandle.standardOutput.write(Data("{\"signpost\":\"\(name)\",\"t\":\(t),\"pid\":\(pid)\(extra)}\n".utf8))
    }
}
