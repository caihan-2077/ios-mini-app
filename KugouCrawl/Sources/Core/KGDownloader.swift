import Foundation

/// 断点续传下载器，对应脚本里的 download()。
enum KGDownloader {

    struct Result {
        var path: String
        var size: Int
        var warning: String?
    }

    static func download(urlString: String,
                         to path: String,
                         expectLen: Int = 0,
                         progress: (@Sendable (Double, Int) -> Void)? = nil) async throws -> Result {
        guard let url = URL(string: urlString) else { throw KGError.http("直链非法") }
        let tmpPath = path + ".part"
        let fm = FileManager.default
        var have = (try? fm.attributesOfItem(atPath: tmpPath)[.size] as? Int) ?? 0
        if !fm.fileExists(atPath: tmpPath) { have = 0 }

        var req = URLRequest(url: url)
        req.setValue(KG.defaultUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.kugou.com/", forHTTPHeaderField: "Referer")
        if have > 0 { req.setValue("bytes=\(have)-", forHTTPHeaderField: "Range") }

        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 600
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }

        let (bytes, resp) = try await session.bytes(for: req)
        let http = resp as? HTTPURLResponse
        let status = http?.statusCode ?? 200
        let contentLength = Int(http?.value(forHTTPHeaderField: "Content-Length") ?? "0") ?? 0
        if status != 206 && have > 0 {
            have = 0
            try? fm.removeItem(atPath: tmpPath)
        }
        let total = contentLength + (status == 206 ? have : 0)

        if !fm.fileExists(atPath: tmpPath) {
            fm.createFile(atPath: tmpPath, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: URL(fileURLWithPath: tmpPath)) else {
            throw KGError.message("无法写入临时文件")
        }
        try handle.seekToEnd()
        var done = have
        var buffer = Data()
        buffer.reserveCapacity(1 << 16)
        var lastReport = Date.distantPast

        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count >= (1 << 15) {
                try handle.write(contentsOf: buffer)
                done += buffer.count
                buffer.removeAll(keepingCapacity: true)
                if Date().timeIntervalSince(lastReport) > 0.15 {
                    lastReport = Date()
                    progress?(total > 0 ? Double(done) / Double(total) : 0, done)
                }
            }
        }
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            done += buffer.count
        }
        try handle.close()
        progress?(1.0, done)

        var warning: String?
        if expectLen > 0 && done < Int(Double(expectLen) * 0.5) {
            warning = "文件偏小（\(done) bytes），可能是试听片段"
        }

        if fm.fileExists(atPath: path) { try? fm.removeItem(atPath: path) }
        try fm.moveItem(atPath: tmpPath, toPath: path)
        return Result(path: path, size: done, warning: warning)
    }
}
