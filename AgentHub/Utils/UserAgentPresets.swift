import Foundation
import UIKit

@MainActor
enum UserAgentPresets {
    /// 读取真机当前 iOS 版本（如 26.3.1 -> osToken "26_3_1", safariVersion "26.3"），避免旧版 18_2 UA 被 Google 拦截
    private static var deviceIOSVersionTokens: (osToken: String, safariVersion: String) {
        let raw = UIDevice.current.systemVersion
        let parts = raw.split(separator: ".").map(String.init)
        let osToken = parts.isEmpty ? "18_2" : parts.joined(separator: "_")
        let safariVersion: String
        if parts.count >= 2 {
            safariVersion = "\(parts[0]).\(parts[1])"
        } else if let first = parts.first, !first.isEmpty {
            safariVersion = "\(first).0"
        } else {
            safariVersion = "18.2"
        }
        return (osToken, safariVersion)
    }

    /// 供 WKWebViewConfiguration.applicationNameForUserAgent 使用：
    /// 保留系统真实 WebKit/iOS 引擎指纹并补全 Mobile Safari 标识，Google 登录兼容率最高
    static var safariApplicationNameSuffix: String {
        let v = deviceIOSVersionTokens.safariVersion
        return "Version/\(v) Mobile/15E148 Safari/604.1"
    }

    /// 贴近真实 iPhone Mobile Safari 的 User-Agent（动态匹配本机 iOS 版本），降低 Google/Apple/Meta OAuth 403 拦截概率
    static var mobileSafari: String {
        let tokens = deviceIOSVersionTokens
        return "Mozilla/5.0 (iPhone; CPU iPhone OS \(tokens.osToken) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(tokens.safariVersion) Mobile/15E148 Safari/604.1"
    }

    /// 桌面版 macOS Safari User-Agent，用于需要桌面布局或绕过移动端限制的站点
    static var desktopSafari: String {
        let v = deviceIOSVersionTokens.safariVersion
        return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(v) Safari/605.1.15"
    }

    /// iPad Safari 桌面级 User-Agent（适合部分对 Mac/iPhone UA 校验差异化的登录页）
    static var ipadSafari: String {
        let tokens = deviceIOSVersionTokens
        return "Mozilla/5.0 (iPad; CPU OS \(tokens.osToken) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(tokens.safariVersion) Mobile/15E148 Safari/604.1"
    }

    static func string(for mode: UserAgentMode) -> String {
        switch mode {
        case .mobileSafari:
            return mobileSafari
        case .desktopSafari:
            return desktopSafari
        }
    }
}
