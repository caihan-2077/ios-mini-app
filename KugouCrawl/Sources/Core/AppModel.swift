import Foundation
import SwiftUI
import Combine

// MARK: - 曲库条目

struct LibItem: Identifiable, Hashable {
    var id: String { path }
    var path: String
    var fileName: String
    var title: String
    var artist: String
    var ext: String
    var size: Int
    var added: Date

    var sizeText: String {
        if size > 1048576 { return String(format: "%.1f MB", Double(size) / 1048576) }
        return String(format: "%.0f KB", Double(size) / 1024)
    }

    var isPreview: Bool { fileName.contains("试听片段") }
    var lyricPath: String { (path as NSString).deletingPathExtension + ".lrc" }
}

// MARK: - 任务

enum JobState {
    case pending, running, done, skipped, failed

    var symbol: String {
        switch self {
        case .pending: return "circle.dotted"
        case .running: return "arrow.triangle.2.circlepath"
        case .done: return "checkmark.circle.fill"
        case .skipped: return "checkmark.circle"
        case .failed: return "xmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .pending: return .secondary
        case .running: return .accentColor
        case .done: return .green
        case .skipped: return .blue
        case .failed: return .red
        }
    }
}

struct Job: Identifiable {
    let id = UUID()
    var target: String
    var title: String = ""
    var state: JobState = .pending
    var message: String = "排队中"
    var progress: Double = 0
    var path: String?
    var preview = false
    var skipped = false
    var qualityText: String = ""
    var size: Int = 0
}

// MARK: - 应用状态

@MainActor
final class AppModel: ObservableObject {
    @Published var jobs: [Job] = []
    @Published var logLines: [String] = []
    @Published var running = false
    @Published var library: [LibItem] = []

    @Published var quality: Quality = .high {
        didSet { UserDefaults.standard.set(quality.rawValue, forKey: "kg.quality") }
    }
    @Published var writeTag: Bool = true {
        didSet { UserDefaults.standard.set(writeTag, forKey: "kg.writeTag") }
    }
    @Published var workers: Int = 4 {
        didSet { UserDefaults.standard.set(workers, forKey: "kg.workers") }
    }
    @Published var rate: Double = 1.2 {
        didSet { UserDefaults.standard.set(rate, forKey: "kg.rate") }
    }
    @Published var pick: Int = 1

    // 账号
    @Published var session = KGSessionStore.shared.current
    @Published var qr: KGAPI.QRInfo?
    @Published var qrStatus = ""
    @Published var loggingIn = false

    private var loginTask: Task<Void, Never>?

    init() {
        if let q = UserDefaults.standard.string(forKey: "kg.quality"), let v = Quality(rawValue: q) {
            quality = v
        }
        if UserDefaults.standard.object(forKey: "kg.writeTag") != nil {
            writeTag = UserDefaults.standard.bool(forKey: "kg.writeTag")
        }
        if UserDefaults.standard.object(forKey: "kg.workers") != nil {
            workers = UserDefaults.standard.integer(forKey: "kg.workers")
        }
        if UserDefaults.standard.object(forKey: "kg.rate") != nil {
            rate = UserDefaults.standard.double(forKey: "kg.rate")
        }
        refreshLibrary()
        reloadSession()
    }

    // MARK: 日志

    func appendLog(_ line: String) {
        logLines.append(line)
        if logLines.count > 400 { logLines.removeFirst(logLines.count - 400) }
    }

    // MARK: 单曲下载

    func grabSingle(_ target: String) {
        guard !running else { return }
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return }
        running = true
        KGLog.shared.stage("UI: 点击下载 \(trimmed.prefix(60))")
        var job = Job(target: trimmed)
        job.state = .running
        job.message = "解析中"
        jobs.insert(job, at: 0)
        let jobID = jobs[0].id

        Task {
            let outcome = await KGEngine.grabOne(target: trimmed, quality: quality, pick: pick,
                                                 writeTag: writeTag,
                                                 onStage: { stage in
                Task { @MainActor in self.updateJob(jobID) { $0.message = stage } }
            }, onProgress: { p, done in
                Task { @MainActor in self.updateJob(jobID) { $0.progress = p } }
            })
            KGLog.shared.stage("UI: 流程返回 ok=\(outcome.ok) err=\(outcome.err ?? "-")")
            self.applyOutcome(outcome, to: jobID)
            KGLog.shared.stage("UI: 结果已写入任务列表")
            self.running = false
            KGLog.shared.stage("UI: running=false")
            self.refreshLibrary()
            KGLog.shared.stage("UI: 状态刷新完成")
        }
    }

    // MARK: 批量

    func runBatch(_ lines: [String]) {
        guard !running, !lines.isEmpty else { return }
        running = true
        var newJobs: [Job] = []
        for line in lines {
            var j = Job(target: line)
            j.state = .pending
            newJobs.append(j)
        }
        jobs = newJobs + jobs
        let ids = newJobs.map { $0.id }
        appendLog("共 \(lines.count) 条，\(workers) 线程，每条间隔 \(String(format: "%.1f", rate))s")

        let quality = self.quality
        let writeTag = self.writeTag
        let workersCount = max(1, min(workers, 8))
        let rateValue = max(0, rate)

        Task {
            let queue = LineQueue(items: Array(zip(ids, lines)))
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<workersCount {
                    group.addTask {
                        while let item = await queue.next() {
                            await MainActor.run {
                                self.updateJob(item.0) { j in
                                    j.state = .running
                                    j.message = "解析中"
                                }
                            }
                            let outcome = await KGEngine.grabOne(target: item.1, quality: quality,
                                                                 pick: 1, writeTag: writeTag,
                                                                 onStage: { stage in
                                Task { @MainActor in self.updateJob(item.0) { $0.message = stage } }
                            }, onProgress: { p, _ in
                                Task { @MainActor in self.updateJob(item.0) { $0.progress = p } }
                            })
                            await MainActor.run {
                                self.applyOutcome(outcome, to: item.0)
                            }
                            if rateValue > 0 {
                                try? await Task.sleep(nanoseconds: UInt64(rateValue * 1_000_000_000))
                            }
                        }
                    }
                }
            }
            let ok = self.jobs.filter { ids.contains($0.id) && $0.state == .done }.count
            let skip = self.jobs.filter { ids.contains($0.id) && $0.state == .skipped }.count
            let fail = self.jobs.filter { ids.contains($0.id) && $0.state == .failed }.count
            self.appendLog("合计成功 \(ok) / 跳过 \(skip) / 失败 \(fail) → \(KGEngine.downloadsURL.path)")
            self.running = false
            self.refreshLibrary()
        }
    }

    func stopAll() {
        running = false
        appendLog("已请求停止（进行中的请求会自然结束）")
    }

    private func applyOutcome(_ outcome: GrabOutcome, to id: UUID) {
        updateJob(id) { job in
            job.title = outcome.displayName
            job.progress = outcome.ok ? 1 : 0
            job.path = outcome.path
            job.preview = outcome.preview
            job.size = outcome.size
            job.qualityText = outcome.preview ? "试听\(outcome.stream?.previewSeconds ?? 60)s"
                : "\(outcome.quality)/\(outcome.via)"
            if outcome.ok {
                job.state = outcome.skipped ? .skipped : .done
                let sizeText = String(format: "%.1fMB", Double(outcome.size) / 1048576)
                if outcome.preview {
                    job.message = "试听片段 · \(sizeText)"
                    appendLog("⚠ 试听\(outcome.stream?.previewSeconds ?? 60)s [\(outcome.via)] \(job.title) \(sizeText)")
                } else if outcome.skipped {
                    job.message = "已存在，跳过"
                    appendLog("· 跳过（已存在）\(job.title)")
                } else {
                    job.message = "\(sizeText) · \(String(format: "%.1fs", outcome.cost))"
                    appendLog("✓ \(job.title) [\(outcome.quality)/\(outcome.via)] \(sizeText)")
                }
                if let w = outcome.warning { appendLog("  ! \(w)") }
            } else {
                job.state = .failed
                job.message = outcome.err ?? "失败"
                appendLog("✗ \(outcome.target) → \(job.message)")
            }
        }
    }

    private func updateJob(_ id: UUID, _ mutate: (inout Job) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        mutate(&jobs[index])
    }

    // MARK: 曲库

    func refreshLibrary() {
        KGLog.shared.stage("lib: 扫描曲库")
        let dir = KGEngine.downloadsURL
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir,
                                                                      includingPropertiesForKeys: keys,
                                                                      options: [.skipsHiddenFiles]) else {
            library = []
            return
        }
        var items: [LibItem] = []
        for url in files {
            let ext = url.pathExtension.lowercased()
            guard ["mp3", "flac", "m4a", "ogg", "wav"].contains(ext) else { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            let name = url.lastPathComponent
            var stem = (name as NSString).deletingPathExtension
            stem = stem.replacingOccurrences(of: "（试听片段）", with: "")
            var artist = "未知"
            var title = stem
            if let range = stem.range(of: " - ") {
                artist = String(stem[stem.startIndex..<range.lowerBound])
                title = String(stem[range.upperBound...])
            }
            items.append(LibItem(path: url.path,
                                 fileName: name,
                                 title: title,
                                 artist: artist,
                                 ext: ext,
                                 size: values?.fileSize ?? 0,
                                 added: values?.contentModificationDate ?? Date()))
        }
        library = items.sorted { $0.added > $1.added }
        KGLog.shared.stage("lib: \(library.count) 首")
    }

    func delete(_ item: LibItem) {
        try? FileManager.default.removeItem(atPath: item.path)
        if FileManager.default.fileExists(atPath: item.lyricPath) {
            try? FileManager.default.removeItem(atPath: item.lyricPath)
        }
        refreshLibrary()
    }

    func lyric(for item: LibItem) -> String? {
        try? String(contentsOfFile: item.lyricPath, encoding: .utf8)
    }

    // MARK: 账号

    func reloadSession() {
        session = KGSessionStore.shared.current
    }

    func startLogin() {
        guard !loggingIn else { return }
        loggingIn = true
        qrStatus = "正在获取二维码…"
        loginTask?.cancel()
        loginTask = Task {
            guard let info = await KGAPI.qrCreate() else {
                self.qrStatus = "获取二维码失败，稍后重试"
                self.loggingIn = false
                return
            }
            self.qr = info
            self.qrStatus = "用酷狗概念版 APP 「扫一扫 → 相册」选中保存的二维码"
            let result = await KGAPI.qrPoll(key: info.key) { status in
                Task { @MainActor in
                    switch status {
                    case .waiting: self.qrStatus = "等待扫码…"
                    case .scanned: self.qrStatus = "已扫码，请在手机上点「确认登录」"
                    case .success(let nick, let uid, let vip):
                        self.qrStatus = "登录成功：\(nick)（userid \(uid)，vip \(vip.isEmpty ? "-" : vip)）"
                    case .failed(let msg):
                        self.qrStatus = "✗ \(msg)"
                    }
                }
            }
            if case .success = result {
                self.reloadSession()
                self.appendLog("✓ 登录成功，已注册设备")
            }
            self.loggingIn = false
        }
    }

    func cancelLogin() {
        loginTask?.cancel()
        loggingIn = false
        qrStatus = "已取消"
    }

    func logout() {
        KGSessionStore.shared.logout()
        reloadSession()
        appendLog("已退出登录")
    }

    func saveCustomCookie(_ cookie: String) {
        KGSessionStore.shared.update { $0.customCookie = cookie.trimmingCharacters(in: .whitespacesAndNewlines) }
        reloadSession()
    }
}

/// 批量的取号队列
actor LineQueue {
    private var items: [(UUID, String)]
    init(items: [(UUID, String)]) { self.items = items }
    func next() -> (UUID, String)? {
        if items.isEmpty { return nil }
        return items.removeFirst()
    }
}
