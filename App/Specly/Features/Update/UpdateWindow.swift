import AppKit
import SpeclyCore
import SwiftUI

/// Native macOS window hosting Specly's Software Update prompt and in-place install progress.
@MainActor
final class UpdateWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let coordinator: UpdateCoordinator
    private var anchorTopLeft: NSPoint?

    init(coordinator: UpdateCoordinator) {
        self.coordinator = coordinator
        let host = NSHostingController(rootView: UpdateSheetView(coordinator: coordinator).speclyTheme())
        host.sizingOptions = [.preferredContentSize]

        let w = NSWindow(contentViewController: host)
        w.styleMask = [.titled, .closable, .fullSizeContentView]
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.title = String(localized: "Software Update")
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        self.window = w
        super.init()
        w.delegate = self
        w.setContentSize(host.view.fittingSize)
    }

    func show() {
        if anchorTopLeft == nil { window.center() }
        anchorTopLeft = NSPoint(x: window.frame.minX, y: window.frame.maxY)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func closeWindow() {
        window.orderOut(nil)
    }

    func windowDidResize(_ notification: Notification) {
        if let p = anchorTopLeft, abs(window.frame.maxY - p.y) > 0.5 {
            window.setFrameTopLeftPoint(p)
        }
    }

    func windowDidMove(_ notification: Notification) {
        anchorTopLeft = NSPoint(x: window.frame.minX, y: window.frame.maxY)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        switch coordinator.stage {
        case .prompt, .failed:
            coordinator.dismissWindow()
        case .downloading:
            coordinator.cancelInstall()
        case .verifying, .installing:
            NSSound.beep()
        }
        return false
    }
}

/// Compact 460pt update dialog matching Specly's calm surface & motion grammar.
struct UpdateSheetView: View {
    @Bindable var coordinator: UpdateCoordinator
    @SwiftUI.Environment(Theme.self) private var theme

    private var release: AppReleaseInfo? { coordinator.availableRelease }
    private var noteBlocks: [ReleaseNoteBlock] {
        guard let notes = release?.releaseNotes, !notes.isEmpty else { return [] }
        return AppUpdatePolicy.parseReleaseNotes(notes)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            header
            bodyContent
            footer
        }
        .padding(.horizontal, Space.xl)
        .padding(.top, 32)
        .padding(.bottom, Space.l)
        .frame(width: 468, alignment: .leading)
        .background(Palette.window.color)
        .motion(Motion.fast, value: coordinator.stage)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: Space.m) {
            AppMark(size: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(headerTitle)
                    .font(Typo.paneTitle)
                    .foregroundStyle(Palette.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Space.xs) {
                    Text(verbatim: "v\(coordinator.currentVersion)")
                        .font(Typo.digits(12))
                        .foregroundStyle(Palette.muted.color)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Palette.faint.color)
                        .accessibilityHidden(true)
                    if let version = release?.version {
                        TagBadge(text: "v\(version)", tone: .accent)
                    }
                }
            }
        }
    }

    private var headerTitle: String {
        let version = release?.version ?? ""
        if coordinator.stage.isBusy {
            return String(localized: "Updating to Specly \(version)…")
        }
        return String(localized: "Specly \(version) is available")
    }

    @ViewBuilder
    private var bodyContent: some View {
        switch coordinator.stage {
        case .prompt:
            VStack(alignment: .leading, spacing: Space.s) {
                if !coordinator.canAutoInstall, let reason = coordinator.manualInstallReason {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        Image(systemName: "info.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.warn.color)
                            .accessibilityHidden(true)
                        Text(verbatim: reason)
                            .font(Typo.callout)
                            .foregroundStyle(Palette.muted.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(Space.s)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .speclyCard(fill: Palette.warnSoft.color, stroke: Palette.warn.color.opacity(0.25))
                }

                if !noteBlocks.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: Space.xs + 2) {
                            ForEach(Array(noteBlocks.enumerated()), id: \.offset) { _, block in
                                releaseNoteRow(block)
                            }
                        }
                        .padding(Space.m)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 240)
                    .speclyCard(fill: Palette.pane.color, stroke: Palette.line.color)
                }
            }

        case .downloading, .verifying, .installing:
            progressSection

        case let .failed(message):
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(spacing: Space.xs) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.bad.color)
                    Text("Update failed")
                        .font(Typo.heading)
                        .foregroundStyle(Palette.bad.color)
                }
                Text(verbatim: message)
                    .font(Typo.callout)
                    .foregroundStyle(Palette.ink.color)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .speclyCard(fill: Palette.badSoft.color, stroke: Palette.bad.color.opacity(0.28))
        }
    }

    @ViewBuilder
    private func releaseNoteRow(_ block: ReleaseNoteBlock) -> some View {
        switch block {
        case let .heading(text):
            Text(verbatim: text.uppercased())
                .font(Typo.caption.weight(.semibold))
                .tracking(0.5)
                .foregroundStyle(Palette.muted.color)
                .padding(.top, Space.xs)
        case let .bullet(text):
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                Circle()
                    .fill(theme.accent.base.color)
                    .frame(width: 4, height: 4)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 3 }
                Text(verbatim: text)
                    .font(Typo.callout)
                    .foregroundStyle(Palette.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case let .paragraph(text):
            Text(verbatim: text)
                .font(Typo.callout)
                .foregroundStyle(Palette.muted.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var progressSection: some View {
        let activeIndex: Int = {
            switch coordinator.stage {
            case .downloading: 0
            case .verifying: 1
            case .installing: 2
            default: 0
            }
        }()

        return VStack(alignment: .leading, spacing: Space.m) {
            VStack(alignment: .leading, spacing: Space.xs) {
                stepRow(title: String(localized: "Downloading disk image…"), state: activeIndex == 0 ? .active : .done)
                if case let .downloading(received, total) = coordinator.stage {
                    Group {
                        if total > 0 {
                            ProgressView(value: Double(min(received, total)), total: Double(total))
                        } else {
                            ProgressView()
                        }
                    }
                    .progressViewStyle(.linear)
                    .tint(theme.accent.base.color)
                    .padding(.leading, 24)

                    Text(verbatim: formatTransfer(received: received, total: total))
                        .font(Typo.digits(11))
                        .foregroundStyle(Palette.muted.color)
                        .padding(.leading, 24)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                stepRow(
                    title: String(localized: "Verifying SHA-256 & Apple Developer signature…"),
                    state: activeIndex < 1 ? .pending : activeIndex == 1 ? .active : .done
                )
            }

            stepRow(
                title: String(localized: "Replacing Specly.app and relaunching…"),
                state: activeIndex < 2 ? .pending : .active
            )
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .speclyCard(fill: Palette.pane.color, stroke: Palette.line.color)
    }

    private enum StepState { case pending, active, done }

    private func stepRow(title: String, state: StepState) -> some View {
        HStack(spacing: Space.s) {
            ZStack {
                switch state {
                case .done:
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.ok.color)
                case .active:
                    ProgressView().controlSize(.mini)
                case .pending:
                    Image(systemName: "circle")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.faint.color)
                }
            }
            .frame(width: 16, height: 16)

            Text(verbatim: title)
                .font(Typo.callout.weight(state == .active ? .semibold : .regular))
                .foregroundStyle(state == .pending ? Palette.muted.color : Palette.ink.color)
        }
    }

    private var footer: some View {
        HStack(spacing: Space.s) {
            switch coordinator.stage {
            case .prompt:
                Button(String(localized: "Skip This Version")) {
                    coordinator.skipAvailableVersion()
                }
                .buttonStyle(.specly(.ghost, size: .small))

                Spacer(minLength: 0)

                Button(String(localized: "Later")) {
                    coordinator.dismissWindow()
                }
                .buttonStyle(.specly(.secondary))
                .keyboardShortcut(.cancelAction)

                Button(coordinator.canAutoInstall ? String(localized: "Install & Relaunch") : String(localized: "Download Release")) {
                    coordinator.startInstall()
                }
                .buttonStyle(.specly(.primary))
                .keyboardShortcut(.defaultAction)

            case .downloading:
                Spacer(minLength: 0)
                Button(String(localized: "Cancel")) {
                    coordinator.cancelInstall()
                }
                .buttonStyle(.specly(.secondary))
                .keyboardShortcut(.cancelAction)

            case .verifying, .installing:
                Spacer(minLength: 0)
                Text("Please wait…")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.muted.color)

            case .failed:
                Button(String(localized: "Open GitHub Release")) {
                    coordinator.openReleasePage()
                }
                .buttonStyle(.specly(.secondary))

                Spacer(minLength: 0)

                Button(String(localized: "Close")) {
                    coordinator.dismissWindow()
                }
                .buttonStyle(.specly(.primary))
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func formatTransfer(received: Int64, total: Int64) -> String {
        let done = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
        if total > 0 {
            let full = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            return "\(done) / \(full)"
        }
        return done
    }
}
