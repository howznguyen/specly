import AppKit
import SpeclyCore
import SpeclyImport
import SwiftUI

/// File > Import (⇧⌘I): a Postman collection or a cURL command. The import report (what maps, what changes, what
/// is dropped, which values look like secrets) is shown before anything is written.
struct ImportSheet: View {
    @Bindable var model: AppModel
    var initialKind: Kind = .postman
    var onOpenCollection: (URL) throws -> Void = { _ in }
    var onClose: () -> Void = {}

    enum Kind: Hashable { case postman, curl, postmanGuide }

    @State private var kind: Kind = .postman
    @State private var curlText = ""
    @State private var postman: ImportResult?
    @State private var postmanName = ""
    @State private var curl: CurlImportResult?
    @State private var error: String?
    @State private var done: String?
    /// Coming from Postman, after the first Postman import (`--show-import postman-guide` for checks).
    @State private var guide = false
    @State private var writtenFolder = ""

    /// `--postman-file <path>`: read this file instead of asking (checks and screenshots).
    nonisolated(unsafe) static var launchFile: URL?

    var body: some View {
        Group {
            if guide, let postman {
                ComingFromPostman(report: postman.report, folder: writtenFolder,
                                  canOpenVariables: model.isLive && model.authStore != nil,
                                  openVariables: {
                                      onClose()
                                      // After this sheet has gone: the Variables panel is a sheet too.
                                      DispatchQueue.main.async { NSApp.sendAction(#selector(MainWindowController.showVariables(_:)), to: nil, from: nil) }
                                  },
                                  onClose: onClose)
            } else {
                importer
            }
        }
        .padding(Space.xl)
        .frame(width: 600)
        .sheetBackground()
        .onAppear {
            kind = initialKind == .postmanGuide ? .postman : initialKind
            if let file = Self.launchFile { readPostman(file) }
            if initialKind == .postmanGuide, postman != nil { writtenFolder = String(localized: "Postman import"); guide = true }
        }
    }

    private var importer: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            HStack {
                Text("Import").font(Typo.title)
                Spacer()
                SpeclySegmented(selection: $kind, items: [
                    .init(value: .postman, title: String(localized: "Postman")),
                    .init(value: .curl, title: String(localized: "cURL")),
                ])
            }
            switch kind {
            case .postman, .postmanGuide: postmanPane
            case .curl: curlPane
            }
            if let error {
                Text(verbatim: error).font(Typo.callout).foregroundStyle(Palette.bad.color).fixedSize(horizontal: false, vertical: true)
            }
            if let done {
                Label { Text(verbatim: done) } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.ok.color) }
                    .font(Typo.callout)
            }
            HStack {
                Spacer()
                Button("Close", action: onClose).buttonStyle(.speclySecondary).keyboardShortcut(.cancelAction)
                primaryButton
            }
        }
        .onChange(of: kind) { _, _ in error = nil; done = nil }
    }

    // MARK: Postman

    private var postmanPane: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.s) {
                Button("Choose Collection File…", action: choosePostmanFile).buttonStyle(.speclySecondary)
                if !postmanName.isEmpty { Text(verbatim: postmanName).font(Typo.callout).foregroundStyle(Palette.muted.color).lineLimit(1) }
            }
            if let postman { ReportView(report: postman.report) }
            else {
                Text("A Postman v2.1 collection (.json). You see what maps before choosing where to write it.")
                    .font(Typo.callout).foregroundStyle(Palette.muted.color)
            }
        }
    }

    private func choosePostmanFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        readPostman(url)
    }

    private func readPostman(_ url: URL) {
        error = nil; done = nil
        do {
            postman = try PostmanImport.collection(try Data(contentsOf: url))
            postmanName = url.lastPathComponent
        } catch let failure as ImportError {
            postman = nil; error = failure.message
        } catch {
            postman = nil; self.error = String(localized: "Could not read \(url.lastPathComponent).")
        }
    }

    private func writePostman() {
        guard let postman else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Import Here")
        panel.message = String(localized: "Choose an empty folder for the collection.")
        guard panel.runModal() == .OK, let root = panel.url else { return }
        do {
            let written = try postman.write(to: root, secretStore: SecretStoreChoice.shared)
            _ = written
            try onOpenCollection(root)
            done = String(localized: "Imported \(postman.report.counts.requests) requests to \(root.lastPathComponent).")
            error = nil
            // The first Postman import explains where things went; the collection is already open behind it.
            if !AppSettings.shared.postmanGuideShown {
                AppSettings.shared.postmanGuideShown = true
                writtenFolder = root.lastPathComponent
                guide = true
            } else {
                onClose()
            }
        } catch ImportResult.WriteError.folderNotEmpty {
            error = String(localized: "That folder is not empty. An import only writes into a new or empty folder.")
        } catch {
            self.error = String(localized: "Could not write the collection: \(error.localizedDescription)")
        }
    }

    // MARK: cURL

    private var curlPane: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            TemplateField(text: $curlText, placeholder: "curl https://api.example.com/items -H 'Accept: application/json'",
                          multiline: true, variables: false, lookup: { _ in .runtime("") },
                          accessibilityLabel: String(localized: "cURL command"))
                .frame(minHeight: 90, maxHeight: 160)
                .speclyCard(fill: Palette.codeBackground.color)
                .onChange(of: curlText) { _, text in readCurl(text) }
            if let curl {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(verbatim: "\(curl.request.method.uppercased()) \(curl.request.url)").font(Typo.codeSmall).lineLimit(2)
                    Text(verbatim: String(localized: "\(curl.request.headers.count) headers · body: \(curl.request.body.typeName)"))
                        .font(Typo.caption).foregroundStyle(Palette.muted.color)
                }
                // One command makes one request: the counters say nothing here, only the secret warning does.
                ReportView(report: curl.report, showsCounts: false)
            }
        }
    }

    private func readCurl(_ text: String) {
        done = nil
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { curl = nil; error = nil; return }
        do { curl = try CurlImport.request(from: text); error = nil }
        catch let failure as ImportError { curl = nil; error = failure.message }
        catch { curl = nil; self.error = String(localized: "Not a cURL command.") }
    }

    private func applyCurl() {
        guard let curl else { return }
        let notes = model.applyCurl(curl.request)
        done = ([String(localized: "Applied to \(model.currentDraft.map { "\($0.method.uppercased()) \($0.pathTemplate)" } ?? "the request").")] + notes)
            .joined(separator: "\n")
    }

    @ViewBuilder
    private var primaryButton: some View {
        switch kind {
        case .postman, .postmanGuide:
            Button("Choose Folder and Import…", action: writePostman)
                .buttonStyle(.speclyPrimary).disabled(postman == nil)
        case .curl:
            Button("Apply to This Request", action: applyCurl)
                .buttonStyle(.speclyPrimary).disabled(curl == nil || model.currentDraft == nil)
        }
    }
}

/// The import report: counts, then every item that did not map as it was, then values that look like secrets.
private struct ReportView: View {
    let report: ImportReport
    /// Postman only: a cURL command is always one request.
    var showsCounts = true

    var body: some View {
        if showsCounts || !report.attention.isEmpty {
            card.padding(Space.m).frame(maxWidth: .infinity, alignment: .leading).speclyCard()
        } else if !report.secretCandidates.isEmpty {
            card  // a single warning line needs no card
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            if showsCounts { HStack(spacing: Space.m) {
                stat(report.counts.requests, String(localized: "requests"))
                stat(report.counts.folders, String(localized: "folders"))
                stat(report.counts.environments, String(localized: "environments"))
                stat(report.counts.mapped, String(localized: "mapped"), tone: .ok)
                stat(report.counts.changed, String(localized: "changed"), tone: .warn)
                stat(report.counts.dropped, String(localized: "dropped"), tone: .bad)
            } }
            if !report.attention.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        ForEach(Array(report.attention.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                                TagBadge(text: item.outcome == .dropped ? String(localized: "DROPPED") : String(localized: "CHANGED"),
                                         tone: item.outcome == .dropped ? .bad : .warn)
                                Text(verbatim: [item.path, item.what].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(Typo.callout.weight(.medium))
                                if let why = item.why { Text(verbatim: why).font(Typo.caption).foregroundStyle(Palette.muted.color) }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180)
            }
            if !report.scripts.isEmpty {
                // Postman scripts: converted lines per request, as Coming from Postman shows them.
                Text(verbatim: ScriptLines.summary(report.counts)).font(Typo.caption).foregroundStyle(Palette.muted.color)
                ScrollView { ScriptLines(scripts: report.scripts) }.frame(maxHeight: 200)
            }
            if !report.secretCandidates.isEmpty {
                Text(verbatim: String(localized: "\(report.secretCandidates.count) values look like secrets: \(report.secretCandidates.prefix(3).map(\.what).joined(separator: ", "))"))
                    .font(Typo.caption).foregroundStyle(Palette.warn.color)
            }
        }
    }

    private func stat(_ value: Int, _ label: String, tone: Tone = .neutral) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // A zero is not news: muted, whatever its tone.
            Text(verbatim: "\(value)").font(Typo.digits(15, weight: .semibold))
                .foregroundStyle(value == 0 ? Palette.faint.color : tone == .neutral ? Palette.ink.color : tone.foreground)
            Text(verbatim: label).font(Typo.caption).foregroundStyle(Palette.muted.color)
        }
    }
}
