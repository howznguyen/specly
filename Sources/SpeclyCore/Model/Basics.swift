/// A named value defined on a request, folder or collection.
///
/// Values may themselves contain `{{name}}` templates; they are resolved when a request is sent.
public struct Variable: Codable, Equatable, Hashable, Sendable {
    /// The name used in `{{name}}` templates.
    public var name: String
    /// The raw (unresolved) value.
    public var value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

/// A name/value pair that can be switched off without deleting it: query parameters, headers, form fields.
public struct Parameter: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var value: String
    /// Disabled parameters are kept in the file but not sent.
    public var enabled: Bool

    public init(name: String, value: String, enabled: Bool = true) {
        self.name = name
        self.value = value
        self.enabled = enabled
    }

    enum CodingKeys: String, CodingKey { case name, value, enabled }

    /// `enabled` may be omitted (true).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        value = try c.decode(String.self, forKey: .value)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}

/// Where an OpenAPI document for the collection comes from.
public struct OpenAPISource: Codable, Equatable, Hashable, Sendable {
    /// A URL (`https://...`) or a path relative to the collection root.
    public var source: String

    public init(source: String) {
        self.source = source
    }
}
