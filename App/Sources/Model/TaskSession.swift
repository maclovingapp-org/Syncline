import Foundation
import Observation
import SynclineCore

enum DetailTab: String, CaseIterable, Identifiable {
    case changes, history, archive
    var id: String { rawValue }
    var title: String {
        switch self {
        case .changes: "Changes"
        case .history: "History"
        case .archive: "Archive"
        }
    }
}

/// What one task is doing in the window: checking, scanning, showing a preview, syncing, or done.
@MainActor
@Observable
final class TaskSession {
    enum Phase: Equatable {
        case idle
        case checking
        case scanning(left: Int, right: Int)
        case comparing
        case preview
        case syncing(ExecutionProgress)
        case finished(RunRecord)
        case failed(String)
        case unavailable(String)

        static func == (a: Phase, b: Phase) -> Bool {
            switch (a, b) {
            case (.idle, .idle), (.checking, .checking), (.comparing, .comparing), (.preview, .preview): true
            case let (.scanning(l1, r1), .scanning(l2, r2)): l1 == l2 && r1 == r2
            case let (.syncing(p1), .syncing(p2)): p1.completedItems == p2.completedItems && p1.bytesCopied == p2.bytesCopied
            case let (.finished(r1), .finished(r2)): r1.id == r2.id
            case let (.failed(m1), .failed(m2)), let (.unavailable(m1), .unavailable(m2)): m1 == m2
            default: false
            }
        }

        var isBusy: Bool {
            switch self {
            case .checking, .scanning, .comparing, .syncing: true
            default: false
            }
        }
    }

    let taskID: UUID
    var phase: Phase = .idle
    var prepared: PreparedRun? {
        didSet { refilter() }
    }
    var strata: StrataModel?
    var tab: DetailTab = .changes
    var filter: PlanOperation? { didSet { refilter() } }
    var search = "" { didSet { refilter() } }
    var selection: Set<Int> = []
    /// The mass-change guard's finding, waiting for the person's decision.
    var guardReport: MassChangeReport?
    private(set) var visibleItems: [PlanItem] = []
    var work: Task<Void, Never>?
    var lock: TaskLock?
    /// Identifies the preview that's under way, so one that was stopped can't change what replaced it.
    var currentRun: UUID?

    init(taskID: UUID) { self.taskID = taskID }

    var counts: PlanCounts { prepared?.plan.counts ?? PlanCounts() }

    func refilter() {
        guard let items = prepared?.plan.items else { visibleItems = []; return }
        let query = search.trimmingCharacters(in: .whitespaces)
        visibleItems = items.filter { item in
            if let filter, item.effectiveOperation != filter { return false }
            if !query.isEmpty && !item.path.localizedCaseInsensitiveContains(query) { return false }
            return true
        }
    }

    /// Applies an override to items (and, for folders, to everything inside them).
    func setOverride(_ override: ItemOverride?, for ids: Set<Int>) {
        guard var prepared else { return }
        let folders = prepared.plan.items.filter { ids.contains($0.id) && $0.kind == .folder }.map { $0.path + "/" }
        for index in prepared.plan.items.indices {
            let item = prepared.plan.items[index]
            let inFolder = folders.contains { item.path.hasPrefix($0) }
            guard ids.contains(item.id) || inFolder else { continue }
            if override == .reverse && !item.canReverse { continue }
            prepared.plan.items[index].override = override
        }
        self.prepared = prepared
    }

    func setResolution(_ resolution: ConflictResolution, for ids: Set<Int>) {
        guard var prepared else { return }
        for index in prepared.plan.items.indices where ids.contains(prepared.plan.items[index].id) {
            guard prepared.plan.items[index].operation == .conflict else { continue }
            prepared.plan.items[index].resolution = resolution
        }
        self.prepared = prepared
    }

    func item(_ id: Int) -> PlanItem? { prepared?.plan.items.first { $0.id == id } }

    func reset() {
        work?.cancel()
        work = nil
        currentRun = nil
        lock?.release()
        lock = nil
        prepared = nil
        guardReport = nil
        selection = []
        phase = .idle
    }
}
