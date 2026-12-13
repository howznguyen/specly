import SpeclyCore
import SpeclyImport
import SwiftUI

/// Shown once, after the first Postman import: where each Postman idea lives in Specly, what became of the
/// collection's scripts, and what is not here yet. Open Variables goes on to the Variables panel.
struct ComingFromPostman: View {
    let report: ImportReport
    let folder: String
    var canOpenVariables: Bool
    var openVariables: () -> Void
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text("Coming from Postman").font(Typo.title)
                Text(verbatim: summary)
                    .font(Typo.callout).foregroundStyle(Palette.muted.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    mapping
                    if !report.scripts.isEmpty { scripts }
                    notYet
                }
            }
            .frame(maxHeight: 460)
            HStack {
                Spacer()
                Button("Open Variables", action: openVariables)
                    .buttonStyle(.speclySecondary)
                    .disabled(!canOpenVariables)
                    .help(canOpenVariables ? String(localized: "Variables of the open API, at every level") : String(localized: "Open an API first"))
                Button("Done", action: onClose).buttonStyle(.speclyPrimary).keyboardShortcut(.defaultAction)
            }
        }
    }

    private var summary: String {
        let counts = report.counts
        // "Imported from Postman: 3 requests, 1 folder, no environments." Each count is its own plural; zero is "no".
        func count(_ n: Int, _ some: String, none: String) -> String { n == 0 ? none : some }
        let parts = [count(counts.requests, String(localized: "\(counts.requests) requests"), none: String(localized: "no requests")),
                     count(counts.folders, String(localized: "\(counts.folders) folders"), none: String(localized: "no folders")),
                     count(counts.environments, String(localized: "\(counts.environments) environments"), none: String(localized: "no environments"))]
        return String(localized: "Imported from Postman: \(parts.joined(separator: ", ")).")
    }

    // MARK: What maps to what

    private struct Row: Identifiable {
        let postman: String
        let specly: String
        let note: String
        var id: String { postman }
    }

    private var rows: [Row] {
        [
            Row(postman: String(localized: "Environments and their current values"), specly: String(localized: "Environment"),
                note: String(localized: "Values that look like secrets go to the Keychain")),
            Row(postman: String(localized: "Collection variables"), specly: String(localized: "Collection"),
                note: String(localized: "Defaults every environment can override")),
            Row(postman: String(localized: "Folders"), specly: String(localized: "Folders"),
                note: String(localized: "Called Tag when you work from a spec")),
            Row(postman: "pm.environment.set\npm.globals.set", specly: String(localized: "Capture kept in Environment"),
                note: String(localized: "Saved from the response after every send")),
            Row(postman: "pm.collectionVariables.set\npm.variables.set", specly: String(localized: "Capture kept This session"),
                note: String(localized: "In memory until Specly quits")),
            Row(postman: String(localized: "Status tests (to.have.status)"), specly: String(localized: "The spec check"),
                note: String(localized: "Flags any status the spec does not list")),
        ]
    }

    private var mapping: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            SectionLabel(text: String(localized: "What maps to what"))
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Space.m, verticalSpacing: Space.s) {
                GridRow {
                    Text("Postman").font(Typo.caption).foregroundStyle(Palette.faint.color)
                    Text("Specly").font(Typo.caption).foregroundStyle(Palette.faint.color)
                    Color.clear.frame(width: 0, height: 0)
                }
                ForEach(rows) { row in
                    GridRow {
                        Text(verbatim: row.postman).font(row.postman.hasPrefix("pm.") ? Typo.codeSmall : Typo.callout)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: 236, alignment: .leading)
                        Text(verbatim: row.specly).font(Typo.callout.weight(.medium)).foregroundStyle(Theme.shared.accent.base.color)
                        Text(verbatim: row.note).font(Typo.caption).foregroundStyle(Palette.muted.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .speclyCard()
            Text("Captures run on 2xx responses only; Postman sets them on any status. Turn on Also on errors on a capture to match.")
                .font(Typo.caption).foregroundStyle(Palette.faint.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Scripts

    private var scripts: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            SectionLabel(text: String(localized: "From your scripts"))
            Text(verbatim: ScriptLines.summary(report.counts))
                .font(Typo.callout).foregroundStyle(Palette.muted.color)
            ScriptLines(scripts: report.scripts)
        }
    }

    private var notYet: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            SectionLabel(text: String(localized: "Not in Specly yet"))
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                Image(systemName: "clock").foregroundStyle(Palette.faint.color).accessibilityHidden(true)
                Text("Pre-request scripts and test scripts run after launch. Until then the lines that did not convert are kept in the collection, switched off, so nothing is lost.")
                    .font(Typo.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .speclyCard()
        }
    }
}

/// What became of each Postman script, per request: lines that became captures, status tests the spec check
/// covers, and how many lines were kept switched off. Used by the import report and Coming from Postman.
struct ScriptLines: View {
    let scripts: [ImportReport.ScriptReport]

    /// "3 lines became captures · 1 status test covered by the spec check · 2 scripts kept, switched off".
    static func summary(_ counts: ImportReport.Counts) -> String {
        [String(localized: "\(counts.convertedLines) lines became captures"),
         String(localized: "\(counts.coveredTests) status tests covered by the spec check"),
         String(localized: "\(counts.keptScripts) scripts kept, switched off")].joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(scripts.enumerated()), id: \.offset) { index, script in
                VStack(alignment: .leading, spacing: Space.xs) {
                    HStack(spacing: Space.s) {
                        Text(verbatim: script.path.isEmpty ? String(localized: "Collection") : script.path)
                            .font(Typo.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        TagBadge(text: script.listen == .test ? String(localized: "TESTS") : String(localized: "PRE-REQUEST"), tone: .neutral)
                        Spacer(minLength: 0)
                    }
                    ForEach(Array(script.converted.enumerated()), id: \.offset) { _, line in
                        lineRow(line.line, line.text, result: line.capture.map(Self.captureText) ?? String(localized: "not needed in Specly"),
                                tone: .ok, note: line.note)
                    }
                    ForEach(Array(script.covered.enumerated()), id: \.offset) { _, test in
                        lineRow(test.line, test.text, result: String(localized: "status \(test.status): the spec check"), tone: .accent, note: nil)
                    }
                    if !script.kept.isEmpty {
                        Text(verbatim: String(localized: "\(script.kept.count) lines kept, switched off"))
                            .font(Typo.caption).foregroundStyle(Palette.warn.color)
                            .help(script.kept.joined(separator: "\n"))
                    }
                }
                .padding(Space.m)
                if index < scripts.count - 1 { Divider().overlay(Palette.line.color) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .speclyCard()
    }

    /// `{{token}} ← $.accessToken · Environment, secret`.
    static func captureText(_ rule: CaptureRule) -> String {
        let scope: String = switch rule.scope {
        case .run: String(localized: "This session")
        case .environment: String(localized: "Environment")
        case .identity: String(localized: "Account")
        }
        return "{{\(rule.name)}} ← \(rule.source.summary) · \(scope)" + (rule.secret ? ", " + String(localized: "secret") : "")
    }

    private func lineRow(_ number: Int, _ text: String, result: String, tone: Tone, note: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                Text(verbatim: "\(number)").font(Typo.digits(11)).foregroundStyle(Palette.faint.color).frame(width: 18, alignment: .trailing)
                Text(verbatim: text).font(Typo.codeSmall).lineLimit(1).truncationMode(.tail).help(text)
            }
            HStack(spacing: Space.xs) {
                Image(systemName: "arrow.turn.down.right").foregroundStyle(tone.foreground).accessibilityHidden(true)
                Text(verbatim: result).font(Typo.codeSmall).foregroundStyle(tone.foreground).lineLimit(1)
            }
            .padding(.leading, 26)
            // How it differs from Postman: wraps onto its own lines, never cut.
            if let note {
                Text(verbatim: note).font(Typo.caption).foregroundStyle(Palette.muted.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 44)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
