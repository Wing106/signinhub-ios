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
        // 客户端 bundle 里真正调的是 `/activity/growth/buddy/info`（**没有 /v2 前缀**），
        // 返回的 data 里带完整 buddy 信息；安卓注释里那个 /v2/.../travel/status 只是其一。
        var fallback: [String: Any] = [:]
        for path in ["/activity/growth/buddy/info", growth + "/buddy/travel/status"] {
            let (code, obj) = await call(a, path: path)
            if code != 200 { continue }
            if let c = obj["code"] as? NSNumber, c.intValue != 0 { continue }
            let data = JSONHelp.dict(obj["data"]) ?? [:]
            if data.isEmpty { continue }
            if fallback.isEmpty { fallback = data }

            var state = JSONHelp.str(data["state"])
            if state.isEmpty { state = JSONHelp.str(JSONHelp.dict(data["travel"])?["state"]) }
            if state.isEmpty { state = JSONHelp.str(data["travel_state"]) }
            if state.isEmpty { state = JSONHelp.str(JSONHelp.dict(data["buddy"])?["state"]) }
            if state.isEmpty {
                // 有些接口不给 state，只给布尔
                if let going = data["traveling"] as? Bool, going { state = "traveling" }
                if let going = data["is_traveling"] as? Bool, going { state = "traveling" }
                if let st = data["status"] as? String, !st.isEmpty { state = st }
            }
            // 关键：这个路径没拿到 state 就继续试下一条，不要提前 return
            if state.isEmpty { continue }
            return (state, data)
        }
        return ("", fallback.isEmpty ? ["err": "接口不可用"] : fallback)
    }

    /// 领回旅行带回的礼物（客户端 `claimTravelReward`，路径同样没有 /v2）
    static func claimTravel(_ a: Account) async -> (ok: Bool, msg: String) {
        for path in ["/activity/growth/buddy/travel/claim", growth + "/buddy/travel/claim"] {
            let (code, obj) = await call(a, path: path, method: "POST", body: "{}")
            if code == 404 { continue }
            if code != 200 { return (false, "请求失败（HTTP \(code)）") }
            if let c = obj["code"] as? NSNumber, c.intValue != 0 {
                let msg = JSONHelp.str(obj["message"], JSONHelp.str(obj["msg"], "code=\(c.intValue)"))
                return (false, "领取失败：\(msg)")
            }
            let data = JSONHelp.dict(obj["data"]) ?? [:]
            let credit = JSONHelp.int(data["reward_credit"], 0)
            let energy = JSONHelp.int(data["reward_energy"], 0)
            var parts: [String] = []
            if credit > 0 { parts.append("+\(credit) 积分") }
            if energy > 0 { parts.append("+\(energy) 能量") }
            return (true, parts.isEmpty ? "已领回旅行礼物" : "已领回旅行礼物 " + parts.joined(separator: " "))
        }
        return (false, "领取接口不可用")
    }

    /// 旅行剩余时间：能解析就给人话，解析不了就把字段名亮出来（临时诊断用）
    static func travelHint(from detail: [String: Any], state: String) -> String {
        let st = state.lowercased()
        if state.isEmpty { return "状态未知" }
        if st == "idle" { return "在家（可以开盒）" }

        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(identifier: "Asia/Shanghai")

        for key in ["remain_seconds", "remaining_seconds", "left_seconds", "seconds_left", "countdown", "remainSeconds"] {
            let n = JSONHelp.int(detail[key], -1)
            if n > 0 {
                if n >= 3600 { return "约 \(n / 3600) 小时 \((n % 3600) / 60) 分后回来" }
                return "约 \(n / 60) 分钟后回来"
            }
        }

        for key in ["arrive_at", "arriveAt", "arrival_time", "depart_at", "departAt", "start_at",
                    "end_time", "ends_at", "endTime", "travel_end_time", "travelEndTime",
                    "finish_time", "finish_at", "return_at", "return_time", "done_at", "expire_at"] {
            guard let raw = detail[key] else { continue }
            var date: Date?
            if let num = raw as? NSNumber {
                let v = num.doubleValue
                date = Date(timeIntervalSince1970: v > 1_000_000_000_000 ? v / 1000 : v)
            } else if let text = raw as? String {
                for pattern in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm"] {
                    fmt.dateFormat = pattern
                    if let d = fmt.date(from: text) { date = d; break }
                }
                if date == nil { date = ISO8601DateFormatter().date(from: text) }
            }
            if let d = date, d > Date() {
                fmt.dateFormat = "MM-dd HH:mm"
                return "预计 \(fmt.string(from: d)) 回来"
            }
        }

        var keys = Array(detail.keys)
        for value in detail.values {
            if let nested = value as? [String: Any] { keys += Array(nested.keys) }
        }
        let unique = Array(Set(keys)).sorted()
        return "旅行中" + (unique.isEmpty ? "" : "（字段：" + unique.prefix(8).joined(separator: ",") + "）")
    }

    /// 领取旅行带回的礼物（客户端里的 claimTravelReward）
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

    // MARK: - 每日任务

    struct GrowthTask: Identifiable {
        var code: String
        var title: String
        var current: Int
        var target: Int
        var acceptStatus: String
        var rewardCredit: Int
        var rewardEnergy: Int

        var id: String { code }
        var claimed: Bool { acceptStatus == "claimed" }
        var done: Bool { target > 0 && current >= target }
        var claimable: Bool { !claimed && (done || acceptStatus == "completed") }

        var statusText: String {
            if claimed { return "已领取" }
            if claimable { return "待领取" }
            if acceptStatus == "in_progress" || (target > 0 && current > 0) {
                return "进行中 \(current)/\(target)"
            }
            if acceptStatus == "accepted" { return "待完成" }
            return target > 0 ? "未开始 0/\(target)" : "未开始"
        }
    }

    static func tasks(_ a: Account) async -> [GrowthTask] {
        let (code, obj) = await call(a, path: growth + "/tasks")
        guard code == 200 else { return [] }
        let list = JSONHelp.arr(JSONHelp.dict(obj["data"])?["tasks"])
        return list.compactMap { t in
            let taskCode = JSONHelp.str(t["task_code"])
            if taskCode.isEmpty { return nil }
            let progress = JSONHelp.dict(t["progress"]) ?? [:]
            return GrowthTask(
                code: taskCode,
                title: JSONHelp.str(t["title"], taskCode),
                current: JSONHelp.int(progress["current"], 0),
                target: JSONHelp.int(progress["target"], 0),
                acceptStatus: JSONHelp.str(t["accept_status"]),
                rewardCredit: JSONHelp.int(t["reward_credit"], 0),
                rewardEnergy: JSONHelp.int(t["reward_energy"], 0)
            )
        }
    }

    /// 领取单个任务。注意这个接口在 **www.workbuddy.cn**（不是 copilot 域），
    /// 并且要带 web 的那组头（x-client-platform / Origin / Referer），少一个就 403。
    static func claimTask(_ a: Account, taskCode: String) async -> (ok: Bool, msg: String) {
        let url = "https://www.workbuddy.cn/activity/growth/tasks/\(taskCode)/claim"
        guard let u = URL(string: url) else { return (false, "URL 无效") }
        var req = URLRequest(url: u)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.httpBody = "{}".data(using: .utf8)
        let webUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
            + "(KHTML, like Gecko) Chrome/152.0.0.0 Safari/537.36"
        let headers: [String: String] = [
            "Authorization": "Bearer " + a.accessToken,
            "Content-Type": "application/json",
            "x-client-platform": "web",
            "Origin": "https://www.workbuddy.cn",
            "Referer": "https://www.workbuddy.cn/profile/growth-center",
            "User-Agent": webUA,
        ]
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if !a.uid.isEmpty { req.setValue(a.uid, forHTTPHeaderField: "X-User-Id") }

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            if status != 200 {
                return (false, "领取失败（HTTP \(status)）")
            }
            let d = JSONHelp.dict(obj["data"]) ?? [:]
            let credit = JSONHelp.int(d["credit"], 0)
            let energy = JSONHelp.int(d["energy"], 0)
            if JSONHelp.bool(d["already_claimed"], false) { return (true, "已领过") }
            var parts: [String] = []
            if credit > 0 { parts.append("+\(credit) 积分") }
            if energy > 0 { parts.append("+\(energy) 能量") }
            return (true, parts.isEmpty ? "已领取" : "领取 " + parts.joined(separator: " "))
        } catch {
            return (false, "网络错误：\(error.localizedDescription)")
        }
    }

    /// 一键领取所有可领任务
    static func claimAllTasks(_ a: Account) async -> (claimed: Int, detail: String) {
        let list = await tasks(a)
        let pending = list.filter { $0.claimable }
        if pending.isEmpty { return (0, "没有可领取的任务") }
        var okCount = 0
        var creditSum = 0
        var lastMsg = ""
        for task in pending {
            let r = await claimTask(a, taskCode: task.code)
            if r.ok { okCount += 1; creditSum += task.rewardCredit }
            lastMsg = r.msg
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        let detail = okCount > 0
            ? "领取 \(okCount)/\(pending.count) 个任务" + (creditSum > 0 ? "，共 +\(creditSum) 积分" : "")
            : "领取失败：\(lastMsg)"
        return (okCount, detail)
    }

    // MARK: - 官网热力图

    struct HeatData {
        var cells: [[String: Any]] = []
        var todayDate: String = ""
        var todayScore: Int = 0
    }

    /// 官网签到热力图（近一年）。统计页拿它画格子 —— 本地记录重装就没了，
    /// 官方这份才是「连登天数 / 累计天数」的正确口径。
    static func heatCells(_ a: Account) async -> HeatData? {
        let (code, obj) = await call(a, path: growth + "/heatmap")
        guard code == 200 else { return nil }
        let d = JSONHelp.dict(obj["data"]) ?? [:]
        var out = HeatData()
        var cells: [[String: Any]] = []
        for c in JSONHelp.arr(d["cells"]) {
            let date = JSONHelp.str(c["date"])
            if date.isEmpty { continue }
            cells.append(["date": date, "score": JSONHelp.int(c["score"], 0)])
        }
        out.cells = cells
        let today = JSONHelp.dict(d["today"]) ?? [:]
        out.todayDate = JSONHelp.str(today["date"])
        out.todayScore = JSONHelp.int(today["score"], 0)
        return out
    }

    // MARK: - 补登卡

    struct MakeupInfo {
        var cards: Int = 0
        var gaps: [String] = []
    }

    static func dayFormatter() -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }

    static func parseDay(_ text: String) -> Date? {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return nil }
        return dayFormatter().date(from: t)
    }

    static func todayString() -> String { dayFormatter().string(from: Date()) }

    /// 补登卡余额 + 本月真正断登且未补的日期。
    ///
    /// 断点**必须从 `/heatmap` 的 `score == 0` 反推**：`/streak` 的 `makeup_dates` 是
    /// 「已经补过的记录」，不是断点本身。起始日取三者最晚：本月一号、活动上线日、2026-06-17。
    static func makeupInfo(_ a: Account) async -> MakeupInfo? {
        let (c1, st) = await call(a, path: growth + "/streak")
        guard c1 == 200 else { return nil }
        let d = JSONHelp.dict(st["data"]) ?? [:]
        var info = MakeupInfo()
        info.cards = JSONHelp.int(JSONHelp.dict(d["makeup_cards"])?["balance"], 0)
        let launch = JSONHelp.str(d["launch_date"])

        var madeUp = Set<String>()
        if let arr = JSONHelp.dict(d["streak"])?["makeup_dates"] as? [Any] {
            for v in arr where (v as? String) != nil {
                madeUp.insert(v as! String)
            }
        }

        let (c2, hm) = await call(a, path: growth + "/heatmap")
        guard c2 == 200 else { return info }
        let hd = JSONHelp.dict(hm["data"]) ?? [:]
        let todayStr = JSONHelp.str(JSONHelp.dict(hd["today"])?["date"])
        guard let today = parseDay(todayStr.isEmpty ? todayString() : todayStr) else { return info }

        let cal = Calendar(identifier: .gregorian)
        var start = cal.date(from: cal.dateComponents([.year, .month], from: today)) ?? today
        if let l = parseDay(launch), l > start { start = l }
        if let floor = parseDay("2026-06-17"), floor > start { start = floor }

        var gaps: [String] = []
        for cell in JSONHelp.arr(hd["cells"]) {
            let dateStr = JSONHelp.str(cell["date"])
            guard let day = parseDay(dateStr) else { continue }
            let score = JSONHelp.dbl(cell["score"]) ?? -1
            if score != 0 { continue }
            if day < start || day >= today { continue }
            if madeUp.contains(dateStr) { continue }
            gaps.append(dateStr)
        }
        info.gaps = gaps.sorted(by: >)
        return info
    }

    /// 用一张补登卡补某一天。上游对「不需要补」返回 400 + `no makeup needed`。
    static func useMakeup(_ a: Account, date: String) async -> (ok: Bool, msg: String) {
        let body = "{\"target_date\":\"\(date)\"}"
        let (code, obj) = await call(a, path: growth + "/makeup-cards/use", method: "POST", body: body)
        if code == 200 { return (true, "补登 \(date) 成功") }
        let msg = JSONHelp.str(obj["msg"], JSONHelp.str(obj["message"], ""))
        if code == 400 && msg.lowercased().contains("no makeup needed") {
            return (true, "\(date) 已活跃/已补登")
        }
        return (false, "补登 \(date) 失败" + (msg.isEmpty ? "" : "：\(String(msg.prefix(80)))"))
    }

    // MARK: - 抽奖 / 连登

    /// 剩余抽奖次数（靠连登兑换获得）
    static func lotteryChances(_ a: Account) async -> Int {
        let (code, obj) = await call(a, path: growth + "/lottery/summary")
        guard code == 200 else { return -1 }
        let d = JSONHelp.dict(obj["data"]) ?? [:]
        return JSONHelp.int(d["chances"], 0)
    }

    static func lotteryDraw(_ a: Account) async -> (ok: Bool, msg: String) {
        let token = "draw-" + UUID().uuidString
        let (code, obj) = await call(a, path: growth + "/lottery/draw", method: "POST",
                                     body: "{\"client_token\":\"\(token)\"}")
        guard code == 200 else { return (false, "抽奖失败（HTTP \(code)）") }
        let prize = JSONHelp.str(JSONHelp.dict(obj["data"])?["prize_name"])
        return (true, prize.isEmpty ? "抽奖成功" : "抽中 \(prize)")
    }

    struct StreakInfo {
        var days: Int = 0
        var makeupCards: Int = 0
        /// tier_7d_status / tier_14d_status / tier_28d_status
        var tierStatus: [String: String] = [:]
    }

    /// 连登天数 + 各档兑换状态
    static func streakInfo(_ a: Account) async -> StreakInfo? {
        let (code, obj) = await call(a, path: growth + "/streak")
        guard code == 200 else { return nil }
        let d = JSONHelp.dict(obj["data"]) ?? [:]
        var info = StreakInfo()
        info.days = JSONHelp.int(JSONHelp.dict(d["streak"])?["days"], 0)
        let makeup = d["makeup_cards"]
        if let m = makeup as? [String: Any] {
            info.makeupCards = JSONHelp.int(m["balance"], 0)
        } else {
            info.makeupCards = JSONHelp.int(makeup, 0)
        }
        let redeem = JSONHelp.dict(d["redemption_status"]) ?? [:]
        for tier in ["7d", "14d", "28d"] {
            info.tierStatus[tier] = JSONHelp.str(redeem["tier_\(tier)_status"])
        }
        return info
    }

    static func streakDays(_ a: Account) async -> Int {
        (await streakInfo(a))?.days ?? -1
    }

    /// 连登兑换。tier = 7d / 14d / 28d
    static func redeem(_ a: Account, tier: String) async -> (ok: Bool, msg: String) {
        let body = "{\"tier\":\"\(tier)\",\"client_token\":\"redeem-\(tier)-\(UUID().uuidString)\"}"
        let (code, obj) = await call(a, path: growth + "/redeem", method: "POST", body: body)
        guard code == 200 else { return (false, "兑换失败（HTTP \(code)）") }
        if let c = obj["code"] as? NSNumber, c.intValue != 0 {
            return (false, JSONHelp.str(obj["msg"], "兑换失败（code=\(c.intValue)）"))
        }
        return (true, "兑换成功")
    }
}
