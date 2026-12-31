import SwiftUI
import UIKit
import WebKit

/// 将 WebViewPool 中常驻的 WKWebView 安全挂载到 SwiftUI 视图树中
struct PersistentWebView: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WebViewHostContainer {
        let container = WebViewHostContainer()
        container.attach(webView: webView)
        return container
    }

    func updateUIView(_ uiView: WebViewHostContainer, context: Context) {
        uiView.attach(webView: webView)
    }
}

final class WebViewHostContainer: UIView {
    private weak var hostedWebView: WKWebView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func attach(webView: WKWebView) {
        if hostedWebView === webView && webView.superview === self {
            return
        }
        hostedWebView?.removeFromSuperview()
        if webView.superview != nil && webView.superview !== self {
            webView.removeFromSuperview()
        }
        webView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
            webView.topAnchor.constraint(equalTo: topAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        hostedWebView = webView
    }
}
