import SwiftUI

/// What a surface is for. Glass belongs on things that float over content, never on the content itself.
enum SurfaceRole: Sendable {
    /// Toolbar pills and floating bars.
    case bar
    /// Popovers, the quick switcher, sheets.
    case sheet
    /// A card inside a pane (spec strip, detail panels). Never glass: it is content.
    case card

    var shadowRadius: CGFloat {
        switch self {
        case .bar: 8
        case .sheet: 24
        case .card: 0
        }
    }
}

/// Draws a floating surface as Liquid Glass, as the macOS 14-15 material fallback, or solid,
/// depending on the theme, the OS and Reduce Transparency / Increase Contrast.
struct SpeclySurface<S: InsettableShape>: ViewModifier {
    let role: SurfaceRole
    let shape: S
    var tint: Color?
    var interactive = false

    @Environment(Theme.self) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let rendering = role == .card
            ? .solid
            : theme.rendering(reduceTransparency: reduceTransparency, increaseContrast: contrast == .increased)
        switch rendering {
        case .glass:
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                content.glassEffect(glass, in: shape)
            } else {
                materialBody(content)
            }
            #else
            materialBody(content)
            #endif
        case .material:
            materialBody(content)
        case .solid:
            content
                .background(tint.map { AnyShapeStyle($0.opacity(0.14)) } ?? AnyShapeStyle(Palette.raised.color), in: shape)
                .overlay(shape.strokeBorder(Palette.line.color, lineWidth: contrast == .increased ? 1.5 : 1))
        }
    }

    #if compiler(>=6.2)
    @available(macOS 26.0, *)
    private var glass: Glass {
        var value = Glass.regular
        if let tint { value = value.tint(tint.opacity(0.35)) }
        if interactive { value = value.interactive() }
        return value
    }
    #endif

    @ViewBuilder
    private func materialBody(_ content: Content) -> some View {
        content
            .background {
                ZStack {
                    shape.fill(role == .sheet ? .regularMaterial : .thinMaterial)
                    if let tint { shape.fill(tint.opacity(0.10)) }
                    // Top highlight: the fallback's nod to glass lighting.
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.35), Color.white.opacity(0.04)],
                            startPoint: .top, endPoint: .bottom),
                        lineWidth: 0.75)
                }
                .shadow(color: .black.opacity(role == .sheet ? 0.18 : 0.08), radius: role.shadowRadius, y: role == .sheet ? 8 : 2)
            }
            .overlay(shape.strokeBorder(Palette.line.color.opacity(0.55), lineWidth: 0.5))
    }
}

/// Groups glass surfaces so they blend and morph together on macOS 26+. No-op on the fallback.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = Space.s
    @ViewBuilder var content: Content

    @Environment(Theme.self) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *),
           theme.rendering(reduceTransparency: reduceTransparency, increaseContrast: contrast == .increased) == .glass {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

extension View {
    /// Floating surface: glass, material fallback or solid. See `SpeclySurface`.
    func speclySurface<S: InsettableShape>(_ role: SurfaceRole, in shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(SpeclySurface(role: role, shape: shape, tint: tint, interactive: interactive))
    }

    /// Floating surface in a rounded rectangle of the given radius.
    func speclySurface(_ role: SurfaceRole, radius: CGFloat, tint: Color? = nil, interactive: Bool = false) -> some View {
        speclySurface(role, in: RoundedRectangle(cornerRadius: radius, style: .continuous), tint: tint, interactive: interactive)
    }

    /// Content card: opaque, hairline border. Used inside panes.
    func speclyCard(fill: Color = Palette.raised.color, stroke: Color = Palette.line.color, radius: CGFloat = Radius.m) -> some View {
        background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(stroke, lineWidth: 1))
    }
}
