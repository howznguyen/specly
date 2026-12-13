// The dev auth server's OAuth 2 authorization code flow: `GET /oauth/authorize` shows a login form, `POST` checks it
// and sends the browser back to the loopback redirect with a code (or an error); `/oauth/token` checks PKCE.
import Crypto
import Foundation
import NIOHTTP1

/// One issued authorization code. Single use, valid 60 s.
struct DevAuthCode {
    var client: String
    var redirectURI: String
    var challenge: String?
    var user: String
    var scope: String?
    var expires: Date
}

/// Codes issued by `POST /oauth/authorize`. Thread-safe.
final class DevAuthCodes: @unchecked Sendable {
    private let lock = NSLock()
    private var codes: [String: DevAuthCode] = [:]

    func issue(_ code: DevAuthCode) -> String {
        lock.withLock {
            let id = "code-" + UUID().uuidString.lowercased().prefix(18)
            codes[id] = code
            return id
        }
    }

    /// Single use: the code is consumed even when the exchange then fails.
    func consume(_ id: String) -> DevAuthCode? {
        lock.withLock {
            guard let code = codes.removeValue(forKey: id), code.expires > Date() else { return nil }
            return code
        }
    }
}

extension DevAuthRoutes {
    /// Clients without a secret (PKCE required), besides `DevAuthState.clients`.
    static let publicClients: Set<String> = ["specly-desktop"]

    /// A loopback redirect (RFC 8252 section 7.3): `http`, host 127.0.0.1, ::1 or localhost, any port and path.
    static func isLoopbackRedirect(_ text: String) -> Bool {
        guard let c = URLComponents(string: text), c.scheme == "http", let host = c.host?.lowercased(), c.fragment == nil
        else { return false }
        return ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)
    }

    /// `GET` and `POST /oauth/authorize`.
    static func authorize(_ r: DevRequest, _ s: DevAuthState) -> DevReply {
        let p = r.method == "POST" ? r.form : r.query
        let client = p["client_id"] ?? ""
        let redirect = p["redirect_uri"] ?? ""
        // RFC 6749 section 4.1.2.1: a bad client or redirect is never redirected to.
        guard DevAuthState.clients[client] != nil || publicClients.contains(client) else {
            return page(.badRequest, "<h1>Unknown client</h1><p>client_id is not registered.</p>")
        }
        guard isLoopbackRedirect(redirect) else {
            return page(.badRequest, "<h1>Bad redirect_uri</h1><p>Only loopback redirects (http://127.0.0.1:port/...) are allowed.</p>")
        }
        let state = p["state"]
        func back(_ query: [(String, String)]) -> DevReply {
            var items = query
            if let state { items.append(("state", state)) }
            let sep = redirect.contains("?") ? "&" : "?"
            let text = items.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
            return DevReply(status: .found, headers: [("Location", redirect + sep + text), ("Cache-Control", "no-store")])
        }
        guard p["response_type"] == "code" else {
            return back([("error", "unsupported_response_type"), ("error_description", "only response_type=code")])
        }
        let challenge = p["code_challenge"].flatMap { $0.isEmpty ? nil : $0 }
        if let challenge {
            guard p["code_challenge_method"] == "S256" else {
                return back([("error", "invalid_request"), ("error_description", "code_challenge_method must be S256")])
            }
            guard challenge.count == 43 else {
                return back([("error", "invalid_request"), ("error_description", "code_challenge is not a S256 challenge")])
            }
        } else if publicClients.contains(client) {
            return back([("error", "invalid_request"), ("error_description", "PKCE (code_challenge) is required")])
        }
        guard r.method == "POST" else { return form(p, message: nil, status: .ok) }
        if p["action"] == "deny" {
            return back([("error", "access_denied"), ("error_description", "the user denied access")])
        }
        guard let user = login(p["username"], p["password"]) else {
            return form(p, message: "Wrong email or password.", status: .unauthorized)
        }
        let code = s.codes.issue(DevAuthCode(client: client, redirectURI: redirect, challenge: challenge, user: user,
                                             scope: p["scope"], expires: Date().addingTimeInterval(60)))
        return back([("code", code)])
    }

    /// The authorization code grant of `/oauth/token`, after client authentication.
    static func exchangeCode(_ form: [String: String], client: String, _ s: DevAuthState) -> DevReply {
        func invalid(_ why: String) -> DevReply { .json(.badRequest, ["error": "invalid_grant", "error_description": why]) }
        guard let id = form["code"], let code = s.codes.consume(id) else { return invalid("unknown, used or expired code") }
        guard code.client == client else { return invalid("the code was issued to another client") }
        guard form["redirect_uri"] == code.redirectURI else { return invalid("redirect_uri differs from the authorize request") }
        if let challenge = code.challenge {
            guard let verifier = form["code_verifier"], !verifier.isEmpty else { return invalid("code_verifier is missing") }
            let computed = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            guard computed == challenge else { return invalid("code_verifier does not match the code_challenge") }
        }
        let t = s.issue(user: code.user, scope: code.scope, withRefresh: true)
        return .json(.ok, ["access_token": t.access, "token_type": "Bearer", "expires_in": Int(s.tokenTTL),
                           "refresh_token": t.refresh ?? "", "scope": code.scope ?? "items:read"])
    }

    /// The login form. Every authorize parameter goes back as a hidden field.
    static func form(_ p: [String: String], message: String?, status: HTTPResponseStatus) -> DevReply {
        let keep = ["response_type", "client_id", "redirect_uri", "scope", "state", "code_challenge", "code_challenge_method",
                    "audience"]
        let hidden = keep.compactMap { key in
            p[key].map { "<input type=\"hidden\" name=\"\(key)\" value=\"\(html($0))\">" }
        }.joined(separator: "\n")
        let note = message.map { "<p class=\"error\">\(html($0))</p>" } ?? ""
        return page(status, """
            <h1>Sign in to the Specly dev server</h1>
            <p>Client <b>\(html(p["client_id"] ?? ""))</b> asks for <b>\(html(p["scope"] ?? "items:read"))</b>.</p>
            \(note)
            <form method="post" action="/oauth/authorize">
            \(hidden)
            <label>Email <input name="username" value="admin@specly.dev"></label>
            <label>Password <input name="password" type="password"></label>
            <button name="action" value="allow">Sign in</button>
            <button name="action" value="deny">Deny</button>
            </form>
            <p>Accounts: admin@specly.dev / admin-pass, member@specly.dev / member-pass.</p>
            """)
    }

    static func page(_ status: HTTPResponseStatus, _ body: String) -> DevReply {
        let text = "<!doctype html><meta charset=utf-8><title>Specly dev sign-in</title>\n" + body
        return DevReply(status: status, headers: [("Content-Type", "text/html; charset=utf-8"), ("Cache-Control", "no-store")],
                        body: Data(text.utf8))
    }

    static func html(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    /// RFC 3986 unreserved characters kept, everything else percent-encoded.
    static func encode(_ text: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }
}
