// ActionSoundPopoverView.swift
// OpenClip
//
// Mini popover for choosing which actions play the sound when they finish.
import SwiftUI
import Core

@MainActor
struct ActionSoundPopoverView: View {
    @Setting(SettingKey.actionSoundDisabledActionIDs) private var disabledIDs
    @ObservedObject private var coordinator = ActionCoordinator.shared
    @ObservedObject private var customizationManager = ActionCustomizationManager.shared

    private var items: [ActionToggleListPopover.Item] {
        coordinator.actions.map { action in
            let presentation = customizationManager.presented(action, surface: .table)
            return ActionToggleListPopover.Item(
                id: action.id,
                title: presentation.title,
                icon: presentation.icon,
                toggleAccessibilityLabel: String(localized: "Play sound for \(presentation.title)")
            )
        }
    }

    var body: some View {
        ActionToggleListPopover(
            title: String(localized: "Play Sound When Finished"),
            emptyText: String(localized: "No matching actions."),
            items: items,
            disabledIDs: $disabledIDs,
            width: 300,
            maxListHeight: 260,
            showSearch: true,
            showSelectAll: true
        )
    }
}
