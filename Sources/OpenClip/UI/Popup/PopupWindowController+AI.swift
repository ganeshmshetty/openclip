// PopupWindowController+AI.swift
// OpenClip
//
// AI prompt execution, follow-up refinement, version stepping, streaming lifecycle, and result-card focus.
import AppKit
import Core

extension PopupWindowController {
    /// Runs a palette instruction on the selection (standalone if `includeContext` is false). `replace` pastes over the selection (⏎);
    /// otherwise the answer streams into the card (⇧⏎).
    func runAIPrompt(_ instruction: String, replace: Bool, includeContext: Bool = true) {
        let replace = replace && currentActionContext?.selection.source != .ocr
        let prompt = PaletteAIPrompt.instruction(from: instruction)
        guard !prompt.isEmpty else { return }
        let taskPrompt = includeContext
            ? PaletteAIPrompt.askAITaskPrompt(for: prompt)
            : PaletteAIPrompt.standaloneQuestionPrompt(for: prompt)
        let inputText: String? = includeContext ? nil : ""
        if replace {
            Log.ai.notice("Running a palette AI prompt, replacing the selection")
            runAIPromptReplacing(prompt: taskPrompt, inputText: inputText)
        } else {
            Log.ai.notice("Running a palette AI prompt into the result card")
            runAIPreset(prompt: taskPrompt, title: PaletteAIPrompt.toolTitle(for: prompt), inputText: inputText)
        }
    }

    /// Saves a palette instruction as a regular custom AI tool (reusing one with the same prompt) and runs it like `runAIPrompt`.
    func saveAndRunAIPrompt(_ instruction: String, replace: Bool) {
        let replace = replace && currentActionContext?.selection.source != .ocr
        let prompt = PaletteAIPrompt.instruction(from: instruction)
        guard !prompt.isEmpty else { return }
        let manager = AIServiceManager.shared
        let existing = manager.preset(matchingPrompt: prompt)
        var preset = existing ?? manager.addCustomPreset(title: PaletteAIPrompt.toolTitle(for: prompt), prompt: prompt)
        recordActionPerformed(AIAction(presetID: preset.id, title: preset.title).id)
        if existing == nil {
            Log.ai.notice("Saved a palette prompt as AI tool \(preset.id, privacy: .public)")
        }

        // A reused tool already has its name; only a newly saved one asks the model for a title.
        let taskPrompt = existing == nil ? PaletteAIPrompt.saveToolTaskPrompt(for: prompt) : prompt
        let onTitle: ((String) -> Void)? = existing == nil ? { cleanTitle in
            let trimmed = cleanTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != preset.title else { return }
            preset.title = trimmed
            manager.updatePreset(preset)
        } : nil

        if replace {
            runAIPromptReplacing(
                prompt: taskPrompt,
                presetID: preset.id,
                loadingMessage: existing == nil ? String(localized: "Saved as AI tool · Replacing…") : nil,
                onGeneratedTitle: onTitle
            )
        } else {
            runAIPreset(
                prompt: taskPrompt,
                title: preset.title,
                presetID: preset.id,
                loadingMessage: existing == nil ? String(localized: "Saved as AI tool · Generating…") : nil,
                onGeneratedTitle: onTitle
            )
        }
    }

    /// Runs `prompt` on the selection and pastes the answer over it, with no card. Copies instead when the target can't paste
    /// or the frontmost app changed.
    func runAIPromptReplacing(prompt: String, presetID: String? = nil, loadingMessage: String? = nil, inputText: String? = nil, onGeneratedTitle: ((String) -> Void)? = nil) {
        guard let context = currentActionContext else {
            Log.ai.error("Cannot replace with AI: currentActionContext is nil")
            return
        }
        activeAIPresetID = presetID
        activeStreamingTask?.cancel()
        activeStreamingTask = nil

        let selection = context.selection
        let selectionText = inputText ?? selection.text
        let anchorFrame = panel?.frame ?? lastPopupFrame
        let targetCanPaste = PasteAvailability.effective(policy: selection.appPolicy, probe: modeStore.canPaste)
        let sourceBundleID = selection.sourceApp.bundleID
        let savedDelivery = deliverySnapshot()

        captureToastFocusXIfPointerTriggered()
        let focusX = lastToastFocusX
        hide()
        let session = aiSessionID
        toastController.showLoading(message: loadingMessage ?? String(localized: "Replacing…"), anchorFrame: anchorFrame, placement: anchorFrame != nil ? .overlay : nil, preferredX: focusX) { [weak self] in
            self?.cancelActiveTasks()
        }

        let task = Task { @MainActor in
            self.modeStore.isProcessingAI = true
            defer {
                if !Task.isCancelled {
                    self.activeStreamingTask = nil
                    self.modeStore.isProcessingAI = false
                }
            }
            do {
                let provider = AIServiceManager.shared.provider(forPresetID: self.activeAIPresetID)
                var accumulated = ""
                var didExtractTitle = false
                for try await chunk in provider.processStream(prompt: prompt, text: selectionText) {
                    guard !Task.isCancelled, session == self.aiSessionID else {
                        self.toastController.hide()
                        return
                    }
                    accumulated += chunk
                    if !didExtractTitle,
                       let generated = AIRequestSupport.extractTitleText(accumulated), !generated.isEmpty {
                        didExtractTitle = true
                        onGeneratedTitle?(generated)
                    }
                }
                guard !Task.isCancelled, session == self.aiSessionID else {
                    self.toastController.hide()
                    return
                }
                if !didExtractTitle,
                   let generated = AIRequestSupport.extractTitleText(accumulated), !generated.isEmpty {
                    didExtractTitle = true
                    onGeneratedTitle?(generated)
                }
                let answer = AIRequestSupport.extractResultText(accumulated)
                guard !answer.isEmpty else { throw AIError.invalidResponse }
                let stillInSourceApp: Bool
                if let sourceApp = Self.liveSourceApplication(for: selection.sourceApp),
                   sourceApp.activationPolicy != .regular {
                    stillInSourceApp = await self.targetActiveChecker(sourceApp)
                } else {
                    stillInSourceApp = sourceBundleID == nil || self.frontmostBundleIDProvider() == sourceBundleID
                }
                guard !Task.isCancelled, session == self.aiSessionID else {
                    self.toastController.hide()
                    return
                }
                let pastes = targetCanPaste != false && stillInSourceApp
                self.handleActionResult(pastes ? .paste(answer) : .copy(answer), delivery: savedDelivery, suppressDeliveryToast: true)
                let message = pastes
                    ? String(localized: "Replaced with AI result")
                    : (stillInSourceApp ? String(localized: "Copied AI result") : String(localized: "Copied — the app changed"))
                self.toastController.show(StatusFeedback(message: message, style: .success, symbolName: "sparkle"), anchorFrame: anchorFrame)
            } catch is CancellationError {
                self.toastController.hide()
            } catch let error as AIError where error == .cancelled {
                self.toastController.hide()
            } catch {
                guard !Task.isCancelled, session == self.aiSessionID else {
                    self.toastController.hide()
                    return
                }
                Log.ai.error("Replacing with AI failed: \(error.localizedDescription)")
                self.toastController.show(StatusFeedback(error: error), anchorFrame: anchorFrame)
            }
        }
        activeStreamingTask = task
    }

    /// Runs a follow-up instruction on the card's current text. The card re-streams in place and diffs against the text it ran on.
    func runFollowUp(_ instruction: String) {
        guard let card = modeStore.resultCard, !card.isStreaming, !card.isError, currentActionContext != nil else { return }
        let prompt = PaletteAIPrompt.instruction(from: instruction)
        guard !prompt.isEmpty else { return }
        Log.ai.notice("Running a follow-up instruction in the result card")
        refineCard(card, prompt: prompt)
    }

    /// Moves the card one result back (-1) or forward (+1) in the session. The next follow-up continues from the shown result.
    func stepVersion(_ delta: Int) {
        guard var conversation = cardConversation, let card = modeStore.resultCard, !card.isStreaming, !card.isError else { return }
        if delta < 0 {
            guard conversation.steps.count > 1 else { return }
            redoSteps.append(conversation.steps.removeLast())
        } else {
            guard let step = redoSteps.popLast() else { return }
            conversation.steps.append(step)
        }
        setCardConversation(conversation)
        guard let shown = conversation.steps.last?.result else { return }
        if !shown.isEmpty {
            LastActionResultStore.shared.record(.plain(shown))
        }
        showResultCard(text: shown, isError: false, title: card.title, icon: card.icon, isStreaming: false, session: aiSessionID, originalText: card.original, overrideOriginal: true)
    }

    /// Runs a follow-up inside the card: nothing hides, and the previous answer stays dimmed until the first chunk. Esc cancels;
    /// a failure restores the previous answer.
    private func refineCard(_ previous: ResultCardPayload, prompt: String) {
        activeStreamingTask?.cancel()
        activeStreamingTask = nil
        let session = aiSessionID
        let sourceText = previous.text
        let conversation = cardConversation
            ?? AIConversation(original: previous.original ?? sourceText, steps: [])
        refiningPrevious = previous
        modeStore.isProcessingAI = true
        freezeCardSizeForRefinement()
        modeStore.resultCard = ResultCardPayload(
            text: sourceText,
            isError: false,
            title: previous.title,
            icon: nil,
            isStreaming: true,
            original: previous.original,
            isRefining: true
        )

        let task = Task { @MainActor in
            defer {
                if !Task.isCancelled {
                    self.activeStreamingTask = nil
                    self.modeStore.isProcessingAI = false
                }
            }
            // The card is the only render target; chunks after leaving content mode or session end are dropped.
            @MainActor func stillRefining() -> Bool {
                if Task.isCancelled { return false }
                if session != self.aiSessionID { return false }
                if self.modeStore.mode != .content { return false }
                return self.refiningPrevious != nil
            }
            do {
                let provider = AIServiceManager.shared.provider(forPresetID: self.activeAIPresetID)
                var accumulated = ""
                let activeTitle = previous.title
                for try await chunk in provider.processStream(refining: conversation, instruction: prompt, currentText: sourceText) {
                    guard stillRefining() else { return }
                    accumulated += chunk
                    let cleaned = AIRequestSupport.extractResultText(accumulated)
                    if !cleaned.isEmpty {
                        self.showResultCard(text: cleaned, isError: false, title: activeTitle, isStreaming: true, session: session, originalText: previous.original, overrideOriginal: true)
                    }
                }
                guard stillRefining() else { return }
                let finalResponse = AIRequestSupport.extractResultText(accumulated)
                if finalResponse.isEmpty {
                    self.restoreRefiningCard()
                    if let anchor = self.openWindowToastAnchor {
                        self.toastController.show(StatusFeedback(message: String(localized: "No response generated"), style: .error), anchorFrame: anchor.frame, placement: anchor.placement, avoidanceRects: anchor.avoidance, preferredX: anchor.preferredX)
                    } else {
                        self.toastController.show(StatusFeedback(message: String(localized: "No response generated"), style: .error))
                    }
                } else {
                    self.refiningPrevious = nil
                    self.redoSteps = []
                    self.setCardConversation(conversation.appending(instruction: prompt, result: finalResponse))
                    self.showResultCard(text: finalResponse, isError: false, title: activeTitle, isStreaming: false, session: session, originalText: previous.original, overrideOriginal: true)
                    LastActionResultStore.shared.record(.plain(finalResponse))
                }
            } catch is CancellationError {
                // cancelFollowUp / hide already put the card back or took it down.
            } catch let error as AIError where error == .cancelled {
                // Same as above: cancelFollowUp / hide already restored the card.
            } catch {
                guard stillRefining() else { return }
                Log.ai.error("Follow-up failed in the result card: \(error.localizedDescription)")
                self.restoreRefiningCard()
                if let anchor = self.openWindowToastAnchor {
                    self.toastController.show(StatusFeedback(error: error), anchorFrame: anchor.frame, placement: anchor.placement, avoidanceRects: anchor.avoidance, preferredX: anchor.preferredX)
                } else {
                    self.toastController.show(StatusFeedback(error: error))
                }
            }
        }
        activeStreamingTask = task
    }

    /// Freezes the card at its current size so streaming refinements don't re-measure it per chunk. The body scrolls if needed.
    /// A card the user already resized is left alone.
    private func freezeCardSizeForRefinement() {
        guard !modeStore.isSurfaceUserSized, let panel else { return }
        let frozen = Self.cardSize(forPanelSize: panel.frame.size)
        let scale = currentPopupScale
        guard frozen.width >= PopupMetrics.aiCardMinWidth * scale, frozen.height >= PopupMetrics.aiCardMinHeight * scale else { return }
        modeStore.resultCardSize = frozen
        modeStore.isSurfaceUserSized = true
    }

    /// The card's size inside a panel frame: the panel minus the transparent shadow ring.
    static func cardSize(forPanelSize size: CGSize) -> CGSize {
        CGSize(width: size.width - 2 * PopupMetrics.popupShadowInset, height: size.height - 2 * PopupMetrics.popupShadowInset)
    }

    /// Puts the answer the follow-up was refining back, settled, with the field focused again.
    private func restoreRefiningCard() {
        guard let previous = refiningPrevious else { return }
        refiningPrevious = nil
        modeStore.isProcessingAI = false
        showResultCard(text: previous.text, isError: previous.isError, title: previous.title, icon: previous.icon, isStreaming: false, session: aiSessionID, originalText: previous.original, overrideOriginal: true, canFollowUp: previous.canFollowUp)
    }

    /// Esc while a follow-up streams: stop it and keep the previous answer on screen.
    func cancelFollowUp() {
        guard refiningPrevious != nil else { return }
        Log.ai.info("Follow-up cancelled in the result card")
        activeStreamingTask?.cancel()
        activeStreamingTask = nil
        restoreRefiningCard()
    }

    /// Gives a settled card keyboard focus on the next run-loop turn. A @FocusState request during
    /// the mode change is dropped on macOS, so the follow-up field (or the card's AppKit catcher)
    /// is made first responder directly.
    func focusResultCard() {
        guard let panel, panel.isVisible, modeStore.mode == .content else { return }
        if let field = panel.contentView?.firstDescendant(ofType: NSTextField.self, where: \.isEditable) {
            panel.makeFirstResponder(field)
            return
        }
        guard let catcher = panel.contentView?.firstDescendant(ofType: ResultCardKeyCatcher.CatcherView.self) else { return }
        guard panel.firstResponder !== catcher else { return }
        // Never steal focus from an editable field or a preview that owns its own keyboard input.
        if panel.firstResponder is NSTextView || panel.firstResponder is NSTextField { return }
        panel.makeFirstResponder(catcher)
    }

    func runAIPreset(prompt: String, title: String, presetID: String? = nil, loadingMessage: String? = nil, inputText: String? = nil, onGeneratedTitle: ((String) -> Void)? = nil) {
        activeAIPresetID = presetID
        guard let context = currentActionContext else {
            Log.ai.error("Cannot run AI preset: currentActionContext is nil")
            return
        }
        activeStreamingTask?.cancel()
        activeStreamingTask = nil

        let selection = context.selection
        let selectionText = inputText ?? selection.text
        let originalForCard = inputText != nil ? (inputText!.isEmpty ? nil : inputText) : nil
        let overrideOriginal = inputText != nil
        let anchorFrame = panel?.frame ?? lastPopupFrame
        let targetCanPaste = PasteAvailability.effective(policy: selection.appPolicy, probe: modeStore.canPaste)

        captureToastFocusXIfPointerTriggered()
        let focusX = lastToastFocusX
        hide()
        let session = aiSessionID

        toastController.showLoading(message: loadingMessage ?? String(localized: "Generating…"), anchorFrame: anchorFrame, placement: anchorFrame != nil ? .overlay : nil, preferredX: focusX) { [weak self] in
            self?.cancelActiveTasks()
        }

        let task = Task { @MainActor in
            self.modeStore.isProcessingAI = true
            defer {
                if !Task.isCancelled {
                    self.activeStreamingTask = nil
                    self.modeStore.isProcessingAI = false
                }
            }

            var hasYielded = false
            var activeTitle = title
            var didExtractTitle = false

            do {
                let provider = AIServiceManager.shared.provider(forPresetID: self.activeAIPresetID)

                var accumulated = ""

                for try await chunk in provider.processStream(prompt: prompt, text: selectionText) {
                    guard !Task.isCancelled, session == self.aiSessionID else {
                        self.toastController.hide()
                        return
                    }
                    accumulated += chunk
                    if !didExtractTitle,
                       let newTitle = AIRequestSupport.extractTitleText(accumulated), !newTitle.isEmpty {
                        didExtractTitle = true
                        activeTitle = newTitle
                        onGeneratedTitle?(newTitle)
                    }
                    let cleaned = AIRequestSupport.extractResultText(accumulated)
                    if !cleaned.isEmpty {
                        if !hasYielded {
                            hasYielded = true
                            self.toastController.hide()
                            let canPaste = targetCanPaste
                            guard !Task.isCancelled, session == self.aiSessionID else { return }
                            self.show(for: selection, pasteAvailable: canPaste, preservingSessionID: session, streamingTask: self.activeStreamingTask)
                        }
                        self.showResultCard(text: cleaned, isError: false, title: activeTitle, isStreaming: true, session: session, originalText: originalForCard, overrideOriginal: overrideOriginal)
                    }
                }

                guard !Task.isCancelled, session == self.aiSessionID else {
                    self.toastController.hide()
                    return
                }
                self.toastController.hide()
                if !didExtractTitle,
                   let newTitle = AIRequestSupport.extractTitleText(accumulated), !newTitle.isEmpty {
                    didExtractTitle = true
                    activeTitle = newTitle
                    onGeneratedTitle?(newTitle)
                }
                let finalResponse = AIRequestSupport.extractResultText(accumulated)
                if finalResponse.isEmpty {
                    if !hasYielded {
                        let canPaste = targetCanPaste
                        guard !Task.isCancelled, session == self.aiSessionID else { return }
                        self.show(for: selection, pasteAvailable: canPaste, preservingSessionID: session, streamingTask: self.activeStreamingTask)
                        self.showResultCard(text: "No response generated", isError: true, title: activeTitle, isStreaming: false, session: session, originalText: originalForCard, overrideOriginal: overrideOriginal)
                    }
                } else {
                    if !hasYielded {
                        let canPaste = targetCanPaste
                        guard !Task.isCancelled, session == self.aiSessionID else { return }
                        self.show(for: selection, pasteAvailable: canPaste, preservingSessionID: session, streamingTask: self.activeStreamingTask)
                    }
                    // A fresh run starts the card's session history; refineCard extends it.
                    self.redoSteps = []
                    if inputText == nil {
                        self.setCardConversation(AIConversation(original: selectionText, steps: [.init(instruction: prompt, result: finalResponse)]))
                    } else {
                        self.setCardConversation(AIConversation(original: finalResponse, steps: [.init(instruction: prompt, result: finalResponse)]))
                    }
                    self.showResultCard(text: finalResponse, isError: false, title: activeTitle, isStreaming: false, session: session, originalText: originalForCard, overrideOriginal: overrideOriginal)
                    LastActionResultStore.shared.record(.plain(finalResponse))
                    ActionSoundPolicy.play(owner: presetID.map { AIAction(presetID: $0, title: "").id })
                }
            } catch is CancellationError {
                Log.ai.info("AI streaming cancelled")
                self.toastController.hide()
            } catch {
                guard !Task.isCancelled, session == self.aiSessionID else {
                    self.toastController.hide()
                    return
                }
                self.toastController.hide()
                Log.ai.error("AI preset execution failed: \(error.localizedDescription)")
                if !hasYielded {
                    let canPaste = targetCanPaste
                    guard !Task.isCancelled, session == self.aiSessionID else { return }
                    self.show(for: selection, pasteAvailable: canPaste, preservingSessionID: session, streamingTask: self.activeStreamingTask)
                }
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                self.showResultCard(text: message, isError: true, title: title, isStreaming: false, session: session, originalText: originalForCard, overrideOriginal: overrideOriginal)
            }
        }
        activeStreamingTask = task
    }
}
