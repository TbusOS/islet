import Foundation

/// Settings of one host (the private key bytes are in the Keychain, not here).
/// Step 1 stored a single host without an id; since step 5 there can be several (host list in Settings). Old data still loads (defaults for missing fields).
public struct HostConfig: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case ssh, tailscale }
    /// Where the private key comes from: a key file the user picked, or the key islet made and installed on the host Mac after one password sign-in
    public enum KeySource: String, Codable, Sendable { case file, islet }

    public var id: String
    public var name: String
    public var kind: Kind
    public var ssh: SSHTarget
    /// Absolute path of hc on the host: a non-interactive SSH PATH doesn't include ~/.local/bin (since step 5 the Service check finds it)
    public var hcPath: String
    /// Host key fingerprint saved when it was first trusted (`SHA256:…`); nil = never connected
    public var fingerprint: String?
    /// Jump host (optional): SSH to it first, then reach the host through it (direct-tcpip)
    public var jump: JumpHost?
    public var keySource: KeySource
    /// Account name of the private key's Keychain item. Step 1 used the host name; hosts added since step 5 use the id, so renaming needn't move the key
    public var keyAccount: String
    /// Path of claude found by the Claude check; nil = assume the claude next to hc (as step 3 did)
    public var claudePath: String?
    /// Direct connection (`kind == .tailscale`): address and port of islet-hostd. The long-lived token is in the Keychain (account: keyAccount too)
    public var direct: DirectTarget?
    /// Direct connection: device ID islet-hostd gave when pairing (first column of `islet-hostd devices` on the host Mac, needed to revoke)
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

    /// Loads old data: step 1 saved no id, keySource or keyAccount. The Keychain item was stored under the host name then, so keyAccount is the host name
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

    /// Address of the direct connection (for old data, or when kind is ssh: the SSH address + default port)
    public var directTarget: DirectTarget { direct ?? DirectTarget(host: ssh.host) }

    /// Command run in the exec channel (the path is quoted: the home directory may contain spaces)
    public var serviceCommand: String { "\(ShellQuote.single(hcPath)) connect" }

    public var hostKeyPolicy: HostKeyPolicy {
        fingerprint.map { .pinned($0) } ?? .trustOnFirstUse
    }

    /// Address shown in the dock and Settings: `user@address:port` for SSH, plus “via JUMPHOST” if there is a jump host; `address:port` for a direct connection
    public var displayAddress: String {
        if kind == .tailscale { return directTarget.display }
        let base = "\(ssh.user)@\(ssh.host)\(ssh.port == 22 ? "" : ":\(ssh.port)")"
        guard let j = jump else { return base }
        return base + L(" via %@", j.ssh.host)
    }
}

/// Jump host: address, port, user and its own fingerprint. Signs in with the same private key as the host (DESIGN.md §21)
public struct JumpHost: Codable, Equatable, Sendable {
    public var ssh: SSHTarget
    public var fingerprint: String?

    public init(ssh: SSHTarget, fingerprint: String? = nil) {
        self.ssh = ssh
        self.fingerprint = fingerprint
    }

    public var hostKeyPolicy: HostKeyPolicy { fingerprint.map { .pinned($0) } ?? .trustOnFirstUse }
}

/// Single-quote escaping for sh: `it's` → `'it'\''s'`
public enum ShellQuote {
    public static func single(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
