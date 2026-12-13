import AppKit
import Observation
import SwiftUI

/// How floating surfaces (toolbar pills, floating bars, sheets) are drawn.
enum GlassMode: String, CaseIterable, Sendable {
    /// Liquid Glass on macOS 26 and later, material fallback on macOS 14-15.
    case automatic
    /// Always draw the macOS 14-15 fallback, so it can be checked on a new macOS.
    case forceFallback

    var title: String {
        switch self {
        case .automatic: String(localized: "Liquid Glass (automatic)")
        case .forceFallback: String(localized: "Force macOS 14-15 fallback")
        }
    }
}

/// What a surface actually renders with, after OS support and accessibility are applied.
enum SurfaceRendering: Sendable, Equatable {
    /// SwiftUI `glassEffect` (macOS 26+).
    case glass
    /// Blur material with a hairline border: the macOS 14-15 look.
    case material
    /// Opaque fill with a firm border: Reduce Transparency or Increase Contrast.
    case solid
}

/// Live design settings shared by every window: accent and glass mode.
@MainActor
@Observable
final class Theme {
    /// The one app-wide theme. Windows inject it into their SwiftUI environment.
    static let shared = Theme()

    var accentChoice: AccentChoice = .green {
        didSet { NotificationCenter.default.post(name: .themeDidChange, object: nil) }
    }
    var glassMode: GlassMode = .automatic {
        didSet { NotificationCenter.default.post(name: .themeDidChange, object: nil) }
    }

    /// Draws every floating surface solid, as Reduce Transparency would. The real setting cannot
    /// be flipped by an app, so this lets the solid look be checked and captured.
    var simulateSolidSurfaces = false {
        didSet { NotificationCenter.default.post(name: .themeDidChange, object: nil) }
    }

    var accent: AccentPalette { accentChoice.palette }

    /// True when this macOS can draw Liquid Glass at all.
    nonisolated static var systemSupportsGlass: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    /// Picks the rendering for a surface given the accessibility state of the view asking.
    func rendering(reduceTransparency: Bool, increaseContrast: Bool) -> SurfaceRendering {
        if reduceTransparency || increaseContrast || simulateSolidSurfaces { return .solid }
        if glassMode == .automatic, Self.systemSupportsGlass { return .glass }
        return .material
    }

    /// AppKit-side version of `rendering`, reading the workspace accessibility flags.
    func appKitRendering() -> SurfaceRendering {
        let workspace = NSWorkspace.shared
        return rendering(
            reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
            increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast
        )
    }
}

extension Notification.Name {
    /// Posted when accent or glass mode changes, so AppKit views can redraw.
    static let themeDidChange = Notification.Name("dev.specly.themeDidChange")
}

/// Root wrapper that injects the shared theme and re-tints when the accent changes.
struct ThemedRoot<Content: View>: View {
    private let theme = Theme.shared
    let content: Content

    var body: some View {
        content
            .environment(theme)
            .tint(theme.accent.base.color)
    }
}

extension View {
    /// Injects the shared theme. Every hosting controller calls this once on its root view.
    func speclyTheme() -> some View {
        ThemedRoot(content: self)
    }
}
