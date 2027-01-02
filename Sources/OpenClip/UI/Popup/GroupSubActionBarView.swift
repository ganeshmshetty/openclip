// GroupSubActionBarView.swift
// OpenClip
//
// Horizontal sub-bar for a group action's children, styled and sized like the main bar, with pagination.
import SwiftUI
import Core

@MainActor
public struct GroupSubActionBarView: View {
    public let subActions: [any Action]
    public let onResult: @MainActor (ActionResult) -> Void
    public let onRunAI: @MainActor (String) -> Void
    public let onRunLoadingAction: @MainActor (any Action, ActionResultDelivery.ClickIntent) -> Void
    public let onWillPerformAction: @MainActor (any Action, ActionResultDelivery.ClickIntent) -> Bool
    public let onActionPerformed: @MainActor (String) -> Void
    public let onClickIntent: @MainActor () -> ActionResultDelivery.ClickIntent
    public let onHoverTarget: @MainActor (PopupHoverTarget, Bool) -> Void
    public let onPaginationAnchor: (@MainActor (PopupPanel.HorizontalAnchor) -> Void)?
    public let context: ActionContext
    public let presenter: any ActionPresenting
    public let effectiveTheme: String
    public let hoveredTarget: PopupHoverTarget?
    public let scale: CGFloat
    @Environment(\.colorScheme) private var effectiveColorScheme
    @Binding public var currentPage: Int
    private let externalPageDirection: Binding<Int>?
    @State private var localPageDirection: Int = 1
    private let hoverState: SubBarHoverState
    /// Inline children show computed text in place of their icon, as on the main bar.
    @ObservedObject private var modeStore: PopupModeStore
    private let morph: FloatingBarMorph

    @Setting(SettingKey.popupPageSize) private var pageSize

    @Namespace private var hoverHighlightNamespace

    private var cornerRadius: CGFloat { PopupMetrics.popupCornerRadius * scale }
    private var chevronWidth: CGFloat { PopupPageLayout.chevronWidth * scale }
    private var barButtonHeight: CGFloat { PopupMetrics.barButtonHeight * scale }

    public let screenWidth: CGFloat?

    public init(
        settingsStore: SettingsStore = DefaultSettingsStore.shared,
        subActions: [any Action],
        currentPage: Binding<Int>,
        pageDirection: Binding<Int>? = nil,
        hoverState: SubBarHoverState = .shared,
        modeStore: PopupModeStore = PopupModeStore(),
        morph: FloatingBarMorph = .detached,
        onResult: @escaping @MainActor (ActionResult) -> Void,
        onRunAI: @escaping @MainActor (String) -> Void,
        onRunLoadingAction: @escaping @MainActor (any Action, ActionResultDelivery.ClickIntent) -> Void,
        onWillPerformAction: @escaping @MainActor (any Action, ActionResultDelivery.ClickIntent) -> Bool,
        onActionPerformed: @escaping @MainActor (String) -> Void,
        onClickIntent: @escaping @MainActor () -> ActionResultDelivery.ClickIntent,
        onHoverTarget: @escaping @MainActor (PopupHoverTarget, Bool) -> Void = { _, _ in },
        onPaginationAnchor: (@MainActor (PopupPanel.HorizontalAnchor) -> Void)? = nil,
        context: ActionContext,
        presenter: any ActionPresenting,
        effectiveTheme: String,
        hoveredTarget: PopupHoverTarget?,
        scale: CGFloat,
        screenWidth: CGFloat? = nil
    ) {
        _pageSize = Setting(SettingKey.popupPageSize, store: settingsStore)
        self.subActions = subActions
        self._currentPage = currentPage
        self.externalPageDirection = pageDirection
        self.hoverState = hoverState
        self._modeStore = ObservedObject(wrappedValue: modeStore)
        self.morph = morph
        self.onResult = onResult
        self.onRunAI = onRunAI
        self.onRunLoadingAction = onRunLoadingAction
        self.onWillPerformAction = onWillPerformAction
        self.onActionPerformed = onActionPerformed
        self.onClickIntent = onClickIntent
        self.onHoverTarget = onHoverTarget
        self.onPaginationAnchor = onPaginationAnchor
        self.context = context
        self.presenter = presenter
        self.effectiveTheme = effectiveTheme
        self.hoveredTarget = hoveredTarget
        self.scale = scale
        self.screenWidth = screenWidth
    }

    static let textHorizontalPadding: CGFloat = 11.5

    // MARK: - Width-Budgeted Pagination helpers

    public static func computePages(
        actions: [any Action],
        inlineResults: [String: InlineResultValue] = [:],
        maxBudget: CGFloat,
        scale: CGFloat = 1.0,
        presenter: any ActionPresenting = ActionCustomizationManager.shared
    ) -> [[any Action]] {
        PopupPageLayout.computePages(
            actions: actions,
            inlineResults: inlineResults,
            leadingWidth: 0,
            trailingWidth: 0,
            maxBudget: maxBudget,
            scale: scale,
            textHorizontalPadding: textHorizontalPadding,
            presenter: presenter
        )
    }

    public static func totalPages(actionCount: Int, pageSize: Int) -> Int {
        max(1, Int(ceil(Double(actionCount) / Double(max(1, pageSize)))))
    }

    public static func resolvePages(
        actions: [any Action],
        inlineResults: [String: InlineResultValue],
        screenWidth: CGFloat?,
        scale: CGFloat,
        pageSize: Int,
        presenter: any ActionPresenting
    ) -> [[any Action]] {
        let budget = (screenWidth ?? NSScreen.main?.visibleFrame.width ?? 1440.0) * PopupMetrics.maxScreenFraction
            - 2 * PopupMetrics.subBarEndInset * scale
        return PopupPageLayout.computePages(
            actions: actions,
            inlineResults: inlineResults,
            leadingWidth: 0,
            trailingWidth: 0,
            maxBudget: budget,
            maxItemsPerPage: max(2, min(24, pageSize)),
            scale: scale,
            textHorizontalPadding: textHorizontalPadding,
            presenter: presenter
        )
    }

    static func expectedCardWidth(
        pages: [[any Action]],
        pageIndex: Int,
        inlineResults: [String: InlineResultValue],
        scale: CGFloat,
        presenter: any ActionPresenting
    ) -> CGFloat? {
        guard pages.indices.contains(pageIndex) else { return nil }
        let endInset = PopupMetrics.subBarEndInset * scale
        return PopupPageLayout.measuredBarWidth(
            actions: pages[pageIndex],
            inlineResults: inlineResults,
            hasLeftChevron: pageIndex > 0,
            hasRightChevron: pageIndex < pages.count - 1,
            leadingWidth: endInset,
            trailingWidth: endInset,
            scale: scale,
            textHorizontalPadding: textHorizontalPadding,
            presenter: presenter
        )
    }

    private var pages: [[any Action]] {
        // Reading `modeStore.inlineResults` makes this re-evaluate when previews land.
        Self.resolvePages(
            actions: subActions,
            inlineResults: modeStore.inlineResults,
            screenWidth: screenWidth,
            scale: scale,
            pageSize: pageSize,
            presenter: presenter
        )
    }

    private var totalPages: Int {
        max(1, pages.count)
    }

    private var clampedPage: Int {
        max(0, min(currentPage, max(0, pages.count - 1)))
    }

    private var pagedSubActions: [any Action] {
        let p = pages
        let clamped = max(0, min(currentPage, p.count - 1))
        guard clamped < p.count else { return [] }
        return p[clamped]
    }

    private var pageDirection: Int {
        externalPageDirection?.wrappedValue ?? localPageDirection
    }

    private func setPageDirection(_ direction: Int) {
        let normalized = direction >= 0 ? 1 : -1
        if let externalPageDirection {
            externalPageDirection.wrappedValue = normalized
        } else {
            localPageDirection = normalized
        }
    }

    private var hasLeftChevron: Bool { clampedPage > 0 }
    private var hasRightChevron: Bool { clampedPage < totalPages - 1 }

    private var visibleKeyboardDigitByActionID: [String: Int] {
        guard modeStore.keyboardNavigation.isActive,
              modeStore.keyboardNavigation.isCommandHintsActive,
              modeStore.keyboardNavigation.zone == .subBar else { return [:] }
        var map: [String: Int] = [:]
        for (offset, action) in pagedSubActions.filter({ !$0.chrome.displayOnly }).prefix(9).enumerated() {
            map[action.id] = offset + 1
        }
        return map
    }

    private func transitionPage(
        to targetPage: Int,
        anchor: PopupPanel.HorizontalAnchor? = nil,
        direction explicitDirection: Int? = nil
    ) {
        let clamped = max(0, min(targetPage, totalPages - 1))
        guard clamped != currentPage else { return }
        let resolvedAnchor = anchor ?? (morph.anchor == .none ? .center : morph.anchor)
        let expectedWidth = Self.expectedCardWidth(
            pages: pages,
            pageIndex: clamped,
            inlineResults: modeStore.inlineResults,
            scale: scale,
            presenter: presenter
        )
        let target: WidthTarget = expectedWidth.map { .card($0) } ?? .measured
        let resolvedDir = explicitDirection ?? (clamped > currentPage ? 1 : -1)
        setPageDirection(resolvedDir)
        if morph === FloatingBarMorph.detached {
            onPaginationAnchor?(resolvedAnchor)
        }
        morph.paginate(to: target, anchor: resolvedAnchor) {
            withAnimation(PopupMetrics.pageTransitionAnimation) {
                currentPage = clamped
            }
        }
    }

    public var body: some View {
        let digits = visibleKeyboardDigitByActionID
        HStack(spacing: 0) {
            PagedStripLayout(activePage: clampedPage) {
                HStack(spacing: 0) {
                    // Identity by action id, not slot: page turns must replace rows, not cross-fade them.
                    ForEach(Array(pagedSubActions.enumerated()), id: \.element.id) { index, action in
                        let isHovered = hoveredTarget == .subAction(index)
                        subActionButton(action: action, index: index, isHovered: isHovered, shortcutDigit: digits[action.id])
                    }
                }
                .id(clampedPage)
                .layoutValue(key: PagedStripLayout.PageIndexKey.self, value: clampedPage)
                .transition(DirectionalPageTransition(direction: pageDirection))
            }
            .clipped()
            .transition(.identity)

            if hasLeftChevron || hasRightChevron {
                paginationChevrons
                    .transition(.identity)
            }
        }
        .padding(.horizontal, PopupMetrics.subBarEndInset * scale)
        .fixedSize()
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .onChange(of: totalPages) { _, count in
            // A preview widening a child can shrink the page count; keep `currentPage` in range.
            if currentPage > count - 1 {
                let clamped = max(0, count - 1)
                setPageDirection(clamped >= currentPage ? 1 : -1)
                currentPage = clamped
            }
        }
    }

    private var paginationChevrons: some View {
        let showsRight = hasRightChevron
        let showsSecondaryLeft = hasLeftChevron && hasRightChevron
        let primaryTargetKey = showsRight ? "chevron.right.sub" : "chevron.left.sub"
        let primarySystemImage = showsRight ? "chevron.right" : "chevron.left"
        let primaryLabel: LocalizedStringKey = showsRight ? "Next page" : "Previous page"
        return HStack(spacing: 0) {
            if showsSecondaryLeft {
                Color.clear
                    .frame(width: chevronWidth, height: barButtonHeight)
            }
            chevronButton(
                systemImage: primarySystemImage,
                targetKey: primaryTargetKey,
                label: primaryLabel,
                trailingEdge: true,
                isHovered: hoveredTarget == .chevron(primaryTargetKey)
            ) {
                transitionPage(
                    to: showsRight ? currentPage + 1 : currentPage - 1,
                    anchor: .right
                )
            }
        }
        .overlay(alignment: .trailing) {
            chevronButton(
                systemImage: "chevron.left",
                targetKey: "chevron.left.sub",
                label: "Previous page",
                trailingEdge: false,
                isHovered: hoveredTarget == .chevron("chevron.left.sub")
            ) {
                transitionPage(to: currentPage - 1, anchor: .right)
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

    @ViewBuilder
    private func subActionButton(action: any Action, index: Int, isHovered: Bool, shortcutDigit: Int? = nil) -> some View {
        PopupBarActionItemView(
            action: action,
            target: .subAction(index),
            presenter: presenter,
            inlineResult: modeStore.inlineResults[action.id],
            effectiveTheme: effectiveTheme,
            colorScheme: effectiveColorScheme,
            scale: scale,
            isHovered: isHovered,
            leadingEdge: index == 0,
            trailingEdge: index == pagedSubActions.count - 1 && !hasLeftChevron && !hasRightChevron,
            outerInset: 3 - PopupMetrics.subBarEndInset,
            textHorizontalPadding: Self.textHorizontalPadding,
            labelMaxWidth: 168 * scale,
            showsDisplayOnlyHelp: true,
            shortcutDigit: shortcutDigit,
            hoverNamespace: hoverHighlightNamespace,
            hoverMatchedID: "subBarHover-\(clampedPage)",
            onTap: {
                PopupActionExecution.perform(
                    action: action,
                    context: context,
                    inlineResults: modeStore.inlineResults,
                    failureLogPrefix: "Sub-bar action",
                    handlers: .init(
                        onResult: onResult,
                        onRunAI: onRunAI,
                        onRunLoadingAction: onRunLoadingAction,
                        onWillPerformAction: onWillPerformAction,
                        onActionPerformed: onActionPerformed,
                        onClickIntent: onClickIntent
                    )
                )
            },
            onHoverChange: { isHovering in
                useLocalHoverFallback(for: .subAction(index), isHovering: isHovering)
            }
        )
    }

    @ViewBuilder
    private func chevronButton(
        systemImage: String,
        targetKey: String,
        label: LocalizedStringKey,
        trailingEdge: Bool,
        isHovered: Bool,
        action: @escaping () -> Void
    ) -> some View {
        PopupBarChevronButton(
            systemImage: systemImage,
            target: .chevron(targetKey),
            label: label,
            effectiveTheme: effectiveTheme,
            scale: scale,
            fontSize: 12.5,
            fontWeight: .semibold,
            trailingEdge: trailingEdge,
            outerInset: 3 - PopupMetrics.subBarEndInset,
            isHovered: isHovered,
            hoverNamespace: hoverHighlightNamespace,
            hoverMatchedID: nil,
            action: action,
            onHoverChange: { isHovering in
                useLocalHoverFallback(for: .chevron(targetKey), isHovering: isHovering)
            }
        )
    }

    private func useLocalHoverFallback(for target: PopupHoverTarget, isHovering: Bool) {
        PopupBarHover.useLocalFallback(
            for: target,
            isHovering: isHovering,
            usesGlobalMouseMonitoring: hoverState.usesGlobalMouseMonitoring,
            isKeyboardNavigationActive: modeStore.keyboardNavigation.isActive,
            hoverLocation: hoverState.location,
            onUpdate: onHoverTarget
        )
    }
}
