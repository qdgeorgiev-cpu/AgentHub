import SwiftUI

struct ProtocolChatPaneView: View {
    let assistant: AIAssistant
    @ObservedObject var hubVM: AssistantHubViewModel
    let onSwitchToWeb: () -> Void
    let onIndependentLogin: () -> Void
    let onImportCookie: () -> Void
    let onOpenQuotaDetail: () -> Void

    @State private var inputText: String = ""
    @State private var lastAutoScrollAt: Date = .distantPast

    private var messages: [ChatMessage] {
        hubVM.messages(for: assistant.id)
    }

    private var isStreaming: Bool {
        hubVM.protocolStreamingIDs.contains(assistant.id)
    }

    private var isLoggedIn: Bool {
        assistant.quotaSnapshot?.isLoggedIn ?? (AccountCookieStore.shared.loadCookieHeader(for: assistant.id) != nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let notice = hubVM.protocolNotices[assistant.id] {
                noticeBanner(notice)
            }

            if !assistant.platformKind.supportsNativeChat {
                webOnlyRedirectCard
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            if messages.isEmpty {
                                welcomeOrAuthCard
                            } else {
                                let lastAssistantID = messages.last(where: { $0.role == .assistant })?.id
                                ForEach(messages) { msg in
                                    ChatMessageBubble(
                                        message: msg,
                                        isLatestAssistant: msg.id == lastAssistantID,
                                        isStreaming: isStreaming && msg.id == lastAssistantID,
                                        assistantSymbol: assistant.symbolName,
                                        assistantAccentHex: assistant.accentHex,
                                        onRegenerate: nil
                                    )
                                    .id(msg.id)
                                }
                            }

                            Color.clear
                                .frame(height: 1)
                                .id("protocol-bottom")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                    }
                    .background(Color(.systemGroupedBackground))
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: messages.last?.content.count ?? 0) { _ in
                        let now = Date()
                        guard now.timeIntervalSince(lastAutoScrollAt) >= 0.2 else { return }
                        lastAutoScrollAt = now
                        proxy.scrollTo("protocol-bottom", anchor: .bottom)
                    }
                    .onChange(of: messages.count) { _ in
                        lastAutoScrollAt = Date()
                        DispatchQueue.main.async {
                            proxy.scrollTo("protocol-bottom", anchor: .bottom)
                        }
                    }
                }

                Divider()
                composerBar
            }
        }
    }

    // MARK: - Subviews

    private func noticeBanner(_ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.orange)
            Text(text)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(3)
            Spacer(minLength: 4)
            Button("网页") { onSwitchToWeb() }
                .font(.caption2.weight(.semibold))
                .buttonStyle(.bordered)
            Button("独立登录") { onIndependentLogin() }
                .font(.caption2.weight(.semibold))
                .buttonStyle(.borderedProminent)
            Button("Cookie") { onImportCookie() }
                .font(.caption2.weight(.semibold))
                .buttonStyle(.bordered)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }

    private var welcomeOrAuthCard: some View {
        VStack(spacing: 16) {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(hex: assistant.accentHex).gradient)
                .frame(width: 56, height: 56)
                .overlay {
                    Image(systemName: assistant.symbolName)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                }
                .padding(.top, 36)

            VStack(spacing: 4) {
                Text(assistant.name)
                    .font(.title3.weight(.bold))
                Text("\(assistant.platformKind.displayName) · 原生协议直连")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let snap = assistant.quotaSnapshot, snap.isLoggedIn {
                VStack(spacing: 8) {
                    if let email = snap.email, !email.isEmpty {
                        Label(email, systemImage: "person.crop.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let pLabel = snap.primaryLabel, let pVal = snap.primaryValue {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(pLabel).font(.caption.weight(.semibold))
                                Spacer()
                                Text(pVal).font(.caption.weight(.semibold)).foregroundStyle(Color(hex: assistant.accentHex))
                            }
                            if let used = snap.primaryUsedPercent {
                                ProgressView(value: Double(used), total: 100)
                                    .tint(used >= 90 ? Color.red : Color(hex: assistant.accentHex))
                            }
                            if let sub = snap.primarySubtext {
                                Text(sub).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color(.systemBackground)))
                    }

                    HStack(spacing: 10) {
                        Button {
                            onOpenQuotaDetail()
                        } label: {
                            Label("查看全部额度", systemImage: "speedometer")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)

                        Button {
                            onIndependentLogin()
                        } label: {
                            Label("独立重登", systemImage: "person.badge.key.fill")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .frame(maxWidth: 320)
            } else {
                VStack(spacing: 10) {
                    Text("推荐使用「手机独立登录」，会生成手机专属会话，电脑网页退出登录也不会影响手机对话：")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)

                    Button {
                        onIndependentLogin()
                    } label: {
                        Label("手机独立登录（电脑退出不掉线）", systemImage: "person.badge.key.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(hex: assistant.accentHex))

                    Button {
                        onImportCookie()
                    } label: {
                        Label("粘贴 Cookie / Token 导入", systemImage: "key.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: 295)
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var webOnlyRedirectCard: some View {
        VStack(spacing: 16) {
            Image(systemName: assistant.symbolName)
                .font(.system(size: 46))
                .foregroundStyle(Color(hex: assistant.accentHex))
            Text("\(assistant.name) 当前使用网页窗口对话")
                .font(.headline)
            if let snap = assistant.quotaSnapshot, snap.isLoggedIn {
                Text("已通过原生接口同步额度：\(snap.summaryText)")
                    .font(.subheadline)
                    .foregroundStyle(.green)
            }
            HStack(spacing: 10) {
                Button("进入网页窗口") {
                    onSwitchToWeb()
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(hex: assistant.accentHex))

                Button("导入 Cookie 查额度") {
                    onImportCookie()
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    private var composerBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Button {
                hubVM.clearProtocolChat(for: assistant)
                HapticFeedback.light()
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 7)
            }
            .accessibilityLabel("新对话")

            TextField("向 \(assistant.name) 发消息（原生直连）...", text: $inputText, axis: .vertical)
                .lineLimit(1...5)
                .font(.subheadline)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                )

            if isStreaming {
                Button {
                    hubVM.stopProtocolStream(for: assistant.id)
                    HapticFeedback.light()
                } label: {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.red)
                }
                .padding(.bottom, 1)
            } else {
                Button {
                    let text = inputText
                    inputText = ""
                    hubVM.sendProtocolMessage(text: text, for: assistant)
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(canSend ? Color(hex: assistant.accentHex) : Color.secondary.opacity(0.4))
                }
                .disabled(!canSend)
                .padding(.bottom, 1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(.systemBackground))
    }

    private var canSend: Bool {
        !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
