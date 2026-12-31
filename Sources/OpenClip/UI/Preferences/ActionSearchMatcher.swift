// ActionSearchMatcher.swift
// OpenClip
//
// Shared action-query normalization and matching used by the Customize outline and empty state.

import Core
import Foundation

enum ActionSearchMatcher {
    static func normalizedNeedle(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    @MainActor
    static func presentedTitle(for action: any Action, customization: ActionCustomizationManager) -> String {
        customization.presented(action, surface: .table).title
    }

    @MainActor
    static func alias(for actionID: String, bindingStore: ActionBindingStore = .shared) -> String? {
        bindingStore.alias(for: actionID)
    }

    @MainActor
    static func matches(
        _ action: any Action,
        needle: String,
        customization: ActionCustomizationManager,
        bindingStore: ActionBindingStore = .shared
    ) -> Bool {
        guard !needle.isEmpty else { return true }
        if presentedTitle(for: action, customization: customization).lowercased().contains(needle) {
            return true
        }
        if let alias = alias(for: action.id, bindingStore: bindingStore)?.lowercased(),
           alias.contains(needle) {
            return true
        }
        return action.keywords.contains { $0.lowercased().contains(needle) }
    }

    @MainActor
    static func matchesGroupTitle(_ title: String, needle: String) -> Bool {
        needle.isEmpty || title.lowercased().contains(needle)
    }
}
