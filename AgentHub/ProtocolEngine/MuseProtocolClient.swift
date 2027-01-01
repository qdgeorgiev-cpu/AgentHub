import CryptoKit
import Foundation

/// Muse · Meta 原生会话检查、实时订阅额度与 Noise XX 端到端加密原生对话客户端（基于 https://muse.ai）：
/// - 登录态校验：POST /api/auth/check
/// - 实时额度拉取：POST / (Next-Action 订阅接口，支持自动从 /_next/static JS 发现最新 actionId)
/// - 原生对话直连：/api/hatch/vm/wake -> /api/hatch/lease-vm -> /api/hatch/token ->
///   wss://hatch.metaaivm.com/v1/noise (Noise_XX_25519_AESGCM_SHA256 + Protobuf) ->
///   /chat/subscribe + /chat/stream (+ /chat/history 恢复兜底)
enum MuseProtocolClient {
    private static let origin = "https://muse.ai"
    private static let defaultNoiseWSURL = "wss://hatch.metaaivm.com/v1/noise"
    private static let defaultSubActionID = "40e0249eeae158685b6a8d0c3b203f53dd4f2c7d63"
    private static let maxNoiseChunkBytes = 60_000
    private static let serviceDaemon: UInt64 = 0
    private static let credsCacheTTL: TimeInterval = 240

    private actor ActionIDCache {
        var actionID: String = MuseProtocolClient.defaultSubActionID
        func get() -> String { actionID }
        func set(_ val: String) { actionID = val }
    }

    private struct GatewayCreds: Sendable {
        let vmID: String
        let gatewayURL: String
        let authToken: String
        let notaryToken: String?
    }

    private actor GatewayCredsCache {
        private var entries: [String: (creds: GatewayCreds, expiresAt: Date)] = [:]

        func get(key: String) -> GatewayCreds? {
            guard let entry = entries[key] else { return nil }
            if Date() < entry.expiresAt {
                return entry.creds
            }
            entries.removeValue(forKey: key)
            return nil
        }

        func set(key: String, creds: GatewayCreds) {
            if entries.count > 32 {
                entries.removeAll()
            }
            entries[key] = (creds, Date().addingTimeInterval(MuseProtocolClient.credsCacheTTL))
        }

        func evict(key: String) {
            entries.removeValue(forKey: key)
        }
    }

    private static let actionCache = ActionIDCache()
    private static let credsCache = GatewayCredsCache()

    private static let chrome136UA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36"

    private static func makeHeaders(cookieHeader: String) -> [String: String] {
        [
            "Cookie": cookieHeader,
            "Origin": origin,
            "Referer": "\(origin)/",
            "User-Agent": chrome136UA,
            "sec-ch-ua": "\"Chromium\";v=\"136\", \"Google Chrome\";v=\"136\", \"Not.A/Brand\";v=\"99\"",
            "sec-ch-ua-mobile": "?0",
            "sec-ch-ua-platform": "\"macOS\"",
            "sec-fetch-site": "same-origin",
            "sec-fetch-mode": "cors",
            "sec-fetch-dest": "empty"
        ]
    }

    private static func cookieFingerprint(_ cookieHeader: String) -> String {
        let digest = SHA256.hash(data: Data(cookieHeader.utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 1. 登录态校验与实时额度拉取

    static func fetchStatusAndQuota(cookieHeader: String) async -> PlatformProtocolOutcome<AccountQuotaSnapshot> {
        let cleanCookie = cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanCookie.isEmpty else {
            return .needsAuth("尚未登录 Muse，请切到「网页窗口」登录或粘贴 Cookie。")
        }

        // 1. 校验登录态 POST /api/auth/check
        guard let checkURL = URL(string: "\(origin)/api/auth/check") else {
            return .fallbackWebView("Muse 地址无效")
        }
        var checkReq = URLRequest(url: checkURL, timeoutInterval: 20)
        checkReq.httpMethod = "POST"
        checkReq.networkServiceType = .responsiveData
        for (k, v) in makeHeaders(cookieHeader: cleanCookie) {
            checkReq.setValue(v, forHTTPHeaderField: k)
        }
        checkReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        checkReq.setValue("application/json", forHTTPHeaderField: "Accept")
        checkReq.httpBody = "{}".data(using: .utf8)

        do {
            let (data, resp) = try await APINetworkSession.streaming.data(for: checkReq)
            guard let http = resp as? HTTPURLResponse else {
                return .fallbackWebView("Muse 登录检查响应异常")
            }
            let text = String(data: data, encoding: .utf8) ?? ""
            if let refusal = http.value(forHTTPHeaderField: "x-hatch-proxy-refusal"), !refusal.isEmpty {
                return .fallbackWebView("Muse 边缘网关拒绝请求 (\(refusal))，请切到网页窗口或检查网络节点。")
            }
            if ProtocolDateHelper.looksLikeHTMLChallenge(statusCode: http.statusCode, body: text) {
                return .fallbackWebView("Muse 触发网络校验 (HTTP \(http.statusCode))，请在网页窗口验证。")
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                if AccountCookieStore.extractCookieValue(named: "hatch_sess", from: cleanCookie) == nil {
                    return .needsAuth("导入的 Cookie 中缺少关键字段 hatch_sess，请确认已在电脑打开 https://muse.ai 登录完成后再导出。")
                }
                return .needsAuth("Muse 登录态已过期，请重新登录 https://muse.ai 并导出最新 Cookie。")
            }
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let ok = json["ok"] as? Bool, !ok {
                    return .needsAuth("Muse 当前未登录")
                }
                if let authenticated = json["authenticated"] as? Bool, !authenticated {
                    return .needsAuth("Muse 当前未登录")
                }
            }
        } catch {
            return .fallbackWebView("连接 Muse 失败：\(error.localizedDescription)")
        }

        // 2. 拉取实时订阅与使用百分比
        let currentActionID = await actionCache.get()
        if let snapshot = await postSubscriptionAction(cookieHeader: cleanCookie, actionID: currentActionID) {
            return .ok(snapshot)
        }

        if let discovered = await discoverSubActionID(cookieHeader: cleanCookie), discovered != currentActionID {
            await actionCache.set(discovered)
            if let snapshot = await postSubscriptionAction(cookieHeader: cleanCookie, actionID: discovered) {
                return .ok(snapshot)
            }
        }

        return .ok(
            AccountQuotaSnapshot(
                isLoggedIn: true,
                summaryText: "已登录",
                statusNote: "登录态有效（暂未返回额度明细）"
            )
        )
    }

    // MARK: - 2. 原生 Noise XX 加密协议对话

    static func sendMessage(
        prompt: String,
        boundSessionID: String?,
        cookieHeader: String,
        onProgress: @escaping @Sendable (String) -> Void
    ) async -> PlatformProtocolOutcome<PlatformProtocolReply> {
        let cleanCookie = cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanCookie.isEmpty else {
            return .needsAuth("尚未登录 Muse，请先导入 Cookie 或在网页窗口登录。")
        }

        let cleanSessionID = boundSessionID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeSessionID = (cleanSessionID?.isEmpty == false) ? cleanSessionID : nil

        let startupBackoffs: [UInt64] = [2_000, 3_000, 4_000]
        var forceRefreshCreds = false

        for attempt in 0...startupBackoffs.count {
            if attempt > 0 {
                let waitMs = startupBackoffs[attempt - 1]
                try? await Task.sleep(nanoseconds: waitMs * 1_000_000)
                forceRefreshCreds = true
            }

            let connOutcome = await connectNoiseGateway(
                cookieHeader: cleanCookie,
                forceRefresh: forceRefreshCreds
            )
            let conn: MuseNoiseConnection
            switch connOutcome {
            case .ok(let established):
                conn = established
            case .needsAuth(let msg):
                return .needsAuth(msg)
            case .fallbackWebView(let msg):
                return .fallbackWebView(msg)
            }

            let result = await runChatTurn(
                conn: conn,
                prompt: prompt,
                sessionID: activeSessionID,
                onProgress: onProgress
            )
            await conn.close()

            switch result {
            case .ok(let reply):
                return .ok(reply)
            case .needsAuth(let msg):
                return .needsAuth(msg)
            case .fallbackWebView(let msg):
                if isStartupNotReadyError(msg), attempt < startupBackoffs.count {
                    continue
                }
                if !forceRefreshCreds,
                   (msg.contains("WS") || msg.contains("连接已关闭") || msg.contains("重置")),
                   attempt < startupBackoffs.count {
                    await credsCache.evict(key: cookieFingerprint(cleanCookie))
                    forceRefreshCreds = true
                    continue
                }
                return .fallbackWebView(msg)
            }
        }

        return .fallbackWebView("Muse 云端实例启动较慢，请稍后重试或切到「网页窗口」对话。")
    }

    private static func runChatTurn(
        conn: MuseNoiseConnection,
        prompt: String,
        sessionID: String?,
        onProgress: @escaping @Sendable (String) -> Void
    ) async -> PlatformProtocolOutcome<PlatformProtocolReply> {
        // 1. 订阅对话事件流 POST /chat/subscribe (streamID = 1)
        var subPayload: [String: Any] = ["delta_stream": true]
        if let sid = sessionID {
            subPayload["session_id"] = sid
        }
        let subBody = (try? JSONSerialization.data(withJSONObject: subPayload)) ?? Data("{\"delta_stream\":true}".utf8)
        do {
            try await conn.sendRequest(
                streamID: 1,
                service: serviceDaemon,
                verb: "POST",
                path: "/chat/subscribe",
                body: subBody
            )
        } catch {
            return .fallbackWebView("Muse 订阅对话通道失败：\(error.localizedDescription)")
        }

        if let ackErr = await conn.awaitSubscribeAck(timeoutSeconds: 1.8) {
            return .fallbackWebView(ackErr)
        }

        // 2. 发送对话内容 POST /chat/stream (streamID = 2)
        let nodeID = UUID().uuidString.lowercased()
        var chatPayload: [String: Any] = [
            "items": [["type": "text", "text": prompt]],
            "node_id": nodeID,
            "capabilities": ["delta_stream"]
        ]
        if let sid = sessionID {
            chatPayload["session_id"] = sid
        }
        guard let chatBody = try? JSONSerialization.data(withJSONObject: chatPayload) else {
            return .fallbackWebView("Muse 请求编码失败")
        }

        let streamSID = await conn.allocStreamID()
        do {
            try await conn.sendRequest(
                streamID: streamSID,
                service: serviceDaemon,
                verb: "POST",
                path: "/chat/stream",
                body: chatBody
            )
        } catch {
            return .fallbackWebView("Muse 发送消息失败：\(error.localizedDescription)")
        }

        // 3. 流式接收并解析事件
        var state = MuseStreamTurnState(sentNodeID: nodeID, sessionID: sessionID)
        let hardDeadline = Date().addingTimeInterval(180)
        var idleDeadline = Date().addingTimeInterval(55)
        var lastEmitAt = Date.distantPast
        var lastEmitLen = 0

        func emitIfNeeded(_ replyText: String, force: Bool = false) {
            let trimmed = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let now = Date()
            if force || (now.timeIntervalSince(lastEmitAt) >= 0.12 && replyText.count != lastEmitLen) || replyText.count - lastEmitLen >= 36 {
                onProgress(replyText)
                lastEmitAt = now
                lastEmitLen = replyText.count
            }
        }

        while Date() < hardDeadline && Date() < idleDeadline {
            if Task.isCancelled { break }
            // 先消费已入队的 JSON 事件行
            while let line = await conn.popQueuedLine() {
                let outcome = processEventLine(line, state: &state)
                switch outcome {
                case .none:
                    break
                case .didUpdateText:
                    emitIfNeeded(state.replyText, force: false)
                case .terminalError(let terminalError):
                    let current = state.replyText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !current.isEmpty {
                        emitIfNeeded(state.replyText, force: true)
                        return .ok(PlatformProtocolReply(text: current, boundThreadID: state.sessionID))
                    }
                    return .fallbackWebView(terminalError)
                }
                if state.hadProgressEvent {
                    idleDeadline = min(hardDeadline, Date().addingTimeInterval(55))
                }
            }

            if let err = await conn.consumeStreamError(for: streamSID) {
                let current = state.replyText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !current.isEmpty {
                    emitIfNeeded(state.replyText, force: true)
                    return .ok(PlatformProtocolReply(text: current, boundThreadID: state.sessionID))
                }
                return .fallbackWebView("Muse 对话接口错误：\(err)")
            }

            if let settle = state.settleDeadline, Date() >= settle {
                let current = state.replyText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !current.isEmpty {
                    emitIfNeeded(state.replyText, force: true)
                    return .ok(PlatformProtocolReply(text: current, boundThreadID: state.sessionID))
                }
            }

            let nextDeadline: Date
            if let settle = state.settleDeadline {
                nextDeadline = min(settle, min(idleDeadline, hardDeadline))
            } else {
                nextDeadline = min(idleDeadline, hardDeadline)
            }
            let waitSecs = max(0.08, min(nextDeadline.timeIntervalSinceNow, 1.5))

            let readResult = await conn.readNextEvent(timeoutSeconds: waitSecs)
            switch readResult {
            case .event(let ev):
                switch ev {
                case .response(let sid, let status, let body, let endBody):
                    if sid == streamSID {
                        if !(200...299).contains(status) {
                            let detail = extractMuseErrorDetail(from: body)
                            let msg = detail.isEmpty ? "HTTP \(status)" : "HTTP \(status): \(detail)"
                            if status == 401 || status == 403 {
                                return .needsAuth("Muse 会话认证已过期（\(msg)）")
                            }
                            return .fallbackWebView("Muse /chat/stream 拒绝请求：\(msg)")
                        }
                        if endBody {
                            state.chatStreamEnded = true
                            if state.sawMessageDone && !state.replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                state.settleDeadline = Date().addingTimeInterval(1.2)
                            }
                        }
                    }
                    if (200...299).contains(status) {
                        await conn.pushStreamBytes(streamID: sid, bytes: body, endBody: endBody)
                    } else {
                        let detail = extractMuseErrorDetail(from: body)
                        await conn.recordStreamError(
                            streamID: sid,
                            message: detail.isEmpty ? "HTTP \(status)" : "HTTP \(status): \(detail)"
                        )
                    }
                case .bodyChunk(let sid, let data, let endBody):
                    if sid == streamSID && endBody {
                        state.chatStreamEnded = true
                        if state.sawMessageDone && !state.replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            state.settleDeadline = Date().addingTimeInterval(1.2)
                        }
                    }
                    await conn.pushStreamBytes(streamID: sid, bytes: data, endBody: endBody)
                case .reset(let sid, let code, let reason):
                    if sid == 1 || sid == streamSID {
                        let current = state.replyText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !current.isEmpty {
                            emitIfNeeded(state.replyText, force: true)
                            return .ok(PlatformProtocolReply(text: current, boundThreadID: state.sessionID))
                        }
                        return .fallbackWebView("Muse Noise 流重置(\(code))：\(reason)")
                    }
                }
            case .timeout:
                continue
            case .fatal(let msg):
                let current = state.replyText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !current.isEmpty {
                    emitIfNeeded(state.replyText, force: true)
                    return .ok(PlatformProtocolReply(text: current, boundThreadID: state.sessionID))
                }
                return .fallbackWebView(msg)
            }
        }

        // 流结束或超时后，若已有内容直接返回；否则尝试 /chat/history 兜底恢复一次
        let finalReply = state.replyText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !finalReply.isEmpty {
            emitIfNeeded(state.replyText, force: true)
            return .ok(PlatformProtocolReply(text: finalReply, boundThreadID: state.sessionID))
        }

        if let recovered = await tryRecoverFromHistory(conn: conn, sessionID: state.sessionID, sentNodeID: nodeID),
           !recovered.isEmpty {
            onProgress(recovered)
            return .ok(PlatformProtocolReply(text: recovered, boundThreadID: state.sessionID))
        }

        return .fallbackWebView("Muse 暂未返回回复（可能正在执行复杂任务或等待确认），可切到「网页窗口」查看实时进度。")
    }

    // MARK: - 3. Gateway Lease & Token (HTTPS)

    private static func connectNoiseGateway(
        cookieHeader: String,
        forceRefresh: Bool
    ) async -> PlatformProtocolOutcome<MuseNoiseConnection> {
        let key = cookieFingerprint(cookieHeader)
        if forceRefresh {
            await credsCache.evict(key: key)
        }

        var creds: GatewayCreds
        if let cached = await credsCache.get(key: key) {
            creds = cached
        } else {
            switch await fetchGatewayCreds(cookieHeader: cookieHeader) {
            case .ok(let fetched):
                creds = fetched
                await credsCache.set(key: key, creds: fetched)
            case .needsAuth(let msg):
                return .needsAuth(msg)
            case .fallbackWebView(let msg):
                return .fallbackWebView(msg)
            }
        }

        var lastError = "Muse Noise WS 连接失败"
        for attempt in 0..<2 {
            if attempt == 1 {
                await credsCache.evict(key: key)
                switch await fetchGatewayCreds(cookieHeader: cookieHeader) {
                case .ok(let refreshed):
                    creds = refreshed
                    await credsCache.set(key: key, creds: refreshed)
                case .needsAuth(let msg):
                    return .needsAuth(msg)
                case .fallbackWebView(let msg):
                    return .fallbackWebView(msg)
                }
            }

            let baseURL = (attempt == 0)
                ? resolveNoiseWSURL(gatewayURL: creds.gatewayURL)
                : (URL(string: defaultNoiseWSURL)!)

            guard var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
                lastError = "Muse 网关 URL 无效"
                continue
            }
            var items = comps.queryItems ?? []
            items.append(URLQueryItem(name: "vm_id", value: creds.vmID))
            items.append(URLQueryItem(name: "auth_token", value: creds.authToken))
            if let nt = creds.notaryToken, !nt.isEmpty {
                items.append(URLQueryItem(name: "notary_token", value: nt))
            }
            items.append(URLQueryItem(name: "app_id", value: "hatch-web"))
            items.append(URLQueryItem(name: "request_id", value: UUID().uuidString.lowercased()))
            comps.queryItems = items

            guard let wsURL = comps.url else {
                lastError = "Muse 网关参数构造失败"
                continue
            }

            let handshakeResult = await MuseNoiseConnection.connect(
                url: wsURL,
                origin: origin,
                userAgent: chrome136UA
            )
            switch handshakeResult {
            case .ok(let conn):
                return .ok(conn)
            case .needsAuth(let msg):
                return .needsAuth(msg)
            case .fallbackWebView(let msg):
                if msg.contains("CVM") || msg.contains("机密") {
                    return .fallbackWebView(msg)
                }
                lastError = msg
            }
        }

        return .fallbackWebView(lastError)
    }

    private static func fetchGatewayCreds(cookieHeader: String) async -> PlatformProtocolOutcome<GatewayCreds> {
        let deadline = Date().addingTimeInterval(42)
        var leased: (vmID: String, vmName: String, gatewayURL: String)?
        var fatalStatus: String?
        var lastLeaseErr: String?
        var consecutiveNetErrs = 0

        wakeLoop: for round in 0..<10 {
            let remaining = deadline.timeIntervalSinceNow
            if remaining < 2 { break wakeLoop }

            if round % 3 == 0 {
                _ = await postMuseJSON(
                    path: "/api/hatch/vm/wake",
                    cookieHeader: cookieHeader,
                    body: ["retry_count": round],
                    timeout: min(remaining, 5)
                )
            }

            for vmType in ["standard", "hatch_vm"] {
                let stepRemaining = deadline.timeIntervalSinceNow
                if stepRemaining < 2 { break wakeLoop }

                let leaseResp = await postMuseJSON(
                    path: "/api/hatch/lease-vm",
                    cookieHeader: cookieHeader,
                    body: ["vmType": vmType],
                    timeout: min(stepRemaining, 12)
                )
                switch leaseResp {
                case .failure(let errMsg):
                    consecutiveNetErrs += 1
                    lastLeaseErr = errMsg
                    if consecutiveNetErrs >= 3 { break wakeLoop }
                    continue
                case .success(let status, let data):
                    consecutiveNetErrs = 0
                    if status == 401 || status == 403 {
                        let bodyText = String(data: data, encoding: .utf8) ?? ""
                        if ProtocolDateHelper.looksLikeHTMLChallenge(statusCode: status, body: bodyText) {
                            return .fallbackWebView("Muse 触发网络风控 (HTTP \(status))，请在网页窗口验证。")
                        }
                        return .needsAuth("Muse 登录已过期，请重新登录或导入最新 Cookie。")
                    }
                    guard (200...299).contains(status),
                          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        continue
                    }
                    let vmStatus = (obj["status"] as? String) ?? ""
                    let gw = (obj["gatewayUrl"] as? String) ?? ""
                    let vmName = (obj["vmName"] as? String) ?? ""
                    let rawVMID = (obj["vmId"] as? String) ?? ""
                    let vmID = rawVMID.isEmpty ? vmName : rawVMID

                    if vmStatus == "assigned", !gw.isEmpty, !vmID.isEmpty {
                        leased = (vmID, vmName.isEmpty ? vmID : vmName, gw)
                        break wakeLoop
                    }
                    let low = vmStatus.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if ["error", "failed", "disconnected", "suspended", "banned", "denied", "disabled"].contains(low) {
                        fatalStatus = vmStatus
                        break wakeLoop
                    }
                }
            }

            if round < 9 {
                let rem = deadline.timeIntervalSinceNow
                if rem <= 0.3 { break wakeLoop }
                let sleepNs = UInt64(min(rem, 1.6) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: sleepNs)
            }
        }

        guard let lease = leased else {
            if let fatal = fatalStatus {
                return .fallbackWebView("Muse 云端 VM 状态异常（\(fatal)），请切到网页窗口查看。")
            }
            if let err = lastLeaseErr {
                return .fallbackWebView("Muse VM 分配失败：\(err)")
            }
            return .fallbackWebView("Muse 云端 VM 暂未就绪，请稍后重试或切到网页窗口。")
        }

        // 获取 gateway auth_token
        let tokenResp = await postMuseJSON(
            path: "/api/hatch/token",
            cookieHeader: cookieHeader,
            body: ["vmAddress": lease.gatewayURL, "vmName": lease.vmName],
            timeout: 22
        )
        let tokenData: Data
        switch tokenResp {
        case .failure(let err):
            return .fallbackWebView("Muse 获取网关凭证失败：\(err)")
        case .success(let status, let data):
            let bodyText = String(data: data, encoding: .utf8) ?? ""
            if status == 401 {
                return .needsAuth("Muse 登录已过期，请重新登录。")
            }
            if status == 403 {
                if ProtocolDateHelper.looksLikeHTMLChallenge(statusCode: status, body: bodyText)
                    || bodyText.lowercased().contains("access denied")
                    || bodyText.lowercased().contains("captcha") {
                    return .fallbackWebView("Muse 获取网关凭证触发站点风控 (HTTP 403)，请切到网页窗口。")
                }
                return .needsAuth("Muse 登录已过期，请重新登录。")
            }
            guard (200...299).contains(status) else {
                return .fallbackWebView("Muse 获取网关凭证失败 (HTTP \(status))")
            }
            tokenData = data
        }

        guard let tokenJSON = try? JSONSerialization.jsonObject(with: tokenData) as? [String: Any],
              let authToken = tokenJSON["token"] as? String, !authToken.isEmpty else {
            return .fallbackWebView("Muse 网关响应缺少 auth_token")
        }

        var notaryToken = (tokenJSON["notary_token"] as? String) ?? (tokenJSON["notaryToken"] as? String)
        if notaryToken == nil || notaryToken?.isEmpty == true {
            if case .success(let nStatus, let nData) = await postMuseJSON(
                path: "/api/hatch/noise-notary-token",
                cookieHeader: cookieHeader,
                body: ["vmName": lease.vmName],
                timeout: 12
            ),
               (200...299).contains(nStatus),
               let nJSON = try? JSONSerialization.jsonObject(with: nData) as? [String: Any] {
                notaryToken = (nJSON["notaryToken"] as? String) ?? (nJSON["notary_token"] as? String)
            }
        }

        if let nt = notaryToken, nt.hasPrefix("delegation.") {
            return .fallbackWebView("当前账号为机密 VM (CVM) 实例，需在「网页窗口」完成浏览器环境校验。")
        }

        return .ok(
            GatewayCreds(
                vmID: lease.vmID,
                gatewayURL: lease.gatewayURL,
                authToken: authToken,
                notaryToken: notaryToken
            )
        )
    }

    private enum JSONPostResult {
        case success(Int, Data)
        case failure(String)
    }

    private static func postMuseJSON(
        path: String,
        cookieHeader: String,
        body: [String: Any],
        timeout: TimeInterval
    ) async -> JSONPostResult {
        guard let url = URL(string: "\(origin)\(path)") else {
            return .failure("URL 无效")
        }
        var req = URLRequest(url: url, timeoutInterval: max(timeout, 4))
        req.httpMethod = "POST"
        req.networkServiceType = .responsiveData
        for (k, v) in makeHeaders(cookieHeader: cookieHeader) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, resp) = try await APINetworkSession.streaming.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            return .success(code, data)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    private static func resolveNoiseWSURL(gatewayURL: String) -> URL {
        let trimmed = gatewayURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let normalized: String
            if trimmed.hasPrefix("wss://") || trimmed.hasPrefix("ws://") {
                normalized = trimmed
            } else if trimmed.hasPrefix("https://") {
                normalized = "wss://" + trimmed.dropFirst("https://".count)
            } else if trimmed.hasPrefix("http://") {
                normalized = "ws://" + trimmed.dropFirst("http://".count)
            } else if trimmed.contains(".") {
                normalized = "wss://\(trimmed)"
            } else {
                normalized = ""
            }
            if var comps = URLComponents(string: normalized),
               let host = comps.host?.lowercased() {
                let isAllowed = host == "hatch.metaaivm.com"
                    || host.hasSuffix(".metaaivm.com")
                    || host.hasSuffix(".muse.ai")
                    || host.hasSuffix(".meta.ai")
                if isAllowed {
                    let cleanPath = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    if cleanPath.isEmpty || !cleanPath.hasSuffix("v1/noise") {
                        comps.path = "/v1/noise"
                    }
                    comps.query = nil
                    if let resolved = comps.url {
                        return resolved
                    }
                }
            }
        }
        return URL(string: defaultNoiseWSURL)!
    }

    // MARK: - 4. 流式事件解析与历史兜底恢复

    private struct MuseStreamTurnState {
        let sentNodeID: String
        var sessionID: String?
        var executionID: String?
        var originID: String?
        var ignoredExecutionIDs: Set<String> = []
        var completedMsgIDs: Set<String> = []
        var completedBubbleTexts: Set<String> = []

        var replyText: String = ""
        var curBubbleText: String = ""
        var curBubbleStartCount: Int = 0
        var curMsgHasText: Bool = false
        var needParagraphSep: Bool = false
        var sawMessageDone: Bool = false
        var chatStreamEnded: Bool = false
        var hadProgressEvent: Bool = false
        var lastActivityCode: String = ""
        var settleDeadline: Date?

        init(sentNodeID: String, sessionID: String?) {
            self.sentNodeID = sentNodeID
            self.sessionID = sessionID
        }
    }

    private enum EventLineResult {
        case none
        case didUpdateText
        case terminalError(String)
    }

    private static func processEventLine(
        _ line: String,
        state: inout MuseStreamTurnState
    ) -> EventLineResult {
        guard let data = line.data(using: .utf8),
              let ev = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .none
        }

        let payload = (ev["payload"] as? [String: Any]) ?? [:]
        let evName = museField(ev, key: "event") ?? museField(ev, key: "event_name") ?? ""
        let evLow = evName.lowercased()

        // 捕获 session_id 以便后续多轮续聊
        if state.sessionID == nil,
           let sid = museField(ev, key: "session_id") ?? museField(payload, key: "session_id"),
           !sid.isEmpty {
            state.sessionID = sid
        }

        let isSubagent = isSubagentEvent(ev: ev, payload: payload)

        // 关联当前轮次的 execution_id / origin，过滤无关并行消息
        if !state.sentNodeID.isEmpty {
            let evExec = museField(ev, key: "execution_id") ?? museField(payload, key: "execution_id")
            let evOrigin = museField(ev, key: "origin") ?? museField(payload, key: "origin")
            if !isSubagent && evName == "message.user" {
                if userEventMatchesNode(ev: ev, payload: payload, nodeID: state.sentNodeID) {
                    if let ex = evExec { state.executionID = ex }
                    if let orig = evOrigin { state.originID = orig }
                } else if let foreign = evExec, state.executionID != foreign {
                    state.ignoredExecutionIDs.insert(foreign)
                }
                return .none
            }
            if let ex = evExec, state.ignoredExecutionIDs.contains(ex) {
                return .none
            }
            if let expectedExec = state.executionID, let actualExec = evExec, expectedExec != actualExec {
                return .none
            }
            if let expectedOrigin = state.originID, let actualOrigin = evOrigin, expectedOrigin != actualOrigin {
                return .none
            }
        }

        if evLow.hasPrefix("delta.") || evLow == "message.assistant" || evLow.hasPrefix("tool.") {
            state.hadProgressEvent = true
        }

        switch evName {
        case "message.user":
            return .none

        case "delta.message_start":
            if !isSubagent {
                state.curMsgHasText = false
                state.curBubbleStartCount = state.replyText.count
                state.curBubbleText = ""
            }
            state.settleDeadline = nil
            return .none

        case "delta.text_append":
            guard !isSubagent else {
                state.settleDeadline = nil
                return .none
            }
            let msgID = eventMessageID(ev: ev, payload: payload)
            if let mid = msgID, state.completedMsgIDs.contains(mid) {
                return .none
            }
            guard let t = payload["text"] as? String, !t.isEmpty else {
                return .none
            }
            if !state.curMsgHasText {
                state.curBubbleStartCount = state.replyText.count
                state.curBubbleText = ""
                let tTrim = t.trimmingCharacters(in: .whitespacesAndNewlines)
                if !tTrim.isEmpty && state.completedBubbleTexts.contains(tTrim) {
                    if let mid = msgID { state.completedMsgIDs.insert(mid) }
                    return .none
                }
            }
            let chunk: String
            if state.curBubbleText.count >= 4 {
                if t == state.curBubbleText {
                    return .none
                }
                if t.hasPrefix(state.curBubbleText) {
                    let suffix = String(t.dropFirst(state.curBubbleText.count))
                    if suffix.isEmpty { return .none }
                    chunk = suffix
                } else {
                    chunk = t
                }
            } else {
                chunk = t
            }

            if state.needParagraphSep && !state.replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if !state.replyText.hasSuffix("\n") && !chunk.hasPrefix("\n") {
                    state.replyText.append("\n\n")
                } else if !state.replyText.hasSuffix("\n\n") && !chunk.hasPrefix("\n") {
                    state.replyText.append("\n")
                }
                state.needParagraphSep = false
            }

            state.replyText.append(chunk)
            state.curBubbleText.append(chunk)
            state.curMsgHasText = true
            state.settleDeadline = nil
            return .didUpdateText

        case "delta.message_done":
            guard !isSubagent else {
                state.settleDeadline = nil
                return .none
            }
            var didUpdate = false
            let msgID = eventMessageID(ev: ev, payload: payload)
            if state.curMsgHasText {
                let bubbleTrim = state.curBubbleText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !bubbleTrim.isEmpty && state.completedBubbleTexts.contains(bubbleTrim) {
                    state.replyText = String(state.replyText.prefix(state.curBubbleStartCount))
                } else if !bubbleTrim.isEmpty {
                    state.completedBubbleTexts.insert(bubbleTrim)
                }
            } else {
                let fallbackText = extractAssistantTextFromMessageDone(ev: ev, payload: payload)
                let trimmed = fallbackText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty
                    && trimmed != state.replyText.trimmingCharacters(in: .whitespacesAndNewlines)
                    && !state.completedBubbleTexts.contains(trimmed) {
                    if !state.replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        state.replyText.append("\n\n")
                    }
                    state.replyText.append(fallbackText)
                    state.completedBubbleTexts.insert(trimmed)
                    didUpdate = true
                }
            }
            if let mid = msgID {
                state.completedMsgIDs.insert(mid)
            }
            state.curBubbleText = ""
            state.curBubbleStartCount = state.replyText.count
            state.curMsgHasText = false
            state.sawMessageDone = true
            state.needParagraphSep = !state.replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

            if !state.replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let waitSecs: TimeInterval = (isIdleActivity(state.lastActivityCode) || state.chatStreamEnded) ? 1.0 : 2.0
                state.settleDeadline = Date().addingTimeInterval(waitSecs)
            }
            return didUpdate ? .didUpdateText : .none

        case "message.assistant":
            guard !isSubagent else {
                state.settleDeadline = nil
                return .none
            }
            var didUpdate = false
            let txt = (ev["display_text"] as? String)
                ?? (payload["display_text"] as? String)
                ?? (payload["content"] as? String)
                ?? ""
            let trimmed = txt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty
                && !state.completedBubbleTexts.contains(trimmed)
                && !state.replyText.contains(trimmed) {
                if !state.replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    state.replyText.append("\n\n")
                }
                state.replyText.append(trimmed)
                state.completedBubbleTexts.insert(trimmed)
                didUpdate = true
            }
            state.sawMessageDone = true
            state.needParagraphSep = !state.replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if !state.replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                state.settleDeadline = Date().addingTimeInterval(1.1)
            }
            return didUpdate ? .didUpdateText : .none

        case "agent.status":
            let code = (
                (payload["activity_code"] as? String)
                    ?? (payload["status"] as? String)
                    ?? (payload["state"] as? String)
                    ?? (payload["phase"] as? String)
                    ?? (payload["activity"] as? String)
                    ?? ""
            ).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

            if !isSubagent {
                state.lastActivityCode = code
            }
            if isActiveActivity(code) {
                state.hadProgressEvent = true
                state.settleDeadline = nil
            } else if !isSubagent && isIdleActivity(code) && state.sawMessageDone {
                if !state.replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    state.settleDeadline = Date().addingTimeInterval(0.9)
                }
            }
            return .none

        case "error", "chat.error", "turn.error":
            let detail = (payload["message"] as? String)
                ?? (payload["error"] as? String)
                ?? (ev["message"] as? String)
                ?? (ev["error"] as? String)
                ?? "Muse 返回未知错误"
            return .terminalError(detail)

        default:
            return .none
        }
    }

    private static func tryRecoverFromHistory(
        conn: MuseNoiseConnection,
        sessionID: String?,
        sentNodeID: String
    ) async -> String? {
        let histPath: String
        if let sid = sessionID, !sid.isEmpty,
           let encoded = sid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            histPath = "/chat/history?limit=10&session_id=\(encoded)"
        } else {
            histPath = "/chat/history?limit=10"
        }

        guard let (status, data) = await conn.unaryRequest(
            service: serviceDaemon,
            verb: "GET",
            path: histPath,
            body: Data(),
            timeoutSeconds: 8
        ),
              (200...299).contains(status),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let inner = (root["result"] as? [String: Any]) ?? (root["data"] as? [String: Any]) ?? root
        let entries = (inner["chat_events"] as? [[String: Any]])
            ?? (inner["events"] as? [[String: Any]])
            ?? (inner["messages"] as? [[String: Any]])
            ?? []

        var foundUser = sentNodeID.isEmpty
        var parts: [String] = []
        for entry in entries {
            let payload = (entry["payload"] as? [String: Any]) ?? entry
            let evName = (museField(entry, key: "event") ?? museField(entry, key: "role") ?? "").lowercased()
            if evName == "message.user" || evName == "user" {
                if userEventMatchesNode(ev: entry, payload: payload, nodeID: sentNodeID) {
                    foundUser = true
                    parts.removeAll()
                }
                continue
            }
            if foundUser && (evName == "message.assistant" || evName == "assistant" || evName == "delta.message_done") {
                let text = (entry["display_text"] as? String)
                    ?? (payload["display_text"] as? String)
                    ?? (payload["content"] as? String)
                    ?? (payload["text"] as? String)
                    ?? ""
                let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty {
                    parts.append(clean)
                }
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    // MARK: - Event Parsing Helpers

    private static func museField(_ dict: [String: Any], key: String) -> String? {
        if let v = dict[key] as? String {
            let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return t }
        }
        if let nested = dict["payload"] as? [String: Any], let v = nested[key] as? String {
            let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return t }
        }
        return nil
    }

    private static func eventMessageID(ev: [String: Any], payload: [String: Any]) -> String? {
        museField(payload, key: "message_id")
            ?? museField(ev, key: "message_id")
            ?? museField(payload, key: "id")
            ?? museField(ev, key: "id")
    }

    private static func isSubagentEvent(ev: [String: Any], payload: [String: Any]) -> Bool {
        if (payload["is_subagent"] as? Bool) == true || (ev["is_subagent"] as? Bool) == true {
            return true
        }
        let agentType = ((payload["agent_type"] as? String) ?? (ev["agent_type"] as? String) ?? "").lowercased()
        return agentType == "subagent" || agentType == "sub_agent"
    }

    private static func userEventMatchesNode(ev: [String: Any], payload: [String: Any], nodeID: String) -> Bool {
        guard !nodeID.isEmpty else { return false }
        let keys = ["node_id", "client_node_id", "message_id", "id"]
        for k in keys {
            if let v = payload[k] as? String, v == nodeID { return true }
            if let v = ev[k] as? String, v == nodeID { return true }
        }
        if let meta = payload["metadata"] as? [String: Any],
           let v = meta["node_id"] as? String, v == nodeID {
            return true
        }
        return false
    }

    private static func extractAssistantTextFromMessageDone(ev: [String: Any], payload: [String: Any]) -> String {
        if let dt = (payload["display_text"] as? String) ?? (ev["display_text"] as? String),
           !dt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return dt
        }
        var transcriptDict: [String: Any]?
        if let rawDict = payload["transcript"] as? [String: Any] {
            transcriptDict = rawDict
        } else if let rawStr = payload["transcript"] as? String,
                  let data = rawStr.data(using: .utf8),
                  let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            transcriptDict = parsed
        }
        if let tDict = transcriptDict {
            if let dt = tDict["displayText"] as? String, !dt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return dt
            }
            if let msgs = tDict["messages"] as? [[String: Any]] {
                for m in msgs.reversed() {
                    if (m["role"] as? String) == "assistant",
                       let parts = m["content"] as? [[String: Any]] {
                        let joined = parts.compactMap { $0["text"] as? String }.joined()
                        if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            return joined
                        }
                    }
                }
            }
        }
        return ""
    }

    private static func isIdleActivity(_ code: String) -> Bool {
        ["", "idle", "ready", "done", "completed", "finished", "stopped", "error", "failed", "available", "standby"]
            .contains(code)
    }

    private static func isActiveActivity(_ code: String) -> Bool {
        ["thinking", "running", "working", "searching", "responding", "streaming", "generating", "tool_use", "executing", "planning", "browsing"]
            .contains(code)
    }

    private static func isStartupNotReadyError(_ message: String) -> Bool {
        let low = message.lowercased()
        return low.contains("startup_not_ready")
            || low.contains("not ready")
            || low.contains("starting up")
            || low.contains("http 503")
            || low.contains("http 502")
    }

    private static func extractMuseErrorDetail(from body: Data) -> String {
        guard !body.isEmpty else { return "" }
        if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            for key in ["error", "message", "detail", "reason"] {
                if let s = obj[key] as? String, !s.isEmpty {
                    return s
                }
            }
            if let nested = obj["error"] as? [String: Any], let msg = nested["message"] as? String, !msg.isEmpty {
                return msg
            }
        }
        let raw = String(data: body, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return String(raw.prefix(160))
    }

    // MARK: - 5. Subscription Quota Helpers (Next-Action)

    private static func postSubscriptionAction(
        cookieHeader: String,
        actionID: String
    ) async -> AccountQuotaSnapshot? {
        guard let url = URL(string: "\(origin)/") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.networkServiceType = .responsiveData
        for (k, v) in makeHeaders(cookieHeader: cookieHeader) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        req.setValue("text/x-component", forHTTPHeaderField: "Accept")
        req.setValue("text/plain;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue(actionID, forHTTPHeaderField: "Next-Action")
        req.httpBody = "[{\"includeAgreement\":true}]".data(using: .utf8)

        guard let (data, resp) = try? await APINetworkSession.streaming.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let body = String(data: data, encoding: .utf8) else {
            return nil
        }

        for line in body.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let firstBrace = trimmed.firstIndex(where: { $0 == "{" || $0 == "[" }) else { continue }
            let slice = String(trimmed[firstBrace...])
            if let jsonData = slice.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: jsonData),
               let found = findSubscription(in: obj, depth: 0) {
                return found
            }
        }
        return nil
    }

    private static func findSubscription(in value: Any, depth: Int) -> AccountQuotaSnapshot? {
        guard depth <= 8 else { return nil }
        if let dict = value as? [String: Any] {
            if let mapped = mapSubscriptionDict(dict) {
                return mapped
            }
            for child in dict.values {
                if let found = findSubscription(in: child, depth: depth + 1) {
                    return found
                }
            }
        } else if let arr = value as? [Any] {
            for item in arr {
                if let found = findSubscription(in: item, depth: depth + 1) {
                    return found
                }
            }
        }
        return nil
    }

    private static func mapSubscriptionDict(_ node: [String: Any]) -> AccountQuotaSnapshot? {
        let sub: [String: Any]
        if let nested = node["subscription"] as? [String: Any], nested["usage"] != nil {
            sub = nested
        } else {
            sub = node
        }
        guard let usage = sub["usage"] as? [String: Any] else { return nil }
        let usageKeys = ["state", "percentUsed", "percent_used", "quotaStatus", "quota_status"]
        guard usageKeys.contains(where: { usage[$0] != nil }) else { return nil }

        let stateStr = ((usage["state"] as? String) ?? "").uppercased()
        let qStatus = ((usage["quotaStatus"] as? String) ?? (usage["quota_status"] as? String) ?? "").uppercased()
        let tierName = (sub["tier"] as? [String: Any])?["name"] as? String
        let rowLabel = (sub["usageRowLabel"] as? String) ?? (sub["usage_row_label"] as? String)
        let resetEpoch: Double? = {
            for key in ["resetsAt", "resetAt", "resets_at"] {
                if let val = usage[key] as? Double { return val }
                if let val = usage[key] as? Int { return Double(val) }
            }
            return nil
        }()
        let resetISO: String? = (usage["resetsAt"] as? String)
            ?? (usage["resetAt"] as? String)
            ?? (usage["resets_at"] as? String)
        let resetText = ProtocolDateHelper.formatResetCountdown(isoString: resetISO)
            ?? ProtocolDateHelper.formatResetCountdown(epochValue: resetEpoch)

        let rawPct: Double? = (usage["percentUsed"] as? Double)
            ?? (usage["percent_used"] as? Double)
            ?? (usage["percentUsed"] as? Int).map(Double.init)

        let usedPct: Int? = {
            if stateStr == "UNLIMITED" { return nil }
            if let p = rawPct, p.isFinite {
                return Int(min(max(p, 0), 100).rounded())
            }
            if qStatus == "DEPLETED" { return 100 }
            return nil
        }()

        let planLabel = rowLabel ?? tierName ?? "Muse 额度"
        if stateStr == "UNLIMITED" {
            return AccountQuotaSnapshot(
                isLoggedIn: true,
                summaryText: "无限制",
                remainingPercent: 100,
                primaryLabel: planLabel,
                primaryValue: "无限额度",
                primarySubtext: resetText,
                primaryUsedPercent: 0
            )
        }

        if let up = usedPct {
            let rem = max(0, 100 - up)
            return AccountQuotaSnapshot(
                isLoggedIn: true,
                summaryText: rem == 0 ? "已用尽" : "余 \(rem)%",
                remainingPercent: rem,
                primaryLabel: planLabel,
                primaryValue: "已用 \(up)%（剩余 \(rem)%）",
                primarySubtext: resetText,
                primaryUsedPercent: up
            )
        }

        return AccountQuotaSnapshot(
            isLoggedIn: true,
            summaryText: tierName ?? "已登录",
            primaryLabel: planLabel,
            primaryValue: qStatus.isEmpty ? "正常" : qStatus,
            primarySubtext: resetText
        )
    }

    private static func discoverSubActionID(cookieHeader: String) async -> String? {
        guard let url = URL(string: "\(origin)/") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 15)
        for (k, v) in makeHeaders(cookieHeader: cookieHeader) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        req.setValue("navigate", forHTTPHeaderField: "sec-fetch-mode")
        req.setValue("document", forHTTPHeaderField: "sec-fetch-dest")
        guard let (data, _) = try? await APINetworkSession.streaming.data(for: req),
              let html = String(data: data, encoding: .utf8) else {
            return nil
        }

        let pattern = "/_next/static/[^\"']+\\.js"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let matches = regex.matches(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html))
        var paths: [String] = []
        for m in matches.prefix(40) {
            if let r = Range(m.range, in: html) {
                let p = String(html[r])
                if !paths.contains(p) { paths.append(p) }
            }
        }

        for path in paths {
            guard let jsURL = URL(string: "\(origin)\(path)") else { continue }
            var jsReq = URLRequest(url: jsURL, timeoutInterval: 10)
            for (k, v) in makeHeaders(cookieHeader: cookieHeader) {
                jsReq.setValue(v, forHTTPHeaderField: k)
            }
            jsReq.setValue("script", forHTTPHeaderField: "sec-fetch-dest")
            jsReq.setValue("no-cors", forHTTPHeaderField: "sec-fetch-mode")
            guard let (jsData, _) = try? await APINetworkSession.streaming.data(for: jsReq),
                  let js = String(data: jsData, encoding: .utf8) else {
                continue
            }
            if let range = js.range(of: "fetchSubscriptionAction") {
                let prefixText = String(js[..<range.lowerBound].suffix(240))
                let parts = prefixText.split(separator: "\"").reversed()
                for part in parts {
                    let s = String(part)
                    if (32...64).contains(s.count),
                       s.unicodeScalars.allSatisfy({
                           ($0.value >= 48 && $0.value <= 57)
                               || ($0.value >= 65 && $0.value <= 70)
                               || ($0.value >= 97 && $0.value <= 102)
                       }) {
                        return s
                    }
                }
            }
            if js.contains("includeAgreement"),
               let idRegex = try? NSRegularExpression(pattern: "\"([0-9a-fA-F]{32,64})\""),
               let idMatch = idRegex.firstMatch(in: js, range: NSRange(js.startIndex..<js.endIndex, in: js)),
               let idRange = Range(idMatch.range(at: 1), in: js) {
                return String(js[idRange])
            }
        }
        return nil
    }
}

// MARK: - Muse Noise Encrypted Transport Connection

private actor MuseNoiseConnection {
    enum StreamEvent: Sendable {
        case response(streamID: UInt64, status: UInt64, body: Data, endBody: Bool)
        case bodyChunk(streamID: UInt64, data: Data, endBody: Bool)
        case reset(streamID: UInt64, code: UInt64, reason: String)
    }

    enum ReadResult: Sendable {
        case event(StreamEvent)
        case timeout
        case fatal(String)
    }

    private let ws: URLSessionWebSocketTask
    private let receiver: ProtocolWSReceiver
    private let transport: NoiseTransport
    private var sendNonce: UInt64 = 0
    private var recvNonce: UInt64 = 0
    private var nextStreamID: UInt64 = 2
    private var assemblies: [UInt64: [Int: Data]] = [:]
    private var streamLineBufs: [UInt64: Data] = [:]
    private var queuedLines: [String] = []
    private var streamErrors: [UInt64: String] = [:]

    private init(ws: URLSessionWebSocketTask, receiver: ProtocolWSReceiver, transport: NoiseTransport) {
        self.ws = ws
        self.receiver = receiver
        self.transport = transport
    }

    static func connect(
        url: URL,
        origin: String,
        userAgent: String
    ) async -> PlatformProtocolOutcome<MuseNoiseConnection> {
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue(origin, forHTTPHeaderField: "Origin")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let session: URLSession
        let ws: URLSessionWebSocketTask
        switch await ProtocolWebSocketConnector.connect(
            request: req,
            timeoutSeconds: 15,
            maximumMessageSize: 8 * 1024 * 1024
        ) {
        case .open(let openedSession, let openedWS):
            session = openedSession
            ws = openedWS
        case .failed(let reason):
            return .fallbackWebView("Muse Noise WS 连接失败：\(reason)")
        }

        let receiver = ProtocolWSReceiver(ws: ws, ownedSession: session)
        await receiver.start()

        let initiator = NoiseXXInitiator()
        do {
            let msg1 = try initiator.writeMessage1()
            try await ws.send(.data(msg1))
        } catch {
            await receiver.close()
            return .fallbackWebView("Muse Noise 握手发送失败：\(error.localizedDescription)")
        }

        // 等待 Msg2（最多 15 秒）
        let msg2Deadline = Date().addingTimeInterval(15)
        var msg2Data: Data?
        while Date() < msg2Deadline {
            if Task.isCancelled {
                await receiver.close()
                return .fallbackWebView("已取消发送")
            }
            let rem = max(0.1, msg2Deadline.timeIntervalSinceNow)
            guard let item = await receiver.next(timeoutSeconds: rem) else {
                await receiver.close()
                return .fallbackWebView("Muse Noise 握手读取超时")
            }
            switch item {
            case .data(let d):
                msg2Data = d
            case .text:
                continue
            case .closed(let reason):
                await receiver.close()
                return .fallbackWebView(reason)
            }
            if msg2Data != nil { break }
        }

        guard let msg2 = msg2Data else {
            await receiver.close()
            return .fallbackWebView("Muse Noise 未收到 Msg2")
        }

        let payload2: Data
        do {
            payload2 = try initiator.readMessage2(msg2)
        } catch {
            await receiver.close()
            return .fallbackWebView("Muse Noise 握手解密失败：\(error.localizedDescription)")
        }

        if let marker = "confidential".data(using: .utf8), payload2.range(of: marker) != nil {
            await receiver.close()
            return .fallbackWebView("Muse 机密实例 (CVM) 需走网页端验证。")
        }

        let transport: NoiseTransport
        do {
            let msg3 = try initiator.writeMessage3()
            try await ws.send(.data(msg3))
            transport = try initiator.intoTransport()
        } catch {
            await receiver.close()
            return .fallbackWebView("Muse Noise 握手收尾失败：\(error.localizedDescription)")
        }

        return .ok(MuseNoiseConnection(ws: ws, receiver: receiver, transport: transport))
    }

    func close() async {
        await receiver.close()
    }

    func allocStreamID() -> UInt64 {
        let id = nextStreamID
        nextStreamID &+= 1
        return id
    }

    func popQueuedLine() -> String? {
        guard !queuedLines.isEmpty else { return nil }
        return queuedLines.removeFirst()
    }

    func recordStreamError(streamID: UInt64, message: String) {
        streamErrors[streamID] = message
    }

    func consumeStreamError(for streamID: UInt64) -> String? {
        streamErrors.removeValue(forKey: streamID)
    }

    func sendRequest(
        streamID: UInt64,
        service: UInt64,
        verb: String,
        path: String,
        body: Data
    ) async throws {
        var app = SimplePbWriter()
            .string(1, verb)
            .string(2, path)
            .bytes(
                3,
                SimplePbWriter()
                    .string(1, "Accept-Encoding")
                    .string(2, "identity")
                    .finish()
            )
        if verb != "GET" || !body.isEmpty {
            app = app.bytes(
                3,
                SimplePbWriter()
                    .string(1, "content-type")
                    .string(2, "application/json")
                    .finish()
            )
        }
        if !body.isEmpty {
            app = app.bytes(4, body)
        }
        let appBytes = app.bool(5, true).finish()
        let serviceFrame = SimplePbWriter()
            .uint(1, streamID)
            .bytes(2, appBytes)
            .finish()

        var srWriter = SimplePbWriter()
        if service != 0 {
            srWriter = srWriter.uint(1, service)
        }
        let serviceReq = srWriter.bytes(2, serviceFrame).finish()

        let chunkSize = 60_000
        let total = max(1, (serviceReq.count + chunkSize - 1) / chunkSize)
        let chunkID = UInt64.random(in: 1...UInt64(1 << 52))

        for i in 0..<total {
            let start = i * chunkSize
            let end = min((i + 1) * chunkSize, serviceReq.count)
            let slice = Data(serviceReq[start..<end])
            let plain = SimplePbWriter()
                .uint(1, chunkID)
                .uint(2, UInt64(i))
                .uint(3, UInt64(total))
                .bytes(4, slice)
                .finish()
            let encrypted = try transport.encrypt(nonce: sendNonce, plaintext: plain)
            sendNonce &+= 1
            try await ws.send(.data(encrypted))
        }
    }

    func readNextEvent(timeoutSeconds: Double) async -> ReadResult {
        let safeTimeout = timeoutSeconds.isFinite ? min(max(timeoutSeconds, 0.05), 300.0) : 15.0
        let deadline = Date().addingTimeInterval(safeTimeout)
        while Date() < deadline {
            if Task.isCancelled { return .timeout }
            let rem = max(0.05, deadline.timeIntervalSinceNow)
            guard let item = await receiver.next(timeoutSeconds: rem) else {
                return .timeout
            }
            let rawFrame: Data
            switch item {
            case .data(let d):
                rawFrame = d
            case .text:
                continue
            case .closed(let msg):
                return .fatal(msg)
            }

            let plain: Data
            do {
                plain = try transport.decrypt(nonce: recvNonce, ciphertext: rawFrame)
                recvNonce &+= 1
            } catch {
                return .fatal("Muse Noise 解密失败：\(error.localizedDescription)")
            }

            guard let nf = SimplePbDecoder.decode(plain) else { continue }
            let chunkID = SimplePbDecoder.first(nf, field: 1)?.intValue ?? 0
            let rawIdx = SimplePbDecoder.first(nf, field: 2)?.intValue ?? 0
            let rawTotal = SimplePbDecoder.first(nf, field: 3)?.intValue ?? 1
            let part = SimplePbDecoder.first(nf, field: 4)?.bytesValue ?? Data()

            guard let idx = Int(exactly: rawIdx),
                  let total = Int(exactly: rawTotal),
                  idx >= 0,
                  total >= 0,
                  total <= 2048 else {
                continue
            }

            let whole: Data
            if total <= 1 {
                whole = part
            } else {
                guard idx < total else { continue }
                if assemblies.count >= 64, assemblies[chunkID] == nil {
                    assemblies.removeAll()
                }
                var bucket = assemblies[chunkID] ?? [:]
                bucket[idx] = part
                if bucket.count < total {
                    assemblies[chunkID] = bucket
                    continue
                }
                var joined = Data()
                for i in 0..<total {
                    if let p = bucket[i] {
                        joined.append(p)
                    }
                }
                assemblies.removeValue(forKey: chunkID)
                whole = joined
            }

            guard let sr = SimplePbDecoder.decode(whole),
                  let sfBytes = SimplePbDecoder.first(sr, field: 1)?.bytesValue,
                  let sf = SimplePbDecoder.decode(sfBytes) else {
                continue
            }
            let streamID = SimplePbDecoder.first(sf, field: 1)?.intValue ?? 0

            if let rBytes = SimplePbDecoder.first(sf, field: 3)?.bytesValue,
               let rf = SimplePbDecoder.decode(rBytes) {
                let status = SimplePbDecoder.first(rf, field: 1)?.intValue ?? 200
                let body = SimplePbDecoder.first(rf, field: 3)?.bytesValue ?? Data()
                let endBody = (SimplePbDecoder.first(rf, field: 4)?.intValue ?? 0) != 0
                return .event(.response(streamID: streamID, status: status, body: body, endBody: endBody))
            } else if let bcBytes = SimplePbDecoder.first(sf, field: 4)?.bytesValue,
                      let bf = SimplePbDecoder.decode(bcBytes) {
                let data = SimplePbDecoder.first(bf, field: 1)?.bytesValue ?? Data()
                let endBody = (SimplePbDecoder.first(bf, field: 2)?.intValue ?? 0) != 0
                return .event(.bodyChunk(streamID: streamID, data: data, endBody: endBody))
            } else if let rstBytes = SimplePbDecoder.first(sf, field: 5)?.bytesValue,
                      let rst = SimplePbDecoder.decode(rstBytes) {
                let code = SimplePbDecoder.first(rst, field: 1)?.intValue ?? 0
                let reasonData = SimplePbDecoder.first(rst, field: 2)?.bytesValue ?? Data()
                let reason = String(data: reasonData, encoding: .utf8) ?? ""
                return .event(.reset(streamID: streamID, code: code, reason: reason))
            }
        }
        return .timeout
    }

    func pushStreamBytes(streamID: UInt64, bytes: Data, endBody: Bool) {
        if !bytes.isEmpty {
            var buf = streamLineBufs[streamID] ?? Data()
            buf.append(bytes)
            // 防止异常超大单行无换行符导致内存暴涨
            if buf.count > 4 * 1024 * 1024 {
                buf.removeAll(keepingCapacity: false)
            }
            while let nlIndex = buf.firstIndex(of: 0x0A) {
                let lineData = Data(buf[buf.startIndex..<nlIndex])
                buf.removeSubrange(buf.startIndex...nlIndex)
                if let rawLine = String(data: lineData, encoding: .utf8) {
                    enqueueCleanedLine(rawLine)
                }
            }
            if !buf.isEmpty,
               buf.count <= 512 * 1024,
               let text = String(data: buf, encoding: .utf8) {
                let cleaned = cleanSSEDataPrefix(text)
                if !cleaned.isEmpty,
                   cleaned.hasSuffix("}"),
                   let checkData = cleaned.data(using: .utf8),
                   (try? JSONSerialization.jsonObject(with: checkData)) != nil {
                    enqueueCleanedLine(cleaned)
                    buf.removeAll()
                }
            }
            streamLineBufs[streamID] = buf
        }
        if endBody, let rem = streamLineBufs.removeValue(forKey: streamID), !rem.isEmpty {
            if let text = String(data: rem, encoding: .utf8) {
                enqueueCleanedLine(text)
            }
        }
    }

    private func cleanSSEDataPrefix(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("data:") {
            return String(trimmed.dropFirst("data:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    private func enqueueCleanedLine(_ raw: String) {
        let cleaned = cleanSSEDataPrefix(raw)
        if !cleaned.isEmpty {
            if queuedLines.count >= 2048 {
                queuedLines.removeFirst()
            }
            queuedLines.append(cleaned)
        }
    }

    func awaitSubscribeAck(timeoutSeconds: Double) async -> String? {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            let rem = max(0.05, deadline.timeIntervalSinceNow)
            switch await readNextEvent(timeoutSeconds: rem) {
            case .event(.response(let sid, let status, let body, let endBody)):
                if sid == 1 {
                    if !(200...299).contains(status) {
                        return "Muse /chat/subscribe 返回 HTTP \(status)"
                    }
                    pushStreamBytes(streamID: 1, bytes: body, endBody: endBody)
                    return nil
                } else if (200...299).contains(status) {
                    pushStreamBytes(streamID: sid, bytes: body, endBody: endBody)
                } else {
                    recordStreamError(streamID: sid, message: "HTTP \(status)")
                }
            case .event(.bodyChunk(let sid, let data, let endBody)):
                pushStreamBytes(streamID: sid, bytes: data, endBody: endBody)
            case .event(.reset(let sid, let code, let reason)):
                if sid == 1 {
                    return "Muse /chat/subscribe 重置(\(code))：\(reason)"
                }
                recordStreamError(streamID: sid, message: "重置(\(code))：\(reason)")
            case .timeout:
                return nil
            case .fatal(let msg):
                return msg
            }
        }
        return nil
    }

    func unaryRequest(
        service: UInt64,
        verb: String,
        path: String,
        body: Data,
        timeoutSeconds: Double
    ) async -> (UInt64, Data)? {
        let targetSID = allocStreamID()
        do {
            try await sendRequest(streamID: targetSID, service: service, verb: verb, path: path, body: body)
        } catch {
            return nil
        }

        var status: UInt64 = 200
        var respData = Data()
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            let rem = max(0.05, deadline.timeIntervalSinceNow)
            switch await readNextEvent(timeoutSeconds: rem) {
            case .event(.response(let sid, let st, let b, let endBody)):
                if sid == targetSID {
                    status = st
                    respData.append(b)
                    if endBody { return (status, respData) }
                } else if (200...299).contains(st) {
                    pushStreamBytes(streamID: sid, bytes: b, endBody: endBody)
                }
            case .event(.bodyChunk(let sid, let d, let endBody)):
                if sid == targetSID {
                    respData.append(d)
                    if endBody { return (status, respData) }
                } else {
                    pushStreamBytes(streamID: sid, bytes: d, endBody: endBody)
                }
            case .event(.reset(let sid, _, _)):
                if sid == targetSID { return nil }
            case .timeout, .fatal:
                return respData.isEmpty ? nil : (status, respData)
            }
        }
        return respData.isEmpty ? nil : (status, respData)
    }
}
