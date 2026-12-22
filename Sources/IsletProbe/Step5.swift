// Self-tests and live tests for step 5 (DESIGN.md §21): the five checks, error classification, jump host, key install after a password sign-in, host capabilities.
// Private keys are only read as bytes from a path; random keys stay in memory; the test password is only for the local test server and is never printed.
import Foundation
import IsletKit
import NIOCore
import NIOPosix
import NIOSSH

// MARK: - Self-tests without network

func selftestStep5() {
    // A generated key can be read back by our own parser, and its public key line is the same as the one derived from the private key file
    let (priv, pub) = OpenSSHKey.generateEd25519(comment: "islet@test")
    let parsed = try? OpenSSHKey.parse(priv)
    check("key.gen-parse", parsed != nil)
    // The line derived from the private key file has no comment (that's how NIO writes it); it equals the generated line minus the comment
    let fromFile = (try? OpenSSHKey.publicLine(ofPrivateFile: priv)) ?? "nil"
    check("key.gen-publine", pub == fromFile + " islet@test" && pub.hasPrefix("ssh-ed25519 "), "\(pub) / \(fromFile)")
    check("key.gen-format", String(decoding: priv, as: UTF8.self).hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----\n"))
    check("key.gen-pub-nio", (try? NIOSSHPublicKey(openSSHPublicKey: pub)) == parsed?.publicKey)
    // Two generated keys differ
    check("key.gen-random", OpenSSHKey.generateEd25519(comment: "x").publicLine != OpenSSHKey.generateEd25519(comment: "x").publicLine)

    // Old data (saved by step 1: no id, keySource or keyAccount) loads; the Keychain account is still the host name
    let legacy = #"{"name":"mac mini","kind":"ssh","ssh":{"host":"100.64.0.10","port":22,"user":"me"},"hcPath":"/Users/me/.local/bin/hc","fingerprint":"SHA256:abc"}"#
    let old = try? JSONDecoder().decode(HostConfig.self, from: Data(legacy.utf8))
    check("config.legacy", old?.id == "legacy-mac mini" && old?.keyAccount == "mac mini" && old?.keySource == .file && old?.jump == nil,
          "\(old.map { "\($0.id) \($0.keyAccount) \($0.keySource)" } ?? "nil")")
    var cfg = HostConfig(name: "studio", ssh: SSHTarget(host: "10.0.0.2", port: 2222, user: "me"), hcPath: "/Users/me/my bin/hc",
                         jump: JumpHost(ssh: SSHTarget(host: "bastion", port: 22, user: "j")))
    check("config.new-account", cfg.keyAccount == cfg.id)
    check("config.quote", cfg.serviceCommand == "'/Users/me/my bin/hc' connect", cfg.serviceCommand)
    check("config.display", cfg.displayAddress == "me@10.0.0.2:2222 经 bastion", cfg.displayAddress)
    cfg.fingerprint = "SHA256:x"
    let round = try? JSONDecoder().decode(HostConfig.self, from: JSONEncoder().encode(cfg))
    check("config.roundtrip", round == cfg)
    check("quote.single", ShellQuote.single("it's") == "'it'\\''s'")

    // Error classification: every connection-layer error → which step, one sentence, whether retrying helps
    let t = SSHTarget(host: "mini", port: 22, user: "z")
    func kind(_ e: Error, _ step: CheckStep = .reach, wasOnline: Bool = false) -> HostProblem {
        HostProblem.from(e, step: step, name: "mac mini", target: t, jump: SSHTarget(host: "jumpbox", port: 22, user: "j"), wasOnline: wasOnline)
    }
    check("problem.refused", kind(TransportError.refused("x")).kind == .refused && kind(TransportError.refused("x")).fix.contains("远程登录"))
    check("problem.noanswer", kind(TransportError.noAnswer("x")).kind == .noAnswer && !kind(TransportError.noAnswer("x")).title.contains("睡着"))
    check("problem.sleep", kind(TransportError.noAnswer("x"), wasOnline: true).title.contains("睡着"), kind(TransportError.noAnswer("x"), wasOnline: true).title)
    check("problem.name", kind(TransportError.nameNotFound("x")).kind == .nameNotFound)
    check("problem.notssh", kind(TransportError.notSSH("x")).kind == .notSSH)
    let changed = kind(TransportError.hostKeyMismatch(expected: "SHA256:old", got: "SHA256:new"))
    check("problem.changed", changed.kind == .hostKeyChanged && changed.step == .identity && !changed.retryHelps && changed.detail.contains("现在是 SHA256:new"), changed.detail)
    check("problem.key", kind(TransportError.authFailed("服务器不接受这把私钥")).kind == .keyRejected)
    check("problem.password", kind(TransportError.authFailed("密码不对（用户 z）")).kind == .passwordWrong)
    check("problem.pw-not-allowed", kind(TransportError.authMethodRefused("服务器不允许密码登录")).kind == .passwordNotAllowed)
    check("problem.key-not-allowed", kind(TransportError.authMethodRefused("服务器不允许密钥登录")).kind == .keyNotAllowed)
    let atJump = kind(TransportError.atJump(.refused("x")))
    check("problem.jump", atJump.atJump && atJump.title.contains("jumpbox:22"), atJump.title)
    check("problem.hc-127", kind(TransportError.serviceMissing("（127）")).kind == .serviceMissing)
    check("problem.lost", kind(LinkLost(reason: "连接没有回应")).kind == .lost && kind(LinkLost(reason: "x")).retryHelps)
    check("problem.keyfile", kind(OpenSSHKey.ParseError.notOpenSSHFormat).kind == .keyUnreadable)
    // Reverse: rejected credentials must not be treated as “just retry”
    check("problem.reverse", !kind(TransportError.authFailed("x")).retryHelps && kind(TransportError.refused("x")).retryHelps)

    // hello → what the service can do
    let hello = try! JSONValue.parse(Data(#"{"version":"0.1.23","generation":1,"features":["put_chunks"],"methods":["terminal.attach","terminal.send","terminal.run","terminal.keys","events.subscribe","terminal.put","terminal.put_begin","terminal.put_chunk","terminal.put_finish","machine.exec"],"login_session":{"gui":true}}"#.utf8))
    var si = ServiceInfo(hello: hello)
    check("service.full", si.missingRequired.isEmpty && si.missingWanted.isEmpty && si.canUpload && si.canExec && si.gui == true)
    si.apply(DevFaults.parse("no-put-chunks,no-machine-exec"))
    check("service.faults", !si.canUpload && !si.canExec && si.missingWanted == ["machine.exec", "put_chunks"], "\(si.missingWanted)")
    let old2 = ServiceInfo(hello: try! JSONValue.parse(Data(#"{"version":"0.0.9","generation":1,"methods":["terminal.attach"]}"#.utf8)))
    check("service.old", !old2.missingRequired.isEmpty && old2.gui == nil)

    // claude auth status: keep only the path, version, signed in or not, and the method (no email and so on)
    let ci = ClaudeInfo.parse("claude=/Users/z/.local/bin/claude\nver=2.1.353 (Claude Code)\n---auth---\n{\"loggedIn\":true,\"authMethod\":\"claude.ai\",\"email\":\"someone@example.com\"}\n")
    check("claude.parse", ci.path == "/Users/z/.local/bin/claude" && ci.version == "2.1.353 (Claude Code)" && ci.loggedIn == true && ci.authMethod == "claude.ai")
    check("claude.no-email", !"\(ci)".contains("example.com"), "\(ci)")
    check("claude.missing", ClaudeInfo.parse("claude=\n").path == nil)
    check("claude.logged-out", ClaudeInfo.parse("claude=/c\nver=1\n---auth---\n{\"loggedIn\":false}").loggedIn == false)

    // Host capabilities → reason for graying out
    var caps = HostCaps()
    caps.service = ServiceInfo(hello: hello)
    caps.gui = true
    caps.apply(fields: ["os": "Darwin", "pbcopy": "yes", "osascript": "yes", "files": "/Users/z/.local/state/herdr-core/default/files"])
    check("caps.mac", caps.clipboardBlock == nil && caps.uploadBlock == nil && caps.fetchBlock == nil && caps.filesDir?.hasSuffix("/files") == true)
    var linux = caps
    linux.applyDev("linux")
    check("caps.linux", linux.clipboardBlock?.contains("不是 macOS") == true, linux.clipboardBlock ?? "nil")
    var nogui = caps
    nogui.applyDev("nogui")
    check("caps.nogui", nogui.clipboardBlock?.contains("图形界面") == true && nogui.uploadBlock == nil)
    var oldhc = caps
    oldhc.applyDev("oldhc")
    check("caps.oldhc", oldhc.clipboardBlock?.contains("machine.exec") == true && oldhc.uploadBlock?.contains("put_chunks") == true && oldhc.fetchBlock != nil)
    var nopb = HostCaps()
    nopb.apply(fields: ["os": "Darwin"])
    check("caps.no-pbcopy", nopb.clipboardBlock?.contains("pbcopy") == true, nopb.clipboardBlock ?? "nil")

    // Rule that allows reading the attachment directory
    check("launch.read-rule", ClaudeLaunch.readRule("/Users/z/.local/state/herdr-core/default/files/") == "Read(//Users/z/.local/state/herdr-core/default/files/**)")
    var l = ClaudeLaunch(claudePath: "/c", start: .fresh(sessionId: "s"), permissionMode: "manual", worktree: true)
    l.allowReadDir = "/f"
    check("launch.argv", l.argv == ["/c", "--session-id", "s", "--permission-mode", "manual", "--allowedTools", "Read(//f/**)", "--worktree"], "\(l.argv)")
    check("launch.resume-keeps-rule", ClaudeLaunch.resumeArgv(from: l.argv, sessionId: "s").contains("Read(//f/**)"))
    l.allowReadDir = "relative"
    check("launch.reject-relative", !l.argv.contains("--allowedTools"))

    // The sh script that installs the key: adds one line, compares whole lines for duplicates, directory 700, file 600; ISLET_HOME only appears in tests
    let s = HostScripts.installKey(publicLine: "ssh-ed25519 AAAA it's")
    check("installkey.script", s.contains("grep -qxF") && s.contains("chmod 700") && s.contains("chmod 600") && s.contains("'ssh-ed25519 AAAA it'\\''s'") && !s.hasPrefix("ISLET_HOME="))
    check("installkey.override", HostScripts.installKey(publicLine: "k", homeOverride: "/tmp/x y").hasPrefix("ISLET_HOME='/tmp/x y'; "))
    check("install.command", HostScripts.installCommand == "curl -fsSL https://releases.herdr.dev/core/install.sh | sh")
}

// MARK: - Local test server (listens on 127.0.0.1 only)

/// Simulates several kinds of host: `ssh` is a Mac without herdr-core (accepts the password, and the public key once it has been “installed”);
/// `pubonly` takes public keys only (tests “password sign-in not allowed”), `pwonly` passwords only; `silent` says nothing, `close` hangs up at once;
/// `http` answers one line of HTTP (tests “not SSH on this port”)
final class TestSSHD: @unchecked Sendable {
    let port: Int
    let mode: String
    let user: String
    private let password: String
    private let lock = NSLock()
    private var authorized: [NIOSSHPublicKey] = []
    private var channel: Channel?
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    let hostKey = NIOSSHPrivateKey(ed25519Key: .init())

    init(port: Int, mode: String, user: String = "tester", password: String) {
        self.port = port
        self.mode = mode
        self.user = user
        self.password = password
    }

    var fingerprint: String { OpenSSHKey.fingerprint(hostKey.publicKey) }
    var authorizedCount: Int { lock.withLock { authorized.count } }

    func start() throws {
        if mode == "silent" || mode == "http" || mode == "close" {
            let http = mode == "http"
            // close: closes right after connecting (like an SSH port forward with no listener at the far end: the local end accepts, then closes at once)
            let close = mode == "close"
            channel = try ServerBootstrap(group: group)
                .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
                .childChannelInitializer { ch in
                    if close { return ch.close() }
                    guard http else { return ch.eventLoop.makeSucceededVoidFuture() }
                    var b = ch.allocator.buffer(capacity: 64)
                    b.writeString("HTTP/1.1 400 Bad Request\r\n\r\n")
                    return ch.writeAndFlush(b)
                }
                .bind(host: "127.0.0.1", port: port).wait()
            return
        }
        channel = try ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { [self] ch in
                ch.eventLoop.makeCompletedFuture {
                    try ch.pipeline.syncOperations.addHandler(NIOSSHHandler(
                        role: .server(.init(hostKeys: [hostKey], userAuthDelegate: Auth(server: self))),
                        allocator: ch.allocator,
                        inboundChildChannelInitializer: { child, _ in
                            child.eventLoop.makeCompletedFuture { try child.pipeline.syncOperations.addHandler(Exec(server: self)) }
                        }))
                }
            }
            .bind(host: "127.0.0.1", port: port).wait()
    }

    func stop() {
        try? channel?.close().wait()
        try? group.syncShutdownGracefully()
    }

    final class Auth: NIOSSHServerUserAuthenticationDelegate {
        let server: TestSSHD
        init(server: TestSSHD) { self.server = server }
        var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods {
            server.mode == "pubonly" ? .publicKey : (server.mode == "pwonly" ? .password : [.password, .publicKey])
        }

        func requestReceived(request: NIOSSHUserAuthenticationRequest, responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) {
            guard request.username == server.user else { return responsePromise.succeed(.failure) }
            switch request.request {
            case .password(let p):
                let ok = server.mode != "pubonly" && p.password == server.password
                log("testsshd: 密码登录 \(request.username) → \(ok ? "接受" : "拒绝")")
                responsePromise.succeed(ok ? .success : .failure)
            case .publicKey(let k):
                let ok = server.mode != "pwonly" && server.lock.withLock { server.authorized.contains(k.publicKey) }
                log("testsshd: 公钥登录 \(request.username) \(OpenSSHKey.fingerprint(k.publicKey)) → \(ok ? "接受" : "拒绝")")
                responsePromise.succeed(ok ? .success : .failure)
            default:
                responsePromise.succeed(.failure)
            }
        }
    }

    /// exec: recognizes the sh scripts islet runs and returns fixed results (this host has no herdr-core)
    final class Exec: ChannelDuplexHandler {
        typealias InboundIn = SSHChannelData
        typealias OutboundIn = Never
        typealias OutboundOut = SSHChannelData
        let server: TestSSHD
        init(server: TestSSHD) { self.server = server }

        func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
            guard let e = event as? SSHChannelRequestEvent.ExecRequest else { return context.fireUserInboundEventTriggered(event) }
            if e.wantReply { context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil) }
            var out = ""
            var code = 0
            let cmd = e.command
            if cmd.contains("authorized_keys") {
                // Installing the key: take the public key from the line='…' line of the script, remember it and accept it from then on
                // The command is /bin/sh -c '…' with inner single quotes written as '\'', so undo that first
                let inner = cmd.replacingOccurrences(of: "'\\''", with: "'")
                if let r = inner.range(of: "line='"), let end = inner[r.upperBound...].range(of: "'\n") {
                    let line = String(inner[r.upperBound ..< end.lowerBound])
                    if let k = try? NIOSSHPublicKey(openSSHPublicKey: line) {
                        let added: Bool = server.lock.withLock {
                            if server.authorized.contains(k) { return false }
                            server.authorized.append(k)
                            return true
                        }
                        out = added ? "key=added\n" : "key=already\n"
                        log("testsshd: 装密钥 \(OpenSSHKey.fingerprint(k)) \(added ? "加进来了" : "已经有了")")
                    } else {
                        code = 1
                    }
                }
            } else if cmd.contains("HC_INSTALL_DIR") {
                out = "os=Darwin\narch=arm64\ncurl=yes\ntar=yes\nbin=/Users/tester/.local/bin\nwritable=yes\n"
            } else if cmd.contains("uname -s") && cmd.contains("hc=") {
                out = "os=Darwin\narch=arm64\nosver=27.2\nhome=/Users/tester\nhc=\ncurl=yes\n"
            } else {
                out = "sh: \(cmd.prefix(40)): command not found\n"
                code = 127
            }
            log("testsshd: exec（\(cmd.count) 字）→ 退出码 \(code)")
            var b = context.channel.allocator.buffer(capacity: out.utf8.count)
            b.writeString(out)
            context.writeAndFlush(wrapOutboundOut(SSHChannelData(type: .channel, data: .byteBuffer(b))), promise: nil)
            context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExitStatus(exitStatus: code), promise: nil)
            context.close(promise: nil)
        }
    }
}

/// `islet-probe testsshd --port P [--mode ssh|pubonly|pwonly|silent|close|http] [--seconds N]`: for UI tests; runs until the time is up or it is stopped.
/// The test password comes from the environment variable ISLET6_TEST_PASSWORD (not on the command line, not printed)
func cmdTestSSHD(_ o: Opts) async throws {
    let pw = ProcessInfo.processInfo.environment["ISLET6_TEST_PASSWORD"] ?? ""
    let s = TestSSHD(port: o.port, mode: o.mode, password: pw)
    try s.start()
    log("testsshd: 听 127.0.0.1:\(o.port)，模式 \(o.mode)，用户 \(s.user)，指纹 \(s.fingerprint)，密码 \(pw.isEmpty ? "没设" : "已设（不打印）")")
    await sleepS(o.seconds > 0 ? o.seconds : 600)
    s.stop()
    log("testsshd: 到时间，停了")
}

// MARK: - The five checks (against a real host, plus the local test server)

func describe(_ s: StepState) -> String {
    switch s {
    case .pending: return "等着"
    case .running: return "在查"
    case let .ok(t, tr): return "通过 \(t)\(tr.map { " · \($0)" } ?? "")"
    case let .warn(t, p): return "提醒 \(t)｜\(p.kind.rawValue)｜\(p.title)"
    case let .needsTrust(fp, alg, j): return "等确认\(j ? "跳板机" : "")指纹 \(fp)（\(alg)）"
    case .failed(let p): return "失败 \(p.kind.rawValue)\(p.atJump ? "（跳板机）" : "")｜\(p.title)｜你能做的：\(p.fix)"
    }
}

/// Runs one check, prints the final state of every step, returns the report and the final states
func runCheck(_ label: String, _ input: HostCheckInput, keep: Bool = false) async -> (HostCheckReport, [CheckStep: StepState], HostChecker) {
    let states = Box<[CheckStep: StepState]>([:])
    let q = DispatchQueue(label: "check")
    let ch = HostChecker(queue: q) { step, st in states.mutate { $0[step] = st } }
    let t0 = Date()
    let r = await ch.run(input)
    q.sync {}
    let st = states.get()
    log("[\(label)] \(f0(ms(t0))) ms，\(r.canConnect ? "能连" : "停在 \(r.stoppedAt?.tag ?? "?")")")
    for s in CheckStep.steps(for: .ssh) { log("[\(label)]   \(s.tag) \(describe(st[s] ?? .pending))") }
    if !keep { ch.close() }
    return (r, st, ch)
}

func failedKind(_ st: [CheckStep: StepState], _ step: CheckStep) -> HostProblem? {
    if case .failed(let p)? = st[step] { return p }
    return nil
}

func warnKind(_ st: [CheckStep: StepState], _ step: CheckStep) -> HostProblem? {
    if case let .warn(_, p)? = st[step] { return p }
    return nil
}

func isOK(_ st: [CheckStep: StepState], _ step: CheckStep) -> Bool {
    if case .ok? = st[step] { return true }
    return false
}

/// `islet-probe step5 --host ADDRESS --user USER --key PRIVATE_KEY_PATH --fp FINGERPRINT`:
/// success, first fingerprint, wrong fingerprint, random key, wrong port, unknown name, no response, not SSH, jump host (the host via its own 127.0.0.1:22),
/// development switches (no hc, no put_chunks, claude not signed in), install dry run, key install (temporary home under /tmp), host capabilities
func cmdStep5(_ o: Opts) async throws {
    let key = try OpenSSHKey.parse(try keyBytes(o))
    guard let fp = o.fp else { return check("step5.args", false, "要给 --fp") }
    let mini = SSHTarget(host: o.host, port: o.port, user: o.user)
    func input(_ t: SSHTarget = mini, fp f: String? = fp, cred: SSHCredential? = nil, jump: JumpHost? = nil, hc: String? = nil, faults: String? = nil) -> HostCheckInput {
        var i = HostCheckInput(name: "mac mini", target: t, jump: jump, fingerprint: f, credential: cred ?? .key(key), hcPath: hc)
        i.faults = DevFaults.parse(faults)
        return i
    }

    // 1. Success
    let (ok, okSt, okCh) = await runCheck("成功", input(), keep: true)
    check("s5.ok", ok.canConnect && isOK(okSt, .reach) && isOK(okSt, .identity) && isOK(okSt, .signIn) && isOK(okSt, .service) && isOK(okSt, .claude),
          "hc \(ok.hcPath ?? "?") claude \(ok.claude?.path ?? "?") \(ok.claude?.version ?? "?") 登录 \(ok.claude?.loggedIn.map { "\($0)" } ?? "?")")
    check("s5.ok-service", ok.service?.canUpload == true && ok.service?.canExec == true, "herdr-core \(ok.service?.version ?? "?") features \(ok.service?.features.sorted() ?? [])")
    check("s5.ok-latency", (ok.connectMs ?? 0) > 0, "\(f0(ok.connectMs ?? 0)) ms")

    // Host capabilities (the script the app runs after connecting), through machine.exec
    if let c = okCh.client {
        let e = try await c.exec(["/bin/sh", "-c", HostScripts.caps], timeout: 15)
        var caps = HostCaps()
        caps.service = ok.service
        caps.gui = ok.service?.gui
        caps.apply(fields: CommandResult(code: e.code, out: e.stdoutText, err: "").fields)
        check("s5.caps", caps.os == "Darwin" && caps.pbcopy && caps.osascript && caps.gui == true && caps.clipboardBlock == nil,
              "os=\(caps.os ?? "?") gui=\(caps.gui.map { "\($0)" } ?? "?") files=\(caps.filesDir ?? "?")")
        check("s5.caps-files", caps.filesDir == "/Users/\(o.user)/.local/state/herdr-core/default/files", caps.filesDir ?? "nil")
    }
    // Install dry run: read-only
    do {
        let lines = try await okCh.installRehearsal()
        for l in lines { log("[演练] \(l)") }
        check("s5.rehearsal", lines.contains { $0.contains("能写") } && lines.last?.contains(HostScripts.installCommand) == true)
    } catch { check("s5.rehearsal", false, "\(error)") }
    // Key install: into /tmp/islet6-home (ISLET_HOME), not the real authorized_keys; done twice, the second should say already
    do {
        let (_, pub) = OpenSSHKey.generateEd25519(comment: "islet6-test")
        let a = try await okCh.installKey(publicLine: pub, homeOverride: "/tmp/islet6-home")
        let b = try await okCh.installKey(publicLine: pub, homeOverride: "/tmp/islet6-home")
        let ls = try await okCh.transport!.run("/bin/sh -c 'stat -f \"%Lp %N\" /tmp/islet6-home/.ssh /tmp/islet6-home/.ssh/authorized_keys; wc -l < /tmp/islet6-home/.ssh/authorized_keys'")
        log("[装密钥] 第一次 \(a)，第二次 \(b)；\(ls.out.replacingOccurrences(of: "\n", with: " | "))")
        check("s5.installkey", a == "added" && b == "already" && ls.out.contains("700 /tmp/islet6-home/.ssh") && ls.out.contains("600 /tmp/islet6-home/.ssh/authorized_keys"))
        _ = try await okCh.transport!.run("/bin/rm -rf /tmp/islet6-home")
    } catch { check("s5.installkey", false, "\(error)") }
    okCh.close()

    // 2. First connection: stop once we have the fingerprint, send no sign-in details
    let (_, trSt, _) = await runCheck("第一次", input(fp: nil))
    if case let .needsTrust(got, _, j)? = trSt[.identity] {
        check("s5.trust", got == fp && !j && trSt[.signIn] == .pending, got)
    } else { check("s5.trust", false, describe(trSt[.identity] ?? .pending)) }

    // 3. Wrong fingerprint
    let (_, badFp, _) = await runCheck("错指纹", input(fp: "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"))
    check("s5.fp-changed", failedKind(badFp, .identity)?.kind == .hostKeyChanged && badFp[.signIn] == .pending)

    // 4. Random private key (never authorized anywhere)
    let rnd = try OpenSSHKey.parse(OpenSSHKey.generateEd25519(comment: "islet6-random").privateFile)
    let (_, badKey, _) = await runCheck("随机私钥", input(cred: .key(rnd)))
    check("s5.key-rejected", failedKind(badKey, .signIn)?.kind == .keyRejected && isOK(badKey, .identity))

    // 5. Nobody listens on the port (local 127.0.0.1:2)
    let (_, refused, _) = await runCheck("端口拒绝", input(SSHTarget(host: "127.0.0.1", port: 2, user: o.user)))
    check("s5.refused", failedKind(refused, .reach)?.kind == .refused)

    // 6. Name that can't be found (.invalid is guaranteed not to exist)
    let (_, noName, _) = await runCheck("名字", input(SSHTarget(host: "islet6-nohost.invalid", port: 22, user: o.user)))
    check("s5.name", failedKind(noName, .reach)?.kind == .nameNotFound, describe(noName[.reach] ?? .pending))

    // 7. Ports that aren't SSH: start one locally that answers HTTP and one that says nothing
    for mode in ["http", "silent"] {
        let srv = TestSSHD(port: o.testPort + (mode == "http" ? 1 : 2), mode: mode, password: "")
        try srv.start()
        let (_, st, _) = await runCheck("不是 SSH（\(mode)）", input(SSHTarget(host: "127.0.0.1", port: srv.port, user: o.user)))
        check("s5.notssh-\(mode)", failedKind(st, .reach)?.kind == .notSSH)
        srv.stop()
    }

    // 8. No response: a documentation address from RFC 5737 (guaranteed unused), wait for the connection to time out
    if o.noAnswer {
        let (_, na, _) = await runCheck("没回应", input(SSHTarget(host: "192.0.2.1", port: 22, user: o.user)))
        check("s5.noanswer", failedKind(na, .reach)?.kind == .noAnswer, describe(na[.reach] ?? .pending))
    }

    // 9. Wrong hc path / development switches
    let (_, wrongHC, _) = await runCheck("hc 路径错", input(hc: "/nonexistent/islet6/hc"))
    check("s5.hc-path", failedKind(wrongHC, .service)?.kind == .serviceMissing && isOK(wrongHC, .signIn))
    let (_, noHC, _) = await runCheck("开关 no-hc", input(faults: "no-hc"))
    check("s5.no-hc", failedKind(noHC, .service)?.kind == .serviceMissing && failedKind(noHC, .service)?.fix.contains("安装命令") == true && isOK(noHC, .signIn))
    let (r6, noChunks, _) = await runCheck("开关 no-put-chunks", input(faults: "no-put-chunks"))
    check("s5.no-chunks", warnKind(noChunks, .service)?.kind == .serviceOld && r6.canConnect)
    let (r7, loggedOut, _) = await runCheck("开关 claude-logged-out", input(faults: "claude-logged-out"))
    check("s5.logged-out", warnKind(loggedOut, .claude)?.kind == .claudeLoggedOut && r7.canConnect)
    let (_, noClaude, _) = await runCheck("开关 no-claude", input(faults: "no-claude"))
    check("s5.no-claude", warnKind(noClaude, .claude)?.kind == .claudeMissing)

    // 10. Jump host: the host is its own jump host, reaching its own 127.0.0.1:22 through itself (same key, same host key)
    let loop = SSHTarget(host: "127.0.0.1", port: 22, user: o.user)
    let (jr, jSt, _) = await runCheck("跳板机", input(loop, jump: JumpHost(ssh: mini, fingerprint: fp)))
    check("s5.jump", jr.canConnect && jr.jumpFingerprint == fp && jr.fingerprint == fp, "跳板机指纹 \(jr.jumpFingerprint ?? "?")")
    _ = jSt
    let (_, jTrust, _) = await runCheck("跳板机第一次", input(loop, jump: JumpHost(ssh: mini, fingerprint: nil)))
    if case let .needsTrust(got, _, j)? = jTrust[.identity] { check("s5.jump-trust", j && got == fp) } else { check("s5.jump-trust", false) }
    let (_, jBad, _) = await runCheck("跳板机错指纹", input(loop, jump: JumpHost(ssh: mini, fingerprint: "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")))
    check("s5.jump-fp", failedKind(jBad, .identity).map { $0.kind == .hostKeyChanged && $0.atJump } == true)
    let (_, jUnreach, _) = await runCheck("跳板机连不到", input(SSHTarget(host: "127.0.0.1", port: 2, user: o.user), jump: JumpHost(ssh: mini, fingerprint: fp)))
    check("s5.jump-unreach", failedKind(jUnreach, .reach)?.kind == .unreachable, describe(jUnreach[.reach] ?? .pending))
}

/// `islet-probe step5pw --port P`: the password path against the local test server:
/// first fingerprint → wrong password → right password (stops at Service, no herdr-core) → dry run → install islet's key → sign in with the new key;
/// then a server that takes public keys only (tests “password sign-in not allowed”), and a private key against one that takes passwords only (a random key)
func cmdStep5Password(_ o: Opts) async throws {
    let pw = "islet6-" + UUID().uuidString.prefix(8)
    let srv = TestSSHD(port: o.testPort, mode: "ssh", password: pw)
    try srv.start()
    defer { srv.stop() }
    let t = SSHTarget(host: "127.0.0.1", port: srv.port, user: srv.user)
    func input(_ cred: SSHCredential, fp: String?) -> HostCheckInput {
        HostCheckInput(name: "测试 Mac", target: t, fingerprint: fp, credential: cred)
    }
    let (_, first, _) = await runCheck("密码·第一次", input(.password(pw), fp: nil))
    guard case let .needsTrust(fp, _, _)? = first[.identity] else { return check("pw.trust", false) }
    check("pw.trust", fp == srv.fingerprint)
    let (_, wrong, _) = await runCheck("密码·错的", input(.password("not-the-password"), fp: fp))
    check("pw.wrong", failedKind(wrong, .signIn)?.kind == .passwordWrong)
    let (r, right, ch) = await runCheck("密码·对的", input(.password(pw), fp: fp), keep: true)
    check("pw.right-then-no-hc", isOK(right, .signIn) && failedKind(right, .service)?.kind == .serviceMissing && !r.canConnect)
    let lines = (try? await ch.installRehearsal()) ?? []
    for l in lines { log("[演练] \(l)") }
    check("pw.rehearsal", lines.contains { $0.contains("能写") })
    let (priv, pub) = OpenSSHKey.generateEd25519(comment: "islet@probe")
    let how = try await ch.installKey(publicLine: pub)
    let how2 = try await ch.installKey(publicLine: pub)
    ch.close()
    check("pw.installkey", how == "added" && how2 == "already" && srv.authorizedCount == 1)
    let tr = SSHTransport(target: t, credential: .key(try OpenSSHKey.parse(priv)), hostKey: .pinned(fp), serviceCommand: "")
    do {
        try await tr.connect()
        check("pw.new-key-login", true, "用 islet 刚装的钥匙登录成功")
    } catch { check("pw.new-key-login", false, "\(error)") }
    tr.close()
    // A private key against a password-only server? This one accepts both; use a key that was never installed → key rejected
    let rnd = try OpenSSHKey.parse(OpenSSHKey.generateEd25519(comment: "r").privateFile)
    let (_, rk, _) = await runCheck("私钥·没装过", input(.key(rnd), fp: fp))
    check("pw.key-rejected", failedKind(rk, .signIn)?.kind == .keyRejected)

    let pubOnly = TestSSHD(port: o.testPort + 3, mode: "pubonly", password: pw)
    try pubOnly.start()
    defer { pubOnly.stop() }
    let (_, po, _) = await runCheck("只认公钥·用密码", HostCheckInput(name: "测试 Mac", target: SSHTarget(host: "127.0.0.1", port: pubOnly.port, user: pubOnly.user),
                                                         fingerprint: pubOnly.fingerprint, credential: .password(pw)))
    check("pw.not-allowed", failedKind(po, .signIn)?.kind == .passwordNotAllowed, describe(po[.signIn] ?? .pending))

    let pwOnly = TestSSHD(port: o.testPort + 4, mode: "pwonly", password: pw)
    try pwOnly.start()
    defer { pwOnly.stop() }
    let (_, ko, _) = await runCheck("只认密码·用私钥", HostCheckInput(name: "测试 Mac", target: SSHTarget(host: "127.0.0.1", port: pwOnly.port, user: pwOnly.user),
                                                        fingerprint: pwOnly.fingerprint, credential: .key(rnd)))
    check("pw.key-not-allowed", failedKind(ko, .signIn)?.kind == .keyNotAllowed, describe(ko[.signIn] ?? .pending))
}
