import Foundation
import SwiftUI

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published var statusMessage: String?
    @Published var errorMessage: String?

    func makeBackupDocument(
        assistants: [AIAssistant],
        profiles: [APIProfile],
        templates: [PromptTemplate],
        includeAPIKeys: Bool
    ) -> JSONBackupDocument? {
        var keyMap: [String: String]? = nil
        if includeAPIKeys {
            var dict: [String: String] = [:]
            for profile in profiles {
                if let key = KeychainStore.shared.loadAPIKey(for: profile.id), !key.isEmpty {
                    dict[profile.id.uuidString] = key
                }
            }
            keyMap = dict
        }

        let backup = AppConfigBackup(
            includesAPIKeys: includeAPIKeys,
            assistants: assistants,
            apiProfiles: profiles,
            promptTemplates: templates,
            apiKeys: keyMap
        )

        do {
            let data = try JSONFileStore.shared.encodeBackup(backup)
            return JSONBackupDocument(data: data)
        } catch {
            errorMessage = "生成导出配置失败：\(error.localizedDescription)"
            return nil
        }
    }

    func importBackup(
        from url: URL,
        hubVM: AssistantHubViewModel,
        chatVM: NativeChatViewModel,
        compareVM: CompareViewModel
    ) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let data = try Data(contentsOf: url)
            let backup = try JSONFileStore.shared.decodeBackup(from: data)

            if !backup.assistants.isEmpty {
                hubVM.replaceAssistants(backup.assistants)
            }
            if !backup.apiProfiles.isEmpty {
                chatVM.replaceProfiles(backup.apiProfiles, importedKeys: backup.apiKeys)
            }
            if !backup.promptTemplates.isEmpty {
                compareVM.replaceTemplates(backup.promptTemplates)
            }
            compareVM.ensureValidTargets(assistants: hubVM.assistants, profiles: chatVM.profiles)

            let keyNote = (backup.apiKeys?.isEmpty == false) ? "（含 API 密钥）" : "（不含 API 密钥）"
            statusMessage = "已成功导入 \(backup.assistants.count) 个助手、\(backup.apiProfiles.count) 个 API 预设\(keyNote)。"
            HapticFeedback.success()
        } catch {
            errorMessage = "导入配置失败：\(error.localizedDescription)"
        }
    }
}
