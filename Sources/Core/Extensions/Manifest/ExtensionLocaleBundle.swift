// ExtensionLocaleBundle.swift
// OpenClip
//
// Loads per-locale flat JSON tables from `<package>/locales/<bcp47>.json` and resolves `%key%`
// manifest tokens and runtime `openclip.t(key, vars)` lookups. Pure Core — no AppKit/SwiftUI.
import Foundation

public struct ExtensionLocaleBundle: Sendable, Equatable {
    /// Directory name inside an extension package holding `<bcp47>.json` files.
    public static let directoryName = "locales"

    /// Locale tag (filename stem, e.g. "en", "zh-Hans") -> flat key/value table.
    public let tables: [String: [String: String]]

    public init(tables: [String: [String: String]]) {
        self.tables = tables
    }

    /// Loads `<packageDirectory>/locales/*.json`. Returns nil when the directory is absent or empty.
    public static func load(from packageDirectory: URL) -> ExtensionLocaleBundle? {
        let localesDir = packageDirectory.appendingPathComponent(directoryName, isDirectory: true)
        guard Constants.isPathSafe(destinationURL: localesDir, baseDirectory: packageDirectory) else {
            return nil
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: localesDir.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: localesDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        var tables: [String: [String: String]] = [:]
        for fileURL in items where fileURL.pathExtension.lowercased() == "json" {
            guard Constants.isPathSafe(destinationURL: fileURL, baseDirectory: packageDirectory) else { continue }
            let localeTag = fileURL.deletingPathExtension().lastPathComponent
            guard !localeTag.isEmpty,
                  let data = try? Data(contentsOf: fileURL),
                  let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
                continue
            }
            tables[localeTag] = decoded
        }
        return tables.isEmpty ? nil : ExtensionLocaleBundle(tables: tables)
    }

    /// Returns the inner key when `raw` is a `%key%` token (no whitespace or extra `%`), else nil.
    public static func tokenKey(from raw: String) -> String? {
        guard raw.count >= 3, raw.hasPrefix("%"), raw.hasSuffix("%") else { return nil }
        let inner = String(raw.dropFirst().dropLast())
        guard !inner.isEmpty,
              !inner.contains("%"),
              inner.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            return nil
        }
        return inner
    }

    /// Collects all translations defined for `key` across loaded locale tables.
    public func localizedValue(forKey key: String) -> LocalizedStringValue? {
        var dict: [String: String] = [:]
        for (localeTag, table) in tables {
            if let value = table[key] {
                dict[localeTag] = value
            }
        }
        return dict.isEmpty ? nil : LocalizedStringValue(dictionary: dict)
    }

    /// Resolves `key` against the active UI language (or `preferredTags`) and interpolates `{var}` placeholders.
    public func string(
        forKey key: String,
        vars: [String: String] = [:],
        preferredTags: [String] = AppLocale.preferredLanguageTags()
    ) -> String? {
        guard let value = localizedValue(forKey: key) else { return nil }
        return LocalizedStringValue.interpolate(value.resolve(preferredTags: preferredTags), vars: vars)
    }

    /// Resolves a `%key%` placeholder inside `value` against this bundle; leaves plain strings and inline dicts untouched.
    public func resolveToken(_ value: LocalizedStringValue?) -> LocalizedStringValue? {
        guard let value else { return nil }
        if value.values.count == 1,
           let raw = value.values["default"],
           let key = Self.tokenKey(from: raw),
           let resolved = localizedValue(forKey: key) {
            return resolved
        }
        return value
    }

    /// Returns a copy of `manifest` with `%key%` tokens expanded from this locale bundle.
    public func applying(to manifest: ExtensionMetadata) -> ExtensionMetadata {
        let resolvedName = resolveToken(manifest.localizedName) ?? manifest.localizedName
        let resolvedDescription = resolveToken(manifest.localizedDescription)
        let resolvedOptions = manifest.options?.map(apply(to:))
        let resolvedActions = manifest.actions.map(apply(to:))

        return ExtensionMetadata(
            identifier: manifest.identifier,
            name: resolvedName?.resolve() ?? manifest.name,
            actions: resolvedActions,
            options: resolvedOptions,
            version: manifest.version,
            capabilities: manifest.capabilities,
            minOpenClipVersion: manifest.minOpenClipVersion,
            keywords: manifest.keywords,
            localizedName: resolvedName,
            description: resolvedDescription?.resolve(),
            localizedDescription: resolvedDescription,
            author: manifest.author,
            output: manifest.output,
            result: manifest.result,
            presentation: manifest.presentation,
            display: manifest.display
        )
    }

    private func apply(to option: ExtensionOptionMetadata) -> ExtensionOptionMetadata {
        let resolvedLabel = resolveToken(option.localizedLabel) ?? option.localizedLabel
        let resolvedChoices = option.choices?.map { choice -> ExtensionOptionChoiceMetadata in
            let choiceLabel = resolveToken(choice.localizedLabel) ?? choice.localizedLabel
            return ExtensionOptionChoiceMetadata(
                value: choice.value,
                label: choiceLabel?.resolve() ?? choice.label,
                localizedLabel: choiceLabel
            )
        }
        return ExtensionOptionMetadata(
            identifier: option.identifier,
            label: resolvedLabel?.resolve() ?? option.label,
            type: option.type,
            defaultValue: option.defaultValue,
            values: option.values,
            choices: resolvedChoices,
            localizedLabel: resolvedLabel
        )
    }

    private func apply(to toast: ExtensionToastDeclaration) -> ExtensionToastDeclaration {
        let resolvedMessage = resolveToken(toast.localizedMessage) ?? toast.localizedMessage
        return ExtensionToastDeclaration(
            message: resolvedMessage?.resolve() ?? toast.message,
            style: toast.style,
            localizedMessage: resolvedMessage
        )
    }

    private func apply(to secondary: ExtensionSecondaryDeclaration) -> ExtensionSecondaryDeclaration {
        let resolvedMessage = resolveToken(secondary.localizedMessage) ?? secondary.localizedMessage
        return ExtensionSecondaryDeclaration(
            type: secondary.type,
            value: secondary.value,
            message: resolvedMessage?.resolve() ?? secondary.message,
            localizedMessage: resolvedMessage
        )
    }

    private func apply(to action: ExtensionActionMetadata) -> ExtensionActionMetadata {
        let resolvedTitle = resolveToken(action.localizedTitle)
        let resolvedLoading = resolveToken(action.localizedLoadingMessage)
        return ExtensionActionMetadata(
            id: action.id,
            title: resolvedTitle?.resolve() ?? action.title,
            icon: action.icon,
            script: action.script,
            url: action.url,
            regex: action.regex,
            type: action.type,
            scriptCode: action.scriptCode,
            requirements: action.requirements,
            isAsync: action.isAsync,
            options: action.options?.map(apply(to:)),
            subActions: action.subActions?.map(apply(to:)),
            keyPress: action.keyPress,
            serviceName: action.serviceName,
            shortcutName: action.shortcutName,
            menuRelevance: action.menuRelevance,
            loading: action.loading,
            loadingMessage: resolvedLoading?.resolve() ?? action.loadingMessage,
            secondary: action.secondary.map(apply(to:)),
            toast: action.toast.map(apply(to:)),
            secondaryToast: action.secondaryToast.map(apply(to:)),
            keywords: action.keywords,
            inline: action.inline,
            displayOnly: action.displayOnly,
            localizedTitle: resolvedTitle,
            localizedLoadingMessage: resolvedLoading,
            output: action.output,
            result: action.result,
            presentation: action.presentation,
            captureRtf: action.captureRtf,
            captureHtml: action.captureHtml,
            contextual: action.contextual,
            display: action.display
        )
    }
}
