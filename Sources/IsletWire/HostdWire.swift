import Foundation

// MARK: - islet-hostd 的线上格式（DESIGN.md 第 22 节）
//
// 只用 Foundation：主机上的小服务（islet-hostd）和 App 里的 IsletKit 都用它，服务的二进制不用带 NIO。
//
//   连上 ──> 服务先发一行欢迎行  ISLET-HOSTD/1 0.1.0
//   客户端发一行 JSON 请求（pair / auth / open / unpair），服务回一行 JSON
//   open 和 auth 成功后改成分帧：1 字节类型 + 4 字节长度（大端）+ 内容
//      d 数据（客户端 → 子进程标准输入；子进程标准输出 → 客户端）
//      e 子进程的标准错误    x 子进程退出（4 字节退出码，被信号杀死是 128 + 信号）
//      p / q 心跳和回应      c 客户端的标准输入到头了
//
// 为什么要分帧，不直接转字节：要带回标准错误和退出码（主机上没有 hc 时 sh 退出 127，界面按它说「没装 herdr-core」，
// 和 SSH 那条路一样）；要能发心跳（连接卡死时几秒内知道，SSH 那条路靠探针通道，规则 7）。

public enum HostdWire {
    /// 协议代数。改了帧或请求的含义就加一，旧的客户端连上时按欢迎行里的代数报「版本不对」
    public static let proto = 1
    public static let bannerPrefix = "ISLET-HOSTD/"
    /// 默认端口：没有特别的含义，只是避开常见服务（不是 Tailscale 的端口，也不是 SSH）
    public static let defaultPort = 47811
    /// 请求行最长多少字节（读数助手的脚本经 exec 传过去，base64 后约 40 KB）
    public static let maxRequestLine = 512 * 1024
    /// 一帧最长多少字节
    public static let maxFrame = 4 * 1024 * 1024
    /// 配对码：10 分钟有效、错 5 次作废、只能用一次（UI-PLAN-v5 A）
    public static let codeTTL: TimeInterval = 600
    public static let codeAttempts = 5
    /// 心跳：客户端每 2 秒一次，连续 3 个间隔没收到任何字节就判死（和 SSH 那条路的探针一样，SSHTransport.probeInterval）
    public static let pingInterval: Double = 2
    public static let pingMisses = 3
    /// 服务这边：30 秒没收到客户端任何字节（心跳也没有）就关掉这条连接、结束它的子进程
    public static let serverIdleLimit: Double = 30
    /// 握手（欢迎行、请求、回应）多久没完成就断
    public static let handshakeTimeout: Double = 10

    public static func banner(version: String) -> String { "\(bannerPrefix)\(proto) \(version)\n" }

    /// `ISLET-HOSTD/1 0.1.0` → (1, "0.1.0")；不是这个格式返回 nil
    public static func parseBanner(_ line: String) -> (proto: Int, version: String)? {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix(bannerPrefix) else { return nil }
        let rest = t.dropFirst(bannerPrefix.count)
        let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
        guard let p = parts.first.flatMap(Int.init) else { return nil }
        return (p, parts.count > 1 ? parts[1] : "?")
    }

    /// 配对码只认数字：「481 902」「481-902」都按 481902 算；不是 6 位返回 nil
    public static func normalizeCode(_ s: String) -> String? {
        let d = s.filter { $0.isASCII && $0.isNumber }
        return d.count == 6 ? d : nil
    }
}

/// 一行 JSON 请求
public struct HostdRequest: Codable, Equatable, Sendable {
    public enum Op: String, Codable, Sendable {
        /// 用配对码换长期令牌
        case pair
        /// 只验令牌，之后这条连接只收发心跳（App 用它判断「主机还在」）
        case auth
        /// 验令牌，再接到一个子进程：hc connect 或一条命令
        case open
        /// 用令牌吊销自己（App 里删掉这台主机、或配对后没点「连接」就关了表单）
        case unpair
    }

    public enum Stream: String, Codable, Sendable { case hc, exec }

    public var v: Int
    public var op: Op
    public var token: String?
    public var code: String?
    /// 配对时报的设备名（列设备时给人看）
    public var device: String?
    public var stream: Stream?
    /// exec：交给 /bin/sh -c 的命令（和 SSH 的 exec 一样）
    public var cmd: String?

    public init(op: Op, token: String? = nil, code: String? = nil, device: String? = nil, stream: Stream? = nil, cmd: String? = nil) {
        v = HostdWire.proto
        self.op = op
        self.token = token
        self.code = code
        self.device = device
        self.stream = stream
        self.cmd = cmd
    }

    public func line() -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var d = (try? e.encode(self)) ?? Data("{}".utf8)
        d.append(0x0A)
        return d
    }

    /// 日志里用：不写令牌、配对码、命令原文
    public var redacted: String {
        var s = "op=\(op.rawValue)"
        if let st = stream { s += " stream=\(st.rawValue)" }
        if let c = cmd { s += " cmd=\(c.count)字" }  // l10n-ignore: log only
        if token != nil { s += " token=…" }
        if code != nil { s += " code=…" }
        if let d = device { s += " device=\(d)" }
        return s
    }
}

/// 那台机器的基本情况（auth、open、pair 成功时带上）
public struct HostdHostInfo: Codable, Equatable, Sendable {
    public var hostd: String
    public var os: String
    public var arch: String
    public var user: String
    public var home: String
    /// 找到的 hc 路径；nil = 没装 herdr-core
    public var hc: String?

    public init(hostd: String, os: String, arch: String, user: String, home: String, hc: String?) {
        self.hostd = hostd
        self.os = os
        self.arch = arch
        self.user = user
        self.home = home
        self.hc = hc
    }
}

/// 一行 JSON 回应
public struct HostdResponse: Codable, Equatable, Sendable {
    /// 出错的种类（客户端按它分出界面上的说法）
    public enum Err: String, Codable, Sendable {
        /// 那台机器上现在没有配对码
        case noCode = "no-code"
        case wrongCode = "wrong-code"
        case expired
        /// 错到上限，作废了
        case codeDead = "code-dead"
        /// 令牌不认（吊销了、换过数据目录）
        case token
        /// 没装 herdr-core
        case noHC = "no-hc"
        /// 连接太多
        case busy
        case badRequest = "bad-request"
        /// 起子进程失败
        case spawn
    }

    public var ok: Bool
    public var err: Err?
    public var msg: String?
    /// pair 成功：长期令牌（只出现这一次）和设备号
    public var token: String?
    public var device: String?
    /// wrong-code：这个码还能试几次
    public var left: Int?
    public var host: HostdHostInfo?

    public init(ok: Bool, err: Err? = nil, msg: String? = nil, token: String? = nil, device: String? = nil, left: Int? = nil, host: HostdHostInfo? = nil) {
        self.ok = ok
        self.err = err
        self.msg = msg
        self.token = token
        self.device = device
        self.left = left
        self.host = host
    }

    public func line() -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var d = (try? e.encode(self)) ?? Data(#"{"ok":false}"#.utf8)
        d.append(0x0A)
        return d
    }
}

// MARK: - 分帧

public enum HostdFrame: Equatable, Sendable {
    case data(Data)
    case stderr(Data)
    case exit(Int32)
    case ping
    case pong
    /// 客户端的标准输入到头了（服务关掉子进程的标准输入）
    case eof

    var typeByte: UInt8 {
        switch self {
        case .data: return UInt8(ascii: "d")
        case .stderr: return UInt8(ascii: "e")
        case .exit: return UInt8(ascii: "x")
        case .ping: return UInt8(ascii: "p")
        case .pong: return UInt8(ascii: "q")
        case .eof: return UInt8(ascii: "c")
        }
    }

    public func encoded() -> Data {
        var payload = Data()
        switch self {
        case .data(let d), .stderr(let d): payload = d
        case .exit(let c):
            var be = UInt32(bitPattern: c).bigEndian
            payload = Data(bytes: &be, count: 4)
        default: break
        }
        var out = Data(capacity: 5 + payload.count)
        out.append(typeByte)
        var n = UInt32(payload.count).bigEndian
        out.append(Data(bytes: &n, count: 4))
        out.append(payload)
        return out
    }
}

public enum FrameError: Error, Equatable, CustomStringConvertible {
    case tooBig(Int)
    case unknownType(UInt8)
    case badExit

    public var description: String {
        switch self {
        case .tooBig(let n): return HL("a frame of \(n) bytes is over the limit", "一帧 \(n) 字节，超过上限")
        case .unknownType(let t): return HL("unknown frame type 0x\(String(t, radix: 16))", "认不得的帧类型 0x\(String(t, radix: 16))")
        case .badExit: return HL("exit frame is not 4 bytes", "退出帧不是 4 字节")
        }
    }
}

/// 收字节、切成帧（字节可以任意切碎了来）
public struct FrameDecoder: Sendable {
    private var buf = Data()
    public let maxFrame: Int

    public init(maxFrame: Int = HostdWire.maxFrame) { self.maxFrame = maxFrame }

    public var buffered: Int { buf.count }

    public mutating func push(_ d: Data) throws -> [HostdFrame] {
        buf.append(d)
        var out: [HostdFrame] = []
        while buf.count >= 5 {
            let s = buf.startIndex
            let t = buf[s]
            let n = Int(UInt32(buf[s + 1]) << 24 | UInt32(buf[s + 2]) << 16 | UInt32(buf[s + 3]) << 8 | UInt32(buf[s + 4]))
            guard n <= maxFrame else { throw FrameError.tooBig(n) }
            guard buf.count >= 5 + n else { break }
            let payload = Data(buf[(s + 5) ..< (s + 5 + n)])
            buf = Data(buf[(s + 5 + n)...])
            switch t {
            case UInt8(ascii: "d"): out.append(.data(payload))
            case UInt8(ascii: "e"): out.append(.stderr(payload))
            case UInt8(ascii: "x"):
                guard payload.count == 4 else { throw FrameError.badExit }
                let v = payload.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
                out.append(.exit(Int32(bitPattern: v)))
            case UInt8(ascii: "p"): out.append(.ping)
            case UInt8(ascii: "q"): out.append(.pong)
            case UInt8(ascii: "c"): out.append(.eof)
            default: throw FrameError.unknownType(t)
            }
        }
        return out
    }
}
