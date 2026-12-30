// SPDX-License-Identifier: GPL-3.0-only
// taskman-bench
//
//   taskman-bench [--json] [--needs=all|processes|processes-no-threads|system] [passes] [pause-ms] [priority]
//       Budget P5: after 20 untimed warm-up passes, one sampler pass (`Sampler.snapshot()`: every process,
//       every coalition total and their rates) must stay under 5 ms p95. SPEC.md §5 defines P5 on back-to-back passes (pause 0, the default);
//       a pause of 1000 shows the app's real 1 s rhythm, which P3 budgets. priority: background, utility,
//       userInitiated (the task priority the passes run at; default: the program's own).
//       Each timed pass is a signpost interval ("samplerPass", subsystem io.github.criseda.taskman, category
//       bench) for Instruments; p50 and p95 are of those intervals. With --json the P5 result is printed on
//       stdout as one bench.json result object (scripts/bench.sh collects it) and the text report goes to stderr.
//       The report also gives the instructions a pass took: unlike its time, they do not depend on how busy the Mac is.
//       --needs sets what each pass reads (`SamplingNeeds`): all (the default, and P5's definition), processes
//       (the Processes tab: processes with thread counts, no coalition totals), processes-no-threads (the same
//       with the Threads column hidden), system (the Performance tab), a Details column's name in `ProcessColumn`
//       (all, and what that column needs), every-column. P5 is judged only with all.
//
//   taskman-bench coalitions <process-name>...
//       Prints the coalition totals of the named processes, for the manual Activity Monitor check
//       (docs/checks.md).
//
//   taskman-bench groups [app-name]...
//       Prints the live grouping (SPEC 4.1): the groups of each section, every member of the named apps with the
//       step that placed it, and what one grouping pass costs.
//
//   taskman-bench fixture <app-name>...
//       Prints a grouping fixture (Tests/TaskManKitTests/Fixtures) for the named running apps, with Finder and
//       a few macOS daemons. Review its `expected` groups before committing it.
//
//   taskman-bench system
//       Prints the memory breakdown as Activity Monitor's Memory tab shows it, the labelled cores and the
//       disk and network rates over one second, for the manual Activity Monitor check (docs/checks.md).
//
//   taskman-bench post-hotkey
//       Posts Ctrl+Shift+Esc as a keyboard event and prints {"signpost":"hotkey","t":<ns>}: the post time on the
//       clock of the app's signposts (`BenchClock`), the start of P7. Posting needs Accessibility permission for
//       the terminal; without it, exits 2 and posts nothing.
//
//   taskman-bench cputime <pid>
//       Prints "<cpu-ns> <clock-ns> <instructions>": the CPU time the process and its children (`nettop`) have used (user +
//       system), the time on `BenchClock`, and the instructions they ran, without those of children that have ended.
//       Two readings give P1 and P3: CPU used over time elapsed, exactly, where top's
//       1 s samples round and drift against the app's 1 s tick. Exits 1 if the process is gone.
//
//   taskman-bench film <app-name> [folder]
//       Times a launch from outside, for scripts/compare.sh: start it, then open the app. Prints
//       {"pid":…,"window":<ms>,"data":<ms>,"before":<ms>}, each from the process's creation: when its window came on
//       screen, the first picture with data in it, and the picture before that one. With a folder it saves the
//       pictures, to check by eye. Needs Screen Recording permission for the terminal.
import ApplicationServices
import Foundation
import TaskManKit
import os

func mebibytes(_ bytes: UInt64) -> String { String(format: "%.1f MiB", Double(bytes) / 1_048_576) }
func milliseconds(_ d: Duration) -> Double {
    Double(d.components.seconds) * 1e3 + Double(d.components.attoseconds) / 1e15
}
func ms(_ d: Duration) -> String { String(format: "%.2f ms", milliseconds(d)) }

/// What a process has used so far: CPU time in Mach ticks (docs/system-apis.md "CPU time units"), that of its children that
/// have ended, and the instructions it ran, which the kernel does not keep for ended children.
func resourceUse(of pid: pid_t) -> (ticks: UInt64, endedChildren: UInt64, instructions: UInt64)? {
    var usage = rusage_info_v4()
    let status = withUnsafeMutablePointer(to: &usage) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    guard status == 0 else { return nil }
    return (
        usage.ri_user_time + usage.ri_system_time, usage.ri_child_user_time + usage.ri_child_system_time,
        usage.ri_instructions
    )
}

final class Box<T>: @unchecked Sendable { var value: T? }

/// Runs `body` in a detached task of `priority` and waits for it with a semaphore, not `await`: awaiting the task
/// from the main thread would raise its priority to the main thread's (seen: background and utility passes ran
/// at default). It also keeps this file free of top-level `await`, which would make all of it async.
func runBlocking<T: Sendable>(priority: TaskPriority?, _ body: @escaping @Sendable () async -> T) -> T {
    let box = Box<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached(priority: priority) {
        box.value = await body()
        done.signal()
    }
    done.wait()
    return box.value!
}

var args = Array(CommandLine.arguments.dropFirst())
let json = args.contains("--json")
args.removeAll { $0 == "--json" }
let needsName = args.first { $0.hasPrefix("--needs=") }.map { String($0.dropFirst("--needs=".count)) } ?? "all"
args.removeAll { $0.hasPrefix("--needs=") }
let needs: SamplingNeeds
switch needsName {
case "all": needs = .everything
case "processes": needs = SamplingNeeds(processes: true, details: .threadCounts, coalitions: .none)
case "processes-no-threads": needs = SamplingNeeds(processes: true, coalitions: .none)
case "system": needs = .systemOnly
case "every-column":
    needs = SamplingNeeds(
        processes: true, details: ProcessColumn.allCases.reduce(into: []) { $0.formUnion($1.details) },
        coalitions: .all)
case let name where ProcessColumn(rawValue: name) != nil:
    needs = SamplingNeeds(
        processes: true, details: ProcessColumn(rawValue: name)!.details.union(.threadCounts), coalitions: .all)
default:
    FileHandle.standardError.write(Data("unknown --needs value: \(needsName)\n".utf8))
    exit(2)
}

/// The text report: on stdout, or on stderr when stdout carries the JSON result.
func report(_ line: String) {
    if json { FileHandle.standardError.write(Data((line + "\n").utf8)) } else { print(line) }
}

if args.first == "groups" {
    printGroups(names: Array(args.dropFirst()))
    exit(0)
}
if args.first == "fixture" {
    do { try printFixture(names: Array(args.dropFirst())) } catch {
        FileHandle.standardError.write(Data("fixture: \(error)\n".utf8))
        exit(1)
    }
    exit(0)
}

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
                + mebibytes(u.footprintBytes).padding(toLength: 19, withPad: " ", startingAt: 0)
                + "\(members[id]?.count ?? 0)")
    }
    exit(0)
}

if args.first == "system" {
    let snapshot = runBlocking(priority: nil) {
        let sampler = Sampler()
        _ = await sampler.snapshot()
        try? await Task.sleep(for: .seconds(1))
        return await sampler.snapshot()
    }
    guard let memory = snapshot.system.memory, let rates = snapshot.systemRates else {
        print("system data unavailable")
        exit(1)
    }
    // Activity Monitor's Memory tab shows GB of 2^30 bytes.
    let gib = { (bytes: UInt64) in String(format: "%.2f GB", Double(bytes) / 1_073_741_824) }
    print("Physical Memory  \(gib(memory.totalBytes))")
    print("Memory Used      \(gib(memory.usedBytes))")
    print("  App Memory     \(gib(memory.appBytes))")
    print("  Wired Memory   \(gib(memory.wiredBytes))")
    print("  Compressed     \(gib(memory.compressedBytes))")
    print("Cached Files     \(gib(memory.cachedBytes))")
    print("Pressure         \(memory.pressure.map { "\($0)" } ?? "unknown")")
    let kinds = snapshot.system.coreKinds?.map(\.rawValue) ?? Array(repeating: "?", count: rates.corePercents.count)
    let cores = zip(kinds, rates.corePercents).map { String(format: "%@ %.0f%%", $0, $1) }
    print("Cores            \(cores.joined(separator: "  "))")
    print(String(format: "CPU total        %.1f %%", rates.totalCPUPercent ?? -1))
    print(
        String(
            format: "Disk             %.1f KB/s read, %.1f KB/s written", rates.diskReadBytesPerSecond / 1024,
            rates.diskWriteBytesPerSecond / 1024))
    print(
        String(
            format: "Network          %.1f KB/s received, %.1f KB/s sent (%@)",
            rates.networkReceivedBytesPerSecond / 1024, rates.networkSentBytesPerSecond / 1024,
            snapshot.system.interfaces.keys.sorted().joined(separator: ", ")))
    exit(0)
}

if args.first == "cputime" {
    guard args.count == 2, let pid = pid_t(args[1]) else {
        FileHandle.standardError.write(Data("usage: taskman-bench cputime <pid>\n".utf8))
        exit(1)
    }
    guard let own = resourceUse(of: pid) else { exit(1) }
    // `nettop`, which TaskMan runs for the Network columns, is part of what TaskMan costs.
    var children = [pid_t](repeating: 0, count: 64)
    let count = Int(proc_listchildpids(pid, &children, Int32(children.count * MemoryLayout<pid_t>.size)))
    let processes = [own] + children.prefix(max(0, count)).compactMap(resourceUse)
    let all = processes.reduce(0) { $0 + $1.ticks + $1.endedChildren }
    let instructions = processes.reduce(0) { $0 + $1.instructions }
    var timebase = mach_timebase_info_data_t()
    mach_timebase_info(&timebase)
    let cpu =
        all / UInt64(timebase.denom) * UInt64(timebase.numer)
        + all % UInt64(timebase.denom) * UInt64(timebase.numer) / UInt64(timebase.denom)
    print("\(cpu) \(BenchClock.now()) \(instructions)")
    exit(0)
}

if args.first == "film" {
    guard args.count == 2 || args.count == 3 else {
        FileHandle.standardError.write(Data("usage: taskman-bench film <app-name> [folder]\n".utf8))
        exit(1)
    }
    WindowFilm.run(owner: args[1], folder: args.count == 3 ? args[2] : nil)
}
if args.first == "post-hotkey" {
    guard AXIsProcessTrusted() else {
        FileHandle.standardError.write(
            Data(
                "post-hotkey: posting key events needs Accessibility permission for this terminal (System Settings → Privacy & Security → Accessibility)\n"
                    .utf8))
        exit(2)
    }
    let escape: CGKeyCode = 0x35  // kVK_Escape
    let source = CGEventSource(stateID: .hidSystemState)
    guard let down = CGEvent(keyboardEventSource: source, virtualKey: escape, keyDown: true),
        let up = CGEvent(keyboardEventSource: source, virtualKey: escape, keyDown: false)
    else { exit(1) }
    down.flags = [.maskControl, .maskShift]
    up.flags = [.maskControl, .maskShift]
    let t = BenchClock.now()
    down.post(tap: .cghidEventTap)
    up.post(tap: .cghidEventTap)
    print("{\"signpost\":\"hotkey\",\"t\":\(t)}")
    // Events posted by a process that exits at once never arrive (seen 2026-12-22, macOS 27.3). `t` is from before.
    usleep(50_000)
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
    /// The mean of the timed passes, in millions; nil where the kernel counts none, as in a virtual machine.
    var instructions: Double?
    var last: Snapshot
    var coalitionTotalsAvailable: Bool
}

let signposter = OSSignposter(subsystem: "io.github.criseda.taskman", category: "bench")

/// A pass is what the app does each tick: `Sampler.snapshot()` through the actor, rates included.
/// The actor runs each pass at the priority of the task that asks for it, so the passes run in a task of the
/// requested priority; setting the main thread's QoS would not reach them.
func measure() async -> Measurement {
    let sampler = Sampler()
    await sampler.setNeeds(needs)
    let clock = ContinuousClock()
    var start = clock.now
    var last = await sampler.snapshot()
    let cold = clock.now - start
    for _ in 0..<20 { last = await sampler.snapshot() }  // warm-up, not timed
    var timings: [Duration] = []
    timings.reserveCapacity(passes)
    let before = resourceUse(of: getpid())?.instructions ?? 0
    for _ in 0..<passes {
        if pauseMs > 0 { usleep(useconds_t(pauseMs * 1000)) }
        // The interval encloses the timed region, so the signpost's own cost stays out of the timing.
        let interval = signposter.beginInterval("samplerPass")
        start = clock.now
        last = await sampler.snapshot()
        timings.append(clock.now - start)
        signposter.endInterval("samplerPass", interval)
    }
    let instructions = (resourceUse(of: getpid())?.instructions ?? 0) - before
    return Measurement(
        cold: cold, timings: timings.sorted(),
        instructions: instructions > 0 ? Double(instructions) / Double(passes) / 1e6 : nil, last: last,
        coalitionTotalsAvailable: await sampler.coalitionTotalsAvailable)
}

let result = runBlocking(priority: priority) { await measure() }
let cold = result.cold, timings = result.timings, last = result.last
let p95 = timings[Int(Double(timings.count - 1) * 0.95)]

/// The Mac model identifier, e.g. "Mac15,6"; bench.json's "machine" field (docs/benchmarks.md).
func machineModel() -> String {
    var size = 0
    guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
    var bytes = [UInt8](repeating: 0, count: size)
    guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return "unknown" }
    return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
}

report("machine: \(machineModel()), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
let processes = last.processes
let readable = processes.filter { $0.usage != nil }.count
report(
    "processes: \(processes.count) (with numbers: \(readable), other users' shown as \"—\": \(processes.count - readable))"
)
let available = result.coalitionTotalsAvailable
report("coalition totals: \(available ? "available" : "UNAVAILABLE"), \(last.coalitions.count) coalitions")
report("priority: \(qos), pause: \(pauseMs) ms, needs: \(needsName)")
report("first pass: \(ms(cold))")
report("passes: \(passes)  p50 \(ms(timings[timings.count / 2]))  p95 \(ms(p95))  max \(ms(timings.last!))")
let work = result.instructions.map { String(format: "%.2f", $0) }
report("work: \(work.map { "\($0) million instructions a pass" } ?? "not counted on this machine")")
if pauseMs == 0 && needs == .everything {
    let budget = 5.0
    let ok = milliseconds(p95) < budget
    report(ok ? "P5 PASS" : "P5 FAIL (budget \(budget) ms p95)")
    if json {
        let value = (milliseconds(p95) * 100).rounded() / 100
        let extra = work.map { ",\"work\":{\"value\":\($0),\"unit\":\"million instructions a pass\"}" } ?? ""
        print("{\"id\":\"P5\",\"value\":\(value),\"unit\":\"ms\",\"budget\":\(budget),\"pass\":\(ok)\(extra)}")
    }
    exit(ok ? 0 : 1)
} else {
    report("(informational: P5 is defined on back-to-back passes that read everything)")
    if json {
        report("--json reports P5 only, which needs pause 0 and --needs=all")
        exit(1)
    }
}
