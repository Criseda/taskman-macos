// SPDX-License-Identifier: GPL-3.0-only
// taskman-bench
//
//   taskman-bench [passes] [pause-ms] [priority]
//       Budget P5: after 20 untimed warm-up passes, one sampler pass (`Sampler.snapshot()`: every process,
//       every coalition total and their rates) must stay under 5 ms p95. SPEC.md §5 defines P5 on back-to-back passes (pause 0, the default);
//       a pause of 1000 shows the app's real 1 s rhythm, which P3 budgets. priority: background, utility,
//       userInitiated (the task priority the passes run at; default: the program's own).
//
//   taskman-bench coalitions <process-name>...
//       Prints the coalition totals of the named processes, for the manual Activity Monitor check
//       (docs/checks.md).
import Foundation
import TaskManKit

func megabytes(_ bytes: UInt64) -> String { String(format: "%.1f MB", Double(bytes) / 1_048_576) }
func ms(_ d: Duration) -> String {
    String(format: "%.2f ms", Double(d.components.seconds) * 1e3 + Double(d.components.attoseconds) / 1e15)
}

let args = Array(CommandLine.arguments.dropFirst())

if args.first == "coalitions" {
    let names = Set(args.dropFirst())
    let reader = CoalitionReader()
    guard reader.isAvailable else { print("coalition data unavailable (startup check failed)"); exit(1) }
    let samples = ProcessSampler().sample()
    let members = Dictionary(grouping: samples.filter { $0.coalitionID != nil }, by: { $0.coalitionID! })
    print(
        "PID".padding(toLength: 8, withPad: " ", startingAt: 0)
            + "Process".padding(toLength: 28, withPad: " ", startingAt: 0)
            + "Coalition memory   Live processes in coalition")
    for s in samples where names.isEmpty || names.contains(s.name) {
        guard let id = s.coalitionID, let u = reader.usage(of: id) else { continue }
        print(
            String(s.pid).padding(toLength: 8, withPad: " ", startingAt: 0)
                + s.name.padding(toLength: 28, withPad: " ", startingAt: 0)
                + megabytes(u.footprintBytes).padding(toLength: 19, withPad: " ", startingAt: 0)
                + "\(members[id]?.count ?? 0)")
    }
    exit(0)
}

let passes = args.first.flatMap(Int.init) ?? 200
let pauseMs = args.dropFirst().first.flatMap(Int.init) ?? 0
let qos = args.dropFirst(2).first ?? "default"
let priority: TaskPriority? =
    switch qos {
    case "background": .background
    case "utility": .utility
    case "userInitiated": .userInitiated
    default: nil
    }

struct Measurement: Sendable {
    var cold: Duration
    var timings: [Duration]
    var last: Snapshot
    var coalitionTotalsAvailable: Bool
}

/// A pass is what the app does each tick: `Sampler.snapshot()` through the actor, rates included.
/// The actor runs each pass at the priority of the task that asks for it, so the passes run in a task of the
/// requested priority; setting the main thread's QoS would not reach them.
func measure() async -> Measurement {
    let sampler = Sampler()
    let clock = ContinuousClock()
    var start = clock.now
    var last = await sampler.snapshot()
    let cold = clock.now - start
    for _ in 0..<20 { last = await sampler.snapshot() }  // warm-up, not timed
    var timings: [Duration] = []
    timings.reserveCapacity(passes)
    for _ in 0..<passes {
        if pauseMs > 0 { usleep(useconds_t(pauseMs * 1000)) }
        start = clock.now
        last = await sampler.snapshot()
        timings.append(clock.now - start)
    }
    return Measurement(
        cold: cold, timings: timings.sorted(), last: last,
        coalitionTotalsAvailable: await sampler.coalitionTotalsAvailable)
}

// Wait with a semaphore, not `await`: awaiting the task from the main thread would raise its priority to the
// main thread's (seen: background and utility passes ran at default).
final class Box: @unchecked Sendable { var value: Measurement? }
let box = Box()
let done = DispatchSemaphore(value: 0)
Task.detached(priority: priority) {
    box.value = await measure()
    done.signal()
}
done.wait()
let result = box.value!
let cold = result.cold, timings = result.timings, last = result.last
let p95 = timings[Int(Double(timings.count - 1) * 0.95)]

/// The Mac model identifier, e.g. "Mac15,6"; bench.json's "machine" field (AGENTS.md).
func machineModel() -> String {
    var size = 0
    guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
    var bytes = [UInt8](repeating: 0, count: size)
    guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return "unknown" }
    return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
}

print("machine: \(machineModel()), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
let processes = last.processes
let readable = processes.filter { $0.usage != nil }.count
print(
    "processes: \(processes.count) (with numbers: \(readable), other users' shown as \"—\": \(processes.count - readable))"
)
let available = result.coalitionTotalsAvailable
print("coalition totals: \(available ? "available" : "UNAVAILABLE"), \(last.coalitions.count) coalitions")
print("priority: \(qos), pause: \(pauseMs) ms")
print("first pass: \(ms(cold))")
print("passes: \(passes)  p50 \(ms(timings[timings.count / 2]))  p95 \(ms(p95))  max \(ms(timings.last!))")
if pauseMs == 0 {
    let ok = p95 < .milliseconds(5)
    print(ok ? "P5 PASS" : "P5 FAIL (budget 5 ms p95)")
    exit(ok ? 0 : 1)
} else {
    print("(informational: P5 is defined on back-to-back passes)")
}
