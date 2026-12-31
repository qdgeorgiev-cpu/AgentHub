import Foundation
import UIKit
import WebKit

enum WebViewScope: String, Hashable, Sendable {
    case hub
    case compare
}

struct WebViewSlotKey: Hashable, Sendable {
    let assistantID: UUID
    let scope: WebViewScope
}

struct WebPageState: Equatable {
    var isLoading: Bool = false
    var estimatedProgress: Double = 0
    var canGoBack: Bool = false
    var canGoForward: Bool = false
    var currentURL: URL?
    var pageTitle: String = ""
    var lastError: String?
}

struct OAuthPopupItem: Identifiable {
    let id = UUID()
    let webView: WKWebView
}

@MainActor
final class WebViewPool: NSObject, ObservableObject {
    @Published private(set) var pageStates: [WebViewSlotKey: WebPageState] = [:]
    @Published private(set) var loadedHubAssistantIDs: [UUID] = []
    @Published var activePopup: OAuthPopupItem?

    private var webViews: [WebViewSlotKey: WKWebView] = [:]
    private var observations: [WebViewSlotKey: [NSKeyValueObservation]] = [:]
    private var configuredSignature: [WebViewSlotKey: String] = [:]
    private var popupCoordinator: OAuthPopupDelegate?

    let broadcastInjector = BroadcastInjector()

    func webView(for assistant: AIAssistant, scope: WebViewScope) -> WKWebView {
        let key = WebViewSlotKey(assistantID: assistant.id, scope: scope)
        let signature = "\(assistant.useIsolatedDataStore)-\(assistant.userAgentMode.rawValue)"

        if let existing = webViews[key] {
            // 若用户切换了 UA 或数据隔离设置，自动重建以生效
            if configuredSignature[key] == signature {
                if scope == .hub, !loadedHubAssistantIDs.contains(assistant.id) {
                    Task { @MainActor [weak self] in
                        guard let self, !self.loadedHubAssistantIDs.contains(assistant.id) else { return }
                        self.loadedHubAssistantIDs.append(assistant.id)
                    }
                }
                return existing
            }
            destroyWebView(for: key)
        }

        let weakHandler = WeakScriptMessageHandler(delegate: broadcastInjector)
        let config = WebViewConfigFactory.makeConfiguration(
            for: assistant,
            broadcastHandler: weakHandler
        )

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = UserAgentPresets.string(for: assistant.userAgentMode)
        webView.allowsBackForwardNavigationGestures = true
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        webView.scrollView.keyboardDismissMode = .interactive

        webViews[key] = webView
        configuredSignature[key] = signature
        attachObservers(to: webView, key: key)

        let initialURL = assistant.resolvedWebURL
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.pageStates[key] = WebPageState(currentURL: initialURL)
            if scope == .hub, !self.loadedHubAssistantIDs.contains(assistant.id) {
                self.loadedHubAssistantIDs.append(assistant.id)
            }
        }

        if let url = initialURL {
            webView.load(URLRequest(url: url))
        }

        return webView
    }

    func existingWebView(for assistantID: UUID, scope: WebViewScope) -> WKWebView? {
        webViews[WebViewSlotKey(assistantID: assistantID, scope: scope)]
    }

    func state(for assistantID: UUID, scope: WebViewScope) -> WebPageState {
        pageStates[WebViewSlotKey(assistantID: assistantID, scope: scope)] ?? WebPageState()
    }

    func activateHubAssistant(_ assistant: AIAssistant) {
        guard assistant.mode == .web, !assistant.needsSetup else { return }
        _ = webView(for: assistant, scope: .hub)
    }

    func reload(assistant: AIAssistant, scope: WebViewScope) {
        let key = WebViewSlotKey(assistantID: assistant.id, scope: scope)
        if let webView = webViews[key] {
            if webView.url == nil, let url = assistant.resolvedWebURL {
                webView.load(URLRequest(url: url))
            } else {
                webView.reload()
            }
        } else {
            _ = webView(for: assistant, scope: scope)
        }
    }

    func loadHome(assistant: AIAssistant, scope: WebViewScope) {
        guard let url = assistant.resolvedWebURL else { return }
        let view = webView(for: assistant, scope: scope)
        view.load(URLRequest(url: url))
    }

    func goBack(assistantID: UUID, scope: WebViewScope) {
        webViews[WebViewSlotKey(assistantID: assistantID, scope: scope)]?.goBack()
    }

    func goForward(assistantID: UUID, scope: WebViewScope) {
        webViews[WebViewSlotKey(assistantID: assistantID, scope: scope)]?.goForward()
    }

    func updateUserAgent(for assistant: AIAssistant) {
        for scope in [WebViewScope.hub, .compare] {
            let key = WebViewSlotKey(assistantID: assistant.id, scope: scope)
            guard let webView = webViews[key] else { continue }
            webView.customUserAgent = UserAgentPresets.string(for: assistant.userAgentMode)
            webView.configuration.defaultWebpagePreferences.preferredContentMode =
                assistant.userAgentMode == .desktopSafari ? .desktop : .mobile
            configuredSignature[key] = "\(assistant.useIsolatedDataStore)-\(assistant.userAgentMode.rawValue)"
            webView.reload()
        }
    }

    /// 释放非当前活跃的后台 WebView 实例，优化内存占用
    @discardableResult
    func releaseBackgroundHubTabs(keeping activeID: UUID?) -> Int {
        let keysToDrop = webViews.keys.filter { key in
            key.scope == .hub && key.assistantID != activeID
        }
        for key in keysToDrop {
            destroyWebView(for: key)
        }
        loadedHubAssistantIDs.removeAll { id in
            id != activeID
        }
        return keysToDrop.count
    }

    func releaseCompareWebViews(keeping activeIDs: Set<UUID>) {
        let keysToDrop = webViews.keys.filter { key in
            key.scope == .compare && !activeIDs.contains(key.assistantID)
        }
        for key in keysToDrop {
            destroyWebView(for: key)
        }
    }

    func removeAllInstances(for assistantID: UUID) {
        for scope in [WebViewScope.hub, .compare] {
            destroyWebView(for: WebViewSlotKey(assistantID: assistantID, scope: scope))
        }
        loadedHubAssistantIDs.removeAll { $0 == assistantID }
    }

    func broadcast(text: String, to assistant: AIAssistant, scope: WebViewScope = .compare) async -> BroadcastResult {
        let view = webView(for: assistant, scope: scope)
        return await broadcastInjector.injectAndSend(text: text, into: view, assistant: assistant)
    }

    func dismissPopup() {
        if let popup = activePopup?.webView {
            popup.stopLoading()
            popup.uiDelegate = nil
            popup.navigationDelegate = nil
        }
        popupCoordinator = nil
        activePopup = nil
    }

    // MARK: - Private

    private func destroyWebView(for key: WebViewSlotKey) {
        observations.removeValue(forKey: key)
        if let view = webViews.removeValue(forKey: key) {
            view.stopLoading()
            view.navigationDelegate = nil
            view.uiDelegate = nil
            view.configuration.userContentController.removeScriptMessageHandler(
                forName: BroadcastInjector.messageHandlerName
            )
            view.removeFromSuperview()
        }
        configuredSignature.removeValue(forKey: key)
        pageStates.removeValue(forKey: key)
    }

    private func attachObservers(to webView: WKWebView, key: WebViewSlotKey) {
        let obs: [NSKeyValueObservation] = [
            webView.observe(\.isLoading, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor in
                    self?.updateState(for: key) { $0.isLoading = wv.isLoading }
                }
            },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor in
                    self?.updateState(for: key) { $0.estimatedProgress = wv.estimatedProgress }
                }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor in
                    self?.updateState(for: key) { $0.canGoBack = wv.canGoBack }
                }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor in
                    self?.updateState(for: key) { $0.canGoForward = wv.canGoForward }
                }
            },
            webView.observe(\.url, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor in
                    self?.updateState(for: key) { $0.currentURL = wv.url }
                }
            },
            webView.observe(\.title, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor in
                    self?.updateState(for: key) { $0.pageTitle = wv.title ?? "" }
                }
            }
        ]
        observations[key] = obs
    }

    private func updateState(for key: WebViewSlotKey, _ mutate: (inout WebPageState) -> Void) {
        var current = pageStates[key] ?? WebPageState()
        mutate(&current)
        pageStates[key] = current
    }

    private func keyForWebView(_ webView: WKWebView) -> WebViewSlotKey? {
        webViews.first(where: { $0.value === webView })?.key
    }
}

// MARK: - WKNavigationDelegate

extension WebViewPool: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard let key = keyForWebView(webView) else { return }
        updateState(for: key) { $0.lastError = nil }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        if nsError.code == NSURLErrorCancelled { return }
        guard let key = keyForWebView(webView) else { return }
        updateState(for: key) { $0.lastError = error.localizedDescription }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        if nsError.code == NSURLErrorCancelled { return }
        guard let key = keyForWebView(webView) else { return }
        updateState(for: key) { $0.lastError = error.localizedDescription }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }

        let scheme = (url.scheme ?? "").lowercased()
        if ["http", "https", "about", "blob", "data"].contains(scheme) {
            decisionHandler(.allow)
            return
        }

        // 处理外链自定义 URL Scheme（如 mailto / tel / 第三方 App 回调）
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
        decisionHandler(.cancel)
    }
}

// MARK: - WKUIDelegate (OAuth Popup + Media Permissions + JS Dialogs)

extension WebViewPool: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        // 完整支持 Google / Apple / Meta OAuth 弹窗（target="_blank" / window.open）
        let popup = WKWebView(frame: .zero, configuration: configuration)
        popup.customUserAgent = webView.customUserAgent ?? UserAgentPresets.mobileSafari
        popup.allowsBackForwardNavigationGestures = true

        let coordinator = OAuthPopupDelegate { [weak self] in
            Task { @MainActor in
                self?.dismissPopup()
            }
        }
        self.popupCoordinator = coordinator
        popup.uiDelegate = coordinator
        popup.navigationDelegate = coordinator

        self.activePopup = OAuthPopupItem(webView: popup)
        return popup
    }

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.grant)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        guard let presenter = Self.topViewController() else {
            completionHandler()
            return
        }
        let alert = UIAlertController(title: frame.request.url?.host ?? "网页提示", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler() })
        presenter.present(alert, animated: true)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        guard let presenter = Self.topViewController() else {
            completionHandler(false)
            return
        }
        let alert = UIAlertController(title: frame.request.url?.host ?? "网页确认", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler(true) })
        presenter.present(alert, animated: true)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        guard let presenter = Self.topViewController() else {
            completionHandler(nil)
            return
        }
        let alert = UIAlertController(title: frame.request.url?.host ?? "网页输入", message: prompt, preferredStyle: .alert)
        alert.addTextField { tf in tf.text = defaultText }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in
            completionHandler(alert.textFields?.first?.text)
        })
        presenter.present(alert, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let root = scenes.first(where: { $0.activationState == .foregroundActive })?.windows.first(where: \.isKeyWindow)?.rootViewController
            ?? scenes.first?.windows.first?.rootViewController
        var current = root
        while let presented = current?.presentedViewController {
            current = presented
        }
        return current
    }
}

@MainActor
final class OAuthPopupDelegate: NSObject, WKUIDelegate, WKNavigationDelegate {
    private let onClose: () -> Void

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
    }

    func webViewDidClose(_ webView: WKWebView) {
        onClose()
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        let scheme = (url.scheme ?? "").lowercased()
        if ["http", "https", "about", "blob", "data"].contains(scheme) {
            decisionHandler(.allow)
            return
        }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
        decisionHandler(.cancel)
    }
}
