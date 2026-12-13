import Foundation

/// What changed when a collection folder changed on disk (a `git pull`, another editor) while it was open.
///
/// A three-way comparison per item: the collection as it was loaded, the user's in-memory version (loaded plus their
/// unsaved edits) and the collection read again from disk. Items are the collection header, each folder's own
/// settings, each request and each environment, keyed by path; a rename is a removal and an addition.
///
/// ``merged`` is what to show after the reload: the disk version, with every unsaved edit kept. When both sides changed
/// an item it is listed in ``conflicts``; ``merged`` then has the disk version with the fields the user changed taken
/// from the user's version (the user wins where both changed a field; an item deleted on one side follows the user).
/// So no edit is ever lost silently.
public struct ReloadDiff: Equatable, Sendable {
    /// Changed on disk, not edited in memory: the disk version is taken.
    public var added: [ReloadItem]
    public var removed: [ReloadItem]
    public var changed: [ReloadChange]
    /// Both sides changed the item differently. ``merged`` keeps the fields the user changed.
    public var conflicts: [ReloadConflict]
    /// Edited in memory, unchanged on disk: the edit is kept (still unsaved).
    public var keptEdits: [ReloadItem]
    /// The collection after the reload.
    public var merged: SpeclyCollection

    /// True when nothing changed on disk.
    public var isEmpty: Bool { added.isEmpty && removed.isEmpty && changed.isEmpty && conflicts.isEmpty }
}

/// One item of a collection, by kind and path.
public struct ReloadItem: Hashable, Comparable, Sendable, CustomStringConvertible {
    public enum Kind: String, Sendable, Codable, CaseIterable {
        /// `collection.yaml` (path `""`).
        case collection
        /// A folder's own settings (`folder.yaml`), path `users/admin`.
        case folder
        /// A request, path `users/admin/list-items` (no extension).
        case request
        /// An environment, path = its name.
        case environment
    }

    public var kind: Kind
    public var path: String

    public init(_ kind: Kind, _ path: String) {
        self.kind = kind
        self.path = path
    }

    /// `kind:path`, for example `request:users/list-users`.
    public var description: String { kind.rawValue + ":" + path }

    public static func < (a: ReloadItem, b: ReloadItem) -> Bool { a.description < b.description }
}

/// An item changed on disk, with the top-level fields that differ (`url`, `headers`, `auth`).
public struct ReloadChange: Equatable, Sendable {
    public var item: ReloadItem
    public var fields: [String]
}

/// An item both sides changed.
public struct ReloadConflict: Equatable, Sendable {
    public enum Kind: String, Sendable, Codable {
        /// Edited in memory and changed on disk, differently.
        case bothChanged
        /// Edited in memory, deleted on disk.
        case editedRemovedOnDisk
        /// Deleted in memory (not saved yet), changed on disk.
        case removedEditedOnDisk
        /// Added on both sides with different content.
        case bothAdded
    }

    public var item: ReloadItem
    public var kind: Kind
    /// Fields the user changed (compared with the loaded version; for `bothAdded`, with the disk version).
    public var localFields: [String]
    /// Fields changed on disk (compared with the loaded version).
    public var diskFields: [String]
}

public enum ReloadDiffer {
    /// Compares `edited` (the loaded collection plus unsaved edits) and `disk` (read again) against `loaded`.
    public static func diff(loaded: SpeclyCollection, edited: SpeclyCollection, disk: SpeclyCollection) -> ReloadDiff {
        let base = Flat(loaded), local = Flat(edited), remote = Flat(disk)
        var out = ReloadDiff(added: [], removed: [], changed: [], conflicts: [], keptEdits: [], merged: disk)
        var result = remote.items
        for item in Set(base.items.keys).union(local.items.keys).union(remote.items.keys).sorted() {
            let b = base.items[item], l = local.items[item], r = remote.items[item]
            let localChanged = l != b, diskChanged = r != b
            switch (localChanged, diskChanged) {
            case (false, false): continue
            case (false, true):
                if b == nil { out.added.append(item) } else if r == nil { out.removed.append(item) } else {
                    out.changed.append(ReloadChange(item: item, fields: fields(b, r)))
                }
            case (true, false):
                out.keptEdits.append(item)
                result[item] = l
            case (true, true):
                if l == r {
                    // The same change on both sides (the user's edit was pulled, or saved elsewhere): nothing to keep.
                    if b == nil { out.added.append(item) } else if r == nil { out.removed.append(item) } else {
                        out.changed.append(ReloadChange(item: item, fields: fields(b, r)))
                    }
                    continue
                }
                let kind: ReloadConflict.Kind = b == nil ? .bothAdded : r == nil ? .editedRemovedOnDisk
                    : l == nil ? .removedEditedOnDisk : .bothChanged
                let localFields = kind == .bothAdded ? fields(r, l) : fields(b, l)
                out.conflicts.append(ReloadConflict(item: item, kind: kind, localFields: localFields, diskFields: fields(b, r)))
                // Both changed: the disk version with the user's changed fields on top, so fields only the disk changed
                // are taken too. Deleted on one side: the user's side.
                if kind == .bothChanged, let l, let r, let both = r.overlay(localFields, from: l) {
                    result[item] = both
                } else {
                    result[item] = l
                }
            }
        }
        out.merged = Flat.build(result, fallback: [local, base])
        // A folder deleted on disk that still holds a kept edit comes back: that is a conflict, not a removal.
        let kept = Flat(out.merged).items
        for item in out.removed where item.kind == .folder && kept[item] != nil {
            out.removed.removeAll { $0 == item }
            out.conflicts.append(ReloadConflict(item: item, kind: .editedRemovedOnDisk, localFields: [],
                                                diskFields: fields(base.items[item], nil)))
        }
        out.conflicts.sort { $0.item < $1.item }
        return out
    }

    /// Top-level JSON fields that differ, sorted. An item on one side only: every field of the other. A folder's or the
    /// collection's `items` (and `environments`) are items of their own, never fields.
    static func fields(_ a: Flat.Value?, _ b: Flat.Value?) -> [String] {
        let ja = a?.json.objectValue, jb = b?.json.objectValue
        let keys = Set(ja?.members.map(\.key) ?? []).union(jb?.members.map(\.key) ?? []).subtracting(["items", "environments"])
        return keys.filter { ja?[$0] != jb?[$0] }.sorted()
    }
}

/// A collection as one map of items, and back.
struct Flat {
    /// One item's own content (a folder or the collection without its items, an environment, a request).
    enum Value: Equatable {
        case collection(SpeclyCollection)
        case folder(Folder)
        case request(Request)
        case environment(Environment)

        /// This value with `fields` (top-level JSON keys) taken from `other`, a value of the same kind.
        func overlay(_ fields: [String], from other: Value) -> Value? {
            guard case .object(let mine) = json, case .object(let theirs) = other.json else { return nil }
            var members: [(String, JSONNode)] = mine.members.filter { !fields.contains($0.key) }.map { ($0.key, $0.value) }
            for key in fields { if let v = theirs[key] { members.append((key, v)) } }
            guard let data = try? JSONEncoder().encode(JSONNode.object(JSONObject(members))) else { return nil }
            let d = JSONDecoder()
            switch self {
            case .collection: return (try? d.decode(SpeclyCollection.self, from: data)).map(Value.collection)
            case .folder: return (try? d.decode(Folder.self, from: data)).map(Value.folder)
            case .request: return (try? d.decode(Request.self, from: data)).map(Value.request)
            case .environment: return (try? d.decode(Environment.self, from: data)).map(Value.environment)
            }
        }

        /// The model JSON, for field comparison.
        var json: JSONNode {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data: Data?
            switch self {
            case .collection(let c): data = try? encoder.encode(c)
            case .folder(let f): data = try? encoder.encode(f)
            case .request(let r): data = try? encoder.encode(r)
            case .environment(let e): data = try? encoder.encode(e)
            }
            return data.flatMap { try? JSONNode.parseJSON($0) } ?? .null
        }
    }

    var items: [ReloadItem: Value] = [:]

    init(_ c: SpeclyCollection) {
        var header = c
        header.items = []
        header.environments = []
        items[ReloadItem(.collection, "")] = .collection(header)
        for e in c.environments { items[ReloadItem(.environment, e.name)] = .environment(e) }
        add(c.items, prefix: "")
    }

    private mutating func add(_ list: [CollectionItem], prefix: String) {
        for entry in list {
            switch entry {
            case .request(let r): items[ReloadItem(.request, prefix + r.name)] = .request(r)
            case .folder(let f):
                var own = f
                own.items = []
                items[ReloadItem(.folder, prefix + f.name)] = .folder(own)
                add(f.items, prefix: prefix + f.name + "/")
            }
        }
    }

    /// The collection made of `items`. A folder needed by a kept item but gone from `items` comes back with its
    /// settings from the first of `fallback` that has it (else empty), so a kept request always has a place.
    static func build(_ items: [ReloadItem: Value], fallback: [Flat]) -> SpeclyCollection {
        var root: SpeclyCollection
        if case .collection(let c)? = items[ReloadItem(.collection, "")] {
            root = c
        } else if let c = fallback.lazy.compactMap({ f -> SpeclyCollection? in
            if case .collection(let c)? = f.items[ReloadItem(.collection, "")] { return c } else { return nil }
        }).first {
            root = c
        } else {
            root = SpeclyCollection(name: "")
        }
        var folders: [String: Folder] = [:]
        var requests: [String: [Request]] = [:]
        func folder(_ path: String) -> Folder {
            let key = ReloadItem(.folder, path)
            for source in [items] + fallback.map(\.items) {
                if case .folder(let f)? = source[key] { return f }
            }
            return Folder(name: String(path.split(separator: "/").last ?? ""))
        }
        func ensure(_ path: String) {
            guard !path.isEmpty, folders[path] == nil else { return }
            folders[path] = folder(path)
            ensure(parent(path))
        }
        var environments: [Environment] = []
        for (item, value) in items {
            switch value {
            case .collection: break
            case .environment(let e): environments.append(e)
            case .folder: ensure(item.path)
            case .request(let r):
                let p = parent(item.path)
                ensure(p)
                requests[p, default: []].append(r)
            }
        }
        func children(of path: String) -> [CollectionItem] {
            var list: [CollectionItem] = (requests[path] ?? []).map { .request($0) }
            for (p, f) in folders where parent(p) == path {
                var full = f
                full.items = children(of: p)
                list.append(.folder(full))
            }
            return list.sorted { $0.entryName < $1.entryName }
        }
        root.items = children(of: "")
        root.environments = environments.sorted { $0.name < $1.name }
        return root
    }

    static func parent(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }
}
