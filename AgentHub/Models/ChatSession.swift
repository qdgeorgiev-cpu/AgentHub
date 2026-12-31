import Foundation

enum MessageRole: String, Codable, Hashable, Sendable {
    case system
    case user
    case assistant
}

struct ImageAttachment: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var filename: String
    var mimeType: String

    init(id: UUID = UUID(), filename: String, mimeType: String = "image/jpeg") {
        self.id = id
        self.filename = filename
        self.mimeType = mimeType
    }
}

struct ChatMessage: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var role: MessageRole
    var content: String
    var attachments: [ImageAttachment]
    var createdAt: Date
    var isError: Bool

    init(
        id: UUID = UUID(),
        role: MessageRole,
        content: String,
        attachments: [ImageAttachment] = [],
        createdAt: Date = Date(),
        isError: Bool = false
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.attachments = attachments
        self.createdAt = createdAt
        self.isError = isError
    }
}

struct ChatSession: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var title: String
    var profileID: UUID?
    var customSystemPrompt: String?
    var customTemperature: Double?
    var customMaxContextRounds: Int?
    var messages: [ChatMessage]
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        title: String = "新对话",
        profileID: UUID? = nil,
        customSystemPrompt: String? = nil,
        customTemperature: Double? = nil,
        customMaxContextRounds: Int? = nil,
        messages: [ChatMessage] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.profileID = profileID
        self.customSystemPrompt = customSystemPrompt
        self.customTemperature = customTemperature
        self.customMaxContextRounds = customMaxContextRounds
        self.messages = messages
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    var summary: ChatSessionSummary {
        let preview = messages.last(where: { !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })?.content ?? "暂无消息"
        return ChatSessionSummary(
            id: id,
            title: title,
            profileID: profileID,
            updatedAt: updatedAt,
            previewText: String(preview.prefix(80)),
            messageCount: messages.count
        )
    }
}

struct ChatSessionSummary: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var title: String
    var profileID: UUID?
    var updatedAt: Date
    var previewText: String
    var messageCount: Int
}
