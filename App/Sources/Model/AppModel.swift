import AppKit
import Foundation
import Observation
import ServiceManagement
import SynclineCore
import SynclineServices
import UserNotifications
import os

let appLog = Logger(subsystem: "com.macloving.syncline", category: "app")

/// The app's state: the task list, each task's session, statuses, and the background agent.
@MainActor
@Observable
final class AppModel {
    let paths: SynclinePaths
    let engine: SyncEngine
    let isSampleMode: Bool
    var tasks: [SyncTask] = []
    var selection: UUID? {
        didSet { UserDefaults.standard.set(selection?.uuidString, forKey: "selectedTask") }
    }
    var statuses: [UUID: TaskStatus] = [:]
    var histories: [UUID: [RunRecord]] = [:]
    var availability: [UUID: [Side: Availability]] = [:]
    var storeProblem: String?
    var editor: EditorRequest?
    var confirmDelete: SyncTask?
    let agent = AgentController()
    let notifier = Notifier()
    @ObservationIgnored private var sessions: [UUID: TaskSession] = [:]
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    struct EditorRequest: Identifiable {
        let id = UUID()
        var task: SyncTask
        var isNew: Bool
    }

    init(paths: SynclinePaths, isSampleMode: Bool) {
        self.paths = paths
        self.isSampleMode = isSampleMode
        engine = SyncEngine(paths: paths)
        try? paths.prepare()
        load()
        selection = UserDefaults.standard.string(forKey: "selectedTask").flatMap(UUID.init(uuidString:))
        if selection == nil || !tasks.contains(where: { $0.id == selection }) { selection = tasks.first?.id }
        observe()
        agent.refresh()
        if !isSampleMode { updateAgent() }
        notifier.deliverWaiting(paths: paths)
    }

    // MARK: Tasks

    func load() {
        do {
            tasks = try TaskStore(paths: paths).load()
            storeProblem = nil
        } catch let error as StoreError {
            storeProblem = error.description
            if case .newerFormat = error { tasks = [] }
        } catch {
            storeProblem = "\(error)"
        }
        refreshAll()
    }

    private func save() {
        do {
            try TaskStore(paths: paths).save(tasks)
            SynclineSignals.post(SynclineSignals.tasksChanged)
        } catch {
            storeProblem = "\(error)"
        }
        if !isSampleMode { updateAgent() }
    }

    func task(_ id: UUID?) -> SyncTask? { tasks.first { $0.id == id } }

    var selectedTask: SyncTask? { task(selection) }

    func session(_ id: UUID) -> TaskSession {
        if let session = sessions[id] { return session }
        let session = TaskSession(taskID: id)
        sessions[id] = session
        loadStrataFromMemory(id)
        return session
    }

    func newTask() {
        editor = EditorRequest(task: SyncTask(name: "", left: FolderEndpoint(path: ""), right: FolderEndpoint(path: ""), mode: .mirror),
                               isNew: true)
    }

    func edit(_ id: UUID?) {
        guard let task = task(id) else { return }
        editor = EditorRequest(task: task, isNew: false)
    }

    func commit(_ task: SyncTask, isNew: Bool) {
        if let index = tasks.firstIndex(where: { $0.id == task.id }) {
            let old = tasks[index]
            tasks[index] = task
            // A different folder or mode makes the old preview (and, for folders, the memory) meaningless.
            if old.left.path != task.left.path || old.right.path != task.right.path || old.mode != task.mode || old.filters != task.filters {
                session(task.id).reset()
            }
            // The same path on another disk is another folder: with the old memory, everything would look deleted.
            if !old.left.isSameFolder(as: task.left) || !old.right.isSameFolder(as: task.right) {
                SnapshotStore(paths: paths).delete(task.id)
                session(task.id).strata = nil
            }
        } else {
            tasks.append(task)
        }
        selection = task.id
        save()
        refresh(task.id)
        if task.notify.onFailure || task.notify.onSuccess { notifier.requestIfNeeded() }
    }

    func delete(_ id: UUID) {
        session(id).reset()
        sessions[id] = nil
        tasks.removeAll { $0.id == id }
        engine.forget(id)
        if selection == id { selection = tasks.first?.id }
        save()
    }

    func duplicate(_ id: UUID) {
        guard var copy = task(id) else { return }
        copy.id = UUID()
        copy.name += " copy"
        copy.createdAt = Date()
        editor = EditorRequest(task: copy, isNew: true)
    }

    func togglePause(_ id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[index].triggers.paused.toggle()
        save()
    }

    func move(from source: IndexSet, to destination: Int) {
        tasks.move(fromOffsets: source, toOffset: destination)
        save()
    }

    // MARK: Status

    func refreshAll() {
        for task in tasks { refresh(task.id) }
    }

    func refresh(_ id: UUID) {
        guard let task = task(id) else { return }
        statuses[id] = StatusStore(paths: paths).load(id)
        histories[id] = RunLog(paths: paths).load(id).reversed()
        availability[id] = engine.availability(of: task)
    }

    private func loadStrataFromMemory(_ id: UUID) {
        let paths = paths
        Task {
            let model = await Task.detached(priority: .utility) { () -> StrataModel? in
                guard let snapshot = try? SnapshotStore(paths: paths).load(id) else { return nil }
                return StrataModel.build(from: snapshot)
            }.value
            if let model, self.sessions[id]?.prepared == nil { self.sessions[id]?.strata = model }
        }
    }

    private func observe() {
        let distributed = DistributedNotificationCenter.default()
        observers.append(distributed.addObserver(forName: SynclineSignals.statusChanged, object: nil, queue: .main) { [weak self] note in
            let id = (note.object as? String).flatMap(UUID.init(uuidString:))
            MainActor.assumeIsolated {
                guard let self else { return }
                if let id { self.refresh(id) } else { self.refreshAll() }
                if let id, self.sessions[id]?.prepared == nil, self.sessions[id]?.phase.isBusy == false { self.loadStrataFromMemory(id) }
            }
        })
        observers.append(distributed.addObserver(forName: SynclineSignals.deliverNotifications, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { guard let self else { return }; self.notifier.deliverWaiting(paths: self.paths) }
        })
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshAll() }
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshAll()
                self?.agent.refresh()
            }
        })
    }

    // MARK: Preview and run

    /// Scans both folders and builds the preview. Every manual run starts here.
    func preview(_ id: UUID) {
        guard let task = task(id) else { return }
        let session = session(id)
        guard !session.phase.isBusy else { return }
        session.reset()
        guard let lock = TaskLock.acquire(id, paths: paths) else {
            session.phase = .failed("This task is running in the background right now. Try again when it's finished.")
            return
        }
        session.lock = lock
        session.phase = .checking
        session.tab = .changes
        let engine = engine
        let run = UUID()
        session.currentRun = run
        session.work = Task {
            do {
                let prepared = try await engine.prepare(task) { progress in
                    Task { @MainActor in
                        guard session.currentRun == run, session.phase.isBusy else { return }
                        switch progress {
                        case .checking: session.phase = .checking
                        case let .scanning(left, right): session.phase = .scanning(left: left, right: right)
                        case .comparing: session.phase = .comparing
                        case .syncing: break
                        }
                    }
                }
                let strata = await Task.detached(priority: .userInitiated) { StrataModel.build(from: prepared) }.value
                // Stopped meanwhile, perhaps with a new preview under way: that one owns the session and its lock now.
                guard session.currentRun == run else { return }
                session.prepared = prepared
                session.strata = strata
                session.phase = .preview
            } catch is CancellationError {
                guard session.currentRun == run else { return }
                session.phase = .idle
            } catch let failure as SyncFailure {
                guard session.currentRun == run else { return }
                if case let .notAvailable(_, message) = failure {
                    session.phase = .unavailable(message)
                } else {
                    session.phase = .failed(failure.description)
                }
            } catch {
                guard session.currentRun == run else { return }
                session.phase = .failed("\(error)")
            }
            if session.phase != .preview {
                session.lock?.release()
                session.lock = nil
            }
            self.refresh(id)
        }
    }

    /// Runs the preview on screen. Stops for the mass-change guard unless `confirmed`.
    func run(_ id: UUID, confirmed: Bool = false) {
        guard let task = task(id) else { return }
        let session = session(id)
        guard session.phase == .preview, let prepared = session.prepared else {
            preview(id)
            return
        }
        if !confirmed, let report = prepared.plan.massChange(task.safety) {
            session.guardReport = report
            return
        }
        session.guardReport = nil
        session.phase = .syncing(ExecutionProgress(completedItems: 0, totalItems: prepared.plan.items.count, bytesCopied: 0,
                                                   totalBytes: prepared.plan.counts.bytesToCopy, currentPath: nil))
        let engine = engine
        SynclineSignals.post(SynclineSignals.statusChanged, object: id.uuidString)
        session.work = Task {
            let record = await engine.execute(prepared, trigger: .manual) { progress in
                if case let .syncing(execution) = progress {
                    Task { @MainActor in if case .syncing = session.phase { session.phase = .syncing(execution) } }
                }
            }
            session.lock?.release()
            session.lock = nil
            session.prepared = nil
            session.phase = .finished(record)
            self.refresh(id)
            self.loadStrataFromMemory(id)
            SynclineSignals.post(SynclineSignals.statusChanged, object: id.uuidString)
            if !NSApp.isActive {
                let failed = record.outcome == .failed || record.outcome == .partial || record.outcome == .notAvailable
                if (failed && task.notify.onFailure) || (record.outcome == .success && task.notify.onSuccess) {
                    self.notifier.post(title: failed ? "\(task.name) didn't fully sync" : "\(task.name) synced", body: record.summary)
                }
            }
        }
    }

    func cancel(_ id: UUID) {
        let session = session(id)
        if case .syncing = session.phase {
            session.work?.cancel()
        } else {
            session.reset()
            refresh(id)
        }
    }

    func dismissResult(_ id: UUID) {
        let session = session(id)
        if !session.phase.isBusy { session.reset() }
        loadStrataFromMemory(id)
    }

    // MARK: Agent

    /// The agent is installed while any task runs on its own, and removed when none does.
    func updateAgent() {
        let needed = tasks.contains { $0.triggers.isAutomatic && !$0.triggers.paused }
        agent.setEnabled(needed)
    }
}

/// Installs and removes the background agent (SMAppService).
@MainActor
@Observable
final class AgentController {
    private let service = SMAppService.agent(plistName: "com.macloving.syncline.agent.plist")
    var status: SMAppService.Status = .notRegistered
    var lastError: String?

    func refresh() { status = service.status }

    func setEnabled(_ enabled: Bool) {
        refresh()
        do {
            if enabled, status != .enabled, status != .requiresApproval {
                try service.register()
            } else if !enabled, status == .enabled || status == .requiresApproval {
                try service.unregister()
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
            appLog.error("Agent registration failed: \(error.localizedDescription, privacy: .public)")
        }
        refresh()
    }

    var summary: String {
        switch status {
        case .enabled: "Schedules run in the background"
        case .requiresApproval: "Background runs need your OK in System Settings"
        case .notRegistered: "No schedules"
        case .notFound: "Background agent missing"
        @unknown default: "Unknown"
        }
    }

    func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }
}

/// Delivers Syncline's notifications. Permission is asked for only when a task that notifies is saved.
@MainActor
@Observable
final class Notifier {
    var authorization: UNAuthorizationStatus = .notDetermined

    init() { refresh() }

    func refresh() {
        Task {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            authorization = settings.authorizationStatus
        }
    }

    func requestIfNeeded() {
        Task {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            }
            refresh()
        }
    }

    func post(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// Delivers what the agent left in the inbox.
    func deliverWaiting(paths: SynclinePaths) {
        for note in NotificationInbox(paths: paths).drain() { post(title: note.title, body: note.body) }
    }
}
