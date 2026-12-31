import Foundation

enum UserAgentPresets {
    /// 贴近真实 iPhone Mobile Safari 的 User-Agent，降低 Google/Apple/Meta OAuth 403 拦截概率
    static let mobileSafari =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Mobile/15E148 Safari/604.1"

    /// 桌面版 macOS Safari User-Agent，用于需要桌面布局或绕过移动端限制的站点
    static let desktopSafari =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15"

    static func string(for mode: UserAgentMode) -> String {
        switch mode {
        case .mobileSafari:
            return mobileSafari
        case .desktopSafari:
            return desktopSafari
        }
    }
}
