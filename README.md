<p align="center">
  <img src="docs/assets/icon.png" alt="Specly" width="116" height="116" />
</p>

<h1 align="center">Specly</h1>

<p align="center">
  <strong>The native macOS API client that knows your spec.</strong><br />
  Live OpenAPI 3.1 validation · GraphQL · SSE &amp; WebSocket · Sandboxed Scripts · Local YAML in Git.
</p>

<p align="center">
  <a href="https://mac.knowns.dev/specly"><img src="https://img.shields.io/badge/website-mac.knowns.dev%2Fspecly-135F52.svg" alt="Website: mac.knowns.dev/specly" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0%20%7C%20Commercial-135F52.svg" alt="License: AGPL-3.0 | Commercial" /></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-informational.svg" alt="macOS 14+" />
  <img src="https://img.shields.io/badge/Swift-6.0-F05138.svg" alt="Swift 6.0" />
  <img src="https://img.shields.io/badge/core-macOS%20%26%20Linux-555.svg" alt="Core builds on macOS and Linux" />
</p>

<p align="center">
  <img src="docs/assets/banner-hero.png" alt="Specly: Native Mac API client that knows your spec" width="100%" />
</p>

---

## Why Specly

Most API clients treat your OpenAPI spec as a one-time import file. Specly keeps your spec live next to every request:

- **Live OpenAPI 3.0 / 3.1 & Swagger 2.0 validation:** every response is checked against your schema on send, highlighting type mismatches, missing required fields, and enum violations inline in the JSON body.
- **Spec discovery & drift tracking:** point Specly at `localhost:3000` or a local OpenAPI file; refetch with conditional GET (`ETag` / `Last-Modified` / SHA-256), inspect diffs, and three-way rebase saved requests onto updated operations.
- **Plain YAML collections in Git:** collections are readable `format: 1` YAML files (`schemas/collection.v1.json`) with live FSEvents reload and conflict resolution. No proprietary cloud database, no login, zero telemetry.
- **Native MCP server (`SpeclyMCP`) for AI coding agents:** connect Claude Code, Cursor, Antigravity, Codex, or Windsurf in one click from Onboarding or **Settings (`⌘,`) -> MCP**. Agents can inspect workspaces, send authenticated requests using your macOS Keychain without ever seeing secret values, validate responses against OpenAPI, detect spec drift, and run collections, with production writes blocked by default. Includes a companion [Agent Skill](skills/specly/SKILL.md).
- **Copy for AI:** export a redacted Markdown bug report (request, status, timings, exact schema mismatches, and response body) in one click to paste into an AI coding assistant or issue tracker.
- **SSE & WebSocket streaming:** real-time Server-Sent Events viewer over SwiftNIO with incremental frame streaming and an AI/LLM delta **Combined Text** view (OpenAI, Anthropic, Gemini, `[DONE]`), plus a bidirectional `ws://` / `wss://` WebSocket workbench with custom headers, ping/pong, and JSON frame preview.
- **First-class GraphQL:** dedicated Query + Variables split editor (`type: graphql` in YAML), multi-operation selector, live `__schema` introspection with a searchable Schema Explorer, and native Postman GraphQL import.
- **Sandboxed Pre/Post-request scripts:** embedded QuickJS-NG + Chai runtime (`SpeclyScript`) with `pm.*` and `specly.*` APIs, hard CPU timeout & memory limits, live request mutation, Chai test result summaries, secret-redacted variable updates, and 1-click enablement for imported Postman scripts.
- **Collection Runner & CLI (`SpeclyRunner` + `specly run`):** run full collections or folders sequentially with chained captures, per-identity sessions, CSV/JSON data-driven iterations, QuickJS `pm.test` assertions, live OpenAPI contract checks, JUnit XML / JSON / Markdown export, and zero monthly run limits.
- **Response Preview & Response Diff:** render HTML (sandboxed `WKWebView` with JS blocked by default), PNG/JPEG/GIF/WebP images, vector SVG, and PDFs natively, and compare any two responses side by side with Semantic JSON path diffs, Unified line diffs, header diffs, and baseline pinning.
- **Built for real auth, proxies & mTLS:** identities with per-identity cookie jars + Cookie Manager UI (`⌥⌘K`), login flows, 401 refresh + retry, OAuth 2.0 (Client Credentials, Auth Code + PKCE, OIDC discovery), AWS Signature v4 (header & presigned query), HTTP/HTTPS CONNECT and SOCKS5 proxies, per-host mTLS client certificates (`.pem`/`.p12` + custom CA), SSL verification toggle, macOS Keychain secret storage, and streamed multipart/file uploads over SwiftNIO (HTTP/1.1, TLS, HTTP/2 ALPN, Happy Eyeballs).
- **Import from Postman, Paw / RapidAPI, and cURL:** previews a full import report before writing files, keeps secrets out of YAML, and supports round-trip Copy as cURL.
- **Native macOS speed:** AppKit + SwiftUI with Liquid Glass (macOS 26+) and material/solid fallbacks (macOS 14-15), fast 5 MB+ JSON viewer with code folding and RFC 9535 JSONPath filtering, and a Production Write Guard (`hold-to-confirm`).

<details>
<summary>Light & Dark Screenshots (Main Workspace & Built-in Offline Onboarding)</summary>
<br />
<p align="center">
  <img src="docs/screenshots/main-light.png" alt="Specly main workspace (Light mode)" width="49%" />
  <img src="docs/screenshots/main-dark.png" alt="Specly main workspace (Dark mode)" width="49%" />
</p>
<p align="center">
  <img src="docs/screenshots/onboarding-dark.png" alt="Specly onboarding hero" width="49%" />
  <img src="docs/screenshots/onboarding-live-dark.png" alt="Specly built-in offline OpenAPI demo" width="49%" />
</p>
</details>

---

<p align="center">
  <img src="docs/assets/demo.gif" alt="Specly walkthrough: interactive offline onboarding, OpenAPI discovery, live schema drift detection, GraphQL introspection, AI SSE streaming, and WebSocket echo" width="100%" />
</p>

## Getting Started

### Download (macOS Apple Silicon)

Install the latest release in one command (downloads the `.dmg`, verifies SHA-256, copies `Specly.app` to `/Applications`, and clears the unsigned preview quarantine flag):

```bash
curl -fsSL https://mac.knowns.dev/specly/install.sh | bash
```

Or download the `.dmg` manually from [**mac.knowns.dev/specly**](https://mac.knowns.dev/specly) / [**GitHub Releases**](https://github.com/howznguyen/specly/releases/latest) and drag **Specly** to **Applications**.

> **Manual install note (unsigned preview build):** Because `v0.x` preview releases are ad-hoc signed (not yet notarized with an Apple Developer ID), macOS Gatekeeper may show *"Specly is damaged and can't be opened"* after downloading from a browser. Clear the quarantine flag once after copying to `/Applications`:
> ```bash
> xattr -cr /Applications/Specly.app
> ```

### Build from Source

#### Prerequisites

- **macOS app:** macOS 14+ (Sonoma or newer), Xcode 16+ (Swift 6.0+), and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
- **Core package & CLI (macOS or Linux):** Swift 6.0+ toolchain

#### Build & Run the macOS App

```bash
git clone https://github.com/howznguyen/specly.git
cd specly

# Generate the Xcode project from App/project.yml
cd App
xcodegen generate

# Build the Debug app
xcodebuild -project Specly.xcodeproj -scheme Specly -configuration Debug -derivedDataPath build build

# Launch Specly
open build/Build/Products/Debug/Specly.app
```

On first launch, Specly includes a built-in offline sample API (`127.0.0.1`) so you can try live OpenAPI validation and mismatch detection with zero setup or internet connection. You can replay it anytime from **Help › Show Welcome Tour**.

#### Build & Test the Swift Core Package (macOS & Linux)

```bash
# Run the full cross-platform test suite (SpeclyCore, SpeclyHTTP, SpeclyOpenAPI, SpeclyAuth, SpeclyImport, SpeclyScript, SpeclyMCP)
swift test

# Build the CLI executable
swift build --product specly
```

---

## Project Architecture

Specly is structured as one cross-platform Swift package plus a native macOS app in `App/`:

| Target | Responsibility |
| --- | --- |
| `SpeclyCore` | Domain model (`Body.graphql`, `Script`, collections), `format: 1` YAML I/O, GraphQL operation parser & `__schema` introspection decoder, variable resolution, JSONPath (RFC 9535), JSON formatter/minifier, reload diffing, response captures, platform protocols (`SecretStore`, `FileWatcher`, `SyncProvider`). Zero dependencies on other Specly targets. |
| `SpeclyHTTP` | `HTTPTransport` protocol and SwiftNIO implementation (HTTP/1.1, HTTP/2 ALPN, TLS, Happy Eyeballs, phase timings, cookie jars, streamed file/multipart & GraphQL bodies, incremental `SSEClient` + `SSEParser`, bidirectional `WebSocketClient`). |
| `SpeclyOpenAPI` | OpenAPI 3.0/3.1 & Swagger 2.0 parser, spec discovery, conditional refetch, spec diff, three-way request rebaser, parameter checks, and live response validation. |
| `SpeclyAuth` | Request preview, identity auth sessions, login flows, 401 refresh/retry, OAuth 2.0 Client Credentials & Authorization Code + PKCE (loopback listener + OIDC discovery). |
| `SpeclyImport` | Postman v2.0/v2.1 (including GraphQL bodies & scripts), Paw / RapidAPI (`.paw`), and cURL importers + `Copy as cURL` exporter with pre-write `ImportReport`. |
| `SpeclyScript` | Sandboxed QuickJS-NG (`CQuickJS`) + Chai runtime for pre-request and post-response scripts (`pm.*` & `specly.*`) with hard CPU time and memory limits. |
| `SpeclyMCP` | Model Context Protocol (MCP) JSON-RPC 2.0 server over stdio (`Specly --mcp` and `specly mcp`) with 6 API tools, secret scrubbing, and default Production Write Guard. |
| `App/` | Native macOS AppKit + SwiftUI client linking the package targets above. |

See [ARCHITECTURE.md](ARCHITECTURE.md) for module boundaries, design rules, and language-neutral fixture details (`fixtures/`).

---

## User Guide

Read the illustrated step-by-step guides in [**`docs/guide/`**](docs/guide/README.md):

- [**Quickstart & Keyboard Shortcuts**](docs/guide/quickstart.md): install, offline playground, Live vs Collection Mode, Finder integration
- [**OpenAPI Validation, Drift & Timeline**](docs/guide/openapi-and-drift.md): inline mismatches, Compare (`⇧⌘D`), Copy for AI, 3-way rebase, HTTP/2 waterfall (`⇧⌘T`)
- [**Collections, YAML & Variables**](docs/guide/collections-and-yaml.md): `format: 1` YAML in Git, FSEvents reload, response captures, macOS Keychain secrets
- [**GraphQL, SSE & WebSocket**](docs/guide/graphql-sse-websocket.md): GraphQL Schema Explorer, AI SSE Combined Text streaming, WebSocket workbench
- [**Pre & Post Scripts**](docs/guide/scripts.md): sandboxed QuickJS-NG + Chai runtime, `pm.*` & `specly.*` API reference
- [**Auth, Uploads & Imports**](docs/guide/auth-uploads-import.md): Identities, OAuth 2.0 PKCE, streamed & S3/R2/GCS presigned uploads, Postman/Paw/cURL import
- [**MCP Server for AI Agents**](docs/guide/mcp.md): 1-click setup for Claude Code, Cursor, Antigravity, Codex, and Windsurf, Keychain auth with zero secret leakage, Production Write Guard, and [Agent Skill](skills/specly/SKILL.md)

---

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| `⌘O` | Open server (`localhost` or local OpenAPI file) |
| `⌘K` | Quick switch to any endpoint by method or path |
| `⌘↩` | Send request & validate response against spec |
| `⇧⌘D` | Compare spec drift for response |
| `⇧⌘T` | Show HTTP timing waterfall & wire request |
| `⇧⌘O` | Open collection folder |
| `⇧⌘I` | Import from Postman, Paw, or cURL |
| `⌘N` / `⇧⌘N` | New request / New empty collection |

See the [full shortcut reference](docs/guide/quickstart.md#4-keyboard-shortcuts) for JSON folding, JSONPath filtering, environments, and variables.

---

## Roadmap

Specly `v0.2` ships live OpenAPI validation, native MCP server (`SpeclyMCP`) with 1-click AI client install, SSE & WebSocket streaming, GraphQL + introspection, and sandboxed Pre/Post scripts. Upcoming milestones:

- **Signed & notarized macOS releases** (`.dmg` + Homebrew Cask)
- **CLI CI runner (`specly check` / `specly run`):** headless batch execution with JUnit / Markdown spec-drift reports
- **Mock server & Spec health:** instant OpenAPI mock server + schema completeness scoring
- **gRPC & Protobuf:** reflection-first unary and streaming calls over `grpc-swift`

---

## Contributing

Contributions are welcome! Please read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull request.

## Security

If you discover a security vulnerability (such as secret leakage, Keychain handling issues, or TLS/HTTP parsing bugs), please follow [SECURITY.md](SECURITY.md) instead of opening a public issue.

## License & Commercial Use

Specly is **dual-licensed** under the **[GNU Affero General Public License v3.0 (AGPL-3.0)](LICENSE)** and a **[Commercial License](COMMERCIAL-LICENSE.md)**.

- **Using Specly as a developer tool** (personally or at work) places **no license restrictions** on your APIs, repositories, or applications. Building from source under AGPL-3.0 is always free.
- **Commercial / Pro / Enterprise use:** official signed & notarized macOS releases, team features, or embedding/redistributing Specly without AGPL-3.0 obligations are available under a [Commercial License](COMMERCIAL-LICENSE.md).
- All third-party dependencies (`swift-nio`, `Yams`, `swift-json-schema`, `swift-crypto`, `QuickJS-NG`, `Chai`) use permissive MIT / Apache-2.0 licenses.
