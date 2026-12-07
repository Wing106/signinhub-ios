import Foundation

/// 按平台分发签到 / 余额。新增平台只改这里和 Models 的枚举。
enum PlatformAPI {

    static func checkin(_ account: Account) async -> CheckinOutcome {
        switch account.platform {
        case .workbuddy:
            return await WorkBuddyAPI.checkin(account)
        case .huawei:
            return await HuaweiAPI.checkin(account)
        case .dumate:
            return await DumateAPI.checkin(account)
        }
    }

    /// 独立查余额。只有 WorkBuddy 有单独的口径，其余平台在签到结果里带回来。
    static func balance(_ account: Account) async -> Double {
        switch account.platform {
        case .workbuddy:
            return await WorkBuddyAPI.balance(account)
        case .huawei:
            return await HuaweiAPI.heldCredits(account.cookie)
        case .dumate:
            return await DumateAPI.balance(account)
        }
    }

    /// 账号是否有填凭据（用于「一键签到」跳过空壳账号）
    static func hasCredential(_ account: Account) -> Bool {
        switch account.platform {
        case .workbuddy:
            return !account.accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .huawei, .dumate:
            return !account.cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}
