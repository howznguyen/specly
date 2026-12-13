import AppKit
import SwiftUI

/// AppKit window controller hosting the 4-step Knowns-inspired interactive `OnboardingView`.
@MainActor
final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    struct Actions {
        var onImport: () -> Void
        var onSkip: () -> Void
        var onOpenSampleInApp: () -> Void
        var onOpenServer: () -> Void
        var onOpenFolder: () -> Void
        var onNewCollection: () -> Void
        var onWindowCloseWithoutAction: () -> Void
    }

    static let contentSize = NSSize(width: 780, height: 580)

    let model = OnboardingModel()
    private let actions: Actions
    private var completedExplicitAction = false

    init(actions: Actions) {
        self.actions = actions
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.contentSize),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.title = String(localized: "Welcome to Specly")
        super.init(window: window)
        window.delegate = self

        let view = OnboardingView(
            model: model,
            onImport: { [weak self] in self?.finish { $0.onImport() } },
            onSkip: { [weak self] in self?.finish { $0.onSkip() } },
            onOpenSampleInApp: { [weak self] in self?.finish { $0.onOpenSampleInApp() } },
            onOpenServer: { [weak self] in self?.finish { $0.onOpenServer() } },
            onOpenFolder: { [weak self] in self?.finish { $0.onOpenFolder() } },
            onNewCollection: { [weak self] in self?.finish { $0.onNewCollection() } }
        )
        window.contentViewController = NSHostingController(rootView: view.speclyTheme())
        window.setContentSize(Self.contentSize)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Resets the tour to Step 1, centers the window, and brings it forward.
    func showFromStart() {
        completedExplicitAction = false
        model.reset()
        window?.center()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Opens the onboarding window directly on a specific step (used by automated snapshot runs).
    func showAtStep(_ step: OnboardingModel.Step, activate: Bool = true) {
        completedExplicitAction = false
        model.reset()
        model.step = step
        window?.center()
        showWindow(nil)
        if activate {
            window?.makeKeyAndOrderFront(nil)
        } else {
            window?.orderFront(nil)
        }
    }

    /// Dismisses the onboarding window as part of an explicit navigation action.
    func dismissSilently() {
        completedExplicitAction = true
        window?.orderOut(nil)
    }

    private func finish(_ run: (Actions) -> Void) {
        completedExplicitAction = true
        AppSettings.shared.onboardingCompleted = true
        window?.orderOut(nil)
        run(actions)
    }

    func windowWillClose(_ notification: Notification) {
        guard !completedExplicitAction else { return }
        AppSettings.shared.onboardingCompleted = true
        actions.onWindowCloseWithoutAction()
    }
}
