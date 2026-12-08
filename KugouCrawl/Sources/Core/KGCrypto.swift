import Foundation
import CommonCrypto
import CryptoKit
import Security

/// 签名与加密：对应脚本里的 md5 / sign_params / sign_key / AES-CBC / RSA PKCS#1 v1.5。
enum KGCrypto {

    // MARK: - MD5

    static func md5(_ s: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(s.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// MD5(secret + 按 key 排序的 k=v 拼接 + secret)。空值必须拼进去（否则 err signature）。
    static func signParams(_ params: [String: String], secret: String) -> String {
        let body = params.keys.sorted().map { "\($0)=\(params[$0] ?? "")" }.joined()
        return md5(secret + body + secret)
    }

    /// 概念版 /v5/url 的 key = MD5(hash + PLAY_SECRET + appid + mid + userid)
    static func signKey(hash: String, appid: String, mid: String, userid: String) -> String {
        md5(hash.lowercased() + KG.playSecret + appid + mid + userid)
    }

    static func randMid() -> String {
        let seed = "\(Double.random(in: 0..<1))\(Date().timeIntervalSince1970)"
        let hex = md5(seed)
        // 转成十进制字符串（脚本里等价于 int(md5, 16) 的字符串）
        return decimalString(fromHex: hex) ?? hex
    }

    /// 十六进制字符串 → 十进制字符串，超过 UInt64 时退化为逐位除法。
    static func decimalString(fromHex hex: String) -> String? {
        var digits: [UInt8] = []
        var nibbles: [UInt8] = []
        for ch in hex.lowercased() {
            guard let v = ch.hexDigitValue else { return nil }
            nibbles.append(UInt8(v))
        }
        // 逐 nibble 做 base-16 → base-10 的进位累加
        for n in nibbles {
            var carry = Int(n)
            for i in 0..<digits.count {
                let v = Int(digits[i]) * 16 + carry
                digits[i] = UInt8(v % 10)
                carry = v / 10
            }
            while carry > 0 {
                digits.append(UInt8(carry % 10))
                carry /= 10
            }
        }
        if digits.isEmpty { return "0" }
        return digits.reversed().map { String($0) }.joined()
    }

    // MARK: - AES-CBC (PKCS7)

    static func aesCBC(data: Data, key: Data, iv: Data, encrypt: Bool) -> Data {
        let outLength = data.count + kCCBlockSizeAES128
        var out = Data(count: outLength)
        var moved = 0
        let status = out.withUnsafeMutableBytes { outPtr -> CCCryptorStatus in
            let outBase = outPtr.bindMemory(to: UInt8.self).baseAddress
            return data.withUnsafeBytes { inPtr -> CCCryptorStatus in
                let inBase = inPtr.bindMemory(to: UInt8.self).baseAddress
                return key.withUnsafeBytes { keyPtr -> CCCryptorStatus in
                    let keyBase = keyPtr.bindMemory(to: UInt8.self).baseAddress
                    return iv.withUnsafeBytes { ivPtr -> CCCryptorStatus in
                        let ivBase = ivPtr.bindMemory(to: UInt8.self).baseAddress
                        return CCCrypt(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt),
                                       CCAlgorithm(kCCAlgorithmAES),
                                       CCOptions(kCCOptionPKCS7Padding),
                                       keyBase, key.count,
                                       ivBase,
                                       inBase, data.count,
                                       outBase, outLength,
                                       &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return Data() }
        return out.prefix(moved)
    }

    /// 设备注册用的加密：随机 6 位 temp_key，key/iv = md5(temp_key) 的前后 16 个 ASCII 字符
    static func playlistEncrypt(_ payload: [String: Any]) -> (body: String, tempKey: String)? {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz")
        let tempKey = String((0..<6).map { _ in alphabet.randomElement()! })
        let md5t = md5(tempKey)
        guard let keyBytes = md5t.prefix(16).data(using: .ascii),
              let ivBytes = md5t.suffix(16).data(using: .ascii),
              let plain = try? JSONSerialization.data(withJSONObject: payload, options: []) else {
            return nil
        }
        let cipher = aesCBC(data: plain, key: keyBytes, iv: ivBytes, encrypt: true)
        return (cipher.base64EncodedString(), tempKey)
    }

    static func playlistDecrypt(_ body: Data, tempKey: String) -> Data? {
        let md5t = md5(tempKey)
        guard let keyBytes = md5t.prefix(16).data(using: .ascii),
              let ivBytes = md5t.suffix(16).data(using: .ascii) else { return nil }
        return aesCBC(data: body, key: keyBytes, iv: ivBytes, encrypt: false)
    }

    // MARK: - RSA PKCS#1 v1.5

    /// 从 SubjectPublicKeyInfo PEM 取出 RSA 公钥，返回 (modulus, exponent) 的十六进制。
    static func rsaPublicComponents(pem: String) -> (modulus: String, exponent: String)? {
        let b64 = pem.split(separator: "\n").filter { !$0.contains("-----") }.joined()
        guard let der = Data(base64Encoded: b64) else { return nil }
        guard let spki = derRead(der, 0) else { return nil }          // SEQUENCE
        guard let alg = derRead(spki.content, 0) else { return nil }  // AlgorithmIdentifier
        let afterAlg = alg.next
        guard let bits = derRead(spki.content, afterAlg) else { return nil }
        let bitString = bits.content
        guard bitString.count > 1 else { return nil }
        let rsaDer = bitString.dropFirst()                            // 跳过 unused-bits
        guard let rsa = derRead(Data(rsaDer), 0) else { return nil }  // SEQUENCE { n, e }
        guard let n = derRead(rsa.content, 0) else { return nil }
        guard let e = derRead(rsa.content, n.next) else { return nil }
        return (n.content.hexString, e.content.hexString)
    }

    /// 用系统 Security 框架做 PKCS#1 v1.5 加密，返回小写 hex。
    static func rsaEncryptPKCS1(_ plain: Data, pem: String = KG.conceptPublicKeyPEM) -> String? {
        guard let comps = rsaPublicComponents(pem: pem),
              let nData = Data(hexString: comps.modulus),
              let eData = Data(hexString: comps.exponent) else { return nil }
        // 组 PKCS#1 RSAPublicKey DER：SEQUENCE { INTEGER n, INTEGER e }
        var body = Data()
        body.append(derInteger(nData))
        body.append(derInteger(eData))
        var pkcs1 = Data([0x30])
        pkcs1.append(derLength(body.count))
        pkcs1.append(body)

        var attrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits: nData.count * 8,
        ]
        attrs[kSecAttrCanEncrypt] = true
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(pkcs1 as CFData, attrs as CFDictionary, &error) else {
            return nil
        }
        guard SecKeyIsAlgorithmSupported(key, .encrypt, .PKCS1) else { return nil }
        guard let cipher = SecKeyCreateEncryptedData(key, .PKCS1, plain as CFData, &error) as Data? else {
            return nil
        }
        return cipher.hexString
    }

    private static func derInteger(_ raw: Data) -> Data {
        var content = raw
        while content.count > 1 && content.first == 0x00 { content.removeFirst() }
        if let first = content.first, first & 0x80 != 0 { content.insert(0x00, at: 0) }
        var out = Data([0x02])
        out.append(derLength(content.count))
        out.append(content)
        return out
    }

    private static func derLength(_ n: Int) -> Data {
        if n < 0x80 { return Data([UInt8(n)]) }
        var bytes: [UInt8] = []
        var v = n
        while v > 0 {
            bytes.insert(UInt8(v & 0xff), at: 0)
            v >>= 8
        }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }

    struct DERValue {
        var tag: UInt8
        var content: Data
        var next: Int
    }

    static func derRead(_ data: Data, _ index: Int) -> DERValue? {
        guard index + 2 <= data.count else { return nil }
        let bytes = [UInt8](data)
        let tag = bytes[index]
        var i = index + 1
        var length = Int(bytes[i])
        i += 1
        if length & 0x80 != 0 {
            let k = length & 0x7f
            guard i + k <= bytes.count else { return nil }
            length = 0
            for j in 0..<k {
                length = (length << 8) | Int(bytes[i + j])
            }
            i += k
        }
        guard i + length <= bytes.count else { return nil }
        let content = data.subdata(in: i..<(i + length))
        return DERValue(tag: tag, content: content, next: i + length)
    }
}

// MARK: - Data helpers

extension Data {
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }

    init?(hexString: String) {
        var s = hexString
        if s.count % 2 != 0 { s = "0" + s }
        var bytes: [UInt8] = []
        var idx = s.startIndex
        while idx < s.endIndex {
            let next = s.index(idx, offsetBy: 2)
            guard let b = UInt8(s[idx..<next], radix: 16) else { return nil }
            bytes.append(b)
            idx = next
        }
        self = Data(bytes)
    }
}

// MARK: - 百分号编码（等价 urllib.parse.urlencode / quote）

enum KGQuery {
    /// RFC 3986 unreserved 之外全部转义，空格转 %20
    static func esc(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// 按插入顺序拼 a=1&b=2，等价 urlencode(dict)
    static func build(_ pairs: [(String, String)]) -> String {
        pairs.map { "\(esc($0.0))=\(esc($0.1))" }.joined(separator: "&")
    }

    /// 从 query 里取某个 key（不区分大小写，取第一个）
    static func value(inQuery query: String, key: String) -> String? {
        for item in query.split(separator: "&") {
            let kv = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard kv.count == 2 else { continue }
            let k = String(kv[0]).removingPercentEncoding ?? String(kv[0])
            if k.compare(key, options: .caseInsensitive) == .orderedSame {
                let raw = String(kv[1])
                return raw.removingPercentEncoding ?? raw
            }
        }
        return nil
    }
}
