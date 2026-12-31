import SwiftUI

struct AppInspectorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let assistant: AIAssistant
    @ObservedObject var hubVM: AssistantHubViewModel
    @ObservedObject var webViewPool: WebViewPool
    @Binding var isImmersiveMode: Bool
    let onOpenFullEditor: () -> Void

    @State private var snapshot: PageInspectionSnapshot?
    @State private var isScanning: Bool = false
    @State private var zoomValue: Double
    @State private var settingsURLInput: String
    @State private var quotaURLInput: String
    @State private var quotaMemoInput: String

    init(
        assistant: AIAssistant,
        hubVM: AssistantHubViewModel,
        webViewPool: WebViewPool,
        isImmersiveMode: Binding<Bool>,
        onOpenFullEditor: @escaping () -> Void
    ) {
        self.assistant = assistant
        self.hubVM = hubVM
        self.webViewPool = webViewPool
        self._isImmersiveMode = isImmersiveMode
        self.onOpenFullEditor = onOpenFullEditor
        self._zoomValue = State(initialValue: assistant.pageZoom)
        self._settingsURLInput = State(initialValue: assistant.settingsURLString)
        self._quotaURLInput = State(initialValue: assistant.quotaURLString)
        self._quotaMemoInput = State(initialValue: assistant.quotaMemo)
    }

    private var latestAssistant: AIAssistant {
        hubVM.assistants.first(where: { $0.id == assistant.id }) ?? assistant
    }

    var body: some View {
        NavigationStack {
            Form {
                // 1. 一键展开完整网页设置与额度（解决手机竖屏页面折叠隐藏选项/额度栏的问题）
                Section {
                    Button {
                        var updated = latestAssistant
                        updated.userAgentMode = .desktopSafari
                        updated.pageZoom = 0.78
                        zoomValue = 0.78
                        hubVM.updateAssistant(updated)
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isImmersiveMode = true
                        }
                        HapticFeedback.success()
                        dismiss()
                    } label: {
                        Label("全屏桌面视图（显示网页全部设置与额度栏）", systemImage: "desktopcomputer")
                            .font(.subheadline.weight(.semibold))
                    }

                    if latestAssistant.userAgentMode == .desktopSafari || abs(latestAssistant.pageZoom - 1.0) > 0.02 {
                        Button {
                            var updated = latestAssistant
                            updated.userAgentMode = .mobileSafari
                            updated.pageZoom = 1.0
                            zoomValue = 1.0
                            hubVM.updateAssistant(updated)
                            HapticFeedback.light()
                        } label: {
                            Label("恢复移动版默认视图（100% 缩放）", systemImage: "iphone")
                                .font(.subheadline)
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("网页缩放比例")
                            Spacer()
                            Text("\(Int(round(zoomValue * 100)))%")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }

                        Slider(value: $zoomValue, in: 0.65...1.25, step: 0.05) { editing in
                            if !editing {
                                hubVM.updatePageZoom(zoomValue, for: latestAssistant)
                            }
                        }

                        HStack(spacing: 8) {
                            ForEach([0.75, 0.85, 1.0, 1.15], id: \.self) { preset in
                                Button("\(Int(preset * 100))%") {
                                    zoomValue = preset
                                    hubVM.updatePageZoom(preset, for: latestAssistant)
                                    HapticFeedback.light()
                                }
                                .font(.caption.weight(.medium))
                                .buttonStyle(.bordered)
                                .tint(abs(zoomValue - preset) < 0.03 ? Color.accentColor : .secondary)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                } header: {
                    Text("完整选项与视图缩放")
                } footer: {
                    Text("若某个 AI 网页在手机端折叠了设置菜单或 Token 额度显示，点击「全屏桌面视图」或调小缩放比例即可完整查看所有选项。")
                }

                // 2. 当前网页自动扫描出的额度 / 套餐片段
                Section {
                    if isScanning {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在扫描当前页面中的额度与设置入口...")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if let highlights = snapshot?.quotaHighlights, !highlights.isEmpty {
                        ForEach(highlights, id: \.self) { line in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "speedometer")
                                    .font(.caption)
                                    .foregroundStyle(Color(hex: latestAssistant.accentHex))
                                    .padding(.top, 2)
                                Text(line)
                                    .font(.footnote)
                                    .textSelection(.enabled)
                                Spacer()
                                Button("设为备注") {
                                    quotaMemoInput = line
                                    saveQuickLinksAndMemo()
                                    HapticFeedback.light()
                                }
                                .font(.caption2)
                                .buttonStyle(.bordered)
                            }
                        }
                    } else {
                        Text("当前页面未直接显示额度数字（可能正处于主聊天页，可在下方点击网页内「设置/账户/额度」入口进入后再点右上角刷新扫描）。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    HStack {
                        TextField("自定义额度备注（显示在左侧列表）", text: $quotaMemoInput)
                            .font(.footnote)
                        if !quotaMemoInput.isEmpty {
                            Button("保存") {
                                saveQuickLinksAndMemo()
                                HapticFeedback.success()
                            }
                            .font(.caption.weight(.semibold))
                        }
                    }
                } header: {
                    HStack {
                        Text("当前页面额度与套餐探测")
                        Spacer()
                        Button {
                            Task { await scanPage() }
                        } label: {
                            Label("刷新扫描", systemImage: "arrow.clockwise")
                                .font(.caption)
                        }
                    }
                }

                // 3. 网页内自动发现的设置 / 额度快捷入口
                if let actions = snapshot?.discoveredActions, !actions.isEmpty {
                    Section("当前网页内发现的设置与额度入口") {
                        ForEach(actions) { action in
                            Button {
                                Task {
                                    _ = await webViewPool.triggerDiscoveredAction(action, for: latestAssistant)
                                    dismiss()
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: action.category == "quota" ? "chart.bar.fill" : "gearshape.fill")
                                        .font(.caption)
                                        .foregroundStyle(action.category == "quota" ? .orange : Color.accentColor)
                                        .frame(width: 20)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(action.label)
                                            .font(.subheadline)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        if !action.href.isEmpty {
                                            Text(action.href)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.up.right")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                    }
                }

                // 4. 直达该 App 设置页 / 额度页（支持一键收藏当前网页）
                Section {
                    if let url = URL(string: settingsURLInput), !settingsURLInput.isEmpty {
                        Button {
                            hubVM.openURL(url, for: latestAssistant)
                            dismiss()
                        } label: {
                            Label("直达 \(latestAssistant.name) 设置页", systemImage: "slider.horizontal.3")
                        }
                    }

                    if let url = URL(string: quotaURLInput), !quotaURLInput.isEmpty {
                        Button {
                            hubVM.openURL(url, for: latestAssistant)
                            dismiss()
                        } label: {
                            Label("直达 \(latestAssistant.name) 额度 / 套餐页", systemImage: "chart.pie.fill")
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("设置页快捷 URL")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            TextField("https://...", text: $settingsURLInput)
                                .font(.system(.caption, design: .monospaced))
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Button("存当前页") {
                                if let current = snapshot?.currentURL, !current.isEmpty {
                                    settingsURLInput = current
                                    saveQuickLinksAndMemo()
                                    HapticFeedback.light()
                                }
                            }
                            .font(.caption2)
                            .buttonStyle(.bordered)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("额度 / Token 快捷 URL")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            TextField("https://...", text: $quotaURLInput)
                                .font(.system(.caption, design: .monospaced))
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Button("存当前页") {
                                if let current = snapshot?.currentURL, !current.isEmpty {
                                    quotaURLInput = current
                                    saveQuickLinksAndMemo()
                                    HapticFeedback.light()
                                }
                            }
                            .font(.caption2)
                            .buttonStyle(.bordered)
                        }
                    }
                } header: {
                    Text("设置与额度页快捷书签")
                } footer: {
                    Text("在网页内打开该 App 的「设置」或「Token 额度」页面后，点「存当前页」即可下次一键直达。")
                }

                // 5. 该助手的 AgentHub 全部选项摘要
                Section("AgentHub 窗口全部选项") {
                    LabeledContent("当前 UA", value: latestAssistant.userAgentMode.displayName)
                    LabeledContent("独立数据隔离", value: latestAssistant.useIsolatedDataStore ? "已开启 (iOS 17+)" : "共享登录态")
                    LabeledContent("广播输入框选择器", value: latestAssistant.customInputSelector.isEmpty ? "自动智能探测" : latestAssistant.customInputSelector)

                    Button {
                        saveQuickLinksAndMemo()
                        dismiss()
                        onOpenFullEditor()
                    } label: {
                        Label("打开该助手全部高级设置（URL / 隔离 / 选择器 / 清理缓存）", systemImage: "gearshape.2.fill")
                    }
                }
            }
            .navigationTitle("\(latestAssistant.name) · 设置与额度")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        saveQuickLinksAndMemo()
                        dismiss()
                    }
                }
            }
            .task {
                await scanPage()
            }
        }
    }

    private func scanPage() async {
        isScanning = true
        let result = await webViewPool.inspectPageSettingsAndQuota(for: latestAssistant)
        snapshot = result
        isScanning = false
    }

    private func saveQuickLinksAndMemo() {
        var updated = latestAssistant
        updated.settingsURLString = settingsURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.quotaURLString = quotaURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.quotaMemo = quotaMemoInput.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.pageZoom = zoomValue
        hubVM.updateAssistant(updated)
    }
}
