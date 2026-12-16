import AppKit
import SpeclyCore
import SpeclyImport
import SwiftUI

/// Sheet to create a new empty YAML collection folder on disk (with `collection.yaml` and an optional starter request).
struct NewCollectionSheet: View {
    var onCreate: (URL, String, SpeclyCore.Request?) throws -> Void
    var onClose: () -> Void

    @State private var name = "my-api"
    @State private var parentFolder: URL = FileManager.default.homeDirectoryForCurrentUser
    @State private var includeStarter = true
    @State private var starterName = "health"
    @State private var starterMethod = "GET"
    @State private var starterURL = "https://httpbin.org/get"
    @State private var error: String?

    private static let methods = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]

    private var folderName: String {
        DiskCollectionStore.sanitiseFileName(name, fallback: "collection", reserved: [])
    }

    private var targetURL: URL {
        parentFolder.appendingPathComponent(folderName, isDirectory: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("New Collection").font(Typo.title)
                Text("Creates a folder with collection.yaml that lives cleanly in git.")
                    .font(Typo.callout)
                    .foregroundStyle(Palette.muted.color)
            }

            FormCard {
                FormRow(String(localized: "Name")) {
                    CommitFieldBox(text: $name, placeholder: String(localized: "e.g. billing-api"),
                                   accessibilityLabel: String(localized: "Collection name"))
                }
                FormRow(String(localized: "Location")) {
                    HStack(spacing: Space.s) {
                        Text(verbatim: (targetURL.path as NSString).abbreviatingWithTildeInPath)
                            .font(Typo.codeSmall)
                            .foregroundStyle(Palette.muted.color)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .help(targetURL.path)
                        Button("Choose…", action: chooseParentFolder)
                            .buttonStyle(.specly(.secondary, size: .small))
                    }
                }
            }

            VStack(alignment: .leading, spacing: Space.s) {
                Toggle("Add a starter request", isOn: $includeStarter)
                    .toggleStyle(.checkbox)
                    .font(Typo.callout.weight(.medium))

                if includeStarter {
                    FormCard {
                        FormRow(String(localized: "Request name")) {
                            CommitFieldBox(text: $starterName, placeholder: "health",
                                           accessibilityLabel: String(localized: "Starter request name"))
                        }
                        FormRow(String(localized: "URL")) {
                            HStack(spacing: Space.s) {
                                HTTPMethodPicker(method: $starterMethod, methods: Self.methods)
                                CommitFieldBox(text: $starterURL, placeholder: "https://api.example.com/health",
                                               accessibilityLabel: String(localized: "Starter request URL"))
                            }
                        }
                    }
                }
            }

            if let error {
                Text(verbatim: error)
                    .font(Typo.callout)
                    .foregroundStyle(Palette.bad.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Cancel", action: onClose)
                    .buttonStyle(.speclySecondary)
                    .keyboardShortcut(.cancelAction)
                Button("Create Collection", action: submit)
                    .buttonStyle(.speclyPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Space.xl)
        .frame(width: 540)
        .sheetBackground()
    }

    private func chooseParentFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = parentFolder
        panel.prompt = String(localized: "Choose Folder")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        parentFolder = url
        error = nil
    }

    private func submit() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let root = targetURL
        if FileManager.default.fileExists(atPath: root.appendingPathComponent(CollectionFiles.collectionFileName).path) {
            error = String(localized: "That folder already contains a collection.yaml file. Choose another name or location.")
            return
        }
        let first: SpeclyCore.Request? = includeStarter
            ? SpeclyCore.Request(
                name: starterName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "health" : starterName.trimmingCharacters(in: .whitespacesAndNewlines),
                method: starterMethod,
                url: starterURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "https://httpbin.org/get" : starterURL.trimmingCharacters(in: .whitespacesAndNewlines))
            : nil
        do {
            try onCreate(root, trimmed, first)
            onClose()
        } catch {
            self.error = String(localized: "Could not create the collection: \(error.localizedDescription)")
        }
    }
}

/// Sheet to add a new request (`⌘N`) to the currently open YAML collection.
struct NewRequestSheet: View {
    let folders: [String]
    let defaultFolder: String
    var onCreate: (String, String, String, String?) throws -> Void
    var onCreateFullRequest: ((SpeclyCore.Request, String?) throws -> Void)? = nil
    var onClose: () -> Void

    @State private var name = ""
    @State private var method = "GET"
    @State private var url = ""
    @State private var folder = ""
    @State private var error: String?

    private static let methods = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]

    private var canSubmit: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("New Request").font(Typo.title)
                Text("Paste a URL or cURL command. Leave Name blank to auto-name from the URL.")
                    .font(Typo.callout)
                    .foregroundStyle(Palette.muted.color)
            }

            FormCard {
                FormRow(String(localized: "URL")) {
                    HStack(spacing: Space.s) {
                        HTTPMethodPicker(method: $method, methods: Self.methods)
                        CommitFieldBox(text: $url, placeholder: "https://api.example.com/users or {{baseUrl}}/users",
                                       accessibilityLabel: String(localized: "Request URL"))
                    }
                }
                FormRow(String(localized: "Name")) {
                    CommitFieldBox(text: $name, placeholder: String(localized: "Optional (auto-named from URL)"),
                                   accessibilityLabel: String(localized: "Request name"))
                }
                FormRow(String(localized: "Folder")) {
                    HStack(spacing: Space.s) {
                        CommitFieldBox(text: $folder, placeholder: String(localized: "Optional, e.g. users"),
                                       accessibilityLabel: String(localized: "Folder path"))
                        if !folders.isEmpty {
                            Menu {
                                Button(String(localized: "Collection root")) { folder = "" }
                                Divider()
                                ForEach(folders, id: \.self) { existing in
                                    Button(existing) { folder = existing }
                                }
                            } label: {
                                Image(systemName: "folder")
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                            .help(String(localized: "Pick an existing folder"))
                            .accessibilityLabel(String(localized: "Existing folders"))
                        }
                    }
                }
            }

            if let error {
                Text(verbatim: error)
                    .font(Typo.callout)
                    .foregroundStyle(Palette.bad.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Cancel", action: onClose)
                    .buttonStyle(.speclySecondary)
                    .keyboardShortcut(.cancelAction)
                Button("Add Request", action: submit)
                    .buttonStyle(.speclyPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSubmit)
            }
        }
        .padding(Space.xl)
        .frame(width: 540)
        .sheetBackground()
        .onAppear { folder = defaultFolder }
    }

    private func deriveName(from rawURL: String, method: String) -> String {
        if let components = URLComponents(string: rawURL) {
            let parts = components.path
                .split(separator: "/")
                .map(String.init)
                .filter { !$0.isEmpty && $0.lowercased() != "api" }
            if !parts.isEmpty {
                let tail = parts.suffix(2).joined(separator: "-")
                return DiskCollectionStore.sanitiseFileName(tail, fallback: "\(method.lowercased())-request", reserved: ["collection", "folder"])
            }
            if let host = components.host, !host.isEmpty {
                return DiskCollectionStore.sanitiseFileName(host, fallback: "\(method.lowercased())-request", reserved: ["collection", "folder"])
            }
        }
        return "\(method.lowercased())-request"
    }

    private func submit() {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty || !trimmedName.isEmpty else { return }
        let cleanFolder = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        let folderArg = cleanFolder.isEmpty ? nil : cleanFolder

        let lower = trimmedURL.lowercased()
        if (lower.hasPrefix("curl ") || lower.hasPrefix("curl\t") || lower.hasPrefix("$ curl ")),
           let onCreateFullRequest {
            do {
                let imported = try CurlImport.request(from: trimmedURL)
                var req = imported.request
                req.name = trimmedName.isEmpty ? deriveName(from: req.url, method: req.method) : trimmedName
                try onCreateFullRequest(req, folderArg)
                onClose()
                return
            } catch let failure as ImportError {
                self.error = failure.message
                return
            } catch {
                self.error = String(localized: "Could not add the request: \(error.localizedDescription)")
                return
            }
        }

        let finalURL = trimmedURL.isEmpty ? "{{baseUrl}}/" : trimmedURL
        let finalName = trimmedName.isEmpty ? deriveName(from: finalURL, method: method) : trimmedName
        do {
            try onCreate(finalName, method, finalURL, folderArg)
            onClose()
        } catch {
            self.error = String(localized: "Could not add the request: \(error.localizedDescription)")
        }
    }
}

/// Sheet to add a new folder to the currently open YAML collection.
struct NewFolderSheet: View {
    let defaultParent: String
    var onCreate: (String) throws -> Void
    var onClose: () -> Void

    @State private var name = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("New Folder").font(Typo.title)
                Text("Organises requests into a subfolder inside the collection.")
                    .font(Typo.callout)
                    .foregroundStyle(Palette.muted.color)
            }

            FormCard {
                FormRow(String(localized: "Folder path")) {
                    CommitFieldBox(text: $name, placeholder: String(localized: "e.g. auth or v1/users"),
                                   accessibilityLabel: String(localized: "Folder path"))
                }
            }

            if let error {
                Text(verbatim: error)
                    .font(Typo.callout)
                    .foregroundStyle(Palette.bad.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Cancel", action: onClose)
                    .buttonStyle(.speclySecondary)
                    .keyboardShortcut(.cancelAction)
                Button("Create Folder", action: submit)
                    .buttonStyle(.speclyPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Space.xl)
        .frame(width: 460)
        .sheetBackground()
        .onAppear {
            if !defaultParent.isEmpty, name.isEmpty {
                name = defaultParent + "/"
            }
        }
    }

    private func submit() {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        do {
            try onCreate(clean)
            onClose()
        } catch {
            self.error = String(localized: "Could not create the folder: \(error.localizedDescription)")
        }
    }
}

/// Sheet to edit the selected disk request's name, HTTP method, and URL template.
struct EditRequestSheet: View {
    let initialName: String
    let initialMethod: String
    let initialURL: String
    var onSave: (String, String, String) throws -> Void
    var onClose: () -> Void

    @State private var name = ""
    @State private var method = "GET"
    @State private var url = ""
    @State private var error: String?

    private static let methods = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("Edit Request").font(Typo.title)
                Text("Updates the request file on disk with a clean YAML diff.")
                    .font(Typo.callout)
                    .foregroundStyle(Palette.muted.color)
            }

            FormCard {
                FormRow(String(localized: "Name")) {
                    CommitFieldBox(text: $name, placeholder: String(localized: "request name"),
                                   accessibilityLabel: String(localized: "Request name"))
                }
                FormRow(String(localized: "URL")) {
                    HStack(spacing: Space.s) {
                        HTTPMethodPicker(method: $method, methods: Self.methods)
                        CommitFieldBox(text: $url, placeholder: "{{baseUrl}}/users",
                                       accessibilityLabel: String(localized: "Request URL"))
                    }
                }
            }

            if let error {
                Text(verbatim: error)
                    .font(Typo.callout)
                    .foregroundStyle(Palette.bad.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Cancel", action: onClose)
                    .buttonStyle(.speclySecondary)
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: submit)
                    .buttonStyle(.speclyPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Space.xl)
        .frame(width: 520)
        .sheetBackground()
        .onAppear {
            name = initialName
            method = Self.methods.contains(initialMethod.uppercased()) ? initialMethod.uppercased() : "GET"
            url = initialURL
        }
    }

    private func submit() {
        do {
            try onSave(name, method, url)
            onClose()
        } catch {
            self.error = String(localized: "Could not save the request: \(error.localizedDescription)")
        }
    }
}

/// Sheet for `Request > Switch Environment…` (`⌘E`): switches the active environment (disk collection),
/// server (OpenAPI spec), or mock environment, and allows adding a new environment to a disk collection.
struct SwitchEnvironmentSheet: View {
    struct Option: Identifiable, Hashable {
        let id: String
        let title: String
        let subtitle: String
        let kind: EnvironmentKind
    }

    let options: [Option]
    let currentID: String
    let canCreateEnvironment: Bool
    var startCreating: Bool = false
    var nameOptional: Bool = false
    var createButtonTitle: String = String(localized: "New Environment")
    var createSectionTitle: String = String(localized: "New environment")
    var createConfirmTitle: String = String(localized: "Add Environment")
    var onSelect: (String) -> Void
    var onCreate: ((String, String?) throws -> Void)?
    var onClose: () -> Void

    @State private var selectedID: String = ""
    @State private var creating = false
    @State private var newName = ""
    @State private var newBaseURL = "http://localhost:3000"
    @State private var error: String?
    @SwiftUI.Environment(Theme.self) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("Switch Environment").font(Typo.title)
                Text(canCreateEnvironment
                     ? String(localized: "Choose the environment variables and accounts used when sending requests.")
                     : String(localized: "Choose the server base URL used when sending requests."))
                    .font(Typo.callout)
                    .foregroundStyle(Palette.muted.color)
            }

            if options.isEmpty && !creating {
                VStack(spacing: Space.s) {
                    Text("No environments in this collection yet.")
                        .font(Typo.callout)
                        .foregroundStyle(Palette.muted.color)
                    if canCreateEnvironment {
                        Button("Add Environment") { creating = true }
                            .buttonStyle(.specly(.secondary, size: .small))
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(Space.l)
                .speclyCard()
            } else if !options.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                        if index > 0 { Divider().overlay(Palette.line.color) }
                        let active = option.id == selectedID
                        Button {
                            selectedID = option.id
                            onSelect(option.id)
                            onClose()
                        } label: {
                            HStack(spacing: Space.s) {
                                Circle()
                                    .fill(dotColor(for: option.kind))
                                    .frame(width: 8, height: 8)
                                VStack(alignment: .leading, spacing: Space.xxs) {
                                    Text(verbatim: option.title)
                                        .font(Typo.body.weight(active ? .semibold : .medium))
                                        .foregroundStyle(Palette.ink.color)
                                    if !option.subtitle.isEmpty {
                                        Text(verbatim: option.subtitle)
                                            .font(Typo.caption)
                                            .foregroundStyle(Palette.muted.color)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                }
                                Spacer()
                                if active {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(theme.accent.base.color)
                                }
                            }
                            .padding(.horizontal, Space.m)
                            .padding(.vertical, Space.s)
                            .background(active ? Palette.selection.color : .clear)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .speclyCard()
            }

            if canCreateEnvironment && creating {
                VStack(alignment: .leading, spacing: Space.xs) {
                    SectionLabel(text: createSectionTitle)
                    FormCard {
                        if !nameOptional {
                            FormRow(String(localized: "Name")) {
                                CommitFieldBox(text: $newName, placeholder: String(localized: "local, staging, production"),
                                               accessibilityLabel: String(localized: "Environment name"))
                            }
                        }
                        FormRow(String(localized: "Base URL")) {
                            CommitFieldBox(text: $newBaseURL, placeholder: "http://localhost:3000",
                                           accessibilityLabel: String(localized: "Base URL variable"))
                        }
                    }
                }
            }

            if let error {
                Text(verbatim: error)
                    .font(Typo.callout)
                    .foregroundStyle(Palette.bad.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if canCreateEnvironment && !creating && !options.isEmpty {
                    Button { creating = true } label: {
                        Label(createButtonTitle, systemImage: "plus")
                    }
                    .buttonStyle(.specly(.ghost, size: .small))
                }
                Spacer()
                Button("Close", action: onClose)
                    .buttonStyle(.speclySecondary)
                    .keyboardShortcut(.cancelAction)
                if creating {
                    Button(createConfirmTitle, action: createEnvironment)
                        .buttonStyle(.speclyPrimary)
                        .keyboardShortcut(.defaultAction)
                        .disabled(nameOptional
                                  ? newBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                  : newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(Space.xl)
        .frame(width: 460)
        .sheetBackground()
        .onAppear {
            selectedID = currentID
            if startCreating && canCreateEnvironment { creating = true }
        }
    }

    private func dotColor(for kind: EnvironmentKind) -> Color {
        switch kind {
        case .local: Palette.ok.color
        case .staging: Palette.warn.color
        case .production: Palette.bad.color
        }
    }

    private func createEnvironment() {
        guard let onCreate else { return }
        let trimmedName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = newBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if nameOptional {
            guard !trimmedURL.isEmpty else { return }
        } else {
            guard !trimmedName.isEmpty else { return }
        }
        do {
            try onCreate(trimmedName, trimmedURL)
            onClose()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
