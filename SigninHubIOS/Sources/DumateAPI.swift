import Foundation

/// 百度搭子（DuMate / 千帆控制台每日登录奖励）。
///
/// 移植自 Ayanguser/SigninHub `DumateCheckin`。两个接口，都在 `/api/dumate/points/`：
///   GET  /loginBonusInfo  查状态，result.hasIssued = 今天领没领
///   POST /loginBonus      领取
///
/// 鉴权是 Cookie + CSRF 头，缺一不可：
///  · Cookie 整串，关键两项 `BDUSS`（登录票据）与 `bce-user-info`（控制台身份）；
///  · `csrftoken: <bce-user-info 的值，去掉外层引号>`，少这个头直接被打回登录页。
///
/// 未认证的表现很有欺骗性：HTTP 200，但 body 是登录页 HTML，或者
/// {"success":false,"message":{"redirect":"https://login.bce.baidu.com?..."}}。
/// 所以判据必须是「body 能解析成 JSON 且 success 为真」，不能只看状态码。
enum DumateAPI {

    static let host = "https://console.bce.baidu.com"
    static let infoPath = "/api/dumate/points/loginBonusInfo"
    static let claimPath = "/api/dumate/points/loginBonus"

    static let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    // MARK: - Cookie

    static func cookiePairs(_ cookie: String) -> [String: String] {
        var out: [String: String] = [:]
        for seg in cookie.split(separator: ";") {
            let part = seg.trimmingCharacters(in: .whitespaces)
            guard let eq = part.firstIndex(of: "=") else { continue }
            let k = String(part[part.startIndex..<eq]).trimmingCharacters(in: .whitespaces)
            let v = String(part[part.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if !k.isEmpty && !v.isEmpty { out[k] = v }
        }
        return out
    }

    /// CSRF 令牌 = bce-user-info 的值，去掉外层成对引号（WebView 里常带 `"`）
    static func csrf(_ cookie: String) -> String {
        var v = (cookiePairs(cookie)["bce-user-info"] ?? "").trimmingCharacters(in: .whitespaces)
        if v.count >= 2 && v.hasPrefix("\"") && v.hasSuffix("\"") {
            v = String(v.dropFirst().dropLast())
        }
        return v
    }

    /// 判据 = BDUSS 与 bce-user-info 都在。游客态两个都没有。
    static func hasSession(_ cookie: String) -> Bool {
        let m = cookiePairs(cookie)
        return !(m["BDUSS"] ?? "").isEmpty && !(m["bce-user-info"] ?? "").isEmpty
    }

    static func headers(_ cookie: String) -> [String: String] {
        [
            "Content-Type": "application/json",
            "X-Requested-With": "XMLHttpRequest",
            "Origin": host,
            "Referer": host + "/",
            "Cookie": cookie,
            "csrftoken": csrf(cookie),
            "User-Agent": ua,
        ]
    }

    // MARK: - 请求

    static func call(_ path: String, cookie: String, method: String, body: String? = nil) async -> (Int, String) {
        guard let url = URL(string: host + path) else { return (0, "URL 无效") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 30
        for (k, v) in headers(cookie) { req.setValue(v, forHTTPHeaderField: k) }
        if let body = body { req.httpBody = body.data(using: .utf8) }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            return ((resp as? HTTPURLResponse)?.statusCode ?? 0,
                    String(data: data, encoding: .utf8) ?? "")
        } catch {
            return (0, "网络错误：\(error.localizedDescription)")
        }
    }

    /// 把响应解成字典。未认证时上游回 200 + 登录页 HTML，这里统一翻译成「登录态已失效」。
    static func parseAuth(_ code: Int, _ text: String) -> (doc: [String: Any]?, err: String, authFailed: Bool) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("<") {
            return (nil,
                    code == 200 ? "登录态已失效（上游返回登录页）：请重新登录百度智能云" : "HTTP \(code)：上游返回网页",
                    code == 200)
        }
        guard let data = t.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data),
              let doc = raw as? [String: Any] else {
            return (nil, "HTTP \(code)：响应非 JSON（\(String(t.prefix(120)))）", code == 200)
        }
        if let msg = doc["message"] {
            if let m = msg as? [String: Any], !JSONHelp.str(m["redirect"]).isEmpty {
                return (nil, "登录态已失效：请重新登录百度智能云", true)
            }
            if let m = msg as? String {
                let low = m.lowercased()
                if low.contains("login") && low.contains("bce") {
                    return (nil, "登录态已失效：请重新登录百度智能云", true)
                }
            }
        }
        return (doc, "", false)
    }

    /// `result` 里的数值字段；`true`/`false` 一律不当数字（上游有时回 {"result":true}）
    static func intOf(_ o: [String: Any]?, _ keys: String...) -> Int {
        guard let o = o else { return -1 }
        for k in keys {
            guard let v = o[k] else { continue }
            if v is Bool { continue }
            if let n = v as? NSNumber { return n.intValue }
            if let s = v as? String, let i = Int(s) { return i }
        }
        return -1
    }

    // MARK: - 签到

    /// 只读余额：`GET /api/dumate/points/loginBonusInfo` 里的 totalPoints
    static func balance(_ account: Account) async -> Double {
        let cookie = account.cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        if cookie.isEmpty { return -1 }
        let (code, text) = await call(infoPath, cookie: cookie, method: "GET")
        if code != 200 { return -1 }
        guard let data = text.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data),
              let doc = raw as? [String: Any] else { return -1 }
        let res = (doc["result"] as? [String: Any]) ?? doc
        for key in ["totalPoints", "total", "points"] {
            if let value = res[key] as? NSNumber { return value.doubleValue }
            if let s = res[key] as? String, let d = Double(s) { return d }
        }
        return -1
    }

    static func checkin(_ account: Account) async -> CheckinOutcome {
        var out = CheckinOutcome()
        let cookie = account.cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cookie.isEmpty else {
            out.message = "缺少凭据：把整串 Cookie 填进账号"
            return out
        }
        guard hasSession(cookie) else {
            out.message = "Cookie 里没有 BDUSS / bce-user-info：这是游客态，请重新登录一次"
            return out
        }

        // 先查状态，已领就直接返回（少发一次写请求，降低风控概率）
        let (ic, it) = await call(infoPath, cookie: cookie, method: "GET")
        let info = parseAuth(ic, it)
        guard let infoDoc = info.doc else {
            out.message = info.err
            return out
        }
        let res = JSONHelp.dict(infoDoc["result"]) ?? JSONHelp.dict(infoDoc["data"])
        let issued = JSONHelp.bool(res?["hasIssued"], false)
        let total0 = intOf(res, "totalPoints", "total", "points")

        if issued {
            let days = JSONHelp.arr(res?["signInDays"]).count
            out.status = "already"
            out.message = "今日已签到" + (days > 0 ? " · 已签 \(days) 天" : "")
            out.held = Double(total0)
            return out
        }

        let (cc, ct) = await call(claimPath, cookie: cookie, method: "POST", body: "{}")
        let claim = parseAuth(cc, ct)
        guard let claimDoc = claim.doc else {
            out.message = claim.err
            return out
        }
        if !JSONHelp.bool(claimDoc["success"], false) {
            var txt = ""
            if let m = claimDoc["message"] as? String { txt = m }
            else if let m = claimDoc["message"] as? [String: Any] { txt = JSONHelp.str(m["msg"], JSONHelp.str(m)) }
            else { txt = String(String(describing: claimDoc).prefix(120)) }
            out.message = "领取失败：\(txt)"
            return out
        }

        // result 可能是布尔 true（已发奖、无数额），也可能是数字
        var gained = -1
        if let got = claimDoc["result"] {
            if got is Bool {
                gained = -1
            } else if let v = JSONHelp.dbl(got) {
                gained = Int(v)
            } else if let d = got as? [String: Any] {
                gained = intOf(d, "points", "score", "amount", "totalPoints")
            }
        }

        // 领完再读一次余额（claim 响应里的 totalPoints 不一定是最新的）
        var total = -1
        let (i2c, i2t) = await call(infoPath, cookie: cookie, method: "GET")
        let second = parseAuth(i2c, i2t)
        if let doc2 = second.doc {
            total = intOf(JSONHelp.dict(doc2["result"]) ?? JSONHelp.dict(doc2["data"]),
                          "totalPoints", "total")
        }
        if total < 0 { total = total0 }

        out.status = "success"
        out.message = gained > 0 ? "签到成功 +\(gained) 积分" : "签到成功"
        out.gained = gained > 0 ? "+\(gained)" : ""
        out.held = Double(total)
        return out
    }
}
