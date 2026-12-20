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
import QuartzCore
import SwiftUI
import Combine
import Core
import OpenSelection

@MainActor
public class PopupWindowController {
    var panel: PopupPanel?
    // Re-shows keep the AI session but invalidate pending Space recovery from an earlier presentation.
    private(set) var presentationAttemptID = UUID()
    private var didAttemptSpaceRecovery = false
    private var spaceRecoveryAttempts = 0
    private static let maxSpaceRecoveryAttempts = 2
    private var globalEventMonitor: Any?
    private var localEventMonitor: Any?
    private var currentContext: SelectionContext?
    public var sourceAppBundleID: String? { currentContext?.sourceApp.bundleID }
    var currentActionContext: ActionContext?
    private var cardAbove = false
    /// Popup display mode (actions bar ↔ search palette ↔ result card), observed by PopupView.
    public let modeStore = PopupModeStore()
    private var cancellables = Set<AnyCancellable>()

    /// Records action usage for search recency ranking.
    private let usageStore = ActionUsageStore()
    /// Frontmost app before the panel became key (search or content); captured once per session in
    /// show(for:), reactivated on exitKeyMode/hide, cleared only by hide().
    var previousFrontmostApp: NSRunningApplication?

    /// Frame of the main bar prior to entering search mode, so exitSearch() can restore exact placement.
    private var preSearchFrame: NSRect?

    /// Opened directly into search (e.g. by shortcut): exitSearch() dismisses instead of falling back to the bar.
    public private(set) var openedDirectlyInSearch: Bool = false

    /// Session start time. `workspaceDidActivateApp` ignores activations within ~300 ms, when a clipboard manager's queued activation can arrive.
    var sessionShowTime: TimeInterval = 0

    private var hoveredAction: (any Action)?
    /// Stable ID of the hovered main-bar control (action ID, `"bar.search"`, or `"bar.chevron.*"`).
    private var hoveredBarTargetID: String?
    /// Left-to-right visual slot index of the hovered main-bar control, matching `ActiveSubGroupState.parentIndex`.
    private var hoveredBarSlotIndex: Int?
    /// Latest rendered button frames keyed by target in `popupHoverSpace`, reported by `PopupView`.
    private var barHoverFrames: [PopupHoverTarget: CGRect] = [:]
    /// Latest page index rendered by `PopupView` so double-tap and chevron clicks stay in sync.
    private var lastVisibleMainBarPage: Int = 0
    /// Screen-space cursor location frozen on the last keyboard action so resize/page-shift relayout under a stationary pointer doesn't hijack focus.
    private var keyboardPointerFreezeOrigin: CGPoint? = nil
    private var commandHintsDelayTask: Task<Void, Never>?
    var commandHintsDelayNanoseconds: UInt64 = 180_000_000

    /// Last two pointer samples for sub-bar menu-aim. `previous` is the sample before `latest`.
    private var latestPointerLocation: CGPoint?
    private var previousPointerLocation: CGPoint?
    private var lastPointerMoveTime: TimeInterval?
    private var pendingGroupAim: PendingGroupAim?
    private var groupAimRestTask: Task<Void, Never>?

    /// Pending aim toward an immediate neighbor. Committing switches to an adjacent group or,
    /// for a normal action, dismisses the open row.
    private struct PendingGroupAim {
        let groupID: String
        let commit: @MainActor () -> Void
    }

    private struct AimSegment {
        var previous: CGPoint?
        var current: CGPoint
        var isNewMovement: Bool
    }

    private var isMenuTracking = false

    /// Tracks whether a right-click mouse-down originated within the popup bar.
    private var isRightClickInProgress = false

    /// Click intent of the latest bar/palette action (left vs right/⇧). Snapshotted into a `DeliveryContext` when the action performs.
    private var pendingClickIntent: ActionResultDelivery.ClickIntent = .primary

    /// Declared delivery of the latest bar/palette action. Set just before it runs; consumed once by the next `deliverResult`.
    var pendingDelivery: ActionDelivery? = nil

    /// Latest action's title for the card header. Same lifecycle as `pendingDelivery`.
    var pendingActionTitle: String? = nil

    /// Latest action's display icon for the card header. Same lifecycle as `pendingActionTitle`.
    var pendingActionIcon: ActionIcon? = nil

    /// Latest action's ID for delivery preference resolution. Same lifecycle as `pendingActionTitle`.
    var pendingActionID: String? = nil

    /// Latest action's recommended result. Same lifecycle as `pendingActionTitle`.
    var pendingActionRecommendedResult: ActionResultDeliveryMode? = nil

    /// Latest action's output kind. Same lifecycle as `pendingActionTitle`.
    var pendingActionOutputKind: ActionOutputKind? = nil

    /// Latest action's card format. Same lifecycle as `pendingActionTitle`.
    var pendingActionPresentation: ResultPresentation? = nil

    /// Delivery context snapshotted before an action performs. Kept across hide() so async actions deliver with it.
    var inFlightDeliveryContext: DeliveryContext? = nil

    /// Frontmost-app provider; injectable for app-switching tests.
    var frontmostApplicationProvider: @MainActor () -> NSRunningApplication? = {
        NSWorkspace.shared.frontmostApplication
    }

    /// Paste-support probe; injectable for tests.
    private let pasteProbe: PasteAvailabilityProbing

    /// Focused-element editability probe for sessions that start without a selection; injectable for tests.
    private let editabilityProbe: @MainActor () async -> Bool?

    /// Capabilities from the last shown session. A completion paste delivered after `hide()` still
    /// knows where the session pointed; liveness is rechecked at delivery. The session ID keeps a
    /// late editability probe from leaking into a later session.
    private var lastCapabilities: TargetCapabilities = .unknown
    private var lastCapabilitiesSession: UUID?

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
    private var currentActions: [any Action]? = nil

    /// Last on-screen popup frame (screen coords), kept after hide() so toasts stay where the popup was.
    var lastPopupFrame: NSRect?
    /// Horizontal pointer coordinate captured on mouse-triggered actions so toasts align with the clicked button.
    private var lastToastFocusX: CGFloat?
    var pointerLocationProvider: @MainActor () -> CGPoint = { NSEvent.mouseLocation }

    /// Settings store for the per-click result-delivery preference.
    private let settingsStore: SettingsStore

    /// Session token for AI streaming, bumped by hide() and show(for:). Chunks from an abandoned stream are dropped on mismatch.
    public private(set) var aiSessionID = UUID()

    /// Live AI stream for the session, cancelled directly by hide() rather than via SwiftUI teardown, which can race AppKit's hide().
    var activeStreamingTask: Task<Void, Never>?
    private var activeAIPresetID: String?

    /// Active loading action task reference so clicking the loading toast can cancel in-flight execution.
    var activeLoadingTask: Task<Void, Never>?
    private var activeLoadingID: UUID?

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
    /// Smooth NSPanel width-morphing state during bar pagination.
    private var isPageWidthMorphing = false
    private var pendingPageTargetSize: CGSize?
    private var pageWidthSettleTask: Task<Void, Never>?
    private var pageWidthSettleGeneration = 0
    var pageMorphSettleDelayNanoseconds: UInt64 = PopupMetrics.pageMorphSettleNanoseconds
    var reduceMotionProvider: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// True while a detached interactive surface is open (`ActionResult.suspendsScrollDismissal`). Cleared when the session ends.
    private var isScrollDismissalSuspended = false
    private var distanceDismissGraceUntil: TimeInterval?

    public init(resultHandler: ActionResultHandler = DefaultActionResultHandler(),
                 pasteProbe: PasteAvailabilityProbing = PasteAvailabilityProbe(),
                 editabilityProbe: @escaping @MainActor () async -> Bool? = {
                     guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
                     return await FocusedEditabilityProbe.shared.probe(pid: app.processIdentifier)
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
            guard let editable = await self.editabilityProbe() else { return }
            guard self.presentationAttemptID == attemptID else { return }
            // Record the answer even if the popup already hid: a loading action may deliver after
            // the probe finishes.
            self.lastCapabilities.textInsertion = editable ? .available : .unavailable
            guard let context = self.currentContext, context.isEditable == nil else { return }
            let updated = context.with(isEditable: editable)
            self.currentContext = updated
            self.lastCapabilities = updated.targetCapabilities()
            if let existing = self.currentActionContext {
                self.currentActionContext = ActionContext(
                    selection: updated,
                    modifiers: existing.modifiers,
                    isSecondaryClick: existing.isSecondaryClick,
                    match: existing.match,
                    pasteTargetAvailable: existing.pasteTargetAvailable,
                    visibilityMemo: existing.visibilityMemo
                )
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
        show(for: context, pasteAvailable: pasteAvailable, preservingSessionID: nil, streamingTask: nil, initialMode: initialMode)
    }

    func show(for context: SelectionContext, pasteAvailable: Bool?, preservingSessionID: UUID?, streamingTask: Task<Void, Never>?, initialMode: PopupMode = .actions) {
        ActionSound.prepareIfEnabled()
        presentationAttemptID = UUID()
        didAttemptSpaceRecovery = false
        spaceRecoveryAttempts = 0
        let attemptID = presentationAttemptID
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

        let actionContext = ActionContext(selection: selectionContext, modifiers: [])
        currentActionContext = actionContext
        lastCapabilities = actionContext.capabilities
        lastCapabilitiesSession = attemptID
        if selectionContext.isEditable == nil {
            refreshTargetEditability(attemptID: attemptID)
        }
        let availableActions = ActionCoordinator.shared.resolveActions(for: actionContext)

        let panel = self.panel ?? PopupPanel()
        self.panel = panel
        // A fresh show is placed as-is; enterSearch() re-enables pinning for growth.
        cancelPageWidthMorph()
        panel.pinBottomEdgeOnResize = false
        panel.releasesBottomPinAfterGrowth = false
        panel.horizontalAnchor = .none
        modeStore.paginationHorizontalAnchor = .right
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
        let catalog = ActionCoordinator.shared.searchCatalog(for: actionContext)
        var combinedActions = activeActions
        for item in catalog where !combinedActions.contains(where: { $0.id == item.id }) {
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

        let rootView = PopupView(
            settingsStore: settingsStore,
            actions: activeActions,
            allActions: activeActions,
            context: actionContext,
            screenWidth: screenBounds.width,
            initialAICardAboveBar: cardAbove,
            modeStore: modeStore,
            sessionID: aiSession,
            registerStreamingTask: { [weak self] task in
                self?.activeStreamingTask = task
            },
            onEnterSearch: { [weak self] frame in self?.enterSearch(buttonLocalFrame: frame) },
            onExitSearch: { [weak self] in self?.exitSearch() },
            onExitContent: { [weak self] in self?.exitContent() },
            onDismissContent: { [weak self] in self?.hide() },
            onCardDrag: { [weak self] phase in self?.handleCardDrag(phase) },
            onResize: { [weak self] edge, phase in self?.handleResize(edge, phase: phase) },
            onPinCard: { [weak self] in self?.pinCard() },
            onCardEffect: { [weak self] result in
                self?.performCardEffect(result)
            },
            onResult: { [weak self] result in
                self?.deliverResult(result)
            },
            onContentSizeChange: { [weak self] size in
                self?.resizePanel(to: size)
                self?.keepPanelOnScreen()
                self?.updateToastPlacement()
            },
            onAIStateChange: { [weak self] active, _ in
                self?.setAIProcessing(active, session: aiSession)
            },
            onAIResult: { [weak self] text, isError, title, isStreaming in
                self?.showResultCard(text: text, isError: isError, title: title, isStreaming: isStreaming, session: aiSession)
            },
            onRequestSubBarToggle: { [weak self] action, index, frame in
                self?.handleSubBarToggle(for: action, index: index, frame: frame)
            },
            onRequestSubBarDwell: { [weak self] action, index, frame in
                self?.handleSubBarDwell(for: action, index: index, frame: frame)
            },
            onCancelSubBarDwell: { [weak self] in
                self?.handleCancelSubBarDwell()
            },
            onHoveredActionChanged: { [weak self] action, targetID, slotIndex in
                self?.updateHoveredAction(action, targetID: targetID, slotIndex: slotIndex)
            },
            onBarNavigationContextChanged: { [weak self] layout, frames, visiblePage in
                self?.updateBarNavigationContext(layout: layout, frames: frames, visiblePage: visiblePage)
            },
            onPointerSelectedTarget: { [weak self] target, currentPage in
                self?.syncKeyboardSelectionFromPointer(target: target, currentPage: currentPage)
            },
            onEnteredScopedSearch: { [weak self] action, frame in
                self?.enterScopedSearch(for: action, buttonLocalFrame: frame)
            },
            onPaginationAnchor: { [weak self] anchor, expectedWidth in
                self?.prepareForPagination(anchor: anchor, expectedWidth: expectedWidth) ?? false
            },
            onActionPerformed: { [weak self] actionID in
                self?.recordActionPerformed(actionID)
            },
            onWillPerformAction: { [weak self] action, clickIntent in
                guard let self, let context = self.currentActionContext,
                      self.canPerformAction(action, in: context) else { return false }
                self.pendingDelivery = action.delivery
                self.pendingActionTitle = action.title
                self.pendingActionIcon = action.displayIcon(using: ActionCustomizationManager.shared)
                self.pendingActionID = action.id
                self.pendingActionRecommendedResult = action.chrome.recommendedResult
                self.pendingActionOutputKind = action.chrome.outputKind
                self.pendingActionPresentation = action.chrome.presentation
                self.inFlightDeliveryContext = self.deliverySnapshot(for: action, clickIntent: clickIntent)
                self.captureToastFocusXIfPointerTriggered()
                return true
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
            onFollowUp: { [weak self] instruction in
                self?.runFollowUp(instruction)
            },
            onCancelFollowUp: { [weak self] in
                self?.cancelFollowUp()
            },
            onStepVersion: { [weak self] delta in
                self?.stepVersion(delta)
            },
            onClickIntent: { [weak self] in self?.pendingClickIntent ?? .primary },
            onShowTooltip: { [weak self] text, localFrame, theme, isDark in
                self?.presentTooltip(text: text, localFrame: localFrame, effectiveTheme: theme, isDark: isDark)
            },
            onHideTooltip: { [weak self] in
                self?.tooltipController.hide()
            }
        )
        syncPanelAppearance(panel)
        let hosting = PopupPanel.ContentView(rootView: rootView)
        // Prevent NSHostingView from auto-resizing the NSPanel via window constraints mid-animation.
        hosting.sizingOptions = []
        hosting.onMouseMoved = { [weak self] in self?.handleTrackingMouseMoved() }
        panel.contentView = hosting
        panel.contentView?.layoutSubtreeIfNeeded()
        let size = sanitizedPopupSize(hosting.measuredFittingSize())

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
        // transition can settle after the first check, so keep checking through the second window.
        Task { @MainActor [weak self] in
            let delays: [UInt64] = [150_000_000, 450_000_000, 600_000_000]
            for (index, delay) in delays.enumerated() {
                try? await Task.sleep(nanoseconds: delay)
                guard let self, self.presentationAttemptID == attemptID, self.currentContext != nil else { return }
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
              (!panel.isKeyWindow || modeStore.keyboardNavigation.isActive),
              modeStore.mode == .actions,
              let sourcePID = context.sourceApp.pid,
              frontmostPID == sourcePID else { return false }
        didAttemptSpaceRecovery = true
        spaceRecoveryAttempts += 1
        logPresentation("space-recovery-start")
        // Reordering the same window failed in live traces; keep the hosting view but give WindowServer a new window identity.
        let wasKey = panel.isKeyWindow
        let frame = panel.frame
        let content = panel.contentView
        let replacement = makePanel()
        replacement.heightCap = panel.heightCap
        replacement.appearance = panel.appearance
        replacement.ignoresMouseEvents = panel.ignoresMouseEvents
        replacement.allowsKey = panel.allowsKey
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: panel)
        // Swap `self.panel` before ordering out so `windowDidResignKey(_:)` ignores the retired window.
        self.panel = replacement
        panel.orderOut(nil)
        panel.contentView = nil
        replacement.contentView = content
        replacement.setFrame(frame, display: false)
        replacement.pinBottomEdgeOnResize = panel.pinBottomEdgeOnResize
        replacement.releasesBottomPinAfterGrowth = panel.releasesBottomPinAfterGrowth
        replacement.horizontalAnchor = panel.horizontalAnchor
        NotificationCenter.default.addObserver(self, selector: #selector(panelOcclusionDidChange(_:)),
            name: NSWindow.didChangeOcclusionStateNotification, object: replacement)
        if wasKey {
            replacement.makeKeyAndOrderFront(nil)
        } else {
            replacement.orderFront(nil)
        }
        lastPopupFrame = replacement.frame
        logPresentation("space-recovery-recreated")
        return true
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
        presentationAttemptID = UUID()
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
        lastCapabilitiesSession = presentationAttemptID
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

    /// Hotkey-driven toggle: dismisses the popup if already visible.
    public func toggleMode() {
        guard panel?.isVisible == true else { return }
        hide()
    }

    /// Records the frontmost app before the panel becomes key. Captures once per session (hide() clears it), never OpenClip itself.
    private func captureFrontmostAppIfNeeded() {
        guard previousFrontmostApp == nil,
              let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
        previousFrontmostApp = app
    }

    /// Makes the panel key (a scoped exception to the never-key rule) without activating OpenClip, so the source app stays active.
    private func enterKeyMode() {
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
        if preSearchFrame == nil {
            preSearchFrame = panel.frame
        }
        cancelPageWidthMorph()
        subBarController.hide()
        resetPaginationGesture()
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

        if let buttonLocalFrame {
            panel.horizontalAnchor = .none
            let barFrame = preSearchFrame ?? panel.frame
            preSearchFrame = barFrame
            let buttonScreenMidX = barFrame.minX + buttonLocalFrame.midX
            let searchPanelWidth = currentSearchPanelWidth
            let screen = panel.screen ?? NSScreen.main
            let screenBounds = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
            let clampedMidX = PopupPositioner.searchPaletteMidX(
                buttonScreenMidX: buttonScreenMidX,
                searchWidth: searchPanelWidth,
                barMaxX: barFrame.maxX,
                screenBounds: screenBounds
            )

            panel.setFrame(CGRect(x: clampedMidX - searchPanelWidth / 2, y: panel.frame.origin.y, width: searchPanelWidth, height: panel.frame.height), display: false)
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

    private var currentPopupScale: CGFloat {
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
        let children = SubActionResolver().subActions(
            of: action,
            in: ActionCoordinator.shared.searchCatalog(for: actionContext)
        )
        enterSearch(with: SearchScope(parent: action, children: children), buttonLocalFrame: buttonLocalFrame)
    }

    private func focusSearchField() {
        guard let panel, panel.isVisible, modeStore.mode == .search else { return }
        guard let field = findTextInput(in: panel.contentView) else { return }
        panel.makeFirstResponder(field)
    }

    private func findTextInput(in view: NSView?) -> NSView? {
        guard let view else { return nil }
        if view is NSTextView || view is NSTextField { return view }
        for subview in view.subviews {
            if let found = findTextInput(in: subview) { return found }
        }
        return nil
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
        if modeStore.mode != .content {
            cancelPageWidthMorph()
            hasUserMovedCard = false
            PaletteRowShortcuts.setActive(false)
            panel?.pinBottomEdgeOnResize = modeStore.searchResultsAbove
            panel?.horizontalAnchor = .center
            // A remembered card may exceed the bar cap; let the panel grow to the screen.
            if let panel { panel.heightCap = screenBounds(for: panel).height }
            if isStreaming {
                // Lock dimensions on the first chunk so streaming doesn't resize the panel.
                let scale = currentPopupScale
                modeStore.resultCardSize = rememberedSize(for: .card) ?? CGSize(
                    width: PopupMetrics.aiCardIdealWidth * scale,
                    height: PopupMetrics.aiCardMinHeight * scale
                )
                modeStore.isSurfaceUserSized = true
            } else {
                modeStore.resultCardSize = rememberedSize(for: .card)
                modeStore.isSurfaceUserSized = false
            }
            withAnimation(PopupMetrics.pageSpring) {
                modeStore.mode = .content
            }
            enterKeyMode()
        }

        // Nudge the hosting view to re-measure; NSHostingView won't re-measure on its own.
        fitPanelToContent()
        // Retry after the display cycle (DispatchQueue.main.async, not Task.yield, which doesn't guarantee a display pass).
        DispatchQueue.main.async { [weak self] in
            guard let self, self.modeStore.mode == .content else { return }
            self.fitPanelToContent()
            if !isStreaming { self.focusResultCard() }
        }
        // Safety-net retry: SwiftUI swaps the whole view tree on first content-mode entry.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, self.modeStore.mode == .content else { return }
            self.fitPanelToContent()
            if !isStreaming { self.focusResultCard() }
        }
    }

    /// Re-measures the hosting view, resizes the panel to its content, and nudges it back on screen.
    private func fitPanelToContent() {
        guard let contentView = panel?.contentView else { return }
        let measured: CGSize
        if let hosting = contentView as? PopupPanel.ContentView {
            measured = hosting.measuredFittingSize()
        } else {
            contentView.invalidateIntrinsicContentSize()
            contentView.layoutSubtreeIfNeeded()
            measured = contentView.fittingSize
        }
        resizePanel(to: sanitizedPopupSize(measured))
        keepPanelOnScreen()
    }

    /// Minimally moves an auto-placed resizable surface back on screen. User-dragged cards are left alone.
    private func keepPanelOnScreen() {
        guard let panel, panel.isVisible, resizableSurface != nil, !hasUserMovedCard else { return }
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

    // MARK: - Resizable Surfaces

    /// The resizable popup surface (the result card). The search palette is content-sized and not resizable.
    private enum ResizableSurface {
        case card

        func minSize(scale: CGFloat) -> CGSize {
            CGSize(width: PopupMetrics.aiCardMinWidth * scale, height: PopupMetrics.aiCardMinHeight * scale)
        }

        var widthKey: SettingKey<Double> { SettingKey.resultCardWidth }

        var heightKey: SettingKey<Double> { SettingKey.resultCardHeight }
    }

    /// The resizable surface on screen, if any (only the result card).
    private var resizableSurface: ResizableSurface? {
        switch modeStore.mode {
        case .content: return .card
        case .search, .actions: return nil
        }
    }

    private func liveSize(for surface: ResizableSurface) -> CGSize? {
        switch surface {
        case .card: return modeStore.resultCardSize
        }
    }

    private func setLiveSize(_ size: CGSize?, for surface: ResizableSurface) {
        switch surface {
        case .card: modeStore.resultCardSize = size
        }
    }

    /// Last user size for `surface`, fitted to `screenBounds`; nil until resized, so default sizing applies.
    private func rememberedSize(for surface: ResizableSurface, in screenBounds: CGRect? = nil) -> CGSize? {
        let width = settingsStore.get(surface.widthKey)
        let height = settingsStore.get(surface.heightKey)
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        let bounds = screenBounds ?? panel.map { self.screenBounds(for: $0) } ?? Self.fallbackScreenBounds
        return PopupResizeGeometry.fit(CGSize(width: width, height: height), minSize: surface.minSize(scale: currentPopupScale), in: bounds)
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
            cancelPageWidthMorph()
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

    /// Cursor, size, and surface captured at resize start; nil when no resize is in flight.
    private var resizeAnchor: (mouse: CGPoint, size: CGSize, surface: ResizableSurface)?

    /// Resizes the card from its handle, like `handleCardDrag`: absolute cursor position against the `.began` anchor, top-left fixed,
    /// clamped to the surface minimum and the screen. `.ended` remembers the size.
    func handleResize(_ edge: PopupResizeEdge, phase: ResultCardDragPhase, mouseLocation: CGPoint? = nil) {
        guard let panel, let surface = resizableSurface else { return }
        let mouse = mouseLocation ?? NSEvent.mouseLocation
        switch phase {
        case .began:
            cancelPageWidthMorph()
            // Same panel state as a move: no click-through mid-drag, and no re-centering or bottom pinning that would fight the top-left frames.
            panel.prepareForUserDrag()
            panel.pinBottomEdgeOnResize = false
            panel.releasesBottomPinAfterGrowth = false
            // Start from the on-screen size so the handle stays under the pointer; the dragged size is then used verbatim.
            modeStore.isSurfaceUserSized = true
            resizeAnchor = (mouse: mouse, size: currentSurfaceSize(in: panel), surface: surface)
        case .changed:
            guard let anchor = resizeAnchor, anchor.surface == surface else { return }
            let proposed = PopupResizeGeometry.size(
                from: anchor.size, edge: edge, anchorMouse: anchor.mouse, mouse: mouse)
            let size = PopupResizeGeometry.clamp(
                proposed,
                minSize: surface.minSize(scale: currentPopupScale),
                panelTopLeft: CGPoint(x: panel.frame.minX, y: panel.frame.maxY),
                screenBounds: screenBounds(for: panel))
            applySize(size, for: surface, to: panel)
        case .ended:
            guard let anchor = resizeAnchor, anchor.surface == surface else { return }
            resizeAnchor = nil
            panel.endUserDrag()
            // The dragged size persists until the surface closes (`isSurfaceUserSized`).
            if let size = liveSize(for: surface) {
                settingsStore.set(surface.widthKey, value: Double(size.width))
                settingsStore.set(surface.heightKey, value: Double(size.height))
            }
        }
    }

    /// On-screen surface size: the panel frame minus the shadow ring. Default sizes are never reported, so this is where the first resize starts.
    private func currentSurfaceSize(in panel: PopupPanel) -> CGSize {
        let ring = 2 * PopupMetrics.popupShadowInset
        return CGSize(width: panel.frame.width - ring, height: panel.frame.height - ring)
    }

    /// Applies a size: the panel is the surface plus its shadow ring, with the top-left corner fixed.
    private func applySize(_ size: CGSize, for surface: ResizableSurface, to panel: PopupPanel) {
        setLiveSize(size, for: surface)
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
        withAnimation(PopupMetrics.pageSpring) {
            modeStore.mode = .actions
        }
        panel?.pinBottomEdgeOnResize = modeStore.searchResultsAbove
        panel?.heightCap = PopupMetrics.popupMaxHeight
        exitKeyMode()
    }

    private func recordActionPerformed(_ actionID: String) {
        usageStore.record(actionID)
        if isOnboardingVisible {
            NotificationCenter.default.post(name: .openClipSandboxActionPerformed, object: actionID)
        }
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

    /// Runs an explicit card button (Paste/Copy) with no delivery context. Dismissing results hide the popup first, so exitKeyMode() reactivates the target app.
    private func performCardEffect(_ result: ActionResult) {
        if result.dismissesPopup {
            hide()
            handleActionResult(result, delivery: nil)
        } else {
            _ = handleEffect(result, delivery: nil)
        }
    }

    // MARK: - Panel Resize

    private func performWithoutAnimation(_ updates: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            updates()
        }
        CATransaction.commit()
    }

    /// Prepares the panel for a pagination width transition: settles any prior morph under a different
    /// anchor so the visible bar does not jump, locks the new anchor, and pre-expands the transparent
    /// panel non-animated BEFORE SwiftUI starts its spring so the anchored edge never snaps mid-flight.
    /// Returns `true` when the panel bounds or anchor changed so callers can defer the SwiftUI spring
    /// by one run-loop tick until AppKit commits the non-animated resize.
    @discardableResult
    func prepareForPagination(anchor: PopupPanel.HorizontalAnchor, expectedWidth: CGFloat? = nil) -> Bool {
        if let panel,
           let pendingSize = pendingPageTargetSize,
           pageWidthSettleTask != nil,
           panel.horizontalAnchor != anchor {
            settlePageWidthMorph(to: pendingSize)
        }
        let anchorChanged = modeStore.paginationHorizontalAnchor != anchor
        panel?.horizontalAnchor = anchor
        modeStore.paginationHorizontalAnchor = anchor
        guard modeStore.mode == .actions, !reduceMotionProvider() else {
            cancelPageWidthMorph()
            return false
        }
        isPageWidthMorphing = true
        var didPreExpand = false
        if let panel, panel.isVisible {
            let currentFrame = panel.frame
            let targetWidth = expectedWidth.map {
                sanitizedPopupSize(CGSize(width: $0, height: currentFrame.height)).width
            } ?? currentFrame.width
            let activeScreenFrame = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
            let maxHeadroom = anchor.maxAnchoredWidth(for: currentFrame, in: activeScreenFrame)
            let preExpandedWidth = min(max(currentFrame.width, targetWidth), maxHeadroom)
            if preExpandedWidth > currentFrame.width + 0.5 {
                if let contentView = panel.contentView as? PopupPanel.ContentView {
                    contentView.activeContentWidth = pendingPageTargetSize?.width ?? currentFrame.width
                    contentView.activeHorizontalAnchor = anchor
                    panel.invalidateCursorRects(for: contentView)
                }
                performWithoutAnimation {
                    applyPanelFrame(to: CGSize(width: preExpandedWidth, height: currentFrame.height), on: panel, display: false)
                    panel.contentView?.layoutSubtreeIfNeeded()
                }
                updatePopupHover(at: pointerLocationProvider())
                didPreExpand = true
            } else if anchorChanged {
                performWithoutAnimation {
                    panel.contentView?.layoutSubtreeIfNeeded()
                }
                updatePopupHover(at: pointerLocationProvider())
                didPreExpand = true
            }
        }
        pageWidthSettleTask?.cancel()
        pageWidthSettleGeneration += 1
        let settleGeneration = pageWidthSettleGeneration
        let settleDelay = pageMorphSettleDelayNanoseconds
        pageWidthSettleTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: settleDelay) }
            catch { return }
            guard let self, !Task.isCancelled, self.pageWidthSettleGeneration == settleGeneration else { return }
            if let pending = self.pendingPageTargetSize {
                self.settlePageWidthMorph(to: pending)
            } else if let contentView = self.panel?.contentView as? PopupPanel.ContentView {
                // Equal-width page turns skip GeometryReader.onChange; re-measure so pre-expanded cushions trim away.
                let measured = self.sanitizedPopupSize(contentView.measuredFittingSize())
                self.settlePageWidthMorph(to: measured)
            } else {
                self.cancelPageWidthMorph()
            }
        }
        return didPreExpand
    }

    /// Resizes the panel to its content, anchored like `PopupPanel.setFrame`: a resize drag keeps the top-left; otherwise the
    /// bottom-edge pin decides. Screen and height clamping live in `PopupPanel.setFrame`.
    func resizePanel(to proposedSize: CGSize) {
        guard let panel, panel.isVisible else { return }
        let size = sanitizedPopupSize(proposedSize)
        if isPageWidthMorphing,
           modeStore.mode == .actions,
           resizeAnchor == nil,
           !reduceMotionProvider() {
            applyPageWidthMorph(to: size, on: panel)
            return
        }
        cancelPageWidthMorph()
        applyPanelFrame(to: size, on: panel)
    }

    private func applyPageWidthMorph(to targetSize: CGSize, on panel: PopupPanel) {
        let current = panel.frame.size
        let expandedWidth = max(current.width, targetSize.width)
        pendingPageTargetSize = targetSize
        pageWidthSettleTask?.cancel()
        pageWidthSettleTask = nil
        pageWidthSettleGeneration += 1

        if let contentView = panel.contentView as? PopupPanel.ContentView {
            contentView.activeContentWidth = targetSize.width
            contentView.activeHorizontalAnchor = panel.horizontalAnchor
            panel.invalidateCursorRects(for: contentView)
        }

        let morphSize = CGSize(width: expandedWidth, height: targetSize.height)
        if abs(current.width - morphSize.width) >= 1 || abs(current.height - morphSize.height) >= 1 {
            performWithoutAnimation {
                applyPanelFrame(to: morphSize, on: panel, display: false)
                panel.contentView?.layoutSubtreeIfNeeded()
            }
        } else {
            if modeStore.keyboardNavigation.isActive, modeStore.mode == .actions {
                syncKeyboardSubBarIfNeeded()
            }
            updateToastPlacement()
        }
        updatePopupHover(at: pointerLocationProvider())

        let settleGeneration = pageWidthSettleGeneration
        let settleDelay = pageMorphSettleDelayNanoseconds
        pageWidthSettleTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: settleDelay) }
            catch { return }
            guard let self, !Task.isCancelled, self.pageWidthSettleGeneration == settleGeneration else { return }
            self.settlePageWidthMorph(to: targetSize)
        }
    }

    private func settlePageWidthMorph(to targetSize: CGSize) {
        pageWidthSettleTask?.cancel()
        pageWidthSettleTask = nil
        pageWidthSettleGeneration += 1
        isPageWidthMorphing = false
        pendingPageTargetSize = nil
        guard let panel, panel.isVisible else { return }
        if let contentView = panel.contentView as? PopupPanel.ContentView {
            contentView.activeContentWidth = nil
            panel.invalidateCursorRects(for: contentView)
        }
        performWithoutAnimation {
            applyPanelFrame(to: targetSize, on: panel, display: false)
            panel.contentView?.layoutSubtreeIfNeeded()
        }
        updatePopupHover(at: pointerLocationProvider())
    }

    private func cancelPageWidthMorph() {
        pageWidthSettleTask?.cancel()
        pageWidthSettleTask = nil
        pageWidthSettleGeneration += 1
        isPageWidthMorphing = false
        pendingPageTargetSize = nil
        if let contentView = panel?.contentView as? PopupPanel.ContentView,
           contentView.activeContentWidth != nil {
            contentView.activeContentWidth = nil
            panel?.invalidateCursorRects(for: contentView)
        }
    }

    private func applyPanelFrame(to size: CGSize, on panel: PopupPanel, display: Bool = true) {
        let current = panel.frame.size
        if abs(current.width - size.width) < 1, abs(current.height - size.height) < 1 { return }
        if resizeAnchor != nil {
            // A resize handle is being dragged: the surface's top-left corner is the fixed point.
            panel.setFrame(CGRect(x: panel.frame.minX, y: panel.frame.maxY - size.height,
                                  width: size.width, height: size.height), display: display)
        } else if panel.pinBottomEdgeOnResize {
            // Bottom edge pinned (popup low on screen): keep it fixed, grow upward.
            panel.setFrame(CGRect(x: panel.frame.minX, y: panel.frame.minY,
                                  width: size.width, height: size.height), display: display)
        } else {
            // Keep the top edge fixed, grow downward.
            let newOriginY = panel.frame.maxY - size.height
            panel.setFrame(CGRect(x: panel.frame.minX, y: newOriginY,
                                  width: size.width, height: size.height), display: display)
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
        presentationAttemptID = UUID()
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
        modeStore.resultCard = nil
        modeStore.resultCardSize = nil
        modeStore.isSurfaceUserSized = false
        modeStore.canPaste = nil
        modeStore.inlineResults.removeAll()
        modeStore.pageStepRequest = nil
        modeStore.completionToggleRequest = nil
        // Clear click intent so a stale intent or declared delivery can't leak into the next session.
        pendingClickIntent = .primary
        pendingDelivery = nil
        pendingActionTitle = nil
        pendingActionIcon = nil
        pendingActionID = nil
        pendingActionRecommendedResult = nil
        pendingActionOutputKind = nil
        pendingActionPresentation = nil
        accumulatedScrollDelta = 0
        resetPaginationGesture()
        isScrollDismissalSuspended = false
        distanceDismissGraceUntil = nil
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
        cancelPageWidthMorph()
        panel?.pinBottomEdgeOnResize = false
        panel?.releasesBottomPinAfterGrowth = false
        panel?.horizontalAnchor = .none
        modeStore.paginationHorizontalAnchor = .right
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
        panel?.contentView = nil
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
        PopupHoverState.shared.boundsWidth = nil
        PopupHoverState.shared.location = nil
        SubBarHoverState.shared.boundsWidth = nil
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
              let catcher = Self.findCommandDigitCatcher(in: panel.contentView) else { return false }
        return catcher.run(row: row)
    }

    private static func findCommandDigitCatcher(in view: NSView?) -> CommandDigitCatcher.CatcherView? {
        guard let view else { return nil }
        if let catcher = view as? CommandDigitCatcher.CatcherView { return catcher }
        for subview in view.subviews {
            if let found = findCommandDigitCatcher(in: subview) { return found }
        }
        return nil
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
                modeStore.requestPageStep(step, on: target)
            }
            return true

        case .vertical:
            activePaginationClaim = pageSwipeRecognizer.hasActiveSession ? (activePaginationClaim ?? claimAtStart) : nil
        }

        return handleScrollDismissal(event)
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

    /// Test seam for routing scroll/swipe events to a bar surface without ordering real panels.
    var pagedBarSurfaceOverride: (@MainActor (CGPoint) -> PopupPageSurface?)?

    private func pagedBarSurface(for event: NSEvent, at screenLocation: CGPoint, isLocal: Bool) -> PopupPageSurface? {
        guard isLocal else { return nil }
        if let pagedBarSurfaceOverride { return pagedBarSurfaceOverride(screenLocation) }
        let targetWindow = event.window
        if subBarController.isShowing,
           targetWindow === subBarController.panel,
           subBarController.isOverContent(screenLocation) {
            return .subBar
        }
        if let panel,
           targetWindow === panel,
           isOverPanelContent(screenLocation) {
            return .mainBar
        }
        return nil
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
            let cursorLoc = NSEvent.mouseLocation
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
                let screenBounds = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? panel.frame
                let dismissalLimit = PopupMetrics.dismissalDistance(for: screenBounds)

                let dxMain = max(0, max(frame.minX - cursorLoc.x, cursorLoc.x - frame.maxX))
                let dyMain = max(0, max(frame.minY - cursorLoc.y, cursorLoc.y - frame.maxY))
                let distMain = hypot(dxMain, dyMain)

                let dist: CGFloat
                if subBarController.isShowing {
                    let subFrame = subBarController.panelFrame
                    // Safe hover pathway / corridor between main panel and sub-bar
                    let corridorMinX = min(frame.minX, subFrame.minX) - 16.0
                    let corridorMaxX = max(frame.maxX, subFrame.maxX) + 16.0
                    let corridorMinY = min(frame.minY, subFrame.minY) - 16.0
                    let corridorMaxY = max(frame.maxY, subFrame.maxY) + 16.0
                    let corridorRect = CGRect(x: corridorMinX, y: corridorMinY, width: corridorMaxX - corridorMinX, height: corridorMaxY - corridorMinY)

                    if corridorRect.contains(cursorLoc) {
                        dist = 0.0
                    } else {
                        let dxSub = max(0, max(subFrame.minX - cursorLoc.x, cursorLoc.x - subFrame.maxX))
                        let dySub = max(0, max(subFrame.minY - cursorLoc.y, cursorLoc.y - subFrame.maxY))
                        dist = min(distMain, hypot(dxSub, dySub))
                    }
                } else {
                    dist = distMain
                }

                if dist > dismissalLimit {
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
            if isLocal,
               modeStore.mode == .actions,
               let step = PopupPageSwipeRecognizer.swipeStep(deltaX: event.deltaX, deltaY: event.deltaY),
               let surface = pagedBarSurface(for: event, at: pointerLocationProvider(), isLocal: true) {
                accumulatedScrollDelta = 0
                modeStore.requestPageStep(step, on: surface)
                return true
            }
            if !cardIsModal {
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
        if let popupContentView = contentView as? PopupPanel.ContentView {
            return popupContentView.isInsideClickableRegion(point: contentPoint)
        }
        return contentView.bounds.contains(contentPoint)
    }

    func updatePopupHover(at screenLocation: CGPoint, toggleClickThrough: Bool = true) {
        guard let panel, panel.isVisible, let contentView = panel.contentView else {
            PopupHoverState.shared.boundsWidth = nil
            PopupHoverState.shared.location = nil
            return
        }
        PopupHoverState.shared.boundsWidth = contentView.bounds.width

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
            SubBarHoverState.shared.boundsWidth = nil
            SubBarHoverState.shared.location = nil
            return
        }

        let subPanel = subBarController.panel
        guard subPanel.isVisible, let contentView = subPanel.contentView else {
            SubBarHoverState.shared.boundsWidth = nil
            SubBarHoverState.shared.location = nil
            return
        }
        SubBarHoverState.shared.boundsWidth = contentView.bounds.width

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

    private func freezePointerHoverForKeyboardNavigation() {
        keyboardPointerFreezeOrigin = NSEvent.mouseLocation
        PopupHoverState.shared.location = nil
        SubBarHoverState.shared.location = nil
    }

    private func shouldIgnoreStationaryPointerDuringKeyboardNav(_ cursorLoc: CGPoint) -> Bool {
        guard modeStore.keyboardNavigation.isActive, let origin = keyboardPointerFreezeOrigin else {
            return false
        }
        if hypot(cursorLoc.x - origin.x, cursorLoc.y - origin.y) < 2.0 {
            return true
        }
        keyboardPointerFreezeOrigin = nil
        return false
    }

    private func handleCancelSubBarDwell() {
        clearPendingGroupAim()
        if let targetID = hoveredBarTargetID, let currentIndex = hoveredBarSlotIndex,
           subBarController.isImmediateNeighbor(actionIndex: currentIndex) {
            // Pointer is over an immediate neighbor: cancel dwell without starting grace. A normal
            // neighbor (including non-action bar controls like the search button) gets the same
            // 200 ms aim window as an adjacent group, but expires to dismissal.
            subBarController.cancelDwell(startGrace: false)
            subBarController.cancelGrace()
            if hoveredAction?.opensSubActions != true {
                beginNeighborDismissAim(for: targetID)
            }
            return
        }
        subBarController.cancelDwell()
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

    // MARK: - Sub-Bar Presentation

    private func convertHoverFrameToScreen(_ hoverFrame: CGRect) -> NSRect {
        guard let panel, let contentView = panel.contentView else { return .zero }
        let viewRect = NSRect(x: hoverFrame.minX, y: hoverFrame.minY, width: hoverFrame.width, height: hoverFrame.height)
        let windowRect = contentView.convert(viewRect, to: nil)
        return panel.convertToScreen(windowRect)
    }

    // MARK: - Tooltip Presentation

    /// Presents a bar button's hover tooltip in the screen-space window, avoiding the expanded sub-bar so it flips above or below the bar.
    private func presentTooltip(text: String, localFrame: CGRect, effectiveTheme: String, isDark: Bool) {
        guard let panel, panel.isVisible else { return }
        let targetScreenFrame = convertHoverFrameToScreen(localFrame)
        guard !targetScreenFrame.isEmpty else { return }
        var avoidanceRects: [CGRect] = []
        if toastController.isShowing, toastController.currentPlacement != .overlay {
            avoidanceRects.append(toastController.panelFrame)
        }
        if subBarController.isShowing {
            avoidanceRects.append(subBarController.panelFrame)
        }
        tooltipController.show(
            text: text,
            targetScreenFrame: targetScreenFrame,
            avoidanceRects: avoidanceRects,
            effectiveTheme: effectiveTheme,
            isDark: isDark,
            maxWidth: panel.frame.width - 32
        )
    }

    private func handleSubBarToggle(for action: any Action, index: Int, frame: CGRect) {
        if subBarController.isShowing, subBarController.activeState?.groupID == action.id {
            subBarController.hide()
            modeStore.isSubBarActive = false
            modeStore.activeSubGroupID = nil
            return
        }
        // Click and hover feel the same: both open transiently with immediate-neighbor tolerance
        showSubBar(for: action, index: index, frame: frame, isPinned: false)
    }

    private func handleSubBarDwell(for action: any Action, index: Int, frame: CGRect) {
        // An adjacent group must not replace the open row while the pointer is only
        // crossing it on the way in (#194). The triangle decides; other groups still switch now.
        if subBarController.isShowing,
           subBarController.activeState?.groupID != action.id,
           subBarController.isImmediateNeighbor(actionIndex: index) {
            beginAdjacentGroupAim(for: action, index: index, frame: frame)
            return
        }
        clearPendingGroupAim()
        subBarController.startDwell { [weak self] in
            guard let self else { return }
            self.showSubBar(for: action, index: index, frame: frame, isPinned: false)
        }
    }

    private func beginAdjacentGroupAim(for action: any Action, index: Int, frame: CGRect) {
        clearPendingGroupAim()
        pendingGroupAim = PendingGroupAim(groupID: action.id) { [weak self] in
            self?.showSubBar(for: action, index: index, frame: frame, isPinned: false)
        }
        let location = NSEvent.mouseLocation
        let now = ProcessInfo.processInfo.systemUptime
        let segment = aimSegment(for: location)
        notePointer(at: location, now: now)
        lastPointerMoveTime = now
        evaluateGroupAim(segment: segment, at: location, now: now)
    }

    private func beginNeighborDismissAimIfNeeded(for targetID: String) {
        guard pendingGroupAim?.groupID != targetID else { return }
        beginNeighborDismissAim(for: targetID)
    }

    /// A non-group neighbor shares the adjacent-group aim window; its commit is dismissal instead
    /// of switching to another row.
    private func beginNeighborDismissAim(for targetID: String) {
        clearPendingGroupAim()
        pendingGroupAim = PendingGroupAim(groupID: targetID) { [weak self] in
            self?.subBarController.hide()
        }
        let location = NSEvent.mouseLocation
        let now = ProcessInfo.processInfo.systemUptime
        let segment = aimSegment(for: location)
        notePointer(at: location, now: now)
        lastPointerMoveTime = now
        evaluateGroupAim(segment: segment, at: location, now: now)
    }

    private func trackPointerForGroupAim(at location: CGPoint) {
        let now = ProcessInfo.processInfo.systemUptime
        let segment = aimSegment(for: location)
        notePointer(at: location, now: now)
        guard pendingGroupAim != nil else { return }
        evaluateGroupAim(segment: segment, at: location, now: now)
    }

    private func evaluateGroupAim(segment: AimSegment, at location: CGPoint, now: TimeInterval) {
        guard let pending = pendingGroupAim, subBarController.isShowing, !subBarController.isPinned else {
            clearPendingGroupAim()
            return
        }
        guard hoveredBarTargetID == pending.groupID else {
            clearPendingGroupAim()
            return
        }
        // The panel's shadow ring overlaps the main bar, so the triangle uses the visible row.
        let rect = subBarController.panelFrame.insetBy(
            dx: PopupMetrics.popupShadowInset,
            dy: PopupMetrics.popupShadowInset
        )
        let rested = segment.isNewMovement ? 0 : pointerRestDuration(at: location, now: now)
        let decision = SubBarAim.decision(
            previous: segment.previous,
            current: segment.current,
            subBarRect: rect,
            rested: rested
        )
        switch decision {
        case .switchToHovered:
            // Leaving the triangle lets the existing 200 ms countdown run without resetting on further away-movement.
            subBarController.cancelGrace()
            if groupAimRestTask == nil {
                armGroupAimRest(for: pending.groupID)
            }
        case .keepMovingToward:
            subBarController.cancelGrace()
            if segment.isNewMovement || groupAimRestTask == nil {
                armGroupAimRest(for: pending.groupID)
            }
        case .keepResting:
            subBarController.cancelGrace()
            if groupAimRestTask == nil {
                armGroupAimRest(for: pending.groupID)
            }
        }
    }

    private func aimSegment(for location: CGPoint) -> AimSegment {
        guard let latest = latestPointerLocation else {
            return AimSegment(previous: nil, current: location, isNewMovement: false)
        }
        if hypot(location.x - latest.x, location.y - latest.y) < SubBarAim.movementEpsilon {
            return AimSegment(previous: previousPointerLocation, current: latest, isNewMovement: false)
        }
        return AimSegment(previous: latest, current: location, isNewMovement: true)
    }

    private func notePointer(at location: CGPoint, now: TimeInterval) {
        guard let latest = latestPointerLocation else {
            latestPointerLocation = location
            lastPointerMoveTime = now
            return
        }
        guard hypot(location.x - latest.x, location.y - latest.y) >= SubBarAim.movementEpsilon else { return }
        previousPointerLocation = latest
        latestPointerLocation = location
        lastPointerMoveTime = now
    }

    private func pointerRestDuration(at location: CGPoint, now: TimeInterval) -> TimeInterval {
        guard let latest = latestPointerLocation,
              hypot(location.x - latest.x, location.y - latest.y) < SubBarAim.movementEpsilon,
              let lastPointerMoveTime else { return 0 }
        return max(0, now - lastPointerMoveTime)
    }

    private func armGroupAimRest(for groupID: String) {
        groupAimRestTask?.cancel()
        let nanos = UInt64((SubBarAim.switchDwell * 1_000_000_000).rounded())
        groupAimRestTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            self.groupAimRestTask = nil
            guard let pending = self.pendingGroupAim, pending.groupID == groupID,
                  self.hoveredBarTargetID == groupID,
                  self.subBarController.isShowing,
                  self.subBarController.activeState?.groupID != groupID else { return }
            // No further mouse event arrives while the pointer is still, so the timer is the rest half of SubBarAim.
            self.commitPendingGroupAim()
        }
    }

    private func commitPendingGroupAim() {
        let pending = pendingGroupAim
        clearPendingGroupAim()
        pending?.commit()
    }

    private func clearPendingGroupAim() {
        pendingGroupAim = nil
        groupAimRestTask?.cancel()
        groupAimRestTask = nil
    }

    private func showSubBar(for action: any Action, index: Int, frame: CGRect, isPinned: Bool) {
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

        let buttonScreenFrame = convertHoverFrameToScreen(frame)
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
                guard let self, let context = self.currentActionContext,
                      self.canPerformAction(action, in: context) else { return false }
                self.pendingDelivery = action.delivery
                self.pendingActionTitle = action.title
                self.pendingActionIcon = action.displayIcon(using: ActionCustomizationManager.shared)
                self.pendingActionID = action.id
                self.pendingActionRecommendedResult = action.chrome.recommendedResult
                self.pendingActionOutputKind = action.chrome.outputKind
                self.pendingActionPresentation = action.chrome.presentation
                self.inFlightDeliveryContext = self.deliverySnapshot(for: action, clickIntent: clickIntent)
                self.captureToastFocusXIfPointerTriggered()
                return true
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
                for try await chunk in provider.processStream(prompt: prompt, text: selectionText) {
                    guard !Task.isCancelled, session == self.aiSessionID else {
                        self.toastController.hide()
                        return
                    }
                    accumulated += chunk
                    if let generated = AIRequestSupport.extractTitleText(accumulated), !generated.isEmpty {
                        onGeneratedTitle?(generated)
                    }
                }
                guard !Task.isCancelled, session == self.aiSessionID else {
                    self.toastController.hide()
                    return
                }
                if let generated = AIRequestSupport.extractTitleText(accumulated), !generated.isEmpty {
                    onGeneratedTitle?(generated)
                }
                let answer = AIRequestSupport.extractResultText(accumulated)
                guard !answer.isEmpty else { throw AIError.invalidResponse }
                let stillInSourceApp = sourceBundleID == nil || self.frontmostBundleIDProvider() == sourceBundleID
                let pastes = targetCanPaste != false && stillInSourceApp
                self.handleActionResult(pastes ? .paste(answer) : .copy(answer), delivery: nil, suppressDeliveryToast: true)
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

    /// The card a follow-up refines, kept so cancel or failure can restore it. Non-nil only while in flight.
    private var refiningPrevious: ResultCardPayload?

    /// Session history handed to follow-ups as labelled context.
    private(set) var cardConversation: AIConversation? {
        didSet { if cardConversation == nil { redoSteps = [] } }
    }

    /// Results undone with the version switcher, newest last; a new follow-up discards them.
    private var redoSteps: [AIConversation.Step] = []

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
        cardConversation = conversation
        guard let shown = conversation.steps.last?.result else { return }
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
                    self.cardConversation = conversation.appending(instruction: prompt, result: finalResponse)
                    self.showResultCard(text: finalResponse, isError: false, title: activeTitle, isStreaming: false, session: session, originalText: previous.original, overrideOriginal: true)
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
    private func focusResultCard() {
        guard let panel, panel.isVisible, modeStore.mode == .content else { return }
        if let field = Self.findEditableTextField(in: panel.contentView) {
            panel.makeFirstResponder(field)
            return
        }
        guard let catcher = Self.findResultCardKeyCatcher(in: panel.contentView) else { return }
        guard panel.firstResponder !== catcher else { return }
        // Never steal focus from an editable field or a preview that owns its own keyboard input.
        if panel.firstResponder is NSTextView || panel.firstResponder is NSTextField { return }
        panel.makeFirstResponder(catcher)
    }

    /// The first editable text field in a view tree (the result card's follow-up field), or nil.
    static func findEditableTextField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable { return field }
        for subview in view.subviews {
            if let found = findEditableTextField(in: subview) { return found }
        }
        return nil
    }

    private static func findResultCardKeyCatcher(in view: NSView?) -> ResultCardKeyCatcher.CatcherView? {
        guard let view else { return nil }
        if let catcher = view as? ResultCardKeyCatcher.CatcherView { return catcher }
        for subview in view.subviews {
            if let found = findResultCardKeyCatcher(in: subview) { return found }
        }
        return nil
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

            do {
                let provider = AIServiceManager.shared.provider(forPresetID: self.activeAIPresetID)

                var accumulated = ""

                for try await chunk in provider.processStream(prompt: prompt, text: selectionText) {
                    guard !Task.isCancelled, session == self.aiSessionID else {
                        self.toastController.hide()
                        return
                    }
                    accumulated += chunk
                    if let newTitle = AIRequestSupport.extractTitleText(accumulated), !newTitle.isEmpty {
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
                if let newTitle = AIRequestSupport.extractTitleText(accumulated), !newTitle.isEmpty {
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
                        self.cardConversation = AIConversation(original: selectionText, steps: [.init(instruction: prompt, result: finalResponse)])
                    } else {
                        self.cardConversation = AIConversation(original: finalResponse, steps: [.init(instruction: prompt, result: finalResponse)])
                    }
                    self.showResultCard(text: finalResponse, isError: false, title: activeTitle, isStreaming: false, session: session, originalText: originalForCard, overrideOriginal: overrideOriginal)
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
    
    /// Settable in `init` so the effect-delivery tests can inject a recording handler.
    var resultHandler: ActionResultHandler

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

    /// Snapshots delivery inputs synchronously, before any dismissal or await.
    func deliverySnapshot(for action: (any Action)? = nil, clickIntent: ActionResultDelivery.ClickIntent? = nil) -> DeliveryContext {
        let intent = clickIntent ?? pendingClickIntent
        let actionDelivery = action?.delivery ?? pendingDelivery
        let title = action?.title ?? pendingActionTitle
        let icon = action?.displayIcon(using: ActionCustomizationManager.shared) ?? pendingActionIcon
        let actionID = action?.id ?? pendingActionID
        let targetApp = previousFrontmostApp ?? (frontmostApplicationProvider()?.bundleIdentifier != Bundle.main.bundleIdentifier ? frontmostApplicationProvider() : previousFrontmostApp)
        let override = actionID.flatMap { ActionCustomizationManager.shared.override(for: $0)?.deliveryPreference }
        let rec = action?.chrome.recommendedResult ?? pendingActionRecommendedResult
        let outKind = action?.chrome.outputKind ?? pendingActionOutputKind
        let presentation = action?.chrome.presentation ?? pendingActionPresentation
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

    /// Whether the target app is still frontmost; async paste must not post into a new foreground window.
    private func isTargetApplicationActive(_ targetApp: NSRunningApplication?) -> Bool {
        guard let targetApp else { return true }
        guard let frontmost = frontmostApplicationProvider() else { return true }
        if frontmost.bundleIdentifier == Bundle.main.bundleIdentifier {
            return true
        }
        return frontmost.processIdentifier == targetApp.processIdentifier
    }

    /// Declared paste-target requirements also apply to the async paste probe.
    private func requiredPasteTargetIsActive(_ delivery: DeliveryContext?) -> Bool {
        guard let delivery, delivery.requirements?.requiresPasteTarget == true else { return true }
        return isTargetApplicationActive(delivery.application)
    }

    /// Routes a performed result into the tree-walk. The delivery snapshot is taken before `hide()` clears the live context, and
    /// is single-use: a later paste must never reuse a prior action's declaration.
    func deliverResult(_ result: ActionResult, delivery: DeliveryContext? = nil) {
        let resolvedDelivery = delivery ?? inFlightDeliveryContext ?? deliverySnapshot()
        let completedActionID = pendingActionID
        inFlightDeliveryContext = nil
        pendingDelivery = nil
        pendingActionTitle = nil
        pendingActionIcon = nil
        pendingActionID = nil
        pendingActionRecommendedResult = nil
        pendingActionOutputKind = nil
        pendingActionPresentation = nil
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
    private func handleEffect(_ result: ActionResult, delivery: DeliveryContext?, suppressDeliveryToast: Bool = false, completionActionID: String? = nil, isFinalStep: Bool = true) -> Task<Void, Never> {
        let effect = result
        return Task { @MainActor in
            do {
                let resolved = await resolveDelivery(effect, delivery: delivery, suppressDeliveryToast: suppressDeliveryToast)
                guard requiredPasteTargetIsActive(delivery) else { return }
                if let content = resolved.result.textContent {
                    // Preview: show the text in the card and deliver nothing; the popup stays open. Probe paste if it was skipped,
                    // so the card gates Paste on a real answer (unknown normalizes to cannot-paste).
                    if modeStore.canPaste == nil {
                        modeStore.canPaste = await pasteProbe.canPaste(in: delivery?.application, policy: delivery?.policy ?? .default) ?? false
                    }
                    showResultCard(text: content.text, isError: false, title: delivery?.actionTitle ?? "Action", icon: delivery?.actionIcon, session: aiSessionID, canFollowUp: false, presentation: content.presentation ?? delivery?.presentation)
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
                    ActionSoundPolicy.play(owner: completionActionID, isFinalStep: isFinalStep)
                    return
                }
                // A detached-surface result suspends scroll dismissal for the rest of the session.
                isScrollDismissalSuspended = resolved.result.suspendsScrollDismissal
                try await resultHandler.handle(resolved.result, in: panel?.contentView, targetApp: delivery?.application,
                                               isSelectionCurrent: { [self] selection in
                    selectionIsCurrent(selection) == true
                })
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

    /// Decides a text result's delivery and companion toast from the snapshot. A nil `delivery` passes through with no toast.
    /// Text insertion uses the captured editability; the paste probe runs only for payloads that
    /// need a paste destination, since only those consult the app's Paste command.
    internal var selectionIsCurrent: @MainActor (SelectionContext) -> Bool = { _ in true }
    internal private(set) var lastDeliveryStatus: SelectionTriggerStatus?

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
        let isTargetActive = isTargetApplicationActive(delivery.application)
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
        let stillActive = isTargetApplicationActive(delivery.application)
            && (delivery.selection.map(selectionIsCurrent) ?? true)
        capabilities.targetIsLive = stillActive ? .available : .unavailable
        if !isTargetActive || !stillActive {
            lastDeliveryStatus = .targetChanged
            Log.selection.debug("delivery outcome: targetChanged")
        } else {
            lastDeliveryStatus = nil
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
    private func canPerformAction(_ action: any Action, in context: ActionContext) -> Bool {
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
            match: match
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
            match: match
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
                guard requiredPasteTargetIsActive(effectiveDelivery) else {
                    toastController.hide()
                    return
                }
                if let content = resolved.result.textContent {
                    // Preview on a loading action: hide the spinner and re-show the popup as a card at the original selection, re-probing paste.
                    toastController.hide()
                    if let selection = effectiveDelivery.selection {
                        let canPaste = await pasteProbe.canPaste(in: effectiveDelivery.application, policy: effectiveDelivery.policy) ?? false
                        guard requiredPasteTargetIsActive(effectiveDelivery) else {
                            toastController.hide()
                            return
                        }
                        show(for: selection, pasteAvailable: canPaste)
                        showResultCard(text: content.text, isError: false, title: effectiveDelivery.actionTitle ?? "Action", icon: effectiveDelivery.actionIcon, session: aiSessionID, canFollowUp: false, presentation: content.presentation ?? effectiveDelivery.presentation)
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
                try await resultHandler.handle(resolved.result, in: panel?.contentView)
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

    private func captureToastFocusXIfPointerTriggered() {
        guard !modeStore.keyboardNavigation.isActive else {
            lastToastFocusX = nil
            return
        }
        let pointer = pointerLocationProvider()
        let inMain = panel?.isVisible == true && panel?.frame.contains(pointer) == true
        let inSubBar = subBarController.isShowing && subBarController.panelFrame.contains(pointer)
        lastToastFocusX = (inMain || inSubBar) ? pointer.x : nil
    }

    private var openWindowToastAnchor: (frame: NSRect, placement: ToastPlacement, avoidance: [CGRect], preferredX: CGFloat?)? {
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
    private func presentToast(_ feedback: StatusFeedback) {
        showToast(feedback)
    }

    /// Config-open: posts the configuration notification so Preferences presents the action's editor.
    private func presentConfiguration(for request: ConfigurationRequest) {
        NotificationCenter.default.post(
            name: .openClipOpenActionConfiguration,
            object: nil,
            userInfo: ["request": request]
        )
    }

    // MARK: - Bar Keyboard Navigation

    /// Gives the Action Bar key focus on the first navigable action (typically from a double-tap).
    @discardableResult
    public func enterBarKeyboardNavigation() -> Bool {
        guard isVisible, modeStore.mode == .actions else { return false }
        let layout = ensureMainBarNavigationLayout()
        guard !layout.isEmpty else { return false }

        freezePointerHoverForKeyboardNavigation()
        clearPendingGroupAim()
        subBarController.cancelDwell(startGrace: false)
        subBarController.cancelGrace()

        guard modeStore.keyboardNavigation.focusFirst(in: layout, currentPage: lastVisibleMainBarPage) else {
            return false
        }
        enterKeyMode()
        syncKeyboardPresentation()
        return true
    }

    func updateBarNavigationContext(
        layout: PopupBarNavigationLayout,
        frames: [PopupHoverTarget: CGRect],
        visiblePage: Int
    ) {
        lastVisibleMainBarPage = visiblePage
        let modeChanged = modeStore.mainBarNavigationLayout.inCompletionMode != layout.inCompletionMode
        modeStore.mainBarNavigationLayout = layout
        barHoverFrames = frames
        guard modeStore.keyboardNavigation.isActive, modeStore.mode == .actions else { return }
        if modeStore.keyboardNavigation.zone == .mainBar && (modeChanged || visiblePage != modeStore.keyboardNavigation.mainBarPage) {
            modeStore.keyboardNavigation.selectMainBarPage(visiblePage, in: layout)
            syncKeyboardPresentation()
            return
        }
        syncKeyboardSubBarIfNeeded()
    }

    private func syncKeyboardSelectionFromPointer(target: PopupHoverTarget, currentPage: Int) {
        guard modeStore.keyboardNavigation.isActive, modeStore.mode == .actions else { return }
        let layout = modeStore.mainBarNavigationLayout
        guard let index = layout.linearIndex(for: target, currentPage: currentPage) else { return }
        if modeStore.keyboardNavigation.zone == .mainBar && modeStore.keyboardNavigation.mainBarLinearIndex == index {
            return
        }
        modeStore.keyboardNavigation.zone = .mainBar
        modeStore.keyboardNavigation.suppressAutoSubBarForGroupID = nil
        modeStore.keyboardNavigation.subBarLinearIndex = 0
        modeStore.keyboardNavigation.subBarPage = 0
        modeStore.keyboardNavigation.subBarTarget = nil
        modeStore.keyboardNavigation.focusedSubActionID = nil
        modeStore.keyboardNavigation.mainBarLinearIndex = index
        let resolved = layout.resolvedTarget(at: index, currentPage: currentPage)
        modeStore.keyboardNavigation.mainBarTarget = resolved.target
        modeStore.keyboardNavigation.mainBarPage = resolved.effectivePage
        modeStore.keyboardNavigation.focusedMainSlotIndex = resolved.barSlotIndex
        modeStore.keyboardNavigation.focusedMainActionID = layout.inCompletionMode ? nil : layout.slots[index].actionID
    }

    private func syncKeyboardSubSelectionFromPointer(target: PopupHoverTarget, page: Int) {
        guard modeStore.keyboardNavigation.isActive, modeStore.mode == .actions else { return }
        guard case .subAction(let localIndex) = target else { return }
        let subLayout = modeStore.subBarNavigationLayout
        guard let linear = subLayout.slots.firstIndex(where: { $0.page == page && $0.localIndex == localIndex }) else { return }
        if modeStore.keyboardNavigation.zone == .subBar && modeStore.keyboardNavigation.subBarLinearIndex == linear {
            return
        }
        modeStore.keyboardNavigation.zone = .subBar
        modeStore.keyboardNavigation.subBarLinearIndex = linear
        modeStore.keyboardNavigation.subBarPage = page
        modeStore.keyboardNavigation.subBarTarget = target
        modeStore.keyboardNavigation.focusedSubActionID = subLayout.slots[linear].actionID
    }

    func syncKeyboardSubPageFromCursor(_ page: Int) {
        guard modeStore.keyboardNavigation.isActive, modeStore.mode == .actions else { return }
        let subLayout = modeStore.subBarNavigationLayout
        guard modeStore.keyboardNavigation.zone != .subBar || modeStore.keyboardNavigation.subBarPage != page else {
            return
        }
        modeStore.keyboardNavigation.selectSubBarPage(page, in: subLayout)
    }

    private func ensureMainBarNavigationLayout() -> PopupBarNavigationLayout {
        if !modeStore.mainBarNavigationLayout.isEmpty {
            return modeStore.mainBarNavigationLayout
        }
        guard let context = currentActionContext else { return PopupBarNavigationLayout() }
        let catalog = currentActions ?? ActionCoordinator.shared.resolveActions(for: context)
        currentActions = catalog
        let resolver = SubActionResolver()
        let subActionIDs = Set(catalog.flatMap { resolver.subActions(of: $0, in: catalog).map(\.id) })
        let displayActions = catalog.filter { action in
            guard !ActionIdentity.isCompletionPseudoAction(action) else { return false }
            if action.opensSubActions {
                return !resolver.subActions(of: action, in: catalog).isEmpty
            }
            return !subActionIDs.contains(action.id)
        }
        let contextualEnabled = settingsStore.get(SettingKey.contextualActionsEnabled)
        let disabledContextualIDs = Set(settingsStore.get(SettingKey.disabledContextualActionIDs))
        let contextual = contextualEnabled
            ? displayActions.filter { !disabledContextualIDs.contains($0.id) && $0.isContextual }
            : []
        let standard = contextual.isEmpty
            ? displayActions
            : displayActions.filter { disabledContextualIDs.contains($0.id) || !$0.isContextual }

        let scale = PopupMetrics.scaleMultiplier(for: settingsStore.get(SettingKey.popupScale))
        let screenWidth = (panel?.screen ?? NSScreen.main)?.visibleFrame.width ?? 1440.0
        let maxBudget = PopupMetrics.maxBarWidth(for: screenWidth)
        let showSearch = settingsStore.get(SettingKey.showSearchAllActions)
        let pageSize = max(2, min(24, settingsStore.get(SettingKey.popupPageSize)))
        let pages = PopupPageLayout.computePages(
            actions: standard,
            inlineResults: modeStore.inlineResults,
            leadingWidth: 0,
            trailingWidth: showSearch ? PopupMetrics.actionButtonWidth * scale : 0,
            maxBudget: maxBudget,
            maxItemsPerPage: pageSize,
            scale: scale,
            presenter: ActionCustomizationManager.shared
        )
        let contextualPosition = ContextualPillPosition(rawValue: settingsStore.get(SettingKey.contextualPillPosition)) ?? .auto
        let alignment = PopupBarAlignment(rawValue: settingsStore.get(SettingKey.popupAlignment)) ?? .left
        let built = PopupBarNavigationLayout.build(
            contextualActions: contextual,
            standardPages: pages,
            contextualIslandTrailing: contextualPosition.isTrailing(for: alignment),
            showsInlineCompletionChevron: false,
            showSearchAllActions: showSearch
        )
        modeStore.mainBarNavigationLayout = built
        return built
    }

    private func updateCommandHints(show: Bool) {
        guard show else {
            commandHintsDelayTask?.cancel()
            commandHintsDelayTask = nil
            setCommandHintsActive(false)
            return
        }
        guard !modeStore.keyboardNavigation.isCommandHintsActive, commandHintsDelayTask == nil else { return }
        let delay = commandHintsDelayNanoseconds
        guard delay > 0 else {
            setCommandHintsActive(true)
            return
        }
        commandHintsDelayTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: delay) }
            catch { return }
            guard !Task.isCancelled, let self else { return }
            self.commandHintsDelayTask = nil
            guard self.modeStore.mode == .actions, self.modeStore.keyboardNavigation.isActive else { return }
            self.setCommandHintsActive(true)
        }
    }

    private func setCommandHintsActive(_ active: Bool) {
        if modeStore.keyboardNavigation.isCommandHintsActive != active {
            modeStore.keyboardNavigation.isCommandHintsActive = active
        }
        if modeStore.mode == .actions {
            PaletteRowShortcuts.setActive(active)
        }
    }

    private func handleKeyboardNavigationKeyDown(_ event: NSEvent) -> Bool {
        if modeStore.keyboardNavigation.isCommandHintsActive,
           let digit = PopupKeyboardDigitResolver.digit(for: event) {
            return activateKeyboardDigit(digit, isSecondaryClick: event.modifierFlags.contains(.shift))
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) || flags.contains(.control) || flags.contains(.option) {
            return false
        }

        switch event.keyCode {
        case 53: // Escape
            if modeStore.keyboardNavigation.zone == .subBar {
                modeStore.keyboardNavigation.exitSubBar(suppressAutoOpen: true)
                subBarController.hide()
                modeStore.isSubBarActive = false
                modeStore.activeSubGroupID = nil
                syncKeyboardPresentation()
                return true
            }
            if modeStore.mainBarNavigationLayout.inCompletionMode {
                modeStore.requestCompletionToggle(show: false)
                return true
            }
            hide(reason: "escape")
            return true
        case 123: // Left Arrow
            stepKeyboardFocus(delta: -1)
            return true
        case 124: // Right Arrow
            stepKeyboardFocus(delta: 1)
            return true
        case 48: // Tab / Shift+Tab
            stepKeyboardFocus(delta: flags.contains(.shift) ? -1 : 1)
            return true
        case 125, 126: // Down Arrow / Up Arrow
            handleKeyboardVerticalNavigation(keyCode: event.keyCode)
            return true
        case 36, 76: // Return / Keypad Enter
            activateFocusedKeyboardItem(isSecondaryClick: flags.contains(.shift))
            return true
        default:
            return false
        }
    }

    private func activateKeyboardDigit(_ digit: Int, isSecondaryClick: Bool) -> Bool {
        freezePointerHoverForKeyboardNavigation()
        clearPendingGroupAim()
        subBarController.cancelDwell(startGrace: false)

        if modeStore.keyboardNavigation.zone == .subBar {
            guard let subIndex = modeStore.subBarNavigationLayout.slotIndex(
                forVisibleDigit: digit,
                page: modeStore.keyboardNavigation.subBarPage
            ) else {
                return true
            }
            activateSubBarSlot(at: subIndex, isSecondaryClick: isSecondaryClick)
            return true
        }

        let layout = ensureMainBarNavigationLayout()
        guard let mainIndex = layout.linearIndex(
            forVisibleDigit: digit,
            currentPage: modeStore.keyboardNavigation.mainBarPage
        ) else {
            return true
        }
        guard modeStore.keyboardNavigation.selectMainBar(linearIndex: mainIndex, in: layout) else { return true }
        syncKeyboardPresentation()
        activateMainBarSlot(at: mainIndex, in: layout, isSecondaryClick: isSecondaryClick)
        return true
    }

    private func stepKeyboardFocus(delta: Int) {
        let layout = ensureMainBarNavigationLayout()
        freezePointerHoverForKeyboardNavigation()
        clearPendingGroupAim()
        subBarController.cancelDwell(startGrace: false)

        if modeStore.keyboardNavigation.zone == .subBar {
            let subLayout = modeStore.subBarNavigationLayout
            if modeStore.keyboardNavigation.stepSubBar(delta: delta, in: subLayout) {
                return
            }
            modeStore.keyboardNavigation.exitSubBar(suppressAutoOpen: false)
        }

        guard modeStore.keyboardNavigation.stepMainBar(delta: delta, in: layout) else { return }
        syncKeyboardPresentation()
    }

    private func handleKeyboardVerticalNavigation(keyCode: UInt16) {
        freezePointerHoverForKeyboardNavigation()

        if modeStore.keyboardNavigation.zone == .subBar {
            let returnsToMainBar = modeStore.subBarAbove ? (keyCode == 125) : (keyCode == 126)
            if returnsToMainBar {
                modeStore.keyboardNavigation.exitSubBar(suppressAutoOpen: false)
                syncKeyboardPresentation()
            }
            return
        }

        let layout = ensureMainBarNavigationLayout()
        if layout.inCompletionMode {
            // Up Arrow matches the completion bar's chevron.up ("Back to actions") control.
            if keyCode == 126 {
                modeStore.requestCompletionToggle(show: false)
            }
            return
        }

        // In main bar: pressing either Up or Down on a group opens (if closed) and enters its sub-bar.
        if enterFocusedGroupSubBar() { return }

        // On a non-group row, Down Arrow matches the inline completion chevron.down control.
        if keyCode == 125 && layout.showsInlineCompletionChevron {
            modeStore.requestCompletionToggle(show: true)
        }
    }

    @discardableResult
    private func enterFocusedGroupSubBar() -> Bool {
        let layout = ensureMainBarNavigationLayout()
        guard !layout.inCompletionMode else { return false }
        let index = modeStore.keyboardNavigation.mainBarLinearIndex
        guard layout.slots.indices.contains(index) else { return false }
        let slot = layout.slots[index]
        guard slot.isGroup else { return false }

        modeStore.keyboardNavigation.suppressAutoSubBarForGroupID = nil
        syncKeyboardSubBarIfNeeded(forceOpen: true)
        guard !modeStore.subBarNavigationLayout.isEmpty else { return false }
        guard modeStore.keyboardNavigation.enterSubBar(in: modeStore.subBarNavigationLayout) else { return false }
        hoveredAction = slot.action
        hoveredBarTargetID = slot.actionID
        hoveredBarSlotIndex = modeStore.keyboardNavigation.focusedMainSlotIndex
        return true
    }

    private func activateFocusedKeyboardItem(isSecondaryClick: Bool) {
        if modeStore.keyboardNavigation.zone == .subBar {
            activateSubBarSlot(at: modeStore.keyboardNavigation.subBarLinearIndex, isSecondaryClick: isSecondaryClick)
            return
        }
        let layout = ensureMainBarNavigationLayout()
        activateMainBarSlot(at: modeStore.keyboardNavigation.mainBarLinearIndex, in: layout, isSecondaryClick: isSecondaryClick)
    }

    private func activateSubBarSlot(at subIndex: Int, isSecondaryClick: Bool) {
        let subLayout = modeStore.subBarNavigationLayout
        guard subLayout.slots.indices.contains(subIndex), let context = currentActionContext else { return }
        let action = subLayout.slots[subIndex].action
        guard canPerformAction(action, in: context) else { return }
        subBarController.hide()
        modeStore.isSubBarActive = false
        modeStore.activeSubGroupID = nil
        executeKeyboardLeafAction(action, context: context, isSecondaryClick: isSecondaryClick)
    }

    private func activateMainBarSlot(at mainIndex: Int, in layout: PopupBarNavigationLayout, isSecondaryClick: Bool) {
        if layout.inCompletionMode {
            guard layout.completions.indices.contains(mainIndex) else { return }
            let word = layout.completions[mainIndex]
            deliverResult(isSecondaryClick ? .copy(word) : .paste(word))
            return
        }

        guard layout.slots.indices.contains(mainIndex) else { return }
        let slot = layout.slots[mainIndex]
        if slot.isGroup {
            enterFocusedGroupSubBar()
            return
        }
        guard let context = currentActionContext else { return }
        executeKeyboardLeafAction(slot.action, context: context, isSecondaryClick: isSecondaryClick)
    }

    private func executeKeyboardLeafAction(_ action: any Action, context: ActionContext, isSecondaryClick: Bool) {
        guard canPerformAction(action, in: context) else { return }
        if ActionIdentity.isAIPreset(action) {
            recordActionPerformed(action.id)
            guard let preset = AIServiceManager.shared.preset(forActionID: action.id) else { return }
            runAIPreset(prompt: AIServiceManager.shared.promptForPreset(preset), title: preset.title, presetID: preset.id)
            return
        }
        runAction(action, with: context, isSecondaryClick: isSecondaryClick)
    }

    private func syncKeyboardPresentation() {
        let layout = modeStore.mainBarNavigationLayout
        if layout.inCompletionMode {
            if subBarController.isShowing || modeStore.isSubBarActive {
                subBarController.hide()
                modeStore.isSubBarActive = false
                modeStore.activeSubGroupID = nil
            }
            hoveredAction = nil
            hoveredBarTargetID = nil
            hoveredBarSlotIndex = nil
            return
        }

        let index = modeStore.keyboardNavigation.mainBarLinearIndex
        guard layout.slots.indices.contains(index) else { return }
        let slot = layout.slots[index]
        hoveredAction = slot.action
        hoveredBarTargetID = slot.actionID
        hoveredBarSlotIndex = modeStore.keyboardNavigation.focusedMainSlotIndex
        syncKeyboardSubBarIfNeeded()
    }

    private func syncKeyboardSubBarIfNeeded(forceOpen: Bool = false) {
        guard modeStore.keyboardNavigation.isActive, modeStore.mode == .actions else { return }
        let layout = modeStore.mainBarNavigationLayout
        guard !layout.inCompletionMode else {
            if subBarController.isShowing || modeStore.isSubBarActive {
                subBarController.hide()
                modeStore.isSubBarActive = false
                modeStore.activeSubGroupID = nil
            }
            return
        }

        let index = modeStore.keyboardNavigation.mainBarLinearIndex
        guard layout.slots.indices.contains(index) else { return }
        let slot = layout.slots[index]

        guard slot.isGroup else {
            if subBarController.isShowing || modeStore.isSubBarActive {
                subBarController.hide()
                modeStore.isSubBarActive = false
                modeStore.activeSubGroupID = nil
            }
            return
        }

        if !forceOpen && modeStore.keyboardNavigation.suppressAutoSubBarForGroupID == slot.actionID {
            return
        }

        let target = modeStore.keyboardNavigation.mainBarTarget ?? .action(slot.localIndex)
        let frame = barHoverFrames[target] ?? fallbackKeyboardSlotFrame(slotIndex: modeStore.keyboardNavigation.focusedMainSlotIndex ?? 0)
        let slotIndex = modeStore.keyboardNavigation.focusedMainSlotIndex ?? slot.localIndex

        if subBarController.isShowing && modeStore.activeSubGroupID == slot.actionID {
            // Re-anchor if SwiftUI delivered an updated post-pagination frame and the user hasn't moved inside yet.
            guard barHoverFrames[target] != nil else { return }
            let expectedScreenFrame = convertHoverFrameToScreen(frame)
            if subBarController.activeState?.parentButtonFrame != expectedScreenFrame {
                showSubBar(for: slot.action, index: slotIndex, frame: frame, isPinned: true)
            }
            return
        }

        showSubBar(for: slot.action, index: slotIndex, frame: frame, isPinned: true)
    }

    private func fallbackKeyboardSlotFrame(slotIndex: Int) -> CGRect {
        let scale = PopupMetrics.scaleMultiplier(for: settingsStore.get(SettingKey.popupScale))
        let width = PopupMetrics.actionButtonWidth * scale
        let height = PopupMetrics.barButtonHeight * scale
        let inset = PopupMetrics.popupShadowInset
        return CGRect(x: inset + CGFloat(slotIndex) * width, y: inset, width: width, height: height)
    }
}
