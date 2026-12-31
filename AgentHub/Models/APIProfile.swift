import Foundation

enum APIProviderType: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case openAICompatible
    case anthropicClaude
    case googleGemini

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .openAICompatible:
            return "OpenAI 及兼容协议"
        case .anthropicClaude:
            return "Anthropic Claude 原生"
        case .googleGemini:
            return "Google Gemini 原生"
        }
    }

    var shortName: String {
        switch self {
        case .openAICompatible:
            return "OpenAI"
        case .anthropicClaude:
            return "Claude"
        case .googleGemini:
            return "Gemini"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .openAICompatible:
            return "https://api.openai.com/v1"
        case .anthropicClaude:
            return "https://api.anthropic.com"
        case .googleGemini:
            return "https://generativelanguage.googleapis.com"
        }
    }

    var defaultModelName: String {
        switch self {
        case .openAICompatible:
            return "gpt-4o-mini"
        case .anthropicClaude:
            return "claude-sonnet-4-20250514"
        case .googleGemini:
            return "gemini-2.5-flash"
        }
    }

    var symbolName: String {
        switch self {
        case .openAICompatible:
            return "circle.hexagongrid.fill"
        case .anthropicClaude:
            return "sun.max.fill"
        case .googleGemini:
            return "sparkles"
        }
    }

    var supportsModelFetch: Bool {
        self == .openAICompatible
    }
}

struct APIProfile: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var provider: APIProviderType
    var baseURL: String
    var modelName: String
    var systemPrompt: String
    var temperature: Double
    var maxContextRounds: Int
    var accentHex: String

    init(
        id: UUID = UUID(),
        name: String,
        provider: APIProviderType,
        baseURL: String? = nil,
        modelName: String? = nil,
        systemPrompt: String = "你是一个专业、简洁、乐于助人的 AI 助手。",
        temperature: Double = 0.7,
        maxContextRounds: Int = 12,
        accentHex: String = "#0284C7"
    ) {
        self.id = id
        self.name = name
        self.provider = provider
        self.baseURL = baseURL ?? provider.defaultBaseURL
        self.modelName = modelName ?? provider.defaultModelName
        self.systemPrompt = systemPrompt
        self.temperature = temperature
        self.maxContextRounds = maxContextRounds
        self.accentHex = accentHex
    }

    var normalizedBaseURL: String {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed.isEmpty ? provider.defaultBaseURL : trimmed
    }

    static let defaultProfiles: [APIProfile] = [
        APIProfile(
            id: UUID(uuidString: "22222222-2222-4222-8222-222222222201") ?? UUID(),
            name: "OpenAI / 中转",
            provider: .openAICompatible,
            baseURL: "https://api.openai.com/v1",
            modelName: "gpt-4o-mini",
            accentHex: "#10A37F"
        ),
        APIProfile(
            id: UUID(uuidString: "22222222-2222-4222-8222-222222222202") ?? UUID(),
            name: "写代码 Claude",
            provider: .anthropicClaude,
            baseURL: "https://api.anthropic.com",
            modelName: "claude-sonnet-4-20250514",
            accentHex: "#D97706"
        ),
        APIProfile(
            id: UUID(uuidString: "22222222-2222-4222-8222-222222222203") ?? UUID(),
            name: "日常 Gemini",
            provider: .googleGemini,
            baseURL: "https://generativelanguage.googleapis.com",
            modelName: "gemini-2.5-flash",
            accentHex: "#2563EB"
        )
    ]
}
