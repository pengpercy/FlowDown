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
    @MainActor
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
        controller.presentOnTop(alert, animated: true)
    }

    /// Submenu for moving one or more conversations into a folder, removing them from their folder, or creating a new folder.
    @MainActor
    func moveToFolderMenu(
        for identifiers: [Conversation.ID],
        in controller: UIViewController,
    ) -> UIMenu {
        let element = UIDeferredMenuElement.uncached { completion in
            let currentFolders = ConversationManager.shared.folders.value
            let memberships = ConversationManager.shared.folderMemberships.value
            let currentFolderId: ConversationFolder.ID? = identifiers.count == 1 ? memberships[identifiers[0]] : nil
            let isAnyFiled = identifiers.contains { memberships[$0] != nil }

            var groups: [UIMenuElement] = []

            if !currentFolders.isEmpty {
                let folderActions = currentFolders.map { folder in
                    UIAction(
                        title: folder.title,
                        image: UIImage(systemName: folder.id == currentFolderId ? "folder.fill" : "folder"),
                        state: folder.id == currentFolderId ? .on : .off,
                    ) { _ in
                        ConversationManager.shared.moveConversations(identifiers, toFolder: folder.id)
                    }
                }
                groups.append(UIMenu(title: "", options: [.displayInline], children: folderActions))
            }

            if isAnyFiled {
                groups.append(UIMenu(title: "", options: [.displayInline], children: [
                    UIAction(
                        title: String(localized: "Remove from Folder"),
                        image: UIImage(systemName: "folder.badge.minus"),
                    ) { _ in
                        ConversationManager.shared.moveConversations(identifiers, toFolder: nil)
                    },
                ]))
            }

            groups.append(UIMenu(title: "", options: [.displayInline], children: [
                UIAction(
                    title: String(localized: "New Folder..."),
                    image: UIImage(systemName: "folder.badge.plus"),
                ) { _ in
                    ConversationManager.shared.presentNewFolderAlert(from: controller, moving: identifiers)
                },
            ]))

            completion(groups)
        }
        return UIMenu(
            title: String(localized: "Move to Folder"),
            image: UIImage(systemName: "folder"),
            children: [element],
        )
    }

    /// Context menu for a folder row in the sidebar.
    @MainActor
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
                    controller.presentOnTop(alert, animated: true)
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
                    controller.presentOnTop(alert, animated: true)
                },
            ]),
        ])
    }
}
