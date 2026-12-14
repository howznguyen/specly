# Collection Runner & CLI (`specly run`)

Run an entire collection or folder sequentially, chain captures and session cookies across steps, validate every response against your OpenAPI spec, execute QuickJS `pm.test` assertions, and export CI-ready JUnit XML, JSON, or Markdown reports. There are no accounts and no monthly run limits.

![Collection Runner live execution with OpenAPI drift detection](images/collection-runner-dark.png)

---

## 1. Running in the macOS App

Open the Collection Runner from any open workspace or collection:

- Press **`⇧⌘R`** or choose **`Request › Run Collection…`** from the menu bar.
- Right-click the collection header or any folder in the sidebar and choose **Run Collection…** or **Run Folder…**.

### Configuration Options

| Control | What it does |
| --- | --- |
| **Scope** | Run `All Requests` in the workspace or target a single folder |
| **Env** | Select the active environment (`local`, `staging`, `production`) |
| **Identity (`as`)** | Run under a specific configured identity with its own login flow and cookie jar |
| **Iterations** | Repeat the sequence `N` times (automatically overridden when a data file is loaded) |
| **Data File…** | Load a `.csv` or `.json` array file to inject per-iteration variables into `{{variable}}` placeholders |
| **Stop on failure** | Halt immediately on the first HTTP 4xx/5xx error, failed `pm.test`, or OpenAPI schema mismatch |

Press **Run** (`⌘↩`) to start. Every row streams live results as requests complete, and the KPI strip tracks **Passed**, **Failed**, **OpenAPI Mismatches**, **Script Tests**, and total **Duration**.

Click any completed row to inspect:

- **Checks:** OpenAPI schema findings, `pm.test` pass/fail assertions, and `console.log` output.
- **Response:** Redacted response body preview.
- **Headers:** Redacted response headers.
- **Copy for AI:** Copies a secret-redacted Markdown bug report for the selected request.

Use **Export** in the top bar to copy a full Markdown summary or save **JUnit XML** / **JSON** reports to disk.

---

## 2. Data-Driven Iterations (CSV & JSON)

Supply a CSV file with a header row or a JSON array of objects so each iteration runs with fresh variables:

```csv
sku,expectedPrice
sku_09,29.00
sku_14,42.50
```

```json
[
  { "sku": "sku_09", "expectedPrice": 29.0 },
  { "sku": "sku_14", "expectedPrice": 42.5 }
]
```

Reference columns or keys anywhere in URLs, headers, bodies, or scripts (`{{sku}}`, `pm.variables.get("expectedPrice")`).

---

## 3. Running from the CLI & CI (`specly run`)

The `specly` CLI uses the exact same cross-platform `SpeclyRunner` engine and builds on both macOS and Linux.

```bash
specly run ./my-api \
  --env staging \
  --folder Users \
  --iterations 2 \
  --delay-ms 100 \
  --stop-on-failure \
  --format junit \
  --out test-results/specly-junit.xml
```

### CLI Flags

| Flag | Description |
| --- | --- |
| `<collection-path>` | Path to the collection directory containing `collection.yaml` |
| `--folder <path>` | Restrict execution to a specific folder |
| `--env <name>` | Environment name to resolve variables against |
| `--as <identity>` | Identity name for auth flows and cookies |
| `--iterations <n>` | Number of sequential iterations (default `1`) |
| `--delay-ms <n>` | Delay in milliseconds between requests (default `0`) |
| `--data <file.csv\|file.json>` | Data-driven CSV or JSON array file |
| `--stop-on-failure` | Abort the run after the first failing step |
| `--allow-prod-writes` | Explicitly allow write methods (`POST`, `PUT`, `PATCH`, `DELETE`) on production environments |
| `--no-scripts` | Skip QuickJS Pre/Post scripts |
| `--no-spec-check` | Skip OpenAPI response schema validation |
| `--no-keychain` | Read secrets from environment variables only (skip macOS Keychain lookup) |
| `--format pretty\|json\|markdown\|junit` | Output format (default `pretty`) |
| `--out <file>` | Write the formatted report to a file |

### Exit Codes

- **`0`:** All requests succeeded, all `pm.test` assertions passed, and zero OpenAPI mismatches were found.
- **`1`:** One or more requests failed, returned an assertion error, or drifted from the OpenAPI schema.
- **`2`:** Invalid CLI arguments or failed to load the collection/data file.

### Secret Safety & Production Write Guard

- On macOS, `specly run` checks the macOS Keychain first and falls back to environment variables (`SPECLY_SECRET_*` or matching variable names). On Linux CI, it reads environment variables directly.
- All secrets and sensitive headers (`Authorization`, `Cookie`, `Set-Cookie`, `X-API-Key`, AWS signing keys) are redacted before writing JSON, Markdown, or JUnit XML reports.
- Write requests targeting production environments are blocked by default unless `--allow-prod-writes` is passed.

---

Next: [**Response Preview & Response Diff**](response-preview-and-diff.md)
