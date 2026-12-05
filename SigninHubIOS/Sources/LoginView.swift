import SwiftUI
import WebKit
import UIKit

/// 站内网页登录：WorkBuddy 走插件 OAuth 轮询，华为码道 / 百度搭子登录完直接读 Cookie。
final class LoginModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {

    let webView: WKWebView
    @Published var status = ""
    @Published var result: Account?

    private let platform: Platform
    private let global: Bool
    private let name: String
    /// 保存回调：由 LoginView 注入，拿到账号立刻回调，不依赖视图的 onChange
    private let onSave: ((Account) -> Void)?
    private var finished = false
    /// WorkBuddy 的授权页地址（用系统浏览器打开时要用）
    private(set) var authURL: String = ""

    init(platform: Platform, global: Bool, name: String, onSave: ((Account) -> Void)? = nil) {
        self.onSave = onSave
        self.platform = platform
        self.global = global
        self.name = name
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        start()
    }

    func start() {
        switch platform {
        case .workbuddy:
            startWorkBuddy()
        case .huawei:
            status = "用手机号登录华为码道，看到「对话」界面后点右上角「完成」"
            load("https://devcloud.cn-north-4.huaweicloud.com/chat/home")
        case .dumate:
            status = "登录百度智能云，进到控制台首页后点右上角「完成」"
            load("https://console.bce.baidu.com")
        }
    }

    private func load(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        webView.load(URLRequest(url: url))
    }

    // MARK: - WorkBuddy 插件 OAuth

    private func startWorkBuddy() {
        status = "正在向 WorkBuddy 申请登录…"
        Task {
            guard let start = await WorkBuddyOAuth.start(global: global) else {
                await MainActor.run {
                    self.status = "申请登录失败（网络或接口变动），可返回手动粘贴 token"
                }
                return
            }
            await MainActor.run {
                self.authURL = start.authUrl
                WorkBuddyOAuth.savePending(WorkBuddyOAuth.Pending(state: start.state, global: self.global))
                self.status = "用手机号登录成功后自动保存；微信登录请点右上角「用 Safari」"
                self.load(start.authUrl)
            }
            self.pollLoop(state: start.state)
        }
    }

    private func pollLoop(state: String) {
        Task {
            let deadline = Date().addingTimeInterval(600)
            while Date() < deadline {
                if finished { return }
                if let token = await WorkBuddyOAuth.poll(global: global, state: state) {
                    let prof = await WorkBuddyOAuth.profile(global: global, state: state, token: token)
                    await MainActor.run {
                        let displayName = self.name.isEmpty
                            ? (prof.displayName.isEmpty ? prof.uid : prof.displayName)
                            : self.name
                        self.finish(Account(
                            platform: .workbuddy,
                            name: displayName,
                            uid: prof.uid,
                            enterpriseId: prof.enterpriseId,
                            domain: token.domain,
                            global: self.global,
                            accessToken: token.accessToken,
                            refreshToken: token.refreshToken
                        ))
                    }
                    return
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            await MainActor.run {
                if !self.finished { self.status = "登录超时（10 分钟）。若已在 Safari 里登录完成，切回 App 会自动补上" }
            }
        }
    }

    /// 手动点一下：立刻向服务端查一次授权结果（Safari 登录回来后用）
    func checkPendingNow() {
        status = "正在查询登录状态…"
        Task {
            if let account = await WorkBuddyOAuth.resumePending(name: name) {
                await MainActor.run { self.finish(account) }
            } else {
                await MainActor.run {
                    self.status = "还没拿到授权：确认在网页里已登录成功，稍等几秒再点一次"
                }
            }
        }
    }

    /// 用系统浏览器打开同一个授权页。
    ///
    /// 为什么可行：WorkBuddy 的凭据是**服务端按 state 记账**的，我们靠轮询
    /// `/v2/plugin/auth/token?state=` 取回，不依赖页面回跳。所以登录在哪个容器里做都行 ——
    /// 微信 / QQ 的 OAuth 只有在系统浏览器里才能正常唤起微信 App。
    func openInSystemBrowser() {
        guard !authURL.isEmpty, let url = URL(string: authURL) else {
            status = "还没拿到授权地址，请稍等或改用手机号登录"
            return
        }
        UIApplication.shared.open(url, options: [:]) { ok in
            DispatchQueue.main.async {
                self.status = ok
                    ? "已在 Safari 打开：用微信登录完成后回到本 App，会自动保存"
                    : "打开浏览器失败，请用手机号在下方登录"
            }
        }
    }

    // MARK: - Cookie 登录（华为 / 百度）

    func finishCookieLogin() {
        status = "正在读取登录态…"
        Task {
            let cookie = await captureCookies()
            var ok = true
            var hint = ""
            switch platform {
            case .huawei:
                ok = HuaweiAPI.hasSession(cookie)
                    && (!HuaweiAPI.cftk(cookie).isEmpty || cookie.contains("agencyID="))
                hint = "没抓到完整会话 Cookie：确认已经登录进码道「对话」界面（不是停在登录页）"
            case .dumate:
                ok = DumateAPI.hasSession(cookie)
                hint = "没抓到 BDUSS / bce-user-info：确认已经进入控制台首页（不是停在登录页）"
            case .workbuddy:
                ok = true
            }
            await MainActor.run {
                if !ok {
                    self.status = hint
                    return
                }
                self.finish(Account(platform: self.platform, name: self.name, cookie: cookie))
            }
        }
    }

    func captureCookies() async -> String {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            store.getAllCookies { continuation.resume(returning: $0) }
        }
        let suffixes: [String] = platform == .huawei ? ["huaweicloud.com"] : ["baidu.com"]
        var seen = Set<String>()
        var parts: [String] = []
        for cookie in cookies {
            var domain = cookie.domain
            if domain.hasPrefix(".") { domain = String(domain.dropFirst()) }
            guard suffixes.contains(where: { domain.hasSuffix($0) }) else { continue }
            if seen.contains(cookie.name) { continue }
            seen.insert(cookie.name)
            parts.append("\(cookie.name)=\(cookie.value)")
        }
        return parts.joined(separator: "; ")
    }

    // MARK: - 收尾

    private func finish(_ account: Account) {
        if finished { return }
        finished = true
        WorkBuddyOAuth.clearPending()
        status = "已获取凭据，正在保存…"
        onSave?(account)
        result = account
    }

    // MARK: - 页面导航 / 弹窗（不实现这些，登录页上的外链与微信登录会"点了没反应"）

    /// target="_blank" 的链接（用户协议、第三方登录）在 WKWebView 里默认被丢弃，
    /// 这里改成当前 WebView 内加载。
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }

    /// weixin://、alipays:// 这类外部 scheme：交给系统去唤起对应 App，
    /// 不拦的话 WebView 会当加载失败处理，页面看起来像白屏。
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        let scheme = (url.scheme ?? "").lowercased()
        let allowed = ["http", "https", "about", "file", "data", "blob"]
        if allowed.contains(scheme) || scheme.isEmpty {
            decisionHandler(.allow)
            return
        }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
        decisionHandler(.cancel)
    }

    /// 登录页偶尔用 alert 报错，不处理的话用户看不到任何提示
    func webView(_ webView: WKWebView,
                 runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        status = message.isEmpty ? "登录页提示" : message
        completionHandler()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if platform == .workbuddy && !finished {
            status = "登录完成后会自动保存；如果已登录过，请稍等几秒"
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if !finished { status = "页面加载失败：\(error.localizedDescription)" }
    }
}

struct WebViewWrapper: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct LoginView: View {
    let platform: Platform
    let global: Bool
    let name: String
    let onAccount: (Account) -> Void

    @StateObject private var model: LoginModel
    @Environment(\.dismiss) private var dismiss

    init(platform: Platform, global: Bool, name: String, onAccount: @escaping (Account) -> Void) {
        self.platform = platform
        self.global = global
        self.name = name
        self.onAccount = onAccount
        _model = StateObject(wrappedValue: LoginModel(platform: platform, global: global,
                                                      name: name, onSave: onAccount))
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "lock.shield")
                        .foregroundColor(.secondary)
                    Text(model.status)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if platform == .workbuddy {
                        Button("我已登录") { model.checkPendingNow() }
                            .font(.footnote)
                            .buttonStyle(.borderless)
                    }
                }
                .padding(10)
                .background(Color.secondary.opacity(0.08))

                WebViewWrapper(webView: model.webView)
            }
            .navigationTitle(platform.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                // 注意：ToolbarItem 本身不能放在 if/else 里 —— 那会生成 _ConditionalContent，
                // 而它对 ToolbarContent 的适配只在 iOS 16+ 才有（iOS 15 会告警）。
                // 把条件放进 Button 的 label 里就绕开了。
                ToolbarItem(placement: .confirmationAction) {
                    if platform == .workbuddy {
                        Button("用 Safari") { model.openInSystemBrowser() }
                    } else {
                        Button("完成") { model.finishCookieLogin() }
                    }
                }
            }
            .onChange(of: model.result) { account in
                // 账号已经由 model 的 onSave 回调保存过了，这里只负责关页面
                if account != nil { dismiss() }
            }
        }
    }
}
