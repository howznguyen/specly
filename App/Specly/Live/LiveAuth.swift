import Foundation
import SpeclyAuth
import SpeclyCore

/// One sign-in call made for a send (login, refresh, OAuth 2 token), as the timeline shows it.
struct AuthStep: Identifiable, Sendable {
    let id: Int
    let title: String
    let method: String
    let url: String
    let status: Int
    let ms: Double

    init(index: Int, exchange: AuthExchange) {
        id = index
        switch exchange.kind {
        case .login: title = String(localized: "Sign in")
        case .refresh: title = String(localized: "Refresh token")
        case .token: title = String(localized: "Get token")
        case .discovery: title = String(localized: "Find OAuth endpoints")
        }
        method = exchange.response.sent.method
        url = exchange.response.sent.url
        status = exchange.response.status
        ms = exchange.response.timings.total ?? 0
    }
}

/// Applies auth in live mode. Static auth (bearer, basic, API key) is resolved into the request
/// here; session auth (login flow, OAuth 2) is left to an `AuthSession`.
enum LiveAuth {
    /// The request with static auth applied, and the flow a session must handle (`nil` when none).
    /// Like the core's resolver, auth never replaces a header the request already has.
    static func prepare(_ request: ResolvedRequest, auth: Auth, resolver: VariableResolver) throws -> (ResolvedRequest, Auth?) {
        var request = request
        switch auth {
        case .none, .inherit:
            return (request, nil)
        case let .bearer(token):
            let value = try resolver.resolve(token, location: "auth")
            if !request.headers.contains(named: "Authorization") { request.headers.append(HTTPHeader("Authorization", "Bearer \(value)")) }
        case let .basic(username, password):
            let pair = try resolver.resolve(username, location: "auth") + ":" + resolver.resolve(password, location: "auth")
            if !request.headers.contains(named: "Authorization") {
                request.headers.append(HTTPHeader("Authorization", "Basic " + Data(pair.utf8).base64EncodedString()))
            }
        case let .apiKey(name, value, location):
            let key = try resolver.resolve(name, location: "auth")
            let secret = try resolver.resolve(value, location: "auth")
            switch location {
            case .header: if !request.headers.contains(named: key) { request.headers.append(HTTPHeader(key, secret)) }
            case .query: request.url = VariableResolver.appendQuery([(key, secret)], to: request.url)
            }
        case .oauth2, .login, .awsSigV4:
            return (request, auth)
        }
        return (request, nil)
    }

    /// Plain words for a resolution or auth failure ("Password for admin is not set").
    static func message(for error: Error, identity: String?) -> String {
        if let error = error as? ResolutionError {
            let names = error.issues.map(\.name)
            let who = identity.map { String(localized: " for \($0)") } ?? ""
            if error.issues.contains(where: { $0.kind == .missingSecret }) {
                return String(localized: "\(names.joined(separator: ", "))\(who) is not set. Fill it in on the Auth tab.")
            }
            return error.description
        }
        if let error = error as? AuthError { return error.message }
        return String(describing: error)
    }

    /// The type alone, for the Auth tab label (`Login flow`, `API key`, `OAuth 2`).
    static func shortTitle(_ auth: Auth) -> String {
        switch auth {
        case .none: String(localized: "None")
        case .inherit: String(localized: "Inherit")
        case .bearer: String(localized: "Bearer")
        case .basic: String(localized: "Basic")
        case .apiKey: String(localized: "API key")
        case .oauth2: String(localized: "OAuth 2")
        case .login: String(localized: "Login flow")
        case .awsSigV4: String(localized: "AWS SigV4")
        }
    }

    /// A short label for an auth type, for menus and the inherit line.
    static func title(_ auth: Auth) -> String {
        switch auth {
        case .none: String(localized: "No auth")
        case .inherit: String(localized: "Inherit")
        case .bearer: String(localized: "Bearer token")
        case .basic: String(localized: "Basic")
        case let .apiKey(name, _, location): String(localized: "API key \(name) in \(location == .header ? String(localized: "header") : String(localized: "query"))")
        case .oauth2: String(localized: "OAuth 2 client credentials")
        case .login: String(localized: "Login flow")
        case let .awsSigV4(settings): String(localized: "AWS SigV4 (\(settings.service.isEmpty ? "aws" : settings.service), \(settings.region.isEmpty ? "region" : settings.region))")
        }
    }
}
