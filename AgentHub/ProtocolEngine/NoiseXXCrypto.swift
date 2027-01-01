import CryptoKit
import Foundation

enum NoiseXXError: LocalizedError {
    case invalidState(String)
    case malformedMessage(String)
    case cryptoFailure(String)
    case nonceExhausted

    var errorDescription: String? {
        switch self {
        case .invalidState(let msg): return "Noise 状态异常：\(msg)"
        case .malformedMessage(let msg): return "Noise 消息格式异常：\(msg)"
        case .cryptoFailure(let msg): return "Noise 加解密失败：\(msg)"
        case .nonceExhausted: return "Noise Nonce 已耗尽"
        }
    }
}

/// 纯 Swift + Apple CryptoKit 实现的 Noise_XX_25519_AESGCM_SHA256 传输态（无状态 nonce 索引）
struct NoiseTransport: Sendable {
    private let sendKey: Data
    private let recvKey: Data

    init(sendKey: Data, recvKey: Data) {
        self.sendKey = sendKey
        self.recvKey = recvKey
    }

    func encrypt(nonce: UInt64, plaintext: Data) throws -> Data {
        try NoiseXXPrimitives.aeadEncrypt(key: sendKey, nonce: nonce, ad: Data(), plaintext: plaintext)
    }

    func decrypt(nonce: UInt64, ciphertext: Data) throws -> Data {
        try NoiseXXPrimitives.aeadDecrypt(key: recvKey, nonce: nonce, ad: Data(), ciphertextWithTag: ciphertext)
    }
}

/// Noise Protocol Framework Rev 34 — Noise_XX_25519_AESGCM_SHA256 发起方（Initiator）实现
/// 零第三方依赖，仅依赖系统内置 CryptoKit（iOS 13+）
final class NoiseXXInitiator {
    private static let protocolName = "Noise_XX_25519_AESGCM_SHA256"

    private let localStatic: Curve25519.KeyAgreement.PrivateKey
    private var localEphemeral: Curve25519.KeyAgreement.PrivateKey?
    private var remoteEphemeral: Curve25519.KeyAgreement.PublicKey?
    private var remoteStatic: Curve25519.KeyAgreement.PublicKey?

    private var h: Data
    private var ck: Data
    private var cipherKey: Data?
    private var cipherNonce: UInt64 = 0
    private var step: Int = 0

    init(localStatic: Curve25519.KeyAgreement.PrivateKey = Curve25519.KeyAgreement.PrivateKey()) {
        self.localStatic = localStatic
        // InitializeSymmetric(protocol_name): len == 28 <= 32, zero-pad to 32 bytes
        var nameBytes = Data(Self.protocolName.utf8)
        if nameBytes.count < 32 {
            nameBytes.append(Data(repeating: 0, count: 32 - nameBytes.count))
        } else if nameBytes.count > 32 {
            nameBytes = NoiseXXPrimitives.sha256(nameBytes)
        }
        self.h = nameBytes
        self.ck = nameBytes
        // MixHash(prologue = "")
        self.h = NoiseXXPrimitives.sha256(self.h)
    }

    /// Message 1: -> e (32 bytes public key + cleartext payload)
    func writeMessage1(payload: Data = Data()) throws -> Data {
        guard step == 0 else {
            throw NoiseXXError.invalidState("期望 step 0，实际 \(step)")
        }
        let e = Curve25519.KeyAgreement.PrivateKey()
        localEphemeral = e
        let ePub = e.publicKey.rawRepresentation
        mixHash(ePub)
        let encPayload = try encryptAndHash(payload)
        var out = Data()
        out.append(ePub)
        out.append(encPayload)
        step = 1
        return out
    }

    /// Message 2: <- e, ee, s, es (returns decrypted handshake payload)
    func readMessage2(_ message: Data) throws -> Data {
        guard step == 1 else {
            throw NoiseXXError.invalidState("期望 step 1，实际 \(step)")
        }
        guard let e = localEphemeral else {
            throw NoiseXXError.invalidState("缺少本地临时密钥")
        }
        // 32 (re) + 48 (encrypted rs) + 16 (min encrypted payload tag) = 96 bytes minimum
        guard message.count >= 32 + 48 + 16 else {
            throw NoiseXXError.malformedMessage("Msg2 长度不足（\(message.count) 字节）")
        }

        let bytes = Data(message)
        let reBytes = Data(bytes.prefix(32))
        let re: Curve25519.KeyAgreement.PublicKey
        do {
            re = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: reBytes)
        } catch {
            throw NoiseXXError.malformedMessage("无效的远端临时公钥：\(error.localizedDescription)")
        }
        remoteEphemeral = re
        mixHash(reBytes)

        // ee: DH(e, re)
        let ee = try NoiseXXPrimitives.dh(privateKey: e, publicKey: re)
        mixKey(ee)

        // s: encrypted 32-byte static public key + 16-byte GCM tag = 48 bytes
        let encRs = Data(bytes.dropFirst(32).prefix(48))
        let rsBytes = try decryptAndHash(encRs)
        let rs: Curve25519.KeyAgreement.PublicKey
        do {
            rs = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: rsBytes)
        } catch {
            throw NoiseXXError.malformedMessage("无效的远端静态公钥：\(error.localizedDescription)")
        }
        remoteStatic = rs

        // es: Initiator uses DH(e, rs)
        let es = try NoiseXXPrimitives.dh(privateKey: e, publicKey: rs)
        mixKey(es)

        // payload
        let encPayload = Data(bytes.dropFirst(80))
        let payload = try decryptAndHash(encPayload)

        step = 2
        return payload
    }

    /// Message 3: -> s, se (48 bytes encrypted static pub + encrypted payload)
    func writeMessage3(payload: Data = Data()) throws -> Data {
        guard step == 2 else {
            throw NoiseXXError.invalidState("期望 step 2，实际 \(step)")
        }
        guard let re = remoteEphemeral else {
            throw NoiseXXError.invalidState("缺少远端临时公钥")
        }

        // s: EncryptAndHash(s.pub)
        let encS = try encryptAndHash(localStatic.publicKey.rawRepresentation)

        // se: Initiator uses DH(s, re)
        let se = try NoiseXXPrimitives.dh(privateKey: localStatic, publicKey: re)
        mixKey(se)

        // payload
        let encPayload = try encryptAndHash(payload)

        var out = Data()
        out.append(encS)
        out.append(encPayload)
        step = 3
        return out
    }

    /// Split() -> (c1 = initiator->responder sendKey, c2 = responder->initiator recvKey)
    func intoTransport() throws -> NoiseTransport {
        guard step == 3 else {
            throw NoiseXXError.invalidState("握手未完成（step=\(step)）")
        }
        let (k1, k2) = NoiseXXPrimitives.hkdf2(chainingKey: ck, inputKeyMaterial: Data())
        return NoiseTransport(sendKey: k1, recvKey: k2)
    }

    // MARK: - SymmetricState helpers

    private func mixHash(_ data: Data) {
        var combined = Data(capacity: h.count + data.count)
        combined.append(h)
        combined.append(data)
        h = NoiseXXPrimitives.sha256(combined)
    }

    private func mixKey(_ ikm: Data) {
        let (newCK, tempK) = NoiseXXPrimitives.hkdf2(chainingKey: ck, inputKeyMaterial: ikm)
        ck = newCK
        cipherKey = tempK
        cipherNonce = 0
    }

    private func encryptAndHash(_ plaintext: Data) throws -> Data {
        let ciphertext: Data
        if let key = cipherKey {
            if cipherNonce == UInt64.max { throw NoiseXXError.nonceExhausted }
            ciphertext = try NoiseXXPrimitives.aeadEncrypt(
                key: key,
                nonce: cipherNonce,
                ad: h,
                plaintext: plaintext
            )
            cipherNonce += 1
        } else {
            ciphertext = plaintext
        }
        mixHash(ciphertext)
        return ciphertext
    }

    private func decryptAndHash(_ ciphertext: Data) throws -> Data {
        let plaintext: Data
        if let key = cipherKey {
            if cipherNonce == UInt64.max { throw NoiseXXError.nonceExhausted }
            plaintext = try NoiseXXPrimitives.aeadDecrypt(
                key: key,
                nonce: cipherNonce,
                ad: h,
                ciphertextWithTag: ciphertext
            )
            cipherNonce += 1
        } else {
            plaintext = ciphertext
        }
        mixHash(ciphertext)
        return plaintext
    }
}

enum NoiseXXPrimitives {
    static func sha256(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    static func hmacSHA256(key: Data, data: Data) -> Data {
        let mac = HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key))
        return Data(mac)
    }

    static func hkdf2(chainingKey: Data, inputKeyMaterial: Data) -> (Data, Data) {
        let tempKey = hmacSHA256(key: chainingKey, data: inputKeyMaterial)
        let output1 = hmacSHA256(key: tempKey, data: Data([0x01]))
        var input2 = Data(capacity: output1.count + 1)
        input2.append(output1)
        input2.append(0x02)
        let output2 = hmacSHA256(key: tempKey, data: input2)
        return (output1, output2)
    }

    static func dh(
        privateKey: Curve25519.KeyAgreement.PrivateKey,
        publicKey: Curve25519.KeyAgreement.PublicKey
    ) throws -> Data {
        do {
            let shared = try privateKey.sharedSecretFromKeyAgreement(with: publicKey)
            return shared.withUnsafeBytes { Data($0) }
        } catch {
            throw NoiseXXError.cryptoFailure("X25519 DH 失败：\(error.localizedDescription)")
        }
    }

    /// Noise Rev 34 §12.1: AESGCM 96-bit nonce = 4 zero bytes + 8-byte BIG-ENDIAN counter
    static func makeAESGCMNonce(_ nonce: UInt64) throws -> AES.GCM.Nonce {
        var bytes = Data(repeating: 0, count: 4)
        var be = nonce.bigEndian
        withUnsafeBytes(of: &be) { bytes.append(contentsOf: $0) }
        do {
            return try AES.GCM.Nonce(data: bytes)
        } catch {
            throw NoiseXXError.cryptoFailure("无效 AES-GCM Nonce")
        }
    }

    static func aeadEncrypt(key: Data, nonce: UInt64, ad: Data, plaintext: Data) throws -> Data {
        let aesNonce = try makeAESGCMNonce(nonce)
        do {
            let box = try AES.GCM.seal(
                plaintext,
                using: SymmetricKey(data: key),
                nonce: aesNonce,
                authenticating: ad
            )
            var combined = Data(capacity: box.ciphertext.count + box.tag.count)
            combined.append(box.ciphertext)
            combined.append(box.tag)
            return combined
        } catch {
            throw NoiseXXError.cryptoFailure("AES-GCM 加密失败：\(error.localizedDescription)")
        }
    }

    static func aeadDecrypt(key: Data, nonce: UInt64, ad: Data, ciphertextWithTag: Data) throws -> Data {
        guard ciphertextWithTag.count >= 16 else {
            throw NoiseXXError.malformedMessage("密文不足 16 字节（缺少 GCM Tag）")
        }
        let aesNonce = try makeAESGCMNonce(nonce)
        let raw = Data(ciphertextWithTag)
        let ct = Data(raw.prefix(raw.count - 16))
        let tag = Data(raw.suffix(16))
        do {
            let box = try AES.GCM.SealedBox(nonce: aesNonce, ciphertext: ct, tag: tag)
            return try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: ad)
        } catch {
            throw NoiseXXError.cryptoFailure("AES-GCM 解密校验失败：\(error.localizedDescription)")
        }
    }
}
