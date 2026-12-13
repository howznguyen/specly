import AppKit
import SwiftUI

/// Specly type scale. SF Pro for UI, SF Mono 13 for code, monospaced digits for numbers.
/// No bundled fonts.
enum Typo {
    // MARK: SwiftUI

    /// Window and sheet titles (16, the dialog title step of the ladder).
    static let title = Font.system(size: 16, weight: .semibold)
    /// The selected request's title above its URL (15, card title step).
    static let paneTitle = Font.system(size: 15, weight: .semibold)
    /// Section headings inside panes.
    static let heading = Font.system(size: 13, weight: .semibold)
    /// Default UI text.
    static let body = Font.system(size: 13)
    /// Secondary UI text and table cells.
    static let callout = Font.system(size: 12)
    /// Captions, hints, sidebar group headers.
    static let caption = Font.system(size: 11)
    static let captionStrong = Font.system(size: 11, weight: .semibold)
    /// Micro-badges such as NEW and PRO (10pt minimum per macOS HIG Footnote/Caption scale).
    static let badge = Font.system(size: 10, weight: .semibold)

    /// JSON, URLs, paths and code.
    static let code = Font.system(size: 13, design: .monospaced)
    static let codeSmall = Font.system(size: 12, design: .monospaced)
    static let method = Font.system(size: 10.5, weight: .semibold, design: .monospaced)

    /// Timings, sizes and counts: SF Pro with monospaced digits so columns do not jitter.
    static func digits(_ size: CGFloat = 12, weight: Font.Weight = .regular) -> Font {
        Font.system(size: size, weight: weight).monospacedDigit()
    }

    // MARK: AppKit

    static func nsCode(size: CGFloat = 13, weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: weight)
    }

    static func nsDigits(size: CGFloat = 11, weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

    static func nsUI(size: CGFloat = 11, weight: NSFont.Weight = .semibold) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: weight)
    }
}

/// Spacing scale on a 4 pt grid.
enum Space {
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
}

/// Corner radius scale. Concentric: an inner element uses the next step down.
enum Radius {
    /// Badges, method tags, dots with a frame.
    static let xs: CGFloat = 4
    /// Buttons, fields, segmented items, pills.
    static let s: CGFloat = 7
    /// Cards and strips inside a pane.
    static let m: CGFloat = 10
    /// Floating bars and popovers.
    static let l: CGFloat = 14
    /// Sheets and the welcome window.
    static let xl: CGFloat = 20
}
