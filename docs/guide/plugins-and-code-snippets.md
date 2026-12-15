# Plugins, Code Snippets & Dynamic Helpers

Specly includes a sandboxed **QuickJS plugin system**, 6 built-in **Code Snippet generators**, **11 Dynamic Template Functions**, and toggleable built-in extensions like **Capture Proxy**.

---

## 1. Two-Tier Plugin Architecture

Specly separates plugins cleanly into two tiers:

| Tier | Where it lives | Examples |
| --- | --- | --- |
| **Built-in Plugins** | Bundled inside `Specly.app` (no extra install needed) | Capture Proxy (`⌥⌘P`), 6 Code Generators (`cURL`, `JS Fetch`, `Node Axios`, `Python Requests`, `Go net/http`, `Swift URLSession`), 11 Dynamic Template Functions |
| **User & Community Plugins** | `~/.specly/plugins/<plugin-id>/` on your Mac | Custom code snippet generators, custom dynamic template helpers (`plugin.yaml` + `index.js`) |

Every QuickJS user plugin runs in a strict sandbox with a **250 ms CPU timeout**, **16 MB heap limit**, and zero filesystem or network access.

---

## 2. Managing Plugins

Open **Settings (`⌘,`) › Plugins** or click the **Plugins (`🧩`)** menu in the main window toolbar to access all active extensions.

![Specly Settings Plugins tab showing built-in and user plugins](images/plugins-settings-dark.png)

From **Settings › Plugins**, you can:

- **Enable or disable built-in plugins** (for example, turning off **Capture Proxy** hides it cleanly from both the toolbar and the **Request** menu).
- **Create Sample Plugin:** scaffolds a working `hello-generator` plugin directly into `~/.specly/plugins/hello-generator/` so you can inspect and customize it immediately.
- **Install from Folder…:** copies any local plugin folder containing a valid `plugin.yaml` manifest into `~/.specly/plugins/`.
- **Reload** or **Uninstall** user plugins without restarting Specly.

---

## 3. Code Snippets (`⌥⌘G`)

Generate idiomatic request code for any endpoint in your workspace:

1. Select a request and press **`⌥⌘G`** (or choose **`Request › Generate Code…`** or click the **`🧩` Plugins** toolbar menu › **Code Snippets…**).
2. Pick a language from the sidebar:
   - **cURL** (`curl`)
   - **JavaScript (`fetch`)**
   - **Node.js (`axios`)**
   - **Python (`requests`)**
   - **Go (`net/http`)**
   - **Swift (`URLSession`)**
   - Plus any enabled custom `code-generator` plugins you installed in `~/.specly/plugins/`.
3. Keep **Mask secrets** checked when pasting into Slack, tickets, or AI chat (tokens render as `{{secretName}}` or `<REDACTED>`). Uncheck it only when running locally in your own terminal.
4. Click **Copy** to put the generated snippet on your clipboard.

![Specly Code Snippets sheet generating request code across languages](images/code-snippets-dark.png)

---

## 4. Dynamic Template Functions (`{{$...}}`)

Use built-in dynamic helpers anywhere templates are expanded (URLs, query parameters, headers, and JSON/text request bodies). Specly evaluates them fresh on every send:

| Template | Output example | Description |
| --- | --- | --- |
| `{{$uuid}}` | `550e8400-e29b-41d4-a716-446655440000` | Random RFC 4122 UUID v4 |
| `{{$timestamp}}` | `1765785600` | Current Unix timestamp in seconds |
| `{{$timestampMs}}` | `1765785600123` | Current Unix timestamp in milliseconds |
| `{{$isoDate}}` | `2026-12-15T08:00:00Z` | Current UTC ISO-8601 timestamp |
| `{{$randomInt(1, 100)}}` | `42` | Random integer between `min` and `max` (inclusive) |
| `{{$randomEmail}}` | `user_a8f2k9@example.test` | Random test email address |
| `{{$randomString(16)}}` | `k9Xm2pQ7vL4nR8wB` | Random alphanumeric string of length `N` |
| `{{$base64(hello:world)}}` | `aGVsbG86d29ybGQ=` | Base64-encoded string |
| `{{$urlEncode(a b&c)}}` | `a%20b%26c` | Percent-encoded URL component |
| `{{$sha256(payload)}}` | `239f59ed55e7...` | Hex-encoded SHA-256 digest |
| `{{$hmacSha256(secret, msg)}}` | `8c1b2e4d9a0f...` | Hex-encoded HMAC-SHA256 signature |

Example request body using dynamic helpers:

```json
{
  "requestId": "{{$uuid}}",
  "sentAt": "{{$isoDate}}",
  "nonce": "{{$randomString(12)}}",
  "amount": "{{$randomInt(10, 500)}}"
}
```

---

## 5. Building Your Own Plugin

A Specly plugin is just a folder with two files: `plugin.yaml` and `index.js`. No Xcode or Swift compilation is required.

### Directory Layout

```text
~/.specly/plugins/httpie-generator/
├── plugin.yaml
└── index.js
```

### `plugin.yaml`

```yaml
id: com.example.httpie-generator
name: HTTPie Generator
version: 1.0.0
description: Generate HTTPie CLI snippets from any Specly request
author: Your Name
capabilities:
  - code-generator
entry: index.js
languages:
  - id: httpie
    label: HTTPie (CLI)
```

### `index.js`

```javascript
export function generateCode(request, languageId) {
  const parts = [`http ${request.method} '${request.url}'`];
  for (const h of request.headers || []) {
    parts.push(`'${h.name}:${h.value}'`);
  }
  if (request.body) {
    return `echo '${request.body.replace(/'/g, "'\\''")}' | ${parts.join(" \\\n  ")}`;
  }
  return parts.join(" \\\n  ");
}
```

Drop the folder into `~/.specly/plugins/` (or use **Settings › Plugins › Install from Folder…**), click **Reload**, and **HTTPie (CLI)** appears immediately in **Code Snippets (`⌥⌘G`)**.

---

Next: [**Local Capture Proxy (HTTP/HTTPS Inspector)**](capture-proxy.md) · [**Migrating from Postman, Bruno & Yaak**](migrate-from-postman-bruno-yaak.md)
