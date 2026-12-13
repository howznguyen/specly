import Foundation

// MARK: - Schema Model

/// GraphQL `__TypeKind` values returned by schema introspection.
public enum GraphQLTypeKind: String, Codable, Equatable, Hashable, Sendable {
    case scalar = "SCALAR"
    case object = "OBJECT"
    case interface = "INTERFACE"
    case union = "UNION"
    case `enum` = "ENUM"
    case inputObject = "INPUT_OBJECT"
    case list = "LIST"
    case nonNull = "NON_NULL"
}

/// A GraphQL type reference, supporting arbitrarily nested `LIST` and `NON_NULL` wrappers.
public struct GraphQLTypeRef: Equatable, Hashable, Sendable {
    public var kind: GraphQLTypeKind
    public var name: String?
    private var wrapped: [GraphQLTypeRef]

    public var ofType: GraphQLTypeRef? {
        get { wrapped.first }
        set { wrapped = newValue.map { [$0] } ?? [] }
    }

    public init(kind: GraphQLTypeKind, name: String? = nil, ofType: GraphQLTypeRef? = nil) {
        self.kind = kind
        self.name = name
        self.wrapped = ofType.map { [$0] } ?? []
    }

    /// Human-readable GraphQL SDL type notation (e.g. `[User!]!`, `ID!`, `String`).
    public var displayName: String {
        switch kind {
        case .nonNull:
            return (ofType?.displayName ?? "Unknown") + "!"
        case .list:
            return "[\(ofType?.displayName ?? "Unknown")]"
        default:
            return name ?? kind.rawValue
        }
    }

    /// Unwraps `NON_NULL` and `LIST` wrappers to return the underlying named type.
    public var namedTypeName: String? {
        switch kind {
        case .nonNull, .list:
            return ofType?.namedTypeName
        default:
            return name
        }
    }

    /// True if the outermost wrapper is `NON_NULL`.
    public var isNonNull: Bool { kind == .nonNull }

    /// Unwraps a leading `NON_NULL` wrapper if present.
    public var unwrappedNonNull: GraphQLTypeRef {
        if kind == .nonNull, let inner = ofType { return inner }
        return self
    }
}

extension GraphQLTypeRef: Codable {
    enum CodingKeys: String, CodingKey { case kind, name, ofType }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(GraphQLTypeKind.self, forKey: .kind)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        let inner = try c.decodeIfPresent(GraphQLTypeRef.self, forKey: .ofType)
        wrapped = inner.map { [$0] } ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(ofType, forKey: .ofType)
    }
}

/// An argument or input object field in a GraphQL schema.
public struct GraphQLInputValue: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var description: String?
    public var type: GraphQLTypeRef
    public var defaultValue: String?

    public init(name: String, description: String? = nil, type: GraphQLTypeRef, defaultValue: String? = nil) {
        self.name = name
        self.description = description
        self.type = type
        self.defaultValue = defaultValue
    }
}

/// An enum value in a GraphQL schema.
public struct GraphQLEnumValue: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var description: String?
    public var isDeprecated: Bool
    public var deprecationReason: String?

    public init(name: String, description: String? = nil, isDeprecated: Bool = false, deprecationReason: String? = nil) {
        self.name = name
        self.description = description
        self.isDeprecated = isDeprecated
        self.deprecationReason = deprecationReason
    }

    enum CodingKeys: String, CodingKey { case name, description, isDeprecated, deprecationReason }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        isDeprecated = try c.decodeIfPresent(Bool.self, forKey: .isDeprecated) ?? false
        deprecationReason = try c.decodeIfPresent(String.self, forKey: .deprecationReason)
    }
}

/// A field on a GraphQL object or interface type.
public struct GraphQLField: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var description: String?
    public var args: [GraphQLInputValue]
    public var type: GraphQLTypeRef
    public var isDeprecated: Bool
    public var deprecationReason: String?

    public init(
        name: String,
        description: String? = nil,
        args: [GraphQLInputValue] = [],
        type: GraphQLTypeRef,
        isDeprecated: Bool = false,
        deprecationReason: String? = nil
    ) {
        self.name = name
        self.description = description
        self.args = args
        self.type = type
        self.isDeprecated = isDeprecated
        self.deprecationReason = deprecationReason
    }

    enum CodingKeys: String, CodingKey { case name, description, args, type, isDeprecated, deprecationReason }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        args = try c.decodeIfPresent([GraphQLInputValue].self, forKey: .args) ?? []
        type = try c.decode(GraphQLTypeRef.self, forKey: .type)
        isDeprecated = try c.decodeIfPresent(Bool.self, forKey: .isDeprecated) ?? false
        deprecationReason = try c.decodeIfPresent(String.self, forKey: .deprecationReason)
    }
}

/// A named type definition in a GraphQL schema.
public struct GraphQLType: Codable, Equatable, Hashable, Sendable {
    public var kind: GraphQLTypeKind
    public var name: String
    public var description: String?
    public var fields: [GraphQLField]?
    public var inputFields: [GraphQLInputValue]?
    public var interfaces: [GraphQLTypeRef]?
    public var enumValues: [GraphQLEnumValue]?
    public var possibleTypes: [GraphQLTypeRef]?

    public init(
        kind: GraphQLTypeKind,
        name: String,
        description: String? = nil,
        fields: [GraphQLField]? = nil,
        inputFields: [GraphQLInputValue]? = nil,
        interfaces: [GraphQLTypeRef]? = nil,
        enumValues: [GraphQLEnumValue]? = nil,
        possibleTypes: [GraphQLTypeRef]? = nil
    ) {
        self.kind = kind
        self.name = name
        self.description = description
        self.fields = fields
        self.inputFields = inputFields
        self.interfaces = interfaces
        self.enumValues = enumValues
        self.possibleTypes = possibleTypes
    }

    /// True for GraphQL built-in introspection types (`__Schema`, `__Type`, etc.).
    public var isIntrospectionType: Bool { name.hasPrefix("__") }
}

/// A decoded GraphQL schema obtained via introspection.
public struct GraphQLSchema: Equatable, Hashable, Sendable {
    public var queryTypeName: String?
    public var mutationTypeName: String?
    public var subscriptionTypeName: String?
    public var types: [GraphQLType]

    public init(
        queryTypeName: String? = nil,
        mutationTypeName: String? = nil,
        subscriptionTypeName: String? = nil,
        types: [GraphQLType] = []
    ) {
        self.queryTypeName = queryTypeName
        self.mutationTypeName = mutationTypeName
        self.subscriptionTypeName = subscriptionTypeName
        self.types = types
    }

    /// Looks up a type definition by exact name.
    public func type(named name: String) -> GraphQLType? {
        types.first { $0.name == name }
    }

    /// The root Query type definition, if declared.
    public var queryType: GraphQLType? { queryTypeName.flatMap { type(named: $0) } }

    /// The root Mutation type definition, if declared.
    public var mutationType: GraphQLType? { mutationTypeName.flatMap { type(named: $0) } }

    /// The root Subscription type definition, if declared.
    public var subscriptionType: GraphQLType? { subscriptionTypeName.flatMap { type(named: $0) } }

    /// Root query fields, if available.
    public var queries: [GraphQLField] { queryType?.fields ?? [] }

    /// Root mutation fields, if available.
    public var mutations: [GraphQLField] { mutationType?.fields ?? [] }

    /// Root subscription fields, if available.
    public var subscriptions: [GraphQLField] { subscriptionType?.fields ?? [] }

    /// Schema types excluding built-in `__*` introspection types.
    public var userTypes: [GraphQLType] {
        types.filter { !$0.isIntrospectionType }
    }
}

// MARK: - Errors

/// Errors produced when decoding a GraphQL introspection response.
public enum GraphQLIntrospectionError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidJSON(String)
    case graphqlErrors([String])
    case missingSchema

    public var description: String {
        switch self {
        case .invalidJSON(let message):
            return "Invalid introspection JSON: \(message)"
        case .graphqlErrors(let messages):
            return "GraphQL introspection failed: \(messages.joined(separator: "; "))"
        case .missingSchema:
            return "Introspection response did not contain a __schema object."
        }
    }
}

// MARK: - Introspection Query, Decoder & Starter Snippet Generator

/// GraphQL introspection query builder, response decoder, and starter operation generator.
public enum GraphQLIntrospection {
    /// Standard GraphQL introspection query covering root types, object/interface/union/enum/input types,
    /// fields, arguments, deprecation metadata, and 7 levels of nested type wrappers.
    public static let query: String = buildIntrospectionQuery(typeRefDepth: 7)

    /// Decodes a `GraphQLSchema` from a raw JSON response body.
    /// Accepts standard `{"data": {"__schema": ...}}`, unwrapped `{"__schema": ...}`, or bare schema JSON.
    public static func decode(from data: Data) throws -> GraphQLSchema {
        let decoder = JSONDecoder()

        // Try standard GraphQL response envelope first.
        if let envelope = try? decoder.decode(ResponseEnvelope.self, from: data) {
            if let raw = envelope.data?.schema {
                return raw.toSchema()
            }
            if let errors = envelope.errors, !errors.isEmpty {
                let messages = errors.map(\.message)
                throw GraphQLIntrospectionError.graphqlErrors(messages)
            }
            if envelope.data != nil {
                throw GraphQLIntrospectionError.missingSchema
            }
        }

        // Try unwrapped `{"__schema": ...}`.
        if let dataPayload = try? decoder.decode(DataPayload.self, from: data),
           let raw = dataPayload.schema {
            return raw.toSchema()
        }

        // Try bare schema object `{"queryType": ..., "types": [...]}`.
        if let raw = try? decoder.decode(RawSchema.self, from: data), raw.types != nil {
            return raw.toSchema()
        }

        // Distinguish invalid JSON from valid JSON missing `__schema`.
        do {
            _ = try JSONNode.parseJSON(data)
            throw GraphQLIntrospectionError.missingSchema
        } catch let err as DocumentReadError {
            throw GraphQLIntrospectionError.invalidJSON(err.message)
        }
    }

    /// Generates a formatted starter GraphQL operation and optional variables JSON for a schema field.
    public static func starterOperation(
        for field: GraphQLField,
        rootKind: GraphQLOperationKind,
        in schema: GraphQLSchema,
        maxDepth: Int = 2
    ) -> (query: String, variablesJSON: String?) {
        let opName = defaultOperationName(for: field.name)
        let headerArgs: String
        let callArgs: String
        let variablesJSON: String?

        if field.args.isEmpty {
            headerArgs = ""
            callArgs = ""
            variablesJSON = nil
        } else {
            let decls = field.args.map { "$\($0.name): \($0.type.displayName)" }.joined(separator: ", ")
            let calls = field.args.map { "\($0.name): $\($0.name)" }.joined(separator: ", ")
            headerArgs = "(\(decls))"
            callArgs = "(\(calls))"

            let members: [(String, JSONNode)] = field.args.map { arg in
                (arg.name, placeholderJSON(for: arg.type, in: schema, depth: 0))
            }
            variablesJSON = JSONNode.object(JSONObject(members)).jsonText(pretty: true)
        }

        let selection = buildSelectionSet(for: field.type, in: schema, depth: 0, maxDepth: maxDepth, visited: [])
        let bodyLine: String
        if let selection {
            bodyLine = "  \(field.name)\(callArgs) {\n\(selection)\n  }"
        } else {
            bodyLine = "  \(field.name)\(callArgs)"
        }

        let queryText = "\(rootKind.rawValue) \(opName)\(headerArgs) {\n\(bodyLine)\n}"
        return (queryText, variablesJSON)
    }

    /// Convenience helper returning just the generated GraphQL operation string.
    public static func starterQuery(
        for field: GraphQLField,
        rootKind: GraphQLOperationKind,
        in schema: GraphQLSchema,
        maxDepth: Int = 2
    ) -> String {
        starterOperation(for: field, rootKind: rootKind, in: schema, maxDepth: maxDepth).query
    }

    // MARK: - Private Builders

    private static func buildIntrospectionQuery(typeRefDepth: Int) -> String {
        let typeRefBody = nestedTypeRefSelection(depth: typeRefDepth)
        return """
        query SpeclyIntrospection {
          __schema {
            queryType { name }
            mutationType { name }
            subscriptionType { name }
            types {
              kind
              name
              description
              fields(includeDeprecated: true) {
                name
                description
                args {
                  name
                  description
                  defaultValue
                  type { \(typeRefBody) }
                }
                type { \(typeRefBody) }
                isDeprecated
                deprecationReason
              }
              inputFields {
                name
                description
                defaultValue
                type { \(typeRefBody) }
              }
              interfaces { \(typeRefBody) }
              enumValues(includeDeprecated: true) {
                name
                description
                isDeprecated
                deprecationReason
              }
              possibleTypes { \(typeRefBody) }
            }
          }
        }
        """
    }

    private static func nestedTypeRefSelection(depth: Int) -> String {
        guard depth > 1 else { return "kind name" }
        return "kind name ofType { \(nestedTypeRefSelection(depth: depth - 1)) }"
    }

    private static func defaultOperationName(for fieldName: String) -> String {
        guard let first = fieldName.first else { return "Operation" }
        return first.uppercased() + fieldName.dropFirst()
    }

    private static func buildSelectionSet(
        for typeRef: GraphQLTypeRef,
        in schema: GraphQLSchema,
        depth: Int,
        maxDepth: Int,
        visited: Set<String>
    ) -> String? {
        guard let typeName = typeRef.namedTypeName, let type = schema.type(named: typeName) else {
            return nil
        }

        switch type.kind {
        case .scalar, .enum:
            return nil

        case .union:
            let indent = String(repeating: "  ", count: depth + 2)
            return "\(indent)__typename"

        case .object, .interface:
            let fields = (type.fields ?? []).filter { !$0.name.hasPrefix("__") }
            let indent = String(repeating: "  ", count: depth + 2)
            guard !fields.isEmpty else { return "\(indent)__typename" }

            var nextVisited = visited
            nextVisited.insert(type.name)

            var lines: [String] = []
            // First select leaf (scalar/enum) fields without required arguments.
            let leafFields = fields.filter { f in
                guard f.args.allSatisfy({ !$0.type.isNonNull }) else { return false }
                guard let targetName = f.type.namedTypeName, let targetType = schema.type(named: targetName) else {
                    return true
                }
                return targetType.kind == .scalar || targetType.kind == .enum
            }
            for leaf in leafFields.prefix(10) {
                lines.append("\(indent)\(leaf.name)")
            }

            // Expand nested object/interface fields if within depth budget and not cyclic.
            if depth + 1 < maxDepth {
                let nestedFields = fields.filter { f in
                    guard f.args.allSatisfy({ !$0.type.isNonNull }) else { return false }
                    guard let targetName = f.type.namedTypeName,
                          !nextVisited.contains(targetName),
                          let targetType = schema.type(named: targetName) else { return false }
                    return targetType.kind == .object || targetType.kind == .interface
                }
                for nested in nestedFields.prefix(3) {
                    if let sub = buildSelectionSet(
                        for: nested.type,
                        in: schema,
                        depth: depth + 1,
                        maxDepth: maxDepth,
                        visited: nextVisited
                    ) {
                        lines.append("\(indent)\(nested.name) {\n\(sub)\n\(indent)}")
                    }
                }
            }

            if lines.isEmpty {
                lines.append("\(indent)__typename")
            }
            return lines.joined(separator: "\n")

        default:
            return nil
        }
    }

    private static func placeholderJSON(for typeRef: GraphQLTypeRef, in schema: GraphQLSchema, depth: Int) -> JSONNode {
        let unwrapped = typeRef.unwrappedNonNull
        switch unwrapped.kind {
        case .list:
            return .array([])
        case .scalar:
            switch unwrapped.name {
            case "Int": return .int(0)
            case "Float": return .double(0)
            case "Boolean": return .bool(false)
            default: return .string("")
            }
        case .enum:
            if let name = unwrapped.name,
               let firstVal = schema.type(named: name)?.enumValues?.first?.name {
                return .string(firstVal)
            }
            return .string("")
        case .inputObject:
            guard depth < 2,
                  let name = unwrapped.name,
                  let inputFields = schema.type(named: name)?.inputFields else {
                return .object(JSONObject())
            }
            let members: [(String, JSONNode)] = inputFields.prefix(8).map { field in
                (field.name, placeholderJSON(for: field.type, in: schema, depth: depth + 1))
            }
            return .object(JSONObject(members))
        default:
            return .null
        }
    }

    // MARK: - Wire Decodable Shapes

    private struct ResponseEnvelope: Decodable {
        var data: DataPayload?
        var errors: [GraphQLErrorItem]?
    }

    private struct GraphQLErrorItem: Decodable {
        var message: String
    }

    private struct DataPayload: Decodable {
        var schema: RawSchema?
        enum CodingKeys: String, CodingKey { case schema = "__schema" }
    }

    private struct NamedRoot: Decodable {
        var name: String
    }

    private struct RawSchema: Decodable {
        var queryType: NamedRoot?
        var mutationType: NamedRoot?
        var subscriptionType: NamedRoot?
        var types: [GraphQLType]?

        func toSchema() -> GraphQLSchema {
            GraphQLSchema(
                queryTypeName: queryType?.name,
                mutationTypeName: mutationType?.name,
                subscriptionTypeName: subscriptionType?.name,
                types: types ?? []
            )
        }
    }
}
