// PopupActionExecution.swift
// OpenClip
//
// Shared action-invocation pipeline for the main bar, group sub-bar, and search palette.
import Foundation
import Core

@MainActor
enum PopupActionExecution {
    struct Handlers {
        var onResult: @MainActor (ActionResult) -> Void
        var onRunAI: @MainActor (String) -> Void
        var onRunLoadingAction: (@MainActor (any Action, ActionResultDelivery.ClickIntent) -> Void)?
        var onWillPerformAction: (@MainActor (any Action, ActionResultDelivery.ClickIntent) -> Bool)?
        var onActionPerformed: (@MainActor (String) -> Void)?
        var onClickIntent: @MainActor () -> ActionResultDelivery.ClickIntent
        var fallThroughWhenLoadingHandlerMissing: Bool

        init(
            onResult: @escaping @MainActor (ActionResult) -> Void,
            onRunAI: @escaping @MainActor (String) -> Void,
            onRunLoadingAction: (@MainActor (any Action, ActionResultDelivery.ClickIntent) -> Void)? = nil,
            onWillPerformAction: (@MainActor (any Action, ActionResultDelivery.ClickIntent) -> Bool)? = nil,
            onActionPerformed: (@MainActor (String) -> Void)? = nil,
            onClickIntent: @escaping @MainActor () -> ActionResultDelivery.ClickIntent = { .primary },
            fallThroughWhenLoadingHandlerMissing: Bool = false
        ) {
            self.onResult = onResult
            self.onRunAI = onRunAI
            self.onRunLoadingAction = onRunLoadingAction
            self.onWillPerformAction = onWillPerformAction
            self.onActionPerformed = onActionPerformed
            self.onClickIntent = onClickIntent
            self.fallThroughWhenLoadingHandlerMissing = fallThroughWhenLoadingHandlerMissing
        }
    }

    static func perform(
        action: any Action,
        context: ActionContext,
        inlineResults: [String: InlineResultValue],
        sessionID: UUID? = nil,
        clickIntent overrideClickIntent: ActionResultDelivery.ClickIntent? = nil,
        checksEnabled: Bool = true,
        failureLogPrefix: String = "Action",
        handlers: Handlers
    ) {
        if checksEnabled {
            guard action.isEnabled(for: context) else { return }
        }
        // Informational items never execute, deliver, record usage, or dismiss.
        guard !action.chrome.displayOnly else { return }
        if ActionIdentity.isAIPreset(action) {
            handlers.onRunAI(action.id)
            return
        }
        // Capture the click intent synchronously so the perform context and delivery snapshot agree.
        let clickIntent = overrideClickIntent ?? handlers.onClickIntent()
        if action.chrome.showsLoading {
            if let onRunLoadingAction = handlers.onRunLoadingAction {
                onRunLoadingAction(action, clickIntent)
                return
            }
            if !handlers.fallThroughWhenLoadingHandlerMissing {
                return
            }
        }
        guard handlers.onWillPerformAction?(action, clickIntent) ?? true else { return }
        handlers.onActionPerformed?(action.id)
        if action.chrome.isInlineResult {
            if let resolved = inlineResults[action.id] {
                handlers.onResult(resolved.inlineActionResult)
                return
            }
            // Reuse/join the bounded evaluation, never the unrestricted perform path.
            Task { @MainActor in
                if let result = await InlineResultActivation.invoke(
                    action: action,
                    context: context,
                    sessionID: sessionID
                ) {
                    handlers.onResult(result)
                }
            }
            return
        }
        Task { @MainActor in
            do {
                let match = action.matchInfo(for: context)
                let performContext = ActionContext(
                    selection: context.selection,
                    modifiers: context.modifiers,
                    isSecondaryClick: clickIntent == .secondary,
                    match: match,
                    visibilityMemo: context.visibilityMemo
                )
                let result = try await action.perform(performContext)
                handlers.onResult(result)
            } catch {
                Log.presentation.error("\(failureLogPrefix, privacy: .public) failed (id \(action.id, privacy: .public)): \(error.localizedDescription)")
                handlers.onResult(.toast(StatusFeedback(error: error)))
            }
        }
    }
}
