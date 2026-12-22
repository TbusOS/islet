import Crypto
import Foundation
import IsletWire
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// MARK: - Data directory: the pairing code and the paired devices
//
// ~/.local/state/islet-hostd by default (next to herdr-core's ~/.local/state/herdr-core), directory 700, files 600.
//   pairing.json  the current pairing code: only SHA-256(salt + code), when it expires and how many tries are left. Deleted once used
//   devices.json  paired devices: device ID, name, SHA-256 of the token, when it was paired, when and from where it last connected
//   lock          flock before every read-modify-write, so the service (many connections) and the commands (pair, revoke) don't overwrite each other
//   listen.json   where the service listens (for `pair` and `status` to print)
//   service.lock  held by the running service; see serviceRunning()
// The token and the pairing code themselves are never written to disk or logged: the token appears only in the response to a successful pairing.

struct Device: Codable, Equatable {
    var id: String
    var name: String
    var tokenSHA256: String
    var created: Date
    var lastSeen: Date?
    var lastFrom: String?
}

struct Pairing: Codable, Equatable {
    var codeSHA256: String
    var salt: String
    var created: Date
    var expires: Date
    var left: Int
}

enum PairResult: Equatable {
    case paired(token: String, device: Device)
    case failed(HostdResponse.Err, msg: String, left: Int?)
}

final class Store {
    let dir: URL
    private var devicesURL: URL { dir.appendingPathComponent("devices.json") }
    private var pairingURL: URL { dir.appendingPathComponent("pairing.json") }
    private var lockURL: URL { dir.appendingPathComponent("lock") }
    private var listenURL: URL { dir.appendingPathComponent("listen.json") }
    private var serviceLockURL: URL { dir.appendingPathComponent("service.lock") }
    /// Held for as long as this process is the running service
    private var serviceLock: Int32 = -1

    static func defaultDir() -> URL {
        if let e = ProcessInfo.processInfo.environment["ISLET_HOSTD_STATE"], !e.isEmpty { return URL(fileURLWithPath: e) }
        let base = ProcessInfo.processInfo.environment["XDG_STATE_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? (NSHomeDirectory() + "/.local/state")
        return URL(fileURLWithPath: base).appendingPathComponent("islet-hostd")
    }

    init(dir: URL) throws {
        self.dir = dir
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Tighten an existing directory to 700 too
        chmod(dir.path, 0o700)
    }

    // MARK: Locking, reading, writing

    func locked<T>(_ body: () throws -> T) rethrows -> T {
        let fd = open(lockURL.path, O_RDWR | O_CREAT, 0o600)
        if fd >= 0 { flock(fd, LOCK_EX) }
        defer {
            if fd >= 0 {
                flock(fd, LOCK_UN)
                close(fd)
            }
        }
        return try body()
    }

    private static let enc: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let dec: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// Writes a temporary file (600) and renames it: losing power halfway never leaves half a file
    private func write<T: Encodable>(_ v: T?, to url: URL) throws {
        guard let v else {
            unlink(url.path)
            return
        }
        let data = try Self.enc.encode(v)
        let tmp = url.path + ".tmp.\(getpid())"
        unlink(tmp)
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw StoreError.io(HL("can't write \(tmp): \(String(cString: strerror(errno)))", "写不了 \(tmp)：\(String(cString: strerror(errno)))")) }
        let ok = data.withUnsafeBytes { p in Darwin_write(fd, p.baseAddress, p.count) == p.count }
        fsync(fd)
        close(fd)
        guard ok else {
            unlink(tmp)
            throw StoreError.io(HL("incomplete write to \(tmp)", "写 \(tmp) 没写完"))
        }
        guard rename(tmp, url.path) == 0 else { throw StoreError.io(HL("renaming \(tmp) failed: \(String(cString: strerror(errno)))", "改名 \(tmp) 失败：\(String(cString: strerror(errno)))")) }
    }

    private func read<T: Decodable>(_ t: T.Type, _ url: URL) -> T? {
        guard let d = FileManager.default.contents(atPath: url.path) else { return nil }
        return try? Self.dec.decode(t, from: d)
    }

    func devices() -> [Device] { read([Device].self, devicesURL) ?? [] }
    func devicesMTime() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: devicesURL.path))?[.modificationDate] as? Date
    }

    // MARK: Pairing code

    /// Makes a new 6-digit code (the old one becomes void). Returns the code itself, only for the command line to print
    func newCode(ttl: TimeInterval) throws -> (code: String, expires: Date) {
        var g = SystemRandomNumberGenerator()
        let code = String(format: "%06d", Int.random(in: 0 ... 999_999, using: &g))
        let salt = Self.randomHex(16)
        let now = Date()
        let p = Pairing(codeSHA256: Self.sha(salt + code), salt: salt, created: now, expires: now.addingTimeInterval(ttl),
                        left: HostdWire.codeAttempts)
        try locked { try write(p, to: pairingURL) }
        return (code, p.expires)
    }

    func pairingStatus() -> Pairing? { read(Pairing.self, pairingURL) }

    /// Exchanges a pairing code for a token. A wrong code costs a try, void at 0; an expired one is void; a correct one is deleted at once (single use)
    func pair(code raw: String, deviceName: String, from: String, now: Date = Date()) -> PairResult {
        locked {
            guard let p = read(Pairing.self, pairingURL) else {
                return .failed(.noCode, msg: HL("no pairing code on this machine right now: run islet-hostd pair in its terminal", "这台机器上现在没有配对码：在它的终端里运行 islet-hostd pair"), left: nil)
            }
            if now >= p.expires {
                try? write(Pairing?.none, to: pairingURL)
                return .failed(.expired, msg: HL("pairing code expired (valid for \(Int(HostdWire.codeTTL / 60)) minutes after it is made): run islet-hostd pair again", "配对码过期了（生成后 \(Int(HostdWire.codeTTL / 60)) 分钟内有效）：再运行一次 islet-hostd pair"), left: nil)
            }
            guard let code = HostdWire.normalizeCode(raw), Self.equal(Self.sha(p.salt + code), p.codeSHA256) else {
                var q = p
                q.left -= 1
                if q.left <= 0 {
                    try? write(Pairing?.none, to: pairingURL)
                    return .failed(.codeDead, msg: HL("pairing code entered wrong \(HostdWire.codeAttempts) times and is now void: run islet-hostd pair again for a new one", "配对码错了 \(HostdWire.codeAttempts) 次，已经作废：再运行一次 islet-hostd pair 拿新的"), left: 0)
                }
                try? write(q, to: pairingURL)
                return .failed(.wrongCode, msg: HL("wrong pairing code; \(q.left) tries left", "配对码不对，还能再试 \(q.left) 次"), left: q.left)
            }
            try? write(Pairing?.none, to: pairingURL)
            let token = "ih1_" + Self.randomBase64URL(32)
            let d = Device(id: Self.randomHex(4), name: String(deviceName.prefix(80)), tokenSHA256: Self.sha(token),
                           created: now, lastSeen: now, lastFrom: from)
            var list = devices()
            list.append(d)
            do { try write(list, to: devicesURL) } catch {
                return .failed(.spawn, msg: HL("saving the device list failed: \(error)", "存设备表失败：\(error)"), left: nil)
            }
            return .paired(token: token, device: d)
        }
    }

    // MARK: Token

    /// Returns the device whose token matches
    func authenticate(_ token: String) -> Device? {
        let h = Self.sha(token)
        var hit: Device?
        // Compare against every device instead of returning at the first match
        for d in devices() where Self.equal(d.tokenSHA256, h) { hit = d }
        return hit
    }

    /// Records when and from where a device last connected (at most one write a minute per device, plus one whenever the address changes)
    func touch(_ id: String, from: String, now: Date = Date()) {
        locked {
            var list = devices()
            guard let i = list.firstIndex(where: { $0.id == id }) else { return }
            if let l = list[i].lastSeen, now.timeIntervalSince(l) < 60, list[i].lastFrom == from { return }
            list[i].lastSeen = now
            list[i].lastFrom = from
            try? write(list, to: devicesURL)
        }
    }

    /// Revoke: a device ID or all. Returns the ones removed
    func revoke(_ which: String) throws -> [Device] {
        try locked {
            let list = devices()
            let gone = which == "all" ? list : list.filter { $0.id == which }
            if gone.isEmpty { return [] }
            try write(list.filter { d in !gone.contains { $0.id == d.id } }, to: devicesURL)
            return gone
        }
    }

    // MARK: Where the service listens (for the pair command to print)

    struct Listening: Codable {
        var listen: [String]
        var pid: Int32
        var started: Date
        var hostd: String
        /// Why `listen` is empty although this Mac has a Tailscale address (port in use …). nil = no address
        var problem: String?
    }

    func setListening(_ l: Listening?) { try? locked { try write(l, to: listenURL) } }

    /// The running service's record, or nil when no service runs. `listen` is empty while it waits for Tailscale
    func listening() -> Listening? {
        serviceRunning() ? read(Listening.self, listenURL) : nil
    }

    // MARK: Is the service running?
    //
    // The service holds an flock on service.lock. The kernel drops it when the process ends, however it ends.
    // Checking the recorded pid instead would go wrong after a restart, when that pid can belong to any program.

    /// Become the running service. false = another islet-hostd with this data directory already is
    func acquireService() -> Bool {
        if serviceLock >= 0 { return true }
        let fd = open(serviceLockURL.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return false
        }
        serviceLock = fd
        return true
    }

    func serviceRunning() -> Bool {
        if serviceLock >= 0 { return true }
        let fd = open(serviceLockURL.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if flock(fd, LOCK_SH | LOCK_NB) == 0 {
            flock(fd, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK
    }

    /// Every file this program keeps in the data directory (`uninstall --purge` deletes exactly these)
    var ownFiles: [URL] { [devicesURL, pairingURL, listenURL, lockURL, serviceLockURL] }

    // MARK: Helpers

    static func sha(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Compares strings of equal length byte by byte, without returning early
    static func equal(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var d: UInt8 = 0
        for i in 0 ..< x.count { d |= x[i] ^ y[i] }
        return d == 0
    }

    static func randomBytes(_ n: Int) -> [UInt8] {
        var g = SystemRandomNumberGenerator()
        return (0 ..< n).map { _ in UInt8.random(in: 0 ... 255, using: &g) }
    }

    static func randomHex(_ n: Int) -> String { randomBytes(n).map { String(format: "%02x", $0) }.joined() }

    static func randomBase64URL(_ n: Int) -> String {
        Data(randomBytes(n)).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

enum StoreError: Error, CustomStringConvertible {
    case io(String)
    var description: String {
        switch self { case .io(let s): return s }
    }
}

/// Foundation also has methods named write; this makes sure the system call is used
@inline(__always)
func Darwin_write(_ fd: Int32, _ p: UnsafeRawPointer?, _ n: Int) -> Int {
    #if canImport(Darwin)
    return Darwin.write(fd, p, n)
    #else
    return Glibc.write(fd, p, n)
    #endif
}
