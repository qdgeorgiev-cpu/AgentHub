import SwiftUI
import UIKit

struct CookieImportSheet: View {
    @Environment(\.dismiss) private var dismiss

    let assistant: AIAssistant
    @ObservedObject var hubVM: AssistantHubViewModel

    @State private var rawInput: String = ""
    @State private var isImporting: Bool = false
    @State private var resultMessage: String?
    @State private var isSuccess: Bool = false

    private var previewParsed: [ParsedCookieItem] {
        AccountCookieStore.parsePastedCookies(
            rawInput,
            for: assistant.platformKind,
            fallbackHost: assistant.resolvedWebURL?.host
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("目标账号：\(assistant.name)（\(assistant.platformKind.displayName)）")
                            .font(.subheadline.weight(.semibold))
                        Text(platformHint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Label("注意：从电脑导出的 Cookie 与电脑共用会话，电脑切号时请直接关闭无痕窗口，切勿点网页「退出登录」；想彻底不掉线请优先用「手机独立登录」。", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(Color.orange)
                            .padding(.top, 2)
                    }
                    .padding(.vertical, 2)
                }

                Section {
                    HStack {
                        Text("粘贴 Cookie 内容")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            if let clip = UIPasteboard.general.string {
                                rawInput = clip
                                HapticFeedback.light()
                            }
                        } label: {
                            Label("一键粘贴剪贴板", systemImage: "doc.on.clipboard")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                    }

                    TextEditor(text: $rawInput)
                        .font(.system(.caption, design: .monospaced))
                        .frame(minHeight: 150)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    Text("支持 JSON / Header / Netscape / Cue Token")
                } footer: {
                    if !rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let count = previewParsed.count
                        Text(count > 0 ? "已识别 \(count) 条 Cookie 字段\(keyTokenStatus)" : "暂未识别到有效 Cookie，请检查复制内容是否完整。")
                            .foregroundStyle(count > 0 ? .green : .orange)
                    }
                }

                if let resultMessage {
                    Section("导入结果") {
                        Label(resultMessage, systemImage: isSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(isSuccess ? .green : .orange)
                    }
                }

                Section {
                    Button {
                        Task {
                            isImporting = true
                            let (ok, msg) = await hubVM.importCookies(rawText: rawInput, for: assistant)
                            isSuccess = ok
                            resultMessage = msg
                            isImporting = false
                            if ok {
                                HapticFeedback.success()
                                try? await Task.sleep(nanoseconds: 700_000_000)
                                dismiss()
                            }
                        }
                    } label: {
                        HStack {
                            Spacer()
                            if isImporting {
                                ProgressView().controlSize(.small)
                                Text("正在注入并校验实时额度...")
                            } else {
                                Label("导入 Cookie 并立即验证", systemImage: "key.fill")
                                    .font(.headline)
                            }
                            Spacer()
                        }
                    }
                    .disabled(previewParsed.isEmpty || isImporting)
                }
            }
            .navigationTitle("导入账号 Cookie")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private var platformHint: String {
        switch assistant.platformKind {
        case .gemini:
            return "在电脑 Chrome/Edge 登录 gemini.google.com 后，用 Cookie-Editor 导出 JSON 或复制 Cookie Header（必须包含 __Secure-1PSID）粘贴到此处，即可启用纯原生对话，完美绕过移动端 Google OAuth 拦截。"
        case .hark:
            return "可在「网页窗口」直接登录，或粘贴 app.hark.com 的 Cookie，导入后立即同步每日/每月额度与原生对话。"
        case .cue:
            return "支持粘贴 cue.im / manus.im 的 Cookie、cue:// 回调链接或直接粘贴 cue_session_id Token，导入后立即同步积分并启用原生流式对话。"
        case .muse:
            return "在「网页窗口」登录或粘贴 muse.ai 的 Cookie，导入后即可启用 Noise XX 加密原生直连对话，并同步实时订阅额度与重置时间（如遇机密 CVM 实例会自动提示切回网页）。"
        case .pickle, .custom:
            return "支持粘贴 Cookie-Editor 导出的 JSON 或标准 Cookie Header，自动注入该账号的独立隔离容器。"
        }
    }

    private var keyTokenStatus: String {
        let names = Set(previewParsed.map { $0.name.lowercased() })
        switch assistant.platformKind {
        case .gemini:
            return names.contains("__secure-1psid") ? "（已包含关键 __Secure-1PSID ✓）" : "（警告：缺少 __Secure-1PSID）"
        case .cue:
            return (names.contains("cue_session_id") || names.contains("session_id")) ? "（已包含关键 Session Token ✓）" : ""
        case .muse:
            return names.contains("hatch_sess") ? "（已包含关键 hatch_sess ✓）" : "（警告：缺少 hatch_sess，请在 muse.ai 页面导出）"
        case .hark:
            let hasHark = names.contains { $0.contains("hark.session_token") }
            return hasHark ? "（已包含关键 session_token ✓）" : ""
        default:
            return ""
        }
    }
}
