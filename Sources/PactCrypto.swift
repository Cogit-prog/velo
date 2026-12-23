import CryptoKit
import Foundation

/// Velo Pact, part 1: who is who, and sealed letters. Only Apple's CryptoKit is used; no cryptography is invented here.
/// An address IS the public signing key, so nobody (a relay included) can swap the key behind an address.
struct PactIdentity {
    let sign: Curve25519.Signing.PrivateKey
    let agree: Curve25519.KeyAgreement.PrivateKey
    var address: String { PactAddress.make(sign.publicKey.rawRepresentation) }
    /// Key for this Mac's own saved Pact data
    var diskKey: SymmetricKey { HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: sign.rawRepresentation + agree.rawRepresentation), info: Data("velo-pact/1/disk".utf8), outputByteCount: 32) }

    init() { sign = .init(); agree = .init() }
    init?(raw: Data) {
        guard raw.count == 64, let s = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw.prefix(32)), let a = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw.suffix(32)) else { return nil }
        sign = s; agree = a
    }

    private struct Locked: Codable { var enclave: Data?; var peer: Data?; var box: Data?; var plain: Data? }
    /// Loads the identity, or makes one. On Macs with a Secure Enclave the file can only be opened on this same Mac, so a stolen backup is useless.
    /// Returns nil when a file exists but cannot be opened: a new identity must never silently replace the old one.
    static func load(from file: URL) -> PactIdentity? {
        let info = Data("velo-pact/1/identity".utf8)
        if FileManager.default.fileExists(atPath: file.path) {
            guard let d = try? Data(contentsOf: file), let l = try? JSONDecoder().decode(Locked.self, from: d) else { return nil }
            if let p = l.plain { return PactIdentity(raw: p) }
            guard let e = l.enclave, let peer = l.peer, let box = l.box,
                  let k = try? SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: e), let pub = try? P256.KeyAgreement.PublicKey(rawRepresentation: peer),
                  let ss = try? k.sharedSecretFromKeyAgreement(with: pub), let sb = try? ChaChaPoly.SealedBox(combined: box),
                  let raw = try? ChaChaPoly.open(sb, using: ss.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: info, outputByteCount: 32)) else { return nil }
            return PactIdentity(raw: raw)
        }
        let me = PactIdentity(), raw = me.sign.rawRepresentation + me.agree.rawRepresentation
        var l = Locked(plain: raw)
        if SecureEnclave.isAvailable, let k = try? SecureEnclave.P256.KeyAgreement.PrivateKey() {
            let once = P256.KeyAgreement.PrivateKey()
            if let ss = try? once.sharedSecretFromKeyAgreement(with: k.publicKey),
               let box = try? ChaChaPoly.seal(raw, using: ss.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: info, outputByteCount: 32)) {
                l = Locked(enclave: k.dataRepresentation, peer: once.publicKey.rawRepresentation, box: box.combined)
            }
        }
        guard let d = try? JSONEncoder().encode(l), PactFile.write(d, to: file) else { return nil }
        return me
    }
}

enum PactFile {
    /// Writes a file only its owner can read (never readable by others, not even for a moment)
    @discardableResult static func write(_ d: Data, to f: URL) -> Bool {
        let fm = FileManager.default, tmp = f.appendingPathExtension("new")
        try? fm.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.removeItem(at: tmp)
        guard fm.createFile(atPath: tmp.path, contents: d, attributes: [.posixPermissions: 0o600]) else { return false }
        return rename(tmp.path, f.path) == 0
    }
}

/// "velo1" + base32(public key + 3 check bytes): one mistyped letter is noticed
enum PactAddress {
    private static let letters = Array("abcdefghijklmnopqrstuvwxyz234567")
    private static func check(_ key: Data) -> Data { Data(SHA256.hash(data: Data("velo-pact/1/address".utf8) + key).prefix(3)) }
    static func make(_ key: Data) -> String {
        var out = "velo1", acc = 0, bits = 0
        for b in key + check(key) { acc = (acc << 8) | Int(b); bits += 8; while bits >= 5 { out.append(letters[(acc >> (bits - 5)) & 31]); bits -= 5 }; acc &= (1 << bits) - 1 }
        return out          // 35 bytes = exactly 56 letters
    }
    static func key(_ address: String) -> Curve25519.Signing.PublicKey? {
        guard address.hasPrefix("velo1"), address.utf8.count == 61 else { return nil }
        var acc = 0, bits = 0; var d = Data()
        for c in address.dropFirst(5) {
            guard let v = letters.firstIndex(of: c) else { return nil }
            acc = (acc << 5) | v; bits += 5
            if bits >= 8 { d.append(UInt8((acc >> (bits - 8)) & 255)); bits -= 8 }; acc &= (1 << bits) - 1
        }
        guard d.count == 35, d.suffix(3) == check(d.prefix(32)) else { return nil }
        return try? Curve25519.Signing.PublicKey(rawRepresentation: d.prefix(32))
    }
    static func short(_ a: String) -> String { a.count > 16 ? "\(a.prefix(9))…\(a.suffix(4))" : a }
    /// Both people see the same six groups of digits: read them to each other to be sure nobody sits in between
    static func safety(_ a: String, _ b: String) -> String {
        var h = Data([a, b].sorted().joined(separator: "|").utf8)
        for _ in 0..<5200 { h = Data(SHA512.hash(data: Data("velo-pact/1/safety".utf8) + h)) }
        return (0..<6).map { i in String(format: "%05d", h[(i * 5)..<(i * 5 + 5)].reduce(0) { ($0 << 8 | Int($1)) % 100_000 }) }.joined(separator: " ")
    }
}

/// Bytes plus the author's signature. The exact bytes that were signed travel along, so there is nothing to re-encode or misread.
struct PactSigned: Codable, Equatable {
    var by: String; var bytes: Data; var sig: Data
    static func make<T: Encodable>(_ v: T, use: String, by me: PactIdentity) -> PactSigned? {
        guard let b = try? JSONEncoder().encode(v), let s = try? me.sign.signature(for: Data("velo-pact/1/\(use)\u{0}".utf8) + b) else { return nil }
        return PactSigned(by: me.address, bytes: b, sig: s)
    }
    /// The content, only if the signature is really from `by` and was made for this use
    func open<T: Decodable>(_ t: T.Type, use: String) -> T? {
        guard let k = PactAddress.key(by), k.isValidSignature(sig, for: Data("velo-pact/1/\(use)\u{0}".utf8) + bytes) else { return nil }
        return try? JSONDecoder().decode(t, from: bytes)
    }
}

/// Public card: lets a friend seal letters for this address
struct PactCard: Codable, Equatable { var address: String; var agree: Data; var name: String; var ts: Double }

enum PactSeal {
    private static let suite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly
    private struct Box: Codable { var k: Data; var c: Data }
    /// Padded to one of a few fixed sizes (the length gives little away) and sealed with HPKE (RFC 9180). The sender's name is inside, not outside.
    static func seal(_ m: PactSigned, for card: PactCard) -> Data? {
        guard var body = try? JSONEncoder().encode(m), let pub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: card.agree) else { return nil }
        body.append(0x0A); var size = 2048; while size < body.count { size *= 2 }
        body.append(Data(repeating: 0x20, count: size - body.count))
        guard var s = try? HPKE.Sender(recipientKey: pub, ciphersuite: suite, info: Data("velo-pact/1/seal|\(card.address)".utf8)), let c = try? s.seal(body) else { return nil }
        let e = JSONEncoder(); e.outputFormatting = .withoutEscapingSlashes          // escaped slashes would make the size wobble
        return try? e.encode(Box(k: s.encapsulatedKey, c: c))
    }
    static func open(_ d: Data, me: PactIdentity) -> PactSigned? {
        guard let b = try? JSONDecoder().decode(Box.self, from: d),
              var r = try? HPKE.Recipient(privateKey: me.agree, ciphersuite: suite, info: Data("velo-pact/1/seal|\(me.address)".utf8), encapsulatedKey: b.k), let p = try? r.open(b.c) else { return nil }
        return try? JSONDecoder().decode(PactSigned.self, from: p)
    }
}
