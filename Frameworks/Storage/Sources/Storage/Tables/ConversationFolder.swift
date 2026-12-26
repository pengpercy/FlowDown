import Foundation

public final class ConversationFolder: Identifiable, Codable, Equatable, Hashable, TableNamed, @unchecked Sendable {
    public static let tableName = "ConversationFolder"

    public var id: String { objectId }
    public package(set) var objectId = UUID().uuidString
    public package(set) var title = ""
    public package(set) var creation = Date.now

    public init(objectId: String = UUID().uuidString, title: String, creation: Date = .now) {
        self.objectId = objectId
        self.title = title
        self.creation = creation
    }

    public static func == (lhs: ConversationFolder, rhs: ConversationFolder) -> Bool {
        lhs.objectId == rhs.objectId && lhs.title == rhs.title && lhs.creation == rhs.creation
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combineAll(objectId, title, creation)
    }
}

public struct ConversationFolderMembership: Codable, Equatable, Sendable {
    public var conversationId: String
    public var folderId: String

    public init(conversationId: String, folderId: String) {
        self.conversationId = conversationId
        self.folderId = folderId
    }
}
