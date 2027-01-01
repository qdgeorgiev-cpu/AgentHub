import Foundation

enum PlatformProtocolKind: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case hark
    case muse
    case cue
    case gemini
    case pickle
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .hark: return "Hark"
        case .muse: return "Muse · Meta"
        case .cue: return "Cue · Manus"
        case .gemini: return "Gemini"
        case .pickle: return "Pickle"
        case .custom: return "自定义网页"
        }
    }

    var shortName: String {
        switch self {
        case .hark: return "Hark"
        case .muse: return "Muse"
        case .cue: return "Cue"
        case .gemini: return "Gemini"
        case .pickle: return "Pickle"
        case .custom: return "自定义"
        }
    }

    var defaultWebURL: String {
        switch self {
        case .hark: return "https://app.hark.com"
        case .muse: return "https://muse.ai"
        case .cue: return "https://cue.im"
        case .gemini: return "https://gemini.google.com/app"
        case .pickle: return "https://pickle.com"
        case .custom: return ""
        }
    }

    var defaultSymbol: String {
        switch self {
        case .hark: return "waveform.circle.fill"
        case .muse: return "sparkles"
        case .cue: return "bubble.left.and.text.bubble.right.fill"
        case .gemini: return "wand.and.stars"
        case .pickle: return "bolt.circle.fill"
        case .custom: return "globe"
        }
    }

    var defaultAccentHex: String {
        switch self {
        case .hark: return "#4F46E5"
        case .muse: return "#9333EA"
        case .cue: return "#EA580C"
        case .gemini: return "#2563EB"
        case .pickle: return "#16A34A"
        case .custom: return "#0D9488"
        }
    }

    /// 默认支持原生协议直连与多账号的核心平台列表
    static let activePlatforms: [PlatformProtocolKind] = [.gemini, .hark, .cue, .muse]

    /// 账号编辑器中可选的平台类型（不含已下线的 Pickle）
    static let pickerPlatforms: [PlatformProtocolKind] = [.gemini, .hark, .cue, .muse, .custom]

    /// 是否支持纯原生 Swift 协议聊天直连
    var supportsNativeChat: Bool {
        switch self {
        case .hark, .muse, .cue, .gemini:
            return true
        case .pickle, .custom:
            return false
        }
    }

    /// 是否支持精确原生额度/会话接口拉取
    var supportsNativeQuota: Bool {
        switch self {
        case .hark, .muse, .cue, .gemini:
            return true
        case .pickle, .custom:
            return false
        }
    }

    /// 用于导出与导入 Cookie 的匹配域名关键词
    var cookieDomains: [String] {
        switch self {
        case .hark: return ["hark.com"]
        case .muse: return ["muse.ai", "meta.ai", "metaaivm.com"]
        case .cue: return ["cue.im", "manus.im"]
        case .gemini: return ["google.com", "gemini.google.com"]
        case .pickle: return ["pickle.com"]
        case .custom: return []
        }
    }

    static func infer(from name: String, urlString: String) -> PlatformProtocolKind {
        let combined = "\(name) \(urlString)".lowercased()
        if combined.contains("hark") { return .hark }
        if combined.contains("muse") { return .muse }
        if combined.contains("cue") || combined.contains("manus") { return .cue }
        if combined.contains("gemini") { return .gemini }
        if combined.contains("pickle") { return .pickle }
        return .custom
    }
}

enum AccountChatDisplayMode: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case native
    case web

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .native: return "原生聊天"
        case .web: return "网页窗口"
        }
    }
}

struct AccountQuotaSnapshot: Codable, Hashable, Sendable {
    var isLoggedIn: Bool
    var email: String?
    var displayName: String?
    var summaryText: String
    var remainingPercent: Int?

    var primaryLabel: String?
    var primaryValue: String?
    var primarySubtext: String?
    var primaryUsedPercent: Int?

    var secondaryLabel: String?
    var secondaryValue: String?
    var secondarySubtext: String?
    var secondaryUsedPercent: Int?

    var statusNote: String?
    var updatedAt: Date

    init(
        isLoggedIn: Bool,
        email: String? = nil,
        displayName: String? = nil,
        summaryText: String,
        remainingPercent: Int? = nil,
        primaryLabel: String? = nil,
        primaryValue: String? = nil,
        primarySubtext: String? = nil,
        primaryUsedPercent: Int? = nil,
        secondaryLabel: String? = nil,
        secondaryValue: String? = nil,
        secondarySubtext: String? = nil,
        secondaryUsedPercent: Int? = nil,
        statusNote: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.isLoggedIn = isLoggedIn
        self.email = email
        self.displayName = displayName
        self.summaryText = summaryText
        self.remainingPercent = remainingPercent
        self.primaryLabel = primaryLabel
        self.primaryValue = primaryValue
        self.primarySubtext = primarySubtext
        self.primaryUsedPercent = primaryUsedPercent
        self.secondaryLabel = secondaryLabel
        self.secondaryValue = secondaryValue
        self.secondarySubtext = secondarySubtext
        self.secondaryUsedPercent = secondaryUsedPercent
        self.statusNote = statusNote
        self.updatedAt = updatedAt
    }
}
