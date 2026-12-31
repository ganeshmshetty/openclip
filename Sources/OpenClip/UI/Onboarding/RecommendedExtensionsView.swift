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

    private var isInstalled: Bool {
        ExtensionInstallActions.isInstalled(packageID: item.id, in: coordinator.actions)
    }

    var body: some View {
        HStack(spacing: 10) {
            ExtensionItemIcon(
                item: item,
                glyphSize: 16,
                symbolSize: 14,
                frameSize: 28,
                remoteTint: .primary.opacity(0.9),
                symbolTint: .primary.opacity(0.9),
                fallback: .letterTile(cornerRadius: 8, fontSize: 12)
            )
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
        Task {
            do {
                _ = try await ExtensionInstallActions.install(item: item) {
                    isInstalling = true
                    installError = nil
                }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sweep = false

    var body: some View {
        VStack(spacing: 9) {
            ForEach(0..<4, id: \.self) { _ in
                ExtensionSkeletonRow(style: .compact)
            }
        }
        .overlay {
            if !reduceMotion {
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
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) { sweep = true }
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                sweep = false
            } else {
                withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) { sweep = true }
            }
        }
        .accessibilityLabel(String(localized: "Loading extensions"))
    }
}
