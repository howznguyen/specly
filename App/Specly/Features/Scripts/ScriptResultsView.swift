import SpeclyCore
import SpeclyScript
import SwiftUI

/// Displays Pre-request and Post-response script test results, Chai errors,
/// applied variable changes (secret-like values redacted), and Console output.
struct ScriptResultsView: View {
    let summary: ScriptRunSummary?
    var editScripts: (() -> Void)? = nil

    var body: some View {
        if let summary, summary.hasOutput {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    summaryHeader(summary)

                    if let err = summary.prerequestError {
                        scriptErrorCard(phase: .prerequest, message: err)
                    }
                    if let err = summary.testError {
                        scriptErrorCard(phase: .test, message: err)
                    }

                    if !summary.tests.isEmpty {
                        testsSection(summary.tests)
                    }

                    if !summary.variableChanges.isEmpty {
                        variableChangesSection(summary.variableChanges)
                    }

                    if !summary.logs.isEmpty {
                        consoleSection(summary.logs)
                    }
                }
                .padding(Space.l)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            emptyState
        }
    }

    // MARK: - Summary Pill Header

    private func summaryHeader(_ summary: ScriptRunSummary) -> some View {
        HStack(spacing: Space.s) {
            StatusPill(
                tone: summary.pillTone,
                text: summary.pillText,
                systemImage: summary.pillTone == .ok ? "checkmark" : summary.pillTone == .bad ? "xmark" : "terminal",
                showsDot: false,
                monospacedDigits: true
            )
            .fixedSize()

            Text(verbatim: TimelinePhase.format(summary.totalDurationMs))
                .font(Typo.digits(11))
                .foregroundStyle(Palette.faint.color)

            Spacer(minLength: Space.s)

            if let editScripts {
                Button("Edit scripts", action: editScripts)
                    .buttonStyle(.specly(.secondary, size: .small))
                    .fixedSize()
            }
        }
    }

    // MARK: - Script Runtime Error

    private func scriptErrorCard(phase: Script.Listen, message: String) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.s) {
                Image(systemName: "exclamationmark.octagon.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.bad.color)
                    .accessibilityHidden(true)
                TagBadge(
                    text: phase == .prerequest ? String(localized: "PRE-REQUEST") : String(localized: "POST-RESPONSE"),
                    tone: .bad
                )
                Text("Script error")
                    .font(Typo.heading)
                    .foregroundStyle(Palette.bad.color)
                Spacer(minLength: 0)
            }
            Text(verbatim: message)
                .font(Typo.codeSmall)
                .foregroundStyle(Palette.ink.color)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .speclyCard(fill: Palette.badSoft.color, stroke: Palette.bad.color.opacity(0.3))
    }

    // MARK: - Test Assertions

    private func testsSection(_ tests: [ScriptTestResult]) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                SectionLabel(text: String(localized: "Tests"))
                Text(verbatim: "\(tests.filter(\.passed).count)/\(tests.count)")
                    .font(Typo.digits(11, weight: .medium))
                    .foregroundStyle(Palette.faint.color)
                Spacer(minLength: 0)
            }

            VStack(spacing: 0) {
                ForEach(Array(tests.enumerated()), id: \.offset) { index, test in
                    VStack(alignment: .leading, spacing: Space.xs) {
                        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                            Image(systemName: test.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(test.passed ? Palette.ok.color : Palette.bad.color)
                                .accessibilityLabel(test.passed ? String(localized: "Passed") : String(localized: "Failed"))

                            Text(verbatim: test.name)
                                .font(Typo.body.weight(.medium))
                                .foregroundStyle(Palette.ink.color)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)

                            Spacer(minLength: Space.s)

                            if test.durationMs > 0 {
                                Text(verbatim: TimelinePhase.format(test.durationMs))
                                    .font(Typo.digits(11))
                                    .foregroundStyle(Palette.faint.color)
                            }
                        }

                        if let error = test.error, !error.isEmpty {
                            Text(verbatim: error)
                                .font(Typo.codeSmall)
                                .foregroundStyle(Palette.bad.color)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, Space.s)
                                .padding(.vertical, Space.xs + Space.xxs)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    Palette.badSoft.color,
                                    in: RoundedRectangle(cornerRadius: Radius.xs, style: .continuous)
                                )
                                .padding(.leading, 20)
                        }
                    }
                    .padding(.horizontal, Space.m)
                    .padding(.vertical, Space.s + Space.xxs)

                    if index < tests.count - 1 {
                        Divider().overlay(Palette.line.color)
                    }
                }
            }
            .speclyCard()
        }
    }

    // MARK: - Variable Changes

    private func variableChangesSection(_ changes: [ScriptRunSummary.AppliedVariableChange]) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                SectionLabel(text: String(localized: "Variable changes"))
                Text(verbatim: "\(changes.count)")
                    .font(Typo.digits(11, weight: .medium))
                    .foregroundStyle(Palette.faint.color)
                Spacer(minLength: 0)
            }

            VStack(spacing: 0) {
                ForEach(Array(changes.enumerated()), id: \.element.id) { index, change in
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        Text(verbatim: change.displayKey)
                            .font(Typo.codeSmall.weight(.semibold))
                            .foregroundStyle(Palette.jsonKey.color)
                            .textSelection(.enabled)

                        if let displayValue = change.displayValue {
                            Text(verbatim: "=")
                                .font(Typo.codeSmall)
                                .foregroundStyle(Palette.faint.color)
                            Text(verbatim: displayValue)
                                .font(Typo.codeSmall)
                                .foregroundStyle(change.redacted ? Palette.muted.color : Palette.ink.color)
                                .lineLimit(2)
                                .truncationMode(.tail)
                                .textSelection(.enabled)
                            if change.redacted {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(Palette.faint.color)
                                    .help("Secret-like variable value is redacted")
                                    .accessibilityLabel("Redacted secret value")
                            }
                        } else {
                            TagBadge(text: String(localized: "UNSET"), tone: .warn)
                        }

                        Spacer(minLength: Space.s)

                        Text(change.phase == .prerequest ? String(localized: "pre-request") : String(localized: "post-response"))
                            .font(Typo.caption)
                            .foregroundStyle(Palette.faint.color)
                    }
                    .padding(.horizontal, Space.m)
                    .padding(.vertical, Space.s)

                    if index < changes.count - 1 {
                        Divider().overlay(Palette.line.color)
                    }
                }
            }
            .speclyCard()
        }
    }

    // MARK: - Console Output

    private func consoleSection(_ logs: [ScriptRunSummary.TaggedLogEntry]) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                SectionLabel(text: String(localized: "Console"))
                Text(verbatim: "\(logs.count)")
                    .font(Typo.digits(11, weight: .medium))
                    .foregroundStyle(Palette.faint.color)
                Spacer(minLength: 0)
            }

            VStack(spacing: 0) {
                ForEach(Array(logs.enumerated()), id: \.element.id) { index, entry in
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        TagBadge(
                            text: entry.level.rawValue.uppercased(),
                            tone: logTone(entry.level)
                        )
                        .fixedSize()

                        Text(verbatim: entry.message)
                            .font(Typo.codeSmall)
                            .foregroundStyle(logForeground(entry.level))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)

                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, Space.m)
                    .padding(.vertical, 6)

                    if index < logs.count - 1 {
                        Divider().overlay(Palette.line.color)
                    }
                }
            }
            .speclyCard(fill: Palette.codeBackground.color)
        }
    }

    private func logTone(_ level: ScriptLogEntry.Level) -> Tone {
        switch level {
        case .log, .info: .neutral
        case .warn: .warn
        case .error: .bad
        }
    }

    private func logForeground(_ level: ScriptLogEntry.Level) -> Color {
        switch level {
        case .log, .info: Palette.ink.color
        case .warn: Palette.warn.color
        case .error: Palette.bad.color
        }
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: Space.m) {
            Image(systemName: "checklist")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(Palette.faint.color)
                .accessibilityHidden(true)
            Text("No script results for this response")
                .font(Typo.callout)
                .foregroundStyle(Palette.muted.color)
            if let editScripts {
                Button("Open Scripts editor", action: editScripts)
                    .buttonStyle(.specly(.secondary, size: .small))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
