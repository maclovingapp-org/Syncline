#if DEBUG
import AppKit
import MaclovingKit
import MaclovingOnboarding
import SwiftUI
import SynclineCore

/// Debug only (`--samples --snapshots <folder>`): renders every main surface in light and dark to PNG files,
/// offscreen-ish (nearly transparent windows, no input events), then quits. Used for docs/design-review.
@MainActor
enum Snapshots {
    static func writeAll(to folder: URL) {
        Task { @MainActor in
            await run(folder)
            NSApp.terminate(nil)
        }
    }

    private static func run(_ folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Close the real window so only the snapshot windows draw.
        for window in NSApp.windows where window.isVisible { window.orderOut(nil) }
        let model = AppModel(paths: SampleData.prepare(), isSampleMode: true)
        let tasks = model.tasks

        func main(_ name: String, size: CGSize = CGSize(width: 1120, height: 740)) async {
            await render(name, size: size, folder: folder) {
                MainWindow().environment(model).frame(width: size.width, height: size.height)
            }
        }

        // 1. Main window: the mirror task's preview (normal and smallest size).
        if let studio = tasks.first {
            model.selection = studio.id
            await previewAndWait(model, studio.id)
            await main("01-main-preview")
            await main("02-main-preview-small", size: CGSize(width: 820, height: 540))
            // Mass-change guard over it.
            model.session(studio.id).guardReport = MassChangeReport(side: .right, affected: 61, total: 150, threshold: 0.25)
            await main("03-mass-change-guard")
            model.session(studio.id).guardReport = nil
            model.session(studio.id).filter = .replace
            await main("04-preview-filtered-replace")
            model.session(studio.id).filter = nil
        }
        // 2. Two-way with a conflict.
        if tasks.count > 1 {
            model.selection = tasks[1].id
            await previewAndWait(model, tasks[1].id)
            await main("05-two-way-conflict")
        }
        // 3. Disk not connected.
        if tasks.count > 2 {
            model.selection = tasks[2].id
            await previewAndWait(model, tasks[2].id)
            await main("06-not-available")
        }
        // 4. Idle task, history and archive.
        if tasks.count > 3 {
            model.selection = tasks[3].id
            await main("07-idle")
            model.session(tasks[3].id).tab = .history
            await main("08-history")
        }
        if let studio = tasks.first {
            model.selection = studio.id
            model.run(studio.id, confirmed: true)
            await waitUntil { if case .finished = model.session(studio.id).phase { true } else { false } }
            await main("09-run-finished")
            model.session(studio.id).tab = .archive
            await main("10-archive")
            model.session(studio.id).tab = .changes
        }
        // 5. Editor, settings, menu bar panel.
        if let studio = tasks.first {
            await render("11-task-editor", size: CGSize(width: 640, height: 700), folder: folder) {
                TaskEditor(task: studio, isNew: false).environment(model)
            }
        }
        await render("12-settings", size: CGSize(width: 520, height: 420), folder: folder) {
            SettingsView().environment(model)
        }
        await render("13-menu-bar-panel", size: CGSize(width: 340, height: 330), folder: folder) {
            MenuBarPanel().environment(model)
        }
        // 6. No tasks yet.
        let empty = AppModel(paths: SynclinePaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("SynclineEmpty-\(UUID().uuidString)")), isSampleMode: true)
        await render("14-first-launch", size: CGSize(width: 1120, height: 740), folder: folder) {
            MainWindow().environment(empty).frame(width: 1120, height: 740)
        }
        // 7. Onboarding pages.
        _ = try? MaclovingOnboarding.writeSnapshots(style: Onboarding.style, to: folder.appendingPathComponent("onboarding")) {
            Onboarding.pages(model: empty)
        }
    }

    /// `--samples --render <folder>`: listing screenshots of the main window and every onboarding page, light
    /// and dark, drawn into windows that are never ordered on screen (the app has no Dock icon and is never
    /// activated), then quits. Writes `listing/<n>-<what>-<light|dark>.png` and `onboarding/<n>-<light|dark>.png`.
    static func renderOffscreen(to folder: URL) {
        Task { @MainActor in
            await renderOffscreenPages(folder)
            NSApp.terminate(nil)
        }
    }

    private static func renderOffscreenPages(_ folder: URL) async {
        let listing = folder.appendingPathComponent("listing", isDirectory: true)
        let onboarding = folder.appendingPathComponent("onboarding", isDirectory: true)
        for dir in [listing, onboarding] { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let model = AppModel(paths: SampleData.prepare(), isSampleMode: true)
        let tasks = model.tasks
        let size = CGSize(width: 1280, height: 800)

        func main(_ name: String) async {
            await renderHidden(listing.appendingPathComponent(name), size: size, titled: true) {
                MainWindow().environment(model).frame(width: size.width, height: size.height)
            }
        }

        if let studio = tasks.first {
            model.selection = studio.id
            await previewAndWait(model, studio.id)
            await main("1-preview")
        }
        if tasks.count > 1 {
            model.selection = tasks[1].id
            await previewAndWait(model, tasks[1].id)
            await main("2-two-way")
        }
        if let studio = tasks.first {
            model.selection = studio.id
            model.run(studio.id, confirmed: true)
            await waitUntil { if case .finished = model.session(studio.id).phase { true } else { false } }
            model.session(studio.id).tab = .archive
            await main("3-archive")
            model.session(studio.id).tab = .changes
        }

        let empty = AppModel(paths: SynclinePaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("SynclineEmpty-\(UUID().uuidString)")), isSampleMode: true)
        let pages = Onboarding.pages(model: empty)
        for index in pages.indices {
            let flow = OnboardingFlow(pages: pages, startAt: index)
            await renderHidden(onboarding.appendingPathComponent("\(index + 1)"), size: CGSize(width: 600, height: 500), titled: true) {
                MaclovingOnboardingView(flow: flow, style: Onboarding.style)
            }
        }
    }

    /// Draws `content` in light and dark into a window that is created but never ordered in, and writes
    /// `<base>-light.png` and `<base>-dark.png`.
    private static func renderHidden<Content: View>(_ base: URL, size: CGSize, titled: Bool, @ViewBuilder content: () -> Content) async {
        let view = content()
        for (label, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let style: NSWindow.StyleMask = titled ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView] : [.borderless]
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: style, backing: .buffered, defer: true)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            let host = NSHostingView(rootView: view.dynamicTypeSize(.large))
            window.contentView = host
            window.setContentSize(size)
            try? await Task.sleep(for: .milliseconds(1600))
            let target = window.contentView?.superview ?? host
            target.layoutSubtreeIfNeeded()
            if let rep = target.bitmapImageRepForCachingDisplay(in: target.bounds) {
                target.cacheDisplay(in: target.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: base.deletingLastPathComponent().appendingPathComponent("\(base.lastPathComponent)-\(label).png"))
            }
            window.close()
        }
    }

    private static func previewAndWait(_ model: AppModel, _ id: UUID) async {
        model.preview(id)
        await waitUntil { !model.session(id).phase.isBusy }
    }

    private static func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(100)) }
    }

    private static func render<Content: View>(_ name: String, size: CGSize, folder: URL, @ViewBuilder content: () -> Content) async {
        let view = content()
        for (label, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            window.contentView = NSHostingView(rootView: view.dynamicTypeSize(.large))
            window.setContentSize(size)
            window.alphaValue = 0.01
            window.center()
            window.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(700))
            guard let frameView = window.contentView?.superview else { continue }
            frameView.layoutSubtreeIfNeeded()
            if let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) {
                frameView.cacheDisplay(in: frameView.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name)-\(label).png"))
            }
            window.orderOut(nil)
            window.close()
        }
    }
}
#endif
