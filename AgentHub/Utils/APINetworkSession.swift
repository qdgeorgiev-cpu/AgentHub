import Foundation

/// 专为 AI 流式请求与多账号协议直连优化的 URLSession 单例
/// 注意：显式关闭系统共享 CookieJar，防止多账号手动传入的 Cookie 请求头被 HTTPCookieStorage.shared 污染或覆盖
enum APINetworkSession {
    static let streaming: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 300
        config.httpMaximumConnectionsPerHost = 8
        config.networkServiceType = .responsiveData
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.allowsConstrainedNetworkAccess = true
        config.allowsExpensiveNetworkAccess = true
        return URLSession(configuration: config)
    }()

    static let warmup: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 5
        config.httpMaximumConnectionsPerHost = 6
        config.networkServiceType = .responsiveData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        return URLSession(configuration: config)
    }()

    /// 供 Muse / Cue 实时 WebSocket 通道使用：禁用 waitsForConnectivity 以便在代理异常或握手失败时快速返回诊断信息
    static func makeWebSocketConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 300
        config.networkServiceType = .responsiveData
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.allowsConstrainedNetworkAccess = true
        config.allowsExpensiveNetworkAccess = true
        return config
    }
}

/// 应用启动时并发预热常用 AI 站点与原生协议网关域名的 DNS + TCP + TLS 握手，显著降低首次发消息延迟
enum NetworkWarmup {
    static func preconnect(assistants: [AIAssistant], profiles: [APIProfile]) {
        var hosts = Set<String>()
        var urls: [URL] = []

        func appendHost(_ urlString: String) {
            guard let url = URL(string: urlString),
                  let host = url.host?.lowercased(),
                  !hosts.contains(host) else { return }
            hosts.insert(host)
            if let root = URL(string: "\(url.scheme ?? "https")://\(host)/") {
                urls.append(root)
            }
        }

        for assistant in assistants where assistant.mode == .web {
            if let url = assistant.resolvedWebURL {
                appendHost(url.absoluteString)
            }
            switch assistant.platformKind {
            case .muse:
                appendHost("https://hatch.metaaivm.com/")
            case .cue:
                appendHost("https://api.manus.im/")
            case .hark:
                appendHost("https://app.hark.com/")
            case .gemini:
                appendHost("https://gemini.google.com/")
            case .pickle, .custom:
                break
            }
        }

        for profile in profiles {
            appendHost(profile.normalizedBaseURL)
        }

        guard !urls.isEmpty else { return }

        Task.detached(priority: .utility) {
            await withTaskGroup(of: Void.self) { group in
                for url in urls.prefix(10) {
                    group.addTask {
                        var req = URLRequest(url: url)
                        req.httpMethod = "HEAD"
                        req.timeoutInterval = 4
                        req.networkServiceType = .responsiveData
                        _ = try? await APINetworkSession.warmup.data(for: req)
                    }
                }
            }
        }
    }
}
