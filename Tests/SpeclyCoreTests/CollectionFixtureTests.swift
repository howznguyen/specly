import Testing
import Foundation
import Yams
import SpeclyTestSupport
@testable import SpeclyCore

// Runs the language-neutral cases in fixtures/collection/. Expected values live in the fixture files.

/// Case folders directly under a fixtures subfolder.
func caseDirectories(_ folder: String) -> [String] {
    let dir = Fixtures.url(folder)
    let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
    return names.filter { !$0.hasPrefix(".") && isDir(dir.appendingPathComponent($0)) }.sorted()
}

func isDir(_ url: URL) -> Bool {
    var d: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &d) && d.boolValue
}

/// All `.yaml` and `.yml` files under a directory, as relative path to bytes, skipping the root `files/` folder.
func yamlFiles(under root: URL) -> [String: Data] {
    var out: [String: Data] = [:]
    let fm = FileManager.default
    guard let e = fm.enumerator(atPath: root.path) else { return out }
    while let rel = e.nextObject() as? String {
        if rel.hasPrefix("files/") || rel.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { continue }
        if rel.hasSuffix(".yaml") || rel.hasSuffix(".yml"), let d = fm.contents(atPath: root.appendingPathComponent(rel).path) { out[rel] = d }
    }
    return out
}

/// Sub-directories (relative) under a directory, skipping the root `files/` folder.
func directories(under root: URL) -> [String] {
    var out: [String] = []
    guard let e = FileManager.default.enumerator(atPath: root.path) else { return out }
    while let rel = e.nextObject() as? String {
        if rel == "files" || rel.hasPrefix("files/") { continue }
        if isDir(root.appendingPathComponent(rel)) { out.append(rel) }
    }
    return out.sorted()
}

func tempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("specly-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func copyTree(_ from: URL, to: URL) throws {
    try? FileManager.default.removeItem(at: to)
    try FileManager.default.copyItem(at: from, to: to)
}

/// Pretty, key-sorted JSON text for comparing values with readable diffs.
func canonicalJSON(_ object: Any) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed])
    return String(decoding: data, as: UTF8.self)
}

func canonicalJSON<T: Encodable>(encoding value: T) throws -> String {
    let enc = JSONEncoder()
    enc.outputFormatting = [.sortedKeys]
    return try canonicalJSON(JSONSerialization.jsonObject(with: enc.encode(value), options: [.fragmentsAllowed]))
}

func canonicalJSON(file url: URL) throws -> String {
    try canonicalJSON(JSONSerialization.jsonObject(with: Data(contentsOf: url), options: [.fragmentsAllowed]))
}

/// A YAML fixture file decoded into a JSON-compatible value.
func yamlObject(_ url: URL) throws -> Any {
    try Yams.load(yaml: String(decoding: Data(contentsOf: url), as: UTF8.self)) ?? NSNull()
}

@Suite("collection: read")
struct ReadCases {
    @Test(arguments: caseDirectories("collection/read"))
    func readMatchesExpectedModel(_ name: String) throws {
        let base = Fixtures.url("collection/read/\(name)")
        let model = try CollectionReader().read(at: base.appendingPathComponent("collection"))
        #expect(try canonicalJSON(encoding: model) == canonicalJSON(file: base.appendingPathComponent("expected.json")))
    }

    @Test(arguments: caseDirectories("collection/read"))
    func expectedModelDecodes(_ name: String) throws {
        // The JSON shape is also an input format (core API, other languages): it must decode to the same model.
        let base = Fixtures.url("collection/read/\(name)")
        let decoded = try JSONDecoder().decode(SpeclyCollection.self, from: Data(contentsOf: base.appendingPathComponent("expected.json")))
        #expect(decoded == (try CollectionReader().read(at: base.appendingPathComponent("collection"))))
    }
}

@Suite("collection: round-trip")
struct RoundTripCases {
    /// Every read case is stored in canonical form: reading then writing gives the same bytes and directories.
    @Test(arguments: caseDirectories("collection/read"))
    func writeGivesIdenticalFiles(_ name: String) throws {
        let source = Fixtures.url("collection/read/\(name)/collection")
        let model = try CollectionReader().read(at: source)
        let out = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: out) }
        try CollectionWriter().write(model, to: out)
        let expected = yamlFiles(under: source)
        let actual = yamlFiles(under: out)
        #expect(actual.keys.sorted() == expected.keys.sorted())
        for (path, data) in expected {
            #expect(actual[path].map { String(decoding: $0, as: UTF8.self) } == String(decoding: data, as: UTF8.self), "\(path)")
        }
        #expect(directories(under: out) == directories(under: source))
    }

    /// Writing an unchanged model onto its own folder touches no file.
    @Test(arguments: caseDirectories("collection/read"))
    func unchangedWriteTouchesNothing(_ name: String) throws {
        let copy = try tempDirectory().appendingPathComponent("c")
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        try copyTree(Fixtures.url("collection/read/\(name)/collection"), to: copy)
        let report = try CollectionWriter().write(try CollectionReader().read(at: copy), to: copy)
        #expect(report.written.isEmpty)
        #expect(report.removed.isEmpty)
    }
}

@Suite("collection: normalize")
struct NormalizeCases {
    /// Non-canonical input (comments, other key order, flow style, quoting) is written in canonical form.
    @Test(arguments: caseDirectories("collection/normalize"))
    func writesCanonicalForm(_ name: String) throws {
        let base = Fixtures.url("collection/normalize/\(name)")
        let model = try CollectionReader().read(at: base.appendingPathComponent("input"))
        let out = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: out) }
        try CollectionWriter().write(model, to: out)
        let expected = yamlFiles(under: base.appendingPathComponent("output"))
        let actual = yamlFiles(under: out)
        #expect(actual.keys.sorted() == expected.keys.sorted())
        for (path, data) in expected {
            #expect(actual[path].map { String(decoding: $0, as: UTF8.self) } == String(decoding: data, as: UTF8.self), "\(path)")
        }
    }
}

@Suite("collection: update")
struct UpdateCases {
    /// Writing the model of `after/` onto a copy of `before/` changes exactly the files in `expected.json`.
    @Test(arguments: caseDirectories("collection/update"))
    func writeReportsChanges(_ name: String) throws {
        let base = Fixtures.url("collection/update/\(name)")
        let work = try tempDirectory().appendingPathComponent("c")
        defer { try? FileManager.default.removeItem(at: work.deletingLastPathComponent()) }
        try copyTree(base.appendingPathComponent("before"), to: work)
        let report = try CollectionWriter().write(try CollectionReader().read(at: base.appendingPathComponent("after")), to: work)
        let expected = try JSONSerialization.jsonObject(with: Data(contentsOf: base.appendingPathComponent("expected.json"))) as? [String: [String]]
        #expect(report.written == expected?["written"])
        #expect(report.removed == expected?["removed"])
        #expect(yamlFiles(under: work) == yamlFiles(under: base.appendingPathComponent("after")))
        #expect(directories(under: work) == directories(under: base.appendingPathComponent("after")))
    }
}

@Suite("collection: invalid")
struct InvalidCases {
    @Test(arguments: caseDirectories("collection/invalid"))
    func readFailsWithExpectedError(_ name: String) throws {
        let base = Fixtures.url("collection/invalid/\(name)")
        let expected = try JSONSerialization.jsonObject(with: Data(contentsOf: base.appendingPathComponent("expected-error.json"))) as? [String: String]
        do {
            _ = try CollectionReader().read(at: base.appendingPathComponent("collection"))
            Issue.record("expected an error")
        } catch let e as CollectionError {
            #expect(e.code.rawValue == expected?["code"])
            #expect(e.file == expected?["file"])
            #expect(e.path == expected?["path"] ?? "")
        }
    }
}

@Suite("collection: YAML scalars")
struct ScalarCases {
    struct Case: Decodable { var value: String; var yaml: String }

    /// How a single string value is written, and that it reads back unchanged.
    @Test func scalarsAreWrittenAndReadBack() throws {
        let cases = try YAMLDecoder().decode([Case].self, from: Data(contentsOf: Fixtures.url("collection/yaml-scalars.yaml")))
        #expect(!cases.isEmpty)
        for c in cases {
            let doc = YAMLWriter.document(.mapping([("v", .string(c.value))]))
            #expect(doc == "v: " + c.yaml, "value \(c.value.debugDescription)")
            // Read back with the YAML 1.2 core rules every Specly reader uses: it must be a string, not a bool, number or null.
            let back = try JSONNode.parseYAML(doc)["v"]
            #expect(back == .string(c.value), "value \(c.value.debugDescription)")
        }
    }
}
