import Foundation

/// What a task's two folders looked like after its last successful run: the memory two-way sync
/// decides against, and the file IDs rename detection uses.
public struct BaseRecord: Codable, Sendable, Hashable {
    public var left: FileEntry?
    public var right: FileEntry?
    /// SHA-256 of the content, when a verified copy computed it.
    public var hash: String?

    public init(left: FileEntry?, right: FileEntry?, hash: String? = nil) {
        self.left = left
        self.right = right
        self.hash = hash
    }

    public func entry(_ side: Side) -> FileEntry? { side == .left ? left : right }
}

public struct Snapshot: Codable, Sendable {
    public static let currentFormat = 1

    public var format: Int
    public var taskID: UUID
    public var savedAt: Date
    public var records: [String: BaseRecord]

    public init(taskID: UUID, savedAt: Date = Date(), records: [String: BaseRecord]) {
        format = Self.currentFormat
        self.taskID = taskID
        self.savedAt = savedAt
        self.records = records
    }
}

public enum PlanOperation: String, Codable, Sendable, CaseIterable {
    case copy, replace, delete, move, conflict

    public var title: String {
        switch self {
        case .copy: "Copy"
        case .replace: "Replace"
        case .delete: "Delete"
        case .move: "Move"
        case .conflict: "Conflict"
        }
    }
}

public enum ConflictKind: String, Codable, Sendable {
    /// Changed on both sides since the last run.
    case bothChanged
    /// Different on both sides and there is no earlier run to tell which changed.
    case firstRun
    /// Deleted on the left, changed on the right.
    case deletedOnLeft
    /// Changed on the left, deleted on the right.
    case deletedOnRight

    public var explanation: String {
        switch self {
        case .bothChanged: "Changed on both sides"
        case .firstRun: "Different on each side, first run"
        case .deletedOnLeft: "Deleted on the left, changed on the right"
        case .deletedOnRight: "Changed on the left, deleted on the right"
        }
    }
}

public enum ConflictResolution: String, Codable, Sendable, CaseIterable {
    case keepLeft, keepRight, keepBoth, skip

    public var title: String {
        switch self {
        case .keepLeft: "Keep left"
        case .keepRight: "Keep right"
        case .keepBoth: "Keep both"
        case .skip: "Skip"
        }
    }
}

/// A person's change to one item in the preview.
public enum ItemOverride: String, Codable, Sendable {
    case skip
    /// Make the source match the destination instead.
    case reverse
}

/// One line of the preview: one change Syncline will make.
public struct PlanItem: Identifiable, Codable, Sendable, Hashable {
    public let id: Int
    /// The item's path inside the task (for moves, the new path).
    public var path: String
    /// Moves: the old path.
    public var fromPath: String?
    public var kind: EntryKind
    public var operation: PlanOperation
    /// The side that is written to (moves and deletes: the side where it happens). Conflicts: unused.
    public var target: Side
    public var left: FileEntry?
    public var right: FileEntry?
    public var conflict: ConflictKind?
    /// Conflicts: what will happen.
    public var resolution: ConflictResolution?
    public var override: ItemOverride?

    public init(id: Int, path: String, fromPath: String? = nil, kind: EntryKind, operation: PlanOperation, target: Side,
                left: FileEntry?, right: FileEntry?, conflict: ConflictKind? = nil, resolution: ConflictResolution? = nil) {
        self.id = id
        self.path = path
        self.fromPath = fromPath
        self.kind = kind
        self.operation = operation
        self.target = target
        self.left = left
        self.right = right
        self.conflict = conflict
        self.resolution = resolution
    }

    public var name: String {
        path.lastIndex(of: "/").map { String(path[path.index(after: $0)...]) } ?? path
    }

    public var folderPath: String {
        path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
    }

    public var isSkipped: Bool {
        override == .skip || (operation == .conflict && resolution == .skip)
    }

    /// The steps this item turns into, after the person's override or conflict choice.
    public var steps: [PlanStep] {
        if override == .skip { return [] }
        let reversed = override == .reverse
        switch operation {
        case .copy:
            return reversed ? [.delete(on: target.other, path: path, kind: kind)] : [.copy(from: target.other, path: path, kind: kind)]
        case .replace:
            return reversed ? [.copy(from: target, path: path, kind: kind)] : [.copy(from: target.other, path: path, kind: kind)]
        case .delete:
            return reversed ? [.copy(from: target, path: path, kind: kind)] : [.delete(on: target, path: path, kind: kind)]
        case .move:
            guard let fromPath else { return [] }
            return reversed ? [.move(on: target.other, from: path, to: fromPath)] : [.move(on: target, from: fromPath, to: path)]
        case .conflict:
            switch resolution ?? .skip {
            case .skip: return []
            case .keepLeft:
                return left != nil ? [.copy(from: .left, path: path, kind: kind)] : [.delete(on: .right, path: path, kind: kind)]
            case .keepRight:
                return right != nil ? [.copy(from: .right, path: path, kind: kind)] : [.delete(on: .left, path: path, kind: kind)]
            case .keepBoth:
                if left != nil, right != nil { return [.keepBoth(path: path)] }
                return left != nil ? [.copy(from: .left, path: path, kind: kind)] : [.copy(from: .right, path: path, kind: kind)]
            }
        }
    }

    /// The operation as it will happen (after a reversal), for counting and colouring.
    public var effectiveOperation: PlanOperation {
        guard override == .reverse else { return operation }
        switch operation {
        case .copy: return .delete
        case .delete: return .copy
        default: return operation
        }
    }

    /// Which side ends up written to.
    public var effectiveTarget: Side {
        override == .reverse ? target.other : target
    }

    public var canReverse: Bool { operation != .conflict }
}

/// One concrete change on disk.
public enum PlanStep: Sendable, Hashable {
    /// Copy from one side to the other (replacing what's there).
    case copy(from: Side, path: String, kind: EntryKind)
    case delete(on: Side, path: String, kind: EntryKind)
    case move(on: Side, from: String, to: String)
    /// Keep both versions of a conflicting file: the right one is renamed and both are copied across.
    case keepBoth(path: String)
}

/// Counts for the preview's filter chips and the summary line.
public struct PlanCounts: Sendable, Hashable {
    public var copy = 0
    public var replace = 0
    public var delete = 0
    public var move = 0
    public var conflict = 0
    public var skipped = 0
    public var bytesToCopy: Int64 = 0

    public init() {}

    public var total: Int { copy + replace + delete + move + conflict }

    public func count(for operation: PlanOperation) -> Int {
        switch operation {
        case .copy: copy
        case .replace: replace
        case .delete: delete
        case .move: move
        case .conflict: conflict
        }
    }
}

/// What the mass-change guard found.
public struct MassChangeReport: Sendable, Hashable {
    public var side: Side
    public var affected: Int
    public var total: Int
    public var threshold: Double

    public init(side: Side, affected: Int, total: Int, threshold: Double) {
        self.side = side
        self.affected = affected
        self.total = total
        self.threshold = threshold
    }

    public var share: Double { total == 0 ? 1 : Double(affected) / Double(total) }

    public var message: String {
        let percent = Int((share * 100).rounded())
        return "This run would delete or replace \(affected) of \(total) files on the \(side.title.lowercased()) (\(percent)%)."
    }
}

/// The full list of changes for one run.
public struct SyncPlan: Sendable {
    public var taskID: UUID
    public var mode: SyncMode
    public var items: [PlanItem]
    public var isFirstRun: Bool
    public var leftFileCount: Int
    public var rightFileCount: Int
    public var notes: [Side: [ScanNote]]
    public var partialFiles: [Side: [String]]
    public var createdAt: Date

    public init(taskID: UUID, mode: SyncMode, items: [PlanItem], isFirstRun: Bool, leftFileCount: Int, rightFileCount: Int,
                notes: [Side: [ScanNote]] = [:], partialFiles: [Side: [String]] = [:], createdAt: Date = Date()) {
        self.taskID = taskID
        self.mode = mode
        self.items = items
        self.isFirstRun = isFirstRun
        self.leftFileCount = leftFileCount
        self.rightFileCount = rightFileCount
        self.notes = notes
        self.partialFiles = partialFiles
        self.createdAt = createdAt
    }

    public var counts: PlanCounts {
        var counts = PlanCounts()
        for item in items {
            if item.isSkipped { counts.skipped += 1; continue }
            switch item.effectiveOperation {
            case .copy: counts.copy += 1
            case .replace: counts.replace += 1
            case .delete: counts.delete += 1
            case .move: counts.move += 1
            case .conflict: counts.conflict += 1
            }
            for step in item.steps {
                if case let .copy(from, _, .file) = step {
                    counts.bytesToCopy += (from == .left ? item.left?.size : item.right?.size) ?? 0
                }
            }
        }
        return counts
    }

    public var isEmpty: Bool { items.isEmpty }

    /// Files that will be deleted or replaced on a side, after overrides.
    public func destructiveCount(on side: Side) -> Int {
        var count = 0
        for item in items where item.kind != .folder {
            for step in item.steps {
                switch step {
                case let .delete(on, _, _) where on == side: count += 1
                case let .copy(from, _, _) where from == side.other:
                    if (side == .left ? item.left : item.right) != nil { count += 1 }
                default: break
                }
            }
        }
        return count
    }

    /// The mass-change guard: the first side where this run would delete or replace more than the allowed share.
    public func massChange(_ safety: SafetyOptions) -> MassChangeReport? {
        for side in Side.allCases {
            let affected = destructiveCount(on: side)
            guard affected >= safety.massChangeMinimumCount else { continue }
            let total = side == .left ? leftFileCount : rightFileCount
            let report = MassChangeReport(side: side, affected: affected, total: total, threshold: safety.massChangeThreshold)
            if report.share > safety.massChangeThreshold { return report }
        }
        return nil
    }
}
