import Foundation

/// 一台主机的设置（私钥字节另存钥匙串，不在这里）。
/// 第 1 步只存一台、没有 id；第 5 步起可以存几台（设置里的主机列表），老的存档照样读得出来（缺的字段用默认值）。
public struct HostConfig: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case ssh, tailscale }
    /// 私钥从哪来：用户选的私钥文件；或者用密码登录一次后，islet 自己生成、装到那台 Mac 上的那把
    public enum KeySource: String, Codable, Sendable { case file, islet }

    public var id: String
    public var name: String
    public var kind: Kind
    public var ssh: SSHTarget
    /// mini 上 hc 的绝对路径：非交互 SSH 的 PATH 里没有 ~/.local/bin（第 5 步起由「服务」那一步自己找）
    public var hcPath: String
    /// 首次信任后存下的主机指纹（`SHA256:…`）；nil 表示还没连过
    public var fingerprint: String?
    /// 跳板机（可选）：先 SSH 到它，再经它连到主机（direct-tcpip）
    public var jump: JumpHost?
    public var keySource: KeySource
    /// 钥匙串里私钥条目的账户名。第 1 步存的是主机名；第 5 步起新加的用 id，改名不用搬钥匙
    public var keyAccount: String
    /// 「Claude」那一步找到的 claude 路径；nil 时按 hc 旁边的 claude 猜（第 3 步的做法）
    public var claudePath: String?
    /// Tailscale 直连（`kind == .tailscale`）：islet-hostd 的地址和端口。长期令牌在钥匙串里（账户也是 keyAccount）
    public var direct: DirectTarget?
    /// Tailscale 直连：配对时 islet-hostd 给的设备号（那台 Mac 上 `islet-hostd devices` 第一列，吊销时用）
    public var deviceID: String?

    public init(id: String = UUID().uuidString, name: String, kind: Kind = .ssh, ssh: SSHTarget, hcPath: String,
                fingerprint: String? = nil, jump: JumpHost? = nil, keySource: KeySource = .file,
                keyAccount: String? = nil, claudePath: String? = nil, direct: DirectTarget? = nil, deviceID: String? = nil)
    {
        self.id = id
        self.name = name
        self.kind = kind
        self.ssh = ssh
        self.hcPath = hcPath
        self.fingerprint = fingerprint
        self.jump = jump
        self.keySource = keySource
        self.keyAccount = keyAccount ?? id
        self.claudePath = claudePath
        self.direct = direct
        self.deviceID = deviceID
    }

    enum CodingKeys: String, CodingKey {
        case id, name, kind, ssh, hcPath, fingerprint, jump, keySource, keyAccount, claudePath, direct, deviceID
    }

    /// 读老存档：第 1 步存的没有 id、keySource、keyAccount。钥匙串条目当时按主机名存，所以 keyAccount 取主机名
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .ssh
        ssh = try c.decode(SSHTarget.self, forKey: .ssh)
        hcPath = try c.decodeIfPresent(String.self, forKey: .hcPath) ?? "/Users/\(ssh.user)/.local/bin/hc"
        fingerprint = try c.decodeIfPresent(String.self, forKey: .fingerprint)
        jump = try c.decodeIfPresent(JumpHost.self, forKey: .jump)
        keySource = try c.decodeIfPresent(KeySource.self, forKey: .keySource) ?? .file
        let legacyID = try c.decodeIfPresent(String.self, forKey: .id)
        id = legacyID ?? "legacy-\(name)"
        keyAccount = try c.decodeIfPresent(String.self, forKey: .keyAccount) ?? name
        claudePath = try c.decodeIfPresent(String.self, forKey: .claudePath)
        direct = try c.decodeIfPresent(DirectTarget.self, forKey: .direct)
        deviceID = try c.decodeIfPresent(String.self, forKey: .deviceID)
    }

    /// Tailscale 直连的地址（老存档、或者 kind 是 ssh 时按 ssh 的地址 + 默认端口）
    public var directTarget: DirectTarget { direct ?? DirectTarget(host: ssh.host) }

    /// exec 通道里跑的命令（路径加引号：家目录里可能有空格）
    public var serviceCommand: String { "\(ShellQuote.single(hcPath)) connect" }

    public var hostKeyPolicy: HostKeyPolicy {
        fingerprint.map { .pinned($0) } ?? .trustOnFirstUse
    }

    /// 坞和设置里显示的地址：SSH 是 `用户@地址:端口`，有跳板机时后面加「经 跳板机」；直连是 `地址:端口`
    public var displayAddress: String {
        if kind == .tailscale { return directTarget.display }
        let base = "\(ssh.user)@\(ssh.host)\(ssh.port == 22 ? "" : ":\(ssh.port)")"
        guard let j = jump else { return base }
        return base + L(" via %@", j.ssh.host)
    }
}

/// 跳板机：地址、端口、用户和它自己的指纹。登录用和主机同一把私钥（DESIGN.md 21 节）
public struct JumpHost: Codable, Equatable, Sendable {
    public var ssh: SSHTarget
    public var fingerprint: String?

    public init(ssh: SSHTarget, fingerprint: String? = nil) {
        self.ssh = ssh
        self.fingerprint = fingerprint
    }

    public var hostKeyPolicy: HostKeyPolicy { fingerprint.map { .pinned($0) } ?? .trustOnFirstUse }
}

/// sh 的单引号转义：`it's` → `'it'\''s'`
public enum ShellQuote {
    public static func single(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
