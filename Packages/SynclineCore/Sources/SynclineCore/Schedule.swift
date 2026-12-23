import Foundation

/// When a task's timed triggers next fire.
public enum Schedule {
    public struct Due: Sendable, Hashable {
        public var date: Date
        public var trigger: RunTrigger
    }

    /// The next time the task should run on its own, or nil when it has no timed trigger (or is paused).
    /// `lastRun` is the end of the last run of any kind; an interval counts from it.
    public static func next(for task: SyncTask, lastRun: Date?, after now: Date = Date(), calendar: Calendar = .current) -> Due? {
        let triggers = task.triggers
        guard !triggers.paused else { return nil }
        var candidates: [Due] = []
        if let minutes = triggers.intervalMinutes, minutes > 0 {
            let interval = Double(minutes) * 60
            let from = lastRun ?? now
            var date = from.addingTimeInterval(interval)
            // Missed while the Mac was asleep or off: run soon, not once for every missed slot.
            if date < now { date = now.addingTimeInterval(5) }
            candidates.append(Due(date: date, trigger: .interval))
        }
        for time in triggers.dailyTimes {
            var components = calendar.dateComponents([.year, .month, .day], from: now)
            components.hour = time.hour
            components.minute = time.minute
            components.second = 0
            guard var date = calendar.date(from: components) else { continue }
            if date <= now { date = calendar.date(byAdding: .day, value: 1, to: date) ?? date.addingTimeInterval(86_400) }
            // A daily time missed since the last run (the Mac was off) runs soon.
            if let lastRun, let previous = calendar.date(byAdding: .day, value: -1, to: date), previous > lastRun, previous <= now,
               now.timeIntervalSince(previous) < 12 * 3600 {
                date = now.addingTimeInterval(5)
            }
            candidates.append(Due(date: date, trigger: .timeOfDay))
        }
        return candidates.min { $0.date < $1.date }
    }

    /// A short description of a task's triggers, for the sidebar and the header.
    public static func describe(_ triggers: Triggers) -> String {
        var parts: [String] = []
        if let minutes = triggers.intervalMinutes {
            if minutes % 60 == 0 {
                let hours = minutes / 60
                parts.append(hours == 1 ? "every hour" : "every \(hours) hours")
            } else {
                parts.append(minutes == 1 ? "every minute" : "every \(minutes) minutes")
            }
        }
        if !triggers.dailyTimes.isEmpty {
            parts.append("daily at " + triggers.dailyTimes.sorted().map(\.label).joined(separator: ", "))
        }
        if triggers.onVolumeConnect { parts.append("when the disk connects") }
        if triggers.onFileChange { parts.append("when files change") }
        guard !parts.isEmpty else { return "Manual" }
        let text = parts.joined(separator: ", ")
        return (triggers.paused ? "Paused: " : "") + text.prefix(1).uppercased() + text.dropFirst()
    }
}
