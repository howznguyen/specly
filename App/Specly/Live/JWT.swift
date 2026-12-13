import Foundation
import SpeclyCore

/// A decoded JSON Web Token payload, for showing claims and expiry. Nothing is verified: the
/// signature is the server's business, and this only displays what the token says.
struct JWT: Sendable {
    /// Claims in token order, values as compact text (`sub: 42`, `scope: read write`).
    let claims: [(name: String, value: String)]
    let expiry: Date?

    /// `nil` when `token` is not three base64url parts with a JSON object in the middle.
    init?(_ token: String) {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let data = Self.base64URL(parts[1]),
              let object = (try? JSONNode.parseJSON(data))?.objectValue else { return nil }
        claims = object.members.map { member in
            (member.key, member.value.stringValue ?? PrettyJSON.compact(member.value))
        }
        let exp = object["exp"]?.doubleValue ?? object["exp"]?.intValue.map(Double.init)
        expiry = exp.map { Date(timeIntervalSince1970: $0) }
    }

    /// `eyJhbGci…k3F9`: enough to recognise a token, never enough to use it.
    static func masked(_ token: String) -> String {
        guard token.count > 14 else { return String(repeating: "•", count: max(token.count, 6)) }
        return token.prefix(8) + "…" + token.suffix(4)
    }

    private static func base64URL(_ text: Substring) -> Data? {
        var base = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base.count % 4 != 0 { base += "=" }
        return Data(base64Encoded: base)
    }
}
