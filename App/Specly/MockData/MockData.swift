import Foundation

/// Mock content for the prototype, taken from the HTML mock (`docs/mock/index.html`).
enum MockData {
    static let collectionName = "Acme API"
    static let serverURL = "localhost:3000"
    static let specFile = "openapi.json"

    // MARK: Collection

    static let groups: [RequestGroup] = [
        RequestGroup(tag: "Users", items: [
            RequestItem(id: "listUsers", method: .GET, path: "/users", status: .ok),
            RequestItem(id: "getUser", method: .GET, path: "/users/{id}", status: .none),
            RequestItem(id: "createUser", method: .POST, path: "/users", status: .ok),
            RequestItem(id: "updateUser", method: .PATCH, path: "/users/{id}", status: .ok),
            RequestItem(id: "deleteUser", method: .DELETE, path: "/users/{id}", status: .none),
        ]),
        RequestGroup(tag: "Orders", items: [
            RequestItem(id: "listOrders", method: .GET, path: "/orders", status: .ok),
            RequestItem(id: "getOrder", method: .GET, path: "/orders/{id}", status: .warn),
            RequestItem(id: "createOrder", method: .POST, path: "/orders", status: .ok),
            RequestItem(id: "legacyExport", method: .GET, path: "/orders/export-legacy", status: .none),
        ]),
        RequestGroup(tag: "Auth", items: [
            RequestItem(id: "login", method: .POST, path: "/auth/login", status: .ok),
            RequestItem(id: "refresh", method: .POST, path: "/auth/refresh", status: .ok),
            RequestItem(id: "me", method: .GET, path: "/auth/me", status: .ok),
        ]),
    ]

    /// The collection after the spec change is applied: new avatar upload, legacy export gone,
    /// `GET /users` marked as changed.
    static let groupsAfterSpecChange: [RequestGroup] = groups.map { group in
        var group = group
        switch group.tag {
        case "Users":
            group.items = group.items.map { item in
                var item = item
                if item.id == "listUsers" { item.isChanged = true }
                return item
            }
            group.items.insert(
                RequestItem(id: "uploadAvatar", method: .POST, path: "/users/{id}/avatar", status: .none, isNew: true),
                at: 2)
        case "Orders":
            group.items.removeAll { $0.id == "legacyExport" }
        default:
            break
        }
        return group
    }

    static let environments = [
        EnvironmentItem(name: "local"),
        EnvironmentItem(name: "staging"),
        EnvironmentItem(name: "production", isProduction: true),
    ]

    static let identities = [
        IdentityItem(name: "admin", detail: String(localized: "admin@acme.dev · token expires in 54 min")),
        IdentityItem(name: "member", detail: String(localized: "an@acme.dev · token expires in 12 min")),
        IdentityItem(name: "guest", detail: String(localized: "not signed in")),
        IdentityItem(name: "shop-b", detail: String(localized: "owner@shopb.dev · other tenant")),
    ]

    // MARK: Request (GET /users/{id})

    struct ParamRow: Identifiable {
        let enabled: Bool
        let name: String
        let value: String
        /// Shown as a tooltip on the from-spec icon, not as a sub-line.
        let hint: String
        var isSecret = false
        var fromSpec = true
        var id: String { name }
    }

    static let params = [
        ParamRow(enabled: true, name: "userId", value: "42", hint: String(localized: "From spec: path · integer · required")),
        ParamRow(enabled: false, name: "include", value: "profile,teams", hint: String(localized: "From spec: query · enum: profile, teams")),
    ]

    static let headers = [
        ParamRow(enabled: true, name: "Authorization", value: "Bearer {{token}}", hint: String(localized: "From spec: securitySchemes.bearerAuth"), isSecret: true),
        ParamRow(enabled: true, name: "Accept", value: "application/json", hint: String(localized: "From spec: produces application/json")),
    ]

    // MARK: Responses

    static let matchingBody = """
    {
      "id": 42,
      "email": "an@acme.dev",
      "name": "Nguyễn An",
      "avatar": "https://cdn.acme.dev/u/42.png",
      "role": "member",
      "createdAt": "2026-11-02T08:14:00Z",
      "teams": [
        { "id": 7, "name": "Core" },
        { "id": 12, "name": "Billing" }
      ]
    }
    """

    /// Drifting body. Line 4 is a ghost line standing in for the missing field.
    static let driftingBody = """
    {
      "id": "42",
      "email": "an@acme.dev",
      "name": "Nguyễn An",
      // "avatar" missing (required by spec)
      "role": "owner",
      "createdAt": "2026-11-02T08:14:00Z",
      "teams": [
        { "id": 7, "name": "Core" },
        { "id": 12, "name": "Billing" }
      ]
    }
    """

    static let responseHeaders: [(String, String)] = [
        ("content-type", "application/json; charset=utf-8"),
        ("content-length", "214"),
        ("date", "Fri, 27 Nov 2026 03:41:09 GMT"),
        ("etag", "W/\"d6-9f1c2b\""),
        ("x-request-id", "req_7f3c9b21"),
        ("cache-control", "no-store"),
        ("vary", "Accept-Encoding"),
        ("server", "acme-api/2.14"),
        ("connection", "keep-alive"),
    ]

    static let shortTimeline = [
        TimelinePhase(kind: .dns, title: String(localized: "DNS lookup"), ms: 0),
        TimelinePhase(kind: .connect, title: String(localized: "TCP connect"), ms: 2),
        TimelinePhase(kind: .tls, title: String(localized: "TLS handshake"), ms: 0),
        TimelinePhase(kind: .send, title: String(localized: "Send request"), ms: 1),
        TimelinePhase(kind: .wait, title: String(localized: "Wait for server (TTFB)"), ms: 33),
        TimelinePhase(kind: .download, title: String(localized: "Download response"), ms: 3),
    ]

    static func response(for mode: BackendMode) -> ResponseDisplay {
        switch mode {
        case .matching:
            ResponseDisplay(
                statusCode: 200, statusText: "OK", durationMs: 38, sizeBytes: 214, httpVersion: "HTTP/1.1",
                body: matchingBody, annotations: [], issues: [], headers: responseHeaders,
                timeline: shortTimeline, checkedAgainst: "GET /users/{id} → 200 → User")
        case .drifting:
            ResponseDisplay(
                statusCode: 200, statusText: "OK", durationMs: 41, sizeBytes: 198, httpVersion: "HTTP/1.1",
                body: driftingBody,
                annotations: [
                    LineAnnotation(line: 1, kind: .mismatch, note: String(localized: "spec: integer")),
                    LineAnnotation(line: 4, kind: .missing, note: String(localized: "missing required field")),
                    LineAnnotation(line: 5, kind: .mismatch, note: String(localized: "not in enum")),
                ],
                issues: [
                    SpecIssue(field: "id", message: String(localized: "spec says integer, got \"42\" (string)")),
                    SpecIssue(field: "avatar", message: String(localized: "missing, but required by spec")),
                    SpecIssue(field: "role", message: String(localized: "\"owner\" is not in enum [admin, member]")),
                ],
                headers: responseHeaders, timeline: shortTimeline,
                checkedAgainst: "GET /users/{id} → 200 → User")
        }
    }

    // MARK: Spec changed

    static let specChanges = [
        SpecChange(kind: .added, method: .POST, path: "/users/{id}/avatar",
                   summary: String(localized: "New endpoint. Creates a request with a sample multipart body from the schema."),
                   keptNote: nil),
        SpecChange(kind: .changed, method: .GET, path: "/users",
                   summary: String(localized: "Query param page is now cursor. Adds limit (integer, default 20)."),
                   keptNote: String(localized: "Keeps your edits: header X-Debug, variable {{teamId}} in the query.")),
        SpecChange(kind: .removed, method: .GET, path: "/orders/export-legacy",
                   summary: String(localized: "No longer in the spec. The request moves to the Archived folder, the file is not deleted."),
                   keptNote: String(localized: "Keeps the test script you wrote for this request.")),
    ]

    // MARK: Drift

    static let driftRows = [
        DriftRow(field: "id", spec: "integer · required", actual: "\"42\"", result: .mismatch, label: String(localized: "Wrong type")),
        DriftRow(field: "avatar", spec: "string · format uri · required", actual: String(localized: "missing"), result: .mismatch, label: String(localized: "Missing")),
        DriftRow(field: "role", spec: "enum: admin, member", actual: "\"owner\"", result: .mismatch, label: String(localized: "Not in enum")),
        DriftRow(field: "createdAt", spec: "string · format date-time", actual: "\"02/11/2026 08:14\"", result: .warning, label: String(localized: "Wrong format")),
        DriftRow(field: "internalNote", spec: String(localized: "not in spec"), actual: "\"VIP, call first\"", result: .warning, label: String(localized: "Unknown field")),
        DriftRow(field: "email", spec: "string · format email · required", actual: "\"an@acme.dev\"", result: .match, label: String(localized: "Match")),
        DriftRow(field: "name", spec: "string · required", actual: "\"Nguyễn An\"", result: .match, label: String(localized: "Match")),
        DriftRow(field: "teams[].id", spec: "integer", actual: "[7, 12]", result: .match, label: String(localized: "Match")),
        DriftRow(field: "teams[].name", spec: "string", actual: "[\"Core\", \"Billing\"]", result: .match, label: String(localized: "Match")),
    ]

    // MARK: Timeline (POST /orders on staging)

    static let orderTimeline = [
        TimelinePhase(kind: .dns, title: String(localized: "DNS lookup"), ms: 12),
        TimelinePhase(kind: .connect, title: String(localized: "TCP connect"), ms: 21),
        TimelinePhase(kind: .tls, title: String(localized: "TLS handshake"), ms: 38),
        TimelinePhase(kind: .send, title: String(localized: "Send request"), ms: 4),
        TimelinePhase(kind: .wait, title: String(localized: "Wait for server (TTFB)"), ms: 214),
        TimelinePhase(kind: .download, title: String(localized: "Download response"), ms: 23),
    ]

    static let orderRequestHead = """
    POST /orders HTTP/2
    host: staging.acme.dev
    content-type: application/json
    authorization: Bearer eyJhbGciOi… (Keychain)
    user-agent: Specly/0.1
    idempotency-key: 7f3c…b21
    content-length: 86

    {"userId":42,"items":[{"sku":"TSHIRT-M","qty":2}],"note":null}
    """

    static let getUserRequestHead = """
    GET /users/42 HTTP/1.1
    host: localhost:3000
    accept: application/json
    authorization: Bearer eyJhbGciOi… (Keychain · member)
    user-agent: Specly/0.1
    accept-encoding: gzip, br
    """

    static let connectionFacts: [(String, String)] = [
        (String(localized: "Protocol"), "HTTP/2 · TLS 1.3 · h2 (ALPN)"),
        (String(localized: "IP"), "104.21.43.241:443"),
        (String(localized: "Certificate"), "*.acme.dev · Let's Encrypt R11"),
        (String(localized: "Expires"), "14/02/2027"),
        (String(localized: "Reused connection"), String(localized: "no")),
        (String(localized: "System proxy"), String(localized: "none")),
    ]

    // MARK: Open server

    static let probes = [
        ProbeStep(path: "/openapi.json", outcome: .found(String(localized: "OpenAPI 3.1 · 12 endpoints")), ms: 18),
        ProbeStep.notFound("/swagger.json", 404, ms: 6),
        ProbeStep.notFound("/v3/api-docs", 404, ms: 5),
        ProbeStep.notFound("/docs/openapi.json", 404, ms: 5),
        ProbeStep.notFound("/api-json", 404, ms: 4),
    ]

    // MARK: Welcome

    /// Live mode: public sample APIs to try from the welcome window.
    static let liveSamples = [
        RecentCollection(name: "Swagger Petstore", location: "https://petstore.swagger.io/", status: .none, symbol: "globe"),
        RecentCollection(name: "Petstore 3 (OpenAPI 3)", location: "https://petstore3.swagger.io/", status: .none, symbol: "globe"),
    ]

    static let recents = [
        RecentCollection(name: "Acme API", location: "~/code/acme/api · git main", status: .bad, symbol: "folder"),
        RecentCollection(name: "Payments", location: "~/code/pay/collection · git", status: .ok, symbol: "folder"),
        RecentCollection(name: "Stripe (shared)", location: String(localized: "iCloud · shared by Minh"), status: .ok, symbol: "icloud"),
        RecentCollection(name: "Scratch", location: String(localized: "App library"), status: .none, symbol: "tray"),
    ]
}
