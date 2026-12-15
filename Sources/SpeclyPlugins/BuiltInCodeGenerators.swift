import Foundation
import SpeclyCore

/// First-party bundled Code Generators pack (`dev.specly.code-generators`).
///
/// Generates clean, idiomatic client snippets for cURL, JavaScript (`fetch`), Node.js (`axios`),
/// Python (`requests`), Go (`net/http`), and Swift (`URLSession`).
public enum BuiltInCodeGenerators {
    public static let pluginID = "dev.specly.code-generators"

    public static let manifest = PluginManifest(
        id: pluginID,
        name: "Code Generators Pack",
        version: "1.0.0",
        description: "Generate ready-to-run snippets for cURL, fetch, axios, Python requests, Go net/http, and Swift URLSession.",
        author: "Specly",
        kind: .builtInExtension,
        capabilities: [.codeGenerator],
        codeGenerators: [
            CodeGeneratorDescriptor(id: "curl", name: "cURL", language: "Shell", syntax: "bash"),
            CodeGeneratorDescriptor(id: "js-fetch", name: "JavaScript (fetch)", language: "JavaScript", syntax: "javascript"),
            CodeGeneratorDescriptor(id: "node-axios", name: "Node.js (axios)", language: "JavaScript", syntax: "javascript"),
            CodeGeneratorDescriptor(id: "python-requests", name: "Python (requests)", language: "Python", syntax: "python"),
            CodeGeneratorDescriptor(id: "go-http", name: "Go (net/http)", language: "Go", syntax: "go"),
            CodeGeneratorDescriptor(id: "swift-urlsession", name: "Swift (URLSession)", language: "Swift", syntax: "swift"),
        ]
    )

    /// Generates source code for one of the built-in generator IDs, or returns `nil` if unknown.
    public static func generate(generatorID: String, request: CodeGenRequest) -> String? {
        switch generatorID {
        case "curl":
            return generateCurl(request)
        case "js-fetch":
            return generateJSFetch(request)
        case "node-axios":
            return generateNodeAxios(request)
        case "python-requests":
            return generatePythonRequests(request)
        case "go-http":
            return generateGoHTTP(request)
        case "swift-urlsession":
            return generateSwiftURLSession(request)
        default:
            return nil
        }
    }

    // MARK: - 1. cURL

    public static func generateCurl(_ request: CodeGenRequest) -> String {
        let method = request.method.uppercased()
        var args: [String] = []

        let hasBody = hasRequestBody(request)
        let impliedMethod = hasBody ? "POST" : "GET"

        if method == "HEAD" && !hasBody {
            args.append("--head")
        } else if method != impliedMethod {
            args.append("-X \(shellQuote(method))")
        }

        if request.url.contains(where: { "[]{}".contains($0) }) {
            args.append("--globoff")
        }

        let headers = effectiveHeaders(for: request, includeFormContentType: true, includeMultipartContentType: false)
        for header in headers {
            let line = header.value.isEmpty ? "\(header.name);" : "\(header.name): \(header.value)"
            args.append("-H \(shellQuote(line))")
        }

        if let parts = request.multipartParts, !parts.isEmpty {
            for part in parts {
                if let filePath = part.filePath {
                    var spec = "\(part.name)=@\(filePath)"
                    if let filename = part.filename, !filename.isEmpty {
                        spec += ";filename=\(filename)"
                    }
                    if let ct = part.contentType, !ct.isEmpty {
                        spec += ";type=\(ct)"
                    }
                    args.append("-F \(shellQuote(spec))")
                } else {
                    let val = part.value ?? ""
                    if let ct = part.contentType, !ct.isEmpty {
                        args.append("-F \(shellQuote("\(part.name)=\(val);type=\(ct)"))")
                    } else {
                        args.append("--form-string \(shellQuote("\(part.name)=\(val)"))")
                    }
                }
            }
        } else if let fields = request.formFields, !fields.isEmpty {
            for field in fields {
                args.append("--data-urlencode \(shellQuote("\(field.name)=\(field.value)"))")
            }
        } else if let filePath = request.filePath, !filePath.isEmpty {
            args.append("--data-binary \(shellQuote("@\(filePath)"))")
        } else if let body = request.body, !body.isEmpty {
            args.append("--data-raw \(shellQuote(body))")
        }

        let first = "curl \(shellQuote(request.url))"
        if args.isEmpty {
            return first
        }
        return ([first] + args).joined(separator: " \\\n  ")
    }

    // MARK: - 2. JavaScript (fetch)

    public static func generateJSFetch(_ request: CodeGenRequest) -> String {
        let method = request.method.uppercased()
        let headers = effectiveHeaders(for: request, includeFormContentType: true, includeMultipartContentType: false)
        var lines: [String] = []
        var bodyExpr: String? = nil

        if let parts = request.multipartParts, !parts.isEmpty {
            lines.append("const formData = new FormData();")
            for part in parts {
                if let filePath = part.filePath {
                    lines.append("// Attach file from \(filePath)")
                    lines.append("formData.append(\(jsString(part.name)), new Blob([]), \(jsString(part.filename ?? lastPathComponent(filePath))));")
                } else {
                    lines.append("formData.append(\(jsString(part.name)), \(jsString(part.value ?? "")));")
                }
            }
            lines.append("")
            bodyExpr = "formData"
        } else if let fields = request.formFields, !fields.isEmpty {
            lines.append("const params = new URLSearchParams();")
            for field in fields {
                lines.append("params.append(\(jsString(field.name)), \(jsString(field.value)));")
            }
            lines.append("")
            bodyExpr = "params"
        } else if let filePath = request.filePath, !filePath.isEmpty {
            lines.append("// Read binary file from \(filePath)")
            lines.append("const fileBody = new Blob([]);")
            lines.append("")
            bodyExpr = "fileBody"
        } else if let body = request.body, !body.isEmpty {
            if isJSONContentType(request.contentType), let formatted = formattedJSON(body) {
                lines.append("const payload = \(formatted);")
                lines.append("")
                bodyExpr = "JSON.stringify(payload)"
            } else {
                bodyExpr = jsString(body)
            }
        }

        lines.append("const response = await fetch(\(jsString(request.url)), {")
        lines.append("  method: \(jsString(method)),")
        if !headers.isEmpty {
            lines.append("  headers: {")
            for (idx, header) in headers.enumerated() {
                let comma = idx < headers.count - 1 ? "," : ""
                lines.append("    \(jsString(header.name)): \(jsString(header.value))\(comma)")
            }
            lines.append("  },")
        }
        if let bodyExpr {
            lines.append("  body: \(bodyExpr),")
        }
        lines.append("});")
        lines.append("")
        lines.append("if (!response.ok) {")
        lines.append("  throw new Error(`HTTP ${response.status}: ${await response.text()}`);")
        lines.append("}")
        lines.append("const data = await response.text();")
        lines.append("console.log(data);")

        return lines.joined(separator: "\n")
    }

    // MARK: - 3. Node.js (axios)

    public static func generateNodeAxios(_ request: CodeGenRequest) -> String {
        let method = request.method.lowercased()
        let headers = effectiveHeaders(for: request, includeFormContentType: true, includeMultipartContentType: false)
        var lines: [String] = ["import axios from \"axios\";"]
        var dataExpr: String? = nil

        if let parts = request.multipartParts, !parts.isEmpty {
            lines.append("import FormData from \"form-data\";")
            if parts.contains(where: { $0.filePath != nil }) {
                lines.append("import fs from \"node:fs\";")
            }
            lines.append("")
            lines.append("const data = new FormData();")
            for part in parts {
                if let filePath = part.filePath {
                    lines.append("data.append(\(jsString(part.name)), fs.createReadStream(\(jsString(filePath))));")
                } else {
                    lines.append("data.append(\(jsString(part.name)), \(jsString(part.value ?? "")));")
                }
            }
            dataExpr = "data"
        } else if let fields = request.formFields, !fields.isEmpty {
            lines.append("")
            lines.append("const data = new URLSearchParams({")
            for (idx, field) in fields.enumerated() {
                let comma = idx < fields.count - 1 ? "," : ""
                lines.append("  \(jsString(field.name)): \(jsString(field.value))\(comma)")
            }
            lines.append("});")
            dataExpr = "data"
        } else if let filePath = request.filePath, !filePath.isEmpty {
            lines.append("import fs from \"node:fs\";")
            lines.append("")
            lines.append("const data = fs.createReadStream(\(jsString(filePath)));")
            dataExpr = "data"
        } else if let body = request.body, !body.isEmpty {
            lines.append("")
            if isJSONContentType(request.contentType), let formatted = formattedJSON(body) {
                lines.append("const data = \(formatted);")
                dataExpr = "data"
            } else {
                dataExpr = jsString(body)
            }
        }

        lines.append("")
        lines.append("const response = await axios.request({")
        lines.append("  method: \(jsString(method)),")
        lines.append("  url: \(jsString(request.url)),")
        if !headers.isEmpty {
            lines.append("  headers: {")
            for (idx, header) in headers.enumerated() {
                let comma = idx < headers.count - 1 ? "," : ""
                lines.append("    \(jsString(header.name)): \(jsString(header.value))\(comma)")
            }
            lines.append("  },")
        }
        if let dataExpr {
            lines.append("  data: \(dataExpr),")
        }
        lines.append("});")
        lines.append("")
        lines.append("console.log(response.status, response.data);")

        return lines.joined(separator: "\n")
    }

    // MARK: - 4. Python (requests)

    public static func generatePythonRequests(_ request: CodeGenRequest) -> String {
        let method = request.method.uppercased()
        let headers = effectiveHeaders(for: request, includeFormContentType: false, includeMultipartContentType: false)
        var lines: [String] = ["import requests", ""]
        lines.append("url = \(pyString(request.url))")

        if !headers.isEmpty {
            lines.append("headers = {")
            for header in headers {
                lines.append("    \(pyString(header.name)): \(pyString(header.value)),")
            }
            lines.append("}")
        }

        var bodyArg: String? = nil
        var filesArg: String? = nil

        if let parts = request.multipartParts, !parts.isEmpty {
            let textParts = parts.filter { $0.filePath == nil }
            let fileParts = parts.filter { $0.filePath != nil }
            if !textParts.isEmpty {
                lines.append("data = {")
                for part in textParts {
                    lines.append("    \(pyString(part.name)): \(pyString(part.value ?? "")),")
                }
                lines.append("}")
                bodyArg = "data=data"
            }
            if !fileParts.isEmpty {
                lines.append("files = {")
                for part in fileParts {
                    let path = part.filePath ?? ""
                    let filename = part.filename ?? lastPathComponent(path)
                    if let ct = part.contentType, !ct.isEmpty {
                        lines.append("    \(pyString(part.name)): (\(pyString(filename)), open(\(pyString(path)), \"rb\"), \(pyString(ct))),")
                    } else {
                        lines.append("    \(pyString(part.name)): (\(pyString(filename)), open(\(pyString(path)), \"rb\")),")
                    }
                }
                lines.append("}")
                filesArg = "files=files"
            }
        } else if let fields = request.formFields, !fields.isEmpty {
            lines.append("data = {")
            for field in fields {
                lines.append("    \(pyString(field.name)): \(pyString(field.value)),")
            }
            lines.append("}")
            bodyArg = "data=data"
        } else if let filePath = request.filePath, !filePath.isEmpty {
            lines.append("with open(\(pyString(filePath)), \"rb\") as handle:")
            lines.append("    payload = handle.read()")
            bodyArg = "data=payload"
        } else if let body = request.body, !body.isEmpty {
            if isJSONContentType(request.contentType), let pyLiteral = pythonJSONLiteral(body) {
                lines.append("payload = \(pyLiteral)")
                bodyArg = "json=payload"
            } else {
                lines.append("payload = \(pyString(body))")
                bodyArg = "data=payload"
            }
        }

        lines.append("")
        var callArgs: [String] = [pyString(method), "url"]
        if !headers.isEmpty { callArgs.append("headers=headers") }
        if let bodyArg { callArgs.append(bodyArg) }
        if let filesArg { callArgs.append(filesArg) }
        callArgs.append("timeout=30")

        lines.append("response = requests.request(")
        for (idx, arg) in callArgs.enumerated() {
            let comma = idx < callArgs.count - 1 ? "," : ""
            lines.append("    \(arg)\(comma)")
        }
        lines.append(")")
        lines.append("response.raise_for_status()")
        lines.append("print(response.status_code, response.text)")

        return lines.joined(separator: "\n")
    }

    // MARK: - 5. Go (net/http)

    public static func generateGoHTTP(_ request: CodeGenRequest) -> String {
        let method = request.method.uppercased()
        let headers = effectiveHeaders(for: request, includeFormContentType: true, includeMultipartContentType: false)

        var imports: [String] = ["fmt", "io", "net/http"]
        var bodySetup: [String] = []
        var bodyReader = "nil"
        var extraContentTypeExpr: String? = nil

        if let parts = request.multipartParts, !parts.isEmpty {
            imports.append(contentsOf: ["bytes", "mime/multipart"])
            if parts.contains(where: { $0.filePath != nil }) {
                imports.append("os")
            }
            bodySetup.append("\tvar body bytes.Buffer")
            bodySetup.append("\twriter := multipart.NewWriter(&body)")
            for (index, part) in parts.enumerated() {
                if let filePath = part.filePath {
                    let filename = part.filename ?? lastPathComponent(filePath)
                    bodySetup.append("\tfile\(index), err := os.Open(\(goString(filePath)))")
                    bodySetup.append("\tif err != nil {")
                    bodySetup.append("\t\tpanic(err)")
                    bodySetup.append("\t}")
                    bodySetup.append("\tdefer file\(index).Close()")
                    bodySetup.append("\tpart\(index), err := writer.CreateFormFile(\(goString(part.name)), \(goString(filename)))")
                    bodySetup.append("\tif err != nil {")
                    bodySetup.append("\t\tpanic(err)")
                    bodySetup.append("\t}")
                    bodySetup.append("\tif _, err := io.Copy(part\(index), file\(index)); err != nil {")
                    bodySetup.append("\t\tpanic(err)")
                    bodySetup.append("\t}")
                } else {
                    bodySetup.append("\t_ = writer.WriteField(\(goString(part.name)), \(goString(part.value ?? "")))")
                }
            }
            bodySetup.append("\t_ = writer.Close()")
            bodyReader = "&body"
            extraContentTypeExpr = "writer.FormDataContentType()"
        } else if let fields = request.formFields, !fields.isEmpty {
            imports.append(contentsOf: ["net/url", "strings"])
            bodySetup.append("\tform := url.Values{}")
            for field in fields {
                bodySetup.append("\tform.Add(\(goString(field.name)), \(goString(field.value)))")
            }
            bodySetup.append("\tpayload := strings.NewReader(form.Encode())")
            bodyReader = "payload"
        } else if let filePath = request.filePath, !filePath.isEmpty {
            imports.append("os")
            bodySetup.append("\tpayload, err := os.Open(\(goString(filePath)))")
            bodySetup.append("\tif err != nil {")
            bodySetup.append("\t\tpanic(err)")
            bodySetup.append("\t}")
            bodySetup.append("\tdefer payload.Close()")
            bodyReader = "payload"
        } else if let body = request.body, !body.isEmpty {
            imports.append("strings")
            bodySetup.append("\tpayload := strings.NewReader(\(goString(body)))")
            bodyReader = "payload"
        }

        let sortedImports = Array(Set(imports)).sorted()
        var lines: [String] = ["package main", "", "import ("]
        for imp in sortedImports {
            lines.append("\t\"\(imp)\"")
        }
        lines.append(")")
        lines.append("")
        lines.append("func main() {")
        lines.append(contentsOf: bodySetup)
        lines.append("\treq, err := http.NewRequest(\(goString(method)), \(goString(request.url)), \(bodyReader))")
        lines.append("\tif err != nil {")
        lines.append("\t\tpanic(err)")
        lines.append("\t}")
        for header in headers {
            lines.append("\treq.Header.Set(\(goString(header.name)), \(goString(header.value)))")
        }
        if let extraContentTypeExpr {
            lines.append("\treq.Header.Set(\"Content-Type\", \(extraContentTypeExpr))")
        }
        lines.append("")
        lines.append("\tresp, err := http.DefaultClient.Do(req)")
        lines.append("\tif err != nil {")
        lines.append("\t\tpanic(err)")
        lines.append("\t}")
        lines.append("\tdefer resp.Body.Close()")
        lines.append("")
        lines.append("\trespBody, err := io.ReadAll(resp.Body)")
        lines.append("\tif err != nil {")
        lines.append("\t\tpanic(err)")
        lines.append("\t}")
        lines.append("\tfmt.Printf(\"%d %s\\n\", resp.StatusCode, string(respBody))")
        lines.append("}")

        return lines.joined(separator: "\n")
    }

    // MARK: - 6. Swift (URLSession)

    public static func generateSwiftURLSession(_ request: CodeGenRequest) -> String {
        let method = request.method.uppercased()
        let headers = effectiveHeaders(for: request, includeFormContentType: true, includeMultipartContentType: false)

        var lines: [String] = [
            "import Foundation",
            "",
            "guard let url = URL(string: \(swiftString(request.url))) else {",
            "    fatalError(\"Invalid URL\")",
            "}",
            "",
            "var request = URLRequest(url: url)",
            "request.httpMethod = \(swiftString(method))",
        ]

        for header in headers {
            lines.append("request.setValue(\(swiftString(header.value)), forHTTPHeaderField: \(swiftString(header.name)))")
        }

        if let parts = request.multipartParts, !parts.isEmpty {
            lines.append("let boundary = \"Boundary-\\(UUID().uuidString)\"")
            lines.append("request.setValue(\"multipart/form-data; boundary=\\(boundary)\", forHTTPHeaderField: \"Content-Type\")")
            lines.append("var bodyData = Data()")
            for part in parts {
                lines.append("bodyData.append(Data(\"--\\(boundary)\\r\\n\".utf8))")
                if let filePath = part.filePath {
                    let filename = part.filename ?? lastPathComponent(filePath)
                    let ct = part.contentType ?? "application/octet-stream"
                    lines.append("bodyData.append(Data(\"Content-Disposition: form-data; name=\\\"\(escapeSwiftInner(part.name))\\\"; filename=\\\"\(escapeSwiftInner(filename))\\\"\\r\\n\".utf8))")
                    lines.append("bodyData.append(Data(\"Content-Type: \(escapeSwiftInner(ct))\\r\\n\\r\\n\".utf8))")
                    lines.append("bodyData.append(try Data(contentsOf: URL(fileURLWithPath: \(swiftString(filePath)))))")
                    lines.append("bodyData.append(Data(\"\\r\\n\".utf8))")
                } else {
                    lines.append("bodyData.append(Data(\"Content-Disposition: form-data; name=\\\"\(escapeSwiftInner(part.name))\\\"\\r\\n\\r\\n\".utf8))")
                    lines.append("bodyData.append(Data(\(swiftString((part.value ?? "") + "\r\n")).utf8))")
                }
            }
            lines.append("bodyData.append(Data(\"--\\(boundary)--\\r\\n\".utf8))")
            lines.append("request.httpBody = bodyData")
        } else if let fields = request.formFields, !fields.isEmpty {
            lines.append("var formComponents = URLComponents()")
            lines.append("formComponents.queryItems = [")
            for field in fields {
                lines.append("    URLQueryItem(name: \(swiftString(field.name)), value: \(swiftString(field.value))),")
            }
            lines.append("]")
            lines.append("request.httpBody = Data((formComponents.percentEncodedQuery ?? \"\").utf8)")
        } else if let filePath = request.filePath, !filePath.isEmpty {
            lines.append("request.httpBody = try Data(contentsOf: URL(fileURLWithPath: \(swiftString(filePath))))")
        } else if let body = request.body, !body.isEmpty {
            lines.append("let bodyText = \(swiftString(body))")
            lines.append("request.httpBody = Data(bodyText.utf8)")
        }

        lines.append("")
        lines.append("let (data, response) = try await URLSession.shared.data(for: request)")
        lines.append("let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0")
        lines.append("print(statusCode, String(decoding: data, as: UTF8.self))")

        return lines.joined(separator: "\n")
    }

    // MARK: - Helpers

    private static func hasRequestBody(_ request: CodeGenRequest) -> Bool {
        if let body = request.body, !body.isEmpty { return true }
        if let form = request.formFields, !form.isEmpty { return true }
        if let multi = request.multipartParts, !multi.isEmpty { return true }
        if let file = request.filePath, !file.isEmpty { return true }
        return false
    }

    private static func effectiveHeaders(
        for request: CodeGenRequest,
        includeFormContentType: Bool,
        includeMultipartContentType: Bool
    ) -> [CodeGenKeyValue] {
        var headers = request.headers
        let hasCT = headers.contains { $0.name.caseInsensitiveCompare("Content-Type") == .orderedSame }
        if !hasCT, let ct = request.contentType, !ct.isEmpty {
            let lower = ct.lowercased()
            if lower.hasPrefix("multipart/") && !includeMultipartContentType {
                return headers
            }
            if lower.hasPrefix("application/x-www-form-urlencoded") && !includeFormContentType {
                return headers
            }
            if hasRequestBody(request) {
                headers.append(CodeGenKeyValue(name: "Content-Type", value: ct))
            }
        }
        return headers
    }

    private static func isJSONContentType(_ contentType: String?) -> Bool {
        guard let ct = contentType?.lowercased() else { return false }
        let media = ct.split(separator: ";").first?.trimmingCharacters(in: .whitespaces) ?? ct
        return media == "application/json" || media.hasSuffix("+json")
    }

    private static func formattedJSON(_ raw: String) -> String? {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else {
            return nil
        }
        return String(decoding: pretty, as: UTF8.self)
    }

    private static func pythonJSONLiteral(_ raw: String) -> String? {
        guard let node = try? JSONNode.parseJSON(raw) else { return nil }
        return renderPythonNode(node, indent: 0)
    }

    private static func renderPythonNode(_ node: JSONNode, indent: Int) -> String {
        let pad = String(repeating: " ", count: indent)
        let innerPad = String(repeating: " ", count: indent + 4)
        switch node {
        case .null:
            return "None"
        case let .bool(v):
            return v ? "True" : "False"
        case let .int(i):
            return String(i)
        case let .double(d):
            return String(d)
        case let .string(s):
            return pyString(s)
        case let .array(items):
            if items.isEmpty { return "[]" }
            let rendered = items.map { "\(innerPad)\(renderPythonNode($0, indent: indent + 4))" }
            return "[\n" + rendered.joined(separator: ",\n") + "\n\(pad)]"
        case let .object(obj):
            if obj.members.isEmpty { return "{}" }
            let rendered = obj.members.map { member in
                "\(innerPad)\(pyString(member.key)): \(renderPythonNode(member.value, indent: indent + 4))"
            }
            return "{\n" + rendered.joined(separator: ",\n") + "\n\(pad)}"
        }
    }

    private static func lastPathComponent(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "upload.bin" }
        return URL(fileURLWithPath: trimmed).lastPathComponent
    }

    static func shellQuote(_ value: String) -> String {
        if value.isEmpty { return "''" }
        let safe = value.unicodeScalars.allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z")
                || (scalar >= "A" && scalar <= "Z")
                || (scalar >= "0" && scalar <= "9")
                || "-_./:@%+=,".unicodeScalars.contains(scalar)
        }
        if safe { return value }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func jsString(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04X", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
        return out
    }

    static func pyString(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\x%02x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
        return out
    }

    static func goString(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\x%02x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
        return out
    }

    static func swiftString(_ value: String) -> String {
        "\"" + escapeSwiftInner(value) + "\""
    }

    private static func escapeSwiftInner(_ value: String) -> String {
        var out = ""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u{%X}", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out
    }
}
