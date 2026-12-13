# Pre & Post-Request Scripts

Specly includes an embedded, sandboxed JavaScript engine (`SpeclyScript`) powered by **QuickJS-NG** and **Chai**, supporting both Postman-compatible `pm.*` and `specly.*` APIs.

## 1. Execution Model & Sandbox Safety

Open the **Scripts** tab on any request, folder, or collection to toggle between **Pre-request** and **Post-response** scripts.

### Execution Order

When you send a request (`⌘↩`), enabled scripts run in deterministic hierarchy order:

1. **Pre-request:** Collection → Folder(s) → Request *(before variables are finalized and sent over SwiftNIO)*
2. **HTTP Request / Response**
3. **Post-response (Tests):** Collection → Folder(s) → Request

### Security Sandbox

Every script executes inside an isolated QuickJS-NG runtime:

- **No filesystem, network, or OS bindings** — only standard ECMAScript intrinsics + Chai + `pm` / `specly` + `console`.
- **Hard CPU time limit:** `1000 ms` per script (infinite loops terminate cleanly without hanging the UI).
- **Hard heap memory cap:** `64 MB` per runtime.
- **Scoped execution:** top-level `const` / `let` declarations never leak across runs.
- **Imported Postman scripts start disabled by default:** when you import a Postman collection, scripts are preserved safely with an **Imported disabled** banner and a **1-click Enable** button so untrusted scripts never run unexpectedly.

---

## 2. Available API Reference (`pm.*` & `specly.*`)

`specly` is an alias for `pm` — use whichever style you prefer.

### Variables

| API | Description |
| --- | --- |
| `pm.environment.get(key)` / `.set(key, val)` / `.unset(key)` / `.has(key)` / `.toObject()` / `.replaceIn(str)` | Read and mutate active environment variables |
| `pm.collectionVariables.get(key)` / `.set(key, val)` / `.unset(key)` / `.has(key)` / `.toObject()` / `.replaceIn(str)` | Read and mutate collection variables |
| `pm.variables.get(key)` / `.set(key, val)` / `.unset(key)` / `.has(key)` / `.toObject()` / `.replaceIn(str)` | Resolved lookup across `local → environment → collection`; writes to `local` scope |
| `pm.globals` | Alias for `pm.environment` |

### Request (`pm.request`)

Mutable in **Pre-request** scripts; read-only in **Post-response** scripts.

| API | Description |
| --- | --- |
| `pm.request.url` | Get or override the request URL |
| `pm.request.method` | Get or override the HTTP method (auto-uppercased) |
| `pm.request.body` | Get or override the request body (string, `{ raw: "..." }`, or JSON object) |
| `pm.request.headers.get(name)` / `.has(name)` / `.toObject()` / `.all()` / `.each(fn)` | Inspect request headers (case-insensitive lookup) |
| `pm.request.headers.upsert(name, value)` / `.add(name, value)` / `.remove(name)` | Mutate request headers in pre-request scripts (also accepts `{ key, value }` or `"Key: Value"`) |

### Response (`pm.response` — Post-response only)

| API | Description |
| --- | --- |
| `pm.response.code` | Numeric HTTP status code (e.g. `200`) |
| `pm.response.status` | Reason phrase (e.g. `"OK"`) |
| `pm.response.responseTime` | Total response time in milliseconds |
| `pm.response.headers.get(name)` / `.has(name)` / `.toObject()` / `.all()` / `.each(fn)` | Read-only response headers |
| `pm.response.text()` | Raw response body as string |
| `pm.response.json()` | Parsed JSON body |
| `pm.response.to.have.status(codeOrText)` | Chai assertion on status code or status text |
| `pm.response.to.have.header(name [, value])` | Chai assertion on response header presence and optional value |
| `pm.response.to.have.jsonBody([nestedPath])` | Chai assertion that body is valid JSON (and optionally has nested property path) |
| `pm.response.to.be.ok` | Chai assertion that status is in `200...299` |
| `pm.response.to.be.json` | Chai assertion that body parses as valid JSON |

### Tests & Logging

| API | Description |
| --- | --- |
| `pm.test(name, fn)` | Runs a named test block and records pass/fail status, Chai error message, and duration |
| `pm.expect(value)` | Full **Chai** `expect` assertion library |
| `console.log` / `.info` / `.warn` / `.error` | Writes structured entries to the **Script Results** console log |

---

## 3. Common Examples

### Pre-request: Add a Dynamic Trace Header

```javascript
const traceId = `req-${Date.now()}`;
specly.request.headers.upsert("X-Trace-Id", traceId);
specly.variables.set("lastTraceId", traceId);
console.log("Sending with trace:", traceId);
```

### Post-response: Assert Status & Capture Token

```javascript
pm.test("returns 200 OK with access token", () => {
  pm.response.to.have.status(200);
  pm.response.to.be.json;
  const data = pm.response.json();
  pm.expect(data).to.have.property("access_token");
  pm.environment.set("accessToken", data.access_token);
});
```

After running, open the **Scripts** response tab to review the pass/fail summary pill, Chai failure diffs, secret-redacted variable mutations, and Console logs.

---

Next: [**Auth, Uploads & Imports →**](auth-uploads-import.md)
