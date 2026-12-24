import Foundation

/// The plan plus the state it was made from, which the run needs to write the new memory afterwards.
public struct PlannedRun: Sendable {
    public var plan: SyncPlan
    /// Both sides as they will look once the plan's moves are done (moves are applied to these maps).
    public var left: [String: FileEntry]
    public var right: [String: FileEntry]
    /// The last run's memory, with the same moves applied.
    public var base: [String: BaseRecord]
    /// Items a scan couldn't list (and everything inside them). They were left out of the plan and keep their old memory.
    var held = PathSet()
    /// Folders whose deletion waits for something inside them: they keep their old memory too.
    var waiting: Set<String> = []
}

/// A set of paths that also covers everything inside them.
struct PathSet: Sendable {
    private(set) var paths: Set<String> = []
    var isEmpty: Bool { paths.isEmpty }

    init(_ paths: Set<String> = []) { self.paths = paths }

    mutating func insert(_ path: String) { paths.insert(path) }

    /// Whether `path`, or a folder it's in, is in the set.
    func covers(_ path: String) -> Bool {
        if paths.isEmpty { return false }
        if paths.contains(path) { return true }
        return Self.ancestors(of: path).contains { paths.contains($0) }
    }

    /// The folders `path` is in, nearest first.
    static func ancestors(of path: String) -> UnfoldFirstSequence<String> {
        func parent(_ path: String) -> String? { path.lastIndex(of: "/").map { String(path[..<$0]) } }
        return sequence(first: parent(path) ?? "") { $0.isEmpty ? nil : parent($0) }
    }
}

/// Compares two scans (and, for two-way and rename detection, the memory of the last run) and lists
/// every change. Pure: it never touches the disk except through `contentHash` for full checksums.
public struct Planner: Sendable {
    public var mode: SyncMode
    public var tolerance: Double
    public var conflictPolicy: ConflictPolicy
    public var fullChecksum: Bool
    /// Sides whose disk treats "Photo.jpg" and "photo.jpg" as the same name (nearly every Mac disk does).
    public var caseInsensitiveSides: Set<Side> = []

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
        var held = PathSet(leftScan.unlisted.union(rightScan.unlisted))
        var collisions: [Side: [ScanNote]] = [:]
        func add(_ item: (Int) -> PlanItem) {
            items.append(item(nextID))
            nextID += 1
        }

        // The usual case, nothing added, removed or renamed anywhere: every path is on both sides, so there are no
        // spellings to match up and no moves to look for.
        let everything = Set(left.keys).union(right.keys).union(base.keys)
        let isSettled = everything.count == left.count && everything.count == right.count

        // 0. The same item can be spelled with different capitals on each side.
        let flexible: Side? = isSettled ? nil : caseInsensitiveSides.contains(.right) ? .right : caseInsensitiveSides.contains(.left) ? .left : nil
        if let flexible {
            let fixed = flexible.other
            if !caseInsensitiveSides.contains(fixed) {
                let clashing = Self.caseCollisions(fixed == .left ? left : right, keeping: flexible == .left ? left : right)
                for path in clashing { held.insert(path) }
                collisions[fixed] = clashing.map { ScanNote(path: $0, reason: .nameCollision) }
            }
            // Names the memory knows come first, so a change of capitals is still seen as a rename below.
            if flexible == .right {
                Self.respell(&right, like: base, unless: left)
            } else {
                Self.respell(&left, like: base, unless: right)
            }
        }

        // 1. Renames and moves, found by file ID against the last run's memory.
        if !base.isEmpty && !isSettled {
            let sources: [Side] = mode == .twoWay ? [.left, .right] : [.left]
            for source in sources {
                // Folders before what moves into them.
                let moves = detectMoves(source: source, left: left, right: right, base: base).sorted { Self.pathLess($0.to, $1.to) }
                var destinationIndex: [String]?, baseIndex: [String]?
                for move in moves where !held.covers(move.from) && !held.covers(move.to) {
                    let destination = source.other
                    // The move may sit inside a folder an earlier move already carried.
                    guard (destination == .left ? left : right)[move.from] != nil,
                          (destination == .left ? left : right)[move.to] == nil else { continue }
                    let entryBefore = (destination == .left ? left : right)[move.from]
                    if destination == .left {
                        Self.rekey(&left, move, index: &destinationIndex)
                    } else {
                        Self.rekey(&right, move, index: &destinationIndex)
                    }
                    Self.rekey(&base, move, index: &baseIndex)
                    add { id in
                        PlanItem(id: id, path: move.to, fromPath: move.from, kind: move.kind, operation: .move, target: destination,
                                 left: destination == .left ? entryBefore : left[move.to],
                                 right: destination == .right ? entryBefore : right[move.to])
                    }
                }
            }
        }

        if let flexible {
            let fixed = flexible == .right ? left : right
            if flexible == .right { Self.respell(&right, like: fixed) } else { Self.respell(&left, like: fixed) }
            Self.respell(&base, like: fixed)
        }

        // 2. Everything else, path by path, folders before their contents.
        var keys = everything
        if !isSettled {
            keys = Set(left.keys).union(right.keys)
            if mode == .twoWay { keys.formUnion(base.keys) }
        }
        let sorted = keys.sorted(by: Self.pathLess)

        for path in sorted {
            if Task.isCancelled { throw CancellationError() }
            // A side that couldn't list this item says nothing about it, least of all that it was deleted.
            if held.covers(path) { continue }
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

        let blocked = Self.blockedFolderDeletes(items, held: held)
        items.removeAll { blocked.dropped.contains($0.id) }

        let plan = SyncPlan(
            taskID: taskID, mode: mode, items: items, isFirstRun: isFirstRun,
            leftFileCount: leftScan.fileCount, rightFileCount: rightScan.fileCount,
            notes: [.left: leftScan.notes + (collisions[.left] ?? []), .right: rightScan.notes + (collisions[.right] ?? [])],
            partialFiles: [.left: leftScan.partialFiles, .right: rightScan.partialFiles]
        )
        return PlannedRun(plan: plan, left: left, right: right, base: base, held: held, waiting: Set(blocked.byHeld))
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
            do {
                return try contentHash(.left, path) == contentHash(.right, path)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // One file that can't be read mustn't stop the whole comparison: go by size and date.
                return l.matches(r, tolerance: tolerance)
            }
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

        var movedFolders = PathSet()
        for (path, before) in gone {
            // Inside a folder that already moves: carried along with it.
            if movedFolders.covers(path) { continue }
            guard !duplicateIDs.contains(before.fileID), let newPath = newByID[before.fileID],
                  let now = current[newPath], now.kind == before.kind else { continue }
            moves.append(Move(from: path, to: newPath, kind: before.kind))
            if before.kind == .folder { movedFolders.insert(path) }
        }
        return moves
    }

    /// Moves a key, and everything under it when it's a folder, to a new path. `index` holds the map's keys in
    /// path order; it's made for the first folder, so hundreds of moved folders don't each search the whole map.
    static func rekey<Value>(_ map: inout [String: Value], _ move: Move, index: inout [String]?) {
        let from = move.from, to = move.to
        if let value = map.removeValue(forKey: from) { map[to] = value }
        guard move.kind == .folder else { return }
        let prefix = from + "/"
        let children: [String]
        if from.utf8.allSatisfy({ $0 < 0x80 }) {
            if index == nil { index = map.keys.sorted(by: pathLess) }
            let keys = index!
            var low = 0, high = keys.count
            while low < high {
                let middle = (low + high) / 2
                if pathLess(keys[middle], prefix) { low = middle + 1 } else { high = middle }
            }
            children = Array(keys[low...].prefix { $0.utf8.starts(with: prefix.utf8) })
        } else {
            // An accented name can be stored in two forms that compare equal but sort apart.
            children = map.keys.filter { $0.hasPrefix(prefix) }
        }
        for key in children {
            guard let value = map.removeValue(forKey: key) else { continue }
            map[to + "/" + key.dropFirst(prefix.count)] = value
        }
    }

    // MARK: Capitals

    /// Renames keys of `map` that `model` spells with other capitals to the model's spelling.
    static func respell<Value, Model>(_ map: inout [String: Value], like model: [String: Model], unless known: [String: FileEntry] = [:]) {
        let odd = map.keys.filter { model[$0] == nil && known[$0] == nil }
        guard !odd.isEmpty, !model.isEmpty else { return }
        var spelling: [String: String] = [:]
        for key in model.keys where map[key] == nil { spelling[key.lowercased()] = key }
        guard !spelling.isEmpty else { return }
        for key in odd {
            guard let better = spelling[key.lowercased()], map[better] == nil, let value = map.removeValue(forKey: key) else { continue }
            map[better] = value
        }
    }

    /// Paths that a disk which ignores capitals can't hold next to another item: all but one of each group. The one
    /// that's already on the other side is kept, otherwise the first.
    static func caseCollisions(_ entries: [String: FileEntry], keeping other: [String: FileEntry]) -> [String] {
        var groups: [String: [String]] = [:]
        for path in entries.keys { groups[path.lowercased(), default: []].append(path) }
        return groups.values.filter { $0.count > 1 }.flatMap { group -> [String] in
            let sorted = group.sorted()
            let kept = sorted.first { other[$0] != nil } ?? sorted[0]
            return sorted.filter { $0 != kept }
        }.sorted()
    }

    /// Folder deletions that can't happen because something inside the folder stays. `byHeld` are those kept only
    /// because of items a scan couldn't list.
    static func blockedFolderDeletes(_ items: [PlanItem], held: PathSet) -> (dropped: Set<Int>, byHeld: [String]) {
        guard items.contains(where: { $0.kind == .folder && $0.operation == .delete }) else { return ([], []) }
        // Every folder that has something staying in it, per side.
        var staying: [Side: Set<String>] = [.left: [], .right: []]
        func keep(_ path: String, on side: Side) {
            for folder in PathSet.ancestors(of: path) where !staying[side]!.insert(folder).inserted { return }
        }
        for item in items {
            // Anything that's copied in, replaced or in conflict stays; a deletion only leaves the other side alone.
            if item.operation != .delete { keep(item.path, on: .left); keep(item.path, on: .right) } else { keep(item.path, on: item.target.other) }
        }
        var aroundHeld: Set<String> = []
        for path in held.paths {
            for folder in PathSet.ancestors(of: path) where !aroundHeld.insert(folder).inserted { break }
        }
        var dropped: Set<Int> = [], byHeld: [String] = []
        for item in items where item.kind == .folder && item.operation == .delete {
            if aroundHeld.contains(item.path) {
                dropped.insert(item.id)
                byHeld.append(item.path)
            } else if staying[item.target]!.contains(item.path) {
                dropped.insert(item.id)
            }
        }
        return (dropped, byHeld)
    }
}

extension PlanItem {
    init(copying item: PlanItem, id: Int) {
        self.init(id: id, path: item.path, fromPath: item.fromPath, kind: item.kind, operation: item.operation,
                  target: item.target, left: item.left, right: item.right, conflict: item.conflict, resolution: item.resolution)
        override = item.override
    }
}
