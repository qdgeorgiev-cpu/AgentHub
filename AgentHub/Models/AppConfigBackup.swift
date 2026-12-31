import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct AppConfigBackup: Codable, Sendable {
    var schemaVersion: Int
    var exportedAt: Date
    var includesAPIKeys: Bool
    var assistants: [AIAssistant]
    var apiProfiles: [APIProfile]
    var promptTemplates: [PromptTemplate]
    var apiKeys: [String: String]?

    init(
        schemaVersion: Int = 1,
        exportedAt: Date = Date(),
        includesAPIKeys: Bool = false,
        assistants: [AIAssistant],
        apiProfiles: [APIProfile],
        promptTemplates: [PromptTemplate],
        apiKeys: [String: String]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.includesAPIKeys = includesAPIKeys
        self.assistants = assistants
        self.apiProfiles = apiProfiles
        self.promptTemplates = promptTemplates
        self.apiKeys = includesAPIKeys ? apiKeys : nil
    }
}

struct JSONBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
