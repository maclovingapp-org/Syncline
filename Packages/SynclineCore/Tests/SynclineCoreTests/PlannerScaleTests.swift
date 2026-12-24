import Foundation
import Testing
@testable import SynclineCore

/// Renames and deletions in big trees, on made-up scans (no disk).
@Suite("Planner at scale", .serialized)
struct PlannerScaleTests {
    /// `folders` × `files` entries, each side with its own file IDs.
    static func tree(folders: Int, files: Int, prefix: String = "Folder", idBase: UInt64) -> ScanResult {
        var result = ScanResult()
        var id = idBase
        for folder in 0..<folders {
            let path = "\(prefix) \(folder)"
            result.entries[path] = FileEntry(kind: .folder, size: 0, modified: 1, fileID: id)
            id += 1
            for file in 0..<files {
                result.entries["\(path)/file \(file).dat"] = FileEntry(kind: .file, size: 10, modified: 1000, fileID: id)
                id += 1
            }
        }
        return result
    }

    static func memory(_ left: ScanResult, _ right: ScanResult) -> Snapshot {
        var records: [String: BaseRecord] = [:]
        for (path, entry) in left.entries { records[path] = BaseRecord(left: entry, right: right.entries[path]) }
        return Snapshot(taskID: UUID(), records: records)
    }

    @Test("3,000 renamed files among 30,000")
    func renamedFiles() throws {
        let left = Self.tree(folders: 300, files: 100, idBase: 1), right = Self.tree(folders: 300, files: 100, idBase: 1_000_000)
        var renamed = left
        for folder in 0..<30 {
            for file in 0..<100 {
                let entry = renamed.entries.removeValue(forKey: "Folder \(folder)/file \(file).dat")!
                renamed.entries["Folder \(folder)/renamed \(file).dat"] = entry
            }
        }
        let start = ContinuousClock.now
        let planned = try Planner(mode: .twoWay).plan(taskID: UUID(), left: renamed, right: right, base: Self.memory(left, right))
        print("PERF: 3,000 renamed files planned in \(ContinuousClock.now - start)")
        #expect(planned.plan.items.count == 3000 && planned.plan.items.allSatisfy { $0.operation == .move })
    }

    @Test("300 renamed folders")
    func renamedFolders() throws {
        let left = Self.tree(folders: 300, files: 100, idBase: 1), right = Self.tree(folders: 300, files: 100, idBase: 1_000_000)
        let renamed = Self.tree(folders: 300, files: 100, prefix: "Album", idBase: 1)
        let start = ContinuousClock.now
        let planned = try Planner(mode: .mirror).plan(taskID: UUID(), left: renamed, right: right, base: Self.memory(left, right))
        print("PERF: 300 renamed folders of 100 files planned in \(ContinuousClock.now - start)")
        #expect(planned.plan.items.count == 300 && planned.plan.items.allSatisfy { $0.operation == .move && $0.kind == .folder })
        #expect(Set(planned.right.keys) == Set(renamed.entries.keys))
    }

    @Test("2,000 deleted folders")
    func deletedFolders() throws {
        let left = Self.tree(folders: 1, files: 1, idBase: 1), right = Self.tree(folders: 2001, files: 10, idBase: 1_000_000)
        let start = ContinuousClock.now
        let planned = try Planner(mode: .mirror).plan(taskID: UUID(), left: left, right: right, base: nil)
        print("PERF: 2,000 deleted folders of 10 files planned in \(ContinuousClock.now - start)")
        #expect(planned.plan.items.filter { $0.kind == .folder && $0.operation == .delete }.count == 2000)
    }
}
