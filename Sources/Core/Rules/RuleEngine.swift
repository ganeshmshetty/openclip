// RuleEngine.swift
// OpenClip
//
// Evaluates active selection contexts against application rules to determine if OpenClip actions should be enabled or suppressed.
import Foundation
import Combine
import OpenSelectionCore

public struct RuleEngineConfig: Codable, Sendable, Equatable {
    public let rules: [AppRule]
    public let websiteRules: [WebsiteRule]?
    public var websites: [String]? { websiteRules?.map(\.pattern) }

    public init(rules: [AppRule], websiteRules: [WebsiteRule]? = nil, websites: [String]? = nil) {
        self.rules = rules
        if let websiteRules {
            self.websiteRules = websiteRules
        } else if let websites {
            self.websiteRules = websites.map { WebsiteRule(pattern: $0, mode: .disabled) }
        } else {
            self.websiteRules = nil
        }
    }

    private enum CodingKeys: String, CodingKey {
        case rules
        case websiteRules
        case websites
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.rules = try container.decode([AppRule].self, forKey: .rules)
        if let decodedRules = try container.decodeIfPresent([WebsiteRule].self, forKey: .websiteRules) {
            self.websiteRules = decodedRules
        } else if let legacyPatterns = try container.decodeIfPresent([String].self, forKey: .websites) {
            self.websiteRules = legacyPatterns.map { WebsiteRule(pattern: $0, mode: .disabled) }
        } else {
            self.websiteRules = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(rules, forKey: .rules)
        try container.encodeIfPresent(websiteRules, forKey: .websiteRules)
    }
}

@MainActor
public final class RuleEngine: ObservableObject, Sendable {
    public static let shared = RuleEngine()
    
    @Published public private(set) var userRules: [AppRule] = []
    @Published public private(set) var websiteRules: [WebsiteRule] = []

    public var websitePatterns: [String] {
        websiteRules.map(\.pattern)
    }
    
    // The fully expanded rules list used for evaluation
    private var effectiveRules: [AppRule] {
        RuleEngine.expandRules(Self.defaultRules + userRules)
    }
    
    private init() {
    }
    
    public func loadRules(from url: URL) async {
        let logger = Log.settings
        let loadedConfig = await Task.detached { () -> RuleEngineConfig? in
            do {
                let data = try Data(contentsOf: url)
                let decoder = JSONDecoder()
                let config = try decoder.decode(RuleEngineConfig.self, from: data)
                logger.info("Successfully loaded \(config.rules.count) rules from \(url.lastPathComponent, privacy: .public)")
                return config
            } catch {
                logger.error("Failed to load rules from \(url.lastPathComponent, privacy: .public): \(error.localizedDescription)")
                return nil
            }
        }.value
        
        if let loadedConfig {
            self.userRules = loadedConfig.rules
            self.websiteRules = RuleEngine.uniqueWebsiteRules(loadedConfig.websiteRules ?? [])
        }
    }

    /// The settings list identifies rows by normalized pattern, and `addWebsite` refuses
    /// duplicates, but a hand-edited file can repeat one. Keep the first spelling and drop the rest.
    private static func uniqueWebsiteRules(_ rules: [WebsiteRule]) -> [WebsiteRule] {
        var seen = Set<String>()
        return rules.filter { rule in
            let key = rule.id
            guard !key.isEmpty else { return false }
            return seen.insert(key).inserted
        }
    }
    
    public func saveRules(to url: URL) {
        let config = RuleEngineConfig(rules: userRules, websiteRules: websiteRules)
        do {
            let data = try JSONEncoder().encode(config)
            try data.write(to: url)
            Log.settings.info("Successfully saved \(self.userRules.count) rules to \(url.lastPathComponent, privacy: .public)")
        } catch {
            Log.settings.error("Failed to save rules to \(url.lastPathComponent, privacy: .public): \(error.localizedDescription)")
        }
    }
    
    public func addOrUpdateRule(_ rule: AppRule, saveURL: URL = Constants.rulesFileURL) {
        // If there's already a rule for this exact bundle identifier set, replace it.
        // Otherwise append. We simplify by matching the first bundle identifier.
        if let firstID = rule.bundleIdentifiers.first,
           let index = userRules.firstIndex(where: { $0.bundleIdentifiers.first == firstID }) {
            userRules[index] = rule
        } else {
            userRules.append(rule)
        }
        saveRules(to: saveURL)
    }
    
    public func removeRule(id: String, saveURL: URL = Constants.rulesFileURL) {
        userRules.removeAll(where: { $0.id == id })
        saveRules(to: saveURL)
    }

    // MARK: - Websites

    /// Adds or updates a website rule's mode, matching existing rules by normalized pattern.
    public func setWebsite(
        _ pattern: String,
        mode: WebsiteRuleMode,
        saveURL: URL = Constants.rulesFileURL
    ) {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let key = WebsitePattern.normalizedKey(trimmed)
        if let index = websiteRules.firstIndex(where: { $0.id == key }) {
            guard websiteRules[index].mode != mode else { return }
            websiteRules[index] = WebsiteRule(pattern: websiteRules[index].pattern, mode: mode)
        } else {
            websiteRules.append(WebsiteRule(pattern: trimmed, mode: mode))
        }
        saveRules(to: saveURL)
    }

    /// Adds a page pattern unless it duplicates an existing entry. Users configure this list; there
    /// are no built-in entries.
    public func addWebsite(
        _ pattern: String,
        mode: WebsiteRuleMode = .disabled,
        saveURL: URL = Constants.rulesFileURL
    ) {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = WebsitePattern.normalizedKey(trimmed)
        guard !trimmed.isEmpty,
              !websiteRules.contains(where: { $0.id == key }) else { return }
        websiteRules.append(WebsiteRule(pattern: trimmed, mode: mode))
        saveRules(to: saveURL)
    }

    public func removeWebsite(_ pattern: String, saveURL: URL = Constants.rulesFileURL) {
        let key = WebsitePattern.normalizedKey(pattern)
        guard let index = websiteRules.firstIndex(where: { $0.id == key }) else { return }
        websiteRules.remove(at: index)
        saveRules(to: saveURL)
    }

    public func websiteMode(for url: URL) -> WebsiteRuleMode? {
        WebsiteRule.resolveMode(for: url, in: websiteRules)
    }

    public func websiteMode(for url: URL, scope: WebsitePattern.Scope) -> WebsiteRuleMode? {
        WebsiteRule.resolveMode(for: url, in: websiteRules, scope: scope)
    }

    public func isWebsiteBlocked(_ url: URL) -> Bool {
        websiteMode(for: url) != nil
    }

    public func isWebsiteBlocked(_ url: URL, scope: WebsitePattern.Scope) -> Bool {
        websiteMode(for: url, scope: scope) != nil
    }

    public func isWebsiteDisabled(_ url: URL) -> Bool {
        websiteMode(for: url) == .disabled
    }

    public func isWebsiteHotkeyOnly(_ url: URL) -> Bool {
        websiteMode(for: url) == .hotkeyOnly
    }

    public func matchedWebsitePattern(for url: URL) -> String? {
        websiteRules.first { WebsitePattern.matches(url, pattern: $0.pattern) }?.pattern
    }

    public func matchedWebsitePattern(for url: URL, scope: WebsitePattern.Scope) -> String? {
        websiteRules.first {
            WebsitePattern.scope(of: $0.pattern) == scope && WebsitePattern.matches(url, pattern: $0.pattern)
        }?.pattern
    }

    /// Removes every pattern that matches `url`, so "Enable on this page" really unblocks it even
    /// when a broad and a specific rule overlap.
    public func removeWebsites(matching url: URL, saveURL: URL = Constants.rulesFileURL) {
        removeWebsites(matching: url, scopes: Set([.site, .section]), saveURL: saveURL)
    }

    /// Removes the matching patterns in `scopes`, so unblocking a section leaves the site-level
    /// rule alone.
    public func removeWebsites(
        matching url: URL,
        scopes: Set<WebsitePattern.Scope>,
        saveURL: URL = Constants.rulesFileURL
    ) {
        let previousCount = websiteRules.count
        websiteRules.removeAll { rule in
            guard let scope = WebsitePattern.scope(of: rule.pattern), scopes.contains(scope) else { return false }
            return WebsitePattern.matches(url, pattern: rule.pattern)
        }
        guard websiteRules.count != previousCount else { return }
        saveRules(to: saveURL)
    }
    
    private static func expandRules(_ rules: [AppRule]) -> [AppRule] {
        return rules.map { rule in
            var expandedIdentifiers: [String] = []
            for id in rule.bundleIdentifiers {
                if id == ":menu-copy-apps:" {
                    expandedIdentifiers.append(contentsOf: DefaultAppRules.menuCopyApps)
                } else {
                    expandedIdentifiers.append(id)
                }
            }
            return AppRule(
                bundleIdentifiers: expandedIdentifiers,
                disabled: rule.disabled,
                hotkeyOnly: rule.hotkeyOnly,
                useMenuCopy: rule.useMenuCopy,
                denyPaste: rule.denyPaste,
                retrievalMode: rule.retrievalMode,
                gate: rule.gate
            )
        }
    }
    
    public func resolvePolicies(for bundleIdentifier: String) -> AppPolicyContext {
        resolvePolicies(for: AppIdentity(bundleIdentifier: bundleIdentifier))
    }

    public func resolvePolicies(for identity: AppIdentity) -> AppPolicyContext {
        var context = AppPolicyContext(websiteRules: websiteRules)
        var explicitRetrievalMode = false

        for rule in effectiveRules {
            if rule.bundleIdentifiers.contains(where: { DefaultAppRules.matches(pattern: $0, identity: identity) }) {
                if rule.retrievalMode != nil {
                    explicitRetrievalMode = true
                }
                context = AppPolicyContext(
                    disabled: rule.disabled ?? context.disabled,
                    hotkeyOnly: rule.hotkeyOnly ?? context.hotkeyOnly,
                    denyPaste: rule.denyPaste ?? context.denyPaste,
                    useMenuCopy: rule.useMenuCopy ?? context.useMenuCopy,
                    retrievalMode: rule.retrievalMode ?? context.retrievalMode,
                    gate: rule.gate ?? context.gate,
                    websiteRules: context.websiteRules
                )
            }
        }

        // Legacy alias: a `use-menu-copy: true` rule that never set an explicit retrieval mode
        // resolves to `.menuCopy`, preserving old rule files' behavior. A matching rule that
        // explicitly supplied `retrieval-mode` (even `.axTextControl`) opts out of the conversion.
        if context.useMenuCopy && context.retrievalMode == .axTextControl && !explicitRetrievalMode {
            context = AppPolicyContext(
                disabled: context.disabled,
                hotkeyOnly: context.hotkeyOnly,
                denyPaste: context.denyPaste,
                useMenuCopy: context.useMenuCopy,
                retrievalMode: .menuCopy,
                gate: context.gate,
                websiteRules: context.websiteRules
            )
        }

        return context
    }
    
    public static let defaultRules: [AppRule] = DefaultAppRules.catalog

    /// Clears user-defined rules and websites, returning the engine to its default state.
    /// Test-isolation hook so the shared singleton does not leak rules across test cases.
    public func reset() {
        userRules = []
        websiteRules = []
    }
}
