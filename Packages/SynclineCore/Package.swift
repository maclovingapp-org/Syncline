// swift-tools-version: 6.2
import PackageDescription

// Syncline's engine. No interface code lives here.
// - SynclineCore: tasks, scanning, comparison, planning, copying, archives, snapshots, logs, schedules.
// - SynclineServices: adapters around system services (FSEvents, volume mounts, the run coordinator)
//   shared by the app and the background agent.
let package = Package(
    name: "SynclineCore",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "SynclineCore", targets: ["SynclineCore"]),
        .library(name: "SynclineServices", targets: ["SynclineServices"]),
    ],
    targets: [
        .target(
            name: "SynclineCore",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "SynclineServices",
            dependencies: ["SynclineCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "SynclineCoreTests",
            dependencies: ["SynclineCore", "SynclineServices"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
