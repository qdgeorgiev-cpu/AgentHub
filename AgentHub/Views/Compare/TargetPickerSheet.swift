import SwiftUI

struct TargetPickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    let assistants: [AIAssistant]
    let profiles: [APIProfile]
    let initialSelection: [CompareTarget]
    let onConfirm: ([CompareTarget]) -> Void

    @State private var selection: [CompareTarget]

    init(
        assistants: [AIAssistant],
        profiles: [APIProfile],
        initialSelection: [CompareTarget],
        onConfirm: @escaping ([CompareTarget]) -> Void
    ) {
        self.assistants = assistants
        self.profiles = profiles
        self.initialSelection = initialSelection
        self.onConfirm = onConfirm
        self._selection = State(initialValue: initialSelection)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("请勾选 2 至 4 个目标，支持 Web 助手与原生 API 模型自由混搭对比。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Web 网页助手") {
                    let webAssistants = assistants.filter { $0.mode == .web && !$0.needsSetup }
                    if webAssistants.isEmpty {
                        Text("暂无已配置 URL 的 Web 助手")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(webAssistants) { assistant in
                            let target = CompareTarget.web(assistant.id)
                            selectionRow(
                                target: target,
                                title: assistant.name,
                                subtitle: assistant.urlString,
                                symbol: assistant.symbolName,
                                accentHex: assistant.accentHex
                            )
                        }
                    }
                }

                Section("原生 API 预设") {
                    ForEach(profiles) { profile in
                        let target = CompareTarget.api(profile.id)
                        selectionRow(
                            target: target,
                            title: profile.name,
                            subtitle: "\(profile.provider.shortName) · \(profile.modelName)",
                            symbol: profile.provider.symbolName,
                            accentHex: profile.accentHex
                        )
                    }
                }
            }
            .navigationTitle("选择对比目标（\(selection.count)/4）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        onConfirm(selection)
                        dismiss()
                    }
                    .disabled(selection.count < 2 || selection.count > 4)
                }
            }
        }
    }

    private func selectionRow(
        target: CompareTarget,
        title: String,
        subtitle: String,
        symbol: String,
        accentHex: String
    ) -> some View {
        let index = selection.firstIndex(of: target)
        let isSelected = index != nil
        let isDisabled = !isSelected && selection.count >= 4

        return Button {
            if let existingIndex = index {
                selection.remove(at: existingIndex)
            } else if selection.count < 4 {
                selection.append(target)
            }
            HapticFeedback.light()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .foregroundStyle(Color(hex: accentHex))
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if let order = index {
                    Text("\(order + 1)")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.accentColor))
                } else {
                    Image(systemName: "circle")
                        .foregroundStyle(.tertiary)
                }
            }
            .opacity(isDisabled ? 0.45 : 1)
        }
        .disabled(isDisabled)
    }
}
