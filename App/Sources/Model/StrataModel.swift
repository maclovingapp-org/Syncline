import Foundation
import SynclineCore

/// The strata view's data: one layer per top-level folder of the task, with how many files each side
/// holds and how many changes land on each side. Built off the main actor.
struct StrataLayer: Identifiable, Hashable, Sendable {
    var id: String { name }
    var name: String
    var leftFiles: Int
    var rightFiles: Int
    /// Changes that write to the left / right, by kind.
    var leftChanges: [PlanOperation: Int]
    var rightChanges: [PlanOperation: Int]

    var isInStep: Bool { leftChanges.isEmpty && rightChanges.isEmpty }

    var accessibilityDescription: String {
        var text = "\(name): \(leftFiles) files on the left, \(rightFiles) on the right"
        let changes = (leftChanges.values.reduce(0, +)) + (rightChanges.values.reduce(0, +))
        text += changes == 0 ? ", in step" : ", \(changes) changes"
        return text
    }
}

struct StrataModel: Hashable, Sendable {
    var layers: [StrataLayer]
    var isPreview: Bool

    static let topLevelName = "Top level"
    static let othersName = "Everything else"

    private static func group(_ path: String) -> String {
        guard let slash = path.firstIndex(of: "/") else { return topLevelName }
        return String(path[..<slash])
    }

    /// From a preview: both sides as scanned, plus the changes.
    static func build(from prepared: PreparedRun, limit: Int = 9) -> StrataModel {
        var layers: [String: StrataLayer] = [:]
        func touch(_ name: String) {
            if layers[name] == nil { layers[name] = StrataLayer(name: name, leftFiles: 0, rightFiles: 0, leftChanges: [:], rightChanges: [:]) }
        }
        for (path, entry) in prepared.planned.left where entry.kind != .folder {
            let name = group(path); touch(name); layers[name]!.leftFiles += 1
        }
        for (path, entry) in prepared.planned.right where entry.kind != .folder {
            let name = group(path); touch(name); layers[name]!.rightFiles += 1
        }
        // Top-level folders that exist but hold no files still show.
        for (path, entry) in prepared.planned.left where entry.kind == .folder && !path.contains("/") { touch(path) }
        for (path, entry) in prepared.planned.right where entry.kind == .folder && !path.contains("/") { touch(path) }
        for item in prepared.plan.items where item.kind != .folder && !item.isSkipped {
            let name = group(item.path); touch(name)
            let operation = item.effectiveOperation
            if operation == .conflict {
                layers[name]!.leftChanges[.conflict, default: 0] += 1
                layers[name]!.rightChanges[.conflict, default: 0] += 1
            } else if item.effectiveTarget == .left {
                layers[name]!.leftChanges[operation, default: 0] += 1
            } else {
                layers[name]!.rightChanges[operation, default: 0] += 1
            }
        }
        return StrataModel(layers: trim(Array(layers.values), limit: limit), isPreview: true)
    }

    /// From the memory of the last run: everything in step.
    static func build(from snapshot: Snapshot, limit: Int = 9) -> StrataModel {
        var layers: [String: StrataLayer] = [:]
        for (path, record) in snapshot.records {
            let name = group(path)
            if layers[name] == nil { layers[name] = StrataLayer(name: name, leftFiles: 0, rightFiles: 0, leftChanges: [:], rightChanges: [:]) }
            if record.left.map({ $0.kind != .folder }) == true { layers[name]!.leftFiles += 1 }
            if record.right.map({ $0.kind != .folder }) == true { layers[name]!.rightFiles += 1 }
        }
        return StrataModel(layers: trim(Array(layers.values), limit: limit), isPreview: false)
    }

    private static func trim(_ all: [StrataLayer], limit: Int) -> [StrataLayer] {
        let sorted = all.sorted {
            let a = max($0.leftFiles, $0.rightFiles), b = max($1.leftFiles, $1.rightFiles)
            return a != b ? a > b : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        guard sorted.count > limit else { return sorted }
        var kept = Array(sorted.prefix(limit - 1))
        var rest = StrataLayer(name: othersName, leftFiles: 0, rightFiles: 0, leftChanges: [:], rightChanges: [:])
        for layer in sorted.dropFirst(limit - 1) {
            rest.leftFiles += layer.leftFiles
            rest.rightFiles += layer.rightFiles
            rest.leftChanges.merge(layer.leftChanges, uniquingKeysWith: +)
            rest.rightChanges.merge(layer.rightChanges, uniquingKeysWith: +)
        }
        kept.append(rest)
        return kept
    }
}
