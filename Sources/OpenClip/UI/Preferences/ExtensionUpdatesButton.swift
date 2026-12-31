// ExtensionUpdatesButton.swift
// OpenClip
//
// Toolbar button for the Store and Actions pages: an icon-only trigger that expands into a
// scrollable list of every extension with an available update, with per-extension Update buttons
// and one Update All action for the whole list.

import SwiftUI
import Core

@MainActor
struct ExtensionUpdatesButton: View {
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(SettingsDesignTokens.navPillForeground)
                .frame(width: 28, height: 28)
                .settingsGlassCircle()
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(String(localized: "Extension Updates"))
        .accessibilityLabel(String(localized: "Extension Updates"))
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            ExtensionUpdatesPopover()
        }
    }
}

@MainActor
private struct ExtensionUpdatesPopover: View {
    @ObservedObject private var updateManager = ExtensionUpdateManager.shared
    @ObservedObject private var coordinator = ActionCoordinator.shared
    @ObservedObject private var router = SettingsRouter.shared

    private let listWidth: CGFloat = 360
    private let rowHeight: CGFloat = 52
    private let maxListHeight: CGFloat = 260

    var body: some View {
        let extensions = updateManager.updatableExtensions
        VStack(alignment: .leading, spacing: 0) {
            header(count: extensions.count)
            Divider()
            if extensions.isEmpty {
                emptyState
            } else {
                extensionList(extensions)
            }
        }
        .frame(width: listWidth)
    }

    private func header(count: Int) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "Extension Updates"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SettingsDesignTokens.rowTitleColor)

                if count > 0 {
                    Text("\(count) updates available")
                        .font(.system(size: 11))
                        .foregroundStyle(SettingsDesignTokens.secondaryText)
                }
            }

            Spacer(minLength: 8)

            if count > 0 {
                Button {
                    updateAll()
                } label: {
                    if updateManager.isUpdatingAll {
                        HStack(spacing: 5) {
                            ProgressView()
                                .controlSize(.mini)
                            Text(String(localized: "Updating…"))
                        }
                    } else {
                        Text(String(localized: "Update All"))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(updateManager.isUpdatingAll || !updateManager.updatingPackageIDs.isEmpty)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            if updateManager.isChecking {
                ProgressView()
                    .controlSize(.small)
                Text(String(localized: "Checking…"))
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsDesignTokens.secondaryText)
            } else {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 24))
                    .foregroundStyle(.secondary)
                Text(String(localized: "All extensions are up to date."))
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsDesignTokens.secondaryText)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 22)
    }

    private func extensionList(_ extensions: [UpdatableExtension]) -> some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(Array(extensions.enumerated()), id: \.element.id) { index, extensionItem in
                    if index > 0 {
                        Divider()
                            .padding(.leading, 48)
                    }
                    ExtensionUpdateRow(
                        updatable: extensionItem,
                        installedInfo: InstalledExtensionInfo.info(for: extensionItem.packageID, in: coordinator.actions),
                        isUpdating: ExtensionInstallActions.isUpdating(packageID: extensionItem.packageID, in: updateManager.updatingPackageIDs),
                        isDisabled: updateManager.isUpdatingAll,
                        onUpdate: { update(packageID: extensionItem.packageID) }
                    )
                }
            }
        }
        .frame(height: listHeight(count: extensions.count))
        .scrollIndicators(.automatic)
    }

    private func listHeight(count: Int) -> CGFloat {
        min(max(CGFloat(count) * rowHeight, rowHeight), maxListHeight)
    }

    private func update(packageID: String) {
        let installedInfo = InstalledExtensionInfo.info(for: packageID, in: coordinator.actions)
        Task {
            do {
                if let installedInfo {
                    try await ExtensionInstallActions.update(installedInfo: installedInfo)
                } else {
                    try await ExtensionInstallActions.update(packageID: packageID)
                }
            } catch {
                router.notifyError(
                    title: String(localized: "Update Failed"),
                    message: error.localizedDescription
                )
            }
        }
    }

    private func updateAll() {
        Task {
            let result = await updateManager.updateAll()
            if !result.succeeded.isEmpty {
                NotificationCenter.default.post(name: .openClipExtensionsDidChange, object: nil)
            }
            if result.hasFailures {
                let message = result.failed
                    .sorted { $0.key < $1.key }
                    .map(\.value)
                    .joined(separator: "\n")
                router.notifyError(
                    title: String(localized: "Update Failed"),
                    message: message
                )
            }
        }
    }
}

@MainActor
private struct ExtensionUpdateRow: View {
    let updatable: UpdatableExtension
    let installedInfo: InstalledExtensionInfo?
    let isUpdating: Bool
    let isDisabled: Bool
    let onUpdate: () -> Void

    private var displayName: String {
        installedInfo?.name ?? updatable.name
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            icon
                .frame(width: 24, height: 24)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text(displayName)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(SettingsDesignTokens.rowTitleColor)
                    .lineLimit(1)

                Text(verbatim: "\(updatable.installedVersion) → \(updatable.availableVersion)")
                    .font(.system(size: 11))
                    .foregroundStyle(SettingsDesignTokens.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button {
                onUpdate()
            } label: {
                if isUpdating {
                    HStack(spacing: 4) {
                        ProgressView()
                            .controlSize(.mini)
                        Text(String(localized: "Updating…"))
                    }
                } else {
                    Text(String(localized: "Update"))
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isUpdating || isDisabled)
            .accessibilityLabel(String(localized: "Update \(displayName)"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minHeight: 52)
    }

    @ViewBuilder
    private var icon: some View {
        if let installedInfo {
            ActionIconView(icon: installedInfo.icon, size: 16)
        } else {
            Image(systemName: "puzzlepiece.extension")
                .font(.system(size: 14))
        }
    }
}
