import Foundation

struct GrabOutcome {
    var ok: Bool = false
    var target: String = ""
    var err: String?
    var meta = KGMeta()
    var stream: KGStream?
    var path: String?
    var size: Int = 0
    var via: String = ""
    var quality: String = ""
    var preview: Bool = false
    var skipped: Bool = false
    var cost: Double = 0
    var warning: String?

    var displayName: String {
        let base = meta.name.isEmpty ? String(meta.hash.prefix(12)) : meta.name
        let artist = meta.artist.isEmpty ? "未知" : meta.artist
        return "\(artist) - \(base)"
    }
}

/// 一站式抓取，对应脚本里的 grab_one()。
enum KGEngine {

    static var downloadsURL: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = base.appendingPathComponent("downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func safeName(_ raw: String, limit: Int = 120) -> String {
        let invalid = CharacterSet(charactersIn: "\\/:*?\"<>|\n\r\t")
        var s = raw.unicodeScalars.map { invalid.contains($0) ? "_" : String($0) }.joined()
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if s.isEmpty { s = "unknown" }
        return String(s.prefix(limit))
    }

    /// target: 关键词 / hash / 分享链接 / mixsong 页
    static func grabOne(target rawTarget: String,
                        quality: Quality,
                        pick: Int = 1,
                        writeTag: Bool = true,
                        dry: Bool = false,
                        onStage: (@Sendable (String) -> Void)? = nil,
                        onProgress: (@Sendable (Double, Int) -> Void)? = nil) async -> GrabOutcome {
        let started = Date()
        var out = GrabOutcome(target: rawTarget)
        KGLog.shared.stage("开始：\(rawTarget.prefix(60))")
        let target = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        if target.isEmpty {
            out.err = "目标为空"
            return out
        }

        KGLog.shared.stage("解析目标")
        let resolved = await KGAPI.resolveTarget(target)
        KGLog.shared.stage("目标解析：hash=\(resolved.hash.prefix(10)) from=\(resolved.from)")
        var meta = KGMeta()

        if resolved.hash.isEmpty {
            // 当关键词搜
            onStage?("搜索「\(target)」")
            KGLog.shared.stage("走搜索分支")
            let hits = await KGAPI.search(target, limit: max(pick, 5))
            KGLog.shared.stage("搜索命中 \(hits.count) 条")
            if hits.isEmpty {
                out.err = "搜不到"
                return out
            }
            let song = hits[min(max(pick - 1, 0), hits.count - 1)]
            meta.hash = song.hash
            meta.name = song.name
            meta.artist = song.artist
            meta.album = song.album
            meta.albumID = song.albumID
            meta.albumAudioID = song.audioID
            meta.hqHash = song.hqHash
            meta.sqHash = song.sqHash
            meta.resHash = song.resHash
            meta.duration = song.duration
            if let extra = await KGAPI.trackInfo(hash: song.hash, albumID: song.albumID,
                                                 albumAudioID: song.audioID) {
                meta.name = meta.name.isEmpty ? extra.name : meta.name
                meta.artist = meta.artist.isEmpty ? extra.artist : meta.artist
                meta.album = meta.album.isEmpty ? extra.album : meta.album
                meta.cover = extra.cover.isEmpty ? meta.cover : extra.cover
                meta.duration = meta.duration == 0 ? extra.duration : meta.duration
                meta.hqHash = meta.hqHash ?? extra.hqHash
                meta.sqHash = meta.sqHash ?? extra.sqHash
                meta.resHash = meta.resHash ?? extra.resHash
                meta.albumID = meta.albumID.isEmpty ? extra.albumID : meta.albumID
                meta.albumAudioID = meta.albumAudioID.isEmpty ? extra.albumAudioID : meta.albumAudioID
            }
            if meta.albumAudioID.isEmpty { meta.albumAudioID = song.audioID }
        } else {
            onStage?("解析曲目信息")
            if let m = await KGAPI.trackInfo(hash: resolved.hash, albumID: resolved.albumID,
                                             albumAudioID: resolved.albumAudioID) {
                meta = m
            } else {
                meta.hash = resolved.hash
                meta.name = String(resolved.hash.prefix(12))
                meta.albumID = resolved.albumID
                meta.albumAudioID = resolved.albumAudioID
            }
        }

        onStage?("补齐音质家族")
        meta = await KGAPI.enrichFromSearch(meta)
        if let extra = await KGAPI.infoExtra(hash: meta.hash) {
            if meta.cover.isEmpty { meta.cover = extra.cover }
            if meta.duration == 0 { meta.duration = extra.duration }
            if meta.fileName.isEmpty { meta.fileName = extra.fileName }
        }

        onStage?("取直链（\(quality.short)）")
        KGLog.shared.stage("取直链 \(quality.rawValue)，hq=\(meta.hqHash != nil) sq=\(meta.sqHash != nil) res=\(meta.resHash != nil)")
        var stream = await KGAPI.getStream(meta: meta, quality: quality) { msg in
            onStage?(msg)
        }
        if stream == nil && quality != .standard {
            onStage?("高音质全档不可用，改试 128k")
            stream = await KGAPI.getStream(meta: meta, quality: .standard)
        }
        guard let stream else {
            out.err = "无直链（\(quality.short)）——该曲付费且当前账号无权限，先登录或换账号"
            out.meta = meta
            return out
        }
        out.stream = stream
        out.meta = meta
        out.via = stream.via
        out.quality = stream.quality
        out.preview = stream.preview

        let ext = "." + (stream.ext.isEmpty ? "mp3" : stream.ext.lowercased())
        let suffix = stream.preview ? "（试听片段）" : ""
        let artistName = meta.artist.isEmpty ? "未知" : meta.artist
        let titleName = meta.name.isEmpty ? stream.hash : meta.name
        let fileName = safeName("\(artistName) - \(titleName)\(suffix)") + ext
        let path = downloadsURL.appendingPathComponent(fileName).path
        out.path = path

        if dry {
            out.ok = true
            out.cost = Date().timeIntervalSince(started)
            return out
        }

        // 已存在且 >200KB 自动跳过
        if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
           let size = attrs[.size] as? Int, size > 1024 * 200 {
            out.ok = true
            out.skipped = true
            out.size = size
            out.cost = Date().timeIntervalSince(started)
            return out
        }

        onStage?("下载中")
        do {
            // 试听片段的服务端 fileSize 是整曲大小，不能按 size 校验
            let expected = stream.preview ? 0 : stream.size
            let result = try await KGDownloader.download(urlString: stream.url, to: path,
                                                         expectLen: expected,
                                                         progress: onProgress)
            out.size = result.size
            out.warning = result.warning
        } catch {
            out.err = "下载失败：\(error.localizedDescription)"
            return out
        }

        onStage?("取歌词 / 封面")
        KGLog.shared.stage("标签/歌词阶段 ext=\(ext) writeTag=\(writeTag)")
        let lyric = await KGAPI.fetchLyric(hash: stream.hash, duration: meta.duration,
                                           name: meta.name, artist: meta.artist)
        let cover = await KGAPI.fetchCover(meta.cover)
        if writeTag {
            let payload = KGTag.Payload(title: meta.name, artist: meta.artist,
                                        album: meta.album, lyric: lyric, cover: cover)
            KGLog.shared.stage("写标签开始 cover=\(cover?.count ?? 0)B lyric=\(lyric?.count ?? 0)chars")
            let tagged = KGTag.write(to: path, payload: payload)
            KGLog.shared.stage("写标签结束 ok=\(tagged)")
            if !tagged, let lyric {
                KGTag.writeSidecarLRC(for: path, lyric: lyric)
            }
        } else if let lyric {
            KGTag.writeSidecarLRC(for: path, lyric: lyric)
        }

        out.ok = true
        out.cost = Date().timeIntervalSince(started)
        KGLog.shared.stage("单曲流程结束 成功 size=\(out.size)B")
        return out
    }

    /// 批量清单：一行一条，`#` 开头是注释
    static func parseList(_ text: String) -> [String] {
        text.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }
}
