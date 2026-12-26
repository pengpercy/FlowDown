import Foundation
@testable import Storage
import Testing

@Suite(.serialized)
struct ConversationFolderStorageTests {
    private func withTempStore(_ body: () throws -> Void) rethrows {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationFolderTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("folders.json")
        ConversationFolderStore.configure(url: url)
        defer {
            ConversationFolderStore.configure(url: nil)
            try? FileManager.default.removeItem(at: dir)
        }
        try body()
    }

    @Test
    func folderLifecycle_createsRenamesAssignsAndDeletesWithoutDeletingConversations() {
        withTempStore {
            let folder = ConversationFolderStore.makeFolder(title: "Work")
            #expect(ConversationFolderStore.listFolders().map(\.objectId) == [folder.objectId])
            #expect(ConversationFolderStore.listFolders().first?.title == "Work")

            ConversationFolderStore.updateFolder(identifier: folder.objectId, title: "Projects")
            #expect(ConversationFolderStore.listFolders().first?.title == "Projects")

            ConversationFolderStore.assign(["conv-1", "conv-2"], toFolder: folder.objectId)
            #expect(ConversationFolderStore.memberships()["conv-1"] == folder.objectId)
            #expect(ConversationFolderStore.memberships()["conv-2"] == folder.objectId)

            ConversationFolderStore.assign(["conv-1"], toFolder: nil)
            #expect(ConversationFolderStore.memberships()["conv-1"] == nil)
            #expect(ConversationFolderStore.memberships()["conv-2"] == folder.objectId)

            ConversationFolderStore.removeFolder(identifier: folder.objectId)
            #expect(ConversationFolderStore.listFolders().isEmpty)
            #expect(ConversationFolderStore.memberships().isEmpty)
        }
    }
}
