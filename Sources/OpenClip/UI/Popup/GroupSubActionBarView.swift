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
    public let onPaginationAnchor: (@MainActor (PopupPanel.HorizontalAnchor, CGFloat?) -> Bool)?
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

    @Setting(SettingKey.popupPageSize) private var pageSize

    @Namespace private var hoverHighlightNamespace
    private var activePageDirection: Int { externalPageDirection?.wrappedValue ?? localPageDirection }
    private var barHoverMatchID: String { "barHover-\(currentPage)" }

    private var buttonWidth: CGFloat { PopupMetrics.actionButtonWidth * scale }
    private var barButtonHeight: CGFloat { PopupMetrics.barButtonHeight * scale }
    private var cornerRadius: CGFloat { PopupMetrics.popupCornerRadius * scale }

    public let screenWidth: CGFloat?

    public init(
        settingsStore: SettingsStore = DefaultSettingsStore.shared,
        subActions: [any Action],
        currentPage: Binding<Int>,
        pageDirection: Binding<Int>? = nil,
        hoverState: SubBarHoverState = .shared,
        modeStore: PopupModeStore = PopupModeStore(),
        onResult: @escaping @MainActor (ActionResult) -> Void,
        onRunAI: @escaping @MainActor (String) -> Void,
        onRunLoadingAction: @escaping @MainActor (any Action, ActionResultDelivery.ClickIntent) -> Void,
        onWillPerformAction: @escaping @MainActor (any Action, ActionResultDelivery.ClickIntent) -> Bool,
        onActionPerformed: @escaping @MainActor (String) -> Void,
        onClickIntent: @escaping @MainActor () -> ActionResultDelivery.ClickIntent,
        onHoverTarget: @escaping @MainActor (PopupHoverTarget, Bool) -> Void = { _, _ in },
        onPaginationAnchor: (@MainActor (PopupPanel.HorizontalAnchor, CGFloat?) -> Bool)? = nil,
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

    // MARK: - Width-Budgeted Pagination helpers

    public static func estimatedButtonWidth(
        for action: any Action,
        inlineResult: InlineResultValue? = nil,
        scale: CGFloat = 1.0,
        presenter: any ActionPresenting = ActionCustomizationManager.shared
    ) -> CGFloat {
        PopupPageLayout.estimatedItemWidth(for: action, inlineResult: inlineResult, scale: scale, presenter: presenter)
    }

    public static func computePages(
        actions: [any Action],
        inlineResults: [String: InlineResultValue] = [:],
        maxBudget: CGFloat,
        scale: CGFloat = 1.0,
        presenter: any ActionPresenting = ActionCustomizationManager.shared
    ) -> [[any Action]] {
        PopupPageLayout.computePages(actions: actions, inlineResults: inlineResults, leadingWidth: 0, trailingWidth: 0, maxBudget: maxBudget, scale: scale, presenter: presenter)
    }

    public static func measuredPageWidth(
        actions: [any Action],
        inlineResults: [String: InlineResultValue] = [:],
        hasLeftChevron: Bool,
        hasRightChevron: Bool,
        scale: CGFloat = 1.0,
        presenter: any ActionPresenting = ActionCustomizationManager.shared
    ) -> CGFloat {
        PopupPageLayout.measuredBarWidth(actions: actions, inlineResults: inlineResults, hasLeftChevron: hasLeftChevron, hasRightChevron: hasRightChevron, leadingWidth: 0, trailingWidth: 0, scale: scale, presenter: presenter)
    }

    public static func totalPages(actionCount: Int, pageSize: Int) -> Int {
        max(1, Int(ceil(Double(actionCount) / Double(max(1, pageSize)))))
    }

    public static func pagedSlice(of ids: [String], page: Int, pageSize: Int) -> [String] {
        let ps = max(1, pageSize)
        let start = page * ps
        let end = min(start + ps, ids.count)
        guard start < ids.count else { return [] }
        return Array(ids[start..<end])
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

    private var pagedSubActions: [any Action] {
        let p = pages
        let clamped = max(0, min(currentPage, p.count - 1))
        guard clamped < p.count else { return [] }
        return p[clamped]
    }

    private var hasLeftChevron: Bool { currentPage > 0 }
    private var hasRightChevron: Bool { currentPage < totalPages - 1 }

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

    private func expectedPanelWidth(forPage pageIndex: Int) -> CGFloat? {
        let p = pages
        guard p.indices.contains(pageIndex) else { return nil }
        let contentWidth = Self.measuredPageWidth(
            actions: p[pageIndex],
            inlineResults: modeStore.inlineResults,
            hasLeftChevron: pageIndex > 0,
            hasRightChevron: pageIndex < p.count - 1,
            scale: scale,
            presenter: presenter
        ) + 2 * PopupMetrics.subBarEndInset * scale
        return contentWidth + 2 * PopupMetrics.popupShadowInset + 64 * scale
    }

    private func transitionSubBarPage(
        to targetPage: Int,
        anchor: PopupPanel.HorizontalAnchor,
        direction explicitDirection: Int? = nil
    ) {
        let clamped = max(0, min(targetPage, totalPages - 1))
        guard clamped != currentPage else { return }
        let direction = explicitDirection ?? (clamped > currentPage ? 1 : -1)
        localPageDirection = direction
        externalPageDirection?.wrappedValue = direction
        let performFlip = {
            withAnimation(PopupMetrics.pageSpring) {
                currentPage = clamped
            }
        }
        let didPreExpand = onPaginationAnchor?(anchor, expectedPanelWidth(forPage: clamped)) ?? false
        if didPreExpand {
            DispatchQueue.main.async(execute: performFlip)
        } else {
            performFlip()
        }
    }

    public var body: some View {
        let digits = visibleKeyboardDigitByActionID
        HStack(spacing: 0) {
            PagedStripLayout(activePage: currentPage) {
                HStack(spacing: 0) {
                    // Identity by action id, not slot: page turns must replace rows, not cross-fade them.
                    ForEach(Array(pagedSubActions.enumerated()), id: \.element.id) { index, action in
                        let isHovered = hoveredTarget == .subAction(index)
                        subActionButton(action: action, index: index, isHovered: isHovered, shortcutDigit: digits[action.id])
                    }
                }
                .id(currentPage)
                .layoutValue(key: PagedStripLayout.PageIndexKey.self, value: currentPage)
                .transition(DirectionalPageTransition(direction: activePageDirection))
            }
            .clipped()

            if hasLeftChevron || hasRightChevron {
                ChevronStripLayout(
                    hasLeft: hasLeftChevron,
                    hasRight: hasRightChevron,
                    chevronWidth: PopupPageLayout.chevronWidth * scale
                ) {
                    if hasLeftChevron {
                        let isHovered = hoveredTarget == .chevron("chevron.left.sub")
                        chevronButton(systemImage: "chevron.left", targetKey: "chevron.left.sub",
                                      label: "Previous page", isHovered: isHovered) {
                            transitionSubBarPage(to: currentPage - 1, anchor: .right)
                        }
                        .layoutValue(key: ChevronStripLayout.SlotKey.self, value: .left)
                        .transition(.opacity)
                    }
                    if hasRightChevron {
                        let isHovered = hoveredTarget == .chevron("chevron.right.sub")
                        chevronButton(systemImage: "chevron.right", targetKey: "chevron.right.sub",
                                      label: "Next page", isHovered: isHovered) {
                            transitionSubBarPage(to: currentPage + 1, anchor: .right)
                        }
                        .layoutValue(key: ChevronStripLayout.SlotKey.self, value: .right)
                        .transition(.opacity)
                    }
                }
            }
        }
        .padding(.horizontal, PopupMetrics.subBarEndInset * scale)
        .fixedSize()
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .onChange(of: totalPages) { _, count in
            // A preview widening a child can shrink the page count; keep `currentPage` in range.
            if currentPage > count - 1 {
                let clamped = max(0, count - 1)
                let direction = clamped >= currentPage ? 1 : -1
                localPageDirection = direction
                externalPageDirection?.wrappedValue = direction
                currentPage = clamped
            }
        }
    }

    @ViewBuilder
    private func subActionButton(action: any Action, index: Int, isHovered: Bool, shortcutDigit: Int? = nil) -> some View {
        let restForeground = PopupThemeModel.restForeground(for: effectiveTheme)
        let foregroundColor: Color = (isHovered && !action.chrome.displayOnly) ? .white : restForeground
        let backgroundColor: Color = (isHovered && !action.chrome.displayOnly) ? PopupThemeModel.barHoverFill : Color.clear
        let outerInset = 3 - PopupMetrics.subBarEndInset
        let leadingEdge = index == 0
        let trailingEdge = index == pagedSubActions.count - 1 && !hasLeftChevron && !hasRightChevron
        let barDisplay = action.barDisplay(using: presenter)
        let resolvedIcon = action.displayIcon(using: presenter)
        let resolvedTitle = action.displayTitle(using: presenter)
        let isPillLabel = PopupBarActionLabel.isWidePill(icon: resolvedIcon, title: resolvedTitle, display: barDisplay)
        let iconHighlightInsets = PopupBarHighlightInsets.resolve(
            isText: isPillLabel,
            leadingEdge: leadingEdge,
            trailingEdge: trailingEdge,
            outerInset: outerInset
        )
        let inlineHighlightInsets = PopupBarHighlightInsets.resolve(
            isText: true,
            leadingEdge: leadingEdge,
            trailingEdge: trailingEdge,
            outerInset: outerInset
        )

        // Inline results replace the icon once InlineResultEvaluator publishes a typed value.
        let labelView = Group {
            if action.chrome.isInlineResult, let resolved = modeStore.inlineResults[action.id] {
                InlineResultLabel(
                    value: resolved,
                    surface: .bar,
                    scale: scale,
                    foreground: (isHovered && !action.chrome.displayOnly) ? .white : restForeground
                )
                    .padding(.horizontal, PopupMetrics.inlineResultHorizontalPadding * scale)
                    .offset(x: inlineHighlightInsets.contentOffset * scale)
                    .frame(minWidth: buttonWidth, minHeight: barButtonHeight)
                    .popupBarHighlight(backgroundColor, scale: scale, isText: true, leadingEdge: leadingEdge, trailingEdge: trailingEdge, outerInset: outerInset, isHovered: isHovered, namespace: hoverHighlightNamespace, matchedID: barHoverMatchID)
                    .helpIfPresent(action.chrome.displayOnly ? resolved.rawValue : nil)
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
                    .popupBarHighlight(backgroundColor, scale: scale, isText: isPillLabel, leadingEdge: leadingEdge, trailingEdge: trailingEdge, outerInset: outerInset, isHovered: isHovered, namespace: hoverHighlightNamespace, matchedID: barHoverMatchID)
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

        Button {
            guard action.isEnabled(for: context) else { return }
            // Informational items never execute, deliver, record usage, or close the sub-bar.
            guard !action.chrome.displayOnly else { return }
            // Capture intent once, synchronously, so perform context and delivery agree.
            let clickIntent = onClickIntent()
            if ActionIdentity.isAIPreset(action) {
                onRunAI(action.id)
                return
            }
            if action.chrome.showsLoading {
                onRunLoadingAction(action, clickIntent)
                return
            }
            if action.chrome.isInlineResult {
                guard onWillPerformAction(action, clickIntent) else { return }
                onActionPerformed(action.id)
                if let resolved = modeStore.inlineResults[action.id] {
                    onResult(resolved.inlineActionResult)
                    return
                }
                Task { @MainActor in
                    if let result = await InlineResultActivation.invoke(
                        action: action,
                        context: context
                    ) {
                        onResult(result)
                    }
                }
                return
            }
            Task {
                do {
                    guard onWillPerformAction(action, clickIntent) else { return }
                    onActionPerformed(action.id)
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
                    Log.presentation.error("Sub-bar action failed (id \(action.id, privacy: .public)): \(error.localizedDescription)")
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
        .popupHoverTarget(.subAction(index))
        .onHover { isHovering in
            useLocalHoverFallback(for: .subAction(index), isHovering: isHovering)
        }
        .animation(
            PopupMetrics.inlineSpring,
            value: modeStore.inlineResults[action.id]
        )
    }

    @ViewBuilder
    private func chevronButton(systemImage: String, targetKey: String, label: String, isHovered: Bool, action: @escaping () -> Void) -> some View {
        let restForeground = PopupThemeModel.restForeground(for: effectiveTheme)
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12.5 * scale, weight: .semibold))
                .contentTransition(.identity)
                .animation(nil, value: systemImage)
                .foregroundColor(isHovered ? .white : restForeground)
                .frame(width: PopupPageLayout.chevronWidth * scale, height: barButtonHeight)
                .popupBarHighlight(isHovered ? PopupThemeModel.barHoverFill : .clear, scale: scale, trailingEdge: systemImage == "chevron.right" || !hasRightChevron, outerInset: 3 - PopupMetrics.subBarEndInset, isHovered: isHovered, namespace: hoverHighlightNamespace, matchedID: nil)
                .contentShape(Rectangle())
                // Isolate the parent HStack's animated position from the inner `.animation(nil, value: systemImage)`
                // so the glyph swaps immediately without stripping the spring from the button's frame.
                .geometryGroup()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .popupHoverTarget(.chevron(targetKey))
        .onHover { isHovering in
            useLocalHoverFallback(for: .chevron(targetKey), isHovering: isHovering)
        }
    }

    private func useLocalHoverFallback(for target: PopupHoverTarget, isHovering: Bool) {
        guard !hoverState.usesGlobalMouseMonitoring else { return }
        if modeStore.keyboardNavigation.isActive, hoverState.location == nil { return }
        onHoverTarget(target, isHovering)
    }
}
