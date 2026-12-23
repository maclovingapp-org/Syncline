import AppKit
import MaclovingOnboarding
import ServiceManagement
import SwiftUI
import SynclineCore

/// First-run onboarding: three pages, built on the shared MaclovingOnboarding template in Syncline's look
/// (Work Sans, the strata colours, Syncline's buttons). Reopens from Help › Welcome to Syncline and Settings.
@MainActor
enum Onboarding {
    static func showIfNeeded(model: AppModel) {
        guard !LaunchOptions.windowless, LaunchOptions.snapshotFolder == nil else { return }
        MaclovingOnboarding.showIfNeeded(style: style, pages: { pages(model: model) }, onFinish: { finished($0, model) })
    }

    static func show(model: AppModel) {
        MaclovingOnboarding.show(style: style, pages: { pages(model: model) }, onFinish: { finished($0, model) })
    }

    private static func finished(_ outcome: OnboardingOutcome, _ model: AppModel) {
        if outcome == .completed && model.tasks.isEmpty { model.newTask() }
    }

    static var style: OnboardingStyle {
        var style = OnboardingStyle()
        style.titleFont = TypeScale.font(28, .semibold, relativeTo: .largeTitle)
        style.messageFont = TypeScale.font(15, .regular, relativeTo: .title3)
        style.itemTitleFont = TypeScale.font(13, .semibold, relativeTo: .headline)
        style.bodyFont = TypeScale.body
        style.noteFont = TypeScale.small
        style.keyFont = TypeScale.font(18, .medium, relativeTo: .title2)
        style.primaryText = Palette.ink
        style.secondaryText = Palette.ink2
        style.accent = Palette.primary
        style.groupBackground = Palette.panel
        style.separator = Palette.hairline
        style.cornerRadius = Radius.panel
        style.background = AnyView(Palette.ground)
        style.primaryButton = OnboardingButtonStyle(SynclineButtonStyle(kind: .primary))
        style.secondaryButton = OnboardingButtonStyle(SynclineButtonStyle(kind: .quiet))
        return style
    }

    @OnboardingBuilder
    static func pages(model: AppModel) -> [OnboardingPage] {
        OnboardingPage.welcome(
            title: "Welcome to Syncline",
            message: "Syncline keeps two folders in step: on this Mac, on an external disk or on a network share. You see every change before it happens.",
            items: [
                OnboardingItem(symbol: "arrow.right", title: "Mirror", detail: "The right folder becomes an exact copy of the left."),
                OnboardingItem(symbol: "arrow.left.arrow.right", title: "Two-way", detail: "Changes on either side reach the other."),
                OnboardingItem(symbol: "archivebox", title: "Backup", detail: "Copies new and changed files, never deletes, keeps old versions."),
            ]
        )
        OnboardingPage.choices(
            title: "Where Syncline lives",
            message: "Scheduled tasks run in the background whatever you choose here.",
            symbol: OnboardingSymbol("menubar.rectangle", tint: Palette.primary),
            toggles: [
                OnboardingToggle("Show Syncline in the menu bar", detail: "See each task's state and review it from there.",
                                 isOn: Binding(get: { UserDefaults.standard.bool(forKey: "showMenuBarItem", default: true) },
                                               set: { UserDefaults.standard.set($0, forKey: "showMenuBarItem") })),
                OnboardingToggle("Open Syncline at login", detail: "Off unless you want the window ready after a restart.",
                                 isOn: Binding(get: { SMAppService.mainApp.status == .enabled },
                                               set: { on in
                                                   if on { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
                                               })),
            ]
        )
        OnboardingPage.done(
            title: "Make your first task",
            message: "Pick two folders and a mode, then choose Preview. Nothing is copied, replaced or deleted until you choose Sync, and replaced files are kept in an archive beside the folder.",
            items: [
                OnboardingItem(symbol: "eye", title: "Preview", detail: "⌘R lists every change. Skip or reverse any of them."),
                OnboardingItem(symbol: "clock", title: "Schedules", detail: "Add a time, an interval, a disk or file changes in the task."),
            ],
            finishTitle: model.tasks.isEmpty ? "New Task" : "Open Syncline"
        )
    }
}
