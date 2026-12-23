import Darwin
import Foundation
import Testing
@testable import SynclineCore

@discardableResult
func shell(_ arguments: [String]) throws -> (Int32, String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

/// Acceptance journeys 2, 3 and 4.
@Suite("Journeys 2-4: safety", .serialized)
struct SafetyJourneyTests {
    @Test("A file whose old version can't be archived keeps the old version", arguments: [SyncMode.mirror, .twoWay])
    func archiveFailureKeepsOldVersion(_ mode: SyncMode) async throws {
        let f = try Fixture()
        let task = f.task(mode)
        try f.write(.left, "report.txt", "first", age: 7200)
        _ = try await f.sync(task)
        #expect(f.read(.right, "report.txt") == "first")
        try f.write(.left, "report.txt", "second version", age: 60)
        // A file sits where the archive folder has to go, so nothing can be archived.
        let base = f.archiveBase[.right]!
        try? FileManager.default.removeItem(at: base)
        try Data("in the way".utf8).write(to: base)

        let (_, failed) = try await f.sync(task)
        #expect(failed.outcome != .success)
        #expect(f.read(.right, "report.txt") == "first")
        #expect(f.read(.left, "report.txt") == "second version")
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.right.path) == ["report.txt"])

        // With the archive working again, the next run finishes the job and keeps the old version.
        try FileManager.default.removeItem(at: base)
        let (_, finished) = try await f.sync(task)
        #expect(finished.outcome == .success)
        #expect(f.read(.right, "report.txt") == "second version")
        #expect(f.archived(.right)["report.txt"] == "first")
    }

    @Test("Journey 2: a destination disk that's unplugged before a scheduled run is 'not available' and nothing is deleted")
    func unpluggedDisk() async throws {
        let f = try Fixture()
        let image = f.root.appendingPathComponent("Backup.dmg")
        let mountPoint = f.root.appendingPathComponent("BackupDisk", isDirectory: true)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        let (created, createOutput) = try shell(["hdiutil", "create", "-quiet", "-size", "8m", "-fs", "APFS", "-volname", "SynclineTest", "-ov", image.path])
        try #require(created == 0, "hdiutil create: \(createOutput)")
        let (attached, attachOutput) = try shell(["hdiutil", "attach", "-quiet", "-nobrowse", "-mountpoint", mountPoint.path, image.path])
        try #require(attached == 0, "hdiutil attach: \(attachOutput)")
        defer { _ = try? shell(["hdiutil", "detach", "-quiet", "-force", mountPoint.path]) }

        let destination = mountPoint.appendingPathComponent("Mirror", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try f.write(.left, "a.txt", "A")
        try f.write(.left, "b.txt", "B")
        var task = f.task(.mirror)
        task.right = VolumeCheck.endpoint(for: destination)
        #expect(task.right.volumePath == mountPoint.standardizedFileURL.path)
        #expect(task.right.volumeUUID != nil)

        let first = await f.engine.runUnattended(task, trigger: .interval)
        #expect(first?.outcome == .success)
        #expect(FileManager.default.fileExists(atPath: destination.appendingPathComponent("a.txt").path))

        // Unplug.
        let (detached, detachOutput) = try shell(["hdiutil", "detach", "-quiet", "-force", mountPoint.path])
        try #require(detached == 0, "hdiutil detach: \(detachOutput)")
        // Someone (or something) leaves an empty folder where the disk was: still not available, never "empty".
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        #expect(VolumeCheck.check(task.right) == .notMounted(volume: "SynclineTest"))
        try f.remove(.left, "b.txt")
        let second = await f.engine.runUnattended(task, trigger: .interval)
        #expect(second?.outcome == .notAvailable)
        #expect(second?.summary.contains("isn't connected") == true)
        #expect(RunLog(paths: f.paths).load(task.id).last?.outcome == .notAvailable)
        #expect(StatusStore(paths: f.paths).load(task.id).lastOutcome == .notAvailable)

        // Plugged back in: the memory is intact and the run carries on.
        let (reattached, _) = try shell(["hdiutil", "attach", "-quiet", "-nobrowse", "-mountpoint", mountPoint.path, image.path])
        try #require(reattached == 0)
        #expect(VolumeCheck.check(task.right) == .available)
        let third = await f.engine.runUnattended(task, trigger: .volumeConnected)
        #expect(third?.outcome == .success)
        #expect(FileManager.default.fileExists(atPath: destination.appendingPathComponent("a.txt").path))
        #expect(!FileManager.default.fileExists(atPath: destination.appendingPathComponent("b.txt").path))
    }

    @Test("A missing folder is reported as missing, and preview refuses to treat it as empty")
    func missingFolder() async throws {
        let f = try Fixture()
        try f.write(.left, "a.txt", "A")
        try f.write(.right, "a.txt", "A")
        let task = f.task(.mirror)
        try FileManager.default.removeItem(at: f.left)
        await #expect(throws: SyncFailure.self) { try await f.engine.prepare(task) }
        #expect(f.read(.right, "a.txt") == "A")
        #expect(VolumeCheck.check(task.left) == .missingFolder)
    }

    @Test("Journey 3: the mass-change guard stops a run that would delete most files")
    func massChangeGuard() async throws {
        let f = try Fixture()
        for i in 0..<20 { try f.write(.left, "file\(i).txt", "\(i)") }
        let task = f.task(.mirror)
        try await f.sync(task)

        // Someone empties most of the source folder.
        for i in 0..<15 { try f.remove(.left, "file\(i).txt") }
        let prepared = try await f.engine.prepare(task)
        let report = try #require(prepared.plan.massChange(task.safety))
        #expect(report.side == .right && report.affected == 15 && report.total == 20)
        #expect(report.message.contains("15 of 20"))

        let record = await f.engine.runUnattended(task, trigger: .interval)
        #expect(record?.outcome == .needsConfirmation)
        #expect(f.contents(.right).count == 20, "Nothing deleted")
        #expect(StatusStore(paths: f.paths).load(task.id).waitingForReview)

        // Under the threshold, the guard stays quiet.
        var relaxed = task
        relaxed.safety.massChangeThreshold = 0.9
        #expect(prepared.plan.massChange(relaxed.safety) == nil)
        // Skipping most deletions in the preview also brings it under.
        var reviewed = prepared
        for index in reviewed.plan.items.indices.prefix(12) { reviewed.plan.items[index].override = .skip }
        #expect(reviewed.plan.massChange(task.safety) == nil)
    }

    @Test("Ask before scheduled runs: the agent prepares the preview and waits")
    func askBeforeScheduled() async throws {
        let f = try Fixture()
        try f.write(.left, "a.txt", "A")
        let task = f.task(.mirror) { $0.triggers.askBeforeScheduledRuns = true }
        let record = await f.engine.runUnattended(task, trigger: .interval)
        #expect(record?.outcome == .waitingForReview)
        #expect(!f.exists(.right, "a.txt"))
    }

    @Test("Journey 4: a run killed mid-copy leaves no partial file under a real name, and the next run is correct")
    func interruptedRun() async throws {
        let f = try Fixture()
        for i in 0..<10 { try f.write(.left, "f\(i).txt", String(repeating: "x", count: 1000 + i)) }
        try f.write(.left, "edited.txt", "new content", age: 5)
        try f.write(.right, "edited.txt", "old", age: 9000)
        try f.write(.left, "sub/deep.txt", "deep")
        let task = f.task(.twoWay)
        // First run, to get a memory.
        try await f.sync(task)
        try f.write(.left, "edited.txt", "edited again", age: 2)
        for i in 10..<20 { try f.write(.left, "f\(i).txt", String(repeating: "y", count: 2000 + i)) }

        // What a force quit leaves behind: some copies done, one temporary copy half-written, and no new memory.
        let prepared = try await f.engine.prepare(task)
        #expect(prepared.plan.counts.copy == 10)
        for i in 10..<14 {
            try FileOps.copyItem(from: f.url(.left, "f\(i).txt"), to: f.url(.right, "f\(i).txt"), clone: false)
        }
        let partial = FileOps.partialURL(for: f.url(.right, "f14.txt"))
        try Data("yyy".utf8).write(to: partial)
        #expect(!f.exists(.right, "f14.txt"))

        let again = try await f.engine.prepare(task)
        #expect(again.plan.partialFiles[.right]?.count == 1)
        #expect(again.plan.counts.copy == 6, "The four finished copies count as in step")
        #expect(!again.plan.items.contains { $0.path.contains(ReservedNames.partialPrefix) })
        let record = await f.engine.execute(again, trigger: .manual)
        #expect(record.outcome == .success)
        #expect(!FileOps.exists(partial))
        #expect(f.contents(.left) == f.contents(.right))
        #expect(f.read(.right, "edited.txt") == "edited again")
        let final = try await f.engine.prepare(task)
        #expect(final.plan.items.isEmpty)
    }

    @Test("A failed copy (disk refuses) never leaves a file under the real name")
    func failedCopyLeavesNothing() async throws {
        let f = try Fixture()
        try f.write(.left, "locked/a.txt", "A")
        try f.write(.left, "b.txt", "B")
        let task = f.task(.mirror)
        try FileManager.default.createDirectory(at: f.url(.right, "locked"), withIntermediateDirectories: true)
        chmod(f.url(.right, "locked").path, 0o555)
        defer { chmod(f.url(.right, "locked").path, 0o755) }
        let (_, record) = try await f.sync(task)
        #expect(record.outcome == .partial)
        #expect(record.failed == 1)
        #expect(record.problems.contains { $0.hasPrefix("locked/a.txt") })
        #expect(!f.exists(.right, "locked/a.txt"))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: f.url(.right, "locked").path)
        #expect(leftovers.isEmpty)
        #expect(f.read(.right, "b.txt") == "B")
        // The failed item stays in the next preview.
        chmod(f.url(.right, "locked").path, 0o755)
        let again = try await f.engine.prepare(task)
        #expect(again.plan.operations() == ["locked/a.txt": .copy])
    }

    @Test("One run at a time per task")
    func taskLock() throws {
        let f = try Fixture()
        let id = UUID()
        let first = try #require(TaskLock.acquire(id, paths: f.paths))
        #expect(TaskLock.acquire(id, paths: f.paths) == nil)
        first.release()
        #expect(TaskLock.acquire(id, paths: f.paths) != nil)
    }
}
