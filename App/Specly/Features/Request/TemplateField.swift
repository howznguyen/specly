import AppKit
import SwiftUI

/// What a `{{name}}` in an auth field stands for, for its colour and tooltip.
enum VariableInfo: Equatable {
    /// A plain value, the level it comes from (`Request`, `Account admin`) and the levels it overrides.
    case value(String, from: String = "", overrides: [String] = [])
    /// A secret: shown masked, never the value. `inMemory`: captured this session, not in the Keychain.
    case secret(from: String = "", overrides: [String] = [], inMemory: Bool = false)
    /// Filled while sending (`{{accessToken}}` after sign-in, `{{$timestamp}}`).
    case runtime(String)
    /// Not defined where requests run now; the text says where (`http://127.0.0.1:18092 as admin`).
    case undefined(String)

    var tooltip: String {
        switch self {
        case let .value(value, from, overrides):
            return [value.isEmpty ? String(localized: "Empty") : value, Self.origin(from, overrides)].filter { !$0.isEmpty }.joined(separator: "\n")
        case let .secret(from, overrides, inMemory):
            let note = inMemory ? String(localized: "(secret, captured this session)") : String(localized: "(secret, in the Keychain)")
            return ["••••••••  " + note, Self.origin(from, overrides)].filter { !$0.isEmpty }.joined(separator: "\n")
        case let .runtime(note): return note
        case let .undefined(scope): return String(localized: "Not defined in \(scope)")
        }
    }

    /// "From Request, overrides Category pets and Server".
    private static func origin(_ from: String, _ overrides: [String]) -> String {
        guard !from.isEmpty else { return "" }
        let list = ListFormatter.localizedString(byJoining: overrides)
        return overrides.isEmpty ? String(localized: "From \(from)") : String(localized: "From \(from), overrides \(list)")
    }
}

/// A key the table handles in a cell.
enum FieldCommand { case submit, tab, backtab, deleteOnEmpty }

/// A text field for auth templates. `{{variables}}` are highlighted (accent; warning tone when
/// not defined) and hovering one shows its resolved value, secrets masked. `json` adds JSON
/// colouring and makes it a multi-line editor that never wraps inside a word.
struct TemplateField: NSViewRepresentable {
    @Binding var text: String
    var placeholder = ""
    var json = false
    /// Several lines (the JSON login body, a request body); one line otherwise.
    var multiline: Bool?
    /// Highlight `{{variables}}` (auth templates); off for a request body sent as written.
    var variables = true
    var fontSize: CGFloat = 12
    var lookup: (String) -> VariableInfo
    var accessibilityLabel: String?
    /// Called when the field gains or loses keyboard focus (the box draws the focus ring).
    var onFocus: (Bool) -> Void = { _ in }
    /// Native completion candidates for the whole text typed so far (table names and values).
    var completions: ((String) -> [String])?
    /// Return, Tab, Shift-Tab and Delete on an empty field, for tables; return true when handled.
    var onCommand: ((FieldCommand) -> Bool)?
    /// Text pasted into the field; return true when it was taken (bulk paste into table rows).
    var onPaste: ((String) -> Bool)?
    /// Bump to move keyboard focus into this field.
    var focusTicket = 0
    /// One line: end in an ellipsis while not editing (table cells), instead of clipping.
    var truncatesWhenIdle = false
    var textColor: NSColor = Palette.ink.nsColor
    /// Selectable but not editable, drawn at full strength (read-only tables).
    var readOnly = false
    /// Bump to replace the text with `formatter(text)` as one undo step (Format).
    var formatTicket = 0
    var formatter: ((String) -> String)?
    /// ⇧⌘F while the field has focus.
    var onFormatShortcut: (() -> Void)?
    /// Zero-based line drawn with the error tone (an invalid JSON body).
    var errorLine: Int?
    @SwiftUI.Environment(\.isEnabled) private var isEnabled

    private var isMultiline: Bool { multiline ?? json }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = isMultiline
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        let view = TemplateTextView()
        view.delegate = context.coordinator
        view.owner = context.coordinator
        view.isRichText = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        // Code, not prose: no predicted words appended to names, URLs, JSON or JSONPath.
        view.isAutomaticTextCompletionEnabled = false
        if #available(macOS 14.0, *) { view.inlinePredictionType = .no }
        // No Writing Tools on code: its affordance (a round badge) otherwise appears beside an
        // editable field on a timer, even when nothing has focus.
        if #available(macOS 15.0, *) { view.writingToolsBehavior = .none }
        view.font = Typo.nsCode(size: fontSize)
        view.textContainerInset = NSSize(width: 4, height: isMultiline ? 5 : 4)
        view.singleLine = !isMultiline
        view.onPasteText = { [weak coordinator = context.coordinator] text in coordinator?.parent.onPaste?(text) ?? false }
        view.completionSource = { [weak coordinator = context.coordinator] text in coordinator?.parent.completions?(text) ?? [] }
        view.onAccessibilitySet = { [weak coordinator = context.coordinator, weak view] in
            guard let coordinator, let view else { return }
            coordinator.parent.text = view.string
            coordinator.restyle(view)
        }
        if isMultiline {
            // Wrap only at spaces and punctuation the layout allows; JSON from the spec is
            // pretty-printed one member per line, so a template is never split mid-word.
            view.isHorizontallyResizable = false
            view.textContainer?.widthTracksTextView = true
            view.textContainer?.lineBreakMode = .byWordWrapping
        } else {
            view.isHorizontallyResizable = true
            view.textContainer?.widthTracksTextView = false
            view.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            view.textContainer?.lineBreakMode = .byClipping
        }
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        scroll.documentView = view
        view.string = text
        context.coordinator.restyle(view)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? TemplateTextView else { return }
        view.placeholder = placeholder
        let coordinator = context.coordinator
        view.onFocus = { [weak coordinator, weak view] focused in
            guard let coordinator, let view else { return }
            coordinator.parent.onFocus(focused)
            coordinator.setIdleTruncation(view, idle: !focused)
        }
        view.onFormatShortcut = onFormatShortcut
        if formatTicket != context.coordinator.lastFormatTicket {
            context.coordinator.lastFormatTicket = formatTicket
            if formatTicket > 0, let formatter {
                let formatted = formatter(view.string)
                if formatted != view.string {
                    // insertText with a replacement range is one undo step, like typing.
                    let full = NSRange(location: 0, length: (view.string as NSString).length)
                    if view.shouldChangeText(in: full, replacementString: formatted) {
                        view.textStorage?.replaceCharacters(in: full, with: formatted)
                        view.didChangeText()
                    }
                }
            }
        }
        if focusTicket != context.coordinator.lastTicket {
            context.coordinator.lastTicket = focusTicket
            if focusTicket > 0 {
                DispatchQueue.main.async { [weak view] in
                    guard let view, let window = view.window else { return }
                    view.focusGranted = true
                    window.makeFirstResponder(view)
                    view.focusGranted = false
                    view.selectedRange = NSRange(location: (view.string as NSString).length, length: 0)
                }
            }
        }
        view.isEditable = isEnabled && !readOnly
        view.isSelectable = true
        if let accessibilityLabel { view.setAccessibilityLabel(accessibilityLabel) }
        if view.string != text {
            view.string = text
        }
        // An idle cell's text view spans the cell, so its text starts at the leading edge.
        if truncatesWhenIdle, !isMultiline, !view.isHorizontallyResizable, view.frame.width != scroll.contentSize.width {
            view.frame.size.width = scroll.contentSize.width
        }
        if !context.coordinator.idleConfigured, truncatesWhenIdle, !isMultiline {
            context.coordinator.idleConfigured = true
            context.coordinator.setIdleTruncation(view, idle: view.window?.firstResponder !== view)
        }
        context.coordinator.restyle(view)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: TemplateField
        var lastTicket = 0
        var lastFormatTicket = 0
        var idleConfigured = false
        private var lastLength = 0
        private var completing = false
        private var idle = false

        init(_ parent: TemplateField) {
            self.parent = parent
            // A field made fresh (a request opened, a tab switched) never acts on a ticket from
            // before it existed: only a ticket bumped while it is on screen moves focus.
            self.lastTicket = parent.focusTicket
            self.lastFormatTicket = parent.formatTicket
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? TemplateTextView else { return }
            view.changedByDelegate = true
            parent.text = view.string
            restyle(view)
            // Native completion while typing forward (not while deleting or completing).
            let length = (view.string as NSString).length
            defer { lastLength = length }
            guard !completing, length > lastLength, parent.completions != nil, view.hasMarkedText() == false else { return }
            guard !(parent.completions?(view.string).isEmpty ?? true) else { return }
            completing = true
            view.complete(nil)
            completing = false
        }

        /// A single-line cell ends in an ellipsis while idle; while editing it scrolls sideways.
        func setIdleTruncation(_ view: TemplateTextView, idle: Bool) {
            guard parent.truncatesWhenIdle, view.singleLine else { return }
            self.idle = idle
            if idle {
                view.isHorizontallyResizable = false
                view.textContainer?.widthTracksTextView = true
                view.textContainer?.lineBreakMode = .byTruncatingTail
                view.frame.size.width = view.enclosingScrollView?.contentSize.width ?? view.frame.width
                view.scroll(.zero)
            } else {
                view.textContainer?.widthTracksTextView = false
                view.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
                view.textContainer?.lineBreakMode = .byClipping
                view.isHorizontallyResizable = true
            }
            restyle(view)
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if let onCommand = parent.onCommand {
                let empty = textView.string.isEmpty
                switch selector {
                case #selector(NSResponder.insertNewline(_:)): if onCommand(.submit) { return true }
                case #selector(NSResponder.insertTab(_:)): if onCommand(.tab) { return true }
                case #selector(NSResponder.insertBacktab(_:)): if onCommand(.backtab) { return true }
                case #selector(NSResponder.deleteBackward(_:)) where empty: if onCommand(.deleteOnEmpty) { return true }
                default: break
                }
            }
            // One line: Return and Tab leave the field instead of inserting.
            guard (textView as? TemplateTextView)?.singleLine == true else { return false }
            if selector == #selector(NSResponder.insertNewline(_:)) || selector == #selector(NSResponder.insertTab(_:)) {
                textView.window?.selectNextKeyView(nil)
                return true
            }
            return false
        }

        /// Colours the text: JSON tokens, then `{{variables}}` on top.
        func restyle(_ view: TemplateTextView) {
            guard let storage = view.textStorage else { return }
            let text = view.string as NSString
            let full = NSRange(location: 0, length: text.length)
            let font = Typo.nsCode(size: parent.fontSize)
            let dim = parent.isEnabled ? 1.0 : 0.55
            storage.beginEditing()
            var base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: parent.textColor.withAlphaComponent(dim)]
            if idle {
                let style = NSMutableParagraphStyle()
                style.lineBreakMode = .byTruncatingTail
                base[.paragraphStyle] = style
            }
            storage.setAttributes(base, range: full)
            if parent.json { Self.colourJSON(storage, text: text, dim: dim) }
            if let line = parent.errorLine {
                // The error's line, in the error tone.
                var start = 0
                var current = 0
                while current < line, start < text.length {
                    let next = text.range(of: "\n", range: NSRange(location: start, length: text.length - start))
                    guard next.location != NSNotFound else { break }
                    start = next.location + 1
                    current += 1
                }
                if current == line {
                    let lineRange = text.lineRange(for: NSRange(location: min(start, text.length), length: 0))
                    storage.addAttribute(.backgroundColor, value: Palette.badSoft.nsColor, range: lineRange)
                }
            }
            var tokens: [(NSRange, VariableInfo)] = []
            for range in parent.variables ? Self.variableRanges(text) : [] {
                let name = text.substring(with: NSRange(location: range.location + 2, length: range.length - 4)).trimmingCharacters(in: .whitespaces)
                let info = parent.lookup(name)
                let undefined: Bool
                if case .undefined = info { undefined = true } else { undefined = false }
                // Unresolved variables are red chips (Tone.bad); resolved ones use the accent. The chip itself is
                // drawn as a rounded rect behind the text (TemplateTextView.drawBackground), not a square highlight.
                let ink = undefined ? Palette.bad.nsColor : Theme.shared.accent.base.nsColor
                storage.addAttributes([.foregroundColor: ink.withAlphaComponent(dim)], range: range)
                tokens.append((range, info))
            }
            storage.endEditing()
            view.typingAttributes = [.font: font, .foregroundColor: parent.textColor]
            view.toolTip = parent.truncatesWhenIdle && !text.contains("{{") && text.length > 0 ? view.string : nil
            view.tokens = tokens
            view.needsDisplay = true
        }

        static func variableRanges(_ text: NSString) -> [NSRange] {
            guard let regex = try? NSRegularExpression(pattern: #"\{\{[^{}\s]+\}\}"#) else { return [] }
            return regex.matches(in: text as String, range: NSRange(location: 0, length: text.length)).map(\.range)
        }

        private static func colourJSON(_ storage: NSTextStorage, text: NSString, dim: CGFloat) {
            func paint(_ pattern: String, _ color: NSColor, group: Int = 0) {
                guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
                for match in regex.matches(in: text as String, range: NSRange(location: 0, length: text.length)) {
                    storage.addAttribute(.foregroundColor, value: color.withAlphaComponent(dim), range: match.range(at: group))
                }
            }
            paint(#"[{}\[\],:]"#, Palette.jsonPunctuation.nsColor)
            paint(#"-?\b\d+(\.\d+)?([eE][+-]?\d+)?\b"#, Palette.jsonNumber.nsColor)
            paint(#"\b(true|false|null)\b"#, Palette.jsonLiteral.nsColor)
            paint(#""(?:[^"\\]|\\.)*""#, Palette.jsonString.nsColor)
            paint(#"("(?:[^"\\]|\\.)*")\s*:"#, Palette.jsonKey.nsColor, group: 1)
        }
    }
}

/// The text view behind `TemplateField`: a placeholder, one line or many, and a tooltip per
/// `{{variable}}` with what it resolves to.
final class TemplateTextView: NSTextView, NSViewToolTipOwner {
    weak var owner: TemplateField.Coordinator?
    var placeholder = "" { didSet { if placeholder != oldValue { needsDisplay = true } } }
    var singleLine = true
    var tokens: [(NSRange, VariableInfo)] = [] { didSet { updateToolTips() } }
    var onFocus: (Bool) -> Void = { _ in }
    /// A value set through accessibility replaces the text without the delegate hearing of it.
    var onAccessibilitySet: (() -> Void)?
    var onPasteText: ((String) -> Bool)?
    var onFormatShortcut: (() -> Void)?

    /// View ▸ Format JSON Body (⇧⌘F): only a JSON body editor answers it.
    @objc func formatJSONBody(_ sender: Any?) { onFormatShortcut?() }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(formatJSONBody(_:)) { return onFormatShortcut != nil }
        return super.validateMenuItem(item)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let onFormatShortcut, window?.firstResponder === self,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.command, .shift],
           event.charactersIgnoringModifiers?.lowercased() == "f" {
            onFormatShortcut()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
    var completionSource: ((String) -> [String])?

    override func paste(_ sender: Any?) {
        if let text = NSPasteboard.general.string(forType: .string), onPasteText?(text) == true { return }
        super.paste(sender)
    }

    /// Completion works on the whole cell, not the word under the caret (`Content-Type`, `{{baseUrl}}/x`).
    override var rangeForUserCompletion: NSRange { NSRange(location: 0, length: (string as NSString).length) }

    override func completions(forPartialWordRange charRange: NSRange, indexOfSelectedItem index: UnsafeMutablePointer<Int>) -> [String]? {
        guard let source = completionSource else { return super.completions(forPartialWordRange: charRange, indexOfSelectedItem: index) }
        let typed = (string as NSString).substring(with: charRange)
        let items = source(typed)
        index.pointee = -1
        return items.isEmpty ? nil : items
    }

    /// Set by the delegate's text change; an AX value that already went through it is not committed twice.
    var changedByDelegate = false

    override func setAccessibilityValue(_ value: Any?) {
        changedByDelegate = false
        super.setAccessibilityValue(value)
        if !changedByDelegate { onAccessibilitySet?() }
    }

    /// Set around a focus move the app asks for on the user's behalf (⌘L, a new table row).
    var focusGranted = false

    /// Focus only on the user's say: a click on this field, Tab or Shift-Tab, VoiceOver, or a
    /// granted move. AppKit and SwiftUI otherwise hand focus to the first field they find when a
    /// window opens or a request or tab changes, and the input method's badge then sits beside it.
    private var userAskedForFocus: Bool {
        if focusGranted { return true }
        guard let event = NSApp.currentEvent, event.window === window else { return false }
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            return visibleRect.contains(convert(event.locationInWindow, from: nil))
        case .keyDown:
            return event.keyCode == 48  // Tab, with or without Shift
        default:
            return false
        }
    }

    override func setAccessibilityFocused(_ focused: Bool) {
        focusGranted = focused
        super.setAccessibilityFocused(focused)
        focusGranted = false
    }

    override func becomeFirstResponder() -> Bool {
        guard userAskedForFocus else { return false }
        let accepted = super.becomeFirstResponder()
        if accepted {
            onFocus(true)
            // The indicator and its effects view are attached a little after focus, sometimes outside
            // this view's subtree: quiet them now, on the next turn and once more shortly after.
            quietInsertionIndicator()
            DispatchQueue.main.async { [weak self] in self?.quietInsertionIndicator() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.quietInsertionIndicator() }
        }
        return accepted
    }

    /// Leaving the window while focused (a tab switch removes the table) would leave the badge
    /// floating where the cell was: give up focus first.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, let window, window.firstResponder === self {
            window.makeFirstResponder(nil)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    /// macOS 14+: the insertion indicator's effects view (the input-source and dictation badge)
    /// sat beside these small cells as a stray round button and stayed after focus moved on.
    /// The caret itself is unchanged.
    private func quietInsertionIndicator() {
        guard #available(macOS 14.0, *) else { return }
        var stack: [NSView] = [self]
        if let clip = superview { stack.append(clip) }
        // The effects view can sit higher up; every indicator in this window belongs to these cells.
        if let content = window?.contentView { stack.append(content.superview ?? content) }
        while let view = stack.popLast() {
            if let indicator = view as? NSTextInsertionIndicator {
                indicator.automaticModeOptions = []
                indicator.effectsViewInserter = { _ in }
            }
            stack.append(contentsOf: view.subviews)
        }
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { onFocus(false) }
        return accepted
    }

    override var acceptsFirstResponder: Bool { isEditable || isSelectable }

    /// Token chips: `Radius.xs` rounded rects behind each `{{variable}}`, `Palette.badSoft` when it does not resolve.
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let layoutManager, let textContainer, !tokens.isEmpty else { return }
        for (range, info) in tokens {
            let undefined: Bool
            if case .undefined = info { undefined = true } else { undefined = false }
            let fill = undefined ? Palette.badSoft.nsColor : Theme.shared.accent.soft.nsColor
            let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                                  in: textContainer) { box, _ in
                var chip = box.offsetBy(dx: self.textContainerOrigin.x, dy: self.textContainerOrigin.y).insetBy(dx: -2, dy: 0)
                chip.size.height = max(chip.size.height, 14)
                fill.setFill()
                NSBezierPath(roundedRect: chip, xRadius: Radius.xs, yRadius: Radius.xs).fill()
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let origin = NSPoint(x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0), y: textContainerInset.height)
        (placeholder as NSString).draw(at: origin, withAttributes: [.font: font ?? Typo.nsCode(size: 12), .foregroundColor: Palette.faint.nsColor])
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateToolTips()
    }

    // MARK: Set {{name}}… on a red chip

    /// The rectangle a token's text takes, in view coordinates.
    private func rect(of range: NSRange) -> NSRect? {
        guard let layoutManager, let textContainer else { return nil }
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
        rect.origin.x += textContainerOrigin.x
        rect.origin.y += textContainerOrigin.y
        return rect
    }

    /// The unset `{{name}}` under a point, and its chip's rectangle.
    private func unsetVariable(at point: NSPoint) -> (name: String, rect: NSRect)? {
        for (range, info) in tokens {
            guard case .undefined = info, let rect = rect(of: range), rect.insetBy(dx: -2, dy: -2).contains(point) else { continue }
            let name = (string as NSString).substring(with: NSRange(location: range.location + 2, length: range.length - 4))
                .trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !name.hasPrefix("$") else { return nil }
            return (name, rect)
        }
        return nil
    }

    private func setVariableItem(_ name: String) -> NSMenuItem {
        // Nil target: the window controller answers through the responder chain.
        let item = NSMenuItem(title: String(localized: "Set {{\(name)}}…"), action: #selector(MainWindowController.showVariables(_:)), keyEquivalent: "")
        item.representedObject = name
        return item
    }

    /// A first click on a red chip offers to set the variable (a click while editing just moves the caret).
    override func mouseDown(with event: NSEvent) {
        let wasEditing = window?.firstResponder === self
        super.mouseDown(with: event)
        guard !wasEditing, event.clickCount == 1, selectedRange().length == 0,
              let (name, rect) = unsetVariable(at: convert(event.locationInWindow, from: nil)) else { return }
        let menu = NSMenu()
        menu.addItem(setVariableItem(name))
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: isFlipped ? rect.maxY + 2 : rect.minY - 2), in: self)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        if let (name, _) = unsetVariable(at: convert(event.locationInWindow, from: nil)), let menu {
            menu.insertItem(.separator(), at: 0)
            menu.insertItem(setVariableItem(name), at: 0)
        }
        return menu
    }

    private func updateToolTips() {
        removeAllToolTips()
        guard let layoutManager, let textContainer else { return }
        for (index, token) in tokens.enumerated() {
            let glyphs = layoutManager.glyphRange(forCharacterRange: token.0, actualCharacterRange: nil)
            var rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
            rect.origin.x += textContainerOrigin.x
            rect.origin.y += textContainerOrigin.y
            addToolTip(rect, owner: self, userData: UnsafeMutableRawPointer(bitPattern: index + 1))
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        let index = Int(bitPattern: data) - 1
        guard tokens.indices.contains(index) else { return "" }
        return tokens[index].1.tooltip
    }
}

/// A `TemplateField` drawn like the app's other fields: code background, 1pt hairline.
/// 24pt high on one line (the small control height), with a 2pt accent ring while focused.
struct TemplateFieldBox: View {
    @Binding var text: String
    var placeholder = ""
    var json = false
    var lookup: (String) -> VariableInfo
    var accessibilityLabel: String?
    @State private var focused = false
    @SwiftUI.Environment(\.fieldLabel) private var rowLabel

    var body: some View {
        TemplateField(text: $text, placeholder: placeholder, json: json, lookup: lookup, accessibilityLabel: accessibilityLabel ?? rowLabel,
                      onFocus: { focused = $0 })
            .frame(height: json ? 92 : 24)
            .background(Palette.codeBackground.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
                .strokeBorder(focused ? Theme.shared.accent.base.color : Palette.line.color, lineWidth: focused ? 2 : 1))
    }
}
