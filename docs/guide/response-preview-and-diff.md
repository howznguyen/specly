# Response Preview & Response Diff

Inspect rich media responses directly inside Specly without exporting files, and compare any two responses side by side with structured JSON path diffs, unified line diffs, header diffs, and latency deltas.

---

## 1. Native Response Preview (HTML, Image, SVG & PDF)

Whenever an endpoint returns HTML, an image, vector SVG, or a PDF document, Specly automatically adds a **Preview** mode next to **Pretty** and **Raw** in the Response Body pane.

### HTML Preview (Sandboxed `WKWebView`)

![Sandboxed HTML Response Preview](images/response-preview-html-dark.png)

- Renders HTML error pages (such as 502/404 gateway pages), OAuth screens, and HTML endpoints cleanly inside a sandboxed `WKWebView`.
- **JavaScript is blocked by default** and unsolicited external navigation is prevented so inspecting untrusted responses stays safe.
- Toggle **Allow JS** explicitly in the preview bar if you want scripts enabled for the current response, or click **Save Copy…** to export the raw payload.

### Image & Vector SVG Preview

![Vector SVG Response Preview over transparency grid](images/response-preview-svg-dark.png)

- Supports **PNG, JPEG, GIF, WebP, TIFF, BMP, ICO** (via native `NSImage`) and **SVG** (`image/svg+xml`).
- Renders over a Light/Dark-aware checkerboard canvas so transparent assets and icons remain clearly visible.
- Includes **Fit**, **100%**, zoom in/out (`-` / `+`), pixel dimension & byte-size metadata, and **Save Copy…**.

### PDF Preview (`PDFKit`)

- Renders `application/pdf` responses using native macOS `PDFKit` with page count, zoom controls, and **Save Copy…**.
- Malformed or truncated binary responses fall back gracefully to a calm status view instead of crashing.

---

## 2. Response Diff (Compare Responses)

Every completed response is stored in an in-memory rolling snapshot buffer (with sensitive headers and tokens redacted). You can compare consecutive runs of the same endpoint or compare responses across environments (for example `local` vs `staging`).

![Compare Responses sheet with Semantic JSON diff](images/response-diff-dark.png)

### How to Compare Two Responses

1. Send a request once.
2. Optional: click the **Pin Baseline** button in the response header bar to lock this response as your baseline (useful before switching environments or deploying a backend fix).
3. Send the request again (or switch environments and send), then click **Compare…**.

### Diff Views

| Mode | Best for |
| --- | --- |
| **Semantic JSON** | Structured comparison by JSONPath (`$.price`, `$.tags[2]`, `$.inStock`) with color-coded `~ MOD`, `! TYPE`, `+ ADD`, and `- DEL` badges |
| **Unified Diff** | Line-by-line text comparison with left/right line numbers for JSON, XML, HTML, or plain text |
| **Headers** | Case-insensitive sorted diff of added, removed, and changed response headers |

The top KPI strip shows **Status**, **Latency delta**, **Payload Size delta**, **Body changes**, and **Header changes**. Use the swap button to flip Baseline and Current, or click **Copy Diff** to copy a redacted Markdown summary ready for PR comments or AI coding agents.

---

Next: [**Network, Proxy, mTLS & Cookies**](network-proxy-cookies.md)
