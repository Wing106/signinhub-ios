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
            return json(["ok": true, "local": true, "appVersion": "ios-0.2", "versionCode": 2])

        case ("GET", "/api/status"):
            return json(await statusPayload())

        case ("GET", "/api/config"):
            return json(["ok": true, "config": configPayload()])

        case ("POST", "/api/config"):
            return json(["ok": true])

        case ("POST", "/api/checkin/all"):
            return json(await checkinAllPayload())

        case ("POST", let x) where x.hasPrefix("/api/checkin/"):
            let k = String(x.dropFirst("/api/checkin/".count))
            return json(await checkinOnePayload(platformKey: k))

        case ("POST", let x) where x.hasPrefix("/api/test/"):
            let k = String(x.dropFirst("/api/test/".count))
            return json(await checkinOnePayload(platformKey: k))

        case ("GET", "/api/logs"):
            return json(logsPayload())

        case ("GET", "/api/stats"):
            return json(statsPayload())

        case ("GET", "/api/heat"):
            return json(heatPayload())

        case ("GET", "/api/auto_status"):
            return json(["ok": true, "enabled": false, "times": [], "mode": "ios-bg",
                         "message": "iOS 不允许后台精确定时，打开 App 时自动补签"])

        case ("POST", "/api/reset_creds"):
            return json(["ok": true])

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
        if !a.name.isEmpty { return a.name }
        let accts = AppStore.shared.accounts.filter { $0.platform == a.platform }
        if let idx = accts.firstIndex(where: { $0.id == a.id }) { return "账号 \(idx + 1)" }
        return a.platform.title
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
                    "total_points": balance as Any? ?? NSNull(),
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
                "issues": ready ? [String]() : ["未登录：点右上角 + 添加账号"],
                "status": main?["status"] ?? "idle",
                "message": message,
                "points": main?["points"] ?? "",
                "time": "",
                "total_points": (main?["total_points"] as Any?) ?? NSNull(),
                "used_points": NSNull() as Any,
                "accounts": acctRows,
            ])
        }

        return [
            "ok": true,
            "day": today(),
            "providers": providers,
            "stats": ["total": 0, "success": 0, "already": 0, "fail": 0],
            "week": [],
            "streak": 0,
            "local_mode": true,
            "crypto_ok": true,
            "creds_lost": false,
            "scheduler": ["enabled": false, "times": [], "jitter_min": 0, "timezone_offset_hours": 8],
            "assets": [],
            "notify": ["enabled": false, "kind": "", "configured": false],
        ]
    }

    static func configPayload() -> [String: Any] {
        var platforms: [String: Any] = [:]
        for p in Platform.allCases {
            platforms[key(p)] = ["enabled": true, "logged_in": AppStore.shared.accounts.contains { $0.platform == p && PlatformAPI.hasCredential($0) }]
        }
        return [
            "server": "",
            "platforms": platforms,
            "scheduler": ["enabled": false, "time": "", "jitter": 0],
            "notify": ["enabled": false, "kind": ""],
        ]
    }

    // MARK: - 签到

    static func checkinAllPayload() async -> [String: Any] {
        let list = AppStore.shared.accounts.filter { PlatformAPI.hasCredential($0) }
        if list.isEmpty {
            return ["ok": true, "trigger": "local", "skipped": true, "done": false,
                    "message": "没有可签到的账号", "results": [:], "summary": "没有可签到的账号"]
        }
        for account in list {
            await AppStore.shared.checkin(account)
        }
        return ["ok": true, "trigger": "local", "skipped": false, "done": true,
                "message": "已完成", "results": resultsPayload(), "summary": summaryText()]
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

    static func statsPayload() -> [String: Any] {
        let history = AppStore.shared.history
        let cal = Calendar.current
        let todayRows = history.filter { cal.isDateInToday($0.date) }
        let success = todayRows.filter { $0.status == "success" }.count
        let already = todayRows.filter { $0.status == "already" }.count
        let fail = todayRows.filter { $0.status == "fail" }.count
        return ["ok": true,
                "today": ["total": todayRows.count, "success": success, "already": already, "fail": fail],
                "week": [], "month": [], "streak": 0]
    }

    static func heatPayload() -> [String: Any] {
        var cells: [[String: Any]] = []
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        var byDay: [String: Int] = [:]
        for r in AppStore.shared.history where r.status == "success" || r.status == "already" {
            byDay[f.string(from: r.date), default: 0] += 1
        }
        for (date, score) in byDay.sorted(by: { $0.key < $1.key }) {
            cells.append(["date": date, "score": score])
        }
        return ["ok": true, "cells": cells, "today": ["date": today(), "score": byDay[today()] ?? 0]]
    }

    static func wbAccountsPayload() -> [String: Any] {
        var rows: [[String: Any]] = []
        var first = true
        for a in AppStore.shared.accounts where a.platform == .workbuddy {
            rows.append([
                "id": a.id,
                "name": displayName(a),
                "uid": a.uid,
                "variant": a.global ? "ai" : "cn",
                "current": first,
            ])
            first = false
        }
        return ["ok": true, "list": rows]
    }

    static func assetsPayload(needRefresh: Bool) async -> [String: Any] {
        let accounts = AppStore.shared.accounts.filter { $0.platform == .workbuddy }
        guard let main = accounts.first else {
            return ["ok": false, "error": "还没有 WorkBuddy 账号"]
        }
        var remaining = AppStore.shared.balances[main.id] ?? -1
        if needRefresh || remaining < 0 {
            let value = await WorkBuddyAPI.balance(main)
            if value >= 0 {
                remaining = value
                await MainActor.run { AppStore.shared.setBalance(main.id, value) }
            }
        }
        guard remaining >= 0 else {
            return ["ok": false, "error": "查询余额失败，稍后重试"]
        }
        return [
            "ok": true,
            "remaining": remaining,
            "used_total": NSNull() as Any,
            "official_total": remaining,
            "plan_name": "",
            "groups": [],
            "expiring": NSNull() as Any,
        ]
    }

    // MARK: - 成长中心

    static func growthAccount() -> Account? {
        AppStore.shared.accounts.first { $0.platform == .workbuddy && PlatformAPI.hasCredential($0) }
    }

    static func growthPayload() async -> [String: Any] {
        guard let account = growthAccount() else {
            return ["ok": false, "error": "还没登录 WorkBuddy：点卡片上的「登录」"]
        }
        let list = await WorkBuddyGrowthAPI.tasks(account)
        if list.isEmpty {
            return ["ok": false, "error": "没读到任务列表（成长中心可能未开启，或 token 过期）"]
        }
        var rows: [[String: Any]] = []
        var completed = 0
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
        return ["ok": true, "total": list.count, "completed": completed,
                "claimable": completed, "tasks": rows]
    }

    static func growthActionPayload(path: String) async -> [String: Any] {
        guard let account = growthAccount() else {
            return ["ok": false, "error": "还没登录 WorkBuddy"]
        }
        if path == "/api/growth/claim" || path == "/api/growth/room" || path == "/api/growth/daily/run" {
            let r = await WorkBuddyGrowthAPI.claimAllTasks(account)
            return ["ok": r.claimed > 0, "message": r.detail, "claimed": r.claimed]
        }
        return ["ok": false, "error": "未知操作"]
    }
}
