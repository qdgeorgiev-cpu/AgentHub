import SwiftUI
import UniformTypeIdentifiers

struct ExportConfirmSheet: View {
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var settingsVM: SettingsViewModel
    let assistants: [AIAssistant]
    let profiles: [APIProfile]
    let templates: [PromptTemplate]

    @State private var includeAPIKeys: Bool = false
    @State private var showKeyWarningAlert: Bool = false
    @State private var exportDocument: JSONBackupDocument?
    @State private var showFileExporter: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section("将导出的内容") {
                    LabeledContent("AI 助手与 CSS 规则", value: "\(assistants.count) 个")
                    LabeledContent("原生 API 预设模板", value: "\(profiles.count) 个")
                    LabeledContent("广播快捷提示词", value: "\(templates.count) 条")
                }

                Section {
                    Toggle("同时导出 API Key（明文 JSON）", isOn: Binding(
                        get: { includeAPIKeys },
                        set: { newValue in
                            if newValue {
                                showKeyWarningAlert = true
                            } else {
                                includeAPIKeys = false
                            }
                        }
                    ))
                    .tint(.red)
                } header: {
                    Text("安全选项")
                } footer: {
                    Text("默认剔除所有 API Key，仅导出不含密钥的配置模板。若需要跨设备完整迁移，请确保妥善保管导出的 JSON 文件。")
                }

                Section {
                    Button {
                        if let doc = settingsVM.makeBackupDocument(
                            assistants: assistants,
                            profiles: profiles,
                            templates: templates,
                            includeAPIKeys: includeAPIKeys
                        ) {
                            exportDocument = doc
                            showFileExporter = true
                        }
                    } label: {
                        Label(includeAPIKeys ? "导出完整配置（含密钥）" : "导出安全配置模板（不含密钥）", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(includeAPIKeys ? .red : .accentColor)
                }
            }
            .navigationTitle("导出配置 JSON")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .alert("安全警告：包含明文密钥", isPresented: $showKeyWarningAlert) {
                Button("保持剔除（推荐）", role: .cancel) {
                    includeAPIKeys = false
                }
                Button("我已知晓风险，确认包含密钥", role: .destructive) {
                    includeAPIKeys = true
                }
            } message: {
                Text("导出的 JSON 文件将以明文包含您保存的所有 API Key。请勿分享给他人或上传至公开仓库。")
            }
            .fileExporter(
                isPresented: $showFileExporter,
                document: exportDocument,
                contentType: .json,
                defaultFilename: includeAPIKeys ? "AgentHub-FullBackup-Sensitive" : "AgentHub-Config-Safe"
            ) { result in
                switch result {
                case .success:
                    settingsVM.statusMessage = includeAPIKeys ? "已导出包含密钥的配置备份。" : "已导出安全配置模板（不含密钥）。"
                    HapticFeedback.success()
                    dismiss()
                case .failure(let error):
                    settingsVM.errorMessage = "导出失败：\(error.localizedDescription)"
                }
            }
        }
    }
}
