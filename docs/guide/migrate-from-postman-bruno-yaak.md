# Migrating from Postman, Bruno & Yaak to Specly

Switching your team or personal API workspace to Specly takes just a few minutes. Specly stores collections as plain `format: 1` YAML files in Git, keeps secrets strictly in **macOS Keychain**, and automatically extracts hardcoded hosts into `{{baseUrl}}` environments.

---

## Quick Comparison

| Capability | Postman | Bruno | Yaak | Specly |
| --- | --- | --- | --- | --- |
| **Runtime** | Electron | Electron | Tauri (WebView) | Native Swift 6 + AppKit/SwiftUI + SwiftNIO |
| **Account / Cloud** | Required for sync | Optional | Optional | Zero account, zero telemetry |
| **Git Storage** | Proprietary cloud / big JSON | `.bru` custom DSL | SQLite / JSON export | Plain `format: 1` YAML in Git |
| **Secrets** | Cloud / local vault | `.env` / secret vars | Encrypted workspace | **macOS Keychain** (never written to YAML) |
| **OpenAPI** | One-time import | One-time import | One-time import | **Live validation on every send + 3-way rebase** |
| **Collection Runner** | Capped on free tier | Unlimited (`bru run`) | Limited | Unlimited UI (`⇧⌘R`) + CLI (`specly run`) |
| **Scripting** | `pm.*` (Node/JS) | `bru.*` (JS) | Plugins | Sandboxed QuickJS + Chai (`pm.*` & `specly.*`) |

![Specly Import Sheet supporting Postman, cURL, and OpenAPI with automatic baseUrl extraction](images/import-postman-dark.png)

---

## 1. Migrating from Postman

Specly has a native **Postman v2.0 / v2.1** importer that preserves your folder tree, requests, GraphQL queries, auth settings, variables, and scripts.

### Step 1: Export from Postman

1. In Postman, hover over your collection in the sidebar, click **`⋯` › Export**.
2. Choose **Collection v2.1 (recommended)** and save the `.json` file.
3. *(Optional)* If you use Postman Environments, go to **Environments**, click **`⋯` › Export** on each environment (`local`, `staging`, `production`) to save its `.json` file.

### Step 2: Import into Specly

1. Open Specly and press **`⇧⌘I`** (`File › Import…`), or click **Import…** on the Welcome screen.
   - *Shortcut:* You can also right-click any exported Postman `.json` file in Finder and choose **Open With › Specly**.
2. Stay on the **Postman** tab and select your exported collection `.json` file.
3. *(Optional)* Attach an exported Postman environment `.json` file if you have one.
4. Keep **Extract common host to `{{baseUrl}}`** enabled:
   - If your Postman requests had hardcoded URLs like `https://api.example.com/v1/users`, Specly automatically rewrites them to `{{baseUrl}}/v1/users` and creates a `baseUrl` variable so switching between `dev`, `staging`, and `prod` works immediately.
5. Choose a destination folder (for example `api-collection/` inside your Git repository) and review the **Import Report**.

### Step 3: Review the Import Report & Secrets

Before writing a single file to disk, Specly shows an **Import Report** listing:

- Total folders and requests imported.
- Any secrets detected in headers/auth (stripped from YAML so you never accidentally commit tokens to Git).
- Imported **Pre-request** and **Test** scripts (`pm.test`, `pm.expect`, `pm.environment.set`, `pm.response.json()`).
  - **Safety rule:** Imported scripts are saved in a **disabled** state so third-party code never runs automatically on first send. Open a request's **Scripts** tab to review and toggle them on when ready.

### Step 4: Add Secrets & Switch Environments

1. Press **`⌥⌘V`** (or click **`{}`** in the toolbar) to open **Variables** and enter your API keys/tokens as **Secret** variables (stored exclusively in **macOS Keychain**).
2. Click the **Environment** pill in the top-left toolbar (or press **`⌘E`**) to switch environments or click **New Environment…** to add `local`, `staging`, or `production` with different `baseUrl` values.

---

## 2. Migrating from Bruno

Both Bruno and Specly are local-first and Git-friendly, so moving a Bruno workspace to Specly is straightforward.

### Path A: Full Collection Migration via Postman v2.1 Export (Recommended)

Bruno can export any collection directly to Postman v2.1 JSON, which Specly imports natively with full folder structure, headers, bodies, and auth:

1. In **Bruno**, open your collection, click **`⋯` (Collection menu) › Export**.
2. Choose **Postman Collection** and save the `.json` file.
3. In **Specly**, press **`⇧⌘I`** (`File › Import…`) › **Postman** tab and select the exported `.json`.
4. Leave **Extract common host to `{{baseUrl}}`** enabled and choose your target folder.
5. Review the **Import Report** and click **Import**.

### Path B: OpenAPI-First Migration (Best if your backend has Swagger/OpenAPI)

If your Bruno collection was originally generated from an OpenAPI / Swagger file, import the spec directly into Specly instead so you get **live schema validation** out of the box:

1. Press **`⇧⌘I`** (`File › Import…`) and switch to the **OpenAPI** tab.
2. Select your local `openapi.yaml` / `openapi.json` (or first open a live server with **`⌘O`** and then choose **`File › Save as Collection…`** `⌥⌘S`).
3. Specly generates a complete `format: 1` YAML collection where:
   - Every endpoint URL uses `{{baseUrl}}/path`.
   - Every `servers:` entry in your OpenAPI spec becomes its own environment file under `environments/*.yaml`.
   - The spec stays linked in `files/` so every **Send** validates response types, required fields, and enums live.

### Path C: Copying Individual Requests via cURL

For quick one-off requests from Bruno:

1. In Bruno, open a request › **Generate Code › Shell - cURL** › Copy.
2. In Specly, press **`⇧⌘I`** › **cURL** tab, paste, and click **Import**.

### Bruno to Specly Concept Mapping

| Bruno | Specly equivalent |
| --- | --- |
| `collection.bru` + `*.bru` files | `collection.yaml` + `requests/**/*.yaml` (`format: 1`) |
| `environments/*.bru` | `environments/*.yaml` |
| `vars:secret` / `.env` | **macOS Keychain** (`⌥⌘V` Variables panel) |
| `bru.getEnvVar("token")` | `pm.environment.get("token")` or `specly.env.get("token")` |
| `bru.setEnvVar("token", v)` | `pm.environment.set("token", v)` or `specly.env.set("token", v)` |
| `res.getBody()` / `res.getStatus()` | `pm.response.json()` / `pm.response.code` |
| `bru run` (CLI) | `specly run <collection> --env <name> --junit report.xml` |

---

## 3. Migrating from Yaak

Yaak workspaces can be migrated to Specly in three simple ways depending on how your API is organized:

### Path A: Export via OpenAPI / Postman Format (Whole Workspace)

1. If your backend already serves or commits an **OpenAPI 3.0 / 3.1** or **Swagger 2.0** spec, use **`⇧⌘I` › OpenAPI** in Specly (or **`⌘O`** to open your local dev server directly and **`⌥⌘S`** to save as a YAML collection). This is the fastest way to get every endpoint, environment, and live contract checking in one step.
2. If you exported a **Postman v2.1** JSON collection (from Yaak or your shared team repo), import it directly via **`⇧⌘I` › Postman** in Specly with automatic `{{baseUrl}}` extraction.

### Path B: Import Requests via cURL (Zero Setup)

For custom requests in Yaak that are not in an OpenAPI spec:

1. In Yaak, right-click any request (or open its menu) and choose **Copy as cURL**.
2. In Specly, press **`⇧⌘I`** › **cURL** tab, paste the command, and import it directly into your active collection (preserving method, URL, headers, query parameters, auth header, and JSON/form body).

### Path C: Capture Live Traffic with Specly Capture Proxy

Have a complex workspace or running app with dozens of calls?

1. Open Specly's **Capture Proxy (`⌥⌘P`)** and start it on `127.0.0.1:8888`.
2. Point Yaak's proxy setting (or your app) at `http://127.0.0.1:8888` and trigger your requests.
3. Click **Save** on any captured request in Specly to turn it into a clean YAML request file immediately.

### Yaak to Specly Template & Feature Mapping

| Yaak | Specly equivalent |
| --- | --- |
| `${[ uuid.v4() ]}` | `{{$uuid}}` |
| `${[ timestamp() ]}` | `{{$timestamp}}` / `{{$isoDate}}` |
| `${[ response.body(...) ]}` | **Captures** tab (JSONPath capture from previous response into a run variable) |
| `${[ hash.sha256(...) ]}` | `{{$sha256(text)}}` / `{{$hmacSha256(key, text)}}` |
| `${[ base64.encode(...) ]}` | `{{$base64(text)}}` |
| Folder / Workspace environments | `environments/*.yaml` + Toolbar Environment menu (`⌘E`) |
| Encrypted workspace secrets | **macOS Keychain** (`⌥⌘V`, never stored in YAML) |

---

## 4. 5-Minute Post-Migration Checklist

Once your collection is open in Specly:

1. **Test one request (`⌘↩`):** verify `{{baseUrl}}` resolves to your active environment and secrets resolve from macOS Keychain.
2. **Add environments (`⌘E`):** click the Environment pill in the top-left toolbar › **New Environment…** to add `local`, `staging`, and `production`. Mark production environments so **Production Write Guard** protects destructive `POST`/`PUT`/`PATCH`/`DELETE` calls.
3. **Link your OpenAPI spec (optional, highly recommended):** drop your `openapi.yaml` / `openapi.json` into the collection's `files/` folder (or open via `⌘O`) to enable live schema validation on every response.
4. **Run the whole suite (`⇧⌘R`):** open **Collection Runner** to verify every migrated endpoint passes in one shot, or run `specly run ./my-collection --env staging --junit results.xml` in CI.
5. **Commit clean YAML to Git:** run `git status` and verify your collection contains only clean, readable YAML files with zero leaked secrets.
6. **Connect your AI coding agent (optional):** open **Settings (`⌘,`) › MCP** to install the Specly MCP server into Claude Code, Cursor, Antigravity, or Codex in one click.

---

Back to: [**Specly User Guide Index**](README.md) · [**Quickstart & Shortcuts**](quickstart.md)
