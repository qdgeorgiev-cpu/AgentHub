import SwiftUI

enum MainTab: Int, CaseIterable, Identifiable {
    case assistants = 0
    case compare = 1
    case nativeChat = 2
    case settings = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .assistants: return "助手"
        case .compare: return "分屏对比"
        case .nativeChat: return "API 对话"
        case .settings: return "设置"
        }
    }

    var symbol: String {
        switch self {
        case .assistants: return "sparkles.rectangle.stack.fill"
        case .compare: return "rectangle.split.2x1.fill"
        case .nativeChat: return "bubble.left.and.bubble.right.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

struct ContentView: View {
    @ObservedObject var webViewPool: WebViewPool
    @ObservedObject var hubVM: AssistantHubViewModel
    @ObservedObject var chatVM: NativeChatViewModel
    @ObservedObject var compareVM: CompareViewModel
    @ObservedObject var settingsVM: SettingsViewModel
    @ObservedObject var lockManager: AppLockManager

    @State private var selectedTab: MainTab = .assistants
    @State private var isImmersiveMode: Bool = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            VStack(spacing: 0) {
                ZStack {
                    AssistantsHubView(
                        hubVM: hubVM,
                        webViewPool: webViewPool,
                        isImmersiveMode: $isImmersiveMode
                    )
                    .opacity(selectedTab == .assistants ? 1 : 0)
                    .zIndex(selectedTab == .assistants ? 1 : 0)
                    .allowsHitTesting(selectedTab == .assistants)

                    CompareWorkspaceView(
                        hubVM: hubVM,
                        chatVM: chatVM,
                        compareVM: compareVM,
                        webViewPool: webViewPool,
                        isImmersiveMode: $isImmersiveMode
                    )
                    .opacity(selectedTab == .compare ? 1 : 0)
                    .zIndex(selectedTab == .compare ? 1 : 0)
                    .allowsHitTesting(selectedTab == .compare)

                    NativeChatView(
                        chatVM: chatVM,
                        isImmersiveMode: $isImmersiveMode
                    )
                    .opacity(selectedTab == .nativeChat ? 1 : 0)
                    .zIndex(selectedTab == .nativeChat ? 1 : 0)
                    .allowsHitTesting(selectedTab == .nativeChat)

                    SettingsView(
                        hubVM: hubVM,
                        chatVM: chatVM,
                        compareVM: compareVM,
                        settingsVM: settingsVM,
                        lockManager: lockManager
                    )
                    .opacity(selectedTab == .settings ? 1 : 0)
                    .zIndex(selectedTab == .settings ? 1 : 0)
                    .allowsHitTesting(selectedTab == .settings)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !isImmersiveMode {
                    minimalBottomBar
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }

            if isImmersiveMode {
                Button {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        isImmersiveMode = false
                    }
                    HapticFeedback.light()
                } label: {
                    Label("退出沉浸", systemImage: "arrow.down.right.and.arrow.up.left")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            Capsule()
                                .fill(Color.black.opacity(0.68))
                        )
                        .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
                }
                .padding(.trailing, 14)
                .padding(.bottom, 16)
                .transition(.scale.combined(with: .opacity))
            }

            if lockManager.isLocked || lockManager.isPrivacyBlurred {
                AppLockOverlayView(lockManager: lockManager)
                    .zIndex(100)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: isImmersiveMode)
    }

    private var minimalBottomBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 0) {
                ForEach(MainTab.allCases) { tab in
                    let isSelected = selectedTab == tab
                    Button {
                        selectedTab = tab
                        HapticFeedback.light()
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: tab.symbol)
                                .font(.system(size: 18, weight: isSelected ? .semibold : .regular))
                            Text(tab.title)
                                .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                        }
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                        .padding(.bottom, 6)
                    }
                    .buttonStyle(.plain)
                }
            }
            .background(.bar)
            .onTapGesture(count: 2) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isImmersiveMode = true
                }
                HapticFeedback.light()
            }
            .gesture(
                DragGesture(minimumDistance: 24)
                    .onEnded { value in
                        if value.translation.height > 28 {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isImmersiveMode = true
                            }
                            HapticFeedback.light()
                        }
                    }
            )
        }
    }
}
