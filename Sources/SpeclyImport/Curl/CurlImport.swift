import Foundation
import SpeclyCore

/// A request read from a cURL command, with its report.
public struct CurlImportResult: Equatable, Sendable {
    public var request: Request
    public var report: ImportReport
}

/// Reads one cURL command (as copied from a browser, docs or a terminal) into a ``Request``.
///
/// The rules are listed in `fixtures/import/README.md` and pinned by `fixtures/import/curl/import.yaml`.
public enum CurlImport {
    /// Reads `command`. The request's name is `name`.
    /// - Throws: ``ImportError`` (`invalidCurl`) when the text is not a curl command or has no URL.
    public static func request(from command: String, name: String = "request") throws -> CurlImportResult {
        var parser = Parser(name: name)
        return try parser.run(command)
    }

    // MARK: Parser

    /// How a `-d`-like option treats its argument.
    enum DataKind {
        /// `-d`, `--data`, `--data-ascii`: `@file` reads a file (curl strips CR and LF).
        case ascii
        /// `--data-raw`: literal.
        case raw
        /// `--data-binary`: `@file` reads a file as is.
        case binary
        /// `--data-urlencode`.
        case urlencode
        /// `--json`: like binary, and JSON content type and accept headers.
        case json
    }

    struct DataPiece {
        var kind: DataKind
        var text: String
        var argument: Int
    }

    enum Part {
        case text(name: String, value: String, contentType: String?)
        case file(name: String, path: String, filename: String?, contentType: String?)
    }

    /// Options that take an argument and only change curl's output or connection, with why they are left out.
    static let ignoredWithArgument: [String: String] = {
        var m: [String: String] = [:]
        for f in ["-o", "--output", "-w", "--write-out", "-D", "--dump-header", "--trace", "--trace-ascii", "--stderr",
                  "--output-dir", "-c", "--cookie-jar"] { m[f] = "only changes curl's output" }
        for f in ["--connect-timeout", "-m", "--max-time", "--retry", "--retry-delay", "--retry-max-time", "--max-redirs",
                  "--limit-rate", "-Y", "--speed-limit", "-y", "--speed-time", "--interface", "--local-port",
                  "--keepalive-time", "--expect100-timeout"] { m[f] = "timeouts and retries are Specly settings, not part of the request" }
        for f in ["-x", "--proxy", "-U", "--proxy-user", "--noproxy", "--resolve", "--connect-to", "--dns-servers",
                  "--doh-url"] { m[f] = "proxies and name resolution are Specly settings, not part of the request" }
        for f in ["--cacert", "--capath", "-E", "--cert", "--key", "--cert-type", "--key-type", "--pass", "--ciphers",
                  "--pinnedpubkey", "--crlfile"] { m[f] = "certificates are Specly settings, not part of the request" }
        for f in ["-K", "--config"] { m[f] = "curl config files are not read" }
        return m
    }()

    /// Options without an argument that only change curl's output or connection.
    static let ignoredFlags: [String: String] = {
        var m: [String: String] = [:]
        for f in ["-s", "--silent", "-S", "--show-error", "-v", "--verbose", "-i", "--include", "-O", "--remote-name",
                  "-J", "--remote-header-name", "-f", "--fail", "--fail-with-body", "-#", "--progress-bar",
                  "--no-progress-meter", "-N", "--no-buffer", "-n", "--netrc", "--no-keepalive", "--tcp-nodelay",
                  "--path-as-is", "-q", "--disable"] { m[f] = "only changes curl's output or connection handling" }
        for f in ["-k", "--insecure"] { m[f] = "certificate checks are a Specly setting; the request keeps them on" }
        for f in ["-L", "--location", "--location-trusted"] {
            m[f] = "Specly does not follow redirects unless that is turned on in its settings"
        }
        for f in ["--http1.0", "--http1.1", "--http2", "--http2-prior-knowledge", "--http3", "--http3-only", "-0"] {
            m[f] = "the HTTP version is negotiated by Specly (HTTP/2 by ALPN)"
        }
        for f in ["-4", "--ipv4", "-6", "--ipv6"] { m[f] = "Specly tries every resolved address" }
        return m
    }()

    /// Short options that take an argument (the rest of the word, or the next word).
    static let shortWithArgument: Set<Character> = ["X", "H", "d", "u", "b", "A", "e", "F", "T", "r", "o", "w", "D", "m",
                                                    "x", "U", "E", "K", "Y", "y", "c"]

    struct Parser {
        let name: String
        var report = ImportReport(source: .curl)
        var method: String?
        var head = false
        var get = false
        var url: String?
        var urlArgument = 0
        var headers: [(Parameter, Int)] = []
        var data: [DataPiece] = []
        var parts: [Part] = []
        var partsArgument = 0
        var upload: (path: String, argument: Int)?
        var auth: Auth = .inherit
        var authMode: (flag: String, argument: Int)?
        var path: String { name }

        init(name: String) { self.name = name }

        mutating func note(_ outcome: ImportReport.Item.Outcome, _ arg: Int, _ what: String, _ why: String? = nil) {
            report.add(.init(outcome, path: path, location: "argument \(arg)", what: what, why: why))
        }

        mutating func run(_ command: String) throws -> CurlImportResult {
            let split = ShellWords.split(command)
            if let q = split.unterminatedQuote {
                throw ImportError(.invalidCurl, "The command has an unclosed \(q) quote.")
            }
            var words = split.words.map(\.text)
            // `$ curl ...` as pasted from docs.
            if words.first == "$" { words.removeFirst() }
            guard let first = words.first, first == "curl" || first.hasSuffix("/curl") || first == "curl.exe" else {
                throw ImportError(.invalidCurl, "This is not a curl command (it should start with 'curl').")
            }
            if let rest = split.rest {
                report.add(.init(.dropped, path: path, location: "after argument \(words.count - 1)", what: "rest of the line",
                                 why: "only the first command is read; '\(rest)' was left out"))
            }
            var i = 1
            var endOfOptions = false
            while i < words.count {
                let w = words[i]
                let arg = i
                func next() -> String? {
                    guard i + 1 < words.count else { return nil }
                    i += 1
                    return words[i]
                }
                if endOfOptions || !w.hasPrefix("-") || w == "-" {
                    positional(w, arg)
                    i += 1
                    continue
                }
                if w == "--" { endOfOptions = true; i += 1; continue }
                if w.hasPrefix("--") {
                    var flag = w
                    var inline: String?
                    if let eq = w.firstIndex(of: "=") {
                        flag = String(w[..<eq])
                        inline = String(w[w.index(after: eq)...])
                    }
                    if takesArgument(flag) {
                        guard let value = inline ?? next() else {
                            note(.dropped, arg, "option \(flag)", "it needs a value and none was given")
                            i += 1
                            continue
                        }
                        option(flag, value, arg)
                    } else {
                        self.flag(flag, arg)
                    }
                    i += 1
                    continue
                }
                // Short options, possibly grouped (`-sSL`, `-XPOST`).
                let letters = Array(w.dropFirst())
                var j = 0
                while j < letters.count {
                    let c = letters[j]
                    let f = "-" + String(c)
                    if shortWithArgument.contains(c) {
                        let restOfWord = String(letters[(j + 1)...])
                        guard let value = restOfWord.isEmpty ? next() : restOfWord else {
                            note(.dropped, arg, "option \(f)", "it needs a value and none was given")
                            break
                        }
                        option(f, value, arg)
                        break
                    }
                    flag(f, arg)
                    j += 1
                }
                i += 1
            }
            return try build()
        }

        func takesArgument(_ flag: String) -> Bool {
            if ignoredWithArgument[flag] != nil { return true }
            return ["--request", "--header", "--data", "--data-ascii", "--data-raw", "--data-binary", "--data-urlencode",
                    "--json", "--form", "--form-string", "--user", "--cookie", "--user-agent", "--referer", "--url",
                    "--upload-file", "--range", "--oauth2-bearer"].contains(flag)
        }

        mutating func positional(_ w: String, _ arg: Int) {
            if url == nil {
                url = w
                urlArgument = arg
            } else {
                note(.dropped, arg, "URL \(w)", "only one URL is read per command")
            }
        }

        mutating func flag(_ f: String, _ arg: Int) {
            switch f {
            case "-G", "--get": get = true
            case "-I", "--head": head = true
            case "--compressed":
                note(.mapped, arg, "option \(f)", nil)
            case "-g", "--globoff", "--basic":
                break
            case "--digest", "--ntlm", "--negotiate", "--anyauth", "--aws-sigv4":
                authMode = (f, arg)
            default:
                if let why = ignoredFlags[f] {
                    note(.dropped, arg, "option \(f)", why)
                } else {
                    note(.dropped, arg, "option \(f)", "unknown curl option")
                }
            }
        }

        mutating func option(_ f: String, _ value: String, _ arg: Int) {
            switch f {
            case "-X", "--request": method = value
            case "-H", "--header": header(value, arg)
            case "-d", "--data", "--data-ascii": data.append(DataPiece(kind: .ascii, text: value, argument: arg))
            case "--data-raw": data.append(DataPiece(kind: .raw, text: value, argument: arg))
            case "--data-binary": data.append(DataPiece(kind: .binary, text: value, argument: arg))
            case "--data-urlencode": data.append(DataPiece(kind: .urlencode, text: value, argument: arg))
            case "--json": data.append(DataPiece(kind: .json, text: value, argument: arg))
            case "-F", "--form": form(value, literal: false, arg)
            case "--form-string": form(value, literal: true, arg)
            case "-u", "--user":
                if let colon = value.firstIndex(of: ":") {
                    auth = .basic(username: String(value[..<colon]), password: String(value[value.index(after: colon)...]))
                } else {
                    auth = .basic(username: value, password: "")
                    note(.changed, arg, "auth", "no password was given (curl would ask for it); the password is empty")
                }
            case "--oauth2-bearer": auth = .bearer(token: value)
            case "-b", "--cookie":
                if value.contains("=") {
                    headers.append((Parameter(name: "Cookie", value: value), arg))
                } else {
                    note(.dropped, arg, "option \(f)", "'\(value)' is a cookie file; cookie files are not read")
                }
            case "-A", "--user-agent": headers.append((Parameter(name: "User-Agent", value: value), arg))
            case "-e", "--referer":
                headers.append((Parameter(name: "Referer", value: value.replacingOccurrences(of: ";auto", with: "")), arg))
            case "-r", "--range": headers.append((Parameter(name: "Range", value: "bytes=" + value), arg))
            case "--url": positional(value, arg)
            case "-T", "--upload-file": upload = (value, arg)
            default:
                note(.dropped, arg, "option \(f)", ignoredWithArgument[f] ?? "unknown curl option")
            }
        }

        mutating func header(_ value: String, _ arg: Int) {
            if value.hasPrefix("@") {
                note(.dropped, arg, "option -H", "headers read from a file ('\(value)') are not read")
                return
            }
            if let colon = value.firstIndex(of: ":") {
                let n = String(value[..<colon]).trimmingCharacters(in: .whitespaces)
                let v = String(value[value.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                if v.isEmpty {
                    note(.dropped, arg, "header \(n)", "'\(n):' with no value tells curl to remove the header")
                    return
                }
                headers.append((Parameter(name: n, value: v), arg))
            } else if value.hasSuffix(";") {
                headers.append((Parameter(name: String(value.dropLast()).trimmingCharacters(in: .whitespaces), value: ""), arg))
            } else {
                note(.dropped, arg, "header \(value)", "a header needs 'Name: value'")
            }
        }

        mutating func form(_ value: String, literal: Bool, _ arg: Int) {
            if parts.isEmpty { partsArgument = arg }
            guard let eq = value.firstIndex(of: "=") else {
                note(.dropped, arg, "form part \(value)", "a form part needs 'name=value'")
                return
            }
            let name = String(value[..<eq])
            let rest = String(value[value.index(after: eq)...])
            if literal {
                parts.append(.text(name: name, value: rest, contentType: nil))
                return
            }
            if rest.hasPrefix("@") || rest.hasPrefix("<") {
                var (path, params) = Self.formFile(String(rest.dropFirst()))
                if rest.hasPrefix("<") {
                    note(.changed, arg, "form part \(name)",
                         "curl sends the file's text as a field; it is imported as a file part")
                    params["filename"] = params["filename"] ?? ""
                }
                for key in params.keys.sorted() where !["type", "filename"].contains(key) {
                    note(.dropped, arg, "form part \(name) \(key)", "only type and filename are kept")
                }
                parts.append(.file(name: name, path: path, filename: params["filename"].flatMap { $0.isEmpty ? nil : $0 },
                                   contentType: params["type"]))
            } else {
                let (text, params) = Self.formText(rest)
                parts.append(.text(name: name, value: text, contentType: params["type"]))
            }
        }

        /// `path;type=x;filename=y` or `"quoted;path";type=x`.
        static func formFile(_ s: String) -> (String, [String: String]) {
            var path = ""
            var rest = Substring(s)
            if rest.first == "\"" {
                rest.removeFirst()
                while let c = rest.first {
                    rest.removeFirst()
                    if c == "\\", let n = rest.first { path.append(n); rest.removeFirst(); continue }
                    if c == "\"" { break }
                    path.append(c)
                }
            } else {
                while let c = rest.first, c != ";" { path.append(c); rest.removeFirst() }
            }
            return (path, params(rest))
        }

        /// `value;type=x` (curl reads `;type=` on text parts too; `--form-string` does not).
        static func formText(_ s: String) -> (String, [String: String]) {
            if let semi = s.range(of: ";type=") {
                return (String(s[..<semi.lowerBound]), params(s[semi.lowerBound...]))
            }
            return (s, [:])
        }

        static func params(_ s: Substring) -> [String: String] {
            var out: [String: String] = [:]
            for p in s.split(separator: ";") {
                guard let eq = p.firstIndex(of: "=") else { continue }
                var v = String(p[p.index(after: eq)...])
                if v.hasPrefix("\""), v.hasSuffix("\""), v.count >= 2 { v = String(v.dropFirst().dropLast()) }
                out[String(p[..<eq]).trimmingCharacters(in: .whitespaces)] = v
            }
            return out
        }

        // MARK: Build

        mutating func build() throws -> CurlImportResult {
            guard var url else { throw ImportError(.invalidCurl, "The curl command has no URL.") }
            if !url.contains("://") && !url.hasPrefix("{{") {
                note(.changed, urlArgument, "URL", "no scheme was given; curl uses http://")
                url = "http://" + url
            }
            var rows = headers.map(\.0)
            var body: Body = .none
            var impliedMethod = "GET"

            if let a = authMode {
                note(.dropped, a.argument, "auth \(a.flag)", "only Basic auth is read from curl; \(a.flag) is not supported")
                auth = .none
            }

            if !parts.isEmpty {
                if !data.isEmpty {
                    note(.dropped, data[0].argument, "body data", "curl cannot send -d and -F together; the form parts are kept")
                    data = []
                }
                if let ct = takeContentType(&rows), !ct.lowercased().hasPrefix("multipart/form-data") {
                    note(.dropped, partsArgument, "header Content-Type", "a multipart body sets its own content type ('\(ct)' was left out)")
                }
                body = .multipart(parts.map { p in
                    switch p {
                    case .text(let n, let v, let ct): MultipartPart(name: n, content: .text(v), contentType: ct)
                    case .file(let n, let path, let fn, let ct): MultipartPart(name: n, content: .file(path: path, filename: fn), contentType: ct)
                    }
                })
                impliedMethod = "POST"
            } else if !data.isEmpty {
                if get {
                    let query = data.map { encodedPiece($0) ?? "" }.joined(separator: "&")
                    url += (url.contains("?") ? (url.hasSuffix("?") || url.hasSuffix("&") ? "" : "&") : "?") + query
                } else {
                    body = dataBody(&rows)
                    impliedMethod = "POST"
                }
            } else if let upload {
                let ct = takeContentType(&rows)
                body = .file(path: upload.path, contentType: ct)
                impliedMethod = "PUT"
            }
            if data.contains(where: { $0.kind == .json }) && !rows.contains(where: { $0.name.lowercased() == "accept" }) {
                rows.append(Parameter(name: "Accept", value: "application/json"))
            }
            if head { impliedMethod = "HEAD" }
            let request = Request(name: name, method: method ?? impliedMethod, url: url, headers: rows, auth: auth, body: body)
            report.counts.requests = 1
            report.items.insert(.init(.mapped, path: path, location: "argument \(urlArgument)", what: "request"), at: 0)
            report.counts.mapped += 1
            report.secretCandidates = SecretHeuristics.candidates(in: request, path: path, location: "command")
            return CurlImportResult(request: request, report: report)
        }

        /// The `-d`-family pieces joined as curl joins them, with the body type taken from the Content-Type header.
        mutating func dataBody(_ rows: inout [Parameter]) -> Body {
            let isJSON = data.allSatisfy { $0.kind == .json }
            var ct = takeContentType(&rows)
            if ct == nil, data.contains(where: { $0.kind == .json }) { ct = "application/json" }
            // One file: the file is the body.
            if data.count == 1, let file = filePath(data[0]) {
                if data[0].kind == .ascii {
                    note(.changed, data[0].argument, "body",
                         "curl strips line breaks from a file sent with -d; Specly sends the file as it is")
                }
                return .file(path: file, contentType: ct ?? "application/x-www-form-urlencoded")
            }
            var texts: [String] = []
            for piece in data {
                if filePath(piece) != nil {
                    note(.dropped, piece.argument, "body data \(piece.text)",
                         "a file mixed with other data cannot be imported; send the file as the whole body")
                    continue
                }
                guard let t = encodedPiece(piece) else { continue }
                texts.append(t)
            }
            let text = texts.joined(separator: isJSON ? "" : "&")
            let media = ct.map { $0.split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces).lowercased() ?? "" }
            if ct == nil || media == "application/x-www-form-urlencoded" && ct?.contains(";") == false {
                if let fields = Self.formFields(text) {
                    let reencoded = fields.map { FormEncoding.encode($0.name) + "=" + FormEncoding.encode($0.value) }.joined(separator: "&")
                    if reencoded != text {
                        note(.changed, data[0].argument, "body",
                             "form fields are encoded again when sent: '\(text)' is sent as '\(reencoded)'")
                    }
                    return .formURLEncoded(fields)
                }
                return .raw(content: text, contentType: "application/x-www-form-urlencoded")
            }
            if ct?.lowercased() == "application/json" { return .json(text) }
            return .raw(content: text, contentType: ct)
        }

        /// The file of `@file` data, nil for literal data.
        func filePath(_ piece: DataPiece) -> String? {
            switch piece.kind {
            case .ascii, .binary, .json: piece.text.hasPrefix("@") ? String(piece.text.dropFirst()) : nil
            case .raw, .urlencode: nil
            }
        }

        /// The bytes curl sends for one piece (nil when it reads a file).
        mutating func encodedPiece(_ piece: DataPiece) -> String? {
            switch piece.kind {
            case .ascii, .binary, .json:
                if piece.text.hasPrefix("@") {
                    note(.dropped, piece.argument, "data \(piece.text)", "files cannot be added to the URL query")
                    return nil
                }
                return piece.text
            case .raw: return piece.text
            case .urlencode:
                // `content`, `=content`, `name=content`, `@file`, `name@file`.
                let t = piece.text
                if let eq = t.firstIndex(of: "="), !t[..<eq].contains("@") {
                    let name = String(t[..<eq])
                    let value = VariableResolver.percentEncode(String(t[t.index(after: eq)...]))
                    return name.isEmpty ? value : name + "=" + value
                }
                if t.contains("@") {
                    note(.dropped, piece.argument, "data \(t)", "--data-urlencode with a file is not imported")
                    return nil
                }
                return VariableResolver.percentEncode(t)
            }
        }

        /// Removes the last Content-Type header (and any others) and returns its value.
        func takeContentType(_ rows: inout [Parameter]) -> String? {
            let found = rows.last { $0.name.lowercased() == "content-type" }?.value
            rows.removeAll { $0.name.lowercased() == "content-type" }
            return found
        }

        /// `a=1&b=x+y` as decoded fields, or nil when a segment has no `=`.
        static func formFields(_ text: String) -> [Parameter]? {
            if text.isEmpty { return nil }
            var out: [Parameter] = []
            for seg in text.split(separator: "&", omittingEmptySubsequences: true) {
                guard let eq = seg.firstIndex(of: "=") else { return nil }
                out.append(Parameter(name: URLQuery.decode(String(seg[..<eq])), value: URLQuery.decode(String(seg[seg.index(after: eq)...]))))
            }
            return out.isEmpty ? nil : out
        }
    }
}

/// `application/x-www-form-urlencoded` encoding as Specly's transport writes it: unreserved `A-Z a-z 0-9 * - . _`,
/// space as `+`, everything else `%XX`.
enum FormEncoding {
    static func encode(_ s: String) -> String {
        var out = ""
        for b in s.utf8 {
            switch b {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "*"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"):
                out.append(Character(Unicode.Scalar(b)))
            case UInt8(ascii: " "):
                out.append("+")
            default:
                let hex = String(b, radix: 16, uppercase: true)
                out += "%" + (hex.count == 1 ? "0" + hex : hex)
            }
        }
        return out
    }
}
