import SwiftUI

struct AssistantEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var draft: AIAssistant
    let isNew: Bool
    let onSave: (AIAssistant) -> Void
    let onDelete: (() -> Void)?
    let onClearCache: (() -> Void)?

    @State private var showDeleteConfirm = false

    init(
        assistant: AIAssistant,
        isNew: Bool,
        onSave: @escaping (AIAssistant) -> Void,
        onDelete: (() -> Void)?,
        onClearCache: (() -> Void)?
    ) {
        self._draft = State(initialValue: assistant)
        self.isNew = isNew
        self.onSave = onSave
        self.onDelete = onDelete
        self.onClearCache = onClearCache
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("账号与所属平台") {
                    TextField("账号名称（如 Hark · 大号 / Gemini · 账号 2）", text: $draft.name)

                    Picker("所属平台协议", selection: $draft.platformKind) {
                        ForEach(PlatformProtocolKind.pickerPlatforms) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    .onChange(of: draft.platformKind) { newKind in
                        if isNew {
                            draft.urlString = newKind.defaultWebURL
                            draft.symbolName = newKind.defaultSymbol
                            draft.accentHex = newKind.defaultAccentHex
                            draft.preferredDisplayMode = newKind.supportsNativeChat ? .native : .web
                        }
                    }

                    if draft.platformKind.supportsNativeChat {
                        Picker("默认对话视图", selection: $draft.preferredDisplayMode) {
                            ForEach(AccountChatDisplayMode.allCases) { dm in
                                Text(dm.displayName).tag(dm)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    Picker("运行模式", selection: $draft.mode) {
                        ForEach(AssistantMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    if draft.mode == .web {
                        TextField("Web 入口 URL（如 https://app.hark.com）", text: $draft.urlString)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else {
                        TextField("原生 App URL Scheme（如 cue://）", text: $draft.urlSchemeString)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }

                Section("图标与主题色") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 12) {
                        ForEach(AIAssistant.availableSymbols, id: \.self) { symbol in
                            Button {
                                draft.symbolName = symbol
                            } label: {
                                Image(systemName: symbol)
                                    .font(.title3)
                                    .frame(width: 40, height: 40)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10)
                                            .fill(draft.symbolName == symbol ? Color(hex: draft.accentHex).opacity(0.22) : Color(.secondarySystemBackground))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10)
                                            .stroke(draft.symbolName == symbol ? Color(hex: draft.accentHex) : .clear, lineWidth: 1.5)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)

                    HStack(spacing: 12) {
                        ForEach(AIAssistant.availableColors, id: \.self) { hex in
                            Button {
                                draft.accentHex = hex
                            } label: {
                                Circle()
                                    .fill(Color(hex: hex))
                                    .frame(width: 28, height: 28)
                                    .overlay(
                                        Circle()
                                            .stroke(Color.primary, lineWidth: draft.accentHex == hex ? 2.5 : 0)
                                            .padding(-3)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }

                if draft.mode == .web {
                    Section {
                        Picker("浏览器 User-Agent", selection: $draft.userAgentMode) {
                            ForEach(UserAgentMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }

                        Toggle("独立数据隔离（防账号串号）", isOn: $draft.useIsolatedDataStore)
                            .disabled(!WebViewConfigFactory.supportsPerAssistantIsolation)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("默认网页缩放")
                                Spacer()
                                Text("\(Int(round(draft.pageZoom * 100)))%")
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $draft.pageZoom, in: 0.65...1.25, step: 0.05)
                        }
                    } header: {
                        Text("登录保活与视图设置")
                    } footer: {
                        if WebViewConfigFactory.supportsPerAssistantIsolation {
                            Text("开启独立数据隔离后，该助手将使用独立的 WKWebsiteDataStore 存储 Cookie 与 LocalStorage；调小缩放比例可完整查看桌面端设置与额度栏。")
                        } else {
                            Text("当前设备系统低于 iOS 17，自动降级为共享持久化数据存储。")
                        }
                    }

                    Section("设置与额度快捷书签（可选）") {
                        TextField("App 设置页 URL（可选）", text: $draft.settingsURLString)
                            .font(.system(.footnote, design: .monospaced))
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        TextField("App 额度 / Token 页 URL（可选）", text: $draft.quotaURLString)
                            .font(.system(.footnote, design: .monospaced))
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        TextField("额度备注（如 5000万 Token / Pro 套餐）", text: $draft.quotaMemo)
                            .font(.footnote)
                    }

                    Section {
                        TextField("输入框 CSS 选择器（可选，如 #prompt-textarea）", text: $draft.customInputSelector)
                            .font(.system(.footnote, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        TextField("发送按钮 CSS 选择器（可选，如 button[type='submit']）", text: $draft.customSubmitSelector)
                            .font(.system(.footnote, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } header: {
                        Text("广播自动注入选择器（高级）")
                    } footer: {
                        Text("留空则自动启用内置智能探测策略（兼容 React/Next.js 与富文本输入框）；若网站改版导致自动发送失效，可直接在此填入最新 CSS 选择器无需重新编译。")
                    }
                }

                if !isNew {
                    Section("维护操作") {
                        if draft.mode == .web, let onClearCache {
                            Button(role: .destructive) {
                                onClearCache()
                                dismiss()
                            } label: {
                                Label("清除该助手 Cookie 与缓存", systemImage: "trash")
                            }
                        }

                        if onDelete != nil {
                            Button(role: .destructive) {
                                showDeleteConfirm = true
                            } label: {
                                Label("删除此助手", systemImage: "minus.circle")
                            }
                        }
                    }
                }
            }
            .navigationTitle(isNew ? "新建 AI 助手" : "编辑 \(draft.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        draft.isPlaceholder = false
                        onSave(draft)
                        dismiss()
                    }
                    .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .alert("确定删除该助手？", isPresented: $showDeleteConfirm) {
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) {
                    onDelete?()
                    dismiss()
                }
            } message: {
                Text("删除后将移除该助手入口配置，但可随时重新添加。")
            }
        }
    }
}
