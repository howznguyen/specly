import Foundation

/// The short line shown for a failed send: the cause and one thing to do. The raw transport
/// message goes behind "Details", so the pane never leads with library text.
enum TransportFailureCopy {
    /// `cause` names what went wrong in plain words; `action` is the one next step.
    struct Summary: Equatable {
        var cause: String
        var action: String
    }

    static func summary(code: String, url: String) -> Summary {
        let host = URL(string: url).flatMap { u in u.host.map { h in u.port.map { "\(h):\($0)" } ?? h } } ?? url
        switch code {
        case "connect":
            return Summary(cause: String(localized: "Nothing is listening on \(host)."),
                           action: String(localized: "Start the server, or pick another server in the toolbar."))
        case "dns":
            return Summary(cause: String(localized: "\(host) could not be found."),
                           action: String(localized: "Check the host name, VPN or network."))
        case "timeout":
            return Summary(cause: String(localized: "\(host) did not answer in time."),
                           action: String(localized: "Send again, or raise the timeout in Settings."))
        case "tlsCertificate":
            return Summary(cause: String(localized: "The certificate of \(host) is not trusted."),
                           action: String(localized: "Check the server certificate."))
        case "tls":
            return Summary(cause: String(localized: "The secure connection to \(host) failed."),
                           action: String(localized: "Check that the server speaks HTTPS on this port."))
        case "connectionClosed":
            return Summary(cause: String(localized: "\(host) closed the connection before answering."),
                           action: String(localized: "Send again; check the server log if it keeps happening."))
        case "protocolError":
            return Summary(cause: String(localized: "The answer from \(host) is not valid HTTP."),
                           action: String(localized: "Check that the URL points at an HTTP server."))
        case "tooManyRedirects":
            return Summary(cause: String(localized: "The server redirected too many times."),
                           action: String(localized: "Turn redirects off in Settings to see the first one."))
        case "bodyTooLarge":
            return Summary(cause: String(localized: "The response is larger than Specly keeps."),
                           action: String(localized: "Ask for a smaller page of results."))
        case "invalidURL", "unsupportedScheme":
            return Summary(cause: String(localized: "The URL cannot be sent."),
                           action: String(localized: "Check the URL and its variables."))
        case "invalidHeader":
            return Summary(cause: String(localized: "A header has characters HTTP does not allow."),
                           action: String(localized: "Fix the marked header row."))
        default:
            return Summary(cause: String(localized: "The request did not get a response."),
                           action: String(localized: "Send again."))
        }
    }

    /// Codes whose raw text is useful as is (file and sign-in problems already say what to do).
    static func showsRawMessage(_ code: String) -> Bool {
        code == "cancelled" || code.hasPrefix("auth.") || code.hasPrefix("bodyFile")
    }
}
