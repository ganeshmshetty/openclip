// ActionToggleListPopover.swift
// OpenClip
//
// Shared popover list for toggling per-action boolean preferences backed by a disabled-ID set.
import SwiftUI
import Core

@MainActor
struct ActionToggleListPopover: View {
    struct Item: Identifiable {
        let id: String
        let title: String
        let icon: ActionIcon
        var isToggleDisabled: Bool = false
        var disabledHelp: String = ""
        var titleHelp: String = ""
        let toggleAccessibilityLabel: String
    }

    let title: String
    let emptyText: String
    let items: [Item]
    @Binding var disabledIDs: Set<String>
    var width: CGFloat = 280
    var maxListHeight: CGFloat = 240
    var showSearch: Bool = false
    var showSelectAll: Bool = false

    @State private var query = ""

    private var visibleItems: [Item] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard showSearch, !needle.isEmpty else { return items }
        return items.filter { $0.title.localizedCaseInsensitiveContains(needle) }
    }

    private var allVisibleSelected: Bool {
        !visibleItems.isEmpty && visibleItems.allSatisfy { !disabledIDs.contains($0.id) }
    }

    private var listHeight: CGFloat {
        min(max(CGFloat(visibleItems.count) * 32, 32), maxListHeight)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SettingsDesignTokens.rowTitleColor)
                if showSelectAll {
                    Spacer(minLength: 8)
                    Button(allVisibleSelected ? String(localized: "Clear") : String(localized: "Select All")) {
                        toggleAllVisible()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .disabled(visibleItems.isEmpty)
                }
            }

            if showSearch {
                TextField(String(localized: "Search actions"), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
            }

            Divider()

            if visibleItems.isEmpty {
                Text(emptyText)
                    .font(.caption)
                    .foregroundStyle(SettingsDesignTokens.secondaryText)
                    .padding(.vertical, 8)
            } else {
                ScrollView(.vertical) {
                    VStack(spacing: 8) {
                        ForEach(visibleItems) { item in
                            rowView(item)
                        }
                    }
                    .padding(.trailing, 4)
                }
                .frame(height: listHeight)
                .scrollIndicators(.automatic)
            }
        }
        .padding(14)
        .frame(width: width)
    }

    private func toggleAllVisible() {
        var updated = disabledIDs
        if allVisibleSelected {
            visibleItems.forEach { updated.insert($0.id) }
        } else {
            visibleItems.forEach { updated.remove($0.id) }
        }
        disabledIDs = updated
    }

    private func rowView(_ item: Item) -> some View {
        let isOn = Binding<Bool>(
            get: { !disabledIDs.contains(item.id) },
            set: { enabled in
                var updated = disabledIDs
                if enabled { updated.remove(item.id) } else { updated.insert(item.id) }
                disabledIDs = updated
            }
        )
        return HStack(alignment: .center, spacing: 10) {
            ActionIconView(icon: item.icon, size: 15)
                .frame(width: 18, height: 18, alignment: .center)
                .foregroundStyle(.secondary)

            Text(item.title)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(SettingsDesignTokens.rowTitleColor)
                .lineLimit(1)
                .help(item.titleHelp)

            Spacer(minLength: 8)

            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(item.isToggleDisabled)
                .help(item.isToggleDisabled ? item.disabledHelp : "")
                .accessibilityLabel(item.toggleAccessibilityLabel)
        }
        .opacity(item.isToggleDisabled ? 0.65 : 1)
    }
}
