import Foundation

/// 专为 AI 流式请求与低延迟连接优化的 URLSession 单例
enum APINetworkSession {
    static let streaming: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 300
        config.httpMaximumConnectionsPerHost = 8
        config.networkServiceType = .responsiveData
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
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
        return URLSession(configuration: config)
    }()
}

/// 应用启动时并发预热常用 AI 站点与 API 域名的 DNS + TCP + TLS 握手，显著降低首次打开延迟
enum NetworkWarmup {
    static func preconnect(assistants: [AIAssistant], profiles: [APIProfile]) {
        var hosts = Set<String>()
        var urls: [URL] = []

        for assistant in assistants where assistant.mode == .web {
            if let url = assistant.resolvedWebURL, let host = url.host?.lowercased(), !hosts.contains(host) {
                hosts.insert(host)
                if let root = URL(string: "\(url.scheme ?? "https")://\(host)/") {
                    urls.append(root)
                }
            }
            if assistant.platformKind == .muse, !hosts.contains("hatch.metaaivm.com") {
                hosts.insert("hatch.metaaivm.com")
                if let gw = URL(string: "https://hatch.metaaivm.com/") {
                    urls.append(gw)
                }
            }
        }

        for profile in profiles {
            if let url = URL(string: profile.normalizedBaseURL), let host = url.host?.lowercased(), !hosts.contains(host) {
                hosts.insert(host)
                if let root = URL(string: "\(url.scheme ?? "https")://\(host)/") {
                    urls.append(root)
                }
            }
        }

        guard !urls.isEmpty else { return }

        Task.detached(priority: .utility) {
            await withTaskGroup(of: Void.self) { group in
                for url in urls.prefix(8) {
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
