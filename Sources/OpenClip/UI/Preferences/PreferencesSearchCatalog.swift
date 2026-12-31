// PreferencesSearchCatalog.swift
// OpenClip
//
// Cached search index and entry builder for the Settings sidebar search field.

import Combine
import Core
import Foundation

@MainActor
final class PreferencesSearchIndex: ObservableObject {
    private var cachedEntries: [PreferencesSearchEntry]?
    private var cancellables = Set<AnyCancellable>()

    init() {
        let publishers = [
            ActionCoordinator.shared.objectWillChange,
            ActionCustomizationManager.shared.objectWillChange,
            AIServiceManager.shared.objectWillChange,
            ActionBindingStore.shared.objectWillChange
        ]
        for publisher in publishers {
            publisher
                .sink { [weak self] _ in
                    MainActor.assumeIsolated { self?.invalidate() }
                }
                .store(in: &cancellables)
        }
    }

    func invalidate() {
        cachedEntries = nil
    }

    func entries(_ build: () -> [PreferencesSearchEntry]) -> [PreferencesSearchEntry] {
        if let cachedEntries { return cachedEntries }
        let built = build()
        cachedEntries = built
        return built
    }

    func entries(
        coordinator: ActionCoordinator,
        customizationManager: ActionCustomizationManager,
        aiManager: AIServiceManager,
        bindingStore: ActionBindingStore
    ) -> [PreferencesSearchEntry] {
        entries {
            PreferencesSearchCatalog.buildEntries(
                coordinator: coordinator,
                customizationManager: customizationManager,
                aiManager: aiManager,
                bindingStore: bindingStore
            )
        }
    }
}

@MainActor
enum PreferencesSearchCatalog {
    static func buildEntries(
        coordinator: ActionCoordinator,
        customizationManager: ActionCustomizationManager,
        aiManager: AIServiceManager,
        bindingStore: ActionBindingStore
    ) -> [PreferencesSearchEntry] {
        var entries = SettingsPage.systemPages.map { page in
            PreferencesSearchEntry.page(
                id: "page:\(page.id)",
                title: page.staticTitle ?? page.id,
                breadcrumb: String(localized: "Settings"),
                aliases: [englishTitle(for: page)] + page.searchKeywords,
                path: [page]
            )
        }

        let generalControls: [(String, String)] = [
            (GeneralSearchTarget.appearAutomatically, "Appear Automatically"),
            (GeneralSearchTarget.holdMouseToTrigger, "Hold Mouse to Trigger"),
            (GeneralSearchTarget.doubleTapModifier, "Popup Bar"),
            (GeneralSearchTarget.commandPalette, "Command Palette"),
            (GeneralSearchTarget.captureText, "Capture Text"),
            (GeneralSearchTarget.captureTextAutoCopy, "Copy to Clipboard Automatically"),
            (GeneralSearchTarget.pasteLastResult, "Paste Last Result"),
            (GeneralSearchTarget.saveLocation, "Save Location"),
            (GeneralSearchTarget.browser, "Browser"),
            (GeneralSearchTarget.playActionSound, "Play Sound"),
            (GeneralSearchTarget.showMenuBarIcon, "Show Menu Bar Icon"),
            (GeneralSearchTarget.showCommandPalette, "Show Command Palette"),
            (GeneralSearchTarget.startAtLogin, "Start at Login"),
            (GeneralSearchTarget.accessibilityAccess, PermissionCopy.accessTitleKey),
            (GeneralSearchTarget.screenRecordingAccess, "Screen Recording Access")
        ]
        entries.append(contentsOf: generalControls.map { control in
            let extraAliases: [String] = switch control.0 {
            case GeneralSearchTarget.browser:
                ["Links", "Open Links In", "Default Browser"]
            case GeneralSearchTarget.doubleTapModifier:
                ["Double-Tap", "Double-Tap Key", "Double-Tap Modifier", "Shortcut"]
            case GeneralSearchTarget.pasteLastResult:
                ["Last Result", "Shortcut", "Hotkey", "Paste"]
            default:
                []
            }
            return .generalControl(
                id: control.0,
                title: String(localized: String.LocalizationValue(control.1)),
                aliases: [control.1] + extraAliases
            )
        })

        let actions = coordinator.actions
        let packageInfos = InstalledExtensionInfo.all(from: actions)
        let packageNames = Dictionary(uniqueKeysWithValues: packageInfos.map { ($0.packageID, $0.name) })
        let groupIDs = Set(coordinator.actionGroupDefs.map(\.id))
        var seenPresetIDs = Set<String>()

        for action in actions {
            if ActionIdentity.isAIPreset(action) {
                if let preset = aiManager.preset(forActionID: action.id) {
                    seenPresetIDs.insert(preset.id)
                    appendPreset(
                        preset,
                        customizationManager: customizationManager,
                        bindingStore: bindingStore,
                        to: &entries
                    )
                }
                continue
            }
            if action.chrome.launchesAI { continue }
            if groupIDs.contains(action.id), let group = coordinator.actionGroupDefs.first(where: { $0.id == action.id }) {
                let alias = ActionSearchMatcher.alias(for: action.id, bindingStore: bindingStore)
                entries.append(.page(
                    id: "custom-group:\(group.id)",
                    title: ActionSearchMatcher.presentedTitle(for: action, customization: customizationManager),
                    breadcrumb: String(localized: "Actions"),
                    aliases: [alias].compactMap { $0 },
                    path: [.customize, .action(id: action.id)],
                    section: .actions
                ))
                continue
            }

            let packageID = ActionIdentity.extensionPackageID(of: action)
            let packageName = packageID.flatMap { packageNames[$0] }
            if case .extensionPkg = action.chrome.source,
               action.chrome.popupBehavior == .showSubActions {
                guard let packageID else { continue }
                entries.append(.page(
                    id: "extension-package:\(packageID)",
                    title: packageName ?? action.title,
                    breadcrumb: String(localized: "Extensions"),
                    aliases: [ActionSearchMatcher.alias(for: action.id, bindingStore: bindingStore)].compactMap { $0 },
                    path: SettingsDestination.path(forPackage: packageID),
                    section: .actions
                ))
                continue
            }
            if action is GatedExtensionAction, let packageID {
                entries.append(.page(
                    id: "extension-package:\(packageID)",
                    title: packageName ?? action.title,
                    breadcrumb: String(localized: "Extensions"),
                    aliases: [ActionSearchMatcher.alias(for: action.id, bindingStore: bindingStore)].compactMap { $0 },
                    path: SettingsDestination.path(forPackage: packageID),
                    section: .actions
                ))
                continue
            }

            let presentedTitle = ActionSearchMatcher.presentedTitle(for: action, customization: customizationManager)
            let alias = ActionSearchMatcher.alias(for: action.id, bindingStore: bindingStore)
            entries.append(.page(
                id: "action:\(action.id)",
                title: presentedTitle,
                breadcrumb: packageName.map { "\(String(localized: "Extensions")) › \($0)" }
                    ?? String(localized: "Actions"),
                aliases: [alias].compactMap { $0 },
                path: SettingsDestination.path(for: action),
                section: .actions
            ))
        }

        for preset in aiManager.presets where !seenPresetIDs.contains(preset.id) {
            appendPreset(
                preset,
                customizationManager: customizationManager,
                bindingStore: bindingStore,
                to: &entries
            )
        }
        return entries
    }

    private static func appendPreset(
        _ preset: AIActionPreset,
        customizationManager: ActionCustomizationManager,
        bindingStore: ActionBindingStore,
        to entries: inout [PreferencesSearchEntry]
    ) {
        let actionID = "ai.preset.\(preset.id)"
        entries.append(.page(
            id: "ai-preset:\(preset.id)",
            title: customizationManager.displayTitle(for: AIAction(presetID: preset.id, title: preset.title)),
            breadcrumb: String(localized: "AI"),
            aliases: [ActionSearchMatcher.alias(for: actionID, bindingStore: bindingStore)].compactMap { $0 },
            path: [.ai, .aiPreset(id: preset.id)],
            section: .actions
        ))
    }

    private static func englishTitle(for page: SettingsPage) -> String {
        switch page {
        case .general: return "General"
        case .appearance: return "Customize"
        case .customize: return "Actions"
        case .ai: return "AI"
        case .appRules: return "Rules"
        case .store: return "Store"
        case .about: return "About"
        default: return page.id
        }
    }
}
