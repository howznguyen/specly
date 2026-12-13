import Foundation
import SpeclyTestSupport
import Testing
import Yams
@testable import SpeclyCore

// Runs fixtures/collection/reload/*.yaml (schema in fixtures/collection/README.md, "reload"). Expected values live in
// the fixture files.

@Test(arguments: ((try? Fixtures.files(in: "collection/reload", ext: "yaml")) ?? []).map(\.lastPathComponent))
func reloadDiffCases(_ file: String) throws {
    let text = String(decoding: try Fixtures.data("collection/reload/\(file)"), as: UTF8.self)
    let spec = try #require(try Yams.load(yaml: text) as? [String: Any])
    let reader = CollectionReader()
    let loadedPath = try #require(spec["loaded"] as? String)
    let diskPath = try #require(spec["disk"] as? String)
    let loaded = try reader.read(at: Fixtures.url("collection/reload/\(loadedPath)"))
    let disk = try reader.read(at: Fixtures.url("collection/reload/\(diskPath)"))
    let edited = try applyEdits(spec["edits"] as? [[String: Any]] ?? [], to: loaded)
    let diff = ReloadDiffer.diff(loaded: loaded, edited: edited, disk: disk)
    let expect = try #require(spec["expect"] as? [String: Any])
    let label = file

    if let v = expect["isEmpty"] as? Bool { #expect(diff.isEmpty == v, "\(label): isEmpty") }
    #expect(diff.added.map(\.description) == (expect["added"] as? [String] ?? []), "\(label): added \(diff.added)")
    #expect(diff.removed.map(\.description) == (expect["removed"] as? [String] ?? []), "\(label): removed \(diff.removed)")
    #expect(diff.keptEdits.map(\.description) == (expect["keptEdits"] as? [String] ?? []), "\(label): keptEdits \(diff.keptEdits)")
    let changed = diff.changed.map { ["item": $0.item.description, "fields": $0.fields] as [String: Any] }
    #expect(canonicalText(changed) == canonicalText(expect["changed"] ?? [Any]()), "\(label): changed \(canonicalText(changed))")
    let conflicts = diff.conflicts.map {
        ["item": $0.item.description, "kind": $0.kind.rawValue, "localFields": $0.localFields, "diskFields": $0.diskFields]
            as [String: Any]
    }
    #expect(canonicalText(conflicts) == canonicalText(expect["conflicts"] ?? [Any]()),
            "\(label): conflicts \(canonicalText(conflicts))")

    let merged = Flat(diff.merged).items
    if let names = expect["mergedItems"] as? [String] {
        #expect(merged.keys.sorted().map(\.description) == names, "\(label): mergedItems \(merged.keys.sorted())")
    }
    for (name, expected) in expect["merged"] as? [String: Any] ?? [:] {
        let item = try #require(reloadItem(name))
        if expected is NSNull {
            #expect(merged[item] == nil, "\(label): \(name) should not be in the merged collection")
            continue
        }
        guard let value = merged[item] else {
            Issue.record("\(label): \(name) missing from the merged collection")
            continue
        }
        let actual = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(value.json), options: [.fragmentsAllowed])
        for problem in subsetProblems(expected, actual, at: name) { Issue.record("\(label): \(problem)") }
    }
}

/// `kind:path`.
private func reloadItem(_ text: String) -> ReloadItem? {
    guard let colon = text.firstIndex(of: ":"), let kind = ReloadItem.Kind(rawValue: String(text[..<colon])) else { return nil }
    return ReloadItem(kind, String(text[text.index(after: colon)...]))
}

/// `set` (fields merged into the item's model JSON; a missing item starts empty) and `remove` (a folder with
/// everything in it).
private func applyEdits(_ edits: [[String: Any]], to loaded: SpeclyCollection) throws -> SpeclyCollection {
    var items = Flat(loaded).items
    for edit in edits {
        if let name = edit["remove"] as? String {
            let item = try #require(reloadItem(name))
            items[item] = nil
            if item.kind == .folder {
                for key in items.keys where key.path.hasPrefix(item.path + "/") { items[key] = nil }
            }
            continue
        }
        let setName = try #require(edit["set"] as? String)
        let item = try #require(reloadItem(setName))
        let leaf = String(item.path.split(separator: "/").last ?? "")
        let seed: Flat.Value = items[item] ?? {
            switch item.kind {
            case .collection: .collection(SpeclyCollection(name: ""))
            case .folder: .folder(Folder(name: leaf))
            case .request: .request(Request(name: leaf, url: ""))
            case .environment: .environment(Environment(name: leaf))
            }
        }()
        let seedData = try JSONEncoder().encode(seed.json)
        var json = try #require(try JSONSerialization.jsonObject(with: seedData) as? [String: Any])
        for (k, v) in edit["fields"] as? [String: Any] ?? [:] { json[k] = v }
        let data = try JSONSerialization.data(withJSONObject: json)
        let d = JSONDecoder()
        switch item.kind {
        case .collection: items[item] = .collection(try d.decode(SpeclyCollection.self, from: data))
        case .folder: items[item] = .folder(try d.decode(Folder.self, from: data))
        case .request: items[item] = .request(try d.decode(Request.self, from: data))
        case .environment: items[item] = .environment(try d.decode(Environment.self, from: data))
        }
    }
    return Flat.build(items, fallback: [])
}

private func canonicalText(_ value: Any) -> String {
    let data = (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])) ?? Data()
    return String(decoding: data, as: UTF8.self)
}

/// Every key of `expected` must be in `actual` with a matching value; arrays have the same length.
private func subsetProblems(_ expected: Any, _ actual: Any, at path: String) -> [String] {
    switch (expected, actual) {
    case let (e as [String: Any], a as [String: Any]):
        return e.flatMap { key, value -> [String] in
            guard let other = a[key] else { return ["\(path).\(key) missing"] }
            return subsetProblems(value, other, at: "\(path).\(key)")
        }
    case let (e as [Any], a as [Any]):
        guard e.count == a.count else { return ["\(path): \(a.count) items, expected \(e.count)"] }
        return zip(e, a).enumerated().flatMap { i, pair in subsetProblems(pair.0, pair.1, at: "\(path)[\(i)]") }
    default:
        return canonicalText(expected) == canonicalText(actual) ? [] : ["\(path): \(canonicalText(actual)), expected \(canonicalText(expected))"]
    }
}
