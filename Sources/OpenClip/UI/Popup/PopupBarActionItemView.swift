// PopupBarActionItemView.swift
// OpenClip
//
// Shared action button, chevron button, local-hover fallback, and tooltip coordinate forwarding
// for the main popup bar and group sub-bar.
import AppKit
import SwiftUI
import Core

@MainActor
enum PopupBarHover {
    static func useLocalFallback(
        for target: PopupHoverTarget,
        isHovering: Bool,
        isStatic: Bool = false,
        usesGlobalMouseMonitoring: Bool,
        isKeyboardNavigationActive: Bool,
        hoverLocation: CGPoint?,
        onUpdate: (PopupHoverTarget, Bool) -> Void
    ) {
        // The location-driven path owns highlights and dwell; SwiftUI can emit a spurious exit during relayout.
        guard !isStatic, !usesGlobalMouseMonitoring else { return }
        if isKeyboardNavigationActive, hoverLocation == nil { return }
        onUpdate(target, isHovering)
    }
}

@MainActor
enum PopupTooltipCoordinator {
    static func screenFrame(for localFrame: CGRect, in panel: NSPanel?) -> NSRect {
        guard let panel, let contentView = panel.contentView else { return .zero }
        let viewRect = NSRect(x: localFrame.minX, y: localFrame.minY, width: localFrame.width, height: localFrame.height)
        let windowRect = contentView.convert(viewRect, to: nil)
        return panel.convertToScreen(windowRect)
    }

    static func present(
        text: String,
        localFrame: CGRect,
        in panel: NSPanel?,
        tooltipController: TooltipPanelController,
        avoidanceRects: [CGRect],
        effectiveTheme: String,
        isDark: Bool
    ) {
        guard let panel, panel.isVisible else { return }
        let targetScreenFrame = screenFrame(for: localFrame, in: panel)
        guard !targetScreenFrame.isEmpty else { return }
        tooltipController.show(
            text: text,
            targetScreenFrame: targetScreenFrame,
            avoidanceRects: avoidanceRects,
            effectiveTheme: effectiveTheme,
            isDark: isDark,
            maxWidth: panel.frame.width - 32
        )
    }
}

@MainActor
struct PopupBarActionItemView: View {
    let action: any Action
    let target: PopupHoverTarget
    let presenter: any ActionPresenting
    let inlineResult: InlineResultValue?
    let effectiveTheme: String
    let colorScheme: ColorScheme
    let scale: CGFloat
    let isHovered: Bool
    var isActiveParent: Bool = false
    var showsGroupIndicator: Bool = false
    var isActiveGroup: Bool = false
    var subBarAbove: Bool = false
    var leadingEdge: Bool = false
    var trailingEdge: Bool = false
    var outerInset: CGFloat = 3
    var textHorizontalPadding: CGFloat = 7.0
    var labelMaxWidth: CGFloat? = nil
    var showsDisplayOnlyHelp: Bool = false
    var shortcutDigit: Int? = nil
    let hoverNamespace: Namespace.ID
    var hoverMatchedID: String? = "barHover"
    let onTap: () -> Void
    let onHoverChange: (Bool) -> Void

    private var buttonWidth: CGFloat { PopupMetrics.actionButtonWidth * scale }
    private var barButtonHeight: CGFloat { PopupMetrics.barButtonHeight * scale }

    private var restForeground: Color {
        PopupThemeModel.restForeground(for: effectiveTheme)
    }

    private var foregroundColor: Color {
        (isHovered && !action.chrome.displayOnly) ? .white : restForeground
    }

    private var backgroundColor: Color {
        if action.chrome.displayOnly {
            return .clear
        }
        if isHovered {
            return PopupThemeModel.barHoverFill
        }
        if isActiveParent {
            return colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08)
        }
        return .clear
    }

    private var accessibilityTitle: String {
        let title = action.displayTitle(using: presenter)
        if action.chrome.isInlineResult, let resolved = inlineResult {
            return InlineResultLayout.accessibilityLabel(
                title: title,
                value: resolved,
                displayOnly: action.chrome.displayOnly
            )
        }
        return title
    }

    var body: some View {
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

        let labelView = Group {
            if action.chrome.isInlineResult, let resolved = inlineResult {
                InlineResultLabel(
                    value: resolved,
                    surface: .bar,
                    scale: scale,
                    foreground: foregroundColor
                )
                .padding(.horizontal, PopupMetrics.inlineResultHorizontalPadding * scale)
                .offset(x: inlineHighlightInsets.contentOffset * scale)
                .frame(minWidth: buttonWidth, minHeight: barButtonHeight)
                .popupBarHighlight(
                    backgroundColor,
                    scale: scale,
                    isText: true,
                    leadingEdge: leadingEdge,
                    trailingEdge: trailingEdge,
                    outerInset: outerInset,
                    isHovered: isHovered,
                    namespace: hoverNamespace,
                    matchedID: hoverMatchedID
                )
                .helpIfPresent((showsDisplayOnlyHelp && action.chrome.displayOnly) ? resolved.rawValue : nil)
                .transition(.opacity)
            } else {
                PopupBarActionLabel(
                    icon: resolvedIcon,
                    title: resolvedTitle,
                    display: barDisplay,
                    scale: scale,
                    textHorizontalPadding: textHorizontalPadding
                )
                .foregroundColor(foregroundColor)
                .offset(x: iconHighlightInsets.contentOffset * scale)
                .frame(minWidth: buttonWidth, maxWidth: labelMaxWidth, minHeight: barButtonHeight)
                .popupBarHighlight(
                    backgroundColor,
                    scale: scale,
                    isText: isPillLabel,
                    leadingEdge: leadingEdge,
                    trailingEdge: trailingEdge,
                    outerInset: outerInset,
                    isHovered: isHovered,
                    namespace: hoverNamespace,
                    matchedID: hoverMatchedID
                )
                .overlay(alignment: subBarAbove ? .top : .bottom) {
                    if showsGroupIndicator && !isHovered && !isActiveGroup {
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
                    colorScheme: colorScheme
                )
            }
        }
        .contentShape(Rectangle())

        Button(action: onTap) {
            labelView
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityTitle)
        .popupHoverTarget(target)
        .onHover(perform: onHoverChange)
        .animation(PopupMetrics.inlineSpring, value: inlineResult)
    }
}

@MainActor
struct PopupBarChevronButton: View {
    let systemImage: String
    let target: PopupHoverTarget
    let label: LocalizedStringKey
    let effectiveTheme: String
    let scale: CGFloat
    var fontSize: CGFloat = 14
    var fontWeight: Font.Weight = .medium
    var leadingEdge: Bool = false
    var trailingEdge: Bool = false
    var outerInset: CGFloat = 3
    let isHovered: Bool
    let hoverNamespace: Namespace.ID
    var hoverMatchedID: String? = "barHover"
    let action: () -> Void
    let onHoverChange: (Bool) -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: fontSize * scale, weight: fontWeight))
                .contentTransition(.identity)
                .animation(nil, value: systemImage)
                .foregroundColor(isHovered ? .white : PopupThemeModel.restForeground(for: effectiveTheme))
                .frame(width: PopupPageLayout.chevronWidth * scale, height: PopupMetrics.barButtonHeight * scale)
                .popupBarHighlight(
                    isHovered ? PopupThemeModel.barHoverFill : .clear,
                    scale: scale,
                    leadingEdge: leadingEdge,
                    trailingEdge: trailingEdge,
                    outerInset: outerInset,
                    isHovered: isHovered,
                    namespace: hoverNamespace,
                    matchedID: hoverMatchedID
                )
                .contentShape(Rectangle())
                // Isolate the parent HStack's animated position from the inner glyph identity cut
                // so swapping chevron directions stays instant without stripping the button's frame spring.
                .geometryGroup()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .popupHoverTarget(target)
        .onHover(perform: onHoverChange)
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
