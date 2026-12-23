import Darwin
import Foundation
@testable import SynclineCore

/// A throwaway pair of folders under the temporary directory, with helpers to shape them.
final class Fixture {
    let root: URL
    let left: URL
    let right: URL
    let paths: SynclinePaths

    init(_ name: String = #function) throws {
        let safe = name.filter { $0.isLetter || $0.isNumber }
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SynclineTests-\(safe)-\(UUID().uuidString.prefix(6))", isDirectory: true)
        left = root.appendingPathComponent("Left", isDirectory: true)
        right = root.appendingPathComponent("Right", isDirectory: true)
        paths = SynclinePaths(root: root.appendingPathComponent("Data", isDirectory: true))
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: right, withIntermediateDirectories: true)
        try paths.prepare()
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func url(_ side: Side, _ path: String) -> URL { (side == .left ? left : right).appendingPathComponent(path) }

    /// Writes a file, creating folders, and sets its modification date `age` seconds in the past.
    @discardableResult
    func write(_ side: Side, _ path: String, _ text: String, age: TimeInterval = 3600) throws -> URL {
        let url = url(side, path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        try setModified(url, Date().addingTimeInterval(-age))
        return url
    }

    func setModified(_ url: URL, _ date: Date) throws {
        let seconds = date.timeIntervalSince1970
        let spec = timespec(tv_sec: Int(seconds), tv_nsec: Int((seconds - floor(seconds)) * 1_000_000_000))
        try FileOps.setDates(url, created: nil, modified: spec)
    }

    func read(_ side: Side, _ path: String) -> String? {
        (try? Data(contentsOf: url(side, path))).map { String(decoding: $0, as: UTF8.self) }
    }

    func exists(_ side: Side, _ path: String) -> Bool { FileOps.exists(url(side, path)) }

    func remove(_ side: Side, _ path: String) throws { try FileManager.default.removeItem(at: url(side, path)) }

    func move(_ side: Side, _ from: String, _ to: String) throws {
        let target = url(side, to)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url(side, from), to: target)
    }

    /// Every file and link under a side (folders left out), with its text content.
    func contents(_ side: Side) -> [String: String] {
        let scan = try! Scanner(filters: FilterRules(excludeNames: [], includeHidden: true)).scan(root: side == .left ? left : right)
        var result: [String: String] = [:]
        for (path, entry) in scan.entries where entry.kind != .folder {
            result[path] = entry.kind == .symlink ? "-> \(entry.linkTarget ?? "")" : read(side, path)
        }
        return result
    }

    func task(_ mode: SyncMode, configure: (inout SyncTask) -> Void = { _ in }) -> SyncTask {
        var task = SyncTask(name: "Test", left: VolumeCheck.endpoint(for: left), right: VolumeCheck.endpoint(for: right), mode: mode)
        configure(&task)
        return task
    }

    var engine: SyncEngine { SyncEngine(paths: paths) }

    /// Preview, then run everything in it.
    @discardableResult
    func sync(_ task: SyncTask, adjust: (inout PreparedRun) -> Void = { _ in }) async throws -> (PreparedRun, RunRecord) {
        var prepared = try await engine.prepare(task)
        adjust(&prepared)
        let record = await engine.execute(prepared, trigger: .manual)
        return (prepared, record)
    }

    var archiveBase: [Side: URL] {
        [.left: ArchiveLocation.base(for: left), .right: ArchiveLocation.base(for: right)]
    }

    /// Every file in the archive folders beside a side (relative to the run folder).
    func archived(_ side: Side) -> [String: String] {
        let base = archiveBase[side]!
        var result: [String: String] = [:]
        guard let runs = try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) else { return [:] }
        for run in runs {
            let scan = try! Scanner(filters: FilterRules(excludeNames: [], includeHidden: true)).scan(root: run)
            for (path, entry) in scan.entries where entry.kind == .file {
                result[path] = (try? Data(contentsOf: run.appendingPathComponent(path))).map { String(decoding: $0, as: UTF8.self) }
            }
        }
        return result
    }
}

extension SyncPlan {
    func item(_ path: String) -> PlanItem? { items.first { $0.path == path } }
    func operations() -> [String: PlanOperation] {
        Dictionary(items.map { ($0.path, $0.operation) }, uniquingKeysWith: { a, _ in a })
    }
}
