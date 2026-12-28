// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing

@testable import TaskManKit

@Suite("Rows as a tree, and the changes a table makes")
struct RowTreeTests {
    /// Sections "A" and "B", with groups and members.
    private let old = RowTree([
        ("A", 0), ("a1", 1), ("x", 2), ("y", 2), ("a2", 1), ("B", 0), ("b1", 1),
    ])

    @Test("rows nest by depth, and a row can end several levels at once")
    func nesting() {
        #expect(old.roots == ["A", "B"])
        #expect(old.children(of: nil) == ["A", "B"])
        #expect(old.children(of: "A") == ["a1", "a2"])
        #expect(old.children(of: "a1") == ["x", "y"])
        #expect(old.children(of: "x") == [])
        #expect(old.children(of: "B") == ["b1"])
        #expect(old.children(of: "gone") == [])
    }

    @Test("nothing changed: nothing to do; the first rows: load the table")
    func noneAndFirst() {
        #expect(old.update(from: old, limit: 200) == .levels([]))
        #expect(RowTree<String>().update(from: RowTree(), limit: 200) == .levels([]))
        #expect(old.update(from: RowTree(), limit: 200) == .reload)
    }

    @Test("a row that changes parent, or gains or loses one, reloads the table")
    func changesParent() {
        #expect(RowTree([("A", 0), ("a1", 1), ("B", 0), ("a2", 1)]).update(from: old, limit: 200) == .reload)
        #expect(RowTree([("A", 0), ("a1", 1), ("a2", 1), ("x", 1)]).update(from: old, limit: 200) == .reload)
        #expect(RowTree([("A", 0), ("B", 0), ("b1", 0)]).update(from: old, limit: 200) == .reload)
    }

    @Test("a group that opens gets its members; a new row brings its own")
    func opens() {
        let new = RowTree([
            ("A", 0), ("a1", 1), ("x", 2), ("y", 2), ("a2", 1), ("z", 2), ("B", 0), ("b1", 1), ("b2", 1), ("w", 2),
        ])
        #expect(
            new.update(from: old, limit: 200)
                == .levels([
                    .init(parent: "a2", change: .insertAll(1)),
                    .init(parent: "B", change: .moves(RowMoves(from: ["b1"], to: ["b1", "b2"], limit: 200)!)),
                ]))
    }

    @Test("too many moves reload that level only, with everything under it, and nothing under it changes twice")
    func reloadsLevel() {
        let new = RowTree([
            ("A", 0), ("a2", 1), ("a1", 1), ("y", 2), ("x", 2), ("B", 0), ("b0", 1), ("b1", 1),
        ])
        #expect(
            new.update(from: old, limit: 0)
                == .levels([.init(parent: "A", change: .reload), .init(parent: "B", change: .reload)]))
    }

    @Test("too many moves on the first level reload the table")
    func reloadsTable() {
        let new = RowTree([("B", 0), ("b1", 1), ("A", 0), ("a1", 1), ("x", 2), ("y", 2), ("a2", 1)])
        #expect(new.update(from: old, limit: 0) == .reload)
        #expect(
            new.update(from: old, limit: 1)
                == .levels([.init(parent: nil, change: .moves(RowMoves(from: ["A", "B"], to: ["B", "A"], limit: 1)!))]))
    }

    @Test("the changes turn any tree into any other")
    func randomTrees() {
        var reloads = 0
        for _ in 0..<2_000 {
            let from = Self.random(), to = Self.random()
            switch to.update(from: from, limit: Int.random(in: 0...12)) {
            case .reload: reloads += 1
            case .levels(let levels):
                var table = Outline(from)
                for level in levels { table.apply(level, showing: to) }
                #expect(table.rows(under: nil) == to.rows)
            }
        }
        #expect(reloads < 1_600)
    }

    @Test("between any two steps, the data source has the rows the outline has")
    func progress() {
        for _ in 0..<300 {
            let from = Self.random(), to = Self.random()
            guard case .levels(let levels) = to.update(from: from, limit: Int.random(in: 0...12)) else { continue }
            var progress = RowTreeProgress(from: from, to: to, levels: levels)
            var table = Outline(from)
            func check() {
                for id in [nil] + table.rows(under: nil) {
                    #expect(progress.children(of: id) == table.children[id] ?? [])
                }
            }
            check()
            for level in levels {
                let parent = level.parent
                guard case .moves(let moves) = level.change else {
                    progress.finish(parent)
                    table.apply(level, showing: to)
                    check()
                    continue
                }
                progress.remove(moves.removed, under: parent)
                for index in moves.removed.reversed() { table.children[parent]?.remove(at: index) }
                check()
                for step in moves.moves {
                    progress.apply(step, under: parent)
                    switch step {
                    case .move(let from, let to):
                        let id = table.children[parent]!.remove(at: from)
                        table.children[parent]!.insert(id, at: to)
                    case .insert(let at):
                        let id = to.children(of: parent)[at]
                        table.children[parent]!.insert(id, at: at)
                        table.load(id, from: to)
                    }
                    check()
                }
            }
            #expect(table.rows(under: nil) == to.rows)
        }
    }

    /// Rows whose parents are fixed (a row's name starts with its parent's), some missing, in any order.
    private static func random() -> RowTree<String> {
        var rows: [(id: String, depth: Int)] = []
        func add(_ prefix: String, _ depth: Int) {
            for i in (0..<4).shuffled() where Int.random(in: 0..<4) > 0 {
                rows.append((prefix + "\(i)", depth))
                if depth < 3 { add(prefix + "\(i)", depth + 1) }
            }
        }
        add("", 0)
        return RowTree(rows)
    }

    /// What an outline does with the changes: it asks for the children of a row it did not have, or loads again.
    private struct Outline {
        var children: [String?: [String]] = [:]

        init(_ tree: RowTree<String>) { load(nil, from: tree) }

        mutating func load(_ id: String?, from tree: RowTree<String>) {
            children[id] = tree.children(of: id)
            for child in tree.children(of: id) { load(child, from: tree) }
        }

        mutating func apply(_ level: RowTreeUpdate<String>.Level, showing new: RowTree<String>) {
            let before = children[level.parent] ?? []
            let after = new.children(of: level.parent)
            switch level.change {
            case .reload: load(level.parent, from: new)
            case .insertAll(let count):
                #expect(before.isEmpty && count == after.count)
                load(level.parent, from: new)
            case .moves(let moves):
                children[level.parent] = moves.apply(to: before, inserting: after)
                for id in after where !before.contains(id) { load(id, from: new) }
            }
        }

        func rows(under id: String?) -> [String] {
            (children[id] ?? []).flatMap { [$0] + rows(under: $0) }
        }
    }

    @Test("row moves turn the old order into the new one, or give up past the limit")
    func rowMoves() throws {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            let old = (1...Int32.random(in: 1...60, using: &generator)).map { $0 }.shuffled(using: &generator)
            var new = old.filter { _ in Int.random(in: 0..<5, using: &generator) > 0 }
            new += (100..<Int32.random(in: 100...110, using: &generator)).map { $0 }
            new.shuffle(using: &generator)
            let moves = try #require(RowMoves(from: old, to: new, limit: 1_000))
            #expect(moves.apply(to: old, inserting: new) == new)
        }
        // One process overtaking the rest is one move; reversing 300 rows needs more than 200.
        #expect(RowMoves(from: [1, 2, 3, 4], to: [4, 1, 2, 3], limit: 200)?.moves == [.move(from: 3, to: 0)])
        #expect(RowMoves(from: Array(1...300), to: Array((1...300).reversed()), limit: 200) == nil)
        #expect(RowMoves(from: [], to: [1], limit: 200) == nil)
        #expect(
            RowMoves(from: [1, 2, 3], to: [1, 3], limit: 200) == RowMoves(from: [1, 2, 3], to: [1, 3], limit: 0))
    }

    @Test("the rows to open for a process are its parents, nearest first, and a circle of parents ends")
    func ancestors() {
        func process(_ pid: pid_t, _ ppid: pid_t) -> ProcessSample {
            ProcessSample(
                pid: pid, ppid: ppid, uid: 501, name: "p", path: nil, coalitionID: nil, responsiblePID: nil, usage: nil)
        }
        let list = [process(1, 0), process(20, 1), process(30, 20), process(40, 99), process(50, 60), process(60, 50)]
        let byPID = Dictionary(uniqueKeysWithValues: list.map { ($0.pid, $0) })
        #expect(ProcessListing.ancestors(of: 30, in: byPID) == [20, 1])
        #expect(ProcessListing.ancestors(of: 1, in: byPID) == [])
        #expect(ProcessListing.ancestors(of: 40, in: byPID) == [])
        #expect(ProcessListing.ancestors(of: 50, in: byPID) == [60])
        #expect(ProcessListing.ancestors(of: 7, in: byPID) == [])
    }
}
