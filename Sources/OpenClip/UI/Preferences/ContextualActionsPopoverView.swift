// ContextualActionsPopoverView.swift
// OpenClip
//
// Mini popover for configuring which detection-capable actions are allowed to be prioritized contextually.
import SwiftUI
import Core

@MainActor
struct ContextualActionsPopoverView: View {
    @Setting(SettingKey.disabledContextualActionIDs) private var disabledActionIDs
    @Setting(SettingKey.disabledActionIDs) private var globallyDisabledActionIDs
    @Setting(SettingKey.disabledPackages) private var disabledPackages
    @ObservedObject private var coordinator = ActionCoordinator.shared
    @ObservedObject private var customizationManager = ActionCustomizationManager.shared

    private var items: [ActionToggleListPopover.Item] {
        coordinator.actions.filter { $0.isContextual }.map { action in
            let presentation = customizationManager.presented(action, surface: .table)
            let isGloballyDisabled = globallyDisabledActionIDs.contains(action.id)
                || (ActionIdentity.extensionPackageID(of: action).map { disabledPackages.contains($0) } ?? false)
            return ActionToggleListPopover.Item(
                id: action.id,
                title: presentation.title,
                icon: presentation.icon,
                isToggleDisabled: isGloballyDisabled,
                disabledHelp: String(localized: "Off in Actions"),
                titleHelp: presentation.title,
                toggleAccessibilityLabel: String(format: String(localized: "Suggest %@ when it matches"), presentation.title)
            )
        }
    }

    var body: some View {
        ActionToggleListPopover(
            title: String(localized: "Suggestions"),
            emptyText: String(localized: "No actions can be suggested yet. Extensions can add them."),
            items: items,
            disabledIDs: $disabledActionIDs
        )
    }
}
