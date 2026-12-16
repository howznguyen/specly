import Testing
import Foundation
import Yams
import SpeclyTestSupport
import SpeclyCore
import SpeclyHTTP
@testable import SpeclyImport

// Runs fixtures/import/curl/{import,export}.yaml (see fixtures/import/README.md).

struct CurlImportCase: Decodable {
    var description: String
    var command: String
    /// The expected request file (collection format), or nil with `error`.
    var request: String?
    var report: [ImportReport.Item]?
    var secretCandidates: [ImportReport.SecretCandidate]?
    var error: String?
}

struct CurlExportCase: Decodable {
    struct Var: Decodable { var name: String; var value: String?; var secret: Bool? }
    var description: String
    var request: String
    var collection: String?
    var environment: [Var]?
    var secrets: [String: String]?
    var reveal: Bool?
    var accessToken: String?
    var singleLine: String
    var multiLine: String
    var placeholders: [String]?
}

@Suite("cURL import and export fixtures")
struct CurlFixtureTests {
    func decodeRequest(_ text: String, name: String = "request") throws -> Request {
        try CollectionFiles.decodeRequest(Data(text.utf8), name: name, file: "\(name).yaml")
    }

    @Test func imports() throws {
        let cases = try decodeYAML([CurlImportCase].self, Fixtures.url("import/curl/import.yaml"))
        #expect(cases.count > 10)
        for c in cases {
            if let error = c.error {
                #expect(throws: ImportError.self, "\(c.description)") { try CurlImport.request(from: c.command) }
                do { _ = try CurlImport.request(from: c.command) } catch let e as ImportError {
                    #expect(e.message == error, "\(c.description)")
                }
                continue
            }
            let got = try CurlImport.request(from: c.command)
            let text = String(decoding: CollectionFiles.encodeRequest(got.request), as: UTF8.self)
            guard let expectedText = c.request else { Issue.record("\(c.description): no expected request"); continue }
            let expected = try decodeRequest(expectedText)
            #expect(got.request == expected, "\(c.description)")
            if got.request != expected { Issue.record("got:\n\(text)") }
            #expect(got.report.items == (c.report ?? []), "\(c.description): report")
            #expect(got.report.secretCandidates == (c.secretCandidates ?? []), "\(c.description): secret candidates")
            #expect(got.report.counts.requests == 1)
        }
    }

    @Test func exports() throws {
        let cases = try decodeYAML([CurlExportCase].self, Fixtures.url("import/curl/export.yaml"))
        #expect(cases.count > 5)
        for c in cases {
            let request = try decodeRequest(c.request)
            var collection = SpeclyCollection(id: "export", name: "Export")
            if let ct = c.collection {
                let header = try CollectionFiles.decodeCollection(Data(("format: 1\nname: Export\nid: export\n" + ct).utf8))
                collection.auth = header.auth
                collection.variables = header.variables
            }
            let env = c.environment.map { vars in
                Environment(name: "dev", variables: vars.map { EnvironmentVariable(name: $0.name, value: $0.value, secret: $0.secret ?? false) })
            }
            let store = MemorySecrets()
            for (k, v) in c.secrets ?? [:] { try store.setSecret(v, for: SecretKey(collection: "export", environment: "dev", name: k)) }
            let dyn = DynamicValues.fixed(now: Date(timeIntervalSince1970: 0), uuids: [])
            func export(_ r: Request, _ col: SpeclyCollection) throws -> (CurlCommand, ResolvedRequest) {
                let (resolved, shown) = try CurlExport.resolved(request: r, folders: [], collection: col, environment: env,
                                                                identity: nil, secrets: store, revealSecrets: c.reveal ?? false,
                                                                accessToken: c.accessToken, dynamic: dyn)
                return (CurlExport.command(resolved, placeholders: shown), resolved)
            }
            let (cmd, resolved) = try export(request, collection)
            #expect(cmd.singleLine == c.singleLine, "\(c.description): single line")
            #expect(cmd.multiLine == c.multiLine, "\(c.description): multi line")
            #expect(cmd.placeholders == (c.placeholders ?? []), "\(c.description): placeholders")

            // Round trip: both forms import to a request that prints the same command and sends the same request.
            for form in [cmd.singleLine, cmd.multiLine] {
                let back = try CurlImport.request(from: form, name: request.name)
                let empty = SpeclyCollection(id: "export", name: "Export")
                let (again, resolvedBack) = try export(back.request, empty)
                #expect(again.singleLine == cmd.singleLine, "\(c.description): print, import, print")
                try expectSameOnWire(resolved, resolvedBack, c.description)
            }
        }
    }

    /// Same method, URL, headers the transport would write (names, values, order) and body bytes.
    func expectSameOnWire(_ a: ResolvedRequest, _ b: ResolvedRequest, _ what: String) throws {
        let options = TransportOptions(multipartBoundary: "BOUNDARY")
        #expect(a.method == b.method, "\(what): method")
        #expect(a.url == b.url, "\(what): url")
        func wire(_ r: ResolvedRequest) throws -> ([String], Data?) {
            let encoded = try? RequestBodyEncoder.encode(r.body, fileRoot: nil, boundary: "BOUNDARY")
            let ct = RequestBodyEncoder.defaultContentType(r.body, boundary: "BOUNDARY")
            let planned = try NIOHTTPTransport.plannedHeaders(for: r, contentType: ct, length: encoded.map { Int64($0.data.count) },
                                                               options: options)
            return (planned.map { "\($0.header.name): \($0.header.value)" }, encoded?.data)
        }
        let (ha, ba) = try wire(a)
        let (hb, bb) = try wire(b)
        // Header order may differ only where a Content-Type row moved into the body type.
        #expect(Set(ha) == Set(hb), "\(what): headers \(ha) vs \(hb)")
        #expect(ha.filter { !$0.lowercased().hasPrefix("content-type:") } == hb.filter { !$0.lowercased().hasPrefix("content-type:") },
                "\(what): header order")
        if let ba, let bb { #expect(ba == bb, "\(what): body bytes") } else { #expect(a.body.typeName == b.body.typeName, "\(what): body") }
    }

    @Test func chromeCopyAsCurlWithUrlFlagAndTrailingBackslashSpaces() throws {
        let command = """
        curl --url 'https://example.com/api/auth/login' \\  
          -H 'accept: application/json' \\
          -H 'content-type: application/json' \\
          -H 'sec-ch-ua: "Chromium";v="158", "Not.A/Brand";v="24", "Google Chrome";v="158"' \\
          -H 'x-requested-with: hm-shop' \\
          --data-raw '{"email":"demo@example.com","password":"secret"}'
        """
        let imported = try CurlImport.request(from: command)
        #expect(imported.request.method == "POST")
        #expect(imported.request.url == "https://example.com/api/auth/login")
        #expect(imported.request.headers.count == 3)
        #expect(imported.request.body == .json("{\"email\":\"demo@example.com\",\"password\":\"secret\"}"))
    }

}
