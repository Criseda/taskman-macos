// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A table's rows as a tree, and what a table must do to get from one tree to the next. Both process lists are
/// trees: sections, groups and members on the Processes page, parents and children on the Details page.
public struct RowTree<ID: Hashable & Sendable>: Sendable {
    /// Every row in display order.
    public let rows: [ID]
    public let roots: [ID]
    private let childrenOf: [ID: [ID]]
    /// The parent of each row that has one.
    private let parentOf: [ID: ID]

    public init() { self.init([]) }

    /// - rows: in display order, each row's children right after it and one level deeper; the first level is 0.
    public init(_ rows: [(id: ID, depth: Int)]) {
        var roots: [ID] = []
        var childrenOf: [ID: [ID]] = [:]
        var parentOf: [ID: ID] = [:]
        var path: [ID] = []
        for (id, depth) in rows {
            path.removeLast(max(0, path.count - depth))
            if let parent = path.last {
                childrenOf[parent, default: []].append(id)
                parentOf[id] = parent
            } else {
                roots.append(id)
            }
            path.append(id)
        }
        self.rows = rows.map(\.id)
        self.roots = roots
        self.childrenOf = childrenOf
        self.parentOf = parentOf
    }

    /// The rows directly under `id`; the first level for nil.
    public func children(of id: ID?) -> [ID] {
        guard let id else { return roots }
        return childrenOf[id] ?? []
    }

    /// What turns a table that shows `old` into one that shows this tree, without drawing rows again that only change
    /// places. The first rows, and a row that changes parent, need a reload: within one batch of updates the row would
    /// be inserted under its new parent while still under the old one, and an outline holds each row in one place only.
    ///
    /// - limit: the most moves and inserts within one level; past it, reloading everything under it is cheaper.
    public func update(from old: RowTree, limit: Int) -> RowTreeUpdate<ID> {
        if old.roots == roots && old.childrenOf == childrenOf { return .levels([]) }
        guard !old.roots.isEmpty else { return .reload }
        let before = Set(old.rows)
        for id in rows where before.contains(id) && old.parentOf[id] != parentOf[id] { return .reload }

        var levels: [RowTreeUpdate<ID>.Level] = []
        var reloaded = Set<ID>()
        func compare(_ parent: ID?) {
            let (then, now) = (old.children(of: parent), children(of: parent))
            guard then != now else { return }
            if then.isEmpty {
                levels.append(.init(parent: parent, change: .insertAll(now.count)))
            } else if let moves = RowMoves(from: then, to: now, limit: limit) {
                levels.append(.init(parent: parent, change: .moves(moves)))
            } else {
                levels.append(.init(parent: parent, change: .reload))
                if let parent { reloaded.insert(parent) }
            }
        }
        compare(nil)
        if levels.first?.change == .reload { return .reload }  // the first level is the whole table
        for id in rows where before.contains(id) {  // a row that is new brings its children with it
            // So does a row under one that is loaded again: changing its children too would change them twice.
            if let parent = parentOf[id], reloaded.contains(parent) { reloaded.insert(id) } else { compare(id) }
        }
        return .levels(levels)
    }
}

public enum RowTreeUpdate<ID: Hashable & Sendable>: Equatable {
    public struct Level: Equatable {
        /// The row whose children change; nil for the first level.
        public let parent: ID?
        public let change: Change
    }

    public enum Change: Equatable {
        /// The parent had no children: this many are new.
        case insertAll(Int)
        case moves(RowMoves<ID>)
        /// Nearly every row moves: load everything under the parent again.
        case reload
    }

    /// Load the whole table again.
    case reload
    /// Change these levels, parents before their children. Empty if nothing changed.
    case levels([Level])
}

/// The table updates that turn one order of rows into another: rows to remove, then moves and inserts, in order.
/// Rows that only change places keep their views (and are not drawn again) when the table moves them.
public struct RowMoves<ID: Hashable>: Equatable {
    public enum Step: Equatable {
        case move(from: Int, to: Int)
        case insert(at: Int)
    }

    /// Indexes in the old order, removed first.
    public let removed: IndexSet
    /// Applied in order after the removal, each to the rows as the step before left them.
    public let moves: [Step]

    /// Nil if the change takes more than `limit` moves and inserts, or there were no rows: reloading the table is
    /// cheaper then.
    public init?(from old: [ID], to new: [ID], limit: Int) {
        guard !old.isEmpty else { return nil }
        let kept = Set(new)
        var removed = IndexSet()
        for (i, pid) in old.enumerated() where !kept.contains(pid) { removed.insert(i) }
        var current = old.enumerated().filter { !removed.contains($0.offset) }.map(\.element)
        var moves: [Step] = []
        for i in new.indices {
            if i < current.count && current[i] == new[i] { continue }
            if moves.count == limit { return nil }
            if i < current.count, let j = current[(i + 1)...].firstIndex(of: new[i]) {
                moves.append(.move(from: j, to: i))
                current.insert(current.remove(at: j), at: i)
            } else {
                moves.append(.insert(at: i))
                current.insert(new[i], at: i)
            }
        }
        self.removed = removed
        self.moves = moves
    }

    /// `old` with the steps applied, as the table applies them; `new` stands in for inserted rows.
    public func apply(to old: [ID], inserting new: [ID]) -> [ID] {
        var rows = old.enumerated().filter { !removed.contains($0.offset) }.map(\.element)
        for step in moves {
            switch step {
            case .move(let from, let to): rows.insert(rows.remove(at: from), at: to)
            case .insert(let at): rows.insert(new[at], at: at)
            }
        }
        return rows
    }
}
