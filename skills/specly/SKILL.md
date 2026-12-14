---
name: specly
description: Use Specly MCP to inspect API collections and OpenAPI specs, send authenticated live HTTP requests without ever reading secrets, validate responses against OpenAPI schemas, detect spec drift after backend changes, and run collection checks.
---

# Specly MCP Workflow

Use the `specly` MCP server whenever you need to verify a live API, debug a failing endpoint, or check whether backend changes drifted from an OpenAPI 3.0/3.1 or Swagger 2.0 spec.

## Why use Specly MCP instead of raw curl

- **No secret leakage:** Credentials stay in the user's macOS Keychain (or CI env vars) and are applied inside Specly. Response headers, cookies, tokens, and echoed secrets are scrubbed before output reaches your context.
- **Automatic OpenAPI validation:** Every `send_request` and `run_collection` call automatically validates the live response status, content type, and JSON body against the linked OpenAPI schema and returns exact JSON pointer findings.
- **Production write safety:** `POST`, `PUT`, `PATCH`, and `DELETE` against production environments are blocked by default unless the user explicitly launched Specly MCP with `--allow-prod-writes`.

## Standard Loop

1. **Discover the workspace first:**
   Call `inspect_workspace` (pass `workspace` if the server was not started with `--workspace`). Read the available `environments`, `identities`, and linked `openapi` status.
2. **Find the endpoint:**
   Call `list_endpoints` (filter by `folder`, `method`, `tag`, or `query`), then `get_endpoint` to inspect parameters, body templates, and the matched OpenAPI schema.
3. **Send and verify:**
   Call `send_request` with `endpoint` (or ad-hoc `method` + `url`), choosing `environment` (prefer `local` or `staging`) and `identity` (`as`, e.g. `admin` or `member`).
   - Check `spec_validation.matches_spec` and `spec_validation.findings`.
   - When `findings` is non-empty, fix either the backend handler or the OpenAPI schema so they agree, then re-run `send_request` until `matches_spec` is `true`.
4. **Detect spec drift after backend edits:**
   Call `check_spec_drift` to re-fetch or re-read the OpenAPI spec (ETag / SHA-256), inspect added/removed/changed operations, and see which collection requests are unmapped or missing.
5. **Run regression checks:**
   Call `run_collection` (optionally scoped to a `folder` or `endpoints` list) to execute chained captures, enabled QuickJS `pm.test(...)` scripts, and OpenAPI contract checks in one pass.

## Guardrails

- Never ask the user to paste raw bearer tokens, passwords, or API keys into chat if an environment/identity secret is already configured in Specly.
- Never attempt to work around a blocked production write by switching to raw `curl`; ask the user first or target `local`/`staging`.
