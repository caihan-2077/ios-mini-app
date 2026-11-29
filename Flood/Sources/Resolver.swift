import Foundation

/// 目标发现：SRV 记录 + A/AAAA。
/// 与 flood_1.4.py 一致：**握手里的 Host 始终是用户输入的原始域名**，
/// SRV 只决定「连到哪个 IP:PORT」。
enum Resolver {

    struct SRVRecord {
        let priority: UInt16
        let weight: UInt16
        let port: UInt16
        let target: String
    }

    struct Discovery {
        let host: String        // 握手用
        let port: UInt16
        let nodes: [String]
        let srv: [SRVRecord]
    }

    /// 域名 → 全部 IPv4/IPv6 地址（走系统解析器，天然支持 AAAA）
    static func addresses(of host: String) -> [String] {
        if isIPAddress(host) { return [host] }
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else { return [] }
        defer { freeaddrinfo(result) }

        var out: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let info = cursor {
            let entry = info.pointee
            if entry.ai_family == AF_INET || entry.ai_family == AF_INET6,
               let addr = entry.ai_addr {
                var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let rc = getnameinfo(addr, entry.ai_addrlen,
                                     &text, socklen_t(text.count),
                                     nil, 0, NI_NUMERICHOST)
                if rc == 0 {
                    let ip = String(cString: text)
                    if !ip.isEmpty, !out.contains(ip) { out.append(ip) }
                }
            }
            cursor = entry.ai_next
        }
        return out
    }

    static func isIPAddress(_ text: String) -> Bool {
        var v4 = in_addr()
        if inet_pton(AF_INET, text, &v4) == 1 { return true }
        var v6 = in6_addr()
        return inet_pton(AF_INET6, text, &v6) == 1
    }

    // MARK: - SRV

    /// 查 _minecraft._tcp.<host> 的 SRV，返回全部记录（按优先级排序）
    static func lookupSRV(host: String, dnsServers: [String], timeout: TimeInterval) -> [SRVRecord] {
        let name = "_minecraft._tcp." + host
        for server in dnsServers {
            guard let response = query(name: name, type: 33, server: server, timeout: timeout) else {
                continue
            }
            let records = parseSRV(response)
            if !records.isEmpty {
                return records.sorted { lhs, rhs in
                    if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
                    return lhs.weight > rhs.weight
                }
            }
        }
        return []
    }

    static func query(name: String, type: UInt16, server: String,
                      timeout: TimeInterval) -> [UInt8]? {
        let id = UInt16.random(in: 0...UInt16.max)
        var packet: [UInt8] = []
        packet += [UInt8(id >> 8), UInt8(id & 0xFF)]
        packet += [0x01, 0x00]                     // flags: RD
        packet += [0x00, 0x01]                     // qdcount
        packet += [0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        for label in name.split(separator: ".") {
            let bytes = Array(label.utf8)
            guard bytes.count < 64 else { return nil }
            packet.append(UInt8(bytes.count))
            packet += bytes
        }
        packet.append(0)
        packet += [UInt8(type >> 8), UInt8(type & 0xFF), 0x00, 0x01]

        guard let response = Sockets.udpExchange(query: packet, server: server, port: 53,
                                                 deadline: Deadline(after: timeout)),
              response.count >= 12 else {
            return nil
        }
        let responseID = UInt16(response[0]) << 8 | UInt16(response[1])
        guard responseID == id else { return nil }     // 事务 ID 不符：错包/投毒，丢弃
        let flags = UInt16(response[2]) << 8 | UInt16(response[3])
        let rcode = flags & 0x000F
        guard rcode == 0 else { return nil }
        return response
    }

    static func parseSRV(_ data: [UInt8]) -> [SRVRecord] {
        guard let header = parseHeader(data) else { return [] }
        var index = header.offset
        var records: [SRVRecord] = []
        for _ in 0..<Int(header.answers) {
            guard let nameResult = readName(data, index) else { return records }
            index = nameResult.next
            guard index + 10 <= data.count else { return records }
            let type = UInt16(data[index]) << 8 | UInt16(data[index + 1])
            let rdLength = Int(UInt16(data[index + 8]) << 8 | UInt16(data[index + 9]))
            index += 10
            guard index + rdLength <= data.count else { return records }
            if type == 33, rdLength >= 7 {
                let priority = UInt16(data[index]) << 8 | UInt16(data[index + 1])
                let weight = UInt16(data[index + 2]) << 8 | UInt16(data[index + 3])
                let port = UInt16(data[index + 4]) << 8 | UInt16(data[index + 5])
                if let target = readName(data, index + 6), !target.name.isEmpty {
                    records.append(SRVRecord(priority: priority, weight: weight,
                                             port: port, target: target.name))
                }
            }
            index += rdLength
        }
        return records
    }

    private static func parseHeader(_ data: [UInt8]) -> (answers: UInt16, offset: Int)? {
        guard data.count >= 12 else { return nil }
        let questionCount = UInt16(data[4]) << 8 | UInt16(data[5])
        let answerCount = UInt16(data[6]) << 8 | UInt16(data[7])
        var index = 12
        for _ in 0..<Int(questionCount) {
            guard let result = readName(data, index) else { return nil }
            index = result.next + 4
        }
        guard index <= data.count else { return nil }
        return (answerCount, index)
    }

    /// 解析域名（支持 0xC0 压缩指针），返回名字与下一个位置
    static func readName(_ data: [UInt8], _ start: Int, _ depth: Int = 0) -> (name: String, next: Int)? {
        guard depth <= 8, start < data.count else { return nil }
        var labels: [String] = []
        var index = start
        while index < data.count {
            let length = Int(data[index])
            if length == 0 { return (labels.joined(separator: "."), index + 1) }
            if length & 0xC0 == 0xC0 {
                guard index + 1 < data.count else { return nil }
                let pointer = Int(UInt16(data[index]) & 0x3F) << 8 | Int(data[index + 1])
                guard pointer < data.count, let sub = readName(data, pointer, depth + 1) else {
                    return nil
                }
                if !sub.name.isEmpty { labels.append(sub.name) }
                return (labels.joined(separator: "."), index + 2)
            }
            guard index + 1 + length <= data.count else { return nil }
            let bytes = Array(data[(index + 1)..<(index + 1 + length)])
            labels.append(String(decoding: bytes, as: UTF8.self))
            index += 1 + length
        }
        return nil
    }

    // MARK: - 汇总

    static func discover(host: String, port: UInt16, useSRV: Bool,
                         dnsServers: [String], timeout: TimeInterval,
                         log: (String) -> Void) -> Discovery {
        var connectTargets: [(String, UInt16)] = []
        var srvRecords: [SRVRecord] = []

        if useSRV, port == 25565, !isIPAddress(host) {
            srvRecords = lookupSRV(host: host, dnsServers: dnsServers, timeout: timeout)
            for record in srvRecords {
                log("SRV: \(host) -> \(record.target):\(record.port) " +
                    "(prio \(record.priority), weight \(record.weight))")
                connectTargets.append((record.target, record.port))
            }
        }
        if connectTargets.isEmpty {
            connectTargets.append((host, port))
        }

        var nodes: [String] = []
        for (targetHost, _) in connectTargets {
            for ip in addresses(of: targetHost) where !nodes.contains(ip) {
                nodes.append(ip)
            }
        }
        return Discovery(host: host, port: connectTargets[0].1,
                         nodes: nodes, srv: srvRecords)
    }
}
