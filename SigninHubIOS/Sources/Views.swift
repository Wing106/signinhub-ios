import SwiftUI

struct ContentView: View {
    @ObservedObject var store: AppStore

    var body: some View {
        TabView {
            NavigationView { AccountListView(store: store) }
                .navigationViewStyle(StackNavigationViewStyle())
                .tabItem { Label("签到", systemImage: "checkmark.seal.fill") }

            NavigationView { HistoryView(store: store) }
                .navigationViewStyle(StackNavigationViewStyle())
                .tabItem { Label("记录", systemImage: "list.bullet.rectangle") }

            NavigationView { AboutView(store: store) }
                .navigationViewStyle(StackNavigationViewStyle())
                .tabItem { Label("关于", systemImage: "info.circle") }
        }
    }
}

// MARK: - 账号列表

struct AccountListView: View {
    @ObservedObject var store: AppStore
    @State private var showingAdd = false
    @State private var busyAll = false

    var body: some View {
        List {
            if store.accounts.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("还没有账号").font(.headline)
                        Text("点右上角 + 添加。支持 WorkBuddy、华为码道、百度搭子；后两个填整串 Cookie。")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 6)
                }
            }

            ForEach(store.accounts) { account in
                AccountRow(store: store, account: account)
            }
            .onDelete { offsets in
                // 必须倒序删：正序删掉前面的元素后，后面的 index 会越界/错位
                for index in offsets.sorted(by: >) {
                    store.remove(id: store.accounts[index].id)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("签到")
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button(busyAll ? "签到中…" : "一键签到") {
                    guard !store.accounts.isEmpty, !busyAll else { return }
                    busyAll = true
                    Task { @MainActor in
                        await store.checkinAll()
                        busyAll = false
                    }
                }
                .disabled(store.accounts.isEmpty || busyAll)
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showingAdd = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showingAdd) {
            AddAccountView(store: store)
        }
        .onAppear {
            Task { @MainActor in
                await store.refreshBalances()
            }
        }
    }
}

struct AccountRow: View {
    @ObservedObject var store: AppStore
    let account: Account
    @State private var showingGrowth = false

    /// 多账号时，第二个号失败了要能一眼看出：结果文字里带这些词就标红
    static func looksFailed(_ text: String) -> Bool {
        ["失败", "错误", "拒绝", "异常", "过期", "未授权"].contains { text.contains($0) }
    }

    private var title: String { account.displayTitle }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.headline)
                Text(account.platform.title)
                    .font(.caption2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.15))
                    .cornerRadius(4)
                if account.platform == .workbuddy && account.global {
                    Text("国际版")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.15))
                        .cornerRadius(4)
                }
                Spacer()
                if store.running.contains(account.id) {
                    ProgressView()
                } else {
                    if account.platform == .workbuddy {
                        Button("成长") {
                            showingGrowth = true
                        }
                        .buttonStyle(.borderless)
                        .foregroundColor(.accentColor)
                        .padding(.trailing, 8)
                    }
                    Button("签到") {
                        Task { @MainActor in
                            await store.checkin(account)
                        }
                    }
                    .buttonStyle(.borderless)
                    .foregroundColor(.accentColor)
                }
            }

            HStack(spacing: 12) {
                if let value = store.balances[account.id] {
                    Text("余额 \(JSONHelp.fmt(value))")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                if let streak = store.streaks[account.id], streak > 0 {
                    Text("连续 \(streak) 天")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                if store.checkedInToday(account.id) {
                    Text("今日已签")
                        .font(.subheadline)
                        .foregroundColor(.green)
                }
            }

            if let message = store.messages[account.id], !message.isEmpty {
                Text(message)
                    .font(.footnote)
                    .foregroundColor(AccountRow.looksFailed(message) ? .red : .secondary)
            }
        }
        .padding(.vertical, 4)
        .sheet(isPresented: $showingGrowth) {
            GrowthView(account: account)
        }
    }
}

// MARK: - 添加账号

struct AddAccountView: View {
    @ObservedObject var store: AppStore
    var preset: Platform = .workbuddy
    /// 保存成功后回调（App 用它弹原生确认 + 刷新网页）
    var onSaved: ((Account) -> Void)?
    @Environment(\.dismiss) private var dismiss

    init(store: AppStore, preset: Platform = .workbuddy, onSaved: ((Account) -> Void)? = nil) {
        // @ObservedObject 必须走包装器初始化，直接 self.store = store 会报
        // "self used before all stored properties are initialized"
        _store = ObservedObject(wrappedValue: store)
        self.preset = preset
        self.onSaved = onSaved
        _platform = State(initialValue: preset)
    }

    @State private var platform: Platform = .workbuddy
    @State private var name = ""
    @State private var token = ""
    @State private var uid = ""
    @State private var enterpriseId = ""
    @State private var domain = ""
    @State private var global = false
    @State private var cookie = ""
    @State private var showingLogin = false

    private var trimmedToken: String {
        token.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedCookie: String {
        cookie.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool {
        platform == .workbuddy ? !trimmedToken.isEmpty : !trimmedCookie.isEmpty
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("平台")) {
                    Picker("平台", selection: $platform) {
                        ForEach(Platform.allCases) { p in
                            Text(p.title).tag(p)
                        }
                    }
                    .pickerStyle(.menu)
                    TextField("备注名（可空）", text: $name)
                }

                if platform == .workbuddy {
                    Section {
                        Button {
                            showingLogin = true
                        } label: {
                            HStack {
                                Image(systemName: "safari")
                                Text("网页登录 WorkBuddy（自动保存）")
                            }
                        }
                    }
                } else {
                    Section {
                        Button {
                            showingLogin = true
                        } label: {
                            HStack {
                                Image(systemName: "safari")
                                Text("网页登录\(platform.title)（自动读取 Cookie）")
                            }
                        }
                    }
                }

                if platform == .workbuddy {
                    Section(header: Text("账号")) {
                        TextField("UID（可空，建议填）", text: $uid)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                        Toggle("国际版（workbuddy.ai）", isOn: $global)
                    }

                    Section(header: Text("凭据")) {
                        TextField("accessToken", text: $token)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                    }

                    Section(header: Text("高级（一般留空）")) {
                        TextField("enterpriseId", text: $enterpriseId)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                        TextField("domain", text: $domain)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                    }
                } else {
                    Section(header: Text(platform.credentialFieldTitle)) {
                        TextEditor(text: $cookie)
                            .frame(minHeight: 110)
                            .font(.system(.footnote, design: .monospaced))
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                    }
                }

                Section {
                    Text(platform.credentialHint)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    Text("凭据只存本机 Keychain，不上传任何服务器。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("添加账号")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let account = Account(
                            platform: platform,
                            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                            uid: uid.trimmingCharacters(in: .whitespacesAndNewlines),
                            enterpriseId: enterpriseId.trimmingCharacters(in: .whitespacesAndNewlines),
                            domain: domain.trimmingCharacters(in: .whitespacesAndNewlines),
                            global: global,
                            accessToken: trimmedToken,
                            cookie: trimmedCookie
                        )
                        store.add(account)
                        onSaved?(account)
                        dismiss()
                    }
                    .disabled(!canSave)
                }
            }
            .sheet(isPresented: $showingLogin) {
                LoginView(
                    platform: platform,
                    global: global,
                    name: name.trimmingCharacters(in: .whitespacesAndNewlines)
                ) { account in
                    store.add(account)
                    onSaved?(account)
                    dismiss()
                }
            }
        }
    }
}

// MARK: - 记录

struct HistoryView: View {
    @ObservedObject var store: AppStore

    var body: some View {
        List(store.history) { record in
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(record.name).font(.subheadline).bold()
                        Text(record.platform)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    Text(record.message)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(statusText(record.status))
                        .font(.caption)
                        .foregroundColor(statusColor(record.status))
                    Text(timeText(record.date))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            .padding(.vertical, 2)
        }
        .listStyle(.plain)
        .navigationTitle("记录")
    }

    private func statusText(_ status: String) -> String {
        switch status {
        case "success": return "成功"
        case "already": return "已签"
        default: return "失败"
        }
    }

    private func statusColor(_ status: String) -> Color {
        switch status {
        case "success": return .green
        case "already": return .orange
        default: return .red
        }
    }

    private func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }
}

// MARK: - 成长中心（Buddy 旅行 / 盲盒）

struct GrowthView: View {
    let account: Account
    @Environment(\.dismiss) private var dismiss

    @State private var travelState = ""
    @State private var balance = -1
    @State private var cost = -1
    @State private var affordable = 0
    @State private var chances = -1
    @State private var streakDays = -1
    @State private var tasks: [WorkBuddyGrowthAPI.GrowthTask] = []
    @State private var message = "点「刷新」查一下现在的情况"
    @State private var busy = false
    @State private var loadingTasks = false

    private var travelLabel: String {
        switch travelState.lowercased() {
        case "": return "未知"
        case "idle": return "在家（可以开盒）"
        default: return travelState
        }
    }

    private var canOpen: Bool {
        travelState.lowercased() == "idle" && affordable > 0 && !busy
    }

    private var claimableCount: Int {
        tasks.filter { $0.claimable }.count
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("概览")) {
                    HStack {
                        Text("连登")
                        Spacer()
                        Text(streakDays >= 0 ? "\(streakDays) 天" : "—").foregroundColor(.secondary)
                    }
                    HStack {
                        Text("抽奖次数")
                        Spacer()
                        Text(chances >= 0 ? "\(chances)" : "—").foregroundColor(.secondary)
                    }
                    HStack {
                        Text("能量")
                        Spacer()
                        Text(balance >= 0 ? "\(balance)" : "—").foregroundColor(.secondary)
                    }
                }

                Section(header: Text("每日任务")) {
                    if loadingTasks {
                        HStack {
                            ProgressView()
                            Text("读取任务中…").font(.footnote).foregroundColor(.secondary)
                        }
                    } else if tasks.isEmpty {
                        Text("没读到任务列表（可能未开启成长中心）")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(tasks) { task in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(task.title).font(.subheadline)
                                    Spacer()
                                    Text(task.statusText)
                                        .font(.caption)
                                        .foregroundColor(task.claimed ? .secondary : (task.claimable ? .green : .secondary))
                                }
                                if task.rewardCredit > 0 || task.rewardEnergy > 0 {
                                    Text("奖励 " + [
                                        task.rewardCredit > 0 ? "\(task.rewardCredit) 积分" : "",
                                        task.rewardEnergy > 0 ? "\(task.rewardEnergy) 能量" : "",
                                    ].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    Button(busy ? "处理中…" : "一键领取（\(claimableCount) 个可领）") {
                        Task { @MainActor in await claimAll() }
                    }
                    .disabled(busy || claimableCount == 0)
                }

                Section(header: Text("抽奖")) {
                    Button(chances > 0 ? "抽一次（剩余 \(chances) 次）" : "抽一次（暂无次数）") {
                        Task { @MainActor in await draw() }
                    }
                    .disabled(busy || chances <= 0)
                    Text("次数靠连登兑换获得；抽中结果会显示在下方。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

                Section(header: Text("Buddy 旅行")) {
                    HStack {
                        Text("状态")
                        Spacer()
                        Text(travelLabel).foregroundColor(.secondary)
                    }

                    Button("领取旅行礼物") {
                        Task { @MainActor in await claimTravel() }
                    }
                    .disabled(busy)

                    Text("出发（派猫旅行）要在官方客户端里点：客户端里只有「查状态」和「领礼物」两个接口。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

                Section(header: Text("盲盒")) {
                    HStack {
                        Text("单次成本")
                        Spacer()
                        Text(cost >= 0 ? "\(cost)" : "—").foregroundColor(.secondary)
                    }
                    HStack {
                        Text("可开次数")
                        Spacer()
                        Text("\(max(affordable, 0))").foregroundColor(.secondary)
                    }

                    Button(busy ? "处理中…" : "开盒（最多 5 次）") {
                        Task { @MainActor in await openBox() }
                    }
                    .disabled(!canOpen)

                    if travelState.lowercased() != "idle" && !travelState.isEmpty {
                        Text("旅行没结束（或无待领礼物）时不要开盒，会覆盖礼物。")
                            .font(.footnote)
                            .foregroundColor(.orange)
                    }
                }

                Section {
                    Button("刷新全部状态") {
                        Task { @MainActor in await refresh() }
                    }
                    .disabled(busy)
                    Text(message)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("成长中心")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                Task { @MainActor in await refresh() }
            }
        }
    }

    private func refresh() async {
        busy = true
        loadingTasks = true
        let st = await WorkBuddyGrowthAPI.travelStatus(account)
        let q = await WorkBuddyGrowthAPI.quota(account)
        let list = await WorkBuddyGrowthAPI.tasks(account)
        let ch = await WorkBuddyGrowthAPI.lotteryChances(account)
        let days = await WorkBuddyGrowthAPI.streakDays(account)

        travelState = st.state
        balance = q.balance
        cost = q.cost
        affordable = q.affordable
        tasks = list
        chances = ch
        streakDays = days
        loadingTasks = false

        if st.state.isEmpty {
            message = "没读到旅行状态（\(JSONHelp.str(st.detail["err"], "接口没返回 state"))）"
        } else if st.state.lowercased() == "idle" {
            message = q.affordable > 0
                ? "猫在家，能量 \(q.balance)，可以开 \(q.affordable) 次盒"
                : "猫在家；能量 \(max(q.balance, 0))，不够开盒（每次 \(max(q.cost, 0))）"
        } else {
            message = "猫在外面（state=\(st.state)），回来后有礼物可以领"
        }
        busy = false
    }

    private func claimAll() async {
        busy = true
        let r = await WorkBuddyGrowthAPI.claimAllTasks(account)
        message = r.detail
        tasks = await WorkBuddyGrowthAPI.tasks(account)
        busy = false
    }

    private func draw() async {
        busy = true
        let r = await WorkBuddyGrowthAPI.lotteryDraw(account)
        message = r.msg
        chances = await WorkBuddyGrowthAPI.lotteryChances(account)
        busy = false
    }

    private func claimTravel() async {
        busy = true
        let r = await WorkBuddyGrowthAPI.claimTravel(account)
        message = r.msg
        if r.ok {
            let st = await WorkBuddyGrowthAPI.travelStatus(account)
            travelState = st.state
        }
        busy = false
    }

    private func openBox() async {
        busy = true
        let n = min(max(affordable, 1), 5)
        let r = await WorkBuddyGrowthAPI.openBox(account, count: n)
        message = r.msg
        let q = await WorkBuddyGrowthAPI.quota(account)
        balance = q.balance
        affordable = q.affordable
        busy = false
    }
}


// MARK: - 关于

struct AboutView: View {
    @ObservedObject var store: AppStore

    var body: some View {
        List {
            Section(header: Text("账号")) {
                NavigationLink("账号管理（签到 / 删除）") {
                    NativeAccountsView(store: store)
                }
            }

            Section(header: Text("这是什么")) {
                Text("签到工具（非官方 iOS 版）。目前支持 WorkBuddy、华为码道、百度搭子。")
                    .font(.footnote)
            }

            Section(header: Text("各平台要填什么")) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("· WorkBuddy：accessToken（+ 可选 uid / enterpriseId / domain）")
                    Text("· 华为码道：整串 Cookie，需含 devclouddevuibjJ_SESSION_ID 与 devclouddevuibjtcftk；会话静置 30~60 分钟失效")
                    Text("· 百度搭子：整串 Cookie，需含 BDUSS 与 bce-user-info")
                }
                .font(.footnote)
            }

            Section(header: Text("与安卓版的差异")) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("· 平台覆盖：WorkBuddy / 华为码道 / 百度搭子（其余平台未移植）")
                    Text("· iOS 不允许后台精确定时，自动签到只能在打开 App 或系统给机会时补签")
                    Text("· 没有应用内 OTA：更新请重新安装 ipa")
                }
                .font(.footnote)
            }

            Section(header: Text("开源声明")) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("签到逻辑移植自 Ayanguser/SigninHub（CC BY-NC-SA 4.0），原作者署名保留。")
                    Text("本移植遵循同一协议：非商用、署名、相同方式共享。")
                }
                .font(.footnote)
            }

            Section(header: Text("隐私")) {
                Text("签到请求由本机直连官方接口，凭据存 Keychain，不上传第三方。")
                    .font(.footnote)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("关于")
    }
}

// MARK: - 原生账号页（不依赖网页）

/// 网页界面出问题时，这里仍能看到账号、签到、删除。
struct NativeAccountsView: View {
    @ObservedObject var store: AppStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            List {
                if store.accounts.isEmpty {
                    Text("还没有账号。点右下角 ＋ 登录。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

                ForEach(store.accounts) { account in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            Text(account.platform.title)
                                .font(.subheadline).bold()
                            Text(account.displayTitle)
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                            if store.running.contains(account.id) {
                                ProgressView()
                            } else {
                                Button("签到") {
                                    Task { @MainActor in
                                        await store.checkin(account)
                                        NotificationCenter.default.post(name: .shbReloadWeb, object: nil)
                                    }
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        HStack(spacing: 10) {
                            if let value = store.balances[account.id] {
                                Text("余额 \(JSONHelp.fmt(value))")
                                    .font(.caption2).foregroundColor(.secondary)
                            }
                            if let message = store.messages[account.id], !message.isEmpty {
                                Text(message)
                                    .font(.caption2).foregroundColor(.secondary).lineLimit(2)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .onDelete { offsets in
                    for index in offsets.sorted(by: >) {
                        store.remove(id: store.accounts[index].id)
                    }
                }
            }
            .navigationTitle("账号 \(store.accounts.count) 个")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
