// Replaces App/Specly/Live/UploadContractTEMP.swift once worker-0's upload contract (SPE-7JT2DM) is merged.
import Foundation
import SpeclyAuth
import SpeclyCore
import SpeclyHTTP

/// The four places the app reads the upload contract.
enum UploadBridge {
    /// Bytes sent so far for a progress event of the user's request, nil for other events.
    static func progress(_ event: AuthEvent) -> (sent: Int64, total: Int64?)? {
        if case let .transport(.uploadProgress(progress)) = event { return (progress.sent, progress.total) }
        return nil
    }

    /// The body size actually sent and whether `SentRequest.body` keeps only its start.
    static func bodySize(_ sent: SentRequest) -> (size: Int64, truncated: Bool) { (sent.bodySize, sent.bodyTruncated) }

    /// The file path a body file error is about, as written in the request.
    static func path(of error: TransportError) -> String? { error.path }

    /// The content type for a file name, for display and prefill.
    static func guessContentType(path: String) -> String { ContentTypes.guess(path: path) }
}
