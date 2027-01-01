import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var hubVM: AssistantHubViewModel
    @ObservedObject var chatVM: NativeChatViewModel
    @ObservedObject var compareVM: CompareViewModel
    @ObservedObject var settingsVM: SettingsViewModel
    @ObservedObject var lockManager: AppLockManager
    var showSidebarButton: Bool = false
    var onToggleSidebar: (() -> Void)? = nil

    @State private var editingProfile: APIProfile?
    @State private var isAddingProfile: Bool = false
    @State private var showExportSheet: Bool = false
    @State private var showFileImporter: Bool = false
    @State private var showClearAllConfirm: Bool = false
    @State private var showAddTemplateAlert: Bool = false
    @State private var newTemplateTitle: String = ""
    @State private var newTemplateContent: String = ""

    @AppStorage("agenthub.ui.nativeAppShellEnabled") private var nativeAppShellEnabled: Bool = true
    @AppStorage("agenthub.speed.trackerBlockerEnabled") private var trackerBlockerEnabled: Bool = true
    @AppStorage("agenthub.speed.prewarmTopAIs") private var prewarmTopAIsEnabled: Bool = true

    var body: some View {
        NavigationStack {
            Form {
                // 1. 原生 API 预设
                Section {
                    ForEach(chatVM.profiles) { profile in
                        Button {
                            editingProfile = profile
                        } label: {
                            HStack(spacing: 12) {
                                Circle()
                                    .fill(Color(hex: profile.accentHex))
                                    .frame(width: 10, height: 10)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(profile.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("\(profile.provider.shortName) · \(profile.modelName)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }

                                Spacer()

                                let hasKey = chatVM.hasAPIKey(for: profile.id)
                                Text(hasKey ? "已填 Key" : "未配置 Key")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(hasKey ? .green : .orange)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(
                                        Capsule()
                                            .fill((hasKey ? Color.green : Color.orange).opacity(0.14))
                                    )
                            }
                        }
                    }

                    Button {
                        isAddingProfile = true
                    } label: {
                        Label("新建 API 预设", systemImage: "plus.circle.fill")
                    }
                } header: {
                    Text("原生 API 预设档案")
                } footer: {
                    Text(KeychainStore.shared.isUsingFallbackVault
                         ? "当前自签环境触发 Keychain -34018，已自动启用沙盒 AES-GCM 加密兜底存储。"
                         : "所有 API Key 通过无 AccessGroup 的系统 Keychain 加密存储，兼容 7 天签与 TrollStore。")
                }

                // 2. 广播快捷模板
                Section("广播快捷提示词模板") {
                    ForEach(compareVM.promptTemplates) { template in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(template.title)
                                .font(.subheadline.weight(.medium))
                            Text(template.content)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .onDelete { offsets in
                        for idx in offsets {
                            compareVM.deleteTemplate(id: compareVM.promptTemplates[idx].id)
                        }
                    }

                    Button {
                        newTemplateTitle = ""
                        newTemplateContent = ""
                        showAddTemplateAlert = true
                    } label: {
                        Label("添加提示词模板", systemImage: "plus")
                    }
                }

                // 3. 外观与连接提速
                Section {
                    Toggle("伪原生 App 去壳模式（隐藏网页下载横幅）", isOn: $nativeAppShellEnabled)
                        .onChange(of: nativeAppShellEnabled) { newValue in
                            settingsVM.statusMessage = newValue ? "已开启伪原生去壳模式（切换或刷新网页生效）。" : "已恢复原始网页样式。"
                        }

                    Toggle("WebKit 屏蔽第三方统计脚本（提速省流）", isOn: $trackerBlockerEnabled)
                        .onChange(of: trackerBlockerEnabled) { newValue in
                            Task { await hubVM.webViewPool.preloadSpeedRules() }
                            settingsVM.statusMessage = newValue ? "已开启 WebKit 原生加速规则。" : "已关闭第三方脚本屏蔽。"
                        }

                    Toggle("启动后台预热常用 AI（点开 0 延迟秒切）", isOn: $prewarmTopAIsEnabled)
                } header: {
                    Text("伪原生外观与连接提速")
                } footer: {
                    Text("启动时自动并发预热 DNS/TLS 握手，并在后台轻量化预加载前 2 个常用 AI，提升首次打开和切换速度。")
                }

                // 4. 隐私与安全
                Section {
                    Toggle(isOn: $lockManager.isAppLockEnabled) {
                        Label("启动与后台切换\(lockManager.biometricDisplayName)锁", systemImage: "faceid")
                    }

                    DisclosureGroup {
                        ForEach(hubVM.assistants.filter { $0.mode == .web }) { assistant in
                            Button(role: .destructive) {
                                Task {
                                    await hubVM.clearCache(for: assistant)
                                    settingsVM.statusMessage = "已清除「\(assistant.name)」的 Cookie 与缓存。"
                                }
                            } label: {
                                Label("清除「\(assistant.name)」缓存与 Cookie", systemImage: "trash")
                            }
                        }

                        Button(role: .destructive) {
                            showClearAllConfirm = true
                        } label: {
                            Label("清除全部共享 WebView 缓存", systemImage: "trash.fill")
                        }
                    } label: {
                        Label("网页 Cookie 与缓存清理", systemImage: "hand.raised.fill")
                    }
                } header: {
                    Text("隐私与安全")
                }

                // 5. 配置导入导出
                Section {
                    Button {
                        showExportSheet = true
                    } label: {
                        Label("导出配置为 JSON（默认剔除密钥）", systemImage: "square.and.arrow.up")
                    }

                    Button {
                        showFileImporter = true
                    } label: {
                        Label("从 JSON 导入配置", systemImage: "square.and.arrow.down")
                    }
                } header: {
                    Text("配置备份与迁移")
                } footer: {
                    Text("支持迁移自定义 AI 助手列表、网页 CSS 选择器规则、提示词模板及 API 预设。")
                }

                // 6. 关于信息
                Section("关于 AgentHub") {
                    LabeledContent("版本", value: "2.1.0")
                    LabeledContent("独立 DataStore 隔离", value: WebViewConfigFactory.supportsPerAssistantIsolation ? "支持 (iOS 17+)" : "兼容模式 (iOS 16)")
                    LabeledContent("自签兼容模式", value: "零付费 Entitlements")
                }
            }
            .navigationTitle("设置")
            .toolbar {
                if showSidebarButton, let onToggleSidebar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button {
                            onToggleSidebar()
                        } label: {
                            Image(systemName: "sidebar.left")
                        }
                    }
                }
            }
            .sheet(item: $editingProfile) { profile in
                APIProfileEditorSheet(chatVM: chatVM, profile: profile, isNew: false)
            }
            .sheet(isPresented: $isAddingProfile) {
                APIProfileEditorSheet(
                    chatVM: chatVM,
                    profile: APIProfile(name: "", provider: .openAICompatible),
                    isNew: true
                )
            }
            .sheet(isPresented: $showExportSheet) {
                ExportConfirmSheet(
                    settingsVM: settingsVM,
                    assistants: hubVM.assistants,
                    profiles: chatVM.profiles,
                    templates: compareVM.promptTemplates
                )
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        settingsVM.importBackup(
                            from: url,
                            hubVM: hubVM,
                            chatVM: chatVM,
                            compareVM: compareVM
                        )
                    }
                case .failure(let error):
                    settingsVM.errorMessage = "读取文件失败：\(error.localizedDescription)"
                }
            }
            .alert("清除全部网页缓存？", isPresented: $showClearAllConfirm) {
                Button("取消", role: .cancel) {}
                Button("清除", role: .destructive) {
                    Task {
                        await WebViewConfigFactory.clearAllWebsiteData()
                        for assistant in hubVM.assistants {
                            hubVM.webViewPool.removeAllInstances(for: assistant.id)
                        }
                        if let current = hubVM.selectedAssistant {
                            hubVM.webViewPool.activateHubAssistant(current)
                        }
                        settingsVM.statusMessage = "已清除全部共享网页 Cookie 与缓存。"
                    }
                }
            } message: {
                Text("将退出所有未开启独立隔离的 Web AI 助手登录状态。")
            }
            .alert("添加广播提示词模板", isPresented: $showAddTemplateAlert) {
                TextField("模板标题", text: $newTemplateTitle)
                TextField("模板内容", text: $newTemplateContent)
                Button("取消", role: .cancel) {}
                Button("添加") {
                    let t = newTemplateTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    let c = newTemplateContent.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty && !c.isEmpty {
                        compareVM.addTemplate(title: t, content: c)
                    }
                }
            }
            .alert("提示", isPresented: Binding(
                get: { settingsVM.statusMessage != nil || settingsVM.errorMessage != nil },
                set: {
                    if !$0 {
                        settingsVM.statusMessage = nil
                        settingsVM.errorMessage = nil
                    }
                }
            )) {
                Button("确定", role: .cancel) {
                    settingsVM.statusMessage = nil
                    settingsVM.errorMessage = nil
                }
            } message: {
                Text(settingsVM.errorMessage ?? settingsVM.statusMessage ?? "")
            }
        }
    }
}
