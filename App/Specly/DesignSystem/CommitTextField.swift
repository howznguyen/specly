import AppKit
import SwiftUI

/// A plain one-line text field (optionally secure) that commits every change to its binding,
/// including a value set through accessibility (VoiceOver, automation tools). SwiftUI's
/// `TextField` shows such a value but never writes it back, so a send would miss it.
struct CommitTextField: NSViewRepresentable {
    @Binding var text: String
    var placeholder = ""
    var secure = false
    var font: NSFont = Typo.nsCode(size: 12)
    var accessibilityLabel: String?
    var textColor: NSColor = Palette.ink.nsColor
    /// Called when the field gains or loses keyboard focus (a box can draw the focus ring).
    var onFocus: (Bool) -> Void = { _ in }
    var onSubmit: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field: NSTextField = secure ? CommitSecureField() : CommitField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        // Not scrollable while shown, so a long value ends in an ellipsis (the field editor
        // still scrolls while typing); the tooltip has the whole value.
        field.cell?.isScrollable = false
        field.cell?.wraps = false
        field.cell?.truncatesLastVisibleLine = true
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        (field as? AXCommitting)?.onAccessibilitySet = { [weak coordinator = context.coordinator] value in
            coordinator?.commit(value)
        }
        (field as? AXCommitting)?.onFocus = { [weak coordinator = context.coordinator] in coordinator?.parent.onFocus(true) }
        return field
    }

    /// Takes the width it is offered (down to nothing), so a row in a narrow column shrinks the
    /// field instead of growing past the pane; its ideal width is the text's, up to 240pt.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView field: NSTextField, context: Context) -> CGSize? {
        let intrinsic = field.intrinsicContentSize
        let width = proposal.width ?? min(max(intrinsic.width, 40), 240)
        return CGSize(width: max(0, width.isFinite ? width : 240), height: intrinsic.height)
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        field.font = font
        field.textColor = textColor
        field.isEnabled = context.environment.isEnabled
        if field.stringValue != text, field.currentEditor() == nil || !context.coordinator.editing {
            field.stringValue = text
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder, attributes: [.font: font, .foregroundColor: Palette.faint.nsColor, .paragraphStyle: style])
        if let accessibilityLabel { field.setAccessibilityLabel(accessibilityLabel) }
        // Secure values never go into a tooltip.
        field.toolTip = secure || text.isEmpty ? nil : text
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CommitTextField
        var editing = false

        init(_ parent: CommitTextField) { self.parent = parent }

        func commit(_ value: String) {
            if parent.text != value { parent.text = value }
        }

        func controlTextDidBeginEditing(_ notification: Notification) { editing = true }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            commit(field.stringValue)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            editing = false
            parent.onFocus(false)
            guard let field = notification.object as? NSTextField else { return }
            commit(field.stringValue)
            if (notification.userInfo?["NSTextMovement"] as? Int) == NSTextMovement.return.rawValue { parent.onSubmit() }
        }
    }
}

extension EnvironmentValues {
    /// The label of the form row a field sits in; boxed fields use it as their accessibility label.
    @Entry var fieldLabel: String?
}

/// A field that reports values set through accessibility.
@MainActor
protocol AXCommitting: AnyObject {
    var onAccessibilitySet: ((String) -> Void)? { get set }
    var onFocus: (() -> Void)? { get set }
}

private final class CommitField: NSTextField, AXCommitting {
    var onAccessibilitySet: ((String) -> Void)?
    var onFocus: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus?() }
        return accepted
    }

    override func setAccessibilityValue(_ value: Any?) {
        super.setAccessibilityValue(value)
        onAccessibilitySet?((value as? String) ?? stringValue)
    }
}

private final class CommitSecureField: NSSecureTextField, AXCommitting {
    var onAccessibilitySet: ((String) -> Void)?
    var onFocus: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus?() }
        return accepted
    }

    override func setAccessibilityValue(_ value: Any?) {
        super.setAccessibilityValue(value)
        onAccessibilitySet?((value as? String) ?? stringValue)
    }
}

/// A `CommitTextField` drawn like `TemplateFieldBox`: code background, 1pt hairline, 24pt
/// high, with a 2pt accent ring while focused.
struct CommitFieldBox: View {
    @Binding var text: String
    var placeholder = ""
    var secure = false
    var accessibilityLabel: String?
    @State private var focused = false
    @SwiftUI.Environment(\.fieldLabel) private var rowLabel

    var body: some View {
        CommitTextField(text: $text, placeholder: placeholder, secure: secure, accessibilityLabel: accessibilityLabel ?? rowLabel,
                        onFocus: { focused = $0 })
            .padding(.horizontal, Space.s)
            .frame(height: 24)
            .background(Palette.codeBackground.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
                .strokeBorder(focused ? Theme.shared.accent.base.color : Palette.line.color, lineWidth: focused ? 2 : 1))
    }
}

extension View {
    /// Search and code fields: no Writing Tools affordance (a round badge) beside the field.
    @ViewBuilder
    func noWritingTools() -> some View {
        if #available(macOS 15.0, *) { writingToolsBehavior(.disabled) } else { self }
    }
}
