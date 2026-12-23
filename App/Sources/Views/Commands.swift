import AppKit
import SwiftUI
import SynclineCore

/// Every command, with its shortcut, in the menu bar.
struct SynclineCommands: Commands {
    let model: AppModel

    private var selected: SyncTask? { model.selectedTask }
    private var session: TaskSession? { selected.map { model.session($0.id) } }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Task…") { model.newTask() }
                .keyboardShortcut("n")
            Button("Edit Task…") { model.edit(model.selection) }
                .keyboardShortcut("e")
                .disabled(selected == nil || session?.phase.isBusy == true)
            Button("Duplicate Task") { if let id = model.selection { model.duplicate(id) } }
                .keyboardShortcut("d")
                .disabled(selected == nil)
            Divider()
            Button("Delete Task…") { model.confirmDelete = selected }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(selected == nil || session?.phase.isBusy == true)
        }

        CommandMenu("Task") {
            Button("Preview Changes") { if let id = model.selection { model.preview(id) } }
                .keyboardShortcut("r")
                .disabled(selected == nil || session?.phase.isBusy == true)
            Button("Sync Now") { if let id = model.selection { model.run(id) } }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(selected == nil || session?.phase != .preview)
            Button("Stop") { if let id = model.selection { model.cancel(id) } }
                .keyboardShortcut(".")
                .disabled(session?.phase.isBusy != true && session?.phase != .preview)
            Divider()
            Button(selected?.triggers.paused == true ? "Resume Schedule" : "Pause Schedule") {
                if let id = model.selection { model.togglePause(id) }
            }
            .keyboardShortcut("p", modifiers: [.command, .option])
            .disabled(selected?.triggers.isAutomatic != true)
            Divider()
            Button("Show Left Folder in Finder") { reveal(.left) }
                .keyboardShortcut("1", modifiers: [.command, .option])
                .disabled(selected == nil)
            Button("Show Right Folder in Finder") { reveal(.right) }
                .keyboardShortcut("2", modifiers: [.command, .option])
                .disabled(selected == nil)
            Divider()
            Button("Previous Task") { step(-1) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            Button("Next Task") { step(1) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
        }

        CommandMenu("Change") {
            Button("Skip") { session.map { $0.setOverride(.skip, for: $0.selection) } }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(session?.phase != .preview || session?.selection.isEmpty != false)
            Button("Reverse Direction") { session.map { $0.setOverride(.reverse, for: $0.selection) } }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(session?.phase != .preview || session?.selection.isEmpty != false)
            Button("Include as Planned") { session.map { $0.setOverride(nil, for: $0.selection) } }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(session?.phase != .preview || session?.selection.isEmpty != false)
            Divider()
            ForEach([ConflictResolution.keepLeft, .keepRight, .keepBoth], id: \.self) { resolution in
                Button(resolution.title) { session.map { $0.setResolution(resolution, for: $0.selection) } }
                    .disabled(session?.phase != .preview || session?.selection.isEmpty != false)
            }
        }

        CommandGroup(before: .toolbar) {
            ForEach(Array(DetailTab.allCases.enumerated()), id: \.offset) { index, tab in
                Button(tab.title) { session?.tab = tab }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
                    .disabled(selected == nil)
            }
            Divider()
        }
    }

    private func reveal(_ side: Side) {
        guard let task = selected else { return }
        NSWorkspace.shared.activateFileViewerSelecting([task.endpoint(side).url])
    }

    private func step(_ delta: Int) {
        guard !model.tasks.isEmpty else { return }
        let index = model.tasks.firstIndex { $0.id == model.selection } ?? 0
        let next = min(max(0, index + delta), model.tasks.count - 1)
        model.selection = model.tasks[next].id
    }
}
