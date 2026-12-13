import Foundation

/// One HTTP request, stored as `<name>.yaml`. The file name (without `.yaml`) is its identity.
public struct Request: Codable, Equatable, Hashable, Sendable {
    public var name: String
    /// Method as written (`GET`, `POST`, or any custom token).
    public var method: String
    /// URL template, for example `{{baseUrl}}/users/{{id}}`. Query parameters may also be listed in ``query``.
    public var url: String
    public var description: String?
    public var query: [Parameter]
    public var headers: [Parameter]
    public var auth: Auth
    public var body: Body
    public var variables: [Variable]
    /// Values saved from this request's responses (``Captures``), in order.
    public var captures: [CaptureRule]
    /// Scripts kept from an import, never run in this build (``Script``).
    public var scripts: [Script]
    /// `yml` when the file on disk is `<name>.yml`; nil means `.yaml`. Kept so a save writes the same file.
    public var fileExtension: String?

    public init(name: String, method: String = "GET", url: String, description: String? = nil,
                query: [Parameter] = [], headers: [Parameter] = [], auth: Auth = .inherit,
                body: Body = .none, variables: [Variable] = [], captures: [CaptureRule] = [], scripts: [Script] = [],
                fileExtension: String? = nil) {
        self.fileExtension = fileExtension
        self.captures = captures
        self.scripts = scripts
        self.name = name
        self.method = method
        self.url = url
        self.description = description
        self.query = query
        self.headers = headers
        self.auth = auth
        self.body = body
        self.variables = variables
    }

    enum CodingKeys: String, CodingKey { case name, method, url, description, query, headers, auth, body, variables, captures, scripts, fileExtension }

    /// `captures` and `scripts` may be omitted (none), so model JSON from before them reads unchanged.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        method = try c.decode(String.self, forKey: .method)
        url = try c.decode(String.self, forKey: .url)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        query = try c.decode([Parameter].self, forKey: .query)
        headers = try c.decode([Parameter].self, forKey: .headers)
        auth = try c.decode(Auth.self, forKey: .auth)
        body = try c.decode(Body.self, forKey: .body)
        variables = try c.decode([Variable].self, forKey: .variables)
        captures = try c.decodeIfPresent([CaptureRule].self, forKey: .captures) ?? []
        scripts = try c.decodeIfPresent([Script].self, forKey: .scripts) ?? []
        fileExtension = try c.decodeIfPresent(String.self, forKey: .fileExtension)
    }

    /// `captures` and `scripts` are written only when there are some.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(method, forKey: .method)
        try c.encode(url, forKey: .url)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encode(query, forKey: .query)
        try c.encode(headers, forKey: .headers)
        try c.encode(auth, forKey: .auth)
        try c.encode(body, forKey: .body)
        try c.encode(variables, forKey: .variables)
        if !captures.isEmpty { try c.encode(captures, forKey: .captures) }
        if !scripts.isEmpty { try c.encode(scripts, forKey: .scripts) }
        try c.encodeIfPresent(fileExtension, forKey: .fileExtension)
    }
}

/// A folder of requests and sub-folders. The directory name is its identity; `folder.yaml` is optional.
public struct Folder: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var description: String?
    public var variables: [Variable]
    public var auth: Auth
    /// Display order: entry names on disk (`login.yaml`, `admin`). Unlisted entries follow, sorted by name.
    public var order: [String]
    /// Items sorted by their entry name on disk. Use ``orderedItems`` for display order.
    public var items: [CollectionItem]
    /// Scripts kept from an import, never run in this build (``Script``).
    public var scripts: [Script]

    public init(name: String, description: String? = nil, variables: [Variable] = [], auth: Auth = .inherit,
                order: [String] = [], items: [CollectionItem] = [], scripts: [Script] = []) {
        self.name = name
        self.description = description
        self.variables = variables
        self.auth = auth
        self.order = order
        self.items = items
        self.scripts = scripts
    }

    enum CodingKeys: String, CodingKey { case name, description, variables, auth, order, items, scripts }

    /// `scripts` may be omitted (none), so model JSON from before scripts reads unchanged.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        variables = try c.decode([Variable].self, forKey: .variables)
        auth = try c.decode(Auth.self, forKey: .auth)
        order = try c.decode([String].self, forKey: .order)
        items = try c.decode([CollectionItem].self, forKey: .items)
        scripts = try c.decodeIfPresent([Script].self, forKey: .scripts) ?? []
    }

    /// `scripts` is written only when there are some.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encode(variables, forKey: .variables)
        try c.encode(auth, forKey: .auth)
        try c.encode(order, forKey: .order)
        try c.encode(items, forKey: .items)
        if !scripts.isEmpty { try c.encode(scripts, forKey: .scripts) }
    }

    /// Items in display order (see ``order``).
    public var orderedItems: [CollectionItem] { CollectionItem.ordered(items, by: order) }
}

/// A request or a folder inside a collection or folder.
public enum CollectionItem: Equatable, Hashable, Sendable {
    case request(Request)
    case folder(Folder)

    /// The item's identity within its parent.
    public var name: String {
        switch self {
        case .request(let r): r.name
        case .folder(let f): f.name
        }
    }

    /// The name of the entry on disk: `<name>.yaml` for requests, `<name>` for folders.
    public var entryName: String {
        switch self {
        case .request(let r): r.name + "." + (r.fileExtension ?? "yaml")
        case .folder(let f): f.name
        }
    }

    static func ordered(_ items: [CollectionItem], by order: [String]) -> [CollectionItem] {
        var byEntry: [String: CollectionItem] = [:]
        for item in items { byEntry[item.entryName] = item }
        var out: [CollectionItem] = []
        var used = Set<String>()
        for entry in order {
            if let item = byEntry[entry], !used.contains(entry) {
                out.append(item)
                used.insert(entry)
            }
        }
        for item in items.sorted(by: { $0.entryName < $1.entryName }) where !used.contains(item.entryName) {
            out.append(item)
        }
        return out
    }
}

extension CollectionItem: Codable {
    enum CodingKeys: String, CodingKey { case type, request, folder }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "request": self = .request(try c.decode(Request.self, forKey: .request))
        case "folder": self = .folder(try c.decode(Folder.self, forKey: .folder))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unknown item type '\(other)'")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .request(let r):
            try c.encode("request", forKey: .type)
            try c.encode(r, forKey: .request)
        case .folder(let f):
            try c.encode("folder", forKey: .type)
            try c.encode(f, forKey: .folder)
        }
    }
}

/// A variable in an environment file. Secret variables carry no value on disk; the value comes from a ``SecretStore``.
public struct EnvironmentVariable: Codable, Equatable, Hashable, Sendable {
    public var name: String
    /// Nil for secrets.
    public var value: String?
    public var secret: Bool
    /// The value is used exactly as it is: `{{...}}` in it is not expanded. Set on values captured from a response,
    /// so a server can never make a request expand another variable or a secret. Plain values only.
    public var literal: Bool

    public init(name: String, value: String? = nil, secret: Bool = false, literal: Bool = false) {
        self.name = name
        self.value = value
        self.secret = secret
        self.literal = literal
    }

    enum CodingKeys: String, CodingKey { case name, value, secret, literal }

    /// `secret` and `literal` may be omitted (false).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        value = try c.decodeIfPresent(String.self, forKey: .value)
        secret = try c.decodeIfPresent(Bool.self, forKey: .secret) ?? false
        literal = try c.decodeIfPresent(Bool.self, forKey: .literal) ?? false
    }

    /// `literal` is written only when true, so model JSON from before it is unchanged.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(value, forKey: .value)
        try c.encode(secret, forKey: .secret)
        if literal { try c.encode(true, forKey: .literal) }
    }
}

/// An environment, stored as `environments/<name>.yaml`.
public struct Environment: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var description: String?
    public var variables: [EnvironmentVariable]
    /// The accounts requests can run as (`as: <name>`), in file order.
    public var identities: [Identity]
    /// The identity used when none is picked. Names one of ``identities`` when set.
    public var defaultIdentity: String?
    /// `yml` when the file on disk is `<name>.yml`; nil means `.yaml`.
    public var fileExtension: String?

    /// The file name inside `environments/`.
    public var fileName: String { name + "." + (fileExtension ?? "yaml") }

    public init(name: String, description: String? = nil, variables: [EnvironmentVariable] = [],
                identities: [Identity] = [], defaultIdentity: String? = nil, fileExtension: String? = nil) {
        self.fileExtension = fileExtension
        self.name = name
        self.description = description
        self.variables = variables
        self.identities = identities
        self.defaultIdentity = defaultIdentity
    }

    /// The identity with the given name.
    public func identity(named name: String) -> Identity? {
        identities.first { $0.name == name }
    }

    enum CodingKeys: String, CodingKey { case name, description, variables, identities, defaultIdentity, fileExtension }

    /// `identities` and `defaultIdentity` may be absent (older JSON, or none defined).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        variables = try c.decodeIfPresent([EnvironmentVariable].self, forKey: .variables) ?? []
        identities = try c.decodeIfPresent([Identity].self, forKey: .identities) ?? []
        defaultIdentity = try c.decodeIfPresent(String.self, forKey: .defaultIdentity)
        fileExtension = try c.decodeIfPresent(String.self, forKey: .fileExtension)
    }

    /// Omits `identities` when empty and `defaultIdentity` when nil, so environments without identities encode as before.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encode(variables, forKey: .variables)
        if !identities.isEmpty { try c.encode(identities, forKey: .identities) }
        try c.encodeIfPresent(defaultIdentity, forKey: .defaultIdentity)
        try c.encodeIfPresent(fileExtension, forKey: .fileExtension)
    }
}

/// A whole collection: the folder on disk with `collection.yaml` at its root.
public struct SpeclyCollection: Codable, Equatable, Hashable, Sendable {
    /// The on-disk format version (`format:`). See ``CollectionFormat``.
    public var format: Int
    /// Stable identity, written once when the collection is created and never regenerated.
    /// Secret keys use it (``secretScope``). Nil for collections made by hand.
    public var id: String?
    public var name: String
    public var description: String?
    public var variables: [Variable]
    /// Default auth for the whole collection. Never ``Auth/inherit``.
    public var auth: Auth
    public var openAPI: OpenAPISource?
    /// Display order of the root entries (see ``Folder/order``).
    public var order: [String]
    /// Root items sorted by entry name.
    public var items: [CollectionItem]
    /// Environments sorted by name.
    public var environments: [Environment]
    /// Scripts kept from an import, never run in this build (``Script``).
    public var scripts: [Script]

    public init(format: Int = CollectionFormat.current, id: String? = nil, name: String, description: String? = nil,
                variables: [Variable] = [], auth: Auth = .none, openAPI: OpenAPISource? = nil,
                order: [String] = [], items: [CollectionItem] = [], environments: [Environment] = [],
                scripts: [Script] = []) {
        self.scripts = scripts
        self.format = format
        self.id = id
        self.name = name
        self.description = description
        self.variables = variables
        self.auth = auth
        self.openAPI = openAPI
        self.order = order
        self.items = items
        self.environments = environments
    }

    enum CodingKeys: String, CodingKey {
        case format, id, name, description, variables, auth, openAPI = "openapi", order, items, environments, scripts
    }

    /// `scripts` may be omitted (none), so model JSON from before scripts reads unchanged.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(Int.self, forKey: .format)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        variables = try c.decode([Variable].self, forKey: .variables)
        auth = try c.decode(Auth.self, forKey: .auth)
        openAPI = try c.decodeIfPresent(OpenAPISource.self, forKey: .openAPI)
        order = try c.decode([String].self, forKey: .order)
        items = try c.decode([CollectionItem].self, forKey: .items)
        environments = try c.decode([Environment].self, forKey: .environments)
        scripts = try c.decodeIfPresent([Script].self, forKey: .scripts) ?? []
    }

    /// `scripts` is written only when there are some.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(format, forKey: .format)
        try c.encodeIfPresent(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encode(variables, forKey: .variables)
        try c.encode(auth, forKey: .auth)
        try c.encodeIfPresent(openAPI, forKey: .openAPI)
        try c.encode(order, forKey: .order)
        try c.encode(items, forKey: .items)
        try c.encode(environments, forKey: .environments)
        if !scripts.isEmpty { try c.encode(scripts, forKey: .scripts) }
    }

    /// A new collection with a fresh random id (lower-case UUID). Use this when the user creates a collection;
    /// reading and writing never change the id afterwards.
    public static func create(name: String, id: String = UUID().uuidString.lowercased()) -> SpeclyCollection {
        SpeclyCollection(id: id, name: name)
    }

    /// The collection part of every ``SecretKey``: the ``id`` when present, else the name.
    public var secretScope: String { id ?? name }

    /// Items in display order.
    public var orderedItems: [CollectionItem] { CollectionItem.ordered(items, by: order) }

    /// The environment with the given name.
    public func environment(named name: String) -> Environment? {
        environments.first { $0.name == name }
    }

    /// Finds a request by its path from the root, for example `users/get-user`,
    /// and returns it with the folders that contain it (outermost first).
    public func request(at path: String) -> (request: Request, folders: [Folder])? {
        let parts = path.split(separator: "/").map(String.init)
        guard let last = parts.last else { return nil }
        var folders: [Folder] = []
        var items = self.items
        for part in parts.dropLast() {
            guard case .folder(let f)? = items.first(where: { if case .folder(let f) = $0 { f.name == part } else { false } }) else {
                return nil
            }
            folders.append(f)
            items = f.items
        }
        for item in items {
            if case .request(let r) = item, r.name == last { return (r, folders) }
        }
        return nil
    }
}
