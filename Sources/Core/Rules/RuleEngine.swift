// RuleEngine.swift
// OpenClip
//
// Evaluates active selection contexts against user overrides, hotkey-only rules, and website rules
// layered onto OpenSelectionCore.AppRules.builtIn.
import Combine
import Foundation
import OpenSelectionCore
import os

public struct RuleEngineConfig: Codable, Sendable, Equatable {
    public let rules: [UserAppRule]
    public let websiteRules: [WebsiteRule]?
    public var websites: [String]? { websiteRules?.map(\.pattern) }

    public init(rules: [UserAppRule], websiteRules: [WebsiteRule]? = nil, websites: [String]? = nil) {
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
        self.rules = try container.decode([UserAppRule].self, forKey: .rules)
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

    nonisolated private static let menuCopyMacro = ":menu-copy-apps:"

    private struct UserRuleCacheState: Sendable {
        var rules: [UserAppRule] = []
        var resolutions: [AppLookupKey: CachedAppResolution] = [:]
        var computationCount = 0
    }

    private let userRulesLock = OSAllocatedUnfairLock<UserRuleCacheState>(initialState: UserRuleCacheState())
    nonisolated public let selectionRules: AppRules

    @Published public private(set) var userRules: [UserAppRule] = [] {
        didSet {
            let snapshot = userRules
            userRulesLock.withLock { state in
                state.rules = snapshot
                state.resolutions.removeAll(keepingCapacity: true)
            }
        }
    }
    @Published public private(set) var websiteRules: [WebsiteRule] = [] {
        didSet {
            userRulesLock.withLock { $0.resolutions.removeAll(keepingCapacity: true) }
        }
    }

    public var websitePatterns: [String] {
        websiteRules.map(\.pattern)
    }

    internal var resolutionComputationCount: Int {
        userRulesLock.withLock { $0.computationCount }
    }

    private init() {
        let lock = userRulesLock
        self.selectionRules = AppRules.builtIn.overriding { app in
            let resolution = lock.withLock { state in
                RuleEngine.resolvedApp(for: app, state: &state)
            }
            guard let resolved = resolution.override else { return resolution.builtInRule }
            guard resolved.hotkeyOnly else {
                return resolved.selectionRule
            }
            var passiveRule = resolved.selectionRule
            passiveRule.capture = CapturePolicy(
                allowed: resolved.selectionRule.capture.allowed.intersection(.nonIntrusive),
                preferCopy: false
            )
            return passiveRule
        }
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

    public func addOrUpdateRule(_ rule: UserAppRule, saveURL: URL = Constants.rulesFileURL) {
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

    // MARK: - Resolution

    public func resolvePolicies(for bundleIdentifier: String) -> AppPolicyContext {
        resolvePolicies(for: TargetApp(bundleID: bundleIdentifier))
    }

    public func resolvePolicies(for app: TargetApp) -> AppPolicyContext {
        let resolution = userRulesLock.withLock { state in
            Self.resolvedApp(for: app, state: &state)
        }
        if let resolved = resolution.override {
            return AppPolicyContext(
                selectionRule: resolved.selectionRule,
                hotkeyOnly: resolved.hotkeyOnly,
                useMenuCopy: resolved.useMenuCopy,
                denyPaste: resolved.denyPaste,
                gate: resolved.gate,
                websiteRules: websiteRules,
                explicitWebArea: resolved.explicitWebArea
            )
        }
        return AppPolicyContext(
            selectionRule: resolution.builtInRule,
            hotkeyOnly: false,
            useMenuCopy: false,
            denyPaste: resolution.denyPaste,
            gate: .default,
            websiteRules: websiteRules,
            explicitWebArea: resolution.explicitWebArea
        )
    }

    private struct AppLookupKey: Hashable, Sendable {
        let bundleID: String?
        let processName: String?
        let executablePath: String?

        init(app: TargetApp) {
            self.bundleID = app.bundleID
            self.processName = app.processName
            self.executablePath = app.executablePath
        }
    }

    private struct CachedAppResolution: Sendable {
        let override: ResolvedUserOverride?
        let builtInRule: OpenSelectionCore.AppRule
        let denyPaste: Bool
        let explicitWebArea: Bool
    }

    private struct ResolvedUserOverride: Sendable {
        let selectionRule: OpenSelectionCore.AppRule
        let hotkeyOnly: Bool
        let useMenuCopy: Bool
        let denyPaste: Bool
        let gate: SelectionGatePolicy
        let explicitWebArea: Bool
    }

    nonisolated private static func resolvedApp(
        for app: TargetApp,
        state: inout UserRuleCacheState
    ) -> CachedAppResolution {
        let key = AppLookupKey(app: app)
        if let cached = state.resolutions[key] {
            return cached
        }
        state.computationCount += 1
        var builtIn = AppRules.builtIn.rule(for: app)
        let isDynamicBrowser = BrowserClassifier.isBrowser(bundleIdentifier: app.bundleID)
        if isDynamicBrowser {
            builtIn.isBrowser = true
            if !builtIn.isDisabled, builtIn.capture == .automatic {
                builtIn.capture = CapturePolicy(allowed: [.accessibility, .keyboardCopy], preferCopy: false)
            }
        }
        let resolved = resolveOverride(for: app, userRules: state.rules, builtIn: builtIn)
        let resolution = CachedAppResolution(
            override: resolved,
            builtInRule: builtIn,
            denyPaste: resolved?.denyPaste ?? AppPolicyContext.isBuiltInPasteDenied(for: app),
            explicitWebArea: resolved?.explicitWebArea ?? isDynamicBrowser
        )
        state.resolutions[key] = resolution
        return resolution
    }

    nonisolated private static func resolveOverride(
        for app: TargetApp,
        userRules: [UserAppRule],
        builtIn: OpenSelectionCore.AppRule
    ) -> ResolvedUserOverride? {
        guard !userRules.isEmpty else { return nil }
        var currentRule = builtIn
        var hotkeyOnly = false
        var useMenuCopy = false
        var denyPaste = AppPolicyContext.isBuiltInPasteDenied(for: app)
        var gate = SelectionGatePolicy.default
        var explicitMode: AppRetrievalMode?
        var matchedAny = false

        for rule in userRules where matches(rule, app: app, builtIn: builtIn) {
            matchedAny = true
            if let disabled = rule.disabled {
                currentRule.isDisabled = disabled
            }
            if let hotkey = rule.hotkeyOnly {
                hotkeyOnly = hotkey
            }
            if let menuCopy = rule.useMenuCopy {
                useMenuCopy = menuCopy
            }
            if let deny = rule.denyPaste {
                denyPaste = deny
            }
            if let mode = rule.retrievalMode {
                explicitMode = mode
                currentRule.capture = mode.capturePolicy
            }
            if let ruleGate = rule.gate {
                gate = ruleGate
                currentRule.gate = ruleGate.openSelectionGate
            }
        }

        guard matchedAny else { return nil }

        // Legacy alias: a `use-menu-copy: true` rule that never set an explicit retrieval mode
        // resolves to menu copy, preserving old rule files' behavior.
        if useMenuCopy && explicitMode == nil {
            currentRule.capture = AppRetrievalMode.menuCopy.capturePolicy
        }

        let explicitWebArea = explicitMode == .axWebArea || explicitMode == .browserScript
        return ResolvedUserOverride(
            selectionRule: currentRule,
            hotkeyOnly: hotkeyOnly,
            useMenuCopy: useMenuCopy,
            denyPaste: denyPaste,
            gate: gate,
            explicitWebArea: explicitWebArea
        )
    }

    nonisolated private static func matches(
        _ rule: UserAppRule,
        app: TargetApp,
        builtIn: OpenSelectionCore.AppRule
    ) -> Bool {
        rule.bundleIdentifiers.contains { pattern in
            if pattern == menuCopyMacro {
                return builtIn.capture.allowed == [.menuCopy]
            }
            return AppRules.matches(pattern: pattern, app: app)
        }
    }

    /// Clears user-defined rules and websites, returning the engine to its default state.
    public func reset() {
        userRules = []
        websiteRules = []
    }
}
