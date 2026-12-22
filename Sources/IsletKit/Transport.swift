import Foundation

/// A two-way byte stream to the service on the host (currently herdr-core's `hc connect`).
/// SSH: an exec channel. Direct connection: a TCP connection to islet-hostd (DirectTransport.swift). The layer above (HCClient) sees only this.
public protocol ByteStream: AnyObject, Sendable {
    /// Callable from any thread; sent in call order
    func write(_ data: Data)
    /// Close from this side; onClose is called once afterwards
    func close()
    /// Set the data and close callbacks (called on the transport's own thread). Data that arrived earlier is buffered and delivered on setting.
    func setHandlers(onData: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable (Error?) -> Void)
}

/// A command running on the host: besides the byte stream, gives the start of stderr and the exit code
/// (without hc on the host, sh exits with 127 and the UI then says “herdr-core not installed”)
public protocol ExecStream: ByteStream {
    var stderrText: String { get }
    var exitStatus: Int? { get }
}

/// A way to connect to the host (DESIGN.md §11.6: SSH and direct connection over Tailscale; both speak the same protocol once connected).
/// SSH is `SSHTransport`, the direct connection is `DirectTransport` (second half of step 5, DESIGN.md §22).
public protocol HostTransport: AnyObject, Sendable {
    /// Name of the connection kind for the UI: SSH / DIRECT
    var kindTag: String { get }
    /// Open the connection, verify the host, sign in
    func connect() async throws
    /// Open a stream to the service on the host
    func openServiceStream() async throws -> ByteStream
    /// Called once when the connection is lost (declared dead by liveness detection, or closed by the peer). Not called for close().
    func setOnLost(_ handler: @escaping @Sendable (TransportError) -> Void)
    func close()
}

/// Errors of the connection layer, telling apart which step failed (herdrm #170: errors must state the cause).
/// Step 5 split “can't connect” into name not found, port refused and no response, so the UI can suggest the next step (`HostProblem`)
public indirect enum TransportError: Error, CustomStringConvertible, Equatable, Sendable {
    /// TCP connection failed (other causes)
    case unreachable(String)
    /// Port refused: the machine is there but nothing listens on this port (Remote Login is off, wrong port)
    case refused(String)
    /// No response: timeout or unreachable (off, asleep, wrong address, not on the same network)
    case noAnswer(String)
    /// Name not found (DNS / MagicDNS)
    case nameNotFound(String)
    /// What answers on this port isn't SSH
    case notSSH(String)
    /// First connection, host not trusted yet: got the fingerprint, then stopped before sending any credentials; waits for the user to confirm
    case hostKeyUnknown(fingerprint: String, algorithm: String)
    /// The host's fingerprint differs from the saved one: disconnected before sending credentials
    case hostKeyMismatch(expected: String, got: String)
    /// Private key or password rejected
    case authFailed(String)
    /// The machine doesn't allow this sign-in method (only passwords, or only keys, are enabled)
    case authMethodRefused(String)
    /// Handshake failed (usually no common algorithm: NIO SSH only supports aes-gcm and ed25519 / ecdsa, DESIGN.md §13.2 rule 8)
    case handshakeFailed(String)
    /// The service didn't start (exec refused, process exited)
    case serviceFailed(String)
    /// herdr-core not found on the host (`hc` isn't at the given path)
    case serviceMissing(String)
    /// Declared dead by liveness detection: no bytes for several intervals in a row
    case timedOut(seconds: Double)
    /// The peer closed the connection
    case closed(String)
    case notImplemented(String)
    /// Error on the jump host hop
    case atJump(TransportError)
    /// Direct connection: what answers on this port isn't islet-hostd (for example SSH's 22 was entered)
    case notIslet(String)
    /// Direct connection: connected, but the other side closed without a word (a forwarder in between, islet-hostd behind it not running)
    case silentClose(String)
    /// Direct connection: islet-hostd doesn't accept this token (revoked, or its data directory changed)
    case tokenRejected(String)
    /// Direct connection: pairing failed. `code` is the kind from islet-hostd (no-code, wrong-code, expired, code-dead), `left` how many tries remain
    case pairRejected(code: String, message: String, left: Int?)
    /// Direct connection: the two sides use different protocol generations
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

    /// Whether retrying makes sense: with a wrong fingerprint, a rejected sign-in or something not implemented it would fail again
    public var isRetryable: Bool {
        switch self {
        case .hostKeyMismatch, .hostKeyUnknown, .authFailed, .authMethodRefused, .notImplemented, .notSSH,
             .notIslet, .tokenRejected, .pairRejected, .protocolMismatch: return false
        case .atJump(let e): return e.isRetryable
        default: return true
        }
    }

    /// The innermost error, without the jump host layer
    public var innermost: TransportError {
        if case .atJump(let e) = self { return e.innermost }
        return self
    }

    public var isAtJump: Bool {
        if case .atJump = self { return true }
        return false
    }
}

/// A connection that can run commands on the host (both kinds can): for the stats helper, finding hc and claude for a new host, install rehearsal
public protocol ExecTransport: HostTransport {
    /// Run a command (passed to /bin/sh -c; over SSH, to the login shell's -c) and return its byte stream.
    /// Returns only after the host confirms it has started
    func openCommand(_ command: String, timeoutSeconds: Double) async throws -> ExecStream
}

public extension ExecTransport {
    /// Run a command, wait for it to end and collect stdout (up to 256 KB). For the checks when adding a host, not for large output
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
