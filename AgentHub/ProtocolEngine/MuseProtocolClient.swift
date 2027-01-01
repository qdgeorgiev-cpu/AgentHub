import Foundation

/// Muse · Meta 原生会话检查与实时订阅额度客户端（基于 https://muse.ai）：
/// - 登录态校验：POST /api/auth/check
/// - 实时额度拉取：POST / (Next-Action 订阅接口，支持自动从 /_next/static JS 发现最新 actionId)
enum MuseProtocolClient {
    private static let origin = "https://muse.ai"
    private static let defaultSubActionID = "40e0249eeae158685b6a8d0c3b203f53dd4f2c7d63"

    private actor ActionIDCache {
        var actionID: String = MuseProtocolClient.defaultSubActionID
        func get() -> String { actionID }
        func set(_ val: String) { actionID = val }
    }

    private static let actionCache = ActionIDCache()

    private static func makeHeaders(cookieHeader: String) -> [String: String] {
        [
            "Cookie": cookieHeader,
            "Origin": origin,
            "Referer": "\(origin)/",
            "User-Agent": PlatformProtocolRouter.desktopChromeUA
        ]
    }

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
            if ProtocolDateHelper.looksLikeHTMLChallenge(statusCode: http.statusCode, body: text) {
                return .fallbackWebView("Muse 触发网络校验 (HTTP \(http.statusCode))，请在网页窗口验证。")
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return .needsAuth("Muse 登录态已过期，请重新登录或导入最新 Cookie。")
            }
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let authenticated = json["authenticated"] as? Bool, !authenticated {
                return .needsAuth("Muse 当前未登录")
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
        let resetText = ProtocolDateHelper.formatResetCountdown(
            isoString: (usage["resetsAt"] as? String) ?? (usage["resetAt"] as? String) ?? (usage["resets_at"] as? String)
        )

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
        guard let (data, _) = try? await APINetworkSession.streaming.data(for: req),
              let html = String(data: data, encoding: .utf8) else {
            return nil
        }

        let pattern = "/_next/static/[^\"']+\\.js"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let matches = regex.matches(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html))
        var paths: [String] = []
        for m in matches.prefix(12) {
            if let r = Range(m.range, in: html) {
                let p = String(html[r])
                if !paths.contains(p) { paths.append(p) }
            }
        }

        for path in paths {
            guard let jsURL = URL(string: "\(origin)\(path)") else { continue }
            var jsReq = URLRequest(url: jsURL, timeoutInterval: 12)
            for (k, v) in makeHeaders(cookieHeader: cookieHeader) {
                jsReq.setValue(v, forHTTPHeaderField: k)
            }
            if let (jsData, _) = try? await APINetworkSession.streaming.data(for: jsReq),
               let js = String(data: jsData, encoding: .utf8),
               js.contains("includeAgreement"),
               let idRegex = try? NSRegularExpression(pattern: "\"([0-9a-fA-F]{32,64})\""),
               let idMatch = idRegex.firstMatch(in: js, range: NSRange(js.startIndex..<js.endIndex, in: js)),
               let idRange = Range(idMatch.range(at: 1), in: js) {
                return String(js[idRange])
            }
        }
        return nil
    }
}
