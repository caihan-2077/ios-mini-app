import Foundation
import CommonCrypto
import CryptoKit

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

    /// PKCS#1 v1.5 加密（纯 Swift 大数模幂，等价脚本里的 pow(int(em), e, n)）。
    /// 不用 Security 框架：模数 DER 带前导 0x00 时 SecKeyCreateWithData 会因位数不符直接断言。
    static func rsaEncryptPKCS1(_ plain: Data, pem: String = KG.conceptPublicKeyPEM) -> String? {
        guard let comps = rsaPublicComponents(pem: pem),
              let nData = Data(hexString: comps.modulus),
              let eData = Data(hexString: comps.exponent) else { return nil }

        let modulus = BigUInt(bytes: nData)
        let k = modulus.byteCount
        guard k > 11, plain.count <= k - 11 else { return nil }

        // EM = 0x00 || 0x02 || PS(非零随机, 长度 k-3-len) || 0x00 || M
        var em = Data([0x00, 0x02])
        let padLength = k - 3 - plain.count
        var pad = Data()
        pad.reserveCapacity(padLength)
        while pad.count < padLength {
            let b = UInt8.random(in: 1...255)
            pad.append(b)
        }
        em.append(pad)
        em.append(0x00)
        em.append(plain)

        var exponent: UInt64 = 0
        for byte in eData { exponent = (exponent << 8) | UInt64(byte) }

        let base = BigUInt(bytes: em)
        let cipher = BigUInt.modExp(base: base, exponent: exponent, modulus: modulus)
        return cipher.data(byteCount: k).hexString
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

// MARK: - 极简大数（只服务 PKCS#1：乘、减、比较、取模、模幂）

struct BigUInt {
    private(set) var limbs: [UInt32]   // 小端，32 位一节

    init(limbs: [UInt32] = [0]) {
        self.limbs = BigUInt.normalize(limbs)
    }

    init(bytes: Data) {
        let arr = [UInt8](bytes)
        var out: [UInt32] = []
        var i = arr.count
        while i > 0 {
            let start = max(0, i - 4)
            var v: UInt32 = 0
            for j in start..<i { v = (v << 8) | UInt32(arr[j]) }
            out.append(v)
            i = start
        }
        self.limbs = BigUInt.normalize(out)
    }

    /// 去掉前导零后的字节长度（PKCS#1 里的 k）
    var byteCount: Int {
        guard let top = limbs.last else { return 0 }
        var bytes = (limbs.count - 1) * 4
        var t = top
        while t > 0 {
            bytes += 1
            t >>= 8
        }
        return bytes
    }

    /// 大端输出，定长 byteCount（不足补前导零）
    func data(byteCount: Int) -> Data {
        var out: [UInt8] = []
        out.reserveCapacity(limbs.count * 4)
        for limb in limbs.reversed() {
            out.append(UInt8((limb >> 24) & 0xff))
            out.append(UInt8((limb >> 16) & 0xff))
            out.append(UInt8((limb >> 8) & 0xff))
            out.append(UInt8(limb & 0xff))
        }
        while out.count > byteCount, out.first == 0 { out.removeFirst() }
        if out.count < byteCount {
            out.insert(contentsOf: [UInt8](repeating: 0, count: byteCount - out.count), at: 0)
        }
        return Data(out)
    }

    static func normalize(_ input: [UInt32]) -> [UInt32] {
        var v = input
        while v.count > 1 && v.last == 0 { v.removeLast() }
        if v.isEmpty { v = [0] }
        return v
    }

    static func compare(_ a: [UInt32], _ b: [UInt32]) -> Int {
        let x = normalize(a)
        let y = normalize(b)
        if x.count != y.count { return x.count < y.count ? -1 : 1 }
        var i = x.count - 1
        while i >= 0 {
            if x[i] != y[i] { return x[i] < y[i] ? -1 : 1 }
            i -= 1
        }
        return 0
    }

    static func subtract(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        var out = a
        var borrow: Int64 = 0
        for i in 0..<out.count {
            let bv = i < b.count ? Int64(b[i]) : 0
            var value = Int64(out[i]) - bv - borrow
            if value < 0 {
                value += 4_294_967_296
                borrow = 1
            } else {
                borrow = 0
            }
            out[i] = UInt32(truncatingIfNeeded: value)
        }
        return normalize(out)
    }

    static func multiply(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        var out = [UInt32](repeating: 0, count: a.count + b.count + 1)
        for i in 0..<a.count {
            var carry: UInt64 = 0
            for j in 0..<b.count {
                let cur = UInt64(a[i]) * UInt64(b[j]) + UInt64(out[i + j]) + carry
                out[i + j] = UInt32(truncatingIfNeeded: cur)
                carry = cur >> 32
            }
            var index = i + b.count
            while carry > 0 && index < out.count {
                let cur = UInt64(out[index]) + carry
                out[index] = UInt32(truncatingIfNeeded: cur)
                carry = cur >> 32
                index += 1
            }
        }
        return normalize(out)
    }

    /// 逐位移位减法求余
    static func modulo(_ x: [UInt32], _ m: [UInt32]) -> [UInt32] {
        let divisor = normalize(m)
        let value = normalize(x)
        if compare(value, divisor) < 0 { return value }
        var r: [UInt32] = [0]
        var bit = value.count * 32 - 1
        while bit >= 0 {
            var carry: UInt32 = 0
            for i in 0..<r.count {
                let next = r[i] >> 31
                r[i] = (r[i] << 1) | carry
                carry = next
            }
            if carry != 0 { r.append(carry) }
            let bitValue = (value[bit / 32] >> UInt32(bit % 32)) & 1
            if bitValue == 1 { r[0] |= 1 }
            if compare(r, divisor) >= 0 { r = subtract(r, divisor) }
            bit -= 1
        }
        return normalize(r)
    }

    static func modExp(base: BigUInt, exponent: UInt64, modulus: BigUInt) -> BigUInt {
        let m = normalize(modulus.limbs)
        var result: [UInt32] = [1]
        var b = modulo(base.limbs, m)
        var e = exponent
        while e > 0 {
            if e & 1 == 1 { result = modulo(multiply(result, b), m) }
            b = modulo(multiply(b, b), m)
            e >>= 1
        }
        return BigUInt(limbs: result)
    }
}
