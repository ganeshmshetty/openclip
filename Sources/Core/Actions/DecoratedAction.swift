// DecoratedAction.swift
// OpenClip
//
// Single pure Core decorator combining keywords, delivery, menu relevance, and visibility
// predicate overrides so protocol conformances never depend on nesting order.
import Foundation

/// Host-evaluated visibility predicate configuration attached to a `DecoratedAction`.
public struct VisibilityPredicateSpec: Sendable {
    public let rules: ExtensionActionRules?
    public let predicatePath: String
    public let packageRoot: URL
    public let packageID: String
    public let evaluator: any VisibilityPredicateEvaluating

    public init(
        rules: ExtensionActionRules?,
        predicatePath: String,
        packageRoot: URL,
        packageID: String,
        evaluator: any VisibilityPredicateEvaluating
    ) {
        self.rules = rules
        self.predicatePath = predicatePath
        self.packageRoot = packageRoot
        self.packageID = packageID
        self.evaluator = evaluator
    }
}

public struct DecoratedAction: Action, ConfigurableAction, RelevanceProviding, ActionWithRules, SubActionProviding {
    public let base: any Action
    public let keywordsOverride: [String]?
    public let deliveryOverride: ActionDelivery?
    public let menuRelevanceRegex: String?
    public let visibilityPredicate: VisibilityPredicateSpec?

    public init(
        base: any Action,
        keywordsOverride: [String]? = nil,
        deliveryOverride: ActionDelivery? = nil,
        menuRelevanceRegex: String? = nil,
        visibilityPredicate: VisibilityPredicateSpec? = nil
    ) {
        self.base = base
        self.keywordsOverride = keywordsOverride
        self.deliveryOverride = deliveryOverride
        self.menuRelevanceRegex = menuRelevanceRegex
        self.visibilityPredicate = visibilityPredicate
    }

    public static func unwrap(_ action: any Action) -> any Action {
        var current = action
        while let decorated = current as? DecoratedAction {
            current = decorated.base
        }
        return current
    }

    // MARK: - Action

    public var id: String { base.id }
    public var title: String { base.title }
    public var icon: ActionIcon { base.icon }
    public var chrome: ActionChrome { base.chrome }
    public var actionOptions: [ExtensionOption] { base.actionOptions }
    public var keywords: [String] { keywordsOverride ?? base.keywords }

    /// Computed property so it witnesses `Action`'s optional `delivery` requirement instead of
    /// falling back to the protocol extension's `nil` default.
    public var delivery: ActionDelivery? { deliveryOverride ?? base.delivery }

    @MainActor
    public func isEnabled(for context: ActionContext) -> Bool {
        guard let predicate = visibilityPredicate else {
            return base.isEnabled(for: context)
        }
        if let cached = context.visibilityMemo.result(for: base.id) { return cached }
        guard base.isEnabled(for: context) else {
            context.visibilityMemo.store(false, for: base.id)
            return false
        }
        let match = context.match ?? base.matchInfo(for: context)
        let predicateContext: ActionContext
        if context.match == nil, let match {
            predicateContext = ActionContext(
                selection: context.selection,
                modifiers: context.modifiers,
                isSecondaryClick: context.isSecondaryClick,
                match: match,
                pasteTargetAvailable: context.pasteTargetAvailable,
                visibilityMemo: context.visibilityMemo
            )
        } else {
            predicateContext = context
        }
        let request = VisibilityPredicateRequest(
            actionID: base.id,
            predicatePath: predicate.predicatePath,
            packageRoot: predicate.packageRoot,
            packageID: predicate.packageID,
            requirements: predicate.rules?.requirements,
            legacyRegex: predicate.rules?.legacyRegex,
            context: predicateContext
        )
        let result = predicate.evaluator.evaluate(request) ?? true
        context.visibilityMemo.store(result, for: base.id)
        return result
    }

    @MainActor
    public func matchInfo(for context: ActionContext) -> ActionMatchInfo? {
        base.matchInfo(for: context)
    }

    @MainActor
    public func perform(_ context: ActionContext) async throws -> ActionResult {
        try await base.perform(context)
    }

    // MARK: - RelevanceProviding

    /// Relevant unless the trimmed selection misses the regex; a malformed regex fails open.
    public func isRelevant(for text: String) -> Bool {
        guard let regex = menuRelevanceRegex, !regex.isEmpty else {
            return (base as? any RelevanceProviding)?.isRelevant(for: text) ?? true
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let pattern = try? NSRegularExpression(
                  pattern: regex,
                  options: [.dotMatchesLineSeparators, .caseInsensitive]
              ) else {
            return true
        }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        return pattern.firstMatch(in: trimmed, options: [], range: range) != nil
    }

    // MARK: - ActionWithRules

    public var rules: ExtensionActionRules? {
        visibilityPredicate?.rules ?? (base as? any ActionWithRules)?.rules
    }

    // MARK: - SubActionProviding

    @MainActor
    public func subActions(in catalog: [any Action]) -> [any Action] {
        (base as? any SubActionProviding)?.subActions(in: catalog) ?? []
    }

    // MARK: - ConfigurableAction

    public var preferenceIconName: String {
        if let configurable = base as? any ConfigurableAction {
            return configurable.preferenceIconName
        }
        switch base.icon {
        case .symbol(let name):
            return name
        case .local(let url):
            return url.lastPathComponent
        case .url(let url):
            return url.absoluteString
        case .text(let txt):
            return txt
        }
    }
}
