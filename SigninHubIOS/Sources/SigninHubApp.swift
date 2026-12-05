import SwiftUI

@main
struct SigninHubApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = AppStore.shared
    @StateObject private var shell = WebShell()
    @State private var showAddAccount = false
    @State private var pendingPlatform: Platform = .workbuddy
    @Environment(\.scenePhase) private var scenePhase
    @State private var savedNotice: String?
    @State private var showNativeAccounts = false
    enum UIMode: String, CaseIterable {
        case webFull = "原版界面"
        case webLite = "简版界面"
        case native = "原生界面"
    }
    @State private var uiMode: UIMode = .webFull

    var body: some Scene {
        WindowGroup {
            Group {
                if uiMode != .native && !shell.failed {
                    ZStack(alignment: .bottomTrailing) {
                        WebShellContainer(shell: shell)

                        // 保底入口：网页那边要是没渲染出登录按钮（配置页接口异常等），
                        // 这个原生悬浮按钮始终能进登录页。
                        Button {
                            pendingPlatform = .workbuddy
                            showAddAccount = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(width: 46, height: 46)
                                .background(Color.accentColor)
                                .clipShape(Circle())
                                .shadow(color: .black.opacity(0.25), radius: 6, x: 0, y: 3)
                        }
                        .padding(.trailing, 18)
                        .padding(.bottom, 92)
                        .contextMenu {
                            ForEach(UIMode.allCases, id: \.self) { mode in
                                Button(mode.rawValue) {
                                    uiMode = mode
                                    if mode != .native {
                                        shell.load(page: mode == .webLite ? "index-lite.html" : "index.html")
                                    }
                                }
                            }
                        }

                        // 原生角标：账号数与版本，跟网页无关。
                        // 这里显示 0 就是真没存进去；显示 1 而网页没卡片，才是渲染问题。
                        Button { showNativeAccounts = true } label: {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(store.accounts.isEmpty ? Color.orange : Color.green)
                                    .frame(width: 7, height: 7)
                                Text("账号 \(store.accounts.count) · \(AppVersion.current)")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(.ultraThinMaterial, in: Capsule())
                        }
                        .padding(.leading, 16)
                        .padding(.bottom, 100)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    }
                } else {
                    nativeRoot
                }
            }
            .sheet(isPresented: $showAddAccount, onDismiss: {
                // 登录/添加完回来，让网页重新拉一次数据，否则要等它 25 秒轮询才刷出卡片
                shell.reloadWeb()
            }) {
                AddAccountView(store: store, preset: pendingPlatform) { account in
                    let cred: String
                    if !account.accessToken.isEmpty {
                        cred = "token \(account.accessToken.count) 字符"
                    } else if !account.cookie.isEmpty {
                        cred = "Cookie \(account.cookie.count) 字符"
                    } else {
                        cred = "⚠️ 凭据为空"
                    }
                    let text = "已保存 \(account.platform.title)：\(cred)\n当前账号共 \(store.accounts.count) 个"
                    shell.reloadWeb()
                    // 弹窗要等 sheet 关闭动画结束再出，否则会被系统直接吞掉
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                        savedNotice = text
                    }
                }
            }
            .sheet(isPresented: $showNativeAccounts) {
                NativeAccountsView(store: store)
            }
            .alert("保存结果", isPresented: Binding(
                get: { savedNotice != nil },
                set: { if !$0 { savedNotice = nil } }
            )) {
                Button("好") { savedNotice = nil }
            } message: {
                Text(savedNotice ?? "")
            }
            .onChange(of: shell.uiAction) { value in
                guard let value = value else { return }
                let parts = value.split(separator: "|", maxSplits: 1).map(String.init)
                let action = parts.first ?? value
                let arg = parts.count > 1 ? parts[1] : ""
                if action == "login" || action == "accounts" {
                    pendingPlatform = SigninHubApp.platform(from: arg)
                    showAddAccount = true
                }
                shell.uiAction = nil
            }
            .onReceive(NotificationCenter.default.publisher(for: .shbReloadWeb)) { _ in
                shell.reloadWeb()
            }
            .onChange(of: scenePhase) { phase in
                guard phase == .active else { return }
                // 从 Safari 登录回来：查一次未完成的授权，成功就直接入库
                Task { @MainActor in
                    if let account = await WorkBuddyOAuth.resumePending() {
                        store.add(account)
                        savedNotice = "已保存 \(account.platform.title)：token \(account.accessToken.count) 字符\n当前账号共 \(store.accounts.count) 个"
                        shell.reloadWeb()
                    }
                }
            }
            .onAppear {
                shell.startOnce()
                Task { @MainActor in
                    await store.autoRunIfNeeded()
                    await store.refreshBalances()
                    await store.refreshNicknames()
                    AppDelegate.scheduleRefresh()
                }
            }
        }
    }

    /// 网页传过来的是 provider key（workbuddy / huawei / qianfan）
    static func platform(from key: String) -> Platform {
        switch key.lowercased() {
        case "huawei": return .huawei
        case "qianfan", "dumate", "baidu": return .dumate
        default: return .workbuddy
        }
    }

    /// 默认界面：原生（已验证可用；网页壳在「关于」里可切换）
    private var nativeRoot: some View {
        ZStack(alignment: .bottomLeading) {
            ContentView(store: store)

            Button { showNativeAccounts = true } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(store.accounts.isEmpty ? Color.orange : Color.green)
                        .frame(width: 7, height: 7)
                    Text("账号 \(store.accounts.count) · \(AppVersion.current)")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(.ultraThinMaterial, in: Capsule())
            }
            .padding(.leading, 16)
            .padding(.bottom, 100)
        }
        .overlay(alignment: .topTrailing) {
            Menu {
                ForEach(UIMode.allCases, id: \.self) { mode in
                    Button {
                        uiMode = mode
                        if mode != .native {
                            shell.load(page: mode == .webLite ? "index-lite.html" : "index.html")
                        }
                    } label: {
                        if uiMode == mode { Label(mode.rawValue, systemImage: "checkmark") }
                        else { Text(mode.rawValue) }
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 20))
                    .foregroundColor(.secondary)
                    .padding(12)
            }
        }
    }

    /// 网页资源出问题时的兜底：至少还能添加账号、手动签到
    private var nativeFallback: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundColor(.orange)
                Text("网页界面加载失败，已切到原生界面")
                    .font(.footnote)
                Spacer()
                Button("重试") { shell.reload() }
                    .font(.footnote)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.orange.opacity(0.12))

            ContentView(store: store)
        }
    }
}
