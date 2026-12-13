# Contributing to Specly

Thanks for your interest in contributing to Specly!

## Development Setup

### Core Package & Tests (macOS & Linux)

```bash
swift test
```

Tests that hit external networks are opt-in via environment variables; default `swift test` runs completely offline against local fixtures in `fixtures/` and loopback servers.

### macOS App

Install [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`), generate the project, and build:

```bash
cd App
xcodegen generate
xcodebuild -project Specly.xcodeproj -scheme Specly -configuration Debug -derivedDataPath build build
```

`App/Specly.xcodeproj` is generated from `App/project.yml` and is git-ignored. Always edit `App/project.yml` rather than checking in `.xcodeproj` changes.

## Architecture Rules

Please keep the module boundaries defined in [ARCHITECTURE.md](ARCHITECTURE.md):

1. `SpeclyCore` must not depend on any other Specly target.
2. No target in `Package.swift` may import `AppKit`, `SwiftUI`, `CloudKit`, `Security`, or `CoreServices`. Platform integrations belong in `App/` behind protocols defined in `SpeclyCore`.
3. `SpeclyHTTP` and `SpeclyOpenAPI` do not depend on each other. Orchestration that combines both belongs in `App/Specly/Live` or the CLI.
4. Keep behaviour pinned by language-neutral fixtures in `fixtures/` whenever adding or fixing core/import/validation logic.
5. Respect macOS accessibility settings (`Reduce Motion`, `Reduce Transparency`, `Increase Contrast`) and both Light and Dark appearances for UI changes.

## Pull Requests

- Keep PRs focused and small where possible.
- Use clear, conventional commit titles (e.g. `feat(openapi): ...`, `fix(app): ...`).
- Run `swift test` (and build `App/` if touching macOS UI) before opening a PR.

## Contributor License Agreement (CLA)

Specly is dual-licensed under [GNU AGPL-3.0](LICENSE) and a [Commercial License](COMMERCIAL-LICENSE.md).

By submitting a pull request, patch, issue attachment, or other contribution to this repository, you confirm that:

1. Your contribution is your original work (or you have the legal right to submit it under these terms).
2. You retain copyright ownership of your contribution.
3. You grant the Specly project maintainers a perpetual, worldwide, non-exclusive, irrevocable, royalty-free copyright and patent license to use, reproduce, modify, distribute, and **sublicense your contribution under both [GNU AGPL-3.0](LICENSE) and commercial/proprietary licenses** (including official signed macOS distributions and Pro/Team editions).

This grant ensures Specly can remain open source while sustainably funding ongoing development through commercial licenses and official builds.
