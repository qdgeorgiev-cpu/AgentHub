import Foundation

enum PlatformProtocolOutcome<Value: Sendable>: Sendable {
    case ok(Value)
    case needsAuth(String)
    case fallbackWebView(String)
}

struct PlatformProtocolReply: Sendable {
    let text: String
    let boundThreadID: String?
}

enum ProtocolDateHelper {
    static func formatResetCountdown(isoString: String?) -> String? {
        guard let raw = isoString?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }

        let formatterWithFrac = ISO8601DateFormatter()
        formatterWithFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let formatterBasic = ISO8601DateFormatter()
        formatterBasic.formatOptions = [.withInternetDateTime]

        guard let targetDate = formatterWithFrac.date(from: raw) ?? formatterBasic.date(from: raw) else {
            return nil
        }

        let diff = Int(targetDate.timeIntervalSinceNow)
        if diff <= 60 {
            return "即将重置"
        }
        let mins = (diff + 59) / 60
        if mins < 60 {
            return "约 \(mins) 分钟后重置"
        }
        let hours = mins / 60
        if hours < 24 {
            let rem = mins % 60
            return rem == 0 ? "约 \(hours) 小时后重置" : "约 \(hours)小时\(rem)分 后重置"
        }
        let days = (hours + 11) / 24
        return "约 \(days) 天后重置"
    }

    static func looksLikeHTMLChallenge(statusCode: Int, body: String) -> Bool {
        let lower = body.prefix(600).lowercased()
        if lower.contains("<!doctype html") || lower.contains("<html") {
            if statusCode == 403 || statusCode == 503 || lower.contains("cloudflare") || lower.contains("just a moment") {
                return true
            }
        }
        return false
    }
}

enum PlatformProtocolRouter {
    static let desktopChromeUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    static func fetchStatusAndQuota(
        for assistant: AIAssistant,
        cookieHeader: String
    ) async -> PlatformProtocolOutcome<AccountQuotaSnapshot> {
        switch assistant.platformKind {
        case .hark:
            return await HarkProtocolClient.fetchStatusAndQuota(cookieHeader: cookieHeader)
        case .cue:
            return await CueProtocolClient.fetchStatusAndQuota(cookieHeader: cookieHeader)
        case .gemini:
            return await GeminiProtocolClient.fetchStatusAndQuota(
                accountID: assistant.id,
                cookieHeader: cookieHeader
            )
        case .muse:
            return await MuseProtocolClient.fetchStatusAndQuota(cookieHeader: cookieHeader)
        case .pickle, .custom:
            return .fallbackWebView("该平台暂未提供原生额度协议，请在网页窗口中查看。")
        }
    }

    static func sendMessage(
        prompt: String,
        assistant: AIAssistant,
        cookieHeader: String,
        onProgress: @escaping @Sendable (String) -> Void
    ) async -> PlatformProtocolOutcome<PlatformProtocolReply> {
        switch assistant.platformKind {
        case .hark:
            return await HarkProtocolClient.sendMessage(
                prompt: prompt,
                boundConversationID: assistant.boundThreadID,
                cookieHeader: cookieHeader,
                onProgress: onProgress
            )
        case .cue:
            return await CueProtocolClient.sendMessage(
                prompt: prompt,
                boundSessionUID: assistant.boundThreadID,
                cookieHeader: cookieHeader,
                onProgress: onProgress
            )
        case .gemini:
            return await GeminiProtocolClient.sendMessage(
                prompt: prompt,
                accountID: assistant.id,
                boundThreadState: assistant.boundThreadID,
                cookieHeader: cookieHeader,
                onProgress: onProgress
            )
        case .muse:
            return await MuseProtocolClient.sendMessage(
                prompt: prompt,
                boundSessionID: assistant.boundThreadID,
                cookieHeader: cookieHeader,
                onProgress: onProgress
            )
        case .pickle, .custom:
            return .fallbackWebView("该平台请使用「网页窗口」进行对话。")
        }
    }
}
