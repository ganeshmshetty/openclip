// SubBarPanelController.swift
// OpenClip
//
// Manages the standalone SubBarPanel hosting GroupSubActionBarView for group actions and AI tools.
// Positions the sub-bar in screen coordinates relative to the parent button frame, handles
// dwell/grace timers, pinning state, and forwards action execution to the root result handler.
import AppKit
import QuartzCore
import SwiftUI
import Core

@MainActor
public final class SubBarPanelController {
    public private(set) var panel: SubBarPanel
    private var hostingView: NSHostingView<AnyView>?
    private var graceTask: Task<Void, Never>?
    private var dwellTask: Task<Void, Never>?
    public private(set) var activeState: ActiveSubGroupState?
    private var _isShowing = false
    public var isShowing: Bool { _isShowing || panel.isVisible }
    public var isPinned: Bool { activeState?.isPinned == true }
    public var panelFrame: NSRect { panel.frame }
    /// Called when the sub-bar hides so parent state (like active button highlight) is dismissed immediately.
    public var onDismiss: (@MainActor @Sendable () -> Void)?
    /// Hover from the `.activeAlways` tracking area; needed when event monitors can't see the pointer (inactive app over a fullscreen Space).
    public var onTrackingMouseMoved: (@MainActor @Sendable () -> Void)?
    /// Returns true when pointer hover updates should be suppressed (e.g. stationary cursor across keyboard resize).
    public var shouldFreezePointerHover: (@MainActor @Sendable (CGPoint) -> Bool)?
    /// The screen-space hover-tooltip surface shared with PopupWindowController. Injected for tests.
    public let tooltipController: TooltipPanelController
    /// Main bar's screen frame for the current show; sub-bar tooltips avoid it.
    private var mainBarScreenFrame: NSRect?
    /// Invalidates a Space check when the sub-bar hides or shows again.
    private(set) var spacePresentationID = UUID()
    private var spaceRecoveryTask: Task<Void, Never>?
    private var didAttemptSpaceRecovery = false
    /// Smooth SubBarPanel width-morphing state during sub-bar pagination.
    private var isPageWidthMorphing = false
    private var pendingPageTargetSize: CGSize?
    private var pageWidthSettleTask: Task<Void, Never>?
    private var pageWidthSettleGeneration = 0
    private weak var activeModeStore: PopupModeStore?
    var pageMorphSettleDelayNanoseconds: UInt64 = PopupMetrics.pageMorphSettleNanoseconds
    var reduceMotionProvider: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    public init(panel: SubBarPanel = SubBarPanel(),
                tooltipController: TooltipPanelController = .shared) {
        self.panel = panel
        self.tooltipController = tooltipController
    }

    @discardableResult
    public func show(
        for groupAction: any Action,
        parentIndex: Int,
        subActions: [any Action],
        parentButtonScreenFrame: NSRect,
        mainBarScreenFrame: NSRect? = nil,
        isPinned: Bool,
        searchResultsAbove: Bool = true,
        mainBarAbove: Bool? = nil,
        effectiveTheme: String,
        effectiveColorScheme: ColorScheme,
        scale: CGFloat,
        context: ActionContext,
        presenter: any ActionPresenting,
        modeStore: PopupModeStore = PopupModeStore(),
        settingsStore: SettingsStore = DefaultSettingsStore.shared,
        onResult: @escaping @MainActor @Sendable (ActionResult) -> Void,
        onRunAI: @escaping @MainActor @Sendable (String) -> Void,
        onRunLoadingAction: @escaping @MainActor @Sendable (any Action, ActionResultDelivery.ClickIntent) -> Void,
        onWillPerformAction: @escaping @MainActor @Sendable (any Action, ActionResultDelivery.ClickIntent) -> Bool,
        onActionPerformed: @escaping @MainActor @Sendable (String) -> Void,
        onClickIntent: @escaping @MainActor @Sendable () -> ActionResultDelivery.ClickIntent,
        onPointerSelectedTarget: (@MainActor @Sendable (PopupHoverTarget, Int) -> Void)? = nil,
        onPageChanged: (@MainActor @Sendable (Int) -> Void)? = nil
    ) -> Bool {
        dwellTask?.cancel()
        dwellTask = nil
        cancelGrace()
        cancelPageWidthMorph()
        activeModeStore = modeStore
        modeStore.subBarPaginationHorizontalAnchor = .right

        guard !subActions.isEmpty else {
            hide()
            return false
        }

        spaceRecoveryTask?.cancel()
        spacePresentationID = UUID()
        didAttemptSpaceRecovery = false
        let spaceAttempt = spacePresentationID

        let state = ActiveSubGroupState(
            groupID: groupAction.id,
            parentIndex: parentIndex,
            subActionIDs: subActions.map(\.id),
            isPinned: isPinned,
            parentButtonFrame: parentButtonScreenFrame
        )
        self.activeState = state
        self.mainBarScreenFrame = mainBarScreenFrame
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: parentButtonScreenFrame.midX, y: parentButtonScreenFrame.midY)) } ?? NSScreen.main
        let screenWidth = screen?.visibleFrame.width ?? 1440.0
        let pageSize = settingsStore.get(SettingKey.popupPageSize)
        let subPages = GroupSubActionBarView.resolvePages(
            actions: subActions,
            inlineResults: modeStore.inlineResults,
            screenWidth: screenWidth,
            scale: scale,
            pageSize: pageSize,
            presenter: presenter
        )
        modeStore.subBarNavigationLayout = PopupSubBarNavigationLayout.build(groupID: groupAction.id, subPages: subPages)

        let contentView = SubBarContentView(
            groupID: groupAction.id,
            subActions: subActions,
            settingsStore: settingsStore,
            effectiveTheme: effectiveTheme,
            effectiveColorScheme: effectiveColorScheme,
            scale: scale,
            screenWidth: screenWidth,
            context: context,
            presenter: presenter,
            modeStore: modeStore,
            onResult: onResult,
            onRunAI: onRunAI,
            onRunLoadingAction: onRunLoadingAction,
            onWillPerformAction: onWillPerformAction,
            onActionPerformed: onActionPerformed,
            onClickIntent: onClickIntent,
            onPointerSelectedTarget: onPointerSelectedTarget,
            onPageChanged: onPageChanged,
            onHoverChange: { [weak self] isHovering in
                guard let self else { return }
                if isHovering {
                    self.cancelGrace()
                } else {
                    self.startGrace()
                }
            },
            onPaginationAnchor: { [weak self] anchor, expectedWidth in
                self?.prepareForPagination(anchor: anchor, expectedWidth: expectedWidth) ?? false
            },
            onContentSizeChange: { [weak self] size in
                self?.resizePanel(to: size)
            },
            onShowTooltip: { [weak self] text, localFrame, theme, isDark in
                self?.presentTooltip(text: text, localFrame: localFrame, effectiveTheme: theme, isDark: isDark)
            },
            onHideTooltip: { [weak self] in
                self?.tooltipController.hide()
            }
        )

        let hosting = SubBarPanel.ContentView(rootView: AnyView(contentView))
        // Prevent NSHostingView from auto-resizing the SubBarPanel via window constraints mid-animation.
        hosting.sizingOptions = []
        hosting.onMouseMoved = { [weak self] in self?.onTrackingMouseMoved?() }
        self.hostingView = hosting
        panel.appearance = NSAppearance(named: effectiveColorScheme == .dark ? .darkAqua : .aqua)
        panel.contentView = hosting
        hosting.layoutSubtreeIfNeeded()

        let fit = hosting.measuredFittingSize()
        let panelWidth = max(fit.width, PopupMetrics.actionButtonWidth)
        let panelHeight = max(fit.height, 30)

        // Anchor left to the parent button; pull toward the main bar when overhanging its right edge.
        let shadowInset = PopupMetrics.popupShadowInset
        let contentWidth = max(0, panelWidth - 2 * shadowInset)
        var contentX = parentButtonScreenFrame.minX

        if let mainBarFrame = mainBarScreenFrame {
            let mainBarContent = mainBarFrame.insetBy(dx: shadowInset, dy: shadowInset)
            let rawContentRight = contentX + contentWidth
            let overhang = rawContentRight - mainBarContent.maxX

            if overhang > 0 {
                // Pull left by ~55% of the right overhang
                let pullAmount = overhang * 0.55
                let candidateX = contentX - pullAmount
                // Don't shift past the main bar's left edge or uncover the parent button.
                let minAllowedX = max(mainBarContent.minX, parentButtonScreenFrame.maxX - contentWidth)
                contentX = max(minAllowedX, candidateX)
            }
        }

        let panelX = contentX - shadowInset
        let screenBounds = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        let minX = screenBounds.minX + PopupMetrics.popupPadding
        let maxX = max(minX, screenBounds.maxX - panelWidth - PopupMetrics.popupPadding)
        let clampedX = max(minX, min(panelX, maxX))

        let placement = Self.verticalPlacement(
            parentButtonFrame: parentButtonScreenFrame,
            mainBarFrame: mainBarScreenFrame,
            panelHeight: panelHeight,
            preferAbove: mainBarAbove ?? searchResultsAbove,
            screenBounds: screenBounds
        )
        panel.setFrame(NSRect(x: clampedX, y: placement.y, width: panelWidth, height: panelHeight), display: true)
        panel.horizontalAnchor = .right
        _isShowing = true
        if NSClassFromString("XCTestCase") == nil {
            panel.orderFront(nil)
            scheduleSpaceRecovery(for: spaceAttempt)
        }
        return placement.isAbove
    }

    private func scheduleSpaceRecovery(for id: UUID) {
        guard NSClassFromString("XCTestCase") == nil else { return }
        spaceRecoveryTask?.cancel()
        spaceRecoveryTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) }
            catch { return }
            self?.recoverSubBarSpaceIfNeeded(for: id)
        }
    }

    /// A reused window can keep stale Space membership; swap in a fresh panel once, keeping content and frame.
    @discardableResult
    func recoverSubBarSpaceIfNeeded(for id: UUID, makePanel: () -> SubBarPanel = { SubBarPanel() }) -> Bool {
        guard spacePresentationID == id, activeState != nil, !didAttemptSpaceRecovery,
              !panel.isKeyWindow, !panel.isVisible || !panel.isOnActiveSpace else { return false }
        didAttemptSpaceRecovery = true
        Log.presentation.notice("Recovering sub-bar window visible=\(panel.isVisible, privacy: .public) activeSpace=\(panel.isOnActiveSpace, privacy: .public)")
        let frame = panel.frame
        let content = panel.contentView
        let anchor = panel.horizontalAnchor
        let appearance = panel.appearance
        let replacement = makePanel()
        replacement.horizontalAnchor = anchor
        replacement.appearance = appearance
        // Click-through is momentary hover state. A fresh window accepts clicks, like a new show.
        replacement.ignoresMouseEvents = false
        panel.orderOut(nil)
        panel.contentView = nil
        panel = replacement
        replacement.contentView = content
        replacement.setFrame(frame, display: false)
        content?.updateTrackingAreas()
        replacement.orderFront(nil)
        return true
    }

    /// Places the child row outside the parent surface, flipping when the preferred side cannot fit.
    static func verticalPlacement(parentButtonFrame: CGRect, mainBarFrame: CGRect?,
                                  panelHeight: CGFloat, preferAbove: Bool,
                                  screenBounds: CGRect) -> (y: CGFloat, isAbove: Bool) {
        let shadowInset = PopupMetrics.popupShadowInset
        let contentTop = max(parentButtonFrame.maxY,
                             mainBarFrame.map { $0.maxY - shadowInset } ?? parentButtonFrame.maxY)
        let yAbove = contentTop + 6 - shadowInset
        let yBelow = parentButtonFrame.minY - 6 + shadowInset - panelHeight
        let padding = PopupMetrics.popupPadding
        let fitsAbove = yAbove + panelHeight <= screenBounds.maxY - padding
        let fitsBelow = yBelow >= screenBounds.minY + padding
        let above = preferAbove ? (fitsAbove || !fitsBelow) : (!fitsBelow && fitsAbove)
        return (above ? yAbove : yBelow, above)
    }

    /// Shows a sub-bar hover tooltip in the screen-space window, avoiding the main bar so it flips instead of covering the sub-bar's buttons.
    private func presentTooltip(text: String, localFrame: CGRect, effectiveTheme: String, isDark: Bool) {
        guard panel.isVisible, let contentView = panel.contentView else { return }
        let viewRect = NSRect(x: localFrame.minX, y: localFrame.minY, width: localFrame.width, height: localFrame.height)
        let windowRect = contentView.convert(viewRect, to: nil)
        let targetScreenFrame = panel.convertToScreen(windowRect)
        guard !targetScreenFrame.isEmpty else { return }
        var avoidanceRects: [CGRect] = []
        if let mainBarScreenFrame, mainBarScreenFrame.width > 0, mainBarScreenFrame.height > 0 {
            avoidanceRects.append(mainBarScreenFrame)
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

    /// Keeps the active sub-bar open until explicitly closed or an action runs.
    public func pin() {
        if let current = activeState {
            activeState = current.pinned()
            cancelGrace()
        }
    }

    /// Whether an action index is adjacent to the active parent action.
    public func isImmediateNeighbor(actionIndex: Int) -> Bool {
        guard let parentIndex = activeState?.parentIndex else { return false }
        return abs(actionIndex - parentIndex) <= 1
    }

    /// Start a 150ms dwell timer before opening a transient sub-bar on hover.
    public func startDwell(action: @escaping @MainActor () -> Void) {
        dwellTask?.cancel()
        dwellTask = nil
        cancelGrace()

        // Fast-switching: if already showing, switch immediately.
        // Adjacent groups do not reach this; SubBarAim decides those.
        if isShowing {
            action()
            return
        }

        dwellTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            self.dwellTask = nil
            action()
        }
    }

    public func cancelDwell(startGrace: Bool = true) {
        dwellTask?.cancel()
        dwellTask = nil
        if startGrace && !isPinned && isShowing {
            self.startGrace()
        }
    }

    public func startGrace() {
        guard !isPinned, isShowing else { return }
        let mouseLoc = NSEvent.mouseLocation
        if panel.isVisible && panel.frame.insetBy(dx: -4, dy: -4).contains(mouseLoc) {
            cancelGrace()
            return
        }
        if let parentFrame = activeState?.parentButtonFrame, parentFrame.insetBy(dx: -4, dy: -4).contains(mouseLoc) {
            cancelGrace()
            return
        }
        guard graceTask == nil else { return }
        graceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            self.graceTask = nil
            self.hide()
        }
    }

    public func cancelGrace() {
        graceTask?.cancel()
        graceTask = nil
    }

    public func hide() {
        dwellTask?.cancel()
        dwellTask = nil
        cancelGrace()
        cancelPageWidthMorph()
        spaceRecoveryTask?.cancel()
        spaceRecoveryTask = nil
        spacePresentationID = UUID()
        guard isShowing || activeState != nil else { return }
        _isShowing = false
        activeState = nil
        mainBarScreenFrame = nil
        activeModeStore?.subBarPaginationHorizontalAnchor = .right
        activeModeStore = nil
        SubBarHoverState.shared.boundsWidth = nil
        SubBarHoverState.shared.location = nil
        panel.horizontalAnchor = .none
        panel.ignoresMouseEvents = false
        panel.orderOut(nil)
        panel.contentView = nil
        onDismiss?()
    }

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

    /// Prepares the sub-bar panel for a pagination width transition: settles any prior morph under a
    /// different anchor, locks the new anchor, and pre-expands the transparent panel non-animated
    /// BEFORE SwiftUI starts its spring so the anchored edge never snaps mid-flight.
    /// Returns `true` when the panel bounds or anchor changed so callers can defer the SwiftUI spring
    /// by one run-loop tick until AppKit commits the non-animated resize.
    @discardableResult
    public func prepareForPagination(anchor: PopupPanel.HorizontalAnchor, expectedWidth: CGFloat? = nil) -> Bool {
        if let pendingSize = pendingPageTargetSize,
           pageWidthSettleTask != nil,
           panel.horizontalAnchor != anchor {
            settlePageWidthMorph(to: pendingSize, mouseLocation: nil)
        }
        let anchorChanged = panel.horizontalAnchor != anchor
            || (activeModeStore.map { $0.subBarPaginationHorizontalAnchor != anchor } ?? false)
        panel.horizontalAnchor = anchor
        activeModeStore?.subBarPaginationHorizontalAnchor = anchor
        guard !reduceMotionProvider() else {
            cancelPageWidthMorph()
            return false
        }
        isPageWidthMorphing = true
        var didPreExpand = false
        if panel.isVisible {
            let currentFrame = panel.frame
            let targetWidth = expectedWidth.map { max($0, PopupMetrics.actionButtonWidth) } ?? currentFrame.width
            let activeScreenFrame = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
            let maxHeadroom = anchor.maxAnchoredWidth(for: currentFrame, in: activeScreenFrame)
            let preExpandedWidth = min(max(currentFrame.width, targetWidth), maxHeadroom)
            if preExpandedWidth > currentFrame.width + 0.5 {
                if let contentView = panel.contentView as? SubBarPanel.ContentView {
                    contentView.activeContentWidth = pendingPageTargetSize?.width ?? currentFrame.width
                    contentView.activeHorizontalAnchor = anchor
                    panel.invalidateCursorRects(for: contentView)
                }
                performWithoutAnimation {
                    let newFrame = NSRect(x: currentFrame.origin.x, y: currentFrame.origin.y, width: preExpandedWidth, height: currentFrame.height)
                    panel.setFrame(newFrame, display: false)
                    panel.contentView?.layoutSubtreeIfNeeded()
                }
                updateHoverLocation(at: nil)
                didPreExpand = true
            } else if anchorChanged {
                performWithoutAnimation {
                    panel.contentView?.layoutSubtreeIfNeeded()
                }
                updateHoverLocation(at: nil)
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
                self.settlePageWidthMorph(to: pending, mouseLocation: nil)
            } else if let contentView = self.panel.contentView as? SubBarPanel.ContentView {
                // Equal-width page turns skip GeometryReader.onChange; re-measure so pre-expanded cushions trim away.
                let fit = contentView.measuredFittingSize()
                let targetSize = CGSize(
                    width: max(fit.width, PopupMetrics.actionButtonWidth),
                    height: max(fit.height, 30)
                )
                self.settlePageWidthMorph(to: targetSize, mouseLocation: nil)
            } else {
                self.cancelPageWidthMorph()
            }
        }
        return didPreExpand
    }

    /// Whether a screen location is over interactive content (excluding the transparent shadow ring).
    public func isOverContent(_ screenLocation: CGPoint) -> Bool {
        guard panel.isVisible, panel.frame.contains(screenLocation), let contentView = panel.contentView else {
            return false
        }
        let windowPoint = panel.convertPoint(fromScreen: screenLocation)
        let contentPoint = contentView.convert(windowPoint, from: nil)
        if let subBarContentView = contentView as? SubBarPanel.ContentView {
            return subBarContentView.isInsideClickableRegion(point: contentPoint)
        }
        return contentView.bounds.contains(contentPoint)
    }

    /// Resizes to content changes (e.g. pagination), keeping the horizontal anchor fixed.
    public func resizePanel(to proposedSize: CGSize, mouseLocation: CGPoint? = nil) {
        guard panel.isVisible else { return }
        let targetSize = CGSize(
            width: max(proposedSize.width, PopupMetrics.actionButtonWidth),
            height: max(proposedSize.height, 30)
        )
        if isPageWidthMorphing, !reduceMotionProvider() {
            applyPageWidthMorph(to: targetSize, mouseLocation: mouseLocation)
            return
        }
        cancelPageWidthMorph()
        applyPanelFrame(to: targetSize, mouseLocation: mouseLocation)
    }

    private func applyPageWidthMorph(to targetSize: CGSize, mouseLocation: CGPoint?) {
        let currentFrame = panel.frame
        let expandedWidth = max(currentFrame.width, targetSize.width)
        pendingPageTargetSize = targetSize
        pageWidthSettleTask?.cancel()
        pageWidthSettleTask = nil
        pageWidthSettleGeneration += 1

        if let contentView = panel.contentView as? SubBarPanel.ContentView {
            contentView.activeContentWidth = targetSize.width
            contentView.activeHorizontalAnchor = panel.horizontalAnchor
            panel.invalidateCursorRects(for: contentView)
        }

        let morphSize = CGSize(width: expandedWidth, height: targetSize.height)
        if abs(morphSize.width - currentFrame.width) > 0.5 || abs(morphSize.height - currentFrame.height) > 0.5 {
            performWithoutAnimation {
                let newFrame = NSRect(x: currentFrame.origin.x, y: currentFrame.origin.y, width: morphSize.width, height: morphSize.height)
                panel.setFrame(newFrame, display: false)
                panel.contentView?.layoutSubtreeIfNeeded()
            }
        }
        updateHoverLocation(at: mouseLocation)

        let settleGeneration = pageWidthSettleGeneration
        let settleDelay = pageMorphSettleDelayNanoseconds
        pageWidthSettleTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: settleDelay) }
            catch { return }
            guard let self, !Task.isCancelled, self.pageWidthSettleGeneration == settleGeneration else { return }
            self.settlePageWidthMorph(to: targetSize, mouseLocation: mouseLocation)
        }
    }

    private func settlePageWidthMorph(to targetSize: CGSize, mouseLocation: CGPoint?) {
        pageWidthSettleTask?.cancel()
        pageWidthSettleTask = nil
        pageWidthSettleGeneration += 1
        isPageWidthMorphing = false
        pendingPageTargetSize = nil
        guard panel.isVisible else { return }
        if let contentView = panel.contentView as? SubBarPanel.ContentView {
            contentView.activeContentWidth = nil
            panel.invalidateCursorRects(for: contentView)
        }
        performWithoutAnimation {
            let currentFrame = panel.frame
            if abs(targetSize.width - currentFrame.width) > 0.5 || abs(targetSize.height - currentFrame.height) > 0.5 {
                let newFrame = NSRect(x: currentFrame.origin.x, y: currentFrame.origin.y, width: targetSize.width, height: targetSize.height)
                panel.setFrame(newFrame, display: false)
            }
            panel.contentView?.layoutSubtreeIfNeeded()
        }
        updateHoverLocation(at: mouseLocation)
    }

    private func cancelPageWidthMorph() {
        pageWidthSettleTask?.cancel()
        pageWidthSettleTask = nil
        pageWidthSettleGeneration += 1
        isPageWidthMorphing = false
        pendingPageTargetSize = nil
        if let contentView = panel.contentView as? SubBarPanel.ContentView,
           contentView.activeContentWidth != nil {
            contentView.activeContentWidth = nil
            panel.invalidateCursorRects(for: contentView)
        }
    }

    private func applyPanelFrame(to targetSize: CGSize, mouseLocation: CGPoint?) {
        let currentFrame = panel.frame
        guard abs(targetSize.width - currentFrame.width) > 0.5 || abs(targetSize.height - currentFrame.height) > 0.5 else {
            updateHoverLocation(at: mouseLocation)
            return
        }
        let newFrame = NSRect(x: currentFrame.origin.x, y: currentFrame.origin.y, width: targetSize.width, height: targetSize.height)
        panel.setFrame(newFrame, display: true)
        updateHoverLocation(at: mouseLocation)
    }

    /// Updates SubBarHoverState to the mouse position within the resized or moved window.
    public func updateHoverLocation(at screenLocation: CGPoint? = nil) {
        guard panel.isVisible, let contentView = panel.contentView else {
            SubBarHoverState.shared.boundsWidth = nil
            SubBarHoverState.shared.location = nil
            return
        }
        SubBarHoverState.shared.boundsWidth = contentView.bounds.width
        let mouseLoc = screenLocation ?? NSEvent.mouseLocation
        if shouldFreezePointerHover?(mouseLoc) == true {
            SubBarHoverState.shared.location = nil
            return
        }
        let overContent = isOverContent(mouseLoc)
        if SubBarHoverState.shared.usesGlobalMouseMonitoring {
            panel.ignoresMouseEvents = !overContent
        }
        let windowPoint = panel.convertPoint(fromScreen: mouseLoc)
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
    }
}

/// The inner content view rendered in SubBarPanel.
private struct SubBarContentView: View {
    let groupID: String
    let subActions: [any Action]
    let settingsStore: SettingsStore
    let effectiveTheme: String
    let effectiveColorScheme: ColorScheme
    let scale: CGFloat
    let screenWidth: CGFloat?
    let context: ActionContext
    let presenter: any ActionPresenting
    @ObservedObject var modeStore: PopupModeStore
    let onResult: @MainActor @Sendable (ActionResult) -> Void
    let onRunAI: @MainActor @Sendable (String) -> Void
    let onRunLoadingAction: @MainActor @Sendable (any Action, ActionResultDelivery.ClickIntent) -> Void
    let onWillPerformAction: @MainActor @Sendable (any Action, ActionResultDelivery.ClickIntent) -> Bool
    let onActionPerformed: @MainActor @Sendable (String) -> Void
    let onClickIntent: @MainActor @Sendable () -> ActionResultDelivery.ClickIntent
    let onPointerSelectedTarget: (@MainActor @Sendable (PopupHoverTarget, Int) -> Void)?
    let onPageChanged: (@MainActor @Sendable (Int) -> Void)?
    let onHoverChange: @MainActor @Sendable (Bool) -> Void
    let onPaginationAnchor: (@MainActor (PopupPanel.HorizontalAnchor, CGFloat?) -> Bool)?
    let onContentSizeChange: (@MainActor (CGSize) -> Void)?
    /// Shows a sub-bar button's hover tooltip: (text, button frame in popupHoverSpace, theme token, isDark).
    let onShowTooltip: @MainActor (String, CGRect, String, Bool) -> Void
    /// Hides the screen-space hover tooltip.
    let onHideTooltip: @MainActor () -> Void

    @Setting(SettingKey.popupPageSize) private var pageSize
    @State private var currentPage: Int = 0
    @State private var pageDirection: Int = 1
    private let hoverState: SubBarHoverState = .shared
    @State private var hoveredTarget: PopupHoverTarget? = nil
    @State private var tooltipPresenter = TooltipPresenter()
    @State private var hoverFrames: [PopupHoverTarget: CGRect] = [:]
    @State private var hoverSpaceWidth: CGFloat = 0
    @State private var hoverSpaceMinX: CGFloat? = nil
    @State private var pageFlipGeneration: Int = 0

    init(
        groupID: String,
        subActions: [any Action],
        settingsStore: SettingsStore,
        effectiveTheme: String,
        effectiveColorScheme: ColorScheme,
        scale: CGFloat,
        screenWidth: CGFloat?,
        context: ActionContext,
        presenter: any ActionPresenting,
        modeStore: PopupModeStore,
        onResult: @escaping @MainActor @Sendable (ActionResult) -> Void,
        onRunAI: @escaping @MainActor @Sendable (String) -> Void,
        onRunLoadingAction: @escaping @MainActor @Sendable (any Action, ActionResultDelivery.ClickIntent) -> Void,
        onWillPerformAction: @escaping @MainActor @Sendable (any Action, ActionResultDelivery.ClickIntent) -> Bool,
        onActionPerformed: @escaping @MainActor @Sendable (String) -> Void,
        onClickIntent: @escaping @MainActor @Sendable () -> ActionResultDelivery.ClickIntent,
        onPointerSelectedTarget: (@MainActor @Sendable (PopupHoverTarget, Int) -> Void)?,
        onPageChanged: (@MainActor @Sendable (Int) -> Void)?,
        onHoverChange: @escaping @MainActor @Sendable (Bool) -> Void,
        onPaginationAnchor: (@MainActor (PopupPanel.HorizontalAnchor, CGFloat?) -> Bool)?,
        onContentSizeChange: (@MainActor (CGSize) -> Void)?,
        onShowTooltip: @escaping @MainActor (String, CGRect, String, Bool) -> Void,
        onHideTooltip: @escaping @MainActor () -> Void
    ) {
        self.groupID = groupID
        self.subActions = subActions
        self.settingsStore = settingsStore
        _pageSize = Setting(SettingKey.popupPageSize, store: settingsStore)
        self.effectiveTheme = effectiveTheme
        self.effectiveColorScheme = effectiveColorScheme
        self.scale = scale
        self.screenWidth = screenWidth
        self.context = context
        self.presenter = presenter
        self._modeStore = ObservedObject(wrappedValue: modeStore)
        let nav = modeStore.keyboardNavigation
        let initialPage = (nav.isActive && nav.zone == .subBar) ? nav.subBarPage : 0
        self._currentPage = State(initialValue: initialPage)
        self.onResult = onResult
        self.onRunAI = onRunAI
        self.onRunLoadingAction = onRunLoadingAction
        self.onWillPerformAction = onWillPerformAction
        self.onActionPerformed = onActionPerformed
        self.onClickIntent = onClickIntent
        self.onPointerSelectedTarget = onPointerSelectedTarget
        self.onPageChanged = onPageChanged
        self.onHoverChange = onHoverChange
        self.onPaginationAnchor = onPaginationAnchor
        self.onContentSizeChange = onContentSizeChange
        self.onShowTooltip = onShowTooltip
        self.onHideTooltip = onHideTooltip
    }

    private var cornerRadius: CGFloat { PopupMetrics.popupCornerRadius * scale }

    var body: some View {
        // Notify keyboard state synchronously on page tap so a resize hover update runs against the new page.
        let pageBinding = Binding<Int>(
            get: { currentPage },
            set: { newPage in
                let clamped = max(0, newPage)
                guard clamped != currentPage else { return }
                currentPage = clamped
                onPageChanged?(clamped)
            }
        )
        let subBar = GroupSubActionBarView(
            settingsStore: settingsStore,
            subActions: subActions,
            currentPage: pageBinding,
            pageDirection: $pageDirection,
            hoverState: hoverState,
            modeStore: modeStore,
            onResult: onResult,
            onRunAI: onRunAI,
            onRunLoadingAction: onRunLoadingAction,
            onWillPerformAction: onWillPerformAction,
            onActionPerformed: onActionPerformed,
            onClickIntent: onClickIntent,
            onHoverTarget: { target, isHovering in
                if isHovering {
                    hoveredTarget = target
                } else if hoveredTarget == target {
                    hoveredTarget = nil
                }
            },
            onPaginationAnchor: onPaginationAnchor,
            context: context,
            presenter: presenter,
            effectiveTheme: effectiveTheme,
            hoveredTarget: hoveredTarget,
            scale: scale,
            screenWidth: screenWidth
        )

        let styledSubBar = subBar
            .popupCardChrome(
                cornerRadius: cornerRadius,
                effectiveTheme: effectiveTheme,
                colorScheme: effectiveColorScheme
            )

        styledSubBar
            .environment(\.colorScheme, effectiveColorScheme)
            .environment(\.popupEffectiveTheme, effectiveTheme)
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
                maxWidth: .infinity,
                alignment: modeStore.subBarPaginationHorizontalAnchor.swiftUIAlignment
            )
            .coordinateSpace(name: "popupPanelSpace")
            .animation(nil, value: modeStore.subBarPaginationHorizontalAnchor)
            .onPreferenceChange(PopupHoverFramePreferenceKey.self) { snapshot in
                let framesChanged = snapshot.frames != hoverFrames
                    || snapshot.spaceWidth != hoverSpaceWidth
                    || snapshot.spaceMinX != hoverSpaceMinX
                hoverFrames = snapshot.frames
                hoverSpaceWidth = snapshot.spaceWidth
                hoverSpaceMinX = snapshot.spaceMinX
                updateHoveredTarget(for: hoverState.location, allowPointerOverride: false)
                if modeStore.keyboardNavigation.isActive || (framesChanged && tooltipPresenter.isHot && hoveredTarget != nil) {
                    updateTooltip(for: hoveredTarget)
                }
            }
            .onReceive(hoverState.$location) { location in
                updateHoveredTarget(for: location, allowPointerOverride: true)
            }
            .onChange(of: modeStore.subBarPaginationHorizontalAnchor) { _, _ in
                updateHoveredTarget(for: hoverState.location, allowPointerOverride: false)
            }
            .onAppear {
                syncSubBarKeyboardHighlight(modeStore.keyboardNavigation)
            }
            .onChange(of: modeStore.keyboardNavigation) { _, nav in
                syncSubBarKeyboardHighlight(nav)
            }
            .onChange(of: modeStore.pageStepRequest) { _, request in
                guard let request, request.surface == .subBar else { return }
                stepSubBarPage(by: request.delta)
            }
            .onChange(of: currentPage) { _, _ in
                if modeStore.keyboardNavigation.isActive {
                    updateTooltip(for: hoveredTarget)
                }
            }
            .onChange(of: modeStore.inlineResults) { _, _ in
                modeStore.subBarNavigationLayout = PopupSubBarNavigationLayout.build(groupID: groupID, subPages: liveSubPages)
                if hoveredTarget != nil {
                    updateTooltip(for: hoveredTarget)
                }
            }
        .contentShape(Rectangle())
        .onHover { isHovering in
            onHoverChange(isHovering)
        }
        .onChange(of: hoveredTarget) { _, newTarget in
            updateTooltip(for: newTarget)
        }
        .onDisappear {
            tooltipPresenter.reset { onHideTooltip() }
        }
    }

    private var liveSubPages: [[any Action]] {
        GroupSubActionBarView.resolvePages(
            actions: subActions,
            inlineResults: modeStore.inlineResults,
            screenWidth: screenWidth,
            scale: scale,
            pageSize: pageSize,
            presenter: presenter
        )
    }

    private var activePageSubActions: [any Action] {
        let pages = liveSubPages
        guard !pages.isEmpty else { return subActions }
        let clamped = max(0, min(currentPage, pages.count - 1))
        return pages[clamped]
    }

    private func expectedPanelWidth(forPage pageIndex: Int) -> CGFloat? {
        let pages = liveSubPages
        guard pages.indices.contains(pageIndex) else { return nil }
        let contentWidth = GroupSubActionBarView.measuredPageWidth(
            actions: pages[pageIndex],
            inlineResults: modeStore.inlineResults,
            hasLeftChevron: pageIndex > 0,
            hasRightChevron: pageIndex < pages.count - 1,
            scale: scale,
            presenter: presenter
        ) + 2 * PopupMetrics.subBarEndInset * scale
        return contentWidth + 2 * PopupMetrics.popupShadowInset + 64 * scale
    }

    private func stepSubBarPage(by delta: Int) {
        guard delta != 0 else { return }
        let target = PopupPageLayout.steppedPage(
            currentPage: currentPage,
            delta: delta,
            pageCount: liveSubPages.count
        )
        guard target != currentPage else { return }
        pageDirection = delta > 0 ? 1 : -1
        pageFlipGeneration += 1
        let generation = pageFlipGeneration
        let anchor = modeStore.subBarPaginationHorizontalAnchor
        let didPreExpand = onPaginationAnchor?(anchor, expectedPanelWidth(forPage: target)) ?? false
        let performFlip = {
            guard generation == pageFlipGeneration else { return }
            tooltipPresenter.reset { onHideTooltip() }
            withAnimation(PopupMetrics.pageSpring) {
                currentPage = target
            }
            onPageChanged?(target)
        }
        if didPreExpand {
            DispatchQueue.main.async(execute: performFlip)
        } else {
            performFlip()
        }
    }

    private var barOriginX: CGFloat {
        if let hoverSpaceMinX {
            return max(0, hoverSpaceMinX)
        }
        return modeStore.subBarPaginationHorizontalAnchor.barOriginX(
            panelWidth: hoverState.boundsWidth,
            contentWidth: hoverSpaceWidth
        )
    }

    private func syncSubBarKeyboardHighlight(_ nav: PopupKeyboardNavigationState) {
        guard nav.isActive else { return }
        let originX = barOriginX
        let pointerTarget = hoverState.location.flatMap { point -> PopupHoverTarget? in
            let localPoint = CGPoint(x: point.x - originX, y: point.y)
            return hoverFrames.first(where: { $0.value.contains(localPoint) })?.key
        }
        if nav.zone == .subBar {
            if nav.subBarPage != currentPage {
                let targetPage = nav.subBarPage
                pageDirection = targetPage > currentPage ? 1 : -1
                pageFlipGeneration += 1
                let generation = pageFlipGeneration
                let anchor = modeStore.subBarPaginationHorizontalAnchor
                let didPreExpand = onPaginationAnchor?(anchor, expectedPanelWidth(forPage: targetPage)) ?? false
                let performFlip = {
                    guard generation == pageFlipGeneration else { return }
                    tooltipPresenter.reset { onHideTooltip() }
                    withAnimation(PopupMetrics.pageSpring) {
                        currentPage = targetPage
                    }
                }
                if didPreExpand {
                    DispatchQueue.main.async(execute: performFlip)
                } else {
                    performFlip()
                }
            }
            let desiredTarget: PopupHoverTarget? = {
                if case .chevron = pointerTarget {
                    return pointerTarget
                }
                return nav.subBarTarget
            }()
            if hoveredTarget != desiredTarget {
                hoveredTarget = desiredTarget
            }
            updateTooltip(for: desiredTarget)
        } else if pointerTarget == nil {
            if hoveredTarget != nil {
                hoveredTarget = nil
            }
        }
    }

    private func reportContentSize(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        onContentSizeChange?(size)
        if modeStore.keyboardNavigation.isActive {
            updateTooltip(for: hoveredTarget)
        }
    }

    private func updateHoveredTarget(for location: CGPoint?, allowPointerOverride: Bool = true) {
        let originX = barOriginX
        let target = location.flatMap { point -> PopupHoverTarget? in
            let localPoint = CGPoint(x: point.x - originX, y: point.y)
            return hoverFrames.first(where: { $0.value.contains(localPoint) })?.key
        }
        if modeStore.keyboardNavigation.isActive {
            if let target {
                switch target {
                case .chevron, .search:
                    if target != hoveredTarget {
                        hoveredTarget = target
                    }
                    return
                case .action, .subAction, .completion:
                    guard allowPointerOverride else {
                        syncSubBarKeyboardHighlight(modeStore.keyboardNavigation)
                        return
                    }
                    onPointerSelectedTarget?(target, currentPage)
                    if target != hoveredTarget {
                        hoveredTarget = target
                    }
                    return
                }
            }
            syncSubBarKeyboardHighlight(modeStore.keyboardNavigation)
            return
        }
        guard target != hoveredTarget else { return }
        hoveredTarget = target
    }

    private func tooltipText(for target: PopupHoverTarget) -> String? {
        switch target {
        case .subAction(let index):
            let visible = activePageSubActions
            guard index >= 0, index < visible.count else { return nil }
            return visible[index].displayTitle(using: presenter)
        default:
            return nil
        }
    }

    private func updateTooltip(for target: PopupHoverTarget?) {
        let text = target.flatMap { tooltipText(for: $0) }
        tooltipPresenter.update(
            text: text,
            show: { [onShowTooltip, effectiveTheme, isDark = effectiveColorScheme == .dark] in
                guard let target,
                      let text = tooltipText(for: target),
                      let frame = hoverFrames[target]?.offsetBy(dx: barOriginX, dy: 0) else { return }
                onShowTooltip(text, frame, effectiveTheme, isDark)
            },
            hide: { [onHideTooltip] in
                onHideTooltip()
            }
        )
    }
}
