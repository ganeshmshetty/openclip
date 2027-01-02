// PopupPageLayout.swift
// OpenClip
//
// Pure presentation layout engine for width-budgeted page packing across the main popup bar
// and group sub-bar. Dynamically measures item widths (icon-only, text buttons, end caps, chevrons)
// against a configurable max width budget.
import Foundation
import CoreGraphics
import AppKit
import Core

@MainActor
public enum PopupPageLayout {
    /// Chevron button width (normalized baseline at 1.0 scale).
    public static let chevronWidth: CGFloat = 33.5
    /// Line width of the hairline divider before trailing bar controls.
    public static let trailingControlsDividerLineWidth: CGFloat = 1.0
    /// Horizontal padding on each side of the trailing controls divider (normalized baseline at 1.0 scale).
    public static let trailingControlsDividerPadding: CGFloat = 3.0
    /// Total width reserved for the trailing controls divider at a given scale.
    public static func trailingControlsDividerWidth(scale: CGFloat = 1.0) -> CGFloat {
        trailingControlsDividerLineWidth + 2 * trailingControlsDividerPadding * scale
    }
    /// Main-bar text pill horizontal padding per side (matches `PopupBarActionItemView` default).
    public static let defaultTextHorizontalPadding: CGFloat = 7.0
    /// Max text width for `.icon`/`.title` pills (matches `ActionIconView`).
    private static let maxTextPillContentWidth: CGFloat = 136.0
    /// Max text width for `.both` pills (matches `PopupBarActionLabel`).
    private static let maxBothTitleWidth: CGFloat = 120.0

    private struct TextMeasureKey: Hashable {
        let text: String
        let fontSizeTenths: Int
    }

    private static var textWidthCache: [TextMeasureKey: CGFloat] = [:]

    /// Width of one action button. Inline-result actions size to their rendered typed preview (capped), so pages
    /// never overflow once previews land; before a result lands the button packs at icon width.
    public static func estimatedItemWidth(
        for action: any Action,
        inlineResult: InlineResultValue? = nil,
        scale: CGFloat = 1.0,
        textHorizontalPadding: CGFloat = defaultTextHorizontalPadding,
        presenter: any ActionPresenting = ActionCustomizationManager.shared
    ) -> CGFloat {
        if action.chrome.isInlineResult, let inlineResult {
            let contentWidth = InlineResultLayout.width(for: inlineResult, surface: .bar, scale: scale)
            let padded = contentWidth + 2 * PopupMetrics.inlineResultHorizontalPadding * scale
            return max(PopupMetrics.actionButtonWidth * scale, padded)
        }
        let display = action.barDisplay(using: presenter)
        let icon = action.displayIcon(using: presenter)
        let pillPadding = 2 * textHorizontalPadding * scale
        switch display {
        case .icon:
            if case .text(let text) = icon, !text.isEmpty, !ActionTextIconStyle.isCompactGlyph(text) {
                let measured = min(maxTextPillContentWidth * scale, measuredTextWidth(text, fontSize: 15.0 * scale))
                return max(PopupMetrics.actionButtonWidth * scale, measured + pillPadding)
            }
            return PopupMetrics.actionButtonWidth * scale
        case .title:
            let text: String
            if case .text(let customText) = icon, !customText.isEmpty {
                text = customText
            } else {
                text = action.displayTitle(using: presenter)
            }
            if text.isEmpty || ActionTextIconStyle.isCompactGlyph(text) {
                return PopupMetrics.actionButtonWidth * scale
            }
            let measured = min(maxTextPillContentWidth * scale, measuredTextWidth(text, fontSize: 15.0 * scale))
            return max(PopupMetrics.actionButtonWidth * scale, measured + pillPadding)
        case .both:
            let title = action.displayTitle(using: presenter)
            if title.isEmpty {
                return PopupMetrics.actionButtonWidth * scale
            }
            let iconAndPadding: CGFloat = (14.0 + 5.0 + 18.0) * scale
            let measured = min(maxBothTitleWidth * scale, measuredTextWidth(title, fontSize: 14.0 * scale))
            return max(PopupMetrics.actionButtonWidth * scale, iconAndPadding + measured)
        }
    }

    /// Measured intrinsic width of a one-line label using the system font matching `PopupBarActionLabel`.
    private static func measuredTextWidth(_ text: String, fontSize: CGFloat) -> CGFloat {
        let key = TextMeasureKey(text: text, fontSizeTenths: Int((fontSize * 10).rounded()))
        if let cached = textWidthCache[key] {
            return cached
        }
        let font = NSFont.systemFont(ofSize: fontSize, weight: .regular)
        let width = ceil((text as NSString).size(withAttributes: [.font: font]).width * 10) / 10
        if textWidthCache.count > 512 {
            textWidthCache.removeAll(keepingCapacity: true)
        }
        textWidthCache[key] = width
        return width
    }

    /// Computes width-budgeted pages. Passing `inlineResults` sizes inline buttons at their rendered width.
    /// Leading and trailing widths are reserved for persistent controls.
    public static func computePages(
        actions: [any Action],
        inlineResults: [String: InlineResultValue] = [:],
        leadingWidth: CGFloat = 0,
        trailingWidth: CGFloat = 0,
        trailingDividerWidth: CGFloat = 0,
        maxBudget: CGFloat,
        maxItemsPerPage: Int = Int.max,
        scale: CGFloat = 1.0,
        textHorizontalPadding: CGFloat = defaultTextHorizontalPadding,
        presenter: any ActionPresenting = ActionCustomizationManager.shared
    ) -> [[any Action]] {
        guard !actions.isEmpty else { return [[]] }

        let effectiveMaxItems: Int
        if maxItemsPerPage == Int.max {
            effectiveMaxItems = Int.max
        } else if maxItemsPerPage <= 0 {
            effectiveMaxItems = 6
        } else {
            effectiveMaxItems = max(1, maxItemsPerPage)
        }

        let effectiveChevron = chevronWidth * scale
        let totalActionsWidth = actions.reduce(CGFloat(0)) { sum, action in
            sum + estimatedItemWidth(
                for: action,
                inlineResult: inlineResults[action.id],
                scale: scale,
                textHorizontalPadding: textHorizontalPadding,
                presenter: presenter
            )
        }

        // Everything fits on one page: no pagination chevrons needed.
        let singlePageTrailingOverhead = trailingWidth + (trailingWidth > 0 ? trailingDividerWidth : 0)
        if actions.count <= effectiveMaxItems && (leadingWidth + singlePageTrailingOverhead + totalActionsWidth <= maxBudget) {
            return [actions]
        }

        var pages: [[any Action]] = []
        var currentPage: [any Action] = []
        var currentActionsWidth: CGFloat = 0

        for (index, action) in actions.enumerated() {
            let itemWidth = estimatedItemWidth(
                for: action,
                inlineResult: inlineResults[action.id],
                scale: scale,
                textHorizontalPadding: textHorizontalPadding,
                presenter: presenter
            )
            let isFirstInPage = currentPage.isEmpty
            let hasLeft = !pages.isEmpty
            let remainingAfterThis = actions.count - 1 - index
            let neededChevrons = (hasLeft ? effectiveChevron : 0) + (remainingAfterThis > 0 ? effectiveChevron : 0)
            let hasTrailingControls = trailingWidth > 0 || neededChevrons > 0
            let pageFixedOverhead = leadingWidth + trailingWidth + neededChevrons + (hasTrailingControls ? trailingDividerWidth : 0)

            let wouldExceedBudget = currentActionsWidth + itemWidth + pageFixedOverhead > maxBudget
            let wouldExceedCount = currentPage.count >= effectiveMaxItems

            if !isFirstInPage && (wouldExceedBudget || wouldExceedCount) {
                pages.append(currentPage)
                currentPage = [action]
                currentActionsWidth = itemWidth
            } else {
                currentPage.append(action)
                currentActionsWidth += itemWidth
            }
        }

        if !currentPage.isEmpty {
            pages.append(currentPage)
        }

        return pages.isEmpty ? [[]] : pages
    }

    /// Wraps a page step around the available pages; positive moves forward, negative moves back.
    public static func steppedPage(currentPage: Int, delta: Int, pageCount: Int) -> Int {
        guard pageCount > 1 else { return 0 }
        let step = delta == 0 ? 0 : (delta > 0 ? 1 : -1)
        let clampedCurrent = max(0, min(currentPage, pageCount - 1))
        return (clampedCurrent + step + pageCount) % pageCount
    }

    /// Measures the total horizontal width in points for a given page configuration.
    public static func measuredBarWidth(
        actions: [any Action],
        inlineResults: [String: InlineResultValue] = [:],
        hasLeftChevron: Bool,
        hasRightChevron: Bool,
        leadingWidth: CGFloat = 0,
        trailingWidth: CGFloat = 0,
        trailingDividerWidth: CGFloat = 0,
        scale: CGFloat = 1.0,
        textHorizontalPadding: CGFloat = defaultTextHorizontalPadding,
        presenter: any ActionPresenting = ActionCustomizationManager.shared
    ) -> CGFloat {
        let actionsWidth = actions.reduce(CGFloat(0)) { sum, action in
            sum + estimatedItemWidth(
                for: action,
                inlineResult: inlineResults[action.id],
                scale: scale,
                textHorizontalPadding: textHorizontalPadding,
                presenter: presenter
            )
        }
        let chevronsWidth = (hasLeftChevron ? chevronWidth * scale : 0) + (hasRightChevron ? chevronWidth * scale : 0)
        let hasTrailingControls = hasLeftChevron || hasRightChevron || trailingWidth > 0
        let dividerWidth = (!actions.isEmpty && hasTrailingControls) ? trailingDividerWidth : 0
        return leadingWidth + trailingWidth + actionsWidth + chevronsWidth + dividerWidth
    }
}
