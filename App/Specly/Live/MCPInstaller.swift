import Foundation

/// Supported AI coding clients in Specly Settings -> MCP.
enum MCPClientKind: String, CaseIterable, Identifiable, Sendable {
    case claudeCode = "Claude Code"
    case cursor = "Cursor"
    case antigravity = "Antigravity"
    case codex = "Codex"
    case windsurf = "Windsurf"
    case generic = "Other MCP"

    var id: String { rawValue }

    var assetName: String {
        switch self {
        case .claudeCode: "MCPClaude"
        case .cursor: "MCPCursor"
        case .antigravity: "MCPAntigravity"
        case .codex: "MCPCodex"
        case .windsurf: "MCPWindsurf"
        case .generic: "MCPGeneric"
        }
    }

    var isMonochromeTemplate: Bool {
        switch self {
        case .claudeCode, .antigravity: false
        case .cursor, .codex, .windsurf, .generic: true
        }
    }

    /// Whether Specly can write directly into this client's user config file.
    var supportsDirectInstall: Bool {
        self != .generic
    }

    /// Display path shown in the snippet header.
    var configLocation: String {
        switch self {
        case .claudeCode: "~/.claude.json"
        case .cursor: "~/.cursor/mcp.json"
        case .antigravity: "~/.gemini/antigravity/mcp_config.json"
        case .codex: "~/.codex/config.toml"
        case .windsurf: "~/.codeium/windsurf/mcp_config.json"
        case .generic: "mcp.json"
        }
    }

    /// Expanded local URL of the client's config file, or nil for generic copy-only MCP.
    var configFileURL: URL? {
        guard supportsDirectInstall else { return nil }
        let expanded = (configLocation as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded)
    }
}

/// Live installation state of Specly MCP inside one client config.
enum MCPInstallStatus: Equatable, Sendable {
    case notInstalled
    case installedMatching
    case installedDifferent
}

/// Detection + MCP installation state for one AI coding client on this Mac.
struct MCPClientDetection: Identifiable, Equatable, Sendable {
    let client: MCPClientKind
    let detectedOnMac: Bool
    let status: MCPInstallStatus

    var id: MCPClientKind { client }
    var isInstalled: Bool { status != .notInstalled }
}

enum MCPInstallerError: LocalizedError {
    case unsupportedClient
    case invalidJSON(String)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedClient: "This client does not have a standard config file path. Use Copy or Copy for AI instead."
        case .invalidJSON(let path): "Existing config at \(path) is not a valid JSON object."
        case .writeFailed(let msg): msg
        }
    }
}

/// Safely installs, updates, detects, and removes the `specly` MCP entry across popular AI clients
/// and installs the companion `specly` agent skill without overwriting unrelated user settings.
enum MCPInstaller {
    static let serverKey = "specly"

    /// The canonical Specly executable path used for `--mcp`.
    static var defaultExecutablePath: String {
        let current = Bundle.main.executablePath ?? "/Applications/Specly.app/Contents/MacOS/Specly"
        if current.contains("/Applications/Specly.app/") {
            return "/Applications/Specly.app/Contents/MacOS/Specly"
        }
        return current
    }

    /// Checks whether a given AI coding client (desktop app, CLI binary, or config folder) is present on this Mac.
    static func isClientPresentOnMac(_ client: MCPClientKind) -> Bool {
        let fm = FileManager.default
        let candidates: [String]
        switch client {
        case .claudeCode:
            candidates = [
                "~/.claude.json",
                "~/.claude",
                "~/.local/bin/claude",
                "/opt/homebrew/bin/claude",
                "/usr/local/bin/claude",
                "/Applications/Claude.app",
            ]
        case .cursor:
            candidates = [
                "/Applications/Cursor.app",
                "~/Applications/Cursor.app",
                "~/.cursor",
                "/usr/local/bin/cursor",
            ]
        case .antigravity:
            candidates = [
                "/Applications/Antigravity.app",
                "~/Applications/Antigravity.app",
                "~/.gemini/antigravity",
                "~/.gemini/antigravity-cli",
                "/opt/homebrew/bin/agy",
                "/usr/local/bin/agy",
            ]
        case .codex:
            candidates = [
                "/Applications/Codex.app",
                "~/.codex",
                "/opt/homebrew/bin/codex",
                "/usr/local/bin/codex",
            ]
        case .windsurf:
            candidates = [
                "/Applications/Windsurf.app",
                "~/Applications/Windsurf.app",
                "~/.codeium/windsurf",
            ]
        case .generic:
            return false
        }
        return candidates.contains { raw in
            fm.fileExists(atPath: (raw as NSString).expandingTildeInPath)
        }
    }

    /// Detects all installable AI clients on this Mac and their current Specly MCP status,
    /// placing detected clients first.
    static func detectClients(
        command: String = defaultExecutablePath,
        args: [String] = ["--mcp"]
    ) -> [MCPClientDetection] {
        let items = MCPClientKind.allCases
            .filter(\.supportsDirectInstall)
            .map { client in
                MCPClientDetection(
                    client: client,
                    detectedOnMac: isClientPresentOnMac(client),
                    status: status(for: client, command: command, args: args)
                )
            }
        return items.filter(\.detectedOnMac) + items.filter { !$0.detectedOnMac }
    }

    // MARK: - MCP Client Config Install / Detect / Uninstall

    static func status(for client: MCPClientKind, command: String, args: [String]) -> MCPInstallStatus {
        guard let url = client.configFileURL, FileManager.default.fileExists(atPath: url.path) else {
            return .notInstalled
        }
        switch client {
        case .codex:
            return codexStatus(at: url, command: command, args: args)
        case .claudeCode, .cursor, .antigravity, .windsurf:
            return jsonStatus(at: url, command: command, args: args)
        case .generic:
            return .notInstalled
        }
    }

    static func install(client: MCPClientKind, command: String, args: [String]) throws {
        guard let url = client.configFileURL else {
            throw MCPInstallerError.unsupportedClient
        }
        switch client {
        case .codex:
            try installCodex(at: url, command: command, args: args)
        case .claudeCode, .cursor, .antigravity, .windsurf:
            try installJSON(at: url, command: command, args: args)
        case .generic:
            throw MCPInstallerError.unsupportedClient
        }
    }

    static func uninstall(client: MCPClientKind) throws {
        guard let url = client.configFileURL, FileManager.default.fileExists(atPath: url.path) else {
            return
        }
        switch client {
        case .codex:
            try uninstallCodex(at: url)
        case .claudeCode, .cursor, .antigravity, .windsurf:
            try uninstallJSON(at: url)
        case .generic:
            return
        }
    }

    // MARK: - JSON MCP Configs (Claude Code, Cursor, Antigravity, Windsurf)

    private static func jsonStatus(at url: URL, command: String, args: [String]) -> MCPInstallStatus {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = root["mcpServers"] as? [String: Any],
              let entry = servers[serverKey] as? [String: Any] else {
            return .notInstalled
        }
        let existingCmd = entry["command"] as? String
        let existingArgs = entry["args"] as? [String] ?? []
        return (existingCmd == command && existingArgs == args) ? .installedMatching : .installedDifferent
    }

    private static func installJSON(at url: URL, command: String, args: [String]) throws {
        var root: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            if !data.isEmpty {
                guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw MCPInstallerError.invalidJSON(url.path)
                }
                root = parsed
            }
        }
        var servers = (root["mcpServers"] as? [String: Any]) ?? [:]
        servers[serverKey] = [
            "command": command,
            "args": args,
        ]
        root["mcpServers"] = servers

        let encoded = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        var withNewline = encoded
        withNewline.append(UInt8(ascii: "\n"))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try withNewline.write(to: url, options: .atomic)
    }

    private static func uninstallJSON(at url: URL) throws {
        let data = try Data(contentsOf: url)
        guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var servers = root["mcpServers"] as? [String: Any] else {
            return
        }
        guard servers.removeValue(forKey: serverKey) != nil else { return }
        root["mcpServers"] = servers
        let encoded = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        var withNewline = encoded
        withNewline.append(UInt8(ascii: "\n"))
        try withNewline.write(to: url, options: .atomic)
    }

    // MARK: - TOML MCP Config (Codex ~/.codex/config.toml)

    private static func codexBlock(command: String, args: [String]) -> String {
        let escapedCmd = tomlEscape(command)
        let argsTOML = args.map { "\"\(tomlEscape($0))\"" }.joined(separator: ", ")
        return """
        [mcp_servers.\(serverKey)]
        command = "\(escapedCmd)"
        args = [\(argsTOML)]
        """
    }

    private static func codexStatus(at url: URL, command: String, args: [String]) -> MCPInstallStatus {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return .notInstalled }
        guard let range = findTomlSectionRange(named: "[mcp_servers.\(serverKey)]", in: text) else {
            return .notInstalled
        }
        let section = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        let expected = codexBlock(command: command, args: args).trimmingCharacters(in: .whitespacesAndNewlines)
        return section == expected ? .installedMatching : .installedDifferent
    }

    private static func installCodex(at url: URL, command: String, args: [String]) throws {
        let block = codexBlock(command: command, args: args)
        var text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        if let range = findTomlSectionRange(named: "[mcp_servers.\(serverKey)]", in: text) {
            text.replaceSubrange(range, with: block + "\n")
        } else {
            if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
            if !text.isEmpty && !text.hasSuffix("\n\n") { text += "\n" }
            text += block + "\n"
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    private static func uninstallCodex(at url: URL) throws {
        guard var text = try? String(contentsOf: url, encoding: .utf8),
              let range = findTomlSectionRange(named: "[mcp_servers.\(serverKey)]", in: text) else {
            return
        }
        text.removeSubrange(range)
        while text.contains("\n\n\n") {
            text = text.replacingOccurrences(of: "\n\n\n", with: "\n\n")
        }
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    /// Finds the character range of a top-level TOML section `[name]` through the line before the next `[section]`.
    private static func findTomlSectionRange(named header: String, in text: String) -> Range<String.Index>? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var offset = text.startIndex
        var startIndex: String.Index?
        var endIndex: String.Index?

        for (idx, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let lineEnd = idx < lines.count - 1 ? text.index(after: line.endIndex) : line.endIndex

            if startIndex == nil {
                if trimmed == header {
                    startIndex = offset
                }
            } else if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                endIndex = offset
                break
            }
            offset = lineEnd
        }

        guard let start = startIndex else { return nil }
        return start..<(endIndex ?? text.endIndex)
    }

    private static func tomlEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    // MARK: - Local Agent Skill Install (~/.agents/skills/specly/SKILL.md)

    private static var canonicalSkillDir: URL {
        URL(fileURLWithPath: ("~/.agents/skills/specly" as NSString).expandingTildeInPath, isDirectory: true)
    }

    private static var canonicalSkillFile: URL {
        canonicalSkillDir.appendingPathComponent("SKILL.md")
    }

    private static var agentSkillSymlinkParents: [URL] {
        ["~/.claude/skills", "~/.gemini/skills", "~/.codex/skills", "~/.cursor/skills"].map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true)
        }
    }

    static func isSkillInstalled() -> Bool {
        FileManager.default.fileExists(atPath: canonicalSkillFile.path)
    }

    static func installSkill() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: canonicalSkillDir, withIntermediateDirectories: true)
        try Data(embeddedSkillMarkdown.utf8).write(to: canonicalSkillFile, options: .atomic)

        // Link into any existing agent skill folders so Claude Code, Antigravity, Codex, and Cursor pick it up automatically.
        for parent in agentSkillSymlinkParents where fm.fileExists(atPath: parent.path) {
            let linkURL = parent.appendingPathComponent("specly")
            if !fm.fileExists(atPath: linkURL.path) {
                try? fm.createSymbolicLink(at: linkURL, withDestinationURL: canonicalSkillDir)
            }
        }
    }

    static func uninstallSkill() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: canonicalSkillDir.path) {
            try fm.removeItem(at: canonicalSkillDir)
        }
        for parent in agentSkillSymlinkParents {
            let linkURL = parent.appendingPathComponent("specly")
            if (try? fm.destinationOfSymbolicLink(atPath: linkURL.path)) == canonicalSkillDir.path {
                try? fm.removeItem(at: linkURL)
            }
        }
    }

    /// Embedded copy of `skills/specly/SKILL.md` so 1-click skill installation works offline with zero Node/npx dependency.
    static let embeddedSkillMarkdown = """
    ---
    name: specly
    description: Use Specly MCP to inspect API collections and OpenAPI specs, send authenticated live HTTP requests without ever reading secrets, validate responses against OpenAPI schemas, detect spec drift after backend changes, and run collection checks.
    ---

    # Specly MCP Workflow

    Use the `specly` MCP server whenever you need to verify a live API, debug a failing endpoint, or check whether backend changes drifted from an OpenAPI 3.0/3.1 or Swagger 2.0 spec.

    ## Why use Specly MCP instead of raw curl

    - **No secret leakage:** Credentials stay in the user's macOS Keychain (or CI environment variables) and are applied inside Specly. Response headers, cookies, tokens, and echoed secrets are scrubbed before output reaches your context.
    - **Automatic OpenAPI validation:** Every `send_request` and `run_collection` call automatically validates the live response status, content type, and JSON body against the linked OpenAPI schema and returns exact JSON pointer findings.
    - **Production write safety:** `POST`, `PUT`, `PATCH`, and `DELETE` against production environments are blocked by default unless the user explicitly launched Specly MCP with `--allow-prod-writes`.

    ## Standard Loop

    1. **Discover the workspace first:**
       Call `inspect_workspace` (pass `workspace` if the server was not started with `--workspace`). Read the available `environments`, `identities`, and linked `openapi` status.
    2. **Find the endpoint:**
       Call `list_endpoints` (filter by `folder`, `method`, `tag`, or `query`), then `get_endpoint` to inspect parameters, body templates, and the matched OpenAPI schema.
    3. **Send and verify:**
       Call `send_request` with `endpoint` (or ad-hoc `method` + `url`), choosing `environment` (prefer `local` or `staging`) and `identity` (`as`, e.g. `admin` or `member`).
       - Check `spec_validation.matches_spec` and `spec_validation.findings`.
       - When `findings` is non-empty, fix either the backend handler or the OpenAPI schema so they agree, then re-run `send_request` until `matches_spec` is `true`.
    4. **Detect spec drift after backend edits:**
       Call `check_spec_drift` to re-fetch or re-read the OpenAPI spec (ETag / SHA-256), inspect added/removed/changed operations, and see which collection requests are unmapped or missing.
    5. **Run regression checks:**
       Call `run_collection` (optionally scoped to a `folder` or `endpoints` list) to execute chained captures, enabled QuickJS `pm.test(...)` scripts, and OpenAPI contract checks in one pass.

    ## Guardrails

    - Never ask the user to paste raw bearer tokens, passwords, or API keys into chat if an environment/identity secret is already configured in Specly.
    - Never attempt to work around a blocked production write by switching to raw `curl`; ask the user first or target `local`/`staging`.
    """
}
