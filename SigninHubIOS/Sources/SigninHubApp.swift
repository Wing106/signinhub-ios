import SwiftUI

@main
struct SigninHubApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = AppStore.shared
    @StateObject private var shell = WebShell()
    @State private var showAddAccount = false

    var body: some Scene {
        WindowGroup {
            Group {
                if shell.failed {
                    nativeFallback
                } else {
                    WebShellContainer(shell: shell)
                }
            }
            .sheet(isPresented: $showAddAccount) {
                AddAccountView(store: store)
            }
            .onChange(of: shell.uiAction) { value in
                guard let value = value else { return }
                let action = value.split(separator: "|", maxSplits: 1).first.map(String.init) ?? value
                if action == "login" || action == "accounts" {
                    showAddAccount = true
                }
                shell.uiAction = nil
            }
            .onAppear {
                shell.startOnce()
                Task { @MainActor in
                    await store.autoRunIfNeeded()
                    AppDelegate.scheduleRefresh()
                }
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
