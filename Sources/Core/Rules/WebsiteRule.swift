// WebsiteRule.swift
// Core
//
// Defines website-specific policy modes and rules alongside URL precedence resolution.
import Foundation

public enum WebsiteRuleMode: String, Codable, CaseIterable, Sendable {
    case disabled
    case hotkeyOnly
}

public struct WebsiteRule: Codable, Sendable, Equatable, Identifiable {
    public var id: String { WebsitePattern.normalizedKey(pattern) }
    public let pattern: String
    public let mode: WebsiteRuleMode

    public init(pattern: String, mode: WebsiteRuleMode = .disabled) {
        self.pattern = pattern
        self.mode = mode
    }

    private enum CodingKeys: String, CodingKey {
        case pattern
        case mode
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.pattern = try container.decode(String.self, forKey: .pattern)
        self.mode = try container.decodeIfPresent(WebsiteRuleMode.self, forKey: .mode) ?? .disabled
    }
}

public extension WebsiteRule {
    /// Resolves the effective mode for `url`. Section-level patterns are more specific than
    /// site-level patterns; within the same scope, `.disabled` overrides `.hotkeyOnly`.
    static func resolveMode(
        for url: URL,
        in rules: [WebsiteRule],
        scope targetScope: WebsitePattern.Scope? = nil
    ) -> WebsiteRuleMode? {
        var sectionMode: WebsiteRuleMode?
        var siteMode: WebsiteRuleMode?

        for rule in rules {
            guard let ruleScope = WebsitePattern.scope(of: rule.pattern) else { continue }
            if let targetScope, ruleScope != targetScope { continue }
            guard WebsitePattern.matches(url, pattern: rule.pattern) else { continue }
            switch ruleScope {
            case .section:
                if sectionMode == nil || rule.mode == .disabled {
                    sectionMode = rule.mode
                }
            case .site:
                if siteMode == nil || rule.mode == .disabled {
                    siteMode = rule.mode
                }
            }
        }

        return sectionMode ?? siteMode
    }
}
