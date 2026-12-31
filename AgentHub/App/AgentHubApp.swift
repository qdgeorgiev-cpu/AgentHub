import SwiftUI

@main
struct AgentHubApp: App {
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var webViewPool: WebViewPool
    @StateObject private var hubVM: AssistantHubViewModel
    @StateObject private var chatVM: NativeChatViewModel
    @StateObject private var compareVM: CompareViewModel
    @StateObject private var settingsVM: SettingsViewModel
    @StateObject private var lockManager: AppLockManager

    init() {
        let pool = WebViewPool()
        _webViewPool = StateObject(wrappedValue: pool)
        _hubVM = StateObject(wrappedValue: AssistantHubViewModel(webViewPool: pool))
        _chatVM = StateObject(wrappedValue: NativeChatViewModel())
        _compareVM = StateObject(wrappedValue: CompareViewModel())
        _settingsVM = StateObject(wrappedValue: SettingsViewModel())
        _lockManager = StateObject(wrappedValue: AppLockManager())
    }

    var body: some Scene {
        WindowGroup {
            ContentView(
                webViewPool: webViewPool,
                hubVM: hubVM,
                chatVM: chatVM,
                compareVM: compareVM,
                settingsVM: settingsVM,
                lockManager: lockManager
            )
            .onChange(of: scenePhase) { newPhase in
                lockManager.handleScenePhaseChange(
                    isActive: newPhase == .active,
                    isBackground: newPhase == .background
                )
            }
            .task {
                NetworkWarmup.preconnect(assistants: hubVM.assistants, profiles: chatVM.profiles)
                await webViewPool.preloadSpeedRules()
                if lockManager.isAppLockEnabled && lockManager.isLocked {
                    await lockManager.authenticate()
                }
                await webViewPool.prewarmTopAssistants(
                    hubVM.assistants,
                    excluding: hubVM.selectedAssistantID
                )
            }
        }
    }
}
