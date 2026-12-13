import AppKit
import SpeclyAuth
import SpeclyCore
import SpeclyHTTP
import SpeclyOpenAPI

/// `--live-snapshot <dir> [--live-url <url>]`: drives the real flow against a live API and
/// captures real windows (ScreenCaptureKit) in light and dark, then quits.
///
/// Flow per appearance: Open server (capture while probing and when done), open the collection,
/// then send `GET /pet/findByStatus?status=available`, `GET /store/inventory`, `GET /pet/{petId}`
/// with an id from the first response (plus its Timeline tab), and `GET /pet/{petId}` with an id
/// that should 404. Writes `summary.md` with what each step returned.
@MainActor
final class LiveSnapshotRunner {
    private let delegate: AppDelegate
    private let directory: URL
    private let baseURL: String
    private var log: [String] = []
    private var files: [String] = []

    init(delegate: AppDelegate, directory: URL, baseURL: String) {
        self.delegate = delegate
        self.directory = directory
        self.baseURL = baseURL
    }

    private var main: MainWindowController { delegate.ensureMainWindow() }
    private var model: AppModel { delegate.model }

    /// Refusals the run provoked on purpose (the guard check); any other one fails the run.
    private var expectedBlocks = 0

    func run() async {
        // Structural: the model refuses writes and sign-ins to hosts that are not this Mac.
        model.localWritesOnly = true
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        log.append("Base URL: \(baseURL)")
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            await runFlow(variant: name)
        }
        let text = (["# Live run", ""] + log.map { $0.isEmpty ? "" : "- \($0)" } + ["", "## Files", ""] + files.map { "- `\($0)`" })
            .joined(separator: "\n") + "\n"
        try? text.write(to: directory.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8)
        print(text)
        let unexpected = model.blockedWrites.count - expectedBlocks
        if unexpected > 0 {
            let message = "RUN FAILED: the write guard refused \(unexpected) request(s) this run tried to send:\n" + model.blockedWrites.joined(separator: "\n")
            FileHandle.standardError.write(Data((message + "\n").utf8))
            try? message.write(to: directory.appendingPathComponent("RUN-FAILED.txt"), atomically: true, encoding: .utf8)
            exit(1)
        }
        NSApp.terminate(nil)
    }

    private func runFlow(variant: String) async {
        log.append("")
        log.append("**\(variant)**")
        delegate.welcomeWindow?.orderOut(nil)
        model.response = .idle
        model.responseTab = .body
        main.window?.setFrame(NSRect(x: 80, y: 60, width: 1440, height: 900), display: true)
        main.showWindow(nil)
        WindowCapture.forceActivate()
        main.window?.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(500))

        // Open server.
        main.openServerModel.forgetSessionCredential()
        main.presentOpenServer(instant: false, url: baseURL, autoStart: true)
        let sheetModel = main.openServerModel
        _ = await waitUntil(seconds: 10) { sheetModel.probes.count >= 2 || sheetModel.phase != .probing }
        try? await Task.sleep(for: .milliseconds(120))
        await capture("open-server-probing--\(variant)")
        let found = await waitUntil(seconds: 90) {
            if case .probing = sheetModel.phase { return false }
            return true
        }
        try? await Task.sleep(for: .milliseconds(900))
        await capture((sheetModel.api == nil ? "open-server-failed--" : "open-server-done--") + variant)
        if case let .failed(message) = sheetModel.phase { log.append("Open server failed: \(message)") }

        try? await Task.sleep(for: .milliseconds(300))
        // Spec behind 401: the sign-in sheet, then a retry with the dev server's spec credentials.
        if let request = sheetModel.credentialRequest {
            try? await Task.sleep(for: .milliseconds(600))
            await capture("spec-401-sheet--\(variant)")
            log.append("spec 401: sheet for \(request.url.absoluteString), challenge \(request.scheme ?? "none")")
            sheetModel.retry(with: .basic(username: "spec", password: "spec-pass"), save: false, for: request)
            let retried = await waitUntil(seconds: 30) {
                if case .probing = sheetModel.phase { return false }
                return true
            }
            try? await Task.sleep(for: .milliseconds(900))
            await capture("spec-401-retried--\(variant)")
            log.append("spec 401 retry: \(retried ? "\(sheetModel.phase)" : "timed out"), spec \(sheetModel.api?.title ?? "-")")
        }
        log.append(String(format: "Open server: %@ in %.2f s, %d probe rows", "\(sheetModel.phase)", sheetModel.elapsed, sheetModel.probes.count))
        for probe in sheetModel.probes {
            log.append("  probe `\(probe.path)` \(probe.outcome) \(probe.ms) ms")
        }
        for attempt in sheetModel.attempts {
            log.append("  attempt \(attempt.result.rawValue) \(attempt.status.map(String.init) ?? "-") \(attempt.url) \(attempt.detail ?? "")")
        }
        guard found, sheetModel.api != nil else {
            log.append("No spec found; stopping.")
            main.dismissSheet()
            return
        }
        main.openFoundAPI()
        try? await Task.sleep(for: .milliseconds(600))
        log.append("Collection: \(model.live?.title ?? "-"), \(model.endpointCount) requests, base \(model.baseURL)")

        // Knowns Team API: a required string param with no example stays empty and blocks Send.
        if let inviteID = model.live?.operations.first(where: { $0.value.method.rawValue == "get" && $0.value.path == "/api/invite/{token}" })?.key {
            await send("/api/setup/status", params: [:], name: "main-setup-status--\(variant)")
            model.selectedRequestID = inviteID
            try? await Task.sleep(for: .milliseconds(600))
            let missing = model.currentDraft?.missingRequired.map(\.name) ?? []
            model.send()  // must be refused while `token` is empty
            try? await Task.sleep(for: .milliseconds(300))
            log.append("invite before fill: missing \(missing), send refused: \(!model.isSending), url \(model.currentDraft?.resolved(baseURL: model.baseURL).url ?? "-")")
            await capture("main-invite-missing-token--\(variant)")
            await captureNarrow("narrow-invite--\(variant)")
            await send("/api/invite/{token}", params: ["token": "demo-token-not-real-123456"], name: "main-invite-filled--\(variant)")
            return
        }

        // `SPECLY_RUN_FLOW=upload`: the upload checks, also on the dev auth server (POST /api/upload).
        if ProcessInfo.processInfo.environment["SPECLY_RUN_FLOW"] == "upload", AppModel.isLocalHost(model.baseURL) {
            await uploadFlow(variant: variant)
            return
        }

        // Dev auth server: Set up, identities, Test login, login, refresh, 401 resend, API key,
        // Basic, OAuth 2 client credentials.
        if model.live?.operations.values.contains(where: { $0.path == "/auth/login" }) ?? false {
            await authFlow(variant: variant)
            return
        }

        // Uploads: only against our own servers on this Mac (dev auth server /api/upload, the
        // local test server). Never a write request to a third-party API such as petstore.
        if AppModel.isLocalHost(model.baseURL), let live = model.live, live.operations.values.contains(where: { op in
            live.uploads.templates(for: op).contains { $0.kind == .multipart || $0.kind == .file } }) {
            await uploadFlow(variant: variant)
            return
        }

        // Local drift demo server (scratchpad/driftserver): one matching, drifting, undeclared status.
        if model.live?.operations.values.contains(where: { $0.path == "/users/{id}" }) ?? false {
            await send("/users/{id}", params: ["id": "7"], name: "main-user-7-match--\(variant)")
            await send("/users/{id}", params: ["id": "42"], name: "main-user-42-drift--\(variant)")
            await send("/users", params: [:], name: "main-users-list-drift--\(variant)")
            await send("/users/{id}", params: ["id": "999"], name: "main-user-999-undeclared--\(variant)")
            return
        }

        // Sends.
        await send("/pet/findByStatus", params: ["status": "available"], name: "main-findByStatus--\(variant)")
        let petID = firstPetID() ?? "1"
        await send("/pet/findByStatus", params: ["status": "pending,sold"], name: "main-findByStatus-pending-sold--\(variant)")
        await send("/store/inventory", params: [:], name: "main-inventory--\(variant)")
        await captureNarrow("narrow-inventory--\(variant)")
        // The long upload path at the narrowest request column: the server gives way first.
        // Selected only, never sent (petstore gets GET requests only).
        if let upload = model.live?.operations.first(where: { $0.value.method.rawValue == "post" && $0.value.path == "/pet/{petId}/uploadImage" })?.key {
            model.selectedRequestID = upload
            model.setParam("petId", to: "10")
            model.requestTab = .body
            model.response = .idle
            try? await Task.sleep(for: .milliseconds(500))
            await captureNarrow("narrow-uploadImage--\(variant)")
            // Guard check: a POST to petstore must be refused before it leaves the app.
            let before = model.blockedWrites.count
            expectedBlocks += 1
            model.send()
            try? await Task.sleep(for: .milliseconds(300))
            let blocked = model.blockedWrites.count == before + 1 && !model.isSending
            log.append("guard check POST uploadImage on petstore: " + (blocked ? "blocked (\(model.blockedWrites.last ?? ""))" : "NOT BLOCKED"))
            await capture("guard-blocked-post--\(variant)")
            if !blocked { expectedBlocks -= 1; model.blockedWrites.append("guard check failed: POST to petstore was not refused") }
            log.append("uploadImage body: \(model.currentDraft?.bodyKind.rawValue ?? "-"), parts " + (model.currentDraft?.parts.map(\.name).joined(separator: ", ") ?? "-"))
            model.requestTab = .params
        }
        await send("/pet/{petId}", params: ["petId": petID], name: "main-pet-\(petID)--\(variant)")
        model.responseTab = .timeline
        try? await Task.sleep(for: .milliseconds(700))
        await capture("timeline--\(variant)")
        model.responseTab = .body
        await send("/pet/{petId}", params: ["petId": "987654321012"], name: "main-pet-404--\(variant)")

        // Transport errors must show in the pane, never crash: DNS failure, then connection refused.
        let realBase = model.baseURL
        model.baseURL = "https://no-such-host.specly.invalid/v2"
        await send("/store/inventory", params: [:], name: "error-dns--\(variant)")
        model.baseURL = "http://127.0.0.1:9"
        await send("/store/inventory", params: [:], name: "error-refused--\(variant)")
        model.baseURL = realBase
    }

    private func send(_ path: String, params: [String: String], name: String) async {
        guard let id = model.live?.operations.first(where: { $0.value.method.rawValue == "get" && $0.value.path == path })?.key else {
            log.append("\(name): no GET \(path) in spec")
            return
        }
        model.selectedRequestID = id
        for (key, value) in params { model.setParam(key, to: value) }
        let started = Date()
        model.send()
        _ = await waitUntil(seconds: 40) { !self.model.isSending }
        let wall = Date().timeIntervalSince(started)
        try? await Task.sleep(for: .milliseconds(900))
        await capture(name)
        switch model.response {
        case let .loaded(display, document):
            let issues = display.issues.prefix(3).map { "\($0.field): \($0.message)" }.joined(separator: "; ")
            log.append(String(format: "%@: %d %@, %d ms (wall %.2f s), %@, %d lines, findings %d (mismatch %d), annotated lines %d%@",
                              name, display.statusCode, display.statusText, display.durationMs, wall,
                              ByteCountFormatter.string(fromByteCount: Int64(display.sizeBytes), countStyle: .file),
                              document.lineCount, display.totalIssueCount ?? 0, display.mismatchCount, document.annotations.count,
                              issues.isEmpty ? "" : " · " + issues))
            log.append("  checked: \(display.checkedAgainst); timeline: " + display.timeline.map { "\($0.title) \($0.msText)" }.joined(separator: ", "))
        case let .failed(code, message, url):
            log.append("\(name): FAILED \(code) \(message) \(url)")
        default:
            log.append("\(name): no response")
        }
    }

    private func select(_ path: String) async {
        guard let id = model.live?.operations.first(where: { $0.value.method.rawValue == "get" && $0.value.path == path })?.key else { return }
        model.selectedRequestID = id
        try? await Task.sleep(for: .milliseconds(400))
    }

    private func authFlow(variant: String) async {
        guard let store = model.authStore else { return }
        log.append("auth base URL: \(model.baseURL)")
        let env = model.baseURL
        await model.forgetAllAuth()
        // Expiry refresh: wait out the access token (dev server: 30 s, `--token-ttl`).
        let environment = ProcessInfo.processInfo.environment
        let ttl = Double(environment["SPECLY_AUTH_TTL"] ?? "") ?? 30
        // Dev auth server credentials (worker-0's report).
        let admin = ("admin@specly.dev", "admin-pass"), member = ("member@specly.dev", "member-pass")

        await select("/api/me")
        model.requestTab = .params
        log.append("auth note: \(model.authNote ?? "none"); suggestions: \(model.authSuggestions.map { "\($0.scheme) → \($0.auth.typeName)" })")
        await capture("auth-note-setup--\(variant)")

        model.setUpAuthFromSpec()
        try? await Task.sleep(for: .milliseconds(600))
        log.append("set up: level \(model.authEditorLevel), effective \(model.effectiveAuth.auth.typeName) from \(model.effectiveAuth.level.map { "\($0)" } ?? "-")")
        await capture("auth-setup-login-flow--\(variant)")

        store.addIdentity("admin", in: env)
        store.setCredential(admin.0, for: .username, identity: "admin", environment: env)
        store.setCredential(admin.1, for: .password, identity: "admin", environment: env)
        model.authChanged()
        if case let .login(flow) = model.effectiveAuth.auth { await model.runTestLogin(.login(flow)) }
        try? await Task.sleep(for: .milliseconds(700))
        if case let .done(state) = model.loginTest {
            log.append("test login: token \(state.accessToken.map(JWT.masked) ?? "-"), expires \(state.expiresAt.map { "\($0)" } ?? "-"), claims \(state.accessToken.flatMap(JWT.init)?.claims.map(\.name) ?? [])")
        } else {
            log.append("test login: \(model.loginTest)")
        }
        await capture("auth-test-login--\(variant)")

        // Secrets: in the Keychain, not in the settings file.
        let keychainHas = (try? store.secrets.secret(for: store.secretKey(.password, identity: "admin", environment: env))) == admin.1
        let file = store.settingsFileURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        log.append("secrets: secret store has admin password: \(keychainHas); settings file \(store.settingsFileURL?.lastPathComponent ?? "-") contains a secret value: \(file.contains(admin.1))")

        // First send signs in (fresh session).
        model.authChanged()
        await sendSelected("auth-send-login--\(variant)")
        await captureTimeline("auth-timeline-login--\(variant)")
        // Expiry known: the token is refreshed before the send once it is about to expire.
        log.append("waiting \(Int(ttl) + 1) s for the token to expire")
        try? await Task.sleep(for: .seconds(ttl + 1))
        await sendSelected("auth-send-refresh--\(variant)")
        await captureTimeline("auth-timeline-refresh--\(variant)")
        // Revoked on the server (refresh token still valid): 401, refresh, one resend, 200.
        await model.refreshTokenStatus()
        if let token = model.tokenStatus?.accessToken {
            let revoke = try? await NIOHTTPTransport().send(ResolvedRequest(method: "POST", url: env + "/auth/revoke",
                                                                            headers: [HTTPHeader("Content-Type", "application/json")],
                                                                            body: .json(#"{"accessToken":"\#(token)"}"#)))
            log.append("revoke: \(revoke.map { "\($0.status)" } ?? "failed")")
            await sendSelected("auth-send-resent--\(variant)")
            await captureTimeline("auth-timeline-resent--\(variant)")
        }
        model.requestTab = .auth
        try? await Task.sleep(for: .milliseconds(500))
        await capture("auth-token-status--\(variant)")
        model.requestTab = .params
        logTypeMenu("auth-type-menu--\(variant)")

        // A second identity: its own credentials and token.
        store.addIdentity("member", in: env)
        store.setCredential(member.0, for: .username, identity: "member", environment: env)
        store.setCredential(member.1, for: .password, identity: "member", environment: env)
        model.authChanged()
        await sendSelected("auth-identity-member--\(variant)")
        model.selectIdentity("admin")
        model.authChanged()
        await sendSelected("auth-identity-admin-again--\(variant)")

        // Inherit: the request shows where its auth comes from.
        model.authEditorLevel = .request
        model.requestTab = .auth
        try? await Task.sleep(for: .milliseconds(400))
        await capture("auth-inherit--\(variant)")

        // Per-request auth on /api/items: API key, Basic, OAuth 2 client credentials.
        await select("/api/items")
        guard let items = model.currentOperation.map({ _ in model.selectedRequestID }) else { return }
        store.setAuth(.apiKey(name: "X-API-Key", value: "{{apiKey}}", location: .header), at: .request, operation: items)
        store.setCredential("specly-dev-key", for: .apiKey, identity: "admin", environment: env)
        model.authChanged()
        model.requestTab = .auth
        try? await Task.sleep(for: .milliseconds(400))
        await capture("auth-apikey-editor--\(variant)")
        logTypeMenu("auth-type-menu-own--\(variant)")
        await sendSelected("auth-apikey-sent--\(variant)")

        store.setAuth(.basic(username: "{{username}}", password: "{{password}}"), at: .request, operation: items)
        model.selectIdentity(nil)
        store.setCredential(admin.0, for: .username, identity: nil, environment: env)
        store.setCredential(admin.1, for: .password, identity: nil, environment: env)
        model.authChanged()
        await sendSelected("auth-basic-sent--\(variant)")

        store.setAuth(.oauth2(OAuth2Settings(grantType: "client_credentials", tokenURL: "{{origin}}/oauth/token", clientID: "{{clientId}}", clientSecret: "{{clientSecret}}", scope: "items:read")),
                      at: .request, operation: items)
        store.setCredential("specly-cli", for: .clientId, identity: nil, environment: env)
        store.setCredential("cli-secret", for: .clientSecret, identity: nil, environment: env)
        model.authChanged()
        model.requestTab = .auth
        try? await Task.sleep(for: .milliseconds(400))
        await capture("auth-oauth2-editor--\(variant)")
        await sendSelected("auth-oauth2-sent--\(variant)")
        await captureTimeline("auth-oauth2-timeline--\(variant)")

        // Cookie session (Better Auth style): sign in sets a cookie in this identity's jar.
        store.setAuth(.login(LoginFlow(
            request: LoginRequest(url: "{{origin}}/api/auth/sign-in/email", headers: [SpeclyCore.Parameter(name: "Origin", value: "{{origin}}")],
                                  body: .json(#"{"email":"{{username}}","password":"{{password}}"}"#)),
            extract: TokenExtraction(accessToken: nil, refreshToken: nil, expiresIn: nil),
            apply: TokenPlacement(location: .none, name: "", value: ""))), at: .request, operation: items)
        model.authChanged()
        await sendSelected("auth-cookie-session--\(variant)")
        await captureTimeline("auth-cookie-timeline--\(variant)")

        // Wrong password: the error says so.
        model.selectIdentity("admin")
        store.setCredential("wrong", for: .password, identity: "admin", environment: env)
        model.authChanged()
        await select("/api/me")
        await sendSelected("auth-login-failed--\(variant)")

        await model.forgetAllAuth()
        model.authChanged()
        let left = (try? store.secrets.secret(for: store.secretKey(.password, identity: "admin", environment: env))) ?? nil
        log.append("cleanup: secrets removed: \(left == nil)")
    }

    /// Logs the Auth tab's native menu (titles, checks, enabled). Menus are separate windows
    /// and window captures cannot show them; the screen is never captured.
    // MARK: Uploads

    /// Multipart with text and files, a file body, a missing file, a 50 MB upload with progress,
    /// and a cancel mid-way. Every file is created here in a new temp folder and deleted after.
    private func uploadFlow(variant: String) async {
        guard AppModel.isLocalHost(model.baseURL), let live = model.live else {
            log.append("upload flow skipped: \(model.baseURL) is not a server on this Mac")
            return
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("specly-upload-check-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // File panels would open here, never in the owner's folders.
        BodyFiles.lastFolder = folder
        let note = folder.appendingPathComponent("note.txt")
        try? Data(String(repeating: "Specly upload check. ", count: 100).utf8).write(to: note)
        let png = folder.appendingPathComponent("pixel.png")
        try? Self.pixelPNG().write(to: png)
        let big = folder.appendingPathComponent("big-50mb.bin")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        if let handle = try? FileHandle(forWritingTo: big) { try? handle.truncate(atOffset: 50 * 1024 * 1024); try? handle.close() }
        let missing = folder.appendingPathComponent("moved-away.png")
        // A spec with an API key scheme (the dev auth server): send with the dev key, set on the whole API.
        if let key = ProcessInfo.processInfo.environment["SPECLY_DEV_API_KEY"], let store = model.authStore,
           let scheme = live.spec.securitySchemes.first(where: { $0.type == "apiKey" }), let name = scheme.name {
            store.setAuth(.apiKey(name: name, value: key, location: .header), at: .api, operation: model.selectedRequestID)
            model.authChanged()
            log.append("upload auth: API key header \(name)")
        }
        log.append("upload files in \(folder.path): note.txt 2 KB, pixel.png, big-50mb.bin 50 MB")

        func operation(_ kind: BodyTemplate.Kind, preferring path: String? = nil) -> String? {
            let ids = live.operations.filter { live.uploads.templates(for: $0.value).contains { $0.kind == kind } }
            return (path.flatMap { p in ids.first { $0.value.path == p } } ?? ids.sorted { $0.key < $1.key }.first)?.key
        }
        func edit(_ change: (inout RequestDraft) -> Void) {
            guard var draft = model.currentDraft else { return }
            change(&draft)
            model.currentDraft = draft
        }

        // Multipart: the spec's prefill, then a text value and files (one fills the slot, one adds a row).
        if let id = operation(.multipart, preferring: "/api/upload") {
            model.selectedRequestID = id
            model.requestTab = .body
            edit { $0.bodyKind = .multipart }
            try? await Task.sleep(for: .milliseconds(500))
            await capture("upload-multipart-prefill--\(variant)")
            log.append("multipart prefill \(live.operations[id]?.path ?? id): " + (model.currentDraft?.parts.map { "\($0.name)(\($0.isFile ? "file" : "text"), \($0.enabled ? "on" : "off")\($0.required ? ", required" : ""))" }.joined(separator: ", ") ?? "-")
                       + "; findings: " + (model.currentDraft?.uploadFindings.map(\.message).joined(separator: "; ") ?? "-"))
            edit { draft in
                if let index = draft.parts.firstIndex(where: { !$0.isFile }) { draft.parts[index].value = "Round 5 upload check"; draft.parts[index].enabled = true }
            }
            let slot = model.currentDraft?.parts.first { $0.isFile }?.id
            BodyFiles.add([png], to: model, startingAt: slot)
            BodyFiles.add([note], to: model)
            try? await Task.sleep(for: .milliseconds(400))
            await capture("upload-multipart-filled--\(variant)")
            await captureNarrow("narrow-upload-multipart-filled--\(variant)")
            await sendSelected("upload-multipart-sent--\(variant)")
            logSentBody("upload-multipart-sent--\(variant)")
            await captureTimeline("upload-multipart-timeline--\(variant)")

            // A file that is gone: shown on the row before sending, then the send's error.
            edit { draft in
                if let index = draft.parts.firstIndex(where: { $0.isFile && $0.path == png.path }) { draft.parts[index].path = missing.path }
            }
            model.response = .idle
            try? await Task.sleep(for: .milliseconds(400))
            log.append("missing file before send: " + (model.currentDraft?.fileProblems.map { "\($0.path) \($0.state)" }.joined(separator: ", ") ?? "-"))
            await capture("upload-missing-file-row--\(variant)")
            await captureNarrow("narrow-upload-missing-file-row--\(variant)")
            await sendSelected("upload-missing-file-sent--\(variant)")
        }

        // File body: one file as the whole body, then 50 MB with progress, then a cancel mid-way.
        if let id = operation(.file, preferring: "/api/upload/raw") ?? operation(.file) {
            model.selectedRequestID = id
            model.requestTab = .body
            BodyFiles.setFileBody(note, model: model)
            try? await Task.sleep(for: .milliseconds(400))
            await capture("upload-file-body--\(variant)")
            await sendSelected("upload-file-body-sent--\(variant)")
            logSentBody("upload-file-body-sent--\(variant)")

            // The slow endpoint (local test server) keeps progress on screen long enough to capture.
            let slow = live.operations.first { $0.value.path.hasSuffix("/slow") }?.key
            if let slow { model.selectedRequestID = slow; model.requestTab = .body }
            BodyFiles.setFileBody(big, model: model)
            await bigUpload(cancelAt: nil, name: "upload-50mb--\(variant)")
            await bigUpload(cancelAt: 0.3, name: "upload-50mb-cancel--\(variant)")
        }
        await model.forgetAllAuth()  // this spec's saved settings (paths), created by this run
    }

    /// Sends the selected 50 MB body, samples progress, captures it mid-way, and cancels at
    /// `cancelAt` (fraction) when given.
    private func bigUpload(cancelAt: Double?, name: String) async {
        model.responseTab = .body
        let started = Date()
        model.send()
        var samples = 0, last: (Int64, Int64?) = (0, nil), captured = false, cancelled = false
        while model.isSending, Date().timeIntervalSince(started) < 120 {
            if let progress = model.uploadProgress, progress.sent != last.0 || samples == 0 {
                samples += 1
                last = (progress.sent, progress.total)
                let fraction = progress.total.map { Double(progress.sent) / Double(max($0, 1)) } ?? 0
                if !captured, fraction > 0.15 { captured = true; await capture(name + "-progress") }
                if let cancelAt, !cancelled, fraction >= cancelAt { cancelled = true; model.cancelSend() }
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        try? await Task.sleep(for: .milliseconds(600))
        await capture(name)
        let outcome: String
        switch model.response {
        case let .loaded(display, _): outcome = "\(display.statusCode) \(String(display.body.prefix(120)).replacingOccurrences(of: "\n", with: " "))"
        case let .failed(code, message, _): outcome = "FAILED \(code) \(message)"
        default: outcome = "no response"
        }
        log.append(String(format: "%@: %@ (wall %.2f s), progress samples seen %d, last %lld of %@", name, outcome, Date().timeIntervalSince(started),
                          samples, last.0, last.1.map { "\($0)" } ?? "?"))
    }

    private func logSentBody(_ name: String) {
        guard case let .loaded(display, _) = model.response else { return }
        log.append("  \(name) request head: " + String(display.requestHead.prefix(400)).replacingOccurrences(of: "\n", with: " ⏎ "))
    }

    /// A 1 by 1 PNG, made here (no file from anywhere else).
    private static func pixelPNG() -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 4, bitsPerPixel: 32)
        rep?.setColor(NSColor.systemIndigo, atX: 0, y: 0)
        return rep?.representation(using: .png, properties: [:]) ?? Data()
    }

    private func logTypeMenu(_ name: String) {
        let menu = AuthEditor.typeMenu(model: model)
        let items = menu.items.map { item -> String in
            if item.isSeparatorItem { return "---" }
            if item.isSectionHeader { return "[\(item.title)]" }
            return (item.state == .on ? "✓ " : "") + item.title + (item.isEnabled ? "" : " (disabled)")
        }
        log.append("\(name): " + items.joined(separator: " | "))
    }

    private func sendSelected(_ name: String) async {
        model.responseTab = .body
        let started = Date()
        model.send()
        _ = await waitUntil(seconds: 40) { !self.model.isSending }
        try? await Task.sleep(for: .milliseconds(700))
        await capture(name)
        switch model.response {
        case let .loaded(display, _):
            log.append(String(format: "%@: %d (wall %.2f s), sign-in steps [%@], resent %@, body %@", name, display.statusCode, Date().timeIntervalSince(started),
                              display.authSteps.map { "\($0.title) \($0.status)" }.joined(separator: ", "), display.resent ? "yes" : "no",
                              String(display.body.prefix(90)).replacingOccurrences(of: "\n", with: " ")))
        case let .failed(code, message, _):
            log.append("\(name): FAILED \(code) \(message)")
        default:
            log.append("\(name): no response")
        }
    }

    private func captureTimeline(_ name: String) async {
        model.responseTab = .timeline
        try? await Task.sleep(for: .milliseconds(700))
        await capture(name)
        model.responseTab = .body
    }

    /// Captures the window at its minimum width, where the request pane is at its narrowest
    /// (host chip and sidebar header truncation), then restores the frame.
    private func captureNarrow(_ name: String) async {
        guard let window = main.window else { return }
        let frame = window.frame
        window.setFrame(NSRect(x: frame.minX, y: frame.minY, width: window.minSize.width, height: frame.height), display: true)
        try? await Task.sleep(for: .milliseconds(500))
        await capture(name)
        log.append("\(name): window \(Int(window.frame.width)) pt wide")
        window.setFrame(frame, display: true)
        try? await Task.sleep(for: .milliseconds(300))
    }

    private func firstPetID() -> String? {
        guard case let .loaded(display, _) = model.response,
              let range = display.body.range(of: #""id": (\d+)"#, options: .regularExpression) else { return nil }
        return display.body[range].split(separator: " ").last.map(String.init)
    }

    private func capture(_ name: String) async {
        guard let window = main.window else { return }
        window.displayIfNeeded()
        let url = directory.appendingPathComponent("\(name).png")
        var saved = false
        for _ in 0..<3 where !saved {
            saved = await WindowCapture.save(window, to: url)
            if !saved { try? await Task.sleep(for: .milliseconds(500)) }
        }
        if saved {
            files.append("\(name).png" + (NSApp.isActive ? "" : " (Specly was not the active app)"))
        } else {
            log.append("capture failed: \(name) (\(WindowCapture.lastError ?? "?"))")
        }
    }

    private func waitUntil(seconds: Double, _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(30))
        }
        return condition()
    }
}
