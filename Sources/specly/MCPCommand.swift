import Foundation
import SpeclyCore
import SpeclyHTTP
import SpeclyMCP

/// CLI entry point for `specly mcp [--workspace <path>] [--allow-prod-writes] [--no-keychain]`.
enum MCPCommand {
    struct Options {
        var workspace: String?
        var allowProductionWrites = false
        var useKeychain = true
        var showHelp = false
    }

    static func parse(_ arguments: [String]) -> Options {
        var options = Options()
        var iterator = arguments.makeIterator()
        while let arg = iterator.next() {
            switch arg {
            case "--workspace", "-w":
                options.workspace = iterator.next()
            case "--allow-prod-writes":
                options.allowProductionWrites = true
            case "--no-keychain":
                options.useKeychain = false
            case "--help", "-h":
                options.showHelp = true
            default:
                if !arg.hasPrefix("-"), options.workspace == nil {
                    options.workspace = arg
                }
            }
        }
        return options
    }

    static func printHelp() {
        let text = """
        Usage: specly mcp [options] [workspace]

        Starts the Specly Model Context Protocol (MCP) JSON-RPC 2.0 server over stdio.

        Options:
          -w, --workspace <path|url>  Default collection folder, OpenAPI file, or server URL
          --allow-prod-writes         Allow POST/PUT/PATCH/DELETE against production environments
          --no-keychain               Use environment variables only (skip macOS Keychain lookup)
          -h, --help                  Show this help message
        """
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }

    static func run(arguments: [String]) async {
        let options = parse(arguments)
        if options.showHelp {
            printHelp()
            return
        }

        let envStore = EnvironmentSecretStore()
        let secretStore: any SecretStore
        #if os(macOS)
        if options.useKeychain {
            secretStore = CompositeSecretStore(primary: MacOSKeychainCLISecretStore(), fallback: envStore)
        } else {
            secretStore = envStore
        }
        #else
        secretStore = envStore
        #endif

        let config = MCPServerConfig(
            defaultWorkspace: options.workspace,
            allowProductionWrites: options.allowProductionWrites
        )
        let transport = NIOHTTPTransport()
        let engine = WorkspaceEngine(config: config, transport: transport, secrets: secretStore)
        let server = SpeclyMCPServer(engine: engine)
        let stdio = MCPStdioTransport(server: server)
        await stdio.runStdio()
    }
}

#if os(macOS)
/// Reads items from the macOS login keychain written by Specly.app (`service: dev.specly.secrets`)
/// using `/usr/bin/security`, avoiding any Security.framework import in the SwiftPM package
/// (preserving ARCHITECTURE.md rule 2). Read-only; writes stay in-memory or in Specly.app.
struct MacOSKeychainCLISecretStore: SecretStore, Sendable {
    static let service = "dev.specly.secrets"
    let service: String

    init(service: String = MacOSKeychainCLISecretStore.service) {
        self.service = service
    }

    func secret(for key: SecretKey) throws -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = [
            "find-generic-password",
            "-s", service,
            "-a", Self.account(for: key),
            "-w",
        ]
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        do {
            try process.run()
        } catch {
            return nil
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            return nil
        }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        guard let raw = String(data: data, encoding: .utf8) else { return nil }
        return raw.trimmingCharacters(in: .newlines)
    }

    func setSecret(_ value: String, for key: SecretKey) throws {
        throw SecretStoreError.readOnly
    }

    func removeSecret(for key: SecretKey) throws {
        throw SecretStoreError.readOnly
    }

    /// Matches `KeychainSecretStore.account(for:)` in `App/Specly/Live/KeychainSecretStore.swift`.
    static func account(for key: SecretKey) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/%")
        func part(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text }
        return [key.collection, key.environment, key.name].map(part).joined(separator: "/")
    }
}
#endif
