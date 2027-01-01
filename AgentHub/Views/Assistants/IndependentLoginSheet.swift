import SwiftUI
import UIKit
import WebKit

/// 手机端「独立会话登录」统一弹窗：
/// - Cue：系统无痕 Safari 弹窗直接完成官方 OAuth（Google / Apple / 邮箱）并自动换取手机专属 Session
/// - Hark：支持 Google / Apple 官方 PKCE 无痕一键独立登录，或切换隔离 WebView 用邮箱/验证码独立登录
/// - Muse：先清理该账号独立容器的旧失效 Cookie，打开隔离 WebView 登录，自动检测新 hatch_sess 并校验通过后秒回原生聊天
/// 所有通过本页面建立的 Session 均由手机端独立签发，电脑网页切号或点「退出登录」绝不会导致手机掉线！
private enum EmbeddedLoginUAMode: String, CaseIterable, Identifiable {
    case nativeSafari
    case ipadSafari
    case desktopSafari

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .nativeSafari: return "真机 Safari"
        case .ipadSafari: return "iPad Safari"
        case .desktopSafari: return "桌面 Safari"
        }
    }
}

struct IndependentLoginSheet: View {
    @Environment(\.dismiss) private var dismiss

    let assistant: AIAssistant
    @ObservedObject var hubVM: AssistantHubViewModel
    let onOpenCookieImport: () -> Void

    @State private var isWorking: Bool = false
    @State private var statusMessage: String?
    @State private var isError: Bool = false
    @State private var showEmbeddedWebLogin: Bool = false
    @State private var webReloadToken: UUID = UUID()
    @State private var loginUAMode: EmbeddedLoginUAMode = .nativeSafari
    @State private var pollTask: Task<Void, Never>?
    @State private var hasFinalizedLogin: Bool = false

    var body: some View {
        NavigationStack {
            Group {
                if showEmbeddedWebLogin {
                    embeddedWebLoginView
                } else {
                    quickOptionsView
                }
            }
            .navigationTitle("手机独立登录 · \(assistant.platformKind.shortName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        pollTask?.cancel()
                        dismiss()
                    }
                }
                if showEmbeddedWebLogin {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button {
                            Task { await manuallyVerifyWebLogin() }
                        } label: {
                            if isWorking {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("我已登录")
                                    .fontWeight(.semibold)
                            }
                        }
                        .disabled(isWorking)
                    }
                }
            }
        }
        .onAppear {
            if assistant.platformKind == .muse {
                Task { await startFreshEmbeddedLogin() }
            }
        }
        .onDisappear {
            pollTask?.cancel()
        }
    }

    // MARK: - Quick OAuth Options View (Cue / Hark / Gemini)

    private var quickOptionsView: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.title3)
                        .foregroundStyle(Color.green)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("与电脑网页完全隔离，电脑退出不掉线")
                            .font(.subheadline.weight(.semibold))
                        Text("通过手机独立登录会向官方服务器申请全新的手机专属会话，以后你在电脑浏览器随便切换账号或点击「退出登录」，手机端都照常对话。")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            if let statusMessage {
                Section {
                    Label(statusMessage, systemImage: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(isError ? Color.orange : Color.green)
                }
            }

            Section("选择独立登录方式（\(assistant.name)）") {
                switch assistant.platformKind {
                case .cue:
                    Button {
                        Task { await runCueOAuth() }
                    } label: {
                        HStack {
                            Label("一键独立登录 Cue（支持 Google / Apple / 邮箱）", systemImage: "person.badge.key.fill")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            if isWorking { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(isWorking)

                case .hark:
                    Button {
                        Task { await runHarkOAuth(provider: "google") }
                    } label: {
                        HStack {
                            Label("Google 账号一键独立登录（推荐）", systemImage: "globe")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            if isWorking { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(isWorking)

                    Button {
                        Task { await runHarkOAuth(provider: "apple") }
                    } label: {
                        HStack {
                            Label("Apple ID 一键独立登录", systemImage: "apple.logo")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            if isWorking { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(isWorking)

                    Button {
                        Task { await startFreshEmbeddedLogin() }
                    } label: {
                        Label("邮箱 / 手机号验证码独立登录", systemImage: "envelope.fill")
                            .font(.subheadline)
                    }
                    .disabled(isWorking)

                case .muse:
                    Button {
                        Task { await startFreshEmbeddedLogin() }
                    } label: {
                        Label("打开 Muse 手机隔离窗口登录", systemImage: "sparkles")
                            .font(.subheadline.weight(.semibold))
                    }
                    .disabled(isWorking)

                case .gemini:
                    Button {
                        Task { await startFreshEmbeddedLogin() }
                    } label: {
                        Label("手机隔离窗口登录 Gemini（已适配真机 Safari）", systemImage: "wand.and.stars")
                            .font(.subheadline.weight(.semibold))
                    }
                    .disabled(isWorking)

                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            onOpenCookieImport()
                        }
                    } label: {
                        Label("从电脑浏览器导入 Cookie（防 Google 拦截备用）", systemImage: "key.fill")
                            .font(.subheadline)
                    }

                case .pickle, .custom:
                    Button {
                        Task { await startFreshEmbeddedLogin() }
                    } label: {
                        Label("打开内置隔离窗口登录", systemImage: "safari")
                    }
                    .disabled(isWorking)
                }
            }

            if assistant.platformKind != .gemini {
                Section {
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            onOpenCookieImport()
                        }
                    } label: {
                        Label("改用粘贴 Cookie / Token 导入", systemImage: "doc.on.clipboard")
                            .font(.subheadline)
                    }
                } footer: {
                    Text("每个多开账号均使用独立无痕弹窗/隔离容器，登完一个号再点侧边栏「+」新建第二个号即可多开互不串号。")
                }
            } else {
                Section {
                    EmptyView()
                } footer: {
                    Text("Gemini 登录须知：\n1. 请确认手机代理节点为美/日/新/台等支持 Gemini 的地区（香港/大陆节点会被拦截）。\n2. 进入窗口后若遇到 Google 提示浏览器不安全，可在窗口顶部一键切换「真机 Safari / iPad / 桌面」UA，或改用电脑无痕窗口导出 Cookie 粘贴。")
                }
            }
        }
    }

    // MARK: - Isolated In-App WebView Login (Muse / Hark Email / Gemini)

    private var embeddedWebLoginView: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: isWorking ? "arrow.triangle.2.circlepath" : (isError ? "exclamationmark.triangle.fill" : "lock.shield.fill"))
                        .foregroundStyle(isError ? Color.orange : Color.green)
                    Text(statusMessage ?? "请在此独立窗口登录，登录成功后将自动识别并切回原生聊天")
                        .font(.caption)
                        .foregroundStyle(Color.primary)
                        .lineLimit(3)
                    Spacer()
                    Button("清空重登") {
                        Task { await startFreshEmbeddedLogin() }
                    }
                    .font(.caption2.weight(.semibold))
                    .buttonStyle(.bordered)
                }

                if assistant.platformKind == .gemini {
                    HStack(spacing: 6) {
                        Text("浏览器伪装:")
                            .font(.caption2)
                            .foregroundStyle(Color.secondary)
                        ForEach(EmbeddedLoginUAMode.allCases) { mode in
                            Button(mode.shortLabel) {
                                loginUAMode = mode
                                isError = false
                                statusMessage = "已切换为「\(mode.shortLabel)」，正在重新加载 Google 登录页..."
                                webReloadToken = UUID()
                            }
                            .font(.caption2.weight(loginUAMode == mode ? .bold : .regular))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Capsule().fill(loginUAMode == mode ? Color.accentColor : Color(.tertiarySystemFill))
                            )
                            .foregroundStyle(loginUAMode == mode ? Color.white : Color.primary)
                            .buttonStyle(.plain)
                        }
                        Spacer()
                        Button("改导 Cookie") {
                            pollTask?.cancel()
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                onOpenCookieImport()
                            }
                        }
                        .font(.caption2.weight(.semibold))
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemBackground))

            Divider()

            IsolatedLoginWebView(
                assistant: assistant,
                loginURL: embeddedLoginURL,
                uaMode: loginUAMode,
                reloadToken: webReloadToken,
                onGoogleBlocked: { reason in
                    isError = true
                    statusMessage = reason
                },
                onReachedTargetHost: {
                    Task {
                        _ = await checkEmbeddedCookiesReady(forceVerify: false)
                    }
                }
            )
        }
    }

    private var embeddedLoginURL: URL {
        switch assistant.platformKind {
        case .muse:
            return URL(string: "https://muse.ai/")!
        case .hark:
            return URL(string: "https://app.hark.com/login")!
        case .cue:
            return URL(string: NativeIndependentLoginManager.cueDesktopLoginURL)!
        case .gemini:
            return URL(string: "https://accounts.google.com/ServiceLogin?hl=zh-CN&continue=https%3A%2F%2Fgemini.google.com%2Fapp")!
        case .pickle, .custom:
            return assistant.resolvedWebURL ?? URL(string: "https://www.google.com")!
        }
    }

    // MARK: - Actions

    private func runCueOAuth() async {
        isWorking = true
        isError = false
        statusMessage = "正在打开 Cue 官方无痕授权弹窗..."
        let result = await NativeIndependentLoginManager.shared.loginCueIndependently()
        switch result {
        case .success(let items):
            await finalizeIndependentLogin(items: items)
        case .failure(let err):
            isWorking = false
            isError = true
            statusMessage = err.localizedDescription
        }
    }

    private func runHarkOAuth(provider: String) async {
        isWorking = true
        isError = false
        statusMessage = "正在连接 Hark 官方独立授权接口..."
        let result = await NativeIndependentLoginManager.shared.loginHarkIndependently(provider: provider)
        switch result {
        case .success(let items):
            await finalizeIndependentLogin(items: items)
        case .failure(let err):
            isWorking = false
            isError = true
            statusMessage = err.localizedDescription
        }
    }

    private func startFreshEmbeddedLogin() async {
        pollTask?.cancel()
        hasFinalizedLogin = false
        isWorking = false
        isError = false
        statusMessage = "正在准备全新独立容器..."
        // 清除当前账号容器内的旧失效 Cookie，确保服务器签发全新手机专属 Session
        await WebViewConfigFactory.clearWebsiteData(for: assistant)
        AccountCookieStore.shared.deleteCookieHeader(for: assistant.id)
        hubVM.webViewPool.removeAllInstances(for: assistant.id)
        webReloadToken = UUID()
        showEmbeddedWebLogin = true
        if assistant.platformKind == .gemini {
            statusMessage = "请输入 Google 账号密码登录；如遇拦截请点上方切换「iPad / 桌面 Safari」或「改导 Cookie」。"
        } else {
            statusMessage = "请在此完成登录，成功后将自动提取手机专属会话并切回原生聊天。"
        }
        startAutoCookieWatcher()
    }

    private func startAutoCookieWatcher() {
        pollTask?.cancel()
        pollTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if Task.isCancelled || hasFinalizedLogin { return }
                let captured = await checkEmbeddedCookiesReady(forceVerify: false)
                if captured { return }
            }
        }
    }

    private func manuallyVerifyWebLogin() async {
        isWorking = true
        isError = false
        statusMessage = "正在提取并校验新登录态..."
        let result = await verifyEmbeddedCookies(forceVerify: true)
        switch result {
        case .verified(let items, let snap):
            pollTask?.cancel()
            await finalizeIndependentLogin(items: items, preverifiedSnapshot: snap)
        case .notReady(let reason):
            isWorking = false
            isError = true
            statusMessage = reason
        }
    }

    private enum CookieVerifyResult {
        case verified([ParsedCookieItem], AccountQuotaSnapshot?)
        case notReady(String)
    }

    private func checkEmbeddedCookiesReady(forceVerify: Bool) async -> Bool {
        guard !hasFinalizedLogin else { return true }
        let result = await verifyEmbeddedCookies(forceVerify: forceVerify)
        switch result {
        case .verified(let items, let snap):
            guard !hasFinalizedLogin else { return true }
            hasFinalizedLogin = true
            // 在独立 MainActor Task 中完成收尾，避免在被取消的 pollTask 中途中断
            Task { @MainActor in
                pollTask?.cancel()
                await finalizeIndependentLogin(items: items, preverifiedSnapshot: snap)
            }
            return true
        case .notReady:
            return false
        }
    }

    private func verifyEmbeddedCookies(forceVerify: Bool) async -> CookieVerifyResult {
        let store = WebViewConfigFactory.dataStore(for: assistant).httpCookieStore
        let allCookies = await store.allCookies()
        let now = Date()
        let allowed = assistant.platformKind.cookieDomains
        let matched = allCookies.filter { cookie in
            if let exp = cookie.expiresDate, exp < now { return false }
            let val = cookie.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !val.isEmpty else { return false }
            let dom = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return allowed.isEmpty || allowed.contains { target in
                dom == target || dom.hasSuffix(".\(target)") || target.hasSuffix(".\(dom)")
            }
        }

        let names = Set(matched.map { $0.name.lowercased() })
        let hasKeyCookie: Bool = {
            switch assistant.platformKind {
            case .muse:
                return names.contains("hatch_sess")
            case .hark:
                return names.contains { $0.contains("hark.session_token") }
            case .cue:
                return names.contains("cue_session_id") || names.contains("session_id")
            case .gemini:
                return names.contains("__secure-1psid")
            case .pickle, .custom:
                return !matched.isEmpty
            }
        }()

        guard hasKeyCookie || (forceVerify && !matched.isEmpty) else {
            if assistant.platformKind == .gemini {
                return .notReady("暂未检测到 Google 登录 Cookie（__Secure-1PSID），请先完成 Google 账号登录并进入 Gemini 主页后再点「我已登录」。")
            }
            return .notReady("暂未检测到有效登录态，请确认网页已登录进入主界面后再点「我已登录」。")
        }

        let items = matched.map {
            ParsedCookieItem(
                name: $0.name,
                value: $0.value,
                domain: $0.domain,
                path: $0.path.isEmpty ? "/" : $0.path,
                secure: $0.isSecure
            )
        }
        let header = AccountCookieStore.buildCookieHeader(from: items)
        guard !header.isEmpty else {
            return .notReady("提取到的 Cookie 为空，请重试登录。")
        }

        if assistant.platformKind.supportsNativeQuota {
            let verify = await PlatformProtocolRouter.fetchStatusAndQuota(for: assistant, cookieHeader: header)
            switch verify {
            case .ok(let snap) where snap.isLoggedIn:
                return .verified(items, snap)
            case .ok:
                return .notReady("检测到 Cookie，但服务端仍返回未登录状态，请进入主对话界面后再点「我已登录」。")
            case .needsAuth(let msg):
                return .notReady(msg)
            case .fallbackWebView(let msg):
                return .notReady(msg)
            }
        } else {
            return .verified(items, nil)
        }
    }

    private func finalizeIndependentLogin(
        items: [ParsedCookieItem],
        preverifiedSnapshot: AccountQuotaSnapshot? = nil
    ) async {
        hasFinalizedLogin = true
        isWorking = true
        isError = false
        statusMessage = "登录成功，正在保存手机独立会话并刷新额度..."
        let (ok, msg) = await hubVM.applyIndependentLoginCookies(
            items,
            for: assistant,
            preverifiedSnapshot: preverifiedSnapshot
        )
        isWorking = false
        isError = !ok
        statusMessage = msg
        if ok {
            HapticFeedback.success()
            try? await Task.sleep(nanoseconds: 700_000_000)
            dismiss()
        } else {
            hasFinalizedLogin = false
        }
    }
}

// MARK: - Isolated WKWebView Wrapper for In-App Login

private struct IsolatedLoginWebView: UIViewRepresentable {
    let assistant: AIAssistant
    let loginURL: URL
    let uaMode: EmbeddedLoginUAMode
    let reloadToken: UUID
    let onGoogleBlocked: (String) -> Void
    let onReachedTargetHost: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            platformKind: assistant.platformKind,
            onGoogleBlocked: onGoogleBlocked,
            onReachedTargetHost: onReachedTargetHost
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WebViewConfigFactory.dataStore(for: assistant)
        config.allowsInlineMediaPlayback = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        // 保留系统真实 WebKit/iOS 指纹并补全 Mobile Safari 标识，最大程度兼容 Google/Meta OAuth
        config.applicationNameForUserAgent = UserAgentPresets.safariApplicationNameSuffix
        let webView = WKWebView(frame: .zero, configuration: config)
        applyUAMode(uaMode, to: webView)
        webView.allowsBackForwardNavigationGestures = true
        webView.uiDelegate = context.coordinator
        webView.navigationDelegate = context.coordinator
        context.coordinator.lastReloadToken = reloadToken
        context.coordinator.lastUAMode = uaMode
        webView.load(URLRequest(url: loginURL))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.onGoogleBlocked = onGoogleBlocked
        context.coordinator.onReachedTargetHost = onReachedTargetHost
        if context.coordinator.lastUAMode != uaMode || context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastUAMode = uaMode
            context.coordinator.lastReloadToken = reloadToken
            applyUAMode(uaMode, to: uiView)
            uiView.load(URLRequest(url: loginURL))
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.activePopup?.uiDelegate = nil
        coordinator.activePopup?.navigationDelegate = nil
        coordinator.activePopup?.removeFromSuperview()
        coordinator.activePopup = nil
        uiView.uiDelegate = nil
        uiView.navigationDelegate = nil
        uiView.stopLoading()
    }

    private func applyUAMode(_ mode: EmbeddedLoginUAMode, to webView: WKWebView) {
        switch mode {
        case .nativeSafari:
            // 不覆盖 customUserAgent，直接使用带真实 iOS 版本号的 applicationNameForUserAgent
            webView.customUserAgent = nil
            webView.configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        case .ipadSafari:
            webView.customUserAgent = UserAgentPresets.ipadSafari
            webView.configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        case .desktopSafari:
            webView.customUserAgent = UserAgentPresets.desktopSafari
            webView.configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        }
    }

    final class Coordinator: NSObject, WKUIDelegate, WKNavigationDelegate {
        let platformKind: PlatformProtocolKind
        var onGoogleBlocked: (String) -> Void
        var onReachedTargetHost: () -> Void
        var lastReloadToken: UUID?
        var lastUAMode: EmbeddedLoginUAMode?
        weak var activePopup: WKWebView?

        init(
            platformKind: PlatformProtocolKind,
            onGoogleBlocked: @escaping (String) -> Void,
            onReachedTargetHost: @escaping () -> Void
        ) {
            self.platformKind = platformKind
            self.onGoogleBlocked = onGoogleBlocked
            self.onReachedTargetHost = onReachedTargetHost
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let url = webView.url else { return }
            let host = (url.host ?? "").lowercased()
            let absolute = url.absoluteString.lowercased()

            if platformKind == .gemini && host.contains("gemini.google.com") {
                if absolute.contains("unsupported") {
                    onGoogleBlocked("当前代理地区不支持 Gemini（香港/大陆节点会被拒），请切换美/日/新/台节点后点「清空重登」。")
                } else {
                    onReachedTargetHost()
                }
                return
            }

            if host.contains("accounts.google.com") {
                if absolute.contains("disallowed_useragent") {
                    onGoogleBlocked("Google 拦截了当前 UA（disallowed_useragent），请点上方切换「iPad / 桌面 Safari」或点「改导 Cookie」。")
                    return
                }
                webView.evaluateJavaScript("document.body ? (document.body.innerText || '').slice(0, 600) : ''") { [weak self] val, _ in
                    guard let self, let text = val as? String else { return }
                    let low = text.lowercased()
                    if low.contains("may not be secure")
                        || low.contains("disallowed_useragent")
                        || text.contains("此浏览器或应用可能不安全")
                        || text.contains("无法让您登录") {
                        Task { @MainActor in
                            self.onGoogleBlocked("Google 提示当前内置浏览器受限，请点上方切换「iPad / 桌面 Safari」重试，或点右上「改导 Cookie」直接导入。")
                        }
                    }
                }
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let nsErr = error as NSError
            if nsErr.code == NSURLErrorCancelled { return }
            onGoogleBlocked("页面加载失败（请检查代理网络）：\(error.localizedDescription)")
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil {
                activePopup?.removeFromSuperview()
                let popup = WKWebView(frame: webView.bounds, configuration: configuration)
                popup.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                popup.customUserAgent = webView.customUserAgent
                popup.uiDelegate = self
                popup.navigationDelegate = self
                webView.addSubview(popup)
                activePopup = popup
                return popup
            }
            return nil
        }

        func webViewDidClose(_ webView: WKWebView) {
            if webView === activePopup {
                webView.uiDelegate = nil
                webView.navigationDelegate = nil
                webView.removeFromSuperview()
                activePopup = nil
            }
        }
    }
}
