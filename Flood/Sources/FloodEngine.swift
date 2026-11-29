import Darwin
import Foundation

// MARK: - 对外快照

struct NodeStat: Identifiable {
    let ip: String
    var ok: Int
    var fail: Int
    var id: String { ip }
}

struct FloodSnapshot {
    var running = false
    var phase = "空闲"
    var started = 0
    var ok = 0
    var timeout = 0
    var reset = 0
    var other = 0
    var skipped = 0
    var bytesIn = 0
    var bytesOut = 0
    var peakAlive = 0
    var rttMin = Double.infinity
    var rttAvg = 0.0
    var rttMax = 0.0
    var elapsed = 0.0
    var factor = 1.0
    var protocolID: Int32 = -1
    var nodes: [NodeStat] = []
    var srvLines: [String] = []
    var log: [String] = []
    var cps = 0.0
    var mbps = 0.0

    var answered: Int { ok + timeout + reset + other }
    var successRate: Double {
        answered > 0 ? Double(ok) / Double(answered) : 0
    }
    var timeoutRate: Double {
        answered > 0 ? Double(timeout) / Double(answered) : 0
    }
}

// MARK: - 引擎

final class FloodEngine {

    enum CloseMode: String, CaseIterable, Identifiable {
        case graceful
        case rst
        var id: String { rawValue }
        var title: String {
            switch self {
            case .graceful: return "graceful（补 Ping/Pong）"
            case .rst: return "rst（立刻重置，省下行）"
            }
        }
    }

    struct Config {
        /// 并发上限的硬边界：每条在途连接占一个线程，超过这个数 iOS 上会明显卡顿
        static let maxAliveCeiling = 512

        var host = ""
        var port: UInt16 = 25565
        var cps: Double = 20
        var duration: Double = 10        // 0 = 不限（前台跑到手动停）
        var maxAlive = 32
        var timeout: Double = 5
        var closeMode: CloseMode = .graceful
        var partialBytes = 512
        var useSRV = true
        var dnsServers = ["223.5.5.5", "8.8.8.8", "1.1.1.1"]
        var protocolID: Int32 = 0        // 0 = 自动探测
    }

    enum ProbeOutcome {
        case ok(bytes: Int, rtt: Double, protocolSeen: Int32?)
        case timeout
        case reset
        case failure(String)
    }

    private let stateQueue = DispatchQueue(label: "flood.state")
    private let probeQueue = DispatchQueue(label: "flood.probe", qos: .utility,
                                           attributes: .concurrent)
    private let lock = NSLock()

    private var timer: DispatchSourceTimer?
    private var config = Config()
    private var nodes: [String] = []
    private var handshakeHost = ""
    private var plannedProtocol: Int32 = -1
    private var running = false
    private var phase = "空闲"
    private var startDate = Date()
    private var frozenElapsed: Double?
    private var deadline: Date?
    private var factor = 1.0

    private var started = 0
    private var okCount = 0
    private var timeoutCount = 0
    private var resetCount = 0
    private var otherCount = 0
    private var skipped = 0
    private var bytesIn = 0
    private var bytesOut = 0
    private var peakAlive = 0
    private var queued = 0
    private var rttMin = Double.infinity
    private var rttSum = 0.0
    private var rttMax = 0.0
    private var perNode: [String: [Int]] = [:]
    private var recent: [Bool] = []
    private var recentTimeout: [Bool] = []
    private var errors: [String: Int] = [:]
    private var srvLines: [String] = []
    private var logLines: [String] = []

    // MARK: 对外

    func snapshot() -> FloodSnapshot {
        lock.lock()
        defer { lock.unlock() }
        let elapsed = frozenElapsed ?? max(Date().timeIntervalSince(startDate), 0.001)
        var snap = FloodSnapshot()
        snap.running = running
        snap.phase = phase
        snap.started = started
        snap.ok = okCount
        snap.timeout = timeoutCount
        snap.reset = resetCount
        snap.other = otherCount
        snap.skipped = skipped
        snap.bytesIn = bytesIn
        snap.bytesOut = bytesOut
        snap.peakAlive = peakAlive
        snap.rttMin = rttMin
        snap.rttAvg = okCount > 0 ? rttSum / Double(okCount) : 0
        snap.rttMax = rttMax
        snap.elapsed = elapsed
        snap.factor = factor
        snap.protocolID = plannedProtocol
        snap.srvLines = srvLines
        snap.log = logLines
        snap.cps = Double(started) / elapsed
        snap.mbps = Double(bytesIn) * 8 / elapsed / 1_000_000
        snap.nodes = perNode
            .map { NodeStat(ip: $0.key, ok: $0.value[0], fail: $0.value[1]) }
            .sorted { ($0.ok + $0.fail) > ($1.ok + $1.fail) }
        return snap
    }

    func start(_ config: Config) {
        stateQueue.async { [weak self] in
            guard let self else { return }
            self.stopTimer()
            var clamped = config
            clamped.maxAlive = min(max(1, config.maxAlive), Config.maxAliveCeiling)
            self.config = clamped
            self.resetState()

            self.setPhase("解析目标…")
            let discovery = Resolver.discover(host: config.host,
                                              port: config.port,
                                              useSRV: config.useSRV,
                                              dnsServers: config.dnsServers,
                                              timeout: min(3, config.timeout)) { line in
                self.appendLog(line)
            }
            guard !discovery.nodes.isEmpty else {
                self.setPhase("失败：没有解析到地址")
                self.appendLog("没有解析到任何 A/AAAA 记录")
                return
            }

            self.handshakeHost = discovery.host
            self.nodes = discovery.nodes
            self.srvLines = discovery.srv.map {
                "\($0.target):\($0.port)  prio \($0.priority)  weight \($0.weight)"
            }
            self.appendLog("目标 \(discovery.host):\(discovery.port)，\(discovery.nodes.count) 个节点")
            self.lock.lock()
            for ip in discovery.nodes { self.perNode[ip] = [0, 0] }
            self.lock.unlock()

            var protocolID = config.protocolID
            if protocolID <= 0 {
                self.setPhase("探测协议号…")
                protocolID = self.detectProtocol(discovery: discovery, config: config)
                self.appendLog("协议号 \(protocolID)（自动探测）")
            } else {
                self.appendLog("协议号 \(protocolID)（手动指定）")
            }

            self.lock.lock()
            self.plannedProtocol = protocolID
            self.startDate = Date()
            self.frozenElapsed = nil
            self.deadline = config.duration > 0
                ? Date().addingTimeInterval(config.duration) : nil
            self.running = true
            self.phase = config.duration > 0
                ? "运行中（上限 \(Int(config.duration))s）" : "运行中（不限时）"
            self.lock.unlock()

            self.scheduleTimer()
        }
    }

    func stop() {
        stateQueue.async { [weak self] in
            guard let self else { return }
            self.halt(reason: "手动停止")
        }
    }

    // MARK: 调度

    private func scheduleTimer() {
        stopTimer()
        let interval = max(0.005, 1.0 / max(0.1, config.cps) * factor)
        let source = DispatchSource.makeTimerSource(queue: stateQueue)
        source.schedule(deadline: .now() + interval, repeating: interval,
                        leeway: .milliseconds(1))
        source.setEventHandler { [weak self] in self?.emit() }
        source.resume()
        timer = source
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    private func emit() {
        guard isRunning() else { return }

        if let deadline, Date() >= deadline {
            halt(reason: "到达设定时长")
            return
        }

        lock.lock()
        let saturated = queued >= config.maxAlive
        if saturated { skipped += 1 }
        let candidates = nodes
        lock.unlock()

        if !saturated, let ip = candidates.randomElement() {
            lock.lock()
            started += 1
            queued += 1
            peakAlive = max(peakAlive, queued)
            let protocolID = plannedProtocol
            lock.unlock()

            let config = self.config
            let host = handshakeHost
            probeQueue.async { [weak self] in
                guard let self else { return }
                let outcome = self.performProbe(ip: ip, host: host,
                                                protocolID: protocolID, config: config)
                self.stateQueue.async { self.record(outcome, ip: ip) }
            }
        }

        adjustRate()
    }

    private func halt(reason: String) {
        stopTimer()
        lock.lock()
        if frozenElapsed == nil {
            frozenElapsed = max(Date().timeIntervalSince(startDate), 0.001)
        }
        running = false
        phase = "已停止"
        lock.unlock()
        appendLog(reason)
    }

    private func adjustRate() {
        lock.lock()
        let fail = failureRatioLocked(window: 60)
        let to = timeoutRatioLocked(window: 60)
        let samples = recent.count
        let elapsed = frozenElapsed ?? Date().timeIntervalSince(startDate)
        lock.unlock()

        var changed = false
        if to > 0.30 || fail > 0.45 {
            let next = min(factor * 1.15, 8.0)
            if next > factor + 0.001 {
                factor = next
                changed = true
            }
        } else if to < 0.06 && fail < 0.15 {
            let next = max(factor * 0.92, 1.0)
            if next < factor - 0.001 {
                factor = next
                changed = true
            }
        }
        if changed { scheduleTimer() }

        if fail > 0.65, elapsed > 5, samples >= 40 {
            halt(reason: String(format: "熔断：失败率 %.0f%%（超时 %.0f%%）",
                                fail * 100, to * 100))
        }
    }

    // MARK: 单条请求

    private func performProbe(ip: String, host: String, protocolID: Int32,
                              config: Config) -> ProbeOutcome {
        guard let endpoint = Sockets.endpoint(host: ip, port: config.port,
                                              sockType: SOCK_STREAM) else {
            return .failure("endpoint")
        }
        let began = Date()
        let fd: Int32
        let opened = Sockets.openTCP(endpoint, timeout: config.timeout)
        if opened.fd < 0 {
            return classify(opened.error)
        }
        fd = opened.fd

        var closed = false
        func closeNow() {
            if !closed {
                closed = true
                Sockets.closeGracefully(fd)
            }
        }
        defer { closeNow() }

        let request = MCProtocol.handshake(host: host, port: config.port,
                                          protocolID: protocolID, nextState: 1)
            + MCProtocol.statusRequest()
        let sent = Sockets.sendAll(fd, request)
        if sent.sent < 0 {
            return classify(sent.error)
        }
        lock.lock(); bytesOut += request.count + 66; lock.unlock()

        let (lengthOpt, readError) = Sockets.readVarInt(fd)
        guard let length = lengthOpt, length > 0, length <= 4 * 1024 * 1024 else {
            return readError != 0 ? classify(readError) : .failure("长度异常")
        }

        if config.partialBytes > 0, config.closeMode == .rst {
            let take = min(length, config.partialBytes)
            switch Sockets.readExactly(fd, take) {
            case .ok:
                let rtt = Date().timeIntervalSince(began) * 1000
                Sockets.resetClose(fd)
                closed = true
                lock.lock(); bytesIn += take; lock.unlock()
                return .ok(bytes: take, rtt: rtt, protocolSeen: nil)
            case .eof:
                return .failure("提前断开")
            case .failure(let code):
                return classify(code)
            }
        }

        let body: [UInt8]
        switch Sockets.readExactly(fd, length) {
        case .ok(let bytes):
            body = bytes
        case .eof:
            return .failure("提前断开")
        case .failure(let code):
            return classify(code)
        }

        guard body.first == 0 else { return .failure("响应包 id 异常") }
        let parsed = MCProtocol.parseStatus(Array(body.dropFirst()))

        if config.closeMode == .graceful {
            let stamp = Int64(Date().timeIntervalSince1970 * 1000) & 0x7FFF_FFFF_FFFF_FFFF
            if Sockets.sendAll(fd, MCProtocol.ping(stamp)).sent > 0 {
                let (pongLength, _) = Sockets.readVarInt(fd)
                if let pongLength, pongLength > 0, pongLength <= 64 {
                    _ = Sockets.readExactly(fd, pongLength)
                }
            }
        }

        let rtt = Date().timeIntervalSince(began) * 1000
        lock.lock(); bytesIn += length; lock.unlock()
        return .ok(bytes: length, rtt: rtt, protocolSeen: parsed.protocolID)
    }

    private func detectProtocol(discovery: Resolver.Discovery, config: Config) -> Int32 {
        var candidates = discovery.nodes
        if candidates.count > 4 { candidates = Array(candidates.prefix(4)) }
        for ip in candidates {
            let outcome = performProbe(ip: ip, host: discovery.host,
                                       protocolID: -1, config: config)
            if case .ok(_, _, let seen) = outcome, let seen, seen > 0 {
                return seen
            }
        }
        return -1
    }

    private func classify(_ code: Int32) -> ProbeOutcome {
        switch code {
        case EAGAIN, EWOULDBLOCK, ETIMEDOUT, EINPROGRESS:
            return .timeout
        case ECONNRESET, ECONNABORTED, EPIPE, ECONNREFUSED:
            return .reset
        default:
            return .failure("errno \(code)")
        }
    }

    // MARK: 记账

    private func record(_ outcome: ProbeOutcome, ip: String) {
        lock.lock()
        queued = max(0, queued - 1)
        switch outcome {
        case let .ok(_, rtt, _):
            okCount += 1
            rttSum += rtt
            rttMin = min(rttMin, rtt)
            rttMax = max(rttMax, rtt)
            perNode[ip, default: [0, 0]][0] += 1
            markLocked(true, timedOut: false)
        case .timeout:
            timeoutCount += 1
            perNode[ip, default: [0, 0]][1] += 1
            markLocked(false, timedOut: true)
        case .reset:
            resetCount += 1
            perNode[ip, default: [0, 0]][1] += 1
            markLocked(false, timedOut: false)
        case let .failure(reason):
            otherCount += 1
            errors[reason, default: 0] += 1
            perNode[ip, default: [0, 0]][1] += 1
            markLocked(false, timedOut: false)
        }
        lock.unlock()
    }

    private func markLocked(_ success: Bool, timedOut: Bool) {
        recent.append(success)
        recentTimeout.append(timedOut)
        if recent.count > 500 {
            recent.removeFirst(200)
            recentTimeout.removeFirst(200)
        }
    }

    private func failureRatioLocked(window: Int) -> Double {
        guard !recent.isEmpty else { return 0 }
        let slice = recent.suffix(window)
        return 1.0 - Double(slice.filter { $0 }.count) / Double(slice.count)
    }

    private func timeoutRatioLocked(window: Int) -> Double {
        guard !recentTimeout.isEmpty else { return 0 }
        let slice = recentTimeout.suffix(window)
        return Double(slice.filter { $0 }.count) / Double(slice.count)
    }

    private func isRunning() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return running
    }

    private func setPhase(_ text: String) {
        lock.lock(); phase = text; lock.unlock()
    }

    private func appendLog(_ line: String) {
        lock.lock()
        logLines.append(line)
        if logLines.count > 60 { logLines.removeFirst(logLines.count - 60) }
        lock.unlock()
    }

    private func resetState() {
        lock.lock()
        nodes = []
        handshakeHost = ""
        plannedProtocol = -1
        started = 0; okCount = 0; timeoutCount = 0; resetCount = 0; otherCount = 0
        skipped = 0; bytesIn = 0; bytesOut = 0; peakAlive = 0; queued = 0
        rttMin = .infinity; rttSum = 0; rttMax = 0
        perNode = [:]; recent = []; recentTimeout = []; errors = [:]
        srvLines = []; logLines = []; factor = 1.0
        startDate = Date(); frozenElapsed = nil; deadline = nil
        running = false; phase = "空闲"
        lock.unlock()
    }
}
