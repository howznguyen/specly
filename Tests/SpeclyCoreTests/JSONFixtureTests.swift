import Foundation
import SpeclyTestSupport
import Testing
@testable import SpeclyCore

// Runners for fixtures/json/ (see its README). Expected values live in the fixture files.

private func load(_ name: String) throws -> JSONNode {
    try JSONNode.parseYAML(String(decoding: try Fixtures.data("json/\(name)"), as: UTF8.self))
}

private func queryFiles() -> [String] {
    ((try? Fixtures.files(in: "json", ext: "yaml")) ?? []).map(\.lastPathComponent).filter { $0.hasPrefix("query-") }.sorted()
}

// MARK: Query (query-*.yaml)

@Test(arguments: queryFiles())
func jsonQueryCases(_ file: String) throws {
    let fixture = try load(file)
    for (index, item) in (fixture["cases"]?.arrayValue ?? []).enumerated() {
        let query = item["query"]?.stringValue ?? ""
        let label = "\(file) #\(index) \(item["name"]?.stringValue ?? query)"
        let parsed: JSONQuery
        do {
            parsed = try JSONQuery(query)
        } catch {
            guard let expected = item["error"] else {
                Issue.record("\(label): unexpected error \(error)")
                continue
            }
            if let code = expected["code"]?.stringValue, code != error.code.rawValue {
                Issue.record("\(label): expected code \(code), got \(error.code.rawValue) (\(error.message))")
            }
            if let offset = expected["offset"]?.intValue, offset != error.offset {
                Issue.record("\(label): expected offset \(offset), got \(error.offset) (\(error.message))")
            }
            continue
        }
        if item["error"] != nil {
            Issue.record("\(label): expected an error, the query parsed")
            continue
        }
        let document = item["document"] ?? fixture["document"] ?? .null
        let matches = parsed.matches(in: document)
        let expected = item["expect"]?.arrayValue ?? []
        guard matches.count == expected.count else {
            Issue.record("\(label): expected \(expected.count) matches, got \(matches.count): \(matches.map(\.path))")
            continue
        }
        for (i, (want, got)) in zip(expected, matches).enumerated() {
            if let path = want["path"]?.stringValue, path != got.path { Issue.record("\(label) [\(i)]: path \(got.path), expected \(path)") }
            if let pointer = want["pointer"]?.stringValue, pointer != got.pointer {
                Issue.record("\(label) [\(i)]: pointer \(got.pointer), expected \(pointer)")
            }
            if let value = want.objectValue?["value"], value != got.value {
                Issue.record("\(label) [\(i)]: value \(got.value.jsonText()), expected \(value.jsonText())")
            }
        }
    }
}

// MARK: Format and minify (format.yaml)

@Test func jsonFormatCases() throws {
    let fixture = try load("format.yaml")
    for item in fixture["cases"]?.arrayValue ?? [] {
        let label = item["name"]?.stringValue ?? "?"
        let input = (item["bom"]?.boolValue == true ? "\u{FEFF}" : "") + (item["input"]?.stringValue ?? "")
        let indent = item["indent"]?.intValue ?? 2
        let formatted = JSONText.format(input, indent: indent)
        let minified = JSONText.minify(input)
        if let want = item["format"]?.stringValue {
            #expect(formatted == want, "\(label): format")
        }
        if let want = item["minify"]?.stringValue {
            #expect(minified == want, "\(label): minify")
        }
        if let valid = item["valid"]?.boolValue {
            #expect(JSONText.isValidJSON(input) == valid, "\(label): valid")
        }
        // Idempotent, and each gives the same from the other's output.
        #expect(JSONText.format(formatted, indent: indent) == formatted, "\(label): format twice")
        #expect(JSONText.minify(minified) == minified, "\(label): minify twice")
        #expect(JSONText.format(minified, indent: indent) == formatted, "\(label): format of minified")
        #expect(JSONText.minify(formatted) == minified, "\(label): minify of formatted")
    }
}

// MARK: Parse errors (errors.yaml)

@Test func jsonErrorCases() throws {
    let fixture = try load("errors.yaml")
    for item in fixture["cases"]?.arrayValue ?? [] {
        let label = item["name"]?.stringValue ?? "?"
        let text = (item["bom"]?.boolValue == true ? "\u{FEFF}" : "") + (item["text"]?.stringValue ?? "")
        let error: DocumentReadError?
        do {
            switch item["kind"]?.stringValue {
            case "yaml": _ = try JSONNode.parseYAML(text)
            case "document": _ = try JSONNode.parseDocument(Data(text.utf8))
            default: _ = try JSONNode.parseJSON(text)
            }
            error = nil
        } catch let e {
            error = e
        }
        guard let error else {
            Issue.record("\(label): parsed, expected an error")
            continue
        }
        let expect = item["expect"] ?? [:]
        if let line = expect["line"]?.intValue { #expect(error.line == line, "\(label): line (\(error.message))") }
        if let column = expect["column"]?.intValue { #expect(error.column == column, "\(label): column (\(error.message))") }
        if let offset = expect["offset"]?.intValue { #expect(error.offset == offset, "\(label): offset (\(error.message))") }
        if let message = expect["message"]?.stringValue { #expect(error.message == message, "\(label): message") }
    }
}
