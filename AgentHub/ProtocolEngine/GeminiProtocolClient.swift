import Foundation

/// Gemini 网页版原生协议客户端（基于 https://gemini.google.com）：
/// - 使用导入或同步的 Google Cookie（含 __Secure-1PSID）获取 SNlM0e / bl / f.sid 令牌与账号邮箱
/// - 严格使用 application/x-www-form-urlencoded 编码，防止提示词中的 + / & / = 损坏请求体
/// - 缓存的 SNlM0e 失效时自动强制刷新一次并重试，支持多轮上下文记忆（gemini://cid/rid/rcid）
enum GeminiProtocolClient {
    private static let appURL = "https://gemini.google.com/app"
    private static let fallbackAppURL = "https://gemini.google.com/u/0/app"
    private static let rotateCookiesURL = "https://accounts.google.com/RotateCookies"
    private static let generateURL =
        "https://gemini.google.com/_/BardChatUi/data/assistant.lamda.BardFrontendService/StreamGenerate"
    private static let defaultBL = "boq_assistant-bard-web-server_20260101.00_p0"
    private static let chrome136UA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36"

    struct SessionInfo: Sendable {
        let snlm0e: String
        let bl: String
        let fsid: String
        let email: String?
        let displayName: String?
        let planHint: String?
        let effectiveCookieHeader: String
        let fetchedAt: Date
        let lastRotateAt: Date
    }

    private enum RotateResult: Sendable {
        case rotated(String)
        case unchanged
        case authFailed(String)
        case rateLimited
        case transientError(String)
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
            return .needsAuth("缺少 Gemini 登录 Cookie（需包含 __Secure-1PSID），请在独立登录窗口登录 Google，或从电脑浏览器导出 Cookie 粘贴。")
        }

        if !forceRefresh, let cached = await cache.get(accountID) {
            if Date().timeIntervalSince(cached.lastRotateAt) < 420 {
                return .ok(cached)
            }
            let rotateOutcome = await rotateCookies(cookieHeader: cached.effectiveCookieHeader)
            switch rotateOutcome {
            case .rotated(let newTS):
                let merged = mergeCookieValue(name: "__Secure-1PSIDTS", value: newTS, into: cached.effectiveCookieHeader)
                AccountCookieStore.shared.saveCookieHeader(merged, for: accountID)
                let updated = SessionInfo(
                    snlm0e: cached.snlm0e,
                    bl: cached.bl,
                    fsid: cached.fsid,
                    email: cached.email,
                    displayName: cached.displayName,
                    planHint: cached.planHint,
                    effectiveCookieHeader: merged,
                    fetchedAt: cached.fetchedAt,
                    lastRotateAt: Date()
                )
                await cache.set(accountID, info: updated)
                return .ok(updated)
            case .authFailed(let msg):
                await cache.remove(accountID)
                return .needsAuth(msg)
            case .unchanged, .rateLimited, .transientError:
                return .ok(cached)
            }
        }

        // 先尝试通过 Google RotateCookies 刷新 __Secure-1PSIDTS（参考 protocol_gemini.rs）
        var effectiveCookie = cleanCookie
        let rotateOutcome = await rotateCookies(cookieHeader: cleanCookie)
        switch rotateOutcome {
        case .rotated(let newTS):
            effectiveCookie = mergeCookieValue(name: "__Secure-1PSIDTS", value: newTS, into: cleanCookie)
            AccountCookieStore.shared.saveCookieHeader(effectiveCookie, for: accountID)
        case .authFailed(let msg):
            await cache.remove(accountID)
            return .needsAuth(msg)
        case .unchanged, .rateLimited, .transientError:
            break
        }

        // 依次请求 /app 与 /u/0/app（兼容多 Google 账号默认路由）
        var lastFailure: PlatformProtocolOutcome<SessionInfo>?
        for targetURLStr in [appURL, fallbackAppURL] {
            guard let url = URL(string: targetURLStr) else { continue }
            var req = URLRequest(url: url, timeoutInterval: 25)
            req.httpMethod = "GET"
            req.networkServiceType = .responsiveData
            req.setValue(chrome136UA, forHTTPHeaderField: "User-Agent")
            req.setValue(effectiveCookie, forHTTPHeaderField: "Cookie")
            req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
            req.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
            req.setValue(targetURLStr, forHTTPHeaderField: "Referer")
            req.setValue("\"Chromium\";v=\"136\", \"Google Chrome\";v=\"136\", \"Not.A/Brand\";v=\"99\"", forHTTPHeaderField: "sec-ch-ua")
            req.setValue("?0", forHTTPHeaderField: "sec-ch-ua-mobile")
            req.setValue("\"macOS\"", forHTTPHeaderField: "sec-ch-ua-platform")
            req.setValue("none", forHTTPHeaderField: "sec-fetch-site")
            req.setValue("navigate", forHTTPHeaderField: "sec-fetch-mode")
            req.setValue("document", forHTTPHeaderField: "sec-fetch-dest")

            do {
                let (data, resp) = try await APINetworkSession.streaming.data(for: req)
                guard let http = resp as? HTTPURLResponse else {
                    lastFailure = .fallbackWebView("Gemini 页面响应异常")
                    continue
                }

                // 若响应返回了新的 __Secure-1PSIDTS，一并合并保存
                if let rotatedFromPage = extractSetCookieValue(named: "__Secure-1PSIDTS", from: http) {
                    effectiveCookie = mergeCookieValue(name: "__Secure-1PSIDTS", value: rotatedFromPage, into: effectiveCookie)
                    AccountCookieStore.shared.saveCookieHeader(effectiveCookie, for: accountID)
                }

                let finalHost = http.url?.host?.lowercased() ?? ""
                let finalPath = http.url?.path.lowercased() ?? ""
                if finalHost.contains("accounts.google.com") || http.statusCode == 401 || http.statusCode == 403 {
                    await cache.remove(accountID)
                    return .needsAuth("Gemini 登录态已失效或需要重新验证，请点击「独立登录」或重新导入最新 Cookie。")
                }
                if finalHost.contains("consent.google.com") {
                    return .fallbackWebView("Google 需要同意地区隐私条款，请先切到「网页窗口」点一次同意后再切回原生。")
                }
                if http.statusCode == 429 {
                    return .fallbackWebView("Gemini 当前触发频控 (HTTP 429)，请稍后再试或更换稳定海外代理节点。")
                }
                guard (200...299).contains(http.statusCode) else {
                    lastFailure = .fallbackWebView("访问 Gemini 页面失败 (HTTP \(http.statusCode))")
                    continue
                }
                guard let html = String(data: data, encoding: .utf8) else {
                    lastFailure = .fallbackWebView("读取 Gemini 页面失败")
                    continue
                }

                if finalPath.contains("unsupported")
                    || html.contains("isn't currently supported in your country")
                    || html.contains("目前不支持您所在的国家")
                    || html.contains("当前不支持你所在的国家") {
                    return .fallbackWebView("当前代理节点所在地区不支持 Gemini（香港/大陆节点会被限制），请切换美/日/新/台节点后重试。")
                }

                guard let snlm0e = extractWIZToken("SNlM0e", from: html) else {
                    lastFailure = .needsAuth("未能提取 Gemini 会话令牌 (SNlM0e)，可能是代理地区受限或 Cookie 已过期，请检查代理节点（美/日/新/台）或重新登录。")
                    continue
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

                let now = Date()
                let info = SessionInfo(
                    snlm0e: snlm0e,
                    bl: bl,
                    fsid: fsid,
                    email: email,
                    displayName: displayName,
                    planHint: planHint,
                    effectiveCookieHeader: effectiveCookie,
                    fetchedAt: now,
                    lastRotateAt: now
                )
                await cache.set(accountID, info: info)
                return .ok(info)
            } catch {
                lastFailure = .fallbackWebView("连接 Gemini 失败（请确认已开启海外代理）：\(error.localizedDescription)")
            }
        }

        await cache.remove(accountID)
        return lastFailure ?? .needsAuth("Gemini 登录校验失败，请重新登录或导入最新 Cookie。")
    }

    private static func rotateCookies(cookieHeader: String) async -> RotateResult {
        guard let url = URL(string: rotateCookiesURL) else {
            return .transientError("RotateCookies URL 无效")
        }
        var req = URLRequest(url: url, timeoutInterval: 18)
        req.httpMethod = "POST"
        req.networkServiceType = .responsiveData
        req.setValue(chrome136UA, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("https://accounts.google.com", forHTTPHeaderField: "Origin")
        req.setValue("https://accounts.google.com/", forHTTPHeaderField: "Referer")
        req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        req.httpBody = "[000,\"-0000000000000000000\"]".data(using: .utf8)

        do {
            let (data, resp) = try await APINetworkSession.streaming.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return .transientError("RotateCookies 响应异常")
            }
            let bodyText = String(data: data, encoding: .utf8) ?? ""
            if ProtocolDateHelper.looksLikeHTMLChallenge(statusCode: http.statusCode, body: bodyText) {
                return .transientError("代理或网络校验异常 (HTTP \(http.statusCode))")
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return .authFailed("Gemini 登录态已失效，请点击「独立登录」或从电脑浏览器重新导出最新 Cookie。")
            }
            if http.statusCode == 429 {
                return .rateLimited
            }
            guard (200...299).contains(http.statusCode) else {
                return .transientError("RotateCookies HTTP \(http.statusCode)")
            }
            if let newTS = extractSetCookieValue(named: "__Secure-1PSIDTS", from: http) {
                return .rotated(newTS)
            }
            return .unchanged
        } catch {
            return .transientError(error.localizedDescription)
        }
    }

    private static func extractSetCookieValue(named target: String, from response: HTTPURLResponse) -> String? {
        if let url = response.url,
           let headers = response.allHeaderFields as? [String: String] {
            let cookies = HTTPCookie.cookies(withResponseHeaderFields: headers, for: url)
            if let hit = cookies.first(where: { $0.name == target }),
               !hit.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return hit.value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        // 兜底直接扫描 Set-Cookie 头文本（兼容多 Cookie 拼接格式）
        for (rawKey, rawVal) in response.allHeaderFields {
            guard String(describing: rawKey).caseInsensitiveCompare("Set-Cookie") == .orderedSame else { continue }
            let text = String(describing: rawVal)
            let marker = "\(target)="
            if let range = text.range(of: marker) {
                let rest = text[range.upperBound...]
                let endIdx = rest.firstIndex(where: { $0 == ";" || $0 == "," || $0 == "\n" || $0 == "\r" }) ?? rest.endIndex
                let val = String(rest[..<endIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty {
                    return val
                }
            }
        }
        return nil
    }

    private static func mergeCookieValue(name: String, value: String, into rawCookie: String) -> String {
        let cleanVal = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanVal.isEmpty else { return rawCookie.trimmingCharacters(in: .whitespacesAndNewlines) }

        var parts: [String] = []
        var replaced = false
        for seg in rawCookie.components(separatedBy: ";") {
            let trimmed = seg.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let eq = trimmed.firstIndex(of: "=") {
                let key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
                if key == name {
                    if !replaced {
                        parts.append("\(name)=\(cleanVal)")
                        replaced = true
                    }
                    continue
                }
            }
            parts.append(trimmed)
        }
        if !replaced {
            parts.append("\(name)=\(cleanVal)")
        }
        return parts.joined(separator: "; ")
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
                cookieHeader: session.effectiveCookieHeader,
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

        return .needsAuth("Gemini 登录态已失效，请重新登录或导入最新 Cookie。")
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
        req.setValue(chrome136UA, forHTTPHeaderField: "User-Agent")
        req.setValue("application/x-www-form-urlencoded;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue("https://gemini.google.com", forHTTPHeaderField: "Origin")
        req.setValue("https://gemini.google.com/", forHTTPHeaderField: "Referer")
        req.setValue("1", forHTTPHeaderField: "x-same-domain")
        req.setValue("\"Chromium\";v=\"136\", \"Google Chrome\";v=\"136\", \"Not.A/Brand\";v=\"99\"", forHTTPHeaderField: "sec-ch-ua")
        req.setValue("?0", forHTTPHeaderField: "sec-ch-ua-mobile")
        req.setValue("\"macOS\"", forHTTPHeaderField: "sec-ch-ua-platform")
        req.setValue("same-origin", forHTTPHeaderField: "sec-fetch-site")
        req.setValue("cors", forHTTPHeaderField: "sec-fetch-mode")
        req.setValue("empty", forHTTPHeaderField: "sec-fetch-dest")
        req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        req.httpBody = formBody.data(using: .utf8)

        do {
            let (bytes, resp) = try await APINetworkSession.streaming.bytes(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return .fallbackWebView("Gemini 响应异常")
            }
            if http.statusCode == 401 || http.statusCode == 403 || http.url?.host?.lowercased().contains("accounts.google.com") == true {
                await cache.remove(accountID)
                return .needsAuth("Gemini 登录态已失效，请重新登录或导入 Cookie。")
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
            var lastEmitAt = Date.distantPast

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
                    return .needsAuth("Gemini 鉴权错误，请重新登录或导入最新 Cookie。")
                }
                if parsed.rateLimited {
                    return .fallbackWebView("当前账号触发 Gemini 频率/额度上限，请稍后再试或切换另一个账号。")
                }
                if let c = parsed.cid { latestCID = c }
                if let r = parsed.rid { latestRID = r }
                if let rc = parsed.rcid { latestRCID = rc }
                if let txt = parsed.text, !txt.isEmpty, txt != latestText {
                    latestText = txt
                    let now = Date()
                    if now.timeIntervalSince(lastEmitAt) >= 0.12 {
                        lastEmitAt = now
                        onProgress(txt)
                    }
                }
            }

            if !latestText.isEmpty {
                onProgress(latestText)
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
        let quotePairs: [(String, String)] = [
            ("\"\(key)\":\"", "\""),
            ("\\\"\(key)\\\":\\\"", "\\\""),
            ("'\(key)':'", "'")
        ]
        for (prefix, suffix) in quotePairs {
            if let startRange = html.range(of: prefix) {
                let rest = html[startRange.upperBound...]
                if let endRange = rest.range(of: suffix) {
                    let val = String(rest[..<endRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !val.isEmpty && val.count < 512 {
                        return val
                    }
                }
            }
        }
        return nil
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
