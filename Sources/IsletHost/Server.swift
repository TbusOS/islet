import Foundation
import IsletWire
#if canImport(Darwin)
import Darwin
#endif

// MARK: - Listening, one object per connection
//
//   accept ──> send banner ──> read one request line
//                            ├ pair    trade a pairing code for a token, reply, close
//                            ├ unpair  revoke itself, reply, close
//                            ├ auth    check the token, then only pings (the app uses it to see whether the host is still there)
//                            └ open    check the token, start a child (hc connect or sh -c command), then forward frames
// Each connection has one serial queue; the socket and the three pipes are non-blocking DispatchSources.
// Over 1 MiB buffered for the client, it stops reading the child's output (backpressure) until the buffer is down to 256 KiB.

func logLine(_ s: String) {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    FileHandle.standardError.write(Data("\(f.string(from: Date())) \(s)\n".utf8))
}

final class Server {
    let store: Store
    /// Looked up every time it is needed: as a background service it can run for weeks, and herdr-core may be
    /// installed or moved after it started
    private let makeInfo: () -> HostdHostInfo
    var info: HostdHostInfo { makeInfo() }
    let maxConns: Int
    let childEnv: [String: String]
    private let q = DispatchQueue(label: "hostd.server")
    /// Only touched on the main queue (start-up, AddressWatch, signal handlers)
    private var listeners: [(shown: String, src: DispatchSourceRead)] = []
    private var conns: [Int: Conn] = [:]
    private var nextID = 1
    private var devicesMTime: Date?
    private var watch: DispatchSourceTimer?
    var listening: [String] { listeners.map(\.shown) }

    init(store: Store, maxConns: Int, info makeInfo: @escaping () -> HostdHostInfo) {
        self.store = store
        self.makeInfo = makeInfo
        let info = makeInfo()
        self.maxConns = maxConns
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = env["HOME"] ?? info.home
        env["USER"] = env["USER"] ?? info.user
        env["LOGNAME"] = env["LOGNAME"] ?? info.user
        env["PATH"] = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        // The service's own variable isn't passed to children
        env["ISLET_HOSTD_STATE"] = nil
        childEnv = env
    }

    /// bind + listen. The address was already checked by ListenPolicy
    func listen(host: String, port: Int) throws {
        let v6 = host.contains(":")
        let fd = socket(v6 ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SpawnError.failed(HL("socket failed: \(String(cString: strerror(errno)))", "socket 失败：\(String(cString: strerror(errno)))")) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var rc: Int32
        if v6 {
            setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &one, socklen_t(MemoryLayout<Int32>.size))
            var a = sockaddr_in6()
            a.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            a.sin6_family = sa_family_t(AF_INET6)
            a.sin6_port = in_port_t(UInt16(port).bigEndian)
            let bare = host.split(separator: "%").first.map(String.init) ?? host
            inet_pton(AF_INET6, bare, &a.sin6_addr)
            rc = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
        } else {
            var a = sockaddr_in()
            a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            a.sin_family = sa_family_t(AF_INET)
            a.sin_port = in_port_t(UInt16(port).bigEndian)
            inet_pton(AF_INET, host, &a.sin_addr)
            rc = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        }
        guard rc == 0 else {
            let e = String(cString: strerror(errno))
            close(fd)
            throw SpawnError.failed(HL("can't listen on \(host):\(port): \(e) (port already in use?)", "听不了 \(host):\(port)：\(e)（端口被占了？）"))
        }
        guard Darwin.listen(fd, 64) == 0 else {
            close(fd)
            throw SpawnError.failed(HL("listen failed: \(String(cString: strerror(errno)))", "listen 失败：\(String(cString: strerror(errno)))"))
        }
        setNonBlocking(fd)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: q)
        src.setEventHandler { [weak self] in self?.acceptAll(fd) }
        // Close in the cancel handler: an accept may still be running on `q` when we cancel
        src.setCancelHandler { close(fd) }
        src.resume()
        let shown = v6 ? "[\(host)]:\(port)" : "\(host):\(port)"
        listeners.append((shown, src))
        logLine("在听 \(shown)")
    }

    func start() {
        devicesMTime = store.devicesMTime()
        // Revoking takes effect within 2 seconds: when the device list changes, close every connection whose token is no longer in it
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 2, repeating: 2)
        t.setEventHandler { [weak self] in self?.checkRevoked() }
        t.resume()
        watch = t
    }

    func stopListening() {
        for l in listeners { l.src.cancel() }
        listeners = []
    }

    var connectionCount: Int { q.sync { conns.count } }

    private func acceptAll(_ lfd: Int32) {
        while true {
            var ss = sockaddr_storage()
            var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let fd = withUnsafeMutablePointer(to: &ss) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(lfd, $0, &len) } }
            if fd < 0 { return }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            var serv = [CChar](repeating: 0, count: Int(NI_MAXSERV))
            _ = withUnsafePointer(to: &ss) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    getnameinfo($0, len, &host, socklen_t(host.count), &serv, socklen_t(serv.count), NI_NUMERICHOST | NI_NUMERICSERV)
                }
            }
            let peer = "\(String(cString: host)):\(String(cString: serv))"
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &one, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, Int32(IPPROTO_TCP), TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
            setNonBlocking(fd)
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            let id = nextID
            nextID += 1
            if conns.count >= maxConns {
                logLine("#\(id) \(peer) 连接太多（\(conns.count)），拒绝")
                var d = Data(HostdWire.banner(version: hostdVersion).utf8)
                d.append(HostdResponse(ok: false, err: .busy, msg: HL("islet-hostd on this machine already has \(conns.count) connections", "这台机器上的 islet-hostd 已经有 \(conns.count) 条连接了")).line())
                _ = d.withUnsafeBytes { Darwin_write(fd, $0.baseAddress, $0.count) }
                close(fd)
                continue
            }
            let c = Conn(id: id, fd: fd, peer: peer, server: self)
            conns[id] = c
            c.start()
        }
    }

    func remove(_ id: Int) {
        q.async { self.conns[id] = nil }
    }

    private func checkRevoked() {
        let m = store.devicesMTime()
        guard m != devicesMTime else { return }
        devicesMTime = m
        let ids = Set(store.devices().map(\.id))
        for c in conns.values { c.kickIfRevoked(ids) }
    }
}

final class Conn {
    let id: Int
    let fd: Int32
    let peer: String
    private unowned let server: Server
    private let q: DispatchQueue
    private var readSrc: DispatchSourceRead?
    private var writeSrc: DispatchSourceWrite?
    private var writeArmed = false
    private var readPaused = false
    private var out = Data()
    private var line = Data()
    private var framed = false
    private var decoder = FrameDecoder()
    private var lastRx = Date()
    private let started = Date()
    private var closed = false
    private var closeAfterFlush = false
    private var timer: DispatchSourceTimer?
    private var deviceID: String?
    private var what = "握手"  // l10n-ignore: what the connection is doing; log only

    // Child process
    private var child: Child?
    private var outSrc: DispatchSourceRead?
    private var errSrc: DispatchSourceRead?
    private var inSrc: DispatchSourceWrite?
    private var inArmed = false
    private var inBuf = Data()
    private var inEOF = false
    private var procSrc: DispatchSourceProcess?
    private var exitCode: Int32?
    private var outDone = false
    private var errDone = false
    private var outPaused = false
    private var bytesIn = 0
    private var bytesOut = 0
    /// The socket has two DispatchSources (read, write); its descriptor closes only after both are cancelled (in the cancel handler, see Apple's docs)
    private var fdUsers = 2

    init(id: Int, fd: Int32, peer: String, server: Server) {
        self.id = id
        self.fd = fd
        self.peer = peer
        self.server = server
        q = DispatchQueue(label: "hostd.conn.\(id)")
    }

    private func log(_ s: String) { logLine("#\(id) \(peer) \(s)") }

    func start() {
        q.async { [self] in
            let fd = self.fd
            let release: () -> Void = { [self] in
                fdUsers -= 1
                if fdUsers == 0 { close(fd) }
            }
            let r = DispatchSource.makeReadSource(fileDescriptor: fd, queue: q)
            r.setEventHandler { [weak self] in self?.readSocket() }
            r.setCancelHandler(handler: release)
            r.resume()
            readSrc = r
            let w = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: q)
            w.setEventHandler { [weak self] in self?.flush() }
            w.setCancelHandler(handler: release)
            writeSrc = w
            let t = DispatchSource.makeTimerSource(queue: q)
            t.schedule(deadline: .now() + 1, repeating: 1)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
            log("连上")
            send(Data(HostdWire.banner(version: hostdVersion).utf8))
        }
    }

    func kickIfRevoked(_ ids: Set<String>) {
        q.async { [self] in
            guard let d = deviceID, !ids.contains(d), !closed else { return }
            log("设备 \(d) 的令牌被吊销了，关掉这条连接（\(what)）")
            shutdown("令牌被吊销")
        }
    }

    private func tick() {
        guard !closed else { return }
        if !framed, Date().timeIntervalSince(started) > HostdWire.handshakeTimeout {
            shutdown("\(Int(HostdWire.handshakeTimeout)) 秒没完成握手")
        } else if framed, Date().timeIntervalSince(lastRx) > HostdWire.serverIdleLimit {
            shutdown("\(Int(HostdWire.serverIdleLimit)) 秒没收到客户端任何字节（心跳也没有）")
        }
    }

    // MARK: Socket

    private func readSocket() {
        var buf = [UInt8](repeating: 0, count: 65536)
        let n = read(fd, &buf, buf.count)
        if n > 0 {
            lastRx = Date()
            bytesIn += n
            received(Data(buf[0 ..< n]))
        } else if n == 0 {
            shutdown("客户端关了连接")
        } else if errno != EAGAIN, errno != EINTR {
            shutdown("读套接字出错：\(String(cString: strerror(errno)))")
        }
    }

    private func send(_ d: Data) {
        guard !closed else { return }
        out.append(d)
        bytesOut += d.count
        flush()
    }

    private func send(_ f: HostdFrame) { send(f.encoded()) }

    private func flush() {
        guard !closed else { return }
        while !out.isEmpty {
            let n = out.withUnsafeBytes { Darwin_write(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                out.removeFirst(n)
            } else if n < 0, errno == EINTR {
                continue
            } else if n < 0, errno == EAGAIN || errno == EWOULDBLOCK {
                if !writeArmed {
                    writeArmed = true
                    writeSrc?.resume()
                }
                return
            } else {
                shutdown("写套接字出错：\(String(cString: strerror(errno)))")
                return
            }
        }
        if writeArmed {
            writeArmed = false
            writeSrc?.suspend()
        }
        if outPaused, out.count < 256 * 1024 {
            outPaused = false
            outSrc?.resume()
            errSrc?.resume()
        }
        if closeAfterFlush { shutdown(nil) }
    }

    private func received(_ d: Data) {
        if framed {
            framedBytes(d)
            return
        }
        line.append(d)
        guard let nl = line.firstIndex(of: 0x0A) else {
            if line.count > HostdWire.maxRequestLine {
                reply(HostdResponse(ok: false, err: .badRequest, msg: HL("request too long", "请求太长")), thenClose: true)
            }
            return
        }
        let req = Data(line[line.startIndex ..< nl])
        let rest = Data(line[(nl + 1)...])
        line = Data()
        handle(req)
        if framed, !rest.isEmpty { framedBytes(rest) }
    }

    private func reply(_ r: HostdResponse, thenClose: Bool) {
        send(r.line())
        if thenClose {
            closeAfterFlush = true
            if out.isEmpty { shutdown(nil) }
        }
    }

    // MARK: Requests

    private func handle(_ raw: Data) {
        guard let r = try? JSONDecoder().decode(HostdRequest.self, from: raw) else {
            log("请求不是 JSON（\(raw.count) 字节）")
            reply(HostdResponse(ok: false, err: .badRequest, msg: HL("request not understood", "请求看不懂")), thenClose: true)
            return
        }
        guard r.v == HostdWire.proto else {
            log("协议代数 \(r.v)，这边是 \(HostdWire.proto)")
            reply(HostdResponse(ok: false, err: .badRequest, msg: HL("protocol generation mismatch: client \(r.v), islet-hostd \(HostdWire.proto). Upgrade both to the same version", "协议代数不对：客户端 \(r.v)，islet-hostd \(HostdWire.proto)。两边升级到同一版")), thenClose: true)
            return
        }
        log("请求 \(r.redacted)")
        let store = server.store
        let info = server.info
        switch r.op {
        case .pair:
            what = "配对"  // l10n-ignore: what the connection is doing; log only
            switch store.pair(code: r.code ?? "", deviceName: r.device ?? peer, from: peer) {
            case let .paired(token, d):
                log("配对成功：设备 \(d.id)「\(d.name)」")
                reply(HostdResponse(ok: true, token: token, device: d.id, host: info), thenClose: true)
            case let .failed(e, msg, left):
                log("配对失败：\(e.rawValue)\(left.map { "，还剩 \($0) 次" } ?? "")")
                reply(HostdResponse(ok: false, err: e, msg: msg, left: left), thenClose: true)
            }
        case .auth, .open, .unpair:
            guard let token = r.token, let d = store.authenticate(token) else {
                log("令牌不认")
                reply(HostdResponse(ok: false, err: .token, msg: HL("this machine doesn't recognize this token (revoked, or islet-hostd changed its data directory): run islet-hostd pair on that machine to pair again", "这台机器不认这个令牌（吊销了，或者 islet-hostd 换过数据目录）：在那台机器上运行 islet-hostd pair 重新配对")), thenClose: true)
                return
            }
            deviceID = d.id
            store.touch(d.id, from: peer)
            if r.op == .unpair {
                _ = try? store.revoke(d.id)
                log("设备 \(d.id) 吊销了自己")
                reply(HostdResponse(ok: true, device: d.id), thenClose: true)
                return
            }
            if r.op == .auth {
                what = "心跳（设备 \(d.id)）"  // l10n-ignore: what the connection is doing; log only
                framed = true
                reply(HostdResponse(ok: true, device: d.id, host: info), thenClose: false)
                return
            }
            let argv: [String]
            switch r.stream ?? .hc {
            case .hc:
                guard let hc = info.hc else {
                    reply(HostdResponse(ok: false, err: .noHC, msg: HL("herdr-core (hc) not found on this machine", "这台机器上没找到 herdr-core（hc）"), host: info), thenClose: true)
                    return
                }
                argv = [hc, "connect"]
                what = "hc connect（设备 \(d.id)）"  // l10n-ignore: what the connection is doing; log only
            case .exec:
                guard let cmd = r.cmd, !cmd.isEmpty else {
                    reply(HostdResponse(ok: false, err: .badRequest, msg: HL("exec without a command", "exec 没给命令")), thenClose: true)
                    return
                }
                argv = ["/bin/sh", "-c", cmd]
                what = "exec \(cmd.count) 字（设备 \(d.id)）"  // l10n-ignore: what the connection is doing; log only
            }
            do {
                let c = try spawnChild(argv: argv, cwd: info.home, env: server.childEnv)
                child = c
                log("起了子进程 \(c.pid)：\(what)")
                framed = true
                reply(HostdResponse(ok: true, device: d.id, host: info), thenClose: false)
                watchChild(c)
            } catch {
                log("起子进程失败：\(error)")
                reply(HostdResponse(ok: false, err: .spawn, msg: "\(error)"), thenClose: true)
            }
        }
    }

    // MARK: Framing

    private func framedBytes(_ d: Data) {
        let frames: [HostdFrame]
        do { frames = try decoder.push(d) } catch {
            shutdown("帧不对：\(error)")
            return
        }
        for f in frames {
            switch f {
            case .data(let b):
                guard child != nil, !inEOF else { continue }
                inBuf.append(b)
                flushChildIn()
            case .eof:
                inEOF = true
                flushChildIn()
            case .ping:
                send(.pong)
            default:
                break
            }
        }
    }

    // MARK: Child process

    private func watchChild(_ c: Child) {
        // Each pipe's descriptor is closed in the cancel handler of its own DispatchSource
        let o = DispatchSource.makeReadSource(fileDescriptor: c.stdout, queue: q)
        o.setEventHandler { [weak self] in self?.readChild(c.stdout, stderr: false) }
        o.setCancelHandler { close(c.stdout) }
        o.resume()
        outSrc = o
        let e = DispatchSource.makeReadSource(fileDescriptor: c.stderr, queue: q)
        e.setEventHandler { [weak self] in self?.readChild(c.stderr, stderr: true) }
        e.setCancelHandler { close(c.stderr) }
        e.resume()
        errSrc = e
        let w = DispatchSource.makeWriteSource(fileDescriptor: c.stdin, queue: q)
        w.setEventHandler { [weak self] in self?.flushChildIn() }
        w.setCancelHandler { close(c.stdin) }
        inSrc = w
        let p = DispatchSource.makeProcessSource(identifier: c.pid, eventMask: .exit, queue: q)
        p.setEventHandler { [weak self] in self?.childExited() }
        p.resume()
        procSrc = p
    }

    private func readChild(_ f: Int32, stderr: Bool) {
        var buf = [UInt8](repeating: 0, count: 65536)
        let n = read(f, &buf, buf.count)
        if n > 0 {
            let d = Data(buf[0 ..< n])
            send(stderr ? .stderr(d) : .data(d))
            if !outPaused, out.count > 1024 * 1024 {
                outPaused = true
                outSrc?.suspend()
                errSrc?.suspend()
            }
        } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
            if stderr {
                errDone = true
                cancelRead(&errSrc)
            } else {
                outDone = true
                cancelRead(&outSrc)
            }
            maybeFinish()
        }
    }

    private func cancelRead(_ s: inout DispatchSourceRead?) {
        guard let src = s else { return }
        if outPaused { src.resume() }
        src.cancel()
        s = nil
    }

    private func flushChildIn() {
        guard let c = child, c.stdin >= 0 else { return }
        while !inBuf.isEmpty {
            let n = inBuf.withUnsafeBytes { Darwin_write(c.stdin, $0.baseAddress, $0.count) }
            if n > 0 {
                inBuf.removeFirst(n)
            } else if n < 0, errno == EINTR {
                continue
            } else if n < 0, errno == EAGAIN {
                if !inArmed {
                    inArmed = true
                    inSrc?.resume()
                }
                // The child reads slowly: stop reading the socket for now (backpressure)
                if !readPaused, inBuf.count > 1024 * 1024 {
                    readPaused = true
                    readSrc?.suspend()
                }
                return
            } else {
                // The child closed its stdin: drop the data
                inBuf = Data()
                break
            }
        }
        if inArmed {
            inArmed = false
            inSrc?.suspend()
        }
        if readPaused {
            readPaused = false
            readSrc?.resume()
        }
        if inEOF { closeChildIn() }
    }

    /// Closes the child's stdin (the cancel handler closes the descriptor)
    private func closeChildIn() {
        guard let c = child, c.stdin >= 0 else { return }
        if let s = inSrc {
            if !inArmed { s.resume() }
            s.cancel()
            inSrc = nil
            inArmed = false
        }
        child = Child(pid: c.pid, stdin: -1, stdout: c.stdout, stderr: c.stderr)
    }

    private func childExited() {
        guard let c = child else { return }
        var st: Int32 = 0
        let r = waitpid(c.pid, &st, WNOHANG)
        guard r == c.pid else { return }
        // Swift has no WIFEXITED / WEXITSTATUS / WTERMSIG, so compute them as <sys/wait.h> defines them
        let sig = st & 0x7F
        exitCode = sig == 0 ? (st >> 8) & 0xFF : 128 + sig
        procSrc?.cancel()
        procSrc = nil
        log("子进程 \(c.pid) 退出，退出码 \(exitCode!)")
        maybeFinish()
    }

    private func maybeFinish() {
        guard let code = exitCode, outDone, errDone else { return }
        send(.exit(code))
        closeAfterFlush = true
        if out.isEmpty { shutdown(nil) }
    }

    // MARK: Closing

    private func shutdown(_ reason: String?) {
        guard !closed else { return }
        closed = true
        log("关闭（\(what)）：\(reason ?? "正常结束")，收 \(bytesIn) 字节，发 \(bytesOut) 字节")
        timer?.cancel()
        timer = nil
        if let r = readSrc {
            if readPaused { r.resume() }
            r.cancel()
        }
        readSrc = nil
        if let w = writeSrc {
            if !writeArmed { w.resume() }
            w.cancel()
        }
        writeSrc = nil
        if let c = child {
            // stdin is closed and so are our read ends of the output pipes: hc connect and the stats helper exit by themselves at end of input
            closeChildIn()
            cancelRead(&outSrc)
            cancelRead(&errSrc)
            if exitCode == nil {
                procSrc?.cancel()
                procSrc = nil
                reapLater(c.pid) { logLine($0) }
            }
            child = nil
        }
        server.remove(id)
    }
}
