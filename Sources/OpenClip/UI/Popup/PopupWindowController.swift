// PopupWindowController.swift
// OpenClip
//
// Manages the popup panel's lifecycle, event tracking, placement, and animation.
// Modes: actions bar <-> search palette <-> result card. Search mode makes the panel key and restores
// focus to the previous app on exit. Content mode is also key, with Esc owned by the SwiftUI card.
// `cardIsModal` suppresses automatic dismissal until the user answers (Copy, Paste, or Esc).
// Result trees are walked by handleActionResult: presentation renders here, leaf effects route to
// DefaultActionResultHandler, and dismissal is decided once via ActionResult.dismissesPopup.
import AppKit
import SwiftUI
import Combine
import Core
import OpenSelection

@MainActor
public class PopupWindowController {
    var panel: PopupPanel?
    var reduceMotionProvider: @MainActor () -> Bool = {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    lazy var widthMorph = FloatingBarMorph(
        host: makeWidthMorphHost(),
        reduceMotion: { [weak self] in self?.reduceMotionProvider() ?? false },
        settleDelay: PopupMetrics.pageMorphSettleDelay
    )
    // Re-shows keep the AI session but invalidate pending Space recovery from an earlier presentation.
    private let spaceRecovery = PanelSpaceRecovery<PopupPanel>(
        label: "popup",
        maxAttempts: PopupWindowController.maxSpaceRecoveryAttempts,
        delay: .milliseconds(150)
    )
    var presentationAttemptID: UUID { spaceRecovery.ensurePresentation() }
    private var didAttemptSpaceRecovery = false
    private var spaceRecoveryAttempts = 0
    private var spaceRecoveryCheckTask: Task<Void, Never>?
    private static let maxSpaceRecoveryAttempts = 2
    private var globalEventMonitor: Any?
    private var localEventMonitor: Any?
    var currentContext: SelectionContext?
    public var sourceAppBundleID: String? { currentContext?.sourceApp.bundleID }
    var currentActionContext: ActionContext?
    private var cardAbove = false
    /// Popup display mode (actions bar ↔ search palette ↔ result card), observed by PopupView.
    public let modeStore = PopupModeStore()
    private var cancellables = Set<AnyCancellable>()

    /// Frontmost app before the panel became key (search or content); captured once per session in
    /// show(for:), reactivated on exitKeyMode/hide, cleared only by hide().
    var previousFrontmostApp: NSRunningApplication?

    /// Frame of the main bar prior to entering search mode, so exitSearch() can restore exact placement.
    private var preSearchFrame: NSRect?

    /// Opened directly into search (e.g. by shortcut): exitSearch() dismisses instead of falling back to the bar.
    public private(set) var openedDirectlyInSearch: Bool = false

    /// Session start time. `workspaceDidActivateApp` ignores activations within ~300 ms, when a clipboard manager's queued activation can arrive.
    var sessionShowTime: TimeInterval = 0

    var hoveredAction: (any Action)?
    /// Stable ID of the hovered main-bar control (action ID, `"bar.search"`, or `"bar.chevron.*"`).
    private(set) var hoveredBarTargetID: String?
    /// Left-to-right visual slot index of the hovered main-bar control, matching `ActiveSubGroupState.parentIndex`.
    var hoveredBarSlotIndex: Int?
    /// Latest rendered button frames keyed by target in `popupHoverSpace`, reported by `PopupView`.
    private(set) var barHoverFrames: [PopupHoverTarget: CGRect] = [:]
    /// Latest page index rendered by `PopupView` so double-tap and chevron clicks stay in sync.
    private(set) var lastVisibleMainBarPage: Int = 0
    /// Screen-space cursor location frozen on the last keyboard action so resize/page-shift relayout under a stationary pointer doesn't hijack focus.
    var keyboardPointerFreezeOrigin: CGPoint? = nil
    var commandHintsDelayTask: Task<Void, Never>?
    var commandHintsDelayNanoseconds: UInt64 = 180_000_000

    /// Last two pointer samples for sub-bar menu-aim. `previous` is the sample before `latest`.
    var latestPointerLocation: CGPoint?
    var previousPointerLocation: CGPoint?
    var lastPointerMoveTime: TimeInterval?
    var pendingGroupAim: PendingGroupAim?
    var groupAimRestTask: Task<Void, Never>?

    private var isMenuTracking = false

    /// Tracks whether a right-click mouse-down originated within the popup bar.
    private var isRightClickInProgress = false

    /// Click intent of the latest bar/palette action (left vs right/⇧). Snapshotted into a `DeliveryContext` when the action performs.
    var pendingClickIntent: ActionResultDelivery.ClickIntent = .primary

    /// Metadata of the latest bar/palette action. Set just before it runs; consumed once by the next `deliverResult`.
    var pendingAction: PendingActionMetadata? = nil

    var pendingDelivery: ActionDelivery? {
        get { pendingAction?.delivery }
        set { updatePendingAction { $0.delivery = newValue } }
    }
    var pendingActionTitle: String? {
        get { pendingAction?.title }
        set { updatePendingAction { $0.title = newValue } }
    }
    var pendingActionRecommendedResult: ActionResultDeliveryMode? {
        get { pendingAction?.recommendedResult }
        set { updatePendingAction { $0.recommendedResult = newValue } }
    }
    var pendingActionOutputKind: ActionOutputKind? {
        get { pendingAction?.outputKind }
        set { updatePendingAction { $0.outputKind = newValue } }
    }

    private func updatePendingAction(_ mutate: (inout PendingActionMetadata) -> Void) {
        var meta = pendingAction ?? PendingActionMetadata()
        mutate(&meta)
        pendingAction = meta.isEmpty ? nil : meta
    }

    /// Delivery context snapshotted before an action performs. Kept across hide() so async actions deliver with it.
    var inFlightDeliveryContext: DeliveryContext? = nil

    /// Settable in `init` so the effect-delivery tests can inject a recording handler.
    var resultHandler: ActionResultHandler

    /// The card a follow-up refines, kept so cancel or failure can restore it. Non-nil only while in flight.
    var refiningPrevious: ResultCardPayload?

    /// Session history handed to follow-ups as labelled context.
    internal private(set) var cardConversation: AIConversation? {
        didSet { if cardConversation == nil { redoSteps = [] } }
    }

    /// Results undone with the version switcher, newest last; a new follow-up discards them.
    var redoSteps: [AIConversation.Step] = []

    internal private(set) var lastDeliveryStatus: SelectionTriggerStatus?

    func setCardConversation(_ conversation: AIConversation?) {
        cardConversation = conversation
    }

    func setLastDeliveryStatus(_ status: SelectionTriggerStatus?) {
        lastDeliveryStatus = status
    }

    func setHoveredBarState(action: (any Action)?, targetID: String?, slotIndex: Int?) {
        hoveredAction = action
        hoveredBarTargetID = targetID
        hoveredBarSlotIndex = slotIndex
    }

    func setBarNavigationContext(frames: [PopupHoverTarget: CGRect], visiblePage: Int) {
        barHoverFrames = frames
        lastVisibleMainBarPage = visiblePage
    }

    /// Frontmost-app provider; injectable for app-switching tests.
    var frontmostApplicationProvider: @MainActor () -> NSRunningApplication? = {
        NSWorkspace.shared.frontmostApplication
    }

    /// Async active-target verifier for non-activating panels; injectable for tests.
    var targetActiveChecker: @MainActor (NSRunningApplication) async -> Bool = { targetApp in
        await ApplicationFocus.isApplicationActive(targetApp)
    }

    /// Resolves a live non-self `NSRunningApplication` from a recorded `TargetApp`, verifying its
    /// bundle identifier so a reused PID after process exit cannot redirect delivery to another app.
    static func liveSourceApplication(for sourceApp: TargetApp) -> NSRunningApplication? {
        guard let pid = sourceApp.pid,
              pid > 0,
              let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else {
            return nil
        }
        if let expectedBundleID = sourceApp.bundleID, app.bundleIdentifier != expectedBundleID {
            return nil
        }
        return app
    }

    /// Paste-support probe; injectable for tests.
    let pasteProbe: PasteAvailabilityProbing

    /// Focused-element editability probe for sessions that start without a selection; injectable for tests.
    private let editabilityProbe: @MainActor () async -> Bool?

    /// Capabilities from the last shown session. A completion paste delivered after `hide()` still
    /// knows where the session pointed; liveness is rechecked at delivery. The session ID keeps a
    /// late editability probe from leaking into a later session.
    var lastCapabilities: TargetCapabilities = .unknown
    var lastCapabilitiesSession: UUID?

    /// Toast surface for statuses and the paste→copy notice. Independent of the panel, so it shows after hide().
    let toastController: ToastPanelController
    private var captureToastPresentationID: UUID?
    private var isCaptureToastCurrent: Bool {
        guard let captureToastPresentationID else { return false }
        return toastController.presentationID == captureToastPresentationID
    }

    /// The standalone floating panel hosting group sub-actions and AI tool presets.
    public let subBarController: SubBarPanelController

    /// Screen-space tooltip surface shared with the sub-bar controller; sits above both bar panels to escape clipping.
    public let tooltipController: TooltipPanelController

    /// The resolved active actions for the current session, used for sub-action resolution.
    var currentActions: [any Action]? = nil
    /// Search catalog computed/reused once per presentation, shared by the bar and palette.
    private var currentSearchCatalog: [any Action]? = nil

    /// Last on-screen popup frame (screen coords), kept after hide() so toasts stay where the popup was.
    var lastPopupFrame: NSRect?
    /// Horizontal pointer coordinate captured on mouse-triggered actions so toasts align with the clicked button.
    var lastToastFocusX: CGFloat?
    var pointerLocationProvider: @MainActor () -> CGPoint = { NSEvent.mouseLocation }

    /// Settings store for the per-click result-delivery preference.
    let settingsStore: SettingsStore

    /// Session token for AI streaming, bumped by hide() and show(for:). Chunks from an abandoned stream are dropped on mismatch.
    public private(set) var aiSessionID = UUID()
    /// Deactivated synchronously on `show()` replacement or `hide()` so superseded `PopupView` instances stop firing callbacks.
    private var activeViewLifetime: PopupViewLifetime?

    /// Live AI stream for the session, cancelled directly by hide() rather than via SwiftUI teardown, which can race AppKit's hide().
    var activeStreamingTask: Task<Void, Never>?
    var activeAIPresetID: String?

    /// Active loading action task reference so clicking the loading toast can cancel in-flight execution.
    var activeLoadingTask: Task<Void, Never>?
    var activeLoadingID: UUID?

    /// Suppresses distance-based auto-dismiss during the onboarding sandbox.
    public var isOnboardingVisible: Bool = false

    /// Trackpad scroll accumulator, so resting palms or finger-lift micro-scrolls don't dismiss.
    private var accumulatedScrollDelta: CGFloat = 0

    private enum ActivePaginationClaim: Equatable {
        case surface(PopupPageSurface)
        case outside
    }

    /// Horizontal trackpad/Magic Mouse gesture recognizer for bar pagination.
    private var pageSwipeRecognizer = PopupPageSwipeRecognizer()
    /// Surface (or explicit outside start) claimed by the active gesture through momentum and panel resizing.
    private var activePaginationClaim: ActivePaginationClaim?

    /// True while a detached interactive surface is open (`ActionResult.suspendsScrollDismissal`). Cleared when the session ends.
    var isScrollDismissalSuspended = false
    private var distanceDismissGraceUntil: TimeInterval?
    /// Delays sub-bar auto-open right after a main-bar swipe so it doesn't appear while the bar settles.
    var suppressSubBarDwellUntil: TimeInterval = 0

    public init(resultHandler: ActionResultHandler = DefaultActionResultHandler(),
                 pasteProbe: PasteAvailabilityProbing = PasteAvailabilityProbe(),
                 editabilityProbe: @escaping @MainActor () async -> Bool? = {
                     await AppSelectionCenter.shared.canEdit(in: NSWorkspace.shared.frontmostApplication)
                 },
                 toastController: ToastPanelController = ToastPanelController(),
                 subBarController: SubBarPanelController = SubBarPanelController(),
                 tooltipController: TooltipPanelController = .shared,
                 settingsStore: SettingsStore = DefaultSettingsStore.shared) {
        self.resultHandler = resultHandler
        self.pasteProbe = pasteProbe
        self.editabilityProbe = editabilityProbe
        self.toastController = toastController
        self.subBarController = subBarController
        self.tooltipController = tooltipController
        self.settingsStore = settingsStore

        self.subBarController.onDismiss = { [weak self] in
            self?.clearPendingGroupAim()
            self?.modeStore.isSubBarActive = false
            self?.modeStore.activeSubGroupID = nil
            self?.updateToastPlacement()
        }

        // Sub-bar tracking areas feed hover when event monitors can't see the pointer (e.g. over another app's fullscreen Space).
        self.subBarController.onTrackingMouseMoved = { [weak self] in self?.handleTrackingMouseMoved() }
        self.subBarController.shouldFreezePointerHover = { [weak self] loc in
            self?.shouldIgnoreStationaryPointerDuringKeyboardNav(loc) ?? false
        }

        modeStore.$isSubBarActive.sink { [weak self] _ in
            guard let self, let panel = self.panel else { return }
            if self.modeStore.mode == .actions {
                panel.pinBottomEdgeOnResize = self.modeStore.searchResultsAbove
            }
        }.store(in: &cancellables)
    }

    /// Sessions that open without a selected range have no selection read to source editability
    /// from. Ask the focused element once, without delaying the popup; delivery reads the updated
    /// context, so a paste result still lands only where text can be inserted.
    private func refreshTargetEditability(attemptID: UUID) {
        Task { [weak self] in
            guard let self, !self.ownOverlayCouldOwnAXFocus else { return }
            let editable: Bool?
            if let sourcePID = self.currentContext?.sourceApp.pid, sourcePID > 0,
               let sourceApp = NSRunningApplication(processIdentifier: sourcePID) {
                editable = await AppSelectionCenter.shared.canEdit(in: sourceApp)
            } else {
                editable = await self.editabilityProbe()
            }
            guard let editable else { return }
            guard self.presentationAttemptID == attemptID else { return }
            // Record the answer even if the popup already hid: a loading action may deliver after
            // the probe finishes.
            self.lastCapabilities.textInsertion = editable ? .available : .unavailable
            guard let context = self.currentContext, context.isEditable == nil else { return }
            let updated = context.with(isEditable: editable)
            self.currentContext = updated
            self.lastCapabilities = updated.targetCapabilities()
            if let existing = self.currentActionContext {
                let updatedContext = ActionContext(
                    selection: updated,
                    modifiers: existing.modifiers,
                    isSecondaryClick: existing.isSecondaryClick,
                    match: existing.match,
                    pasteTargetAvailable: existing.pasteTargetAvailable,
                    visibilityMemo: existing.visibilityMemo
                )
                self.currentActionContext = updatedContext
                self.currentSearchCatalog = ActionCoordinator.shared.searchCatalog(for: updatedContext)
            }
        }
    }

    /// The focused-element AX read resolves whatever window owns focus, and our SwiftUI overlay
    /// must never be walked off-main. Unknown editability keeps the safe paste→copy fallback.
    private var ownOverlayCouldOwnAXFocus: Bool {
        if let panel, panel.isVisible, panel.isKeyWindow { return true }
        return NSApp.isActive && NSApp.windows.contains { $0.isVisible && !$0.frame.isEmpty }
    }

    /// Starts the paste-availability probe (rules first, then AX), run in parallel with selection retrieval. Not cached,
    /// since paste depends on focus context, unless a per-app rule answers definitively.
    public func preparePasteProbe(for app: NSRunningApplication?, policy: AppPolicyContext) -> Task<Bool?, Never> {
        Task { @MainActor in
            await pasteProbe.canPaste(in: app, policy: policy)
        }
    }

    public func show(for context: SelectionContext, pasteAvailable: Bool? = nil, initialMode: PopupMode = .actions) {
        show(for: context, pasteAvailable: pasteAvailable, preservingSessionID: nil, streamingTask: nil, initialMode: initialMode, prewarm: nil)
    }

    func show(for context: SelectionContext, pasteAvailable: Bool?, initialMode: PopupMode = .actions, prewarm: PopupPrewarmHandoff?) {
        show(for: context, pasteAvailable: pasteAvailable, preservingSessionID: nil, streamingTask: nil, initialMode: initialMode, prewarm: prewarm)
    }

    func show(for context: SelectionContext, pasteAvailable: Bool?, preservingSessionID: UUID?, streamingTask: Task<Void, Never>?, initialMode: PopupMode = .actions, prewarm: PopupPrewarmHandoff? = nil) {
        ActionSound.prepareIfEnabled()
        let attemptID = spaceRecovery.beginPresentation()
        spaceRecoveryCheckTask?.cancel()
        spaceRecoveryCheckTask = nil
        didAttemptSpaceRecovery = false
        spaceRecoveryAttempts = 0
        let evaluator = InlineResultEvaluator.shared
        let aiSession: UUID
        if let preservingSessionID {
            aiSession = preservingSessionID
            aiSessionID = preservingSessionID
            activeStreamingTask = streamingTask
        } else {
            // Cancel the previous session's stream and bump the token so late chunks are dropped.
            activeStreamingTask?.cancel()
            activeStreamingTask = nil
            activeLoadingTask?.cancel()
            activeLoadingTask = nil
            evaluator.cancelSession(aiSessionID)
            aiSession = UUID()
            aiSessionID = aiSession
        }

        isMenuTracking = false
        lastToastFocusX = nil
        let selectionContext = Self.anchoredContext(context.with(
            pasteTargetAvailable: PasteAvailability.effective(policy: context.appPolicy, probe: pasteAvailable)
        ))
        currentContext = selectionContext
        if isCaptureToastCurrent { toastController.hide() }
        captureToastPresentationID = nil
        sessionShowTime = ProcessInfo.processInfo.systemUptime
        distanceDismissGraceUntil = context.source == .ocr
            ? sessionShowTime + PopupMetrics.ocrArrivalDismissalGrace
            : nil

        // Capture the source app once per session. Skip when OpenClip itself is frontmost: storing ourselves loses the real source app.
        captureFrontmostAppIfNeeded()

        let matchingPrewarm = prewarm.flatMap { $0.matches(selectionContext) ? $0 : nil }
        let actionContext = ActionContext(
            selection: selectionContext,
            modifiers: [],
            visibilityMemo: matchingPrewarm?.visibilityMemo
        )
        let searchCatalog = matchingPrewarm?.searchCatalog
            ?? ActionCoordinator.shared.searchCatalog(for: actionContext)
        currentActionContext = actionContext
        currentSearchCatalog = searchCatalog
        lastCapabilities = actionContext.capabilities
        lastCapabilitiesSession = attemptID
        if selectionContext.isEditable == nil {
            refreshTargetEditability(attemptID: attemptID)
        }
        let availableActions = ActionCoordinator.shared.resolveActions(for: actionContext)

        let panel = self.panel ?? PopupPanel()
        self.panel = panel
        panel.widthMorph = widthMorph
        widthMorph.reset()
        // A fresh show is placed as-is; enterSearch() re-enables pinning for growth.
        panel.pinBottomEdgeOnResize = false
        panel.releasesBottomPinAfterGrowth = false
        modeStore.resultCardSize = nil
        modeStore.isSurfaceUserSized = false
        if preservingSessionID == nil {
            modeStore.isCardPinned = false
            hasUserMovedCard = false
            modeStore.resultCard = nil
        }
        preSearchFrame = nil
        openedDirectlyInSearch = (initialMode == .search)
        isScrollDismissalSuspended = false

        let rawAlignment = settingsStore.get(SettingKey.popupAlignment)
        let alignment = PopupBarAlignment(rawValue: rawAlignment) ?? .left
        let rawVertical = settingsStore.get(SettingKey.popupVerticalPosition)
        let verticalPosition = PopupVerticalPosition(rawValue: rawVertical) ?? .auto

        // Card direction from the real screen position. A shortcut-opened palette anchors on the selection and honors the same placement prefs as the bar.
        let screen = PopupPositioner.screen(containing: selectionContext.cursorPosition) ?? NSScreen.main
        let screenBounds = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        panel.heightCap = initialMode == .search ? screenBounds.height : PopupMetrics.popupMaxHeight
        let probeWidth = initialMode == .search ? currentSearchPanelWidth : 320
        let tempFrame = PopupPositioner.calculateFrame(
            for: selectionContext,
            popupSize: CGSize(width: probeWidth, height: 50),
            in: screenBounds,
            alignment: alignment,
            verticalPosition: verticalPosition
        )
        cardAbove = PopupPositioner.prefersCardAbove(frame: tempFrame, screenBounds: screenBounds)

        modeStore.mode = initialMode
        PaletteRowShortcuts.setActive(initialMode == .search)
        modeStore.keyboardNavigation = PopupKeyboardNavigationState()
        modeStore.subBarNavigationLayout = PopupSubBarNavigationLayout()
        barHoverFrames = [:]
        lastVisibleMainBarPage = 0
        keyboardPointerFreezeOrigin = nil
        modeStore.searchResultsAbove = cardAbove
        modeStore.subBarAbove = PopupPositioner.isPlacedAbove(frame: tempFrame, releasePoint: selectionContext.cursorPosition)
        // Probed before this frame so Paste/Cut are gated on the first render; nil keeps them visible.
        modeStore.canPaste = pasteAvailable

        let activeActions = availableActions
        self.currentActions = activeActions

        modeStore.inlineResults.removeAll()
        modeStore.pageStepRequest = nil
        modeStore.completionToggleRequest = nil
        resetPaginationGesture()
        suppressSubBarDwellUntil = 0
        var combinedActions = activeActions
        for item in searchCatalog where !combinedActions.contains(where: { $0.id == item.id }) {
            combinedActions.append(item)
        }
        let inlineActions = combinedActions.filter { $0.chrome.isInlineResult }
        for action in inlineActions {
            if let prewarmed = evaluator.prewarmedResult(for: action, context: actionContext) {
                modeStore.inlineResults[action.id] = prewarmed
            } else if let syncResult = evaluator.evaluateSynchronous(action: action, context: actionContext) {
                modeStore.inlineResults[action.id] = syncResult
            } else {
                evaluator.startEvaluation(action: action, context: actionContext, sessionID: aiSession) { [weak self] result in
                    guard let self, let result else { return }
                    guard self.aiSessionID == aiSession else { return }
                    self.modeStore.inlineResults[action.id] = result
                }
            }
        }

        activeViewLifetime?.isActive = false
        let viewLifetime = PopupViewLifetime()
        activeViewLifetime = viewLifetime
        let isCurrentView: @MainActor () -> Bool = { [weak viewLifetime] in
            viewLifetime?.isActive == true
        }
        let rootView = PopupView(
            configuration: PopupViewConfiguration(
                settingsStore: settingsStore,
                actions: activeActions,
                allActions: activeActions,
                context: actionContext,
                searchCatalog: searchCatalog,
                screenWidth: screenBounds.width,
                initialAICardAboveBar: cardAbove,
                viewLifetime: viewLifetime,
                isStatic: false,
                modeStore: modeStore,
                morph: widthMorph,
                sessionID: aiSession,
                actionCallbacks: .init(
                    onResult: { [weak self] result in
                        self?.deliverResult(result)
                    },
                    onActionPerformed: { [weak self] actionID in
                        self?.recordActionPerformed(actionID)
                    },
                    onWillPerformAction: { [weak self] action, clickIntent in
                        self?.prepareWillPerformAction(action, clickIntent: clickIntent) ?? false
                    },
                    onRunLoadingAction: { [weak self] action, clickIntent in
                        guard let self, let context = self.currentActionContext else { return }
                        self.runLoadingAction(action, with: context, isSecondaryClick: clickIntent == .secondary)
                    },
                    onRunAI: { [weak self] actionID in
                        guard let self, let preset = AIServiceManager.shared.preset(forActionID: actionID) else { return }
                        let prompt = AIServiceManager.shared.promptForPreset(preset)
                        self.runAIPreset(prompt: prompt, title: preset.title, presetID: preset.id)
                    },
                    onRunAIPrompt: { [weak self] instruction, replace, includeContext in
                        self?.runAIPrompt(instruction, replace: replace, includeContext: includeContext)
                    },
                    onSaveAIPrompt: { [weak self] instruction, replace in
                        self?.saveAndRunAIPrompt(instruction, replace: replace)
                    },
                    onClickIntent: { [weak self] in self?.pendingClickIntent ?? .primary }
                ),
                contentCallbacks: .init(
                    onContentSizeChange: { [weak self] size in
                        guard isCurrentView() else { return }
                        self?.resizePanel(to: size)
                        self?.keepPanelOnScreen()
                        self?.updateToastPlacement()
                    },
                    onEnterSearch: { [weak self] frame in
                        guard isCurrentView() else { return }
                        self?.enterSearch(buttonLocalFrame: frame)
                    },
                    onExitSearch: { [weak self] in
                        guard isCurrentView() else { return }
                        self?.exitSearch()
                    },
                    onEnteredScopedSearch: { [weak self] action, frame in
                        guard isCurrentView() else { return }
                        self?.enterScopedSearch(for: action, buttonLocalFrame: frame)
                    },
                    onExitContent: { [weak self] in
                        guard isCurrentView() else { return }
                        self?.exitContent()
                    },
                    onDismissContent: { [weak self] in
                        guard isCurrentView() else { return }
                        self?.hide()
                    },
                    onCardDrag: { [weak self] phase in
                        guard isCurrentView() else { return }
                        self?.handleCardDrag(phase)
                    },
                    onResize: { [weak self] edge, phase in
                        guard isCurrentView() else { return }
                        self?.handleResize(edge, phase: phase)
                    },
                    onPinCard: { [weak self] in
                        guard isCurrentView() else { return }
                        self?.pinCard()
                    },
                    onCardEffect: { [weak self] result in
                        guard isCurrentView() else { return }
                        self?.performCardEffect(result)
                    },
                    onAIStateChange: { [weak self] active, _ in
                        self?.setAIProcessing(active, session: aiSession)
                    },
                    onAIResult: { [weak self] text, isError, title, isStreaming in
                        self?.showResultCard(text: text, isError: isError, title: title, isStreaming: isStreaming, session: aiSession)
                    },
                    registerStreamingTask: { [weak self] task in
                        self?.activeStreamingTask = task
                    },
                    onFollowUp: { [weak self] instruction in
                        guard isCurrentView() else { return }
                        self?.runFollowUp(instruction)
                    },
                    onCancelFollowUp: { [weak self] in
                        guard isCurrentView() else { return }
                        self?.cancelFollowUp()
                    },
                    onStepVersion: { [weak self] delta in
                        guard isCurrentView() else { return }
                        self?.stepVersion(delta)
                    }
                ),
                interactionCallbacks: .init(
                    onRequestSubBarToggle: { [weak self] action, index, frame in
                        guard isCurrentView() else { return }
                        self?.handleSubBarToggle(for: action, index: index, frame: frame)
                    },
                    onRequestSubBarDwell: { [weak self] action, index, frame in
                        guard isCurrentView() else { return }
                        self?.handleSubBarDwell(for: action, index: index, frame: frame)
                    },
                    onCancelSubBarDwell: { [weak self] in
                        guard isCurrentView() else { return }
                        self?.handleCancelSubBarDwell()
                    },
                    onHoveredActionChanged: { [weak self] action, targetID, slotIndex in
                        guard isCurrentView() else { return }
                        self?.updateHoveredAction(action, targetID: targetID, slotIndex: slotIndex)
                    },
                    onBarNavigationContextChanged: { [weak self] layout, frames, visiblePage in
                        guard isCurrentView() else { return }
                        self?.updateBarNavigationContext(layout: layout, frames: frames, visiblePage: visiblePage)
                    },
                    onPointerSelectedTarget: { [weak self] target, currentPage in
                        guard isCurrentView() else { return }
                        self?.syncKeyboardSelectionFromPointer(target: target, currentPage: currentPage)
                    },
                    onPaginationAnchor: { [weak self] anchor in
                        guard isCurrentView() else { return }
                        self?.panel?.horizontalAnchor = anchor
                    },
                    onShowTooltip: { [weak self] text, localFrame, theme, isDark in
                        guard isCurrentView() else { return }
                        self?.presentTooltip(text: text, localFrame: localFrame, effectiveTheme: theme, isDark: isDark)
                    },
                    onHideTooltip: { [weak self] in
                        guard isCurrentView() else { return }
                        self?.tooltipController.hide()
                    }
                )
            )
        )
        syncPanelAppearance(panel)
        let hosting = PopupPanel.ContentView(rootView: rootView)
        hosting.widthMorph = widthMorph
        hosting.onMouseMoved = { [weak self] in self?.handleTrackingMouseMoved() }
        panel.contentView = hosting
        panel.contentView?.layoutSubtreeIfNeeded()
        let size = sanitizedPopupSize(panel.contentView?.fittingSize)

        // Card direction from the real screen position and the rendered panel size.
        let calculatedFrame = PopupPositioner.calculateFrame(
            for: selectionContext, popupSize: size, in: screenBounds, alignment: alignment, verticalPosition: verticalPosition)
        positionPanel(panel, size: size, for: selectionContext, alignment: alignment, verticalPosition: verticalPosition)
        cardAbove = PopupPositioner.prefersCardAbove(frame: calculatedFrame, screenBounds: screenBounds)
        modeStore.searchResultsAbove = cardAbove
        modeStore.subBarAbove = PopupPositioner.isPlacedAbove(frame: calculatedFrame, releasePoint: selectionContext.cursorPosition)
        lastPopupFrame = panel.frame
        // Placement is fixed; content-driven width changes must re-center rather than drift off the cursor.
        panel.horizontalAnchor = .center
        // Content-driven growth keeps the bottom edge fixed when the popup sits low. A directly opened palette is not pinned, so its top edge stays fixed.
        panel.pinBottomEdgeOnResize = initialMode == .search ? false : cardAbove
        if NSClassFromString("XCTestCase") == nil {
            panel.orderFront(nil)
        }
        
        setupMonitors()
        // Start inert unless the pointer is already over the card. An interactive transparent window
        // under a stationary pointer hands AppKit the cursor for the shadow ring, which turns the
        // app's I-beam into an arrow the moment the bar appears. The global monitor keeps this in
        // step afterwards; without it the panel must stay interactive so clicks still land.
        updatePopupHover(at: NSEvent.mouseLocation)
        // Bounded snapshots catch delayed AppKit hiding/Space changes without polling. A fullscreen
        // transition can settle after the first check, so keep checking through the 150/450/600ms windows.
        spaceRecoveryCheckTask = Task { @MainActor [weak self] in
            let delays: [UInt64] = [150_000_000, 450_000_000, 600_000_000]
            for (index, delay) in delays.enumerated() {
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled, let self, self.presentationAttemptID == attemptID, self.currentContext != nil else { return }
                if let panel = self.panel, !Self.needsSpaceRecovery(panel) {
                    if self.didAttemptSpaceRecovery {
                        self.logPresentation("space-recovery-verified")
                        return
                    }
                    continue
                }
                if !self.recoverPopupSpaceIfNeeded(for: attemptID,
                    frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier),
                   index == delays.count - 1 {
                    self.logPresentation("space-recovery-unresolved")
                }
            }
        }

        if initialMode == .search {
            enterKeyMode()
            Task { @MainActor in
                await Task.yield()
                self.focusSearchField()
            }
            scheduleKeepPanelOnScreen()
        }
    }

    /// Replace stale WindowServer membership after AppKit has had time to order the window.
    /// Never activate the app or make the panel key to recover an automatic action bar; keyboard-nav
    /// action bars triggered via double-tap are already key and must preserve key focus on swap.
    @discardableResult
    func recoverPopupSpaceIfNeeded(for attemptID: UUID, frontmostPID: pid_t?,
                                   makePanel: () -> PopupPanel = { PopupPanel() }) -> Bool {
        guard presentationAttemptID == attemptID,
              spaceRecoveryAttempts < Self.maxSpaceRecoveryAttempts,
              let context = currentContext, let panel,
              Self.needsSpaceRecovery(panel),
              modeStore.mode == .actions,
              let sourcePID = context.sourceApp.pid,
              frontmostPID == sourcePID else { return false }

        let configureReplacement: (PopupPanel, PopupPanel) -> Void = { oldPanel, replacement in
            self.didAttemptSpaceRecovery = true
            self.spaceRecoveryAttempts += 1
            self.logPresentation("space-recovery-start")
            replacement.heightCap = oldPanel.heightCap
            replacement.ignoresMouseEvents = oldPanel.ignoresMouseEvents
            replacement.allowsKey = oldPanel.allowsKey
            replacement.pinBottomEdgeOnResize = oldPanel.pinBottomEdgeOnResize
            replacement.releasesBottomPinAfterGrowth = oldPanel.releasesBottomPinAfterGrowth
            replacement.widthMorph = oldPanel.widthMorph
            if replacement.widthMorph == nil {
                replacement.horizontalAnchor = oldPanel.horizontalAnchor
            }
            NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: oldPanel)
            // Swap `self.panel` before ordering out so `windowDidResignKey(_:)` ignores the retired window.
            self.panel = replacement
            NotificationCenter.default.addObserver(self, selector: #selector(self.panelOcclusionDidChange(_:)),
                name: NSWindow.didChangeOcclusionStateNotification, object: replacement)
        }

        if panel.isKeyWindow {
            // PanelSpaceRecovery skips key windows; double-tap keyboard-nav bars are already key
            // and must preserve key focus across the replacement.
            guard modeStore.keyboardNavigation.isActive else { return false }
            let frame = panel.frame
            let content = panel.contentView
            let replacement = makePanel()
            replacement.appearance = panel.appearance
            configureReplacement(panel, replacement)
            panel.orderOut(nil)
            panel.contentView = nil
            replacement.contentView = content
            replacement.setFrame(frame, display: false)
            replacement.makeKeyAndOrderFront(nil)
            lastPopupFrame = replacement.frame
            logPresentation("space-recovery-recreated")
            return true
        }

        let recovered = spaceRecovery.recoverIfNeeded(
            for: attemptID,
            currentPanel: panel,
            isShowing: true,
            makePanel: makePanel,
            prepareReplacement: configureReplacement,
            assignPanel: { self.panel = $0 },
            orderFront: { $0.orderFront(nil) }
        )
        if recovered {
            lastPopupFrame = self.panel?.frame
            logPresentation("space-recovery-recreated")
        }
        return recovered
    }

    /// A presentation is healthy only while its panel is on screen and on the active Space. AppKit
    /// can clear `isVisible` during a Space transition even though the session is still current.
    private static func needsSpaceRecovery(_ panel: PopupPanel) -> Bool {
        !panel.isVisible || !panel.isOnActiveSpace
    }

    /// Metadata only: never include selected text, window titles, or clipboard contents.
    private func logPresentation(_ event: String) {
        guard let context = currentContext else { return }
        // Successful reads already have a cascade summary; log window metadata only for placement failures.
        guard event.hasPrefix("space-recovery") || didAttemptSpaceRecovery
            || (panel?.isVisible == true && panel?.isOnActiveSpace == false) else { return }
        let frontmost = NSWorkspace.shared.frontmostApplication
        let frame = panel.map { NSStringFromRect($0.frame) } ?? "none"
        let ageMS = sessionShowTime > 0 ? Int((ProcessInfo.processInfo.systemUptime - sessionShowTime) * 1000) : 0
        let metadata = "event=\(event) pid=\(ProcessInfo.processInfo.processIdentifier) source=\(context.sourceApp.bundleID ?? "unknown") frontmost=\(frontmost?.bundleIdentifier ?? "unknown") session=\(aiSessionID) ageMS=\(ageMS) visible=\(panel?.isVisible ?? false) activeSpace=\(panel?.isOnActiveSpace ?? false) unoccluded=\(panel?.occlusionState.contains(.visible) ?? false) appActive=\(NSApp.isActive) appHidden=\(NSApp.isHidden) window=\(panel?.windowNumber ?? -1) level=\(panel?.level.rawValue ?? 0) alpha=\(panel?.alphaValue ?? 0) key=\(panel?.isKeyWindow ?? false) hidesOnDeactivate=\(panel?.hidesOnDeactivate ?? false) frame=\(frame) mode=\(modeStore.mode)"
        let message: Core.LogMessage = "[Trace#\(context.traceID ?? 0, privacy: .public)] popup \(metadata, privacy: .public)"
        if event == "space-recovery-unresolved" {
            Log.presentation.warning(message)
        } else if event.hasPrefix("space-recovery") {
            Log.presentation.notice(message)
        } else {
            Log.presentation.debug(message)
        }
    }

    @objc private func panelOcclusionDidChange(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === panel else { return }
        logPresentation("occlusion-changed")
    }

    public var isVisible: Bool { (panel?.isVisible == true) || (currentContext != nil) }

    /// Starts a session without creating AppKit window monitors or ordering windows on screen.
    func startTestSession(for context: SelectionContext, pasteAvailable: Bool? = nil, initialMode: PopupMode = .actions) {
        let attemptID = spaceRecovery.beginPresentation()
        spaceRecoveryCheckTask?.cancel()
        spaceRecoveryCheckTask = nil
        didAttemptSpaceRecovery = false
        spaceRecoveryAttempts = 0
        isMenuTracking = false
        lastToastFocusX = nil
        let selectionContext = Self.anchoredContext(context.with(
            pasteTargetAvailable: PasteAvailability.effective(policy: context.appPolicy, probe: pasteAvailable)
        ))
        currentContext = selectionContext
        captureFrontmostAppIfNeeded()
        let actionContext = ActionContext(selection: selectionContext, modifiers: [])
        currentActionContext = actionContext
        lastCapabilities = actionContext.capabilities
        lastCapabilitiesSession = attemptID
        modeStore.mode = initialMode
        modeStore.isCardPinned = false
        hasUserMovedCard = false
        modeStore.resultCard = nil
        modeStore.keyboardNavigation = PopupKeyboardNavigationState()
        modeStore.subBarNavigationLayout = PopupSubBarNavigationLayout()
        barHoverFrames = [:]
        lastVisibleMainBarPage = 0
        keyboardPointerFreezeOrigin = nil
        resetPaginationGesture()
        modeStore.pageStepRequest = nil
        modeStore.completionToggleRequest = nil
        modeStore.canPaste = pasteAvailable
        openedDirectlyInSearch = (initialMode == .search)
    }

    /// Records the selection's source app (preferring `currentContext.sourceApp` so non-activating
    /// panels aren't masked by the regular app behind them), falling back to `frontmostApplication`.
    private func captureFrontmostAppIfNeeded() {
        guard previousFrontmostApp == nil else { return }
        if let source = currentContext?.sourceApp,
           let sourceApp = Self.liveSourceApplication(for: source) {
            previousFrontmostApp = sourceApp
            return
        }
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
        previousFrontmostApp = app
    }

    /// Makes the panel key (a scoped exception to the never-key rule) without activating OpenClip, so the source app stays active.
    func enterKeyMode() {
        guard let panel else { return }
        captureFrontmostAppIfNeeded()
        panel.allowsKey = true
        if NSClassFromString("XCTestCase") == nil {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    /// Restores the never-key invariant and returns focus to the source app. Does not clear it: only hide() ends the session.
    private func exitKeyMode() {
        panel?.allowsKey = false
        if NSApp.isActive {
            previousFrontmostApp?.activate(options: [.activateAllWindows])
        }
    }

    /// Enters search mode, optionally scoped to a parent action's sub-actions. The panel becomes key without activating OpenClip.
    public func enterSearch(with scope: SearchScope? = nil, buttonLocalFrame: CGRect? = nil) {
        guard let panel, panel.isVisible else { return }
        // Fresh palette: drop the intent of the click that opened it, so a keyboard run isn't delivered as secondary.
        pendingClickIntent = .primary
        let capturedBarFrame: NSRect
        if let existing = preSearchFrame {
            capturedBarFrame = existing
        } else if widthMorph.isMorphing, let hosting = panel.contentView as? PopupPanel.ContentView {
            let inset = PopupMetrics.popupShadowInset
            let activeCard = hosting.clickableRect().insetBy(dx: -inset, dy: -inset)
            let windowRect = hosting.convert(activeCard, to: nil)
            capturedBarFrame = panel.convertToScreen(windowRect)
        } else {
            capturedBarFrame = panel.frame
        }
        preSearchFrame = capturedBarFrame
        subBarController.hide()
        resetPaginationGesture()
        widthMorph.reset()
        modeStore.isSubBarActive = false
        modeStore.activeSubGroupID = nil
        if modeStore.mode != .search || scope != nil {
            modeStore.scope = scope
        }
        if modeStore.mode != .search {
            // Fresh entry, not a scope hop: the palette may be taller than the bar cap.
            modeStore.isSurfaceUserSized = false
            panel.heightCap = screenBounds(for: panel).height
            // Entry growth keeps the bottom edge fixed when low on screen (see PopupPanel.setFrame). That pin is one-shot;
            // later height changes anchor the top edge. Scope hops leave anchoring alone.
            panel.pinBottomEdgeOnResize = modeStore.searchResultsAbove
            panel.releasesBottomPinAfterGrowth = modeStore.searchResultsAbove
        }
        modeStore.mode = .search
        PaletteRowShortcuts.setActive(true)
        modeStore.keyboardNavigation = PopupKeyboardNavigationState()
        modeStore.subBarNavigationLayout = PopupSubBarNavigationLayout()
        lastVisibleMainBarPage = 0
        keyboardPointerFreezeOrigin = nil

        // Measure the palette synchronously before making the panel key so macOS never flashes
        // an intermediate bar-height window before SwiftUI's preference pass resizes it.
        var measuredSize = panel.frame.size
        if let contentView = panel.contentView {
            contentView.invalidateIntrinsicContentSize()
            contentView.layoutSubtreeIfNeeded()
            let fit = sanitizedPopupSize(contentView.fittingSize)
            if fit.width > 0, fit.height > 0 {
                measuredSize = fit
            }
        }

        if let buttonLocalFrame {
            panel.horizontalAnchor = .none
            let barFrame = preSearchFrame ?? capturedBarFrame
            let buttonScreenMidX = panel.frame.minX + buttonLocalFrame.midX
            let targetWidth = max(currentSearchPanelWidth, measuredSize.width)
            let screen = panel.screen ?? NSScreen.main
            let screenBounds = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
            let clampedMidX = PopupPositioner.searchPaletteMidX(
                buttonScreenMidX: buttonScreenMidX,
                searchWidth: targetWidth,
                barMaxX: barFrame.maxX,
                screenBounds: screenBounds
            )
            let originY = panel.pinBottomEdgeOnResize ? panel.frame.minY : (panel.frame.maxY - measuredSize.height)
            panel.setFrame(CGRect(x: clampedMidX - targetWidth / 2, y: originY, width: targetWidth, height: measuredSize.height), display: true)
        } else if measuredSize.height > panel.frame.height + 0.5 || abs(measuredSize.width - panel.frame.width) > 0.5 {
            let originY = panel.pinBottomEdgeOnResize ? panel.frame.minY : (panel.frame.maxY - measuredSize.height)
            panel.setFrame(CGRect(x: panel.frame.minX, y: originY, width: measuredSize.width, height: measuredSize.height), display: true)
        }
        panel.horizontalAnchor = .center

        enterKeyMode()
        // Make the search field first responder on the next run-loop turn; a @FocusState request during the mode change can be dropped.
        Task { @MainActor in
            await Task.yield()
            self.focusSearchField()
        }
        scheduleKeepPanelOnScreen()
    }

    /// The panel width for the palette: the scaled default column plus the shadow ring on both sides.
    private var currentSearchPanelWidth: CGFloat {
        PopupMetrics.searchPanelContentWidth * PopupMetrics.paletteWindowScale(for: currentPopupScale)
            + 2 * PopupMetrics.popupShadowInset
    }

    var currentPopupScale: CGFloat {
        PopupMetrics.scaleMultiplier(for: settingsStore.get(SettingKey.popupScale))
    }

    /// The hosting view grows the panel after the run-loop turn; nudge it back on screen once that growth lands (two retries, as in showResultCard).
    private func scheduleKeepPanelOnScreen() {
        DispatchQueue.main.async { [weak self] in self?.keepPanelOnScreen() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.keepPanelOnScreen() }
    }

    /// Opens the palette scoped to a bar row's sub-actions, resolved here via `SubActionProviding` so the view never touches the catalog.
    private func enterScopedSearch(for action: any Action, buttonLocalFrame: CGRect? = nil) {
        guard let actionContext = currentActionContext else { return }
        let catalog = currentSearchCatalog ?? ActionCoordinator.shared.searchCatalog(for: actionContext)
        let children = SubActionResolver().subActions(
            of: action,
            in: catalog
        )
        enterSearch(with: SearchScope(parent: action, children: children), buttonLocalFrame: buttonLocalFrame)
    }

    private func focusSearchField() {
        guard let panel, panel.isVisible, modeStore.mode == .search else { return }
        guard let field = panel.contentView?.firstDescendant(ofType: NSView.self, where: { $0 is NSTextView || $0 is NSTextField }) else { return }
        panel.makeFirstResponder(field)
    }

    /// Leaves search mode for the actions bar. Hides only if the session opened directly in search. The bottom-edge pin stays
    /// active through the shrink so the bar returns to the field's spot; hide() and show(for:) clear it.
    public func exitSearch() {
        guard modeStore.mode == .search else { return }
        if openedDirectlyInSearch {
            hide()
            return
        }
        if let currentContext {
            currentActionContext = ActionContext(
                selection: currentContext,
                modifiers: currentActionContext?.modifiers ?? [],
                visibilityMemo: currentActionContext?.visibilityMemo
            )
        }
        modeStore.scope = nil
        modeStore.mode = .actions
        PaletteRowShortcuts.setActive(false)
        // Set explicitly so the bar keeps field anchoring for hover and banner growth.
        panel?.pinBottomEdgeOnResize = modeStore.searchResultsAbove
        panel?.releasesBottomPinAfterGrowth = false
        if let preSearchFrame, let panel {
            panel.horizontalAnchor = .none
            // Collapse keeps the bottom edge (results above) or top edge (results below). Restore the bar's original bottom first.
            let restoredY = modeStore.searchResultsAbove ? preSearchFrame.minY : panel.frame.minY
            panel.setFrame(CGRect(x: preSearchFrame.origin.x, y: restoredY, width: preSearchFrame.width, height: panel.frame.height), display: false)
            panel.horizontalAnchor = .center
        }
        preSearchFrame = nil
        modeStore.isSurfaceUserSized = false
        resizeAnchor = nil
        panel?.heightCap = PopupMetrics.popupMaxHeight
        exitKeyMode() // reactivates previousFrontmostApp but keeps it for the session
    }

    // MARK: - AI Result Card

    /// True while the result card is pinned open. Pinned cards survive outside clicks and app switches;
    /// Space changes and explicit close/copy/paste still dismiss them.
    public var cardIsModal: Bool { modeStore.mode == .content && modeStore.isCardPinned }
    public private(set) var hasUserMovedCard: Bool = false
    private var resultCardLayoutGeneration: UInt64 = 0

    /// Applies a streaming "processing" flag only for its own session, so a stale stream can't re-stick isProcessingAI.
    func setAIProcessing(_ active: Bool, session: UUID) {
        guard session == aiSessionID else { return }
        modeStore.isProcessingAI = active
    }

    /// Shows an action's text (or error) in the result card and makes the panel key so Esc can collapse it. Paste and Copy are
    /// explicit requests and skip the paste-vs-copy re-decision. Chunks from abandoned streams are dropped.
    func showResultCard(
        text: String,
        isError: Bool,
        title: String,
        icon: ActionIcon? = nil,
        isStreaming: Bool = false,
        session: UUID,
        originalText: String? = nil,
        overrideOriginal: Bool = false,
        canFollowUp: Bool = true,
        presentation: ResultPresentation? = nil,
        file: FileOutputPayload? = nil,
        color: InlineColor? = nil
    ) {
        guard session == aiSessionID else { return }
        let enteringContentMode = modeStore.mode != .content
        let showsVersions = canFollowUp && !isError && !isStreaming && file == nil && color == nil
        let versionCount = showsVersions ? (cardConversation.map { $0.steps.count + redoSteps.count } ?? 1) : 1
        let versionIndex = showsVersions ? (cardConversation?.steps.count ?? 1) : 1
        if toastController.isLoading {
            toastController.hide()
        }
        modeStore.isProcessingAI = isStreaming
        let original = overrideOriginal ? originalText : currentActionContext?.selection.text
        // The selection the action ran on rides along so the card can diff input → output.
        modeStore.resultCard = ResultCardPayload(
            text: text,
            isError: isError,
            title: title,
            icon: icon,
            isStreaming: isStreaming,
            original: original,
            canFollowUp: canFollowUp,
            presentation: presentation,
            file: file,
            color: color,
            versionIndex: versionIndex,
            versionCount: versionCount
        )
        if !isStreaming {
            // A settled card takes keyboard focus without requiring a click. The follow-up field
            // wins when present; otherwise the card's AppKit key catcher does.
            Task { @MainActor in
                await Task.yield()
                self.focusResultCard()
            }
        }
        if enteringContentMode {
            widthMorph.reset()
            hasUserMovedCard = false
            PaletteRowShortcuts.setActive(false)
            panel?.pinBottomEdgeOnResize = modeStore.searchResultsAbove
            panel?.horizontalAnchor = .center
            // A remembered card may exceed the bar cap; let the panel grow to the screen.
            if let panel { panel.heightCap = screenBounds(for: panel).height }
            if isStreaming {
                // Lock dimensions on the first chunk so streaming doesn't resize the panel.
                let scale = currentPopupScale
                modeStore.resultCardSize = rememberedCardSize() ?? CGSize(
                    width: PopupMetrics.aiCardIdealWidth * scale,
                    height: PopupMetrics.aiCardMinHeight * scale
                )
                modeStore.isSurfaceUserSized = true
            } else {
                modeStore.resultCardSize = rememberedCardSize()
                modeStore.isSurfaceUserSized = false
            }
            modeStore.mode = .content
            enterKeyMode()
        }

        // Steady-state streaming chunks update text in place; the card's size is locked on entry.
        if enteringContentMode || !isStreaming {
            resultCardLayoutGeneration &+= 1
            let layoutGeneration = resultCardLayoutGeneration
            // Nudge the hosting view to re-measure; NSHostingView won't re-measure on its own.
            fitPanelToContent()
            // Retry after the display cycle (DispatchQueue.main.async, not Task.yield, which doesn't guarantee a display pass).
            DispatchQueue.main.async { [weak self] in
                guard let self, self.modeStore.mode == .content,
                      self.resultCardLayoutGeneration == layoutGeneration else { return }
                self.fitPanelToContent()
                if !isStreaming { self.focusResultCard() }
            }
            // Safety-net retry: SwiftUI swaps the whole view tree on first content-mode entry.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self, self.modeStore.mode == .content,
                      self.resultCardLayoutGeneration == layoutGeneration else { return }
                self.fitPanelToContent()
                if !isStreaming { self.focusResultCard() }
            }
        }
    }

    /// Re-measures the hosting view, resizes the panel to its content, and nudges it back on screen.
    private func fitPanelToContent() {
        guard let contentView = panel?.contentView else { return }
        contentView.invalidateIntrinsicContentSize()
        contentView.layoutSubtreeIfNeeded()
        let rawSize = sanitizedPopupSize(contentView.fittingSize)
        resizePanel(to: widthMorph.measuredFittingSize(from: rawSize))
        keepPanelOnScreen()
    }

    /// Minimally moves an auto-placed result card back on screen. User-dragged cards are left alone.
    private func keepPanelOnScreen() {
        guard let panel, panel.isVisible, modeStore.mode == .content, !hasUserMovedCard else { return }
        let bounds = screenBounds(for: panel).insetBy(dx: PopupMetrics.popupPadding, dy: PopupMetrics.popupPadding)
        var origin = panel.frame.origin
        origin.x = max(min(origin.x, bounds.maxX - panel.frame.width), bounds.minX)
        origin.y = max(min(origin.y, bounds.maxY - panel.frame.height), bounds.minY)
        if origin != panel.frame.origin {
            panel.setFrameOrigin(origin)
        }
        if modeStore.keyboardNavigation.isActive, modeStore.mode == .actions {
            syncKeyboardSubBarIfNeeded()
        }
    }

    // MARK: - Result Card Sizing

    private func cardMinSize(scale: CGFloat) -> CGSize {
        CGSize(width: PopupMetrics.aiCardMinWidth * scale, height: PopupMetrics.aiCardMinHeight * scale)
    }

    /// Last user size for the result card, fitted to `screenBounds`; nil until resized, so default sizing applies.
    private func rememberedCardSize(in screenBounds: CGRect? = nil) -> CGSize? {
        let width = settingsStore.get(SettingKey.resultCardWidth)
        let height = settingsStore.get(SettingKey.resultCardHeight)
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        let bounds = screenBounds ?? panel.map { self.screenBounds(for: $0) } ?? Self.fallbackScreenBounds
        return PopupResizeGeometry.fit(CGSize(width: width, height: height), minSize: cardMinSize(scale: currentPopupScale), in: bounds)
    }

    private static let fallbackScreenBounds = NSRect(x: 0, y: 0, width: 800, height: 600)

    private func screenBounds(for panel: PopupPanel) -> CGRect {
        panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? Self.fallbackScreenBounds
    }

    /// Panel and cursor position at drag start; nil when no drag is in flight.
    private var cardDragAnchor: (mouse: CGPoint, origin: CGPoint)?

    /// Moves the panel with the cursor, computed from the absolute cursor position against the `.began` anchor. A translation-based
    /// move would fight the moving window and crawl.
    func handleCardDrag(_ phase: ResultCardDragPhase, mouseLocation: CGPoint? = nil) {
        guard let panel else { return }
        let mouse = mouseLocation ?? NSEvent.mouseLocation
        switch phase {
        case .began:
            panel.prepareForUserDrag()
            cardDragAnchor = (mouse: mouse, origin: panel.frame.origin)
        case .changed:
            guard let anchor = cardDragAnchor else { return }
            panel.setFrameOrigin(CGPoint(x: anchor.origin.x + (mouse.x - anchor.mouse.x),
                                         y: anchor.origin.y + (mouse.y - anchor.mouse.y)))
        case .ended:
            if modeStore.mode == .search, let anchor = cardDragAnchor, var frame = preSearchFrame {
                frame.origin.x += panel.frame.origin.x - anchor.origin.x
                frame.origin.y += panel.frame.origin.y - anchor.origin.y
                preSearchFrame = frame
            }
            cardDragAnchor = nil
            panel.endUserDrag()
            if modeStore.mode == .content {
                hasUserMovedCard = true
            }
        }
    }

    /// Seam for tests to observe key-focus restoration when unpinning a visible content card.
    var restoreKeyFocus: @MainActor (PopupPanel) -> Void = { panel in
        if NSClassFromString("XCTestCase") == nil {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    /// Toggles the card's pin. Pinning makes it modal, suppressing auto-dismiss until unpinned, copied, pasted, or closed.
    func pinCard() {
        let nowPinned = !modeStore.isCardPinned
        modeStore.isCardPinned = nowPinned
        if !nowPinned, let panel, panel.isVisible, modeStore.mode == .content {
            restoreKeyFocus(panel)
        }
    }

    // MARK: - Resize

    /// Cursor and size captured at resize start; nil when no resize is in flight.
    private var resizeAnchor: (mouse: CGPoint, size: CGSize)?

    /// Resizes the card from its handle, like `handleCardDrag`: absolute cursor position against the `.began` anchor, top-left fixed,
    /// clamped to the card minimum and the screen. `.ended` remembers the size.
    func handleResize(_ edge: PopupResizeEdge, phase: ResultCardDragPhase, mouseLocation: CGPoint? = nil) {
        guard let panel, modeStore.mode == .content else { return }
        let mouse = mouseLocation ?? NSEvent.mouseLocation
        switch phase {
        case .began:
            // Same panel state as a move: no click-through mid-drag, and no re-centering or bottom pinning that would fight the top-left frames.
            panel.prepareForUserDrag()
            panel.pinBottomEdgeOnResize = false
            panel.releasesBottomPinAfterGrowth = false
            // Start from the on-screen size so the handle stays under the pointer; the dragged size is then used verbatim.
            modeStore.isSurfaceUserSized = true
            resizeAnchor = (mouse: mouse, size: currentSurfaceSize(in: panel))
        case .changed:
            guard let anchor = resizeAnchor else { return }
            let proposed = PopupResizeGeometry.size(
                from: anchor.size, edge: edge, anchorMouse: anchor.mouse, mouse: mouse)
            let size = PopupResizeGeometry.clamp(
                proposed,
                minSize: cardMinSize(scale: currentPopupScale),
                panelTopLeft: CGPoint(x: panel.frame.minX, y: panel.frame.maxY),
                screenBounds: screenBounds(for: panel))
            applyCardSize(size, to: panel)
        case .ended:
            guard resizeAnchor != nil else { return }
            resizeAnchor = nil
            panel.endUserDrag()
            // The dragged size persists until the surface closes (`isSurfaceUserSized`).
            if let size = modeStore.resultCardSize {
                settingsStore.set(SettingKey.resultCardWidth, value: Double(size.width))
                settingsStore.set(SettingKey.resultCardHeight, value: Double(size.height))
            }
        }
    }

    /// On-screen surface size: the panel frame minus the shadow ring. Default sizes are never reported, so this is where the first resize starts.
    private func currentSurfaceSize(in panel: PopupPanel) -> CGSize {
        let ring = 2 * PopupMetrics.popupShadowInset
        return CGSize(width: panel.frame.width - ring, height: panel.frame.height - ring)
    }

    /// Applies a size: the panel is the surface plus its shadow ring, with the top-left corner fixed.
    private func applyCardSize(_ size: CGSize, to panel: PopupPanel) {
        modeStore.resultCardSize = size
        let ring = 2 * PopupMetrics.popupShadowInset
        let panelSize = CGSize(width: size.width + ring, height: size.height + ring)
        panel.setFrame(CGRect(x: panel.frame.minX, y: panel.frame.maxY - panelSize.height,
                              width: panelSize.width, height: panelSize.height), display: true)
    }

    /// Collapses the result card back to the actions bar. Never hides the popup.
    public func exitContent() {
        guard modeStore.mode == .content else { return }
        if refiningPrevious != nil {
            // Leaving the card drops a follow-up in flight; the stream must not re-open it.
            activeStreamingTask?.cancel()
            activeStreamingTask = nil
            refiningPrevious = nil
            modeStore.isProcessingAI = false
        }
        cardConversation = nil
        modeStore.resultCard = nil
        modeStore.resultCardSize = nil
        modeStore.isSurfaceUserSized = false
        modeStore.isCardPinned = false
        resizeAnchor = nil
        hasUserMovedCard = false
        modeStore.mode = .actions
        panel?.pinBottomEdgeOnResize = modeStore.searchResultsAbove
        panel?.heightCap = PopupMetrics.popupMaxHeight
        exitKeyMode()
    }

    func recordActionPerformed(_ actionID: String) {
        ActionUsageStore.shared.record(actionID)
    }

    // MARK: - Hovered Action

    /// Tracks the hovered bar control and its visual slot index so right-click and sub-bar neighbor
    /// checks agree with `PopupView`. Re-entry with the same target and slot is a no-op.
    private func updateHoveredAction(_ action: (any Action)?, targetID: String?, slotIndex: Int?) {
        let resolvedTargetID = targetID ?? action?.id
        guard action?.id != hoveredAction?.id || resolvedTargetID != hoveredBarTargetID || slotIndex != hoveredBarSlotIndex else { return }
        hoveredAction = action
        hoveredBarTargetID = resolvedTargetID
        hoveredBarSlotIndex = slotIndex
    }

    // MARK: - Panel Resize

    /// Resizes the panel to its content, anchored like `PopupPanel.setFrame`: a resize drag keeps the top-left; otherwise the
    /// bottom-edge pin decides. Screen and height clamping live in `PopupPanel.setFrame`.
    private func resizePanel(to proposedSize: CGSize) {
        guard let panel, panel.isVisible else { return }
        let size = sanitizedPopupSize(proposedSize)
        let current = panel.frame.size
        if abs(current.width - size.width) < 1, abs(current.height - size.height) < 1 { return }
        if resizeAnchor != nil {
            // A resize handle is being dragged: the surface's top-left corner is the fixed point.
            panel.setFrame(CGRect(x: panel.frame.minX, y: panel.frame.maxY - size.height,
                                  width: size.width, height: size.height), display: true)
        } else if panel.pinBottomEdgeOnResize {
            // Bottom edge pinned (popup low on screen): keep it fixed, grow upward.
            panel.setFrame(CGRect(x: panel.frame.minX, y: panel.frame.minY,
                                  width: size.width, height: size.height), display: true)
        } else {
            // Keep the top edge fixed, grow downward.
            let newOriginY = panel.frame.maxY - size.height
            panel.setFrame(CGRect(x: panel.frame.minX, y: newOriginY,
                                  width: size.width, height: size.height), display: true)
        }
        if modeStore.keyboardNavigation.isActive, modeStore.mode == .actions {
            syncKeyboardSubBarIfNeeded()
        }
        updateToastPlacement()
    }

    private func syncPanelAppearance(_ targetPanel: NSPanel) {
        let appearanceToken = settingsStore.get(SettingKey.popupThemeColor)
        let systemIsDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let isDark = PopupThemeModel.effectiveScheme(appearance: appearanceToken, systemIsDark: systemIsDark) == .dark
        targetPanel.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
    }

    private func sanitizedPopupSize(_ raw: CGSize?) -> CGSize {
        var size = raw ?? CGSize(width: 300, height: 54)
        size.width = max(size.width, 100)
        size.height = max(size.height, 30)
        return size
    }

    private func positionPanel(_ panel: PopupPanel, size: CGSize, for context: SelectionContext, alignment: PopupBarAlignment = .left, verticalPosition: PopupVerticalPosition = .auto) {
        let context = Self.anchoredContext(context)
        let screen = PopupPositioner.screen(containing: context.cursorPosition) ?? NSScreen.main
        let screenBounds = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        let frame = PopupPositioner.calculateFrame(
            for: context,
            popupSize: size,
            in: screenBounds,
            alignment: alignment,
            verticalPosition: verticalPosition
        )
        panel.setFrame(frame, display: true)
    }

    /// An off-screen anchor means the saved point belongs to a display or Space that is gone.
    /// Fall back to the real pointer so the popup is placed near the mouse, not clamped to an edge.
    private static func anchoredContext(_ context: SelectionContext) -> SelectionContext {
        guard PopupPositioner.screen(containing: context.cursorPosition) == nil else { return context }
        return context.with(cursorPosition: NSEvent.mouseLocation)
    }

    public func hide(reason: String = #function, callerLine: Int = #line) {
        activeViewLifetime?.isActive = false
        activeViewLifetime = nil
        _ = spaceRecovery.beginPresentation()
        spaceRecoveryCheckTask?.cancel()
        spaceRecoveryCheckTask = nil
        logPresentation("hide reason=\(reason) callerLine=\(callerLine)")
        // End the AI session first: cancel the stream and invalidate its token so in-flight chunks are dropped.
        activeStreamingTask?.cancel()
        activeStreamingTask = nil
        commandHintsDelayTask?.cancel()
        commandHintsDelayTask = nil
        activeLoadingTask?.cancel()
        activeLoadingTask = nil
        activeLoadingID = nil
        // Cancel in-flight work; extension previews are session-scoped, pure builtins stay warm.
        InlineResultEvaluator.shared.endSession(aiSessionID)
        aiSessionID = UUID()
        refiningPrevious = nil
        cardConversation = nil

        if toastController.currentFeedback?.keepVisible == true || toastController.isLoading
            || isCaptureToastCurrent {
            toastController.hide()
        }
        captureToastPresentationID = nil
        subBarController.hide()
        tooltipController.hide()
        currentActions = nil
        currentSearchCatalog = nil
        modeStore.resultCard = nil
        modeStore.resultCardSize = nil
        modeStore.isSurfaceUserSized = false
        modeStore.canPaste = nil
        modeStore.inlineResults.removeAll()
        modeStore.pageStepRequest = nil
        modeStore.completionToggleRequest = nil
        // Clear click intent so a stale intent or declared delivery can't leak into the next session.
        pendingClickIntent = .primary
        pendingAction = nil
        accumulatedScrollDelta = 0
        resetPaginationGesture()
        isScrollDismissalSuspended = false
        distanceDismissGraceUntil = nil
        suppressSubBarDwellUntil = 0
        isRightClickInProgress = false
        modeStore.isProcessingAI = false
        modeStore.mode = .actions
        PaletteRowShortcuts.setActive(false)
        modeStore.keyboardNavigation = PopupKeyboardNavigationState()
        modeStore.subBarNavigationLayout = PopupSubBarNavigationLayout()
        barHoverFrames = [:]
        lastVisibleMainBarPage = 0
        keyboardPointerFreezeOrigin = nil
        modeStore.isSubBarActive = false
        modeStore.activeSubGroupID = nil
        modeStore.scope = nil
        panel?.pinBottomEdgeOnResize = false
        panel?.releasesBottomPinAfterGrowth = false
        widthMorph.reset()
        panel?.heightCap = PopupMetrics.popupMaxHeight
        panel?.endUserDrag()
        cardDragAnchor = nil
        resizeAnchor = nil
        hasUserMovedCard = false
        modeStore.isCardPinned = false
        preSearchFrame = nil
        openedDirectlyInSearch = false
        sessionShowTime = 0
        panel?.ignoresMouseEvents = false // clear any hover-driven click-through from the last session
        exitKeyMode() // allowsKey=false + reactivate previousFrontmostApp
        previousFrontmostApp = nil // hide() is the only thing that ends the key-mode session
        panel?.orderOut(nil)
        removeMonitors()
        currentContext = nil
        currentActionContext = nil
        hoveredAction = nil
        hoveredBarTargetID = nil
        hoveredBarSlotIndex = nil
        latestPointerLocation = nil
        previousPointerLocation = nil
        lastPointerMoveTime = nil
        clearPendingGroupAim()
        isMenuTracking = false
        lastToastFocusX = nil
        PopupHoverState.shared.location = nil
        SubBarHoverState.shared.location = nil
    }

    /// Cancels any in-flight background tasks (loading actions and AI streaming) and hides the toast.
    @MainActor
    public func cancelActiveTasks() {
        if activeLoadingTask != nil || activeStreamingTask != nil {
            Log.presentation.info("Cancelling active in-flight task(s) via loading toast")
        }
        activeLoadingTask?.cancel()
        activeLoadingTask = nil
        activeLoadingID = nil
        activeStreamingTask?.cancel()
        activeStreamingTask = nil
        inFlightDeliveryContext = nil
        modeStore.isProcessingAI = false
        toastController.hide()
    }
    
    private func setupMonitors() {
        removeMonitors()

        let canMonitorGlobally = PermissionManager.shared.isAccessibilityGranted
        PopupHoverState.shared.usesGlobalMouseMonitoring = canMonitorGlobally
        SubBarHoverState.shared.usesGlobalMouseMonitoring = canMonitorGlobally
        var globalMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .rightMouseUp, .mouseMoved, .scrollWheel, .swipe, .keyDown, .flagsChanged]
        var localMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .leftMouseUp, .rightMouseUp, .mouseMoved, .scrollWheel, .swipe, .keyDown, .flagsChanged]
        if #available(macOS 26.0, *) {
            globalMask.insert(.mouseCancelled)
            localMask.insert(.mouseCancelled)
        }
        if canMonitorGlobally {
            globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: globalMask) { [weak self] event in
                self?.handleEvent(event)
            }
        } else {
            Log.presentation.notice("Accessibility permission unavailable; using local hover tracking.")
        }
        
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: localMask) { [weak self] event in
            guard let self else { return event }
            return self.handleLocalEvent(event)
        }
        
        NotificationCenter.default.addObserver(self, selector: #selector(panelOcclusionDidChange(_:)), name: NSWindow.didChangeOcclusionStateNotification, object: panel)
        NotificationCenter.default.addObserver(self, selector: #selector(menuDidBeginTracking), name: NSMenu.didBeginTrackingNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(menuDidEndTracking), name: NSMenu.didEndTrackingNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appDidDeactivate), name: NSApplication.didResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(windowDidResignKey(_:)), name: NSWindow.didResignKeyNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(workspaceDidActivateApp(_:)), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(workspaceActiveSpaceDidChange), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }
    
    @objc private func menuDidBeginTracking() {
        isMenuTracking = true
    }
    
    @objc private func menuDidEndTracking() {
        isMenuTracking = false
        lastToastFocusX = nil
    }
    
    private func removeMonitors() {
        if let global = globalEventMonitor {
            NSEvent.removeMonitor(global)
            globalEventMonitor = nil
        }
        if let local = localEventMonitor {
            NSEvent.removeMonitor(local)
            localEventMonitor = nil
        }
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    /// Runs the palette row or keyboard-focused bar slot for a global ⌘-digit hotkey (1-based).
    func runPaletteRow(_ row: Int) -> Bool {
        if modeStore.mode == .actions,
           modeStore.keyboardNavigation.isActive,
           modeStore.keyboardNavigation.isCommandHintsActive {
            return activateKeyboardDigit(row, isSecondaryClick: NSEvent.modifierFlags.contains(.shift))
        }
        guard modeStore.mode == .search, let panel,
              let catcher = panel.contentView?.firstDescendant(ofType: CommandDigitCatcher.CatcherView.self) else { return false }
        return catcher.run(row: row)
    }

    func handleEvent(_ event: NSEvent) {
        _ = handleEventAndShouldSwallow(event, isLocal: false)
    }

    /// Horizontal scrolling pages the bar/sub-bar it starts on (from local events delivered to that
    /// panel) and keeps that claim through momentum, even if the bar resizes away from the pointer.
    /// Global scroll events and horizontal scrolls elsewhere never page; only vertical scrolling
    /// accumulates the dismissal distance.
    private func handleScrollWheelEvent(_ event: NSEvent, isLocal: Bool) -> Bool {
        // Search scrolls the results list; the modal card scrolls its own body; detached surfaces own their scroll.
        if modeStore.mode == .search || modeStore.mode == .content || isScrollDismissalSuspended {
            resetPaginationGesture()
            return false
        }

        // Global scroll events belong to other apps: never paginate, dismiss using main's scroll rule.
        guard isLocal else {
            return handleScrollDismissal(event)
        }

        let timestamp = event.timestamp
        let phase = Self.gesturePhase(event.phase)
        let momentumPhase = Self.gesturePhase(event.momentumPhase)
        if phase == .none && momentumPhase == .none {
            pageSwipeRecognizer.resetIfIdle(at: timestamp)
        }
        if !pageSwipeRecognizer.hasActiveSession {
            activePaginationClaim = nil
        }

        let claimAtStart: ActivePaginationClaim = activePaginationClaim
            ?? (pagedBarSurface(for: event, at: pointerLocationProvider(), isLocal: true).map(ActivePaginationClaim.surface) ?? .outside)
        if phase == .began {
            activePaginationClaim = claimAtStart
        }

        // Gestures starting outside both bars keep `.outside` until ended and use normal scroll dismissal.
        if claimAtStart == .outside {
            let deltas = PopupPageSwipeRecognizer.normalizedScrollDeltas(
                scrollingDeltaX: event.scrollingDeltaX,
                scrollingDeltaY: event.scrollingDeltaY,
                fallbackDeltaX: event.deltaX,
                fallbackDeltaY: event.deltaY,
                isPrecise: event.hasPreciseScrollingDeltas
            )
            let sample = PopupPageSwipeRecognizer.Event(
                deltaX: deltas.x,
                deltaY: deltas.y,
                phase: phase,
                momentumPhase: momentumPhase,
                timestamp: timestamp
            )
            _ = pageSwipeRecognizer.handle(sample)
            activePaginationClaim = pageSwipeRecognizer.hasActiveSession ? .outside : nil
            return handleScrollDismissal(event)
        }

        let deltas = PopupPageSwipeRecognizer.normalizedScrollDeltas(
            scrollingDeltaX: event.scrollingDeltaX,
            scrollingDeltaY: event.scrollingDeltaY,
            fallbackDeltaX: event.deltaX,
            fallbackDeltaY: event.deltaY,
            isPrecise: event.hasPreciseScrollingDeltas
        )
        let sample = PopupPageSwipeRecognizer.Event(
            deltaX: deltas.x,
            deltaY: deltas.y,
            phase: phase,
            momentumPhase: momentumPhase,
            timestamp: timestamp
        )

        switch pageSwipeRecognizer.handle(sample) {
        case .undecided:
            if pageSwipeRecognizer.hasActiveSession {
                if activePaginationClaim == nil {
                    activePaginationClaim = claimAtStart
                }
            } else {
                activePaginationClaim = nil
            }
            return false

        case .horizontal(let step):
            let resolvedClaim = activePaginationClaim ?? claimAtStart
            if pageSwipeRecognizer.hasActiveSession {
                activePaginationClaim = resolvedClaim
            } else {
                activePaginationClaim = nil
            }
            guard case .surface(let target) = resolvedClaim else {
                return handleScrollDismissal(event)
            }
            accumulatedScrollDelta = 0
            if let step {
                if target == .mainBar {
                    dismissSubBarForMainBarSwipe()
                }
                modeStore.requestPageStep(step, on: target)
            }
            return true

        case .vertical:
            activePaginationClaim = pageSwipeRecognizer.hasActiveSession ? (activePaginationClaim ?? claimAtStart) : nil
            accumulatedScrollDelta = 0
            return true
        }
    }

    private func handleScrollDismissal(_ event: NSEvent) -> Bool {
        // Ignore the phantom scrollWheel a trackpad right-click emits before rightMouseDown, so it isn't dismissed.
        let dominated = event.phase == .mayBegin || event.phase == .cancelled
        let zeroScroll = event.scrollingDeltaX == 0 && event.scrollingDeltaY == 0
        if dominated && zeroScroll { return false }

        let rawDelta = hypot(event.scrollingDeltaX, event.scrollingDeltaY)
        let delta = event.hasPreciseScrollingDeltas ? rawDelta : (rawDelta > 0 || event.deltaY != 0 ? 12.0 : 0.0)

        if event.phase == .began {
            accumulatedScrollDelta = delta
        } else if event.phase == .ended || event.phase == .cancelled {
            accumulatedScrollDelta = 0
        } else {
            accumulatedScrollDelta += delta
        }

        if accumulatedScrollDelta >= 12.0 {
            accumulatedScrollDelta = 0
            hide()
        }
        return false
    }

    private func resetPaginationGesture() {
        pageSwipeRecognizer.reset()
        activePaginationClaim = nil
    }

    private func dismissSubBarForMainBarSwipe() {
        clearPendingGroupAim()
        subBarController.cancelDwell(startGrace: false)
        subBarController.cancelGrace()
        if subBarController.isShowing || modeStore.isSubBarActive {
            subBarController.hide()
            modeStore.isSubBarActive = false
            modeStore.activeSubGroupID = nil
        }
        suppressSubBarDwellUntil = ProcessInfo.processInfo.systemUptime + PopupMetrics.postSwipeSubBarDwellCooldown
    }

    /// Test seam for routing scroll/swipe events to a bar surface without ordering real panels.
    var pagedBarSurfaceOverride: (@MainActor (CGPoint) -> PopupPageSurface?)?

    private func pagedBarSurface(for event: NSEvent, at screenLocation: CGPoint, isLocal: Bool) -> PopupPageSurface? {
        guard isLocal else { return nil }
        if let pagedBarSurfaceOverride { return pagedBarSurfaceOverride(screenLocation) }
        let targetWindow = event.window
        let isBarWindowOrUnattached = targetWindow == nil || targetWindow === panel || (subBarController.isShowing && targetWindow === subBarController.panel)
        guard isBarWindowOrUnattached else { return nil }
        if subBarController.isShowing,
           isOverBarForSwipe(screenLocation, isSubBar: true) {
            return .subBar
        }
        if isOverBarForSwipe(screenLocation, isSubBar: false) {
            return .mainBar
        }
        return nil
    }

    func isOverBarForSwipe(_ screenLocation: CGPoint, isSubBar: Bool) -> Bool {
        if isSubBar {
            if subBarController.isOverContent(screenLocation) { return true }
            return subBarController.widthMorph.isMorphing
                && PopupMetrics.visibleCardFrame(for: subBarController.panelFrame).contains(screenLocation)
        }
        if isOverPanelContent(screenLocation) { return true }
        guard let panel, panel.isVisible else { return false }
        return widthMorph.isMorphing
            && PopupMetrics.visibleCardFrame(for: panel.frame).contains(screenLocation)
    }

    func shouldDismissOnSwipe(at pointerLocation: CGPoint) -> Bool {
        let overBar = isOverBarForSwipe(pointerLocation, isSubBar: false)
            || (subBarController.isShowing && isOverBarForSwipe(pointerLocation, isSubBar: true))
        return !cardIsModal && !overBar
    }

    nonisolated static func gesturePhase(_ phase: NSEvent.Phase) -> PopupPageSwipeRecognizer.Phase {
        if phase.contains(.cancelled) { return .cancelled }
        if phase.contains(.ended) { return .ended }
        if phase.contains(.began) { return .began }
        if phase.contains(.changed) || phase.contains(.stationary) { return .changed }
        if phase.contains(.mayBegin) { return .mayBegin }
        return .none
    }

    private func handleLocalEvent(_ event: NSEvent) -> NSEvent? {
        if handleEventAndShouldSwallow(event, isLocal: true) {
            return nil
        }
        return event
    }

    @discardableResult
    func handleEventAndShouldSwallow(_ event: NSEvent, isLocal: Bool = true) -> Bool {
        guard isVisible, !isMenuTracking else { return false }
        if #available(macOS 26.0, *), event.type == .mouseCancelled {
            isRightClickInProgress = false
            pendingClickIntent = .primary
            return false
        }
        
        switch event.type {
        case .mouseMoved:
            let cursorLoc = pointerLocationProvider()
            if !shouldIgnoreStationaryPointerDuringKeyboardNav(cursorLoc) {
                updatePopupHover(at: cursorLoc)
                updateSubBarHover(at: cursorLoc)
                trackPointerForGroupAim(at: cursorLoc)
            }
            // Distance dismissal is suspended in search mode, during keyboard bar navigation, while the card is modal, while AI processes, and during onboarding.
            let inArrivalGrace = PopupDismissalGrace.isActive(
                now: ProcessInfo.processInfo.systemUptime,
                deadline: distanceDismissGraceUntil
            )
            let distanceDismissActive = modeStore.mode != .search && modeStore.mode != .content
                && !modeStore.keyboardNavigation.isActive
                && !modeStore.isProcessingAI && !isOnboardingVisible && !inArrivalGrace
            if distanceDismissActive, let panel = panel {
                let frame = panel.frame
                let mainCard = PopupMetrics.visibleCardFrame(for: frame)
                let distMain = PopupMetrics.distance(from: cursorLoc, to: mainCard)

                let dist: CGFloat
                if subBarController.isShowing {
                    let subFrame = subBarController.panelFrame
                    let subCard = PopupMetrics.visibleCardFrame(for: subFrame)
                    // Safe hover pathway / corridor between main panel and sub-bar
                    let corridorMinX = min(frame.minX, subFrame.minX) - 16.0
                    let corridorMaxX = max(frame.maxX, subFrame.maxX) + 16.0
                    let corridorMinY = min(frame.minY, subFrame.minY) - 16.0
                    let corridorMaxY = max(frame.maxY, subFrame.maxY) + 16.0
                    let corridorRect = CGRect(x: corridorMinX, y: corridorMinY, width: corridorMaxX - corridorMinX, height: corridorMaxY - corridorMinY)

                    if corridorRect.contains(cursorLoc) {
                        dist = 0.0
                    } else {
                        let distSub = PopupMetrics.distance(from: cursorLoc, to: subCard)
                        dist = min(distMain, distSub)
                    }
                } else {
                    dist = distMain
                }

                if dist > PopupMetrics.popupDismissalDistance {
                    hide(reason: "cursor-distance")
                }
            }
            return false
        case .leftMouseDown:
            keyboardPointerFreezeOrigin = nil
            let clickLoc = NSEvent.mouseLocation
            // Content test, not frame test: clicks in the shadow ring count as outside clicks.
            let inMain = isOverPanelContent(clickLoc)
            let inSub = subBarController.isShowing && subBarController.isOverContent(clickLoc)
            let inToast = toastController.isOverContent(clickLoc)
            // Capture ⇧ at click time: the button runs on mouse-up and must deliver a copy when ⇧ is held.
            let isShift = event.modifierFlags.contains(.shift)
            pendingClickIntent = isShift ? .secondary : .primary
            if !inMain && !inSub && !inToast && !cardIsModal {
                // A third press belongs to the same gesture that just opened the word popup.
                // Keep it up; the paragraph result replaces its content when the button is
                // released. A fresh click sequence starts at clickCount 1 and still dismisses.
                if event.clickCount >= 3 { return false }
                // A mouse-down within 100 ms of showing is likely part of the gesture that selected the text (e.g. triple-click).
                if sessionShowTime > 0,
                   (ProcessInfo.processInfo.systemUptime - sessionShowTime) < 0.1 {
                    return false
                }
                hide()
            }
            return false
        case .rightMouseDown:
            // Right-click down prepares force-copy intent; execution waits for rightMouseUp, like a button.
            let clickLoc = NSEvent.mouseLocation
            let inMain = isOverPanelContent(clickLoc)
            let inSub = subBarController.isShowing && subBarController.isOverContent(clickLoc)
            let inToast = toastController.isOverContent(clickLoc)
            if inMain || inSub {
                pendingClickIntent = .secondary
                isRightClickInProgress = true
            } else {
                isRightClickInProgress = false
                if !cardIsModal && !inToast { hide() }
            }
            return false
        case .rightMouseUp:
            guard isRightClickInProgress else { return false }
            isRightClickInProgress = false
            let clickLoc = NSEvent.mouseLocation
            let inBar = isOverPanelContent(clickLoc)
            if inBar, let hoveredAction, let actionContext = currentActionContext, modeStore.mode == .actions {
                if hoveredAction.opensSubActions {
                    enterScopedSearch(for: hoveredAction)
                } else {
                    runAction(hoveredAction, with: actionContext, isSecondaryClick: true)
                }
            }
            return false
        case .scrollWheel:
            return handleScrollWheelEvent(event, isLocal: isLocal)
        case .swipe:
            let pointerLocation = pointerLocationProvider()
            if isLocal,
               modeStore.mode == .actions,
               let step = PopupPageSwipeRecognizer.swipeStep(deltaX: event.deltaX, deltaY: event.deltaY),
               let surface = pagedBarSurface(for: event, at: pointerLocation, isLocal: true) {
                accumulatedScrollDelta = 0
                if surface == .mainBar {
                    dismissSubBarForMainBarSwipe()
                }
                modeStore.requestPageStep(step, on: surface)
                return true
            }
            if shouldDismissOnSwipe(at: pointerLocation) {
                hide(reason: "swipe")
            }
            return false
        case .flagsChanged:
            guard modeStore.mode == .actions, modeStore.keyboardNavigation.isActive else { return false }
            let flags = event.modifierFlags
                .intersection(.deviceIndependentFlagsMask)
                .subtracting([.capsLock, .function, .numericPad, .help])
            let showCommandHints = flags.contains(.command) && !flags.contains(.option) && !flags.contains(.control)
            updateCommandHints(show: showCommandHints)
            return false
        case .keyDown:
            // Search: the field handles keys and Escape.
            // Content: Esc belongs to the SwiftUI card (.onKeyPress), so the monitor only observes.
            if modeStore.mode == .search { return false }
            if modeStore.mode == .content {
                // Esc belongs to the SwiftUI card while the panel is key (handling it here would double-fire). If the panel lost key
                // (the card was clicked into another app), the monitor must answer Esc itself.
                if event.keyCode == 53, panel?.isKeyWindow != true {
                    hide()
                }
                return false
            }
            if modeStore.keyboardNavigation.isActive {
                return handleKeyboardNavigationKeyDown(event)
            }
            // Escape closes an open sub-bar first; the next Escape dismisses the popup.
            if (subBarController.isShowing || modeStore.isSubBarActive), event.keyCode == 53 {
                subBarController.hide()
                modeStore.isSubBarActive = false
                modeStore.activeSubGroupID = nil
                return false
            }
            hide()
            return false
        default:
            return false
        }
    }

    /// Whether a screen point is over the popup's interactive content (panel minus the shadow ring). Ring clicks count as outside
    /// clicks, not bar clicks; a panel frame check would swallow them. Internal so tests can pin this contract.
    func isOverPanelContent(_ screenLocation: CGPoint) -> Bool {
        guard let panel, panel.isVisible, let contentView = panel.contentView,
              panel.frame.contains(screenLocation) else { return false }
        let windowPoint = panel.convertPoint(fromScreen: screenLocation)
        let contentPoint = contentView.convert(windowPoint, from: nil)
        if let hosting = contentView as? PopupPanel.ContentView {
            return hosting.clickableRect().contains(contentPoint)
        }
        return contentView.bounds.contains(contentPoint)
    }

    private func makeWidthMorphHost() -> FloatingBarMorphHost {
        FloatingBarMorphHost(
            currentFrame: { [weak self] in self?.panel?.frame ?? .zero },
            screenFrame: { [weak self] in
                guard let self, let panel = self.panel else { return nil }
                return self.screenBounds(for: panel)
            },
            applyFrame: { [weak self] frame, display in
                self?.panel?.setFrame(frame, display: display)
            },
            measureFittingSize: { [weak self] in
                guard let contentView = self?.panel?.contentView else { return nil }
                contentView.invalidateIntrinsicContentSize()
                contentView.layoutSubtreeIfNeeded()
                return self?.sanitizedPopupSize(contentView.fittingSize)
            },
            currentPointerX: { [weak self] in
                self?.pointerLocationProvider().x
            },
            onDidSettle: { [weak self] in
                guard let self else { return }
                self.keepPanelOnScreen()
                self.updateToastPlacement()
                let location = self.pointerLocationProvider()
                if !self.shouldIgnoreStationaryPointerDuringKeyboardNav(location) {
                    self.updatePopupHover(at: location)
                }
            }
        )
    }

    func updatePopupHover(at screenLocation: CGPoint, toggleClickThrough: Bool = true) {
        guard let panel, panel.isVisible, let contentView = panel.contentView else {
            PopupHoverState.shared.location = nil
            return
        }

        // Click-through over the shadow ring lets clicks reach the app below. Only with global monitoring: otherwise
        // nothing notices re-entry and the panel would stay inert. The tracking-area path passes `toggleClickThrough: false`.
        let overContent = isOverPanelContent(screenLocation)
        if toggleClickThrough, PopupHoverState.shared.usesGlobalMouseMonitoring, !panel.isUserDragging {
            panel.ignoresMouseEvents = !overContent
        }
        if overContent {
            PopupHoverState.shared.hoverCursor.set()
        }

        let windowPoint = panel.convertPoint(fromScreen: screenLocation)
        let contentPoint = contentView.convert(windowPoint, from: nil)
        guard contentView.bounds.contains(contentPoint) else {
            PopupHoverState.shared.location = nil
            return
        }

        let y = contentView.isFlipped ? contentPoint.y : contentView.bounds.height - contentPoint.y
        let point = CGPoint(x: contentPoint.x, y: y)
        // Skip identical locations: @Published emits on every assignment, so hit-tests would rerun at event-monitor rate.
        guard point != PopupHoverState.shared.location else { return }
        PopupHoverState.shared.location = point
    }

    func updateSubBarHover(at screenLocation: CGPoint, toggleClickThrough: Bool = true) {
        guard subBarController.isShowing else {
            SubBarHoverState.shared.location = nil
            return
        }

        let subPanel = subBarController.panel
        guard subPanel.isVisible, let contentView = subPanel.contentView else {
            SubBarHoverState.shared.location = nil
            return
        }

        let overContent = subBarController.isOverContent(screenLocation)
        if toggleClickThrough, SubBarHoverState.shared.usesGlobalMouseMonitoring {
            subPanel.ignoresMouseEvents = !overContent
        }
        if overContent {
            NSCursor.arrow.set()
        }

        let windowPoint = subPanel.convertPoint(fromScreen: screenLocation)
        let contentPoint = contentView.convert(windowPoint, from: nil)
        if contentView.bounds.contains(contentPoint) {
            let y = contentView.isFlipped ? contentPoint.y : contentView.bounds.height - contentPoint.y
            let point = CGPoint(x: contentPoint.x, y: y)
            if point != SubBarHoverState.shared.location {
                SubBarHoverState.shared.location = point
            }
        } else {
            SubBarHoverState.shared.location = nil
        }

        guard !subBarController.isPinned else {
            clearPendingGroupAim()
            return
        }

        // Is the pointer anywhere over the sub-bar window (including comfort margin)?
        let overSubBar = subBarController.panelFrame.insetBy(dx: -4, dy: -4).contains(screenLocation)
        let hoveredIndex: Int? = isOverPanelContent(screenLocation) ? hoveredBarSlotIndex : nil
        let isParentGroup = hoveredAction?.id == subBarController.activeState?.groupID
        let isImmediateNeighbor = hoveredIndex.map { subBarController.isImmediateNeighbor(actionIndex: $0) } ?? false
        let region = Self.subBarPointerRegion(
            overSubBarContent: overContent,
            isParentGroup: isParentGroup,
            isImmediateNeighbor: isImmediateNeighbor,
            overMainBarContent: hoveredIndex != nil,
            overSubBarFrame: overSubBar
        )

        switch region {
        case .subBarContent, .parentGroup, .subBarShadow:
            clearPendingGroupAim()
            subBarController.cancelGrace()
        case .immediateNeighbor:
            subBarController.cancelGrace()
            if let targetID = hoveredBarTargetID, hoveredAction?.opensSubActions != true {
                beginNeighborDismissAimIfNeeded(for: targetID)
            }
        case .distantAction:
            // Pointer is over a distant action on the main bar: close the sub-bar!
            clearPendingGroupAim()
            subBarController.hide()
        case .outside:
            // Pointer has left both the sub-bar and the main bar (moving across the gap or away)
            clearPendingGroupAim()
            subBarController.startGrace()
        }
    }

    enum SubBarPointerRegion: Equatable {
        case subBarContent
        case parentGroup
        case immediateNeighbor
        case distantAction
        case subBarShadow
        case outside
    }

    /// Main-bar actions outrank the sub-bar's expanded shadow ring, which can overlap a right-hand
    /// neighbor. Without that priority the shadow branch clears the neighbor's aim timer.
    nonisolated static func subBarPointerRegion(
        overSubBarContent: Bool,
        isParentGroup: Bool,
        isImmediateNeighbor: Bool,
        overMainBarContent: Bool,
        overSubBarFrame: Bool
    ) -> SubBarPointerRegion {
        if overSubBarContent { return .subBarContent }
        if isParentGroup { return .parentGroup }
        if isImmediateNeighbor { return .immediateNeighbor }
        if overMainBarContent { return .distantAction }
        if overSubBarFrame { return .subBarShadow }
        return .outside
    }

    /// Feeds hover from the `.activeAlways` tracking areas, keeping hover, tooltips, and sub-bars alive while OpenClip is inactive
    /// (e.g. over another app's fullscreen Space). Recomputed from the live cursor, since relayout can emit spurious exits.
    /// Skips click-through: with no monitor, ignoring events would strand the panel.
    func handleTrackingMouseMoved() {
        let cursorLoc = NSEvent.mouseLocation
        guard !shouldIgnoreStationaryPointerDuringKeyboardNav(cursorLoc) else { return }
        updatePopupHover(at: cursorLoc, toggleClickThrough: false)
        updateSubBarHover(at: cursorLoc, toggleClickThrough: false)
        trackPointerForGroupAim(at: cursorLoc)
    }
    
    @objc private func appDidDeactivate() {
        // A right-click resigns active before rightMouseUp; skip hide() so the right-click completes. Modal cards survive focus changes.
        if !isMenuTracking && !isRightClickInProgress && !cardIsModal {
            hide()
        }
    }

    @objc func windowDidResignKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === panel else { return }
        // A key panel (search or content) resigns key when another window is clicked. Dismiss unless modal.
        if !cardIsModal {
            hide()
        }
    }

    @objc func workspaceDidActivateApp(_ notification: Notification) {
        guard let app = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
            ?? NSWorkspace.shared.frontmostApplication else { return }
        if app.bundleIdentifier == Bundle.main.bundleIdentifier { return }
        // In actions mode, the source app stays active without dismissing. In search/content,
        // switching back to the source app (when unpinned) should dismiss just like any other app switch.
        if modeStore.mode == .actions,
           let sourceBundleID = currentContext?.sourceApp.bundleID,
           app.bundleIdentifier == sourceBundleID {
            return
        }
        // Grace period: a clipboard manager's self-dismiss can queue an activation for the destination app. Ignore it within 300 ms of opening.
        if sessionShowTime > 0,
           (ProcessInfo.processInfo.systemUptime - sessionShowTime) < PopupMetrics.focusSwitchGracePeriod {
            return
        }
        // Modal result cards survive focus changes (parity with appDidDeactivate).
        if cardIsModal { return }
        if !isRightClickInProgress {
            hide()
        }
    }

    @objc func workspaceActiveSpaceDidChange() {
        hide()
    }

    // MARK: - Tooltip Presentation

    /// Presents a bar button's hover tooltip in the screen-space window, avoiding the expanded sub-bar so it flips above or below the bar.
    private func presentTooltip(text: String, localFrame: CGRect, effectiveTheme: String, isDark: Bool) {
        var avoidanceRects: [CGRect] = []
        if toastController.isShowing, toastController.currentPlacement != .overlay {
            avoidanceRects.append(toastController.panelFrame)
        }
        if subBarController.isShowing {
            avoidanceRects.append(subBarController.panelFrame)
        }
        PopupTooltipCoordinator.present(
            text: text,
            localFrame: localFrame,
            in: panel,
            tooltipController: tooltipController,
            avoidanceRects: avoidanceRects,
            effectiveTheme: effectiveTheme,
            isDark: isDark
        )
    }

    // MARK: - Sub-Bar Presentation

    func showSubBar(for action: any Action, index: Int, frame: CGRect, isPinned: Bool) {
        clearPendingGroupAim()
        guard let context = currentActionContext else { return }
        let resolver = SubActionResolver()
        let catalog = currentActions ?? ActionCoordinator.shared.resolveActions(for: context)
        let children = resolver.subActions(of: action, in: catalog)
        guard !children.isEmpty else {
            subBarController.hide()
            modeStore.isSubBarActive = false
            modeStore.activeSubGroupID = nil
            return
        }

        let buttonScreenFrame = PopupTooltipCoordinator.screenFrame(for: frame, in: panel)
        modeStore.isSubBarActive = true
        modeStore.activeSubGroupID = action.id

        let scale = PopupMetrics.scaleMultiplier(for: settingsStore.get(SettingKey.popupScale))
        let rawTheme = settingsStore.get(SettingKey.popupTheme)
        let appearance = settingsStore.get(SettingKey.popupThemeColor)
        let systemIsDark = NSApp.effectiveAppearance.name.rawValue.contains("Dark")
        let effectiveTheme = PopupThemeModel.effectiveTheme(storedTheme: rawTheme, appearance: appearance, systemIsDark: systemIsDark)
        let effectiveColorScheme = PopupThemeModel.effectiveScheme(appearance: appearance, systemIsDark: systemIsDark)

        let mainBarAbove: Bool
        if let panel, let currentContext {
            mainBarAbove = PopupPositioner.isPlacedAbove(frame: panel.frame, releasePoint: currentContext.cursorPosition)
        } else {
            mainBarAbove = modeStore.searchResultsAbove
        }

        let actuallyAbove = subBarController.show(
            for: action,
            parentIndex: index,
            subActions: children,
            parentButtonScreenFrame: buttonScreenFrame,
            mainBarScreenFrame: panel?.frame,
            isPinned: isPinned,
            searchResultsAbove: modeStore.searchResultsAbove,
            mainBarAbove: currentContext?.source == .ocr ? false : mainBarAbove,
            effectiveTheme: effectiveTheme,
            effectiveColorScheme: effectiveColorScheme,
            scale: scale,
            context: context,
            presenter: ActionCustomizationManager.shared,
            modeStore: modeStore,
            settingsStore: settingsStore,
            onResult: { [weak self] result in
                self?.subBarController.hide()
                self?.modeStore.isSubBarActive = false
                self?.modeStore.activeSubGroupID = nil
                self?.deliverResult(result)
            },
            onRunAI: { [weak self] actionID in
                self?.recordActionPerformed(actionID)
                guard let self, let preset = AIServiceManager.shared.preset(forActionID: actionID) else { return }
                self.subBarController.hide()
                self.modeStore.isSubBarActive = false
                self.modeStore.activeSubGroupID = nil
                let prompt = AIServiceManager.shared.promptForPreset(preset)
                self.runAIPreset(prompt: prompt, title: preset.title, presetID: preset.id)
            },
            onRunLoadingAction: { [weak self] action, clickIntent in
                guard let self, let context = self.currentActionContext else { return }
                self.captureToastFocusXIfPointerTriggered()
                self.subBarController.hide()
                self.modeStore.isSubBarActive = false
                self.modeStore.activeSubGroupID = nil
                self.runLoadingAction(action, with: context, isSecondaryClick: clickIntent == .secondary)
            },
            onWillPerformAction: { [weak self] action, clickIntent in
                self?.prepareWillPerformAction(action, clickIntent: clickIntent) ?? false
            },
            onActionPerformed: { [weak self] actionID in
                self?.recordActionPerformed(actionID)
            },
            onClickIntent: { [weak self] in self?.pendingClickIntent ?? .primary },
            onPointerSelectedTarget: { [weak self] target, page in
                self?.syncKeyboardSubSelectionFromPointer(target: target, page: page)
            },
            onPageChanged: { [weak self] page in
                self?.syncKeyboardSubPageFromCursor(page)
            }
        )
        modeStore.subBarAbove = actuallyAbove
        updateToastPlacement()
    }

    /// Frontmost app when an in-place answer lands; pasting is only safe into the selection's app. Settable for tests.
    var frontmostBundleIDProvider: @MainActor () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }

    /// Test seam to check whether the captured selection is still current at delivery.
    internal var selectionIsCurrent: @MainActor (SelectionContext) -> Bool = { _ in true }

    func captureToastFocusXIfPointerTriggered() {
        guard !modeStore.keyboardNavigation.isActive else {
            lastToastFocusX = nil
            return
        }
        let pointer = pointerLocationProvider()
        let inMain = panel?.isVisible == true && panel?.frame.contains(pointer) == true
        let inSubBar = subBarController.isShowing && subBarController.panelFrame.contains(pointer)
        lastToastFocusX = (inMain || inSubBar) ? pointer.x : nil
    }

    var openWindowToastAnchor: (frame: NSRect, placement: ToastPlacement, avoidance: [CGRect], preferredX: CGFloat?)? {
        if let panel, panel.isVisible {
            let avoidance = subBarController.isShowing ? [subBarController.panelFrame] : []
            return (panel.frame, .anchored, avoidance, lastToastFocusX)
        }
        if let lastPopupFrame {
            return (lastPopupFrame, .overlay, [], lastToastFocusX)
        }
        return nil
    }

    /// Feedback lives in its own window; the action panel never grows or shrinks for it.
    func updateToastPlacement() {
        guard toastController.isShowing, toastController.currentPlacement != .overlay, let panel else { return }
        let avoidance = subBarController.isShowing ? [subBarController.panelFrame] : []
        toastController.reposition(anchorFrame: panel.frame, avoidanceRects: avoidance)
    }

    /// Spinner shown while Capture Text recognizes; the OCR popup, a failure toast, or `hideCaptureProgress` replaces it.
    func showCaptureProgress(at point: CGPoint, onCancel: @escaping () -> Void) {
        toastController.show(StatusFeedback(message: String(localized: "Recognizing text…"), style: .info, isLoading: true),
                             placement: .nearCursor(point), onCancel: onCancel)
        captureToastPresentationID = toastController.presentationID
    }

    func hideCaptureProgress() {
        guard isCaptureToastCurrent, toastController.isLoading else { return }
        toastController.hide()
        captureToastPresentationID = nil
    }

    /// Shows feedback anchored to the open window, centered on the last popup frame if closed, or near the cursor otherwise.
    public func showToast(_ feedback: StatusFeedback, at point: CGPoint? = nil) {
        if let point {
            let avoidance = subBarController.isShowing ? [subBarController.panelFrame] : []
            toastController.show(feedback, anchorFrame: panel?.frame ?? lastPopupFrame,
                                 placement: .nearCursor(point), avoidanceRects: avoidance)
            return
        }
        if let anchor = openWindowToastAnchor {
            toastController.show(feedback, anchorFrame: anchor.frame,
                                 placement: anchor.placement, avoidanceRects: anchor.avoidance,
                                 preferredX: anchor.preferredX)
        } else {
            toastController.show(feedback)
        }
    }

    /// Status feedback uses its own cursor-relative window even after the popup has hidden.
    func presentToast(_ feedback: StatusFeedback) {
        showToast(feedback)
    }

    /// Config-open: posts the configuration notification so Preferences presents the action's editor.
    func presentConfiguration(for request: ConfigurationRequest) {
        NotificationCenter.default.post(
            name: .openClipOpenActionConfiguration,
            object: nil,
            userInfo: ["request": request]
        )
    }
}

extension NSView {
    func firstDescendant<T: NSView>(ofType type: T.Type = T.self, where predicate: (T) -> Bool = { _ in true }) -> T? {
        if let match = self as? T, predicate(match) { return match }
        for subview in subviews {
            if let found = subview.firstDescendant(ofType: type, where: predicate) { return found }
        }
        return nil
    }
}
