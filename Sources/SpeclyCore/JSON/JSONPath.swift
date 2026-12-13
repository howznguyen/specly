import Foundation

/// The small JSONPath subset used to pick tokens out of responses: `$`, `.name`, `[0]`, `['name']` and `["name"]`,
/// in any combination (`$.data.items[0]['access-token']`). Wildcards, filters, slices and `..` are not supported.
public enum JSONPath {
    /// The path as pointer tokens (see ``Pointer``), or nil when it is not in the subset.
    public static func tokens(_ path: String) -> [String]? {
        var chars = Substring(path)
        guard chars.first == "$" else { return nil }
        chars = chars.dropFirst()
        var tokens: [String] = []
        while let c = chars.first {
            if c == "." {
                chars = chars.dropFirst()
                let name = chars.prefix { $0 != "." && $0 != "[" }
                guard !name.isEmpty else { return nil }
                tokens.append(String(name))
                chars = chars.dropFirst(name.count)
            } else if c == "[" {
                chars = chars.dropFirst()
                if let quote = chars.first, quote == "'" || quote == "\"" {
                    chars = chars.dropFirst()
                    guard let end = chars.firstIndex(of: quote) else { return nil }
                    tokens.append(String(chars[..<end]))
                    chars = chars[chars.index(after: end)...]
                } else {
                    let digits = chars.prefix { $0.isASCII && $0.isNumber }
                    guard !digits.isEmpty else { return nil }
                    tokens.append(String(digits))
                    chars = chars.dropFirst(digits.count)
                }
                guard chars.first == "]" else { return nil }
                chars = chars.dropFirst()
            } else {
                return nil
            }
        }
        return tokens
    }
}

extension JSONNode {
    /// The value at a ``JSONPath`` subset path, or nil when the path is invalid or does not exist.
    public func value(atPath path: String) -> JSONNode? {
        guard let tokens = JSONPath.tokens(path) else { return nil }
        return value(at: tokens)
    }

    /// A string, number or boolean as text; nil for objects, arrays and null. Used for extracted tokens.
    public var scalarText: String? {
        switch self {
        case .string(let s): s
        case .int(let i): String(i)
        case .double(let d): d.rounded() == d && abs(d) < 9.0e15 ? String(Int(d)) : String(d)
        case .bool(let b): b ? "true" : "false"
        case .null, .array, .object: nil
        }
    }
}
