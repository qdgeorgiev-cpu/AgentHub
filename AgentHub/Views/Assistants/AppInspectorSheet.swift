import SwiftUI

struct AppInspectorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let assistant: AIAssistant
    @ObservedObject var hubVM: AssistantHubViewModel
    @ObservedObject var webViewPool: WebViewPool
    @Binding var isImmersiveMode: Bool
    let onOpenFullEditor: () -> Void
    var onImportCookie: (() -> Void)? = nil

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
        onOpenFullEditor: @escaping () -> Void,
        onImportCookie: (() -> Void)? = nil
    ) {
        self.assistant = assistant
        self.hubVM = hubVM
        self.webViewPool = webViewPool
        self._isImmersiveMode = isImmersiveMode
        self.onOpenFullEditor = onOpenFullEditor
        self.onImportCookie = onImportCookie
        self._zoomValue = State(initialValue: assistant.pageZoom)
        self._settingsURLInput = State(initialValue: assistant.settingsURLString)
        self._quotaURLInput = State(initialValue: assistant.quotaURLString)
        self._quotaMemoInput = State(initialValue: assistant.quotaMemo)
    }

    private var latestAssistant: AIAssistant {
        hubVM.assistants.first(where: { $0.id == assistant.id }) ?? assistant
    }

    private var isRefreshingQuota: Bool {
        hubVM.refreshingQuotaIDs.contains(assistant.id)
    }

    var body: some View {
        NavigationStack {
            Form {
                // 1. 原生协议实时账号与精确额度（Hark / Cue / Muse / Gemini）
                if latestAssistant.platformKind.supportsNativeQuota {
                    Section {
                        if let snap = latestAssistant.quotaSnapshot {
                            HStack {
                                Label(
                                    snap.isLoggedIn ? "登录状态：在线" : "登录状态：未登录",
                                    systemImage: snap.isLoggedIn ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
                                )
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(snap.isLoggedIn ? Color.green : Color.orange)
                                Spacer()
                                Text(snap.updatedAt, style: .relative)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            if let email = snap.email, !email.isEmpty {
                                LabeledContent("账号邮箱", value: email)
                            } else if let displayName = snap.displayName, !displayName.isEmpty {
                                LabeledContent("账号昵称", value: displayName)
                            }

                            if let pLabel = snap.primaryLabel, let pVal = snap.primaryValue {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(pLabel)
                                            .font(.subheadline.weight(.medium))
                                        Spacer()
                                        Text(pVal)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(Color(hex: latestAssistant.accentHex))
                                    }
                                    if let used = snap.primaryUsedPercent {
                                        ProgressView(value: Double(used), total: 100)
                                            .tint(used >= 90 ? Color.red : Color(hex: latestAssistant.accentHex))
                                    }
                                    if let sub = snap.primarySubtext, !sub.isEmpty {
                                        Text(sub)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 2)
                            }

                            if let sLabel = snap.secondaryLabel, let sVal = snap.secondaryValue {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(sLabel)
                                            .font(.subheadline.weight(.medium))
                                        Spacer()
                                        Text(sVal)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                    }
                                    if let used = snap.secondaryUsedPercent {
                                        ProgressView(value: Double(used), total: 100)
                                            .tint(used >= 90 ? Color.red : Color.secondary)
                                    }
                                    if let sub = snap.secondarySubtext, !sub.isEmpty {
                                        Text(sub)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 2)
                            }

                            if let note = snap.statusNote, !note.isEmpty {
                                Text(note)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text("尚未拉取该账号的原生实时额度，点击下方按钮立即同步。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Button {
                            Task {
                                await hubVM.syncWebViewCookiesAndRefreshQuota(for: latestAssistant)
                            }
                        } label: {
                            HStack {
                                if isRefreshingQuota {
                                    ProgressView().controlSize(.small)
                                    Text("正在拉取实时额度...")
                                } else {
                                    Label("立即同步登录态并刷新实时额度", systemImage: "arrow.triangle.2.circlepath")
                                }
                            }
                        }
                        .disabled(isRefreshingQuota)

                        if let onImportCookie {
                            Button {
                                dismiss()
                                onImportCookie()
                            } label: {
                                Label("粘贴导入 Cookie / Token 登录", systemImage: "key.fill")
                            }
                        }
                    } header: {
                        Text("\(latestAssistant.platformKind.displayName) · 实时原生额度")
                    }
                }

                // 2. 完整网页视图与缩放
                Section {
                    Button {
                        var updated = latestAssistant
                        updated.preferredDisplayMode = .web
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
                    Text("完整网页设置与缩放")
                }

                // 3. 网页内自动发现的设置与额度入口
                if let actions = snapshot?.discoveredActions, !actions.isEmpty {
                    Section("当前网页内发现的设置与额度入口") {
                        ForEach(actions) { action in
                            Button {
                                hubVM.setDisplayMode(.web, for: latestAssistant)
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
                                    Text(action.label)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer()
                                    Image(systemName: "arrow.up.right")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                    }
                }

                // 4. 快捷书签与手动备注
                Section("快捷书签与自定义备注") {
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

                    TextField("自定义额度备注（可选）", text: $quotaMemoInput)
                        .font(.footnote)
                }

                // 5. 高级选项
                Section("账号全部高级选项") {
                    LabeledContent("所属平台", value: latestAssistant.platformKind.displayName)
                    LabeledContent("当前模式", value: latestAssistant.preferredDisplayMode.displayName)
                    LabeledContent("独立数据隔离", value: latestAssistant.useIsolatedDataStore ? "已开启 (iOS 17+)" : "共享登录态")

                    Button {
                        saveQuickLinksAndMemo()
                        dismiss()
                        onOpenFullEditor()
                    } label: {
                        Label("打开全部账号设置（名称 / URL / 隔离 / 选择器 / 清理）", systemImage: "gearshape.2.fill")
                    }
                }
            }
            .navigationTitle("\(latestAssistant.name) · 额度与设置")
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
                if webViewPool.existingWebView(for: latestAssistant.id, scope: .hub) != nil {
                    isScanning = true
                    snapshot = await webViewPool.inspectPageSettingsAndQuota(for: latestAssistant)
                    isScanning = false
                }
            }
        }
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
