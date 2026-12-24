import Darwin
import Foundation
import Testing
@testable import SynclineCore

func xattr(_ url: URL, _ name: String) -> Data? {
    let size = getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW)
    guard size >= 0 else { return nil }
    var data = Data(count: size)
    let read = data.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
    return read == size ? data : nil
}

func setXattr(_ url: URL, _ name: String, _ data: Data) {
    _ = data.withUnsafeBytes { setxattr(url.path, name, $0.baseAddress, data.count, 0, XATTR_NOFOLLOW) }
}

func stats(_ url: URL) -> stat {
    var st = stat()
    lstat(url.path, &st)
    return st
}

/// Acceptance journey 5: tags, dates, extended attributes and symlinks survive; a replaced file is restored from the archive.
@Suite("Journey 5: metadata and archive")
struct MetadataJourneyTests {
    @Test("Tags, dates, permissions, extended attributes, resource forks and symlinks survive a copy", arguments: [false, true])
    func metadataSurvives(verify: Bool) async throws {
        let f = try Fixture()
        let file = try f.write(.left, "Tagged.txt", "tagged content")
        var values = URLResourceValues()
        values.tagNames = ["Red", "Project X"]
        var mutable = file
        try mutable.setResourceValues(values)
        setXattr(file, "com.macloving.test", Data("custom".utf8))
        setXattr(file, "com.apple.ResourceFork", Data(repeating: 7, count: 300))
        chmod(file.path, 0o640)
        let created = timespec(tv_sec: 1_500_000_000, tv_nsec: 0)
        let modified = timespec(tv_sec: 1_600_000_000, tv_nsec: 500_000_000)
        try FileOps.setDates(file, created: created, modified: modified)

        try f.write(.left, "target.txt", "target")
        try FileManager.default.createSymbolicLink(atPath: f.url(.left, "link").path, withDestinationPath: "target.txt")
        try FileManager.default.createSymbolicLink(atPath: f.url(.left, "dangling").path, withDestinationPath: "/nowhere/at/all")
        try FileManager.default.createDirectory(at: f.url(.left, "Folder"), withIntermediateDirectories: true)
        try f.write(.left, "Folder/inside.txt", "inside")
        try FileOps.setDates(f.url(.left, "Folder"), created: created, modified: modified)

        let task = f.task(.mirror) { $0.comparison.verifyAfterCopy = verify }
        let (_, record) = try await f.sync(task)
        #expect(record.outcome == .success)

        let copy = f.url(.right, "Tagged.txt")
        #expect(try copy.resourceValues(forKeys: [.tagNamesKey]).tagNames?.sorted() == ["Project X", "Red"])
        #expect(xattr(copy, "com.macloving.test") == Data("custom".utf8))
        #expect(xattr(copy, "com.apple.ResourceFork") == Data(repeating: 7, count: 300))
        let st = stats(copy)
        #expect(st.st_mode & 0o777 == 0o640)
        #expect(st.st_birthtimespec.tv_sec == created.tv_sec)
        #expect(st.st_mtimespec.tv_sec == modified.tv_sec)
        #expect(st.st_mtimespec.tv_nsec == modified.tv_nsec)

        let link = f.url(.right, "link")
        #expect(FileOps.lstatEntry(link)?.kind == .symlink)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == "target.txt")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: f.url(.right, "dangling").path) == "/nowhere/at/all")

        let folder = stats(f.url(.right, "Folder"))
        #expect(folder.st_mtimespec.tv_sec == modified.tv_sec, "Folder dates are set after its contents")
    }

    @Test("A replaced file is restored from the archive, and what replaced it is archived in turn")
    func restoreFromArchive() async throws {
        let f = try Fixture()
        try f.write(.left, "Letters/letter.txt", "first draft")
        let task = f.task(.mirror)
        try await f.sync(task)
        try f.write(.left, "Letters/letter.txt", "second draft", age: 5)
        try await f.sync(task)
        #expect(f.read(.right, "Letters/letter.txt") == "second draft")

        let runs = ArchiveBrowser.runs(for: task)
        #expect(runs.count == 1 && runs[0].side == .right)
        let files = ArchiveBrowser.files(in: runs[0])
        let archived = try #require(files.first { $0.relativePath == "Letters/letter.txt" })
        let restored = try ArchiveBrowser.restore(archived, task: task, date: Date().addingTimeInterval(2))
        #expect(restored.path == f.url(.right, "Letters/letter.txt").path)
        #expect(f.read(.right, "Letters/letter.txt") == "first draft")
        let contents = ArchiveBrowser.runs(for: task).flatMap(ArchiveBrowser.files(in:)).compactMap {
            (try? Data(contentsOf: $0.url)).map { String(decoding: $0, as: UTF8.self) }
        }
        #expect(Set(contents) == ["first draft", "second draft"])
    }

    @Test("Archives older than the limit are pruned")
    func prune() async throws {
        let f = try Fixture()
        let task = f.task(.mirror) { $0.archive.pruneAfterDays = 7 }
        let base = ArchiveLocation.base(for: f.right)
        let old = base.appendingPathComponent(ArchiveLocation.stamp(for: Date().addingTimeInterval(-10 * 86_400)))
        let recent = base.appendingPathComponent(ArchiveLocation.stamp(for: Date().addingTimeInterval(-86_400)))
        for folder in [old, recent] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: folder.appendingPathComponent("x.txt"))
        }
        #expect(ArchiveBrowser.prune(task: task) == 1)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: recent.path))
    }

    @Test("Deleted files can go to the Trash instead of the archive folder")
    func trash() async throws {
        let f = try Fixture()
        let name = "trash-me-\(UUID().uuidString.prefix(6)).txt"
        // Don't leave test files in the person's Trash.
        defer { unlink(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash/\(name)").path) }
        try f.write(.right, name, "bye")
        let task = f.task(.mirror) { $0.archive.destination = .trash }
        let (_, record) = try await f.sync(task)
        #expect(record.outcome == .success && record.deleted == 1)
        #expect(f.contents(.right).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: ArchiveLocation.base(for: f.right).path))
    }

    @Test("A folder at the top of a disk keeps its archive inside, and the archive is never synced")
    func innerArchiveIgnored() throws {
        let f = try Fixture()
        try f.write(.left, ReservedNames.innerArchiveFolder + "/old.txt", "old")
        try f.write(.left, "real.txt", "real")
        let scan = try Scanner(filters: FilterRules(includeHidden: true)).scan(root: f.left)
        #expect(Set(scan.entries.keys) == ["real.txt"])
    }
}

@Suite("Comparison")
struct ComparisonTests {
    @Test("Full checksum finds same-size, same-date files with different content")
    func fullChecksum() async throws {
        let f = try Fixture()
        let date = Date().addingTimeInterval(-500)
        let l = try f.write(.left, "same.bin", "AAAA")
        let r = try f.write(.right, "same.bin", "BBBB")
        try f.setModified(l, date)
        try f.setModified(r, date)
        let quick = try await f.engine.prepare(f.task(.mirror))
        #expect(quick.plan.items.isEmpty)
        let task = f.task(.mirror) { $0.comparison.fullChecksum = true }
        let thorough = try await f.engine.prepare(task)
        #expect(thorough.plan.operations() == ["same.bin": .replace])
    }

    @Test("Dates within the tolerance count as equal")
    func tolerance() {
        let a = FileEntry(kind: .file, size: 10, modified: 1000, fileID: 1)
        let b = FileEntry(kind: .file, size: 10, modified: 1001.5, fileID: 2)
        #expect(a.matches(b, tolerance: 2))
        #expect(!a.matches(b, tolerance: 1))
        #expect(!a.matches(FileEntry(kind: .file, size: 11, modified: 1000, fileID: 3), tolerance: 2))
    }

    @Test("Verifying after copying records the checksum in the memory")
    func verifyRecordsHash() async throws {
        let f = try Fixture()
        try f.write(.left, "a.txt", "hello")
        let task = f.task(.twoWay) { $0.comparison.verifyAfterCopy = true }
        try await f.sync(task)
        let snapshot = try #require(try SnapshotStore(paths: f.paths).load(task.id))
        #expect(snapshot.records["a.txt"]?.hash == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
    }
}

@Suite("Filters")
struct FilterTests {
    @Test("Include and exclude by name, extension, size, hidden files and folders")
    func filters() throws {
        let f = try Fixture()
        try f.write(.left, "keep.txt", "k")
        try f.write(.left, "skip.tmp", "t")
        try f.write(.left, ".hidden", "h")
        try f.write(.left, "big.txt", String(repeating: "b", count: 5000))
        try f.write(.left, "Build/out.txt", "o")
        try f.write(.left, "src/node_modules/x.txt", "x")
        try f.write(.left, "src/main.swift", "m")
        try f.write(.left, ".DS_Store", "ds")
        try f.write(.left, "photo.JPG", "p")

        let rules = FilterRules(excludeNames: [".DS_Store", "*.tmp"], maximumSize: 1000, includeHidden: false,
                                excludeFolders: ["Build", "*/node_modules"])
        let scan = try Scanner(filters: rules).scan(root: f.left)
        #expect(Set(scan.entries.keys) == ["keep.txt", "src", "src/main.swift", "photo.JPG"])

        let onlyText = FilterRules(extensions: ["txt"], extensionsAreIncluded: true)
        let textScan = try Scanner(filters: onlyText).scan(root: f.left)
        let nonText = textScan.entries.filter { !$0.key.hasSuffix(".txt") && $0.value.kind != .folder }
        #expect(nonText.count == 0)

        let noJPG = FilterRules(excludeNames: [], extensions: [".jpg"], extensionsAreIncluded: false, includeHidden: true)
        let jpgScan = try Scanner(filters: noJPG).scan(root: f.left)
        #expect(jpgScan.entries["photo.JPG"] == nil, "Extensions ignore case")
        #expect(jpgScan.entries[".hidden"] != nil)

        let onlyKeep = FilterRules(includeNames: ["keep*"])
        let keepScan = try Scanner(filters: onlyKeep).scan(root: f.left)
        #expect(keepScan.entries.filter { $0.value.kind == .file }.keys.sorted() == ["keep.txt"])

        let minSize = FilterRules(minimumSize: 100)
        #expect(try Scanner(filters: minSize).scan(root: f.left).entries.filter { $0.value.kind == .file }.keys.sorted() == ["big.txt"])
    }
}

@Suite("Storage and schedules")
struct StorageTests {
    @Test("Tasks round-trip; a newer format is refused and left alone; a damaged file is set aside")
    func taskStore() throws {
        let f = try Fixture()
        let store = TaskStore(paths: f.paths)
        let task = f.task(.twoWay) { $0.triggers.dailyTimes = [TimeOfDay(hour: 9, minute: 30)] }
        try store.save([task])
        #expect(try store.load() == [task])

        let newer = Data(#"{"format": 99, "tasks": []}"#.utf8)
        try newer.write(to: f.paths.tasksFile)
        #expect(throws: StoreError.self) { try store.load() }
        #expect(throws: StoreError.self) { try store.save([task]) }
        #expect(try Data(contentsOf: f.paths.tasksFile) == newer)

        try Data("{ not json".utf8).write(to: f.paths.tasksFile)
        do {
            _ = try store.load()
            Issue.record("Expected damaged")
        } catch let StoreError.damaged(_, movedTo) {
            #expect(FileManager.default.fileExists(atPath: f.paths.root.appendingPathComponent(movedTo).path))
            #expect(!FileManager.default.fileExists(atPath: f.paths.tasksFile.path))
        }
    }

    @Test("The memory file round-trips; damaged files are set aside and newer ones refused")
    func memoryFile() throws {
        let f = try Fixture()
        let store = SnapshotStore(paths: f.paths)
        let id = UUID()
        let records: [String: BaseRecord] = [
            "a.txt": BaseRecord(left: FileEntry(kind: .file, size: 5, modified: 1_700_000_000.25, fileID: 42), right: nil, hash: "abc"),
            "Folder": BaseRecord(left: FileEntry(kind: .folder, size: 0, modified: 1, fileID: 7), right: FileEntry(kind: .folder, size: 0, modified: 2, fileID: 8)),
            "link": BaseRecord(left: nil, right: FileEntry(kind: .symlink, size: 3, modified: 3, fileID: 9, linkTarget: "ünïcode/target")),
        ]
        try store.save(Snapshot(taskID: id, savedAt: Date(timeIntervalSince1970: 1000), records: records))
        let loaded = try #require(try store.load(id))
        #expect(loaded.records == records)
        #expect(loaded.taskID == id && loaded.savedAt == Date(timeIntervalSince1970: 1000))

        var newer = SnapshotCodec.encode(Snapshot(taskID: id, records: [:]))
        newer[8] = 99
        try newer.write(to: f.paths.snapshot(id))
        #expect(throws: StoreError.self) { try store.load(id) }
        #expect(FileManager.default.fileExists(atPath: f.paths.snapshot(id).path), "A newer file is left alone")

        try Data("garbage".utf8).write(to: f.paths.snapshot(id))
        #expect(throws: StoreError.self) { try store.load(id) }
        #expect(!FileManager.default.fileExists(atPath: f.paths.snapshot(id).path), "A damaged file is set aside")
        #expect(try store.load(id) == nil)
    }

    @Test("Path order puts a folder right before its contents")
    func pathOrder() {
        let paths = ["a-b", "a/z", "a", "a/b/c", "a b", "B", "a/b"]
        #expect(paths.sorted(by: Planner.pathLess) == ["B", "a", "a/b", "a/b/c", "a/z", "a b", "a-b"])
    }

    @Test("Run log keeps plain-language records")
    func runLog() throws {
        let f = try Fixture()
        let log = RunLog(paths: f.paths)
        let id = UUID()
        try log.append(RunRecord(taskID: id, started: Date(), trigger: .manual, outcome: .success, summary: "Copied 1 file."))
        try log.append(RunRecord(taskID: id, started: Date(), trigger: .interval, outcome: .notAvailable, summary: "Not there."))
        #expect(log.load(id).map(\.outcome) == [.success, .notAvailable])
    }

    @Test("Summaries read as plain sentences")
    func summary() {
        #expect(SyncEngine.summarize(copied: 3, replaced: 1, deleted: 0, moved: 0, conflicts: 0, mode: .mirror, archive: .archiveFolder)
            == "Copied 3 files and replaced 1 file. Old versions are in the archive.")
        #expect(SyncEngine.summarize(copied: 0, replaced: 0, deleted: 0, moved: 0, conflicts: 0, mode: .mirror, archive: .archiveFolder)
            == "Already in step. Nothing to change.")
    }

    @Test("Next run times for intervals and times of day")
    func schedule() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 13, hour: 10, minute: 0))!
        let f = try Fixture()
        var task = f.task(.mirror)
        #expect(Schedule.next(for: task, lastRun: nil, after: now, calendar: calendar) == nil)

        task.triggers.intervalMinutes = 30
        let lastRun = now.addingTimeInterval(-600)
        #expect(Schedule.next(for: task, lastRun: lastRun, after: now, calendar: calendar)?.date == lastRun.addingTimeInterval(1800))

        task.triggers.intervalMinutes = nil
        task.triggers.dailyTimes = [TimeOfDay(hour: 9, minute: 0), TimeOfDay(hour: 18, minute: 15)]
        let due = Schedule.next(for: task, lastRun: now, after: now, calendar: calendar)
        #expect(due?.date == calendar.date(from: DateComponents(year: 2026, month: 11, day: 13, hour: 18, minute: 15)))
        #expect(due?.trigger == .timeOfDay)

        task.triggers.paused = true
        #expect(Schedule.next(for: task, lastRun: nil, after: now, calendar: calendar) == nil)
        #expect(Schedule.describe(task.triggers) == "Paused: Daily at 09:00, 18:15")
    }

    @Test("Conflict copies get a readable name")
    func conflictName() {
        let date = Date(timeIntervalSince1970: 1_763_000_000)
        let name = Executor.conflictCopyPath(for: "Docs/Report.pages", side: .right, date: date) { _ in false }
        #expect(name.hasPrefix("Docs/Report (right copy 2025-11-"))
        #expect(name.hasSuffix(").pages"))
        let taken = Executor.conflictCopyPath(for: "a.txt", side: .right, date: date) { !$0.contains(" 2)") }
        #expect(taken.contains(" 2)"))
    }
}
