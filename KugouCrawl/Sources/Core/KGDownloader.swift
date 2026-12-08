import Foundation

/// 断点续传下载器，对应脚本里的 download()。
/// 走 URLSessionDownloadTask（不逐字节读流）：大文件不吃内存、不占主线程。
enum KGDownloader {

    struct Result {
        var path: String
        var size: Int
        var warning: String?
    }

    /// 用 delegate 拿进度和临时文件，再用 continuation 交回 async 世界
    final class FetchTask: NSObject, URLSessionDownloadDelegate {
        private let onProgress: (@Sendable (Int64, Int64) -> Void)?
        private var continuation: CheckedContinuation<(URL, Int), Error>?
        private var session: URLSession?
        private var finished = false
        private var status = 0

        init(onProgress: (@Sendable (Int64, Int64) -> Void)?) {
            self.onProgress = onProgress
        }

        func start(_ request: URLRequest) async throws -> (URL, Int) {
            try await withCheckedThrowingContinuation { cont in
                self.continuation = cont
                let cfg = URLSessionConfiguration.default
                cfg.timeoutIntervalForRequest = 60
                cfg.timeoutIntervalForResource = 900
                let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
                self.session = s
                s.downloadTask(with: request).resume()
            }
        }

        private func finish(_ result: Swift.Result<(URL, Int), Error>) {
            guard !finished else { return }
            finished = true
            continuation?.resume(with: result)
            continuation = nil
            session?.finishTasksAndInvalidate()
            session = nil
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            onProgress?(totalBytesWritten, totalBytesExpectedToWrite)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {
            status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
            // 这个回调返回后系统就删临时文件，必须同步拷走
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("kg-\(UUID().uuidString).bin")
            do {
                try FileManager.default.copyItem(at: location, to: dest)
                finish(.success((dest, status)))
            } catch {
                finish(.failure(error))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error {
                finish(.failure(error))
            } else if !finished {
                finish(.failure(KGError.message("下载结束但未拿到文件")))
            }
        }
    }

    static func download(urlString: String,
                         to path: String,
                         expectLen: Int = 0,
                         progress: (@Sendable (Double, Int) -> Void)? = nil) async throws -> Result {
        guard let url = URL(string: urlString) else { throw KGError.http("直链非法") }
        let fm = FileManager.default
        let tmpPath = path + ".part"
        var have = 0
        if let attrs = try? fm.attributesOfItem(atPath: tmpPath), let size = attrs[.size] as? Int {
            have = size
        }
        KGLog.shared.stage("下载请求 Range=\(have)")

        var req = URLRequest(url: url)
        req.setValue(KG.defaultUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.kugou.com/", forHTTPHeaderField: "Referer")
        if have > 0 { req.setValue("bytes=\(have)-", forHTTPHeaderField: "Range") }

        let delegate = FetchTask(onProgress: { written, expected in
            guard expected > 0 else { return }
            let base = Int64(have)
            let p = Double(written + base) / Double(expected + base)
            progress?(min(max(p, 0), 1), Int(written) + have)
        })

        var tmpURL: URL
        var status = 200
        do {
            (tmpURL, status) = try await delegate.start(req)
        } catch {
            KGLog.shared.stage("下载失败：\(error.localizedDescription)")
            throw error
        }
        KGLog.shared.stage("下载返回 HTTP \(status)")

        if status == 416 {
            try? fm.removeItem(atPath: tmpPath)
            var fresh = URLRequest(url: url)
            fresh.setValue(KG.defaultUA, forHTTPHeaderField: "User-Agent")
            fresh.setValue("https://www.kugou.com/", forHTTPHeaderField: "Referer")
            let retry = FetchTask(onProgress: nil)
            (tmpURL, status) = try await retry.start(fresh)
            try? fm.removeItem(atPath: tmpPath)
            try fm.moveItem(atPath: tmpURL.path, toPath: tmpPath)
            have = 0
        } else if status == 206 && have > 0 && fm.fileExists(atPath: tmpPath) {
            guard let dst = try? FileHandle(forWritingTo: URL(fileURLWithPath: tmpPath)) else {
                throw KGError.message("无法写入临时文件")
            }
            defer { try? dst.close() }
            try dst.seekToEnd()
            let src = try FileHandle(forReadingFrom: tmpURL)
            defer { try? src.close() }
            while true {
                let chunk = try src.read(upToCount: 1 << 20) ?? Data()
                if chunk.isEmpty { break }
                try dst.write(contentsOf: chunk)
            }
            try? fm.removeItem(at: tmpURL)
        } else {
            try? fm.removeItem(atPath: tmpPath)
            try fm.moveItem(atPath: tmpURL.path, toPath: tmpPath)
            have = 0
        }

        var finalSize = 0
        if let attrs = try? fm.attributesOfItem(atPath: tmpPath), let size = attrs[.size] as? Int {
            finalSize = size
        }
        var warning: String?
        if expectLen > 0 && finalSize < Int(Double(expectLen) * 0.5) {
            warning = "文件偏小（\(finalSize) bytes），可能是试听片段"
        }
        progress?(1.0, finalSize)

        if fm.fileExists(atPath: path) { try? fm.removeItem(atPath: path) }
        try fm.moveItem(atPath: tmpPath, toPath: path)
        KGLog.shared.stage("下载完成 \(finalSize / 1024)KB")
        return Result(path: path, size: finalSize, warning: warning)
    }
}
