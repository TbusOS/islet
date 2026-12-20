// islet-hostd：跑在那台 Mac（会话所在的主机）上的小服务，给 Tailscale 直连用（DESIGN.md 11.6、第 22 节）。
// islet 经 Tailscale 直连它的端口，第一次用 6 位配对码换长期令牌，之后凭令牌把一条连接接到 `hc connect`
// （和 SSH 那条路讲同一套协议），或者跑一条命令（读数助手、主机能力检测）。
//
// 用法：
//   islet-hostd up [--listen 地址:端口] [--hc 路径] [--state 目录]
//       前台跑服务，再生成一个配对码打出来。不写 --listen 就找这台机器的 Tailscale 地址、听 47811
//   islet-hostd serve --listen 地址:端口 [--listen …] [--hc 路径] [--state 目录] [--max-conns N]
//       只跑服务（以后 launchd 常驻用这个）
//   islet-hostd pair [--ttl 秒] [--json]     生成新的配对码（旧的作废），打出地址、端口、码
//   islet-hostd devices [--json]             列已配对的设备
//   islet-hostd revoke 设备号|all             吊销（连着的马上断）
//   islet-hostd check-listen 地址[:端口]      只查这个地址许不许听，不 bind
//   islet-hostd version
// 数据目录默认 ~/.local/state/islet-hostd（环境变量 ISLET_HOSTD_STATE 或 --state 改）。
import Foundation
import IsletWire
#if canImport(Darwin)
import Darwin
#endif

let hostdVersion = "0.1.0"

setvbuf(stdout, nil, _IOLBF, 0)
signal(SIGPIPE, SIG_IGN)

struct CLI {
    var cmd = ""
    var listen: [String] = []
    var hc: String?
    var state: String?
    var ttl: Double = HostdWire.codeTTL
    var json = false
    var maxConns = 64
    var rest: [String] = []
}

func usageExit() -> Never {
    print(HL("""
    islet-hostd \(hostdVersion): islet's Tailscale direct-connection service
      islet-hostd up [--listen address:port]     run the service in the foreground; print address, port and a 6-digit pairing code
      islet-hostd serve --listen address:port    run the service only
      islet-hostd pair [--ttl seconds] [--json]  make a new pairing code
      islet-hostd devices [--json]               list paired devices
      islet-hostd revoke deviceID|all            revoke
      islet-hostd check-listen address[:port]    only check whether this address may be listened on
    Listens only on 127.0.0.1, ::1 or this machine's Tailscale address. Data directory ~/.local/state/islet-hostd (change with --state)
    """, """
    islet-hostd \(hostdVersion)：islet 的 Tailscale 直连服务
      islet-hostd up [--listen 地址:端口]        前台跑服务，打出地址、端口和 6 位配对码
      islet-hostd serve --listen 地址:端口       只跑服务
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

/// 和 App 那边「服务」一步找 hc 的顺序一样（HostScripts.discover）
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

/// 查地址，不通过就说清为什么、退出（还没 bind）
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

func printCode(_ code: String, _ expires: Date, listen: [String]?) {
    print(HL("Pairing code  \(code.prefix(3)) \(code.suffix(3))", "配对码  \(code.prefix(3)) \(code.suffix(3))"))
    print(HL("              valid for \(Int(HostdWire.codeTTL / 60)) minutes (until \(fmtTime(expires))), single use, void after \(HostdWire.codeAttempts) wrong tries", "        \(Int(HostdWire.codeTTL / 60)) 分钟内有效（到 \(fmtTime(expires))），只能用一次，错 \(HostdWire.codeAttempts) 次作废"))
    if let l = listen, !l.isEmpty {
        for a in l {
            if let (h, p) = ListenPolicy.parse(a) {
                print(HL("Enter in islet: address \(h)  port \(p)", "在 islet 里填：地址 \(h)  端口 \(p)"))
            }
        }
    } else {
        print(HL("islet-hostd isn't running now: run islet-hostd up first", "islet-hostd 现在没在运行：先运行 islet-hostd up"))
    }
}

func runServer(_ c: CLI, specs: [String], codeAfterStart: Bool) -> Never {
    let store = openStore(c)
    let info = hostInfo(c)
    let server = Server(store: store, info: info, maxConns: c.maxConns)
    let addrs = specs.map(checked)
    for a in addrs {
        do { try server.listen(host: a.host, port: a.port) } catch { fail("\(error)") }
        if case .tailscale(let i) = a.kind { logLine("\(a.host) 是 Tailscale 地址（网卡 \(i)）") }
    }
    server.start()
    store.setListening(.init(listen: server.listening, pid: getpid(), started: Date(), hostd: hostdVersion))
    logLine("islet-hostd \(hostdVersion) 起来了：数据目录 \(store.dir.path)，hc \(info.hc ?? "没找到（会话接不上，先装 herdr-core）")，已配对 \(store.devices().count) 台")
    if codeAfterStart {
        do {
            let (code, exp) = try store.newCode(ttl: c.ttl)
            printCode(code, exp, listen: server.listening)
            print(HL("(Ctrl-C stops the service; for a new pairing code later, run islet-hostd pair in another terminal)", "（Ctrl-C 停止服务；之后要新的配对码，在另一个终端运行 islet-hostd pair）"))
        } catch { fail(HL("making a pairing code failed: \(error)", "生成配对码失败：\(error)")) }
    }
    var sigs: [DispatchSourceSignal] = []
    for s in [SIGINT, SIGTERM, SIGHUP] {
        signal(s, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: s, queue: .main)
        src.setEventHandler {
            logLine("收到信号 \(s)，停止：还有 \(server.connectionCount) 条连接")
            server.stopListening()
            store.setListening(nil)
            exit(0)
        }
        src.resume()
        sigs.append(src)
    }
    _ = sigs
    dispatchMain()
}

let cli = parseCLI()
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
    guard !cli.listen.isEmpty else { fail(HL("serve needs --listen address:port (127.0.0.1:\(HostdWire.defaultPort) or this machine's Tailscale address)", "serve 要给 --listen 地址:端口（127.0.0.1:\(HostdWire.defaultPort) 或这台机器的 Tailscale 地址）")) }
    runServer(cli, specs: cli.listen, codeAfterStart: false)
case "up":
    var specs = cli.listen
    if specs.isEmpty {
        let ts = ListenPolicy.tailscaleAddresses(ListenPolicy.localInterfaces())
        guard let a = ts.first(where: { ListenPolicy.ipv4($0.address) != nil }) ?? ts.first else {
            fail(HL("no Tailscale address on this machine (100.64.0.0/10 on a utun interface): turn Tailscale on and sign in first. To try it locally only, use --listen 127.0.0.1:\(HostdWire.defaultPort)", "这台机器上没找到 Tailscale 地址（100.64.0.0/10，在 utun 网卡上）：先打开 Tailscale 并登录。只想在本机试，用 --listen 127.0.0.1:\(HostdWire.defaultPort)"))
        }
        specs = [a.address.contains(":") ? "[\(a.address)]:\(HostdWire.defaultPort)" : "\(a.address):\(HostdWire.defaultPort)"]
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
            printCode(code, exp, listen: l?.listen)
        }
    } catch { fail(HL("making a pairing code failed: \(error)", "生成配对码失败：\(error)")) }
case "devices":
    let store = openStore(cli)
    let list = store.devices()
    if cli.json {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .iso8601
        // 不输出令牌哈希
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
