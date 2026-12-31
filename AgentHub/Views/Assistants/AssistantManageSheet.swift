import SwiftUI

struct AssistantManageSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var hubVM: AssistantHubViewModel

    @State private var editingAssistant: AIAssistant?
    @State private var isAdding = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(hubVM.assistants) { assistant in
                        Button {
                            editingAssistant = assistant
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: assistant.symbolName)
                                    .font(.title3)
                                    .foregroundStyle(Color(hex: assistant.accentHex))
                                    .frame(width: 30)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(assistant.name)
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                        Text(assistant.mode.displayName)
                                            .font(.caption2)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(Color(.secondarySystemBackground)))
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(assistant.mode == .web ? (assistant.urlString.isEmpty ? "待配置 URL" : assistant.urlString) : (assistant.urlSchemeString.isEmpty ? "待配置 URL Scheme" : assistant.urlSchemeString))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }

                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .onMove { source, destination in
                        hubVM.moveAssistants(from: source, to: destination)
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { hubVM.assistants[$0].id }
                        for id in ids {
                            hubVM.deleteAssistant(id: id)
                        }
                    }
                } header: {
                    Text("拖动排序或轻点编辑")
                }

                Section {
                    Button {
                        hubVM.releaseBackgroundTabs()
                    } label: {
                        Label("释放后台标签内存（当前活跃 \(hubVM.webViewPool.loadedHubAssistantIDs.count) 个）", systemImage: "memorychip")
                    }
                }
            }
            .navigationTitle("管理 AI 助手")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    EditButton()
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button {
                        isAdding = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    Button("完成") {
                        dismiss()
                    }
                }
            }
            .sheet(item: $editingAssistant) { item in
                AssistantEditorSheet(
                    assistant: item,
                    isNew: false,
                    onSave: { hubVM.updateAssistant($0) },
                    onDelete: { hubVM.deleteAssistant(id: item.id) },
                    onClearCache: {
                        Task { await hubVM.clearCache(for: item) }
                    }
                )
            }
            .sheet(isPresented: $isAdding) {
                AssistantEditorSheet(
                    assistant: AIAssistant(name: ""),
                    isNew: true,
                    onSave: { hubVM.addAssistant($0) },
                    onDelete: nil,
                    onClearCache: nil
                )
            }
        }
    }
}
