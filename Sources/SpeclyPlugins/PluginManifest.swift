import Foundation
import SpeclyCore
import Yams

/// Runtime implementation kind for a Specly plugin.
public enum PluginKind: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case builtInExtension
    case quickJS
}

/// Capabilities declared by a plugin manifest.
public enum PluginCapability: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case codeGenerator
    case templateFunction
    case extensionTool
}

/// Metadata describing one code generator exposed by a plugin.
public struct CodeGeneratorDescriptor: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var language: String
    public var syntax: String

    public init(id: String, name: String, language: String, syntax: String) {
        self.id = id
        self.name = name
        self.language = language
        self.syntax = syntax
    }
}

/// Metadata describing one dynamic template function exposed by a plugin.
public struct TemplateFunctionDescriptor: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var name: String
    public var description: String
    public var example: String

    public var id: String { name }

    public init(name: String, description: String, example: String) {
        self.name = name
        self.description = description
        self.example = example
    }
}

/// Parsed representation of a plugin's `plugin.yaml` manifest.
public struct PluginManifest: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var version: String
    public var description: String
    public var author: String?
    public var homepage: String?
    public var kind: PluginKind
    public var entry: String?
    public var capabilities: [PluginCapability]
    public var codeGenerators: [CodeGeneratorDescriptor]
    public var templateFunctions: [TemplateFunctionDescriptor]

    public init(
        id: String,
        name: String,
        version: String,
        description: String,
        author: String? = nil,
        homepage: String? = nil,
        kind: PluginKind,
        entry: String? = nil,
        capabilities: [PluginCapability] = [],
        codeGenerators: [CodeGeneratorDescriptor] = [],
        templateFunctions: [TemplateFunctionDescriptor] = []
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.description = description
        self.author = author
        self.homepage = homepage
        self.kind = kind
        self.entry = entry
        self.capabilities = capabilities
        self.codeGenerators = codeGenerators
        self.templateFunctions = templateFunctions
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case version
        case description
        case author
        case homepage
        case kind
        case entry
        case capabilities
        case codeGenerators
        case templateFunctions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        version = try c.decode(String.self, forKey: .version)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        author = try c.decodeIfPresent(String.self, forKey: .author)
        homepage = try c.decodeIfPresent(String.self, forKey: .homepage)
        kind = try c.decodeIfPresent(PluginKind.self, forKey: .kind) ?? .quickJS
        entry = try c.decodeIfPresent(String.self, forKey: .entry)
        capabilities = try c.decodeIfPresent([PluginCapability].self, forKey: .capabilities) ?? []
        codeGenerators = try c.decodeIfPresent([CodeGeneratorDescriptor].self, forKey: .codeGenerators) ?? []
        templateFunctions = try c.decodeIfPresent([TemplateFunctionDescriptor].self, forKey: .templateFunctions) ?? []
    }

    /// Parses a `plugin.yaml` string and validates its structural fields.
    public static func parse(yaml: String, pluginDirectory: URL? = nil) throws -> PluginManifest {
        let manifest: PluginManifest
        do {
            manifest = try YAMLDecoder().decode(PluginManifest.self, from: yaml)
        } catch {
            throw PluginManifestError.invalidYAML(error.localizedDescription)
        }
        try manifest.validate(pluginDirectory: pluginDirectory)
        return manifest
    }

    /// Parses a `plugin.yaml` file at `url` and validates its fields and entry script.
    public static func load(from manifestURL: URL) throws -> PluginManifest {
        let yaml: String
        do {
            yaml = try String(contentsOf: manifestURL, encoding: .utf8)
        } catch {
            throw PluginManifestError.unreadableManifest(manifestURL.path, error.localizedDescription)
        }
        return try parse(yaml: yaml, pluginDirectory: manifestURL.deletingLastPathComponent())
    }

    /// Validates identifier syntax, required fields, unique descriptors, and optional on-disk entry file.
    public func validate(pluginDirectory: URL? = nil) throws {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else {
            throw PluginManifestError.missingField("id")
        }
        guard Self.isValidIdentifier(trimmedID) else {
            throw PluginManifestError.invalidID(trimmedID)
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PluginManifestError.missingField("name")
        }
        guard !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PluginManifestError.missingField("version")
        }

        if kind == .quickJS {
            guard let entry = entry?.trimmingCharacters(in: .whitespacesAndNewlines), !entry.isEmpty else {
                throw PluginManifestError.missingEntry
            }
            guard Self.isSafeRelativePath(entry) else {
                throw PluginManifestError.unsafeEntryPath(entry)
            }
            if let pluginDirectory {
                let entryURL = pluginDirectory.appendingPathComponent(entry).standardizedFileURL
                let basePath = pluginDirectory.standardizedFileURL.path
                let entryPath = entryURL.path
                guard entryPath == basePath || entryPath.hasPrefix(basePath.hasSuffix("/") ? basePath : basePath + "/") else {
                    throw PluginManifestError.unsafeEntryPath(entry)
                }
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: entryPath, isDirectory: &isDir), !isDir.boolValue else {
                    throw PluginManifestError.missingEntryFile(entry)
                }
            }
        }

        var seenGeneratorIDs = Set<String>()
        for generator in codeGenerators {
            let gid = generator.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !gid.isEmpty else {
                throw PluginManifestError.missingField("codeGenerators[].id")
            }
            guard !generator.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PluginManifestError.missingField("codeGenerators[].name")
            }
            guard seenGeneratorIDs.insert(gid).inserted else {
                throw PluginManifestError.duplicateCodeGeneratorID(gid)
            }
        }

        var seenFunctionNames = Set<String>()
        for fn in templateFunctions {
            let fnName = fn.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard Self.isValidFunctionName(fnName) else {
                throw PluginManifestError.invalidTemplateFunctionName(fnName)
            }
            guard seenFunctionNames.insert(fnName).inserted else {
                throw PluginManifestError.duplicateTemplateFunctionName(fnName)
            }
        }
    }

    private static func isValidIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, !value.hasPrefix("."), !value.contains("..") else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z")
                || (scalar >= "A" && scalar <= "Z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "."
                || scalar == "-"
                || scalar == "_"
        }
    }

    private static func isSafeRelativePath(_ value: String) -> Bool {
        guard !value.isEmpty, !value.hasPrefix("/"), !value.hasPrefix("~"), !value.contains("\\") else {
            return false
        }
        let parts = value.split(separator: "/")
        return !parts.contains("..")
    }

    private static func isValidFunctionName(_ value: String) -> Bool {
        guard let first = value.unicodeScalars.first else { return false }
        let validFirst = (first >= "a" && first <= "z") || (first >= "A" && first <= "Z") || first == "_"
        guard validFirst else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z")
                || (scalar >= "A" && scalar <= "Z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "_"
        }
    }
}

/// Validation and parsing errors for `plugin.yaml`.
public enum PluginManifestError: Error, LocalizedError, Equatable, Sendable {
    case unreadableManifest(String, String)
    case invalidYAML(String)
    case missingField(String)
    case invalidID(String)
    case missingEntry
    case unsafeEntryPath(String)
    case missingEntryFile(String)
    case duplicateCodeGeneratorID(String)
    case invalidTemplateFunctionName(String)
    case duplicateTemplateFunctionName(String)

    public var errorDescription: String? {
        switch self {
        case let .unreadableManifest(path, detail):
            "Could not read plugin manifest at \(path): \(detail)"
        case let .invalidYAML(detail):
            "Invalid plugin.yaml: \(detail)"
        case let .missingField(field):
            "Missing required manifest field: \(field)"
        case let .invalidID(id):
            "Invalid plugin id '\(id)'. Use letters, digits, dots, hyphens, or underscores."
        case .missingEntry:
            "QuickJS plugins must declare an 'entry' script file in plugin.yaml."
        case let .unsafeEntryPath(path):
            "Plugin entry path '\(path)' must be a relative path inside the plugin folder."
        case let .missingEntryFile(path):
            "Plugin entry file '\(path)' was not found."
        case let .duplicateCodeGeneratorID(id):
            "Duplicate code generator id '\(id)' in plugin manifest."
        case let .invalidTemplateFunctionName(name):
            "Invalid template function name '\(name)'. Use an identifier like 'myHelper'."
        case let .duplicateTemplateFunctionName(name):
            "Duplicate template function name '\(name)' in plugin manifest."
        }
    }
}

// MARK: - Code Generation Request Payload

/// A single name/value header entry passed to code generators.
public struct CodeGenKeyValue: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

/// One multipart form field passed to code generators.
public struct CodeGenMultipartPart: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var value: String?
    public var filePath: String?
    public var filename: String?
    public var contentType: String?

    public init(
        name: String,
        value: String? = nil,
        filePath: String? = nil,
        filename: String? = nil,
        contentType: String? = nil
    ) {
        self.name = name
        self.value = value
        self.filePath = filePath
        self.filename = filename
        self.contentType = contentType
    }
}

/// Normalized HTTP request input handed to built-in and QuickJS code generators.
///
/// Matches the JS contract `{ method, url, headers, query, body, contentType }` while optionally
/// retaining structured form, multipart, or file metadata for richer native snippets.
public struct CodeGenRequest: Codable, Equatable, Hashable, Sendable {
    public var method: String
    public var url: String
    public var headers: [CodeGenKeyValue]
    public var query: [CodeGenKeyValue]
    public var body: String?
    public var contentType: String?
    public var formFields: [CodeGenKeyValue]?
    public var multipartParts: [CodeGenMultipartPart]?
    public var filePath: String?

    public init(
        method: String,
        url: String,
        headers: [CodeGenKeyValue] = [],
        query: [CodeGenKeyValue]? = nil,
        body: String? = nil,
        contentType: String? = nil,
        formFields: [CodeGenKeyValue]? = nil,
        multipartParts: [CodeGenMultipartPart]? = nil,
        filePath: String? = nil
    ) {
        self.method = method.uppercased()
        self.url = url
        self.headers = headers
        if let query {
            self.query = query
        } else {
            let parts = URLQuery.split(url)
            self.query = parts.items
                .filter(\.enabled)
                .map { CodeGenKeyValue(name: $0.name, value: $0.value ?? "") }
        }
        self.body = body
        self.contentType = contentType ?? headers.first { $0.name.caseInsensitiveCompare("Content-Type") == .orderedSame }?.value
        self.formFields = formFields
        self.multipartParts = multipartParts
        self.filePath = filePath
    }

    /// Creates a `CodeGenRequest` from a `SpeclyCore.ResolvedRequest`.
    public init(resolved: ResolvedRequest) {
        let headerPairs = resolved.headers.map { CodeGenKeyValue(name: $0.name, value: $0.value) }
        let explicitCT = resolved.headers.first(named: "Content-Type")

        var bodyText: String? = nil
        var inferredCT: String? = explicitCT
        var formFields: [CodeGenKeyValue]? = nil
        var multipartParts: [CodeGenMultipartPart]? = nil
        var filePath: String? = nil

        switch resolved.body {
        case .none:
            break
        case let .json(text):
            bodyText = text
            inferredCT = explicitCT ?? "application/json"
        case let .raw(content, contentType):
            bodyText = content
            inferredCT = explicitCT ?? contentType ?? "text/plain"
        case let .formURLEncoded(fields):
            let enabled = fields.filter(\.enabled)
            formFields = enabled.map { CodeGenKeyValue(name: $0.name, value: $0.value) }
            bodyText = enabled
                .map { "\(Self.percentEncodeForm($0.name))=\(Self.percentEncodeForm($0.value))" }
                .joined(separator: "&")
            inferredCT = explicitCT ?? "application/x-www-form-urlencoded"
        case let .multipart(parts):
            let enabled = parts.filter(\.enabled)
            multipartParts = enabled.map { part in
                switch part.content {
                case let .text(text):
                    return CodeGenMultipartPart(name: part.name, value: text, contentType: part.contentType)
                case let .file(path, filename):
                    return CodeGenMultipartPart(name: part.name, filePath: path, filename: filename, contentType: part.contentType)
                }
            }
            inferredCT = explicitCT ?? "multipart/form-data"
        case let .file(path, contentType):
            filePath = path
            inferredCT = explicitCT ?? contentType ?? ContentTypes.guess(path: path)
        case let .graphql(query, variables, operationName):
            var members: [(String, JSONNode)] = [("query", .string(query))]
            if let op = operationName?.trimmingCharacters(in: .whitespacesAndNewlines), !op.isEmpty {
                members.append(("operationName", .string(op)))
            }
            if let vars = variables?.trimmingCharacters(in: .whitespacesAndNewlines), !vars.isEmpty {
                if let parsed = try? JSONNode.parseJSON(vars), case .object = parsed {
                    members.append(("variables", parsed))
                } else {
                    members.append(("variables", .string(vars)))
                }
            }
            bodyText = JSONNode.object(JSONObject(members)).jsonText()
            inferredCT = explicitCT ?? "application/json"
        }

        self.init(
            method: resolved.method,
            url: resolved.url,
            headers: headerPairs,
            body: bodyText,
            contentType: inferredCT,
            formFields: formFields,
            multipartParts: multipartParts,
            filePath: filePath
        )
    }

    /// Replaces any raw secret values with `{{secretName}}` placeholders across URL, headers, query, and body.
    public func redacting(secrets: [String: String]) -> CodeGenRequest {
        let nonEmpty = secrets
            .filter { !$0.value.isEmpty }
            .sorted { $0.value.count > $1.value.count }
        guard !nonEmpty.isEmpty else { return self }

        func mask(_ input: String) -> String {
            var out = input
            for (name, value) in nonEmpty {
                out = out.replacingOccurrences(of: value, with: "{{\(name)}}")
            }
            return out
        }

        var copy = self
        copy.url = mask(url)
        copy.headers = headers.map { CodeGenKeyValue(name: $0.name, value: mask($0.value)) }
        copy.query = query.map { CodeGenKeyValue(name: $0.name, value: mask($0.value)) }
        copy.body = body.map(mask)
        copy.formFields = formFields?.map { CodeGenKeyValue(name: $0.name, value: mask($0.value)) }
        copy.multipartParts = multipartParts?.map { part in
            CodeGenMultipartPart(
                name: part.name,
                value: part.value.map(mask),
                filePath: part.filePath,
                filename: part.filename,
                contentType: part.contentType
            )
        }
        return copy
    }

    /// Encodes only the standard JS contract fields `{ method, url, headers, query, body, contentType }`
    /// when passing into a QuickJS plugin.
    struct JSContractPayload: Encodable {
        let method: String
        let url: String
        let headers: [CodeGenKeyValue]
        let query: [CodeGenKeyValue]
        let body: String?
        let contentType: String?
    }

    var jsPayload: JSContractPayload {
        JSContractPayload(
            method: method,
            url: url,
            headers: headers,
            query: query,
            body: body,
            contentType: contentType
        )
    }

    static func percentEncodeForm(_ input: String) -> String {
        var out = ""
        for byte in input.utf8 {
            switch byte {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2D, 0x2E, 0x5F, 0x7E:
                out.append(Character(UnicodeScalar(byte)))
            case 0x20:
                out.append("+")
            default:
                out.append(String(format: "%%%02X", byte))
            }
        }
        return out
    }
}
