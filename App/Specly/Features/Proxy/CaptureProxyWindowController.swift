import AppKit
import SwiftUI

/// Dedicated native macOS window controller for the Local Capture Proxy (`920x620`, unified chrome).
@MainActor
final class CaptureProxyWindowController: NSWindowController, NSWindowDelegate {
    let proxyModel: CaptureProxyModel

    init(appModel: AppModel) {
        self.proxyModel = CaptureProxyModel(appModel: appModel)
        let size = NSSize(width: 920, height: 620)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = String(localized: "Capture Proxy")
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.minSize = NSSize(width: 820, height: 520)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("SpeclyCaptureProxy")
        super.init(window: window)
        window.delegate = self
        window.contentViewController = NSHostingController(
            rootView: CaptureProxyView(model: proxyModel).speclyTheme()
        )
        window.setContentSize(size)
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Syncs the active OpenAPI spec and brings the Capture Proxy window to front.
    func show() {
        proxyModel.syncAttachedOpenAPISpec()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if proxyModel.isRunning {
            proxyModel.stop()
        }
    }
}
