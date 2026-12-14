import Crypto
import Foundation
import SpeclyCore
import SpeclyHTTP

/// Pure Swift AWS Signature Version 4 request signer (RFC 3986 canonicalization + HMAC-SHA256).
///
/// Supports both header-based signing (`Authorization`, `X-Amz-Date`, optional `X-Amz-Security-Token`,
/// and `X-Amz-Content-Sha256` when required) and presigned URL query-parameter signing.
public enum AWSSigV4Signer {
    public static let algorithm = "AWS4-HMAC-SHA256"
    public static let unsignedPayload = "UNSIGNED-PAYLOAD"
    /// Services that always expect `X-Amz-Content-Sha256` on header-signed requests and `UNSIGNED-PAYLOAD`
    /// on presigned query URLs.
    private static let s3LikeServices: Set<String> = ["s3", "s3-object-lambda", "s3-outposts", "glacier"]

    public struct SignedOutput: Equatable, Sendable {
        public var request: ResolvedRequest
        public var canonicalRequest: String
        public var stringToSign: String
        public var signature: String
        public var credentialScope: String
        public var signedHeaders: String
        public var amzDate: String
    }

    /// Resolves `{{variable}}` templates in `settings` with `resolver` and signs `request`.
    public static func sign(
        _ request: ResolvedRequest,
        settings: AWSSigV4Settings,
        resolver: VariableResolver,
        fileRoot: URL? = nil,
        multipartBoundary: String? = nil,
        now: Date = Date(),
        expiresIn: Int? = nil,
        includePayloadHashHeader: Bool? = nil
    ) throws -> SignedOutput {
        let accessKey = try resolver.resolve(settings.accessKeyID, location: "auth accessKeyId")
        let secretKey = try resolver.resolve(settings.secretAccessKey, location: "auth secretAccessKey")
        let sessionToken: String?
        if let rawToken = settings.sessionToken, !rawToken.isEmpty {
            let resolved = try resolver.resolve(rawToken, location: "auth sessionToken")
            sessionToken = resolved.isEmpty ? nil : resolved
        } else {
            sessionToken = nil
        }
        let region = try resolver.resolve(settings.region, location: "auth region")
        let service = try resolver.resolve(settings.service, location: "auth service")

        let resolvedSettings = AWSSigV4Settings(
            accessKeyID: accessKey,
            secretAccessKey: secretKey,
            sessionToken: sessionToken,
            region: region,
            service: service,
            addAuthDataTo: settings.addAuthDataTo
        )
        return try sign(
            request,
            settings: resolvedSettings,
            fileRoot: fileRoot,
            multipartBoundary: multipartBoundary,
            now: now,
            expiresIn: expiresIn,
            includePayloadHashHeader: includePayloadHashHeader
        )
    }

    /// Signs `request` using already-resolved `settings`.
    public static func sign(
        _ request: ResolvedRequest,
        settings: AWSSigV4Settings,
        fileRoot: URL? = nil,
        multipartBoundary: String? = nil,
        now: Date = Date(),
        expiresIn: Int? = nil,
        includePayloadHashHeader: Bool? = nil
    ) throws -> SignedOutput {
        let accessKey = settings.accessKeyID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secretKey = settings.secretAccessKey
        let region = settings.region.trimmingCharacters(in: .whitespacesAndNewlines)
        let service = settings.service.trimmingCharacters(in: .whitespacesAndNewlines)
        let sessionToken = settings.sessionToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeSessionToken = (sessionToken?.isEmpty == false) ? sessionToken : nil

        guard !accessKey.isEmpty else {
            throw AuthError(.invalidFlow, "AWS SigV4 requires an Access Key ID")
        }
        guard !secretKey.isEmpty else {
            throw AuthError(.invalidFlow, "AWS SigV4 requires a Secret Access Key")
        }
        guard !region.isEmpty else {
            throw AuthError(.invalidFlow, "AWS SigV4 requires an AWS region (for example us-east-1)")
        }
        guard !service.isEmpty else {
            throw AuthError(.invalidFlow, "AWS SigV4 requires an AWS service name (for example execute-api or s3)")
        }

        guard let components = URLComponents(string: request.url),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              var host = components.host, !host.isEmpty else {
            throw AuthError(.invalidFlow, "AWS SigV4 requires a valid http or https URL")
        }
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        let hostForHeader = host.contains(":") ? "[\(host.lowercased())]" : host.lowercased()
        let defaultPort = scheme == "https" ? 443 : 80
        let defaultHostHeader: String
        if let port = components.port, port != defaultPort {
            defaultHostHeader = "\(hostForHeader):\(port)"
        } else {
            defaultHostHeader = hostForHeader
        }

        let (amzDate, dateStamp) = formatTimestamps(now)
        let credentialScope = "\(dateStamp)/\(region)/\(service)/aws4_request"
        let method = request.method.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let isS3 = s3LikeServices.contains(service.lowercased())
        let canonicalURI = buildCanonicalURI(percentEncodedPath: components.percentEncodedPath, isS3: isS3)

        var outRequest = request
        let existingPayloadHash = outRequest.headers.first(named: "x-amz-content-sha256")
        let computedPayloadHash: String
        if let existingPayloadHash, !existingPayloadHash.isEmpty {
            computedPayloadHash = existingPayloadHash
        } else if settings.addAuthDataTo == .query && isS3 {
            computedPayloadHash = Self.unsignedPayload
        } else {
            let encoded = try RequestBodyEncoder.encode(request.body, fileRoot: fileRoot, boundary: multipartBoundary)
            computedPayloadHash = sha256Hex(encoded.data)
        }

        switch settings.addAuthDataTo {
        case .headers:
            // Remove any prior Authorization / X-Amz-Date / X-Amz-Security-Token so re-signing is idempotent.
            outRequest.headers.removeAll { header in
                let lower = header.name.lowercased()
                return lower == "authorization" || lower == "x-amz-date" || (activeSessionToken != nil && lower == "x-amz-security-token")
            }
            outRequest.headers.append(HTTPHeader("X-Amz-Date", amzDate))
            if let token = activeSessionToken {
                outRequest.headers.append(HTTPHeader("X-Amz-Security-Token", token))
            }
            let needsPayloadHashHeader = includePayloadHashHeader ?? isS3
            if needsPayloadHashHeader && !outRequest.headers.contains(named: "x-amz-content-sha256") {
                outRequest.headers.append(HTTPHeader("X-Amz-Content-Sha256", computedPayloadHash))
            }

            let headersForSigning = buildSigningHeaders(
                requestHeaders: outRequest.headers,
                defaultHost: defaultHostHeader,
                queryMode: false
            )
            let (canonicalHeaders, signedHeaders) = canonicalizeHeaders(headersForSigning)
            let canonicalQuery = buildCanonicalQueryString(rawQuery: components.percentEncodedQuery)

            let canonicalRequest = [
                method,
                canonicalURI,
                canonicalQuery,
                canonicalHeaders,
                signedHeaders,
                computedPayloadHash,
            ].joined(separator: "\n")

            let stringToSign = [
                Self.algorithm,
                amzDate,
                credentialScope,
                sha256Hex(Data(canonicalRequest.utf8)),
            ].joined(separator: "\n")

            let signature = computeSignature(
                secretAccessKey: secretKey,
                dateStamp: dateStamp,
                region: region,
                service: service,
                stringToSign: stringToSign
            )

            let authValue = "\(Self.algorithm) Credential=\(accessKey)/\(credentialScope), SignedHeaders=\(signedHeaders), Signature=\(signature)"
            outRequest.headers.append(HTTPHeader("Authorization", authValue))

            return SignedOutput(
                request: outRequest,
                canonicalRequest: canonicalRequest,
                stringToSign: stringToSign,
                signature: signature,
                credentialScope: credentialScope,
                signedHeaders: signedHeaders,
                amzDate: amzDate
            )

        case .query:
            // Remove any Authorization header so query auth is the sole auth mechanism.
            outRequest.headers.removeAll { $0.name.lowercased() == "authorization" }

            let headersForSigning = buildSigningHeaders(
                requestHeaders: outRequest.headers,
                defaultHost: defaultHostHeader,
                queryMode: true
            )
            let (canonicalHeaders, signedHeaders) = canonicalizeHeaders(headersForSigning)

            var queryPairs = parseRawQuery(components.percentEncodedQuery)
            // Strip any stale SigV4 query parameters before appending fresh ones.
            let managedKeys: Set<String> = [
                "x-amz-algorithm", "x-amz-credential", "x-amz-date",
                "x-amz-expires", "x-amz-signedheaders", "x-amz-signature", "x-amz-security-token",
            ]
            queryPairs.removeAll { managedKeys.contains($0.0.lowercased()) }

            queryPairs.append(("X-Amz-Algorithm", Self.algorithm))
            queryPairs.append(("X-Amz-Credential", "\(accessKey)/\(credentialScope)"))
            queryPairs.append(("X-Amz-Date", amzDate))
            if let ttl = expiresIn ?? (isS3 ? 3600 : nil), ttl > 0 {
                queryPairs.append(("X-Amz-Expires", String(ttl)))
            }
            queryPairs.append(("X-Amz-SignedHeaders", signedHeaders))
            if let token = activeSessionToken {
                queryPairs.append(("X-Amz-Security-Token", token))
            }

            let canonicalQuery = canonicalizeQueryPairs(queryPairs)
            let canonicalRequest = [
                method,
                canonicalURI,
                canonicalQuery,
                canonicalHeaders,
                signedHeaders,
                computedPayloadHash,
            ].joined(separator: "\n")

            let stringToSign = [
                Self.algorithm,
                amzDate,
                credentialScope,
                sha256Hex(Data(canonicalRequest.utf8)),
            ].joined(separator: "\n")

            let signature = computeSignature(
                secretAccessKey: secretKey,
                dateStamp: dateStamp,
                region: region,
                service: service,
                stringToSign: stringToSign
            )

            let finalQuery = canonicalQuery.isEmpty
                ? "X-Amz-Signature=\(signature)"
                : "\(canonicalQuery)&X-Amz-Signature=\(signature)"
            outRequest.url = rebuildURL(request.url, percentEncodedQuery: finalQuery)

            return SignedOutput(
                request: outRequest,
                canonicalRequest: canonicalRequest,
                stringToSign: stringToSign,
                signature: signature,
                credentialScope: credentialScope,
                signedHeaders: signedHeaders,
                amzDate: amzDate
            )
        }
    }

    // MARK: - Canonicalization helpers

    static func formatTimestamps(_ date: Date) -> (amzDate: String, dateStamp: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = c.year ?? 1970
        let month = c.month ?? 1
        let day = c.day ?? 1
        let hour = c.hour ?? 0
        let minute = c.minute ?? 0
        let second = c.second ?? 0
        let dateStamp = String(format: "%04d%02d%02d", year, month, day)
        let amzDate = String(format: "%04d%02d%02dT%02d%02d%02dZ", year, month, day, hour, minute, second)
        return (amzDate, dateStamp)
    }

    static func buildCanonicalURI(percentEncodedPath rawPath: String, isS3: Bool) -> String {
        let path = rawPath.isEmpty ? "/" : rawPath
        if isS3 {
            // S3 uses single URI-encoding and does not normalize dot segments.
            return singleEncodeS3Path(path)
        }
        let normalized = normalizePath(path)
        let segments = normalized.split(separator: "/", omittingEmptySubsequences: false)
        let encoded = segments.map { segment -> String in
            // Each segment is URI-encoded once more on top of the percent-encoded wire path (AWS double-encoding).
            awsURIEncode(String(segment), encodeSlash: true)
        }.joined(separator: "/")
        return encoded.isEmpty ? "/" : encoded
    }

    private static func singleEncodeS3Path(_ path: String) -> String {
        // Preserve already-encoded %XX sequences (normalizing hex to uppercase) and percent-encode any raw reserved chars.
        let bytes = Array(path.utf8)
        var out = ""
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == UInt8(ascii: "%"), i + 2 < bytes.count,
               let hi = hexValue(bytes[i + 1]), let lo = hexValue(bytes[i + 2]) {
                let decoded = (hi << 4) | lo
                if isUnreserved(decoded) {
                    out.append(Character(Unicode.Scalar(decoded)))
                } else {
                    out += String(format: "%%%02X", decoded)
                }
                i += 3
            } else if b == UInt8(ascii: "/") || isUnreserved(b) {
                out.append(Character(Unicode.Scalar(b)))
                i += 1
            } else {
                out += String(format: "%%%02X", b)
                i += 1
            }
        }
        return out.isEmpty ? "/" : (out.hasPrefix("/") ? out : "/" + out)
    }

    private static func normalizePath(_ path: String) -> String {
        let hasTrailingSlash = path.hasSuffix("/") || path.hasSuffix("/.") || path.hasSuffix("/..")
        var stack: [String] = []
        for rawPart in path.split(separator: "/", omittingEmptySubsequences: true) {
            let part = String(rawPart)
            if part == "." {
                continue
            } else if part == ".." {
                if !stack.isEmpty { stack.removeLast() }
            } else {
                stack.append(part)
            }
        }
        if stack.isEmpty {
            return "/"
        }
        var result = "/" + stack.joined(separator: "/")
        if hasTrailingSlash && !result.hasSuffix("/") {
            result += "/"
        }
        return result
    }

    static func parseRawQuery(_ rawQuery: String?) -> [(String, String)] {
        guard let rawQuery, !rawQuery.isEmpty else { return [] }
        return rawQuery.split(separator: "&", omittingEmptySubsequences: true).map { pair in
            if let eq = pair.firstIndex(of: "=") {
                let rawKey = String(pair[..<eq])
                let rawVal = String(pair[pair.index(after: eq)...])
                let key = rawKey.removingPercentEncoding ?? rawKey
                let val = rawVal.removingPercentEncoding ?? rawVal
                return (key, val)
            } else {
                let rawKey = String(pair)
                return (rawKey.removingPercentEncoding ?? rawKey, "")
            }
        }
    }

    static func buildCanonicalQueryString(rawQuery: String?) -> String {
        canonicalizeQueryPairs(parseRawQuery(rawQuery))
    }

    static func canonicalizeQueryPairs(_ pairs: [(String, String)]) -> String {
        guard !pairs.isEmpty else { return "" }
        let encoded = pairs.map { (awsURIEncode($0.0, encodeSlash: true), awsURIEncode($0.1, encodeSlash: true)) }
        let sorted = encoded.sorted { a, b in
            if a.0 != b.0 { return a.0 < b.0 }
            return a.1 < b.1
        }
        return sorted.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
    }

    private static func buildSigningHeaders(
        requestHeaders: [HTTPHeader],
        defaultHost: String,
        queryMode: Bool
    ) -> [(String, String)] {
        var list: [(String, String)] = []
        var hasHost = false
        for h in requestHeaders {
            let lower = h.name.trimmingCharacters(in: .whitespaces).lowercased()
            guard !lower.isEmpty else { continue }
            if lower == "host" {
                hasHost = true
                list.append((lower, h.value))
            } else if !queryMode || lower.hasPrefix("x-amz-") {
                list.append((lower, h.value))
            }
        }
        if !hasHost {
            list.append(("host", defaultHost))
        }
        return list
    }

    static func canonicalizeHeaders(_ headers: [(String, String)]) -> (canonical: String, signedHeaders: String) {
        var grouped: [String: [String]] = [:]
        for (rawName, rawValue) in headers {
            let name = rawName.trimmingCharacters(in: .whitespaces).lowercased()
            guard !name.isEmpty else { continue }
            grouped[name, default: []].append(collapseWhitespace(rawValue))
        }
        let sortedNames = grouped.keys.sorted()
        var canonical = ""
        for name in sortedNames {
            let joined = (grouped[name] ?? []).joined(separator: ",")
            canonical += "\(name):\(joined)\n"
        }
        return (canonical, sortedNames.joined(separator: ";"))
    }

    private static func collapseWhitespace(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        var out = ""
        out.reserveCapacity(trimmed.count)
        var inSpace = false
        for ch in trimmed {
            if ch == " " || ch == "\t" {
                if !inSpace {
                    out.append(" ")
                    inSpace = true
                }
            } else {
                out.append(ch)
                inSpace = false
            }
        }
        return out
    }

    private static func rebuildURL(_ original: String, percentEncodedQuery: String) -> String {
        var base = original
        var fragment = ""
        if let hash = base.firstIndex(of: "#") {
            fragment = String(base[hash...])
            base = String(base[..<hash])
        }
        if let q = base.firstIndex(of: "?") {
            base = String(base[..<q])
        }
        return percentEncodedQuery.isEmpty ? (base + fragment) : "\(base)?\(percentEncodedQuery)\(fragment)"
    }

    // MARK: - Crypto & encoding

    static func computeSignature(
        secretAccessKey: String,
        dateStamp: String,
        region: String,
        service: String,
        stringToSign: String
    ) -> String {
        let kDate = hmacSHA256(key: Data(("AWS4" + secretAccessKey).utf8), data: Data(dateStamp.utf8))
        let kRegion = hmacSHA256(key: kDate, data: Data(region.utf8))
        let kService = hmacSHA256(key: kRegion, data: Data(service.utf8))
        let kSigning = hmacSHA256(key: kService, data: Data("aws4_request".utf8))
        let sig = hmacSHA256(key: kSigning, data: Data(stringToSign.utf8))
        return hexLower(sig)
    }

    private static func hmacSHA256(key: Data, data: Data) -> Data {
        let mac = HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key))
        return Data(mac)
    }

    static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return hexLower(Data(digest))
    }

    private static func hexLower(_ data: Data) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var out = [UInt8]()
        out.reserveCapacity(data.count * 2)
        for byte in data {
            out.append(digits[Int(byte >> 4)])
            out.append(digits[Int(byte & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func awsURIEncode(_ text: String, encodeSlash: Bool) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for b in text.utf8 {
            if isUnreserved(b) || (!encodeSlash && b == UInt8(ascii: "/")) {
                out.append(Character(Unicode.Scalar(b)))
            } else {
                out += String(format: "%%%02X", b)
            }
        }
        return out
    }

    private static func isUnreserved(_ b: UInt8) -> Bool {
        (b >= UInt8(ascii: "A") && b <= UInt8(ascii: "Z"))
            || (b >= UInt8(ascii: "a") && b <= UInt8(ascii: "z"))
            || (b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9"))
            || b == UInt8(ascii: "-") || b == UInt8(ascii: ".")
            || b == UInt8(ascii: "_") || b == UInt8(ascii: "~")
    }

    private static func hexValue(_ b: UInt8) -> UInt8? {
        switch b {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): b - UInt8(ascii: "0")
        case UInt8(ascii: "A")...UInt8(ascii: "F"): b - UInt8(ascii: "A") + 10
        case UInt8(ascii: "a")...UInt8(ascii: "f"): b - UInt8(ascii: "a") + 10
        default: nil
        }
    }
}
