import SwiftUI
import UIKit
import WebKit

/// 手机端「独立会话登录」统一弹窗：
/// - Cue：系统无痕 Safari 弹窗直接完成官方 OAuth（Google / Apple / 邮箱）并自动换取手机专属 Session
/// - Hark：支持 Google / Apple 官方 PKCE 无痕一键独立登录，或切换隔离 WebView 用邮箱/验证码独立登录
/// - Muse：先清理该账号独立容器的旧失效 Cookie，打开隔离 WebView 登录，自动检测新 hatch_sess 并校验通过后秒回原生聊天
/// 所有通过本页面建立的 Session 均由手机端独立签发，电脑网页切号或点「退出登录」绝不会导致手机掉线！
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
    @State private var pollTask: Task<Void, Never>?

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
                        Label("尝试内置隔离窗口登录 Gemini", systemImage: "wand.and.stars")
                    }
                    .disabled(isWorking)

                case .pickle, .custom:
                    Button {
                        Task { await startFreshEmbeddedLogin() }
                    } label: {
                        Label("打开内置隔离窗口登录", systemImage: "safari")
                    }
                    .disabled(isWorking)
                }
            }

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
                if assistant.platformKind == .gemini {
                    Text("提示：Google 对内置浏览器可能拦截登录。若从电脑导 Gemini Cookie，请用电脑无痕窗口（Ctrl+Shift+N）登录导出后直接关闭窗口，切勿点退出登录。")
                } else {
                    Text("每个多开账号均使用独立无痕弹窗/隔离容器，登完一个号再点侧边栏「+」新建第二个号即可多开互不串号。")
                }
            }
        }
    }

    // MARK: - Isolated In-App WebView Login (Muse / Hark Email)

    private var embeddedWebLoginView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: isWorking ? "arrow.triangle.2.circlepath" : "lock.shield.fill")
                    .foregroundStyle(isError ? Color.orange : Color.green)
                Text(statusMessage ?? "请在此独立窗口登录，登录成功后将自动识别并切回原生聊天（电脑退出不掉线）")
                    .font(.caption)
                    .foregroundStyle(Color.primary)
                    .lineLimit(2)
                Spacer()
                Button("清空重登") {
                    Task { await startFreshEmbeddedLogin() }
                }
                .font(.caption2.weight(.semibold))
                .buttonStyle(.bordered)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemBackground))

            Divider()

            IsolatedLoginWebView(
                assistant: assistant,
                loginURL: embeddedLoginURL,
                reloadToken: webReloadToken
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
            return URL(string: "https://gemini.google.com/app")!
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
        isWorking = false
        isError = false
        statusMessage = "正在准备全新独立容器..."
        // 清除当前账号容器内的旧失效 Cookie，确保服务器签发全新手机专属 Session
        await WebViewConfigFactory.clearWebsiteData(for: assistant)
        AccountCookieStore.shared.deleteCookieHeader(for: assistant.id)
        hubVM.webViewPool.removeAllInstances(for: assistant.id)
        webReloadToken = UUID()
        showEmbeddedWebLogin = true
        statusMessage = "请在此完成登录，成功后将自动提取手机专属会话并切回原生聊天。"
        startAutoCookieWatcher()
    }

    private func startAutoCookieWatcher() {
        pollTask?.cancel()
        pollTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if Task.isCancelled { return }
                let captured = await checkEmbeddedCookiesReady()
                if captured { return }
            }
        }
    }

    private func manuallyVerifyWebLogin() async {
        isWorking = true
        isError = false
        statusMessage = "正在提取并校验新登录态..."
        let ok = await checkEmbeddedCookiesReady(forceVerify: true)
        if !ok {
            isWorking = false
            isError = true
            statusMessage = "暂未检测到有效登录态，请确认网页已登录进入主界面后再点「我已登录」。"
        }
    }

    private func checkEmbeddedCookiesReady(forceVerify: Bool = false) async -> Bool {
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
            return false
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
        guard !header.isEmpty else { return false }

        // 先用原生协议接口真校验一次，确保不是未登录态的占位 Cookie
        if assistant.platformKind.supportsNativeQuota {
            let verify = await PlatformProtocolRouter.fetchStatusAndQuota(for: assistant, cookieHeader: header)
            guard case .ok(let snap) = verify, snap.isLoggedIn else {
                return false
            }
            pollTask?.cancel()
            await finalizeIndependentLogin(items: items, preverifiedSnapshot: snap)
            return true
        } else {
            pollTask?.cancel()
            await finalizeIndependentLogin(items: items)
            return true
        }
    }

    private func finalizeIndependentLogin(
        items: [ParsedCookieItem],
        preverifiedSnapshot: AccountQuotaSnapshot? = nil
    ) async {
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
        }
    }
}

// MARK: - Isolated WKWebView Wrapper for In-App Login

private struct IsolatedLoginWebView: UIViewRepresentable {
    let assistant: AIAssistant
    let loginURL: URL
    let reloadToken: UUID

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WebViewConfigFactory.dataStore(for: assistant)
        config.allowsInlineMediaPlayback = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = UserAgentPresets.mobileSafari
        webView.allowsBackForwardNavigationGestures = true
        webView.uiDelegate = context.coordinator
        context.coordinator.lastReloadToken = reloadToken
        webView.load(URLRequest(url: loginURL))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastReloadToken = reloadToken
            uiView.load(URLRequest(url: loginURL))
        }
    }

    final class Coordinator: NSObject, WKUIDelegate {
        var lastReloadToken: UUID?
        weak var activePopup: WKWebView?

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
                webView.addSubview(popup)
                activePopup = popup
                return popup
            }
            return nil
        }

        func webViewDidClose(_ webView: WKWebView) {
            if webView === activePopup {
                webView.removeFromSuperview()
                activePopup = nil
            }
        }
    }
}
