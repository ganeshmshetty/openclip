// ExtensionDetailsPage.swift
// OpenClip
//
// Store extension details page: renders the static details/<id>.json artifact
// (README, metadata, requirements, sub-actions) with cached-first loading.
import SwiftUI
import Core
import MarkdownUI

@MainActor
final class ExtensionDetailsViewModel: ObservableObject {
    @Published private(set) var details: ExtensionDetails?
    @Published private(set) var isLoading: Bool = false
    @Published private(set) var errorMessage: String?

    let item: ExtensionItem
    private let catalog: any ExtensionCatalogFetching
    private var generation = 0

    init(item: ExtensionItem, catalog: any ExtensionCatalogFetching = ExtensionCatalogClient.shared) {
        self.item = item
        self.catalog = catalog
    }

    func load() async {
        generation += 1
        let gen = generation
        errorMessage = nil
        if details == nil, let cached = await catalog.cachedDetails(forID: item.id) {
            guard gen == generation else { return }
            details = cached
        }
        isLoading = details == nil
        do {
            let result = try await catalog.fetchDetails(for: item)
            guard gen == generation else { return }
            details = result.value
            errorMessage = nil
            isLoading = false
        } catch is CancellationError {
            guard gen == generation else { return }
            isLoading = false
        } catch {
            guard gen == generation else { return }
            if details == nil {
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }

    func retry() async {
        await load()
    }
}

struct ExtensionDetailsPage: View {
    let item: ExtensionItem
    let relatedItems: [ExtensionItem]
    let onOpenRelated: ((ExtensionItem) -> Void)?
    @StateObject private var viewModel: ExtensionDetailsViewModel
    @ObservedObject private var coordinator = ActionCoordinator.shared
    @ObservedObject private var updateManager = ExtensionUpdateManager.shared

    @State private var isInstalling = false
    @State private var isUninstalling = false
    @State private var isUpdating = false
    @State private var actionError: String?

    init(
        item: ExtensionItem,
        relatedItems: [ExtensionItem] = [],
        onOpenRelated: ((ExtensionItem) -> Void)? = nil,
        catalog: any ExtensionCatalogFetching = ExtensionCatalogClient.shared
    ) {
        self.item = item
        self.relatedItems = relatedItems
        self.onOpenRelated = onOpenRelated
        _viewModel = StateObject(wrappedValue: ExtensionDetailsViewModel(item: item, catalog: catalog))
    }

    private var details: ExtensionDetails? { viewModel.details }

    private var isInstalled: Bool {
        let target = item.id.lowercased()
        return coordinator.actions.contains { action in
            let actionID = action.id.lowercased()
            if actionID == target || actionID.hasPrefix(target + ".") { return true }
            if let packageID = ActionIdentity.extensionPackageID(of: action)?.lowercased(), packageID == target {
                return true
            }
            return false
        }
    }

    private var hasUpdate: Bool {
        updateManager.updatablePackageIDs.contains { $0.caseInsensitiveCompare(item.id) == .orderedSame }
    }

    private var isBusy: Bool {
        isInstalling || isUninstalling || isUpdating
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                heroSection
                metadataStrip
                content
                relatedSection
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await viewModel.load() }
    }

    // MARK: - Hero

    private var heroSection: some View {
        HStack(alignment: .top, spacing: 16) {
            ExtensionHeroIcon(item: item, size: 76)

            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: details?.name ?? item.name)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(SettingsDesignTokens.primaryText)
                    .fixedSize(horizontal: false, vertical: true)

                Text(verbatim: details?.description ?? item.description)
                    .font(.callout)
                    .foregroundStyle(SettingsDesignTokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 12) {
                    let author = details?.author ?? item.author
                    if !author.isEmpty {
                        Label {
                            Text(verbatim: author)
                        } icon: {
                            Image(systemName: "person.crop.circle")
                        }
                        .font(.caption)
                        .foregroundStyle(SettingsDesignTokens.secondaryText)
                    }

                    if let sourceURL = sourceURL {
                        Link(destination: sourceURL) {
                            Label {
                                Text(String(localized: "Source"))
                            } icon: {
                                Image(systemName: "arrow.up.right.square")
                            }
                            .font(.caption)
                        }
                    }
                }

                primaryActions
                    .padding(.top, 4)

                if let actionError {
                    Text("⚠︎ \(actionError)")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 16)
    }

    private var sourceURL: URL? {
        (details?.sourceURL ?? nil).flatMap { URL(string: $0) }
    }

    @ViewBuilder
    private var primaryActions: some View {
        HStack(spacing: 10) {
            if isInstalled {
                if hasUpdate {
                    Button(action: performUpdate) {
                        actionLabel(
                            title: String(localized: "Update"),
                            symbol: "arrow.down.circle",
                            showsProgress: isUpdating
                        )
                    }
                    .buttonStyle(StorePrimaryButtonStyle())
                    .disabled(isBusy)
                    .help(String(localized: "Update \(item.name)"))
                    .accessibilityLabel(String(localized: "Update \(item.name)"))
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(String(localized: "Installed"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(SettingsDesignTokens.primaryText)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
                }

                Button(action: performUninstall) {
                    ZStack {
                        if isUninstalling {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "trash")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(SettingsDesignTokens.glassButtonRed)
                        }
                    }
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(SettingsDesignTokens.glassButtonRed.opacity(0.12)))
                    .overlay(Circle().strokeBorder(SettingsDesignTokens.glassButtonRed.opacity(0.24), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
                .help(String(localized: "Remove \(item.name)"))
                .accessibilityLabel(String(localized: "Remove \(item.name)"))
            } else {
                Button(action: performInstall) {
                    actionLabel(
                        title: String(localized: "Install"),
                        symbol: "arrow.down.to.line",
                        showsProgress: isInstalling
                    )
                }
                .buttonStyle(StorePrimaryButtonStyle())
                .disabled(isBusy)
                .help(String(localized: "Install \(item.name)"))
                .accessibilityLabel(String(localized: "Install \(item.name)"))
            }
        }
    }

    private func actionLabel(title: String, symbol: String, showsProgress: Bool) -> some View {
        HStack(spacing: 6) {
            if showsProgress {
                ProgressView()
                    .controlSize(.mini)
                    .tint(.white)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .bold))
            }
            Text(verbatim: title)
        }
    }

    // MARK: - Metadata strip

    @ViewBuilder
    private var metadataStrip: some View {
        let version = details?.version ?? item.version
        let minVersion = details?.minOpenClipVersion ?? item.minOpenClipVersion
        let actionType = details?.actionType ?? ""
        let cells = metadataCells(version: version, minVersion: minVersion, actionType: actionType)

        if !cells.isEmpty {
            VStack(spacing: 0) {
                Divider()
                HStack(alignment: .top, spacing: 0) {
                    ForEach(Array(cells.enumerated()), id: \.offset) { index, cell in
                        if index > 0 {
                            Divider()
                                .frame(height: 30)
                                .padding(.horizontal, 14)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: cell.label.uppercased())
                                .font(.system(size: 10, weight: .semibold))
                                .tracking(0.5)
                                .foregroundStyle(SettingsDesignTokens.tertiaryText)
                            Text(verbatim: cell.value)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(SettingsDesignTokens.primaryText)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                Divider()
            }
        }
    }

    private func metadataCells(version: String?, minVersion: String?, actionType: String) -> [(label: String, value: String)] {
        var cells: [(label: String, value: String)] = []
        if let version, !version.isEmpty {
            cells.append((String(localized: "Version"), version))
        }
        if !actionType.isEmpty {
            cells.append((String(localized: "Type"), actionType))
        }
        if item.downloadCount > 0 {
            cells.append((String(localized: "Downloads"), formattedDownloadCount(item.downloadCount)))
        }
        if let minVersion, !minVersion.isEmpty {
            cells.append((String(localized: "Minimum Version"), minVersion))
        }
        return cells
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if let details {
            let readme = cleanedReadme(details.readmeMarkdown)
            if !readme.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(String(localized: "About"))
                        .font(.headline)
                        .foregroundStyle(SettingsDesignTokens.primaryText)
                    ExtensionReadmeMarkdown(text: readme)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 6)
            }

            if let requirements = details.requirements, hasContent(requirements) {
                cardSection(String(localized: "Requirements")) {
                    VStack(alignment: .leading, spacing: 8) {
                        requirementsRows(requirements)
                    }
                }
            }

            if !details.subActions.isEmpty {
                cardSection(String(localized: "Sub-actions")) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(details.subActions.enumerated()), id: \.offset) { _, subAction in
                            subActionRow(subAction)
                        }
                    }
                }
            }
        } else if viewModel.isLoading {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(String(localized: "Loading details…"))
                    .font(.callout)
                    .foregroundStyle(SettingsDesignTokens.secondaryText)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 28)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 30))
                    .foregroundStyle(.secondary)
                Text(String(localized: "Unable to Load Details"))
                    .font(.headline)
                if let error = viewModel.errorMessage {
                    Text(verbatim: error)
                        .font(.caption)
                        .foregroundStyle(SettingsDesignTokens.secondaryText)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
                Button(String(localized: "Retry")) {
                    Task { await viewModel.retry() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.vertical, 32)
        }
    }

    private func cleanedReadme(_ markdown: String) -> String {
        let lines = markdown.components(separatedBy: .newlines)
        guard let first = lines.first else { return markdown }
        let trimmed = first.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("# ") else { return markdown }
        let heading = trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)
        let names = [details?.name, item.name].compactMap { $0 }
        guard names.contains(where: { $0.caseInsensitiveCompare(heading) == .orderedSame }) else {
            return markdown
        }
        var rest = lines.dropFirst()
        while let line = rest.first, line.trimmingCharacters(in: .whitespaces).isEmpty {
            rest = rest.dropFirst()
        }
        return rest.joined(separator: "\n")
    }

    @ViewBuilder
    private var relatedSection: some View {
        if let onOpenRelated, !relatedItems.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(String(localized: "More Extensions"))
                    .font(.headline)
                    .foregroundStyle(SettingsDesignTokens.primaryText)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(relatedItems, id: \.id) { related in
                            Button {
                                onOpenRelated(related)
                            } label: {
                                RelatedExtensionCard(item: related)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 24)
        }
    }

    private func cardSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: title)
                .font(.headline)
                .foregroundStyle(SettingsDesignTokens.primaryText)
            content()
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(SettingsDesignTokens.sectionCardBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(SettingsDesignTokens.sectionCardBorder, lineWidth: 1)
                )
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }

    private func metadataRow(_ label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: label)
                .font(.caption)
                .foregroundStyle(SettingsDesignTokens.secondaryText)
                .frame(width: 118, alignment: .leading)
            Text(verbatim: value)
                .font(.callout)
                .foregroundStyle(SettingsDesignTokens.primaryText)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func requirementsRows(_ requirements: ExtensionRequirements) -> some View {
        if requirements.requiresSelection == true {
            metadataRow(String(localized: "Input"), value: String(localized: "Requires selection"))
        }
        if requirements.requiresPasteTarget == true {
            metadataRow(String(localized: "Input"), value: String(localized: "Requires paste target"))
        }
        if let input = requirements.input, !input.isEmpty {
            metadataRow(String(localized: "Input"), value: input)
        }
        if let regex = requirements.regex, !regex.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(String(localized: "Regular Expression"))
                    .font(.caption)
                    .foregroundStyle(SettingsDesignTokens.secondaryText)
                    .frame(width: 118, alignment: .leading)
                Text(verbatim: regex)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(SettingsDesignTokens.primaryText)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
            }
        }
        if let apps = requirements.apps, !apps.isEmpty {
            let suffix = requirements.appsMode.map { " (\($0))" } ?? ""
            metadataRow(String(localized: "Apps"), value: apps.joined(separator: ", ") + suffix)
        }
        if let requiredOptions = requirements.requiredOptions, !requiredOptions.isEmpty {
            metadataRow(String(localized: "Required Options"), value: requiredOptions.joined(separator: ", "))
        }
    }

    private func subActionRow(_ subAction: ExtensionSubAction) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(verbatim: subAction.title)
                    .font(.callout.weight(.medium))
                Text(verbatim: subAction.type)
                    .font(.caption)
                    .foregroundStyle(SettingsDesignTokens.secondaryText)
            }
            if let id = subAction.id, !id.isEmpty {
                Text(verbatim: id)
                    .font(.caption.monospaced())
                    .foregroundStyle(SettingsDesignTokens.tertiaryText)
            }
        }
    }

    private func hasContent(_ requirements: ExtensionRequirements) -> Bool {
        requirements.requiresSelection == true
            || requirements.requiresPasteTarget == true
            || requirements.input?.isEmpty == false
            || requirements.regex?.isEmpty == false
            || requirements.apps?.isEmpty == false
            || requirements.requiredOptions?.isEmpty == false
    }

    private func formattedDownloadCount(_ count: Int) -> String {
        storeFormattedDownloadCount(count)
    }

    // MARK: - Actions

    private func performInstall() {
        guard let url = URL(string: item.downloadURL) else {
            actionError = String(localized: "Invalid download URL.")
            return
        }
        guard RemoteExtensionInstaller.shared.confirmInstall(name: item.name, packageID: item.id, downloadURL: url) else {
            return
        }
        isInstalling = true
        actionError = nil
        Task {
            do {
                ExtensionManager.shared.prepareInstall(source: "store", packageID: item.id)
                _ = try await RemoteExtensionInstaller.shared.installFromRemoteURL(
                    url,
                    extensionID: item.id,
                    expectedSHA256: item.sha256
                )
                await ExtensionUpdateManager.shared.checkForUpdates()
            } catch {
                actionError = error.localizedDescription
            }
            isInstalling = false
            NotificationCenter.default.post(name: .openClipExtensionsDidChange, object: nil)
        }
    }

    private func performUninstall() {
        isUninstalling = true
        actionError = nil
        Task {
            do {
                try await ExtensionManager.shared.uninstallExtension(actionID: item.id)
            } catch {
                actionError = error.localizedDescription
                Log.extensions.error("Failed to uninstall extension '\(self.item.id, privacy: .public)': \(error.localizedDescription)")
            }
            isUninstalling = false
            NotificationCenter.default.post(name: .openClipExtensionsDidChange, object: nil)
        }
    }

    private func performUpdate() {
        isUpdating = true
        actionError = nil
        Task {
            do {
                try await ExtensionUpdateManager.shared.update(packageID: item.id)
            } catch {
                actionError = error.localizedDescription
            }
            isUpdating = false
            NotificationCenter.default.post(name: .openClipExtensionsDidChange, object: nil)
        }
    }
}

private func storeFormattedDownloadCount(_ count: Int) -> String {
    if count >= 1_000_000 {
        return String(format: "%.1fM", Double(count) / 1_000_000.0)
    } else if count >= 1_000 {
        let thousands = Double(count) / 1_000.0
        return thousands.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(thousands))k" : String(format: "%.1fk", thousands)
    }
    return "\(count)"
}

private func storeTint(for id: String) -> Color {
    var h = 0
    for b in id.utf8 { h = (h &* 31 &+ Int(b)) % 360 }
    return Color(hue: Double(max(h, 0)) / 360, saturation: 0.52, brightness: 0.78)
}

private struct ExtensionHeroIcon: View {
    let item: ExtensionItem
    var size: CGFloat = 44

    private var bareSymbolName: String? {
        var icon = item.icon
        if icon.hasPrefix("symbol:") { icon = String(icon.dropFirst("symbol:".count)) }
        guard !icon.isEmpty else { return nil }
        let lowered = icon.lowercased()
        guard !lowered.hasSuffix(".svg")
            && !lowered.hasSuffix(".png")
            && !icon.contains("/")
            && !icon.contains(":") else { return nil }
        return icon
    }

    var body: some View {
        let tint = storeTint(for: item.id)
        let glyphSize = size * 0.42
        let radius = size * 0.235

        ZStack {
            if let urlString = item.iconURL, let url = URL(string: urlString) {
                RemoteTemplateIcon(url: url)
                    .frame(width: glyphSize, height: glyphSize)
                    .foregroundColor(tint)
            } else if let symbolName = bareSymbolName {
                ActionIconView(icon: .symbol(symbolName), size: glyphSize)
                    .foregroundColor(tint)
            } else {
                Text(verbatim: String(item.name.trimmingCharacters(in: .whitespaces).first.map(String.init) ?? "?"))
                    .font(.system(size: glyphSize, weight: .semibold))
                    .foregroundColor(.white)
            }
        }
        .frame(width: size, height: size)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [tint.opacity(0.26), tint.opacity(0.12)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(tint.opacity(0.28), lineWidth: 1)
        )
        .shadow(color: tint.opacity(size > 40 ? 0.16 : 0), radius: size > 40 ? 8 : 0, y: size > 40 ? 3 : 0)
    }
}

private struct StorePrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(height: 34)
            .background(Capsule().fill(Color.accentColor.opacity(configuration.isPressed ? 0.78 : 0.95)))
            .contentShape(Capsule())
    }
}

private struct RelatedExtensionCard: View {
    let item: ExtensionItem
    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ExtensionHeroIcon(item: item, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: item.name)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(SettingsDesignTokens.primaryText)
                        .lineLimit(1)
                    Text(verbatim: item.author)
                        .font(.caption2)
                        .foregroundStyle(SettingsDesignTokens.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            Text(verbatim: item.description)
                .font(.caption)
                .foregroundStyle(SettingsDesignTokens.secondaryText)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                if item.downloadCount > 1 {
                    Text(String(localized: "\(storeFormattedDownloadCount(item.downloadCount)) downloads"))
                        .font(.caption2)
                        .foregroundStyle(SettingsDesignTokens.tertiaryText)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(SettingsDesignTokens.tertiaryText)
            }
        }
        .padding(12)
        .frame(width: 200, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(SettingsDesignTokens.sectionCardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isHovering ? Color.accentColor.opacity(0.4) : SettingsDesignTokens.sectionCardBorder,
                    lineWidth: 1
                )
        )
        .onHover { isHovering = $0 }
        .animation(.easeInOut(duration: 0.12), value: isHovering)
    }
}

private struct ExtensionReadmeMarkdown: View {
    let text: String

    var body: some View {
        Markdown(text)
            .markdownTheme(Self.theme)
            .markdownImageProvider(NoRemoteImageProvider())
            .markdownInlineImageProvider(NoRemoteInlineImageProvider())
            .markdownTextStyle { FontSize(13) }
            .textSelection(.enabled)
    }

    private struct NoRemoteImageProvider: ImageProvider {
        func makeImage(url: URL?) -> some View { EmptyView() }
    }

    private struct NoRemoteInlineImageProvider: InlineImageProvider {
        func image(with url: URL, label: String) async throws -> Image {
            throw URLError(.unsupportedURL)
        }
    }

    private static let theme: Theme = Theme.basic
        .heading1 { configuration in
            configuration.label
                .markdownMargin(top: .em(0.7), bottom: .em(0.4))
                .markdownTextStyle {
                    FontWeight(.semibold)
                    FontSize(.em(1.35))
                }
        }
        .heading2 { configuration in
            configuration.label
                .markdownMargin(top: .em(0.7), bottom: .em(0.35))
                .markdownTextStyle {
                    FontWeight(.semibold)
                    FontSize(.em(1.2))
                }
        }
        .heading3 { configuration in
            configuration.label
                .markdownMargin(top: .em(0.6), bottom: .em(0.3))
                .markdownTextStyle {
                    FontWeight(.semibold)
                    FontSize(.em(1.08))
                }
        }
        .heading4 { configuration in
            configuration.label
                .markdownMargin(top: .em(0.5), bottom: .em(0.25))
                .markdownTextStyle {
                    FontWeight(.semibold)
                    FontSize(.em(1))
                }
        }
}
