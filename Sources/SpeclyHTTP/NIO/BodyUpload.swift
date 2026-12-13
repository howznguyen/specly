import Foundation
import NIOCore
import NIOPosix
import NIOHTTP1

/// Writes one hop's request body. In-memory bodies go out with the head in one go; bodies with files are read in
/// chunks on NIO's blocking pool and written one chunk at a time, each after the previous one left (the write
/// promise completes when the bytes reached the socket, or the HTTP/2 flow-control window let them out), so memory
/// stays flat whatever the file size.
final class BodyUpload: @unchecked Sendable {
    let plan: BodyPlan
    private let allocator: ByteBufferAllocator
    private let progress: UploadProgressReporter?
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private var complete = false
    private var cancelled = false

    /// Chunk size for reading files.
    static let chunkSize = 128 << 10

    init(_ plan: BodyPlan, allocator: ByteBufferAllocator, onEvent: @escaping @Sendable (TransportEvent) -> Void) {
        self.plan = plan
        self.allocator = allocator
        self.progress = plan.length > 0 ? UploadProgressReporter(total: plan.length, onEvent: onEvent) : nil
    }

    /// Every body byte and the end of the request were written.
    var isComplete: Bool { lock.withLock { complete } }

    private func markComplete() { lock.withLock { complete = true } }

    /// Whether the whole request goes out in ``writeStart(head:to:)``: an in-memory body, or a body of length 0 (an
    /// empty file). An empty file is checked when planned and has nothing to stream; leaving its end of request to
    /// the upload task let the server, which sees a complete request after the head, answer first.
    var writesAtStart: Bool { plan.isInMemory || plan.length == 0 }

    /// On the channel's event loop: writes the head, and for an in-memory or empty body also the body and the end.
    func writeStart(head: HTTPRequestHead, to channel: Channel) {
        progress?.start()
        guard writesAtStart else {
            channel.writeAndFlush(HTTPClientRequestPart.head(head), promise: nil)
            return
        }
        channel.write(HTTPClientRequestPart.head(head), promise: nil)
        if plan.length > 0 {
            var buffer = allocator.buffer(capacity: Int(plan.length))
            for case .bytes(let d) in plan.segments { buffer.writeBytes(d) }
            let count = buffer.readableBytes
            let written = channel.eventLoop.makePromise(of: Void.self)
            let progress = self.progress
            written.futureResult.whenSuccess { progress?.add(count) }
            channel.write(HTTPClientRequestPart.body(.byteBuffer(buffer)), promise: written)
        }
        channel.writeAndFlush(HTTPClientRequestPart.end(nil), promise: nil)
        markComplete()
    }

    /// For a body with files: starts writing it to `channel` (the connection, or the HTTP/2 stream). A file error
    /// fails the exchange with it and closes `closing`.
    func startStreaming(to channel: Channel, state: ExchangeState, closing: Channel) {
        guard !writesAtStart else { return }
        lock.withLock {
            guard !cancelled else { return }
            task = Task { await self.pump(to: channel, state: state, closing: closing) }
        }
    }

    /// Waits for the response; a response that ends before the body was sent stops the upload.
    func waitForResponse(_ state: ExchangeState) async throws {
        do {
            try await state.done.futureResult.get()
        } catch {
            cancel()
            throw error
        }
        if !isComplete { cancel() }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            task?.cancel()
        }
    }

    private func pump(to channel: Channel, state: ExchangeState, closing: Channel) async {
        let reader = BodyReader(plan, chunkSize: Self.chunkSize)
        let read: @Sendable () async throws -> Data? = { try await NIOThreadPool.singleton.runIfActive { try reader.next() } }
        do {
            // One chunk read ahead, so the last chunk goes out together with the end of the request.
            var current = try await read()
            while !Task.isCancelled {
                let next = current == nil ? nil : try await read()
                if Task.isCancelled { return }
                guard let chunk = current, next != nil else {
                    try await finish(with: current, on: channel)
                    return
                }
                try await channel.writeAndFlush(HTTPClientRequestPart.body(.byteBuffer(buffer(chunk)))).get()
                progress?.add(chunk.count)
                current = next
            }
        } catch let e as TransportError where e.path != nil {
            // The file went away or shrank mid-upload: the request cannot be completed.
            state.eventLoop.execute {
                state.fail(e)
                closing.close(promise: nil)
            }
        } catch {
            // A failed write: the connection (or stream) closed; the exchange reports that, or already has a response.
        }
    }

    /// The last chunk and the end of the request in one event loop turn, before any response byte can be read:
    /// the request is marked sent (and this upload complete) before the response that answers it arrives.
    private func finish(with last: Data?, on channel: Channel) async throws {
        let ended = channel.eventLoop.makePromise(of: Void.self)
        // On the event loop as the bytes leave, so the last progress event comes before the response.
        let progress = self.progress
        let count = last?.count ?? 0
        ended.futureResult.whenSuccess { if count > 0 { progress?.add(count) } }
        let lastBuffer = last.map(buffer)
        try await channel.eventLoop.submit {
            if let lastBuffer { channel.write(HTTPClientRequestPart.body(.byteBuffer(lastBuffer)), promise: nil) }
            channel.writeAndFlush(HTTPClientRequestPart.end(nil), promise: ended)
            self.markComplete()
        }.get()
        try await ended.futureResult.get()
    }

    private func buffer(_ data: Data) -> ByteBuffer {
        var b = allocator.buffer(capacity: data.count)
        b.writeBytes(data)
        return b
    }
}

/// Throttles ``TransportEvent/uploadProgress(_:)``: the first event at 0, then one whenever 1% of the total or
/// 50 ms passed since the last, and always the last at `sent == total`. Events are emitted in order.
final class UploadProgressReporter: @unchecked Sendable {
    let total: Int64
    private let onEvent: @Sendable (TransportEvent) -> Void
    private let lock = NSLock()
    private var sent: Int64 = 0
    private var lastSent: Int64 = -1
    private var lastTime: UInt64 = 0
    private let step: Int64

    static let interval: UInt64 = 50_000_000

    init(total: Int64, onEvent: @escaping @Sendable (TransportEvent) -> Void) {
        self.total = total
        self.onEvent = onEvent
        self.step = max(1, total / 100)
    }

    func start() {
        lock.withLock { emit(now: DispatchTime.now().uptimeNanoseconds) }
    }

    func add(_ count: Int) {
        lock.withLock {
            sent += Int64(count)
            let now = DispatchTime.now().uptimeNanoseconds
            if sent == total || sent - lastSent >= step || now - lastTime >= Self.interval { emit(now: now) }
        }
    }

    private func emit(now: UInt64) {
        guard sent != lastSent else { return }
        lastSent = sent
        lastTime = now
        onEvent(.uploadProgress(UploadProgress(sent: sent, total: total)))
    }
}
