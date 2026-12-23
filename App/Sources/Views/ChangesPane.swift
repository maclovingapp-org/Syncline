import SwiftUI
import SynclineCore

struct ChangesPane: View {
    @Environment(AppModel.self) private var model
    let task: SyncTask
    @Bindable var session: TaskSession

    var body: some View {
        switch session.phase {
        case .idle:
            IdleChanges(task: task)
        case .checking, .scanning, .comparing:
            ReadingFolders(phase: session.phase)
        case .preview:
            if session.counts.total == 0 && (session.prepared?.plan.items.isEmpty ?? true) {
                InStep(task: task, session: session)
            } else {
                PreviewList(task: task, session: session)
            }
        case let .syncing(progress):
            VStack(spacing: 0) {
                SyncProgressBar(progress: progress)
                PreviewList(task: task, session: session, interactive: false)
            }
        case let .finished(record):
            RunResult(task: task, record: record, session: session)
        case let .failed(message):
            ProblemPane(title: "Couldn't read the folders", message: message, task: task)
        case let .unavailable(message):
            UnavailablePane(task: task, message: message)
        }
    }
}

// MARK: - States

struct IdleChanges: View {
    @Environment(AppModel.self) private var model
    let task: SyncTask

    var body: some View {
        let status = model.statuses[task.id]
        VStack(alignment: .leading, spacing: Space.m) {
            if status?.waitingForReview == true {
                StatusLabel(text: status?.message ?? "A scheduled run is waiting for your review.", tone: .warning)
            }
            Text("See every change before it happens")
                .font(TypeScale.heading).foregroundStyle(Palette.ink)
            Text("Preview reads both folders and lists each copy, replacement, deletion, move and conflict. Nothing changes until you choose Sync.")
                .font(TypeScale.body).foregroundStyle(Palette.ink2)
                .frame(maxWidth: 520, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Button { model.preview(task.id) } label: { GlyphText(.eye, "Preview Changes") }
                .buttonStyle(.primary)
                .padding(.top, Space.xs)
        }
        .padding(Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct ReadingFolders: View {
    let phase: TaskSession.Phase

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text(title).font(TypeScale.heading).foregroundStyle(Palette.ink)
            if case let .scanning(left, right) = phase {
                HStack(spacing: Space.xl) {
                    Fact(label: "Left", value: "\(left.formatted()) items")
                    Fact(label: "Right", value: "\(right.formatted()) items")
                }
            }
            StrataProgress(fraction: nil).frame(maxWidth: 360)
            Text("You can stop at any time with ⌘.").font(TypeScale.small).foregroundStyle(Palette.ink3)
        }
        .padding(Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        switch phase {
        case .checking: "Checking both disks…"
        case .comparing: "Comparing…"
        default: "Reading both folders…"
        }
    }
}

struct InStep: View {
    @Environment(AppModel.self) private var model
    let task: SyncTask
    let session: TaskSession

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.s) {
                Glyph(.check, size: 18).foregroundStyle(Palette.ok)
                Text("Already in step").font(TypeScale.heading).foregroundStyle(Palette.ink)
            }
            Text("Both folders match. There is nothing to copy, replace or delete.")
                .font(TypeScale.body).foregroundStyle(Palette.ink2)
            notes
            Button("Done") { model.cancel(task.id) }.buttonStyle(.secondary)
        }
        .padding(Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private var notes: some View {
        let notes = (session.prepared?.plan.notes.values.flatMap { $0 }) ?? []
        if !notes.isEmpty {
            StatusLabel(text: "\(notes.count) \(notes.count == 1 ? "file was" : "files were") left alone: \(notes[0].message.lowercased())", tone: .warning)
        }
    }
}

struct ProblemPane: View {
    @Environment(AppModel.self) private var model
    let title: String
    let message: String
    let task: SyncTask

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.s) {
                Glyph(.warning, size: 18).foregroundStyle(Palette.problem)
                Text(title).font(TypeScale.heading).foregroundStyle(Palette.ink)
            }
            Text(message).font(TypeScale.body).foregroundStyle(Palette.ink2)
                .frame(maxWidth: 560, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            Button("Try Again") { model.preview(task.id) }.buttonStyle(.secondary)
        }
        .padding(Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// A folder that isn't there: a disk not connected, a folder moved, or no permission to read it.
struct UnavailablePane: View {
    @Environment(AppModel.self) private var model
    let task: SyncTask
    let message: String

    var body: some View {
        let availability = model.availability[task.id] ?? [:]
        let needsFullDisk = availability.values.contains(.permissionDenied)
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.s) {
                Glyph(needsFullDisk ? .shield : .plug, size: 18).foregroundStyle(Palette.ink2)
                Text(needsFullDisk ? "Syncline can't read this folder yet" : "Not available").font(TypeScale.heading).foregroundStyle(Palette.ink)
            }
            Text(message).font(TypeScale.body).foregroundStyle(Palette.ink2)
                .frame(maxWidth: 560, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            if needsFullDisk {
                Text("macOS protects this folder. Allow Syncline under Privacy & Security › Full Disk Access, then try again.")
                    .font(TypeScale.small).foregroundStyle(Palette.ink2)
                    .frame(maxWidth: 560, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Open Full Disk Access") { Permissions.openFullDiskAccess() }.buttonStyle(.primary)
                    Button("Try Again") { model.preview(task.id) }.buttonStyle(.secondary)
                }
            } else {
                Text("Nothing was read or changed. A missing disk is never treated as an empty folder.")
                    .font(TypeScale.small).foregroundStyle(Palette.ink3)
                Button("Try Again") { model.preview(task.id) }.buttonStyle(.secondary)
            }
        }
        .padding(Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct SyncProgressBar: View {
    let progress: ExecutionProgress

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack {
                Text("Syncing \(progress.completedItems.formatted()) of \(progress.totalItems.formatted())")
                    .font(TypeScale.bodyMedium).foregroundStyle(Palette.ink)
                if progress.totalBytes > 0 {
                    Text("\(ByteCountFormatter.string(fromByteCount: progress.bytesCopied, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: progress.totalBytes, countStyle: .file))")
                        .font(TypeScale.small.monospacedDigit()).foregroundStyle(Palette.ink2)
                }
                Spacer()
                if let path = progress.currentPath {
                    Text(path).font(TypeScale.caption).foregroundStyle(Palette.ink3).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: 320, alignment: .trailing)
                }
            }
            StrataProgress(fraction: progress.fraction)
        }
        .padding(.horizontal, Space.xl)
        .padding(.vertical, Space.m)
        .hairlineBelow()
        .accessibilityElement(children: .combine)
    }
}

struct RunResult: View {
    @Environment(AppModel.self) private var model
    let task: SyncTask
    let record: RunRecord
    let session: TaskSession

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.m) {
                HStack(spacing: Space.s) {
                    Glyph(record.outcome.isProblem ? .warning : .check, size: 18)
                        .foregroundStyle(record.outcome.isProblem ? Palette.problem : Palette.ok)
                    Text(record.outcome.title).font(TypeScale.heading).foregroundStyle(Palette.ink)
                }
                Text(record.summary).font(TypeScale.body).foregroundStyle(Palette.ink2)
                    .frame(maxWidth: 560, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Space.xl) {
                    Fact(label: "Copied", value: "\(record.copied)")
                    Fact(label: "Replaced", value: "\(record.replaced)")
                    Fact(label: "Moved", value: "\(record.moved)")
                    Fact(label: "Removed", value: "\(record.deleted)")
                    Fact(label: "Data", value: ByteCountFormatter.string(fromByteCount: record.bytesCopied, countStyle: .file))
                }
                if !record.problems.isEmpty {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text("Notes").font(TypeScale.label).foregroundStyle(Palette.ink)
                        ForEach(record.problems.prefix(50), id: \.self) { problem in
                            Text(problem).font(TypeScale.small).foregroundStyle(Palette.ink2).textSelection(.enabled)
                        }
                        if record.problems.count > 50 {
                            Text("And \(record.problems.count - 50) more in History.").font(TypeScale.small).foregroundStyle(Palette.ink3)
                        }
                    }
                    .padding(Space.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .panelBackground()
                }
                HStack {
                    Button("Done") { model.dismissResult(task.id) }.buttonStyle(.secondary).keyboardShortcut(.cancelAction)
                    if !record.archiveFolders.isEmpty {
                        Button { session.tab = .archive } label: { GlyphText(.archive, "Show Archive") }.buttonStyle(.secondary)
                    }
                }
            }
            .padding(Space.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Preview list

struct PreviewList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    let task: SyncTask
    @Bindable var session: TaskSession
    var interactive = true
    @FocusState private var listFocused: Bool
    @State private var anchor: Int?

    var body: some View {
        VStack(spacing: 0) {
            if interactive { filterBar }
            notesBar
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(session.visibleItems) { item in
                            PlanRow(item: item, mode: task.mode, isSelected: session.selection.contains(item.id),
                                    interactive: interactive, apply: apply,
                                    resolve: { resolution, id in session.setResolution(resolution, for: [id]) })
                                .id(item.id)
                                .onTapGesture { select(item.id) }
                                .simultaneousGesture(TapGesture().modifiers(.command).onEnded { toggle(item.id) })
                                .simultaneousGesture(TapGesture().modifiers(.shift).onEnded { extend(to: item.id) })
                        }
                    }
                }
                .focusable(interactive)
                .focused($listFocused)
                .focusEffectDisabled()
                .onMoveCommand { direction in move(direction, proxy: proxy) }
                .onKeyPress(.space) {
                    guard interactive, !session.selection.isEmpty else { return .ignored }
                    let allSkipped = session.selection.allSatisfy { session.item($0)?.override == .skip }
                    apply(allSkipped ? nil : .skip, session.selection)
                    return .handled
                }
                .overlay {
                    if session.visibleItems.isEmpty {
                        Text("No changes match.").font(TypeScale.body).foregroundStyle(Palette.ink3)
                    }
                }
                .accessibilityLabel("Changes")
            }
            if interactive { footer }
        }
    }

    private var filterBar: some View {
        let counts = session.counts
        return HStack(spacing: Space.s) {
            ScrollView(.horizontal) {
                HStack(spacing: Space.s) {
                    BandChip(title: "All", count: counts.total, band: nil, isOn: session.filter == nil) { session.filter = nil }
                    ForEach(PlanOperation.allCases, id: \.self) { operation in
                        let count = counts.count(for: operation)
                        if count > 0 {
                            BandChip(title: operation.title, count: count, band: Band.of(operation), isOn: session.filter == operation) {
                                session.filter = session.filter == operation ? nil : operation
                            }
                        }
                    }
                }
                .fixedSize()
            }
            .scrollIndicators(.never)
            Spacer(minLength: Space.s)
            HStack(spacing: Space.xs) {
                Glyph(.search, size: 12).foregroundStyle(Palette.ink3)
                TextField("Filter by name", text: $session.search)
                    .textFieldStyle(.plain)
                    .font(TypeScale.small)
                    .accessibilityLabel("Filter changes by name")
            }
            .padding(.horizontal, Space.s)
            .frame(width: 168, height: 26)
            .background(Palette.field, in: RoundedRectangle(cornerRadius: Radius.control))
            .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(Palette.edge))
        }
        .padding(.horizontal, Space.xl)
        .padding(.vertical, Space.s + 2)
        .hairlineBelow()
    }

    @ViewBuilder private var notesBar: some View {
        let notes = (session.prepared?.plan.notes.values.flatMap { $0 }) ?? []
        let placeholders = notes.filter { $0.reason == .cloudPlaceholder }.count
        if interactive, !notes.isEmpty {
            HStack(spacing: Space.s) {
                StatusLabel(text: placeholders > 0
                            ? "\(placeholders) cloud \(placeholders == 1 ? "file isn't" : "files aren't") downloaded on this Mac and \(placeholders == 1 ? "is" : "are") skipped. Turn on downloading in the task to include them."
                            : "\(notes.count) \(notes.count == 1 ? "item" : "items") couldn't be read and \(notes.count == 1 ? "is" : "are") skipped.",
                            tone: .warning)
                Spacer()
            }
            .padding(.horizontal, Space.xl)
            .padding(.vertical, Space.s)
            .hairlineBelow()
        }
    }

    private var footer: some View {
        let counts = session.counts
        return HStack(spacing: Space.m) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(counts.total.formatted()) \(counts.total == 1 ? "change" : "changes")" + (counts.skipped > 0 ? ", \(counts.skipped.formatted()) skipped" : ""))
                    .font(TypeScale.bodyMedium).foregroundStyle(Palette.ink)
                Text(footerDetail(counts)).font(TypeScale.caption).foregroundStyle(Palette.ink2)
            }
            Spacer()
            if !session.selection.isEmpty {
                Text("\(session.selection.count) selected").font(TypeScale.small).foregroundStyle(Palette.ink3)
                Button { apply(.skip, session.selection) } label: { GlyphText(.skip, "Skip") }
                    .buttonStyle(.compactSecondary)
                    .help("Skip (⌥⌘S or Space)")
                Button { apply(.reverse, session.selection) } label: { GlyphText(.reverse, "Reverse") }
                    .buttonStyle(.compactSecondary)
                    .help("Reverse Direction (⌥⌘R)")
            }
            Button { model.run(task.id) } label: { GlyphText(.play, "Sync") }
                .buttonStyle(.primary)
                .disabled(counts.total == 0)
                .keyboardShortcut(.return, modifiers: .command)
        }
        .padding(.horizontal, Space.xl)
        .padding(.vertical, Space.m)
        .hairlineAbove()
        .background(Palette.ground)
    }

    private func footerDetail(_ counts: PlanCounts) -> String {
        var parts: [String] = []
        if counts.bytesToCopy > 0 { parts.append("\(ByteCountFormatter.string(fromByteCount: counts.bytesToCopy, countStyle: .file)) to copy") }
        if counts.replace + counts.delete > 0 {
            parts.append(task.archive.destination == .trash ? "replaced and deleted files go to the Trash" : "replaced and deleted files go to the archive")
        }
        if session.prepared?.plan.isFirstRun == true && task.mode == .twoWay { parts.append("first run: nothing is deleted") }
        return parts.isEmpty ? "Nothing is deleted outright" : parts.joined(separator: " · ").prefix(1).uppercased() + parts.joined(separator: " · ").dropFirst()
    }

    // MARK: Selection

    private func select(_ id: Int) {
        guard interactive else { return }
        session.selection = [id]
        anchor = id
        listFocused = true
    }

    private func toggle(_ id: Int) {
        guard interactive else { return }
        if session.selection.contains(id) { session.selection.remove(id) } else { session.selection.insert(id) }
        anchor = id
    }

    private func extend(to id: Int) {
        guard interactive, let anchor, let a = session.visibleItems.firstIndex(where: { $0.id == anchor }),
              let b = session.visibleItems.firstIndex(where: { $0.id == id }) else { return select(id) }
        session.selection = Set(session.visibleItems[min(a, b)...max(a, b)].map(\.id))
    }

    private func move(_ direction: MoveCommandDirection, proxy: ScrollViewProxy) {
        let items = session.visibleItems
        guard !items.isEmpty else { return }
        let current = anchor.flatMap { id in items.firstIndex { $0.id == id } } ?? -1
        let next: Int
        switch direction {
        case .up: next = max(0, current - 1)
        case .down: next = min(items.count - 1, current + 1)
        default: return
        }
        session.selection = [items[next].id]
        anchor = items[next].id
        proxy.scrollTo(items[next].id)
    }

    /// Applies an override, with undo.
    private func apply(_ override: ItemOverride?, _ ids: Set<Int>) {
        let before = Dictionary(uniqueKeysWithValues: (session.prepared?.plan.items ?? []).map { ($0.id, $0.override) })
        session.setOverride(override, for: ids)
        let session = session
        undoManager?.registerUndo(withTarget: session) { session in
            guard var prepared = session.prepared else { return }
            for index in prepared.plan.items.indices { prepared.plan.items[index].override = before[prepared.plan.items[index].id] ?? nil }
            session.prepared = prepared
        }
        undoManager?.setActionName(override == .skip ? "Skip" : (override == .reverse ? "Reverse Direction" : "Include"))
    }
}

/// One change: the band colour of its kind at the edge, what happens, where, and the person's choice.
struct PlanRow: View {
    let item: PlanItem
    let mode: SyncMode
    let isSelected: Bool
    var interactive = true
    let apply: (ItemOverride?, Set<Int>) -> Void
    let resolve: (ConflictResolution, Int) -> Void
    @State private var hovering = false

    var body: some View {
        let operation = item.effectiveOperation
        let band = Band.of(operation)
        HStack(spacing: Space.m) {
            Rectangle().fill(item.isSkipped ? Band.same.fill : band.fill)
                .overlay(Rectangle().strokeBorder(item.isSkipped ? Band.same.edge : band.edge, lineWidth: 0.5))
                .frame(width: Space.bandEdge)
            Text(operation.title)
                .font(TypeScale.captionMedium)
                .foregroundStyle(item.isSkipped ? Palette.ink3 : band.text)
                .padding(.horizontal, Space.s - 2)
                .frame(width: 72, height: 18)
                .background(item.isSkipped ? .clear : band.fill, in: RoundedRectangle(cornerRadius: Radius.small))
                .overlay(RoundedRectangle(cornerRadius: Radius.small).strokeBorder(item.isSkipped ? Palette.hairline : .clear))
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Space.xs) {
                    if item.kind == .folder { Glyph(.folder, size: 11).foregroundStyle(Palette.ink2) }
                    Text(item.name).font(TypeScale.body).foregroundStyle(item.isSkipped ? Palette.ink3 : Palette.ink)
                        .strikethrough(item.isSkipped, color: Palette.ink3)
                        .lineLimit(1).truncationMode(.middle)
                }
                Text(detailLine).font(TypeScale.caption).foregroundStyle(Palette.ink3).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: Space.s)
            Text(direction).font(TypeScale.caption).foregroundStyle(Palette.ink2).lineLimit(1)
            if let override = item.override {
                Text(override == .skip ? "Skipped" : "Reversed")
                    .font(TypeScale.captionMedium).foregroundStyle(Palette.ink)
                    .padding(.horizontal, Space.xs + 2).padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: Radius.small).strokeBorder(Palette.edge))
            }
            if interactive { rowMenu }
        }
        .padding(.trailing, Space.xl)
        .frame(height: Space.rowHeight + 4)
        .background(isSelected ? Palette.selectedRow : (hovering ? Palette.hoverRow : .clear))
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.hairline.opacity(0.6)).frame(height: 0.5) }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { if interactive { menuItems } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.effectiveOperation.title) \(item.kind.noun) \(item.name)")
        .accessibilityValue([direction, detailLine, item.override == .skip ? "skipped" : (item.override == .reverse ? "reversed" : "")]
            .filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityActions { if interactive { menuItems } }
    }

    private var rowMenu: some View {
        Menu { menuItems } label: { Glyph(.chevronDown, size: 11).foregroundStyle(Palette.ink2).frame(width: 22, height: 22) }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Options for \(item.name)")
    }

    @ViewBuilder private var menuItems: some View {
        if item.operation == .conflict {
            ForEach(ConflictResolution.allCases, id: \.self) { resolution in
                Button((item.resolution == resolution ? "✓ " : "") + resolutionTitle(resolution)) {
                    resolve(resolution, item.id)
                }
            }
        } else {
            Button(item.override == .skip ? "Include" : "Skip") { apply(item.override == .skip ? nil : .skip, [item.id]) }
            Button(item.override == .reverse ? "Use Planned Direction" : "Reverse Direction") {
                apply(item.override == .reverse ? nil : .reverse, [item.id])
            }
        }
    }

    private func resolutionTitle(_ resolution: ConflictResolution) -> String {
        switch resolution {
        case .keepLeft: item.left == nil ? "Delete on the Right" : "Keep the Left Version"
        case .keepRight: item.right == nil ? "Delete on the Left" : "Keep the Right Version"
        case .keepBoth: "Keep Both"
        case .skip: "Skip for Now"
        }
    }

    private var direction: String {
        if item.operation == .conflict {
            switch item.resolution ?? .skip {
            case .keepLeft: return "Left wins"
            case .keepRight: return "Right wins"
            case .keepBoth: return "Keep both"
            case .skip: return "Undecided"
            }
        }
        let target = item.effectiveTarget
        switch item.effectiveOperation {
        case .copy, .replace: return "\(target.other.title) → \(target.title)"
        case .delete: return "From the \(target.title.lowercased())"
        case .move: return "On the \(target.title.lowercased())"
        case .conflict: return ""
        }
    }

    private var detailLine: String {
        var parts: [String] = []
        if item.operation == .move, let from = item.fromPath { parts.append("from \(from)") }
        else if !item.folderPath.isEmpty { parts.append(item.folderPath) }
        if let conflict = item.conflict { parts.append(conflict.explanation) }
        if item.kind == .file {
            let entry = item.effectiveTarget == .left ? item.right ?? item.left : item.left ?? item.right
            if let entry {
                parts.append(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
                parts.append(entry.modifiedDate.formatted(date: .abbreviated, time: .shortened))
            }
        }
        return parts.joined(separator: " · ")
    }
}
