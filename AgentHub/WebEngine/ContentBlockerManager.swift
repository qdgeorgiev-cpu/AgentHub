import Foundation
import WebKit

/// 基于 WebKit 原生 C++ ContentRuleList 屏蔽常见第三方统计/埋点/广告脚本（不触碰 OAuth 登录与站点核心功能）
@MainActor
final class ContentBlockerManager {
    static let shared = ContentBlockerManager()

    private static let ruleIdentifier = "com.agenthub.ios.speedblocker.v1"
    private static let enabledKey = "agenthub.speed.trackerBlockerEnabled"

    private var cachedRuleList: WKContentRuleList?

    var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.enabledKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: Self.enabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.enabledKey)
        }
    }

    private init() {}

    func loadRuleListIfEnabled() async -> WKContentRuleList? {
        guard isEnabled else { return nil }
        if let cachedRuleList {
            return cachedRuleList
        }

        let store = WKContentRuleListStore.default()
        if let existing = await lookupRuleList(store: store) {
            cachedRuleList = existing
            return existing
        }

        if let compiled = await compileRuleList(store: store) {
            cachedRuleList = compiled
            return compiled
        }
        return nil
    }

    private func lookupRuleList(store: WKContentRuleListStore?) async -> WKContentRuleList? {
        guard let store else { return nil }
        return await withCheckedContinuation { continuation in
            store.lookUpContentRuleList(forIdentifier: Self.ruleIdentifier) { list, _ in
                continuation.resume(returning: list)
            }
        }
    }

    private func compileRuleList(store: WKContentRuleListStore?) async -> WKContentRuleList? {
        guard let store else { return nil }
        return await withCheckedContinuation { continuation in
            store.compileContentRuleList(
                forIdentifier: Self.ruleIdentifier,
                encodedContentRuleList: Self.rulesJSON
            ) { list, _ in
                continuation.resume(returning: list)
            }
        }
    }

    private static let rulesJSON = """
    [
      {
        "trigger": {
          "url-filter": ".*(google-analytics\\\\.com|googletagmanager\\\\.com|doubleclick\\\\.net|googlesyndication\\\\.com|connect\\\\.facebook\\\\.net|hotjar\\\\.com|clarity\\\\.ms|mixpanel\\\\.com|amplitude\\\\.com|segment\\\\.io|segment\\\\.com/v1|fullstory\\\\.com|intercom\\\\.io|datadoghq\\\\.com|browser-intake-datadoghq|sentry\\\\.io/api).*",
          "resource-type": ["script", "image", "raw", "fetch", "xmlhttprequest"]
        },
        "action": {
          "type": "block"
        }
      }
    ]
    """
}
