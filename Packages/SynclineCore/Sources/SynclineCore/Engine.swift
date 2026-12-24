import Foundation

public enum EngineProgress: Sendable {
    case checking
    case scanning(left: Int, right: Int)
    case comparing
    case syncing(ExecutionProgress)
}

public enum SyncFailure: Error, Sendable, Equatable, CustomStringConvertible {
    case notAvailable([Side: Availability], message: String)
    case alreadyRunning
    case scanFailed(Side, String)
    case snapshotUnreadable(String)
    case overlappingFolders

    public var description: String {
        switch self {
        case let .notAvailable(_, message): message
        case .alreadyRunning: "This task is already running."
        case let .scanFailed(side, message): "Couldn't read the \(side.title.lowercased()) folder: \(message)"
        case let .snapshotUnreadable(message): message
        case .overlappingFolders: "The two folders are the same, or one is inside the other. Pick two separate folders. Nothing was changed."
        }
    }
}

/// A scanned and compared task, ready to show as a preview and to run.
public struct PreparedRun: Sendable {
    public var task: SyncTask
    public var planned: PlannedRun
    public var started: Date
    public var plan: SyncPlan {
        get { planned.plan }
        set { planned.plan = newValue }
    }
}

/// Puts the pieces together: checks the disks, scans both folders at once, compares, runs, and
/// records the new memory, the log and the status. Used by both the app and the background agent.
public struct SyncEngine: Sendable {
    public let paths: SynclinePaths

    public init(paths: SynclinePaths) { self.paths = paths }

    var snapshots: SnapshotStore { SnapshotStore(paths: paths) }
    var log: RunLog { RunLog(paths: paths) }
    var status: StatusStore { StatusStore(paths: paths) }

    public func availability(of task: SyncTask) -> [Side: Availability] {
        [.left: VolumeCheck.check(task.left), .right: VolumeCheck.check(task.right)]
    }

    public static func unavailableMessage(_ task: SyncTask, _ availability: [Side: Availability]) -> String? {
        let problems = Side.allCases.compactMap { side -> String? in
            guard let state = availability[side], !state.isAvailable else { return nil }
            return state.message(for: side, endpoint: task.endpoint(side))
        }
        return problems.isEmpty ? nil : problems.joined(separator: " ")
    }

    /// Checks both disks, scans both folders (at the same time, off the main actor) and compares them.
    public func prepare(_ task: SyncTask, progress: (@Sendable (EngineProgress) -> Void)? = nil) async throws -> PreparedRun {
        let started = Date()
        progress?(.checking)
        let availability = availability(of: task)
        if let message = Self.unavailableMessage(task, availability) {
            throw SyncFailure.notAvailable(availability, message: message)
        }
        if VolumeCheck.overlap(task.left, task.right) { throw SyncFailure.overlappingFolders }
        let base: Snapshot?
        do {
            base = try snapshots.load(task.id)
        } catch let error as StoreError {
            if case .newerFormat = error { throw SyncFailure.snapshotUnreadable(error.description) }
            // A damaged memory was set aside: compare as on a first run, which never deletes anything.
            base = nil
        }

        let counter = ScanCounter(progress: progress)
        let scanner = Scanner(filters: task.filters, includePlaceholders: task.downloadPlaceholders)
        let leftURL = task.left.url
        let rightURL = task.right.url
        async let leftScan = Self.scan(scanner, leftURL, side: .left) { counter.update(.left, $0) }
        async let rightScan = Self.scan(scanner, rightURL, side: .right) { counter.update(.right, $0) }
        let (left, right) = try await (leftScan, rightScan)

        // The disks were there a moment ago; make sure neither went away during the scan.
        let after = self.availability(of: task)
        if let message = Self.unavailableMessage(task, after) {
            throw SyncFailure.notAvailable(after, message: message)
        }

        progress?(.comparing)
        var planner = Planner(task: task)
        planner.caseInsensitiveSides = Set(Side.allCases.filter { VolumeCheck.ignoresCase(task.endpoint($0).url) })
        let planned = try planner.plan(taskID: task.id, left: left, right: right, base: base) { side, path in
            try FileOps.sha256(of: (side == .left ? leftURL : rightURL).appendingPathComponent(path))
        }
        return PreparedRun(task: task, planned: planned, started: started)
    }

    private static func scan(_ scanner: Scanner, _ url: URL, side: Side, progress: @escaping @Sendable (Int) -> Void) async throws -> ScanResult {
        try await Self.offMain {
            do {
                return try scanner.scan(root: url, progress: progress)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if case let ScanError.cannotOpen(reason) = error { throw SyncFailure.scanFailed(side, reason) }
                throw SyncFailure.scanFailed(side, "\(error)")
            }
        }
    }

    /// Runs work off the caller's actor and passes on a cancellation: a detached task doesn't hear of one by
    /// itself, so Stop used to do nothing until the run was over.
    private static func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        let task = Task.detached(priority: .userInitiated) { try work() }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// Runs a prepared plan (with the person's overrides), then saves the new memory and logs the run.
    public func execute(_ prepared: PreparedRun, trigger: RunTrigger,
                        progress: (@Sendable (EngineProgress) -> Void)? = nil) async -> RunRecord {
        let task = prepared.task
        let plan = prepared.plan
        // Check the disks again: a preview can sit on screen for a long time.
        let availability = availability(of: task)
        if let message = Self.unavailableMessage(task, availability) {
            return finish(task: task, record: RunRecord(taskID: task.id, started: prepared.started, trigger: trigger,
                                                        outcome: .notAvailable, summary: message + " Nothing was changed."))
        }
        status.update(task.id) { $0.phase = .syncing }

        let runDate = Date()
        let work = Task.detached(priority: .userInitiated) { () -> ExecutionResult in
            let executor = Executor(left: task.left.url, right: task.right.url, verify: task.comparison.verifyAfterCopy,
                                    archive: task.archive.destination, runDate: runDate) { progress?(.syncing($0)) }
            return executor.execute(plan, writableSides: Self.writableSides(plan))
        }
        var result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }

        let cancelled = Task.isCancelled
        // A disk that went away during the run leaves nothing to remember: every item on it looks deleted.
        if !result.stoppedEarly, let message = Self.unavailableMessage(task, self.availability(of: task)) {
            result.stoppedEarly = true
            result.notes.append(message)
        }
        if !result.stoppedEarly && !cancelled {
            saveMemory(prepared, result: result)
        }
        ArchiveBrowser.prune(task: task)

        let record = Self.record(task: task, plan: plan, result: result, started: prepared.started, trigger: trigger,
                                 cancelled: cancelled)
        return finish(task: task, record: record)
    }

    /// Sides a plan writes to (after overrides).
    static func writableSides(_ plan: SyncPlan) -> [Side] {
        var sides: Set<Side> = []
        for item in plan.items {
            for step in item.steps {
                switch step {
                case let .copy(from, _, _): sides.insert(from.other)
                case let .delete(on, _, _), let .move(on, _, _): sides.insert(on)
                case .keepBoth: sides.formUnion([.left, .right])
                }
            }
        }
        if plan.mode == .twoWay { sides.formUnion([.left, .right]) } else { sides.insert(.right) }
        return Side.allCases.filter { sides.contains($0) }
    }

    /// Writes the memory of what both sides look like now. Items that failed or were skipped keep their
    /// old memory, so the next run sees them again.
    func saveMemory(_ prepared: PreparedRun, result: ExecutionResult) {
        let planned = prepared.planned
        var finalState: [Side: [String: FileEntry]] = [.left: planned.left, .right: planned.right]
        for side in Side.allCases {
            var goneFolders = PathSet()
            for (path, entry) in result.touched[side] ?? [:] {
                if finalState[side]![path]?.kind == .folder && entry?.kind != .folder { goneFolders.insert(path) }
                if let entry { finalState[side]![path] = entry } else { finalState[side]!.removeValue(forKey: path) }
            }
            if !goneFolders.isEmpty {
                for key in Array(finalState[side]!.keys) where !goneFolders.paths.contains(key) && goneFolders.covers(key) {
                    finalState[side]!.removeValue(forKey: key)
                }
            }
        }
        var unresolved: Set<String> = []
        for item in planned.plan.items where result.outcomes[item.id] != .done {
            unresolved.insert(item.path)
            if let from = item.fromPath { unresolved.insert(from) }
        }
        var records: [String: BaseRecord] = [:]
        records.reserveCapacity(max(finalState[.left]!.count, finalState[.right]!.count))
        let left = finalState[.left]!, right = finalState[.right]!
        func add(_ path: String) {
            if unresolved.contains(path) || planned.waiting.contains(path) || planned.held.covers(path) {
                if let old = planned.base[path] { records[path] = old }
                return
            }
            records[path] = BaseRecord(left: left[path], right: right[path], hash: result.hashes[path] ?? planned.base[path]?.hash)
        }
        for path in left.keys { add(path) }
        for path in right.keys where left[path] == nil { add(path) }
        for path in unresolved where left[path] == nil && right[path] == nil { add(path) }
        // What a scan couldn't list keeps its memory, so it isn't taken for new when it can be read again.
        if !planned.held.isEmpty {
            for path in planned.base.keys where records[path] == nil && planned.held.covers(path) { add(path) }
        }
        try? snapshots.save(Snapshot(taskID: prepared.task.id, records: records))
    }

    static func record(task: SyncTask, plan: SyncPlan, result: ExecutionResult, started: Date, trigger: RunTrigger,
                       cancelled: Bool) -> RunRecord {
        var copied = 0, replaced = 0, deleted = 0, moved = 0, conflicts = 0, failed = 0, skipped = 0
        var problems: [String] = []
        for item in plan.items {
            switch result.outcomes[item.id] {
            case .done?:
                // Folders count only when they move (creating or removing a folder isn't a file change).
                if item.kind == .folder && item.effectiveOperation != .move { continue }
                switch item.effectiveOperation {
                case .copy: copied += 1
                case .replace: replaced += 1
                case .delete: deleted += 1
                case .move: moved += 1
                case .conflict: conflicts += 1
                }
            case let .failed(message)?:
                failed += 1
                problems.append("\(item.path): \(message)")
            case .skipped?:
                skipped += 1
                if item.operation == .conflict { problems.append("\(item.path): conflict left for you to decide") }
            case nil:
                skipped += 1
            }
        }
        for (side, notes) in plan.notes {
            for note in notes { problems.append("\(side.title): \(note.path): \(note.message)") }
        }
        problems.append(contentsOf: result.notes)

        let outcome: RunOutcome
        if cancelled { outcome = .cancelled }
        else if result.stoppedEarly { outcome = .failed }
        else if failed > 0 { outcome = copied + replaced + deleted + moved + conflicts > 0 ? .partial : .failed }
        else if plan.items.isEmpty { outcome = .upToDate }
        else { outcome = .success }

        var summary = summarize(copied: copied, replaced: replaced, deleted: deleted, moved: moved, conflicts: conflicts,
                                mode: task.mode, archive: task.archive.destination)
        if failed > 0 { summary += " \(failed) \(failed == 1 ? "item" : "items") failed." }
        if skipped > 0 { summary += " \(skipped) skipped." }
        if cancelled { summary = "Stopped before it finished. " + summary }
        if result.stoppedEarly && !cancelled { summary = "Stopped early. " + summary }

        return RunRecord(taskID: task.id, started: started, trigger: trigger, outcome: outcome, summary: summary,
                         copied: copied, replaced: replaced, deleted: deleted, moved: moved, conflicts: conflicts,
                         failed: failed, bytesCopied: result.bytesCopied, problems: problems,
                         archiveFolders: result.archiveFolders.values.map(\.path).sorted())
    }

    static func summarize(copied: Int, replaced: Int, deleted: Int, moved: Int, conflicts: Int, mode: SyncMode,
                          archive: ArchiveDestination) -> String {
        func files(_ n: Int) -> String { n == 1 ? "1 file" : "\(n) files" }
        var parts: [String] = []
        if copied > 0 { parts.append("copied \(files(copied))") }
        if replaced > 0 { parts.append("replaced \(files(replaced))") }
        if moved > 0 { parts.append("moved \(files(moved))") }
        if deleted > 0 { parts.append("removed \(files(deleted))") }
        if conflicts > 0 { parts.append("settled \(conflicts == 1 ? "1 conflict" : "\(conflicts) conflicts")") }
        guard !parts.isEmpty else { return "Already in step. Nothing to change." }
        var sentence = parts.count == 1 ? parts[0] : parts.dropLast().joined(separator: ", ") + " and " + parts.last!
        sentence = sentence.prefix(1).uppercased() + sentence.dropFirst() + "."
        if replaced + deleted > 0 {
            sentence += archive == .trash ? " Old versions are in the Trash." : " Old versions are in the archive."
        }
        return sentence
    }

    @discardableResult
    func finish(task: SyncTask, record: RunRecord) -> RunRecord {
        let quietScheduled = record.trigger.isScheduled && record.outcome == .upToDate
        if !quietScheduled { try? log.append(record) }
        status.update(task.id) { status in
            status.phase = .idle
            status.lastRun = record.finished
            status.lastOutcome = record.outcome
            if [.success, .upToDate, .partial].contains(record.outcome) {
                status.lastSuccess = record.finished
                status.waitingForReview = false
            }
            if [.needsConfirmation, .waitingForReview].contains(record.outcome) { status.waitingForReview = true }
            status.message = record.outcome.isProblem ? record.summary : nil
        }
        return record
    }

    /// Records a run that never started (not available, guard tripped, waiting for review).
    @discardableResult
    public func recordWithoutRunning(_ task: SyncTask, started: Date, trigger: RunTrigger, outcome: RunOutcome, summary: String) -> RunRecord {
        finish(task: task, record: RunRecord(taskID: task.id, started: started, trigger: trigger, outcome: outcome, summary: summary))
    }

    /// A scheduled run with nobody watching: the agent's path. Honours "ask before scheduled runs" and the
    /// mass-change guard, settles conflicts by the task's policy, and logs everything.
    public func runUnattended(_ task: SyncTask, trigger: RunTrigger) async -> RunRecord? {
        guard let lock = TaskLock.acquire(task.id, paths: paths) else { return nil }
        defer { lock.release() }
        let started = Date()
        status.update(task.id) { $0.phase = .scanning }
        let prepared: PreparedRun
        do {
            prepared = try await prepare(task)
        } catch let failure as SyncFailure {
            if case let .notAvailable(_, message) = failure {
                return recordWithoutRunning(task, started: started, trigger: trigger, outcome: .notAvailable,
                                            summary: message + " Nothing was changed.")
            }
            return recordWithoutRunning(task, started: started, trigger: trigger, outcome: .failed, summary: failure.description)
        } catch is CancellationError {
            return recordWithoutRunning(task, started: started, trigger: trigger, outcome: .cancelled, summary: "Stopped before it finished.")
        } catch {
            return recordWithoutRunning(task, started: started, trigger: trigger, outcome: .failed, summary: "\(error)")
        }

        if prepared.plan.items.isEmpty {
            saveMemory(prepared, result: ExecutionResult(outcomes: [:], touched: [:], bytesCopied: 0, archiveFolders: [:],
                                                         stoppedEarly: false, notes: [], hashes: [:]))
            return finish(task: task, record: RunRecord(taskID: task.id, started: started, trigger: trigger, outcome: .upToDate,
                                                        summary: "Already in step. Nothing to change."))
        }
        let counts = prepared.plan.counts
        if task.triggers.askBeforeScheduledRuns {
            return recordWithoutRunning(task, started: started, trigger: trigger, outcome: .waitingForReview,
                                        summary: "\(counts.total) \(counts.total == 1 ? "change is" : "changes are") ready. Open Syncline to review and run them.")
        }
        if let guardReport = prepared.plan.massChange(task.safety) {
            return recordWithoutRunning(task, started: started, trigger: trigger, outcome: .needsConfirmation,
                                        summary: guardReport.message + " Nothing was changed. Open Syncline to review it.")
        }
        return await execute(prepared, trigger: trigger)
    }

    /// Forgets a task's memory, log and status (when the task is deleted).
    public func forget(_ taskID: UUID) {
        snapshots.delete(taskID)
        log.delete(taskID)
        status.delete(taskID)
        try? FileManager.default.removeItem(at: paths.lock(taskID))
    }
}

/// Collects scan counts from both sides and reports them together, at most ten times a second.
final class ScanCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [Side: Int] = [.left: 0, .right: 0]
    private var last = Date.distantPast
    private let progress: (@Sendable (EngineProgress) -> Void)?

    init(progress: (@Sendable (EngineProgress) -> Void)?) { self.progress = progress }

    func update(_ side: Side, _ count: Int) {
        guard let progress else { return }
        let snapshot: (Int, Int)? = lock.withLock {
            counts[side] = count
            let now = Date()
            guard now.timeIntervalSince(last) > 0.1 else { return nil }
            last = now
            return (counts[.left]!, counts[.right]!)
        }
        if let snapshot { progress(.scanning(left: snapshot.0, right: snapshot.1)) }
    }
}
