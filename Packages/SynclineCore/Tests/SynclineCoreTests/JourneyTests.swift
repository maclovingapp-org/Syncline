import Foundation
import Testing
@testable import SynclineCore

/// Acceptance journey 1: Mirror, Two-way and Backup over trees with edits, deletions, renames and
/// conflicts on both sides; the preview matches what then happens.
@Suite("Journey 1: modes")
struct ModeJourneyTests {
    @Test("Mirror makes the right an exact copy and archives what it replaces or removes")
    func mirror() async throws {
        let f = try Fixture()
        try f.write(.left, "Docs/a.txt", "A")
        try f.write(.left, "Docs/b.txt", "B")
        try f.write(.left, "c.txt", "C")
        try f.write(.right, "Docs/a.txt", "old A", age: 7200)
        try f.write(.right, "extra.txt", "extra")
        try f.write(.right, "Stale/old.txt", "old")
        let task = f.task(.mirror)

        let (prepared, record) = try await f.sync(task)
        let ops = prepared.plan.operations()
        #expect(ops["Docs/a.txt"] == .replace)
        #expect(ops["Docs/b.txt"] == .copy)
        #expect(ops["c.txt"] == .copy)
        #expect(ops["extra.txt"] == .delete)
        #expect(ops["Stale/old.txt"] == .delete)
        #expect(ops["Stale"] == .delete)
        #expect(record.outcome == .success)
        #expect(record.copied == 2 && record.replaced == 1 && record.deleted == 2)

        #expect(f.contents(.right) == f.contents(.left))
        #expect(!f.exists(.right, "Stale"))
        let archived = f.archived(.right)
        #expect(archived["Docs/a.txt"] == "old A")
        #expect(archived["extra.txt"] == "extra")
        #expect(archived["Stale/old.txt"] == "old")

        // A second preview finds nothing to do.
        let again = try await f.engine.prepare(task)
        #expect(again.plan.items.isEmpty)
    }

    @Test("Mirror moves a renamed file and a renamed folder instead of copying them again")
    func mirrorRename() async throws {
        let f = try Fixture()
        try f.write(.left, "Photos/2024/one.jpg", String(repeating: "1", count: 5000))
        try f.write(.left, "Photos/2024/two.jpg", String(repeating: "2", count: 5000))
        try f.write(.left, "notes.txt", "notes")
        let task = f.task(.mirror)
        try await f.sync(task)
        let rightIDBefore = FileOps.lstatEntry(f.url(.right, "Photos/2024/one.jpg"))!.fileID

        try f.move(.left, "Photos/2024", "Photos/Trip 2024")
        try f.move(.left, "notes.txt", "Notes/notes renamed.txt")
        let (prepared, record) = try await f.sync(task)
        let moves = prepared.plan.items.filter { $0.operation == .move }
        #expect(Set(moves.map(\.path)) == ["Photos/Trip 2024", "Notes/notes renamed.txt"])
        #expect(prepared.plan.items.filter { $0.operation == .copy && $0.kind == .file }.isEmpty)
        #expect(record.outcome == .success)
        #expect(f.contents(.right) == f.contents(.left))
        // Same file on disk: it was moved, not copied again.
        #expect(FileOps.lstatEntry(f.url(.right, "Photos/Trip 2024/one.jpg"))!.fileID == rightIDBefore)
    }

    @Test("Backup never deletes on the right and keeps replaced files")
    func backup() async throws {
        let f = try Fixture()
        try f.write(.left, "report.txt", "v1")
        try f.write(.left, "keep.txt", "keep")
        let task = f.task(.backup)
        try await f.sync(task)

        try f.write(.left, "report.txt", "v2 longer", age: 10)
        try f.remove(.left, "keep.txt")
        try f.write(.right, "only-right.txt", "mine")
        let (prepared, record) = try await f.sync(task)
        #expect(prepared.plan.operations() == ["report.txt": .replace])
        #expect(record.outcome == .success)
        #expect(f.read(.right, "report.txt") == "v2 longer")
        #expect(f.read(.right, "keep.txt") == "keep")
        #expect(f.read(.right, "only-right.txt") == "mine")
        #expect(f.archived(.right)["report.txt"] == "v1")
    }

    @Test("Two-way: the first run copies both ways and never deletes")
    func twoWayFirstRun() async throws {
        let f = try Fixture()
        try f.write(.left, "left-only.txt", "L")
        try f.write(.right, "right-only.txt", "R")
        try f.write(.left, "same.txt", "S")
        try f.write(.right, "same.txt", "S")
        try f.write(.left, "differs.txt", "left version", age: 100)
        try f.write(.right, "differs.txt", "right version!", age: 200)
        let task = f.task(.twoWay)
        let (prepared, record) = try await f.sync(task)
        #expect(prepared.plan.isFirstRun)
        #expect(prepared.plan.items.allSatisfy { $0.steps.allSatisfy { !$0.isDelete } })
        #expect(prepared.plan.item("differs.txt")?.conflict == .firstRun)
        #expect(record.outcome == .success)
        // Keep both: both versions end up on both sides.
        #expect(f.contents(.left) == f.contents(.right))
        #expect(f.read(.left, "left-only.txt") != nil && f.read(.right, "right-only.txt") != nil)
        #expect(f.read(.right, "differs.txt") == "left version")
        let copies = f.contents(.right).keys.filter { $0.hasPrefix("differs (right copy") }
        #expect(copies.count == 1)
        #expect(f.read(.left, copies.first!) == "right version!")
    }

    @Test("Two-way: edits, deletions, renames and conflicts on both sides")
    func twoWayChanges() async throws {
        let f = try Fixture()
        for name in ["a", "b", "c", "d", "e", "f"] { try f.write(.left, "\(name).txt", name) }
        try f.write(.left, "Folder/inner.txt", "inner")
        let task = f.task(.twoWay)
        try await f.sync(task)
        #expect(f.contents(.left) == f.contents(.right))

        try f.write(.left, "a.txt", "a edited on left", age: 5)        // edit left
        try f.write(.right, "b.txt", "b edited on right", age: 5)      // edit right
        try f.remove(.left, "c.txt")                                  // delete left
        try f.remove(.right, "d.txt")                                 // delete right
        try f.move(.left, "e.txt", "e renamed.txt")                   // rename left
        try f.move(.right, "Folder", "Folder moved")                  // rename folder right
        try f.write(.left, "f.txt", "f left", age: 5)                 // conflict
        try f.write(.right, "f.txt", "f right side", age: 4)
        try f.write(.right, "new-right.txt", "new")                   // new right

        let (prepared, record) = try await f.sync(task)
        let plan = prepared.plan
        #expect(plan.item("a.txt")?.operation == .replace && plan.item("a.txt")?.target == .right)
        #expect(plan.item("b.txt")?.operation == .replace && plan.item("b.txt")?.target == .left)
        #expect(plan.item("c.txt")?.operation == .delete && plan.item("c.txt")?.target == .right)
        #expect(plan.item("d.txt")?.operation == .delete && plan.item("d.txt")?.target == .left)
        #expect(plan.item("e renamed.txt")?.operation == .move && plan.item("e renamed.txt")?.target == .right)
        #expect(plan.item("Folder moved")?.operation == .move && plan.item("Folder moved")?.target == .left)
        #expect(plan.item("f.txt")?.operation == .conflict && plan.item("f.txt")?.conflict == .bothChanged)
        #expect(plan.item("new-right.txt")?.operation == .copy && plan.item("new-right.txt")?.target == .left)
        #expect(plan.items.count == 8)
        // Every planned item happened.
        #expect(record.outcome == .success)
        #expect(record.failed == 0)

        #expect(f.contents(.left) == f.contents(.right))
        #expect(f.read(.right, "a.txt") == "a edited on left")
        #expect(f.read(.left, "b.txt") == "b edited on right")
        #expect(!f.exists(.right, "c.txt") && !f.exists(.left, "d.txt"))
        #expect(f.read(.right, "e renamed.txt") == "e")
        #expect(f.read(.left, "Folder moved/inner.txt") == "inner" && !f.exists(.left, "Folder"))
        #expect(f.read(.left, "f.txt") == "f left")
        #expect(f.archived(.right)["c.txt"] == "c")
        #expect(f.archived(.left)["d.txt"] == "d")

        let again = try await f.engine.prepare(task)
        #expect(again.plan.items.isEmpty, "Second preview: \(again.plan.items.map(\.path))")
    }

    @Test("Two-way: deleted on one side, changed on the other keeps the changed file")
    func deletedVersusChanged() async throws {
        let f = try Fixture()
        try f.write(.left, "x.txt", "x")
        let task = f.task(.twoWay)
        try await f.sync(task)
        try f.remove(.left, "x.txt")
        try f.write(.right, "x.txt", "x changed", age: 1)
        let (prepared, _) = try await f.sync(task)
        #expect(prepared.plan.item("x.txt")?.conflict == .deletedOnLeft)
        #expect(prepared.plan.item("x.txt")?.resolution == .keepRight)
        #expect(f.read(.left, "x.txt") == "x changed")
    }

    @Test("Preview overrides: skip and reverse are honoured, and skipped items come back next time")
    func overrides() async throws {
        let f = try Fixture()
        try f.write(.left, "skip-me.txt", "s")
        try f.write(.left, "copy-me.txt", "c")
        try f.write(.right, "restore-me.txt", "r")
        let task = f.task(.mirror)
        let (_, record) = try await f.sync(task) { prepared in
            for index in prepared.plan.items.indices {
                switch prepared.plan.items[index].path {
                case "skip-me.txt": prepared.plan.items[index].override = .skip
                case "restore-me.txt": prepared.plan.items[index].override = .reverse
                default: break
                }
            }
        }
        #expect(record.outcome == .success)
        #expect(!f.exists(.right, "skip-me.txt"))
        #expect(f.read(.right, "copy-me.txt") == "c")
        #expect(f.read(.left, "restore-me.txt") == "r", "Reversed delete copies right to left")
        let again = try await f.engine.prepare(task)
        #expect(again.plan.operations() == ["skip-me.txt": .copy])
    }
}
