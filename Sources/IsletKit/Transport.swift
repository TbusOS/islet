import Foundation

/// 一条到主机后台服务（现在是 herdr-core 的 `hc connect`）的双向字节流。
/// SSH 方式是 exec 通道；Tailscale 直连方式是到 islet-hostd 的一条 TCP 连接（DirectTransport.swift）。上层（HCClient）只看到这个接口。
public protocol ByteStream: AnyObject, Sendable {
    /// 任意线程可调；按调用顺序发出
    func write(_ data: Data)
    /// 主动关闭；之后会回调一次 onClose
    func close()
    /// 设置收数据和关闭的回调（回调在传输层自己的线程上）。设置之前到的数据会先缓存，设置时补发。
    func setHandlers(onData: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable (Error?) -> Void)
}

/// 主机上跑着的一条命令：除了字节流，还能拿到标准错误的开头和退出码
/// （主机上没有 hc 时 sh 退出 127，界面按它说「没装 herdr-core」）
public protocol ExecStream: ByteStream {
    var stderrText: String { get }
    var exitStatus: Int? { get }
}

/// 连主机的一种方式（DESIGN.md 11.6：SSH 和 Tailscale 直连两种，连上之后说同一套协议）。
/// SSH 是 `SSHTransport`，Tailscale 直连是 `DirectTransport`（第 5 步后一半，DESIGN.md 第 22 节）。
public protocol HostTransport: AnyObject, Sendable {
    /// 给界面看的方式名：SSH / TS
    var kindTag: String { get }
    /// 建连、校验主机、登录
    func connect() async throws
    /// 开一条到主机后台服务的流
    func openServiceStream() async throws -> ByteStream
    /// 连接断了（存活检测判死、对端关闭）时回调一次。主动 close() 不回调。
    func setOnLost(_ handler: @escaping @Sendable (TransportError) -> Void)
    func close()
}

/// 连接层的错误，分清是哪一步出的问题（herdrm #170：报错写清楚原因）。
/// 第 5 步把「连不上」细分成名字查不到、端口拒绝、没有回应几种，界面按它给下一步（`HostProblem`）
public indirect enum TransportError: Error, CustomStringConvertible, Equatable, Sendable {
    /// TCP 连不上（其他原因）
    case unreachable(String)
    /// 端口拒绝连接：那台机器在，但这个端口没人听（远程登录没开、端口填错）
    case refused(String)
    /// 没有回应：超时、到不了（关机、睡着、地址错、不在同一个网络）
    case noAnswer(String)
    /// 名字查不到（DNS / MagicDNS）
    case nameNotFound(String)
    /// 端口上回话的不是 SSH
    case notSSH(String)
    /// 第一次连、还没信任这台主机：已经拿到指纹，没有发送任何登录凭据就停了，等用户确认
    case hostKeyUnknown(fingerprint: String, algorithm: String)
    /// 主机指纹和存下的不一样：在发送凭据前就断开了
    case hostKeyMismatch(expected: String, got: String)
    /// 私钥或密码被拒
    case authFailed(String)
    /// 那台机器不允许这种登录方式（只开了密码，或只开了密钥）
    case authMethodRefused(String)
    /// 握手失败（多半是算法不匹配：NIO SSH 只支持 aes-gcm、ed25519 / ecdsa，DESIGN.md 13.2 规则 8）
    case handshakeFailed(String)
    /// 后台服务起不来（exec 被拒、进程退出）
    case serviceFailed(String)
    /// 主机上找不到 herdr-core（`hc` 不在给的路径上）
    case serviceMissing(String)
    /// 存活检测判死：连续多个间隔没收到任何字节
    case timedOut(seconds: Double)
    /// 对端关了连接
    case closed(String)
    case notImplemented(String)
    /// 跳板机那一跳出的错
    case atJump(TransportError)
    /// Tailscale 直连：端口上回话的不是 islet-hostd（比如填成了 SSH 的 22）
    case notIslet(String)
    /// Tailscale 直连：连上了但对方没说话就关了（中间有转发、后面的 islet-hostd 没在跑）
    case silentClose(String)
    /// Tailscale 直连：islet-hostd 不认这个令牌（吊销了、换过数据目录）
    case tokenRejected(String)
    /// Tailscale 直连：配对没成。`code` 是 islet-hostd 回的种类（no-code、wrong-code、expired、code-dead），`left` 是还能试几次
    case pairRejected(code: String, message: String, left: Int?)
    /// Tailscale 直连：两边的协议代数不一样
    case protocolMismatch(String)

    public var description: String {
        switch self {
        case .unreachable(let s): return L("Host unreachable: %@", s)
        case .refused(let s): return L("Port refused connection: %@", s)
        case .noAnswer(let s): return L("No response: %@", s)
        case .nameNotFound(let s): return L("Name not found: %@", s)
        case .notSSH(let s): return L("Not SSH on this port: %@", s)
        case .hostKeyUnknown(let fp, _): return L("First connection to this host; fingerprint %@ not confirmed yet", fp)
        case .hostKeyMismatch(let e, let g): return L("Host fingerprint mismatch (saved %@, now %@); disconnected without sending credentials", e, g)
        case .authFailed(let s): return L("Sign-in rejected: %@", s)
        case .authMethodRefused(let s): return L("Sign-in method not allowed: %@", s)
        case .handshakeFailed(let s): return L("Handshake failed (cipher mismatch?): %@", s)
        case .serviceFailed(let s): return L("Host service didn't start: %@", s)
        case .serviceMissing(let s): return L("herdr-core not found on the host: %@", s)
        case .timedOut(let s): return L("Connection not responding (no data for %@ s)", String(format: "%.1f", s))
        case .closed(let s): return L("Disconnected: %@", s)
        case .notImplemented(let s): return L("Not implemented yet: %@", s)
        case .atJump(let e): return L("Jump host: %@", e.description)
        case .notIslet(let s): return L("Not islet-hostd on this port: %@", s)
        case .silentClose(let s): return L("Connected, but the other side closed without a word: %@", s)
        case .tokenRejected(let s): return L("Token rejected: %@", s)
        case let .pairRejected(code, msg, _): return L("Pairing failed (%@): %@", code, msg)
        case .protocolMismatch(let s): return L("Protocol version mismatch: %@", s)
        }
    }

    /// 重试有没有意义：指纹不对、登录被拒、没实现，重试也一样
    public var isRetryable: Bool {
        switch self {
        case .hostKeyMismatch, .hostKeyUnknown, .authFailed, .authMethodRefused, .notImplemented, .notSSH,
             .notIslet, .tokenRejected, .pairRejected, .protocolMismatch: return false
        case .atJump(let e): return e.isRetryable
        default: return true
        }
    }

    /// 去掉跳板机那层，看最里面是哪种错
    public var innermost: TransportError {
        if case .atJump(let e) = self { return e.innermost }
        return self
    }

    public var isAtJump: Bool {
        if case .atJump = self { return true }
        return false
    }
}

/// 能在主机上跑命令的连接（两种方式都能）：读数助手、添加主机时找 hc 和 claude、安装演练都靠它
public protocol ExecTransport: HostTransport {
    /// 跑一条命令（交给 /bin/sh -c；SSH 是登录 shell 的 -c），返回它的字节流。
    /// 等主机确认开起来了才返回
    func openCommand(_ command: String, timeoutSeconds: Double) async throws -> ExecStream
}

public extension ExecTransport {
    /// 跑一条命令，等它结束，收齐标准输出（最多 256 KB）。给添加主机时的检查用，不是给大输出用的
    func run(_ command: String, timeout: Double = 20) async throws -> CommandResult {
        let s = try await openCommand(command, timeoutSeconds: 15)
        let out = OutputBox()
        let once = OnceFlag()
        return try await withCheckedThrowingContinuation { cont in
            s.setHandlers(onData: { out.append($0) }, onClose: { _ in
                guard once.claim() else { return }
                cont.resume(returning: CommandResult(code: s.exitStatus, out: out.text, err: s.stderrText))
            })
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard once.claim() else { return }
                s.close()
                cont.resume(throwing: TransportError.serviceFailed(L("Command didn't finish in %@ s", Int(timeout))))
            }
        }
    }
}
