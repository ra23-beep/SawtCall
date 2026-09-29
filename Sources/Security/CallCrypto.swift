import CryptoKit
import Foundation

/// Per-call key material fed into TRTC's payload private encryption (AES-256-GCM).
struct CallKeys {
    /// 32 ASCII chars = the 32-byte AES-256 key TRTC expects.
    let key: String
    /// 32-byte salt TRTC expects.
    let salt: Data
    /// Short code both people read aloud to detect a man-in-the-middle.
    let safetyCode: String
}

enum CallCryptoError: Error {
    case badPeerKey
}

/// Ephemeral X25519 key agreement per call: the key is derived on the two phones
/// and never leaves them, so Tencent's servers only ever relay encrypted audio.
enum CallCrypto {
    static func newKeyPair() -> Curve25519.KeyAgreement.PrivateKey {
        Curve25519.KeyAgreement.PrivateKey()
    }

    static func publicKeyString(_ key: Curve25519.KeyAgreement.PrivateKey) -> String {
        key.publicKey.rawRepresentation.base64EncodedString()
    }

    static func derive(
        myKey: Curve25519.KeyAgreement.PrivateKey,
        peerPublicKey: String,
        roomID: String,
        callerID: String,
        calleeID: String
    ) throws -> CallKeys {
        guard let raw = Data(base64Encoded: peerPublicKey),
              let peer = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw)
        else { throw CallCryptoError.badPeerKey }

        let secret = try myKey.sharedSecretFromKeyAgreement(with: peer)
        let info = "SawtCall/v1|\(roomID)|\(callerID)|\(calleeID)"
        let okm = secret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data(roomID.utf8),
            sharedInfo: Data(info.utf8),
            outputByteCount: 24 + 32 + 8
        )
        let bytes = okm.withUnsafeBytes { Data($0) }

        let key = Data(bytes[0..<24]).base64EncodedString() // 24 bytes -> 32 base64 chars
        let salt = Data(bytes[24..<56])
        let codeValue = bytes[56..<64].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) } % 1_000_000
        let digits = String(format: "%06llu", codeValue)
        let code = "\(digits.prefix(3)) \(digits.suffix(3))"

        return CallKeys(key: key, salt: salt, safetyCode: code)
    }
}
