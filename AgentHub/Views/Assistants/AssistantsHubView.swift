import SwiftUI

struct AssistantsHubView: View {
    @ObservedObject var hubVM: AssistantHubViewModel
    @ObservedObject var webViewPool: WebViewPool
    @Binding var isImmersiveMode: Bool

    @State private var editingAssistant: AIAssistant?
    @State private var isAddingAssistant: Bool = false
    @State private var isShowingManageSheet: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            if !isImmersiveMode {
                assistantSwitcherBar
                if let current = hubVM.selectedAssistant, current.mode == .web, !current.needsSetup {
                    webToolbar(for: current)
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
                },
                onDelete: nil,
                onClearCache: nil
            )
        }
        .sheet(isPresented: $isShowingManageSheet) {
            AssistantManageSheet(hubVM: hubVM)
        }
        .sheet(item: $webViewPool.activePopup) { popupItem in
            OAuthPopupSheet(item: popupItem) {
                webViewPool.dismissPopup()
            }
        }
    }

    // MARK: - Top Switcher Bar

    private var assistantSwitcherBar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(hubVM.assistants) { assistant in
                        let isSelected = hubVM.selectedAssistant?.id == assistant.id
                        let isLoadedInRAM = webViewPool.loadedHubAssistantIDs.contains(assistant.id)

                        Button {
                            hubVM.selectAssistant(assistant)
                            HapticFeedback.light()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: assistant.symbolName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(isSelected ? .white : Color(hex: assistant.accentHex))

                                Text(assistant.name)
                                    .font(.subheadline.weight(isSelected ? .semibold : .medium))
                                    .lineLimit(1)

                                if isLoadedInRAM && assistant.mode == .web {
                                    Circle()
                                        .fill(isSelected ? Color.white.opacity(0.9) : Color.green)
                                        .frame(width: 6, height: 6)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .foregroundStyle(isSelected ? .white : .primary)
                            .background(
                                Capsule()
                                    .fill(isSelected ? Color(hex: assistant.accentHex) : Color(.secondarySystemBackground))
                            )
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                editingAssistant = assistant
                            } label: {
                                Label("编辑助手", systemImage: "pencil")
                            }
                            if assistant.mode == .web {
                                Button {
                                    hubVM.toggleUserAgent(for: assistant)
                                } label: {
                                    Label(
                                        assistant.userAgentMode == .mobileSafari ? "切换桌面版 UA" : "切换移动版 UA",
                                        systemImage: "desktopcomputer"
                                    )
                                }
                                Button(role: .destructive) {
                                    Task { await hubVM.clearCache(for: assistant) }
                                } label: {
                                    Label("清除 Cookie 与缓存", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
                .padding(.leading, 12)
                .padding(.vertical, 8)
            }

            HStack(spacing: 6) {
                Button {
                    isAddingAssistant = true
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                }

                Button {
                    isShowingManageSheet = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.subheadline.weight(.semibold))
                        .padding(7)
                        .background(Circle().fill(Color(.secondarySystemBackground)))
                }
            }
            .padding(.trailing, 12)
        }
        .background(Color(.systemBackground))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    // MARK: - Web Controls Toolbar

    private func webToolbar(for assistant: AIAssistant) -> some View {
        let state = webViewPool.state(for: assistant.id, scope: .hub)

        return VStack(spacing: 0) {
            HStack(spacing: 14) {
                Button {
                    webViewPool.goBack(assistantID: assistant.id, scope: .hub)
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(!state.canGoBack)

                Button {
                    webViewPool.goForward(assistantID: assistant.id, scope: .hub)
                } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(!state.canGoForward)

                Button {
                    webViewPool.reload(assistant: assistant, scope: .hub)
                } label: {
                    Image(systemName: state.isLoading ? "xmark" : "arrow.clockwise")
                }

                Text(state.currentURL?.host ?? assistant.resolvedWebURL?.host ?? assistant.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Menu {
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

                    Button {
                        hubVM.releaseBackgroundTabs()
                    } label: {
                        Label("释放后台标签内存（当前常驻 \(webViewPool.loadedHubAssistantIDs.count) 个）", systemImage: "memorychip")
                    }

                    Button {
                        editingAssistant = assistant
                    } label: {
                        Label("编辑当前助手设置", systemImage: "gearshape")
                    }

                    Button(role: .destructive) {
                        Task { await hubVM.clearCache(for: assistant) }
                    } label: {
                        Label("清除当前助手 Cookie/缓存", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.body)
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isImmersiveMode.toggle()
                    }
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.caption.weight(.semibold))
                }
                .accessibilityLabel("沉浸全屏")
            }
            .font(.subheadline)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color(.secondarySystemBackground).opacity(0.65))

            if state.isLoading && state.estimatedProgress > 0 && state.estimatedProgress < 1 {
                ProgressView(value: state.estimatedProgress)
                    .progressViewStyle(.linear)
                    .tint(Color(hex: assistant.accentHex))
                    .frame(height: 2)
            } else {
                Divider()
            }
        }
    }

    // MARK: - Keep-Alive WebView ZStack

    private var contentArea: some View {
        ZStack {
            // 常驻内存的所有已加载 WebView 实例，通过 opacity/zIndex 实现无刷新秒切
            ForEach(hubVM.assistants) { assistant in
                if assistant.mode == .web,
                   !assistant.needsSetup,
                   webViewPool.loadedHubAssistantIDs.contains(assistant.id) {
                    let isSelected = hubVM.selectedAssistant?.id == assistant.id
                    let webView = webViewPool.webView(for: assistant, scope: .hub)

                    PersistentWebView(webView: webView)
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
                    Text("尚未添加任何 AI 助手")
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
