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
    @State private var cookieImportAssistant: AIAssistant?
    @State private var independentLoginAssistant: AIAssistant?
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
                },
                onImportCookie: {
                    cookieImportAssistant = item
                }
            )
        }
        .sheet(item: $independentLoginAssistant) { item in
            IndependentLoginSheet(
                assistant: item,
                hubVM: hubVM,
                onOpenCookieImport: {
                    cookieImportAssistant = item
                }
            )
        }
        .sheet(item: $cookieImportAssistant) { item in
            CookieImportSheet(assistant: item, hubVM: hubVM)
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

    // MARK: - WeChat Style Dual-Mode Header Bar

    private func chatHeaderBar(for assistant: AIAssistant) -> some View {
        let state = webViewPool.state(for: assistant.id, scope: .hub)
        let isWebReady = assistant.mode == .web && !assistant.needsSetup
        let isRefreshingQuota = hubVM.refreshingQuotaIDs.contains(assistant.id)
        let isShowingNative = assistant.platformKind.supportsNativeChat && assistant.preferredDisplayMode == .native

        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                if showSidebarButton, let onToggleSidebar {
                    Button {
                        onToggleSidebar()
                    } label: {
                        Image(systemName: "sidebar.left")
                            .font(.subheadline.weight(.semibold))
                    }
                }

                // AI 账号名 + 实时额度胶囊
                Button {
                    inspectingAssistant = assistant
                    HapticFeedback.light()
                } label: {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(Color(hex: assistant.accentHex))
                            .frame(width: 9, height: 9)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(assistant.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            HStack(spacing: 4) {
                                if isRefreshingQuota {
                                    ProgressView()
                                        .scaleEffect(0.55)
                                        .frame(width: 10, height: 10)
                                    Text("同步额度...")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                } else if let badge = assistant.compactQuotaBadge {
                                    Text(badge)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(badge == "未登录" ? Color.orange : Color.green)
                                        .lineLimit(1)
                                } else if isWebReady {
                                    Text(state.isLoading ? "正在连接..." : "点击查看额度")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)

                // 原生 ↔ 网页 一键双模切换（参考叠号轻量聊天 ↔ 网页窗口）
                if isWebReady && assistant.platformKind.supportsNativeChat {
                    HStack(spacing: 2) {
                        modeChip(
                            title: "原生",
                            isActive: isShowingNative
                        ) {
                            hubVM.setDisplayMode(.native, for: assistant)
                            HapticFeedback.light()
                        }
                        modeChip(
                            title: "网页",
                            isActive: !isShowingNative
                        ) {
                            hubVM.setDisplayMode(.web, for: assistant)
                            HapticFeedback.light()
                        }
                    }
                    .padding(2)
                    .background(Capsule().fill(Color(.secondarySystemBackground)))
                } else if isWebReady {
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
                    Button {
                        independentLoginAssistant = assistant
                    } label: {
                        Label("手机独立登录（电脑退出不掉线）", systemImage: "person.badge.key.fill")
                    }

                    if assistant.platformKind.supportsNativeQuota {
                        Button {
                            Task { await hubVM.syncWebViewCookiesAndRefreshQuota(for: assistant) }
                        } label: {
                            Label("同步登录态并刷新实时额度", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }

                    Button {
                        cookieImportAssistant = assistant
                    } label: {
                        Label("粘贴导入 Cookie / Token 登录", systemImage: "key.fill")
                    }

                    Button {
                        inspectingAssistant = assistant
                    } label: {
                        Label("额度明细与视图缩放", systemImage: "speedometer")
                    }

                    if isShowingNative {
                        Button {
                            hubVM.clearProtocolChat(for: assistant)
                        } label: {
                            Label("开启新一轮原生对话", systemImage: "square.and.pencil")
                        }
                    }

                    Divider()

                    if isWebReady && !isShowingNative {
                        if state.canGoBack {
                            Button {
                                webViewPool.goBack(assistantID: assistant.id, scope: .hub)
                            } label: {
                                Label("网页返回上一页", systemImage: "chevron.left")
                            }
                        }

                        Button {
                            webViewPool.reload(assistant: assistant, scope: .hub)
                        } label: {
                            Label("刷新网页", systemImage: "arrow.clockwise")
                        }

                        Button {
                            webViewPool.loadHome(assistant: assistant, scope: .hub)
                        } label: {
                            Label("回到入口首页", systemImage: "house")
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
                    }

                    Button {
                        let clone = hubVM.duplicateAssistant(assistant)
                        onSelectNewAssistant?(clone)
                    } label: {
                        Label("同平台新增一个独立小号", systemImage: "plus.square.on.square")
                    }

                    Button {
                        hubVM.releaseBackgroundTabs()
                    } label: {
                        Label("释放后台网页内存（在线 \(webViewPool.loadedHubAssistantIDs.count) 个）", systemImage: "memorychip")
                    }

                    Button {
                        editingAssistant = assistant
                    } label: {
                        Label("编辑账号设置", systemImage: "gearshape")
                    }

                    Button(role: .destructive) {
                        Task { await hubVM.clearCache(for: assistant) }
                    } label: {
                        Label("退出登录并清除 Cookie/缓存", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 26, height: 26)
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
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color(.systemBackground))

            if !isShowingNative && isWebReady && state.isLoading && state.estimatedProgress > 0 && state.estimatedProgress < 1 {
                ProgressView(value: state.estimatedProgress)
                    .progressViewStyle(.linear)
                    .tint(Color(hex: assistant.accentHex))
                    .frame(height: 2)
            } else {
                Divider()
            }
        }
    }

    private func modeChip(title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(isActive ? .semibold : .regular))
                .foregroundStyle(isActive ? Color.white : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(isActive ? Color.accentColor : Color.clear)
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Dual-Mode Body (Keep-Alive WebViews + Native Protocol Chat)

    private var contentArea: some View {
        ZStack {
            // 后台常驻所有已激活的 WebView 实例
            ForEach(hubVM.assistants) { assistant in
                if assistant.mode == .web,
                   !assistant.needsSetup,
                   webViewPool.loadedHubAssistantIDs.contains(assistant.id) {
                    let isSelected = hubVM.selectedAssistant?.id == assistant.id
                    let showWeb = isSelected && !(assistant.platformKind.supportsNativeChat && assistant.preferredDisplayMode == .native)
                    let webView = webViewPool.webView(for: assistant, scope: .hub)
                    let pageState = webViewPool.state(for: assistant.id, scope: .hub)

                    ZStack {
                        PersistentWebView(webView: webView)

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
                    .opacity(showWeb ? 1 : 0)
                    .zIndex(showWeb ? 2 : 0)
                    .allowsHitTesting(showWeb)
                }
            }

            if let current = hubVM.selectedAssistant {
                if current.mode == .urlScheme {
                    urlSchemeCard(for: current)
                        .zIndex(5)
                } else if current.needsSetup {
                    setupPlaceholderCard(for: current)
                        .zIndex(5)
                } else if current.platformKind.supportsNativeChat && current.preferredDisplayMode == .native {
                    ProtocolChatPaneView(
                        assistant: current,
                        hubVM: hubVM,
                        onSwitchToWeb: {
                            hubVM.setDisplayMode(.web, for: current)
                        },
                        onIndependentLogin: {
                            independentLoginAssistant = current
                        },
                        onImportCookie: {
                            cookieImportAssistant = current
                        },
                        onOpenQuotaDetail: {
                            inspectingAssistant = current
                        }
                    )
                    .zIndex(4)
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("请在左侧选择或添加一个 AI 账号")
                        .font(.headline)
                    Button("添加账号") {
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
            Button {
                editingAssistant = assistant
            } label: {
                Label("自定义网页 URL 或 App URL Scheme", systemImage: "slider.horizontal.3")
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }
}
