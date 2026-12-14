import AppKit
import ImageIO
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Detects previewable HTTP response media types from `Content-Type` headers and payload magic bytes.
enum ResponsePreviewKind: Equatable, Hashable, Sendable {
    case html
    case image(format: String)
    case svg
    case pdf

    /// True for binary media where JSON/text Pretty printing does not apply, so Preview should be default.
    var prefersPreviewByDefault: Bool {
        switch self {
        case .image, .pdf: true
        case .html, .svg: false
        }
    }

    var badgeTitle: String {
        switch self {
        case .html: "HTML"
        case .image(let format): format
        case .svg: "SVG"
        case .pdf: "PDF"
        }
    }

    var suggestedFileExtension: String {
        switch self {
        case .html: "html"
        case .svg: "svg"
        case .pdf: "pdf"
        case .image(let format):
            switch format.lowercased() {
            case "jpeg": "jpg"
            case "png", "gif", "webp", "tiff", "bmp", "ico", "heic", "avif": format.lowercased()
            default: "img"
            }
        }
    }

    var utType: UTType? {
        switch self {
        case .html: .html
        case .svg: .svg
        case .pdf: .pdf
        case .image(let format):
            switch format.lowercased() {
            case "png": .png
            case "jpeg": .jpeg
            case "gif": .gif
            case "webp": .webP
            case "tiff": .tiff
            case "bmp": .bmp
            case "ico": .ico
            case "heic": .heic
            default: .image
            }
        }
    }

    /// Detects preview kind from `Content-Type`, raw bytes (magic numbers), or text prefix.
    static func detect(contentType: String?, data: Data?, text: String?) -> ResponsePreviewKind? {
        let mime = normalizedMimeType(contentType)

        if let mime {
            switch mime {
            case "text/html", "application/xhtml+xml":
                return .html
            case "image/svg+xml":
                return .svg
            case "application/pdf":
                return .pdf
            case "image/png":
                return .image(format: "PNG")
            case "image/jpeg", "image/jpg":
                return .image(format: "JPEG")
            case "image/gif":
                return .image(format: "GIF")
            case "image/webp":
                return .image(format: "WEBP")
            case "image/tiff":
                return .image(format: "TIFF")
            case "image/bmp", "image/x-ms-bmp":
                return .image(format: "BMP")
            case "image/x-icon", "image/vnd.microsoft.icon":
                return .image(format: "ICO")
            case "image/heic", "image/heif":
                return .image(format: "HEIC")
            case "image/avif":
                return .image(format: "AVIF")
            default:
                if mime.hasPrefix("image/") {
                    let sub = mime.dropFirst("image/".count).uppercased()
                    return .image(format: sub.isEmpty ? "Image" : String(sub))
                }
            }
        }

        // Magic bytes inspection when Content-Type is omitted or generic (for example octet-stream).
        if let data, !data.isEmpty, let magic = detectFromMagicBytes(data) {
            return magic
        }

        // Text sniffing only when Content-Type is missing or generic text/xml/octet-stream.
        let canSniffText = mime == nil
            || mime == "application/octet-stream"
            || mime == "text/plain"
            || mime == "application/xml"
            || mime == "text/xml"
        if canSniffText {
            let sampleText: String? = text ?? data.flatMap { String(data: $0.prefix(2048), encoding: .utf8) }
            if let sampleText {
                let prefix = sampleText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(512).lowercased()
                if prefix.hasPrefix("<!doctype html") || prefix.hasPrefix("<html") {
                    return .html
                }
                if prefix.hasPrefix("<svg") || (prefix.hasPrefix("<?xml") && prefix.contains("<svg")) {
                    return .svg
                }
            }
        }

        return nil
    }

    private static func normalizedMimeType(_ header: String?) -> String? {
        guard let header else { return nil }
        let base = header.split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let base, !base.isEmpty else { return nil }
        return base
    }

    private static func detectFromMagicBytes(_ data: Data) -> ResponsePreviewKind? {
        let bytes = [UInt8](data.prefix(16))
        guard bytes.count >= 4 else { return nil }

        // PDF: %PDF-
        if bytes.count >= 5, bytes[0] == 0x25, bytes[1] == 0x50, bytes[2] == 0x44, bytes[3] == 0x46, bytes[4] == 0x2D {
            return .pdf
        }
        // PNG: 89 50 4E 47 0D 0A 1A 0A
        if bytes.count >= 8,
           bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47,
           bytes[4] == 0x0D, bytes[5] == 0x0A, bytes[6] == 0x1A, bytes[7] == 0x0A
        {
            return .image(format: "PNG")
        }
        // JPEG: FF D8 FF
        if bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return .image(format: "JPEG")
        }
        // GIF: GIF87a / GIF89a
        if bytes.count >= 6,
           bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x38,
           (bytes[4] == 0x37 || bytes[4] == 0x39), bytes[5] == 0x61
        {
            return .image(format: "GIF")
        }
        // WebP: RIFF....WEBP
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50
        {
            return .image(format: "WEBP")
        }
        // TIFF: II*\0 or MM\0*
        if (bytes[0] == 0x49 && bytes[1] == 0x49 && bytes[2] == 0x2A && bytes[3] == 0x00)
            || (bytes[0] == 0x4D && bytes[1] == 0x4D && bytes[2] == 0x00 && bytes[3] == 0x2A)
        {
            return .image(format: "TIFF")
        }
        // BMP: BM
        if bytes[0] == 0x42, bytes[1] == 0x4D {
            return .image(format: "BMP")
        }
        // ICO: 00 00 01 00
        if bytes[0] == 0x00, bytes[1] == 0x00, bytes[2] == 0x01, bytes[3] == 0x00 {
            return .image(format: "ICO")
        }
        return nil
    }
}

/// Renders HTML, raster images, SVG, and PDF responses natively using built-in macOS frameworks.
struct ResponsePreviewView: View {
    let kind: ResponsePreviewKind
    let data: Data
    var contentType: String? = nil

    var body: some View {
        switch kind {
        case .html:
            HTMLResponsePreview(data: data)
        case .image(let format):
            ImageResponsePreview(data: data, format: format)
        case .svg:
            SVGResponsePreview(data: data)
        case .pdf:
            PDFResponsePreview(data: data)
        }
    }

    @MainActor
    static func saveCopy(data: Data, kind: ResponsePreviewKind) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "response.\(kind.suggestedFileExtension)"
        if let utType = kind.utType {
            panel.allowedContentTypes = [utType]
        }
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - HTML Preview

private struct HTMLResponsePreview: View {
    let data: Data

    @State private var allowJavaScript = false
    @State private var blockedURL: URL?
    @State private var reloadNonce = 0

    private var htmlString: String? {
        String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
    }

    var body: some View {
        VStack(spacing: 0) {
            previewStrip {
                TagBadge(text: "HTML", tone: .neutral)
                Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file))
                    .font(Typo.digits(11))
                    .foregroundStyle(Palette.muted.color)
                Text(allowJavaScript ? String(localized: "JavaScript enabled") : String(localized: "Scripts blocked"))
                    .font(Typo.caption)
                    .foregroundStyle(allowJavaScript ? Palette.warn.color : Palette.faint.color)
                Spacer(minLength: Space.s)
                Toggle(isOn: $allowJavaScript) {
                    Text("Allow JS")
                        .font(Typo.caption.weight(.medium))
                        .foregroundStyle(Palette.ink.color)
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .help(String(localized: "JavaScript is disabled by default for safety. Enable only for trusted responses."))

                Button {
                    blockedURL = nil
                    reloadNonce += 1
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.specly(.secondary, size: .small))
                .help(String(localized: "Reload HTML preview"))
                .accessibilityLabel(String(localized: "Reload preview"))

                Button {
                    ResponsePreviewView.saveCopy(data: data, kind: .html)
                } label: {
                    Label(String(localized: "Save Copy…"), systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.specly(.secondary, size: .small))
                .help(String(localized: "Save response HTML to disk"))
            }

            if let blockedURL {
                HStack(spacing: Space.s) {
                    Image(systemName: "hand.raised")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.warn.color)
                    Text(verbatim: String(localized: "Blocked external navigation to \(blockedURL.host ?? blockedURL.absoluteString)"))
                        .font(Typo.caption)
                        .foregroundStyle(Palette.ink.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: Space.s)
                    Button(String(localized: "Open in Browser")) {
                        NSWorkspace.shared.open(blockedURL)
                        self.blockedURL = nil
                    }
                    .buttonStyle(.specly(.secondary, size: .small))
                    Button {
                        self.blockedURL = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Palette.muted.color)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "Dismiss"))
                    .accessibilityLabel(String(localized: "Dismiss notice"))
                }
                .padding(.horizontal, Space.m)
                .padding(.vertical, Space.xs)
                .background(Palette.warnSoft.color)
                Divider().overlay(Palette.line.color)
            }

            if let htmlString, !htmlString.isEmpty {
                SandboxedWebView(
                    html: htmlString,
                    allowJavaScript: allowJavaScript,
                    transparentBackground: false,
                    reloadNonce: reloadNonce,
                    onBlockedNavigation: { url in
                        blockedURL = url
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                CorruptedPreviewFallback(
                    symbol: "doc.text.magnifyingglass",
                    title: String(localized: "Unable to render HTML"),
                    byteCount: data.count,
                    kind: .html,
                    data: data
                )
            }
        }
        .onChange(of: data) { _, _ in
            blockedURL = nil
        }
    }
}

// MARK: - Raster Image Preview

private struct ImageResponsePreview: View {
    let data: Data
    let format: String

    private enum ZoomMode: Equatable {
        case fit
        case scale(CGFloat)
    }

    @State private var zoomMode: ZoomMode = .fit

    private var decoded: (image: NSImage, pixelSize: CGSize)? {
        guard !data.isEmpty, let image = NSImage(data: data) else { return nil }
        let pixelSize = Self.pixelDimensions(data: data, fallback: image.size)
        guard pixelSize.width > 0, pixelSize.height > 0 else { return nil }
        return (image, pixelSize)
    }

    private var currentScale: CGFloat {
        switch zoomMode {
        case .fit: 1.0
        case .scale(let factor): factor
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let decoded {
                previewStrip {
                    TagBadge(text: format, tone: .neutral)
                    Text(verbatim: "\(Int(decoded.pixelSize.width)) × \(Int(decoded.pixelSize.height)) px")
                        .font(Typo.digits(11))
                        .foregroundStyle(Palette.ink.color)
                    Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file))
                        .font(Typo.digits(11))
                        .foregroundStyle(Palette.muted.color)
                    Spacer(minLength: Space.s)

                    ZoomControlBar(
                        isFit: zoomMode == .fit,
                        zoomPercent: zoomMode == .fit ? nil : Int((currentScale * 100).rounded()),
                        onFit: { zoomMode = .fit },
                        onActualSize: { zoomMode = .scale(1.0) },
                        onZoomOut: { stepZoom(by: 1 / 1.25) },
                        onZoomIn: { stepZoom(by: 1.25) }
                    )

                    Button {
                        ResponsePreviewView.saveCopy(data: data, kind: .image(format: format))
                    } label: {
                        Label(String(localized: "Save Copy…"), systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.specly(.secondary, size: .small))
                    .help(String(localized: "Save image copy to disk"))
                }

                ZStack {
                    CheckerboardCanvas()
                    switch zoomMode {
                    case .fit:
                        Image(nsImage: decoded.image)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .padding(Space.l)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    case .scale(let factor):
                        let targetW = max(1, decoded.pixelSize.width * factor)
                        let targetH = max(1, decoded.pixelSize.height * factor)
                        ScrollView([.horizontal, .vertical]) {
                            Image(nsImage: decoded.image)
                                .resizable()
                                .interpolation(factor >= 2 ? .none : .high)
                                .frame(width: targetW, height: targetH)
                                .padding(Space.l)
                                .frame(minWidth: targetW + Space.xl * 2, minHeight: targetH + Space.xl * 2)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            } else {
                CorruptedPreviewFallback(
                    symbol: "photo.badge.exclamationmark",
                    title: String(localized: "Unable to decode image"),
                    byteCount: data.count,
                    kind: .image(format: format),
                    data: data
                )
            }
        }
        .onChange(of: data) { _, _ in
            zoomMode = .fit
        }
    }

    private func stepZoom(by multiplier: CGFloat) {
        let base: CGFloat = switch zoomMode {
        case .fit: 1.0
        case .scale(let factor): factor
        }
        let next = min(8.0, max(0.1, base * multiplier))
        zoomMode = .scale(next)
    }

    private static func pixelDimensions(data: Data, fallback: CGSize) -> CGSize {
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = props[kCGImagePropertyPixelWidth] as? CGFloat,
           let height = props[kCGImagePropertyPixelHeight] as? CGFloat,
           width > 0, height > 0
        {
            return CGSize(width: width, height: height)
        }
        if let rep = NSBitmapImageRep(data: data), rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        }
        return fallback
    }
}

// MARK: - SVG Preview

private struct SVGResponsePreview: View {
    let data: Data

    private enum ZoomMode: Equatable {
        case fit
        case scale(CGFloat)
    }

    @State private var zoomMode: ZoomMode = .fit

    private var validSVGMarkup: String? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.range(of: "<svg", options: .caseInsensitive) != nil else {
            return nil
        }
        return trimmed
    }

    private var wrappedHTML: String? {
        guard let svg = validSVGMarkup else { return nil }
        let css: String
        switch zoomMode {
        case .fit:
            css = """
            html, body {
              margin: 0; padding: 16px; width: 100%; height: 100%; box-sizing: border-box;
              background: transparent; display: flex; align-items: center; justify-content: center;
              overflow: hidden;
            }
            svg {
              max-width: 100%; max-height: 100%; width: auto; height: auto; display: block;
            }
            """
        case .scale(let factor):
            let pct = String(format: "%.3f", factor)
            css = """
            html, body {
              margin: 0; padding: 24px; min-width: 100%; min-height: 100%; box-sizing: border-box;
              background: transparent; display: flex; align-items: center; justify-content: center;
              overflow: auto;
            }
            .svg-stage {
              transform: scale(\(pct));
              transform-origin: center center;
              display: inline-block;
            }
            svg { display: block; }
            """
        }
        return """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline';">
        <style>\(css)</style>
        </head>
        <body><div class="svg-stage">\(svg)</div></body>
        </html>
        """
    }

    var body: some View {
        VStack(spacing: 0) {
            if let html = wrappedHTML {
                previewStrip {
                    TagBadge(text: "SVG", tone: .neutral)
                    Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file))
                        .font(Typo.digits(11))
                        .foregroundStyle(Palette.muted.color)
                    Spacer(minLength: Space.s)

                    ZoomControlBar(
                        isFit: zoomMode == .fit,
                        zoomPercent: {
                            if case .scale(let factor) = zoomMode { return Int((factor * 100).rounded()) }
                            return nil
                        }(),
                        onFit: { zoomMode = .fit },
                        onActualSize: { zoomMode = .scale(1.0) },
                        onZoomOut: { stepZoom(by: 1 / 1.25) },
                        onZoomIn: { stepZoom(by: 1.25) }
                    )

                    Button {
                        ResponsePreviewView.saveCopy(data: data, kind: .svg)
                    } label: {
                        Label(String(localized: "Save Copy…"), systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.specly(.secondary, size: .small))
                    .help(String(localized: "Save SVG copy to disk"))
                }

                ZStack {
                    CheckerboardCanvas()
                    SandboxedWebView(
                        html: html,
                        allowJavaScript: false,
                        transparentBackground: true,
                        reloadNonce: 0,
                        onBlockedNavigation: nil
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            } else {
                CorruptedPreviewFallback(
                    symbol: "photo.badge.exclamationmark",
                    title: String(localized: "Unable to render SVG"),
                    byteCount: data.count,
                    kind: .svg,
                    data: data
                )
            }
        }
        .onChange(of: data) { _, _ in
            zoomMode = .fit
        }
    }

    private func stepZoom(by multiplier: CGFloat) {
        let base: CGFloat = switch zoomMode {
        case .fit: 1.0
        case .scale(let factor): factor
        }
        let next = min(8.0, max(0.2, base * multiplier))
        zoomMode = .scale(next)
    }
}

// MARK: - PDF Preview

private struct PDFResponsePreview: View {
    let data: Data

    enum ZoomCommand: Equatable {
        case fit(Int)
        case zoomIn(Int)
        case zoomOut(Int)
    }

    @State private var zoomCommand: ZoomCommand = .fit(0)
    @State private var commandNonce = 0

    private var document: PDFDocument? {
        guard !data.isEmpty, let doc = PDFDocument(data: data), doc.pageCount > 0 else {
            return nil
        }
        return doc
    }

    var body: some View {
        VStack(spacing: 0) {
            if let document {
                previewStrip {
                    TagBadge(text: "PDF", tone: .neutral)
                    Text(document.pageCount == 1
                         ? String(localized: "1 page")
                         : String(localized: "\(document.pageCount) pages"))
                        .font(Typo.digits(11))
                        .foregroundStyle(Palette.ink.color)
                    Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file))
                        .font(Typo.digits(11))
                        .foregroundStyle(Palette.muted.color)
                    Spacer(minLength: Space.s)

                    HStack(spacing: Space.xs) {
                        Button(String(localized: "Fit")) {
                            commandNonce += 1
                            zoomCommand = .fit(commandNonce)
                        }
                        .buttonStyle(.specly(.secondary, size: .small))
                        .help(String(localized: "Fit PDF page to view"))

                        Button {
                            commandNonce += 1
                            zoomCommand = .zoomOut(commandNonce)
                        } label: {
                            Image(systemName: "minus.magnifyingglass")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(.specly(.secondary, size: .small))
                        .help(String(localized: "Zoom out"))
                        .accessibilityLabel(String(localized: "Zoom out"))

                        Button {
                            commandNonce += 1
                            zoomCommand = .zoomIn(commandNonce)
                        } label: {
                            Image(systemName: "plus.magnifyingglass")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(.specly(.secondary, size: .small))
                        .help(String(localized: "Zoom in"))
                        .accessibilityLabel(String(localized: "Zoom in"))
                    }

                    Button {
                        ResponsePreviewView.saveCopy(data: data, kind: .pdf)
                    } label: {
                        Label(String(localized: "Save Copy…"), systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.specly(.secondary, size: .small))
                    .help(String(localized: "Save PDF copy to disk"))
                }

                NativePDFView(data: data, document: document, zoomCommand: zoomCommand)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                CorruptedPreviewFallback(
                    symbol: "doc.badge.exclamationmark",
                    title: String(localized: "Unable to display PDF"),
                    byteCount: data.count,
                    kind: .pdf,
                    data: data
                )
            }
        }
    }
}

private struct NativePDFView: NSViewRepresentable {
    let data: Data
    let document: PDFDocument
    let zoomCommand: PDFResponsePreview.ZoomCommand

    final class Coordinator {
        var lastDataSignature: Int = 0
        var lastCommand: PDFResponsePreview.ZoomCommand?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.backgroundColor = Palette.codeBackground.nsColor
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        view.backgroundColor = Palette.codeBackground.nsColor
        let sig = data.hashValue ^ data.count
        if context.coordinator.lastDataSignature != sig {
            context.coordinator.lastDataSignature = sig
            view.document = document
            view.autoScales = true
        }
        if context.coordinator.lastCommand != zoomCommand {
            context.coordinator.lastCommand = zoomCommand
            switch zoomCommand {
            case .fit:
                view.autoScales = true
            case .zoomIn:
                view.autoScales = false
                view.zoomIn(nil)
            case .zoomOut:
                view.autoScales = false
                view.zoomOut(nil)
            }
        }
    }
}

// MARK: - Sandboxed WKWebView

private struct SandboxedWebView: NSViewRepresentable {
    let html: String
    let allowJavaScript: Bool
    let transparentBackground: Bool
    let reloadNonce: Int
    let onBlockedNavigation: ((URL) -> Void)?

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var lastHTMLHash: Int = 0
        var lastAllowJS: Bool = false
        var lastReloadNonce: Int = -1
        var onBlockedNavigation: ((URL) -> Void)?

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            let url = navigationAction.request.url
            if navigationAction.navigationType == .other,
               url == nil || url?.scheme == "about" || url?.absoluteString == "about:blank"
            {
                decisionHandler(.allow)
                return
            }
            if let url, url.scheme == "http" || url.scheme == "https" {
                onBlockedNavigation?(url)
            }
            decisionHandler(.cancel)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url, url.scheme == "http" || url.scheme == "https" {
                onBlockedNavigation?(url)
            }
            return nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = allowJavaScript
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        if transparentBackground {
            webView.setValue(false, forKey: "drawsBackground")
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.onBlockedNavigation = onBlockedNavigation
        let htmlHash = html.hashValue ^ html.utf8.count
        let needsReload = context.coordinator.lastHTMLHash != htmlHash
            || context.coordinator.lastAllowJS != allowJavaScript
            || context.coordinator.lastReloadNonce != reloadNonce
        if needsReload {
            context.coordinator.lastHTMLHash = htmlHash
            context.coordinator.lastAllowJS = allowJavaScript
            context.coordinator.lastReloadNonce = reloadNonce
            webView.configuration.defaultWebpagePreferences.allowsContentJavaScript = allowJavaScript
            webView.loadHTMLString(html, baseURL: nil)
        }
    }
}

// MARK: - Shared Preview Building Blocks

private func previewStrip<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    VStack(spacing: 0) {
        HStack(spacing: Space.s) {
            content()
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.xs + 2)
        .background(Palette.codeBackground.color)
        Divider().overlay(Palette.line.color)
    }
}

private struct ZoomControlBar: View {
    let isFit: Bool
    let zoomPercent: Int?
    let onFit: () -> Void
    let onActualSize: () -> Void
    let onZoomOut: () -> Void
    let onZoomIn: () -> Void

    var body: some View {
        HStack(spacing: Space.xs) {
            Button(String(localized: "Fit"), action: onFit)
                .buttonStyle(.specly(isFit ? .secondary : .ghost, size: .small))
                .help(String(localized: "Fit to view"))

            Button("100%", action: onActualSize)
                .buttonStyle(.specly(zoomPercent == 100 ? .secondary : .ghost, size: .small))
                .font(Typo.digits(11, weight: .medium))
                .help(String(localized: "Actual size (100%)"))

            Button(action: onZoomOut) {
                Image(systemName: "minus")
                    .font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(.specly(.secondary, size: .small))
            .help(String(localized: "Zoom out"))
            .accessibilityLabel(String(localized: "Zoom out"))

            if let zoomPercent {
                Text(verbatim: "\(zoomPercent)%")
                    .font(Typo.digits(11, weight: .medium))
                    .foregroundStyle(Palette.muted.color)
                    .frame(minWidth: 38, alignment: .center)
            }

            Button(action: onZoomIn) {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(.specly(.secondary, size: .small))
            .help(String(localized: "Zoom in"))
            .accessibilityLabel(String(localized: "Zoom in"))
        }
    }
}

/// Subtle Light/Dark-aware checkerboard canvas for transparent PNG/GIF/WebP/SVG previews.
private struct CheckerboardCanvas: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { context, size in
            let tile: CGFloat = 10
            let lightA = Color(white: colorScheme == .dark ? 0.13 : 0.96)
            let lightB = Color(white: colorScheme == .dark ? 0.17 : 0.91)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(lightA))

            let cols = Int(ceil(size.width / tile))
            let rows = Int(ceil(size.height / tile))
            var checker = Path()
            for row in 0..<rows {
                for col in 0..<cols where (row + col).isMultiple(of: 2) {
                    checker.addRect(CGRect(x: CGFloat(col) * tile, y: CGFloat(row) * tile, width: tile, height: tile))
                }
            }
            context.fill(checker, with: .color(lightB))
        }
        .accessibilityHidden(true)
    }
}

private struct CorruptedPreviewFallback: View {
    let symbol: String
    let title: String
    let byteCount: Int
    let kind: ResponsePreviewKind
    let data: Data

    var body: some View {
        VStack(spacing: Space.m) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Palette.faint.color)
                .accessibilityHidden(true)
            Text(verbatim: title)
                .font(Typo.heading)
                .foregroundStyle(Palette.ink.color)
            Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file))
                .font(Typo.digits(12))
                .foregroundStyle(Palette.muted.color)
            Button {
                ResponsePreviewView.saveCopy(data: data, kind: kind)
            } label: {
                Label(String(localized: "Save Copy…"), systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.specly(.secondary, size: .small))
        }
        .padding(Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Formats a compact hex + ASCII inspection view for binary responses when the user selects Raw mode.
enum BinaryRawFormatter {
    static func hexPreview(_ data: Data, maxBytes: Int = 4096) -> String {
        guard !data.isEmpty else { return "// Empty binary payload\n" }
        let shown = min(data.count, maxBytes)
        let bytes = [UInt8](data.prefix(shown))
        var lines: [String] = []
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
        if shown < data.count {
            lines.append("// Binary payload: \(sizeText) (\(data.count) bytes) - showing first \(shown) bytes")
        } else {
            lines.append("// Binary payload: \(sizeText) (\(data.count) bytes)")
        }
        lines.append("")

        let rowWidth = 16
        var offset = 0
        while offset < bytes.count {
            let end = min(offset + rowWidth, bytes.count)
            let chunk = bytes[offset..<end]
            let hexPart = chunk.map { String(format: "%02X", $0) }.joined(separator: " ")
            let paddedHex = hexPart.padding(toLength: rowWidth * 3 - 1, withPad: " ", startingAt: 0)
            let asciiPart = chunk.map { byte -> String in
                (byte >= 0x20 && byte <= 0x7E) ? String(UnicodeScalar(byte)) : "."
            }.joined()
            lines.append(String(format: "%08X  %@  |%@|", offset, paddedHex, asciiPart))
            offset += rowWidth
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
