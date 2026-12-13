import Foundation
import Observation

/// Persists recently opened servers, YAML collection folders, and local OpenAPI spec files
/// in UserDefaults (ephemeral in scripted/test runs via `AppSettings.makeDefaults()`).
@MainActor
@Observable
final class RecentsStore {
    static let shared = RecentsStore()

    enum Kind: String, Codable, Sendable {
        case server
        case folder
        case specFile

        var symbol: String {
            switch self {
            case .server: "globe"
            case .folder: "folder"
            case .specFile: "doc.text"
            }
        }
    }

    struct Entry: Codable, Equatable, Identifiable, Sendable {
        let id: String
        var name: String
        /// Display location: URL string or `~`-abbreviated file path.
        var location: String
        /// Exact target used to reopen: URL string or full file path.
        var target: String
        var kind: Kind
        var statusRaw: String
        var openedAt: Date

        var status: SpecStatus {
            switch statusRaw {
            case "ok": .ok
            case "warn": .warn
            case "bad": .bad
            default: .none
            }
        }

        var recentCollection: RecentCollection {
            RecentCollection(name: name, location: location, status: status, symbol: kind.symbol)
        }
    }

    private static let storageKey = "recents.entries.v1"
    private static let maxEntries = 8

    private let defaults: UserDefaults
    private(set) var entries: [Entry] = []

    init(defaults: UserDefaults = AppSettings.makeDefaults()) {
        self.defaults = defaults
        load()
    }

    var recents: [RecentCollection] {
        entries.map(\.recentCollection)
    }

    /// Looks up the stored entry matching a `RecentCollection` clicked in the Welcome window.
    func entry(matching recent: RecentCollection) -> Entry? {
        entries.first { $0.location == recent.location && $0.name == recent.name }
            ?? entries.first { $0.location == recent.location }
    }

    func recordServer(name: String, url: URL, status: SpecStatus = .none) {
        let target = url.absoluteString
        upsert(Entry(
            id: "server:\(target.lowercased())",
            name: name.isEmpty ? (url.host ?? target) : name,
            location: target,
            target: target,
            kind: .server,
            statusRaw: Self.raw(status),
            openedAt: Date()))
    }

    func recordFolder(name: String, folderURL: URL, status: SpecStatus = .none) {
        let standardized = folderURL.standardizedFileURL.path
        let display = (standardized as NSString).abbreviatingWithTildeInPath
        upsert(Entry(
            id: "folder:\(standardized)",
            name: name.isEmpty ? folderURL.lastPathComponent : name,
            location: display,
            target: standardized,
            kind: .folder,
            statusRaw: Self.raw(status),
            openedAt: Date()))
    }

    func recordSpecFile(name: String, fileURL: URL, status: SpecStatus = .none) {
        let standardized = fileURL.standardizedFileURL.path
        let display = (standardized as NSString).abbreviatingWithTildeInPath
        upsert(Entry(
            id: "spec:\(standardized)",
            name: name.isEmpty ? fileURL.deletingPathExtension().lastPathComponent : name,
            location: display,
            target: standardized,
            kind: .specFile,
            statusRaw: Self.raw(status),
            openedAt: Date()))
    }

    func updateStatus(_ status: SpecStatus, forTarget target: String) {
        guard let index = entries.firstIndex(where: { $0.target == target }) else { return }
        entries[index].statusRaw = Self.raw(status)
        save()
    }

    func remove(id: String) {
        entries.removeAll { $0.id == id }
        save()
    }

    func clear() {
        entries = []
        save()
    }

    private func upsert(_ entry: Entry) {
        entries.removeAll { $0.id == entry.id }
        entries.insert(entry, at: 0)
        if entries.count > Self.maxEntries {
            entries = Array(entries.prefix(Self.maxEntries))
        }
        save()
    }

    private func load() {
        guard let data = defaults.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([Entry].self, from: data) else {
            entries = []
            return
        }
        entries = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    private static func raw(_ status: SpecStatus) -> String {
        switch status {
        case .ok: "ok"
        case .warn: "warn"
        case .bad: "bad"
        case .none: "none"
        }
    }
}
