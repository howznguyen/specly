import SwiftUI

// MARK: - Ambient Radial Glow & Living Hero Aurora

/// Living bottle-green & seafoam fluid aurora active on Step 1 (`Hero`), inspired by editorial
/// glass openings and written specifically for Specly's accent palette. Uses `MeshGradient` on
/// macOS 15+ with a layered radial fallback on macOS 14, and exhales smoothly when leaving Step 1.
struct OnboardingAuroraBackdrop: View {
    let isActive: Bool

    @Environment(Theme.self) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion || !isActive)) { timeline in
            let phase: Double = reduceMotion
                ? 0.25
                : (timeline.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: Motion.auroraPeriod) / Motion.auroraPeriod) * .pi * 2.0

            ZStack {
                auroraField(phase: phase)
                OnboardingSubtleGrain(isDark: colorScheme == .dark)
            }
        }
        .scaleEffect(isActive || reduceMotion ? 1.0 : 1.05)
        .opacity(isActive ? 1 : 0)
        .motion(Motion.travel, value: isActive)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func auroraField(phase: Double) -> some View {
        if #available(macOS 15.0, *) {
            meshAurora(phase: phase)
        } else {
            radialFallbackAurora(phase: phase)
        }
    }

    @available(macOS 15.0, *)
    private func meshAurora(phase: Double) -> some View {
        let dx1 = Float(sin(phase) * 0.08)
        let dy1 = Float(cos(phase * 0.8) * 0.06)
        let dx2 = Float(cos(phase * 0.9) * 0.07)
        let dy2 = Float(sin(phase * 0.7) * 0.06)

        let base = Palette.window.color
        let accent = theme.accent.base.color
        let soft = theme.accent.soft.color
        let ok = Palette.ok.color

        let colors: [Color] = colorScheme == .dark
            ? [
                base,
                accent.opacity(0.28),
                base,
                accent.opacity(0.16),
                accent.opacity(0.32),
                ok.opacity(0.14),
                base,
                base.opacity(0.95),
                base,
            ]
            : [
                base,
                soft.opacity(0.95),
                base,
                soft.opacity(0.65),
                accent.opacity(0.18),
                Palette.okSoft.color.opacity(0.60),
                base,
                base,
                base,
            ]

        return MeshGradient(
            width: 3,
            height: 3,
            points: [
                SIMD2<Float>(0.0, 0.0), SIMD2<Float>(0.5 + dx1, 0.0), SIMD2<Float>(1.0, 0.0),
                SIMD2<Float>(0.0, 0.44 + dy1), SIMD2<Float>(0.5 + dx2, 0.40 + dy2), SIMD2<Float>(1.0, 0.46 - dy1),
                SIMD2<Float>(0.0, 1.0), SIMD2<Float>(0.5, 1.0), SIMD2<Float>(1.0, 1.0),
            ],
            colors: colors
        )
    }

    private func radialFallbackAurora(phase: Double) -> some View {
        let accent = theme.accent.base.color
        let ok = Palette.ok.color
        let driftX = CGFloat(sin(phase) * 28)
        let driftY = CGFloat(cos(phase * 0.8) * 18)

        return ZStack {
            RadialGradient(
                colors: [
                    accent.opacity(colorScheme == .dark ? 0.28 : 0.17),
                    accent.opacity(colorScheme == .dark ? 0.08 : 0.04),
                    .clear,
                ],
                center: .center,
                startRadius: 12,
                endRadius: 340
            )
            .offset(x: -50 + driftX, y: -90 + driftY)

            RadialGradient(
                colors: [
                    ok.opacity(colorScheme == .dark ? 0.16 : 0.10),
                    .clear,
                ],
                center: .center,
                startRadius: 10,
                endRadius: 280
            )
            .offset(x: 90 - driftX, y: -60 - driftY)
        }
    }
}

/// Ultra-fine deterministic micro-grain rasterized once on GPU for organic depth on the hero aurora.
private struct OnboardingSubtleGrain: View {
    let isDark: Bool

    var body: some View {
        Canvas { context, size in
            var seed: UInt64 = 0x5DEC_1701_9E37_79B9
            let count = 900
            let tint = isDark ? Color.white.opacity(0.032) : Color.black.opacity(0.022)
            for _ in 0..<count {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let x = CGFloat((seed >> 33) & 0xFFFF) / 65535.0 * size.width
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let y = CGFloat((seed >> 33) & 0xFFFF) / 65535.0 * size.height
                let rect = CGRect(x: x, y: y, width: 1.2, height: 1.2)
                context.fill(Path(rect), with: .color(tint))
            }
        }
        .drawingGroup()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Soft top-edge ambient glow that cross-fades from Specly's accent colour to semantic ok green
/// when the user reaches the final "All Set" step.
struct OnboardingAmbientGlow: View {
    let isDone: Bool

    @Environment(Theme.self) private var theme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let primary = isDone ? Palette.ok.color : theme.accent.base.color
        let secondary = theme.accent.base.color
        let primaryAlpha: Double = colorScheme == .dark ? 0.22 : 0.14
        let secondaryAlpha: Double = colorScheme == .dark ? 0.09 : 0.06

        GeometryReader { proxy in
            RadialGradient(
                stops: [
                    .init(color: primary.opacity(primaryAlpha), location: 0),
                    .init(color: secondary.opacity(secondaryAlpha), location: 0.46),
                    .init(color: .clear, location: 0.80),
                ],
                center: UnitPoint(x: 0.5, y: -0.10),
                startRadius: 10,
                endRadius: max(proxy.size.width * 0.55, 280)
            )
            .frame(height: proxy.size.height * 0.58)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .motion(Motion.travel, value: isDone)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Directional Step Transition (Slide ±24pt + 3pt Blur Dissolve)

private struct OnboardingStepModifier: ViewModifier {
    let offsetX: CGFloat
    let blurRadius: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .offset(x: offsetX)
            .blur(radius: blurRadius)
            .opacity(opacity)
    }
}

extension AnyTransition {
    /// Directional slide (±24pt) paired with a 3pt blur dissolve (kn-motion rule 14).
    /// Collapses cleanly to `.identity` when Reduce Motion is active.
    static func onboardingStep(forward: Bool, reduceMotion: Bool) -> AnyTransition {
        if reduceMotion { return .identity }
        let enterOffset: CGFloat = forward ? 24 : -24
        let exitOffset: CGFloat = forward ? -18 : 18
        return .asymmetric(
            insertion: .modifier(
                active: OnboardingStepModifier(offsetX: enterOffset, blurRadius: 3, opacity: 0),
                identity: OnboardingStepModifier(offsetX: 0, blurRadius: 0, opacity: 1)
            ),
            removal: .modifier(
                active: OnboardingStepModifier(offsetX: exitOffset, blurRadius: 2, opacity: 0),
                identity: OnboardingStepModifier(offsetX: 0, blurRadius: 0, opacity: 1)
            )
        )
    }
}

// MARK: - SwapText (Smooth CTA Label Swap)

/// Cross-swaps a short button label with subtle opacity, 2pt blur, and 4pt vertical lift so the
/// anchored bottom CTA updates cleanly without shifting layout.
struct OnboardingSwapText: View {
    let text: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var swapTransition: AnyTransition {
        if reduceMotion { return .identity }
        return .asymmetric(
            insertion: .modifier(
                active: SwapTextModifier(offsetY: 4, blurRadius: 2, opacity: 0),
                identity: SwapTextModifier(offsetY: 0, blurRadius: 0, opacity: 1)
            ),
            removal: .modifier(
                active: SwapTextModifier(offsetY: -4, blurRadius: 2, opacity: 0),
                identity: SwapTextModifier(offsetY: 0, blurRadius: 0, opacity: 1)
            )
        )
    }

    var body: some View {
        ZStack {
            Text(verbatim: text)
                .id(text)
                .transition(swapTransition)
        }
        .motion(Motion.base, value: text)
    }
}

private struct SwapTextModifier: ViewModifier {
    let offsetY: CGFloat
    let blurRadius: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .offset(y: offsetY)
            .blur(radius: blurRadius)
            .opacity(opacity)
    }
}

// MARK: - Step 1: Hero Visual (Rotating Tick Dial + Two Floating Preview Cards)

/// Knowns-inspired hero centerpiece tailored for Specly: a slowly rotating radial dashed-tick
/// dial behind two tilted preview cards (OpenAPI request card + dark live spec-check card) and
/// two floating metadata chips.
struct OnboardingHeroVisual: View {
    @Environment(Theme.self) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var appeared = false

    private var dialColor: Color {
        theme.accent.base.color.opacity(colorScheme == .dark ? 0.30 : 0.24)
    }

    var body: some View {
        ZStack {
            // Soft ambient radial halo directly behind the dial.
            Ellipse()
                .fill(
                    RadialGradient(
                        colors: [
                            theme.accent.base.color.opacity(colorScheme == .dark ? 0.26 : 0.16),
                            theme.accent.base.color.opacity(colorScheme == .dark ? 0.08 : 0.05),
                            .clear,
                        ],
                        center: .center,
                        startRadius: 8,
                        endRadius: 145
                    )
                )
                .frame(width: 310, height: 230)
                .blur(radius: 16)

            // Rotating SVG-style radial dashed-tick dial (40s linear, paused under Reduce Motion).
            TimelineView(.animation(paused: reduceMotion)) { timeline in
                let angleDegrees: Double = reduceMotion
                    ? 0
                    : (timeline.date.timeIntervalSinceReferenceDate
                        .truncatingRemainder(dividingBy: Motion.dialPeriod) / Motion.dialPeriod) * 360.0

                RadialTickDial(color: dialColor)
                    .frame(width: 248, height: 248)
                    .rotationEffect(.degrees(angleDegrees))
            }

            // Upper-left tilted card: Mini OpenAPI Request Card (-3deg).
            heroRequestCard
                .frame(width: 242)
                .rotationEffect(.degrees(-3))
                .offset(x: -84, y: -46)
                .opacity(appeared || reduceMotion ? 1 : 0)
                .offset(y: appeared || reduceMotion ? 0 : 8)
                .motion(Motion.slow, value: appeared)
                .zIndex(10)

            // Lower-right tilted card: Mini Dark Live Spec-Check Card (+2.5deg).
            heroLiveCheckCard
                .frame(width: 266)
                .rotationEffect(.degrees(2.5))
                .offset(x: 78, y: 46)
                .opacity(appeared || reduceMotion ? 1 : 0)
                .offset(y: appeared || reduceMotion ? 0 : 8)
                .motion(Motion.slow, delay: Motion.staggerStep(count: 4), value: appeared)
                .zIndex(20)

            // Floating chip top-right: OpenAPI 3.1
            floatingChip(
                symbol: "doc.text.magnifyingglass",
                label: "OpenAPI 3.1",
                tint: theme.accent.base.color
            )
            .offset(x: 138, y: -90)
            .opacity(appeared || reduceMotion ? 1 : 0)
            .offset(y: appeared || reduceMotion ? 0 : 6)
            .motion(Motion.base, delay: Motion.staggerStep(count: 4) * 2, value: appeared)
            .zIndex(30)

            // Floating chip bottom-left: Offline 127.0.0.1
            floatingChip(
                symbol: "lock.shield",
                label: "Offline · 127.0.0.1",
                tint: Palette.ok.color
            )
            .offset(x: -130, y: 92)
            .opacity(appeared || reduceMotion ? 1 : 0)
            .offset(y: appeared || reduceMotion ? 0 : 6)
            .motion(Motion.base, delay: Motion.staggerStep(count: 4) * 3, value: appeared)
            .zIndex(30)
        }
        .frame(width: 440, height: 214)
        .onAppear {
            if reduceMotion {
                appeared = true
            } else {
                withMotion(Motion.slow) { appeared = true }
            }
        }
        .accessibilityHidden(true)
    }

    private func floatingChip(symbol: String, label: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(tint)
            Text(verbatim: label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.ink.color)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Palette.raised.color.opacity(colorScheme == .dark ? 0.92 : 0.96),
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(tint.opacity(0.28), lineWidth: 1)
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.42 : 0.10),
            radius: 10,
            y: 5
        )
    }

    private var heroRequestCard: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: 6) {
                MethodBadge(method: .GET, width: 28)
                TagBadge(text: "OPENAPI 3.1", tone: .accent)
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.accent.base.color)
                    Text(verbatim: "Validating")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.accent.base.color)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(theme.accent.soft.color, in: Capsule())
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "Get featured item")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.ink.color)
                Text(verbatim: "/items/featured")
                    .font(Typo.codeSmall)
                    .foregroundStyle(Palette.muted.color)
            }

            Divider().overlay(Palette.line.color.opacity(0.7))

            HStack {
                HStack(spacing: 5) {
                    Image(systemName: "bolt.horizontal.circle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(theme.accent.base.color)
                    Text(verbatim: "Item schema")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Palette.ink.color)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(theme.accent.soft.color.opacity(0.75), in: Capsule())

                Spacer(minLength: 0)

                Text(verbatim: "127.0.0.1")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Palette.faint.color)
            }
        }
        .padding(13)
        .background(
            Palette.raised.color.opacity(colorScheme == .dark ? 0.96 : 0.98),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Palette.line.color.opacity(colorScheme == .dark ? 0.9 : 0.85), lineWidth: 1)
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.55 : 0.14),
            radius: 18,
            y: 10
        )
    }

    private var heroLiveCheckCard: some View {
        let surface = Color(nsColor: NSColor(hex: 0x151517))
        let headerBg = Color(nsColor: NSColor(hex: 0x1C1C20))
        let okMint = Color(nsColor: NSColor(hex: 0x4ADE80))
        let badCoral = Color(nsColor: NSColor(hex: 0xF87171))

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "terminal")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.55))
                Text(verbatim: "spec check · live")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.78))
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(okMint)
                    Text(verbatim: "200 OK")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(okMint)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(headerBg)

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(verbatim: "✓")
                        .foregroundStyle(okMint)
                    Text(verbatim: "GET /items · Matches spec")
                        .foregroundStyle(Color.white.opacity(0.90))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Text(verbatim: "4ms")
                        .foregroundStyle(Color.white.opacity(0.45))
                }
                HStack(spacing: 6) {
                    Text(verbatim: "!")
                        .foregroundStyle(badCoral)
                    Text(verbatim: "price: expected number")
                        .foregroundStyle(Color.white.opacity(0.86))
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    Text(verbatim: "!")
                        .foregroundStyle(badCoral)
                    Text(verbatim: "inStock: required missing")
                        .foregroundStyle(badCoral.opacity(0.92))
                        .lineLimit(1)
                }
            }
            .font(.system(size: 10.5, design: .monospaced))
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
        }
        .background(surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.65 : 0.28),
            radius: 22,
            y: 12
        )
    }
}

/// Crisp 48-tick radial dial with two dashed inner rings, drawn on a Canvas.
private struct RadialTickDial: View {
    let color: Color

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let scale = min(size.width, size.height) / 280.0

            // Outer dashed ring (r = 128)
            var outer = Path()
            outer.addEllipse(in: CGRect(
                x: center.x - 128 * scale,
                y: center.y - 128 * scale,
                width: 256 * scale,
                height: 256 * scale
            ))
            context.stroke(
                outer,
                with: .color(color),
                style: StrokeStyle(lineWidth: 1, dash: [3, 6])
            )

            // Inner dashed ring (r = 102)
            var inner = Path()
            inner.addEllipse(in: CGRect(
                x: center.x - 102 * scale,
                y: center.y - 102 * scale,
                width: 204 * scale,
                height: 204 * scale
            ))
            context.stroke(
                inner,
                with: .color(color.opacity(0.45)),
                style: StrokeStyle(lineWidth: 1, dash: [1.5, 7.5])
            )

            // 48 radial tick marks (every 7.5 degrees; every 4th is major)
            for idx in 0..<48 {
                let isMajor = idx % 4 == 0
                let radians = Double(idx) * 7.5 * .pi / 180.0
                let outerR: CGFloat = (isMajor ? 124 : 120) * scale
                let innerR: CGFloat = 114 * scale
                let p1 = CGPoint(
                    x: center.x + CGFloat(cos(radians)) * innerR,
                    y: center.y + CGFloat(sin(radians)) * innerR
                )
                let p2 = CGPoint(
                    x: center.x + CGFloat(cos(radians)) * outerR,
                    y: center.y + CGFloat(sin(radians)) * outerR
                )
                var tick = Path()
                tick.move(to: p1)
                tick.addLine(to: p2)
                context.stroke(
                    tick,
                    with: .color(color.opacity(isMajor ? 0.78 : 0.38)),
                    style: StrokeStyle(lineWidth: isMajor ? 1.35 : 0.9, lineCap: .round)
                )
            }
        }
    }
}

// MARK: - Step 2: How It Works (3 Staggered Frosted Cards + Animated Flow Bar)

/// Three stacked overview cards that stagger in with 45ms spacing, featuring dashed circular icons,
/// a 3-segment leading-edge reveal bar, and a compact 5-block mismatch meter.
struct OnboardingHowItWorksCards: View {
    @Environment(Theme.self) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var revealed = false

    private let stepDelay = Motion.staggerStep(count: 3)

    var body: some View {
        VStack(spacing: Space.m) {
            // Card 1 — OpenAPI-First Collections
            howCard(index: 0) {
                HStack(alignment: .top, spacing: Space.m) {
                    dashedIcon(symbol: "folder.badge.gearshape", tint: Palette.warn.color)

                    VStack(alignment: .leading, spacing: Space.xs) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("OpenAPI-first collections")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Palette.ink.color)
                            Spacer(minLength: 0)
                            Text(verbatim: "collection.yaml")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(Palette.muted.color)
                        }

                        Text("Point at localhost or a local spec file. Collections stay readable YAML in Git.")
                            .font(Typo.callout)
                            .foregroundStyle(Palette.muted.color)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: Space.xs + 2) {
                            miniPill(symbol: "arrow.triangle.branch", label: "Git-tracked", tint: theme.accent.base.color)
                            miniPill(symbol: "doc.text", label: "openapi.json", tint: Palette.muted.color, mono: true)
                        }
                        .padding(.top, 2)
                    }
                }
            }

            // Card 2 — Live Spec Validation + 3-Segment Flow Bar
            howCard(index: 1) {
                HStack(alignment: .top, spacing: Space.m) {
                    dashedIcon(symbol: "checkmark.shield", tint: theme.accent.base.color)

                    VStack(alignment: .leading, spacing: Space.s) {
                        Text("Send → Validate every response")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Palette.ink.color)

                        HStack(spacing: Space.xs + 2) {
                            miniPill(symbol: "doc.badge.gearshape", label: "OpenAPI 3.1", tint: theme.accent.base.color)
                            miniPill(symbol: "arrow.down.doc", label: "Swagger 2.0", tint: Palette.muted.color)
                            miniPill(symbol: "square.and.arrow.down", label: "Postman / cURL", tint: Palette.muted.color)
                        }

                        // 3-segment leading-edge flow bar (meter, allowed per kn-motion section 4).
                        VStack(spacing: 6) {
                            GeometryReader { proxy in
                                let gap: CGFloat = 6
                                let usable = max(0, proxy.size.width - gap * 2)
                                HStack(spacing: gap) {
                                    flowSegment(
                                        width: usable * 0.28,
                                        color: Palette.muted.color.opacity(0.55),
                                        delay: Motion.fastDuration
                                    )
                                    flowSegment(
                                        width: usable * 0.42,
                                        color: theme.accent.base.color,
                                        delay: Motion.baseDuration
                                    )
                                    flowSegment(
                                        width: usable * 0.30,
                                        color: Palette.ok.color,
                                        delay: Motion.baseDuration + stepDelay
                                    )
                                }
                            }
                            .frame(height: 7)

                            HStack {
                                legendDot(color: Palette.muted.color.opacity(0.7), label: String(localized: "Request"))
                                Spacer()
                                legendDot(color: theme.accent.base.color, label: String(localized: "Validate"), tintText: true)
                                Spacer()
                                legendDot(color: Palette.ok.color, label: String(localized: "Catch drift"), tintText: true)
                            }
                        }
                    }
                }
            }

            // Card 3 — Copy for AI & Zero Cloud
            howCard(index: 2) {
                HStack(alignment: .top, spacing: Space.m) {
                    dashedIcon(symbol: "terminal", tint: Palette.ok.color)

                    VStack(alignment: .leading, spacing: Space.s) {
                        HStack(alignment: .center) {
                            Text("Copy for AI & zero cloud")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Palette.ink.color)
                            Spacer(minLength: 0)
                            StatusPill(
                                tone: .ok,
                                text: String(localized: "Zero telemetry"),
                                systemImage: "checkmark"
                            )
                            .scaleEffect(0.9, anchor: .trailing)
                        }

                        // Compact mismatch readout strip with 5-block visual meter.
                        HStack(spacing: Space.s) {
                            HStack(spacing: 6) {
                                Text(verbatim: "2 mismatches")
                                    .font(Typo.digits(11.5, weight: .semibold))
                                    .foregroundStyle(Palette.bad.color)
                                fiveBlockMeter
                                Text(verbatim: "·")
                                    .foregroundStyle(Palette.faint.color)
                                Text(verbatim: "Redacted Markdown")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(Palette.muted.color)
                            }
                            Spacer(minLength: 0)
                            HStack(spacing: 4) {
                                Image(systemName: "doc.on.clipboard")
                                    .font(.system(size: 10, weight: .medium))
                                Text("1-click copy")
                                    .font(.system(size: 10.5, weight: .medium))
                            }
                            .foregroundStyle(Palette.ink.color.opacity(0.85))
                        }
                        .padding(.horizontal, Space.m)
                        .padding(.vertical, Space.s)
                        .background(
                            Palette.codeBackground.color,
                            in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
                                .strokeBorder(Palette.line.color.opacity(0.7), lineWidth: 1)
                        )
                    }
                }
            }
        }
        .onAppear {
            if reduceMotion {
                revealed = true
            } else {
                withMotion(Motion.slow) { revealed = true }
            }
        }
    }

    private func howCard<Content: View>(index: Int, @ViewBuilder content: () -> Content) -> some View {
        let isShown = revealed || reduceMotion
        return content()
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Palette.raised.color.opacity(colorScheme == .dark ? 0.88 : 0.94),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Palette.line.color.opacity(0.8), lineWidth: 1)
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.34 : 0.06),
                radius: 12,
                y: 6
            )
            .opacity(isShown ? 1 : 0)
            .offset(y: isShown ? 0 : 10)
            .motion(Motion.slow, delay: Double(index) * stepDelay, value: revealed)
    }

    private func dashedIcon(symbol: String, tint: Color) -> some View {
        ZStack {
            Circle()
                .fill(tint.opacity(colorScheme == .dark ? 0.14 : 0.09))
            Circle()
                .strokeBorder(tint.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(tint)
        }
        .frame(width: 38, height: 38)
        .accessibilityHidden(true)
    }

    private func miniPill(symbol: String, label: String, tint: Color, mono: Bool = false) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(tint)
            Text(verbatim: label)
                .font(mono ? .system(size: 10.5, design: .monospaced) : .system(size: 10.5, weight: .medium))
                .foregroundStyle(Palette.ink.color.opacity(0.85))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Palette.window.color.opacity(0.8), in: Capsule())
        .overlay(Capsule().strokeBorder(Palette.line.color.opacity(0.75), lineWidth: 1))
    }

    private func flowSegment(width: CGFloat, color: Color, delay: Double) -> some View {
        Capsule()
            .fill(color)
            .frame(width: width, height: 7)
            .scaleEffect(x: (revealed || reduceMotion) ? 1 : 0.001, y: 1, anchor: .leading)
            .motion(Motion.travel, delay: delay, value: revealed)
    }

    private func legendDot(color: Color, label: String, tintText: Bool = false) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(tintText ? color : Palette.muted.color)
        }
    }

    private var fiveBlockMeter: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<5, id: \.self) { idx in
                let fill: Color = idx < 3
                    ? Palette.ok.color
                    : Palette.bad.color
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(fill)
                    .frame(width: 6, height: 6)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Step 4: Glowing Concentric Checkmark Emblem

/// Concentric completion emblem adapted from Knowns: outer breathing halo, mid ring, solid core,
/// and a stroked checkmark drawn in sequence inside the `Motion.celebrateDuration` budget.
struct OnboardingCompletionEmblem: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var popped = false
    @State private var checkDrawn = false
    @State private var breathing = false

    var body: some View {
        let emerald = Palette.ok.color
        let settled = popped || reduceMotion
        let strokeEnd: CGFloat = (checkDrawn || reduceMotion) ? 1 : 0
        let beat = Motion.staggerStep(count: 4)
        let checkInk: Color = colorScheme == .dark ? Palette.pane.color : Color.white

        ZStack {
            // Outer soft glow halo: wrapper handles entrance pop, inner circle handles gentle breathe
            // so each element keeps strictly one animation curve (kn-motion).
            ZStack {
                Circle()
                    .fill(emerald.opacity(colorScheme == .dark ? 0.22 : 0.18))
                    .frame(width: 84, height: 84)
                    .blur(radius: 2)
                    .scaleEffect(breathing && !reduceMotion ? 1.08 : 1.0)
                    .opacity(breathing && !reduceMotion ? 0.45 : 0.85)
                    .motion(Motion.haloBreathe, value: breathing)
            }
            .scaleEffect(settled ? 1 : 0.78)
            .opacity(settled ? 1 : 0)
            .motion(Motion.land, value: popped)

            // Middle concentric ring (1 beat offset).
            Circle()
                .fill(emerald.opacity(colorScheme == .dark ? 0.24 : 0.22))
                .overlay(Circle().strokeBorder(emerald.opacity(0.28), lineWidth: 1))
                .frame(width: 66, height: 66)
                .scaleEffect(settled ? 1 : 0.84)
                .opacity(settled ? 1 : 0)
                .motion(Motion.travel, delay: beat, value: popped)

            // Core solid circle + stroked checkmark (2 beats pop, base+beat stroke draw).
            ZStack {
                Circle()
                    .fill(emerald)
                    .frame(width: 48, height: 48)
                    .shadow(color: emerald.opacity(0.42), radius: 14, y: 6)

                OnboardingCheckmarkShape()
                    .trim(from: 0, to: strokeEnd)
                    .stroke(
                        checkInk,
                        style: StrokeStyle(lineWidth: 2.75, lineCap: .round, lineJoin: .round)
                    )
                    .frame(width: 22, height: 22)
                    .motion(Motion.slow, delay: Motion.baseDuration + beat, value: checkDrawn)
            }
            .scaleEffect(settled ? 1 : 0.88)
            .opacity(settled ? 1 : 0)
            .motion(Motion.land, delay: beat * 2, value: popped)
        }
        .frame(width: 88, height: 88)
        .onAppear {
            if reduceMotion {
                popped = true
                checkDrawn = true
                return
            }
            withMotion(Motion.land) { popped = true }
            withMotion(Motion.slow) { checkDrawn = true }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(Motion.celebrateDuration))
                guard !Task.isCancelled else { return }
                withMotion(Motion.haloBreathe) { breathing = true }
            }
        }
        .accessibilityHidden(true)
    }
}

private struct OnboardingCheckmarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.width * 0.22, y: rect.height * 0.52))
        path.addLine(to: CGPoint(x: rect.width * 0.42, y: rect.height * 0.72))
        path.addLine(to: CGPoint(x: rect.width * 0.78, y: rect.height * 0.32))
        return path
    }
}

// MARK: - Word-by-Word Focus-Pull Headline

/// Pulls the hero headline into sharp focus word by word (opacity + 3pt blur + 6pt rise),
/// finishing with an accent-tinted period. Renders immediately crisp under Reduce Motion.
struct OnboardingFocusPullHeadline: View {
    let words: [String]
    var trailingPeriod = true

    @Environment(Theme.self) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var appeared = false

    var body: some View {
        let step = Motion.staggerStep(count: max(words.count + 1, 1))
        let settled = appeared || reduceMotion

        HStack(spacing: 6) {
            ForEach(Array(words.enumerated()), id: \.offset) { index, word in
                let isLast = index == words.count - 1
                HStack(spacing: 0) {
                    Text(verbatim: word)
                        .foregroundStyle(Palette.ink.color)
                    if isLast && trailingPeriod {
                        Text(verbatim: ".")
                            .foregroundStyle(theme.accent.base.color)
                            .scaleEffect(settled ? 1 : 0.85)
                            .opacity(settled ? 1 : 0)
                            .motion(Motion.land, delay: Double(words.count) * step, value: appeared)
                    }
                }
                .opacity(settled ? 1 : 0)
                .blur(radius: settled ? 0 : 3)
                .offset(y: settled ? 0 : 6)
                .motion(Motion.slow, delay: Double(index) * step, value: appeared)
            }
        }
        .font(.system(size: 27, weight: .semibold))
        .tracking(-0.5)
        .onAppear {
            if reduceMotion {
                appeared = true
            } else {
                withMotion(Motion.slow) { appeared = true }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(words.joined(separator: " ") + (trailingPeriod ? "." : ""))
    }
}

// MARK: - Logo Dock Arc Flight & Arrival Optical Ring

/// Flies Specly's `AppMark` along a quadratic Bézier curve from its Hero perch straight into
/// the exact top-left chrome icon frame, scaling smoothly from `sourceFrame` to `targetFrame`.
struct OnboardingFlyingBrandMark: View {
    let sourceFrame: CGRect
    let targetFrame: CGRect
    #if compiler(>=6.2)
    var progress: CGFloat
    #else
    nonisolated(unsafe) var progress: CGFloat
    #endif

    var body: some View {
        let t = max(0, min(1, progress))
        let start = CGPoint(x: sourceFrame.midX, y: sourceFrame.midY)
        let end = CGPoint(x: targetFrame.midX, y: targetFrame.midY)
        // Subtle aerodynamic upper-left control point so the logo arcs gracefully into place.
        let control = CGPoint(
            x: start.x * 0.32 + end.x * 0.68,
            y: min(start.y, end.y) - 22
        )
        let inv = 1 - t
        let x = inv * inv * start.x + 2 * inv * t * control.x + t * t * end.x
        let y = inv * inv * start.y + 2 * inv * t * control.y + t * t * end.y
        let size = sourceFrame.width + (targetFrame.width - sourceFrame.width) * t

        AppMark(size: max(16, size))
            .position(x: x, y: y)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

#if compiler(>=6.2)
extension OnboardingFlyingBrandMark: @MainActor Animatable {
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
}
#else
extension OnboardingFlyingBrandMark: Animatable {
    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
}
#endif

/// Single crisp optical hairline ring expanding once around the top-left `AppMark` on dock.
struct OnboardingDockArrivalRing: View {
    let expanded: Bool

    @Environment(Theme.self) private var theme

    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(theme.accent.base.color, lineWidth: 1.25)
            .frame(width: 24, height: 24)
            .scaleEffect(expanded ? 1.95 : 0.90)
            .opacity(expanded ? 0 : 0.78)
            .motion(Motion.dockRing, value: expanded)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: - Completion Precision Alignment Brackets

/// Four crisp hairline corner brackets that frame the completion emblem for one beat when
/// launching out of onboarding into Specly (pure hairline vector, zero glow).
struct OnboardingPrecisionBrackets: Shape {
    func path(in rect: CGRect) -> Path {
        let leg = min(rect.width, rect.height) * 0.22
        var path = Path()

        // Top-left
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + leg))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + leg, y: rect.minY))

        // Top-right
        path.move(to: CGPoint(x: rect.maxX - leg, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + leg))

        // Bottom-right
        path.move(to: CGPoint(x: rect.maxX, y: rect.maxY - leg))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - leg, y: rect.maxY))

        // Bottom-left
        path.move(to: CGPoint(x: rect.minX + leg, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - leg))

        return path
    }
}
