import Foundation

/// The plan plus the state it was made from, which the run needs to write the new memory afterwards.
public struct PlannedRun: Sendable {
    public var plan: SyncPlan
    /// Both sides as they will look once the plan's moves are done (moves are applied to these maps).
    public var left: [String: FileEntry]
    public var right: [String: FileEntry]
    /// The last run's memory, with the same moves applied.
    public var base: [String: BaseRecord]
}

/// Compares two scans (and, for two-way and rename detection, the memory of the last run) and lists
/// every change. Pure: it never touches the disk except through `contentHash` for full checksums.
public struct Planner: Sendable {
    public var mode: SyncMode
    public var tolerance: Double
    public var conflictPolicy: ConflictPolicy
    public var fullChecksum: Bool

    public init(task: SyncTask) {
        mode = task.mode
        tolerance = task.comparison.dateToleranceSeconds
        conflictPolicy = task.conflictPolicy
        fullChecksum = task.comparison.fullChecksum
    }

    public init(mode: SyncMode, tolerance: Double = 2, conflictPolicy: ConflictPolicy = .keepBoth, fullChecksum: Bool = false) {
        self.mode = mode
        self.tolerance = tolerance
        self.conflictPolicy = conflictPolicy
        self.fullChecksum = fullChecksum
    }

    /// Sorts paths so a folder comes right before everything inside it ("/" sorts before every other
    /// character). Compares UTF-8 bytes in place: no allocation, which matters at 200,000 paths.
    public static func pathLess(_ a: String, _ b: String) -> Bool {
        var a = a, b = b
        return a.withUTF8 { x in
            b.withUTF8 { y in
                let count = min(x.count, y.count)
                for i in 0..<count {
                    let p = x[i] == 0x2F ? 0x01 : x[i]
                    let q = y[i] == 0x2F ? 0x01 : y[i]
                    if p != q { return p < q }
                }
                return x.count < y.count
            }
        }
    }

    public func plan(
        taskID: UUID, left leftScan: ScanResult, right rightScan: ScanResult, base snapshot: Snapshot?,
        contentHash: ((Side, String) throws -> String)? = nil
    ) throws -> PlannedRun {
        var left = leftScan.entries
        var right = rightScan.entries
        var base = snapshot?.records ?? [:]
        let isFirstRun = snapshot == nil
        var items: [PlanItem] = []
        var nextID = 0
        func add(_ item: (Int) -> PlanItem) {
            items.append(item(nextID))
            nextID += 1
        }

        // 1. Renames and moves, found by file ID against the last run's memory.
        if !base.isEmpty {
            let sources: [Side] = mode == .twoWay ? [.left, .right] : [.left]
            for source in sources {
                let moves = detectMoves(source: source, left: left, right: right, base: base)
                for move in moves {
                    let destination = source.other
                    // The move may sit inside a folder an earlier move already carried.
                    guard (destination == .left ? left : right)[move.from] != nil,
                          (destination == .left ? left : right)[move.to] == nil else { continue }
                    let entryBefore = (destination == .left ? left : right)[move.from]
                    if destination == .left {
                        Self.rekey(&left, from: move.from, to: move.to)
                    } else {
                        Self.rekey(&right, from: move.from, to: move.to)
                    }
                    Self.rekey(&base, from: move.from, to: move.to)
                    add { id in
                        PlanItem(id: id, path: move.to, fromPath: move.from, kind: move.kind, operation: .move, target: destination,
                                 left: destination == .left ? entryBefore : left[move.to],
                                 right: destination == .right ? entryBefore : right[move.to])
                    }
                }
            }
        }

        // 2. Everything else, path by path, folders before their contents.
        var keys = Set(left.keys).union(right.keys)
        if mode == .twoWay { keys.formUnion(base.keys) }
        let sorted = keys.sorted(by: Self.pathLess)

        for path in sorted {
            if Task.isCancelled { throw CancellationError() }
            let l = left[path]
            let r = right[path]
            switch mode {
            case .mirror, .backup:
                if let item = try oneWay(path: path, l: l, r: r, contentHash: contentHash) {
                    add { id in PlanItem(copying: item, id: id) }
                }
            case .twoWay:
                if let item = try twoWay(path: path, l: l, r: r, b: base[path], contentHash: contentHash) {
                    add { id in PlanItem(copying: item, id: id) }
                }
            }
        }

        items = Self.dropBlockedFolderDeletes(items)

        let plan = SyncPlan(
            taskID: taskID, mode: mode, items: items, isFirstRun: isFirstRun,
            leftFileCount: leftScan.fileCount, rightFileCount: rightScan.fileCount,
            notes: [.left: leftScan.notes, .right: rightScan.notes],
            partialFiles: [.left: leftScan.partialFiles, .right: rightScan.partialFiles]
        )
        return PlannedRun(plan: plan, left: left, right: right, base: base)
    }

    // MARK: One-way (mirror and backup)

    private func oneWay(path: String, l: FileEntry?, r: FileEntry?, contentHash: ((Side, String) throws -> String)?) throws -> PlanItem? {
        switch (l, r) {
        case let (l?, nil):
            return PlanItem(id: 0, path: path, kind: l.kind, operation: .copy, target: .right, left: l, right: nil)
        case let (l?, r?):
            if try same(l, r, path: path, contentHash: contentHash) { return nil }
            return PlanItem(id: 0, path: path, kind: l.kind, operation: .replace, target: .right, left: l, right: r)
        case let (nil, r?):
            guard mode == .mirror else { return nil }
            return PlanItem(id: 0, path: path, kind: r.kind, operation: .delete, target: .right, left: nil, right: r)
        case (nil, nil):
            return nil
        }
    }

    // MARK: Two-way

    enum SideState { case absent, same, new, changed, deleted }

    private func state(_ entry: FileEntry?, _ before: FileEntry?) -> SideState {
        switch (entry, before) {
        case (nil, nil): .absent
        case (nil, _?): .deleted
        case (_?, nil): .new
        case let (entry?, before?): entry.matches(before, tolerance: tolerance) ? .same : .changed
        }
    }

    private func twoWay(path: String, l: FileEntry?, r: FileEntry?, b: BaseRecord?,
                        contentHash: ((Side, String) throws -> String)?) throws -> PlanItem? {
        let ls = state(l, b?.left)
        let rs = state(r, b?.right)
        let kind = (l ?? r)?.kind ?? b?.left?.kind ?? b?.right?.kind ?? .file

        func copy(from side: Side) -> PlanItem {
            let destinationEntry = side == .left ? r : l
            return PlanItem(id: 0, path: path, kind: kind, operation: destinationEntry == nil ? .copy : .replace,
                            target: side.other, left: l, right: r)
        }
        func delete(on side: Side) -> PlanItem {
            PlanItem(id: 0, path: path, kind: kind, operation: .delete, target: side, left: l, right: r)
        }
        func conflict(_ conflictKind: ConflictKind) -> PlanItem {
            PlanItem(id: 0, path: path, kind: kind, operation: .conflict, target: .right, left: l, right: r,
                     conflict: conflictKind, resolution: defaultResolution(conflictKind, l: l, r: r))
        }

        switch (ls, rs) {
        case (.same, .same), (.absent, .absent), (.deleted, .deleted), (.deleted, .absent), (.absent, .deleted):
            return nil
        case (.new, .same), (.changed, .same), (.new, .absent), (.changed, .absent), (.same, .absent):
            return copy(from: .left)
        case (.same, .new), (.same, .changed), (.absent, .new), (.absent, .changed), (.absent, .same):
            return copy(from: .right)
        case (.deleted, .same):
            return delete(on: .right)
        case (.same, .deleted):
            return delete(on: .left)
        case (.new, .new), (.new, .changed), (.changed, .new), (.changed, .changed):
            guard let l, let r else { return nil }
            if try same(l, r, path: path, contentHash: contentHash) { return nil }
            return conflict(b == nil ? .firstRun : .bothChanged)
        case (.deleted, .new), (.deleted, .changed):
            // A folder that still exists on the right is just kept; its contents decide.
            if kind == .folder { return copy(from: .right) }
            return conflict(.deletedOnLeft)
        case (.new, .deleted), (.changed, .deleted):
            if kind == .folder { return copy(from: .left) }
            return conflict(.deletedOnRight)
        }
    }

    private func defaultResolution(_ kind: ConflictKind, l: FileEntry?, r: FileEntry?) -> ConflictResolution {
        switch kind {
        case .deletedOnLeft: return conflictPolicy == .leaveForReview ? .skip : .keepRight
        case .deletedOnRight: return conflictPolicy == .leaveForReview ? .skip : .keepLeft
        case .bothChanged, .firstRun:
            switch conflictPolicy {
            case .keepBoth: return .keepBoth
            case .leaveForReview: return .skip
            case .newerWins:
                guard let l, let r else { return .skip }
                return l.modified >= r.modified ? .keepLeft : .keepRight
            }
        }
    }

    private func same(_ l: FileEntry, _ r: FileEntry, path: String, contentHash: ((Side, String) throws -> String)?) throws -> Bool {
        if l.kind != r.kind { return false }
        if fullChecksum, l.kind == .file, l.size == r.size, let contentHash {
            return try contentHash(.left, path) == contentHash(.right, path)
        }
        return l.matches(r, tolerance: tolerance)
    }

    // MARK: Moves

    struct Move: Hashable {
        var from: String
        var to: String
        var kind: EntryKind
    }

    /// Paths that disappeared on `source` since the last run and reappeared elsewhere with the same file ID.
    func detectMoves(source: Side, left: [String: FileEntry], right: [String: FileEntry], base: [String: BaseRecord]) -> [Move] {
        let current = source == .left ? left : right
        var newByID: [UInt64: String] = [:]
        var duplicateIDs: Set<UInt64> = []
        for (path, entry) in current where entry.fileID != 0 && base[path]?.entry(source) == nil {
            if newByID[entry.fileID] != nil { duplicateIDs.insert(entry.fileID) }
            newByID[entry.fileID] = path
        }
        guard !newByID.isEmpty else { return [] }

        var moves: [Move] = []
        let gone = base.compactMap { path, record -> (String, FileEntry)? in
            guard let before = record.entry(source), current[path] == nil else { return nil }
            return (path, before)
        }.sorted { Self.pathLess($0.0, $1.0) }

        var movedPrefixes: [String] = []
        for (path, before) in gone {
            // Inside a folder that already moves: carried along with it.
            if movedPrefixes.contains(where: { path.hasPrefix($0 + "/") }) { continue }
            guard !duplicateIDs.contains(before.fileID), let newPath = newByID[before.fileID],
                  let now = current[newPath], now.kind == before.kind else { continue }
            moves.append(Move(from: path, to: newPath, kind: before.kind))
            if before.kind == .folder { movedPrefixes.append(path) }
        }
        return moves
    }

    /// Moves a key, and everything under it when it's a folder, to a new path.
    static func rekey<Value>(_ map: inout [String: Value], from: String, to: String) {
        if let value = map.removeValue(forKey: from) { map[to] = value }
        let prefix = from + "/"
        let children = map.keys.filter { $0.hasPrefix(prefix) }
        for key in children {
            let value = map.removeValue(forKey: key)!
            map[to + "/" + key.dropFirst(prefix.count)] = value
        }
    }

    /// A folder is deleted only when everything inside it on that side is deleted too.
    static func dropBlockedFolderDeletes(_ items: [PlanItem]) -> [PlanItem] {
        let folderDeletes = items.filter { $0.kind == .folder && $0.operation == .delete }
        guard !folderDeletes.isEmpty else { return items }
        var deletedOn: [Side: Set<String>] = [.left: [], .right: []]
        for item in items where item.operation == .delete { deletedOn[item.target]!.insert(item.path) }
        var drop: Set<Int> = []
        for folder in folderDeletes {
            let prefix = folder.path + "/"
            // Anything under the folder that stays on that side (copied in, replaced, in conflict) blocks it.
            let blocked = items.contains { item in
                guard item.path.hasPrefix(prefix) else { return false }
                if item.operation == .delete { return item.target != folder.target }
                return true
            }
            if blocked { drop.insert(folder.id) }
        }
        return items.filter { !drop.contains($0.id) }
    }
}

extension PlanItem {
    init(copying item: PlanItem, id: Int) {
        self.init(id: id, path: item.path, fromPath: item.fromPath, kind: item.kind, operation: item.operation,
                  target: item.target, left: item.left, right: item.right, conflict: item.conflict, resolution: item.resolution)
        override = item.override
    }
}
