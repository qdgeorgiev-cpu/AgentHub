import AuthenticationServices
import CryptoKit
import Foundation
import Security
import UIKit

enum NativeLoginError: LocalizedError {
    case cancelled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled:
            return "已取消登录"
        case .failed(let msg):
            return msg
        }
    }
}

/// 手机端独立会话登录管理器（零第三方依赖、零付费 Entitlements）：
/// - 使用系统 ASWebAuthenticationSession（prefersEphemeralWebBrowserSession = true），
///   为手机端向 Cue / Hark 官方服务器申请全新独立 Session Token，与电脑网页端彻底隔离：
///   即使电脑网页端切号并点击「退出登录」，手机端已绑定的独立会话依然持续可用。
@MainActor
final class NativeIndependentLoginManager: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = NativeIndependentLoginManager()

    private var activeSession: ASWebAuthenticationSession?

    private override init() {
        super.init()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let keyWindow = scenes.flatMap(\.windows).first(where: { $0.isKeyWindow }) {
            return keyWindow
        }
        if let firstWindow = scenes.flatMap(\.windows).first {
            return firstWindow
        }
        return ASPresentationAnchor()
    }

    // MARK: - 1. Cue 手机独立 OAuth 登录（cuedev:// + ExchangeTokenByCode）

    static let cueDesktopLoginURL =
        "https://cue.im/login?from=desktop&type=signIn&desktopAgents=1&redirectUrl=https%3A%2F%2Fcue.im%2Flogin-success%3FdesktopAgents%3D1%26agentsScheme%3Dcuedev"

    func loginCueIndependently() async -> Result<[ParsedCookieItem], NativeLoginError> {
        guard let authURL = URL(string: Self.cueDesktopLoginURL) else {
            return .failure(.failed("Cue 登录地址无效"))
        }

        let callbackURL: URL
        switch await runWebAuthSession(url: authURL, callbackScheme: "cuedev") {
        case .success(let url):
            callbackURL = url
        case .failure(let err):
            return .failure(err)
        }

        return await resolveCueCallbackURL(callbackURL.absoluteString)
    }

    /// 解析 Cue 回调地址（支持 cuedev:// / cue:// 的直接 token 或 login_code 自动换取）
    func resolveCueCallbackURL(_ rawURL: String) async -> Result<[ParsedCookieItem], NativeLoginError> {
        guard let parsed = Self.extractCueCredential(from: rawURL) else {
            return .failure(.failed("Cue 登录回调中未包含有效授权凭证"))
        }
        switch parsed {
        case .sessionToken(let token):
            return .success(Self.buildCueCookies(token: token))
        case .loginCode(let code):
            switch await Self.exchangeCueLoginCode(code) {
            case .success(let token):
                return .success(Self.buildCueCookies(token: token))
            case .failure(let err):
                return .failure(err)
            }
        case .error(let msg):
            return .failure(.failed("Cue 登录未完成：\(msg)"))
        }
    }

    enum CueCallbackCredential {
        case sessionToken(String)
        case loginCode(String)
        case error(String)
    }

    static func extractCueCredential(from rawInput: String) -> CueCallbackCredential? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("cue://") || trimmed.lowercased().hasPrefix("cuedev://"),
              let comps = URLComponents(string: trimmed) else {
            return nil
        }

        var pairs: [(String, String)] = []
        if let qItems = comps.queryItems {
            for item in qItems {
                if let val = item.value?.trimmingCharacters(in: .whitespacesAndNewlines), !val.isEmpty {
                    pairs.append((item.name, val))
                }
            }
        }
        if let fragment = comps.fragment, !fragment.isEmpty {
            let cleanFrag = fragment.split(separator: "#").first.map(String.init) ?? fragment
            let fragQuery = cleanFrag.hasPrefix("?") ? String(cleanFrag.dropFirst()) : cleanFrag
            if let fragComps = URLComponents(string: "https://cue.im/?\(fragQuery)"),
               let fItems = fragComps.queryItems {
                for item in fItems {
                    if let val = item.value?.trimmingCharacters(in: .whitespacesAndNewlines), !val.isEmpty {
                        pairs.append((item.name, val))
                    }
                }
            }
        }

        if let errVal = pairs.first(where: { $0.0 == "error" })?.1 {
            return .error(errVal)
        }
        if let tok = pairs.first(where: { ["token", "cue_session_id", "session_id"].contains($0.0) })?.1 {
            return .sessionToken(tok)
        }
        if let code = pairs.first(where: { $0.0 == "login_code" })?.1 {
            return .loginCode(code)
        }
        return nil
    }

    private static func exchangeCueLoginCode(_ code: String) async -> Result<String, NativeLoginError> {
        guard let url = URL(string: "https://api.manus.im/user.v1.UserAuthPublicService/ExchangeTokenByCode") else {
            return .failure(.failed("Cue 换取令牌地址无效"))
        }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.networkServiceType = .responsiveData
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(PlatformProtocolRouter.desktopChromeUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://cue.im", forHTTPHeaderField: "Origin")
        req.setValue("https://cue.im/", forHTTPHeaderField: "Referer")
        req.setValue("1", forHTTPHeaderField: "connect-protocol-version")
        req.setValue("manus-agents", forHTTPHeaderField: "x-product-name")
        req.setValue("web", forHTTPHeaderField: "x-client-type")
        req.setValue("zh-CN", forHTTPHeaderField: "x-client-locale")
        req.setValue(UUID().uuidString.lowercased(), forHTTPHeaderField: "x-client-id")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["token": code])

        do {
            let (data, resp) = try await APINetworkSession.streaming.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                return .failure(.failed("Cue 授权码换取登录态失败 (HTTP \(status))"))
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let token = (json["token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !token.isEmpty else {
                return .failure(.failed("Cue 授权码响应中缺少 token"))
            }
            return .success(token)
        } catch {
            return .failure(.failed("Cue 换取登录态请求失败：\(error.localizedDescription)"))
        }
    }

    private static func buildCueCookies(token: String) -> [ParsedCookieItem] {
        [
            ParsedCookieItem(name: "cue_session_id", value: token, domain: ".cue.im", path: "/", secure: true),
            ParsedCookieItem(name: "session_id", value: token, domain: ".manus.im", path: "/", secure: true),
            ParsedCookieItem(name: "session_id", value: token, domain: "api.manus.im", path: "/", secure: true)
        ]
    }

    // MARK: - 2. Hark 手机独立 PKCE OAuth 登录（Google / Apple -> hark-desktop:// -> redeem）

    func loginHarkIndependently(provider: String) async -> Result<[ParsedCookieItem], NativeLoginError> {
        let providerClean = provider.lowercased() == "apple" ? "apple" : "google"
        let (verifier, nonce) = Self.generatePKCE()

        var cbComps = URLComponents(string: "hark-desktop://sign-in")
        cbComps?.queryItems = [URLQueryItem(name: "nonce", value: nonce)]
        guard let callbackURLStr = cbComps?.url?.absoluteString else {
            return .failure(.failed("构造 Hark 回调地址失败"))
        }

        // Step 1: POST /api/auth/sign-in/social 获取 OAuth 授权地址与 region
        guard let startURL = URL(string: "https://app.hark.com/api/auth/sign-in/social") else {
            return .failure(.failed("Hark 授权接口地址无效"))
        }
        var startReq = URLRequest(url: startURL, timeoutInterval: 20)
        startReq.httpMethod = "POST"
        startReq.networkServiceType = .responsiveData
        startReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        startReq.setValue("application/json", forHTTPHeaderField: "Accept")
        startReq.setValue("https://app.hark.com", forHTTPHeaderField: "Origin")
        startReq.setValue("https://app.hark.com/login", forHTTPHeaderField: "Referer")
        startReq.setValue(PlatformProtocolRouter.desktopChromeUA, forHTTPHeaderField: "User-Agent")
        startReq.httpBody = try? JSONSerialization.data(withJSONObject: [
            "provider": providerClean,
            "callbackURL": callbackURLStr,
            "errorCallbackURL": callbackURLStr,
            "disableRedirect": true
        ])

        let authURLStr: String
        var region = "us"
        do {
            let (data, resp) = try await APINetworkSession.streaming.data(for: startReq)
            guard let http = resp as? HTTPURLResponse else {
                return .failure(.failed("Hark OAuth 启动响应异常"))
            }
            if http.statusCode == 429 {
                return .failure(.failed("Hark 触发临时频率限制 (HTTP 429)，请稍后再试或切换网络节点。"))
            }
            guard (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let u = (json["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !u.isEmpty else {
                return .failure(.failed("Hark OAuth 启动失败 (HTTP \(http.statusCode))"))
            }
            authURLStr = u
            if let r = http.value(forHTTPHeaderField: "x-hark-region")?.trimmingCharacters(in: .whitespacesAndNewlines),
               !r.isEmpty {
                region = r
            }
        } catch {
            return .failure(.failed("请求 Hark OAuth 启动接口失败：\(error.localizedDescription)"))
        }

        // Step 2: 经由 expo-authorization-proxy 在无痕系统 Safari 弹窗完成授权
        var proxyComps = URLComponents(string: "https://app.hark.com/api/auth/expo-authorization-proxy")
        proxyComps?.queryItems = [
            URLQueryItem(name: "authorizationURL", value: authURLStr),
            URLQueryItem(name: "hark_region", value: region)
        ]
        guard let browserURL = proxyComps?.url else {
            return .failure(.failed("构造 Hark 授权代理链接失败"))
        }

        let callbackURL: URL
        switch await runWebAuthSession(url: browserURL, callbackScheme: "hark-desktop") {
        case .success(let url):
            callbackURL = url
        case .failure(let err):
            return .failure(err)
        }

        guard let comps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false) else {
            return .failure(.failed("Hark 回调地址解析失败"))
        }
        let qMap: [String: String] = Dictionary(
            (comps.queryItems ?? []).compactMap { item -> (String, String)? in
                guard let val = item.value?.trimmingCharacters(in: .whitespacesAndNewlines), !val.isEmpty else {
                    return nil
                }
                return (item.name, val)
            },
            uniquingKeysWith: { first, _ in first }
        )

        if let errMsg = qMap["error"] ?? qMap["error_description"] {
            return .failure(.failed("Hark 授权返回错误：\(errMsg)"))
        }

        let finalRegion = qMap["region"] ?? qMap["hark_region"] ?? region

        if let directCookie = qMap["cookie"], !directCookie.isEmpty {
            let parsed = AccountCookieStore.parsePastedCookies(
                directCookie,
                for: .hark,
                fallbackHost: "app.hark.com"
            )
            if !parsed.isEmpty {
                return .success(parsed)
            }
        }

        guard let code = qMap["code"], !code.isEmpty else {
            return .failure(.failed("Hark 授权回调缺少 code"))
        }

        // Step 3: POST /api/auth/desktop-sign-in/redeem 换取全新手机专属 Cookie
        return await Self.redeemHarkDesktopCode(code: code, verifier: verifier, region: finalRegion)
    }

    private static func redeemHarkDesktopCode(
        code: String,
        verifier: String,
        region: String
    ) async -> Result<[ParsedCookieItem], NativeLoginError> {
        var redeemComps = URLComponents(string: "https://app.hark.com/api/auth/desktop-sign-in/redeem")
        if !region.isEmpty {
            redeemComps?.queryItems = [URLQueryItem(name: "hark_region", value: region)]
        }
        guard let redeemURL = redeemComps?.url else {
            return .failure(.failed("构造 Hark 兑换地址失败"))
        }

        var req = URLRequest(url: redeemURL, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.networkServiceType = .responsiveData
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("https://app.hark.com", forHTTPHeaderField: "Origin")
        req.setValue("https://app.hark.com/login", forHTTPHeaderField: "Referer")
        req.setValue(PlatformProtocolRouter.desktopChromeUA, forHTTPHeaderField: "User-Agent")
        if !region.isEmpty {
            req.setValue(region, forHTTPHeaderField: "X-Hark-Region")
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "code": code,
            "verifier": verifier,
            "setCookies": true
        ])

        do {
            let (data, resp) = try await APINetworkSession.streaming.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return .failure(.failed("Hark 授权兑换响应异常"))
            }
            let bodyJSON = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            guard (200...299).contains(http.statusCode) else {
                let msg = (bodyJSON?["message"] as? String) ?? (bodyJSON?["code"] as? String) ?? "HTTP \(http.statusCode)"
                return .failure(.failed("Hark 授权兑换被拒绝：\(msg)"))
            }

            var items: [ParsedCookieItem] = []

            // 1. 解析响应头中的 Set-Cookie（由 Foundation 准确拆解多条含日期逗号的 Set-Cookie）
            var strHeaders: [String: String] = [:]
            for (k, v) in http.allHeaderFields {
                if let ks = k as? String, let vs = v as? String {
                    strHeaders[ks] = vs
                }
            }
            let parsedHTTPCookies = HTTPCookie.cookies(withResponseHeaderFields: strHeaders, for: redeemURL)
            for c in parsedHTTPCookies {
                let val = c.value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !c.name.isEmpty, !val.isEmpty else { continue }
                items.append(
                    ParsedCookieItem(
                        name: c.name,
                        value: val,
                        domain: c.domain.isEmpty ? "app.hark.com" : c.domain,
                        path: c.path.isEmpty ? "/" : c.path,
                        secure: c.isSecure || c.name.hasPrefix("__Secure-") || c.name.hasPrefix("__Host-")
                    )
                )
            }

            // 2. 兼容响应体中的 cookies / cookie 字段
            if let bodyJSON {
                if let arr = bodyJSON["cookies"] as? [Any] {
                    for entry in arr {
                        if let rawLine = entry as? String, let parsed = Self.parseSetCookieLine(rawLine, defaultDomain: "app.hark.com") {
                            items.append(parsed)
                        } else if let dict = entry as? [String: Any],
                                  let name = (dict["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                                  let value = (dict["value"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                                  !name.isEmpty, !value.isEmpty {
                            let dom = (dict["domain"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                            items.append(
                                ParsedCookieItem(
                                    name: name,
                                    value: value,
                                    domain: (dom?.isEmpty == false ? dom! : "app.hark.com"),
                                    path: (dict["path"] as? String) ?? "/",
                                    secure: (dict["secure"] as? Bool) ?? true
                                )
                            )
                        }
                    }
                } else if let rawStr = (bodyJSON["cookies"] as? String) ?? (bodyJSON["cookie"] as? String) {
                    for line in rawStr.components(separatedBy: .newlines) {
                        if let parsed = Self.parseSetCookieLine(line, defaultDomain: "app.hark.com") {
                            items.append(parsed)
                        }
                    }
                }
            }

            guard !items.isEmpty else {
                return .failure(.failed("Hark 授权兑换响应中未包含有效 Cookie"))
            }
            return .success(items)
        } catch {
            return .failure(.failed("请求 Hark 授权兑换接口失败：\(error.localizedDescription)"))
        }
    }

    // MARK: - Helpers

    private func runWebAuthSession(
        url: URL,
        callbackScheme: String
    ) async -> Result<URL, NativeLoginError> {
        await withCheckedContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: callbackScheme
            ) { [weak self] callbackURL, error in
                Task { @MainActor in
                    self?.activeSession = nil
                    if let callbackURL {
                        continuation.resume(returning: .success(callbackURL))
                        return
                    }
                    if let authErr = error as? ASWebAuthenticationSessionError,
                       authErr.code == .canceledLogin {
                        continuation.resume(returning: .failure(.cancelled))
                        return
                    }
                    let msg = error?.localizedDescription ?? "未收到授权回调"
                    continuation.resume(returning: .failure(.failed(msg)))
                }
            }
            session.presentationContextProvider = self
            // 关键：无痕独立会话，防止与系统 Safari 或其它账号串号
            session.prefersEphemeralWebBrowserSession = true
            self.activeSession = session
            if !session.start() {
                self.activeSession = nil
                continuation.resume(returning: .failure(.failed("无法启动系统授权弹窗")))
            }
        }
    }

    private static func generatePKCE() -> (verifier: String, nonce: String) {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let verifier = base64URL(Data(bytes))
        let digest = Data(SHA256.hash(data: Data(verifier.utf8)))
        let challenge = base64URL(digest)
        return (verifier, "pkce.\(challenge)")
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func parseSetCookieLine(_ rawLine: String, defaultDomain: String) -> ParsedCookieItem? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ";", omittingEmptySubsequences: true)
        guard let first = parts.first, let eq = first.firstIndex(of: "=") else { return nil }
        let name = String(first[..<eq]).trimmingCharacters(in: .whitespaces)
        let value = String(first[first.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !value.isEmpty else { return nil }

        var domain = defaultDomain
        var path = "/"
        var secure = name.hasPrefix("__Secure-") || name.hasPrefix("__Host-")
        for attr in parts.dropFirst() {
            let a = attr.trimmingCharacters(in: .whitespaces)
            if a.caseInsensitiveCompare("secure") == .orderedSame {
                secure = true
            } else if let aEq = a.firstIndex(of: "=") {
                let k = String(a[..<aEq]).trimmingCharacters(in: .whitespaces).lowercased()
                let v = String(a[a.index(after: aEq)...]).trimmingCharacters(in: .whitespaces)
                if k == "domain", !v.isEmpty {
                    domain = v
                } else if k == "path", !v.isEmpty {
                    path = v
                } else if k == "max-age", let secs = Int(v), secs <= 0 {
                    return nil
                }
            }
        }
        return ParsedCookieItem(name: name, value: value, domain: domain, path: path, secure: secure)
    }
}
