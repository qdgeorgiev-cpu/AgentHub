import Foundation

/// Hark 原生协议客户端（基于 https://app.hark.com/api）：
/// - 会话与账号信息：GET /api/auth/get-session & /api/profile
/// - 实时额度与重置倒计时：GET /api/billing/summary
/// - 原生对话与流式轮询：GET /api/conversations/main -> POST /api/messages/send -> GET /api/sync/poll
enum HarkProtocolClient {
    private static let apiBase = "https://app.hark.com/api"

    private static func makeRequest(url: URL, method: String = "GET", cookieHeader: String) -> URLRequest {
        var req = URLRequest(url: url, timeoutInterval: 35)
        req.httpMethod = method
        req.networkServiceType = .responsiveData
        req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        req.setValue("https://app.hark.com", forHTTPHeaderField: "Origin")
        req.setValue("https://app.hark.com/", forHTTPHeaderField: "Referer")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(PlatformProtocolRouter.desktopChromeUA, forHTTPHeaderField: "User-Agent")
        return req
    }

    // MARK: - Status & Exact Quota

    static func fetchStatusAndQuota(cookieHeader: String) async -> PlatformProtocolOutcome<AccountQuotaSnapshot> {
        let cleanCookie = cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanCookie.isEmpty else {
            return .needsAuth("尚未登录 Hark，请切到「网页窗口」登录或点击「导入 Cookie」。")
        }

        guard let sessionURL = URL(string: "\(apiBase)/auth/get-session") else {
            return .fallbackWebView("Hark 会话地址无效")
        }

        do {
            let (sessData, sessResp) = try await APINetworkSession.streaming.data(
                for: makeRequest(url: sessionURL, cookieHeader: cleanCookie)
            )
            guard let http = sessResp as? HTTPURLResponse else {
                return .fallbackWebView("Hark 会话响应异常")
            }
            let sessText = String(data: sessData, encoding: .utf8) ?? ""
            if ProtocolDateHelper.looksLikeHTMLChallenge(statusCode: http.statusCode, body: sessText) {
                return .fallbackWebView("Hark 触发了网络风控校验 (HTTP \(http.statusCode))，请切到网页窗口通过验证。")
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return .needsAuth("Hark 登录态已过期，请重新登录或导入最新 Cookie。")
            }
            guard (200...299).contains(http.statusCode) else {
                return .fallbackWebView("Hark 接口返回 HTTP \(http.statusCode)")
            }

            let trimmed = sessText.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == "null" {
                return .needsAuth("Hark 当前未登录")
            }

            guard let sessJSON = try? JSONSerialization.jsonObject(with: sessData) as? [String: Any],
                  (sessJSON["user"] != nil || sessJSON["session"] != nil) else {
                return .needsAuth("Hark 登录会话无效")
            }

            let userObj = sessJSON["user"] as? [String: Any]
            var email = (userObj?["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            var name = (userObj?["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

            // 拉取详细 Profile 补充邮箱/昵称
            if email == nil, let profURL = URL(string: "\(apiBase)/profile") {
                if let (profData, profResp) = try? await APINetworkSession.streaming.data(
                    for: makeRequest(url: profURL, cookieHeader: cleanCookie)
                ), let pHttp = profResp as? HTTPURLResponse, (200...299).contains(pHttp.statusCode),
                   let profJSON = try? JSONSerialization.jsonObject(with: profData) as? [String: Any] {
                    email = (profJSON["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    if name == nil {
                        name = (profJSON["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
            }

            // 拉取实时额度 /api/billing/summary
            if let billURL = URL(string: "\(apiBase)/billing/summary") {
                let (billData, billResp) = try await APINetworkSession.streaming.data(
                    for: makeRequest(url: billURL, cookieHeader: cleanCookie)
                )
                if let bHttp = billResp as? HTTPURLResponse, (200...299).contains(bHttp.statusCode),
                   let billJSON = try? JSONSerialization.jsonObject(with: billData) as? [String: Any],
                   var snapshot = parseBillingSummary(billJSON, email: email, name: name) {
                    snapshot.updatedAt = Date()
                    return .ok(snapshot)
                }
            }

            return .ok(
                AccountQuotaSnapshot(
                    isLoggedIn: true,
                    email: email,
                    displayName: name,
                    summaryText: "已登录",
                    statusNote: "未读取到详细额度字段"
                )
            )
        } catch {
            return .fallbackWebView("请求 Hark 状态失败：\(error.localizedDescription)")
        }
    }

    private static func parseBillingSummary(
        _ root: [String: Any],
        email: String?,
        name: String?
    ) -> AccountQuotaSnapshot? {
        let metersObj: [String: Any]? = {
            if let m = root["meters"] as? [String: Any] {
                return (m["harkTokens"] as? [String: Any]) ?? m
            }
            if let ht = root["harkTokens"] as? [String: Any] {
                return ht
            }
            if root["dailyLimit"] != nil || root["poolLimit"] != nil {
                return root
            }
            return nil
        }()

        guard let meters = metersObj else { return nil }

        let dailyLimit = numberValue(meters["dailyLimit"]).flatMap { $0 > 0 ? $0 : nil }
        let dailyUsed = numberValue(meters["dailyUsed"])
        let poolLimit = numberValue(meters["poolLimit"]).flatMap { $0 > 0 ? $0 : nil }
        let poolUsed = numberValue(meters["poolUsed"])

        let rawPlan: String = {
            if let planObj = root["plan"] as? [String: Any], let n = planObj["name"] as? String {
                return n
            }
            if let pn = root["planName"] as? String { return pn }
            if let p = root["plan"] as? String { return p }
            return ""
        }().trimmingCharacters(in: .whitespacesAndNewlines)

        let shortPlan = rawPlan.lowercased().hasPrefix("hark ")
            ? String(rawPlan.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            : rawPlan

        let dailyPct: Int? = {
            guard let lim = dailyLimit, let used = dailyUsed else { return nil }
            return Int(min(max((used / lim) * 100.0, 0), 100).rounded())
        }()

        let monthlyPct: Int? = {
            guard let lim = poolLimit, let used = poolUsed else { return nil }
            return Int(min(max((used / lim) * 100.0, 0), 100).rounded())
        }()

        let dailyReset = ProtocolDateHelper.formatResetCountdown(isoString: meters["dailyResetsAt"] as? String)
        let poolReset = ProtocolDateHelper.formatResetCountdown(isoString: meters["poolResetsAt"] as? String)

        if let dp = dailyPct {
            let remaining = max(0, 100 - dp)
            let planLabel = shortPlan.isEmpty ? "每日额度" : "\(shortPlan) · 每日"
            return AccountQuotaSnapshot(
                isLoggedIn: true,
                email: email,
                displayName: name,
                summaryText: "余 \(remaining)%",
                remainingPercent: remaining,
                primaryLabel: planLabel,
                primaryValue: "已用 \(dp)%（剩余 \(remaining)%）",
                primarySubtext: dailyReset,
                primaryUsedPercent: dp,
                secondaryLabel: monthlyPct != nil ? "每月池额度" : nil,
                secondaryValue: monthlyPct.map { "已用 \($0)%（剩余 \(max(0, 100 - $0))%）" },
                secondarySubtext: monthlyPct != nil ? poolReset : nil,
                secondaryUsedPercent: monthlyPct
            )
        }

        if let mp = monthlyPct {
            let remaining = max(0, 100 - mp)
            let planLabel = shortPlan.isEmpty ? "每月额度" : "\(shortPlan) · 每月"
            return AccountQuotaSnapshot(
                isLoggedIn: true,
                email: email,
                displayName: name,
                summaryText: "余 \(remaining)%",
                remainingPercent: remaining,
                primaryLabel: planLabel,
                primaryValue: "已用 \(mp)%（剩余 \(remaining)%）",
                primarySubtext: poolReset,
                primaryUsedPercent: mp
            )
        }

        return nil
    }

    // MARK: - Native Chat Send + Poll Streaming

    private struct MsgState {
        var id: String
        var role: String
        var content: String
        var isStreaming: Bool
        var jobStatus: String
        var error: String?
    }

    static func sendMessage(
        prompt: String,
        boundConversationID: String,
        cookieHeader: String,
        onProgress: @escaping @Sendable (String) -> Void
    ) async -> PlatformProtocolOutcome<PlatformProtocolReply> {
        let cleanCookie = cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanCookie.isEmpty else {
            return .needsAuth("缺少 Hark 登录态，请先登录或导入 Cookie。")
        }

        let tz = TimeZone.current.identifier
        var cid = boundConversationID.trimmingCharacters(in: .whitespacesAndNewlines)
        if cid.isEmpty {
            switch await fetchMainConversationID(cookieHeader: cleanCookie, timezone: tz) {
            case .ok(let mainCID):
                cid = mainCID
            case .needsAuth(let msg):
                return .needsAuth(msg)
            case .fallbackWebView(let msg):
                return .fallbackWebView(msg)
            }
        }

        let managerID = UUID().uuidString.lowercased()
        var messages: [String: MsgState] = [:]
        var beforeIDs = Set<String>()

        // 预轮询记录已有消息 ID
        if let preFrames = try? await pollFrames(cid: cid, managerID: managerID, cookieHeader: cleanCookie) {
            for frame in preFrames {
                applyFrame(frame, into: &messages)
            }
            beforeIDs = Set(messages.keys)
        }

        let responseMessageID = UUID().uuidString.lowercased()
        let idempotencyKey = UUID().uuidString.lowercased()

        var sendComps = URLComponents(string: "\(apiBase)/messages/send")
        sendComps?.queryItems = [URLQueryItem(name: "cid", value: cid)]
        guard let sendURL = sendComps?.url else {
            return .fallbackWebView("Hark 发送接口地址无效")
        }

        var sendReq = makeRequest(url: sendURL, method: "POST", cookieHeader: cleanCookie)
        sendReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let bodyObj: [String: Any] = [
            "timezone": tz,
            "conversationId": cid,
            "message": prompt,
            "idempotencyKey": idempotencyKey,
            "responseMessageId": responseMessageID
        ]
        sendReq.httpBody = try? JSONSerialization.data(withJSONObject: bodyObj)

        do {
            let (data, resp) = try await APINetworkSession.streaming.data(for: sendReq)
            guard let http = resp as? HTTPURLResponse else {
                return .fallbackWebView("Hark 发送响应异常")
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return .needsAuth("Hark 登录已过期，请重新登录或导入 Cookie。")
            }
            guard (200...299).contains(http.statusCode) else {
                let raw = String(data: data, encoding: .utf8) ?? ""
                return .fallbackWebView("Hark 发送失败 (HTTP \(http.statusCode))：\(String(raw.prefix(160)))")
            }
        } catch {
            return .fallbackWebView("发送 Hark 消息失败：\(error.localizedDescription)")
        }

        // 轮询回复流（最长 120 秒，空转超时 35 秒）
        let hardDeadline = Date().addingTimeInterval(120)
        var idleDeadline = Date().addingTimeInterval(35)
        var lastEmitted = ""
        var stablePollsAfterComplete = 0

        while Date() < hardDeadline && Date() < idleDeadline {
            if Task.isCancelled { break }
            try? await Task.sleep(nanoseconds: 650_000_000)

            do {
                let frames = try await pollFrames(cid: cid, managerID: managerID, cookieHeader: cleanCookie)
                for frame in frames {
                    applyFrame(frame, into: &messages)
                }
            } catch let err as NSError where err.code == 401 || err.code == 403 {
                return .needsAuth("Hark 登录已过期")
            } catch {
                continue
            }

            let candidate: MsgState? = messages[responseMessageID] ?? messages.values.first(where: { msg in
                !beforeIDs.contains(msg.id) && msg.role.lowercased() == "assistant"
            })

            if let msg = candidate {
                if let errText = msg.error, !errText.isEmpty, msg.content.isEmpty {
                    return .fallbackWebView(errText)
                }
                if !msg.content.isEmpty && msg.content != lastEmitted {
                    lastEmitted = msg.content
                    onProgress(lastEmitted)
                    idleDeadline = Date().addingTimeInterval(35)
                    stablePollsAfterComplete = 0
                }
                let terminalStatus = ["completed", "done", "failed", "cancelled"].contains(msg.jobStatus.lowercased())
                if !msg.content.isEmpty && !msg.isStreaming && (terminalStatus || msg.jobStatus.isEmpty) {
                    stablePollsAfterComplete += 1
                    if terminalStatus || stablePollsAfterComplete >= 2 {
                        return .ok(PlatformProtocolReply(text: msg.content, boundThreadID: cid))
                    }
                }
            }
        }

        if !lastEmitted.isEmpty {
            return .ok(PlatformProtocolReply(text: lastEmitted, boundThreadID: cid))
        }
        return .fallbackWebView("等待 Hark 回复超时，可切到「网页窗口」查看实时进度。")
    }

    private static func fetchMainConversationID(
        cookieHeader: String,
        timezone: String
    ) async -> PlatformProtocolOutcome<String> {
        var comps = URLComponents(string: "\(apiBase)/conversations/main")
        comps?.queryItems = [URLQueryItem(name: "timezone", value: timezone)]
        guard let url = comps?.url else {
            return .fallbackWebView("Hark 主会话 URL 无效")
        }
        do {
            let (data, resp) = try await APINetworkSession.streaming.data(
                for: makeRequest(url: url, cookieHeader: cookieHeader)
            )
            guard let http = resp as? HTTPURLResponse else {
                return .fallbackWebView("Hark 主会话响应异常")
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return .needsAuth("Hark 登录已过期")
            }
            guard (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let cid = (json["conversationId"] as? String) ?? (json["id"] as? String),
                  !cid.isEmpty else {
                return .fallbackWebView("未能获取 Hark 会话 ID")
            }
            return .ok(cid)
        } catch {
            return .fallbackWebView("获取 Hark 会话失败：\(error.localizedDescription)")
        }
    }

    private static func pollFrames(
        cid: String,
        managerID: String,
        cookieHeader: String
    ) async throws -> [[String: Any]] {
        var comps = URLComponents(string: "\(apiBase)/sync/poll")
        comps?.queryItems = [
            URLQueryItem(name: "conversationId", value: cid),
            URLQueryItem(name: "manager", value: managerID),
            URLQueryItem(name: "v", value: "2"),
            URLQueryItem(name: "mode", value: "in_tab"),
            URLQueryItem(name: "dial", value: "initial"),
            URLQueryItem(name: "first", value: "1")
        ]
        guard let url = comps?.url else { return [] }

        let (data, resp) = try await APINetworkSession.streaming.data(
            for: makeRequest(url: url, cookieHeader: cookieHeader)
        )
        if let http = resp as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 {
            throw NSError(domain: "HarkAuth", code: http.statusCode)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawFrames = json["frames"] as? [Any] else {
            return []
        }

        var result: [[String: Any]] = []
        for item in rawFrames {
            if let dict = item as? [String: Any] {
                result.append(dict)
            } else if let str = item as? String,
                      let d = str.data(using: .utf8),
                      let dict = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                result.append(dict)
            }
        }
        return result
    }

    private static func applyFrame(_ frame: [String: Any], into messages: inout [String: MsgState]) {
        // 兼容直接携带 messages 列表的初始快照
        if let initialMsgs = frame["messages"] as? [[String: Any]] {
            for m in initialMsgs {
                upsertMessage(fallbackID: nil, dict: m, into: &messages)
            }
        }

        let patches = (frame["patches"] as? [[String: Any]]) ?? (frame["ops"] as? [[String: Any]]) ?? []
        for p in patches {
            let op = (p["op"] as? String) ?? (p["type"] as? String) ?? ""
            switch op {
            case "message_add", "entry_add":
                let entryKind = (p["entry"] as? String) ?? "message"
                guard entryKind == "message" else { continue }
                let id = (p["id"] as? String) ?? (p["messageId"] as? String)
                if let val = (p["value"] as? [String: Any]) ?? (p["message"] as? [String: Any]) {
                    upsertMessage(fallbackID: id, dict: val, into: &messages)
                }
            case "message_update":
                guard let id = (p["id"] as? String) ?? (p["messageId"] as? String), !id.isEmpty else { continue }
                let fields = (p["fields"] as? [String: Any]) ?? p
                if var existing = messages[id] {
                    if let c = (fields["content"] as? String) ?? (fields["text"] as? String) ?? (fields["message"] as? String) {
                        existing.content = c
                    }
                    if let delta = fields["delta"] as? String {
                        existing.content += delta
                    }
                    if let s = fields["isStreaming"] as? Bool {
                        existing.isStreaming = s
                    }
                    if let js = fields["jobStatus"] as? String {
                        existing.jobStatus = js
                    }
                    if let err = fields["error"] as? String {
                        existing.error = err
                    }
                    messages[id] = existing
                } else {
                    upsertMessage(fallbackID: id, dict: fields, into: &messages)
                }
            default:
                continue
            }
        }
    }

    private static func upsertMessage(fallbackID: String?, dict: [String: Any], into messages: inout [String: MsgState]) {
        guard let id = (dict["id"] as? String) ?? fallbackID, !id.isEmpty else { return }
        let role = (dict["role"] as? String) ?? messages[id]?.role ?? "assistant"
        let content = (dict["content"] as? String) ?? (dict["text"] as? String) ?? (dict["message"] as? String) ?? messages[id]?.content ?? ""
        let isStreaming = (dict["isStreaming"] as? Bool) ?? messages[id]?.isStreaming ?? false
        let jobStatus = (dict["jobStatus"] as? String) ?? messages[id]?.jobStatus ?? ""
        let err = (dict["error"] as? String) ?? messages[id]?.error
        messages[id] = MsgState(
            id: id,
            role: role,
            content: content,
            isStreaming: isStreaming,
            jobStatus: jobStatus,
            error: err
        )
    }

    private static func numberValue(_ raw: Any?) -> Double? {
        if let d = raw as? Double { return d }
        if let i = raw as? Int { return Double(i) }
        if let s = raw as? String { return Double(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }
}
