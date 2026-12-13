# Security Policy

## Security Model

Specly is designed to be local-first:

- Collections are stored as plain YAML files on disk.
- Secrets (API keys, passwords, OAuth tokens, refresh tokens) are routed to `SecretStore` (macOS Keychain in the desktop app, environment variables in CI) and must never be written into collection YAML files.
- `Copy for AI` and `Copy as cURL` redact secret values by default.
- Specly sends no telemetry, analytics, or crash reports.

## Reporting a Vulnerability

If you find a security issue—especially around secret storage, redaction, TLS/certificate verification, OAuth loopback handling, or file parsing—please **do not** open a public GitHub issue.

Instead, report it privately via **GitHub Security Advisories** ("Report a vulnerability" in the repository's Security tab) with:

- A description of the vulnerability and its potential impact.
- Minimal steps to reproduce (or a test fixture).
- Affected version / commit hash and OS version.

We will acknowledge receipt promptly and work with you on a fix and coordinated disclosure.
