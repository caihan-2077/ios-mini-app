import Foundation

// MARK: - 数据模型

struct KGTrack: Identifiable, Hashable {
    var id: String { hash }
    var name: String = ""
    var artist: String = ""
    var album: String = ""
    var albumID: String = ""
    var hash: String = ""
    var hqHash: String?
    var sqHash: String?
    var resHash: String?
    var audioID: String = ""
    var mixID: String = ""
    var duration: Int = 0

    var durationText: String {
        let s = max(duration, 0)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// 音质档位标注
    var qualityTags: [String] {
        var out: [String] = []
        if !hash.isEmpty { out.append("标准") }
        if hqHash != nil { out.append("高品") }
        if sqHash != nil { out.append("无损") }
        if resHash != nil { out.append("HiRes") }
        return out
    }
}

struct KGMeta {
    var hash: String = ""
    var hqHash: String?
    var sqHash: String?
    var resHash: String?
    var albumID: String = ""
    var albumAudioID: String = ""
    var name: String = ""
    var artist: String = ""
    var album: String = ""
    var duration: Int = 0
    var cover: String = ""
    var privilege: Int = 0
    var fileName: String = ""

    var safeTitle: String {
        let n = name.isEmpty ? String(hash.prefix(12)) : name
        return n
    }
}

struct KGStream {
    var url: String = ""
    var ext: String = "mp3"
    var via: String = ""
    var quality: String = ""
    var bitrate: Int = 0
    var size: Int = 0
    var preview: Bool = false
    var previewSeconds: Int?
    var hash: String = ""
    var requested: String = ""

    var kbpsText: String {
        bitrate > 0 ? "\(Int((Double(bitrate) / 1000).rounded()))kbps" : "-"
    }

    var sizeText: String {
        if size > 0 { return String(format: "%.1fMB", Double(size) / 1048576.0) }
        return "-"
    }
}

struct KGResolved {
    var hash: String = ""
    var albumID: String = ""
    var albumAudioID: String = ""
    var mixID: String = ""
    var from: String = ""
}

// MARK: - 接口

enum KGAPI {

    // MARK: 搜索

    static func search(_ keyword: String, limit: Int = 10, page: Int = 1) async -> [KGTrack] {
        var out: [KGTrack] = []
        let q = KGQuery.build([
            ("keyword", keyword), ("platform", "WebFilter"), ("format", "json"),
            ("page", "\(page)"), ("pagesize", "\(limit)"),
        ])
        if let data = try? await KGHTTP.json("\(KG.searchURL)?\(q)") {
            let lists = KJSON.array(KJSON.dict(data["data"])["lists"])
            for item in lists {
                let it = KJSON.dict(item)
                let fileHash = KJSON.string(it["FileHash"]).lowercased()
                if fileHash.isEmpty { continue }
                var t = KGTrack()
                t.name = clean(KJSON.string(it["SongName"]))
                t.artist = clean(KJSON.string(it["SingerName"]))
                t.album = clean(KJSON.string(it["AlbumName"]))
                t.albumID = KJSON.string(it["AlbumID"])
                t.hash = fileHash
                t.hqHash = nonEmpty(KJSON.string(it["HQFileHash"]).lowercased())
                t.sqHash = nonEmpty(KJSON.string(it["SQFileHash"]).lowercased())
                t.resHash = nonEmpty(KJSON.string(it["ResFileHash"]).lowercased())
                t.audioID = KJSON.string(it["AudioID"])
                t.mixID = KJSON.string(it["MixSongID"])
                t.duration = KJSON.int(it["Duration"])
                out.append(t)
            }
        }

        if out.isEmpty {
            let q2 = KGQuery.build([
                ("format", "json"), ("keyword", keyword), ("page", "\(page)"),
                ("pagesize", "\(limit)"), ("showtype", "1"),
            ])
            if let data = try? await KGHTTP.json("\(KG.searchURLMobile)?\(q2)") {
                for item in KJSON.array(KJSON.dict(data["data"])["info"]) {
                    let it = KJSON.dict(item)
                    let h = KJSON.string(it["hash"]).lowercased()
                    if h.isEmpty { continue }
                    var t = KGTrack()
                    t.name = clean(KJSON.string(it["songname"]))
                    t.artist = clean(KJSON.string(it["singername"]))
                    t.album = clean(KJSON.string(it["album_name"]))
                    t.albumID = KJSON.string(it["album_id"])
                    t.hash = h
                    t.hqHash = nonEmpty(KJSON.string(it["320hash"]).lowercased())
                    t.sqHash = nonEmpty(KJSON.string(it["sqhash"]).lowercased())
                    t.audioID = KJSON.string(it["audio_id"])
                    t.mixID = KJSON.string(it["mixsongid"])
                    t.duration = KJSON.int(it["duration"])
                    out.append(t)
                }
            }
        }
        return Array(out.prefix(limit))
    }

    private static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "<em>", with: "")
            .replacingOccurrences(of: "</em>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func nonEmpty(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    // MARK: 目标解析（等价 resolve_target）

    static func resolveTarget(_ raw: String) async -> KGResolved {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))

        if isHash32(t) {
            return KGResolved(hash: t.lowercased(), from: "hash")
        }
        let lower = t.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else {
            return KGResolved()   // 交给搜索分支
        }

        var finalURL = t
        var page = ""
        if let (u, html) = try? await KGHTTP.follow(t) {
            finalURL = u.absoluteString
            page = html
            KGLog.shared.stage("跟随跳转 → \(finalURL.prefix(80)) html=\(html.count)B")
        } else {
            KGLog.shared.stage("跟随跳转失败，按原串继续")
        }

        let query = URL(string: finalURL)?.query ?? ""
        for key in ["hash", "filehash"] {
            if let v = KGQuery.value(inQuery: query, key: key), isHash32(v) {
                return KGResolved(hash: v.lowercased(),
                                  albumID: KGQuery.value(inQuery: query, key: "album_id") ?? "",
                                  albumAudioID: KGQuery.value(inQuery: query, key: "album_audio_id") ?? "",
                                  from: "url-query")
            }
        }

        if let h = firstMatch(#"#hash=([0-9a-fA-F]{32})"#, in: t) ?? firstMatch(#"hash=([0-9a-fA-F]{32})"#, in: t) {
            return KGResolved(hash: h.lowercased(), from: "fragment")
        }

        if page.isEmpty {
            if let data = try? await KGHTTP.data(finalURL), let s = String(data: data, encoding: .utf8) {
                page = s
            }
        }

        let candidates = allMatches(#"[0-9a-fA-F]{32}"#, in: page)
        var album = ""
        if let a = firstMatch(#""?album_?id"?\s*[:=]\s*"?(\d{3,})"#, in: page) { album = a }
        var audio = ""
        if let a = firstMatch(#""?(?:album_)?audio_?id"?\s*[:=]\s*"?(\d{4,})"#, in: page) { audio = a }

        if !candidates.isEmpty {
            let preferred = firstMatch(#""hash"\s*:\s*"([0-9a-fA-F]{32})""#, in: page) ?? candidates[0]
            return KGResolved(hash: preferred.lowercased(), albumID: album,
                              albumAudioID: audio, from: "page")
        }

        if let mix = firstMatch(#"mixsong/([0-9A-Za-z]+)\.html"#, in: finalURL) {
            return KGResolved(albumID: album, mixID: mix, from: "mixsong")
        }
        return KGResolved(albumID: album, albumAudioID: audio, from: "unknown")
    }

    static func isHash32(_ s: String) -> Bool {
        firstMatch(#"^[0-9a-fA-F]{32}$"#, in: s) != nil
    }

    static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        if m.numberOfRanges > 1, m.range(at: 1).location != NSNotFound {
            return ns.substring(with: m.range(at: 1))
        }
        return ns.substring(with: m.range(at: 0))
    }

    static func allMatches(_ pattern: String, in text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range(at: 0)) }
    }

    // MARK: 曲目详情（等价 track_info）

    static func trackInfo(hash: String, albumID: String, albumAudioID: String) async -> KGMeta? {
        let body: [String: Any] = [
            "area_code": "1", "show_privilege": "1", "show_album_info": "1", "is_publish": "",
            "appid": 1005, "clientver": 11451, "mid": "211008", "dfid": "-",
            "clienttime": Int(Date().timeIntervalSince1970), "key": KG.webSignKey,
            "data": [["hash": hash.uppercased(), "album_audio_id": albumAudioID.isEmpty ? "0" : albumAudioID]],
        ]
        let headers: [String: String] = [
            "Content-Type": "application/json",
            "KG-THash": "13a3164", "KG-RC": "1", "KG-Fake": "0", "KG-RF": "00869891",
            "User-Agent": "Android712-AndroidPhone-11451-376-0-FeeCacheUpdate-wifi",
            "x-router": "kmr.service.kugou.com",
        ]
        for attempt in 0..<3 {
            var payload = body
            payload["clienttime"] = Int(Date().timeIntervalSince1970)
            if let raw = try? JSONSerialization.data(withJSONObject: payload),
               let data = try? await KGHTTP.json(KG.albumAudioGateway, method: "POST", body: raw, headers: headers) {
                if let flat = flattenTrack(data),
                   let meta = parseMeta(flat, fallbackHash: hash, albumID: albumID, albumAudioID: albumAudioID) {
                    return meta
                }
            }
            if attempt < 2 {
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
        }
        return nil
    }

    private static func flattenTrack(_ data: [String: Any]) -> [String: Any]? {
        let arr = KJSON.array(data["data"])
        guard let first = arr.first else { return nil }
        if let inner = first as? [Any] {
            guard let head = inner.first else { return nil }
            let d = KJSON.dict(head)
            return d.isEmpty ? nil : d
        }
        let d = KJSON.dict(first)
        return d.isEmpty ? nil : d
    }

    private static func parseMeta(_ flat: [String: Any], fallbackHash: String,
                                  albumID: String, albumAudioID: String) -> KGMeta? {
        var m = KGMeta()
        let albumInfo = KJSON.dict(flat["album_info"])
        m.name = KJSON.string(flat["songname"]).isEmpty
            ? KJSON.string(flat["audio_name"]) : KJSON.string(flat["songname"])
        let authors = KJSON.array(flat["authors"])
        if !authors.isEmpty {
            m.artist = authors.map { KJSON.string(KJSON.dict($0)["author_name"]) }
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
        }
        if m.artist.isEmpty { m.artist = KJSON.string(flat["author_name"]) }
        m.album = KJSON.string(albumInfo["album_name"]).isEmpty
            ? KJSON.string(flat["album_name"]) : KJSON.string(albumInfo["album_name"])
        m.duration = KJSON.int(flat["timelength"])
        let h = KJSON.string(flat["hash"]).lowercased()
        m.hash = h.isEmpty ? fallbackHash.lowercased() : h
        m.hqHash = nonEmpty(KJSON.string(flat["hash_320"]).lowercased())
        m.sqHash = nonEmpty(KJSON.string(flat["hash_flac"]).lowercased())
        let res = KJSON.string(flat["hash_high"]).isEmpty
            ? KJSON.string(flat["hash_super"]) : KJSON.string(flat["hash_high"])
        m.resHash = nonEmpty(res.lowercased())
        let aID = KJSON.string(albumInfo["album_id"])
        m.albumID = aID.isEmpty ? albumID : aID
        let aaID = KJSON.string(flat["album_audio_id"])
        m.albumAudioID = aaID.isEmpty ? albumAudioID : aaID
        let cover = KJSON.string(albumInfo["cover"])
        m.cover = cover.isEmpty ? KJSON.string(flat["img_url"]) : cover
        m.privilege = KJSON.int(flat["privilege"])
        if m.name.isEmpty && m.hash.isEmpty { return nil }
        return m
    }

    // MARK: 直链

    static func urlConcept(hash: String, quality: Quality,
                           albumID: String, albumAudioID: String,
                           allowRetry: Bool = true) async -> KGStream? {
        let cookie = KGSessionStore.shared.effectiveCookie()
        if cookie.isEmpty {
            KGLog.shared.stage("c1 无 cookie，跳过 concept")
            return nil
        }
        KGLog.shared.stage("c1 cookie \(cookie.count) 字符")
        var st = KGSessionStore.shared.current
        if st.device.dfid.isEmpty || st.device.dfid == "-" {
            KGLog.shared.stage("c2 dfid 缺失，尝试注册设备")
            guard await registerDevice() != nil else {
                KGLog.shared.stage("c2 设备注册失败，跳过 concept")
                return nil
            }
            st = KGSessionStore.shared.current
            KGLog.shared.stage("c2 设备注册完成")
        } else {
            KGLog.shared.stage("c2 dfid 就绪")
        }
        let mid = nonEmpty(KGSessionStore.shared.cookieValue(cookie, key: "KUGOU_API_MID"))
            ?? nonEmpty(st.device.mid) ?? KGCrypto.randMid()
        let userid = nonEmpty(KGSessionStore.shared.cookieValue(cookie, key: "userid")) ?? "0"
        let token = KGSessionStore.shared.cookieValue(cookie, key: "token")
        KGLog.shared.stage("c3 mid/userid \(mid.count)/\(userid.count) token=\(token.isEmpty ? "无" : "有")")

        var dict: [String: String] = [
            "dfid": st.device.dfid.isEmpty ? "-" : st.device.dfid,
            "mid": mid, "uuid": "-", "appid": KG.appidConcept,
            "clientver": KG.clientVerConcept,
            "clienttime": "\(Int(Date().timeIntervalSince1970))",
            "token": token, "userid": userid,
            "album_id": albumID.isEmpty ? "0" : albumID, "area_code": "1",
            "hash": hash.lowercased(), "ssa_flag": "is_fromtrack", "version": "11436",
            "page_id": KG.pageID, "quality": KG.qualityMap[quality.rawValue] ?? "128",
            "album_audio_id": albumAudioID.isEmpty ? "0" : albumAudioID,
            "behavior": "play", "pid": "411", "cmd": "26", "pidversion": "3001",
            "IsFreePart": "0", "ppage_id": KG.pPageID, "cdnBackup": "1",
            "kcard": "0", "module": "",
        ]
        let key = KGCrypto.signKey(hash: hash, appid: KG.appidConcept, mid: mid, userid: userid)
        dict["key"] = key
        let signature = KGCrypto.signParams(dict, secret: KG.signSecret)
        dict["signature"] = signature
        KGLog.shared.stage("c4 签名完成")

        let order: [String] = [
            "dfid", "mid", "uuid", "appid", "clientver", "clienttime", "token", "userid",
            "album_id", "area_code", "hash", "ssa_flag", "version", "page_id", "quality",
            "album_audio_id", "behavior", "pid", "cmd", "pidversion", "IsFreePart",
            "ppage_id", "cdnBackup", "kcard", "module", "key", "signature",
        ]
        var pairs: [(String, String)] = []
        for k in order { pairs.append((k, dict[k] ?? "")) }
        let query = KGQuery.build(pairs)
        KGLog.shared.stage("c5 查询串 \(query.count) 字符")

        var headers = KG.conceptHeaders
        headers["Cookie"] = cookie
        KGLog.shared.stage("c6 发请求 \(quality.short)")

        guard let data = try? await KGHTTP.json("\(KG.urlV5)?\(query)", headers: headers) else {
            KGLog.shared.stage("c7 请求失败/非 JSON")
            return nil
        }
        KGLog.shared.stage("c7 响应到达 keys=\(data.keys.count)")

        let errcode = KJSON.string(data["errcode"])
        if (errcode == "20006" || errcode == "20028") && allowRetry {
            KGLog.shared.stage("c8 errcode=\(errcode)，重注册设备后重试")
            if await registerDevice() != nil {
                return await urlConcept(hash: hash, quality: quality, albumID: albumID,
                                        albumAudioID: albumAudioID, allowRetry: false)
            }
            return nil
        }

        let status = KJSON.int(data["status"])
        KGLog.shared.stage("c8 concept-v5 \(quality.short) status=\(status) errcode=\(errcode)")
        if status == 1 {
            if let s = stream(from: data, quality: quality, via: "concept-v5") {
                KGLog.shared.stage("c9 拿到直链 .\(s.ext)")
                return s
            }
        }
        return nil
    }

    /// 会员曲兜底：IsFreePart=1 拿免费试听片段（一般前 60 秒 128k）
    static func urlPreview(hash: String, albumID: String, albumAudioID: String) async -> KGStream? {
        let cookie = KGSessionStore.shared.effectiveCookie()
        if cookie.isEmpty { return nil }
        let st = KGSessionStore.shared.current
        if st.device.dfid.isEmpty || st.device.dfid == "-" { return nil }
        let mid = nonEmpty(KGSessionStore.shared.cookieValue(cookie, key: "KUGOU_API_MID"))
            ?? nonEmpty(st.device.mid) ?? KGCrypto.randMid()
        let userid = nonEmpty(KGSessionStore.shared.cookieValue(cookie, key: "userid")) ?? "0"

        var dict: [String: String] = [
            "dfid": st.device.dfid, "mid": mid, "uuid": "-", "appid": KG.appidConcept,
            "clientver": KG.clientVerConcept,
            "clienttime": "\(Int(Date().timeIntervalSince1970))",
            "token": KGSessionStore.shared.cookieValue(cookie, key: "token"),
            "userid": userid,
            "album_id": albumID.isEmpty ? "0" : albumID, "area_code": "1",
            "hash": hash.lowercased(), "ssa_flag": "is_fromtrack", "version": "11436",
            "page_id": KG.pageID, "quality": "128",
            "album_audio_id": albumAudioID.isEmpty ? "0" : albumAudioID,
            "behavior": "play", "pid": "411", "cmd": "26", "pidversion": "3001",
            "IsFreePart": "1", "ppage_id": KG.pPageID, "cdnBackup": "1",
            "kcard": "0", "module": "",
        ]
        dict["key"] = KGCrypto.signKey(hash: hash, appid: KG.appidConcept, mid: mid, userid: userid)
        let previewSig = KGCrypto.signParams(dict, secret: KG.signSecret)
        dict["signature"] = previewSig

        let ordered: [(String, String)] = [
            ("dfid", dict["dfid"] ?? "-"), ("mid", mid), ("uuid", "-"),
            ("appid", dict["appid"] ?? KG.appidConcept),
            ("clientver", dict["clientver"] ?? KG.clientVerConcept),
            ("clienttime", dict["clienttime"] ?? ""),
            ("token", dict["token"] ?? ""), ("userid", userid),
            ("album_id", dict["album_id"] ?? "0"), ("area_code", "1"),
            ("hash", dict["hash"] ?? ""), ("ssa_flag", "is_fromtrack"),
            ("version", "11436"), ("page_id", KG.pageID), ("quality", "128"),
            ("album_audio_id", dict["album_audio_id"] ?? "0"), ("behavior", "play"),
            ("pid", "411"), ("cmd", "26"), ("pidversion", "3001"), ("IsFreePart", "1"),
            ("ppage_id", KG.pPageID), ("cdnBackup", "1"), ("kcard", "0"), ("module", ""),
            ("key", dict["key"] ?? ""), ("signature", dict["signature"] ?? ""),
        ]

        var headers = KG.conceptHeaders
        headers["Cookie"] = cookie

        guard let data = try? await KGHTTP.json("\(KG.urlV5)?\(KGQuery.build(ordered))", headers: headers),
              KJSON.int(data["status"]) == 1 else { return nil }
        guard var s = stream(from: data, quality: .standard, via: "concept-preview") else { return nil }
        s.preview = true
        s.quality = "preview"
        let offset = KJSON.dict(data["hash_offset"])
        let endMS = KJSON.double(offset["end_ms"])
        s.previewSeconds = endMS > 0 ? Int((endMS / 1000).rounded()) : nil
        return s
    }

    /// 免登录 playInfo
    static func urlFree(hash: String) async -> KGStream? {
        guard let data = try? await KGHTTP.json(KG.playInfoURL + hash.uppercased(),
                                                headers: KGHTTP.baseHeaders(referer: "http://m.kugou.com/")) else {
            return nil
        }
        guard let u = nonEmpty(KJSON.string(data["url"])) else {
            KGLog.shared.stage("playInfo 无直链")
            return nil
        }
        KGLog.shared.stage("playInfo 拿到直链 .\(KJSON.string(data["extName"]))")
        var s = KGStream()
        s.url = u
        s.ext = nonEmpty(KJSON.string(data["extName"])) ?? "mp3"
        s.via = "playInfo-free"
        s.quality = "standard"
        s.bitrate = KJSON.int(data["bitRate"])
        return s
    }

    /// trackercdn 多 key 变体
    static func urlTracker(hash: String, quality: Quality) async -> KGStream? {
        let variants = [
            KGCrypto.md5(hash.lowercased() + "kgcloudv2"),
            KGCrypto.md5(hash.uppercased() + "kgcloudv2"),
            KGCrypto.md5(hash.lowercased() + "kgcloudv2" + "1005"),
            KGCrypto.md5(hash.lowercased() + "kgcloudv2" + "1005" + "211008" + "0"),
        ]
        let br = KG.brMap[quality.rawValue] ?? "128"
        for key in variants {
            let q = KGQuery.build([
                ("key", key), ("hash", hash.uppercased()), ("br", br),
                ("appid", "1005"), ("pid", "2"), ("cmd", "25"), ("behavior", "play"),
            ])
            guard let data = try? await KGHTTP.json("\(KG.trackerV2)?\(q)",
                                                    headers: KGHTTP.baseHeaders(referer: "http://m.kugou.com/")) else {
                continue
            }
            if KJSON.int(data["status"]) != 1 {
                KGLog.shared.stage("tracker-v2 变体不可用 status=\(KJSON.int(data["status"]))")
                continue
            }
            var u = ""
            if let arr = data["url"] as? [Any], let first = arr.first {
                u = KJSON.string(first)
            } else {
                u = KJSON.string(data["url"])
            }
            u = u.trimmingCharacters(in: .whitespacesAndNewlines)
            if u.isEmpty { continue }
            var s = KGStream()
            s.url = u
            s.ext = nonEmpty(KJSON.string(data["extName"])) ?? "mp3"
            s.via = "tracker-v2"
            s.quality = quality.rawValue
            s.bitrate = KJSON.int(data["bitRate"])
            return s
        }
        return nil
    }

    private static func stream(from data: [String: Any], quality: Quality, via: String) -> KGStream? {
        var u = ""
        if let arr = data["url"] as? [Any], let first = arr.first {
            u = KJSON.string(first)
        } else {
            u = KJSON.string(data["url"])
        }
        u = u.trimmingCharacters(in: .whitespacesAndNewlines)
        if u.isEmpty { return nil }
        var s = KGStream()
        s.url = u
        s.ext = nonEmpty(KJSON.string(data["extName"])) ?? "mp3"
        s.via = via
        s.quality = quality.rawValue
        s.bitrate = KJSON.int(data["bitRate"])
        s.size = KJSON.int(data["fileSize"])
        return s
    }

    /// 二维降级：hash 家族（res→sq→hq→base）× 音质阶梯
    static func getStream(meta: KGMeta, quality: Quality, allowFreeOnly: Bool = false,
                          progress: (@Sendable (String) -> Void)? = nil) async -> KGStream? {
        var fields: [(String, Quality)] = []
        switch quality {
        case .hires:
            fields = [("res", .hires), ("sq", .lossless), ("hq", .high), ("base", .standard)]
        case .lossless:
            fields = [("sq", .lossless), ("hq", .high), ("base", .standard)]
        case .high:
            fields = [("hq", .high), ("base", .standard)]
        case .standard:
            fields = [("base", .standard)]
        }

        var tried = Set<String>()
        for (field, baseQuality) in fields {
            var h = ""
            switch field {
            case "res": h = meta.resHash ?? ""
            case "sq": h = meta.sqHash ?? ""
            case "hq": h = meta.hqHash ?? ""
            default: h = meta.hash
            }
            h = h.trimmingCharacters(in: .whitespaces)
            if h.isEmpty { continue }
            guard let startIndex = KG.qualityOrder.firstIndex(of: baseQuality.rawValue) else { continue }
            for qName in KG.qualityOrder[startIndex...] {
                guard let q = Quality(rawValue: qName) else { continue }
                let key = "\(h)-\(q.rawValue)"
                if tried.contains(key) { continue }
                tried.insert(key)

                KGLog.shared.stage("g1 尝试 hash=\(h.prefix(8)) q=\(q.short) concept")
                if let s = await urlConcept(hash: h, quality: q,
                                            albumID: meta.albumID,
                                            albumAudioID: meta.albumAudioID) {
                    var out = s
                    out.hash = h
                    out.requested = q.rawValue
                    return out
                }
                KGLog.shared.stage("g2 尝试 playInfo")
                if let r = await urlFree(hash: h) {
                    var out = r
                    out.hash = h
                    out.requested = q.rawValue
                    return out
                }
                KGLog.shared.stage("g3 尝试 tracker-v2")
                if let r = await urlTracker(hash: h, quality: q) {
                    var out = r
                    out.hash = h
                    out.requested = q.rawValue
                    return out
                }
                progress?("\(q.short) 不可用，降一档")
            }
            if allowFreeOnly { break }
        }

        // 全部档位被会员墙拦下 → 免费试听片段
        let h = meta.hash.trimmingCharacters(in: .whitespaces)
        if !h.isEmpty && !allowFreeOnly {
            if let r = await urlPreview(hash: h, albumID: meta.albumID, albumAudioID: meta.albumAudioID) {
                var out = r
                out.hash = h
                out.requested = "preview"
                return out
            }
        }
        return nil
    }

    // MARK: 补元信息

    /// playInfo 兜底：补封面、时长、文件名
    static func infoExtra(hash: String) async -> KGMeta? {
        guard !hash.isEmpty,
              let data = try? await KGHTTP.json(KG.playInfoURL + hash.uppercased(),
                                                headers: KGHTTP.baseHeaders(referer: "http://m.kugou.com/")) else {
            return nil
        }
        var m = KGMeta()
        m.cover = KJSON.string(data["imgUrl"])
        let len = KJSON.int(data["timeLength"])
        if len > 0 { m.duration = len > 10000 ? len / 1000 : len }
        m.fileName = KJSON.string(data["fileName"])
        return m
    }

    /// 网关常不给 hq/sq hash，用搜索结果补齐
    static func enrichFromSearch(_ meta: KGMeta) async -> KGMeta {
        if meta.hqHash != nil && meta.sqHash != nil { return meta }
        let normName = norm(meta.name)
        if normName.count < 2 { return meta }
        var out = meta
        let hits = await search("\(meta.name) \(meta.artist)".trimmingCharacters(in: .whitespaces), limit: 10)
        for h in hits {
            if norm(h.name) != normName { continue }
            if out.hqHash == nil, let v = h.hqHash { out.hqHash = v }
            if out.sqHash == nil, let v = h.sqHash { out.sqHash = v }
            if out.resHash == nil, let v = h.resHash { out.resHash = v }
            if out.albumID.isEmpty && !h.albumID.isEmpty { out.albumID = h.albumID }
            if out.albumAudioID.isEmpty && !h.audioID.isEmpty { out.albumAudioID = h.audioID }
            if out.duration == 0 { out.duration = h.duration }
            break
        }
        return out
    }

    static func norm(_ s: String) -> String {
        let drop = Set(" \t\n-_/()（）[]【】.,!?、·'".map { $0 })
        return String(s.lowercased().filter { !drop.contains($0) })
    }

    // MARK: 歌词 / 封面

    static func fetchLyric(hash: String, duration: Int, name: String, artist: String) async -> String? {
        var candidates: [[String: Any]] = []
        let q = KGQuery.build([("ver", "1"), ("man", "yes"), ("client", "mobi"),
                               ("keyword", ""), ("duration", ""), ("hash", hash.lowercased())])
        if let data = try? await KGHTTP.json("\(KG.krcSearch)?\(q)") {
            candidates = KJSON.array(data["candidates"]).map { KJSON.dict($0) }
        }

        let exact = candidates.filter { KJSON.string($0["hash"]).lowercased() == hash.lowercased() }
        if let first = exact.first, let txt = await lyricText(first) {
            return txt
        }

        if !candidates.isEmpty {
            let want = norm(name)
            var pool = candidates.filter { c in
                if want.isEmpty { return true }
                let song = norm(KJSON.string(c["song"]))
                return song.contains(want) || want.contains(song)
            }
            if pool.isEmpty && want.isEmpty { pool = candidates }
            if !pool.isEmpty {
                let pick: [String: Any]
                if duration > 0 {
                    pick = pool.min { abs(KJSON.int($0["duration"]) - duration) < abs(KJSON.int($1["duration"]) - duration) }!
                } else {
                    pick = pool[0]
                }
                if let txt = await lyricText(pick) { return txt }
            }
        }

        let kw = "\(name) \(artist)".trimmingCharacters(in: .whitespaces)
        if !kw.isEmpty {
            let q2 = KGQuery.build([("ver", "1"), ("man", "yes"), ("client", "mobi"),
                                    ("duration", "0"), ("keyword", kw)])
            if let data = try? await KGHTTP.json("\(KG.krcSearch)?\(q2)") {
                let list = KJSON.array(data["candidates"]).map { KJSON.dict($0) }.prefix(5)
                for c in list {
                    let want = norm(name)
                    if !want.isEmpty && !norm(KJSON.string(c["song"])).contains(want) { continue }
                    if let txt = await lyricText(c) { return txt }
                }
            }
        }
        return nil
    }

    private static func lyricText(_ candidate: [String: Any]) async -> String? {
        let q = KGQuery.build([("ver", "1"), ("client", "pc"),
                               ("id", KJSON.string(candidate["id"])),
                               ("accesskey", KJSON.string(candidate["accesskey"])),
                               ("fmt", "lrc"), ("charset", "utf8")])
        guard let data = try? await KGHTTP.json("\(KG.krcDownload)?\(q)") else { return nil }
        let content = KJSON.string(data["content"])
        if content.isEmpty { return nil }
        guard let raw = Data(base64Encoded: content),
              let text = String(data: raw, encoding: .utf8) else { return nil }
        return text.replacingOccurrences(of: "\r\n", with: "\n")
    }

    static func fetchCover(_ url: String) async -> Data? {
        if url.isEmpty { return nil }
        let real = url.replacingOccurrences(of: "{size}", with: "480")
        return try? await KGHTTP.data(real)
    }

    // MARK: 设备注册（r_register_dev → dfid）

    @discardableResult
    static func registerDevice() async -> String? {
        KGLog.shared.stage("r1 设备注册开始")
        var st = KGSessionStore.shared.current
        var dev = st.device
        if dev.guid.isEmpty || dev.mid.isEmpty {
            dev = KGSessionStore.shared.device()
            st = KGSessionStore.shared.current
        }
        KGLog.shared.stage("r1b guid/mid \(dev.guid.count)/\(dev.mid.count)")
        let payload: [String: Any] = [
            "availableRamSize": 4983533568, "availableRomSize": 48114719,
            "availableSDSize": 48114717, "basebandVer": "", "batteryLevel": 100,
            "batteryStatus": 3, "brand": "Redmi", "buildSerial": "unknown",
            "device": "marble", "imei": dev.guid, "imsi": "", "manufacturer": "Xiaomi",
            "uuid": dev.guid, "accelerometer": false, "accelerometerValue": "",
            "gravity": false, "gravityValue": "", "gyroscope": false, "gyroscopeValue": "",
            "light": false, "lightValue": "", "magnetic": false, "magneticValue": "",
            "orientation": false, "orientationValue": "", "pressure": false,
            "pressureValue": "", "step_counter": false, "step_counterValue": "",
            "temperature": false, "temperatureValue": "",
        ]
        guard let enc = KGCrypto.playlistEncrypt(payload) else {
            KGLog.shared.stage("r2 AES 加密失败")
            return nil
        }
        KGLog.shared.stage("r2 AES 完成 body=\(enc.body.count)B")
        let inner: [String: Any] = [
            "aes": enc.tempKey,
            "uid": Int(st.userid) ?? 0,
            "token": st.token,
        ]
        guard let plain = try? JSONSerialization.data(withJSONObject: inner) else {
            KGLog.shared.stage("r3 明文序列化失败")
            return nil
        }
        KGLog.shared.stage("r3 明文 \(plain.count)B，开始 RSA")
        guard let pHex = KGCrypto.rsaEncryptPKCS1(plain) else {
            KGLog.shared.stage("r3 RSA 失败")
            return nil
        }
        KGLog.shared.stage("r3 RSA 完成 \(pHex.count) hex")

        var q: [String: String] = [
            "dfid": "-", "mid": dev.mid, "uuid": "-", "appid": KG.appidConcept,
            "clientver": KG.clientVerConcept,
            "clienttime": "\(Int(Date().timeIntervalSince1970))",
            "part": "1", "platid": "1", "p": pHex,
        ]
        let bodyForSign = q.keys.sorted().map { "\($0)=\(q[$0] ?? "")" }.joined()
        let signature = KGCrypto.md5(KG.signSecret + bodyForSign + enc.body + KG.signSecret)
        q["signature"] = signature
        let ordered = q.keys.sorted().map { ($0, q[$0] ?? "") }
        KGLog.shared.stage("r4 签名完成，发 POST")

        var headers = KG.conceptHeaders
        headers["Content-Type"] = "text/plain;charset=UTF-8"

        guard let raw = try? await KGHTTP.data("\(KG.registerDevice)?\(KGQuery.build(ordered))",
                                               method: "POST",
                                               body: Data(enc.body.utf8),
                                               headers: headers) else {
            KGLog.shared.stage("r5 请求失败")
            return nil
        }
        KGLog.shared.stage("r5 响应 \(raw.count)B，解密")
        guard let decoded = KGCrypto.playlistDecrypt(raw, tempKey: enc.tempKey),
              let obj = try? JSONSerialization.jsonObject(with: decoded) as? [String: Any] else {
            KGLog.shared.stage("r5 解密/解析失败")
            return nil
        }
        let dfid = KJSON.string(KJSON.dict(obj["data"])["dfid"]).trimmingCharacters(in: .whitespaces)
        KGLog.shared.stage("r6 dfid \(dfid.isEmpty ? "空" : "\(dfid.count) 字符")")
        if !dfid.isEmpty {
            KGSessionStore.shared.update { st in
                st.device.dfid = dfid
            }
        }
        return dfid.isEmpty ? nil : dfid
    }

    // MARK: 扫码登录

    struct QRInfo {
        var key: String
        var page: String
        var imageData: Data?
    }

    static func qrCreate() async -> QRInfo? {
        let dev = KGSessionStore.shared.device()
        var q: [String: String] = [
            "dfid": dev.dfid.isEmpty ? "-" : dev.dfid, "mid": dev.mid, "uuid": "-",
            "appid": "1001", "clientver": KG.clientVerConcept,
            "clienttime": "\(Int(Date().timeIntervalSince1970))",
            "type": "1", "plat": "4",
            "qrcode_txt": "https://h5.kugou.com/apps/loginQRCode/html/index.html?appid=3116&",
            "srcappid": KG.srcAppidConcept,
        ]
        let qrSig = KGCrypto.signParams(q, secret: KG.webSignKey)
        q["signature"] = qrSig
        let ordered = q.keys.sorted().map { ($0, q[$0] ?? "") }
        guard let data = try? await KGHTTP.json("\(KG.qrCreate)?\(KGQuery.build(ordered))",
                                                headers: KG.conceptHeaders) else { return nil }
        let key = KJSON.string(KJSON.dict(data["data"])["qrcode"]).trimmingCharacters(in: .whitespaces)
        if key.isEmpty { return nil }
        let img = KJSON.string(KJSON.dict(data["data"])["qrcode_img"])
        var png: Data?
        if img.hasPrefix("data:image"), let comma = img.firstIndex(of: ",") {
            png = Data(base64Encoded: String(img[img.index(after: comma)...]))
        }
        return QRInfo(key: key, page: KG.qrPage + key, imageData: png)
    }

    enum QRStatus {
        case waiting, scanned, success(nickname: String, userid: String, vipType: String)
        case failed(String)
    }

    static func qrPoll(key: String, timeout: TimeInterval = 300, interval: TimeInterval = 2.0,
                       onStatus: @escaping @Sendable (QRStatus) -> Void) async -> QRStatus {
        let dev = KGSessionStore.shared.device()
        let start = Date()
        var lastStatus = -1
        while Date().timeIntervalSince(start) < timeout {
            if Task.isCancelled { return .failed("已取消") }
            var q: [String: String] = [
                "dfid": dev.dfid.isEmpty ? "-" : dev.dfid, "mid": dev.mid, "uuid": "-",
                "appid": KG.appidConcept, "clientver": KG.clientVerConcept,
                "clienttime": "\(Int(Date().timeIntervalSince1970))",
                "plat": "4", "srcappid": KG.srcAppidConcept, "qrcode": key,
            ]
            let pollSig = KGCrypto.signParams(q, secret: KG.webSignKey)
            q["signature"] = pollSig
            let ordered = q.keys.sorted().map { ($0, q[$0] ?? "") }
            if let data = try? await KGHTTP.json("\(KG.qrCheck)?\(KGQuery.build(ordered))",
                                                 headers: KG.conceptHeaders) {
                let d = KJSON.dict(data["data"])
                let status = KJSON.int(d["status"])
                if status != lastStatus {
                    lastStatus = status
                    if status == 0 || status == 1 {
                        onStatus(.waiting)
                    } else if status == 2 {
                        onStatus(.scanned)
                    }
                }
                if status == 4 {
                    let token = KJSON.string(d["token"]).trimmingCharacters(in: .whitespaces)
                    let userid = KJSON.string(d["userid"]).trimmingCharacters(in: .whitespaces)
                    let nickname = KJSON.string(d["nickname"]).trimmingCharacters(in: .whitespaces)
                    let vipType = KJSON.string(d["vip_type"]).trimmingCharacters(in: .whitespaces)
                    let vipToken = KJSON.string(d["vip_token"]).trimmingCharacters(in: .whitespaces)
                    let now = DateFormatter.localizedString(from: Date(), dateStyle: .medium,
                                                           timeStyle: .short)
                    KGSessionStore.shared.update { st in
                        st.token = token
                        st.userid = userid
                        st.nickname = nickname
                        st.vipType = vipType
                        st.vipToken = vipToken
                        st.loginAt = now
                        st.device = dev
                    }
                    _ = await registerDevice()
                    let ok = !token.isEmpty
                    let result = QRStatus.success(nickname: nickname, userid: userid, vipType: vipType)
                    onStatus(ok ? result : .failed("登录态为空"))
                    return ok ? result : .failed("登录态为空")
                }
            }
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        }
        let timeoutResult = QRStatus.failed("超时未确认（\(Int(timeout))s）")
        onStatus(timeoutResult)
        return timeoutResult
    }
}
