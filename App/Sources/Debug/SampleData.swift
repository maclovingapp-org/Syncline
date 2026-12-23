#if DEBUG
import Foundation
import SynclineCore

/// Debug only (`--samples`): sample folders and a separate data folder under
/// ~/Library/Application Support/Syncline Samples. Never reads or writes the person's real tasks or folders.
/// `--reset-samples` builds them again from scratch.
enum SampleData {
    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Syncline Samples", isDirectory: true)
    }

    nonisolated(unsafe) private static var didReset = false

    static func prepare() -> SynclinePaths {
        let paths = SynclinePaths(root: root.appendingPathComponent("Data", isDirectory: true))
        if CommandLine.arguments.contains("--reset-samples") && !didReset {
            didReset = true
            try? FileManager.default.removeItem(at: root)
        }
        if FileManager.default.fileExists(atPath: paths.tasksFile.path) { return paths }
        try? paths.prepare()
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            await build(paths: paths)
            semaphore.signal()
        }
        semaphore.wait()
        return paths
    }

    private static func write(_ url: URL, _ text: String, daysAgo: Double) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
        let date = Date().addingTimeInterval(-daysAgo * 86_400)
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    private static func filler(_ seed: Int, size: Int) -> String {
        String(repeating: "Syncline sample \(seed). ", count: max(1, size / 20))
    }

    private static func build(paths: SynclinePaths) async {
        let engine = SyncEngine(paths: paths)
        let studio = root.appendingPathComponent("Studio", isDirectory: true)
        let backup = root.appendingPathComponent("Backup Disk/Studio", isDirectory: true)
        let laptop = root.appendingPathComponent("Laptop Notes", isDirectory: true)
        let desk = root.appendingPathComponent("Studio Notes", isDirectory: true)
        let music = root.appendingPathComponent("Music", isDirectory: true)
        let nas = root.appendingPathComponent("Office Share/Music", isDirectory: true)

        // Studio: clients, invoices, photos, drafts.
        for client in ["Acme Bakery", "Northwind Cycles", "Harbour Dental", "Lumen Books"] {
            for doc in ["Brief.pages", "Estimate.numbers", "Notes.txt", "Logo.svg"] {
                write(studio.appendingPathComponent("Clients/\(client)/\(doc)"), filler(doc.count, size: 4000), daysAgo: 40)
            }
        }
        for month in 1...10 { write(studio.appendingPathComponent(String(format: "Invoices 2026/Invoice 2026-%02d.pdf", month)), filler(month, size: 9000), daysAgo: Double(300 - month * 25)) }
        for shoot in ["Spring Market", "Harbour Portraits", "Bakery Launch"] {
            for index in 1...36 {
                write(studio.appendingPathComponent(String(format: "Photos/%@/IMG_%04d.jpg", shoot, index)), filler(index, size: 30_000), daysAgo: 60)
            }
        }
        for draft in ["Website copy.md", "Newsletter March.md", "Price list.md"] { write(studio.appendingPathComponent("Drafts/\(draft)"), filler(3, size: 2000), daysAgo: 20) }
        write(studio.appendingPathComponent("Read me.txt"), "Studio files.", daysAgo: 90)

        // Notes on two Macs.
        for note in ["Ideas.md", "Reading list.md", "Recipes.md", "Travel.md", "Meetings/2026-11-02.md", "Meetings/2026-11-09.md"] {
            write(laptop.appendingPathComponent(note), filler(note.count, size: 1500), daysAgo: 12)
        }
        // Music library.
        for album in ["Field Recordings", "Piano Sketches"] {
            for track in 1...12 { write(music.appendingPathComponent(String(format: "%@/%02d Track.m4a", album, track)), filler(track, size: 50_000), daysAgo: 200) }
        }

        let studioTask = SyncTask(name: "Studio to Backup Disk", left: VolumeCheck.endpoint(for: studio), right: endpointCreating(backup),
                                   mode: .mirror, triggers: Triggers(intervalMinutes: 60))
        let notesTask = SyncTask(name: "Laptop and Studio Notes", left: VolumeCheck.endpoint(for: laptop), right: endpointCreating(desk),
                                 mode: .twoWay, triggers: Triggers(onFileChange: true, settleSeconds: 30))
        var photoTask = SyncTask(name: "Photo Archive", left: VolumeCheck.endpoint(for: studio.appendingPathComponent("Photos")),
                                 right: FolderEndpoint(path: "/Volumes/Archive Disk/Photos", volumeUUID: "5A3F0C2E-0000-4000-8000-53594E434C4E",
                                                       volumeName: "Archive Disk", volumePath: "/Volumes/Archive Disk", isRemovable: true),
                                 mode: .backup, triggers: Triggers(onVolumeConnect: true))
        photoTask.archive.pruneAfterDays = 90
        let musicTask = SyncTask(name: "Music to Office Share", left: VolumeCheck.endpoint(for: music), right: endpointCreating(nas),
                                 mode: .backup, triggers: Triggers(dailyTimes: [TimeOfDay(hour: 21, minute: 0)]))
        let tasks = [studioTask, notesTask, photoTask, musicTask]
        try? TaskStore(paths: paths).save(tasks)

        // First runs, so there's history and memory.
        for task in [studioTask, notesTask, musicTask] {
            if let prepared = try? await engine.prepare(task) { _ = await engine.execute(prepared, trigger: .manual) }
        }
        engine.recordWithoutRunning(photoTask, started: Date().addingTimeInterval(-3600), trigger: .volumeConnected, outcome: .notAvailable,
                                    summary: "The right folder's disk, Archive Disk, isn't connected. Nothing was changed.")

        // Changes since then, so the previews have something to show.
        write(studio.appendingPathComponent("Clients/Acme Bakery/Estimate.numbers"), filler(99, size: 5200), daysAgo: 0.1)
        write(studio.appendingPathComponent("Clients/Lumen Books/Brief.pages"), filler(98, size: 6100), daysAgo: 0.2)
        write(studio.appendingPathComponent("Invoices 2026/Invoice 2026-11.pdf"), filler(11, size: 9000), daysAgo: 0.05)
        for index in 37...44 { write(studio.appendingPathComponent(String(format: "Photos/Bakery Launch/IMG_%04d.jpg", index)), filler(index, size: 30_000), daysAgo: 0.3) }
        try? FileManager.default.removeItem(at: studio.appendingPathComponent("Clients/Harbour Dental/Logo.svg"))
        try? FileManager.default.removeItem(at: studio.appendingPathComponent("Photos/Spring Market/IMG_0003.jpg"))
        try? FileManager.default.moveItem(at: studio.appendingPathComponent("Drafts"), to: studio.appendingPathComponent("Drafts 2026"))
        write(backup.appendingPathComponent("Old export.zip"), filler(1, size: 20_000), daysAgo: 5)

        write(laptop.appendingPathComponent("Ideas.md"), filler(201, size: 1900), daysAgo: 0.02)
        write(desk.appendingPathComponent("Ideas.md"), filler(202, size: 1700), daysAgo: 0.03)
        write(desk.appendingPathComponent("Travel.md"), filler(203, size: 1800), daysAgo: 0.1)
        write(laptop.appendingPathComponent("Meetings/2026-11-13.md"), filler(204, size: 900), daysAgo: 0.01)
        try? FileManager.default.removeItem(at: desk.appendingPathComponent("Recipes.md"))
    }

    private static func endpointCreating(_ url: URL) -> FolderEndpoint {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return VolumeCheck.endpoint(for: url)
    }
}
#endif
