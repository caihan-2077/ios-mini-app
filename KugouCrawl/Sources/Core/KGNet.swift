import Foundation

enum KGError: LocalizedError {
    case http(String)
    case notJSON(String)
    case message(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .http(let m): return m
        case .notJSON(let m): return m
        case .message(let m): return m
        case .cancelled: return "已取消"
        }
    }
}

/// 重定向追踪：记录最终 URL，同时保持跟随跳转。
final class RedirectTracker: NSObject, URLSessionTaskDelegate {
    private let lock = NSLock()
    private var finalURL: URL?

    func session(_ session: URLSession, task: URLSessionTask,
                 willPerformHTTPRedirection response: HTTPURLResponse,
                 newRequest request: URLRequest,
                 completionHandler: @escaping (URLRequest?) -> Void) {
        lock.lock()
        if let u = request.url { finalURL = u }
        lock.unlock()
        completionHandler(request)
    }

    var resolved: URL? {
        lock.lock(); defer { lock.unlock() }
        return finalURL
    }
}

enum KGHTTP {

    static let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 25
        cfg.timeoutIntervalForResource = 60
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    static func baseHeaders(ua: String = KG.defaultUA,
                            referer: String = "https://www.kugou.com/") -> [String: String] {
        [
            "User-Agent": ua,
            "Referer": referer,
            "Accept": "*/*",
        ]
    }

    /// GET 原始字节，带重试
    static func data(_ urlString: String,
                     headers: [String: String] = KGHTTP.baseHeaders(),
                     retries: Int = 3) async throws -> Data {
        guard let url = URL(string: urlString) else { throw KGError.http("URL 非法：\(urlString.prefix(80))") }
        var lastError: Error = KGError.http("未知错误")
        for attempt in 0..<max(retries, 1) {
            var req = URLRequest(url: url)
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            do {
                let (data, resp) = try await session.data(for: req)
                if let http = resp as? HTTPURLResponse, http.statusCode >= 400, http.statusCode != 416 {
                    lastError = KGError.http("HTTP \(http.statusCode) \(urlString.prefix(80))")
                } else {
                    return data
                }
            } catch {
                lastError = error
            }
            if attempt < retries - 1 {
                try? await Task.sleep(nanoseconds: UInt64(600_000_000 * (attempt + 1)))
            }
        }
        throw KGError.http("GET 失败 \(urlString.prefix(110)) → \(lastError.localizedDescription)")
    }

    /// POST 原始字节
    static func data(_ urlString: String,
                     method: String,
                     body: Data,
                     headers: [String: String],
                     retries: Int = 3) async throws -> Data {
        guard let url = URL(string: urlString) else { throw KGError.http("URL 非法") }
        var lastError: Error = KGError.http("未知错误")
        for attempt in 0..<max(retries, 1) {
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.httpBody = body
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            do {
                let (data, resp) = try await session.data(for: req)
                if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
                    lastError = KGError.http("HTTP \(http.statusCode)")
                } else {
                    return data
                }
            } catch {
                lastError = error
            }
            if attempt < retries - 1 {
                try? await Task.sleep(nanoseconds: UInt64(600_000_000 * (attempt + 1)))
            }
        }
        throw KGError.http("POST 失败 \(urlString.prefix(110)) → \(lastError.localizedDescription)")
    }

    static func json(_ urlString: String,
                     headers: [String: String] = KGHTTP.baseHeaders(),
                     retries: Int = 3) async throws -> [String: Any] {
        let raw = try await data(urlString, headers: headers, retries: retries)
        guard let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            let preview = String(data: raw.prefix(120), encoding: .utf8) ?? "<binary>"
            throw KGError.notJSON("返回不是 JSON：\(preview)")
        }
        return obj
    }

    static func json(_ urlString: String,
                     method: String,
                     body: Data,
                     headers: [String: String],
                     retries: Int = 3) async throws -> [String: Any] {
        let raw = try await data(urlString, method: method, body: body, headers: headers, retries: retries)
        guard let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            let preview = String(data: raw.prefix(120), encoding: .utf8) ?? "<binary>"
            throw KGError.notJSON("返回不是 JSON：\(preview)")
        }
        return obj
    }

    /// 跟随跳转，返回 (最终 URL, 页面文本)
    static func follow(_ urlString: String, ua: String = KG.defaultUA) async throws -> (URL, String) {
        guard let url = URL(string: urlString) else { throw KGError.http("URL 非法") }
        let tracker = RedirectTracker()
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 25
        let s = URLSession(configuration: cfg, delegate: tracker, delegateQueue: nil)
        defer { s.finishTasksAndInvalidate() }
        var req = URLRequest(url: url)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await s.data(for: req)
        let finalURL = tracker.resolved ?? (resp.url ?? url)
        return (finalURL, String(data: data, encoding: .utf8) ?? "")
    }
}

// MARK: - 宽松取值

enum KJSON {
    static func dict(_ any: Any?) -> [String: Any] {
        (any as? [String: Any]) ?? [:]
    }

    static func array(_ any: Any?) -> [Any] {
        (any as? [Any]) ?? []
    }

    static func string(_ any: Any?) -> String {
        if let s = any as? String { return s }
        if let n = any as? NSNumber { return n.stringValue }
        return ""
    }

    static func int(_ any: Any?) -> Int {
        if let i = any as? Int { return i }
        if let d = any as? Double { return Int(d) }
        if let s = any as? String { return Int(s) ?? 0 }
        if let n = any as? NSNumber { return n.intValue }
        return 0
    }

    static func double(_ any: Any?) -> Double {
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        if let s = any as? String { return Double(s) ?? 0 }
        return 0
    }
}
