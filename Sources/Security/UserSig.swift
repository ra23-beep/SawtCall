import CryptoKit
import Foundation

/// Generates a Tencent Cloud UserSig (TLS 2.0) on the device.
/// Fine for you and your friends; for a public app, generate it on a server instead.
enum UserSig {
    static func generate(sdkAppID: Int, secretKey: String, userID: String, expire: Int = 7 * 24 * 3600) -> String? {
        let time = Int(Date().timeIntervalSince1970)
        let content = "TLS.identifier:\(userID)\nTLS.sdkappid:\(sdkAppID)\nTLS.time:\(time)\nTLS.expire:\(expire)\n"
        let mac = HMAC<SHA256>.authenticationCode(
            for: Data(content.utf8),
            using: SymmetricKey(data: Data(secretKey.utf8))
        )
        let dict: [String: Any] = [
            "TLS.ver": "2.0",
            "TLS.identifier": userID,
            "TLS.sdkappid": sdkAppID,
            "TLS.expire": expire,
            "TLS.time": time,
            "TLS.sig": Data(mac).base64EncodedString(),
        ]
        guard let json = try? JSONSerialization.data(withJSONObject: dict),
              let compressed = zlibCompress(json)
        else { return nil }

        return compressed.base64EncodedString()
            .replacingOccurrences(of: "+", with: "*")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "=", with: "_")
    }

    /// Apple's `.zlib` is raw DEFLATE; Tencent expects a zlib stream, so add the header and Adler-32.
    private static func zlibCompress(_ data: Data) -> Data? {
        guard let deflated = try? (data as NSData).compressed(using: .zlib) as Data else { return nil }
        var out = Data([0x78, 0x9C])
        out.append(deflated)
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in data {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        let adler = (b << 16) | a
        out.append(contentsOf: [UInt8(adler >> 24), UInt8((adler >> 16) & 0xFF), UInt8((adler >> 8) & 0xFF), UInt8(adler & 0xFF)])
        return out
    }
}
