//
//  Value+CodeBlockCollapse.swift
//  FlowDown
//

import Combine
import ConfigurableKit
import Foundation
import MarkdownView

enum CodeBlockDisplayBehavior: String, CaseIterable {
    case collapseLong
    case expandByDefault
    case alwaysExpand

    var icon: String {
        switch self {
        case .collapseLong: "chevron.up.chevron.down"
        case .expandByDefault: "rectangle.expand.vertical"
        case .alwaysExpand: "text.alignleft"
        }
    }

    var title: String.LocalizationValue {
        switch self {
        case .collapseLong: "Collapse Long Blocks"
        case .expandByDefault: "Expand by Default"
        case .alwaysExpand: "Always Expand"
        }
    }

    var isCollapsible: Bool {
        self != .alwaysExpand
    }

    var defaultCollapsed: Bool {
        self == .collapseLong
    }
}

enum CodeBlockCollapseLineLimit: Int, CaseIterable {
    case lines5 = 5
    case lines10 = 10
    case lines15 = 15
    case lines20 = 20
    case lines30 = 30
    case lines50 = 50

    var title: String.LocalizationValue {
        switch self {
        case .lines5: "5 Lines"
        case .lines10: "10 Lines"
        case .lines15: "15 Lines"
        case .lines20: "20 Lines"
        case .lines30: "30 Lines"
        case .lines50: "50 Lines"
        }
    }
}

enum CodeBlockCollapseSetting {
    static let legacyStorageKey = "app.interface.CodeBlockCollapsible"
    static let displayBehaviorStorageKey = "app.interface.CodeBlockDisplayBehavior"
    static let lineLimitStorageKey = "app.interface.CodeBlockCollapseLineLimit"

    static let defaultDisplayBehavior: CodeBlockDisplayBehavior = .collapseLong
    static let defaultLineLimit: CodeBlockCollapseLineLimit = .lines15

    private static var cancellables: Set<AnyCancellable> = []

    static let settingsDidChange = PassthroughSubject<Void, Never>()

    static let displayBehaviorConfigurableObject: ConfigurableObject = .init(
        icon: "chevron.up.chevron.down",
        title: "Code Block Display",
        explain: "Choose whether long code blocks start collapsed into a scrollable preview, start expanded with a fold button, or always show in full.",
        key: displayBehaviorStorageKey,
        defaultValue: defaultDisplayBehavior.rawValue,
        annotation: .menu {
            CodeBlockDisplayBehavior.allCases.map {
                .init(icon: $0.icon, title: $0.title, rawValue: $0.rawValue)
            }
        },
    )

    static let lineLimitConfigurableObject: ConfigurableObject = .init(
        icon: "list.number",
        title: "Code Block Collapse Lines",
        explain: "Code blocks exceeding this number of lines can be collapsed and previewed up to this limit.",
        key: lineLimitStorageKey,
        defaultValue: defaultLineLimit.rawValue,
        annotation: .menu {
            CodeBlockCollapseLineLimit.allCases.map {
                .init(icon: "text.line.first.and.arrowtriangle.forward", title: $0.title, rawValue: $0.rawValue)
            }
        },
    )

    static func subscribeToConfigurableItem() {
        assert(cancellables.isEmpty)

        // Migrate legacy boolean toggle if user previously disabled collapsing.
        if (ConfigurableKit.value(forKey: displayBehaviorStorageKey) as String?) == nil,
           let legacyEnabled: Bool = ConfigurableKit.value(forKey: legacyStorageKey),
           !legacyEnabled
        {
            ConfigurableKit.set(value: CodeBlockDisplayBehavior.alwaysExpand.rawValue, forKey: displayBehaviorStorageKey)
        }

        ConfigurableKit.publisher(forKey: displayBehaviorStorageKey, type: String.self)
            .receive(on: RunLoop.main)
            .sink { input in
                let behavior = input.flatMap(CodeBlockDisplayBehavior.init(rawValue:)) ?? defaultDisplayBehavior
                let enabled = behavior.isCollapsible
                let collapsed = behavior.defaultCollapsed
                guard CodeBlockCollapse.isEnabled != enabled || CodeBlockCollapse.defaultCollapsed != collapsed else { return }
                CodeBlockCollapse.isEnabled = enabled
                CodeBlockCollapse.defaultCollapsed = collapsed
                settingsDidChange.send(())
            }
            .store(in: &cancellables)

        ConfigurableKit.publisher(forKey: lineLimitStorageKey, type: Int.self)
            .receive(on: RunLoop.main)
            .sink { input in
                let limit = input.flatMap(CodeBlockCollapseLineLimit.init(rawValue:))?.rawValue ?? defaultLineLimit.rawValue
                guard CodeBlockCollapse.collapsedLineLimit != limit else { return }
                CodeBlockCollapse.collapsedLineLimit = limit
                settingsDidChange.send(())
            }
            .store(in: &cancellables)
    }
}
