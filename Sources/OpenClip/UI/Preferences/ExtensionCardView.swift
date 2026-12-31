// ExtensionCardView.swift
// OpenClip
//
// Store list row for one extension listing.
import SwiftUI
import Core

struct ExtensionCardView: View {
    let item: ExtensionItem
    let isFeaturedExplicit: Bool?
    let isInstalled: Bool
    let hasUpdate: Bool
    let onOpenDetails: (() -> Void)?

    init(
        item: ExtensionItem,
        isFeatured: Bool? = nil,
        isInstalled: Bool = false,
        hasUpdate: Bool = false,
        onOpenDetails: (() -> Void)? = nil
    ) {
        self.item = item
        self.isFeaturedExplicit = isFeatured
        self.isInstalled = isInstalled
        self.hasUpdate = hasUpdate
        self.onOpenDetails = onOpenDetails
    }

    @ObservedObject private var updateManager = ExtensionUpdateManager.shared
    @State private var isInstalling = false
    @State private var isUninstalling = false
    @State private var installError: String? = nil
    @State private var isHovering = false

    private var isUpdating: Bool {
        ExtensionInstallActions.isUpdating(packageID: item.id, in: updateManager.updatingPackageIDs)
    }

    private var isFeatured: Bool {
        isFeaturedExplicit ?? ExtensionsStoreViewModel.isFeatured(item)
    }

    /// Byline, downloads and date; the last two are what the Store sorts by.
    private var metadataLine: String {
        var parts: [String] = []
        if !item.author.isEmpty {
            parts.append(item.author)
        }
        if item.downloadCount == 1 {
            parts.append(String(localized: "\(ExtensionMetrics.formattedDownloads(item.downloadCount)) download"))
        } else if item.downloadCount > 1 {
            parts.append(String(localized: "\(ExtensionMetrics.formattedDownloads(item.downloadCount)) downloads"))
        }
        // Prefer the stable first-added date; fall back to the last-release date for older snapshots.
        if let added = item.addedDate ?? item.publishedDate {
            parts.append(String(localized: "Added \(added.formatted(.dateTime.day().month(.abbreviated).year()))"))
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Button {
                onOpenDetails?()
            } label: {
                HStack(alignment: .center, spacing: 14) {
                    ExtensionItemIcon(
                        item: item,
                        glyphSize: 20,
                        symbolSize: 18,
                        frameSize: 32,
                        fallback: .letterTile(cornerRadius: 6, fontSize: 13)
                    )
                    .background(Color.primary.opacity(0.06))
                    .cornerRadius(7)

                    // Three levels: name (scanned), description (read), byline and downloads (secondary).
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(item.name)
                                .font(.body.weight(.semibold))
                                .lineLimit(1)

                            if isFeatured {
                                Image(systemName: "rosette")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(.accentColor)
                                    .help(String(localized: "Featured"))
                                    .accessibilityLabel(String(localized: "Featured"))
                            }
                        }

                        if let err = installError {
                            Text("⚠︎ \(err)")
                                .font(.callout)
                                .foregroundStyle(.red)
                                .lineLimit(1)
                        } else {
                            Text(item.description)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        if !metadataLine.isEmpty {
                            Text(metadataLine)
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 12)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(onOpenDetails == nil)

            HStack(spacing: 8) {
                if hasUpdate {
                    if #available(macOS 26.0, *) {
                        Button(action: performUpdate) {
                            Label(isUpdating ? String(localized: "Updating…") : String(localized: "Update"), systemImage: "arrow.down.circle")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(SettingsDesignTokens.glassButtonBlue)
                                .padding(.horizontal, 8)
                                .frame(height: 24)
                        }
                        .buttonStyle(.plain)
                        .background(.ultraThinMaterial, in: .capsule)
                        .glassEffect(.regular.tint(SettingsDesignTokens.glassButtonBlue.opacity(0.18)).interactive(), in: .capsule)
                        .contentShape(Capsule())
                        .disabled(isUpdating || updateManager.isUpdatingAll)
                    } else {
                        Button(action: performUpdate) {
                            Label(isUpdating ? String(localized: "Updating…") : String(localized: "Update"), systemImage: "arrow.down.circle")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(isUpdating || updateManager.isUpdatingAll)
                    }
                }

                StoreActionButton(
                    item: item,
                    isInstalled: isInstalled,
                    isInstalling: isInstalling,
                    isUninstalling: isUninstalling,
                    onInstall: {
                        performInstall()
                    },
                    onUninstall: {
                        performUninstall()
                    }
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isHovering && onOpenDetails != nil ? SettingsDesignTokens.hoveredRowBackground : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            guard onOpenDetails != nil else { return }
            isHovering = hovering
        }
        .animation(.easeInOut(duration: 0.12), value: isHovering)
    }

    private func performInstall() {
        Task {
            do {
                _ = try await ExtensionInstallActions.install(item: item, requireMinSpinner: true) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isInstalling = true
                    }
                    installError = nil
                }
            } catch {
                installError = error.localizedDescription
            }
            withAnimation(.easeInOut(duration: 0.2)) {
                isInstalling = false
            }
        }
    }

    private func performUpdate() {
        installError = nil
        Task {
            do {
                try await ExtensionInstallActions.update(item: item)
            } catch {
                installError = error.localizedDescription
            }
        }
    }

    private func performUninstall() {
        withAnimation(.easeInOut(duration: 0.2)) {
            isUninstalling = true
        }
        installError = nil
        Task {
            let startTime = Date()
            do {
                try await ExtensionManager.shared.uninstallExtension(actionID: item.id)
            } catch {
                installError = error.localizedDescription
                Log.extensions.error("Failed to uninstall extension '\(self.item.id, privacy: .public)': \(error.localizedDescription)")
            }
            let elapsed = Date().timeIntervalSince(startTime)
            if elapsed < 0.3 {
                try? await Task.sleep(nanoseconds: UInt64((0.3 - elapsed) * 1_000_000_000))
            }
            withAnimation(.easeInOut(duration: 0.2)) {
                isUninstalling = false
            }
            NotificationCenter.default.post(name: .openClipExtensionsDidChange, object: nil)
        }
    }
}

// MARK: - Store Action Button

private struct StoreActionButton: View {
    let item: ExtensionItem
    let isInstalled: Bool
    let isInstalling: Bool
    let isUninstalling: Bool
    let onInstall: () -> Void
    let onUninstall: () -> Void

    private var isLoading: Bool {
        isInstalling || isUninstalling
    }

    var body: some View {
        if #available(macOS 26.0, *) {
            Group {
                if isInstalled {
                    Button {
                        onUninstall()
                    } label: {
                        ZStack {
                            if isUninstalling {
                                PopupSpinnerView(size: 12, color: SettingsDesignTokens.glassButtonRed, lineWidth: 1.8)
                                    .transition(.opacity)
                            } else {
                                Image(systemName: "trash")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(SettingsDesignTokens.glassButtonRed)
                                    .transition(.opacity)
                            }
                        }
                        .frame(width: 28, height: 28)
                        .settingsGlassCircle(tint: SettingsDesignTokens.glassButtonRed.opacity(0.14), interactive: true)
                    }
                    .buttonStyle(.plain)
                    .contentShape(Circle())
                    .help(String(localized: "Remove \(item.name)"))
                    .accessibilityLabel(String(localized: "Remove \(item.name)"))
                } else {
                    Button {
                        onInstall()
                    } label: {
                        ZStack {
                            if isInstalling {
                                PopupSpinnerView(size: 12, color: .white, lineWidth: 1.8)
                                    .transition(.opacity)
                            } else {
                                Image(systemName: "arrow.down.to.line")
                                    .font(.system(size: 11.5, weight: .bold))
                                    .foregroundStyle(.white)
                                    .transition(.opacity)
                            }
                        }
                        .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .background(Color.accentColor.opacity(0.85), in: Circle())
                    .background(.ultraThinMaterial, in: Circle())
                    .glassEffect(.regular.tint(Color.accentColor.opacity(0.35)).interactive(), in: Circle())
                    .contentShape(Circle())
                    .help(String(localized: "Install \(item.name)"))
                    .accessibilityLabel(String(localized: "Install \(item.name)"))
                }
            }
            .disabled(isLoading)
            .animation(.easeInOut(duration: 0.2), value: isInstalled)
            .animation(.easeInOut(duration: 0.2), value: isLoading)
        } else {
            Button {
                if isInstalled {
                    onUninstall()
                } else {
                    onInstall()
                }
            } label: {
                ZStack {
                    if isInstalling {
                        PopupSpinnerView(size: 12, color: .white, lineWidth: 1.8)
                            .transition(.opacity)
                    } else if isUninstalling {
                        PopupSpinnerView(size: 12, color: SettingsDesignTokens.glassButtonRed, lineWidth: 1.8)
                            .transition(.opacity)
                    } else if isInstalled {
                        Image(systemName: "trash")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(SettingsDesignTokens.glassButtonRed)
                            .transition(.opacity)
                    } else {
                        Image(systemName: "arrow.down.to.line")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(.white)
                            .transition(.opacity)
                    }
                }
                .frame(width: 28, height: 28)
                .background(
                    Circle()
                        .fill(isInstalled ? SettingsDesignTokens.glassButtonRed.opacity(0.12) : Color.accentColor)
                )
            }
            .buttonStyle(StoreActionButtonStyle())
            .disabled(isLoading)
            .animation(.easeInOut(duration: 0.2), value: isInstalled)
            .animation(.easeInOut(duration: 0.2), value: isLoading)
            .help(isInstalled ? String(localized: "Remove \(item.name)") : String(localized: "Install \(item.name)"))
            .accessibilityLabel(isInstalled ? String(localized: "Remove \(item.name)") : String(localized: "Install \(item.name)"))
        }
    }
}

// MARK: - Store Action Button Style

private struct StoreActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.75 : 1.0)
    }
}
