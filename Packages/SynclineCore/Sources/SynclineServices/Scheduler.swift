import AppKit
import Foundation
import SynclineCore
import os

/// Names of the distributed notifications the app and the agent use to tell each other something changed.
/// They carry no paths or file names.
public enum SynclineSignals {
    /// The task list changed (posted by the app).
    public static let tasksChanged = Notification.Name("com.macloving.syncline.tasksChanged")
    /// A task's status or log changed (posted by whoever ran it). `object` is the task ID string.
    public static let statusChanged = Notification.Name("com.macloving.syncline.statusChanged")
    /// The notification inbox has something to deliver (posted by the agent).
    public static let deliverNotifications = Notification.Name("com.macloving.syncline.deliverNotifications")
    /// Ask the agent to run a task now, as if its schedule fired (Debug and testing). `object` is the task ID.
    public static let runNow = Notification.Name("com.macloving.syncline.runNow")

    public static func post(_ name: Notification.Name, object: String? = nil) {
        DistributedNotificationCenter.default().postNotificationName(name, object: object, userInfo: nil, deliverImmediately: true)
    }
}

/// The background agent's brain: keeps every task's timed, disk and file-change triggers, runs tasks
/// one at a time when they fire, and hands notifications to the app. Event-driven: one timer for the
/// next due task, FSEvents streams, and the workspace's mount notifications. No polling.
@MainActor
public final class Scheduler {
    public let paths: SynclinePaths
    private let engine: SyncEngine
    private let logger = Logger(subsystem: "com.macloving.syncline", category: "scheduler")
    private var tasks: [SyncTask] = []
    private var timer: Timer?
    private var watchers: [UUID: FolderWatcher] = [:]
    private var queue: [(UUID, RunTrigger)] = []
    private var running: UUID?
    private var observers: [NSObjectProtocol] = []
    private var tasksFileSource: DispatchSourceFileSystemObject?
    /// Called after every run with its record (the agent turns it into a notification for the app).
    public var onRunFinished: ((SyncTask, RunRecord) -> Void)?

    public init(paths: SynclinePaths) {
        self.paths = paths
        engine = SyncEngine(paths: paths)
    }

    public func start() {
        try? paths.prepare()
        reload()
        let distributed = DistributedNotificationCenter.default()
        observers.append(distributed.addObserver(forName: SynclineSignals.tasksChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        })
        observers.append(distributed.addObserver(forName: SynclineSignals.runNow, object: nil, queue: .main) { [weak self] note in
            let id = (note.object as? String).flatMap(UUID.init(uuidString:))
            MainActor.assumeIsolated { if let id { self?.enqueue(id, .interval) } }
        })
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] note in
            let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            MainActor.assumeIsolated { self?.volumeMounted(url) }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.armTimer() }
        })
        watchTasksFile()
    }

    public func reload() {
        do {
            tasks = try TaskStore(paths: paths).load()
        } catch {
            logger.error("Couldn't read the task list: \(String(describing: error), privacy: .public)")
            tasks = []
        }
        rebuildWatchers()
        armTimer()
    }

    public var automaticTaskCount: Int { tasks.filter { $0.triggers.isAutomatic && !$0.triggers.paused }.count }

    // MARK: Timers

    private func armTimer() {
        timer?.invalidate()
        let now = Date()
        let dues = tasks.compactMap { task -> (UUID, Schedule.Due)? in
            let last = StatusStore(paths: paths).load(task.id).lastRun
            return Schedule.next(for: task, lastRun: last, after: now).map { (task.id, $0) }
        }
        guard let soonest = dues.min(by: { $0.1.date < $1.1.date }) else { return }
        let delay = max(1, soonest.1.date.timeIntervalSince(now))
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.timerFired() }
        }
        // Let the system batch wake-ups: a minute late is fine for a sync.
        timer.tolerance = min(60, delay * 0.1)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func timerFired() {
        let now = Date().addingTimeInterval(1)
        for task in tasks {
            let last = StatusStore(paths: paths).load(task.id).lastRun
            if let due = Schedule.next(for: task, lastRun: last, after: now.addingTimeInterval(-61)), due.date <= now {
                enqueue(task.id, due.trigger)
            }
        }
        armTimer()
    }

    // MARK: Disks and file changes

    private func volumeMounted(_ url: URL?) {
        guard let url else { return }
        let uuid = try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        for task in tasks where task.triggers.onVolumeConnect && !task.triggers.paused {
            let matches = [task.left, task.right].contains { endpoint in
                (uuid != nil && endpoint.volumeUUID == uuid) || endpoint.volumePath == url.standardizedFileURL.path
            }
            if matches {
                // Give the disk a moment to settle (Spotlight, Finder) before reading it.
                let id = task.id
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                    MainActor.assumeIsolated { self?.enqueue(id, .volumeConnected) }
                }
            }
        }
    }

    private func rebuildWatchers() {
        let wanted = tasks.filter { $0.triggers.onFileChange && !$0.triggers.paused }
        let wantedIDs = Set(wanted.map(\.id))
        for (id, watcher) in watchers where !wantedIDs.contains(id) {
            watcher.stop()
            watchers[id] = nil
        }
        for task in wanted {
            let sides: [Side] = task.mode == .twoWay ? [.left, .right] : [.left]
            let paths = sides.map { task.endpoint($0).path }
            if let existing = watchers[task.id], existing.paths == paths { continue }
            watchers[task.id]?.stop()
            let id = task.id
            let watcher = FolderWatcher(paths: paths, settleSeconds: task.triggers.settleSeconds) { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.enqueue(id, .filesChanged) } }
            }
            watcher.start()
            watchers[task.id] = watcher
        }
    }

    private func watchTasksFile() {
        let fd = open(paths.root.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.reloadIfTasksChanged() } }
        source.setCancelHandler { close(fd) }
        source.resume()
        tasksFileSource = source
    }

    private var lastTasksModified: Date?

    private func reloadIfTasksChanged() {
        let modified = try? paths.tasksFile.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        guard modified != lastTasksModified else { return }
        lastTasksModified = modified
        reload()
    }

    // MARK: Running

    public func enqueue(_ id: UUID, _ trigger: RunTrigger) {
        guard running != id, !queue.contains(where: { $0.0 == id }) else { return }
        queue.append((id, trigger))
        runNext()
    }

    private func runNext() {
        guard running == nil, !queue.isEmpty else { return }
        let (id, trigger) = queue.removeFirst()
        guard let task = tasks.first(where: { $0.id == id }) else { return runNext() }
        running = id
        watchers[id]?.suppress(for: 3600)
        SynclineSignals.post(SynclineSignals.statusChanged, object: id.uuidString)
        let engine = engine
        Task { @MainActor in
            let record = await engine.runUnattended(task, trigger: trigger)
            self.running = nil
            self.watchers[id]?.suppress(for: 5)
            SynclineSignals.post(SynclineSignals.statusChanged, object: id.uuidString)
            if let record { self.onRunFinished?(task, record) }
            self.armTimer()
            self.runNext()
        }
    }
}
