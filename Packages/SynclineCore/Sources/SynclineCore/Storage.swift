import Darwin
import Foundation

public enum StoreError: Error, Sendable, Equatable, CustomStringConvertible {
    /// The file was written by a newer Syncline. It's left untouched.
    case newerFormat(file: String, format: Int)
    /// The file couldn't be read; it was set aside under a new name.
    case damaged(file: String, movedTo: String)

    public var description: String {
        switch self {
        case let .newerFormat(file, _): "\(file) was saved by a newer version of Syncline. Update Syncline to open it; it hasn't been changed."
        case let .damaged(file, movedTo): "\(file) was damaged and has been set aside as \(movedTo)."
        }
    }
}

/// Where Syncline keeps its own data: `~/Library/Application Support/Syncline/`.
/// The app and the background agent share it.
public struct SynclinePaths: Sendable, Hashable {
    public let root: URL

    public init(root: URL) { self.root = root }

    public static var standard: SynclinePaths {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return SynclinePaths(root: support.appendingPathComponent("Syncline", isDirectory: true))
    }

    public var tasksFile: URL { root.appendingPathComponent("tasks.json") }
    public var snapshots: URL { root.appendingPathComponent("Snapshots", isDirectory: true) }
    public var logs: URL { root.appendingPathComponent("Logs", isDirectory: true) }
    public var status: URL { root.appendingPathComponent("Status", isDirectory: true) }
    public var locks: URL { root.appendingPathComponent("Locks", isDirectory: true) }
    public var inbox: URL { root.appendingPathComponent("Notifications", isDirectory: true) }

    public func snapshot(_ id: UUID) -> URL { snapshots.appendingPathComponent("\(id.uuidString).memory") }
    public func log(_ id: UUID) -> URL { logs.appendingPathComponent("\(id.uuidString).jsonl") }
    public func status(_ id: UUID) -> URL { status.appendingPathComponent("\(id.uuidString).json") }
    public func lock(_ id: UUID) -> URL { locks.appendingPathComponent("\(id.uuidString).lock") }

    public func prepare() throws {
        for folder in [root, snapshots, logs, status, locks, inbox] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }
}

enum AtomicFile {
    static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// Moves a damaged file aside and returns its new name.
    static func setAside(_ url: URL) -> String {
        let stamp = ArchiveLocation.stamp(for: Date())
        let aside = url.deletingPathExtension().appendingPathExtension("damaged \(stamp).\(url.pathExtension)")
        try? FileManager.default.moveItem(at: url, to: aside)
        return aside.lastPathComponent
    }
}

/// The list of tasks, in one versioned JSON file written atomically.
public struct TaskStore: Sendable {
    public static let currentFormat = 1
    public let paths: SynclinePaths

    public init(paths: SynclinePaths) { self.paths = paths }

    struct File: Codable {
        var format: Int
        var tasks: [SyncTask]
    }

    struct FormatProbe: Decodable { var format: Int }

    public func load() throws -> [SyncTask] {
        let url = paths.tasksFile
        // No file means no tasks yet. A file that can't be read is an error, or the next save would replace it.
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let probe = try? decoder.decode(FormatProbe.self, from: data), probe.format > Self.currentFormat {
            throw StoreError.newerFormat(file: url.lastPathComponent, format: probe.format)
        }
        do {
            return try decoder.decode(File.self, from: data).tasks
        } catch {
            throw StoreError.damaged(file: url.lastPathComponent, movedTo: AtomicFile.setAside(url))
        }
    }

    public func save(_ tasks: [SyncTask]) throws {
        // Never overwrite a file from a newer version.
        if FileManager.default.fileExists(atPath: paths.tasksFile.path) {
            let data = try Data(contentsOf: paths.tasksFile)
            if let probe = try? JSONDecoder().decode(FormatProbe.self, from: data), probe.format > Self.currentFormat {
                throw StoreError.newerFormat(file: paths.tasksFile.lastPathComponent, format: probe.format)
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try AtomicFile.write(try encoder.encode(File(format: Self.currentFormat, tasks: tasks)), to: paths.tasksFile)
    }
}

/// The memory of each task's last successful run (`SnapshotCodec`, one file per task).
public struct SnapshotStore: Sendable {
    public let paths: SynclinePaths

    public init(paths: SynclinePaths) { self.paths = paths }

    public func load(_ taskID: UUID) throws -> Snapshot? {
        let url = paths.snapshot(taskID)
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        do {
            return try SnapshotCodec.decode(data)
        } catch SnapshotCodec.DecodeError.newerFormat(let format) {
            throw StoreError.newerFormat(file: url.lastPathComponent, format: format)
        } catch {
            throw StoreError.damaged(file: url.lastPathComponent, movedTo: AtomicFile.setAside(url))
        }
    }

    public func save(_ snapshot: Snapshot) throws {
        try AtomicFile.write(SnapshotCodec.encode(snapshot), to: paths.snapshot(snapshot.taskID))
    }

    public func delete(_ taskID: UUID) {
        try? FileManager.default.removeItem(at: paths.snapshot(taskID))
    }
}

/// What started a run.
public enum RunTrigger: String, Codable, Sendable {
    case manual, interval, timeOfDay, volumeConnected, filesChanged

    public var title: String {
        switch self {
        case .manual: "Run by you"
        case .interval: "On schedule"
        case .timeOfDay: "At the set time"
        case .volumeConnected: "Disk connected"
        case .filesChanged: "Files changed"
        }
    }

    public var isScheduled: Bool { self != .manual }
}

public enum RunOutcome: String, Codable, Sendable {
    case success
    /// Finished, but some items failed.
    case partial
    case failed
    case notAvailable
    /// The mass-change guard stopped the run.
    case needsConfirmation
    /// A scheduled run prepared a preview and waits for the person's OK.
    case waitingForReview
    case cancelled
    /// Nothing to do.
    case upToDate

    public var title: String {
        switch self {
        case .success: "Synced"
        case .partial: "Synced with problems"
        case .failed: "Failed"
        case .notAvailable: "Not available"
        case .needsConfirmation: "Stopped for your OK"
        case .waitingForReview: "Waiting for your review"
        case .cancelled: "Stopped"
        case .upToDate: "Already in step"
        }
    }

    public var isProblem: Bool { [.partial, .failed, .notAvailable, .needsConfirmation, .waitingForReview].contains(self) }
}

/// One line in a task's run log, in plain language.
public struct RunRecord: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var taskID: UUID
    public var started: Date
    public var finished: Date
    public var trigger: RunTrigger
    public var outcome: RunOutcome
    public var summary: String
    public var copied: Int
    public var replaced: Int
    public var deleted: Int
    public var moved: Int
    public var conflicts: Int
    public var failed: Int
    public var bytesCopied: Int64
    /// Problems, each "path inside the task: what went wrong". Capped at 200.
    public var problems: [String]
    public var archiveFolders: [String]

    public init(id: UUID = UUID(), taskID: UUID, started: Date, finished: Date = Date(), trigger: RunTrigger, outcome: RunOutcome,
                summary: String, copied: Int = 0, replaced: Int = 0, deleted: Int = 0, moved: Int = 0, conflicts: Int = 0,
                failed: Int = 0, bytesCopied: Int64 = 0, problems: [String] = [], archiveFolders: [String] = []) {
        self.id = id
        self.taskID = taskID
        self.started = started
        self.finished = finished
        self.trigger = trigger
        self.outcome = outcome
        self.summary = summary
        self.copied = copied
        self.replaced = replaced
        self.deleted = deleted
        self.moved = moved
        self.conflicts = conflicts
        self.failed = failed
        self.bytesCopied = bytesCopied
        self.problems = Array(problems.prefix(200))
        self.archiveFolders = archiveFolders
    }
}

/// A task's run log: one JSON object per line, newest last. Keeps the last 500 runs.
public struct RunLog: Sendable {
    public let paths: SynclinePaths
    public static let limit = 500

    public init(paths: SynclinePaths) { self.paths = paths }

    public func append(_ record: RunRecord) throws {
        let url = paths.log(record.taskID)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var line = try encoder.encode(record)
        line.append(0x0A)
        if !FileManager.default.fileExists(atPath: url.path) {
            try line.write(to: url, options: .atomic)
        } else {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        }
        // Trim now and then.
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 400_000 {
            let kept = load(record.taskID).suffix(Self.limit)
            let lines = try kept.map { try encoder.encode($0) + Data([0x0A]) }.reduce(Data(), +)
            try lines.write(to: url, options: .atomic)
        }
    }

    /// Oldest first. Lines that can't be read (a newer format, damage) are skipped.
    public func load(_ taskID: UUID) -> [RunRecord] {
        guard let data = try? Data(contentsOf: paths.log(taskID)) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(RunRecord.self, from: Data($0)) }
    }

    public func delete(_ taskID: UUID) {
        try? FileManager.default.removeItem(at: paths.log(taskID))
    }
}

/// A task's current state, shared between the app and the agent.
public struct TaskStatus: Codable, Sendable, Hashable {
    public enum Phase: String, Codable, Sendable {
        case idle, scanning, syncing
    }

    public var phase: Phase
    public var lastRun: Date?
    public var lastOutcome: RunOutcome?
    public var lastSuccess: Date?
    /// A scheduled run is waiting for the person (mass-change guard or "ask before scheduled runs").
    public var waitingForReview: Bool
    public var message: String?

    public init(phase: Phase = .idle, lastRun: Date? = nil, lastOutcome: RunOutcome? = nil, lastSuccess: Date? = nil,
                waitingForReview: Bool = false, message: String? = nil) {
        self.phase = phase
        self.lastRun = lastRun
        self.lastOutcome = lastOutcome
        self.lastSuccess = lastSuccess
        self.waitingForReview = waitingForReview
        self.message = message
    }
}

public struct StatusStore: Sendable {
    public let paths: SynclinePaths

    public init(paths: SynclinePaths) { self.paths = paths }

    public func load(_ taskID: UUID) -> TaskStatus {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: paths.status(taskID)),
              let status = try? decoder.decode(TaskStatus.self, from: data) else { return TaskStatus() }
        return status
    }

    public func save(_ status: TaskStatus, for taskID: UUID) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(status) { try? AtomicFile.write(data, to: paths.status(taskID)) }
    }

    public func update(_ taskID: UUID, _ change: (inout TaskStatus) -> Void) {
        var status = load(taskID)
        change(&status)
        save(status, for: taskID)
    }

    public func delete(_ taskID: UUID) {
        try? FileManager.default.removeItem(at: paths.status(taskID))
    }
}

/// One run at a time per task, across the app and the agent (an advisory `flock`).
public final class TaskLock: @unchecked Sendable {
    private let descriptor: Int32

    private init(descriptor: Int32) { self.descriptor = descriptor }

    /// Returns nil when another process or run already holds the task.
    public static func acquire(_ taskID: UUID, paths: SynclinePaths) -> TaskLock? {
        try? FileManager.default.createDirectory(at: paths.locks, withIntermediateDirectories: true)
        let fd = open(paths.lock(taskID).path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return nil
        }
        return TaskLock(descriptor: fd)
    }

    public static func isHeld(_ taskID: UUID, paths: SynclinePaths) -> Bool {
        guard let lock = acquire(taskID, paths: paths) else { return true }
        lock.release()
        return false
    }

    public func release() {
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }

    deinit {
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }
}

/// A notification the agent leaves for the app to deliver (so all of Syncline's notifications come from the app).
public struct PendingNotification: Codable, Sendable, Identifiable {
    public var id: UUID
    public var taskID: UUID
    public var title: String
    public var body: String
    public var date: Date

    public init(id: UUID = UUID(), taskID: UUID, title: String, body: String, date: Date = Date()) {
        self.id = id
        self.taskID = taskID
        self.title = title
        self.body = body
        self.date = date
    }
}

public struct NotificationInbox: Sendable {
    public let paths: SynclinePaths

    public init(paths: SynclinePaths) { self.paths = paths }

    public func post(_ note: PendingNotification) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(note) {
            try? AtomicFile.write(data, to: paths.inbox.appendingPathComponent("\(note.id.uuidString).json"))
        }
    }

    /// Takes every waiting notification out of the inbox, oldest first.
    public func drain() -> [PendingNotification] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: paths.inbox.path) else { return [] }
        var notes: [PendingNotification] = []
        for name in names where name.hasSuffix(".json") {
            let url = paths.inbox.appendingPathComponent(name)
            if let data = try? Data(contentsOf: url), let note = try? decoder.decode(PendingNotification.self, from: data) {
                notes.append(note)
            }
            try? FileManager.default.removeItem(at: url)
        }
        return notes.sorted { $0.date < $1.date }
    }
}
