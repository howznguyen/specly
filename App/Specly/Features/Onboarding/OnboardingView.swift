import AppKit
import Observation
import SpeclyCore
import SpeclyOpenAPI
import SwiftUI

/// Interactive 5-step onboarding state modeled after Knowns' calm wizard flow.
///
/// Steps:
/// 1. `hero`: Rotating tick dial + tilted Specly preview cards.
/// 2. `howItWorks`: Three staggered overview cards with animated 3-segment flow bar.
/// 3. `liveCheck`: Real offline loopback `BuiltInSampleServer` on `127.0.0.1` with live
///    `SpecParser` + `ResponseValidator` and redacted `Copy for AI` export.
/// 4. `connectAI`: Auto-detects installed AI coding clients on this Mac (Claude Code, Cursor,
///    Antigravity, Codex, Windsurf) with optional 1-click MCP + Agent Skill install.
/// 5. `ready`: Glowing concentric checkmark emblem, staggered checklist cascade, and quick starts.
@MainActor
@Observable
final class OnboardingModel {
    enum Step: Int, CaseIterable, Equatable {
        case hero = 1
        case howItWorks = 2
        case liveCheck = 3
        case connectAI = 4
        case ready = 5

        var title: String {
            switch self {
            case .hero: String(localized: "Welcome")
            case .howItWorks: String(localized: "How it works")
            case .liveCheck: String(localized: "Live check")
            case .connectAI: String(localized: "Connect AI")
            case .ready: String(localized: "All set")
            }
        }

        var showsProgressBar: Bool {
            switch self {
            case .hero, .ready: false
            case .howItWorks, .liveCheck, .connectAI: true
            }
        }

        var progressFraction: CGFloat {
            switch self {
            case .hero: 0
            case .howItWorks: 0.33
            case .liveCheck: 0.62
            case .connectAI: 0.88
            case .ready: 1
            }
        }

        var progressCounter: String {
            switch self {
            case .howItWorks: "2/5"
            case .liveCheck: "3/5"
            case .connectAI: "4/5"
            case .hero, .ready: ""
            }
        }

        var previous: Step? {
            Step(rawValue: rawValue - 1)
        }
    }

    enum DemoEndpoint: String, CaseIterable, Identifiable, Equatable {
        case items = "/items"
        case featured = "/items/featured"

        var id: String { rawValue }
        var path: String { rawValue }

        var summary: String {
            switch self {
            case .items: String(localized: "List store items")
            case .featured: String(localized: "Get featured item")
            }
        }

        var expectedHint: String {
            switch self {
            case .items: String(localized: "Matches spec")
            case .featured: String(localized: "2 mismatches")
            }
        }
    }

    struct FindingRow: Identifiable, Equatable, Sendable {
        let field: String
        let message: String
        let isWarning: Bool
        var id: String { field + "|" + message }
    }

    struct DemoResult: Equatable, Sendable {
        let runID: UUID
        let endpoint: DemoEndpoint
        let urlString: String
        let statusCode: Int
        let statusText: String
        let durationMs: Int
        let checkedAgainst: String
        let findings: [FindingRow]
        let headers: [HTTPHeader]
        let prettyBody: String
        let bodyByteCount: Int

        var durationText: String {
            durationMs < 1 ? "<1 ms" : "\(durationMs) ms"
        }
    }

    enum EndpointState: Equatable {
        case idle
        case loading
        case loaded(DemoResult)
        case failed(String)
    }

    var step: Step = .hero
    var navigationForward = true
    var hasNavigated = false
    var primaryActionNonce = 0
    var selectedEndpoint: DemoEndpoint = .items
    var isStartingServer = false
    var serverError: String?
    private(set) var serverBaseURL: URL?
    private(set) var endpointStates: [DemoEndpoint: EndpointState] = [:]

    private var validator: ResponseValidator?
    private var specTitle = "Acme Store Sample API"
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 5
        self.session = URLSession(configuration: config)
    }

    var serverHostLabel: String {
        guard let url = serverBaseURL, let host = url.host, let port = url.port else {
            return "127.0.0.1"
        }
        return "\(host):\(port)"
    }

    var activeState: EndpointState {
        endpointStates[selectedEndpoint] ?? .idle
    }

    func statusDot(for endpoint: DemoEndpoint) -> SpecStatus {
        switch endpointStates[endpoint] {
        case .loaded(let result):
            return result.findings.isEmpty ? .ok : .bad
        case .failed:
            return .bad
        case .idle, .loading, nil:
            return .none
        }
    }

    /// Resets the onboarding session back to Step 1 (used when re-opened from Help > Show Welcome Tour).
    func reset() {
        step = .hero
        navigationForward = true
        hasNavigated = false
        selectedEndpoint = .items
        isStartingServer = false
        serverError = nil
        endpointStates = [:]
    }

    /// Transitions to `target` with directional slide + blur dissolve.
    func navigate(to target: Step) {
        guard target != step else { return }
        navigationForward = target.rawValue >= step.rawValue
        hasNavigated = true
        withMotion(Motion.slow) {
            step = target
        }
    }

    /// Steps backward one screen when available.
    func goBack() {
        guard let previous = step.previous else { return }
        navigate(to: previous)
    }

    /// Starts `BuiltInSampleServer`, fetches and parses `/openapi.json` via `SpecParser`, builds a
    /// `ResponseValidator`, advances to Step 3 (`liveCheck`), and sends the initial `/items` check.
    func startDemo() async {
        guard !isStartingServer else { return }
        isStartingServer = true
        serverError = nil
        do {
            let baseURL = try await BuiltInSampleServer.shared.start()
            let specURL = baseURL.appendingPathComponent("openapi.json")
            var request = URLRequest(url: specURL)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw BuiltInSampleServer.ServerError.listenerFailed(String(localized: "Could not load /openapi.json from the local sample server."))
            }
            let parsed = try SpecParser.parse(data)
            self.validator = ResponseValidator(parsed)
            self.specTitle = parsed.spec.title.isEmpty ? "Acme Store Sample API" : parsed.spec.title
            self.serverBaseURL = baseURL
            self.isStartingServer = false
            self.navigate(to: .liveCheck)

            // Immediately run the first endpoint check so the user lands on a live validated response.
            if self.endpointStates[self.selectedEndpoint] == nil {
                await self.send(self.selectedEndpoint)
            }
        } catch {
            self.isStartingServer = false
            self.serverError = error.localizedDescription
        }
    }

    /// Selects an endpoint and immediately runs a live HTTP request + OpenAPI validation against `127.0.0.1`.
    func selectAndSend(_ endpoint: DemoEndpoint) {
        withMotion(Motion.fast) {
            selectedEndpoint = endpoint
        }
        Task { @MainActor in
            await send(endpoint)
        }
    }

    /// Sends the currently selected endpoint against the local sample server.
    func sendSelected() {
        let target = selectedEndpoint
        Task { @MainActor in
            await send(target)
        }
    }

    func send(_ endpoint: DemoEndpoint) async {
        endpointStates[endpoint] = .loading
        do {
            let baseURL: URL
            if let existing = serverBaseURL {
                baseURL = existing
            } else {
                let started = try await BuiltInSampleServer.shared.start()
                serverBaseURL = started
                baseURL = started
            }

            if validator == nil {
                let specURL = baseURL.appendingPathComponent("openapi.json")
                let (specData, _) = try await session.data(from: specURL)
                let parsed = try SpecParser.parse(specData)
                validator = ResponseValidator(parsed)
                specTitle = parsed.spec.title.isEmpty ? "Acme Store Sample API" : parsed.spec.title
            }

            guard let url = URL(string: endpoint.path, relativeTo: baseURL)?.absoluteURL else {
                endpointStates[endpoint] = .failed(String(localized: "Invalid sample endpoint URL."))
                return
            }

            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.cachePolicy = .reloadIgnoringLocalCacheData

            let clock = ContinuousClock()
            let startMark = clock.now
            let (data, response) = try await session.data(for: request)
            let elapsed = startMark.duration(to: clock.now)
            let elapsedMs = max(0, Int((Double(elapsed.components.seconds) * 1000.0
                + Double(elapsed.components.attoseconds) / 1e15).rounded()))

            guard let http = response as? HTTPURLResponse else {
                endpointStates[endpoint] = .failed(String(localized: "Did not receive an HTTP response."))
                return
            }

            let contentType = http.value(forHTTPHeaderField: "Content-Type")
            let sample = SpeclyOpenAPI.ResponseSample(status: http.statusCode, contentType: contentType, body: data)
            let report = validator?.validate(sample, method: SpeclyCore.HTTPMethod.get, path: endpoint.path)

            let findings = (report?.findings ?? []).map { finding in
                let field = ExchangePresenter.fieldName(finding.pointer)
                let isWarning = ["undeclaredStatus", "undeclaredContentType", "format", "additionalProperties"].contains(finding.rule)
                return FindingRow(field: field, message: finding.message, isWarning: isWarning)
            }

            let checkedAgainst: String
            if let report, let pointer = report.schemaPointer {
                let schemaName = pointer.split(separator: "/").last.map(String.init) ?? pointer
                checkedAgainst = "GET \(endpoint.path) -> \(report.matchedStatus ?? "\(http.statusCode)") \(schemaName)"
            } else {
                checkedAgainst = "GET \(endpoint.path) -> \(http.statusCode)"
            }

            let headers = http.allHeaderFields.compactMap { key, value -> HTTPHeader? in
                guard let name = key as? String else { return nil }
                return HTTPHeader(name, String(describing: value))
            }.sorted { $0.name.lowercased() < $1.name.lowercased() }

            let prettyBody: String
            if let node = try? JSONNode.parseJSON(data) {
                prettyBody = PrettyJSON(node).text.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                prettyBody = String(data: data, encoding: .utf8) ?? ""
            }

            let result = DemoResult(
                runID: UUID(),
                endpoint: endpoint,
                urlString: url.absoluteString,
                statusCode: http.statusCode,
                statusText: HTTPStatusText.phrase(http.statusCode),
                durationMs: elapsedMs,
                checkedAgainst: checkedAgainst,
                findings: findings,
                headers: headers,
                prettyBody: prettyBody,
                bodyByteCount: data.count
            )

            withMotion(Motion.fast) {
                endpointStates[endpoint] = .loaded(result)
            }
        } catch {
            withMotion(Motion.fast) {
                endpointStates[endpoint] = .failed(error.localizedDescription)
            }
        }
    }

    /// Builds a real redacted Markdown report via `BugReportExport` and copies it to the pasteboard.
    @discardableResult
    func copyForAI(_ result: DemoResult) -> Bool {
        let exportFindings = result.findings.map { finding in
            BugReportExport.Finding(
                field: finding.field,
                message: finding.message,
                severity: finding.isWarning ? .warning : .mismatch
            )
        }
        let report = BugReportExport.Report(
            method: "GET",
            url: result.urlString,
            statusCode: result.statusCode,
            statusText: result.statusText,
            durationMs: result.durationMs,
            httpVersion: "HTTP/1.1",
            checkedAgainst: "\(specTitle) · \(result.checkedAgainst)",
            findings: exportFindings,
            totalFindingCount: exportFindings.count,
            requestHeaders: [HTTPHeader("Accept", "application/json")],
            responseHeaders: result.headers,
            responseBody: result.prettyBody,
            responseBodyByteCount: result.bodyByteCount
        )
        let markdown = BugReportExport.markdown(report)
        guard !markdown.isEmpty else { return false }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown, forType: .string)
        return true
    }
}

// MARK: - Root Coordinate Space & Logo Dock Preference Keys

private enum OnboardingRootSpace {
    static let name = "dev.specly.onboarding.root"
}

private struct OnboardingHeroMarkFrameKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next.width > 0 && next.height > 0 { value = next }
    }
}

private struct OnboardingDockTargetFrameKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next.width > 0 && next.height > 0 { value = next }
    }
}

// MARK: - Main 4-Step Calm Onboarding Wizard

/// 4-step interactive onboarding tour (`780×580`) blending Knowns' calm wizard flow with a
/// living Specly aurora opening, word-by-word focus-pull headline, Logo Dock arc flight,
/// 120fps composited card transitions, and a precision completion finale beat.
struct OnboardingView: View {
    @Bindable var model: OnboardingModel
    var onImport: () -> Void = {}
    var onSkip: () -> Void = {}
    var onOpenSampleInApp: () -> Void = {}
    var onOpenServer: () -> Void = {}
    var onOpenFolder: () -> Void = {}
    var onNewCollection: () -> Void = {}

    @SwiftUI.Environment(Theme.self) private var theme
    @SwiftUI.Environment(\.colorScheme) private var colorScheme
    @SwiftUI.Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var doneRevealCount = 0
    @State private var revealTask: Task<Void, Never>?
    @State private var heroSubtitleAppeared = false

    // Logo Dock flight state (Hero AppMark -> top-left chrome AppMark)
    @State private var heroMarkFrame = CGRect(x: 369, y: 66, width: 42, height: 42)
    @State private var dockTargetFrame = CGRect(x: 96, y: 13, width: 20, height: 20)
    @State private var isBrandDocked = false
    @State private var isFlyingLogo = false
    @State private var logoFlightProgress: CGFloat = 0
    @State private var showDockRing = false
    @State private var dockRingExpanded = false
    @State private var flightTask: Task<Void, Never>?

    // Step 4: Detected AI clients & MCP / Skill install state
    @State private var detectedClients: [MCPClientDetection] = []
    @State private var skillInstalled = false
    @State private var mcpStatusMessage: (text: String, isError: Bool)?

    // Step 5 precision finale framing beat
    @State private var isLaunchingFinale = false
    @State private var finaleTask: Task<Void, Never>?

    private var stepTransition: AnyTransition {
        guard model.hasNavigated else { return .identity }
        return .onboardingStep(forward: model.navigationForward, reduceMotion: reduceMotion)
    }

    private var primaryCTALabel: String {
        switch model.step {
        case .hero: String(localized: "Get started")
        case .howItWorks: model.isStartingServer ? String(localized: "Starting sample server…") : String(localized: "Try 20-second demo")
        case .liveCheck: String(localized: "Continue")
        case .connectAI: String(localized: "Continue")
        case .ready: String(localized: "Open Server…")
        }
    }

    var body: some View {
        ZStack {
            Palette.window.color
                .ignoresSafeArea()

            // Calm top radial glow for Steps 2–4 (cross-fades to ok green on Step 4).
            OnboardingAmbientGlow(isDone: model.step == .ready)
                .ignoresSafeArea()

            // Living bottle-green & teal fluid aurora on Step 1 (exhales away on entry to Step 2).
            OnboardingAuroraBackdrop(isActive: model.step == .hero)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topChrome
                    .opacity(isLaunchingFinale ? 0 : 1)
                    .motion(Motion.fast, value: isLaunchingFinale)
                stickyProgressBar
                stepViewport
                anchoredFooter
                    .opacity(isLaunchingFinale ? 0 : 1)
                    .offset(y: isLaunchingFinale && !reduceMotion ? 8 : 0)
                    .motion(Motion.base, value: isLaunchingFinale)
            }
            .ignoresSafeArea(.container, edges: .top)

            // Flying AppMark overlay during Hero -> Step 2 dock arc flight.
            if isFlyingLogo {
                OnboardingFlyingBrandMark(
                    sourceFrame: heroMarkFrame,
                    targetFrame: dockTargetFrame,
                    progress: logoFlightProgress
                )
            }

            // Single crisp optical hairline ring expanding once around the docked top-left logo.
            if showDockRing && !reduceMotion {
                OnboardingDockArrivalRing(expanded: dockRingExpanded)
                    .position(x: dockTargetFrame.midX, y: dockTargetFrame.midY)
            }
        }
        .coordinateSpace(name: OnboardingRootSpace.name)
        .onPreferenceChange(OnboardingHeroMarkFrameKey.self) { frame in
            if frame.width > 0 && frame.height > 0 { heroMarkFrame = frame }
        }
        .onPreferenceChange(OnboardingDockTargetFrameKey.self) { frame in
            if frame.width > 0 && frame.height > 0 { dockTargetFrame = frame }
        }
        .frame(width: OnboardingWindowController.contentSize.width,
               height: OnboardingWindowController.contentSize.height)
        .allowsHitTesting(!isLaunchingFinale)
        .onChange(of: model.step) { _, newStep in
            handleStepChange(newStep)
        }
        .onChange(of: model.primaryActionNonce) { _, _ in
            performPrimaryAction()
        }
        .onAppear {
            isBrandDocked = model.step != .hero
            isLaunchingFinale = false
            refreshDetectedAIClients()
            if model.step == .ready {
                triggerDoneCascade()
            }
        }
        .onDisappear {
            revealTask?.cancel()
            flightTask?.cancel()
            finaleTask?.cancel()
            isLaunchingFinale = false
            isFlyingLogo = false
            showDockRing = false
        }
    }

    // MARK: Persistent Top Chrome & Sticky Progress Bar

    private var topChrome: some View {
        HStack(spacing: Space.m) {
            // Clearance for macOS traffic lights under fullSizeContentView.
            Spacer().frame(width: 60)

            HStack(spacing: Space.s) {
                AppMark(size: 20)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: OnboardingDockTargetFrameKey.self,
                                value: geo.frame(in: .named(OnboardingRootSpace.name))
                            )
                        }
                    )
                    .opacity(isBrandDocked ? 1 : 0)

                Text("Specly")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Palette.ink.color)
                    .opacity(isBrandDocked ? 1 : 0)
                    .offset(x: isBrandDocked || reduceMotion ? 0 : -4)
                    .motion(Motion.base, value: isBrandDocked)
            }

            Spacer()

            Button(String(localized: "Skip"), action: onSkip)
                .buttonStyle(.specly(.ghost, size: .small))
                .opacity(model.step == .ready ? 0 : 1)
                .allowsHitTesting(model.step != .ready)
                .motion(Motion.fast, value: model.step)
                .accessibilityLabel(String(localized: "Skip welcome tour"))
        }
        .padding(.horizontal, Space.xl)
        .frame(height: 46)
    }

    private var stickyProgressBar: some View {
        let visible = model.step.showsProgressBar

        return HStack(spacing: Space.m) {
            Button {
                model.goBack()
            } label: {
                Image(systemName: "arrow.left")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Palette.ink.color.opacity(0.85))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(OnboardingCircleButtonStyle())
            .disabled(!visible)
            .accessibilityLabel(String(localized: "Go back"))

            // Smooth linear progress bar (compositor scaleX from leading edge).
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Palette.line.color.opacity(colorScheme == .dark ? 0.65 : 0.75))
                Capsule()
                    .fill(theme.accent.base.color)
                    .scaleEffect(x: max(0.001, model.step.progressFraction), y: 1, anchor: .leading)
                    .motion(Motion.fill, value: model.step)
            }
            .frame(height: 5)
            .clipShape(Capsule())
            .accessibilityElement()
            .accessibilityLabel(String(localized: "Onboarding progress"))
            .accessibilityValue("\(Int(model.step.progressFraction * 100))%")

            Text(verbatim: model.step.progressCounter)
                .font(Typo.digits(11.5, weight: .medium))
                .foregroundStyle(Palette.muted.color)
                .contentTransition(.numericText())
                .frame(width: 30, alignment: .trailing)
        }
        .frame(maxWidth: 540)
        .frame(height: 36)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .motion(Motion.base, value: visible)
        .accessibilityHidden(!visible)
    }

    // MARK: Directional Step Viewport

    private var stepViewport: some View {
        ZStack {
            switch model.step {
            case .hero:
                step1Hero
                    .frame(maxWidth: 540)
                    .transition(stepTransition)
            case .howItWorks:
                step2HowItWorks
                    .frame(maxWidth: 540)
                    .drawingGroup()
                    .transition(stepTransition)
            case .liveCheck:
                step3LiveCheck
                    .frame(maxWidth: 720)
                    .transition(stepTransition)
            case .connectAI:
                step4ConnectAI
                    .frame(maxWidth: 560)
                    .transition(stepTransition)
            case .ready:
                step4Ready
                    .frame(maxWidth: 540)
                    .drawingGroup()
                    .transition(stepTransition)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .motion(Motion.slow, value: model.step)
    }

    // MARK: Grounded Bottom Primary Pill CTA Footer (Zero-CLS)

    private var anchoredFooter: some View {
        VStack(spacing: Space.s) {
            Button {
                performPrimaryAction()
            } label: {
                HStack(spacing: Space.s) {
                    if model.isStartingServer {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 14, height: 14)
                    }
                    OnboardingSwapText(text: primaryCTALabel)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 42)
            }
            .buttonStyle(OnboardingPrimaryPillStyle())
            .disabled(model.isStartingServer)
            .frame(maxWidth: 420)

            // Constant-height secondary slot so the primary pill CTA stays rock-steady in Y.
            HStack(spacing: Space.m) {
                switch model.step {
                case .hero:
                    footerLink(symbol: "square.and.arrow.down", title: String(localized: "Import from Postman / cURL"), action: onImport)
                    Text(verbatim: "·")
                        .font(Typo.caption)
                        .foregroundStyle(Palette.faint.color)
                    footerLink(symbol: nil, title: String(localized: "Skip to app"), action: onSkip)

                case .howItWorks:
                    footerLink(symbol: nil, title: String(localized: "Skip live demo")) {
                        model.navigate(to: .connectAI)
                    }

                case .liveCheck:
                    footerLink(symbol: "arrow.up.right.square", title: String(localized: "Open this sample in Specly"), action: onOpenSampleInApp)

                case .connectAI:
                    footerLink(symbol: nil, title: String(localized: "Skip for now")) {
                        model.navigate(to: .ready)
                    }

                case .ready:
                    Text("Replay anytime from Help › Show Welcome Tour")
                        .font(Typo.caption)
                        .foregroundStyle(Palette.faint.color)
                }
            }
            .frame(height: 24)
        }
        .padding(.top, Space.s)
        .padding(.bottom, Space.l)
        .padding(.horizontal, Space.xl)
    }

    private func footerLink(symbol: String?, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .medium))
                        .accessibilityHidden(true)
                }
                Text(verbatim: title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(Palette.muted.color)
        }
        .buttonStyle(.plain)
    }

    private func performPrimaryAction() {
        switch model.step {
        case .hero:
            launchHeroToHowItWorks()
        case .howItWorks:
            Task { await model.startDemo() }
        case .liveCheck:
            model.navigate(to: .connectAI)
        case .connectAI:
            model.navigate(to: .ready)
        case .ready:
            performFinaleAction(onOpenServer)
        }
    }

    /// Launches the Hero `AppMark` along a Bézier arc straight into the top-left chrome icon
    /// while transitioning into Step 2 (`howItWorks`). Collapses cleanly under Reduce Motion.
    private func launchHeroToHowItWorks() {
        flightTask?.cancel()
        guard !reduceMotion, heroMarkFrame.width > 0, dockTargetFrame.width > 0 else {
            isBrandDocked = true
            model.navigate(to: .howItWorks)
            return
        }

        isBrandDocked = false
        showDockRing = false
        dockRingExpanded = false
        logoFlightProgress = 0
        isFlyingLogo = true

        model.navigate(to: .howItWorks)
        withMotion(Motion.dockFlight) {
            logoFlightProgress = 1
        }

        flightTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Motion.dockFlightDuration))
            guard !Task.isCancelled else { return }
            isBrandDocked = true
            isFlyingLogo = false
            showDockRing = true
            withMotion(Motion.dockRing) {
                dockRingExpanded = true
            }
            try? await Task.sleep(for: .seconds(Motion.dockRingDuration))
            guard !Task.isCancelled else { return }
            showDockRing = false
            dockRingExpanded = false
        }
    }

    /// Plays one crisp precision framing beat around the completion emblem before handing off to
    /// the main Specly window. Fires immediately at frame 0 under Reduce Motion.
    private func performFinaleAction(_ action: @escaping () -> Void) {
        guard !isLaunchingFinale else { return }
        if reduceMotion {
            action()
            return
        }
        finaleTask?.cancel()
        withMotion(Motion.base) {
            isLaunchingFinale = true
        }
        finaleTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Motion.finaleBeatDuration))
            guard !Task.isCancelled else { return }
            action()
        }
    }

    private func handleStepChange(_ newStep: OnboardingModel.Step) {
        revealTask?.cancel()
        isLaunchingFinale = false
        if newStep == .hero {
            flightTask?.cancel()
            isFlyingLogo = false
            showDockRing = false
            dockRingExpanded = false
            isBrandDocked = false
            heroSubtitleAppeared = false
        } else if !isFlyingLogo {
            isBrandDocked = true
        }

        if newStep == .ready {
            triggerDoneCascade()
        } else {
            doneRevealCount = 0
        }
    }

    private func triggerDoneCascade() {
        revealTask?.cancel()
        if reduceMotion {
            doneRevealCount = 4
            return
        }
        doneRevealCount = 0
        let step = Motion.staggerStep(count: 5)
        revealTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Motion.fastDuration))
            for count in 1...4 {
                guard !Task.isCancelled else { return }
                withMotion(Motion.base) { doneRevealCount = count }
                if count < 4 {
                    try? await Task.sleep(for: .seconds(step))
                }
            }
        }
    }

    // MARK: Step 1 — Hero Welcome

    private var step1Hero: some View {
        let subtitleSettled = heroSubtitleAppeared || reduceMotion
        let subtitleDelay = Motion.staggerStep(count: 8) * 5

        return VStack(spacing: Space.m) {
            // Centered Hero AppMark that flies along a smooth Bézier arc into the top-left
            // chrome icon when clicking "Get started".
            AppMark(size: 42)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: OnboardingHeroMarkFrameKey.self,
                            value: geo.frame(in: .named(OnboardingRootSpace.name))
                        )
                    }
                )
                .opacity(isFlyingLogo ? 0 : 1)

            OnboardingHeroVisual()

            VStack(spacing: Space.s) {
                Text("OPENAPI · LIVE CHECK · LOCAL YAML")
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(theme.accent.base.color)

                OnboardingFocusPullHeadline(
                    words: ["The", "API", "client", "that", "knows", "your", "spec"],
                    trailingPeriod: true
                )

                Text("Send a request. Catch schema drift live. Zero cloud, zero telemetry.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Palette.muted.color)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                    .opacity(subtitleSettled ? 1 : 0)
                    .offset(y: subtitleSettled ? 0 : 6)
                    .motion(Motion.slow, delay: subtitleDelay, value: heroSubtitleAppeared)
            }
        }
        .padding(.horizontal, Space.m)
        .onAppear {
            if reduceMotion {
                heroSubtitleAppeared = true
            } else {
                withMotion(Motion.slow) { heroSubtitleAppeared = true }
            }
        }
    }

    // MARK: Step 2 — How It Works

    private var step2HowItWorks: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("Three tools, one flow")
                    .font(.system(size: 24, weight: .semibold))
                    .tracking(-0.4)
                    .foregroundStyle(Palette.ink.color)
                Text("Everything stays on your Mac—plain YAML collections with live OpenAPI verification.")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.muted.color)
            }

            OnboardingHowItWorksCards()

            if let error = model.serverError {
                HStack(spacing: Space.s) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.bad.color)
                        .frame(width: 14, height: 14)
                        .accessibilityHidden(true)
                    Text(verbatim: error)
                        .font(Typo.caption)
                        .foregroundStyle(Palette.bad.color)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    Button(String(localized: "Retry")) {
                        Task { await model.startDemo() }
                    }
                    .buttonStyle(.specly(.secondary, size: .small))
                }
                .padding(Space.s)
                .speclyCard(fill: Palette.badSoft.color, stroke: Palette.bad.color.opacity(0.25), radius: Radius.s)
            }
        }
        .padding(.horizontal, Space.m)
    }

    // MARK: Step 3 — Live 20-Second Spec Check

    private var step3LiveCheck: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.s) {
                SpecDot(status: .ok)
                Text(verbatim: model.serverHostLabel)
                    .font(Typo.codeSmall.weight(.medium))
                    .foregroundStyle(Palette.ink.color)
                Text(verbatim: "· Acme Store Sample API · OpenAPI 3.1")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.muted.color)
                    .lineLimit(1)
                Spacer(minLength: 0)
                HStack(spacing: Space.xs) {
                    Keycaps(keys: ["⌘", "↩"])
                    Text("Send")
                        .font(Typo.caption)
                        .foregroundStyle(Palette.muted.color)
                }
            }
            .frame(height: 22)

            HStack(alignment: .top, spacing: Space.m) {
                endpointSidebar
                    .frame(width: 236)

                liveResponsePanel
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(height: 336)
        }
        .padding(.horizontal, Space.l)
    }

    private var endpointSidebar: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            SectionLabel(text: String(localized: "Try both endpoints"))

            VStack(spacing: Space.s) {
                ForEach(OnboardingModel.DemoEndpoint.allCases) { endpoint in
                    endpointRow(endpoint)
                }
            }

            Button {
                model.sendSelected()
            } label: {
                HStack(spacing: Space.xs + Space.xxs) {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 12, height: 12)
                        .accessibilityHidden(true)
                    Text("Send")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.specly(.secondary, size: .regular))
            .keyboardShortcut(.return, modifiers: .command)
            .padding(.top, Space.xs)

            Text("Each click sends a real HTTP request to 127.0.0.1 and validates it against /openapi.json.")
                .font(Typo.caption)
                .foregroundStyle(Palette.faint.color)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Space.xs)

            Spacer(minLength: 0)
        }
    }

    private func endpointRow(_ endpoint: OnboardingModel.DemoEndpoint) -> some View {
        let selected = model.selectedEndpoint == endpoint
        let state = model.endpointStates[endpoint] ?? .idle
        let dot = model.statusDot(for: endpoint)

        return Button {
            model.selectAndSend(endpoint)
        } label: {
            HStack(spacing: 0) {
                Capsule()
                    .fill(selected ? theme.accent.base.color : Color.clear)
                    .frame(width: 2.5)
                    .padding(.vertical, Space.s)

                VStack(alignment: .leading, spacing: Space.xs) {
                    HStack(spacing: Space.xs + Space.xxs) {
                        MethodBadge(method: .GET, width: 30)
                        Text(verbatim: endpoint.path)
                            .font(Typo.codeSmall.weight(.medium))
                            .foregroundStyle(Palette.ink.color)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        SpecDot(status: dot)
                    }

                    Text(endpoint.summary)
                        .font(Typo.caption)
                        .foregroundStyle(Palette.muted.color)
                        .lineLimit(1)

                    endpointOutcomeLine(state: state, fallbackHint: endpoint.expectedHint)
                        .frame(height: 14, alignment: .leading)
                }
                .padding(.leading, Space.s + Space.xxs)
                .padding(.trailing, Space.m)
                .padding(.vertical, Space.s + Space.xxs)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                selected ? Palette.sidebarSelection.color : Palette.raised.color,
                in: RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
            )
            .clipShape(RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
                    .strokeBorder(selected ? theme.accent.base.color.opacity(0.4) : Palette.line.color, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
        }
        .buttonStyle(.plain)
        .motion(Motion.fast, value: selected)
        .accessibilityLabel("GET \(endpoint.path), \(endpoint.summary)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private func endpointOutcomeLine(state: OnboardingModel.EndpointState, fallbackHint: String) -> some View {
        switch state {
        case .idle:
            Text("Click to send · \(fallbackHint)")
                .font(Typo.caption)
                .foregroundStyle(Palette.faint.color)
                .lineLimit(1)
        case .loading:
            Text("Sending…")
                .font(Typo.caption)
                .foregroundStyle(Palette.muted.color)
                .lineLimit(1)
        case .loaded(let result):
            if result.findings.isEmpty {
                Text(verbatim: "\(String(localized: "Matches spec")) · \(result.durationText)")
                    .font(Typo.digits(11, weight: .medium))
                    .foregroundStyle(Palette.ok.color)
                    .lineLimit(1)
            } else {
                Text(verbatim: "\(String(localized: "\(result.findings.count) mismatches")) · \(result.durationText)")
                    .font(Typo.digits(11, weight: .medium))
                    .foregroundStyle(Palette.bad.color)
                    .lineLimit(1)
            }
        case .failed:
            Text("Request failed")
                .font(Typo.caption)
                .foregroundStyle(Palette.bad.color)
                .lineLimit(1)
        }
    }

    private var liveResponsePanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            responseStatusBar
                .frame(height: 40)
                .padding(.horizontal, Space.m)

            Divider().overlay(Palette.line.color)

            switch model.activeState {
            case .idle:
                VStack(spacing: Space.s) {
                    Image(systemName: "paperplane")
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(Palette.faint.color)
                        .frame(width: 24, height: 24)
                        .accessibilityHidden(true)
                    Text("Click an endpoint on the left or press ⌘↩ to send")
                        .font(Typo.callout)
                        .foregroundStyle(Palette.muted.color)
                    Text("Specly validates every response against your live OpenAPI schema.")
                        .font(Typo.caption)
                        .foregroundStyle(Palette.faint.color)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.codeBackground.color)

            case .loading:
                VStack(spacing: Space.s) {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 18, height: 18)
                    Text("Sending to \(model.serverHostLabel)…")
                        .font(Typo.callout)
                        .foregroundStyle(Palette.muted.color)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.codeBackground.color)

            case .failed(let message):
                VStack(spacing: Space.s) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Palette.bad.color)
                        .frame(width: 22, height: 22)
                        .accessibilityHidden(true)
                    Text(verbatim: message)
                        .font(Typo.callout)
                        .foregroundStyle(Palette.bad.color)
                        .multilineTextAlignment(.center)
                    Button(String(localized: "Retry")) {
                        model.sendSelected()
                    }
                    .buttonStyle(.specly(.secondary, size: .small))
                }
                .padding(Space.l)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.codeBackground.color)

            case .loaded(let result):
                VStack(alignment: .leading, spacing: Space.s) {
                    validationStrip(for: result)
                        .padding(.horizontal, Space.m)
                        .padding(.top, Space.s)

                    ScrollView {
                        Text(verbatim: result.prettyBody)
                            .font(Typo.codeSmall)
                            .foregroundStyle(Palette.ink.color)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(Space.m)
                    }
                    .background(Palette.codeBackground.color)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .speclyCard(fill: Palette.pane.color, stroke: Palette.line.color, radius: 12)
    }

    private var responseStatusBar: some View {
        HStack(spacing: Space.s) {
            switch model.activeState {
            case .idle:
                StatusPill(tone: .neutral, text: String(localized: "Ready"), systemImage: "bolt.circle")
                Text(verbatim: "GET \(model.selectedEndpoint.path)")
                    .font(Typo.codeSmall)
                    .foregroundStyle(Palette.muted.color)
                    .lineLimit(1)
                Spacer(minLength: 0)

            case .loading:
                StatusPill(tone: .neutral, text: String(localized: "Sending…"), systemImage: "arrow.triangle.2.circlepath")
                Text(verbatim: "GET \(model.selectedEndpoint.path)")
                    .font(Typo.codeSmall)
                    .foregroundStyle(Palette.muted.color)
                    .lineLimit(1)
                Spacer(minLength: 0)

            case .failed:
                StatusPill(tone: .bad, text: String(localized: "Failed"), systemImage: "xmark.circle.fill")
                Spacer(minLength: 0)

            case .loaded(let result):
                StatusPill(
                    tone: result.statusCode < 400 ? .ok : .bad,
                    text: "\(result.statusCode) \(result.statusText)",
                    showsDot: false,
                    monospacedDigits: true
                )
                if result.findings.isEmpty {
                    StatusPill(
                        tone: .ok,
                        text: String(localized: "Matches spec"),
                        systemImage: "checkmark"
                    )
                } else {
                    StatusPill(
                        tone: .bad,
                        text: String(localized: "\(result.findings.count) mismatches"),
                        systemImage: "exclamationmark.triangle.fill",
                        monospacedDigits: true
                    )
                }
                Spacer(minLength: 0)
                Text(verbatim: result.durationText)
                    .font(Typo.digits(12, weight: .medium))
                    .foregroundStyle(Palette.muted.color)
                    .contentTransition(.numericText())
                    .motion(Motion.slow, value: result.runID)
            }
        }
    }

    @ViewBuilder
    private func validationStrip(for result: OnboardingModel.DemoResult) -> some View {
        if result.findings.isEmpty {
            HStack(spacing: Space.s) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.ok.color)
                    .frame(width: 14, height: 14)
                    .accessibilityHidden(true)
                Text("Matches spec")
                    .font(Typo.callout.weight(.semibold))
                    .foregroundStyle(Palette.ok.color)
                Text(verbatim: "· \(result.checkedAgainst)")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.ok.color.opacity(0.85))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.m)
            .padding(.vertical, Space.s)
            .speclyCard(fill: Palette.okSoft.color, stroke: Palette.ok.color.opacity(0.25), radius: Radius.s)
        } else {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(spacing: Space.s) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.bad.color)
                        .frame(width: 14, height: 14)
                        .accessibilityHidden(true)
                    Text(String(localized: "\(result.findings.count) mismatches"))
                        .font(Typo.callout.weight(.semibold))
                        .foregroundStyle(Palette.bad.color)
                    Spacer(minLength: 0)
                    CopyActionButton(
                        title: String(localized: "Copy for AI"),
                        copiedTitle: String(localized: "Copied"),
                        symbol: "doc.on.clipboard",
                        kind: .secondary,
                        size: .small,
                        helpText: String(localized: "Copy a redacted Markdown bug report for an AI coding agent"),
                        accessibilityLabel: String(localized: "Copy for AI"),
                        copiedAnnouncement: String(localized: "Copied bug report for AI")
                    ) {
                        model.copyForAI(result)
                    }
                }

                VStack(alignment: .leading, spacing: Space.xs) {
                    ForEach(result.findings) { finding in
                        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                            Image(systemName: finding.isWarning ? "exclamationmark.triangle.fill" : "xmark.circle.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(finding.isWarning ? Palette.warn.color : Palette.bad.color)
                            Text(verbatim: finding.field)
                                .font(Typo.codeSmall.weight(.semibold))
                                .foregroundStyle(Palette.ink.color)
                            Text(verbatim: finding.message)
                                .font(Typo.caption)
                                .foregroundStyle(Palette.ink.color)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .help(finding.message)
                    }
                }
            }
            .padding(.horizontal, Space.m)
            .padding(.vertical, Space.s)
            .speclyCard(fill: Palette.badSoft.color, stroke: Palette.bad.color.opacity(0.25), radius: Radius.s)
        }
    }

    // MARK: Step 4 — Connect AI Agents (Optional MCP + Skill Setup)

    private var detectedCount: Int {
        detectedClients.filter(\.detectedOnMac).count
    }

    private var hasUninstalledDetectedClient: Bool {
        detectedClients.contains { $0.detectedOnMac && $0.status != .installedMatching } || !skillInstalled
    }

    private var step4ConnectAI: some View {
        VStack(spacing: Space.m) {
            VStack(spacing: Space.xs) {
                Text("Connect your AI agents")
                    .font(.system(size: 24, weight: .semibold))
                    .tracking(-0.35)
                    .foregroundStyle(Palette.ink.color)
                Text(
                    detectedCount > 0
                        ? String(localized: "Detected \(detectedCount) AI client\(detectedCount == 1 ? "" : "s") on this Mac. Install Specly MCP in one click to test live APIs without exposing Keychain secrets.")
                        : String(localized: "No AI coding clients detected yet. You can still pre-install a config below or set it up later in Settings (⌘,).")
                )
                .font(.system(size: 12.5))
                .foregroundStyle(Palette.muted.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, Space.m)

            VStack(alignment: .leading, spacing: 0) {
                // Card header: section label + Install All Detected CTA
                HStack(spacing: Space.s) {
                    SectionLabel(text: String(localized: "MCP clients"))
                    if detectedCount > 0 {
                        Text("\(detectedCount) detected")
                            .font(Typo.caption)
                            .foregroundStyle(theme.accent.base.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(theme.accent.soft.color, in: Capsule())
                    }
                    Spacer(minLength: 0)
                    if detectedCount > 0 && hasUninstalledDetectedClient {
                        Button {
                            installAllDetectedClients()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.down.circle")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text("Install all detected")
                            }
                        }
                        .buttonStyle(.specly(.secondary, size: .small))
                        .fixedSize()
                    }
                }
                .padding(.horizontal, Space.m)
                .padding(.vertical, 10)

                Rectangle().fill(Palette.line.color).frame(height: 1)

                // Client rows (detected on Mac first)
                VStack(spacing: 0) {
                    ForEach(detectedClients) { item in
                        onboardingClientRow(item)
                        Rectangle()
                            .fill(Palette.line.color)
                            .frame(height: 1)
                            .padding(.leading, Space.m)
                    }

                    // Agent skill row
                    HStack(spacing: Space.m) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(theme.accent.base.color)
                            .frame(width: 18, height: 18)

                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text("Specly Agent Skill")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Palette.ink.color)
                                Text("SKILL.md")
                                    .font(Font.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundStyle(Palette.muted.color)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Palette.selection.color, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            }
                            Text("~/.agents/skills/specly/SKILL.md")
                                .font(Font.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(Palette.faint.color)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 0)

                        Button {
                            toggleOnboardingSkill()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: skillInstalled ? "checkmark" : "arrow.down.circle")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(skillInstalled ? String(localized: "Installed") : String(localized: "Install"))
                            }
                        }
                        .buttonStyle(.specly(.secondary, size: .small))
                        .fixedSize()
                    }
                    .padding(.horizontal, Space.m)
                    .padding(.vertical, 9)
                }
            }
            .background(
                Palette.raised.color.opacity(colorScheme == .dark ? 0.90 : 0.96),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Palette.line.color.opacity(0.85), lineWidth: 1)
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.30 : 0.06),
                radius: 14,
                y: 6
            )

            if let status = mcpStatusMessage {
                Text(status.text)
                    .font(Typo.caption)
                    .foregroundStyle(status.isError ? Palette.bad.color : Palette.ok.color)
                    .lineLimit(1)
            } else {
                Text("Credentials stay in macOS Keychain. Production writes stay blocked by default.")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.faint.color)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, Space.m)
        .onAppear { refreshDetectedAIClients() }
    }

    private func onboardingClientRow(_ item: MCPClientDetection) -> some View {
        HStack(spacing: Space.m) {
            onboardingClientLogo(item.client, muted: !item.detectedOnMac && !item.isInstalled)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(item.client.rawValue)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(item.detectedOnMac || item.isInstalled ? Palette.ink.color : Palette.muted.color)
                    if item.detectedOnMac {
                        Text("Detected")
                            .font(Typo.badge)
                            .foregroundStyle(Palette.ok.color)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Palette.okSoft.color, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    } else {
                        Text("Not installed")
                            .font(Typo.badge)
                            .foregroundStyle(Palette.faint.color)
                    }
                }
                Text(item.client.configLocation)
                    .font(Font.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(Palette.faint.color)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            Button {
                toggleOnboardingClient(item)
            } label: {
                HStack(spacing: 4) {
                    switch item.status {
                    case .installedMatching:
                        Image(systemName: "checkmark")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("Installed")
                    case .installedDifferent:
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("Update")
                    case .notInstalled:
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("Install")
                    }
                }
            }
            .buttonStyle(.specly(item.detectedOnMac && item.status != .installedMatching ? .primary : .secondary, size: .small))
            .fixedSize()
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, 8)
        .opacity(item.detectedOnMac || item.isInstalled ? 1 : 0.78)
    }

    @ViewBuilder
    private func onboardingClientLogo(_ client: MCPClientKind, muted: Bool) -> some View {
        if client.isMonochromeTemplate {
            Image(client.assetName)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 18, height: 18)
                .foregroundStyle(muted ? Palette.faint.color : Palette.ink.color)
        } else {
            Image(client.assetName)
                .resizable()
                .scaledToFit()
                .frame(width: 18, height: 18)
                .opacity(muted ? 0.55 : 1)
        }
    }

    private func refreshDetectedAIClients() {
        detectedClients = MCPInstaller.detectClients()
        skillInstalled = MCPInstaller.isSkillInstalled()
    }

    private func toggleOnboardingClient(_ item: MCPClientDetection) {
        do {
            if item.status == .installedMatching {
                try MCPInstaller.uninstall(client: item.client)
                mcpStatusMessage = ("Removed Specly MCP from \(item.client.rawValue).", false)
            } else {
                try MCPInstaller.install(client: item.client, command: MCPInstaller.defaultExecutablePath, args: ["--mcp"])
                mcpStatusMessage = ("Installed Specly MCP for \(item.client.rawValue) (\(item.client.configLocation)).", false)
            }
            refreshDetectedAIClients()
        } catch {
            mcpStatusMessage = (error.localizedDescription, true)
        }
    }

    private func toggleOnboardingSkill() {
        do {
            if skillInstalled {
                try MCPInstaller.uninstallSkill()
                mcpStatusMessage = ("Removed Specly Agent Skill.", false)
            } else {
                try MCPInstaller.installSkill()
                mcpStatusMessage = ("Installed Specly Agent Skill to ~/.agents/skills/specly/SKILL.md.", false)
            }
            refreshDetectedAIClients()
        } catch {
            mcpStatusMessage = (error.localizedDescription, true)
        }
    }

    private func installAllDetectedClients() {
        var installedNames: [String] = []
        do {
            for item in detectedClients where item.detectedOnMac && item.status != .installedMatching {
                try MCPInstaller.install(client: item.client, command: MCPInstaller.defaultExecutablePath, args: ["--mcp"])
                installedNames.append(item.client.rawValue)
            }
            if !skillInstalled {
                try MCPInstaller.installSkill()
                installedNames.append("Agent Skill")
            }
            refreshDetectedAIClients()
            if !installedNames.isEmpty {
                mcpStatusMessage = ("Installed for \(installedNames.joined(separator: ", ")).", false)
            }
        } catch {
            mcpStatusMessage = (error.localizedDescription, true)
        }
    }

    // MARK: Step 5 — All Set Celebration

    private var step4Ready: some View {
        VStack(spacing: Space.l) {
            VStack(spacing: Space.m) {
                ZStack {
                    // Precision hairline corner brackets lock onto the emblem during the finale beat.
                    OnboardingPrecisionBrackets()
                        .stroke(
                            theme.accent.base.color.opacity(isLaunchingFinale ? 0.85 : 0),
                            style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round)
                        )
                        .frame(width: 96, height: 96)
                        .scaleEffect(isLaunchingFinale ? 1.0 : 1.20)
                        .motion(Motion.base, value: isLaunchingFinale)

                    OnboardingCompletionEmblem()
                        .scaleEffect(isLaunchingFinale && !reduceMotion ? 1.05 : 1.0)
                        .motion(Motion.base, value: isLaunchingFinale)
                }
                .frame(width: 96, height: 96)

                VStack(spacing: Space.xs) {
                    Text("You're all set")
                        .font(.system(size: 26, weight: .semibold))
                        .tracking(-0.4)
                        .foregroundStyle(Palette.ink.color)
                    Text("Point Specly at any localhost server, repo folder, or OpenAPI file.")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.muted.color)
                }
                .opacity(isLaunchingFinale ? 0 : 1)
                .offset(y: isLaunchingFinale && !reduceMotion ? 8 : 0)
                .motion(Motion.base, value: isLaunchingFinale)
            }

            VStack(alignment: .leading, spacing: Space.m) {
                SectionLabel(text: String(localized: "Your first steps"))

                VStack(spacing: Space.s + 2) {
                    doneChecklistRow(
                        visible: doneRevealCount >= 1 || reduceMotion,
                        title: String(localized: "Local & private"),
                        detail: String(localized: "YAML collections in Git · Zero telemetry")
                    )

                    let connectedNames = detectedClients.filter(\.isInstalled).map(\.client.rawValue)
                    let aiDetail: String = {
                        if !connectedNames.isEmpty && skillInstalled {
                            return connectedNames.prefix(2).joined(separator: ", ") + (connectedNames.count > 2 ? " +\(connectedNames.count - 2)" : "") + " · Skill ready"
                        } else if !connectedNames.isEmpty {
                            return connectedNames.prefix(3).joined(separator: ", ")
                        } else if skillInstalled {
                            return String(localized: "Agent Skill ready · Set up MCP in ⌘,")
                        } else {
                            return String(localized: "Catch drift and copy redacted AI reports")
                        }
                    }()

                    doneChecklistRow(
                        visible: doneRevealCount >= 2 || reduceMotion,
                        title: connectedNames.isEmpty ? String(localized: "Live OpenAPI checks") : String(localized: "OpenAPI + MCP ready"),
                        detail: aiDetail
                    )

                    // Active highlighted shortcut row
                    HStack(spacing: Space.s) {
                        ZStack {
                            Circle()
                                .fill(theme.accent.soft.color)
                            Image(systemName: "command")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(theme.accent.base.color)
                        }
                        .frame(width: 20, height: 20)
                        .accessibilityHidden(true)

                        Text("Key shortcuts")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Palette.ink.color)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)

                        Spacer(minLength: Space.s)

                        HStack(spacing: Space.m) {
                            shortcutMini(keys: ["⌘", "O"], label: String(localized: "Open"))
                            shortcutMini(keys: ["⌘", "K"], label: String(localized: "Jump"))
                            shortcutMini(keys: ["⌘", "↩"], label: String(localized: "Send"))
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, Space.m)
                    .padding(.vertical, Space.s)
                    .background(
                        theme.accent.soft.color.opacity(colorScheme == .dark ? 0.55 : 0.70),
                        in: RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
                            .strokeBorder(theme.accent.base.color.opacity(0.28), lineWidth: 1)
                    )
                    .opacity(doneRevealCount >= 3 || reduceMotion ? 1 : 0)
                    .offset(y: doneRevealCount >= 3 || reduceMotion ? 0 : 6)
                    .motion(Motion.base, value: doneRevealCount)

                    // Quick-start secondary actions row
                    HStack(spacing: Space.s) {
                        quickStartButton(symbol: "folder", title: String(localized: "Open Folder…")) {
                            performFinaleAction(onOpenFolder)
                        }
                        quickStartButton(symbol: "square.and.arrow.down", title: String(localized: "Import…")) {
                            performFinaleAction(onImport)
                        }
                        quickStartButton(symbol: "plus.square", title: String(localized: "New Collection")) {
                            performFinaleAction(onNewCollection)
                        }
                    }
                    .padding(.top, Space.xxs)
                    .opacity(doneRevealCount >= 4 || reduceMotion ? 1 : 0)
                    .offset(y: doneRevealCount >= 4 || reduceMotion ? 0 : 6)
                    .motion(Motion.base, value: doneRevealCount)
                }
            }
            .padding(Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Palette.raised.color.opacity(colorScheme == .dark ? 0.90 : 0.95),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Palette.line.color.opacity(0.85), lineWidth: 1)
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.08),
                radius: 16,
                y: 8
            )
            .opacity(isLaunchingFinale ? 0 : 1)
            .scaleEffect(isLaunchingFinale && !reduceMotion ? 0.98 : 1.0)
            .offset(y: isLaunchingFinale && !reduceMotion ? 10 : 0)
            .motion(Motion.base, value: isLaunchingFinale)
        }
        .padding(.horizontal, Space.m)
    }

    private func doneChecklistRow(visible: Bool, title: String, detail: String) -> some View {
        HStack(spacing: Space.m) {
            ZStack {
                Circle()
                    .fill(Palette.okSoft.color)
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Palette.ok.color)
            }
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)

            Text(verbatim: title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.ink.color)

            Spacer(minLength: 0)

            Text(verbatim: detail)
                .font(Typo.caption)
                .foregroundStyle(Palette.muted.color)
                .lineLimit(1)
        }
        .opacity(visible ? 1 : 0)
        .offset(y: visible ? 0 : 6)
        .motion(Motion.base, value: visible)
    }

    private func shortcutMini(keys: [String], label: String) -> some View {
        HStack(spacing: 4) {
            Keycaps(keys: keys)
            Text(verbatim: label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.muted.color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func quickStartButton(symbol: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .medium))
                    .accessibilityHidden(true)
                Text(verbatim: title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.specly(.secondary, size: .regular))
    }
}

// MARK: - Onboarding Button Styles

/// High-contrast anchored bottom pill CTA matching Knowns' calm wizard footer (press scale 0.97).
private struct OnboardingPrimaryPillStyle: ButtonStyle {
    @SwiftUI.Environment(Theme.self) private var theme
    @SwiftUI.Environment(\.colorScheme) private var colorScheme
    @SwiftUI.Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(theme.accent.onAccent.color)
            .background(
                theme.accent.base.color.opacity(configuration.isPressed ? 0.86 : 1),
                in: Capsule()
            )
            .shadow(
                color: theme.accent.base.color.opacity(colorScheme == .dark ? 0.28 : 0.24),
                radius: 14,
                y: 6
            )
            .opacity(isEnabled ? 1 : 0.65)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .motion(configuration.isPressed ? Motion.fast : Motion.land, value: configuration.isPressed)
            .contentShape(Capsule())
    }
}

/// Circular back button in the sticky progress header (press scale 0.94, chip/stepper scale per kn-motion).
private struct OnboardingCircleButtonStyle: ButtonStyle {
    @SwiftUI.Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                (configuration.isPressed ? Palette.selection.color : Palette.raised.color),
                in: Circle()
            )
            .overlay(Circle().strokeBorder(Palette.line.color, lineWidth: 1))
            .opacity(isEnabled ? 1 : 0.45)
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .motion(configuration.isPressed ? Motion.fast : Motion.land, value: configuration.isPressed)
            .contentShape(Circle())
    }
}
