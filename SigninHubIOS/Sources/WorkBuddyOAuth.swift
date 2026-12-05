import Foundation

/// WorkBuddy 插件 OAuth（移植自 SigninHub `WbApi.oauthStart / oauthPoll / fetchProfile`）。
///
/// 流程与安卓一致：申请 state → 在 WebView 里把登录做完 → 轮询凭据 → 补账号资料。
/// 凭据由服务端按 state 记账，所以不需要从网页里抠 token。
enum WorkBuddyOAuth {

    static let ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/152.0.0.0 Safari/537.36"

    static func endpoint(global: Bool) -> String {
        global ? "https://www.workbuddy.ai" : "https://www.codebuddy.cn"
    }

    static func platform(global: Bool) -> String {
        global ? "workbuddy-ai" : "workbuddy"
    }

    struct Start {
        var state: String
        var authUrl: String
    }

    struct Token {
        var accessToken: String
        var refreshToken: String
        var domain: String
    }

    static func request(url: String, method: String = "GET", body: String? = nil,
                        token: String? = nil, domain: String = "") async -> (Int, [String: Any]) {
        guard let u = URL(string: url) else { return (-1, [:]) }
        var req = URLRequest(url: u)
        req.httpMethod = method
        req.timeoutInterval = 25
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = token, !token.isEmpty {
            req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        if !domain.isEmpty { req.setValue(domain, forHTTPHeaderField: "X-Domain") }
        if method == "POST" { req.httpBody = (body ?? "{}").data(using: .utf8) }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            return (code, obj)
        } catch {
            return (-1, ["message": error.localizedDescription])
        }
    }

    static func codeOf(_ obj: [String: Any]) -> Int {
        JSONHelp.int(obj["code"], -1)
    }

    /// ① 申请 state + 授权页地址
    static func start(global: Bool) async -> Start? {
        let url = endpoint(global: global) + "/v2/plugin/auth/state?platform=" + platform(global: global)
        let (_, obj) = await request(url: url, method: "POST", body: "{}")
        guard let d = JSONHelp.dict(obj["data"]) else { return nil }
        let state = JSONHelp.str(d["state"])
        if state.isEmpty { return nil }
        var authUrl = JSONHelp.str(d["authUrl"])
        if authUrl.isEmpty { authUrl = JSONHelp.str(d["auth_url"]) }
        if authUrl.isEmpty { authUrl = JSONHelp.str(d["url"]) }
        if authUrl.isEmpty { authUrl = endpoint(global: global) + "/login?state=" + state }
        return Start(state: state, authUrl: authUrl)
    }

    /// ③ 轮询凭据。未授权时服务端返回 11217 / "login ing..."，返回 nil 让调用方继续等。
    static func poll(global: Bool, state: String) async -> Token? {
        let url = endpoint(global: global) + "/v2/plugin/auth/token?state=" + state
        let (_, obj) = await request(url: url)
        let code = codeOf(obj)
        if code != 0 && code != 200 { return nil }
        guard let d = JSONHelp.dict(obj["data"]) else { return nil }
        var at = JSONHelp.str(d["accessToken"])
        if at.isEmpty { at = JSONHelp.str(d["access_token"]) }
        if at.isEmpty { return nil }
        var rt = JSONHelp.str(d["refreshToken"])
        if rt.isEmpty { rt = JSONHelp.str(d["refresh_token"]) }
        return Token(accessToken: at, refreshToken: rt, domain: JSONHelp.str(d["domain"]))
    }

    // MARK: - 未完成的授权（跨前后台续上）

    struct Pending {
        var state: String
        var global: Bool
    }

    private static let pendingKey = "wb.oauth.pending"

    static func savePending(_ p: Pending) {
        UserDefaults.standard.set(["state": p.state, "global": p.global], forKey: pendingKey)
    }

    static func loadPending() -> Pending? {
        guard let d = UserDefaults.standard.dictionary(forKey: pendingKey),
              let state = d["state"] as? String, !state.isEmpty else { return nil }
        return Pending(state: state, global: (d["global"] as? Bool) ?? false)
    }

    static func clearPending() {
        UserDefaults.standard.removeObject(forKey: pendingKey)
    }

    /// 回到前台时调用：有未完成的授权就查一次，成了就返回账号。
    ///
    /// 为什么需要它：走「用 Safari」登录时，App 在后台被挂起，登录期间的 2 秒轮询
    /// 是停的；用户带着已完成的授权切回来时，如果这期间超过了 10 分钟窗口，
    /// 原来的 Task 早就超时了 —— 表现为「登录成功、切回 App 却没账号」。
    static func resumePending(name: String = "") async -> Account? {
        guard let p = loadPending() else { return nil }
        guard let token = await poll(global: p.global, state: p.state) else { return nil }
        let prof = await profile(global: p.global, state: p.state, token: token)
        clearPending()
        return Account(
            platform: .workbuddy,
            name: name.isEmpty ? (prof.displayName.isEmpty ? prof.uid : prof.displayName) : name,
            uid: prof.uid,
            enterpriseId: prof.enterpriseId,
            domain: token.domain,
            global: p.global,
            accessToken: token.accessToken,
            refreshToken: token.refreshToken
        )
    }

    /// ④ 用刚拿到的 token 补 uid / enterpriseId
    static func profile(global: Bool, state: String, token: Token) async -> (uid: String, enterpriseId: String, displayName: String) {
        let url = endpoint(global: global) + "/v2/plugin/login/account?state=" + state
        let (_, obj) = await request(url: url, token: token.accessToken, domain: token.domain)
        guard let d = JSONHelp.dict(obj["data"]) else { return ("", "", "") }
        var ent = JSONHelp.str(d["enterpriseId"])
        if ent.isEmpty { ent = JSONHelp.str(d["enterprise_id"]) }

        // 昵称/手机号在字段名上各家不一，能捞到哪个用哪个；都没有就让界面显示「尾号 xxxx」
        var name = ""
        let inner = JSONHelp.dict(d["user"]) ?? JSONHelp.dict(d["account"]) ?? [:]
        for key in ["nickname", "nickName", "name", "displayName", "phone", "mobile", "email"] {
            if name.isEmpty { name = JSONHelp.str(d[key]) }
            if name.isEmpty { name = JSONHelp.str(inner[key]) }
        }
        return (JSONHelp.str(d["uid"]), ent, name)
    }
}
