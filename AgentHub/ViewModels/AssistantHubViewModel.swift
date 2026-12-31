import Foundation
import SwiftUI
import UIKit

@MainActor
final class AssistantHubViewModel: ObservableObject {
    private static let filename = "assistants.json"
    private static let v12PresetMigrationKey = "agenthub.presets.v1_2_migrated"

    @Published var assistants: [AIAssistant] = []
    @Published var selectedAssistantID: UUID?
    @Published var toastMessage: String?

    let webViewPool: WebViewPool

    init(webViewPool: WebViewPool) {
        self.webViewPool = webViewPool
        loadAssistants()
    }

    var selectedAssistant: AIAssistant? {
        guard let id = selectedAssistantID else { return assistants.first }
        return assistants.first(where: { $0.id == id }) ?? assistants.first
    }

    func loadAssistants() {
        if let saved = JSONFileStore.shared.load([AIAssistant].self, from: Self.filename), !saved.isEmpty {
            assistants = saved
            migrateNewPresetsIfNeeded()
        } else {
            assistants = AIAssistant.defaultPresets
            UserDefaults.standard.set(true, forKey: Self.v12PresetMigrationKey)
            persist()
        }
        if let first = assistants.first {
            selectedAssistantID = first.id
            if first.mode == .web && !first.needsSetup {
                webViewPool.activateHubAssistant(first)
            }
        }
    }

    private func migrateNewPresetsIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: Self.v12PresetMigrationKey) else { return }
        var changed = false
        for preset in [AIAssistant.geminiAgentPreset, AIAssistant.heyMomoPreset] {
            let exists = assistants.contains {
                $0.id == preset.id || $0.name.caseInsensitiveCompare(preset.name) == .orderedSame
            }
            if !exists {
                assistants.append(preset)
                changed = true
            }
        }
        UserDefaults.standard.set(true, forKey: Self.v12PresetMigrationKey)
        if changed {
            persist()
        }
    }

    func selectAssistant(_ assistant: AIAssistant) {
        selectedAssistantID = assistant.id
        if assistant.mode == .web && !assistant.needsSetup {
            webViewPool.activateHubAssistant(assistant)
        }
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
            if selectedAssistantID == updated.id && updated.mode == .web && !updated.needsSetup {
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
        webViewPool.loadURL(url, for: assistant, scope: .hub)
    }

    func deleteAssistant(id: UUID) {
        webViewPool.removeAllInstances(for: id)
        assistants.removeAll { $0.id == id }
        if selectedAssistantID == id {
            selectedAssistantID = assistants.first?.id
            if let next = selectedAssistant {
                webViewPool.activateHubAssistant(next)
            }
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
            showToast("已关闭「\(name)」的后台多开进程")
        }
    }

    @discardableResult
    func duplicateAssistant(_ assistant: AIAssistant) -> AIAssistant {
        let existingCount = assistants.filter { $0.name.hasPrefix(assistant.name) }.count
        var clone = assistant
        clone.id = UUID()
        clone.name = "\(assistant.name) \(existingCount + 1)"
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
        showToast("已多开「\(clone.name)」")
        return clone
    }

    func clearCache(for assistant: AIAssistant) async {
        await WebViewConfigFactory.clearWebsiteData(for: assistant)
        webViewPool.removeAllInstances(for: assistant.id)
        if selectedAssistantID == assistant.id && assistant.mode == .web && !assistant.needsSetup {
            webViewPool.activateHubAssistant(assistant)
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

    func showToast(_ message: String) {
        toastMessage = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if self.toastMessage == message {
                self.toastMessage = nil
            }
        }
    }

    private func persist() {
        JSONFileStore.shared.save(assistants, to: Self.filename)
    }
}
