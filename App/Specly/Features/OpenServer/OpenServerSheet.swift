import AppKit
import Observation
import SpeclyCore
import SpeclyOpenAPI
import SwiftUI
import UniformTypeIdentifiers

/// State of the first 30 seconds: paste a URL, probe well-known spec paths, build the collection.
///
/// Live mode runs the core's `SpecDiscovery` over `NIOSpecFetcher`. Rows appear as each fetch
/// starts and finishes (in order, through an `AsyncStream`), then discovery's own attempts add
/// the accepted/rejected reason. Mock mode replays the fixed probe list.
@MainActor
@Observable
final class OpenServerModel {
    enum Phase: Equatable { case input, probing, done, failed(String) }

    let isLive: Bool
    var url: String
    var phase: Phase = .input
    var probes: [ProbeStep] = []
    var builtGroups: [RequestGroup] = []
    /// The spec found, ready for `AppModel.open(_:)`.
    private(set) var api: LiveAPI?
    /// Wall time of the last discovery.
    private(set) var elapsed: Double = 0
    private var rowForURL: [String: Int] = [:]
    /// Discovery's own attempts from the last run (for the live run summary).
    private(set) var attempts: [ProbeAttempt] = []
    private var task: Task<Void, Never>?
    /// Shown as a sheet when the spec answered 401; `signInNeeded` keeps it for the Sign in button.
    var credentialRequest: SpecCredentialRequest?
    private(set) var signInNeeded: SpecCredentialRequest?
    /// Credentials entered in this session, by origin. Saved ones come from `credentialStore`.
    private var sessionCredentials: [String: SpecCredentials] = [:]
    /// Spec credentials in the Keychain (`spec-source/<origin>/credentials`).
    var credentialStore = SpecCredentialStore()

    init(isLive: Bool) {
        self.isLive = isLive
        self.url = isLive ? "https://petstore.swagger.io/" : "http://localhost:3000"
    }

    func reset() {
        task?.cancel()
        phase = .input
        probes = []
        builtGroups = []
        api = nil
        rowForURL = [:]
    }

    /// Starts discovery. `instant` jumps to the final mock state (snapshots).
    func start(instant: Bool = false) {
        if isLive {
            startLive()
            return
        }
        phase = .probing
        probes = []
        builtGroups = []
        if instant {
            probes = MockData.probes
            finish()
            return
        }
        Task { @MainActor in
            for step in MockData.probes {
                var pending = step
                pending.outcome = .pending
                withMotion(Motion.gentle) { probes.append(pending) }
                try? await Task.sleep(for: .seconds(Motion.reduceMotion ? 0.05 : Motion.stagger))
                withMotion(Motion.snappy) { probes[probes.count - 1] = step }
            }
            let step = Motion.staggerStep(count: MockData.groups.count)
            for group in MockData.groups {
                try? await Task.sleep(for: .seconds(Motion.reduceMotion ? 0 : step))
                withMotion(Motion.land) { builtGroups.append(group) }
            }
            withMotion(Motion.gentle) { phase = .done }
        }
    }

    /// Shows probing in progress: two finished, one pending (snapshots).
    func showMidProbe() {
        phase = .probing
        var steps = Array(MockData.probes.prefix(3))
        steps[2].outcome = .pending
        probes = steps
        builtGroups = []
    }

    private func finish() {
        builtGroups = MockData.groups
        phase = .done
    }

    // MARK: Live discovery

    private func startLive() {
        reset()
        var text = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("/") || text.hasPrefix("~/") {
            let expanded = (text as NSString).expandingTildeInPath
            openLocalSpec(at: URL(fileURLWithPath: expanded))
            return
        }
        if text.hasPrefix("file://"), let fileURL = URL(string: text), fileURL.isFileURL {
            openLocalSpec(at: fileURL)
            return
        }
        if !text.contains("://") { text = "http://" + text }
        guard let base = URL(string: text), base.host != nil else {
            phase = .failed(String(localized: "That address is not a valid URL"))
            return
        }
        phase = .probing
        signInNeeded = nil
        let credentials = credentialStore.discoveryCredentials(for: base).merging(sessionCredentials) { _, session in session }
        let (events, continuation) = AsyncStream.makeStream(of: NIOSpecFetcher.Event.self)
        let plain = NIOSpecFetcher(onEvent: { continuation.yield($0) })
        let fetcher: any SpecFetcher = plain
        task = Task { @MainActor [weak self] in
            let started = Date()
            let consumer = Task { @MainActor [weak self] in
                for await event in events { self?.handle(event, base: base) }
            }
            let result = await SpecDiscovery(fetcher: fetcher, credentials: credentials).discover(from: base)
            continuation.finish()
            await consumer.value
            guard let self, !Task.isCancelled else { return }
            self.elapsed = Date().timeIntervalSince(started)
            await self.finish(result, base: base)
        }
    }

    /// Parses a local OpenAPI 3.0/3.1 or Swagger 2.0 file (`.json`, `.yaml`, `.yml`) from disk.
    func openLocalSpec(at fileURL: URL) {
        reset()
        url = (fileURL.path as NSString).abbreviatingWithTildeInPath
        phase = .probing
        signInNeeded = nil
        let name = fileURL.lastPathComponent
        probes = [ProbeStep(path: name, outcome: .pending, ms: 0, key: fileURL.path)]
        task = Task { @MainActor [weak self] in
            let started = Date()
            let parsedResult: Result<LiveAPI, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    let data = try Data(contentsOf: fileURL)
                    let parsed = try SpecParser.parse(data)
                    return .success(LiveAPI(parsed: parsed, specURL: fileURL))
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self, !Task.isCancelled else { return }
            self.elapsed = Date().timeIntervalSince(started)
            let ms = Int((self.elapsed * 1000).rounded())
            switch parsedResult {
            case let .success(api):
                self.api = api
                withMotion(Motion.base) {
                    self.probes = [ProbeStep(path: name, outcome: .found(api.summary), ms: ms, key: fileURL.path)]
                }
                let step = Motion.staggerStep(count: api.groups.count)
                for group in api.groups {
                    try? await Task.sleep(for: .seconds(Motion.reduceMotion ? 0 : step))
                    withMotion(Motion.land) { self.builtGroups.append(group) }
                }
                withMotion(Motion.base) { self.phase = .done }
            case let .failure(error):
                let reason: String
                if let parseError = error as? SpecParseError {
                    reason = Self.notASpecReason(parseError.code.rawValue)
                } else {
                    reason = error.localizedDescription
                }
                withMotion(Motion.base) {
                    self.probes = [ProbeStep(path: name, outcome: .rejected(status: nil, reason: reason), ms: ms, key: fileURL.path)]
                    self.phase = .failed(String(localized: "Could not read \(name): \(reason)"))
                }
            }
        }
    }

    /// The headers discovery used for `url`'s origin (session credentials first, then saved ones), so
    /// spec checks after opening are allowed in the same way.
    func specHeaders(for url: URL) -> [HTTPHeader] {
        let origin = SpecCredentials.origin(of: url)
        return (sessionCredentials[origin] ?? credentialStore.credentials(for: url))?.headers ?? []
    }

    /// Forgets credentials entered in this session (not the saved ones). Scripted runs start clean.
    func forgetSessionCredential() {
        sessionCredentials = [:]
        credentialRequest = nil
        signInNeeded = nil
    }

    /// Retries discovery with credentials from the sign-in sheet, saving them first when asked.
    func retry(with value: SpecCredentials, save: Bool, for request: SpecCredentialRequest) {
        if save { try? credentialStore.save(value, for: request.url) }
        sessionCredentials[SpecCredentials.origin(of: request.url)] = value
        credentialRequest = nil
        start()
    }

    /// The docs viewer discovery saw (`Swagger UI`, `ReDoc`, ...), from its attempts or from a
    /// probe row, when the run ended without a spec.
    private func docsPageSeen(_ result: DiscoveryResult) -> String? {
        if let page = result.attempts.first(where: { $0.result == .docsPage }) { return page.detail ?? "docs" }
        if result.attempts.contains(where: { $0.result == .docsConfig }) { return "docs" }
        return nil
    }

    private static func outcome(_ attempt: ProbeAttempt, summary: String?) -> ProbeStep.Outcome {
        let detail = attempt.detail
        switch attempt.result {
        case .found: return .found(summary ?? "spec")
        case .notFound: return .rejected(status: attempt.status, reason: String(localized: "not found"))
        case .needsAuth: return .rejected(status: attempt.status, reason: String(localized: "needs sign-in") + (detail.map { " (\($0))" } ?? ""))
        case .notASpec: return .rejected(status: attempt.status, reason: notASpecReason(detail))
        case .docsPage: return .rejected(status: attempt.status, reason: String(localized: "docs page") + (detail.map { " \($0)" } ?? "") + String(localized: ", reading its spec"))
        case .docsConfig: return .rejected(status: attempt.status, reason: String(localized: "docs config") + (detail.map { ": \($0)" } ?? ""))
        case .redirected: return .rejected(status: attempt.status, reason: String(localized: "redirect → ") + (detail ?? ""))
        case .httpError: return .rejected(status: attempt.status, reason: String(localized: "HTTP error"))
        case .networkError: return .rejected(status: nil, reason: String(localized: "network error") + (detail.map { ": \($0)" } ?? ""))
        case .skipped: return .rejected(status: nil, reason: String(localized: "skipped (origin unreachable)"))
        case .tooManyRedirects: return .rejected(status: attempt.status, reason: String(localized: "too many redirects"))
        case .notNeeded: return .rejected(status: nil, reason: Self.notNeededReason)
        }
    }

    /// A plain sentence for why a document is not a spec. Discovery's detail is a parse code and
    /// a developer message (`notASpec: No `openapi` or `swagger` field...`), not for the list.
    static func notASpecReason(_ detail: String?) -> String {
        let detail = detail ?? ""
        if detail == "HTML page" { return String(localized: "a web page, not a spec") }
        if detail == "empty body" { return String(localized: "empty response, not a spec") }
        if detail.hasPrefix("unreadable") { return String(localized: "not JSON or YAML, not a spec") }
        if detail.hasPrefix("unsupportedVersion") { return String(localized: "an OpenAPI version Specly cannot read yet") }
        return String(localized: "not an OpenAPI or Swagger document")
    }

    nonisolated static var notNeededReason: String { String(localized: "not needed: spec already found") }

    private func display(_ url: URL, base: URL) -> String {
        guard url.host == base.host, url.scheme == base.scheme else { return url.absoluteString }
        var path = url.path.isEmpty ? "/" : url.path
        if let query = url.query { path += "?" + query }
        return path
    }

    private func handle(_ event: NIOSpecFetcher.Event, base: URL) {
        let key = event.url.absoluteString
        switch event.phase {
        case .started:
            rowForURL[key] = probes.count
            withMotion(Motion.gentle) {
                probes.append(ProbeStep(path: display(event.url, base: base), outcome: .pending, ms: 0, key: key))
            }
        case let .finished(status):
            guard let row = rowForURL[key] else { return }
            probes[row].ms = event.ms
            // Provisional until discovery says what it made of the answer.
            probes[row].outcome = (200..<300).contains(status) ? .pending : .rejected(status: status, reason: "")
        case let .failed(message):
            guard let row = rowForURL[key] else { return }
            probes[row].ms = event.ms
            probes[row].outcome = .rejected(status: nil, reason: message.contains("cancelled") ? String(localized: "stopped: spec already found") : String(localized: "network error: \(message)"))
        }
    }

    private func finish(_ result: DiscoveryResult, base: URL) async {
        var api: LiveAPI?
        if result.outcome == .found, let spec = result.spec, let specURL = result.specURL {
            api = await Task.detached(priority: .userInitiated) { LiveAPI(parsed: spec, specURL: specURL) }.value
            api?.pageURL = DiscoveryBridge.pageURL(result)
        }
        attempts = result.attempts
        // Discovery's report is the source of truth: every candidate in order, with status,
        // verdict and time. It replaces the rows streamed live while probing.
        let measured = Dictionary(probes.compactMap { probe in probe.key.map { ($0, probe.ms) } }, uniquingKeysWith: { first, _ in first })
        // Candidates after the winner were not needed: one summary row instead of dozens.
        let tried = result.attempts.enumerated().filter { $0.element.result != .notNeeded }
        let notNeeded = result.attempts.count - tried.count
        withMotion(Motion.snappy) {
            probes = tried.map { index, attempt in
                let display = URL(string: attempt.url).map { self.display($0, base: base) } ?? attempt.url
                return ProbeStep(path: display, outcome: Self.outcome(attempt, summary: api?.summary),
                                 ms: attempt.result == .notNeeded ? 0 : (attempt.elapsedMs ?? measured[attempt.url] ?? 0), key: "\(index)|\(attempt.url)")
            }
            if notNeeded > 0 {
                probes.append(ProbeStep(path: String(localized: "+\(notNeeded) more paths"), outcome: .rejected(status: nil, reason: Self.notNeededReason),
                                        ms: 0, key: "notNeeded"))
            }
        }
        // The address typed was the spec itself and it answered 401: ask for credentials rather
        // than quietly opening another spec found on the same server. Cancel keeps that one.
        if api != nil, result.specURL?.absoluteString != base.absoluteString,
           let denied = result.attempts.first(where: { $0.result == .needsAuth && $0.url == base.absoluteString }),
           let url = URL(string: denied.url) {
            let request = SpecCredentialRequest(url: url, scheme: denied.detail,
                                                rejected: sessionCredentials[SpecCredentials.origin(of: url)] != nil || credentialStore.credentials(for: url) != nil)
            signInNeeded = request
            credentialRequest = request
        }
        if let api {
            self.api = api
            let step = Motion.staggerStep(count: api.groups.count)
            for group in api.groups {
                try? await Task.sleep(for: .seconds(Motion.reduceMotion ? 0 : step))
                withMotion(Motion.land) { builtGroups.append(group) }
            }
            withMotion(Motion.gentle) { phase = .done }
        } else if result.outcome == .needsAuth {
            phase = .failed(String(localized: "The spec needs sign-in") + (result.authScheme.map { " (\($0))" } ?? "") + ": " + (result.authURL?.absoluteString ?? ""))
            if let required = result.authRequired {
                let request = SpecCredentialRequest(required)
                signInNeeded = request
                credentialRequest = request
            }
        } else if let viewer = docsPageSeen(result) {
            // A docs viewer answered but no spec could be read from it: point at the next step.
            phase = .failed(String(localized: "Found a \(viewer) page but could not read its spec. Try pasting the spec file URL (e.g. .../openapi.json)."))
        } else {
            phase = .failed(String(localized: "No spec found at \(base.absoluteString)"))
        }
    }
}

/// The Open server sheet (⌘O).
struct OpenServerSheet: View {
    @Bindable var model: OpenServerModel
    var onClose: () -> Void = {}
    var onOpen: () -> Void = {}

    @FocusState private var fieldFocused: Bool
    @State private var urlFocused = false
    @SwiftUI.Environment(Theme.self) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Open an API").font(Typo.title)
                Text("Paste a dev server address, or choose a local OpenAPI file (.json, .yaml). No account needed.")
                    .font(Typo.callout)
                    .foregroundStyle(Palette.muted.color)
            }

            HStack(spacing: Space.s) {
                HStack(spacing: Space.s) {
                    Image(systemName: "globe").foregroundStyle(Palette.faint.color)
                    CommitTextField(text: $model.url, placeholder: "https://api.example.com", font: Typo.nsCode(),
                                    accessibilityLabel: String(localized: "Server address"),
                                    onFocus: { urlFocused = $0 }, onSubmit: { model.start() })
                        .focused($fieldFocused)
                }
                .padding(.horizontal, Space.m)
                .frame(height: 34)
                .background(Palette.codeBackground.color, in: RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
                    .strokeBorder(fieldFocused || urlFocused ? theme.accent.base.color : Palette.line.color, lineWidth: fieldFocused || urlFocused ? 2 : 1))
                Button("Find spec") { model.start() }
                    .buttonStyle(.specly(.primary, size: .large))
                    .disabled(model.phase == .probing)
            }

            if model.phase != .input {
                probeList
                    .transition(.opacity.combined(with: .move(edge: .top)))
            } else {
                hints
            }

            if !model.builtGroups.isEmpty {
                collectionPreview
                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(statusLine)
                        .font(Typo.callout)
                        .foregroundStyle(statusColor)
                        .lineLimit(2)
                        .contentTransition(.opacity)
                    if model.phase == .done, let api = model.api {
                        // Where the spec came from: the local file, the docs page that named it, else the spec URL.
                        let shownSource = api.specURL.isFileURL
                            ? (api.specURL.path as NSString).abbreviatingWithTildeInPath
                            : api.specURL.absoluteString
                        Text(api.pageURL == nil ? String(localized: "Spec: \(shownSource)")
                                                : String(localized: "Found through \(api.sourceURL.absoluteString)"))
                            .font(Typo.caption).foregroundStyle(Palette.muted.color)
                            .lineLimit(1).truncationMode(.middle)
                            .help(api.pageURL == nil ? (api.specURL.isFileURL ? api.specURL.path : api.specURL.absoluteString)
                                  : String(localized: "Docs page \(api.sourceURL.absoluteString), spec read from \(api.specURL.absoluteString)"))
                    }
                }
                Spacer()
                if model.phase == .done {
                    Button("Close", action: onClose).buttonStyle(.speclySecondary)
                    Button("Open collection", action: onOpen)
                        .buttonStyle(.speclyPrimary)
                        .keyboardShortcut(.defaultAction)
                } else {
                    if let request = model.signInNeeded, model.credentialRequest == nil {
                        Button("Sign in…") { model.credentialRequest = request }
                            .buttonStyle(.speclySecondary)
                    }
                    Button("Open File…", action: chooseLocalSpecFile)
                        .buttonStyle(.speclySecondary)
                        .disabled(model.phase == .probing)
                        .help(String(localized: "Choose a local OpenAPI or Swagger file (.json, .yaml, .yml)"))
                    Button("Use sample API") {
                        model.url = model.isLive ? "https://petstore.swagger.io/" : "http://localhost:4010"
                        model.start()
                    }
                        .buttonStyle(.speclyGhost)
                    Button("Close", action: onClose)
                        .buttonStyle(.speclySecondary)
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(Space.xl)
        .frame(width: 640)
        .sheetBackground()
        .dropDestination(for: URL.self) { urls, _ in
            guard model.isLive, let file = urls.first(where: { $0.isFileURL }),
                  ["json", "yaml", "yml"].contains(file.pathExtension.lowercased()) else { return false }
            model.openLocalSpec(at: file)
            return true
        }
        .motion(Motion.gentle, value: model.phase)
        .onAppear { fieldFocused = true }
        .sheet(item: $model.credentialRequest) { request in
            SpecCredentialsSheet(request: request,
                                 onSubmit: { credential, save in model.retry(with: credential, save: save, for: request) },
                                 onCancel: { model.credentialRequest = nil })
                .speclyTheme()
        }
    }

    private func chooseLocalSpecFile() {
        let panel = NSOpenPanel()
        var types: [UTType] = [.json, .yaml]
        if let yml = UTType(filenameExtension: "yml") { types.append(yml) }
        panel.allowedContentTypes = types
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Open Spec")
        panel.message = String(localized: "Choose an OpenAPI 3.0, OpenAPI 3.1, or Swagger 2.0 file.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if model.isLive {
            model.openLocalSpec(at: url)
        } else {
            model.url = url.lastPathComponent
            model.start()
        }
    }

    private var statusLine: String {
        switch model.phase {
        case .input: String(localized: "Specly looks for the spec at well-known paths and on Swagger UI pages")
        case .probing:
            model.isLive ? String(localized: "Trying \(model.probes.count) paths…") : String(localized: "Trying \(model.probes.count) of \(MockData.probes.count) paths…")
        case .done:
            readyLine
                + (model.isLive ? String(format: " · %.1f s", model.elapsed) : "")
        case let .failed(message): message
        }
    }

    private var statusColor: Color {
        switch model.phase {
        case .done: Palette.ok.color
        case .failed: Palette.bad.color
        default: Palette.muted.color
        }
    }

    private var hints: some View {
        HStack(spacing: Space.s) {
            ForEach(["/openapi.json", "/swagger.json", "/v3/api-docs", "/docs/openapi.json", "/api-json"], id: \.self) { path in
                Text(path)
                    .font(Typo.codeSmall)
                    .foregroundStyle(Palette.muted.color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Palette.selection.color.opacity(0.7), in: RoundedRectangle(cornerRadius: Radius.xs, style: .continuous))
            }
        }
    }

    private var probeList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                probeRows
            }
            .frame(maxHeight: model.probes.count > 7 ? 260 : nil)
            .fixedSize(horizontal: false, vertical: model.probes.count <= 7)
            .onChange(of: model.probes.count) {
                if let last = model.probes.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
        .speclyCard(fill: Palette.codeBackground.color)
    }

    private var probeRows: some View {
        VStack(spacing: 0) {
            ForEach(Array(model.probes.enumerated()), id: \.element.id) { index, probe in
                if index > 0 { Divider().overlay(Palette.line.color) }
                HStack(spacing: Space.m) {
                    if probe.key == "notNeeded" {
                        Color.clear.frame(width: 44, height: 1)
                    } else {
                        MethodBadge(method: .GET)
                    }
                    Text(probe.path).font(Typo.codeSmall)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(probe.key ?? probe.path)
                    Spacer(minLength: Space.s)
                    switch probe.outcome {
                    case .pending:
                        ProgressView().controlSize(.mini)
                    case let .found(detail):
                        Label(detail, systemImage: "checkmark.circle.fill")
                            .font(Typo.callout.weight(.semibold))
                            .foregroundStyle(Palette.ok.color)
                        Text(verbatim: "\(probe.ms) ms").font(Typo.digits(11)).foregroundStyle(Palette.faint.color)
                    case let .rejected(code, reason):
                        if !reason.isEmpty {
                            Text(reason).font(Typo.caption).foregroundStyle(Palette.muted.color).lineLimit(1)
                                .truncationMode(.tail)
                                .help(reason)
                        }
                        if let code {
                            Text(verbatim: "\(code)").font(Typo.digits(12, weight: .medium))
                                .foregroundStyle(code >= 500 ? Palette.bad.color : Palette.faint.color)
                        } else if reason != OpenServerModel.notNeededReason {
                            Image(systemName: "xmark.circle").foregroundStyle(Palette.faint.color)
                                .accessibilityLabel("Failed")
                        }
                        if probe.ms > 0 {
                            Text(verbatim: "\(probe.ms) ms").font(Typo.digits(11)).foregroundStyle(Palette.faint.color)
                        }
                    }
                }
                .padding(.horizontal, Space.m)
                .frame(height: 32)
                .id(probe.id)
                .transition(.opacity.combined(with: .move(edge: .leading)))
            }
        }
    }

    /// The first path segment every request shares (`/api`), dropped in the preview so the
    /// distinctive part fits; the full path is in the tooltip.
    private var sharedPrefix: String {
        let paths = model.builtGroups.flatMap { $0.items.map(\.path) }
        guard let first = paths.first, first.hasPrefix("/"),
              let segment = first.dropFirst().split(separator: "/").first.map({ "/" + $0 }),
              !segment.contains("{"), paths.count > 1,
              paths.allSatisfy({ $0.hasPrefix(segment + "/") }) else { return "" }
        return segment
    }

    private func shortPath(_ path: String) -> String {
        let prefix = sharedPrefix
        return prefix.isEmpty ? path : String(path.dropFirst(prefix.count))
    }

    /// `Collection ready: 3 groups, 1 request`; counts use the String Catalog's plural rules.
    private var readyLine: String {
        let requests = String(localized: "\(model.builtGroups.reduce(0) { $0 + $1.items.count }) requests")
        let tagged = model.builtGroups.filter { !$0.tag.isEmpty }.count
        if tagged == 0 { return String(localized: "Collection ready: \(requests)") }
        return String(localized: "Collection ready: \(String(localized: "\(tagged) groups")), \(requests)")
    }

    private var collectionPreview: some View {
        let groups = model.builtGroups
        let tagged = groups.contains { !$0.tag.isEmpty }
        let rows = groups.reduce(0) { $0 + $1.items.count + ($1.tag.isEmpty ? 0 : 1) }
        return VStack(alignment: .leading, spacing: Space.s) {
            HStack {
                SectionLabel(text: String(localized: "Collection preview"))
                Spacer()
                Text(previewCaption(tagged: tagged)).font(Typo.caption).foregroundStyle(Palette.faint.color)
            }
            // The list the sidebar will show: tag headers with counts, one line per request.
            // Every request is here; a long spec scrolls inside the card.
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(groups) { group in
                        if !group.tag.isEmpty {
                            HStack(spacing: Space.xs) {
                                Text(verbatim: group.tag).font(Typo.captionStrong).foregroundStyle(Palette.muted.color)
                                Text(verbatim: "\(group.items.count)").font(Typo.digits(10.5)).foregroundStyle(Palette.faint.color)
                            }
                            .frame(height: Self.previewRow, alignment: .bottom)
                            .padding(.horizontal, Space.s)
                        }
                        ForEach(group.items) { item in
                            HStack(spacing: Space.s) {
                                MethodBadge(method: item.method, width: 44)
                                Text(verbatim: shortPath(item.path))
                                    .font(Typo.codeSmall)
                                    .lineLimit(1).truncationMode(.middle)
                                    .layoutPriority(1)
                                if let title = item.title, !title.isEmpty, title != item.path {
                                    Text(verbatim: title)
                                        .font(Typo.caption).foregroundStyle(Palette.faint.color)
                                        .lineLimit(1).truncationMode(.tail)
                                }
                                Spacer(minLength: 0)
                            }
                            .frame(height: Self.previewRow)
                            .padding(.horizontal, Space.s)
                            .help(item.title.map { "\($0)\n\(item.method.rawValue) \(item.path)" } ?? "\(item.method.rawValue) \(item.path)")
                        }
                    }
                }
                .padding(.vertical, Space.xs)
            }
            .frame(height: min(CGFloat(rows) * Self.previewRow + Space.s, Self.previewMaxHeight))
            .speclyCard()
        }
    }

    /// One preview line: the sidebar's compact row height.
    private static let previewRow: CGFloat = 24
    private static let previewMaxHeight: CGFloat = previewRow * 10 + Space.s

    private func previewCaption(tagged: Bool) -> String {
        var parts: [String] = []
        if tagged { parts.append(String(localized: "grouped by tag")) }
        if !sharedPrefix.isEmpty { parts.append(String(localized: "paths under \(sharedPrefix)")) }
        parts.append(String(localized: "sample bodies from schemas"))
        return parts.joined(separator: " · ")
    }
}
