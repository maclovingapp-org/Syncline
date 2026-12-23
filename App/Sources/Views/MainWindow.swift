import MaclovingKit
import SwiftUI
import SynclineCore

struct MainWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            Sidebar()
                .frame(width: Space.sidebarWidth)
            Rectangle().fill(Palette.hairline).frame(width: Space.hair)
            Group {
                if let task = model.selectedTask {
                    TaskDetail(task: task, session: model.session(task.id))
                        .id(task.id)
                } else {
                    NoTasksView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .groundBackground()
        }
        .overlay { overlays }
        .background(Palette.ground)
        .ignoresSafeArea(.container, edges: .top)
        .sheet(item: $model.editor) { request in
            TaskEditor(task: request.task, isNew: request.isNew)
                .environment(model)
        }
        .tint(Palette.focus)
    }

    @ViewBuilder private var overlays: some View {
        if let task = model.confirmDelete {
            ZStack {
                Palette.scrim.ignoresSafeArea().onTapGesture { model.confirmDelete = nil }
                DecisionCard(title: "Delete “\(task.name)”?",
                             message: "The task, its history and its memory of the last run are removed. Your folders, their files and the archives beside them stay exactly as they are.") {
                    Button("Cancel") { model.confirmDelete = nil }
                        .buttonStyle(.secondary)
                        .keyboardShortcut(.cancelAction)
                    Button("Delete Task") {
                        model.delete(task.id)
                        model.confirmDelete = nil
                    }
                    .buttonStyle(.destructive)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .transition(.opacity)
        }
    }
}

/// The first launch, before any task exists.
struct NoTasksView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Glyph(.strata, size: 40, weight: 2).foregroundStyle(Palette.ink3)
            Text("Keep two folders in step").font(TypeScale.display).foregroundStyle(Palette.ink)
            Text("A task pairs a folder on this Mac with another folder: on an external disk, a network share or this Mac. You see every change before it happens.")
                .font(TypeScale.body).foregroundStyle(Palette.ink2)
                .frame(maxWidth: 460, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: Space.s) {
                ModeLine(mode: .mirror)
                ModeLine(mode: .twoWay)
                ModeLine(mode: .backup)
            }
            .padding(.vertical, Space.s)
            Button { model.newTask() } label: { GlyphText(.plus, "New Task") }
                .buttonStyle(.primary)
            if let problem = model.storeProblem {
                StatusLabel(text: problem, tone: .problem)
            }
        }
        .padding(Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

struct ModeLine: View {
    let mode: SyncMode

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            ModeTag(mode: mode)
                .frame(width: 104, alignment: .leading)
            Text(mode.summary).font(TypeScale.small).foregroundStyle(Palette.ink2)
        }
    }
}

/// The mode as a small slab with its direction glyph.
struct ModeTag: View {
    let mode: SyncMode

    var body: some View {
        HStack(spacing: Space.xs) {
            Glyph(mode == .twoWay ? .arrowBoth : .arrowRight, size: 11)
            Text(mode.title).font(TypeScale.captionMedium)
        }
        .foregroundStyle(Palette.ink)
        .padding(.horizontal, Space.s - 2)
        .padding(.vertical, Space.xxs + 1)
        .background(Band.same.fill, in: RoundedRectangle(cornerRadius: Radius.small))
        .overlay(RoundedRectangle(cornerRadius: Radius.small).strokeBorder(Band.same.edge.opacity(0.6)))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Mode: \(mode.title)")
    }
}
