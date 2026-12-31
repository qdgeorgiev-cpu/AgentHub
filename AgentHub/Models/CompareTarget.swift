import Foundation

enum CompareTarget: Identifiable, Codable, Hashable, Sendable {
    case web(UUID)
    case api(UUID)

    var id: String {
        switch self {
        case .web(let uuid):
            return "web:\(uuid.uuidString)"
        case .api(let uuid):
            return "api:\(uuid.uuidString)"
        }
    }

    var isWeb: Bool {
        if case .web = self { return true }
        return false
    }

    var targetUUID: UUID {
        switch self {
        case .web(let uuid), .api(let uuid):
            return uuid
        }
    }
}

enum ComparePortraitLayout: String, CaseIterable, Identifiable, Sendable {
    case split
    case cards

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .split:
            return "上下分屏"
        case .cards:
            return "横向卡片"
        }
    }
}
