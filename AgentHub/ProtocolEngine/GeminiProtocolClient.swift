import Foundation

/// Gemini 网页版原生协议客户端（基于 https://gemini.google.com）：
/// - 使用导入或同步的 Google Cookie（含 __Secure-1PSID）获取 SNlM0e / bl / f.sid 令牌与账号邮箱
/// - 严格使用 application/x-www-form-urlencoded 编码，防止提示词中的 + / & / = 损坏请求体
/// - 缓存的 SNlM0e 失效时自动强制刷新一次并重试，支持多轮上下文记忆（gemini://cid/rid/rcid）
enum GeminiProtocolClient {
    private static let appURL = "https://gemini.google.com/app"
    private static let generateURL =
        "https://gemini.google.com/_/BardChatUi/data/assistant.lamda.BardFrontendService/StreamGenerate"
    private static let defaultBL = "boq_assistant-bard-web-server_20260101.00_p0"

    struct SessionInfo: Sendable {
        let snlm0e: String
        let bl: String
        let fsid: String
        let email: String?
        let displayName: String?
        let planHint: String?
        let fetchedAt: Date
    }

    private actor SessionCache {
        var map: [UUID: SessionInfo] = [:]
        func get(_ id: UUID) -> SessionInfo? {
            guard let info = map[id], Date().timeIntervalSince(info.fetchedAt) < 540 else {
                return nil
            }
            return info
        }
        func set(_ id: UUID, info: SessionInfo) { map[id] = info }
        func remove(_ id: UUID) { map.removeValue(forKey: id) }
    }

    private static let cache = SessionCache()

    // MARK: - Status & Session Check

    static func fetchStatusAndQuota(
        accountID: UUID,
        cookieHeader: String
    ) async -> PlatformProtocolOutcome<AccountQuotaSnapshot> {
        switch await resolveSession(accountID: accountID, cookieHeader: cookieHeader, forceRefresh: true) {
        case .ok(let info):
            let plan = info.planHint ?? "Gemini 网页版"
            return .ok(
                AccountQuotaSnapshot(
                    isLoggedIn: true,
                    email: info.email,
                    displayName: info.displayName,
                    summaryText: plan,
                    primaryLabel: "账号与套餐",
                    primaryValue: plan,
                    primarySubtext: info.email ?? "SNlM0e 会话有效 · 原生直连就绪"
                )
            )
        case .needsAuth(let msg):
            return .needsAuth(msg)
        case .fallbackWebView(let msg):
            return .fallbackWebView(msg)
        }
    }

    static func resolveSession(
        accountID: UUID,
        cookieHeader: String,
        forceRefresh: Bool
    ) async -> PlatformProtocolOutcome<SessionInfo> {
        let cleanCookie = cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AccountCookieStore.extractCookieValue(named: "__Secure-1PSID", from: cleanCookie) != nil else {
            return .needsAuth("缺少 Gemini 登录 Cookie（需包含 __Secure-1PSID），请在外部浏览器登录 gemini.google.com 后导入 Cookie，或切到网页窗口登录。")
        }

        if !forceRefresh, let cached = await cache.get(accountID) {
            return .ok(cached)
        }

        guard let url = URL(string: appURL) else {
            return .fallbackWebView("Gemini 地址无效")
        }

        var req = URLRequest(url: url, timeoutInterval: 22)
        req.httpMethod = "GET"
        req.networkServiceType = .responsiveData
        req.setValue(PlatformProtocolRouter.desktopChromeUA, forHTTPHeaderField: "User-Agent")
        req.setValue(cleanCookie, forHTTPHeaderField: "Cookie")
        req.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        req.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")

        do {
            let (data, resp) = try await APINetworkSession.streaming.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return .fallbackWebView("Gemini 页面响应异常")
            }
            if http.url?.host?.lowercased().contains("accounts.google.com") == true || http.statusCode == 401 || http.statusCode == 403 {
                await cache.remove(accountID)
                return .needsAuth("Gemini 登录态已失效，请重新导入最新 Cookie。")
            }
            guard let html = String(data: data, encoding: .utf8) else {
                return .fallbackWebView("读取 Gemini 页面失败")
            }
            guard let snlm0e = extractWIZToken("SNlM0e", from: html) else {
                await cache.remove(accountID)
                return .needsAuth("未能提取 Gemini 会话令牌 (SNlM0e)，Cookie 可能已过期，请从浏览器重新导出粘贴。")
            }

            let bl = extractWIZToken("cfb2h", from: html) ?? defaultBL
            let fsid = extractWIZToken("FdrFJe", from: html) ?? ""
            let email = extractWIZToken("oPEP7c", from: html).flatMap { $0.contains("@") ? $0 : nil }
            let displayName = email?.split(separator: "@").first.map(String.init)
            let planHint: String? = {
                if html.contains("Gemini Ultra") || html.contains("AI Ultra") { return "AI Ultra" }
                if html.contains("Gemini Advanced") || html.contains("AI Pro") { return "AI Pro" }
                return "已登录"
            }()

            let info = SessionInfo(
                snlm0e: snlm0e,
                bl: bl,
                fsid: fsid,
                email: email,
                displayName: displayName,
                planHint: planHint,
                fetchedAt: Date()
            )
            await cache.set(accountID, info: info)
            return .ok(info)
        } catch {
            return .fallbackWebView("连接 Gemini 失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Native StreamGenerate Chat

    static func sendMessage(
        prompt: String,
        accountID: UUID,
        boundThreadState: String,
        cookieHeader: String,
        onProgress: @escaping @Sendable (String) -> Void
    ) async -> PlatformProtocolOutcome<PlatformProtocolReply> {
        let cleanCookie = cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines)

        // 若缓存的 SNlM0e 刚过期，自动强制刷新令牌并重试一次
        for attempt in 0..<2 {
            let forceRefresh = (attempt == 1)
            let session: SessionInfo
            switch await resolveSession(accountID: accountID, cookieHeader: cleanCookie, forceRefresh: forceRefresh) {
            case .ok(let s):
                session = s
            case .needsAuth(let msg):
                return .needsAuth(msg)
            case .fallbackWebView(let msg):
                return .fallbackWebView(msg)
            }

            let result = await performStreamGenerate(
                prompt: prompt,
                accountID: accountID,
                session: session,
                boundThreadState: boundThreadState,
                cookieHeader: cleanCookie,
                onProgress: onProgress
            )
            switch result {
            case .needsAuth where attempt == 0:
                await cache.remove(accountID)
                continue
            default:
                return result
            }
        }

        return .needsAuth("Gemini 登录态已失效，请重新导入最新 Cookie。")
    }

    private static func performStreamGenerate(
        prompt: String,
        accountID: UUID,
        session: SessionInfo,
        boundThreadState: String,
        cookieHeader: String,
        onProgress: @escaping @Sendable (String) -> Void
    ) async -> PlatformProtocolOutcome<PlatformProtocolReply> {
        let (cid, rid, rcid) = parseThreadState(boundThreadState)
        let innerArray: [Any] = [
            [prompt],
            NSNull(),
            [cid, rid, rcid]
        ]
        guard let innerData = try? JSONSerialization.data(withJSONObject: innerArray),
              let innerStr = String(data: innerData, encoding: .utf8),
              let outerData = try? JSONSerialization.data(withJSONObject: [NSNull(), innerStr]),
              let fReq = String(data: outerData, encoding: .utf8) else {
            return .fallbackWebView("构造 Gemini 请求体失败")
        }

        let reqID = Int.random(in: 100_000...999_999)
        var comps = URLComponents(string: generateURL)
        var queryItems = [URLQueryItem(name: "bl", value: session.bl)]
        if !session.fsid.isEmpty {
            queryItems.append(URLQueryItem(name: "f.sid", value: session.fsid))
        }
        queryItems.append(URLQueryItem(name: "_reqid", value: "\(reqID)"))
        queryItems.append(URLQueryItem(name: "rt", value: "c"))
        comps?.queryItems = queryItems

        guard let postURL = comps?.url else {
            return .fallbackWebView("Gemini 接口地址无效")
        }

        // 严格表单编码（修复 + / & / = 未编码导致报错）
        let formBody = ProtocolURLFormEncoder.encode([
            ("at", session.snlm0e),
            ("f.req", fReq)
        ])

        var req = URLRequest(url: postURL, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.networkServiceType = .responsiveData
        req.setValue(PlatformProtocolRouter.desktopChromeUA, forHTTPHeaderField: "User-Agent")
        req.setValue("application/x-www-form-urlencoded;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue("https://gemini.google.com", forHTTPHeaderField: "Origin")
        req.setValue("https://gemini.google.com/", forHTTPHeaderField: "Referer")
        req.setValue("1", forHTTPHeaderField: "x-same-domain")
        req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        req.httpBody = formBody.data(using: .utf8)

        do {
            let (bytes, resp) = try await APINetworkSession.streaming.bytes(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return .fallbackWebView("Gemini 响应异常")
            }
            if http.statusCode == 401 || http.statusCode == 403 || http.url?.host?.lowercased().contains("accounts.google.com") == true {
                await cache.remove(accountID)
                return .needsAuth("Gemini 登录态已失效，请重新导入 Cookie。")
            }
            if http.statusCode == 429 {
                return .fallbackWebView("当前账号触发 Gemini 频率/额度上限 (HTTP 429)，请稍后再试或切换另一个账号。")
            }
            guard (200...299).contains(http.statusCode) else {
                return .fallbackWebView("Gemini 返回 HTTP \(http.statusCode)")
            }

            var latestText = ""
            var latestCID = cid
            var latestRID = rid
            var latestRCID = rcid

            for try await line in bytes.lines {
                if Task.isCancelled { break }
                var trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix(")]}'") {
                    trimmed = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                guard trimmed.hasPrefix("[") else { continue }
                let parsed = parseFrameLine(trimmed)
                if parsed.authError {
                    await cache.remove(accountID)
                    return .needsAuth("Gemini 鉴权错误，请重新导入最新 Cookie。")
                }
                if parsed.rateLimited {
                    return .fallbackWebView("当前账号触发 Gemini 频率/额度上限，请稍后再试或切换另一个账号。")
                }
                if let c = parsed.cid { latestCID = c }
                if let r = parsed.rid { latestRID = r }
                if let rc = parsed.rcid { latestRCID = rc }
                if let txt = parsed.text, !txt.isEmpty, txt != latestText {
                    latestText = txt
                    onProgress(txt)
                }
            }

            if !latestText.isEmpty {
                let nextThread = formatThreadState(cid: latestCID, rid: latestRID, rcid: latestRCID)
                return .ok(PlatformProtocolReply(text: latestText, boundThreadID: nextThread))
            }
            return .fallbackWebView("未能解析到 Gemini 回复内容，建议切换「网页窗口」确认账号状态。")
        } catch {
            return .fallbackWebView("Gemini 请求失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Frame & Token Helpers

    private struct FrameResult {
        var cid: String?
        var rid: String?
        var rcid: String?
        var text: String?
        var authError: Bool = false
        var rateLimited: Bool = false
    }

    private static func parseFrameLine(_ line: String) -> FrameResult {
        var result = FrameResult()
        guard let data = line.data(using: .utf8),
              let outer = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            return result
        }

        for item in outer {
            guard let arr = item as? [Any],
                  let tag = arr.first as? String else { continue }

            if tag == "er" || tag == "err" {
                if arr.count > 4, let code = arr[4] as? Int {
                    if [1013, 1037, 1050, 1052].contains(code) { result.authError = true }
                    if code == 429 || code == 1060 { result.rateLimited = true }
                }
                continue
            }

            guard tag == "wrb.fr", arr.count > 2 else { continue }
            if arr.count > 5, let codes = arr[5] as? [Any], let code = codes.first as? Int {
                if [1013, 1037, 1050, 1052].contains(code) { result.authError = true }
                if code == 429 || code == 1060 { result.rateLimited = true }
            }

            guard let innerStr = arr[2] as? String,
                  let innerData = innerStr.data(using: .utf8),
                  let inner = try? JSONSerialization.jsonObject(with: innerData) as? [Any] else {
                continue
            }

            if inner.count > 1, let meta = inner[1] as? [Any] {
                if let c = meta.first as? String, !c.isEmpty { result.cid = c }
                if meta.count > 1, let r = meta[1] as? String, !r.isEmpty { result.rid = r }
            }

            if inner.count > 4,
               let candidates = inner[4] as? [Any],
               let firstCand = candidates.first as? [Any] {
                if let rc = firstCand.first as? String, !rc.isEmpty {
                    result.rcid = rc
                }
                if firstCand.count > 1,
                   let textArr = firstCand[1] as? [Any],
                   let rawTxt = textArr.first as? String {
                    let cleaned = cleanReplyText(rawTxt)
                    if !cleaned.isEmpty {
                        result.text = cleaned
                    }
                }
            }
        }
        return result
    }

    private static func cleanReplyText(_ raw: String) -> String {
        raw.components(separatedBy: "\n")
            .filter { line in
                let t = line.trimmingCharacters(in: .whitespaces)
                return !t.hasPrefix("http://googleusercontent.com/image_collection/")
                    && !t.hasPrefix("https://googleusercontent.com/image_collection/")
            }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractWIZToken(_ key: String, from html: String) -> String? {
        let pattern = "\"\(key)\":\"([^\"]+)\""
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        guard let match = regex.firstMatch(in: html, range: range),
              match.numberOfRanges > 1,
              let valueRange = Range(match.range(at: 1), in: html) else {
            return nil
        }
        let val = String(html[valueRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        return val.isEmpty ? nil : val
    }

    private static func parseThreadState(_ raw: String) -> (String, String, String) {
        guard raw.hasPrefix("gemini://") else { return ("", "", "") }
        let rest = String(raw.dropFirst("gemini://".count))
        let parts = rest.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        let c = parts.indices.contains(0) ? parts[0] : ""
        let r = parts.indices.contains(1) ? parts[1] : ""
        let rc = parts.indices.contains(2) ? parts[2] : ""
        return (c, r, rc)
    }

    private static func formatThreadState(cid: String, rid: String, rcid: String) -> String? {
        guard !cid.isEmpty || !rid.isEmpty || !rcid.isEmpty else { return nil }
        return "gemini://\(cid)/\(rid)/\(rcid)"
    }
}
