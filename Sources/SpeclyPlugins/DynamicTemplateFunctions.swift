import Crypto
import Foundation

/// Injectable clock and randomness provider for deterministic tests of dynamic template functions.
public struct DynamicFunctionEnvironment: Sendable {
    public var now: @Sendable () -> Date
    public var uuid: @Sendable () -> UUID
    public var randomIntInRange: @Sendable (ClosedRange<Int>) -> Int
    public var randomBytes: @Sendable (Int) -> [UInt8]

    public init(
        now: @escaping @Sendable () -> Date,
        uuid: @escaping @Sendable () -> UUID,
        randomIntInRange: @escaping @Sendable (ClosedRange<Int>) -> Int,
        randomBytes: @escaping @Sendable (Int) -> [UInt8]
    ) {
        self.now = now
        self.uuid = uuid
        self.randomIntInRange = randomIntInRange
        self.randomBytes = randomBytes
    }

    public static let system = DynamicFunctionEnvironment(
        now: { Date() },
        uuid: { UUID() },
        randomIntInRange: { range in Int.random(in: range) },
        randomBytes: { count in
            guard count > 0 else { return [] }
            var out = [UInt8](repeating: 0, count: count)
            for i in 0..<count {
                out[i] = UInt8.random(in: 0...255)
            }
            return out
        }
    )
}

/// First-party bundled Dynamic Template Functions pack (`dev.specly.dynamic-variables`).
public enum DynamicTemplateFunctions {
    public static let pluginID = "dev.specly.dynamic-variables"

    public static let manifest = PluginManifest(
        id: pluginID,
        name: "Dynamic Variables Pack",
        version: "1.0.0",
        description: "Evaluate dynamic values like UUIDs, timestamps, random tokens, encodings, and SHA-256 / HMAC signatures inside {{...}}.",
        author: "Specly",
        kind: .builtInExtension,
        capabilities: [.templateFunction],
        templateFunctions: [
            TemplateFunctionDescriptor(name: "uuid", description: "RFC 4122 v4 UUID", example: "{{uuid()}}"),
            TemplateFunctionDescriptor(name: "timestamp", description: "Unix epoch seconds", example: "{{timestamp()}}"),
            TemplateFunctionDescriptor(name: "timestampMs", description: "Unix epoch milliseconds", example: "{{timestampMs()}}"),
            TemplateFunctionDescriptor(name: "isoDate", description: "ISO-8601 UTC timestamp", example: "{{isoDate()}}"),
            TemplateFunctionDescriptor(name: "randomInt", description: "Random integer between min and max (defaults 0..1000)", example: "{{randomInt(1, 100)}}"),
            TemplateFunctionDescriptor(name: "randomEmail", description: "Random example email address", example: "{{randomEmail()}}"),
            TemplateFunctionDescriptor(name: "randomString", description: "Random alphanumeric string (default length 12)", example: "{{randomString(16)}}"),
            TemplateFunctionDescriptor(name: "base64", description: "UTF-8 Base64 encoding", example: "{{base64(hello)}}"),
            TemplateFunctionDescriptor(name: "urlEncode", description: "RFC 3986 percent-encoding", example: "{{urlEncode(hello world)}}"),
            TemplateFunctionDescriptor(name: "sha256", description: "Lowercase hex SHA-256 digest", example: "{{sha256(payload)}}"),
            TemplateFunctionDescriptor(name: "hmacSha256", description: "Lowercase hex HMAC-SHA256 signature", example: "{{hmacSha256(secret, payload)}}"),
        ]
    )

    private static let alphanumericAlphabet: [Character] = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")

    /// Evaluates one built-in template function by name. Returns `nil` when `name` is not a built-in function.
    public static func evaluate(
        name: String,
        args: [String],
        environment: DynamicFunctionEnvironment = .system
    ) -> String? {
        switch name {
        case "uuid":
            return environment.uuid().uuidString.lowercased()

        case "timestamp":
            let seconds = Int64(environment.now().timeIntervalSince1970.rounded(.down))
            return String(seconds)

        case "timestampMs":
            let ms = Int64((environment.now().timeIntervalSince1970 * 1000.0).rounded(.down))
            return String(ms)

        case "isoDate":
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            formatter.timeZone = TimeZone(identifier: "UTC")
            return formatter.string(from: environment.now())

        case "randomInt":
            let lower: Int
            let upper: Int
            if args.count >= 2,
               let a = Int(args[0].trimmingCharacters(in: .whitespaces)),
               let b = Int(args[1].trimmingCharacters(in: .whitespaces)) {
                lower = min(a, b)
                upper = max(a, b)
            } else if args.count == 1,
                      let maxVal = Int(args[0].trimmingCharacters(in: .whitespaces)) {
                lower = min(0, maxVal)
                upper = max(0, maxVal)
            } else {
                lower = 0
                upper = 1000
            }
            return String(environment.randomIntInRange(lower...upper))

        case "randomEmail":
            let bytes = environment.randomBytes(4)
            let hex = bytes.map { String(format: "%02x", $0) }.joined()
            return "user.\(hex)@example.com"

        case "randomString":
            let requestedLength: Int
            if let first = args.first, let parsed = Int(first.trimmingCharacters(in: .whitespaces)) {
                requestedLength = max(0, min(4096, parsed))
            } else {
                requestedLength = 12
            }
            guard requestedLength > 0 else { return "" }
            let bytes = environment.randomBytes(requestedLength)
            let count = alphanumericAlphabet.count
            var out = ""
            out.reserveCapacity(requestedLength)
            for byte in bytes {
                out.append(alphanumericAlphabet[Int(byte) % count])
            }
            return out

        case "base64":
            let text = args.first ?? ""
            return Data(text.utf8).base64EncodedString()

        case "urlEncode":
            let text = args.first ?? ""
            return rfc3986PercentEncode(text)

        case "sha256":
            let text = args.first ?? ""
            let digest = SHA256.hash(data: Data(text.utf8))
            return hexString(digest)

        case "hmacSha256":
            let secret = args.count >= 1 ? args[0] : ""
            let text = args.count >= 2 ? args[1] : ""
            let key = SymmetricKey(data: Data(secret.utf8))
            let mac = HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key)
            return hexString(mac)

        default:
            return nil
        }
    }

    /// RFC 3986 percent-encoding: keeps ALPHA, DIGIT, `-`, `.`, `_`, `~`, encodes all other UTF-8 bytes as `%XX`.
    public static func rfc3986PercentEncode(_ input: String) -> String {
        var out = ""
        out.reserveCapacity(input.utf8.count)
        for byte in input.utf8 {
            switch byte {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2D, 0x2E, 0x5F, 0x7E:
                out.append(Character(UnicodeScalar(byte)))
            default:
                out.append(String(format: "%%%02X", byte))
            }
        }
        return out
    }

    private static func hexString<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        var out = ""
        for byte in bytes {
            out.append(String(format: "%02x", byte))
        }
        return out
    }
}
