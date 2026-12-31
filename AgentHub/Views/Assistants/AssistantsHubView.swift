import SwiftUI

struct AssistantsHubView: View {
    @ObservedObject var hubVM: AssistantHubViewModel
    @ObservedObject var webViewPool: WebViewPool
    @Binding var isImmersiveMode: Bool
    var showSidebarButton: Bool = false
    var onToggleSidebar: (() -> Void)? = nil
    var onSelectNewAssistant: ((AIAssistant) -> Void)? = nil

    @State private var editingAssistant: AIAssistant?
    @State private var inspectingAssistant: AIAssistant?
    @State private var isAddingAssistant: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            if !isImmersiveMode {
                if let current = hubVM.selectedAssistant {
                    chatHeaderBar(for: current)
                }
            }

            ZStack(alignment: .top) {
                contentArea

                if let toast = hubVM.toastMessage {
                    ToastBannerView(message: toast)
                        .padding(.top, 10)
                        .zIndex(50)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: hubVM.toastMessage)
        }
        .sheet(item: $inspectingAssistant) { item in
            AppInspectorSheet(
                assistant: item,
                hubVM: hubVM,
                webViewPool: webViewPool,
                isImmersiveMode: $isImmersiveMode,
                onOpenFullEditor: {
                    editingAssistant = item
                }
            )
        }
        .sheet(item: $editingAssistant) { item in
            AssistantEditorSheet(
                assistant: item,
                isNew: false,
                onSave: { updated in
                    hubVM.updateAssistant(updated)
                },
                onDelete: {
                    hubVM.deleteAssistant(id: item.id)
                },
                onClearCache: {
                    Task {
                        await hubVM.clearCache(for: item)
                    }
                }
            )
        }
        .sheet(isPresented: $isAddingAssistant) {
            AssistantEditorSheet(
                assistant: AIAssistant(name: ""),
                isNew: true,
                onSave: { created in
                    hubVM.addAssistant(created)
                    onSelectNewAssistant?(created)
                },
                onDelete: nil,
                onClearCache: nil
            )
        }
        .sheet(item: $webViewPool.activePopup) { popupItem in
            OAuthPopupSheet(item: popupItem) {
                webViewPool.dismissPopup()
            }
        }
    }

    // MARK: - WeChat Style Right Chat Header Bar

    private func chatHeaderBar(for assistant: AIAssistant) -> some View {
        let state = webViewPool.state(for: assistant.id, scope: .hub)
        let isWebReady = assistant.mode == .web && !assistant.needsSetup

        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                if showSidebarButton, let onToggleSidebar {
                    Button {
                        onToggleSidebar()
                    } label: {
                        Image(systemName: "sidebar.left")
                            .font(.subheadline.weight(.semibold))
                    }
                }

                // 极简微信风聊天顶栏（隐藏浏览器网址感，只显示 AI 名称与在线状态/额度备注）
                HStack(spacing: 7) {
                    Circle()
                        .fill(Color(hex: assistant.accentHex))
                        .frame(width: 9, height: 9)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(assistant.name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)

                        if !assistant.quotaMemo.isEmpty {
                            Text(assistant.quotaMemo)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else if assistant.mode == .web && !assistant.needsSetup {
                            Text(state.isLoading ? "正在连接..." : "在线")
                                .font(.caption2)
                                .foregroundStyle(state.isLoading ? Color.secondary : Color.green)
                                .lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isWebReady {
                    Button {
                        inspectingAssistant = assistant
                        HapticFeedback.light()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "speedometer")
                            Text("额度/设置")
                        }
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                        .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }

                Menu {
                    if isWebReady {
                        if state.canGoBack {
                            Button {
                                webViewPool.goBack(assistantID: assistant.id, scope: .hub)
                            } label: {
                                Label("返回上一页", systemImage: "chevron.left")
                            }
                        }

                        if state.canGoForward {
                            Button {
                                webViewPool.goForward(assistantID: assistant.id, scope: .hub)
                            } label: {
                                Label("前进下一页", systemImage: "chevron.right")
                            }
                        }

                        Button {
                            webViewPool.reload(assistant: assistant, scope: .hub)
                        } label: {
                            Label("刷新当前对话", systemImage: "arrow.clockwise")
                        }

                        Button {
                            webViewPool.loadHome(assistant: assistant, scope: .hub)
                        } label: {
                            Label("回到入口首页", systemImage: "house")
                        }

                        Divider()

                        Button {
                            let clone = hubVM.duplicateAssistant(assistant)
                            onSelectNewAssistant?(clone)
                        } label: {
                            Label("复制多开一个新窗口", systemImage: "plus.square.on.square")
                        }

                        Button {
                            hubVM.toggleUserAgent(for: assistant)
                        } label: {
                            Label(
                                assistant.userAgentMode == .mobileSafari ? "切换桌面版 UA" : "切换移动版 UA",
                                systemImage: assistant.userAgentMode == .mobileSafari ? "desktopcomputer" : "iphone"
                            )
                        }

                        Button {
                            hubVM.openInExternalSafari(for: assistant)
                        } label: {
                            Label("在 Safari 中打开", systemImage: "safari")
                        }

                        Divider()

                        Button {
                            hubVM.releaseBackgroundTabs()
                        } label: {
                            Label("释放后台多开内存（在线 \(webViewPool.loadedHubAssistantIDs.count) 个）", systemImage: "memorychip")
                        }
                    }

                    Button {
                        editingAssistant = assistant
                    } label: {
                        Label("编辑当前助手设置", systemImage: "gearshape")
                    }

                    if assistant.mode == .web {
                        Button(role: .destructive) {
                            Task { await hubVM.clearCache(for: assistant) }
                        } label: {
                            Label("清除当前助手 Cookie/缓存", systemImage: "trash")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 28, height: 28)
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isImmersiveMode.toggle()
                    }
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.caption.weight(.semibold))
                }
                .accessibilityLabel("全屏聊天")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(.systemBackground))

            if isWebReady && state.isLoading && state.estimatedProgress > 0 && state.estimatedProgress < 1 {
                ProgressView(value: state.estimatedProgress)
                    .progressViewStyle(.linear)
                    .tint(Color(hex: assistant.accentHex))
                    .frame(height: 2)
            } else {
                Divider()
            }
        }
    }

    // MARK: - Keep-Alive WebView ZStack (Multi-Open Simultaneously)

    private var contentArea: some View {
        ZStack {
            ForEach(hubVM.assistants) { assistant in
                if assistant.mode == .web,
                   !assistant.needsSetup,
                   webViewPool.loadedHubAssistantIDs.contains(assistant.id) {
                    let isSelected = hubVM.selectedAssistant?.id == assistant.id
                    let webView = webViewPool.webView(for: assistant, scope: .hub)
                    let pageState = webViewPool.state(for: assistant.id, scope: .hub)

                    ZStack {
                        PersistentWebView(webView: webView)

                        // 首次冷启动柔和过渡遮罩，避免白屏浏览器感
                        if pageState.isLoading && pageState.estimatedProgress < 0.55 && pageState.pageTitle.isEmpty {
                            VStack(spacing: 14) {
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(Color(hex: assistant.accentHex).gradient)
                                    .frame(width: 54, height: 54)
                                    .overlay {
                                        Image(systemName: assistant.symbolName)
                                            .font(.title2.weight(.semibold))
                                            .foregroundStyle(.white)
                                    }
                                Text("正在连接 \(assistant.name)...")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.secondary)
                                ProgressView()
                                    .controlSize(.small)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color(.systemBackground))
                            .transition(.opacity)
                        }
                    }
                    .animation(.easeOut(duration: 0.25), value: pageState.isLoading)
                    .opacity(isSelected ? 1 : 0)
                    .zIndex(isSelected ? 1 : 0)
                    .allowsHitTesting(isSelected)
                }
            }

            if let current = hubVM.selectedAssistant {
                if current.mode == .urlScheme {
                    urlSchemeCard(for: current)
                        .zIndex(5)
                } else if current.needsSetup {
                    setupPlaceholderCard(for: current)
                        .zIndex(5)
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("请在左侧选择或添加一个 AI 助手")
                        .font(.headline)
                    Button("添加助手") {
                        isAddingAssistant = true
                    }
                    .buttonStyle(.borderedProminent)
                }
                .zIndex(5)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func urlSchemeCard(for assistant: AIAssistant) -> some View {
        VStack(spacing: 18) {
            Image(systemName: assistant.symbolName)
                .font(.system(size: 52))
                .foregroundStyle(Color(hex: assistant.accentHex))

            Text(assistant.name)
                .font(.title2.weight(.bold))

            Text(assistant.needsSetup ? "尚未配置原生 App URL Scheme" : "快捷跳转地址：\(assistant.urlSchemeString)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 12) {
                if !assistant.needsSetup {
                    Button {
                        hubVM.launchURLScheme(for: assistant)
                    } label: {
                        Label("立即打开 \(assistant.name)", systemImage: "arrow.up.forward.app.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(hex: assistant.accentHex))
                }

                Button("修改配置") {
                    editingAssistant = assistant
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    private func setupPlaceholderCard(for assistant: AIAssistant) -> some View {
        VStack(spacing: 18) {
            Image(systemName: assistant.symbolName)
                .font(.system(size: 52))
                .foregroundStyle(Color(hex: assistant.accentHex))

            Text("配置 \(assistant.name) 入口")
                .font(.title2.weight(.bold))

            Text("支持嵌入官方 Web 网页，或配置本地原生 App 的 URL Scheme 一键快捷拉起。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            VStack(spacing: 10) {
                Button {
                    var updated = assistant
                    updated.mode = .web
                    updated.urlString = "https://cue.ai"
                    updated.isPlaceholder = false
                    hubVM.updateAssistant(updated)
                } label: {
                    Label("一键填入 Web 入口示例（可随后修改）", systemImage: "globe")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(hex: assistant.accentHex))

                Button {
                    editingAssistant = assistant
                } label: {
                    Label("自定义网页 URL 或 App URL Scheme", systemImage: "slider.horizontal.3")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: 320)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }
}
