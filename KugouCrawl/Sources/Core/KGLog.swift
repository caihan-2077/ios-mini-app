import Foundation
import Darwin

/// 崩溃/阶段追踪：所有关键阶段写进 Documents/kugou-run.log（每条立即 fsync），
/// 并注册信号处理器 + NSException 处理器，崩溃时把信号写进同一个文件。
/// 日志在「我的 → 诊断日志」里能直接看、能复制出去。
final class KGLog {
    static let shared = KGLog()

    nonisolated(unsafe) static var logFD: Int32 = -1

    private var fd: Int32 = -1
    private let queue = DispatchQueue(label: "kg.log")
    private let path: String

    static var fileURL: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("kugou-run.log")
    }

    private init() {
        path = KGLog.fileURL.path
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil)
        }
        if let size = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int, size > 512 * 1024 {
            truncate(path, 0)
        }
        fd = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        KGLog.logFD = fd
        installCrashHandlers()
        write("========== 启动 ==========")
    }

    // MARK: 写入

    func stage(_ s: String) {
        write("· \(s)")
    }

    func write(_ message: String) {
        let line = "[\(KGLog.stamp())] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        queue.sync {
            guard fd >= 0 else { return }
            data.withUnsafeBytes { raw in
                if let base = raw.baseAddress { _ = Darwin.write(fd, base, raw.count) }
            }
            fsync(fd)
        }
    }

    func readLog(maxBytes: Int = 200_000) -> String {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return "(无日志)" }
        let slice = data.count > maxBytes ? data.suffix(maxBytes) : data
        return String(data: slice, encoding: .utf8) ?? "(日志解码失败)"
    }

    func clear() {
        queue.sync {
            if fd >= 0 { close(fd) }
            truncate(path, 0)
            fd = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
            KGLog.logFD = fd
        }
    }

    // MARK: 崩溃捕获

    private func installCrashHandlers() {
        for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP] {
            signal(sig) { s in
                KGLog.writeSignalMessage(s)
                signal(s, SIG_DFL)
                raise(s)
            }
        }
        NSSetUncaughtExceptionHandler { exception in
            let text = "\n!!!! NSException \(exception.name.rawValue): \(exception.reason ?? "")\n"
                + exception.callStackSymbols.prefix(20).joined(separator: "\n") + "\n"
            KGLog.writeRaw(text)
        }
    }

    /// 仅用 write(2)，不分配内存，免得崩溃时二次崩
    static func writeSignalMessage(_ sig: Int32) {
        guard logFD >= 0 else { return }
        var buffer = [CChar](repeating: 0, count: 96)
        let head = "\n!!!! CRASH signal "
        var i = 0
        for ch in head.utf8 {
            buffer[i] = CChar(bitPattern: ch); i += 1
        }
        // 信号号转十进制（只可能是两位）
        if sig >= 10 {
            buffer[i] = CChar(bitPattern: UInt8(48 + sig / 10)); i += 1
        }
        buffer[i] = CChar(bitPattern: UInt8(48 + sig % 10)); i += 1
        buffer[i] = CChar(bitPattern: 10); i += 1
        _ = Darwin.write(logFD, &buffer, i)
        fsync(logFD)
    }

    static func writeRaw(_ text: String) {
        guard logFD >= 0 else { return }
        text.withCString { p in
            _ = Darwin.write(logFD, p, strlen(p))
        }
        fsync(logFD)
    }

    static func stamp() -> String {
        var tv = timeval()
        gettimeofday(&tv, nil)
        let sec = tv.tv_sec % 86400
        let h = sec / 3600, m = (sec % 3600) / 60, s = sec % 60
        let ms = tv.tv_usec / 1000
        return String(format: "%02d:%02d:%02d.%03d", Int32(h), Int32(m), Int32(s), Int32(ms))
    }
}
