import Foundation

/// 对一台 Minecraft 服务器做「单次」状态查询：连接一次、拿 status 响应、断开。
/// 不做并发、不做重试风暴、没有速率控制或自适应提速——这些压力测试才需要的
/// 机制在这里全部去掉，只保留「查一次」这件事。
struct ServerStatusResult {
    let host: String
    let resolvedIP: String
    let port: UInt16
    let online: Int?
    let maxPlayers: Int?
    let protocolID: Int32?
    let motd: String?
    let rttMillis: Double
}

enum ServerStatusError: LocalizedError {
    case resolveFailed
    case connectFailed(String)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .resolveFailed:
            return "解析不到这个地址，检查一下域名/IP 有没有写对。"
        case .connectFailed(let reason):
            return "连接失败：\(reason)"
        case .badResponse:
            return "服务器返回的数据不是预期的格式。"
        }
    }
}

enum ServerStatus {
    /// 单次查询，超时时间默认 5 秒。
    static func query(host: String, port: UInt16 = 25565,
                      timeout: TimeInterval = 5) throws -> ServerStatusResult {
        // 复用现成的 SRV/A/AAAA 解析逻辑，但只连「第一个」解析结果，不做批量连接
        let discovery = Resolver.discover(host: host, port: port, useSRV: port == 25565,
                                          dnsServers: ["223.5.5.5", "8.8.8.8", "1.1.1.1"],
                                          timeout: min(3, timeout)) { _ in }
        guard let ip = discovery.nodes.first else { throw ServerStatusError.resolveFailed }

        let effectivePort = discovery.port
        guard let endpoint = Sockets.endpoint(host: ip, port: effectivePort, sockType: SOCK_STREAM) else {
            throw ServerStatusError.connectFailed("无法构造连接目标")
        }

        let began = Date()
        let budget = Deadline(after: timeout)
        let opened = Sockets.openTCP(endpoint, deadline: budget)
        guard opened.fd >= 0 else {
            throw ServerStatusError.connectFailed("errno \(opened.error)")
        }
        let fd = opened.fd
        defer { Sockets.closeGracefully(fd, drain: Deadline(after: 0.2)) }

        // 握手 + status 请求：protocolID 传 -1 表示“未知协议”，服务器仍会正常返回 status
        let request = MCProtocol.handshake(host: discovery.host, port: effectivePort,
                                          protocolID: -1, nextState: 1)
            + MCProtocol.statusRequest()
        let sent = Sockets.sendAll(fd, request, deadline: budget)
        guard sent.sent >= 0 else { throw ServerStatusError.connectFailed("errno \(sent.error)") }

        let (lengthOpt, readError) = Sockets.readVarInt(fd, deadline: budget)
        guard let length = lengthOpt, length > 0, length <= 4 * 1024 * 1024 else {
            if readError != 0 { throw ServerStatusError.connectFailed("errno \(readError)") }
            throw ServerStatusError.badResponse
        }

        guard case .ok(let body) = Sockets.readExactly(fd, length, deadline: budget),
              body.first == 0 else {
            throw ServerStatusError.badResponse
        }

        let parsed = MCProtocol.parseStatus(Array(body.dropFirst()))
        let rtt = Date().timeIntervalSince(began) * 1000

        return ServerStatusResult(host: discovery.host, resolvedIP: ip, port: effectivePort,
                                  online: parsed.online, maxPlayers: parsed.max,
                                  protocolID: parsed.protocolID, motd: nil, rttMillis: rtt)
    }
}
