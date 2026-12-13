# OpenAPI Validation, Drift & Timeline

Specly keeps your OpenAPI 3.0, OpenAPI 3.1, or Swagger 2.0 specification attached to your workspace so every response is automatically verified against the contract.

## 1. Live Response Validation

When you press **`⌘↩`** to send a request backed by an OpenAPI operation, Specly validates the HTTP status code and JSON response body against the matching response schema and shows a live status strip above the response body:

- **Green (`Matches spec`)** — status code, required fields, types, formats, and enums match the schema.
- **Red / Amber (`N spec mismatches` / warnings)** — lists every violation and highlights the exact offending lines directly inside the JSON viewer.

![Live OpenAPI validation showing 3 mismatches inline and Copy for AI toast](images/spec-validation-drift.png)

### Actions on the Spec Check Strip

| Button | What it does |
| --- | --- |
| **Spec** | Switches directly to the **Spec** tab to inspect the expected schema definition for this operation |
| **Ignore / Show** | Temporarily hides the current finding set for this endpoint without modifying your spec; click **Show** anytime to restore |
| **Copy** | Copies the structured findings list to your clipboard |
| **Compare** (`⇧⌘D`) | Opens the full side-by-side **Spec Drift** comparison window |

---

## 2. Side-by-Side Compare (`⇧⌘D`)

Click **Compare** or press **`⇧⌘D`** (`Request › Spec Drift for Response`) to open a dedicated field-by-field comparison window showing **All**, **Mismatches**, **Warnings**, and **Matches** side by side (`Spec says` vs `Actual`).

![Side-by-side Spec Drift Compare window](images/compare-drift.png)

From the inspector pane on the right, you can copy either the exact JSON field path or a ready-to-share backend bug report.

---

## 3. Copy for AI

Click **Copy for AI** in the response toolbar to export a concise, secret-redacted Markdown report containing:

- HTTP method, URL, status code, and timing breakdown
- Every OpenAPI schema mismatch (expected vs actual)
- The relevant response body snippet with Authorization headers and secret values automatically redacted

Paste the output straight into Claude Code, Codex, Cursor, or a GitHub issue so your coding agent has exact reproduction context without leaking credentials.

---

## 4. Tracking Spec Changes & Three-Way Rebase

When your backend updates `openapi.json`, Specly refetches efficiently using conditional HTTP headers (`ETag`, `Last-Modified`, and SHA-256 content hashing) and surfaces a **Spec changed** review banner in the toolbar.

![Spec changed review sheet showing NEW, EDIT, and GONE operations](images/spec-changed-rebase.png)

Specly classifies changes clearly before writing anything:

- **NEW** — creates a new request prefilled with a sample body from the schema.
- **EDIT** — updates parameters and schemas using a **three-way rebase** that preserves your custom headers, variables, and manual edits.
- **GONE** — moves removed endpoints into an `Archived` folder instead of deleting your files or scripts.

---

## 5. HTTP/2 Timing Waterfall & Wire Inspector (`⇧⌘T`)

Click the timing bar or press **`⇧⌘T`** (`Request › Show Timeline`) to inspect every SwiftNIO transport phase:

- **Phase timings:** DNS lookup, TCP connect, TLS handshake, Send request, Wait for server (TTFB), and Download response.
- **Request as sent (byte for byte):** exact wire headers and body (with Keychain secrets masked).
- **Connection details:** negotiated protocol (`HTTP/2 · TLS 1.3 · h2 (ALPN)` or `HTTP/1.1`), resolved IP, TLS certificate & expiry, connection reuse status, and system proxy.

![HTTP/2 Timing Waterfall and byte-for-byte wire inspector](images/http-timeline.png)

---

Next: [**Collections, YAML & Variables →**](collections-and-yaml.md)
