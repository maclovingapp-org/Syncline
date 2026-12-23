import MaclovingKit
import SwiftUI

/// Holds the app's one Macloving object (updates, Report a Problem).
///
/// Sparkle refuses to start without the app's update key (`SUPublicEDKey`) and shows a blocking alert at
/// every launch. Syncline's key is created by the website session at the first release, so until then
/// the updater isn't started: the shared About window and Report a Problem still work, and Check for
/// Updates appears as soon as the key is in Config/Version.xcconfig.
@MainActor
final class MaclovingSetup: ObservableObject {
    static let shared = MaclovingSetup()

    let macloving: Macloving?

    static var hasUpdateKey: Bool {
        !((Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String) ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    }

    private init() {
        macloving = Self.hasUpdateKey ? Macloving(appSlug: "syncline") : nil
    }
}

/// About, Check for Updates, Get Beta Updates and Report a Problem.
struct SynclineMaclovingCommands: Commands {
    let setup: MaclovingSetup

    var body: some Commands {
        if let macloving = setup.macloving {
            MaclovingCommands(macloving: macloving)
        } else {
            MaclovingAboutCommand()
            CommandGroup(after: .help) {
                Button("Report a Problem…") { NSWorkspace.shared.open(URL(string: "https://macloving.app/support")!) }
            }
        }
    }
}
