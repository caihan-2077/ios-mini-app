import Foundation

/// Minecraft 协议里用到的编码：VarInt / 握手 / status / ping。
/// 字节布局与 flood_1.4.py 完全一致，方便互相对照。
enum MCProtocol {

    static func varint(_ value: Int32) -> [UInt8] {
        var v = UInt32(bitPattern: value)
        var out: [UInt8] = []
        repeat {
            var byte = UInt8(v & 0x7F)
            v >>= 7
            if v != 0 { byte |= 0x80 }
            out.append(byte)
        } while v != 0
        return out
    }

    /// 握手包：id=0, protocol, host, port, next_state
    /// protocol 传 -1 表示"未知协议"，编码后是 ff ff ff ff 0f
    static func handshake(host: String, port: UInt16, protocolID: Int32, nextState: Int32) -> [UInt8] {
        var body = varint(0)
        body += varint(protocolID)
        let hostBytes = Array(host.utf8)
        body += varint(Int32(hostBytes.count))
        body += hostBytes
        body += [UInt8((port >> 8) & 0xFF), UInt8(port & 0xFF)]
        body += varint(nextState)
        return varint(Int32(body.count)) + body
    }

    static func statusRequest() -> [UInt8] {
        varint(1) + varint(0)
    }

    static func ping(_ payload: Int64) -> [UInt8] {
        var body = varint(1)
        var big = UInt64(bitPattern: payload).bigEndian
        withUnsafeBytes(of: &big) { raw in
            body += Array(raw)
        }
        return varint(Int32(body.count)) + body
    }

    /// 从 status 响应里抠出 version.protocol / online / description（宽松解析）
    static func parseStatus(_ payload: [UInt8]) -> (protocolID: Int32?, online: Int?, max: Int?) {
        guard payload.count > 2 else { return (nil, nil, nil) }
        // payload = VarInt(字符串长度) + JSON
        var index = 0
        var length = 0
        var shift = 0
        while index < payload.count {
            let byte = payload[index]
            index += 1
            length |= Int(byte & 0x7F) << shift
            if byte & 0x80 == 0 { break }
            shift += 7
            if shift > 35 { return (nil, nil, nil) }
        }
        guard index + length <= payload.count else { return (nil, nil, nil) }
        let jsonBytes = Array(payload[index..<(index + length)])
        guard let object = try? JSONSerialization.jsonObject(with: Data(jsonBytes)) as? [String: Any] else {
            return (nil, nil, nil)
        }
        let version = object["version"] as? [String: Any]
        let players = object["players"] as? [String: Any]
        let proto = (version?["protocol"] as? NSNumber)?.int32Value
        let online = (players?["online"] as? NSNumber)?.intValue
        let maxPlayers = (players?["max"] as? NSNumber)?.intValue
        return (proto, online, maxPlayers)
    }
}
