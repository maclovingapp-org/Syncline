import AppKit
import Foundation
import SynclineCore
import SynclineServices
import os

// Syncline's background agent. Installed by the app with SMAppService when a task has a schedule,
// a disk trigger or a file-change trigger; removed again when none has. It runs scheduled tasks with
// nobody watching, and leaves notifications for the app to deliver, so every Syncline notification
// comes from the app itself (one permission, one name in System Settings).
//
//   SynclineAgent                      run as the agent (launchd starts it this way)
//   SynclineAgent --run-task <id>      run one task once, as a schedule would, then exit (testing)
//   --data-root <folder>               use another data folder (Debug fixture mode and tests)

let logger = Logger(subsystem: "com.macloving.syncline", category: "agent")
let arguments = CommandLine.arguments

func argument(after flag: String) -> String? {
    guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
    return arguments[index + 1]
}

let paths: SynclinePaths = argument(after: "--data-root").map { SynclinePaths(root: URL(fileURLWithPath: $0, isDirectory: true)) }
    ?? .standard

/// The app bundle this agent ships inside (…/Syncline.app/Contents/MacOS/SynclineAgent).
let appBundleURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

if let id = argument(after: "--run-task").flatMap(UUID.init(uuidString:)) {
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached {
        let tasks = (try? TaskStore(paths: paths).load()) ?? []
        guard let task = tasks.first(where: { $0.id == id }) else {
            print("No task with that ID.")
            exit(2)
        }
        let record = await SyncEngine(paths: paths).runUnattended(task, trigger: .interval)
        print(record.map { "\($0.outcome.rawValue): \($0.summary)" } ?? "Already running.")
        semaphore.signal()
    }
    semaphore.wait()
    exit(0)
}

@MainActor
final class AgentDelegate: NSObject, NSApplicationDelegate {
    let scheduler = Scheduler(paths: paths)

    func applicationDidFinishLaunching(_ notification: Notification) {
        scheduler.onRunFinished = { [weak self] task, record in self?.finished(task, record) }
        scheduler.start()
        logger.info("Agent started with \(self.scheduler.automaticTaskCount, privacy: .public) automatic tasks")
    }

    private func finished(_ task: SyncTask, _ record: RunRecord) {
        let failed = [.failed, .partial, .notAvailable, .needsConfirmation].contains(record.outcome)
        let review = record.outcome == .waitingForReview
        let succeeded = [.success].contains(record.outcome)
        guard (failed && task.notify.onFailure) || review || (succeeded && task.notify.onSuccess) else { return }
        let title: String
        switch record.outcome {
        case .notAvailable: title = "\(task.name) is not available"
        case .needsConfirmation: title = "\(task.name) needs your OK"
        case .waitingForReview: title = "\(task.name) is ready to review"
        case .partial: title = "\(task.name) synced with problems"
        case .failed: title = "\(task.name) didn't sync"
        default: title = "\(task.name) synced"
        }
        NotificationInbox(paths: paths).post(PendingNotification(taskID: task.id, title: title, body: record.summary))
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.macloving.syncline")
        if running.isEmpty {
            // The app delivers notifications; start it quietly in the menu bar, without a window.
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.addsToRecentItems = false
            configuration.arguments = ["--background"]
            NSWorkspace.shared.openApplication(at: appBundleURL, configuration: configuration) { _, error in
                if let error { logger.error("Couldn't start Syncline to notify: \(error.localizedDescription, privacy: .public)") }
            }
        } else {
            SynclineSignals.post(SynclineSignals.deliverNotifications)
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let delegate = AgentDelegate()
app.delegate = delegate
app.run()
