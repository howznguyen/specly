import Foundation
import SpeclyCore

/// A read-only, UI-ready view of one OpenAPI operation's contract: metadata, auth requirement,
/// parameters, request body schemas/examples, expected responses by status, and the operation's
/// raw OpenAPI JSON snippet.
///
/// Pure Swift (`Sendable`, `Codable`, `Equatable`) so it can be shared across the Mac app, CLI
/// and future MCP/cross-platform layers without importing UI frameworks.
public struct OperationContract: Sendable, Codable, Equatable {
    /// Summary of an operation's effective OpenAPI authentication requirement.
    public struct AuthSummary: Sendable, Codable, Equatable {
        /// Whether auth is required, optional (`{}` alternative), or none/public.
        public var requirement: OperationAuthRequirement
        /// Effective security scheme names (in document order, deduplicated), e.g. `["bearer"]`.
        public var schemeNames: [String]
        /// Declared security scheme metadata matching `schemeNames`, when defined in the spec.
        public var schemes: [SecurityScheme]

        public init(
            requirement: OperationAuthRequirement,
            schemeNames: [String] = [],
            schemes: [SecurityScheme] = []
        ) {
            self.requirement = requirement
            self.schemeNames = schemeNames
            self.schemes = schemes
        }
    }

    /// One parameter (path, query, header or cookie) normalized for contract display.
    public struct ParameterEntry: Sendable, Codable, Equatable, Identifiable {
        public var id: String { "\(location.rawValue):\(name)" }
        public var name: String
        public var location: ParameterLocation
        public var typeLabel: String
        public var required: Bool
        public var deprecated: Bool
        public var enumValues: [String]
        public var description: String?
        public var defaultValue: String?

        public init(
            name: String,
            location: ParameterLocation,
            typeLabel: String,
            required: Bool,
            deprecated: Bool = false,
            enumValues: [String] = [],
            description: String? = nil,
            defaultValue: String? = nil
        ) {
            self.name = name
            self.location = location
            self.typeLabel = typeLabel
            self.required = required
            self.deprecated = deprecated
            self.enumValues = enumValues
            self.description = description
            self.defaultValue = defaultValue
        }
    }

    /// One decoded schema field (object property or union branch) with cycle-safe nested children.
    public struct SchemaField: Sendable, Codable, Equatable, Identifiable {
        /// Stable unique path identifier within its media content tree (e.g. `"user.address.city"`).
        public var id: String
        public var name: String
        public var typeLabel: String
        public var required: Bool
        public var nullable: Bool
        public var deprecated: Bool
        public var readOnly: Bool
        public var writeOnly: Bool
        public var enumValues: [String]
        public var description: String?
        /// True when expansion stopped because this node referenced an ancestor `$ref`.
        public var isCycle: Bool
        public var children: [SchemaField]

        public init(
            id: String,
            name: String,
            typeLabel: String,
            required: Bool = false,
            nullable: Bool = false,
            deprecated: Bool = false,
            readOnly: Bool = false,
            writeOnly: Bool = false,
            enumValues: [String] = [],
            description: String? = nil,
            isCycle: Bool = false,
            children: [SchemaField] = []
        ) {
            self.id = id
            self.name = name
            self.typeLabel = typeLabel
            self.required = required
            self.nullable = nullable
            self.deprecated = deprecated
            self.readOnly = readOnly
            self.writeOnly = writeOnly
            self.enumValues = enumValues
            self.description = description
            self.isCycle = isCycle
            self.children = children
        }
    }

    /// One media type entry of a request body or response (e.g. `application/json`).
    public struct MediaContent: Sendable, Codable, Equatable, Identifiable {
        public var id: String { mediaType }
        public var mediaType: String
        /// Short schema name when backed by a named `$ref` or array of `$ref` (e.g. `User`, `[User]`).
        public var schemaTitle: String?
        /// Human-readable root schema type label (e.g. `object`, `[User]`, `string`).
        public var rootTypeLabel: String
        /// Decoded fields of the root object (or item object when root is an array of objects).
        public var fields: [SchemaField]
        /// Pretty-printed JSON example from media type `example`/`examples` or `ExampleGenerator`.
        public var exampleJSON: String?

        public init(
            mediaType: String,
            schemaTitle: String? = nil,
            rootTypeLabel: String = "any",
            fields: [SchemaField] = [],
            exampleJSON: String? = nil
        ) {
            self.mediaType = mediaType
            self.schemaTitle = schemaTitle
            self.rootTypeLabel = rootTypeLabel
            self.fields = fields
            self.exampleJSON = exampleJSON
        }
    }

    /// The request body section of an operation.
    public struct BodySection: Sendable, Codable, Equatable {
        public var required: Bool
        public var description: String?
        public var mediaTypes: [MediaContent]

        public init(required: Bool, description: String? = nil, mediaTypes: [MediaContent]) {
            self.required = required
            self.description = description
            self.mediaTypes = mediaTypes
        }
    }

    /// One expected response for a status code (`200`, `400`, `401`, `default`, ...).
    public struct ResponseEntry: Sendable, Codable, Equatable, Identifiable {
        public var id: String { status }
        public var status: String
        public var description: String?
        public var headers: [String]
        public var mediaTypes: [MediaContent]

        public init(
            status: String,
            description: String? = nil,
            headers: [String] = [],
            mediaTypes: [MediaContent] = []
        ) {
            self.status = status
            self.description = description
            self.headers = headers
            self.mediaTypes = mediaTypes
        }

        /// Numeric status code when `status` is an exact integer (e.g. `"200"` -> `200`).
        public var numericCode: Int? { Int(status) }

        /// Semantic status band (`2`, `3`, `4`, `5`, `1`) for both exact codes (`200`) and ranges (`2XX`).
        public var statusBand: Int? {
            if let code = numericCode { return code / 100 }
            let upper = status.uppercased()
            if upper.count == 3, upper.hasSuffix("XX"), let first = upper.first?.wholeNumberValue {
                return first
            }
            return nil
        }
    }

    public var method: HTTPMethod
    public var path: String
    public var operationId: String?
    public var summary: String?
    public var description: String?
    public var tags: [String]
    public var deprecated: Bool
    public var auth: AuthSummary
    public var parameters: [ParameterEntry]
    public var requestBody: BodySection?
    public var responses: [ResponseEntry]
    public var rawJSON: String

    public init(
        method: HTTPMethod,
        path: String,
        operationId: String? = nil,
        summary: String? = nil,
        description: String? = nil,
        tags: [String] = [],
        deprecated: Bool = false,
        auth: AuthSummary,
        parameters: [ParameterEntry] = [],
        requestBody: BodySection? = nil,
        responses: [ResponseEntry] = [],
        rawJSON: String = "{}"
    ) {
        self.method = method
        self.path = path
        self.operationId = operationId
        self.summary = summary
        self.description = description
        self.tags = tags
        self.deprecated = deprecated
        self.auth = auth
        self.parameters = parameters
        self.requestBody = requestBody
        self.responses = responses
        self.rawJSON = rawJSON
    }

    /// Extracts an ``OperationContract`` for `operation` from `parsed`.
    public static func extract(
        from parsed: ParsedSpec,
        operation: APIOperation,
        generator: ExampleGenerator? = nil,
        maxDepth: Int = 6
    ) -> OperationContract {
        let extractor = OperationContractExtractor(parsed: parsed, generator: generator, maxDepth: maxDepth)
        return extractor.extract(operation: operation)
    }
}

// MARK: - Extractor

/// Pure-Swift extractor that resolves `$ref`, `allOf`, `oneOf`, `anyOf`, `object.properties` and
/// `array.items` from a ``ParsedSpec`` with explicit depth capping and `$ref` cycle protection.
public struct OperationContractExtractor: Sendable {
    public static let defaultMaxDepth = 6

    private static let maxRefHops = 32

    private let parsed: ParsedSpec
    private let root: JSONNode
    private let generator: ExampleGenerator
    private let maxDepth: Int

    public init(parsed: ParsedSpec, generator: ExampleGenerator? = nil, maxDepth: Int = defaultMaxDepth) {
        self.parsed = parsed
        self.root = parsed.document.root
        self.generator = generator ?? ExampleGenerator(parsed)
        self.maxDepth = max(1, maxDepth)
    }

    /// Extracts the full contract for `operation`.
    public func extract(operation: APIOperation) -> OperationContract {
        OperationContract(
            method: operation.method,
            path: operation.path,
            operationId: operation.operationId,
            summary: trimmed(operation.summary),
            description: trimmed(operation.description),
            tags: operation.tags,
            deprecated: operation.deprecated,
            auth: extractAuth(for: operation),
            parameters: extractParameters(for: operation),
            requestBody: extractRequestBody(for: operation),
            responses: extractResponses(for: operation),
            rawJSON: extractRawJSON(for: operation)
        )
    }

    // MARK: Auth

    private func extractAuth(for operation: APIOperation) -> OperationContract.AuthSummary {
        let requirement = parsed.spec.authRequirement(for: operation)
        let effective = parsed.spec.effectiveSecurity(for: operation)
        var names: [String] = []
        var seen: Set<String> = []
        for alternative in effective {
            for use in alternative.schemes where seen.insert(use.key).inserted {
                names.append(use.key)
            }
        }
        let schemeByKey = Dictionary(uniqueKeysWithValues: parsed.spec.securitySchemes.map { ($0.key, $0) })
        let matchedSchemes = names.compactMap { schemeByKey[$0] }
        return OperationContract.AuthSummary(requirement: requirement, schemeNames: names, schemes: matchedSchemes)
    }

    // MARK: Parameters

    private func extractParameters(for operation: APIOperation) -> [OperationContract.ParameterEntry] {
        let indexed = operation.parameters.enumerated().map { (index: $0.offset, param: $0.element) }
        let sorted = indexed.sorted { lhs, rhs in
            let leftRank = Self.locationRank(lhs.param.location)
            let rightRank = Self.locationRank(rhs.param.location)
            if leftRank != rightRank { return leftRank < rightRank }
            return lhs.index < rhs.index
        }
        return sorted.map { extractParameter($0.param) }
    }

    private func extractParameter(_ param: APIParameter) -> OperationContract.ParameterEntry {
        let paramNode = root.value(at: param.pointer)
        let schemaNode: JSONNode? = param.schema?.pointer.flatMap { root.value(at: $0) } ?? paramNode?["schema"]
        var refStack: Set<String> = []
        let resolvedSchema = schemaNode.map { resolveSchemaSummary($0, refStack: &refStack, depth: 0) }

        let typeLabel: String
        if let resolvedSchema, !resolvedSchema.typeLabel.isEmpty {
            typeLabel = resolvedSchema.typeLabel
        } else {
            typeLabel = Self.fallbackTypeLabel(from: param.schema)
        }

        let enumValues: [String]
        if let resolved = resolvedSchema, !resolved.enumValues.isEmpty {
            enumValues = resolved.enumValues
        } else if let rawEnum = param.schema?.enumValues {
            enumValues = rawEnum.compactMap(Self.scalarDisplayText)
        } else {
            enumValues = []
        }

        let description = trimmed(param.description) ?? resolvedSchema?.description
        let defaultValue = (paramNode?["default"] ?? resolvedSchema?.defaultNode).flatMap(Self.scalarDisplayText)

        return OperationContract.ParameterEntry(
            name: param.name,
            location: param.location,
            typeLabel: typeLabel,
            required: param.required,
            deprecated: param.deprecated,
            enumValues: enumValues,
            description: description,
            defaultValue: defaultValue
        )
    }

    private static func locationRank(_ location: ParameterLocation) -> Int {
        switch location {
        case .path: 0
        case .query: 1
        case .header: 2
        case .cookie: 3
        }
    }

    // MARK: Request Body

    private func extractRequestBody(for operation: APIOperation) -> OperationContract.BodySection? {
        guard let body = operation.requestBody, !body.content.isEmpty else { return nil }
        let mediaTypes = body.content.map { media in
            extractMediaContent(media, purpose: .request)
        }
        return OperationContract.BodySection(
            required: body.required,
            description: trimmed(body.description),
            mediaTypes: mediaTypes
        )
    }

    // MARK: Responses

    private func extractResponses(for operation: APIOperation) -> [OperationContract.ResponseEntry] {
        let indexed = operation.responses.enumerated().map { (index: $0.offset, response: $0.element) }
        let sorted = indexed.sorted { lhs, rhs in
            let leftKey = Self.responseSortKey(lhs.response.status, originalIndex: lhs.index)
            let rightKey = Self.responseSortKey(rhs.response.status, originalIndex: rhs.index)
            return leftKey < rightKey
        }
        return sorted.map { entry in
            let response = entry.response
            let mediaTypes = response.content.map { media in
                extractMediaContent(media, purpose: .response)
            }
            return OperationContract.ResponseEntry(
                status: response.status,
                description: trimmed(response.description),
                headers: response.headers,
                mediaTypes: mediaTypes
            )
        }
    }

    /// Sort responses logically: 2xx first, then 3xx, 4xx, 5xx, 1xx, then `default` and other labels.
    private static func responseSortKey(_ status: String, originalIndex: Int) -> (Int, Int, Int) {
        let trimmed = status.trimmingCharacters(in: .whitespacesAndNewlines)
        let upper = trimmed.uppercased()
        if let code = Int(trimmed) {
            return (bandPriority(code / 100), code, originalIndex)
        }
        if upper.count == 3, upper.hasSuffix("XX"), let band = upper.first?.wholeNumberValue {
            return (bandPriority(band), band * 100 + 99, originalIndex)
        }
        if upper == "DEFAULT" {
            return (5, 999, originalIndex)
        }
        return (6, 999, originalIndex)
    }

    private static func bandPriority(_ band: Int) -> Int {
        switch band {
        case 2: 0
        case 3: 1
        case 4: 2
        case 5: 3
        case 1: 4
        default: 6
        }
    }

    // MARK: Media content & schema extraction

    private func extractMediaContent(
        _ media: MediaTypeInfo,
        purpose: ExampleGenerator.Purpose
    ) -> OperationContract.MediaContent {
        let schemaNode = media.schema?.pointer.flatMap { root.value(at: $0) }
        let exampleNode = extractExampleNode(for: media, purpose: purpose)
        let exampleJSON = exampleNode.map { $0.jsonText(pretty: true) }

        guard let schemaNode else {
            return OperationContract.MediaContent(
                mediaType: media.mediaType,
                schemaTitle: nil,
                rootTypeLabel: Self.fallbackTypeLabel(from: media.schema),
                fields: [],
                exampleJSON: exampleJSON
            )
        }

        var refStack: Set<String> = []
        let summary = resolveSchemaSummary(schemaNode, refStack: &refStack, depth: 0)
        var fieldsRefStack: Set<String> = []
        let fields = extractRootFields(from: schemaNode, refStack: &fieldsRefStack, depth: 0)

        let schemaTitle = summary.refName ?? summary.title
        let rootTypeLabel = summary.typeLabel.isEmpty ? Self.fallbackTypeLabel(from: media.schema) : summary.typeLabel

        return OperationContract.MediaContent(
            mediaType: media.mediaType,
            schemaTitle: schemaTitle,
            rootTypeLabel: rootTypeLabel,
            fields: fields,
            exampleJSON: exampleJSON
        )
    }

    private func extractExampleNode(
        for media: MediaTypeInfo,
        purpose: ExampleGenerator.Purpose
    ) -> JSONNode? {
        guard let pointer = media.schema?.pointer else { return nil }
        // Check media-type level `example` / `examples` first (OpenAPI 3.x and Swagger 2.0).
        if var tokens = Pointer.tokens(pointer), tokens.last == "schema" {
            tokens.removeLast()
            let parent = root.value(at: tokens)
            if let example = parent?["example"] { return example }
            if let examples = parent?["examples"]?.objectValue {
                // Swagger 2.0 response `examples` maps mediaType -> literal example value.
                if let direct = examples[media.mediaType] {
                    if let value = direct["value"] { return value }
                    if let ref = direct["$ref"]?.stringValue, let value = root.value(at: ref)?["value"] { return value }
                    return direct
                }
                if let first = examples.members.first?.value {
                    if let value = first["value"] { return value }
                    if let ref = first["$ref"]?.stringValue, let value = root.value(at: ref)?["value"] { return value }
                }
            }
        }
        return generator.example(schemaAt: pointer, purpose: purpose)
    }

    // MARK: Schema graph decoding

    private struct ResolvedSummary {
        var typeLabel: String
        var refName: String?
        var title: String?
        var nullable: Bool
        var deprecated: Bool
        var readOnly: Bool
        var writeOnly: Bool
        var enumValues: [String]
        var description: String?
        var defaultNode: JSONNode?
        var isCycle: Bool
    }

    private func resolveSchemaSummary(
        _ node: JSONNode,
        refStack: inout Set<String>,
        depth: Int
    ) -> ResolvedSummary {
        if case .bool(let allowed) = node {
            return ResolvedSummary(
                typeLabel: allowed ? "any" : "never",
                refName: nil, title: nil, nullable: false, deprecated: false,
                readOnly: false, writeOnly: false, enumValues: [],
                description: nil, defaultNode: nil, isCycle: false
            )
        }

        let outerDescription = trimmed(node["description"]?.stringValue)
        let outerNullable = isExplicitlyNullable(node)
        let outerDeprecated = node["deprecated"]?.boolValue == true
        let outerReadOnly = node["readOnly"]?.boolValue == true
        let outerWriteOnly = node["writeOnly"]?.boolValue == true
        let outerDefault = node["default"]
        let outerTitle = trimmed(node["title"]?.stringValue)

        if let ref = node["$ref"]?.stringValue {
            let shortName = Self.refShortName(ref)
            guard let key = canonicalRefKey(ref) else {
                return ResolvedSummary(
                    typeLabel: Self.appendNullable(shortName, nullable: outerNullable),
                    refName: shortName, title: outerTitle, nullable: outerNullable,
                    deprecated: outerDeprecated, readOnly: outerReadOnly, writeOnly: outerWriteOnly,
                    enumValues: [], description: outerDescription, defaultNode: outerDefault, isCycle: false
                )
            }
            if refStack.contains(key) {
                return ResolvedSummary(
                    typeLabel: Self.appendNullable(shortName, nullable: outerNullable),
                    refName: shortName, title: outerTitle, nullable: outerNullable,
                    deprecated: outerDeprecated, readOnly: outerReadOnly, writeOnly: outerWriteOnly,
                    enumValues: [], description: outerDescription, defaultNode: outerDefault, isCycle: true
                )
            }
            guard refStack.count < Self.maxRefHops, let target = root.value(at: key) else {
                return ResolvedSummary(
                    typeLabel: Self.appendNullable(shortName, nullable: outerNullable),
                    refName: shortName, title: outerTitle, nullable: outerNullable,
                    deprecated: outerDeprecated, readOnly: outerReadOnly, writeOnly: outerWriteOnly,
                    enumValues: [], description: outerDescription, defaultNode: outerDefault, isCycle: false
                )
            }
            refStack.insert(key)
            defer { refStack.remove(key) }
            var inner = resolveSchemaSummary(target, refStack: &refStack, depth: depth)
            let mergedNullable = outerNullable || inner.nullable
            // Prefer the named schema label for objects/compositions, keep scalar type details if the ref aliases a scalar.
            let label: String
            if inner.typeLabel == "object" || inner.typeLabel == "object | null" || inner.typeLabel == "any" {
                label = Self.appendNullable(shortName, nullable: mergedNullable)
            } else if mergedNullable && !inner.typeLabel.contains("null") {
                label = Self.appendNullable(inner.typeLabel, nullable: true)
            } else {
                label = inner.typeLabel
            }
            inner.typeLabel = label
            inner.refName = inner.refName ?? shortName
            inner.title = outerTitle ?? inner.title
            inner.nullable = mergedNullable
            inner.deprecated = outerDeprecated || inner.deprecated
            inner.readOnly = outerReadOnly || inner.readOnly
            inner.writeOnly = outerWriteOnly || inner.writeOnly
            inner.description = outerDescription ?? inner.description
            inner.defaultNode = outerDefault ?? inner.defaultNode
            return inner
        }

        // Nullable union unwrap: `anyOf` / `oneOf` with one non-null branch plus `{ "type": "null" }`.
        for keyword in ["anyOf", "oneOf"] {
            if let branches = node[keyword]?.arrayValue, !branches.isEmpty {
                let nonNull = branches.filter { !Self.isPureNullSchema($0) }
                let hasNull = nonNull.count < branches.count
                if nonNull.count == 1, hasNull, depth < maxDepth {
                    var inner = resolveSchemaSummary(nonNull[0], refStack: &refStack, depth: depth + 1)
                    inner.nullable = true
                    inner.typeLabel = Self.appendNullable(inner.typeLabel, nullable: true)
                    inner.description = outerDescription ?? inner.description
                    inner.deprecated = outerDeprecated || inner.deprecated
                    inner.readOnly = outerReadOnly || inner.readOnly
                    inner.writeOnly = outerWriteOnly || inner.writeOnly
                    inner.defaultNode = outerDefault ?? inner.defaultNode
                    return inner
                }
                let labels = nonNull.prefix(4).map { branch -> String in
                    if let ref = branch["$ref"]?.stringValue {
                        return Self.refShortName(ref)
                    }
                    guard depth < maxDepth else { return "any" }
                    return resolveSchemaSummary(branch, refStack: &refStack, depth: depth + 1).typeLabel
                }
                let joined = labels.isEmpty ? "any" : labels.joined(separator: " | ")
                let suffix = nonNull.count > 4 ? " | +\(nonNull.count - 4)" : ""
                let mergedNullable = outerNullable || hasNull
                return ResolvedSummary(
                    typeLabel: Self.appendNullable(joined + suffix, nullable: mergedNullable),
                    refName: nil, title: outerTitle, nullable: mergedNullable,
                    deprecated: outerDeprecated, readOnly: outerReadOnly, writeOnly: outerWriteOnly,
                    enumValues: Self.extractEnums(node),
                    description: outerDescription, defaultNode: outerDefault, isCycle: false
                )
            }
        }

        if let parts = node["allOf"]?.arrayValue, !parts.isEmpty {
            var partRefNames: [String] = []
            var anyDescription: String? = outerDescription
            var anyNullable = outerNullable
            var anyCycle = false
            for part in parts {
                if let ref = part["$ref"]?.stringValue {
                    let shortName = Self.refShortName(ref)
                    if !partRefNames.contains(shortName) { partRefNames.append(shortName) }
                }
                if depth < maxDepth {
                    let sub = resolveSchemaSummary(part, refStack: &refStack, depth: depth + 1)
                    anyDescription = anyDescription ?? sub.description
                    anyNullable = anyNullable || sub.nullable
                    anyCycle = anyCycle || sub.isCycle
                }
            }
            let baseLabel: String
            if let outerTitle {
                baseLabel = outerTitle
            } else if partRefNames.count == 1 && node["properties"] == nil {
                baseLabel = partRefNames[0]
            } else {
                baseLabel = "object"
            }
            return ResolvedSummary(
                typeLabel: Self.appendNullable(baseLabel, nullable: anyNullable),
                refName: partRefNames.count == 1 ? partRefNames[0] : nil,
                title: outerTitle,
                nullable: anyNullable,
                deprecated: outerDeprecated,
                readOnly: outerReadOnly,
                writeOnly: outerWriteOnly,
                enumValues: Self.extractEnums(node),
                description: anyDescription,
                defaultNode: outerDefault,
                isCycle: anyCycle
            )
        }

        let types = Self.schemaTypes(node)
        let nonNullTypes = types.filter { $0 != "null" }
        let nullable = outerNullable || types.contains("null")
        let primary = nonNullTypes.first ?? Self.inferredType(node)
        let format = trimmed(node["format"]?.stringValue)
        let enumValues = Self.extractEnums(node)

        var baseLabel: String
        var isCycle = false
        var refName: String?

        if primary == "array" {
            if let items = node["items"] {
                if depth < maxDepth {
                    let itemSummary = resolveSchemaSummary(items, refStack: &refStack, depth: depth + 1)
                    isCycle = itemSummary.isCycle
                    if let itemRef = itemSummary.refName {
                        refName = "[\(itemRef)]"
                    }
                    let innerLabel = itemSummary.typeLabel.isEmpty ? "any" : itemSummary.typeLabel
                    baseLabel = "[\(innerLabel)]"
                } else if let ref = items["$ref"]?.stringValue {
                    let itemName = Self.refShortName(ref)
                    refName = "[\(itemName)]"
                    baseLabel = "[\(itemName)]"
                } else {
                    baseLabel = "[any]"
                }
            } else {
                baseLabel = "array"
            }
        } else if primary == "object", node["properties"] == nil, let addl = node["additionalProperties"] {
            if case .bool(let allowed) = addl {
                baseLabel = allowed ? "map<string, any>" : "object"
            } else if depth < maxDepth {
                let valueSummary = resolveSchemaSummary(addl, refStack: &refStack, depth: depth + 1)
                isCycle = valueSummary.isCycle
                baseLabel = "map<string, \(valueSummary.typeLabel)>"
            } else {
                baseLabel = "map<string, any>"
            }
        } else if nonNullTypes.count > 1 {
            baseLabel = nonNullTypes.joined(separator: " | ")
        } else if let primary {
            if let format, !format.isEmpty {
                baseLabel = "\(primary) (\(format))"
            } else {
                baseLabel = primary
            }
        } else if !enumValues.isEmpty {
            baseLabel = "enum"
        } else {
            baseLabel = nullable ? "null" : "any"
        }

        return ResolvedSummary(
            typeLabel: Self.appendNullable(baseLabel, nullable: nullable),
            refName: refName,
            title: outerTitle,
            nullable: nullable,
            deprecated: outerDeprecated,
            readOnly: outerReadOnly,
            writeOnly: outerWriteOnly,
            enumValues: enumValues,
            description: outerDescription,
            defaultNode: outerDefault,
            isCycle: isCycle
        )
    }

    /// Extracts top-level fields for a request/response root schema (unwrapping root arrays of objects).
    private func extractRootFields(
        from node: JSONNode,
        refStack: inout Set<String>,
        depth: Int
    ) -> [OperationContract.SchemaField] {
        guard depth < maxDepth else { return [] }

        if let ref = node["$ref"]?.stringValue {
            guard let key = canonicalRefKey(ref), !refStack.contains(key), refStack.count < Self.maxRefHops,
                  let target = root.value(at: key)
            else {
                return []
            }
            refStack.insert(key)
            defer { refStack.remove(key) }
            return extractRootFields(from: target, refStack: &refStack, depth: depth)
        }

        // If the root schema is an array of objects/compositions, show the item schema's fields directly.
        let primary = Self.schemaTypes(node).first { $0 != "null" } ?? Self.inferredType(node)
        if primary == "array", let items = node["items"] {
            return extractObjectFields(from: items, prefix: "[]", refStack: &refStack, depth: depth + 1)
        }

        return extractObjectFields(from: node, prefix: "", refStack: &refStack, depth: depth)
    }

    /// Extracts fields from an object, `allOf`, `oneOf`/`anyOf`, or `$ref` schema.
    private func extractObjectFields(
        from node: JSONNode,
        prefix: String,
        refStack: inout Set<String>,
        depth: Int
    ) -> [OperationContract.SchemaField] {
        guard depth < maxDepth else { return [] }

        if let ref = node["$ref"]?.stringValue {
            guard let key = canonicalRefKey(ref), !refStack.contains(key), refStack.count < Self.maxRefHops,
                  let target = root.value(at: key)
            else {
                return []
            }
            refStack.insert(key)
            defer { refStack.remove(key) }
            return extractObjectFields(from: target, prefix: prefix, refStack: &refStack, depth: depth)
        }

        // `allOf`: merge properties and required sets from every subschema + sibling `properties`.
        if let parts = node["allOf"]?.arrayValue, !parts.isEmpty {
            var mergedProperties = JSONObject()
            var mergedRequired: Set<String> = Set(Self.requiredNames(node))
            var extraBranches: [OperationContract.SchemaField] = []

            for part in parts {
                collectMergedObject(
                    from: part,
                    into: &mergedProperties,
                    required: &mergedRequired,
                    extraBranches: &extraBranches,
                    prefix: prefix,
                    refStack: &refStack,
                    depth: depth + 1
                )
            }
            if let ownProps = node["properties"]?.objectValue {
                for (name, propSchema) in ownProps {
                    mergedProperties[name] = propSchema
                }
            }

            var fields = buildFields(
                from: mergedProperties,
                required: mergedRequired,
                prefix: prefix,
                refStack: &refStack,
                depth: depth
            )
            fields.append(contentsOf: extraBranches)
            return fields
        }

        // `oneOf` / `anyOf`: unwrap nullable single-branch wrappers; otherwise expose object branches cleanly.
        for keyword in ["oneOf", "anyOf"] {
            if let branches = node[keyword]?.arrayValue, !branches.isEmpty {
                let nonNull = branches.filter { !Self.isPureNullSchema($0) }
                if nonNull.count == 1 {
                    return extractObjectFields(from: nonNull[0], prefix: prefix, refStack: &refStack, depth: depth + 1)
                }
                return extractUnionBranches(nonNull, keyword: keyword, prefix: prefix, refStack: &refStack, depth: depth)
            }
        }

        if let props = node["properties"]?.objectValue, !props.isEmpty {
            return buildFields(
                from: props,
                required: Set(Self.requiredNames(node)),
                prefix: prefix,
                refStack: &refStack,
                depth: depth
            )
        }

        // Map object (`additionalProperties` with a structured schema).
        if let addl = node["additionalProperties"], addl.objectValue != nil {
            let childPath = prefix.isEmpty ? "<key>" : "\(prefix).<key>"
            let field = buildField(
                name: "<key>",
                id: childPath,
                schema: addl,
                required: false,
                refStack: &refStack,
                depth: depth + 1
            )
            return [field]
        }

        return []
    }

    private func collectMergedObject(
        from node: JSONNode,
        into properties: inout JSONObject,
        required: inout Set<String>,
        extraBranches: inout [OperationContract.SchemaField],
        prefix: String,
        refStack: inout Set<String>,
        depth: Int
    ) {
        guard depth <= maxDepth else { return }

        if let ref = node["$ref"]?.stringValue {
            guard let key = canonicalRefKey(ref), !refStack.contains(key), refStack.count < Self.maxRefHops,
                  let target = root.value(at: key)
            else {
                return
            }
            refStack.insert(key)
            defer { refStack.remove(key) }
            collectMergedObject(
                from: target,
                into: &properties,
                required: &required,
                extraBranches: &extraBranches,
                prefix: prefix,
                refStack: &refStack,
                depth: depth
            )
            return
        }

        for name in Self.requiredNames(node) { required.insert(name) }

        if let nestedAllOf = node["allOf"]?.arrayValue, !nestedAllOf.isEmpty {
            for part in nestedAllOf {
                collectMergedObject(
                    from: part,
                    into: &properties,
                    required: &required,
                    extraBranches: &extraBranches,
                    prefix: prefix,
                    refStack: &refStack,
                    depth: depth + 1
                )
            }
        }

        if let props = node["properties"]?.objectValue {
            for (name, propSchema) in props {
                properties[name] = propSchema
            }
        }

        for keyword in ["oneOf", "anyOf"] {
            if let branches = node[keyword]?.arrayValue, !branches.isEmpty {
                let nonNull = branches.filter { !Self.isPureNullSchema($0) }
                if nonNull.count == 1 {
                    collectMergedObject(
                        from: nonNull[0],
                        into: &properties,
                        required: &required,
                        extraBranches: &extraBranches,
                        prefix: prefix,
                        refStack: &refStack,
                        depth: depth + 1
                    )
                } else {
                    extraBranches.append(contentsOf: extractUnionBranches(
                        nonNull,
                        keyword: keyword,
                        prefix: prefix,
                        refStack: &refStack,
                        depth: depth
                    ))
                }
            }
        }
    }

    private func extractUnionBranches(
        _ branches: [JSONNode],
        keyword: String,
        prefix: String,
        refStack: inout Set<String>,
        depth: Int
    ) -> [OperationContract.SchemaField] {
        guard depth < maxDepth else { return [] }
        // Only emit child branch rows when at least one branch has structured sub-fields;
        // primitive unions (`string | integer`) already communicate everything via `typeLabel`.
        var result: [OperationContract.SchemaField] = []
        var anyStructured = false

        for (index, branch) in branches.enumerated() {
            var summaryStack = refStack
            let summary = resolveSchemaSummary(branch, refStack: &summaryStack, depth: depth + 1)
            let branchName = summary.refName ?? summary.title ?? "\(keyword)[\(index + 1)]"
            let branchID = prefix.isEmpty ? "\(keyword).\(index).\(branchName)" : "\(prefix).\(keyword).\(index).\(branchName)"
            let children: [OperationContract.SchemaField]
            if summary.isCycle {
                children = []
            } else {
                children = extractNestedChildren(from: branch, prefix: branchID, refStack: &refStack, depth: depth + 1)
            }
            if !children.isEmpty { anyStructured = true }
            result.append(OperationContract.SchemaField(
                id: branchID,
                name: branchName,
                typeLabel: summary.typeLabel,
                required: false,
                nullable: summary.nullable,
                deprecated: summary.deprecated,
                readOnly: summary.readOnly,
                writeOnly: summary.writeOnly,
                enumValues: summary.enumValues,
                description: summary.description,
                isCycle: summary.isCycle,
                children: children
            ))
        }
        return anyStructured ? result : []
    }

    private func buildFields(
        from properties: JSONObject,
        required: Set<String>,
        prefix: String,
        refStack: inout Set<String>,
        depth: Int
    ) -> [OperationContract.SchemaField] {
        properties.members.map { member in
            let id = prefix.isEmpty ? member.key : "\(prefix).\(member.key)"
            return buildField(
                name: member.key,
                id: id,
                schema: member.value,
                required: required.contains(member.key),
                refStack: &refStack,
                depth: depth
            )
        }
    }

    private func buildField(
        name: String,
        id: String,
        schema: JSONNode,
        required: Bool,
        refStack: inout Set<String>,
        depth: Int
    ) -> OperationContract.SchemaField {
        var summaryStack = refStack
        let summary = resolveSchemaSummary(schema, refStack: &summaryStack, depth: depth)
        let children: [OperationContract.SchemaField]
        if summary.isCycle || depth + 1 >= maxDepth {
            children = []
        } else {
            children = extractNestedChildren(from: schema, prefix: id, refStack: &refStack, depth: depth + 1)
        }

        return OperationContract.SchemaField(
            id: id,
            name: name,
            typeLabel: summary.typeLabel,
            required: required,
            nullable: summary.nullable,
            deprecated: summary.deprecated,
            readOnly: summary.readOnly,
            writeOnly: summary.writeOnly,
            enumValues: summary.enumValues,
            description: summary.description,
            isCycle: summary.isCycle,
            children: children
        )
    }

    private func extractNestedChildren(
        from schema: JSONNode,
        prefix: String,
        refStack: inout Set<String>,
        depth: Int
    ) -> [OperationContract.SchemaField] {
        guard depth < maxDepth else { return [] }

        if let ref = schema["$ref"]?.stringValue {
            guard let key = canonicalRefKey(ref), !refStack.contains(key), refStack.count < Self.maxRefHops,
                  let target = root.value(at: key)
            else {
                return []
            }
            refStack.insert(key)
            defer { refStack.remove(key) }
            return extractNestedChildren(from: target, prefix: prefix, refStack: &refStack, depth: depth)
        }

        // Unwrap array items so nested `[OrderItem]` expands `OrderItem`'s fields directly beneath the array field.
        let primary = Self.schemaTypes(schema).first { $0 != "null" } ?? Self.inferredType(schema)
        if primary == "array", let items = schema["items"] {
            return extractObjectFields(from: items, prefix: "\(prefix)[]", refStack: &refStack, depth: depth)
        }

        return extractObjectFields(from: schema, prefix: prefix, refStack: &refStack, depth: depth)
    }

    // MARK: Raw operation JSON

    private func extractRawJSON(for operation: APIOperation) -> String {
        if let node = root.value(at: operation.pointer) {
            return node.jsonText(pretty: true)
        }
        let methodKey = operation.method.rawValue.lowercased()
        if let node = root["paths"]?[operation.path]?[methodKey] {
            return node.jsonText(pretty: true)
        }
        return "{}"
    }

    // MARK: Helpers

    private func canonicalRefKey(_ ref: String) -> String? {
        guard ref.hasPrefix("#"), let tokens = Pointer.tokens(ref) else { return nil }
        return Pointer.fragment(tokens)
    }

    private static func refShortName(_ ref: String) -> String {
        if let tokens = Pointer.tokens(ref), let last = tokens.last, !last.isEmpty {
            return last
        }
        return ref.split(separator: "/").last.map(String.init) ?? ref
    }

    private func isExplicitlyNullable(_ node: JSONNode) -> Bool {
        if node["nullable"]?.boolValue == true || node["x-nullable"]?.boolValue == true {
            return true
        }
        if case .array(let types) = node["type"], types.contains(.string("null")) {
            return true
        }
        return false
    }

    private static func isPureNullSchema(_ node: JSONNode) -> Bool {
        node["type"]?.stringValue == "null"
    }

    private static func schemaTypes(_ node: JSONNode) -> [String] {
        switch node["type"] {
        case .string(let single): [single]
        case .array(let list): list.compactMap(\.stringValue)
        default: []
        }
    }

    private static func inferredType(_ node: JSONNode) -> String? {
        if node["properties"] != nil || node["additionalProperties"] != nil { return "object" }
        if node["items"] != nil { return "array" }
        return nil
    }

    private static func requiredNames(_ node: JSONNode) -> [String] {
        node["required"]?.arrayValue?.compactMap(\.stringValue) ?? []
    }

    private static func extractEnums(_ node: JSONNode) -> [String] {
        guard let values = node["enum"]?.arrayValue else { return [] }
        return values.compactMap(scalarDisplayText)
    }

    private static func scalarDisplayText(_ node: JSONNode) -> String? {
        switch node {
        case .string(let text): text
        case .int(let value): String(value)
        case .double(let value):
            value.rounded() == value && abs(value) < 1e15 ? String(Int(value)) : String(value)
        case .bool(let flag): flag ? "true" : "false"
        case .null: "null"
        case .array, .object: node.jsonText(pretty: false)
        }
    }

    private static func fallbackTypeLabel(from info: SchemaInfo?) -> String {
        guard let info else { return "any" }
        let nonNull = info.types.filter { $0 != "null" }
        let nullable = info.types.contains("null")
        let base: String
        if let ref = info.ref {
            base = refShortName(ref)
        } else if !nonNull.isEmpty {
            let joined = nonNull.joined(separator: " | ")
            if let format = info.format, !format.isEmpty, nonNull.count == 1 {
                base = "\(joined) (\(format))"
            } else {
                base = joined
            }
        } else {
            base = nullable ? "null" : "any"
        }
        return appendNullable(base, nullable: nullable)
    }

    private static func appendNullable(_ label: String, nullable: Bool) -> String {
        guard nullable, !label.isEmpty, !label.contains("null") else { return label }
        return "\(label) | null"
    }

    private func trimmed(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text
    }
}
