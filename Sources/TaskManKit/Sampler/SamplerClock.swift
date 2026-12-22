// SPDX-License-Identifier: GPL-3.0-only
import Darwin

/// The time `Sampler` runs on. The app uses `MachClock`; tests use a clock that moves only when told to, so what
/// the tick loop does after a late tick or a sleep does not depend on how fast the machine is.
protocol SamplerClock: Sendable {
    /// Nanoseconds of a clock that keeps running while the Mac sleeps.
    var nowNanos: UInt64 { get }
    /// Time on a clock that stops while the Mac sleeps.
    var awake: Duration { get }
    /// Returns once `now` has reached `deadline`; throws `CancellationError` as soon as the task is cancelled.
    /// - tolerance: how much later it may return; nil leaves it to the system.
    func sleep(until deadline: Duration, tolerance: Duration?) async throws
}

extension SamplerClock {
    /// `nowNanos` as a `Duration`, for arithmetic with intervals.
    var now: Duration { .nanoseconds(Int64(nowNanos)) }
}

/// The real clock: `mach_continuous_time`, which signposts use, and `mach_absolute_time`, which stops during sleep.
struct MachClock: SamplerClock {
    var nowNanos: UInt64 { MachTime.nanos(fromTicks: mach_continuous_time()) }
    var awake: Duration { .nanoseconds(Int64(MachTime.nanos(fromTicks: mach_absolute_time()))) }

    func sleep(until deadline: Duration, tolerance: Duration?) async throws {
        try await Task.sleep(for: deadline - now, tolerance: tolerance, clock: .continuous)
    }
}
