import Foundation

/// 华为码道签到。
///
/// 协议三步，缺一步都不算签完（移植自 Ayanguser/SigninHub `LocalCheckin.huawei`）：
///   GET  {base}/v1/ops/delivery?channel=WEB  查活动，campaignId 每次实时取
///   POST {base}/v1/ops/claim                 {"campaignId":..,"idempotentKey":..,"channel":"WEB"}
///   POST {base}/v1/ops/confirm               {"campaignId":..}
///
/// 几个必须照抄的坑：
///  · 头组缺任何一个，华为就把请求当普通页面访问、回 SPA 的 HTML，表现是「解析失败」而不是 401；
///  · cftk 是 CSRF 令牌，值来自 cookie `devclouddevuibjtcftk`（少一个 j 就会 csrf validate fail.）；
///  · 「今天能不能领」不能看裸 status（它会一直停在 ELIGIBLE），要看 claimActions / claimable；
///  · confirm 之后必须回读，状态没翻转不算成功。
enum HuaweiAPI {

    static let base = "https://devcloud.cn-north-4.huaweicloud.com/chat/PromptCenterService"
    static let home = "https://devcloud.cn-north-4.huaweicloud.com/chat/home"
    static let chatBase = "https://devcloud.cn-north-4.huaweicloud.com/chat"

    static let deliveryPath = "/v1/ops/delivery?channel=WEB"
    static let claimPath = "/v1/ops/claim"
    static let confirmPath = "/v1/ops/confirm"
    static let eventsPath = "/v1/ops/events/trigger"
    static let tasksPath = "/v1/ops/tasks/conversation"
    static let snapStats = "/snap-manager/v1/statistics/plugin"
    static let snapOverview = "/snap-manager/v1/package/overview"

    static let ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/153.0.0.0 Safari/537.36 Edg/153.0.0.0"

    static let sessionNames = ["devclouddevuibjJ_SESSION_ID", "J_SESSION_ID"]
    static let cftkCandidates = ["devclouddevuibjtcftk", "devclouddevuibtcftk", "cftk"]
    static let creditMetric = "usageTotalPackageCredit"

    static let dailyTypes: Set<String> = [
        "DAILY_CLAIM", "DAILY_CHECKIN", "DAILY_CHECK_IN", "DAILY_SIGN_IN",
        "USER_LOGIN", "USER_LOGIN_DAILY",
    ]
    /// 已签的终态（前端有复数/单数两套写法，都要认）
    static let doneStates: Set<String> = ["CLAIMED", "CONFIRMED", "CONSUMED", "CONFIRM", "CONSUME"]
    /// 活动已结束
    static let endedStates: Set<String> = ["SOLD_OUT", "WINDOW_ENDED"]
    /// 任务型活动
    static let taskModes: Set<String> = ["CONTINUOUS", "NON_CONTINUOUS"]
    static let maxBenefits = 6

    // MARK: - Cookie 解析

    static func cookiePairs(_ cookie: String) -> [String: String] {
        var out: [String: String] = [:]
        for seg in cookie.split(separator: ";") {
            let part = seg.trimmingCharacters(in: .whitespaces)
            guard let eq = part.firstIndex(of: "=") else { continue }
            let k = String(part[part.startIndex..<eq]).trimmingCharacters(in: .whitespaces)
            let v = String(part[part.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if !k.isEmpty { out[k] = v }
        }
        return out
    }

    /// 只代表「华为发过一份会话」，不代表已登录（访客也会拿到匿名 J_SESSION_ID）
    static func hasSession(_ cookie: String) -> Bool {
        guard !cookie.isEmpty else { return false }
        return sessionNames.contains { cookie.contains($0 + "=") }
    }

    static func pctDecode(_ s: String) -> String {
        guard s.contains("%") else { return s }
        var bytes: [UInt8] = []
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c == "%",
               let i1 = s.index(i, offsetBy: 1, limitedBy: s.endIndex),
               let i2 = s.index(i, offsetBy: 2, limitedBy: s.endIndex),
               i2 < s.endIndex,
               let v = UInt8(String(s[i1...i2]), radix: 16) {
                bytes.append(v)
                i = s.index(after: i2)
                continue
            }
            bytes.append(contentsOf: Array(String(c).utf8))
            i = s.index(after: i)
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func cftk(_ cookie: String) -> String {
        let pairs = cookiePairs(cookie)
        for name in cftkCandidates {
            if let raw = pairs[name], !raw.isEmpty {
                let out = pctDecode(raw)
                if !out.isEmpty { return out }
            }
        }
        return ""
    }

    // MARK: - 请求

    static func headers(_ cookie: String, withBody: Bool) -> [String: String] {
        var h: [String: String] = [
            "User-Agent": ua,
            "Agent-Type": "PromptCenter",
            "x-language": "zh-cn",
            "language": "zh-cn",
            "X-Language": "zh-cn",
            "x-requested-with": "XMLHttpRequest",
            "x-codearts-doer-scenario-type": "web",
            "accept": "application/json, text/plain, */*",
            "referer": home,
            "Cookie": cookie,
        ]
        let tk = cftk(cookie)
        if !tk.isEmpty { h["cftk"] = tk }
        if withBody { h["Content-Type"] = "application/json" }
        return h
    }

    /// 余额接口那一套头：**不能带 Agent-Type**（那是签到接口专用的）
    static func chatHeaders(_ cookie: String) -> [String: String] {
        var h: [String: String] = [
            "User-Agent": ua,
            "language": "zh-cn",
            "x-language": "zh-cn",
            "X-Language": "zh-cn",
            "x-requested-with": "XMLHttpRequest",
            "x-codearts-doer-scenario-type": "web",
            "accept": "application/json, text/plain, */*",
            "referer": home,
            "Cookie": cookie,
        ]
        let tk = cftk(cookie)
        if !tk.isEmpty { h["cftk"] = tk }
        return h
    }

    static func request(_ urlString: String, cookie: String, method: String = "GET",
                        body: String? = nil, useChatHeaders: Bool = false) async -> (Int, String) {
        guard let url = URL(string: urlString) else { return (0, "URL 无效") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 30
        let h = useChatHeaders ? chatHeaders(cookie) : headers(cookie, withBody: body != nil)
        for (k, v) in h { req.setValue(v, forHTTPHeaderField: k) }
        if let body = body { req.httpBody = body.data(using: .utf8) }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            return ((resp as? HTTPURLResponse)?.statusCode ?? 0,
                    String(data: data, encoding: .utf8) ?? "")
        } catch {
            return (0, "网络错误：\(error.localizedDescription)")
        }
    }

    static func api(_ path: String, cookie: String, method: String = "GET", body: String? = nil)
        async -> (doc: [String: Any]?, err: String, authFailed: Bool) {

        var url = base + path
        if method == "GET" {
            url += (url.contains("?") ? "&" : "?") + "_=\(nowMs())"
        }
        let (code, text) = await request(url, cookie: cookie, method: method, body: body)
        if code == 0 { return (nil, text, false) }
        if code == 401 || code == 403 {
            return (nil, "华为登录态已失效（HTTP \(code)）：会话 Cookie 静置 30~60 分钟就会过期，请重新抓一次", true)
        }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty {
            // 华为对**过期会话**返回的就是 `200 + 空 body`（网关层挡掉，不给 401/403），
            // 所以空响应几乎等同于会话失效，而不是"请求头不完整"。
            // 文案保留「登录态」字样，AppStore 靠它判断要不要走静默重登。
            return (nil, "华为登录态已失效（HTTP \(code) 空响应）：华为对过期会话返回 200 空体。"
                        + "点「诊断」可自动续期，续不上请在 App 内重新网页登录一次", true)
        }
        guard t.hasPrefix("{") || t.hasPrefix("[") else {
            return (nil, "华为接口返回的不是 JSON（HTTP \(code)）：头组不完整或登录态失效", true)
        }
        guard let data = t.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data),
              let doc = raw as? [String: Any] else {
            return (nil, "华为接口返回的 JSON 解析失败（前 80 字符：\(String(t.prefix(80)))）", false)
        }
        let errText = (JSONHelp.str(doc["error"]) + " " + JSONHelp.str(doc["message"])).lowercased()
        if errText.contains("csrf") {
            return (nil, cftk(cookie).isEmpty
                   ? "CSRF 令牌没取到（csrf validate fail.）：Cookie 里没有 devclouddevuibjtcftk，请重新抓一次"
                   : "CSRF 校验失败（csrf validate fail.）：Cookie 里的令牌已失效，请重新抓一次", false)
        }
        return (doc, "", false)
    }

    // MARK: - 响应判据

    static func respOk(_ doc: [String: Any]?) -> Bool {
        guard let doc = doc else { return false }
        if doc["success"] != nil && !JSONHelp.bool(doc["success"], true) { return false }
        guard let codeRaw = doc["code"] else {
            return doc["data"] != nil && !(doc["data"] is NSNull)
        }
        let code = JSONHelp.int(codeRaw, -1)
        return code == 0 || code == 200
    }

    static func respErr(_ doc: [String: Any]?) -> String {
        guard let doc = doc else { return "响应为空" }
        let codeText = doc["code"].map { JSONHelp.str($0) } ?? ""
        var msg = JSONHelp.str(doc["message"])
        if msg.isEmpty { msg = JSONHelp.str(doc["msg"]) }
        if msg.isEmpty, let err = doc["error"] {
            if let d = err as? [String: Any] {
                msg = JSONHelp.str(d["message"], JSONHelp.str(d["code"]))
            } else {
                msg = JSONHelp.str(err)
            }
        }
        msg = String(msg.prefix(140))
        if codeText.isEmpty { return msg.isEmpty ? "业务失败（响应没有 code 字段）" : msg }
        return msg.isEmpty ? "code=\(codeText)" : "code=\(codeText) \(msg)"
    }

    // MARK: - 活动

    struct Delivery {
        var camp: [String: Any]?
        var all: [[String: Any]]
        var err: String
        var authFailed: Bool
    }

    /// 任务进度：`taskMode` / `taskStatus` / `taskCurrent` / `taskThreshold` / `benefitStatus`
    /// **不在 delivery 里**，要从 `/v1/ops/tasks/conversation` 单独取回，再按 campaignId 合并。
    /// 不合并的话任务型活动的 `taskStatus` 恒为空，[claimed] 的任务分支永远为假。
    static func fetchTasks(_ cookie: String) async -> [String: [String: Any]] {
        guard hasSession(cookie) else { return [:] }
        let r = await api(tasksPath + "?channel=WEB", cookie: cookie)
        guard let doc = r.doc else { return [:] }
        var list: [[String: Any]] = []
        if let arr = doc["data"] as? [Any] {
            list = JSONHelp.arr(arr)
        } else if let d = JSONHelp.dict(doc["data"]) {
            list = JSONHelp.arr(d["items"])
        } else {
            return [:]
        }
        var out: [String: [String: Any]] = [:]
        for t in list {
            guard let cid = t["campaignId"] else { continue }
            out[JSONHelp.str(cid)] = t
        }
        return out
    }

    /// 把任务字段并进活动对象（键名与前端 `p_` 那个 computed 一致）
    static func mergeTasks(_ items: inout [[String: Any]], _ tasks: [String: [String: Any]]) {
        if tasks.isEmpty { return }
        let pairs: [(String, String)] = [
            ("current", "taskCurrent"),
            ("threshold", "taskThreshold"),
            ("mode", "taskMode"),
            ("benefitStatus", "taskBenefitStatus"),
            ("needRemindToday", "taskNeedRemindToday"),
            ("taskStatus", "taskStatus"),
        ]
        for i in items.indices {
            let key = String(JSONHelp.int(items[i]["campaignId"], -1))
            guard let t = tasks[key] else { continue }
            for (src, dst) in pairs where t[src] != nil {
                items[i][dst] = t[src]
            }
        }
    }

    /// 诊断：把华为的真实返回摊开，便于一次定位问题（账号管理面板里的「诊断」按钮用它）
    static func diagnose(_ cookie: String) async -> [String: Any] {
        var out: [String: Any] = [
            "hasSession": hasSession(cookie),
            "hasCftk": !cftk(cookie).isEmpty,
            "hasAgency": cookie.contains("agencyID="),
            "cookieLen": cookie.count,
        ]

        let probe = await api(deliveryPath, cookie: cookie)
        out["jsonOk"] = probe.doc != nil
        out["probeErr"] = probe.err
        out["authFailed"] = probe.authFailed
        if let doc = probe.doc {
            out["code"] = JSONHelp.str(doc["code"])
            out["msg"] = JSONHelp.str(doc["message"], JSONHelp.str(doc["msg"]))
        }

        let d = await deliveryAll(cookie)
        out["pickErr"] = d.err
        out["items"] = d.all.map { item in
            [
                "id": JSONHelp.int(item["campaignId"], -1),
                "type": JSONHelp.str(item["type"]),
                "status": JSONHelp.str(item["status"]),
                "taskMode": JSONHelp.str(item["taskMode"]),
                "taskStatus": JSONHelp.str(item["taskStatus"]),
                "claimable": JSONHelp.str(item["claimable"]),
                "amount": JSONHelp.dbl(item["benefitAmount"]) ?? 0,
            ] as [String: Any]
        }
        out["picked"] = d.camp.map { JSONHelp.int($0["campaignId"], -1) } ?? -1
        return out
    }

    static func deliveryAll(_ cookie: String) async -> Delivery {
        if !hasSession(cookie) {
            return Delivery(camp: nil, all: [], err: "缺少华为会话 Cookie（含 devclouddevuibjJ_SESSION_ID）", authFailed: true)
        }
        let r = await api(deliveryPath, cookie: cookie)
        guard let doc = r.doc else {
            return Delivery(camp: nil, all: [], err: r.err, authFailed: r.authFailed)
        }
        if !respOk(doc) {
            return Delivery(camp: nil, all: [], err: "华为活动查询失败 \(respErr(doc))", authFailed: false)
        }
        var items = JSONHelp.arr(JSONHelp.dict(doc["data"])?["items"])
        mergeTasks(&items, await fetchTasks(cookie))
        guard let camp = findDaily(items) else {
            return Delivery(camp: nil, all: items, err: "未找到每日签到活动（活动可能已下线或换轮次）", authFailed: false)
        }
        return Delivery(camp: camp, all: items, err: "", authFailed: false)
    }

    static func findDaily(_ items: [[String: Any]]) -> [String: Any]? {
        let daily = items.filter { dailyTypes.contains(JSONHelp.str($0["type"]).uppercased()) }
        if let picked = daily.first(where: { claimable($0) }) ?? daily.first { return picked }
        let alive = items.filter { claimable($0) }
        if alive.count == 1 { return alive[0] }
        return items.first { JSONHelp.int($0["campaignId"], -1) == 1 }
    }

    static func claimed(_ camp: [String: Any]?) -> Bool {
        guard let camp = camp else { return false }
        let acts = JSONHelp.arr(camp["claimActions"])
        if !acts.isEmpty {
            return !acts.contains { JSONHelp.str($0["status"]).uppercased() == "ELIGIBLE" }
        }
        let mode = JSONHelp.str(camp["taskMode"]).uppercased()
        if taskModes.contains(mode) {
            return JSONHelp.str(camp["taskStatus"]).uppercased() == "COMPLETED"
                && camp["claimable"] != nil
                && !JSONHelp.bool(camp["claimable"], true)
        }
        let state = JSONHelp.str(camp["status"]).uppercased()
        if state.isEmpty { return false }
        return state != "ELIGIBLE"
    }

    static func claimable(_ camp: [String: Any]?) -> Bool {
        guard let camp = camp else { return false }
        if claimed(camp) { return false }
        return !endedStates.contains(JSONHelp.str(camp["status"]).uppercased())
    }

    // MARK: - 事件上报

    /// 进站先补一次 user.login（对齐前端 a7t()）。任务型活动靠它把状态推到可领。
    static func triggerLogin(_ cookie: String, accountId: String) async -> Bool {
        guard hasSession(cookie) else { return false }
        let key = "hw.login.\(accountId).\(dayShanghai())"
        if UserDefaults.standard.bool(forKey: key) { return true }
        let rand = String((0..<6).map { _ in
            "abcdefghijklmnopqrstuvwxyz0123456789".randomElement() ?? "0"
        })
        let body = "{\"triggerEvent\":\"user.login\",\"channel\":\"WEB\",\"idempotentKey\":\"login-\(dayCompact())-\(rand)\"}"
        let r = await api(eventsPath, cookie: cookie, method: "POST", body: body)
        let ok = respOk(r.doc)
        if ok { UserDefaults.standard.set(true, forKey: key) }
        return ok
    }

    /// `campaign.read` 事件（对齐码道前端 RedDot 的 markRead）。
    ///
    /// 前端在活动列表被渲染出来时发。码道的任务型活动靠「读过」推进 `taskStatus`，
    /// 不发的话 `taskStatus` 可能一直停在空 / IN_PROGRESS，claim 就成了空操作
    /// （典型形态：`status=ELIGIBLE taskStatus=- claimable=true`）。
    /// `idempotentKey` 只由 cids 决定、不含时间戳，重复发是幂等的。
    static func triggerRead(_ cookie: String, campaignIds: [Int]) async -> Bool {
        guard hasSession(cookie) else { return false }
        let ids = Array(Set(campaignIds.filter { $0 >= 0 })).sorted()
        if ids.isEmpty { return false }
        let idList = ids.map { String($0) }.joined(separator: ",")
        let keyPart = ids.map { String($0) }.joined(separator: "_")
        let body = "{\"triggerEvent\":\"campaign.read\",\"readCampaignIds\":[\(idList)],"
            + "\"idempotentKey\":\"read_\(keyPart)\",\"channel\":\"WEB\"}"
        let r = await api(eventsPath, cookie: cookie, method: "POST", body: body)
        return respOk(r.doc)
    }



    // MARK: - 余额

    static func heldCredits(_ cookie: String) async -> Double {
        guard hasSession(cookie) else { return -1 }
        for path in [snapStats, snapOverview] {
            let (code, text) = await request(chatBase + path + "?_=\(nowMs())",
                                             cookie: cookie, useChatHeaders: true)
            guard code == 200 else { continue }
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard t.hasPrefix("{"),
                  let data = t.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data),
                  let doc = obj as? [String: Any] else { continue }
            let v = creditFromMetrics(JSONHelp.arr(doc["metrics"]))
            if v >= 0 { return v }
        }
        return -1
    }

    static func creditFromMetrics(_ metrics: [[String: Any]]) -> Double {
        for m in metrics where JSONHelp.str(m["name"]).trimmingCharacters(in: .whitespaces) == creditMetric {
            guard let remain = m["package_credit_remain"] else { return -1 }
            return JSONHelp.dbl(remain) ?? -1
        }
        return -1
    }

    // MARK: - 签到主流程

    static func checkin(_ account: Account) async -> CheckinOutcome {
        var out = CheckinOutcome()
        let cookie = account.cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cookie.isEmpty else {
            out.message = "缺少华为 Cookie：把整串 Cookie 填进账号"
            return out
        }
        guard hasSession(cookie) else {
            out.message = "Cookie 里没有会话标识（devclouddevuibjJ_SESSION_ID），请重新抓一次"
            return out
        }

        let d0 = await deliveryAll(cookie)
        guard var camp = d0.camp else {
            out.message = d0.err.isEmpty ? "华为活动查询失败" : d0.err
            return out
        }

        // 进站先上报一次 user.login，活动状态可能因此改变，重查一次
        if await triggerLogin(cookie, accountId: account.id) {
            if let c2 = (await deliveryAll(cookie)).camp { camp = c2 }
        }

        let cid = JSONHelp.int(camp["campaignId"], -1)
        guard cid >= 0 else {
            out.message = "每日签到活动缺少 campaignId，无法领取"
            return out
        }

        // 紧接着补一次 campaign.read（对齐前端 RedDot 的 markRead）：
        // 任务型活动靠「读过」推进 taskStatus，不发的话 claim 是空操作。
        _ = await triggerRead(cookie, campaignIds: [cid])

        let amount = JSONHelp.dbl(camp["benefitAmount"]) ?? 0
        let unit = JSONHelp.str(camp["benefitUnit"], "CREDIT")
        let unitCn = unit == "CREDIT" ? "积分" : unit

        if claimed(camp) {
            let held = await heldCredits(cookie)
            let amtTxt = amount > 0 ? String(Int(amount)) : "?"
            out.status = "already"
            out.message = "今日已签到（\(amtTxt) \(unitCn)）"
            out.held = held
            return out
        }

        if !claimable(camp) {
            let mode = JSONHelp.str(camp["taskMode"]).uppercased()
            let tstat = JSONHelp.str(camp["taskStatus"]).uppercased()
            out.message = "签到活动当前不可领取（status=\(JSONHelp.str(camp["status"], "?"))"
                + " taskStatus=\(JSONHelp.str(camp["taskStatus"], "-"))"
                + " claimable=\(JSONHelp.str(camp["claimable"], "-"))）"
            if taskModes.contains(mode) && tstat != "COMPLETED" {
                out.message += "。这是任务型活动，需要先在码道客户端或网页里完成任务动作"
            }
            return out
        }

        let ts = nowMs()

        // 有 claimActions 的活动必须逐个 benefit 领，否则会出现「领取 200 但状态仍 ELIGIBLE」
        var targets: [Int] = []
        for a in JSONHelp.arr(camp["claimActions"]) {
            guard a["benefitId"] != nil else { continue }
            let bid = JSONHelp.int(a["benefitId"], -1)
            if bid < 0 { continue }
            let st = JSONHelp.str(a["status"]).uppercased()
            if !st.isEmpty && st != "ELIGIBLE" { continue }
            targets.append(bid)
            if targets.count >= maxBenefits { break }
        }

        if targets.isEmpty {
            let body = "{\"campaignId\":\(cid),\"idempotentKey\":\"claim_\(cid)_\(ts)\",\"channel\":\"WEB\"}"
            let r = await api(claimPath, cookie: cookie, method: "POST", body: body)
            guard let doc = r.doc else {
                out.message = "领取失败：\(r.err)"
                return out
            }
            guard respOk(doc) else {
                out.message = "领取失败 \(respErr(doc))"
                return out
            }
        } else {
            for bid in targets {
                let body = "{\"campaignId\":\(cid),\"idempotentKey\":\"claim_\(cid)_\(bid)_\(ts)\","
                    + "\"channel\":\"WEB\",\"benefitId\":\(bid)}"
                let r = await api(claimPath, cookie: cookie, method: "POST", body: body)
                guard let doc = r.doc else {
                    out.message = "领取失败（benefitId=\(bid)）：\(r.err)"
                    return out
                }
                guard respOk(doc) else {
                    out.message = "领取失败 \(respErr(doc))（benefitId=\(bid)）"
                    return out
                }
            }
        }

        let confirmBody = "{\"campaignId\":\(cid)}"
        let cf = await api(confirmPath, cookie: cookie, method: "POST", body: confirmBody)
        guard let cdoc = cf.doc else {
            out.message = "已领取但确认失败（下次会自动补确认）：\(cf.err)"
            return out
        }
        guard respOk(cdoc) else {
            out.message = "签到确认失败 \(respErr(cdoc))"
            return out
        }

        // 只信回读：码道的任务状态是异步结算的，回读要重试，且必须按 campaignId 定位同一个活动
        var verified: [String: Any]?
        for attempt in 0..<3 {
            let d2 = await deliveryAll(cookie)
            verified = d2.all.first { JSONHelp.int($0["campaignId"], -1) == cid } ?? d2.camp
            if let v = verified, claimed(v) { break }
            if attempt < 2 { try? await Task.sleep(nanoseconds: 1_500_000_000) }
        }

        let held = await heldCredits(cookie)
        let gained = amount > 0 ? "+\(Int(amount))" : ""
        if let v = verified, claimed(v) {
            out.status = "success"
            out.message = "签到成功 \(gained)\(unitCn)"
            out.gained = gained
            out.held = held
            return out
        }

        out.message = "领取与确认都返回成功，但回读状态没翻转（status=\(JSONHelp.str(verified?["status"], "未知"))）。"
            + "码道的状态是异步结算的，隔一两分钟再点一次签到即可"
        return out
    }

    // MARK: - 时间

    static func nowMs() -> Int { Int(Date().timeIntervalSince1970 * 1000) }

    static func shanghaiFormatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = format
        return f
    }

    static func dayShanghai() -> String { shanghaiFormatter("yyyy-MM-dd").string(from: Date()) }
    static func dayCompact() -> String { shanghaiFormatter("yyyyMMdd").string(from: Date()) }
}
