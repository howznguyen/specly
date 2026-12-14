import Foundation
import SpeclyCore
import SpeclyHTTP

/// Where an effective header comes from.
public enum HeaderSource: String, Codable, Sendable {
    /// A row of the request's headers table.
    case user
    /// A row that came from the spec (named in `specHeaders`).
    case spec
    /// The body encoder: `Content-Type` and `Content-Length`.
    case body
    /// The request's auth (bearer, basic, API key, or a session token).
    case auth
    /// The identity's cookie jar.
    case cookie
    /// Added by the transport: `Host`, `User-Agent`, `Accept`, `Accept-Encoding`.
    case transport
}

/// What the user can do about an effective header.
public enum HeaderControl: String, Codable, Sendable {
    /// It is a table row: edit or disable the row.
    case row
    /// Computed; a row with the same name is sent instead.
    case override
    /// Computed and always sent (`Content-Length`, jar cookies).
    case fixed
}

/// One header that will go out.
public struct EffectiveHeader: Codable, Equatable, Sendable {
    public var name: String
    public var value: String
    public var source: HeaderSource
    public var control: HeaderControl
    /// The value is not final: a session token that is not cached yet (`{{accessToken}}`) or will be renewed, or a
    /// random multipart boundary.
    public var placeholder: Bool
    /// A short note for the UI (for example "signs in when sent", or the jar cookies appended to a Cookie row).
    public var detail: String?

    public init(name: String, value: String, source: HeaderSource, control: HeaderControl, placeholder: Bool = false,
                detail: String? = nil) {
        self.name = name
        self.value = value
        self.source = source
        self.control = control
        self.placeholder = placeholder
        self.detail = detail
    }
}

/// The request as it will go out, without sending it: the URL (with any auth query parameter) and every header, in
/// the order and spelling ``NIOHTTPTransport`` writes for HTTP/1.1. HTTP/2 sends the same list lower-cased after the
/// pseudo-headers, without `Host`, `Connection`, `Transfer-Encoding` and the other connection headers.
///
/// Pinned by `fixtures/keyvalue/effective-headers/`, which compares the preview with the bytes on the wire.
public struct RequestPreview: Codable, Equatable, Sendable {
    public var method: String
    public var url: String
    public var headers: [EffectiveHeader]
    /// The URL holds a session token that is not known yet (`{{accessToken}}` in the query).
    public var urlPlaceholder: Bool
    /// Why the body length is unknown (a body file cannot be read); `Content-Length` is then left out.
    public var bodyError: String?

    public init(method: String, url: String, headers: [EffectiveHeader], urlPlaceholder: Bool = false, bodyError: String? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.urlPlaceholder = urlPlaceholder
        self.bodyError = bodyError
    }

    /// The preview of a collection request, as ``AuthenticatedSender`` would send it.
    ///
    /// - Parameters:
    ///   - identity: as for ``AuthenticatedSender/send(_:folders:collection:environment:identity:options:onEvent:)``.
    ///   - options: the send's transport options; its `cookieJar` should be the session's (``AuthSession/cookieJar``).
    ///   - tokenState: the session's state for the request's session flow (``AuthSession/state(for:)``), if any.
    ///   - specHeaders: header names (any case) whose rows came from the spec.
    public static func make(request: Request, folders: [Folder], collection: SpeclyCollection, environment: Environment?,
                            identity: String?, secrets: SecretStore, options: TransportOptions, tokenState: TokenState?,
                            specHeaders: Set<String> = [], now: Date = Date()) throws -> RequestPreview {
        var chosen: Identity?
        if let name = identity ?? environment?.defaultIdentity {
            guard let found = environment?.identity(named: name) else {
                throw AuthError(.unknownIdentity, "no identity named '\(name)' in environment '\(environment?.name ?? "")'")
            }
            chosen = found
        }
        let resolver = VariableResolver(request: request, folders: folders, collection: collection, environment: environment,
                                        identity: chosen, secrets: secrets)
        // The user's rows, resolved, before auth adds anything.
        let userCount = request.headers.filter(\.enabled).count
        let resolved = try resolver.resolveRequestDeferringSessionAuth(request, folders: folders, collection: collection)
        return try build(resolved.request, userCount: userCount, sessionAuth: resolved.sessionAuth, resolver: resolver,
                         options: options, tokenState: tokenState, specHeaders: specHeaders, now: now)
    }

    /// The preview in live mode (no collection on disk): `request` is the resolved request without auth (every header
    /// is a user or spec row), and `auth` is applied as a send does: static auth (bearer, basic, API key) through
    /// `resolver`, a session flow (login, OAuth 2) with `tokenState`.
    public static func make(resolved request: ResolvedRequest, auth: Auth?, resolver: VariableResolver,
                            options: TransportOptions, tokenState: TokenState?, specHeaders: Set<String> = [],
                            now: Date = Date()) throws -> RequestPreview {
        let userCount = request.headers.count
        var withAuth = request
        var session: Auth?
        if let auth {
            if auth.needsSession || auth.needsSigning { session = auth } else { withAuth = try resolver.applyStaticAuth(auth, to: request) }
        }
        return try build(withAuth, userCount: userCount, sessionAuth: session, resolver: resolver, options: options,
                         tokenState: tokenState, specHeaders: specHeaders, now: now)
    }

    // MARK: Building

    /// As ``AuthSessionOptions/expirySkew``'s default.
    static let skew: Duration = .seconds(5)

    static func build(_ request: ResolvedRequest, userCount: Int, sessionAuth: Auth?, resolver: VariableResolver,
                      options: TransportOptions, tokenState: TokenState?, specHeaders: Set<String>, now: Date) throws -> RequestPreview {
        var out = request
        var tokenNote: String?
        var tokenPending = false
        if case .awsSigV4(let settings)? = sessionAuth {
            let signed = try AWSSigV4Signer.sign(
                out,
                settings: settings,
                resolver: resolver,
                fileRoot: options.fileRoot,
                multipartBoundary: options.multipartBoundary,
                now: now
            )
            out = signed.request
            // Redact session token in previews so temporary STS credentials are never leaked in plaintext.
            out.headers = out.headers.map { header in
                if header.name.caseInsensitiveCompare("X-Amz-Security-Token") == .orderedSame {
                    return HTTPHeader(header.name, "<redacted>")
                }
                return header
            }
            if settings.addAuthDataTo == .query {
                out.url = BugReportExport.redactURL(out.url)
            }
        } else if let flow = sessionAuth, let placement = placement(of: flow) {
            let fresh = tokenState.map { $0.accessToken != nil && $0.isFresh(at: now, skew: skew) } ?? false
            let hasToken = tokenState?.accessToken != nil
            let state = tokenState.flatMap { $0.accessToken == nil ? nil : $0 }
                ?? TokenState(accessToken: sentinel, obtainedAt: now)
            if !hasToken {
                tokenPending = true
                tokenNote = "signs in when sent"
            } else if !fresh {
                tokenPending = true
                tokenNote = "the token has expired; it is renewed when sent"
            }
            if placement.location != .none {
                out = try TokenCalls.apply(placement, state: state, to: out, resolver: resolver)
                if !hasToken { out = showPlaceholder(out) }
            }
        }

        var bodyError: String?
        let planned: [PlannedHeader]
        // Each send picks a new random boundary; plan with a stand-in of the same length (so Content-Length is exact)
        // and show it as <random>.
        var planOptions = options
        let randomBoundary = options.multipartBoundary == nil
        if randomBoundary { planOptions.multipartBoundary = standInBoundary }
        do {
            planned = try NIOHTTPTransport.plannedHeaders(for: out, options: planOptions)
        } catch let e as TransportError where e.path != nil || e.code == .bodyFile {
            bodyError = e.message
            planned = try NIOHTTPTransport.plannedHeaders(
                for: out, contentType: RequestBodyEncoder.defaultContentType(out.body, boundary: options.multipartBoundary ?? standInBoundary),
                length: nil, options: options)
        }
        let spec = Set(specHeaders.map { $0.lowercased() })
        let headers = planned.map { p -> EffectiveHeader in
            var h = p.header
            h.value = h.value.replacingOccurrences(of: standInBoundary, with: "<random>")
            switch p.origin {
            case .host:
                return EffectiveHeader(name: h.name, value: h.value, source: .transport, control: .override, detail: "from the URL")
            case .request(let i) where i < userCount:
                var detail: String?
                if !p.appendedCookies.isEmpty { detail = "cookie jar adds " + p.appendedCookies.joined(separator: "; ") }
                if let control = HeaderRules.transportControl(for: h.name) { detail = [detail, control.note].compactMap { $0 }.joined(separator: ". ") }
                return EffectiveHeader(name: h.name, value: h.value, source: spec.contains(h.name.lowercased()) ? .spec : .user,
                                       control: .row, detail: detail)
            case .request:
                return EffectiveHeader(name: h.name, value: h.value, source: .auth, control: .override,
                                       placeholder: tokenPending && sessionAuth != nil, detail: sessionAuth != nil ? tokenNote : nil)
            case .userAgent, .accept, .acceptEncoding:
                return EffectiveHeader(name: h.name, value: h.value, source: .transport, control: .override)
            case .cookieJar:
                return EffectiveHeader(name: h.name, value: h.value, source: .cookie, control: .fixed, detail: "from the cookie jar")
            case .contentType:
                let multipart = h.value.lowercased().hasPrefix("multipart/")
                return EffectiveHeader(name: h.name, value: h.value, source: .body, control: .override,
                                       placeholder: multipart && randomBoundary,
                                       detail: multipart && randomBoundary ? "a new boundary is chosen for each send" : nil)
            case .contentLength:
                return EffectiveHeader(name: h.name, value: h.value, source: .body, control: .fixed,
                                       detail: HeaderRules.transportControl(for: h.name)?.note)
            }
        }
        return RequestPreview(method: out.method, url: out.url, headers: headers,
                              urlPlaceholder: tokenPending && out.url.contains("{{accessToken}}"), bodyError: bodyError)
    }

    static func placement(of flow: Auth) -> TokenPlacement? {
        switch flow {
        case .login(let f): f.apply
        case .oauth2(let s): s.apply
        default: nil
        }
    }

    /// Stands in for a random multipart boundary (same length as a real one); shown as `<random>`.
    static let standInBoundary = String(repeating: "R", count: RequestBodyEncoder.randomBoundaryLength)

    /// Stands in for a token that is not known yet; shown as `{{accessToken}}` (it is never sent).
    static let sentinel = "SPECLYPREVIEWACCESSTOKEN"

    static func showPlaceholder(_ r: ResolvedRequest) -> ResolvedRequest {
        var out = r
        out.url = r.url.replacingOccurrences(of: sentinel, with: "{{accessToken}}")
        out.headers = r.headers.map { HTTPHeader($0.name, $0.value.replacingOccurrences(of: sentinel, with: "{{accessToken}}")) }
        return out
    }
}
