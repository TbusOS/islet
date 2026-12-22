import Foundation

// MARK: - islet-hostd wire format (DESIGN.md §22)
//
// Foundation only: both the small service on the host (islet-hostd) and IsletKit in the app use it, so the service binary doesn't need NIO.
//
//   connected ──> the service first sends a banner line  ISLET-HOSTD/1 0.1.0
//   the client sends one line of JSON as the request (pair / auth / open / unpair), the service answers with one line of JSON
//   after open and auth succeed, both sides switch to frames: 1 byte type + 4 bytes length (big-endian) + content
//      d data (client → child's stdin; child's stdout → client)
//      e child's stderr      x child exited (4-byte exit code; killed by a signal: 128 + signal)
//      p / q ping and reply  c end of the client's stdin
//
// Why frames instead of plain bytes: stderr and the exit code have to come back (without hc on the host sh exits with 127 and the UI says herdr-core
// isn't installed, same as over SSH), and there have to be pings (a hung connection shows within seconds; SSH uses a probe channel for this, rule 7).

public enum HostdWire {
    /// Protocol version. Add one when the meaning of a frame or request changes; an older client then reports a version mismatch from the banner
    public static let proto = 1
    /// Version of islet-hostd built from this source; its release tag is hostd-v<version>
    public static let hostdVersion = "0.2.0"
    public static let bannerPrefix = "ISLET-HOSTD/"
    /// Default port: no special meaning, it only avoids common services (it isn't Tailscale's port, nor SSH's)
    public static let defaultPort = 47811
    /// Maximum length of a request line in bytes (the stats helper's script is sent through exec, about 40 KB as base64)
    public static let maxRequestLine = 512 * 1024
    /// Maximum length of a frame in bytes
    public static let maxFrame = 4 * 1024 * 1024
    /// Pairing code: valid for 10 minutes, void after 5 wrong tries, can be used only once (UI-PLAN-v5 A)
    public static let codeTTL: TimeInterval = 600
    public static let codeAttempts = 5
    /// Ping: the client sends one every 2 seconds; no bytes for 3 intervals in a row means dead (same as the SSH probe, SSHTransport.probeInterval)
    public static let pingInterval: Double = 2
    public static let pingMisses = 3
    /// Service side: after 30 seconds without any byte from the client (not even a ping) it closes the connection and ends its child process
    public static let serverIdleLimit: Double = 30
    /// Disconnect if the handshake (banner, request, response) takes longer than this
    public static let handshakeTimeout: Double = 10

    public static func banner(version: String) -> String { "\(bannerPrefix)\(proto) \(version)\n" }

    /// `ISLET-HOSTD/1 0.1.0` → (1, "0.1.0"); nil if it isn't in this format
    public static func parseBanner(_ line: String) -> (proto: Int, version: String)? {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix(bannerPrefix) else { return nil }
        let rest = t.dropFirst(bannerPrefix.count)
        let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
        guard let p = parts.first.flatMap(Int.init) else { return nil }
        return (p, parts.count > 1 ? parts[1] : "?")
    }

    /// Only the digits of a pairing code count: “481 902” and “481-902” are both 481902; nil if there aren't 6 digits
    public static func normalizeCode(_ s: String) -> String? {
        let d = s.filter { $0.isASCII && $0.isNumber }
        return d.count == 6 ? d : nil
    }
}

/// A request, one line of JSON
public struct HostdRequest: Codable, Equatable, Sendable {
    public enum Op: String, Codable, Sendable {
        /// Exchange a pairing code for a long-lived token
        case pair
        /// Only checks the token; after that the connection carries only pings (the app uses it to tell whether the host is still there)
        case auth
        /// Checks the token, then connects to a child process: hc connect or a command
        case open
        /// Revoke this token itself (host removed in the app, or form closed after pairing without clicking “Connect”)
        case unpair
    }

    public enum Stream: String, Codable, Sendable { case hc, exec }

    public var v: Int
    public var op: Op
    public var token: String?
    public var code: String?
    /// Device name given when pairing (shown when listing devices)
    public var device: String?
    public var stream: Stream?
    /// exec: the command passed to /bin/sh -c (same as exec over SSH)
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

    /// For logs: leaves out the token, the pairing code and the text of the command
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

/// Basic facts about that machine (included when auth, open and pair succeed)
public struct HostdHostInfo: Codable, Equatable, Sendable {
    public var hostd: String
    public var os: String
    public var arch: String
    public var user: String
    public var home: String
    /// Path of the hc that was found; nil = herdr-core isn't installed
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

/// A response, one line of JSON
public struct HostdResponse: Codable, Equatable, Sendable {
    /// Kind of error (the client chooses the wording in the UI from it)
    public enum Err: String, Codable, Sendable {
        /// That machine has no pairing code right now
        case noCode = "no-code"
        case wrongCode = "wrong-code"
        case expired
        /// Too many wrong tries, the code is void
        case codeDead = "code-dead"
        /// Token not recognised (revoked, or the data directory was changed)
        case token
        /// herdr-core isn't installed
        case noHC = "no-hc"
        /// Too many connections
        case busy
        case badRequest = "bad-request"
        /// Starting the child process failed
        case spawn
    }

    public var ok: Bool
    public var err: Err?
    public var msg: String?
    /// pair succeeded: the long-lived token (shown only this once) and the device ID
    public var token: String?
    public var device: String?
    /// wrong-code: how many tries are left for this code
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

// MARK: - Frames

public enum HostdFrame: Equatable, Sendable {
    case data(Data)
    case stderr(Data)
    case exit(Int32)
    case ping
    case pong
    /// End of the client's stdin (the service closes the child's stdin)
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

/// Takes bytes and cuts them into frames (the bytes may arrive split anywhere)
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
