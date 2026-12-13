import NIOCore
import NIOPosix
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Name resolution done up front, so the DNS phase is timed on its own, and handed to NIO's Happy Eyeballs
/// connector (RFC 8305) through ``ResolvedAddresses``.
enum AddressResolution {
    /// Every TCP address for `host`, in the system's order (RFC 6724), without duplicates.
    static func resolveAll(host: String, port: Int) throws -> [SocketAddress] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        #if canImport(Darwin)
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP
        #else
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        hints.ai_protocol = Int32(IPPROTO_TCP)
        #endif
        var result: UnsafeMutablePointer<addrinfo>?
        let rc = getaddrinfo(host, String(port), &hints, &result)
        guard rc == 0, let first = result else {
            let reason = String(cString: gai_strerror(rc))
            throw ResolutionFailure(message: reason)
        }
        defer { freeaddrinfo(first) }
        var out: [SocketAddress] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let info = cursor {
            if let sa = info.pointee.ai_addr {
                switch info.pointee.ai_family {
                case AF_INET:
                    let a = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { SocketAddress($0.pointee, host: host) }
                    if !out.contains(a) { out.append(a) }
                case AF_INET6:
                    let a = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { SocketAddress($0.pointee, host: host) }
                    if !out.contains(a) { out.append(a) }
                default:
                    break
                }
            }
            cursor = info.pointee.ai_next
        }
        guard !out.isEmpty else { throw ResolutionFailure(message: "no IPv4 or IPv6 address") }
        return out
    }

    struct ResolutionFailure: Error, CustomStringConvertible {
        var message: String
        var description: String { message }
    }
}

/// A resolver that answers with addresses resolved beforehand. NIO's connector then races them: IPv6 first, the next
/// attempt 250 ms later or as soon as one fails, first connection wins, the others are closed.
final class ResolvedAddresses: Resolver, Sendable {
    private let loop: EventLoop
    private let v4: [SocketAddress]
    private let v6: [SocketAddress]

    init(_ addresses: [SocketAddress], loop: EventLoop) {
        self.loop = loop
        self.v4 = addresses.filter { if case .v4 = $0 { true } else { false } }
        self.v6 = addresses.filter { if case .v6 = $0 { true } else { false } }
    }

    func initiateAQuery(host: String, port: Int) -> EventLoopFuture<[SocketAddress]> { loop.makeSucceededFuture(v4) }
    func initiateAAAAQuery(host: String, port: Int) -> EventLoopFuture<[SocketAddress]> { loop.makeSucceededFuture(v6) }
    func cancelQueries() {}
}
