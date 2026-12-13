import AppKit
import SpeclyCore
import SpeclyOpenAPI
import SwiftUI
import UniformTypeIdentifiers

/// The Body tab in live mode: a kind picker (None, JSON or Text, Multipart, File), then the text
/// editor, the multipart rows or the file. Files come from the picker or are dropped onto the
/// tab or a row; several files become several rows. Paths only, never file contents, are kept.
struct BodyEditor: View {
    @Bindable var model: AppModel
    let draft: RequestDraft
    @State private var dropTargeted = false
    @State private var formatTicket = 0

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                SectionLabel(text: String(localized: "Body"))
                Spacer()
                // The spec's media type: a menu when it lists alternatives.
                if draft.templates.count > 1 || draft.template == nil && !draft.templates.isEmpty {
                    specMenu
                } else if let template = draft.template {
                    Text(verbatim: template.mediaType)
                        .font(Typo.codeSmall).foregroundStyle(Palette.faint.color)
                        .help("Media type from the spec")
                }
            }
            HStack {
                SpeclySegmented(selection: Binding(get: { draft.bodyKind }, set: { kind in update { $0.bodyKind = kind } }),
                                items: kinds, compact: true)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(String(localized: "Body type"))
                Spacer()
            }
            switch draft.bodyKind {
            case .none:
                Text("This request is sent without a body.")
                    .font(Typo.callout).foregroundStyle(Palette.muted.color)
                    .padding(.vertical, Space.s)
            case .text:
                textEditor
            case .multipart:
                multipart
            case .form:
                // Form fields use the same table as Query and Headers.
                KVTable(title: String(localized: "Form fields"), rows: formRows, options: formOptions)
            case .file:
                fileBody
            case .graphql:
                GraphQLBodyView(model: model, draft: draft)
            }
            findingsList(draft.uploadFindings.filter { finding in finding.part == nil || !draft.parts.contains { $0.name == finding.part } })
        }
        // Dropping files anywhere on the tab adds them (multipart rows, or the file body).
        .dropDestination(for: URL.self) { urls, _ in
            BodyFiles.add(urls.filter(\.isFileURL), to: model)
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
                    .strokeBorder(Theme.shared.accent.base.color, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .allowsHitTesting(false)
            }
        }
    }

    private var kinds: [SpeclySegmented<DraftBodyKind>.Item] {
        [
            .init(value: .none, title: String(localized: "None")),
            .init(value: .text, title: MediaTypeInfo.isJSON(draft.textMediaType) ? String(localized: "JSON") : String(localized: "Text")),
            .init(value: .multipart, title: String(localized: "Multipart"), count: draft.parts.isEmpty ? nil : draft.parts.filter(\.enabled).count),
            .init(value: .file, title: String(localized: "File")),
            .init(value: .graphql, title: String(localized: "GraphQL")),
        ] + (draft.bodyKind == .form || draft.templates.contains { $0.kind == .form }
             ? [.init(value: .form, title: String(localized: "Form"))] : [])
    }

    /// The spec's media types for this body; picking one switches to it with the spec's prefill.
    private var specMenu: some View {
        Menu {
            ForEach(Array(draft.templates.enumerated()), id: \.offset) { _, template in
                Button {
                    update { draft in
                        draft.bodyKind = RequestDraft.kind(of: template)
                        if template.kind == .multipart || template.kind == .form { draft.parts = RequestDraft.rows(template) }
                        if template.kind == .file { draft.fileAllowedTypes = template.allowedContentTypes }
                    }
                } label: {
                    Text(verbatim: template.mediaType + (template == draft.template ? "  ✓" : ""))
                }
            }
        } label: {
            Text(verbatim: draft.template?.mediaType ?? String(localized: "Spec media types"))
                .font(Typo.codeSmall)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .tint(Palette.muted.color)
        .help("Media types the spec accepts for this body. Picking one fills the body from the spec.")
        .accessibilityLabel(String(localized: "Spec media type"))
    }

    @ViewBuilder
    private func findingsList(_ findings: [UploadFinding]) -> some View {
        if !findings.isEmpty {
            VStack(alignment: .leading, spacing: Space.xs) {
                ForEach(Array(findings.enumerated()), id: \.offset) { _, finding in
                    FindingLine(finding: finding)
                }
            }
        }
    }

    // MARK: Text

    private var textEditor: some View {
        let isJSON = MediaTypeInfo.isJSON(draft.textMediaType)
        let error = isJSON ? JSONBridge.readError(draft.body) : nil
        return VStack(alignment: .leading, spacing: Space.xs) {
            if isJSON {
                HStack(spacing: Space.s) {
                    if let error {
                        // Where the JSON stops parsing; Send still works (it warns once).
                        Label(String(localized: "Line \(error.line), column \(error.column): \(error.message)"),
                              systemImage: "exclamationmark.triangle.fill")
                            .font(Typo.caption.weight(.medium))
                            .foregroundStyle(Palette.bad.color)
                            .lineLimit(2)
                    } else {
                        Spacer()
                    }
                    Spacer(minLength: 0)
                    Button(String(localized: "Format")) { formatTicket += 1 }
                        .buttonStyle(.specly(.secondary, size: .small))
                        .help("Format the JSON, keeping key order and {{variables}} (⇧⌘F)")
                }
            }
            // An AppKit text view: JSON colouring, no wrapping inside a word, and values set
            // through accessibility commit to the draft.
            TemplateField(text: Binding(get: { model.currentDraft?.body ?? "" }, set: { value in update { $0.body = value } }),
                          json: isJSON, multiline: true, variables: false,
                          fontSize: 13, lookup: { _ in .runtime("") }, accessibilityLabel: String(localized: "Body"),
                          formatTicket: formatTicket, formatter: isJSON ? { JSONText.format($0, indent: 2) } : nil,
                          onFormatShortcut: isJSON ? { formatTicket += 1 } : nil,
                          errorLine: error.map { $0.line - 1 })
                .padding(Space.xs)
                .frame(minHeight: 260)
                .speclyCard(fill: Palette.codeBackground.color, stroke: error == nil ? Palette.line.color : Palette.bad.color.opacity(0.5))
                .help("Sample generated from the schema in the spec")
        }
    }

    // MARK: Multipart

    private var multipart: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            VStack(spacing: 0) {
                ForEach(Array(draft.parts.enumerated()), id: \.element.id) { position, part in
                    if position > 0 { Divider().overlay(Palette.line.color) }
                    MultipartRow(model: model, id: part.id, form: draft.bodyKind == .form,
                                 findings: draft.uploadFindings.filter { $0.part == part.name })
                }
                if draft.parts.isEmpty {
                    Text("No fields yet. Add a text field or files, or drop files here.")
                        .font(Typo.callout).foregroundStyle(Palette.muted.color)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .speclyCard()
            HStack(spacing: Space.s) {
                Button {
                    update { $0.parts.append(DraftPart(name: BodyFiles.uniqueName("field", in: $0.parts), isFile: false)) }
                } label: { Label("Text field", systemImage: "plus") }
                if draft.bodyKind == .multipart {
                    Button {
                        BodyFiles.choose(multiple: true) { urls in BodyFiles.add(urls, to: model) }
                    } label: { Label("Files…", systemImage: "paperclip") }
                }
                Spacer()
                if draft.bodyKind == .multipart {
                    Text("Drop files here to add them").font(Typo.caption).foregroundStyle(Palette.faint.color)
                        .lineLimit(1).truncationMode(.tail).layoutPriority(-1)
                }
            }
            .buttonStyle(.specly(.secondary, size: .small))
        }
    }

    // MARK: File

    private var fileBody: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                FileSlot(path: draft.filePath, allowedTypes: draft.fileAllowedTypes,
                         choose: { BodyFiles.choose(multiple: false, types: draft.fileAllowedTypes) { urls in if let url = urls.first { BodyFiles.setFileBody(url, model: model) } } },
                         remove: { update { $0.filePath = "" } })
                Spacer(minLength: 0)
            }
            Grid(alignment: .leading, horizontalSpacing: Space.s, verticalSpacing: Space.s) {
                FormRow(String(localized: "Content type")) {
                    CommitFieldBox(text: Binding(get: { model.currentDraft?.fileContentType ?? "" }, set: { value in update { $0.fileContentType = value } }),
                                   placeholder: draft.filePath.isEmpty ? "application/octet-stream" : UploadBridge.guessContentType(path: draft.filePath))
                        .frame(maxWidth: 260)
                }
            }
            Text("The file is sent as the whole body, read from disk while sending.")
                .font(Typo.caption).foregroundStyle(Palette.faint.color)
        }
        .padding(Space.m)
        .speclyCard()
    }

    /// Form fields as table rows; the spec's fields keep their name, star and notes.
    private var formRows: Binding<[KVRow]> {
        Binding(get: {
            let findings = draft.uploadFindings
            return (model.currentDraft?.parts ?? []).map { part in
                KVRow(id: part.id, enabled: part.enabled, name: part.name, value: part.value,
                      fromSpec: part.required || part.description != nil, required: part.required, description: part.description,
                      findings: findings.filter { $0.part == part.name }.map { FindingLine.sentence($0.message) })
            }
        }, set: { rows in
            update { draft in
                let old = Dictionary(uniqueKeysWithValues: draft.parts.map { ($0.id, $0) })
                draft.parts = rows.map { row in
                    var part = old[row.id] ?? DraftPart(name: row.name, isFile: false)
                    part.id = row.id
                    part.name = row.name
                    part.value = row.value
                    part.enabled = row.enabled
                    part.isFile = false
                    return part
                }
            }
        })
    }

    private var formOptions: KVTableOptions {
        let names = draft.template?.parts.map(\.name) ?? []
        return KVTableOptions(noun: String(localized: "field"),
                              nameCompletions: { typed in AppModel.matching(names, typed) },
                              parsePaste: { BulkEdit.parseQueryString($0).count > 1 ? BulkEdit.parseQueryString($0) : [] },
                              lookup: { model.variableInfo($0) })
    }

    private func update(_ change: (inout RequestDraft) -> Void) {
        guard var draft = model.currentDraft else { return }
        change(&draft)
        model.currentDraft = draft
    }
}

/// One multipart row: on/off, name, Text or File, then the value or the file. File rows add a
/// second line with the file name to announce and the content type.
private struct MultipartRow: View {
    @Bindable var model: AppModel
    let id: UUID
    /// A form row: text only.
    var form = false
    /// The spec's findings about this part.
    var findings: [UploadFinding] = []
    @State private var dropTargeted = false

    private var part: DraftPart? { model.currentDraft?.parts.first { $0.id == id } }

    var body: some View {
        if let part {
            VStack(alignment: .leading, spacing: Space.xs + Space.xxs) {
                HStack(spacing: Space.s) {
                    Button { update { $0.enabled.toggle() } } label: {
                        Image(systemName: part.enabled ? "checkmark.square.fill" : "square")
                            .foregroundStyle(part.enabled ? Theme.shared.accent.base.color : Palette.faint.color)
                    }
                    .buttonStyle(.plain)
                    .help("Turn on or off")
                    .accessibilityLabel(part.enabled ? String(localized: "\(part.name), on") : String(localized: "\(part.name), off"))

                    HStack(spacing: 2) {
                        CommitTextField(text: binding(\.name), placeholder: String(localized: "name"),
                                        accessibilityLabel: String(localized: "Field name"),
                                        textColor: part.enabled ? Palette.ink.nsColor : Palette.faint.nsColor)
                        if part.required {
                            Text(verbatim: "*").font(Typo.codeSmall.weight(.semibold)).foregroundStyle(Palette.bad.color)
                                .help("Required").accessibilityLabel("required")
                        }
                    }
                    // Gives way in a narrow column; the field truncates and its tooltip has the name.
                    .frame(minWidth: 48, maxWidth: 120)

                    if !form {
                        FieldMenuPicker(
                            selection: binding(\.isFile),
                            options: [
                                (false, String(localized: "Text")),
                                (true, String(localized: "File")),
                            ],
                            height: 20,
                            font: Typo.caption,
                            accessibilityLabel: String(localized: "\(part.name) kind")
                        )
                    }

                    if part.isFile && !form {
                        // The file goes on its own line below, so the row fits the narrowest column.
                        Spacer(minLength: 0)
                    } else {
                        // Typing a value turns an optional part on.
                        CommitTextField(text: Binding(get: { self.part?.value ?? "" }, set: { value in update { $0.value = value; if !value.isEmpty { $0.enabled = true } } }),
                                        placeholder: part.example.isEmpty ? String(localized: "value") : part.example,
                                        accessibilityLabel: String(localized: "\(part.name) value"),
                                        textColor: part.enabled ? Palette.ink.nsColor : Palette.faint.nsColor)
                    }
                    Spacer(minLength: 0)
                    if let description = part.description, !description.isEmpty {
                        Image(systemName: "doc.text").font(.system(size: 11)).foregroundStyle(Palette.faint.color)
                            .help(description).accessibilityLabel(description)
                    }
                    Button { model.currentDraft.map { draft in var draft = draft; draft.parts.removeAll { $0.id == id }; model.currentDraft = draft } } label: {
                        Image(systemName: "minus.circle").foregroundStyle(Palette.faint.color)
                    }
                    .buttonStyle(.plain)
                    .help("Remove this field")
                    .accessibilityLabel(String(localized: "Remove \(part.name)"))
                }
                if part.isFile && !form {
                    HStack(spacing: 0) {
                        FileSlot(path: part.path, allowedTypes: part.allowedTypes,
                                 choose: { BodyFiles.choose(multiple: true, types: part.allowedTypes) { urls in BodyFiles.add(urls, to: model, startingAt: id) } },
                                 remove: { update { $0.path = "" } })
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, Space.l + Space.m)
                }
                if part.isFile, !form, let problem = FileInfo.inspect(part.path)?.problem {
                    // Said on its own line, so the chip stays small in a narrow column.
                    FindingLine(text: String(localized: "\(problem): \((part.path as NSString).lastPathComponent)"), tone: .bad)
                        .padding(.leading, Space.l + Space.m)
                }
                if !form && (part.isFile || !part.contentType.isEmpty) {
                    // One line when it fits; in a narrow column each field gets its own line.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: Space.s) {
                            if part.isFile { filenameField(part).frame(width: 150) }
                            contentTypeField(part).frame(width: 170)
                            Spacer(minLength: 0)
                        }
                        VStack(alignment: .leading, spacing: Space.xs) {
                            if part.isFile { filenameField(part).frame(maxWidth: 220) }
                            contentTypeField(part).frame(maxWidth: 220)
                        }
                    }
                    .padding(.leading, Space.l + Space.m)  // under the name, past the checkbox
                    .opacity(part.enabled ? 1 : 0.55)
                    if part.isFile, part.base64 {
                        Text("Sent as base64 text: Specly reads the file and sends its base64.")
                            .font(Typo.caption).foregroundStyle(Palette.faint.color)
                            .lineLimit(2)
                            .padding(.leading, Space.l + Space.m)
                    }
                }
                if !findings.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(findings.enumerated()), id: \.offset) { _, finding in FindingLine(finding: finding) }
                    }
                    .padding(.leading, Space.l + Space.m)  // under the name, past the checkbox
                }
            }
            .padding(.horizontal, Space.m)
            .padding(.vertical, Space.s)
            .background(dropTargeted ? Theme.shared.accent.soft.color : .clear)
            // Files dropped on a row fill it (and add rows after it for the rest).
            .dropDestination(for: URL.self) { urls, _ in
                BodyFiles.add(urls.filter(\.isFileURL), to: model, startingAt: id)
            } isTargeted: { dropTargeted = $0 }
        }
    }

    private func filenameField(_ part: DraftPart) -> some View {
        HStack(spacing: Space.s) {
            Text("File name").font(Typo.caption).foregroundStyle(Palette.muted.color).fixedSize()
            CommitFieldBox(text: binding(\.filename),
                           placeholder: part.path.isEmpty ? String(localized: "from the file") : (part.path as NSString).lastPathComponent,
                           accessibilityLabel: String(localized: "\(part.name) file name"))
        }
    }

    private func contentTypeField(_ part: DraftPart) -> some View {
        HStack(spacing: Space.s) {
            Text("Content type").font(Typo.caption).foregroundStyle(Palette.muted.color).fixedSize()
            CommitFieldBox(text: binding(\.contentType),
                           placeholder: part.isFile ? (part.path.isEmpty ? "application/octet-stream" : UploadBridge.guessContentType(path: part.path)) : "text/plain",
                           accessibilityLabel: String(localized: "\(part.name) content type"))
        }
    }

    private func binding<T>(_ key: WritableKeyPath<DraftPart, T>) -> Binding<T> {
        Binding(get: { part?[keyPath: key] ?? DraftPart(name: "", isFile: false)[keyPath: key] },
                set: { value in update { $0[keyPath: key] = value } })
    }

    private func update(_ change: (inout DraftPart) -> Void) {
        guard var draft = model.currentDraft, let index = draft.parts.firstIndex(where: { $0.id == id }) else { return }
        change(&draft.parts[index])
        model.currentDraft = draft
    }
}

/// A file as a chip (icon, name, size, remove), a missing file in the error tone, or an empty
/// slot that reads "Choose file" with the types the spec allows.
struct FileSlot: View {
    let path: String
    var allowedTypes: [String] = []
    let choose: () -> Void
    let remove: () -> Void

    var body: some View {
        if let info = FileInfo.inspect(path) {
            chip(info)
        } else {
            HStack(spacing: Space.s) {
                Button(action: choose) {
                    Label("Choose file", systemImage: "paperclip")
                        .font(Typo.callout)
                        .padding(.horizontal, Space.s)
                        .frame(height: 24)
                        .overlay(RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
                            .strokeBorder(Palette.line.color, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.muted.color)
                .fixedSize()
                .help(allowedTypes.isEmpty ? String(localized: "Choose a file, or drop one here") : String(localized: "Allowed: \(allowedTypes.joined(separator: ", "))"))
                if !allowedTypes.isEmpty {
                    Text(verbatim: allowedTypes.joined(separator: ", "))
                        .font(Typo.caption).foregroundStyle(Palette.faint.color).lineLimit(1).truncationMode(.tail)
                        .layoutPriority(-1)
                }
            }
        }
    }

    @ViewBuilder
    private func chip(_ info: FileInfo) -> some View {
        let problem = info.problem
        HStack(spacing: Space.xs) {
            Image(systemName: problem == nil ? "doc" : "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(problem == nil ? Palette.muted.color : Palette.bad.color)
                .accessibilityHidden(true)
            // The name is what gives way in a narrow column (middle truncation keeps the extension).
            Text(verbatim: info.name)
                .font(Typo.codeSmall)
                .foregroundStyle(problem == nil ? Palette.ink.color : Palette.bad.color)
                .lineLimit(1).truncationMode(.middle)
                .frame(minWidth: 36)
            if case let .ok(size) = info.state {
                Text(verbatim: size.fileSizeText).font(Typo.digits(11)).foregroundStyle(Palette.faint.color)
                    .lineLimit(1).fixedSize()
            } else if problem != nil {
                Button(String(localized: "Choose again"), action: choose)
                    .buttonStyle(.plain).font(Typo.caption.weight(.semibold)).foregroundStyle(Palette.bad.color).underline()
                    .fixedSize()
            }
            Button(action: remove) { Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.faint.color) }
                .buttonStyle(.plain)
                .help("Remove the file")
                .accessibilityLabel(String(localized: "Remove \(info.name)"))
        }
        .padding(.horizontal, Space.s)
        .frame(height: 24)
        .background((problem == nil ? Palette.muted.color.opacity(0.1) : Palette.badSoft.color),
                    in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
        // Hugs its content; a long name truncates in the middle past this width.
        .frame(maxWidth: 300, alignment: .leading)
        .help(problem.map { "\($0): \(info.url.path)" } ?? info.url.path)
        .accessibilityElement(children: .combine)
    }
}

/// Choosing and adding files for the Body tab.
@MainActor
enum BodyFiles {
    /// The folder the panel opens in next: where the last file came from. A snapshot run sets it
    /// to its temp folder, so a panel never shows the owner's own folders in a capture.
    static var lastFolder: URL?

    static func choose(multiple: Bool, types: [String] = [], _ done: @escaping ([URL]) -> Void) {
        let panel = NSOpenPanel()
        // The spec's allowed types filter the panel (`image/*` as images); unknown ones leave it open.
        let allowed = types.compactMap { type -> UTType? in
            if type.hasSuffix("/*") {
                switch type.dropLast(2) {
                case "image": return .image
                case "audio": return .audio
                case "video": return .movie
                case "text": return .text
                default: return nil
                }
            }
            return UTType(mimeType: type)
        }
        if !allowed.isEmpty, allowed.count == types.count { panel.allowedContentTypes = allowed }
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = multiple
        panel.prompt = String(localized: "Choose")
        if let lastFolder { panel.directoryURL = lastFolder }
        panel.begin { response in
            guard response == .OK else { return }
            lastFolder = panel.urls.first?.deletingLastPathComponent()
            done(panel.urls)
        }
    }

    /// Adds files to the selected draft. Multipart: fill `startingAt` (or the first empty file
    /// slots), then one new row per remaining file. File body: the first file.
    @discardableResult
    static func add(_ urls: [URL], to model: AppModel, startingAt id: UUID? = nil) -> Bool {
        guard !urls.isEmpty, var draft = model.currentDraft else { return false }
        if draft.bodyKind == .file {
            setFileBody(urls[0], model: model)
            return true
        }
        draft.bodyKind = .multipart
        var remaining = urls
        func fill(_ index: Int) {
            guard let url = remaining.first else { return }
            remaining.removeFirst()
            draft.parts[index].isFile = true
            draft.parts[index].path = FileReference.path(for: url, collectionRoot: nil).path
            draft.parts[index].contentType = guessed(url, allowed: draft.parts[index].allowedTypes)
            draft.parts[index].enabled = true
        }
        var insertAt = draft.parts.count
        if let id, let index = draft.parts.firstIndex(where: { $0.id == id }) {
            fill(index)
            insertAt = index + 1
        }
        for index in draft.parts.indices where draft.parts[index].isFile && draft.parts[index].path.isEmpty && !remaining.isEmpty {
            fill(index)
        }
        for url in remaining {
            var part = DraftPart(name: uniqueName("file", in: draft.parts), isFile: true)
            part.path = FileReference.path(for: url, collectionRoot: nil).path
            part.contentType = guessed(url, allowed: [])
            draft.parts.insert(part, at: min(insertAt, draft.parts.count))
            insertAt += 1
        }
        lastFolder = urls.first?.deletingLastPathComponent()
        model.currentDraft = draft
        return true
    }

    static func setFileBody(_ url: URL, model: AppModel) {
        guard var draft = model.currentDraft else { return }
        draft.bodyKind = .file
        draft.filePath = FileReference.path(for: url, collectionRoot: nil).path
        if draft.fileContentType.isEmpty || draft.fileAllowedTypes.isEmpty {
            draft.fileContentType = guessed(url, allowed: draft.fileAllowedTypes)
        }
        lastFolder = url.deletingLastPathComponent()
        model.currentDraft = draft
    }

    /// The content type to prefill: the guess from the name, or the spec's only allowed type.
    static func guessed(_ url: URL, allowed: [String]) -> String {
        let guess = UploadBridge.guessContentType(path: url.path)
        if allowed.count == 1, !allowed[0].contains("*"), guess == "application/octet-stream" { return allowed[0] }
        return guess
    }

    /// `file`, `file2`, `file3`... not used by another row.
    static func uniqueName(_ base: String, in parts: [DraftPart]) -> String {
        let names = Set(parts.map(\.name))
        guard names.contains(base) else { return base }
        var index = 2
        while names.contains("\(base)\(index)") { index += 1 }
        return "\(base)\(index)"
    }
}

/// One spec finding about the body, in the warning tone (a note: the request is still sent).
private struct FindingLine: View {
    let text: String
    var tone: Tone = .warn
    var help: String?

    init(finding: UploadFinding) {
        text = Self.sentence(finding.message)
        help = String(localized: "From the spec. The request is still sent.")
    }

    init(text: String, tone: Tone) {
        self.text = text
        self.tone = tone
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).accessibilityHidden(true)
            Text(verbatim: text).lineLimit(2)
        }
        .font(Typo.caption.weight(.medium))
        .foregroundStyle(tone == .bad ? Palette.bad.color : Palette.warn.color)
        .help(help ?? text)
    }

    /// The checker's text starts lower case ("the spec expects..."); shown as a sentence.
    static func sentence(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }
}
