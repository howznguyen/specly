import Testing
import Foundation
import Yams
import SpeclyTestSupport
import SpeclyCore
@testable import SpeclyImport

// Runs fixtures/import/postman-reimport/<case>/ (see fixtures/import/README.md).

struct ReimportCase: Decodable {
    struct SourceItem: Decodable, Equatable { var kind: String; var path: String }
    var description: String
    var first: String
    var second: String
    /// The import source after the re-import: Postman item id to where it is.
    var sourceItems: [String: SourceItem]
    /// Expected error kind and message instead of a merge.
    var error: String?
    var message: String?
}

@Suite("Postman re-import fixtures")
struct ReimportFixtureTests {
    static var cases: [String] {
        let dir = Fixtures.url("import/postman-reimport")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0 + "/case.yaml").path) }.sorted()
    }

    @Test(arguments: cases)
    func run(_ name: String) throws {
        let dir = Fixtures.url("import/postman-reimport/\(name)")
        let spec = try decodeYAML(ReimportCase.self, dir.appendingPathComponent("case.yaml"))

        // 1. The first import, written to a folder as the app would.
        let first = try PostmanImport.collection(try Data(contentsOf: dir.appendingPathComponent(spec.first)))
        let root = tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MemorySecrets()
        try first.write(to: root, secretStore: store)
        let source = try #require(try ImportSource.read(at: root))
        #expect(source.base == first.collection)

        // 2. The user's edits: `current/` replaces the collection files (the import source stays).
        let current = try CollectionReader().read(at: dir.appendingPathComponent("current"))
        try CollectionWriter().write(current, to: root)
        #expect(try ImportSource.read(at: root) == source, "the writer keeps the import source")

        // 3. Import the newer export into it.
        let second = try Data(contentsOf: dir.appendingPathComponent(spec.second))
        if let kind = spec.error {
            do {
                _ = try PostmanImport.reimport(second, into: current, source: source)
                Issue.record("\(name): no error")
            } catch let e as ImportError {
                #expect(e.kind.rawValue == kind)
                #expect(e.message == spec.message)
            }
            return
        }
        let result = try PostmanImport.reimport(second, into: try CollectionReader().read(at: root), source: source)
        let expected = try CollectionReader().read(at: dir.appendingPathComponent("expected"))
        #expect(result.collection == expected, "\(name): merged collection")
        if result.collection != expected { PostmanFixtureTests().diff(result.collection, expected) }
        let expectedReport = try decodeYAML(ImportReport.self, dir.appendingPathComponent("report.yaml"))
        #expect(result.report == expectedReport, "\(name): report")
        if result.report.merge != expectedReport.merge { Issue.record("merge: \(String(describing: result.report.merge))") }
        #expect(result.source.items.mapValues { ReimportCase.SourceItem(kind: $0.kind.rawValue, path: $0.path) } == spec.sourceItems)

        // 4. Written: the folder holds the merge, and the next base is this import.
        try result.write(to: root, secretStore: store)
        #expect(try CollectionReader().read(at: root) == result.collection)
        #expect(try ImportSource.read(at: root) == result.source)
    }
}
