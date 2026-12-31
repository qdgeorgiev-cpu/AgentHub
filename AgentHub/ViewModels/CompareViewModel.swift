import Foundation
import SwiftUI
import UIKit

@MainActor
final class CompareViewModel: ObservableObject {
    private static let selectionFilename = "compare_selection.json"
    private static let templatesFilename = "prompt_templates.json"

    @Published var selectedTargets: [CompareTarget] = []
    @Published var maximizedTargetID: String?
    @Published var portraitLayout: ComparePortraitLayout = .split
    @Published var portraitVisibleSlotPair: (Int, Int) = (0, 1)
    @Published var promptTemplates: [PromptTemplate] = []

    /// 分屏内每个原生 API 窗格各自独立的对话消息与流式状态
    @Published var apiPaneMessages: [UUID: [ChatMessage]] = [:]
    @Published var apiPaneStreaming: Set<UUID> = []

    /// 每个窗格顶部的轻提示（例如降级剪贴板提示 "已复制，请轻点输入框粘贴"）
    @Published var paneToasts: [String: String] = [:]

    /// 广播栏全局轻提示
    @Published var globalToast: String?

    /// 广播栏多模态图片附件（发送给原生 API 窗格，同时可附带文字描述给网页助手）
    @Published var broadcastAttachments: [ImageAttachment] = []

    private var activeAPITasks: [UUID: Task<Void, Never>] = [:]

    init() {
        loadTemplates()
        loadSelection()
    }

    func ensureValidTargets(assistants: [AIAssistant], profiles: [APIProfile]) {
        let validWebIDs = Set(assistants.filter { $0.mode == .web && !$0.needsSetup }.map(\.id))
        let validAPIIDs = Set(profiles.map(\.id))

        selectedTargets = selectedTargets.filter { target in
            switch target {
            case .web(let id):
                return validWebIDs.contains(id)
            case .api(let id):
                return validAPIIDs.contains(id)
            }
        }

        if selectedTargets.count < 2 {
            var defaults: [CompareTarget] = []
            for assistant in assistants where assistant.mode == .web && !assistant.needsSetup {
                if defaults.count < 2 {
                    defaults.append(.web(assistant.id))
                }
            }
            for profile in profiles where defaults.count < 2 {
                defaults.append(.api(profile.id))
            }
            selectedTargets = defaults
            persistSelection()
        }

        normalizePortraitPair()
    }

    func setTargets(_ targets: [CompareTarget], webViewPool: WebViewPool) {
        let clamped = Array(targets.prefix(4))
        guard clamped.count >= 2 else { return }
        selectedTargets = clamped
        maximizedTargetID = nil
        normalizePortraitPair()
        persistSelection()

        let activeWebIDs = Set(clamped.compactMap { target -> UUID? in
            if case .web(let id) = target { return id }
            return nil
        })
        webViewPool.releaseCompareWebViews(keeping: activeWebIDs)
    }

    func selectPortraitPair(first: Int, second: Int) {
        guard first >= 0, second >= 0,
              first < selectedTargets.count, second < selectedTargets.count,
              first != second else { return }
        portraitVisibleSlotPair = (first, second)
    }

    private func normalizePortraitPair() {
        let count = selectedTargets.count
        guard count >= 2 else {
            portraitVisibleSlotPair = (0, 1)
            return
        }
        let a = min(portraitVisibleSlotPair.0, count - 1)
        var b = min(portraitVisibleSlotPair.1, count - 1)
        if a == b {
            b = (a + 1) % count
        }
        portraitVisibleSlotPair = (a, b)
    }

    // MARK: - Concurrent Broadcast

    func broadcast(
        text: String,
        assistants: [AIAssistant],
        profiles: [APIProfile],
        webViewPool: WebViewPool
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !broadcastAttachments.isEmpty else { return }

        let attachments = broadcastAttachments
        broadcastAttachments = []
        HapticFeedback.medium()

        let assistantMap = Dictionary(uniqueKeysWithValues: assistants.map { ($0.id, $0) })
        let profileMap = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) })

        for target in selectedTargets {
            switch target {
            case .web(let id):
                guard let assistant = assistantMap[id] else { continue }
                let webPrompt = trimmed.isEmpty ? "（已附加图片，请在网页端上传图片）" : trimmed
                Task { @MainActor in
                    let result = await webViewPool.broadcast(text: webPrompt, to: assistant, scope: .compare)
                    if !result.success {
                        self.showPaneToast(targetID: target.id, message: "已复制，请轻点输入框粘贴")
                    }
                }

            case .api(let id):
                guard let profile = profileMap[id] else { continue }
                startAPIStream(
                    profile: profile,
                    prompt: trimmed,
                    attachments: attachments
                )
            }
        }
    }

    private func startAPIStream(
        profile: APIProfile,
        prompt: String,
        attachments: [ImageAttachment]
    ) {
        stopAPIStream(profileID: profile.id)

        var history = apiPaneMessages[profile.id] ?? []
        history.append(ChatMessage(role: .user, content: prompt, attachments: attachments))
        let placeholder = ChatMessage(role: .assistant, content: "")
        let assistantID = placeholder.id
        history.append(placeholder)
        apiPaneMessages[profile.id] = history
        apiPaneStreaming.insert(profile.id)

        let requestMessages = Array(history.dropLast())
        let apiKey = KeychainStore.shared.loadAPIKey(for: profile.id) ?? ""
        let context = LLMRequestContext(
            profile: profile,
            apiKey: apiKey,
            messages: requestMessages,
            systemPrompt: profile.systemPrompt,
            temperature: profile.temperature,
            maxContextRounds: profile.maxContextRounds
        )

        activeAPITasks[profile.id] = Task { [weak self] in
            guard let self else { return }
            do {
                let stream = LLMStreamRouter.streamChat(context: context)
                for try await chunk in stream {
                    if Task.isCancelled { break }
                    self.appendAPIChunk(chunk, profileID: profile.id, messageID: assistantID)
                }
                self.apiPaneStreaming.remove(profile.id)
                self.activeAPITasks.removeValue(forKey: profile.id)
            } catch is CancellationError {
                self.apiPaneStreaming.remove(profile.id)
                self.activeAPITasks.removeValue(forKey: profile.id)
            } catch {
                self.apiPaneStreaming.remove(profile.id)
                self.activeAPITasks.removeValue(forKey: profile.id)
                self.markAPIError(error.localizedDescription, profileID: profile.id, messageID: assistantID)
            }
        }
    }

    func stopAPIStream(profileID: UUID) {
        activeAPITasks[profileID]?.cancel()
        activeAPITasks.removeValue(forKey: profileID)
        apiPaneStreaming.remove(profileID)
    }

    func stopAllAPIStreams() {
        for task in activeAPITasks.values {
            task.cancel()
        }
        activeAPITasks.removeAll()
        apiPaneStreaming.removeAll()
    }

    func clearAPIPane(profileID: UUID) {
        stopAPIStream(profileID: profileID)
        apiPaneMessages[profileID] = []
    }

    private func appendAPIChunk(_ chunk: String, profileID: UUID, messageID: UUID) {
        guard var list = apiPaneMessages[profileID],
              let idx = list.firstIndex(where: { $0.id == messageID }) else { return }
        list[idx].content += chunk
        apiPaneMessages[profileID] = list
    }

    private func markAPIError(_ errorText: String, profileID: UUID, messageID: UUID) {
        guard var list = apiPaneMessages[profileID],
              let idx = list.firstIndex(where: { $0.id == messageID }) else { return }
        if list[idx].content.isEmpty {
            list[idx].content = "请求失败：\(errorText)"
            list[idx].isError = true
        } else {
            list[idx].content += "\n\n[中断：\(errorText)]"
        }
        apiPaneMessages[profileID] = list
    }

    // MARK: - Attachments & Templates

    func addBroadcastImage(_ image: UIImage) {
        if let item = ImageAttachmentStore.shared.saveImage(image) {
            broadcastAttachments.append(item)
        }
    }

    func removeBroadcastAttachment(_ item: ImageAttachment) {
        broadcastAttachments.removeAll { $0.id == item.id }
        ImageAttachmentStore.shared.deleteAttachments([item])
    }

    func addTemplate(title: String, content: String) {
        let t = PromptTemplate(title: title, content: content)
        promptTemplates.append(t)
        persistTemplates()
    }

    func deleteTemplate(id: UUID) {
        promptTemplates.removeAll { $0.id == id }
        persistTemplates()
    }

    func replaceTemplates(_ templates: [PromptTemplate]) {
        guard !templates.isEmpty else { return }
        promptTemplates = templates
        persistTemplates()
    }

    func showPaneToast(targetID: String, message: String) {
        paneToasts[targetID] = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            if self.paneToasts[targetID] == message {
                self.paneToasts.removeValue(forKey: targetID)
            }
        }
    }

    // MARK: - Persistence

    private func loadSelection() {
        if let saved = JSONFileStore.shared.load([CompareTarget].self, from: Self.selectionFilename) {
            selectedTargets = saved
        }
    }

    private func persistSelection() {
        JSONFileStore.shared.save(selectedTargets, to: Self.selectionFilename)
    }

    private func loadTemplates() {
        if let saved = JSONFileStore.shared.load([PromptTemplate].self, from: Self.templatesFilename), !saved.isEmpty {
            promptTemplates = saved
        } else {
            promptTemplates = PromptTemplate.defaults
            persistTemplates()
        }
    }

    private func persistTemplates() {
        JSONFileStore.shared.save(promptTemplates, to: Self.templatesFilename)
    }
}
