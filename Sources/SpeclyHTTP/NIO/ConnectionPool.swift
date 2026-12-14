import Foundation
import NIOCore

/// What a connection can be shared for. Two requests share a connection only when every field matches,
/// so a connection never crosses identities, TLS settings or protocol preferences.
struct PoolKey: Hashable, Sendable {
    var scheme: String
    var host: String
    var port: Int
    var allowInsecureTLS: Bool
    var httpVersion: HTTPVersionPreference
    /// ``TransportOptions/identity``.
    var identity: String?
    /// The cookie jar object: separate jars are separate sessions even without an identity name.
    var cookieJar: ObjectIdentifier?
    /// Active proxy mode for this target (`.none` when direct or bypassed).
    var proxy: ProxyConfiguration.Mode = .none
    /// Matched client certificate / custom CA config for this host and port, if any.
    var clientCertificate: ClientCertificateConfig? = nil
}

/// Permission to hold one HTTP/1.1 connection for a key (counted against ``ConnectionPool/Configuration/maxConnectionsPerKey``).
/// Released exactly once: when its connection closes, or when no HTTP/1.1 connection came of it.
final class ConnectionSlot: @unchecked Sendable {
    let key: PoolKey
    /// Guarded by the pool lock.
    var released = false
    init(key: PoolKey) { self.key = key }
}

/// One open connection the pool knows about.
final class PooledConnection: @unchecked Sendable {
    let id: Int
    let key: PoolKey
    let channel: Channel
    /// Handler-shared data. Touch only on `channel.eventLoop`.
    let core: ConnectionCore
    /// The pool epoch at creation; ``ConnectionPool/closeAll()`` starts a new epoch so older connections are not kept.
    let epoch: Int
    let isHTTP2: Bool
    /// What TLS ALPN agreed when the connection opened (nil without TLS or ALPN).
    let alpn: String?

    // Guarded by the pool lock.
    var idleGeneration = 0
    var activeStreams = 0
    var goingAway = false
    /// HTTP/1.1 connections hold a slot until they close.
    var slot: ConnectionSlot?

    init(id: Int, key: PoolKey, channel: Channel, core: ConnectionCore, epoch: Int, isHTTP2: Bool, alpn: String?) {
        self.alpn = alpn
        self.id = id
        self.key = key
        self.channel = channel
        self.core = core
        self.epoch = epoch
        self.isHTTP2 = isHTTP2
    }
}

/// A connect in progress for a key whose protocol is not known yet (HTTPS with ALPN). Concurrent sends wait for
/// it instead of opening their own connection.
final class PendingConnect: @unchecked Sendable {
    enum Outcome: Sendable {
        /// ALPN picked h2: open a stream on this connection.
        case http2(PooledConnection)
        /// ALPN picked HTTP/1.1: follow the HTTP/1.1 rules (cap and queue).
        case http1
        /// The connecting send was cancelled (not a connect failure): try again.
        case retry
    }

    let key: PoolKey
    /// Guarded by the pool lock.
    var waiters: [Int: CheckedContinuation<Outcome, Error>] = [:]
    var finished = false
    init(key: PoolKey) { self.key = key }
}

/// Keeps connections open between requests: HTTP/1.1 connections (one exchange at a time each, at most
/// ``Configuration/maxConnectionsPerKey`` per key, extra sends wait in a FIFO queue) and one shared HTTP/2
/// connection per key (many streams at once; concurrent first sends share one connect).
///
/// - Idle connections close after ``Configuration/idleTimeout``; at most ``Configuration/maxIdlePerKey``
///   idle HTTP/1.1 connections are kept per key (extra ones are closed).
/// - A connection the server closes, or an HTTP/2 connection that received GOAWAY, leaves the pool at once.
/// - ``NIOHTTPTransport`` uses ``shared`` unless given another pool. Thread-safe.
public final class ConnectionPool: @unchecked Sendable {
    public struct Configuration: Sendable {
        public var idleTimeout: Duration
        public var maxIdlePerKey: Int
        /// HTTP/1.1 connections open at once per key (in use or idle), like a browser's per-host limit.
        /// Sends beyond it wait for a returned connection, first come first served. Values below 1 act as 1.
        public var maxConnectionsPerKey: Int

        public init(idleTimeout: Duration = .seconds(60), maxIdlePerKey: Int = 6, maxConnectionsPerKey: Int = 6) {
            self.idleTimeout = idleTimeout
            self.maxIdlePerKey = maxIdlePerKey
            self.maxConnectionsPerKey = maxConnectionsPerKey
        }
    }

    /// The process-wide pool used by `NIOHTTPTransport()`.
    public static let shared = ConnectionPool()

    public let configuration: Configuration
    private let lock = NSLock()
    private var keys: [PoolKey: KeyState] = [:]
    private var epoch = 0
    private var nextID = 1

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// The per-key HTTP/1.1 cap in effect (at least 1, so a misconfigured pool never blocks every send).
    private var cap: Int { max(1, configuration.maxConnectionsPerKey) }

    /// Idle HTTP/1.1 connections, over all keys.
    public var idleHTTP1Count: Int { lock.withLock { keys.values.reduce(0) { $0 + $1.idle.count } } }
    /// Shared HTTP/2 connections, over all keys.
    public var http2Count: Int { lock.withLock { keys.values.filter { $0.http2 != nil }.count } }
    /// HTTP/1.1 connections open or being opened (counted against the per-key cap), over all keys.
    public var openHTTP1Count: Int { lock.withLock { keys.values.reduce(0) { $0 + $1.open } } }
    /// Sends waiting for a connection (queued behind the cap or for a connect in progress), over all keys.
    public var waitingCount: Int {
        lock.withLock { keys.values.reduce(0) { $0 + $1.waiters.count + ($1.pending?.waiters.count ?? 0) } }
    }

    /// Closes every pooled connection (idle HTTP/1.1 and shared HTTP/2, which fails their in-flight streams).
    /// HTTP/1.1 exchanges in flight finish, and their connections are then closed instead of kept.
    /// Queued sends keep waiting and get connections as slots free up.
    public func closeAll() {
        let all: [PooledConnection] = lock.withLock {
            epoch += 1
            var list: [PooledConnection] = []
            for (key, var s) in keys {
                list += s.idle
                if let h = s.http2 { list.append(h) }
                s.idle.removeAll()
                s.http2 = nil
                s.knownHTTP1 = false
                keys[key] = s
            }
            return list
        }
        for c in all { c.channel.close(promise: nil) }
    }

    // MARK: Per-key state

    private final class Waiter: @unchecked Sendable {
        let id: Int
        /// False for a stale-connection retry: it needs a fresh connection, not a returned one.
        let allowsReuse: Bool
        var continuation: CheckedContinuation<Grant, Error>?
        var cancelled = false
        init(id: Int, allowsReuse: Bool) {
            self.id = id
            self.allowsReuse = allowsReuse
        }
    }

    private enum Grant: Sendable {
        case connection(PooledConnection)
        case slot(ConnectionSlot)
    }

    private struct KeyState {
        var idle: [PooledConnection] = []
        var http2: PooledConnection?
        /// Slots held: HTTP/1.1 connections open plus connects that may become HTTP/1.1.
        var open = 0
        var waiters: [Waiter] = []
        var pending: PendingConnect?
        /// ALPN (or plain http) picked HTTP/1.1 for this key before: no point coalescing connects.
        var knownHTTP1 = false
    }

    // MARK: Routing a send

    /// Where a send goes.
    enum Route {
        case http2(PooledConnection)
        case http1(PooledConnection)
        /// Open a new connection. With a slot when it may be HTTP/1.1; with a pending connect when other
        /// sends wait for its outcome.
        case connect(ConnectionSlot?, PendingConnect?)
    }

    /// Finds a connection for a send, or permission to open one, waiting when the key is at its cap or a connect
    /// for it is in progress. Throws `CancellationError` when the calling task is cancelled while waiting.
    /// - Parameters:
    ///   - allowReuse: False for a retry that needs a fresh connection.
    ///   - coalesce: The protocol may be h2 (HTTPS, automatic version): share one connect between concurrent sends.
    ///   - onWait: Called once if the send has to wait.
    func route(_ key: PoolKey, allowReuse: Bool, coalesce: Bool, onWait: @Sendable () -> Void) async throws -> Route {
        var waited = false
        func noteWait() {
            if !waited { waited = true; onWait() }
        }
        while true {
            try Task.checkCancellation()
            enum Step { case done(Route), joinPending(PendingConnect), queue }
            let step: Step = lock.withLock {
                var s = keys[key] ?? KeyState()
                defer { keys[key] = s }
                if allowReuse, let h = s.http2 {
                    if h.channel.isActive && !h.goingAway {
                        h.activeStreams += 1
                        h.idleGeneration += 1
                        return .done(.http2(h))
                    }
                    s.http2 = nil
                }
                if allowReuse, let conn = Self.popIdle(&s) { return .done(.http1(conn)) }
                if coalesce && !s.knownHTTP1 {
                    if let p = s.pending { return .joinPending(p) }
                    if s.open < cap {
                        let p = PendingConnect(key: key)
                        s.pending = p
                        s.open += 1
                        return .done(.connect(ConnectionSlot(key: key), p))
                    }
                }
                if s.open < cap {
                    s.open += 1
                    return .done(.connect(ConnectionSlot(key: key), nil))
                }
                return .queue
            }
            switch step {
            case .done(let route):
                return route
            case .joinPending(let pending):
                noteWait()
                switch try await wait(for: pending) {
                case .http2(let conn):
                    if let reserved = reserveStream(on: conn) { return .http2(reserved) }
                    continue  // it closed or went away meanwhile; look again
                case .http1, .retry:
                    continue
                }
            case .queue:
                noteWait()
                switch try await enqueue(key, allowsReuse: allowReuse) {
                case .connection(let conn): return .http1(conn)
                case .slot(let slot): return .connect(slot, nil)
                }
            }
        }
    }

    /// Must hold the lock.
    private static func popIdle(_ s: inout KeyState) -> PooledConnection? {
        while let conn = s.idle.popLast() {
            conn.idleGeneration += 1  // cancels its idle timer
            if conn.channel.isActive { return conn }
        }
        return nil
    }

    private func reserveStream(on conn: PooledConnection) -> PooledConnection? {
        lock.withLock {
            guard conn.channel.isActive, !conn.goingAway else { return nil }
            conn.activeStreams += 1
            conn.idleGeneration += 1
            return conn
        }
    }

    private func enqueue(_ key: PoolKey, allowsReuse: Bool) async throws -> Grant {
        let waiter = Waiter(id: makeID(), allowsReuse: allowsReuse)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Grant, Error>) in
                lock.withLock {
                    if waiter.cancelled { cont.resume(throwing: CancellationError()); return }
                    var s = keys[key] ?? KeyState()
                    defer { keys[key] = s }
                    // Things may have changed since `route` looked: check again under the same lock as the enqueue.
                    if allowsReuse, let conn = Self.popIdle(&s) { cont.resume(returning: .connection(conn)); return }
                    if s.open < cap {
                        s.open += 1
                        cont.resume(returning: .slot(ConnectionSlot(key: key)))
                        return
                    }
                    waiter.continuation = cont
                    s.waiters.append(waiter)
                }
            }
        } onCancel: {
            let cont: CheckedContinuation<Grant, Error>? = lock.withLock {
                waiter.cancelled = true
                guard var s = keys[key], let i = s.waiters.firstIndex(where: { $0 === waiter }) else { return nil }
                s.waiters.remove(at: i)
                keys[key] = s
                defer { waiter.continuation = nil }
                return waiter.continuation
            }
            cont?.resume(throwing: CancellationError())
        }
    }

    private func wait(for pending: PendingConnect) async throws -> PendingConnect.Outcome {
        let id = makeID()
        let cancelled = CancelFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<PendingConnect.Outcome, Error>) in
                lock.withLock {
                    if cancelled.value { cont.resume(throwing: CancellationError()); return }
                    // Finished between `route` and here: look again.
                    if pending.finished { cont.resume(returning: .retry); return }
                    pending.waiters[id] = cont
                }
            }
        } onCancel: {
            let cont = lock.withLock { () -> CheckedContinuation<PendingConnect.Outcome, Error>? in
                cancelled.value = true
                return pending.waiters.removeValue(forKey: id)
            }
            cont?.resume(throwing: CancellationError())
        }
    }

    /// Ends a pending connect: every waiter gets the outcome (or the error).
    func finish(_ pending: PendingConnect, _ result: Result<PendingConnect.Outcome, Error>) {
        let waiters: [CheckedContinuation<PendingConnect.Outcome, Error>] = lock.withLock {
            guard !pending.finished else { return [] }
            pending.finished = true
            if keys[pending.key]?.pending === pending { keys[pending.key]?.pending = nil }
            if case .success(.http1) = result { keys[pending.key, default: KeyState()].knownHTTP1 = true }
            defer { pending.waiters.removeAll() }
            return Array(pending.waiters.values)
        }
        for w in waiters { w.resume(with: result) }
    }

    /// Notes that a key speaks HTTP/1.1 (plain http, or ALPN chose it), so later sends skip coalescing.
    func markHTTP1(_ key: PoolKey) {
        lock.withLock { keys[key, default: KeyState()].knownHTTP1 = true }
    }

    /// Gives a slot back without a connection (the connect failed, or it turned out HTTP/2), or after its
    /// connection closed. The first queued send may then open a connection.
    func release(_ slot: ConnectionSlot) {
        let handoff: (CheckedContinuation<Grant, Error>, ConnectionSlot)? = lock.withLock {
            guard !slot.released else { return nil }
            slot.released = true
            var s = keys[slot.key] ?? KeyState()
            defer { keys[slot.key] = s }
            s.open -= 1
            guard s.open < cap, !s.waiters.isEmpty else { return nil }
            let w = s.waiters.removeFirst()
            s.open += 1
            defer { w.continuation = nil }
            return w.continuation.map { ($0, ConnectionSlot(key: slot.key)) }
        }
        if let (cont, newSlot) = handoff { cont.resume(returning: .slot(newSlot)) }
    }

    /// Binds a slot to the HTTP/1.1 connection it opened; the slot is released when the connection closes.
    func attach(_ slot: ConnectionSlot, to conn: PooledConnection) {
        let releaseNow: Bool = lock.withLock {
            conn.slot = slot
            return !conn.channel.isActive
        }
        if releaseNow { release(slot) }
    }

    // MARK: Connection lifecycle

    var currentEpoch: Int { lock.withLock { epoch } }

    func makeID() -> Int {
        lock.withLock {
            defer { nextID += 1 }
            return nextID
        }
    }

    /// Tracks a new connection: it leaves the pool (and frees its slot) when its channel closes.
    func track(_ conn: PooledConnection) {
        conn.channel.closeFuture.whenComplete { [weak self] _ in self?.forget(conn) }
    }

    /// Returns an HTTP/1.1 connection after a complete exchange: to the first queued send that accepts a
    /// returned connection, else to the idle list. Closes it instead when the idle list is full, or when it
    /// belongs to an epoch before the last ``closeAll()``.
    func checkinHTTP1(_ conn: PooledConnection) {
        enum Outcome { case handed(CheckedContinuation<Grant, Error>), kept, close }
        let outcome: Outcome = lock.withLock {
            guard conn.epoch == epoch, conn.channel.isActive else { return .close }
            var s = keys[conn.key] ?? KeyState()
            defer { keys[conn.key] = s }
            if let i = s.waiters.firstIndex(where: { $0.allowsReuse }) {
                let w = s.waiters.remove(at: i)
                defer { w.continuation = nil }
                if let c = w.continuation { return .handed(c) }
            }
            guard s.idle.count < configuration.maxIdlePerKey else { return .close }
            conn.idleGeneration += 1
            s.idle.append(conn)
            scheduleIdleClose(conn, generation: conn.idleGeneration)
            return .kept
        }
        switch outcome {
        case .handed(let c): c.resume(returning: .connection(conn))
        case .kept: break
        case .close: conn.channel.close(promise: nil)
        }
    }

    /// Makes a new HTTP/2 connection the shared one for its key, with one stream reserved. False when another
    /// connection already holds the key, or after ``closeAll()``.
    func registerHTTP2(_ conn: PooledConnection) -> Bool {
        lock.withLock {
            conn.activeStreams += 1
            guard conn.epoch == epoch, conn.channel.isActive, keys[conn.key]?.http2 == nil else { return false }
            keys[conn.key, default: KeyState()].http2 = conn
            return true
        }
    }

    /// A stream on a shared HTTP/2 connection ended. When none are left, the idle timer starts.
    func releaseHTTP2(_ conn: PooledConnection) {
        let closeNow: Bool = lock.withLock {
            conn.activeStreams -= 1
            guard conn.activeStreams == 0 else { return false }
            if conn.goingAway { return true }
            if keys[conn.key]?.http2 === conn {
                conn.idleGeneration += 1
                scheduleIdleClose(conn, generation: conn.idleGeneration)
            }
            return false
        }
        if closeNow { conn.channel.close(promise: nil) }
    }

    /// GOAWAY: no new streams on this connection. Streams in flight finish; the connection closes when they do.
    func goingAway(_ conn: PooledConnection) {
        let closeNow: Bool = lock.withLock {
            conn.goingAway = true
            if keys[conn.key]?.http2 === conn { keys[conn.key]?.http2 = nil }
            return conn.activeStreams == 0
        }
        if closeNow { conn.channel.close(promise: nil) }
    }

    private func forget(_ conn: PooledConnection) {
        let slot: ConnectionSlot? = lock.withLock {
            if var s = keys[conn.key] {
                s.idle.removeAll { $0 === conn }
                if s.http2 === conn { s.http2 = nil }
                keys[conn.key] = s
            }
            return conn.slot
        }
        if let slot { release(slot) }
    }

    /// Must hold the lock.
    private func scheduleIdleClose(_ conn: PooledConnection, generation: Int) {
        let timeout = configuration.idleTimeout
        let nanos = Int64(timeout.components.seconds) * 1_000_000_000 + timeout.components.attoseconds / 1_000_000_000
        conn.channel.eventLoop.scheduleTask(in: .nanoseconds(nanos)) { [weak self] in
            guard let self else { return }
            let expired: Bool = self.lock.withLock {
                guard conn.idleGeneration == generation, conn.activeStreams == 0 else { return false }
                if var s = self.keys[conn.key] {
                    s.idle.removeAll { $0 === conn }
                    if s.http2 === conn { s.http2 = nil }
                    self.keys[conn.key] = s
                }
                return true
            }
            if expired { conn.channel.close(promise: nil) }
        }
    }
}

/// A flag set by a cancellation handler. Guarded by the pool lock.
private final class CancelFlag: @unchecked Sendable {
    var value = false
}
