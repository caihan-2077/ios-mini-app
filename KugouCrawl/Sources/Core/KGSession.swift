import Foundation

struct KGDevice: Codable {
    var guid: String = ""
    var mid: String = ""
    var dfid: String = "-"
    var dev: String = ""
    var mac: String = "02:00:00:00:00:00"
}

struct KGSessionState: Codable {
    var token: String = ""
    var userid: String = ""
    var nickname: String = ""
    var vipType: String = ""
    var vipToken: String = ""
    var loginAt: String = ""
    var device: KGDevice = KGDevice()
    /// 用户手工粘贴的完整 Cookie（设置页），优先于扫码登录态
    var customCookie: String = ""

    var isLoggedIn: Bool { !token.isEmpty }
}

/// session.json 的原生等价物：存在 Application Support，文件保护 completeUntilFirstUserAuthentication。
final class KGSessionStore {
    static let shared = KGSessionStore()

    private let lock = NSLock()
    private var state = KGSessionState()
    private let fileURL: URL

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent("kugou-session.json")
        load()
    }

    // MARK: 读写

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(KGSessionState.self, from: data) else { return }
        state = decoded
    }

    var current: KGSessionState {
        lock.lock(); defer { lock.unlock() }
        return state
    }

    func update(_ mutate: (inout KGSessionState) -> Void) {
        lock.lock()
        mutate(&state)
        writeLocked()
        lock.unlock()
    }

    func logout() {
        lock.lock()
        let dev = state.device
        state = KGSessionState()
        state.device = dev
        writeLocked()
        lock.unlock()
    }

    private func writeLocked() {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: 设备指纹（等价 _device()）

    func device() -> KGDevice {
        var dev = current.device
        var changed = false
        if dev.guid.isEmpty {
            dev.guid = KGCrypto.md5("\(Date().timeIntervalSince1970)\(Double.random(in: 0..<1))")
            changed = true
        }
        if dev.mid.isEmpty {
            dev.mid = KGCrypto.decimalString(fromHex: KGCrypto.md5(dev.guid)) ?? KGCrypto.md5(dev.guid)
            changed = true
        }
        if dev.dev.isEmpty {
            let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
            dev.dev = String((0..<10).map { _ in letters.randomElement()! })
            changed = true
        }
        if dev.mac.isEmpty { dev.mac = "02:00:00:00:00:00"; changed = true }
        if dev.dfid.isEmpty { dev.dfid = "-"; changed = true }
        if changed { update { $0.device = dev } }
        return dev
    }

    // MARK: Cookie

    /// 等价 session_cookie()
    func cookie(from st: KGSessionState) -> String {
        let dev = st.device
        let pairs: [(String, String)] = [
            ("token", st.token),
            ("userid", st.userid),
            ("vip_token", st.vipToken),
            ("vip_type", st.vipType.isEmpty ? "6" : st.vipType),
            ("dfid", dev.dfid.isEmpty ? "-" : dev.dfid),
            ("KUGOU_API_MID", dev.mid),
            ("KUGOU_API_GUID", dev.guid),
            ("KUGOU_API_DEV", dev.dev),
            ("KUGOU_API_MAC", dev.mac.isEmpty ? "02:00:00:00:00:00" : dev.mac),
        ]
        return pairs.filter { !$0.1.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { "\($0.0)=\($0.1)" }
            .joined(separator: "; ")
    }

    /// 等价 cookie_from_env()：自定义 Cookie > 登录态
    func effectiveCookie() -> String {
        let st = current
        let custom = st.customCookie.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { return custom }
        return st.isLoggedIn ? cookie(from: st) : ""
    }

    func cookieValue(_ cookie: String, key: String) -> String {
        for part in cookie.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard kv.count == 2 else { continue }
            let k = String(kv[0]).trimmingCharacters(in: .whitespaces)
            if k == key {
                return String(kv[1]).trimmingCharacters(in: .whitespaces)
            }
        }
        return ""
    }
}
