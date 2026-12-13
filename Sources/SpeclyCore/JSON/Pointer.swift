import Foundation

/// JSON Pointer helpers (RFC 6901), including the URI fragment form used by `$ref` (`#/a/b`),
/// where tokens may also be percent-encoded (`#/paths/~1users~1%7Bid%7D`).
public enum Pointer {
    /// Splits a pointer (`/a/b`) or a fragment (`#/a/b`, percent-encoded or not) into unescaped tokens.
    /// Returns `nil` when the text is not a pointer.
    public static func tokens(_ text: String) -> [String]? {
        var body = Substring(text)
        if body.hasPrefix("#") {
            body = body.dropFirst()
            guard let decoded = String(body).removingPercentEncoding else { return nil }
            body = Substring(decoded)
        }
        if body.isEmpty { return [] }
        guard body.hasPrefix("/") else { return nil }
        return body.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map {
            $0.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
        }
    }

    /// Escapes one token (`~` to `~0`, `/` to `~1`).
    public static func escape(_ token: String) -> String {
        token.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1")
    }

    /// Builds a plain pointer (`/a/b`) from tokens.
    public static func pointer(_ tokens: [String]) -> String {
        tokens.map { "/" + escape($0) }.joined()
    }

    /// Builds a fragment (`#/a/b`) from tokens, not percent-encoded. This is the form findings and the model use.
    public static func fragment(_ tokens: [String]) -> String {
        "#" + pointer(tokens)
    }

    /// Percent-encodes a fragment so it is a valid URI fragment (`{` becomes `%7B`, and so on).
    package static func uriFragment(_ fragment: String) -> String {
        var allowed = CharacterSet.urlFragmentAllowed
        allowed.remove(charactersIn: "%#")
        let body = fragment.hasPrefix("#") ? String(fragment.dropFirst()) : fragment
        return "#" + (body.addingPercentEncoding(withAllowedCharacters: allowed) ?? body)
    }
}

extension JSONNode {
    /// The value at a pointer or fragment, or `nil` if the path does not exist.
    public func value(at pointer: String) -> JSONNode? {
        guard let tokens = Pointer.tokens(pointer) else { return nil }
        return value(at: tokens)
    }

    /// The value at the given unescaped tokens, or `nil` if the path does not exist.
    public func value(at tokens: [String]) -> JSONNode? {
        var current = self
        for token in tokens {
            switch current {
            case .object(let object):
                guard let next = object[token] else { return nil }
                current = next
            case .array(let items):
                guard let index = Int(token), items.indices.contains(index) else { return nil }
                current = items[index]
            default:
                return nil
            }
        }
        return current
    }
}
