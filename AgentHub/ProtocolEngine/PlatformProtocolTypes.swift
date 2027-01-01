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

/// 严格遵循 application/x-www-form-urlencoded 规范的编码器
/// 修复 Foundation URLComponents.percentEncodedQuery 不编码 + / & / = 导致请求体损坏的问题
enum ProtocolURLFormEncoder {
    private static let unreservedBytes: Set<UInt8> = {
        var set = Set<UInt8>()
        for b in UInt8(ascii: "A")...UInt8(ascii: "Z") { set.insert(b) }
        for b in UInt8(ascii: "a")...UInt8(ascii: "z") { set.insert(b) }
        for b in UInt8(ascii: "0")...UInt8(ascii: "9") { set.insert(b) }
        set.insert(UInt8(ascii: "-"))
        set.insert(UInt8(ascii: "."))
        set.insert(UInt8(ascii: "_"))
        set.insert(UInt8(ascii: "~"))
        return set
    }()

    static func encodeComponent(_ value: String) -> String {
        var out = String()
        out.reserveCapacity(value.utf8.count * 2)
        for byte in value.utf8 {
            if unreservedBytes.contains(byte) {
                out.append(Character(UnicodeScalar(byte)))
            } else if byte == UInt8(ascii: " ") {
                out.append("+")
            } else {
                out.append(String(format: "%%%02X", byte))
            }
        }
        return out
    }

    static func encode(_ pairs: [(String, String)]) -> String {
        pairs.map { "\(encodeComponent($0.0))=\(encodeComponent($0.1))" }
            .joined(separator: "&")
    }
}

/// 供 Cue / Muse 共用的单读取协程 WebSocket 缓冲器（iOS 16+ 安全，支持任意单次读取超时且绝不并发调用 ws.receive()）
actor ProtocolWSReceiver {
    enum Item: Sendable {
        case data(Data)
        case text(String)
        case closed(String)
    }

    private let ws: URLSessionWebSocketTask
    private var readerTask: Task<Void, Never>?
    private var queue: [Item] = []
    private var waiter: (id: UUID, cont: CheckedContinuation<Item?, Never>)?
    private var isClosed = false

    init(ws: URLSessionWebSocketTask) {
        self.ws = ws
    }

    func start() {
        guard readerTask == nil else { return }
        let socket = ws
        readerTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await socket.receive()
                    guard let self else { return }
                    switch message {
                    case .data(let d):
                        await self.enqueue(.data(d))
                    case .string(let s):
                        await self.enqueue(.text(s))
                    @unknown default:
                        continue
                    }
                } catch {
                    guard let self else { return }
                    await self.enqueue(.closed("WebSocket 连接已关闭：\(error.localizedDescription)"))
                    return
                }
            }
        }
    }

    private func enqueue(_ item: Item) {
        if let pending = waiter {
            waiter = nil
            pending.cont.resume(returning: item)
        } else {
            queue.append(item)
        }
    }

    private func expireWaiter(id: UUID) {
        if let pending = waiter, pending.id == id {
            waiter = nil
            pending.cont.resume(returning: nil)
        }
    }

    func next(timeoutSeconds: Double) async -> Item? {
        if !queue.isEmpty {
            return queue.removeFirst()
        }
        if isClosed {
            return .closed("WebSocket 连接已关闭")
        }
        let waiterID = UUID()
        return await withCheckedContinuation { cont in
            self.waiter = (waiterID, cont)
            let delayNs = UInt64(max(timeoutSeconds, 0.05) * 1_000_000_000)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: delayNs)
                await self?.expireWaiter(id: waiterID)
            }
        }
    }

    func close() {
        isClosed = true
        readerTask?.cancel()
        readerTask = nil
        ws.cancel(with: .normalClosure, reason: nil)
        if let pending = waiter {
            waiter = nil
            pending.cont.resume(returning: nil)
        }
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
