// NewCustomActionPage.swift
// OpenClip
//
// Creating a custom action (Open URL, Text Snippet, Shell Script, JavaScript) as a page of the
// Settings window. Newly created actions are saved as first-class CustomAction models in
// SettingsStore and registered via ActionCoordinator.
import SwiftUI
import Core

@MainActor
public struct NewCustomActionPage: View {
    @ObservedObject private var router = SettingsRouter.shared

    @State private var customTitle: String = ""
    @State private var iconSymbol: String = "plus"
    private let initialIconSymbol: String = "plus"
    @State private var displayMode: Int = 0 // 0 = Show Icon, 1 = Show Text, 2 = Both
    @State private var draft: CustomActionDraft
    /// True when opened from a quick-create card that already picked the kind.
    @State private var locksKind: Bool

    public init(initialKind: String? = nil) {
        let kind = CustomActionKind(initialKind: initialKind)
        _draft = State(initialValue: CustomActionDraft.newActionDefault(kind: kind))
        _locksKind = State(initialValue: initialKind != nil)
        _iconSymbol = State(initialValue: kind.defaultIconSymbol)
    }

    public var body: some View {
        SettingsEditorPage {
            VStack(alignment: .leading, spacing: 14) {
                SettingsCard {
                    ActionAppearanceFields(
                        title: $customTitle,
                        displayTextFallback: String(localized: "Custom Action"),
                        iconSymbol: $iconSymbol,
                        initialIconSymbol: initialIconSymbol,
                        baseIcon: nil,
                        displayMode: $displayMode
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("EXECUTION LOGIC")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)

                    SettingsCard {
                        CustomActionLogicForm(
                            draft: $draft,
                            showTypePicker: !locksKind,
                            showHints: true
                        )
                    }
                }
            }
        } footer: {
            SettingsFooterBar(
                primaryTitle: "Add Action",
                primaryDisabled: customTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                onCancel: { router.pop() },
                onPrimary: addAction
            )
        }
    }

    private func addAction() {
        let trimmedTitle = customTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return }

        let id = "custom.\(UUID().uuidString.prefix(8).lowercased())"
        let resolvedIcon = iconSymbol.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "plus" : iconSymbol
        let newAction = CustomAction(
            id: id,
            title: trimmedTitle,
            iconName: resolvedIcon,
            type: draft.makeCustomActionType()
        )

        ActionCoordinator.shared.saveCustomAction(newAction)

        let selectedDisplay = BarDisplayPicker.barDisplay(forTag: displayMode)
        if selectedDisplay != .icon {
            ActionCustomizationManager.shared.setOverride(
                for: id,
                title: nil,
                symbol: nil,
                text: selectedDisplay == .title ? trimmedTitle : nil,
                barDisplay: selectedDisplay
            )
        }

        router.pop()
    }
}
