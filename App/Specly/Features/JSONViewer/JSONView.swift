import AppKit
import SwiftUI

/// SwiftUI wrapper for the AppKit JSON viewer.
struct JSONView: NSViewRepresentable {
    let document: JSONDocument
    /// When set, the viewer scrolls this line into view after loading.
    var revealLine: Int?

    func makeNSView(context: Context) -> NSScrollView {
        JSONTextView.makeScrollView()
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? JSONTextView else { return }
        let isNew = textView.document?.id != document.id
        textView.show(document)
        if isNew, let revealLine {
            textView.reveal(line: revealLine)
        }
    }
}
