import AppKit
import SwiftUI
import SynclineCore

/// The task's run log, newest first, in plain language.
struct HistoryPane: View {
    @Environment(AppModel.self) private var model
    let task: SyncTask
    @State private var expanded: Set<UUID> = []

    var body: some View {
        let history = model.histories[task.id] ?? []
        if history.isEmpty {
            EmptyNote(glyph: .list, title: "No runs yet", message: "Each run is listed here with what it did, in plain words.")
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(history) { record in
                        HistoryRow(record: record, isExpanded: expanded.contains(record.id)) {
                            if expanded.contains(record.id) { expanded.remove(record.id) } else { expanded.insert(record.id) }
                        }
                    }
                }
                .padding(.bottom, Space.l)
            }
            .accessibilityLabel("History")
        }
    }
}

struct HistoryRow: View {
    let record: RunRecord
    let isExpanded: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Button(action: toggle) {
                HStack(alignment: .top, spacing: Space.m) {
                    StatusLabel(text: record.outcome.title, tone: tone)
                        .frame(width: 168, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(record.summary).font(TypeScale.body).foregroundStyle(Palette.ink)
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        Text("\(record.finished.formatted(date: .abbreviated, time: .shortened)) · \(record.trigger.title) · took \(duration)")
                            .font(TypeScale.caption).foregroundStyle(Palette.ink3)
                    }
                    Spacer()
                    if !record.problems.isEmpty || !record.archiveFolders.isEmpty {
                        Glyph(isExpanded ? .chevronDown : .chevronRight, size: 11).foregroundStyle(Palette.ink2)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(record.problems.isEmpty ? "" : "Shows the notes for this run")
            if isExpanded {
                VStack(alignment: .leading, spacing: Space.xs) {
                    ForEach(record.problems, id: \.self) { problem in
                        Text(problem).font(TypeScale.small).foregroundStyle(Palette.ink2).textSelection(.enabled)
                    }
                    ForEach(record.archiveFolders, id: \.self) { folder in
                        Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder)]) } label: {
                            GlyphText(.archive, "Show the archive from this run")
                        }
                        .buttonStyle(.compactSecondary)
                    }
                }
                .padding(.leading, 168 + Space.m)
            }
        }
        .padding(.horizontal, Space.xl)
        .padding(.vertical, Space.m)
        .hairlineBelow()
    }

    private var tone: StatusLabel.Tone {
        switch record.outcome {
        case .success, .upToDate: .ok
        case .partial, .needsConfirmation, .waitingForReview: .warning
        case .failed: .problem
        case .notAvailable, .cancelled: .neutral
        }
    }

    private var duration: String {
        let seconds = max(0, record.finished.timeIntervalSince(record.started))
        return seconds < 60 ? "\(Int(seconds.rounded())) s" : Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow))
    }
}

/// Every archived run beside the task's folders, with each file and a way to put it back.
struct ArchivePane: View {
    @Environment(AppModel.self) private var model
    let task: SyncTask
    @State private var runs: [ArchiveRun]?
    @State private var files: [String: [ArchivedFile]] = [:]
    @State private var expanded: Set<String> = []
    @State private var message: String?

    var body: some View {
        Group {
            if let runs {
                if runs.isEmpty {
                    EmptyNote(glyph: .archive, title: "Nothing archived",
                              message: task.archive.destination == .trash
                                ? "This task sends replaced and deleted files to the Trash."
                                : "When a run replaces or deletes a file, the old one is kept here, in a dated folder beside the folder it came from.")
                } else {
                    list(runs)
                }
            } else {
                StrataProgress(fraction: nil).frame(width: 200).padding(Space.xl)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .task(id: task.id) { await load() }
        .onChange(of: model.histories[task.id]?.first?.id) { Task { await load() } }
    }

    private func list(_ runs: [ArchiveRun]) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(pruneText).font(TypeScale.small).foregroundStyle(Palette.ink2)
                Spacer()
                if let message { StatusLabel(text: message, tone: .ok) }
            }
            .padding(.horizontal, Space.xl).padding(.vertical, Space.s + 2)
            .hairlineBelow()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(runs) { run in
                        runHeader(run)
                        if expanded.contains(run.id) {
                            ForEach(files[run.id] ?? []) { file in fileRow(file) }
                        }
                    }
                }
            }
        }
    }

    private var pruneText: String {
        guard let days = task.archive.pruneAfterDays else { return "Archives are kept until you remove them." }
        return "Archives older than \(days) \(days == 1 ? "day" : "days") are removed after each run."
    }

    private func runHeader(_ run: ArchiveRun) -> some View {
        Button {
            if expanded.contains(run.id) { expanded.remove(run.id) } else {
                expanded.insert(run.id)
                if files[run.id] == nil {
                    Task {
                        let list = await Task.detached { ArchiveBrowser.files(in: run) }.value
                        files[run.id] = list
                    }
                }
            }
        } label: {
            HStack(spacing: Space.m) {
                Glyph(expanded.contains(run.id) ? .chevronDown : .chevronRight, size: 11).foregroundStyle(Palette.ink2)
                Glyph(.archive, size: 14).foregroundStyle(Palette.ink2)
                Text(run.date.formatted(date: .abbreviated, time: .standard)).font(TypeScale.bodyMedium).foregroundStyle(Palette.ink)
                Text("from the \(run.side.title.lowercased())").font(TypeScale.small).foregroundStyle(Palette.ink2)
                Spacer()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([run.url]) }
                    .buttonStyle(.compactQuiet)
            }
            .padding(.horizontal, Space.xl)
            .frame(height: Space.rowHeight + 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hairlineBelow()
        .accessibilityLabel("Archive from \(run.date.formatted(date: .abbreviated, time: .standard)), \(run.side.title) side")
    }

    private func fileRow(_ file: ArchivedFile) -> some View {
        HStack(spacing: Space.m) {
            Text(file.relativePath).font(TypeScale.small).foregroundStyle(Palette.ink).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)).font(TypeScale.caption.monospacedDigit()).foregroundStyle(Palette.ink3)
            Button { restore(file) } label: { GlyphText(.restore, "Restore") }
                .buttonStyle(.compactSecondary)
                .help("Puts this version back where it was. The current version is archived first.")
            Button { NSWorkspace.shared.activateFileViewerSelecting([file.url]) } label: { Glyph(.finder, size: 13) }
                .buttonStyle(GlyphButtonStyle())
                .accessibilityLabel("Show \(file.relativePath) in Finder")
        }
        .padding(.leading, Space.xl + Space.xl + Space.s)
        .padding(.trailing, Space.xl)
        .frame(height: Space.rowHeight)
        .hairlineBelow()
        .accessibilityElement(children: .contain)
    }

    private func restore(_ file: ArchivedFile) {
        do {
            try ArchiveBrowser.restore(file, task: task)
            message = "Restored \(file.url.lastPathComponent)"
            files[file.run.id] = nil
            expanded.remove(file.run.id)
            Task { await load() }
        } catch {
            message = nil
            NSAlert(error: error).runModal()
        }
    }

    private func load() async {
        let task = task
        runs = await Task.detached(priority: .userInitiated) { ArchiveBrowser.runs(for: task) }.value
    }
}

struct EmptyNote: View {
    let glyph: GlyphName
    let title: String
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Glyph(glyph, size: 22).foregroundStyle(Palette.ink3)
            Text(title).font(TypeScale.heading).foregroundStyle(Palette.ink)
            Text(message).font(TypeScale.body).foregroundStyle(Palette.ink2)
                .frame(maxWidth: 480, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
        .padding(Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
