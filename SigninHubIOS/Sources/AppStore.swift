import Foundation
import SwiftUI

/// 全局状态。刻意不加 @MainActor：所有异步回来的状态更新都显式 MainActor.run，
/// 这样 AppDelegate 的后台任务也能安全调用，不会被隔离检查卡住编译。
final class AppStore: ObservableObject, @unchecked Sendable {

    static let shared = AppStore()

    @Published private(set) var accounts: [Account] = []
    @Published private(set) var history: [HistoryRecord] = []
    @Published private(set) var running: Set<String> = []
    @Published private(set) var messages: [String: String] = [:]
    @Published private(set) var balances: [String: Double] = [:]
    @Published private(set) var streaks: [String: Int] = [:]
    @Published private(set) var lastRunAt: Date?

    private let accountsKey = "accounts.v1"
    private let historyKey = "history.v1"
    private let lastRunKey = "lastRunAt.v1"

    private init() {
        load()
    }

    // MARK: - 持久化

    func load() {
        if let data = KeychainStore.get(accountsKey),
           let list = try? JSONDecoder().decode([Account].self, from: data) {
            accounts = AppStore.dedupe(list)
            if accounts.count != list.count { saveAccounts() }
        }
        if let data = UserDefaults.standard.data(forKey: historyKey),
           let list = try? JSONDecoder().decode([HistoryRecord].self, from: data) {
            history = list
        }
        lastRunAt = UserDefaults.standard.object(forKey: lastRunKey) as? Date
    }

    /// 历史包袱清理：早期版本每次登录都 append，会留下同一账号的多条记录
    static func dedupe(_ list: [Account]) -> [Account] {
        var out: [Account] = []
        for account in list {
            let dup = out.firstIndex { existing in
                guard existing.platform == account.platform, existing.global == account.global else { return false }
                if !account.uid.isEmpty, existing.uid == account.uid { return true }
                if !account.accessToken.isEmpty, existing.accessToken == account.accessToken { return true }
                if !account.cookie.isEmpty, existing.cookie == account.cookie { return true }
                return false
            }
            if let idx = dup {
                var merged = account
                merged.id = out[idx].id
                out[idx] = merged
            } else {
                out.append(account)
            }
        }
        return out
    }

    private func saveAccounts() {
        if let data = try? JSONEncoder().encode(accounts) {
            KeychainStore.set(data, for: accountsKey)
        }
    }

    private func saveHistory() {
        if let data = try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(data, forKey: historyKey)
        }
    }

    private func markRun() {
        let now = Date()
        UserDefaults.standard.set(now, forKey: lastRunKey)
        lastRunAt = now
    }

    // MARK: - 账号增删改

    func add(_ account: Account) {
        // 同一个账号反复登录只保留一条：否则会堆出一堆重复卡片
        // 判重口径与安卓一致 —— 优先 uid，其次 token / cookie
        let dup = accounts.firstIndex { existing in
            guard existing.platform == account.platform, existing.global == account.global else { return false }
            if !account.uid.isEmpty, existing.uid == account.uid { return true }
            if !account.accessToken.isEmpty, existing.accessToken == account.accessToken { return true }
            if !account.cookie.isEmpty, existing.cookie == account.cookie { return true }
            return false
        }
        if let idx = dup {
            var merged = account
            merged.id = accounts[idx].id
            accounts[idx] = merged
        } else {
            accounts.append(account)
        }
        saveAccounts()
        // 登录后立刻补一次昵称/手机号（不阻塞保存）
        Task { await self.refreshNicknames() }
    }

    /// 补昵称/手机号：插件 OAuth 只给 uid，`/v2/accounts` 才有 nickname / phoneNumber。
    /// 登录后与每次启动各跑一次，拿到就写进账号表（界面显示「尾号 1234」）。
    func refreshNicknames() async {
        for account in accounts where account.platform == .workbuddy && account.nickname.isEmpty {
            guard let info = await WorkBuddyAPI.fetchProfile(account) else { continue }
            let nick = info.nickname.isEmpty ? info.phone : info.nickname
            if nick.isEmpty { continue }
            await MainActor.run {
                if let idx = self.accounts.firstIndex(where: { $0.id == account.id }) {
                    self.accounts[idx].nickname = nick
                    self.saveAccounts()
                }
            }
        }
    }

    /// 供网页侧（LocalAPI）回写余额用
    func setBalance(_ id: String, _ value: Double) {
        balances[id] = value
    }

    func update(_ account: Account) {
        guard let idx = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        accounts[idx] = account
        saveAccounts()
    }

    func remove(id: String) {
        accounts.removeAll { $0.id == id }
        balances[id] = nil
        messages[id] = nil
        streaks[id] = nil
        saveAccounts()
    }

    // MARK: - 签到

    func checkin(_ account: Account) async {
        let alreadyRunning = await MainActor.run { () -> Bool in
            if running.contains(account.id) { return true }
            running.insert(account.id)
            messages[account.id] = "签到中…"
            return false
        }
        if alreadyRunning { return }

        var acc = account
        var outcome = await PlatformAPI.checkin(acc)

        // 凭据被拒且手里有续期票据 → 换一次 token 重试（对齐安卓 AuthHelpers.runCheckin）
        if acc.platform == .workbuddy,
           outcome.status == "fail",
           outcome.message.contains("凭据被拒绝"),
           !acc.refreshToken.isEmpty,
           let fresh = await WorkBuddyAPI.refreshAccessToken(acc.refreshToken, global: acc.global) {
            acc.accessToken = fresh.accessToken
            acc.refreshToken = fresh.refreshToken
            await MainActor.run { self.update(acc) }
            outcome = await PlatformAPI.checkin(acc)
        }

        // 华为会话 30~60 分钟就失效：失败且判定为登录态问题时，静默重登一次再试
        if acc.platform == .huawei,
           outcome.status == "fail",
           (outcome.message.contains("登录态") || outcome.message.contains("会话")
            || outcome.message.contains("HTTP 401") || outcome.message.contains("HTTP 403")) {
            if let renewed = await HuaweiRenew.renew(cookie: acc.cookie), !renewed.isEmpty {
                acc.cookie = renewed
                await MainActor.run { self.update(acc) }
                outcome = await PlatformAPI.checkin(acc)
                outcome.message += outcome.status == "fail"
                    ? "（已自动续期会话但仍失败，建议在 App 内重新网页登录）"
                    : "（已自动续期会话）"
            } else if !outcome.message.contains("网页登录") {
                // 续不上多半是手动粘贴的 Cookie：auth 域长期凭据不在本机，救不回来
                outcome.message += "；静默续期未成功，请在 App 内重新网页登录一次"
            }
        }

        let displayName = account.displayTitle

        await MainActor.run {
            running.remove(account.id)
            messages[account.id] = outcome.message
            if outcome.held >= 0 { balances[account.id] = outcome.held }
            if outcome.streak > 0 { streaks[account.id] = outcome.streak }

            let record = HistoryRecord(
                accountId: account.id,
                name: displayName,
                platform: account.platform.title,
                status: outcome.status,
                message: outcome.message,
                gained: outcome.gained,
                date: Date()
            )
            history.insert(record, at: 0)
            if history.count > 300 { history = Array(history.prefix(300)) }
            saveHistory()
            markRun()
        }
    }

    func checkinAll() async {
        let list = accounts.filter { PlatformAPI.hasCredential($0) }
        for account in list {
            if Task.isCancelled { return }
            await checkin(account)
        }
    }

    func refreshBalances() async {
        for account in accounts {
            if Task.isCancelled { return }
            let value = await PlatformAPI.balance(account)
            if value >= 0 {
                await MainActor.run { balances[account.id] = value }
            }
        }
    }

    // MARK: - 判断

    func checkedInToday(_ id: String) -> Bool {
        let cal = Calendar.current
        return history.contains {
            $0.accountId == id
                && ($0.status == "success" || $0.status == "already")
                && cal.isDateInToday($0.date)
        }
    }

    /// 打开 App / 后台刷新时调用：只补今天还没签的账号。
    func autoRunIfNeeded() async {
        let pending = accounts.filter { !checkedInToday($0.id) }
        guard !pending.isEmpty else {
            await refreshBalances()
            return
        }
        for account in pending {
            if Task.isCancelled { return }
            await checkin(account)
        }
        await refreshBalances()
    }
}
