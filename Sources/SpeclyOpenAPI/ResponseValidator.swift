import Foundation
import SpeclyCore
import JSONSchema

/// A response to check against the spec.
public struct ResponseSample: Sendable, Codable, Equatable {
    public var status: Int
    /// The `Content-Type` header value, if the response had one.
    public var contentType: String?
    public var body: Data

    public init(status: Int, contentType: String?, body: Data) {
        self.status = status
        self.contentType = contentType
        self.body = body
    }
}

/// One place where a response breaks the spec.
public struct ValidationFinding: Sendable, Codable, Equatable {
    /// JSON pointer into the body (`/address/city`, `/roles/0`; empty for the whole body or for status and content-type findings).
    public var pointer: String
    /// The rule that was broken. Schema rules use the JSON Schema keyword (`type`, `required`, `enum`, `const`,
    /// `format`, `pattern`, `minimum`, `maximum`, `exclusiveMinimum`, `exclusiveMaximum`, `minLength`, `maxLength`,
    /// `minItems`, `maxItems`, `uniqueItems`, `multipleOf`, `additionalProperties`, `oneOf`, `anyOf`, `not`, ...).
    /// Response-level rules: `undeclaredStatus`, `undeclaredContentType`, `invalidJSON`. Spec problems: `unresolvedRef`, `schemaError`.
    public var rule: String
    /// What the spec asks for: the keyword's value from the spec (`"integer"`, `["admin", "member"]`, `"email"`, `9`).
    /// For `type` this is the declared type; for `oneOf`/`anyOf` the number of branches; for `undeclaredStatus` and
    /// `undeclaredContentType` the declared list.
    public var expected: JSONNode?
    /// What the response has: the value at ``pointer``; for `type` its JSON type name; for `oneOf`/`anyOf` how many
    /// branches matched; `nil` when missing.
    public var actual: JSONNode?
    /// Specly's own English line built from ``rule``, ``expected`` and ``actual`` (`expected integer, got string "42"`).
    /// The UI may build localised text from the same fields.
    public var message: String
    /// Where the broken keyword is in the spec (`#/components/schemas/User/properties/id/type`), when known.
    public var schemaPointer: String?

    public init(pointer: String, rule: String, expected: JSONNode? = nil, actual: JSONNode? = nil, message: String, schemaPointer: String? = nil) {
        self.pointer = pointer
        self.rule = rule
        self.expected = expected
        self.actual = actual
        self.message = message
        self.schemaPointer = schemaPointer
    }
}

/// The result of checking one response.
public struct ValidationReport: Sendable, Codable, Equatable {
    /// The response key that matched (`200`, `2XX`, `default`), or `nil` when the status is not declared.
    public var matchedStatus: String?
    /// The media type key that matched, or `nil`.
    public var matchedMediaType: String?
    /// The schema the body was checked against, or `nil` when no schema check ran.
    public var schemaPointer: String?
    /// Findings in a stable order (by pointer, then rule).
    public var findings: [ValidationFinding]

    /// `true` when nothing is wrong ("✓ matches spec").
    public var matchesSpec: Bool { findings.isEmpty }

    public init(matchedStatus: String? = nil, matchedMediaType: String? = nil, schemaPointer: String? = nil, findings: [ValidationFinding] = []) {
        self.matchedStatus = matchedStatus
        self.matchedMediaType = matchedMediaType
        self.schemaPointer = schemaPointer
        self.findings = findings
    }
}

/// Checks responses against a parsed spec.
///
/// Schemas are compiled once per pointer and cached; one validator is safe to share across tasks.
/// Every JSON Schema format validator is on (`date-time`, `email`, `uri`, `uuid`, ...).
public final class ResponseValidator: @unchecked Sendable {
    private let spec: APISpec
    /// The document converted to JSON Schema 2020-12 (see ``SchemaDialect``). Finding values are read from here.
    private let validationRoot: JSONNode
    private let lock = NSLock()
    private var compiled: [String: SchemaBundle] = [:]

    /// Prepares a validator for one spec. The work here is one conversion of the document; each schema is
    /// compiled the first time it is used.
    public init(_ parsed: ParsedSpec) {
        spec = parsed.spec
        validationRoot = SchemaDialect.validationDocument(parsed.document)
    }

    /// Checks a response of `operation`: declared status, declared content type, then the body against its schema.
    public func validate(_ response: ResponseSample, for operation: APIOperation) -> ValidationReport {
        guard let declared = operation.response(forStatus: response.status) else {
            let finding = ValidationFinding(
                pointer: "",
                rule: "undeclaredStatus",
                expected: .array(operation.responses.map { .string($0.status) }),
                actual: .int(response.status),
                message: ""
            )
            return ValidationReport(findings: Self.withMessages([finding], body: nil))
        }
        var report = ValidationReport(matchedStatus: declared.status)
        guard !declared.content.isEmpty else { return report }
        let contentType = response.contentType ?? ""
        guard let media = declared.content(for: contentType) else {
            if contentType.isEmpty && response.body.isEmpty { return report }
            let finding = ValidationFinding(
                pointer: "",
                rule: "undeclaredContentType",
                expected: .array(declared.content.map { .string($0.mediaType) }),
                actual: contentType.isEmpty ? nil : .string(contentType),
                message: ""
            )
            report.findings = Self.withMessages([finding], body: nil)
            return report
        }
        report.matchedMediaType = media.mediaType
        guard let pointer = media.schema?.pointer, MediaTypeInfo.isJSON(contentType.isEmpty ? media.mediaType : contentType)
        else { return report }
        report.schemaPointer = pointer
        report.findings = validate(body: response.body, schemaAt: pointer)
        return report
    }

    /// Checks a response by method and path template. Returns `nil` when the spec has no such operation.
    public func validate(_ response: ResponseSample, method: HTTPMethod, path: String) -> ValidationReport? {
        spec.operation(method: method, path: path).map { validate(response, for: $0) }
    }

    /// Checks JSON bytes against the schema at a pointer in the spec (`#/components/schemas/User`).
    public func validate(body: Data, schemaAt pointer: String) -> [ValidationFinding] {
        guard let text = String(data: body, encoding: .utf8) else {
            return [ValidationFinding(pointer: "", rule: "invalidJSON", message: "body is not UTF-8 text")]
        }
        let instance: JSONValue
        do {
            // swift-json-schema's own parser keeps every number exactly as written.
            instance = try JSONValue.parse(text)
        } catch {
            // Our reader says where and why, in our words.
            var position = ""
            do { _ = try JSONReader.read(body) } catch { position = String(error.message.dropFirst("Invalid JSON".count)) }
            return [ValidationFinding(pointer: "", rule: "invalidJSON", message: "body is not valid JSON" + position)]
        }
        return validate(instance: instance, schemaAt: pointer)
    }

    /// Checks a JSON value against the schema at a pointer in the spec.
    public func validate(json: JSONNode, schemaAt pointer: String) -> [ValidationFinding] {
        validate(instance: json.schemaValue, schemaAt: pointer)
    }

    private func validate(instance: JSONValue, schemaAt pointer: String) -> [ValidationFinding] {
        let bundle: SchemaBundle
        switch compiledSchema(at: pointer) {
        case .success(let value): bundle = value
        case .failure(let message):
            return [ValidationFinding(pointer: "", rule: "schemaError", message: message.text, schemaPointer: pointer)]
        }
        let result = bundle.schema.validate(instance, at: .init())
        guard !result.isValid else { return [] }
        let body = JSONNode(instance)
        var findings: [ValidationFinding] = []
        for error in result.errors ?? [] { findings += self.findings(from: error, body: body, bundle: bundle) }
        for error in result.evaluationErrors ?? [] {
            findings.append(
                ValidationFinding(
                    pointer: error.instanceLocation.jsonPointerString,
                    rule: "unresolvedRef",
                    message: error.message,
                    schemaPointer: schemaPointer(of: error, bundle)
                ))
        }
        return Self.withMessages(Self.normalise(findings), body: body)
    }

    /// Sets each finding's message from its rule and values (see ``FindingText``).
    static func withMessages(_ findings: [ValidationFinding], body: JSONNode?) -> [ValidationFinding] {
        findings.map { finding in
            var finding = finding
            finding.message = FindingText.message(for: finding, value: body?.value(at: finding.pointer))
            return finding
        }
    }

    private struct CompileError: Error { let text: String }

    private func compiledSchema(at pointer: String) -> Result<SchemaBundle, CompileError> {
        lock.lock()
        defer { lock.unlock() }
        if let cached = compiled[pointer] { return .success(cached) }
        guard let tokens = Pointer.tokens(pointer), validationRoot.value(at: tokens) != nil else {
            return .failure(CompileError(text: "No schema at \(pointer)"))
        }
        do {
            let bundle = try SchemaBundle(root: validationRoot, tokens: tokens, id: compiled.count)
            compiled[pointer] = bundle
            return .success(bundle)
        } catch {
            return .failure(CompileError(text: "The schema at \(pointer) could not be compiled: \(error)"))
        }
    }

    // MARK: Turning the error tree into findings

    private func schemaTokens(of error: ValidationError, _ bundle: SchemaBundle) -> [String]? {
        error.absoluteKeywordLocation.flatMap { bundle.originalTokens(for: $0) }
    }

    private func schemaPointer(of error: ValidationError, _ bundle: SchemaBundle) -> String? {
        schemaTokens(of: error, bundle).map(Pointer.fragment)
    }

    private func keywordValue(of error: ValidationError, _ bundle: SchemaBundle) -> JSONNode? {
        schemaTokens(of: error, bundle).flatMap { validationRoot.value(at: $0) }
    }

    private func parentSchema(of error: ValidationError, _ bundle: SchemaBundle) -> JSONNode? {
        schemaTokens(of: error, bundle).flatMap { tokens in tokens.isEmpty ? nil : validationRoot.value(at: Array(tokens.dropLast())) }
    }

    private func findings(from error: ValidationError, body: JSONNode, bundle: SchemaBundle) -> [ValidationFinding] {
        let instancePointer = error.instanceLocation.jsonPointerString
        let actual = body.value(at: instancePointer)
        let children = error.errors ?? []
        switch error.keyword {
        case "oneOf", "anyOf":
            return branchFindings(error, children: children, body: body, bundle: bundle)
        case "additionalProperties", "unevaluatedProperties":
            if keywordValue(of: error, bundle) == .bool(false) {
                let extras = children.isEmpty ? [error] : children
                return extras.map { extra in
                    let pointer = extra.instanceLocation.jsonPointerString
                    let key = Pointer.tokens(pointer)?.last ?? pointer
                    return ValidationFinding(
                        pointer: pointer,
                        rule: "additionalProperties",
                        expected: nil,
                        actual: body.value(at: pointer),
                        message: "Property '\(key)' is not declared in the schema",
                        schemaPointer: schemaPointer(of: error, bundle)
                    )
                }
            }
        case "required":
            let required = keywordValue(of: error, bundle)?.arrayValue?.compactMap(\.stringValue) ?? []
            let present = Set(actual?.objectValue?.keys ?? [])
            let missing = required.filter { !present.contains($0) }
            if !missing.isEmpty {
                return missing.map { key in
                    ValidationFinding(
                        pointer: instancePointer + "/" + Pointer.escape(key),
                        rule: "required",
                        message: "Required property '\(key)' is missing",
                        schemaPointer: schemaPointer(of: error, bundle)
                    )
                }
            }
        case "type":
            return [
                ValidationFinding(
                    pointer: instancePointer,
                    rule: "type",
                    expected: keywordValue(of: error, bundle),
                    actual: actual.map { .string($0.jsonTypeName) },
                    message: error.message,
                    schemaPointer: schemaPointer(of: error, bundle)
                )
            ]
        case "$ref" where children.isEmpty, "$dynamicRef" where children.isEmpty:
            return [
                ValidationFinding(
                    pointer: instancePointer, rule: "unresolvedRef", expected: keywordValue(of: error, bundle),
                    message: error.message, schemaPointer: schemaPointer(of: error, bundle))
            ]
        case "boolean":
            return [ValidationFinding(pointer: instancePointer, rule: "false", actual: actual, message: "No value is allowed here", schemaPointer: schemaPointer(of: error, bundle))]
        default:
            break
        }
        if !children.isEmpty {
            return children.flatMap { findings(from: $0, body: body, bundle: bundle) }
        }
        return [
            ValidationFinding(
                pointer: instancePointer,
                rule: error.keyword,
                expected: keywordValue(of: error, bundle),
                actual: actual,
                message: error.message,
                schemaPointer: schemaPointer(of: error, bundle)
            )
        ]
    }

    /// For a failed `oneOf`/`anyOf`, report the branch the body was most likely meant to match:
    /// the one the `discriminator` property agrees with, else the one with strictly fewest findings.
    /// When no branch stands out, report one finding for the whole composition.
    private func branchFindings(_ error: ValidationError, children: [ValidationError], body: JSONNode, bundle: SchemaBundle) -> [ValidationFinding] {
        let pointer = error.instanceLocation.jsonPointerString
        let branchCount = keywordValue(of: error, bundle)?.arrayValue?.count ?? children.count
        let whole = ValidationFinding(
            pointer: pointer,
            rule: error.keyword,
            expected: .int(branchCount),
            actual: .int(max(0, branchCount - children.count)),
            message: error.keyword == "oneOf" && children.count < branchCount
                ? "The value matches more than one of the \(branchCount) schemas"
                : "The value matches none of the \(branchCount) schemas",
            schemaPointer: schemaPointer(of: error, bundle)
        )
        guard children.count == branchCount, branchCount > 0 else { return [whole] }
        var perBranch = children.map { findings(from: $0, body: body, bundle: bundle) }
        // A branch that fails only on its root type (`{type: null}` next to an object) was not the one meant.
        let typeOnly = perBranch.map { branch in !branch.isEmpty && branch.allSatisfy { $0.rule == "type" && $0.pointer == pointer } }
        if typeOnly.contains(false) {
            perBranch = zip(perBranch, typeOnly).filter { !$0.1 }.map(\.0)
            if perBranch.count == 1, let only = perBranch.first { return only }
        }
        if let property = parentSchema(of: error, bundle)?["discriminator"]?["propertyName"]?.stringValue,
            body.value(at: pointer)?[property] != nil
        {
            let discriminatorPointer = pointer + "/" + Pointer.escape(property)
            let agreeing = perBranch.filter { branch in !branch.contains { $0.pointer == discriminatorPointer } }
            if agreeing.count == 1, let only = agreeing.first { return only }
        }
        let counts = perBranch.map(\.count)
        if let fewest = counts.min(), counts.filter({ $0 == fewest }).count == 1, let index = counts.firstIndex(of: fewest) {
            return perBranch[index]
        }
        return [whole]
    }

    /// Removes duplicates and sorts by pointer, then rule, so output is stable.
    static func normalise(_ findings: [ValidationFinding]) -> [ValidationFinding] {
        var seen: Set<String> = []
        let unique = findings.filter { seen.insert("\($0.pointer)|\($0.rule)").inserted }
        return unique.sorted { ($0.pointer, $0.rule) < ($1.pointer, $1.rule) }
    }
}

/// One schema from the spec made standalone: the target with every local schema it reaches through `$ref`
/// copied under `$defs` and its refs rewritten to point there. Compiling a small document is much faster than
/// resolving fragments of a large spec, and error locations map back to spec pointers through ``origins``.
struct SchemaBundle: @unchecked Sendable {
    let schema: Schema
    let baseURL: String
    /// Where the bundle's root came from in the spec.
    let rootTokens: [String]
    /// `$defs` key to the spec location it was copied from.
    let origins: [String: [String]]

    private static let defsPrefix = "specly:"

    init(root: JSONNode, tokens: [String], id: Int) throws {
        baseURL = "https://specly.invalid/schema/\(id)"
        rootTokens = tokens
        var origins: [String: [String]] = [:]
        var queue: [[String]] = []
        var defs = JSONObject()

        func key(for target: [String]) -> String { Self.defsPrefix + Pointer.pointer(target) }

        func rewrite(_ node: JSONNode) -> JSONNode {
            switch node {
            case .array(let items):
                return .array(items.map(rewrite))
            case .object(let object):
                var copy = JSONObject()
                for (name, value) in object {
                    if name == "$ref", let ref = value.stringValue, ref.hasPrefix("#"), let target = Pointer.tokens(ref) {
                        let defKey = key(for: target)
                        if origins[defKey] == nil {
                            origins[defKey] = target
                            queue.append(target)
                        }
                        copy[name] = .string(Pointer.uriFragment("#/$defs/" + Pointer.escape(defKey)))
                    } else {
                        copy[name] = rewrite(value)
                    }
                }
                return .object(copy)
            default:
                return node
            }
        }

        var top = rewrite(root.value(at: tokens) ?? .bool(true))
        while !queue.isEmpty {
            let target = queue.removeFirst()
            // A dangling target stays a dangling ref inside the bundle and is reported as `unresolvedRef`.
            guard let value = root.value(at: target) else { continue }
            defs[key(for: target)] = rewrite(value)
        }
        if !defs.isEmpty {
            if case .bool(let allowed) = top { top = allowed ? [:] : ["not": [:]] }
            if var object = top.objectValue {
                var merged = object["$defs"]?.objectValue ?? JSONObject()
                for (name, value) in defs { merged[name] = value }
                object["$defs"] = .object(merged)
                top = .object(object)
            }
        }
        self.origins = origins
        guard let url = URL(string: baseURL) else { throw DocumentReadError(message: "bad base URL") }
        let context = Context(dialect: .draft2020_12, formatValidators: DefaultFormatValidators.all)
        schema = try Schema(rawSchema: top.schemaValue, context: context, baseURI: url)
    }

    /// Maps a keyword location inside the bundle back to tokens in the spec.
    func originalTokens(for location: URL) -> [String]? {
        let text = location.absoluteString
        guard text.hasPrefix(baseURL), let hash = text.firstIndex(of: "#"), let tokens = Pointer.tokens(String(text[hash...]))
        else { return nil }
        if tokens.count >= 2, tokens[0] == "$defs", let origin = origins[tokens[1]] {
            return origin + tokens.dropFirst(2)
        }
        return rootTokens + tokens
    }
}
