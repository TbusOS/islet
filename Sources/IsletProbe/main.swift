// islet-probe: test program without a UI. Connects to a host with IsletKit from this Mac and runs the automated checks of each step.
// The private key is only read as bytes from its path and parsed in memory; never printed, copied or uploaded.
//
// Usage: islet-probe <command> --host H --user U --key PRIVATE-KEY-PATH [--port 22] [--fp SHA256:…] [--hc /abs/hc]
//   selftest              unit self-tests without network (draft count, input line on screen, debounce, alert dedupe, frame encoding)
//   list                  connect, list terminals
//   badfp                 connect with a wrong fingerprint; must disconnect before sending credentials
//   e2e [--name N] [--cwd D] [--claude PATH] [--keep]
//                         create a test session, attach, status, send, draft, resize, measure latency
//   reconnect [--name N]  connect through a local relay; freezing it tests liveness detection and reconnect, then replay and no repeated alerts
//   cleanup --name N      end and delete the test session (the name must start with islet-)
//   stats [--usage] [--watch SECONDS]
//                         start the stats helper on the host, read each session's model, effort, context and latest line (step 2)
//   attachmodes           create a shell test terminal, check how observe / writable / resumed attaches affect the remote size
//   step3 [--dir D]...    read-only: readings for a new session (recent folders, path completion, models, a folder's earlier conversations), step 3
//   step5 [--test-port P] [--no-answer]   the 5-step host check: success, failures, jump host, dev switches, rehearsal, key into a temp dir (step 5)
//   step5pw [--test-port P]                password sign-in to a local test server, install islet's key, sign in with the new key
//   testsshd --port P [--mode ssh|pubonly|silent|http|close] [--seconds N]   local test server for UI tests (password in ISLET6_TEST_PASSWORD)
//   step5b --direct ADDRESS:PORT --hostd PATH --hostd-state DIR [--name islet7-…] [--cwd /tmp/islet7-…] [--test-port P]
//                         end-to-end test of the direct connection (second half of step 5): host commands run over SSH, islet connects directly
import Foundation
import IsletKit
import NIOCore
import NIOPosix

setvbuf(stdout, nil, _IOLBF, 0)
// The self-tests compare against the reviewed Chinese text, so the probe pins the UI language to Simplified Chinese (DESIGN.md §23)
Localization.shared.set(.simplifiedChinese)

// MARK: - Arguments and output

struct Opts {
    var cmd = ""
    var host = ""
    var port = 22
    var user = ""
    var key = ""
    var fp: String?
    /// Paths of hc and claude on the host: --hc / --claude, or the environment variables ISLET_PROBE_HC / ISLET_PROBE_CLAUDE;
    /// without either, derived from --user as /Users/<user>/.local/bin/… (same as the HostConfig default in the app)
    var hc = ""
    var name = "islet-s1"
    var cwd = "/tmp/islet-s1-work"
    var claude = ""
    var keep = false
    var logDir = "logs/probe"
    /// stats: also run `claude -p /usage` once (E13 allows 3 runs at most, don't use it in a loop)
    var usageOnce = false
    /// stats: print the text of the latest line only for sessions with this name prefix (for other sessions only model and usage)
    var showTextPrefix = "islet2-"
    var watch = 0.0
    /// step3: list earlier conversations in these folders (can be given several times)
    var step3Dirs: [String] = []
    /// Step 5: local test server
    var mode = "ssh"
    var seconds = 0.0
    var testPort = 22460
    var noAnswer = false
    /// Second half of step 5: address of islet-hostd (the local end of the SSH port forward), its path and data directory on the host
    var direct = "127.0.0.1:47811"
    var hostd = ""
    var hostdState = ""
    /// Another session attached at the same time (observe only, no resize)
    var also = ""
    /// step5b: the host's own Tailscale address (checks that it may be listened on, without binding); --host if not given
    var tsAddr = ""
}

func usage() -> Never {
    print("usage: islet-probe selftest|selftest-play|list|badfp|e2e|reconnect|cleanup|stats|attachmodes --host H --user U --key PATH [--port P] [--fp FP] [--hc PATH，默认 /Users/U/.local/bin/hc 或 $ISLET_PROBE_HC] [--name N] [--cwd D] [--claude PATH，默认同上或 $ISLET_PROBE_CLAUDE] [--keep] [--log-dir D]")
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
    // Only read the bytes; the content is not printed or written to disk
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

// MARK: - Small thread-safe recorders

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

/// Record of attach bytes with timestamps, to look up when a byte sequence first appeared
final class StreamLog: @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [(Date, Data, Bool)] = []
    private var total = 0
    private let file: FileHandle?
    private let index: FileHandle?

    /// Feed bytes to a screen model like the app does: finding the draft needs the dim placeholder told apart, which plain `hc read` text can't do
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
            // Each .idx line: time (s), offset, length, whether it is the first paint
            index?.write(Data(String(format: "%.3f %d %d %d\n", now.timeIntervalSince1970, total, d.count, firstPaint ? 1 : 0).utf8))
            total += d.count
            file?.write(d)
            model.feed(d)
        }
    }

    /// Call together with sending RESIZE, as TerminalBox does in the app
    func resizeModel(cols: Int, rows: Int) { lock.withLock { model.resize(cols: cols, rows: rows) } }
    var draft: String? { lock.withLock { ClaudeScreen.inputDraft(model) } }
    var screenText: String { lock.withLock { model.text() } }

    var count: Int { lock.withLock { total } }
    var firstPaintBytes: Int { lock.withLock { chunks.filter(\.2).map(\.1.count).reduce(0, +) } }
    var chunkCount: Int { lock.withLock { chunks.count } }

    /// Among bytes received after `after`: arrival time of the chunk in which `needle` is first complete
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

    /// Arrival time of the first chunk after `after`
    func firstChunk(after: Date) -> Date? { lock.withLock { chunks.first { $0.0 > after }?.0 } }
}

final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Stamped<HCEvent>] = []
    private let file: FileHandle?

    init(path: String) {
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

    /// Status events of one terminal: (arrival time, status; nil means hc reported null)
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

// MARK: - selftest (no network)

func selftest() {
    // Draft count: expected values taken from herdr crates/herdr-core/src/input/tests.rs:29-46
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
    // Reverse: run the same table with wrong expectations; almost all must fail (proves the table is really compared)
    let wrong = table.filter { draft($0.1) == $0.2 + 1 }.count
    check("draft.reverse", wrong == 0, "期望值全部加 1 后仍相符的条数 \(wrong)（应为 0）")

    // The input line on screen
    let rule = String(repeating: "─", count: 40)
    let s1 = ["⏺ 好", "", rule, "❯ 这是半句", rule, "  ⏸ manual mode on"].joined(separator: "\n")
    check("screen.draft", ClaudeScreen.inputDraft(s1) == "这是半句", "\(ClaudeScreen.inputDraft(s1) ?? "nil")")
    let s2 = ["⏺ 好", "", rule, "❯ ", rule, "  ⏸ manual mode on"].joined(separator: "\n")
    check("screen.empty", ClaudeScreen.inputDraft(s2) == nil, "\(ClaudeScreen.inputDraft(s2) ?? "nil")")
    let s3 = [rule, "❯ 第一行", "  第二行", rule].joined(separator: "\n")
    check("screen.multiline", ClaudeScreen.inputDraft(s3) == "第一行\n第二行", "\(ClaudeScreen.inputDraft(s3) ?? "nil")")
    check("screen.no-box", ClaudeScreen.inputDraft("hello\nworld") == nil)
    // Keys for “allow”: the trust prompt was captured in the first e2e run (logs/probe/screen-1-blocked.txt), the permission prompt is a typical one
    let trust = [rule, " Trust this folder?", "", " /private/tmp/islet-s1-work", "", " Files here can run code without asking. Learn more", "",
                 " ❯ No, exit", "   Yes, I trust this folder", "", " enter to confirm · esc to cancel"].joined(separator: "\n")
    check("approve.trust", ClaudeScreen.approveKeys(trust) == ["down", "enter"], "\(ClaudeScreen.approveKeys(trust) ?? [])")
    let perm = [rule, " Bash command", "", "   touch ok.txt", "   Create file", "", " Do you want to proceed?",
                " ❯ 1. Yes", "   2. Yes, and don't ask again for touch commands", "   3. No, and tell Claude what to do differently (esc)"].joined(separator: "\n")
    check("approve.permission-layout", ClaudeScreen.approveKeys(perm) == ["enter"], "\(ClaudeScreen.approveKeys(perm) ?? [])")
    let noYes = [rule, " ❯ Dark mode", "   Light mode"].joined(separator: "\n")
    check("approve.no-yes", ClaudeScreen.approveKeys(noYes) == nil, "没有 Yes 选项时不替用户选")

    // Debounce: blocked → null (200ms) → idle must not show unknown in between; unknown is reported only after null lasts 1 second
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
    // Reverse: with the hold set to 0, a short null is reported too
    let seen0 = Box<[String]>([])
    let deb0 = StatusDebouncer(holdMs: 0, queue: q) { _, p in seen0.mutate { $0.append(p.tag) } }
    q.sync { deb0.update("t1", .needsApproval("x")) }
    q.sync { deb0.update("t1", nil) }
    Thread.sleep(forTimeInterval: 0.2)
    q.sync { deb0.update("t1", .idle) }
    Thread.sleep(forTimeInterval: 0.2)
    check("debounce.reverse", seen0.get().contains("unknown"), "holdMs=0 时：\(seen0.get())")

    // Alert dedupe
    let dd = AlertDeduper()
    let a1 = dd.shouldAlert(address: "t1", phase: .needsApproval("x"), statusMs: 100)
    let a2 = dd.shouldAlert(address: "t1", phase: .needsApproval("x"), statusMs: 100)
    let a3 = dd.shouldAlert(address: "t1", phase: .needsApproval("y"), statusMs: 200)
    let a4 = dd.shouldAlert(address: "t1", phase: .working(nil), statusMs: 300)
    check("alert.dedupe", a1 && !a2 && a3 && !a4, "\(a1) \(a2) \(a3) \(a4)")

    // Status mapping (DESIGN.md §13.2 rule 3)
    check("phase.permission", SessionPhase.from(HCStatus(state: "blocked", kind: "permission", msg: "approve Bash: ls")) == .needsApproval("approve Bash: ls"))
    check("phase.question", SessionPhase.from(HCStatus(state: "blocked", msg: "dialog open")) == .question("dialog open"))
    check("phase.done", SessionPhase.from(HCStatus(state: "done")) == .done)
    check("phase.idle", SessionPhase.from(HCStatus(state: "idle")) == .idle)

    selftestStep2()
    selftestStep3()
    selftestStep4()
    selftestStep5()
    selftestStep5b()

    // Frame encoding (wire.rs: channel u32 LE, kind u8, len u32 LE)
    let f = HCFrame.encode(channel: 7, kind: HCFrame.resize, payload: Data([1, 2, 3, 4]))
    check("frame.encode", [UInt8](f) == [7, 0, 0, 0, 3, 4, 0, 0, 0, 1, 2, 3, 4], "\([UInt8](f))")

    // Error branch of private key parsing (no real key involved)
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
    // Control: the right fingerprint connects (proves the failure above came from the fingerprint, nothing else)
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

/// Wait for this turn to finish (done or idle)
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

    // 1. Create a session: in a new folder Claude first asks whether to trust it, which gives a blocked kind=permission without using quota
    let t = try await c.client.run(name: o.name, cwd: o.cwd, argv: [o.claude, "--permission-mode", "manual"], cols: 100, rows: 30)
    let addr = t.address
    check("run", t.isLive, "\(addr) \(o.name) cwd=\(t.cwd) argv=\(t.argv)")

    // 2. Attach (without observe)
    let stream = StreamLog(path: "\(o.logDir)/attach-\(o.name).raw")
    let ended = Box<String?>(nil)
    let ta = Date()
    let att = try await c.client.attach(addr, cols: 100, rows: 30)
    log("attach: 回复 \(f0(ms(ta))) ms，channel=\(att.channel)，automatic_input=\(att.automaticInputSupported)，状态=\(describe(att.terminal.status))")
    att.setHandlers(onOutput: { d, first in stream.append(d, firstPaint: first) }, onEnd: { r in ended.set(r) })
    _ = await waitUntil(3) { stream.count > 0 }
    check("attach.first-paint", stream.firstPaintBytes > 0, "第一帧 \(stream.firstPaintBytes) 字节")

    // 3. Wait for the trust prompt
    let gotBlocked = await waitUntil(40) { ev.statuses(addr).contains { $0.1?.state == "blocked" } }
    guard gotBlocked, let bs = ev.statuses(addr).last(where: { $0.1?.state == "blocked" })?.1 else {
        check("status.blocked", false, "40 秒内没等到 blocked")
        return
    }
    check("status.blocked-permission", bs.kind == "permission", "kind=\(bs.kind ?? "nil") msg=\(bs.msg ?? "") → \(SessionPhase.from(bs).tag)")
    let screenBlocked = try await c.client.read(addr)
    try? screenBlocked.write(toFile: "\(o.logDir)/screen-1-blocked.txt", atomically: true, encoding: .utf8)

    // 4. Send while blocked: hc must refuse, the screen must not change
    do {
        _ = try await c.client.send(addr, text: "这句不应该被发出去")
        check("send.refused-when-blocked", false, "竟然发出去了")
    } catch let e as HCClient.RPCError {
        check("send.refused-when-blocked", e.kind == "blocked", "\(e)")
    }
    let afterRefuse = try await c.client.read(addr)
    check("send.blocked-screen-unchanged", !afterRefuse.contains("这句不应该被发出去"), "屏幕里没有被拒的那句")

    // 5. Answer the trust prompt with the “allow” keys shown on screen (default is No, exit, so not just Return) → length of null, any unknown after debounce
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
    // Prompts such as announcements or theme choice (blocked without kind): record them, close with esc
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
    // Replay these events to the debouncer at their original intervals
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

    // 6. Can attach type (inferred in §13.3): keys in DATA frames → they appear on the screen's input line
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

    // Clear with ctrl+u
    att.send(Data([0x15]))
    local.consume(Data([0x15]))
    _ = await waitUntil(5, 0.2) { stream.draft == nil }
    scr = (try? await c.client.read(addr)) ?? ""
    try? scr.write(toFile: "\(o.logDir)/screen-3-cleared.txt", atomically: true, encoding: .utf8)
    check("draft.clear", stream.draft == nil && local.count == 0, "清掉后屏幕模型输入行=\(stream.draft ?? "空")，本机计数 \(local.count)")
    // Reverse control: at the same moment, plain hc read text alone would take the dim placeholder for a draft
    log("对照：hc read 纯文字此时认出的草稿=\(ClaudeScreen.inputDraft(scr) ?? "空")")

    // 7. Resize: RESIZE frame → hc reports a size event
    let tr0 = Date()
    att.resize(cols: 90, rows: 28)
    stream.resizeModel(cols: 90, rows: 28)
    let sized = await waitUntil(5) { ev.sizes(addr, after: tr0).contains { $0 == (90, 28) } }
    let sizedMs = ms(tr0)
    let g = try await c.client.get(addr)
    check("attach.resize", sized && g.cols == 90 && g.rows == 28, "size 事件 \(sized ? f0(sizedMs) + " ms 内收到" : "没收到")；terminal.get → \(g.cols)x\(g.rows)")
    att.resize(cols: 100, rows: 30)
    stream.resizeModel(cols: 100, rows: 30)
    await sleepS(4) // Let more than 3 seconds pass since the last human key press

    // 8. Send latency
    var measures: [SendMeasure] = []
    // A: no human key press within 3 seconds
    let tA = Date()
    let mA = try await measureSend(c, addr, "只回复 1", "A-安静", stream, ev)
    measures.append(mA)
    check("send.A", mA.working != nil)
    _ = await waitTurnEnd(ev, addr, after: tA.addingTimeInterval(mA.working.map { $0 / 1000 } ?? 0))
    await sleepS(4)

    // B: send right after a key press (arrow ↓, doesn't change the input)
    att.send(Data("\u{1b}[B".utf8))
    let tB = Date()
    let mB = try await measureSend(c, addr, "只回复 2", "B-刚按过键", stream, ev)
    measures.append(mB)
    check("send.B", mB.working != nil)
    _ = await waitTurnEnd(ev, addr, after: tB.addingTimeInterval(mB.working.map { $0 / 1000 } ?? 0))
    await sleepS(4)

    // C: with a half-typed draft → clear it first (ctrl+u), then send: must not wait 60 seconds, must not join the two texts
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

    // D: append: keep the draft, paste the rest through attach, then Return (submitted together as human input, no 60-second wait)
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

    // E: a real permission request → get the “allow” keys from the screen → run to the end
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

    // 9. Leave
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

// MARK: - reconnect (local relay)

/// TCP relay on 127.0.0.1: `freeze()` stops forwarding on existing connections without closing them (a network cut, a silent peer); new ones still work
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
    let attachLog = Box<[(Int, Int, Int)]>([]) // (connection number, first-paint bytes, total bytes)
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
        // Dedupe “needs you” / “done” in the snapshot by status_ms: no new alert for the same status after a reconnect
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

    // Freeze: the TCP connection stays but no bytes move → liveness detection must declare it dead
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

    // Closed by the peer: must be noticed quickly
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

// MARK: - replay (feed recorded attach bytes to the screen model, no network)

/// Usage: replay <raw file> [--resize OFFSET:COLS:ROWS ...] [--compare SCREEN-TEXT-FILE]
/// Needs the .idx next to the raw file (written by e2e: time, offset, length, whether first paint)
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
        case "selftest": selftest(); selfTestPlay()
        case "selftest-play": selfTestPlay()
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
