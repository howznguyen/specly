import AppKit
import SwiftUI

/// Dedicated native macOS window controller for the Collection Runner (`760x560`, unified chrome).
@MainActor
final class CollectionRunnerWindowController: NSWindowController, NSWindowDelegate {
    let runnerModel: CollectionRunnerModel

    init(appModel: AppModel, initialFolder: String? = nil) {
        self.runnerModel = CollectionRunnerModel(appModel: appModel, initialFolder: initialFolder)
        let size = NSSize(width: 780, height: 560)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = Self.windowTitle(collection: runnerModel.collectionTitle, folder: initialFolder)
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.minSize = NSSize(width: 720, height: 500)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("SpeclyCollectionRunner")
        super.init(window: window)
        window.delegate = self
        window.contentViewController = NSHostingController(
            rootView: CollectionRunnerView(model: runnerModel).speclyTheme()
        )
        window.setContentSize(size)
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Updates the runner scope and brings the window to front.
    func show(folder: String? = nil) {
        if !runnerModel.isRunning {
            runnerModel.reloadOptions(initialFolder: folder)
        }
        window?.title = Self.windowTitle(
            collection: runnerModel.collectionTitle,
            folder: runnerModel.selectedFolder.isEmpty ? nil : runnerModel.selectedFolder
        )
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if runnerModel.isRunning {
            runnerModel.stop()
        }
    }

    private static func windowTitle(collection: String, folder: String?) -> String {
        if let folder, !folder.isEmpty {
            return String(localized: "Run \(folder) · \(collection)")
        }
        return String(localized: "Collection Runner · \(collection)")
    }
}
