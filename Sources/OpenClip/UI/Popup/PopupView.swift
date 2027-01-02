// PopupView.swift
// OpenClip
//
// Main floating action bar popup: actions, transform menus, inline completions, the action-search
// palette, and the AI result card (ResultCardView replaces the bar in content mode).
import SwiftUI
import AppKit
import CoreGraphics
import Core

// MARK: - Popup View Configuration

@MainActor
public struct PopupViewConfiguration {
    public struct ActionCallbacks {
        public var onResult: @MainActor (ActionResult) -> Void
        public var onActionPerformed: (@MainActor (String) -> Void)?
        public var onWillPerformAction: (@MainActor (any Action, ActionResultDelivery.ClickIntent) -> Bool)?
        public var onRunLoadingAction: (@MainActor (any Action, ActionResultDelivery.ClickIntent) -> Void)?
        public var onRunAI: (@MainActor (String) -> Void)?
        public var onRunAIPrompt: (@MainActor (String, Bool, Bool) -> Void)?
        public var onSaveAIPrompt: (@MainActor (String, Bool) -> Void)?
        public var onClickIntent: @MainActor () -> ActionResultDelivery.ClickIntent

        public init(
            onResult: @escaping @MainActor (ActionResult) -> Void,
            onActionPerformed: (@MainActor (String) -> Void)? = nil,
            onWillPerformAction: (@MainActor (any Action, ActionResultDelivery.ClickIntent) -> Bool)? = nil,
            onRunLoadingAction: (@MainActor (any Action, ActionResultDelivery.ClickIntent) -> Void)? = nil,
            onRunAI: (@MainActor (String) -> Void)? = nil,
            onRunAIPrompt: (@MainActor (String, Bool, Bool) -> Void)? = nil,
            onSaveAIPrompt: (@MainActor (String, Bool) -> Void)? = nil,
            onClickIntent: @escaping @MainActor () -> ActionResultDelivery.ClickIntent = { .primary }
        ) {
            self.onResult = onResult
            self.onActionPerformed = onActionPerformed
            self.onWillPerformAction = onWillPerformAction
            self.onRunLoadingAction = onRunLoadingAction
            self.onRunAI = onRunAI
            self.onRunAIPrompt = onRunAIPrompt
            self.onSaveAIPrompt = onSaveAIPrompt
            self.onClickIntent = onClickIntent
        }
    }

    public struct ContentCallbacks {
        public var onContentSizeChange: (@MainActor (CGSize) -> Void)?
        public var onEnterSearch: @MainActor (CGRect?) -> Void
        public var onExitSearch: @MainActor () -> Void
        public var onEnteredScopedSearch: (@MainActor (any Action, CGRect?) -> Void)?
        public var onExitContent: @MainActor () -> Void
        public var onDismissContent: (@MainActor () -> Void)?
        public var onCardDrag: (@MainActor (ResultCardDragPhase) -> Void)?
        public var onResize: (@MainActor (PopupResizeEdge, ResultCardDragPhase) -> Void)?
        public var onPinCard: (@MainActor () -> Void)?
        public var onCardEffect: @MainActor (ActionResult) -> Void
        public var onAIStateChange: (@MainActor (Bool, Bool) -> Void)?
        public var onAIResult: (@MainActor (String, Bool, String, Bool) -> Void)?
        public var registerStreamingTask: @MainActor (Task<Void, Never>?) -> Void
        public var onFollowUp: (@MainActor (String) -> Void)?
        public var onCancelFollowUp: (@MainActor () -> Void)?
        public var onStepVersion: (@MainActor (Int) -> Void)?

        public init(
            onContentSizeChange: (@MainActor (CGSize) -> Void)? = nil,
            onEnterSearch: @escaping @MainActor (CGRect?) -> Void = { _ in },
            onExitSearch: @escaping @MainActor () -> Void = {},
            onEnteredScopedSearch: (@MainActor (any Action, CGRect?) -> Void)? = nil,
            onExitContent: @escaping @MainActor () -> Void = {},
            onDismissContent: (@MainActor () -> Void)? = nil,
            onCardDrag: (@MainActor (ResultCardDragPhase) -> Void)? = nil,
            onResize: (@MainActor (PopupResizeEdge, ResultCardDragPhase) -> Void)? = nil,
            onPinCard: (@MainActor () -> Void)? = nil,
            onCardEffect: @escaping @MainActor (ActionResult) -> Void = { _ in },
            onAIStateChange: (@MainActor (Bool, Bool) -> Void)? = nil,
            onAIResult: (@MainActor (String, Bool, String, Bool) -> Void)? = nil,
            registerStreamingTask: @escaping @MainActor (Task<Void, Never>?) -> Void = { _ in },
            onFollowUp: (@MainActor (String) -> Void)? = nil,
            onCancelFollowUp: (@MainActor () -> Void)? = nil,
            onStepVersion: (@MainActor (Int) -> Void)? = nil
        ) {
            self.onContentSizeChange = onContentSizeChange
            self.onEnterSearch = onEnterSearch
            self.onExitSearch = onExitSearch
            self.onEnteredScopedSearch = onEnteredScopedSearch
            self.onExitContent = onExitContent
            self.onDismissContent = onDismissContent
            self.onCardDrag = onCardDrag
            self.onResize = onResize
            self.onPinCard = onPinCard
            self.onCardEffect = onCardEffect
            self.onAIStateChange = onAIStateChange
            self.onAIResult = onAIResult
            self.registerStreamingTask = registerStreamingTask
            self.onFollowUp = onFollowUp
            self.onCancelFollowUp = onCancelFollowUp
            self.onStepVersion = onStepVersion
        }
    }

    public struct InteractionCallbacks {
        public var onSubBarActiveChanged: (@MainActor (Bool) -> Void)?
        public var onRequestSubBarToggle: (@MainActor (any Action, Int, CGRect) -> Void)?
        public var onRequestSubBarDwell: (@MainActor (any Action, Int, CGRect) -> Void)?
        public var onCancelSubBarDwell: (@MainActor () -> Void)?
        public var onHoveredActionChanged: (@MainActor ((any Action)?, String?, Int?) -> Void)?
        public var onBarNavigationContextChanged: (@MainActor (PopupBarNavigationLayout, [PopupHoverTarget: CGRect], Int) -> Void)?
        public var onPointerSelectedTarget: (@MainActor (PopupHoverTarget, Int) -> Void)?
        public var onPaginationAnchor: (@MainActor (PopupPanel.HorizontalAnchor) -> Void)?
        public var onShowTooltip: (@MainActor (String, CGRect, String, Bool) -> Void)?
        public var onHideTooltip: (@MainActor () -> Void)?

        public init(
            onSubBarActiveChanged: (@MainActor (Bool) -> Void)? = nil,
            onRequestSubBarToggle: (@MainActor (any Action, Int, CGRect) -> Void)? = nil,
            onRequestSubBarDwell: (@MainActor (any Action, Int, CGRect) -> Void)? = nil,
            onCancelSubBarDwell: (@MainActor () -> Void)? = nil,
            onHoveredActionChanged: (@MainActor ((any Action)?, String?, Int?) -> Void)? = nil,
            onBarNavigationContextChanged: (@MainActor (PopupBarNavigationLayout, [PopupHoverTarget: CGRect], Int) -> Void)? = nil,
            onPointerSelectedTarget: (@MainActor (PopupHoverTarget, Int) -> Void)? = nil,
            onPaginationAnchor: (@MainActor (PopupPanel.HorizontalAnchor) -> Void)? = nil,
            onShowTooltip: (@MainActor (String, CGRect, String, Bool) -> Void)? = nil,
            onHideTooltip: (@MainActor () -> Void)? = nil
        ) {
            self.onSubBarActiveChanged = onSubBarActiveChanged
            self.onRequestSubBarToggle = onRequestSubBarToggle
            self.onRequestSubBarDwell = onRequestSubBarDwell
            self.onCancelSubBarDwell = onCancelSubBarDwell
            self.onHoveredActionChanged = onHoveredActionChanged
            self.onBarNavigationContextChanged = onBarNavigationContextChanged
            self.onPointerSelectedTarget = onPointerSelectedTarget
            self.onPaginationAnchor = onPaginationAnchor
            self.onShowTooltip = onShowTooltip
            self.onHideTooltip = onHideTooltip
        }
    }

    public var settingsStore: SettingsStore
    public var actions: [any Action]
    public var allActions: [any Action]?
    public var context: ActionContext
    public var searchCatalog: [any Action]?
    public var screenWidth: CGFloat
    public var initialAICardAboveBar: Bool
    public var hoverState: PopupHoverState
    public var viewLifetime: PopupViewLifetime
    public var presenter: any ActionPresenting
    public var isStatic: Bool
    public var modeStore: PopupModeStore
    public var morph: FloatingBarMorph
    public var sessionID: UUID
    public var actionCallbacks: ActionCallbacks
    public var contentCallbacks: ContentCallbacks
    public var interactionCallbacks: InteractionCallbacks

    public init(
        settingsStore: SettingsStore = DefaultSettingsStore.shared,
        actions: [any Action],
        allActions: [any Action]? = nil,
        context: ActionContext,
        searchCatalog: [any Action]? = nil,
        screenWidth: CGFloat = NSScreen.main?.visibleFrame.width ?? 1440.0,
        initialAICardAboveBar: Bool = false,
        hoverState: PopupHoverState = .shared,
        viewLifetime: PopupViewLifetime = PopupViewLifetime(),
        presenter: any ActionPresenting = ActionCustomizationManager.shared,
        isStatic: Bool = false,
        modeStore: PopupModeStore = PopupModeStore(),
        morph: FloatingBarMorph = .detached,
        sessionID: UUID = UUID(),
        actionCallbacks: ActionCallbacks,
        contentCallbacks: ContentCallbacks = ContentCallbacks(),
        interactionCallbacks: InteractionCallbacks = InteractionCallbacks()
    ) {
        self.settingsStore = settingsStore
        self.actions = actions
        self.allActions = allActions
        self.context = context
        self.searchCatalog = searchCatalog
        self.screenWidth = screenWidth
        self.initialAICardAboveBar = initialAICardAboveBar
        self.hoverState = hoverState
        self.viewLifetime = viewLifetime
        self.presenter = presenter
        self.isStatic = isStatic
        self.modeStore = modeStore
        self.morph = morph
        self.sessionID = sessionID
        self.actionCallbacks = actionCallbacks
        self.contentCallbacks = contentCallbacks
        self.interactionCallbacks = interactionCallbacks
    }
}

// MARK: - Popup View

struct PopupBarLayoutKey: Equatable {
    let sessionID: UUID
    let inlineResults: [String: InlineResultValue]
    let pageSize: Int
    let scale: CGFloat
    let screenWidth: CGFloat
    let showSearchAllActions: Bool
    let contextualActionsEnabled: Bool
    let disabledContextualIDs: Set<String>
    let contextualPillPosition: String
    let popupAlignment: String
    let completionPresentationRaw: String
    let isShowingCompletions: Bool
    let cachedCompletions: [String]
    let currentPage: Int
}

struct PopupBarLayoutSnapshot {
    let pages: [[any Action]]
    let pagedStandardActions: [any Action]
    let pageZeroContextualIslandActions: [any Action]
    let visibleContextualIslandActions: [any Action]
    let visibleBarActions: [any Action]
    let contextualIslandTrailing: Bool
}

@MainActor
final class PopupBarLayoutCache {
    private var key: PopupBarLayoutKey?
    private var snapshot: PopupBarLayoutSnapshot?

    func snapshot(
        for key: PopupBarLayoutKey,
        build: () -> PopupBarLayoutSnapshot
    ) -> PopupBarLayoutSnapshot {
        if key == self.key, let snapshot {
            return snapshot
        }
        let snapshot = build()
        self.key = key
        self.snapshot = snapshot
        return snapshot
    }
}

@MainActor
public struct PopupView: View {
    public let actions: [any Action]
    public let allActions: [any Action]
    /// Resolved once at init: filters children/containers and evaluates each group's sub-actions once.
    let displayActions: [any Action]
    public let context: ActionContext
    private let precomputedSearchCatalog: [any Action]?
    public let onResult: @MainActor (ActionResult) -> Void
    public let onContentSizeChange: (@MainActor (CGSize) -> Void)?
    /// active=true while AI runs or shows a result; cardAboveBar=true when the card renders above the bar.
    public let onAIStateChange: (@MainActor (Bool, Bool) -> Void)?
    /// Called with (resultText, isError, title, isStreaming) as the AI result card updates.
    public let onAIResult: (@MainActor (String, Bool, String, Bool) -> Void)?
    /// Called when the sub-bar's active state changes, allowing the controller to suppress recentering.
    public let onSubBarActiveChanged: (@MainActor (Bool) -> Void)?
    /// Called when a group action or AI tools launcher requests opening/toggling the standalone sub-bar.
    public let onRequestSubBarToggle: (@MainActor (any Action, Int, CGRect) -> Void)?
    /// Called when the cursor dwells on a group button to open the transient sub-bar.
    public let onRequestSubBarDwell: (@MainActor (any Action, Int, CGRect) -> Void)?
    /// Called when the cursor leaves a group button to cancel dwell / start grace.
    public let onCancelSubBarDwell: (@MainActor () -> Void)?
    /// Called when the AI result card should collapse back to the bar (back chevron).
    public let onExitContent: @MainActor () -> Void
    /// Called when the result card should close outright (Esc).
    public let onDismissContent: @MainActor () -> Void
    /// Called as the result card or search header is dragged, so the controller can move the panel.
    public let onCardDrag: (@MainActor (ResultCardDragPhase) -> Void)?
    /// Called as a result-card or palette resize handle is dragged; the controller remembers the size.
    public let onResize: (@MainActor (PopupResizeEdge, ResultCardDragPhase) -> Void)?
    /// Called when the result card's pin button is tapped; the controller makes the card modal.
    public let onPinCard: (@MainActor () -> Void)?
    /// Paste/Copy on the AI result card: explicit requests that bypass the paste-vs-copy re-decision.
    public let onCardEffect: @MainActor (ActionResult) -> Void
    /// Called when the hovered bar target changes: the action (nil for non-action controls like search/chevrons), a stable target ID, and its left-to-right visual bar slot index.
    public let onHoveredActionChanged: (@MainActor ((any Action)?, String?, Int?) -> Void)?
    /// Publishes the computed bar navigation layout, measured button frames, and visible page index.
    public let onBarNavigationContextChanged: (@MainActor (PopupBarNavigationLayout, [PopupHoverTarget: CGRect], Int) -> Void)?
    /// Syncs keyboard navigation focus when the user hovers over a bar target with the pointer.
    public let onPointerSelectedTarget: (@MainActor (PopupHoverTarget, Int) -> Void)?
    /// Opens a scoped palette for a bar row's sub-actions; the controller owns the SearchScope.
    public let onEnteredScopedSearch: (@MainActor (any Action, CGRect?) -> Void)?
    /// Sets the horizontal anchor mode on the popup panel before pagination or mode transitions.
    public let onPaginationAnchor: (@MainActor (PopupPanel.HorizontalAnchor) -> Void)?
    /// Called when an action is actually run (bar / palette / AI), so the controller can record usage.
    public let onActionPerformed: (@MainActor (String) -> Void)?
    /// Called before an action performs, so the controller can snapshot its delivery for paste-vs-copy.
    public let onWillPerformAction: (@MainActor (any Action, ActionResultDelivery.ClickIntent) -> Bool)?
    /// Called when a `showsLoading` bar action is clicked; the controller closes the popup and runs it via the loading toast.
    public let onRunLoadingAction: (@MainActor (any Action, ActionResultDelivery.ClickIntent) -> Void)?
    /// Called when an AI preset action runs; the controller closes the popup and shows the loading toast.
    public let onRunAI: (@MainActor (String) -> Void)?
    /// Runs a palette instruction on the selection as `(instruction, replace)`. nil falls back to the card flow.
    public let onRunAIPrompt: (@MainActor (String, Bool, Bool) -> Void)?
    /// Saves the palette's typed query as an AI tool and runs it. nil falls back to the view's own flow.
    public let onSaveAIPrompt: (@MainActor (String, Bool) -> Void)?
    /// Runs a follow-up instruction on the card's current text. nil hides the field.
    public let onFollowUp: (@MainActor (String) -> Void)?
    /// Cancels a follow-up in flight (Esc while the card refines), keeping the previous answer.
    public let onCancelFollowUp: (@MainActor () -> Void)?
    /// Steps the card to an earlier (-1) or later (+1) result of the session.
    public let onStepVersion: (@MainActor (Int) -> Void)?
    /// Click intent captured at mouse-down, so ⇧-click can force copy.
    public let onClickIntent: @MainActor () -> ActionResultDelivery.ClickIntent
    /// Shows the hover tooltip in the controller's screen-space window, placed via TooltipPlacer so it escapes panel clipping.
    public let onShowTooltip: (@MainActor (String, CGRect, String, Bool) -> Void)?
    /// Hides the screen-space hover tooltip.
    public let onHideTooltip: (@MainActor () -> Void)?
    /// True for a static preview: hover tracking is disabled so it never leaks into the real popup.
    public let screenWidth: CGFloat
    private let isStatic: Bool

    @Setting(SettingKey.popupTheme) private var selectedTheme
    @Setting(SettingKey.popupThemeColor) private var themeColor
    @Setting(SettingKey.popupScale) private var popupScale
    @Setting(SettingKey.popupPageSize) private var pageSize
    @Setting(SettingKey.showSearchAllActions) private var showSearchAllActions
    @Setting(SettingKey.contextualActionsEnabled) private var contextualActionsEnabled
    @Setting(SettingKey.disabledContextualActionIDs) private var disabledContextualIDs
    @Setting(SettingKey.contextualPillPosition) private var contextualPillPosition
    @Setting(SettingKey.popupAlignment) private var popupAlignment
    @Environment(\.colorScheme) private var colorScheme

    /// Color scheme matching the effective theme, so `.primary` and glass agree with the chosen appearance.
    private var effectiveColorScheme: ColorScheme {
        PopupThemeModel.effectiveScheme(appearance: themeColor, systemIsDark: colorScheme == .dark)
    }

    private var effectiveTheme: String {
        PopupThemeModel.effectiveTheme(
            storedTheme: selectedTheme,
            appearance: themeColor,
            systemIsDark: colorScheme == .dark
        )
    }
    
    @Setting(SettingKey.completionCopyToClipboard) private var completionCopyToClipboard
    @Setting(SettingKey.completionDisplayMode) private var completionDisplayModeRaw
    
    @State private var currentPage = 0
    @State private var pageDirection = 1
    /// Deliberately not `@ObservedObject`: `location` publishes on every mouse move. Subscribing only to
    /// `hoverState.$location` keeps `hoveredTarget` changing only when the hit-test result changes.
    private let hoverState: PopupHoverState
    private let viewLifetime: PopupViewLifetime
    /// Resolves customized action titles and icons; composition-injected.
    private let presenter: any ActionPresenting
    /// Mode this bar observes; the static preview passes a throwaway store.
    @ObservedObject private var modeStore: PopupModeStore
    /// Coordinates panel pre-expansion, shrink-hold, anchor latching, and settle timing.
    private let morph: FloatingBarMorph
    /// Requests entering/leaving search mode; the controller owns the key-window changes.
    private let onEnterSearch: @MainActor (CGRect?) -> Void
    private let onExitSearch: @MainActor () -> Void
    /// Popup session this view belongs to; stamped on streaming deliveries so stale chunks are dropped.
    private let sessionID: UUID
    /// Hands the streaming task to the controller so hide() cancels it immediately.
    private let registerStreamingTask: @MainActor (Task<Void, Never>?) -> Void
    private var aiManager: AIServiceManager { AIServiceManager.shared }
    @State private var hoveredTarget: PopupHoverTarget?
    @State private var hoverFrames: [PopupHoverTarget: CGRect] = [:]
    @State private var isShowingCompletions: Bool
    @State private var isProcessingAI: Bool = false
    @State private var aiTask: Task<Void, Never>? = nil
    /// Captured once per show, never re-read from the mouse, to avoid jitter.
    @State private var aiCardAboveBar: Bool = false
    /// Computed once per show and cached, so NSSpellChecker never runs inside `body`.
    @State private var cachedCompletions: [String]
    @State private var tooltipPresenter = TooltipPresenter()
    @State private var layoutCache = PopupBarLayoutCache()

    private var scale: CGFloat { PopupMetrics.scaleMultiplier(for: popupScale) }
    @Namespace private var hoverHighlightNamespace
    private var barHoverMatchID: String { "barHover-\(currentPage)" }

    private var buttonWidth: CGFloat { PopupMetrics.actionButtonWidth * scale }
    private var chevronWidth: CGFloat { PopupPageLayout.chevronWidth * scale }
    private var barButtonHeight: CGFloat { PopupMetrics.barButtonHeight * scale }
    private var cornerRadius: CGFloat { PopupMetrics.popupCornerRadius * scale }
    private var islandGap: CGFloat { PopupMetrics.splitIslandGap * scale }

    @MainActor
    public init(configuration: PopupViewConfiguration) {
        let settingsStore = configuration.settingsStore
        let actionCallbacks = configuration.actionCallbacks
        let contentCallbacks = configuration.contentCallbacks
        let interactionCallbacks = configuration.interactionCallbacks

        _selectedTheme = Setting(SettingKey.popupTheme, store: settingsStore)
        _themeColor = Setting(SettingKey.popupThemeColor, store: settingsStore)
        _popupScale = Setting(SettingKey.popupScale, store: settingsStore)
        _pageSize = Setting(SettingKey.popupPageSize, store: settingsStore)
        _showSearchAllActions = Setting(SettingKey.showSearchAllActions, store: settingsStore)
        _contextualActionsEnabled = Setting(SettingKey.contextualActionsEnabled, store: settingsStore)
        _disabledContextualIDs = Setting(SettingKey.disabledContextualActionIDs, store: settingsStore)
        _contextualPillPosition = Setting(SettingKey.contextualPillPosition, store: settingsStore)
        _popupAlignment = Setting(SettingKey.popupAlignment, store: settingsStore)
        _completionCopyToClipboard = Setting(SettingKey.completionCopyToClipboard, store: settingsStore)
        _completionDisplayModeRaw = Setting(SettingKey.completionDisplayMode, store: settingsStore)

        self.actions = configuration.actions
        self.allActions = configuration.allActions ?? configuration.actions
        self.displayActions = Self.resolveDisplayActions(actions: configuration.actions, isStatic: configuration.isStatic)
        self.context = configuration.context
        self.precomputedSearchCatalog = configuration.searchCatalog
        self.onResult = actionCallbacks.onResult
        self.onContentSizeChange = contentCallbacks.onContentSizeChange
        self.onAIStateChange = contentCallbacks.onAIStateChange
        self.onAIResult = contentCallbacks.onAIResult
        self.onSubBarActiveChanged = interactionCallbacks.onSubBarActiveChanged
        self.onRequestSubBarToggle = interactionCallbacks.onRequestSubBarToggle
        self.onRequestSubBarDwell = interactionCallbacks.onRequestSubBarDwell
        self.onCancelSubBarDwell = interactionCallbacks.onCancelSubBarDwell
        self.onExitContent = contentCallbacks.onExitContent
        self.onDismissContent = contentCallbacks.onDismissContent ?? contentCallbacks.onExitContent
        self.onCardDrag = contentCallbacks.onCardDrag
        self.onResize = contentCallbacks.onResize
        self.onPinCard = contentCallbacks.onPinCard
        self.onCardEffect = contentCallbacks.onCardEffect
        self.onHoveredActionChanged = interactionCallbacks.onHoveredActionChanged
        self.onBarNavigationContextChanged = interactionCallbacks.onBarNavigationContextChanged
        self.onPointerSelectedTarget = interactionCallbacks.onPointerSelectedTarget
        self.onEnteredScopedSearch = contentCallbacks.onEnteredScopedSearch
        self.onPaginationAnchor = interactionCallbacks.onPaginationAnchor
        self.onActionPerformed = actionCallbacks.onActionPerformed
        self.onWillPerformAction = actionCallbacks.onWillPerformAction
        self.onRunLoadingAction = actionCallbacks.onRunLoadingAction
        self.onRunAI = actionCallbacks.onRunAI
        self.onRunAIPrompt = actionCallbacks.onRunAIPrompt
        self.onSaveAIPrompt = actionCallbacks.onSaveAIPrompt
        self.onFollowUp = contentCallbacks.onFollowUp
        self.onCancelFollowUp = contentCallbacks.onCancelFollowUp
        self.onStepVersion = contentCallbacks.onStepVersion
        self.onClickIntent = actionCallbacks.onClickIntent
        self.onShowTooltip = interactionCallbacks.onShowTooltip
        self.onHideTooltip = interactionCallbacks.onHideTooltip
        self.isStatic = configuration.isStatic
        self.screenWidth = configuration.screenWidth
        self.hoverState = configuration.hoverState
        self.viewLifetime = configuration.viewLifetime
        self.presenter = configuration.presenter
        self.sessionID = configuration.sessionID
        self.registerStreamingTask = contentCallbacks.registerStreamingTask
        self._modeStore = ObservedObject(wrappedValue: configuration.modeStore)
        self.morph = configuration.morph
        self.onEnterSearch = contentCallbacks.onEnterSearch
        self.onExitSearch = contentCallbacks.onExitSearch
        self._aiCardAboveBar = State(initialValue: configuration.initialAICardAboveBar)
        let presentation = CompletionDisplayMode(rawValue: settingsStore.get(.completionDisplayMode)) ?? .inline
        self._isShowingCompletions = State(initialValue: presentation.opensWithSuggestionsVisible)
        self._cachedCompletions = State(initialValue: Self.resolveCompletions(actions: configuration.actions, context: configuration.context))
    }

    @MainActor
    public init(
        settingsStore: SettingsStore = DefaultSettingsStore.shared,
        actions: [any Action],
        allActions: [any Action]? = nil,
        context: ActionContext,
        searchCatalog: [any Action]? = nil,
        screenWidth: CGFloat = NSScreen.main?.visibleFrame.width ?? 1440.0,
        initialAICardAboveBar: Bool = false,
        hoverState: PopupHoverState = .shared,
        viewLifetime: PopupViewLifetime = PopupViewLifetime(),
        presenter: any ActionPresenting = ActionCustomizationManager.shared,
        isStatic: Bool = false,
        modeStore: PopupModeStore = PopupModeStore(),
        morph: FloatingBarMorph = .detached,
        sessionID: UUID = UUID(),
        registerStreamingTask: @escaping @MainActor (Task<Void, Never>?) -> Void = { _ in },
        onEnterSearch: @escaping @MainActor (CGRect?) -> Void = { _ in },
        onExitSearch: @escaping @MainActor () -> Void = {},
        onExitContent: @escaping @MainActor () -> Void = {},
        onDismissContent: (@MainActor () -> Void)? = nil,
        onCardDrag: (@MainActor (ResultCardDragPhase) -> Void)? = nil,
        onResize: (@MainActor (PopupResizeEdge, ResultCardDragPhase) -> Void)? = nil,
        onPinCard: (@MainActor () -> Void)? = nil,
        onCardEffect: @escaping @MainActor (ActionResult) -> Void = { _ in },
        onResult: @escaping @MainActor (ActionResult) -> Void,
        onContentSizeChange: (@MainActor (CGSize) -> Void)? = nil,
        onAIStateChange: (@MainActor (Bool, Bool) -> Void)? = nil,
        onAIResult: (@MainActor (String, Bool, String, Bool) -> Void)? = nil,
        onSubBarActiveChanged: (@MainActor (Bool) -> Void)? = nil,
        onRequestSubBarToggle: (@MainActor (any Action, Int, CGRect) -> Void)? = nil,
        onRequestSubBarDwell: (@MainActor (any Action, Int, CGRect) -> Void)? = nil,
        onCancelSubBarDwell: (@MainActor () -> Void)? = nil,
        onHoveredActionChanged: (@MainActor ((any Action)?, String?, Int?) -> Void)? = nil,
        onBarNavigationContextChanged: (@MainActor (PopupBarNavigationLayout, [PopupHoverTarget: CGRect], Int) -> Void)? = nil,
        onPointerSelectedTarget: (@MainActor (PopupHoverTarget, Int) -> Void)? = nil,
        onEnteredScopedSearch: (@MainActor (any Action, CGRect?) -> Void)? = nil,
        onPaginationAnchor: (@MainActor (PopupPanel.HorizontalAnchor) -> Void)? = nil,
        onActionPerformed: (@MainActor (String) -> Void)? = nil,
        onWillPerformAction: (@MainActor (any Action, ActionResultDelivery.ClickIntent) -> Bool)? = nil,
        onRunLoadingAction: (@MainActor (any Action, ActionResultDelivery.ClickIntent) -> Void)? = nil,
        onRunAI: (@MainActor (String) -> Void)? = nil,
        onRunAIPrompt: (@MainActor (String, Bool, Bool) -> Void)? = nil,
        onSaveAIPrompt: (@MainActor (String, Bool) -> Void)? = nil,
        onFollowUp: (@MainActor (String) -> Void)? = nil,
        onCancelFollowUp: (@MainActor () -> Void)? = nil,
        onStepVersion: (@MainActor (Int) -> Void)? = nil,
        onClickIntent: @escaping @MainActor () -> ActionResultDelivery.ClickIntent = { .primary },
        onShowTooltip: (@MainActor (String, CGRect, String, Bool) -> Void)? = nil,
        onHideTooltip: (@MainActor () -> Void)? = nil
    ) {
        self.init(
            configuration: PopupViewConfiguration(
                settingsStore: settingsStore,
                actions: actions,
                allActions: allActions,
                context: context,
                searchCatalog: searchCatalog,
                screenWidth: screenWidth,
                initialAICardAboveBar: initialAICardAboveBar,
                hoverState: hoverState,
                viewLifetime: viewLifetime,
                presenter: presenter,
                isStatic: isStatic,
                modeStore: modeStore,
                morph: morph,
                sessionID: sessionID,
                actionCallbacks: .init(
                    onResult: onResult,
                    onActionPerformed: onActionPerformed,
                    onWillPerformAction: onWillPerformAction,
                    onRunLoadingAction: onRunLoadingAction,
                    onRunAI: onRunAI,
                    onRunAIPrompt: onRunAIPrompt,
                    onSaveAIPrompt: onSaveAIPrompt,
                    onClickIntent: onClickIntent
                ),
                contentCallbacks: .init(
                    onContentSizeChange: onContentSizeChange,
                    onEnterSearch: onEnterSearch,
                    onExitSearch: onExitSearch,
                    onEnteredScopedSearch: onEnteredScopedSearch,
                    onExitContent: onExitContent,
                    onDismissContent: onDismissContent,
                    onCardDrag: onCardDrag,
                    onResize: onResize,
                    onPinCard: onPinCard,
                    onCardEffect: onCardEffect,
                    onAIStateChange: onAIStateChange,
                    onAIResult: onAIResult,
                    registerStreamingTask: registerStreamingTask,
                    onFollowUp: onFollowUp,
                    onCancelFollowUp: onCancelFollowUp,
                    onStepVersion: onStepVersion
                ),
                interactionCallbacks: .init(
                    onSubBarActiveChanged: onSubBarActiveChanged,
                    onRequestSubBarToggle: onRequestSubBarToggle,
                    onRequestSubBarDwell: onRequestSubBarDwell,
                    onCancelSubBarDwell: onCancelSubBarDwell,
                    onHoveredActionChanged: onHoveredActionChanged,
                    onBarNavigationContextChanged: onBarNavigationContextChanged,
                    onPointerSelectedTarget: onPointerSelectedTarget,
                    onPaginationAnchor: onPaginationAnchor,
                    onShowTooltip: onShowTooltip,
                    onHideTooltip: onHideTooltip
                )
            )
        )
    }

    @MainActor
    private static func resolveCompletions(actions: [any Action], context: ActionContext) -> [String] {
        guard let provider = actions.first(where: { $0 is any WordCompletionProviding }) as? any WordCompletionProviding else {
            return []
        }
        return provider.resolvedCompletions(for: context)
    }

    private var hasCompletions: Bool {
        return !cachedCompletions.isEmpty
    }

    private var completionPresentation: CompletionDisplayMode {
        CompletionDisplayMode(rawValue: completionDisplayModeRaw) ?? .inline
    }

    private var showsInlineCompletionChevron: Bool {
        hasCompletions && completionPresentation.showsInlineChevron
    }

    private var showsContextualCompletionButton: Bool {
        completionPresentation.showsContextualButton(hasSuggestions: hasCompletions, suggestionsExpanded: isShowingCompletions)
    }

    private var inCompletionMode: Bool {
        return hasCompletions && isShowingCompletions
    }

    /// Bar rows: everything except the completion pseudo-action and `SubActionProviding` children.
    /// A group row appears only when a sub-action is applicable; Paste/Cut drop when the target can't paste.
    static func resolveDisplayActions(actions: [any Action], isStatic: Bool) -> [any Action] {
        let resolver = SubActionResolver()
        var subActionIDs: Set<String> = []
        var groupsWithChildren: Set<String> = []
        for parent in actions {
            let children = resolver.subActions(of: parent, in: actions)
            guard !children.isEmpty else { continue }
            groupsWithChildren.insert(parent.id)
            subActionIDs.formUnion(children.map(\.id))
        }
        return actions.filter { action in
            guard !ActionIdentity.isCompletionPseudoAction(action) else { return false }
            if action.chrome.popupBehavior == .showSubActions || action.chrome.launchesAI {
                return isStatic || groupsWithChildren.contains(action.id)
            }
            return !subActionIDs.contains(action.id)
        }
    }

    private var maxBarBudget: CGFloat {
        PopupMetrics.maxBarWidth(for: screenWidth)
    }

    /// Matching prioritized contextual actions (e.g. Calculate for math, Open Link for URLs, Calendar for dates).
    private var contextualActions: [any Action] {
        guard contextualActionsEnabled else { return [] }
        return displayActions.filter { action in
            (isStatic || !disabledContextualIDs.contains(action.id)) && action.isContextual
        }
    }

    /// The contextual suggestion offer uses the normal group path so hover and click match every
    /// other group.
    private var contextualCompletionAction: (any Action)? {
        guard showsContextualCompletionButton else { return nil }
        return WordCompletionGroupAction(
            words: cachedCompletions,
            title: completionGroupTitle,
            icon: completionGroupIcon
        )
    }

    /// Suggested actions are only shown on the first page; paginating away hides the contextual island.
    /// Remaining non-contextual actions shown in the standard actions island.
    private var standardActions: [any Action] {
        if contextualActions.isEmpty {
            return displayActions
        }
        return displayActions.filter { action in
            (!isStatic && disabledContextualIDs.contains(action.id)) || !action.isContextual
        }
    }

    private var currentLayoutKey: PopupBarLayoutKey {
        PopupBarLayoutKey(
            sessionID: sessionID,
            inlineResults: modeStore.inlineResults,
            pageSize: pageSize,
            scale: scale,
            screenWidth: screenWidth,
            showSearchAllActions: showSearchAllActions,
            contextualActionsEnabled: contextualActionsEnabled,
            disabledContextualIDs: disabledContextualIDs,
            contextualPillPosition: contextualPillPosition,
            popupAlignment: popupAlignment,
            completionPresentationRaw: completionDisplayModeRaw,
            isShowingCompletions: isShowingCompletions,
            cachedCompletions: cachedCompletions,
            currentPage: currentPage
        )
    }

    private var barLayoutSnapshot: PopupBarLayoutSnapshot {
        layoutCache.snapshot(for: currentLayoutKey) {
            let contextual = contextualActions
            let contextualIsland = contextualCompletionAction.map { [$0] + contextual } ?? contextual
            let leadingWidth = showsInlineCompletionChevron ? chevronWidth : 0
            let trailingWidth = showSearchAllActions ? buttonWidth : 0
            let computedPages = PopupPageLayout.computePages(
                actions: standardActions,
                inlineResults: modeStore.inlineResults,
                leadingWidth: leadingWidth,
                trailingWidth: trailingWidth,
                trailingDividerWidth: trailingControlsDividerWidth,
                // The contextual island has its own width and does not consume main-bar slots.
                maxBudget: maxBarBudget,
                maxItemsPerPage: max(2, min(24, pageSize)),
                scale: scale,
                presenter: presenter
            )
            let clampedPage = max(0, min(currentPage, computedPages.count - 1))
            let paged = clampedPage < computedPages.count ? computedPages[clampedPage] : []
            let visibleContextual = currentPage == 0 ? contextualIsland : []
            let trailing = computeContextualIslandTrailing()
            let visible = trailing ? paged + visibleContextual : visibleContextual + paged
            return PopupBarLayoutSnapshot(
                pages: computedPages,
                pagedStandardActions: paged,
                pageZeroContextualIslandActions: contextualIsland,
                visibleContextualIslandActions: visibleContextual,
                visibleBarActions: visible,
                contextualIslandTrailing: trailing
            )
        }
    }

    var pages: [[any Action]] {
        barLayoutSnapshot.pages
    }

    private var totalPages: Int {
        max(1, pages.count)
    }

    var pagedStandardActions: [any Action] {
        barLayoutSnapshot.pagedStandardActions
    }

    func expectedCardWidth(forPage pageIndex: Int) -> CGFloat? {
        let snapshot = barLayoutSnapshot
        guard snapshot.pages.indices.contains(pageIndex) else { return nil }
        let standardWidth = PopupPageLayout.measuredBarWidth(
            actions: snapshot.pages[pageIndex],
            inlineResults: modeStore.inlineResults,
            hasLeftChevron: pageIndex > 0,
            hasRightChevron: pageIndex < snapshot.pages.count - 1,
            leadingWidth: showsInlineCompletionChevron ? chevronWidth : 0,
            trailingWidth: showSearchAllActions ? buttonWidth : 0,
            trailingDividerWidth: trailingControlsDividerWidth,
            scale: scale,
            presenter: presenter
        )
        var totalContentWidth = standardWidth
        let contextual = pageIndex == 0 ? snapshot.pageZeroContextualIslandActions : []
        if !contextual.isEmpty {
            let contextualWidth = PopupPageLayout.measuredBarWidth(
                actions: contextual,
                inlineResults: modeStore.inlineResults,
                hasLeftChevron: false,
                hasRightChevron: false,
                leadingWidth: 0,
                trailingWidth: 0,
                scale: scale,
                presenter: presenter
            )
            totalContentWidth += islandGap + contextualWidth
        }
        return totalContentWidth
    }

    private func transitionMainBarPage(
        to targetPage: Int,
        anchor: PopupPanel.HorizontalAnchor? = nil,
        direction explicitDirection: Int? = nil,
        pinUnderCursor: Bool = false
    ) {
        let clamped = max(0, min(targetPage, totalPages - 1))
        guard clamped != currentPage else { return }
        let resolvedAnchor = anchor ?? (morph.anchor == .none ? .center : morph.anchor)
        let target: WidthTarget = expectedCardWidth(forPage: clamped).map { .card($0) } ?? .measured
        let resolvedDir = explicitDirection ?? (clamped > currentPage ? 1 : -1)
        pageDirection = resolvedDir
        if morph === FloatingBarMorph.detached {
            onPaginationAnchor?(resolvedAnchor)
        }
        morph.paginate(to: target, anchor: resolvedAnchor, pinUnderCursor: pinUnderCursor) {
            tooltipPresenter.reset { onHideTooltip?() }
            withAnimation(PopupMetrics.pageTransitionAnimation) {
                currentPage = clamped
            }
        }
    }

    private func toggleCompletions(show: Bool) {
        guard !isStatic, hasCompletions, isShowingCompletions != show else { return }
        let target: WidthTarget
        if !show, let cardWidth = expectedCardWidth(forPage: currentPage) {
            target = .card(cardWidth)
        } else {
            target = .measured
        }
        if morph === FloatingBarMorph.detached {
            onPaginationAnchor?(.left)
        }
        morph.paginate(to: target, anchor: .left) {
            tooltipPresenter.reset { onHideTooltip?() }
            withAnimation(PopupMetrics.pageTransitionAnimation) {
                isShowingCompletions = show
            }
        }
    }

    private func stepMainBarPage(by delta: Int) {
        guard !isStatic, !inCompletionMode, delta != 0 else { return }
        let target = PopupPageLayout.steppedPage(currentPage: currentPage, delta: delta, pageCount: totalPages)
        guard target != currentPage else { return }
        transitionMainBarPage(to: target, anchor: nil, direction: delta > 0 ? 1 : -1, pinUnderCursor: true)
    }

    private func computeContextualIslandTrailing() -> Bool {
        let position = ContextualPillPosition(rawValue: contextualPillPosition) ?? .auto
        return position.isTrailing(for: PopupBarAlignment(rawValue: popupAlignment) ?? .left)
    }

    /// True when the contextual island is drawn after (to the right of) the standard island.
    private var contextualIslandTrailing: Bool {
        barLayoutSnapshot.contextualIslandTrailing
    }

    var visibleContextualIslandActions: [any Action] {
        barLayoutSnapshot.visibleContextualIslandActions
    }

    /// Bar actions in left-to-right order; `.action(index)` hover targets index into this list.
    var visibleBarActions: [any Action] {
        barLayoutSnapshot.visibleBarActions
    }

    private var hasLeftChevron: Bool { currentPage > 0 }
    private var hasRightChevron: Bool { currentPage < totalPages - 1 }

    public var body: some View {
        barContent
            // Transparent ring hosting the drop shadow. Must equal PopupMetrics.popupShadowInset, which
            // PopupPanel excludes from hit-testing so shadow clicks fall through.
            .padding(PopupMetrics.popupShadowInset)
            .floatingBarMorphContainer(morph)
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .preference(key: PopupContentSizePreferenceKey.self, value: proxy.size)
                }
            )
            .onPreferenceChange(PopupHoverFramePreferenceKey.self) { frames in
                MainActor.assumeIsolated {
                    guard viewLifetime.isActive else { return }
                    hoverFrames = frames
                    updateHoveredTarget(for: hoverState.location)
                    publishNavigationContext(visiblePage: syncedNavigationPage)
                    if modeStore.keyboardNavigation.isActive {
                        updateTooltip(for: hoveredTarget)
                    }
                }
            }
            .onPreferenceChange(PopupContentSizePreferenceKey.self) { size in
                MainActor.assumeIsolated {
                    guard viewLifetime.isActive else { return }
                    guard size.width > 0, size.height > 0 else { return }
                    onContentSizeChange?(size)
                    if modeStore.keyboardNavigation.isActive {
                        updateTooltip(for: hoveredTarget)
                    }
                }
            }
            .onAppear {
                guard viewLifetime.isActive else { return }
                let targetPage = syncedNavigationPage
                if targetPage != currentPage {
                    currentPage = targetPage
                }
                publishNavigationContext(visiblePage: targetPage)
                syncKeyboardHighlight()
            }
            .onReceive(hoverState.$location) { location in
                guard viewLifetime.isActive else { return }
                updateHoveredTarget(for: location)
            }
            .onReceive(morph.$activeLayout) { layout in
                // Re-arm sub-bar dwell when a morph settles with the pointer already resting on a group.
                guard viewLifetime.isActive, !isStatic, morph.activeLayout != nil, layout == nil else { return }
                queueSubBarDwellIfHoveringGroup()
            }
            .onChange(of: modeStore.keyboardNavigation) { _, nav in
                guard !isStatic else { return }
                if nav.isActive && nav.mainBarPage != currentPage {
                    transitionMainBarPage(to: nav.mainBarPage, anchor: nil)
                }
                syncKeyboardHighlight()
            }
            .onChange(of: modeStore.pageStepRequest) { _, request in
                guard let request, request.surface == .mainBar else { return }
                stepMainBarPage(by: request.delta)
            }
            .onChange(of: modeStore.completionToggleRequest) { _, request in
                guard !isStatic, let request, hasCompletions else { return }
                toggleCompletions(show: request.show)
            }
            .onChange(of: inCompletionMode) { _, _ in
                publishNavigationContext(visiblePage: syncedNavigationPage)
            }
            .onChange(of: currentPage) { _, _ in
                guard viewLifetime.isActive, !isStatic else { return }
                publishNavigationContext()
                if modeStore.keyboardNavigation.isActive {
                    updateTooltip(for: hoveredTarget)
                }
                if !morph.isMorphing {
                    queueSubBarDwellIfHoveringGroup()
                }
            }
            .onChange(of: hoveredTarget) { _, newTarget in
                updateTooltip(for: newTarget)
            }
            .onChange(of: modeStore.inlineResults) { _, _ in
                if hoveredTarget != nil { updateTooltip(for: hoveredTarget) }
            }
            .onChange(of: modeStore.mode) { _, newMode in
                if newMode != .actions {
                    tooltipPresenter.reset { onHideTooltip?() }
                    onCancelSubBarDwell?()
                }
            }
            .onChange(of: modeStore.isSubBarActive) { _, isActive in
                onSubBarActiveChanged?(isActive)
            }
            .onChange(of: totalPages) { _, count in
                // Re-packing can shrink the page count; clamp `currentPage` so it never sits past the last page.
                if currentPage > count - 1 {
                    let clamped = max(0, count - 1)
                    pageDirection = clamped >= currentPage ? 1 : -1
                    currentPage = clamped
                }
            }
            .onChange(of: isProcessingAI) { _, active in
                onAIStateChange?(active, aiCardAboveBar)
            }
            .onDisappear {
                tooltipPresenter.reset { onHideTooltip?() }
                cancelAITask()
                onCancelSubBarDwell?()
            }
    }

    // MARK: - Unified Bar Container

    @ViewBuilder
    private var barContent: some View {
        if modeStore.mode == .content {
            resultCard
        } else if modeStore.mode == .search {
            searchCard
        } else {
            mainBarStyled
        }
    }

    /// Result card: ResultCardView in place of the bar. Paste/Copy dismiss the popup; the back chevron returns to the bar.
    @ViewBuilder
    private var resultCard: some View {
        if let payload = modeStore.resultCard {
            ResultCardView(
                payload: payload,
                canPaste: modeStore.canPaste,
                maxSize: modeStore.resultCardSize,
                isUserSized: modeStore.isSurfaceUserSized,
                isPinned: modeStore.isCardPinned,
                scale: scale,
                onExit: { onExitContent() },
                onPaste: {
                    if let file = payload.file {
                        onCardEffect(.saveFile(file.url))
                    } else {
                        onCardEffect(.paste(payload.text))
                    }
                },
                onCopy: {
                    if let file = payload.file {
                        onCardEffect(.copyFile(file.url))
                    } else {
                        onCardEffect(.copy(payload.text))
                    }
                },
                onSave: {
                    if let color = payload.color {
                        guard let url = InlineColorExport.writeText(color) else { return }
                        onCardEffect(.saveFile(url))
                    } else if let file = payload.file {
                        onCardEffect(.saveFile(file.url))
                    }
                },
                onDrag: { phase in onCardDrag?(phase) },
                onResize: { edge, phase in onResize?(edge, phase) },
                onPin: { onPinCard?() },
                onFollowUp: onFollowUp.map { run in { instruction in run(instruction) } },
                onCancelFollowUp: onCancelFollowUp,
                onStepVersion: onStepVersion
            )
            .environment(\.colorScheme, effectiveColorScheme)
            .environment(\.popupEffectiveTheme, effectiveTheme)
        }
    }


    @ViewBuilder
    private var mainBarStyled: some View {
        let showsContextual = !inCompletionMode && !visibleContextualIslandActions.isEmpty
        MainBarIslandLayout(
            showsContextual: showsContextual,
            contextualTrailing: contextualIslandTrailing,
            spacing: islandGap
        ) {
            if showsContextual {
                contextualIsland
                    .layoutValue(key: MainBarIslandLayout.RoleKey.self, value: .contextual)
                    .allowsHitTesting(currentPage == 0 && !inCompletionMode)
                    .transformPreference(PopupHoverFramePreferenceKey.self) { frames in
                        if currentPage != 0 || inCompletionMode {
                            frames.removeAll()
                        }
                    }
                    .transition(DirectionalPageTransition(direction: pageDirection))
            }
            standardIsland
                .layoutValue(key: MainBarIslandLayout.RoleKey.self, value: .standard)
        }
        .environment(\.colorScheme, effectiveColorScheme)
    }

    /// Search palette with card chrome matching ResultCardView in content mode.
    @ViewBuilder
    private var searchCard: some View {
        PopupSearchView(
            catalog: searchCatalog,
            context: context,
            resultsAbove: false,
            presenter: presenter,
            modeStore: modeStore,
            scope: modeStore.scope,
            scale: scale,
            usageRecency: ActionUsageStore.shared.recency,
            onResult: onResult,
            onExit: onExitSearch,
            onDrag: { phase in onCardDrag?(phase) },
            onExitScope: {
                modeStore.scope = nil
                onExitSearch()
            },
            onRunAI: { actionID in
                runAIAction(actionID)
            },
            onRunAIPrompt: { instruction, replace, includeContext in
                if let onRunAIPrompt {
                    // Same contract as onRunAI: the controller snapshots the selection and dismisses the popup.
                    onRunAIPrompt(instruction, replace, includeContext)
                } else {
                    // Preview/static fallback: no in-place delivery here, always the card.
                    onExitSearch()
                    let taskPrompt = includeContext
                        ? PaletteAIPrompt.askAITaskPrompt(for: instruction)
                        : PaletteAIPrompt.standaloneQuestionPrompt(for: instruction)
                    runAIPreset(prompt: taskPrompt, title: PaletteAIPrompt.toolTitle(for: instruction))
                }
            },
            onSaveAIPrompt: { instruction, replace in
                if let onSaveAIPrompt {
                    onSaveAIPrompt(instruction, replace)
                } else {
                    onExitSearch()
                    var preset = aiManager.preset(matchingPrompt: instruction)
                        ?? aiManager.addCustomPreset(title: PaletteAIPrompt.toolTitle(for: instruction), prompt: instruction)
                    runAIPreset(
                        prompt: PaletteAIPrompt.saveToolTaskPrompt(for: instruction),
                        title: preset.title,
                        onGeneratedTitle: { cleanTitle in
                            preset.title = cleanTitle
                            aiManager.updatePreset(preset)
                        }
                    )
                }
            },
            onActionPerformed: onActionPerformed,
            onWillPerformAction: onWillPerformAction,
            onRunLoadingAction: onRunLoadingAction,
            onClickIntent: onClickIntent
        )
        .environment(\.colorScheme, effectiveColorScheme)
        .environment(\.popupEffectiveTheme, effectiveTheme)
    }

    private var searchCatalog: [any Action] {
        precomputedSearchCatalog ?? ActionCoordinator.shared.searchCatalog(for: context)
    }

    // MARK: - AI Helpers

    /// Shared by bar buttons and palette rows. The selection is snapshotted before the popup dismisses.
    func runAIAction(_ actionID: String) {
        onActionPerformed?(actionID)
        if let onRunAI {
            onRunAI(actionID)
        } else {
            if modeStore.mode == .search { onExitSearch() }
            guard let preset = aiManager.preset(forActionID: actionID) else { return }
            runAIPreset(prompt: aiManager.promptForPreset(preset), title: preset.title, presetID: preset.id)
        }
    }

    private func runAIPreset(prompt: String, title: String, presetID: String? = nil, onGeneratedTitle: ((String) -> Void)? = nil) {
        cancelAITask()

        let selectionText = context.selection.text
        let task = Task { @MainActor in
            isProcessingAI = true
            modeStore.isProcessingAI = true
            defer {
                // Clear the registration only on natural completion; a cancelled task's late unwind must not wipe a newer session's.
                if !Task.isCancelled {
                    registerStreamingTask(nil)
                    isProcessingAI = false
                    modeStore.isProcessingAI = false
                }
            }

            do {
                let provider = aiManager.provider(forPresetID: presetID)

                var accumulated = ""
                var hasYielded = false
                var activeTitle = title

                for try await chunk in provider.processStream(prompt: prompt, text: selectionText) {
                    guard !Task.isCancelled else { return }
                    accumulated += chunk
                    if let generated = AIRequestSupport.extractTitleText(accumulated), !generated.isEmpty {
                        activeTitle = generated
                        onGeneratedTitle?(generated)
                    }
                    let cleaned = AIRequestSupport.extractResultText(accumulated)
                    if !cleaned.isEmpty {
                        hasYielded = true
                        onAIResult?(cleaned, false, activeTitle, true)
                    }
                }

                guard !Task.isCancelled else { return }
                if let generated = AIRequestSupport.extractTitleText(accumulated), !generated.isEmpty {
                    activeTitle = generated
                    onGeneratedTitle?(generated)
                }
                let finalResponse = AIRequestSupport.extractResultText(accumulated)
                if finalResponse.isEmpty {
                    if !hasYielded {
                        throw AIError.invalidResponse
                    }
                } else {
                    onAIResult?(finalResponse, false, activeTitle, false)
                }
            } catch is CancellationError {
                // no-op
            } catch let error as AIError where error == .cancelled {
                // no-op
            } catch let error as URLError where error.code == .cancelled {
                // no-op
            } catch {
                guard !Task.isCancelled else { return }
                Log.ai.error("AI preset execution failed in PopupView: \(error.localizedDescription)")
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                onAIResult?(message, true, title, false)
            }
        }
        aiTask = task
        // Register so hide() cancels the stream immediately; chunks must never outlive their session.
        registerStreamingTask(task)
    }

    private func cancelAITask() {
        aiTask?.cancel()
        aiTask = nil
        isProcessingAI = false
        modeStore.isProcessingAI = false
    }

    // MARK: - Completion Mode Bar Layout

    private var completionItems: some View {
        HStack(spacing: 0) {
            ForEach(Array(cachedCompletions.enumerated()), id: \.offset) { index, word in
                let isHovered = hoveredTarget == .completion(index)
                completionButton(word: word, index: index, isHovered: isHovered)
            }
        }
    }

    // MARK: - Normal Actions Bar Layout

    private var visibleKeyboardDigitByActionID: [String: Int] {
        guard !isStatic,
              modeStore.mode == .actions,
              modeStore.keyboardNavigation.isActive,
              modeStore.keyboardNavigation.isCommandHintsActive,
              modeStore.keyboardNavigation.zone == .mainBar,
              !inCompletionMode else { return [:] }
        var map: [String: Int] = [:]
        for (offset, action) in visibleBarActions.filter({ !$0.chrome.displayOnly }).prefix(9).enumerated() {
            map[action.id] = offset + 1
        }
        return map
    }

    private var contextualIsland: some View {
        let digits = visibleKeyboardDigitByActionID
        let contextual = visibleContextualIslandActions
        return HStack(spacing: 0) {
            ForEach(Array(contextual.enumerated()), id: \.element.id) { offset, action in
                let index = contextualIslandTrailing ? pagedStandardActions.count + offset : offset
                let isDirectlyHovered = hoveredTarget == .action(index)
                let isActiveParent = modeStore.activeSubGroupID == action.id && !isDirectlyHovered
                actionButton(action: action, index: index, isHovered: isDirectlyHovered, isActiveParent: isActiveParent, leadingEdge: offset == 0, trailingEdge: offset == contextual.count - 1, shortcutDigit: digits[action.id])
            }
        }
        .fixedSize()
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .popupCardChrome(
            cornerRadius: cornerRadius,
            effectiveTheme: effectiveTheme,
            colorScheme: effectiveColorScheme
        )
    }

    private var trailingControlsDividerWidth: CGFloat {
        PopupPageLayout.trailingControlsDividerWidth(scale: scale)
    }

    private var trailingControlsDivider: some View {
        Capsule()
            .fill(effectiveColorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.14))
            .frame(width: PopupPageLayout.trailingControlsDividerLineWidth, height: barButtonHeight * 0.48)
            .padding(.horizontal, PopupPageLayout.trailingControlsDividerPadding * scale)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var standardIsland: some View {
        let digits = visibleKeyboardDigitByActionID
        return HStack(spacing: 0) {
            // Persistent completion toggle on the far left so expand/compact keeps it fixed without fading.
            if inCompletionMode || showsInlineCompletionChevron {
                let collapsing = inCompletionMode
                chevronButton(
                    systemImage: collapsing ? "chevron.up" : "chevron.down",
                    label: collapsing ? "Back to actions" : "Show completions"
                ) {
                    toggleCompletions(show: !collapsing)
                }
                .zIndex(2)
            }

            if inCompletionMode {
                completionItems
                    .transition(.identity)
            } else {
                PagedStripLayout(activePage: currentPage) {
                    HStack(spacing: 0) {
                        ForEach(Array(pagedStandardActions.enumerated()), id: \.element.id) { offset, action in
                            let index = contextualIslandTrailing ? offset : visibleContextualIslandActions.count + offset
                            let isDirectlyHovered = hoveredTarget == .action(index)
                            let isActiveParent = modeStore.activeSubGroupID == action.id && !isDirectlyHovered
                            actionButton(action: action, index: index, isHovered: isDirectlyHovered, isActiveParent: isActiveParent, leadingEdge: offset == 0 && !showsInlineCompletionChevron, trailingEdge: offset == pagedStandardActions.count - 1 && !hasLeftChevron && !hasRightChevron && !showSearchAllActions, shortcutDigit: digits[action.id])
                        }
                    }
                    .id(currentPage)
                    .layoutValue(key: PagedStripLayout.PageIndexKey.self, value: currentPage)
                    .transition(DirectionalPageTransition(direction: pageDirection))
                }
                .clipped()
                .transition(.identity)

                // The AI launcher is a normal action row; its click opens AI mode via actionButton.

                if !pagedStandardActions.isEmpty && (hasLeftChevron || hasRightChevron || showSearchAllActions) {
                    trailingControlsDivider
                        .transition(.identity)
                }

                if hasLeftChevron || hasRightChevron {
                    paginationChevrons
                        .transition(.identity)
                }

                // Command glyph sits outside the paged actions, so it stays at the far right on every page.
                if showSearchAllActions {
                    let isHovered = hoveredTarget == .search
                    let affordanceForeground: Color = isHovered ? .white : PopupThemeModel.restForeground(for: effectiveTheme)
                    Button {
                        let frame = hoverFrames[.search]
                        onEnterSearch(frame)
                    } label: {
                        Image(systemName: "command")
                            .font(.system(size: 15 * scale, weight: .regular))
                            .foregroundColor(affordanceForeground)
                            .frame(width: buttonWidth, height: barButtonHeight)
                            .popupBarHighlight(isHovered ? PopupThemeModel.barHoverFill : .clear, scale: scale, trailingEdge: true, isHovered: isHovered, namespace: hoverHighlightNamespace, matchedID: barHoverMatchID)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Search all actions")
                    .popupHoverTarget(.search)
                    .onHover { isHovering in
                        useLocalHoverFallback(for: .search, isHovering: isHovering)
                    }
                    .zIndex(2)
                }
            }
        }
        .fixedSize()
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .popupCardChrome(
            cornerRadius: cornerRadius,
            effectiveTheme: effectiveTheme,
            colorScheme: effectiveColorScheme
        )
    }

    private var paginationChevrons: some View {
        let showsRight = hasRightChevron
        let showsSecondaryLeft = hasLeftChevron && hasRightChevron
        return HStack(spacing: 0) {
            if showsSecondaryLeft {
                Color.clear
                    .frame(width: chevronWidth, height: barButtonHeight)
            }
            chevronButton(
                systemImage: showsRight ? "chevron.right" : "chevron.left",
                label: showsRight ? "Next page" : "Previous page"
            ) {
                transitionMainBarPage(
                    to: showsRight ? currentPage + 1 : currentPage - 1,
                    anchor: .right
                )
            }
        }
        .overlay(alignment: .trailing) {
            chevronButton(systemImage: "chevron.left", label: "Previous page") {
                transitionMainBarPage(to: currentPage - 1, anchor: .right)
            }
            .padding(.trailing, chevronWidth)
            .opacity(showsSecondaryLeft ? 1 : 0)
            .allowsHitTesting(showsSecondaryLeft)
            .transformPreference(PopupHoverFramePreferenceKey.self) { frames in
                if !showsSecondaryLeft {
                    frames.removeAll()
                }
            }
        }
        .zIndex(2)
    }

    private var completionGroupTitle: String {
        guard let provider = actions.first(where: { $0 is any WordCompletionProviding }) else {
            return String(localized: "Word Completion")
        }
        return provider.displayTitle(using: presenter)
    }

    private var completionGroupIcon: ActionIcon {
        guard let provider = actions.first(where: { $0 is any WordCompletionProviding }) else {
            return .symbol("text.badge.plus")
        }
        return provider.displayIcon(using: presenter)
    }

    // MARK: - Completion Button

    @ViewBuilder
    private func completionButton(word: String, index: Int, isHovered: Bool) -> some View {
        let restForeground = PopupThemeModel.restForeground(for: effectiveTheme)
        let highlightInsets = PopupBarHighlightInsets.resolve(
            isText: true,
            leadingEdge: false,
            trailingEdge: index == cachedCompletions.count - 1
        )

        Button {
            onResult(.paste(word))
        } label: {
            Text(word)
                .font(.system(size: 15 * scale, weight: .regular))
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundColor(isHovered ? .white : restForeground)
                .frame(maxWidth: 177 * scale)
                .padding(.horizontal, 12.5 * scale)
                .offset(x: highlightInsets.contentOffset * scale)
                .frame(minWidth: buttonWidth, minHeight: barButtonHeight)
                .popupBarHighlight(isHovered ? PopupThemeModel.barHoverFill : .clear, scale: scale, isText: true, trailingEdge: index == cachedCompletions.count - 1, isHovered: isHovered, namespace: hoverHighlightNamespace, matchedID: barHoverMatchID)
                .overlay(alignment: .topTrailing) {
                    if !isStatic,
                       modeStore.keyboardNavigation.isActive,
                       modeStore.keyboardNavigation.isCommandHintsActive,
                       modeStore.keyboardNavigation.zone == .mainBar,
                       index < 9 {
                        KeyboardShortcutHintBadge(
                            digit: index + 1,
                            scale: scale,
                            isHovered: isHovered,
                            colorScheme: effectiveColorScheme
                        )
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(word)
        .popupHoverTarget(.completion(index))
        .onHover { isHovering in
            useLocalHoverFallback(for: .completion(index), isHovering: isHovering)
        }
    }

    // MARK: - Unified Action Button

    @ViewBuilder
    private func actionButton(action: any Action, index: Int, isHovered: Bool, isActiveParent: Bool = false, leadingEdge: Bool = false, trailingEdge: Bool = false, shortcutDigit: Int? = nil) -> some View {
        let isGroup = action.gesturePolicy.singleClick == .openSubActions || action.chrome.launchesAI
        PopupBarActionItemView(
            action: action,
            target: .action(index),
            presenter: presenter,
            inlineResult: modeStore.inlineResults[action.id],
            effectiveTheme: effectiveTheme,
            colorScheme: effectiveColorScheme,
            scale: scale,
            isHovered: isHovered,
            isActiveParent: isActiveParent,
            showsGroupIndicator: isGroup,
            isActiveGroup: modeStore.activeSubGroupID == action.id,
            subBarAbove: modeStore.subBarAbove,
            leadingEdge: leadingEdge,
            trailingEdge: trailingEdge,
            shortcutDigit: shortcutDigit,
            hoverNamespace: hoverHighlightNamespace,
            hoverMatchedID: barHoverMatchID,
            onTap: {
                switch action.gesturePolicy.singleClick {
                case .openSubActions:
                    // Group rows open scoped search palette on click; sub-bar opens on hover dwell
                    onCancelSubBarDwell?()
                    onEnteredScopedSearch?(action, hoverFrames[.action(index)])
                case .perform:
                    if action.chrome.launchesAI {
                        // AI Tools launcher opens scoped search palette on click; sub-bar opens on hover dwell
                        guard action.isEnabled(for: context) else { return }
                        onCancelSubBarDwell?()
                        onEnteredScopedSearch?(action, hoverFrames[.action(index)])
                    } else {
                        onCancelSubBarDwell?()
                        PopupActionExecution.perform(
                            action: action,
                            context: context,
                            inlineResults: modeStore.inlineResults,
                            sessionID: sessionID,
                            checksEnabled: false,
                            failureLogPrefix: "Action",
                            handlers: .init(
                                onResult: onResult,
                                onRunAI: { runAIAction($0) },
                                onRunLoadingAction: onRunLoadingAction,
                                onWillPerformAction: onWillPerformAction,
                                onActionPerformed: onActionPerformed,
                                onClickIntent: onClickIntent
                            )
                        )
                    }
                }
            },
            onHoverChange: { isHovering in
                useLocalHoverFallback(for: .action(index), isHovering: isHovering)
            }
        )
    }

    @ViewBuilder
    private func chevronButton(systemImage: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        // Each chevron has its own hover target, so none highlights another.
        let target: PopupHoverTarget = .chevron(systemImage)
        PopupBarChevronButton(
            systemImage: systemImage,
            target: target,
            label: label,
            effectiveTheme: effectiveTheme,
            scale: scale,
            leadingEdge: systemImage == "chevron.up" || systemImage == "chevron.down",
            trailingEdge: !showSearchAllActions && (systemImage == "chevron.right" || (systemImage == "chevron.left" && !hasRightChevron)),
            isHovered: hoveredTarget == target,
            hoverNamespace: hoverHighlightNamespace,
            hoverMatchedID: nil,
            action: action,
            onHoverChange: { isHovering in
                useLocalHoverFallback(for: target, isHovering: isHovering)
            }
        )
    }

    private var syncedNavigationPage: Int {
        if !isStatic,
           modeStore.keyboardNavigation.isActive,
           modeStore.keyboardNavigation.zone == .mainBar,
           modeStore.keyboardNavigation.mainBarPage != currentPage {
            return modeStore.keyboardNavigation.mainBarPage
        }
        return currentPage
    }

    private func publishNavigationContext(visiblePage: Int? = nil) {
        guard !isStatic else { return }
        let layout = PopupBarNavigationLayout.build(
            contextualActions: visibleContextualIslandActions,
            standardPages: pages,
            contextualIslandTrailing: contextualIslandTrailing,
            showsInlineCompletionChevron: showsInlineCompletionChevron,
            showSearchAllActions: showSearchAllActions,
            inCompletionMode: inCompletionMode,
            completions: cachedCompletions
        )
        onBarNavigationContextChanged?(layout, hoverFrames, visiblePage ?? currentPage)
    }

    private func syncKeyboardHighlight() {
        guard !isStatic, modeStore.mode == .actions else { return }
        let nav = modeStore.keyboardNavigation
        guard nav.isActive else { return }
        let desiredTarget: PopupHoverTarget? = (nav.zone == .mainBar) ? nav.mainBarTarget : nil
        if hoveredTarget != desiredTarget {
            hoveredTarget = desiredTarget
            reportHoveredAction(for: desiredTarget)
        }
        updateTooltip(for: desiredTarget)
    }

    private func updateHoveredTarget(for location: CGPoint?) {
        guard !isStatic, viewLifetime.isActive else { return }
        guard !morph.isAwaitingCommit else { return }
        let target = location.flatMap { point in
            hoverFrames.first(where: { $0.value.contains(point) })?.key
        }
        if modeStore.keyboardNavigation.isActive {
            guard let target else {
                // Keep keyboard focus highlight when pointer sits outside the bar or leaves without hitting another item.
                syncKeyboardHighlight()
                return
            }
            onPointerSelectedTarget?(target, currentPage)
            setHoveredTarget(target, location: location)
            return
        }
        setHoveredTarget(target, location: location)
    }

    /// Target transitions own dwell timing; repeated or stale exits must not restart or cancel another target's timer.
    private func setHoveredTarget(_ target: PopupHoverTarget?, location: CGPoint? = nil) {
        guard viewLifetime.isActive else { return }
        guard target != hoveredTarget else { return }
        let oldTarget = hoveredTarget
        hoveredTarget = target
        reportHoveredAction(for: target)

        if case .action(let index) = target, index < visibleBarActions.count {
            let action = visibleBarActions[index]
            let isGroup = action.gesturePolicy.singleClick == .openSubActions || action.chrome.launchesAI
            if isGroup, !morph.isMorphing {
                let frame = hoverFrames[.action(index)] ?? .zero
                let slotIndex = barSlotIndex(for: .action(index)) ?? index
                onRequestSubBarDwell?(action, slotIndex, frame)
            } else if case .action = oldTarget {
                onCancelSubBarDwell?()
            }
        } else if case .action = oldTarget {
            onCancelSubBarDwell?()
        }
    }

    private func queueSubBarDwellIfHoveringGroup() {
        guard modeStore.mode == .actions, !modeStore.isSubBarActive else { return }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard viewLifetime.isActive, !morph.isMorphing,
                      modeStore.mode == .actions, !modeStore.isSubBarActive else { return }
                scheduleSubBarDwellIfHoveringGroup()
            }
        }
    }

    private func scheduleSubBarDwellIfHoveringGroup() {
        guard case .action(let index) = hoveredTarget,
              index < visibleBarActions.count else { return }
        let action = visibleBarActions[index]
        let isGroup = action.gesturePolicy.singleClick == .openSubActions || action.chrome.launchesAI
        guard isGroup, let frame = hoverFrames[.action(index)] else { return }
        let slotIndex = barSlotIndex(for: .action(index)) ?? index
        onRequestSubBarDwell?(action, slotIndex, frame)
    }

    /// Left-to-right visual slot index across all main-bar controls (actions, pagination chevrons, and the search button).
    private func barSlotIndex(for target: PopupHoverTarget) -> Int? {
        guard !inCompletionMode else { return nil }
        let leadingChevronCount = showsInlineCompletionChevron ? 1 : 0
        let trailingChevronCount = (hasLeftChevron ? 1 : 0) + (hasRightChevron ? 1 : 0)
        let standardSlotCount = leadingChevronCount + pagedStandardActions.count + trailingChevronCount + (showSearchAllActions ? 1 : 0)
        let contextualSlotCount = visibleContextualIslandActions.count
        let standardStart = contextualIslandTrailing ? 0 : contextualSlotCount
        let contextualStart = contextualIslandTrailing ? standardSlotCount : 0

        switch target {
        case .action(let index):
            guard index >= 0, index < visibleBarActions.count else { return nil }
            if contextualIslandTrailing {
                if index < pagedStandardActions.count {
                    return standardStart + leadingChevronCount + index
                }
                return contextualStart + (index - pagedStandardActions.count)
            } else {
                if index < contextualSlotCount {
                    return contextualStart + index
                }
                return standardStart + leadingChevronCount + (index - contextualSlotCount)
            }
        case .chevron("chevron.down"):
            return showsInlineCompletionChevron ? standardStart : nil
        case .chevron("chevron.left"):
            return hasLeftChevron ? standardStart + leadingChevronCount + pagedStandardActions.count : nil
        case .chevron("chevron.right"):
            return hasRightChevron ? standardStart + leadingChevronCount + pagedStandardActions.count + (hasLeftChevron ? 1 : 0) : nil
        case .search:
            return showSearchAllActions ? standardStart + leadingChevronCount + pagedStandardActions.count + trailingChevronCount : nil
        default:
            return nil
        }
    }

    /// Reports the hovered target's action, target ID, and visual bar slot index upward for right-click and sub-bar neighbor tracking.
    private func reportHoveredAction(for target: PopupHoverTarget?) {
        guard let target else {
            onHoveredActionChanged?(nil, nil, nil)
            return
        }
        if inCompletionMode, case .completion(let index) = target, index < cachedCompletions.count {
            onHoveredActionChanged?(WordCompletionCandidateAction(word: cachedCompletions[index]), nil, nil)
            return
        }
        switch target {
        case .action(let index) where index < visibleBarActions.count:
            let action = visibleBarActions[index]
            onHoveredActionChanged?(action, action.id, barSlotIndex(for: target))
        case .search:
            onHoveredActionChanged?(nil, "bar.search", barSlotIndex(for: target))
        case .chevron(let glyph):
            if let slot = barSlotIndex(for: target) {
                onHoveredActionChanged?(nil, "bar.chevron.\(glyph)", slot)
            } else {
                onHoveredActionChanged?(nil, nil, nil)
            }
        default:
            onHoveredActionChanged?(nil, nil, nil)
        }
    }

    func useLocalHoverFallback(for target: PopupHoverTarget, isHovering: Bool) {
        PopupBarHover.useLocalFallback(
            for: target,
            isHovering: isHovering,
            isStatic: isStatic,
            usesGlobalMouseMonitoring: hoverState.usesGlobalMouseMonitoring,
            isKeyboardNavigationActive: modeStore.keyboardNavigation.isActive,
            hoverLocation: hoverState.location
        ) { target, hovering in
            if hovering {
                setHoveredTarget(target, location: hoverState.location)
            } else if hoveredTarget == target {
                setHoveredTarget(nil, location: hoverState.location)
            }
        }
    }

    // MARK: - Tooltip Management

    private func tooltipText(for target: PopupHoverTarget) -> String? {
        switch target {
        case .action(let index):
            guard index < visibleBarActions.count else { return nil }
            let action = visibleBarActions[index]
            if action.chrome.displayOnly, let value = modeStore.inlineResults[action.id] {
                return value.rawValue
            }
            return action.displayTitle(using: presenter)
        case .subAction:
            return nil
        case .search:
            return String(localized: "Search all actions")
        case .chevron(let glyph):
            switch glyph {
            case "chevron.left", "chevron.left.sub": return String(localized: "Previous page")
            case "chevron.right", "chevron.right.sub": return String(localized: "Next page")
            case "chevron.down": return String(localized: "Show completions")
            case "chevron.up": return String(localized: "Back to actions")
            default: return glyph
            }
        case .completion(let index):
            guard index < cachedCompletions.count else { return nil }
            return cachedCompletions[index]
        }
    }

    private func updateTooltip(for target: PopupHoverTarget?) {
        let resolved: (text: String, frame: CGRect)? = {
            guard !isStatic, modeStore.mode == .actions, let target,
                  let text = tooltipText(for: target), let targetFrame = hoverFrames[target] else { return nil }
            return (text, targetFrame)
        }()
        tooltipPresenter.update(
            text: resolved?.text,
            show: { [onShowTooltip, effectiveTheme, isDark = effectiveColorScheme == .dark] in
                guard let resolved else { return }
                onShowTooltip?(resolved.text, resolved.frame, effectiveTheme, isDark)
            },
            hide: { [onHideTooltip] in
                onHideTooltip?()
            }
        )
    }
}

/// Synthetic group row for contextual Word Completion. Its children are the current suggestions,
/// so hover and click use the same sub-bar and scoped-search paths as every other group.
private struct WordCompletionGroupAction: Action, SubActionProviding {
    let words: [String]
    let title: String
    let icon: ActionIcon

    var id: String { "builtin.completionGroup" }
    var chrome: ActionChrome {
        ActionChrome(
            badge: .none,
            rowStyle: .standard,
            popupBehavior: .showSubActions,
            source: .builtin,
            requiresLiveSelection: true
        )
    }

    @MainActor
    func isEnabled(for context: ActionContext) -> Bool { !words.isEmpty }

    @MainActor
    func perform(_ context: ActionContext) async throws -> ActionResult { .none }

    @MainActor
    func subActions(in catalog: [any Action]) -> [any Action] {
        words.map { WordCompletionCandidateAction(word: $0) }
    }
}

/// Synthetic action for an inline word completion, so right-click force-copy delivers it like other bar items.
private struct WordCompletionCandidateAction: Action {
    let word: String
    var id: String { "builtin.completion.\(word)" }
    var title: String { word }
    var icon: ActionIcon { .text(word) }
    var chrome: ActionChrome {
        ActionChrome(badge: .none, rowStyle: .standard, popupBehavior: .perform, source: .builtin, requiresLiveSelection: true)
    }

    @MainActor
    func isEnabled(for context: ActionContext) -> Bool { true }

    @MainActor
    func perform(_ context: ActionContext) async throws -> ActionResult {
        return .paste(word)
    }
}
