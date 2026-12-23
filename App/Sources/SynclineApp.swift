import AppKit
import MaclovingKit
import MaclovingOnboarding
import SwiftUI
import SynclineCore

enum LaunchOptions {
    /// Started by the agent to deliver a notification: stay in the menu bar, no window.
    static let background = CommandLine.arguments.contains("--background")
    #if DEBUG
    /// Debug only: sample folders and a separate data folder, never the person's real tasks.
    static let samples = CommandLine.arguments.contains("--samples")
    static let snapshotFolder: URL? = {
        guard let index = CommandLine.arguments.firstIndex(of: "--snapshots"), CommandLine.arguments.indices.contains(index + 1) else { return nil }
        return URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true)
    }()
    /// `--samples --render <folder>`: like `--snapshots`, but drawn into windows that are never shown, with
    /// no main window, no Dock icon and no activation, so it never touches the screen.
    static let renderFolder: URL? = {
        guard let index = CommandLine.arguments.firstIndex(of: "--render"), CommandLine.arguments.indices.contains(index + 1) else { return nil }
        return URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true)
    }()
    #else
    static let samples = false
    static let snapshotFolder: URL? = nil
    static let renderFolder: URL? = nil
    #endif

    /// Launched without a window: by the agent, or for a window-less render.
    static var windowless: Bool { background || renderFolder != nil }
}

@main
struct SynclineApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let setup = MaclovingSetup.shared
    @State private var model: AppModel
    @AppStorage("showMenuBarItem") private var showMenuBarItem = true
    @AppStorage("textSize") private var textSize = TextSize.standard.rawValue

    init() {
        Fonts.register()
        let paths: SynclinePaths
        #if DEBUG
        paths = LaunchOptions.samples ? SampleData.prepare() : .standard
        #else
        paths = .standard
        #endif
        _model = State(initialValue: AppModel(paths: paths, isSampleMode: LaunchOptions.samples))
    }

    var body: some Scene {
        Window("Syncline", id: "main") {
            MainWindow()
                .environment(model)
                .dynamicTypeSize(TextSize(rawValue: textSize)?.dynamicType ?? .large)
                .frame(minWidth: 820, minHeight: 540)
                .onAppear { Onboarding.showIfNeeded(model: model) }
        }
        .defaultSize(width: 1120, height: 740)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(LaunchOptions.windowless ? .suppressed : .presented)
        .commands {
            SynclineMaclovingCommands(setup: setup)
            SynclineCommands(model: model)
            CommandGroup(after: .help) {
                Button(MaclovingOnboarding.welcomeTitle) { Onboarding.show(model: model) }
            }
        }

        Settings {
            SettingsView()
                .environment(model)
                .dynamicTypeSize(TextSize(rawValue: textSize)?.dynamicType ?? .large)
        }
        .windowResizability(.contentSize)

        MenuBarExtra(isInserted: LaunchOptions.renderFolder == nil ? $showMenuBarItem : .constant(false)) {
            MenuBarPanel()
                .environment(model)
                .dynamicTypeSize(TextSize(rawValue: textSize)?.dynamicType ?? .large)
        } label: {
            Image(nsImage: MenuBarIcon.image())
                .accessibilityLabel("Syncline")
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // With the menu bar item, Syncline stays there when the window closes.
        !UserDefaults.standard.bool(forKey: "showMenuBarItem", default: true)
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        #if DEBUG
        // No Dock icon and no activation: the render must never take focus from the person.
        if LaunchOptions.renderFolder != nil { NSApp.setActivationPolicy(.prohibited) }
        #endif
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if let folder = LaunchOptions.renderFolder {
            DispatchQueue.main.async { MainActor.assumeIsolated { Snapshots.renderOffscreen(to: folder) } }
        } else if let folder = LaunchOptions.snapshotFolder {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { Snapshots.writeAll(to: folder) }
            }
        }
        #endif
    }
}

extension UserDefaults {
    func bool(forKey key: String, default value: Bool) -> Bool {
        object(forKey: key) == nil ? value : bool(forKey: key)
    }
}

/// The app's text size setting, on top of the system's.
enum TextSize: String, CaseIterable, Identifiable {
    case standard, large, larger
    var id: String { rawValue }
    var title: String {
        switch self {
        case .standard: "Standard"
        case .large: "Large"
        case .larger: "Larger"
        }
    }
    var dynamicType: DynamicTypeSize {
        switch self {
        case .standard: .large
        case .large: .xLarge
        case .larger: .xxLarge
        }
    }
}

enum Fonts {
    /// Work Sans ships in Contents/Resources/Fonts (ATSApplicationFontsPath). Registering again is harmless and
    /// covers the onboarding window and snapshots.
    static func register() {
        guard let folder = Bundle.main.resourceURL?.appendingPathComponent("Fonts"),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for file in files where file.pathExtension == "ttf" {
            CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
        }
    }
}
