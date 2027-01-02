// PopupActionResultDelivery.swift
// OpenClip
//
// Action delivery snapshot, ActionResult tree-walk, paste-vs-copy resolution, and loading-action settlement.
import AppKit
import Core

extension PopupWindowController {
    struct PendingActionMetadata {
        var delivery: ActionDelivery?
        var title: String?
        var icon: ActionIcon?
        var id: String?
        var recommendedResult: ActionResultDeliveryMode?
        var outputKind: ActionOutputKind?
        var presentation: ResultPresentation?

        var isEmpty: Bool {
            delivery == nil && title == nil && icon == nil && id == nil
                && recommendedResult == nil && outputKind == nil && presentation == nil
        }

        init(
            delivery: ActionDelivery? = nil,
            title: String? = nil,
            icon: ActionIcon? = nil,
            id: String? = nil,
            recommendedResult: ActionResultDeliveryMode? = nil,
            outputKind: ActionOutputKind? = nil,
            presentation: ResultPresentation? = nil
        ) {
            self.delivery = delivery
            self.title = title
            self.icon = icon
            self.id = id
            self.recommendedResult = recommendedResult
            self.outputKind = outputKind
            self.presentation = presentation
        }

        @MainActor
        init(action: any Action, presenter: any ActionPresenting) {
            self.init(
                delivery: action.delivery,
                title: action.title,
                icon: action.displayIcon(using: presenter),
                id: action.id,
                recommendedResult: action.chrome.recommendedResult,
                outputKind: action.chrome.outputKind,
                presentation: action.chrome.presentation
            )
        }
    }

    // MARK: - Decision 8: ActionResult Tree-Walk

    /// Inputs to the paste-vs-copy decision, captured synchronously when an action performs. `nil` (explicit user requests) means never re-decided.
    struct DeliveryContext {
        let policy: AppPolicyContext
        let clickIntent: ActionResultDelivery.ClickIntent
        /// Declared delivery (secondary outcome and per-click toasts); nil means none.
        let delivery: ActionDelivery?
        /// Target app for delivery, captured synchronously; `exitKeyMode()` reactivates this app on hide.
        let application: NSRunningApplication?
        /// The user's per-action override if one was configured in Action Editor.
        let userOverride: ResultDeliveryPreference?
        /// The author's recommended delivery mode.
        let recommendedResult: ActionResultDeliveryMode?
        /// The action's uncommitted output kind.
        let outputKind: ActionOutputKind?
        /// The action's declared card format for text results.
        let presentation: ResultPresentation?
        /// The performing action's title — the result card header. nil for explicit user requests.
        let actionTitle: String?
        /// Display icon for the card header (customization-resolved).
        let actionIcon: ActionIcon?
        /// Input/destination requirements rechecked immediately before effects are executed.
        let requirements: ActionRequirements?
        /// Capability snapshot captured with the selection; liveness and the delivery-time probe
        /// are applied by `resolveDelivery` before effects run.
        let capabilities: TargetCapabilities
        /// The session that produced this snapshot. A late editability probe may only fill in an
        /// unknown answer for the same session.
        let sessionID: UUID
        /// The selection context captured before any early-close (loading actions), used to re-show
        /// the popup as a preview card. nil when the popup never closed.
        let selection: SelectionContext?

        /// Resolves a declared secondary on a secondary click. Consuming it sets `clickIntent` to `.primary` and moves
        /// `secondaryToast` to `primaryToast`, so explicit outcomes aren't downgraded by the clipboard invariant.
        func consumeDeclaredSecondary(for result: ActionResult) -> (result: ActionResult, delivery: DeliveryContext) {
            guard clickIntent == .secondary, let declared = delivery?.secondary else {
                return (result, self)
            }
            let consumed = DeliveryContext(
                policy: policy,
                clickIntent: .primary,
                delivery: ActionDelivery(secondary: nil, primaryToast: delivery?.secondaryToast, secondaryToast: nil),
                application: application,
                userOverride: userOverride,
                recommendedResult: recommendedResult,
                outputKind: outputKind,
                presentation: presentation,
                actionTitle: actionTitle,
                actionIcon: actionIcon,
                requirements: requirements,
                capabilities: capabilities,
                sessionID: sessionID,
                selection: selection
            )
            return (declared, consumed)
        }
    }

    func prepareWillPerformAction(_ action: any Action, clickIntent: ActionResultDelivery.ClickIntent) -> Bool {
        guard let context = currentActionContext, canPerformAction(action, in: context) else { return false }
        pendingAction = PendingActionMetadata(action: action, presenter: ActionCustomizationManager.shared)
        inFlightDeliveryContext = deliverySnapshot(for: action, clickIntent: clickIntent)
        captureToastFocusXIfPointerTriggered()
        return true
    }

    /// Runs an explicit card button (Paste/Copy) with no delivery context. Dismissing results hide the popup first, so exitKeyMode() reactivates the target app.
    func performCardEffect(_ result: ActionResult) {
        if result.dismissesPopup {
            hide()
            handleActionResult(result, delivery: nil)
        } else {
            _ = handleEffect(result, delivery: nil)
        }
    }

    /// Snapshots delivery inputs synchronously, before any dismissal or await.
    func deliverySnapshot(for action: (any Action)? = nil, clickIntent: ActionResultDelivery.ClickIntent? = nil) -> DeliveryContext {
        let intent = clickIntent ?? pendingClickIntent
        let actionDelivery = action?.delivery ?? pendingAction?.delivery
        let title = action?.title ?? pendingAction?.title
        let icon = action?.displayIcon(using: ActionCustomizationManager.shared) ?? pendingAction?.icon
        let actionID = action?.id ?? pendingAction?.id
        let override = actionID.flatMap { ActionCustomizationManager.shared.override(for: $0)?.deliveryPreference }
        let rec = action?.chrome.recommendedResult ?? pendingAction?.recommendedResult
        let outKind = action?.chrome.outputKind ?? pendingAction?.outputKind
        let presentation = action?.chrome.presentation ?? pendingAction?.presentation
        let resolvedSourceApp = currentActionContext.flatMap { Self.liveSourceApplication(for: $0.selection.sourceApp) }
        let targetApp = resolvedSourceApp
            ?? previousFrontmostApp
            ?? (frontmostApplicationProvider()?.bundleIdentifier != Bundle.main.bundleIdentifier ? frontmostApplicationProvider() : previousFrontmostApp)
        return DeliveryContext(
            policy: currentActionContext?.selection.appPolicy ?? .default,
            clickIntent: intent,
            delivery: actionDelivery,
            application: targetApp,
            userOverride: override,
            recommendedResult: rec,
            outputKind: outKind,
            presentation: presentation,
            actionTitle: title,
            actionIcon: icon,
            requirements: (action as? any ActionWithRules)?.rules?.requirements,
            capabilities: currentActionContext?.capabilities ?? lastCapabilities,
            sessionID: presentationAttemptID,
            selection: currentActionContext?.selection
        )
    }

    /// Whether the target app is still active; non-activating panels stay AX-focused without
    /// becoming `frontmostApplication`, so async delivery verifies live AX focus there.
    func isTargetApplicationActive(_ targetApp: NSRunningApplication?) -> Bool {
        guard let targetApp else { return true }
        guard let frontmost = frontmostApplicationProvider() else { return true }
        if frontmost.bundleIdentifier == Bundle.main.bundleIdentifier {
            return true
        }
        if frontmost.processIdentifier == targetApp.processIdentifier {
            return true
        }
        // Synchronous gate allows non-activating panels when they are the live session's source;
        // async delivery re-verifies live AX focus before sending paste/cut/copy.
        return targetApp.activationPolicy != .regular
            && currentContext?.sourceApp.pid == targetApp.processIdentifier
    }

    func isTargetApplicationActiveAsync(_ targetApp: NSRunningApplication?) async -> Bool {
        guard let targetApp else { return true }
        guard let frontmost = frontmostApplicationProvider() else { return true }
        if frontmost.bundleIdentifier == Bundle.main.bundleIdentifier {
            return true
        }
        if frontmost.processIdentifier == targetApp.processIdentifier {
            return true
        }
        guard targetApp.activationPolicy != .regular else { return false }
        return await targetActiveChecker(targetApp)
    }

    /// Declared paste-target requirements also apply to the async paste probe and post-hide delivery.
    func requiredPasteTargetIsActive(_ delivery: DeliveryContext?) async -> Bool {
        guard let delivery, delivery.requirements?.requiresPasteTarget == true else { return true }
        return await isTargetApplicationActiveAsync(delivery.application)
    }

    /// Routes a performed result into the tree-walk. The delivery snapshot is taken before `hide()` clears the live context, and
    /// is single-use: a later paste must never reuse a prior action's declaration.
    func deliverResult(_ result: ActionResult, delivery: DeliveryContext? = nil) {
        let resolvedDelivery = delivery ?? inFlightDeliveryContext ?? deliverySnapshot()
        let completedActionID = pendingAction?.id
        inFlightDeliveryContext = nil
        pendingAction = nil
        let (deliveredResult, effectiveDelivery) = resolvedDelivery.consumeDeclaredSecondary(for: result)
        if shouldDismiss(deliveredResult, delivery: effectiveDelivery) {
            hide()
        }
        handleActionResult(deliveredResult, delivery: effectiveDelivery, suppressDeliveryToast: deliveredResult.containsToast, completionActionID: completedActionID)
    }

    /// Walks a performed result: presentation renders in the popup, leaf effects go to the effect handler. Dismissal is decided
    /// once at the top level. A top-level `.toast` suppresses delivery toasts, and a `.sequence` runs its items in order.
    @discardableResult
    func handleActionResult(_ result: ActionResult, delivery: DeliveryContext? = nil, suppressDeliveryToast: Bool = false, completionActionID: String? = nil, isFinalStep: Bool = true) -> Task<Void, Never>? {
        let (selectedResult, effectiveDelivery) = delivery?.consumeDeclaredSecondary(for: result) ?? (result, delivery)
        let effectiveSuppressToast = suppressDeliveryToast || selectedResult.containsToast
        switch selectedResult {
        case .toast(let feedback):
            presentToast(feedback)
            ActionSoundPolicy.play(owner: completionActionID, isFinalStep: isFinalStep)
            return nil
        case .openConfiguration(let request):
            presentConfiguration(for: request)
            return nil
        case .sequence(let items):
            return Task { @MainActor in
                for (index, item) in items.enumerated() {
                    let isLast = isFinalStep && index == items.count - 1
                    await self.handleActionResult(item, delivery: effectiveDelivery, suppressDeliveryToast: effectiveSuppressToast, completionActionID: completionActionID, isFinalStep: isLast)?.value
                }
            }
        default:
            return handleEffect(selectedResult, delivery: effectiveDelivery, suppressDeliveryToast: effectiveSuppressToast, completionActionID: completionActionID, isFinalStep: isFinalStep)
        }
    }

    /// Routes a leaf effect to DefaultActionResultHandler. A thrown error becomes a dismissing error toast. Applies the paste-vs-copy
    /// decision (`.paste` becomes `.copy` on force-copy, policy, or an unavailable target); nil `delivery` passes through.
    @discardableResult
    func handleEffect(_ result: ActionResult, delivery: DeliveryContext?, suppressDeliveryToast: Bool = false, completionActionID: String? = nil, isFinalStep: Bool = true) -> Task<Void, Never> {
        let effect = result
        return Task { @MainActor in
            do {
                let resolved = await resolveDelivery(effect, delivery: delivery, suppressDeliveryToast: suppressDeliveryToast)
                guard await requiredPasteTargetIsActive(delivery) else { return }
                if let content = resolved.result.textContent {
                    // Preview: show the text in the card and deliver nothing; the popup stays open. Probe paste if it was skipped,
                    // so the card gates Paste on a real answer (unknown normalizes to cannot-paste).
                    if modeStore.canPaste == nil {
                        modeStore.canPaste = await pasteProbe.canPaste(in: delivery?.application, policy: delivery?.policy ?? .default) ?? false
                    }
                    showResultCard(text: content.text, isError: false, title: delivery?.actionTitle ?? "Action", icon: delivery?.actionIcon, session: aiSessionID, canFollowUp: false, presentation: content.presentation ?? delivery?.presentation)
                    LastActionResultStore.shared.record(from: resolved.result)
                    ActionSoundPolicy.play(owner: completionActionID, isFinalStep: isFinalStep)
                    return
                }
                if case .file(let filePayload) = resolved.result {
                    showResultCard(
                        text: filePayload.displayName,
                        isError: false,
                        title: delivery?.actionTitle ?? filePayload.displayName,
                        icon: delivery?.actionIcon,
                        session: aiSessionID,
                        canFollowUp: false,
                        file: filePayload
                    )
                    ActionSoundPolicy.play(owner: completionActionID, isFinalStep: isFinalStep)
                    return
                }
                if case .color(let color) = resolved.result {
                    showResultCard(
                        text: color.hex,
                        isError: false,
                        title: delivery?.actionTitle ?? String(localized: "Color"),
                        icon: delivery?.actionIcon,
                        session: aiSessionID,
                        canFollowUp: false,
                        color: color
                    )
                    LastActionResultStore.shared.record(from: resolved.result)
                    ActionSoundPolicy.play(owner: completionActionID, isFinalStep: isFinalStep)
                    return
                }
                // A detached-surface result suspends scroll dismissal for the rest of the session.
                isScrollDismissalSuspended = resolved.result.suspendsScrollDismissal
                try await resultHandler.handle(resolved.result, in: panel?.contentView, targetApp: delivery?.application,
                                               isSelectionCurrent: { [weak self] selection in
                    self?.selectionIsCurrent(selection) == true
                })
                LastActionResultStore.shared.record(from: resolved.result)
                ActionSoundPolicy.play(owner: completionActionID, result: resolved.result, isFinalStep: isFinalStep)
                let toastToShow: StatusFeedback? = {
                    if let toast = resolved.toast {
                        if case .saveFile = resolved.result {
                            let saveDir = settingsStore.get(.fileSaveLocation)
                            let folderName = !saveDir.isEmpty ? URL(fileURLWithPath: (saveDir as NSString).expandingTildeInPath).lastPathComponent : "Downloads"
                            return StatusFeedback(message: String(localized: "Saved to \(folderName)"), style: .success, symbolName: "arrow.down.circle")
                        }
                        return toast
                    }
                    if delivery == nil {
                        switch resolved.result {
                        case .saveFile:
                            let saveDir = settingsStore.get(.fileSaveLocation)
                            let folderName = !saveDir.isEmpty ? URL(fileURLWithPath: (saveDir as NSString).expandingTildeInPath).lastPathComponent : "Downloads"
                            return StatusFeedback(message: String(localized: "Saved to \(folderName)"), style: .success, symbolName: "arrow.down.circle")
                        case .copyFile:
                            return StatusFeedback(message: String(localized: "Copied File"), style: .success, symbolName: "doc.on.doc", isCopyable: false)
                        default:
                            return nil
                        }
                    }
                    return nil
                }()
                if let toast = toastToShow, !suppressDeliveryToast {
                    if let anchor = openWindowToastAnchor {
                        toastController.show(toast, anchorFrame: anchor.frame, placement: anchor.placement, avoidanceRects: anchor.avoidance, preferredX: anchor.preferredX)
                    } else {
                        toastController.show(toast)
                    }
                }
            } catch {
                handleActionResult(.toast(StatusFeedback(error: error)))
            }
        }
    }

    private func resolveDelivery(_ result: ActionResult, delivery: DeliveryContext?, suppressDeliveryToast: Bool = false) async -> (result: ActionResult, toast: StatusFeedback?) {
        guard let delivery else { return (result, nil) }
        let selected = ActionResultDelivery.select(
            raw: result,
            clickIntent: delivery.clickIntent,
            delivery: delivery.delivery ?? .none,
            preference: delivery.userOverride,
            recommendedResult: delivery.recommendedResult,
            outputKind: delivery.outputKind
        )
        var capabilities = delivery.capabilities
        if capabilities.textInsertion == .unknown, delivery.sessionID == lastCapabilitiesSession {
            capabilities.textInsertion = lastCapabilities.textInsertion
        }
        let isTargetActive = await isTargetApplicationActiveAsync(delivery.application)
            && (delivery.selection.map(selectionIsCurrent) ?? true)
        capabilities.targetIsLive = isTargetActive ? .available : .unavailable
        capabilities.applyDenyPaste(delivery.policy)
        if !delivery.policy.denyPaste, isTargetActive, needsPasteboardProbe(selected, delivery: delivery) {
            let probed = await pasteProbe.canPaste(in: delivery.application, policy: delivery.policy)
            capabilities.pasteboardPaste = CapabilityAvailability(
                PasteAvailability.effective(policy: delivery.policy, probe: probed)
            )
        }
        // A target may change while the AX paste probe is suspended.
        let stillActive = await isTargetApplicationActiveAsync(delivery.application)
            && (delivery.selection.map(selectionIsCurrent) ?? true)
        capabilities.targetIsLive = stillActive ? .available : .unavailable
        if !isTargetActive || !stillActive {
            setLastDeliveryStatus(.targetChanged)
            Log.selection.debug("delivery outcome: targetChanged")
        } else {
            setLastDeliveryStatus(nil)
        }
        if let requirements = delivery.requirements,
           !ActionEligibility.isSatisfied(
               requirements: requirements,
               selection: delivery.selection,
               capabilities: capabilities
           ) {
            return (.none, nil)
        }
        let resolved = ActionResultDelivery.resolve(
            raw: result,
            clickIntent: delivery.clickIntent,
            capabilities: capabilities,
            delivery: delivery.delivery ?? .none,
            preference: delivery.userOverride,
            recommendedResult: delivery.recommendedResult,
            outputKind: delivery.outputKind
        )
        return (resolved.result, suppressDeliveryToast ? nil : resolved.toast)
    }

    /// Text insertion is decided by editability. The Paste command only has to be consulted for
    /// payloads that need a destination, or when the action explicitly declared one. Keyboard-copy
    /// apps have no AX editability to read, so their Paste command also decides a text paste.
    private func needsPasteboardProbe(_ result: ActionResult, delivery: DeliveryContext) -> Bool {
        // OCR text has no destination; its captured no-paste answer is the final word.
        guard delivery.selection?.source != .ocr else { return false }
        if delivery.requirements?.requiresPasteTarget == true { return true }
        let requirement = ActionEligibility.requirement(for: result)
        if requirement == .pasteboardPaste { return true }
        return requirement == .textInsertion
            && delivery.capabilities.standardEditingSurface == .available
            && delivery.capabilities.pasteboardPaste == .unknown
    }

    private func isText(_ result: ActionResult) -> Bool {
        switch result {
        case .text, .presentedText: return true
        default: return false
        }
    }

    /// Top-level dismissal: the popup stays open only when the resolved outcome is `.text` (preview) or `.file`. Mirrors the resolver's
    /// Select step so dismissal matches the delivered outcome. `canPaste` does not matter here.
    private func shouldDismiss(_ result: ActionResult, delivery: DeliveryContext) -> Bool {
        let (effectiveResult, effectiveDelivery) = delivery.consumeDeclaredSecondary(for: result)
        let resolved = ActionResultDelivery.resolve(
            raw: effectiveResult,
            clickIntent: effectiveDelivery.clickIntent,
            capabilities: .unknown,
            delivery: effectiveDelivery.delivery ?? .none,
            preference: effectiveDelivery.userOverride,
            recommendedResult: effectiveDelivery.recommendedResult,
            outputKind: effectiveDelivery.outputKind
        ).result
        if isText(resolved) { return false }
        if case .file = resolved { return false }
        return resolved.dismissesPopup
    }

    /// Runs a leaf action from a per-action hotkey. Reuses the on-screen session if up; otherwise opens on the selection so paste and preview have a delivery context.
    func runBoundAction(_ action: any Action, with context: ActionContext, pasteAvailable: Bool? = nil) {
        guard canPerformAction(action, in: context) else { return }
        if panel?.isVisible != true {
            show(for: context.selection, pasteAvailable: pasteAvailable)
        } else if let pasteAvailable {
            modeStore.canPaste = pasteAvailable
        }
        if ActionIdentity.isAIPreset(action) {
            guard let preset = AIServiceManager.shared.preset(forActionID: action.id) else { return }
            runAIPreset(prompt: AIServiceManager.shared.promptForPreset(preset), title: preset.title, presetID: preset.id)
            return
        }
        runAction(action, with: context, isSecondaryClick: false)
    }

    /// Perform-time gate for clicks, group actions, and hotkeys. Visibility is recomputed from the captured context; source-bound
    /// requirements also check the selection generation and target app.
    func canPerformAction(_ action: any Action, in context: ActionContext) -> Bool {
        guard !action.chrome.displayOnly else { return false }
        guard action.isEnabled(for: context) else { return false }
        guard let ruledAction = action as? any ActionWithRules else { return true }
        let requirements = ruledAction.rules?.requirements ?? ActionRequirements()
        let selection = context.selection
        var capabilities = context.capabilities
        capabilities.targetIsLive = selectionIsCurrent(selection) && isTargetApplicationActive(previousFrontmostApp)
            ? .available : .unavailable
        return ActionEligibility.isSatisfied(
            requirements: requirements,
            selection: selection,
            capabilities: capabilities
        )
    }

    /// Performs an action directly for the right-click path, which the SwiftUI button never fires. Builds the delivery context
    /// from `isSecondaryClick`.
    func runAction(_ action: any Action, with context: ActionContext, isSecondaryClick: Bool) {
        guard canPerformAction(action, in: context) else { return }
        if action.chrome.showsLoading {
            runLoadingAction(action, with: context, isSecondaryClick: isSecondaryClick)
            return
        }
        let clickIntent: ActionResultDelivery.ClickIntent = isSecondaryClick ? .secondary : .primary
        pendingClickIntent = clickIntent
        // Snapshot the declared delivery and title into the DeliveryContext. Pending state stays untouched: no onWillPerformAction precedes this path.
        let delivery = deliverySnapshot(for: action, clickIntent: clickIntent)
        inFlightDeliveryContext = delivery
        recordActionPerformed(action.id)
        let match = action.matchInfo(for: context)
        let performContext = ActionContext(
            selection: context.selection,
            modifiers: context.modifiers,
            isSecondaryClick: isSecondaryClick,
            match: match,
            visibilityMemo: context.visibilityMemo
        )
        Task { @MainActor in
            do {
                let result: ActionResult
                if action.chrome.isInlineResult {
                    if let cached = self.modeStore.inlineResults[action.id] {
                        result = cached.inlineActionResult
                    } else if let activated = await InlineResultActivation.invoke(
                        action: action,
                        context: performContext,
                        sessionID: self.aiSessionID
                    ) {
                        result = activated
                    } else {
                        // A failed or invalid preview never falls back to unrestricted execution.
                        self.inFlightDeliveryContext = nil
                        return
                    }
                } else {
                    result = try await action.perform(performContext)
                }
                let (effectiveResult, effectiveDelivery) = delivery.consumeDeclaredSecondary(for: result)
                if self.shouldDismiss(effectiveResult, delivery: effectiveDelivery) {
                    self.hide()
                }
                self.handleActionResult(effectiveResult, delivery: effectiveDelivery, suppressDeliveryToast: effectiveResult.containsToast)
                self.inFlightDeliveryContext = nil
            } catch {
                Log.presentation.error("Action failed (id \(action.id, privacy: .public)): \(error.localizedDescription)")
                self.handleActionResult(.toast(StatusFeedback(error: error)))
                self.inFlightDeliveryContext = nil
            }
        }
    }

    /// Performs a `showsLoading` action with early close: the popup hides, a spinner toast attaches to its last frame, and the
    /// result settles the toast.
    func runLoadingAction(_ action: any Action, with context: ActionContext, isSecondaryClick: Bool) {
        guard canPerformAction(action, in: context) else { return }
        let clickIntent: ActionResultDelivery.ClickIntent = isSecondaryClick ? .secondary : .primary
        pendingClickIntent = clickIntent
        // Snapshot the declared delivery and title into the DeliveryContext; pending state stays untouched.
        let delivery = deliverySnapshot(for: action, clickIntent: clickIntent)
        inFlightDeliveryContext = delivery
        recordActionPerformed(action.id)
        let match = action.matchInfo(for: context)
        let performContext = ActionContext(
            selection: context.selection,
            modifiers: context.modifiers,
            isSecondaryClick: isSecondaryClick,
            match: match,
            visibilityMemo: context.visibilityMemo
        )
        // Capture before the early hide so the spinner attaches to where the popup actually was.
        let anchorFrame = panel?.frame ?? lastPopupFrame
        if lastToastFocusX == nil {
            captureToastFocusXIfPointerTriggered()
        }
        let focusX = lastToastFocusX
        hide()
        let message = action.chrome.loadingMessage ?? String(localized: "Opening \(action.title)…")
        toastController.showLoading(message: message, anchorFrame: anchorFrame, placement: anchorFrame != nil ? .overlay : nil, preferredX: focusX) { [weak self] in
            self?.cancelActiveTasks()
        }
        let runID = UUID()
        activeLoadingID = runID
        let loadingTask = Task { @MainActor in
            defer {
                if self.activeLoadingID == runID {
                    self.activeLoadingTask = nil
                    self.activeLoadingID = nil
                }
            }
            do {
                let result = try await action.perform(performContext)
                guard !Task.isCancelled else {
                    self.toastController.hide()
                    return
                }
                let (effectiveResult, effectiveDelivery) = delivery.consumeDeclaredSecondary(for: result)
                await self.settleLoadingResult(effectiveResult, delivery: effectiveDelivery, suppressDeliveryToast: effectiveResult.containsToast, completionActionID: action.id)
            } catch is CancellationError {
                Log.presentation.info("Loading action cancelled (id \(action.id, privacy: .public))")
                self.toastController.hide()
            } catch {
                guard !Task.isCancelled else {
                    self.toastController.hide()
                    return
                }
                Log.presentation.error("Action failed (id \(action.id, privacy: .public)): \(error.localizedDescription)")
                await self.settleLoadingResult(.toast(StatusFeedback(error: error)), delivery: delivery)
            }
        }
        activeLoadingTask = loadingTask
    }

    /// Settles a loading action's spinner toast from its result: `.toast` swaps in, a delivery toast swaps in, and other
    /// results fade the spinner. With `suppressDeliveryToast`, the script toast owns the toast (one per run).
    private func settleLoadingResult(_ result: ActionResult, delivery: DeliveryContext, suppressDeliveryToast: Bool = false, completionActionID: String? = nil, isFinalStep: Bool = true) async {
        let (selectedResult, effectiveDelivery) = delivery.consumeDeclaredSecondary(for: result)
        let effectiveSuppressToast = suppressDeliveryToast || selectedResult.containsToast
        switch selectedResult {
        case .toast(var feedback):
            feedback.keepVisible = false
            toastController.show(feedback)
            ActionSoundPolicy.play(owner: completionActionID, isFinalStep: isFinalStep)
        case .openConfiguration(let request):
            toastController.hide()
            presentConfiguration(for: request)
        case .sequence(let items):
            for (index, item) in items.enumerated() {
                let isLast = isFinalStep && index == items.count - 1
                await settleLoadingResult(item, delivery: effectiveDelivery, suppressDeliveryToast: effectiveSuppressToast, completionActionID: completionActionID, isFinalStep: isLast)
            }
        default:
            do {
                let resolved = await resolveDelivery(selectedResult, delivery: effectiveDelivery, suppressDeliveryToast: effectiveSuppressToast)
                guard await requiredPasteTargetIsActive(effectiveDelivery) else {
                    toastController.hide()
                    return
                }
                if let content = resolved.result.textContent {
                    // Preview on a loading action: hide the spinner and re-show the popup as a card at the original selection, re-probing paste.
                    toastController.hide()
                    if let selection = effectiveDelivery.selection {
                        let canPaste = await pasteProbe.canPaste(in: effectiveDelivery.application, policy: effectiveDelivery.policy) ?? false
                        guard await requiredPasteTargetIsActive(effectiveDelivery) else {
                            toastController.hide()
                            return
                        }
                        show(for: selection, pasteAvailable: canPaste)
                        showResultCard(text: content.text, isError: false, title: effectiveDelivery.actionTitle ?? "Action", icon: effectiveDelivery.actionIcon, session: aiSessionID, canFollowUp: false, presentation: content.presentation ?? effectiveDelivery.presentation)
                        LastActionResultStore.shared.record(from: resolved.result)
                    }
                    ActionSoundPolicy.play(owner: completionActionID, isFinalStep: isFinalStep)
                    return
                }
                if case .file(let filePayload) = resolved.result {
                    toastController.hide()
                    if let selection = effectiveDelivery.selection {
                        let canPaste = await pasteProbe.canPaste(in: effectiveDelivery.application, policy: effectiveDelivery.policy) ?? false
                        show(for: selection, pasteAvailable: canPaste)
                        showResultCard(
                            text: filePayload.displayName,
                            isError: false,
                            title: effectiveDelivery.actionTitle ?? filePayload.displayName,
                            icon: effectiveDelivery.actionIcon,
                            session: aiSessionID,
                            canFollowUp: false,
                            file: filePayload
                        )
                    }
                    ActionSoundPolicy.play(owner: completionActionID, isFinalStep: isFinalStep)
                    return
                }
                try await resultHandler.handle(resolved.result, in: panel?.contentView, targetApp: effectiveDelivery.application)
                LastActionResultStore.shared.record(from: resolved.result)
                ActionSoundPolicy.play(owner: completionActionID, result: resolved.result, isFinalStep: isFinalStep)
                let toastToShow: StatusFeedback? = {
                    if let toast = resolved.toast {
                        if case .saveFile = resolved.result {
                            let saveDir = settingsStore.get(.fileSaveLocation)
                            let folderName = !saveDir.isEmpty ? URL(fileURLWithPath: (saveDir as NSString).expandingTildeInPath).lastPathComponent : "Downloads"
                            return StatusFeedback(message: String(localized: "Saved to \(folderName)"), style: .success, symbolName: "arrow.down.circle")
                        }
                        return toast
                    }
                    return nil
                }()
                if let toast = toastToShow, !effectiveSuppressToast {
                    toastController.swapTo(toast)
                } else if !effectiveSuppressToast {
                    toastController.finishLoading()
                }
            } catch {
                await settleLoadingResult(.toast(StatusFeedback(error: error)), delivery: effectiveDelivery)
            }
        }
    }
}
