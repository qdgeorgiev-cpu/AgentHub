import PhotosUI
import SwiftUI
import UIKit

struct NativeChatView: View {
    @ObservedObject var chatVM: NativeChatViewModel
    @Binding var isImmersiveMode: Bool
    var showSidebarButton: Bool = false
    var onToggleSidebar: (() -> Void)? = nil

    @State private var draftInput: String = ""
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showSessionDrawer: Bool = false
    @State private var showSessionParams: Bool = false
    @State private var editingProfile: APIProfile?
    @State private var inspectingProfile: APIProfile?
    @State private var isAddingProfile: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            if !isImmersiveMode {
                topBar
                Divider()
            }

            ZStack(alignment: .top) {
                messagesList

                if let toast = chatVM.statusToast {
                    ToastBannerView(message: toast)
                        .padding(.top, 10)
                        .zIndex(20)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: chatVM.statusToast)

            Divider()
            inputComposerBar
        }
        .sheet(isPresented: $showSessionDrawer) {
            SessionDrawerView(chatVM: chatVM)
        }
        .sheet(item: $inspectingProfile) { profile in
            APIUsageInspectorSheet(
                profile: profile,
                chatVM: chatVM,
                onEditProfile: {
                    editingProfile = profile
                }
            )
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
        .sheet(isPresented: $showSessionParams) {
            SessionParametersSheet(chatVM: chatVM)
        }
        .alert("提示", isPresented: Binding(
            get: { chatVM.alertMessage != nil },
            set: { if !$0 { chatVM.alertMessage = nil } }
        )) {
            Button("确定", role: .cancel) { chatVM.alertMessage = nil }
        } message: {
            Text(chatVM.alertMessage ?? "")
        }
        .onChange(of: selectedPhotoItems) { items in
            guard !items.isEmpty else { return }
            Task {
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let uiImage = UIImage(data: data) {
                        await MainActor.run {
                            chatVM.addPendingImage(uiImage)
                        }
                    }
                }
                await MainActor.run {
                    selectedPhotoItems = []
                }
            }
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 10) {
            if showSidebarButton, let onToggleSidebar {
                Button {
                    onToggleSidebar()
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.body.weight(.semibold))
                }
            }

            Button {
                showSessionDrawer = true
            } label: {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.body.weight(.medium))
            }
            .accessibilityLabel("历史会话")

            Menu {
                ForEach(chatVM.profiles) { profile in
                    Button {
                        chatVM.selectProfile(id: profile.id)
                    } label: {
                        let hasKey = chatVM.hasAPIKey(for: profile.id)
                        Label(
                            "\(profile.name) · \(profile.modelName)\(hasKey ? "" : " (未填 Key)")",
                            systemImage: chatVM.selectedProfile?.id == profile.id ? "checkmark.circle.fill" : profile.provider.symbolName
                        )
                    }
                }
                Divider()
                if let current = chatVM.selectedProfile {
                    Button {
                        editingProfile = current
                    } label: {
                        Label("编辑当前预设与 Key", systemImage: "key.fill")
                    }
                }
                Button {
                    isAddingProfile = true
                } label: {
                    Label("新建 API 预设", systemImage: "plus")
                }
            } label: {
                HStack(spacing: 6) {
                    if let profile = chatVM.selectedProfile {
                        Circle()
                            .fill(Color(hex: profile.accentHex))
                            .frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(profile.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(profile.modelName)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    } else {
                        Text("选择 API 预设")
                            .font(.subheadline.weight(.semibold))
                    }
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemBackground)))
            }

            Spacer()

            if let current = chatVM.selectedProfile {
                Button {
                    inspectingProfile = current
                    HapticFeedback.light()
                } label: {
                    Image(systemName: "speedometer")
                        .font(.subheadline)
                        .foregroundStyle(Color.accentColor)
                }
                .accessibilityLabel("设置与额度")
            }

            Button {
                showSessionParams = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.subheadline)
            }

            Button {
                chatVM.createNewSession()
                HapticFeedback.light()
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.subheadline)
            }

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isImmersiveMode.toggle()
                }
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.caption.weight(.semibold))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(.systemBackground))
    }

    // MARK: - Messages List

    private var messagesList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 14) {
                    if chatVM.currentSession.messages.isEmpty {
                        emptyChatPlaceholder
                    } else {
                        let lastAssistantID = chatVM.currentSession.messages.last(where: { $0.role == .assistant })?.id
                        let activeSymbol = chatVM.selectedProfile?.provider.symbolName ?? "sparkles"
                        let activeHex = chatVM.selectedProfile?.accentHex ?? "#4F46E5"
                        ForEach(chatVM.currentSession.messages) { msg in
                            ChatMessageBubble(
                                message: msg,
                                isLatestAssistant: msg.id == lastAssistantID,
                                isStreaming: chatVM.isStreaming && msg.id == lastAssistantID,
                                assistantSymbol: activeSymbol,
                                assistantAccentHex: activeHex,
                                onRegenerate: {
                                    chatVM.regenerateLastResponse()
                                }
                            )
                            .id(msg.id)
                        }
                    }
                    Color.clear
                        .frame(height: 1)
                        .id("bottom-anchor")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
            }
            .background(Color(.systemGroupedBackground))
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: chatVM.currentSession.messages.last?.content ?? "") { _ in
                withAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
            }
            .onChange(of: chatVM.currentSession.messages.count) { _ in
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
            }
        }
    }

    private var emptyChatPlaceholder: some View {
        VStack(spacing: 14) {
            Image(systemName: "sparkles.rectangle.stack.fill")
                .font(.system(size: 44))
                .foregroundStyle(Color.accentColor.opacity(0.85))
                .padding(.top, 56)

            Text("原生流式 API 对话")
                .font(.title3.weight(.bold))

            if let profile = chatVM.selectedProfile {
                let hasKey = chatVM.hasAPIKey(for: profile.id)
                Text("当前预设：\(profile.name)（\(profile.modelName)）")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                if !hasKey {
                    Button {
                        editingProfile = profile
                    } label: {
                        Label("填入 \(profile.provider.shortName) API Key 开始对话", systemImage: "key.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)
                }
            }

            Text("支持 OpenAI 兼容中转站、Claude 原生、Gemini 原生 SSE 流式输出与多模态识图。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Composer

    private var inputComposerBar: some View {
        VStack(spacing: 8) {
            if !chatVM.pendingAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(chatVM.pendingAttachments) { item in
                            ZStack(alignment: .topTrailing) {
                                if let image = ImageAttachmentStore.shared.loadImage(for: item) {
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 60, height: 60)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                }
                                Button {
                                    chatVM.removePendingAttachment(item)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.white, .black.opacity(0.75))
                                }
                                .offset(x: 4, y: -4)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
                }
            }

            HStack(alignment: .bottom, spacing: 10) {
                PhotosPicker(
                    selection: $selectedPhotoItems,
                    maxSelectionCount: 4,
                    matching: .images
                ) {
                    Image(systemName: "photo.badge.plus")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 6)
                }

                TextField("输入消息，支持多行...", text: $draftInput, axis: .vertical)
                    .lineLimit(1...5)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(Color(.secondarySystemBackground))
                    )

                if chatVM.isStreaming {
                    Button {
                        chatVM.stopStreaming()
                        HapticFeedback.light()
                    } label: {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(.red)
                    }
                    .padding(.bottom, 2)
                } else {
                    Button {
                        let text = draftInput
                        draftInput = ""
                        chatVM.sendMessage(text: text)
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(canSend ? Color.accentColor : Color.secondary.opacity(0.4))
                    }
                    .disabled(!canSend)
                    .padding(.bottom, 2)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(Color(.systemBackground))
    }

    private var canSend: Bool {
        !draftInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !chatVM.pendingAttachments.isEmpty
    }
}

private struct SessionParametersSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var chatVM: NativeChatViewModel

    @State private var systemPrompt: String
    @State private var temperature: Double
    @State private var maxRounds: Int

    init(chatVM: NativeChatViewModel) {
        self.chatVM = chatVM
        self._systemPrompt = State(initialValue: chatVM.effectiveSystemPrompt)
        self._temperature = State(initialValue: chatVM.effectiveTemperature)
        self._maxRounds = State(initialValue: chatVM.effectiveMaxContextRounds)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("当前会话覆盖参数") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("System Prompt")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextEditor(text: $systemPrompt)
                            .frame(minHeight: 88)
                    }

                    VStack(alignment: .leading) {
                        HStack {
                            Text("Temperature")
                            Spacer()
                            Text(String(format: "%.2f", temperature))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $temperature, in: 0.0...2.0, step: 0.05)
                    }

                    Stepper("上下文携带轮数：\(maxRounds) 轮", value: $maxRounds, in: 1...40)
                }

                Section {
                    Button("恢复使用当前 API 预设默认值") {
                        chatVM.updateSessionParameters(systemPrompt: nil, temperature: nil, maxRounds: nil)
                        dismiss()
                    }
                }
            }
            .navigationTitle("会话参数")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        chatVM.updateSessionParameters(
                            systemPrompt: systemPrompt,
                            temperature: temperature,
                            maxRounds: maxRounds
                        )
                        dismiss()
                    }
                }
            }
        }
    }
}
