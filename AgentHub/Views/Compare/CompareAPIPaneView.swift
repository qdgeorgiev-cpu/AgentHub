import SwiftUI
import UIKit

struct CompareAPIPaneView: View {
    let profile: APIProfile
    let messages: [ChatMessage]
    let isStreaming: Bool
    let hasAPIKey: Bool
    let onStop: () -> Void
    let onClear: () -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if messages.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: profile.provider.symbolName)
                                .font(.title2)
                                .foregroundStyle(Color(hex: profile.accentHex))
                            Text("\(profile.name) · \(profile.modelName)")
                                .font(.subheadline.weight(.semibold))
                            if hasAPIKey {
                                Text("在底部统一广播栏输入问题后，将实时流式输出回复。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            } else {
                                Label("尚未配置 API Key，请先在「API 对话」或「设置」中填入密钥。", systemImage: "key.fill")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                    .multilineTextAlignment(.center)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 30)
                        .padding(.horizontal, 16)
                    } else {
                        ForEach(messages) { msg in
                            if msg.role == .user {
                                HStack {
                                    Spacer(minLength: 24)
                                    Text(msg.content)
                                        .font(.footnote)
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(
                                            RoundedRectangle(cornerRadius: 12)
                                                .fill(Color(hex: profile.accentHex))
                                        )
                                }
                                .id(msg.id)
                            } else {
                                VStack(alignment: .leading, spacing: 6) {
                                    if msg.content.isEmpty && isStreaming {
                                        HStack(spacing: 6) {
                                            ProgressView().controlSize(.mini)
                                            Text("流式生成中...")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    } else if msg.isError {
                                        Label(msg.content, systemImage: "exclamationmark.triangle.fill")
                                            .font(.caption)
                                            .foregroundStyle(.red)
                                    } else {
                                        MarkdownContentView(text: msg.content, fontSize: 13.5)
                                    }

                                    if !msg.content.isEmpty && !isStreaming {
                                        Button {
                                            UIPasteboard.general.string = msg.content
                                            HapticFeedback.light()
                                        } label: {
                                            Label("复制", systemImage: "doc.on.doc")
                                                .font(.caption2)
                                        }
                                        .buttonStyle(.plain)
                                        .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 12)
                                        .fill(Color(.secondarySystemBackground))
                                )
                                .id(msg.id)
                            }
                        }
                    }

                    Color.clear
                        .frame(height: 1)
                        .id("compare-api-bottom")
                }
                .padding(10)
            }
            .onChange(of: messages.last?.content ?? "") { _ in
                proxy.scrollTo("compare-api-bottom", anchor: .bottom)
            }
        }
        .background(Color(.systemBackground))
    }
}
