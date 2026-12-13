/// One account a request can run as, for example `admin` or `member`, defined per environment.
///
/// An identity carries only the values that differ between accounts (`username`, `password`, `clientSecret`, a static
/// `token`). The login flow itself is the request's effective ``Auth``. When an identity is active its variables are
/// looked up after the request and folders and before the environment. Secret variables live in the secret store
/// under ``SecretKey/identity(collection:environment:identity:name:)`` (`@identity.<identity>.<name>`), never in the file.
public struct Identity: Codable, Equatable, Hashable, Sendable {
    /// Letters, digits, `_` and `-`; unique in the environment.
    public var name: String
    public var description: String?
    public var variables: [EnvironmentVariable]

    public init(name: String, description: String? = nil, variables: [EnvironmentVariable] = []) {
        self.name = name
        self.description = description
        self.variables = variables
    }

    enum CodingKeys: String, CodingKey { case name, description, variables }

    /// `variables` may be omitted (none).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        variables = try c.decodeIfPresent([EnvironmentVariable].self, forKey: .variables) ?? []
    }

    /// True when `name` uses only `A-Z a-z 0-9 _ -` and is not empty.
    public static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "_" || $0 == "-"
        }
    }
}

extension SecretKey {
    /// Names of keys Specly reserves for itself start with this. Variable names may not, so they never collide
    /// (`identity.admin.password` is an ordinary variable name; `@identity.admin.password` is not).
    public static let reservedPrefix = "@"

    /// The key of an identity's secret variable: name `@identity.<identity>.<name>`.
    public static func identity(collection: String, environment: String, identity: String, name: String) -> SecretKey {
        SecretKey(collection: collection, environment: environment, name: "\(reservedPrefix)identity.\(identity).\(name)")
    }

    /// The key of cached token state for one auth flow: `@identity.<identity>.auth.<flowKey>`, or `@auth.<flowKey>`
    /// without an identity. `environment` is empty when there is no environment.
    public static func authCache(collection: String, environment: String?, identity: String?, flowKey: String) -> SecretKey {
        let name = identity.map { "identity.\($0).auth.\(flowKey)" } ?? "auth.\(flowKey)"
        return SecretKey(collection: collection, environment: environment ?? "", name: reservedPrefix + name)
    }
}
