import UIKit

/// Native modal form sheet for Settings (no custom `AlertBaseController` chrome or fake traffic lights).
class SettingController: UINavigationController {
    override open var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(
            title: NSLocalizedString("Back", comment: ""),
            action: #selector(escapePressed),
            input: "\u{1b}",
            modifierFlags: [],
            propertyList: nil,
        )]
    }

    init() {
        super.init(rootViewController: SettingContent())
        navigationBar.prefersLargeTitles = false
        modalPresentationStyle = .formSheet
        modalTransitionStyle = .coverVertical
        view.backgroundColor = .background
        super.preferredContentSize = Self.preferredSize
    }

    /// Pins the modal size once on the outer Settings container so child pages stay at `.zero`
    /// and pushing pages with stacked search bars (Model, Logs) never resizes the sheet.
    override var preferredContentSize: CGSize {
        get { Self.preferredSize }
        set { _ = newValue }
    }

    override func preferredContentSizeDidChange(forChildContentContainer _: any UIContentContainer) {}

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    @objc private func escapePressed() {
        guard presentedViewController == nil else { return }
        if let editor = topViewController as? ChatTemplateEditorController, editor.hasUnsavedChanges {
            editor.confirmDiscardingChanges { [weak self] in self?.popViewController(animated: true) }
            return
        }
        if viewControllers.count > 1 {
            popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
    }
}

extension SettingController {
    static let preferredSize = CGSize(width: 600, height: 600)

    enum EntryPage {
        case general
        case inference
        case chatTemplateEditor(templateIdentifier: ChatTemplate.ID)
        case modelManagement
        case modelEditor(model: ModelManager.ModelIdentifier)
        case tools
        case mcp
        case memory
        case dataControl
        case permissionList
        case contactUs
    }

    private static var nextEntryPage: EntryPage?

    static func setNextEntryPage(_ page: EntryPage) {
        nextEntryPage = page
    }

    static func getNextEntryPage() -> EntryPage? {
        defer { nextEntryPage = nil }
        return nextEntryPage
    }

    /// Presents Settings over `presenter`, optionally opened at `entry`.
    /// On Mac Catalyst, opens (or focuses) the native draggable left-right Settings window.
    @MainActor
    static func open(_ entry: EntryPage? = nil, from presenter: UIViewController? = nil) {
        #if targetEnvironment(macCatalyst)
            if let existing = SettingsSceneDelegate.shared {
                existing.show(entry: entry)
                return
            }
            if let entry { setNextEntryPage(entry) }
            let activity = NSUserActivity(activityType: SettingsSceneDelegate.activityType)
            UIApplication.shared.requestSceneSessionActivation(nil, userActivity: activity, options: nil) { error in
                Logger.app.errorFile("failed to open Settings window: \(error.localizedDescription)")
            }
        #else
            if let entry { setNextEntryPage(entry) }
            presenter?.present(SettingController(), animated: true)
        #endif
    }
}
