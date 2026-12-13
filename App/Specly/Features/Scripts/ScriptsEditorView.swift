import SpeclyCore
import SwiftUI

/// Pre-request and Post-response (Tests) JavaScript script editor in the Request pane.
struct ScriptsEditorView: View {
    @Bindable var model: AppModel
    @SwiftUI.Environment(Theme.self) private var theme
    @State private var phase: Script.Listen = .test

    private struct Snippet: Identifiable {
        let id: String
        let title: String
        let targetPhase: Script.Listen
        let code: String
    }

    private static let snippets: [Snippet] = [
        Snippet(
            id: "status-200",
            title: String(localized: "Status 200"),
            targetPhase: .test,
            code: """
            pm.test("Status is 200", () => {
              pm.response.to.have.status(200);
            });
            """
        ),
        Snippet(
            id: "assert-json",
            title: String(localized: "Assert JSON field"),
            targetPhase: .test,
            code: """
            pm.test("Response contains expected field", () => {
              const data = pm.response.json();
              pm.expect(data).to.have.property("id");
            });
            """
        ),
        Snippet(
            id: "save-token",
            title: String(localized: "Save token to env"),
            targetPhase: .test,
            code: """
            const data = pm.response.json();
            if (data && data.token) {
              pm.environment.set("token", data.token);
            }
            """
        ),
        Snippet(
            id: "timestamp-header",
            title: String(localized: "Add timestamp header"),
            targetPhase: .prerequest,
            code: """
            pm.request.headers.upsert({
              key: "X-Request-Timestamp",
              value: String(Date.now())
            });
            """
        ),
    ]

    private var activeScript: Script? {
        model.currentScript(for: phase)
    }

    private var sourceText: String {
        activeScript?.exec.joined(separator: "\n") ?? ""
    }

    private var hasCode: Bool {
        !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isEnabled: Bool {
        activeScript?.enabled ?? true
    }

    private var showsDisabledBanner: Bool {
        hasCode && !isEnabled
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            headerBar

            if showsDisabledBanner {
                disabledBanner
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            snippetBar

            codeEditor

            footerBar
        }
        .motion(Motion.fast, value: showsDisabledBanner)
        .motion(Motion.fast, value: phase)
    }

    // MARK: - Header & Phase Switcher

    private var headerBar: some View {
        HStack(spacing: Space.s) {
            SpeclySegmented(
                selection: $phase,
                items: [
                    .init(
                        value: .prerequest,
                        title: String(localized: "Pre-request"),
                        count: phaseCount(.prerequest),
                        tone: phaseTone(.prerequest)
                    ),
                    .init(
                        value: .test,
                        title: String(localized: "Post-response (Tests)"),
                        count: phaseCount(.test),
                        tone: phaseTone(.test)
                    ),
                ],
                compact: true
            )
            .fixedSize()

            Spacer(minLength: Space.s)

            Toggle(isOn: enabledBinding) {
                Text("Enabled")
                    .font(Typo.callout.weight(.medium))
                    .foregroundStyle(isEnabled ? Palette.ink.color : Palette.muted.color)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(!hasCode && activeScript == nil)
            .help(isEnabled
                  ? String(localized: "This script runs automatically on Send")
                  : String(localized: "Disabled — enable to run on Send"))
        }
    }

    private func phaseCount(_ listen: Script.Listen) -> Int? {
        guard let script = model.currentScript(for: listen),
              !script.exec.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return nil
        }
        return 1
    }

    private func phaseTone(_ listen: Script.Listen) -> Tone {
        guard let script = model.currentScript(for: listen),
              !script.exec.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return .neutral
        }
        return script.enabled ? .ok : .warn
    }

    // MARK: - Imported / Disabled Banner

    private var disabledBanner: some View {
        HStack(spacing: Space.s) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.warn.color)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Imported disabled — enable to run")
                    .font(Typo.callout.weight(.semibold))
                    .foregroundStyle(Palette.warn.color)
                Text("Scripts imported from Postman stay off until you review and enable them.")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.muted.color)
            }

            Spacer(minLength: Space.s)

            Button("Enable") {
                withMotion(Motion.fast) {
                    setEnabled(true)
                }
            }
            .buttonStyle(.specly(.secondary, size: .small))
            .fixedSize()
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.s)
        .speclyCard(fill: Palette.warnSoft.color, stroke: Palette.warn.color.opacity(0.3))
    }

    // MARK: - Quick Insert Snippets

    private var snippetBar: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.xs) {
                SectionLabel(text: String(localized: "Quick snippets"))
                Spacer(minLength: 0)
                if hasCode {
                    Button {
                        withMotion(Motion.fast) {
                            model.updateCurrentScript(nil, for: phase)
                        }
                    } label: {
                        Text("Clear")
                            .font(Typo.caption.weight(.medium))
                    }
                    .buttonStyle(.specly(.ghost, size: .small))
                    .help("Clear this script")
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.xs) {
                    ForEach(orderedSnippets) { snippet in
                        Button {
                            insertSnippet(snippet)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "plus")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(theme.accent.base.color)
                                Text(snippet.title)
                                    .font(Typo.caption.weight(.medium))
                            }
                        }
                        .buttonStyle(.specly(.secondary, size: .small))
                        .fixedSize()
                        .help(snippet.code)
                    }
                }
                .padding(.vertical, 1)
            }
        }
    }

    /// Shows snippets tailored to the active phase first, while keeping all 4 accessible in one click.
    private var orderedSnippets: [Snippet] {
        let primary = Self.snippets.filter { $0.targetPhase == phase }
        let secondary = Self.snippets.filter { $0.targetPhase != phase }
        return primary + secondary
    }

    // MARK: - Monospace Code Editor

    private var codeEditor: some View {
        TemplateField(
            text: sourceBinding,
            placeholder: editorPlaceholder,
            json: false,
            multiline: true,
            variables: false,
            fontSize: 12.5,
            lookup: { _ in .runtime("") },
            accessibilityLabel: phase == .prerequest
                ? String(localized: "Pre-request JavaScript editor")
                : String(localized: "Post-response test JavaScript editor")
        )
        .padding(Space.xs)
        .frame(minHeight: 240)
        .speclyCard(
            fill: Palette.codeBackground.color,
            stroke: showsDisabledBanner ? Palette.warn.color.opacity(0.4) : Palette.line.color
        )
        .opacity(showsDisabledBanner ? 0.85 : 1)
    }

    private var editorPlaceholder: String {
        switch phase {
        case .prerequest:
            return "// Runs before sending (pm.* or specly.*)\n// pm.request.headers.upsert({ key: \"X-Trace\", value: \"1\" });\n// pm.environment.set(\"nonce\", String(Date.now()));"
        case .test:
            return "// Runs after response arrives (pm.* or specly.* + Chai)\n// pm.test(\"Status is 200\", () => pm.response.to.have.status(200));\n// pm.expect(pm.response.json()).to.have.property(\"id\");"
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        let inherited = model.inheritedEnabledScriptCount(for: phase)
        return VStack(alignment: .leading, spacing: Space.xs) {
            if inherited > 0 {
                HStack(spacing: Space.xs) {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.system(size: 10))
                        .foregroundStyle(theme.accent.base.color)
                    Text(inherited == 1
                         ? String(localized: "1 inherited collection/folder script also runs before this script.")
                         : String(localized: "\(inherited) inherited collection/folder scripts also run before this script."))
                        .font(Typo.caption)
                        .foregroundStyle(Palette.muted.color)
                }
            }
            HStack(spacing: Space.s) {
                Text(phase == .prerequest
                     ? "API: pm.request, pm.environment, pm.collectionVariables, pm.variables, console (alias: specly.*)"
                     : "API: pm.test, pm.expect (Chai), pm.response, pm.environment, console (alias: specly.*)")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.faint.color)
                    .lineLimit(2)
                Spacer(minLength: Space.s)
                Text("QuickJS-NG sandbox")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.faint.color)
                    .fixedSize()
            }
        }
    }

    // MARK: - Bindings & Mutations

    private var sourceBinding: Binding<String> {
        Binding(
            get: { sourceText },
            set: { newValue in
                let lines = newValue.components(separatedBy: "\n")
                if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    model.updateCurrentScript(nil, for: phase)
                } else {
                    let enabled = activeScript?.enabled ?? true
                    model.updateCurrentScript(Script(listen: phase, enabled: enabled, exec: lines), for: phase)
                }
            }
        )
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { isEnabled },
            set: { newValue in
                withMotion(Motion.fast) {
                    setEnabled(newValue)
                }
            }
        )
    }

    private func setEnabled(_ enabled: Bool) {
        guard var script = activeScript else { return }
        script.enabled = enabled
        model.updateCurrentScript(script, for: phase)
    }

    private func insertSnippet(_ snippet: Snippet) {
        let target = snippet.targetPhase
        if phase != target {
            withMotion(Motion.fast) { phase = target }
        }
        let existing = model.currentScript(for: target)
        let currentSource = existing?.exec.joined(separator: "\n") ?? ""
        let trimmed = currentSource.trimmingCharacters(in: .whitespacesAndNewlines)
        let updated = trimmed.isEmpty ? snippet.code : currentSource + "\n\n" + snippet.code
        let enabled = existing?.enabled ?? true
        model.updateCurrentScript(
            Script(listen: target, enabled: enabled, exec: updated.components(separatedBy: "\n")),
            for: target
        )
    }
}
