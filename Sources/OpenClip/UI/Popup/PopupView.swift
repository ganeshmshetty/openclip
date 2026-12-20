// PopupView.swift
// OpenClip
//
// Main floating action bar popup: actions, transform menus, inline completions, the action-search
// palette, and the AI result card (ResultCardView replaces the bar in content mode).
import SwiftUI
import AppKit
import CoreGraphics
import Core
import SDWebImageSwiftUI

// MARK: - Popup View

@MainActor
public struct PopupView: View {
    public let actions: [any Action]
    public let allActions: [any Action]
    public let context: ActionContext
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
    /// Sets the horizontal anchor mode and optional pre-expand target panel width before pagination.
    /// Returns `true` when the panel bounds or alignment changed and SwiftUI should start the spring on the next run-loop tick.
    public let onPaginationAnchor: (@MainActor (PopupPanel.HorizontalAnchor, CGFloat?) -> Bool)?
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
    @State private var pageDirection: Int = 1
    @State private var pageFlipGeneration: Int = 0
    /// Deliberately not `@ObservedObject`: `location` publishes on every mouse move. Subscribing only to
    /// `hoverState.$location` keeps `hoveredTarget` changing only when the hit-test result changes.
    private let hoverState: PopupHoverState
    /// Resolves customized action titles and icons; composition-injected.
    private let presenter: any ActionPresenting
    /// Mode this bar observes; the static preview passes a throwaway store.
    @ObservedObject private var modeStore: PopupModeStore
    /// Requests entering/leaving search mode; the controller owns the key-window changes.
    private let onEnterSearch: @MainActor (CGRect?) -> Void
    private let onExitSearch: @MainActor () -> Void
    /// Popup session this view belongs to; stamped on streaming deliveries so stale chunks are dropped.
    private let sessionID: UUID
    /// Hands the streaming task to the controller so hide() cancels it immediately.
    private let registerStreamingTask: @MainActor (Task<Void, Never>?) -> Void
    @ObservedObject private var aiManager = AIServiceManager.shared
    @State private var hoveredTarget: PopupHoverTarget?
    @State private var hoverFrames: [PopupHoverTarget: CGRect] = [:]
    @State private var hoverSpaceWidth: CGFloat = 0
    @State private var hoverSpaceMinX: CGFloat? = nil
    @State private var isShowingCompletions: Bool
    @State private var isProcessingAI: Bool = false
    @State private var aiTask: Task<Void, Never>? = nil
    /// Captured once per show, never re-read from the mouse, to avoid jitter.
    @State private var aiCardAboveBar: Bool = false
    /// Computed once per show and cached, so NSSpellChecker never runs inside `body`.
    @State private var cachedCompletions: [String]
    @State private var tooltipPresenter = TooltipPresenter()

    private var scale: CGFloat { PopupMetrics.scaleMultiplier(for: popupScale) }
    @Namespace private var hoverHighlightNamespace
    private var barHoverMatchID: String { "barHover-\(currentPage)" }

    private var buttonWidth: CGFloat { PopupMetrics.actionButtonWidth * scale }
    private var chevronWidth: CGFloat { PopupPageLayout.chevronWidth * scale }
    private var barButtonHeight: CGFloat { PopupMetrics.barButtonHeight * scale }
    private var cornerRadius: CGFloat { PopupMetrics.popupCornerRadius * scale }
    private var islandGap: CGFloat { PopupMetrics.splitIslandGap * scale }

    @MainActor
    public init(
        settingsStore: SettingsStore = DefaultSettingsStore.shared,
        actions: [any Action],
        allActions: [any Action]? = nil,
        context: ActionContext,
        screenWidth: CGFloat = NSScreen.main?.visibleFrame.width ?? 1440.0,
        initialAICardAboveBar: Bool = false,
        hoverState: PopupHoverState = .shared,
        presenter: any ActionPresenting = ActionCustomizationManager.shared,
        isStatic: Bool = false,
        modeStore: PopupModeStore = PopupModeStore(),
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
        onPaginationAnchor: (@MainActor (PopupPanel.HorizontalAnchor, CGFloat?) -> Bool)? = nil,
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
        self.actions = actions
        self.allActions = allActions ?? actions
        self.context = context
        self.onResult = onResult
        self.onContentSizeChange = onContentSizeChange
        self.onAIStateChange = onAIStateChange
        self.onAIResult = onAIResult
        self.onSubBarActiveChanged = onSubBarActiveChanged
        self.onRequestSubBarToggle = onRequestSubBarToggle
        self.onRequestSubBarDwell = onRequestSubBarDwell
        self.onCancelSubBarDwell = onCancelSubBarDwell
        self.onExitContent = onExitContent
        self.onDismissContent = onDismissContent ?? onExitContent
        self.onCardDrag = onCardDrag
        self.onResize = onResize
        self.onPinCard = onPinCard
        self.onCardEffect = onCardEffect
        self.onHoveredActionChanged = onHoveredActionChanged
        self.onBarNavigationContextChanged = onBarNavigationContextChanged
        self.onPointerSelectedTarget = onPointerSelectedTarget
        self.onEnteredScopedSearch = onEnteredScopedSearch
        self.onPaginationAnchor = onPaginationAnchor
        self.onActionPerformed = onActionPerformed
        self.onWillPerformAction = onWillPerformAction
        self.onRunLoadingAction = onRunLoadingAction
        self.onRunAI = onRunAI
        self.onRunAIPrompt = onRunAIPrompt
        self.onSaveAIPrompt = onSaveAIPrompt
        self.onFollowUp = onFollowUp
        self.onCancelFollowUp = onCancelFollowUp
        self.onStepVersion = onStepVersion
        self.onClickIntent = onClickIntent
        self.onShowTooltip = onShowTooltip
        self.onHideTooltip = onHideTooltip
        self.isStatic = isStatic
        self.screenWidth = screenWidth
        self.hoverState = hoverState
        self.presenter = presenter
        self.sessionID = sessionID
        self.registerStreamingTask = registerStreamingTask
        self._modeStore = ObservedObject(wrappedValue: modeStore)
        self.onEnterSearch = onEnterSearch
        self.onExitSearch = onExitSearch
        self._aiCardAboveBar = State(initialValue: initialAICardAboveBar)
        let presentation = CompletionDisplayMode(rawValue: settingsStore.get(.completionDisplayMode)) ?? .inline
        self._isShowingCompletions = State(initialValue: presentation.opensWithSuggestionsVisible)
        self._cachedCompletions = State(initialValue: Self.resolveCompletions(actions: actions, context: context))
    }

    @MainActor
    private static func resolveCompletions(actions: [any Action], context: ActionContext) -> [String] {
        guard let provider = actions.first(where: { $0 is any WordCompletionProviding }) as? any WordCompletionProviding,
              provider.isEnabled(for: context) else { return [] }
        return provider.fetchCompletions(for: context.selection.text.trimmingCharacters(in: .whitespacesAndNewlines))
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
    var displayActions: [any Action] {
        let resolver = SubActionResolver()
        let subActionIDs = Set(
            actions.flatMap { parent in
                resolver.subActions(of: parent, in: actions).map(\.id)
            }
        )
        return actions.filter { action in
            guard !ActionIdentity.isCompletionPseudoAction(action) else { return false }
            if action.chrome.popupBehavior == .showSubActions || action.chrome.launchesAI {
                return isStatic || !resolver.subActions(of: action, in: actions).isEmpty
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

    private var contextualIslandActions: [any Action] {
        guard let contextualCompletionAction else { return contextualActions }
        return [contextualCompletionAction] + contextualActions
    }

    /// Suggested actions are only shown on the first page; paginating away hides the contextual island.
    private var visibleContextualIslandActions: [any Action] {
        currentPage == 0 ? contextualIslandActions : []
    }

    /// Remaining non-contextual actions shown in the standard actions island.
    private var standardActions: [any Action] {
        if contextualActions.isEmpty {
            return displayActions
        }
        return displayActions.filter { action in
            (!isStatic && disabledContextualIDs.contains(action.id)) || !action.isContextual
        }
    }

    private var pages: [[any Action]] {
        let leadingWidth = showsInlineCompletionChevron ? (chevronWidth) : 0
        let trailingWidth = showSearchAllActions ? buttonWidth : 0
        // Reads `inlineResults` so a preview landing re-packs the page at the button's real width.
        return PopupPageLayout.computePages(
            actions: standardActions,
            inlineResults: modeStore.inlineResults,
            leadingWidth: leadingWidth,
            trailingWidth: trailingWidth,
            // The contextual island has its own width and does not consume main-bar slots.
            maxBudget: maxBarBudget,
            maxItemsPerPage: max(2, min(24, pageSize)),
            scale: scale,
            presenter: presenter
        )
    }

    private var totalPages: Int {
        max(1, pages.count)
    }

    private var pagedStandardActions: [any Action] {
        let p = pages
        let clamped = max(0, min(currentPage, p.count - 1))
        guard clamped < p.count else { return [] }
        return p[clamped]
    }

    private func expectedPanelWidth(forPage pageIndex: Int) -> CGFloat? {
        let p = pages
        guard p.indices.contains(pageIndex) else { return nil }
        let standardWidth = PopupPageLayout.measuredBarWidth(
            actions: p[pageIndex],
            inlineResults: modeStore.inlineResults,
            hasLeftChevron: pageIndex > 0,
            hasRightChevron: pageIndex < p.count - 1,
            leadingWidth: showsInlineCompletionChevron ? chevronWidth : 0,
            trailingWidth: showSearchAllActions ? buttonWidth : 0,
            scale: scale,
            presenter: presenter
        )
        var totalContentWidth = standardWidth
        let contextual = pageIndex == 0 ? contextualIslandActions : []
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
        // Include a 64pt safety cushion above glyph estimates so the panel never has to grow mid-spring.
        return totalContentWidth + 2 * PopupMetrics.popupShadowInset + 64 * scale
    }

    private func transitionMainBarPage(
        to targetPage: Int,
        anchor: PopupPanel.HorizontalAnchor,
        direction explicitDirection: Int? = nil
    ) {
        let clamped = max(0, min(targetPage, totalPages - 1))
        guard clamped != currentPage else { return }
        pageDirection = explicitDirection ?? (clamped > currentPage ? 1 : -1)
        pageFlipGeneration += 1
        let generation = pageFlipGeneration
        let performFlip = {
            guard generation == pageFlipGeneration else { return }
            tooltipPresenter.reset { onHideTooltip?() }
            withAnimation(PopupMetrics.pageSpring) {
                currentPage = clamped
            }
        }
        let didPreExpand = onPaginationAnchor?(anchor, expectedPanelWidth(forPage: clamped)) ?? false
        if didPreExpand {
            // Wait one run-loop tick so CoreAnimation commits the non-animated NSHostingView
            // bounds expansion before SwiftUI opens the transition transaction.
            DispatchQueue.main.async(execute: performFlip)
        } else {
            performFlip()
        }
    }

    private func stepMainBarPage(by delta: Int) {
        guard !isStatic, delta != 0 else { return }
        let target = PopupPageLayout.steppedPage(currentPage: currentPage, delta: delta, pageCount: totalPages)
        guard target != currentPage else { return }
        transitionMainBarPage(to: target, anchor: modeStore.paginationHorizontalAnchor, direction: delta > 0 ? 1 : -1)
    }

    /// True when the contextual island is drawn after (to the right of) the standard island.
    private var contextualIslandTrailing: Bool {
        let position = ContextualPillPosition(rawValue: contextualPillPosition) ?? .auto
        return position.isTrailing(for: PopupBarAlignment(rawValue: popupAlignment) ?? .left)
    }

    /// Bar actions in left-to-right order; `.action(index)` hover targets index into this list.
    private var visibleBarActions: [any Action] {
        contextualIslandTrailing ? pagedStandardActions + visibleContextualIslandActions : visibleContextualIslandActions + pagedStandardActions
    }

    private var hasLeftChevron: Bool { currentPage > 0 }
    private var hasRightChevron: Bool { currentPage < totalPages - 1 }

    private func reportContentSize(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        onContentSizeChange?(size)
        if modeStore.keyboardNavigation.isActive {
            updateTooltip(for: hoveredTarget)
        }
    }

    public var body: some View {
        barContent
            // Transparent ring hosting the drop shadow. Must equal PopupMetrics.popupShadowInset, which
            // PopupPanel excludes from hit-testing so shadow clicks fall through.
            .padding(PopupMetrics.popupShadowInset)
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { MainActor.assumeIsolated { reportContentSize(proxy.size) } }
                        .onChange(of: proxy.size) { _, size in
                            MainActor.assumeIsolated { reportContentSize(size) }
                        }
                }
            )
            .popupHoverSpace()
            .frame(
                maxWidth: (!isStatic && modeStore.mode == .actions) ? .infinity : nil,
                alignment: modeStore.paginationHorizontalAnchor.swiftUIAlignment
            )
            .coordinateSpace(name: "popupPanelSpace")
            .animation(nil, value: modeStore.paginationHorizontalAnchor)
            .onPreferenceChange(PopupHoverFramePreferenceKey.self) { snapshot in
                MainActor.assumeIsolated {
                    let framesChanged = snapshot.frames != hoverFrames
                        || snapshot.spaceWidth != hoverSpaceWidth
                        || snapshot.spaceMinX != hoverSpaceMinX
                    hoverFrames = snapshot.frames
                    hoverSpaceWidth = snapshot.spaceWidth
                    hoverSpaceMinX = snapshot.spaceMinX
                    updateHoveredTarget(for: hoverState.location, allowPointerOverride: false)
                    publishNavigationContext(visiblePage: syncedNavigationPage)
                    if modeStore.keyboardNavigation.isActive || (framesChanged && tooltipPresenter.isHot && hoveredTarget != nil) {
                        updateTooltip(for: hoveredTarget)
                    }
                }
            }
            .onAppear {
                let targetPage = syncedNavigationPage
                if targetPage != currentPage {
                    currentPage = targetPage
                }
                publishNavigationContext(visiblePage: targetPage)
                syncKeyboardHighlight()
            }
            .onReceive(hoverState.$location) { location in
                updateHoveredTarget(for: location, allowPointerOverride: true)
            }
            .onChange(of: modeStore.paginationHorizontalAnchor) { _, _ in
                updateHoveredTarget(for: hoverState.location, allowPointerOverride: false)
            }
            .onChange(of: modeStore.keyboardNavigation) { _, nav in
                guard !isStatic else { return }
                if nav.isActive && nav.mainBarPage != currentPage {
                    transitionMainBarPage(to: nav.mainBarPage, anchor: modeStore.paginationHorizontalAnchor)
                }
                syncKeyboardHighlight()
            }
            .onChange(of: modeStore.pageStepRequest) { _, request in
                guard let request, request.surface == .mainBar else { return }
                stepMainBarPage(by: request.delta)
            }
            .onChange(of: modeStore.completionToggleRequest) { _, request in
                guard !isStatic, let request, hasCompletions else { return }
                guard isShowingCompletions != request.show else { return }
                _ = onPaginationAnchor?(.left, nil)
                isShowingCompletions = request.show
            }
            .onChange(of: inCompletionMode) { _, _ in
                publishNavigationContext(visiblePage: syncedNavigationPage)
            }
            .onChange(of: currentPage) { _, _ in
                guard !isStatic else { return }
                publishNavigationContext()
                if modeStore.keyboardNavigation.isActive {
                    updateTooltip(for: hoveredTarget)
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

    private var modeTransition: AnyTransition {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            return .opacity
        }
        return .opacity.combined(with: .scale(scale: 0.96))
    }

    @ViewBuilder
    private var barContent: some View {
        if modeStore.mode == .content {
            resultCard
                .transition(modeTransition)
        } else if modeStore.mode == .search {
            searchCard
        } else {
            mainBarStyled
                .transition(modeTransition)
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
                onFollowUp: onFollowUp,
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
                    .allowsHitTesting(currentPage == 0)
                    .transformPreference(PopupHoverFramePreferenceKey.self) { snapshot in
                        if currentPage != 0 {
                            snapshot.frames.removeAll()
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
        ActionCoordinator.shared.searchCatalog(for: context)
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
                    let expectedWidth = collapsing ? expectedPanelWidth(forPage: currentPage) : nil
                    _ = onPaginationAnchor?(.left, expectedWidth)
                    withAnimation(PopupMetrics.pageSpring) {
                        isShowingCompletions = !collapsing
                    }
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

                if hasLeftChevron || hasRightChevron {
                    paginationChevrons
                        .transition(.identity)
                }

                // Command glyph sits outside the paged actions, so it stays at the far right on every page.
                if showSearchAllActions {
                    let isHovered = hoveredTarget == .search
                    let affordanceForeground: Color = isHovered ? .white : PopupThemeModel.restForeground(for: effectiveTheme)
                    Button {
                        onEnterSearch(panelFrame(for: .search))
                    } label: {
                        Image(systemName: "command")
                            .font(.system(size: 15 * scale, weight: .regular))
                            .foregroundColor(affordanceForeground)
                            .frame(width: buttonWidth, height: barButtonHeight)
                            .popupBarHighlight(isHovered ? PopupThemeModel.barHoverFill : .clear, scale: scale, trailingEdge: true, isHovered: isHovered, namespace: hoverHighlightNamespace, matchedID: nil)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Search all actions")
                    .popupHoverTarget(.search)
                    .onHover { isHovering in
                        useLocalHoverFallback(for: .search, isHovering: isHovering)
                    }
                    .transition(.identity)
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

    /// Keeps the trailing chevron mounted with a single structural identity so it stays fixed beside the
    /// command button during page-width morphs; on middle pages of 3+ page bars the extra `<` fades in place.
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
            if showsSecondaryLeft {
                chevronButton(systemImage: "chevron.left", label: "Previous page") {
                    transitionMainBarPage(to: currentPage - 1, anchor: .right)
                }
                .padding(.trailing, chevronWidth)
                .allowsHitTesting(showsSecondaryLeft)
                .transformPreference(PopupHoverFramePreferenceKey.self) { snapshot in
                    if !showsSecondaryLeft {
                        snapshot.frames.removeAll()
                    }
                }
                .transition(.opacity)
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
        let restForeground = PopupThemeModel.restForeground(for: effectiveTheme)

        let backgroundColor: Color = {
            if action.chrome.displayOnly {
                return Color.clear
            }
            if isHovered {
                return PopupThemeModel.barHoverFill
            } else if isActiveParent {
                return effectiveColorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08)
            } else {
                return Color.clear
            }
        }()

        let foregroundColor: Color = (isHovered && !action.chrome.displayOnly) ? .white : restForeground

        let isGroup = action.gesturePolicy.singleClick == .openSubActions || action.chrome.launchesAI
        let subBarAbove = modeStore.subBarAbove
        let barDisplay = action.barDisplay(using: presenter)
        let resolvedIcon = action.displayIcon(using: presenter)
        let resolvedTitle = action.displayTitle(using: presenter)
        let isPillLabel = PopupBarActionLabel.isWidePill(icon: resolvedIcon, title: resolvedTitle, display: barDisplay)
        let iconHighlightInsets = PopupBarHighlightInsets.resolve(
            isText: isPillLabel,
            leadingEdge: leadingEdge,
            trailingEdge: trailingEdge
        )
        let inlineHighlightInsets = PopupBarHighlightInsets.resolve(
            isText: true,
            leadingEdge: leadingEdge,
            trailingEdge: trailingEdge
        )

        let labelView = Group {
            if action.chrome.isInlineResult, let resolved = modeStore.inlineResults[action.id] {
                InlineResultLabel(
                    value: resolved,
                    surface: .bar,
                    scale: scale,
                    foreground: foregroundColor
                )
                    .padding(.horizontal, PopupMetrics.inlineResultHorizontalPadding * scale)
                    .offset(x: inlineHighlightInsets.contentOffset * scale)
                    .frame(minWidth: buttonWidth, minHeight: barButtonHeight)
                    .popupBarHighlight(backgroundColor, scale: scale, isText: true, leadingEdge: leadingEdge, trailingEdge: trailingEdge, isHovered: isHovered, namespace: hoverHighlightNamespace, matchedID: barHoverMatchID)
                    .transition(.opacity)
            } else {
                PopupBarActionLabel(
                    icon: resolvedIcon,
                    title: resolvedTitle,
                    display: barDisplay,
                    scale: scale,
                    textHorizontalPadding: 7.0
                )
                    .foregroundColor(foregroundColor)
                    .offset(x: iconHighlightInsets.contentOffset * scale)
                    .frame(minWidth: buttonWidth, minHeight: barButtonHeight)
                    .popupBarHighlight(backgroundColor, scale: scale, isText: isPillLabel, leadingEdge: leadingEdge, trailingEdge: trailingEdge, isHovered: isHovered, namespace: hoverHighlightNamespace, matchedID: barHoverMatchID)
                    .overlay(alignment: subBarAbove ? .top : .bottom) {
                        // Triangle shows only while the sub-bar is closed and the button isn't hovered.
                        if isGroup && !isHovered && modeStore.activeSubGroupID != action.id {
                            GroupIndicatorTriangle(pointingUp: subBarAbove)
                                .fill(foregroundColor.opacity(0.65))
                                .frame(width: 4.6 * scale, height: 2.9 * scale)
                                .padding(subBarAbove ? .top : .bottom, 2.1 * scale)
                        }
                    }
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .topTrailing) {
            if let shortcutDigit, !action.chrome.displayOnly {
                KeyboardShortcutHintBadge(
                    digit: shortcutDigit,
                    scale: scale,
                    isHovered: isHovered,
                    colorScheme: effectiveColorScheme
                )
            }
        }
        .contentShape(Rectangle())

        Group {
            switch action.gesturePolicy.singleClick {
            case .openSubActions:
                // Group rows open scoped search palette on click; sub-bar opens on hover dwell
                Button {
                    onCancelSubBarDwell?()
                    onEnteredScopedSearch?(action, panelFrame(for: .action(index)))
                } label: {
                    labelView
                }
                    .buttonStyle(.plain)
                    .accessibilityLabel({
                        let title = action.displayTitle(using: presenter)
                        if action.chrome.isInlineResult, let resolved = modeStore.inlineResults[action.id] {
                            return InlineResultLayout.accessibilityLabel(
                                title: title,
                                value: resolved,
                                displayOnly: action.chrome.displayOnly
                            )
                        }
                        return title
                    }())
                    .popupHoverTarget(.action(index))
                .onHover { isHovering in
                    useLocalHoverFallback(for: .action(index), isHovering: isHovering)
                }
            case .perform:
                if action.chrome.launchesAI {
                    // AI Tools launcher opens scoped search palette on click; sub-bar opens on hover dwell
                    Button {
                        guard action.isEnabled(for: context) else { return }
                        onCancelSubBarDwell?()
                        onEnteredScopedSearch?(action, panelFrame(for: .action(index)))
                    } label: {
                        labelView
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(action.displayTitle(using: presenter))
                    .popupHoverTarget(.action(index))
                    .onHover { isHovering in
                        useLocalHoverFallback(for: .action(index), isHovering: isHovering)
                    }
                } else {
                    // Leaf actions use their existing execution flow.
                    Button {
                        onCancelSubBarDwell?()
                        // Informational items never execute, deliver, record usage, or dismiss.
                        guard !action.chrome.displayOnly else { return }
                        if ActionIdentity.isAIPreset(action) {
                            runAIAction(action.id)
                            return
                        }
                        // Capture the click intent synchronously so the perform context and delivery snapshot agree.
                        let clickIntent = onClickIntent()
                        if action.chrome.showsLoading {
                            onRunLoadingAction?(action, clickIntent)
                            return
                        }
                        guard onWillPerformAction?(action, clickIntent) ?? true else { return }
                        onActionPerformed?(action.id)
                        if action.chrome.isInlineResult {
                            if let resolved = modeStore.inlineResults[action.id] {
                                onResult(resolved.inlineActionResult)
                                return
                            }
                            // Reuse/join the bounded evaluation, never the unrestricted perform path.
                            Task { @MainActor in
                                if let result = await InlineResultActivation.invoke(
                                    action: action,
                                    context: context,
                                    sessionID: sessionID
                                ) {
                                    onResult(result)
                                }
                            }
                            return
                        }
                        Task {
                            do {
                                let match = action.matchInfo(for: context)
                                let performContext = ActionContext(
                                    selection: context.selection,
                                    modifiers: context.modifiers,
                                    isSecondaryClick: clickIntent == .secondary,
                                    match: match
                                )
                                let result = try await action.perform(performContext)
                                onResult(result)
                            } catch {
                                Log.presentation.error("Action failed (id \(action.id, privacy: .public)): \(error.localizedDescription)")
                                onResult(.toast(StatusFeedback(error: error)))
                            }
                        }
                    } label: {
                        labelView
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel({
                        let title = action.displayTitle(using: presenter)
                        if action.chrome.isInlineResult, let resolved = modeStore.inlineResults[action.id] {
                            return InlineResultLayout.accessibilityLabel(
                                title: title,
                                value: resolved,
                                displayOnly: action.chrome.displayOnly
                            )
                        }
                        return title
                    }())
                    .popupHoverTarget(.action(index))
                    .onHover { isHovering in
                        useLocalHoverFallback(for: .action(index), isHovering: isHovering)
                    }
                }
            }
        }
        .animation(PopupMetrics.inlineSpring, value: modeStore.inlineResults[action.id])
    }

    @ViewBuilder
    private func chevronButton(systemImage: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        // Each chevron has its own hover target, so none highlights another.
        let target: PopupHoverTarget = .chevron(systemImage)
        let isHovered = hoveredTarget == target
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 14 * scale, weight: .medium))
                .contentTransition(.identity)
                .animation(nil, value: systemImage)
                .foregroundColor(isHovered ? .white : PopupThemeModel.restForeground(for: effectiveTheme))
                .frame(width: chevronWidth, height: barButtonHeight)
                .popupBarHighlight(isHovered ? PopupThemeModel.barHoverFill : .clear, scale: scale, leadingEdge: systemImage == "chevron.up" || systemImage == "chevron.down", trailingEdge: !showSearchAllActions && (systemImage == "chevron.right" || (systemImage == "chevron.left" && !hasRightChevron)), isHovered: isHovered, namespace: hoverHighlightNamespace, matchedID: nil)
                .contentShape(Rectangle())
                // Isolate the parent HStack's animated position from the inner `.animation(nil, value: systemImage)`
                // so the glyph swaps immediately without stripping the spring from the button's frame.
                .geometryGroup()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .popupHoverTarget(target)
        .onHover { isHovering in
            useLocalHoverFallback(for: target, isHovering: isHovering)
        }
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

    /// Horizontal offset of the bar-local `popupHoverSpace` inside the hosting `contentView`.
    private var barOriginX: CGFloat {
        guard !isStatic, modeStore.mode == .actions else { return 0 }
        if let hoverSpaceMinX {
            return max(0, hoverSpaceMinX)
        }
        return modeStore.paginationHorizontalAnchor.barOriginX(
            panelWidth: hoverState.boundsWidth,
            contentWidth: hoverSpaceWidth
        )
    }

    /// Converts a bar-local button frame to `contentView` coordinates for screen-space anchoring.
    private func panelFrame(for target: PopupHoverTarget) -> CGRect? {
        hoverFrames[target]?.offsetBy(dx: barOriginX, dy: 0)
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
        let originX = barOriginX
        let panelFrames = originX == 0 ? hoverFrames : hoverFrames.mapValues { $0.offsetBy(dx: originX, dy: 0) }
        onBarNavigationContextChanged?(layout, panelFrames, visiblePage ?? currentPage)
    }

    private func syncKeyboardHighlight() {
        guard !isStatic, modeStore.mode == .actions else { return }
        let nav = modeStore.keyboardNavigation
        guard nav.isActive else { return }
        let originX = barOriginX
        let pointerTarget = hoverState.location.flatMap { point -> PopupHoverTarget? in
            let localPoint = CGPoint(x: point.x - originX, y: point.y)
            return hoverFrames.first(where: { $0.value.contains(localPoint) })?.key
        }
        if let pointerTarget {
            switch pointerTarget {
            case .chevron, .search:
                if hoveredTarget != pointerTarget {
                    hoveredTarget = pointerTarget
                }
                return
            case .action, .subAction, .completion:
                break
            }
        }
        let desiredTarget: PopupHoverTarget? = (nav.zone == .mainBar) ? nav.mainBarTarget : nil
        if hoveredTarget != desiredTarget {
            hoveredTarget = desiredTarget
            reportHoveredAction(for: desiredTarget)
        }
        updateTooltip(for: desiredTarget)
    }

    private func updateHoveredTarget(for location: CGPoint?, allowPointerOverride: Bool = true) {
        guard !isStatic else { return }
        let originX = barOriginX
        let target = location.flatMap { point -> PopupHoverTarget? in
            let localPoint = CGPoint(x: point.x - originX, y: point.y)
            return hoverFrames.first(where: { $0.value.contains(localPoint) })?.key
        }
        if modeStore.keyboardNavigation.isActive {
            if let target {
                switch target {
                case .chevron, .search:
                    // Keep hover on pagination/search chrome directly under the pointer instead of snapping back to keyboard focus.
                    setHoveredTarget(target)
                    return
                case .action, .subAction, .completion:
                    guard allowPointerOverride else {
                        syncKeyboardHighlight()
                        return
                    }
                    onPointerSelectedTarget?(target, currentPage)
                    setHoveredTarget(target)
                    return
                }
            }
            // Keep keyboard focus highlight when layout shifts or pointer sits outside the bar.
            syncKeyboardHighlight()
            return
        }
        setHoveredTarget(target)
    }

    /// Target transitions own dwell timing; repeated or stale exits must not restart or cancel another target's timer.
    private func setHoveredTarget(_ target: PopupHoverTarget?) {
        guard target != hoveredTarget else { return }
        let oldTarget = hoveredTarget
        hoveredTarget = target
        reportHoveredAction(for: target)

        if case .action(let index) = target, index < visibleBarActions.count {
            let action = visibleBarActions[index]
            let isGroup = action.gesturePolicy.singleClick == .openSubActions || action.chrome.launchesAI
            if isGroup {
                let frame = panelFrame(for: .action(index)) ?? .zero
                let slotIndex = barSlotIndex(for: .action(index)) ?? index
                onRequestSubBarDwell?(action, slotIndex, frame)
            } else if case .action = oldTarget {
                onCancelSubBarDwell?()
            }
        } else if case .action = oldTarget {
            onCancelSubBarDwell?()
        }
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
        // The location-driven path owns highlights and dwell; SwiftUI can emit a spurious exit during relayout.
        guard !isStatic, !hoverState.usesGlobalMouseMonitoring else { return }
        if modeStore.keyboardNavigation.isActive, hoverState.location == nil { return }
        if isHovering {
            setHoveredTarget(target)
        } else if hoveredTarget == target {
            setHoveredTarget(nil)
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
        case .chevron:
            return nil
        case .completion(let index):
            guard index < cachedCompletions.count else { return nil }
            return cachedCompletions[index]
        }
    }

    private func updateTooltip(for target: PopupHoverTarget?) {
        let text: String? = {
            guard !isStatic, modeStore.mode == .actions, let target else { return nil }
            return tooltipText(for: target)
        }()
        tooltipPresenter.update(
            text: text,
            show: { [onShowTooltip, effectiveTheme, isDark = effectiveColorScheme == .dark] in
                guard !isStatic, modeStore.mode == .actions, let target,
                      let text = tooltipText(for: target),
                      let targetFrame = panelFrame(for: target) else { return }
                onShowTooltip?(text, targetFrame, effectiveTheme, isDark)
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

/// A compact custom triangle shape used as a subtle group sub-bar indicator.
private struct GroupIndicatorTriangle: Shape {
    var pointingUp: Bool = false

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if pointingUp {
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        } else {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        }
        path.closeSubpath()
        return path
    }
}
