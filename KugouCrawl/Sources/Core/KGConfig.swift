import Foundation

/// 全部酷狗接口常量集中在这里。接口/盐失效时只改这个文件重新打包。
enum KG {
    // MARK: 概念版客户端身份
    static let appidConcept = "3116"
    static let clientVerConcept = "11440"
    static let srcAppidConcept = "2919"
    static let conceptUA = "Android15-1070-11083-46-0-DiscoveryDRADProtocol-wifi"
    static let routeTrack = "trackercdn.kugou.com"
    static let kgTash = "5d816a0"
    static let kgRF = "B9EDA08A64250DEFFBCADDEE00F8F25F"
    static let pageID = "967177915"
    static let pPageID = "356753938,823673182,967485191"

    // MARK: 盐
    static let signSecret = "LnT6xpN3khm36zse0QzvmgTZ3waWdRSA"
    static let playSecret = "185672dd44712f60bb1736df5a377e82"
    static let webSignKey = "NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt"

    // MARK: 端点
    static let searchURL = "http://songsearch.kugou.com/song_search_v2"
    static let searchURLMobile = "https://mobilecdn.kugou.com/api/v3/search/song"
    static let playInfoURL = "http://m.kugou.com/app/i/getSongInfo.php?cmd=playInfo&hash="
    static let trackerV2 = "http://trackercdn.kugou.com/i/v2/"
    static let krcSearch = "https://krcs.kugou.com/search"
    static let krcDownload = "https://lyrics.kugou.com/download"
    static let albumAudioGateway = "https://gateway.kugou.com/v3/album_audio/audio"
    static let urlV5 = "https://gateway.kugou.com/v5/url"
    static let registerDevice = "https://userservice.kugou.com/risk/v2/r_register_dev"
    static let qrCreate = "https://login-user.kugou.com/v2/qrcode"
    static let qrCheck = "https://login-user.kugou.com/v2/get_userinfo_qrcode"
    static let qrPage = "https://h5.kugou.com/apps/loginQRCode/html/index.html?qrcode="

    static let defaultUA = "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36"

    // MARK: 音质映射
    static let qualityMap: [String: String] = [
        "standard": "128", "high": "320", "lossless": "flac", "hires": "flac",
    ]
    static let brMap: [String: String] = [
        "standard": "128", "high": "320", "lossless": "flac", "hires": "flac",
    ]
    static let statusMessage: [Int: String] = [2: "需要会员/VIP", 0: "无此音质", 3: "无版权"]
    static let qualityOrder = ["hires", "lossless", "high", "standard"]

    static let conceptPublicKeyPEM = """
    -----BEGIN PUBLIC KEY-----
    MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDECi0Np2UR87scwrvTr72L6oO01rBbbBPriSDFPxr3Z5syug0O24QyQO8bg27+0+4kBzTBTBOZ/WWU0WryL1JSXRTXLgFVxtzIY41Pe7lPOgsfTCn5kZcvKhYKJesKnnJDNr5/abvTGf+rHG3YRwsCHcQ08/q6ifSioBszvb3QiwIDAQAB
    -----END PUBLIC KEY-----
    """

    /// 概念版请求公共头
    static var conceptHeaders: [String: String] {
        [
            "User-Agent": conceptUA,
            "kg-rc": "1",
            "kg-thash": kgTash,
            "kg-rec": "1",
            "kg-rf": kgRF,
            "x-router": routeTrack,
        ]
    }
}

enum Quality: String, CaseIterable, Identifiable {
    case standard, high, lossless, hires
    var id: String { rawValue }
    var title: String {
        switch self {
        case .standard: return "标准 128k"
        case .high: return "高品 320k"
        case .lossless: return "无损 FLAC"
        case .hires: return "HiRes"
        }
    }
    var short: String {
        switch self {
        case .standard: return "128k"
        case .high: return "320k"
        case .lossless: return "FLAC"
        case .hires: return "HiRes"
        }
    }
}

enum ContentKind: String, CaseIterable, Identifiable {
    case keyword, hash, link
    var id: String { rawValue }
    var title: String {
        switch self {
        case .keyword: return "关键词"
        case .hash: return "hash"
        case .link: return "链接"
        }
    }
}
