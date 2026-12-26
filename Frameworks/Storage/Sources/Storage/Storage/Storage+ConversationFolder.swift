import Foundation
import os

/// Lightweight local JSON store for conversation folders and memberships,
/// keeping the fork's folder organization independent of the removed WCDB layer.
public enum ConversationFolderStore {
    private struct Snapshot: Codable {
        var folders: [ConversationFolder] = []
        var memberships: [Conversation.ID: ConversationFolder.ID] = [:]
    }

    private static let lock = OSAllocatedUnfairLock<URL?>(initialState: nil)
    private static let ioLock = OSAllocatedUnfairLock()

    /// Overrides the backing file URL (used by unit tests).
    public static func configure(url: URL?) {
        lock.withLock { $0 = url }
    }

    private static var fileURL: URL {
        if let custom = lock.withLock({ $0 }) {
            return custom
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("FlowDown", isDirectory: true)
            .appendingPathComponent("ConversationFolders.json")
    }

    private static func load() -> Snapshot {
        let url = fileURL
        guard let data = try? Data(contentsOf: url) else { return Snapshot() }
        return (try? JSONDecoder().decode(Snapshot.self, from: data)) ?? Snapshot()
    }

    private static func save(_ snapshot: Snapshot) {
        let url = fileURL
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: url, options: .atomic)
    }

    public static func listFolders() -> [ConversationFolder] {
        ioLock.withLock {
            load().folders.sorted { $0.creation < $1.creation }
        }
    }

    public static func memberships() -> [Conversation.ID: ConversationFolder.ID] {
        ioLock.withLock {
            load().memberships
        }
    }

    @discardableResult
    public static func makeFolder(title: String) -> ConversationFolder {
        ioLock.withLock {
            var snapshot = load()
            let folder = ConversationFolder(title: title)
            snapshot.folders.append(folder)
            save(snapshot)
            return folder
        }
    }

    public static func updateFolder(identifier: ConversationFolder.ID, title: String) {
        guard !identifier.isEmpty else { return }
        ioLock.withLock {
            let snapshot = load()
            guard let index = snapshot.folders.firstIndex(where: { $0.objectId == identifier }) else { return }
            snapshot.folders[index].title = title
            save(snapshot)
        }
    }

    public static func assign(_ identifiers: [Conversation.ID], toFolder folderId: ConversationFolder.ID?) {
        guard !identifiers.isEmpty else { return }
        ioLock.withLock {
            var snapshot = load()
            for identifier in identifiers {
                snapshot.memberships[identifier] = folderId
            }
            save(snapshot)
        }
    }

    public static func removeFolder(identifier: ConversationFolder.ID) {
        ioLock.withLock {
            var snapshot = load()
            snapshot.folders.removeAll { $0.objectId == identifier }
            snapshot.memberships = snapshot.memberships.filter { $0.value != identifier }
            save(snapshot)
        }
    }

    public static func reset() {
        ioLock.withLock {
            save(Snapshot())
        }
    }
}
