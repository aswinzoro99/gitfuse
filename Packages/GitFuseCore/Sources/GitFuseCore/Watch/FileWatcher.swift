import CoreServices
import Foundation

/// Watches folders (recursively) with FSEvents and delivers batches of changed paths.
///
/// File-level events, batched by the system for `latency` seconds. Events come on a private queue and are
/// forwarded to `events`; stop the watcher (or let it deinit) to end the stream.
public final class FileWatcher: @unchecked Sendable {
    public let events: AsyncStream<[FileEvent]>
    private let continuation: AsyncStream<[FileEvent]>.Continuation
    private let queue = DispatchQueue(label: "com.aswinranjith.GitFuse.FileWatcher")
    private let lock = NSLock()
    private var stream: FSEventStreamRef?

    public init() {
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    }

    deinit {
        stop()
    }

    /// Starts watching. Returns false when FSEvents refused (the paths are then not watched).
    @discardableResult
    public func start(paths: [String], latency: TimeInterval = 0.1) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard stream == nil, !paths.isEmpty else { return false }

        let box = Unmanaged.passRetained(Sink(continuation: continuation)).toOpaque()
        var context = FSEventStreamContext(
            version: 0, info: box,
            retain: nil,
            release: { info in
                guard let info else { return }
                Unmanaged<Sink>.fromOpaque(info).release()
            },
            copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot
                | kFSEventStreamCreateFlagUseCFTypes
        )
        guard let created = FSEventStreamCreate(
            kCFAllocatorDefault, Self.callback, &context, paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags
        ) else {
            Unmanaged<Sink>.fromOpaque(box).release()
            return false
        }
        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return false
        }
        stream = created
        return true
    }

    /// Stops watching and ends `events`. Safe to call more than once.
    public func stop() {
        lock.lock()
        let current = stream
        stream = nil
        lock.unlock()
        if let current {
            FSEventStreamStop(current)
            FSEventStreamInvalidate(current)
            FSEventStreamRelease(current)  // releases the sink via the context's release callback
        }
        continuation.finish()
    }

    private final class Sink: @unchecked Sendable {
        let continuation: AsyncStream<[FileEvent]>.Continuation
        init(continuation: AsyncStream<[FileEvent]>.Continuation) { self.continuation = continuation }
    }

    private static let rescanFlags = FSEventStreamEventFlags(
        kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
            | kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount
    )

    private static let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
        guard let info else { return }
        let sink = Unmanaged<Sink>.fromOpaque(info).takeUnretainedValue()
        let array = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as NSArray
        var events: [FileEvent] = []
        events.reserveCapacity(count)
        for index in 0..<count {
            guard let path = array[index] as? String else { continue }
            events.append(FileEvent(path: path, needsRescan: flags[index] & rescanFlags != 0))
        }
        if !events.isEmpty { sink.continuation.yield(events) }
    }
}
