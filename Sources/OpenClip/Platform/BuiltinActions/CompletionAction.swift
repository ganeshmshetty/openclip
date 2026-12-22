// CompletionAction.swift
// OpenClip
//
// Implements word completion actions using platform text dictionaries and word completion providers.
import Foundation
import Core

public struct CompletionAction: ConfigurableAction, WordCompletionProviding {
    public let id = "builtin.completion"
    public var title: String { String(localized: "Word Completion") }
    public var icon: ActionIcon { .symbol("text.badge.plus") }
    public var chrome: ActionChrome {
        ActionChrome(popupBehavior: .provideCompletions)
    }

    private static let completionsMemo = VisibilityMemo.Slot<[String]>("builtin.completion.suggestions")

    private let settingsStore: any SettingsStore
    private let spellChecker: (any TextSpellChecking)?

    public init(settingsStore: any SettingsStore = DefaultSettingsStore.shared, spellChecker: (any TextSpellChecking)? = nil) {
        self.settingsStore = settingsStore
        self.spellChecker = spellChecker
    }

    @MainActor
    private func resolvedSpellChecker() -> any TextSpellChecking {
        spellChecker ?? SystemTextSpellChecker.shared
    }
    
    @MainActor
    public func isEnabled(for context: ActionContext) -> Bool {
        let text = context.selection.text.trimmingCharacters(in: .whitespacesAndNewlines)
        
        // Strictly single word, 2 to 30 characters
        guard !text.isEmpty && text.count >= 2 && text.count <= 30 else { return false }
        let words = text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        guard words.count == 1 else { return false }
        
        // Must contain letters
        guard text.rangeOfCharacter(from: .letters) != nil else { return false }
        
        // Exclude URLs and math symbols
        let isURL = text.lowercased().hasPrefix("http://") || text.lowercased().hasPrefix("https://") || text.contains("www.")
        let hasMathSymbol = text.contains("+") || text.contains("*") || text.contains("/") || text.contains("=") || text.contains("%")
        guard !isURL && !hasMathSymbol else { return false }

        let assessments = resolvedSpellChecker().assessments(for: text)
        if settingsStore.get(.completionOnlyMisspelled) {
            guard TextLanguageDetector.isMisspelledInAllPreferred(assessments) else { return false }
        }

        let completions = TextLanguageDetector.suggestions(for: text, assessments: assessments)
        context.visibilityMemo.store(completions, in: Self.completionsMemo)
        return !completions.isEmpty
    }
    
    @MainActor
    public func perform(_ context: ActionContext) async throws -> ActionResult {
        let completions = resolvedCompletions(for: context)
        if let first = completions.first {
            return .paste(first)
        }
        return .none
    }
    
    @MainActor
    public func fetchCompletions(for text: String) -> [String] {
        TextLanguageDetector.suggestions(for: text, assessments: resolvedSpellChecker().assessments(for: text))
    }

    @MainActor
    public func resolvedCompletions(for context: ActionContext) -> [String] {
        if let cached = context.visibilityMemo.cached(Self.completionsMemo) {
            return cached
        }
        let text = context.selection.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let assessments = resolvedSpellChecker().assessments(for: text)
        let completions = TextLanguageDetector.suggestions(for: text, assessments: assessments)
        context.visibilityMemo.store(completions, in: Self.completionsMemo)
        return completions
    }
}
