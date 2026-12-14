# Network, Proxy, mTLS & Cookies

Configure outbound HTTP/HTTPS and SOCKS5 proxies, per-host mTLS client certificates, SSL verification controls for local self-signed servers, and inspect or edit session cookies directly inside Specly.

---

## 1. Network & TLS Settings

Open **Settings (`⌘,`) › Network & TLS** to configure global transport behavior for outgoing SwiftNIO requests.

![Settings Network and TLS panel](images/settings-network-tls-dark.png)

### SSL / TLS Verification

- **Verify SSL certificates** is **ON** by default and rejects untrusted, expired, or mismatched server certificates.
- Turn it **OFF** only when testing `localhost` or internal development servers with self-signed certificates.

### Outbound Proxy (HTTP / HTTPS & SOCKS5)

Select a proxy mode in the **Proxy** card:

- **Off:** requests connect directly to the target server.
- **HTTP / HTTPS:** routes plain HTTP via forward proxy and establishes an HTTP `CONNECT` tunnel before the TLS handshake for `https://` URLs.
- **SOCKS5:** routes traffic through a SOCKS5 proxy (RFC 1928) with optional username/password authentication (RFC 1929).

Proxy credentials are stored in the **macOS Keychain** and redacted from wire logs, timelines, and exports. Use **Bypass hosts** (comma-separated, supporting exact hosts, `localhost`, `127.0.0.1`, `.internal.local`, and `*.corp.example`) to send local traffic directly without going through the proxy.

### Client Certificates (mTLS) & Custom CA

Click **+ Add Certificate…** to configure mutual TLS authentication per host:

- **Host pattern:** exact hostname, `.domain.com`, or `*.domain.com`, plus an optional port.
- **Certificate format:** either a `.pem` certificate + `.pem` private key pair, or a `.p12` (PKCS#12) bundle.
- **Passphrase:** stored securely in the macOS Keychain.
- **Custom CA (optional):** attach a `.pem` CA bundle when your server uses a private internal certificate authority.

Connection pooling isolates connections by proxy and TLS/mTLS configuration so authenticated sockets are never cross-reused across different hosts or certificates.

---

## 2. Cookie Manager UI

Each Specly identity maintains its own isolated `CookieJar` that automatically stores `Set-Cookie` headers and sends matching cookies on subsequent requests.

Open the **Cookie Manager** anytime via:

- Keyboard shortcut **`⌥⌘K`**
- Menu bar **`Request › Cookies…`**
- The **Cookies** button in the toolbar or request bar (showing the live cookie count for the active session)

![Cookie Manager grouped by domain with attribute badges](images/cookie-manager-dark.png)

### What You Can Do

- **Filter & browse by domain:** select **All Domains** or pick a single host in the left sidebar, and search by domain, name, value, or path.
- **Inspect cookie flags:** view `Session` / expiry, `HttpOnly`, `Secure`, `Host-only`, and `SameSite` badges at a glance.
- **Add, Edit, Copy, or Delete:** click **+ Add Cookie** to inject test session cookies manually, edit existing values/attributes inline, copy values to clipboard, delete individual cookies, clear one domain, or **Clear All**.

---

Back to: [**Specly User Guide Index**](README.md)
