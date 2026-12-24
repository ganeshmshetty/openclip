// VisibilityPredicate.swift
// OpenClip
//
// Host seam for extension visibility predicates. The evaluator lives in the app target;
// DecoratedAction decides when to call it and how to combine its answer with the base action's gates.
import Foundation

/// One predicate evaluation request. The host runtime resolves `predicatePath` inside `packageRoot`.
public struct VisibilityPredicateRequest: Sendable {
    public let actionID: String
    public let predicatePath: String
    public let packageRoot: URL
    public let packageID: String
    public let requirements: ActionRequirements?
    public let legacyRegex: String?
    public let context: ActionContext

    public init(
        actionID: String,
        predicatePath: String,
        packageRoot: URL,
        packageID: String,
        requirements: ActionRequirements?,
        legacyRegex: String?,
        context: ActionContext
    ) {
        self.actionID = actionID
        self.predicatePath = predicatePath
        self.packageRoot = packageRoot
        self.packageID = packageID
        self.requirements = requirements
        self.legacyRegex = legacyRegex
        self.context = context
    }
}

/// Host-side predicate runtime. Returns nil when the predicate could not run; callers fail open.
public protocol VisibilityPredicateEvaluating: Sendable {
    @MainActor func evaluate(_ request: VisibilityPredicateRequest) -> Bool?
}
