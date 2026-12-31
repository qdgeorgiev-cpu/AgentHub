import SwiftUI

struct ContentView: View {
    @ObservedObject var webViewPool: WebViewPool
    @ObservedObject var hubVM: AssistantHubViewModel
    @ObservedObject var chatVM: NativeChatViewModel
    @ObservedObject var compareVM: CompareViewModel
    @ObservedObject var settingsVM: SettingsViewModel
    @ObservedObject var lockManager: AppLockManager

    @State private var selection: WorkspaceSelection = .compare
    @State private var hasInitializedSelection: Bool = false

    /// 宽屏（横屏 / iPad）默认常驻微信电脑风宽侧栏；iPhone 竖屏默认常驻精简 AI 头像+名称栏
    @State private var isCompactExpandedDrawerOpen: Bool = false
    @State private var isWideSidebarHidden: Bool = false
    @State private var isImmersiveMode: Bool = false

    @State private var isAddingWebAssistant: Bool = false
    @State private var isAddingAPIProfile: Bool = false
    @State private var isShowingManageAssistants: Bool = false
    @State private var editingWebAssistant: AIAssistant?
    @State private var editingAPIProfile: APIProfile?

    var body: some View {
        GeometryReader { geo in
            let isWideScreen = geo.size.width >= 600
            let showSidebarToggleInRightPane = isImmersiveMode || (isWideScreen && isWideSidebarHidden)

            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    if !isImmersiveMode {
                        if isWideScreen {
                            if !isWideSidebarHidden {
                                sidebarView(isExpanded: true, isWideScreen: true)
                                    .frame(width: 238)
                                    .transition(.move(edge: .leading))
                            }
                        } else {
                            // iPhone 竖屏常驻微信式精简左侧 AI 栏（头像 + AI 名字 + 多开绿点）
                            sidebarView(isExpanded: false, isWideScreen: false)
                                .frame(width: 72)
                                .transition(.move(edge: .leading))
                        }
                    }

                    // 右侧主聊天/工作区：全部打开的 AI 常驻内存、零刷新秒切
                    rightWorkspace(showSidebarButton: showSidebarToggleInRightPane, isWideScreen: isWideScreen)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                // iPhone 竖屏展开微信电脑完整侧栏抽屉
                if !isWideScreen && !isImmersiveMode && isCompactExpandedDrawerOpen {
                    Color.black.opacity(0.32)
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(.easeInOut(duration: 0.22)) {
                                isCompactExpandedDrawerOpen = false
                            }
                        }
                        .zIndex(30)

                    sidebarView(isExpanded: true, isWideScreen: false)
                        .frame(width: min(260, geo.size.width * 0.72))
                        .shadow(color: .black.opacity(0.22), radius: 14, x: 4)
                        .transition(.move(edge: .leading))
                        .zIndex(31)
                }

                // 沉浸全屏恢复悬浮按钮
                if isImmersiveMode {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Button {
                                withAnimation(.easeInOut(duration: 0.22)) {
                                    isImmersiveMode = false
                                }
                                HapticFeedback.light()
                            } label: {
                                Label("显示左侧 AI 栏", systemImage: "sidebar.left")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(
                                        Capsule()
                                            .fill(Color.black.opacity(0.72))
                                    )
                                    .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
                            }
                            .padding(.trailing, 14)
                            .padding(.bottom, 16)
                        }
                    }
                    .zIndex(40)
                }

                if lockManager.isLocked || lockManager.isPrivacyBlurred {
                    AppLockOverlayView(lockManager: lockManager)
                        .zIndex(100)
                }
            }
            .animation(.easeInOut(duration: 0.22), value: isCompactExpandedDrawerOpen)
            .animation(.easeInOut(duration: 0.22), value: isWideSidebarHidden)
            .animation(.easeInOut(duration: 0.22), value: isImmersiveMode)
        }
        .onAppear {
            if !hasInitializedSelection {
                hasInitializedSelection = true
                if let first = hubVM.selectedAssistant ?? hubVM.assistants.first {
                    selection = .webAssistant(first.id)
                } else if let firstProfile = chatVM.profiles.first {
                    chatVM.openProfileChat(id: firstProfile.id)
                    selection = .apiProfile(firstProfile.id)
                }
            }
        }
        .sheet(isPresented: $isAddingWebAssistant) {
            AssistantEditorSheet(
                assistant: AIAssistant(name: ""),
                isNew: true,
                onSave: { created in
                    hubVM.addAssistant(created)
                    selection = .webAssistant(created.id)
                },
                onDelete: nil,
                onClearCache: nil
            )
        }
        .sheet(item: $editingWebAssistant) { assistant in
            AssistantEditorSheet(
                assistant: assistant,
                isNew: false,
                onSave: { updated in
                    hubVM.updateAssistant(updated)
                },
                onDelete: {
                    hubVM.deleteAssistant(id: assistant.id)
                    if selection == .webAssistant(assistant.id), let next = hubVM.assistants.first {
                        selection = .webAssistant(next.id)
                    }
                },
                onClearCache: {
                    Task { await hubVM.clearCache(for: assistant) }
                }
            )
        }
        .sheet(isPresented: $isAddingAPIProfile) {
            APIProfileEditorSheet(
                chatVM: chatVM,
                profile: APIProfile(name: "", provider: .openAICompatible),
                isNew: true
            )
        }
        .sheet(item: $editingAPIProfile) { profile in
            APIProfileEditorSheet(chatVM: chatVM, profile: profile, isNew: false)
        }
        .sheet(isPresented: $isShowingManageAssistants) {
            AssistantManageSheet(hubVM: hubVM)
        }
    }

    // MARK: - Sidebar Builder

    private func sidebarView(isExpanded: Bool, isWideScreen: Bool) -> some View {
        WeChatSidebarView(
            hubVM: hubVM,
            chatVM: chatVM,
            webViewPool: webViewPool,
            selection: $selection,
            isExpanded: isExpanded,
            isWideScreen: isWideScreen,
            onToggleExpand: {
                withAnimation(.easeInOut(duration: 0.22)) {
                    isCompactExpandedDrawerOpen.toggle()
                }
            },
            onCollapseToHidden: {
                withAnimation(.easeInOut(duration: 0.22)) {
                    isWideSidebarHidden = true
                }
            },
            onAddWebAssistant: {
                isAddingWebAssistant = true
            },
            onAddAPIProfile: {
                isAddingAPIProfile = true
            },
            onManageAssistants: {
                isShowingManageAssistants = true
            },
            onEditWebAssistant: { assistant in
                editingWebAssistant = assistant
            },
            onEditAPIProfile: { profile in
                editingAPIProfile = profile
            }
        )
    }

    // MARK: - Right Workspace (Keep-Alive ZStack)

    private func rightWorkspace(showSidebarButton: Bool, isWideScreen: Bool) -> some View {
        let isShowingWeb: Bool = {
            if case .webAssistant = selection { return true }
            return false
        }()
        let isShowingAPI: Bool = {
            if case .apiProfile = selection { return true }
            return false
        }()

        let restoreSidebar: () -> Void = {
            withAnimation(.easeInOut(duration: 0.22)) {
                if isImmersiveMode {
                    isImmersiveMode = false
                }
                if isWideScreen {
                    isWideSidebarHidden = false
                } else {
                    isCompactExpandedDrawerOpen = true
                }
            }
        }

        return ZStack {
            AssistantsHubView(
                hubVM: hubVM,
                webViewPool: webViewPool,
                isImmersiveMode: $isImmersiveMode,
                showSidebarButton: showSidebarButton,
                onToggleSidebar: restoreSidebar,
                onSelectNewAssistant: { created in
                    selection = .webAssistant(created.id)
                }
            )
            .opacity(isShowingWeb ? 1 : 0)
            .zIndex(isShowingWeb ? 1 : 0)
            .allowsHitTesting(isShowingWeb)

            NativeChatView(
                chatVM: chatVM,
                isImmersiveMode: $isImmersiveMode,
                showSidebarButton: showSidebarButton,
                onToggleSidebar: restoreSidebar
            )
            .opacity(isShowingAPI ? 1 : 0)
            .zIndex(isShowingAPI ? 1 : 0)
            .allowsHitTesting(isShowingAPI)

            CompareWorkspaceView(
                hubVM: hubVM,
                chatVM: chatVM,
                compareVM: compareVM,
                webViewPool: webViewPool,
                isImmersiveMode: $isImmersiveMode,
                showSidebarButton: showSidebarButton,
                onToggleSidebar: restoreSidebar
            )
            .opacity(selection == .compare ? 1 : 0)
            .zIndex(selection == .compare ? 1 : 0)
            .allowsHitTesting(selection == .compare)

            SettingsView(
                hubVM: hubVM,
                chatVM: chatVM,
                compareVM: compareVM,
                settingsVM: settingsVM,
                lockManager: lockManager,
                showSidebarButton: showSidebarButton,
                onToggleSidebar: restoreSidebar
            )
            .opacity(selection == .settings ? 1 : 0)
            .zIndex(selection == .settings ? 1 : 0)
            .allowsHitTesting(selection == .settings)
        }
    }
}
