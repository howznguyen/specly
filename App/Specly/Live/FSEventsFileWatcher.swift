import CoreServices
import Foundation
import SpeclyCore

/// Watches a YAML collection folder on macOS using CoreServices `FSEventStream`.
///
/// Lives exclusively in `App/` (never in `SpeclyCore`, per Architecture Rule 2). Runs FSEvents
/// delivery on a private serial queue, filters noise through `FileWatcherFilter`, coalesces
/// bursts into `.rescan`, and stops/invalidates/releases the stream cleanly on cancellation.
final class FSEventsFileWatcher: FileWatcher, Sendable {
    let latency: CFTimeInterval
    let burstThreshold: Int

    init(
        latency: CFTimeInterval = 0.2,
        burstThreshold: Int = FileWatcherFilter.defaultBurstThreshold
    ) {
        self.latency = latency
        self.burstThreshold = burstThreshold
    }

    func changes(under root: URL) -> AsyncStream<[FileChange]> {
        let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath().path
        let latency = self.latency
        let burstThreshold = self.burstThreshold

        return AsyncStream { continuation in
            let box = StreamBox(
                rootPath: resolvedRoot,
                burstThreshold: burstThreshold,
                continuation: continuation
            )

            continuation.onTermination = { _ in
                box.stop()
            }

            if !box.start(latency: latency) {
                continuation.finish()
            }
        }
    }
}

private final class StreamBox: @unchecked Sendable {
    private let rootPath: String
    private let burstThreshold: Int
    private let queue: DispatchQueue
    private let continuation: AsyncStream<[FileChange]>.Continuation
    private let lock = NSLock()
    private var stream: FSEventStreamRef?
    private var stopped = false

    private static let rescanFlags = FSEventStreamEventFlags(
        kFSEventStreamEventFlagMustScanSubDirs
            | kFSEventStreamEventFlagUserDropped
            | kFSEventStreamEventFlagKernelDropped
            | kFSEventStreamEventFlagRootChanged
            | kFSEventStreamEventFlagMount
            | kFSEventStreamEventFlagUnmount
    )

    private static let skipFlags = FSEventStreamEventFlags(
        kFSEventStreamEventFlagHistoryDone
            | kFSEventStreamEventFlagEventIdsWrapped
    )

    init(
        rootPath: String,
        burstThreshold: Int,
        continuation: AsyncStream<[FileChange]>.Continuation
    ) {
        self.rootPath = rootPath
        self.burstThreshold = burstThreshold
        self.queue = DispatchQueue(label: "dev.specly.fsevents.\(UUID().uuidString)", qos: .utility)
        self.continuation = continuation
    }

    func start(latency: CFTimeInterval) -> Bool {
        // CoreServices calls `retain` during FSEventStreamCreate and `release` when the stream
        // is finally freed, so passing an unretained pointer here keeps reference counts balanced.
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: { pointer in
                guard let pointer else { return nil }
                _ = Unmanaged<StreamBox>.fromOpaque(pointer).retain()
                return pointer
            },
            release: { pointer in
                guard let pointer else { return }
                Unmanaged<StreamBox>.fromOpaque(pointer).release()
            },
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, clientInfo, numEvents, eventPaths, eventFlags, _ in
            guard let clientInfo else { return }
            let box = Unmanaged<StreamBox>.fromOpaque(clientInfo).takeUnretainedValue()
            guard let cfArray = unsafeBitCast(eventPaths, to: CFArray?.self),
                  let paths = cfArray as? [String] else {
                return
            }
            let count = min(numEvents, paths.count)
            guard count > 0 else { return }

            var rawEvents: [(String, FSEventStreamEventFlags)] = []
            rawEvents.reserveCapacity(count)
            for index in 0..<count {
                rawEvents.append((paths[index], eventFlags[index]))
            }
            box.handleEvents(rawEvents)
        }

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
        )
        let pathsToWatch = [rootPath] as CFArray

        guard let created = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            pathsToWatch,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else {
            return false
        }

        lock.lock()
        if stopped {
            lock.unlock()
            FSEventStreamRelease(created)
            return false
        }
        stream = created
        lock.unlock()

        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            stop()
            return false
        }
        return true
    }

    func stop() {
        lock.lock()
        let activeStream = stream
        stream = nil
        stopped = true
        lock.unlock()

        guard let activeStream else { return }
        FSEventStreamStop(activeStream)
        FSEventStreamInvalidate(activeStream)
        FSEventStreamRelease(activeStream)
    }

    private func handleEvents(_ events: [(String, FSEventStreamEventFlags)]) {
        lock.lock()
        let isStopped = stopped
        lock.unlock()
        guard !isStopped else { return }

        var forceRescan = false
        var rawChanges: [FileChange] = []
        rawChanges.reserveCapacity(events.count)

        for (eventPath, flags) in events {
            if (flags & Self.rescanFlags) != 0 {
                forceRescan = true
                break
            }
            if (flags & Self.skipFlags) != 0 {
                continue
            }
            guard let relative = FileWatcherFilter.relativePath(of: eventPath, under: rootPath) else {
                continue
            }
            let kind = Self.changeKind(for: flags)
            rawChanges.append(FileChange(kind: kind, path: relative))
        }

        let normalized = FileWatcherFilter.normalize(
            rawChanges,
            forceRescan: forceRescan,
            burstThreshold: burstThreshold
        )
        guard !normalized.isEmpty else { return }
        continuation.yield(normalized)
    }

    private static func changeKind(for flags: FSEventStreamEventFlags) -> FileChange.Kind {
        let removed = (flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemRemoved)) != 0
        let created = (flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated)) != 0
        let renamed = (flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemRenamed)) != 0

        if removed && !created {
            return .removed
        }
        if renamed {
            return .renamed
        }
        if created {
            return .created
        }
        return .modified
    }
}
