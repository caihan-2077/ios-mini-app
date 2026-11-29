import Darwin
import Dispatch
import Foundation

/// 单调时钟上的绝对截止时间。一条探针从建连到关闭共用同一个 budget，
/// 不再出现「每一步各给 timeout，叠加起来十几倍」的问题。
struct Deadline {
    let at: UInt64

    init(after seconds: TimeInterval) {
        let safe = max(0, min(seconds, 3600))
        at = DispatchTime.now().uptimeNanoseconds &+ UInt64(safe * 1_000_000_000)
    }

    private var now: UInt64 { DispatchTime.now().uptimeNanoseconds }

    var remaining: TimeInterval {
        let n = now
        return n >= at ? 0 : Double(at - n) / 1_000_000_000
    }

    var expired: Bool { now >= at }

    /// poll 用的毫秒数，0 表示已经超时
    var remainingMillis: Int32 {
        let ms = remaining * 1000
        if ms < 1 { return 0 }
        return Int32(min(ms, Double(Int32.max)))
    }
}

/// 裸 socket 封装：**全程非阻塞 + poll**，超时由 Deadline 统一裁决；
/// 支持外部 shutdown 打断（供引擎「停止」时清算在途连接）。
enum Sockets {

    enum ReadResult {
        case ok([UInt8])
        case eof
        case failure(Int32)
    }

    struct Endpoint {
        let storage: sockaddr_storage
        let length: socklen_t
        let family: Int32
    }

    static func endpoint(host: String, port: UInt16, sockType: Int32) -> Endpoint? {
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = sockType
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &result) == 0, let info = result else {
            return nil
        }
        defer { freeaddrinfo(result) }
        guard let addr = info.pointee.ai_addr else { return nil }
        let size = Int(info.pointee.ai_addrlen)
        guard size > 0, size <= MemoryLayout<sockaddr_storage>.size else { return nil }
        var storage = sockaddr_storage()
        withUnsafeMutableBytes(of: &storage) { dest in
            UnsafeMutableRawBufferPointer(start: dest.baseAddress, count: size)
                .copyMemory(from: UnsafeRawBufferPointer(start: addr, count: size))
        }
        return Endpoint(storage: storage, length: socklen_t(size), family: info.pointee.ai_family)
    }

    // MARK: - 基础

    /// 新建非阻塞 socket。不设 SO_RCVTIMEO/SO_SNDTIMEO：
    /// 本轮起所有 I/O 都走 poll，超时只由 Deadline 决定，避免「每步各自超时」叠加。
    static func makeSocket(family: Int32, type: Int32) -> Int32 {
        let fd = socket(family, type, 0)
        guard fd >= 0 else { return -1 }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
        return fd
    }

    /// 等到 fd 就绪。返回 0 = 就绪，其余为 errno。
    private static func waitFD(_ fd: Int32, events: Int16, _ deadline: Deadline) -> Int32 {
        while true {
            let ms = deadline.remainingMillis
            if ms <= 0 { return ETIMEDOUT }
            var descriptor = pollfd(fd: fd, events: events, revents: 0)
            let ready = poll(&descriptor, 1, ms)
            if ready > 0 { return 0 }
            if ready == 0 { return ETIMEDOUT }
            if errno == EINTR { continue }
            return errno
        }
    }

    // MARK: - TCP

    /// 建立 TCP 连接。成功返回 (fd, 0)，失败返回 (-1, errno)。
    /// 非阻塞 connect + poll，整个建连最多花 deadline 剩下的时间。
    static func openTCP(_ endpoint: Endpoint, deadline: Deadline) -> (fd: Int32, error: Int32) {
        let fd = makeSocket(family: endpoint.family, type: SOCK_STREAM)
        guard fd >= 0 else { return (-1, errno) }

        var storage = endpoint.storage
        let rc = withUnsafePointer(to: &storage) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { addr in
                connect(fd, addr, endpoint.length)
            }
        }

        if rc != 0 {
            let code = errno
            guard code == EINPROGRESS else {
                close(fd)
                return (-1, code)
            }
            let waited = waitFD(fd, events: Int16(POLLOUT), deadline)
            if waited != 0 {
                close(fd)
                return (-1, waited)
            }
            var socketError: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            if getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &length) != 0 {
                let code = errno
                close(fd)
                return (-1, code)
            }
            if socketError != 0 {
                close(fd)
                return (-1, socketError)
            }
        }

        return (fd, 0)
    }

    /// 成功返回写入字节数，失败返回 (-1, errno)
    static func sendAll(_ fd: Int32, _ bytes: [UInt8],
                        deadline: Deadline) -> (sent: Int, error: Int32) {
        var offset = 0
        while offset < bytes.count {
            let n = bytes.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return send(fd, base.advanced(by: offset), bytes.count - offset, 0)
            }
            if n > 0 {
                offset += n
                continue
            }
            let code = errno
            if code == EAGAIN || code == EWOULDBLOCK || code == EINTR {
                let waited = waitFD(fd, events: Int16(POLLOUT), deadline)
                if waited != 0 { return (-1, waited) }
                continue
            }
            return (-1, code)
        }
        return (offset, 0)
    }

    static func readExactly(_ fd: Int32, _ count: Int, deadline: Deadline) -> ReadResult {
        guard count > 0 else { return .ok([]) }
        var buffer = [UInt8](repeating: 0, count: count)
        let capacity = buffer.count
        var got = 0
        while got < count {
            let n = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return recv(fd, base.advanced(by: got), capacity - got, 0)
            }
            if n > 0 {
                got += n
                continue
            }
            if n == 0 { return .eof }
            let code = errno
            if code == EAGAIN || code == EWOULDBLOCK || code == EINTR {
                let waited = waitFD(fd, events: Int16(POLLIN), deadline)
                if waited != 0 { return .failure(waited) }
                continue
            }
            return .failure(code)
        }
        return .ok(buffer)
    }

    static func readVarInt(_ fd: Int32, deadline: Deadline) -> (value: Int?, error: Int32) {
        var value = 0
        var shift = 0
        for _ in 0..<5 {
            switch readExactly(fd, 1, deadline: deadline) {
            case .ok(let bytes):
                guard let byte = bytes.first else { return (nil, 0) }
                value |= Int(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return (value, 0) }
                shift += 7
                if shift > 35 { return (nil, 0) }
            case .eof:
                return (nil, 0)
            case .failure(let code):
                return (nil, code)
            }
        }
        return (nil, 0)
    }

    /// RST 关闭：SO_LINGER {1,0} + close
    static func resetClose(_ fd: Int32) {
        var option = linger(l_onoff: 1, l_linger: 0)
        setsockopt(fd, SOL_SOCKET, SO_LINGER, &option, socklen_t(MemoryLayout<linger>.size))
        close(fd)
    }

    /// 优雅关闭：先半关闭 SHUT_WR 让对端收到 FIN，再短暂排空对端剩余数据/DIN，
    /// 最后 close。这样服务端不会把连接长时间挂在 FIN_WAIT_2，也不会因为
    /// 「还有未读数据」被内核回一个 RST。
    static func closeGracefully(_ fd: Int32, drain deadline: Deadline) {
        shutdown(fd, SHUT_WR)
        var sink = [UInt8](repeating: 0, count: 2048)
        let capacity = sink.count
        while !deadline.expired {
            let n = sink.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return recv(fd, base, capacity, 0)
            }
            if n > 0 { continue }
            if n == 0 { break }
            let code = errno
            if code == EAGAIN || code == EWOULDBLOCK || code == EINTR {
                if waitFD(fd, events: Int16(POLLIN), deadline) != 0 { break }
                continue
            }
            break
        }
        close(fd)
    }

    // MARK: - UDP（DNS）

    static func udpExchange(query: [UInt8], server: String, port: UInt16,
                            deadline: Deadline) -> [UInt8]? {
        guard let ep = endpoint(host: server, port: port, sockType: SOCK_DGRAM) else { return nil }
        let fd = makeSocket(family: ep.family, type: SOCK_DGRAM)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var storage = ep.storage
        let sent = withUnsafePointer(to: &storage) { pointer -> Int in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { addr in
                query.withUnsafeBytes { raw -> Int in
                    guard let base = raw.baseAddress else { return -1 }
                    return sendto(fd, base, query.count, 0, addr, ep.length)
                }
            }
        }
        guard sent > 0 else { return nil }

        if waitFD(fd, events: Int16(POLLIN), deadline) != 0 { return nil }

        var buffer = [UInt8](repeating: 0, count: 4096)
        let capacity = buffer.count
        let received = buffer.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return recv(fd, base, capacity, 0)
        }
        guard received > 0 else { return nil }
        return Array(buffer[0..<received])
    }
}
