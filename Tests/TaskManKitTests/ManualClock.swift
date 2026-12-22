// SPDX-License-Identifier: GPL-3.0-only
import Synchronization

@testable import TaskManKit

/// A clock that moves only when a test moves it. A test waits until the sampler sleeps, then says how much time
/// passes; nothing depends on how long that takes on the machine running it.
final class ManualClock: SamplerClock {
    private struct Sleeper {
        var deadline: Duration
        var continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var now = Duration.seconds(1000)
        var awake = Duration.seconds(1000)
        var sleepers: [Int: Sleeper] = [:]
        var lastID = 0
        /// Tests waiting for someone to sleep.
        var watchers: [Int: CheckedContinuation<Duration, any Error>] = [:]

        /// How long until the first sleeper is due; nil when no one sleeps.
        var nextWake: Duration? { sleepers.values.map(\.deadline).min().map { $0 - now } }

        mutating func newID() -> Int {
            lastID += 1
            return lastID
        }

        /// Called on the sleeping task. The cancellation check is under the lock, so a cancellation after it finds
        /// the sleeper and removes it. Returns what to call once the lock is released: the cancellation handlers
        /// take the lock too, so resuming a task while holding it could deadlock.
        mutating func add(_ sleeper: Sleeper, id: Int) -> @Sendable () -> Void {
            let continuation = sleeper.continuation
            if Task.isCancelled { return { continuation.resume(throwing: CancellationError()) } }
            if sleeper.deadline <= now { return { continuation.resume() } }
            sleepers[id] = sleeper
            guard let nextWake else { return {} }
            let waiting = Array(watchers.values)
            watchers = [:]
            return { for watcher in waiting { watcher.resume(returning: nextWake) } }
        }

        /// Called on the waiting task; the same rules as `add`.
        mutating func watch(
            _ watcher: CheckedContinuation<Duration, any Error>, id: Int
        ) -> @Sendable () -> Void {
            if Task.isCancelled { return { watcher.resume(throwing: CancellationError()) } }
            if let nextWake { return { watcher.resume(returning: nextWake) } }
            watchers[id] = watcher
            return {}
        }
    }

    private let state = Mutex(State())

    var nowNanos: UInt64 {
        let (seconds, attoseconds) = state.withLock { $0.now.components }
        return UInt64(seconds) * 1_000_000_000 + UInt64(attoseconds / 1_000_000_000)
    }

    var awake: Duration { state.withLock { $0.awake } }

    /// Wakes exactly when the clock reaches the deadline, whatever the tolerance: tests choose how late a wake is.
    func sleep(until deadline: Duration, tolerance: Duration?) async throws {
        let id = state.withLock { $0.newID() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let resume = state.withLock {
                    $0.add(Sleeper(deadline: deadline, continuation: continuation), id: id)
                }
                resume()
            }
        } onCancel: {
            state.withLock { $0.sleepers.removeValue(forKey: id) }?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Waits until someone sleeps on this clock, and returns how much time is left until they wake. Throws when the
    /// test is cancelled, so that a sampler that never sleeps fails the test at its time limit instead of hanging it.
    func untilSleeping() async throws -> Duration {
        let id = state.withLock { $0.newID() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Duration, any Error>) in
                let resume = state.withLock { $0.watch(continuation, id: id) }
                resume()
            }
        } onCancel: {
            state.withLock { $0.watchers.removeValue(forKey: id) }?.resume(throwing: CancellationError())
        }
    }

    /// Lets time pass, waking the sleepers whose time has come.
    /// - macAsleep: whether the Mac sleeps meanwhile, which stops the `awake` clock.
    func advance(by duration: Duration, macAsleep: Bool = false) {
        let due = state.withLock { state in
            state.now += duration
            if !macAsleep { state.awake += duration }
            let due = state.sleepers.filter { $0.value.deadline <= state.now }
            for id in due.keys { state.sleepers[id] = nil }
            return due.values.map(\.continuation)
        }
        for continuation in due { continuation.resume() }
    }

    /// Waits until someone sleeps, then lets just enough time pass to wake them, plus `late`. Returns how long they
    /// had asked to sleep.
    @discardableResult
    func wakeNext(late: Duration = .zero) async throws -> Duration {
        let wait = try await untilSleeping()
        advance(by: wait + late)
        return wait
    }
}
