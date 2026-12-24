import Foundation

/// Which way a task keeps its two folders in step.
public enum SyncMode: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Left to right. The right folder becomes an exact copy of the left; extra files on the right are archived.
    case mirror
    /// Changes on either side go to the other side. Needs the memory of the last run.
    case twoWay
    /// Left to right, never deleting on the right. Replaced files are kept in the archive.
    case backup

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .mirror: "Mirror"
        case .twoWay: "Two-way"
        case .backup: "Backup"
        }
    }

    public var summary: String {
        switch self {
        case .mirror: "Right becomes an exact copy of left. Extra files on the right are archived."
        case .twoWay: "Changes on either side are copied to the other. Conflicts are shown first."
        case .backup: "New and changed files go from left to right. Nothing on the right is deleted."
        }
    }
}

/// One side of a task.
public enum Side: String, Codable, Sendable, CaseIterable {
    case left, right

    public var other: Side { self == .left ? .right : .left }
    public var title: String { self == .left ? "Left" : "Right" }
}

/// A folder at one end of a task, with the identity of the volume it lives on, so a missing or
/// different disk is reported as "not available" instead of being read as an empty folder.
public struct FolderEndpoint: Codable, Sendable, Hashable {
    public var path: String
    /// The volume's UUID when the folder was chosen (nil for volumes that have none, such as some shares).
    public var volumeUUID: String?
    public var volumeName: String?
    /// The volume's mount point when the folder was chosen, e.g. "/Volumes/Archive" or "/".
    public var volumePath: String?
    public var isRemovable: Bool
    public var isNetwork: Bool

    public init(path: String, volumeUUID: String? = nil, volumeName: String? = nil, volumePath: String? = nil,
                isRemovable: Bool = false, isNetwork: Bool = false) {
        self.path = path
        self.volumeUUID = volumeUUID
        self.volumeName = volumeName
        self.volumePath = volumePath
        self.isRemovable = isRemovable
        self.isNetwork = isNetwork
    }

    public var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

    /// The same path on the same disk.
    public func isSameFolder(as other: FolderEndpoint) -> Bool { path == other.path && volumeUUID == other.volumeUUID }

    public var displayName: String { url.lastPathComponent.isEmpty ? path : url.lastPathComponent }
}

/// Which files a task looks at. Patterns are shell-style (`*.tmp`, `Cache*`), matched against names;
/// folder patterns are matched against the folder's path inside the task (`Build`, `*/node_modules`).
public struct FilterRules: Codable, Sendable, Hashable {
    /// Only names matching one of these are included (folders are always walked). Empty means everything.
    public var includeNames: [String]
    public var excludeNames: [String]
    /// Extensions without the dot. With `extensionsAreIncluded`, only these extensions are synced;
    /// otherwise these extensions are left out.
    public var extensions: [String]
    public var extensionsAreIncluded: Bool
    public var minimumSize: Int64?
    public var maximumSize: Int64?
    public var includeHidden: Bool
    public var excludeFolders: [String]

    public init(includeNames: [String] = [], excludeNames: [String] = [".DS_Store"], extensions: [String] = [],
                extensionsAreIncluded: Bool = false, minimumSize: Int64? = nil, maximumSize: Int64? = nil,
                includeHidden: Bool = false, excludeFolders: [String] = []) {
        self.includeNames = includeNames
        self.excludeNames = excludeNames
        self.extensions = extensions
        self.extensionsAreIncluded = extensionsAreIncluded
        self.minimumSize = minimumSize
        self.maximumSize = maximumSize
        self.includeHidden = includeHidden
        self.excludeFolders = excludeFolders
    }

    public static let standard = FilterRules()
}

/// A time of day, in the Mac's time zone.
public struct TimeOfDay: Codable, Sendable, Hashable, Comparable {
    public var hour: Int
    public var minute: Int

    public init(hour: Int, minute: Int) {
        self.hour = max(0, min(23, hour))
        self.minute = max(0, min(59, minute))
    }

    public static func < (a: TimeOfDay, b: TimeOfDay) -> Bool { (a.hour, a.minute) < (b.hour, b.minute) }

    public var label: String { String(format: "%02d:%02d", hour, minute) }
}

/// When a task runs on its own. Manual runs are always possible.
public struct Triggers: Codable, Sendable, Hashable {
    /// Every N minutes (nil = off). The interface offers minutes and hours.
    public var intervalMinutes: Int?
    public var dailyTimes: [TimeOfDay]
    /// Run when either folder's disk is connected.
    public var onVolumeConnect: Bool
    /// Run when files change in a folder, after `settleSeconds` without further changes.
    public var onFileChange: Bool
    public var settleSeconds: Int
    /// Scheduled runs prepare a preview and wait for the person's OK instead of syncing.
    public var askBeforeScheduledRuns: Bool
    /// Scheduled runs are paused (the triggers are kept).
    public var paused: Bool

    public init(intervalMinutes: Int? = nil, dailyTimes: [TimeOfDay] = [], onVolumeConnect: Bool = false,
                onFileChange: Bool = false, settleSeconds: Int = 30, askBeforeScheduledRuns: Bool = false,
                paused: Bool = false) {
        self.intervalMinutes = intervalMinutes
        self.dailyTimes = dailyTimes
        self.onVolumeConnect = onVolumeConnect
        self.onFileChange = onFileChange
        self.settleSeconds = settleSeconds
        self.askBeforeScheduledRuns = askBeforeScheduledRuns
        self.paused = paused
    }

    public var isAutomatic: Bool {
        intervalMinutes != nil || !dailyTimes.isEmpty || onVolumeConnect || onFileChange
    }

    public static let manualOnly = Triggers()
}

public struct ComparisonOptions: Codable, Sendable, Hashable {
    /// Read the copy back and compare checksums after copying.
    public var verifyAfterCopy: Bool
    /// Compare every pair of same-size files by checksum, not just by size and date.
    public var fullChecksum: Bool
    /// Modification dates closer than this count as equal (FAT and some shares round to 2 seconds).
    public var dateToleranceSeconds: Double

    public init(verifyAfterCopy: Bool = false, fullChecksum: Bool = false, dateToleranceSeconds: Double = 2) {
        self.verifyAfterCopy = verifyAfterCopy
        self.fullChecksum = fullChecksum
        self.dateToleranceSeconds = dateToleranceSeconds
    }
}

/// Where replaced and deleted files go.
public enum ArchiveDestination: String, Codable, Sendable, CaseIterable {
    /// A dated folder beside the destination folder.
    case archiveFolder
    case trash
}

public struct ArchiveOptions: Codable, Sendable, Hashable {
    public var destination: ArchiveDestination
    /// Archived runs older than this many days are removed (nil = keep forever).
    public var pruneAfterDays: Int?

    public init(destination: ArchiveDestination = .archiveFolder, pruneAfterDays: Int? = 30) {
        self.destination = destination
        self.pruneAfterDays = pruneAfterDays
    }
}

/// What a scheduled two-way run does with a file changed on both sides.
public enum ConflictPolicy: String, Codable, Sendable, CaseIterable {
    /// Keep both versions: the right one is renamed and both end up on both sides.
    case keepBoth
    /// The newer file wins; the older one goes to the archive.
    case newerWins
    /// Leave the file alone until the person decides in the preview.
    case leaveForReview

    public var title: String {
        switch self {
        case .keepBoth: "Keep both"
        case .newerWins: "Newer wins"
        case .leaveForReview: "Leave for me to decide"
        }
    }
}

public struct SafetyOptions: Codable, Sendable, Hashable {
    /// Stop and ask if a run would delete or replace more than this share of the files on a side.
    public var massChangeThreshold: Double
    /// The guard only counts when at least this many files would be deleted or replaced.
    public var massChangeMinimumCount: Int

    public init(massChangeThreshold: Double = 0.25, massChangeMinimumCount: Int = 5) {
        self.massChangeThreshold = massChangeThreshold
        self.massChangeMinimumCount = massChangeMinimumCount
    }
}

public struct NotifyOptions: Codable, Sendable, Hashable {
    public var onFailure: Bool
    public var onSuccess: Bool

    public init(onFailure: Bool = true, onSuccess: Bool = false) {
        self.onFailure = onFailure
        self.onSuccess = onSuccess
    }
}

/// A task: two folders, a mode, and the rules for keeping them in step.
public struct SyncTask: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var name: String
    public var left: FolderEndpoint
    public var right: FolderEndpoint
    public var mode: SyncMode
    public var filters: FilterRules
    public var triggers: Triggers
    public var comparison: ComparisonOptions
    public var archive: ArchiveOptions
    public var conflictPolicy: ConflictPolicy
    public var safety: SafetyOptions
    public var notify: NotifyOptions
    /// Download cloud placeholder files (iCloud Drive and other File Provider files not on this Mac) instead of skipping them.
    public var downloadPlaceholders: Bool
    public var createdAt: Date

    public init(id: UUID = UUID(), name: String, left: FolderEndpoint, right: FolderEndpoint, mode: SyncMode,
                filters: FilterRules = .standard, triggers: Triggers = .manualOnly,
                comparison: ComparisonOptions = ComparisonOptions(), archive: ArchiveOptions = ArchiveOptions(),
                conflictPolicy: ConflictPolicy = .keepBoth, safety: SafetyOptions = SafetyOptions(),
                notify: NotifyOptions = NotifyOptions(), downloadPlaceholders: Bool = false, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.left = left
        self.right = right
        self.mode = mode
        self.filters = filters
        self.triggers = triggers
        self.comparison = comparison
        self.archive = archive
        self.conflictPolicy = conflictPolicy
        self.safety = safety
        self.notify = notify
        self.downloadPlaceholders = downloadPlaceholders
        // Whole seconds, so the date survives the task file's ISO 8601 dates unchanged.
        self.createdAt = Date(timeIntervalSince1970: createdAt.timeIntervalSince1970.rounded(.down))
    }

    public func endpoint(_ side: Side) -> FolderEndpoint { side == .left ? left : right }

    /// The sides a run may write to.
    public var writableSides: [Side] { mode == .twoWay ? [.left, .right] : [.right] }
}
