#if targetEnvironment(macCatalyst)
    import SnapKit
    import UIKit

    /// A native, freely draggable and resizable macOS Settings window hosting
    /// a seamless left-right sidebar and detail navigation stack.
    @objc(SettingsSceneDelegate)
    final class SettingsSceneDelegate: UIResponder, UIWindowSceneDelegate {
        static let configurationName = "Settings Configuration"
        static let activityType = "wiki.qaq.flowdown.settings"

        static weak var shared: SettingsSceneDelegate?

        var window: UIWindow?
        private var splitController: SettingsSplitController?

        func scene(
            _ scene: UIScene,
            willConnectTo _: UISceneSession,
            options _: UIScene.ConnectionOptions,
        ) {
            guard let windowScene = scene as? UIWindowScene else { return }
            Self.shared = self

            if let titlebar = windowScene.titlebar {
                titlebar.titleVisibility = .hidden
                titlebar.toolbar = nil
                titlebar.separatorStyle = .none
            }
            windowScene.title = String(localized: "Settings")
            windowScene.sizeRestrictions?.minimumSize = CGSize(width: 740, height: 520)
            windowScene.sizeRestrictions?.maximumSize = CGSize(width: 1400, height: 1000)

            let split = SettingsSplitController()
            splitController = split

            let window = UIWindow(windowScene: windowScene)
            window.rootViewController = split
            self.window = window

            if let entry = SettingController.getNextEntryPage() {
                split.show(entry: entry)
            } else {
                split.selectPane(.general)
            }

            window.makeKeyAndVisible()
            DispatchQueue.main.async { [weak self, weak windowScene] in
                guard let self, let windowScene else { return }
                centerWindow(in: windowScene)
            }
        }

        private func centerWindow(in windowScene: UIWindowScene) {
            let screenBounds = windowScene.screen.bounds
            guard screenBounds.width > 0, screenBounds.height > 0 else { return }

            let targetWidth = min(max(880, 740), min(1400, screenBounds.width - 80))
            let targetHeight = min(max(660, 520), min(1000, screenBounds.height - 80))

            let centeredFrame = CGRect(
                x: floor(screenBounds.minX + (screenBounds.width - targetWidth) / 2),
                y: floor(screenBounds.minY + (screenBounds.height - targetHeight) / 2),
                width: targetWidth,
                height: targetHeight,
            )
            windowScene.requestGeometryUpdate(.Mac(systemFrame: centeredFrame))
        }

        func sceneDidDisconnect(_: UIScene) {
            if Self.shared === self {
                Self.shared = nil
            }
        }

        func show(entry: SettingController.EntryPage?) {
            guard let splitController else { return }
            if let entry {
                splitController.show(entry: entry)
            }
            if let windowScene = window?.windowScene {
                UIApplication.shared.requestSceneSessionActivation(
                    windowScene.session,
                    userActivity: nil,
                    options: nil,
                    errorHandler: nil,
                )
            }
            window?.makeKeyAndVisible()
        }
    }

    // MARK: - Seamless Two-Column Container (No Catalyst SplitView Titlebar Seam)

    final class SettingsSplitController: UIViewController {
        enum Pane: CaseIterable, Hashable {
            case general
            case inference
            case model
            case tools
            case dataControl
            case permission
            case support

            var icon: String {
                switch self {
                case .general: "gear"
                case .inference: "bolt"
                case .model: "doc.text.magnifyingglass"
                case .tools: "hammer"
                case .dataControl: "lock.shield"
                case .permission: "key"
                case .support: "envelope"
                }
            }

            var title: String {
                switch self {
                case .general: String(localized: "General")
                case .inference: String(localized: "Inference")
                case .model: String(localized: "Model")
                case .tools: String(localized: "Tools")
                case .dataControl: String(localized: "Data")
                case .permission: String(localized: "Permission")
                case .support: String(localized: "Support")
                }
            }

            @MainActor
            func makeController() -> UIViewController {
                switch self {
                case .general: SettingController.SettingContent.GeneralController()
                case .inference: SettingController.SettingContent.InferenceController()
                case .model: SettingController.SettingContent.ModelController()
                case .tools: SettingController.SettingContent.ToolsController()
                case .dataControl: SettingController.SettingContent.DataControlController()
                case .permission: SettingController.SettingContent.PermissionController()
                case .support: SettingController.SettingContent.SupportController()
                }
            }
        }

        private static let sidebarWidth: CGFloat = 224

        private let sidebar = SidebarController()
        private let detailNav = DetailNavigationController()
        private let divider = UIView().with {
            $0.backgroundColor = SeparatorView.color
        }
        private var currentPane: Pane?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .background

            addChild(sidebar)
            addChild(detailNav)
            view.addSubview(sidebar.view)
            view.addSubview(detailNav.view)
            view.addSubview(divider)
            sidebar.didMove(toParent: self)
            detailNav.didMove(toParent: self)

            // Pin both columns all the way to `view.topAnchor` so the sidebar
            // has one continuous background color behind the traffic lights.
            sidebar.view.snp.makeConstraints { make in
                make.top.leading.bottom.equalToSuperview()
                make.width.equalTo(Self.sidebarWidth)
            }
            divider.snp.makeConstraints { make in
                make.top.bottom.equalToSuperview()
                make.leading.equalTo(sidebar.view.snp.trailing)
                make.width.equalTo(1.0 / max(1, traitCollection.displayScale))
            }
            detailNav.view.snp.makeConstraints { make in
                make.top.trailing.bottom.equalToSuperview()
                make.leading.equalTo(divider.snp.trailing)
            }

            sidebar.onSelect = { [weak self] pane in
                self?.selectPane(pane)
            }
        }

        override var keyCommands: [UIKeyCommand]? {
            [UIKeyCommand(
                title: NSLocalizedString("Back", comment: ""),
                action: #selector(escapePressed),
                input: "\u{1b}",
                modifierFlags: [],
                propertyList: nil,
            )]
        }

        @objc private func escapePressed() {
            guard presentedViewController == nil else { return }
            if let editor = detailNav.topViewController as? ChatTemplateEditorController, editor.hasUnsavedChanges {
                editor.confirmDiscardingChanges { [weak self] in self?.detailNav.popViewController(animated: true) }
                return
            }
            if detailNav.viewControllers.count > 1 {
                detailNav.popViewController(animated: true)
            } else if let session = view.window?.windowScene?.session {
                UIApplication.shared.requestSceneSessionDestruction(session, options: nil, errorHandler: nil)
            }
        }

        func selectPane(_ pane: Pane) {
            loadViewIfNeeded()
            sidebar.select(pane)
            guard currentPane != pane else {
                detailNav.popToRootViewController(animated: true)
                return
            }
            currentPane = pane
            let root = pane.makeController()
            if let page = root as? StackScrollController {
                page.arrangesSectionsInCards = true
            }
            detailNav.showPaneRoot(root)
            view.window?.windowScene?.title = pane.title
        }

        func show(entry: SettingController.EntryPage) {
            let (pane, extraPage) = Self.destination(for: entry)
            selectPane(pane)
            if let extraPage {
                if let page = extraPage as? StackScrollController {
                    page.arrangesSectionsInCards = true
                }
                detailNav.pushViewController(extraPage, animated: false)
            }
        }

        private static func destination(for entry: SettingController.EntryPage) -> (Pane, UIViewController?) {
            switch entry {
            case .general, .memory: (.general, nil)
            case .inference: (.inference, nil)
            case let .chatTemplateEditor(id): (.inference, ChatTemplateEditorController(templateIdentifier: id))
            case .modelManagement: (.model, nil)
            case .modelEditor: (.model, entry.controller)
            case .tools, .mcp: (.tools, nil)
            case .dataControl: (.dataControl, nil)
            case .permissionList: (.permission, nil)
            case .contactUs: (.support, nil)
            }
        }
    }

    // MARK: - Custom Sidebar with Inset Sliding Highlight Pill

    extension SettingsSplitController {
        final class SidebarController: UIViewController {
            var onSelect: ((Pane) -> Void)?

            private static let groups: [[Pane]] = [
                [.general, .inference, .model, .tools],
                [.dataControl, .permission],
                [.support],
            ]

            private static let rowHorizontalInset: CGFloat = 14
            private static let rowHeight: CGFloat = 40

            private let scrollView = UIScrollView().with {
                $0.backgroundColor = .clear
                $0.alwaysBounceVertical = false
                $0.showsVerticalScrollIndicator = false
                $0.contentInsetAdjustmentBehavior = .never
            }
            private let contentContainer = UIView()
            private let stackView = UIStackView().with {
                $0.axis = .vertical
                $0.spacing = 2
            }
            private let selectionPill = UIView().with {
                $0.backgroundColor = .accent
                $0.layer.cornerRadius = 8
                $0.layer.cornerCurve = .continuous
                $0.isUserInteractionEnabled = false
                $0.alpha = 0
            }
            private let versionLabel = UILabel().with {
                let version = String(AnchorVersion.version)
                let build = String(AnchorVersion.build)
                $0.text = String(format: String(localized: "Version %@ (%@)"), version, build)
                $0.font = .preferredFont(forTextStyle: .caption2)
                $0.textColor = .tertiaryLabel
                $0.textAlignment = .center
                $0.numberOfLines = 1
            }

            private var rowByPane: [Pane: SidebarRowControl] = [:]
            private var selectedPane: Pane?

            override func viewDidLoad() {
                super.viewDidLoad()
                // Single uniform background from y = 0 under the traffic lights to the bottom.
                view.backgroundColor = .secondarySystemBackground

                view.addSubview(scrollView)
                view.addSubview(versionLabel)
                scrollView.addSubview(contentContainer)
                contentContainer.addSubview(selectionPill)
                contentContainer.addSubview(stackView)

                versionLabel.snp.makeConstraints { make in
                    make.leading.trailing.equalToSuperview().inset(12)
                    make.bottom.equalToSuperview().inset(14)
                }
                scrollView.snp.makeConstraints { make in
                    make.top.leading.trailing.equalToSuperview()
                    make.bottom.equalTo(versionLabel.snp.top).offset(-8)
                }
                contentContainer.snp.makeConstraints { make in
                    make.edges.width.equalToSuperview()
                }
                // Leave clean space at the top for the native macOS traffic lights.
                stackView.snp.makeConstraints { make in
                    make.top.equalToSuperview().inset(52)
                    make.leading.trailing.equalToSuperview().inset(Self.rowHorizontalInset)
                    make.bottom.equalToSuperview().inset(12)
                }

                for (groupIndex, group) in Self.groups.enumerated() {
                    if groupIndex > 0 {
                        let spacer = UIView()
                        spacer.snp.makeConstraints { $0.height.equalTo(14) }
                        stackView.addArrangedSubview(spacer)
                    }
                    for pane in group {
                        let row = SidebarRowControl(pane: pane)
                        row.snp.makeConstraints { $0.height.equalTo(Self.rowHeight) }
                        row.addTarget(self, action: #selector(handleRowTap(_:)), for: .touchUpInside)
                        rowByPane[pane] = row
                        stackView.addArrangedSubview(row)
                    }
                }

                if let selectedPane {
                    updateSelection(to: selectedPane, animated: false)
                }
            }

            override func viewDidLayoutSubviews() {
                super.viewDidLayoutSubviews()
                if let selectedPane {
                    positionSelectionPill(for: selectedPane, animated: false)
                }
            }

            func select(_ pane: Pane, animated: Bool = true) {
                let shouldAnimate = animated && selectedPane != nil && selectedPane != pane && selectionPill.alpha > 0
                selectedPane = pane
                guard isViewLoaded else { return }
                updateSelection(to: pane, animated: shouldAnimate)
            }

            @objc private func handleRowTap(_ sender: SidebarRowControl) {
                let pane = sender.pane
                let shouldAnimate = selectedPane != pane && selectionPill.alpha > 0
                selectedPane = pane
                updateSelection(to: pane, animated: shouldAnimate)
                onSelect?(pane)
            }

            private func updateSelection(to pane: Pane, animated: Bool) {
                for (candidate, row) in rowByPane {
                    row.isSelected = (candidate == pane)
                }
                view.layoutIfNeeded()
                positionSelectionPill(for: pane, animated: animated)
            }

            private func positionSelectionPill(for pane: Pane, animated: Bool) {
                guard let row = rowByPane[pane] else { return }
                let targetFrame = row.convert(row.bounds, to: contentContainer)
                guard targetFrame.width > 0, targetFrame.height > 0 else { return }
                if animated {
                    UIView.animate(
                        withDuration: 0.28,
                        delay: 0,
                        usingSpringWithDamping: 0.84,
                        initialSpringVelocity: 0.2,
                        options: [.beginFromCurrentState, .allowUserInteraction],
                    ) {
                        self.selectionPill.frame = targetFrame
                        self.selectionPill.alpha = 1
                    }
                } else {
                    selectionPill.frame = targetFrame
                    selectionPill.alpha = 1
                }
            }
        }

        final class SidebarRowControl: UIControl {
            let pane: Pane

            private let iconView = UIImageView().with {
                $0.contentMode = .center
                $0.preferredSymbolConfiguration = .init(pointSize: 17, weight: .medium)
            }
            private let titleLabel = UILabel().with {
                $0.font = .systemFont(ofSize: 17, weight: .medium)
                $0.lineBreakMode = .byTruncatingTail
            }

            init(pane: Pane) {
                self.pane = pane
                super.init(frame: .zero)
                backgroundColor = .clear

                iconView.image = UIImage(systemName: pane.icon)
                titleLabel.text = pane.title

                let stack = UIStackView(arrangedSubviews: [iconView, titleLabel]).with {
                    $0.axis = .horizontal
                    $0.alignment = .center
                    $0.spacing = 9
                    $0.isUserInteractionEnabled = false
                }
                addSubview(stack)
                iconView.snp.makeConstraints { $0.width.height.equalTo(24) }
                stack.snp.makeConstraints { make in
                    make.leading.trailing.equalToSuperview().inset(10)
                    make.centerY.equalToSuperview()
                }
                updateColors()
            }

            @available(*, unavailable)
            required init?(coder _: NSCoder) { fatalError() }

            override var isSelected: Bool {
                didSet { updateColors() }
            }

            override var isHighlighted: Bool {
                didSet {
                    alpha = isHighlighted && !isSelected ? 0.65 : 1.0
                }
            }

            private func updateColors() {
                titleLabel.textColor = isSelected ? .white : .label
                iconView.tintColor = isSelected ? .white : .accent
            }
        }
    }

    // MARK: - Detail Navigation Controller

    extension SettingsSplitController {
        final class DetailNavigationController: UINavigationController, UINavigationControllerDelegate {
            private static let headerHeight: CGFloat = 56
            private static let arrowTag = 0x46_44_4E_56
            private static let headerTag = 0x46_44_48_44

            private var forwardStack: [UIViewController] = []

            init() {
                super.init(nibName: nil, bundle: nil)
                navigationBar.prefersLargeTitles = false
                let appearance = UINavigationBarAppearance()
                appearance.configureWithOpaqueBackground()
                appearance.backgroundColor = .background
                appearance.shadowColor = .clear
                appearance.titleTextAttributes = [
                    .font: UIFont.systemFont(ofSize: 17, weight: .semibold),
                    .foregroundColor: UIColor.label,
                ]
                navigationBar.standardAppearance = appearance
                navigationBar.scrollEdgeAppearance = appearance
                delegate = self
            }

            @available(*, unavailable)
            required init?(coder _: NSCoder) { fatalError() }

            private func needsSystemNavBar(for _: UIViewController) -> Bool {
                viewControllers.count > 1
            }

            func showPaneRoot(_ root: UIViewController) {
                forwardStack.removeAll()
                setViewControllers([root], animated: false)
                root.loadViewIfNeeded()

                setNavigationBarHidden(true, animated: false)
                root.additionalSafeAreaInsets.top = 0

                installHeaderIfNeeded(on: root)

                let contentScroll: UIScrollView? = if let stack = root as? StackScrollController {
                    stack.scrollView
                } else {
                    root.view.subviews.first { $0 is UIScrollView && $0.tag != Self.headerTag } as? UIScrollView
                }
                if let scroll = contentScroll, scroll.superview != nil {
                    scroll.contentInset.top = 0
                    scroll.contentInsetAdjustmentBehavior = .never
                    scroll.snp.remakeConstraints { make in
                        make.top.equalToSuperview().offset(Self.headerHeight)
                        make.leading.trailing.equalTo(root.view.safeAreaLayoutGuide)
                        make.bottom.equalToSuperview()
                    }
                }
                if let header = root.view.viewWithTag(Self.headerTag) {
                    root.view.bringSubviewToFront(header)
                }
                updateArrows(on: root)
            }

            private func installHeaderIfNeeded(on root: UIViewController) {
                guard root.view.viewWithTag(Self.headerTag) == nil, let title = root.title else { return }
                let headerBar = UIView()
                headerBar.tag = Self.headerTag
                headerBar.backgroundColor = .background

                let titleLabel = UILabel().with {
                    $0.text = title
                    $0.font = .systemFont(ofSize: 21, weight: .bold)
                    $0.textColor = .label
                }
                headerBar.addSubview(titleLabel)
                titleLabel.snp.makeConstraints { make in
                    make.leading.equalToSuperview().inset(22)
                    make.centerY.equalToSuperview().offset(2)
                }

                // Mirror rightBarButtonItems (e.g. Add Model, Filter, Add MCP, Refresh)
                // directly into the unified 56pt header bar so root panes never need a
                // second system UINavigationBar underneath the window titlebar.
                let barItems: [UIBarButtonItem] = root.navigationItem.rightBarButtonItems
                    ?? root.navigationItem.rightBarButtonItem.map { [$0] }
                    ?? []
                if !barItems.isEmpty {
                    let buttonStack = UIStackView().with {
                        $0.axis = .horizontal
                        $0.alignment = .center
                        $0.spacing = 6
                    }
                    // UINavigationItem.rightBarButtonItems is ordered right-to-left, so reverse for left-to-right stack.
                    for item in barItems.reversed() {
                        let button = Self.makeHeaderButton(from: item)
                        buttonStack.addArrangedSubview(button)
                    }
                    headerBar.addSubview(buttonStack)
                    buttonStack.snp.makeConstraints { make in
                        make.trailing.equalToSuperview().inset(18)
                        make.centerY.equalTo(titleLabel)
                    }
                }

                root.view.addSubview(headerBar)
                headerBar.snp.makeConstraints { make in
                    make.top.leading.trailing.equalToSuperview()
                    make.height.equalTo(Self.headerHeight)
                }
            }

            private static func makeHeaderButton(from item: UIBarButtonItem) -> UIButton {
                let button = UIButton(type: .system)
                button.tintColor = .label
                button.isPointerInteractionEnabled = true
                if let image = item.image {
                    button.setImage(
                        image.withConfiguration(UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)),
                        for: .normal,
                    )
                } else if let title = item.title {
                    button.setTitle(title, for: .normal)
                    button.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
                }
                button.accessibilityLabel = item.accessibilityLabel ?? item.title
                button.toolTip = item.accessibilityLabel ?? item.title
                if let menu = item.menu {
                    button.menu = menu
                    button.showsMenuAsPrimaryAction = true
                } else if let primaryAction = item.primaryAction {
                    button.addAction(primaryAction, for: .touchUpInside)
                } else if let target = item.target, let action = item.action {
                    button.addTarget(target, action: action, for: .touchUpInside)
                }
                button.snp.makeConstraints { make in
                    make.width.height.greaterThanOrEqualTo(30)
                }
                return button
            }

            override func pushViewController(_ viewController: UIViewController, animated: Bool) {
                if let page = viewController as? StackScrollController, !page.arrangesSectionsInCards {
                    page.arrangesSectionsInCards = true
                }
                forwardStack.removeAll()
                super.pushViewController(viewController, animated: animated)
                setNavigationBarHidden(!needsSystemNavBar(for: viewController), animated: animated)
                updateArrows(on: viewController)
            }

            @discardableResult
            func popDetail() -> UIViewController? {
                guard viewControllers.count > 1, let popped = popViewController(animated: true) else { return nil }
                forwardStack.append(popped)
                if let top = topViewController {
                    setNavigationBarHidden(!needsSystemNavBar(for: top), animated: true)
                }
                updateArrows()
                return popped
            }

            func forwardDetail() {
                guard let next = forwardStack.popLast() else { return }
                super.pushViewController(next, animated: true)
                setNavigationBarHidden(!needsSystemNavBar(for: next), animated: true)
                updateArrows(on: next)
            }

            func navigationController(_: UINavigationController, didShow viewController: UIViewController, animated: Bool) {
                forwardStack.removeAll { viewControllers.contains($0) }
                setNavigationBarHidden(!needsSystemNavBar(for: viewController), animated: animated)
                updateArrows(on: viewController)
            }

            private func updateArrows(on page: UIViewController? = nil) {
                guard let page = page ?? topViewController else { return }
                let item = page.navigationItem
                let ownsLeadingItems = item.leftBarButtonItems?.contains { $0.tag == Self.arrowTag } ?? true
                guard ownsLeadingItems, !(item.hidesBackButton && item.leftBarButtonItems == nil) else { return }

                let canGoBack = (viewControllers.firstIndex(of: page) ?? 0) > 0
                let back = UIBarButtonItem(
                    image: UIImage(systemName: "chevron.left"),
                    primaryAction: UIAction { [weak self] _ in self?.popDetail() },
                )
                back.isEnabled = canGoBack
                back.accessibilityLabel = String(localized: "Back")
                let forward = UIBarButtonItem(
                    image: UIImage(systemName: "chevron.right"),
                    primaryAction: UIAction { [weak self] _ in self?.forwardDetail() },
                )
                forward.isEnabled = page === topViewController && !forwardStack.isEmpty
                forward.accessibilityLabel = String(localized: "Forward")
                for arrow in [back, forward] {
                    arrow.tag = Self.arrowTag
                    arrow.tintColor = .label
                }
                item.hidesBackButton = true
                item.leftItemsSupplementBackButton = false
                item.leftBarButtonItems = [back, forward]
            }
        }
    }
#endif
