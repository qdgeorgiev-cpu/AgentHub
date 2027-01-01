import SwiftUI
import UIKit

struct ChatMessageBubble: View {
    @Environment(\.colorScheme) private var colorScheme

    let message: ChatMessage
    let isLatestAssistant: Bool
    let isStreaming: Bool
    var assistantSymbol: String = "sparkles"
    var assistantAccentHex: String = "#4F46E5"
    let onRegenerate: (() -> Void)?

    @State private var copiedFull = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if message.role == .user {
                Spacer(minLength: 36)
                userBubble
                userAvatar
            } else {
                assistantAvatar
                assistantBubble
                Spacer(minLength: 24)
            }
        }
    }

    // MARK: - WeChat Style Avatars

    private var assistantAvatar: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color(hex: assistantAccentHex).gradient)
            .frame(width: 34, height: 34)
            .overlay {
                Image(systemName: assistantSymbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
            }
    }

    private var userAvatar: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color(.systemGray4))
            .frame(width: 34, height: 34)
            .overlay {
                Image(systemName: "person.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
            }
    }

    // MARK: - Bubbles

    private var userBubbleBackground: Color {
        colorScheme == .dark ? Color(hex: "#2B9E55") : Color(hex: "#95EC69")
    }

    private var userBubbleTextColor: Color {
        colorScheme == .dark ? .white : Color(hex: "#111827")
    }

    private var userBubble: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !message.attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(message.attachments) { item in
                            if let image = ImageAttachmentStore.shared.loadImage(for: item) {
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 86, height: 86)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                }
            }

            if !message.content.isEmpty {
                Text(message.content)
                    .font(.system(size: 15))
                    .foregroundStyle(userBubbleTextColor)
                    .textSelection(.enabled)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(userBubbleBackground)
                    )
            }
        }
    }

    private var assistantBubble: some View {
        VStack(alignment: .leading, spacing: 6) {
            if message.content.isEmpty && isStreaming {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("对方正在输入...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(.systemBackground))
                )
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if message.isError {
                        Label(message.content, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.red)
                    } else {
                        MarkdownContentView(
                            text: message.content,
                            isStreaming: isStreaming && isLatestAssistant
                        )
                    }

                    if !isStreaming || !isLatestAssistant {
                        HStack(spacing: 14) {
                            Button {
                                UIPasteboard.general.string = message.content
                                HapticFeedback.light()
                                copiedFull = true
                                Task { @MainActor in
                                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                                    copiedFull = false
                                }
                            } label: {
                                Label(copiedFull ? "已复制" : "复制全文", systemImage: copiedFull ? "checkmark" : "doc.on.doc")
                                    .font(.caption)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(copiedFull ? .green : .secondary)

                            if isLatestAssistant, let onRegenerate {
                                Button {
                                    onRegenerate()
                                } label: {
                                    Label("重新生成", systemImage: "arrow.clockwise")
                                        .font(.caption)
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(message.isError ? Color.red.opacity(0.08) : Color(.systemBackground))
                )
                .shadow(color: .black.opacity(colorScheme == .dark ? 0 : 0.04), radius: 2, y: 1)
            }
        }
    }
}
