import Foundation
import WebKit
import UIKit

/// 华为码道「静默重登」——让 Cookie 不过期、不用反复输手机号（移植自安卓 `HwRenew.kt`）。
///
/// ## 为什么需要它
///
/// 华为 `chat/home` 下发的 `devclouddevuibjJ_SESSION_ID` / `devclouddevuibtcftk`
/// 全是 **Session 级**（没有 Expires / Max-Age），静置 **30~60 分钟**就失效，
/// 也没有任何"续期"接口可调（安卓把 bundle 全翻过，refresh/renew/keepalive 都不指向续期）。
///
/// 但**静默重登**可行：会话失效时 `chat/home` 会 302 到
/// `auth.huaweicloud.com/authui/login?service=…`，只要 **auth 域**的长期凭据还在，
/// 页面会自动回跳并在 devcloud 域下发**全新的** SESSION_ID。
/// 而登录时本来就走过 auth 域，那些 cookie 一直在 CookieManager 里 —— 以前只是没采集。
///
/// ## 做法
///
/// 1. 把已存的整串 Cookie 灌回 `WKWebsiteDataStore`
/// 2. 起一个**不可见**的 WKWebView 打开 home，让页面自己走 302 往返
/// 3. 等到 URL 回到 devcloud 域、且 cookie 里出现新的 SESSION_ID
/// 4. 采集全部 `huaweicloud.com` cookie 返回
///
/// 代价：只在签到失败且判定为登录态问题时才走，一次约 2~4 秒。
/// 返回 nil 表示救不回来（auth 域凭据也过期），调用方必须保留原 Cookie。
@MainActor
enum HuaweiRenew {

    private static let home = "https://devcloud.cn-north-4.huaweicloud.com/chat/home"
    private static let sessionNames = ["devclouddevuibjJ_SESSION_ID", "J_SESSION_ID"]

    /// 尝试用已有 Cookie 静默重登，成功返回**新的整串 Cookie**。
    static func renew(cookie: String) async -> String? {
        guard !cookie.isEmpty else { return nil }
        let oldSession = sessionValue(cookie)

        let config = WKWebViewConfiguration()
        // 必须是持久化 store：auth 域的长期凭据要靠它才能带上
        config.websiteDataStore = .default()

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isHidden = true
        let host = attachToWindow(webView)
        defer {
            webView.stopLoading()
            webView.loadHTMLString("", baseURL: nil)
            host?.removeFromSuperview()
        }

        // 1) 灌 cookie（domain 用 .huaweicloud.com，auth 与 devcloud 都能覆盖）
        //
        //    **已在 store 里的同名 cookie 一律不覆盖**：它们带着正确的 domain / path /
        //    HttpOnly / SameSite，而这里只能造出 domain=.huaweicloud.com、path=/ 的扁平版本。
        //    一旦覆盖，auth.huaweicloud.com 的回跳凭据就被写坏，静默重登反而从此失效。
        //    store 是持久化的，auth 域凭据本来就在里面；只有手动粘贴 Cookie 的账号
        //    （store 为空）才需要靠这一步补齐。
        let existing = await allCookies(config.websiteDataStore)
        var known = Set(existing.filter { $0.domain.hasSuffix("huaweicloud.com") }.map { $0.name })
        var cookies: [HTTPCookie] = []
        for pair in cookie.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(in: .whitespaces)
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            if name.isEmpty { continue }
            if known.contains(name) { continue }
            if let c = HTTPCookie(properties: [
                .domain: ".huaweicloud.com",
                .path: "/",
                .name: name,
                .value: value,
                .secure: "TRUE",
            ]) {
                cookies.append(c)
                known.insert(name)
            }
        }
        for c in cookies {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                config.websiteDataStore.httpCookieStore.setCookie(c) { cont.resume() }
            }
        }

        // 2) 打开首页，让它 302 往返
        webView.load(URLRequest(url: URL(string: home)!))

        // 3) 轮询：URL 回到 devcloud 且出现新的 SESSION_ID
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 700_000_000)

            let current = webView.url?.absoluteString ?? ""
            // 还停在 auth 域 = 还在换票，继续等
            if current.contains("auth.huaweicloud.com") { continue }
            guard current.contains("devcloud") else { continue }

            let all = await allCookies(config.websiteDataStore)
            let joined = all
                .filter { $0.domain.hasSuffix("huaweicloud.com") }
                .map { "\($0.name)=\($0.value)" }
                .joined(separator: "; ")
            guard !joined.isEmpty else { continue }

            let newSession = sessionValue(joined)
            // 出现了新的会话标识（或旧值变了）才算续上
            if !newSession.isEmpty, newSession != oldSession {
                return joined   // 停载与摘除由上面的 defer 统一收尾
            }
        }

        return nil
    }

    /// 把不可见的 webView 挂进窗口。
    ///
    /// WKWebView 不挂进任何 window 时，302 往返和页面里的跳转经常不推进
    /// （`webView.url` 一直是初始值），静默重登会白等 20 秒。
    /// 这里塞一个屏幕外 1×1 的透明容器，用完随父视图一起移除。
    private static func attachToWindow(_ webView: WKWebView) -> UIView? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap { $0.windows }.first(where: { $0.isKeyWindow })
            ?? scenes.flatMap { $0.windows }.first
        guard let window = window else { return nil }

        let host = UIView(frame: CGRect(x: -2, y: -2, width: 1, height: 1))
        host.alpha = 0.01              // 完全 0 的视图可能不参与渲染，留一点点
        host.isUserInteractionEnabled = false
        webView.frame = host.bounds
        host.addSubview(webView)
        window.addSubview(host)
        return host
    }

    private static func allCookies(_ store: WKWebsiteDataStore) async -> [HTTPCookie] {
        await withCheckedContinuation { cont in
            store.httpCookieStore.getAllCookies { cont.resume(returning: $0) }
        }
    }

    private static func sessionValue(_ cookie: String) -> String {
        for name in sessionNames {
            if let range = cookie.range(of: name + "=") {
                let rest = cookie[range.upperBound...]
                let value = rest.split(separator: ";").first.map(String.init) ?? ""
                return value.trimmingCharacters(in: .whitespaces)
            }
        }
        return ""
    }
}
