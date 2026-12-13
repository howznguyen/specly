import Yams

/// YAML 1.2 core schema scalar resolution (no `yes`/`no` booleans, no timestamps, no sexagesimal or `0`-prefixed octal).
///
/// The one rule set for every YAML Specly reads: collection files (`YAMLLoader`) and OpenAPI documents
/// (`JSONNode.parseYAML`). Pinned by `fixtures/collection/yaml-scalars.yaml` and `normalize/yaml-1.2-scalars/`.
enum YAMLCore {
    /// The patterns are constants; if one ever failed to compile we fall back to Yams' rules without timestamps.
    nonisolated(unsafe) static let resolver: Resolver = {
        do {
            return Resolver.basic
                .appending(try Resolver.Rule(.null, "^(?:~|null|Null|NULL|)$"))
                .appending(try Resolver.Rule(.bool, "^(?:true|True|TRUE|false|False|FALSE)$"))
                .appending(try Resolver.Rule(.int, "^(?:[-+]?[0-9]+|0o[0-7]+|0x[0-9a-fA-F]+)$"))
                .appending(
                    try Resolver.Rule(
                        .float,
                        "^(?:[-+]?(?:\\.[0-9]+|[0-9]+(?:\\.[0-9]*)?)(?:[eE][-+]?[0-9]+)?|[-+]?\\.(?:inf|Inf|INF)|\\.(?:nan|NaN|NAN))$"
                    ))
        } catch {
            return Resolver.default.removing(.timestamp)
        }
    }()

    static func scalar(_ text: String, tag: String) -> JSONNode {
        switch tag {
        case Tag.Name.null.rawValue: return .null
        case Tag.Name.bool.rawValue: return .bool(text.lowercased() == "true")
        case Tag.Name.int.rawValue:
            if text.hasPrefix("0x"), let value = Int(text.dropFirst(2), radix: 16) { return .int(value) }
            if text.hasPrefix("0o"), let value = Int(text.dropFirst(2), radix: 8) { return .int(value) }
            if let value = Int(text) { return .int(value) }
            if let value = Double(text) { return .double(value) }
            return .string(text)
        case Tag.Name.float.rawValue:
            let lowered = text.lowercased()
            if lowered.hasSuffix(".inf") { return .double(lowered.hasPrefix("-") ? -.infinity : .infinity) }
            if lowered == ".nan" { return .double(.nan) }
            return Double(text).map(JSONNode.double) ?? .string(text)
        default:
            return .string(text)
        }
    }
}
