import Foundation
import SpeclyCore

// Moves a saved request onto a changed spec ("Update requests"). Rules are pinned by fixtures/openapi/rebase/.

/// The values a request editor holds for one operation.
public struct OperationRequest: Sendable, Codable, Equatable {
    /// One parameter row.
    public struct Param: Sendable, Codable, Equatable {
        public var name: String
        public var location: ParameterLocation
        public var value: String
        public var enabled: Bool
        /// The row comes from the spec; false for rows the user added (and for rows the spec no longer has).
        public var fromSpec: Bool

        public init(name: String, location: ParameterLocation, value: String, enabled: Bool, fromSpec: Bool = true) {
            self.name = name
            self.location = location
            self.value = value
            self.enabled = enabled
            self.fromSpec = fromSpec
        }

        enum CodingKeys: String, CodingKey { case name, location, value, enabled, fromSpec }

        /// `value` defaults to empty, `enabled` to true and `fromSpec` to true when absent.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            location = try c.decode(ParameterLocation.self, forKey: .location)
            value = try c.decodeIfPresent(String.self, forKey: .value) ?? ""
            enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
            fromSpec = try c.decodeIfPresent(Bool.self, forKey: .fromSpec) ?? true
        }
    }

    /// Lower case, as ``APIOperation/method`` has it.
    public var method: String
    /// The path template (`/users/{id}`).
    public var path: String
    /// Rows in table order. Names may repeat; rows match by location, name and occurrence.
    public var params: [Param]
    public var body: Body

    public init(method: String, path: String, params: [Param] = [], body: Body = .none) {
        self.method = method
        self.path = path
        self.params = params
        self.body = body
    }
}

extension OperationRequest {
    static let locationOrder: [ParameterLocation] = [.path, .query, .header, .cookie]

    /// What a fresh editor holds for an operation: parameters in path, query, header, cookie order, prefilled only
    /// from values the spec gives (see ``prefill(_:in:generator:)``), on when required or in the path; the body is the
    /// first upload template's (the default media type).
    public static func generated(for operation: APIOperation, in spec: ParsedSpec) -> OperationRequest {
        let generator = ExampleGenerator(spec)
        let root = spec.document.root
        let params = operation.parameters
            .enumerated()
            .sorted { a, b in
                let x = locationOrder.firstIndex(of: a.element.location) ?? 9
                let y = locationOrder.firstIndex(of: b.element.location) ?? 9
                return x == y ? a.offset < b.offset : x < y
            }
            .map { _, parameter in
                Param(
                    name: parameter.name, location: parameter.location,
                    value: prefill(parameter, in: root, generator: generator) ?? "",
                    enabled: parameter.required || parameter.location == .path)
            }
        let body = UploadAdvisor(spec).templates(for: operation).first?.body() ?? .none
        return OperationRequest(method: operation.method.rawValue, path: operation.path, params: params, body: body)
    }

    /// A parameter's starting value. Strings use only values the spec gives (`example`, `examples`, `x-example`,
    /// `default`, `const`, `enum`), since a generated `"string"` would be sent as is; booleans and numbers fall back
    /// to the example generator. Arrays become comma lists, objects compact JSON.
    public static func prefill(_ parameter: APIParameter, in root: JSONNode, generator: ExampleGenerator) -> String? {
        let parameterNode = root.value(at: parameter.pointer)
        let schemaNode = parameter.schema?.pointer.flatMap { root.value(at: $0) } ?? parameterNode?["schema"]
        let candidates: [JSONNode?] = [
            parameterNode?["example"],
            parameterNode?["examples"]?.objectValue?.members.first?.value["value"],
            parameterNode?["x-example"],
            schemaNode?["example"],
            schemaNode?["examples"]?.arrayValue?.first,
            schemaNode?["default"],
            parameterNode?["default"],
            schemaNode?["const"],
            schemaNode?["enum"]?.arrayValue?.first,
            parameterNode?["enum"]?.arrayValue?.first,
            schemaNode?["items"]?["enum"]?.arrayValue?.first,
            parameterNode?["items"]?["enum"]?.arrayValue?.first,
        ]
        if let value = candidates.compactMap({ $0 }).first(where: { $0 != .null }) { return text(of: value) }
        let types = parameter.schema?.types ?? []
        if types.contains("boolean") || types.contains("integer") || types.contains("number") {
            return parameter.schema?.pointer.flatMap { generator.example(schemaAt: $0, purpose: .request) }.map(text(of:))
        }
        return nil
    }

    static func text(of node: JSONNode) -> String {
        switch node {
        case .string(let value): value
        case .array(let items): items.map(text(of:)).joined(separator: ",")
        default: node.jsonText()
        }
    }
}

/// Something the rebase changed in the saved request.
public struct RebaseChange: Sendable, Codable, Equatable {
    public enum Kind: String, Sendable, Codable, Equatable {
        case pathChanged, methodChanged
        /// A parameter the new spec adds (on when required).
        case parameterAdded
        /// A renamed parameter (named by ``SpecDiff``): the row and its value moved to the new name.
        case parameterMoved
        /// An untouched value now follows the new spec.
        case valueUpdated
        /// An untouched on/off state follows the new spec, or a parameter became required and was turned on.
        case enabledUpdated
        /// An untouched body was replaced by the new spec's template.
        case bodyUpdated
    }

    public var kind: Kind
    public var name: String?
    public var location: ParameterLocation?
    public var before: String?
    public var after: String?

    public init(kind: Kind, name: String? = nil, location: ParameterLocation? = nil, before: String? = nil, after: String? = nil) {
        self.kind = kind
        self.name = name
        self.location = location
        self.before = before
        self.after = after
    }
}

/// Something the rebase could not decide; the user's value is kept in every case.
public struct RebaseConflict: Sendable, Codable, Equatable {
    public enum Kind: String, Sendable, Codable, Equatable {
        /// The new spec has no such parameter. The row is kept as a user row (`fromSpec: false`).
        case parameterRemoved
        /// Probably renamed (one parameter of this location removed, one added, and ``SpecDiff`` does not name the
        /// rename). The old row is kept as a user row; `spec` is the probable new name, whose row is added.
        case parameterRenamed
        /// The user edited the value and the new spec generates a different one. `yours` is kept.
        case valueBothChanged
        /// The user edited the body and the spec's template changed. `yours` is kept; `specBody` is the new template.
        case bodyEdited
        /// The new spec has no body; the user's body is kept.
        case bodyRemoved
    }

    public var kind: Kind
    public var name: String?
    public var location: ParameterLocation?
    /// The kept value (for parameters).
    public var yours: String?
    /// What the new spec would give (a value, or the probable new name).
    public var spec: String?
    /// For body conflicts: the new spec's body, so the sheet can offer "use the spec's body".
    public var specBody: Body?

    public init(
        kind: Kind, name: String? = nil, location: ParameterLocation? = nil, yours: String? = nil, spec: String? = nil,
        specBody: Body? = nil
    ) {
        self.kind = kind
        self.name = name
        self.location = location
        self.yours = yours
        self.spec = spec
        self.specBody = specBody
    }
}

/// A saved request moved onto a new spec.
public struct RebaseResult: Sendable, Codable, Equatable {
    public var request: OperationRequest
    public var changes: [RebaseChange]
    public var conflicts: [RebaseConflict]
    /// Nothing needs the user's attention.
    public var isClean: Bool { conflicts.isEmpty }

    public init(request: OperationRequest, changes: [RebaseChange] = [], conflicts: [RebaseConflict] = []) {
        self.request = request
        self.changes = changes
        self.conflicts = conflicts
    }
}

/// Three-way merge of a saved request: base = what the old spec generated, yours = the saved request, theirs = what
/// the new spec generates.
///
/// Rules:
/// - A value (or on/off state) still equal to the base follows the new spec; an edited one is kept, and a conflict
///   is reported when the new spec also changed it.
/// - Rows match by location, name and occurrence: the n-th spec row of a name in the saved request is the n-th row
///   of that name the old spec made. User rows, and spec rows the old spec did not make, are kept as user rows.
/// - New spec parameters are added (on when required). A parameter that became required is turned on.
/// - Removed parameters are kept as user rows and flagged. A rename named by the diff moves the row and its value.
/// - The body is replaced only when untouched (JSON compares by value, so formatting does not count as an edit).
/// - Method and path follow the new spec.
public enum RequestRebaser {
    /// Rebases `saved` from `old` (in `oldSpec`) onto `new` (in `newSpec`). `diff` is the operation's entry in the
    /// ``SpecDiff`` (``SpecDiff/operation(method:oldPath:)``), nil when unchanged.
    public static func rebase(
        _ saved: OperationRequest, from old: APIOperation, in oldSpec: ParsedSpec, to new: APIOperation,
        in newSpec: ParsedSpec, diff: OperationDiff?
    ) -> RebaseResult {
        rebase(saved, base: .generated(for: old, in: oldSpec), new: .generated(for: new, in: newSpec), diff: diff)
    }

    /// Rebases `saved` given what the old and the new spec generate.
    public static func rebase(_ saved: OperationRequest, base: OperationRequest, new: OperationRequest, diff: OperationDiff?) -> RebaseResult {
        var changes: [RebaseChange] = []
        var conflicts: [RebaseConflict] = []

        // Renames the diff names: old name -> new name, per location.
        var renames: [Name: String] = [:]
        for change in diff?.changes ?? [] where change.kind == .parameterRenamed {
            if let location = change.location, let from = change.before?.stringValue, let to = change.after?.stringValue {
                renames[Name(location: location, name: from)] = to
            }
        }
        func renamed(_ key: Key) -> Key {
            renames[key.name].map { Key(Name(location: key.name.location, name: $0), key.occurrence) } ?? key
        }

        let baseKeys = keys(base.params)
        let newKeys = keys(new.params)
        let baseRows = Dictionary(zip(baseKeys, base.params), uniquingKeysWith: { a, _ in a })
        let newRows = Dictionary(zip(newKeys, new.params), uniquingKeysWith: { a, _ in a })
        let removedKeys = baseKeys.filter { newRows[renamed($0)] == nil }
        var used: Set<Key> = []  // new spec rows already placed
        var params: [OperationRequest.Param] = []

        for (row, key) in zip(saved.params, specKeys(saved.params)) {
            guard let key, let b = baseRows[key] else {
                // A user row, or a row marked as the spec's that the old spec never made: kept as a user row.
                var kept = row
                kept.fromSpec = false
                params.append(kept)
                continue
            }
            let newKey = renamed(key)
            guard let n = newRows[newKey], !used.contains(newKey) else {
                var kept = row
                kept.fromSpec = false
                params.append(kept)
                if let target = probableRename(of: key, removed: removedKeys, baseKeys: baseKeys, newKeys: newKeys) {
                    conflicts.append(RebaseConflict(kind: .parameterRenamed, name: row.name, location: row.location, yours: row.value, spec: target))
                } else {
                    conflicts.append(RebaseConflict(kind: .parameterRemoved, name: row.name, location: row.location, yours: row.value))
                }
                continue
            }
            used.insert(newKey)
            var merged = row
            merged.name = n.name
            if n.name != row.name {
                changes.append(RebaseChange(kind: .parameterMoved, name: n.name, location: n.location, before: row.name, after: n.name))
            }
            if row.value == b.value {
                merged.value = n.value
                if n.value != b.value { changes.append(RebaseChange(kind: .valueUpdated, name: n.name, location: n.location, before: b.value, after: n.value)) }
            } else if n.value != b.value && n.value != row.value {
                conflicts.append(RebaseConflict(kind: .valueBothChanged, name: n.name, location: n.location, yours: row.value, spec: n.value))
            }
            if row.enabled == b.enabled {
                merged.enabled = n.enabled
            } else if n.enabled && !b.enabled {
                merged.enabled = true  // became required
            }
            if merged.enabled != row.enabled {
                changes.append(RebaseChange(kind: .enabledUpdated, name: n.name, location: n.location, before: String(row.enabled), after: String(merged.enabled)))
            }
            params.append(merged)
        }

        // New spec rows not placed: added after the last row of their location. A spec row the user deleted stays
        // deleted unless it is new in this spec or became required.
        for (n, key) in zip(new.params, newKeys) where !used.contains(key) {
            let oldKey = baseKeys.first { renamed($0) == key } ?? key
            if let b = baseRows[oldKey], !(n.enabled && !b.enabled) { continue }  // deleted by the user
            params.insert(n, at: insertionIndex(for: n.location, in: params))
            changes.append(RebaseChange(kind: .parameterAdded, name: n.name, location: n.location, after: n.value))
        }

        var request = OperationRequest(method: new.method, path: new.path, params: params, body: saved.body)
        if base.method != new.method { changes.insert(RebaseChange(kind: .methodChanged, before: base.method, after: new.method), at: 0) }
        if saved.path != new.path { changes.insert(RebaseChange(kind: .pathChanged, before: saved.path, after: new.path), at: 0) }

        if sameBody(saved.body, base.body) {
            request.body = new.body
            if !sameBody(base.body, new.body) {
                changes.append(RebaseChange(kind: .bodyUpdated, before: base.body.typeName, after: new.body.typeName))
            }
        } else if !sameBody(base.body, new.body) {
            if case .none = new.body {
                conflicts.append(RebaseConflict(kind: .bodyRemoved, specBody: Body.none))
            } else if !sameBody(saved.body, new.body) {
                conflicts.append(RebaseConflict(kind: .bodyEdited, specBody: new.body))
            }
        }
        return RebaseResult(request: request, changes: changes, conflicts: conflicts)
    }

    struct Name: Hashable {
        let location: ParameterLocation
        let name: String
    }

    /// A row's identity: location, name, and which occurrence of that name it is.
    struct Key: Hashable {
        let name: Name
        let occurrence: Int
        init(_ name: Name, _ occurrence: Int) {
            self.name = name
            self.occurrence = occurrence
        }
    }

    /// Keys of a saved request's rows in order. User rows get nil and do not count as occurrences.
    static func specKeys(_ params: [OperationRequest.Param]) -> [Key?] {
        var seen: [Name: Int] = [:]
        return params.map { row in
            if !row.fromSpec { return nil }
            let name = Name(location: row.location, name: row.name)
            defer { seen[name, default: 0] += 1 }
            return Key(name, seen[name, default: 0])
        }
    }

    /// Keys of generated rows in order (all are spec rows).
    static func keys(_ params: [OperationRequest.Param]) -> [Key] {
        specKeys(params.map { var p = $0; p.fromSpec = true; return p }).compactMap { $0 }
    }

    /// The new name when exactly one parameter of this location was removed and exactly one added.
    private static func probableRename(of key: Key, removed: [Key], baseKeys: [Key], newKeys: [Key]) -> String? {
        let location = key.name.location
        let baseNames = Set(baseKeys.map(\.name))
        let added = newKeys.filter { $0.name.location == location && !baseNames.contains($0.name) }
        guard removed.filter({ $0.name.location == location }) == [key], added.count == 1 else { return nil }
        return added[0].name.name
    }

    private static func insertionIndex(for location: ParameterLocation, in params: [OperationRequest.Param]) -> Int {
        if let last = params.lastIndex(where: { $0.location == location }) { return last + 1 }
        let rank = OperationRequest.locationOrder.firstIndex(of: location) ?? 9
        return params.firstIndex { (OperationRequest.locationOrder.firstIndex(of: $0.location) ?? 9) > rank } ?? params.count
    }

    /// Equal bodies; JSON text compares by value when both sides parse.
    static func sameBody(_ a: Body, _ b: Body) -> Bool {
        if case .json(let x) = a, case .json(let y) = b, x != y {
            guard let p = try? JSONNode.parseJSON(x), let q = try? JSONNode.parseJSON(y) else { return false }
            return p == q
        }
        return a == b
    }
}

extension SpecDiff {
    /// The changes to the operation that had `oldPath` in the old spec, nil when it did not change (or was removed).
    public func operation(method: HTTPMethod, oldPath: String) -> OperationDiff? {
        changed.first { $0.method == method && ($0.previousPath ?? $0.path) == oldPath }
    }
}
