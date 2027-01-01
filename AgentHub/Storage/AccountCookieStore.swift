import Foundation
import WebKit

struct ParsedCookieItem: Sendable {
    let name: String
    let value: String
    let domain: String
    let path: String
    let secure: Bool
}

/// 自签安全的账号 Cookie 存取与双向同步器：
/// - 持久化复用 KeychainStore（无 kSecAttrAccessGroup，防 -34018）
/// - 支持从 Chrome/Edge JSON、Netscape cookies.txt、原生 Cookie Header 或 Cue Token 解析并注入隔离 WKWebsiteDataStore
final class AccountCookieStore: @unchecked Sendable {
    static let shared = AccountCookieStore()

    private init() {}

    /// 利用确定性 UUID 命名空间复用 KeychainStore，不引入任何新权限或明文文件
    private func keychainID(for assistantID: UUID) -> UUID {
        let raw = "cookie-\(assistantID.uuidString)"
        var bytes = [UInt8](repeating: 0, count: 16)
        let utf8 = Array(raw.utf8)
        for i in 0..<utf8.count {
            bytes[i % 16] = bytes[i % 16] ^ utf8[i] &+ UInt8((i * 31) & 0xFF)
        }
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    func saveCookieHeader(_ header: String, for assistantID: UUID) {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try? KeychainStore.shared.saveAPIKey(trimmed, for: keychainID(for: assistantID))
    }

    func loadCookieHeader(for assistantID: UUID) -> String? {
        let val = KeychainStore.shared.loadAPIKey(for: keychainID(for: assistantID))
        guard let val, !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return val
    }

    func deleteCookieHeader(for assistantID: UUID) {
        KeychainStore.shared.deleteAPIKey(for: keychainID(for: assistantID))
    }

    /// 解析用户粘贴的任意格式 Cookie（JSON 数组 / Cookie: header / Netscape / Cue 回调或 Token）
    static func parsePastedCookies(
        _ rawInput: String,
        for platform: PlatformProtocolKind,
        fallbackHost: String?
    ) -> [ParsedCookieItem] {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let defaultDomain: String = {
            if let first = platform.cookieDomains.first {
                return ".\(first)"
            }
            if let host = fallbackHost, !host.isEmpty {
                return host
            }
            return "localhost"
        }()

        // 1. Cue 回调链接或纯 Token 快捷识别
        if platform == .cue {
            if let cueToken = extractCueTokenIfDirect(trimmed) {
                return [
                    ParsedCookieItem(
                        name: "cue_session_id",
                        value: cueToken,
                        domain: ".cue.im",
                        path: "/",
                        secure: true
                    ),
                    ParsedCookieItem(
                        name: "session_id",
                        value: cueToken,
                        domain: ".manus.im",
                        path: "/",
                        secure: true
                    )
                ]
            }
        }

        // 2. JSON 数组格式（Cookie-Editor / EditThisCookie / 叠号导出）
        if trimmed.hasPrefix("[") || trimmed.hasPrefix("{") {
            if let data = trimmed.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) {
                var arr: [[String: Any]] = []
                if let list = obj as? [[String: Any]] {
                    arr = list
                } else if let dict = obj as? [String: Any],
                          let nested = dict["cookies"] as? [[String: Any]] {
                    arr = nested
                }
                if !arr.isEmpty {
                    let nowEpoch = Date().timeIntervalSince1970
                    let parsed = arr.compactMap { item -> ParsedCookieItem? in
                        guard let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                              !name.isEmpty else { return nil }
                        let isSession = (item["session"] as? Bool) ?? false
                        if !isSession {
                            let exp: Double? = (item["expirationDate"] as? Double)
                                ?? (item["expires"] as? Double)
                                ?? (item["expirationDate"] as? Int).map(Double.init)
                            if let exp, exp > 0, exp < (nowEpoch - 60) {
                                return nil
                            }
                        }
                        let value = ((item["value"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !value.isEmpty else { return nil }
                        let domain = (item["domain"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let path = (item["path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "/"
                        let secure = (item["secure"] as? Bool) ?? true
                        return ParsedCookieItem(
                            name: name,
                            value: value,
                            domain: (domain?.isEmpty == false ? domain! : defaultDomain),
                            path: path.isEmpty ? "/" : path,
                            secure: secure
                        )
                    }
                    if !parsed.isEmpty {
                        return parsed
                    }
                }
            }
        }

        // 3. Netscape cookies.txt 格式（Tab 分隔 7 列）
        let lines = trimmed.components(separatedBy: .newlines)
        var netscapeItems: [ParsedCookieItem] = []
        for line in lines {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix("#") { continue }
            let cols = t.components(separatedBy: "\t")
            if cols.count >= 7 {
                let domain = cols[0].trimmingCharacters(in: .whitespaces)
                let path = cols[2].trimmingCharacters(in: .whitespaces)
                let secure = cols[3].uppercased() == "TRUE"
                let name = cols[5].trimmingCharacters(in: .whitespaces)
                let value = cols[6].trimmingCharacters(in: .whitespaces)
                if !name.isEmpty && !value.isEmpty {
                    netscapeItems.append(
                        ParsedCookieItem(
                            name: name,
                            value: value,
                            domain: domain.isEmpty ? defaultDomain : domain,
                            path: path.isEmpty ? "/" : path,
                            secure: secure
                        )
                    )
                }
            }
        }
        if !netscapeItems.isEmpty {
            return netscapeItems
        }

        // 4. 标准 HTTP Cookie Header 格式（支持带或不带 "Cookie:" 前缀）
        var cleanedHeader = trimmed
        if cleanedHeader.lowercased().hasPrefix("cookie:") {
            cleanedHeader = String(cleanedHeader.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        }
        var headerItems: [ParsedCookieItem] = []
        for part in cleanedHeader.components(separatedBy: ";") {
            let pair = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eqIdx = pair.firstIndex(of: "=") else { continue }
            let name = String(pair[..<eqIdx]).trimmingCharacters(in: .whitespaces)
            let value = String(pair[pair.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty && !value.isEmpty {
                headerItems.append(
                    ParsedCookieItem(
                        name: name,
                        value: value,
                        domain: defaultDomain,
                        path: "/",
                        secure: true
                    )
                )
            }
        }
        return headerItems
    }

    static func buildCookieHeader(from items: [ParsedCookieItem]) -> String {
        var orderedKeys: [String] = []
        var valueMap: [String: String] = [:]
        for item in items {
            let key = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let val = item.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, !val.isEmpty else { continue }
            if valueMap[key] == nil {
                orderedKeys.append(key)
                valueMap[key] = val
            } else if val.count > (valueMap[key]?.count ?? 0) {
                // 若同名 Cookie 存在多域条目（如 muse.ai 与 .muse.ai），优先保留更完整的非空令牌
                valueMap[key] = val
            }
        }
        return orderedKeys.compactMap { key in
            guard let val = valueMap[key] else { return nil }
            return "\(key)=\(val)"
        }.joined(separator: "; ")
    }

    static func extractCookieValue(named target: String, from cookieHeader: String) -> String? {
        for part in cookieHeader.components(separatedBy: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eqIdx = trimmed.firstIndex(of: "=") else { continue }
            let name = String(trimmed[..<eqIdx]).trimmingCharacters(in: .whitespaces)
            if name.caseInsensitiveCompare(target) == .orderedSame {
                let rawVal = String(trimmed[trimmed.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
                let cleaned = rawVal.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                if !cleaned.isEmpty {
                    return cleaned.removingPercentEncoding ?? cleaned
                }
            }
        }
        return nil
    }

    private static func extractCueTokenIfDirect(_ raw: String) -> String? {
        if raw.hasPrefix("cue://") || raw.hasPrefix("cuedev://") || raw.hasPrefix("https://") || raw.hasPrefix("http://") {
            if let comp = URLComponents(string: raw), let items = comp.queryItems {
                for item in items {
                    if ["token", "cue_session_id", "session_id"].contains(item.name),
                       let val = item.value, !val.isEmpty {
                        return val
                    }
                }
            }
        }
        if !raw.contains("=") && !raw.contains(";") && !raw.contains(" ") && !raw.contains("\n") && raw.count >= 20 {
            return raw
        }
        return nil
    }

    /// 优先 0 延迟读取已保存的 Keychain Cookie，仅在本地为空时才触发 WebKit IPC 同步
    func resolveCookieHeaderFast(for assistant: AIAssistant) async -> String {
        if let saved = loadCookieHeader(for: assistant.id), !saved.isEmpty {
            return saved
        }
        return await syncCookiesFromWebView(for: assistant) ?? ""
    }

    // MARK: - WKHTTPCookieStore Bi-directional Sync

    @MainActor
    func injectCookies(_ items: [ParsedCookieItem], into assistant: AIAssistant) async {
        let store = WebViewConfigFactory.dataStore(for: assistant).httpCookieStore
        let incomingNames = Set(items.map { $0.name.lowercased() })
        let allowedDomains = assistant.platformKind.cookieDomains
        if !allowedDomains.isEmpty {
            let existing = await store.allCookies()
            for old in existing {
                let dom = old.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                let domainMatches = allowedDomains.contains { target in
                    dom == target || dom.hasSuffix(".\(target)") || target.hasSuffix(".\(dom)")
                }
                if domainMatches && incomingNames.contains(old.name.lowercased()) {
                    await store.deleteCookie(old)
                }
            }
        }
        for item in items {
            var props: [HTTPCookiePropertyKey: Any] = [
                .name: item.name,
                .value: item.value,
                .domain: item.domain,
                .path: item.path,
                .expires: Date().addingTimeInterval(60 * 60 * 24 * 365)
            ]
            if item.secure {
                props[.secure] = "TRUE"
            }
            if let cookie = HTTPCookie(properties: props) {
                await store.setCookie(cookie)
            }
        }
    }

    @MainActor
    func syncCookiesFromWebView(for assistant: AIAssistant) async -> String? {
        let store = WebViewConfigFactory.dataStore(for: assistant).httpCookieStore
        let allCookies = await store.allCookies()

        let allowedDomains: [String] = {
            if !assistant.platformKind.cookieDomains.isEmpty {
                return assistant.platformKind.cookieDomains
            }
            if let host = assistant.resolvedWebURL?.host?.lowercased() {
                let parts = host.split(separator: ".")
                if parts.count >= 2 {
                    return [parts.suffix(2).joined(separator: ".")]
                }
                return [host]
            }
            return []
        }()

        let matched = allCookies.filter { cookie in
            let dom = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return allowedDomains.contains { target in
                dom == target || dom.hasSuffix(".\(target)") || target.hasSuffix(".\(dom)")
            }
        }

        guard !matched.isEmpty else {
            return loadCookieHeader(for: assistant.id)
        }

        var mergedMap: [String: String] = [:]
        // 保留旧 Cookie 中可能未在当前子域返回的字段，并用最新 WebView Cookie 覆盖
        if let existing = loadCookieHeader(for: assistant.id) {
            for part in existing.components(separatedBy: ";") {
                let pair = part.trimmingCharacters(in: .whitespacesAndNewlines)
                if let idx = pair.firstIndex(of: "=") {
                    let k = String(pair[..<idx]).trimmingCharacters(in: .whitespaces)
                    let v = String(pair[pair.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
                    if !k.isEmpty { mergedMap[k] = v }
                }
            }
        }
        let now = Date()
        for cookie in matched {
            if let exp = cookie.expiresDate, exp < now { continue }
            let val = cookie.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !val.isEmpty else { continue }
            mergedMap[cookie.name] = val
        }

        let header = mergedMap
            .sorted(by: { $0.key < $1.key })
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "; ")

        if !header.isEmpty {
            saveCookieHeader(header, for: assistant.id)
            return header
        }
        return loadCookieHeader(for: assistant.id)
    }
}
