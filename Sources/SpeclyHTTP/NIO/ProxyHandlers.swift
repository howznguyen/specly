import Foundation
import NIOCore
import SpeclyCore

/// Establishes an HTTP `CONNECT host:port` tunnel through an HTTP/HTTPS proxy before target TLS begins.
/// Never includes proxy credentials in error messages.
final class HTTPConnectProxyHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer

    private let targetHost: String
    private let targetPort: Int
    private let username: String?
    private let password: String?
    private let promise: EventLoopPromise<ByteBuffer?>
    private var buffer = ByteBuffer()
    private var completed = false

    init(
        targetHost: String,
        targetPort: Int,
        username: String?,
        password: String?,
        promise: EventLoopPromise<ByteBuffer?>
    ) {
        self.targetHost = targetHost
        self.targetPort = targetPort
        self.username = username
        self.password = password
        self.promise = promise
    }

    func handlerAdded(context: ChannelHandlerContext) {
        if context.channel.isActive {
            sendConnect(context: context)
        }
    }

    func channelActive(context: ChannelHandlerContext) {
        sendConnect(context: context)
        context.fireChannelActive()
    }

    private var sent = false

    private func sendConnect(context: ChannelHandlerContext) {
        guard !sent else { return }
        sent = true
        let authorityHost = targetHost.contains(":") ? "[\(targetHost)]" : targetHost
        let authority = "\(authorityHost):\(targetPort)"
        var text = "CONNECT \(authority) HTTP/1.1\r\nHost: \(authority)\r\n"
        if let authHeader = Self.proxyAuthorizationHeader(username: username, password: password) {
            text += "Proxy-Authorization: \(authHeader)\r\n"
        }
        text += "\r\n"
        let out = context.channel.allocator.buffer(string: text)
        context.writeAndFlush(NIOAny(out), promise: nil)
    }

    static func proxyAuthorizationHeader(username: String?, password: String?) -> String? {
        let u = username ?? ""
        let p = password ?? ""
        guard !u.isEmpty || !p.isEmpty else { return nil }
        let encoded = Data("\(u):\(p)".utf8).base64EncodedString()
        return "Basic \(encoded)"
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !completed else { return }
        var chunk = unwrapInboundIn(data)
        buffer.writeBuffer(&chunk)

        // Look for `\r\n\r\n` marking the end of the proxy's CONNECT response head.
        let view = buffer.readableBytesView
        guard view.count >= 4 else { return }
        var endIndex: Int?
        let bytes = Array(view)
        for i in 0...(bytes.count - 4) {
            if bytes[i] == 13 && bytes[i + 1] == 10 && bytes[i + 2] == 13 && bytes[i + 3] == 10 {
                endIndex = i + 4
                break
            }
        }
        guard let headLen = endIndex else {
            if bytes.count > 16_384 {
                fail(context: context, TransportError(.connect, "HTTP proxy CONNECT response header too large"))
            }
            return
        }
        guard let headStr = buffer.readString(length: headLen) else {
            fail(context: context, TransportError(.connect, "invalid HTTP proxy CONNECT response"))
            return
        }
        let statusLine = headStr.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
        let parts = statusLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2, parts[0].hasPrefix("HTTP/"), let statusCode = Int(parts[1]) else {
            fail(context: context, TransportError(.connect, "malformed HTTP proxy CONNECT status line"))
            return
        }
        guard (200..<300).contains(statusCode) else {
            let reason = parts.count >= 3 ? " \(parts[2])" : ""
            let msg = statusCode == 407
                ? "proxy authentication required (HTTP 407)"
                : "HTTP proxy CONNECT failed with HTTP \(statusCode)\(reason)"
            fail(context: context, TransportError(.connect, msg))
            return
        }
        let leftover: ByteBuffer? = buffer.readableBytes > 0 ? buffer : nil
        completed = true
        let p = promise
        context.pipeline.syncOperations.removeHandler(context: context, promise: nil)
        p.succeed(leftover)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        fail(context: context, TransportError(.connect, "HTTP proxy tunnel error: \(error)"))
    }

    func channelInactive(context: ChannelHandlerContext) {
        fail(context: context, TransportError(.connect, "HTTP proxy closed connection before tunnel was established"))
        context.fireChannelInactive()
    }

    private func fail(context: ChannelHandlerContext, _ error: TransportError) {
        guard !completed else { return }
        completed = true
        promise.fail(error)
        context.close(promise: nil)
    }
}

/// Establishes a SOCKS5 TCP tunnel (RFC 1928 + RFC 1929 username/password auth).
/// Never includes proxy credentials in error messages.
final class SOCKS5ProxyHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer

    private enum Stage {
        case greetingSent
        case authSent
        case connectSent
        case done
    }

    private let targetHost: String
    private let targetPort: Int
    private let username: String?
    private let password: String?
    private let promise: EventLoopPromise<ByteBuffer?>
    private var stage: Stage = .greetingSent
    private var buffer = ByteBuffer()
    private var started = false

    private var hasCredentials: Bool {
        (username?.isEmpty == false) || (password?.isEmpty == false)
    }

    init(
        targetHost: String,
        targetPort: Int,
        username: String?,
        password: String?,
        promise: EventLoopPromise<ByteBuffer?>
    ) {
        self.targetHost = targetHost
        self.targetPort = targetPort
        self.username = username
        self.password = password
        self.promise = promise
    }

    func handlerAdded(context: ChannelHandlerContext) {
        if context.channel.isActive {
            startHandshake(context: context)
        }
    }

    func channelActive(context: ChannelHandlerContext) {
        startHandshake(context: context)
        context.fireChannelActive()
    }

    private func startHandshake(context: ChannelHandlerContext) {
        guard !started else { return }
        started = true
        var out = context.channel.allocator.buffer(capacity: 4)
        out.writeInteger(UInt8(0x05)) // VER = SOCKS5
        if hasCredentials {
            out.writeInteger(UInt8(0x02)) // NMETHODS = 2
            out.writeInteger(UInt8(0x00)) // NO AUTH
            out.writeInteger(UInt8(0x02)) // USERNAME/PASSWORD (RFC 1929)
        } else {
            out.writeInteger(UInt8(0x01)) // NMETHODS = 1
            out.writeInteger(UInt8(0x00)) // NO AUTH
        }
        stage = .greetingSent
        context.writeAndFlush(NIOAny(out), promise: nil)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard stage != .done else { return }
        var chunk = unwrapInboundIn(data)
        buffer.writeBuffer(&chunk)
        processBuffer(context: context)
    }

    private func processBuffer(context: ChannelHandlerContext) {
        while stage != .done {
            switch stage {
            case .greetingSent:
                guard buffer.readableBytes >= 2 else { return }
                guard let ver = buffer.readInteger(as: UInt8.self),
                      let method = buffer.readInteger(as: UInt8.self) else { return }
                guard ver == 0x05 else {
                    fail(context: context, TransportError(.connect, "SOCKS5 proxy returned unsupported version \(ver)"))
                    return
                }
                switch method {
                case 0x00:
                    sendConnectRequest(context: context)
                case 0x02:
                    sendUsernamePasswordAuth(context: context)
                case 0xFF:
                    fail(context: context, TransportError(.connect, "SOCKS5 proxy rejected authentication methods"))
                    return
                default:
                    fail(context: context, TransportError(.connect, "SOCKS5 proxy selected unsupported auth method \(method)"))
                    return
                }

            case .authSent:
                guard buffer.readableBytes >= 2 else { return }
                guard let ver = buffer.readInteger(as: UInt8.self),
                      let status = buffer.readInteger(as: UInt8.self) else { return }
                guard ver == 0x01 else {
                    fail(context: context, TransportError(.connect, "SOCKS5 proxy returned invalid auth subnegotiation version \(ver)"))
                    return
                }
                guard status == 0x00 else {
                    fail(context: context, TransportError(.connect, "SOCKS5 proxy authentication failed"))
                    return
                }
                sendConnectRequest(context: context)

            case .connectSent:
                // Minimum SOCKS5 reply is 4 bytes header + address + 2 bytes port.
                guard buffer.readableBytes >= 4 else { return }
                let savedReader = buffer.readerIndex
                guard let ver = buffer.readInteger(as: UInt8.self),
                      let rep = buffer.readInteger(as: UInt8.self),
                      let _ = buffer.readInteger(as: UInt8.self),
                      let atyp = buffer.readInteger(as: UInt8.self) else { return }
                let addrLen: Int
                switch atyp {
                case 0x01: // IPv4
                    addrLen = 4
                case 0x04: // IPv6
                    addrLen = 16
                case 0x03: // Domain name
                    guard buffer.readableBytes >= 1,
                          let len = buffer.readInteger(as: UInt8.self) else {
                        buffer.moveReaderIndex(to: savedReader)
                        return
                    }
                    addrLen = Int(len)
                default:
                    fail(context: context, TransportError(.connect, "SOCKS5 proxy returned unknown address type \(atyp)"))
                    return
                }
                guard buffer.readableBytes >= addrLen + 2 else {
                    buffer.moveReaderIndex(to: savedReader)
                    return
                }
                buffer.moveReaderIndex(forwardBy: addrLen + 2)

                guard ver == 0x05 else {
                    fail(context: context, TransportError(.connect, "SOCKS5 proxy returned invalid reply version \(ver)"))
                    return
                }
                guard rep == 0x00 else {
                    fail(context: context, TransportError(.connect, "SOCKS5 proxy CONNECT failed: \(Self.replyDescription(rep))"))
                    return
                }
                let leftover: ByteBuffer? = buffer.readableBytes > 0 ? buffer : nil
                stage = .done
                let p = promise
                context.pipeline.syncOperations.removeHandler(context: context, promise: nil)
                p.succeed(leftover)
                return

            case .done:
                return
            }
        }
    }

    private func sendUsernamePasswordAuth(context: ChannelHandlerContext) {
        let userBytes = Array((username ?? "").utf8)
        let passBytes = Array((password ?? "").utf8)
        guard userBytes.count <= 255, passBytes.count <= 255 else {
            fail(context: context, TransportError(.connect, "SOCKS5 credentials exceed 255 bytes"))
            return
        }
        var out = context.channel.allocator.buffer(capacity: 3 + userBytes.count + passBytes.count)
        out.writeInteger(UInt8(0x01)) // RFC 1929 subnegotiation version
        out.writeInteger(UInt8(userBytes.count))
        out.writeBytes(userBytes)
        out.writeInteger(UInt8(passBytes.count))
        out.writeBytes(passBytes)
        stage = .authSent
        context.writeAndFlush(NIOAny(out), promise: nil)
    }

    private func sendConnectRequest(context: ChannelHandlerContext) {
        guard (1...65535).contains(targetPort) else {
            fail(context: context, TransportError(.connect, "invalid target port \(targetPort)"))
            return
        }
        var out = context.channel.allocator.buffer(capacity: 10 + targetHost.utf8.count)
        out.writeInteger(UInt8(0x05)) // VER
        out.writeInteger(UInt8(0x01)) // CMD = CONNECT
        out.writeInteger(UInt8(0x00)) // RSV

        if let ipv4 = Self.parseIPv4(targetHost) {
            out.writeInteger(UInt8(0x01))
            out.writeBytes(ipv4)
        } else if let ipv6 = Self.parseIPv6(targetHost) {
            out.writeInteger(UInt8(0x04))
            out.writeBytes(ipv6)
        } else {
            let hostBytes = Array(targetHost.utf8)
            guard !hostBytes.isEmpty, hostBytes.count <= 255 else {
                fail(context: context, TransportError(.connect, "target hostname length invalid for SOCKS5"))
                return
            }
            out.writeInteger(UInt8(0x03))
            out.writeInteger(UInt8(hostBytes.count))
            out.writeBytes(hostBytes)
        }
        out.writeInteger(UInt16(targetPort), endianness: .big)
        stage = .connectSent
        context.writeAndFlush(NIOAny(out), promise: nil)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        fail(context: context, TransportError(.connect, "SOCKS5 proxy error: \(error)"))
    }

    func channelInactive(context: ChannelHandlerContext) {
        fail(context: context, TransportError(.connect, "SOCKS5 proxy closed connection during handshake"))
        context.fireChannelInactive()
    }

    private func fail(context: ChannelHandlerContext, _ error: TransportError) {
        guard stage != .done else { return }
        stage = .done
        promise.fail(error)
        context.close(promise: nil)
    }

    private static func parseIPv4(_ host: String) -> [UInt8]? {
        var addr = in_addr()
        guard inet_pton(AF_INET, host, &addr) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    private static func parseIPv6(_ host: String) -> [UInt8]? {
        var addr = in6_addr()
        guard inet_pton(AF_INET6, host, &addr) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    private static func replyDescription(_ rep: UInt8) -> String {
        switch rep {
        case 0x01: "general SOCKS server failure"
        case 0x02: "connection not allowed by ruleset"
        case 0x03: "network unreachable"
        case 0x04: "host unreachable"
        case 0x05: "connection refused"
        case 0x06: "TTL expired"
        case 0x07: "command not supported"
        case 0x08: "address type not supported"
        default: "reply code \(rep)"
        }
    }
}
