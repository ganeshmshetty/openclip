// LocalizedStringValue.swift
// OpenClip
//
// Core representation of a user-facing string: a plain String or a per-language-tag dictionary.
import Foundation

public struct LocalizedStringValue: Codable, Sendable, Equatable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let values: [String: String]

    public init(string: String) {
        self.values = ["default": string]
    }

    public init(dictionary: [String: String]) {
        self.values = dictionary
    }

    public init(stringLiteral value: String) {
        self.init(string: value)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let single = try? container.decode(String.self) {
            self.values = ["default": single]
        } else if let dict = try? container.decode([String: String].self) {
            self.values = dict
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Expected String or [String: String] for LocalizedStringValue"
            )
        }
    }

    /// Keeps the default string as `en` when no `en` is given.
    public func merging(locales: [String: String]?) -> LocalizedStringValue {
        guard let locales, !locales.isEmpty else { return self }
        var merged = values
        if let def = values["default"], merged["en"] == nil {
            merged["en"] = def
        }
        for (k, v) in locales {
            merged[k] = v
        }
        return LocalizedStringValue(dictionary: merged)
    }

    public static func merge(base: LocalizedStringValue?, locales: [String: String]?) -> LocalizedStringValue? {
        if let base {
            return base.merging(locales: locales)
        } else if let locales, !locales.isEmpty {
            return LocalizedStringValue(dictionary: locales)
        }
        return nil
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if values.count == 1, let def = values["default"] ?? values["en"] {
            try container.encode(def)
        } else {
            try container.encode(values)
        }
    }

    /// Best match for the app's active UI language (`AppLocale.preferredLanguageTags()`).
    public func resolve() -> String {
        AppLocale.bestMatch(in: values)
    }

    /// Best match for an explicit `locale`: script tag, exact, normalized, language, English, default, then sorted first.
    public func resolve(for locale: Locale) -> String {
        AppLocale.bestMatch(in: values, preferredTags: [locale.identifier])
    }

    /// Best match for an explicit ordered list of BCP 47 language tags.
    public func resolve(preferredTags: [String]) -> String {
        AppLocale.bestMatch(in: values, preferredTags: preferredTags)
    }

    /// Replaces `{name}` placeholders in `template` using `vars` in one pass, so inserted values are never re-expanded.
    public static func interpolate(_ template: String, vars: [String: String]) -> String {
        guard !vars.isEmpty else { return template }
        var result = ""
        var index = template.startIndex
        while index < template.endIndex {
            guard let open = template[index...].firstIndex(of: "{") else {
                result += String(template[index...])
                break
            }
            result += String(template[index..<open])
            guard let close = template[open...].firstIndex(of: "}") else {
                result += String(template[open...])
                break
            }
            let key = String(template[template.index(after: open)..<close])
            if let value = vars[key] {
                result += value
            } else {
                result += String(template[open...close])
            }
            index = template.index(after: close)
        }
        return result
    }

    public var description: String {
        resolve()
    }
}
