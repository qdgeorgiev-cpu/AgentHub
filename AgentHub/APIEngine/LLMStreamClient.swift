import Foundation

enum LLMClientError: LocalizedError {
    case missingAPIKey(String)
    case invalidURL(String)
    case httpError(statusCode: Int, message: String)
    case invalidResponse
    case unsupportedModelList

    var errorDescription: String? {
        switch self {
        case .missingAPIKey(let profileName):
            return "预设「\(profileName)」尚未配置 API Key，请前往设置或点击顶部预设编辑填写。"
        case .invalidURL(let urlString):
            return "无效的 API 地址：\(urlString)"
        case .httpError(let statusCode, let message):
            return "HTTP \(statusCode)：\(message)"
        case .invalidResponse:
            return "服务器返回了无法解析的响应格式。"
        case .unsupportedModelList:
            return "当前协议暂不支持自动拉取模型列表，请手动填写模型名称。"
        }
    }
}

struct LLMRequestContext: Sendable {
    let profile: APIProfile
    let apiKey: String
    let messages: [ChatMessage]
    let systemPrompt: String
    let temperature: Double
    let maxContextRounds: Int

    /// 按上下文轮数限制裁剪历史消息（每轮约等于 1 条 user + 1 条 assistant）
    var trimmedMessages: [ChatMessage] {
        let valid = messages.filter { msg in
            !msg.isError && msg.role != .system && (!msg.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !msg.attachments.isEmpty)
        }
        let maxCount = max(2, maxContextRounds * 2)
        if valid.count <= maxCount {
            return valid
        }
        return Array(valid.suffix(maxCount))
    }
}

enum LLMStreamRouter {
    static func streamChat(context: LLMRequestContext) -> AsyncThrowingStream<String, Error> {
        let trimmedKey = context.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            return AsyncThrowingStream { continuation in
                continuation.finish(throwing: LLMClientError.missingAPIKey(context.profile.name))
            }
        }

        switch context.profile.provider {
        case .openAICompatible:
            return OpenAIClient.streamChat(context: context)
        case .anthropicClaude:
            return ClaudeClient.streamChat(context: context)
        case .googleGemini:
            return GeminiClient.streamChat(context: context)
        }
    }

    static func fetchModels(profile: APIProfile, apiKey: String) async throws -> [String] {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw LLMClientError.missingAPIKey(profile.name)
        }
        switch profile.provider {
        case .openAICompatible:
            return try await OpenAIClient.fetchModels(baseURL: profile.normalizedBaseURL, apiKey: trimmedKey)
        case .anthropicClaude, .googleGemini:
            throw LLMClientError.unsupportedModelList
        }
    }
}
