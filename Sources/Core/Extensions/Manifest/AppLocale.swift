// AppLocale.swift
// OpenClip
//
// Resolves the app's active UI language tags for extension localization. Prefers
// `Bundle.main.preferredLocalizations` (which honors macOS per-app language overrides)
// before falling back to `Locale.preferredLanguages`, avoiding `Locale.current` regional-format drift.
import Foundation

public enum AppLocale {
    /// Ordered BCP 47 language tags representing the app's active UI language and fallbacks.
    public static func preferredLanguageTags(
        bundle: Bundle = .main,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> [String] {
        var tags: [String] = []
        var seen: Set<String> = []

        func append(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.caseInsensitiveCompare("Base") != .orderedSame else { return }
            let key = trimmed.lowercased().replacingOccurrences(of: "_", with: "-")
            if seen.insert(key).inserted {
                tags.append(trimmed)
            }
        }

        for tag in bundle.preferredLocalizations {
            append(tag)
        }
        for tag in preferredLanguages {
            append(tag)
        }
        if tags.isEmpty {
            tags.append("en")
        }
        return tags
    }

    /// Primary normalized language/script tag for the active UI language (e.g. "zh-Hans", "fr", "en").
    public static func primaryLanguageTag(
        bundle: Bundle = .main,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        primaryLanguageTag(preferredTags: preferredLanguageTags(bundle: bundle, preferredLanguages: preferredLanguages))
    }

    /// Primary normalized language/script tag from an already-ordered tag list.
    public static func primaryLanguageTag(preferredTags: [String]) -> String {
        let first = preferredTags.first ?? "en"
        return normalizedLanguageTag(for: Locale(identifier: first))
    }

    /// Locale identifier aligned with the active UI language (e.g. "zh_CN", "fr_FR", "en_US").
    public static func primaryLocaleIdentifier(
        bundle: Bundle = .main,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        primaryLocaleIdentifier(preferredTags: preferredLanguageTags(bundle: bundle, preferredLanguages: preferredLanguages))
    }

    /// Locale identifier from an already-ordered tag list.
    public static func primaryLocaleIdentifier(preferredTags: [String]) -> String {
        let first = preferredTags.first ?? "en"
        return Locale(identifier: first).identifier
    }

    /// Extracts `<lang>-<Script>` when a script is present (e.g. `zh-Hans`), otherwise `<lang>`.
    public static func normalizedLanguageTag(for locale: Locale) -> String {
        let langCode = locale.language.languageCode?.identifier ?? "en"
        if let scriptCode = locale.language.script?.identifier, !scriptCode.isEmpty {
            return "\(langCode)-\(scriptCode)"
        }
        if langCode.lowercased() == "zh", let region = locale.region?.identifier.uppercased() {
            if region == "CN" || region == "SG" { return "zh-Hans" }
            if region == "TW" || region == "HK" || region == "MO" { return "zh-Hant" }
        }
        return langCode
    }

    /// Picks the best translation from `values` for the given ordered BCP 47 `preferredTags`.
    public static func bestMatch(
        in values: [String: String],
        preferredTags: [String] = preferredLanguageTags()
    ) -> String {
        guard !values.isEmpty else { return "" }
        if let def = values["default"], values.count == 1 { return def }

        for tag in preferredTags {
            if let match = match(tag: tag, in: values) {
                return match
            }
        }

        if let val = values["en"] ?? values["en-US"] ?? values["en_US"] {
            return val
        }
        if let val = values["default"] {
            return val
        }
        return values.keys.sorted().first.flatMap { values[$0] } ?? ""
    }

    private static func match(tag: String, in values: [String: String]) -> String? {
        let locale = Locale(identifier: tag)
        let activeTag = locale.identifier
        let langCode = locale.language.languageCode?.identifier ?? ""
        let scriptCode = locale.language.script?.identifier
            ?? inferredChineseScript(langCode: langCode, region: locale.region?.identifier)

        // 1. Script-specific match first (distinguishes zh-Hans from zh-Hant).
        if let scriptCode, !langCode.isEmpty {
            let scriptTagHyphen = "\(langCode)-\(scriptCode)"
            for (k, v) in values {
                let norm = k.replacingOccurrences(of: "_", with: "-")
                if norm.caseInsensitiveCompare(scriptTagHyphen) == .orderedSame {
                    return v
                }
            }
            if langCode.lowercased() == "zh" {
                if scriptCode.lowercased() == "hans" {
                    if let v = values["zh-CN"] ?? values["zh_CN"] ?? values["zh-SG"] ?? values["zh_SG"] { return v }
                } else if scriptCode.lowercased() == "hant" {
                    if let v = values["zh-TW"] ?? values["zh_TW"] ?? values["zh-HK"] ?? values["zh_HK"] ?? values["zh-MO"] ?? values["zh_MO"] { return v }
                }
            }
        }

        // 2. Exact match on raw or Locale-canonicalized identifier.
        if let val = values[tag] ?? values[activeTag] {
            return val
        }

        // 3. Case- and delimiter-normalized exact match.
        let normalizedTag = tag.lowercased().replacingOccurrences(of: "_", with: "-")
        let normalizedActive = activeTag.lowercased().replacingOccurrences(of: "_", with: "-")
        for (k, v) in values {
            let normKey = k.lowercased().replacingOccurrences(of: "_", with: "-")
            if normKey == normalizedTag || normKey == normalizedActive {
                return v
            }
        }

        // 4. Primary language match (e.g. "fr" for "fr-CA").
        if !langCode.isEmpty {
            let lowerLang = langCode.lowercased()
            for (k, v) in values {
                let normKey = k.lowercased().replacingOccurrences(of: "_", with: "-")
                if normKey == lowerLang {
                    return v
                }
            }
        }

        return nil
    }

    private static func inferredChineseScript(langCode: String, region: String?) -> String? {
        guard langCode.lowercased() == "zh", let region = region?.uppercased() else { return nil }
        switch region {
        case "CN", "SG": return "Hans"
        case "TW", "HK", "MO": return "Hant"
        default: return nil
        }
    }
}
