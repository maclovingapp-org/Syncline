import Foundation

public enum EntryKind: UInt8, Codable, Sendable {
    case file, folder, symlink

    public var noun: String {
        switch self {
        case .file: "file"
        case .folder: "folder"
        case .symlink: "link"
        }
    }
}

/// What a scan saw of one item, relative to the task's folder.
///
/// Kept to 32 bytes (fields in this order, the link target interned): a 200,000-file task holds several
/// maps of these at once, and the brief's memory target is 300 MB.
public struct FileEntry: Sendable, Hashable {
    public var size: Int64
    /// Modification date, seconds since 1970 (with fractions).
    public var modified: Double
    /// The file system's file ID (inode). Stays the same when a file is renamed or moved on the same volume.
    public var fileID: UInt64
    private var linkID: UInt32
    public var kind: EntryKind

    public init(kind: EntryKind, size: Int64, modified: Double, fileID: UInt64, linkTarget: String? = nil) {
        self.kind = kind
        self.size = size
        self.modified = modified
        self.fileID = fileID
        linkID = linkTarget.map { LinkTargets.shared.id(for: $0) } ?? 0
    }

    /// For symlinks: where the link points.
    public var linkTarget: String? {
        get { linkID == 0 ? nil : LinkTargets.shared.target(linkID) }
        set { linkID = newValue.map { LinkTargets.shared.id(for: $0) } ?? 0 }
    }

    public var modifiedDate: Date { Date(timeIntervalSince1970: modified) }

    /// Same content by the quick rules: same kind, size and (within the tolerance) modification date;
    /// links compare by target.
    public func matches(_ other: FileEntry, tolerance: Double) -> Bool {
        guard kind == other.kind else { return false }
        switch kind {
        case .folder: return true
        case .symlink: return linkTarget == other.linkTarget
        case .file: return size == other.size && abs(modified - other.modified) <= tolerance
        }
    }
}

/// A file the scan left alone, with the reason in plain words.
public struct ScanNote: Sendable, Hashable, Codable {
    public enum Reason: String, Sendable, Codable {
        case cloudPlaceholder
        case unreadable
        case permissionDenied
        case nameCollision
    }

    public var path: String
    public var reason: Reason

    public init(path: String, reason: Reason) {
        self.path = path
        self.reason = reason
    }

    public var message: String {
        switch reason {
        case .cloudPlaceholder: "Not downloaded from the cloud; skipped"
        case .unreadable: "Couldn't be read"
        case .permissionDenied: "macOS didn't allow Syncline to read it"
        case .nameCollision: "Another item here has the same name in different capitals, and the other disk can't hold both; left alone"
        }
    }
}

/// Everything a scan of one folder found.
public struct ScanResult: Sendable {
    public var entries: [String: FileEntry]
    public var notes: [ScanNote]
    /// Leftover temporary files from an interrupted run (relative paths), cleaned up before the next run.
    public var partialFiles: [String]
    /// Items that are there but aren't in `entries`, for a reason the other side may not share: unreadable, not
    /// downloaded, hidden, or over a size limit. The comparison leaves them, and everything inside them, alone.
    public var unlisted: Set<String> = []

    public init(entries: [String: FileEntry] = [:], notes: [ScanNote] = [], partialFiles: [String] = []) {
        self.entries = entries
        self.notes = notes
        self.partialFiles = partialFiles
    }

    mutating func leaveOut(_ path: String, _ reason: ScanNote.Reason) {
        notes.append(ScanNote(path: path, reason: reason))
        unlisted.insert(path)
    }

    public var fileCount: Int { entries.values.reduce(0) { $0 + ($1.kind == .folder ? 0 : 1) } }
    public var totalBytes: Int64 { entries.values.reduce(0) { $0 + ($1.kind == .file ? $1.size : 0) } }
}

/// Names Syncline itself writes, never synced.
public enum ReservedNames {
    public static let partialPrefix = ".syncline-partial-"
    /// A temporary name that may hold a file's old version (while it's being replaced), so it's never just deleted.
    public static let replacedPrefix = partialPrefix + "old-"
    public static let innerArchiveFolder = ".Syncline Archive"
    public static let archiveSuffix = " (Syncline Archive)"
    /// System bookkeeping folders that are never synced.
    public static let systemNames: Set<String> = [
        ".Spotlight-V100", ".Trashes", ".fseventsd", ".TemporaryItems", ".DocumentRevisions-V100",
        ".PKInstallSandboxManager", ".PKInstallSandboxManager-SystemSoftware", ".com.apple.timemachine.donotpresent",
        "$RECYCLE.BIN", "System Volume Information",
    ]

    public static func isReserved(name: String) -> Bool {
        name.hasPrefix(partialPrefix) || name == innerArchiveFolder || systemNames.contains(name)
    }
}

extension FileEntry: Codable {
    private enum CodingKeys: String, CodingKey { case kind, size, modified, fileID, linkTarget }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(kind: try c.decode(EntryKind.self, forKey: .kind), size: try c.decode(Int64.self, forKey: .size),
                  modified: try c.decode(Double.self, forKey: .modified), fileID: try c.decode(UInt64.self, forKey: .fileID),
                  linkTarget: try c.decodeIfPresent(String.self, forKey: .linkTarget))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encode(size, forKey: .size)
        try c.encode(modified, forKey: .modified)
        try c.encode(fileID, forKey: .fileID)
        try c.encodeIfPresent(linkTarget, forKey: .linkTarget)
    }
}

/// Symlink targets, interned so `FileEntry` stays small. Symlinks are rare; the table stays tiny.
final class LinkTargets: @unchecked Sendable {
    static let shared = LinkTargets()
    private let lock = NSLock()
    private var ids: [String: UInt32] = [:]
    private var targets: [String] = [""]

    func id(for target: String) -> UInt32 {
        lock.withLock {
            if let id = ids[target] { return id }
            targets.append(target)
            let id = UInt32(targets.count - 1)
            ids[target] = id
            return id
        }
    }

    func target(_ id: UInt32) -> String {
        lock.withLock { Int(id) < targets.count ? targets[Int(id)] : "" }
    }
}
