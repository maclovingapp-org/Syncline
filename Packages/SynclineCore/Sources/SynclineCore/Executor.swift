import Darwin
import Foundation

public enum ItemOutcome: Sendable, Hashable {
    case done
    case skipped
    case failed(String)

    public var isFailure: Bool { if case .failed = self { true } else { false } }
}

public struct ExecutionProgress: Sendable {
    public var completedItems: Int
    public var totalItems: Int
    public var bytesCopied: Int64
    public var totalBytes: Int64
    public var currentPath: String?

    public init(completedItems: Int, totalItems: Int, bytesCopied: Int64, totalBytes: Int64, currentPath: String?) {
        self.completedItems = completedItems
        self.totalItems = totalItems
        self.bytesCopied = bytesCopied
        self.totalBytes = totalBytes
        self.currentPath = currentPath
    }

    public var fraction: Double {
        if totalBytes > 0 {
            let bytes = Double(bytesCopied) / Double(totalBytes)
            let items = totalItems == 0 ? 1 : Double(completedItems) / Double(totalItems)
            return min(1, bytes * 0.8 + items * 0.2)
        }
        return totalItems == 0 ? 1 : Double(completedItems) / Double(totalItems)
    }
}

public struct ExecutionResult: Sendable {
    public var outcomes: [Int: ItemOutcome]
    /// The state of every path a step touched, per side (nil: no longer there).
    public var touched: [Side: [String: FileEntry?]]
    public var bytesCopied: Int64
    public var archiveFolders: [Side: URL]
    /// The run stopped early (a move failed, or it was cancelled).
    public var stoppedEarly: Bool
    public var notes: [String]
    public var hashes: [String: String]

    public var failures: [(Int, String)] {
        outcomes.compactMap { id, outcome in
            if case let .failed(message) = outcome { return (id, message) }
            return nil
        }.sorted { $0.0 < $1.0 }
    }
}

/// Carries out a plan. Every copy is written to a temporary name beside its destination and renamed into
/// place, so a failed or interrupted copy never leaves a half-written file under the real name.
/// Replaced and deleted items go to the archive (or the Trash), never straight to nothing.
public final class Executor: @unchecked Sendable {
    public let roots: [Side: URL]
    public let verify: Bool
    public let archiver: Archiver
    private let sameVolume: Bool
    private let progress: (@Sendable (ExecutionProgress) -> Void)?

    private var outcomes: [Int: ItemOutcome] = [:]
    private var touched: [Side: [String: FileEntry?]] = [.left: [:], .right: [:]]
    private var hashes: [String: String] = [:]
    private var notes: [String] = []
    private var bytesCopied: Int64 = 0
    private var completed = 0
    private var total = 0
    private var totalBytes: Int64 = 0
    private var lastReport = Date.distantPast

    public init(left: URL, right: URL, verify: Bool, archive: ArchiveDestination, runDate: Date = Date(),
                progress: (@Sendable (ExecutionProgress) -> Void)? = nil) {
        roots = [.left: left.standardizedFileURL, .right: right.standardizedFileURL]
        self.verify = verify
        archiver = Archiver(roots: roots, destination: archive, runDate: runDate)
        let leftDevice = FileOps.device(of: left)
        sameVolume = leftDevice != nil && leftDevice == FileOps.device(of: right)
        self.progress = progress
    }

    private func url(_ side: Side, _ path: String) -> URL {
        roots[side]!.appendingPathComponent(path)
    }

    private func record(_ side: Side, _ path: String) {
        touched[side]![path] = FileOps.lstatEntry(url(side, path))
    }

    private func report(_ path: String?, force: Bool = false) {
        guard let progress else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastReport) > 0.1 else { return }
        lastReport = now
        progress(ExecutionProgress(completedItems: completed, totalItems: total, bytesCopied: bytesCopied,
                                   totalBytes: totalBytes, currentPath: path))
    }

    public func execute(_ plan: SyncPlan, writableSides: [Side]) -> ExecutionResult {
        total = plan.items.count
        totalBytes = plan.counts.bytesToCopy
        var stoppedEarly = false

        // Leftovers from an interrupted run are partial copies: remove them first.
        for side in writableSides {
            for path in plan.partialFiles[side] ?? [] {
                if let original = FileOps.replacedPath(ofLeftover: path) {
                    // The run stopped while a file was being replaced: this may be the only copy of its old version.
                    if (try? archiver.archive(url(side, path), side: side, relativePath: original)) != nil {
                        notes.append("Kept an earlier version of \(original) after an interrupted run")
                    }
                } else {
                    try? FileOps.remove(url(side, path))
                }
            }
        }
        for side in Side.allCases where !writableSides.contains(side) && !(plan.partialFiles[side] ?? []).isEmpty {
            notes.append("Temporary files from an interrupted run are on the \(side.title.lowercased()), which Syncline doesn't write to")
        }

        // Phases: moves, new folders, files, deletions of files, deletions of folders (deepest first).
        let items = plan.items
        let moves = items.filter { $0.steps.contains { if case .move = $0 { true } else { false } } }
        let moveIDs = Set(moves.map(\.id))
        let folders = items.filter { $0.kind == .folder && !moveIDs.contains($0.id) && !$0.steps.contains(where: \.isDelete) }
        let files = items.filter { $0.kind != .folder && !moveIDs.contains($0.id) && !$0.steps.contains(where: \.isDelete) }
        let fileDeletes = items.filter { $0.kind != .folder && $0.steps.contains(where: \.isDelete) }
        let folderDeletes = items.filter { $0.kind == .folder && $0.steps.contains(where: \.isDelete) }
            .sorted { $0.path.split(separator: "/").count > $1.path.split(separator: "/").count }

        for item in items where item.steps.isEmpty {
            outcomes[item.id] = .skipped
            completed += 1
        }

        for item in moves {
            if Task.isCancelled { stoppedEarly = true; break }
            run(item)
            if outcomes[item.id]?.isFailure == true {
                // Everything after a failed move would be planned against the wrong paths: stop here.
                notes.append("The run stopped because a move failed, so nothing else was changed")
                stoppedEarly = true
                break
            }
        }
        var createdFolders: [(Side, String)] = []
        if !stoppedEarly {
            for group in [folders, files, fileDeletes, folderDeletes] {
                for item in group {
                    if Task.isCancelled { stoppedEarly = true; break }
                    run(item)
                    if item.kind == .folder, outcomes[item.id] == .done {
                        for step in item.steps { if case let .copy(from, path, _) = step { createdFolders.append((from.other, path)) } }
                    }
                }
                if stoppedEarly { break }
            }
        }
        // Folder dates change as files are added; set them last, deepest first.
        for (side, path) in createdFolders.sorted(by: { $0.1.split(separator: "/").count > $1.1.split(separator: "/").count }) {
            try? FileOps.copyDates(from: url(side.other, path), to: url(side, path))
            record(side, path)
        }
        report(nil, force: true)
        return ExecutionResult(outcomes: outcomes, touched: touched, bytesCopied: bytesCopied,
                               archiveFolders: archiver.usedFolders, stoppedEarly: stoppedEarly, notes: notes, hashes: hashes)
    }

    private func run(_ item: PlanItem) {
        report(item.path)
        do {
            for step in item.steps { try perform(step, item: item) }
            outcomes[item.id] = .done
        } catch is CancellationError {
            outcomes[item.id] = .failed("Stopped before it finished")
        } catch {
            outcomes[item.id] = .failed((error as? FileOpError)?.message ?? error.localizedDescription)
        }
        completed += 1
        report(item.path)
    }

    private func perform(_ step: PlanStep, item: PlanItem) throws {
        switch step {
        case let .copy(from, path, kind):
            try copy(from: from, path: path, kind: kind, expected: from.other == .left ? item.left : item.right)
        case let .delete(on, path, kind):
            try delete(on: on, path: path, kind: kind, expected: on == .left ? item.left : item.right)
        case let .move(on, from, to):
            try FileOps.ensureParents(of: to, in: roots[on]!, sourceRoot: roots[on.other])
            try FileOps.renameExclusive(url(on, from), to: url(on, to))
            touched[on]![from] = .some(nil)
            record(on, to)
        case let .keepBoth(path):
            let conflictPath = Self.conflictCopyPath(for: path, side: .right, existing: { FileOps.exists(self.url(.left, $0)) || FileOps.exists(self.url(.right, $0)) })
            try FileOps.renameExclusive(url(.right, path), to: url(.right, conflictPath))
            touched[.right]![path] = .some(nil)
            record(.right, conflictPath)
            try copy(from: .left, path: path, kind: item.kind, expected: nil)
            try copy(from: .right, path: conflictPath, kind: item.kind, expected: nil)
        }
    }

    /// "Report.pages" becomes "Report (right copy 2026-11-13).pages", or "… 2" when that's taken.
    static func conflictCopyPath(for path: String, side: Side, date: Date = Date(), existing: (String) -> Bool) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let nsPath = path as NSString
        let folder = nsPath.deletingLastPathComponent
        let ext = nsPath.pathExtension
        let stem = (nsPath.lastPathComponent as NSString).deletingPathExtension
        var counter = 1
        while true {
            let suffix = counter == 1 ? "" : " \(counter)"
            let name = "\(stem) (\(side.title.lowercased()) copy \(formatter.string(from: date))\(suffix))" + (ext.isEmpty ? "" : ".\(ext)")
            let candidate = folder.isEmpty ? name : folder + "/" + name
            if !existing(candidate) { return candidate }
            counter += 1
        }
    }

    /// A preview can sit on screen for hours. What's about to be replaced or deleted must still be what the
    /// comparison saw; otherwise someone's newer work would be put away without them having seen it.
    private func checkUnchanged(_ existing: FileEntry?, expected: FileEntry?, name: String, side: Side) throws {
        guard let existing, existing.kind != .folder else { return }
        if let expected, existing.matches(expected, tolerance: 2) { return }
        throw FileOpError("\(name) changed on the \(side.title.lowercased()) after the comparison, so it was left alone")
    }

    private func copy(from source: Side, path: String, kind: EntryKind, expected: FileEntry?) throws {
        let destinationSide = source.other
        let sourceURL = url(source, path)
        let destinationURL = url(destinationSide, path)
        guard let sourceEntry = FileOps.lstatEntry(sourceURL) else {
            throw FileOpError("\(sourceURL.lastPathComponent) is no longer on the \(source.title.lowercased())", code: ENOENT)
        }
        try FileOps.ensureParents(of: path, in: roots[destinationSide]!, sourceRoot: roots[source])
        let existing = FileOps.lstatEntry(destinationURL)
        try checkUnchanged(existing, expected: expected, name: destinationURL.lastPathComponent, side: destinationSide)

        if sourceEntry.kind == .folder {
            if let existing, existing.kind != .folder {
                try archiver.archive(destinationURL, side: destinationSide, relativePath: path)
            }
            try FileOps.makeFolder(at: destinationURL, like: sourceURL)
            record(destinationSide, path)
            record(source, path)
            return
        }

        var partial = FileOps.partialURL(for: destinationURL)
        do {
            try FileOps.copyItem(from: sourceURL, to: partial, clone: sameVolume)
            if sourceEntry.kind == .file {
                bytesCopied += sourceEntry.size
                if verify {
                    let sourceHash = try FileOps.sha256(of: sourceURL)
                    let copyHash = try FileOps.sha256(of: partial)
                    guard sourceHash == copyHash else {
                        throw FileOpError("The copy of \(sourceURL.lastPathComponent) didn't match the original")
                    }
                    hashes[path] = sourceHash
                }
            }
            if Task.isCancelled { throw CancellationError() }

            if let existing {
                // From here the temporary name can come to hold the old version; the name says so, in case the run
                // is cut off before that version reaches the archive.
                let marked = FileOps.partialURL(for: destinationURL, replacing: true)
                try FileOps.rename(partial, to: marked)
                partial = marked
                // The Trash shows the name an item had when it was trashed, so there the old version goes first.
                if archiver.destination != .trash, existing.kind == .file || existing.kind == .symlink,
                   sourceEntry.kind == existing.kind, FileOps.swap(partial, destinationURL) {
                    // The new copy is in place; the old version now sits at the temporary name.
                    do {
                        try archiver.archive(partial, side: destinationSide, relativePath: path)
                    } catch {
                        try putBack(oldVersionAt: partial, to: destinationURL, side: destinationSide, path: path, after: error)
                    }
                } else {
                    try archiver.archive(destinationURL, side: destinationSide, relativePath: path)
                    try FileOps.renameExclusive(partial, to: destinationURL)
                }
            } else {
                try FileOps.renameExclusive(partial, to: destinationURL)
            }
        } catch let error as KeptOldVersion {
            // The temporary name may hold the only copy of the old version.
            throw error
        } catch {
            try? FileOps.remove(partial)
            throw error
        }
        record(destinationSide, path)
        // As it was before the copy: a change made during the copy is then seen as one next time.
        touched[source]![path] = .some(sourceEntry)
    }

    /// The old version couldn't be archived: swaps it back into place, so the only copy of it is never deleted with
    /// the temporary file. Always throws.
    private func putBack(oldVersionAt partial: URL, to destination: URL, side: Side, path: String, after error: any Error) throws -> Never {
        if FileOps.exists(partial), !FileOps.swap(partial, destination) {
            // The disk stopped accepting changes. A normal name keeps the next run from clearing it as a leftover.
            let kept = Self.conflictCopyPath(for: path, side: side) { FileOps.exists(url(side, $0)) }
            let keptURL = url(side, kept)
            if (try? FileOps.renameExclusive(partial, to: keptURL)) == nil {
                throw KeptOldVersion(message: "\(error.localizedDescription). The old version is kept as \(partial.lastPathComponent)")
            }
            throw KeptOldVersion(message: "\(error.localizedDescription). The old version is kept as \(keptURL.lastPathComponent)")
        }
        throw error
    }

    private struct KeptOldVersion: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private func delete(on side: Side, path: String, kind: EntryKind, expected: FileEntry?) throws {
        let target = url(side, path)
        guard let existing = FileOps.lstatEntry(target) else {
            touched[side]![path] = .some(nil)
            return
        }
        if existing.kind == .folder {
            // Only an empty folder goes (apart from Finder's .DS_Store); one that still holds files outside
            // the filters stays.
            let contents = (try? FileManager.default.contentsOfDirectory(atPath: target.path)) ?? []
            if contents.allSatisfy({ $0 == ".DS_Store" }) {
                for name in contents { try? FileOps.remove(target.appendingPathComponent(name)) }
                if rmdir(target.path) != 0 {
                    throw FileOpError.posix("Couldn't remove the folder \(target.lastPathComponent)")
                }
                touched[side]![path] = .some(nil)
            } else {
                notes.append("Kept the folder \(path) on the \(side.title.lowercased()) because it holds files outside this task's filters")
                record(side, path)
            }
            return
        }
        try checkUnchanged(existing, expected: expected, name: target.lastPathComponent, side: side)
        try archiver.archive(target, side: side, relativePath: path)
        touched[side]![path] = .some(nil)
    }
}

extension PlanStep {
    var isDelete: Bool { if case .delete = self { true } else { false } }
}
