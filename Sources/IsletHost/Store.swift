import Crypto
import Foundation
import IsletWire
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// MARK: - 数据目录：配对码和已配对的设备
//
// 默认 ~/.local/state/islet-hostd（和 herdr-core 的 ~/.local/state/herdr-core 放在一起），目录 700，文件 600。
//   pairing.json  现在这个配对码：只存 SHA-256(盐 + 码)、到期时间、还能试几次。用一次就删
//   devices.json  已配对的设备：设备号、名字、令牌的 SHA-256、配对时间、最近一次连的时间和来源
//   lock          读改写之前先 flock，服务（多条连接）和命令行（pair、revoke）不会互相盖掉
// 令牌和配对码本身不落盘、不写日志：令牌只在配对成功那一次的回应里出现。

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

    static func defaultDir() -> URL {
        if let e = ProcessInfo.processInfo.environment["ISLET_HOSTD_STATE"], !e.isEmpty { return URL(fileURLWithPath: e) }
        let base = ProcessInfo.processInfo.environment["XDG_STATE_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? (NSHomeDirectory() + "/.local/state")
        return URL(fileURLWithPath: base).appendingPathComponent("islet-hostd")
    }

    init(dir: URL) throws {
        self.dir = dir
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // 已经存在的目录也收紧成 700
        chmod(dir.path, 0o700)
    }

    // MARK: 锁、读写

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

    /// 先写临时文件（600）再改名：写到一半断电也不会留下半个文件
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

    // MARK: 配对码

    /// 生成一个新的 6 位码（旧的作废）。返回码本身，只给命令行打印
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

    /// 用配对码换令牌。错了扣次数，扣到 0 作废；过期作废；对了马上删掉（只能用一次）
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

    // MARK: 令牌

    /// 令牌对得上就返回那台设备
    func authenticate(_ token: String) -> Device? {
        let h = Self.sha(token)
        var hit: Device?
        // 每一台都比一遍，不在找到时提前返回
        for d in devices() where Self.equal(d.tokenSHA256, h) { hit = d }
        return hit
    }

    /// 记下最近一次连的时间和来源（同一台一分钟内只写一次）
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

    /// 吊销：设备号或 all。返回删掉的
    func revoke(_ which: String) throws -> [Device] {
        try locked {
            let list = devices()
            let gone = which == "all" ? list : list.filter { $0.id == which }
            if gone.isEmpty { return [] }
            try write(list.filter { d in !gone.contains { $0.id == d.id } }, to: devicesURL)
            return gone
        }
    }

    // MARK: 服务在哪听（给 pair 命令打印用）

    struct Listening: Codable {
        var listen: [String]
        var pid: Int32
        var started: Date
        var hostd: String
    }

    func setListening(_ l: Listening?) { try? locked { try write(l, to: listenURL) } }

    /// 服务在跑就返回它在听的地址（记录里的进程还活着才算）
    func listening() -> Listening? {
        guard let l = read(Listening.self, listenURL), kill(l.pid, 0) == 0 || errno == EPERM else { return nil }
        return l
    }

    // MARK: 小工具

    static func sha(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 等长字符串按字节比，不提前返回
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

/// Foundation 里也有叫 write 的方法，这里明确用系统调用
@inline(__always)
func Darwin_write(_ fd: Int32, _ p: UnsafeRawPointer?, _ n: Int) -> Int {
    #if canImport(Darwin)
    return Darwin.write(fd, p, n)
    #else
    return Glibc.write(fd, p, n)
    #endif
}
