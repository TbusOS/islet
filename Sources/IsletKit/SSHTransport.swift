import Crypto
import Foundation
import NIOCore
import NIOPosix
import NIOSSH

/// SSH target: address, port, user (the sandbox can't read ~/.ssh/config, so they are entered in the app, DESIGN.md §11.2)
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

/// How the host key is checked: pinned after the first trust; on a mismatch, disconnect before sending credentials (DESIGN.md §13.2).
/// `askFirst`: for adding a host. The first connection stops at the fingerprint (no credentials sent) so the user can click “Trust” (UI-PLAN-v5 A)
public enum HostKeyPolicy: Sendable, Equatable {
    case pinned(String)
    case trustOnFirstUse
    case askFirst
}

/// What to sign in with: a private key, or a one-time password (UI-PLAN-v5 A: kept in memory for that one use, then replaced by islet's own key)
public enum SSHCredential: Sendable {
    case key(NIOSSHPrivateKey)
    case password(String)

    public var isPassword: Bool {
        if case .password = self { return true }
        return false
    }
}

/// Connects to the host with SwiftNIO SSH (chosen in E14). Several channels on one TCP connection:
/// an exec channel runs `hc connect`; the liveness probe opens and closes a channel every `probeInterval` (NIO has no public keepalive, rule 7).
public final class SSHTransport: ExecTransport, @unchecked Sendable {
    public let target: SSHTarget
    public let policy: HostKeyPolicy
    public let serviceCommand: String
    public var kindTag: String { "SSH" }

    /// Liveness: make the server respond once per interval; no bytes at all for `probeMisses` intervals in a row means the connection is dead
    public var probeInterval: TimeAmount = .seconds(2)
    public var probeMisses = 3

    /// The host key actually seen in the handshake (on first trust the caller saves it)
    public var seenFingerprint: String? { lock.withLock { _seenFingerprint } }
    public var seenAlgorithm: String? { lock.withLock { _seenAlgorithm } }

    /// Jump host (optional): its address and fingerprint policy. The same credentials are used to sign in to it
    public let jump: (target: SSHTarget, policy: HostKeyPolicy)?
    /// The jump host's fingerprint seen in the handshake
    public var seenJumpFingerprint: String? { lock.withLock { _seenJumpFingerprint } }
    /// How long the TCP connect took (with a jump host: until the direct-tcpip channel was open)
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
    /// For timing: when the last TCP bytes arrived on this connection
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

    /// Takes the bytes of a private key file (openssh-key-v1). They are parsed in memory only, never written to disk or printed.
    public convenience init(target: SSHTarget, privateKeyBytes: Data, hostKey: HostKeyPolicy, serviceCommand: String) throws {
        self.init(target: target, privateKey: try OpenSSHKey.parse(privateKeyBytes), hostKey: hostKey, serviceCommand: serviceCommand)
    }

    public func setOnLost(_ handler: @escaping @Sendable (TransportError) -> Void) {
        lock.withLock { onLost = handler }
    }

    // MARK: Connecting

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

    /// Sign-in failed: use the specific reason in FailureBox; without one, no fingerprint seen means the handshake failed, otherwise a refused sign-in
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

    /// Via a jump host: sign in to it, open a direct-tcpip channel to the host, then run another SSH over that channel's bytes (as in E14, item 4)
    private func connectViaJump(rx: RxClock) async throws -> (Channel, NIOSSHHandler) {
        guard let j = jump else { throw TransportError.closed(L("No jump host")) }
        let el = group.next()
        // First hop: the jump host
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
        // Second hop: through the channel to the host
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

    /// NIO connection errors → the few kinds a user can understand (name not found / port refused / no response / other)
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

    // MARK: Liveness (rule 7)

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

    /// Milliseconds since the last bytes arrived (for the UI and test programs)
    public var millisecondsSinceLastByte: Double { nowMs() - rx.last }

    private func lost(_ reason: TransportError) {
        // Only counts as a lost connection once connected; failures while connecting are thrown by connect()
        let handler: (@Sendable (TransportError) -> Void)? = lock.withLock {
            if finished || channel == nil { return nil }
            finished = true
            return onLost
        }
        guard let handler else { return }
        // Report the reason before closing the channel: closing also ends hc's stream, and reported later the reason would become "the stream ended"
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

    // MARK: Opening exec channels

    public func openServiceStream() async throws -> ByteStream {
        try await openExec(serviceCommand)
    }

    /// Opens a session channel and execs a command. It counts as open only when the server answers ChannelSuccess (rule 7:
    /// NIO's request future completes when the request is sent, without waiting for the server to accept it).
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

    /// ExecTransport: "run a command", shared with the Tailscale direct connection (`run` is in the ExecTransport extension)
    public func openCommand(_ command: String, timeoutSeconds: Double) async throws -> ExecStream {
        try await openExec(command, timeout: .milliseconds(Int64(timeoutSeconds * 1000)))
    }
}

/// Result of a command
public struct CommandResult: Sendable, Equatable {
    public var code: Int?
    public var out: String
    public var err: String

    public init(code: Int?, out: String, err: String) {
        self.code = code
        self.out = out
        self.err = err
    }

    /// Reads `key=value` lines, one per line (the value may contain =)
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
    /// Returns true on the first call and false on all later ones
    func claim() -> Bool { lock.withLock { if done { return false }; done = true; return true } }
}

func nowMs() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

// MARK: - An exec channel wrapped as a ByteStream

public final class SSHExecStream: ExecStream, @unchecked Sendable {
    let handler = ExecHandler()
    var channel: Channel?

    /// The first 4 KiB the process wrote to stderr (so the UI can show why hc didn't start)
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
        // 127 is the shell's "command not found": no herdr-core on the host (or the path is wrong)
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

// MARK: - NIOSSH delegates

final class FailureBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _error: TransportError?
    private var _onGiveUp: ((TransportError) -> Void)?
    var error: TransportError? { lock.withLock { _error } }
    func set(_ e: TransportError) { lock.withLock { if _error == nil { _error = e } } }

    /// Set by AuthWaiter: ends the wait at once when there are no sign-in methods left
    var onGiveUp: ((TransportError) -> Void)? {
        get { lock.withLock { _onGiveUp } }
        set { lock.withLock { _onGiveUp = newValue } }
    }

    /// The credentials were refused and there is nothing else to try. After the delegate returns nil, NIOSSH neither reports an error nor closes
    /// the connection; without ending the wait here it lasts until sshd's LoginGraceTime (tested on the host: over 5 minutes of silence, logs/step5a)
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
            // Stop once we have the fingerprint: no credentials have been sent yet
            let e = TransportError.hostKeyUnknown(fingerprint: fp, algorithm: OpenSSHKey.algorithm(hostKey))
            failure.set(e)
            validationCompletePromise.fail(e)
        } else {
            validationCompletePromise.succeed(())
        }
    }
}

/// Offers the credentials to the server once: private key or password. In the first callback NIO's method list is always the full set (E14 report),
/// so "the server doesn't allow this method" is known only after the first refusal, from the server's list of methods that can continue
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

/// Data in an SSH channel ↔ raw bytes: lets another SSH run over a direct-tcpip channel (E14 `ChannelDataUnwrapper`)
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

/// Completes when authentication succeeds (or the connection fails)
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

    /// Call only on the event loop: no sign-in methods left, stop waiting (the caller closes the connection)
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

/// Sits in front of NIOSSHHandler: records when the last TCP bytes arrived and calls back when TCP disconnects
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

// MARK: - Reachability: connect TCP and read the first SSH line, no handshake

/// First of the five checks when adding a host (UI-PLAN-v5 A “Reachable”): times the TCP connect and reads the banner to confirm this port speaks SSH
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

    /// Call only on the event loop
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
