import CryptoKit
import Foundation

/// Group calls: the caller creates one random group key and hands it to each person who answers,
/// sealed with a pairwise X25519 key only that person can open. Tencent only relays sealed blobs.
enum GroupCallCrypto {
    static func newGroupKey() -> SymmetricKey {
        SymmetricKey(size: .bits256)
    }

    /// TRTC key/salt + a safety code every participant can compare.
    static func mediaKeys(groupKey: SymmetricKey, roomID: String) -> CallKeys {
        let okm = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: groupKey,
            salt: Data(roomID.utf8),
            info: Data("SawtGroup/v1/media|\(roomID)".utf8),
            outputByteCount: 24 + 32 + 8
        )
        let bytes = okm.withUnsafeBytes { Data($0) }
        let key = Data(bytes[0..<24]).base64EncodedString()
        let salt = Data(bytes[24..<56])
        let codeValue = bytes[56..<64].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) } % 1_000_000
        let digits = String(format: "%06llu", codeValue)
        return CallKeys(key: key, salt: salt, safetyCode: "\(digits.prefix(3)) \(digits.suffix(3))")
    }

    /// Caller side: seal the group key for one participant.
    static func seal(groupKey: SymmetricKey,
                     hostKey: Curve25519.KeyAgreement.PrivateKey,
                     memberPublicKey: String,
                     roomID: String,
                     memberID: String) throws -> String {
        let wrap = try wrappingKey(myKey: hostKey, peerPublicKey: memberPublicKey, roomID: roomID, memberID: memberID)
        let raw = groupKey.withUnsafeBytes { Data($0) }
        return try ChaChaPoly.seal(raw, using: wrap).combined.base64EncodedString()
    }

    /// Participant side: open the group key the caller sealed for me.
    static func open(sealed: String,
                     myKey: Curve25519.KeyAgreement.PrivateKey,
                     hostPublicKey: String,
                     roomID: String,
                     myID: String) throws -> SymmetricKey {
        guard let data = Data(base64Encoded: sealed) else { throw CallCryptoError.badPeerKey }
        let wrap = try wrappingKey(myKey: myKey, peerPublicKey: hostPublicKey, roomID: roomID, memberID: myID)
        let raw = try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: data), using: wrap)
        return SymmetricKey(data: raw)
    }

    private static func wrappingKey(myKey: Curve25519.KeyAgreement.PrivateKey,
                                    peerPublicKey: String,
                                    roomID: String,
                                    memberID: String) throws -> SymmetricKey {
        guard let raw = Data(base64Encoded: peerPublicKey),
              let peer = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw)
        else { throw CallCryptoError.badPeerKey }
        let secret = try myKey.sharedSecretFromKeyAgreement(with: peer)
        return secret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data(roomID.utf8),
            sharedInfo: Data("SawtGroup/v1/wrap|\(roomID)|\(memberID)".utf8),
            outputByteCount: 32
        )
    }
}
