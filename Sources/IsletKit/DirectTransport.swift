import Foundation
// 直连的线上格式（欢迎行、请求、帧）App 和 islet-probe 也要用，跟着 IsletKit 一起导出
@_exported import IsletWire
import NIOCore
import NIOPosix

// MARK: - Tailscale 直连（第 5 步后一半，DESIGN.md 11.6、第 22 节）
//
//   islet ── TCP ──> 那台 Mac 上的 islet-hostd（只听 127.0.0.1 或 Tailscale 地址，流量靠 Tailscale 加密）
//     REACH：连上、读欢迎行（ISLET-HOSTD/1 版本），量延迟
//     PAIR： 第一次用 6 位配对码换长期令牌；之后每条连接先交令牌
//     之后：每条流一条 TCP 连接——hc connect 一条、读数助手一条、检查时跑的命令各一条；
//           另有一条只收发心跳的（auth），它断了就当主机断了（和 SSH 的探针一样，2 秒一次，3 次没回就判死）
//
// 等对方的欢迎行到了才发令牌：端口填错、连到别的服务时，令牌不会发给它（多等一个往返）。

/// 直连的地址和端口
public struct DirectTarget: Codable, Equatable, Sendable {
    public var host: String
    public var port: Int

    public init(host: String, port: Int = HostdWire.defaultPort) {
        self.host = host
        self.port = port
    }

    /// `100.64.1.2:47811`、`[fd7a::1]:47811`
    public var display: String { host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)" }

    /// 连接错误分类沿用 SSH 那边的（名字查不到、端口拒绝、没有回应）
    public var asSSHTarget: SSHTarget { SSHTarget(host: host, port: port, user: "") }
}

/// 调试用：环境变量 ISLET_DIRECT_TRACE=1 时把每次收到的字节数、心跳等待打到标准错误
let directTrace = ProcessInfo.processInfo.environment["ISLET_DIRECT_TRACE"] == "1"
func directTraceLog(_ s: String) {
    FileHandle.standardError.write(Data("[direct \(String(format: "%.3f", nowMs() / 1000))] \(s)\n".utf8))
}

/// 一个直连传输共用的「最后一次收到字节」：同一台主机的几条连接里任何一条收到字节，都算主机活着。
/// 和 SSH 那条路一样按整条连接算（SSH 是一条 TCP 上跑几个通道，任何通道的字节都算）。
/// 没有它时，取回大文件占满了窄带宽，心跳连接的回应排在后面 6 秒以上，主机明明在回数据也被判死（DESIGN.md 22 节）
final class DirectRxClock: @unchecked Sendable {
    private let lock = NSLock()
    private var last = nowMs()
    func mark() { lock.withLock { last = nowMs() } }
    var value: Double { lock.withLock { last } }
}

/// 一条到 islet-hostd 的 TCP 连接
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

    /// 连上、读欢迎行；给了请求就发出去、读回应。回应不是 ok 时抛对应的 TransportError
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

    /// islet-hostd 回的错 → 界面按它分说法的 TransportError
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

    /// 心跳：每 interval 发一次；连续 misses 个间隔没收到任何字节就判死、关连接。
    /// 「收到字节」算这条连接自己的，也算同一个传输里别的连接的（DirectRxClock）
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
        // 连接不管从哪头关的（心跳判死、对面关、close()），两个定时任务都跟着停，不然会一直空转到对象释放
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

/// 读欢迎行和回应行，之后切帧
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

    /// 只在事件循环上调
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

    /// 带着原因关（心跳判死）。任意线程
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
                // 不是行协议（比如 HTTP 不回车也有可能）：按「不是 islet-hostd」报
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

// MARK: - 一条流（hc connect 或一条命令）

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

    /// 和 SSH 的 exec 通道一样的判法（ExecHandler.channelInactive）：127 是「找不到命令」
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

// MARK: - 传输

public final class DirectTransport: ExecTransport, @unchecked Sendable {
    public let target: DirectTarget
    private let token: String
    private let group: EventLoopGroup
    public var kindTag: String { "DIRECT" }

    private let lock = NSLock()
    /// 这个传输的几条连接共用的「最后一次收到字节」
    private let clock = DirectRxClock()
    private var control: DirectConn?
    private var onLost: (@Sendable (TransportError) -> Void)?
    private var finished = false
    private var _info: HostdHostInfo?
    private var _device: String?
    private var _connectMs: Double?
    private var _version: String?

    /// 心跳间隔（测试可以改小）
    public var pingInterval: Double = HostdWire.pingInterval

    public init(target: DirectTarget, token: String, group: EventLoopGroup = MultiThreadedEventLoopGroup.singleton) {
        self.target = target
        self.token = token
        self.group = group
    }

    /// 那台机器的情况（连上后才有）：islet-hostd 版本、系统、hc 路径
    public var hostInfo: HostdHostInfo? { lock.withLock { _info } }
    public var deviceID: String? { lock.withLock { _device } }
    public var connectMs: Double? { lock.withLock { _connectMs } }
    public var hostdVersion: String? { lock.withLock { _version } }

    public func setOnLost(_ handler: @escaping @Sendable (TransportError) -> Void) {
        lock.withLock { onLost = handler }
    }

    /// 连上、验令牌，留一条只收发心跳的连接：它断了就当主机断了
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

    /// 测试用：这条心跳连接最后一次收到字节距今多少毫秒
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

// MARK: - 能连通、配对、吊销自己

public enum DirectReach {
    public struct Result: Sendable, Equatable {
        public let connectMs: Double
        public let version: String
    }

    /// 只连上、读欢迎行，不发任何东西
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

    /// 用配对码换令牌（码只能用一次，错 5 次作废，10 分钟过期，都在主机那边判）
    public static func pair(_ t: DirectTarget, code: String, deviceName: String,
                            group: EventLoopGroup = MultiThreadedEventLoopGroup.singleton) async throws -> Paired
    {
        let (c, _, r, _) = try await DirectConn.open(t, request: HostdRequest(op: .pair, code: code, device: deviceName), group: group)
        c.close()
        guard let r, let token = r.token, let id = r.device else { throw TransportError.serviceFailed(L("No token in the pairing response")) }
        return Paired(token: token, deviceID: id, host: r.host)
    }

    /// 用令牌吊销自己（删掉主机、配对后没点连接就关了表单时调；连不上就算了）
    public static func unpair(_ t: DirectTarget, token: String, group: EventLoopGroup = MultiThreadedEventLoopGroup.singleton) async throws {
        let (c, _, _, _) = try await DirectConn.open(t, request: HostdRequest(op: .unpair, token: token), group: group)
        c.close()
    }
}

// MARK: - 那台 Mac 上要跑的命令（界面、报错文案用）

/// islet-hostd 装在哪、怎么起。下载地址还没定（DESIGN.md 22.8），这一版先手动把二进制拷到 `~/.local/bin`
public enum HostdInstall {
    public static let defaultPort = HostdWire.defaultPort
    public static let binPath = "~/.local/bin/islet-hostd"
    /// 起服务：自己挑 Tailscale 地址、默认端口，打出地址、端口和一个配对码
    public static let upCommand = "~/.local/bin/islet-hostd up"
    /// 服务已经在跑时再要一个配对码
    public static let pairCommand = "~/.local/bin/islet-hostd pair"
    /// 列出、吊销已配对的设备
    public static let devicesCommand = "~/.local/bin/islet-hostd devices"
}
