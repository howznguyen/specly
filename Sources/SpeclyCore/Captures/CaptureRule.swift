import Foundation

/// Saves a value from a response as a variable ("save from response"), so a later request can use it:
/// `POST /pet` answers `{"id": 12}` and `GET /pet/{{petId}}` sends 12. Stored in a request's `captures:` list.
///
/// JSON and YAML shape (flat): `{name, body: "$.id"}`, `{name, header: Location}`, `{name, status: true}` or
/// `{name, cookie: session}`, plus `scope` (default `run`), `secret` (default false), `enabled` (default true) and
/// `when` (default `success`). Defaults are omitted when written.
public struct CaptureRule: Codable, Equatable, Hashable, Sendable {
    /// Where the value comes from.
    public enum Source: Equatable, Hashable, Sendable {
        /// A JSONPath query on the JSON body (the ``JSONQuery`` dialect). The first match is taken.
        case body(String)
        /// A response header, by name (case-insensitive).
        case header(String)
        /// The status code, as text.
        case status
        /// A cookie the response sets (`Set-Cookie`), by name.
        case cookie(String)
    }

    /// Where the value is stored.
    public enum Scope: String, Codable, Hashable, Sendable {
        /// The active environment (its file, or the secret store for secrets).
        case environment
        /// The active identity of the environment.
        case identity
        /// In memory until the app quits. Never written anywhere.
        case run
    }

    /// Which responses the rule runs on.
    public enum When: String, Codable, Hashable, Sendable {
        /// Only 2xx, so an error response never overwrites a good value.
        case success
        /// Any status.
        case always
    }

    /// The variable name.
    public var name: String
    public var source: Source
    public var scope: Scope
    /// Store as a secret: in the secret store for `environment` and `identity`, masked in memory for `run`.
    public var secret: Bool
    public var enabled: Bool
    public var when: When

    public init(name: String, source: Source, scope: Scope = .run, secret: Bool = false, enabled: Bool = true,
                when: When = .success) {
        self.name = name
        self.source = source
        self.scope = scope
        self.secret = secret
        self.enabled = enabled
        self.when = when
    }

    enum CodingKeys: String, CodingKey { case name, body, header, status, cookie, scope, secret, enabled, when }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        var sources: [Source] = []
        if let p = try c.decodeIfPresent(String.self, forKey: .body) { sources.append(.body(p)) }
        if let h = try c.decodeIfPresent(String.self, forKey: .header) { sources.append(.header(h)) }
        if try c.decodeIfPresent(Bool.self, forKey: .status) == true { sources.append(.status) }
        if let k = try c.decodeIfPresent(String.self, forKey: .cookie) { sources.append(.cookie(k)) }
        guard sources.count == 1, let only = sources.first else {
            throw DecodingError.dataCorruptedError(forKey: .name, in: c,
                                                   debugDescription: "a capture needs exactly one of body, header, status, cookie")
        }
        source = only
        scope = try c.decodeIfPresent(Scope.self, forKey: .scope) ?? .run
        secret = try c.decodeIfPresent(Bool.self, forKey: .secret) ?? false
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        when = try c.decodeIfPresent(When.self, forKey: .when) ?? .success
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        switch source {
        case .body(let p): try c.encode(p, forKey: .body)
        case .header(let h): try c.encode(h, forKey: .header)
        case .status: try c.encode(true, forKey: .status)
        case .cookie(let k): try c.encode(k, forKey: .cookie)
        }
        if scope != .run { try c.encode(scope, forKey: .scope) }
        if secret { try c.encode(true, forKey: .secret) }
        if !enabled { try c.encode(false, forKey: .enabled) }
        if when != .success { try c.encode(when, forKey: .when) }
    }
}

/// A value a capture rule took from a response.
public struct CapturedValue: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var value: String
    public var scope: CaptureRule.Scope
    public var secret: Bool

    public init(name: String, value: String, scope: CaptureRule.Scope, secret: Bool) {
        self.name = name
        self.value = value
        self.scope = scope
        self.secret = secret
    }
}

/// What one rule did with a response.
public struct CaptureOutcome: Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        /// A value was taken.
        case set
        /// Nothing matched (no such header, cookie or JSON value).
        case notFound
        /// The rule reads the body, which is empty or not JSON.
        case notJSON
        /// Several values matched; the first was taken (``value``), ``count`` says how many.
        case multipleMatches
        /// The JSONPath does not parse (``message``).
        case invalidPath
        /// The rule is turned off.
        case disabled
        /// `when: success` and the status was not 2xx (``status``).
        case skipped
    }

    public var name: String
    public var kind: Kind
    /// The value taken (`set`, `multipleMatches`). Shown masked when the rule is secret.
    public var value: String?
    /// How many values matched (`multipleMatches`).
    public var count: Int?
    /// Why the path is invalid (`invalidPath`).
    public var message: String?
    /// The response status (`skipped`).
    public var status: Int?

    public init(name: String, kind: Kind, value: String? = nil, count: Int? = nil, message: String? = nil, status: Int? = nil) {
        self.name = name
        self.kind = kind
        self.value = value
        self.count = count
        self.message = message
        self.status = status
    }
}

/// The result of running capture rules on a response.
public struct CaptureResult: Codable, Equatable, Sendable {
    /// Values taken, in rule order (rules that matched nothing are absent).
    public var values: [CapturedValue]
    /// One outcome per rule, in rule order.
    public var outcomes: [CaptureOutcome]

    public init(values: [CapturedValue] = [], outcomes: [CaptureOutcome] = []) {
        self.values = values
        self.outcomes = outcomes
    }
}

/// Runs capture rules on responses.
public enum Captures {
    /// Applies the rules to a completed exchange (its final response, after redirects). Never throws.
    public static func apply(_ rules: [CaptureRule], to response: ResponseRecord) -> CaptureResult {
        apply(rules, status: response.status, headers: response.headers, body: response.body)
    }

    /// Applies the rules to a response's status, headers and (decoded) body. Never throws.
    ///
    /// Values are text: strings as they are, numbers and booleans as written, `null` as `null`, objects and arrays as
    /// compact JSON. A header or cookie that appears more than once, or a query with several matches, takes the first.
    public static func apply(_ rules: [CaptureRule], status: Int, headers: [HTTPHeader], body: Data) -> CaptureResult {
        var result = CaptureResult()
        var parsed: JSONNode??  // parsed once, on the first body rule; .some(nil) = not JSON
        func json() -> JSONNode? {
            if let parsed { return parsed }
            let node = body.isEmpty ? nil : try? JSONNode.parseJSON(body)
            parsed = .some(node)
            return node
        }

        for rule in rules {
            let outcome: CaptureOutcome
            if !rule.enabled {
                outcome = CaptureOutcome(name: rule.name, kind: .disabled)
            } else if rule.when == .success && !(200...299).contains(status) {
                outcome = CaptureOutcome(name: rule.name, kind: .skipped, status: status)
            } else {
                outcome = take(rule, status: status, headers: headers, json: json)
            }
            if let value = outcome.value {
                result.values.append(CapturedValue(name: rule.name, value: value, scope: rule.scope, secret: rule.secret))
            }
            result.outcomes.append(outcome)
        }
        return result
    }

    private static func take(_ rule: CaptureRule, status: Int, headers: [HTTPHeader], json: () -> JSONNode?) -> CaptureOutcome {
        func found(_ values: [String]) -> CaptureOutcome {
            switch values.count {
            case 0: CaptureOutcome(name: rule.name, kind: .notFound)
            case 1: CaptureOutcome(name: rule.name, kind: .set, value: values[0])
            default: CaptureOutcome(name: rule.name, kind: .multipleMatches, value: values[0], count: values.count)
            }
        }
        switch rule.source {
        case .status:
            return found([String(status)])
        case .header(let name):
            return found(headers.values(named: name))
        case .cookie(let name):
            return found(setCookieValues(name, in: headers))
        case .body(let path):
            let query: JSONQuery
            do {
                query = try JSONQuery(path)
            } catch {
                return CaptureOutcome(name: rule.name, kind: .invalidPath, message: error.message)
            }
            guard let root = json() else { return CaptureOutcome(name: rule.name, kind: .notJSON) }
            return found(query.values(in: root).map(text))
        }
    }

    /// A captured JSON value as text.
    public static func text(_ node: JSONNode) -> String {
        if case .null = node { return "null" }
        return node.scalarText ?? node.jsonText()
    }

    /// Values of the cookie `name` set by `Set-Cookie` headers, in header order.
    static func setCookieValues(_ name: String, in headers: [HTTPHeader]) -> [String] {
        headers.values(named: "Set-Cookie").compactMap { header in
            let pair = header.split(separator: ";", maxSplits: 1).first.map(String.init) ?? ""
            guard let eq = pair.firstIndex(of: "="), pair[..<eq].trimmingCharacters(in: .whitespaces) == name else { return nil }
            return pair[pair.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        }
    }
}
