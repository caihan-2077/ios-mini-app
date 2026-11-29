import SwiftUI
import WebKit

/// 承载 mc-status.html 的 WebView 外壳。
///
/// 关键点：用 `loadHTMLString(_:baseURL:)` 加载，baseURL 给一个真实的 https 源
/// （`https://localhost/`），而不是 `file://`。原因：
/// 1. `file://` 在 WKWebView 里 origin 是 opaque，`localStorage` 会抛 SecurityError，
///    用户输入的域名和皮肤缓存就存不住；
/// 2. 有了正常 origin，页面里对状态接口的跨域请求也走标准 CORS（对方是 `*`，放行）。
///    因为 html 是完全内联的单文件，这个 baseURL 不会真的发起任何网络请求。
struct WebScreen: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.allowsBackForwardNavigationGestures = true
        webView.scrollView.bounces = true
        webView.scrollView.alwaysBounceVertical = true

        load(into: webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    private func load(into webView: WKWebView) {
        guard let url = Bundle.main.url(forResource: "mc-status", withExtension: "html"),
              let html = try? String(contentsOf: url, encoding: .utf8) else {
            webView.loadHTMLString(Self.fallbackHTML, baseURL: nil)
            return
        }
        webView.loadHTMLString(html, baseURL: URL(string: "https://localhost/"))
    }

    private static let fallbackHTML = """
    <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
    <style>
      html,body{margin:0;height:100%;background:#1b0f33;color:#e9f2e7;
        font-family:-apple-system,system-ui;display:flex;align-items:center;justify-content:center}
      p{padding:0 28px;text-align:center;line-height:1.6;font-size:15px;color:#9db09b}
    </style></head><body><p>页面资源没有打进包里（缺少 mc-status.html）。<br>请重新构建一次。</p></body></html>
    """
}
