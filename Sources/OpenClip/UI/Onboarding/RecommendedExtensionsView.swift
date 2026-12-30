// RecommendedExtensionsView.swift
// OpenClip
//
// Compact "recommended extensions" picker used by the first-launch onboarding flow.
// Shows the store's top extensions in card-based rows with live Install/Remove buttons.
import SwiftUI
import Core

@MainActor
public struct RecommendedExtensionsView: View {
    /// Curated featured extensions in priority order
    private static var curatedRecommendedIDs: [String] {
        ExtensionsStoreViewModel.curatedFeaturedIDs
    }

    @StateObject private var viewModel = ExtensionsStoreViewModel()
    @ObservedObject private var coordinator = ActionCoordinator.shared

    public init() {}

    private var recommended: [ExtensionItem] {
        if !viewModel.featuredItems.isEmpty {
            return Array(viewModel.featuredItems.prefix(4))
        }
        if !viewModel.extensions.isEmpty {
            let byID = Dictionary(viewModel.extensions.map { ($0.id.lowercased(), $0) },
                                  uniquingKeysWith: { first, _ in first })
            let curated = Self.curatedRecommendedIDs.compactMap { byID[$0.lowercased()] }
            var chosen = Set(curated.map { $0.id.lowercased() })
            let rest = viewModel.extensions
                .filter { chosen.insert($0.id.lowercased()).inserted }
                .sorted { $0.downloadCount > $1.downloadCount }
            return Array((curated + rest).prefix(4))
        }
        return []
    }

    public var body: some View {
        Group {
            if viewModel.isLoading && recommended.isEmpty {
                ExtensionsSkeletonList()
            } else if recommended.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "wifi.slash")
                        .font(.system(size: 24))
                        .foregroundColor(.secondary)
                    Text(String(localized: "No Internet Connection"))
                        .font(.headline)
                        .foregroundColor(.primary)
                    Text(String(localized: "Unable to load extension recommendations without an active network connection."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: 100)
                .padding(.vertical, 12)
            } else {
                VStack(spacing: 9) {
                    ForEach(recommended) { item in
                        RecommendedExtensionRow(item: item)
                    }
                }
            }
        }
        .task {
            await viewModel.loadAll()
        }
    }
}

@MainActor
private struct RecommendedExtensionRow: View {
    let item: ExtensionItem
    @ObservedObject private var coordinator = ActionCoordinator.shared
    @State private var isInstalling = false
    @State private var installError: String? = nil

    private var matchingInstalledAction: (any Action)? {
        coordinator.actions.first { action in
            let actID = action.id.lowercased()
            let itemID = item.id.lowercased()
            return actID == itemID || actID.hasPrefix(itemID + ".")
        }
    }

    private var isInstalled: Bool {
        matchingInstalledAction != nil
    }

    private var bareSymbolName: String {
        var icon = item.icon
        if icon.hasPrefix("symbol:") { icon = String(icon.dropFirst("symbol:".count)) }
        let lowered = icon.lowercased()
        guard !icon.isEmpty
            && !lowered.hasSuffix(".svg")
            && !lowered.hasSuffix(".png")
            && !icon.contains("/")
            && !icon.contains(":") else { return "puzzlepiece.extension" }
        return icon
    }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                if let urlString = item.iconURL, let url = URL(string: urlString) {
                    RemoteTemplateIcon(url: url)
                        .frame(width: 16, height: 16)
                        .foregroundColor(.primary.opacity(0.9))
                } else {
                    Image(systemName: bareSymbolName)
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: 14))
                        .foregroundColor(.primary.opacity(0.9))
                }
            }
            .frame(width: 28, height: 28)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
            )

            Text(item.name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.primary)
                .lineLimit(1)

            Spacer(minLength: 4)

            if let err = installError {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundColor(.red)
                    .help(err)
            }

            if isInstalled {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundColor(.green)
                    .frame(width: 20, height: 20)
                    .accessibilityLabel(String(localized: "Installed"))
            } else {
                Button {
                    installExtension()
                } label: {
                    if isInstalling {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 20, height: 20)
                    } else {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 18))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.accentColor)
                            .frame(width: 20, height: 20)
                    }
                }
                .buttonStyle(.plain)
                .contentShape(Circle())
                .help(String(localized: "Install"))
                .accessibilityLabel(String(localized: "Install"))
                .disabled(isInstalling)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .help(item.description)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(SettingsDesignTokens.sectionCardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(SettingsDesignTokens.sectionCardBorder, lineWidth: 1)
        )
    }

    private func installExtension() {
        guard let url = URL(string: item.downloadURL) else {
            installError = String(localized: "Invalid download URL.")
            return
        }
        guard RemoteExtensionInstaller.shared.confirmInstall(name: item.name, packageID: item.id, downloadURL: url) else {
            return
        }
        isInstalling = true
        installError = nil
        Task {
            do {
                ExtensionManager.shared.prepareInstall(source: "store", packageID: item.id)
                _ = try await RemoteExtensionInstaller.shared.installFromRemoteURL(
                    url,
                    extensionID: item.id,
                    expectedSHA256: item.sha256,
                    requireChecksum: true
                )
                await ExtensionUpdateManager.shared.checkForUpdates()
                NotificationCenter.default.post(name: .openClipExtensionsDidChange, object: nil)
            } catch {
                installError = error.localizedDescription
            }
            isInstalling = false
        }
    }
}


// MARK: - Loading skeleton

/// Placeholder rows shown while the catalog loads: same size and spacing as the real rows, with a
/// soft highlight sweeping across, so the list doesn't jump when the content arrives.
private struct ExtensionsSkeletonList: View {
    @State private var sweep = false

    var body: some View {
        VStack(spacing: 9) {
            ForEach(0..<4, id: \.self) { _ in skeletonRow }
        }
        .overlay {
            GeometryReader { geo in
                LinearGradient(
                    colors: [.clear, Color.white.opacity(0.14), .clear],
                    startPoint: .leading, endPoint: .trailing
                )
                .frame(width: geo.size.width * 0.4)
                .offset(x: sweep ? geo.size.width : -geo.size.width * 0.4)
            }
            .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onAppear {
            withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) { sweep = true }
        }
        .accessibilityLabel(String(localized: "Loading extensions"))
    }

    private var skeletonRow: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.10))
                .frame(width: 28, height: 28)
            Capsule().fill(Color.primary.opacity(0.12)).frame(width: 96, height: 10)
            Spacer(minLength: 4)
            Circle().fill(Color.primary.opacity(0.10)).frame(width: 18, height: 18)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(SettingsDesignTokens.sectionCardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(SettingsDesignTokens.sectionCardBorder, lineWidth: 1)
        )
    }
}
