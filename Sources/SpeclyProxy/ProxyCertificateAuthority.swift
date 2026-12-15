import Crypto
import Foundation
import NIOSSL
import X509
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Errors raised while creating, loading, or signing certificates in ``ProxyCertificateAuthority``.
public enum ProxyCertificateAuthorityError: Error, LocalizedError, Sendable {
    case invalidHost(String)
    case caPersistenceFailed(String)
    case tlsConfigurationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidHost(let host):
            "Invalid hostname for leaf TLS certificate: '\(host)'"
        case .caPersistenceFailed(let message):
            "Failed to persist local proxy CA: \(message)"
        case .tlsConfigurationFailed(let message):
            "Failed to build server TLS configuration: \(message)"
        }
    }
}

/// Minted leaf certificate material cached per host.
public struct LeafCertificateMaterial: Equatable, Sendable {
    public let host: String
    public let certificatePEM: String
    public let privateKeyPEM: String
    public let notValidBefore: Date
    public let notValidAfter: Date

    public init(
        host: String,
        certificatePEM: String,
        privateKeyPEM: String,
        notValidBefore: Date,
        notValidAfter: Date
    ) {
        self.host = host
        self.certificatePEM = certificatePEM
        self.privateKeyPEM = privateKeyPEM
        self.notValidBefore = notValidBefore
        self.notValidAfter = notValidAfter
    }
}

/// Local ECDSA P-256 Root CA and dynamic per-host MITM leaf certificate minter.
///
/// Generates and persists a local Root CA (`Specly Local Proxy CA`) into a configurable directory
/// (default `~/.specly/proxy/` as `ca-cert.pem` and `ca-key.pem` with `0600` key permissions).
/// Reloads the existing CA across restarts so users only need to trust the Root CA once.
public final class ProxyCertificateAuthority: @unchecked Sendable {
    /// Default storage directory (`~/.specly/proxy/`).
    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".specly", isDirectory: true)
            .appendingPathComponent("proxy", isDirectory: true)
    }

    public static let caCommonName = "Specly Local Proxy CA"
    public static let caOrganization = "Specly"
    public static let leafValidityDays: TimeInterval = 30
    public static let rootValidityDays: TimeInterval = 3650

    public let directory: URL
    public let caCertificatePath: URL
    public let caKeyPath: URL
    public let caCertificatePEM: String
    public let caCertificate: Certificate

    private let caPrivateKey: P256.Signing.PrivateKey
    private let caNIOCertificate: NIOSSLCertificate
    private let lock = NSLock()
    private var leafCache: [String: CachedLeaf] = [:]

    private struct CachedLeaf {
        let material: LeafCertificateMaterial
        let configuration: TLSConfiguration
        let sslContext: NIOSSLContext
    }

    /// Loads an existing local Root CA from `directory`, or generates and persists a fresh one.
    public init(directory: URL = ProxyCertificateAuthority.defaultDirectory) throws {
        self.directory = directory
        self.caCertificatePath = directory.appendingPathComponent("ca-cert.pem")
        self.caKeyPath = directory.appendingPathComponent("ca-key.pem")

        try Self.ensureDirectory(directory)

        if let loaded = Self.loadExistingCA(certPath: caCertificatePath, keyPath: caKeyPath) {
            self.caCertificate = loaded.certificate
            self.caCertificatePEM = loaded.certificatePEM
            self.caPrivateKey = loaded.privateKey
            self.caNIOCertificate = try NIOSSLCertificate(bytes: Array(loaded.certificatePEM.utf8), format: .pem)
            // Ensure key permissions remain locked down to 0600.
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: caKeyPath.path)
        } else {
            let generated = try Self.generateRootCA()
            try Self.persistCA(
                certPEM: generated.certificatePEM,
                keyPEM: generated.privateKey.pemRepresentation,
                certPath: caCertificatePath,
                keyPath: caKeyPath
            )
            self.caCertificate = generated.certificate
            self.caCertificatePEM = generated.certificatePEM
            self.caPrivateKey = generated.privateKey
            self.caNIOCertificate = try NIOSSLCertificate(bytes: Array(generated.certificatePEM.utf8), format: .pem)
        }
    }

    /// Mints (or returns a cached) 30-day leaf certificate for `host` signed by the Root CA.
    public func leafCertificate(forHost host: String) throws -> LeafCertificateMaterial {
        try cachedLeaf(forHost: host).material
    }

    /// Returns a server-side `NIOSSL.TLSConfiguration` ready for MITM TLS termination for `host`.
    public func tlsConfiguration(forHost host: String) throws -> TLSConfiguration {
        try cachedLeaf(forHost: host).configuration
    }

    /// Returns a cached `NIOSSLContext` configured with a dynamically minted leaf cert for `host`.
    public func sslContext(forHost host: String) throws -> NIOSSLContext {
        try cachedLeaf(forHost: host).sslContext
    }

    /// Clears cached in-memory leaf certificates (does not touch the persisted Root CA).
    public func clearLeafCache() {
        lock.withLock { leafCache.removeAll() }
    }

    /// Returns the macOS Keychain command to trust the generated Root CA.
    public func macOSTrustCommand() -> String {
        let escaped = caCertificatePath.path.replacingOccurrences(of: "\"", with: "\\\"")
        return "sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain \"\(escaped)\""
    }

    /// Returns shell environment exports configured for this proxy and CA certificate.
    public func shellEnvSnippet(host: String = "127.0.0.1", port: Int) -> String {
        let proxyURL = "http://\(host):\(port)"
        let certPath = Self.shellQuote(caCertificatePath.path)
        return [
            "export HTTP_PROXY=\(proxyURL)",
            "export HTTPS_PROXY=\(proxyURL)",
            "export NODE_EXTRA_CA_CERTS=\(certPath)",
            "export SSL_CERT_FILE=\(certPath)",
        ].joined(separator: " ")
    }

    // MARK: - Leaf Certificate Minting

    private func cachedLeaf(forHost rawHost: String) throws -> CachedLeaf {
        let host = Self.normalizeHost(rawHost)
        guard !host.isEmpty else {
            throw ProxyCertificateAuthorityError.invalidHost(rawHost)
        }

        let now = Date()
        let refreshThreshold = now.addingTimeInterval(24 * 3600)

        if let existing = lock.withLock({ leafCache[host] }),
           existing.material.notValidAfter > refreshThreshold {
            return existing
        }

        let minted = try mintLeaf(forNormalizedHost: host, now: now)
        lock.withLock {
            leafCache[host] = minted
        }
        return minted
    }

    private func mintLeaf(forNormalizedHost host: String, now: Date) throws -> CachedLeaf {
        let notBefore = now.addingTimeInterval(-3600)
        let notAfter = now.addingTimeInterval(Self.leafValidityDays * 86_400)
        let leafKey = P256.Signing.PrivateKey()
        let leafSubject = try DistinguishedName {
            CommonName(host)
        }

        let san: GeneralName
        if let ipBytes = Self.parseIPAddressBytes(host) {
            san = .ipAddress(.init(contentBytes: ArraySlice(ipBytes)))
        } else {
            san = .dnsName(host)
        }

        let leafCert = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: .init(leafKey.publicKey),
            notValidBefore: notBefore,
            notValidAfter: notAfter,
            issuer: caCertificate.subject,
            subject: leafSubject,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
                Critical(KeyUsage(digitalSignature: true, keyEncipherment: true))
                try ExtendedKeyUsage([.serverAuth])
                SubjectAlternativeNames([san])
            },
            issuerPrivateKey: .init(caPrivateKey)
        )

        let leafPEM = try leafCert.serializeAsPEM().pemString
        let leafKeyPEM = leafKey.pemRepresentation

        let nioLeafCert: NIOSSLCertificate
        let nioLeafKey: NIOSSLPrivateKey
        do {
            nioLeafCert = try NIOSSLCertificate(bytes: Array(leafPEM.utf8), format: .pem)
            nioLeafKey = try NIOSSLPrivateKey(bytes: Array(leafKeyPEM.utf8), format: .pem)
        } catch {
            throw ProxyCertificateAuthorityError.tlsConfigurationFailed("Could not parse minted leaf PEM: \(error)")
        }

        var tlsConfig = TLSConfiguration.makeServerConfiguration(
            certificateChain: [.certificate(nioLeafCert), .certificate(caNIOCertificate)],
            privateKey: .privateKey(nioLeafKey)
        )
        tlsConfig.applicationProtocols = ["http/1.1"]

        let sslContext: NIOSSLContext
        do {
            sslContext = try NIOSSLContext(configuration: tlsConfig)
        } catch {
            throw ProxyCertificateAuthorityError.tlsConfigurationFailed("Could not build NIOSSLContext: \(error)")
        }

        let material = LeafCertificateMaterial(
            host: host,
            certificatePEM: leafPEM,
            privateKeyPEM: leafKeyPEM,
            notValidBefore: notBefore,
            notValidAfter: notAfter
        )
        return CachedLeaf(material: material, configuration: tlsConfig, sslContext: sslContext)
    }

    // MARK: - Root CA Generation & Persistence

    private static func generateRootCA() throws -> (certificate: Certificate, certificatePEM: String, privateKey: P256.Signing.PrivateKey) {
        let now = Date()
        let notBefore = now.addingTimeInterval(-3600)
        let notAfter = now.addingTimeInterval(rootValidityDays * 86_400)
        let privateKey = P256.Signing.PrivateKey()
        let subject = try DistinguishedName {
            CommonName(caCommonName)
            OrganizationName(caOrganization)
        }
        let cert = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: .init(privateKey.publicKey),
            notValidBefore: notBefore,
            notValidAfter: notAfter,
            issuer: subject,
            subject: subject,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.isCertificateAuthority(maxPathLength: nil))
                Critical(KeyUsage(digitalSignature: true, keyCertSign: true, cRLSign: true))
            },
            issuerPrivateKey: .init(privateKey)
        )
        let pem = try cert.serializeAsPEM().pemString
        return (cert, pem, privateKey)
    }

    private static func loadExistingCA(
        certPath: URL,
        keyPath: URL
    ) -> (certificate: Certificate, certificatePEM: String, privateKey: P256.Signing.PrivateKey)? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: certPath.path),
              fm.fileExists(atPath: keyPath.path),
              let certData = try? Data(contentsOf: certPath),
              let keyData = try? Data(contentsOf: keyPath),
              let certPEM = String(data: certData, encoding: .utf8),
              let keyPEM = String(data: keyData, encoding: .utf8),
              let cert = try? Certificate(pemEncoded: certPEM),
              let key = try? P256.Signing.PrivateKey(pemRepresentation: keyPEM) else {
            return nil
        }

        let now = Date()
        guard cert.notValidAfter > now.addingTimeInterval(86_400) else {
            return nil
        }
        guard cert.publicKey == Certificate.PublicKey(key.publicKey) else {
            return nil
        }
        return (cert, certPEM, key)
    }

    private static func ensureDirectory(_ directory: URL) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            do {
                try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            } catch {
                throw ProxyCertificateAuthorityError.caPersistenceFailed("Cannot create \(directory.path): \(error)")
            }
        }
    }

    private static func persistCA(certPEM: String, keyPEM: String, certPath: URL, keyPath: URL) throws {
        do {
            try Data(certPEM.utf8).write(to: certPath, options: .atomic)
            try Data(keyPEM.utf8).write(to: keyPath, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyPath.path)
        } catch {
            throw ProxyCertificateAuthorityError.caPersistenceFailed("\(error)")
        }
    }

    // MARK: - Host & IP Helpers

    static func normalizeHost(_ rawHost: String) -> String {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        return host
    }

    /// Parses an IPv4 (4 bytes) or IPv6 (16 bytes) string into network-byte-order octets, or `nil` for DNS names.
    static func parseIPAddressBytes(_ host: String) -> [UInt8]? {
        var addr4 = in_addr()
        if host.withCString({ inet_pton(AF_INET, $0, &addr4) }) == 1 {
            return withUnsafeBytes(of: &addr4) { Array($0) }
        }
        var addr6 = in6_addr()
        if host.withCString({ inet_pton(AF_INET6, $0, &addr6) }) == 1 {
            return withUnsafeBytes(of: &addr6) { Array($0) }
        }
        return nil
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
