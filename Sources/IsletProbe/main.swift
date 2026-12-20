// islet-probe：不开界面的测试程序。用 IsletKit 从本机连主机，做各步的自动化验证。
// 私钥只按路径读成字节、在内存里解析；不打印、不复制、不上传。
//
// 用法：islet-probe <命令> --host H --user U --key 私钥路径 [--port 22] [--fp SHA256:…] [--hc /abs/hc]
//   selftest              不连网的单元自测（草稿计数、屏幕输入行、去抖、提醒去重、帧编码）
//   list                  连上、列终端
//   badfp                 用错的指纹连，应在发送凭据前断开
//   e2e [--name N] [--cwd D] [--claude 路径] [--keep]
//                         建测试会话、attach、状态、发送、草稿、改尺寸、测延迟
//   reconnect [--name N]  经本地转发器连：冻结转发看判死和重连、重连后回放和不重复提醒
//   cleanup --name N      结束并删除测试会话（名字必须以 islet- 开头）
//   stats [--usage] [--watch 秒]
//                         起主机上的读数助手，读每个会话的模型、思考强度、上下文、最近一行（第 2 步）
//   attachmodes           建一个 shell 测试终端，测 observe / 可写 / resumed 三种 attach 对远端尺寸的影响
//   step3 [--dir D]...    只读：新建会话用的读数（最近用过的目录、路径补全、模型清单、某目录下以前的对话），第 3 步
//   step5 [--test-port P] [--no-answer]   添加主机的五步检查：成功、各种失败、跳板机、开发开关、演练、装密钥到临时目录（第 5 步）
//   step5pw [--test-port P]                本机测试服务器上走密码登录、装 islet 密钥、用新钥匙登录
//   testsshd --port P [--mode ssh|pubonly|silent|http|close] [--seconds N]   起本机测试服务器给界面测试用（密码读 ISLET6_TEST_PASSWORD）
//   step5b --direct 地址:端口 --hostd 路径 --hostd-state 目录 [--name islet7-…] [--cwd /tmp/islet7-…] [--test-port P]
//                         Tailscale 直连的端到端（第 5 步后一半）：主机那边的命令经 SSH 跑，islet 这边走直连
import Foundation
import IsletKit
import NIOCore
import NIOPosix

setvbuf(stdout, nil, _IOLBF, 0)
// The self-tests compare against the reviewed Chinese text, so the probe pins the UI language to Simplified Chinese (DESIGN.md §23)
Localization.shared.set(.simplifiedChinese)

// MARK: - 参数和输出

struct Opts {
    var cmd = ""
    var host = ""
    var port = 22
    var user = ""
    var key = ""
    var fp: String?
    /// 主机上 hc、claude 的路径：--hc / --claude，或环境变量 ISLET_PROBE_HC / ISLET_PROBE_CLAUDE；
    /// 都没给时按 --user 推成 /Users/<用户>/.local/bin/…（和 App 里 HostConfig 的默认一样）
    var hc = ""
    var name = "islet-s1"
    var cwd = "/tmp/islet-s1-work"
    var claude = ""
    var keep = false
    var logDir = "logs/probe"
    /// stats：再跑一次 `claude -p /usage`（E13 最多 3 次，别在循环里用）
    var usageOnce = false
    /// stats：只对这些名字前缀的会话打印最近一行的原文（别人的会话只打印模型和用量）
    var showTextPrefix = "islet2-"
    var watch = 0.0
    /// step3：列这些目录下以前的对话（可以给多次）
    var step3Dirs: [String] = []
    /// 第 5 步：本机测试服务器
    var mode = "ssh"
    var seconds = 0.0
    var testPort = 22460
    var noAnswer = false
    /// 第 5 步后一半：islet-hostd 的地址（本机经 SSH 端口转发过去的那个）、它在主机上的路径和数据目录
    var direct = "127.0.0.1:47811"
    var hostd = ""
    var hostdState = ""
    /// 同时挂着的另一个会话（只 observe，不改尺寸）
    var also = ""
    /// step5b：主机自己的 Tailscale 地址（查「这个地址能听」，只查不 bind）；不给时用 --host
    var tsAddr = ""
}

func usage() -> Never {
    print("usage: islet-probe selftest|list|badfp|e2e|reconnect|cleanup|stats|attachmodes --host H --user U --key PATH [--port P] [--fp FP] [--hc PATH，默认 /Users/U/.local/bin/hc 或 $ISLET_PROBE_HC] [--name N] [--cwd D] [--claude PATH，默认同上或 $ISLET_PROBE_CLAUDE] [--keep] [--log-dir D]")
    exit(64)
}

func parseOpts() -> Opts {
    var o = Opts()
    var a = Array(CommandLine.arguments.dropFirst())
    guard !a.isEmpty else { usage() }
    o.cmd = a.removeFirst()
    while !a.isEmpty {
        let k = a.removeFirst()
        func v() -> String {
            if a.isEmpty { usage() }
            return a.removeFirst()
        }
        switch k {
        case "--host": o.host = v()
        case "--port": o.port = Int(v()) ?? 22
        case "--user": o.user = v()
        case "--key": o.key = (v() as NSString).expandingTildeInPath
        case "--fp": o.fp = v()
        case "--hc": o.hc = v()
        case "--name": o.name = v()
        case "--cwd": o.cwd = v()
        case "--claude": o.claude = v()
        case "--keep": o.keep = true
        case "--log-dir": o.logDir = v()
        case "--usage": o.usageOnce = true
        case "--watch": o.watch = Double(v()) ?? 0
        case "--dir": o.step3Dirs.append(v())
        case "--mode": o.mode = v()
        case "--seconds": o.seconds = Double(v()) ?? 0
        case "--test-port": o.testPort = Int(v()) ?? 22460
        case "--no-answer": o.noAnswer = true
        case "--direct": o.direct = v()
        case "--hostd": o.hostd = v()
        case "--hostd-state": o.hostdState = v()
        case "--also": o.also = v()
        case "--ts-addr": o.tsAddr = v()
        default: usage()
        }
    }
    let env = ProcessInfo.processInfo.environment
    if o.hc.isEmpty { o.hc = env["ISLET_PROBE_HC"] ?? (o.user.isEmpty ? "" : "/Users/\(o.user)/.local/bin/hc") }
    if o.claude.isEmpty { o.claude = env["ISLET_PROBE_CLAUDE"] ?? (o.user.isEmpty ? "" : "/Users/\(o.user)/.local/bin/claude") }
    return o
}

let clock: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss.SSS"
    return f
}()

func log(_ s: String) { print("\(clock.string(from: Date())) \(s)") }

final class Results: @unchecked Sendable {
    private let lock = NSLock()
    private var _pass = 0
    private var _failed: [String] = []
    func check(_ name: String, _ ok: Bool, _ detail: String) {
        lock.withLock {
            if ok { _pass += 1 } else { _failed.append(name) }
        }
        log("CHECK \(name): \(ok ? "PASS" : "FAIL") \(detail)")
    }

    var pass: Int { lock.withLock { _pass } }
    var failed: [String] { lock.withLock { _failed } }
}

let results = Results()
func check(_ name: String, _ ok: Bool, _ detail: String = "") { results.check(name, ok, detail) }
func ms(_ since: Date) -> Double { Date().timeIntervalSince(since) * 1000 }
func f0(_ d: Double) -> String { String(format: "%.0f", d) }
func sleepS(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(max(0, s) * 1e9)) }

func waitUntil(_ timeout: Double, _ step: Double = 0.05, _ cond: () async -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
        if await cond() { return true }
        await sleepS(step)
    }
    return await cond()
}

func keyBytes(_ o: Opts) throws -> Data {
    guard !o.key.isEmpty else { throw TransportError.authFailed("没给 --key") }
    // 只读字节；内容不打印、不落盘
    return try Data(contentsOf: URL(fileURLWithPath: o.key))
}

func makeTransport(_ o: Opts) throws -> SSHTransport {
    let pin = o.fp.map { HostKeyPolicy.pinned($0) } ?? .trustOnFirstUse
    return try SSHTransport(target: SSHTarget(host: o.host, port: o.port, user: o.user),
                            privateKeyBytes: try keyBytes(o), hostKey: pin, serviceCommand: "\(o.hc) connect")
}

struct Conn {
    let transport: SSHTransport
    let client: HCClient
    func close() {
        client.close()
        transport.close()
    }
}

func connectDirect(_ o: Opts) async throws -> Conn {
    let t0 = Date()
    let tr = try makeTransport(o)
    try await tr.connect()
    log("ssh: 登录完成 \(f0(ms(t0))) ms，主机钥 \(tr.seenAlgorithm ?? "?") \(tr.seenFingerprint ?? "?")")
    let t1 = Date()
    let s = try await tr.openServiceStream()
    log("ssh: exec \(o.hc) connect 被接受 \(f0(ms(t1))) ms")
    let c = HCClient(stream: s)
    let t2 = Date()
    let h = try await c.start()
    log("hc: hello \(f0(ms(t2))) ms，回复 \(h.compactString)")
    return Conn(transport: tr, client: c)
}

// MARK: - 线程安全的小记录器

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    func get() -> T { lock.withLock { v } }
    func set(_ n: T) { lock.withLock { v = n } }
    func mutate(_ f: (inout T) -> Void) { lock.withLock { f(&v) } }
}

struct Stamped<T> {
    let at: Date
    let value: T
}

/// attach 字节记录：带时间戳，能查「某段字节第一次出现的时刻」
final class StreamLog: @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [(Date, Data, Bool)] = []
    private var total = 0
    private let file: FileHandle?
    private let index: FileHandle?

    /// 和 App 一样把字节喂给屏幕模型：看草稿要区分暗色的占位提示，只看 `hc read` 的纯文字分不出来
    private let model: ScreenModel

    init(path: String, cols: Int = 100, rows: Int = 30) {
        model = ScreenModel(cols: cols, rows: rows)
        FileManager.default.createFile(atPath: path, contents: nil)
        FileManager.default.createFile(atPath: path + ".idx", contents: nil)
        file = FileHandle(forWritingAtPath: path)
        index = FileHandle(forWritingAtPath: path + ".idx")
    }

    func append(_ d: Data, firstPaint: Bool) {
        lock.withLock {
            let now = Date()
            chunks.append((now, d, firstPaint))
            // .idx 每行：时刻(秒) 偏移 长度 是否第一帧
            index?.write(Data(String(format: "%.3f %d %d %d\n", now.timeIntervalSince1970, total, d.count, firstPaint ? 1 : 0).utf8))
            total += d.count
            file?.write(d)
            model.feed(d)
        }
    }

    /// 发 RESIZE 的同时调用，和 App 里 TerminalBox 的做法一致
    func resizeModel(cols: Int, rows: Int) { lock.withLock { model.resize(cols: cols, rows: rows) } }
    var draft: String? { lock.withLock { ClaudeScreen.inputDraft(model) } }
    var screenText: String { lock.withLock { model.text() } }

    var count: Int { lock.withLock { total } }
    var firstPaintBytes: Int { lock.withLock { chunks.filter(\.2).map(\.1.count).reduce(0, +) } }
    var chunkCount: Int { lock.withLock { chunks.count } }

    /// `after` 之后收到的字节里，`needle` 第一次完整出现时那一块的到达时刻
    func firstAppearance(of needle: Data, after: Date) -> Date? {
        lock.withLock {
            var acc = Data()
            for (t, d, _) in chunks where t >= after {
                acc.append(d)
                if acc.range(of: needle) != nil { return t }
            }
            return nil
        }
    }

    /// `after` 之后第一块到达的时刻
    func firstChunk(after: Date) -> Date? { lock.withLock { chunks.first { $0.0 > after }?.0 } }
}

final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Stamped<HCEvent>] = []
    private let file: FileHandle?

    /// 和 App 一样把字节喂给屏幕模型：看草稿要区分暗色的占位提示，只看 `hc read` 的纯文字分不出来
    private let model: ScreenModel

    init(path: String, cols: Int = 100, rows: Int = 30) {
        model = ScreenModel(cols: cols, rows: rows)
        FileManager.default.createFile(atPath: path, contents: nil)
        file = FileHandle(forWritingAtPath: path)
    }

    func add(_ e: HCEvent) {
        lock.withLock {
            let now = Date()
            items.append(Stamped(at: now, value: e))
            var line = String(format: "%.3f ", now.timeIntervalSince1970)
            switch e {
            case let .terminal(type, a, data, seq): line += "event \(seq) \(a) \(type) \(data.compactString)"
            case let .heartbeat(seq): line += "heartbeat \(seq)"
            case let .missed(s): line += "missed seq=\(s.seq)"
            case .channelClosed: line += "channel-closed"
            case let .other(m, p): line += "other \(m) \(p.compactString)"
            }
            file?.write(Data((line + "\n").utf8))
        }
    }

    func snapshot() -> [Stamped<HCEvent>] { lock.withLock { items } }

    /// 某终端的状态事件：（到达时刻，状态；nil 表示 hc 报了 null）
    func statuses(_ addr: String, after: Date = .distantPast) -> [(Date, HCStatus?)] {
        snapshot().compactMap { s in
            if s.at > after, case let .terminal(type, a, data, _) = s.value, type == "status", a == addr {
                return (s.at, HCStatus(json: data["status"]))
            }
            return nil
        }
    }

    func sizes(_ addr: String, after: Date) -> [(Int, Int)] {
        snapshot().compactMap { s in
            if s.at > after, case let .terminal(type, a, data, _) = s.value, type == "size", a == addr {
                return (data["cols"].int ?? 0, data["rows"].int ?? 0)
            }
            return nil
        }
    }
}

func describe(_ s: HCStatus?) -> String {
    guard let s else { return "null" }
    return s.state + (s.kind.map { "/" + $0 } ?? "")
}

// MARK: - selftest（不连网）

func selftest() {
    // 草稿计数：照搬 herdr crates/herdr-core/src/input/tests.rs:29-46 的期望值
    func draft(_ chunks: [String]) -> Int {
        var t = DraftTracker()
        for c in chunks { t.consume(Data(c.utf8)) }
        return t.count
    }
    let table: [(String, [String], Int)] = [
        ("tests.rs:29 hey+é", ["hey", "é"], 4),
        ("tests.rs:31 回车", ["hey", "\r"], 0),
        ("tests.rs:31 ctrl+c", ["hey", "\u{3}"], 0),
        ("tests.rs:31 ctrl+u", ["hey", "\u{15}"], 0),
        ("tests.rs:31 CSI-u 回车", ["hey", "\u{1b}[13u"], 0),
        ("tests.rs:31 CSI-u ctrl+c", ["hey", "\u{1b}[99;5u"], 0),
        ("tests.rs:31 CSI-u ctrl+u", ["hey", "\u{1b}[117;5u"], 0),
        ("tests.rs:33 退格", ["hi\u{7f}\u{8}\u{7f}"], 0),
        ("tests.rs:34 CSI-u 打字", ["\u{1b}[97u\u{1b}[98;;98u\u{1b}[127u"], 1),
        ("tests.rs:35 按下/重复/松开", ["\u{1b}[97;1:1u\u{1b}[97;1:2u\u{1b}[97;1:3u"], 2),
        ("tests.rs:36 锁定键修饰", ["\u{1b}[97;129u\u{1b}[97;129:2u\u{7f}"], 1),
        ("tests.rs:37 带锁定的 ctrl+c", ["hey\u{1b}[99;133u"], 0),
        ("tests.rs:38 Esc 后回车", ["hey\u{1b}", "\r"], 0),
        ("tests.rs:39 alt+回车不提交", ["hey\u{1b}\r"], 3),
        ("tests.rs:40 Esc 后粘贴", ["\u{1b}", "\u{1b}[200~a\r\u{1b}[201~"], 2),
        ("tests.rs:41 松开不算", ["hey\u{1b}[13;1:3u\u{1b}[99;5:3u"], 3),
        ("tests.rs:42 方向键等", ["\u{1b}[A\u{1b}OB\u{1b}b\u{1b}[120;3u\u{1b}[13;2u\u{1b}[I\u{1b}[<0;1;1M"], 0),
        ("tests.rs:43 老式鼠标", ["\u{1b}[M !!"], 0),
        ("tests.rs:44 粘贴里的回车", ["\u{1b}[200~a\rb\u{1b}[201~"], 3),
        ("tests.rs:45 粘贴里的 Esc", ["\u{1b}[200~a\u{1b}\u{1b}[201~\r"], 0),
        ("tests.rs:46 被切开的序列", ["\u{1b}[20", "0~ab\u{1b}[20", "1~\u{1b}[13", "u"], 0),
        ("中文", ["这是半句"], 4),
    ]
    var bad: [String] = []
    for (name, chunks, want) in table where draft(chunks) != want {
        bad.append("\(name) 得 \(draft(chunks)) 应为 \(want)")
    }
    check("draft.herdr-table", bad.isEmpty, "\(table.count) 条，不符 \(bad.count) 条 \(bad)")
    // 反向：用错的期望跑同一张表，必须几乎全错（证明这张表真的在比）
    let wrong = table.filter { draft($0.1) == $0.2 + 1 }.count
    check("draft.reverse", wrong == 0, "期望值全部加 1 后仍相符的条数 \(wrong)（应为 0）")

    // 屏幕上的输入行
    let rule = String(repeating: "─", count: 40)
    let s1 = ["⏺ 好", "", rule, "❯ 这是半句", rule, "  ⏸ manual mode on"].joined(separator: "\n")
    check("screen.draft", ClaudeScreen.inputDraft(s1) == "这是半句", "\(ClaudeScreen.inputDraft(s1) ?? "nil")")
    let s2 = ["⏺ 好", "", rule, "❯ ", rule, "  ⏸ manual mode on"].joined(separator: "\n")
    check("screen.empty", ClaudeScreen.inputDraft(s2) == nil, "\(ClaudeScreen.inputDraft(s2) ?? "nil")")
    let s3 = [rule, "❯ 第一行", "  第二行", rule].joined(separator: "\n")
    check("screen.multiline", ClaudeScreen.inputDraft(s3) == "第一行\n第二行", "\(ClaudeScreen.inputDraft(s3) ?? "nil")")
    check("screen.no-box", ClaudeScreen.inputDraft("hello\nworld") == nil)
    // 「允许」的键：信任框是第 1 次 e2e 实测抓到的屏幕（logs/probe/screen-1-blocked.txt），权限框是按 Claude Code 常见样子写的
    let trust = [rule, " Trust this folder?", "", " /private/tmp/islet-s1-work", "", " Files here can run code without asking. Learn more", "",
                 " ❯ No, exit", "   Yes, I trust this folder", "", " enter to confirm · esc to cancel"].joined(separator: "\n")
    check("approve.trust", ClaudeScreen.approveKeys(trust) == ["down", "enter"], "\(ClaudeScreen.approveKeys(trust) ?? [])")
    let perm = [rule, " Bash command", "", "   touch ok.txt", "   Create file", "", " Do you want to proceed?",
                " ❯ 1. Yes", "   2. Yes, and don't ask again for touch commands", "   3. No, and tell Claude what to do differently (esc)"].joined(separator: "\n")
    check("approve.permission-layout", ClaudeScreen.approveKeys(perm) == ["enter"], "\(ClaudeScreen.approveKeys(perm) ?? [])")
    let noYes = [rule, " ❯ Dark mode", "   Light mode"].joined(separator: "\n")
    check("approve.no-yes", ClaudeScreen.approveKeys(noYes) == nil, "没有 Yes 选项时不替用户选")

    // 去抖：blocked → null(200ms) → idle，中间不应出现 unknown；null 持续 1 秒才报 unknown
    let q = DispatchQueue(label: "deb")
    let seen = Box<[String]>([])
    let deb = StatusDebouncer(holdMs: 600, queue: q) { _, p in seen.mutate { $0.append(p.tag) } }
    q.sync { deb.update("t1", .needsApproval("trust this folder")) }
    q.sync { deb.update("t1", nil) }
    Thread.sleep(forTimeInterval: 0.2)
    q.sync { deb.update("t1", .idle) }
    Thread.sleep(forTimeInterval: 0.8)
    check("debounce.short-null", seen.get() == ["needsApproval", "idle"], "\(seen.get())")
    q.sync { deb.update("t1", nil) }
    Thread.sleep(forTimeInterval: 1.0)
    check("debounce.long-null", seen.get() == ["needsApproval", "idle", "unknown"], "\(seen.get())")
    // 反向：把等待调成 0，短的 null 也会被报出来
    let seen0 = Box<[String]>([])
    let deb0 = StatusDebouncer(holdMs: 0, queue: q) { _, p in seen0.mutate { $0.append(p.tag) } }
    q.sync { deb0.update("t1", .needsApproval("x")) }
    q.sync { deb0.update("t1", nil) }
    Thread.sleep(forTimeInterval: 0.2)
    q.sync { deb0.update("t1", .idle) }
    Thread.sleep(forTimeInterval: 0.2)
    check("debounce.reverse", seen0.get().contains("unknown"), "holdMs=0 时：\(seen0.get())")

    // 提醒去重
    let dd = AlertDeduper()
    let a1 = dd.shouldAlert(address: "t1", phase: .needsApproval("x"), statusMs: 100)
    let a2 = dd.shouldAlert(address: "t1", phase: .needsApproval("x"), statusMs: 100)
    let a3 = dd.shouldAlert(address: "t1", phase: .needsApproval("y"), statusMs: 200)
    let a4 = dd.shouldAlert(address: "t1", phase: .working(nil), statusMs: 300)
    check("alert.dedupe", a1 && !a2 && a3 && !a4, "\(a1) \(a2) \(a3) \(a4)")

    // 状态映射（DESIGN.md 13.2 规则 3）
    check("phase.permission", SessionPhase.from(HCStatus(state: "blocked", kind: "permission", msg: "approve Bash: ls")) == .needsApproval("approve Bash: ls"))
    check("phase.question", SessionPhase.from(HCStatus(state: "blocked", msg: "dialog open")) == .question("dialog open"))
    check("phase.done", SessionPhase.from(HCStatus(state: "done")) == .done)
    check("phase.idle", SessionPhase.from(HCStatus(state: "idle")) == .idle)

    selftestStep2()
    selftestStep3()
    selftestStep4()
    selftestStep5()
    selftestStep5b()

    // 帧编码（wire.rs：channel u32 LE, kind u8, len u32 LE）
    let f = HCFrame.encode(channel: 7, kind: HCFrame.resize, payload: Data([1, 2, 3, 4]))
    check("frame.encode", [UInt8](f) == [7, 0, 0, 0, 3, 4, 0, 0, 0, 1, 2, 3, 4], "\([UInt8](f))")

    // 私钥解析的错误分支（不碰真私钥）
    do {
        _ = try OpenSSHKey.parse(Data("not a key".utf8))
        check("key.reject-garbage", false)
    } catch {
        check("key.reject-garbage", (error as? OpenSSHKey.ParseError) == .notOpenSSHFormat, "\(error)")
    }
}

// MARK: - list / badfp

func cmdList(_ o: Opts) async throws {
    let c = try await connectDirect(o)
    var rtts: [Double] = []
    for _ in 0 ..< 5 {
        let t0 = Date()
        _ = try await c.client.serverStatus()
        rtts.append(ms(t0))
    }
    log("MEASURE rpc-rtt server.status ×5：\(rtts.map(f0)) ms")
    let ts = try await c.client.list()
    check("list", true, "\(ts.count) 个终端")
    for t in ts {
        log("  \(t.address) \(t.displayName) \(t.state) status=\(describe(t.status)) \(t.cols)x\(t.rows) turn=\(t.turn) cwd=\(t.cwd)")
    }
    c.close()
}

func cmdBadFP(_ o: Opts) async {
    var bad = o
    bad.fp = "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    do {
        let tr = try makeTransport(bad)
        try await tr.connect()
        check("hostkey.mismatch", false, "竟然连上了")
        tr.close()
    } catch let e as TransportError {
        if case let .hostKeyMismatch(_, got) = e {
            check("hostkey.mismatch", true, "拒绝；实际指纹 \(got)")
        } else {
            check("hostkey.mismatch", false, "错误种类不对：\(e)")
        }
    } catch {
        check("hostkey.mismatch", false, "\(error)")
    }
    // 对照：用对的指纹能连上（证明上面的失败来自指纹，不是别的）
    if o.fp != nil {
        do {
            let tr = try makeTransport(o)
            try await tr.connect()
            check("hostkey.match", true, "对的指纹能连上")
            tr.close()
        } catch {
            check("hostkey.match", false, "\(error)")
        }
    }
}

// MARK: - e2e

struct SendMeasure {
    let label: String
    let rpc: Double
    let firstByte: Double?
    let echo: Double?
    let working: Double?
}

func measureSend(_ c: Conn, _ addr: String, _ text: String, _ label: String, _ stream: StreamLog, _ ev: EventLog) async throws -> SendMeasure {
    let t0 = Date()
    let r = try await c.client.send(addr, text: text)
    let rpc = ms(t0)
    _ = await waitUntil(15) { ev.statuses(addr, after: t0).contains { $0.1?.state == "working" } }
    let echoAt = stream.firstAppearance(of: Data(text.utf8), after: t0)
    let firstAt = stream.firstChunk(after: t0)
    let workAt = ev.statuses(addr, after: t0).first { $0.1?.state == "working" }?.0
    let m = SendMeasure(label: label, rpc: rpc,
                        firstByte: firstAt.map { $0.timeIntervalSince(t0) * 1000 },
                        echo: echoAt.map { $0.timeIntervalSince(t0) * 1000 },
                        working: workAt.map { $0.timeIntervalSince(t0) * 1000 })
    log("MEASURE send \(label): rpc返回=\(f0(m.rpc))ms 首个字节=\(m.firstByte.map(f0) ?? "未见")ms 回显=\(m.echo.map(f0) ?? "未见")ms working=\(m.working.map(f0) ?? "未见")ms started=\(String(describing: r.started)) status=\(r.status ?? "nil") turn=\(r.turn)")
    return m
}

/// 等这一轮做完（done 或 idle）
func waitTurnEnd(_ ev: EventLog, _ addr: String, after: Date, timeout: Double = 120) async -> Date? {
    var found: Date?
    _ = await waitUntil(timeout, 0.1) {
        found = ev.statuses(addr, after: after).first { $0.1?.state == "done" || $0.1?.state == "idle" }?.0
        return found != nil
    }
    return found
}

func userLines(_ screen: String) -> [String] {
    screen.components(separatedBy: "\n").filter { $0.hasPrefix("> ") || $0.hasPrefix("❯ ") }
}

func cmdE2E(_ o: Opts) async throws {
    guard o.name.hasPrefix("islet-") else {
        check("e2e.precondition", false, "测试会话名必须以 islet- 开头")
        return
    }
    try FileManager.default.createDirectory(atPath: o.logDir, withIntermediateDirectories: true)
    let c = try await connectDirect(o)
    let ev = EventLog(path: "\(o.logDir)/events-\(o.name).log")
    let snap = try await c.client.subscribe { e in ev.add(e) }
    log("events: 订阅成功 seq=\(snap.seq)，快照里 \(snap.terminals.count) 个终端")
    guard !snap.terminals.contains(where: { $0.name == o.name && $0.isLive }) else {
        check("e2e.precondition", false, "已经有叫 \(o.name) 的终端，先 cleanup")
        return
    }

    // 1. 建会话：新目录 → Claude 会先问「信任这个目录吗」，不花额度就能得到一个 blocked kind=permission
    let t = try await c.client.run(name: o.name, cwd: o.cwd, argv: [o.claude, "--permission-mode", "manual"], cols: 100, rows: 30)
    let addr = t.address
    check("run", t.isLive, "\(addr) \(o.name) cwd=\(t.cwd) argv=\(t.argv)")

    // 2. attach（不带 observe）
    let stream = StreamLog(path: "\(o.logDir)/attach-\(o.name).raw")
    let ended = Box<String?>(nil)
    let ta = Date()
    let att = try await c.client.attach(addr, cols: 100, rows: 30)
    log("attach: 回复 \(f0(ms(ta))) ms，channel=\(att.channel)，automatic_input=\(att.automaticInputSupported)，状态=\(describe(att.terminal.status))")
    att.setHandlers(onOutput: { d, first in stream.append(d, firstPaint: first) }, onEnd: { r in ended.set(r) })
    _ = await waitUntil(3) { stream.count > 0 }
    check("attach.first-paint", stream.firstPaintBytes > 0, "第一帧 \(stream.firstPaintBytes) 字节")

    // 3. 等信任框
    let gotBlocked = await waitUntil(40) { ev.statuses(addr).contains { $0.1?.state == "blocked" } }
    guard gotBlocked, let bs = ev.statuses(addr).last(where: { $0.1?.state == "blocked" })?.1 else {
        check("status.blocked", false, "40 秒内没等到 blocked")
        return
    }
    check("status.blocked-permission", bs.kind == "permission", "kind=\(bs.kind ?? "nil") msg=\(bs.msg ?? "") → \(SessionPhase.from(bs).tag)")
    let screenBlocked = try await c.client.read(addr)
    try? screenBlocked.write(toFile: "\(o.logDir)/screen-1-blocked.txt", atomically: true, encoding: .utf8)

    // 4. blocked 时发送：hc 应拒绝，屏幕不变
    do {
        _ = try await c.client.send(addr, text: "这句不应该被发出去")
        check("send.refused-when-blocked", false, "竟然发出去了")
    } catch let e as HCClient.RPCError {
        check("send.refused-when-blocked", e.kind == "blocked", "\(e)")
    }
    let afterRefuse = try await c.client.read(addr)
    check("send.blocked-screen-unchanged", !afterRefuse.contains("这句不应该被发出去"), "屏幕里没有被拒的那句")

    // 5. 回答信任框：按屏幕选项算出「允许」的键（默认选中的是 No, exit，不能直接回车）→ 看 null 有多长、去抖后会不会闪「未知」
    guard let approve = ClaudeScreen.approveKeys(screenBlocked) else {
        check("approve.keys-from-screen", false, "屏幕上找不到 Yes 选项")
        return
    }
    check("approve.keys-from-screen", approve == ["down", "enter"], "\(approve)")
    let tk = Date()
    _ = try await c.client.keys(addr, approve)
    log("keys \(approve) 返回 \(f0(ms(tk))) ms")
    _ = await waitUntil(30) { ev.statuses(addr, after: tk).contains { $0.1?.state == "idle" || $0.1?.state == "done" } }
    await sleepS(1.5)
    // 公告、主题选择一类的框（blocked 无 kind）：记下来，按 esc 关掉
    var extra = 0
    while let last = ev.statuses(addr).last, last.1?.state == "blocked", extra < 3 {
        extra += 1
        log("又一个 blocked：\(describe(last.1)) msg=\(last.1?.msg ?? "") → \(SessionPhase.from(last.1!).tag)；按 esc")
        let screen = try await c.client.read(addr)
        try? screen.write(toFile: "\(o.logDir)/screen-1b-blocked-\(extra).txt", atomically: true, encoding: .utf8)
        _ = try await c.client.keys(addr, ["esc"])
        await sleepS(2)
    }
    let seg = ev.statuses(addr, after: tk)
    var nulls: [Double] = []
    for (i, (at, st)) in seg.enumerated() where st == nil && i + 1 < seg.count {
        nulls.append(seg[i + 1].0.timeIntervalSince(at) * 1000)
    }
    log("回答信任框后的状态序列：\([describe(bs)] + seg.map { describe($0.1) })；null 持续 \(nulls.map(f0)) ms")
    // 把这段事件按原来的到达间隔重放给去抖器
    let q = DispatchQueue(label: "deb")
    let settled = Box<[String]>([])
    let deb = StatusDebouncer(holdMs: 600, queue: q) { _, p in settled.mutate { $0.append(p.tag) } }
    q.sync { deb.update(addr, SessionPhase.from(bs)) }
    var prev = tk
    for (at, st) in seg {
        await sleepS(at.timeIntervalSince(prev))
        prev = at
        q.sync { deb.update(addr, st.map(SessionPhase.from)) }
    }
    await sleepS(0.8)
    let sett = settled.get()
    check("status.debounce", !sett.contains("unknown") && (sett.last == "idle" || sett.last == "done"), "去抖后卡片看到：\(sett)")
    guard try await c.client.get(addr).isLive else {
        check("e2e.claude-alive", false, "Claude 已经退出，后面的步骤做不了")
        return
    }

    // 6. attach 能不能打字（13.3 推断）：DATA 帧敲字 → 屏幕输入行出现
    await sleepS(1)
    var local = DraftTracker()
    let typed = "abc半句"
    att.send(Data(typed.utf8))
    local.consume(Data(typed.utf8))
    var scr = ""
    _ = await waitUntil(5, 0.2) { stream.draft == typed }
    scr = (try? await c.client.read(addr)) ?? ""
    try? scr.write(toFile: "\(o.logDir)/screen-2-draft.txt", atomically: true, encoding: .utf8)
    check("attach.can-type", stream.draft == typed && ClaudeScreen.inputDraft(scr) == typed,
          "屏幕模型输入行=\(stream.draft ?? "nil")；hc read 输入行=\(ClaudeScreen.inputDraft(scr) ?? "nil")")
    check("draft.local-count", local.count == 5, "本机计数 \(local.count)")

    // ctrl+u 清掉
    att.send(Data([0x15]))
    local.consume(Data([0x15]))
    _ = await waitUntil(5, 0.2) { stream.draft == nil }
    scr = (try? await c.client.read(addr)) ?? ""
    try? scr.write(toFile: "\(o.logDir)/screen-3-cleared.txt", atomically: true, encoding: .utf8)
    check("draft.clear", stream.draft == nil && local.count == 0, "清掉后屏幕模型输入行=\(stream.draft ?? "空")，本机计数 \(local.count)")
    // 反向对照：同一时刻只看 hc read 的纯文字，会把暗色的占位提示当成草稿
    log("对照：hc read 纯文字此时认出的草稿=\(ClaudeScreen.inputDraft(scr) ?? "空")")

    // 7. 改尺寸：RESIZE 帧 → hc 报 size 事件
    let tr0 = Date()
    att.resize(cols: 90, rows: 28)
    stream.resizeModel(cols: 90, rows: 28)
    let sized = await waitUntil(5) { ev.sizes(addr, after: tr0).contains { $0 == (90, 28) } }
    let sizedMs = ms(tr0)
    let g = try await c.client.get(addr)
    check("attach.resize", sized && g.cols == 90 && g.rows == 28, "size 事件 \(sized ? f0(sizedMs) + " ms 内收到" : "没收到")；terminal.get → \(g.cols)x\(g.rows)")
    att.resize(cols: 100, rows: 30)
    stream.resizeModel(cols: 100, rows: 30)
    await sleepS(4) // 让「最后一次人按键」过去 3 秒以上

    // 8. 发送延迟
    var measures: [SendMeasure] = []
    // A：3 秒内没有人按过键
    let tA = Date()
    let mA = try await measureSend(c, addr, "只回复 1", "A-安静", stream, ev)
    measures.append(mA)
    check("send.A", mA.working != nil)
    _ = await waitTurnEnd(ev, addr, after: tA.addingTimeInterval(mA.working.map { $0 / 1000 } ?? 0))
    await sleepS(4)

    // B：刚按过一个键（方向键 ↓，不改输入）就发
    att.send(Data("\u{1b}[B".utf8))
    let tB = Date()
    let mB = try await measureSend(c, addr, "只回复 2", "B-刚按过键", stream, ev)
    measures.append(mB)
    check("send.B", mB.working != nil)
    _ = await waitTurnEnd(ev, addr, after: tB.addingTimeInterval(mB.working.map { $0 / 1000 } ?? 0))
    await sleepS(4)

    // C：有半句草稿 → 先清掉（ctrl+u）再发：不该等 60 秒，也不该拼在一起
    att.send(Data("半句".utf8))
    await sleepS(0.8)
    att.send(Data([0x15]))
    let tC = Date()
    let mC = try await measureSend(c, addr, "只回复 3", "C-清掉草稿后发", stream, ev)
    measures.append(mC)
    _ = await waitTurnEnd(ev, addr, after: tC.addingTimeInterval(mC.working.map { $0 / 1000 } ?? 0))
    let sc = try await c.client.read(addr, lines: 60)
    check("send.C-no-concat", sc.contains("只回复 3") && !sc.contains("半句只回复"), "输入过的行：\(userLines(sc).suffix(3))")
    await sleepS(4)

    // D：「接在后面」：草稿留着，经 attach 粘贴余下的字再回车（作为人的输入一起提交，不走 60 秒等待）
    att.send(Data("只回复".utf8))
    await sleepS(0.5)
    let tD = Date()
    att.send(Data("\u{1b}[200~ 4\u{1b}[201~".utf8))
    await sleepS(0.2)
    att.send(Data("\r".utf8))
    _ = await waitUntil(15) { ev.statuses(addr, after: tD).contains { $0.1?.state == "working" } }
    let wD = ev.statuses(addr, after: tD).first { $0.1?.state == "working" }?.0
    log("MEASURE send D-接在后面: 从开始粘贴到 working=\(wD.map { f0($0.timeIntervalSince(tD) * 1000) } ?? "未见")ms")
    _ = await waitTurnEnd(ev, addr, after: wD ?? tD)
    let sd = try await c.client.read(addr, lines: 60)
    try? sd.write(toFile: "\(o.logDir)/screen-4-final.txt", atomically: true, encoding: .utf8)
    check("send.D-append", sd.contains("只回复 4"), "输入过的行：\(userLines(sd).suffix(4))")

    await sleepS(4)

    // E：真的权限请求 → 按屏幕算「允许」的键 → 跑完
    let tE = Date()
    let mE = try await measureSend(c, addr, "用 Bash 运行 touch ok.txt，只回复 好", "E-会触发权限请求", stream, ev)
    measures.append(mE)
    let gotPerm = await waitUntil(60) { ev.statuses(addr, after: tE).contains { $0.1?.state == "blocked" } }
    if gotPerm, let ps = ev.statuses(addr, after: tE).last(where: { $0.1?.state == "blocked" })?.1 {
        let pscr = try await c.client.read(addr)
        try? pscr.write(toFile: "\(o.logDir)/screen-5-permission.txt", atomically: true, encoding: .utf8)
        let keys = ClaudeScreen.approveKeys(pscr)
        check("approve.permission", ps.kind == "permission" && keys != nil, "kind=\(ps.kind ?? "nil") msg=\(ps.msg ?? "") → \(SessionPhase.from(ps).tag)，允许键 \(keys ?? [])")
        if let keys {
            let ta2 = Date()
            _ = try await c.client.keys(addr, keys)
            let resumed = await waitUntil(20) { ev.statuses(addr, after: ta2).contains { $0.1?.state == "working" || $0.1?.state == "done" } }
            _ = await waitTurnEnd(ev, addr, after: ta2)
            let fin = try await c.client.read(addr, lines: 40)
            try? fin.write(toFile: "\(o.logDir)/screen-6-approved.txt", atomically: true, encoding: .utf8)
            check("approve.ran", resumed && fin.contains("touch ok.txt"), "允许后 \(resumed ? "继续运行" : "没动")；屏幕里有 touch ok.txt：\(fin.contains("touch ok.txt"))（文件是否建出来另在 mini 上查）")
        }
    } else {
        check("approve.permission", false, "60 秒内没等到权限请求")
    }

    // 9. 离开
    att.detach()
    check("attach.detach", ended.get() != nil, "结束原因：\(ended.get() ?? "nil")；共收 \(stream.count) 字节 \(stream.chunkCount) 块")
    var csv = "case,rpc_ms,first_byte_ms,echo_ms,working_ms\n"
    for m in measures {
        csv += "\(m.label),\(f0(m.rpc)),\(m.firstByte.map(f0) ?? ""),\(m.echo.map(f0) ?? ""),\(m.working.map(f0) ?? "")\n"
    }
    csv += "D-接在后面,,,,\(wD.map { f0($0.timeIntervalSince(tD) * 1000) } ?? "")\n"
    try? csv.write(toFile: "\(o.logDir)/send-latency.csv", atomically: true, encoding: .utf8)

    if !o.keep {
        try await c.client.kill(addr)
        await sleepS(1)
        try? await c.client.rm(addr)
        log("已结束并删除 \(addr) \(o.name)")
    }
    c.close()
}

// MARK: - reconnect（本地转发器）

/// 127.0.0.1 上的 TCP 转发器：`freeze()` 让现有连接不再转发但不关（模拟网断、对端不回），新连接照常转发
final class Relay: @unchecked Sendable {
    let targetHost: String
    let targetPort: Int
    private(set) var port = 0
    private let lock = NSLock()
    private var conns: [Int: (Channel, Channel)] = [:]
    private var frozen = Set<Int>()
    private var nextID = 1
    private var server: Channel?

    init(host: String, port: Int) {
        targetHost = host
        targetPort = port
    }

    func start() throws {
        let ch = try ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.autoRead, value: false)
            .childChannelInitializer { [self] inbound in
                ClientBootstrap(group: inbound.eventLoop).connect(host: targetHost, port: targetPort).flatMap { outbound in
                    let id = self.lock.withLock { () -> Int in
                        let id = self.nextID
                        self.nextID += 1
                        self.conns[id] = (inbound, outbound)
                        return id
                    }
                    return inbound.pipeline.addHandler(Pump(self, id, peer: outbound)).flatMap {
                        outbound.pipeline.addHandler(Pump(self, id, peer: inbound))
                    }.flatMap { inbound.setOption(ChannelOptions.autoRead, value: true) }
                }
            }
            .bind(host: "127.0.0.1", port: 0).wait()
        server = ch
        port = ch.localAddress?.port ?? 0
    }

    func isFrozen(_ id: Int) -> Bool { lock.withLock { frozen.contains(id) } }
    func freeze() { lock.withLock { frozen.formUnion(conns.keys) } }

    func killAll() {
        let all = lock.withLock { Array(conns.values) }
        for (a, b) in all {
            a.close(promise: nil)
            b.close(promise: nil)
        }
    }

    func stop() {
        killAll()
        server?.close(promise: nil)
    }

    final class Pump: ChannelInboundHandler {
        typealias InboundIn = ByteBuffer
        let relay: Relay
        let id: Int
        let peer: Channel
        init(_ r: Relay, _ id: Int, peer: Channel) {
            relay = r
            self.id = id
            self.peer = peer
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            if relay.isFrozen(id) { return }
            peer.writeAndFlush(data, promise: nil)
        }

        func channelInactive(context: ChannelHandlerContext) {
            peer.close(promise: nil)
            context.fireChannelInactive()
        }

        func errorCaught(context: ChannelHandlerContext, error: Error) {
            context.close(promise: nil)
        }
    }
}

func isOffline(_ s: HostLink.State) -> Bool {
    if case .offline = s { return true }
    return false
}

func isOnline(_ s: HostLink.State) -> Bool { s == .online }

func cmdReconnect(_ o: Opts) async throws {
    try FileManager.default.createDirectory(atPath: o.logDir, withIntermediateDirectories: true)
    let relay = Relay(host: o.host, port: o.port)
    try relay.start()
    log("relay: 127.0.0.1:\(relay.port) → 目标主机:\(o.port)")
    let q = DispatchQueue(label: "link")
    let states = Box<[Stamped<HostLink.State>]>([])
    let connects = Box<Int>(0)
    let alerts = Box<[String]>([])
    let deduper = AlertDeduper()
    let attachLog = Box<[(Int, Int, Int)]>([]) // (第几次连接, 第一帧字节, 总字节)
    let currentAtt = Box<HCAttachment?>(nil)
    let target = o.name
    let logDir = o.logDir

    var hooks = HostLink.Hooks()
    hooks.onState = { s in
        states.mutate { $0.append(Stamped(at: Date(), value: s)) }
        log("link state: \(s)")
    }
    hooks.onLog = { s in log("link: \(s)") }
    hooks.onConnected = { client, snap in
        connects.mutate { $0 += 1 }
        let n = connects.get()
        // 快照里的「等你 / 做完」按 status_ms 去重：重连后同一次状态不再提醒
        for t in snap.terminals {
            if let p = SessionPhase.from(t), deduper.shouldAlert(address: t.address, phase: p, statusMs: t.statusMs) {
                alerts.mutate { $0.append("连接\(n):\(t.displayName):\(p.tag)") }
            }
        }
        guard let t = snap.terminals.first(where: { $0.name == target && $0.isLive }) else {
            log("没有 \(target)，跳过 attach")
            return
        }
        currentAtt.get()?.detach()
        Task.detached {
            do {
                let s = StreamLog(path: "\(logDir)/reconnect-attach-\(n).raw")
                let a = try await client.attach(t.address, cols: t.cols, rows: t.rows, observe: true)
                a.setHandlers(onOutput: { d, f in s.append(d, firstPaint: f) }, onEnd: { _ in })
                currentAtt.set(a)
                await sleepS(1.5)
                attachLog.mutate { $0.append((n, s.firstPaintBytes, s.count)) }
                log("连接 \(n)：重新 attach（只看）\(t.address)，第一帧 \(s.firstPaintBytes) 字节，共 \(s.count) 字节")
            } catch {
                log("attach 失败：\(error)")
            }
        }
    }
    hooks.onEvent = { e in
        if case let .terminal(type, addr, data, _) = e, type == "status", let st = HCStatus(json: data["status"]) {
            let p = SessionPhase.from(st)
            if deduper.shouldAlert(address: addr, phase: p, statusMs: data["status_ms"].uint64) {
                alerts.mutate { $0.append("事件:\(addr):\(p.tag)") }
            }
        }
    }
    hooks.onLatency = { v in log("MEASURE rtt \(f0(v)) ms") }
    let kb = try keyBytes(o)
    let fp = o.fp
    let user = o.user
    let hc = o.hc
    let link = HostLink(queue: q, makeTransport: {
        try SSHTransport(target: SSHTarget(host: "127.0.0.1", port: relay.port, user: user), privateKeyBytes: kb,
                         hostKey: fp.map { .pinned($0) } ?? .trustOnFirstUse, serviceCommand: "\(hc) connect")
    }, hooks: hooks)
    let t0 = Date()
    link.start()
    let ok1 = await waitUntil(30) { connects.get() >= 1 }
    check("link.online", ok1, "首次连上 \(f0(ms(t0))) ms")
    await sleepS(3)
    let alertsAfterFirst = alerts.get()

    // 冻结：TCP 连接还在，但字节不走了 → 存活检测应判死
    let tf = Date()
    relay.freeze()
    log("relay: 冻结现有连接")
    let off = await waitUntil(20) { states.get().contains { $0.at > tf && isOffline($0.value) } }
    let offAt = states.get().first { $0.at > tf && isOffline($0.value) }?.at
    check("liveness.freeze-detected", off, "冻结后 \(offAt.map { f0($0.timeIntervalSince(tf) * 1000) } ?? "?") ms 判死")
    let on2 = await waitUntil(40) { connects.get() >= 2 }
    let on2At = states.get().last { isOnline($0.value) }?.at
    check("link.reconnect-after-freeze", on2, "判死到重新在线 \(on2At.flatMap { a in offAt.map { f0(a.timeIntervalSince($0) * 1000) } } ?? "?") ms")
    await sleepS(3)
    let al = attachLog.get()
    check("reconnect.replay", al.count >= 2 && al.last!.1 > 0, "每次连接（第一帧字节/总字节）：\(al.map { "#\($0.0) \($0.1)/\($0.2)" })")
    let newAlerts = alerts.get().count - alertsAfterFirst.count
    check("reconnect.no-duplicate-alert", newAlerts == 0, "首次连接提醒 \(alertsAfterFirst.count) 条 \(alertsAfterFirst)；重连后新增 \(newAlerts) 条")

    // 对端关闭：应很快发现
    let tk = Date()
    relay.killAll()
    log("relay: 关掉所有连接")
    let off2 = await waitUntil(15) { states.get().contains { $0.at > tk && isOffline($0.value) } }
    let off2At = states.get().first { $0.at > tk && isOffline($0.value) }?.at
    check("liveness.close-detected", off2, "关连接后 \(off2At.map { f0($0.timeIntervalSince(tk) * 1000) } ?? "?") ms 发现")
    let on3 = await waitUntil(40) { connects.get() >= 3 }
    check("link.reconnect-after-close", on3, "")
    await sleepS(2)
    currentAtt.get()?.detach()
    link.stop()
    relay.stop()
}

func cmdCleanup(_ o: Opts) async throws {
    guard o.name.hasPrefix("islet-") else {
        check("cleanup", false, "只删 islet- 开头的测试会话")
        return
    }
    let c = try await connectDirect(o)
    let ts = try await c.client.list(all: true)
    var n = 0
    for t in ts where t.name == o.name {
        if t.isLive { try? await c.client.kill(t.address) }
        await sleepS(1)
        try? await c.client.rm(t.address)
        n += 1
        log("已删除 \(t.address) \(o.name)")
    }
    check("cleanup", true, "删了 \(n) 个")
    c.close()
}

// MARK: - replay（把录下的 attach 字节重放给屏幕模型，不连网）

/// 用法：replay <raw 文件> [--resize 偏移:列:行 ...] [--compare 屏幕文字文件]
/// raw 文件旁边要有 .idx（e2e 写的：时刻 偏移 长度 是否第一帧）
func cmdReplay(_ args: [String]) {
    guard let path = args.first else { usage() }
    var resizes: [(Int, Int, Int)] = []
    var compare: String?
    var cols = 100, rows = 30
    var i = 1
    while i < args.count {
        switch args[i] {
        case "--resize":
            let p = args[i + 1].split(separator: ":").compactMap { Int($0) }
            if p.count == 3 { resizes.append((p[0], p[1], p[2])) }
            i += 2
        case "--compare":
            compare = args[i + 1]
            i += 2
        case "--size":
            let p = args[i + 1].split(separator: "x").compactMap { Int($0) }
            if p.count == 2 { (cols, rows) = (p[0], p[1]) }
            i += 2
        default: usage()
        }
    }
    guard let raw = FileManager.default.contents(atPath: path),
          let idx = try? String(contentsOfFile: path + ".idx", encoding: .utf8) else {
        check("replay.input", false, "读不到 \(path) 或 .idx")
        return
    }
    let model = ScreenModel(cols: cols, rows: rows)
    var plainSeen: [String] = []
    var modelSeen: [String] = []
    var lastPlain: String? = "<start>"
    var lastModel: String? = "<start>"
    for line in idx.split(separator: "\n") {
        let f = line.split(separator: " ")
        guard f.count >= 3, let off = Int(f[1]), let len = Int(f[2]) else { continue }
        for r in resizes where r.0 == off { model.resize(cols: r.1, rows: r.2) }
        model.feed(raw.subdata(in: off ..< min(raw.count, off + len)))
        let plain = ClaudeScreen.inputDraft(model.text())
        let real = ClaudeScreen.inputDraft(model)
        if plain != lastPlain {
            lastPlain = plain
            if let plain { plainSeen.append(plain) }
        }
        if real != lastModel {
            lastModel = real
            log("REPLAY @\(off) 输入框草稿：\(real ?? "（空）")    只看文字会得到：\(plain ?? "（空）")")
            if let real { modelSeen.append(real) }
        }
    }
    let falsePlain = plainSeen.filter { !modelSeen.contains($0) }
    check("replay.placeholder-hidden", !modelSeen.contains { $0.hasPrefix("Try \"") }, "屏幕模型认出的草稿：\(modelSeen)")
    check("replay.reverse-plain-text", falsePlain.contains { $0.hasPrefix("Try \"") }, "只看文字会多出来的假草稿：\(falsePlain)")
    check("replay.real-drafts", ["abc半句", "半句", "只回复", "只回复 4"].allSatisfy(modelSeen.contains), "")
    if let compare, let want = try? String(contentsOfFile: compare, encoding: .utf8) {
        func norm(_ t: String) -> [String] {
            var l = t.components(separatedBy: "\n").map { $0.replacingOccurrences(of: "\u{a0}", with: " ") }
                .map { String($0.reversed().drop { $0 == " " }.reversed()) }
            while l.last == "" { l.removeLast() }
            return l
        }
        let got = norm(model.text())
        let exp = Array(norm(want).suffix(got.count))
        let diff = zip(got, exp).enumerated().filter { $0.element.0 != $0.element.1 }
        check("replay.matches-hc-read", diff.isEmpty && got.count == exp.count,
              "模型 \(got.count) 行，对比最后 \(exp.count) 行，不同 \(diff.count) 行\(diff.prefix(3).map { "\n  #\($0.offset) 模型=\($0.element.0)\n     hc=\($0.element.1)" }.joined())")
    }
}

// MARK: - main

if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "replay" {
    cmdReplay(Array(CommandLine.arguments.dropFirst(2)))
    let failed = results.failed
    log("RESULT pass=\(results.pass) fail=\(failed.count)\(failed.isEmpty ? "" : " failed=\(failed)")")
    exit(failed.isEmpty ? 0 : 1)
}
let opts = parseOpts()
Task.detached {
    do {
        switch opts.cmd {
        case "selftest": selftest()
        case "list": try await cmdList(opts)
        case "badfp": await cmdBadFP(opts)
        case "e2e": try await cmdE2E(opts)
        case "reconnect": try await cmdReconnect(opts)
        case "cleanup": try await cmdCleanup(opts)
        case "stats": try await cmdStats(opts)
        case "attachmodes": try await cmdAttachModes(opts)
        case "step3": try await cmdStep3(opts)
        case "step4": try await cmdStep4(opts)
        case "step5": try await cmdStep5(opts)
        case "step5pw": try await cmdStep5Password(opts)
        case "testsshd": try await cmdTestSSHD(opts)
        case "step5b": try await cmdStep5b(opts)
        default: usage()
        }
    } catch {
        check("run", false, "出错：\(error)")
    }
    let failed = results.failed
    log("RESULT pass=\(results.pass) fail=\(failed.count)\(failed.isEmpty ? "" : " failed=\(failed)")")
    exit(failed.isEmpty ? 0 : 1)
}
dispatchMain()
