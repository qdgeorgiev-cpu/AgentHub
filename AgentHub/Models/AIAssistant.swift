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
        isPlaceholder: Bool = false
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
    }

    var resolvedWebURL: URL? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("://") {
            return URL(string: trimmed)
        }
        return URL(string: "https://\(trimmed)")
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
        )
    ]

    static let availableSymbols: [String] = [
        "sparkles",
        "waveform.circle.fill",
        "bolt.circle.fill",
        "bubble.left.and.text.bubble.right.fill",
        "cpu.fill",
        "brain.head.profile",
        "globe",
        "wand.and.stars",
        "terminal.fill",
        "magnifyingglass.circle.fill",
        "doc.text.magnifyingglass",
        "star.circle.fill"
    ]

    static let availableColors: [String] = [
        "#4F46E5", "#9333EA", "#16A34A", "#EA580C",
        "#0284C7", "#E11D48", "#0D9488", "#CA8A04"
    ]
}
