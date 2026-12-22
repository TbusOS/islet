import Foundation
// The app and islet-probe also need the direct connection's wire format (banner, requests, frames), so it is exported with IsletKit
@_exported import IsletWire
import NIOCore
import NIOPosix

// MARK: - Direct connection over Tailscale (second half of step 5, DESIGN.md §11.6 and §22)
//
//   islet ── TCP ──> islet-hostd on the host Mac (listens only on 127.0.0.1 or a Tailscale address; Tailscale encrypts the traffic)
//     REACH: connect, read the banner (ISLET-HOSTD/1 version), measure latency
//     PAIR:  the first time, trade the 6-digit pairing code for a long-lived token; after that every connection presents the token first
//     Then:  one TCP connection per stream: one for hc connect, one for the stats helper, one for each command run by the checks;
//            plus one that only carries pings (auth): if it drops, the host counts as lost (like the SSH probe: every 2 s, dead after 3 misses)
//
// The token is sent only after the peer's banner arrives: with a wrong port or another service, it never gets the token (costs one more round trip).

/// Address and port of a direct connection
public struct DirectTarget: Codable, Equatable, Sendable {
    public var host: String
    public var port: Int

    public init(host: String, port: Int = HostdWire.defaultPort) {
        self.host = host
        self.port = port
    }

    /// `100.64.1.2:47811`, `[fd7a::1]:47811`
    public var display: String { host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)" }

    /// Connection errors are classified the same way as for SSH (name not found, port refused, no response)
    public var asSSHTarget: SSHTarget { SSHTarget(host: host, port: port, user: "") }
}

/// Debugging: with the environment variable ISLET_DIRECT_TRACE=1, print the size of each read and the ping waits to stderr
let directTrace = ProcessInfo.processInfo.environment["ISLET_DIRECT_TRACE"] == "1"
func directTraceLog(_ s: String) {
    FileHandle.standardError.write(Data("[direct \(String(format: "%.3f", nowMs() / 1000))] \(s)\n".utf8))
}

/// When a byte last arrived, shared by one direct transport: bytes on any of its connections to the same host mean the host is alive.
/// Counted for the whole connection, as over SSH (several channels on one TCP connection, bytes on any of them count).
/// Otherwise fetching a big file over a slow link delays ping replies by over 6 s and a host that is sending data is declared dead (DESIGN.md §22)
final class DirectRxClock: @unchecked Sendable {
    private let lock = NSLock()
    private var last = nowMs()
    func mark() { lock.withLock { last = nowMs() } }
    var value: Double { lock.withLock { last } }
}

/// One TCP connection to islet-hostd
final class DirectConn: @unchecked Sendable {
    let channel: Channel
    let handler: DirectHandler
    let target: DirectTarget
    private var pinger: RepeatedTask?
    private var checker: RepeatedTask?

    init(channel: Channel, handler: DirectHandler, target: DirectTarget) {
        self.channel = channel
        self.handler = handler
        self.target = target
    }

    /// Connect and read the banner; if there is a request, send it and read the response. Throws the matching TransportError if the response isn't ok
    static func open(_ t: DirectTarget, request: HostdRequest?, bannerTimeout: Int64 = 5, responseTimeout: Int64 = 15,
                     clock: DirectRxClock? = nil,
                     group: EventLoopGroup = MultiThreadedEventLoopGroup.singleton) async throws
        -> (conn: DirectConn, version: String, response: HostdResponse?, connectMs: Double)
    {
        let el = group.next()
        let handler = DirectHandler(eventLoop: el, target: t, clock: clock)
        let bootstrap = ClientBootstrap(group: el)
            .connectTimeout(.seconds(10))
            .channelOption(ChannelOptions.socketOption(.tcp_nodelay), value: 1)
            .channelInitializer { ch in ch.eventLoop.makeCompletedFuture { try ch.pipeline.syncOperations.addHandler(handler) } }
        let t0 = nowMs()
        let ch: Channel
        do {
            ch = try await bootstrap.connect(host: t.host, port: t.port).get()
        } catch {
            throw SSHTransport.classifyConnect(error, t.asSSHTarget)
        }
        let ms = nowMs() - t0
        let conn = DirectConn(channel: ch, handler: handler, target: t)
        let timer = el.scheduleTask(in: .seconds(bannerTimeout)) {
            handler.failBanner(TransportError.notIslet(L("Connected to %@, but it said nothing for %@ s", t.display, bannerTimeout)))
        }
        let line: String
        do {
            line = try await handler.banner.futureResult.get()
            timer.cancel()
        } catch {
            timer.cancel()
            ch.close(promise: nil)
            throw error
        }
        if line.hasPrefix("SSH-") {
            ch.close(promise: nil)
            throw TransportError.notIslet(L("%@ is SSH (%@)", t.display, line.prefix(40)))
        }
        guard let (proto, version) = HostdWire.parseBanner(line) else {
            ch.close(promise: nil)
            throw TransportError.notIslet(L("%@ answered “%@”", t.display, line.prefix(40)))
        }
        guard proto == HostdWire.proto else {
            ch.close(promise: nil)
            throw TransportError.protocolMismatch(L("islet-hostd %@ uses protocol generation %@, this islet uses %@. Update both to the same version", version, proto, HostdWire.proto))
        }
        guard let request else { return (conn, version, nil, ms) }
        let rtimer = el.scheduleTask(in: .seconds(responseTimeout)) {
            handler.failResponse(TransportError.serviceFailed(L("islet-hostd didn't respond for %@ s", responseTimeout)))
        }
        conn.write(request.line())
        let raw: Data
        do {
            raw = try await handler.response.futureResult.get()
            rtimer.cancel()
        } catch {
            rtimer.cancel()
            ch.close(promise: nil)
            throw error
        }
        guard let r = try? JSONDecoder().decode(HostdResponse.self, from: raw) else {
            ch.close(promise: nil)
            throw TransportError.notIslet(L("Unreadable response (%@ bytes)", raw.count))
        }
        guard r.ok else {
            ch.close(promise: nil)
            throw Self.error(from: r)
        }
        return (conn, version, r, ms)
    }

    /// Error from islet-hostd → the TransportError the UI uses to choose its wording
    static func error(from r: HostdResponse) -> TransportError {
        let msg = r.msg ?? ""
        switch r.err {
        case .token?: return .tokenRejected(msg)
        case .noCode?, .wrongCode?, .expired?, .codeDead?: return .pairRejected(code: r.err!.rawValue, message: msg, left: r.left)
        case .noHC?: return .serviceMissing(msg)
        // islet-hostd replies in the host's language (IsletWire/WireText.swift); recognize both wordings
        case .badRequest? where msg.contains("协议代数") || msg.range(of: "protocol generation", options: .caseInsensitive) != nil: // l10n-ignore: matches a word in islet-hostd's Chinese reply
            return .protocolMismatch(msg)
        default: return .serviceFailed(L("%@: %@", r.err?.rawValue ?? "?", msg))
        }
    }

    func write(_ d: Data) {
        var b = channel.allocator.buffer(capacity: d.count)
        b.writeBytes(d)
        channel.writeAndFlush(b, promise: nil)
    }

    func send(_ f: HostdFrame) {
        if directTrace, case .ping = f { directTraceLog("\(channel.localAddress?.port ?? 0) 发心跳") }
        write(f.encoded())
    }

    /// Pings: one every `interval`; after `misses` intervals in a row without any bytes, declare it dead and close the connection.
    /// Bytes on this connection count, and so do bytes on the other connections of the same transport (DirectRxClock)
    func startLiveness(interval: Double = HostdWire.pingInterval, misses: Int = HostdWire.pingMisses) {
        let el = channel.eventLoop
        let limit = interval * 1000 * Double(misses)
        handler.markRx()
        let p = el.scheduleRepeatedTask(initialDelay: .milliseconds(Int64(interval * 1000)), delay: .milliseconds(Int64(interval * 1000))) { [weak self] _ in
            self?.send(.ping)
        }
        let c = el.scheduleRepeatedTask(initialDelay: .milliseconds(200), delay: .milliseconds(200)) { [weak self] _ in
            guard let self else { return }
            let idle = nowMs() - max(self.handler.lastRx, self.handler.clock?.value ?? 0)
            if directTrace, idle > interval * 1000 + 1000 { directTraceLog("\(self.channel.localAddress?.port ?? 0) 已 \(Int(idle)) ms 没收到字节") }
            if idle > limit { self.handler.closeWith(TransportError.timedOut(seconds: idle / 1000)) }
        }
        pinger = p
        checker = c
        // Whichever side closes the connection (missed pings, the peer, close()), stop both timers, or they keep running until the object is released
        channel.closeFuture.whenComplete { _ in
            p.cancel()
            c.cancel()
        }
    }

    var millisecondsSinceLastByte: Double { nowMs() - handler.lastRx }

    func close() {
        pinger?.cancel()
        checker?.cancel()
        channel.close(promise: nil)
    }
}

/// Reads the banner and response lines, then splits frames
final class DirectHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer

    enum Phase { case banner, response, framed }

    let banner: EventLoopPromise<String>
    let response: EventLoopPromise<Data>
    let target: DirectTarget
    let clock: DirectRxClock?
    private var phase = Phase.banner
    private var line = Data()
    private var decoder = FrameDecoder()
    private var bannerDone = false
    private var responseDone = false
    private weak var context: ChannelHandlerContext?
    private var channel: Channel?

    private let lock = NSLock()
    private var _lastRx = nowMs()
    private var onFrame: ((HostdFrame) -> Void)?
    private var onClose: ((Error?) -> Void)?
    private var pending: [HostdFrame] = []
    private var closed: Error??
    private var closeError: Error?

    init(eventLoop: EventLoop, target: DirectTarget, clock: DirectRxClock? = nil) {
        banner = eventLoop.makePromise(of: String.self)
        response = eventLoop.makePromise(of: Data.self)
        self.target = target
        self.clock = clock
    }

    var lastRx: Double { lock.withLock { _lastRx } }
    func markRx() {
        lock.withLock { _lastRx = nowMs() }
        clock?.mark()
    }

    func setHandlers(onFrame: @escaping (HostdFrame) -> Void, onClose: @escaping (Error?) -> Void) {
        let (q, c) = lock.withLock { () -> ([HostdFrame], Error??) in
            self.onFrame = onFrame
            self.onClose = onClose
            let q = pending
            pending = []
            return (q, closed)
        }
        for f in q { onFrame(f) }
        if let c { onClose(c) }
    }

    /// Call only on the event loop
    func failBanner(_ e: Error) {
        guard !bannerDone else { return }
        bannerDone = true
        banner.fail(e)
        context?.close(promise: nil)
    }

    func failResponse(_ e: Error) {
        guard !responseDone else { return }
        responseDone = true
        response.fail(e)
        context?.close(promise: nil)
    }

    /// Close with a reason (missed pings). Any thread
    func closeWith(_ e: Error) {
        let ch: Channel? = lock.withLock {
            if closeError == nil { closeError = e }
            return channel
        }
        ch?.close(promise: nil)
    }

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
        lock.withLock { channel = context.channel }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        markRx()
        let b = unwrapInboundIn(data)
        let d = Data(b.readableBytesView)
        if directTrace { directTraceLog("收 \(d.count) 字节，阶段 \(phase)，\(context.channel.localAddress?.port ?? 0)") }
        switch phase {
        case .framed:
            deliver(d)
        case .banner, .response:
            line.append(d)
            while phase != .framed, let nl = line.firstIndex(of: 0x0A) {
                let one = Data(line[line.startIndex ..< nl])
                line = Data(line[(nl + 1)...])
                if phase == .banner {
                    phase = .response
                    if !bannerDone {
                        bannerDone = true
                        banner.succeed(String(decoding: one, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                } else {
                    phase = .framed
                    if !responseDone {
                        responseDone = true
                        response.succeed(one)
                    }
                }
            }
            if phase == .framed, !line.isEmpty {
                let rest = line
                line = Data()
                deliver(rest)
            } else if phase == .banner, line.count > 512 {
                // Not a line protocol (HTTP, for example, may never send a newline either): report “not islet-hostd”
                failBanner(TransportError.notIslet(L("%@ answered “%@”", target.display, String(decoding: line.prefix(40), as: UTF8.self))))
            } else if line.count > HostdWire.maxRequestLine {
                failResponse(TransportError.notIslet(L("Response too long")))
            }
        }
    }

    private func deliver(_ d: Data) {
        let frames: [HostdFrame]
        do { frames = try decoder.push(d) } catch {
            closeWith(TransportError.serviceFailed(L("Bad frame from islet-hostd: %@", error)))
            return
        }
        for f in frames {
            let h: ((HostdFrame) -> Void)? = lock.withLock {
                if onFrame == nil { pending.append(f) }
                return onFrame
            }
            h?(f)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        if !bannerDone {
            failBanner(TransportError.silentClose(L("%@ disconnected without a word after connecting", target.display)))
        }
        if !responseDone {
            responseDone = true
            response.fail(TransportError.closed(L("islet-hostd closed the connection without responding")))
        }
        let (h, e) = lock.withLock { () -> (((Error?) -> Void)?, Error?) in
            let e = closeError
            if onClose == nil { closed = .some(e) }
            return (onClose, e)
        }
        h?(e)
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        lock.withLock { if closeError == nil { closeError = TransportError.closed("\(error)") } }
        context.close(promise: nil)
    }
}

// MARK: - One stream (hc connect or one command)

public final class DirectStream: ExecStream, @unchecked Sendable {
    let conn: DirectConn
    private let lock = NSLock()
    private var onData: (@Sendable (Data) -> Void)?
    private var onClose: (@Sendable (Error?) -> Void)?
    private var pending: [Data] = []
    private var closedError: Error??
    private var stderr = Data()
    private var _exit: Int?

    init(conn: DirectConn) {
        self.conn = conn
        conn.handler.setHandlers(onFrame: { [weak self] f in self?.frame(f) }, onClose: { [weak self] e in self?.ended(e) })
        conn.startLiveness()
    }

    public var stderrText: String { lock.withLock { String(decoding: stderr, as: UTF8.self) } }
    public var exitStatus: Int? { lock.withLock { _exit } }

    public func write(_ data: Data) { conn.send(.data(data)) }
    public func close() { conn.close() }

    public func setHandlers(onData: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable (Error?) -> Void) {
        let (q, c) = lock.withLock { () -> ([Data], Error??) in
            self.onData = onData
            self.onClose = onClose
            let q = pending
            pending = []
            return (q, closedError)
        }
        for d in q { onData(d) }
        if let c { onClose(c) }
    }

    private func frame(_ f: HostdFrame) {
        switch f {
        case .data(let d):
            let h: (@Sendable (Data) -> Void)? = lock.withLock {
                if onData == nil { pending.append(d) }
                return onData
            }
            h?(d)
        case .stderr(let d):
            lock.withLock { if stderr.count < 4096 { stderr.append(d.prefix(4096 - stderr.count)) } }
        case .exit(let c):
            lock.withLock { _exit = Int(c) }
        default:
            break
        }
    }

    /// Same rule as the SSH exec channel (ExecHandler.channelInactive): 127 means “command not found”
    private func ended(_ e: Error?) {
        conn.close()
        let err: Error? = lock.withLock { () -> Error? in
            if let e { return e }
            if _exit == 0 || (stderr.isEmpty && _exit == nil) { return nil }
            let text = String(decoding: stderr, as: UTF8.self)
            if _exit == 127 { return TransportError.serviceMissing(String(text.prefix(300))) }
            return TransportError.serviceFailed(L("Process exited (%@) %@", _exit.map(String.init) ?? "?", String(text.prefix(300))))
        }
        let h: (@Sendable (Error?) -> Void)? = lock.withLock {
            if onClose == nil { closedError = .some(err) }
            return onClose
        }
        h?(err)
    }
}

// MARK: - Transport

public final class DirectTransport: ExecTransport, @unchecked Sendable {
    public let target: DirectTarget
    private let token: String
    private let group: EventLoopGroup
    public var kindTag: String { "DIRECT" }

    private let lock = NSLock()
    /// When a byte last arrived, shared by this transport's connections
    private let clock = DirectRxClock()
    private var control: DirectConn?
    private var onLost: (@Sendable (TransportError) -> Void)?
    private var finished = false
    private var _info: HostdHostInfo?
    private var _device: String?
    private var _connectMs: Double?
    private var _version: String?

    /// Ping interval (tests can shorten it)
    public var pingInterval: Double = HostdWire.pingInterval

    public init(target: DirectTarget, token: String, group: EventLoopGroup = MultiThreadedEventLoopGroup.singleton) {
        self.target = target
        self.token = token
        self.group = group
    }

    /// About the machine (available once connected): islet-hostd version, system, hc path
    public var hostInfo: HostdHostInfo? { lock.withLock { _info } }
    public var deviceID: String? { lock.withLock { _device } }
    public var connectMs: Double? { lock.withLock { _connectMs } }
    public var hostdVersion: String? { lock.withLock { _version } }

    public func setOnLost(_ handler: @escaping @Sendable (TransportError) -> Void) {
        lock.withLock { onLost = handler }
    }

    /// Connect, verify the token, and keep one connection that only carries pings: if it drops, the host counts as lost
    public func connect() async throws {
        let (c, v, r, ms) = try await DirectConn.open(target, request: HostdRequest(op: .auth, token: token), clock: clock, group: group)
        lock.withLock {
            control = c
            _info = r?.host
            _device = r?.device
            _connectMs = ms
            _version = v
        }
        c.handler.setHandlers(onFrame: { _ in }, onClose: { [weak self] e in
            self?.lost((e as? TransportError) ?? .closed(e.map { "\($0)" } ?? L("islet-hostd closed the connection")))
        })
        c.startLiveness(interval: pingInterval)
    }

    private func lost(_ e: TransportError) {
        let h: (@Sendable (TransportError) -> Void)? = lock.withLock {
            if finished { return nil }
            finished = true
            return onLost
        }
        h?(e)
    }

    public func openServiceStream() async throws -> ByteStream {
        try await open(HostdRequest(op: .open, token: token, stream: .hc))
    }

    public func openCommand(_ command: String, timeoutSeconds: Double) async throws -> ExecStream {
        try await open(HostdRequest(op: .open, token: token, stream: .exec, cmd: command), timeout: Int64(timeoutSeconds.rounded(.up)))
    }

    private func open(_ r: HostdRequest, timeout: Int64 = 15) async throws -> DirectStream {
        guard !lock.withLock({ finished }) else { throw TransportError.closed(L("Not connected")) }
        let (c, _, _, _) = try await DirectConn.open(target, request: r, responseTimeout: timeout, clock: clock, group: group)
        return DirectStream(conn: c)
    }

    /// For tests: milliseconds since the ping connection last received a byte
    public var millisecondsSinceLastByte: Double { lock.withLock { control }?.millisecondsSinceLastByte ?? -1 }

    public func close() {
        let c: DirectConn? = lock.withLock {
            finished = true
            let c = control
            control = nil
            return c
        }
        c?.close()
    }
}

// MARK: - Reachability, pairing, revoking itself

public enum DirectReach {
    public struct Result: Sendable, Equatable {
        public let connectMs: Double
        public let version: String
    }

    /// Only connect and read the banner, send nothing
    public static func probe(_ t: DirectTarget, group: EventLoopGroup = MultiThreadedEventLoopGroup.singleton) async throws -> Result {
        let (c, v, _, ms) = try await DirectConn.open(t, request: nil, group: group)
        c.close()
        return Result(connectMs: ms, version: v)
    }
}

public enum DirectPair {
    public struct Paired: Sendable, Equatable {
        public let token: String
        public let deviceID: String
        public let host: HostdHostInfo?
    }

    /// Trade the pairing code for a token (works once, void after 5 wrong tries, expires in 10 minutes; all checked on the host)
    public static func pair(_ t: DirectTarget, code: String, deviceName: String,
                            group: EventLoopGroup = MultiThreadedEventLoopGroup.singleton) async throws -> Paired
    {
        let (c, _, r, _) = try await DirectConn.open(t, request: HostdRequest(op: .pair, code: code, device: deviceName), group: group)
        c.close()
        guard let r, let token = r.token, let id = r.device else { throw TransportError.serviceFailed(L("No token in the pairing response")) }
        return Paired(token: token, deviceID: id, host: r.host)
    }

    /// Revoke itself with the token (when the host is removed, or the form is closed after pairing without connecting; ignored if unreachable)
    public static func unpair(_ t: DirectTarget, token: String, group: EventLoopGroup = MultiThreadedEventLoopGroup.singleton) async throws {
        let (c, _, _, _) = try await DirectConn.open(t, request: HostdRequest(op: .unpair, token: token), group: group)
        c.close()
    }
}

// MARK: - Commands to run on the host Mac (used in the UI and error texts)

/// Commands for the host Mac (DESIGN.md §27)
public enum HostdInstall {
    public static let defaultPort = HostdWire.defaultPort
    /// Installs the service, or upgrades it; starts it at every login; prints the address, port and a pairing code
    public static let installCommand = "curl -fsSL https://raw.githubusercontent.com/TbusOS/islet/main/scripts/install-hostd.sh | sh"
    /// Is it running, and on which address
    public static let statusCommand = "~/.local/bin/islet-hostd status"
    /// A new pairing code from the running service
    public static let pairCommand = "~/.local/bin/islet-hostd pair"
}
