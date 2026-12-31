import SwiftUI

struct APIProfileEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var chatVM: NativeChatViewModel

    @State private var draft: APIProfile
    @State private var apiKeyInput: String
    @State private var revealAPIKey: Bool = false
    @State private var showModelPicker: Bool = false
    @State private var modelSearchText: String = ""
    @State private var showDeleteConfirm: Bool = false

    let isNew: Bool

    init(chatVM: NativeChatViewModel, profile: APIProfile, isNew: Bool) {
        self.chatVM = chatVM
        self._draft = State(initialValue: profile)
        self._apiKeyInput = State(initialValue: isNew ? "" : chatVM.apiKey(for: profile.id))
        self.isNew = isNew
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("预设信息") {
                    TextField("预设名称（如 日常 Gemini / DeepSeek 中转）", text: $draft.name)

                    Picker("接口协议", selection: $draft.provider) {
                        ForEach(APIProviderType.allCases) { provider in
                            Text(provider.displayName).tag(provider)
                        }
                    }
                    .onChange(of: draft.provider) { newProvider in
                        if isNew {
                            draft.baseURL = newProvider.defaultBaseURL
                            draft.modelName = newProvider.defaultModelName
                        }
                    }
                }

                Section {
                    TextField("Base URL", text: $draft.baseURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.footnote, design: .monospaced))

                    HStack {
                        if revealAPIKey {
                            TextField("API Key（安全存入系统 Keychain）", text: $apiKeyInput)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.system(.footnote, design: .monospaced))
                        } else {
                            SecureField("API Key（安全存入系统 Keychain）", text: $apiKeyInput)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.system(.footnote, design: .monospaced))
                        }

                        Button {
                            revealAPIKey.toggle()
                        } label: {
                            Image(systemName: revealAPIKey ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }

                    HStack {
                        TextField("Model Name", text: $draft.modelName)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(.footnote, design: .monospaced))

                        if draft.provider.supportsModelFetch {
                            Button {
                                Task {
                                    await chatVM.fetchModels(for: draft, apiKey: apiKeyInput)
                                    if !chatVM.fetchedModels.isEmpty {
                                        showModelPicker = true
                                    }
                                }
                            } label: {
                                if chatVM.isFetchingModels {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Text("拉取列表")
                                        .font(.caption.weight(.semibold))
                                }
                            }
                            .buttonStyle(.bordered)
                            .disabled(chatVM.isFetchingModels || apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                } header: {
                    Text("连接配置")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("API Key 仅使用无 AccessGroup 的系统 Keychain 加密保存，绝不明文写入 UserDefaults。")
                        if draft.provider == .openAICompatible {
                            Menu("快捷填入常见兼容中转站地址") {
                                Button("OpenAI 官方 (api.openai.com/v1)") {
                                    draft.baseURL = "https://api.openai.com/v1"
                                    draft.modelName = "gpt-4o-mini"
                                }
                                Button("DeepSeek (api.deepseek.com/v1)") {
                                    draft.baseURL = "https://api.deepseek.com/v1"
                                    draft.modelName = "deepseek-chat"
                                }
                                Button("OpenRouter (openrouter.ai/api/v1)") {
                                    draft.baseURL = "https://openrouter.ai/api/v1"
                                    draft.modelName = "anthropic/claude-3.7-sonnet"
                                }
                                Button("局域网 Ollama (http://192.168.1.2:11434/v1)") {
                                    draft.baseURL = "http://192.168.1.2:11434/v1"
                                    draft.modelName = "llama3.2"
                                }
                            }
                            .font(.caption)
                        }
                    }
                }

                Section("模型参数") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("System Prompt（系统提示词）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextEditor(text: $draft.systemPrompt)
                            .frame(minHeight: 72)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Temperature（随机性）")
                            Spacer()
                            Text(String(format: "%.2f", draft.temperature))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $draft.temperature, in: 0.0...(draft.provider == .anthropicClaude ? 1.0 : 2.0), step: 0.05)
                    }

                    Stepper("上下文携带轮数：\(draft.maxContextRounds) 轮", value: $draft.maxContextRounds, in: 1...40)
                }

                Section("标识颜色") {
                    HStack(spacing: 12) {
                        ForEach(AIAssistant.availableColors, id: \.self) { hex in
                            Button {
                                draft.accentHex = hex
                            } label: {
                                Circle()
                                    .fill(Color(hex: hex))
                                    .frame(width: 26, height: 26)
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

                if !isNew {
                    Section {
                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Label("删除该 API 预设与密钥", systemImage: "trash")
                        }
                    }
                }
            }
            .navigationTitle(isNew ? "新建 API 预设" : "编辑 API 预设")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        draft.baseURL = draft.normalizedBaseURL
                        draft.modelName = draft.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
                        chatVM.saveProfile(draft, apiKey: apiKeyInput)
                        dismiss()
                    }
                    .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              draft.modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .sheet(isPresented: $showModelPicker) {
                NavigationStack {
                    List(filteredModels, id: \.self) { model in
                        Button {
                            draft.modelName = model
                            showModelPicker = false
                        } label: {
                            HStack {
                                Text(model)
                                    .font(.system(.subheadline, design: .monospaced))
                                    .foregroundStyle(.primary)
                                Spacer()
                                if draft.modelName == model {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                    .searchable(text: $modelSearchText, prompt: "搜索模型 ID")
                    .navigationTitle("选择模型（\(chatVM.fetchedModels.count)）")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { showModelPicker = false }
                        }
                    }
                }
            }
            .alert("确认删除预设？", isPresented: $showDeleteConfirm) {
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) {
                    chatVM.deleteProfile(id: draft.id)
                    dismiss()
                }
            } message: {
                Text("将同时移除 Keychain 中保存的对应 API Key。")
            }
        }
    }

    private var filteredModels: [String] {
        let query = modelSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return chatVM.fetchedModels }
        return chatVM.fetchedModels.filter { $0.lowercased().contains(query) }
    }
}
