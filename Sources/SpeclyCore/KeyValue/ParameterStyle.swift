import Foundation

/// An OpenAPI parameter serialization style (OpenAPI 3 `style`), plus Swagger 2.0's tab-separated format.
public enum ParameterStyle: String, Codable, Sendable, CaseIterable {
    /// Query and cookie default: `id=3&id=4` (explode) or `id=3,4`.
    case form
    /// Query arrays: `id=3%204`.
    case spaceDelimited
    /// Query arrays: `id=3|4`.
    case pipeDelimited
    /// Query objects: `id[role]=admin`.
    case deepObject
    /// Path and header default: `3,4`.
    case simple
    /// Path: `.3,4` or `.3.4`.
    case label
    /// Path: `;id=3,4` or `;id=3;id=4`.
    case matrix
    /// Swagger 2.0 `collectionFormat: tsv` only (OpenAPI 3 has no tab style): `id=3%094`.
    case tabDelimited

    /// The OpenAPI 3 default style for a parameter location (`query`, `path`, `header`, `cookie`).
    public static func defaultStyle(in location: String) -> ParameterStyle {
        location == "path" || location == "header" ? .simple : .form
    }

    /// The OpenAPI 3 default `explode`: true for `form`, false otherwise.
    public var defaultExplode: Bool { self == .form }

    /// The style and explode a Swagger 2.0 `collectionFormat` stands for: `csv` (default), `ssv`, `tsv`, `pipes`,
    /// `multi` (repeated names). Nil for an unknown value.
    public static func swagger2(collectionFormat: String?, location: String) -> (style: ParameterStyle, explode: Bool)? {
        let csv: ParameterStyle = location == "path" || location == "header" ? .simple : .form
        switch collectionFormat ?? "csv" {
        case "csv": return (csv, false)
        case "ssv": return (.spaceDelimited, false)
        case "tsv": return (.tabDelimited, false)
        case "pipes": return (.pipeDelimited, false)
        case "multi": return (.form, true)
        default: return nil
        }
    }

    /// The separator between array items when the value is edited as text: `,` for most styles, a space for
    /// `spaceDelimited`, `|` for `pipeDelimited`, a tab for `tabDelimited`.
    public var editorDelimiter: String {
        switch self {
        case .spaceDelimited: " "
        case .pipeDelimited: "|"
        case .tabDelimited: "\t"
        default: ","
        }
    }
}

/// Serializes parameter values (`JSONNode`) in OpenAPI styles, and splits editor text into array items.
///
/// The rules follow the OpenAPI 3.1 style table (RFC 6570 based). Primitive values are written as their JSON text
/// without quotes (`null` as empty). Pinned by `fixtures/keyvalue/styles.yaml`.
public enum ParameterSerializer {
    /// Query rows for one parameter. Each row's `rawName`/`rawValue` hold the exact URL text, so
    /// ``URLQuery/join(_:)`` writes them as given.
    ///
    /// - `form`: explode `id=3&id=4`, objects `role=admin&firstName=Alex`; not exploded `id=3,4`, `id=role,admin`.
    /// - `spaceDelimited`, `pipeDelimited`, `tabDelimited`: not exploded `id=3%204`, `id=3|4`, `id=3%094`; exploded as `form`.
    /// - `deepObject`: `id[role]=admin`, nested objects `id[a][b]=x`, arrays repeat the key.
    /// - Other styles are path or header styles and are treated as `form`.
    /// - `allowReserved`: the RFC 3986 reserved characters `:/?#[]@!$&'()*+,;=` in values are not encoded.
    public static func query(name: String, value: JSONNode, style: ParameterStyle = .form, explode: Bool? = nil,
                             allowReserved: Bool = false) -> [QueryItem] {
        let explode = explode ?? style.defaultExplode
        let enc: (String) -> String = { allowReserved ? encodeReserved($0) : encodeStrict($0) }
        let encodedName = encodeStrict(name)
        func row(_ rawName: String, _ rawValue: String) -> QueryItem {
            QueryItem(name: URLQuery.decode(rawName), value: URLQuery.decode(rawValue), rawName: rawName, rawValue: rawValue)
        }
        switch value {
        case .array(let items):
            let texts = items.map(primitiveText)
            switch style {
            case .spaceDelimited where !explode: return [row(encodedName, texts.map(enc).joined(separator: "%20"))]
            case .pipeDelimited where !explode: return [row(encodedName, texts.map(enc).joined(separator: "|"))]
            case .tabDelimited where !explode: return [row(encodedName, texts.map(enc).joined(separator: "%09"))]
            case .deepObject: return texts.map { row(encodedName, enc($0)) }
            default:
                if explode { return texts.map { row(encodedName, enc($0)) } }
                return [row(encodedName, texts.map(enc).joined(separator: ","))]
            }
        case .object(let object):
            let members = object.members.map { ($0.key, $0.value) }
            switch style {
            case .deepObject:
                return deepRows(prefix: encodedName, value: value, enc: enc).map { row($0.0, $0.1) }
            case .spaceDelimited where !explode, .pipeDelimited where !explode, .tabDelimited where !explode:
                let sep = style == .pipeDelimited ? "|" : style == .tabDelimited ? "%09" : "%20"
                return [row(encodedName, members.flatMap { [enc($0.0), enc(primitiveText($0.1))] }.joined(separator: sep))]
            default:
                if explode { return members.map { row(encodeStrict($0.0), enc(primitiveText($0.1))) } }
                return [row(encodedName, members.flatMap { [enc($0.0), enc(primitiveText($0.1))] }.joined(separator: ","))]
            }
        default:
            return [row(encodedName, enc(primitiveText(value)))]
        }
    }

    /// The text that replaces `{name}` in a path.
    ///
    /// - `simple`: `5`, `3,4,5`, objects `role,admin` or (explode) `role=admin`.
    /// - `label`: `.5`, `.3,4,5` or (explode) `.3.4.5`, objects `.role,admin` or `.role=admin.firstName=Alex`.
    /// - `matrix`: `;id=5`, `;id=3,4,5` or (explode) `;id=3;id=4`, objects `;id=role,admin` or `;role=admin`;
    ///   an empty value is `;id`.
    /// Values are percent-encoded outside RFC 3986 unreserved characters.
    public static func path(name: String, value: JSONNode, style: ParameterStyle = .simple, explode: Bool = false) -> String {
        expand(name: name, value: value, style: style, explode: explode, encode: encodeStrict)
    }

    /// A header value in the `simple` style (`3,4,5`; objects `role,admin` or, exploded, `role=admin`), not encoded.
    public static func header(value: JSONNode, explode: Bool = false) -> String {
        expand(name: "", value: value, style: .simple, explode: explode, encode: { $0 })
    }

    /// Array items from text typed in an editor, split at the style's ``ParameterStyle/editorDelimiter``.
    /// Items are trimmed of spaces (except for `spaceDelimited`, where runs of spaces separate items); empty text is no
    /// items; empty items between two delimiters are kept.
    public static func items(fromEditorText text: String, style: ParameterStyle, explode: Bool = false) -> [String] {
        if text.isEmpty { return [] }
        switch style {
        case .spaceDelimited:
            return text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        default:
            let delimiter = Character(style.editorDelimiter)
            return text.split(separator: delimiter, omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
        }
    }

    /// The editor text for array items (the reverse of ``items(fromEditorText:style:explode:)``).
    public static func editorText(items: [String], style: ParameterStyle) -> String {
        items.joined(separator: style.editorDelimiter)
    }

    /// A primitive's text: strings as is, numbers and booleans as JSON, `null` empty. Arrays and objects in a primitive
    /// position are written as compact JSON.
    public static func primitiveText(_ v: JSONNode) -> String {
        switch v {
        case .null: ""
        case .bool(let b): b ? "true" : "false"
        case .int(let i): String(i)
        case .double(let d): d.rounded() == d && abs(d) < 1e15 ? String(Int(d)) : String(d)
        case .string(let s): s
        case .array(let items): "[" + items.map(compactJSON).joined(separator: ",") + "]"
        case .object: compactJSON(v)
        }
    }

    // MARK: Internals

    static func expand(name: String, value: JSONNode, style: ParameterStyle, explode: Bool,
                       encode: (String) -> String) -> String {
        let n = encode(name)
        switch value {
        case .array(let items):
            let t = items.map { encode(primitiveText($0)) }
            switch style {
            case .label: return "." + t.joined(separator: explode ? "." : ",")
            case .matrix:
                if t.isEmpty { return ";" + n }
                return explode ? t.map { ";" + n + "=" + $0 }.joined() : ";" + n + "=" + t.joined(separator: ",")
            default: return t.joined(separator: ",")
            }
        case .object(let object):
            let pairs = object.members.map { (encode($0.key), encode(primitiveText($0.value))) }
            switch style {
            case .label:
                return explode ? pairs.map { "." + $0.0 + "=" + $0.1 }.joined()
                    : "." + pairs.flatMap { [$0.0, $0.1] }.joined(separator: ",")
            case .matrix:
                return explode ? pairs.map { ";" + $0.0 + "=" + $0.1 }.joined()
                    : ";" + n + "=" + pairs.flatMap { [$0.0, $0.1] }.joined(separator: ",")
            default:
                return explode ? pairs.map { $0.0 + "=" + $0.1 }.joined(separator: ",")
                    : pairs.flatMap { [$0.0, $0.1] }.joined(separator: ",")
            }
        default:
            let t = encode(primitiveText(value))
            switch style {
            case .label: return "." + t
            case .matrix: return t.isEmpty ? ";" + n : ";" + n + "=" + t
            default: return t
            }
        }
    }

    static func deepRows(prefix: String, value: JSONNode, enc: (String) -> String) -> [(String, String)] {
        switch value {
        case .object(let object):
            return object.members.flatMap { deepRows(prefix: prefix + "[" + encodeStrict($0.key) + "]", value: $0.value, enc: enc) }
        case .array(let items):
            return items.flatMap { deepRows(prefix: prefix, value: $0, enc: enc) }
        default:
            return [(prefix, enc(primitiveText(value)))]
        }
    }

    /// Percent-encodes outside RFC 3986 unreserved characters (templates kept).
    static func encodeStrict(_ s: String) -> String { URLQuery.encode(s, keeping: []) }

    /// Keeps the RFC 3986 reserved characters too (`allowReserved`).
    static func encodeReserved(_ s: String) -> String { URLQuery.encode(s, keeping: Set(":/?#[]@!$&'()*+,;=".utf8)) }

    static func compactJSON(_ v: JSONNode) -> String {
        switch v {
        case .string(let s):
            var out = "\""
            for c in s.unicodeScalars {
                switch c {
                case "\"": out += "\\\""
                case "\\": out += "\\\\"
                case "\n": out += "\\n"
                case "\r": out += "\\r"
                case "\t": out += "\\t"
                default:
                    if c.value < 0x20 { out += "\\u" + String(c.value, radix: 16).leftPadded(to: 4) } else { out.unicodeScalars.append(c) }
                }
            }
            return out + "\""
        case .array(let items): return "[" + items.map(compactJSON).joined(separator: ",") + "]"
        case .object(let o): return "{" + o.members.map { compactJSON(.string($0.key)) + ":" + compactJSON($0.value) }.joined(separator: ",") + "}"
        case .null: return "null"
        default: return primitiveText(v)
        }
    }
}
