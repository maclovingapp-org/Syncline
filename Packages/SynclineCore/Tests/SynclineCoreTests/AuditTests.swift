import Darwin
import Foundation
import Testing
@testable import SynclineCore
@testable import SynclineServices

/// Things a scan can't see must never look deleted.
@Suite("Unlisted items are left alone")
struct UnlistedTests {
    @Test("A folder that can't be read deletes nothing on the other side", arguments: [SyncMode.mirror, .twoWay])
    func unreadableFolder(_ mode: SyncMode) async throws {
        let f = try Fixture()
        for name in ["a.txt", "Private/b.txt", "Private/Deep/c.txt", "d.txt"] { try f.write(.left, name, name) }
        let task = f.task(mode)
        try await f.sync(task)
        #expect(f.contents(.right).count == 4)

        chmod(f.url(.left, "Private").path, 0o000)
        defer { chmod(f.url(.left, "Private").path, 0o755) }
        let (prepared, record) = try await f.sync(task)
        #expect(prepared.plan.items.isEmpty)
        #expect(prepared.plan.notes[.left]?.contains { $0.path == "Private" && $0.reason == .permissionDenied } == true)
        #expect(record.deleted == 0)
        #expect(f.contents(.right).count == 4)

        // Readable again: the memory still knows the files, so a real deletion is seen as one.
        chmod(f.url(.left, "Private").path, 0o755)
        #expect(try await f.engine.prepare(task).plan.items.isEmpty)
        try f.remove(.left, "Private/b.txt")
        try await f.sync(task)
        #expect(!f.exists(.right, "Private/b.txt") && f.exists(.right, "Private/Deep/c.txt"))
    }

    @Test("A folder deleted on one side stays while it holds something the other side couldn't list")
    func folderAroundUnlisted() throws {
        var left = ScanResult(), right = ScanResult()
        let folder = FileEntry(kind: .folder, size: 0, modified: 1, fileID: 1), file = FileEntry(kind: .file, size: 1, modified: 1, fileID: 2)
        right.entries = ["F": folder, "F/a": file]
        right.leaveOut("F/cloud", .cloudPlaceholder)
        left.entries = [:]
        let base = Snapshot(taskID: UUID(), records: ["F": BaseRecord(left: folder, right: folder), "F/a": BaseRecord(left: file, right: file),
                                                      "F/cloud": BaseRecord(left: file, right: file)])
        let planned = try Planner(mode: .twoWay).plan(taskID: UUID(), left: left, right: right, base: base)
        #expect(planned.plan.operations() == ["F/a": .delete])
        #expect(planned.waiting == ["F"] && planned.held.covers("F/cloud"))
    }

    @Test("A file that's no longer downloaded from the cloud, hidden, or over the size limit isn't deleted on the other side")
    func leftOut() async throws {
        let entry = FileEntry(kind: .file, size: 5, modified: 100, fileID: 1)
        for mode in SyncMode.allCases {
            var left = ScanResult(), right = ScanResult()
            left.leaveOut("photo.raw", .cloudPlaceholder)
            right.entries["photo.raw"] = entry
            let base = Snapshot(taskID: UUID(), records: ["photo.raw": BaseRecord(left: entry, right: entry)])
            #expect(try Planner(mode: mode).plan(taskID: UUID(), left: left, right: right, base: base).plan.items.isEmpty)
        }
        let f = try Fixture()
        try f.write(.left, "log.txt", "small")
        try f.write(.left, "seen.txt", "seen")
        let task = f.task(.mirror) { $0.filters.maximumSize = 100 }
        try await f.sync(task)
        try f.write(.left, "log.txt", String(repeating: "x", count: 500))
        chflags(f.url(.left, "seen.txt").path, UInt32(UF_HIDDEN))
        let (_, record) = try await f.sync(task)
        #expect(record.deleted == 0)
        #expect(f.read(.right, "log.txt") == "small" && f.exists(.right, "seen.txt"))
    }

    @Test("A task folder that can't be read is an error, never an empty folder")
    func unreadableRoot() throws {
        let f = try Fixture()
        try f.write(.left, "a.txt", "A")
        chmod(f.left.path, 0o000)
        defer { chmod(f.left.path, 0o755) }
        #expect(throws: ScanError.self) { try Scanner(filters: .standard).scan(root: f.left) }
        #expect(throws: ScanError.self) { try Scanner(filters: .standard).scan(root: f.root.appendingPathComponent("gone")) }
    }

    @Test("A task folder reached through a link is read, not taken for empty; links inside aren't followed, loops included")
    func links() async throws {
        let f = try Fixture()
        try f.write(.left, "a.txt", "A")
        try FileManager.default.createSymbolicLink(atPath: f.url(.left, "loop").path, withDestinationPath: "..")
        let link = f.root.appendingPathComponent("Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: f.left)
        let scan = try Scanner(filters: .standard).scan(root: link)
        #expect(Set(scan.entries.keys) == ["a.txt", "loop"])
        #expect(scan.entries["loop"]?.linkTarget == "..")
        // The same folder twice, or one in the other, through a link.
        var task = f.task(.mirror)
        task.right = VolumeCheck.endpoint(for: link)
        await #expect(throws: SyncFailure.overlappingFolders) { try await f.engine.prepare(task) }
        try FileManager.default.createDirectory(at: f.url(.left, "Inner"), withIntermediateDirectories: true)
        task.right = VolumeCheck.endpoint(for: link.appendingPathComponent("Inner"))
        await #expect(throws: SyncFailure.overlappingFolders) { try await f.engine.prepare(task) }
    }

    @Test("Both ways of reading a folder agree")
    func readersAgree() throws {
        let f = try Fixture()
        for i in 0..<700 { try f.write(.left, "Many/file \(i) é ü 日本.txt", String(repeating: "x", count: i)) }
        try f.write(.left, ".hidden", "h")
        try f.write(.left, "locked/x", "x")
        try FileManager.default.createSymbolicLink(atPath: f.url(.left, "link").path, withDestinationPath: "Many")
        mkfifo(f.url(.left, "pipe").path, 0o644)
        chmod(f.url(.left, "locked").path, 0o000)
        defer { chmod(f.url(.left, "locked").path, 0o755) }
        let scanner = Scanner(filters: FilterRules(excludeNames: [], includeHidden: true))
        let bulk = try scanner.scan(root: f.left, reader: FolderReader(allowsBulk: true))
        let each = try scanner.scan(root: f.left, reader: FolderReader(allowsBulk: false))
        #expect(bulk.entries.count == 704)
        #expect(bulk.entries == each.entries)
        #expect(bulk.unlisted == each.unlisted && bulk.unlisted == ["locked"])
        // And both agree with lstat.
        for (path, entry) in bulk.entries { #expect(FileOps.lstatEntry(f.url(.left, path))?.matches(entry, tolerance: 0) == true || entry.kind == .folder) }
        #expect(bulk.entries["Many/file 5 é ü 日本.txt"]?.fileID == FileOps.lstatEntry(f.url(.left, "Many/file 5 é ü 日本.txt"))?.fileID)
    }
}

/// Names that differ only in capitals or in how accents are stored.
@Suite("Capitals and accents", .serialized)
struct NameTests {
    @Test("The same file in other capitals on each side is one file: nothing is lost over several runs", arguments: SyncMode.allCases)
    func differentCapitals(_ mode: SyncMode) async throws {
        let f = try Fixture()
        try f.write(.left, "Trip/Photo.jpg", "picture")
        try f.write(.right, "trip/photo.JPG", "picture")
        let task = f.task(mode)
        for _ in 0..<3 {
            try await f.sync(task)
            #expect(f.contents(.left).values.sorted() == ["picture"])
            #expect(f.contents(.right).values.sorted() == ["picture"])
        }
        // An edit and a deletion still cross over.
        try f.write(.left, "Trip/Photo.jpg", "edited picture", age: 5)
        try await f.sync(task)
        #expect(f.read(.right, "Trip/Photo.jpg") == "edited picture")
        guard mode != .backup else { return }
        try f.remove(.left, "Trip/Photo.jpg")
        try await f.sync(task)
        #expect(f.contents(.left).isEmpty && f.contents(.right).isEmpty)
    }

    @Test("Changing only a name's capitals carries over", arguments: [SyncMode.mirror, .twoWay])
    func capitalsRename(_ mode: SyncMode) async throws {
        let f = try Fixture()
        try f.write(.left, "photo.jpg", "p")
        try f.write(.left, "docs/a.txt", "a")
        let task = f.task(mode)
        try await f.sync(task)
        try FileManager.default.moveItem(at: f.url(.left, "photo.jpg"), to: f.url(.left, "Photo.JPG"))
        rename(f.url(.left, "docs").path, f.url(.left, "Docs").path)
        let (_, record) = try await f.sync(task)
        #expect(record.outcome == .success)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: f.right.path)) == ["Photo.JPG", "Docs"])
        #expect(try await f.engine.prepare(task).plan.items.isEmpty)
        #expect(f.contents(.left) == f.contents(.right))
    }

    @Test("Two names a disk can't tell apart: one is synced, the other is left alone and reported")
    func collision() throws {
        func file(_ id: UInt64) -> FileEntry { FileEntry(kind: .file, size: Int64(id), modified: 1, fileID: id) }
        var left = ScanResult(), right = ScanResult()
        left.entries = ["Read.me": file(1), "read.ME": file(2), "other": file(3)]
        right.entries = ["Read.me": file(1)]
        for mode in SyncMode.allCases {
            var planner = Planner(mode: mode)
            planner.caseInsensitiveSides = [.right]
            let planned = try planner.plan(taskID: UUID(), left: left, right: right, base: nil)
            #expect(planned.plan.operations() == ["other": .copy])
            #expect(planned.plan.notes[.left]?.map(\.path) == ["read.ME"])
        }
    }

    @Test("A disk that isn't a Mac disk: exFAT, with a case-only difference and a second run that has nothing to do")
    func exFAT() async throws {
        let f = try Fixture()
        let image = f.root.appendingPathComponent("Stick.dmg"), mount = f.root.appendingPathComponent("Stick", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        try #require(try shell(["hdiutil", "create", "-quiet", "-size", "8m", "-fs", "ExFAT", "-volname", "STICK", "-ov", image.path]).0 == 0)
        try #require(try shell(["hdiutil", "attach", "-quiet", "-nobrowse", "-mountpoint", mount.path, image.path]).0 == 0)
        defer { _ = try? shell(["hdiutil", "detach", "-quiet", "-force", mount.path]) }
        let destination = mount.appendingPathComponent("Copy", isDirectory: true)
        try FileManager.default.createDirectory(at: destination.appendingPathComponent("SUB"), withIntermediateDirectories: true)
        for i in 0..<50 { try f.write(.left, "Sub/file \(i) é.txt", "\(i)", age: Double(i) * 1000 + 0.7) }
        for mode in [SyncMode.mirror, .twoWay] {
            var task = f.task(mode)
            task.right = VolumeCheck.endpoint(for: destination)
            let (_, record) = try await f.sync(task)
            #expect(![.failed, .partial].contains(record.outcome), "\(record.problems)")
            #expect(try FileManager.default.contentsOfDirectory(atPath: destination.appendingPathComponent("Sub").path).filter { !$0.hasPrefix(".") }.count == 50)
            #expect(try await f.engine.prepare(task).plan.items.isEmpty)
            #expect(f.contents(.left).count == 50)
        }
    }

    @Test("Accents stored in either form are the same name")
    func normalisation() async throws {
        let f = try Fixture()
        try f.write(.left, "caf\u{E9}/r\u{E9}sum\u{E9}.txt", "cv")
        try f.write(.right, "cafe\u{301}/re\u{301}sume\u{301}.txt", "cv")
        let task = f.task(.twoWay)
        try await f.sync(task)
        #expect(f.contents(.left).count == 1 && f.contents(.right).count == 1)
        rename(f.url(.left, "caf\u{E9}").path, f.url(.left, "bar").path)
        try await f.sync(task)
        #expect(Set(f.contents(.right).keys) == ["bar/r\u{E9}sum\u{E9}.txt"])
    }
}

@Suite("Runs that are interrupted or overtaken", .serialized)
struct InterruptedTests {
    @Test("Work done after the preview isn't replaced or deleted")
    func changedAfterPreview() async throws {
        let f = try Fixture()
        try f.write(.left, "replace.txt", "one"); try f.write(.left, "delete.txt", "one"); try f.write(.left, "same.txt", "one")
        let task = f.task(.twoWay)
        try await f.sync(task)
        try f.write(.left, "replace.txt", "left edit", age: 60)
        try f.write(.left, "new.txt", "left new", age: 60)
        try f.remove(.left, "delete.txt")
        let (_, record) = try await f.sync(task) { _ in
            try! f.write(.right, "replace.txt", "right edit!", age: 1)
            try! f.write(.right, "delete.txt", "still working", age: 1)
            try! f.write(.right, "new.txt", "right new too", age: 1)
        }
        #expect(record.failed == 3 && record.problems.contains { $0.contains("after the comparison") })
        #expect(f.read(.right, "replace.txt") == "right edit!" && f.read(.right, "delete.txt") == "still working")
        #expect(f.read(.right, "new.txt") == "right new too")
        // The next comparison sees them for what they are.
        let next = try await f.engine.prepare(task).plan.operations()
        #expect(next == ["replace.txt": .conflict, "delete.txt": .conflict, "new.txt": .conflict])
    }

    @Test("A file cut off while being replaced: its old version goes to the archive, not to nothing")
    func oldVersionLeftover() async throws {
        let f = try Fixture()
        try f.write(.left, "Sub/doc.txt", "new"); try f.write(.right, "Sub/doc.txt", "new")
        // As left by a power cut between the swap and the archiving.
        let leftover = FileOps.partialURL(for: f.url(.right, "Sub/doc.txt"), replacing: true)
        try Data("only copy of the old version".utf8).write(to: leftover)
        let ordinary = FileOps.partialURL(for: f.url(.right, "Sub/other.txt"))
        try Data("half a co".utf8).write(to: ordinary)
        try await f.sync(f.task(.mirror))
        #expect(f.archived(.right) == ["Sub/doc.txt": "only copy of the old version"])
        #expect(!FileOps.exists(leftover) && !FileOps.exists(ordinary))
    }

    @Test("A copy keeps the date the source had when copying began, so a change made meanwhile is copied next time")
    func changeDuringCopy() async throws {
        let f = try Fixture()
        let source = try f.write(.left, "log.txt", "first line", age: 100)
        try FileOps.copyItem(from: source, to: f.url(.right, "log.txt"), clone: false)
        let copied = try #require(FileOps.lstatEntry(f.url(.right, "log.txt")))
        #expect(copied.matches(FileOps.lstatEntry(source)!, tolerance: 0.001))

        // A big file is appended to all the time; whatever was caught, the last state gets across.
        try Data(repeating: 1, count: 30_000_000).write(to: f.url(.left, "big.bin"))
        let task = f.task(.mirror) { $0.right = VolumeCheck.endpoint(for: f.right) }
        let writer = Task.detached { [url = f.url(.left, "big.bin")] in
            let handle = try FileHandle(forWritingTo: url)
            for i in 0..<200 {
                try handle.seek(toOffset: UInt64(i * 1000))
                try handle.write(contentsOf: Data([UInt8(i)]))
                try await Task.sleep(for: .milliseconds(2))
            }
            try handle.close()
        }
        try await f.sync(task)
        try await writer.value
        try f.setModified(f.url(.left, "big.bin"), Date().addingTimeInterval(30))
        try await f.sync(task)
        #expect(try FileOps.sha256(of: f.url(.left, "big.bin")) == FileOps.sha256(of: f.url(.right, "big.bin")))
    }

    @Test("Stop stops the run, and the next run finishes it")
    func cancel() async throws {
        let f = try Fixture()
        for i in 0..<3000 { FileManager.default.createFile(atPath: f.url(.left, "f\(i)").path, contents: Data("x".utf8)) }
        let task = f.task(.mirror)
        let prepared = try await f.engine.prepare(task)
        let engine = f.engine
        let started = AsyncStream.makeStream(of: Void.self)
        let run = Task { await engine.execute(prepared, trigger: .manual) { _ in started.continuation.yield() } }
        for await _ in started.stream { break }
        run.cancel()
        let record = await run.value
        #expect(record.outcome == .cancelled)
        #expect(record.copied < 3000)
        try await f.sync(task)
        #expect(f.contents(.right).count == 3000)
    }

    @Test("Restoring keeps what's there when the archived copy can't be read")
    func failedRestore() async throws {
        let f = try Fixture()
        try f.write(.left, "a.txt", "new"); try f.write(.right, "a.txt", "old old")
        let task = f.task(.mirror)
        try await f.sync(task)
        let file = try #require(ArchiveBrowser.runs(for: task).first.map { ArchiveBrowser.files(in: $0) }?.first)
        chmod(file.url.path, 0)
        #expect(throws: (any Error).self) { try ArchiveBrowser.restore(file, task: task) }
        #expect(f.read(.right, "a.txt") == "new")
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.right.path) == ["a.txt"])
    }

    @Test("A task list that can't be read is an error, and isn't replaced by an empty one")
    func unreadableTasks() throws {
        let f = try Fixture()
        let store = TaskStore(paths: f.paths)
        #expect(try store.load().isEmpty)
        try store.save([f.task(.mirror)])
        chmod(f.paths.tasksFile.path, 0)
        #expect(throws: (any Error).self) { try store.load() }
        #expect(throws: (any Error).self) { try store.save([]) }
        chmod(f.paths.tasksFile.path, 0o644)
        #expect(try store.load().count == 1)
    }

    @Test("A damaged memory with an absurd count is set aside, not trusted")
    func damagedCount() throws {
        var data = SnapshotCodec.encode(Snapshot(taskID: UUID(), records: [:]))
        data.replaceSubrange((data.count - 4)..., with: [0xFF, 0xFF, 0xFF, 0xFF])
        #expect(throws: (any Error).self) { try SnapshotCodec.decode(data) }
        for length in 0..<data.count { #expect(throws: (any Error).self) { try SnapshotCodec.decode(data.prefix(length)) } }
    }

    @Test("Changes made while a task runs start another run afterwards")
    func watcherDuringRun() async throws {
        let f = try Fixture()
        let fired = AsyncStream.makeStream(of: Void.self)
        let watcher = FolderWatcher(paths: [f.left.path], settleSeconds: 1) { fired.continuation.yield() }
        watcher.start()
        try await Task.sleep(for: .seconds(1))
        watcher.pause()
        // Another process: Syncline's own changes aren't reported.
        _ = try shell(["touch", f.url(.left, "edited-meanwhile.txt").path])
        try await Task.sleep(for: .seconds(4))
        watcher.resume()
        let result = await withTaskGroup(of: Bool.self) { group in
            group.addTask { for await _ in fired.stream { return true }; return false }
            group.addTask { try? await Task.sleep(for: .seconds(15)); return false }
            defer { group.cancelAll() }
            return await group.next() ?? false
        }
        #expect(result)
        watcher.stop()
    }
}
