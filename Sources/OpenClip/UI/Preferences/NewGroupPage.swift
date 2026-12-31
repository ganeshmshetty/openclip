// NewGroupPage.swift
// OpenClip
//
// Creating a custom action group as a page of the Settings window, seeded with whatever actions
// were selected in the Actions list when it was opened.
import SwiftUI
import Core

@MainActor
public struct NewGroupPage: View {
    let memberActionIDs: [String]
    @ObservedObject private var router = SettingsRouter.shared
    @ObservedObject private var coordinator = ActionCoordinator.shared
    @ObservedObject private var customizationManager = ActionCustomizationManager.shared
    @State private var title: String = ""
    @State private var iconName: String = "folder"

    public init(memberActionIDs: [String]) {
        self.memberActionIDs = memberActionIDs
    }

    private var members: [any Action] {
        memberActionIDs.compactMap { id in coordinator.actions.first(where: { $0.id == id }) }
    }

    public var body: some View {
        SettingsEditorPage {
            VStack(alignment: .leading, spacing: 14) {
                SettingsCard {
                    HStack(alignment: .center, spacing: 14) {
                        HeroIconPickerButton(
                            selectedSymbol: $iconName,
                            previewIcon: ActionIcon.resolve(from: iconName.isEmpty ? "folder" : iconName),
                            iconSize: 16
                        )

                        VStack(alignment: .leading, spacing: 6) {
                            TextField("Group Name", text: $title)
                                .font(.system(size: 13, weight: .medium))
                                .textFieldStyle(.roundedBorder)
                            Text("Shown in the popup bar; its actions open in a second row.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("MEMBERS")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)

                    SettingsCard {
                        if members.isEmpty {
                            Text("Empty group. Drag actions into this group in the actions list.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(members.enumerated()), id: \.element.id) { index, action in
                                    if index > 0 {
                                        Divider().padding(.horizontal, 12)
                                    }
                                    let presentation = customizationManager.presented(action, surface: .table)
                                    HStack(spacing: 10) {
                                        ActionIconView(icon: presentation.icon, size: 14)
                                            .frame(width: 20, height: 20)
                                            .foregroundStyle(.secondary)
                                        Text(presentation.title)
                                            .font(.system(size: 13))
                                        Spacer()
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                }
                            }
                        }
                    }

                    Text(memberCountText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                }
            }
        } footer: {
            SettingsFooterBar(
                primaryTitle: "Create",
                onCancel: { router.pop() },
                onPrimary: {
                    let trimmed = title.trimmingCharacters(in: .whitespaces)
                    ActionCoordinator.shared.createGroup(
                        title: trimmed.isEmpty ? defaultTitle : trimmed,
                        iconName: iconName,
                        memberActionIDs: memberActionIDs
                    )
                    router.pop()
                }
            )
        }
        .onAppear {
            if title.isEmpty { title = defaultTitle }
        }
    }

    /// A name for a group created without one, kept distinct from the groups that already exist.
    private var defaultTitle: String {
        ActionsOutlineCoordinator.uniqueGroupTitle(
            base: String(localized: "New Group"),
            numbered: { String(localized: "New Group \($0)") },
            existing: coordinator.actionGroupDefs.map(\.title)
        )
    }

    private var memberCountText: String {
        if memberActionIDs.isEmpty {
            return String(localized: "No actions yet. Drag actions into this group in the Actions list.")
        }
        return String(localized: "\(memberActionIDs.count) actions will be grouped.")
    }
}
