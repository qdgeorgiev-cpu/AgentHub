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

struct DiscoveredWebAction: Identifiable, Codable, Hashable, Sendable {
    var id: String { "\(category)|\(label)|\(href)" }
    let label: String
    let href: String
    let category: String
}

struct PageInspectionSnapshot: Codable, Sendable {
    let pageTitle: String
    let currentURL: String
    let quotaHighlights: [String]
    let discoveredActions: [DiscoveredWebAction]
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
    private var compiledContentRuleList: WKContentRuleList?

    let broadcastInjector = BroadcastInjector()

    private static let prewarmEnabledKey = "agenthub.speed.prewarmTopAIs"

    static var isBackgroundPrewarmEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: prewarmEnabledKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: prewarmEnabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: prewarmEnabledKey)
        }
    }

    func preloadSpeedRules() async {
        let list = await ContentBlockerManager.shared.loadRuleListIfEnabled()
        compiledContentRuleList = list
        if let list {
            for view in webViews.values {
                view.configuration.userContentController.add(list)
            }
        }
    }

    /// 延迟在后台预热前 2 个使用网页模式的常用账号（原生协议账号无需预热 WebView，更省内存）
    func prewarmTopAssistants(_ assistants: [AIAssistant], excluding activeID: UUID?) async {
        guard Self.isBackgroundPrewarmEnabled else { return }
        try? await Task.sleep(nanoseconds: 1_200_000_000)

        let readyWebs = assistants.filter {
            $0.mode == .web && !$0.needsSetup && $0.preferredDisplayMode == .web && $0.id != activeID
        }
        let prioritized = readyWebs.sorted { a, b in
            let order: [PlatformProtocolKind] = [.gemini, .hark, .cue, .muse, .custom]
            let idxA = order.firstIndex(of: a.platformKind) ?? 99
            let idxB = order.firstIndex(of: b.platformKind) ?? 99
            return idxA < idxB
        }

        for item in prioritized.prefix(2) {
            if webViews[WebViewSlotKey(assistantID: item.id, scope: .hub)] == nil {
                _ = webView(for: item, scope: .hub)
                try? await Task.sleep(nanoseconds: 450_000_000)
            }
        }
    }

    private func makeFastRequest(url: URL) -> URLRequest {
        var req = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 45)
        req.networkServiceType = .responsiveData
        return req
    }

    func webView(for assistant: AIAssistant, scope: WebViewScope) -> WKWebView {
        let key = WebViewSlotKey(assistantID: assistant.id, scope: scope)
        let signature = "\(assistant.useIsolatedDataStore)-\(assistant.userAgentMode.rawValue)-\(NativeAppShellScript.isEnabled)"

        if let existing = webViews[key] {
            // 若用户切换了 UA、去壳模式或数据隔离设置，自动重建以生效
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
            broadcastHandler: weakHandler,
            contentRuleList: ContentBlockerManager.shared.isEnabled ? compiledContentRuleList : nil
        )

        let webView = WKWebView(frame: .zero, configuration: config)
        if assistant.platformKind == .gemini && assistant.userAgentMode == .mobileSafari {
            // 保留系统真实 WebKit/iOS 指纹 + applicationNameForUserAgent，避免 Google 登录 403
            webView.customUserAgent = nil
        } else {
            webView.customUserAgent = UserAgentPresets.string(for: assistant.userAgentMode)
        }
        webView.pageZoom = CGFloat(min(max(assistant.pageZoom, 0.6), 1.35))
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
            webView.load(makeFastRequest(url: url))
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
                webView.load(makeFastRequest(url: url))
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
        view.load(makeFastRequest(url: url))
    }

    func loadURL(_ url: URL, for assistant: AIAssistant, scope: WebViewScope = .hub) {
        let view = webView(for: assistant, scope: scope)
        view.load(makeFastRequest(url: url))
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
            if assistant.platformKind == .gemini && assistant.userAgentMode == .mobileSafari {
                webView.customUserAgent = nil
            } else {
                webView.customUserAgent = UserAgentPresets.string(for: assistant.userAgentMode)
            }
            webView.configuration.defaultWebpagePreferences.preferredContentMode =
                assistant.userAgentMode == .desktopSafari ? .desktop : .mobile
            configuredSignature[key] = "\(assistant.useIsolatedDataStore)-\(assistant.userAgentMode.rawValue)-\(NativeAppShellScript.isEnabled)"
            webView.reload()
        }
    }

    func updatePageZoom(for assistant: AIAssistant) {
        let clamped = CGFloat(min(max(assistant.pageZoom, 0.6), 1.35))
        for scope in [WebViewScope.hub, .compare] {
            let key = WebViewSlotKey(assistantID: assistant.id, scope: scope)
            webViews[key]?.pageZoom = clamped
        }
    }

    /// 扫描当前已打开网页中的可见额度/套餐片段以及设置/账户/账单入口
    func inspectPageSettingsAndQuota(for assistant: AIAssistant) async -> PageInspectionSnapshot {
        let view = webView(for: assistant, scope: .hub)
        let script = """
        (function() {
          var quotaRe = /(token|tokens|credit|credits|quota|usage|limit|balance|remaining|plan|billing|subscription|pro|plus|ultra|free|额度|剩余|积分|用量|套餐|订阅|会员|次\\/天|次\\/小时|万|余额)/i;
          var navRe = /(setting|settings|preference|preferences|account|profile|billing|usage|quota|plan|upgrade|subscription|credit|token|model|workspace|extension|task|menu|设置|偏好|账号|账户|个人|额度|用量|账单|订阅|套餐|升级|积分|模型)/i;
          var highlights = [];
          var seenText = {};

          function isShown(el) {
            if (!el || el.nodeType !== 1) return false;
            var st = window.getComputedStyle(el);
            if (!st || st.display === 'none' || st.visibility === 'hidden' || parseFloat(st.opacity || '1') === 0) return false;
            var r = el.getBoundingClientRect();
            return r.width > 0 && r.height > 0;
          }

          var all = document.querySelectorAll('span,p,div,li,a,button,h1,h2,h3,h4,td,dd,label');
          for (var i = 0; i < all.length && highlights.length < 10; i++) {
            var el = all[i];
            if (el.children.length > 3 || !isShown(el)) continue;
            var txt = (el.innerText || el.textContent || '').replace(/\\s+/g, ' ').trim();
            if (txt.length < 3 || txt.length > 90) continue;
            if (!quotaRe.test(txt)) continue;
            if (!/\\d|%|pro|plus|ultra|free|beta|套餐|会员|额度|token|credit|limit|plan/i.test(txt)) continue;
            var key = txt.toLowerCase();
            if (!seenText[key]) {
              seenText[key] = true;
              highlights.push(txt);
            }
          }

          var actions = [];
          var seenAction = {};
          var controls = document.querySelectorAll('a,button,[role="button"],[role="menuitem"],[role="tab"]');
          for (var j = 0; j < controls.length && actions.length < 14; j++) {
            var c = controls[j];
            if (!isShown(c)) continue;
            var label = (c.innerText || c.getAttribute('aria-label') || c.getAttribute('title') || '').replace(/\\s+/g, ' ').trim();
            var href = c.tagName === 'A' ? (c.href || '') : '';
            if (label.length === 0 && href.length === 0) continue;
            if (label.length > 44) label = label.slice(0, 44);
            var combined = (label + ' ' + href);
            if (!navRe.test(combined)) continue;
            var display = label || href;
            var aKey = display.toLowerCase() + '|' + href;
            if (!seenAction[aKey]) {
              seenAction[aKey] = true;
              var isQuota = /(billing|usage|quota|plan|upgrade|subscription|credit|token|额度|用量|账单|订阅|套餐|升级|积分)/i.test(combined);
              actions.push({
                label: display,
                href: href,
                category: isQuota ? 'quota' : 'settings'
              });
            }
          }

          return JSON.stringify({
            pageTitle: document.title || '',
            currentURL: window.location.href || '',
            quotaHighlights: highlights,
            discoveredActions: actions
          });
        })();
        """

        do {
            if let jsonString = try await view.evaluateJavaScript(script) as? String,
               let data = jsonString.data(using: .utf8),
               let decoded = try? JSONDecoder().decode(PageInspectionSnapshot.self, from: data) {
                return decoded
            }
        } catch {
            // Fall back to basic state info
        }
        let st = state(for: assistant.id, scope: .hub)
        return PageInspectionSnapshot(
            pageTitle: st.pageTitle,
            currentURL: st.currentURL?.absoluteString ?? assistant.urlString,
            quotaHighlights: [],
            discoveredActions: []
        )
    }

    /// 触发网页内已探测到的设置/额度链接或按钮
    func triggerDiscoveredAction(_ action: DiscoveredWebAction, for assistant: AIAssistant) async -> Bool {
        if let url = URL(string: action.href), !action.href.isEmpty,
           let scheme = url.scheme?.lowercased(), (scheme == "http" || scheme == "https") {
            loadURL(url, for: assistant, scope: .hub)
            return true
        }

        let view = webView(for: assistant, scope: .hub)
        guard let labelData = try? JSONSerialization.data(withJSONObject: [action.label]),
              let labelJSON = String(data: labelData, encoding: .utf8) else {
            return false
        }

        let script = """
        (function(targetArr) {
          var target = (targetArr[0] || '').toLowerCase();
          var controls = document.querySelectorAll('a,button,[role="button"],[role="menuitem"],[role="tab"]');
          for (var i = 0; i < controls.length; i++) {
            var c = controls[i];
            var txt = (c.innerText || c.getAttribute('aria-label') || c.getAttribute('title') || '').replace(/\\s+/g, ' ').trim().toLowerCase();
            if (txt && (txt === target || txt.indexOf(target) !== -1)) {
              c.click();
              return true;
            }
          }
          return false;
        })(\(labelJSON));
        """

        if let clicked = try? await view.evaluateJavaScript(script) as? Bool {
            return clicked
        }
        return false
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
        popup.customUserAgent = webView.customUserAgent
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
        guard let presenter = Self.presentableTopViewController() else {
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
        guard let presenter = Self.presentableTopViewController() else {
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
        guard let presenter = Self.presentableTopViewController() else {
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

    private static func presentableTopViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let root = scenes.first(where: { $0.activationState == .foregroundActive })?.windows.first(where: \.isKeyWindow)?.rootViewController
            ?? scenes.first?.windows.first?.rootViewController
        var current = root
        while let presented = current?.presentedViewController {
            current = presented
        }
        guard let presenter = current,
              presenter.presentedViewController == nil,
              !presenter.isBeingDismissed,
              !presenter.isBeingPresented,
              presenter.view.window != nil else {
            return nil
        }
        return presenter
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
