import Testing
import Foundation
import Yams
import SpeclyTestSupport
@testable import SpeclyCore

// Runs fixtures/keyvalue/{url-query,styles,bulk-edit,headers}.yaml (see fixtures/keyvalue/README.md).

struct ItemSpec: Codable, Equatable {
    var name: String
    var value: String??
    var enabled: Bool?
    var rawName: String?
    var rawValue: String?

    enum CodingKeys: String, CodingKey { case name, value, enabled, rawName, rawValue }

    // `value: null` (no value) differs from a missing key, so decode it by hand.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        value = c.contains(.value) ? .some(try c.decodeIfPresent(String.self, forKey: .value)) : .none
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled)
        rawName = try c.decodeIfPresent(String.self, forKey: .rawName)
        rawValue = try c.decodeIfPresent(String.self, forKey: .rawValue)
    }

    var item: QueryItem {
        QueryItem(name: name, value: value ?? nil, enabled: enabled ?? true, rawName: rawName, rawValue: rawValue)
    }
}

struct RowSpec: Codable, Equatable {
    var name: String
    var value: String
    var enabled: Bool?
    var parameter: Parameter { Parameter(name: name, value: value, enabled: enabled ?? true) }
}

struct URLQueryCases: Decodable {
    struct Split: Decodable {
        var description: String
        var url: String
        var base: String
        var items: [ItemSpec]
        var fragment: String?
        var emptyQueryMark: Bool?
    }
    struct Join: Decodable {
        var description: String
        var base: String
        var items: [ItemSpec]
        var fragment: String?
        var url: String
    }
    struct Merge: Decodable {
        var description: String
        var parsed: [ItemSpec]
        var previous: [ItemSpec]
        var expected: [ItemSpec]
    }
    struct Edit: Decodable {
        struct SetSpec: Decodable { var index: Int; var name: String?; var value: String?; var enabled: Bool? }
        struct AddSpec: Decodable { var name: String; var value: String? }
        struct Step: Decodable {
            var set: SetSpec?
            var add: AddSpec?
            var remove: Int?
            var typeURL: String?
            var url: String
            var rows: [String]?
        }
        var description: String
        var url: String
        var steps: [Step]
    }
    struct Structured: Decodable {
        var description: String
        var url: String
        var variables: [String: String]?
        var query: [RowSpec]
        var bar: String
    }
    var split: [Split]
    var join: [Join]
    var merge: [Merge]
    var edits: [Edit]
    var structured: [Structured]
}

struct StyleCases: Decodable {
    struct Query: Decodable {
        var description: String
        var name: String
        var value: JSONValue
        var style: ParameterStyle?
        var explode: Bool?
        var allowReserved: Bool?
        var query: String
        var rows: [String]?
    }
    struct Path: Decodable {
        var description: String
        var name: String
        var value: JSONValue
        var style: ParameterStyle?
        var explode: Bool?
        var path: String
    }
    struct Header: Decodable {
        var description: String
        var value: JSONValue
        var explode: Bool?
        var header: String
    }
    struct Editor: Decodable {
        var description: String
        var text: String
        var style: ParameterStyle
        var items: [String]
        var back: String
    }
    struct Swagger2: Decodable {
        var collectionFormat: String?
        var location: String
        var style: ParameterStyle?
        var explode: Bool?
    }
    var query: [Query]
    var path: [Path]
    var header: [Header]
    var editor: [Editor]
    var swagger2: [Swagger2]
}

/// A JSON value from YAML, as a JSONNode (key order kept).
struct JSONValue: Decodable {
    var node: JSONNode
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { node = .null; return }
        if let b = try? c.decode(Bool.self) { node = .bool(b); return }
        if let i = try? c.decode(Int.self) { node = .int(i); return }
        if let d = try? c.decode(Double.self) { node = .double(d); return }
        if let s = try? c.decode(String.self) { node = .string(s); return }
        if let a = try? c.decode([JSONValue].self) { node = .array(a.map(\.node)); return }
        let o = try decoder.container(keyedBy: AnyKey.self)
        node = .object(JSONObject(try o.allKeys.map { ($0.stringValue, try o.decode(JSONValue.self, forKey: $0).node) }))
    }
    struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
}

struct BulkCases: Decodable {
    struct RoundTrip: Decodable { var description: String; var text: String; var rows: [RowSpec] }
    struct Parse: Decodable { var description: String; var text: String; var rows: [RowSpec]; var printed: String }
    struct Paste: Decodable { var description: String; var text: String; var rows: [RowSpec] }
    var roundTrip: [RoundTrip]
    var parse: [Parse]
    var queryString: [Paste]
    var headerBlock: [Paste]
}

struct HeaderCases: Decodable {
    struct Issue: Decodable, Equatable { var row: Int?; var kind: String; var character: String? }
    struct Validate: Decodable { var description: String; var name: String; var value: String; var issues: [Issue] }
    struct Rows: Decodable { var rows: [RowSpec]; var issues: [Issue] }
    struct Control: Decodable { var name: String; var control: String? }
    var validate: [Validate]
    var rows: Rows
    var transportControl: [Control]
}

@Suite("keyvalue: fixtures")
struct KeyValueFixtureTests {
    @Test func urlQuery() throws {
        let spec = try YAMLDecoder().decode(URLQueryCases.self, from: Fixtures.data("keyvalue/url-query.yaml"))
        for c in spec.split {
            let parts = URLQuery.split(c.url)
            #expect(parts.base == c.base, "\(c.description): base")
            #expect(parts.items == c.items.map(\.item), "\(c.description): items \(parts.items)")
            #expect(parts.fragment == c.fragment, "\(c.description): fragment")
            #expect(parts.emptyQueryMark == (c.emptyQueryMark ?? false), "\(c.description): empty query mark")
            #expect(URLQuery.join(parts) == c.url, "\(c.description): round trip gives \(URLQuery.join(parts))")
        }
        for c in spec.join {
            let url = URLQuery.join(URLParts(base: c.base, items: c.items.map(\.item), fragment: c.fragment))
            #expect(url == c.url, "\(c.description): \(url)")
        }
        for c in spec.merge {
            #expect(URLQuery.merge(parsed: c.parsed.map(\.item), previous: c.previous.map(\.item)) == c.expected.map(\.item),
                    "\(c.description)")
        }
        for c in spec.edits {
            var rows = URLQuery.split(c.url).items
            for (i, step) in c.steps.enumerated() {
                let label = "\(c.description) step \(i + 1)"
                if let s = step.set {
                    if let n = s.name { rows[s.index].name = n }
                    if let v = s.value { rows[s.index].value = v }
                    if let e = s.enabled { rows[s.index].enabled = e }
                }
                if let a = step.add { rows.append(QueryItem(name: a.name, value: a.value)) }
                if let r = step.remove { rows.remove(at: r) }
                if let typed = step.typeURL { rows = URLQuery.merge(parsed: URLQuery.split(typed).items, previous: rows) }
                let url = URLQuery.replacingQuery(of: c.url, with: rows)
                #expect(url == step.url, "\(label): \(url)")
                if let expected = step.rows {
                    let shown = rows.map { "\($0.name)=\($0.value ?? "")" + ($0.enabled ? "" : " (off)") }
                    #expect(shown == expected, "\(label): rows \(shown)")
                }
            }
        }
    }

    @Test func structuredBar() throws {
        let spec = try YAMLDecoder().decode(URLQueryCases.self, from: Fixtures.data("keyvalue/url-query.yaml"))
        for c in spec.structured {
            let rows = c.query.map(\.parameter)
            let bar = URLQuery.barText(url: c.url, structured: rows)
            #expect(bar == c.bar, "\(c.description): \(bar)")
            // What a send puts on the wire equals the bar with its templates resolved.
            let vars = (c.variables ?? [:]).sorted { $0.key < $1.key }.map { Variable(name: $0.key, value: $0.value) }
            let collection = SpeclyCollection(name: "bar", variables: vars)
            let request = Request(name: "r", url: c.url, query: rows)
            let resolver = VariableResolver(request: request, folders: [], collection: collection, environment: nil,
                                            secrets: InMemorySecretStore())
            let sent = try resolver.resolveRequest(request, folders: [], collection: collection).url
            #expect(sent == (try resolver.resolve(bar)), "\(c.description): sent \(sent)")
        }
    }

    @Test func styles() throws {
        let spec = try YAMLDecoder().decode(StyleCases.self, from: Fixtures.data("keyvalue/styles.yaml"))
        for c in spec.query {
            let rows = ParameterSerializer.query(name: c.name, value: c.value.node, style: c.style ?? .form, explode: c.explode,
                                                 allowReserved: c.allowReserved ?? false)
            let text = URLQuery.join(URLParts(base: "", items: rows)).dropFirst(rows.isEmpty ? 0 : 1)
            #expect(String(text) == c.query, "\(c.description): \(text)")
            if let expected = c.rows { #expect(rows.map { "\($0.name)=\($0.value ?? "")" } == expected, "\(c.description): rows") }
        }
        for c in spec.path {
            let text = ParameterSerializer.path(name: c.name, value: c.value.node, style: c.style ?? .simple, explode: c.explode ?? false)
            #expect(text == c.path, "\(c.description): \(text)")
        }
        for c in spec.header {
            let text = ParameterSerializer.header(value: c.value.node, explode: c.explode ?? false)
            #expect(text == c.header, "\(c.description): \(text)")
        }
        for c in spec.editor {
            let items = ParameterSerializer.items(fromEditorText: c.text, style: c.style)
            #expect(items == c.items, "\(c.description): \(items)")
            #expect(ParameterSerializer.editorText(items: items, style: c.style) == c.back, "\(c.description): back")
        }
        for c in spec.swagger2 {
            let got = ParameterStyle.swagger2(collectionFormat: c.collectionFormat, location: c.location)
            #expect(got?.style == c.style, "\(c.collectionFormat ?? "nil")")
            if let e = c.explode { #expect(got?.explode == e, "\(c.collectionFormat ?? "nil") explode") }
        }
    }

    @Test func bulkEdit() throws {
        let spec = try YAMLDecoder().decode(BulkCases.self, from: Fixtures.data("keyvalue/bulk-edit.yaml"))
        for c in spec.roundTrip {
            #expect(BulkEdit.print(c.rows.map(\.parameter)) == c.text, "\(c.description): print")
            #expect(BulkEdit.parse(c.text) == c.rows.map(\.parameter), "\(c.description): parse")
        }
        for c in spec.parse {
            let rows = BulkEdit.parse(c.text)
            #expect(rows == c.rows.map(\.parameter), "\(c.description): \(rows)")
            #expect(BulkEdit.print(rows) == c.printed, "\(c.description): printed")
            #expect(BulkEdit.parse(BulkEdit.print(rows)) == rows, "\(c.description): stable")
        }
        for c in spec.queryString {
            #expect(BulkEdit.parseQueryString(c.text) == c.rows.map(\.parameter), "\(c.description): \(BulkEdit.parseQueryString(c.text))")
        }
        for c in spec.headerBlock {
            #expect(BulkEdit.parseHeaderBlock(c.text) == c.rows.map(\.parameter), "\(c.description): \(BulkEdit.parseHeaderBlock(c.text))")
        }
    }

    @Test func headers() throws {
        let spec = try YAMLDecoder().decode(HeaderCases.self, from: Fixtures.data("keyvalue/headers.yaml"))
        func shape(_ list: [HeaderIssue]) -> [HeaderCases.Issue] {
            list.map { HeaderCases.Issue(row: $0.row, kind: $0.kind.rawValue, character: $0.character) }
        }
        for c in spec.validate {
            let got = HeaderValidation.issues(name: c.name, value: c.value)
            #expect(shape(got) == c.issues, "\(c.description): \(got)")
            #expect(got.allSatisfy { !$0.message.isEmpty }, "\(c.description): messages")
        }
        #expect(shape(HeaderValidation.issues(rows: spec.rows.rows.map(\.parameter))) == spec.rows.issues, "rows")
        for c in spec.transportControl {
            #expect(HeaderRules.transportControl(for: c.name)?.rawValue == c.control, "\(c.name)")
        }
    }
}
