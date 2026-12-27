import Combine
import Foundation
import SnapKit
import Storage
import UIKit

private final class GroundedTableView: UITableView {
    @objc var allowsHeaderViewsToFloat: Bool { false }
    @objc var allowsFooterViewsToFloat: Bool { false }
}

class ConversationSelectionView: UIView, UITableViewDelegate, UITableViewDragDelegate, UITableViewDropDelegate {
    /// When true (production default), an empty conversation list automatically creates an initial conversation, and the first
    /// one is opened when none is selected.
    @MainActor static var autoCreatesInitialConversationWhenEmpty = true
    static let recentPageSize = 10

    enum SectionIdentifier: Hashable {
        case favorite
        /// Header-only section carrying the "Folders" title and "+" button.
        case folders
        case folder(ConversationFolder.ID)
        case recent
    }

    enum DataIdentifier: Hashable {
        case conversation(Conversation.ID)
        case folder(ConversationFolder.ID)
        case folderPlaceholder(ConversationFolder.ID)
        case showMore
    }

    let tableView: UITableView
    let dataSource: UITableViewDiffableDataSource<SectionIdentifier, DataIdentifier>
    /// Shown while the 6.0 launch prepares the data area and lists conversation files.
    let loadingIndicator = UIActivityIndicatorView(style: .medium).with {
        $0.hidesWhenStopped = true
        $0.isUserInteractionEnabled = false
    }
    var cancellables: Set<AnyCancellable> = []

    private(set) lazy var menuHost: MenuHost = MenuHost.makeConversationHost(
        viewControllerProvider: { [weak self] in self?.parentViewController },
        place: MenuPlace(screen: .sidebarRow),
        anchorViewProvider: { [weak self] in self?.tableView },
    )

    /// Last selection scrolled to, so list refreshes do not yank the user's scroll position.
    private var lastRevealedSelection: Conversation.ID?
    private var waitingForListing = false
    private var waitingForTransition = false
    /// What waits until the held row is let go: the whole list, or only the rows whose generating state changed.
    private var hasPendingRefresh = false
    private var pendingExecutingReconfigureIDs: Set<Conversation.ID> = []
    private var isWaitingForHeldRow = false
    /// The conversation that was open when a row was swiped open.
    private var selectionAtSwipe: Conversation.ID?
    private var lastExecutingSessionIDs: Set<Conversation.ID> = []
    /// Number of full snapshot rebuilds (`updateDataSource`), exposed for incremental-update tests.
    private(set) var fullRebuildCount = 0
    /// Optional test hook invoked when the diffable data source configures a cell for an identifier.
    var onCellConfigured: ((Conversation.ID) -> Void)?
    /// True while a listing or data-area transition runs and the rows shown before it are kept as they are.
    private(set) var isHoldingRows = false
    /// The conversations behind the rows last applied.
    private(set) var listedConversations: [Conversation.ID: Conversation] = [:]
    /// What each listed row last showed: only a row that shows something else is configured again.
    private var shownRows: [Conversation.ID: RowContent] = [:]
    /// The rows configured again by the last update (tests).
    private(set) var lastReconfiguredIDs: [Conversation.ID] = []

    /// Recent conversations currently shown. Grows with "Show More", and to reach a selected conversation.
    var recentLimit = ConversationSelectionView.recentPageSize

    struct RowContent: Equatable {
        let title: String
        let icon: Data
        let status: SidebarConversationRowStatus?
        let nested: Bool

        @MainActor
        init(_ conversation: Conversation, nested: Bool) {
            title = conversation.title
            icon = conversation.icon
            status = SidebarConversationRowStatus.current(for: conversation.id)
            self.nested = nested
        }
    }

    static func changedExecutingIdentifiers(
        previous: Set<Conversation.ID>,
        current: Set<Conversation.ID>,
    ) -> Set<Conversation.ID> {
        previous.symmetricDifference(current)
    }

    enum ListRefresh: Equatable {
        case holdRows
        case showLoading
        case apply
    }

    static func listRefresh(isBusy: Bool, displayedCount: Int) -> ListRefresh {
        guard isBusy else { return .apply }
        return displayedCount > 0 ? .holdRows : .showLoading
    }

    private static let expandedFolderIdsDefaultsKey = "ConversationSelectionView.expandedFolderIds"

    var expandedFolderIds: Set<ConversationFolder.ID> = {
        let saved = UserDefaults.standard.stringArray(forKey: expandedFolderIdsDefaultsKey) ?? []
        return Set(saved)
    }() {
        didSet {
            UserDefaults.standard.set(Array(expandedFolderIds), forKey: Self.expandedFolderIdsDefaultsKey)
        }
    }

    init() {
        tableView = GroundedTableView(frame: .zero, style: .plain).with {
            $0.register(Cell.self, forCellReuseIdentifier: "Cell")
            $0.separatorStyle = .none
            $0.selectionFollowsFocus = true
            $0.dragInteractionEnabled = true
            $0.tintColor = .accent
            $0.backgroundColor = .clear
            $0.showsVerticalScrollIndicator = false
            $0.sectionHeaderTopPadding = 0
            $0.sectionHeaderHeight = UITableView.automaticDimension
        }
        weak var owner: ConversationSelectionView?
        dataSource = .init(tableView: tableView) { tv, indexPath, itemIdentifier in
            let cell = tv.dequeueReusableCell(withIdentifier: "Cell", for: indexPath) as! Cell
            let manager = ConversationManager.shared
            switch itemIdentifier {
            case let .conversation(id):
                let conversation = manager.conversation(identifier: id) ?? owner?.listedConversations[id]
                let isFiled = manager.folderMemberships.value[id] != nil
                cell.use(conversation, nested: isFiled)
                if let conversation { owner?.shownRows[id] = RowContent(conversation, nested: isFiled) }
                cell.accessibilityActionsProvider = { [weak cell] in
                    guard let owner, let convID = cell?.conversationIdentifier else { return [] }
                    return owner.accessibilityCustomActions(for: convID)
                }
                owner?.onCellConfigured?(id)
            case let .folder(folderId):
                let count = manager.folderMemberships.value.values.filter { $0 == folderId }.count
                let expanded = owner?.expandedFolderIds.contains(folderId) ?? false
                cell.use(
                    folder: manager.folders.value.first { $0.id == folderId },
                    expanded: expanded,
                    count: count,
                )
            case let .folderPlaceholder(folderId):
                cell.usePlaceholder(folder: folderId)
            case .showMore:
                cell.useShowMore()
            }
            return cell
        }.with { $0.defaultRowAnimation = .fade }

        super.init(frame: .zero)
        owner = self
        tableView.delegate = self
        tableView.dragDelegate = self
        tableView.dropDelegate = self
        menuHost.rowTable = tableView
        addSubview(tableView)
        addSubview(loadingIndicator)
        tableView.snp.makeConstraints { $0.edges.equalToSuperview() }
        loadingIndicator.snp.makeConstraints { $0.center.equalToSuperview() }
        updateDataSource()
        #if DEBUG
            SidebarRowStatusPreview.seedIfNeeded()
        #endif

        Publishers.CombineLatest4(
            ConversationManager.shared.conversations,
            ConversationManager.shared.folders,
            ConversationManager.shared.folderMemberships,
            ChatSelection.shared.selection,
        )
        .debounce(for: .milliseconds(16), scheduler: DispatchQueue.main)
        .ensureMainThread()
        .sink { [weak self] _ in self?.reconcileSelection(ChatSelection.shared.latestSelection.identifier) }
        .store(in: &cancellables)

        ConversationDownloadFailures.shared.install()
        ConversationDownloadFailures.shared.changed
            .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.reconcileSelection(ChatSelection.shared.latestSelection.identifier) }
            .store(in: &cancellables)

        lastExecutingSessionIDs = ConversationSessionManager.shared.executingSessionsPublisher.value
        ConversationSessionManager.shared.executingSessionsPublisher
            .removeDuplicates()
            .ensureMainThread()
            .sink { [weak self] _ in
                self?.reconcileExecutingSessions(ConversationSessionManager.shared.executingSessionsPublisher.value)
            }
            .store(in: &cancellables)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private func reconcileExecutingSessions(_ executingIDs: Set<Conversation.ID>) {
        let changed = Self.changedExecutingIdentifiers(previous: lastExecutingSessionIDs, current: executingIDs)
        lastExecutingSessionIDs = executingIDs
        guard !changed.isEmpty else { return }
        if menuHost.isHoldingRow {
            pendingExecutingReconfigureIDs.formUnion(changed)
            catchUpAfterHeldRow()
            return
        }
        reconfigureExecutingRows(changed)
    }

    private func catchUpAfterHeldRow() {
        guard !isWaitingForHeldRow else { return }
        isWaitingForHeldRow = true
        menuHost.afterContextMenuCloses { [weak self] in
            guard let self else { return }
            isWaitingForHeldRow = false
            if hasPendingRefresh {
                reconcileSelection(ChatSelection.shared.latestSelection.identifier)
            } else {
                let pending = pendingExecutingReconfigureIDs
                pendingExecutingReconfigureIDs.removeAll()
                reconfigureExecutingRows(pending)
            }
        }
    }

    private func reconfigureExecutingRows(_ changedIDs: Set<Conversation.ID>) {
        guard !changedIDs.isEmpty else { return }
        var snapshot = dataSource.snapshot()
        let affected = changedIDs.compactMap { id -> DataIdentifier? in
            let item = DataIdentifier.conversation(id)
            return snapshot.indexOfItem(item) != nil ? item : nil
        }
        guard !affected.isEmpty else { return }
        snapshot.reconfigureItems(affected)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        menuHost.viewController = parentViewController
        if window == nil {
            menuHost.closeSwipe()
            menuHost.rowWasLetGo()
        }
    }

    func accessibilityCustomActions(for id: Conversation.ID) -> [UIAccessibilityCustomAction] {
        guard let conv = ConversationManager.shared.conversation(identifier: id) else { return [] }
        let ref = MenuConversationRef.from(conversation: conv)
        return menuHost.accessibilityCustomActions(
            for: .conversation(ref),
            facts: MenuFacts.forConversation(conv),
        )
    }

    // MARK: - Folders

    func toggleFolder(_ identifier: ConversationFolder.ID) {
        if expandedFolderIds.contains(identifier) {
            expandedFolderIds.remove(identifier)
        } else {
            expandedFolderIds.insert(identifier)
        }
        updateDataSource()
        selectOpenConversation(ChatSelection.shared.latestSelection.identifier)
    }

    func expandFolder(_ identifier: ConversationFolder.ID) {
        guard !expandedFolderIds.contains(identifier) else { return }
        expandedFolderIds.insert(identifier)
        updateDataSource()
    }

    // MARK: - Selection & Data Source

    private func reconcileSelection(_ identifier: Conversation.ID?) {
        // Reveal collapsed folder or paginated recent row when a new selection arrives.
        if let identifier,
           identifier != lastRevealedSelection,
           ConversationManager.shared.conversation(identifier: identifier) != nil
        {
            if let folderId = ConversationManager.shared.folderMemberships.value[identifier],
               !expandedFolderIds.contains(folderId)
            {
                expandedFolderIds.insert(folderId)
            } else {
                revealRecent(identifier)
            }
        }
        updateDataSource()
        selectOpenConversation(identifier)
    }

    private func revealRecent(_ identifier: Conversation.ID) {
        let memberships = ConversationManager.shared.folderMemberships.value
        let recent = ConversationManager.shared.conversations.value.values
            .filter { !$0.isFavorite && memberships[$0.id] == nil }
            .map(\.id)
        guard let index = recent.firstIndex(of: identifier), index >= recentLimit else { return }
        let pages = ((index + 1) + Self.recentPageSize - 1) / Self.recentPageSize
        recentLimit = pages * Self.recentPageSize
    }

    private func selectOpenConversation(_ identifier: Conversation.ID?) {
        guard !menuHost.isHoldingRow, !isHoldingRows else { return }
        Logger.ui.debugFile("ConversationSelectionView received global selection: \(identifier.map(SyncLog.id) ?? "nil")")
        let arrived = identifier.flatMap { ConversationManager.shared.files.arrivedConversationId(for: $0) }
        if let arrived { ChatSelection.shared.select(arrived) }
        restoreSingleSelection(arrived ?? identifier)
    }

    private func restoreSingleSelection(_ identifier: Conversation.ID?) {
        if let identifier, let indexPath = dataSource.indexPath(for: .conversation(identifier)) {
            let visible = tableView.indexPathsForVisibleRows?.contains(indexPath) ?? false
            let shouldReveal = !visible && identifier != lastRevealedSelection
            lastRevealedSelection = identifier
            selectOnly(indexPath, scrollPosition: shouldReveal ? .middle : .none)
            return
        }

        // If the open conversation sits inside a collapsed folder, keep selection empty
        // instead of highlighting an unrelated row.
        if let identifier,
           ConversationManager.shared.conversation(identifier: identifier) != nil,
           ConversationManager.shared.folderMemberships.value[identifier] != nil
        {
            (tableView.indexPathsForSelectedRows ?? []).forEach { tableView.deselectRow(at: $0, animated: false) }
            return
        }

        let displayed = displayedConversationIdentifiers()
        guard let first = displayed.first,
              let indexPath = dataSource.indexPath(for: .conversation(first))
        else { return }
        let visible = tableView.indexPathsForVisibleRows?.contains(indexPath) ?? false
        selectOnly(indexPath, scrollPosition: visible ? .none : .middle)
        if identifier != nil || Self.autoCreatesInitialConversationWhenEmpty,
           let replacement = Self.replacementSelection(
               for: identifier,
               displayed: displayed,
               isAvailable: { ConversationManager.shared.conversation(identifier: $0) != nil },
           )
        {
            ChatSelection.shared.select(replacement)
        }
    }

    private func selectOnly(_ indexPath: IndexPath, scrollPosition: UITableView.ScrollPosition) {
        let selected = tableView.indexPathsForSelectedRows ?? []
        guard selected != [indexPath] || scrollPosition != .none else { return }
        selected.forEach { tableView.deselectRow(at: $0, animated: false) }
        tableView.selectRow(at: indexPath, animated: false, scrollPosition: scrollPosition)
    }

    func displayedConversationIdentifiers() -> [Conversation.ID] {
        dataSource.snapshot().itemIdentifiers.compactMap {
            guard case let .conversation(id) = $0 else { return nil }
            return id
        }
    }

    func updateDataSource() {
        if menuHost.isHoldingRow {
            hasPendingRefresh = true
            catchUpAfterHeldRow()
            let liveIDs = Set(ConversationManager.shared.conversations.value.keys)
            let isMenuOpen = menuHost.isShowingContextMenu
            menuHost.dismissContextMenu(in: tableView) { openID in
                switch openID.kind {
                case "conversation":
                    return liveIDs.contains(openID.payload)
                        || !isMenuOpen && ConversationManager.shared.files.arrivedConversationId(for: openID.payload) != nil
                default:
                    return true
                }
            }
            if menuHost.openSwipeID != nil, selectionAtSwipe != ChatSelection.shared.latestSelection.identifier {
                menuHost.closeSwipe()
            }
            return
        }
        hasPendingRefresh = false
        pendingExecutingReconfigureIDs.removeAll()

        let isListing = ConversationManager.shared.isListingConversationFiles
        let isEmpty = ConversationManager.shared.conversations.value.isEmpty
        let isTransitioning = isEmpty ? DataAreaSwitchCoordinator.shared.mayFillList : DataAreaSwitchCoordinator.shared.isReplacingArea
        if isListing || isTransitioning {
            switch Self.listRefresh(isBusy: true, displayedCount: dataSource.snapshot().numberOfItems) {
            case .holdRows:
                isHoldingRows = true
                loadingIndicator.stopAnimating()
            default:
                isHoldingRows = false
                loadingIndicator.startAnimating()
            }
            if isListing, !waitingForListing {
                waitingForListing = true
                ConversationManager.shared.whenConversationFilesListed { [weak self] in
                    guard let self else { return }
                    waitingForListing = false
                    reconcileSelection(ChatSelection.shared.latestSelection.identifier)
                }
            }
            if isTransitioning, !waitingForTransition {
                waitingForTransition = true
                let refresh: @MainActor @Sendable () -> Void = { [weak self] in
                    guard let self else { return }
                    waitingForTransition = false
                    reconcileSelection(ChatSelection.shared.latestSelection.identifier)
                }
                if isEmpty {
                    DataAreaSwitchCoordinator.shared.whenListIsFilled(refresh)
                } else {
                    DataAreaSwitchCoordinator.shared.whenAreaReplaced(refresh)
                }
            }
            return
        }
        isHoldingRows = false
        loadingIndicator.stopAnimating()

        let list = ConversationManager.shared.conversations.value.values
        guard !list.isEmpty else {
            if Self.autoCreatesInitialConversationWhenEmpty {
                _ = ConversationManager.shared.initialConversation()
            } else if dataSource.snapshot().numberOfItems > 0 {
                shownRows.removeAll()
                dataSource.apply(NSDiffableDataSourceSnapshot(), animatingDifferences: false)
            }
            return
        }

        let orderedIDs = MenuCommands.sidebarOrderedIdentifiers(list)
        let byID = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
        listedConversations = byID

        let folders = ConversationManager.shared.folders.value
        let memberships = ConversationManager.shared.folderMemberships.value
        let validFolderIDs = Set(folders.map(\.id))

        var snapshot = NSDiffableDataSourceSnapshot<SectionIdentifier, DataIdentifier>()

        // 1. Favorite section (unfiled favorites stay on top; filed favorites live in their folder).
        let favorites = orderedIDs.filter { id in
            guard let conv = byID[id] else { return false }
            let folderId = memberships[id]
            return conv.isFavorite && (folderId == nil || !validFolderIDs.contains(folderId!))
        }
        if !favorites.isEmpty {
            snapshot.appendSections([.favorite])
            snapshot.appendItems(favorites.map(DataIdentifier.conversation), toSection: .favorite)
        }

        // 2. Folders header + each folder section.
        snapshot.appendSections([.folders])
        for folder in folders {
            let section = SectionIdentifier.folder(folder.id)
            snapshot.appendSections([section])
            snapshot.appendItems([.folder(folder.id)], toSection: section)
            if expandedFolderIds.contains(folder.id) {
                let members = orderedIDs.filter { memberships[$0] == folder.id }
                if members.isEmpty {
                    snapshot.appendItems([.folderPlaceholder(folder.id)], toSection: section)
                } else {
                    snapshot.appendItems(members.map(DataIdentifier.conversation), toSection: section)
                }
            }
        }

        // 3. Recent section (unfiled, non-favorite conversations, paginated).
        let recentAll = orderedIDs.filter { id in
            guard let conv = byID[id] else { return false }
            let folderId = memberships[id]
            return !conv.isFavorite && (folderId == nil || !validFolderIDs.contains(folderId!))
        }
        if !recentAll.isEmpty {
            snapshot.appendSections([.recent])
            let visibleRecent = Array(recentAll.prefix(recentLimit))
            snapshot.appendItems(visibleRecent.map(DataIdentifier.conversation), toSection: .recent)
            if recentAll.count > visibleRecent.count {
                snapshot.appendItems([.showMore], toSection: .recent)
            }
        }

        let rows = Dictionary(uniqueKeysWithValues: byID.map { id, conv in
            let isFiled = memberships[id].map(validFolderIDs.contains) ?? false
            return (id, RowContent(conv, nested: isFiled))
        })
        let shown = dataSource.snapshot()
        let visibleConvIDs = snapshot.itemIdentifiers.compactMap { item -> Conversation.ID? in
            if case let .conversation(id) = item { return id }
            return nil
        }
        let changedIDs = visibleConvIDs.filter { id in shownRows[id].map { $0 != rows[id] } ?? false }
        let folderItemsToReconfigure = snapshot.itemIdentifiers.filter {
            if case .folder = $0 { return shown.indexOfItem($0) != nil }
            return false
        }
        shownRows = rows

        let isMigrating = DataAreaMigrationCoordinator.shared.progress.value.isMigrating
        let toReconfigure = changedIDs.map(DataIdentifier.conversation) + folderItemsToReconfigure
        if !toReconfigure.isEmpty {
            snapshot.reconfigureItems(toReconfigure)
        }
        fullRebuildCount += 1
        dataSource.apply(snapshot, animatingDifferences: !isMigrating || menuHost.isSwipeDone)
    }

    static func replacementSelection(for selected: Conversation.ID?, displayed: [Conversation.ID], isAvailable: (Conversation.ID) -> Bool) -> Conversation.ID? {
        if let selected, isAvailable(selected) { return nil }
        guard let first = displayed.first, isAvailable(first) else { return nil }
        return first
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let items = displayedConversationIdentifiers()
        var resolved = false
        for press in presses {
            guard let key = press.key, key.modifierFlags.contains(.command), key.charactersIgnoringModifiers.count == 1,
                  let digit = Int(key.charactersIgnoringModifiers), items.indices.contains(digit - 1)
            else { continue }
            ChatSelection.shared.select(items[digit - 1])
            resolved = true
        }
        if !resolved { super.pressesBegan(presses, with: event) }
    }

    // MARK: - UITableViewDelegate (Selection, Context Menus & Swipes)

    func tableView(_: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return false }
        if case .folderPlaceholder = item { return false }
        return true
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        switch item {
        case let .conversation(id):
            Logger.ui.debugFile("ConversationSelectionView didSelectRowAt: \(SyncLog.id(id))")
            ChatSelection.shared.select(id, options: [.collapseSidebar])
        case let .folder(folderId):
            tableView.deselectRow(at: indexPath, animated: false)
            toggleFolder(folderId)
            selectOpenConversation(ChatSelection.shared.latestSelection.identifier)
        case .showMore:
            tableView.deselectRow(at: indexPath, animated: false)
            recentLimit += Self.recentPageSize
            updateDataSource()
            selectOpenConversation(ChatSelection.shared.latestSelection.identifier)
        case .folderPlaceholder:
            tableView.deselectRow(at: indexPath, animated: false)
        }
    }

    func tableView(
        _: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return nil }
        switch item {
        case let .conversation(id):
            guard let conv = ConversationManager.shared.conversation(identifier: id) else { return nil }
            var ref = MenuConversationRef.from(conversation: conv)
            ref.statusReason = SidebarConversationRowStatus.current(for: id)?.reason
            return menuHost.contextMenuConfiguration(
                for: .conversation(ref),
                id: .conversation(conv.id),
                facts: { MenuFacts.forConversation(conv) },
                augmentMenu: { [weak self] menu in
                    guard let controller = self?.parentViewController else { return menu }
                    let moveMenu = ConversationManager.shared.moveToFolderMenu(for: [conv.id], in: controller)
                    var children = menu.children
                    let folderGroup = UIMenu(title: "", options: [.displayInline], children: [moveMenu])
                    if children.count > 1 {
                        children.insert(folderGroup, at: children.count - 1)
                    } else {
                        children.append(folderGroup)
                    }
                    return UIMenu(title: menu.title, children: children)
                },
            )
        case let .folder(folderId):
            guard let controller = parentViewController else { return nil }
            return MenuHost.makeContextMenuConfiguration(
                identifier: MenuItemID(rawValue: "folder:\(folderId)"),
            ) {
                ConversationManager.shared.contextMenu(forFolder: folderId, in: controller)
            }
        case .folderPlaceholder, .showMore:
            return nil
        }
    }

    func tableView(
        _ tableView: UITableView,
        previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        targetedPreview(for: configuration, in: tableView)
    }

    func tableView(
        _ tableView: UITableView,
        previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        targetedPreview(for: configuration, in: tableView)
    }

    func tableView(
        _: UITableView,
        willDisplayContextMenu configuration: UIContextMenuConfiguration,
        animator _: (any UIContextMenuInteractionAnimating)?,
    ) {
        menuHost.contextMenuWillDisplay(identifier: MenuItemID(identifier: configuration.identifier))
    }

    func tableView(
        _: UITableView,
        willEndContextMenuInteraction _: UIContextMenuConfiguration,
        animator _: (any UIContextMenuInteractionAnimating)?,
    ) {
        menuHost.contextMenuWillEnd()
    }

    private func targetedPreview(
        for configuration: UIContextMenuConfiguration,
        in tableView: UITableView,
    ) -> UITargetedPreview? {
        MenuPreview.targetedPreview(
            for: configuration,
            in: tableView,
            cornerRadius: 10,
            backgroundColor: .secondarySystemBackground,
        ) { [weak self] itemID in
            guard let self else { return nil }
            switch itemID.kind {
            case "conversation":
                return dataSource.indexPath(for: .conversation(itemID.payload))
            case "folder":
                return dataSource.indexPath(for: .folder(itemID.payload))
            default:
                return nil
            }
        }
    }

    func tableView(_: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard case let .conversation(id)? = dataSource.itemIdentifier(for: indexPath) else { return nil }
        return menuHost.trailingSwipeActions { Self.swipedRow(id) }
    }

    func tableView(_: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard case let .conversation(id)? = dataSource.itemIdentifier(for: indexPath) else { return nil }
        return menuHost.leadingSwipeActions { Self.swipedRow(id) }
    }

    private static func swipedRow(_ id: Conversation.ID) -> (subject: MenuSubject, facts: MenuFacts)? {
        let manager = ConversationManager.shared
        guard let conv = manager.conversation(identifier: manager.files.arrivedConversationId(for: id) ?? id) else { return nil }
        return (.conversation(.from(conversation: conv)), .forConversation(conv))
    }

    func tableView(_: UITableView, willBeginEditingRowAt indexPath: IndexPath) {
        selectionAtSwipe = ChatSelection.shared.latestSelection.identifier
        guard case let .conversation(id)? = dataSource.itemIdentifier(for: indexPath) else { return }
        menuHost.swipeWillOpen(identifier: .conversation(id))
    }

    func tableView(_: UITableView, didEndEditingRowAt indexPath: IndexPath?) {
        let itemID: MenuItemID? = if let indexPath, case let .conversation(id)? = dataSource.itemIdentifier(for: indexPath) {
            .conversation(id)
        } else {
            nil
        }
        menuHost.rowWasLetGo(identifier: itemID)
        DispatchQueue.main.async { [weak self] in
            self?.selectOpenConversation(ChatSelection.shared.latestSelection.identifier)
        }
    }

    // MARK: - UITableViewDragDelegate & UITableViewDropDelegate

    func tableView(_: UITableView, itemsForBeginning _: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        guard case let .conversation(id)? = dataSource.itemIdentifier(for: indexPath) else { return [] }
        return menuHost.dragItems(for: [id])
    }

    func tableView(_: UITableView, itemsForAddingTo session: UIDragSession, at indexPath: IndexPath, point _: CGPoint) -> [UIDragItem] {
        guard case let .conversation(id)? = dataSource.itemIdentifier(for: indexPath) else { return [] }
        let existing = Set(session.items.compactMap { ($0.localObject as? MenuLocalConversationDrag)?.conversationID })
        guard !existing.contains(id) else { return [] }
        return menuHost.dragItems(for: [id])
    }

    func tableView(_ tableView: UITableView, dragPreviewParametersForRowAt indexPath: IndexPath) -> UIDragPreviewParameters? {
        guard let cell = tableView.cellForRow(at: indexPath) else { return nil }
        return MenuPreview.dragParameters(for: cell, cornerRadius: 10)
    }

    func tableView(_: UITableView, dragSessionDidEnd _: UIDragSession) {
        menuHost.rowWasLetGo()
    }

    func tableView(_: UITableView, canHandle session: UIDropSession) -> Bool {
        MenuHost.sidebarDropPayload(for: session) != .unsupported
    }

    private func folderDropTarget(at indexPath: IndexPath?) -> ConversationFolder.ID? {
        guard let indexPath else { return nil }
        if case let .folder(folderId)? = dataSource.itemIdentifier(for: indexPath) {
            return folderId
        }
        if case let .folderPlaceholder(folderId)? = dataSource.itemIdentifier(for: indexPath) {
            return folderId
        }
        let sections = dataSource.snapshot().sectionIdentifiers
        if sections.indices.contains(indexPath.section), case let .folder(folderId) = sections[indexPath.section] {
            return folderId
        }
        return nil
    }

    func dropDestination(for indexPath: IndexPath?, payload: MenuDragPayload) -> MenuDropDestination {
        let sections = dataSource.snapshot().sectionIdentifiers
        if let indexPath, sections.indices.contains(indexPath.section) {
            return sections[indexPath.section] == .favorite
                ? .sidebarFavoriteSection
                : .sidebarRegularSection
        }
        if case .conversations = payload {
            return .sidebarRegularSection
        }
        return .sidebarNewChat
    }

    func tableView(_: UITableView, dropSessionDidUpdate session: UIDropSession, withDestinationIndexPath destinationIndexPath: IndexPath?) -> UITableViewDropProposal {
        let payload = MenuHost.sidebarDropPayload(for: session)
        if case .conversations = payload, folderDropTarget(at: destinationIndexPath) != nil {
            return UITableViewDropProposal(operation: .move, intent: .insertIntoDestinationIndexPath)
        }
        let destination = dropDestination(for: destinationIndexPath, payload: payload)
        let proposal = MenuDragDrop.propose(payload: payload, destination: destination)
        return MenuHost.tableDropProposal(from: proposal)
    }

    func tableView(_: UITableView, performDropWith coordinator: UITableViewDropCoordinator) {
        let payload = MenuHost.sidebarDropPayload(for: coordinator.session)
        if case let .conversations(ids) = payload, let folderId = folderDropTarget(at: coordinator.destinationIndexPath) {
            ConversationManager.shared.moveConversations(ids, toFolder: folderId)
            expandFolder(folderId)
            return
        }
        let destination = dropDestination(for: coordinator.destinationIndexPath, payload: payload)
        let proposal = MenuDragDrop.propose(payload: payload, destination: destination)
        switch payload {
        case let .conversations(ids) where proposal.operation == .move:
            let toFavorite = destination == .sidebarFavoriteSection
            ConversationManager.shared.moveConversations(ids, toFolder: nil)
            MenuHost.applySidebarConversationDrop(ids: ids, toFavorite: toFavorite)
        case .externalText, .externalImages:
            guard proposal.operation == .copy else { return }
            MenuHost.handleSidebarExternalDrop(providers: coordinator.session.items.map(\.itemProvider))
        default:
            break
        }
    }

    // MARK: - Section Headers

    func tableView(_: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        let sections = dataSource.snapshot().sectionIdentifiers
        guard sections.indices.contains(section) else { return 0 }
        switch sections[section] {
        case .favorite, .folders, .recent:
            return SectionHeaderView.height
        case .folder:
            return 0
        }
    }

    func tableView(_: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let sections = dataSource.snapshot().sectionIdentifiers
        guard sections.indices.contains(section) else { return nil }
        switch sections[section] {
        case .favorite:
            let header = SectionHeaderView()
            header.updateTitle(String(localized: "Favorite"))
            return header
        case .folders:
            let header = SectionHeaderView(accessory: NewFolderButton())
            header.updateTitle(String(localized: "Folders"))
            return header
        case .recent:
            let header = SectionHeaderView()
            header.updateTitle(String(localized: "Recent"))
            return header
        case .folder:
            return nil
        }
    }

    // MARK: - Cell

    class Cell: UITableViewCell {
        enum Metrics {
            static let horizontalInset: CGFloat = 10
            static let chevronWidth: CGFloat = 12
            static let iconSize: CGFloat = 20
            static let nestedInset: CGFloat = horizontalInset + chevronWidth + 6 + 10
            static let cornerRadius: CGFloat = 10
        }

        static let statusDotSize: CGFloat = 8
        static let statusDotSpacing: CGFloat = 8

        let chevronView = UIImageView().with {
            $0.contentMode = .center
            $0.tintColor = .secondaryLabel
            $0.image = UIImage(
                systemName: "chevron.right",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold),
            )
            $0.snp.makeConstraints { $0.width.equalTo(Metrics.chevronWidth) }
        }
        let iconView = UIImageView().with {
            $0.contentMode = .scaleAspectFit
            $0.image = UIImage(systemName: "doc.text")
            $0.tintColor = .accent
            $0.snp.makeConstraints { $0.width.height.equalTo(Metrics.iconSize) }
        }
        let titleLabel = UILabel().with {
            $0.font = .preferredFont(forTextStyle: .body)
            $0.textColor = .label
        }
        let countLabel = UILabel().with {
            $0.font = .preferredFont(forTextStyle: .caption1)
            $0.textColor = .tertiaryLabel
            $0.setContentHuggingPriority(.required, for: .horizontal)
            $0.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let statusDot = UIView().with {
            $0.layer.cornerRadius = ConversationSelectionView.Cell.statusDotSize / 2
            $0.isHidden = true
            $0.isUserInteractionEnabled = false
            $0.isAccessibilityElement = false
        }

        private var stackLeadingConstraint: Constraint?
        private var titleTrailingToRow: Constraint?
        private var titleTrailingToDot: Constraint?
        private(set) var currentItem: DataIdentifier?
        private(set) var conversationIdentifier: Conversation.ID?
        private(set) var rowStatus: SidebarConversationRowStatus?
        private var toolTipInteraction: UIToolTipInteraction?
        var accessibilityActionsProvider: (() -> [UIAccessibilityCustomAction])?

        override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
            get { accessibilityActionsProvider?() }
            set { super.accessibilityCustomActions = newValue }
        }

        override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            backgroundColor = .clear
            selectedBackgroundView = UIView().with {
                $0.backgroundColor = .accent.withAlphaComponent(0.15)
                $0.layer.cornerRadius = Metrics.cornerRadius
                $0.layer.cornerCurve = .continuous
            }

            let titleRow = UIView()
            titleRow.addSubview(titleLabel)
            titleRow.addSubview(statusDot)
            titleLabel.lineBreakMode = .byTruncatingTail
            titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            titleLabel.snp.makeConstraints { make in
                make.leading.top.bottom.equalToSuperview()
                titleTrailingToRow = make.trailing.equalToSuperview().constraint
                titleTrailingToDot = make.trailing.equalTo(statusDot.snp.leading).offset(-Self.statusDotSpacing).constraint
            }
            titleTrailingToDot?.deactivate()
            statusDot.snp.makeConstraints { make in
                make.trailing.equalToSuperview()
                make.centerY.equalToSuperview()
                make.size.equalTo(Self.statusDotSize)
            }

            let stack = UIStackView(arrangedSubviews: [chevronView, iconView, titleRow, countLabel]).with {
                $0.spacing = 8
                $0.alignment = .center
            }
            contentView.addSubview(stack)
            stack.snp.makeConstraints { make in
                make.top.bottom.equalToSuperview().inset(8)
                make.trailing.equalToSuperview().inset(Metrics.horizontalInset)
                stackLeadingConstraint = make.leading.equalToSuperview().inset(Metrics.horizontalInset).constraint
            }

            let toolTip = UIToolTipInteraction()
            toolTip.isEnabled = false
            contentView.addInteraction(toolTip)
            toolTipInteraction = toolTip
            #if targetEnvironment(macCatalyst)
                contentView.backgroundColor = .accent.withAlphaComponent(0.001)
            #endif
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        override func prepareForReuse() {
            super.prepareForReuse()
            accessibilityActionsProvider = nil
        }

        override func setSelected(_ selected: Bool, animated: Bool) {
            super.setSelected(selected, animated: animated)
            statusDot.backgroundColor = rowStatus?.dotColor
        }

        override func setHighlighted(_ highlighted: Bool, animated: Bool) {
            super.setHighlighted(highlighted, animated: animated)
            statusDot.backgroundColor = rowStatus?.dotColor
        }

        func use(_ conv: Conversation?, nested: Bool = false) {
            use(conv, nested: nested, status: conv.flatMap { SidebarConversationRowStatus.current(for: $0.id) })
        }

        func use(_ conv: Conversation?, nested: Bool = false, status: SidebarConversationRowStatus?) {
            currentItem = conv.map { .conversation($0.id) }
            conversationIdentifier = conv?.id
            selectionStyle = .default
            chevronView.isHidden = true
            chevronView.transform = .identity
            countLabel.isHidden = true
            iconView.isHidden = false
            iconView.contentMode = .scaleAspectFit
            titleLabel.textColor = .label
            titleLabel.font = .preferredFont(forTextStyle: .body)
            titleLabel.text = conv?.title
            stackLeadingConstraint?.update(inset: nested ? Metrics.nestedInset : Metrics.horizontalInset)
            apply(status: status)
            if case .problem = status {
                iconView.image = UIImage(systemName: "doc.text")
            } else if status == .downloading, conv?.icon.isEmpty ?? true {
                iconView.image = UIImage(systemName: "icloud.and.arrow.down")
            } else {
                iconView.image = conv?.interfaceImage ?? UIImage(systemName: "doc.text")
            }
            accessibilityLabel = conv?.title
            accessibilityTraits = .button
        }

        func use(folder: ConversationFolder?, expanded: Bool, count: Int) {
            let previousItem = currentItem
            currentItem = folder.map { .folder($0.id) }
            conversationIdentifier = nil
            selectionStyle = .none
            chevronView.isHidden = false
            countLabel.isHidden = count == 0
            countLabel.text = count > 0 ? "\(count)" : nil
            iconView.isHidden = false
            iconView.contentMode = .center
            iconView.image = UIImage(
                systemName: expanded ? "folder" : "folder.fill",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium),
            )
            titleLabel.textColor = .label
            titleLabel.font = .preferredFont(forTextStyle: .body)
            titleLabel.text = folder?.title
            stackLeadingConstraint?.update(inset: Metrics.horizontalInset)
            apply(status: nil)
            accessibilityLabel = folder?.title
            accessibilityTraits = .button
            accessibilityValue = expanded
                ? String(localized: "Expanded")
                : String(localized: "Collapsed")

            let target: CGAffineTransform = expanded ? .init(rotationAngle: .pi / 2) : .identity
            if previousItem == currentItem, chevronView.transform != target {
                UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
                    self.chevronView.transform = target
                }
            } else {
                chevronView.transform = target
            }
        }

        func useShowMore() {
            currentItem = .showMore
            conversationIdentifier = nil
            selectionStyle = .none
            chevronView.isHidden = true
            chevronView.transform = .identity
            countLabel.isHidden = true
            iconView.isHidden = false
            iconView.contentMode = .center
            iconView.image = UIImage(
                systemName: "ellipsis",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold),
            )
            titleLabel.textColor = .secondaryLabel
            titleLabel.font = .preferredFont(forTextStyle: .subheadline)
            titleLabel.text = String(localized: "Show More")
            stackLeadingConstraint?.update(inset: Metrics.horizontalInset)
            apply(status: nil)
            accessibilityLabel = String(localized: "Show More")
            accessibilityTraits = .button
        }

        func usePlaceholder(folder identifier: ConversationFolder.ID) {
            currentItem = .folderPlaceholder(identifier)
            conversationIdentifier = nil
            selectionStyle = .none
            chevronView.isHidden = true
            chevronView.transform = .identity
            countLabel.isHidden = true
            iconView.isHidden = true
            titleLabel.textColor = .tertiaryLabel
            titleLabel.font = .preferredFont(forTextStyle: .footnote)
            titleLabel.text = String(localized: "No Conversations")
            stackLeadingConstraint?.update(inset: Metrics.nestedInset)
            apply(status: nil)
            accessibilityLabel = String(localized: "No Conversations")
            accessibilityTraits = .staticText
        }

        private func apply(status: SidebarConversationRowStatus?) {
            rowStatus = status
            statusDot.isHidden = status == nil
            if status == nil {
                titleTrailingToDot?.deactivate()
                titleTrailingToRow?.activate()
            } else {
                titleTrailingToRow?.deactivate()
                titleTrailingToDot?.activate()
            }
            statusDot.backgroundColor = status?.dotColor
            toolTipInteraction?.defaultToolTip = status?.reason
            toolTipInteraction?.isEnabled = status != nil
            accessibilityValue = status?.reason
        }
    }
}
