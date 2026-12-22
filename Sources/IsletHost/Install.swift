import Foundation
import IsletWire
import ServiceManagement

// MARK: - install / uninstall / status: run in the background from login on (DESIGN.md §27)
//
// A LaunchAgent, not a LaunchDaemon: hc and claude live in the user's home, use the user's keychain and clipboard,
// and no administrator rights are needed. The price: it only runs after someone logs in to this Mac.
//
//   install    copy this program to ~/.local/bin, write the plist, (re)start it, print the address and a pairing code.
//              Running it again is the upgrade: paired devices stay paired
//   uninstall  stop it, delete the plist and the program. Paired devices are kept unless --purge
//   status     is it installed, running, listening, allowed in Login Items

enum Agent {
    static let label = "local.islet.hostd"
    static var home: String { NSHomeDirectory() }
    static var plist: String { "\(home)/Library/LaunchAgents/\(label).plist" }
    static var bin: String { "\(home)/.local/bin/islet-hostd" }
    static var log: String { "\(home)/Library/Logs/islet-hostd.log" }
    static var domain: String { "gui/\(getuid())" }
    static var target: String { "\(domain)/\(label)" }

    // MARK: Running launchctl

    @discardableResult
    static func launchctl(_ args: String...) -> (code: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, "\(error)") }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static var loaded: Bool { launchctl("print", target).code == 0 }

    /// Poll until `done` is true. false = timed out
    static func wait(_ seconds: Double, _ done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > end { return false }
            usleep(100_000)
        }
        return true
    }

    /// Stop the background service and wait until launchd has let go of it (bootout returns before that;
    /// a bootstrap right after it fails with error 5 or 37)
    static func unload() -> Bool {
        guard loaded else { return true }
        launchctl("bootout", target)
        return wait(15) { !loaded }
    }

    /// The person switched it off under System Settings > General > Login Items
    static var blockedInLoginItems: Bool {
        FileManager.default.fileExists(atPath: plist)
            && SMAppService.statusForLegacyPlist(at: URL(fileURLWithPath: plist)) == .requiresApproval
    }

    // MARK: Files

    static func plistData(_ c: CLI) throws -> Data {
        var args = [bin, "serve"]
        // --hc and --state are kept for the background service; paths made absolute (launchd starts it in /)
        if let h = c.hc { args += ["--hc", absolute(h)] }
        if let s = c.state ?? stateFromEnvironment { args += ["--state", absolute(s)] }
        if let p = c.port { args += ["--port", String(p)] }
        var env = [
            // launchd's PATH has only the system folders: hc and claude would not be found
            "PATH": "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "ISLET_HOSTD_LOG": log,
        ]
        if let t = ProcessInfo.processInfo.environment["ISLET_HOSTD_TEST_INTERFACES"] { env["ISLET_HOSTD_TEST_INTERFACES"] = t }
        let d: [String: Any] = [
            "Label": label,
            "ProgramArguments": args,
            "RunAtLoad": true,
            "KeepAlive": true,
            // Without it launchd throttles CPU and I/O (man launchd.plist), and this carries keystrokes
            "ProcessType": "Interactive",
            "EnvironmentVariables": env,
            "StandardOutPath": log,
            "StandardErrorPath": log,
        ]
        return try PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0)
    }

    /// Options the background service was installed with, for those not given this time: an upgrade keeps the port and
    /// folders, and `pair` or `status` look in the data directory the service really uses
    static func withInstalledOptions(_ c: CLI) -> CLI {
        guard let d = FileManager.default.contents(atPath: plist),
              let o = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any],
              let a = o["ProgramArguments"] as? [String] else { return c }
        func value(_ k: String) -> String? {
            guard let i = a.firstIndex(of: k), i + 1 < a.count else { return nil }
            return a[i + 1]
        }
        var c = c
        c.hc = c.hc ?? value("--hc")
        if stateFromEnvironment == nil { c.state = c.state ?? value("--state") }
        c.port = c.port ?? value("--port").flatMap(Int.init)
        return c
    }

    static var stateFromEnvironment: String? {
        ProcessInfo.processInfo.environment["ISLET_HOSTD_STATE"].flatMap { $0.isEmpty ? nil : $0 }
    }

    static func absolute(_ p: String) -> String {
        URL(fileURLWithPath: (p as NSString).expandingTildeInPath).standardizedFileURL.path
    }

    static func makeFolder(_ p: String) throws {
        try FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
    }

    /// The path of the program that is running now
    static func ownPath() -> String {
        var n: UInt32 = 0
        _NSGetExecutablePath(nil, &n)
        var b = [CChar](repeating: 0, count: Int(n))
        _NSGetExecutablePath(&b, &n)
        return URL(fileURLWithPath: String(cString: b)).resolvingSymlinksInPath().path
    }

    /// Copy next to the target, then rename: a running old copy keeps its file, and there is never half a program
    static func placeBinary() throws {
        let from = ownPath()
        if from == URL(fileURLWithPath: bin).resolvingSymlinksInPath().path { return }
        try makeFolder((bin as NSString).deletingLastPathComponent)
        let tmp = bin + ".new.\(getpid())"
        unlink(tmp)
        try FileManager.default.copyItem(atPath: from, toPath: tmp)
        chmod(tmp, 0o755)
        guard rename(tmp, bin) == 0 else {
            let e = String(cString: strerror(errno))
            unlink(tmp)
            throw StoreError.io(HL("can't write \(bin): \(e)", "写不了 \(bin)：\(e)"))
        }
    }
}

// MARK: - Commands

func installCommand(_ c: CLI) -> Never {
    if getuid() == 0 { fail(HL("don't use sudo: the service runs as you, not as root", "不要用 sudo：这个服务以你自己的身份跑，不用 root")) }
    if !c.listen.isEmpty { fail(HL("install takes no --listen: the background service follows this machine's Tailscale address by itself", "install 不接受 --listen：后台服务自己跟着这台机器的 Tailscale 地址走")) }
    let store = openStore(c)
    let upgrade = Agent.loaded
    // A copy started by hand holds the data directory; launchd's copy would wait behind it forever
    if !upgrade, store.serviceRunning() {
        let pid = store.listening().map { HL(" (process \($0.pid))", "（进程 \($0.pid)）") } ?? ""
        fail(HL("islet-hostd is already running in another terminal\(pid). Stop it there with Ctrl-C, then run this again", "islet-hostd 正在另一个终端里跑\(pid)。先在那边按 Ctrl-C 停掉，再运行一次"))
    }
    do {
        let data = try Agent.plistData(c)
        guard Agent.unload() else { fail(HL("the old service didn't stop within 15 seconds; try again", "旧的服务 15 秒没停下来，再试一次")) }
        try Agent.placeBinary()
        try Agent.makeFolder((Agent.plist as NSString).deletingLastPathComponent)
        try Agent.makeFolder((Agent.log as NSString).deletingLastPathComponent)
        try data.write(to: URL(fileURLWithPath: Agent.plist), options: .atomic)
        chmod(Agent.plist, 0o644)
    } catch { fail(HL("installing failed: \(error)", "安装没成：\(error)")) }

    Agent.launchctl("enable", Agent.target)
    let r = Agent.launchctl("bootstrap", Agent.domain, Agent.plist)
    print(HL("islet-hostd \(hostdVersion) \(upgrade ? "upgraded" : "installed"): \(Agent.bin)", "islet-hostd \(hostdVersion) \(upgrade ? "升级好了" : "装好了")：\(Agent.bin)"))
    if Agent.blockedInLoginItems {
        print(blockedText())
        exit(1)
    }
    if r.code != 0 {
        // No desktop session for this user (installing over SSH while nobody is logged in)
        print(HL("It could not be started now (launchctl: \(r.out)). It starts by itself the next time you log in to this Mac's desktop", "现在起不来（launchctl：\(r.out)）。下次登录这台 Mac 的桌面时它会自己起来"))
        exit(1)
    }
    guard Agent.wait(10, { store.serviceRunning() }) else {
        fail(HL("it was started but isn't running after 10 seconds. See \(Agent.log)", "起了，但 10 秒后还没在跑。看日志 \(Agent.log)"))
    }
    // Give it a moment to find the address and listen
    _ = Agent.wait(4) { store.listening()?.listen.isEmpty == false }
    print(HL("It runs in the background and starts again at every login", "它在后台跑，以后每次登录都会自动起来"))
    if findHC(c.hc) == nil {
        print(HL("\nherdr-core (hc) isn't installed on this Mac yet; islet needs it to keep sessions running:\n  curl -fsSL https://releases.herdr.dev/core/install.sh | sh", "\n这台 Mac 上还没装 herdr-core（hc），islet 靠它让会话一直跑着：\n  curl -fsSL https://releases.herdr.dev/core/install.sh | sh"))
    }
    print("")
    let paired = store.devices().count
    if paired > 0 {
        printListening(store.listening())
        print(HL("\(paired) paired device(s) stay paired. To add another one: islet-hostd pair", "已配对的 \(paired) 台不用重新配对。要再加一台：islet-hostd pair"))
        exit(0)
    }
    do {
        let (code, exp) = try store.newCode(ttl: c.ttl)
        printCode(code, exp, service: store.listening())
    } catch { fail(HL("making a pairing code failed: \(error)", "生成配对码失败：\(error)")) }
    exit(0)
}

func uninstallCommand(_ c: CLI) -> Never {
    let had = FileManager.default.fileExists(atPath: Agent.plist) || Agent.loaded
    guard Agent.unload() else { fail(HL("the service didn't stop within 15 seconds; try again", "服务 15 秒没停下来，再试一次")) }
    if had {
        unlink(Agent.plist)
        unlink(Agent.bin)
        print(HL("Uninstalled. Running sessions belong to herdr-core and keep going", "卸载了。正在跑的会话归 herdr-core 管，不受影响"))
    } else {
        // A copy someone put there by hand is theirs to delete
        print(HL("The background service wasn't installed", "后台服务本来就没装"))
    }
    let store = openStore(c)
    if c.purge {
        if store.serviceRunning() { fail(HL("another islet-hostd is running in a terminal: stop it, then run --purge again", "还有一个 islet-hostd 在终端里跑：先停掉，再运行一次 --purge")) }
        for f in store.ownFiles { unlink(f.path) }
        rmdir(store.dir.path)
        unlink(Agent.log)
        unlink(Agent.log + ".old")
        print(HL("Paired devices and logs are deleted", "已配对的设备和日志也删了"))
    } else if !store.devices().isEmpty {
        print(HL("\(store.devices().count) paired device(s) are kept for the next install; add --purge to delete them", "已配对的 \(store.devices().count) 台留着，下次装上还能用；要一起删加 --purge"))
    }
    exit(0)
}

func blockedText() -> String {
    HL("It is switched off in Login Items, so macOS won't start it. Turn on \"islet-hostd\" under System Settings > General > Login Items & Extensions, then run this again", "它在「登录项」里被关掉了，macOS 不让它起来。到 系统设置 → 通用 → 登录项与扩展 打开 islet-hostd，再运行一次")
}

func printListening(_ l: Store.Listening?) {
    guard let l else {
        print(HL("Not running", "没在运行"))
        return
    }
    if l.listen.isEmpty, let p = l.problem {
        print(HL("Running, but \(p). It tries again every \(Int(AddressWatch.interval)) seconds", "在跑，但是\(p)。每 \(Int(AddressWatch.interval)) 秒再试一次"))
        return
    }
    if l.listen.isEmpty {
        print(HL("Running, waiting for Tailscale: this Mac has no Tailscale address now. Turn Tailscale on and it starts listening within \(Int(AddressWatch.interval)) seconds", "在跑，在等 Tailscale：这台 Mac 现在没有 Tailscale 地址。打开 Tailscale，\(Int(AddressWatch.interval)) 秒内它就开始听"))
        return
    }
    for a in l.listen {
        if let (h, p) = ListenPolicy.parse(a) { print(HL("Enter in islet: address \(h)  port \(p)", "在 islet 里填：地址 \(h)  端口 \(p)")) }
    }
}

func statusCommand(_ c: CLI) -> Never {
    let store = openStore(c)
    let installed = FileManager.default.fileExists(atPath: Agent.plist)
    let blocked = Agent.blockedInLoginItems
    let l = store.listening()
    let ok = l?.listen.isEmpty == false
    if c.json {
        let o: [String: Any] = [
            "installed": installed, "loaded": Agent.loaded, "blockedInLoginItems": blocked, "running": l != nil,
            "listen": l?.listen ?? [], "problem": l?.problem ?? "", "pid": l.map { Int($0.pid) } ?? 0, "runningVersion": l?.hostd ?? "", "version": hostdVersion,
            "hc": findHC(c.hc) ?? "", "devices": store.devices().count,
        ]
        let d = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        print(String(decoding: d, as: UTF8.self))
        exit(ok ? 0 : 1)
    }
    printListening(l)
    if let l, l.hostd != hostdVersion {
        print(HL("Running version \(l.hostd), this program is \(hostdVersion): run islet-hostd install to restart it", "在跑的是 \(l.hostd)，这个程序是 \(hostdVersion)：运行 islet-hostd install 换成新的"))
    }
    if blocked {
        print(blockedText())
    } else if installed {
        print(HL("Starts at login: yes", "登录时自动起：是"))
    } else {
        print(HL("Starts at login: no (islet-hostd install turns it on)", "登录时自动起：否（islet-hostd install 打开）"))
    }
    print("herdr-core: \(findHC(c.hc) ?? HL("not found", "没找到"))")
    print(HL("Paired devices: \(store.devices().count)", "已配对：\(store.devices().count) 台"))
    if installed { print(HL("Log: \(Agent.log)", "日志：\(Agent.log)")) }
    exit(ok ? 0 : 1)
}
