import Foundation
import SpeclyCore
import SpeclyOpenAPI

/// The spec's auth proposals (`AuthProposals`, from `securitySchemes` and the login guess) for one
/// operation, ready to prefill the Auth editor.
enum LiveAuthSuggestions {
    struct Suggestion: Sendable, Equatable {
        /// The scheme's key in the spec (`bearerLogin`), or the proposal id when it has none.
        let scheme: String
        let auth: Auth
        /// The variables the auth reads, and which are secret.
        let variables: [ProposedVariable]
        /// Where it came from, for the editor's note (`securitySchemes.bearerLogin`).
        let source: String
    }

    /// Proposals for the schemes the operation's `security` names (its own, else the spec's), in
    /// requirement order; a login guess comes before the bearer scheme it fills. Ready ones first.
    static func suggestions(for operation: APIOperation, api: LiveAPI) -> [Suggestion] {
        let requirements = operation.security ?? api.spec.security
        let wanted = requirements.flatMap { $0.schemes.map(\.key) }
        guard !wanted.isEmpty else { return [] }
        let proposals = AuthProposals.make(for: api.parsed)
        let sourceName = api.parsed.document.root["components"] != nil ? "securitySchemes" : "securityDefinitions"
        var out: [Suggestion] = []
        for key in wanted {
            for proposal in proposals where proposal.schemeKey == key && !out.contains(where: { $0.auth == proposal.auth }) {
                out.append(Suggestion(scheme: key, auth: pretty(proposal.auth), variables: proposal.variables, source: "\(sourceName).\(key)"))
            }
        }
        let ready = Set(proposals.filter(\.ready).map { pretty($0.auth) })
        return out.filter { ready.contains($0.auth) } + out.filter { !ready.contains($0.auth) }
    }

    /// The spec's best login flow, for a new Login flow with no scheme to go by.
    static func loginGuess(api: LiveAPI) -> LoginFlow? {
        for proposal in AuthProposals.make(for: api.parsed) {
            if case let .login(flow) = pretty(proposal.auth) { return flow }
        }
        return nil
    }

    /// Pretty-printed, one member per line, so the editor never wraps inside a template.
    static let loginBody = "{\n  \"username\": \"{{username}}\",\n  \"password\": \"{{password}}\"\n}"
    static let refreshBody = "{\n  \"refreshToken\": \"{{refreshToken}}\"\n}"

    /// JSON login and refresh bodies pretty-printed (the proposals write them on one line).
    static func pretty(_ auth: Auth) -> Auth {
        guard case var .login(flow) = auth else { return auth }
        flow.request.body = prettyBody(flow.request.body)
        if let refresh = flow.refresh { flow.refresh?.body = prettyBody(refresh.body) }
        return .login(flow)
    }

    private static func prettyBody(_ body: Body) -> Body {
        guard case let .json(text) = body, let node = try? JSONNode.parseJSON(text) else { return body }
        return .json(PrettyJSON(node).text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
