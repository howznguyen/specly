import Foundation
import SpeclyCore

// Request body templates from a spec: what the Body tab prefills for an operation, with file slots for uploads.
// Rules are pinned by fixtures/openapi/upload/ (see its README).

/// A body the app can fill for one media type of an operation's request body.
public struct BodyTemplate: Sendable, Codable, Equatable {
    /// How the body is edited.
    public enum Kind: String, Sendable, Codable {
        /// JSON text (`application/json`, `*+json`).
        case json
        /// `application/x-www-form-urlencoded` fields, all text.
        case form
        /// `multipart/*` parts: text values and file slots.
        case multipart
        /// One file sent as the whole body (`application/octet-stream`, `image/*`, `application/pdf`, ...).
        case file
        /// Any other text (`text/plain`, XML, ...).
        case text
    }

    /// The media type as written in the spec.
    public var mediaType: String
    public var kind: Kind
    /// The request body's `required`.
    public var required: Bool
    /// Parts of a `multipart` or `form` body, in schema (or parameter) order.
    public var parts: [PartTemplate]
    /// `false` when the schema says `additionalProperties: false`: parts the spec does not name are findings.
    public var additionalParts: Bool
    /// For a `file` body: the file types the spec accepts (`image/png`, `image/*`). Empty means any.
    public var allowedContentTypes: [String]
    /// For a `json` or `text` body: the example text (the example generator's value).
    public var example: String?

    public init(
        mediaType: String, kind: Kind, required: Bool, parts: [PartTemplate] = [], additionalParts: Bool = true,
        allowedContentTypes: [String] = [], example: String? = nil
    ) {
        self.mediaType = mediaType
        self.kind = kind
        self.required = required
        self.parts = parts
        self.additionalParts = additionalParts
        self.allowedContentTypes = allowedContentTypes
        self.example = example
    }
}

/// One part of a multipart or form template.
public struct PartTemplate: Sendable, Codable, Equatable {
    public enum Kind: String, Sendable, Codable {
        case text, file
    }

    public var name: String
    public var kind: Kind
    public var required: Bool
    /// The schema is an array: the part may be sent several times (one file or value each).
    public var repeatable: Bool
    /// A text part's example value (strings as they are, other values as compact JSON). `nil` for file parts.
    public var value: String?
    /// The part's own `Content-Type`, when the spec fixes one (`application/json` for objects, a single concrete
    /// `encoding.contentType`). `nil` means the default (`text/plain` for text, the file's type for files).
    public var contentType: String?
    /// For a file part: the file types the spec accepts (`encoding.contentType`, else `contentMediaType`). Empty
    /// means any.
    public var allowedContentTypes: [String]
    /// For a file part sent as text: `base64` (`format: base64`, or 3.1 `contentEncoding`). `nil` for raw bytes.
    public var transferEncoding: String?
    public var description: String?

    public init(
        name: String, kind: Kind, required: Bool = false, repeatable: Bool = false, value: String? = nil,
        contentType: String? = nil, allowedContentTypes: [String] = [], transferEncoding: String? = nil,
        description: String? = nil
    ) {
        self.name = name
        self.kind = kind
        self.required = required
        self.repeatable = repeatable
        self.value = value
        self.contentType = contentType
        self.allowedContentTypes = allowedContentTypes
        self.transferEncoding = transferEncoding
        self.description = description
    }
}

extension BodyTemplate {
    /// The body to prefill. File parts and file bodies get an empty file slot (`file: ""`); required parts are on,
    /// optional parts are present but off (the app turns a part on when the user fills it). A repeatable part
    /// appears once.
    public func body() -> Body {
        switch kind {
        case .json:
            return .json(example ?? "")
        case .text:
            return .raw(content: example ?? "", contentType: mediaType)
        case .form:
            return .formURLEncoded(parts.map { SpeclyCore.Parameter(name: $0.name, value: $0.value ?? "", enabled: $0.required) })
        case .multipart:
            return .multipart(parts.map { part in
                switch part.kind {
                case .text:
                    return MultipartPart(name: part.name, content: .text(part.value ?? ""), contentType: part.contentType, enabled: part.required)
                case .file:
                    return MultipartPart(name: part.name, content: Self.emptyFileSlot, contentType: part.contentType, enabled: part.required)
                }
            })
        case .file:
            return .file(path: "", contentType: allowedContentTypes.count == 1 ? UploadMedia.concrete(allowedContentTypes[0]) : nil)
        }
    }

    /// The upload contract's empty file slot (worker-0, SPE-7JT2DM): sent like a browser with no file chosen.
    static let emptyFileSlot = MultipartPart.Content.file(path: "", filename: nil)
}

/// Builds ``BodyTemplate``s for operations of one spec.
public struct UploadAdvisor: Sendable {
    private let parsed: ParsedSpec
    private let raw: JSONNode
    private let generator: ExampleGenerator
    private static let maxDepth = 16

    public init(_ parsed: ParsedSpec) {
        self.parsed = parsed
        raw = parsed.document.root
        generator = ExampleGenerator(parsed)
    }

    /// One template per media type of the operation's request body, in today's choice order: the first JSON media
    /// type first, then the others as written. The first is the default; the rest are the alternatives.
    /// Empty when the operation has no request body.
    public func templates(for operation: APIOperation) -> [BodyTemplate] {
        guard let body = operation.requestBody else { return [] }
        let firstJSON = body.content.firstIndex { MediaTypeInfo.isJSON($0.mediaType) }
        var ordered = body.content
        if let firstJSON, firstJSON > 0 { ordered.insert(ordered.remove(at: firstJSON), at: 0) }
        return ordered.map { template(for: $0, operation: operation, required: body.required) }
    }

    /// The templates for `method path`, or empty when there is no such operation.
    public func templates(method: HTTPMethod, path: String) -> [BodyTemplate] {
        parsed.spec.operations.first { $0.method == method && $0.path == path }.map(templates(for:)) ?? []
    }

    // MARK: One media type

    private func template(for media: MediaTypeInfo, operation: APIOperation, required: Bool) -> BodyTemplate {
        let essence = MediaTypeInfo.essence(media.mediaType)
        let schemaTokens = media.schema?.pointer.flatMap(Pointer.tokens)
        var template = BodyTemplate(mediaType: media.mediaType, kind: .text, required: required)
        if essence.hasPrefix("multipart/") || essence == "application/x-www-form-urlencoded" {
            template.kind = essence.hasPrefix("multipart/") ? .multipart : .form
            if let schemaTokens {
                let object = objectParts(schemaTokens, encodingAt: Array(schemaTokens.dropLast()) + ["encoding"])
                template.parts = object.parts
                template.additionalParts = object.additional
            } else {
                template.parts = formDataParts(operation)  // Swagger 2.0 `formData` (no schema pointer)
            }
            if template.kind == .form {
                // A form body has no files: a file field is sent as its text.
                template.parts = template.parts.map {
                    PartTemplate(name: $0.name, kind: .text, required: $0.required, repeatable: $0.repeatable, value: $0.value ?? "", description: $0.description)
                }
            }
            return template
        }
        let schema = schemaTokens.flatMap { resolve($0) }?.node
        if MediaTypeInfo.isJSON(media.mediaType) {
            template.kind = .json
        } else if UploadMedia.isBinary(essence, schema: schema) {
            template.kind = .file
            let declared = schema?["contentMediaType"]?.stringValue.map(UploadMedia.list)
            template.allowedContentTypes = UploadMedia.restricting(declared ?? [essence])
            return template
        }
        if let example = generator.requestBodyExample(for: operation, mediaType: media.mediaType) {
            template.example = template.kind == .json ? example.jsonText(pretty: true) : Self.text(example)
        }
        return template
    }

    // MARK: Object schemas (3.x multipart and form)

    /// The parts of an object schema: its properties in order (through `$ref` and `allOf`), `readOnly` left out.
    private func objectParts(_ tokens: [String], encodingAt encodingTokens: [String]) -> (parts: [PartTemplate], additional: Bool) {
        var properties: [(name: String, tokens: [String])] = []
        var required: Set<String> = []
        var additional = true
        var seen: Set<String> = []
        func collect(_ at: [String], depth: Int, top: Bool) {
            guard depth < Self.maxDepth, let (node, resolvedTokens) = resolve(at) else { return }
            let key = Pointer.fragment(resolvedTokens)
            guard !seen.contains(key) else { return }
            seen.insert(key)
            if top, node["additionalProperties"]?.boolValue == false { additional = false }
            for (index, _) in (node["allOf"]?.arrayValue ?? []).enumerated() {
                collect(resolvedTokens + ["allOf", String(index)], depth: depth + 1, top: false)
            }
            for name in node["properties"]?.objectValue?.keys ?? [] where !properties.contains(where: { $0.name == name }) {
                properties.append((name, resolvedTokens + ["properties", name]))
            }
            for name in node["required"]?.arrayValue?.compactMap(\.stringValue) ?? [] { required.insert(name) }
        }
        collect(tokens, depth: 0, top: true)
        let parts: [PartTemplate] = properties.compactMap { property in
            guard let (node, resolvedTokens) = resolve(property.tokens) else { return nil }
            if node["readOnly"]?.boolValue == true { return nil }
            let encoding = raw.value(at: encodingTokens + [property.name, "contentType"])?.stringValue.map(UploadMedia.list) ?? []
            var part = part(property.name, node: node, tokens: resolvedTokens, encoding: encoding)
            part.required = required.contains(property.name)
            return part
        }
        return (parts, additional)
    }

    /// A part from a property schema (or a Swagger 2.0 `formData` parameter, which has the same keywords).
    private func part(_ name: String, node: JSONNode, tokens: [String], encoding: [String]) -> PartTemplate {
        var part = PartTemplate(name: name, kind: .text, description: node["description"]?.stringValue)
        var schema = node
        var schemaTokens = tokens
        if Self.type(of: node) == "array", let (items, itemTokens) = resolve(tokens + ["items"]) {
            part.repeatable = true
            schema = items
            schemaTokens = itemTokens
        }
        if UploadMedia.isFileSchema(schema, encoding: encoding) {
            part.kind = .file
            part.allowedContentTypes = UploadMedia.restricting(
                encoding.isEmpty ? schema["contentMediaType"]?.stringValue.map(UploadMedia.list) ?? [] : encoding)
            part.contentType = part.allowedContentTypes.count == 1 ? UploadMedia.concrete(part.allowedContentTypes[0]) : nil
            if schema["format"]?.stringValue == "base64" {
                part.transferEncoding = "base64"
            } else if let encoding = schema["contentEncoding"]?.stringValue {
                part.transferEncoding = encoding.lowercased()
            }
            return part
        }
        let example = generator.example(schemaAt: Pointer.fragment(schemaTokens), purpose: .request)
        part.value = example.map(Self.text) ?? ""
        if encoding.count == 1, let concrete = UploadMedia.concrete(encoding[0]) {
            part.contentType = concrete
        } else if Self.type(of: schema) == "object" {
            part.contentType = "application/json"
        }
        return part
    }

    // MARK: Swagger 2.0 formData

    /// `formData` parameters of the path item and the operation (the operation's win by name), in order.
    private func formDataParts(_ operation: APIOperation) -> [PartTemplate] {
        guard let operationTokens = Pointer.tokens(operation.pointer) else { return [] }
        var entries: [(name: String, node: JSONNode, tokens: [String])] = []
        for base in [Array(operationTokens.dropLast()), operationTokens] {
            for (index, _) in (raw.value(at: base + ["parameters"])?.arrayValue ?? []).enumerated() {
                guard let (node, tokens) = resolve(base + ["parameters", String(index)]),
                      node["in"]?.stringValue == "formData", let name = node["name"]?.stringValue else { continue }
                if let existing = entries.firstIndex(where: { $0.name == name }) {
                    entries[existing] = (name, node, tokens)
                } else {
                    entries.append((name, node, tokens))
                }
            }
        }
        return entries.map { entry in
            var part = part(entry.name, node: entry.node, tokens: entry.tokens, encoding: [])
            part.required = entry.node["required"]?.boolValue ?? false
            return part
        }
    }

    // MARK: Helpers

    /// Follows a `$ref` chain from `tokens` in the source document.
    private func resolve(_ tokens: [String]) -> (node: JSONNode, tokens: [String])? {
        var current = tokens
        for _ in 0..<Self.maxDepth {
            guard let node = raw.value(at: current) else { return nil }
            guard let ref = node["$ref"]?.stringValue else { return (node, current) }
            guard let next = Pointer.tokens(ref) else { return nil }
            current = next
        }
        return nil
    }

    static func type(of schema: JSONNode) -> String? {
        switch schema["type"] {
        case .string(let type): return type
        case .array(let types): return types.compactMap(\.stringValue).first { $0 != "null" }
        default:
            if schema["properties"] != nil { return "object" }
            if schema["items"] != nil { return "array" }
            return nil
        }
    }

    /// Text for an example value: strings as they are, everything else compact JSON.
    static func text(_ node: JSONNode) -> String {
        if case .string(let value) = node { return value }
        return node.jsonText()
    }
}

/// Media type rules shared by templates and checks.
enum UploadMedia {
    /// Whole-body media types that carry a file.
    static let binaryTypes: Set<String> = [
        "application/octet-stream", "application/pdf", "application/zip", "application/gzip", "application/x-gzip",
        "application/x-tar", "application/x-7z-compressed", "application/x-bzip2", "application/wasm", "application/msword",
        "application/vnd.ms-excel", "application/vnd.ms-powerpoint",
    ]
    static let binaryMajors: Set<String> = ["image", "audio", "video", "font", "model"]

    /// A file body: a binary media type, or a schema that says the body is a file.
    static func isBinary(_ essence: String, schema: JSONNode?) -> Bool {
        if let schema, isFileSchema(schema, encoding: []) { return true }
        if binaryTypes.contains(essence) || essence.hasPrefix("application/vnd.openxmlformats") { return true }
        let major = essence.split(separator: "/").first.map(String.init) ?? essence
        return binaryMajors.contains(major) && !essence.hasSuffix("+xml")
    }

    /// A schema that holds a file: `format: binary` or `base64`, `contentMediaType` or `contentEncoding` (3.1),
    /// Swagger `type: file`, or a string (or untyped) property whose `encoding.contentType` is not text or JSON.
    static func isFileSchema(_ schema: JSONNode, encoding: [String]) -> Bool {
        let type = UploadAdvisor.type(of: schema)
        if type == "file" { return true }
        if let format = schema["format"]?.stringValue, format == "binary" || format == "base64" { return true }
        if schema["contentMediaType"] != nil || schema["contentEncoding"] != nil { return true }
        guard !encoding.isEmpty, type == nil || type == "string" else { return false }
        return !encoding.contains { isTextual(MediaTypeInfo.essence($0)) }
    }

    static func isTextual(_ essence: String) -> Bool {
        essence.hasPrefix("text/") || MediaTypeInfo.isJSON(essence) || essence.hasSuffix("xml")
    }

    /// `image/png, image/jpeg` as a list.
    static func list(_ value: String) -> [String] {
        value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// An allowed list as a restriction: empty (any file) when it names `application/octet-stream` or `*/*`, which
    /// mean any bytes.
    static func restricting(_ types: [String]) -> [String] {
        types.contains { ["application/octet-stream", "*/*"].contains(MediaTypeInfo.essence($0)) } ? [] : types
    }

    /// The type itself when it names one type (no `*`), else `nil`.
    static func concrete(_ type: String) -> String? {
        type.contains("*") ? nil : type
    }

    /// Whether `actual` is covered by one of `allowed` (`image/*`, `*/*` and exact matches, parameters ignored).
    static func allows(_ allowed: [String], _ actual: String) -> Bool {
        guard !allowed.isEmpty else { return true }
        let wanted = MediaTypeInfo.essence(actual)
        let major = wanted.split(separator: "/").first.map(String.init) ?? wanted
        return allowed.contains { entry in
            let essence = MediaTypeInfo.essence(entry)
            return essence == "*/*" || essence == wanted || essence == "\(major)/*"
        }
    }
}
