import CoreServices
import Foundation

/// Watches folder trees with FSEvents and calls `handler` once things have been quiet for the settle delay.
/// One stream per watcher; the system coalesces events, so idle cost is nil.
public final class FolderWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let queue: DispatchQueue
    private let settle: TimeInterval
    private let handler: @Sendable () -> Void
    private var pending: DispatchWorkItem?
    private var isPaused = false
    private var missedChanges = false
    public let paths: [String]

    public init(paths: [String], settleSeconds: Int, queue: DispatchQueue = DispatchQueue(label: "com.macloving.syncline.watcher"),
                handler: @escaping @Sendable () -> Void) {
        self.paths = paths
        self.queue = queue
        settle = TimeInterval(max(1, settleSeconds))
        self.handler = handler
    }

    deinit { stop() }

    public func start() {
        guard stream == nil, !paths.isEmpty else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue().received()
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagIgnoreSelf)
        guard let stream = FSEventStreamCreate(nil, callback, &context, paths as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2.0, flags) else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    public func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
        pending?.cancel()
    }

    /// Holds events back while the task runs. Syncline's own writes are never reported (`IgnoreSelf`), so whatever
    /// arrives now is someone else's change, possibly to a file the run has already passed.
    public func pause() {
        queue.async {
            self.isPaused = true
            self.pending?.cancel()
        }
    }

    /// Ends `pause()`. Changes made meanwhile start the usual quiet period, and then the task runs once more.
    public func resume() {
        queue.async {
            self.isPaused = false
            if self.missedChanges { self.schedule() }
            self.missedChanges = false
        }
    }

    private func received() {
        if isPaused { missedChanges = true } else { schedule() }
    }

    private func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [handler] in handler() }
        pending = work
        queue.asyncAfter(deadline: .now() + settle, execute: work)
    }
}
