import ServiceManagement
import SwiftUI
import SynclineCore

/// Settings, in Syncline's look.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("showMenuBarItem") private var showMenuBarItem = true
    @AppStorage("textSize") private var textSize = TextSize.standard.rawValue
    @State private var tab: Tab = .general
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var fullDiskAccess = Permissions.hasFullDiskAccess()

    enum Tab: String, CaseIterable, Identifiable {
        case general, background, permissions
        var id: String { rawValue }
        var title: String {
            switch self {
            case .general: "General"
            case .background: "Background"
            case .permissions: "Permissions"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Segmented(options: Tab.allCases.map { ($0, $0.title) }, selection: $tab, label: "Settings section")
                .frame(width: 360)
                .padding(.top, Space.l)
                .padding(.bottom, Space.m)
            Rectangle().fill(Palette.hairline).frame(height: 1)
            VStack(alignment: .leading, spacing: Space.l) {
                switch tab {
                case .general: general
                case .background: background
                case .permissions: permissions
                }
            }
            .toggleStyle(.syncline)
            .padding(Space.xl)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .background(Palette.ground)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            fullDiskAccess = Permissions.hasFullDiskAccess()
            model.notifier.refresh()
            model.agent.refresh()
        }
    }

    @ViewBuilder private var general: some View {
        Toggle("Show Syncline in the menu bar", isOn: $showMenuBarItem)
        Text("With it on, Syncline stays in the menu bar when you close the window.")
            .font(TypeScale.caption).foregroundStyle(Palette.ink3)
        Toggle("Open Syncline at login", isOn: Binding(get: { openAtLogin }, set: { setOpenAtLogin($0) }))
        if let loginError { StatusLabel(text: loginError, tone: .problem) }
        Text("Schedules don't need this: they run in the background either way.")
            .font(TypeScale.caption).foregroundStyle(Palette.ink3)
        VStack(alignment: .leading, spacing: Space.s) {
            Text("Text size").font(TypeScale.label).foregroundStyle(Palette.ink)
            Segmented(options: TextSize.allCases.map { ($0.rawValue, $0.title) }, selection: $textSize, label: "Text size")
                .frame(width: 300)
        }
        Button("Show Welcome Again") { Onboarding.show(model: model) }
            .buttonStyle(.secondary)
    }

    @ViewBuilder private var background: some View {
        SectionHeading(title: "Background runs",
                       detail: "A small background agent runs tasks on their schedule, when a disk connects or when files change, even with the window closed. It's added when a task needs it and removed when none does.")
        StatusLabel(text: model.isSampleMode ? "Off while showing sample folders" : model.agent.summary,
                    tone: model.agent.status == .enabled ? .ok : (model.agent.status == .requiresApproval ? .warning : .neutral))
        if let error = model.agent.lastError { StatusLabel(text: error, tone: .problem) }
        Button("Open Login Items…") { model.agent.openLoginItems() }
            .buttonStyle(.secondary)
        let automatic = model.tasks.filter { $0.triggers.isAutomatic }
        if !automatic.isEmpty {
            VStack(alignment: .leading, spacing: Space.xs) {
                ForEach(automatic) { task in
                    HStack {
                        Text(task.name).font(TypeScale.body).foregroundStyle(Palette.ink)
                        Spacer()
                        Text(Schedule.describe(task.triggers)).font(TypeScale.small).foregroundStyle(Palette.ink2)
                    }
                }
            }
            .padding(Space.m)
            .panelBackground()
        }
    }

    @ViewBuilder private var permissions: some View {
        SectionHeading(title: "Notifications", detail: "Used to tell you when a scheduled run fails, a disk isn't there, or a run waits for your OK.")
        HStack {
            StatusLabel(text: notificationText, tone: model.notifier.authorization == .authorized ? .ok : .neutral)
            Spacer()
            Button("Open Notifications") { Permissions.openNotifications() }.buttonStyle(.compactSecondary)
        }
        Rectangle().fill(Palette.hairline).frame(height: 1)
        SectionHeading(title: "Full Disk Access",
                       detail: "Only needed when a task uses a folder macOS protects, such as Mail or Messages data. Ordinary folders and disks don't need it.")
        HStack {
            StatusLabel(text: fullDiskAccess ? "Allowed" : "Not allowed", tone: fullDiskAccess ? .ok : .neutral)
            Spacer()
            Button("Open Full Disk Access") { Permissions.openFullDiskAccess() }.buttonStyle(.compactSecondary)
        }
    }

    private var notificationText: String {
        switch model.notifier.authorization {
        case .authorized, .provisional: "Allowed"
        case .denied: "Turned off in System Settings"
        default: "Not asked yet"
        }
    }

    private func setOpenAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "Couldn't change it: \(error.localizedDescription)"
        }
        openAtLogin = SMAppService.mainApp.status == .enabled
    }
}

extension Permissions {
    /// macOS has no API for Full Disk Access; reading a protected folder tells.
    static func hasFullDiskAccess() -> Bool {
        let probe = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Safari")
        guard FileManager.default.fileExists(atPath: probe.path) else {
            let tcc = URL(fileURLWithPath: "/Library/Application Support/com.apple.TCC/TCC.db")
            return FileManager.default.isReadableFile(atPath: tcc.path)
        }
        return (try? FileManager.default.contentsOfDirectory(atPath: probe.path)) != nil
    }
}

/// The menu bar item's panel: each task's state, and a way to review it.
struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Syncline").font(TypeScale.heading).foregroundStyle(Palette.ink)
                Spacer()
                Text(model.agent.status == .enabled ? "Schedules on" : "").font(TypeScale.caption).foregroundStyle(Palette.ink3)
            }
            .padding(.horizontal, Space.l).padding(.top, Space.m).padding(.bottom, Space.s)
            .hairlineBelow()
            if model.tasks.isEmpty {
                Text("No tasks yet.").font(TypeScale.body).foregroundStyle(Palette.ink2).padding(Space.l)
            } else {
                VStack(spacing: 0) {
                    ForEach(model.tasks) { task in
                        let state = TaskState.describe(task, model: model)
                        Button { open(task.id, preview: false) } label: {
                            HStack(spacing: Space.m) {
                                MiniStrata(tone: state.tone)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(task.name).font(TypeScale.bodyMedium).foregroundStyle(Palette.ink).lineLimit(1)
                                    Text(state.text).font(TypeScale.caption).foregroundStyle(Palette.ink2).lineLimit(1)
                                }
                                Spacer()
                                Button("Review") { open(task.id, preview: true) }
                                    .buttonStyle(.compactSecondary)
                                    .accessibilityLabel("Review and sync \(task.name)")
                            }
                            .padding(.horizontal, Space.l).padding(.vertical, Space.s)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            HStack {
                Button("Open Syncline") { open(nil, preview: false) }.buttonStyle(.compactQuiet)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.compactQuiet)
            }
            .padding(.horizontal, Space.s).padding(.vertical, Space.s)
            .hairlineAbove()
        }
        .frame(width: 340)
        .background(Palette.ground)
    }

    private func open(_ id: UUID?, preview: Bool) {
        if let id { model.selection = id }
        openWindow(id: "main")
        NSApp.activate()
        if preview, let id { model.preview(id) }
    }
}
