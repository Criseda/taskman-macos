// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Testing

@testable import TaskManKit

@Suite("ProcessSampler")
struct ProcessSamplerTests {
    let samples = ProcessSampler().sample()

    @Test("reads full numbers for this test process")
    func ownProcess() throws {
        let me = try #require(samples.first { $0.pid == getpid() })
        #expect(me.uid == getuid())
        let usage = try #require(me.usage)
        #expect(usage.footprintBytes > 1_000_000)
        #expect(usage.cpuTimeNanos > 0)
        #expect((usage.threadCount ?? 0) >= 1)
        #expect(me.coalitionID != nil)
        #expect(me.responsiblePID != nil)
        #expect(me.path?.hasPrefix("/") == true)
    }

    @Test("gives other users' processes identity but no numbers (shown as \"—\")")
    func otherUsersHaveNoUsage() throws {
        let launchd = try #require(samples.first { $0.pid == 1 })
        #expect(launchd.uid == 0)
        #expect(launchd.name == "launchd")
        #expect(launchd.usage == nil)
        #expect(launchd.responsiblePID == nil)
        #expect(launchd.coalitionID != nil)

        let others = samples.filter { $0.uid != getuid() }
        #expect(!others.isEmpty)
        #expect(others.allSatisfy { $0.usage == nil })
    }

    @Test("reads numbers for nearly all of the current user's processes")
    func ownCoverage() {
        // A process can exit between listing and reading; allow a few misses.
        let own = samples.filter { $0.uid == getuid() }
        let read = own.filter { $0.usage != nil }
        #expect(own.count > 10)
        #expect(Double(read.count) >= Double(own.count) * 0.95, "\(read.count) of \(own.count)")
    }

    @Test("every process has a resource coalition")
    func coalitionCoverage() {
        let without = samples.filter { $0.coalitionID == nil }
        #expect(Double(without.count) <= Double(samples.count) * 0.01, "\(without.map(\.name))")
    }

    @Test("CPU time is converted to nanoseconds, not left in Mach ticks")
    func cpuTimeUnits() throws {
        // Burn about 50 ms of CPU, then check the counter moved by a plausible number of nanoseconds.
        let sampler = ProcessSampler()
        let before = try #require(sampler.sample().first { $0.pid == getpid() }?.usage).cpuTimeNanos
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        var spins: UInt64 = 0
        while clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start < 50_000_000 { spins &+= 1 }
        let after = try #require(sampler.sample().first { $0.pid == getpid() }?.usage).cpuTimeNanos
        let delta = after - before
        #expect(delta >= 45_000_000, "delta \(delta) ns after \(spins) spins")
        #expect(delta < 5_000_000_000)
    }

    /// The sampler reads `RUSAGE_INFO_V2` (docs/system-apis.md). This fails, to compile or to pass, if a
    /// field it uses is missing from V2 or reports something other than the newest version does.
    @Test("rusage V2 has every field the sampler uses, with the values V6 reports")
    func rusageV2Fields() throws {
        func read<T>(_ flavor: Int32, _ value: T) -> T? {
            var info = value
            let r = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), flavor, $0) }
            }
            return r == 0 ? info : nil
        }
        let v2 = try #require(read(RUSAGE_INFO_V2, rusage_info_v2()))
        let v6 = try #require(read(RUSAGE_INFO_V6, rusage_info_v6()))
        // The fields `ProcessSampler.readUsage` uses. V6 is read second, so counters may only have grown.
        let cpu2 = v2.ri_user_time + v2.ri_system_time, cpu6 = v6.ri_user_time + v6.ri_system_time
        #expect(cpu2 > 0)
        #expect(cpu6 >= cpu2 && MachTime.nanos(fromTicks: cpu6 - cpu2) < 50_000_000, "\(cpu2) vs \(cpu6)")
        #expect(v2.ri_phys_footprint > 1_000_000)
        let footprintGap =
            max(v2.ri_phys_footprint, v6.ri_phys_footprint) - min(v2.ri_phys_footprint, v6.ri_phys_footprint)
        #expect(footprintGap < 4 << 20, "\(v2.ri_phys_footprint) vs \(v6.ri_phys_footprint)")
        #expect(v6.ri_diskio_bytesread >= v2.ri_diskio_bytesread)
        #expect(v6.ri_diskio_byteswritten >= v2.ri_diskio_byteswritten)
        #expect(v2.ri_proc_start_abstime > 0)
        #expect(v2.ri_proc_start_abstime == v6.ri_proc_start_abstime)
    }

    @Test("thread counts are read only when asked for")
    func threadCountsOnRequest() throws {
        let sampler = ProcessSampler()
        let without = try #require(sampler.sample(details: []).first { $0.pid == getpid() }?.usage)
        #expect(without.threadCount == nil)
        let with = try #require(sampler.sample(details: .threadCounts).first { $0.pid == getpid() }?.usage)
        #expect((with.threadCount ?? 0) >= 1)
    }

    @Test("what only some columns show is read only when asked for")
    func detailsOnRequest() throws {
        let sampler = ProcessSampler()
        let plain = sampler.sample(details: [])
        #expect(plain.allSatisfy { $0.state == nil && $0.commandLine == nil })
        #expect(plain.allSatisfy { $0.isTranslated == nil && $0.preventsSleep == nil })
        #expect(plain.allSatisfy { $0.gpuNanos == nil && $0.networkBytes == nil })
        #expect(plain.allSatisfy { $0.gpu == .notRead && $0.network == .notRead })
        let all = sampler.sample(details: [.state, .commandLine, .translation, .sleepPrevention])
        let me = try #require(all.first { $0.pid == getpid() })
        #expect(me.state == .running)
        let program = try #require(CommandLine.arguments.first)
        #expect(me.commandLine?.contains(program) == true)
        #expect(me.isTranslated == false)
        // Command lines of other users' processes are refused; the rest is known for all.
        let launchd = try #require(all.first { $0.pid == 1 })
        #expect(launchd.commandLine == nil)
        #expect(launchd.state == .running)
        #expect(launchd.isTranslated == false)
        #expect(launchd.preventsSleep == false)
        // macOS tells of the user's own connections only.
        let network = sampler.sample(details: .network)
        #expect(network.first { $0.pid == 1 }?.network == .unavailable)
        if PrivateAPI.NetworkStatistics.isAllowed {
            #expect(network.first { $0.pid == getpid() }?.networkBytes != nil)
        }
    }

    @Test("a stopped process is suspended until it continues, and shows its arguments", .timeLimit(.minutes(1)))
    func suspended() async throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["60"]
        try child.run()
        let pid = child.processIdentifier
        defer { kill(pid, SIGKILL) }
        let sampler = ProcessSampler()
        func wait(for state: ProcessState) async throws -> ProcessSample {
            while true {
                let sample = try #require(
                    sampler.sample(details: [.state, .commandLine]).first { $0.pid == pid })
                if sample.state == state { return sample }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        #expect(try await wait(for: .running).commandLine == "/bin/sleep 60")
        kill(pid, SIGSTOP)
        _ = try await wait(for: .suspended)
        kill(pid, SIGCONT)
        _ = try await wait(for: .running)
    }

    @Test(
        "a process that calls exec gets its new name and path within one recheck period", .timeLimit(.minutes(1)))
    func execRefreshesIdentity() async throws {
        let sampler = ProcessSampler()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/bash")
        // It calls exec when told to, not after a set time: a slow CI runner missed the moment (2026-12-22).
        child.arguments = ["-c", "read -r; exec /bin/sleep 60"]
        let input = Pipe()
        child.standardInput = input
        try child.run()
        defer { child.terminate() }
        let pid = child.processIdentifier

        let before = try #require(sampler.sample().first { $0.pid == pid })
        #expect(before.name == "bash")
        try input.fileHandleForWriting.write(contentsOf: Data("\n".utf8))
        // A new sampler has nothing cached, so it sees the new name as soon as exec is done.
        while ProcessSampler().sample().first(where: { $0.pid == pid })?.name != "sleep" {
            try await Task.sleep(for: .milliseconds(10))
        }
        // The cache is re-read a tenth at a time, so the new identity shows within `recheckPeriod` passes.
        var after = try #require(sampler.sample().first { $0.pid == pid })
        for _ in 1..<ProcessSampler.recheckPeriod where after.name != "sleep" {
            after = try #require(sampler.sample().first { $0.pid == pid })
        }
        #expect(after.name == "sleep")
        #expect(after.path == "/bin/sleep")
    }

    @Test(
        "a program that starts itself again with other arguments shows them within `detailsPeriod` passes",
        .timeLimit(.minutes(1)))
    func execRefreshesCommandLine() async throws {
        let sampler = ProcessSampler()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/bash")
        child.arguments = ["-c", "read -r; exec /bin/bash -c 'read -r' again"]
        let input = Pipe()
        child.standardInput = input
        try child.run()
        defer { child.terminate() }
        let pid = child.processIdentifier
        // None for a moment while it starts: macOS refuses its arguments until `exec` is done.
        func line(_ sampler: ProcessSampler) -> String? {
            sampler.sample(details: .commandLine).first { $0.pid == pid }?.commandLine
        }

        while line(sampler) == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(line(sampler)?.hasSuffix(" again") == false)
        try input.fileHandleForWriting.write(contentsOf: Data("\n".utf8))
        while line(ProcessSampler())?.hasSuffix(" again") != true { try await Task.sleep(for: .milliseconds(10)) }
        var after = line(sampler)
        for _ in 1..<ProcessSampler.detailsPeriod where after?.hasSuffix(" again") != true { after = line(sampler) }
        #expect(after?.hasSuffix(" again") == true)
    }
}
