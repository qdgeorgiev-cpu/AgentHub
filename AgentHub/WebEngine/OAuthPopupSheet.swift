import SwiftUI
import UIKit
import WebKit

struct OAuthPopupSheet: View {
    let item: OAuthPopupItem
    let onDismiss: () -> Void

    @State private var currentHost: String = "第三方授权登录"

    var body: some View {
        NavigationStack {
            PersistentWebView(webView: item.webView)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(currentHost)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button("关闭") {
                            onDismiss()
                        }
                    }
                    ToolbarItemGroup(placement: .navigationBarTrailing) {
                        Button {
                            item.webView.reload()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }

                        if let url = item.webView.url {
                            Button {
                                UIApplication.shared.open(url)
                            } label: {
                                Image(systemName: "safari")
                            }
                        }
                    }
                }
                .onAppear {
                    if let host = item.webView.url?.host, !host.isEmpty {
                        currentHost = host
                    }
                }
        }
    }
}
