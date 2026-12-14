import Foundation

/// Pure Swift Markdown formatter for "Copy for AI / Bug Report".
///
/// Produces a concise, paste-ready Markdown report for coding agents and issue trackers while
/// automatically redacting credentials (`Authorization`, `Cookie`, `Set-Cookie`, `X-API-Key`,
/// sensitive query parameters, URL passwords, and any explicit secret values passed by the caller).
public enum BugReportExport {
    /// Default body cap (4 KB) so pasted reports stay focused and token-friendly.
    public static let defaultMaxBodyBytes = 4096
    public static let redactedToken = "<redacted>"

    /// One spec-check finding (mismatch or warning) attached to the response.
    public struct Finding: Equatable, Hashable, Sendable {
        public enum Severity: String, Equatable, Hashable, Sendable {
            case mismatch
            case warning
        }

        public var field: String
        public var message: String
        public var severity: Severity

        public init(field: String, message: String, severity: Severity = .mismatch) {
            self.field = field
            self.message = message
            self.severity = severity
        }
    }

    /// A known secret value to scrub everywhere in the report, replaced with `{{name}}` when a
    /// variable name is given, or `<redacted>` otherwise.
    public struct SecretEntry: Equatable, Hashable, Sendable {
        public var value: String
        public var placeholderName: String?

        public init(value: String, placeholderName: String? = nil) {
            self.value = value
            self.placeholderName = placeholderName
        }

        var replacement: String {
            if let placeholderName, !placeholderName.isEmpty {
                return "{{\(placeholderName)}}"
            }
            return BugReportExport.redactedToken
        }
    }

    /// Input describing one HTTP exchange and its validation findings.
    public struct Report: Equatable, Sendable {
        public var method: String
        public var url: String
        public var statusCode: Int
        public var statusText: String
        public var durationMs: Int?
        public var httpVersion: String?
        public var checkedAgainst: String?
        public var findings: [Finding]
        public var totalFindingCount: Int?
        public var requestHeaders: [HTTPHeader]
        public var requestBody: String?
        public var curlCommand: String?
        public var responseHeaders: [HTTPHeader]
        public var responseBody: String?
        public var responseBodyByteCount: Int?
        public var secrets: [SecretEntry]
        public var maxBodyBytes: Int

        public init(
            method: String,
            url: String,
            statusCode: Int,
            statusText: String = "",
            durationMs: Int? = nil,
            httpVersion: String? = nil,
            checkedAgainst: String? = nil,
            findings: [Finding] = [],
            totalFindingCount: Int? = nil,
            requestHeaders: [HTTPHeader] = [],
            requestBody: String? = nil,
            curlCommand: String? = nil,
            responseHeaders: [HTTPHeader] = [],
            responseBody: String? = nil,
            responseBodyByteCount: Int? = nil,
            secrets: [SecretEntry] = [],
            secretValues: [String] = [],
            maxBodyBytes: Int = BugReportExport.defaultMaxBodyBytes
        ) {
            self.method = method
            self.url = url
            self.statusCode = statusCode
            self.statusText = statusText
            self.durationMs = durationMs
            self.httpVersion = httpVersion
            self.checkedAgainst = checkedAgainst
            self.findings = findings
            self.totalFindingCount = totalFindingCount
            self.requestHeaders = requestHeaders
            self.requestBody = requestBody
            self.curlCommand = curlCommand
            self.responseHeaders = responseHeaders
            self.responseBody = responseBody
            self.responseBodyByteCount = responseBodyByteCount
            self.secrets = secrets + secretValues.map { SecretEntry(value: $0) }
            self.maxBodyBytes = max(1, maxBodyBytes)
        }
    }

    // MARK: Public API

    /// Formats a redacted Markdown bug report ready to paste into an AI coding agent or issue tracker.
    public static func markdown(_ report: Report) -> String {
        let sortedSecrets = normalizedSecrets(report.secrets)
        let method = report.method.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let safeMethod = method.isEmpty ? "GET" : method
        let safeURL = scrubSecrets(redactURL(report.url), secrets: sortedSecrets)

        var sections: [String] = []

        // Heading and summary bullets
        var summaryLines: [String] = ["### \(safeMethod) \(safeURL)", ""]
        var statusLine = statusDisplay(code: report.statusCode, text: report.statusText)
        if let durationMs = report.durationMs {
            statusLine += " · \(formatDuration(durationMs))"
        }
        if let version = report.httpVersion?.trimmingCharacters(in: .whitespacesAndNewlines), !version.isEmpty {
            statusLine += " · \(version)"
        }
        summaryLines.append("- **Status:** `\(statusLine)`")
        if let checked = report.checkedAgainst?.trimmingCharacters(in: .whitespacesAndNewlines), !checked.isEmpty {
            summaryLines.append("- **Spec check:** `\(scrubSecrets(checked, secrets: sortedSecrets))`")
        }
        sections.append(summaryLines.joined(separator: "\n"))

        // Spec drift / findings
        if !report.findings.isEmpty {
            let total = max(report.totalFindingCount ?? report.findings.count, report.findings.count)
            var lines = ["#### Spec Drift / Findings (\(total))"]
            for finding in report.findings {
                let field = scrubSecrets(finding.field, secrets: sortedSecrets)
                let message = scrubSecrets(finding.message, secrets: sortedSecrets)
                lines.append("- [\(finding.severity.rawValue)] `\(field)`: \(message)")
            }
            if total > report.findings.count {
                lines.append("- ... and \(total - report.findings.count) more")
            }
            sections.append(lines.joined(separator: "\n"))
        }

        // Request section (headers, optional body, redacted cURL)
        let redactedReqHeaders = report.requestHeaders.map { redactHeader($0, secrets: sortedSecrets) }
        let redactedReqBody: String? = report.requestBody.flatMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let scrubbed = scrubSecrets(redactJSONSecrets(raw), secrets: sortedSecrets)
            return truncate(scrubbed, maxBytes: report.maxBodyBytes, totalBytes: nil).text
        }
        let redactedCurl: String
        if let provided = report.curlCommand?.trimmingCharacters(in: .whitespacesAndNewlines), !provided.isEmpty {
            redactedCurl = scrubSecrets(redactCurl(provided, secrets: sortedSecrets), secrets: sortedSecrets)
        } else {
            redactedCurl = buildRedactedCurl(method: safeMethod, url: safeURL, headers: redactedReqHeaders, body: redactedReqBody)
        }

        var requestParts: [String] = ["#### Request"]
        if !redactedReqHeaders.isEmpty {
            let headerBlock = redactedReqHeaders.map { "\($0.name): \($0.value)" }.joined(separator: "\n")
            requestParts.append("**Headers**\n" + fencedBlock(headerBlock, language: "http"))
        }
        if let redactedReqBody {
            requestParts.append("**Body**\n" + fencedBlock(redactedReqBody, language: languageHint(for: redactedReqBody, headers: redactedReqHeaders)))
        }
        requestParts.append("**cURL**\n" + fencedBlock(redactedCurl, language: "sh"))
        sections.append(requestParts.joined(separator: "\n\n"))

        // Response headers (only sensitive-redacted, optional when provided and non-empty)
        let redactedResHeaders = report.responseHeaders.map { redactHeader($0, secrets: sortedSecrets) }

        // Response body
        if let rawBody = report.responseBody, !rawBody.isEmpty {
            let totalBytes = max(report.responseBodyByteCount ?? rawBody.utf8.count, rawBody.utf8.count)
            let scrubbed = scrubSecrets(rawBody, secrets: sortedSecrets)
            let truncated = truncate(scrubbed, maxBytes: report.maxBodyBytes, totalBytes: totalBytes)
            let sizeLabel = formatBytes(totalBytes)
            let heading = truncated.wasTruncated
                ? "#### Response Body (\(sizeLabel) total, truncated to \(formatBytes(truncated.shownBytes)))"
                : "#### Response Body (\(sizeLabel))"
            let lang = languageHint(for: truncated.text, headers: redactedResHeaders)
            sections.append(heading + "\n" + fencedBlock(truncated.text, language: lang))
        } else {
            sections.append("#### Response Body\n_Empty response body._")
        }

        return sections.joined(separator: "\n\n") + "\n"
    }

    // MARK: Redaction primitives (internal for direct testing)

    /// Exact sensitive header names (lowercased).
    static let sensitiveHeaderNames: Set<String> = [
        "authorization",
        "proxy-authorization",
        "cookie",
        "set-cookie",
        "x-api-key",
        "api-key",
        "apikey",
        "x-auth-token",
        "x-access-token",
        "x-csrf-token",
        "x-xsrf-token",
        "x-secret-key",
        "x-session-token",
        "x-amz-security-token",
        "private-token",
    ]

    private static let sensitiveNameFragments = [
        "token", "secret", "password", "passwd", "apikey", "accesskey",
        "privatekey", "clientsecret", "credential", "cookie", "sessionid",
    ]

    private static let sensitiveQueryNames: Set<String> = [
        "api_key", "apikey", "key", "token", "access_token", "refresh_token",
        "id_token", "secret", "client_secret", "password", "passwd", "auth",
        "signature", "sig", "x-api-key", "session", "session_id",
        "x-amz-signature", "x-amz-security-token", "x-amz-credential",
    ]

    private static let authSchemes: Set<String> = [
        "bearer", "basic", "token", "digest", "apikey", "hmac", "aws4-hmac-sha256",
    ]

    private static let setCookieAttributes: Set<String> = [
        "expires", "max-age", "domain", "path", "secure", "httponly", "samesite", "priority", "partitioned",
    ]

    /// True if a header name carries credentials or session material.
    public static func isSensitiveHeader(_ name: String) -> Bool {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if sensitiveHeaderNames.contains(lower) { return true }
        let normalized = lower.filter { $0 != "-" && $0 != "_" && $0 != "." }
        return sensitiveNameFragments.contains { normalized.contains($0) }
    }

    /// Redacts a single header while preserving safe `{{template}}` placeholders and auth scheme prefixes.
    public static func redactHeader(_ header: HTTPHeader, secrets: [SecretEntry] = []) -> HTTPHeader {
        let sorted = normalizedSecrets(secrets)
        let lowerName = header.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rawValue = header.value

        if lowerName == "cookie" {
            return HTTPHeader(header.name, redactCookieHeader(rawValue, isSetCookie: false, secrets: sorted))
        }
        if lowerName == "set-cookie" {
            return HTTPHeader(header.name, redactCookieHeader(rawValue, isSetCookie: true, secrets: sorted))
        }
        if lowerName == "authorization" || lowerName == "proxy-authorization" {
            return HTTPHeader(header.name, redactAuthorizationValue(rawValue, secrets: sorted))
        }
        if isSensitiveHeader(header.name) {
            let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return header }
            if isOnlyTemplates(trimmed) { return header }
            if let placeholder = exactSecretReplacement(for: trimmed, secrets: sorted) {
                return HTTPHeader(header.name, placeholder)
            }
            return HTTPHeader(header.name, redactedToken)
        }
        return HTTPHeader(header.name, scrubSecrets(rawValue, secrets: sorted))
    }

    /// Redacts sensitive query parameters and URL userinfo passwords while preserving `{{var}}`.
    public static func redactURL(_ urlString: String) -> String {
        guard var components = URLComponents(string: urlString) else {
            return redactURLFallback(urlString)
        }
        var changed = false
        if let password = components.password, !password.isEmpty, !isOnlyTemplates(password) {
            components.password = redactedToken
            changed = true
        }
        if let items = components.queryItems, !items.isEmpty {
            let redactedItems = items.map { item -> URLQueryItem in
                guard isSensitiveQueryParam(item.name), let value = item.value, !value.isEmpty, !isOnlyTemplates(value) else {
                    return item
                }
                changed = true
                return URLQueryItem(name: item.name, value: redactedToken)
            }
            if changed { components.queryItems = redactedItems }
        }
        guard changed, let rendered = components.string else {
            return redactURLFallback(urlString)
        }
        // Keep `<redacted>` human-readable rather than percent-encoded `%3Credacted%3E`.
        return rendered.replacingOccurrences(of: "%3Credacted%3E", with: redactedToken)
    }

    /// Scrubs sensitive `-H` / `--header`, `-b` / `--cookie`, `-u` / `--user`, and URL tokens from a cURL command.
    static func redactCurl(_ curl: String, secrets: [SecretEntry]) -> String {
        var result = curl

        // 1. Redact header flags: -H 'Name: Value', --header "Name: Value"
        let headerPattern = #"((?:-H|--header)\s+)(?:'([^']*)'|"([^"]*)")"#
        if let regex = try? NSRegularExpression(pattern: headerPattern, options: []) {
            let ns = result as NSString
            let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                let prefix = ns.substring(with: match.range(at: 1))
                let isSingle = match.range(at: 2).location != NSNotFound
                let quote = isSingle ? "'" : "\""
                let contentRange = isSingle ? match.range(at: 2) : match.range(at: 3)
                guard contentRange.location != NSNotFound else { continue }
                let headerText = ns.substring(with: contentRange)
                guard let colon = headerText.firstIndex(of: ":") else { continue }
                let name = String(headerText[..<colon]).trimmingCharacters(in: .whitespaces)
                let value = String(headerText[headerText.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                let redacted = redactHeader(HTTPHeader(name, value), secrets: secrets)
                let replacement = "\(prefix)\(quote)\(redacted.name): \(redacted.value)\(quote)"
                result = (result as NSString).replacingCharacters(in: match.range, with: replacement)
            }
        }

        // 2. Redact -u / --user credentials
        let userPattern = #"((?:-u|--user)\s+)(?:'([^']*)'|"([^"]*)"|(\S+))"#
        if let regex = try? NSRegularExpression(pattern: userPattern, options: []) {
            let ns = result as NSString
            let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                let prefix = ns.substring(with: match.range(at: 1))
                let rawValue: String
                let quote: String
                if match.range(at: 2).location != NSNotFound {
                    rawValue = ns.substring(with: match.range(at: 2))
                    quote = "'"
                } else if match.range(at: 3).location != NSNotFound {
                    rawValue = ns.substring(with: match.range(at: 3))
                    quote = "\""
                } else if match.range(at: 4).location != NSNotFound {
                    rawValue = ns.substring(with: match.range(at: 4))
                    quote = "'"
                } else {
                    continue
                }
                if isOnlyTemplates(rawValue) { continue }
                let redactedPair: String
                if let colon = rawValue.firstIndex(of: ":") {
                    let userPart = String(rawValue[..<colon])
                    let passPart = String(rawValue[rawValue.index(after: colon)...])
                    if isOnlyTemplates(passPart) {
                        redactedPair = rawValue
                    } else {
                        redactedPair = "\(userPart):\(redactedToken)"
                    }
                } else {
                    redactedPair = redactedToken
                }
                let replacement = "\(prefix)\(quote)\(redactedPair)\(quote)"
                result = (result as NSString).replacingCharacters(in: match.range, with: replacement)
            }
        }

        // 3. Redact -b / --cookie flags
        let cookiePattern = #"((?:-b|--cookie)\s+)(?:'([^']*)'|"([^"]*)")"#
        if let regex = try? NSRegularExpression(pattern: cookiePattern, options: []) {
            let ns = result as NSString
            let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                let prefix = ns.substring(with: match.range(at: 1))
                let isSingle = match.range(at: 2).location != NSNotFound
                let quote = isSingle ? "'" : "\""
                let contentRange = isSingle ? match.range(at: 2) : match.range(at: 3)
                guard contentRange.location != NSNotFound else { continue }
                let cookieText = ns.substring(with: contentRange)
                let redacted = redactCookieHeader(cookieText, isSetCookie: false, secrets: secrets)
                let replacement = "\(prefix)\(quote)\(redacted)\(quote)"
                result = (result as NSString).replacingCharacters(in: match.range, with: replacement)
            }
        }

        // 4. Redact URLs appearing inside the cURL command
        let urlPattern = #"https?://[^\s'"\\]+"#
        if let regex = try? NSRegularExpression(pattern: urlPattern, options: []) {
            let ns = result as NSString
            let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                let found = ns.substring(with: match.range)
                let redacted = redactURL(found)
                if redacted != found {
                    result = (result as NSString).replacingCharacters(in: match.range, with: redacted)
                }
            }
        }

        return result
    }

    // MARK: Private helpers

    private static func normalizedSecrets(_ entries: [SecretEntry]) -> [SecretEntry] {
        var seen: Set<String> = []
        var filtered: [SecretEntry] = []
        for entry in entries where !entry.value.isEmpty {
            if seen.insert(entry.value).inserted {
                filtered.append(entry)
            }
        }
        // Longest first so a shorter secret substring never leaves a tail of a longer secret behind.
        return filtered.sorted { $0.value.utf8.count > $1.value.utf8.count }
    }

    private static func exactSecretReplacement(for value: String, secrets: [SecretEntry]) -> String? {
        secrets.first { $0.value == value }?.replacement
    }

    private static func scrubSecrets(_ text: String, secrets: [SecretEntry]) -> String {
        guard !secrets.isEmpty, !text.isEmpty else { return text }
        var out = text
        for entry in secrets {
            if out.contains(entry.value) {
                out = out.replacingOccurrences(of: entry.value, with: entry.replacement)
            }
        }
        return out
    }

    private static func redactAuthorizationValue(_ raw: String, secrets: [SecretEntry]) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return raw }
        if isOnlyTemplates(trimmed) { return raw }

        let parts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        if parts.count == 2, authSchemes.contains(parts[0].lowercased()) {
            let scheme = String(parts[0])
            let credential = String(parts[1]).trimmingCharacters(in: .whitespaces)
            if isOnlyTemplates(credential) { return "\(scheme) \(credential)" }
            if let placeholder = exactSecretReplacement(for: credential, secrets: secrets) {
                return "\(scheme) \(placeholder)"
            }
            return "\(scheme) \(redactedToken)"
        }
        if let placeholder = exactSecretReplacement(for: trimmed, secrets: secrets) {
            return placeholder
        }
        return redactedToken
    }

    private static func redactCookieHeader(_ raw: String, isSetCookie: Bool, secrets: [SecretEntry]) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return raw }
        if isOnlyTemplates(trimmed) { return raw }

        let segments = trimmed.split(separator: ";", omittingEmptySubsequences: false)
        var out: [String] = []
        for (index, segment) in segments.enumerated() {
            let piece = segment.trimmingCharacters(in: .whitespaces)
            guard !piece.isEmpty else { continue }
            if isSetCookie && index > 0 {
                // Keep non-sensitive Set-Cookie attributes (Path, HttpOnly, Secure, SameSite, ...).
                let key = piece.split(separator: "=", maxSplits: 1).first.map { String($0).trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
                if setCookieAttributes.contains(key) {
                    out.append(piece)
                } else if let eq = piece.firstIndex(of: "=") {
                    let name = String(piece[..<eq]).trimmingCharacters(in: .whitespaces)
                    out.append("\(name)=\(redactedToken)")
                } else {
                    out.append(piece)
                }
                continue
            }
            if let eq = piece.firstIndex(of: "=") {
                let name = String(piece[..<eq]).trimmingCharacters(in: .whitespaces)
                let val = String(piece[piece.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                if isOnlyTemplates(val) {
                    out.append("\(name)=\(val)")
                } else if let placeholder = exactSecretReplacement(for: val, secrets: secrets) {
                    out.append("\(name)=\(placeholder)")
                } else {
                    out.append("\(name)=\(redactedToken)")
                }
            } else {
                out.append(redactedToken)
            }
        }
        return out.isEmpty ? redactedToken : out.joined(separator: "; ")
    }

    private static func isSensitiveQueryParam(_ name: String) -> Bool {
        let lower = name.lowercased()
        if sensitiveQueryNames.contains(lower) { return true }
        let normalized = lower.filter { $0 != "-" && $0 != "_" && $0 != "." }
        return sensitiveNameFragments.contains { normalized.contains($0) }
    }

    /// Handles URLs containing `{{templates}}` that `URLComponents` refuses to parse.
    private static func redactURLFallback(_ urlString: String) -> String {
        guard let qIndex = urlString.firstIndex(of: "?") else { return urlString }
        let base = String(urlString[..<qIndex])
        let afterQ = String(urlString[urlString.index(after: qIndex)...])
        let parts = afterQ.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let query = String(parts[0])
        let fragment = parts.count > 1 ? "#" + String(parts[1]) : ""

        let pairs = query.split(separator: "&", omittingEmptySubsequences: false).map { pair -> String in
            guard let eq = pair.firstIndex(of: "=") else { return String(pair) }
            let key = String(pair[..<eq])
            let value = String(pair[pair.index(after: eq)...])
            if isSensitiveQueryParam(key), !value.isEmpty, !isOnlyTemplates(value) {
                return "\(key)=\(redactedToken)"
            }
            return String(pair)
        }
        return "\(base)?\(pairs.joined(separator: "&"))\(fragment)"
    }

    /// Redacts obvious literal secret keys in JSON request bodies (e.g. `"password": "..."`, `"apiKey": "..."`).
    private static func redactJSONSecrets(_ body: String) -> String {
        let pattern = #"("(?:[^"]*(?:password|passwd|secret|token|api_?key|access_?key|private_?key|client_?secret)[^"]*)"\s*:\s*")((?:[^"\\]|\\.)*)(")"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return body }
        var result = body
        let ns = result as NSString
        let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            let value = ns.substring(with: match.range(at: 2))
            if value.isEmpty || isOnlyTemplates(value) { continue }
            result = (result as NSString).replacingCharacters(in: match.range(at: 2), with: redactedToken)
        }
        return result
    }

    /// True when the value consists solely of `{{variable}}` placeholders and whitespace.
    public static func isOnlyTemplates(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        var rest = Substring(trimmed)
        var sawTemplate = false
        while let open = rest.range(of: "{{") {
            if !rest[..<open.lowerBound].allSatisfy({ $0 == " " || $0 == ":" }) { return false }
            guard let close = rest[open.upperBound...].range(of: "}}") else { return false }
            let inner = rest[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespaces)
            guard !inner.isEmpty else { return false }
            sawTemplate = true
            rest = rest[close.upperBound...]
        }
        return sawTemplate && rest.allSatisfy { $0 == " " }
    }

    private static func buildRedactedCurl(method: String, url: String, headers: [HTTPHeader], body: String?) -> String {
        var args: [String] = ["curl " + shellQuote(url)]
        let implied = (body == nil) ? "GET" : "POST"
        if method == "HEAD", body == nil {
            args.append("--head")
        } else if method != implied {
            args.append("-X " + shellQuote(method))
        }
        for header in headers {
            let line = header.value.isEmpty ? "\(header.name);" : "\(header.name): \(header.value)"
            args.append("-H " + shellQuote(line))
        }
        if let body, !body.isEmpty {
            args.append("--data-raw " + shellQuote(body))
        }
        return args.joined(separator: " \\\n  ")
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func truncate(_ text: String, maxBytes: Int, totalBytes: Int?) -> (text: String, wasTruncated: Bool, shownBytes: Int) {
        let utf8 = text.utf8
        let actualTotal = max(totalBytes ?? utf8.count, utf8.count)
        guard utf8.count > maxBytes else {
            return (text, false, utf8.count)
        }
        var end = utf8.index(utf8.startIndex, offsetBy: maxBytes)
        // Walk back to a valid Unicode scalar boundary so multi-byte characters are never split.
        while end > utf8.startIndex, end.samePosition(in: text) == nil {
            end = utf8.index(before: end)
        }
        let prefix = String(text[..<end])
        let shownBytes = prefix.utf8.count
        let note = "\n... (truncated, showing \(formatBytes(shownBytes)) of \(formatBytes(actualTotal)) total)"
        return (prefix + note, true, shownBytes)
    }

    private static func fencedBlock(_ content: String, language: String) -> String {
        var fence = "```"
        while content.contains(fence) { fence += "`" }
        return "\(fence)\(language)\n\(content)\n\(fence)"
    }

    private static func languageHint(for body: String, headers: [HTTPHeader]) -> String {
        if let contentType = headers.first(named: "content-type")?.lowercased() {
            if contentType.contains("json") { return "json" }
            if contentType.contains("xml") { return "xml" }
            if contentType.contains("html") { return "html" }
        }
        let first = body.trimmingCharacters(in: .whitespacesAndNewlines).first
        if first == "{" || first == "[" { return "json" }
        return "text"
    }

    private static func statusDisplay(code: Int, text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "\(code)" : "\(code) \(trimmed)"
    }

    private static func formatDuration(_ ms: Int) -> String {
        if ms >= 1000 {
            let tenths = Int((Double(ms) / 10.0).rounded())
            return "\(tenths / 100).\(String(format: "%02d", tenths % 100)) s"
        }
        return "\(max(0, ms)) ms"
    }

    private static func formatBytes(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024.0 {
            return String(format: "%.1f KB", kb)
        }
        return String(format: "%.2f MB", kb / 1024.0)
    }
}
