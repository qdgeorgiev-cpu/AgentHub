import SwiftUI
import UIKit

struct APIUsageInspectorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let profile: APIProfile
    @ObservedObject var chatVM: NativeChatViewModel
    let onEditProfile: () -> Void

    var body: some View {
        let stats = computeLocalStats()

        NavigationStack {
            Form {
                Section("本地用量与估算额度统计") {
                    LabeledContent("所属会话数", value: "\(stats.sessionCount) 个")
                    LabeledContent("累计消息数", value: "\(stats.messageCount) 条")
                    LabeledContent("估算已用 Tokens", value: formatTokens(stats.estimatedTokens))
                    LabeledContent("API Key 状态", value: chatVM.hasAPIKey(for: profile.id) ? "已加密存储" : "未填写")
                }

                Section {
                    if let consoleURL = officialUsageURL(for: profile) {
                        Button {
                            UIApplication.shared.open(consoleURL)
                        } label: {
                            Label("在 Safari 查看官方实时余额 / 额度控制台", systemImage: "safari")
                        }
                    }
                } header: {
                    Text("官方实时额度查询")
                } footer: {
                    Text("由于各大厂商 API 余额接口权限各不相同，点击上方按钮可一键直达官方控制台查看精确剩余额度与账单。")
                }

                Section("当前预设全部参数选项") {
                    LabeledContent("接口协议", value: profile.provider.displayName)
                    LabeledContent("Base URL", value: profile.normalizedBaseURL)
                    LabeledContent("Model", value: profile.modelName)
                    LabeledContent("Temperature", value: String(format: "%.2f", chatVM.effectiveTemperature))
                    LabeledContent("上下文轮数", value: "\(chatVM.effectiveMaxContextRounds) 轮")

                    VStack(alignment: .leading, spacing: 4) {
                        Text("System Prompt")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(chatVM.effectiveSystemPrompt.isEmpty ? "（未设置）" : chatVM.effectiveSystemPrompt)
                            .font(.footnote)
                    }

                    Button {
                        dismiss()
                        onEditProfile()
                    } label: {
                        Label("编辑全部 API 设置与模型列表", systemImage: "slider.horizontal.3")
                    }
                }
            }
            .navigationTitle("\(profile.name) · 设置与额度")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func computeLocalStats() -> (sessionCount: Int, messageCount: Int, estimatedTokens: Int) {
        let matchingSummaries = chatVM.sessionSummaries.filter { $0.profileID == profile.id }
        var totalMessages = 0
        var totalChars = 0

        for summary in matchingSummaries {
            if summary.id == chatVM.currentSession.id {
                totalMessages += chatVM.currentSession.messages.count
                totalChars += chatVM.currentSession.messages.reduce(0) { $0 + $1.content.count }
            } else if let session = JSONFileStore.shared.loadSession(id: summary.id) {
                totalMessages += session.messages.count
                totalChars += session.messages.reduce(0) { $0 + $1.content.count }
            }
        }

        // 中英文混合粗略估算：约 1.8 字符 ≈ 1 Token
        let estimated = max(0, Int(Double(totalChars) / 1.8))
        return (matchingSummaries.count, totalMessages, estimated)
    }

    private func formatTokens(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.2fM", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000.0)
        }
        return "\(count)"
    }

    private func officialUsageURL(for profile: APIProfile) -> URL? {
        switch profile.provider {
        case .openAICompatible:
            let base = profile.normalizedBaseURL.lowercased()
            if base.contains("deepseek") {
                return URL(string: "https://platform.deepseek.com/usage")
            }
            if base.contains("openrouter") {
                return URL(string: "https://openrouter.ai/credits")
            }
            return URL(string: "https://platform.openai.com/usage")
        case .anthropicClaude:
            return URL(string: "https://console.anthropic.com/settings/billing")
        case .googleGemini:
            return URL(string: "https://aistudio.google.com/app/usage")
        }
    }
}
