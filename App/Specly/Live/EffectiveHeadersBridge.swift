import Foundation
import SpeclyAuth
import SpeclyCore
import SpeclyHTTP

/// The headers a live request will really send, with where each comes from: worker-0's live-mode
/// `RequestPreview` (same order and values as NIOHTTPTransport's HTTP/1.1 head), including the
/// Cookie row from the account's jar. REAL version: replaces App/Specly/Live/EffectiveHeadersBridge.swift.
enum EffectiveHeadersBridge {
    /// - Parameters:
    ///   - request: the resolved request without auth (every header is a table row).
    ///   - cookieJar: the identity's session jar, for the Cookie row.
    ///   - specHeaders: names of the rows that came from the spec (and the Accept the app adds).
    static func preview(request: ResolvedRequest, auth: Auth, resolver: VariableResolver?, cookieJar: CookieJar?,
                        tokenState: TokenState?, specHeaders: Set<String>, userAgent: String = "Specly/0.1") async -> [EffectiveHeader] {
        let resolver = resolver ?? VariableResolver(scopes: [], secrets: InMemorySecretStore())
        var options = TransportOptions(timeout: .seconds(30))
        options.cookieJar = cookieJar
        let applied: Auth? = switch auth {
        case .none, .inherit: nil
        default: auth
        }
        let preview: RequestPreview
        do {
            preview = try RequestPreview.make(resolved: request, auth: applied, resolver: resolver, options: options,
                                              tokenState: tokenState, specHeaders: specHeaders)
        } catch {
            // Auth that cannot resolve yet (a secret not set): show the rest, without auth.
            guard let plain = try? RequestPreview.make(resolved: request, auth: nil, resolver: resolver, options: options,
                                                       tokenState: tokenState, specHeaders: specHeaders) else { return [] }
            preview = plain
        }
        // Secrets are never shown here: auth values keep their scheme only.
        return preview.headers.map { header in
            guard header.source == .auth, !header.placeholder else { return header }
            var masked = header
            let lower = header.name.lowercased()
            if lower == "x-amz-date" || lower == "x-amz-content-sha256" {
                return header
            }
            let scheme = header.value.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
            masked.value = ["Bearer", "Basic", "Token", "AWS4-HMAC-SHA256"].contains(scheme) ? scheme + " ••••••" : "••••••"
            return masked
        }
    }
}
