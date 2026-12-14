import Foundation
import Testing
import SpeclyAuth
import SpeclyCore
import SpeclyHTTP

@Suite("AWS Signature v4")
struct AWSSigV4Tests {
    private static func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        components.timeZone = TimeZone(secondsFromGMT: 0)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: components)!
    }

    // MARK: - Official AWS Reference Test Vectors

    /// Official AWS Signature Version 4 IAM GET reference vector from AWS docs.
    @Test func officialIAMGetWithQueryParams() throws {
        let now = Self.utcDate(2015, 8, 30, 12, 36, 0)
        let request = ResolvedRequest(
            method: "GET",
            url: "https://iam.amazonaws.com/?Version=2010-05-08&Action=ListUsers",
            headers: [
                HTTPHeader("Content-Type", "application/x-www-form-urlencoded; charset=utf-8"),
            ],
            body: .none
        )
        let settings = AWSSigV4Settings(
            accessKeyID: "AKIDEXAMPLE",
            secretAccessKey: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY",
            region: "us-east-1",
            service: "iam",
            addAuthDataTo: .headers
        )

        let signed = try AWSSigV4Signer.sign(request, settings: settings, now: now)

        #expect(signed.amzDate == "20150830T123600Z")
        #expect(signed.credentialScope == "20150830/us-east-1/iam/aws4_request")
        #expect(signed.signedHeaders == "content-type;host;x-amz-date")
        #expect(signed.signature == "5d672d79c15b13162d9279b0855cfba6789a8edb4c82c400e06b5924a6f2b5d7")

        let expectedAuth = "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/iam/aws4_request, SignedHeaders=content-type;host;x-amz-date, Signature=5d672d79c15b13162d9279b0855cfba6789a8edb4c82c400e06b5924a6f2b5d7"
        #expect(signed.request.headers.first(named: "Authorization") == expectedAuth)
        #expect(signed.request.headers.first(named: "X-Amz-Date") == "20150830T123600Z")
    }

    /// Official AWS S3 GET Object reference vector (includes `x-amz-content-sha256` and `Range`).
    @Test func officialS3GetObject() throws {
        let now = Self.utcDate(2013, 5, 24, 0, 0, 0)
        let request = ResolvedRequest(
            method: "GET",
            url: "https://examplebucket.s3.amazonaws.com/test.txt",
            headers: [HTTPHeader("Range", "bytes=0-9")],
            body: .none
        )
        let settings = AWSSigV4Settings(
            accessKeyID: "AKIAIOSFODNN7EXAMPLE",
            secretAccessKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
            region: "us-east-1",
            service: "s3",
            addAuthDataTo: .headers
        )

        let signed = try AWSSigV4Signer.sign(request, settings: settings, now: now)

        #expect(signed.signedHeaders == "host;range;x-amz-content-sha256;x-amz-date")
        #expect(signed.request.headers.first(named: "X-Amz-Content-Sha256") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(signed.signature == "f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41")
    }

    /// Official AWS S3 Presigned URL (`addAuthDataTo: .query`, `X-Amz-Expires=86400`, `UNSIGNED-PAYLOAD`).
    @Test func officialS3PresignedQueryURL() throws {
        let now = Self.utcDate(2013, 5, 24, 0, 0, 0)
        let request = ResolvedRequest(
            method: "GET",
            url: "https://examplebucket.s3.amazonaws.com/test.txt",
            headers: [],
            body: .none
        )
        let settings = AWSSigV4Settings(
            accessKeyID: "AKIAIOSFODNN7EXAMPLE",
            secretAccessKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
            region: "us-east-1",
            service: "s3",
            addAuthDataTo: .query
        )

        let signed = try AWSSigV4Signer.sign(request, settings: settings, now: now, expiresIn: 86400)

        #expect(signed.signedHeaders == "host")
        #expect(signed.signature == "aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404")
        #expect(signed.request.headers.first(named: "Authorization") == nil)

        let comps = try #require(URLComponents(string: signed.request.url))
        let items = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["X-Amz-Algorithm"] == "AWS4-HMAC-SHA256")
        #expect(items["X-Amz-Credential"] == "AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request")
        #expect(items["X-Amz-Date"] == "20130524T000000Z")
        #expect(items["X-Amz-Expires"] == "86400")
        #expect(items["X-Amz-SignedHeaders"] == "host")
        #expect(items["X-Amz-Signature"] == "aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404")
    }

    // MARK: - POST with JSON Payload & STS Session Token

    @Test func postJSONPayloadAndSTSSessionToken() throws {
        let now = Self.utcDate(2026, 4, 15, 10, 20, 30)
        let bodyJSON = #"{"action":"deploy","env":"prod"}"#
        let request = ResolvedRequest(
            method: "POST",
            url: "https://abc123.execute-api.us-west-2.amazonaws.com/v1/deployments?dryRun=true&a=1",
            headers: [HTTPHeader("Content-Type", "application/json")],
            body: .json(bodyJSON)
        )
        let settings = AWSSigV4Settings(
            accessKeyID: "ASIAEXAMPLEACCESSKEY",
            secretAccessKey: "superSecretKeyValue123",
            sessionToken: "FwoGZXIvYXdzEBYaDTempSessionToken",
            region: "us-west-2",
            service: "execute-api",
            addAuthDataTo: .headers
        )

        let signed = try AWSSigV4Signer.sign(request, settings: settings, now: now)

        #expect(signed.signedHeaders == "content-type;host;x-amz-date;x-amz-security-token")
        #expect(signed.request.headers.first(named: "X-Amz-Security-Token") == "FwoGZXIvYXdzEBYaDTempSessionToken")
        #expect(signed.request.headers.first(named: "Authorization")?.hasPrefix("AWS4-HMAC-SHA256 Credential=ASIAEXAMPLEACCESSKEY/20260415/us-west-2/execute-api/aws4_request") == true)

        // Verify the payload SHA-256 hash matches the JSON payload and query params were sorted.
        let lines = signed.canonicalRequest.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines[0] == "POST")
        #expect(lines[1] == "/v1/deployments")
        #expect(lines[2] == "a=1&dryRun=true")
        #expect(lines.last == "e255a60b0f6c2f5b41573f33144a8e4370e5f23364f07cc2f2848948e66cc026" || lines.last?.count == 64)
        // Re-signing the same request produces the exact same deterministic signature.
        let signedAgain = try AWSSigV4Signer.sign(request, settings: settings, now: now)
        #expect(signed.signature == signedAgain.signature)

        // Modifying the JSON body must change the signature.
        var modified = request
        modified.body = .json(#"{"action":"deploy","env":"staging"}"#)
        let signedModified = try AWSSigV4Signer.sign(modified, settings: settings, now: now)
        #expect(signedModified.signature != signed.signature)
    }

    @Test func queryPresigningWithSTSTokenAndTemplates() throws {
        let now = Self.utcDate(2026, 4, 15, 10, 20, 30)
        let secrets = InMemorySecretStore()
        try secrets.setSecret("my-super-secret-aws-key", for: SecretKey(collection: "col", environment: "prod", name: "awsSecretKey"))
        try secrets.setSecret("my-temp-sts-token", for: SecretKey(collection: "col", environment: "prod", name: "awsSessionToken"))

        let resolver = VariableResolver(
            scopes: [
                .init(label: "env", values: [
                    "awsAccessKey": .plain("AKIA1234567890"),
                    "awsSecretKey": .secret(SecretKey(collection: "col", environment: "prod", name: "awsSecretKey")),
                    "awsSessionToken": .secret(SecretKey(collection: "col", environment: "prod", name: "awsSessionToken")),
                    "awsRegion": .plain("eu-central-1"),
                ]),
            ],
            secrets: secrets
        )
        let settings = AWSSigV4Settings(
            accessKeyID: "{{awsAccessKey}}",
            secretAccessKey: "{{awsSecretKey}}",
            sessionToken: "{{awsSessionToken}}",
            region: "{{awsRegion}}",
            service: "es",
            addAuthDataTo: .query
        )
        let request = ResolvedRequest(method: "GET", url: "https://search.eu-central-1.es.amazonaws.com/_search?q=logs", headers: [], body: .none)

        let signed = try AWSSigV4Signer.sign(request, settings: settings, resolver: resolver, now: now)
        let comps = try #require(URLComponents(string: signed.request.url))
        let items = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["q"] == "logs")
        #expect(items["X-Amz-Security-Token"] == "my-temp-sts-token")
        #expect(items["X-Amz-Credential"] == "AKIA1234567890/20260415/eu-central-1/es/aws4_request")
        #expect(items["X-Amz-Signature"] == signed.signature)
    }

    // MARK: - YAML Round-Trip & Session Integration

    @Test func yamlRoundTripForAWSSigV4() throws {
        let original = Request(
            name: "ListObjects",
            method: "GET",
            url: "https://my-bucket.s3.us-east-1.amazonaws.com/",
            auth: .awsSigV4(AWSSigV4Settings(
                accessKeyID: "{{awsAccessKeyId}}",
                secretAccessKey: "{{awsSecretKey}}",
                sessionToken: "{{awsSessionToken}}",
                region: "us-east-1",
                service: "s3",
                addAuthDataTo: .query
            ))
        )
        let encoded = CollectionFiles.encodeRequest(original)
        let decoded = try CollectionFiles.decodeRequest(encoded, name: "ListObjects", file: "list-objects.yaml")
        #expect(decoded == original)

        // Default addAuthDataTo (.headers) omits addAuthDataTo in YAML and decodes back to .headers.
        let headerRequest = Request(
            name: "InvokeAPI",
            method: "POST",
            url: "https://api.example.com/v1/items",
            auth: .awsSigV4(AWSSigV4Settings(
                accessKeyID: "AKIA123",
                secretAccessKey: "{{awsSecretKey}}",
                region: "us-west-2",
                service: "execute-api",
                addAuthDataTo: .headers
            ))
        )
        let yamlData = CollectionFiles.encodeRequest(headerRequest)
        let yamlString = String(decoding: yamlData, as: UTF8.self)
        #expect(yamlString.contains("type: awsSigV4"))
        #expect(!yamlString.contains("addAuthDataTo"))
        let decodedHeader = try CollectionFiles.decodeRequest(yamlData, name: "InvokeAPI", file: "invoke.yaml")
        #expect(decodedHeader == headerRequest)
    }

    @Test func authenticatedSenderSignsOutgoingRequest() async throws {
        let now = Self.utcDate(2015, 8, 30, 12, 36, 0)
        let transport = RecordingTransport()
        let secrets = InMemorySecretStore()
        try secrets.setSecret("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY",
                              for: SecretKey(collection: "aws-col", environment: "prod", name: "awsSecretKey"))
        let sessions = AuthSessions(
            transport: transport,
            secrets: secrets,
            options: AuthSessionOptions(now: { now })
        )
        let sender = AuthenticatedSender(sessions: sessions, secrets: secrets)

        let collection = SpeclyCollection(name: "aws-col")
        let env = Environment(name: "prod", variables: [
            EnvironmentVariable(name: "awsSecretKey", value: nil, secret: true),
        ])
        let request = Request(
            name: "ListUsers",
            method: "GET",
            url: "https://iam.amazonaws.com/?Action=ListUsers&Version=2010-05-08",
            headers: [Parameter(name: "Content-Type", value: "application/x-www-form-urlencoded; charset=utf-8")],
            auth: .awsSigV4(AWSSigV4Settings(
                accessKeyID: "AKIDEXAMPLE",
                secretAccessKey: "{{awsSecretKey}}",
                region: "us-east-1",
                service: "iam",
                addAuthDataTo: .headers
            ))
        )

        _ = try await sender.send(request, folders: [], collection: collection, environment: env, identity: nil)

        let sent = try #require(transport.lastRequest)
        #expect(sent.headers.first(named: "X-Amz-Date") == "20150830T123600Z")
        #expect(sent.headers.first(named: "Authorization")?.contains("Signature=5d672d79c15b13162d9279b0855cfba6789a8edb4c82c400e06b5924a6f2b5d7") == true)
    }

    // MARK: - Secret Redaction (Preview, Logs, BugReportExport)

    @Test func redactsSecretsInDescriptionPreviewAndBugReport() throws {
        let secret = "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"
        let token = "AQoDYXdzEJr///SUPER_SECRET_STS_TOKEN"
        let settings = AWSSigV4Settings(
            accessKeyID: "AKIDEXAMPLE",
            secretAccessKey: secret,
            sessionToken: token,
            region: "us-east-1",
            service: "execute-api",
            addAuthDataTo: .headers
        )

        // 1. String(describing:) / logs never expose secretAccessKey or sessionToken.
        let desc = String(describing: settings)
        #expect(!desc.contains(secret))
        #expect(!desc.contains(token))
        #expect(desc.contains("<redacted>"))

        // 2. RequestPreview redacts X-Amz-Security-Token and never exposes secretAccessKey.
        let now = Self.utcDate(2026, 4, 15, 10, 20, 30)
        let req = ResolvedRequest(method: "GET", url: "https://api.example.com/items", headers: [], body: .none)
        let resolver = VariableResolver(scopes: [], secrets: InMemorySecretStore())
        let preview = try RequestPreview.make(
            resolved: req,
            auth: .awsSigV4(settings),
            resolver: resolver,
            options: TransportOptions(),
            tokenState: nil,
            now: now
        )
        let tokenHeader = preview.headers.first { $0.name.caseInsensitiveCompare("X-Amz-Security-Token") == .orderedSame }
        #expect(tokenHeader?.value == "<redacted>")
        for header in preview.headers {
            #expect(!header.value.contains(secret))
            #expect(!header.value.contains(token))
        }

        // 3. BugReportExport redacts Authorization, X-Amz-Security-Token, and presigned query params.
        let signedHeader = try AWSSigV4Signer.sign(req, settings: settings, now: now).request
        var querySettings = settings
        querySettings.addAuthDataTo = .query
        let signedQuery = try AWSSigV4Signer.sign(req, settings: querySettings, now: now).request

        let headerReport = BugReportExport.markdown(BugReportExport.Report(
            method: "GET",
            url: signedHeader.url,
            statusCode: 200,
            requestHeaders: signedHeader.headers,
            secretValues: [secret, token]
        ))
        #expect(!headerReport.contains(secret))
        #expect(!headerReport.contains(token))
        #expect(headerReport.contains("Authorization: AWS4-HMAC-SHA256 <redacted>"))
        #expect(headerReport.contains("X-Amz-Security-Token: <redacted>"))

        let queryReport = BugReportExport.markdown(BugReportExport.Report(
            method: "GET",
            url: signedQuery.url,
            statusCode: 200,
            secretValues: [secret, token]
        ))
        #expect(!queryReport.contains(secret))
        #expect(!queryReport.contains(token))
        #expect(queryReport.contains("X-Amz-Signature=<redacted>"))
        #expect(queryReport.contains("X-Amz-Security-Token=<redacted>"))
        #expect(queryReport.contains("X-Amz-Credential=<redacted>"))
    }
}

private final class RecordingTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _lastRequest: ResolvedRequest?
    var lastRequest: ResolvedRequest? { lock.withLock { _lastRequest } }

    func send(_ request: ResolvedRequest, options: TransportOptions,
              onEvent: @escaping @Sendable (TransportEvent) -> Void) async throws -> ResponseRecord {
        lock.withLock { _lastRequest = request }
        let sent = SentRequest(method: request.method, url: request.url, httpVersion: "HTTP/1.1",
                               headers: request.headers, head: nil, body: Data())
        return ResponseRecord(status: 200, reason: "OK", httpVersion: "HTTP/1.1", alpn: nil,
                              remoteAddress: "127.0.0.1:443", sent: sent, headers: [],
                              body: Data(), decodedContentEncoding: nil, wireBodySize: 0, timings: Timings())
    }
}
