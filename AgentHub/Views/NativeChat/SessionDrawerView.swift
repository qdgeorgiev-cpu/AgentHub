import SwiftUI

struct SessionDrawerView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var chatVM: NativeChatViewModel

    @State private var searchText: String = ""
    @State private var renamingSummary: ChatSessionSummary?
    @State private var renameText: String = ""

    var body: some View {
        NavigationStack {
            List {
                if filteredSummaries.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text(searchText.isEmpty ? "暂无历史会话" : "没有匹配的会话")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(filteredSummaries) { summary in
                        let isCurrent = summary.id == chatVM.currentSession.id
                        Button {
                            chatVM.selectSession(id: summary.id)
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(summary.title)
                                            .font(.headline)
                                            .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(summary.updatedAt, style: .relative)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(summary.previewText)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                chatVM.deleteSession(id: summary.id)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                        .swipeActions(edge: .leading, allowsFullSwipe: false) {
                            Button {
                                renamingSummary = summary
                                renameText = summary.title
                            } label: {
                                Label("重命名", systemImage: "pencil")
                            }
                            .tint(.orange)
                        }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "搜索会话标题或内容")
            .navigationTitle("历史会话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        chatVM.createNewSession()
                        dismiss()
                    } label: {
                        Label("新对话", systemImage: "square.and.pencil")
                    }
                }
            }
            .alert("重命名会话", isPresented: Binding(
                get: { renamingSummary != nil },
                set: { if !$0 { renamingSummary = nil } }
            )) {
                TextField("会话名称", text: $renameText)
                Button("取消", role: .cancel) { renamingSummary = nil }
                Button("保存") {
                    if let target = renamingSummary {
                        chatVM.renameSession(id: target.id, newTitle: renameText)
                    }
                    renamingSummary = nil
                }
            }
        }
    }

    private var filteredSummaries: [ChatSessionSummary] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return chatVM.sessionSummaries }
        return chatVM.sessionSummaries.filter {
            $0.title.lowercased().contains(query) || $0.previewText.lowercased().contains(query)
        }
    }
}
