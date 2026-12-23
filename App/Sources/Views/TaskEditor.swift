import AppKit
import SwiftUI
import SynclineCore

/// Creating or changing a task: folders, mode, when it runs, which files, and how carefully.
struct TaskEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var task: SyncTask
    let isNew: Bool
    @State private var intervalOn: Bool
    @State private var intervalValue: Int
    @State private var intervalUnit: IntervalUnit
    @State private var pruneOn: Bool
    @State private var maxSizeOn: Bool
    @State private var minSizeOn: Bool

    enum IntervalUnit: String, Hashable { case minutes, hours }

    init(task: SyncTask, isNew: Bool) {
        _task = State(initialValue: task)
        self.isNew = isNew
        let minutes = task.triggers.intervalMinutes
        _intervalOn = State(initialValue: minutes != nil)
        let inHours = (minutes ?? 60) % 60 == 0
        _intervalUnit = State(initialValue: inHours ? .hours : .minutes)
        _intervalValue = State(initialValue: inHours ? (minutes ?? 60) / 60 : (minutes ?? 30))
        _pruneOn = State(initialValue: task.archive.pruneAfterDays != nil)
        _maxSizeOn = State(initialValue: task.filters.maximumSize != nil)
        _minSizeOn = State(initialValue: task.filters.minimumSize != nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(isNew ? "New Task" : "Edit Task").font(TypeScale.title).foregroundStyle(Palette.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
            }
            .padding(.horizontal, Space.xl).padding(.top, Space.xl).padding(.bottom, Space.m)
            .hairlineBelow()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    nameSection
                    foldersSection
                    modeSection
                    whenSection
                    filtersSection
                    carefulSection
                    archiveSection
                    notifySection
                }
                .padding(Space.xl)
            }
            footer
        }
        .frame(width: 640, height: 700)
        .background(Palette.ground)
        .toggleStyle(.syncline)
    }

    // MARK: Sections

    private var nameSection: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("Name").font(TypeScale.label).foregroundStyle(Palette.ink)
            TextField("Photos to Backup Disk", text: $task.name)
                .synclineField()
                .accessibilityLabel("Task name")
        }
    }

    private var foldersSection: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            SectionHeading(title: "Folders", detail: "Pick a folder on this Mac, an external disk or a network share for each side.")
            HStack(alignment: .top, spacing: Space.m) {
                FolderPicker(side: .left, endpoint: $task.left)
                FolderPicker(side: .right, endpoint: $task.right)
            }
            if let problem = folderProblem {
                StatusLabel(text: problem, tone: .problem)
            }
        }
    }

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            SectionHeading(title: "Mode")
            Segmented(options: SyncMode.allCases.map { ($0, $0.title) }, selection: $task.mode, label: "Mode")
                .frame(maxWidth: 360)
            Text(task.mode.summary).font(TypeScale.small).foregroundStyle(Palette.ink2)
            if task.mode == .twoWay {
                VStack(alignment: .leading, spacing: Space.s) {
                    Text("When a file changed on both sides, scheduled runs…").font(TypeScale.label).foregroundStyle(Palette.ink)
                    Segmented(options: ConflictPolicy.allCases.map { ($0, $0.title) }, selection: $task.conflictPolicy, label: "Conflicts")
                        .frame(maxWidth: 460)
                    Text("Keep both renames the right copy, for example “Report (right copy 2026-11-13).pages”. The first two-way run never deletes anything.")
                        .font(TypeScale.caption).foregroundStyle(Palette.ink3).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, Space.xs)
            }
        }
    }

    private var whenSection: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            SectionHeading(title: "When it runs", detail: "You can always run it yourself. Scheduled runs work with the window closed.")
            Toggle("On a regular interval", isOn: $intervalOn)
            if intervalOn {
                HStack(spacing: Space.m) {
                    NumberStepper(label: "Interval", value: $intervalValue, range: 1...(intervalUnit == .hours ? 24 : 59), unit: "")
                    Segmented(options: [(IntervalUnit.minutes, "Minutes"), (.hours, "Hours")], selection: $intervalUnit, label: "Interval unit")
                        .frame(width: 200)
                }
                .padding(.leading, Space.l)
            }
            Toggle("At a time of day", isOn: Binding(
                get: { !task.triggers.dailyTimes.isEmpty },
                set: { task.triggers.dailyTimes = $0 ? [TimeOfDay(hour: 21, minute: 0)] : [] }))
            if !task.triggers.dailyTimes.isEmpty {
                VStack(alignment: .leading, spacing: Space.s) {
                    ForEach(task.triggers.dailyTimes.indices, id: \.self) { index in
                        HStack(spacing: Space.s) {
                            NumberStepper(label: "Hour", value: Binding(
                                get: { task.triggers.dailyTimes[index].hour },
                                set: { task.triggers.dailyTimes[index].hour = $0 }), range: 0...23, unit: "h")
                            NumberStepper(label: "Minute", value: Binding(
                                get: { task.triggers.dailyTimes[index].minute },
                                set: { task.triggers.dailyTimes[index].minute = $0 }), range: 0...55, step: 5, unit: "min")
                            if task.triggers.dailyTimes.count > 1 {
                                Button { task.triggers.dailyTimes.remove(at: index) } label: { Glyph(.cross, size: 11) }
                                    .buttonStyle(GlyphButtonStyle())
                                    .accessibilityLabel("Remove this time")
                            }
                        }
                    }
                    Button { task.triggers.dailyTimes.append(TimeOfDay(hour: 12, minute: 0)) } label: { GlyphText(.plus, "Add a Time") }
                        .buttonStyle(.compactSecondary)
                }
                .padding(.leading, Space.l)
            }
            Toggle("When the disk is connected", isOn: $task.triggers.onVolumeConnect)
                .disabled(!hasExternalSide)
            if !hasExternalSide {
                Text("Both folders are on this Mac's own disk.").font(TypeScale.caption).foregroundStyle(Palette.ink3).padding(.leading, Space.l)
            }
            Toggle("When files change", isOn: $task.triggers.onFileChange)
            if task.triggers.onFileChange {
                HStack(spacing: Space.m) {
                    Text("Wait until nothing has changed for").font(TypeScale.small).foregroundStyle(Palette.ink2)
                    NumberStepper(label: "Settle delay", value: $task.triggers.settleSeconds, range: 5...600, step: 5, unit: "s")
                }
                .padding(.leading, Space.l)
            }
            Toggle("Ask me before scheduled runs", isOn: $task.triggers.askBeforeScheduledRuns)
            Text("Scheduled runs then prepare the preview and wait for your OK.")
                .font(TypeScale.caption).foregroundStyle(Palette.ink3)
        }
    }

    private var filtersSection: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            SectionHeading(title: "Which files", detail: "Patterns match names, for example *.tmp or Cache*. Separate several with commas.")
            labeledField("Only names like", text: listBinding(\.filters.includeNames), prompt: "Everything")
            labeledField("Leave out names like", text: listBinding(\.filters.excludeNames), prompt: ".DS_Store, *.tmp")
            labeledField("Leave out folders", text: listBinding(\.filters.excludeFolders), prompt: "node_modules, Caches")
            HStack(spacing: Space.m) {
                labeledField("Extensions", text: listBinding(\.filters.extensions), prompt: "jpg, png")
                Segmented(options: [(true, "Only these"), (false, "All but these")], selection: $task.filters.extensionsAreIncluded, label: "Extension rule")
                    .frame(width: 220)
                    .padding(.top, 18)
            }
            HStack(spacing: Space.xl) {
                VStack(alignment: .leading, spacing: Space.s) {
                    Toggle("Smaller than", isOn: $maxSizeOn).fixedSize()
                    if maxSizeOn {
                        NumberStepper(label: "Largest size", value: megabytes(\.filters.maximumSize, default: 1024), range: 1...1_000_000, unit: "MB")
                    }
                }
                VStack(alignment: .leading, spacing: Space.s) {
                    Toggle("Larger than", isOn: $minSizeOn).fixedSize()
                    if minSizeOn {
                        NumberStepper(label: "Smallest size", value: megabytes(\.filters.minimumSize, default: 1), range: 1...1_000_000, unit: "MB")
                    }
                }
            }
            Toggle("Include hidden files", isOn: $task.filters.includeHidden)
        }
    }

    private var carefulSection: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            SectionHeading(title: "Checks")
            Toggle("Verify each copy by reading it back", isOn: $task.comparison.verifyAfterCopy)
            Toggle("Compare contents, not just size and date", isOn: $task.comparison.fullChecksum)
            Text("Reads every file of the same size on both sides. Slower, and finds changes that kept the same date.")
                .font(TypeScale.caption).foregroundStyle(Palette.ink3)
            HStack(spacing: Space.m) {
                Text("Stop and ask if a run would delete or replace more than").font(TypeScale.small).foregroundStyle(Palette.ink)
                NumberStepper(label: "Mass-change limit", value: Binding(
                    get: { Int((task.safety.massChangeThreshold * 100).rounded()) },
                    set: { task.safety.massChangeThreshold = Double($0) / 100 }), range: 5...100, step: 5, unit: "%")
            }
            Toggle("Download cloud files that aren't on this Mac", isOn: $task.downloadPlaceholders)
            Text("Off: iCloud Drive and other cloud files that are only online are skipped with a note.")
                .font(TypeScale.caption).foregroundStyle(Palette.ink3)
        }
    }

    private var archiveSection: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            SectionHeading(title: "Replaced and deleted files", detail: "Nothing is deleted outright.")
            Segmented(options: [(ArchiveDestination.archiveFolder, "Archive folder"), (.trash, "Trash")], selection: $task.archive.destination, label: "Where replaced files go")
                .frame(maxWidth: 320)
            if task.archive.destination == .archiveFolder {
                Text("Kept in a dated folder beside the folder they came from, such as “\(sampleArchiveName)”.")
                    .font(TypeScale.caption).foregroundStyle(Palette.ink3).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Space.m) {
                    Toggle("Remove archives older than", isOn: $pruneOn).fixedSize()
                    if pruneOn {
                        NumberStepper(label: "Archive age", value: Binding(
                            get: { task.archive.pruneAfterDays ?? 30 },
                            set: { task.archive.pruneAfterDays = $0 }), range: 1...3650, unit: "days")
                    }
                }
            }
        }
    }

    private var notifySection: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            SectionHeading(title: "Notifications")
            Toggle("When a run fails or a disk isn't there", isOn: $task.notify.onFailure)
            Toggle("When a scheduled run finishes", isOn: $task.notify.onSuccess)
            if task.notify.onFailure || task.notify.onSuccess, model.notifier.authorization == .notDetermined {
                Text("Syncline will ask macOS for permission to notify you when you save.")
                    .font(TypeScale.caption).foregroundStyle(Palette.ink3)
            } else if task.notify.onFailure || task.notify.onSuccess, model.notifier.authorization == .denied {
                HStack {
                    StatusLabel(text: "Notifications are off for Syncline in System Settings", tone: .warning)
                    Button("Open Notifications") { Permissions.openNotifications() }.buttonStyle(.compactSecondary)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: Space.s) {
            if let problem = saveProblem {
                Text(problem).font(TypeScale.small).foregroundStyle(Palette.ink2)
            }
            Spacer()
            Button("Cancel") { dismiss() }
                .buttonStyle(.secondary)
                .keyboardShortcut(.cancelAction)
            Button(isNew ? "Create Task" : "Save") { save() }
                .buttonStyle(.primary)
                .keyboardShortcut(.defaultAction)
                .disabled(saveProblem != nil)
        }
        .padding(.horizontal, Space.xl).padding(.vertical, Space.m)
        .hairlineAbove()
    }

    // MARK: Helpers

    private var hasExternalSide: Bool {
        [task.left, task.right].contains { ($0.volumePath ?? "/") != "/" }
    }

    private var sampleArchiveName: String {
        let name = (task.mode == .twoWay ? task.left : task.right).displayName
        return (name.isEmpty ? "Folder" : name) + ReservedNames.archiveSuffix
    }

    private var folderProblem: String? {
        let left = task.left.path, right = task.right.path
        guard !left.isEmpty, !right.isEmpty else { return nil }
        if left == right { return "Pick two different folders." }
        if right.hasPrefix(left + "/") || left.hasPrefix(right + "/") { return "One folder can't be inside the other." }
        return nil
    }

    private var saveProblem: String? {
        if task.left.path.isEmpty || task.right.path.isEmpty { return "Pick both folders." }
        if let folderProblem { return folderProblem }
        return nil
    }

    private func save() {
        var task = task
        task.triggers.intervalMinutes = intervalOn ? intervalValue * (intervalUnit == .hours ? 60 : 1) : nil
        if !pruneOn { task.archive.pruneAfterDays = nil } else if task.archive.pruneAfterDays == nil { task.archive.pruneAfterDays = 30 }
        if !maxSizeOn { task.filters.maximumSize = nil } else if task.filters.maximumSize == nil { task.filters.maximumSize = 1024 * 1_048_576 }
        if !minSizeOn { task.filters.minimumSize = nil } else if task.filters.minimumSize == nil { task.filters.minimumSize = 1_048_576 }
        if !hasExternalSide { task.triggers.onVolumeConnect = false }
        if task.name.trimmingCharacters(in: .whitespaces).isEmpty {
            task.name = "\(task.left.displayName) and \(task.right.displayName)"
        }
        model.commit(task, isNew: isNew)
        dismiss()
    }

    private func labeledField(_ label: String, text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(label).font(TypeScale.label).foregroundStyle(Palette.ink)
            TextField(prompt, text: text).synclineField().accessibilityLabel(label)
        }
    }

    private func listBinding(_ keyPath: WritableKeyPath<SyncTask, [String]>) -> Binding<String> {
        Binding(
            get: { task[keyPath: keyPath].joined(separator: ", ") },
            set: { task[keyPath: keyPath] = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        )
    }

    private func megabytes(_ keyPath: WritableKeyPath<SyncTask, Int64?>, default value: Int) -> Binding<Int> {
        Binding(
            get: { Int((task[keyPath: keyPath] ?? Int64(value) * 1_048_576) / 1_048_576) },
            set: { task[keyPath: keyPath] = Int64($0) * 1_048_576 }
        )
    }
}

/// One side's folder: what's chosen, where it lives, and a button to choose. Explains Full Disk Access
/// only when the chosen folder needs it.
struct FolderPicker: View {
    let side: Side
    @Binding var endpoint: FolderEndpoint
    @State private var availability: Availability?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(side.title).font(TypeScale.label).foregroundStyle(Palette.ink)
            VStack(alignment: .leading, spacing: Space.xs) {
                if endpoint.path.isEmpty {
                    Text("No folder yet").font(TypeScale.body).foregroundStyle(Palette.ink3)
                } else {
                    Text(endpoint.displayName).font(TypeScale.bodyMedium).foregroundStyle(Palette.ink).lineLimit(1)
                    Text(endpoint.path).font(TypeScale.caption).foregroundStyle(Palette.ink2).lineLimit(2).truncationMode(.middle)
                    if let volume = endpoint.volumeName {
                        Text("On \(volume)\(endpoint.isNetwork ? ", a network share" : endpoint.isRemovable ? ", an external disk" : "")")
                            .font(TypeScale.caption).foregroundStyle(Palette.ink3)
                    }
                }
                Button(endpoint.path.isEmpty ? "Choose Folder…" : "Change…") { choose() }
                    .buttonStyle(.compactSecondary)
                    .padding(.top, Space.xs)
                    .accessibilityLabel("Choose the \(side.title.lowercased()) folder")
                if availability == .permissionDenied {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        StatusLabel(text: "Needs Full Disk Access", tone: .warning)
                        Text("macOS protects this folder. Syncline can read it only with Full Disk Access.")
                            .font(TypeScale.caption).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
                        Button("Open Full Disk Access") { Permissions.openFullDiskAccess() }.buttonStyle(.compactSecondary)
                    }
                    .padding(.top, Space.xs)
                }
            }
            .padding(Space.m)
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
            .panelBackground()
        }
        .frame(maxWidth: .infinity)
        .onAppear { check() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in check() }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return false }
            endpoint = VolumeCheck.endpoint(for: url)
            check()
            return true
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the \(side.title.lowercased()) folder"
        if !endpoint.path.isEmpty { panel.directoryURL = endpoint.url }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        endpoint = VolumeCheck.endpoint(for: url)
        check()
    }

    private func check() {
        guard !endpoint.path.isEmpty else { availability = nil; return }
        availability = VolumeCheck.check(endpoint)
    }
}

enum Permissions {
    static func openFullDiskAccess() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")!)
    }

    static func openNotifications() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
    }
}
