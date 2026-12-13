import Foundation
import SpeclyCore

/// Something about a body that does not match the spec's template. Text is Specly's own wording.
public struct UploadFinding: Sendable, Codable, Equatable {
    public enum Code: String, Sendable, Codable {
        /// The body is of another kind than the template (a JSON body where the spec wants multipart, text where it
        /// wants a file, no body where one is required).
        case wrongBodyType
        /// A required part (or form field) is missing or off.
        case missingPart
        /// A required file part, or a file body, has no file chosen.
        case missingFile
        /// A file was given where the spec expects text.
        case fileInTextPart
        /// Text was given where the spec expects a file.
        case textInFilePart
        /// The file's content type is not one the spec accepts.
        case contentTypeNotAllowed
        /// A part the spec does not name, when its schema says `additionalProperties: false`.
        case unknownPart
    }

    public var code: Code
    /// The part or field name, when the finding is about one.
    public var part: String?
    /// What the spec accepts (content types, or the body kind).
    public var expected: [String]?
    /// What was given (a content type, or the body kind).
    public var actual: String?
    public var message: String

    public init(code: Code, part: String? = nil, expected: [String]? = nil, actual: String? = nil, message: String) {
        self.code = code
        self.part = part
        self.expected = expected
        self.actual = actual
        self.message = message
    }
}

/// Checks a body against a ``BodyTemplate``. Only parts that are on count.
public enum UploadChecker {
    /// Findings in this order: the body kind; then each template part in order (missing, wrong kind, content type);
    /// then parts the spec does not name. Empty when the body fits.
    public static func check(_ body: Body, against template: BodyTemplate) -> [UploadFinding] {
        guard let given = kind(of: body) else {
            guard template.required else { return [] }
            return [UploadFinding(
                code: .wrongBodyType, expected: [template.kind.rawValue], actual: "none",
                message: "the spec requires \(describe(template.kind)), got no body")]
        }
        guard compatible(template.kind, given) else {
            return [UploadFinding(
                code: .wrongBodyType, expected: [template.kind.rawValue], actual: given.rawValue,
                message: "the spec expects \(describe(template.kind)), got \(describe(given))")]
        }
        switch body {
        case .multipart(let parts):
            return checkParts(parts.filter(\.enabled).map { ($0.name, $0) }, template: template, noun: "part")
        case .formURLEncoded(let fields):
            return checkParts(fields.filter(\.enabled).map { ($0.name, MultipartPart(name: $0.name, content: .text($0.value))) }, template: template, noun: "field")
        case .file(let path, let contentType):
            guard !path.isEmpty else {
                return [UploadFinding(code: .missingFile, message: "choose a file to send")]
            }
            if let finding = contentTypeFinding(path: path, declared: contentType, allowed: template.allowedContentTypes, part: nil) {
                return [finding]
            }
            return []
        default:
            return []
        }
    }

    // MARK: Parts

    private static func checkParts(_ given: [(name: String, part: MultipartPart)], template: BodyTemplate, noun: String) -> [UploadFinding] {
        var findings: [UploadFinding] = []
        for expected in template.parts {
            let matches = given.filter { $0.name == expected.name }.map(\.part)
            if matches.isEmpty {
                if expected.required {
                    findings.append(UploadFinding(code: .missingPart, part: expected.name, message: "missing required \(noun) \(quote(expected.name))"))
                }
                continue
            }
            for part in matches {
                switch (expected.kind, part.content) {
                case (.text, .file):
                    findings.append(UploadFinding(
                        code: .fileInTextPart, part: expected.name, expected: ["text"], actual: "file",
                        message: "\(noun) \(quote(expected.name)) expects text, got a file"))
                case (.file, .text):
                    findings.append(UploadFinding(
                        code: .textInFilePart, part: expected.name, expected: ["file"], actual: "text",
                        message: "\(noun) \(quote(expected.name)) expects a file, got text"))
                case (.file, .file(let path, _)):
                    if path.isEmpty {
                        if expected.required {
                            findings.append(UploadFinding(
                                code: .missingFile, part: expected.name,
                                message: "choose a file for required \(noun) \(quote(expected.name))"))
                        }
                    } else if let finding = contentTypeFinding(
                        path: path, declared: part.contentType, allowed: expected.allowedContentTypes, part: expected.name)
                    {
                        findings.append(finding)
                    }
                case (.text, .text):
                    break
                }
            }
        }
        if !template.additionalParts {
            var reported: Set<String> = []
            for (name, _) in given where !template.parts.contains(where: { $0.name == name }) && !reported.contains(name) {
                reported.insert(name)
                findings.append(UploadFinding(code: .unknownPart, part: name, message: "\(noun) \(quote(name)) is not in the spec"))
            }
        }
        return findings
    }

    /// A finding when the file's type is not allowed. The type is the part's own `Content-Type`, else guessed from
    /// the file path as the transport does (the announced file name does not change it); an unknown extension with
    /// no declared type is not checked.
    private static func contentTypeFinding(path: String, declared: String?, allowed: [String], part: String?) -> UploadFinding? {
        guard !allowed.isEmpty else { return nil }
        let actual: String
        if let declared {
            actual = MediaTypeInfo.essence(declared)
        } else {
            let guessed = ContentTypes.guess(path: path)
            guard guessed != ContentTypes.fallback else { return nil }
            actual = guessed
        }
        guard !UploadMedia.allows(allowed, actual) else { return nil }
        let name = lastComponent(path)
        return UploadFinding(
            code: .contentTypeNotAllowed, part: part, expected: allowed, actual: actual,
            message: "\(quote(name)) is \(actual), the spec accepts \(orList(allowed))")
    }

    // MARK: Text

    private static func kind(of body: Body) -> BodyTemplate.Kind? {
        switch body {
        case .none: nil
        case .json: .json
        case .formURLEncoded: .form
        case .multipart: .multipart
        case .raw: .text
        case .file: .file
        case .graphql: .json
        }
    }

    /// JSON and text bodies are both typed text, so either fits the other.
    private static func compatible(_ expected: BodyTemplate.Kind, _ given: BodyTemplate.Kind) -> Bool {
        if expected == given { return true }
        return [expected, given].allSatisfy { $0 == .json || $0 == .text }
    }

    private static func describe(_ kind: BodyTemplate.Kind) -> String {
        switch kind {
        case .json: "a JSON body"
        case .form: "a form body"
        case .multipart: "a multipart body"
        case .file: "a file"
        case .text: "a text body"
        }
    }

    private static func quote(_ text: String) -> String { "`\(text)`" }

    private static func lastComponent(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    /// `a`, `a or b`, `a, b or c`.
    private static func orList(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " or " + (items.last ?? "")
    }
}
