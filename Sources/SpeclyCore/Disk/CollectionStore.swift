import Foundation

/// Reads a collection folder from disk.
///
/// Layout: `collection.yaml` at the root, one directory per folder (with an optional `folder.yaml`),
/// one `<name>.yaml` per request, and `environments/<name>.yaml`. Body and upload files go in the root
/// `files/` directory. Hidden entries (starting with `.`) and files that do not end in `.yaml` are ignored.
public struct CollectionReader: Sendable {
    public init() {}

    public func read(at root: URL) throws -> SpeclyCollection {
        let header = try CollectionFiles.decodeCollection(
            try readFile(root.appendingPathComponent(CollectionFiles.collectionFileName), relative: CollectionFiles.collectionFileName))
        let items = try readItems(in: root, relative: "", isRoot: true)
        var envNames = Set<String>()
        var environments: [Environment] = []
        let envDir = root.appendingPathComponent(CollectionFiles.environmentsDirectory, isDirectory: true)
        if isDirectory(envDir) {
            for entry in try listEntries(envDir, relative: CollectionFiles.environmentsDirectory) {
                guard let (name, ext) = CollectionFiles.splitYAMLName(entry) else { continue }
                let rel = CollectionFiles.environmentsDirectory + "/" + entry
                guard envNames.insert(name).inserted else {
                    throw CollectionError(.duplicateName, file: rel, "another file already defines environment '\(name)'")
                }
                let data = try readFile(envDir.appendingPathComponent(entry), relative: rel)
                var env = try CollectionFiles.decodeEnvironment(data, name: name, file: rel)
                env.fileExtension = ext
                environments.append(env)
            }
        }
        return SpeclyCollection(format: header.format, id: header.id, name: header.name, description: header.description,
                                variables: header.variables, auth: header.auth, openAPI: header.openAPI,
                                order: header.order, items: items, environments: environments, scripts: header.scripts)
    }

    private func readItems(in dir: URL, relative: String, isRoot: Bool) throws -> [CollectionItem] {
        var items: [CollectionItem] = []
        var requestNames = Set<String>()
        for entry in try listEntries(dir, relative: relative) {
            let url = dir.appendingPathComponent(entry)
            let rel = relative.isEmpty ? entry : relative + "/" + entry
            if isDirectory(url) {
                if isRoot && (entry == CollectionFiles.environmentsDirectory || entry == CollectionFiles.filesDirectory) { continue }
                var folder = Folder(name: entry)
                let meta = url.appendingPathComponent(CollectionFiles.folderFileName)
                if FileManager.default.fileExists(atPath: meta.path) {
                    let metaRel = rel + "/" + CollectionFiles.folderFileName
                    folder = try CollectionFiles.decodeFolder(try readFile(meta, relative: metaRel), name: entry, file: metaRel)
                }
                folder.items = try readItems(in: url, relative: rel, isRoot: false)
                items.append(.folder(folder))
            } else if let (name, ext) = CollectionFiles.splitYAMLName(entry) {
                if isRoot && entry == CollectionFiles.collectionFileName { continue }
                if !isRoot && entry == CollectionFiles.folderFileName { continue }
                guard requestNames.insert(name).inserted else {
                    throw CollectionError(.duplicateName, file: rel, "another file in this folder already defines request '\(name)'")
                }
                var request = try CollectionFiles.decodeRequest(try readFile(url, relative: rel), name: name, file: rel)
                request.fileExtension = ext
                items.append(.request(request))
            }
        }
        return items.sorted { $0.entryName < $1.entryName }
    }

    private func listEntries(_ dir: URL, relative: String) throws -> [String] {
        do {
            return try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { !$0.hasPrefix(".") }.sorted()
        } catch {
            throw CollectionError(.unreadable, file: relative.isEmpty ? "." : relative, "cannot list directory: \(error.localizedDescription)")
        }
    }

    private func readFile(_ url: URL, relative: String) throws -> Data {
        do {
            return try Data(contentsOf: url)
        } catch {
            throw CollectionError(.unreadable, file: relative, "cannot read file: \(error.localizedDescription)")
        }
    }
}

func isDirectory(_ url: URL) -> Bool {
    var isDir: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
}

/// What a write changed on disk. Paths are relative to the collection root, sorted.
public struct WriteReport: Equatable, Sendable {
    /// Files created or whose bytes changed.
    public var written: [String] = []
    /// Files whose bytes were already identical (left untouched, modification date kept).
    public var unchanged: [String] = []
    /// Collection files removed because the model no longer has them.
    public var removed: [String] = []
}

/// Writes a collection to disk with clean diffs: canonical bytes, and a file is only rewritten
/// when its bytes differ. Collection files (`.yaml`) the model no longer contains are removed;
/// other files (body files, `.gitignore`, `.git`) are never touched.
public struct CollectionWriter: Sendable {
    public init() {}

    /// The full set of files for a collection: relative path to bytes.
    public static func files(for collection: SpeclyCollection) -> [String: Data] {
        var files: [String: Data] = [CollectionFiles.collectionFileName: CollectionFiles.encodeCollection(collection)]
        func add(_ items: [CollectionItem], prefix: String) {
            for item in items {
                switch item {
                case .request(let r):
                    files[prefix + CollectionItem.request(r).entryName] = CollectionFiles.encodeRequest(r)
                case .folder(let f):
                    let dir = prefix + f.name + "/"
                    if let meta = CollectionFiles.encodeFolder(f) { files[dir + CollectionFiles.folderFileName] = meta }
                    add(f.items, prefix: dir)
                }
            }
        }
        add(collection.items, prefix: "")
        for env in collection.environments {
            files[CollectionFiles.environmentsDirectory + "/" + env.fileName] = CollectionFiles.encodeEnvironment(env)
        }
        return files
    }

    /// Folder directories the collection needs (so empty folders survive), relative paths.
    static func directories(for collection: SpeclyCollection) -> [String] {
        var dirs: [String] = []
        func add(_ items: [CollectionItem], prefix: String) {
            for case .folder(let f) in items {
                dirs.append(prefix + f.name)
                add(f.items, prefix: prefix + f.name + "/")
            }
        }
        add(collection.items, prefix: "")
        return dirs
    }

    @discardableResult
    public func write(_ collection: SpeclyCollection, to root: URL) throws -> WriteReport {
        try validateNames(collection)
        var report = WriteReport()
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for dir in Self.directories(for: collection) {
            try fm.createDirectory(at: root.appendingPathComponent(dir, isDirectory: true), withIntermediateDirectories: true)
        }
        let files = Self.files(for: collection)
        for path in files.keys.sorted() {
            // Safe: the key came from the dictionary.
            let data = files[path] ?? Data()
            if try Self.writeIfChanged(data, to: root.appendingPathComponent(path)) {
                report.written.append(path)
            } else {
                report.unchanged.append(path)
            }
        }
        report.removed = try prune(root: root, keep: Set(files.keys), keepDirs: Set(Self.directories(for: collection)))
        return report
    }

    /// Writes `data` to `url` only when the file is missing or its bytes differ. Returns true when it wrote.
    @discardableResult
    public static func writeIfChanged(_ data: Data, to url: URL) throws -> Bool {
        if let existing = try? Data(contentsOf: url), existing == data { return false }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return true
    }

    private func validateNames(_ c: SpeclyCollection) throws {
        func check(_ name: String, at path: String) throws {
            if name.isEmpty || name.hasPrefix(".") || name.contains("/") || name.contains("\\") || name.contains("\0") {
                throw CollectionError(.invalidValue, file: path, "'\(name)' cannot be used as a file name")
            }
        }
        func walk(_ items: [CollectionItem], prefix: String, isRoot: Bool) throws {
            var seen = Set<String>()
            var requestNames = Set<String>()
            for item in items {
                try check(item.name, at: prefix + item.entryName)
                if case .request(let r) = item {
                    if let ext = r.fileExtension, ext != CollectionFiles.alternateExtension {
                        throw CollectionError(.invalidValue, file: prefix + item.entryName, "file extension must be yml or absent")
                    }
                    guard requestNames.insert(r.name).inserted else {
                        throw CollectionError(.duplicateName, file: prefix + item.entryName, "two requests share the name '\(r.name)'")
                    }
                }
                if case .folder(let f) = item, isRoot,
                   f.name == CollectionFiles.environmentsDirectory || f.name == CollectionFiles.filesDirectory {
                    throw CollectionError(.invalidValue, file: f.name, "'\(f.name)' is reserved at the collection root")
                }
                if case .request(let r) = item, (isRoot && r.name == "collection") || (!isRoot && r.name == "folder") {
                    throw CollectionError(.invalidValue, file: prefix + item.entryName, "'\(r.name)' is a reserved request name here")
                }
                guard seen.insert(item.entryName).inserted else {
                    throw CollectionError(.duplicateName, file: prefix + item.entryName, "two items share this name")
                }
                if case .folder(let f) = item { try walk(f.items, prefix: prefix + f.name + "/", isRoot: false) }
            }
        }
        try walk(c.items, prefix: "", isRoot: true)
        var envs = Set<String>()
        for e in c.environments {
            try check(e.name, at: "environments/\(e.fileName)")
            if let ext = e.fileExtension, ext != CollectionFiles.alternateExtension {
                throw CollectionError(.invalidValue, file: "environments/\(e.fileName)", "file extension must be yml or absent")
            }
            guard envs.insert(e.name).inserted else {
                throw CollectionError(.duplicateName, file: "environments/\(e.fileName)", "two environments share this name")
            }
        }
    }

    /// Removes `.yaml` and `.yml` files under collection folders that are not in `keep`, then folder
    /// directories that are no longer in the model and are now empty.
    private func prune(root: URL, keep: Set<String>, keepDirs: Set<String>) throws -> [String] {
        var removed: [String] = []
        let fm = FileManager.default
        func walk(_ dir: URL, relative: String) throws {
            let entries = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            for entry in entries.sorted() where !entry.hasPrefix(".") {
                if relative.isEmpty && entry == CollectionFiles.filesDirectory { continue }
                let url = dir.appendingPathComponent(entry)
                let rel = relative.isEmpty ? entry : relative + "/" + entry
                if isDirectory(url) {
                    try walk(url, relative: rel)
                    let isManaged = rel == CollectionFiles.environmentsDirectory || keepDirs.contains(rel)
                    if !isManaged, ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).isEmpty {
                        try fm.removeItem(at: url)
                    }
                } else if CollectionFiles.splitYAMLName(entry) != nil, !keep.contains(rel) {
                    try fm.removeItem(at: url)
                    removed.append(rel)
                }
            }
        }
        try walk(root, relative: "")
        return removed.sorted()
    }
}
