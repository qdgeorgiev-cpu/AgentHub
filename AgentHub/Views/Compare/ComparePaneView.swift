import SwiftUI

struct ComparePaneView: View {
    let target: CompareTarget
    @ObservedObject var hubVM: AssistantHubViewModel
    @ObservedObject var chatVM: NativeChatViewModel
    @ObservedObject var compareVM: CompareViewModel
    @ObservedObject var webViewPool: WebViewPool

    var isMaximized: Bool
    let onToggleMaximize: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            paneHeader
            Divider()

            ZStack(alignment: .top) {
                paneBody

                if let toast = compareVM.paneToasts[target.id] {
                    ToastBannerView(message: toast, systemImage: "doc.on.clipboard.fill")
                        .padding(.top, 8)
                        .padding(.horizontal, 8)
                        .zIndex(20)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: compareVM.paneToasts[target.id])
        }
        .background(Color(.systemBackground))
    }

    @ViewBuilder
    private var paneHeader: some View {
        switch target {
        case .web(let id):
            if let assistant = hubVM.assistants.first(where: { $0.id == id }) {
                let pageState = webViewPool.state(for: id, scope: .compare)
                HStack(spacing: 6) {
                    Image(systemName: assistant.symbolName)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color(hex: assistant.accentHex))

                    Text(assistant.name)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)

                    Text("Web")
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color(.tertiarySystemBackground)))
                        .foregroundStyle(.secondary)

                    if pageState.isLoading {
                        ProgressView()
                            .controlSize(.mini)
                    }

                    Spacer()

                    Button {
                        webViewPool.reload(assistant: assistant, scope: .compare)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                    }

                    maximizeButton
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(.secondarySystemBackground).opacity(0.8))
            }

        case .api(let id):
            if let profile = chatVM.profiles.first(where: { $0.id == id }) {
                let streaming = compareVM.apiPaneStreaming.contains(id)
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color(hex: profile.accentHex))
                        .frame(width: 8, height: 8)

                    Text(profile.name)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)

                    Text(profile.modelName)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer()

                    if streaming {
                        Button {
                            compareVM.stopAPIStream(profileID: id)
                        } label: {
                            Image(systemName: "stop.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    } else if !(compareVM.apiPaneMessages[id]?.isEmpty ?? true) {
                        Button {
                            compareVM.clearAPIPane(profileID: id)
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    maximizeButton
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(.secondarySystemBackground).opacity(0.8))
            }
        }
    }

    private var maximizeButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                onToggleMaximize()
            }
        } label: {
            Image(systemName: isMaximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .font(.caption.weight(.semibold))
                .padding(4)
        }
        .accessibilityLabel(isMaximized ? "还原分屏" : "最大化窗口")
    }

    @ViewBuilder
    private var paneBody: some View {
        switch target {
        case .web(let id):
            if let assistant = hubVM.assistants.first(where: { $0.id == id }) {
                let webView = webViewPool.webView(for: assistant, scope: .compare)
                PersistentWebView(webView: webView)
            } else {
                Text("助手已移除")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

        case .api(let id):
            if let profile = chatVM.profiles.first(where: { $0.id == id }) {
                CompareAPIPaneView(
                    profile: profile,
                    messages: compareVM.apiPaneMessages[id] ?? [],
                    isStreaming: compareVM.apiPaneStreaming.contains(id),
                    hasAPIKey: chatVM.hasAPIKey(for: id),
                    onStop: { compareVM.stopAPIStream(profileID: id) },
                    onClear: { compareVM.clearAPIPane(profileID: id) }
                )
            } else {
                Text("API 预设已移除")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
