import Foundation
import IsletWire
import NIOSSH

// MARK: - Step 5: the five checks when adding a host (UI-PLAN-v5 A, DESIGN.md §21)
//
//   Reachable ── TCP connects and the SSH banner arrives; measures latency
//   Host key  ── first time: stop once we have the fingerprint, send no credentials, wait for “Trust”; changed: stop in red
//   Sign in   ── a private key, or a password that is used only once
//   Service   ── find herdr-core (hc); its hello should have terminal.put and machine.exec; see whether it has put_chunks
//   Claude    ── find claude and see if it is signed in, via herdr-core's machine.exec (same environment as sessions; SSH can't read the GUI Keychain)
//
// An error stops the check at that step and says what is fine, what is wrong and what you can do (HostProblem).
//
// Tailscale direct connection (second half of step 5, DESIGN.md §22) has four checks: Reachable → Pair → Service → Claude.
// “Pair” replaces Host key and Sign in: the first time, a 6-digit pairing code is exchanged for a long-lived token; after that the token is checked.

public enum CheckStep: Int, CaseIterable, Sendable, Comparable {
    case reach, identity, signIn, pair, service, claude

    public static func < (a: CheckStep, b: CheckStep) -> Bool { a.rawValue < b.rawValue }

    /// The checks this kind of connection goes through (the UI draws from this instead of assuming five)
    public static func steps(for kind: HostConfig.Kind) -> [CheckStep] {
        kind == .tailscale ? [.reach, .pair, .service, .claude] : [.reach, .identity, .signIn, .service, .claude]
    }

    /// Uppercase readout tag (UI-PLAN-v5 A wireframe)
    public var tag: String {
        switch self {
        case .reach: return "REACH"
        case .identity: return "IDENTITY"
        case .signIn: return "SIGN IN"
        case .pair: return "PAIR"
        case .service: return "SERVICE"
        case .claude: return "CLAUDE"
        }
    }

    public var title: String {
        switch self {
        case .reach: return L("Reachable")
        case .identity: return L("Host key")
        case .signIn: return L("Sign in")
        case .pair: return L("Pair")
        case .service: return L("Service")
        case .claude: return "Claude"
        }
    }

    /// Description shown before the check gets to this step
    public var idle: String {
        switch self {
        case .reach: return L("Address and port; measures latency")
        case .identity: return L("On first connect, you confirm the host key fingerprint")
        case .signIn: return L("Private key, or a one-time password")
        case .pair: return L("Pairs once with the 6-digit code, then checks the token")
        case .service: return L("herdr-core on the host Mac and its version")
        case .claude: return L("Finds claude and checks whether it is signed in")
        }
    }
}

/// One problem: what happened, what is fine, what you can do (UI-PLAN-v5 A “on error, expand only the step that failed”, section G)
public struct HostProblem: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case nameNotFound, refused, noAnswer, notSSH, unreachable
        case hostKeyUnknown, hostKeyChanged, handshake
        case keyRejected, passwordWrong, keyNotAllowed, passwordNotAllowed, keyUnreadable
        case serviceMissing, serviceOld, serviceFailed
        case claudeMissing, claudeLoggedOut
        case lost, other
        // Tailscale direct connection
        case notIslet, hostdSilent, tokenRejected, codeWrong, codeExpired, codeDead, noCode, protocolOld
    }

    public var kind: Kind
    public var step: CheckStep
    /// It happened on the jump host hop
    public var atJump: Bool
    /// One sentence: what happened
    /// title, fine and fix are stored as LText (key + args) and resolved in the current language when shown: the problem block stays on screen and must follow a language switch
    public var titleText: LText
    /// What is fine (may be empty)
    public var fineText: LText
    /// What you can do
    public var fixText: LText
    /// Raw error (shown collapsed, written to the log)
    public var detail: String
    /// The new fingerprint after a change (for “Trust the New Fingerprint”). It used to be parsed out of the Chinese raw error, which stops working once errors are in English
    public var newFingerprint: String?

    public var title: String { titleText.string }
    public var fine: String { fineText.string }
    public var fix: String { fixText.string }

    public init(kind: Kind, step: CheckStep, atJump: Bool = false, title: LText, fine: LText = .empty, fix: LText, detail: String = "") {
        self.kind = kind
        self.step = step
        self.atJump = atJump
        self.titleText = title
        self.fineText = fine
        self.fixText = fix
        self.detail = detail
    }

    /// Whether retrying can help: with a changed fingerprint, wrong credentials or a method that isn't allowed, it can't
    public var retryHelps: Bool {
        switch kind {
        case .hostKeyChanged, .hostKeyUnknown, .keyRejected, .passwordWrong, .keyNotAllowed, .passwordNotAllowed, .keyUnreadable, .handshake,
             .notIslet, .tokenRejected, .codeWrong, .codeExpired, .codeDead, .noCode, .protocolOld:
            return false
        default:
            return true
        }
    }

    /// The one line in the dock (short)
    public var short: String {
        switch kind {
        case .nameNotFound: return L("Name not found")
        case .refused: return L("Port refused connection")
        case .noAnswer: return L("No response")
        case .notSSH: return L("Not SSH on this port")
        case .unreachable: return L("Can't connect")
        case .hostKeyUnknown: return L("Fingerprint not confirmed")
        case .hostKeyChanged: return L("Fingerprint changed")
        case .handshake: return L("Handshake failed")
        case .keyRejected: return L("Key rejected")
        case .passwordWrong: return L("Wrong password")
        case .keyNotAllowed: return L("Key sign-in not allowed")
        case .passwordNotAllowed: return L("Password sign-in not allowed")
        case .keyUnreadable: return L("Key unusable")
        case .serviceMissing: return L("herdr-core not installed")
        case .serviceOld: return L("herdr-core too old")
        case .serviceFailed: return L("herdr-core won't start")
        case .claudeMissing: return L("claude not found")
        case .claudeLoggedOut: return L("Claude not signed in")
        case .lost: return L("Connection lost")
        case .other: return L("Can't connect")
        case .notIslet: return L("Not the islet service on this port")
        case .hostdSilent: return L("islet service not answering")
        case .tokenRejected: return L("Token rejected, pair again")
        case .codeWrong: return L("Wrong pairing code")
        case .codeExpired: return L("Pairing code expired")
        case .codeDead: return L("Pairing code used up")
        case .noCode: return L("No pairing code")
        case .protocolOld: return L("Version mismatch")
        }
    }

    /// Connection-layer error → problem. `name` is the host's display name; `wasOnline`: it was connected a moment ago (no response then usually means asleep).
    /// `method` is the kind of connection: for the same error (such as port refused), what you can do differs between the two
    public static func from(_ error: Error, step: CheckStep, name: String, target: SSHTarget, jump: SSHTarget? = nil,
                            wasOnline: Bool = false, method: HostConfig.Kind = .ssh) -> HostProblem
    {
        let direct = method == .tailscale
        if let p = error as? OpenSSHKey.ParseError {
            return HostProblem(kind: .keyUnreadable, step: .signIn, title: T("This private key can't be used"),
                               fix: LText(verbatim: p.description), detail: "\(p)")
        }
        if let e = error as? HostProblemError { return e.problem }
        if let l = error as? LinkLost {
            return HostProblem(kind: .lost, step: .reach, title: T("Lost the connection to %@", name),
                               fine: T("Your sessions are still running on the host Mac; nothing is lost"), fix: T("Reconnecting automatically; you can also click “Reconnect Now”"), detail: l.reason)
        }
        guard let te = error as? TransportError else {
            let text = "\(error)"
            // HCClient turns the reason a stream ended into a string: when hc is missing the shell exits with 127
            // Both wordings are recognized: the error is written in the language active when it happened
            if Self.saysNoHC(text) {
                return serviceMissing(name: name, detail: text, method: method)
            }
            return HostProblem(kind: .other, step: step, title: T("Can't connect to %@", name), fix: T("Click “Retry” to try again. If it keeps happening, send the raw error below to the developers"), detail: text)
        }
        let atJump = te.isAtJump
        let who: Any = atJump ? T("jump host %@", jump?.host ?? "") : name
        let addr = atJump ? (jump ?? target) : target
        let detail = te.description
        var p: HostProblem
        switch te.innermost {
        case .nameNotFound:
            p = HostProblem(kind: .nameNotFound, step: .reach, title: T("Can't find a host named “%@”", addr.host),
                            fix: T("Check the spelling. With Tailscale, make sure Tailscale is on on this Mac and MagicDNS is enabled, or enter the 100.x address directly"))
        case .refused where direct:
            p = HostProblem(kind: .refused, step: .reach, title: T("%@:%@ refused the connection", addr.host, addr.port),
                            fine: T("The machine is online (it answered “refused”)"),
                            fix: T("The islet service isn't running on this port. Run the install command in Terminal on the host Mac: it installs the service or starts it again, and prints the address and port to enter (default %@). Paired devices stay paired", HostdInstall.defaultPort))
        case .refused:
            p = HostProblem(kind: .refused, step: .reach, title: T("%@:%@ refused the connection", addr.host, addr.port),
                            fine: T("The machine is online (it answered “refused”)"),
                            fix: addr.port == 22
                                ? T("On the host Mac, turn on System Settings → General → Sharing → Remote Login")
                                : T("No SSH on port %@. macOS Remote Login uses port 22; or turn on Remote Login on the host Mac", addr.port))
        case .noAnswer, .timedOut:
            p = HostProblem(kind: .noAnswer, step: .reach,
                            title: wasOnline ? T("%@ isn't responding; it may be asleep", who) : T("%@ isn't responding", who),
                            fix: direct
                                ? T("The host Mac may be asleep or off, Tailscale may be off on one of the two Macs (both need it on, signed in to the same account), or the address is wrong. Wake it and click “Retry”. If it's a full-time host, turn off automatic sleep in its System Settings → Energy")
                                : T("The host Mac may be asleep or off, the address may be wrong, or it's on another network (with Tailscale, both sides need it on). Wake it (press a key or open the lid) and click “Retry”. If it's a full-time host, turn off automatic sleep in its System Settings → Energy"))
        case .notSSH:
            p = HostProblem(kind: .notSSH, step: .reach, title: T("%@:%@ is not SSH", addr.host, addr.port),
                            fine: T("The address is reachable"), fix: T("Wrong port? macOS Remote Login uses 22"))
        case .unreachable:
            p = HostProblem(kind: .unreachable, step: .reach, title: T("Can't reach %@:%@", addr.host, addr.port),
                            fix: jump != nil ? T("Signed in to the jump host, but it can't reach the host. Check the host address (it must be reachable from the jump host) and whether the jump host allows forwarding (AllowTcpForwarding)") : T("Check the address and port, then click “Retry”"))
        case .hostKeyUnknown(let fp, let alg):
            let keyFile = alg.replacingOccurrences(of: "ssh-", with: "").replacingOccurrences(of: "ecdsa-sha2-nistp256", with: "ecdsa")
            p = HostProblem(kind: .hostKeyUnknown, step: .identity,
                            title: atJump ? T("First connection to the jump host: confirm its fingerprint") : T("First connection to this host: confirm its fingerprint"),
                            fine: T("The address is reachable and SSH is answering; no sign-in details have been sent yet"),
                            fix: T("On that machine, run `ssh-keygen -lf /etc/ssh/ssh_host_%@_key.pub`. If the fingerprint matches %@, click “Trust”", keyFile, fp))
        case .hostKeyMismatch(let expected, let got):
            p = HostProblem(kind: .hostKeyChanged, step: .identity, title: T("%@'s fingerprint is different from last time", who),
                            fine: T("No sign-in details have been sent"),
                            fix: T("This is expected if the host Mac was reinstalled or replaced: once the new fingerprint (%@) checks out, click “I've Verified It, Trust the New Fingerprint…”. Otherwise don't connect: you may be reaching a different machine. Last saved: %@", got, expected))
            p.newFingerprint = got
        case .handshakeFailed:
            p = HostProblem(kind: .handshake, step: .identity, title: T("SSH handshake with %@ failed", who),
                            fine: T("The address is reachable"),
                            fix: T("islet supports only aes-gcm ciphers and ed25519 / ecdsa host keys. The built-in macOS Remote Login is fine; third-party SSH servers need these algorithms enabled"))
        case .authFailed(let s):
            let pw = Self.saysPassword(s)
            p = HostProblem(kind: pw ? .passwordWrong : .keyRejected, step: .signIn,
                            title: pw ? T("%@ didn't accept this password", who) : T("%@ didn't accept this private key", who),
                            fine: T("The address and fingerprint are fine"),
                            fix: pw ? T("Enter it again (the login password of this user on the host Mac; it's case-sensitive), or use a private key file instead")
                                : T("Check the user name; add the matching public key (the .pub file with the same name) to ~/.ssh/authorized_keys on the host Mac; or use a password instead and let islet install its own key"))
        case .authMethodRefused(let s):
            let pw = Self.saysPassword(s)
            p = HostProblem(kind: pw ? .passwordNotAllowed : .keyNotAllowed, step: .signIn,
                            title: pw ? T("%@ doesn't allow password sign-in", who) : T("%@ doesn't allow key sign-in", who),
                            fine: T("The address and fingerprint are fine"),
                            fix: pw ? T("Use a private key file instead") : T("Use a password instead, or enable key sign-in (PubkeyAuthentication) in that machine's sshd settings"))
        case .serviceMissing(let s):
            return serviceMissing(name: name, detail: s, method: method)
        case .serviceFailed(let s):
            p = HostProblem(kind: .serviceFailed, step: .service, title: T("herdr-core won't start on %@", name),
                            fine: direct ? T("The islet service is running and the token is valid") : T("SSH sign-in works"),
                            fix: T("In Terminal on the host Mac, run `hc server status` to see why. If the install is broken, install it again (the command is in the Service step)"), detail: s)
        case .closed:
            p = HostProblem(kind: .lost, step: step, title: T("Lost the connection to %@", who), fix: T("Reconnecting automatically; you can also click “Retry”"))
        case .notImplemented(let s):
            p = HostProblem(kind: .other, step: step, title: T("Not available yet"), fix: LText(verbatim: s))
        case .atJump:
            p = HostProblem(kind: .other, step: step, title: T("Can't connect to %@", who), fix: T("Click “Retry”"))
        case .notIslet(let s):
            p = HostProblem(kind: .notIslet, step: .reach, title: T("%@:%@ is not the islet service", addr.host, addr.port),
                            fine: T("The address is reachable"),
                            fix: Self.saysSSH(s) ? T("This is an SSH port. Direct needs the islet-hostd port (default %@); to use SSH, go back and choose SSH", HostdInstall.defaultPort)
                                : T("Wrong port? islet-hostd uses %@ by default; running `%@` on the host Mac prints the address and port it listens on", HostdInstall.defaultPort, HostdInstall.statusCommand))
        case .silentClose:
            p = HostProblem(kind: .hostdSilent, step: .reach, title: T("Connected to %@:%@, but the islet service didn't answer", addr.host, addr.port),
                            fine: T("The address is reachable"),
                            fix: T("There's probably a forwarder in between (port forward, proxy) and islet-hostd behind it isn't running. Run the install command in Terminal on the host Mac to start it, then click “Retry”"))
        case .tokenRejected:
            p = HostProblem(kind: .tokenRejected, step: .pair, title: T("%@ no longer accepts this computer's token", name),
                            fine: T("The address is reachable and the islet service is running"),
                            fix: T("The token was revoked, or islet-hostd on the host Mac changed its data directory. Run `%@` on the host Mac to get a new 6-digit pairing code, click “Pair Again” and enter it", HostdInstall.pairCommand))
        case let .pairRejected(code, _, left):
            switch code {
            case "wrong-code":
                p = HostProblem(kind: .codeWrong, step: .pair, title: left.map { T("Wrong pairing code (%@ tries left)", $0) } ?? T("Wrong pairing code"),
                                fine: T("The address is reachable and the islet service is running"),
                                fix: T("Check the 6 digits islet-hostd printed in Terminal on the host Mac, enter them again and click “Test”"))
            case "expired":
                p = HostProblem(kind: .codeExpired, step: .pair, title: T("The pairing code expired (codes are valid for 10 minutes)"),
                                fine: T("The address is reachable and the islet service is running"),
                                fix: T("Run `%@` on the host Mac for a new pairing code, enter it here and click “Test”", HostdInstall.pairCommand))
            case "code-dead":
                p = HostProblem(kind: .codeDead, step: .pair, title: T("Wrong code 5 times; the pairing code is no longer valid"),
                                fine: T("The address is reachable and the islet service is running"),
                                fix: T("Run `%@` again on the host Mac for a new pairing code. If codes keep failing, make sure this address really is your own Mac", HostdInstall.pairCommand))
            default:
                p = HostProblem(kind: .noCode, step: .pair, title: T("%@ has no pairing code right now", name),
                                fine: T("The address is reachable and the islet service is running"),
                                fix: T("A pairing code works only once. Run `%@` on the host Mac to get one, enter it here and click “Test”", HostdInstall.pairCommand))
            }
        case .protocolMismatch(let s):
            p = HostProblem(kind: .protocolOld, step: .reach, title: T("islet and islet-hostd on the host Mac are different versions"),
                            fine: T("The address is reachable and the islet service is running"), fix: LText(verbatim: s))
        }
        p.atJump = atJump
        p.detail = detail
        return p
    }

    // The three helpers below recognize errors written by IsletKit itself (TransportError descriptions, errors thrown by SSHTransport and DirectTransport).
    // An error is written in the language active when it happened, so both the Chinese and the English wording are recognized
    // l10n-ignore-begin: matches Chinese wording in error text; not shown to users
    static func saysPassword(_ s: String) -> Bool {
        s.contains("密码") || s.range(of: "password", options: .caseInsensitive) != nil
    }

    static func saysSSH(_ s: String) -> Bool {
        s.contains("是 SSH") || s.contains(" is SSH")
    }

    static func saysNoHC(_ s: String) -> Bool {
        s.contains("找不到 herdr-core") || s.contains("（127）") || s.contains("herdr-core not found") || s.contains("(127)")
    }
    // l10n-ignore-end

    public static func serviceMissing(name: String, detail: String = "", method: HostConfig.Kind = .ssh) -> HostProblem {
        HostProblem(kind: .serviceMissing, step: .service, title: T("herdr-core isn't on %@", name),
                    fine: method == .tailscale ? T("The islet service is running and the token is valid") : T("SSH sign-in works"),
                    fix: T("islet uses herdr-core to keep sessions running on the host Mac. In Terminal on the host Mac, run the install command (it installs into ~/.local/bin, no admin rights needed), then click “Retry”"),
                    detail: detail)
    }
}

/// Throws an existing problem as an error (for problems the check works out itself)
public struct HostProblemError: Error, Sendable {
    public let problem: HostProblem
    public init(_ p: HostProblem) { problem = p }
}

/// State of one step
public enum StepState: Equatable, Sendable {
    case pending
    case running
    /// Passed: a one-line description, with a reading on the right (latency, version)
    case ok(LText, trailing: LText?)
    /// Passed, but there is something you should know (old herdr-core, Claude not signed in); you can still connect
    case warn(LText, problem: HostProblem)
    /// First connection: waiting for you to confirm the fingerprint
    case needsTrust(fingerprint: String, algorithm: String, atJump: Bool)
    case failed(HostProblem)

    public var isDone: Bool {
        switch self {
        case .ok, .warn: return true
        default: return false
        }
    }
}

/// Input for the check
public struct HostCheckInput: Sendable {
    public var name: String
    public var target: SSHTarget
    public var jump: JumpHost?
    /// Host key fingerprint already trusted; nil = first connection, stop once we have the fingerprint
    public var fingerprint: String?
    public var credential: SSHCredential
    /// hc path given by the user; nil = look for it
    public var hcPath: String?
    public var faults = DevFaults()

    public init(name: String, target: SSHTarget, jump: JumpHost? = nil, fingerprint: String? = nil,
                credential: SSHCredential, hcPath: String? = nil)
    {
        self.name = name
        self.target = target
        self.jump = jump
        self.fingerprint = fingerprint
        self.credential = credential
        self.hcPath = hcPath
    }
}

/// Input for the direct connection check: a token is checked; a pairing code is used to pair first (re-pairing has both, and the code wins)
public struct DirectCheckInput: Sendable {
    public var name: String
    public var target: DirectTarget
    public var token: String?
    public var code: String?
    /// This computer's name as reported to the host when pairing (the one `islet-hostd devices` lists there)
    public var deviceName: String
    public var faults = DevFaults()

    public init(name: String, target: DirectTarget, token: String? = nil, code: String? = nil, deviceName: String) {
        self.name = name
        self.target = target
        self.token = token
        self.code = code
        self.deviceName = deviceName
    }
}

/// Development switches: pretend the host lacks something without touching it (tests the “not installed”, “too old” and “not signed in” branches)
public struct DevFaults: Sendable, Equatable {
    /// Act as if hc can't be found
    public var hideHC = false
    /// Act as if hello doesn't have these features / methods
    public var stripFeatures: [String] = []
    public var stripMethods: [String] = []
    /// Act as if claude can't be found / isn't signed in
    public var hideClaude = false
    public var claudeLoggedOut = false

    public init() {}

    /// `--dev-host-fault no-hc,no-put-chunks,no-machine-exec,no-claude,claude-logged-out`
    public static func parse(_ s: String?) -> DevFaults {
        var f = DevFaults()
        for p in (s ?? "").split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch p {
            case "no-hc": f.hideHC = true
            case "no-put-chunks": f.stripFeatures.append("put_chunks")
            case "no-machine-exec": f.stripMethods.append("machine.exec")
            case "no-terminal-put": f.stripMethods += ["terminal.put", "terminal.put_begin", "terminal.put_chunk", "terminal.put_finish"]
            case "no-claude": f.hideClaude = true
            case "claude-logged-out": f.claudeLoggedOut = true
            default: break
            }
        }
        return f
    }
}

/// What the check found out (saved in the host settings, shown on the settings page)
public struct HostCheckReport: Sendable, Equatable {
    public var connectMs: Double?
    public var banner: String?
    public var fingerprint: String?
    public var algorithm: String?
    public var jumpFingerprint: String?
    public var os: String?
    public var arch: String?
    public var osVersion: String?
    public var home: String?
    public var hasCurl = false
    public var hcPath: String?
    public var service: ServiceInfo?
    public var claude: ClaudeInfo?
    /// The step it stopped at (nil = went through all of them)
    public var stoppedAt: CheckStep?
    public var problem: HostProblem?
    /// Steps with a yellow warning
    public var warnings: [HostProblem] = []
    /// Which kind of connection was used
    public var method: HostConfig.Kind = .ssh
    /// Direct connection: the device ID the host gave this computer, the islet-hostd version, and whether it was paired just now
    public var deviceID: String?
    public var hostdVersion: String?
    public var pairedNow = false
    /// Direct connection: the user islet-hostd runs as
    public var user: String?

    public init() {}

    /// Whether “Connect” is enabled: every step passed (yellow warnings don't block)
    public var canConnect: Bool { stoppedAt == nil && service != nil }
}

/// The parts of hello that islet cares about (DESIGN.md 20.13: should have terminal.put and machine.exec; look for put_chunks)
public struct ServiceInfo: Sendable, Equatable {
    public var version: String
    public var generation: Int
    public var methods: Set<String>
    public var features: Set<String>
    /// login_session.gui in hello: whether herdr-core runs in a GUI session with someone logged in (the clipboard needs it). nil = not reported
    public var gui: Bool?

    /// Methods sessions can't do without: if one is missing we can't connect
    public static let required = ["terminal.attach", "terminal.send", "terminal.run", "terminal.keys", "events.subscribe"]
    /// Methods needed for file transfer and the clipboard
    public static let wanted = ["terminal.put", "terminal.put_begin", "terminal.put_chunk", "terminal.put_finish", "machine.exec"]

    public init(hello: JSONValue) {
        version = hello["version"].string ?? "?"
        generation = hello["generation"].int ?? 0
        methods = Set((hello["methods"].array ?? []).compactMap(\.string))
        features = Set((hello["features"].array ?? []).compactMap(\.string))
        gui = hello["login_session"]["gui"].bool
    }

    public mutating func apply(_ f: DevFaults) {
        for x in f.stripFeatures { features.remove(x) }
        for x in f.stripMethods { methods.remove(x) }
    }

    public var missingRequired: [String] { Self.required.filter { !methods.contains($0) } }
    public var missingWanted: [String] {
        var m = Self.wanted.filter { !methods.contains($0) }
        if !features.contains("put_chunks") { m.append("put_chunks") }
        return m
    }
    public var canUpload: Bool { methods.contains("terminal.put_begin") && methods.contains("terminal.put_chunk") && features.contains("put_chunks") }
    public var canExec: Bool { methods.contains("machine.exec") }
}

/// What the Claude step read: path, version, signed in or not (only these are kept; the email and the rest of `claude auth status` are dropped)
public struct ClaudeInfo: Sendable, Equatable {
    public var path: String?
    public var version: String?
    public var loggedIn: Bool?
    public var authMethod: String?

    public init(path: String? = nil, version: String? = nil, loggedIn: Bool? = nil, authMethod: String? = nil) {
        self.path = path
        self.version = version
        self.loggedIn = loggedIn
        self.authMethod = authMethod
    }

    /// Parses the probe script's output: `claude=PATH`, `ver=…`, and after `---auth---` the output of `claude auth status --json`
    public static func parse(_ out: String) -> ClaudeInfo {
        var info = ClaudeInfo()
        let parts = out.components(separatedBy: "---auth---")
        for line in parts[0].split(whereSeparator: \.isNewline) {
            if line.hasPrefix("claude=") {
                let v = String(line.dropFirst(7))
                info.path = v.isEmpty ? nil : v
            } else if line.hasPrefix("ver=") {
                let v = String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                info.version = v.isEmpty ? nil : v
            }
        }
        if parts.count > 1, let j = try? JSONValue.parse(Data(parts[1].utf8)) {
            info.loggedIn = j["loggedIn"].bool
            info.authMethod = j["authMethod"].string
        }
        return info
    }
}

/// The sh scripts run on the host (all read-only; the one that installs something runs only after the user clicks)
public enum HostScripts {
    /// Service step: system, architecture, find hc. `$1` is the hc path given by the user (may be empty)
    public static let discover = #"""
    echo "os=$(uname -s 2>/dev/null)"
    echo "arch=$(uname -m 2>/dev/null)"
    echo "osver=$(sw_vers -productVersion 2>/dev/null)"
    echo "home=$HOME"
    hc=
    if [ -n "$1" ]; then [ -x "$1" ] && hc=$1
    else
      for p in "$HOME/.local/bin/hc" "$HOME/.local/bin/herdr-core" /opt/homebrew/bin/hc /usr/local/bin/hc; do
        [ -x "$p" ] && { hc=$p; break; }
      done
      [ -z "$hc" ] && hc=$(command -v hc 2>/dev/null)
    fi
    echo "hc=$hc"
    command -v curl >/dev/null 2>&1 && echo "curl=yes"
    """#

    /// Claude step (run through machine.exec, in herdr-core's environment)
    public static let claude = #"""
    c=
    for p in "$HOME/.local/bin/claude" "$HOME/.claude/local/claude" /opt/homebrew/bin/claude /usr/local/bin/claude; do
      [ -x "$p" ] && { c=$p; break; }
    done
    [ -z "$c" ] && c=$(command -v claude 2>/dev/null)
    echo "claude=$c"
    if [ -n "$c" ]; then
      echo "ver=$("$c" --version 2>/dev/null | head -n 1)"
      echo "---auth---"
      "$c" auth status --json 2>/dev/null
    fi
    """#

    /// Reads what the host can do after connecting (clipboard, attachment directory). Run through machine.exec
    public static let caps = #"""
    echo "os=$(uname -s 2>/dev/null)"
    command -v pbcopy >/dev/null 2>&1 && echo "pbcopy=yes"
    command -v osascript >/dev/null 2>&1 && echo "osascript=yes"
    echo "files=${XDG_STATE_HOME:-$HOME/.local/state}/herdr-core/default/files"
    """#

    /// herdr-core's install command (“Install” in the herdr-core README): installs into ~/.local/bin, no admin rights needed
    public static let installCommand = "curl -fsSL https://releases.herdr.dev/core/install.sh | sh"

    /// Dry run of “install it for you”: only checks whether it can be installed and where it would go; downloads nothing, writes no files
    public static let installRehearsal = #"""
    echo "os=$(uname -s 2>/dev/null)"
    echo "arch=$(uname -m 2>/dev/null)"
    command -v curl >/dev/null 2>&1 && echo "curl=yes"
    command -v tar >/dev/null 2>&1 && echo "tar=yes"
    b="${HC_INSTALL_DIR:-$HOME/.local/bin}"
    echo "bin=$b"
    if [ -d "$b" ]; then [ -w "$b" ] && echo "writable=yes"
    else d=$(dirname "$b"); while [ ! -d "$d" ]; do d=$(dirname "$d"); done; [ -w "$d" ] && echo "writable=yes"; fi
    [ -e "$b/hc" ] && echo "hc_exists=yes"
    """#

    /// Adds islet's own public key to `~/.ssh/authorized_keys` (the “sign in with a password once” path; runs only after the user clicks):
    /// not added again if the line is there; directory 700, file 600. `ISLET_HOME` is for tests only (a temporary directory, not the real authorized_keys)
    public static func installKey(publicLine: String, homeOverride: String? = nil) -> String {
        let prefix = homeOverride.map { "ISLET_HOME=\(ShellQuote.single($0)); " } ?? ""
        return prefix + #"""
        set -e; umask 077
        h="${ISLET_HOME:-$HOME}"; d="$h/.ssh"; f="$d/authorized_keys"
        mkdir -p "$d"; chmod 700 "$d"; touch "$f"; chmod 600 "$f"
        line=\#(ShellQuote.single(publicLine))
        if grep -qxF "$line" "$f"; then echo "key=already"; else printf '%s\n' "$line" >> "$f"; echo "key=added"; fi
        """#
    }
}

/// Runs the checks. Use one per check; `onStep` is called on the queue the caller gives. `transport` and `client` are still connected afterwards
/// (“sign in with a password once” goes on to install the key; “Connect” closes them and lets HostLink connect again), so the caller must `close()`
public final class HostChecker: @unchecked Sendable {
    /// SSHTransport for SSH, DirectTransport for a direct connection
    public private(set) var transport: ExecTransport?
    public private(set) var client: HCClient?
    /// The token this direct pairing produced (for the Keychain; kept out of the report so it doesn't get logged)
    public private(set) var pairedToken: String?
    private let queue: DispatchQueue
    private let onStep: (CheckStep, StepState) -> Void
    private let lock = NSLock()
    private var cancelled = false

    public init(queue: DispatchQueue, onStep: @escaping (CheckStep, StepState) -> Void) {
        self.queue = queue
        self.onStep = onStep
    }

    private func emit(_ s: CheckStep, _ st: StepState) {
        queue.async { self.onStep(s, st) }
    }

    public func cancel() {
        lock.withLock { cancelled = true }
        close()
    }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    public func close() {
        client?.close()
        transport?.close()
        client = nil
        transport = nil
    }

    /// Stops at the step that failed: that step turns red, the ones after it stay gray
    private func stop(_ r: inout HostCheckReport, _ p: HostProblem) -> HostCheckReport {
        r.stoppedAt = p.step
        r.problem = p
        emit(p.step, .failed(p))
        return r
    }

    public func run(_ input: HostCheckInput) async -> HostCheckReport {
        var r = HostCheckReport()
        for s in CheckStep.steps(for: .ssh) { emit(s, .pending) }

        // 1. Reachable
        emit(.reach, .running)
        let first = input.jump?.ssh ?? input.target
        do {
            let reach = try await SSHReach.probe(first)
            r.connectMs = reach.connectMs
            r.banner = reach.banner
            let line = input.jump.map { T("jump host %@:%@, %@:%@ · %@", $0.ssh.host, $0.ssh.port, input.target.host, input.target.port, reach.banner) }
                ?? LText(verbatim: "\(input.target.host):\(input.target.port) · \(reach.banner)")
            emit(.reach, .ok(line, trailing: LText(verbatim: "\(Int(reach.connectMs.rounded())) MS")))
        } catch {
            let jumpErr: Error = input.jump == nil ? error : TransportError.atJump((error as? TransportError) ?? .unreachable("\(error)"))
            return stop(&r, HostProblem.from(jumpErr, step: .reach, name: input.name, target: input.target, jump: input.jump?.ssh))
        }
        if isCancelled { return r }

        // 2 and 3. Host key + sign in (one handshake)
        emit(.identity, .running)
        let tr = SSHTransport(
            target: input.target, credential: input.credential,
            hostKey: input.fingerprint.map { .pinned($0) } ?? .askFirst, serviceCommand: "",
            jump: input.jump.map { ($0.ssh, $0.fingerprint.map { .pinned($0) } ?? .askFirst) })
        // The check is short, so slow the liveness probe down a little
        tr.probeInterval = .seconds(5)
        do {
            try await tr.connect()
        } catch {
            r.fingerprint = tr.seenFingerprint
            r.algorithm = tr.seenAlgorithm
            r.jumpFingerprint = tr.seenJumpFingerprint
            if let te = error as? TransportError, case let .hostKeyUnknown(fp, alg) = te.innermost {
                r.stoppedAt = .identity
                emit(.identity, .needsTrust(fingerprint: fp, algorithm: alg, atJump: te.isAtJump))
                return r
            }
            let p = HostProblem.from(error, step: .identity, name: input.name, target: input.target, jump: input.jump?.ssh)
            if p.step == .signIn {
                emit(.identity, .ok(identityLine(tr, input), trailing: T("Trusted")))
            }
            if p.step == .reach {
                // Signed in to the jump host but it can't reach the host: that counts as the Reachable step
                emit(.identity, .pending)
            }
            return stop(&r, p)
        }
        transport = tr
        r.fingerprint = tr.seenFingerprint
        r.algorithm = tr.seenAlgorithm
        r.jumpFingerprint = tr.seenJumpFingerprint
        if input.jump != nil, let ms = tr.connectMs { r.connectMs = ms }
        emit(.identity, .ok(identityLine(tr, input), trailing: T("Trusted")))
        emit(.signIn, .ok(input.credential.isPassword ? T("%@ · password (this time only)", input.target.user) : T("%@ · private key", input.target.user), trailing: nil))
        if isCancelled { return r }

        // 4. Service
        emit(.service, .running)
        let found: CommandResult
        do {
            found = try await tr.run("/bin/sh -c \(ShellQuote.single(HostScripts.discover)) sh \(ShellQuote.single(input.hcPath ?? ""))")
        } catch {
            return stop(&r, HostProblem.from(error, step: .service, name: input.name, target: input.target))
        }
        let f = found.fields
        r.os = f["os"].flatMap { $0.isEmpty ? nil : $0 }
        r.arch = f["arch"]
        r.osVersion = f["osver"].flatMap { $0.isEmpty ? nil : $0 }
        r.home = f["home"]
        r.hasCurl = f["curl"] == "yes"
        var hc = f["hc"] ?? ""
        if input.faults.hideHC { hc = "" }
        guard !hc.isEmpty else {
            return stop(&r, missingHC(r, name: input.name, hcPath: input.hcPath, method: .ssh))
        }
        r.hcPath = hc
        if let p = await serviceStep(&r, name: input.name, hc: hc, faults: input.faults, method: .ssh, target: input.target,
                                     open: { try await tr.openExec("\(ShellQuote.single(hc)) connect") })
        {
            return stop(&r, p)
        }
        if isCancelled { return r }

        // 5. Claude
        await claudeStep(&r, name: input.name, faults: input.faults, on: tr)
        return r
    }

    /// The four checks of a direct connection: Reachable → Pair (or check the token) → Service → Claude (DESIGN.md §22)
    public func runDirect(_ input: DirectCheckInput) async -> HostCheckReport {
        var r = HostCheckReport()
        r.method = .tailscale
        for s in CheckStep.steps(for: .tailscale) { emit(s, .pending) }
        let shown = input.target.asSSHTarget

        // 1. Reachable: connect and read islet-hostd's banner, send nothing
        emit(.reach, .running)
        do {
            let reach = try await DirectReach.probe(input.target)
            r.connectMs = reach.connectMs
            r.hostdVersion = reach.version
            emit(.reach, .ok(LText(verbatim: "\(input.target.display) · islet-hostd \(reach.version)"), trailing: LText(verbatim: "\(Int(reach.connectMs.rounded())) MS")))
        } catch {
            return stop(&r, HostProblem.from(error, step: .reach, name: input.name, target: shown, method: .tailscale))
        }
        if isCancelled { return r }

        // 2. Pair: with a pairing code, exchange it for a token; without one, check the saved token
        emit(.pair, .running)
        var token = input.token
        if let raw = input.code, !raw.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let code = HostdWire.normalizeCode(raw) else {
                return stop(&r, HostProblem(kind: .codeWrong, step: .pair, title: T("The pairing code is 6 digits"),
                                            fine: T("The address is reachable and the islet service is running"), fix: T("Enter the 6 digits islet-hostd printed on the host Mac")))
            }
            do {
                let p = try await DirectPair.pair(input.target, code: code, deviceName: input.deviceName)
                token = p.token
                pairedToken = p.token
                r.deviceID = p.deviceID
                r.pairedNow = true
            } catch {
                return stop(&r, HostProblem.from(error, step: .pair, name: input.name, target: shown, method: .tailscale))
            }
        }
        guard let tok = token else {
            return stop(&r, HostProblem(kind: .noCode, step: .pair, title: T("No pairing code entered"),
                                        fine: T("The address is reachable and the islet service is running"),
                                        fix: T("Run `%@` on the host Mac and enter the 6 digits it prints in the boxes above", HostdInstall.pairCommand)))
        }
        let tr = DirectTransport(target: input.target, token: tok)
        do {
            try await tr.connect()
        } catch {
            return stop(&r, HostProblem.from(error, step: .pair, name: input.name, target: shown, method: .tailscale))
        }
        transport = tr
        r.deviceID = tr.deviceID ?? r.deviceID
        r.hostdVersion = tr.hostdVersion ?? r.hostdVersion
        let info = tr.hostInfo
        r.os = info?.os
        r.arch = info?.arch
        r.home = info?.home
        r.user = info?.user
        let who = info.map { "\($0.user)@\(input.name)" } ?? input.name
        emit(.pair, .ok(r.pairedNow ? T("Paired · %@ · device %@", who, r.deviceID ?? "?") : T("Token valid · %@ · device %@", who, r.deviceID ?? "?"),
                        trailing: r.pairedNow ? T("Paired") : nil))
        if isCancelled { return r }

        // 3. Service: islet-hostd finds hc itself (same order as over SSH); once found, open a stream and say hello
        emit(.service, .running)
        var hc = info?.hc ?? ""
        if input.faults.hideHC { hc = "" }
        guard !hc.isEmpty else {
            return stop(&r, missingHC(r, name: input.name, hcPath: nil, method: .tailscale))
        }
        r.hcPath = hc
        if let p = await serviceStep(&r, name: input.name, hc: hc, faults: input.faults, method: .tailscale, target: shown,
                                     open: { try await tr.openServiceStream() })
        {
            return stop(&r, p)
        }
        if isCancelled { return r }

        // 4. Claude
        await claudeStep(&r, name: input.name, faults: input.faults, on: tr)
        return r
    }

    private func missingHC(_ r: HostCheckReport, name: String, hcPath: String?, method: HostConfig.Kind) -> HostProblem {
        var p = HostProblem.serviceMissing(name: name, detail: hcPath.map { L("The specified %@ doesn't exist or isn't executable", $0) } ?? L("Looked in ~/.local/bin/hc, ~/.local/bin/herdr-core, /opt/homebrew/bin/hc, /usr/local/bin/hc and PATH"),
                                           method: method)
        if r.os != nil, r.os != "Darwin", r.os != "Linux" {
            p.fixText = T("herdr-core supports only macOS and Linux for now; this host is %@", r.os ?? "?")
        }
        return p
    }

    /// Service step (shared by both kinds): open a stream to hc connect, read hello, see if all methods are there. Returns the problem, nil if it passed
    private func serviceStep(_ r: inout HostCheckReport, name: String, hc: String, faults: DevFaults, method: HostConfig.Kind,
                             target: SSHTarget, open: () async throws -> ByteStream) async -> HostProblem?
    {
        do {
            let s = try await open()
            let c = HCClient(stream: s)
            client = c
            let hello = try await c.start(timeout: 15)
            var info = ServiceInfo(hello: hello)
            info.apply(faults)
            r.service = info
            if info.generation != 1 || !info.missingRequired.isEmpty {
                return HostProblem(
                    kind: .serviceOld, step: .service, title: T("herdr-core on %@ is too old (%@)", name, info.version),
                    fine: method == .tailscale ? T("The islet service and token are fine, and herdr-core is there") : T("SSH sign-in works and herdr-core is there"),
                    fix: info.generation != 1
                        ? T("Missing %@, protocol generation %@. Run `hc update` on the host Mac, then click “Retry”", info.missingRequired.joined(separator: L(", ")), info.generation)
                        : T("Missing %@. Run `hc update` on the host Mac, then click “Retry”", info.missingRequired.joined(separator: L(", "))))
            }
            let line = LText(verbatim: "herdr-core \(info.version) · \(hc)")
            if !info.missingWanted.isEmpty {
                let p = HostProblem(
                    kind: .serviceOld, step: .service, title: T("herdr-core %@ is missing %@", info.version, info.missingWanted.joined(separator: L(", "))),
                    fine: T("Sessions, approvals and sending all work"),
                    fix: T("%@%@Run `hc update` on the host Mac to upgrade",
                           info.canUpload ? LText.empty : T("Sending files to Claude won't work. "),
                           info.canExec ? LText.empty : T("Clipboard, file fetch and readings won't work. ")))
                r.warnings.append(p)
                emit(.service, .warn(line, problem: p))
            } else {
                emit(.service, .ok(line, trailing: nil))
            }
            return nil
        } catch {
            return HostProblem.from(error, step: .service, name: name, target: target, method: method)
        }
    }

    /// Claude step (shared by both kinds): find claude and see if it is signed in. Only gives yellow warnings, never blocks connecting
    private func claudeStep(_ r: inout HostCheckReport, name: String, faults: DevFaults, on tr: ExecTransport) async {
        emit(.claude, .running)
        var ci = ClaudeInfo()
        do {
            if let c = client, r.service?.canExec == true {
                let e = try await c.exec(["/bin/sh", "-c", HostScripts.claude], timeout: 20)
                ci = ClaudeInfo.parse(e.stdoutText)
            } else {
                let e = try await tr.run("/bin/sh -c \(ShellQuote.single(HostScripts.claude))")
                ci = ClaudeInfo.parse(e.out)
            }
        } catch {
            let p = HostProblem(kind: .other, step: .claude, title: T("Couldn't check for claude"), fine: T("herdr-core is fine"),
                                fix: T("Click “Retry” to check again, or connect anyway"), detail: "\(error)")
            r.warnings.append(p)
            emit(.claude, .warn(T("Couldn't check"), problem: p))
            return
        }
        if faults.hideClaude { ci = ClaudeInfo() }
        if faults.claudeLoggedOut { ci.loggedIn = false }
        r.claude = ci
        guard ci.path != nil else {
            let p = HostProblem(kind: .claudeMissing, step: .claude, title: T("claude not found on %@", name),
                                fine: T("herdr-core is fine"),
                                fix: T("Install Claude Code on the host Mac (~/.local/bin or Homebrew both work), then click “Retry”. You can also connect now and look at existing sessions"))
            r.warnings.append(p)
            emit(.claude, .warn(T("Didn't find claude"), problem: p))
            return
        }
        let ver = ci.version.map { $0.replacingOccurrences(of: " (Claude Code)", with: "") } ?? "?"
        if ci.loggedIn == false {
            let p = HostProblem(kind: .claudeLoggedOut, step: .claude, title: T("Claude isn't signed in"),
                                fine: T("claude found (%@)", ver),
                                fix: T("In Terminal on the host Mac, run `claude` and follow the prompts to sign in. Or connect now, create a session in islet, press ⌘⇧A for keyboard passthrough and sign in from Claude Code's own interface"))
            r.warnings.append(p)
            emit(.claude, .warn(T("%@ · not signed in", ver), problem: p))
        } else {
            let state = ci.loggedIn == true ? T("signed in") : T("sign-in status unknown")
            emit(.claude, .ok(ci.authMethod.map { T("%@ · %@ (%@)", ver, state, $0) } ?? T("%@ · %@", ver, state), trailing: nil))
        }
    }

    private func identityLine(_ tr: SSHTransport, _ input: HostCheckInput) -> LText {
        let fp = tr.seenFingerprint ?? input.fingerprint ?? "?"
        guard input.jump != nil else { return LText(verbatim: fp) }
        return T("%@ (jump host %@)", fp, tr.seenJumpFingerprint ?? input.jump?.fingerprint ?? "?")
    }

    /// Dry run of “install it for you”: a read-only look that returns the command that would run and what would happen (one sentence per line)
    public func installRehearsal() async throws -> [String] {
        guard let tr = transport else { throw TransportError.closed(L("Not connected")) }
        let r = try await tr.run("/bin/sh -c \(ShellQuote.single(HostScripts.installRehearsal))")
        let f = r.fields
        var out: [String] = []
        let supported = f["os"] == "Darwin" || f["os"] == "Linux"
        out.append(L("System %@ / %@: %@", f["os"] ?? "?", f["arch"] ?? "?", supported ? L("an installer is available") : L("herdr-core supports only macOS and Linux for now")))
        out.append(f["curl"] == "yes" ? L("curl: present") : L("curl missing: install curl first"))
        out.append(f["tar"] == "yes" ? L("tar: present") : L("tar missing: install tar first"))
        out.append(L("Installs to %@: %@", f["bin"] ?? "~/.local/bin", f["writable"] == "yes" ? L("writable") : L("not writable; choose another directory (HC_INSTALL_DIR)")))
        if f["hc_exists"] == "yes" { out.append(L("hc is already there: it's installed. To upgrade, run hc update on the host Mac")) }
        out.append(L("Will run: %@", HostScripts.installCommand))
        return out
    }

    /// Adds islet's own public key to the host's authorized_keys. Returns `added` or `already`
    public func installKey(publicLine: String, homeOverride: String? = nil) async throws -> String {
        guard let tr = transport as? SSHTransport else { throw TransportError.closed(L("No SSH connection")) }
        let r = try await tr.run("/bin/sh -c \(ShellQuote.single(HostScripts.installKey(publicLine: publicLine, homeOverride: homeOverride)))")
        guard r.code == 0, let v = r.fields["key"] else {
            throw TransportError.serviceFailed(L("Installing the key failed (exit code %@) %@", r.code.map(String.init) ?? "?", String(r.err.prefix(200))))
        }
        return v
    }
}

/// What the host can do, read after connecting (DESIGN.md 20.13: the clipboard needs macOS and a GUI login; sending files needs put_chunks)
public struct HostCaps: Equatable, Sendable {
    public var os: String?
    public var gui: Bool?
    public var pbcopy = true
    public var osascript = true
    public var service: ServiceInfo?
    /// Directory where herdr-core puts uploaded files (for `--allowedTools Read(//…/**)` of new sessions)
    public var filesDir: String?
    public var checked = false
    /// Direct connection: version of islet-hostd on the host Mac (nil over SSH)
    public var hostdVersion: String?

    public init() {}

    public mutating func apply(fields f: [String: String]) {
        if let o = f["os"], !o.isEmpty { os = o }
        pbcopy = f["pbcopy"] == "yes"
        osascript = f["osascript"] == "yes"
        if let d = f["files"], d.hasPrefix("/") { filesDir = d }
        checked = true
    }

    /// Why clipboard push, pull and auto sync can't be used; nil = they can
    public var clipboardBlock: String? {
        if let s = service, !s.canExec { return L("The host's herdr-core %@ has no machine.exec, so its clipboard can't be read or written. Run hc update on the host Mac", s.version) }
        if let o = os, o != "Darwin" { return L("The host isn't macOS (it's %@). Clipboard push and pull need macOS pbcopy and osascript", o) }
        if gui == false { return L("Nobody is logged in to the host's desktop. The macOS clipboard belongs to the desktop session, so it can't be pushed or pulled over Remote Login alone. Log in on the host Mac's desktop and reconnect") }
        if checked, !pbcopy || !osascript { return L("%@ not found on the host", !pbcopy ? "pbcopy" : "osascript") }
        return nil
    }

    /// Why files can't be sent to Claude; nil = they can
    public var uploadBlock: String? {
        if let s = service, !s.canUpload { return L("The host's herdr-core %@ doesn't support chunked upload (no put_chunks in hello). Run hc update on the host Mac", s.version) }
        return nil
    }

    /// Why files can't be fetched from the host; nil = they can
    public var fetchBlock: String? {
        if let s = service, !s.canExec { return L("The host's herdr-core %@ has no machine.exec, so files can't be fetched. Run hc update on the host Mac", s.version) }
        return nil
    }

    /// `--dev-caps linux|nogui|oldhc`: pretend the host is like this (tests the grayed-out states)
    public mutating func applyDev(_ s: String?) {
        guard let s else { return }
        for p in s.split(separator: ",") {
            switch p {
            case "linux": os = "Linux"
            case "nogui": gui = false
            case "oldhc":
                service?.methods.remove("machine.exec")
                service?.features.remove("put_chunks")
            case "no-put-chunks": service?.features.remove("put_chunks")
            default: break
            }
        }
    }
}
