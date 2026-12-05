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
    /// Resolves the effective mode for `url`, preferring the most specific matching pattern
    /// (section > site, subdomain > parent domain, literal > wildcard); ties favor `.disabled`.
    static func resolveMode(
        for url: URL,
        in rules: [WebsiteRule],
        scope targetScope: WebsitePattern.Scope? = nil
    ) -> WebsiteRuleMode? {
        var bestSpecificity: WebsitePattern.Specificity?
        var bestMode: WebsiteRuleMode?

        for rule in rules {
            guard let ruleScope = WebsitePattern.scope(of: rule.pattern),
                  let specificity = WebsitePattern.specificity(of: rule.pattern) else { continue }
            if let targetScope, ruleScope != targetScope { continue }
            guard WebsitePattern.matches(url, pattern: rule.pattern) else { continue }

            if let currentBest = bestSpecificity {
                if specificity > currentBest {
                    bestSpecificity = specificity
                    bestMode = rule.mode
                } else if specificity == currentBest, rule.mode == .disabled {
                    bestMode = .disabled
                }
            } else {
                bestSpecificity = specificity
                bestMode = rule.mode
            }
        }

        return bestMode
    }
}
