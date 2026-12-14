# MCP Server for AI Coding Agents

Specly includes a native Model Context Protocol (MCP) JSON-RPC 2.0 server over stdio so coding agents (Claude Code, Cursor, Antigravity, Codex) can test live APIs, inspect OpenAPI specs, detect schema drift, and run collections without ever seeing your credentials.

## Why Use Specly MCP

- **Zero secret exposure:** Credentials stay in your macOS Keychain (or CI environment variables). Specly applies auth headers, cookies, and identity tokens internally and scrubs all secret values, `Authorization`, `Cookie`, `Set-Cookie`, and API key headers before returning output to the model.
- **Automatic OpenAPI validation:** Every `send_request` and `run_collection` call validates the response status, media type, and JSON body against the linked OpenAPI 3.0/3.1 or Swagger 2.0 schema and returns exact JSON pointer findings plus a redacted Markdown bug report.
- **Production Write Guard:** `POST`, `PUT`, `PATCH`, and `DELETE` requests against production environments are blocked by default. Only the human operator can opt in via `--allow-prod-writes`.

## Quick Setup

Open **Specly -> Settings (`⌘,`) -> MCP**, choose your client (`Claude Code`, `Cursor`, `Antigravity`, `Codex`, `Windsurf`, or `Other MCP`), and click **Copy for AI** to copy a complete setup prompt. Paste that prompt into your AI coding agent and it will register the Specly MCP server, install the `specly` agent skill, and verify the handshake automatically.

### Agent Skill

Install the companion skill (`skills/specly/SKILL.md`) separately at any time:

```bash
npx skills add https://github.com/howznguyen/specly --skill specly
```

### Claude Code

```bash
claude mcp add specly -- /Applications/Specly.app/Contents/MacOS/Specly --mcp --workspace /path/to/your-collection
```

### Cursor / Antigravity (`mcp.json`)

```json
{
  "mcpServers": {
    "specly": {
      "command": "/Applications/Specly.app/Contents/MacOS/Specly",
      "args": ["--mcp", "--workspace", "/path/to/your-collection"]
    }
  }
}
```

### Codex (`config.toml`)

```toml
[mcp_servers.specly]
command = "/Applications/Specly.app/Contents/MacOS/Specly"
args = ["--mcp", "--workspace", "/path/to/your-collection"]
```

### Standalone CLI (macOS and Linux)

If you built Specly from source (`swift build -c release`), you can also run:

```bash
specly mcp --workspace /path/to/your-collection
```

`--workspace` accepts a Specly collection folder (containing `collection.yaml`), a standalone OpenAPI `.yaml`/`.json` file, or an HTTP(S) server/spec URL. You can also omit `--workspace` and let the agent pass `workspace` per tool call.

## Available Tools

| Tool | Purpose |
| --- | --- |
| `inspect_workspace` | Lists collection metadata, environments, identities, secret variable names (never values), linked OpenAPI spec info, and production write policy. |
| `list_endpoints` | Lists saved requests or OpenAPI operations with filters for `folder`, `method`, `tag`, and `query`. |
| `get_endpoint` | Returns full request details (params, redacted headers, body, auth type, captures, scripts) plus the matched OpenAPI schema summary. |
| `send_request` | Executes a saved request or ad-hoc HTTP call using your chosen `environment` and `identity` (`as`), runs enabled QuickJS scripts and captures, scrubs secrets, and validates the live response against OpenAPI. |
| `check_spec_drift` | Refetches or re-reads the linked OpenAPI spec (ETag / Last-Modified / SHA-256), diffs changes against the previous version, and reports unmapped requests or missing operations. |
| `run_collection` | Runs all requests (or a folder / subset) sequentially with shared run variables and auth sessions, returning a pass/fail summary with OpenAPI findings and `pm.test(...)` counts. |

## Secrets & Keychain Behavior

- **macOS (`Specly.app --mcp`):** Reads directly from the same macOS Keychain service (`dev.specly.secrets`) as Specly.app with the same bundle signature, falling back to environment variables (`EnvironmentSecretStore`) when a key is not in Keychain.
- **macOS CLI (`specly mcp`):** Reads `dev.specly.secrets` via `/usr/bin/security` and falls back to environment variables. Pass `--no-keychain` to use environment variables only.
- **Linux / CI:** Uses `EnvironmentSecretStore` (`$VAR` for environment secrets, `$SPECLY_IDENTITY_<ID>__<VAR>` for identity secrets).

## Safety Flags

| Flag | Default | Effect |
| --- | --- | --- |
| `--workspace <path\|url>` | Auto-detect CWD | Sets the default collection folder, OpenAPI file, or server URL. |
| `--allow-prod-writes` | Off | Permits `POST`/`PUT`/`PATCH`/`DELETE` against environments or hosts classified as production. |
| `--no-keychain` | Off | Disables macOS Keychain lookups and reads secrets exclusively from environment variables. |
