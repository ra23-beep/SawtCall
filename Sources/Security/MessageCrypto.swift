import CryptoKit
import Foundation

typealias IdentityPrivateKey = Curve25519.KeyAgreement.PrivateKey
typealias IdentityPublicKey = Curve25519.KeyAgreement.PublicKey

/// Long-term identity keys. The private key never leaves this device's Keychain;
/// the public key is published in the Chat profile (selfSignature) so friends can encrypt to us.
final class KeyDirectory {
    static let prefix = "sawt1:"

    private(set) var myID = ""
    private(set) var myKey = IdentityPrivateKey()
    private var keys: [String: IdentityPublicKey] = [:]
    /// Users whose key differs from the one we saw before (possible new phone — or an attack).
    private(set) var changed: Set<String> = []

    func load(for userID: String) {
        myID = userID
        keys = [:]
        changed = []
        let tag = "identity.\(userID)"
        if let stored = Keychain.get(tag),
           let raw = Data(base64Encoded: stored),
           let key = try? IdentityPrivateKey(rawRepresentation: raw) {
            myKey = key
        } else {
            let key = IdentityPrivateKey()
            Keychain.set(key.rawRepresentation.base64EncodedString(), for: tag)
            myKey = key
        }
        keys[userID] = myKey.publicKey
    }

    var myPublicString: String {
        Self.prefix + myKey.publicKey.rawRepresentation.base64EncodedString()
    }

    func key(for id: String) -> IdentityPublicKey? {
        if let key = keys[id] { return key }
        // Fall back to the key we pinned last time (works offline).
        guard let pinned = UserDefaults.standard.string(forKey: pinKey(id)),
              let raw = Data(base64Encoded: pinned),
              let key = try? IdentityPublicKey(rawRepresentation: raw)
        else { return nil }
        keys[id] = key
        return key
    }

    func hasFreshKey(_ id: String) -> Bool { keys[id] != nil }

    /// Trust on first use: remember the first key we see, flag it if it ever changes.
    func record(signature: String?, for id: String) {
        guard let signature, signature.hasPrefix(Self.prefix) else { return }
        record(publicKey: String(signature.dropFirst(Self.prefix.count)), for: id)
    }

    /// Returns true when this is a key we didn't have before (new or changed).
    @discardableResult
    func record(publicKey b64: String?, for id: String) -> Bool {
        guard id != myID, let b64,
              let raw = Data(base64Encoded: b64),
              let key = try? IdentityPublicKey(rawRepresentation: raw)
        else { return false }
        let normalized = raw.base64EncodedString()
        let pinned = UserDefaults.standard.string(forKey: pinKey(id))
        if let pinned, pinned != normalized {
            changed.insert(id)
        }
        UserDefaults.standard.set(normalized, forKey: pinKey(id))
        keys[id] = key
        return pinned != normalized
    }

    var myPublicB64: String { myKey.publicKey.rawRepresentation.base64EncodedString() }

    func acknowledgeChange(_ id: String) { changed.remove(id) }

    /// 30-digit number both friends see identically; compare it in person to rule out interception.
    func safetyNumber(with id: String) -> String? {
        guard let peer = key(for: id) else { return nil }
        let mine = myKey.publicKey.rawRepresentation
        let theirs = peer.rawRepresentation
        let ordered = myID < id ? mine + theirs : theirs + mine
        let hash = Array(SHA256.hash(data: ordered))
        return (0..<6).map { i -> String in
            let chunk = hash[(i * 5)..<(i * 5 + 5)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            return String(format: "%05llu", chunk % 100_000)
        }
        .joined(separator: " ")
    }

    private func pinKey(_ id: String) -> String { "pin.\(myID).\(id)" }
}

/// Encrypted message envelope. `keys` holds the per-message content key wrapped for every recipient
/// (including the sender, so our own history stays readable).
struct Envelope: Codable {
    var v = 1
    let s: String
    let epk: String
    let keys: [String: String]
    let ct: String
    var spk: String?      // sender's identity public key, so recipients never depend on a stale profile
}

/// Plain (unencrypted) public-key announcement used to bootstrap encryption. Public keys aren't secret.
struct KeyAnnounce: Codable {
    var sawtkey = 1
    let pk: String
    var req: Bool?
}

enum MessageCryptoError: Error {
    case notForMe, badFormat, unknownSender
}

enum MessageCrypto {
    static func seal(_ plaintext: Data, myID: String, myKey: IdentityPrivateKey,
                     recipients: [String: IdentityPublicKey]) throws -> Envelope {
        let contentKey = SymmetricKey(size: .bits256)
        let ephemeral = IdentityPrivateKey()
        let epk = ephemeral.publicKey.rawRepresentation

        var wrapped: [String: String] = [:]
        for (id, pub) in recipients {
            let s1 = try ephemeral.sharedSecretFromKeyAgreement(with: pub)
            let s2 = try myKey.sharedSecretFromKeyAgreement(with: pub)
            let wrapKey = derive(s1, s2, epk: epk, sender: myID, recipient: id)
            let raw = contentKey.withUnsafeBytes { Data($0) }
            guard let box = try AES.GCM.seal(raw, using: wrapKey).combined else { throw MessageCryptoError.badFormat }
            wrapped[id] = box.base64EncodedString()
        }
        guard let ct = try AES.GCM.seal(plaintext, using: contentKey, authenticating: aad(myID)).combined
        else { throw MessageCryptoError.badFormat }
        var env = Envelope(s: myID, epk: epk.base64EncodedString(), keys: wrapped, ct: ct.base64EncodedString())
        env.spk = myKey.publicKey.rawRepresentation.base64EncodedString()
        return env
    }

    static func open(_ env: Envelope, myID: String, myKey: IdentityPrivateKey,
                     senderKey: IdentityPublicKey) throws -> Data {
        guard let wrappedB64 = env.keys[myID],
              let wrapped = Data(base64Encoded: wrappedB64),
              let epk = Data(base64Encoded: env.epk),
              let ct = Data(base64Encoded: env.ct)
        else { throw MessageCryptoError.notForMe }
        let ephemeral = try IdentityPublicKey(rawRepresentation: epk)
        let s1 = try myKey.sharedSecretFromKeyAgreement(with: ephemeral)
        let s2 = try myKey.sharedSecretFromKeyAgreement(with: senderKey)
        let wrapKey = derive(s1, s2, epk: epk, sender: env.s, recipient: myID)
        let raw = try AES.GCM.open(AES.GCM.SealedBox(combined: wrapped), using: wrapKey)
        let contentKey = SymmetricKey(data: raw)
        return try AES.GCM.open(AES.GCM.SealedBox(combined: ct), using: contentKey, authenticating: aad(env.s))
    }

    /// Encrypts an attachment with its own random key (returned so it can travel inside the envelope).
    static func sealFile(_ data: Data) throws -> (blob: Data, key: String) {
        let key = SymmetricKey(size: .bits256)
        guard let blob = try AES.GCM.seal(data, using: key).combined else { throw MessageCryptoError.badFormat }
        return (blob, key.withUnsafeBytes { Data($0) }.base64EncodedString())
    }

    static func openFile(_ blob: Data, key: String) throws -> Data {
        guard let raw = Data(base64Encoded: key) else { throw MessageCryptoError.badFormat }
        return try AES.GCM.open(AES.GCM.SealedBox(combined: blob), using: SymmetricKey(data: raw))
    }

    private static func derive(_ s1: SharedSecret, _ s2: SharedSecret, epk: Data,
                               sender: String, recipient: String) -> SymmetricKey {
        var ikm = s1.withUnsafeBytes { Data($0) }
        ikm.append(s2.withUnsafeBytes { Data($0) })
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: ikm),
            salt: epk,
            info: Data("SawtMsg/v1|\(sender)|\(recipient)".utf8),
            outputByteCount: 32
        )
    }

    private static func aad(_ sender: String) -> Data { Data("SawtMsg/v1|\(sender)".utf8) }
}
