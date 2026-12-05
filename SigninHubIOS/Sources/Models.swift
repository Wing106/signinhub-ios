import Foundation

/// 支持的平台。新增平台时在这里加一个 case，界面和分发会自动跟上。
enum Platform: String, Codable, CaseIterable, Identifiable {
    case workbuddy
    case huawei
    case dumate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .workbuddy: return "WorkBuddy"
        case .huawei: return "华为码道"
        case .dumate: return "百度搭子"
        }
    }

    /// 添加账号时给用户的提示
    var credentialHint: String {
        switch self {
        case .workbuddy:
            return "填 accessToken（必填），uid 建议填。国际版账号只有余额、没有签到活动。"
        case .huawei:
            return "填整串 Cookie，必须含 devclouddevuibjJ_SESSION_ID 与 devclouddevuibjtcftk。会话静置 30~60 分钟会失效，失效后重新抓一次。"
        case .dumate:
            return "填整串 Cookie，必须含 BDUSS 与 bce-user-info 两项，缺一个就是游客态。"
        }
    }

    /// 凭据字段名（界面上显示）
    var credentialFieldTitle: String {
        switch self {
        case .workbuddy: return "accessToken"
        case .huawei, .dumate: return "Cookie"
        }
    }
}

/// 一个账号。凭据字段按平台取用，未用到的留空。
struct Account: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var platform: Platform = .workbuddy
    var name: String = ""

    // WorkBuddy
    var uid: String = ""
    var enterpriseId: String = ""
    var domain: String = ""
    var global: Bool = false
    var accessToken: String = ""
    /// WorkBuddy 的续期凭据（插件 OAuth 登录时一起下发）
    var refreshToken: String = ""
    /// 昵称/手机号（来自 /v2/accounts，登录后补一次；没有就是空）
    var nickname: String = ""

    // 华为码道 / 百度搭子：整串 Cookie
    var cookie: String = ""

    /// 兼容老版本存档：缺字段时给默认值，不让整个账号表解码失败。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
        platform = (try? c.decodeIfPresent(Platform.self, forKey: .platform)) ?? .workbuddy
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        uid = (try? c.decodeIfPresent(String.self, forKey: .uid)) ?? ""
        enterpriseId = (try? c.decodeIfPresent(String.self, forKey: .enterpriseId)) ?? ""
        domain = (try? c.decodeIfPresent(String.self, forKey: .domain)) ?? ""
        global = (try? c.decodeIfPresent(Bool.self, forKey: .global)) ?? false
        accessToken = (try? c.decodeIfPresent(String.self, forKey: .accessToken)) ?? ""
        refreshToken = (try? c.decodeIfPresent(String.self, forKey: .refreshToken)) ?? ""
        nickname = (try? c.decodeIfPresent(String.self, forKey: .nickname)) ?? ""
        cookie = (try? c.decodeIfPresent(String.self, forKey: .cookie)) ?? ""
    }

    init(platform: Platform = .workbuddy,
         name: String = "",
         uid: String = "",
         enterpriseId: String = "",
         domain: String = "",
         global: Bool = false,
         accessToken: String = "",
         refreshToken: String = "",
         nickname: String = "",
         cookie: String = "") {
        self.platform = platform
        self.name = name
        self.uid = uid
        self.enterpriseId = enterpriseId
        self.domain = domain
        self.global = global
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.nickname = nickname
        self.cookie = cookie
    }
}

struct CheckinOutcome {
    /// success / already / fail
    var status: String = "fail"
    var message: String = ""
    var gained: String = ""
    /// 当前持有积分；-1 表示没查到
    var held: Double = -1
    var streak: Int = 0
}

struct HistoryRecord: Identifiable, Codable {
    var id: String = UUID().uuidString
    var accountId: String
    var name: String
    var platform: String
    var status: String
    var message: String
    var gained: String
    var date: Date
}

/// JSON 取值 helper（对齐 Kotlin 的 optXxx 语义：类型不对就退回默认值）
enum JSONHelp {
    static func int(_ v: Any?, _ fallback: Int = 0) -> Int {
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String, let i = Int(s) { return i }
        return fallback
    }

    static func dbl(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }

    static func bool(_ v: Any?, _ fallback: Bool = false) -> Bool {
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.boolValue }
        if let s = v as? String {
            let t = s.trimmingCharacters(in: .whitespaces).lowercased()
            if t == "true" || t == "1" { return true }
            if t == "false" || t == "0" { return false }
        }
        return fallback
    }

    static func str(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    static func str(_ v: Any?, _ fallback: String) -> String {
        let s = str(v)
        return s.isEmpty ? fallback : s
    }

    static func dict(_ v: Any?) -> [String: Any]? {
        v as? [String: Any]
    }

    static func arr(_ v: Any?) -> [[String: Any]] {
        (v as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
    }

    static func fmt(_ v: Double) -> String {
        if v == v.rounded() { return String(Int(v)) }
        return String(format: "%.2f", v)
    }
}

/// App 版本号。每次改动功能就往上加，同时会显示在「设置 → 使用说明」底部，
/// 用来核对手机上装的是不是最新包。
extension Account {
    /// 界面上显示的名字。OAuth 拿不到昵称时 name 会是一串编号，
    /// 这种就直接显示「尾号 1234」，比一长串数字可读。
    var displayTitle: String {
        let nick = nickname.trimmingCharacters(in: .whitespaces)
        if !nick.isEmpty { return nick }          // 昵称/手机号（/v2/accounts 来的）
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("尾号") { return trimmed }          // 已经是掩码，别再包一层
        if !trimmed.isEmpty,
           trimmed != uid,
           !Account.looksLikeId(trimmed),
           trimmed.count <= 14 { return trimmed }
        if !uid.isEmpty { return "尾号 " + String(uid.suffix(4)) }
        return trimmed.isEmpty ? platform.title : String(trimmed.prefix(14))
    }

    /// 纯数字 / uuid / 长哈希 / 带前缀的账号串 —— 一律当编号处理
    static func looksLikeId(_ text: String) -> Bool {
        let digits = text.filter { $0.isNumber }.count
        if text.count >= 10, digits >= text.count / 2 { return true }   // 数字占比过半
        if text.contains("-"), text.count >= 16 { return true }         // uuid
        if text.count >= 20 { return true }                             // 超长哈希
        if text.hasPrefix("u_") || text.hasPrefix("uid") { return true }
        return false
    }
}

extension Notification.Name {
    /// 原生侧签完/改完账号后，通知外壳刷新网页
    static let shbReloadWeb = Notification.Name("shb.reloadWeb")
}

enum AppVersion {
    static let current = "v2.7"
}
