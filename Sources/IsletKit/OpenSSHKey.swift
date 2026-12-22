import Crypto
import Foundation
import NIOSSH

/// OpenSSH private key file (openssh-key-v1) → a private key NIOSSH can use.
/// NIOSSH doesn't parse private key files (E14 report §2), so the app converts them itself.
/// Only ed25519 and ecdsa-sha2-nistp256 without a passphrase; a passphrase needs bcrypt_pbkdf, which CryptoKit doesn't have.
public enum OpenSSHKey {
    public enum ParseError: Error, CustomStringConvertible, Equatable {
        case notOpenSSHFormat
        case encrypted
        case unsupportedKeyType(String)
        case malformed(String)

        public var description: String {
            switch self {
            case .notOpenSSHFormat: return L("Not an OpenSSH private key file (it should start with -----BEGIN OPENSSH PRIVATE KEY-----)")
            case .encrypted: return L("This private key has a passphrase, and islet can't read passphrase-protected keys yet. Use a key without one, or use a password and let islet create its own key")
            case .unsupportedKeyType(let t): return L("Unsupported key type %@ (supported: ssh-ed25519, ecdsa-sha2-nistp256). For RSA, switch to an ed25519 key, or use a password and let islet create its own key", t)
            case .malformed(let w): return L("Malformed private key file (%@)", w)
            }
        }
    }

    /// The result stays in memory only; the caller makes sure it isn't printed or written to disk.
    public static func parse(_ bytes: Data) throws -> NIOSSHPrivateKey {
        let text = String(decoding: bytes, as: UTF8.self)
        guard text.contains("BEGIN OPENSSH PRIVATE KEY") else { throw ParseError.notOpenSSHFormat }
        let b64 = text.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("-----") }.joined()
        guard let raw = Data(base64Encoded: String(b64)) else { throw ParseError.malformed("base64") }
        let magic = Array("openssh-key-v1\0".utf8)
        guard raw.count > magic.count, Array(raw.prefix(magic.count)) == magic else { throw ParseError.malformed("magic") }
        var r = Reader(Array(raw.dropFirst(magic.count)))
        let cipher = try r.string(), kdf = try r.string()
        _ = try r.blob()
        guard cipher == "none", kdf == "none" else { throw ParseError.encrypted }
        guard try r.u32() == 1 else { throw ParseError.malformed(L("key count isn't 1")) }
        _ = try r.blob() // public key
        var p = Reader(try r.blob())
        let c1 = try p.u32(), c2 = try p.u32()
        guard c1 == c2 else { throw ParseError.malformed("checkint") }
        let type = try p.string()
        switch type {
        case "ssh-ed25519":
            _ = try p.blob() // 32-byte public key
            let sk = try p.blob() // seed(32) || public key(32)
            guard sk.count >= 32 else { throw ParseError.malformed(L("ed25519 length")) }
            return NIOSSHPrivateKey(ed25519Key: try Curve25519.Signing.PrivateKey(rawRepresentation: sk.prefix(32)))
        case "ecdsa-sha2-nistp256":
            _ = try p.string() // curve name
            _ = try p.blob() // public point
            var d = try p.blob() // mpint, may have a leading 0
            while d.count > 32, d.first == 0 { d.removeFirst() }
            guard d.count <= 32 else { throw ParseError.malformed(L("p256 length")) }
            let padded = [UInt8](repeating: 0, count: 32 - d.count) + d
            return NIOSSHPrivateKey(p256Key: try P256.Signing.PrivateKey(rawRepresentation: padded))
        default:
            throw ParseError.unsupportedKeyType(type)
        }
    }

    /// Creates a new ed25519 private key (for "sign in once with a password": this key is used from then on, DESIGN.md §11.2).
    /// Returns the bytes of an openssh-key-v1 file (no passphrase, goes to Keychain) and the line to add to `authorized_keys` on the other side
    public static func generateEd25519(comment: String) -> (privateFile: Data, publicLine: String) {
        let key = Curve25519.Signing.PrivateKey()
        return (serialize(ed25519: key, comment: comment), publicLine(ed25519: key, comment: comment))
    }

    /// `ssh-ed25519 AAAA… comment`
    public static func publicLine(ed25519 key: Curve25519.Signing.PrivateKey, comment: String) -> String {
        "ssh-ed25519 " + Data(publicBlob(key.publicKey.rawRepresentation)).base64EncodedString() + (comment.isEmpty ? "" : " " + comment)
    }

    /// The public key line of a private key file (shown in the UI, compared in tests)
    public static func publicLine(ofPrivateFile bytes: Data) throws -> String {
        let k = try parse(bytes)
        return String(openSSHPublicKey: k.publicKey)
    }

    static func publicBlob(_ pub: Data) -> [UInt8] {
        var w = Writer()
        w.string("ssh-ed25519")
        w.blob(Array(pub))
        return w.d
    }

    /// Writes openssh-key-v1 (cipher none, kdf none), the same format as `ssh-keygen -t ed25519 -N ''`
    public static func serialize(ed25519 key: Curve25519.Signing.PrivateKey, comment: String) -> Data {
        let pub = Array(key.publicKey.rawRepresentation)
        let seed = Array(key.rawRepresentation)
        var priv = Writer()
        let check = UInt32.random(in: 0 ... UInt32.max)
        priv.u32(check)
        priv.u32(check)
        priv.string("ssh-ed25519")
        priv.blob(pub)
        priv.blob(seed + pub)
        priv.string(comment)
        var pad: UInt8 = 1
        while priv.d.count % 8 != 0 {
            priv.d.append(pad)
            pad += 1
        }
        var w = Writer()
        w.d = Array("openssh-key-v1\0".utf8)
        w.string("none")
        w.string("none")
        w.blob([])
        w.u32(1)
        w.blob(publicBlob(Data(pub)))
        w.blob(priv.d)
        let b64 = Data(w.d).base64EncodedString()
        var lines: [String] = []
        var i = b64.startIndex
        while i < b64.endIndex {
            let j = b64.index(i, offsetBy: 70, limitedBy: b64.endIndex) ?? b64.endIndex
            lines.append(String(b64[i ..< j]))
            i = j
        }
        let text = "-----BEGIN OPENSSH PRIVATE KEY-----\n" + lines.joined(separator: "\n") + "\n-----END OPENSSH PRIVATE KEY-----\n"
        return Data(text.utf8)
    }

    struct Writer {
        var d: [UInt8] = []
        mutating func u32(_ v: UInt32) { d += [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        mutating func blob(_ b: [UInt8]) { u32(UInt32(b.count)); d += b }
        mutating func string(_ s: String) { blob(Array(s.utf8)) }
    }

    /// Same form as `ssh-keygen -lf`: `SHA256:` + base64 (without the trailing =)
    public static func fingerprint(_ key: NIOSSHPublicKey) -> String {
        let line = String(openSSHPublicKey: key)
        let parts = line.split(separator: " ")
        let blob = parts.count > 1 ? (Data(base64Encoded: String(parts[1])) ?? Data()) : Data()
        return "SHA256:" + Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    /// Name of the public key algorithm (ssh-ed25519 etc.)
    public static func algorithm(_ key: NIOSSHPublicKey) -> String {
        String(String(openSSHPublicKey: key).split(separator: " ").first ?? "?")
    }

    struct Reader {
        var d: [UInt8]
        var i = 0
        init(_ d: [UInt8]) { self.d = d }
        mutating func u32() throws -> UInt32 {
            guard i + 4 <= d.count else { throw ParseError.malformed(L("too short")) }
            defer { i += 4 }
            return UInt32(d[i]) << 24 | UInt32(d[i + 1]) << 16 | UInt32(d[i + 2]) << 8 | UInt32(d[i + 3])
        }
        mutating func blob() throws -> [UInt8] {
            let n = Int(try u32())
            guard n >= 0, i + n <= d.count else { throw ParseError.malformed(L("too short")) }
            defer { i += n }
            return Array(d[i ..< i + n])
        }
        mutating func string() throws -> String { String(decoding: try blob(), as: UTF8.self) }
    }
}
