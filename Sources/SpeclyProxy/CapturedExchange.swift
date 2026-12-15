import Foundation
import SpeclyCore
import SpeclyOpenAPI

/// Live OpenAPI validation summary attached to a ``CapturedExchange``.
public struct CapturedSpecValidation: Codable, Equatable, Sendable {
    public var operationMethod: String
    public var operationPath: String
    public var operationId: String?
    public var summary: String?
    public var matchedStatus: String?
    public var matchedMediaType: String?
    public var schemaPointer: String?
    public var findings: [ValidationFinding]

    public var matchesSpec: Bool { findings.isEmpty }

    public init(
        operationMethod: String,
        operationPath: String,
        operationId: String? = nil,
        summary: String? = nil,
        matchedStatus: String? = nil,
        matchedMediaType: String? = nil,
        schemaPointer: String? = nil,
        findings: [ValidationFinding] = []
    ) {
        self.operationMethod = operationMethod
        self.operationPath = operationPath
        self.operationId = operationId
        self.summary = summary
        self.matchedStatus = matchedStatus
        self.matchedMediaType = matchedMediaType
        self.schemaPointer = schemaPointer
        self.findings = findings
    }
}

/// One captured HTTP, decrypted HTTPS, or raw CONNECT tunnel exchange observed by ``CaptureProxyServer``.
public struct CapturedExchange: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var timestamp: Date
    public var scheme: String
    public var host: String
    public var port: Int
    public var method: String
    public var path: String
    public var fullURL: String
    public var isHTTPS: Bool
    public var isTunnelOnly: Bool
    public var mappedLocally: Bool
    public var matchedRuleName: String?
    public var requestHeaders: [HTTPHeader]
    public var requestBodyPreview: String
    public var requestBodyBytes: Int
    public var statusCode: Int?
    public var statusReason: String?
    public var responseHeaders: [HTTPHeader]
    public var responseBodyPreview: String
    public var responseBodyBytes: Int
    public var durationMs: Int
    public var error: String?
    public var specValidation: CapturedSpecValidation?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        scheme: String,
        host: String,
        port: Int,
        method: String,
        path: String,
        fullURL: String,
        isHTTPS: Bool,
        isTunnelOnly: Bool = false,
        mappedLocally: Bool = false,
        matchedRuleName: String? = nil,
        requestHeaders: [HTTPHeader] = [],
        requestBodyPreview: String = "",
        requestBodyBytes: Int = 0,
        statusCode: Int? = nil,
        statusReason: String? = nil,
        responseHeaders: [HTTPHeader] = [],
        responseBodyPreview: String = "",
        responseBodyBytes: Int = 0,
        durationMs: Int = 0,
        error: String? = nil,
        specValidation: CapturedSpecValidation? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.scheme = scheme
        self.host = host
        self.port = port
        self.method = method
        self.path = path
        self.fullURL = fullURL
        self.isHTTPS = isHTTPS
        self.isTunnelOnly = isTunnelOnly
        self.mappedLocally = mappedLocally
        self.matchedRuleName = matchedRuleName
        self.requestHeaders = requestHeaders
        self.requestBodyPreview = requestBodyPreview
        self.requestBodyBytes = requestBodyBytes
        self.statusCode = statusCode
        self.statusReason = statusReason
        self.responseHeaders = responseHeaders
        self.responseBodyPreview = responseBodyPreview
        self.responseBodyBytes = responseBodyBytes
        self.durationMs = durationMs
        self.error = error
        self.specValidation = specValidation
    }

    // MARK: - Save to Specly Collection

    private static let droppedRequestHeaders: Set<String> = [
        "host",
        "content-length",
        "connection",
        "proxy-connection",
        "proxy-authorization",
        "keep-alive",
        "transfer-encoding",
        "accept-encoding",
        "te",
        "trailer",
        "upgrade",
    ]

    /// Converts this captured exchange into a saveable `SpeclyCore.Request`.
    ///
    /// Replaces a matching `baseURL` prefix with `{{baseUrl}}`, extracts query parameters into
    /// `Request.query`, drops transport-managed headers, and replaces sensitive auth/credential
    /// headers and query parameters with safe `{{placeholder}}` templates so secrets are never written to disk.
    public func toSpeclyRequest(baseURL: String? = nil) -> SpeclyCore.Request {
        let normalizedMethod = method.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let finalMethod = normalizedMethod.isEmpty ? "GET" : normalizedMethod

        // Split URL and query items cleanly.
        var targetURL = fullURL
        var queryParams: [SpeclyCore.Parameter] = []
        if var comps = URLComponents(string: fullURL) {
            if let items = comps.queryItems, !items.isEmpty {
                queryParams = items.map { item in
                    let rawVal = item.value ?? ""
                    let safeVal = Self.placeholderForQueryParam(name: item.name, value: rawVal)
                    return SpeclyCore.Parameter(name: item.name, value: safeVal, enabled: true)
                }
                comps.queryItems = nil
                comps.query = nil
            }
            if let password = comps.password, !password.isEmpty {
                comps.password = "{{password}}"
            }
            if let stripped = comps.string {
                targetURL = stripped
            }
        }

        // Substitute matching baseURL prefix with `{{baseUrl}}`.
        if let rawBase = baseURL?.trimmingCharacters(in: .whitespacesAndNewlines), !rawBase.isEmpty {
            var cleanBase = rawBase
            while cleanBase.hasSuffix("/") { cleanBase.removeLast() }
            if !cleanBase.isEmpty, targetURL.lowercased().hasPrefix(cleanBase.lowercased()) {
                let remainder = String(targetURL.dropFirst(cleanBase.count))
                if remainder.isEmpty || remainder.hasPrefix("/") || remainder.hasPrefix("?") {
                    targetURL = "{{baseUrl}}" + (remainder.isEmpty ? "/" : remainder)
                }
            }
        }

        // Filter and redact request headers into safe placeholders.
        var safeHeaders: [SpeclyCore.Parameter] = []
        for header in requestHeaders {
            let lower = header.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if Self.droppedRequestHeaders.contains(lower) { continue }
            let safeValue = Self.placeholderForHeader(header)
            safeHeaders.append(SpeclyCore.Parameter(name: header.name, value: safeValue, enabled: true))
        }

        // Convert captured request body preview into a Specly Body.
        let body = Self.makeRequestBody(
            preview: requestBodyPreview,
            contentType: requestHeaders.first(named: "Content-Type")
        )

        return SpeclyCore.Request(
            name: Self.suggestedRequestName(method: finalMethod, path: path),
            method: finalMethod,
            url: targetURL,
            query: queryParams,
            headers: safeHeaders,
            auth: .inherit,
            body: body
        )
    }

    // MARK: - Redacted Markdown & cURL Export

    /// Produces a concise, secret-redacted Markdown report suitable for pasting into AI coding agents,
    /// including any live OpenAPI schema drift findings and zero raw credentials.
    public func redactedMarkdownForAI() -> String {
        let findings: [BugReportExport.Finding] = specValidation?.findings.map { finding in
            let field = finding.pointer.isEmpty ? finding.rule : finding.pointer
            return BugReportExport.Finding(field: field, message: finding.message, severity: .mismatch)
        } ?? []

        let checkedAgainst: String?
        if let spec = specValidation {
            let statusNote = spec.matchesSpec ? "matches spec" : "\(spec.findings.count) drift"
            checkedAgainst = "\(spec.operationMethod) \(spec.operationPath) (\(statusNote))"
        } else {
            checkedAgainst = nil
        }

        var statusParts: [String] = []
        if let statusReason, !statusReason.isEmpty {
            statusParts.append(statusReason)
        }
        if mappedLocally {
            let ruleSuffix = matchedRuleName.map { ": \($0)" } ?? ""
            statusParts.append("Mapped Local\(ruleSuffix)")
        } else if isTunnelOnly {
            statusParts.append("HTTPS Passthrough Tunnel")
        }
        if let error, !error.isEmpty {
            statusParts.append("Error: \(error)")
        }

        let report = BugReportExport.Report(
            method: method,
            url: fullURL,
            statusCode: statusCode ?? 0,
            statusText: statusParts.joined(separator: " | "),
            durationMs: durationMs,
            httpVersion: isTunnelOnly ? "TUNNEL" : "HTTP/1.1",
            checkedAgainst: checkedAgainst,
            findings: findings,
            requestHeaders: requestHeaders,
            requestBody: requestBodyPreview.isEmpty ? nil : requestBodyPreview,
            responseHeaders: responseHeaders,
            responseBody: responseBodyPreview.isEmpty ? nil : responseBodyPreview,
            responseBodyByteCount: responseBodyBytes
        )
        return BugReportExport.markdown(report)
    }

    /// Produces a secret-redacted cURL command for this captured exchange.
    public func redactedCurlCommand() -> String {
        let safeURL = BugReportExport.redactURL(fullURL)
        let upperMethod = method.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let effectiveMethod = upperMethod.isEmpty ? "GET" : upperMethod
        let hasBody = !requestBodyPreview.isEmpty

        var args: [String] = ["curl " + Self.shellQuote(safeURL)]
        let implied = hasBody ? "POST" : "GET"
        if effectiveMethod == "HEAD", !hasBody {
            args.append("--head")
        } else if effectiveMethod != implied {
            args.append("-X " + Self.shellQuote(effectiveMethod))
        }

        for header in requestHeaders {
            let lower = header.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if Self.droppedRequestHeaders.contains(lower) { continue }
            let redacted = BugReportExport.redactHeader(header)
            let line = redacted.value.isEmpty ? "\(redacted.name);" : "\(redacted.name): \(redacted.value)"
            args.append("-H " + Self.shellQuote(line))
        }

        if hasBody {
            args.append("--data-raw " + Self.shellQuote(requestBodyPreview))
        }
        return args.joined(separator: " \\\n  ")
    }

    // MARK: - Helpers

    private static func placeholderForHeader(_ header: HTTPHeader) -> String {
        let lower = header.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rawValue = header.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawValue.isEmpty else { return rawValue }
        if BugReportExport.isOnlyTemplates(rawValue) { return rawValue }

        if lower == "authorization" || lower == "proxy-authorization" {
            let parts = rawValue.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            if parts.count == 2 {
                let scheme = String(parts[0])
                switch scheme.lowercased() {
                case "bearer":
                    return "\(scheme) {{accessToken}}"
                case "basic":
                    return "\(scheme) {{credentials}}"
                default:
                    return "\(scheme) {{authToken}}"
                }
            }
            return "{{authToken}}"
        }

        if lower == "cookie" {
            let pairs = rawValue.split(separator: ";").compactMap { segment -> String? in
                let trimmed = segment.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { return nil }
                if let eq = trimmed.firstIndex(of: "=") {
                    let key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
                    let safeKey = sanitizeIdentifier(key, fallback: "cookie")
                    return "\(key)={{\(safeKey)}}"
                }
                return "{{cookie}}"
            }
            return pairs.isEmpty ? "{{cookie}}" : pairs.joined(separator: "; ")
        }

        if BugReportExport.isSensitiveHeader(header.name) {
            let varName = camelCaseIdentifier(header.name, fallback: "apiKey")
            return "{{\(varName)}}"
        }

        return header.value
    }

    private static func placeholderForQueryParam(name: String, value: String) -> String {
        guard !value.isEmpty, !BugReportExport.isOnlyTemplates(value) else { return value }
        let lower = name.lowercased()
        let sensitiveFragments = [
            "token", "secret", "password", "passwd", "apikey", "api_key", "key", "auth", "signature", "sig", "session",
        ]
        if sensitiveFragments.contains(where: { lower.contains($0) }) {
            let varName = camelCaseIdentifier(name, fallback: "secretParam")
            return "{{\(varName)}}"
        }
        return value
    }

    private static func makeRequestBody(preview: String, contentType: String?) -> Body {
        guard !preview.isEmpty else { return .none }
        let essence = contentType?
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespaces)
            .lowercased() ?? ""

        if essence == "application/json" || essence.hasSuffix("+json") || essence.hasSuffix("/json") {
            return .json(preview)
        }
        if essence == "application/x-www-form-urlencoded" {
            let fields = preview.split(separator: "&").map { pair -> SpeclyCore.Parameter in
                if let eq = pair.firstIndex(of: "=") {
                    let key = String(pair[..<eq]).removingPercentEncoding ?? String(pair[..<eq])
                    let rawVal = String(pair[pair.index(after: eq)...]).removingPercentEncoding ?? String(pair[pair.index(after: eq)...])
                    let safeVal = placeholderForQueryParam(name: key, value: rawVal)
                    return SpeclyCore.Parameter(name: key, value: safeVal, enabled: true)
                }
                let key = String(pair).removingPercentEncoding ?? String(pair)
                return SpeclyCore.Parameter(name: key, value: "", enabled: true)
            }
            return .formURLEncoded(fields)
        }
        return .raw(content: preview, contentType: contentType)
    }

    private static func suggestedRequestName(method: String, path: String) -> String {
        let pathOnly = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? path
        let segments = pathOnly
            .split(separator: "/")
            .map { sanitizeIdentifier(String($0), fallback: "") }
            .filter { !$0.isEmpty }
        let stem = ([method.lowercased()] + segments.prefix(4)).joined(separator: "-")
        return stem.isEmpty ? "captured-request" : stem
    }

    private static func sanitizeIdentifier(_ raw: String, fallback: String) -> String {
        let cleaned = raw.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-" {
                return Character(scalar)
            }
            return "-"
        }
        let collapsed = String(cleaned)
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
        return collapsed.isEmpty ? fallback : collapsed
    }

    private static func camelCaseIdentifier(_ raw: String, fallback: String) -> String {
        let parts = raw
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { !$0.isEmpty }
        guard let first = parts.first else { return fallback }
        let tail = parts.dropFirst().map { part -> String in
            guard let head = part.first else { return "" }
            return head.uppercased() + part.dropFirst()
        }
        return ([first] + tail).joined()
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
