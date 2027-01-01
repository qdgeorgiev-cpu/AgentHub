import Foundation

/// Hark 原生协议客户端（基于 https://app.hark.com/api）：
/// - 会话与账号信息：GET /api/auth/get-session & /api/profile
/// - 实时额度与重置倒计时：GET /api/billing/summary
/// - 原生对话与流式轮询：GET /api/conversations/main -> POST /api/messages/send -> GET /api/sync/poll
/// - 完整支持 Hark v2 snapshot(data.messages 数组/字典) 与 patches(data 数组) 帧格式、多气泡顺序拼接及授权确认检测
enum HarkProtocolClient {
    private static let apiBase = "https://app.hark.com/api"

    private static func makeRequest(
        url: URL,
        method: String = "GET",
        cookieHeader: String,
        timeout: TimeInterval = 25
    ) -> URLRequest {
        var req = URLRequest(url: url, timeoutInterval: timeout)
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
                for: makeRequest(url: sessionURL, cookieHeader: cleanCookie, timeout: 20)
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

            // 并发补充 Profile 与实时额度
            if email == nil, let profURL = URL(string: "\(apiBase)/profile") {
                if let (profData, profResp) = try? await APINetworkSession.streaming.data(
                    for: makeRequest(url: profURL, cookieHeader: cleanCookie, timeout: 15)
                ), let pHttp = profResp as? HTTPURLResponse, (200...299).contains(pHttp.statusCode),
                   let profJSON = try? JSONSerialization.jsonObject(with: profData) as? [String: Any] {
                    email = (profJSON["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    if name == nil {
                        name = (profJSON["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
            }

            if let billURL = URL(string: "\(apiBase)/billing/summary") {
                let (billData, billResp) = try await APINetworkSession.streaming.data(
                    for: makeRequest(url: billURL, cookieHeader: cleanCookie, timeout: 18)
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

    // MARK: - Native Chat Send + Fast Poll Streaming

    private struct MsgState {
        var id: String
        var role: String
        var content: String
        var isStreaming: Bool
        var jobStatus: String
        var error: String?
        var firstSeenOrder: Int
    }

    private struct PollStore {
        var messages: [String: MsgState] = [:]
        var nextOrder: Int = 1

        mutating func order(for id: String) -> Int {
            if let existing = messages[id], existing.firstSeenOrder > 0 {
                return existing.firstSeenOrder
            }
            let v = nextOrder
            nextOrder += 1
            return v
        }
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
        var usedBound = !boundConversationID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
        var store = PollStore()
        var beforeIDs = Set<String>()
        var prePollOK = false

        func runPrePoll() async {
            store = PollStore()
            beforeIDs = []
            prePollOK = false
            if let preFrames = try? await pollFrames(
                cid: cid,
                managerID: managerID,
                cookieHeader: cleanCookie,
                timeout: 12
            ) {
                for frame in preFrames {
                    applyFrame(frame, into: &store)
                }
                beforeIDs = Set(store.messages.keys)
                prePollOK = true
            }
        }

        await runPrePoll()

        var responseMessageID = UUID().uuidString.lowercased()
        var sendSucceeded = false
        var lastSendError = "Hark 发送消息失败"

        for attempt in 0..<2 {
            if attempt > 0 {
                guard usedBound else { break }
                switch await fetchMainConversationID(cookieHeader: cleanCookie, timezone: tz) {
                case .ok(let freshCID):
                    cid = freshCID
                case .needsAuth(let msg):
                    return .needsAuth(msg)
                case .fallbackWebView(let msg):
                    return .fallbackWebView(msg)
                }
                usedBound = false
                responseMessageID = UUID().uuidString.lowercased()
                await runPrePoll()
            }

            var sendComps = URLComponents(string: "\(apiBase)/messages/send")
            sendComps?.queryItems = [URLQueryItem(name: "cid", value: cid)]
            guard let sendURL = sendComps?.url else {
                return .fallbackWebView("Hark 发送接口地址无效")
            }

            var sendReq = makeRequest(url: sendURL, method: "POST", cookieHeader: cleanCookie, timeout: 30)
            sendReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let bodyObj: [String: Any] = [
                "timezone": tz,
                "conversationId": cid,
                "message": prompt,
                "idempotencyKey": UUID().uuidString.lowercased(),
                "responseMessageId": responseMessageID
            ]
            sendReq.httpBody = try? JSONSerialization.data(withJSONObject: bodyObj)

            do {
                let (data, resp) = try await APINetworkSession.streaming.data(for: sendReq)
                guard let http = resp as? HTTPURLResponse else {
                    lastSendError = "Hark 发送响应异常"
                    break
                }
                if http.statusCode == 401 || http.statusCode == 403 {
                    return .needsAuth("Hark 登录已过期，请重新登录或导入最新 Cookie。")
                }
                if (200...299).contains(http.statusCode) {
                    sendSucceeded = true
                    break
                }
                let raw = String(data: data, encoding: .utf8) ?? ""
                lastSendError = "Hark 发送失败 (HTTP \(http.statusCode))：\(String(raw.prefix(160)))"
                if !(usedBound && [400, 404, 422].contains(http.statusCode)) {
                    break
                }
            } catch {
                lastSendError = "发送 Hark 消息失败：\(error.localizedDescription)"
                break
            }
        }

        guard sendSucceeded else {
            return .fallbackWebView(lastSendError)
        }

        // 立刻开始第一次轮询（0 延迟），随后按 220ms（流式中）/ 320ms（首包等待）高速刷新
        let startedAt = Date()
        let hardDeadline = startedAt.addingTimeInterval(150)
        var idleDeadline = startedAt.addingTimeInterval(45)
        var lastEmitted = ""
        var settledPolls = 0

        while Date() < hardDeadline && Date() < idleDeadline {
            if Task.isCancelled { break }

            do {
                let frames = try await pollFrames(
                    cid: cid,
                    managerID: managerID,
                    cookieHeader: cleanCookie,
                    timeout: 20
                )
                for frame in frames {
                    applyFrame(frame, into: &store)
                }
            } catch let err as NSError where err.code == 401 || err.code == 403 {
                return .needsAuth("Hark 登录已过期")
            } catch {
                try? await Task.sleep(nanoseconds: 350_000_000)
                continue
            }

            let expOrder = (!prePollOK) ? store.messages[responseMessageID]?.firstSeenOrder : nil
            let candidates = store.messages.values
                .filter { msg in
                    guard msg.role.caseInsensitiveCompare("assistant") == .orderedSame,
                          !beforeIDs.contains(msg.id) else {
                        return false
                    }
                    if !prePollOK {
                        return msg.id == responseMessageID || (expOrder != nil && msg.firstSeenOrder > expOrder!)
                    }
                    return true
                }
                .sorted { a, b in
                    if a.firstSeenOrder != b.firstSeenOrder {
                        return a.firstSeenOrder < b.firstSeenOrder
                    }
                    return a.id < b.id
                }

            if !candidates.isEmpty {
                // 检查是否需要网页授权确认或报错
                for msg in candidates {
                    let low = msg.jobStatus.lowercased()
                    if [
                        "waiting_approval", "requires_action", "pending_approval",
                        "awaiting_confirmation", "waiting_confirmation",
                        "approval_required", "needs_approval", "requires_approval"
                    ].contains(low) {
                        return .fallbackWebView(
                            msg.error ?? "Hark 当前操作需要授权确认，请切到「网页窗口」点击确认。"
                        )
                    }
                    if ["failed", "error", "cancelled"].contains(low) || (msg.error != nil && msg.content.isEmpty) {
                        return .fallbackWebView(msg.error ?? "Hark 任务状态异常（\(msg.jobStatus)）")
                    }
                }

                // 合并本轮所有助手气泡文本
                var parts: [String] = []
                for msg in candidates {
                    let t = msg.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty && !parts.contains(t) {
                        parts.append(t)
                    }
                }
                let combined = parts.joined(separator: "\n\n")

                let anyActive = candidates.contains { msg in
                    let low = msg.jobStatus.lowercased()
                    return msg.isStreaming || ["running", "pending", "queued", "generating", "searching", "processing"].contains(low)
                }

                let prevLen = lastEmitted.count
                if !combined.isEmpty && combined != lastEmitted {
                    lastEmitted = combined
                    onProgress(combined)
                    idleDeadline = min(hardDeadline, Date().addingTimeInterval(45))
                } else if anyActive {
                    idleDeadline = min(hardDeadline, Date().addingTimeInterval(45))
                }

                if !combined.isEmpty && !anyActive {
                    if lastEmitted.count != prevLen {
                        settledPolls = 0
                    } else {
                        settledPolls += 1
                    }
                    let hasTerminal = candidates.contains {
                        ["completed", "done"].contains($0.jobStatus.lowercased())
                    }
                    let requiredPolls = hasTerminal ? 1 : 2
                    if settledPolls >= requiredPolls {
                        return .ok(PlatformProtocolReply(text: combined, boundThreadID: cid))
                    }
                } else {
                    settledPolls = 0
                }
            }

            let sleepNs: UInt64 = lastEmitted.isEmpty ? 320_000_000 : 220_000_000
            try? await Task.sleep(nanoseconds: sleepNs)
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
                for: makeRequest(url: url, cookieHeader: cookieHeader, timeout: 18)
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
        cookieHeader: String,
        timeout: TimeInterval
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
            for: makeRequest(url: url, cookieHeader: cookieHeader, timeout: timeout)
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

    private static func applyFrame(_ frame: [String: Any], into store: inout PollStore) {
        let kind = (frame["type"] as? String) ?? ""

        // 1. Hark v2 snapshot: {"type": "snapshot", "data": {"messages": [...] or {id: msg}}}
        if kind == "snapshot" || frame["messages"] != nil {
            let dataObj = (frame["data"] as? [String: Any]) ?? frame
            if let arr = dataObj["messages"] as? [[String: Any]] {
                for m in arr {
                    upsertMessage(fallbackID: nil, dict: m, into: &store)
                }
            } else if let dictMap = dataObj["messages"] as? [String: [String: Any]] {
                for (id, m) in dictMap {
                    upsertMessage(fallbackID: id, dict: m, into: &store)
                }
            }
        }

        // 2. Hark v2 patches: {"type": "patches", "data": [...]} (兼容顶层 patches / ops)
        let patches: [[String: Any]]
        if kind == "patches", let dataArr = frame["data"] as? [[String: Any]] {
            patches = dataArr
        } else if let pArr = frame["patches"] as? [[String: Any]] {
            patches = pArr
        } else if let oArr = frame["ops"] as? [[String: Any]] {
            patches = oArr
        } else {
            patches = []
        }

        for p in patches {
            let op = (p["op"] as? String) ?? (p["type"] as? String) ?? ""
            switch op {
            case "message_add", "entry_add":
                let entryKind = (p["entry"] as? String) ?? "message"
                if entryKind != "message" {
                    let low = entryKind.lowercased()
                    if low.contains("approval") || low.contains("permission") || low.contains("confirm") || low.contains("consent") || low.contains("authorize") {
                        let id = (p["id"] as? String) ?? (p["entryId"] as? String) ?? "hark-approval-prompt"
                        let ord = store.order(for: id)
                        store.messages[id] = MsgState(
                            id: id,
                            role: "assistant",
                            content: "",
                            isStreaming: false,
                            jobStatus: "requires_approval",
                            error: "Hark 当前操作需要授权确认，请切到「网页窗口」处理。",
                            firstSeenOrder: ord
                        )
                    }
                    continue
                }
                let id = (p["id"] as? String) ?? (p["messageId"] as? String)
                if let val = (p["value"] as? [String: Any]) ?? (p["message"] as? [String: Any]) {
                    upsertMessage(fallbackID: id, dict: val, into: &store)
                }

            case "message_update":
                guard let id = (p["id"] as? String) ?? (p["messageId"] as? String), !id.isEmpty else { continue }
                let fields = (p["fields"] as? [String: Any]) ?? p
                if var existing = store.messages[id] {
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
                    store.messages[id] = existing
                } else {
                    upsertMessage(fallbackID: id, dict: fields, into: &store)
                }

            default:
                continue
            }
        }
    }

    private static func upsertMessage(fallbackID: String?, dict: [String: Any], into store: inout PollStore) {
        guard let id = (dict["id"] as? String) ?? fallbackID, !id.isEmpty else { return }
        let existing = store.messages[id]
        let role = (dict["role"] as? String) ?? existing?.role ?? "assistant"
        let content = (dict["content"] as? String) ?? (dict["text"] as? String) ?? (dict["message"] as? String) ?? existing?.content ?? ""
        let isStreaming = (dict["isStreaming"] as? Bool) ?? existing?.isStreaming ?? false
        let jobStatus = (dict["jobStatus"] as? String) ?? existing?.jobStatus ?? ""
        let err = (dict["error"] as? String) ?? existing?.error
        let order = store.order(for: id)
        store.messages[id] = MsgState(
            id: id,
            role: role,
            content: content,
            isStreaming: isStreaming,
            jobStatus: jobStatus,
            error: err,
            firstSeenOrder: order
        )
    }

    private static func numberValue(_ raw: Any?) -> Double? {
        if let d = raw as? Double { return d }
        if let i = raw as? Int { return Double(i) }
        if let s = raw as? String { return Double(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }
}
