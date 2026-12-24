import Darwin
import Foundation

/// Where replaced and deleted files go: a dated folder beside the destination folder, so nothing is
/// ever lost straight away. "Photos" keeps its archive in "Photos (Syncline Archive)/2026-11-13 22.15.03/".
/// A folder at the top of a disk keeps it inside, in ".Syncline Archive".
public enum ArchiveLocation {
    public static func base(for root: URL) -> URL {
        let root = root.standardizedFileURL
        let parent = root.deletingLastPathComponent()
        let isVolumeRoot = root.path == "/" || (try? root.resourceValues(forKeys: [.isVolumeKey]).isVolume) == true
        if isVolumeRoot || access(parent.path, W_OK) != 0 {
            return root.appendingPathComponent(ReservedNames.innerArchiveFolder, isDirectory: true)
        }
        return parent.appendingPathComponent(root.lastPathComponent + ReservedNames.archiveSuffix, isDirectory: true)
    }

    public static let stampFormat = "yyyy-MM-dd HH.mm.ss"

    public static func stamp(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = stampFormat
        return formatter.string(from: date)
    }

    public static func date(fromStamp stamp: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = stampFormat
        return formatter.date(from: String(stamp.prefix(stampFormat.count)))
    }
}

/// Moves items into one run's archive folder (or the Trash), creating it on first use.
public final class Archiver: @unchecked Sendable {
    public let destination: ArchiveDestination
    public let stamp: String
    private let roots: [Side: URL]
    private var runFolders: [Side: URL] = [:]
    private let lock = NSLock()

    public init(roots: [Side: URL], destination: ArchiveDestination, runDate: Date) {
        self.roots = roots
        self.destination = destination
        stamp = ArchiveLocation.stamp(for: runDate)
    }

    /// The archive folders this run wrote to.
    public var usedFolders: [Side: URL] { lock.withLock { runFolders } }

    private func runFolder(_ side: Side) throws -> URL {
        try lock.withLock {
            if let folder = runFolders[side] { return folder }
            var folder = ArchiveLocation.base(for: roots[side]!).appendingPathComponent(stamp, isDirectory: true)
            var suffix = 2
            while FileManager.default.fileExists(atPath: folder.path) && runFolders[side] == nil {
                folder = ArchiveLocation.base(for: roots[side]!).appendingPathComponent("\(stamp) \(suffix)", isDirectory: true)
                suffix += 1
            }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            } catch {
                throw FileOpError("Couldn't create the archive folder beside the \(side.title.lowercased()) folder")
            }
            runFolders[side] = folder
            return folder
        }
    }

    /// Moves the item at `url` (inside the side's folder, at `relativePath`) out of the way, keeping it.
    @discardableResult
    public func archive(_ url: URL, side: Side, relativePath: String) throws -> URL? {
        if destination == .trash {
            var resulting: NSURL?
            if (try? FileManager.default.trashItem(at: url, resultingItemURL: &resulting)) != nil {
                return resulting as URL?
            }
            // No Trash on this disk (some shares): fall back to the archive folder.
        }
        let target = try runFolder(side).appendingPathComponent(relativePath)
        try FileOps.ensureParents(of: relativePath, in: try runFolder(side), sourceRoot: nil)
        var finalTarget = target
        var counter = 2
        while FileOps.exists(finalTarget) {
            finalTarget = target.deletingLastPathComponent().appendingPathComponent("\(target.lastPathComponent) \(counter)")
            counter += 1
        }
        if Darwin.rename(url.path, finalTarget.path) != 0 {
            let code = errno
            guard code == EXDEV else { throw FileOpError.posix("Couldn't archive \(url.lastPathComponent)", code) }
            // The archive is on another volume (the folder is a mount point): copy, then remove.
            if FileOps.lstatEntry(url)?.kind == .folder {
                try FileManager.default.copyItem(at: url, to: finalTarget)
            } else {
                try FileOps.copyItem(from: url, to: finalTarget, clone: false)
            }
            try FileOps.remove(url)
        }
        return finalTarget
    }
}

/// One run's archive folder on one side.
public struct ArchiveRun: Identifiable, Sendable, Hashable {
    public var id: String { url.path }
    public var side: Side
    public var url: URL
    public var date: Date
}

public struct ArchivedFile: Identifiable, Sendable, Hashable {
    public var id: String { url.path }
    public var run: ArchiveRun
    /// The path inside the task where the file used to be.
    public var relativePath: String
    public var url: URL
    public var size: Int64
}

/// Lists, restores and prunes a task's archives.
public enum ArchiveBrowser {
    public static func runs(for task: SyncTask) -> [ArchiveRun] {
        var runs: [ArchiveRun] = []
        for side in Side.allCases {
            let base = ArchiveLocation.base(for: task.endpoint(side).url)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { continue }
            for name in names {
                guard let date = ArchiveLocation.date(fromStamp: name) else { continue }
                runs.append(ArchiveRun(side: side, url: base.appendingPathComponent(name, isDirectory: true), date: date))
            }
        }
        return runs.sorted { $0.date > $1.date }
    }

    public static func files(in run: ArchiveRun) -> [ArchivedFile] {
        guard let enumerator = FileManager.default.enumerator(
            at: run.url, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey], options: []
        ) else { return [] }
        var files: [ArchivedFile] = []
        let prefix = run.url.standardizedFileURL.path + "/"
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if values?.isDirectory == true { continue }
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(prefix) else { continue }
            files.append(ArchivedFile(run: run, relativePath: String(path.dropFirst(prefix.count)), url: url,
                                      size: Int64(values?.fileSize ?? 0)))
        }
        return files.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
    }

    /// Puts an archived file back where it was. Whatever is there now is archived first, so nothing is lost.
    @discardableResult
    public static func restore(_ file: ArchivedFile, task: SyncTask, date: Date = Date()) throws -> URL {
        let root = task.endpoint(file.run.side).url
        let destination = root.appendingPathComponent(file.relativePath)
        try FileOps.ensureParents(of: file.relativePath, in: root, sourceRoot: nil)
        // Copied first: if that fails, what's there now hasn't been touched.
        let partial = FileOps.partialURL(for: destination)
        do {
            try FileOps.copyItem(from: file.url, to: partial, clone: true)
            if FileOps.exists(destination) {
                let archiver = Archiver(roots: [.left: task.left.url, .right: task.right.url], destination: .archiveFolder, runDate: date)
                try archiver.archive(destination, side: file.run.side, relativePath: file.relativePath)
            }
            try FileOps.renameExclusive(partial, to: destination)
        } catch {
            try? FileOps.remove(partial)
            throw error
        }
        return destination
    }

    /// Removes archive runs older than the task's limit. Returns how many were removed.
    @discardableResult
    public static func prune(task: SyncTask, now: Date = Date()) -> Int {
        guard let days = task.archive.pruneAfterDays else { return 0 }
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        var removed = 0
        for run in runs(for: task) where run.date < cutoff {
            if (try? FileManager.default.removeItem(at: run.url)) != nil { removed += 1 }
        }
        // Drop the archive folder itself once it's empty.
        for side in Side.allCases {
            let base = ArchiveLocation.base(for: task.endpoint(side).url)
            if let contents = try? FileManager.default.contentsOfDirectory(atPath: base.path),
               contents.allSatisfy({ $0 == ".DS_Store" }) {
                try? FileManager.default.removeItem(at: base)
            }
        }
        return removed
    }
}
