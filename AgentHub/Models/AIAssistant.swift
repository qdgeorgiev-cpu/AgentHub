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

    // v2.0 平台多账号与原生协议字段
    var platformKind: PlatformProtocolKind
    var preferredDisplayMode: AccountChatDisplayMode
    var boundThreadID: String
    var quotaSnapshot: AccountQuotaSnapshot?

    init(
        id: UUID = UUID(),
        name: String,
        mode: AssistantMode = .web,
        urlString: String = "",
        urlSchemeString: String = "",
        symbolName: String = "sparkles",
        accentHex: String = "#4F46E5",
        userAgentMode: UserAgentMode = .mobileSafari,
        useIsolatedDataStore: Bool = true,
        customInputSelector: String = "",
        customSubmitSelector: String = "",
        isPlaceholder: Bool = false,
        settingsURLString: String = "",
        quotaURLString: String = "",
        pageZoom: Double = 1.0,
        quotaMemo: String = "",
        platformKind: PlatformProtocolKind? = nil,
        preferredDisplayMode: AccountChatDisplayMode? = nil,
        boundThreadID: String = "",
        quotaSnapshot: AccountQuotaSnapshot? = nil
    ) {
        let inferred = platformKind ?? PlatformProtocolKind.infer(from: name, urlString: urlString)
        self.id = id
        self.name = name
        self.mode = mode
        self.urlString = urlString.isEmpty ? inferred.defaultWebURL : urlString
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
        self.platformKind = inferred
        self.preferredDisplayMode = preferredDisplayMode ?? (inferred.supportsNativeChat ? .native : .web)
        self.boundThreadID = boundThreadID
        self.quotaSnapshot = quotaSnapshot
    }

    enum CodingKeys: String, CodingKey {
        case id, name, mode, urlString, urlSchemeString, symbolName, accentHex
        case userAgentMode, useIsolatedDataStore, customInputSelector, customSubmitSelector
        case isPlaceholder, settingsURLString, quotaURLString, pageZoom, quotaMemo
        case platformKind, preferredDisplayMode, boundThreadID, quotaSnapshot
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

        let inferred = PlatformProtocolKind.infer(from: name, urlString: urlString)
        platformKind = try c.decodeIfPresent(PlatformProtocolKind.self, forKey: .platformKind) ?? inferred
        preferredDisplayMode = try c.decodeIfPresent(AccountChatDisplayMode.self, forKey: .preferredDisplayMode)
            ?? (platformKind.supportsNativeChat ? .native : .web)
        boundThreadID = try c.decodeIfPresent(String.self, forKey: .boundThreadID) ?? ""
        quotaSnapshot = try c.decodeIfPresent(AccountQuotaSnapshot.self, forKey: .quotaSnapshot)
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

    /// 左侧列表和顶栏展示的紧凑额度文本
    var compactQuotaBadge: String? {
        if let snap = quotaSnapshot {
            if !snap.isLoggedIn {
                return "未登录"
            }
            if !snap.summaryText.isEmpty {
                return snap.summaryText
            }
        }
        if !quotaMemo.isEmpty {
            return quotaMemo
        }
        return nil
    }

    private static func normalizeWebURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("://") {
            return URL(string: trimmed)
        }
        return URL(string: "https://\(trimmed)")
    }

    static let legacyHeyMomoID = UUID(uuidString: "11111111-1111-4111-8111-111111111106")!

    static let harkPreset = AIAssistant(
        id: UUID(uuidString: "11111111-1111-4111-8111-111111111101") ?? UUID(),
        name: "Hark · 主号",
        mode: .web,
        urlString: "https://app.hark.com",
        symbolName: "waveform.circle.fill",
        accentHex: "#4F46E5",
        useIsolatedDataStore: true,
        settingsURLString: "https://app.hark.com",
        quotaURLString: "https://app.hark.com",
        platformKind: .hark,
        preferredDisplayMode: .native
    )

    static let musePreset = AIAssistant(
        id: UUID(uuidString: "11111111-1111-4111-8111-111111111102") ?? UUID(),
        name: "Muse · 主号",
        mode: .web,
        urlString: "https://muse.ai",
        symbolName: "sparkles",
        accentHex: "#9333EA",
        useIsolatedDataStore: true,
        settingsURLString: "https://muse.ai",
        quotaURLString: "https://muse.ai",
        platformKind: .muse,
        preferredDisplayMode: .web
    )

    static let cuePreset = AIAssistant(
        id: UUID(uuidString: "11111111-1111-4111-8111-111111111104") ?? UUID(),
        name: "Cue · 主号",
        mode: .web,
        urlString: "https://cue.im",
        symbolName: "bubble.left.and.text.bubble.right.fill",
        accentHex: "#EA580C",
        useIsolatedDataStore: true,
        settingsURLString: "https://cue.im",
        quotaURLString: "https://cue.im",
        platformKind: .cue,
        preferredDisplayMode: .native
    )

    static let geminiAgentPreset = AIAssistant(
        id: UUID(uuidString: "11111111-1111-4111-8111-111111111105") ?? UUID(),
        name: "Gemini · 主号",
        mode: .web,
        urlString: "https://gemini.google.com/app",
        symbolName: "wand.and.stars",
        accentHex: "#2563EB",
        useIsolatedDataStore: true,
        settingsURLString: "https://gemini.google.com/app",
        quotaURLString: "https://one.google.com/plans",
        platformKind: .gemini,
        preferredDisplayMode: .native
    )

    static let picklePreset = AIAssistant(
        id: UUID(uuidString: "11111111-1111-4111-8111-111111111103") ?? UUID(),
        name: "Pickle · 主号",
        mode: .web,
        urlString: "https://pickle.com",
        symbolName: "bolt.circle.fill",
        accentHex: "#16A34A",
        useIsolatedDataStore: true,
        platformKind: .pickle,
        preferredDisplayMode: .web
    )

    static let defaultPresets: [AIAssistant] = [
        geminiAgentPreset,
        harkPreset,
        cuePreset,
        musePreset,
        picklePreset
    ]

    static let availableSymbols: [String] = [
        "sparkles",
        "waveform.circle.fill",
        "bolt.circle.fill",
        "bubble.left.and.text.bubble.right.fill",
        "wand.and.stars",
        "cpu.fill",
        "brain.head.profile",
        "globe",
        "terminal.fill",
        "magnifyingglass.circle.fill",
        "star.circle.fill",
        "person.crop.circle.fill"
    ]

    static let availableColors: [String] = [
        "#4F46E5", "#9333EA", "#16A34A", "#EA580C",
        "#2563EB", "#E11D48", "#0D9488", "#CA8A04"
    ]
}
