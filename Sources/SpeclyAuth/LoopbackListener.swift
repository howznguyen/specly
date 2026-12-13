// The loopback redirect listener for a browser sign-in (RFC 8252 section 7.3): 127.0.0.1 only, one redirect, then closed.
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix

/// Listens on `127.0.0.1` for the one redirect of a sign-in. Requests to other paths (a favicon) get 404 and the
/// listener keeps waiting. After the redirect it answers a short page and stops accepting.
final class LoopbackListener: Sendable {
    enum Failure: Error { case timedOut }

    /// The port bound (random when started with 0).
    let port: Int
    let path: String
    private let channel: any Channel
    private let box: RedirectBox

    private init(port: Int, path: String, channel: any Channel, box: RedirectBox) {
        self.port = port
        self.path = path
        self.channel = channel
        self.box = box
    }

    /// Binds `127.0.0.1:port` (0: a random free port).
    static func start(port: Int, path: String) async throws -> LoopbackListener {
        let box = RedirectBox(path: path)
        let bootstrap = ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            // A fixed port is bindable again right after the last sign-in (TIME_WAIT); two live listeners still conflict.
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { ch in
                ch.eventLoop.makeCompletedFuture {
                    try ch.pipeline.syncOperations.configureHTTPServerPipeline()
                    try ch.pipeline.syncOperations.addHandler(RedirectHandler(box: box))
                }
            }
        let channel = try await bootstrap.bind(host: "127.0.0.1", port: port).get()
        let bound = channel.localAddress?.port ?? port
        return LoopbackListener(port: bound, path: path, channel: channel, box: box)
    }

    /// The redirect's query. Throws ``Failure/timedOut`` after `timeout`, `CancellationError` when cancelled.
    func wait(timeout: Duration) async throws -> [URLQueryItem] {
        try await withThrowingTaskGroup(of: [URLQueryItem].self) { group in
            group.addTask { try await self.box.value() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw Failure.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }

    /// Stops accepting connections.
    func close() {
        channel.close(promise: nil)
    }
}

/// Hands the first redirect to the one waiter, whichever comes first.
final class RedirectBox: @unchecked Sendable {
    let path: String
    private let lock = NSLock()
    private var query: [URLQueryItem]?
    private var waiter: CheckedContinuation<[URLQueryItem], any Error>?
    private var cancelled = false

    init(path: String) { self.path = path }

    /// True when this was the redirect (the first request to `path`); later ones are not.
    func deliver(_ items: [URLQueryItem]) -> Bool {
        let (first, resume): (Bool, CheckedContinuation<[URLQueryItem], any Error>?) = lock.withLock {
            guard query == nil, !cancelled else { return (false, nil) }
            query = items
            defer { waiter = nil }
            return (true, waiter)
        }
        resume?.resume(returning: items)
        return first
    }

    func value() async throws -> [URLQueryItem] {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<[URLQueryItem], any Error>) in
                let result: Result<[URLQueryItem], any Error>? = lock.withLock {
                    if let query { return .success(query) }
                    if cancelled { return .failure(CancellationError()) }
                    waiter = c
                    return nil
                }
                if let result { c.resume(with: result) }
            }
        } onCancel: {
            let w: CheckedContinuation<[URLQueryItem], any Error>? = lock.withLock {
                cancelled = true
                defer { waiter = nil }
                return waiter
            }
            w?.resume(throwing: CancellationError())
        }
    }
}

/// Answers each request: the redirect path gets a short page, anything else 404. Every connection is closed after one
/// answer.
final class RedirectHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private let box: RedirectBox
    private var head: HTTPRequestHead?

    init(box: RedirectBox) { self.box = box }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let h): head = h
        case .body: break
        case .end:
            guard let head else { return }
            self.head = nil
            let components = URLComponents(string: "http://127.0.0.1" + head.uri)
            let isRedirect = head.method == .GET && components?.path == box.path
                && box.deliver(components?.queryItems ?? [])
            let status: HTTPResponseStatus = isRedirect ? .ok : .notFound
            let page = isRedirect
                ? "<!doctype html><meta charset=utf-8><title>Specly</title>"
                    + "<p>Specly received the sign-in. You can close this tab and go back to Specly.</p>"
                : "<!doctype html><meta charset=utf-8><title>Specly</title><p>Not found.</p>"
            var headers = HTTPHeaders()
            headers.add(name: "Content-Type", value: "text/html; charset=utf-8")
            headers.add(name: "Content-Length", value: String(page.utf8.count))
            headers.add(name: "Cache-Control", value: "no-store")
            headers.add(name: "Connection", value: "close")
            context.write(wrapOutboundOut(.head(HTTPResponseHead(version: head.version, status: status, headers: headers))),
                          promise: nil)
            context.write(wrapOutboundOut(.body(.byteBuffer(context.channel.allocator.buffer(string: page)))), promise: nil)
            let channel = context.channel
            context.writeAndFlush(wrapOutboundOut(.end(nil))).whenComplete { _ in channel.close(promise: nil) }
        }
    }
}
