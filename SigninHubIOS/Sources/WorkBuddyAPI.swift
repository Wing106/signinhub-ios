import Foundation

/// WorkBuddy 签到与余额查询。
///
/// 逻辑移植自 Ayanguser/SigninHub 的 `LocalCheckin.workbuddy` / `WbAssets.balance`（CC BY-NC-SA 4.0）。
/// 关键口径（照抄原实现，勿改）：
///  - 余额不能用 `total_credits`（那是活动累计发放），必须走 get-user-resource，
///    逐个资源包取 min(CapacityRemainPrecise, CycleCapacityRemainPrecise) 求和。
///  - `code != 0` 或没有 `data`、`active=false`，都收敛成「无活动」而不是失败。
enum WorkBuddyAPI {

    static let cnBilling = "https://www.codebuddy.cn"
    static let cnWeb = "https://www.workbuddy.cn"
    static let aiBilling = "https://www.workbuddy.ai"

    /// 签到用的 UA（对齐官方 CLI）
    static let checkinUA = "CLI/2.63.2 CodeBuddy/2.63.2"
    /// 余额接口用的是浏览器 UA
    static let assetUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/152.0.0.0 Safari/537.36"

    // MARK: - 基础

    static func base(_ a: Account) -> String {
        if a.global { return aiBilling }
        let d = a.domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if d == "workbuddy.cn" || d == "www.workbuddy.cn" { return cnWeb }
        return cnBilling
    }

    static func headers(_ a: Account, ua: String) -> [String: String] {
        let root = base(a)
        var h: [String: String] = [
            "Accept": "application/json, text/plain, */*",
            "Content-Type": "application/json",
            "X-Requested-With": "XMLHttpRequest",
            "Origin": root,
            "Referer": root + "/",
            "User-Agent": ua,
            "Authorization": "Bearer " + a.accessToken,
        ]
        if !a.uid.isEmpty { h["X-User-Id"] = a.uid }
        if !a.enterpriseId.isEmpty {
            h["X-Enterprise-Id"] = a.enterpriseId
            h["X-Tenant-Id"] = a.enterpriseId
        }
        if !a.domain.isEmpty { h["X-Domain"] = a.domain }
        return h
    }

    @discardableResult
    static func post(_ urlString: String, headers: [String: String], body: String = "{}") async -> (Int, [String: Any]) {
        guard let url = URL(string: urlString) else { return (-1, [:]) }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = body.data(using: .utf8)
        req.timeoutInterval = 30
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            return (code, obj)
        } catch {
            return (-1, ["err": error.localizedDescription])
        }
    }

    // MARK: - JSON 取值（兼容 Kotlin 的 optXxx 语义）

    static func intValue(_ v: Any?, _ fallback: Int = 0) -> Int {
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String, let i = Int(s) { return i }
        if let d = v as? Double { return Int(d) }
        return fallback
    }

    static func doubleValue(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }

    static func boolValue(_ v: Any?, _ fallback: Bool = false) -> Bool {
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.boolValue }
        if let s = v as? String {
            let t = s.trimmingCharacters(in: .whitespaces).lowercased()
            if t == "true" || t == "1" { return true }
            if t == "false" || t == "0" { return false }
        }
        return fallback
    }

    static func text(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    static func fmt(_ v: Double) -> String {
        if v == v.rounded() { return String(Int(v)) }
        return String(format: "%.2f", v)
    }

    // MARK: - 余额

    /// 当前持有可用积分；查询失败返回 -1（调用方保持原值，绝不臆测成 0）。
    static func balance(_ a: Account) async -> Double {
        let (code, obj) = await post(base(a) + "/v2/billing/meter/get-user-resource",
                                     headers: headers(a, ua: assetUA))
        guard code == 200 else { return -1 }
        if let c = obj["code"] as? NSNumber, c.intValue != 0 { return -1 }

        guard
            let data = obj["data"] as? [String: Any],
            let resp = data["Response"] as? [String: Any],
            let inner = resp["Data"] as? [String: Any],
            let accounts = inner["Accounts"] as? [[String: Any]]
        else { return 0 }

        var total = 0.0
        for acc in accounts {
            let rem = doubleValue(acc["CapacityRemainPrecise"]) ?? 0
            let cycSize = doubleValue(acc["CycleCapacitySizePrecise"]) ?? 0
            let cyc = doubleValue(acc["CycleCapacityRemainPrecise"])
            let avail: Double
            if let cyc = cyc, cycSize > 0 { avail = min(rem, cyc) } else { avail = rem }
            total += avail
        }
        return (total * 100).rounded() / 100
    }

    // MARK: - 资产明细（汇总 / 赠送包到期）

    /// 计费接口有两条路径：`/billing/meter/...` 与 `/v2/billing/meter/...`，
    /// 不同接口认的不一样（赠送包只认不带 /v2 的，带 /v2 会 404）。这里按顺序试。
    static func assetPost(_ path: String, _ a: Account, body: String = "{}") async -> (Int, [String: Any]) {
        var last: (Int, [String: Any]) = (-1, [:])
        for p in [path, "/v2" + path] {
            let r = await post(base(a) + p, headers: headers(a, ua: assetUA), body: body)
            last = r
            if r.0 == 200 { return r }
        }
        return last
    }

    struct BalanceDetail {
        var remaining: Double = 0
        var used: Double = 0
        var codes: [String] = []
    }

    /// 余额 + 资源包代码（代码是查「赠送包到期」的入参）
    static func balanceDetail(_ a: Account) async -> BalanceDetail? {
        let (code, obj) = await assetPost("/billing/meter/get-user-resource", a)
        guard code == 200 else { return nil }
        if let c = obj["code"] as? NSNumber, c.intValue != 0 { return nil }
        guard let data = JSONHelp.dict(obj["data"]),
              let resp = JSONHelp.dict(data["Response"]),
              let inner = JSONHelp.dict(resp["Data"]) else { return nil }
        let accounts = JSONHelp.arr(inner["Accounts"])

        var detail = BalanceDetail()
        for acc in accounts {
            let rem = doubleValue(acc["CapacityRemainPrecise"]) ?? 0
            let cycSize = doubleValue(acc["CycleCapacitySizePrecise"]) ?? 0
            let cyc = doubleValue(acc["CycleCapacityRemainPrecise"])
            let avail: Double
            if let cyc = cyc, cycSize > 0 { avail = min(rem, cyc) } else { avail = rem }
            detail.remaining += avail
            detail.used += doubleValue(acc["CapacityUsedPrecise"]) ?? 0
            let pc = text(acc["PackageCode"])
            if !pc.isEmpty && !detail.codes.contains(pc) { detail.codes.append(pc) }
        }
        detail.remaining = (detail.remaining * 100).rounded() / 100
        detail.used = (detail.used * 100).rounded() / 100
        return detail
    }

    /// 积分汇总：套餐名 + 分组（套餐基础 / 赠送 / 购买 / 平台奖励）
    static func summary(_ a: Account) async -> (plan: String, total: Double, groups: [[String: Any]])? {
        let (code, obj) = await assetPost("/billing/meter/get-user-resource-summary", a)
        guard code == 200 else { return nil }
        if let c = obj["code"] as? NSNumber, c.intValue != 0 { return nil }
        let d = JSONHelp.dict(obj["data"]) ?? [:]
        var groups: [[String: Any]] = []
        for g in JSONHelp.arr(d["CreditGroups"]) {
            groups.append([
                "kind": JSONHelp.str(g["Kind"]),
                "name": JSONHelp.str(g["Name"]),
                "remain": round2(doubleValue(g["CycleRemainCapacity"]) ?? 0),
                "used": round2(doubleValue(g["CycleUsedCapacity"]) ?? 0),
                "capacity": round2(doubleValue(g["CycleTotalCapacity"]) ?? 0),
                "count": JSONHelp.int(g["TotalCount"], 0),
            ])
        }
        return (JSONHelp.str(d["SubscriptionPackageName"]),
                round2(doubleValue(d["TotalCredits"]) ?? 0),
                groups)
    }

    /// 赠送包按到期日汇总，用于「7 天内过期 N 积分」提醒。
    static func expiring(_ a: Account, codes: [String]) async -> [String: Any]? {
        let list = Array(Set(codes.filter { !$0.isEmpty })).sorted()
        if list.isEmpty { return nil }

        var rows: [[String: Any]] = []
        var page = 1
        while page <= 10 {
            guard JSONSerialization.isValidJSONObject(["PackageCodes": list, "PageNumber": page, "PageSize": 200]),
                  let bodyData = try? JSONSerialization.data(withJSONObject: ["PackageCodes": list, "PageNumber": page, "PageSize": 200]),
                  let body = String(data: bodyData, encoding: .utf8) else { return nil }
            let (code, obj) = await assetPost("/billing/meter/get-user-resource-free-packages", a, body: body)
            guard code == 200 else { return nil }
            if let c = obj["code"] as? NSNumber, c.intValue != 0 { return nil }
            let data = JSONHelp.dict(obj["data"]) ?? [:]
            let pages = JSONHelp.arr(data["Accounts"])
            rows.append(contentsOf: pages)
            let total = JSONHelp.int(data["TotalCount"], 0)
            if pages.isEmpty || (total > 0 && rows.count >= total) { break }
            page += 1
        }

        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(identifier: "Asia/Shanghai")
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let dayFmt = DateFormatter()
        dayFmt.locale = Locale(identifier: "en_US_POSIX")
        dayFmt.timeZone = TimeZone(identifier: "Asia/Shanghai")
        dayFmt.dateFormat = "yyyy-MM-dd"

        let now = Date()
        var buckets: [String: Double] = [:]
        for row in rows {
            let remRaw = row["CycleCapacityRemainPrecise"] ?? row["CapacityRemainPrecise"]
            guard let rem = doubleValue(remRaw), rem > 0 else { continue }
            let ts = text(row["CycleEndTime"]).trimmingCharacters(in: .whitespaces)
            if ts.isEmpty { continue }
            guard let end = fmt.date(from: ts), end > now else { continue }
            buckets[dayFmt.string(from: end), default: 0] += rem
        }
        if buckets.isEmpty { return nil }

        let sortedDays = buckets.keys.sorted()
        guard let firstDay = sortedDays.first else { return nil }
        let cal = Calendar(identifier: .gregorian)
        let today = cal.startOfDay(for: now)

        func within(_ days: Int) -> Double {
            var sum = 0.0
            for (day, value) in buckets {
                guard let d = dayFmt.date(from: day) else { continue }
                let diff = cal.dateComponents([.day], from: today, to: cal.startOfDay(for: d)).day ?? 9999
                if diff <= days { sum += value }
            }
            return round2(sum)
        }

        var arr: [[String: Any]] = []
        for day in sortedDays {
            arr.append(["date": day, "amount": round2(buckets[day] ?? 0)])
        }
        // next.date 用 MM-dd（网页直接展示）
        let nextDate = String(firstDay.suffix(5))
        return [
            "next": ["amount": round2(buckets[firstDay] ?? 0), "date": nextDate],
            "d7": within(7),
            "d30": within(30),
            "buckets": arr,
        ]
    }

    static func round2(_ v: Double) -> Double { (v * 100).rounded() / 100 }

    // MARK: - 账号资料（昵称 / 手机号）

    /// `GET /v2/accounts` → data.data.accounts[]，里面带 nickname / phoneNumber。
    /// 插件 OAuth 只给 uid，手机号只能从这里拿。
    static func fetchProfile(_ a: Account) async -> (nickname: String, phone: String)? {
        let url = base(a) + "/v2/accounts"
        var req = URLRequest(url: URL(string: url)!)
        req.httpMethod = "GET"
        req.timeoutInterval = 20
        req.setValue("Bearer " + a.accessToken, forHTTPHeaderField: "Authorization")
        req.setValue("WorkBuddy/5.5.6 WorkBuddy/5.5.6 CLI/2.137.1", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if !a.domain.isEmpty {
            req.setValue(a.domain, forHTTPHeaderField: "X-Domain")
        }
        if !a.uid.isEmpty { req.setValue(a.uid, forHTTPHeaderField: "X-User-Id") }

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            let outer = JSONHelp.dict(raw["data"]) ?? [:]
            let inner = JSONHelp.dict(outer["data"]) ?? outer
            let list = JSONHelp.arr(inner["accounts"])
            if list.isEmpty { return nil }

            // 优先匹配 uid，其次取第一条
            let hit = list.first { JSONHelp.str($0["uid"]) == a.uid } ?? list[0]
            var nick = JSONHelp.str(hit["nickname"])
            if nick.isEmpty { nick = JSONHelp.str(hit["nickName"]) }
            var phone = JSONHelp.str(hit["phoneNumber"])
            if phone.isEmpty { phone = JSONHelp.str(hit["phone_number"]) }
            if phone.isEmpty { phone = JSONHelp.str(hit["maskedPhone"]) }
            if phone.isEmpty { phone = JSONHelp.str(hit["phone"]) }
            if nick.isEmpty && phone.isEmpty { return nil }
            return (nick, phone)
        } catch {
            return nil
        }
    }

    // MARK: - 续期

    /// 用 refreshToken 换新的 accessToken（移植自 `AuthHelpers.refresh`）。
    ///
    /// 注意头组：`X-Refresh-Token` 传续期票据，`X-Auth-Refresh-Source: workbuddy` 少一个都会被拒。
    /// 国内版的 host 是 copilot.tencent.com（不是 codebuddy.cn），Origin/Referer 才用 codebuddy.cn。
    static func refreshAccessToken(_ refreshToken: String, global: Bool) async -> (accessToken: String, refreshToken: String)? {
        let token = refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty { return nil }
        let base = global ? "https://www.workbuddy.ai" : "https://copilot.tencent.com"
        let ref = global ? "https://www.workbuddy.ai" : "https://www.codebuddy.cn"
        guard let url = URL(string: base + "/v2/plugin/auth/token/refresh") else { return nil }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.httpBody = "{}".data(using: .utf8)
        let headers: [String: String] = [
            "Accept": "application/json",
            "Content-Type": "application/json",
            "X-Requested-With": "XMLHttpRequest",
            "Origin": ref,
            "Referer": ref + "/",
            "User-Agent": "CLI/2.63.2 CodeBuddy/2.63.2",
            "X-Refresh-Token": token,
            "X-Auth-Refresh-Source": "workbuddy",
        ]
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            guard let raw = try? JSONSerialization.jsonObject(with: data),
                  let env = raw as? [String: Any] else { return nil }
            // 兼容两种信封：{code:0,data:{...}} 或直接 {...}
            if env["code"] != nil && JSONHelp.int(env["code"], 0) != 0 { return nil }
            let d = JSONHelp.dict(env["data"]) ?? env
            var at = JSONHelp.str(d["accessToken"])
            if at.isEmpty { at = JSONHelp.str(d["access_token"]) }
            if at.isEmpty { return nil }
            var rt = JSONHelp.str(d["refreshToken"])
            if rt.isEmpty { rt = JSONHelp.str(d["refresh_token"]) }
            if rt.isEmpty { rt = token }
            return (at, rt)
        } catch {
            return nil
        }
    }

    // MARK: - 签到

    static func noActivityText(_ global: Bool) -> String {
        global ? "国际版账号没有签到活动（只能读余额）" : "该账号当前没有可领取的签到活动"
    }

    static func checkin(_ a: Account) async -> CheckinOutcome {
        var out = CheckinOutcome()
        let token = a.accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty {
            out.status = "fail"
            out.message = "缺少 accessToken：请重新添加账号"
            return out
        }

        let root = base(a)
        let h = headers(a, ua: checkinUA)

        let (stCode, st) = await post(root + "/v2/billing/meter/checkin-activity-status", headers: h)
        if stCode == 401 || stCode == 403 {
            out.status = "fail"
            out.message = "凭据被拒绝（HTTP \(stCode)），token 可能过期"
            out.held = await balance(a)
            return out
        }

        let code = intValue(st["code"], -1)
        let data = st["data"] as? [String: Any]

        // 官方客户端对「code != 0 或没有 data」直接当作没有活动
        if code != 0 || data == nil {
            let held = await balance(a)
            let raw = text(st["msg"])
            let why = raw.isEmpty ? "上游未返回签到活动" : String(raw.prefix(80))
            out.status = "already"
            out.message = noActivityText(a.global) + " · " + why + (held >= 0 ? " · 当前积分 \(fmt(held))" : "")
            out.held = held
            return out
        }

        guard let d = data else { return out }

        if !boolValue(d["active"], true) {
            let held = await balance(a)
            out.status = "already"
            out.message = noActivityText(a.global) + " · 活动未开启或已结束" + (held >= 0 ? " · 当前积分 \(fmt(held))" : "")
            out.held = held
            return out
        }

        let checked = boolValue(d["today_checked_in"], false)
        var streak = intValue(d["streak_days"], 0)
        let credit = intValue(d["today_credit"], intValue(d["daily_credit"], 0))
        var held = await balance(a)

        if checked {
            out.status = "already"
            out.message = "今日已签到"
                + (streak > 0 ? " · 连续 \(streak) 天" : "")
                + (credit > 0 ? " · 今日 \(credit) 积分" : "")
            out.gained = credit > 0 ? "+\(credit)" : ""
            out.held = held
            out.streak = streak
            return out
        }

        let (cCode, cl) = await post(root + "/v2/billing/meter/daily-checkin", headers: h)
        if cCode == 401 || cCode == 403 {
            out.status = "fail"
            out.message = "领取时凭据被拒绝（HTTP \(cCode)）"
            out.held = held
            out.streak = streak
            return out
        }

        let c2 = intValue(cl["code"], -1)
        if c2 != 0 {
            // 10001 = 风控/网关层拒绝，桌面端靠 X-Device-Token 才能过，这里只能如实说明
            let heldNo = await balance(a)
            let raw = text(cl["msg"])
            let why = raw.isEmpty ? "上游拒绝（code=\(c2)）" : String(raw.prefix(80))
            out.status = "already"
            out.message = noActivityText(a.global) + " · " + why + (heldNo >= 0 ? " · 当前积分 \(fmt(heldNo))" : "")
            out.held = heldNo
            out.streak = streak
            return out
        }

        let cd = cl["data"] as? [String: Any] ?? [:]
        let gained = intValue(cd["today_credit"], intValue(cd["daily_credit"], credit))
        let streakAfter = intValue(cd["streak_days"], streak)
        let after = await balance(a)
        if after >= 0 { held = after }

        out.status = "success"
        out.message = "签到成功"
            + (gained > 0 ? " · +\(gained) 积分" : "")
            + (streakAfter > 0 ? " · 连续 \(streakAfter) 天" : "")
        out.gained = gained > 0 ? "+\(gained)" : ""
        out.held = held
        out.streak = streakAfter
        streak = streakAfter
        return out
    }
}
