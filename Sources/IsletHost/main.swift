// islet-hostd: a small service on the host Mac (where the sessions run), for direct connections over Tailscale (DESIGN.md 11.6, §22).
// islet connects to its port over Tailscale. The first time, a 6-digit pairing code is exchanged for a long-lived token; after that the token
// lets it attach a connection to `hc connect` (same protocol as over SSH) or run a command (stats helper, checking what the host can do).
//
// Usage:
//   islet-hostd up [--listen address:port] [--hc path] [--state dir]
//       Runs the service in the foreground and prints a new pairing code. Without --listen: this machine's Tailscale address, port 47811
//       When the service already runs, just makes a new pairing code
//   islet-hostd install [--port N] [--hc path] [--state dir]     run in the background from login on (Install.swift)
//   islet-hostd uninstall [--purge]
//   islet-hostd status [--json]              exit code 0 only when it is listening
//   islet-hostd serve [--listen address:port ...] [--port N] [--hc path] [--state dir] [--max-conns N]
//       Service only. Without --listen it follows this machine's Tailscale address (AddressWatch.swift); launchd runs this
//   islet-hostd pair [--ttl seconds] [--json]  make a new pairing code (the old one becomes void); prints address, port and code
//   islet-hostd devices [--json]             list paired devices
//   islet-hostd revoke deviceID|all          revoke (open connections are dropped right away)
//   islet-hostd check-listen address[:port]  only check whether this address may be listened on, without binding
//   islet-hostd version
// The data directory is ~/.local/state/islet-hostd by default (change it with the environment variable ISLET_HOSTD_STATE or --state).
import Foundation
import IsletWire
#if canImport(Darwin)
import Darwin
#endif

let hostdVersion = HostdWire.hostdVersion

setvbuf(stdout, nil, _IOLBF, 0)
signal(SIGPIPE, SIG_IGN)

struct CLI {
    var cmd = ""
    var listen: [String] = []
    var hc: String?
    var state: String?
    var ttl: Double = HostdWire.codeTTL
    var port: Int?
    var purge = false
    var json = false
    var maxConns = 64
    var rest: [String] = []
}

func usageExit() -> Never {
    print(HL("""
    islet-hostd \(hostdVersion): islet's Tailscale direct-connection service
      islet-hostd install [--port N]             run in the background from login on; run again to upgrade
      islet-hostd status [--json]                is it running, and on which address
      islet-hostd uninstall [--purge]            remove it (--purge: paired devices and logs too)
      islet-hostd up [--listen address:port]     run in this terminal only; print address, port and a 6-digit pairing code
      islet-hostd serve [--listen address:port]  run the service only
      islet-hostd pair [--ttl seconds] [--json]  make a new pairing code
      islet-hostd devices [--json]               list paired devices
      islet-hostd revoke deviceID|all            revoke
      islet-hostd check-listen address[:port]    only check whether this address may be listened on
    Listens only on 127.0.0.1, ::1 or this machine's Tailscale address. Data directory ~/.local/state/islet-hostd (change with --state)
    """, """
    islet-hostd \(hostdVersion)：islet 的 Tailscale 直连服务
      islet-hostd install [--port N]             装成后台服务，登录时自动起；再跑一次就是升级
      islet-hostd status [--json]                在不在跑，听在哪个地址
      islet-hostd uninstall [--purge]            卸载（--purge 连已配对的设备和日志一起删）
      islet-hostd up [--listen 地址:端口]        只在这个终端里跑，打出地址、端口和 6 位配对码
      islet-hostd serve [--listen 地址:端口]     只跑服务
      islet-hostd pair [--ttl 秒] [--json]       生成新的配对码
      islet-hostd devices [--json]               列已配对的设备
      islet-hostd revoke 设备号|all               吊销
      islet-hostd check-listen 地址[:端口]        只查这个地址许不许听
    只许听 127.0.0.1、::1 或这台机器的 Tailscale 地址。数据目录 ~/.local/state/islet-hostd（--state 改）
    """))
    exit(64)
}

func parseCLI() -> CLI {
    var c = CLI()
    var a = Array(CommandLine.arguments.dropFirst())
    guard !a.isEmpty else { usageExit() }
    c.cmd = a.removeFirst()
    while !a.isEmpty {
        let k = a.removeFirst()
        func v() -> String {
            if a.isEmpty { usageExit() }
            return a.removeFirst()
        }
        switch k {
        case "--listen": c.listen.append(v())
        case "--hc": c.hc = v()
        case "--state": c.state = v()
        case "--ttl": c.ttl = Double(v()) ?? HostdWire.codeTTL
        case "--json": c.json = true
        case "--purge": c.purge = true
        case "--port":
            guard let p = Int(v()), (1 ... 65535).contains(p) else { fail(HL("--port must be a number from 1 to 65535", "--port 要是 1–65535 之间的数字")) }
            c.port = p
        case "--max-conns": c.maxConns = Int(v()) ?? 64
        case "-h", "--help": usageExit()
        default: c.rest.append(k)
        }
    }
    return c
}

func fail(_ s: String) -> Never {
    FileHandle.standardError.write(Data(HL("islet-hostd: \(s)\n", "islet-hostd：\(s)\n").utf8))
    exit(1)
}

func openStore(_ c: CLI) -> Store {
    let dir = c.state.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ?? Store.defaultDir()
    do { return try Store(dir: dir) } catch { fail(HL("data directory \(dir.path) unusable: \(error)", "数据目录 \(dir.path) 用不了：\(error)")) }
}

/// Same order for finding hc as the app's Service check (HostScripts.discover)
func findHC(_ given: String?) -> String? {
    let fm = FileManager.default
    if let g = given { return fm.isExecutableFile(atPath: g) ? g : nil }
    let home = NSHomeDirectory()
    for p in ["\(home)/.local/bin/hc", "\(home)/.local/bin/herdr-core", "/opt/homebrew/bin/hc", "/usr/local/bin/hc"] where fm.isExecutableFile(atPath: p) {
        return p
    }
    for dir in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
        let p = "\(dir)/hc"
        if fm.isExecutableFile(atPath: p) { return p }
    }
    return nil
}

func hostInfo(_ c: CLI) -> HostdHostInfo {
    var u = utsname()
    uname(&u)
    let os = withUnsafeBytes(of: &u.sysname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    let arch = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    let user = getpwuid(getuid()).map { String(cString: $0.pointee.pw_name) } ?? NSUserName()
    return HostdHostInfo(hostd: hostdVersion, os: os, arch: arch, user: user, home: NSHomeDirectory(), hc: findHC(c.hc))
}

/// Checks an address; if it isn't allowed, says why and exits (before any bind)
func checked(_ spec: String) -> (host: String, port: Int, kind: ListenPolicy.Kind) {
    guard let (h, p) = ListenPolicy.parse(spec) else { fail(HL("\"\(spec)\" is not address:port", "「\(spec)」不是 地址:端口")) }
    switch ListenPolicy.check(host: h, port: p, interfaces: ListenPolicy.localInterfaces()) {
    case let .ok(host, port, kind): return (host, port, kind)
    case .rejected(let why): fail(HL("not listening on \(spec): \(why)", "不听 \(spec)：\(why)"))
    }
}

func fmtTime(_ d: Date) -> String {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss"
    return f.string(from: d)
}

func printCode(_ code: String, _ expires: Date, service: Store.Listening?) {
    print(HL("Pairing code  \(code.prefix(3)) \(code.suffix(3))", "配对码  \(code.prefix(3)) \(code.suffix(3))"))
    print(HL("              valid for \(Int(HostdWire.codeTTL / 60)) minutes (until \(fmtTime(expires))), single use, void after \(HostdWire.codeAttempts) wrong tries", "        \(Int(HostdWire.codeTTL / 60)) 分钟内有效（到 \(fmtTime(expires))），只能用一次，错 \(HostdWire.codeAttempts) 次作废"))
    if service == nil {
        print(HL("islet-hostd isn't running now: run islet-hostd install first (or islet-hostd up for this terminal only)", "islet-hostd 现在没在运行：先运行 islet-hostd install（只想在这个终端里跑就用 islet-hostd up）"))
    } else {
        printListening(service)
    }
}

/// Stop on Ctrl-C, launchctl bootout and logout
func stopOnSignals(_ server: Server, _ store: Store) -> [DispatchSourceSignal] {
    [SIGINT, SIGTERM, SIGHUP].map { s in
        signal(s, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: s, queue: .main)
        src.setEventHandler {
            logLine("收到信号 \(s)，停止：还有 \(server.connectionCount) 条连接")
            server.stopListening()
            store.setListening(nil)
            exit(0)
        }
        src.resume()
        return src
    }
}

/// Background mode: never exits by itself, because launchd would only start it again every 10 seconds
func runBackground(_ c: CLI) -> Never {
    let store = openStore(c)
    var waiting = false
    while !store.acquireService() {
        if !waiting { logLine("another islet-hostd is using \(store.dir.path); waiting for it to stop") }
        waiting = true
        sleep(2)
    }
    LogFile.rotateIfNeeded()
    let server = Server(store: store, maxConns: c.maxConns) { hostInfo(c) }
    server.start()
    store.setListening(.init(listen: [], pid: getpid(), started: Date(), hostd: hostdVersion))
    logLine("islet-hostd \(hostdVersion) started in the background: data directory \(store.dir.path), hc \(server.info.hc ?? "not found"), \(store.devices().count) paired")
    let watch = AddressWatch(server: server, store: store, port: c.port ?? HostdWire.defaultPort)
    watch.start()
    let sigs = stopOnSignals(server, store)
    withExtendedLifetime((watch, sigs)) { dispatchMain() }
}

func runServer(_ c: CLI, specs: [String], codeAfterStart: Bool) -> Never {
    let store = openStore(c)
    let addrs = specs.map(checked)
    // A probe of the lock by another command can hold it for a moment: try for a second
    guard Agent.wait(1, { store.acquireService() }) else {
        fail(HL("islet-hostd is already running with this data directory (islet-hostd status shows where)", "用这个数据目录的 islet-hostd 已经在跑了（islet-hostd status 看它听在哪）"))
    }
    let server = Server(store: store, maxConns: c.maxConns) { hostInfo(c) }
    for a in addrs {
        do { try server.listen(host: a.host, port: a.port) } catch { fail("\(error)") }
        if case .tailscale(let i) = a.kind { logLine("\(a.host) 是 Tailscale 地址（网卡 \(i)）") }
    }
    server.start()
    let record = Store.Listening(listen: server.listening, pid: getpid(), started: Date(), hostd: hostdVersion)
    store.setListening(record)
    logLine("islet-hostd \(hostdVersion) 起来了：数据目录 \(store.dir.path)，hc \(server.info.hc ?? "没找到（会话接不上，先装 herdr-core）")，已配对 \(store.devices().count) 台")
    if codeAfterStart {
        do {
            let (code, exp) = try store.newCode(ttl: c.ttl)
            printCode(code, exp, service: record)
            print(HL("(Ctrl-C stops the service; for a new pairing code later, run islet-hostd pair in another terminal)", "（Ctrl-C 停止服务；之后要新的配对码，在另一个终端运行 islet-hostd pair）"))
        } catch { fail(HL("making a pairing code failed: \(error)", "生成配对码失败：\(error)")) }
    }
    let sigs = stopOnSignals(server, store)
    withExtendedLifetime(sigs) { dispatchMain() }
}

var cli = parseCLI()
// `serve` gets everything from its own command line (launchd passes it)
if cli.cmd != "serve" { cli = Agent.withInstalledOptions(cli) }
switch cli.cmd {
case "version", "--version", "-V":
    print(HL("islet-hostd \(hostdVersion) (protocol \(HostdWire.proto))", "islet-hostd \(hostdVersion)（协议 \(HostdWire.proto)）"))
case "check-listen":
    guard let spec = cli.rest.first, let (h, p) = ListenPolicy.parse(spec) else { usageExit() }
    switch ListenPolicy.check(host: h, port: p, interfaces: ListenPolicy.localInterfaces()) {
    case let .ok(host, port, kind):
        let k: String
        switch kind {
        case .loopback: k = HL("loopback address", "回环地址")
        case .tailscale(let i): k = HL("Tailscale address (interface \(i))", "Tailscale 地址（网卡 \(i)）")
        }
        let shown = host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
        print(HL("can listen on \(shown): \(k). This command only checks; it doesn't bind", "可以听 \(shown)：\(k)。这条命令只查，不 bind"))
    case .rejected(let why):
        print(HL("not listening on \(spec): \(why)", "不听 \(spec)：\(why)"))
        exit(1)
    }
case "serve":
    if cli.listen.isEmpty { runBackground(cli) }
    runServer(cli, specs: cli.listen, codeAfterStart: false)
case "install": installCommand(cli)
case "uninstall": uninstallCommand(cli)
case "status": statusCommand(cli)
case "up":
    var specs = cli.listen
    if specs.isEmpty {
        // Already running (usually in the background): a new code is all that is missing
        let store = openStore(cli)
        if let l = store.listening() {
            do {
                let (code, exp) = try store.newCode(ttl: cli.ttl)
                print(HL("islet-hostd is already running (process \(l.pid))", "islet-hostd 已经在跑了（进程 \(l.pid)）"))
                printCode(code, exp, service: l)
                exit(0)
            } catch { fail(HL("making a pairing code failed: \(error)", "生成配对码失败：\(error)")) }
        }
        let port = cli.port ?? HostdWire.defaultPort
        guard let a = ListenPlan.preferred(ListenPolicy.tailscaleAddresses(ListenPolicy.localInterfaces()).map(\.address)) else {
            fail(HL("no Tailscale address on this machine (100.64.0.0/10 on a utun interface): turn Tailscale on and sign in first. To try it locally only, use --listen 127.0.0.1:\(port)", "这台机器上没找到 Tailscale 地址（100.64.0.0/10，在 utun 网卡上）：先打开 Tailscale 并登录。只想在本机试，用 --listen 127.0.0.1:\(port)"))
        }
        specs = [ListenPlan.spec(a, port: port)]
    }
    runServer(cli, specs: specs, codeAfterStart: true)
case "pair":
    let store = openStore(cli)
    do {
        let (code, exp) = try store.newCode(ttl: cli.ttl)
        let l = store.listening()
        if cli.json {
            let f = ISO8601DateFormatter()
            let obj: [String: Any] = ["code": code, "expires": f.string(from: exp), "listen": l?.listen ?? []]
            let d = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
            print(String(decoding: d, as: UTF8.self))
        } else {
            printCode(code, exp, service: l)
        }
    } catch { fail(HL("making a pairing code failed: \(error)", "生成配对码失败：\(error)")) }
case "devices":
    let store = openStore(cli)
    let list = store.devices()
    if cli.json {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .iso8601
        // Token hashes are not printed
        struct Row: Encodable { let id, name: String; let created: Date; let lastSeen: Date?; let lastFrom: String? }
        let d = (try? e.encode(list.map { Row(id: $0.id, name: $0.name, created: $0.created, lastSeen: $0.lastSeen, lastFrom: $0.lastFrom) })) ?? Data("[]".utf8)
        print(String(decoding: d, as: UTF8.self))
    } else if list.isEmpty {
        print(HL("No paired devices yet", "还没有配对的设备"))
    } else {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        for d in list {
            let seen = d.lastSeen.map { f.string(from: $0) } ?? "-", from = d.lastFrom ?? "-"
            print(HL("\(d.id)  \(d.name)  paired \(f.string(from: d.created))  last seen \(seen) from \(from)",
                     "\(d.id)  \(d.name)  配对于 \(f.string(from: d.created))  最近 \(seen) 来自 \(from)"))
        }
    }
case "revoke":
    guard let which = cli.rest.first else { fail(HL("revoke needs a device ID (the first column of islet-hostd devices) or all", "revoke 要给设备号（islet-hostd devices 里第一列）或 all")) }
    let store = openStore(cli)
    do {
        let gone = try store.revoke(which)
        if gone.isEmpty { fail(which == "all" ? HL("no paired devices, nothing to revoke", "还没有配对的设备，没什么可吊销") : HL("no device ID \(which) (see islet-hostd devices)", "没有设备号 \(which)（islet-hostd devices 看）")) }
        for d in gone { print(HL("Revoked \(d.id)  \(d.name)", "吊销了 \(d.id)  \(d.name)")) }
        if store.listening() != nil { print(HL("The service is running: connections using these tokens close within 2 seconds", "服务在跑：用这些令牌的连接 2 秒内会断开")) }
    } catch { fail("\(error)") }
default:
    usageExit()
}
