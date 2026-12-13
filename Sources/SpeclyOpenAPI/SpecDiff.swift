import Foundation
import SpeclyCore

/// The endpoint-level difference between two versions of a spec (the "spec changed" sheet).
public struct SpecDiff: Sendable, Codable, Equatable {
    /// Operations only in the new version, in its document order.
    public var added: [OperationSummary]
    /// Operations only in the old version, in its document order.
    public var removed: [OperationSummary]
    /// Operations in both versions with at least one change, in the new version's order.
    public var changed: [OperationDiff]

    /// `true` when nothing an API client cares about changed.
    public var isEmpty: Bool { added.isEmpty && removed.isEmpty && changed.isEmpty }

    public init(added: [OperationSummary] = [], removed: [OperationSummary] = [], changed: [OperationDiff] = []) {
        self.added = added
        self.removed = removed
        self.changed = changed
    }
}

/// Names an operation in a diff.
public struct OperationSummary: Sendable, Codable, Equatable {
    public var method: HTTPMethod
    public var path: String
    public var operationId: String?
    public var summary: String?

    public init(method: HTTPMethod, path: String, operationId: String? = nil, summary: String? = nil) {
        self.method = method
        self.path = path
        self.operationId = operationId
        self.summary = summary
    }

    init(_ operation: APIOperation) {
        self.init(method: operation.method, path: operation.path, operationId: operation.operationId, summary: operation.summary)
    }
}

/// The changes to one operation that exists in both versions.
public struct OperationDiff: Sendable, Codable, Equatable {
    public var method: HTTPMethod
    /// The path template in the new version.
    public var path: String
    /// The old path template, when it was written differently (a renamed path parameter: `/users/{id}` to `/users/{userId}`).
    public var previousPath: String?
    public var operationId: String?
    public var changes: [SpecChange]

    public init(method: HTTPMethod, path: String, previousPath: String? = nil, operationId: String? = nil, changes: [SpecChange]) {
        self.method = method
        self.path = path
        self.previousPath = previousPath
        self.operationId = operationId
        self.changes = changes
    }
}

/// One change inside an operation.
public struct SpecChange: Sendable, Codable, Equatable {
    /// What changed.
    public enum Kind: String, Sendable, Codable, Equatable {
        case operationIdChanged, deprecatedChanged
        case parameterAdded, parameterRemoved, parameterRenamed, parameterRequiredChanged
        case requestBodyAdded, requestBodyRemoved, requestBodyRequiredChanged
        case responseAdded, responseRemoved
        case mediaTypeAdded, mediaTypeRemoved
        // Schema changes. `pointer` says where inside the schema.
        case typeChanged, formatChanged, enumChanged, constraintChanged
        case propertyAdded, propertyRemoved, requiredAdded, requiredRemoved
        case additionalPropertiesChanged, compositionChanged
    }

    /// Which part of the operation.
    public enum Area: String, Sendable, Codable, Equatable {
        case operation, parameter, requestBody, response
    }

    public var kind: Kind
    public var area: Area
    /// Parameter name (the new name for a rename).
    public var name: String?
    /// Parameter location.
    public var location: ParameterLocation?
    /// Response status key (`200`, `default`).
    public var status: String?
    /// Media type key of the body.
    public var mediaType: String?
    /// For schema changes: a JSON pointer inside the schema (`/properties/address/properties/zip`), empty for the schema root.
    public var pointer: String?
    /// For `constraintChanged` and `compositionChanged`: the JSON Schema keyword (`maxLength`, `oneOf`).
    public var keyword: String?
    public var before: JSONNode?
    public var after: JSONNode?

    public init(
        kind: Kind, area: Area, name: String? = nil, location: ParameterLocation? = nil, status: String? = nil,
        mediaType: String? = nil, pointer: String? = nil, keyword: String? = nil, before: JSONNode? = nil,
        after: JSONNode? = nil
    ) {
        self.kind = kind
        self.area = area
        self.name = name
        self.location = location
        self.status = status
        self.mediaType = mediaType
        self.pointer = pointer
        self.keyword = keyword
        self.before = before
        self.after = after
    }
}

/// Computes a ``SpecDiff``.
///
/// Matching rules:
/// - Operations match by method + path template with parameter names ignored, so `/users/{id}` and
///   `/users/{userId}` are the same endpoint. The rename shows as a `parameterRenamed` change (matched by
///   position in the path) and ``OperationDiff/previousPath``. If two paths of one version collapse to the
///   same shape, those fall back to exact matching.
/// - Parameters match by location + name; bodies and responses by media type (ignoring parameters and case) and status key.
/// - Schemas are compared after `$ref`s are followed, and after 3.0 / 2.0 schemas are converted to 2020-12
///   (so `nullable: true` and `type: [x, "null"]` compare equal). A schema reached again through a `$ref` loop is not compared twice.
public enum SpecDiffer {
    public static func diff(from old: ParsedSpec, to new: ParsedSpec) -> SpecDiff {
        let before = SchemaSide(old)
        let after = SchemaSide(new)
        var result = SpecDiff()

        let oldKeys = shapeKeys(old.spec.operations)
        let newKeys = shapeKeys(new.spec.operations)
        var matchedOld: Set<Int> = []
        var pairs: [(old: Int, new: Int)] = []
        for (newIndex, key) in newKeys.enumerated() {
            if let oldIndex = oldKeys.firstIndex(of: key), !matchedOld.contains(oldIndex) {
                matchedOld.insert(oldIndex)
                pairs.append((oldIndex, newIndex))
            }
        }
        let matchedNew = Set(pairs.map(\.new))
        result.added = new.spec.operations.indices.filter { !matchedNew.contains($0) }.map { OperationSummary(new.spec.operations[$0]) }
        result.removed = old.spec.operations.indices.filter { !matchedOld.contains($0) }.map { OperationSummary(old.spec.operations[$0]) }
        for pair in pairs {
            let a = old.spec.operations[pair.old]
            let b = new.spec.operations[pair.new]
            let changes = OperationComparer(before: before, after: after).compare(a, b)
            if !changes.isEmpty {
                result.changed.append(
                    OperationDiff(
                        method: b.method, path: b.path, previousPath: a.path == b.path ? nil : a.path,
                        operationId: b.operationId ?? a.operationId, changes: changes))
            }
        }
        return result
    }

    /// `GET /users/{}` style keys. Paths that collide within one version keep their exact text.
    private static func shapeKeys(_ operations: [APIOperation]) -> [String] {
        let shapes = operations.map { "\($0.method.rawValue) \(shape($0.path))" }
        var counts: [String: Int] = [:]
        for shape in shapes { counts[shape, default: 0] += 1 }
        return zip(operations, shapes).map { op, shape in
            counts[shape, default: 0] > 1 ? "\(op.method.rawValue) exact:\(op.path)" : shape
        }
    }

    static func shape(_ path: String) -> String {
        var out = ""
        var inside = false
        for char in path {
            if char == "{" { inside = true; out += "{}"; continue }
            if char == "}" { inside = false; continue }
            if !inside { out.append(char) }
        }
        return out
    }

    static func pathParameterNames(_ path: String) -> [String] {
        var names: [String] = []
        var current: String?
        for char in path {
            if char == "{" { current = ""; continue }
            if char == "}", let name = current { names.append(name); current = nil; continue }
            current?.append(char)
        }
        return names
    }
}

/// One version's document, ready for schema comparison.
struct SchemaSide {
    let root: JSONNode

    init(_ parsed: ParsedSpec) {
        root = SchemaDialect.validationDocument(parsed.document)
    }

    /// The schema at a pointer with its `$ref` chain followed, plus the refs passed through.
    func resolve(_ pointer: String?) -> (schema: JSONNode, refs: [String])? {
        guard let pointer, let node = root.value(at: pointer) else { return nil }
        return resolve(node)
    }

    func resolve(_ node: JSONNode) -> (schema: JSONNode, refs: [String])? {
        var current = node
        var refs: [String] = []
        while let ref = current["$ref"]?.stringValue {
            guard ref.hasPrefix("#"), !refs.contains(ref), let target = root.value(at: ref) else { return nil }
            refs.append(ref)
            current = target
        }
        return (current, refs)
    }
}

private struct OperationComparer {
    let before: SchemaSide
    let after: SchemaSide

    func compare(_ a: APIOperation, _ b: APIOperation) -> [SpecChange] {
        var changes: [SpecChange] = []
        if a.operationId != b.operationId {
            changes.append(SpecChange(kind: .operationIdChanged, area: .operation, before: a.operationId.map(JSONNode.string), after: b.operationId.map(JSONNode.string)))
        }
        if a.deprecated != b.deprecated {
            changes.append(SpecChange(kind: .deprecatedChanged, area: .operation, before: .bool(a.deprecated), after: .bool(b.deprecated)))
        }
        changes += parameters(a, b)
        changes += requestBody(a.requestBody, b.requestBody)
        changes += responses(a.responses, b.responses)
        return changes
    }

    private func parameters(_ a: APIOperation, _ b: APIOperation) -> [SpecChange] {
        var changes: [SpecChange] = []
        // Path parameters renamed in the template, matched by position.
        var renamed: [String: String] = [:]  // new name -> old name
        let oldNames = SpecDiffer.pathParameterNames(a.path)
        let newNames = SpecDiffer.pathParameterNames(b.path)
        if oldNames.count == newNames.count {
            for (old, new) in zip(oldNames, newNames) where old != new { renamed[new] = old }
        }
        var usedOld: Set<Int> = []
        for param in b.parameters {
            let oldName = param.location == .path ? (renamed[param.name] ?? param.name) : param.name
            guard let index = a.parameters.firstIndex(where: { $0.location == param.location && $0.name == oldName }) else {
                changes.append(SpecChange(kind: .parameterAdded, area: .parameter, name: param.name, location: param.location, after: .bool(param.required)))
                continue
            }
            usedOld.insert(index)
            let old = a.parameters[index]
            if old.name != param.name {
                changes.append(SpecChange(kind: .parameterRenamed, area: .parameter, name: param.name, location: param.location, before: .string(old.name), after: .string(param.name)))
            }
            if old.required != param.required {
                changes.append(SpecChange(kind: .parameterRequiredChanged, area: .parameter, name: param.name, location: param.location, before: .bool(old.required), after: .bool(param.required)))
            }
            let template = SpecChange(kind: .typeChanged, area: .parameter, name: param.name, location: param.location)
            changes += SchemaComparer(before: before, after: after, template: template)
                .compare(old.schema?.pointer, param.schema?.pointer)
        }
        for (index, old) in a.parameters.enumerated() where !usedOld.contains(index) {
            changes.append(SpecChange(kind: .parameterRemoved, area: .parameter, name: old.name, location: old.location, before: .bool(old.required)))
        }
        return changes
    }

    private func requestBody(_ a: RequestBody?, _ b: RequestBody?) -> [SpecChange] {
        switch (a, b) {
        case (nil, nil): return []
        case (nil, let body?):
            return [SpecChange(kind: .requestBodyAdded, area: .requestBody, after: .array(body.content.map { .string($0.mediaType) }))]
        case (let body?, nil):
            return [SpecChange(kind: .requestBodyRemoved, area: .requestBody, before: .array(body.content.map { .string($0.mediaType) }))]
        case (let old?, let new?):
            var changes: [SpecChange] = []
            if old.required != new.required {
                changes.append(SpecChange(kind: .requestBodyRequiredChanged, area: .requestBody, before: .bool(old.required), after: .bool(new.required)))
            }
            changes += content(old.content, new.content, template: SpecChange(kind: .typeChanged, area: .requestBody))
            return changes
        }
    }

    private func responses(_ a: [Response], _ b: [Response]) -> [SpecChange] {
        var changes: [SpecChange] = []
        for response in b {
            guard let old = a.first(where: { $0.status == response.status }) else {
                changes.append(SpecChange(kind: .responseAdded, area: .response, status: response.status))
                continue
            }
            changes += content(old.content, response.content, template: SpecChange(kind: .typeChanged, area: .response, status: response.status))
        }
        for old in a where !b.contains(where: { $0.status == old.status }) {
            changes.append(SpecChange(kind: .responseRemoved, area: .response, status: old.status))
        }
        return changes
    }

    private func content(_ a: [MediaTypeInfo], _ b: [MediaTypeInfo], template: SpecChange) -> [SpecChange] {
        var changes: [SpecChange] = []
        for media in b {
            var change = template
            change.mediaType = media.mediaType
            guard let old = a.first(where: { MediaTypeInfo.essence($0.mediaType) == MediaTypeInfo.essence(media.mediaType) }) else {
                change.kind = .mediaTypeAdded
                changes.append(change)
                continue
            }
            changes += SchemaComparer(before: before, after: after, template: change).compare(old.schema?.pointer, media.schema?.pointer)
        }
        for old in a where !b.contains(where: { MediaTypeInfo.essence($0.mediaType) == MediaTypeInfo.essence(old.mediaType) }) {
            var change = template
            change.kind = .mediaTypeRemoved
            change.mediaType = old.mediaType
            changes.append(change)
        }
        return changes
    }
}

/// Compares two schemas structurally.
private struct SchemaComparer {
    let before: SchemaSide
    let after: SchemaSide
    /// Area, name, status and media type to copy onto every change.
    let template: SpecChange
    static let maxDepth = 24
    static let constraints = [
        "const", "pattern", "minimum", "maximum", "exclusiveMinimum", "exclusiveMaximum", "multipleOf",
        "minLength", "maxLength", "minItems", "maxItems", "uniqueItems", "minProperties", "maxProperties",
    ]

    func compare(_ a: String?, _ b: String?) -> [SpecChange] {
        let old = before.resolve(a)
        let new = after.resolve(b)
        if old == nil && new == nil { return [] }
        var visited: Set<String> = []
        return compare(old?.schema, old?.refs ?? [], new?.schema, new?.refs ?? [], path: [], visited: &visited, depth: 0)
    }

    private func change(_ kind: SpecChange.Kind, _ path: [String], keyword: String? = nil, before: JSONNode?, after: JSONNode?) -> SpecChange {
        var change = template
        change.kind = kind
        change.pointer = Pointer.pointer(path)
        change.keyword = keyword
        change.before = before
        change.after = after
        return change
    }

    private func compare(
        _ a: JSONNode?, _ aRefs: [String], _ b: JSONNode?, _ bRefs: [String], path: [String], visited: inout Set<String>,
        depth: Int
    ) -> [SpecChange] {
        guard depth < Self.maxDepth else { return [] }
        if !aRefs.isEmpty || !bRefs.isEmpty {
            let key = "\(aRefs.last ?? "")|\(bRefs.last ?? "")"
            guard visited.insert(key).inserted else { return [] }
        }
        let old = a?.objectValue ?? JSONObject()
        let new = b?.objectValue ?? JSONObject()
        var changes: [SpecChange] = []

        let oldTypes = Self.types(a)
        let newTypes = Self.types(b)
        if oldTypes != newTypes {
            changes.append(change(.typeChanged, path, before: Self.typeNode(oldTypes), after: Self.typeNode(newTypes)))
        }
        if old["format"] != new["format"] {
            changes.append(change(.formatChanged, path, before: old["format"], after: new["format"]))
        }
        if Set(old["enum"]?.arrayValue ?? []) != Set(new["enum"]?.arrayValue ?? []) || (old["enum"] == nil) != (new["enum"] == nil) {
            changes.append(change(.enumChanged, path, before: old["enum"], after: new["enum"]))
        }
        for keyword in Self.constraints where old[keyword] != new[keyword] {
            changes.append(change(.constraintChanged, path, keyword: keyword, before: old[keyword], after: new[keyword]))
        }

        // Properties, in old order then new-only ones in new order.
        let oldProps = old["properties"]?.objectValue ?? JSONObject()
        let newProps = new["properties"]?.objectValue ?? JSONObject()
        let oldRequired = Set(old["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        let newRequired = Set(new["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        var names = oldProps.keys
        for key in newProps.keys where oldProps[key] == nil { names.append(key) }
        for name in names {
            let propPath = path + ["properties", name]
            switch (oldProps[name], newProps[name]) {
            case (let x?, nil):
                changes.append(change(.propertyRemoved, propPath, before: Self.summary(x, before), after: nil))
            case (nil, let y?):
                changes.append(change(.propertyAdded, propPath, before: nil, after: Self.summary(y, after)))
            case (let x?, let y?):
                let rx = before.resolve(x)
                let ry = after.resolve(y)
                changes += compare(rx?.schema, rx?.refs ?? [], ry?.schema, ry?.refs ?? [], path: propPath, visited: &visited, depth: depth + 1)
            case (nil, nil):
                break
            }
            if !oldRequired.contains(name) && newRequired.contains(name) {
                changes.append(change(.requiredAdded, propPath, before: .bool(false), after: .bool(true)))
            } else if oldRequired.contains(name) && !newRequired.contains(name) {
                changes.append(change(.requiredRemoved, propPath, before: .bool(true), after: .bool(false)))
            }
        }

        for keyword in ["items", "additionalProperties"] {
            let x = old[keyword]
            let y = new[keyword]
            if x == nil && y == nil { continue }
            let xIsSchema = x?.objectValue != nil
            let yIsSchema = y?.objectValue != nil
            if keyword == "items" || (xIsSchema && yIsSchema) {
                let rx = x.flatMap { before.resolve($0) }
                let ry = y.flatMap { after.resolve($0) }
                changes += compare(rx?.schema, rx?.refs ?? [], ry?.schema, ry?.refs ?? [], path: path + [keyword], visited: &visited, depth: depth + 1)
            } else if x != y {
                changes.append(change(.additionalPropertiesChanged, path + [keyword], before: x.map { Self.summary($0, before) }, after: y.map { Self.summary($0, after) }))
            }
        }

        for keyword in ["allOf", "oneOf", "anyOf"] {
            let xs = old[keyword]?.arrayValue ?? []
            let ys = new[keyword]?.arrayValue ?? []
            if xs.isEmpty && ys.isEmpty { continue }
            if xs.count != ys.count {
                changes.append(change(.compositionChanged, path + [keyword], keyword: keyword, before: .int(xs.count), after: .int(ys.count)))
                continue
            }
            for (index, (x, y)) in zip(xs, ys).enumerated() {
                let rx = before.resolve(x)
                let ry = after.resolve(y)
                changes += compare(rx?.schema, rx?.refs ?? [], ry?.schema, ry?.refs ?? [], path: path + [keyword, String(index)], visited: &visited, depth: depth + 1)
            }
        }
        return changes
    }

    static func types(_ schema: JSONNode?) -> [String] {
        switch schema?["type"] {
        case .string(let type): [type]
        case .array(let types): types.compactMap(\.stringValue).sorted()
        default: []
        }
    }

    static func typeNode(_ types: [String]) -> JSONNode? {
        switch types.count {
        case 0: nil
        case 1: .string(types[0])
        default: .array(types.map(JSONNode.string))
        }
    }

    /// A short description of a schema for added and removed properties: its type, or its `$ref`.
    static func summary(_ schema: JSONNode, _ side: SchemaSide) -> JSONNode {
        if let ref = schema["$ref"]?.stringValue { return .string(ref) }
        if case .bool = schema { return schema }
        return typeNode(types(schema)) ?? .null
    }
}
