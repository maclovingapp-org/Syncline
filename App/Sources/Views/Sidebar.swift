import SwiftUI
import SynclineCore

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Tasks").font(TypeScale.heading).foregroundStyle(Palette.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { model.newTask() } label: { Glyph(.plus, size: 14) }
                    .buttonStyle(GlyphButtonStyle())
                    .accessibilityLabel("New Task")
                    .help("New Task (⌘N)")
            }
            .padding(.horizontal, Space.l)
            .padding(.top, 40)
            .padding(.bottom, Space.s)

            ScrollView {
                LazyVStack(spacing: Space.xxs) {
                    ForEach(model.tasks) { task in
                        TaskRow(task: task, isSelected: model.selection == task.id, showsFocus: focused)
                            .onTapGesture { model.selection = task.id }
                            .contextMenu { rowMenu(task) }
                    }
                }
                .padding(.horizontal, Space.s)
                .padding(.bottom, Space.l)
            }
            .scrollIndicators(.automatic)
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onMoveCommand { direction in
                guard !model.tasks.isEmpty else { return }
                let index = model.tasks.firstIndex { $0.id == model.selection } ?? 0
                switch direction {
                case .up: model.selection = model.tasks[max(0, index - 1)].id
                case .down: model.selection = model.tasks[min(model.tasks.count - 1, index + 1)].id
                default: break
                }
            }
            .accessibilityLabel("Tasks")

            AgentFooter()
        }
        .background(Palette.sidebar)
    }

    @ViewBuilder private func rowMenu(_ task: SyncTask) -> some View {
        Button("Preview Changes") { model.selection = task.id; model.preview(task.id) }
        Button("Edit Task…") { model.edit(task.id) }
        Button("Duplicate Task") { model.duplicate(task.id) }
        if task.triggers.isAutomatic {
            Button(task.triggers.paused ? "Resume Schedule" : "Pause Schedule") { model.togglePause(task.id) }
        }
        Divider()
        Button("Show Left Folder in Finder") { NSWorkspace.shared.activateFileViewerSelecting([task.left.url]) }
        Button("Show Right Folder in Finder") { NSWorkspace.shared.activateFileViewerSelecting([task.right.url]) }
        Divider()
        Button("Delete Task…") { model.confirmDelete = task }
    }
}

struct TaskRow: View {
    @Environment(AppModel.self) private var model
    let task: SyncTask
    let isSelected: Bool
    var showsFocus = false
    @State private var hovering = false

    var body: some View {
        let state = TaskState.describe(task, model: model)
        HStack(alignment: .top, spacing: Space.m) {
            MiniStrata(tone: state.tone)
                .padding(.top, 3)
            VStack(alignment: .leading, spacing: 2) {
                Text(task.name.isEmpty ? "Untitled task" : task.name)
                    .font(TypeScale.bodyMedium).foregroundStyle(Palette.ink).lineLimit(1)
                Text(state.text).font(TypeScale.small).foregroundStyle(Palette.ink2).lineLimit(1)
                Text("\(task.mode.title) · \(Schedule.describe(task.triggers))")
                    .font(TypeScale.caption).foregroundStyle(Palette.ink3).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.s + 2)
        .padding(.vertical, Space.s)
        .background(isSelected ? Palette.selectedRow : (hovering ? Palette.hoverRow : .clear), in: RoundedRectangle(cornerRadius: Radius.control))
        .overlay(alignment: .leading) {
            // The selected task's bar turns ochre while the list has keyboard focus.
            if isSelected { Rectangle().fill(showsFocus ? Palette.focus : Palette.primary).frame(width: 3).padding(.vertical, Space.s) }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(task.name), \(task.mode.title)")
        .accessibilityValue(state.text)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.selection = task.id }
    }
}

/// Three little strata showing a task's state: aligned when in step, offset when something needs attention.
struct MiniStrata: View {
    let tone: StatusLabel.Tone

    var body: some View {
        let offset: CGFloat = tone == .ok || tone == .neutral ? 0 : 2
        HStack(spacing: 2) {
            VStack(spacing: 1.5) { layers }
            VStack(spacing: 1.5) { layers }.offset(y: offset)
        }
        .frame(width: 22, height: 16)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var layers: some View {
        Rectangle().fill(Band.copy.fill).frame(height: 4)
        Rectangle().fill(tone == .problem ? Band.conflict.fill : (tone == .warning ? Band.replace.fill : Band.same.edge)).frame(height: 3)
        Rectangle().fill(Band.delete.fill).frame(height: 4)
    }
}

/// A task's state in a few words, with a tone, for the sidebar and the menu bar.
enum TaskState {
    @MainActor
    static func describe(_ task: SyncTask, model: AppModel) -> (text: String, tone: StatusLabel.Tone) {
        let session = model.session(task.id)
        switch session.phase {
        case .checking, .scanning, .comparing: return ("Reading folders…", .busy)
        case .syncing: return ("Syncing…", .busy)
        case .preview:
            let total = session.counts.total
            return (total == 0 ? "Already in step" : "\(total) \(total == 1 ? "change" : "changes") to review", total == 0 ? .ok : .warning)
        default: break
        }
        if let availability = model.availability[task.id],
           let problem = Side.allCases.first(where: { availability[$0]?.isAvailable == false }) {
            return ("\(problem.title): \(availability[problem]!.shortTitle)", .neutral)
        }
        let status = model.statuses[task.id] ?? TaskStatus()
        if status.phase != .idle { return ("Syncing in the background…", .busy) }
        if status.waitingForReview { return ("Waiting for your review", .warning) }
        guard let outcome = status.lastOutcome, let last = status.lastRun else { return ("Not synced yet", .neutral) }
        let when = last.formatted(.relative(presentation: .named))
        switch outcome {
        case .success, .upToDate: return ("In step · \(when)", .ok)
        case .partial: return ("Synced with problems · \(when)", .warning)
        case .failed: return ("Failed · \(when)", .problem)
        case .notAvailable: return ("Not available · \(when)", .neutral)
        case .needsConfirmation: return ("Stopped for your OK", .warning)
        case .waitingForReview: return ("Waiting for your review", .warning)
        case .cancelled: return ("Stopped · \(when)", .neutral)
        }
    }
}

struct AgentFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let agent = model.agent
        VStack(alignment: .leading, spacing: Space.xs) {
            if LaunchOptions.renderFolder != nil {
                // Listing screenshots: the footer as it reads when the sample tasks' schedules are on.
                StatusLabel(text: "Schedules run in the background", tone: .ok, lines: 2)
            } else if model.isSampleMode {
                StatusLabel(text: "Sample folders: no background runs", tone: .neutral, lines: 2)
            } else {
                StatusLabel(text: agent.summary, tone: agent.status == .enabled ? .ok : (agent.status == .requiresApproval ? .warning : .neutral), lines: 2)
                if agent.status == .requiresApproval {
                    Button("Open Login Items…") { agent.openLoginItems() }
                        .buttonStyle(.compactSecondary)
                }
            }
        }
        .padding(Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hairlineAbove()
    }
}
