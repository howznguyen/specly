import Foundation
import NIOSSL

/// Per-host client certificate (mTLS) and optional custom CA bundle configuration.
///
/// Supports either PEM certificate + private key files (with optional passphrase) or a PKCS#12
/// (`.p12` / `.pfx`) archive (with optional passphrase), plus an optional custom CA `.pem` bundle.
public struct ClientCertificateConfig: Codable, Equatable, Hashable, Sendable, Identifiable, CustomStringConvertible, CustomDebugStringConvertible {
    public var id: UUID
    /// Host pattern: exact host (`api.example.com`), wildcard (`*.example.com`), suffix (`.example.com`), or `*`.
    public var host: String
    /// Optional port filter; `nil` matches any port.
    public var port: Int?
    /// PEM client certificate chain path (used with `keyPath`).
    public var certificatePath: String?
    /// PEM private key path (used with `certificatePath`).
    public var keyPath: String?
    /// PKCS#12 bundle path (`.p12` / `.pfx`), alternative to `certificatePath` + `keyPath`.
    public var pkcs12Path: String?
    /// Optional passphrase for an encrypted PEM private key or PKCS#12 bundle.
    public var passphrase: String?
    /// Optional custom CA bundle `.pem` path used as TLS trust roots.
    public var caBundlePath: String?
    /// When false, this entry is ignored during host matching.
    public var enabled: Bool

    public init(
        id: UUID = UUID(),
        host: String,
        port: Int? = nil,
        certificatePath: String? = nil,
        keyPath: String? = nil,
        pkcs12Path: String? = nil,
        passphrase: String? = nil,
        caBundlePath: String? = nil,
        enabled: Bool = true
    ) {
        self.id = id
        self.host = host
        self.port = port
        self.certificatePath = certificatePath
        self.keyPath = keyPath
        self.pkcs12Path = pkcs12Path
        self.passphrase = passphrase
        self.caBundlePath = caBundlePath
        self.enabled = enabled
    }

    /// True if this enabled entry matches `targetHost` and `targetPort`.
    public func matches(host targetHost: String, port targetPort: Int) -> Bool {
        guard enabled else { return false }
        let pattern = ProxyConfiguration.normalizeHost(host)
        let normalizedTarget = ProxyConfiguration.normalizeHost(targetHost)
        guard !pattern.isEmpty, !normalizedTarget.isEmpty else { return false }
        if let port, port != targetPort { return false }
        return ProxyConfiguration.hostMatches(normalizedTarget, pattern: pattern)
    }

    /// Returns the first matching enabled entry for `host` and `port` (preferring entries with an explicit port match,
    /// then exact host matches over wildcards).
    public static func match(in configs: [ClientCertificateConfig], host: String, port: Int) -> ClientCertificateConfig? {
        let matching = configs.filter { $0.matches(host: host, port: port) }
        guard !matching.isEmpty else { return nil }
        let normalizedHost = ProxyConfiguration.normalizeHost(host)
        return matching.max { a, b in
            specificity(of: a, targetHost: normalizedHost) < specificity(of: b, targetHost: normalizedHost)
        }
    }

    private static func specificity(of config: ClientCertificateConfig, targetHost: String) -> Int {
        var score = 0
        let pattern = ProxyConfiguration.normalizeHost(config.host)
        if pattern == targetHost {
            score += 100
        } else if pattern != "*" {
            score += 10 + pattern.count
        }
        if config.port != nil { score += 50 }
        return score
    }

    /// Applies this entry's client certificate, private key, and optional custom CA bundle to `tls`.
    func apply(to tls: inout TLSConfiguration) throws {
        if let p12 = pkcs12Path?.trimmingCharacters(in: .whitespacesAndNewlines), !p12.isEmpty {
            let expanded = Self.expandPath(p12)
            let passBytes: [UInt8]? = passphrase.map { Array($0.utf8) }
            do {
                let bundle = try NIOSSLPKCS12Bundle(file: expanded, passphrase: passBytes)
                tls.certificateChain = bundle.certificateChain.map { .certificate($0) }
                tls.privateKey = .privateKey(bundle.privateKey)
            } catch {
                throw TransportError(.tls, "cannot load PKCS#12 client certificate at '\(p12)': check the file path and passphrase")
            }
        } else if let cert = certificatePath?.trimmingCharacters(in: .whitespacesAndNewlines), !cert.isEmpty {
            let expandedCert = Self.expandPath(cert)
            let certs: [NIOSSLCertificate]
            do {
                certs = try NIOSSLCertificate.fromPEMFile(expandedCert)
            } catch {
                throw TransportError(.tls, "cannot load client certificate PEM at '\(cert)': \(error)")
            }
            guard !certs.isEmpty else {
                throw TransportError(.tls, "no certificates found in PEM file '\(cert)'")
            }
            let keyPathTrimmed = keyPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !keyPathTrimmed.isEmpty else {
                throw TransportError(.tls, "client certificate '\(cert)' requires a matching private key file")
            }
            let expandedKey = Self.expandPath(keyPathTrimmed)
            let privateKey: NIOSSLPrivateKey
            do {
                if let pass = passphrase, !pass.isEmpty {
                    let bytes = Array(pass.utf8)
                    privateKey = try NIOSSLPrivateKey(file: expandedKey, format: .pem) { setter in
                        setter(bytes)
                    }
                } else {
                    privateKey = try NIOSSLPrivateKey(file: expandedKey, format: .pem)
                }
            } catch {
                throw TransportError(.tls, "cannot load client private key at '\(keyPathTrimmed)': check the file path and passphrase")
            }
            tls.certificateChain = certs.map { .certificate($0) }
            tls.privateKey = .privateKey(privateKey)
        }

        if let ca = caBundlePath?.trimmingCharacters(in: .whitespacesAndNewlines), !ca.isEmpty {
            let expandedCA = Self.expandPath(ca)
            do {
                let roots = try NIOSSLCertificate.fromPEMFile(expandedCA)
                guard !roots.isEmpty else {
                    throw TransportError(.tls, "no CA certificates found in '\(ca)'")
                }
                tls.trustRoots = .certificates(roots)
            } catch let e as TransportError {
                throw e
            } catch {
                throw TransportError(.tls, "cannot load custom CA bundle at '\(ca)': \(error)")
            }
        }
    }

    private static func expandPath(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }

    /// Redacted summary safe for logs (never prints passphrase).
    public var description: String {
        let portText = port.map { ":\($0)" } ?? ""
        let source = pkcs12Path.flatMap { $0.isEmpty ? nil : "p12:\($0)" }
            ?? certificatePath.flatMap { $0.isEmpty ? nil : "pem:\($0)" }
            ?? "ca-only"
        let hasPass = (passphrase?.isEmpty == false) ? ", passphrase: <redacted>" : ""
        return "ClientCertificateConfig(\(host)\(portText), \(source)\(hasPass))"
    }

    public var debugDescription: String { description }
}
