import PhotosUI
import SwiftUI
import UIKit

struct BroadcastInputBar: View {
    @ObservedObject var compareVM: CompareViewModel
    let targetCount: Int
    let onSend: (String) -> Void

    @State private var inputText: String = ""
    @State private var selectedPhotoItems: [PhotosPickerItem] = []

    var body: some View {
        VStack(spacing: 6) {
            if !compareVM.broadcastAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(compareVM.broadcastAttachments) { item in
                            ZStack(alignment: .topTrailing) {
                                if let image = ImageAttachmentStore.shared.loadImage(for: item) {
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 48, height: 48)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                }
                                Button {
                                    compareVM.removeBroadcastAttachment(item)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.white, .black.opacity(0.75))
                                }
                                .offset(x: 4, y: -4)
                            }
                        }
                        Text("图片将发送给原生 API 窗格")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                }
            }

            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    Section("快捷提示词模板") {
                        ForEach(compareVM.promptTemplates) { template in
                            Button(template.title) {
                                if inputText.isEmpty {
                                    inputText = template.content
                                } else {
                                    inputText += "\n" + template.content
                                }
                            }
                        }
                    }

                    Divider()

                    Button {
                        if let paste = UIPasteboard.general.string, !paste.isEmpty {
                            inputText += (inputText.isEmpty ? "" : "\n") + paste
                        } else if UIPasteboard.general.hasImages, let pastedImg = UIPasteboard.general.image {
                            compareVM.addBroadcastImage(pastedImg)
                            if inputText.isEmpty {
                                inputText = "请分析这张图片的内容："
                            }
                        }
                    } label: {
                        Label("粘贴剪贴板文字/图片", systemImage: "doc.on.clipboard")
                    }
                } label: {
                    Image(systemName: "wand.and.stars")
                        .font(.body)
                        .foregroundStyle(Color.accentColor)
                        .padding(.bottom, 7)
                }

                PhotosPicker(
                    selection: $selectedPhotoItems,
                    maxSelectionCount: 2,
                    matching: .images
                ) {
                    Image(systemName: "photo")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 7)
                }

                TextField("一问多答：同时广播给 \(targetCount) 个助手...", text: $inputText, axis: .vertical)
                    .lineLimit(1...4)
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color(.secondarySystemBackground))
                    )

                Button {
                    let textToSend = inputText
                    inputText = ""
                    onSend(textToSend)
                } label: {
                    Image(systemName: "paperplane.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(canBroadcast ? Color.accentColor : Color.secondary.opacity(0.4))
                }
                .disabled(!canBroadcast)
                .padding(.bottom, 1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        }
        .background(Color(.systemBackground))
        .onChange(of: selectedPhotoItems) { items in
            guard !items.isEmpty else { return }
            Task {
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        await MainActor.run {
                            compareVM.addBroadcastImage(image)
                        }
                    }
                }
                await MainActor.run {
                    selectedPhotoItems = []
                }
            }
        }
    }

    private var canBroadcast: Bool {
        !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !compareVM.broadcastAttachments.isEmpty
    }
}
