import Foundation
import WebKit

enum WebViewConfigFactory {
    static var supportsPerAssistantIsolation: Bool {
        if #available(iOS 17.0, *) {
            return true
        }
        return false
    }

    @MainActor
    static func dataStore(for assistant: AIAssistant) -> WKWebsiteDataStore {
        if assistant.useIsolatedDataStore {
            if #available(iOS 17.0, *) {
                return WKWebsiteDataStore(forIdentifier: assistant.id)
            }
        }
        return WKWebsiteDataStore.default()
    }

    @MainActor
    static func makeConfiguration(
        for assistant: AIAssistant,
        broadcastHandler: WKScriptMessageHandler,
        contentRuleList: WKContentRuleList? = nil
    ) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore(for: assistant)
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.suppressesIncrementalRendering = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.applicationNameForUserAgent = UserAgentPresets.safariApplicationNameSuffix

        let pagePrefs = WKWebpagePreferences()
        pagePrefs.allowsContentJavaScript = true
        pagePrefs.preferredContentMode = assistant.userAgentMode == .desktopSafari ? .desktop : .mobile
        config.defaultWebpagePreferences = pagePrefs

        let controller = WKUserContentController()
        controller.add(broadcastHandler, name: BroadcastInjector.messageHandlerName)
        // Google 登录与 Gemini 页面对注入脚本和内容拦截敏感，跳过额外去壳脚本与追踪拦截以防触发安全风控
        if assistant.platformKind != .gemini {
            if NativeAppShellScript.isEnabled {
                controller.addUserScript(NativeAppShellScript.makeUserScript())
            }
            if let contentRuleList {
                controller.add(contentRuleList)
            }
        }
        config.userContentController = controller

        return config
    }

    @MainActor
    static func clearWebsiteData(for assistant: AIAssistant) async {
        let store = dataStore(for: assistant)
        let types = WKWebsiteDataStore.allWebsiteDataTypes()

        if assistant.useIsolatedDataStore, #available(iOS 17.0, *) {
            await store.removeData(ofTypes: types, modifiedSince: .distantPast)
            return
        }

        // 若使用共享默认 DataStore，则按目标域名精准清理，避免误退出其他助手
        guard let host = assistant.resolvedWebURL?.host?.lowercased() else {
            return
        }
        let baseDomain = rootDomain(from: host)
        let records = await store.dataRecords(ofTypes: types)
        let matched = records.filter { record in
            let name = record.displayName.lowercased()
            return name == host || name == baseDomain || name.hasSuffix(".\(baseDomain)") || host.hasSuffix(".\(name)")
        }
        if !matched.isEmpty {
            await store.removeData(ofTypes: types, for: matched)
        }
    }

    @MainActor
    static func clearAllWebsiteData() async {
        let store = WKWebsiteDataStore.default()
        await store.removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: .distantPast
        )
    }

    private static func rootDomain(from host: String) -> String {
        let parts = host.split(separator: ".")
        guard parts.count >= 2 else { return host }
        return parts.suffix(2).joined(separator: ".")
    }
}
