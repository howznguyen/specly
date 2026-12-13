import Testing
import Foundation
import Yams
import SpeclyTestSupport
import SpeclyCore
@testable import SpeclyImport

// Runs fixtures/import/postman-scripts/convert.yaml (see fixtures/import/README.md).

struct PostmanScriptFile: Decodable {
    struct Converted: Decodable, Equatable {
        var line: Int
        var capture: CaptureRule?
        var note: String?
    }

    struct Covered: Decodable, Equatable {
        var line: Int
        var status: Int
        var text: String
    }

    struct Expect: Decodable {
        var converted: [Converted]
        var covered: [Covered]
        var kept: String
    }

    struct Case: Decodable {
        var description: String
        var listen: Script.Listen?
        var convert: Bool?
        var exec: String
        var expect: Expect
    }

    var cases: [Case]
}

/// A block of text as script lines: one per text line, without the final line break.
private func lines(_ text: String) -> [String] {
    guard !text.isEmpty else { return [] }
    var out = text.components(separatedBy: "\n")
    if out.last == "" { out.removeLast() }
    return out
}

@Suite("Postman script conversion fixtures")
struct PostmanScriptFixtureTests {
    @Test func convert() throws {
        let file = try YAMLDecoder().decode(PostmanScriptFile.self, from: Fixtures.data("import/postman-scripts/convert.yaml"))
        #expect(!file.cases.isEmpty)
        for c in file.cases {
            let exec = lines(c.exec)
            let r = PostmanScripts.convert(exec, listen: c.listen ?? .test, convert: c.convert ?? true)
            let converted = r.converted.map { PostmanScriptFile.Converted(line: $0.line, capture: $0.capture, note: $0.note) }
            #expect(converted == c.expect.converted, "\(c.description): converted")
            let covered = r.covered.map { PostmanScriptFile.Covered(line: $0.line, status: $0.status, text: $0.text) }
            #expect(covered == c.expect.covered, "\(c.description): covered")
            #expect(r.kept == lines(c.expect.kept), "\(c.description): kept\n\(r.kept.joined(separator: "\n"))")
            // Each converted line is the source line, unchanged; kept lines are the rest, in order.
            for line in r.converted { #expect(line.text == exec[line.line - 1], "\(c.description): line \(line.line) text") }
            let removed = Set(r.converted.map { $0.line - 1 })
            let rest = exec.indices.filter { !removed.contains($0) }.map { exec[$0] }
            #expect(r.kept.isEmpty ? rest.allSatisfy { $0.allSatisfy(\.isWhitespace) } : r.kept == rest,
                    "\(c.description): kept is the script without the converted lines")
            // Every capture is a rule a collection file accepts.
            for rule in r.captures {
                if case .body(let path) = rule.source { #expect((try? JSONQuery(path)) != nil, "\(c.description): \(path)") }
            }
        }
    }
}
