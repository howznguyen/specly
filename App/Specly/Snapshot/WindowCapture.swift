import AppKit
@preconcurrency import ScreenCaptureKit

/// Captures real on-screen windows with ScreenCaptureKit, including only the given windows
/// (parent, attached sheet, child panels), so glass and materials composite as on screen and
/// nothing else on the desktop gets in. Needs Screen Recording permission for the launching process.
@MainActor
enum WindowCapture {
    enum Failure: Error { case windowsNotOnScreen, noDisplay }

    static func capture(windows: [NSWindow], region frame: NSRect, scale: CGFloat) async throws -> NSBitmapImageRep {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let ids = Set(windows.map { CGWindowID($0.windowNumber) })
        let included = content.windows.filter { ids.contains($0.windowID) }
        guard !included.isEmpty else { throw Failure.windowsNotOnScreen }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? frame.maxY
        let globalRect = CGRect(x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height)
        guard let display = content.displays.first(where: { $0.frame.intersects(globalRect) }) ?? content.displays.first else {
            throw Failure.noDisplay
        }
        let filter = SCContentFilter(display: display, including: included)
        let config = SCStreamConfiguration()
        config.sourceRect = globalRect.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        config.width = Int(frame.width * scale)
        config.height = Int(frame.height * scale)
        config.showsCursor = false
        config.capturesAudio = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return NSBitmapImageRep(cgImage: image)
    }

    /// The last capture error, for run summaries.
    private(set) static var lastError: String?

    /// Captures a window and its attached sheet into a PNG. Returns false on failure.
    static func save(_ window: NSWindow, to url: URL) async -> Bool {
        let windows = [window] + (window.attachedSheet.map { [$0] } ?? []) + (window.childWindows ?? [])
        do {
            let rep = try await capture(windows: windows, region: window.frame, scale: window.backingScaleFactor)
            guard let data = rep.representation(using: .png, properties: [:]) else { lastError = "PNG encode"; return false }
            try data.write(to: url)
            return true
        } catch {
            lastError = String(describing: error)
            return false
        }
    }

    /// Snapshot-only: brings Specly's windows above the others for capture, without activating the
    /// app, so a scripted run never takes focus from the owner's front app.
    static func forceActivate() {
        for window in NSApp.windows where window.isVisible { window.orderFrontRegardless() }
    }
}
