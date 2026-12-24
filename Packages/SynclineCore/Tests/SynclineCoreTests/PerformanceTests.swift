import Darwin
import Foundation
import Testing
@testable import SynclineCore

func residentMegabytes() -> Double {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : 0
}

/// The brief's target: compare 200,000 files in under 30 seconds on an SSD, under 300 MB.
/// Opt-in (it writes 400,000 small files): `SYNCLINE_PERF=1 script/test.sh --core`.
@Suite("Performance", .enabled(if: ProcessInfo.processInfo.environment["SYNCLINE_PERF"] == "1"))
struct PerformanceTests {
    @Test("Where the memory goes", .enabled(if: ProcessInfo.processInfo.environment["SYNCLINE_PERF_PROFILE"] == "1"))
    func profile() throws {
        let root = URL(fileURLWithPath: "/private/tmp/SynclinePerfFixture")
        let left = root.appendingPathComponent("L"), right = root.appendingPathComponent("R")
        if !FileManager.default.fileExists(atPath: right.path) {
            let payload = Data(repeating: 0x61, count: 64)
            for side in [left, right] {
                for folder in 0..<1000 {
                    let dir = side.appendingPathComponent(String(format: "Folder %04d/Sub", folder))
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    for file in 0..<200 { FileManager.default.createFile(atPath: dir.appendingPathComponent("file \(file).dat").path, contents: payload) }
                }
            }
        }
        malloc_zone_pressure_relief(nil, 0)
        print("PROFILE start \(Int(residentMegabytes())) MB")
        let scanner = Scanner(filters: FilterRules())
        let l = try scanner.scan(root: left)
        malloc_zone_pressure_relief(nil, 0)
        print("PROFILE after left scan \(Int(residentMegabytes())) MB")
        let r = try scanner.scan(root: right)
        malloc_zone_pressure_relief(nil, 0)
        print("PROFILE after right scan \(Int(residentMegabytes())) MB")
        let planned = try Planner(mode: .twoWay).plan(taskID: UUID(), left: l, right: r, base: nil)
        print("PROFILE after plan (no relief) \(Int(residentMegabytes())) MB, \(planned.plan.items.count) items")
        malloc_zone_pressure_relief(nil, 0)
        print("PROFILE after plan \(Int(residentMegabytes())) MB")
        var records: [String: BaseRecord] = [:]
        for (path, entry) in planned.left { records[path] = BaseRecord(left: entry, right: planned.right[path]) }
        let snapshot = Snapshot(taskID: UUID(), records: records)
        let data = SnapshotCodec.encode(snapshot)
        print("PROFILE snapshot encoded \(data.count / 1_048_576) MB, resident \(Int(residentMegabytes())) MB")
        malloc_zone_pressure_relief(nil, 0)
        let decoded = try SnapshotCodec.decode(data)
        print("PROFILE snapshot decoded \(decoded.records.count), resident \(Int(residentMegabytes())) MB")
    }

    @Test("Scanning 100,000 files: bulk listing against one stat per file")
    func scanSpeed() throws {
        let f = try Fixture()
        for folder in 0..<500 {
            let dir = f.left.appendingPathComponent("Folder \(folder)/Sub")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for file in 0..<200 { close(open(dir.path + "/file \(file).dat", O_CREAT | O_WRONLY, 0o644)) }
        }
        let scanner = Scanner(filters: .standard)
        _ = try scanner.scan(root: f.left)
        for _ in 0..<4 {
            for bulk in [true, false] {
                let start = ContinuousClock.now
                let count = try scanner.scan(root: f.left, reader: FolderReader(allowsBulk: bulk)).entries.count
                print("PERF: scan of \(count) items, \(bulk ? "bulk" : "stat each"): \(ContinuousClock.now - start)")
            }
        }
        let scan = try scanner.scan(root: f.left)
        let base = PlannerScaleTests.memory(scan, scan)
        for insensitive in [Set<Side>(), [.left, .right]] {
            var planner = Planner(mode: .twoWay)
            planner.caseInsensitiveSides = insensitive
            let start = ContinuousClock.now
            _ = try planner.plan(taskID: UUID(), left: scan, right: scan, base: base)
            print("PERF: plan of 100,000 unchanged files, \(insensitive.isEmpty ? "names as they are" : "ignoring capitals"): \(ContinuousClock.now - start)")
        }
    }

    @Test("Compare 200,000 files on each side")
    func compare200k() async throws {
        let f = try Fixture()
        let filesPerFolder = 200
        let folders = 1000
        let payload = Data(repeating: 0x61, count: 64)
        let date = Date().addingTimeInterval(-86_400)
        for side in [f.left, f.right] {
            for folder in 0..<folders {
                try autoreleasepool {
                    let dir = side.appendingPathComponent(String(format: "Folder %04d/Sub", folder))
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    for file in 0..<filesPerFolder {
                        let url = dir.appendingPathComponent("file \(file).dat")
                        FileManager.default.createFile(atPath: url.path, contents: payload, attributes: [.modificationDate: date])
                    }
                }
            }
        }
        // Some differences, so the plan has work in it.
        for folder in stride(from: 0, to: folders, by: 50) {
            try Data("changed".utf8).write(to: f.left.appendingPathComponent(String(format: "Folder %04d/Sub/file 0.dat", folder)))
        }
        let task = f.task(.twoWay)
        let clock = ContinuousClock()
        malloc_zone_pressure_relief(nil, 0)
        let before = residentMegabytes()
        do {
            let start = clock.now
            let prepared = try await f.engine.prepare(task)
            let elapsed = clock.now - start
            let after = residentMegabytes()
            print("PERF: 2 x \(prepared.plan.leftFileCount) files compared in \(elapsed); \(prepared.plan.items.count) changes; resident \(Int(before)) MB -> \(Int(after)) MB (+\(Int(after - before)))")
            #expect(prepared.plan.leftFileCount == folders * filesPerFolder)
            #expect(elapsed < .seconds(30))
            // The app starts at about 60 MB; the compare must fit in the rest of 300 MB.
            #expect(after - before < 240)
            let record = await f.engine.execute(prepared, trigger: .manual)
            #expect(record.outcome == .success)
        }
        malloc_zone_pressure_relief(nil, 0)
        let between = residentMegabytes()
        let second = clock.now
        let again = try await f.engine.prepare(task)
        let peak = residentMegabytes()
        print("PERF: second compare with memory in \(clock.now - second); \(again.plan.items.count) changes; resident \(Int(between)) MB -> \(Int(peak)) MB (+\(Int(peak - before)) over the start)")
        #expect(again.plan.items.isEmpty)
        #expect(peak - before < 240)
    }
}
