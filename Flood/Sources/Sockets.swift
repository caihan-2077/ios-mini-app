import Darwin
import Foundation

/// 裸 socket 封装：非阻塞 connect（带超时）+ 阻塞收发 + RST 关闭 + UDP(DNS)。
/// 全部是同步调用，必须在后台队列里跑。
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

    static func makeSocket(family: Int32, type: Int32, timeout: TimeInterval) -> Int32 {
        let fd = socket(family, type, 0)
        guard fd >= 0 else { return -1 }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        let tvSize = socklen_t(MemoryLayout<timeval>.size)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, tvSize)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, tvSize)
        return fd
    }

    /// 建立 TCP 连接。成功返回 (fd, 0)，失败返回 (-1, errno)。
    /// connect 在阻塞 socket 上不受 SO_SNDTIMEO 约束，所以显式用非阻塞 + poll 控超时。
    static func openTCP(_ endpoint: Endpoint, timeout: TimeInterval) -> (fd: Int32, error: Int32) {
        let fd = makeSocket(family: endpoint.family, type: SOCK_STREAM, timeout: timeout)
        guard fd >= 0 else { return (-1, errno) }

        let originalFlags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, originalFlags | O_NONBLOCK)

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
            var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let ready = poll(&descriptor, 1, Int32(max(1, timeout * 1000)))
            if ready <= 0 {
                close(fd)
                return (-1, ready == 0 ? ETIMEDOUT : errno)
            }
            var socketError: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &length)
            if socketError != 0 {
                close(fd)
                return (-1, socketError)
            }
        }

        _ = fcntl(fd, F_SETFL, originalFlags)
        return (fd, 0)
    }

    /// 成功返回写入字节数，失败返回 errno（负数表示失败）
    static func sendAll(_ fd: Int32, _ bytes: [UInt8]) -> (sent: Int, error: Int32) {
        var offset = 0
        while offset < bytes.count {
            let n = bytes.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return send(fd, base.advanced(by: offset), bytes.count - offset, 0)
            }
            if n <= 0 { return (-1, errno) }
            offset += n
        }
        return (offset, 0)
    }

    static func readExactly(_ fd: Int32, _ count: Int) -> ReadResult {
        guard count > 0 else { return .ok([]) }
        var buffer = [UInt8](repeating: 0, count: count)
        var got = 0
        while got < count {
            let n = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return recv(fd, base.advanced(by: got), count - got, 0)
            }
            if n == 0 { return .eof }
            if n < 0 { return .failure(errno) }
            got += n
        }
        return .ok(buffer)
    }

    static func readVarInt(_ fd: Int32) -> (value: Int?, error: Int32) {
        var value = 0
        var shift = 0
        for _ in 0..<5 {
            switch readExactly(fd, 1) {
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

    static func closeGracefully(_ fd: Int32) {
        close(fd)
    }

    // MARK: - UDP（DNS）

    static func udpExchange(query: [UInt8], server: String, port: UInt16,
                            timeout: TimeInterval) -> [UInt8]? {
        guard let ep = endpoint(host: server, port: port, sockType: SOCK_DGRAM) else { return nil }
        let fd = makeSocket(family: ep.family, type: SOCK_DGRAM, timeout: timeout)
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

        var buffer = [UInt8](repeating: 0, count: 4096)
        let capacity = buffer.count        // 提前取出，避免闭包里再访问 buffer（独占访问冲突）
        let received = buffer.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return recv(fd, base, capacity, 0)
        }
        guard received > 0 else { return nil }
        return Array(buffer[0..<received])
    }
}
