import Foundation
import Testing
@testable import SpeclyCore

@Test func bugReportMarkdownIncludesCoreSectionsAndFindings() {
    let report = BugReportExport.Report(
        method: "post",
        url: "https://api.example.com/v1/orders",
        statusCode: 500,
        statusText: "Internal Server Error",
        durationMs: 184,
        httpVersion: "HTTP/2",
        checkedAgainst: "POST /v1/orders -> 201 -> Order",
        findings: [
            .init(field: "id", message: "spec says integer, got string", severity: .mismatch),
            .init(field: "status", message: "status 500 is not declared in the spec", severity: .warning),
        ],
        requestHeaders: [
            HTTPHeader("Content-Type", "application/json"),
            HTTPHeader("Accept", "application/json"),
        ],
        requestBody: #"{"sku":"widget-42","qty":2}"#,
        responseHeaders: [
            HTTPHeader("Content-Type", "application/json"),
        ],
        responseBody: #"{"error":"internal_error","id":"ord_123"}"#
    )

    let md = BugReportExport.markdown(report)

    #expect(md.contains("### POST https://api.example.com/v1/orders"))
    #expect(md.contains("- **Status:** `500 Internal Server Error · 184 ms · HTTP/2`"))
    #expect(md.contains("- **Spec check:** `POST /v1/orders -> 201 -> Order`"))
    #expect(md.contains("#### Spec Drift / Findings (2)"))
    #expect(md.contains("- [mismatch] `id`: spec says integer, got string"))
    #expect(md.contains("- [warning] `status`: status 500 is not declared in the spec"))
    #expect(md.contains("Content-Type: application/json"))
    #expect(md.contains("curl 'https://api.example.com/v1/orders'"))
    #expect(md.contains(#"{"error":"internal_error","id":"ord_123"}"#))
    #expect(!md.contains("\u{2014}"), "Never emit em-dash characters")
}

@Test func bugReportRedactsAllSensitiveHeadersAndPreservesPlaceholders() {
    let bearerToken = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.super_secret_payload.sig"
    let apiKey = "sk_live_9876543210abcdef"
    let sessionCookie = "sess_ultra_secret_999"
    let csrfCookie = "csrf_secret_444"
    let customToken = "tok_internal_xyz_777"

    let report = BugReportExport.Report(
        method: "GET",
        url: "https://api.example.com/v1/profile",
        statusCode: 401,
        statusText: "Unauthorized",
        durationMs: 42,
        requestHeaders: [
            HTTPHeader("Authorization", "Bearer \(bearerToken)"),
            HTTPHeader("X-API-Key", apiKey),
            HTTPHeader("Cookie", "session=\(sessionCookie); csrf=\(csrfCookie)"),
            HTTPHeader("X-Auth-Token", customToken),
            HTTPHeader("X-Request-Id", "req-001"),
            HTTPHeader("Proxy-Authorization", "Basic dXNlcjpzZWNyZXRwYXNz"),
        ],
        responseHeaders: [
            HTTPHeader("Set-Cookie", "session=resp_secret_cookie_888; Path=/; HttpOnly; Secure"),
        ],
        responseBody: #"{"message":"invalid token"}"#
    )

    let md = BugReportExport.markdown(report)

    // None of the secret values may appear anywhere in the Markdown or cURL block.
    #expect(!md.contains(bearerToken))
    #expect(!md.contains(apiKey))
    #expect(!md.contains(sessionCookie))
    #expect(!md.contains(csrfCookie))
    #expect(!md.contains(customToken))
    #expect(!md.contains("dXNlcjpzZWNyZXRwYXNz"))
    #expect(!md.contains("resp_secret_cookie_888"))

    // Redacted forms and non-sensitive headers stay clear and debuggable.
    #expect(md.contains("Authorization: Bearer <redacted>"))
    #expect(md.contains("X-API-Key: <redacted>"))
    #expect(md.contains("Cookie: session=<redacted>; csrf=<redacted>"))
    #expect(md.contains("X-Auth-Token: <redacted>"))
    #expect(md.contains("Proxy-Authorization: Basic <redacted>"))
    #expect(md.contains("X-Request-Id: req-001"))

    // Existing template placeholders remain untouched.
    let templateHeader = BugReportExport.redactHeader(HTTPHeader("Authorization", "Bearer {{accessToken}}"))
    #expect(templateHeader.value == "Bearer {{accessToken}}")
    let templateApiKey = BugReportExport.redactHeader(HTTPHeader("X-API-Key", "{{apiKey}}"))
    #expect(templateApiKey.value == "{{apiKey}}")

    // Set-Cookie preserves non-sensitive attributes while redacting the cookie value.
    let setCookie = BugReportExport.redactHeader(
        HTTPHeader("Set-Cookie", "sid=super_secret_sid_123; Path=/; HttpOnly; Secure; SameSite=Lax")
    )
    #expect(!setCookie.value.contains("super_secret_sid_123"))
    #expect(setCookie.value == "sid=<redacted>; Path=/; HttpOnly; Secure; SameSite=Lax")
}

@Test func bugReportRedactsExplicitSecretValuesAndPassedInCurl() {
    let secretLong = "sk_prod_1234567890_fulltoken"
    let secretShort = "sk_prod_123456"
    let basicPass = "hunter2_super_secret"
    let cookieVal = "raw_cookie_token_555"

    let providedCurl = """
    curl 'https://admin:\(basicPass)@api.example.com/v1/keys?api_key=\(secretLong)&page=2' \\
      -X POST \\
      -H 'Authorization: Bearer \(secretLong)' \\
      -H 'X-API-Key: \(secretShort)' \\
      -b 'sid=\(cookieVal)' \\
      -u 'ops:\(basicPass)' \\
      --data-raw '{"password":"\(basicPass)","note":"echo \(secretLong)"}'
    """

    let report = BugReportExport.Report(
        method: "POST",
        url: "https://admin:\(basicPass)@api.example.com/v1/keys?api_key=\(secretLong)&page=2",
        statusCode: 502,
        statusText: "Bad Gateway",
        durationMs: 310,
        requestHeaders: [
            HTTPHeader("Authorization", "Bearer \(secretLong)"),
            HTTPHeader("X-Custom-Header", "contains-\(secretLong)-inside"),
        ],
        requestBody: #"{"password":"\#(basicPass)","token":"\#(secretShort)","label":"ok"}"#,
        curlCommand: providedCurl,
        responseBody: #"{"echoed":"\#(secretLong)","fallback":"\#(secretShort)"}"#,
        secrets: [
            .init(value: secretLong, placeholderName: "prodApiKey"),
            .init(value: secretShort),
        ],
        secretValues: [basicPass, cookieVal]
    )

    let md = BugReportExport.markdown(report)

    #expect(!md.contains(secretLong))
    #expect(!md.contains(secretShort))
    #expect(!md.contains(basicPass))
    #expect(!md.contains(cookieVal))
    #expect(md.contains("{{prodApiKey}}"))
    #expect(md.contains("page=2"))
    #expect(md.contains("-H 'Authorization: Bearer {{prodApiKey}}'"))
    #expect(md.contains("-H 'X-API-Key: <redacted>'"))
    #expect(md.contains("-b 'sid=<redacted>'"))
    #expect(md.contains("-u 'ops:<redacted>'"))
}

@Test func bugReportTruncatesLargeResponseBodyAtUtf8BoundaryWithTotalSizeNote() {
    // Multi-byte UTF-8 characters (Vietnamese + emoji) exceeding 4 KB.
    let unit = #"{"name":"Nguyễn Văn An","status":"lỗi đồng bộ 🚀"},"#
    let repeated = "[" + String(repeating: unit, count: 160) + "]"
    let totalBytes = repeated.utf8.count
    #expect(totalBytes > BugReportExport.defaultMaxBodyBytes)

    let report = BugReportExport.Report(
        method: "GET",
        url: "https://api.example.com/v1/users",
        statusCode: 200,
        statusText: "OK",
        durationMs: 1250,
        responseBody: repeated,
        responseBodyByteCount: totalBytes
    )

    let md = BugReportExport.markdown(report)

    #expect(md.contains("1.25 s"))
    #expect(md.contains("truncated to"))
    #expect(md.contains("total)"))
    #expect(md.contains("... (truncated, showing"))
    // The response body portion must stay well under the original size.
    #expect(md.utf8.count < totalBytes)
}

@Test func bugReportEscapesNestedCodeFencesSafely() {
    let bodyWithFence = "error log:\n```json\n{\"ok\":false}\n```"
    let report = BugReportExport.Report(
        method: "GET",
        url: "https://api.example.com/v1/logs",
        statusCode: 500,
        responseBody: bodyWithFence
    )

    let md = BugReportExport.markdown(report)
    #expect(md.contains("````text"))
    #expect(md.contains(bodyWithFence))
}
