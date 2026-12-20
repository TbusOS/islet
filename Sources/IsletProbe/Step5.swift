// 第 5 步的自测和实测（DESIGN.md 第 21 节）：添加主机的五步检查、出错分类、跳板机、密码登录装密钥、主机能力。
// 私钥只按路径读成字节；随机生成的私钥只在内存里；测试密码只给本机的测试服务器用，不打印。
import Foundation
import IsletKit
import NIOCore
import NIOPosix
import NIOSSH

// MARK: - 不连网的自测

func selftestStep5() {
    // 生成的密钥：能被自己的解析器读回，公钥一行和从私钥文件算出来的一样
    let (priv, pub) = OpenSSHKey.generateEd25519(comment: "islet@test")
    let parsed = try? OpenSSHKey.parse(priv)
    check("key.gen-parse", parsed != nil)
    // 从私钥文件算出的那一行没有注释（NIO 的写法），和生成时给的那行去掉注释后一样
    let fromFile = (try? OpenSSHKey.publicLine(ofPrivateFile: priv)) ?? "nil"
    check("key.gen-publine", pub == fromFile + " islet@test" && pub.hasPrefix("ssh-ed25519 "), "\(pub) / \(fromFile)")
    check("key.gen-format", String(decoding: priv, as: UTF8.self).hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----\n"))
    check("key.gen-pub-nio", (try? NIOSSHPublicKey(openSSHPublicKey: pub)) == parsed?.publicKey)
    // 两次生成不一样
    check("key.gen-random", OpenSSHKey.generateEd25519(comment: "x").publicLine != OpenSSHKey.generateEd25519(comment: "x").publicLine)

    // 老存档（第 1 步存的：没有 id、keySource、keyAccount）能读出来；钥匙串账户沿用主机名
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

    // 出错分类：每一种连接层错误 → 哪一步、一句话、重试有没有用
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
    // 反向：被拒的凭据不能被当成「重试就好」
    check("problem.reverse", !kind(TransportError.authFailed("x")).retryHelps && kind(TransportError.refused("x")).retryHelps)

    // hello → 服务能力
    let hello = try! JSONValue.parse(Data(#"{"version":"0.1.23","generation":1,"features":["put_chunks"],"methods":["terminal.attach","terminal.send","terminal.run","terminal.keys","events.subscribe","terminal.put","terminal.put_begin","terminal.put_chunk","terminal.put_finish","machine.exec"],"login_session":{"gui":true}}"#.utf8))
    var si = ServiceInfo(hello: hello)
    check("service.full", si.missingRequired.isEmpty && si.missingWanted.isEmpty && si.canUpload && si.canExec && si.gui == true)
    si.apply(DevFaults.parse("no-put-chunks,no-machine-exec"))
    check("service.faults", !si.canUpload && !si.canExec && si.missingWanted == ["machine.exec", "put_chunks"], "\(si.missingWanted)")
    let old2 = ServiceInfo(hello: try! JSONValue.parse(Data(#"{"version":"0.0.9","generation":1,"methods":["terminal.attach"]}"#.utf8)))
    check("service.old", !old2.missingRequired.isEmpty && old2.gui == nil)

    // claude auth status：只留路径、版本、登录了没、方式（邮箱等不留）
    let ci = ClaudeInfo.parse("claude=/Users/z/.local/bin/claude\nver=2.1.353 (Claude Code)\n---auth---\n{\"loggedIn\":true,\"authMethod\":\"claude.ai\",\"email\":\"someone@example.com\"}\n")
    check("claude.parse", ci.path == "/Users/z/.local/bin/claude" && ci.version == "2.1.353 (Claude Code)" && ci.loggedIn == true && ci.authMethod == "claude.ai")
    check("claude.no-email", !"\(ci)".contains("example.com"), "\(ci)")
    check("claude.missing", ClaudeInfo.parse("claude=\n").path == nil)
    check("claude.logged-out", ClaudeInfo.parse("claude=/c\nver=1\n---auth---\n{\"loggedIn\":false}").loggedIn == false)

    // 主机能力 → 变灰原因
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

    // 附件目录放行规则
    check("launch.read-rule", ClaudeLaunch.readRule("/Users/z/.local/state/herdr-core/default/files/") == "Read(//Users/z/.local/state/herdr-core/default/files/**)")
    var l = ClaudeLaunch(claudePath: "/c", start: .fresh(sessionId: "s"), permissionMode: "manual", worktree: true)
    l.allowReadDir = "/f"
    check("launch.argv", l.argv == ["/c", "--session-id", "s", "--permission-mode", "manual", "--allowedTools", "Read(//f/**)", "--worktree"], "\(l.argv)")
    check("launch.resume-keeps-rule", ClaudeLaunch.resumeArgv(from: l.argv, sessionId: "s").contains("Read(//f/**)"))
    l.allowReadDir = "relative"
    check("launch.reject-relative", !l.argv.contains("--allowedTools"))

    // 装密钥的那段 sh：只加一行、判重用整行比对、目录 700 文件 600；ISLET_HOME 只在测试时出现
    let s = HostScripts.installKey(publicLine: "ssh-ed25519 AAAA it's")
    check("installkey.script", s.contains("grep -qxF") && s.contains("chmod 700") && s.contains("chmod 600") && s.contains("'ssh-ed25519 AAAA it'\\''s'") && !s.hasPrefix("ISLET_HOME="))
    check("installkey.override", HostScripts.installKey(publicLine: "k", homeOverride: "/tmp/x y").hasPrefix("ISLET_HOME='/tmp/x y'; "))
    check("install.command", HostScripts.installCommand == "curl -fsSL https://releases.herdr.dev/core/install.sh | sh")
}

// MARK: - 本机的测试服务器（只听 127.0.0.1）

/// 模拟几种主机：`ssh` 是一台没装 herdr-core 的 Mac（认密码，也认「装进来」的公钥）；
/// `pubonly` 只认公钥（测「不允许密码登录」）；`silent` 连上不说话；`http` 回一行 HTTP（测「端口上不是 SSH」）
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
            // close：连上就关（像 SSH 端口转发的那头没人听时：本机这头接了，马上又关）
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

    /// exec：认得 islet 会跑的几段 sh，回固定的结果（这台「没装 herdr-core」）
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
                // 装密钥：从 sh 里取出 line='…' 那一行公钥，记下来，之后认它
                // 命令是 /bin/sh -c '…'：里面的单引号写成了 '\''，先还原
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

/// `islet-probe testsshd --port P [--mode ssh|pubonly|silent|http] [--seconds N]`：给界面测试用，跑到时间或被结束。
/// 测试密码从环境变量 ISLET6_TEST_PASSWORD 读（不进命令行、不打印）
func cmdTestSSHD(_ o: Opts) async throws {
    let pw = ProcessInfo.processInfo.environment["ISLET6_TEST_PASSWORD"] ?? ""
    let s = TestSSHD(port: o.port, mode: o.mode, password: pw)
    try s.start()
    log("testsshd: 听 127.0.0.1:\(o.port)，模式 \(o.mode)，用户 \(s.user)，指纹 \(s.fingerprint)，密码 \(pw.isEmpty ? "没设" : "已设（不打印）")")
    await sleepS(o.seconds > 0 ? o.seconds : 600)
    s.stop()
    log("testsshd: 到时间，停了")
}

// MARK: - 五步检查（对真主机，加本机测试服务器）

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

/// 跑一次检查，打印每一步的最后状态，返回报告和最后状态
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

/// `islet-probe step5 --host 主机地址 --user 用户名 --key 私钥路径 --fp 指纹`：
/// 成功路径、第一次确认指纹、错指纹、随机私钥、错端口、查不到的名字、没回应的地址、不是 SSH 的端口、跳板机（mini 经它自己的 127.0.0.1:22）、
/// 开发开关（没装 hc、没 put_chunks、claude 没登录）、安装演练、装密钥（装到 /tmp 下的临时家目录）、主机能力
func cmdStep5(_ o: Opts) async throws {
    let key = try OpenSSHKey.parse(try keyBytes(o))
    guard let fp = o.fp else { return check("step5.args", false, "要给 --fp") }
    let mini = SSHTarget(host: o.host, port: o.port, user: o.user)
    func input(_ t: SSHTarget = mini, fp f: String? = fp, cred: SSHCredential? = nil, jump: JumpHost? = nil, hc: String? = nil, faults: String? = nil) -> HostCheckInput {
        var i = HostCheckInput(name: "mac mini", target: t, jump: jump, fingerprint: f, credential: cred ?? .key(key), hcPath: hc)
        i.faults = DevFaults.parse(faults)
        return i
    }

    // 1. 成功路径
    let (ok, okSt, okCh) = await runCheck("成功", input(), keep: true)
    check("s5.ok", ok.canConnect && isOK(okSt, .reach) && isOK(okSt, .identity) && isOK(okSt, .signIn) && isOK(okSt, .service) && isOK(okSt, .claude),
          "hc \(ok.hcPath ?? "?") claude \(ok.claude?.path ?? "?") \(ok.claude?.version ?? "?") 登录 \(ok.claude?.loggedIn.map { "\($0)" } ?? "?")")
    check("s5.ok-service", ok.service?.canUpload == true && ok.service?.canExec == true, "herdr-core \(ok.service?.version ?? "?") features \(ok.service?.features.sorted() ?? [])")
    check("s5.ok-latency", (ok.connectMs ?? 0) > 0, "\(f0(ok.connectMs ?? 0)) ms")

    // 主机能力（连上后 App 查的那一段），经 machine.exec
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
    // 安装演练：只读
    do {
        let lines = try await okCh.installRehearsal()
        for l in lines { log("[演练] \(l)") }
        check("s5.rehearsal", lines.contains { $0.contains("能写") } && lines.last?.contains(HostScripts.installCommand) == true)
    } catch { check("s5.rehearsal", false, "\(error)") }
    // 装密钥：装到 /tmp/islet6-home（ISLET_HOME），不碰真的 authorized_keys；装两次，第二次应该是 already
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

    // 2. 第一次连：拿到指纹就停，不发登录信息
    let (_, trSt, _) = await runCheck("第一次", input(fp: nil))
    if case let .needsTrust(got, _, j)? = trSt[.identity] {
        check("s5.trust", got == fp && !j && trSt[.signIn] == .pending, got)
    } else { check("s5.trust", false, describe(trSt[.identity] ?? .pending)) }

    // 3. 指纹不对
    let (_, badFp, _) = await runCheck("错指纹", input(fp: "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"))
    check("s5.fp-changed", failedKind(badFp, .identity)?.kind == .hostKeyChanged && badFp[.signIn] == .pending)

    // 4. 随机私钥（谁都没授权过）
    let rnd = try OpenSSHKey.parse(OpenSSHKey.generateEd25519(comment: "islet6-random").privateFile)
    let (_, badKey, _) = await runCheck("随机私钥", input(cred: .key(rnd)))
    check("s5.key-rejected", failedKind(badKey, .signIn)?.kind == .keyRejected && isOK(badKey, .identity))

    // 5. 端口没人听（本机 127.0.0.1:2）
    let (_, refused, _) = await runCheck("端口拒绝", input(SSHTarget(host: "127.0.0.1", port: 2, user: o.user)))
    check("s5.refused", failedKind(refused, .reach)?.kind == .refused)

    // 6. 查不到的名字（.invalid 保证不存在）
    let (_, noName, _) = await runCheck("名字", input(SSHTarget(host: "islet6-nohost.invalid", port: 22, user: o.user)))
    check("s5.name", failedKind(noName, .reach)?.kind == .nameNotFound, describe(noName[.reach] ?? .pending))

    // 7. 不是 SSH 的端口：本机起一个回 HTTP 的、一个不说话的
    for mode in ["http", "silent"] {
        let srv = TestSSHD(port: o.testPort + (mode == "http" ? 1 : 2), mode: mode, password: "")
        try srv.start()
        let (_, st, _) = await runCheck("不是 SSH（\(mode)）", input(SSHTarget(host: "127.0.0.1", port: srv.port, user: o.user)))
        check("s5.notssh-\(mode)", failedKind(st, .reach)?.kind == .notSSH)
        srv.stop()
    }

    // 8. 没有回应：RFC 5737 的文档地址（保证没有人用），等连接超时
    if o.noAnswer {
        let (_, na, _) = await runCheck("没回应", input(SSHTarget(host: "192.0.2.1", port: 22, user: o.user)))
        check("s5.noanswer", failedKind(na, .reach)?.kind == .noAnswer, describe(na[.reach] ?? .pending))
    }

    // 9. hc 路径写错 / 开发开关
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

    // 10. 跳板机：mini 当跳板机，经它连它自己的 127.0.0.1:22（同一把钥匙、同一个主机钥）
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

/// `islet-probe step5pw --port P`：本机测试服务器上走密码那条路：
/// 第一次确认指纹 → 错密码 → 对密码（服务那步停在没装 herdr-core）→ 演练 → 装 islet 的密钥 → 用新钥匙登录；
/// 再起一个只认公钥的，测「不允许密码登录」，以及用私钥连只认密码的（拿随机私钥）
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
    // 私钥连只开了密码的？这台两种都认；用一把没装过的私钥 → 私钥被拒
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
