import Foundation

/// WorkBuddy 成长中心：Buddy 旅行、开盲盒、能量。
///
/// 接口来自官方客户端 bundle（`app.asar` 里的 `claimTravelReward` / `getGrowthBuddy`）：
///   GET  {chat}/v2/activity/growth/buddy/travel/status   → data.state（idle = 在家）
///   POST {chat}/v2/activity/growth/buddy/travel/claim    → 领取旅行带回的礼物
///   GET  {chat}/v2/activity/growth/buddy/quota           → 能量余额 / 单次成本 / 可开次数
///   POST {chat}/v2/activity/growth/buddy/open            → 开盲盒 {"count":n}
///
/// **注意：客户端里没有任何“发起旅行”的接口。** 派猫出门是官方客户端的行为
/// （服务端按时间推进），所以这里只能查状态、领礼物，不能代替你出发。
enum WorkBuddyGrowthAPI {

    static let chat = "https://copilot.tencent.com"
    static let growth = "/v2/activity/growth"
    static let desktopUA = "WorkBuddy/5.5.6 WorkBuddy/5.5.6 CLI/2.137.1"

    static func call(_ a: Account, path: String, method: String = "GET", body: String? = nil)
        async -> (Int, [String: Any]) {

        guard let url = URL(string: chat + path) else { return (-1, [:]) }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 30
        var h: [String: String] = [
            "Authorization": "Bearer " + a.accessToken,
            "Accept": "application/json, text/plain, */*",
            "Content-Type": "application/json",
            "User-Agent": desktopUA,
        ]
        if !a.uid.isEmpty { h["X-User-Id"] = a.uid }
        if !a.domain.isEmpty { h["X-Domain"] = a.domain }
        for (k, v) in h { req.setValue(v, forHTTPHeaderField: k) }
        if method == "POST" { req.httpBody = (body ?? "{}").data(using: .utf8) }

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            return (code, obj)
        } catch {
            return (-1, ["err": error.localizedDescription])
        }
    }

    // MARK: - 旅行

    /// 旅行状态。`idle` = 猫在家；其余值表示出行中或礼物待领。
    static func travelStatus(_ a: Account) async -> (state: String, detail: [String: Any]) {
        let (code, obj) = await call(a, path: growth + "/buddy/travel/status")
        guard code == 200 else { return ("", ["err": "HTTP \(code)"]) }
        let data = JSONHelp.dict(obj["data"]) ?? [:]
        return (JSONHelp.str(data["state"]), data)
    }

    /// 领取旅行带回的礼物（客户端里的 claimTravelReward）
    static func claimTravel(_ a: Account) async -> (ok: Bool, msg: String) {
        let (code, obj) = await call(a, path: growth + "/buddy/travel/claim", method: "POST", body: "{}")
        if code != 200 { return (false, "请求失败（HTTP \(code)）") }
        if let c = obj["code"] as? NSNumber, c.intValue != 0 {
            let msg = JSONHelp.str(obj["message"], JSONHelp.str(obj["msg"], "code=\(c.intValue)"))
            return (false, "领取失败：\(msg)")
        }
        let data = JSONHelp.dict(obj["data"])
        let credit = JSONHelp.int(data?["reward_credit"], 0)
        let energy = JSONHelp.int(data?["reward_energy"], 0)
        var parts: [String] = []
        if credit > 0 { parts.append("+\(credit) 积分") }
        if energy > 0 { parts.append("+\(energy) 能量") }
        return (true, parts.isEmpty ? "已领取旅行礼物" : "已领取旅行礼物 " + parts.joined(separator: " "))
    }

    // MARK: - 盲盒

    static func quota(_ a: Account) async -> (balance: Int, cost: Int, affordable: Int) {
        let (code, obj) = await call(a, path: growth + "/buddy/quota")
        guard code == 200 else { return (-1, -1, -1) }
        let data = JSONHelp.dict(obj["data"]) ?? [:]
        return (JSONHelp.int(data["balance"], -1),
                JSONHelp.int(data["cost_per_open"], -1),
                JSONHelp.int(data["affordable"], 0))
    }

    /// 开盒。开之前必须先确认旅行是 idle，否则会把待领的礼物覆盖掉。
    static func openBox(_ a: Account, count: Int) async -> (ok: Bool, msg: String) {
        let n = max(1, min(count, 5))
        let (code, obj) = await call(a, path: growth + "/buddy/open", method: "POST", body: "{\"count\":\(n)}")
        if code != 200 { return (false, "请求失败（HTTP \(code)）") }
        if let c = obj["code"] as? NSNumber, c.intValue != 0 {
            return (false, JSONHelp.str(obj["msg"], "开盒失败（code=\(c.intValue)）"))
        }
        return (true, "开盒 \(n) 次成功")
    }
}
