# Local Capture Proxy (HTTP/HTTPS Inspector)

Specly ships with a built-in **Local Capture Proxy** (Proxyman-style) powered by SwiftNIO. Intercept HTTP and HTTPS traffic from curl, Node.js, Python, Go, mobile simulators, or your browser, validate live traffic against your open **OpenAPI spec**, override responses with **Map Local**, and save any captured call straight into your collection.

> **Plugin toggle:** Capture Proxy is registered as a built-in plugin. You can enable or disable it anytime in **Settings (`⌘,`) › Plugins**.

---

## 1. Opening & Starting the Proxy

Open the Capture Proxy window using any of these shortcuts:

- Keyboard: **`⌥⌘P`**
- Toolbar: click **Plugins (`🧩`) › Capture Proxy…**
- Menu bar: **`Request › Capture Proxy…`**

![Specly Local Capture Proxy inspecting live traffic with OpenAPI drift validation](images/capture-proxy-dark.png)

1. Choose a local listen port (default **`8888`** -> `127.0.0.1:8888`).
2. Click **Start** to begin listening on loopback `127.0.0.1`.
3. Point any HTTP client at `http://127.0.0.1:8888`:

```bash
# Quick test with curl
curl -x http://127.0.0.1:8888 http://localhost:3000/items/featured

# Node.js / Python / Go / CLI tools
export HTTP_PROXY=http://127.0.0.1:8888
export HTTPS_PROXY=http://127.0.0.1:8888
```

---

## 2. Inspecting HTTPS Traffic (Local Root CA)

To inspect encrypted `https://` requests and responses instead of tunneling them blindly:

1. Toggle **HTTPS Decryption** on in the Capture Proxy toolbar.
   - Specly generates a private **ECDSA P-256 Root CA** locally on your Mac (`Specly Local Proxy CA`) and mints short-lived per-host leaf certificates on the fly. The private key never leaves your machine.
2. Export the Root CA certificate from the Capture Proxy **Certificate / CA** button.
3. Trust the certificate on macOS (or pass it to `curl --cacert` / `NODE_EXTRA_CA_CERTS`):
   - **Per-command (safest for dev):**
     ```bash
     export NODE_EXTRA_CA_CERTS=~/Downloads/specly-proxy-ca.pem
     curl --cacert ~/Downloads/specly-proxy-ca.pem -x http://127.0.0.1:8888 https://api.example.com/health
     ```
   - **System-wide on macOS:** open the exported `.pem` / `.cer` in **Keychain Access**, add it to **login** keychain, double-click **Specly Local Proxy CA**, expand **Trust**, and set **When using this certificate** to **Always Trust**.
4. When **HTTPS Decryption** is off, `CONNECT` tunnels pass through end-to-end without MITM decryption.

---

## 3. Live OpenAPI Drift Detection on Captured Traffic

If you have an OpenAPI-backed workspace open in Specly while Capture Proxy is running, Specly automatically matches every captured request path and method against your loaded OpenAPI schema:

- Captured rows show live OpenAPI badges (**Matches spec** or **N drift findings**).
- Click any captured exchange and open the **OpenAPI** inspector tab to see exact type mismatches, missing required fields, or undeclared enum values without manually replaying the call.
- This is ideal when debugging an iOS app, web frontend, or microservice that talks to your backend: just route its traffic through `127.0.0.1:8888` and watch schema drift appear live.

---

## 4. Map Local Rules (Mock Any Endpoint Locally)

Need to test how your frontend or mobile app handles an error or an unreleased API response without modifying the server?

1. Open the **Map Local** panel inside Capture Proxy.
2. Add a rule matching a host/path pattern (for example `*/items/featured` or `api.example.com/v1/profile`).
3. Choose a local JSON/text file (or inline status code + body + `Content-Type`).
4. Enable the rule. Matching requests are intercepted and answered immediately from your local file while all other traffic continues to the real upstream server.

---

## 5. Saving & Sharing Captured Exchanges

From any captured row in the detail pane, use the top action buttons:

- **Save:** converts the captured request (method, URL, headers, query params, body) directly into a request in your active Specly collection.
- **cURL:** copies a clean `curl` command to your clipboard.
- **Copy for AI:** exports a redacted Markdown summary (method, URL, status, headers, body, plus any OpenAPI drift findings with `Authorization` / `Cookie` / API keys automatically masked) ready to paste into Claude Code, Cursor, Antigravity, or Codex.

---

Next: [**Migrating from Postman, Bruno & Yaak**](migrate-from-postman-bruno-yaak.md) · [**Plugins & Code Snippets**](plugins-and-code-snippets.md)
