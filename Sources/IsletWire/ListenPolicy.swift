import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// MARK: - islet-hostd 能听哪些地址（DESIGN.md 11.6、第 22 节）
//
// 只许听回环（127.0.0.1、::1）和 Tailscale 的地址（100.64.0.0/10、fd7a:115c:a1e0::/48，而且要在 Tailscale 的虚拟网卡上）。
// 别的一律拒绝并说清为什么：服务的流量不另加密，靠 Tailscale 加密；听在别的网卡上，令牌和终端内容就是明文走局域网。

public enum ListenPolicy {
    /// 这台机器上的一个地址
    public struct Iface: Equatable, Sendable {
        public var name: String
        public var address: String
        public init(name: String, address: String) {
            self.name = name
            self.address = address
        }
    }

    public enum Kind: Equatable, Sendable {
        case loopback
        /// Tailscale 地址，在哪块网卡上
        case tailscale(iface: String)
    }

    public enum Verdict: Equatable, Sendable {
        case ok(host: String, port: Int, kind: Kind)
        case rejected(String)

        public var isOK: Bool {
            if case .ok = self { return true }
            return false
        }
    }

    static var rule: String { HL("islet-hostd only listens on 127.0.0.1, ::1, or this machine's own Tailscale address (100.64.0.0/10, fd7a:115c:a1e0::/48)", "islet-hostd 只听 127.0.0.1、::1，或这台机器自己的 Tailscale 地址（100.64.0.0/10、fd7a:115c:a1e0::/48）") }

    /// `127.0.0.1:47811`、`[::1]:47811`、`100.64.1.2`（不写端口用默认端口）
    public static func parse(_ s: String, defaultPort: Int = HostdWire.defaultPort) -> (host: String, port: Int)? {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("[") {
            guard let close = t.firstIndex(of: "]") else { return nil }
            let host = String(t[t.index(after: t.startIndex) ..< close])
            let rest = t[t.index(after: close)...]
            if rest.isEmpty { return (host, defaultPort) }
            guard rest.hasPrefix(":"), let p = Int(rest.dropFirst()) else { return nil }
            return (host, p)
        }
        // 只有一个冒号：地址:端口；多个冒号：没加方括号的 IPv6，整段是地址
        let colons = t.filter { $0 == ":" }.count
        if colons == 1 {
            let p = t.split(separator: ":", maxSplits: 1).map(String.init)
            guard p.count == 2, let port = Int(p[1]) else { return nil }
            return (p[0], port)
        }
        return t.isEmpty ? nil : (t, defaultPort)
    }

    /// 只看地址，不 bind。`interfaces` 是这台机器现在的地址表（测试时可以给假的）
    public static func check(host rawHost: String, port: Int, interfaces: [Iface]) -> Verdict {
        guard (1 ... 65535).contains(port) else { return .rejected(HL("port \(port) is not between 1 and 65535", "端口 \(port) 不在 1–65535 之间")) }
        let host = rawHost.lowercased() == "localhost" ? "127.0.0.1" : rawHost
        if let v4 = ipv4(host) {
            if v4 == [0, 0, 0, 0] {
                return .rejected(HL("0.0.0.0 means every interface on this machine: devices on the same Wi-Fi or LAN (and the internet, with a public address) can reach this port, and tokens and terminal content travel unencrypted, outside Tailscale. \(rule)", "0.0.0.0 是这台机器所有的网卡：同一个 Wi-Fi、局域网里的设备（有公网地址时还有公网）都能连到这个端口，令牌和终端内容不经过 Tailscale 加密，明文走网卡。\(rule)"))
            }
            if v4 == [127, 0, 0, 1] { return .ok(host: host, port: port, kind: .loopback) }
            if v4[0] == 127 { return .rejected(HL("\(host) is in the loopback range, but only 127.0.0.1 is accepted (\(rule))", "\(host) 是回环段，但只认 127.0.0.1（\(rule)）")) }
            if v4[0] == 100, (64 ... 127).contains(v4[1]) {
                return tailscale(host, port, interfaces)
            }
            return .rejected(HL("\(host) is neither a loopback nor a Tailscale address: listening on it lets any device on the same network connect, unencrypted. \(rule)", "\(host) 不是回环地址，也不是 Tailscale 地址：听在这上面，同一个网络里的设备都能连，流量不加密。\(rule)"))
        }
        if let v6 = ipv6(host) {
            if v6.allSatisfy({ $0 == 0 }) {
                return .rejected(HL(":: means every interface on this machine (IPv6): devices on the LAN and the internet can connect, unencrypted. \(rule)", ":: 是这台机器所有的网卡（IPv6）：局域网和公网的设备都能连，流量不加密。\(rule)"))
            }
            if v6 == [UInt8](repeating: 0, count: 15) + [1] { return .ok(host: host, port: port, kind: .loopback) }
            if Array(v6.prefix(6)) == [0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0] {
                return tailscale(host, port, interfaces)
            }
            return .rejected(HL("\(host) is neither a loopback nor a Tailscale address: any device on the same network could connect, unencrypted. \(rule)", "\(host) 不是回环地址，也不是 Tailscale 地址：同一个网络里的设备都能连，流量不加密。\(rule)"))
        }
        return .rejected(HL("\"\(rawHost)\" is not an IP address: a name may resolve to another interface, so only numeric addresses are accepted (localhost counts as 127.0.0.1). \(rule)", "「\(rawHost)」不是 IP 地址：名字可能解析到别的网卡上，只收写成数字的地址（localhost 当 127.0.0.1）。\(rule)"))
    }

    private static func tailscale(_ host: String, _ port: Int, _ ifaces: [Iface]) -> Verdict {
        let norm = canonical(host)
        guard let i = ifaces.first(where: { canonical($0.address) == norm }) else {
            return .rejected(HL("this machine has no address \(host) (see the addresses Tailscale gave it with `tailscale ip`; the address doesn't exist while Tailscale is off)", "这台机器上没有 \(host) 这个地址（Tailscale 现在给这台机器的地址用 `tailscale ip` 看；Tailscale 没开时这个地址不存在）"))
        }
        guard isTunnel(i.name) else {
            return .rejected(HL("\(host) is on interface \(i.name), not on Tailscale's virtual interface: 100.64.0.0/10 is also used for carrier-grade NAT, so this address may be on the carrier's network, unencrypted. \(rule)", "\(host) 在网卡 \(i.name) 上，不在 Tailscale 的虚拟网卡上：100.64.0.0/10 也是运营商级 NAT 用的段，这个地址可能就在运营商的网络里，流量不加密。\(rule)"))
        }
        return .ok(host: host, port: port, kind: .tailscale(iface: i.name))
    }

    /// Tailscale 的虚拟网卡：macOS 上是 utun 开头，Linux 上是 tailscale0
    public static func isTunnel(_ name: String) -> Bool { name.hasPrefix("utun") || name.hasPrefix("tailscale") }

    /// 这台机器上在 Tailscale 网卡上的 Tailscale 地址（`up` 不写 --listen 时用第一个 IPv4 的）
    public static func tailscaleAddresses(_ ifaces: [Iface]) -> [Iface] {
        ifaces.filter { i in
            guard isTunnel(i.name) else { return false }
            if let v4 = ipv4(i.address) { return v4[0] == 100 && (64 ... 127).contains(v4[1]) }
            if let v6 = ipv6(i.address) { return Array(v6.prefix(6)) == [0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0] }
            return false
        }
    }

    // MARK: 地址

    public static func ipv4(_ s: String) -> [UInt8]? {
        var a = in_addr()
        guard inet_pton(AF_INET, s, &a) == 1 else { return nil }
        return withUnsafeBytes(of: &a) { Array($0) }
    }

    public static func ipv6(_ s: String) -> [UInt8]? {
        // 去掉 %utun4 这种网卡后缀
        let bare = s.split(separator: "%", maxSplits: 1).first.map(String.init) ?? s
        var a = in6_addr()
        guard inet_pton(AF_INET6, bare, &a) == 1 else { return nil }
        return withUnsafeBytes(of: &a) { Array($0) }
    }

    static func canonical(_ s: String) -> String {
        if let v4 = ipv4(s) { return v4.map(String.init).joined(separator: ".") }
        if let v6 = ipv6(s) { return v6.map { String(format: "%02x", $0) }.joined() }
        return s.lowercased()
    }

    /// 这台机器现在的地址（getifaddrs，只读）
    public static func localInterfaces() -> [Iface] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var out: [Iface] = []
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            defer { p = cur.pointee.ifa_next }
            guard let sa = cur.pointee.ifa_addr else { continue }
            let fam = Int32(sa.pointee.sa_family)
            guard fam == AF_INET || fam == AF_INET6 else { continue }
            var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let len = socklen_t(fam == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
            guard getnameinfo(sa, len, &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let addr = String(cString: buf)
            out.append(Iface(name: String(cString: cur.pointee.ifa_name), address: addr))
        }
        return out
    }
}
