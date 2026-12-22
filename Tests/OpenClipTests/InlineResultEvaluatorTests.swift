import XCTest
import Core
@testable import OpenClip

@MainActor
final class InlineResultEvaluatorTests: XCTestCase {
    func testInstantSynchronousEvaluationForCalculate() {
        let evaluator = InlineResultEvaluator()
        let calculate = CalculateAction()
        let context = ActionContext(selection: SelectionContext(text: "12 * 12"))
        
        let result = evaluator.evaluateSynchronous(action: calculate, context: context)
        XCTAssertEqual(result, .text("144"))
    }

    func testSynchronousEvaluationReturnsNilForNonMathOrNonInline() {
        let evaluator = InlineResultEvaluator()
        let calculate = CalculateAction()
        let nonMathContext = ActionContext(selection: SelectionContext(text: "not math"))
        XCTAssertNil(evaluator.evaluateSynchronous(action: calculate, context: nonMathContext))

        struct NonInlineAction: Action {
            let id = "test.noninline"
            let title = "Non Inline"
            let icon = ActionIcon.symbol("doc")
            let chrome = ActionChrome(isInlineResult: false)
            func isEnabled(for context: ActionContext) -> Bool { true }
            func perform(_ context: ActionContext) async throws -> ActionResult { .text("Done") }
        }

        let nonInline = NonInlineAction()
        let context = ActionContext(selection: SelectionContext(text: "12 * 12"))
        XCTAssertNil(evaluator.evaluateSynchronous(action: nonInline, context: context))
    }

    func testAsynchronousEvaluationAndTimeoutCancellation() async {
        let evaluator = InlineResultEvaluator()
        
        // Mock slow action that takes 800ms
        struct SlowInlineAction: Action {
            let id = "test.slow"
            let title = "Slow Action"
            let icon = ActionIcon.symbol("clock")
            let chrome = ActionChrome(isInlineResult: true)
            func isEnabled(for context: ActionContext) -> Bool { true }
            func perform(_ context: ActionContext) async throws -> ActionResult {
                try await Task.sleep(nanoseconds: 800_000_000)
                return .text("Too late")
            }
        }
        
        let slowAction = SlowInlineAction()
        let context = ActionContext(selection: SelectionContext(text: "input"))
        let startedAt = Date()

        let result = await evaluator.evaluateAsync(action: slowAction, context: context, timeout: 0.1)
        let elapsed = Date().timeIntervalSince(startedAt)
        XCTAssertNil(result, "Exceeding timeout budget must cancel and return nil")
        XCTAssertLessThan(elapsed, 0.5, "Timeout must unblock well before the 800ms action finishes")
    }

    func testAsynchronousEvaluationSuccess() async {
        let evaluator = InlineResultEvaluator()

        struct FastInlineAction: Action {
            let id = "test.fast"
            let title = "Fast Action"
            let icon = ActionIcon.symbol("bolt")
            let chrome = ActionChrome(isInlineResult: true)
            func isEnabled(for context: ActionContext) -> Bool { true }
            func perform(_ context: ActionContext) async throws -> ActionResult {
                return .text("Fast Result")
            }
        }

        let fastAction = FastInlineAction()
        let context = ActionContext(selection: SelectionContext(text: "input"))

        let result = await evaluator.evaluateAsync(action: fastAction, context: context, timeout: 0.5)
        XCTAssertEqual(result, .text("Fast Result"))
    }

    func testInlineJavaScriptReceivesRegexMatchedTextFromLongSelection() async {
        let evaluator = InlineResultEvaluator()
        let selection = "Dhruval @dhruvalgolakiya 23, full time building products. part time code, design, and posting what i’m on. scaled solo dev agency to $200K built - http://appgrowkit.com Trending now"
        let action = JavaScriptAction(
            id: "test.inline-currency",
            title: "Convert Currency",
            scriptCode: "function action(){ return openclip.input.matchedText + '|' + openclip.input.captures[0]; }",
            chrome: ActionChrome(isInlineResult: true),
            optionStore: SettingsActionOptionStore(store: MemorySettingsStore()),
            rules: ExtensionActionRules(requirements: ActionRequirements(regex: #"\$([0-9]+)K?"#))
        )
        let context = ActionContext(selection: SelectionContext(text: selection))

        let result = await evaluator.evaluateAsync(action: action, context: context)

        XCTAssertEqual(result, .text("$200K|200"))

        let bareAmountContext = ActionContext(selection: SelectionContext(text: "$200"))
        let bareAmountResult = await evaluator.evaluateAsync(action: action, context: bareAmountContext)
        XCTAssertEqual(bareAmountResult, .text("$200|200"))

        evaluator.prewarm(actions: [action], context: context)
        await evaluator.awaitPrewarmed(timeout: 2.0)
        XCTAssertEqual(
            evaluator.prewarmedResult(for: action, context: context),
            .text("$200K|200"),
            "Prewarming must use the same regex match as click execution"
        )
    }

    func testTextResultPreservesWhitespaceButWhitespaceOnlyIsEmpty() async {
        struct TextInlineAction: Action {
            let id: String
            let title = "Text"
            let icon = ActionIcon.symbol("text.alignleft")
            let chrome = ActionChrome(isInlineResult: true)
            let text: String
            func isEnabled(for context: ActionContext) -> Bool { true }
            func perform(_ context: ActionContext) async throws -> ActionResult { .text(text) }
        }

        let evaluator = InlineResultEvaluator()
        let context = ActionContext(selection: SelectionContext(text: "input"))
        let formatted = "  First line\n    Second line\n"

        let result = await evaluator.evaluateAsync(
            action: TextInlineAction(id: "test.formatted", text: formatted),
            context: context
        )
        let emptyResult = await evaluator.evaluateAsync(
            action: TextInlineAction(id: "test.whitespace", text: " \t\n"),
            context: context
        )

        XCTAssertEqual(result, .text(formatted))
        XCTAssertNil(emptyResult)
    }

    func testNonTerminatingSynchronousJavaScriptTimesOutAndReleasesSlot() async {
        let evaluator = InlineResultEvaluator()
        let javaScriptAction = JavaScriptAction(
            id: "test.infinite-inline",
            title: "Infinite Inline",
            scriptCode: "function action() { while (true) {} }",
            chrome: ActionChrome(isInlineResult: true),
            optionStore: SettingsActionOptionStore(store: MemorySettingsStore())
        )
        let action: any Action = MenuDecoratedAction(
            base: DeliveryDecoratedAction(
                base: KeywordDecoratedAction(base: javaScriptAction, keywords: ["infinite"]),
                delivery: nil
            )
        )
        let context = ActionContext(selection: SelectionContext(text: "input"))
        let initialInFlightCount = OpenClipJSHost.syncEvaluationGate.inFlightCount
        let startedAt = Date()

        let result = await evaluator.evaluateAsync(action: action, context: context, timeout: 0.05)
        let elapsed = Date().timeIntervalSince(startedAt)

        XCTAssertNil(result)
        XCTAssertLessThan(elapsed, 1.0, "synchronous JavaScript must be forcibly interrupted")
        XCTAssertEqual(OpenClipJSHost.syncEvaluationGate.inFlightCount, initialInFlightCount)
    }

    func testSessionCancellationAbortsPendingTasks() async {
        let evaluator = InlineResultEvaluator()
        let session = UUID()
        
        struct CancellableAction: Action {
            let id = "test.cancellable"
            let title = "Cancel"
            let icon = ActionIcon.symbol("xmark")
            let chrome = ActionChrome(isInlineResult: true)
            func isEnabled(for context: ActionContext) -> Bool { true }
            func perform(_ context: ActionContext) async throws -> ActionResult {
                try await Task.sleep(nanoseconds: 500_000_000)
                return .text("Done")
            }
        }
        
        let action = CancellableAction()
        let context = ActionContext(selection: SelectionContext(text: "input"))
        
        evaluator.startEvaluation(action: action, context: context, sessionID: session) { _ in }
        evaluator.cancelSession(session)
        
        XCTAssertNil(evaluator.runningTask(for: action.id, sessionID: session))
    }

    func testPrewarmingCachesSynchronousResult() {
        let evaluator = InlineResultEvaluator()
        let calculate = CalculateAction()
        let context = ActionContext(selection: SelectionContext(text: "25 + 75"))

        evaluator.prewarm(actions: [calculate], context: context)
        let cached = evaluator.prewarmedResult(for: calculate, context: context)
        XCTAssertEqual(cached, .text("100"))

        let mismatch = evaluator.prewarmedResult(for: calculate, context: ActionContext(selection: SelectionContext(text: "different")))
        XCTAssertNil(mismatch)
    }

    func testAwaitPrewarmedReturnsWithinBudgetWithoutCancellingInFlightPrewarm() async {
        let evaluator = InlineResultEvaluator()

        struct SlowPrewarmAction: Action {
            let id = "test.slow-prewarm"
            let title = "Slow Prewarm"
            let icon = ActionIcon.symbol("clock")
            let chrome = ActionChrome(isInlineResult: true)
            func isEnabled(for context: ActionContext) -> Bool { true }
            func perform(_ context: ActionContext) async throws -> ActionResult {
                try await Task.sleep(nanoseconds: 500_000_000)
                return .text("Late Result")
            }
        }

        let action = SlowPrewarmAction()
        let context = ActionContext(selection: SelectionContext(text: "input"))

        evaluator.prewarm(actions: [action], context: context)
        let startedAt = Date()
        await evaluator.awaitPrewarmed(timeout: 0.025)
        let elapsed = Date().timeIntervalSince(startedAt)

        XCTAssertLessThan(elapsed, 0.25, "awaitPrewarmed must return at the anticipation budget instead of waiting for the full prewarm")
        XCTAssertNil(evaluator.prewarmedResult(for: action, context: context))

        // The in-flight prewarm task must continue running and populate the cache.
        await evaluator.awaitPrewarmed(timeout: 1.0)
        XCTAssertEqual(evaluator.prewarmedResult(for: action, context: context), .text("Late Result"))
    }

    func testAwaitPrewarmedCallerCancellationReturnsPromptlyWithoutCancellingPrewarm() async {
        let evaluator = InlineResultEvaluator()
        let (gateStream, gateContinuation) = AsyncStream<Void>.makeStream()
        defer { gateContinuation.finish() }

        final class GatedAction: Action, @unchecked Sendable {
            let id = "test.cancel-prewarm"
            let title = "Slow Prewarm"
            let icon = ActionIcon.symbol("clock")
            let chrome = ActionChrome(isInlineResult: true)
            let gateStream: AsyncStream<Void>

            init(gateStream: AsyncStream<Void>) {
                self.gateStream = gateStream
            }

            @MainActor func isEnabled(for context: ActionContext) -> Bool { true }

            @MainActor func perform(_ context: ActionContext) async throws -> ActionResult {
                for await _ in gateStream { break }
                try Task.checkCancellation()
                return .text("Still Finished")
            }
        }

        let action = GatedAction(gateStream: gateStream)
        let context = ActionContext(selection: SelectionContext(text: "input"))
        evaluator.prewarm(actions: [action], context: context)

        let startedAt = Date()
        let waiter = Task { @MainActor in
            await evaluator.awaitPrewarmed(timeout: 2.0)
        }
        try? await Task.sleep(nanoseconds: 20_000_000)
        waiter.cancel()
        await waiter.value

        XCTAssertLessThan(
            Date().timeIntervalSince(startedAt),
            0.25,
            "Caller cancellation must release awaitPrewarmed promptly"
        )
        XCTAssertNil(
            evaluator.prewarmedResult(for: action, context: context),
            "The gated prewarm must still be in flight after caller cancellation"
        )

        gateContinuation.yield(())
        await evaluator.awaitPrewarmed(timeout: 1.0)
        XCTAssertEqual(evaluator.prewarmedResult(for: action, context: context), .text("Still Finished"))
    }

    func testSupersededPrewarmTaskDoesNotRemoveReplacementTask() async throws {
        let evaluator = InlineResultEvaluator()

        final class ControlledAction: Action, @unchecked Sendable {
            let id = "test.prewarm-replacement"
            let title = "Controlled"
            let icon = ActionIcon.symbol("clock")
            let chrome = ActionChrome(isInlineResult: true)
            private(set) var calls = 0

            @MainActor func isEnabled(for context: ActionContext) -> Bool { true }

            @MainActor func perform(_ context: ActionContext) async throws -> ActionResult {
                try Task.checkCancellation()
                calls += 1
                try await Task.sleep(nanoseconds: 250_000_000)
                try Task.checkCancellation()
                return .text("Replacement Result")
            }
        }

        let action = ControlledAction()
        let contextA = ActionContext(selection: SelectionContext(text: "A"))
        let contextB = ActionContext(selection: SelectionContext(text: "B"))
        evaluator.prewarm(actions: [action], context: contextA)
        evaluator.prewarm(actions: [action], context: contextB)
        evaluator.prewarm(actions: [action], context: contextA)

        for _ in 0..<200 where action.calls == 0 {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertEqual(action.calls, 1, "Only the current non-cancelled prewarm should evaluate")
        try? await Task.sleep(nanoseconds: 20_000_000)

        var published: InlineResultValue?
        let done = expectation(description: "replacement prewarm result published")
        evaluator.startEvaluation(action: action, context: contextA, sessionID: UUID()) { result in
            published = result
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 2.0)

        XCTAssertEqual(published, .text("Replacement Result"))
        XCTAssertEqual(action.calls, 1, "Superseded task cleanup must not remove the replacement task")
    }

    func testFailedPrewarmDoesNotRerunOnStartEvaluation() async {
        let evaluator = InlineResultEvaluator()

        final class FailingAction: Action, @unchecked Sendable {
            let id = "test.failed-prewarm"
            let title = "Failing"
            let icon = ActionIcon.symbol("clock")
            let chrome = ActionChrome(isInlineResult: true)
            private(set) var calls = 0

            @MainActor func isEnabled(for context: ActionContext) -> Bool { true }

            @MainActor func perform(_ context: ActionContext) async throws -> ActionResult {
                calls += 1
                throw NSError(domain: "test", code: 1)
            }
        }

        let action = FailingAction()
        let context = ActionContext(selection: SelectionContext(text: "input"))
        evaluator.prewarm(actions: [action], context: context)
        await evaluator.awaitPrewarmed(timeout: 1.0)
        XCTAssertEqual(action.calls, 1)

        var callbackCount = 0
        let done = expectation(description: "failed prewarm reported")
        evaluator.startEvaluation(action: action, context: context, sessionID: UUID()) { result in
            XCTAssertNil(result)
            callbackCount += 1
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 1.0)
        XCTAssertEqual(callbackCount, 1)
        XCTAssertEqual(action.calls, 1, "A failed prewarm must record the automatic failure instead of rerunning")
    }

    func testStartEvaluationReceivesLatePrewarmResultAfterAwaitPrewarmedTimeout() async throws {
        let evaluator = InlineResultEvaluator()
        let (gateStream, gateContinuation) = AsyncStream<Void>.makeStream()
        defer { gateContinuation.finish() }

        final class GatedPrewarmAction: Action, @unchecked Sendable {
            let id = "test.late-prewarm"
            let title = "Gated Prewarm"
            let icon = ActionIcon.symbol("clock")
            let chrome = ActionChrome(isInlineResult: true)
            let gateStream: AsyncStream<Void>
            private(set) var calls = 0

            init(gateStream: AsyncStream<Void>) {
                self.gateStream = gateStream
            }

            @MainActor func isEnabled(for context: ActionContext) -> Bool { true }

            @MainActor func perform(_ context: ActionContext) async throws -> ActionResult {
                calls += 1
                for await _ in gateStream { break }
                return .text("Late Result")
            }
        }

        let action = GatedPrewarmAction(gateStream: gateStream)
        let context = ActionContext(selection: SelectionContext(text: "input"))
        evaluator.prewarm(actions: [action], context: context)

        let startedAt = Date()
        await evaluator.awaitPrewarmed(timeout: 0.025)
        XCTAssertLessThan(
            Date().timeIntervalSince(startedAt),
            0.25,
            "awaitPrewarmed must return at the anticipation budget"
        )
        XCTAssertNil(evaluator.prewarmedResult(for: action, context: context))

        var published: InlineResultValue?
        let done = expectation(description: "late inline result published")
        evaluator.startEvaluation(action: action, context: context, sessionID: UUID()) { result in
            published = result
            done.fulfill()
        }
        XCTAssertNil(published, "The late result must arrive asynchronously through startEvaluation")

        gateContinuation.yield(())
        await fulfillment(of: [done], timeout: 2.0)

        XCTAssertEqual(published, .text("Late Result"))
        XCTAssertEqual(action.calls, 1, "startEvaluation must join the in-flight prewarm instead of re-running it")
        XCTAssertEqual(evaluator.prewarmedResult(for: action, context: context), .text("Late Result"))
    }

    func testClearPrewarmedInvalidatesCache() {
        let evaluator = InlineResultEvaluator()
        let calculate = CalculateAction()
        let context = ActionContext(selection: SelectionContext(text: "50 * 2"))

        evaluator.prewarm(actions: [calculate], context: context)
        XCTAssertEqual(evaluator.prewarmedResult(for: calculate, context: context), .text("100"))

        evaluator.clearPrewarmed()
        XCTAssertNil(evaluator.prewarmedResult(for: calculate, context: context))
    }

    func testEndSessionRetainsWarmCache() {
        let evaluator = InlineResultEvaluator()
        let calculate = CalculateAction()
        let context = ActionContext(selection: SelectionContext(text: "50 * 2"))

        evaluator.prewarm(actions: [calculate], context: context)
        XCTAssertEqual(evaluator.prewarmedResult(for: calculate, context: context), .text("100"))

        // Hiding the popup must keep the warm result so the next selection renders instantly.
        evaluator.endSession(UUID())
        XCTAssertEqual(evaluator.prewarmedResult(for: calculate, context: context), .text("100"))

        // Full invalidation still clears it.
        evaluator.clearPrewarmed()
        XCTAssertNil(evaluator.prewarmedResult(for: calculate, context: context))
    }

    func testAutomaticEvaluationDoesNotRetryAfterFailure() async {
        let evaluator = InlineResultEvaluator()

        final class FlakyInlineAction: Action, @unchecked Sendable {
            let id = "test.flaky"
            let title = "Flaky"
            let icon = ActionIcon.symbol("bolt")
            let chrome = ActionChrome(isInlineResult: true)
            private var calls = 0

            @MainActor func isEnabled(for context: ActionContext) -> Bool { true }
            @MainActor func perform(_ context: ActionContext) async throws -> ActionResult {
                calls += 1
                return calls == 1 ? .success : .text("Recovered")
            }
        }

        let action = FlakyInlineAction()
        let context = ActionContext(selection: SelectionContext(text: "input"))
        let done = expectation(description: "inline outcome published")
        var published: InlineResultValue?

        evaluator.startEvaluation(action: action, context: context, sessionID: UUID()) { result in
            published = result
            done.fulfill()
        }

        await fulfillment(of: [done], timeout: 3.0)
        XCTAssertNil(published, "A null outcome must not trigger an automatic retry")

        // A second automatic pass for the same identity stays inert; explicit invocation may retry.
        evaluator.startEvaluation(action: action, context: context, sessionID: UUID()) { _ in }
        XCTAssertNil(evaluator.prewarmedResult(for: action, context: context))
    }

    func testMemoKeyConsistencyAndScriptCodeHashStability() async {
        let evaluator = InlineResultEvaluator()
        let optionStore = SettingsActionOptionStore(store: MemorySettingsStore())
        let option = ExtensionOption(identifier: "suffix", label: "Suffix")
        let script = "function action(){ return openclip.input.text + (openclip.option('suffix') || ''); }"
        let action = JavaScriptAction(
            id: "test.memo-key",
            title: "Memo",
            scriptCode: script,
            options: [option],
            chrome: ActionChrome(isInlineResult: true),
            optionStore: optionStore
        )
        let otherAction = JavaScriptAction(
            id: "test.memo-key",
            title: "Memo",
            scriptCode: "function action(){ return 'other'; }",
            options: [option],
            chrome: ActionChrome(isInlineResult: true),
            optionStore: optionStore
        )
        XCTAssertEqual(action.scriptCodeHash, script.hashValue)
        XCTAssertEqual(
            action.scriptCodeHash,
            JavaScriptAction(id: "test.memo-key", title: "Memo", scriptCode: script).scriptCodeHash
        )
        XCTAssertNotEqual(action.scriptCodeHash, otherAction.scriptCodeHash)

        optionStore.setStringValue("!", actionID: action.id, option: option)
        let baseSelection = SelectionContext(
            text: "same",
            sourceApp: TargetApp(bundleID: "com.test.app", name: "Test"),
            cursorPosition: .zero,
            timestamp: Date(),
            appPolicy: .default,
            html: "<b>one</b>",
            rtf: "{\\rtf1 one}"
        )
        let context = ActionContext(selection: baseSelection)
        evaluator.prewarm(actions: [action], context: context)
        await evaluator.awaitPrewarmed(timeout: 2.0)
        XCTAssertEqual(evaluator.prewarmedResult(for: action, context: context), .text("same!"))

        let sameMemoContext = ActionContext(selection: baseSelection, visibilityMemo: context.visibilityMemo)
        XCTAssertEqual(evaluator.prewarmedResult(for: action, context: sameMemoContext), .text("same!"))
        XCTAssertNil(evaluator.prewarmedResult(for: action, context: ActionContext(selection: SelectionContext(text: "changed", sourceApp: baseSelection.sourceApp, cursorPosition: .zero, timestamp: Date(), appPolicy: .default, html: "<b>one</b>", rtf: "{\\rtf1 one}"))))
        XCTAssertNil(evaluator.prewarmedResult(for: action, context: ActionContext(selection: SelectionContext(text: "same", sourceApp: baseSelection.sourceApp, cursorPosition: .zero, timestamp: Date(), appPolicy: .default, html: "<b>two</b>", rtf: "{\\rtf1 one}"))))
        XCTAssertNil(evaluator.prewarmedResult(for: action, context: ActionContext(selection: SelectionContext(text: "same", sourceApp: baseSelection.sourceApp, cursorPosition: .zero, timestamp: Date(), appPolicy: .default, html: "<b>one</b>", rtf: "{\\rtf1 two}"))))
        XCTAssertNil(evaluator.prewarmedResult(for: otherAction, context: context))

        optionStore.setStringValue("?", actionID: action.id, option: option)
        XCTAssertNil(evaluator.prewarmedResult(for: action, context: context))
    }

    func testMatchInfoResolvedOncePerPresentation() async {
        final class MatchCountingAction: Action, @unchecked Sendable {
            let id = "test.match-count"
            let title = "Match Count"
            let icon = ActionIcon.symbol("bolt")
            let chrome = ActionChrome(isInlineResult: true)
            private(set) var matchCalls = 0

            @MainActor func isEnabled(for context: ActionContext) -> Bool { true }
            @MainActor func matchInfo(for context: ActionContext) -> ActionMatchInfo? {
                matchCalls += 1
                return ActionMatchInfo(text: context.selection.text, matchedText: "matched", captures: [], sourceBundleID: nil)
            }
            @MainActor func perform(_ context: ActionContext) async throws -> ActionResult {
                .text(context.match?.matchedText ?? "none")
            }
        }

        let evaluator = InlineResultEvaluator()
        let action = MatchCountingAction()
        let context = ActionContext(selection: SelectionContext(text: "input"))
        let first = await evaluator.evaluateAsync(action: action, context: context)
        let second = await evaluator.evaluateAsync(action: action, context: context)
        XCTAssertEqual(first, .text("matched"))
        XCTAssertEqual(second, .text("matched"))
        XCTAssertEqual(action.matchCalls, 1, "Match info should be reused from VisibilityMemo for the same ActionContext")
    }

    func testOptionChangeInvalidatesWarmCache() async {
        let evaluator = InlineResultEvaluator()
        let optionStore = SettingsActionOptionStore(store: MemorySettingsStore())
        let option = ExtensionOption(identifier: "suffix", label: "Suffix")

        let action = JavaScriptAction(
            id: "test.option-inline",
            title: "Option Inline",
            scriptCode: "function action(){ return openclip.option('suffix'); }",
            options: [option],
            chrome: ActionChrome(isInlineResult: true),
            optionStore: optionStore
        )
        let context = ActionContext(selection: SelectionContext(text: "input"))
        optionStore.setStringValue("A", actionID: action.id, option: option)
        evaluator.prewarm(actions: [action], context: context)
        await evaluator.awaitPrewarmed(timeout: 2.0)
        XCTAssertEqual(evaluator.prewarmedResult(for: action, context: context), .text("A"))

        // Changing the option must invalidate the warmed result, not serve the old "A".
        optionStore.setStringValue("B", actionID: action.id, option: option)
        evaluator.prewarm(actions: [action], context: context)
        await evaluator.awaitPrewarmed(timeout: 2.0)
        XCTAssertEqual(evaluator.prewarmedResult(for: action, context: context), .text("B"))

        // Even a joined prewarm task must not replay the stale fingerprint's result.
        var published: InlineResultValue?
        evaluator.startEvaluation(action: action, context: context, sessionID: UUID()) { published = $0 }
        XCTAssertEqual(published, .text("B"))
    }
}
