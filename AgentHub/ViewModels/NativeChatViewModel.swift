import Foundation
import SwiftUI
import UIKit

@MainActor
final class NativeChatViewModel: ObservableObject {
    private static let profilesFilename = "api_profiles.json"

    @Published var profiles: [APIProfile] = []
    @Published var selectedProfileID: UUID?
    @Published var sessionSummaries: [ChatSessionSummary] = []
    @Published var currentSession: ChatSession = ChatSession()
    @Published var isStreaming: Bool = false
    @Published var pendingAttachments: [ImageAttachment] = []
    @Published var fetchedModels: [String] = []
    @Published var isFetchingModels: Bool = false
    @Published var statusToast: String?
    @Published var alertMessage: String?

    private var activeStreamTask: Task<Void, Never>?

    init() {
        loadProfiles()
        loadSessions()
    }

    var selectedProfile: APIProfile? {
        if let id = selectedProfileID, let found = profiles.first(where: { $0.id == id }) {
            return found
        }
        return profiles.first
    }

    var effectiveSystemPrompt: String {
        currentSession.customSystemPrompt ?? selectedProfile?.systemPrompt ?? ""
    }

    var effectiveTemperature: Double {
        currentSession.customTemperature ?? selectedProfile?.temperature ?? 0.7
    }

    var effectiveMaxContextRounds: Int {
        currentSession.customMaxContextRounds ?? selectedProfile?.maxContextRounds ?? 12
    }

    // MARK: - Profiles Management

    func loadProfiles() {
        if let saved = JSONFileStore.shared.load([APIProfile].self, from: Self.profilesFilename), !saved.isEmpty {
            profiles = saved
        } else {
            profiles = APIProfile.defaultProfiles
            persistProfiles()
        }
        selectedProfileID = profiles.first?.id
    }

    func selectProfile(id: UUID) {
        selectedProfileID = id
        currentSession.profileID = id
        saveCurrentSession()
    }

    /// 微信桌面端式切换：点左侧某个原生 API AI 时，自动恢复该 AI 最近一次会话（若无则新建独立会话）
    func openProfileChat(id: UUID) {
        guard selectedProfileID != id || currentSession.profileID != id else { return }
        stopStreaming()
        selectedProfileID = id

        if let existing = sessionSummaries.first(where: { $0.profileID == id }),
           let loaded = JSONFileStore.shared.loadSession(id: existing.id) {
            currentSession = loaded
            pendingAttachments = []
        } else {
            let profileName = profiles.first(where: { $0.id == id })?.name ?? "新对话"
            let session = ChatSession(title: "\(profileName) 对话", profileID: id)
            currentSession = session
            pendingAttachments = []
            saveCurrentSession()
        }
    }

    func latestPreview(for profileID: UUID) -> String? {
        if currentSession.profileID == profileID,
           let last = currentSession.messages.last(where: { !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            return String(last.content.prefix(40))
        }
        if let summary = sessionSummaries.first(where: { $0.profileID == profileID }),
           summary.messageCount > 0 {
            return summary.previewText
        }
        return nil
    }

    func saveProfile(_ profile: APIProfile, apiKey: String) {
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
        persistProfiles()

        do {
            let usedKeychain = try KeychainStore.shared.saveAPIKey(apiKey, for: profile.id)
            if !usedKeychain, let diag = KeychainStore.shared.lastStatusMessage {
                showToast(diag)
            }
        } catch {
            alertMessage = "保存 API Key 失败：\(error.localizedDescription)"
        }

        if selectedProfileID == nil {
            selectedProfileID = profile.id
        }
    }

    func deleteProfile(id: UUID) {
        KeychainStore.shared.deleteAPIKey(for: id)
        profiles.removeAll { $0.id == id }
        if selectedProfileID == id {
            selectedProfileID = profiles.first?.id
        }
        persistProfiles()
    }

    func apiKey(for profileID: UUID) -> String {
        KeychainStore.shared.loadAPIKey(for: profileID) ?? ""
    }

    func hasAPIKey(for profileID: UUID) -> Bool {
        KeychainStore.shared.hasAPIKey(for: profileID)
    }

    func fetchModels(for profile: APIProfile, apiKey: String) async {
        isFetchingModels = true
        defer { isFetchingModels = false }
        do {
            let models = try await LLMStreamRouter.fetchModels(profile: profile, apiKey: apiKey)
            fetchedModels = models
            if models.isEmpty {
                showToast("接口返回空模型列表")
            } else {
                showToast("成功拉取 \(models.count) 个模型")
            }
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func replaceProfiles(_ imported: [APIProfile], importedKeys: [String: String]?) {
        guard !imported.isEmpty else { return }
        profiles = imported
        persistProfiles()

        if let importedKeys {
            for profile in imported {
                if let key = importedKeys[profile.id.uuidString], !key.isEmpty {
                    _ = try? KeychainStore.shared.saveAPIKey(key, for: profile.id)
                }
            }
        }
        selectedProfileID = profiles.first?.id
    }

    // MARK: - Sessions Management

    func loadSessions() {
        let summaries = JSONFileStore.shared.loadSessionSummaries()
            .sorted(by: { $0.updatedAt > $1.updatedAt })
        sessionSummaries = summaries

        if let first = summaries.first,
           let loaded = JSONFileStore.shared.loadSession(id: first.id) {
            currentSession = loaded
            if let pid = loaded.profileID, profiles.contains(where: { $0.id == pid }) {
                selectedProfileID = pid
            }
        } else {
            createNewSession()
        }
    }

    func createNewSession() {
        stopStreaming()
        let session = ChatSession(title: "新对话", profileID: selectedProfileID)
        currentSession = session
        pendingAttachments = []
        saveCurrentSession()
    }

    func selectSession(id: UUID) {
        stopStreaming()
        if let loaded = JSONFileStore.shared.loadSession(id: id) {
            currentSession = loaded
            pendingAttachments = []
            if let pid = loaded.profileID, profiles.contains(where: { $0.id == pid }) {
                selectedProfileID = pid
            }
        }
    }

    func renameSession(id: UUID, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if currentSession.id == id {
            currentSession.title = trimmed
            currentSession.updatedAt = Date()
            saveCurrentSession()
            return
        }

        if var loaded = JSONFileStore.shared.loadSession(id: id) {
            loaded.title = trimmed
            loaded.updatedAt = Date()
            JSONFileStore.shared.saveSession(loaded)
            upsertSummary(loaded.summary)
        }
    }

    func deleteSession(id: UUID) {
        if let loaded = JSONFileStore.shared.loadSession(id: id) {
            let attachments = loaded.messages.flatMap(\.attachments)
            ImageAttachmentStore.shared.deleteAttachments(attachments)
        }
        JSONFileStore.shared.deleteSession(id: id)
        sessionSummaries.removeAll { $0.id == id }
        JSONFileStore.shared.saveSessionSummaries(sessionSummaries)

        if currentSession.id == id {
            if let next = sessionSummaries.first {
                selectSession(id: next.id)
            } else {
                createNewSession()
            }
        }
    }

    func updateSessionParameters(systemPrompt: String?, temperature: Double?, maxRounds: Int?) {
        currentSession.customSystemPrompt = systemPrompt
        currentSession.customTemperature = temperature
        currentSession.customMaxContextRounds = maxRounds
        saveCurrentSession()
    }

    // MARK: - Attachments

    func addPendingImage(_ image: UIImage) {
        if let attachment = ImageAttachmentStore.shared.saveImage(image) {
            pendingAttachments.append(attachment)
        }
    }

    func removePendingAttachment(_ attachment: ImageAttachment) {
        pendingAttachments.removeAll { $0.id == attachment.id }
        ImageAttachmentStore.shared.deleteAttachments([attachment])
    }

    // MARK: - Streaming Chat

    func sendMessage(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !pendingAttachments.isEmpty else { return }
        guard let profile = selectedProfile else {
            alertMessage = "请先在设置中创建一个 API 预设。"
            return
        }

        stopStreaming()

        let attachments = pendingAttachments
        pendingAttachments = []

        let userMessage = ChatMessage(
            role: .user,
            content: trimmed,
            attachments: attachments
        )
        currentSession.messages.append(userMessage)
        currentSession.profileID = profile.id
        currentSession.updatedAt = Date()

        // 自动用首条用户消息命名新对话
        if currentSession.title == "新对话" && !trimmed.isEmpty {
            currentSession.title = String(trimmed.prefix(24))
        }

        startStreamingResponse(for: profile)
    }

    func regenerateLastResponse() {
        guard let profile = selectedProfile else { return }
        stopStreaming()

        // 移除末尾的助手消息（如果是错误消息或旧回复）
        if let last = currentSession.messages.last, last.role == .assistant {
            currentSession.messages.removeLast()
        }
        guard currentSession.messages.contains(where: { $0.role == .user }) else { return }
        startStreamingResponse(for: profile)
    }

    func stopStreaming() {
        activeStreamTask?.cancel()
        activeStreamTask = nil
        if isStreaming {
            isStreaming = false
            saveCurrentSession()
        }
    }

    private func startStreamingResponse(for profile: APIProfile) {
        let assistantPlaceholder = ChatMessage(role: .assistant, content: "")
        let assistantID = assistantPlaceholder.id
        currentSession.messages.append(assistantPlaceholder)
        saveCurrentSession()

        let historyForRequest = Array(currentSession.messages.dropLast())
        let context = LLMRequestContext(
            profile: profile,
            apiKey: apiKey(for: profile.id),
            messages: historyForRequest,
            systemPrompt: effectiveSystemPrompt,
            temperature: effectiveTemperature,
            maxContextRounds: effectiveMaxContextRounds
        )

        isStreaming = true
        activeStreamTask = Task { [weak self] in
            guard let self else { return }
            do {
                let stream = LLMStreamRouter.streamChat(context: context)
                for try await chunk in stream {
                    if Task.isCancelled { break }
                    self.appendChunk(chunk, to: assistantID)
                }
                self.isStreaming = false
                self.currentSession.updatedAt = Date()
                self.saveCurrentSession()
            } catch is CancellationError {
                self.isStreaming = false
                self.saveCurrentSession()
            } catch {
                self.isStreaming = false
                self.markMessageError(error.localizedDescription, for: assistantID)
                self.saveCurrentSession()
            }
        }
    }

    private func appendChunk(_ chunk: String, to messageID: UUID) {
        guard let idx = currentSession.messages.firstIndex(where: { $0.id == messageID }) else { return }
        currentSession.messages[idx].content += chunk
    }

    private func markMessageError(_ errorText: String, for messageID: UUID) {
        guard let idx = currentSession.messages.firstIndex(where: { $0.id == messageID }) else { return }
        if currentSession.messages[idx].content.isEmpty {
            currentSession.messages[idx].content = "请求失败：\(errorText)"
            currentSession.messages[idx].isError = true
        } else {
            currentSession.messages[idx].content += "\n\n[中断：\(errorText)]"
        }
    }

    private func saveCurrentSession() {
        JSONFileStore.shared.saveSession(currentSession)
        upsertSummary(currentSession.summary)
    }

    private func upsertSummary(_ summary: ChatSessionSummary) {
        if let idx = sessionSummaries.firstIndex(where: { $0.id == summary.id }) {
            sessionSummaries[idx] = summary
        } else {
            sessionSummaries.insert(summary, at: 0)
        }
        sessionSummaries.sort(by: { $0.updatedAt > $1.updatedAt })
        JSONFileStore.shared.saveSessionSummaries(sessionSummaries)
    }

    private func persistProfiles() {
        JSONFileStore.shared.save(profiles, to: Self.profilesFilename)
    }

    func showToast(_ message: String) {
        statusToast = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if self.statusToast == message {
                self.statusToast = nil
            }
        }
    }
}
