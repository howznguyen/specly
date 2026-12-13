/// A request body. The same type describes the stored body and, after resolution, the body to send
/// (resolved bodies contain no templates and no disabled fields).
public enum Body: Equatable, Hashable, Sendable {
    case none
    /// JSON text, kept verbatim (not re-formatted).
    case json(String)
    /// `application/x-www-form-urlencoded` fields.
    case formURLEncoded([Parameter])
    /// `multipart/form-data` parts.
    case multipart([MultipartPart])
    /// Any text with an explicit content type (`text/plain` when nil).
    case raw(content: String, contentType: String?)
    /// A file sent as the whole body. The path is relative to the collection root.
    case file(path: String, contentType: String?)
    /// A GraphQL operation with optional JSON variables text and operation name.
    case graphql(query: String, variables: String?, operationName: String?)

    /// The `type:` value used on disk and in JSON.
    public var typeName: String {
        switch self {
        case .none: "none"
        case .json: "json"
        case .formURLEncoded: "form"
        case .multipart: "multipart"
        case .raw: "raw"
        case .file: "file"
        case .graphql: "graphql"
        }
    }
}

/// One part of a multipart body: a text value or a file.
public struct MultipartPart: Codable, Equatable, Hashable, Sendable {
    public enum Content: Equatable, Hashable, Sendable {
        case text(String)
        /// A file path relative to the collection root, and the file name to announce (defaults to the path's last component).
        case file(path: String, filename: String?)
    }

    public var name: String
    public var content: Content
    public var contentType: String?
    public var enabled: Bool

    public init(name: String, content: Content, contentType: String? = nil, enabled: Bool = true) {
        self.name = name
        self.content = content
        self.contentType = contentType
        self.enabled = enabled
    }

    enum CodingKeys: String, CodingKey { case name, value, file, filename, contentType, enabled }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        if let path = try c.decodeIfPresent(String.self, forKey: .file) {
            content = .file(path: path, filename: try c.decodeIfPresent(String.self, forKey: .filename))
        } else {
            content = .text(try c.decode(String.self, forKey: .value))
        }
        contentType = try c.decodeIfPresent(String.self, forKey: .contentType)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        switch content {
        case .text(let v): try c.encode(v, forKey: .value)
        case .file(let p, let f):
            try c.encode(p, forKey: .file)
            try c.encodeIfPresent(f, forKey: .filename)
        }
        try c.encodeIfPresent(contentType, forKey: .contentType)
        try c.encode(enabled, forKey: .enabled)
    }
}

extension Body: Codable {
    enum CodingKeys: String, CodingKey { case type, content, fields, parts, contentType, path, query, variables, operationName }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "none": self = .none
        case "json": self = .json(try c.decode(String.self, forKey: .content))
        case "form": self = .formURLEncoded(try c.decode([Parameter].self, forKey: .fields))
        case "multipart": self = .multipart(try c.decode([MultipartPart].self, forKey: .parts))
        case "raw":
            self = .raw(content: try c.decode(String.self, forKey: .content),
                        contentType: try c.decodeIfPresent(String.self, forKey: .contentType))
        case "file":
            self = .file(path: try c.decode(String.self, forKey: .path),
                         contentType: try c.decodeIfPresent(String.self, forKey: .contentType))
        case "graphql":
            self = .graphql(query: try c.decode(String.self, forKey: .query),
                            variables: try c.decodeIfPresent(String.self, forKey: .variables),
                            operationName: try c.decodeIfPresent(String.self, forKey: .operationName))
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unknown body type '\(type)'")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(typeName, forKey: .type)
        switch self {
        case .none: break
        case .json(let s): try c.encode(s, forKey: .content)
        case .formURLEncoded(let f): try c.encode(f, forKey: .fields)
        case .multipart(let p): try c.encode(p, forKey: .parts)
        case .raw(let s, let t):
            try c.encode(s, forKey: .content)
            try c.encodeIfPresent(t, forKey: .contentType)
        case .file(let p, let t):
            try c.encode(p, forKey: .path)
            try c.encodeIfPresent(t, forKey: .contentType)
        case .graphql(let query, let variables, let operationName):
            try c.encode(query, forKey: .query)
            try c.encodeIfPresent(variables, forKey: .variables)
            try c.encodeIfPresent(operationName, forKey: .operationName)
        }
    }
}
