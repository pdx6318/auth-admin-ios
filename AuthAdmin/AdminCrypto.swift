import Foundation
import CryptoKit

/// 授权后台加密工具（与客户端 / 安卓技能完全一致）：
/// - 卡密与清单签名：ECDSA P-256 + SHA-256，ASN.1 DER，Base64URL 无填充
/// - 上报校验：HMAC-SHA256 十六进制
enum AdminCrypto {
    static let base32Alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    /// X.509 SubjectPublicKeyInfo 前缀 + 未压缩公钥点(04||X||Y) = 91 字节
    private static let spkiPrefix = Data([
        0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01,
        0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00
    ])

    // MARK: 编码

    static func encodeB64Url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decodeB64Url(_ s: String) -> Data? {
        var cleaned = s.components(separatedBy: .whitespacesAndNewlines).joined()
        cleaned = cleaned.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while cleaned.count % 4 != 0 { cleaned.append("=") }
        return Data(base64Encoded: cleaned)
    }

    static func decodeB64(_ s: String) -> Data? {
        let cleaned = s.components(separatedBy: .whitespacesAndNewlines).joined()
        return Data(base64Encoded: cleaned)
    }

    static func encodeB64(_ data: Data) -> String {
        data.base64EncodedString()
    }

    static func hmacHex(key: String, message: String) -> String {
        let code = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: SymmetricKey(data: Data(key.utf8)))
        return code.map { String(format: "%02x", $0) }.joined()
    }

    static func hmacEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        if x.count != y.count { return false }
        var diff = 0
        for i in 0..<x.count { diff |= Int(x[i] ^ y[i]) }
        return diff == 0
    }

    static func randCardId(existing: Set<String>) -> String {
        var id = ""
        for _ in 0..<20 {
            id = ""
            for _ in 0..<6 {
                id.append(base32Alphabet[Int.random(in: 0..<base32Alphabet.count)])
            }
            if !existing.contains(id) { return id }
        }
        return id
    }

    // MARK: 密钥

    /// 从私钥备份（PKCS8 DER 的 Base64）导入私钥；若提供 pubB64 则校验公钥是否匹配
    static func importPrivateKey(privB64: String, expectedPubB64: String? = nil) -> P256.Signing.PrivateKey? {
        let trimmed = privB64.components(separatedBy: .whitespacesAndNewlines).joined()
        guard let der = Data(base64Encoded: trimmed), der.count >= 32 else { return nil }
        var candidates: [P256.Signing.PrivateKey] = []
        if let k = try? P256.Signing.PrivateKey(derRepresentation: der) {
            candidates.append(k)
        }
        let bytes = [UInt8](der)
        if bytes.count >= 68 {
            // PKCS8 P-256 结构里私钥标量位于 OCTET STRING (04 20) 之后
            for i in 0..<(bytes.count - 33) where bytes[i] == 0x04 && bytes[i + 1] == 0x20 {
                let raw = Data(bytes[(i + 2)..<(i + 34)])
                if let k = try? P256.Signing.PrivateKey(rawRepresentation: raw) {
                    if !candidates.contains(where: { $0.x963Representation == k.x963Representation }) {
                        candidates.append(k)
                    }
                    break
                }
            }
        }
        guard !candidates.isEmpty else { return nil }
        if let exp = expectedPubB64?.trimmingCharacters(in: .whitespacesAndNewlines), !exp.isEmpty {
            if let match = candidates.first(where: { spkiB64(for: $0.publicKey) == exp }) { return match }
            return nil // 私钥与公钥不匹配
        }
        return candidates[0]
    }

    /// 公钥 SPKI Base64（124 字符，与 App 内置 / kit-config.json 的 pubKeyB64 一致）
    static func spkiB64(for pub: P256.Signing.PublicKey) -> String {
        (spkiPrefix + pub.x963Representation).base64EncodedString()
    }

    static func publicKey(spkiB64: String) -> P256.Signing.PublicKey? {
        let cleaned = spkiB64.components(separatedBy: .whitespacesAndNewlines).joined()
        guard let der = Data(base64Encoded: cleaned), der.count >= 65 else { return nil }
        let raw = Data(der.suffix(65))
        guard raw.first == 0x04 else { return nil }
        return try? P256.Signing.PublicKey(x963Representation: raw)
    }

    // MARK: 签名 / 验签

    static func sign(_ message: String, key: P256.Signing.PrivateKey) -> String? {
        guard let sig = try? key.signature(for: Data(message.utf8)) else { return nil }
        return encodeB64Url(sig.derRepresentation)
    }

    static func verify(message: String, signatureB64Url: String, pub: P256.Signing.PublicKey) -> Bool {
        guard let sigData = decodeB64Url(signatureB64Url), sigData.count >= 8,
              let sig = try? P256.Signing.ECDSASignature(derRepresentation: sigData) else { return false }
        return pub.isValidSignature(sig, for: Data(message.utf8))
    }
}
