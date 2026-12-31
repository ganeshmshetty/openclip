// ResultCardSizingEngine.swift
// OpenClip
//
// Pure sizing inputs, memoization, and layout geometry calculations for ResultCardView.
import AppKit
import Core
import CoreGraphics

struct ResultCardSizingInput: Equatable {
    var measuredText: String
    var title: String
    var presentation: ResultPresentation?
    var showsDiff: Bool
    var hasDiff: Bool
    var showsFollowUp: Bool
    var rendersMarkdown: Bool
    var isTypedVisualResult: Bool
    var hasFile: Bool
    var fileKind: FileOutputKind?
    var previewFileText: String?
    var previewFileTextFailed: Bool
    var previewImageSize: CGSize?
    var previewPDFPageSize: CGSize?
    var scale: CGFloat
    var maxSize: CGSize?
    var isUserSized: Bool
    var renderedBodyHeight: CGFloat?
}

struct ResultCardSizingMetrics: Equatable {
    let width: CGFloat
    let height: CGFloat
    let naturalTextWidth: CGFloat
    let naturalHeaderWidth: CGFloat
    let fileTextNaturalWidth: CGFloat
    let fileTextMeasuredHeight: CGFloat
    let naturalContentHeight: CGFloat
    let headerTotalHeight: CGFloat
    let bottomInset: CGFloat
    let horizontalTextInset: CGFloat
}

@MainActor
final class ResultCardSizingMemo {
    private var cachedInput: ResultCardSizingInput?
    private var cachedMetrics: ResultCardSizingMetrics?
    private(set) var calculationCount = 0

    func metrics(
        for input: ResultCardSizingInput,
        compute: (ResultCardSizingInput) -> ResultCardSizingMetrics
    ) -> ResultCardSizingMetrics {
        if let cachedInput, cachedInput == input, let cachedMetrics {
            return cachedMetrics
        }
        let metrics = compute(input)
        calculationCount += 1
        cachedInput = input
        cachedMetrics = metrics
        return metrics
    }
}

enum ResultCardSizingEngine {
    static let horizontalTextInset: CGFloat = 16.0
    static let followUpCardMinWidth: CGFloat = 340.0
    static let followUpCardMaxWidth: CGFloat = 400.0
    static let followUpMaxWidthCollapsed: CGFloat = 160.0
    static let headerTopPadding: CGFloat = 8.0
    static let headerTotalHeight: CGFloat = 44.0
    static let baseBottomInset: CGFloat = 46.0
    static let followUpFieldHeight: CGFloat = 28.0

    static func cardWidth(
        naturalTextWidth: CGFloat,
        showsFollowUp: Bool,
        isUserSized: Bool,
        userWidth: CGFloat?,
        scale: CGFloat = 1.0
    ) -> CGFloat {
        let minWidth: CGFloat = (showsFollowUp ? followUpCardMinWidth : PopupMetrics.aiCardMinWidth) * scale
        let maxWidth: CGFloat = userWidth ?? ((showsFollowUp ? followUpCardMaxWidth : PopupMetrics.aiCardIdealWidth) * scale)
        if isUserSized, let userWidth { return max(userWidth, minWidth) }
        return bounded(naturalTextWidth, min: minWidth, max: max(minWidth, maxWidth))
    }

    static func sizingMetrics(for input: ResultCardSizingInput) -> ResultCardSizingMetrics {
        let scale = input.scale
        let inset = Self.horizontalTextInset * scale
        let headerTotalHeight = Self.headerTotalHeight * scale
        let bottomInset = Self.baseBottomInset * scale

        let effectiveFileKind: FileOutputKind? = input.fileKind.map { kind in
            if kind == .text, input.previewFileTextFailed { return .other }
            return kind
        }

        if input.isUserSized, let maxSize = input.maxSize {
            let width: CGFloat
            if let kind = effectiveFileKind {
                switch kind {
                case .image, .pdf:
                    width = maxSize.width
                case .text:
                    width = cardWidth(
                        naturalTextWidth: 0,
                        showsFollowUp: input.showsFollowUp,
                        isUserSized: true,
                        userWidth: maxSize.width,
                        scale: scale
                    )
                case .other:
                    width = max(maxSize.width, 340 * scale)
                }
            } else {
                width = cardWidth(
                    naturalTextWidth: 0,
                    showsFollowUp: input.showsFollowUp,
                    isUserSized: true,
                    userWidth: maxSize.width,
                    scale: scale
                )
            }
            return ResultCardSizingMetrics(
                width: width,
                height: maxSize.height,
                naturalTextWidth: 0,
                naturalHeaderWidth: 0,
                fileTextNaturalWidth: 0,
                fileTextMeasuredHeight: 0,
                naturalContentHeight: 0,
                headerTotalHeight: headerTotalHeight,
                bottomInset: bottomInset,
                horizontalTextInset: inset
            )
        }

        let bodyFont = NSFont.systemFont(ofSize: 13.5 * scale, weight: .regular)
        let codeFont = NSFont.monospacedSystemFont(ofSize: 13 * scale, weight: .regular)
        let fileTextFont = NSFont.monospacedSystemFont(ofSize: 12 * scale, weight: .regular)
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = 3.5 * scale

        func trimmed(_ value: String?) -> String {
            (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let bodyText = trimmed(input.measuredText)
        let isCode = input.presentation == .code && !input.showsDiff
        let naturalTextWidth: CGFloat
        if bodyText.isEmpty {
            naturalTextWidth = 0
        } else {
            let rect = (bodyText as NSString).boundingRect(
                with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: isCode ? codeFont : bodyFont, .paragraphStyle: paragraphStyle]
            )
            // A point of slack so SwiftUI's own line breaking never wraps the measured line.
            naturalTextWidth = ceil(rect.width) + 2 * inset + 1
        }

        let titleText = trimmed(input.title)
        let naturalHeaderWidth: CGFloat
        if titleText.isEmpty {
            naturalHeaderWidth = PopupMetrics.aiCardMinWidth * scale
        } else {
            let titleFont = NSFont.systemFont(ofSize: 13 * scale, weight: .semibold)
            let rect = (titleText as NSString).boundingRect(
                with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin],
                attributes: [.font: titleFont]
            )
            // Padding, back button, icon, gaps, and min spacer.
            let baseChrome: CGFloat = (28 + 22 + 8 + 13 + 7 + 8) * scale
            // Right controls: 74 with diff, 48 without.
            let controlsWidth: CGFloat = ((input.hasDiff && !input.hasFile && !input.isTypedVisualResult) ? 74 : 48) * scale
            naturalHeaderWidth = ceil(rect.width) + baseChrome + controlsWidth
        }

        let fileText = trimmed(input.previewFileText)
        let fileTextNaturalWidth: CGFloat
        if fileText.isEmpty {
            fileTextNaturalWidth = 0
        } else {
            let rect = (fileText as NSString).boundingRect(
                with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: fileTextFont]
            )
            fileTextNaturalWidth = ceil(rect.width) + 2 * inset + 1
        }

        let width: CGFloat
        if let kind = effectiveFileKind {
            switch kind {
            case .image:
                width = imageCardSize(
                    imageSize: input.previewImageSize,
                    userSize: input.maxSize,
                    isUserSized: input.isUserSized
                ).width
            case .pdf:
                width = imageCardSize(
                    imageSize: input.previewPDFPageSize,
                    userSize: input.maxSize,
                    isUserSized: input.isUserSized
                ).width
            case .text:
                width = cardWidth(
                    naturalTextWidth: fileTextNaturalWidth,
                    showsFollowUp: input.showsFollowUp,
                    isUserSized: input.isUserSized,
                    userWidth: input.maxSize?.width,
                    scale: scale
                )
            case .other:
                if let userWidth = input.maxSize?.width {
                    width = max(userWidth, 340 * scale)
                } else {
                    width = 370.0 * scale
                }
            }
        } else {
            let neededWidth = input.isUserSized ? naturalTextWidth : max(naturalTextWidth, naturalHeaderWidth)
            width = cardWidth(
                naturalTextWidth: neededWidth,
                showsFollowUp: input.showsFollowUp,
                isUserSized: input.isUserSized,
                userWidth: input.maxSize?.width,
                scale: scale
            )
        }

        let fileTextMeasuredHeight: CGFloat
        if fileText.isEmpty {
            fileTextMeasuredHeight = PopupMetrics.aiCardMinHeight * scale
        } else {
            let availableWidth = width - 2 * inset
            let rect = (fileText as NSString).boundingRect(
                with: CGSize(width: availableWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: fileTextFont]
            )
            fileTextMeasuredHeight = ceil(rect.height) + headerTotalHeight + bottomInset + 16.0 * scale
        }

        let naturalContentHeight: CGFloat
        if input.isTypedVisualResult {
            naturalContentHeight = PopupMetrics.typedCardNaturalHeight * scale
        } else if input.rendersMarkdown, !input.showsDiff,
                  let measured = input.renderedBodyHeight, measured > 0 {
            // Rendered Markdown is shorter than its source; use the measured layout height once reported.
            naturalContentHeight = ceil(measured) + headerTotalHeight + bottomInset + 16.0 * scale
        } else if bodyText.isEmpty {
            naturalContentHeight = PopupMetrics.aiCardMinHeight * scale
        } else {
            let availableWidth = width - 2 * inset
            let rect = (bodyText as NSString).boundingRect(
                with: CGSize(width: availableWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: isCode ? codeFont : bodyFont, .paragraphStyle: paragraphStyle]
            )
            naturalContentHeight = ceil(rect.height) + headerTotalHeight + bottomInset + 16.0 * scale
        }

        let maxCardHeight = input.maxSize?.height ?? (PopupMetrics.aiCardMaxHeight * scale)
        let height: CGFloat
        if let kind = effectiveFileKind {
            switch kind {
            case .image:
                height = imageCardSize(
                    imageSize: input.previewImageSize,
                    userSize: input.maxSize,
                    isUserSized: input.isUserSized
                ).height
            case .pdf:
                height = imageCardSize(
                    imageSize: input.previewPDFPageSize,
                    userSize: input.maxSize,
                    isUserSized: input.isUserSized
                ).height
            case .text:
                height = bounded(
                    fileTextMeasuredHeight,
                    min: PopupMetrics.aiCardMinHeight * scale,
                    max: maxCardHeight
                )
            case .other:
                height = 340.0 * scale
            }
        } else {
            height = bounded(
                naturalContentHeight,
                min: PopupMetrics.aiCardMinHeight * scale,
                max: maxCardHeight
            )
        }

        return ResultCardSizingMetrics(
            width: width,
            height: height,
            naturalTextWidth: naturalTextWidth,
            naturalHeaderWidth: naturalHeaderWidth,
            fileTextNaturalWidth: fileTextNaturalWidth,
            fileTextMeasuredHeight: fileTextMeasuredHeight,
            naturalContentHeight: naturalContentHeight,
            headerTotalHeight: headerTotalHeight,
            bottomInset: bottomInset,
            horizontalTextInset: inset
        )
    }

    /// On-screen PDF page size: the crop box (what `PDFView` shows), rotated into display space.
    nonisolated static func displayPageSize(cropBox: CGSize, rotation: Int) -> CGSize {
        rotation % 180 == 0 ? cropBox : CGSize(width: cropBox.height, height: cropBox.width)
    }

    /// Sizes an image card from its aspect ratio; a user-dragged size is honored verbatim.
    static func imageCardSize(
        imageSize: CGSize?,
        userSize: CGSize?,
        isUserSized: Bool
    ) -> CGSize {
        if isUserSized, let userSize {
            return userSize
        }

        let defaultWidth: CGFloat = 370.0
        let defaultHeight: CGFloat = 290.0

        guard let imageSize, imageSize.width > 0, imageSize.height > 0 else {
            if let userWidth = userSize?.width {
                return CGSize(width: max(userWidth, 340.0), height: defaultHeight)
            }
            return CGSize(width: defaultWidth, height: defaultHeight)
        }

        let w = imageSize.width
        let h = imageSize.height

        if w <= 160 && h <= 160 {
            let smallWidth: CGFloat = userSize?.width != nil ? max(userSize!.width, 320.0) : 320.0
            return CGSize(width: smallWidth, height: 240.0)
        }

        let ratio = w / h
        let maxAllowedWidth: CGFloat = userSize?.width != nil ? max(userSize!.width, 460.0) : 460.0
        let maxAllowedHeight: CGFloat = userSize?.height != nil ? max(userSize!.height, 380.0) : 380.0

        let targetWidth: CGFloat
        let targetHeight: CGFloat

        if ratio < 0.85 {
            targetHeight = min(380.0, maxAllowedHeight)
            let neededImageWidth = (targetHeight - 142.0) * ratio
            let idealWidth = neededImageWidth + 2 * horizontalTextInset + 32.0
            targetWidth = bounded(idealWidth, min: 320.0, max: 370.0)
        } else if ratio > 1.35 {
            let baseHeight: CGFloat = ratio > 2.0 ? 250.0 : 275.0
            targetHeight = min(baseHeight, maxAllowedHeight)
            let neededImageWidth = (targetHeight - 142.0) * ratio
            let idealWidth = neededImageWidth + 2 * horizontalTextInset + 24.0
            targetWidth = bounded(idealWidth, min: 370.0, max: maxAllowedWidth)
        } else {
            targetWidth = bounded(350.0, min: 340.0, max: maxAllowedWidth)
            targetHeight = bounded(330.0, min: 290.0, max: maxAllowedHeight)
        }

        return CGSize(width: ceil(targetWidth), height: ceil(targetHeight))
    }

    /// Largest swatch that still leaves the fixed-size hex room inside the body.
    static func colorSwatchSize(for available: CGSize, scale: CGFloat = 1.0) -> CGFloat {
        let height = available.height - (PopupMetrics.colorHexLineHeight + PopupMetrics.colorPreviewSpacing + 2 * PopupMetrics.colorPreviewPadding) * scale
        let width = available.width - 2 * horizontalTextInset * scale
        return max(PopupMetrics.colorSwatchMinSize * scale, min(width, height))
    }

    static func bounded(_ value: CGFloat, min minimum: CGFloat, max maximum: CGFloat) -> CGFloat {
        min(max(value, minimum), max(maximum, minimum))
    }
}
