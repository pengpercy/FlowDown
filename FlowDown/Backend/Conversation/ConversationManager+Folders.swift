import AlertController
import Combine
import Foundation
import Storage
import UIKit

extension ConversationManager {
    func reloadFolders() {
        let allFolders = ConversationFolderStore.listFolders()
        let memberships = ConversationFolderStore.memberships()
        folders.send(allFolders)
        folderMemberships.send(memberships)
    }

    @discardableResult
    func createFolder(title: String = String(localized: "New Folder"), conversations identifiers: [Conversation.ID] = []) -> ConversationFolder {
        let folder = ConversationFolderStore.makeFolder(title: title)
        if !identifiers.isEmpty {
            ConversationFolderStore.assign(identifiers, toFolder: folder.id)
        }
        reloadFolders()
        return folder
    }

    func moveConversations(_ identifiers: [Conversation.ID], toFolder folderId: ConversationFolder.ID?) {
        ConversationFolderStore.assign(identifiers, toFolder: folderId)
        reloadFolders()
    }

    func renameFolder(identifier: ConversationFolder.ID, title: String) {
        ConversationFolderStore.updateFolder(identifier: identifier, title: title)
        reloadFolders()
    }

    func deleteFolder(identifier: ConversationFolder.ID) {
        ConversationFolderStore.removeFolder(identifier: identifier)
        reloadFolders()
    }

    /// Asks for a folder name, creates the folder and files the given conversations into it.
    func presentNewFolderAlert(
        from controller: UIViewController,
        moving identifiers: [Conversation.ID] = [],
    ) {
        let alert = AlertInputViewController(
            title: "New Folder",
            message: identifiers.isEmpty
                ? "Create an empty folder for conversations."
                : "Create a folder for this conversation.",
            placeholder: "Folder Name",
            text: "",
        ) { text in
            let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
            ConversationManager.shared.createFolder(
                title: title.isEmpty ? String(localized: "New Folder") : title,
                conversations: identifiers,
            )
        }
        controller.present(alert, animated: true)
    }

    func contextMenu(forFolder identifier: ConversationFolder.ID, in controller: UIViewController) -> UIMenu? {
        guard let folder = folders.value.first(where: { $0.id == identifier }) else { return nil }
        let members = folderMemberships.value
            .filter { $0.value == folder.id }
            .map(\.key)

        return UIMenu(children: [
            UIMenu(options: [.displayInline], children: [
                UIAction(
                    title: String(localized: "New Chat in Folder"),
                    image: UIImage(systemName: "square.and.pencil"),
                ) { _ in
                    let conv = ConversationManager.shared.createNewConversation()
                    ConversationManager.shared.moveConversations([conv.id], toFolder: folder.id)
                    ChatSelection.shared.select(conv.id, options: [.collapseSidebar, .focusEditor])
                },
                UIAction(
                    title: String(localized: "Rename Folder"),
                    image: UIImage(systemName: "pencil"),
                ) { _ in
                    let alert = AlertInputViewController(
                        title: "Rename Folder",
                        message: "Set a new name for the folder.",
                        placeholder: "Folder Name",
                        text: folder.title,
                    ) { text in
                        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !title.isEmpty, title != folder.title else { return }
                        ConversationManager.shared.renameFolder(identifier: folder.id, title: title)
                    }
                    controller.present(alert, animated: true)
                },
            ]),
            UIMenu(options: [.displayInline], children: [
                UIAction(
                    title: String(localized: "Delete Folder"),
                    image: UIImage(systemName: "trash"),
                    attributes: .destructive,
                ) { _ in
                    guard !members.isEmpty else {
                        ConversationManager.shared.deleteFolder(identifier: folder.id)
                        return
                    }
                    let alert = AlertViewController(
                        title: "Delete Folder",
                        message: "Keep the conversations in this folder as unfiled chats, or delete them together with the folder.",
                    ) { context in
                        context.allowSimpleDispose()
                        context.addAction(title: "Cancel") {
                            context.dispose()
                        }
                        context.addAction(title: "Delete All") {
                            context.dispose {
                                for member in members {
                                    ConversationManager.shared.deleteConversation(identifier: member)
                                }
                                ConversationManager.shared.deleteFolder(identifier: folder.id)
                            }
                        }
                        context.addAction(title: "Keep Conversations", attribute: .accent) {
                            context.dispose {
                                ConversationManager.shared.deleteFolder(identifier: folder.id)
                            }
                        }
                    }
                    controller.present(alert, animated: true)
                },
            ]),
        ])
    }
}
