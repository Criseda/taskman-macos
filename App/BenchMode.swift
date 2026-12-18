// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import TaskManKit
import os

/// Bench mode, for `scripts/bench.sh` (AGENTS.md "Benchmarks"). With `TASKMAN_BENCH=1` the app writes signposts
/// as JSON lines to stdout, `{"signpost":"<name>","t":<ns>,"pid":<pid>}` with `t` on `BenchClock`, and closes its
/// window on SIGUSR1, so the script can measure the window-closed budgets. Without it: no output, no handler.
///
/// Signposts:
/// - `launch`: the process's creation, the start of P6.
/// - `firstRender`: the first frame of content is committed and the window is on screen, the end of P6.
/// - `windowVisible`: each time the main window becomes visible, the end of P7.
@MainActor
enum BenchMode {
    static let isOn = ProcessInfo.processInfo.environment["TASKMAN_BENCH"] == "1"

    private static let signposter = OSSignposter(subsystem: "io.github.criseda.taskman", category: "bench")
    private static var closeSignal: DispatchSourceSignal?
    private static var contentShown = false
    private static var contentCommitted = false
    private static var windowShown = false
    private static var rendered = false

    static func start() {
        guard isOn else { return }
        if let launch = BenchClock.processStart() { write("launch", at: launch) }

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
                markFirstRenderWhenReady()
            }
        }
    }

    /// Call when the main window's content first appears. Its frame counts as committed on the next turn of the
    /// main run loop, after Core Animation's commit.
    /// Ticket 5 moves this call to the first frame that shows a snapshot ("first data rendered", SPEC P6).
    static func contentAppeared() {
        guard isOn, !contentShown else { return }
        contentShown = true
        DispatchQueue.main.async {
            contentCommitted = true
            markFirstRenderWhenReady()
        }
    }

    /// P6 ends when the user can see the content: committed and on screen, whichever comes last.
    private static func markFirstRenderWhenReady() {
        guard contentCommitted, windowShown, !rendered else { return }
        rendered = true
        mark("firstRender")
    }

    private static func mark(_ name: StaticString) {
        let t = BenchClock.now()
        signposter.emitEvent(name)
        write("\(name)", at: t)
    }

    /// One unbuffered write(2) per line, so the script sees each signpost as it happens.
    private static func write(_ name: String, at t: UInt64) {
        FileHandle.standardOutput.write(
            Data("{\"signpost\":\"\(name)\",\"t\":\(t),\"pid\":\(ProcessInfo.processInfo.processIdentifier)}\n".utf8))
    }
}
