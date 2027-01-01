import Foundation
import SwiftUI
import UIKit

@MainActor
final class AssistantHubViewModel: ObservableObject {
    private static let filename = "assistants.json"
    private static let v20MigrationKey = "agenthub.presets.v2_0_migrated"
    private static let v21MigrationKey = "agenthub.presets.v2_1_migrated"

    @Published var assistants: [AIAssistant] = []
    @Published var selectedAssistantID: UUID?
    @Published var toastMessage: String?

    /// 每个账号的原生协议聊天记录、流式状态与额度刷新状态
    @Published var protocolMessages: [UUID: [ChatMessage]] = [:]
    @Published var protocolStreamingIDs: Set<UUID> = []
    @Published var refreshingQuotaIDs: Set<UUID> = []
    @Published var protocolNotices: [UUID: String] = [:]

    private var activeProtocolTasks: [UUID: Task<Void, Never>] = [:]
    let webViewPool: WebViewPool

    init(webViewPool: WebViewPool) {
        self.webViewPool = webViewPool
        loadAssistants()
    }

    var selectedAssistant: AIAssistant? {
        guard let id = selectedAssistantID else { return assistants.first }
        return assistants.first(where: { $0.id == id }) ?? assistants.first
    }

    // MARK: - Load & v2.0 / v2.1 Migration

    func loadAssistants() {
        if let saved = JSONFileStore.shared.load([AIAssistant].self, from: Self.filename), !saved.isEmpty {
            assistants = saved
            migrateToV2IfNeeded()
            migrateToV21IfNeeded()
        } else {
            assistants = AIAssistant.defaultPresets
            UserDefaults.standard.set(true, forKey: Self.v20MigrationKey)
            UserDefaults.standard.set(true, forKey: Self.v21MigrationKey)
            persist()
        }

        if let first = assistants.first {
            selectedAssistantID = first.id
            loadProtocolHistoryIfNeeded(for: first.id)
            if first.mode == .web && !first.needsSetup && first.preferredDisplayMode == .web {
                webViewPool.activateHubAssistant(first)
            }
        }
    }

    private func migrateToV2IfNeeded() {
        guard !UserDefaults.standard.bool(forKey: Self.v20MigrationKey) else { return }

        // 1. 按用户要求移除旧版预置的 Hey Momo
        assistants.removeAll {
            $0.id == AIAssistant.legacyHeyMomoID || $0.name.caseInsensitiveCompare("Hey Momo") == .orderedSame
        }

        // 2. 更新内置平台默认入口与原生协议属性
        for i in assistants.indices {
            let inferred = PlatformProtocolKind.infer(from: assistants[i].name, urlString: assistants[i].urlString)
            assistants[i].platformKind = inferred
            if WebViewConfigFactory.supportsPerAssistantIsolation {
                assistants[i].useIsolatedDataStore = true
            }
            switch inferred {
            case .hark:
                if assistants[i].urlString.contains("www.hark.com") || assistants[i].urlString.isEmpty {
                    assistants[i].urlString = "https://app.hark.com"
                }
                assistants[i].preferredDisplayMode = .native
            case .cue:
                if assistants[i].urlString.isEmpty || assistants[i].isPlaceholder {
                    assistants[i].urlString = "https://cue.im"
                    assistants[i].isPlaceholder = false
                }
                assistants[i].preferredDisplayMode = .native
            case .gemini:
                if assistants[i].urlString.isEmpty || assistants[i].urlString == "https://gemini.google.com" {
                    assistants[i].urlString = "https://gemini.google.com/app"
                }
                assistants[i].preferredDisplayMode = .native
            case .muse:
                assistants[i].preferredDisplayMode = .native
            case .pickle, .custom:
                break
            }
        }

        // 3. 确保核心平台至少各有一个默认主号
        for preset in [AIAssistant.geminiAgentPreset, AIAssistant.harkPreset, AIAssistant.cuePreset, AIAssistant.musePreset] {
            if !assistants.contains(where: { $0.platformKind == preset.platformKind }) {
                assistants.append(preset)
            }
        }

        UserDefaults.standard.set(true, forKey: Self.v20MigrationKey)
        persist()
    }

    private func migrateToV21IfNeeded() {
        guard !UserDefaults.standard.bool(forKey: Self.v21MigrationKey) else { return }

        // 1. 按用户要求移除无原生协议的 Pickle 预置
        assistants.removeAll {
            $0.id == AIAssistant.legacyPickleID || $0.platformKind == .pickle
        }

        // 2. 将已有 Muse 账号默认切换为原生 Noise XX 对话模式
        for i in assistants.indices where assistants[i].platformKind == .muse {
            assistants[i].preferredDisplayMode = .native
        }

        UserDefaults.standard.set(true, forKey: Self.v21MigrationKey)
        persist()
    }

    // MARK: - Selection & Multi-Account CRUD

    func selectAssistant(_ assistant: AIAssistant) {
        selectedAssistantID = assistant.id
        loadProtocolHistoryIfNeeded(for: assistant.id)
        if assistant.mode == .web && !assistant.needsSetup && assistant.preferredDisplayMode == .web {
            webViewPool.activateHubAssistant(assistant)
        }
    }

    func setDisplayMode(_ mode: AccountChatDisplayMode, for assistant: AIAssistant) {
        var updated = assistant
        updated.preferredDisplayMode = mode
        updateAssistant(updated)
        if mode == .web && !updated.needsSetup {
            webViewPool.activateHubAssistant(updated)
        } else if mode == .native {
            // 从网页切回原生时自动同步一次 Cookie 并刷新额度
            Task {
                _ = await AccountCookieStore.shared.syncCookiesFromWebView(for: updated)
                if updated.platformKind.supportsNativeQuota {
                    await refreshQuota(for: updated, silent: true)
                }
            }
        }
    }

    @discardableResult
    func addAccount(for platform: PlatformProtocolKind) -> AIAssistant {
        let samePlatformCount = assistants.filter { $0.platformKind == platform }.count
        let label = samePlatformCount == 0 ? "\(platform.shortName) · 主号" : "\(platform.shortName) · 账号 \(samePlatformCount + 1)"
        let account = AIAssistant(
            name: label,
            mode: .web,
            urlString: platform.defaultWebURL,
            symbolName: platform.defaultSymbol,
            accentHex: platform.defaultAccentHex,
            useIsolatedDataStore: WebViewConfigFactory.supportsPerAssistantIsolation,
            settingsURLString: platform.defaultWebURL,
            quotaURLString: platform == .gemini ? "https://one.google.com/plans" : platform.defaultWebURL,
            platformKind: platform,
            preferredDisplayMode: platform.supportsNativeChat ? .native : .web
        )
        if let lastIndex = assistants.lastIndex(where: { $0.platformKind == platform }) {
            assistants.insert(account, at: lastIndex + 1)
        } else {
            assistants.append(account)
        }
        persist()
        selectAssistant(account)
        HapticFeedback.success()
        showToast("已新增独立账号「\(account.name)」")
        return account
    }

    func addAssistant(_ assistant: AIAssistant) {
        assistants.append(assistant)
        persist()
        selectAssistant(assistant)
    }

    func updateAssistant(_ updated: AIAssistant) {
        guard let index = assistants.firstIndex(where: { $0.id == updated.id }) else {
            addAssistant(updated)
            return
        }
        let old = assistants[index]
        assistants[index] = updated
        persist()

        if old.userAgentMode != updated.userAgentMode {
            webViewPool.updateUserAgent(for: updated)
        }
        if abs(old.pageZoom - updated.pageZoom) > 0.001 {
            webViewPool.updatePageZoom(for: updated)
        }
        if old.useIsolatedDataStore != updated.useIsolatedDataStore || old.urlString != updated.urlString {
            webViewPool.removeAllInstances(for: updated.id)
            if selectedAssistantID == updated.id && updated.mode == .web && !updated.needsSetup && updated.preferredDisplayMode == .web {
                webViewPool.activateHubAssistant(updated)
            }
        }
    }

    func updatePageZoom(_ zoom: Double, for assistant: AIAssistant) {
        var copy = assistant
        copy.pageZoom = min(max(zoom, 0.6), 1.35)
        updateAssistant(copy)
    }

    func openURL(_ url: URL, for assistant: AIAssistant) {
        var copy = assistant
        if copy.preferredDisplayMode != .web {
            copy.preferredDisplayMode = .web
            updateAssistant(copy)
        }
        webViewPool.loadURL(url, for: copy, scope: .hub)
    }

    func deleteAssistant(id: UUID) {
        stopProtocolStream(for: id)
        webViewPool.removeAllInstances(for: id)
        AccountCookieStore.shared.deleteCookieHeader(for: id)
        protocolMessages.removeValue(forKey: id)
        assistants.removeAll { $0.id == id }
        if selectedAssistantID == id {
            selectedAssistantID = assistants.first?.id
        }
        persist()
    }

    func moveAssistants(from source: IndexSet, to destination: Int) {
        assistants.move(fromOffsets: source, toOffset: destination)
        persist()
    }

    func toggleUserAgent(for assistant: AIAssistant) {
        var copy = assistant
        copy.userAgentMode = assistant.userAgentMode == .mobileSafari ? .desktopSafari : .mobileSafari
        updateAssistant(copy)
        showToast("已切换为\(copy.userAgentMode.displayName)")
    }

    func releaseBackgroundTabs() {
        let count = webViewPool.releaseBackgroundHubTabs(keeping: selectedAssistantID)
        HapticFeedback.light()
        if count > 0 {
            showToast("已释放 \(count) 个后台标签以优化内存")
        } else {
            showToast("当前无后台常驻标签需要释放")
        }
    }

    func releaseSingleTab(id: UUID) {
        webViewPool.removeAllInstances(for: id)
        HapticFeedback.light()
        if let name = assistants.first(where: { $0.id == id })?.name {
            showToast("已关闭「\(name)」的后台网页进程")
        }
    }

    @discardableResult
    func duplicateAssistant(_ assistant: AIAssistant) -> AIAssistant {
        let sameKind = assistants.filter { $0.platformKind == assistant.platformKind }.count
        var clone = assistant
        clone.id = UUID()
        clone.name = "\(assistant.platformKind.shortName) · 账号 \(sameKind + 1)"
        clone.boundThreadID = ""
        clone.quotaSnapshot = nil
        clone.quotaMemo = ""
        if WebViewConfigFactory.supportsPerAssistantIsolation {
            clone.useIsolatedDataStore = true
        }
        if let idx = assistants.firstIndex(where: { $0.id == assistant.id }) {
            assistants.insert(clone, at: idx + 1)
        } else {
            assistants.append(clone)
        }
        persist()
        selectAssistant(clone)
        HapticFeedback.success()
        showToast("已多开独立账号「\(clone.name)」")
        return clone
    }

    func clearCache(for assistant: AIAssistant) async {
        await WebViewConfigFactory.clearWebsiteData(for: assistant)
        AccountCookieStore.shared.deleteCookieHeader(for: assistant.id)
        webViewPool.removeAllInstances(for: assistant.id)
        var copy = assistant
        copy.quotaSnapshot = nil
        copy.boundThreadID = ""
        updateAssistant(copy)
        if selectedAssistantID == assistant.id && copy.preferredDisplayMode == .web && !copy.needsSetup {
            webViewPool.activateHubAssistant(copy)
        }
        HapticFeedback.success()
        showToast("已清除「\(assistant.name)」的 Cookie 与缓存")
    }

    func openInExternalSafari(for assistant: AIAssistant) {
        let currentURL = webViewPool.state(for: assistant.id, scope: .hub).currentURL ?? assistant.resolvedWebURL
        guard let url = currentURL else {
            showToast("尚未配置有效的网页地址")
            return
        }
        UIApplication.shared.open(url)
    }

    func launchURLScheme(for assistant: AIAssistant) {
        guard let url = assistant.resolvedSchemeURL else {
            showToast("尚未配置有效的 URL Scheme")
            return
        }
        UIApplication.shared.open(url) { [weak self] opened in
            if !opened {
                Task { @MainActor in
                    self?.showToast("无法打开「\(assistant.urlSchemeString)」，请确认已安装对应 App")
                }
            }
        }
    }

    func replaceAssistants(_ imported: [AIAssistant]) {
        guard !imported.isEmpty else { return }
        for item in assistants {
            webViewPool.removeAllInstances(for: item.id)
        }
        assistants = imported
        persist()
        if let first = assistants.first {
            selectAssistant(first)
        }
    }

    // MARK: - Cookie Import & Real-Time Quota Sync

    func importCookies(rawText: String, for assistant: AIAssistant) async -> (Bool, String) {
        // 若粘贴的是 Cue 回调链接（含 login_code），自动调用官方接口换取真实独立 Token
        if assistant.platformKind == .cue,
           NativeIndependentLoginManager.extractCueCredential(from: rawText) != nil {
            switch await NativeIndependentLoginManager.shared.resolveCueCallbackURL(rawText) {
            case .success(let exchangedItems):
                return await applyIndependentLoginCookies(exchangedItems, for: assistant)
            case .failure(let err):
                return (false, err.localizedDescription)
            }
        }

        let parsed = AccountCookieStore.parsePastedCookies(
            rawText,
            for: assistant.platformKind,
            fallbackHost: assistant.resolvedWebURL?.host
        )
        guard !parsed.isEmpty else {
            return (false, "未能解析到有效 Cookie，请检查粘贴格式（支持 JSON、Cookie Header、Netscape 或 Cue Token）。")
        }

        return await applyIndependentLoginCookies(parsed, for: assistant)
    }

    func applyIndependentLoginCookies(
        _ parsed: [ParsedCookieItem],
        for assistant: AIAssistant,
        preverifiedSnapshot: AccountQuotaSnapshot? = nil
    ) async -> (Bool, String) {
        let header = AccountCookieStore.buildCookieHeader(from: parsed)
        guard !header.isEmpty else {
            return (false, "未提取到有效 Cookie 内容，请重试登录。")
        }

        AccountCookieStore.shared.saveCookieHeader(header, for: assistant.id)
        await AccountCookieStore.shared.injectCookies(parsed, into: assistant)

        if let idx = assistants.firstIndex(where: { $0.id == assistant.id }) {
            // 重新独立登录新会话时重置旧 boundThreadID，防止跨号串会话
            assistants[idx].boundThreadID = ""
            if assistants[idx].platformKind.supportsNativeChat {
                assistants[idx].preferredDisplayMode = .native
            }
            if let snap = preverifiedSnapshot {
                assistants[idx].quotaSnapshot = snap
            }
            persist()
        }
        protocolNotices.removeValue(forKey: assistant.id)

        if webViewPool.existingWebView(for: assistant.id, scope: .hub) != nil {
            webViewPool.reload(assistant: assistant, scope: .hub)
        }

        if let snap = preverifiedSnapshot, snap.isLoggedIn {
            showToast("「\(assistant.name)」独立登录成功（\(snap.summaryText)）")
            return (true, "手机独立登录成功（\(snap.summaryText)），与电脑端彻底隔离！")
        }

        if assistant.platformKind.supportsNativeQuota {
            await refreshQuota(for: assistant, silent: false)
            if let snap = assistants.first(where: { $0.id == assistant.id })?.quotaSnapshot {
                if snap.isLoggedIn {
                    return (true, "登录校验成功（\(snap.summaryText)），已保存至独立安全容器。")
                } else {
                    return (false, snap.statusNote ?? "登录凭证已写入，但校验未通过，请重试。")
                }
            }
        }

        showToast("已保存「\(assistant.name)」的独立登录态")
        return (true, "已保存 \(parsed.count) 条登录凭证至该账号独立容器。")
    }

    func syncWebViewCookiesAndRefreshQuota(for assistant: AIAssistant) async {
        _ = await AccountCookieStore.shared.syncCookiesFromWebView(for: assistant)
        await refreshQuota(for: assistant, silent: false)
    }

    func refreshQuota(for assistant: AIAssistant, silent: Bool = false) async {
        guard assistant.platformKind.supportsNativeQuota else { return }
        guard !refreshingQuotaIDs.contains(assistant.id) else { return }

        refreshingQuotaIDs.insert(assistant.id)
        defer { refreshingQuotaIDs.remove(assistant.id) }

        let cookieHeader = await AccountCookieStore.shared.resolveCookieHeaderFast(for: assistant)

        let outcome = await PlatformProtocolRouter.fetchStatusAndQuota(
            for: assistant,
            cookieHeader: cookieHeader
        )

        guard let idx = assistants.firstIndex(where: { $0.id == assistant.id }) else { return }

        switch outcome {
        case .ok(let snapshot):
            assistants[idx].quotaSnapshot = snapshot
            protocolNotices.removeValue(forKey: assistant.id)
            persist()
            if !silent {
                showToast("\(assistant.name)：\(snapshot.summaryText)")
            }
        case .needsAuth(let msg):
            assistants[idx].quotaSnapshot = AccountQuotaSnapshot(
                isLoggedIn: false,
                summaryText: "未登录",
                statusNote: msg
            )
            protocolNotices[assistant.id] = msg
            persist()
            if !silent {
                showToast(msg)
            }
        case .fallbackWebView(let msg):
            protocolNotices[assistant.id] = msg
            if !silent {
                showToast(msg)
            }
        }
    }

    func refreshAllQuotas() async {
        let targets = assistants.filter { $0.platformKind.supportsNativeQuota }
        await withTaskGroup(of: Void.self) { group in
            for item in targets {
                group.addTask { @MainActor in
                    await self.refreshQuota(for: item, silent: true)
                }
            }
        }
        HapticFeedback.light()
        showToast("已刷新全部账号状态与实时额度")
    }

    // MARK: - Native Protocol Streaming Chat

    func messages(for assistantID: UUID) -> [ChatMessage] {
        protocolMessages[assistantID] ?? []
    }

    func clearProtocolChat(for assistant: AIAssistant) {
        stopProtocolStream(for: assistant.id)
        protocolMessages[assistant.id] = []
        persistProtocolHistory(for: assistant.id)
        if let idx = assistants.firstIndex(where: { $0.id == assistant.id }) {
            assistants[idx].boundThreadID = ""
            persist()
        }
        showToast("已开启「\(assistant.name)」新对话")
    }

    func stopProtocolStream(for assistantID: UUID) {
        activeProtocolTasks[assistantID]?.cancel()
        activeProtocolTasks.removeValue(forKey: assistantID)
        protocolStreamingIDs.remove(assistantID)
    }

    func sendProtocolMessage(text: String, for assistant: AIAssistant) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        stopProtocolStream(for: assistant.id)
        protocolNotices.removeValue(forKey: assistant.id)

        var history = protocolMessages[assistant.id] ?? []
        history.append(ChatMessage(role: .user, content: trimmed))
        let placeholder = ChatMessage(role: .assistant, content: "")
        let assistantMsgID = placeholder.id
        history.append(placeholder)
        protocolMessages[assistant.id] = history
        persistProtocolHistory(for: assistant.id)

        protocolStreamingIDs.insert(assistant.id)
        let currentAssistant = assistants.first(where: { $0.id == assistant.id }) ?? assistant

        activeProtocolTasks[assistant.id] = Task { [weak self] in
            guard let self else { return }
            let cookieHeader = await AccountCookieStore.shared.resolveCookieHeaderFast(for: currentAssistant)

            let outcome = await PlatformProtocolRouter.sendMessage(
                prompt: trimmed,
                assistant: currentAssistant,
                cookieHeader: cookieHeader
            ) { [weak self] partialText in
                Task { @MainActor in
                    self?.updateProtocolAssistantMessage(
                        partialText,
                        isError: false,
                        assistantID: currentAssistant.id,
                        messageID: assistantMsgID
                    )
                }
            }

            if Task.isCancelled {
                self.protocolStreamingIDs.remove(currentAssistant.id)
                self.persistProtocolHistory(for: currentAssistant.id)
                return
            }

            self.protocolStreamingIDs.remove(currentAssistant.id)
            self.activeProtocolTasks.removeValue(forKey: currentAssistant.id)

            switch outcome {
            case .ok(let reply):
                self.updateProtocolAssistantMessage(
                    reply.text,
                    isError: false,
                    assistantID: currentAssistant.id,
                    messageID: assistantMsgID
                )
                if let threadID = reply.boundThreadID,
                   !threadID.isEmpty,
                   let idx = self.assistants.firstIndex(where: { $0.id == currentAssistant.id }) {
                    self.assistants[idx].boundThreadID = threadID
                    self.persist()
                }
                self.persistProtocolHistory(for: currentAssistant.id)
                // 对话结束后异步静默同步最新额度，不阻塞当前对话收尾
                if let latest = self.assistants.first(where: { $0.id == currentAssistant.id }) {
                    Task { @MainActor [weak self] in
                        await self?.refreshQuota(for: latest, silent: true)
                    }
                }

            case .needsAuth(let msg):
                self.updateProtocolAssistantMessage(
                    msg,
                    isError: true,
                    assistantID: currentAssistant.id,
                    messageID: assistantMsgID
                )
                self.protocolNotices[currentAssistant.id] = msg
                if let idx = self.assistants.firstIndex(where: { $0.id == currentAssistant.id }) {
                    self.assistants[idx].quotaSnapshot = AccountQuotaSnapshot(
                        isLoggedIn: false,
                        summaryText: "未登录",
                        statusNote: msg
                    )
                    self.persist()
                }
                self.persistProtocolHistory(for: currentAssistant.id)

            case .fallbackWebView(let msg):
                self.updateProtocolAssistantMessage(
                    msg,
                    isError: true,
                    assistantID: currentAssistant.id,
                    messageID: assistantMsgID
                )
                self.protocolNotices[currentAssistant.id] = msg
                self.persistProtocolHistory(for: currentAssistant.id)
            }
        }
    }

    private func updateProtocolAssistantMessage(
        _ content: String,
        isError: Bool,
        assistantID: UUID,
        messageID: UUID
    ) {
        guard var list = protocolMessages[assistantID],
              let idx = list.firstIndex(where: { $0.id == messageID }) else { return }
        list[idx].content = content
        list[idx].isError = isError
        protocolMessages[assistantID] = list
    }

    private func loadProtocolHistoryIfNeeded(for assistantID: UUID) {
        guard protocolMessages[assistantID] == nil else { return }
        let file = "account_chat_\(assistantID.uuidString).json"
        if let loaded = JSONFileStore.shared.load([ChatMessage].self, from: file) {
            protocolMessages[assistantID] = loaded
        } else {
            protocolMessages[assistantID] = []
        }
    }

    private func persistProtocolHistory(for assistantID: UUID) {
        guard let list = protocolMessages[assistantID] else { return }
        let file = "account_chat_\(assistantID.uuidString).json"
        JSONFileStore.shared.save(Array(list.suffix(120)), to: file)
    }

    func showToast(_ message: String) {
        toastMessage = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            if self.toastMessage == message {
                self.toastMessage = nil
            }
        }
    }

    private func persist() {
        JSONFileStore.shared.save(assistants, to: Self.filename)
    }
}
