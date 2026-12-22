// SPDX-License-Identifier: GPL-3.0-only
import Dispatch
import Synchronization

/// Answers that take a system call and then stay the same (a user's name, a bundle's ID), looked up once each on a
/// background queue so that the main thread never waits for one. A table asks with `known`, draws without the
/// answers it does not have yet, and is told through `observe` when more have arrived.
public final class BackgroundLookup<Key: Hashable & Sendable, Value: Sendable>: Sendable {
    private struct State {
        var values: [Key: Value] = [:]
        /// Every key asked for, so each is looked up once.
        var asked = Set<Key>()
        var waiting: [Key] = []
        var loading = false
        /// Answers have arrived that the observers have not been told about.
        var news = false
    }

    private struct Observer {
        weak var owner: AnyObject?
        let changed: @MainActor () -> Void
    }

    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "BackgroundLookup", qos: .userInitiated)
    private let lookUp: @Sendable (Key) -> Value
    @MainActor private var observers: [ObjectIdentifier: Observer] = [:]

    /// The longest an answer waits to be shown together with others still being looked up: a slow one (a directory
    /// server that does not respond) does not hold back the rest.
    private static var patience: DispatchTimeInterval { .milliseconds(100) }

    public init(_ lookUp: @escaping @Sendable (Key) -> Value) {
        self.lookUp = lookUp
    }

    /// The answer, or nil until it is there; the first call for a key starts looking it up. Never waits for one.
    public func known(_ key: Key) -> Value? {
        let (value, start) = state.withLock { state -> (Value?, Bool) in
            if let value = state.values[key] { return (value, false) }
            guard state.asked.insert(key).inserted else { return (nil, false) }
            state.waiting.append(key)
            defer { state.loading = true }
            return (nil, !state.loading)
        }
        if start { queue.async { self.load() } }
        return value
    }

    /// The answer, looked up here and now if it is not known yet. Not for the main thread.
    public func value(_ key: Key) -> Value {
        if let value = state.withLock({ $0.values[key] }) { return value }
        let value = lookUp(key)
        state.withLock { $0.values[key] = value }
        return value
    }

    /// Calls `changed` when answers have arrived, once for all that arrive together, while `owner` exists.
    @MainActor
    public func observe(_ owner: AnyObject, changed: @escaping @MainActor () -> Void) {
        observers[ObjectIdentifier(owner)] = Observer(owner: owner, changed: changed)
    }

    /// Looks up what is waiting, and what is asked for meanwhile, until nothing is left.
    private func load() {
        while true {
            let batch = state.withLock { state -> [Key] in
                let batch = state.waiting
                state.waiting = []
                state.loading = !batch.isEmpty
                return batch
            }
            guard !batch.isEmpty else { return }
            for key in batch {
                let value = lookUp(key)
                let first = state.withLock { state in
                    state.values[key] = value
                    defer { state.news = true }
                    return !state.news
                }
                if first { DispatchQueue.main.asyncAfter(deadline: .now() + Self.patience) { self.notify() } }
            }
            DispatchQueue.main.async { self.notify() }
        }
    }

    /// Runs on the main queue, when a batch is done or its first untold answer has waited long enough.
    private func notify() {
        let news = state.withLock { state in
            defer { state.news = false }
            return state.news
        }
        guard news else { return }
        MainActor.assumeIsolated {
            observers = observers.filter { $0.value.owner != nil }
            for observer in observers.values { observer.changed() }
        }
    }
}
