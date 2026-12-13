import SwiftUI

/// Phase-by-phase timing (DNS, connect, TLS, send, first byte, download) plus the exact
/// request head as it went on the wire.
struct TimelineDetail: View {
    let phases: [TimelinePhase]
    let requestHead: String
    var connection: [(String, String)] = MockData.connectionFacts
    var compact = false
    /// Sign-in calls made for this send, and whether a 401 caused one resend.
    var authSteps: [AuthStep] = []
    var resent = false
    var stillUnauthorized = false
    /// What the request's captures took from this response, secrets masked.
    var captures: [CaptureRun.Line] = []

    @State private var revealed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var total: Double { phases.reduce(0.0) { $0 + $1.ms } }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            if !authSteps.isEmpty || resent { signIn }
            bars
            if !captures.isEmpty { captured }
            if compact {
                VStack(alignment: .leading, spacing: Space.l) {
                    head
                    connectionFacts
                }
            } else {
                HStack(alignment: .top, spacing: Space.l) {
                    head.frame(maxWidth: .infinity)
                    connectionFacts.frame(width: 340)
                }
            }
        }
        .onAppear { withMotion(Motion.fill) { revealed = true } }
    }

    /// Values the captures stored after this response.
    private var captured: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            SectionLabel(text: String(localized: "Saved from this response"))
            VStack(alignment: .leading, spacing: 6) {
                ForEach(captures) { line in
                    HStack(spacing: Space.m) {
                        Text(verbatim: "{{\(line.name)}}")
                            .font(Typo.codeSmall)
                            .foregroundStyle(line.ok ? Theme.shared.accent.base.color : Palette.warn.color)
                            .frame(width: 128, alignment: .leading)
                            .lineLimit(1)
                        Text(verbatim: line.shown ?? "")
                            .font(Typo.codeSmall)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: Space.s)
                        Text(verbatim: line.note)
                            .font(Typo.caption)
                            .foregroundStyle(Palette.muted.color)
                            .lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(Space.m)
            .speclyCard()
        }
    }

    /// The login, refresh or token calls made before (or between) the sends, then the resend.
    private var signIn: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            SectionLabel(text: String(localized: "Sign-in for this send"))
            VStack(spacing: 6) {
                ForEach(authSteps) { step in
                    HStack(spacing: Space.m) {
                        Text(step.title)
                            .font(Typo.callout)
                            .frame(width: 128, alignment: .leading)
                        Text(verbatim: step.method + " " + (URL(string: step.url)?.path ?? step.url))
                            .font(Typo.codeSmall)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(step.url)
                        Spacer(minLength: Space.s)
                        Text(verbatim: "\(step.status)")
                            .font(Typo.digits(12, weight: .semibold))
                            .foregroundStyle((200..<300).contains(step.status) ? Palette.ok.color : Palette.bad.color)
                        Text(TimelinePhase.format(step.ms))
                            .font(Typo.digits(12))
                            .foregroundStyle(Palette.muted.color)
                            .frame(width: 64, alignment: .trailing)
                    }
                }
                if resent {
                    HStack(spacing: Space.s) {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(Palette.warn.color)
                            .accessibilityHidden(true)
                        Text(stillUnauthorized
                             ? "Still 401 after signing in again: the server refuses these credentials. The response shown is the second 401."
                             : "The first send got 401, so the token was renewed and the request sent once more. The response shown is the resend's.")
                            .font(Typo.callout)
                            .foregroundStyle(Palette.muted.color)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(Space.m)
            .speclyCard()
        }
    }

    private var bars: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack {
                SectionLabel(text: String(localized: "Time per phase"))
                Spacer()
                Text("Total \(TimelinePhase.format(total))").font(Typo.digits(12, weight: .semibold))
            }
            VStack(spacing: 6) {
                ForEach(Array(phases.enumerated()), id: \.element.id) { index, phase in
                    let before = phases.prefix(index).reduce(0.0) { $0 + $1.ms }
                    HStack(spacing: Space.m) {
                        Text(phase.title)
                            .font(Typo.callout)
                            .frame(width: 128, alignment: .leading)
                        GeometryReader { proxy in
                            let scale = proxy.size.width / max(total, 1)
                            ZStack(alignment: .leading) {
                                Capsule().fill(Palette.selection.color.opacity(0.6))
                                Capsule()
                                    .fill(phase.color)
                                    .frame(width: max(3, phase.ms * scale))
                                    .offset(x: before * scale)
                                    .scaleEffect(x: revealed || reduceMotion ? 1 : 0.01, anchor: .leading)
                            }
                        }
                        .frame(height: 10)
                        Text(phase.msText)
                            .font(Typo.digits(12))
                            .foregroundStyle(Palette.muted.color)
                            .frame(width: 56, alignment: .trailing)
                    }
                    .frame(height: 20)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(phase.title): \(phase.msText)")
                }
            }
            .padding(Space.m)
            .speclyCard()
        }
    }

    private var head: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack {
                SectionLabel(text: String(localized: "Request as sent"))
                Spacer()
                Text("byte for byte").font(Typo.caption).foregroundStyle(Palette.faint.color)
            }
            Text(highlightedHead)
                .font(Typo.codeSmall)
                .textSelection(.enabled)
                .lineSpacing(3)
                .padding(Space.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .speclyCard(fill: Palette.codeBackground.color)
        }
    }

    private var highlightedHead: AttributedString {
        var result = AttributedString()
        for (index, line) in requestHead.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            var piece: AttributedString
            if index == 0 {
                piece = AttributedString(String(line))
                piece.foregroundColor = Palette.methodGet.color
                piece.font = Typo.codeSmall.weight(.semibold)
            } else if let colon = line.firstIndex(of: ":"), !line.hasPrefix("{") {
                var name = AttributedString(String(line[..<colon]))
                name.foregroundColor = Palette.jsonKey.color
                var value = AttributedString(String(line[colon...]))
                value.foregroundColor = Palette.ink.color
                if line.contains("Keychain") { value.foregroundColor = Palette.ok.color }
                piece = name + value
            } else {
                piece = AttributedString(String(line))
                piece.foregroundColor = Palette.jsonString.color
            }
            result += piece
            result += AttributedString("\n")
        }
        return result
    }

    private var connectionFacts: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            SectionLabel(text: String(localized: "Connection"))
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(connection.enumerated()), id: \.offset) { _, fact in
                    HStack(alignment: .firstTextBaseline) {
                        Text(fact.0).foregroundStyle(Palette.muted.color).frame(width: 112, alignment: .leading)
                        Text(fact.1).font(Typo.digits(12))
                        Spacer(minLength: 0)
                    }
                    .font(Typo.callout)
                }
            }
            .padding(Space.m)
            .speclyCard()
        }
    }
}

/// Full Timeline screen for POST /orders on staging, as in the mock.
struct TimelineScreen: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            HStack(spacing: Space.m) {
                MethodBadge(method: .POST, width: nil)
                Text(verbatim: "https://staging.acme.dev/orders").font(Typo.code)
                Spacer()
                StatusPill(tone: .ok, text: "201 Created", showsDot: false, monospacedDigits: true)
                Text("312 ms").font(Typo.digits(13, weight: .semibold))
            }
            TimelineDetail(phases: MockData.orderTimeline, requestHead: MockData.orderRequestHead)
        }
        .padding(Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Palette.pane.color)
    }
}
