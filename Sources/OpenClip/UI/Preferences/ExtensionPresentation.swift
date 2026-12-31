// ExtensionPresentation.swift
// OpenClip
//
// Shared presentation, formatting, install/update, and loading-skeleton helpers for Store,
// onboarding, and installed-extension surfaces.
import SwiftUI
import Core

enum ExtensionMetrics {
    static func formattedDownloads(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        } else if count >= 1_000 {
            let thousands = Double(count) / 1_000.0
            return thousands.truncatingRemainder(dividingBy: 1) == 0
                ? "\(Int(thousands))k"
                : String(format: "%.1fk", thousands)
        }
        return "\(count)"
    }
}

struct ExtensionItemIcon: View {
    enum FallbackStyle {
        case letterTile(cornerRadius: CGFloat = 6, fontSize: CGFloat? = nil)
        case letterText
    }

    let item: ExtensionItem
    var glyphSize: CGFloat = 18
    var symbolSize: CGFloat?
    var frameSize: CGFloat?
    var remoteTint: Color = .primary
    var symbolTint: Color = .accentColor
    var fallback: FallbackStyle = .letterTile()

    static func bareSymbolName(for rawIcon: String) -> String? {
        var icon = rawIcon
        if icon.hasPrefix("symbol:") {
            icon = String(icon.dropFirst("symbol:".count))
        }
        guard !icon.isEmpty else { return nil }
        let lowered = icon.lowercased()
        guard !lowered.hasSuffix(".svg")
            && !lowered.hasSuffix(".png")
            && !icon.contains("/")
            && !icon.contains(":") else { return nil }
        return icon
    }

    static func fallbackHue(for id: String) -> Double {
        var h = 0
        for b in id.utf8 { h = (h &* 31 &+ Int(b)) % 360 }
        return Double(max(h, 0)) / 360.0
    }

    private static func initial(for name: String) -> String {
        String(name.trimmingCharacters(in: .whitespaces).first.map(String.init) ?? "?")
    }

    var body: some View {
        let container = frameSize ?? glyphSize
        ZStack {
            if let urlString = item.iconURL, let url = URL(string: urlString) {
                RemoteTemplateIcon(url: url)
                    .frame(width: glyphSize, height: glyphSize)
                    .foregroundColor(remoteTint)
            } else if let symbolName = Self.bareSymbolName(for: item.icon) {
                ActionIconView(icon: .symbol(symbolName), size: symbolSize ?? glyphSize)
                    .foregroundColor(symbolTint)
            } else {
                fallbackView
            }
        }
        .frame(width: container, height: container)
    }

    @ViewBuilder
    private var fallbackView: some View {
        switch fallback {
        case .letterTile(let cornerRadius, let fontSize):
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(hue: Self.fallbackHue(for: item.id), saturation: 0.55, brightness: 0.75))
                Text(verbatim: Self.initial(for: item.name))
                    .font(.system(size: fontSize ?? glyphSize * 0.72, weight: .semibold))
                    .foregroundColor(.white)
            }
        case .letterText:
            Text(verbatim: Self.initial(for: item.name))
                .font(.system(size: glyphSize * 0.85, weight: .semibold))
                .foregroundColor(Color(hue: Self.fallbackHue(for: item.id), saturation: 0.62, brightness: 0.78))
        }
    }
}

@MainActor
enum ExtensionInstallActions {
    enum InstallOutcome: Equatable {
        case installed
        case cancelled
    }

    private static let minimumSpinnerDuration: TimeInterval = 0.3

    /// Lowercased package/action IDs and their dotted prefixes, computed once per list render.
    static func installedPackageIDs(in actions: [any Action]) -> Set<String> {
        var ids = Set<String>()
        for action in actions {
            let actionID = action.id.lowercased()
            ids.insert(actionID)
            if let packageID = ActionIdentity.extensionPackageID(of: action) {
                ids.insert(packageID.lowercased())
            }
            var prefix = ""
            for component in actionID.split(separator: ".") {
                prefix = prefix.isEmpty ? String(component) : "\(prefix).\(component)"
                ids.insert(prefix)
            }
        }
        return ids
    }

    static func isInstalled(packageID: String, in actions: [any Action]) -> Bool {
        let target = packageID.lowercased()
        return actions.contains { action in
            let actionID = action.id.lowercased()
            if actionID == target || actionID.hasPrefix(target + ".") { return true }
            if let registeredPackageID = ActionIdentity.extensionPackageID(of: action)?.lowercased(),
               registeredPackageID == target {
                return true
            }
            return false
        }
    }

    static func isUpdating(packageID: String, in updatingPackageIDs: Set<String>) -> Bool {
        updatingPackageIDs.contains { $0.caseInsensitiveCompare(packageID) == .orderedSame }
    }

    @discardableResult
    static func install(
        item: ExtensionItem,
        requireMinSpinner: Bool = false,
        onConfirmed: (@MainActor () -> Void)? = nil
    ) async throws -> InstallOutcome {
        guard let url = URL(string: item.downloadURL) else {
            throw NSError(
                domain: "ExtensionInstallActions",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "Invalid download URL.")]
            )
        }
        guard RemoteExtensionInstaller.shared.confirmInstall(name: item.name, packageID: item.id, downloadURL: url) else {
            return .cancelled
        }
        onConfirmed?()

        let startTime = Date()
        do {
            ExtensionManager.shared.prepareInstall(source: "store", packageID: item.id)
            _ = try await RemoteExtensionInstaller.shared.installFromRemoteURL(
                url,
                extensionID: item.id,
                expectedSHA256: item.sha256,
                requireChecksum: true
            )
            await ExtensionUpdateManager.shared.checkForUpdates()
            if requireMinSpinner {
                await ensureMinimumSpinnerDuration(since: startTime)
            }
            NotificationCenter.default.post(name: .openClipExtensionsDidChange, object: nil)
            return .installed
        } catch {
            if requireMinSpinner {
                await ensureMinimumSpinnerDuration(since: startTime)
            }
            throw error
        }
    }

    static func update(item: ExtensionItem? = nil, installedInfo: InstalledExtensionInfo? = nil) async throws {
        guard let packageID = item?.id ?? installedInfo?.packageID else {
            throw NSError(
                domain: "ExtensionInstallActions",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "Update Failed")]
            )
        }
        try await update(packageID: packageID)
    }

    static func update(packageID: String) async throws {
        try await ExtensionUpdateManager.shared.update(packageID: packageID)
        NotificationCenter.default.post(name: .openClipExtensionsDidChange, object: nil)
    }

    private static func ensureMinimumSpinnerDuration(since startTime: Date) async {
        let elapsed = Date().timeIntervalSince(startTime)
        if elapsed < minimumSpinnerDuration {
            try? await Task.sleep(nanoseconds: UInt64((minimumSpinnerDuration - elapsed) * 1_000_000_000))
        }
    }
}

struct ExtensionSkeletonRow: View {
    enum Style {
        case compact
        case card
    }

    var style: Style = .card
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPulsing = false

    var body: some View {
        switch style {
        case .compact:
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.10))
                    .frame(width: 28, height: 28)
                Capsule()
                    .fill(Color.primary.opacity(0.12))
                    .frame(width: 96, height: 10)
                Spacer(minLength: 4)
                Circle()
                    .fill(Color.primary.opacity(0.10))
                    .frame(width: 18, height: 18)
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
        case .card:
            HStack(alignment: .center, spacing: 14) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
                    .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.primary.opacity(0.10))
                            .frame(width: 110, height: 12)
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.primary.opacity(0.05))
                            .frame(width: 60, height: 10)
                    }
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                        .frame(width: 220, height: 11)
                }

                Spacer()

                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
                    .frame(width: 26, height: 26)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .opacity(reduceMotion ? 0.65 : (isPulsing ? 0.35 : 0.85))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                    isPulsing = true
                }
            }
            .onChange(of: reduceMotion) { _, reduced in
                if reduced {
                    isPulsing = false
                } else {
                    withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                        isPulsing = true
                    }
                }
            }
        }
    }
}
