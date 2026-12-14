import Foundation
import SpeclyCore
import SpeclyHTTP
import SpeclyMCP

/// Runs Specly's MCP JSON-RPC 2.0 stdio server directly from `Specly.app/Contents/MacOS/Specly --mcp`.
///
/// Running inside the app binary (before `NSApplication` boots) gives two advantages:
/// 1. Zero Dock icon and instant headless startup.
/// 2. Exact same bundle signature and macOS Keychain ACL as `Specly.app`, so tokens saved in the UI
///    can be used by AI coding agents without triggering extra Keychain prompts or leaking secrets.
enum AppMCPRunner {
    /// Checks `CommandLine.arguments` for `--mcp` (or `mcp` as first arg). If present, runs the MCP
    /// stdio loop until stdin reaches EOF and returns `true` so `SpeclyMain` exits cleanly.
    static func runIfRequested(arguments: [String] = CommandLine.arguments) -> Bool {
        let args = Array(arguments.dropFirst())
        guard let flagIndex = args.firstIndex(where: { $0 == "--mcp" || ($0 == "mcp" && args.first == "mcp") }) else {
            return false
        }

        let remaining = Array(args.enumerated().compactMap { $0.offset == flagIndex ? nil : $0.element })
        var workspace: String?
        var allowProdWrites = false
        var useKeychain = true

        var iterator = remaining.makeIterator()
        while let arg = iterator.next() {
            switch arg {
            case "--workspace", "-w":
                workspace = iterator.next()
            case "--allow-prod-writes":
                allowProdWrites = true
            case "--no-keychain", "--in-memory-secrets":
                useKeychain = false
            case "--help", "-h":
                let help = """
                Usage: Specly --mcp [options] [workspace]

                Runs the Specly Model Context Protocol (MCP) JSON-RPC 2.0 server over stdio.

                Options:
                  -w, --workspace <path|url>  Default collection folder, OpenAPI file, or server URL
                  --allow-prod-writes         Allow POST/PUT/PATCH/DELETE against production environments
                  --no-keychain               Skip macOS Keychain lookup (use environment variables only)
                """
                FileHandle.standardError.write(Data((help + "\n").utf8))
                return true
            default:
                if !arg.hasPrefix("-"), workspace == nil {
                    workspace = arg
                }
            }
        }

        let envStore = EnvironmentSecretStore()
        let secretStore: any SecretStore = useKeychain
            ? CompositeSecretStore(primary: KeychainSecretStore(), fallback: envStore)
            : envStore

        let config = MCPServerConfig(
            defaultWorkspace: workspace,
            allowProductionWrites: allowProdWrites
        )
        let transport = NIOHTTPTransport()
        let engine = WorkspaceEngine(config: config, transport: transport, secrets: secretStore)
        let server = SpeclyMCPServer(engine: engine)
        let stdio = MCPStdioTransport(server: server)

        let group = DispatchGroup()
        group.enter()
        Task.detached {
            await stdio.runStdio()
            group.leave()
        }
        group.wait()
        return true
    }
}
