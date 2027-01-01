import Foundation

/// Cue (Manus) 原生协议客户端（基于 https://api.manus.im）：
/// - 身份与积分额度：Connect-RPC UserService/UserInfo & GetAvailableCredits / GetFreeQuota
/// - 原生流式对话：AgentsService/ListAgentsV2 -> Socket.IO v4 WebSocket (URLSessionWebSocketTask)
enum CueProtocolClient {
    private static let webOrigin = "https://cue.im"
    private static let apiOrigin = "https://api.manus.im"
    private static let wsBase = "wss://api.manus.im/socket.io/"

    private static func extractToken(from cookieHeader: String) -> String? {
        AccountCookieStore.extractCookieValue(named: "cue_session_id", from: cookieHeader)
            ?? AccountCookieStore.extractCookieValue(named: "session_id", from: cookieHeader)
    }

    private static func rpcPost(
        method: String,
        body: [String: Any],
        cookieHeader: String,
        token: String?
    ) async -> PlatformProtocolOutcome<[String: Any]> {
        guard let url = URL(string: "\(apiOrigin)/\(method)") else {
            return .fallbackWebView("Cue RPC 地址无效")
        }

        var req = URLRequest(url: url, timeoutInterval: 25)
        req.httpMethod = "POST"
        req.networkServiceType = .responsiveData
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(PlatformProtocolRouter.desktopChromeUA, forHTTPHeaderField: "User-Agent")
        req.setValue(webOrigin, forHTTPHeaderField: "Origin")
        req.setValue("\(webOrigin)/", forHTTPHeaderField: "Referer")
        req.setValue("1", forHTTPHeaderField: "connect-protocol-version")
        req.setValue("manus-agents", forHTTPHeaderField: "x-product-name")
        req.setValue("web", forHTTPHeaderField: "x-client-type")
        req.setValue("zh-CN", forHTTPHeaderField: "x-client-locale")
        req.setValue(UUID().uuidString.lowercased(), forHTTPHeaderField: "x-client-id")
        if !cookieHeader.isEmpty {
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        if let token, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, resp) = try await APINetworkSession.streaming.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return .fallbackWebView("Cue RPC 响应异常")
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return .needsAuth("Cue 登录态已失效，请在网页窗口重新登录或粘贴最新 Cookie / Token。")
            }
            guard (200...299).contains(http.statusCode) else {
                let raw = String(data: data, encoding: .utf8) ?? ""
                if raw.lowercased().contains("unauthenticated") {
                    return .needsAuth("Cue 未登录或登录已过期")
                }
                return .fallbackWebView("Cue RPC HTTP \(http.statusCode)")
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .fallbackWebView("Cue RPC 返回格式异常")
            }
            return .ok(json)
        } catch {
            return .fallbackWebView("Cue RPC 请求失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Status & Exact Credits Quota

    static func fetchStatusAndQuota(cookieHeader: String) async -> PlatformProtocolOutcome<AccountQuotaSnapshot> {
        let cleanCookie = cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanCookie.isEmpty else {
            return .needsAuth("尚未登录 Cue，请切到「网页窗口」登录或粘贴 Cookie / Token。")
        }

        let token = extractToken(from: cleanCookie)
        let userInfo: [String: Any]
        switch await rpcPost(method: "user.v1.UserService/UserInfo", body: [:], cookieHeader: cleanCookie, token: token) {
        case .ok(let obj):
            userInfo = obj
        case .needsAuth(let msg):
            return .needsAuth(msg)
        case .fallbackWebView(let msg):
            return .fallbackWebView(msg)
        }

        let email = (userInfo["email"] as? String)
            ?? ((userInfo["user"] as? [String: Any])?["email"] as? String)
        let name = (userInfo["name"] as? String)
            ?? (userInfo["nickname"] as? String)
            ?? ((userInfo["user"] as? [String: Any])?["name"] as? String)

        var creditsObj: [String: Any]? = nil
        if case .ok(let obj) = await rpcPost(
            method: "user.v1.UserService/GetAvailableCredits",
            body: [:],
            cookieHeader: cleanCookie,
            token: token
        ) {
            creditsObj = obj
        }

        var freeQuotaObj: [String: Any]? = nil
        if creditsObj == nil,
           case .ok(let obj) = await rpcPost(
               method: "user.v1.UserService/GetFreeQuota",
               body: [:],
               cookieHeader: cleanCookie,
               token: token
           ) {
            freeQuotaObj = obj
        }

        if let c = creditsObj {
            let total = num(c, keys: ["totalCredits", "total_credits"])
            let refresh = num(c, keys: ["refreshCredits", "refresh_credits"])
            let maxRefresh = num(c, keys: ["maxRefreshCredits", "max_refresh_credits"])
            let periodic = num(c, keys: ["periodicCredits", "periodic_credits", "proMonthlyCredits", "pro_monthly_credits"])
            let free = num(c, keys: ["freeCredits", "free_credits"])
            let addon = num(c, keys: ["addonCredits", "addon_credits", "eventCredits", "event_credits", "giftCardCredits"])

            let totalInt = Int((total ?? ((refresh ?? 0) + (periodic ?? 0) + (free ?? 0) + (addon ?? 0))).rounded())
            var remainingPct: Int? = nil
            var usedPct: Int? = nil
            if let r = refresh, let maxR = maxRefresh, maxR > 0 {
                let rem = Int(min(max((r / maxR) * 100.0, 0), 100).rounded())
                remainingPct = rem
                usedPct = 100 - rem
            }

            let summary = "余 \(totalInt) 积分"
            let extraParts: [String] = [
                refresh.map { "每日刷新 \(Int($0.rounded()))" },
                periodic.flatMap { $0 > 0 ? "周期 \(Int($0.rounded()))" : nil },
                free.flatMap { $0 > 0 ? "免费 \(Int($0.rounded()))" : nil },
                addon.flatMap { $0 > 0 ? "附加 \(Int($0.rounded()))" : nil }
            ].compactMap { $0 }

            return .ok(
                AccountQuotaSnapshot(
                    isLoggedIn: true,
                    email: email,
                    displayName: name,
                    summaryText: summary,
                    remainingPercent: remainingPct,
                    primaryLabel: "可用积分",
                    primaryValue: "\(totalInt) 积分",
                    primarySubtext: extraParts.isEmpty ? nil : extraParts.joined(separator: " · "),
                    primaryUsedPercent: usedPct
                )
            )
        }

        if let fq = freeQuotaObj, let left = num(fq, keys: ["leftQuota", "left_quota"]) {
            let leftInt = max(0, Int(left.rounded()))
            return .ok(
                AccountQuotaSnapshot(
                    isLoggedIn: true,
                    email: email,
                    displayName: name,
                    summaryText: leftInt > 0 ? "余 \(leftInt) 积分" : "已用尽",
                    remainingPercent: leftInt > 0 ? nil : 0,
                    primaryLabel: "免费额度",
                    primaryValue: leftInt > 0 ? "剩余 \(leftInt)" : "已用尽（剩余 0）",
                    primaryUsedPercent: leftInt > 0 ? nil : 100
                )
            )
        }

        return .ok(
            AccountQuotaSnapshot(
                isLoggedIn: true,
                email: email,
                displayName: name,
                summaryText: "已登录"
            )
        )
    }

    // MARK: - Native Socket.IO WebSocket Chat

    static func sendMessage(
        prompt: String,
        boundSessionUID: String,
        cookieHeader: String,
        onProgress: @escaping @Sendable (String) -> Void
    ) async -> PlatformProtocolOutcome<PlatformProtocolReply> {
        let cleanCookie = cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanCookie.isEmpty else {
            return .needsAuth("缺少 Cue 登录态，请先登录或导入 Cookie / Token。")
        }

        let token = extractToken(from: cleanCookie)
        var sessionUID = boundSessionUID.trimmingCharacters(in: .whitespacesAndNewlines)

        if sessionUID.isEmpty {
            switch await resolveSessionUID(cookieHeader: cleanCookie, token: token) {
            case .ok(let uid):
                sessionUID = uid
            case .needsAuth(let msg):
                return .needsAuth(msg)
            case .fallbackWebView(let msg):
                return .fallbackWebView(msg)
            }
        }

        var comps = URLComponents(string: wsBase)
        comps?.queryItems = [
            URLQueryItem(name: "EIO", value: "4"),
            URLQueryItem(name: "transport", value: "websocket"),
            URLQueryItem(name: "locale", value: "zh-CN"),
            URLQueryItem(name: "tz", value: TimeZone.current.identifier),
            URLQueryItem(name: "clientType", value: "web"),
            URLQueryItem(name: "x-product-name", value: "manus-agents"),
            URLQueryItem(name: "branch", value: ""),
            URLQueryItem(name: "maxSessionSubscriptions", value: "16"),
            URLQueryItem(name: "sessionViewUpdates", value: "1")
        ]
        guard let wsURL = comps?.url else {
            return .fallbackWebView("Cue WebSocket 地址无效")
        }

        var req = URLRequest(url: wsURL, timeoutInterval: 30)
        req.setValue(cleanCookie, forHTTPHeaderField: "Cookie")
        req.setValue(webOrigin, forHTTPHeaderField: "Origin")
        req.setValue(PlatformProtocolRouter.desktopChromeUA, forHTTPHeaderField: "User-Agent")
        req.setValue(UUID().uuidString.lowercased(), forHTTPHeaderField: "x-client-id")

        let wsTask = APINetworkSession.streaming.webSocketTask(with: req)
        wsTask.resume()
        defer { wsTask.cancel(with: .normalClosure, reason: nil) }

        do {
            // 1. 等待 Engine.IO Open ("0{...}")
            var opened = false
            for _ in 0..<8 {
                let text = try await receiveText(from: wsTask)
                if text == "2" {
                    try await wsTask.send(.string("3"))
                    continue
                }
                if text.hasPrefix("0") {
                    opened = true
                    break
                }
            }
            guard opened else {
                return .fallbackWebView("Cue Socket.IO 握手失败")
            }

            // 2. 发送 Socket.IO CONNECT ("40{...}")
            let connectPacket: String
            if let token, !token.isEmpty,
               let data = try? JSONSerialization.data(withJSONObject: ["token": token]),
               let jsonStr = String(data: data, encoding: .utf8) {
                connectPacket = "40\(jsonStr)"
            } else {
                connectPacket = "40"
            }
            try await wsTask.send(.string(connectPacket))

            var connected = false
            for _ in 0..<8 {
                let text = try await receiveText(from: wsTask)
                if text == "2" {
                    try await wsTask.send(.string("3"))
                    continue
                }
                if text.hasPrefix("40") {
                    connected = true
                    break
                }
                if text.hasPrefix("44") {
                    return .needsAuth("Cue 实时通道鉴权失败，请重新登录或导入最新 Cookie。")
                }
            }
            guard connected else {
                return .fallbackWebView("Cue 实时通道确认超时")
            }

            // 3. 加入会话 join_session
            let joinPayload: [Any] = [
                "message",
                [
                    "id": randomID22(),
                    "type": "join_session",
                    "sessionId": sessionUID,
                    "lastMessageId": "new_session",
                    "version": 2,
                    "timestamp": Int64(Date().timeIntervalSince1970 * 1000)
                ] as [String: Any]
            ]
            if let joinJSON = jsonString(from: joinPayload) {
                try await wsTask.send(.string("42\(joinJSON)"))
            }

            // 4. 发送用户消息 user_message
            let sendStartedMs = Int64(Date().timeIntervalSince1970 * 1000)
            let userMsgID = randomID22()
            let msgPayload: [Any] = [
                "message",
                [
                    "id": userMsgID,
                    "type": "user_message",
                    "sessionId": sessionUID,
                    "timestamp": sendStartedMs,
                    "agentVersion": "agent",
                    "messageType": "text",
                    "content": prompt
                ] as [String: Any]
            ]
            guard let msgJSON = jsonString(from: msgPayload) else {
                return .fallbackWebView("构造 Cue 消息失败")
            }
            try await wsTask.send(.string("42\(msgJSON)"))

            // 5. 流式接收回复
            var streamOrder: [String] = []
            var streamBuffers: [String: String] = [:]
            var seenDeltaIDs = Set<String>()
            var lastEmitted = ""
            let deadline = Date().addingTimeInterval(95)

            while Date() < deadline {
                if Task.isCancelled { break }
                let text = try await receiveText(from: wsTask)
                if text == "2" {
                    try await wsTask.send(.string("3"))
                    continue
                }
                guard text.hasPrefix("42"),
                      let bracketIdx = text.firstIndex(of: "["),
                      let arrData = String(text[bracketIdx...]).data(using: .utf8),
                      let arr = try? JSONSerialization.jsonObject(with: arrData) as? [Any],
                      arr.count >= 2,
                      let eventName = arr[0] as? String, eventName == "message",
                      let box = arr[1] as? [String: Any] else {
                    continue
                }

                if let sid = box["sessionId"] as? String, !sid.isEmpty, sid != sessionUID {
                    continue
                }

                let topType = (box["type"] as? String) ?? ""
                if topType == "agent_error" {
                    let errMsg = (box["message"] as? String) ?? "Cue Agent 返回错误"
                    if !lastEmitted.isEmpty {
                        return .ok(PlatformProtocolReply(text: lastEmitted, boundThreadID: sessionUID))
                    }
                    return .fallbackWebView(errMsg)
                }

                guard topType == "event", let ev = box["event"] as? [String: Any] else { continue }
                let evType = (ev["type"] as? String) ?? ""

                if evType == "chatDelta" {
                    let sender = (ev["sender"] as? String) ?? "assistant"
                    guard sender == "assistant" else { continue }
                    if let evTs = ev["timestamp"] as? Int64, evTs < sendStartedMs - 2000 { continue }
                    let deltaID = (ev["id"] as? String) ?? ""
                    if !deltaID.isEmpty, !seenDeltaIDs.insert(deltaID).inserted { continue }
                    let targetID = (ev["targetEventId"] as? String) ?? "_default"
                    if let deltaObj = ev["delta"] as? [String: Any],
                       let chunk = deltaObj["content"] as? String, !chunk.isEmpty {
                        if streamBuffers[targetID] == nil {
                            streamOrder.append(targetID)
                            streamBuffers[targetID] = ""
                        }
                        streamBuffers[targetID, default: ""] += chunk
                        let combined = streamOrder.compactMap { streamBuffers[$0] }.joined(separator: "\n\n")
                        if combined != lastEmitted {
                            lastEmitted = combined
                            onProgress(combined)
                        }
                    }
                } else if evType == "chat" {
                    let sender = (ev["sender"] as? String) ?? ""
                    if sender == "assistant",
                       let content = ev["content"] as? String, !content.isEmpty {
                        if let evTs = ev["timestamp"] as? Int64, evTs < sendStartedMs - 2000 { continue }
                        let targetID = (ev["id"] as? String) ?? "_final"
                        if streamBuffers[targetID] == nil {
                            streamOrder.append(targetID)
                        }
                        streamBuffers[targetID] = content
                        let combined = streamOrder.compactMap { streamBuffers[$0] }.joined(separator: "\n\n")
                        lastEmitted = combined
                        onProgress(combined)
                    }
                } else if evType == "statusUpdate" || evType == "sessionStatus" {
                    let status = ((ev["status"] as? String) ?? (ev["agentStatus"] as? String) ?? "").lowercased()
                    if ["stopped", "idle", "completed", "waiting_for_user", "finished"].contains(status),
                       !lastEmitted.isEmpty {
                        return .ok(PlatformProtocolReply(text: lastEmitted, boundThreadID: sessionUID))
                    }
                }
            }

            if !lastEmitted.isEmpty {
                return .ok(PlatformProtocolReply(text: lastEmitted, boundThreadID: sessionUID))
            }
            return .fallbackWebView("Cue 回复等待超时，可切换「网页窗口」查看结果。")
        } catch {
            return .fallbackWebView("Cue 实时连接异常：\(error.localizedDescription)")
        }
    }

    private static func resolveSessionUID(
        cookieHeader: String,
        token: String?
    ) async -> PlatformProtocolOutcome<String> {
        let body: [String: Any] = [
            "agentsOffset": 0,
            "agentsLimit": 100,
            "channelsOffset": 0,
            "channelsLimit": 1
        ]
        switch await rpcPost(
            method: "agents.v1.AgentsService/ListAgentsV2",
            body: body,
            cookieHeader: cookieHeader,
            token: token
        ) {
        case .ok(let listVal):
            if let agents = listVal["agents"] as? [[String: Any]] {
                let preferred = agents.first(where: {
                    ($0["isManus"] as? Bool) == true && (($0["sessionUid"] as? String)?.isEmpty == false)
                }) ?? agents.first(where: { ($0["sessionUid"] as? String)?.isEmpty == false })

                if let uid = preferred?["sessionUid"] as? String, !uid.isEmpty {
                    return .ok(uid)
                }
            }
        case .needsAuth(let msg):
            return .needsAuth(msg)
        case .fallbackWebView(let msg):
            return .fallbackWebView(msg)
        }

        switch await rpcPost(
            method: "agents.v1.AgentsService/InitManusAgent",
            body: [:],
            cookieHeader: cookieHeader,
            token: token
        ) {
        case .ok(let initVal):
            if let agent = initVal["agent"] as? [String: Any],
               let uid = agent["sessionUid"] as? String, !uid.isEmpty {
                return .ok(uid)
            }
            return .fallbackWebView("初始化 Cue Agent 未返回会话 ID")
        case .needsAuth(let msg):
            return .needsAuth(msg)
        case .fallbackWebView(let msg):
            return .fallbackWebView(msg)
        }
    }

    private static func receiveText(from task: URLSessionWebSocketTask) async throws -> String {
        let msg = try await task.receive()
        switch msg {
        case .string(let s):
            return s
        case .data(let d):
            return String(data: d, encoding: .utf8) ?? ""
        @unknown default:
            return ""
        }
    }

    private static func randomID22() -> String {
        let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        return String((0..<22).map { _ in alphabet.randomElement()! })
    }

    private static func jsonString(from obj: Any) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func num(_ dict: [String: Any], keys: [String]) -> Double? {
        for key in keys {
            if let d = dict[key] as? Double { return d }
            if let i = dict[key] as? Int { return Double(i) }
            if let s = dict[key] as? String, let d = Double(s.trimmingCharacters(in: .whitespaces)) { return d }
        }
        return nil
    }
}
