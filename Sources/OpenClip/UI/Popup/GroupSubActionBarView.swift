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
    private let hoverState: SubBarHoverState
    /// Inline children show computed text in place of their icon, as on the main bar.
    @ObservedObject private var modeStore: PopupModeStore

    @Setting(SettingKey.popupPageSize) private var pageSize

    @Namespace private var hoverHighlightNamespace

    private var cornerRadius: CGFloat { PopupMetrics.popupCornerRadius * scale }

    public let screenWidth: CGFloat?

    public init(
        settingsStore: SettingsStore = DefaultSettingsStore.shared,
        subActions: [any Action],
        currentPage: Binding<Int>,
        hoverState: SubBarHoverState = .shared,
        modeStore: PopupModeStore = PopupModeStore(),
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

    public static func computePages(
        actions: [any Action],
        inlineResults: [String: InlineResultValue] = [:],
        maxBudget: CGFloat,
        scale: CGFloat = 1.0,
        presenter: any ActionPresenting = ActionCustomizationManager.shared
    ) -> [[any Action]] {
        PopupPageLayout.computePages(actions: actions, inlineResults: inlineResults, leadingWidth: 0, trailingWidth: 0, maxBudget: maxBudget, scale: scale, presenter: presenter)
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

    public var body: some View {
        let digits = visibleKeyboardDigitByActionID
        HStack(spacing: 0) {
            // Identity by action id, not slot: page turns must replace rows, not cross-fade them.
            ForEach(Array(pagedSubActions.enumerated()), id: \.element.id) { index, action in
                let isHovered = hoveredTarget == .subAction(index)
                subActionButton(action: action, index: index, isHovered: isHovered, shortcutDigit: digits[action.id])
            }

            if hasLeftChevron {
                let isHovered = hoveredTarget == .chevron("chevron.left.sub")
                chevronButton(systemImage: "chevron.left", targetKey: "chevron.left.sub",
                              label: "Previous page", isHovered: isHovered) {
                    onPaginationAnchor?(.right)
                    currentPage -= 1
                }
            }
            if hasRightChevron {
                let isHovered = hoveredTarget == .chevron("chevron.right.sub")
                chevronButton(systemImage: "chevron.right", targetKey: "chevron.right.sub",
                              label: "Next page", isHovered: isHovered) {
                    onPaginationAnchor?(.right)
                    currentPage += 1
                }
            }
        }
        .padding(.horizontal, PopupMetrics.subBarEndInset * scale)
        .fixedSize()
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .onChange(of: totalPages) { _, count in
            // A preview widening a child can shrink the page count; keep `currentPage` in range.
            if currentPage > count - 1 { currentPage = max(0, count - 1) }
        }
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
            textHorizontalPadding: 11.5,
            labelMaxWidth: 168 * scale,
            showsDisplayOnlyHelp: true,
            shortcutDigit: shortcutDigit,
            hoverNamespace: hoverHighlightNamespace,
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
    private func chevronButton(systemImage: String, targetKey: String, label: LocalizedStringKey, isHovered: Bool, action: @escaping () -> Void) -> some View {
        PopupBarChevronButton(
            systemImage: systemImage,
            target: .chevron(targetKey),
            label: label,
            effectiveTheme: effectiveTheme,
            scale: scale,
            fontSize: 12.5,
            fontWeight: .semibold,
            trailingEdge: systemImage == "chevron.right" || !hasRightChevron,
            outerInset: 3 - PopupMetrics.subBarEndInset,
            isHovered: isHovered,
            hoverNamespace: hoverHighlightNamespace,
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
