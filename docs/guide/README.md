# Specly User Guide

Welcome to the Specly documentation. Specly is a native macOS API client that keeps your OpenAPI spec live next to every request, stores collections as plain YAML files in Git, and runs completely locally with zero cloud accounts or telemetry.

## Guide Contents

| Guide | What you will learn |
| --- | --- |
| [**1. Quickstart & Shortcuts**](quickstart.md) | Installing Specly, running the built-in offline playground, Live Mode vs Collection Mode, Finder integration, and full keyboard shortcuts |
| [**2. OpenAPI Validation, Drift & Timeline**](openapi-and-drift.md) | Auto-discovering specs (`⌘O`), reading inline mismatches, Compare (`⇧⌘D`), Copy for AI, 3-way spec rebase, and inspecting HTTP/2 timings (`⇧⌘T`) |
| [**3. Collections, YAML & Variables**](collections-and-yaml.md) | `format: 1` YAML structure in Git, environments, response captures, live FSEvents reload, and macOS Keychain secrets |
| [**4. GraphQL, SSE & WebSocket**](graphql-sse-websocket.md) | GraphQL Query + Schema Explorer, live AI/LLM SSE token streaming (`Combined Text`), and the bidirectional WebSocket workbench |
| [**5. Pre & Post Scripts**](scripts.md) | Writing sandboxed JavaScript (`pm.*` & `specly.*`) with Chai assertions, mutating requests, and enabling imported Postman scripts |
| [**6. Collection Runner & CLI**](collection-runner.md) | Sequential collection & folder runs (`⇧⌘R`), CSV/JSON data-driven iterations, live OpenAPI checks, JUnit XML export, and `specly run` in CI |
| [**7. Response Preview & Diff**](response-preview-and-diff.md) | Native HTML (sandboxed), Image, SVG & PDF previews plus side-by-side Semantic JSON, Unified, and Header Response Diff |
| [**8. Auth, Uploads & Imports**](auth-uploads-import.md) | Identities, OAuth 2.0 PKCE, AWS Signature v4, streamed file uploads, S3/R2/GCS presigned URLs, Production Write Guard, and Postman / Paw / cURL import |
| [**9. Network, Proxy, mTLS & Cookies**](network-proxy-cookies.md) | SSL verification toggle, HTTP/HTTPS CONNECT & SOCKS5 proxy, per-host mTLS client certificates (`.pem`/`.p12`), and Cookie Manager UI (`⌥⌘K`) |
| [**10. Plugins, Code Snippets & Dynamic Helpers**](plugins-and-code-snippets.md) | Sandboxed QuickJS plugins (`~/.specly/plugins/`), 6 built-in Code Generators (`⌥⌘G`), 11 Dynamic Template Functions (`{{$uuid}}`, `{{$hmacSha256}}`...), and plugin authoring |
| [**11. Local Capture Proxy (HTTP/HTTPS Inspector)**](capture-proxy.md) | Proxyman-style local HTTP/HTTPS MITM proxy (`⌥⌘P`), local ECDSA Root CA, live OpenAPI drift on captured traffic, Map Local, Save to Collection, and Copy for AI |
| [**12. Migrating from Postman, Bruno & Yaak**](migrate-from-postman-bruno-yaak.md) | Complete step-by-step migration guides from Postman, Bruno, and Yaak to Specly with automatic `{{baseUrl}}` extraction, Keychain secrets, and concept mapping |
| [**13. MCP Server for AI Agents**](mcp.md) | Connect Claude Code, Cursor, Antigravity, and Codex via `Specly --mcp` / `specly mcp` with Keychain auth, live OpenAPI checks, spec drift, and zero secret leakage |

---

*Looking for module boundaries, design rules, or contributor guidelines instead? See [ARCHITECTURE.md](../../ARCHITECTURE.md) and [CONTRIBUTING.md](../../CONTRIBUTING.md).*
