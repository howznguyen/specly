import Foundation
import SpeclyCore

/// How the user chooses to resolve one item that changed both in memory and on disk.
enum ReloadConflictChoice: String, CaseIterable, Hashable, Sendable {
    case keepMine
    case useDisk
}

/// Snapshot of a pending reload that has at least one conflict with unsaved in-memory edits.
struct PendingReloadConflict: Equatable, Sendable {
    let diff: ReloadDiff
    let diskCollection: SpeclyCollection
    let localCollection: SpeclyCollection
    let detectedAt: Date

    var conflictCount: Int { diff.conflicts.count }
    var cleanChangeCount: Int { diff.added.count + diff.removed.count + diff.changed.count }
}

/// Result produced by `CollectionReloadCoordinator` when external changes are detected on disk.
enum ReloadOutcome: Sendable {
    case cleanReload(diff: ReloadDiff, disk: SpeclyCollection)
    case conflict(PendingReloadConflict)
}

/// Watches the active disk collection folder, suppresses self-writes, and runs `ReloadDiffer`
/// to distinguish clean outside reloads from conflicts with unsaved drafts.
@MainActor
final class CollectionReloadCoordinator {
    private let watcher: any FileWatcher
    private let suppressionWindow: TimeInterval
    private let debounceInterval: TimeInterval

    private(set) var watchedRoot: URL?
    private(set) var loadedCollection: SpeclyCollection?

    private var watchTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    private var suppressUntil: Date = .distantPast
    private var activeWrites = 0
    private var localCollectionProvider: (() -> SpeclyCollection?)?
    private var onOutcome: ((ReloadOutcome) -> Void)?

    init(
        watcher: any FileWatcher = FSEventsFileWatcher(),
        suppressionWindow: TimeInterval = 0.75,
        debounceInterval: TimeInterval = 0.15
    ) {
        self.watcher = watcher
        self.suppressionWindow = suppressionWindow
        self.debounceInterval = debounceInterval
    }

    deinit {
        watchTask?.cancel()
        debounceTask?.cancel()
    }

    var isWatching: Bool { watchTask != nil }

    /// Starts watching `root` for external changes, stopping any previously active watcher.
    func startWatching(
        root: URL,
        loaded: SpeclyCollection,
        localProvider: @escaping () -> SpeclyCollection?,
        onOutcome: @escaping (ReloadOutcome) -> Void
    ) {
        stop()

        watchedRoot = root
        loadedCollection = loaded
        localCollectionProvider = localProvider
        self.onOutcome = onOutcome
        suppressUntil = .distantPast

        let stream = watcher.changes(under: root)
        watchTask = Task { @MainActor [weak self] in
            for await batch in stream {
                guard let self, !Task.isCancelled else { break }
                guard !batch.isEmpty else { continue }
                self.scheduleEvaluation()
            }
        }
    }

    /// Stops watching the current folder and cancels pending reload work.
    func stop() {
        watchTask?.cancel()
        watchTask = nil
        debounceTask?.cancel()
        debounceTask = nil
        watchedRoot = nil
        loadedCollection = nil
        localCollectionProvider = nil
        onOutcome = nil
        activeWrites = 0
        suppressUntil = .distantPast
    }

    /// Marks the start of an in-app disk write so FSEvents emitted by our own save are suppressed.
    func beginSelfWrite() {
        activeWrites += 1
    }

    /// Marks completion of an in-app disk write and advances the baseline disk snapshot.
    func endSelfWrite(collection: SpeclyCollection) {
        activeWrites = max(0, activeWrites - 1)
        loadedCollection = collection
        suppressUntil = Date().addingTimeInterval(suppressionWindow)
    }

    /// Convenience wrapper when an in-app write has just finished.
    func noteSelfWrite(collection: SpeclyCollection) {
        loadedCollection = collection
        suppressUntil = Date().addingTimeInterval(suppressionWindow)
    }

    /// Updates the known disk baseline after applying a clean reload or resolving conflicts.
    func updateLoadedSnapshot(_ collection: SpeclyCollection) {
        loadedCollection = collection
    }

    private func scheduleEvaluation() {
        debounceTask?.cancel()
        let now = Date()
        let remainingSuppression = max(0, suppressUntil.timeIntervalSince(now))
        let delay = activeWrites > 0
            ? max(suppressionWindow, debounceInterval)
            : max(debounceInterval, remainingSuppression > 0 ? remainingSuppression + 0.05 : 0)

        debounceTask = Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard let self, !Task.isCancelled else { return }
            await self.evaluateDiskChanges()
        }
    }

    private func evaluateDiskChanges() async {
        guard activeWrites == 0, let root = watchedRoot else { return }

        let readResult: Result<SpeclyCollection, Error> = await Task.detached(priority: .utility) {
            Result { try CollectionReader().read(at: root) }
        }.value

        guard !Task.isCancelled, watchedRoot == root, activeWrites == 0 else { return }
        guard case let .success(disk) = readResult else {
            // An outside editor may be mid-save with partial YAML; the next event will re-check cleanly.
            return
        }
        guard let loaded = loadedCollection, let local = localCollectionProvider?() else { return }

        if disk == loaded {
            return
        }

        let diff = ReloadDiffer.diff(loaded: loaded, edited: local, disk: disk)
        guard !diff.isEmpty else { return }

        if diff.conflicts.isEmpty {
            onOutcome?(.cleanReload(diff: diff, disk: disk))
        } else {
            let pending = PendingReloadConflict(
                diff: diff,
                diskCollection: disk,
                localCollection: local,
                detectedAt: Date()
            )
            onOutcome?(.conflict(pending))
        }
    }
}

/// Applies per-item user conflict choices (`keepMine` vs `useDisk`) on top of a `ReloadDiff`.
enum ReloadConflictResolver {
    static func resolve(
        pending: PendingReloadConflict,
        choices: [ReloadItem: ReloadConflictChoice]
    ) -> (collection: SpeclyCollection, needsDiskPersist: Bool) {
        var resolved = pending.diff.merged
        var needsDiskPersist = false

        for conflict in pending.diff.conflicts {
            let choice = choices[conflict.item] ?? .keepMine
            switch choice {
            case .keepMine:
                // `ReloadDiff.merged` already preserves the user's changes for each conflict.
                needsDiskPersist = true
            case .useDisk:
                applyDiskItem(conflict.item, from: pending.diskCollection, into: &resolved)
            }
        }

        return (resolved, needsDiskPersist)
    }

    private static func applyDiskItem(
        _ item: ReloadItem,
        from disk: SpeclyCollection,
        into target: inout SpeclyCollection
    ) {
        switch item.kind {
        case .collection:
            target.format = disk.format
            target.id = disk.id
            target.name = disk.name
            target.description = disk.description
            target.variables = disk.variables
            target.auth = disk.auth
            target.openAPI = disk.openAPI
            target.order = disk.order
            target.scripts = disk.scripts

        case .environment:
            target.environments.removeAll { $0.name == item.path }
            if let diskEnv = disk.environment(named: item.path) {
                target.environments.append(diskEnv)
                target.environments.sort { $0.name < $1.name }
            }

        case .request:
            let segments = item.path.split(separator: "/").map(String.init)
            guard let requestName = segments.last else { return }
            let folderSegments = Array(segments.dropLast())

            removeRequest(named: requestName, in: folderSegments, items: &target.items)
            if let diskEntry = disk.request(at: item.path) {
                upsertRequest(
                    diskEntry.request,
                    into: folderSegments,
                    diskFolders: diskEntry.folders,
                    items: &target.items
                )
            }

        case .folder:
            let segments = item.path.split(separator: "/").map(String.init)
            guard !segments.isEmpty else { return }
            if let diskFolder = findFolder(at: segments, in: disk.items) {
                upsertFolderMetadata(diskFolder, at: segments, items: &target.items)
            } else {
                removeFolderIfEmpty(at: segments, items: &target.items)
            }
        }
    }

    private static func removeRequest(
        named name: String,
        in folderSegments: [String],
        items: inout [CollectionItem]
    ) {
        guard let head = folderSegments.first else {
            items.removeAll { item in
                if case let .request(req) = item { return req.name == name }
                return false
            }
            return
        }
        guard let index = items.firstIndex(where: { item in
            if case let .folder(folder) = item { return folder.name == head }
            return false
        }), case var .folder(folder) = items[index] else {
            return
        }
        removeRequest(named: name, in: Array(folderSegments.dropFirst()), items: &folder.items)
        items[index] = .folder(folder)
    }

    private static func upsertRequest(
        _ request: SpeclyCore.Request,
        into folderSegments: [String],
        diskFolders: [SpeclyCore.Folder],
        items: inout [CollectionItem]
    ) {
        guard let head = folderSegments.first else {
            items.removeAll { item in
                if case let .request(existing) = item { return existing.name == request.name }
                return false
            }
            items.append(.request(request))
            items.sort { $0.entryName < $1.entryName }
            return
        }
        let nextSegments = Array(folderSegments.dropFirst())
        let remainingDiskFolders = Array(diskFolders.dropFirst())

        if let index = items.firstIndex(where: { item in
            if case let .folder(folder) = item { return folder.name == head }
            return false
        }), case var .folder(folder) = items[index] {
            upsertRequest(request, into: nextSegments, diskFolders: remainingDiskFolders, items: &folder.items)
            items[index] = .folder(folder)
        } else {
            var newFolder = diskFolders.first.map { source in
                SpeclyCore.Folder(
                    name: source.name,
                    description: source.description,
                    variables: source.variables,
                    auth: source.auth,
                    order: source.order,
                    items: [],
                    scripts: source.scripts
                )
            } ?? SpeclyCore.Folder(name: head)
            upsertRequest(request, into: nextSegments, diskFolders: remainingDiskFolders, items: &newFolder.items)
            items.append(.folder(newFolder))
            items.sort { $0.entryName < $1.entryName }
        }
    }

    private static func findFolder(at segments: [String], in items: [CollectionItem]) -> SpeclyCore.Folder? {
        guard let head = segments.first else { return nil }
        for item in items {
            if case let .folder(folder) = item, folder.name == head {
                if segments.count == 1 { return folder }
                return findFolder(at: Array(segments.dropFirst()), in: folder.items)
            }
        }
        return nil
    }

    private static func upsertFolderMetadata(
        _ source: SpeclyCore.Folder,
        at segments: [String],
        items: inout [CollectionItem]
    ) {
        guard let head = segments.first else { return }
        if let index = items.firstIndex(where: { item in
            if case let .folder(folder) = item { return folder.name == head }
            return false
        }), case var .folder(folder) = items[index] {
            if segments.count == 1 {
                folder.description = source.description
                folder.variables = source.variables
                folder.auth = source.auth
                folder.order = source.order
                folder.scripts = source.scripts
            } else {
                upsertFolderMetadata(source, at: Array(segments.dropFirst()), items: &folder.items)
            }
            items[index] = .folder(folder)
        } else if segments.count == 1 {
            let emptyCopy = SpeclyCore.Folder(
                name: source.name,
                description: source.description,
                variables: source.variables,
                auth: source.auth,
                order: source.order,
                items: [],
                scripts: source.scripts
            )
            items.append(.folder(emptyCopy))
            items.sort { $0.entryName < $1.entryName }
        }
    }

    private static func removeFolderIfEmpty(at segments: [String], items: inout [CollectionItem]) {
        guard let head = segments.first else { return }
        guard let index = items.firstIndex(where: { item in
            if case let .folder(folder) = item { return folder.name == head }
            return false
        }), case var .folder(folder) = items[index] else {
            return
        }
        if segments.count == 1 {
            if folder.items.isEmpty {
                items.remove(at: index)
            }
        } else {
            removeFolderIfEmpty(at: Array(segments.dropFirst()), items: &folder.items)
            items[index] = .folder(folder)
        }
    }
}
