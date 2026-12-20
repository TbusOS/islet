import Crypto
import Foundation
import NIOCore
import NIOPosix
import NIOSSH

/// SSH 目标：地址、端口、用户（沙盒读不到 ~/.ssh/config，所以 App 里填，DESIGN.md 11.2）
public struct SSHTarget: Sendable, Equatable, Codable {
    public var host: String
    public var port: Int
    public var user: String

    public init(host: String, port: Int = 22, user: String) {
        self.host = host
        self.port = port
        self.user = user
    }
}

/// 主机钥怎么认：首次信任后固定指纹，指纹不对就在发送凭据前断开（DESIGN.md 13.2）。
/// `askFirst`：添加主机时用。第一次连时拿到指纹就停（不发任何凭据），让用户在界面上点「信任」（UI-PLAN-v5 A）
public enum HostKeyPolicy: Sendable, Equatable {
    case pinned(String)
    case trustOnFirstUse
    case askFirst
}

/// 登录用什么：私钥，或者只用一次的密码（UI-PLAN-v5 A：密码只在内存里用一次，之后换成 islet 自己的密钥）
public enum SSHCredential: Sendable {
    case key(NIOSSHPrivateKey)
    case password(String)

    public var isPassword: Bool {
        if case .password = self { return true }
        return false
    }
}

/// 用 SwiftNIO SSH 连主机（E14 选定）。一条 TCP 连接上开多个通道：
/// 一个 exec 通道跑 `hc connect`，存活探针每隔 `probeInterval` 开一个通道再关（NIO 没有公开的 keepalive，规则 7）。
public final class SSHTransport: ExecTransport, @unchecked Sendable {
    public let target: SSHTarget
    public let policy: HostKeyPolicy
    public let serviceCommand: String
    public var kindTag: String { "SSH" }

    /// 存活检测：每隔 interval 逼服务器回一次话；连续 misses 个间隔没收到任何字节就判死
    public var probeInterval: TimeAmount = .seconds(2)
    public var probeMisses = 3

    /// 握手时实际看到的主机钥（首次信任时由调用方存下来）
    public var seenFingerprint: String? { lock.withLock { _seenFingerprint } }
    public var seenAlgorithm: String? { lock.withLock { _seenAlgorithm } }

    /// 跳板机（可选）：它的地址和指纹规则。跳板机用同一份凭据登录
    public let jump: (target: SSHTarget, policy: HostKeyPolicy)?
    /// 握手时看到的跳板机指纹
    public var seenJumpFingerprint: String? { lock.withLock { _seenJumpFingerprint } }
    /// TCP 连上（跳板机时是 direct-tcpip 通道开好）用了多久
    public var connectMs: Double? { lock.withLock { _connectMs } }

    private let credential: SSHCredential
    private let group: EventLoopGroup
    private let lock = NSLock()
    private var _seenFingerprint: String?
    private var _seenAlgorithm: String?
    private var _seenJumpFingerprint: String?
    private var _connectMs: Double?
    private var channel: Channel?
    private var jumpChannel: Channel?
    private var ssh: NIOSSHHandler?
    private var onLost: (@Sendable (TransportError) -> Void)?
    private var finished = false
    private var probeTask: RepeatedTask?
    private var checkTask: RepeatedTask?
    /// 计时用：连接里最后一次收到 TCP 字节的时刻
    private let rx = RxClock()

    public init(target: SSHTarget, credential: SSHCredential, hostKey: HostKeyPolicy, serviceCommand: String,
                jump: (target: SSHTarget, policy: HostKeyPolicy)? = nil,
                group: EventLoopGroup = MultiThreadedEventLoopGroup.singleton)
    {
        self.target = target
        self.credential = credential
        self.policy = hostKey
        self.serviceCommand = serviceCommand
        self.jump = jump
        self.group = group
    }

    public convenience init(target: SSHTarget, privateKey: NIOSSHPrivateKey, hostKey: HostKeyPolicy, serviceCommand: String,
                            group: EventLoopGroup = MultiThreadedEventLoopGroup.singleton)
    {
        self.init(target: target, credential: .key(privateKey), hostKey: hostKey, serviceCommand: serviceCommand, group: group)
    }

    /// 直接给私钥文件的字节（openssh-key-v1）。字节只在内存里解析，不落盘、不打印。
    public convenience init(target: SSHTarget, privateKeyBytes: Data, hostKey: HostKeyPolicy, serviceCommand: String) throws {
        self.init(target: target, privateKey: try OpenSSHKey.parse(privateKeyBytes), hostKey: hostKey, serviceCommand: serviceCommand)
    }

    public func setOnLost(_ handler: @escaping @Sendable (TransportError) -> Void) {
        lock.withLock { onLost = handler }
    }

    // MARK: 建连

    public func connect() async throws {
        let rx = self.rx
        rx.onInactive = { [weak self] in self?.lost(.closed(L("The other side closed the TCP connection"))) }
        let (ch, handler) = try await (jump == nil ? connectDirect(rx: rx) : connectViaJump(rx: rx))
        lock.withLock {
            channel = ch
            ssh = handler
        }
        startLiveness(on: ch.eventLoop)
    }

    private func makeHostCheck(_ policy: HostKeyPolicy, _ failure: FailureBox, jumpHop: Bool) -> HostKeyCheck {
        HostKeyCheck(policy: policy, failure: failure) { [weak self] fp, alg in
            self?.lock.withLock {
                if jumpHop {
                    self?._seenJumpFingerprint = fp
                } else {
                    self?._seenFingerprint = fp
                    self?._seenAlgorithm = alg
                }
            }
        }
    }

    /// 登录没成：按 FailureBox 里的具体原因报；没有具体原因时，没见到指纹算握手失败，见到了算登录被拒
    private static func authError(_ failure: FailureBox, sawKey: Bool, _ error: Error) -> TransportError {
        if let e = failure.error { return e }
        if !sawKey { return .handshakeFailed("\(error)") }
        return .authFailed("\(error)")
    }

    private func connectDirect(rx: RxClock) async throws -> (Channel, NIOSSHHandler) {
        let el = group.next()
        let authDone = el.makePromise(of: Void.self)
        let failure = FailureBox()
        let hostCheck = makeHostCheck(policy, failure, jumpHop: false)
        let auth = CredentialAuth(user: target.user, credential: credential, failure: failure)
        let bootstrap = ClientBootstrap(group: el)
            .connectTimeout(.seconds(10))
            .channelOption(ChannelOptions.socketOption(.tcp_nodelay), value: 1)
            .channelInitializer { ch in
                ch.eventLoop.makeCompletedFuture {
                    let handler = NIOSSHHandler(
                        role: .client(.init(userAuthDelegate: auth, serverAuthDelegate: hostCheck)),
                        allocator: ch.allocator, inboundChildChannelInitializer: nil)
                    try ch.pipeline.syncOperations.addHandlers([rx, handler, AuthWaiter(authDone, failure)])
                }
            }
        let t0 = nowMs()
        let ch: Channel
        do {
            ch = try await bootstrap.connect(host: target.host, port: target.port).get()
        } catch {
            throw Self.classifyConnect(error, target)
        }
        lock.withLock { _connectMs = nowMs() - t0 }
        do {
            try await authDone.futureResult.get()
        } catch {
            ch.close(promise: nil)
            throw Self.authError(failure, sawKey: seenFingerprint != nil, error)
        }
        return (ch, try await ch.pipeline.handler(type: NIOSSHHandler.self).get())
    }

    /// 经跳板机：先登录跳板机，再开一个 direct-tcpip 通道到主机，在这个通道的字节上再跑一条 SSH（E14 第 4 项的做法）
    private func connectViaJump(rx: RxClock) async throws -> (Channel, NIOSSHHandler) {
        guard let j = jump else { throw TransportError.closed(L("No jump host")) }
        let el = group.next()
        // 第一跳：跳板机
        let f1 = FailureBox()
        let auth1Done = el.makePromise(of: Void.self)
        let check1 = makeHostCheck(j.policy, f1, jumpHop: true)
        let auth1 = CredentialAuth(user: j.target.user, credential: credential, failure: f1)
        let b1 = ClientBootstrap(group: el)
            .connectTimeout(.seconds(10))
            .channelOption(ChannelOptions.socketOption(.tcp_nodelay), value: 1)
            .channelInitializer { ch in
                ch.eventLoop.makeCompletedFuture {
                    let handler = NIOSSHHandler(
                        role: .client(.init(userAuthDelegate: auth1, serverAuthDelegate: check1)),
                        allocator: ch.allocator, inboundChildChannelInitializer: nil)
                    try ch.pipeline.syncOperations.addHandlers([handler, AuthWaiter(auth1Done, f1)])
                }
            }
        let t0 = nowMs()
        let ch1: Channel
        do {
            ch1 = try await b1.connect(host: j.target.host, port: j.target.port).get()
        } catch {
            throw TransportError.atJump(Self.classifyConnect(error, j.target))
        }
        do {
            try await auth1Done.futureResult.get()
        } catch {
            ch1.close(promise: nil)
            throw TransportError.atJump(Self.authError(f1, sawKey: seenJumpFingerprint != nil, error))
        }
        let ssh1 = try await ch1.pipeline.handler(type: NIOSSHHandler.self).get()
        // 第二跳：经通道到主机
        let f2 = FailureBox()
        let auth2Done = el.makePromise(of: Void.self)
        let check2 = makeHostCheck(policy, f2, jumpHop: false)
        let auth2 = CredentialAuth(user: target.user, credential: credential, failure: f2)
        let tunnelP = el.makePromise(of: Channel.self)
        let origin = try SocketAddress(ipAddress: "127.0.0.1", port: 0)
        let dt = SSHChannelType.DirectTCPIP(targetHost: target.host, targetPort: target.port, originatorAddress: origin)
        el.execute {
            ssh1.createChannel(tunnelP, channelType: .directTCPIP(dt)) { child, _ in
                child.eventLoop.makeCompletedFuture {
                    let h2 = NIOSSHHandler(
                        role: .client(.init(userAuthDelegate: auth2, serverAuthDelegate: check2)),
                        allocator: child.allocator, inboundChildChannelInitializer: nil)
                    try child.pipeline.syncOperations.addHandlers([ChannelDataUnwrapper(), rx, h2, AuthWaiter(auth2Done, f2)])
                }
            }
        }
        let tunnel: Channel
        do {
            tunnel = try await tunnelP.futureResult.get()
        } catch {
            ch1.close(promise: nil)
            throw TransportError.unreachable(L("Jump host %@ can't reach %@:%@ (%@)", j.target.host, target.host, target.port, error))
        }
        lock.withLock {
            _connectMs = nowMs() - t0
            jumpChannel = ch1
        }
        do {
            try await auth2Done.futureResult.get()
        } catch {
            tunnel.close(promise: nil)
            ch1.close(promise: nil)
            lock.withLock { jumpChannel = nil }
            throw Self.authError(f2, sawKey: seenFingerprint != nil, error)
        }
        return (tunnel, try await tunnel.pipeline.handler(type: NIOSSHHandler.self).get())
    }

    /// NIO 的连接错误 → 用户能看懂的几种（名字查不到 / 端口拒绝 / 没有回应 / 其他）
    public static func classifyConnect(_ error: Error, _ t: SSHTarget) -> TransportError {
        let w = "\(t.host):\(t.port)"
        if let e = error as? NIOConnectionError {
            let errs = e.connectionErrors.map(\.error)
            if errs.isEmpty {
                return .nameNotFound(e.dnsAError.map { L("%@ (%@)", t.host, $0) } ?? t.host)
            }
            let all = errs.map { classifyOne($0, w) }
            if let r = all.first(where: { if case .refused = $0 { return true } else { return false } }) { return r }
            return all[0]
        }
        return classifyOne(error, w)
    }

    private static func classifyOne(_ e: Error, _ w: String) -> TransportError {
        if let io = e as? IOError {
            switch io.errnoCode {
            case ECONNREFUSED: return .refused(w)
            case ETIMEDOUT, EHOSTUNREACH, ENETUNREACH, EHOSTDOWN, ENETDOWN:
                return .noAnswer(L("%@ (%@)", w, String(cString: strerror(io.errnoCode))))
            default: break
            }
        }
        if let ce = e as? ChannelError, case .connectTimeout = ce { return .noAnswer(L("%@: no connection after 10 s", w)) }
        if e is SocketAddressError { return .nameNotFound(L("%@ (%@)", w, e)) }
        return .unreachable("\(w) \(e)")
    }

    // MARK: 存活检测（规则 7）

    private func startLiveness(on el: EventLoop) {
        rx.last = nowMs()
        let interval = probeInterval
        let limitMs = Double(interval.nanoseconds) / 1e6 * Double(probeMisses)
        let probe = el.scheduleRepeatedTask(initialDelay: interval, delay: interval) { [weak self] _ in
            guard let self, let ssh = self.lock.withLock({ self.ssh }) else { return }
            let p = el.makePromise(of: Channel.self)
            ssh.createChannel(p, channelType: .session) { child, _ in child.eventLoop.makeSucceededVoidFuture() }
            p.futureResult.whenSuccess { $0.close(promise: nil) }
        }
        let check = el.scheduleRepeatedTask(initialDelay: .milliseconds(200), delay: .milliseconds(200)) { [weak self] _ in
            guard let self else { return }
            let idle = nowMs() - self.rx.last
            if idle > limitMs { self.lost(.timedOut(seconds: idle / 1000)) }
        }
        lock.withLock {
            probeTask = probe
            checkTask = check
        }
    }

    /// 最后一次收到字节距今多少毫秒（给界面和测试程序看）
    public var millisecondsSinceLastByte: Double { nowMs() - rx.last }

    private func lost(_ reason: TransportError) {
        // 只在连上之后才算「断了」；建连过程中的失败由 connect() 抛出
        let handler: (@Sendable (TransportError) -> Void)? = lock.withLock {
            if finished || channel == nil { return nil }
            finished = true
            return onLost
        }
        guard let handler else { return }
        // 先报原因再关通道：关通道会顺带结束 hc 的流，后报的话原因会变成「流结束了」
        handler(reason)
        teardown()
    }

    private func teardown() {
        let (ch, p, c, j) = lock.withLock { () -> (Channel?, RepeatedTask?, RepeatedTask?, Channel?) in
            let r = (channel, probeTask, checkTask, jumpChannel)
            channel = nil
            ssh = nil
            probeTask = nil
            checkTask = nil
            jumpChannel = nil
            return r
        }
        p?.cancel()
        c?.cancel()
        ch?.close(promise: nil)
        j?.close(promise: nil)
    }

    public func close() {
        lock.withLock { finished = true }
        teardown()
    }

    // MARK: 开 exec 通道

    public func openServiceStream() async throws -> ByteStream {
        try await openExec(serviceCommand)
    }

    /// 开一个 session 通道并 exec 一条命令。等服务器回 ChannelSuccess 才算开好（规则 7：
    /// NIO 的请求 future 在「发出去」时就完成，不等服务器同意）。
    public func openExec(_ command: String, timeout: TimeAmount = .seconds(15)) async throws -> SSHExecStream {
        guard let (ch, ssh) = lock.withLock({ () -> (Channel, NIOSSHHandler)? in
            guard let c = channel, let s = ssh else { return nil }
            return (c, s)
        }) else { throw TransportError.closed(L("Not connected")) }
        let el = ch.eventLoop
        let stream = SSHExecStream()
        let childP = el.makePromise(of: Channel.self)
        el.execute {
            ssh.createChannel(childP, channelType: .session) { child, _ in
                child.eventLoop.makeCompletedFuture {
                    try child.pipeline.syncOperations.addHandler(stream.handler)
                }
            }
        }
        let child: Channel
        do { child = try await childP.futureResult.get() } catch {
            throw TransportError.serviceFailed(L("Opening a channel failed: %@", error))
        }
        stream.channel = child
        let reply = stream.handler.expectReply(on: el, timeout: timeout)
        try await child.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true)).get()
        let accepted: Bool
        do { accepted = try await reply.get() } catch {
            child.close(promise: nil)
            throw TransportError.serviceFailed(L("exec didn't respond: %@", error))
        }
        guard accepted else {
            child.close(promise: nil)
            throw TransportError.serviceFailed(L("The server refused to run %@", command))
        }
        return stream
    }

    /// ExecTransport：和 Tailscale 直连共用的「跑一条命令」（`run` 在 ExecTransport 的扩展里）
    public func openCommand(_ command: String, timeoutSeconds: Double) async throws -> ExecStream {
        try await openExec(command, timeout: .milliseconds(Int64(timeoutSeconds * 1000)))
    }
}

/// 一条命令的结果
public struct CommandResult: Sendable, Equatable {
    public var code: Int?
    public var out: String
    public var err: String

    public init(code: Int?, out: String, err: String) {
        self.code = code
        self.out = out
        self.err = err
    }

    /// `键=值` 一行一个，取出来（值里可以有 =）
    public var fields: [String: String] {
        var d: [String: String] = [:]
        for line in out.split(whereSeparator: \.isNewline) {
            guard let i = line.firstIndex(of: "=") else { continue }
            d[String(line[..<i])] = String(line[line.index(after: i)...])
        }
        return d
    }
}

final class OutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ d: Data) { lock.withLock { if data.count < 256 * 1024 { data.append(d) } } }
    var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
}

final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    /// 第一次调用返回 true，之后都是 false
    func claim() -> Bool { lock.withLock { if done { return false }; done = true; return true } }
}

func nowMs() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

// MARK: - exec 通道包装成 ByteStream

public final class SSHExecStream: ExecStream, @unchecked Sendable {
    let handler = ExecHandler()
    var channel: Channel?

    /// 进程写到 stderr 的前 4 KiB（hc 起不来时给界面看原因）
    public var stderrText: String { handler.stderrText }
    public var exitStatus: Int? { handler.exitStatus }

    public func write(_ data: Data) {
        guard let ch = channel else { return }
        var buf = ch.allocator.buffer(capacity: data.count)
        buf.writeBytes(data)
        ch.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(buf)), promise: nil)
    }

    public func close() {
        channel?.close(promise: nil)
    }

    public func setHandlers(onData: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable (Error?) -> Void) {
        handler.setHandlers(onData: onData, onClose: onClose)
    }
}

final class ExecHandler: ChannelDuplexHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData
    typealias OutboundIn = SSHChannelData
    typealias OutboundOut = SSHChannelData

    private let lock = NSLock()
    private var onData: (@Sendable (Data) -> Void)?
    private var onClose: (@Sendable (Error?) -> Void)?
    private var pending: [Data] = []
    private var closedError: Error??
    private var stderr = Data()
    private(set) var exitStatus: Int?
    private var reply: EventLoopPromise<Bool>?

    var stderrText: String { lock.withLock { String(decoding: stderr, as: UTF8.self) } }

    func setHandlers(onData: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable (Error?) -> Void) {
        let (queued, closed) = lock.withLock { () -> ([Data], Error??) in
            self.onData = onData
            self.onClose = onClose
            let q = pending
            pending = []
            return (q, closedError)
        }
        for d in queued { onData(d) }
        if let c = closed { onClose(c) }
    }

    private var replyTimeout: Scheduled<Void>?

    func expectReply(on el: EventLoop, timeout: TimeAmount) -> EventLoopFuture<Bool> {
        let p = el.makePromise(of: Bool.self)
        el.execute {
            self.reply = p
            self.replyTimeout = el.scheduleTask(in: timeout) { [weak self] in
                guard let self, let r = self.reply else { return }
                self.reply = nil
                r.fail(TransportError.serviceFailed(L("Timed out waiting for exec")))
            }
        }
        return p.futureResult
    }

    private func resolveReply(_ ok: Bool?) {
        replyTimeout?.cancel()
        replyTimeout = nil
        guard let r = reply else { return }
        reply = nil
        if let ok { r.succeed(ok) } else { r.fail(TransportError.closed(L("Channel closed"))) }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let d = unwrapInboundIn(data)
        guard case .byteBuffer(let b) = d.data else { return }
        let bytes = Data(b.readableBytesView)
        switch d.type {
        case .channel:
            let h: (@Sendable (Data) -> Void)? = lock.withLock {
                if onData == nil { pending.append(bytes) }
                return onData
            }
            h?(bytes)
        case .stdErr:
            lock.withLock { if stderr.count < 4096 { stderr.append(bytes.prefix(4096 - stderr.count)) } }
        default:
            break
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is ChannelSuccessEvent {
            resolveReply(true)
        } else if event is ChannelFailureEvent {
            resolveReply(false)
        } else if let e = event as? SSHChannelRequestEvent.ExitStatus {
            exitStatus = e.exitStatus
        }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        resolveReply(nil)
        // 127 是 shell 的「找不到这个命令」：主机上没有 herdr-core（或路径不对）
        let err: TransportError? = stderrText.isEmpty && exitStatus == nil ? nil :
            exitStatus == 127 ? TransportError.serviceMissing(String(stderrText.prefix(300))) :
            TransportError.serviceFailed(L("Process exited (%@) %@", exitStatus.map(String.init) ?? "?", String(stderrText.prefix(300))))
        let h: (@Sendable (Error?) -> Void)? = lock.withLock {
            if onClose == nil { closedError = .some(err) }
            return onClose
        }
        h?(err)
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        context.close(promise: nil)
    }
}

// MARK: - NIOSSH 委托

final class FailureBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _error: TransportError?
    private var _onGiveUp: ((TransportError) -> Void)?
    var error: TransportError? { lock.withLock { _error } }
    func set(_ e: TransportError) { lock.withLock { if _error == nil { _error = e } } }

    /// AuthWaiter 登记：登录方式用完了时直接结束等待
    var onGiveUp: ((TransportError) -> Void)? {
        get { lock.withLock { _onGiveUp } }
        set { lock.withLock { _onGiveUp = newValue } }
    }

    /// 凭据被拒、没有别的方式可试了。NIOSSH 在委托给 nil 之后不报错也不关连接，
    /// 不在这里结束等待的话，要等对方 sshd 的 LoginGraceTime 才断（实测连 mini 超过 5 分钟没动静，logs/step5a）
    func giveUp() {
        guard let e = error else { return }
        onGiveUp?(e)
    }
}

final class HostKeyCheck: NIOSSHClientServerAuthenticationDelegate {
    let policy: HostKeyPolicy
    let failure: FailureBox
    let onSeen: (String, String) -> Void

    init(policy: HostKeyPolicy, failure: FailureBox, onSeen: @escaping (String, String) -> Void) {
        self.policy = policy
        self.failure = failure
        self.onSeen = onSeen
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let fp = OpenSSHKey.fingerprint(hostKey)
        onSeen(fp, OpenSSHKey.algorithm(hostKey))
        if case .pinned(let expected) = policy, expected != fp {
            let e = TransportError.hostKeyMismatch(expected: expected, got: fp)
            failure.set(e)
            validationCompletePromise.fail(e)
        } else if case .askFirst = policy {
            // 拿到指纹就停：这时还没发任何凭据
            let e = TransportError.hostKeyUnknown(fingerprint: fp, algorithm: OpenSSHKey.algorithm(hostKey))
            failure.set(e)
            validationCompletePromise.fail(e)
        } else {
            validationCompletePromise.succeed(())
        }
    }
}

/// 按凭据给服务器一次：私钥或密码。第一次回调里 NIO 给的方式列表是固定的全集（E14 报告），
/// 所以「服务器不允许这种方式」要等第一次被拒后、看服务器回的「还能用哪些方式」才知道
final class CredentialAuth: NIOSSHClientUserAuthenticationDelegate {
    let user: String
    let credential: SSHCredential
    let failure: FailureBox
    var tried = false

    init(user: String, credential: SSHCredential, failure: FailureBox) {
        self.user = user
        self.credential = credential
        self.failure = failure
    }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>)
    {
        switch credential {
        case .key(let key):
            if !tried, availableMethods.contains(.publicKey) {
                tried = true
                nextChallengePromise.succeed(.init(username: user, serviceName: "", offer: .privateKey(.init(privateKey: key))))
                return
            }
            failure.set(tried && availableMethods.contains(.publicKey)
                ? .authFailed(L("The server didn't accept this private key (user %@)", user))
                : .authMethodRefused(L("The server doesn't allow key sign-in (user %@)", user)))
            failure.giveUp()
        case .password(let pw):
            if !tried, availableMethods.contains(.password) {
                tried = true
                nextChallengePromise.succeed(.init(username: user, serviceName: "", offer: .password(.init(password: pw))))
                return
            }
            failure.set(tried && availableMethods.contains(.password)
                ? .authFailed(L("Wrong password (user %@)", user))
                : .authMethodRefused(L("The server doesn't allow password sign-in (user %@)", user)))
            failure.giveUp()
        }
        nextChallengePromise.succeed(nil)
    }
}

/// SSH 通道里的数据 ↔ 裸字节：让另一条 SSH 能跑在 direct-tcpip 通道上（E14 `ChannelDataUnwrapper`）
final class ChannelDataUnwrapper: ChannelDuplexHandler {
    typealias InboundIn = SSHChannelData
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = SSHChannelData

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let d = unwrapInboundIn(data)
        guard case .channel = d.type, case .byteBuffer(let b) = d.data else { return }
        context.fireChannelRead(wrapInboundOut(b))
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        context.write(wrapOutboundOut(SSHChannelData(type: .channel, data: .byteBuffer(unwrapOutboundIn(data)))), promise: promise)
    }
}

/// 认证成功（或连接失败）时完成
final class AuthWaiter: ChannelInboundHandler {
    typealias InboundIn = Any
    let promise: EventLoopPromise<Void>
    let failure: FailureBox
    var done = false

    init(_ p: EventLoopPromise<Void>, _ failure: FailureBox) {
        promise = p
        self.failure = failure
        let el = p.futureResult.eventLoop
        failure.onGiveUp = { [weak self] e in el.execute { self?.giveUp(e) } }
    }

    /// 只在事件循环上调用：登录方式用完了，不再等（调用方关连接）
    private func giveUp(_ e: TransportError) {
        guard !done else { return }
        done = true
        promise.fail(e)
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is UserAuthSuccessEvent, !done {
            done = true
            promise.succeed(())
        }
        context.fireUserInboundEventTriggered(event)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        if !done {
            done = true
            promise.fail(error)
        }
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        if !done {
            done = true
            promise.fail(TransportError.closed(L("The connection closed before sign-in finished")))
        }
        context.fireChannelInactive()
    }
}

/// 放在 NIOSSHHandler 前面：记录最后一次收到 TCP 字节的时刻，TCP 断开时回调
final class RxClock: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer
    private let lock = NSLock()
    private var _last = nowMs()
    var last: Double {
        get { lock.withLock { _last } }
        set { lock.withLock { _last = newValue } }
    }
    var onInactive: (() -> Void)?

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        last = nowMs()
        context.fireChannelRead(data)
    }

    func channelInactive(context: ChannelHandlerContext) {
        onInactive?()
        context.fireChannelInactive()
    }
}

// MARK: - 能连通：只连 TCP、读 SSH 的第一行，不握手

/// 添加主机五步检查的第一步（UI-PLAN-v5 A「可达」）：量 TCP 建连的时间，读服务器的欢迎行，确认这个端口上是 SSH
public enum SSHReach {
    public struct Result: Sendable, Equatable {
        public let connectMs: Double
        public let banner: String
    }

    public static func probe(_ t: SSHTarget, connectTimeout: Int64 = 10, bannerTimeout: Int64 = 5,
                             group: EventLoopGroup = MultiThreadedEventLoopGroup.singleton) async throws -> Result
    {
        let el = group.next()
        let reader = BannerReader(promise: el.makePromise(of: String.self))
        let bootstrap = ClientBootstrap(group: el)
            .connectTimeout(.seconds(connectTimeout))
            .channelInitializer { ch in
                ch.eventLoop.makeCompletedFuture { try ch.pipeline.syncOperations.addHandler(reader) }
            }
        let t0 = nowMs()
        let ch: Channel
        do {
            ch = try await bootstrap.connect(host: t.host, port: t.port).get()
        } catch {
            throw SSHTransport.classifyConnect(error, t)
        }
        let ms = nowMs() - t0
        let timer = el.scheduleTask(in: .seconds(bannerTimeout)) {
            reader.finish(.failure(TransportError.notSSH(L("Connected to %@:%@, but it said nothing for %@ s", t.host, t.port, bannerTimeout))))
        }
        defer {
            timer.cancel()
            ch.close(promise: nil)
        }
        let banner = try await reader.promise.futureResult.get()
        guard banner.hasPrefix("SSH-") else {
            throw TransportError.notSSH(L("%@:%@ answered “%@”", t.host, t.port, banner.prefix(40)))
        }
        return Result(connectMs: ms, banner: banner)
    }
}

final class BannerReader: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    let promise: EventLoopPromise<String>
    private var buf = Data()
    private var done = false

    init(promise: EventLoopPromise<String>) { self.promise = promise }

    /// 只在事件循环上调用
    func finish(_ r: Result<String, Error>) {
        guard !done else { return }
        done = true
        promise.completeWith(r)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let b = unwrapInboundIn(data)
        buf.append(contentsOf: b.readableBytesView)
        if let nl = buf.firstIndex(of: 0x0A) {
            let line = String(decoding: buf[buf.startIndex ..< nl], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            finish(.success(line))
        } else if buf.count > 512 {
            finish(.success(String(decoding: buf.prefix(80), as: UTF8.self)))
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        finish(.failure(TransportError.notSSH(L("The other side closed the connection right after connecting"))))
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        finish(.failure(error))
        context.close(promise: nil)
    }
}
