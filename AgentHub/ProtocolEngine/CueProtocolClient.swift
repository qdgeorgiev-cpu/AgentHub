import Foundation

/// Cue (Manus) 原生协议客户端（基于 https://api.manus.im）：
/// - 身份与积分额度：Connect-RPC UserService/UserInfo & GetAvailableCredits / GetFreeQuota
/// - 原生流式对话：AgentsService/ListAgentsV2 -> Socket.IO v4 WebSocket (ProtocolWSReceiver 单协程超时缓冲)
/// - 完整支持 eventsNotifyEventsAfter 批量帧拆包、user_message ACK 防历史回放污染、fromSnapshot 过滤与快速收尾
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

        var req = URLRequest(url: url, timeoutInterval: 22)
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

    private struct StreamAccumulator {
        let expectedUserMsgID: String
        let sendStartedMs: Int64
        var userMsgAcked: Bool = false
        var userMsgAckTs: Int64?
        var seenRunning: Bool = false
        var settled: Bool = false
        var errorMsg: String?

        var streamOrder: [String] = []
        var streamBuffers: [String: String] = [:]
        var seenDeltaIDs: Set<String> = []
        var lastContentAt: Date?

        var combinedText: String {
            streamOrder
                .compactMap { streamBuffers[$0]?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n\n")
        }

        mutating func pushFrame(_ box: [String: Any], targetSessionID: String) -> Bool {
            if let sid = box["sessionId"] as? String, !sid.isEmpty, sid != targetSessionID {
                return false
            }

            let topType = (box["type"] as? String) ?? ""
            if topType == "agent_error" {
                let msg = ((box["message"] as? String) ?? "Cue Agent 返回错误").trimmingCharacters(in: .whitespacesAndNewlines)
                if !msg.isEmpty { errorMsg = msg }
                settled = true
                return true
            }

            guard topType == "event", let ev = box["event"] as? [String: Any] else {
                return false
            }

            let topID = box["id"] as? String
            let evType = (ev["type"] as? String) ?? ""
            if evType == "eventsNotifyEventsAfter" {
                let arr = (ev["events"] as? [[String: Any]]) ?? (ev["items"] as? [[String: Any]]) ?? []
                var anyChanged = false
                for item in arr {
                    let inner = (item["event"] as? [String: Any]) ?? item
                    let innerTopID = item["id"] as? String
                    if pushSingleEvent(inner, topID: innerTopID) {
                        anyChanged = true
                    }
                }
                return anyChanged
            }

            return pushSingleEvent(ev, topID: topID)
        }

        private mutating func pushSingleEvent(_ ev: [String: Any], topID: String?) -> Bool {
            let evType = (ev["type"] as? String) ?? ""
            let evTs = int64Value(ev["timestamp"])
            let awaitingAck = !expectedUserMsgID.isEmpty && !userMsgAcked
            let staleBeforeSend = evTs != nil && evTs! < (sendStartedMs - 2_000)

            switch evType {
            case "chatDelta":
                if awaitingAck || staleBeforeSend { return false }
                if let ackTs = userMsgAckTs, let ts = evTs, ts < ackTs { return false }
                let sender = (ev["sender"] as? String) ?? "assistant"
                guard sender == "assistant" else { return false }
                let deltaID = (ev["id"] as? String) ?? ""
                if !deltaID.isEmpty, !seenDeltaIDs.insert(deltaID).inserted { return false }

                let targetID = (ev["targetEventId"] as? String) ?? "_default"
                let chunk: String = {
                    if let deltaObj = ev["delta"] as? [String: Any], let c = deltaObj["content"] as? String {
                        return c
                    }
                    if let c = ev["content"] as? String { return c }
                    return ""
                }()
                guard !chunk.isEmpty else { return false }

                seenRunning = true
                settled = false
                if streamBuffers[targetID] == nil {
                    streamOrder.append(targetID)
                    streamBuffers[targetID] = ""
                }
                streamBuffers[targetID, default: ""] += chunk
                lastContentAt = Date()
                return true

            case "chat":
                let sender = (ev["sender"] as? String) ?? ""
                if sender == "user" {
                    let evID = (ev["id"] as? String) ?? ""
                    if !evID.isEmpty && evID == expectedUserMsgID {
                        userMsgAcked = true
                        if let ts = evTs { userMsgAckTs = ts }
                    }
                    return false
                }
                guard !awaitingAck, !staleBeforeSend, sender == "assistant" else { return false }
                if (ev["noRender"] as? Bool) == true
                    || (ev["userCanceled"] as? Bool) == true
                    || (ev["fromSnapshot"] as? Bool) == true {
                    return false
                }
                if let ackTs = userMsgAckTs, let ts = evTs, ts < ackTs { return false }

                let msgID = (ev["id"] as? String) ?? topID ?? "_default"
                let content = extractEventContent(ev)
                var changed = false
                if !content.isEmpty {
                    seenRunning = true
                    settled = false
                    if streamBuffers[msgID] == nil {
                        streamOrder.append(msgID)
                    }
                    if streamBuffers[msgID] != content {
                        streamBuffers[msgID] = content
                        lastContentAt = Date()
                        changed = true
                    }
                }
                if let errType = ev["errorType"] as? String, !errType.trimmingCharacters(in: .whitespaces).isEmpty, errorMsg == nil {
                    errorMsg = "Cue 响应异常：\(errType)"
                }
                return changed

            case "statusUpdate", "sessionStatus":
                if awaitingAck || staleBeforeSend { return false }
                if (ev["fromSnapshot"] as? Bool) == true { return false }
                let st = ((ev["agentStatus"] as? String) ?? (ev["status"] as? String) ?? "").lowercased()
                if ["running", "thinking", "working", "pending"].contains(st) {
                    seenRunning = true
                    settled = false
                    return false
                }
                if ["stopped", "idle", "completed", "finished", "waiting_for_user", "error"].contains(st) {
                    if let ackTs = userMsgAckTs, let ts = evTs, ts < ackTs { return false }
                    if st == "error" {
                        let desc = ((ev["description"] as? String) ?? "Cue 任务运行出错").trimmingCharacters(in: .whitespacesAndNewlines)
                        if !desc.isEmpty { errorMsg = desc }
                        settled = true
                        return true
                    }
                    if seenRunning || userMsgAcked || !streamBuffers.isEmpty {
                        settled = true
                        return true
                    }
                }
                return false

            default:
                return false
            }
        }

        private func extractEventContent(_ ev: [String: Any]) -> String {
            if let s = ev["content"] as? String, !s.isEmpty { return s }
            if let s = ev["text"] as? String, !s.isEmpty { return s }
            if let parts = ev["content"] as? [[String: Any]] {
                let joined = parts.compactMap { ($0["text"] as? String) ?? ($0["content"] as? String) }.joined()
                if !joined.isEmpty { return joined }
            }
            return ""
        }

        private func int64Value(_ raw: Any?) -> Int64? {
            if let v = raw as? Int64 { return v }
            if let v = raw as? Int { return Int64(v) }
            if let v = raw as? Double { return Int64(v) }
            return nil
        }
    }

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
        var usedBound = !sessionUID.isEmpty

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

        for attempt in 0..<2 {
            if attempt > 0 {
                guard usedBound else { break }
                switch await resolveSessionUID(cookieHeader: cleanCookie, token: token) {
                case .ok(let uid):
                    sessionUID = uid
                    usedBound = false
                case .needsAuth(let msg):
                    return .needsAuth(msg)
                case .fallbackWebView(let msg):
                    return .fallbackWebView(msg)
                }
            }

            let outcome = await runSocketTurn(
                prompt: prompt,
                sessionUID: sessionUID,
                cookieHeader: cleanCookie,
                token: token,
                onProgress: onProgress
            )
            switch outcome {
            case .ok, .needsAuth:
                return outcome
            case .fallbackWebView(let msg):
                if usedBound && attempt == 0 && (msg.contains("会话") || msg.contains("超时") || msg.contains("error")) {
                    continue
                }
                return .fallbackWebView(msg)
            }
        }

        return .fallbackWebView("Cue 对话发送失败，请切到「网页窗口」查看。")
    }

    private static func runSocketTurn(
        prompt: String,
        sessionUID: String,
        cookieHeader: String,
        token: String?,
        onProgress: @escaping @Sendable (String) -> Void
    ) async -> PlatformProtocolOutcome<PlatformProtocolReply> {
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

        var req = URLRequest(url: wsURL, timeoutInterval: 20)
        req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        req.setValue(webOrigin, forHTTPHeaderField: "Origin")
        req.setValue(PlatformProtocolRouter.desktopChromeUA, forHTTPHeaderField: "User-Agent")
        req.setValue(UUID().uuidString.lowercased(), forHTTPHeaderField: "x-client-id")

        let wsTask = APINetworkSession.streaming.webSocketTask(with: req)
        wsTask.maximumMessageSize = 8 * 1024 * 1024
        wsTask.resume()

        let receiver = ProtocolWSReceiver(ws: wsTask)
        await receiver.start()

        func cleanup() async {
            await receiver.close()
        }

        enum TextRead {
            case text(String)
            case timeout
            case closed(String)
        }

        func nextText(timeout: Double) async -> TextRead {
            guard let item = await receiver.next(timeoutSeconds: timeout) else {
                return .timeout
            }
            switch item {
            case .text(let s):
                return .text(s)
            case .data(let d):
                return .text(String(data: d, encoding: .utf8) ?? "")
            case .closed(let msg):
                return .closed(msg)
            }
        }

        do {
            // 1. 等待 Engine.IO Open ("0{...}")
            var opened = false
            for _ in 0..<8 {
                switch await nextText(timeout: 10) {
                case .closed(let err):
                    await cleanup()
                    return .fallbackWebView("Cue 实时通道断开：\(err)")
                case .timeout:
                    break
                case .text(let text):
                    if text == "2" {
                        try await wsTask.send(.string("3"))
                        continue
                    }
                    if text.hasPrefix("0") {
                        opened = true
                    }
                }
                if opened { break }
            }
            guard opened else {
                await cleanup()
                return .fallbackWebView("Cue Socket.IO 握手超时")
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
                switch await nextText(timeout: 10) {
                case .closed(let err):
                    await cleanup()
                    return .fallbackWebView("Cue 鉴权连接中断：\(err)")
                case .timeout:
                    break
                case .text(let text):
                    if text == "2" {
                        try await wsTask.send(.string("3"))
                        continue
                    }
                    if text.hasPrefix("40") {
                        connected = true
                    } else if text.hasPrefix("44") {
                        await cleanup()
                        return .needsAuth("Cue 实时通道鉴权失败，请重新登录或导入最新 Cookie / Token。")
                    }
                }
                if connected { break }
            }
            guard connected else {
                await cleanup()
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
                await cleanup()
                return .fallbackWebView("构造 Cue 消息失败")
            }
            try await wsTask.send(.string("42\(msgJSON)"))

            // 5. 带超时保护的流式接收循环
            var acc = StreamAccumulator(expectedUserMsgID: userMsgID, sendStartedMs: sendStartedMs)
            var lastEmitted = ""
            let hardDeadline = Date().addingTimeInterval(120)
            var idleDeadline = Date().addingTimeInterval(45)
            var settleDeadline: Date?

            while Date() < hardDeadline && Date() < idleDeadline {
                if Task.isCancelled { break }

                if let settle = settleDeadline, Date() >= settle {
                    let final = acc.combinedText
                    await cleanup()
                    if !final.isEmpty {
                        return .ok(PlatformProtocolReply(text: final, boundThreadID: sessionUID))
                    }
                    if let err = acc.errorMsg {
                        return .fallbackWebView(err)
                    }
                    break
                }

                // 若已收到文本但长时间未见后续状态包，8 秒静默自动收尾，避免死等
                if settleDeadline == nil,
                   let lastAt = acc.lastContentAt,
                   !lastEmitted.isEmpty,
                   Date().timeIntervalSince(lastAt) >= 8.0 {
                    await cleanup()
                    return .ok(PlatformProtocolReply(text: lastEmitted, boundThreadID: sessionUID))
                }

                let waitSecs: Double = {
                    if let settle = settleDeadline {
                        return max(0.08, min(settle.timeIntervalSinceNow, 0.5))
                    }
                    return 1.2
                }()

                switch await nextText(timeout: waitSecs) {
                case .closed(let err):
                    await cleanup()
                    if !lastEmitted.isEmpty {
                        return .ok(PlatformProtocolReply(text: lastEmitted, boundThreadID: sessionUID))
                    }
                    return .fallbackWebView("Cue 实时连接断开：\(err)")

                case .timeout:
                    continue

                case .text(let text):
                    if text == "2" {
                        try? await wsTask.send(.string("3"))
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

                    let changed = acc.pushFrame(box, targetSessionID: sessionUID)
                    if changed || acc.userMsgAcked {
                        idleDeadline = min(hardDeadline, Date().addingTimeInterval(45))
                    }

                    let combined = acc.combinedText
                    if !combined.isEmpty && combined != lastEmitted {
                        lastEmitted = combined
                        onProgress(combined)
                    }

                    if acc.settled {
                        if !combined.isEmpty {
                            settleDeadline = Date().addingTimeInterval(0.45)
                        } else if let err = acc.errorMsg {
                            await cleanup()
                            return .fallbackWebView(err)
                        }
                    } else {
                        settleDeadline = nil
                    }
                }
            }

            await cleanup()
            if !lastEmitted.isEmpty {
                return .ok(PlatformProtocolReply(text: lastEmitted, boundThreadID: sessionUID))
            }
            if let err = acc.errorMsg {
                return .fallbackWebView(err)
            }
            return .fallbackWebView("Cue 回复等待超时，可切换「网页窗口」查看结果。")
        } catch {
            await cleanup()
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
