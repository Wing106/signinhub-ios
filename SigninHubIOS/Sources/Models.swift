import Foundation

/// 一个 WorkBuddy 账号。accessToken 属于敏感凭据，整份账号表用 Keychain 存盘。
struct WbAccount: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var name: String = ""
    var uid: String = ""
    var enterpriseId: String = ""
    var domain: String = ""
    /// true = 国际版（workbuddy.ai），国际版只有余额没有签到活动
    var global: Bool = false
    var accessToken: String = ""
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
    var status: String
    var message: String
    var gained: String
    var date: Date
}
