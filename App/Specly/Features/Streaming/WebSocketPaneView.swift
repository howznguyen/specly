import AppKit
import SpeclyCore
import SpeclyHTTP
import SwiftUI

/// Dedicated WebSocket (`ws://` / `wss://`) workbench pane.
///
/// Includes URL bar, Connect/Disconnect button, connection status badge, bidirectional message log
/// with sent vs received visual distinction and pretty JSON preview, and a bottom message composer
/// (`Text` / `JSON` + `Cmd+Return` shortcut).
struct WebSocketPaneView: View {
    enum DirectionFilter: String, CaseIterable, Hashable {
        case all
        case received
        case sent
    }

    enum ComposerFormat: String, CaseIterable, Hashable {
        case text
        case json
    }

    @Bindable var session: WebSocketSession
    var onExitWebSocket: (() -> Void)? = nil

    @SwiftUI.Environment(Theme.self) private var theme
    @SwiftUI.Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var directionFilter: DirectionFilter = .all
    @State private var searchText = ""
    @State private var expandedIDs: Set<UUID> = []
    @State private var composerFormat: ComposerFormat = .json
    @State private var draftMessage = ""
    @State private var toasts = StateToastCenter()

    private static let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private var filteredMessages: [WebSocketMessage] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return session.messages.filter { msg in
            switch directionFilter {
            case .all: break
            case .received: if msg.direction != .received { return false }
            case .sent: if msg.direction != .sent { return false }
            }
            guard !query.isEmpty else { return true }
            if msg.type.rawValue.lowercased().contains(query) { return true }
            if let text = msg.text?.lowercased(), text.contains(query) { return true }
            return false
        }
    }

    private var isSecureScheme: Bool {
        session.url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("wss://")
    }

    private var canSendMessage: Bool {
        session.status == .connected && !draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            connectionBar
            filterBar
            Divider().overlay(Palette.line.color)

            if case let .failed(message) = session.status {
                errorBanner(message)
                Divider().overlay(Palette.line.color)
            }

            messageLog
            Divider().overlay(Palette.line.color)
            composer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.pane.color)
        .overlay(alignment: .bottomTrailing) {
            StateToastStack(center: toasts)
        }
    }

    // MARK: Connection bar

    private var connectionBar: some View {
        HStack(spacing: Space.s) {
            TagBadge(text: isSecureScheme ? "WSS" : "WS", tone: isSecureScheme ? .ok : .accent)
                .fixedSize()

            TextField(String(localized: "ws://localhost:8080/ws"), text: $session.url)
                .textFieldStyle(.plain)
                .font(Typo.code)
                .foregroundStyle(Palette.ink.color)
                .disabled(session.status.isConnected || session.status.isConnecting)
                .onSubmit {
                    if !session.status.isConnected && !session.status.isConnecting {
                        session.connect()
                    }
                }
                .padding(.horizontal, Space.s)
                .frame(height: 28)
                .background(Palette.codeBackground.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.s, style: .continuous).strokeBorder(Palette.line.color))

            StatusPill(tone: statusTone, text: statusTitle, showsDot: true)
                .fixedSize()

            if session.status.isConnected {
                Button {
                    session.sendPing()
                } label: {
                    Text("Ping")
                }
                .buttonStyle(.specly(.secondary, size: .small))
                .fixedSize(horizontal: true, vertical: false)
                .help(String(localized: "Send a WebSocket ping frame"))

                Button {
                    session.disconnect()
                } label: {
                    HStack(spacing: Space.xs) {
                        Image(systemName: "bolt.slash.fill").font(.system(size: 10))
                        Text("Disconnect")
                    }
                }
                .buttonStyle(.specly(.destructive, size: .small))
                .fixedSize(horizontal: true, vertical: false)
            } else if session.status.isConnecting {
                Button {
                    session.disconnect()
                } label: {
                    HStack(spacing: Space.xs) {
                        ProgressView().controlSize(.mini)
                        Text("Cancel")
                    }
                }
                .buttonStyle(.specly(.secondary, size: .small))
                .fixedSize(horizontal: true, vertical: false)
            } else {
                Button {
                    session.connect()
                } label: {
                    HStack(spacing: Space.xs) {
                        Image(systemName: "bolt.fill").font(.system(size: 10))
                        Text("Connect")
                    }
                }
                .buttonStyle(.specly(.primary, size: .small))
                .fixedSize(horizontal: true, vertical: false)
                .disabled(session.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let onExitWebSocket {
                Button(String(localized: "HTTP")) {
                    onExitWebSocket()
                }
                .buttonStyle(.specly(.ghost, size: .small))
                .fixedSize(horizontal: true, vertical: false)
                .help(String(localized: "Return to HTTP response view"))
            }
        }
        .padding(.horizontal, Space.m)
        .padding(.top, Space.m)
        .padding(.bottom, Space.s)
    }

    private var filterBar: some View {
        HStack(spacing: Space.s) {
            SpeclySegmented(
                selection: $directionFilter,
                items: [
                    .init(value: .all, title: String(localized: "All"), count: session.messages.isEmpty ? nil : session.messages.count),
                    .init(value: .received, title: String(localized: "Received")),
                    .init(value: .sent, title: String(localized: "Sent")),
                ],
                compact: true
            )
            .fixedSize()

            HStack(spacing: Space.xs) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.faint.color)
                    .accessibilityHidden(true)
                TextField(String(localized: "Filter messages…"), text: $searchText)
                    .textFieldStyle(.plain)
                    .font(Typo.callout)
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.faint.color)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, Space.s)
            .frame(height: 24)
            .background(Palette.codeBackground.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.s, style: .continuous).strokeBorder(Palette.line.color))
            .frame(maxWidth: 220)

            Spacer(minLength: 0)

            if let handshake = session.handshake {
                HStack(spacing: Space.xs) {
                    Text(verbatim: "\(handshake.status) · \(TimelinePhase.format(handshake.elapsedMs))")
                        .font(Typo.digits(11))
                        .foregroundStyle(Palette.muted.color)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    if let proto = handshake.subprotocol, !proto.isEmpty {
                        TagBadge(text: proto, tone: .neutral)
                            .fixedSize()
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }

            Button(String(localized: "Clear")) {
                expandedIDs.removeAll()
                session.clearMessages()
            }
            .buttonStyle(.specly(.secondary, size: .small))
            .fixedSize(horizontal: true, vertical: false)
            .disabled(session.messages.isEmpty)
        }
        .padding(.horizontal, Space.m)
        .padding(.bottom, Space.s)
    }

    // MARK: Message log

    private var messageLog: some View {
        Group {
            if filteredMessages.isEmpty {
                VStack(spacing: Space.m) {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(Palette.faint.color)
                        .accessibilityHidden(true)
                    Text(session.status.isConnected
                         ? String(localized: "Connected — send a message below or wait for server frames")
                         : String(localized: "Connect to a ws:// or wss:// endpoint to inspect live frames"))
                        .font(Typo.callout)
                        .foregroundStyle(Palette.muted.color)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(Space.l)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: Space.xs) {
                            ForEach(filteredMessages) { message in
                                messageRow(message)
                                    .id(message.id)
                            }
                        }
                        .padding(Space.m)
                    }
                    .onChange(of: session.messages.last?.id) { _, lastID in
                        guard let lastID else { return }
                        if reduceMotion {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        } else {
                            withMotion(Motion.fast) {
                                proxy.scrollTo(lastID, anchor: .bottom)
                            }
                        }
                    }
                }
            }
        }
    }

    private func messageRow(_ message: WebSocketMessage) -> some View {
        let expanded = expandedIDs.contains(message.id)
        let isSent = message.direction == .sent
        let isJSON = message.type == .text && message.text.map { JSONText.isValidJSON($0.trimmingCharacters(in: .whitespacesAndNewlines)) } == true
        let directionColor = isSent ? theme.accent.base.color : Palette.ok.color
        let directionBg = isSent ? theme.accent.soft.color : Palette.okSoft.color

        return VStack(alignment: .leading, spacing: Space.xs) {
            HStack(alignment: .center, spacing: Space.s) {
                HStack(spacing: 3) {
                    Image(systemName: isSent ? "arrow.up.right" : "arrow.down.left")
                        .font(.system(size: 9, weight: .bold))
                    Text(isSent ? "SENT" : "RECV")
                        .font(Typo.badge)
                        .tracking(0.4)
                }
                .foregroundStyle(directionColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(directionBg, in: RoundedRectangle(cornerRadius: Radius.xs, style: .continuous))
                .fixedSize()

                TagBadge(
                    text: isJSON ? "JSON" : message.type.rawValue.uppercased(),
                    tone: frameTone(message.type)
                )
                .fixedSize()

                Text(verbatim: previewText(for: message))
                    .font(Typo.codeSmall)
                    .foregroundStyle(Palette.ink.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(message.byteSize), countStyle: .file))
                    .font(Typo.digits(11))
                    .foregroundStyle(Palette.muted.color)
                    .fixedSize()

                Text(verbatim: Self.timestampFormatter.string(from: message.timestamp))
                    .font(Typo.digits(11))
                    .foregroundStyle(Palette.faint.color)
                    .fixedSize()

                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Palette.faint.color)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .motion(Motion.fast, value: expanded)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withMotion(Motion.fast) {
                    if expanded {
                        expandedIDs.remove(message.id)
                    } else {
                        expandedIDs.insert(message.id)
                    }
                }
            }

            if expanded {
                let fullBody = formattedBody(for: message, isJSON: isJSON)
                HStack(alignment: .top, spacing: Space.s) {
                    Text(verbatim: fullBody)
                        .font(Typo.codeSmall)
                        .foregroundStyle(Palette.ink.color)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    CopyActionButton(
                        symbol: "doc.on.doc",
                        kind: .ghost,
                        size: .small,
                        helpText: String(localized: "Copy message payload"),
                        accessibilityLabel: String(localized: "Copy message payload")
                    ) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(fullBody, forType: .string)
                        toasts.push(String(localized: "Copied message"), symbol: "doc.on.doc", tone: .ok, key: "ws-copy")
                        return true
                    }
                }
                .padding(Space.s)
                .background(Palette.codeBackground.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
            }
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.s)
        .speclyCard(
            fill: isSent ? Palette.raised.color : Palette.pane.color,
            stroke: isSent ? theme.accent.base.color.opacity(0.28) : Palette.line.color,
            radius: Radius.s
        )
    }

    // MARK: Message composer

    private var composer: some View {
        let jsonInvalid = composerFormat == .json
            && !draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !JSONText.isValidJSON(draftMessage)

        return VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                SpeclySegmented(
                    selection: $composerFormat,
                    items: [
                        .init(value: .text, title: String(localized: "Text")),
                        .init(value: .json, title: String(localized: "JSON")),
                    ],
                    compact: true
                )
                .fixedSize()

                if composerFormat == .json {
                    Button(String(localized: "Format")) {
                        if !draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            draftMessage = JSONText.format(draftMessage)
                        }
                    }
                    .buttonStyle(.specly(.ghost, size: .small))
                    .disabled(draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if jsonInvalid {
                        Text("Invalid JSON")
                            .font(Typo.caption.weight(.medium))
                            .foregroundStyle(Palette.warn.color)
                    }
                }

                Spacer(minLength: 0)

                HStack(spacing: Space.xs) {
                    Keycaps(keys: ["⌘", "↩"])
                    Button {
                        sendDraft()
                    } label: {
                        HStack(spacing: Space.xs) {
                            Image(systemName: "paperplane.fill").font(.system(size: 10))
                            Text("Send")
                        }
                    }
                    .buttonStyle(.specly(.primary, size: .small))
                    .disabled(!canSendMessage)
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }

            ZStack(alignment: .topLeading) {
                if draftMessage.isEmpty {
                    Text(composerFormat == .json
                         ? String(localized: #"{"type": "message", "text": "hello"}"#)
                         : String(localized: "Type a WebSocket message…"))
                        .font(Typo.codeSmall)
                        .foregroundStyle(Palette.faint.color)
                        .padding(.horizontal, Space.s + 4)
                        .padding(.vertical, Space.s)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $draftMessage)
                    .font(Typo.codeSmall)
                    .scrollContentBackground(.hidden)
                    .padding(Space.xs)
            }
            .frame(minHeight: 74, maxHeight: 130)
            .background(Palette.codeBackground.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.s, style: .continuous).strokeBorder(Palette.line.color))
        }
        .padding(Space.m)
        .background(Palette.pane.color)
    }

    // MARK: Helpers

    private func sendDraft() {
        guard canSendMessage else { return }
        session.sendText(draftMessage)
        draftMessage = ""
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: Space.s) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Palette.bad.color)
                .font(.system(size: 12))
            Text(verbatim: message)
                .font(Typo.callout)
                .foregroundStyle(Palette.bad.color)
                .lineLimit(2)
            Spacer()
            Button(String(localized: "Reconnect")) {
                session.connect()
            }
            .buttonStyle(.specly(.secondary, size: .small))
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.s)
        .background(Palette.badSoft.color)
    }

    private var statusTone: Tone {
        switch session.status {
        case .connected: .ok
        case .connecting: .accent
        case .disconnected: .neutral
        case .failed: .bad
        }
    }

    private var statusTitle: String {
        switch session.status {
        case .connected: String(localized: "Connected")
        case .connecting: String(localized: "Connecting")
        case .disconnected: String(localized: "Disconnected")
        case .failed: String(localized: "Error")
        }
    }

    private func frameTone(_ type: WebSocketMessage.FrameType) -> Tone {
        switch type {
        case .text: .neutral
        case .binary: .accent
        case .ping, .pong: .warn
        case .close: .bad
        }
    }

    private func previewText(for message: WebSocketMessage) -> String {
        switch message.type {
        case .text:
            return (message.text ?? "").replacingOccurrences(of: "\n", with: " ↵ ")
        case .binary:
            let head = message.data.prefix(24).map { String(format: "%02x", $0) }.joined(separator: " ")
            return message.data.count > 24 ? "\(head) …" : head
        case .ping, .pong:
            if let text = message.text, !text.isEmpty { return text }
            return message.type == .ping ? String(localized: "Ping frame") : String(localized: "Pong frame")
        case .close:
            let code = message.closeCode.map { "Code \($0)" } ?? String(localized: "Close frame")
            if let reason = message.text, !reason.isEmpty {
                return "\(code) · \(reason)"
            }
            return code
        }
    }

    private func formattedBody(for message: WebSocketMessage, isJSON: Bool) -> String {
        if isJSON, let text = message.text {
            return JSONText.format(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if message.type == .binary {
            return message.data.map { String(format: "%02x", $0) }.joined(separator: " ")
        }
        if let text = message.text, !text.isEmpty {
            return text
        }
        return previewText(for: message)
    }
}
