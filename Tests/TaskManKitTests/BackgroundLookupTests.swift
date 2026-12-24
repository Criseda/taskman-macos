// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Dispatch
import Synchronization
import Testing

@testable import TaskManKit

@Suite("Background lookups", .timeLimit(.minutes(1)))
@MainActor
struct BackgroundLookupTests {
    /// Lets the test wait for the lookup's calls to its observer.
    final class Watcher {
        let calls: AsyncStream<Void>
        private let continuation: AsyncStream<Void>.Continuation

        init() { (calls, continuation) = AsyncStream.makeStream(of: Void.self) }

        func called() { continuation.yield() }
    }

    @Test("asking never waits; the answers arrive together, looked up once each and off the main thread")
    func loads() async {
        let gate = DispatchSemaphore(value: 0)
        let lookedUp = Mutex<[Int]>([])
        let onMain = Mutex(false)
        let lookup = BackgroundLookup<Int, String> { key in
            gate.wait()
            lookedUp.withLock { $0.append(key) }
            if pthread_main_np() != 0 { onMain.withLock { $0 = true } }
            return "\(key)"
        }
        let watcher = Watcher()
        lookup.observe(watcher) { [weak watcher] in watcher?.called() }

        // The lookup cannot finish yet, so these return only because they do not wait for it.
        for key in [1, 2, 3, 1, 2] { #expect(lookup.known(key) == nil) }
        for _ in 1...3 { gate.signal() }
        var calls = watcher.calls.makeAsyncIterator()
        while [1, 2, 3].contains(where: { lookup.known($0) == nil }) { await calls.next() }

        #expect([1, 2, 3].map { lookup.known($0) } == ["1", "2", "3"])
        #expect(lookedUp.withLock { $0.sorted() } == [1, 2, 3])
        #expect(!onMain.withLock { $0 })
    }

    @Test("a slow answer does not hold back the ones before it")
    func slowAnswer() async {
        let gates = (0...2).map { _ in DispatchSemaphore(value: 0) }
        let lookup = BackgroundLookup<Int, Int> { key in
            gates[key].wait()
            return key
        }
        let watcher = Watcher()
        lookup.observe(watcher) { [weak watcher] in watcher?.called() }
        var calls = watcher.calls.makeAsyncIterator()

        for key in 0...2 { #expect(lookup.known(key) == nil) }
        // Each answer is announced although the next one is still being looked up.
        for key in 0...2 {
            gates[key].signal()
            repeat { await calls.next() } while lookup.known(key) == nil
            if key < 2 { #expect(lookup.known(key + 1) == nil) }
        }
    }

    @Test("an answer that means none counts as known; value(_:) waits and shares the answers")
    func values() {
        let count = Mutex(0)
        let lookup = BackgroundLookup<Int, String?> { _ in
            count.withLock { $0 += 1 }
            return nil
        }
        #expect(lookup.value(1) == nil)
        #expect(lookup.known(1) == .some(nil))
        #expect(lookup.value(1) == nil)
        #expect(count.withLock { $0 } == 1)
    }

    @Test("an answer with a lifetime is looked up again, stands meanwhile, and is news only if it changed")
    func lifetime() async {
        let answers = Mutex(["old", "old", "new"])
        let count = Mutex(0)
        let lookup = BackgroundLookup<Int, String>(lifetime: .zero) { _ in
            count.withLock { $0 += 1 }
            return answers.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] }
        }
        let watcher = Watcher()
        let calls = Mutex(0)
        lookup.observe(watcher) { [weak watcher] in
            calls.withLock { $0 += 1 }
            watcher?.called()
        }
        var iterator = watcher.calls.makeAsyncIterator()
        #expect(lookup.known(1) == nil)
        await iterator.next()
        #expect(lookup.known(1) == "old")
        while count.withLock({ $0 }) < 3 {
            #expect(lookup.known(1) != nil)
            await Task.yield()
        }
        await iterator.next()
        #expect(lookup.known(1) == "new")
        // The first answer and the changed one; the same again was none.
        #expect(calls.withLock { $0 } == 2)
    }

    @Test("an answer that was found by waiting for it is still news to those who asked before")
    func foundMeanwhile() async {
        let gate = DispatchSemaphore(value: 0)
        let isFirst = Mutex(true)
        let lookup = BackgroundLookup<Int, Int> { key in
            if isFirst.withLock({ first in
                defer { first = false }; return first
            }) {
                gate.wait()
            }
            return key
        }
        let watcher = Watcher()
        lookup.observe(watcher) { [weak watcher] in watcher?.called() }
        #expect(lookup.known(1) == nil)
        while isFirst.withLock({ $0 }) { await Task.yield() }
        #expect(lookup.value(1) == 1)
        gate.signal()
        var iterator = watcher.calls.makeAsyncIterator()
        await iterator.next()
        #expect(lookup.known(1) == 1)
    }
}
