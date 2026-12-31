import Foundation

final class JSONFileStore: @unchecked Sendable {
    static let shared = JSONFileStore()

    private let fileManager = FileManager.default
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    private init() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    var rootDirectoryURL: URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("AgentHub", isDirectory: true)
        ensureDirectoryExists(dir)
        return dir
    }

    var sessionsDirectoryURL: URL {
        let dir = rootDirectoryURL.appendingPathComponent("Sessions", isDirectory: true)
        ensureDirectoryExists(dir)
        return dir
    }

    private func ensureDirectoryExists(_ url: URL) {
        if !fileManager.fileExists(atPath: url.path) {
            try? fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    // MARK: - Generic Codable Read / Write

    func save<T: Encodable>(_ value: T, to filename: String) {
        let url = rootDirectoryURL.appendingPathComponent(filename)
        do {
            let data = try encoder.encode(value)
            try data.write(to: url, options: [.atomic])
        } catch {
            print("[JSONFileStore] Failed saving \(filename): \(error.localizedDescription)")
        }
    }

    func load<T: Decodable>(_ type: T.Type, from filename: String) -> T? {
        let url = rootDirectoryURL.appendingPathComponent(filename)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        do {
            let data = try Data(contentsOf: url)
            return try decoder.decode(type, from: data)
        } catch {
            print("[JSONFileStore] Failed loading \(filename): \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Chat Sessions

    func saveSession(_ session: ChatSession) {
        let url = sessionsDirectoryURL.appendingPathComponent("\(session.id.uuidString).json")
        do {
            let data = try encoder.encode(session)
            try data.write(to: url, options: [.atomic])
        } catch {
            print("[JSONFileStore] Failed saving session \(session.id): \(error.localizedDescription)")
        }
    }

    func loadSession(id: UUID) -> ChatSession? {
        let url = sessionsDirectoryURL.appendingPathComponent("\(id.uuidString).json")
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        do {
            let data = try Data(contentsOf: url)
            return try decoder.decode(ChatSession.self, from: data)
        } catch {
            print("[JSONFileStore] Failed loading session \(id): \(error.localizedDescription)")
            return nil
        }
    }

    func deleteSession(id: UUID) {
        let url = sessionsDirectoryURL.appendingPathComponent("\(id.uuidString).json")
        try? fileManager.removeItem(at: url)
    }

    func saveSessionSummaries(_ summaries: [ChatSessionSummary]) {
        save(summaries, to: "sessions_index.json")
    }

    func loadSessionSummaries() -> [ChatSessionSummary] {
        load([ChatSessionSummary].self, from: "sessions_index.json") ?? []
    }

    // MARK: - Backup Encoding / Decoding

    func encodeBackup(_ backup: AppConfigBackup) throws -> Data {
        try encoder.encode(backup)
    }

    func decodeBackup(from data: Data) throws -> AppConfigBackup {
        try decoder.decode(AppConfigBackup.self, from: data)
    }
}
