import AppKit
import SwiftUI

/// A colour defined for the four appearances Specly supports: light, dark, and both with
/// Increase Contrast. The high-contrast values fall back to the normal ones when omitted.
struct AdaptiveColor: Sendable, Hashable {
    let light: UInt32
    let dark: UInt32
    let lightHighContrast: UInt32?
    let darkHighContrast: UInt32?
    /// Opacity in 0...1, applied to every appearance.
    let alpha: Double

    init(light: UInt32, dark: UInt32, lightHC: UInt32? = nil, darkHC: UInt32? = nil, alpha: Double = 1) {
        self.light = light
        self.dark = dark
        self.lightHighContrast = lightHC
        self.darkHighContrast = darkHC
        self.alpha = alpha
    }

    /// The hex value used for an appearance.
    func hex(for appearance: NSAppearance) -> UInt32 {
        let match = appearance.bestMatch(from: [
            .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
        ])
        switch match {
        case .darkAqua: return dark
        case .accessibilityHighContrastAqua: return lightHighContrast ?? light
        case .accessibilityHighContrastDarkAqua: return darkHighContrast ?? dark
        default: return light
        }
    }

    /// A dynamic `NSColor` that resolves at draw time, so it follows appearance changes.
    var nsColor: NSColor {
        let value = self
        return NSColor(name: nil) { appearance in
            NSColor(hex: value.hex(for: appearance), alpha: value.alpha)
        }
    }

    var color: Color { Color(nsColor: nsColor) }
}

extension NSColor {
    /// Creates an sRGB colour from `0xRRGGBB`.
    convenience init(hex: UInt32, alpha: Double = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: CGFloat(alpha)
        )
    }
}

/// The accent colours Specly can run with. Green ships to match the logo (owner, 2026-11-28);
/// indigo (the previous accent) and blue stay selectable for comparison.
enum AccentChoice: String, CaseIterable, Sendable {
    /// The shipping accent: the logo's bottle green, turned towards teal (OKLCH hue about 178)
    /// so it stays clearly apart from `Palette.ok` and the POST colour (hue about 130).
    case green
    /// Specly blue, from the HTML mock.
    case speclyBlue
    /// The previous accent: a deeper indigo that stays clear of the GET-method blue and of `ok` green.
    case indigo

    var title: String {
        switch self {
        case .green: String(localized: "Green")
        case .speclyBlue: String(localized: "Specly Blue")
        case .indigo: String(localized: "Indigo")
        }
    }

    var palette: AccentPalette {
        switch self {
        case .green:
            // Text in the accent and onAccent on it reach 7.3:1 or more in all four appearances
            // (logo/final/accent/check-result.txt).
            AccentPalette(
                base: AdaptiveColor(light: 0x135F52, dark: 0x5CCDB6, lightHC: 0x0B4A40, darkHC: 0x8FE3D0),
                soft: AdaptiveColor(light: 0xE0F1EC, dark: 0x14302B, lightHC: 0xCCE7DF, darkHC: 0x1A3E37),
                onAccent: AdaptiveColor(light: 0xFFFFFF, dark: 0x032019, lightHC: 0xFFFFFF, darkHC: 0x000000)
            )
        case .speclyBlue:
            AccentPalette(
                base: AdaptiveColor(light: 0x3A6FD8, dark: 0x7AA6F0, lightHC: 0x2553B5, darkHC: 0xA6C5F7),
                soft: AdaptiveColor(light: 0xE4ECFB, dark: 0x1D2B45, lightHC: 0xD3E0F8, darkHC: 0x243759),
                onAccent: AdaptiveColor(light: 0xFFFFFF, dark: 0x0E1A30, lightHC: 0xFFFFFF, darkHC: 0x000000)
            )
        case .indigo:
            AccentPalette(
                base: AdaptiveColor(light: 0x5B4BD6, dark: 0xA79CF5, lightHC: 0x4232B8, darkHC: 0xC4BCFA),
                soft: AdaptiveColor(light: 0xECE9FB, dark: 0x262140, lightHC: 0xDDD8F7, darkHC: 0x2F2852),
                onAccent: AdaptiveColor(light: 0xFFFFFF, dark: 0x16112E, lightHC: 0xFFFFFF, darkHC: 0x000000)
            )
        }
    }
}

/// Accent colour plus the soft tint and the text colour that sits on top of it.
struct AccentPalette: Sendable {
    let base: AdaptiveColor
    let soft: AdaptiveColor
    let onAccent: AdaptiveColor
}

/// The semantic colours: spec-check results, HTTP methods, JSON syntax and surfaces.
/// Every value adapts to light, dark and Increase Contrast.
enum Palette {
    // MARK: Semantic status

    // Light inks reach 4.5:1 on the focused sidebar selection (D5D2CB) and the soft tints,
    // 5.5:1 on the Increase Contrast selection; dark inks already clear it (round 3 contrast check).

    /// "Matches spec" and POST. A leaf green (OKLCH hue about 130) since the accent became the
    /// teal-leaning bottle green (hue about 178): status and accent must never be confused.
    /// Was 0x226437 / 0x5CC27E, the same hue as the logo field. Ink on okSoft 6.7:1 or more,
    /// on the focused sidebar row 5.0:1 or more (logo/final/accent/check-result.txt).
    static let ok = AdaptiveColor(light: 0x3A5E0E, dark: 0xA9D36A, lightHC: 0x2C4708, darkHC: 0xC6E79A)
    static let okSoft = AdaptiveColor(light: 0xEDF4DE, dark: 0x222B14, lightHC: 0xDCEBC2, darkHC: 0x2C3A18)
    static let warn = AdaptiveColor(light: 0x824D00, dark: 0xE7A43C, lightHC: 0x5E3800, darkHC: 0xF5C06E)
    static let warnSoft = AdaptiveColor(light: 0xFBEFD9, dark: 0x352812, lightHC: 0xF6E1B8, darkHC: 0x4A3818)
    static let bad = AdaptiveColor(light: 0xA2312A, dark: 0xF07067, lightHC: 0x77241F, darkHC: 0xFF9A92)
    static let badSoft = AdaptiveColor(light: 0xFBE4E1, dark: 0x3A1C1A, lightHC: 0xF6CFCA, darkHC: 0x522622)

    // MARK: HTTP methods

    static let methodGet = AdaptiveColor(light: 0x225B96, dark: 0x6FB0F2, lightHC: 0x18426C, darkHC: 0x9CCBFA)
    static let methodPost = ok
    static let methodPatch = warn
    static let methodPut = AdaptiveColor(light: 0x7040AB, dark: 0xB894E8, lightHC: 0x512E7B, darkHC: 0xD2B6F5)
    static let methodDelete = bad

    // MARK: JSON syntax

    static let jsonKey = AdaptiveColor(light: 0x7A3E9D, dark: 0xC79BF0, lightHC: 0x5E2580, darkHC: 0xDDBDFA)
    static let jsonString = AdaptiveColor(light: 0x2F6F3F, dark: 0x8FD19E, lightHC: 0x1D5229, darkHC: 0xB2E8BE)
    static let jsonNumber = AdaptiveColor(light: 0xB4520F, dark: 0xF0A45D, lightHC: 0x8D3C04, darkHC: 0xF8C28D)
    static let jsonLiteral = AdaptiveColor(light: 0x2F7FD0, dark: 0x6FB0F2, lightHC: 0x1A5FA8, darkHC: 0x9CCBFA)
    static let jsonPunctuation = AdaptiveColor(light: 0x6A6E75, dark: 0x9A9EA6, lightHC: 0x3D4046, darkHC: 0xC4C7CC)

    // MARK: Text

    static let ink = AdaptiveColor(light: 0x1D1F22, dark: 0xE9E8E4, lightHC: 0x000000, darkHC: 0xFFFFFF)
    static let muted = AdaptiveColor(light: 0x6A6E75, dark: 0x9A9EA6, lightHC: 0x3D4046, darkHC: 0xC4C7CC)
    static let faint = AdaptiveColor(light: 0x9A9DA3, dark: 0x6C7078, lightHC: 0x5C6067, darkHC: 0xA0A4AB)

    // MARK: Surfaces (used when glass is off or as the solid stand-in for it)

    static let window = AdaptiveColor(light: 0xFBFBFA, dark: 0x1C1D20, lightHC: 0xFFFFFF, darkHC: 0x000000)
    static let pane = AdaptiveColor(light: 0xFFFFFF, dark: 0x18191C, lightHC: 0xFFFFFF, darkHC: 0x0A0A0B)
    static let sidebar = AdaptiveColor(light: 0xEEEDE9, dark: 0x202226, lightHC: 0xE6E5E1, darkHC: 0x16171A)
    static let chrome = AdaptiveColor(light: 0xE9E8E4, dark: 0x24262A, lightHC: 0xDCDBD6, darkHC: 0x1A1B1E)
    static let codeBackground = AdaptiveColor(light: 0xF6F5F2, dark: 0x1F2024, lightHC: 0xFFFFFF, darkHC: 0x000000)
    static let raised = AdaptiveColor(light: 0xFFFFFF, dark: 0x26282C, lightHC: 0xFFFFFF, darkHC: 0x141517)
    static let line = AdaptiveColor(light: 0xDDDBD5, dark: 0x2C2E33, lightHC: 0x8E8C86, darkHC: 0x6A6C72)
    static let selection = AdaptiveColor(light: 0xE6E3DC, dark: 0x2A2C31, lightHC: 0xD3D0C8, darkHC: 0x3A3D44)
    /// The selected item of ``SpeclySegmented``: a step above the track (``selection``) in both
    /// appearances, so the choice reads at a glance in dark too.
    static let segmentSelected = AdaptiveColor(light: 0xFFFFFF, dark: 0x3A3D44, lightHC: 0xFFFFFF, darkHC: 0x4A4E57)
    /// The 1pt hairline around the selected segment in dark (light keeps its soft shadow instead).
    static let segmentSelectedLine = AdaptiveColor(light: 0xDDDBD5, dark: 0x4C5058, lightHC: 0x8E8C86, darkHC: 0x7A7E86)
    /// Selected sidebar row (owner decision 2, 2026-11-27): a neutral grey for every system
    /// accent, so method colours and result dots keep their meaning. A step stronger while the
    /// sidebar has keyboard focus. Text on it keeps its normal colours.
    static let sidebarSelection = AdaptiveColor(light: 0xE0DED8, dark: 0x2D2F35, lightHC: 0xCFCCC4, darkHC: 0x3A3D44)
    static let sidebarSelectionFocused = AdaptiveColor(light: 0xD5D2CB, dark: 0x383B42, lightHC: 0xC2BEB5, darkHC: 0x4A4E57)

    // MARK: Timeline phases

    static let phaseDNS = AdaptiveColor(light: 0x8AA4C8, dark: 0x7D96BA, lightHC: 0x56739C, darkHC: 0xA8BEDC)
    static let phaseConnect = AdaptiveColor(light: 0xB9A3D6, dark: 0xA28CC4, lightHC: 0x8467AD, darkHC: 0xC9B6E6)
    static let phaseTLS = AdaptiveColor(light: 0xD39BB4, dark: 0xC0849F, lightHC: 0xA9607F, darkHC: 0xE3B5C9)
    static let phaseSend = AdaptiveColor(light: 0x9CB8A4, dark: 0x86A28E, lightHC: 0x5F8569, darkHC: 0xB5D0BC)
}
