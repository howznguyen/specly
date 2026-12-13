import AppKit
import SpeclyCore
import SpeclyHTTP
import SwiftUI

/// Live Server-Sent Events (`text/event-stream`) response viewer.
///
/// Displays live streaming frames with event-type pills, elapsed time, timestamps, search filtering,
/// a **Raw Events / Combined Text** toggle for AI/LLM streams, Disconnect/Reconnect, Clear, and Copy.
struct SSEStreamView: View {
    enum DisplayMode: String, CaseIterable, Hashable {
        case rawEvents
        case combinedText
    }

    @Bindable var session: SSEStreamSession
    @SwiftUI.Environment(Theme.self) private var theme
    @SwiftUI.Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var displayMode: DisplayMode = .rawEvents
    @State private var filterText = ""
    @State private var expandedEventIDs: Set<UUID> = []
    @State private var autoScroll = true
    @State private var toasts = StateToastCenter()

    private static let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private var filteredEvents: [SSEStreamSession.EventRow] {
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return session.events }
        return session.events.filter { row in
            row.event.event.lowercased().contains(query)
                || row.event.data.lowercased().contains(query)
                || (row.event.id?.lowercased().contains(query) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            subToolbar
            Divider().overlay(Palette.line.color)

            if case let .failed(message) = session.status {
                errorStrip(message)
                Divider().overlay(Palette.line.color)
            }

            switch displayMode {
            case .rawEvents:
                rawEventsContent
            case .combinedText:
                combinedTextContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.pane.color)
        .overlay(alignment: .bottomTrailing) {
            StateToastStack(center: toasts)
        }
        .onReceive(NotificationCenter.default.publisher(for: .demoShowSSECombined)) { _ in
            withMotion(Motion.fast) { displayMode = .combinedText }
        }
    }

    // MARK: Header bar

    private var headerBar: some View {
        HStack(spacing: Space.s) {
            StatusPill(
                tone: statusTone,
                text: statusLabel,
                showsDot: true,
                monospacedDigits: false
            )
            .fixedSize()

            if let response = session.response {
                StatusPill(
                    tone: response.status < 300 ? .ok : response.status < 500 ? .warn : .bad,
                    text: "\(response.status) \(response.reason.isEmpty ? HTTPStatusText.phrase(response.status) : response.reason)",
                    showsDot: false,
                    monospacedDigits: true
                )
                .fixedSize()
            }

            HStack(spacing: Space.s) {
                metricLabel(symbol: "bolt", text: "\(session.events.count)")
                    .help(String(localized: "\(session.events.count) SSE events received"))
                metricLabel(symbol: "clock", text: TimelinePhase.format(session.elapsedMs))
                    .help(String(localized: "Elapsed stream time"))
                if session.totalBytes > 0 {
                    metricLabel(
                        symbol: "arrow.down.doc",
                        text: ByteCountFormatter.string(fromByteCount: Int64(session.totalBytes), countStyle: .file)
                    )
                }
            }
            .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: Space.xs)

            CopyActionButton(
                title: String(localized: "Copy"),
                copiedTitle: String(localized: "Copied"),
                symbol: "doc.on.doc",
                kind: .secondary,
                size: .small,
                helpText: displayMode == .combinedText
                    ? String(localized: "Copy combined stream text")
                    : String(localized: "Copy raw SSE stream"),
                accessibilityLabel: String(localized: "Copy stream"),
                copiedAnnouncement: String(localized: "Copied SSE stream")
            ) {
                let text = displayMode == .combinedText ? session.displayCombinedText : session.rawTranscript
                guard !text.isEmpty else { return false }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                toasts.push(
                    displayMode == .combinedText
                        ? String(localized: "Copied combined text")
                        : String(localized: "Copied SSE events"),
                    symbol: "doc.on.doc",
                    tone: .ok,
                    key: "sse-copy"
                )
                return true
            }
            .fixedSize(horizontal: true, vertical: false)

            Button {
                expandedEventIDs.removeAll()
                session.clear()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.specly(.secondary, size: .small))
            .fixedSize(horizontal: true, vertical: false)
            .disabled(session.events.isEmpty)
            .accessibilityLabel(String(localized: "Clear received SSE events"))
            .help(String(localized: "Clear received SSE events"))

            if session.status.isActive {
                Button {
                    session.disconnect()
                } label: {
                    HStack(spacing: Space.xs) {
                        Image(systemName: "stop.fill").font(.system(size: 9))
                        Text("Disconnect")
                    }
                }
                .buttonStyle(.specly(.destructive, size: .small))
                .fixedSize(horizontal: true, vertical: false)
                .help(String(localized: "Close the SSE connection (⌘.)"))
            } else {
                Button {
                    session.reconnect()
                } label: {
                    HStack(spacing: Space.xs) {
                        Image(systemName: "arrow.clockwise").font(.system(size: 10, weight: .semibold))
                        Text("Reconnect")
                    }
                }
                .buttonStyle(.specly(.primary, size: .small))
                .fixedSize(horizontal: true, vertical: false)
                .help(session.lastEventID.map { String(localized: "Reconnect with Last-Event-ID: \($0)") }
                      ?? String(localized: "Reconnect to the SSE stream"))
            }
        }
        .padding(.horizontal, Space.m)
        .padding(.top, Space.m)
        .padding(.bottom, Space.s)
    }

    private var subToolbar: some View {
        HStack(spacing: Space.s) {
            SpeclySegmented(
                selection: $displayMode,
                items: [
                    .init(
                        value: .rawEvents,
                        title: String(localized: "Raw Events"),
                        count: session.events.isEmpty ? nil : session.events.count
                    ),
                    .init(
                        value: .combinedText,
                        title: String(localized: "Combined Text"),
                        tone: session.hasAIDeltas ? .accent : .neutral
                    ),
                ],
                compact: true
            )
            .fixedSize()

            if displayMode == .rawEvents {
                HStack(spacing: Space.xs) {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.faint.color)
                        .accessibilityHidden(true)
                    TextField(String(localized: "Filter events…"), text: $filterText)
                        .textFieldStyle(.plain)
                        .font(Typo.callout)
                    if !filterText.isEmpty {
                        Button {
                            filterText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(Palette.faint.color)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "Clear filter"))
                    }
                }
                .padding(.horizontal, Space.s)
                .frame(height: 24)
                .background(Palette.codeBackground.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.s, style: .continuous).strokeBorder(Palette.line.color))
                .frame(maxWidth: 240)
            }

            Spacer(minLength: 0)

            if displayMode == .rawEvents {
                Button {
                    withMotion(Motion.fast) { autoScroll.toggle() }
                } label: {
                    HStack(spacing: Space.xs) {
                        Image(systemName: autoScroll ? "arrow.down.to.line.compact" : "pause")
                            .font(.system(size: 10, weight: .semibold))
                        Text(autoScroll ? String(localized: "Following") : String(localized: "Paused"))
                    }
                    .font(Typo.caption.weight(.medium))
                    .foregroundStyle(autoScroll ? theme.accent.base.color : Palette.muted.color)
                    .padding(.horizontal, Space.s)
                    .frame(height: 22)
                    .background(
                        autoScroll ? theme.accent.soft.color : Palette.selection.color,
                        in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .help(String(localized: "Toggle auto-scrolling to incoming events"))
            }
        }
        .padding(.horizontal, Space.m)
        .padding(.bottom, Space.s)
    }

    // MARK: Raw Events list

    private var rawEventsContent: some View {
        Group {
            if filteredEvents.isEmpty {
                emptyEventsPlaceholder
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: Space.xs) {
                            ForEach(filteredEvents) { row in
                                eventRowView(row)
                                    .id(row.id)
                            }
                        }
                        .padding(Space.m)
                    }
                    .onChange(of: session.events.last?.id) { _, lastID in
                        guard autoScroll, let lastID else { return }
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

    private func eventRowView(_ row: SSEStreamSession.EventRow) -> some View {
        let expanded = expandedEventIDs.contains(row.id)
        let preview = row.event.data.replacingOccurrences(of: "\n", with: " ↵ ")
        let pillTone: Tone = row.isDone ? .ok : (row.event.event == "message" ? .neutral : .accent)

        return VStack(alignment: .leading, spacing: Space.xs) {
            HStack(alignment: .center, spacing: Space.s) {
                Text(verbatim: "#\(row.index)")
                    .font(Typo.digits(11, weight: .medium))
                    .foregroundStyle(Palette.faint.color)
                    .frame(minWidth: 28, alignment: .leading)

                TagBadge(text: row.isDone ? "DONE" : row.event.event, tone: pillTone)
                    .fixedSize()

                if let id = row.event.id, !id.isEmpty {
                    Text(verbatim: "id:\(id)")
                        .font(Typo.codeSmall)
                        .foregroundStyle(Palette.muted.color)
                        .lineLimit(1)
                        .fixedSize()
                }

                if let delta = row.textDelta {
                    let chipText = delta.replacingOccurrences(of: "\n", with: "↵").trimmingCharacters(in: .whitespaces)
                    if !chipText.isEmpty {
                        Text(verbatim: chipText)
                            .font(Typo.codeSmall.weight(.medium))
                            .foregroundStyle(theme.accent.base.color)
                            .padding(.horizontal, Space.xs + 1)
                            .padding(.vertical, 1)
                            .background(theme.accent.soft.color, in: RoundedRectangle(cornerRadius: Radius.xs, style: .continuous))
                            .lineLimit(1)
                            .fixedSize()
                    }
                }

                Text(verbatim: preview)
                    .font(Typo.codeSmall)
                    .foregroundStyle(Palette.ink.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(verbatim: "+\(TimelinePhase.format(row.elapsedMs))")
                    .font(Typo.digits(11))
                    .foregroundStyle(Palette.muted.color)
                    .fixedSize()

                Text(verbatim: Self.timestampFormatter.string(from: row.receivedAt))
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
                        expandedEventIDs.remove(row.id)
                    } else {
                        expandedEventIDs.insert(row.id)
                    }
                }
            }

            if expanded {
                let formatted = formatPayload(row.event.data)
                HStack(alignment: .top, spacing: Space.s) {
                    Text(verbatim: formatted)
                        .font(Typo.codeSmall)
                        .foregroundStyle(Palette.ink.color)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    CopyActionButton(
                        symbol: "doc.on.doc",
                        kind: .ghost,
                        size: .small,
                        helpText: String(localized: "Copy event payload"),
                        accessibilityLabel: String(localized: "Copy event payload")
                    ) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(row.event.data, forType: .string)
                        return true
                    }
                }
                .padding(Space.s)
                .background(Palette.codeBackground.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
            }
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.s)
        .speclyCard(radius: Radius.s)
    }

    // MARK: Combined Text (AI/LLM stream view)

    private var combinedTextContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.m) {
                HStack(spacing: Space.s) {
                    SectionLabel(
                        text: session.hasAIDeltas
                            ? String(localized: "Assembled AI stream")
                            : String(localized: "Combined event data")
                    )
                    if session.isDoneSentinelReceived {
                        TagBadge(text: "DONE", tone: .ok)
                    }
                    Spacer()
                    Text(verbatim: "\(session.displayCombinedText.count) chars")
                        .font(Typo.digits(11))
                        .foregroundStyle(Palette.faint.color)
                }

                if session.displayCombinedText.isEmpty {
                    VStack(spacing: Space.s) {
                        if session.status.isActive {
                            ProgressView().controlSize(.small)
                        }
                        Text(session.status.isActive
                             ? String(localized: "Waiting for streamed tokens…")
                             : String(localized: "No text content received yet"))
                            .font(Typo.callout)
                            .foregroundStyle(Palette.muted.color)
                    }
                    .frame(maxWidth: .infinity, minHeight: 160)
                    .speclyCard()
                } else {
                    VStack(alignment: .leading, spacing: Space.s) {
                        Text(verbatim: session.displayCombinedText)
                            .font(Typo.body)
                            .foregroundStyle(Palette.ink.color)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)

                        if session.status == .streaming {
                            HStack(spacing: Space.xs) {
                                Circle()
                                    .fill(theme.accent.base.color)
                                    .frame(width: 6, height: 6)
                                Text("Streaming…")
                                    .font(Typo.caption)
                                    .foregroundStyle(Palette.muted.color)
                            }
                        }
                    }
                    .padding(Space.l)
                    .speclyCard()
                }
            }
            .padding(Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Helpers

    private var emptyEventsPlaceholder: some View {
        VStack(spacing: Space.m) {
            if session.status == .connecting || session.status == .streaming {
                ProgressView().controlSize(.regular)
                Text(session.status == .connecting
                     ? String(localized: "Connecting to SSE stream…")
                     : String(localized: "Listening for events…"))
                    .font(Typo.callout)
                    .foregroundStyle(Palette.muted.color)
            } else if !filterText.isEmpty {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(Palette.faint.color)
                Text("No events match “\(filterText)”")
                    .font(Typo.callout)
                    .foregroundStyle(Palette.muted.color)
            } else {
                Image(systemName: "waveform.path")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(Palette.faint.color)
                Text("No SSE events received")
                    .font(Typo.callout)
                    .foregroundStyle(Palette.muted.color)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorStrip(_ message: String) -> some View {
        HStack(spacing: Space.s) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Palette.bad.color)
                .font(.system(size: 12))
            Text(verbatim: message)
                .font(Typo.callout)
                .foregroundStyle(Palette.bad.color)
                .lineLimit(2)
            Spacer()
            Button(String(localized: "Retry")) {
                session.reconnect()
            }
            .buttonStyle(.specly(.secondary, size: .small))
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.s)
        .background(Palette.badSoft.color)
    }

    private func metricLabel(symbol: String, text: String) -> some View {
        HStack(spacing: Space.xs) {
            Image(systemName: symbol)
                .font(.system(size: 10))
                .foregroundStyle(Palette.faint.color)
                .accessibilityHidden(true)
            Text(verbatim: text)
                .font(Typo.digits(12))
                .foregroundStyle(Palette.ink.color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .motion(Motion.fast, value: text)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var statusTone: Tone {
        switch session.status {
        case .connecting: .accent
        case .streaming: .ok
        case .completed: .ok
        case .disconnected: .neutral
        case .failed: .bad
        }
    }

    private var statusLabel: String {
        switch session.status {
        case .connecting: String(localized: "Connecting")
        case .streaming: String(localized: "Streaming")
        case .completed: String(localized: "Completed")
        case .disconnected: String(localized: "Disconnected")
        case .failed: String(localized: "Failed")
        }
    }

    private func formatPayload(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if JSONText.isValidJSON(trimmed) {
            return JSONText.format(trimmed)
        }
        return raw
    }
}
