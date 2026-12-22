// WordCompletionProviding.swift
// OpenClip
//
// Defines the protocol for actions that offer inline text auto-completion options based on input text.
import Foundation

public protocol WordCompletionProviding: Action {
    @MainActor
    func fetchCompletions(for text: String) -> [String]

    /// Presentation-scoped completion lookup; providers may reuse memoized assessments.
    @MainActor
    func resolvedCompletions(for context: ActionContext) -> [String]
}

public extension WordCompletionProviding {
    @MainActor
    func resolvedCompletions(for context: ActionContext) -> [String] {
        fetchCompletions(for: context.selection.text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
