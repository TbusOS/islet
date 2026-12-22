// Self-tests and live tests of the second half of step 5, the direct connection over Tailscale (DESIGN.md §22).
// Host-side commands (make a pairing code, list devices, revoke, check listen addresses) run over SSH; islet's side is all direct connection.
// Tokens and pairing codes are never printed (logs have only the length and the "ih1_" prefix); the host's clipboard is restored after the test.
import CryptoKit
import Foundation
import IsletKit
import NIOCore
import NIOPosix

// MARK: - Self-tests without a network

func selftestStep5b() {
    // Probe helpers: the round prefix of test session names, and what path the "direct" target really takes
    check("probe.test-prefix", testPrefix("islet8-d1") == "islet8-" && testPrefix("islet7-also") == "islet7-"
          && testPrefix("islet8-") == nil && testPrefix("e10a") == nil && testPrefix("xislet8-a") == nil && testPrefix("isletx-a") == nil)
    let viaForward = DirectRoute(target: DirectTarget(host: "127.0.0.1", port: 47811), host: "mini.local")
    let local = DirectRoute(target: DirectTarget(host: "127.0.0.1", port: 47811), host: "localhost")
    let real = DirectRoute(target: DirectTarget(host: "100.100.100.100", port: 47811), host: "100.100.100.100")
    check("probe.route", viaForward.csv == "direct-via-local-forward" && local.csv == "direct-local" && real.csv == "direct"
          && !real.label.contains("转发"), "\(viaForward.label)｜\(local.label)｜\(real.label)")
    // Frames: encode then decode gives the same; so does feeding one byte at a time
    let frames: [HostdFrame] = [.data(Data("hi".utf8)), .stderr(Data("oops".utf8)), .exit(3), .exit(-1), .ping, .pong, .eof, .data(Data())]
    var enc = Data()
    for f in frames { enc.append(f.encoded()) }
    var d1 = FrameDecoder()
    check("wire.frames-roundtrip", (try? d1.push(enc)) == frames)
    var d2 = FrameDecoder()
    var got: [HostdFrame] = []
    for b in enc { got += (try? d2.push(Data([b]))) ?? [] }
    check("wire.frames-bytewise", got == frames && d2.buffered == 0, "\(got.count) 帧")
    var d3 = FrameDecoder(maxFrame: 10)
    do { _ = try d3.push(HostdFrame.data(Data(count: 11)).encoded()); check("wire.frame-too-big", false, "没报错") } catch {
        check("wire.frame-too-big", (error as? FrameError) == .tooBig(11), "\(error)")
    }
    var d4 = FrameDecoder()
    do { _ = try d4.push(Data([UInt8(ascii: "z"), 0, 0, 0, 0])); check("wire.frame-unknown", false, "没报错") } catch {
        check("wire.frame-unknown", (error as? FrameError) == .unknownType(UInt8(ascii: "z")), "\(error)")
    }
    // Banner line
    let b = HostdWire.parseBanner("ISLET-HOSTD/1 0.1.0")
    check("wire.banner", b?.proto == 1 && b?.version == "0.1.0" && HostdWire.banner(version: "0.1.0") == "ISLET-HOSTD/1 0.1.0\n")
    check("wire.banner-ssh", HostdWire.parseBanner("SSH-2.0-OpenSSH_10.6") == nil)
    // Pairing code: spaces and hyphens are fine; not 6 digits, or full-width digits, is rejected
    check("wire.code", HostdWire.normalizeCode("481 902") == "481902" && HostdWire.normalizeCode("481-902") == "481902"
        && HostdWire.normalizeCode("48190") == nil && HostdWire.normalizeCode("4819021") == nil
        && HostdWire.normalizeCode("abcdef") == nil && HostdWire.normalizeCode("４８１９０２") == nil)
    // Requests are logged without the token and pairing code
    let rq = HostdRequest(op: .pair, token: "ih1_SECRET", code: "123456", device: "my-mac")
    check("wire.redacted", !rq.redacted.contains("SECRET") && !rq.redacted.contains("123456"), rq.redacted)

    // Listen address: only loopback, and 100.64/10 or fd7a:115c:a1e0::/48 on this machine's Tailscale interface
    let ifs = [ListenPolicy.Iface(name: "lo0", address: "127.0.0.1"), .init(name: "lo0", address: "::1"),
               .init(name: "en0", address: "192.168.1.5"), .init(name: "utun4", address: "100.64.0.10"),
               .init(name: "utun4", address: "fd7a:115c:a1e0::1234"), .init(name: "en1", address: "100.70.0.1")]
    let allow = ["127.0.0.1", "::1", "100.64.0.10", "fd7a:115c:a1e0::1234"]
    let deny = ["0.0.0.0", "::", "192.168.1.5", "100.70.0.1", "100.100.100.100", "127.0.0.2", "mini.local", "fd7a:115c:a1e0::9999"]
    for h in allow { check("listen.allow \(h)", ListenPolicy.check(host: h, port: 47811, interfaces: ifs).isOK) }
    for h in deny {
        let v = ListenPolicy.check(host: h, port: 47811, interfaces: ifs)
        var why = ""
        if case .rejected(let w) = v { why = w }
        check("listen.deny \(h)", !v.isOK && !why.isEmpty, why)
    }
    check("listen.parse", ListenPolicy.parse("[::1]:47811").map { $0.host == "::1" && $0.port == 47811 } == true
        && ListenPolicy.parse("127.0.0.1").map { $0.host == "127.0.0.1" && $0.port == HostdWire.defaultPort } == true
        && ListenPolicy.parse("100.64.0.10:1").map { $0.host == "100.64.0.10" && $0.port == 1 } == true)

    // Background mode: which address to listen on as Tailscale comes and goes (DESIGN.md §27.2)
    let lan = [ListenPolicy.Iface(name: "lo0", address: "127.0.0.1"), .init(name: "en0", address: "192.168.1.5"), .init(name: "en1", address: "100.70.0.1")]
    let v6 = ListenPolicy.Iface(name: "utun4", address: "fd7a:115c:a1e0::1234"), v4 = ListenPolicy.Iface(name: "utun4", address: "100.64.0.10")
    let other = ListenPolicy.Iface(name: "utun5", address: "100.64.1.2")
    let plans: [(String, String?, [ListenPolicy.Iface], ListenPlan.Step)] = [
        ("off", nil, lan, .wait),
        ("on", nil, lan + [v6, v4], .listen("100.64.0.10")),
        ("on-v6-only", nil, lan + [v6], .listen("fd7a:115c:a1e0::1234")),
        ("same", "100.64.0.10", lan + [v6, v4], .keep),
        ("same-not-first", "100.64.0.10", lan + [other, v4], .keep),
        ("same-v6-spelling", "fd7a:115c:a1e0:0::1234", lan + [v6], .keep),
        ("gone", "100.64.0.10", lan, .stop),
        ("changed", "100.64.0.10", lan + [other], .move("100.64.1.2")),
    ]
    for (n, cur, table, want) in plans {
        let got = ListenPlan.next(current: cur, interfaces: table)
        check("plan.\(n)", got == want, "\(got)")
    }
    check("plan.spec", ListenPlan.spec("100.64.0.10", port: 1) == "100.64.0.10:1" && ListenPlan.spec("fd7a::1", port: 1) == "[fd7a::1]:1")

    // The steps of the check
    check("steps.direct", CheckStep.steps(for: .tailscale) == [.reach, .pair, .service, .claude])
    check("steps.ssh", CheckStep.steps(for: .ssh) == [.reach, .identity, .signIn, .service, .claude])

    // Errors: the same error reads differently for the two methods; the direct-connection ones each have their own "what you can do"
    let t = SSHTarget(host: "100.64.0.10", port: 47811, user: "")
    let refusedTS = HostProblem.from(TransportError.refused("x"), step: .reach, name: "mini", target: t, method: .tailscale)
    let refusedSSH = HostProblem.from(TransportError.refused("x"), step: .reach, name: "mini", target: SSHTarget(host: "h", port: 22, user: "u"))
    check("problem.refused-direct", refusedTS.fix.contains("安装命令") && !refusedSSH.fix.contains("安装命令"), refusedTS.fix)
    let tok = HostProblem.from(TransportError.tokenRejected("x"), step: .pair, name: "mini", target: t, method: .tailscale)
    check("problem.token", tok.kind == .tokenRejected && tok.step == .pair && !tok.retryHelps && tok.fix.contains("重新配对"), tok.fix)
    let wrong = HostProblem.from(TransportError.pairRejected(code: "wrong-code", message: "", left: 3), step: .pair, name: "mini", target: t, method: .tailscale)
    check("problem.code-wrong", wrong.kind == .codeWrong && wrong.title.contains("还能再试 3 次"), wrong.title)
    let kinds: [(String, HostProblem.Kind)] = [("expired", .codeExpired), ("code-dead", .codeDead), ("no-code", .noCode)]
    for (c, k) in kinds {
        let p = HostProblem.from(TransportError.pairRejected(code: c, message: "", left: nil), step: .pair, name: "mini", target: t, method: .tailscale)
        check("problem.\(c)", p.kind == k && p.step == .pair && p.fix.contains("islet-hostd pair"), p.title)
    }
    let ssh = HostProblem.from(TransportError.notIslet("回话的是 SSH"), step: .reach, name: "mini", target: t, method: .tailscale)
    check("problem.not-islet-ssh", ssh.kind == .notIslet && ssh.fix.contains("SSH 的端口"), ssh.fix)
    let older = HostProblem.from(TransportError.protocolMismatch("x"), step: .reach, name: "mini", target: t, method: .tailscale)
    check("problem.protocol-old", older.kind == .protocolOld)
    check("install.command", HostdInstall.installCommand.hasPrefix("curl -fsSL https://") && HostdInstall.installCommand.hasSuffix("install-hostd.sh | sh"))
    let silent = HostProblem.from(TransportError.silentClose("x"), step: .reach, name: "mini", target: t, method: .tailscale)
    check("problem.silent", silent.kind == .hostdSilent && silent.retryHelps, silent.title)
    let missing = HostProblem.from(TransportError.serviceMissing("x"), step: .service, name: "mini", target: t, method: .tailscale)
    check("problem.service-missing-direct", missing.fine.contains("islet 服务"), missing.fine)

    // Host settings: an old save reads as SSH without the two direct-connection fields; a direct one is the same after saving and reading
    let old = try? JSONDecoder().decode(HostConfig.self, from: Data(#"{"name":"m","ssh":{"host":"h","port":22,"user":"u"}}"#.utf8))
    check("config.legacy", old?.kind == .ssh && old?.direct == nil && old?.deviceID == nil)
    let dc = HostConfig(name: "m", kind: .tailscale, ssh: SSHTarget(host: "100.64.1.2", port: 22, user: "z"), hcPath: "",
                        direct: DirectTarget(host: "100.64.1.2", port: 47811), deviceID: "abcd1234")
    let back = (try? JSONEncoder().encode(dc)).flatMap { try? JSONDecoder().decode(HostConfig.self, from: $0) }
    check("config.direct-roundtrip", back == dc && dc.displayAddress == "100.64.1.2:47811")
    check("config.direct-v6", DirectTarget(host: "fd7a:115c:a1e0::1", port: 1).display == "[fd7a:115c:a1e0::1]:1")

    // Permission mode: the line below the input box in Claude Code 2.1.353 (the four screens captured in logs/step5b/mode/)
    let rule = String(repeating: "─", count: 60)
    func screen(_ foot: String?) -> String {
        "\n\n\(rule)\n❯ Try \"write a test for <filepath>\"\n\(rule)\n" + (foot.map { "  \($0)\n" } ?? "\n")
    }
    let samples: [(String?, ClaudeScreen.ModeReading?)] = [
        ("⏸ manual mode on · ? for shortcuts", .known("manual")),
        ("⏵⏵ accept edits on (shift+tab to cycle)", .known("acceptEdits")),
        ("⏵⏵ auto mode on (shift+tab to cycle) · /plan to plan first", .known("auto")),
        ("? for shortcuts", .unknown),
        (nil, .unknown),
    ]
    for (foot, want) in samples {
        let got = ClaudeScreen.permissionMode(screen(foot))
        check("mode.\(foot.map { String($0.prefix(12)) } ?? "无底行")", got == want, "\(String(describing: got))")
    }
    // No input box on screen (a permission dialog): nothing to read, keep the last one
    check("mode.dialog", ClaudeScreen.permissionMode("Do you want to proceed?\n❯ 1. Yes\n  2. No\n") == nil)
    // Launch mode: islet's label first, then argv
    func term(_ json: String) -> HCTerminal { HCTerminal(json: (try? JSONValue.parse(Data(json.utf8))) ?? .null) }
    check("mode.launch-argv", term(#"{"address":"a","argv":["claude","--permission-mode","plan"]}"#).launchMode == "plan")
    check("mode.launch-label", term(#"{"address":"a","argv":["claude","--permission-mode","plan"],"labels":{"islet.mode":"auto"}}"#).launchMode == "auto")
    check("mode.launch-none", term(#"{"address":"a","argv":["claude"]}"#).launchMode == nil)
}

// MARK: - End to end

private func md5(_ d: Data) -> String { Insecure.MD5.hash(data: d).map { String(format: "%02x", $0) }.joined() }

/// Runs one direct-connection check and prints every step
func runDirectCheck(_ label: String, _ input: DirectCheckInput) async -> (HostCheckReport, [CheckStep: StepState], HostChecker) {
    let states = Box<[CheckStep: StepState]>([:])
    let q = DispatchQueue(label: "check")
    let ch = HostChecker(queue: q) { step, st in states.mutate { $0[step] = st } }
    let t0 = Date()
    let r = await ch.runDirect(input)
    q.sync {}
    let st = states.get()
    log("[\(label)] \(f0(ms(t0))) ms，\(r.canConnect ? "能连" : "停在 \(r.stoppedAt?.tag ?? "?")")")
    for s in CheckStep.steps(for: .tailscale) { log("[\(label)]   \(s.tag) \(describe(st[s] ?? .pending))") }
    return (r, st, ch)
}

/// Prints only the prefix and length of a token
func shown(_ token: String?) -> String { token.map { "\($0.prefix(4))…（\($0.count) 字符）" } ?? "nil" }

/// Round prefix of a test session name: "islet8-d1" → "islet8-". Only names that start with "islet", digits and "-" qualify
func testPrefix(_ name: String) -> String? {
    guard let r = name.range(of: #"^islet[0-9]+-"#, options: .regularExpression), name.count > name[r].count else { return nil }
    return String(name[r])
}

/// Time stamp of this probe round (fixed on first use, at the start of cmdStep5b), used in evidence file names
/// so rounds do not overwrite each other
let roundStamp: () -> String = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyyMMdd-HHmmss"
    let s = f.string(from: Date())
    return { s }
}()

/// What path the "direct" target really takes, for log lines and the echo csv. A loopback target on a probe that
/// manages a remote host (--host is not loopback) is a local port forward (e.g. `ssh -L`), not a real direct link;
/// a loopback target with a loopback --host is the service on this machine; anything else is a real direct link
struct DirectRoute {
    let label: String
    let csv: String

    init(target: DirectTarget, host: String) {
        func loopback(_ h: String) -> Bool { h == "localhost" || h == "::1" || h.hasPrefix("127.") }
        switch (loopback(target.host), loopback(host)) {
        case (true, false):
            label = "经本机转发口 \(target.display)，不是真实直连"
            csv = "direct-via-local-forward"
        case (true, true):
            label = "本机的服务 \(target.display)"
            csv = "direct-local"
        default:
            label = "直连 \(target.display)"
            csv = "direct"
        }
    }
}

/// `islet-probe step5b --host ADDRESS --user USER --key KEY_PATH --fp FINGERPRINT --direct 127.0.0.1:47811 --hostd /tmp/islet7-hostd/islet-hostd
///  --hostd-state /tmp/islet7-hostd/state --name islet7-d1 --cwd /tmp/islet7-d1 [--also islet7-mode] [--ts-addr HOST_TAILSCALE_ADDRESS]`
/// Host, user, private key and hc path all come from arguments or environment variables (`Opts` in main.swift); no real machine is in the code
func cmdStep5b(_ o: Opts) async throws {
    guard let (dh, dp) = ListenPolicy.parse(o.direct) else {
        check("s5b.args", false, "--direct 要写成 地址:端口")
        return
    }
    // Test sessions carry a round prefix such as "islet8-" so they are easy to tell apart and clean up;
    // the working directory must sit under /tmp with the same prefix
    guard let prefix = testPrefix(o.name), o.cwd.hasPrefix("/tmp/" + prefix), !o.hostd.isEmpty, !o.hostdState.isEmpty else {
        check("s5b.guard", false, "名字要以 isletN- 开头（比如 islet8-）、目录在 /tmp/ 下同一个前缀，要给 --hostd 和 --hostd-state")
        return
    }
    _ = roundStamp()
    let target = DirectTarget(host: dh, port: dp)
    let route = DirectRoute(target: target, host: o.host)
    let device = prefix + "probe"

    // Host-side commands: run over SSH (only to make pairing codes, list devices, revoke, check listen addresses)
    let admin = try makeTransport(o)
    try await admin.connect()
    func hostd(_ args: String) async throws -> CommandResult {
        try await admin.run("\(ShellQuote.single(o.hostd)) \(args) --state \(ShellQuote.single(o.hostdState))", timeout: 20)
    }
    func newCode(ttl: Int? = nil) async throws -> String {
        let r = try await hostd("pair --json\(ttl.map { " --ttl \($0)" } ?? "")")
        guard let j = try? JSONValue.parse(Data(r.out.utf8)), let c = j["code"].string else {
            throw TransportError.serviceFailed("pair --json 输出看不懂：\(r.out.prefix(200)) \(r.err.prefix(200))")
        }
        return c
    }
    func devices() async throws -> [JSONValue] {
        let r = try await hostd("devices --json")
        return (try? JSONValue.parse(Data(r.out.utf8)))?.array ?? []
    }
    log("s5b: 管理用的 SSH 连上了，islet-hostd \(o.hostd)，数据目录 \(o.hostdState)，直连 \(target.display)")
    _ = try? await hostd("revoke all")

    // 1. Listen addresses (check only, no bind); serve must refuse to start on 0.0.0.0 or a non-Tailscale address
    var specs: [(String, Bool)] = [("0.0.0.0:47811", false), ("[::]:47811", false), ("192.168.1.5:47811", false),
                                   ("100.100.100.100:47811", false), ("127.0.0.2:47811", false), ("mini.local:47811", false),
                                   ("127.0.0.1:47811", true), ("[::1]:47811", true)]
    // The host's own Tailscale address should be allowed: given by --ts-addr, or --host if it's in Tailscale's ranges; otherwise skip this check.
    // tailscaleAddresses decides "is it in one of Tailscale's two ranges" (given a fake table with a single utun interface)
    let ts = o.tsAddr.isEmpty ? o.host : o.tsAddr
    if !ListenPolicy.tailscaleAddresses([.init(name: "utun0", address: ts)]).isEmpty {
        specs.append((ts.contains(":") ? "[\(ts)]:47811" : "\(ts):47811", true))
    } else {
        log("s5b: 没给 --ts-addr，--host 也不是 Tailscale 地址：不查「主机自己的 Tailscale 地址能听」这一项")
    }
    for (spec, want) in specs {
        let r = try await hostd("check-listen \(ShellQuote.single(spec))")
        let line = r.out.split(separator: "\n").first.map(String.init) ?? r.err
        check("s5b.check-listen \(spec)", (r.code == 0) == want, "退出码 \(r.code.map(String.init) ?? "?")：\(line)")
    }
    for bad in ["0.0.0.0:47812", "192.168.1.5:47812"] {
        // In case it does start, kill it after 2 seconds so no background process is left
        let sh = "\(ShellQuote.single(o.hostd)) serve --listen \(bad) --state \(ShellQuote.single(o.hostdState + "-bad")) & p=$!; sleep 2; if kill -0 $p 2>/dev/null; then kill $p; echo STILL-RUNNING; fi; wait $p; echo code=$?"
        let r = try await admin.run("/bin/sh -c \(ShellQuote.single(sh))", timeout: 20)
        check("s5b.serve-refuses \(bad)", !r.out.contains("STILL-RUNNING") && !r.out.contains("code=0"),
              "\(r.out.trimmingCharacters(in: .whitespacesAndNewlines))｜\(r.err.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))")
    }
    _ = try? await admin.run("/bin/rm -rf \(ShellQuote.single(o.hostdState + "-bad"))")

    // 2. Reachable: read the banner
    let reach = try await DirectReach.probe(target)
    check("s5b.reach", reach.version == HostdWire.hostdVersion, "islet-hostd \(reach.version)，\(f0(reach.connectMs)) ms（\(route.label)）")

    // 3. Pairing code: 4 wrong tries each report how many are left, the 5th kills the code, and then even the right code is rejected
    let code1 = try await newCode()
    let wrongCode = String(code1.prefix(5)) + (code1.last == "0" ? "1" : "0")
    var lefts: [Int?] = []
    var last: TransportError?
    // A try that never reached the host (stuck connection, banner timeout) isn't a wrong try: the host never saw the code. Retry, at most 3 times
    for i in 0 ..< 5 {
        for attempt in 1 ... 3 {
            do {
                _ = try await DirectPair.pair(target, code: wrongCode, deviceName: device)
                lefts.append(-99)
                break
            } catch let e as TransportError {
                if case let .pairRejected(c, _, left) = e {
                    last = e
                    lefts.append(c == "wrong-code" ? left : (c == "code-dead" ? 0 : -1))
                    break
                }
                log("s5b: 第 \(i + 1) 次输错的码没送到主机（\(e)），第 \(attempt) 回，重试")
                if attempt == 3 { last = e }
            }
        }
    }
    var deadOK = false
    if case let .pairRejected(c, _, _)? = last { deadOK = c == "code-dead" }
    check("s5b.code-wrong-then-dead", lefts.map { $0 ?? -2 } == [4, 3, 2, 1, 0] && deadOK, "还剩 \(lefts)，最后 \(String(describing: last))")
    do {
        _ = try await DirectPair.pair(target, code: code1, deviceName: device)
        check("s5b.code-dead-stays-dead", false, "作废的码居然配上了")
    } catch let TransportError.pairRejected(c, m, _) {
        check("s5b.code-dead-stays-dead", c == "no-code", "\(c) \(m)")
    }

    // 4. Expiry: a code valid for 2 seconds, after waiting 3
    let code2 = try await newCode(ttl: 2)
    await sleepS(3)
    do {
        _ = try await DirectPair.pair(target, code: code2, deviceName: device)
        check("s5b.code-expired", false, "过期的码居然配上了")
    } catch let TransportError.pairRejected(c, m, _) {
        check("s5b.code-expired", c == "expired", "\(c) \(m)")
    }

    // 5. Pairing works: the code can be used only once; the device list has this device and stores a hash
    let code3 = try await newCode()
    let p1 = try await DirectPair.pair(target, code: code3, deviceName: device)
    check("s5b.pair", p1.token.hasPrefix("ih1_") && p1.token.count > 40 && p1.host?.hc != nil,
          "令牌 \(shown(p1.token))，设备 \(p1.deviceID)，主机 \(p1.host.map { "\($0.user)@\($0.os)/\($0.arch) hc=\($0.hc ?? "-")" } ?? "?")")
    do {
        _ = try await DirectPair.pair(target, code: code3, deviceName: device)
        check("s5b.code-single-use", false, "同一个码配上了两次")
    } catch let TransportError.pairRejected(c, _, _) {
        check("s5b.code-single-use", c == "no-code", c)
    }
    let devs = try await devices()
    check("s5b.devices", devs.contains { $0["id"].string == p1.deviceID && $0["name"].string == device } && !"\(devs)".contains(p1.token),
          "\(devs.map { "\($0["id"].string ?? "?") \($0["name"].string ?? "?")" })")
    let perm = try await admin.run("/usr/bin/stat -f '%Lp %N' \(ShellQuote.single(o.hostdState)) \(ShellQuote.single(o.hostdState + "/devices.json"))")
    let grepTok = try await admin.run("/usr/bin/grep -F -c -e \(ShellQuote.single(String(p1.token.dropFirst(4).prefix(16)))) \(ShellQuote.single(o.hostdState + "/devices.json")) || true")
    // Control: the same command must find the device ID, which proves grep really read the file (0 hits isn't because the command failed)
    let grepID = try await admin.run("/usr/bin/grep -F -c -e \(ShellQuote.single(p1.deviceID)) \(ShellQuote.single(o.hostdState + "/devices.json")) || true")
    let nTok = grepTok.out.trimmingCharacters(in: .whitespacesAndNewlines), nID = grepID.out.trimmingCharacters(in: .whitespacesAndNewlines)
    check("s5b.store-perms", perm.out.contains("700 ") && perm.out.contains("600 ") && nTok == "0" && (Int(nID) ?? 0) >= 1,
          "\(perm.out.replacingOccurrences(of: "\n", with: " | "))；令牌原文在 devices.json 里出现 \(nTok) 次（对照：设备号出现 \(nID) 次）")

    // 6. The four-step check: good token, bad token, nobody on the port, SSH on the port, closed right after connecting (nobody behind the forward)
    let (r1, st1, ch1) = await runDirectCheck("令牌", DirectCheckInput(name: "mac mini", target: target, token: p1.token, deviceName: device))
    check("s5b.check-ok", r1.canConnect && isOK(st1, .reach) && isOK(st1, .pair) && r1.service != nil && r1.claude?.path != nil,
          "herdr-core \(r1.service?.version ?? "?") claude \(r1.claude?.version ?? "?") 登录 \(String(describing: r1.claude?.loggedIn))")
    ch1.close()
    let (_, st2, ch2) = await runDirectCheck("错令牌", DirectCheckInput(name: "mac mini", target: target, token: "ih1_" + String(repeating: "A", count: 43), deviceName: device))
    check("s5b.check-bad-token", failedKind(st2, .pair)?.kind == .tokenRejected, failedKind(st2, .pair)?.title ?? "?")
    ch2.close()
    let closedPort = DirectTarget(host: "127.0.0.1", port: o.testPort)
    let (_, st3, ch3) = await runDirectCheck("没人听", DirectCheckInput(name: "mac mini", target: closedPort, token: p1.token, deviceName: device))
    check("s5b.check-refused", failedKind(st3, .reach)?.kind == .refused && failedKind(st3, .reach)?.fix.contains("安装命令") == true,
          failedKind(st3, .reach)?.fix ?? "?")
    ch3.close()
    for (mode, want) in [("ssh", HostProblem.Kind.notIslet), ("close", .hostdSilent), ("http", .notIslet)] {
        let srv = TestSSHD(port: o.testPort, mode: mode, password: "")
        try srv.start()
        let (_, st, ch) = await runDirectCheck("本机 \(mode)", DirectCheckInput(name: "mac mini", target: closedPort, token: p1.token, deviceName: device))
        check("s5b.check-\(mode)", failedKind(st, .reach)?.kind == want, failedKind(st, .reach).map { "\($0.kind.rawValue)｜\($0.title)｜\($0.fix)" } ?? "?")
        ch.close()
        srv.stop()
    }

    // 7. Connected: the ping connection + three hc connect open at once (as when a split view has several sessions attached)
    let tr = DirectTransport(target: target, token: p1.token)
    let lost = Box<TransportError?>(nil)
    tr.setOnLost { lost.set($0) }
    var t0 = Date()
    try await tr.connect()
    check("s5b.connect", tr.deviceID == p1.deviceID && tr.hostInfo?.hc != nil, "\(f0(ms(t0))) ms，设备 \(tr.deviceID ?? "?")")
    t0 = Date()
    let clients = try await withThrowingTaskGroup(of: HCClient.self) { g -> [HCClient] in
        for _ in 0 ..< 3 {
            g.addTask {
                let c = HCClient(stream: try await tr.openServiceStream())
                _ = try await c.start()
                return c
            }
        }
        var out: [HCClient] = []
        for try await c in g { out.append(c) }
        return out
    }
    let lists = try await withThrowingTaskGroup(of: Int.self) { g -> [Int] in
        for c in clients { g.addTask { try await c.list().count } }
        var out: [Int] = []
        for try await n in g { out.append(n) }
        return out
    }
    check("s5b.three-streams", clients.count == 3 && lists.count == 3 && Set(lists).count == 1, "三条各列出 \(lists) 个终端，\(f0(ms(t0))) ms")
    let c = clients[0]

    // 8. Create a terminal running cat (not Claude, uses no quota); two streams attach to it and to the --also one at the same time
    _ = try await c.exec(["/bin/mkdir", "-p", o.cwd])
    let term = try await c.run(name: o.name, cwd: o.cwd, argv: ["/bin/cat"], cols: 100, rows: 30)
    log("s5b: 建了终端 \(term.address)（\(o.name)）")
    func cleanup() async {
        try? await c.kill(term.address)
        await sleepS(0.5)
        try? await c.rm(term.address)
        _ = try? await c.exec(["/bin/rm", "-rf", o.cwd])
        log("s5b: 结束并移除 \(term.address)，删了 \(o.cwd)")
    }
    do {
        let streamA = StreamLog(path: "\(o.logDir)/s5b-attach-direct-\(roundStamp()).bin")
        let attA = try await clients[1].attach(term.address, cols: 100, rows: 30)
        attA.setHandlers(onOutput: { d, fp in streamA.append(d, firstPaint: fp) }, onEnd: { _ in })
        var alsoOK = true
        let alsoBytes = Box<Int>(0)
        if !o.also.isEmpty, let other = try await c.list().first(where: { $0.name == o.also && $0.isLive }) {
            let attB = try await clients[2].attach(other.address, cols: 100, rows: 30, observe: true)
            attB.setHandlers(onOutput: { d, _ in alsoBytes.mutate { $0 += d.count } }, onEnd: { _ in })
            alsoOK = await waitUntil(5) { alsoBytes.get() > 0 }
            log("s5b: 同时 observe \(o.also)（\(other.address)），第一帧 \(alsoBytes.get()) 字节")
        }
        let mainOK = await waitUntil(5) { streamA.count > 0 }
        check("s5b.two-attached", mainOK && alsoOK, "cat 终端 \(streamA.count) 字节，另一个 \(o.also.isEmpty ? "没给" : "\(alsoBytes.get()) 字节")")

        // 9. Send-to-echo, 5 times per route. Both routes measure it the way the App does
        //    (RealBackend attaches and sends on the same hc connection): one connection attaches the cat
        //    terminal, the same connection sends, and the time is taken when the text shows up in that
        //    attachment's output. Only one attachment is on the terminal at a time.
        let stamp = roundStamp()
        func echo(_ client: HCClient, _ stream: StreamLog, tag: String) async throws -> [Double] {
            var out: [Double] = []
            for i in 0 ..< 5 {
                let text = "\(prefix.dropLast())\(tag)\(i)x"
                let t = Date()
                _ = try await client.send(term.address, text: text, timeout: 15)
                let at = await waitUntil(5) { stream.firstAppearance(of: Data(text.utf8), after: t) != nil }
                if at, let a = stream.firstAppearance(of: Data(text.utf8), after: t) { out.append(a.timeIntervalSince(t) * 1000) }
                await sleepS(0.3)
            }
            return out
        }
        let directMs = try await echo(clients[1], streamA, tag: "direct")
        log("MEASURE 直连（\(route.label)，同一条 hc 连接上 attach 和发送）发送到回显 \(directMs.map(f0)) ms")
        check("s5b.echo-direct", directMs.count == 5, "\(directMs.map(f0))")
        attA.detach()

        // Same terminal over SSH, again attach and send on one hc connection
        let sshConn = try await connectDirect(o)
        let streamS = StreamLog(path: "\(o.logDir)/s5b-attach-ssh-\(stamp).bin")
        let attS = try await sshConn.client.attach(term.address, cols: 100, rows: 30)
        attS.setHandlers(onOutput: { d, fp in streamS.append(d, firstPaint: fp) }, onEnd: { _ in })
        _ = await waitUntil(5) { streamS.count > 0 }
        let sshMs = try await echo(sshConn.client, streamS, tag: "ssh")
        log("MEASURE SSH（\(o.host)，同一条 hc 连接上 attach 和发送）发送到回显 \(sshMs.map(f0)) ms")
        check("s5b.echo-ssh", sshMs.count == 5, "\(sshMs.map(f0))")
        // One file per round (the stamp is the round's start time), so a later round does not overwrite an earlier one
        let csvPath = "\(o.logDir)/s5b-echo-\(stamp).csv"
        let csv = "path,ms\n" + directMs.map { "\(route.csv),\(f0($0))" }.joined(separator: "\n") + "\n" + sshMs.map { "ssh,\(f0($0))" }.joined(separator: "\n") + "\n"
        try? csv.write(toFile: csvPath, atomically: true, encoding: .utf8)
        log("s5b: 回显耗时写在 \(csvPath)")
        attS.detach()
        sshConn.close()

        // 10. Upload, fetch back, write temp files (all over the direct hc connect).
        //     During the transfer, check every 0.2 seconds how long the ping connection itself got no bytes: on a narrow link the pong waits behind
        //     the file data. The transport counts as alive while any connection gets bytes (DirectRxClock), so it must not drop here
        let gapWorst = Box<Double>(0)
        let sampling = Box<Bool>(true)
        let sampler = Task {
            while sampling.get() {
                let g = tr.millisecondsSinceLastByte
                if g > gapWorst.get() { gapWorst.set(g) }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        var data = Data(count: 300_000)
        data.withUnsafeMutableBytes { p in for i in 0 ..< p.count { p[i] = UInt8.random(in: 0 ... 255) } }
        t0 = Date()
        let path = try await c.putFile(terminal: term.address, name: prefix + "up.bin", data: data) { _ in }
        let upMs = ms(t0)
        let sum = try await c.exec(["/sbin/md5", "-q", path])
        check("s5b.upload", sum.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines) == md5(data),
              String(format: "300000 字节 %.0f ms → %@", upMs, path))
        let info = try await RemoteFiles.stat(c, path: path, cwd: nil)
        t0 = Date()
        let back = try await RemoteFiles.read(c, path: path, size: info.size) { _ in }
        check("s5b.fetch", md5(back) == md5(data), String(format: "%d 字节 %.0f ms", back.count, ms(t0)))
        sampling.set(false)
        _ = await sampler.value
        check("s5b.transfer-alive", lost.get() == nil,
              "传文件期间心跳连接自己最久 \(f0(gapWorst.get())) ms 没收到字节，传输\(lost.get() == nil ? "没断" : "断了：\(String(describing: lost.get()))")")
        await RemoteFiles.remove(c, path: path)

        // 11. machine.exec
        let ex = try await c.exec(["/bin/sh", "-c", "echo islet7; echo err >&2; exit 4"])
        check("s5b.exec", ex.stdoutText == "islet7\n" && ex.code == 4, "退出码 \(ex.code.map(String.init) ?? "?")")

        // 12. Clipboard: save the host's current text, write a test text, read it back, then restore the original (if it wasn't plain text: read only)
        let orig = try await MiniClipboard.pull(c)
        if let p = orig.imagePath { await RemoteFiles.remove(c, path: p) }
        if let text = orig.text, orig.imagePath == nil, orig.files.isEmpty, orig.skip == nil {
            let probe = "islet7 直连剪贴板 \(UUID().uuidString.prefix(6))"
            _ = try await MiniClipboard.pushText(c, probe)
            let mid = try await MiniClipboard.pull(c)
            _ = try await MiniClipboard.pushText(c, text)
            let after = try await MiniClipboard.pull(c)
            check("s5b.clipboard", mid.text == probe && after.text == text,
                  "写入读回 \(mid.text == probe)，还原 \(after.text == text)（原来 \(text.utf8.count) 字节，内容不记）")
        } else {
            check("s5b.clipboard", orig.changeCount >= 0, "mini 剪贴板现在不是纯文字（\(orig.types.prefix(3))），只读不写")
        }

        // 13. Stats helper over the direct connection (exec stream)
        let hc = tr.hostInfo?.hc ?? o.hc
        let stats = try await HostStats.start(on: tr, claudePath: o.claude, hcPath: hc)
        let pids = try await c.list().filter { $0.isLive && ($0.name ?? "").hasPrefix(prefix) }.compactMap(\.pid)
        let items = try await stats.stat(pids: pids)
        check("s5b.stats", items.count == pids.count, "\(pids.count) 个 \(prefix) 会话，读到 \(items.count) 条")
        stats.close()

        // 14. Ping: over 6 seconds, the last byte received is never more than 3 seconds old
        var worst = 0.0
        for _ in 0 ..< 12 {
            await sleepS(0.5)
            worst = max(worst, tr.millisecondsSinceLastByte)
        }
        check("s5b.heartbeat", worst < 3000 && lost.get() == nil, "6 秒里最久 \(f0(worst)) ms 没收到字节")
    } catch {
        check("s5b.session", false, "出错：\(error)")
    }
    await cleanup()
    for x in clients { x.close() }

    // 15. Reconnect after a drop (simulated in the program, the network isn't touched): HostLink + direct connection
    let states = Box<[HostLink.State]>([])
    var hooks = HostLink.Hooks()
    hooks.onState = { s in states.mutate { $0.append(s) } }
    let link = HostLink(queue: DispatchQueue(label: "link"), makeTransport: { DirectTransport(target: target, token: p1.token) }, hooks: hooks)
    link.backoff = [1]
    link.start()
    let up1 = await waitUntil(15) { states.get().contains(.online) }
    t0 = Date()
    link.simulateLoss("探针模拟断线")
    let down = await waitUntil(5) { states.get().contains { isOffline($0) } }
    let up2 = await waitUntil(15) { states.get().filter(isOnline).count >= 2 }
    check("s5b.reconnect", up1 && down && up2, "模拟断线到重新连上 \(f0(ms(t0))) ms，状态 \(states.get().count) 次")
    link.stop()

    // 16. Revoke: the open ping connection and hc stream are kicked in about 2 s; the token is rejected, the check stops at PAIR; then pair with a new code
    let live = HCClient(stream: try await tr.openServiceStream())
    _ = try await live.start()
    t0 = Date()
    let rv = try await hostd("revoke \(p1.deviceID)")
    log("s5b: \(rv.out.trimmingCharacters(in: .whitespacesAndNewlines))")
    let kicked = await waitUntil(8) { lost.get() != nil }
    let streamGone = await waitUntil(3) { (try? await live.list()) == nil }
    check("s5b.revoke-kicks", kicked && streamGone, "\(f0(ms(t0))) ms 后心跳连接断（\(String(describing: lost.get()))），hc 流也断了 \(streamGone)")
    live.close()
    tr.close()
    do {
        try await DirectTransport(target: target, token: p1.token).connect()
        check("s5b.revoked-token", false, "吊销的令牌还能连")
    } catch let e as TransportError {
        var rejected = false
        if case .tokenRejected = e { rejected = true }
        check("s5b.revoked-token", rejected, "\(e)")
    }
    let (_, st4, ch4) = await runDirectCheck("吊销后", DirectCheckInput(name: "mac mini", target: target, token: p1.token, deviceName: device))
    check("s5b.check-revoked", failedKind(st4, .pair)?.kind == .tokenRejected, failedKind(st4, .pair)?.title ?? "?")
    ch4.close()
    let code4 = try await newCode()
    let (r5, st5, ch5) = await runDirectCheck("重新配对", DirectCheckInput(name: "mac mini", target: target, token: p1.token, code: code4, deviceName: device))
    let token2 = ch5.pairedToken
    check("s5b.repair", r5.canConnect && r5.pairedNow && isOK(st5, .pair) && token2 != nil && token2 != p1.token, "新令牌 \(shown(token2))，设备 \(r5.deviceID ?? "?")")
    ch5.close()

    // 17. Revoke itself with its token (what islet does when a host is deleted)
    if let t2 = token2 {
        try await DirectPair.unpair(target, token: t2)
        let left = try await devices()
        check("s5b.unpair", !left.contains { $0["id"].string == r5.deviceID }, "剩 \(left.count) 台")
    }
    admin.close()
}
