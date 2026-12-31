import Foundation

enum AssistantMode: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case web
    case urlScheme

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .web:
            return "Web 嵌入式"
        case .urlScheme:
            return "App 快捷跳转"
        }
    }
}

enum UserAgentMode: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case mobileSafari
    case desktopSafari

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .mobileSafari:
            return "移动版 Safari"
        case .desktopSafari:
            return "桌面版 Safari"
        }
    }
}

struct AIAssistant: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var mode: AssistantMode
    var urlString: String
    var urlSchemeString: String
    var symbolName: String
    var accentHex: String
    var userAgentMode: UserAgentMode
    var useIsolatedDataStore: Bool
    var customInputSelector: String
    var customSubmitSelector: String
    var isPlaceholder: Bool
    var settingsURLString: String
    var quotaURLString: String
    var pageZoom: Double
    var quotaMemo: String

    init(
        id: UUID = UUID(),
        name: String,
        mode: AssistantMode = .web,
        urlString: String = "",
        urlSchemeString: String = "",
        symbolName: String = "sparkles",
        accentHex: String = "#4F46E5",
        userAgentMode: UserAgentMode = .mobileSafari,
        useIsolatedDataStore: Bool = false,
        customInputSelector: String = "",
        customSubmitSelector: String = "",
        isPlaceholder: Bool = false,
        settingsURLString: String = "",
        quotaURLString: String = "",
        pageZoom: Double = 1.0,
        quotaMemo: String = ""
    ) {
        self.id = id
        self.name = name
        self.mode = mode
        self.urlString = urlString
        self.urlSchemeString = urlSchemeString
        self.symbolName = symbolName
        self.accentHex = accentHex
        self.userAgentMode = userAgentMode
        self.useIsolatedDataStore = useIsolatedDataStore
        self.customInputSelector = customInputSelector
        self.customSubmitSelector = customSubmitSelector
        self.isPlaceholder = isPlaceholder
        self.settingsURLString = settingsURLString
        self.quotaURLString = quotaURLString
        self.pageZoom = pageZoom
        self.quotaMemo = quotaMemo
    }

    /// 兼容旧版 assistants.json 反序列化（新增字段缺省时自动给默认值）
    enum CodingKeys: String, CodingKey {
        case id, name, mode, urlString, urlSchemeString, symbolName, accentHex
        case userAgentMode, useIsolatedDataStore, customInputSelector, customSubmitSelector
        case isPlaceholder, settingsURLString, quotaURLString, pageZoom, quotaMemo
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        mode = try c.decodeIfPresent(AssistantMode.self, forKey: .mode) ?? .web
        urlString = try c.decodeIfPresent(String.self, forKey: .urlString) ?? ""
        urlSchemeString = try c.decodeIfPresent(String.self, forKey: .urlSchemeString) ?? ""
        symbolName = try c.decodeIfPresent(String.self, forKey: .symbolName) ?? "sparkles"
        accentHex = try c.decodeIfPresent(String.self, forKey: .accentHex) ?? "#4F46E5"
        userAgentMode = try c.decodeIfPresent(UserAgentMode.self, forKey: .userAgentMode) ?? .mobileSafari
        useIsolatedDataStore = try c.decodeIfPresent(Bool.self, forKey: .useIsolatedDataStore) ?? false
        customInputSelector = try c.decodeIfPresent(String.self, forKey: .customInputSelector) ?? ""
        customSubmitSelector = try c.decodeIfPresent(String.self, forKey: .customSubmitSelector) ?? ""
        isPlaceholder = try c.decodeIfPresent(Bool.self, forKey: .isPlaceholder) ?? false
        settingsURLString = try c.decodeIfPresent(String.self, forKey: .settingsURLString) ?? ""
        quotaURLString = try c.decodeIfPresent(String.self, forKey: .quotaURLString) ?? ""
        pageZoom = try c.decodeIfPresent(Double.self, forKey: .pageZoom) ?? 1.0
        quotaMemo = try c.decodeIfPresent(String.self, forKey: .quotaMemo) ?? ""
    }

    var resolvedWebURL: URL? {
        Self.normalizeWebURL(urlString)
    }

    var resolvedSettingsURL: URL? {
        Self.normalizeWebURL(settingsURLString)
    }

    var resolvedQuotaURL: URL? {
        Self.normalizeWebURL(quotaURLString)
    }

    var resolvedSchemeURL: URL? {
        let trimmed = urlSchemeString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed)
    }

    var needsSetup: Bool {
        switch mode {
        case .web:
            return resolvedWebURL == nil
        case .urlScheme:
            return resolvedSchemeURL == nil
        }
    }

    private static func normalizeWebURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("://") {
            return URL(string: trimmed)
        }
        return URL(string: "https://\(trimmed)")
    }

    static let geminiAgentPreset = AIAssistant(
        id: UUID(uuidString: "11111111-1111-4111-8111-111111111105") ?? UUID(),
        name: "Gemini Agent",
        mode: .web,
        urlString: "https://gemini.google.com",
        urlSchemeString: "",
        symbolName: "wand.and.stars",
        accentHex: "#2563EB",
        userAgentMode: .mobileSafari,
        useIsolatedDataStore: false,
        settingsURLString: "https://gemini.google.com/app",
        quotaURLString: "https://one.google.com/plans",
        pageZoom: 1.0,
        quotaMemo: ""
    )

    static let heyMomoPreset = AIAssistant(
        id: UUID(uuidString: "11111111-1111-4111-8111-111111111106") ?? UUID(),
        name: "Hey Momo",
        mode: .web,
        urlString: "https://hey-momo.com",
        urlSchemeString: "",
        symbolName: "heart.circle.fill",
        accentHex: "#E11D48",
        userAgentMode: .mobileSafari,
        useIsolatedDataStore: false,
        settingsURLString: "https://hey-momo.com",
        quotaURLString: "https://hey-momo.com",
        pageZoom: 1.0,
        quotaMemo: ""
    )

    static let defaultPresets: [AIAssistant] = [
        AIAssistant(
            id: UUID(uuidString: "11111111-1111-4111-8111-111111111101") ?? UUID(),
            name: "Hark",
            mode: .web,
            urlString: "https://www.hark.com",
            urlSchemeString: "",
            symbolName: "waveform.circle.fill",
            accentHex: "#4F46E5",
            userAgentMode: .mobileSafari,
            useIsolatedDataStore: false
        ),
        AIAssistant(
            id: UUID(uuidString: "11111111-1111-4111-8111-111111111102") ?? UUID(),
            name: "Muse",
            mode: .web,
            urlString: "https://muse.ai",
            urlSchemeString: "",
            symbolName: "sparkles",
            accentHex: "#9333EA",
            userAgentMode: .mobileSafari,
            useIsolatedDataStore: false
        ),
        AIAssistant(
            id: UUID(uuidString: "11111111-1111-4111-8111-111111111103") ?? UUID(),
            name: "Pickle",
            mode: .web,
            urlString: "https://pickle.com",
            urlSchemeString: "",
            symbolName: "bolt.circle.fill",
            accentHex: "#16A34A",
            userAgentMode: .mobileSafari,
            useIsolatedDataStore: false
        ),
        AIAssistant(
            id: UUID(uuidString: "11111111-1111-4111-8111-111111111104") ?? UUID(),
            name: "Cue",
            mode: .web,
            urlString: "",
            urlSchemeString: "",
            symbolName: "bubble.left.and.text.bubble.right.fill",
            accentHex: "#EA580C",
            userAgentMode: .mobileSafari,
            useIsolatedDataStore: false,
            isPlaceholder: true
        ),
        geminiAgentPreset,
        heyMomoPreset
    ]

    static let availableSymbols: [String] = [
        "sparkles",
        "waveform.circle.fill",
        "bolt.circle.fill",
        "bubble.left.and.text.bubble.right.fill",
        "wand.and.stars",
        "heart.circle.fill",
        "cpu.fill",
        "brain.head.profile",
        "globe",
        "terminal.fill",
        "magnifyingglass.circle.fill",
        "star.circle.fill"
    ]

    static let availableColors: [String] = [
        "#4F46E5", "#9333EA", "#16A34A", "#EA580C",
        "#2563EB", "#E11D48", "#0D9488", "#CA8A04"
    ]
}
