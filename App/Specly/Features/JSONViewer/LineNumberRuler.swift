import AppKit

/// Line numbers for `JSONTextView`. Draws only visible lines, found by binary search on the
/// document's line starts, so cost does not grow with the body size.
final class LineNumberRuler: NSRulerView {
    private weak var jsonView: JSONTextView?
    private let font = Typo.nsDigits(size: 11)

    init(textView: JSONTextView) {
        self.jsonView = textView
        super.init(scrollView: textView.enclosingScrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 36
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var isFlipped: Bool { true }

    private static let markWidth: CGFloat = 12

    /// A click on a fold mark folds or unfolds that object or array.
    override func mouseDown(with event: NSEvent) {
        guard let textView = jsonView, let document = textView.document, let layoutManager = textView.layoutManager else { return }
        let point = convert(event.locationInWindow, from: nil)
        let inText = textView.convert(point, from: self)
        let y = inText.y - textView.textContainerOrigin.y
        let glyph = layoutManager.glyphIndex(for: NSPoint(x: 0, y: y), in: textView.textContainer ?? NSTextContainer())
        let charIndex = layoutManager.characterIndexForGlyph(at: glyph)
        let line = document.line(containing: charIndex)
        if textView.foldMark(line) != .none { textView.onToggleFold(line); needsDisplay = true }
    }

    /// Resizes for the digit count of the new document.
    func documentChanged() {
        // Folded and filtered views show the body's own numbers: size for the largest.
        let lines = jsonView?.document.map { ($0.sourceLines?.max() ?? $0.lineCount - 1) + 1 } ?? 1
        let digits = max(2, String(lines).count)
        let width = ("8" as NSString).size(withAttributes: [.font: font]).width
        // Room for the fold mark after the number.
        ruleThickness = ceil(CGFloat(digits) * width + 20 + Self.markWidth)
        needsDisplay = true
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView = jsonView, let document = textView.document,
              let layoutManager = textView.layoutManager else { return }

        // Stay inside the ruler: the scroll view sits in a SwiftUI layout that does not clip,
        // and a full-height separator otherwise ran up through the response status row.
        let area = visibleRect
        NSBezierPath(rect: area).setClip()
        Palette.codeBackground.nsColor.setFill()
        area.fill()
        Palette.line.nsColor.withAlphaComponent(0.6).setFill()
        NSRect(x: area.maxX - 1, y: area.minY, width: 1, height: area.height).fill()

        let visible = textView.visibleCharacterRange(padding: 0)
        let first = document.line(containing: visible.location)
        let last = document.line(containing: visible.location + visible.length)
        guard first <= last else { return }
        let origin = convert(NSPoint.zero, from: textView)
        let normal: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Palette.faint.nsColor]

        for line in first...last {
            let charIndex = Int(document.lineStarts[line])
            let fragmentY: CGFloat
            let fragmentHeight: CGFloat
            if charIndex < document.length {
                let glyph = layoutManager.glyphIndexForCharacter(at: charIndex)
                let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                fragmentY = fragment.minY
                fragmentHeight = fragment.height
            } else {
                let extra = layoutManager.extraLineFragmentRect
                fragmentY = extra.minY
                fragmentHeight = extra.height
            }
            let y = origin.y + textView.textContainerOrigin.y + fragmentY
            var attributes = normal
            if let note = document.annotations[line] {
                attributes[.foregroundColor] = (note.kind == .warning ? Palette.warn : Palette.bad).nsColor
                attributes[.font] = Typo.nsDigits(size: 11, weight: .semibold)
            }
            let label = NSAttributedString(string: "\(document.displayNumber(line))", attributes: attributes)
            let size = label.size()
            label.draw(at: NSPoint(x: ruleThickness - size.width - 10 - Self.markWidth, y: y + (fragmentHeight - size.height) / 2))
            let mark = textView.foldMark(line)
            if mark != .none {
                let symbol = NSImage(systemSymbolName: mark == .folded ? "chevron.right" : "chevron.down", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 8, weight: .semibold))
                let tint = mark == .folded ? Theme.shared.accent.base.nsColor : Palette.faint.nsColor
                if let symbol, let image = symbol.tinted(tint) {
                    let size = image.size
                    image.draw(in: NSRect(x: ruleThickness - Self.markWidth - 4 + (Self.markWidth - size.width) / 2,
                                          y: y + (fragmentHeight - size.height) / 2, width: size.width, height: size.height),
                               from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                }
            }
        }
    }
}

extension NSImage {
    /// A template symbol drawn in one colour.
    func tinted(_ color: NSColor) -> NSImage? {
        let image = NSImage(size: size, flipped: false) { rect in
            self.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        return image
    }
}
