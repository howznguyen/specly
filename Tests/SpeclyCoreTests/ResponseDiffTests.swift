import Foundation
import Testing
@testable import SpeclyCore

@Test func jsonNestedObjectAndArraySemanticDiff() {
    let leftBody = """
    {
      "user": {
        "id": 42,
        "role": "viewer",
        "legacyFlag": true,
        "meta-tag": "v1"
      },
      "items": [
        { "sku": "A1", "price": 10 },
        { "sku": "B2", "price": 25.5 },
        { "sku": "C3", "price": 99 }
      ]
    }
    """
    let rightBody = """
    {
      "user": {
        "id": 42,
        "role": "admin",
        "meta-tag": "v2",
        "mfaEnabled": true
      },
      "items": [
        { "sku": "A1", "price": 10.0 },
        { "sku": "B2", "price": 29.0 },
        { "sku": "C3", "price": 99 },
        { "sku": "D4", "price": 5 }
      ]
    }
    """

    let left = ResponseSnapshot(
        endpointKey: "GET /v1/account",
        label: "staging · 10:00:00",
        environment: "staging",
        statusCode: 200,
        durationMs: 41,
        byteCount: leftBody.utf8.count,
        headers: [HTTPHeader("Content-Type", "application/json")],
        bodyText: leftBody
    )
    let right = ResponseSnapshot(
        endpointKey: "GET /v1/account",
        label: "local · 10:01:00",
        environment: "local",
        statusCode: 200,
        durationMs: 118,
        byteCount: rightBody.utf8.count,
        headers: [HTTPHeader("Content-Type", "application/json")],
        bodyText: rightBody
    )

    let report = ResponseDiffEngine.diff(left, right)
    let changes = report.jsonChanges ?? []

    #expect(changes.contains(.changed(path: "$.user.role", oldValue: "\"viewer\"", newValue: "\"admin\"")))
    #expect(changes.contains(.removed(path: "$.user.legacyFlag", oldValue: "true")))
    #expect(changes.contains(.changed(path: "$.user['meta-tag']", oldValue: "\"v1\"", newValue: "\"v2\"")))
    #expect(changes.contains(.added(path: "$.user.mfaEnabled", newValue: "true")))
    #expect(changes.contains(.changed(path: "$.items[1].price", oldValue: "25.5", newValue: "29")))
    #expect(changes.contains(.added(path: "$.items[3]", newValue: "{\"sku\":\"D4\",\"price\":5}")))

    // 10 vs 10.0 are numerically equal in JSON and must not be reported as changed.
    #expect(!changes.contains { $0.path == "$.items[0].price" })
    #expect(changes.count == 6)
    #expect(report.bodyChangeCount == 6)
    #expect(!report.isIdentical)
}

@Test func jsonTypeChangesAndNumericValueChanges() {
    let leftBody = #"{"id":101,"active":true,"tags":["a"],"count":1,"profile":null}"#
    let rightBody = #"{"id":"101","active":"yes","tags":{"a":1},"count":1.5,"profile":{"name":"Ada"}}"#

    let left = ResponseSnapshot(
        endpointKey: "GET /users/101",
        label: "baseline",
        statusCode: 200,
        durationMs: 50,
        byteCount: leftBody.utf8.count,
        bodyText: leftBody
    )
    let right = ResponseSnapshot(
        endpointKey: "GET /users/101",
        label: "current",
        statusCode: 200,
        durationMs: 50,
        byteCount: rightBody.utf8.count,
        bodyText: rightBody
    )

    let report = ResponseDiffEngine.diff(left, right)
    let changes = report.jsonChanges ?? []

    #expect(changes.contains(.typeChanged(path: "$.id", oldType: "number", newType: "string", oldValue: "101", newValue: "\"101\"")))
    #expect(changes.contains(.typeChanged(path: "$.active", oldType: "boolean", newType: "string", oldValue: "true", newValue: "\"yes\"")))
    #expect(changes.contains(.typeChanged(path: "$.tags", oldType: "array", newType: "object", oldValue: "[\"a\"]", newValue: "{\"a\":1}")))
    #expect(changes.contains(.changed(path: "$.count", oldValue: "1", newValue: "1.5")))
    #expect(changes.contains(.typeChanged(path: "$.profile", oldType: "null", newType: "object", oldValue: "null", newValue: "{\"name\":\"Ada\"}")))
    #expect(changes.count == 5)
}

@Test func textLineDiffProducesAccurateLineNumbers() {
    let leftText = """
    <html>
      <head><title>Service Error</title></head>
      <body>
        <h1>502 Bad Gateway</h1>
        <p>upstream timeout</p>
      </body>
    </html>
    """
    let rightText = """
    <html>
      <head><title>Service Error</title></head>
      <body>
        <h1>503 Service Unavailable</h1>
        <p>upstream timeout</p>
        <p>retry-after: 30s</p>
      </body>
    </html>
    """

    let left = ResponseSnapshot(
        endpointKey: "GET /health",
        label: "run 1",
        statusCode: 502,
        durationMs: 210,
        byteCount: leftText.utf8.count,
        headers: [HTTPHeader("Content-Type", "text/html")],
        bodyText: leftText
    )
    let right = ResponseSnapshot(
        endpointKey: "GET /health",
        label: "run 2",
        statusCode: 503,
        durationMs: 120,
        byteCount: rightText.utf8.count,
        headers: [HTTPHeader("Content-Type", "text/html")],
        bodyText: rightText
    )

    let report = ResponseDiffEngine.diff(left, right)
    #expect(report.jsonChanges == nil)
    #expect(report.removedLineCount == 1)
    #expect(report.addedLineCount == 2)

    let removed = report.lines.first { $0.kind == .removed }
    #expect(removed?.leftLineNumber == 4)
    #expect(removed?.rightLineNumber == nil)
    #expect(removed?.text.contains("502 Bad Gateway") == true)

    let added = report.lines.filter { $0.kind == .added }
    #expect(added.count == 2)
    #expect(added[0].leftLineNumber == nil)
    #expect(added[0].rightLineNumber == 4)
    #expect(added[0].text.contains("503 Service Unavailable"))
    #expect(added[1].rightLineNumber == 6)
    #expect(added[1].text.contains("retry-after: 30s"))

    // Verify all context lines carry both 1-based line numbers.
    for line in report.lines where line.kind == .context {
        #expect(line.leftLineNumber != nil)
        #expect(line.rightLineNumber != nil)
    }
}

@Test func headerDiffIsCaseInsensitiveAndSorted() {
    let leftHeaders = [
        HTTPHeader("X-Request-Id", "req-001"),
        HTTPHeader("Content-Type", "application/json; charset=utf-8"),
        HTTPHeader("Cache-Control", "no-store"),
        HTTPHeader("X-Legacy", "1"),
    ]
    let rightHeaders = [
        HTTPHeader("content-type", "application/json; charset=utf-8"),
        HTTPHeader("x-request-id", "req-002"),
        HTTPHeader("X-RateLimit-Remaining", "99"),
        HTTPHeader("Cache-Control", "no-store"),
    ]

    let diffs = ResponseDiffEngine.diffHeaders(leftHeaders, rightHeaders)

    // Sorted alphabetically by lowercased header name.
    #expect(diffs.map { $0.name.lowercased() } == [
        "cache-control",
        "content-type",
        "x-legacy",
        "x-ratelimit-remaining",
        "x-request-id",
    ])

    let byKey = Dictionary(uniqueKeysWithValues: diffs.map { ($0.name.lowercased(), $0) })
    #expect(byKey["cache-control"]?.kind == .unchanged)
    #expect(byKey["content-type"]?.kind == .unchanged)
    #expect(byKey["x-legacy"]?.kind == .removed)
    #expect(byKey["x-legacy"]?.leftValue == "1")
    #expect(byKey["x-ratelimit-remaining"]?.kind == .added)
    #expect(byKey["x-ratelimit-remaining"]?.rightValue == "99")
    #expect(byKey["x-request-id"]?.kind == .changed)
    #expect(byKey["x-request-id"]?.leftValue == "req-001")
    #expect(byKey["x-request-id"]?.rightValue == "req-002")
}

@Test func statusTimingAndSizeDeltas() {
    let left = ResponseSnapshot(
        endpointKey: "POST /orders",
        label: "staging · 14:00:00",
        statusCode: 200,
        durationMs: 100,
        byteCount: 512,
        bodyText: #"{"ok":true}"#
    )
    let right = ResponseSnapshot(
        endpointKey: "POST /orders",
        label: "local · 14:00:12",
        statusCode: 500,
        durationMs: 58,
        byteCount: 256,
        bodyText: #"{"ok":false,"error":"db_down"}"#
    )

    let report = ResponseDiffEngine.diff(left, right)

    #expect(report.status.changed == true)
    #expect(report.status.leftStatus == 200)
    #expect(report.status.rightStatus == 500)

    #expect(report.timing.deltaMs == -42)
    #expect(report.timing.percentChange == -42)
    #expect(ResponseDiffReport.formatSignedDuration(report.timing.deltaMs) == "-42 ms")

    #expect(report.size.deltaBytes == -256)
    #expect(ResponseDiffReport.formatSignedBytes(report.size.deltaBytes) == "-256 B")
}

@Test func identicalResponsesReportZeroChangesAndCleanMarkdown() {
    let body = #"{"id":1,"name":"Specly"}"#
    let headers = [HTTPHeader("Content-Type", "application/json")]
    let left = ResponseSnapshot(
        endpointKey: "GET /me",
        label: "local · 09:00:00",
        statusCode: 200,
        durationMs: 24,
        byteCount: body.utf8.count,
        headers: headers,
        bodyText: body
    )
    let right = ResponseSnapshot(
        endpointKey: "GET /me",
        label: "local · 09:00:05",
        statusCode: 200,
        durationMs: 24,
        byteCount: body.utf8.count,
        headers: headers,
        bodyText: body
    )

    let report = ResponseDiffEngine.diff(left, right)
    #expect(report.isIdentical)
    #expect(report.jsonChanges == [])
    #expect(report.changedHeaders.isEmpty)
    #expect(report.addedLineCount == 0)
    #expect(report.removedLineCount == 0)

    let md = report.markdown()
    #expect(md.contains("### Response Diff: GET /me"))
    #expect(md.contains("_No differences in status, headers, or body._"))
    #expect(!md.contains("\u{2014}"), "Markdown output must never contain em-dashes")
}

@Test func markdownExportContainsStatusHeadersSemanticJSONAndUnifiedDiff() {
    let left = ResponseSnapshot(
        endpointKey: "GET /v1/users/42",
        label: "staging · 20:40:00",
        environment: "staging",
        statusCode: 200,
        durationMs: 41,
        byteCount: 48,
        headers: [
            HTTPHeader("Content-Type", "application/json"),
            HTTPHeader("X-Cache", "HIT"),
        ],
        bodyText: #"{"id":42,"role":"member","tier":"free"}"#
    )
    let right = ResponseSnapshot(
        endpointKey: "GET /v1/users/42",
        label: "local · 20:41:12",
        environment: "local",
        statusCode: 500,
        durationMs: 118,
        byteCount: 64,
        headers: [
            HTTPHeader("Content-Type", "application/json"),
            HTTPHeader("X-Cache", "MISS"),
            HTTPHeader("X-Error-Code", "E_UPSTREAM"),
        ],
        bodyText: #"{"id":"42","role":"admin","active":true}"#
    )

    let report = ResponseDiffEngine.diff(left, right)
    let md = report.markdown()

    #expect(md.contains("### Response Diff: GET /v1/users/42"))
    #expect(md.contains("- **Baseline:** `staging · 20:40:00`"))
    #expect(md.contains("- **Current:** `local · 20:41:12`"))
    #expect(md.contains("- **Status:** `200 -> 500`"))
    #expect(md.contains("- **Latency:** `41 ms -> 118 ms (+77 ms)`"))
    #expect(md.contains("#### Header Changes (2)"))
    #expect(md.contains("`X-Cache`: `HIT` -> `MISS`"))
    #expect(md.contains("`X-Error-Code`: `E_UPSTREAM`"))
    #expect(md.contains("#### Semantic JSON Changes (4)"))
    #expect(md.contains("`$.id` (`number` -> `string`)"))
    #expect(md.contains("`$.role`: `\"member\"` -> `\"admin\"`"))
    #expect(md.contains("`$.tier`: `\"free\"`"))
    #expect(md.contains("`$.active`: `true`"))
    #expect(md.contains("```diff"))
    #expect(!md.contains("\u{2014}"), "Markdown output must never contain em-dashes")
}

@Test func redactedSnapshotScrubsSensitiveHeadersAndSecrets() {
    let secretToken = "tok_live_super_secret_987654"
    let snapshot = ResponseSnapshot.redacted(
        endpointKey: "POST /auth/login",
        label: "local · 20:41:12",
        statusCode: 200,
        durationMs: 32,
        byteCount: 120,
        headers: [
            HTTPHeader("Set-Cookie", "sid=cookie_secret_abc; Path=/; HttpOnly; Secure"),
            HTTPHeader("X-Auth-Token", secretToken),
            HTTPHeader("Content-Type", "application/json"),
        ],
        bodyText: #"{"token_type":"Bearer","access_token":"jwt_raw_value_123","echo":"\#(secretToken)"}"#,
        secrets: [.init(value: secretToken, placeholderName: "apiToken")]
    )

    let setCookie = snapshot.headers.first(named: "Set-Cookie") ?? ""
    #expect(!setCookie.contains("cookie_secret_abc"))
    #expect(setCookie.contains("sid=<redacted>"))
    #expect(setCookie.contains("HttpOnly"))

    #expect(snapshot.headers.first(named: "X-Auth-Token") == "{{apiToken}}")
    #expect(snapshot.headers.first(named: "Content-Type") == "application/json")

    let body = snapshot.bodyText ?? ""
    #expect(!body.contains("jwt_raw_value_123"))
    #expect(!body.contains(secretToken))
    #expect(body.contains("\"access_token\":\"<redacted>\""))
    #expect(body.contains("\"echo\":\"{{apiToken}}\""))
    // Non-secret descriptive field stays intact.
    #expect(body.contains("\"token_type\":\"Bearer\""))
}

@Test func responseDiffReportCodableRoundTrip() throws {
    let left = ResponseSnapshot(
        endpointKey: "GET /ping",
        label: "local · 12:00:00",
        statusCode: 200,
        durationMs: 12.5,
        byteCount: 15,
        headers: [HTTPHeader("X-Env", "local")],
        bodyText: #"{"pong":true}"#
    )
    let right = ResponseSnapshot(
        endpointKey: "GET /ping",
        label: "prod · 12:00:10",
        statusCode: 200,
        durationMs: 85.0,
        byteCount: 16,
        headers: [HTTPHeader("X-Env", "prod")],
        bodyText: #"{"pong":false}"#
    )

    let report = ResponseDiffEngine.diff(left, right)
    let data = try JSONEncoder().encode(report)
    let decoded = try JSONDecoder().decode(ResponseDiffReport.self, from: data)
    #expect(decoded == report)
}
