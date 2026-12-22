import XCTest
import AppKit
import OpenSelection
@testable import OpenClip
@testable import Core

final class CompletionActionTests: XCTestCase {
    @MainActor
    func testCompletionActionSmartTrigger() async throws {
        let action = CompletionAction()
        let app = TargetApp(NSRunningApplication.current)
        
        // Single incomplete word (e.g. "comple") -> Should have completions
        let partialContext = ActionContext(
            selection: SelectionContext(text: "comple", sourceApp: app, cursorPosition: .zero, selectionBounds: nil, timestamp: Date(), appPolicy: .default),
            modifiers: []
        )
        let isEnabled = action.isEnabled(for: partialContext)
        XCTAssertTrue(isEnabled, "CompletionAction should be enabled for partial word 'comple'")
        
        // Math context -> Disabled
        let mathContext = ActionContext(
            selection: SelectionContext(text: "12 + 4.5", sourceApp: app, cursorPosition: .zero, selectionBounds: nil, timestamp: Date(), appPolicy: .default),
            modifiers: []
        )
        XCTAssertFalse(action.isEnabled(for: mathContext), "CompletionAction should be disabled for math")
        
        // URL context -> Disabled
        let urlContext = ActionContext(
            selection: SelectionContext(text: "https://apple.com", sourceApp: app, cursorPosition: .zero, selectionBounds: nil, timestamp: Date(), appPolicy: .default),
            modifiers: []
        )
        XCTAssertFalse(action.isEnabled(for: urlContext), "CompletionAction should be disabled for URLs")
    }
    
    @MainActor
    func testFetchCompletionsUsesTheBestFittingLanguage() async throws {
        let action = CompletionAction(spellChecker: StubTextSpellChecker(
            languages: ["en", "sv"],
            reports: [
                SpellLanguageAssessment(language: "en", checked: true, misspelled: true, completions: [], guesses: ["hey"]),
                SpellLanguageAssessment(language: "sv", checked: true, misspelled: false, completions: ["hejda"], guesses: [])
            ]
        ))
        XCTAssertEqual(action.fetchCompletions(for: "hej"), ["hejda"])
    }

    @MainActor
    func testFetchCompletions() async throws {
        let action = CompletionAction()
        let completions = action.fetchCompletions(for: "comple")
        XCTAssertFalse(completions.isEmpty, "fetchCompletions should return completion candidates for 'comple'")
        XCTAssertTrue(completions.contains(where: { $0.lowercased().hasPrefix("comple") }), "Completions should contain words starting with 'comple'")
    }

    @MainActor
    func testAssessmentsRunOnceAcrossIsEnabledAndCompletionRetrieval() async throws {
        @MainActor
        final class CountingSpellChecker: TextSpellChecking {
            var calls = 0
            let reports: [SpellLanguageAssessment]

            init(reports: [SpellLanguageAssessment]) {
                self.reports = reports
            }

            func preferredLanguages() -> [String] { ["en"] }

            func assessments(for text: String) -> [SpellLanguageAssessment] {
                calls += 1
                return reports
            }
        }

        let checker = CountingSpellChecker(reports: [
            SpellLanguageAssessment(
                language: "en",
                checked: true,
                misspelled: true,
                completions: ["hejda"],
                guesses: []
            )
        ])
        let store = MemorySettingsStore()
        store.set(.completionOnlyMisspelled, value: true)
        let action = CompletionAction(settingsStore: store, spellChecker: checker)
        let context = ActionContext(
            selection: SelectionContext(
                text: "hej",
                sourceApp: TargetApp(bundleID: "com.test.app", name: "TestApp")
            ),
            modifiers: []
        )

        XCTAssertTrue(action.isEnabled(for: context))
        XCTAssertEqual(action.resolvedCompletions(for: context), ["hejda"])
        let result = try await action.perform(context)
        guard case .paste(let word) = result else {
            return XCTFail("Expected paste result, got \(result)")
        }
        XCTAssertEqual(word, "hejda")
        XCTAssertEqual(checker.calls, 1)
    }
}
