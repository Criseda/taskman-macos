// SPDX-License-Identifier: GPL-3.0-only
import Observation
import Synchronization
import TaskManKit

/// The one model the UI observes (AGENTS.md "Architecture rules"): it swaps in the sampler's snapshot once per
/// tick, and views read what they need from it. No per-row publishers.
///
/// Sampling runs only between `start()` and `stop()`. The app starts it at launch, and the main window stops and
/// restarts it as it hides and shows: with the window closed, minimised or covered, nothing samples.
@MainActor
@Observable
final class LiveModel {
    private var published: Snapshot?
    @ObservationIgnored private let sampler = Sampler()
    @ObservationIgnored private let latest = LatestSnapshot()
    @ObservationIgnored private var task: Task<Void, Never>?

    /// The newest snapshot. Before the first one reaches the main actor it is read from the sampling task's slot:
    /// at launch the main thread is busy until the window's first frame, so the hand-over came about 25 ms after
    /// it, and the first frame showed no data (budget P6).
    var snapshot: Snapshot? { published ?? latest.value.withLock { $0 } }

    func start() {
        guard task == nil else { return }
        let sampler = sampler
        let latest = latest
        task = Task.detached { [weak self] in
            for await snapshot in await sampler.snapshots() {
                latest.value.withLock { $0 = snapshot }
                await MainActor.run { self?.published = snapshot }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}

/// The sampling task's newest snapshot, readable from the main actor without waiting for it.
private final class LatestSnapshot: Sendable {
    let value = Mutex<Snapshot?>(nil)
}
