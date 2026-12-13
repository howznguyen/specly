import Testing
import Foundation
import Yams
import SpeclyTestSupport
import SpeclyCore
import SpeclyAuth
@testable import SpeclyHTTP

// Runs fixtures/keyvalue/effective-headers/*.yaml: the request preview, then the same request sent through
// AuthenticatedSender (or, live, through the session) to the in-process server; the preview must equal the head on the wire.

struct PreviewHeaderSpec: Decodable, Equatable {
    var name: String
    var value: String
    var source: String
    var control: String
    var placeholder: Bool?
    var detail: String?
}

struct PreviewCase: Decodable {
    struct RequestSpec: Decodable {
        var method: String?
        var url: String
        var headers: [Parameter]?
        var query: [Parameter]?
        var auth: Auth?
        var body: Body?
        var request: Request {
            Request(name: "case", method: method ?? "GET", url: url, query: query ?? [], headers: headers ?? [],
                    auth: auth ?? .inherit, body: body ?? .none)
        }
    }
    struct CookieSpec: Decodable { var url: String; var setCookie: [String] }
    struct OptionsSpec: Decodable {
        var multipartBoundary: String?
        var addDefaultHeaders: Bool?
        var decompress: Bool?
    }
    struct Expect: Decodable {
        var url: String?
        var headers: [PreviewHeaderSpec]
        var bodyError: Bool?
        var urlPlaceholder: Bool?
    }

    var description: String
    var server: ServerSpec
    var collectionAuth: Auth?
    var environment: Environment?
    var identity: String?
    var secrets: [String: String]?
    var request: RequestSpec
    /// Live mode: the preview from the resolved request, its auth and the session's token state (no collection).
    var live: Bool?
    var specHeaders: [String]?
    var options: OptionsSpec?
    var cookies: [CookieSpec]?
    var preview: Expect
    /// Send the request and compare the wire with the preview (default true).
    var send: Bool?
    /// After the send: the preview again (with the session's new token state); it must equal the wire too.
    var afterSend: Expect?
}

@Suite("keyvalue: effective headers", .serialized)
struct EffectiveHeadersTests {
    static var files: [String] {
        ((try? Fixtures.files(in: "keyvalue/effective-headers", ext: "yaml")) ?? []).map(\.lastPathComponent)
    }

    @Test(arguments: files)
    func runCase(_ file: String) async throws {
        let text = String(decoding: try Fixtures.data("keyvalue/effective-headers/\(file)"), as: UTF8.self)
        let bootstrap = try YAMLDecoder().decode(PreviewCase.self, from: text)
        let server = try await TestServer.start(bootstrap.server)
        defer { Task { await server.stop() } }
        let authority = "127.0.0.1:\(server.port)"
        let spec = try YAMLDecoder().decode(PreviewCase.self, from: text
            .replacingOccurrences(of: "{{server}}", with: "http://\(authority)")
            .replacingOccurrences(of: "{{authority}}", with: authority))
        server.routes = spec.server.routes ?? []

        let collection = SpeclyCollection(name: "preview", auth: spec.collectionAuth ?? .none)
        let store = InMemorySecretStore(Dictionary(uniqueKeysWithValues: (spec.secrets ?? [:]).map {
            (SecretKey(collection: collection.secretScope, environment: spec.environment?.name ?? "", name: $0.key), $0.value)
        }))
        let pool = ConnectionPool()
        defer { pool.closeAll() }
        let transport = NIOHTTPTransport(pool: pool)
        let sessions = AuthSessions(transport: transport, secrets: store)
        let identityName = spec.identity ?? spec.environment?.defaultIdentity
        let identity = identityName.flatMap { spec.environment?.identity(named: $0) }
        let session = await sessions.session(for: AuthSessionKey(source: collection.secretScope, environment: spec.environment?.name,
                                                                identity: identity?.name))
        for c in spec.cookies ?? [] {
            if let url = URL(string: c.url) { session.cookieJar.store(setCookieHeaders: c.setCookie, from: url) }
        }
        var options = TransportOptions(timeout: .seconds(5), userAgent: "specly-fixtures", fileRoot: Fixtures.url("http/files"))
        options.cookieJar = session.cookieJar
        if let b = spec.options?.multipartBoundary { options.multipartBoundary = b }
        if let v = spec.options?.addDefaultHeaders { options.addDefaultHeaders = v }
        if let v = spec.options?.decompress { options.decompress = v }
        let request = spec.request.request
        let specHeaders = Set(spec.specHeaders ?? [])
        let resolver = VariableResolver(request: request, folders: [], collection: collection, environment: spec.environment,
                                        identity: identity, secrets: store)
        let effectiveAuth = VariableResolver.effectiveAuth(request: request, folders: [], collection: collection)

        func preview() async throws -> RequestPreview {
            let state = effectiveAuth.needsSession ? await session.state(for: effectiveAuth) : nil
            if spec.live == true {
                var bare = request
                bare.auth = .none
                let resolved = try resolver.resolveRequest(bare, folders: [], collection: SpeclyCollection(name: "live"))
                return try RequestPreview.make(resolved: resolved, auth: effectiveAuth, resolver: resolver, options: options,
                                               tokenState: state, specHeaders: specHeaders)
            }
            return try RequestPreview.make(request: request, folders: [], collection: collection, environment: spec.environment,
                                           identity: spec.identity, secrets: store, options: options, tokenState: state,
                                           specHeaders: specHeaders)
        }

        let before = try await preview()
        check(before, spec.preview, label: "\(file) preview")
        guard spec.send ?? true else { return }

        let sent: SentRequest
        if spec.live == true {
            var bare = request
            bare.auth = .none
            let resolved = try resolver.resolveRequest(bare, folders: [], collection: SpeclyCollection(name: "live"))
            let withAuth = try resolver.applyStaticAuth(effectiveAuth, to: resolved)
            sent = try await session.send(withAuth, flow: effectiveAuth.needsSession ? effectiveAuth : nil, resolver: resolver,
                                          options: options).response.sent
        } else {
            let sender = AuthenticatedSender(sessions: sessions, secrets: store)
            sent = try await sender.send(request, folders: [], collection: collection, environment: spec.environment,
                                         identity: spec.identity, options: options).response.sent
        }
        let wire = sent.headers.map { "\($0.name): \($0.value)" }
        let shown = before.headers.map { "\($0.name): \($0.value)" }
        if before.headers.contains(where: \.placeholder) {
            // Not final values: the names, in order, must still match.
            #expect(before.headers.map(\.name) == sent.headers.map(\.name), "\(file): header names \(wire)")
        } else {
            #expect(shown == wire, "\(file): preview differs from the wire\npreview: \(shown)\nwire:    \(wire)")
        }
        if !before.urlPlaceholder { #expect(before.url == sent.url, "\(file): url \(sent.url)") }
        if let after = spec.afterSend {
            let again = try await preview()
            check(again, after, label: "\(file) after send")
            #expect(again.headers.map { "\($0.name): \($0.value)" } == wire, "\(file): after-send preview differs from the wire")
            #expect(again.url == sent.url && !again.urlPlaceholder, "\(file): after-send url \(again.url)")
        }
    }

    func check(_ p: RequestPreview, _ e: PreviewCase.Expect, label: String) {
        let got = p.headers.map {
            PreviewHeaderSpec(name: $0.name, value: $0.value, source: $0.source.rawValue, control: $0.control.rawValue,
                              placeholder: $0.placeholder ? true : nil, detail: $0.detail)
        }
        let expected = e.headers.map { h -> PreviewHeaderSpec in var x = h; if x.placeholder == false { x.placeholder = nil }; return x }
        #expect(got == expected, "\(label): headers\n\(got.map { "\($0)" }.joined(separator: "\n"))")
        if let u = e.url { #expect(p.url == u, "\(label): url \(p.url)") }
        #expect((p.bodyError != nil) == (e.bodyError ?? false), "\(label): body error \(p.bodyError ?? "nil")")
        #expect(p.urlPlaceholder == (e.urlPlaceholder ?? false), "\(label): url placeholder")
    }
}
