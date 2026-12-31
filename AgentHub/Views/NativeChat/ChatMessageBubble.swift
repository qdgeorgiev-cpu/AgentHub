import SwiftUI
import UIKit

struct ChatMessageBubble: View {
    let message: ChatMessage
    let isLatestAssistant: Bool
    let isStreaming: Bool
    let onRegenerate: (() -> Void)?

    @State private var copiedFull = false

    var body: some View {
        HStack(alignment: .top) {
            if message.role == .user {
                Spacer(minLength: 42)
                userBubble
            } else {
                assistantBubble
                Spacer(minLength: 18)
            }
        }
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
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                        }
                    }
                }
            }

            if !message.content.isEmpty {
                Text(message.content)
                    .font(.system(size: 15))
                    .foregroundStyle(.white)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.accentColor)
                    )
            }
        }
    }

    private var assistantBubble: some View {
        VStack(alignment: .leading, spacing: 8) {
            if message.content.isEmpty && isStreaming {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在生成...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                )
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if message.isError {
                        Label(message.content, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.red)
                    } else {
                        MarkdownContentView(text: message.content)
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
                .padding(13)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(message.isError ? Color.red.opacity(0.08) : Color(.secondarySystemBackground))
                )
            }
        }
    }
}
