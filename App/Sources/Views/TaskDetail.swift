import SwiftUI
import SynclineCore

struct TaskDetail: View {
    @Environment(AppModel.self) private var model
    let task: SyncTask
    @Bindable var session: TaskSession
    @State private var height: CGFloat = 800

    private var compact: Bool { height < 660 }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, Space.xl)
                .padding(.top, Space.xxl + Space.s)
                .padding(.bottom, compact ? Space.m : Space.l)
            StrataView(model: session.strata, leftTitle: task.left.displayName, rightTitle: task.right.displayName,
                       placeholder: placeholder, compact: compact)
                .padding(.horizontal, Space.xl)
                .padding(.bottom, compact ? Space.s : Space.l)
            tabBar
            Group {
                switch session.tab {
                case .changes: ChangesPane(task: task, session: session)
                case .history: HistoryPane(task: task)
                case .archive: ArchivePane(task: task)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay { guardOverlay }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
    }

    private var placeholder: String {
        if case .unavailable = session.phase,
           let side = Side.allCases.first(where: { model.availability[task.id]?[$0]?.isAvailable == false }),
           let state = model.availability[task.id]?[side] {
            return "\(side.title): \(state.shortTitle.lowercased())"
        }
        return session.phase.isBusy ? "Reading folders…" : "Preview to see how the two folders compare."
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(alignment: .center, spacing: Space.m) {
                Text(task.name.isEmpty ? "Untitled task" : task.name)
                    .font(TypeScale.title).foregroundStyle(Palette.ink).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                ModeTag(mode: task.mode)
                Spacer(minLength: Space.m)
                Button { model.edit(task.id) } label: { GlyphText(.edit, "Edit") }
                    .buttonStyle(.secondary)
                    .disabled(session.phase.isBusy)
                    .help("Edit Task (⌘E)")
                actionButtons
            }
            HStack(alignment: .top, spacing: Space.s) {
                FolderPlate(side: .left, endpoint: task.left, availability: model.availability[task.id]?[.left])
                Glyph(task.mode == .twoWay ? .arrowBoth : .arrowRight, size: 16)
                    .foregroundStyle(Palette.ink2)
                    .padding(.top, Space.m)
                    .accessibilityLabel(task.mode == .twoWay ? "both ways" : "left to right")
                FolderPlate(side: .right, endpoint: task.right, availability: model.availability[task.id]?[.right])
            }
            HStack(spacing: Space.l) {
                HStack(spacing: Space.xs) {
                    Glyph(.clock, size: 12)
                    Text(Schedule.describe(task.triggers))
                }
                .font(TypeScale.small).foregroundStyle(Palette.ink2)
                .accessibilityElement(children: .combine)
                if let status = model.statuses[task.id], let last = status.lastRun, let outcome = status.lastOutcome {
                    Text("Last run \(last.formatted(.relative(presentation: .named))): \(outcome.title)")
                        .font(TypeScale.small).foregroundStyle(Palette.ink2)
                }
                Spacer()
            }
        }
    }

    @ViewBuilder private var actionButtons: some View {
        switch session.phase {
        case .preview:
            Button("Cancel") { model.cancel(task.id) }
                .buttonStyle(.secondary)
            Button { model.run(task.id) } label: { GlyphText(.play, "Sync") }
                .buttonStyle(.primary)
                .disabled(session.counts.total == 0)
                .help("Sync Now (⌘↩)")
        case .checking, .scanning, .comparing, .syncing:
            Button { model.cancel(task.id) } label: { GlyphText(.stop, "Stop") }
                .buttonStyle(.secondary)
                .help("Stop (⌘.)")
        default:
            Button { model.preview(task.id) } label: { GlyphText(.eye, "Preview") }
                .buttonStyle(.primary)
                .help("Preview Changes (⌘R)")
        }
    }

    // MARK: Tabs

    private var tabBar: some View {
        HStack(spacing: Space.l) {
            ForEach(DetailTab.allCases) { tab in
                Button { session.tab = tab } label: {
                    VStack(spacing: Space.xs + 2) {
                        Text(tab.title).font(session.tab == tab ? TypeScale.bodyMedium : TypeScale.body)
                            .foregroundStyle(session.tab == tab ? Palette.ink : Palette.ink2)
                        Rectangle().fill(session.tab == tab ? Palette.primary : .clear).frame(height: 2)
                    }
                    .fixedSize()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(session.tab == tab ? .isSelected : [])
            }
            Spacer()
        }
        .padding(.horizontal, Space.xl)
        .hairlineBelow()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sections")
    }

    // MARK: Mass-change guard

    @ViewBuilder private var guardOverlay: some View {
        if let report = session.guardReport {
            ZStack {
                Palette.scrim.ignoresSafeArea()
                DecisionCard(title: "That's a lot of change",
                             message: report.message + " Syncline stops before any run that deletes or replaces more than \(Int(report.threshold * 100))% of a folder's files. Check the changes, or sync anyway: everything replaced or deleted goes to the \(task.archive.destination == .trash ? "Trash" : "archive").") {
                    Button("Review Changes") { session.guardReport = nil; session.filter = .delete }
                        .buttonStyle(.secondary)
                        .keyboardShortcut(.cancelAction)
                    Button("Sync Anyway") { model.run(task.id, confirmed: true) }
                        .buttonStyle(.destructive)
                }
            }
        }
    }
}

/// One end of a task: side, folder name, where it is, and whether it's there.
struct FolderPlate: View {
    let side: Side
    let endpoint: FolderEndpoint
    let availability: Availability?

    var body: some View {
        HStack(alignment: .top, spacing: Space.s) {
            Glyph(endpoint.isNetwork ? .network : (endpoint.volumePath == "/" || endpoint.volumePath == nil ? .folder : .disk), size: 16)
                .foregroundStyle(Palette.ink2)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Space.xs) {
                    Text(side.title).font(TypeScale.caption).foregroundStyle(Palette.ink3)
                    if let volume = endpoint.volumeName, endpoint.volumePath != "/" {
                        Text("· \(volume)").font(TypeScale.caption).foregroundStyle(Palette.ink3).lineLimit(1)
                    }
                }
                Text(endpoint.displayName).font(TypeScale.bodyMedium).foregroundStyle(Palette.ink).lineLimit(1)
                Text(abbreviated(endpoint.path)).font(TypeScale.caption).foregroundStyle(Palette.ink2)
                    .lineLimit(1).truncationMode(.middle)
                if let availability, !availability.isAvailable {
                    StatusLabel(text: availability.shortTitle, tone: .problem).padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelBackground()
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([endpoint.url]) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(side.title) folder")
    }

    private func abbreviated(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}
