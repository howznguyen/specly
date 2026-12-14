import Foundation
import SpeclyOpenAPI
import SpeclyTestSupport
import Testing

// Runners for fixtures/openapi/security/ (see its README). Expected values live in the fixture files.

private func report(_ problems: [String], file: String, name: String) {
    for problem in problems {
        Issue.record("\(file) [\(name)] \(problem)")
    }
}

// MARK: Suggestions and proposals (security/suggestions/)

@Test(arguments: OpenAPIFixtures.caseFiles("openapi/security/suggestions"))
func securitySuggestionCases(_ file: String) throws {
    let fixture = try OpenAPIFixtures.load(file)
    let name = fixture["name"]?.stringValue ?? file
    let parsed = try OpenAPIFixtures.spec(fixture["spec"])
    let suggestions = AuthAdvisor.suggestions(for: parsed)
    var actual = JSONObject()
    actual["schemes"] = try OpenAPIFixtures.encode(suggestions.schemes)
    actual["operations"] = try OpenAPIFixtures.encode(suggestions.operations)
    actual["logins"] = try OpenAPIFixtures.encode(suggestions.logins)
    actual["proposals"] = .array(AuthProposals.make(for: parsed).map(describe))
    let expect = fixture["expect"] ?? [:]
    var problems = OpenAPIFixtures.mismatches(expected: expect, actual: .object(actual))
    // `byOperation`: subset checks of single operations, for specs too big to list every operation.
    for item in fixture["byOperation"]?.arrayValue ?? [] {
        guard let method = item["method"]?.stringValue.flatMap(HTTPMethod.init(rawValue:)), let path = item["path"]?.stringValue else {
            problems.append("byOperation entry needs method and path")
            continue
        }
        let found = try suggestions.operation(method: method, path: path).map(OpenAPIFixtures.encode)
        problems += OpenAPIFixtures.mismatches(expected: item, actual: found, at: "/byOperation/\(method.rawValue) \(path)")
    }
    report(problems, file: file, name: name)
}

/// A proposal in the on-disk shape of the auth contract (`type: login`, `request`, `extract`, `apply`, ...).
func describe(_ proposal: AuthProposal) -> JSONNode {
    var out = JSONObject()
    out["id"] = .string(proposal.id)
    out["schemeKey"] = proposal.schemeKey.map(JSONNode.string)
    out["ready"] = .bool(proposal.ready)
    out["openIdConnectUrl"] = proposal.openIdConnectUrl.map(JSONNode.string)
    out["variables"] = .array(proposal.variables.map { ["name": .string($0.name), "secret": .bool($0.secret)] })
    out["auth"] = describe(proposal.auth)
    return .object(out)
}

func describe(_ auth: SuggestedAuth) -> JSONNode {
    func optional(_ text: String?) -> JSONNode { text.map(JSONNode.string) ?? .null }
    switch auth {
    case .none: return ["type": "none"]
    case .inherit: return ["type": "inherit"]
    case .bearer(let token): return ["type": "bearer", "token": .string(token)]
    case .basic(let username, let password): return ["type": "basic", "username": .string(username), "password": .string(password)]
    case .apiKey(let name, let value, let location):
        return ["type": "apiKey", "name": .string(name), "value": .string(value), "in": .string(location.rawValue)]
    case .oauth2(let settings):
        return [
            "type": "oauth2", "grantType": .string(settings.grantType), "authorizationUrl": optional(settings.authorizationURL),
            "tokenUrl": optional(settings.tokenURL),
            "clientId": optional(settings.clientID), "clientSecret": optional(settings.clientSecret), "scope": optional(settings.scope),
            "audience": optional(settings.audience), "clientAuthentication": .string(settings.clientAuthentication.rawValue),
        ]
    case .login(let flow):
        return [
            "type": "login", "request": describe(flow.request),
            "extract": [
                "accessToken": optional(flow.extract.accessToken), "refreshToken": optional(flow.extract.refreshToken),
                "expiresIn": optional(flow.extract.expiresIn),
            ],
            "apply": ["in": .string(flow.apply.location.rawValue), "name": .string(flow.apply.name), "value": .string(flow.apply.value)],
            "refresh": flow.refresh.map(describe) ?? .null,
        ]
    case .awsSigV4(let settings):
        return [
            "type": "awsSigV4", "accessKeyId": .string(settings.accessKeyID),
            "secretAccessKey": .string(settings.secretAccessKey), "sessionToken": optional(settings.sessionToken),
            "region": .string(settings.region), "service": .string(settings.service),
            "addAuthDataTo": .string(settings.addAuthDataTo.rawValue),
        ]
    }
}

func describe(_ request: SuggestedLoginRequest) -> JSONNode {
    let body: JSONNode
    switch request.body {
    case .none: body = ["type": "none"]
    case .json(let content): body = ["type": "json", "content": .string(content)]
    case .formURLEncoded(let fields):
        body = ["type": "form", "fields": .array(fields.map { ["name": .string($0.name), "value": .string($0.value)] })]
    default: body = ["type": "other"]
    }
    return [
        "method": .string(request.method), "url": .string(request.url),
        "headers": .array(request.headers.map { ["name": .string($0.name), "value": .string($0.value)] }), "body": body,
    ]
}

// MARK: WWW-Authenticate (security/challenges/)

@Test(arguments: OpenAPIFixtures.caseFiles("openapi/security/challenges"))
func challengeCases(_ file: String) throws {
    let fixture = try OpenAPIFixtures.load(file)
    for item in fixture["cases"]?.arrayValue ?? [] {
        let header = item["header"]?.stringValue
        let actual = try OpenAPIFixtures.encode(AuthChallenge.parse(header))
        report(OpenAPIFixtures.mismatches(expected: item["expect"] ?? [], actual: actual), file: file, name: header ?? "null")
    }
}

// MARK: OIDC discovery (security/oidc/)

@Test(arguments: OpenAPIFixtures.caseFiles("openapi/security/oidc"))
func oidcCases(_ file: String) async throws {
    let fixture = try OpenAPIFixtures.load(file)
    let name = fixture["name"]?.stringValue ?? file
    guard let input = fixture["input"]?.stringValue.flatMap(URL.init(string:)) else {
        Issue.record("\(file) needs `input`")
        return
    }
    let fetcher = FixtureFetcher(
        server: fixture["server"]?.objectValue ?? JSONObject(),
        unreachable: fixture["unreachable"]?.arrayValue?.compactMap(\.stringValue) ?? [])
    let result = await OIDCDiscovery(fetcher: fetcher).discover(input)
    var actual = JSONObject()
    actual["outcome"] = .string(result.outcome.rawValue)
    actual["documentURL"] = result.documentURL.map { .string($0.absoluteString) }
    actual["configuration"] = try result.configuration.map(OpenAPIFixtures.encode)
    actual["problems"] = try OpenAPIFixtures.encode(result.problems)
    actual["attempts"] = try OpenAPIFixtures.encode(result.attempts)
    var problems = OpenAPIFixtures.mismatches(expected: fixture["expect"] ?? [:], actual: .object(actual))
    // `proposal`: an OpenID Connect proposal from `spec`, filled with the configuration found.
    if let expected = fixture["proposal"], let configuration = result.configuration {
        let parsed = try OpenAPIFixtures.spec(fixture["spec"])
        let proposal = AuthProposals.make(for: parsed).first { $0.openIdConnectUrl != nil }
        problems += OpenAPIFixtures.mismatches(expected: expected, actual: proposal.map { describe($0.filled(with: configuration)) }, at: "/proposal")
    }
    report(problems, file: file, name: name)
}
