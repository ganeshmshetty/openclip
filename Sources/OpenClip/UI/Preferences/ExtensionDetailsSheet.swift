// ExtensionDetailsSheet.swift
// OpenClip
//
// In-app details sheet for a store extension: renders the static details/<id>.json artifact
// (README, metadata, options, requirements, sub-actions, files) with cached-first loading.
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

struct ExtensionDetailsSheet: View {
    let item: ExtensionItem
    @StateObject private var viewModel: ExtensionDetailsViewModel
    @Environment(\.dismiss) private var dismiss

    init(item: ExtensionItem, catalog: any ExtensionCatalogFetching = ExtensionCatalogClient.shared) {
        self.item = item
        _viewModel = StateObject(wrappedValue: ExtensionDetailsViewModel(item: item, catalog: catalog))
    }

    private var details: ExtensionDetails? { viewModel.details }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 22)
                .padding(.top, 20)
                .padding(.bottom, 14)
            Divider()
            content
        }
        .frame(width: 620, height: 660)
        .background(SettingsDesignTokens.windowBackground)
        .task { await viewModel.load() }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            ExtensionDetailsIcon(item: item)
                .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: details?.name ?? item.name)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(SettingsDesignTokens.primaryText)
                Text(verbatim: details?.description ?? item.description)
                    .font(.callout)
                    .foregroundStyle(SettingsDesignTokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    let author = details?.author ?? item.author
                    if !author.isEmpty {
                        metaChip(String(localized: "Author: \(author)"))
                    }
                    if let version = details?.version ?? item.version, !version.isEmpty {
                        metaChip(String(localized: "Version: \(version)"))
                    }
                    if item.downloadCount == 1 {
                        metaChip(String(localized: "\(formattedDownloadCount(item.downloadCount)) download"))
                    } else if item.downloadCount > 1 {
                        metaChip(String(localized: "\(formattedDownloadCount(item.downloadCount)) downloads"))
                    }
                }
                .padding(.top, 2)
            }

            Spacer(minLength: 8)

            Button(String(localized: "Close")) { dismiss() }
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
        }
    }

    private func metaChip(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.caption)
            .foregroundStyle(SettingsDesignTokens.secondaryText)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
    }

    @ViewBuilder
    private var content: some View {
        if let details {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !details.readmeMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        section(String(localized: "README")) {
                            ExtensionReadmeMarkdown(text: details.readmeMarkdown)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else if viewModel.isLoading {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(String(localized: "Loading details…"))
                                .font(.callout)
                                .foregroundStyle(SettingsDesignTokens.secondaryText)
                        }
                        .padding(.top, 12)
                    }

                    metadataSection(details)

                    if !details.options.isEmpty {
                        section(String(localized: "Options")) {
                            VStack(alignment: .leading, spacing: 12) {
                                ForEach(Array(details.options.enumerated()), id: \.offset) { _, option in
                                    optionRow(option)
                                }
                            }
                        }
                    }

                    if let requirements = details.requirements, hasContent(requirements) {
                        section(String(localized: "Requirements")) {
                            VStack(alignment: .leading, spacing: 8) {
                                requirementsRows(requirements)
                            }
                        }
                    }

                    if !details.subActions.isEmpty {
                        section(String(localized: "Sub-actions")) {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(Array(details.subActions.enumerated()), id: \.offset) { _, subAction in
                                    subActionRow(subAction)
                                }
                            }
                        }
                    }

                    if !details.files.isEmpty {
                        section(String(localized: "Files")) {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(details.files, id: \.self) { file in
                                    Text(verbatim: file)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(SettingsDesignTokens.secondaryText)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if viewModel.isLoading {
            VStack(spacing: 10) {
                ProgressView()
                Text(String(localized: "Loading details…"))
                    .font(.callout)
                    .foregroundStyle(SettingsDesignTokens.secondaryText)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 24)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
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
    }

    @ViewBuilder
    private func metadataSection(_ details: ExtensionDetails) -> some View {
        let minVersion = details.minOpenClipVersion ?? item.minOpenClipVersion
        let sourceURL = details.sourceURL.flatMap { URL(string: $0) }
        if !details.actionType.isEmpty || (minVersion?.isEmpty == false) || sourceURL != nil {
            section(String(localized: "Details")) {
                VStack(alignment: .leading, spacing: 8) {
                    if !details.actionType.isEmpty {
                        metadataRow(String(localized: "Action Type"), value: details.actionType)
                    }
                    if let minVersion, !minVersion.isEmpty {
                        metadataRow(String(localized: "Minimum Version"), value: minVersion)
                    }
                    if let sourceURL {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(String(localized: "Source"))
                                .font(.caption)
                                .foregroundStyle(SettingsDesignTokens.secondaryText)
                                .frame(width: 118, alignment: .leading)
                            Link(destination: sourceURL) {
                                HStack(spacing: 4) {
                                    Text(verbatim: sourceURL.absoluteString)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Image(systemName: "arrow.up.right.square")
                                }
                                .font(.caption)
                            }
                        }
                    }
                }
            }
        }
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

    private func optionRow(_ option: ExtensionDetailOption) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(verbatim: option.label ?? option.identifier)
                    .font(.callout.weight(.medium))
                if option.label != nil {
                    Text(verbatim: option.identifier)
                        .font(.caption.monospaced())
                        .foregroundStyle(SettingsDesignTokens.tertiaryText)
                }
                if let type = option.type, !type.isEmpty {
                    Text(verbatim: type)
                        .font(.caption2)
                        .foregroundStyle(SettingsDesignTokens.secondaryText)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                }
            }
            if let defaultValue = option.defaultValue {
                HStack(spacing: 5) {
                    Text(String(localized: "Default"))
                        .font(.caption)
                        .foregroundStyle(SettingsDesignTokens.secondaryText)
                    Text(verbatim: Self.displayString(defaultValue))
                        .font(.caption.monospaced())
                        .foregroundStyle(SettingsDesignTokens.primaryText)
                }
            }
            if let values = option.values, !values.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(String(localized: "Allowed Values"))
                        .font(.caption)
                        .foregroundStyle(SettingsDesignTokens.secondaryText)
                    Text(verbatim: values.joined(separator: ", "))
                        .font(.caption)
                        .foregroundStyle(SettingsDesignTokens.primaryText)
                }
            }
            if let description = option.description, !description.isEmpty {
                Text(verbatim: description)
                    .font(.caption)
                    .foregroundStyle(SettingsDesignTokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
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
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        } else if count >= 1_000 {
            let thousands = Double(count) / 1_000.0
            return thousands.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(thousands))k" : String(format: "%.1fk", thousands)
        }
        return "\(count)"
    }

    private static func displayString(_ value: JSONValue) -> String {
        switch value {
        case .string(let string): return string
        case .integer(let int): return String(int)
        case .number(let double): return String(double)
        case .bool(let bool): return bool ? "true" : "false"
        case .null: return "null"
        case .array(let values): return values.map(displayString).joined(separator: ", ")
        case .object(let object):
            return object.keys.sorted().map { "\($0): \(displayString(object[$0] ?? .null))" }.joined(separator: ", ")
        }
    }
}

private struct ExtensionDetailsIcon: View {
    let item: ExtensionItem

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
        ZStack {
            if let urlString = item.iconURL, let url = URL(string: urlString) {
                RemoteTemplateIcon(url: url)
                    .frame(width: 26, height: 26)
                    .foregroundColor(.primary)
            } else if let symbolName = bareSymbolName {
                ActionIconView(icon: .symbol(symbolName), size: 24)
                    .foregroundColor(.accentColor)
            } else {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.accentColor.opacity(0.75))
                Text(verbatim: String(item.name.trimmingCharacters(in: .whitespaces).first.map(String.init) ?? "?"))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white)
            }
        }
        .frame(width: 44, height: 44)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
