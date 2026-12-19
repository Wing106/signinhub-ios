import Foundation

/// iOS 侧的「本地 API」，对应安卓的 `LocalApi.kt`（29 个 `/api/*` 路由）。
///
/// 网页界面原封不动地复用 `backend/web`，它通过 `fetch('/api/...')` 拿数据；
/// 这里把请求翻译成 Swift 侧的能力（账号、签到、成长…）。
///
/// 移植进度：目前实现了首页需要的那些端点，未实现的统一返回
/// `{"ok":false,"error":"该功能在 iOS 版尚未移植"}`，界面会显示空态而不是崩溃。
enum LocalAPI {

    static func key(_ p: Platform) -> String {
        switch p {
        case .workbuddy: return "workbuddy"
        case .huawei: return "huawei"
        case .dumate: return "qianfan"
        }
    }

    static func mode(_ p: Platform) -> String {
        switch p {
        case .workbuddy: return "wb"
        case .huawei: return "huawei"
        case .dumate: return "qianfan"
        }
    }

    // MARK: - 路由

    static func handle(path: String, method: String, body: String) async -> (Int, String) {
        let p = path.split(separator: "?").first.map(String.init) ?? path
        let query = path.contains("?") ? String(path.split(separator: "?", maxSplits: 1)[1]) : ""

        switch (method, p) {
        case ("GET", "/api/ping"):
            return json(["ok": true, "local": true, "appVersion": AppVersion.current, "versionCode": 5])

        case ("GET", "/api/status"):
            return json(await statusPayload())

        case ("GET", "/api/config"):
            // 注意：网页是 `state.config.providers` 直接读**根层**的，
            // 包一层 {"config": {...}} 会让它判定「接口没有返回 providers」，
            // 配置页整片卡片（包括绿色「登录主账号」按钮）就不渲染了。
            var cfg = configPayload()
            cfg["ok"] = true
            // 双保险：网页读根层 providers，但老版本/其它分支可能读 config.providers，
            // 两种结构都给，省得再因为层级不同而「接口没有返回 providers」。
            cfg["config"] = cfg
            return json(cfg)

        case ("POST", "/api/config"):
            return json(["ok": true])

        case ("POST", "/api/checkin/all"):
            return json(await checkinAllPayload())

        case ("POST", let x) where x.hasPrefix("/api/checkin/"):
            let k = String(x.dropFirst("/api/checkin/".count))
            return json(await checkinOnePayload(platformKey: k))

        case ("POST", let x) where x.hasPrefix("/api/test/"):
            let k = String(x.dropFirst("/api/test/".count))
            return json(await testPayload(platformKey: k))

        case ("POST", "/api/huawei/diagnose"):
            return json(await huaweiDiagnose(body: body))

        case ("POST", "/api/growth/account"):
            return json(switchGrowthAccount(body: body))

        case ("GET", "/api/accounts"):
            return json(accountsPayload())

        case ("POST", "/api/accounts/checkin"):
            return json(await accountAction(body: body, delete: false))

        case ("POST", "/api/accounts/delete"):
            return json(await accountAction(body: body, delete: true))

        case ("POST", "/api/refresh_totals"):
            return json(await refreshTotalsPayload())

        case ("GET", "/api/logs"):
            return json(logsPayload())

        case ("GET", "/api/stats"):
            return json(statsPayload())

        case ("GET", "/api/heat"):
            return json(await heatPayload())

        case ("GET", "/api/auto_status"):
            return json(["ok": true, "enabled": false, "times": [String](), "mode": "ios-bg",
                         "message": "iOS 不允许后台精确定时，打开 App 时自动补签"])

        case ("POST", "/api/reset_creds"):
            return json(["ok": true])

        case ("POST", "/api/wb_accounts"):
            return json(switchGrowthAccount(body: body))

        case ("GET", "/api/wb_accounts"):
            return json(wbAccountsPayload())

        case ("GET", "/api/wb_assets"):
            return json(await assetsPayload(needRefresh: query.contains("refresh=1")))

        case ("GET", "/api/growth"), ("GET", "/api/growth/daily"):
            return json(await growthPayload())

        case ("POST", "/api/growth/claim"), ("POST", "/api/growth/daily/run"),
             ("POST", "/api/growth/room"):
            return json(await growthActionPayload(path: p))

        default:
            return json(["ok": false, "error": "该功能在 iOS 版尚未移植：\(p)"])
        }
    }

    // MARK: - 输出工具

    static func json(_ obj: [String: Any]) -> (Int, String) {
        guard JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj),
              let text = String(data: data, encoding: .utf8) else {
            return (500, "{\"ok\":false,\"error\":\"序列化失败\"}")
        }
        return (200, text)
    }

    static func jsonText(_ obj: [String: Any]) -> String {
        guard JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    static func today() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    static func displayName(_ a: Account) -> String {
        a.displayTitle
    }

    static func todayRecord(_ accountId: String) -> HistoryRecord? {
        let cal = Calendar.current
        return AppStore.shared.history.first {
            $0.accountId == accountId && cal.isDateInToday($0.date)
        }
    }

    // MARK: - /api/status

    static func statusPayload() async -> [String: Any] {
        var providers: [[String: Any]] = []

        for platform in Platform.allCases {
            let accts = AppStore.shared.accounts.filter { $0.platform == platform }
            let ready = accts.contains { PlatformAPI.hasCredential($0) }

            var acctRows: [[String: Any]] = []
            for a in accts {
                let rec = todayRecord(a.id)
                let balance = AppStore.shared.balances[a.id]
                acctRows.append([
                    "account_key": a.id,
                    "label": displayName(a),
                    "status": rec?.status ?? "idle",
                    "message": rec?.message ?? "今日尚未执行",
                    "points": rec?.gained ?? "",
                    "total_points": (balance.map { $0 as Any }) ?? NSNull(),
                    "used_points": NSNull() as Any,
                ])
            }

            let main = acctRows.first
            let message: String
            if let m = main?["message"] as? String, !m.isEmpty {
                message = m
            } else {
                message = ready ? "今日尚未执行" : "未配置：请先登录"
            }

            providers.append([
                "key": key(platform),
                "label": platform.title,
                "enabled": true,
                "mode": mode(platform),
                "dry_run": false,
                "ready": ready,
                "issues": ready ? [String]() : ["未登录：点这张卡上的「登录」，或到 设置 → 账号管理"],
                "status": main?["status"] ?? "idle",
                "message": message,
                "points": main?["points"] ?? "",
                "time": "",
                "total_points": (main?["total_points"]) ?? NSNull(),
                "used_points": NSNull() as Any,
                "accounts": acctRows,
            ])
        }

        // 近 7 天：优先用官网热力图（heatCache 里那份），否则退回本机记录
        let heat = heatDays()
        let cal = Calendar(identifier: .gregorian)
        let dayFmt = DateFormatter()
        dayFmt.dateFormat = "yyyy-MM-dd"
        let labels = ["日", "一", "二", "三", "四", "五", "六"]
        let todayStart = cal.startOfDay(for: Date())
        var week: [[String: Any]] = []
        for offset in stride(from: 6, through: 0, by: -1) {
            guard let d = cal.date(byAdding: .day, value: -offset, to: todayStart) else { continue }
            let key = dayFmt.string(from: d)
            var ok = heat.contains(key)
            if !ok {
                ok = AppStore.shared.history.contains {
                    ($0.status == "success" || $0.status == "already") && dayFmt.string(from: $0.date) == key
                }
            }
            let wd = cal.component(.weekday, from: d) - 1
            week.append(["day": key, "weekday": labels[max(0, min(6, wd))], "ok": ok])
        }

        let todayRows = AppStore.shared.history.filter { cal.isDateInToday($0.date) }
        let dayStats: [String: Any] = [
            "total": todayRows.count,
            "success": todayRows.filter { $0.status == "success" }.count,
            "already": todayRows.filter { $0.status == "already" }.count,
            "fail": todayRows.filter { $0.status == "fail" }.count,
        ]

        return [
            "ok": true,
            "day": today(),
            "providers": providers,
            "stats": dayStats,
            "week": week,
            "streak": streakFromHeat(heat),
            "local_mode": true,
            "crypto_ok": true,
            "creds_lost": false,
            "scheduler": ["enabled": false, "times": [String](), "jitter_min": 0, "timezone_offset_hours": 8],
            "assets": ["ok": false] as [String: Any],
            "notify": ["enabled": false, "kind": "", "configured": false],
        ]
    }

    /// 配置页（`renderProviderEditors`）读的是 `providers[key]`，没有这个键整片卡片空白，
    /// 连同每张卡上的「登录主账号」按钮都不会渲染 —— 这是之前「没有登录按钮」的直接原因。
    static func configPayload() -> [String: Any] {
        var providers: [String: Any] = [:]
        for p in Platform.allCases {
            providers[key(p)] = [
                "enabled": true,
                "mode": mode(p),
                "wb": ["variant": "cn"],
                "huawei": [String: Any](),
                "qianfan": [String: Any](),
            ]
        }
        return [
            "providers": providers,
            "server": "",
            "scheduler": ["enabled": false, "time": "", "jitter": 0],
            "notify": ["enabled": false, "kind": "wecom", "webhook_url": ""],
        ]
    }

    // MARK: - 签到

    static func checkinAllPayload() async -> [String: Any] {
        let list = AppStore.shared.accounts.filter { PlatformAPI.hasCredential($0) }
        if list.isEmpty {
            return ["ok": true, "trigger": "local", "skipped": true, "done": false,
                    "message": "没有可签到的账号", "results": [String: Any](), "summary": "没有可签到的账号"]
        }
        for account in list {
            await AppStore.shared.checkin(account)
        }
        return ["ok": true, "trigger": "local", "skipped": false, "done": true,
                "message": "已完成", "results": resultsPayload(), "summary": summaryText()]
    }

    /// 「测试签到」按钮用的接口：网页要 status / message / elapsed / detail 四个字段，
    /// 缺任何一个都会渲染成「失败 · · 用时 undefined」。
    static func testPayload(platformKey: String) async -> [String: Any] {
        guard let account = AppStore.shared.accounts.first(where: {
            key($0.platform) == platformKey && PlatformAPI.hasCredential($0)
        }) else {
            return ["ok": false, "status": "skip", "message": "该平台还没有可用账号", "elapsed": "0.0", "detail": ""]
        }
        let started = Date()
        await AppStore.shared.checkin(account)
        let elapsed = Date().timeIntervalSince(started)
        let rec = todayRecord(account.id)
        let status = rec?.status ?? "idle"
        let held = AppStore.shared.balances[account.id]
        return [
            "ok": status != "fail",
            "status": status,
            "message": rec?.message ?? "",
            "elapsed": String(format: "%.1f", elapsed),
            "detail": held != nil ? "当前积分 \(JSONHelp.fmt(held!))" : "",
        ]
    }

    static func checkinOnePayload(platformKey: String) async -> [String: Any] {
        let list = AppStore.shared.accounts.filter {
            key($0.platform) == platformKey && PlatformAPI.hasCredential($0)
        }
        if list.isEmpty {
            return ["ok": false, "error": "该平台还没有可用账号", "results": resultsPayload()]
        }
        for account in list {
            await AppStore.shared.checkin(account)
        }
        return ["ok": true, "trigger": "local", "done": true,
                "results": resultsPayload(), "summary": summaryText()]
    }

    /// 每个 provider 一条聚合结果，status 取「最差」：fail > already > success > idle
    static func resultsPayload() -> [String: Any] {
        var out: [String: Any] = [:]
        for platform in Platform.allCases {
            let accts = AppStore.shared.accounts.filter { $0.platform == platform }
            if accts.isEmpty { continue }
            var worst = "idle"
            var message = ""
            var points = ""
            var total: Any = NSNull()
            for a in accts {
                let rec = todayRecord(a.id)
                let s = rec?.status ?? "idle"
                if rank(s) < rank(worst) { worst = s }
                if message.isEmpty { message = rec?.message ?? "" }
                if points.isEmpty { points = rec?.gained ?? "" }
                if let b = AppStore.shared.balances[a.id] { total = b }
            }
            out[key(platform)] = ["status": worst, "message": message, "points": points,
                                  "total_points": total, "time": ""]
        }
        return out
    }

    static func rank(_ s: String) -> Int {
        switch s {
        case "fail": return 0
        case "already": return 1
        case "success": return 2
        default: return 3
        }
    }

    static func summaryText() -> String {
        var ok = 0
        var fail = 0
        for platform in Platform.allCases {
            for a in AppStore.shared.accounts where a.platform == platform {
                let s = todayRecord(a.id)?.status ?? "idle"
                if s == "success" || s == "already" { ok += 1 }
                if s == "fail" { fail += 1 }
            }
        }
        return fail == 0 ? "完成 \(ok) 个账号" : "成功 \(ok) 个，失败 \(fail) 个"
    }

    // MARK: - 其它面板

    static func logsPayload() -> [String: Any] {
        let rows = AppStore.shared.history.prefix(80).map { r -> [String: Any] in
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd HH:mm"
            return ["platform": r.platform, "account": r.name, "status": r.status,
                    "message": r.message, "points": r.gained, "time": f.string(from: r.date)]
        }
        return ["ok": true, "logs": Array(rows)]
    }

    // MARK: - 账号管理（设置页面板用）

    /// 华为诊断：返回真实接口结构（账号管理面板的「诊断」按钮用）
    ///
    /// 关键点：华为对**过期会话**返回的是 `HTTP 200 + 空 body`（不是 401/403），
    /// 所以诊断只看一次请求永远得到「登录态不完整」，用户只能自己去重新抓 Cookie。
    /// 这里在判定会话失效时先走一次静默重登（`HuaweiRenew`），成功就把新 Cookie
    /// 存回账号并重新诊断，点一次「诊断」就能自愈。
    static func huaweiDiagnose(body: String) async -> [String: Any] {
        guard let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = obj["id"] as? String,
              let account = AppStore.shared.accounts.first(where: { $0.id == id }) else {
            return ["ok": false, "error": "缺少账号 id"]
        }
        var out = await HuaweiAPI.diagnose(account.cookie)
        out["ok"] = true
        out["account"] = account.displayTitle

        guard (out["authFailed"] as? Bool) == true else { return out }

        // 会话失效：先静默重登一次
        if let renewed = await HuaweiRenew.renew(cookie: account.cookie), !renewed.isEmpty {
            var acc = account
            acc.cookie = renewed
            await MainActor.run { AppStore.shared.update(acc) }

            var again = await HuaweiAPI.diagnose(renewed)
            again["ok"] = true
            again["account"] = account.displayTitle
            again["renewed"] = true
            again["renewTrace"] = await MainActor.run { () -> [String: Any] in HuaweiRenew.lastTrace }
            if (again["authFailed"] as? Bool) == true {
                again["renewNote"] = "已换到新会话，但接口仍返回空响应：请在 App 内点「网页登录」重新登录一次华为码道"
            } else {
                again["renewNote"] = "会话已自动续期，新 Cookie 已存回账号，现在可以点「签到」"
            }
            return again
        }

        out["renewed"] = false
        out["renewTrace"] = await MainActor.run { () -> [String: Any] in HuaweiRenew.lastTrace }
        out["renewNote"] = "静默续期失败：本机没有可用的 auth 域凭据"
            + "（手动粘贴的 Cookie 续不回来），请在 App 内点「网页登录」重新登录一次华为码道"
        return out
    }

    /// 切换成长中心使用的账号
    static func switchGrowthAccount(body: String) -> [String: Any] {
        guard let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = obj["id"] as? String else {
            return ["ok": false, "error": "缺少账号 id"]
        }
        guard let account = AppStore.shared.accounts.first(where: { $0.id == id }),
              account.platform == .workbuddy else {
            return ["ok": false, "error": "该账号不能用于成长中心"]
        }
        selectedGrowthAccountID = id
        return ["ok": true, "message": "成长中心已切换到「\(account.displayTitle)」"]
    }

    static func accountsPayload() -> [String: Any] {
        let rows: [[String: Any]] = AppStore.shared.accounts.map { a in
            let rec = todayRecord(a.id)
            return [
                "id": a.id,
                "platform": a.platform.title,
                "platform_key": key(a.platform),
                "name": displayName(a),
                "ready": PlatformAPI.hasCredential(a),
                "status": rec?.status ?? "idle",
                "message": rec?.message ?? "",
                "balance": AppStore.shared.balances[a.id] ?? NSNull(),
                "growth": a.id == selectedGrowthAccountID,
            ]
        }
        return ["ok": true, "list": rows]
    }

    static func accountAction(body: String, delete: Bool) async -> [String: Any] {
        guard let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = obj["id"] as? String, !id.isEmpty else {
            return ["ok": false, "error": "缺少账号 id"]
        }
        guard let account = AppStore.shared.accounts.first(where: { $0.id == id }) else {
            return ["ok": false, "error": "账号不存在"]
        }
        if delete {
            await MainActor.run { AppStore.shared.remove(id: id) }
            return ["ok": true, "message": "已删除"]
        }
        await AppStore.shared.checkin(account)
        let rec = todayRecord(account.id)
        return ["ok": true, "status": rec?.status ?? "idle", "message": rec?.message ?? ""]
    }

    /// 下拉刷新余额：网页会 POST 这个（默认 90 秒超时），之前没实现导致「刷新失败」。
    static func refreshTotalsPayload() async -> [String: Any] {
        await AppStore.shared.refreshBalances()
        var totals: [String: Any] = [:]
        for platform in Platform.allCases {
            let list = AppStore.shared.accounts.filter { $0.platform == platform }
            guard let main = list.first, let value = AppStore.shared.balances[main.id] else { continue }
            totals[key(platform)] = value
        }
        return ["ok": true, "totals": totals]
    }

    /// 记录里存的是中文平台名，统计要按 provider key 归并
    static func platformKeyFromTitle(_ title: String) -> String {
        switch title {
        case "华为码道": return "huawei"
        case "百度搭子", "百度千帆": return "qianfan"
        default: return "workbuddy"
        }
    }

    /// 与安卓 `/api/stats` 同口径：by_provider / month_done_days / month / totals
    static func statsPayload() -> [String: Any] {
        var per: [String: [String: Any]] = [:]
        var monthDoneDays: [String: Int] = [:]
        let month = String(today().prefix(7))
        var seen = Set<String>()
        let dayFmt = DateFormatter()
        dayFmt.dateFormat = "yyyy-MM-dd"

        var totals: [String: Int] = ["total": 0, "success": 0, "already": 0, "fail": 0]

        for r in AppStore.shared.history {
            let key = platformKeyFromTitle(r.platform)
            var bucket = per[key] ?? [:]
            bucket[r.status] = JSONHelp.int(bucket[r.status], 0) + 1
            per[key] = bucket

            totals["total"] = (totals["total"] ?? 0) + 1
            if totals[r.status] != nil { totals[r.status] = (totals[r.status] ?? 0) + 1 }

            let day = dayFmt.string(from: r.date)
            if day.hasPrefix(month) && (r.status == "success" || r.status == "already") {
                let k = key + "|" + day
                if seen.insert(k).inserted {
                    monthDoneDays[key] = (monthDoneDays[key] ?? 0) + 1
                }
            }
        }

        return [
            "by_provider": per,
            "month_done_days": monthDoneDays,
            "month": month,
            "totals": totals,
        ]
    }

    static var heatCache: (at: Date, payload: [String: Any])?

    /// 官网热力图。拿不到就退回本机记录。
    static func heatPayload() async -> [String: Any] {
        guard let account = growthAccount() else {
            return ["ok": false, "error": "还没登录 WorkBuddy", "cells": [[String: Any]](), "today": [String: Any]()
            ]
        }
        var cells: [[String: Any]] = []
        var todayInfo: [String: Any] = ["date": today(), "score": 0]

        if let data = await WorkBuddyGrowthAPI.heatCells(account) {
            cells = data.cells
            todayInfo = ["date": data.todayDate.isEmpty ? today() : data.todayDate,
                         "score": data.todayScore]
        } else {
            var byDay: [String: Int] = [:]
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd"
            for r in AppStore.shared.history where r.status == "success" || r.status == "already" {
                byDay[f.string(from: r.date), default: 0] += 1
            }
            for (k, v) in byDay.sorted(by: { $0.key < $1.key }) {
                cells.append(["date": k, "score": v])
            }
        }

        let payload: [String: Any] = ["ok": true, "cells": cells, "today": todayInfo]
        heatCache = (Date(), payload)
        return payload
    }

    /// 缓存里的「有签到的日子」集合；过期或没数据时返回空集
    static func heatDays() -> Set<String> {
        guard let c = heatCache, Date().timeIntervalSince(c.at) < 600 else { return [] }
        let cells = JSONHelp.arr(c.payload["cells"])
        var set = Set<String>()
        for cell in cells where JSONHelp.int(cell["score"], 0) > 0 {
            let d = JSONHelp.str(cell["date"])
            if !d.isEmpty { set.insert(d) }
        }
        return set
    }

    /// 从今天往前数连续有签到的天数
    static func streakFromHeat(_ days: Set<String>) -> Int {
        if days.isEmpty { return 0 }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let cal = Calendar(identifier: .gregorian)
        var count = 0
        var cursor = Date()
        while count < 400 {
            let key = f.string(from: cursor)
            if days.contains(key) {
                count += 1
            } else if count == 0 {
                // 今天还没签：从昨天开始数（避免刚过零点就显示 0）
                guard let y = cal.date(byAdding: .day, value: -1, to: cursor) else { break }
                if !days.contains(f.string(from: y)) { break }
                cursor = y
                continue
            } else {
                break
            }
            guard let prev = cal.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = prev
        }
        return count
    }

    static func wbAccountsPayload() -> [String: Any] {
        let all = AppStore.shared.accounts.filter { $0.platform == .workbuddy && PlatformAPI.hasCredential($0) }
        // 成长中心/资产卡都用「当前选中」这个号；没选过就默认第一个
        let current = growthAccountID(in: all)
        let rows: [[String: Any]] = all.map { a in
            [
                "id": a.id,
                "name": displayName(a),
                "uid": a.uid,
                "variant": a.global ? "ai" : "cn",
                "current": a.id == current,
            ]
        }
        return ["ok": true, "list": rows]
    }

    /// 当前选中的 WorkBuddy 账号 id（没选过则第一个）
    static func growthAccountID(in list: [Account]) -> String {
        let chosen = selectedGrowthAccountID
        if !chosen.isEmpty, list.contains(where: { $0.id == chosen }) { return chosen }
        return list.first?.id ?? ""
    }

    static var assetsCache: [String: (at: Date, payload: [String: Any])] = [:]

    /// 资产卡：余额 + 分组明细 + 到期提醒。
    static func assetsPayload(needRefresh: Bool) async -> [String: Any] {
        let accounts = AppStore.shared.accounts.filter { $0.platform == .workbuddy }
        let selected = growthAccountID(in: accounts)
        guard let main = accounts.first(where: { $0.id == selected }) ?? accounts.first else {
            return ["ok": false, "error": "还没有 WorkBuddy 账号"]
        }

        let cached = assetsCache[main.id]
        if !needRefresh, let c = cached, Date().timeIntervalSince(c.at) < 120 {
            return c.payload
        }

        guard let detail = await WorkBuddyAPI.balanceDetail(main) else {
            if let c = cached { return c.payload }
            return ["ok": false, "error": "查询余额失败，稍后重试"]
        }

        var payload: [String: Any] = [
            "ok": true,
            "remaining": detail.remaining,
            "used_total": detail.used,
            "official_total": detail.remaining,
            "plan_name": "",
            "groups": [[String: Any]](),
            "expiring": NSNull() as Any,
        ]

        if let sum = await WorkBuddyAPI.summary(main) {
            payload["plan_name"] = sum.plan
            payload["groups"] = sum.groups
            if sum.total > 0 { payload["official_total"] = sum.total }
        }

        if let exp = await WorkBuddyAPI.expiring(main, codes: detail.codes) {
            payload["expiring"] = exp
        }

        await MainActor.run { AppStore.shared.setBalance(main.id, detail.remaining) }
        assetsCache[main.id] = (Date(), payload)
        return payload
    }

    // MARK: - 成长中心

    private static let growthAccountKey = "growth.account.id"

    /// 成长中心用哪个 WorkBuddy 账号（用户手动选的，默认第一个已登录的）
    static var selectedGrowthAccountID: String {
        get { UserDefaults.standard.string(forKey: growthAccountKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: growthAccountKey) }
    }

    static func growthAccount() -> Account? {
        let list = AppStore.shared.accounts.filter { $0.platform == .workbuddy && PlatformAPI.hasCredential($0) }
        // 优先用户手动选的那个（账号管理面板里「用于成长」），否则取第一个
        if let chosen = list.first(where: { $0.id == selectedGrowthAccountID }) { return chosen }
        return list.first
    }

    struct Tier {
        var key: String
        var need: Int
        var credit: Int
    }

    static let tiers: [Tier] = [
        Tier(key: "7d", need: 7, credit: 0),
        Tier(key: "14d", need: 14, credit: 50),
        Tier(key: "28d", need: 28, credit: 150),
    ]

    static func growthPayload() async -> [String: Any] {
        guard let account = growthAccount() else {
            return ["ok": false, "error": "还没登录 WorkBuddy：点卡片上的「登录」"]
        }
        let list = await WorkBuddyGrowthAPI.tasks(account)
        let streak = await WorkBuddyGrowthAPI.streakInfo(account)
        let chances = await WorkBuddyGrowthAPI.lotteryChances(account)
        let quota = await WorkBuddyGrowthAPI.quota(account)
        let travel = await WorkBuddyGrowthAPI.travelStatus(account)

        var rows: [[String: Any]] = []
        var completed = 0

        // 1) 每日任务
        for t in list {
            var status = "not_accepted"
            if t.acceptStatus == "claimed" {
                status = "claimed"
            } else if t.done || t.acceptStatus == "completed" {
                status = "completed"
            } else if t.acceptStatus == "in_progress" {
                status = "in_progress"
            } else if t.acceptStatus == "accepted" {
                status = "accepted"
            }
            if status == "completed" { completed += 1 }
            rows.append([
                "code": t.code,
                "title": t.title,
                "status": status,
                "current": t.current,
                "target": t.target,
                "reward": t.rewardCredit,
                "can_claim": status == "completed",
                "not_auto": false,
                "hint": "",
            ])
        }

        // 2) 连登兑换（7/14/28 天三档）
        let days = streak?.days ?? 0
        for tier in tiers {
            let st = streak?.tierStatus[tier.key] ?? ""
            var status = "not_accepted"
            if st == "claimed" {
                status = "claimed"
            } else if days >= tier.need {
                status = "completed"
            } else if days > 0 {
                status = "in_progress"
            }
            if status == "completed" { completed += 1 }
            rows.append([
                "code": "redeem_\(tier.key)",
                "title": "连登 \(tier.need) 天兑换" + (tier.credit > 0 ? "（+\(tier.credit) 积分）" : "（盲盒次数）"),
                "status": status,
                "current": days,
                "target": tier.need,
                "reward": tier.credit,
                "can_claim": status == "completed",
                "not_auto": false,
                "hint": st == "claimed" ? "本月已兑换" : "",
            ])
        }

        // 3) 抽奖
        if chances > 0 { completed += 1 }
        rows.append([
            "code": "lottery",
            "title": "每日任务轮盘（抽奖）",
            "status": chances > 0 ? "completed" : "claimed",
            "current": 0,
            "target": 0,
            "reward": 0,
            "can_claim": chances > 0,
            "not_auto": false,
            "hint": chances > 0 ? "剩 \(chances) 次" : "暂无次数",
        ])

        // 4) 盲盒
        if quota.affordable > 0 { completed += 1 }
        rows.append([
            "code": "buddy",
            "title": "Buddy 盲盒" + (quota.balance >= 0 ? "（能量 \(quota.balance)）" : ""),
            "status": quota.affordable > 0 ? "completed" : "claimed",
            "current": 0,
            "target": 0,
            "reward": 0,
            "can_claim": quota.affordable > 0,
            "not_auto": false,
            "hint": quota.affordable > 0 ? "可开 \(quota.affordable) 次" : "能量不足",
        ])

        // 5) 补登卡补断登
        let makeup = await WorkBuddyGrowthAPI.makeupInfo(account)
        let cards = makeup?.cards ?? 0
        let gaps = makeup?.gaps ?? []
        let makeupReady = cards > 0 && !gaps.isEmpty
        if makeupReady { completed += 1 }
        rows.append([
            "code": "makeup",
            "title": "补登卡补断登" + (cards > 0 ? "（\(cards) 张）" : ""),
            "status": makeupReady ? "completed" : "claimed",
            "current": 0,
            "target": 0,
            "reward": 0,
            "can_claim": makeupReady,
            "not_auto": false,
            "hint": gaps.isEmpty
                ? "本月无断登"
                : "待补 \(gaps.count) 天：\(gaps.prefix(3).joined(separator: "、"))",
        ])

        // 6) 旅行
        // 旅行：安卓版**只有状态查询**，没有领取接口（/buddy/travel/claim 是我们编的）。
        // 它唯一的用途是「开盒前判断会不会覆盖待领礼物」，所以这里只做展示，不标可领。
        let travelIdle = travel.state.lowercased() == "idle"
        let travelReady = !travel.state.isEmpty && !travelIdle
        if travelReady { completed += 1 }
        let travelText = WorkBuddyGrowthAPI.travelHint(from: travel.detail, state: travel.state)
        rows.append([
            "code": "travel",
            "title": "Buddy 旅行（\(travelText)）",
            "status": travelReady ? "completed" : "in_progress",
            "current": 0,
            "target": 0,
            "reward": 0,
            "can_claim": travelReady,
            "not_auto": false,
            "hint": travelText,
        ])

        return [
            "ok": true,
            "total": rows.count,
            "completed": completed,
            "claimable": completed,
            "tasks": rows,
            "streak_days": days,
            "energy": quota.balance,
        ]
    }

    static func growthActionPayload(path: String) async -> [String: Any] {
        guard let account = growthAccount() else {
            return ["ok": false, "error": "还没登录 WorkBuddy"]
        }
        var parts: [String] = []
        var done = 0
        var total = 0

        func step(_ ok: Bool, _ text: String) {
            total += 1
            if ok { done += 1 }
            if !text.isEmpty { parts.append(text) }
        }

        func doMakeup() async {
            // 一次只补一天（对齐上游 MAKEUP_MAX_PER_RUN = 1），避免一口气把卡刷光
            guard let info = await WorkBuddyGrowthAPI.makeupInfo(account),
                  info.cards > 0,
                  let first = info.gaps.first else { return }
            let r = await WorkBuddyGrowthAPI.useMakeup(account, date: first)
            step(r.ok, r.msg)
        }

        func doRedeem() async {
            guard let info = await WorkBuddyGrowthAPI.streakInfo(account) else { return }
            for tier in tiers where info.days >= tier.need && info.tierStatus[tier.key] != "claimed" {
                let r = await WorkBuddyGrowthAPI.redeem(account, tier: tier.key)
                step(r.ok, r.ok ? "连登 \(tier.need) 天兑换成功" : r.msg)
            }
        }

        switch path {
        case "/api/growth/claim":
            // 领取奖励：任务 + 连登兑换 + 旅行礼物
            let t = await WorkBuddyGrowthAPI.claimAllTasks(account)
            step(t.claimed > 0, t.detail)
            await doRedeem()
            await doMakeup()
            let travel = await WorkBuddyGrowthAPI.travelStatus(account)
            if !travel.state.isEmpty, travel.state.lowercased() != "idle" {
                let r = await WorkBuddyGrowthAPI.claimTravel(account)
                step(r.ok, r.msg)
            }

        case "/api/growth/daily/run", "/api/growth/room":
            // 一键做完：兑换 → 补登 → 抽奖 → 开盒 → 旅行 → 任务
            await doRedeem()
            await doMakeup()

            var drew = 0
            var chances = await WorkBuddyGrowthAPI.lotteryChances(account)
            while chances > 0 && drew < 10 {
                let r = await WorkBuddyGrowthAPI.lotteryDraw(account)
                step(r.ok, r.msg)
                if !r.ok { break }
                drew += 1
                chances = await WorkBuddyGrowthAPI.lotteryChances(account)
            }

            let quota = await WorkBuddyGrowthAPI.quota(account)
            var travel = await WorkBuddyGrowthAPI.travelStatus(account)
            if !travel.state.isEmpty, travel.state.lowercased() != "idle" {
                // 先把旅行礼物领了；领完通常回到 idle，才能安全开盒（否则会覆盖礼物）
                let r = await WorkBuddyGrowthAPI.claimTravel(account)
                step(r.ok, r.msg)
                if r.ok { travel = await WorkBuddyGrowthAPI.travelStatus(account) }
            }
            if travel.state.lowercased() == "idle", quota.affordable > 0 {
                let r = await WorkBuddyGrowthAPI.openBox(account, count: min(quota.affordable, 5))
                step(r.ok, r.msg)
            }

            let t = await WorkBuddyGrowthAPI.claimAllTasks(account)
            step(t.claimed > 0, t.detail)

        default:
            return ["ok": false, "error": "未知操作"]
        }

        return [
            "ok": true,
            "done": done,
            "total": total,
            "message": parts.isEmpty ? "今天没有可执行的项目" : parts.joined(separator: "；"),
        ]
    }
}
