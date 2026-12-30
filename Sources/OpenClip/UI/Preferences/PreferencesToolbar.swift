// PreferencesToolbar.swift
// OpenClip
//
// Toolbar action, plus-menu definition, and observable model shared by the settings window.
import Combine
import Core
import Foundation

public enum PreferencesToolbarAction: Sendable, Equatable {
    case newGroup
    case addCustomAction
    case addApplication
    case addAIAction
    case installExtensionFile
    case openCustomActions
    case refreshStore
    case setStoreSort(StoreSort)
    /// The window decides what the switch means for the page on screen.
    case setPageToggle(Bool)
    /// A pick from the trailing ellipsis menu, by `SettingsToolbarMenuItem.id`.
    case pageMenuItem(String)
}

/// One row of the toolbar's **+** menu. A plain value so its contents are testable away from AppKit.
struct PreferencesPlusMenuItem: Equatable {
    let title: String
    let symbol: String
    let action: PreferencesToolbarAction
    var startsGroup: Bool = false
}

/// What the toolbar's **+** offers per page. Pages not listed here get no menu.
enum PreferencesPlusMenu {
    static func items(for page: SettingsPage) -> [PreferencesPlusMenuItem] {
        switch page {
        case .customize:
            return [
                PreferencesPlusMenuItem(
                    title: String(localized: "New Group"),
                    symbol: "folder.badge.plus",
                    action: .newGroup
                ),
                PreferencesPlusMenuItem(
                    title: String(localized: "Custom Action"),
                    symbol: "plus",
                    action: .openCustomActions,
                    startsGroup: true
                ),
                PreferencesPlusMenuItem(
                    title: String(localized: "Install Extension"),
                    symbol: "puzzlepiece.extension",
                    action: .installExtensionFile
                ),
            ]
        case .appRules:
            return [PreferencesPlusMenuItem(
                title: String(localized: "Add Application"),
                symbol: "plus",
                action: .addApplication
            )]
        case .ai:
            return [PreferencesPlusMenuItem(
                title: String(localized: "New AI Action"),
                symbol: "plus",
                action: .addAIAction
            )]
        default:
            return []
        }
    }
}

/// Observable toolbar state and action bus for the settings window.
@MainActor
public final class PreferencesToolbarModel: ObservableObject {
    @Published public var page: SettingsPage = .general
    /// Resolved by the window; an action's page is titled after the action.
    @Published public var title: String = SettingsPage.general.staticTitle ?? ""
    /// `nil` hides the switch.
    @Published public var pageToggle: SettingsToolbarToggle?
    /// Empty hides the ellipsis menu.
    @Published public var pageMenuItems: [SettingsToolbarMenuItem] = []
    @Published public var searchQuery: String = ""
    @Published public var storeSort: StoreSort = .featured
    @Published public var isRefreshing: Bool = false

    public let actions = PassthroughSubject<PreferencesToolbarAction, Never>()

    public init() {}
}
