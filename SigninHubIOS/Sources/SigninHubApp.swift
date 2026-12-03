import SwiftUI

@main
struct SigninHubApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = AppStore.shared

    var body: some Scene {
        WindowGroup {
            ContentView(store: store)
                .onAppear {
                    Task { @MainActor in
                        await store.autoRunIfNeeded()
                        AppDelegate.scheduleRefresh()
                    }
                }
        }
    }
}
