import Foundation
import SpeclyCore

/// Reads API docs viewer pages (Swagger UI, ReDoc, Scalar, RapiDoc) to find the spec URL they load.
///
/// Many servers answer their root or `/docs` with such a page while the spec lives elsewhere
/// (`https://petstore.swagger.io/` loads `/v2/swagger.json`). This reads markup and script text only;
/// it never runs scripts.
enum DocsPage {
    enum Viewer: String, Sendable {
        case swaggerUI = "Swagger UI"
        case redoc = "ReDoc"
        case scalar = "Scalar"
        case rapidoc = "RapiDoc"
    }

    /// What one page says.
    struct Reading: Sendable, Equatable {
        var viewer: Viewer
        /// Spec URLs written in the page, in order.
        var specURLs: [String]
        /// Config documents named in the page (Swagger UI `configUrl`).
        var configURLs: [String]
        /// `<script src>` values worth reading (bundles left out): set-up names (``DocsPage/startNames``) first, then page order.
        var scripts: [String]
    }

    /// Recognises a viewer page, or `nil` for any other HTML.
    static func read(html: String) -> Reading? {
        let lowered = html.lowercased()
        let viewer: Viewer
        if lowered.contains("<redoc") || lowered.contains("redoc.init(") || lowered.contains("redoc.standalone") {
            viewer = .redoc
        } else if lowered.contains("<rapi-doc") {
            viewer = .rapidoc
        } else if lowered.contains("id=\"api-reference\"") || lowered.contains("id='api-reference'")
            || lowered.contains("@scalar/api-reference") || lowered.contains("scalar.createapireference")
        {
            viewer = .scalar
        } else if lowered.contains("swagger-ui") || lowered.contains("swaggeruibundle") {
            viewer = .swaggerUI
        } else {
            return nil
        }

        var reading = Reading(viewer: viewer, specURLs: [], configURLs: [], scripts: [])
        let sources = scriptSources(html).filter { !isBundle($0) }
        let preferred = sources.filter { source in
            let name = source.lowercased().split(separator: "/").last.map(String.init) ?? source.lowercased()
            return Self.startNames.contains { name.contains($0) }
        }
        reading.scripts = unique(preferred + sources)
        switch viewer {
        case .redoc:
            reading.specURLs = attributeValues("spec-url", in: html) + captures(of: redocInit, in: html)
        case .rapidoc:
            reading.specURLs = attributeValues("spec-url", in: html)
        case .scalar:
            reading.specURLs = attributeValues("data-url", in: html) + scriptURLs(html)
        case .swaggerUI:
            let script = read(script: html)
            reading.specURLs = script.specURLs
            reading.configURLs = script.configURLs
        }
        reading.specURLs = unique(reading.specURLs)
        reading.configURLs = unique(reading.configURLs)
        return reading
    }

    /// Spec URLs and config URLs in a script (inline or fetched): Swagger UI `url` / `urls` / `configUrl`,
    /// `Redoc.init("...")`, and spec-looking URLs.
    static func read(script text: String) -> (specURLs: [String], configURLs: [String]) {
        (unique(captures(of: redocInit, in: text) + scriptURLs(text)), unique(captures(of: configURL, in: text)))
    }

    /// Viewer bundles and minified libraries: large, and never where a project writes its spec URL.
    static func isBundle(_ source: String) -> Bool {
        let name = (source.split(separator: "?").first.map(String.init) ?? source).lowercased()
        return name.hasSuffix("bundle.js") || name.hasSuffix(".min.js") || name.contains("standalone-preset")
            || name.hasSuffix("redoc.standalone.js") || name.contains("googletagmanager")
    }

    /// Spec URLs in a Swagger UI config document (`{"url": ...}` or `{"urls": [{"url": ...}]}`, as springdoc serves).
    static func read(config node: JSONNode) -> [String] {
        var urls: [String] = []
        if let url = node["url"]?.stringValue { urls.append(url) }
        for entry in node["urls"]?.arrayValue ?? [] {
            if let url = entry["url"]?.stringValue { urls.append(url) }
        }
        return unique(urls)
    }

    /// Inline specs in script or page text: the JSON object after a `swaggerDoc:` (NestJS `swagger-ui-init.js`) or a
    /// `spec:` property (`SwaggerUIBundle({spec: {...}})`), as written. At most ``maxInlineSpecs``, in text order.
    /// Only objects are taken (`spec: spec1` is a variable, not a spec); strings and comments inside are skipped
    /// when finding the closing brace.
    static func inlineSpecs(in text: String) -> [String] {
        let bytes = Array(text.utf8)
        var found: [String] = []
        var i = 0
        while i < bytes.count, found.count < maxInlineSpecs {
            guard let keyEnd = propertyName(bytes, at: i) else { i += 1; continue }
            var j = keyEnd
            while j < bytes.count, bytes[j] == 0x20 || bytes[j] == 0x09 || bytes[j] == 0x0A || bytes[j] == 0x0D { j += 1 }
            guard j < bytes.count, bytes[j] == UInt8(ascii: ":") else { i = keyEnd; continue }
            j += 1
            while j < bytes.count, bytes[j] == 0x20 || bytes[j] == 0x09 || bytes[j] == 0x0A || bytes[j] == 0x0D { j += 1 }
            guard j < bytes.count, bytes[j] == UInt8(ascii: "{"), let end = objectEnd(bytes, from: j) else { i = keyEnd; continue }
            found.append(String(decoding: bytes[j..<end], as: UTF8.self))
            i = end
        }
        return found
    }

    static let maxInlineSpecs = 3
    private static let inlineKeys: [[UInt8]] = [Array("swaggerDoc".utf8), Array("spec".utf8)]

    /// A `swaggerDoc` or `spec` property name starting at `i` (optionally quoted, not part of a longer name):
    /// the index after it.
    private static func propertyName(_ bytes: [UInt8], at i: Int) -> Int? {
        let quote = bytes[i] == UInt8(ascii: "\"") || bytes[i] == UInt8(ascii: "'") ? bytes[i] : nil
        let start = quote == nil ? i : i + 1
        if i > 0, quote == nil, isIdentifier(bytes[i - 1]) { return nil }
        for key in inlineKeys where start + key.count <= bytes.count && bytes[start..<start + key.count].elementsEqual(key) {
            var end = start + key.count
            if let quote {
                guard end < bytes.count, bytes[end] == quote else { continue }
                end += 1
            } else if end < bytes.count, isIdentifier(bytes[end]) {
                continue
            }
            return end
        }
        return nil
    }

    private static func isIdentifier(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == UInt8(ascii: "_") || b == UInt8(ascii: "$")
    }

    /// The index after the `}` that closes the object starting at `start`, skipping strings and comments.
    private static func objectEnd(_ bytes: [UInt8], from start: Int) -> Int? {
        var depth = 0
        var i = start
        while i < bytes.count {
            let b = bytes[i]
            switch b {
            case UInt8(ascii: "\""), UInt8(ascii: "'"), UInt8(ascii: "`"):
                i += 1
                while i < bytes.count, bytes[i] != b {
                    i += bytes[i] == UInt8(ascii: "\\") ? 2 : 1
                }
            case UInt8(ascii: "/") where i + 1 < bytes.count && bytes[i + 1] == UInt8(ascii: "/"):
                while i < bytes.count, bytes[i] != 0x0A { i += 1 }
            case UInt8(ascii: "/") where i + 1 < bytes.count && bytes[i + 1] == UInt8(ascii: "*"):
                i += 2
                while i + 1 < bytes.count, !(bytes[i] == UInt8(ascii: "*") && bytes[i + 1] == UInt8(ascii: "/")) { i += 1 }
                i += 1
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
                if depth == 0 { return i + 1 }
            default:
                break
            }
            i += 1
        }
        return nil
    }

    /// Script names that usually hold a project's viewer set-up; read before other scripts.
    static let startNames = ["init", "config", "setup", "start", "main", "index", "app"]

    // MARK: Text scanning

    // `url: "..."` with any quote; not `configUrl`, `validatorUrl` and the like.
    nonisolated(unsafe) private static let urlProperty = #/(?:^|[^A-Za-z0-9_$])["']?url["']?\s*:\s*(["'`])([^"'`]+)\1/#
    nonisolated(unsafe) private static let configURL = #/(?:^|[^A-Za-z0-9_$])["']?configUrl["']?\s*:\s*(["'`])([^"'`]+)\1/#
    nonisolated(unsafe) private static let redocInit = #/Redoc\.init\(\s*(["'`])([^"'`]+)\1/#
    // A URL-looking token that ends like a spec file or a well-known spec path.
    nonisolated(unsafe) private static let specLiteral = #/(?:https?://|\.{0,2}/)[^\s"'`,=<>()]*?(?:\.json|\.ya?ml|/api-docs|/v3/api-docs|/openapi)(?=["'`,\s)]|$)/#
    nonisolated(unsafe) private static let scriptSource = #/<script\b[^>]*\bsrc\s*=\s*(["'])([^"']+)\1/#

    /// `url:` literals first, then spec-looking URLs anywhere in the text, in order.
    private static func scriptURLs(_ text: String) -> [String] {
        captures(of: urlProperty, in: text) + text.matches(of: specLiteral).map { String($0.output) }
    }

    private static func captures(of regex: Regex<(Substring, Substring, Substring)>, in text: String) -> [String] {
        text.matches(of: regex).map { decodeEntities(String($0.output.2)) }
    }

    private static func scriptSources(_ html: String) -> [String] {
        captures(of: scriptSource, in: html)
    }

    private static func attributeValues(_ name: String, in html: String) -> [String] {
        var values: [String] = []
        let lowered = html.lowercased()
        var searchStart = lowered.startIndex
        let needle = name.lowercased()
        while let range = lowered.range(of: needle, range: searchStart..<lowered.endIndex) {
            searchStart = range.upperBound
            // Must be a whole attribute name followed by `=` and a quoted value.
            if range.lowerBound > lowered.startIndex {
                let before = lowered[lowered.index(before: range.lowerBound)]
                guard before.isWhitespace else { continue }
            }
            var cursor = range.upperBound
            while cursor < lowered.endIndex, lowered[cursor].isWhitespace { cursor = lowered.index(after: cursor) }
            guard cursor < lowered.endIndex, lowered[cursor] == "=" else { continue }
            cursor = lowered.index(after: cursor)
            while cursor < lowered.endIndex, lowered[cursor].isWhitespace { cursor = lowered.index(after: cursor) }
            guard cursor < lowered.endIndex, lowered[cursor] == "\"" || lowered[cursor] == "'" else { continue }
            let quote = lowered[cursor]
            let valueStart = html.index(after: cursor)
            guard let end = html[valueStart...].firstIndex(of: quote) else { continue }
            values.append(decodeEntities(String(html[valueStart..<end])))
        }
        return values
    }

    private static func decodeEntities(_ text: String) -> String {
        text.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        return values.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
