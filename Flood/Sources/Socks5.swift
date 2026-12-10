import Darwin
import Foundation

/// SOCKS5 客户端（RFC 1928）+ 用户名/密码认证（RFC 1929）。
///
/// 全程复用 Sockets 的非阻塞原语：建连、协商、认证、CONNECT 应答共用
/// 调用方传进来的同一个 Deadline，所以「一条探针最多耗 timeout」这条
/// 在走代理时依然成立。
enum Socks5 {

    // MARK: - 节点配置

    struct Node: Identifiable, Codable, Equatable, Hashable {
        var id = UUID()
        var host = ""
        var port = "1080"
        var user = ""
        var pass = ""

        var cleanHost: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }

        var portValue: UInt16? {
            let digits = port.filter(\.isNumber)
            guard let value = UInt16(digits), value > 0 else { return nil }
            return value
        }

        /// 用户名或密码填了任意一个就当需要认证（RFC 1929 里两者都必须发）
        var needsAuth: Bool { !user.isEmpty || !pass.isEmpty }

        var isValid: Bool { !cleanHost.isEmpty && portValue != nil }

        var label: String {
            let name = cleanHost.isEmpty ? "未填" : cleanHost
            return "\(name):\(portValue.map(String.init) ?? port)"
        }

        /// 列表里显示的标题，带上认证标记，方便一眼看出哪个节点要密码
        var display: String { needsAuth ? "\(label) 🔑" : label }
    }

    // MARK: - 错误文案

    private static func replyText(_ code: UInt8) -> String {
        switch code {
        case 0x01: return "一般性失败"
        case 0x02: return "规则不允许"
        case 0x03: return "网络不可达"
        case 0x04: return "主机不可达"
        case 0x05: return "连接被拒绝"
        case 0x06: return "TTL 过期"
        case 0x07: return "不支持该命令"
        case 0x08: return "不支持该地址类型"
        default: return "rep=\(code)"
        }
    }

    // MARK: - 对外入口

    /// 连到 `node` 并让它把流量转给 `target:port`。
    /// 成功返回已就绪的 fd（后续 MC 握手直接往这个 fd 里写），失败返回错误描述。
    static func connect(node: Node, target: String, port: UInt16,
                        deadline: Deadline) -> (fd: Int32, error: String?) {
        guard let nodePort = node.portValue else { return (-1, "节点端口无效") }
        let host = node.cleanHost
        guard !host.isEmpty else { return (-1, "节点地址为空") }

        let candidates = Resolver.addresses(of: host)
        guard !candidates.isEmpty else { return (-1, "节点域名解析失败") }

        var lastError = "节点 TCP 连接失败"
        for ip in candidates {
            guard let endpoint = Sockets.endpoint(host: ip, port: nodePort,
                                                 sockType: SOCK_STREAM) else { continue }
            if deadline.expired { return (-1, "整体超时（还没连上节点）") }
            let opened = Sockets.openTCP(endpoint, deadline: deadline)
            if opened.fd < 0 {
                lastError = "节点 TCP 连接失败 errno \(opened.error)"
                continue
            }
            if let reason = negotiate(fd: opened.fd, node: node,
                                      target: target, port: port, deadline: deadline) {
                close(opened.fd)
                lastError = reason
                continue
            }
            return (opened.fd, nil)
        }
        return (-1, lastError)
    }

    // MARK: - 握手

    private static func negotiate(fd: Int32, node: Node, target: String,
                                  port: UInt16, deadline: Deadline) -> String? {
        // 1) 方法协商
        let wantsAuth = node.needsAuth
        var greeting: [UInt8] = [0x05, wantsAuth ? 0x02 : 0x01]
        greeting.append(0x00)                       // NO AUTHENTICATION REQUIRED
        if wantsAuth { greeting.append(0x02) }      // USERNAME/PASSWORD
        if let error = write(fd, greeting, deadline, "方法协商") { return error }

        let (methodOpt, methodError) = read(fd, 2, deadline, "方法协商应答")
        guard let method = methodOpt, method.count == 2 else {
            return methodError ?? "方法协商应答不完整"
        }
        guard method[0] == 0x05 else { return "对端不是 SOCKS5（版本 \(method[0])）" }

        switch method[1] {
        case 0x00:
            break
        case 0x02:
            guard wantsAuth else { return "节点要求认证，但用户名/密码是空的" }
            guard let error = authenticate(fd: fd, node: node, deadline: deadline) else { break }
            return error
        case 0xFF:
            return wantsAuth ? "节点不接受用户名/密码认证" : "节点拒绝了无认证连接"
        default:
            return "节点选择了不支持的认证方式 \(method[1])"
        }

        // 2) CONNECT
        var request: [UInt8] = [0x05, 0x01, 0x00]
        if let v4 = ipv4Bytes(target) {
            request.append(0x01)
            request += v4
        } else if let v6 = ipv6Bytes(target) {
            request.append(0x04)
            request += v6
        } else {
            let hostBytes = Array(target.utf8)
            guard hostBytes.count <= 255 else { return "目标域名过长" }
            request.append(0x03)
            request.append(UInt8(hostBytes.count))
            request += hostBytes
        }
        request.append(UInt8((port >> 8) & 0xFF))
        request.append(UInt8(port & 0xFF))
        if let error = write(fd, request, deadline, "CONNECT 请求") { return error }

        // 3) CONNECT 应答：VER REP RSV ATYP BND.ADDR BND.PORT
        let (headOpt, headError) = read(fd, 4, deadline, "CONNECT 应答")
        guard let head = headOpt, head.count == 4 else {
            return headError ?? "CONNECT 应答不完整"
        }
        guard head[0] == 0x05 else { return "CONNECT 应答版本异常 \(head[0])" }
        guard head[1] == 0x00 else { return "节点拒绝：\(replyText(head[1]))" }

        switch head[3] {
        case 0x01:
            guard read(fd, 4, deadline, "绑定地址").bytes != nil else { return "绑定地址读取失败" }
        case 0x04:
            guard read(fd, 16, deadline, "绑定地址").bytes != nil else { return "绑定地址读取失败" }
        case 0x03:
            let (lengthOpt, lengthError) = read(fd, 1, deadline, "绑定域名长度")
            guard let raw = lengthOpt?.first else { return lengthError ?? "绑定域名长度缺失" }
            guard read(fd, Int(raw), deadline, "绑定域名").bytes != nil else { return "绑定域名读取失败" }
        default:
            return "未知绑定地址类型 \(head[3])"
        }
        guard read(fd, 2, deadline, "绑定端口").bytes != nil else { return "绑定端口读取失败" }
        return nil
    }

    private static func authenticate(fd: Int32, node: Node, deadline: Deadline) -> String? {
        let userBytes = Array(node.user.utf8)
        let passBytes = Array(node.pass.utf8)
        guard userBytes.count <= 255, passBytes.count <= 255 else {
            return "用户名或密码超过 255 字节"
        }
        var packet: [UInt8] = [0x01, UInt8(userBytes.count)]
        packet += userBytes
        packet.append(UInt8(passBytes.count))
        packet += passBytes
        if let error = write(fd, packet, deadline, "认证请求") { return error }

        let (replyOpt, replyError) = read(fd, 2, deadline, "认证应答")
        guard let reply = replyOpt, reply.count == 2 else {
            return replyError ?? "认证应答不完整"
        }
        if reply[1] != 0x00 {
            return "用户名或密码被拒（status=\(reply[1])）"
        }
        return nil
    }

    // MARK: - 小工具

    private static func write(_ fd: Int32, _ bytes: [UInt8],
                              _ deadline: Deadline, _ what: String) -> String? {
        let result = Sockets.sendAll(fd, bytes, deadline: deadline)
        guard result.sent >= 0 else { return "\(what)写入失败 errno \(result.error)" }
        return nil
    }

    private static func read(_ fd: Int32, _ count: Int,
                             _ deadline: Deadline, _ what: String) -> (bytes: [UInt8]?, error: String?) {
        switch Sockets.readExactly(fd, count, deadline: deadline) {
        case .ok(let bytes):
            return (bytes, nil)
        case .eof:
            return (nil, "\(what)：节点提前断开")
        case .failure(let code):
            if code == ETIMEDOUT || code == EAGAIN || code == EWOULDBLOCK {
                return (nil, "\(what)：超时")
            }
            return (nil, "\(what)：errno \(code)")
        }
    }

    private static func ipv4Bytes(_ text: String) -> [UInt8]? {
        var address = in_addr()
        guard inet_pton(AF_INET, text, &address) == 1 else { return nil }
        return withUnsafeBytes(of: &address) { Array($0) }
    }

    private static func ipv6Bytes(_ text: String) -> [UInt8]? {
        var address = in6_addr()
        guard inet_pton(AF_INET6, text, &address) == 1 else { return nil }
        return withUnsafeBytes(of: &address) { Array($0) }
    }

}
