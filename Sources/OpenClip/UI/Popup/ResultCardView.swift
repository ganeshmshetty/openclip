// ResultCardView.swift
// OpenClip
//
// The native result card shown in content mode in place of the bar. It stays up until Copy, Paste
// or Esc (see PopupWindowController.handleEvent). Its header is a drag handle and its edges are
// resize handles; the size the user settles on caps the content-driven size when the next card opens.
// A follow-up field re-streams the answer in place; the previous answer stays visible while it runs.
import SwiftUI
import AppKit
import PDFKit
import ImageIO
import UniformTypeIdentifiers
import Core
import SDWebImageSVGCoder

private struct FilePreviewMetadata: @unchecked Sendable {
    var image: NSImage?
    var icon: NSImage?
    var sizeText = ""
    var typeText = ""
    var text: String?
    var textFailed = false
    var textTruncated = false
    var pageSize: CGSize?
    var pdfDocument: PDFDocument?
    var pdfFailed = false
}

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

enum ResultCardImagePreview {
    static let maxPixelSize = 1600

    static func isSVG(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "svg"
    }

    static func downsampledImage(at url: URL, maxPixelSize: Int = maxPixelSize) -> NSImage? {
        guard maxPixelSize > 0,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let cappedSize = min(maxPixelSize, sourceMaxPixelDimension(source) ?? maxPixelSize)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: cappedSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(
            cgImage: cgImage,
            size: NSSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))
        )
    }

    static func loadPreviewImage(at url: URL) -> NSImage? {
        if !isSVG(url), let image = downsampledImage(at: url) {
            return image
        }
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        if let image = SDImageSVGCoder.shared.decodedImage(with: data, options: nil) {
            return image
        }
        return NSImage(data: data)
    }

    private static func sourceMaxPixelDimension(_ source: CGImageSource) -> Int? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else { return nil }
        return max(width, height)
    }
}

private enum HoverButtonStyle {
    case header
    case footer
}

private enum HoverButtonShape {
    case circle
    case capsule
    case rectangle
}

private struct ResultCardHoverButton<Label: View>: View {
    let style: HoverButtonStyle
    let shape: HoverButtonShape
    let effectiveTheme: String
    let colorScheme: ColorScheme
    let tint: Color?
    let help: String
    let accessibilityLabel: String?
    let action: @MainActor () -> Void
    @ViewBuilder let label: (_ isHovered: Bool) -> Label
    @State private var isHovered = false

    init(
        style: HoverButtonStyle,
        shape: HoverButtonShape = .rectangle,
        effectiveTheme: String,
        colorScheme: ColorScheme,
        tint: Color? = nil,
        help: String,
        accessibilityLabel: String? = nil,
        action: @escaping @MainActor () -> Void,
        @ViewBuilder label: @escaping (_ isHovered: Bool) -> Label
    ) {
        self.style = style
        self.shape = shape
        self.effectiveTheme = effectiveTheme
        self.colorScheme = colorScheme
        self.tint = tint
        self.help = help
        self.accessibilityLabel = accessibilityLabel
        self.action = action
        self.label = label
    }

    var body: some View {
        Button {
            action()
        } label: {
            styledContent(label(isHovered))
        }
        .buttonStyle(.plain)
        .help(help)
        .modifier(OptionalAccessibilityLabel(label: accessibilityLabel))
        .onHover { isHovered = $0 }
    }

    @ViewBuilder
    private func styledContent(_ content: Label) -> some View {
        switch style {
        case .header:
            applyShape(
                content.popupHeaderButtonChrome(
                    effectiveTheme: effectiveTheme,
                    colorScheme: colorScheme,
                    isHovered: isHovered,
                    tint: tint
                )
            )
        case .footer:
            applyShape(
                content.popupFooterButtonChrome(
                    effectiveTheme: effectiveTheme,
                    colorScheme: colorScheme,
                    isHovered: isHovered,
                    tint: tint
                )
            )
        }
    }

    @ViewBuilder
    private func applyShape<Content: View>(_ content: Content) -> some View {
        switch shape {
        case .circle:
            content.contentShape(Circle())
        case .capsule:
            content.contentShape(Capsule())
        case .rectangle:
            content
        }
    }
}

private struct OptionalAccessibilityLabel: ViewModifier {
    let label: String?

    func body(content: Content) -> some View {
        if let label {
            content.accessibilityLabel(Text(label))
        } else {
            content
        }
    }
}

// MARK: - Card Drag


/// Drag phases from the card or search header. The views only report them; the controller moves the
/// panel. A SwiftUI `DragGesture` drives it because AppKit dragging never receives the press in this
/// borderless hosting view, and the move uses the absolute cursor position, not the gesture translation.
public enum ResultCardDragPhase: Sendable {
    case began
    case changed
    case ended
}

// MARK: - Result Card

enum ResultCardCommand: Equatable {
    case copy
    case toggleDiff
    case save
    case stepVersion(Int)

    init?(event: NSEvent, layout: KeyboardCommandLayout? = nil) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command),
              let key = CommandKeyResolver.commandKey(for: event, layout: layout) else { return nil }
        switch key {
        case "c": self = .copy
        case "d": self = .toggleDiff
        case "s": self = .save
        case "z": self = .stepVersion(flags.contains(.shift) ? 1 : -1)
        default: return nil
        }
    }
}

private struct ResultMarkdownHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

public struct ResultCardView: View {
    public let payload: ResultCardPayload
    /// Paste availability of the target app (from the AX probe); `false` hides the Paste button.
    public let canPaste: Bool?
    public let onExit: @MainActor () -> Void
    /// Esc: closes the card outright (the popup goes away) rather than falling back to the bar.
    public let onDismiss: @MainActor () -> Void
    public let onPaste: @MainActor () -> Void
    public let onCopy: @MainActor () -> Void
    public let onSave: (@MainActor () -> Void)?
    /// Reports a drag of the header handle so the owner can move the panel.
    public let onDrag: @MainActor (ResultCardDragPhase) -> Void
    /// The most room the card may take (the user's remembered resize); `nil` caps at the defaults.
    public let maxSize: CGSize?
    /// True once the user has dragged a resize handle: the card then renders at `maxSize` verbatim.
    public let isUserSized: Bool
    /// Reports a drag of one of the resize handles so the owner can resize the panel and remember
    /// the size. Phases mirror `onDrag`; `.began` is reported exactly once per drag.
    public let onResize: @MainActor (PopupResizeEdge, ResultCardDragPhase) -> Void
    /// Pinned cards skip auto-dismiss until unpinned, copied, pasted or closed with Esc.
    public let isPinned: Bool
    public let scale: CGFloat
    public let onPin: @MainActor () -> Void
    /// Runs a follow-up instruction on the card's current text. nil hides the field.
    public let onFollowUp: (@MainActor (String) -> Void)?
    /// Cancels a follow-up in flight (Esc while refining). nil means Esc always dismisses.
    public let onCancelFollowUp: (@MainActor () -> Void)?
    /// Steps to an earlier (-1) or later (+1) result. nil hides the switcher.
    public let onStepVersion: (@MainActor (Int) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.popupEffectiveTheme) private var environmentEffectiveTheme
    @Setting(SettingKey.popupTheme) private var selectedTheme
    @Setting(SettingKey.popupThemeColor) private var themeColor

    private var effectiveTheme: String {
        if !environmentEffectiveTheme.isEmpty {
            return environmentEffectiveTheme
        }
        return PopupThemeModel.effectiveTheme(
            storedTheme: selectedTheme,
            appearance: themeColor,
            systemIsDark: colorScheme == .dark
        )
    }
    @FocusState private var isCardFocused: Bool
    @FocusState private var isFollowUpFocused: Bool
    @State private var followUp = ""
    @State private var isCardHovered = false
    @State private var previewImage: NSImage?
    @State private var fileIconImage: NSImage?
    @State private var fileMetadataSize = ""
    @State private var fileMetadataType = ""
    @State private var hasAttemptedImageLoad = false
    @State private var previewFileText: String?
    @State private var previewFileTextFailed = false
    @State private var previewFileTruncated = false
    @State private var previewPDFPageSize: CGSize?
    @State private var previewPDFDocument: PDFDocument?
    @State private var previewPDFLoadFailed = false
    /// Diff of `payload.original` → `payload.text`, recomputed when the payload settles, not mid-stream.
    @State private var diffSegments: [TextDiffSegment] = []
    @State private var diffMeasuredText = ""
    @State private var showsDiff = false
    /// Measured height of the rendered Markdown body; nil until the first layout pass reports it.
    @State private var renderedBodyHeight: CGFloat?
    @State private var sizingMemo = ResultCardSizingMemo()
    /// Set once the user works the toggle, so a later payload update can't override their choice.
    @State private var didChooseDiffMode = false
    /// Makes `.began` fire once per drag.
    @State private var isDraggingCard = false

    public init(
        payload: ResultCardPayload,
        canPaste: Bool? = nil,
        maxSize: CGSize? = nil,
        isUserSized: Bool = false,
        isPinned: Bool = false,
        scale: CGFloat = 1.0,
        onExit: @escaping @MainActor () -> Void,
        onDismiss: (@MainActor () -> Void)? = nil,
        onPaste: @escaping @MainActor () -> Void,
        onCopy: @escaping @MainActor () -> Void,
        onSave: (@MainActor () -> Void)? = nil,
        onDrag: @escaping @MainActor (ResultCardDragPhase) -> Void = { _ in },
        onResize: @escaping @MainActor (PopupResizeEdge, ResultCardDragPhase) -> Void = { _, _ in },
        onPin: @escaping @MainActor () -> Void = {},
        onFollowUp: (@MainActor (String) -> Void)? = nil,
        onCancelFollowUp: (@MainActor () -> Void)? = nil,
        onStepVersion: (@MainActor (Int) -> Void)? = nil
    ) {
        self.payload = payload
        self.canPaste = canPaste
        self.maxSize = maxSize
        self.isUserSized = isUserSized
        self.isPinned = isPinned
        self.scale = scale
        self.onExit = onExit
        self.onDismiss = onDismiss ?? onExit
        self.onPaste = onPaste
        self.onCopy = onCopy
        self.onSave = onSave
        self.onDrag = onDrag
        self.onResize = onResize
        self.onPin = onPin
        self.onFollowUp = onFollowUp
        self.onCancelFollowUp = onCancelFollowUp
        self.onStepVersion = onStepVersion
    }

    /// Esc while a follow-up streams cancels it and keeps the card; otherwise it dismisses.
    static func escapeCancelsFollowUp(isStreaming: Bool, canCancel: Bool) -> Bool {
        isStreaming && canCancel
    }

    private func handleEscape() {
        if Self.escapeCancelsFollowUp(isStreaming: payload.isStreaming, canCancel: onCancelFollowUp != nil) {
            onCancelFollowUp?()
        } else if !followUp.isEmpty {
            followUp = ""
        } else {
            QuickLookPresenter.shared.close()
            onDismiss()
        }
    }

    private func handleReturn(shift: Bool) {
        if payload.color != nil {
            onCopy()
        } else if payload.file != nil {
            (onSave ?? onPaste)()
        } else if showsFollowUp {
            handleFollowUpReturn(shift: shift)
        } else if canPaste == false || shift {
            onCopy()
        } else {
            onPaste()
        }
    }

    /// AppKit route for cards that have no follow-up field to focus. SwiftUI's `@FocusState`
    /// request from `onAppear` can be dropped before the panel finishes becoming key, so the
    /// controller focuses this catcher instead and the same decisions still run.
    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if flags.contains(.command) {
            guard let command = ResultCardCommand(event: event) else { return false }
            return handleCommand(command)
        }

        switch event.keyCode {
        case 53: // Escape
            handleEscape()
            return true
        case 36, 76: // Return, keypad Enter
            handleReturn(shift: flags.contains(.shift))
            return true
        default:
            return false
        }
    }

    private func handleCommand(_ command: ResultCardCommand) -> Bool {
        switch command {
        case .copy:
            guard showsResultButtons else { return true }
            onCopy()
            return true
        case .toggleDiff:
            guard hasDiff, payload.file == nil, !isTypedVisualResult else { return false }
            toggleDiff()
            return true
        case .save:
            guard payload.file != nil || payload.color != nil else { return false }
            if payload.color != nil {
                onSave?()
            } else {
                (onSave ?? onPaste)()
            }
            return true
        case .stepVersion(let delta):
            guard showsVersionSwitcher else { return false }
            onStepVersion?(delta)
            return true
        }
    }

    private var showsFollowUp: Bool { onFollowUp != nil && !payload.isError && payload.canFollowUp && payload.file == nil && !isTypedVisualResult }

    /// Typed color cards have their own body; diff, follow-up, and text metrics do not apply.
    private var isTypedVisualResult: Bool { payload.color != nil }

    /// Diff and pin rest hidden until hover, but stay visible while active so a set state is never hidden.
    private var revealsSecondaryChrome: Bool {
        isCardHovered || showsDiff || isPinned
    }

    public var body: some View {
        cardChrome {
            ZStack(alignment: .top) {
                cardContent

                PopupResizeHandles(
                    tint: PopupThemeModel.restForeground(for: effectiveTheme),
                    accessibilityLabel: String(localized: "Resize result card"),
                    onResize: onResize
                )
            }
        }
        .frame(width: dynamicCardWidth, height: dynamicCardHeight)
        .onHover { isCardHovered = $0 }
        .background(
            ResultCardKeyCatcher(
                handlesCommandShortcuts: !showsFollowUp,
                onKeyDown: handleKeyEvent
            )
        )
        .focusable()
        .focusEffectDisabled()
        .focused($isCardFocused)
        .onAppear {
            if showsFollowUp { isFollowUpFocused = true } else { isCardFocused = true }
            refreshDiff()
        }
        .onChange(of: payload) { _, _ in
            refreshDiff()
            // A new answer invalidates the previous Markdown measurement.
            renderedBodyHeight = nil
        }
        .onKeyPress(.escape) {
            handleEscape()
            return .handled
        }
        .onKeyPress(phases: .down) { press in
            guard press.modifiers.contains(.command),
                  let event = NSApp.currentEvent,
                  event.type == .keyDown,
                  let command = ResultCardCommand(event: event) else { return .ignored }
            return handleCommand(command) ? .handled : .ignored
        }
        .onKeyPress(.return, phases: .down) { press in
            // SwiftUI sees Return even while the follow-up field is first responder, so apply its rules here too.
            handleReturn(shift: press.modifiers.contains(.shift))
            return .handled
        }
        .onDisappear {
            QuickLookPresenter.shared.close()
        }
    }

    // MARK: Diff

    private var hasDiff: Bool { !diffSegments.isEmpty }

    /// Picks the default view: light edits open on the diff, wholesale rewrites on the plain result.
    /// A streaming response is never diffed.
    private func refreshDiff() {
        guard !isTypedVisualResult, !payload.isError, !payload.isStreaming,
              let original = payload.original else {
            diffSegments = []
            diffMeasuredText = ""
            showsDiff = false
            return
        }
        let source = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = payload.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard TextDiff.isMeaningfulEdit(from: source, to: result) else {
            diffSegments = []
            diffMeasuredText = ""
            showsDiff = false
            return
        }
        let segments = TextDiff.segments(from: source, to: result)
        diffSegments = segments
        diffMeasuredText = segments.map(\.text).joined()
        if !didChooseDiffMode {
            // AI keeps its existing default; an explicit format owns the initial view.
            showsDiff = payload.presentation == nil || payload.presentation == .diff
        }
    }

    private func toggleDiff() {
        didChooseDiffMode = true
        showsDiff.toggle()
    }

    private var insertionColor: Color {
        colorScheme == .dark ? Color(red: 0.35, green: 0.82, blue: 0.50) : Color(red: 0.11, green: 0.53, blue: 0.24)
    }

    private var deletionColor: Color {
        colorScheme == .dark ? Color(red: 0.98, green: 0.47, blue: 0.47) : Color(red: 0.74, green: 0.15, blue: 0.15)
    }

    /// Removed text is red with strikethrough, added text green; both are tinted so changed whitespace shows.
    private var diffAttributedText: AttributedString {
        var output = AttributedString()
        for segment in diffSegments {
            var run = AttributedString(segment.text)
            switch segment.kind {
            case .equal:
                run.foregroundColor = Color.primary.opacity(0.85)
            case .insert:
                run.foregroundColor = insertionColor
                run.backgroundColor = insertionColor.opacity(colorScheme == .dark ? 0.20 : 0.14)
            case .delete:
                run.foregroundColor = deletionColor
                run.backgroundColor = deletionColor.opacity(colorScheme == .dark ? 0.20 : 0.12)
                run.strikethroughStyle = Text.LineStyle.single
            }
            output.append(run)
        }
        return output
    }

    // MARK: - Chrome

    private static let cardCornerRadius: CGFloat = PopupMetrics.cardCornerRadius
    private static let followUpFieldCornerRadius: CGFloat = PopupMetrics.followUpFieldCornerRadius

    private var cardCornerRadius: CGFloat { Self.cardCornerRadius * scale }
    private var followUpFieldCornerRadius: CGFloat { Self.followUpFieldCornerRadius * scale }

    private func cardChrome<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .popupCardChrome(cornerRadius: cardCornerRadius, effectiveTheme: effectiveTheme, colorScheme: colorScheme)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8 * scale) {
            ResultCardHoverButton(
                style: .header,
                shape: .circle,
                effectiveTheme: effectiveTheme,
                colorScheme: colorScheme,
                help: String(localized: "Back to actions"),
                accessibilityLabel: String(localized: "Back to actions"),
                action: { onExit() }
            ) { isHovered in
                Image(systemName: "chevron.left")
                    .font(.system(size: 11 * scale, weight: .bold))
                    .foregroundColor(isHovered ? .primary : PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.65))
                    .frame(width: 22 * scale, height: 22 * scale)
            }

            // Drag handle: everything between the two buttons.
            HStack(spacing: 7 * scale) {
                if let icon = payload.icon {
                    // The producing action's icon, so extension results keep their identity.
                    ActionIconView(icon: icon, size: 13 * scale)
                        .foregroundColor(.accentColor)
                } else {
                    Image(systemName: "sparkle")
                        .font(.system(size: 12 * scale, weight: .semibold))
                        .foregroundColor(.accentColor)
                }
                Text(payload.title)
                    .font(.system(size: 13 * scale, weight: .semibold))
                    .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(headerDragGesture)
            .help("Drag to move")

            HStack(spacing: 8 * scale) {
                HStack(spacing: 8 * scale) {
                    if hasDiff && payload.file == nil && !isTypedVisualResult {
                        diffToggle
                    }

                    pinButton
                }
                .opacity(revealsSecondaryChrome ? 1 : 0)
                .allowsHitTesting(revealsSecondaryChrome)
                .animation(.easeOut(duration: 0.15), value: revealsSecondaryChrome)

                closeButton
            }
        }
        .padding(.horizontal, 14 * scale)
        .padding(.top, Self.headerTopPadding * scale)
        .padding(.bottom, 4 * scale)
        .frame(height: headerTotalHeight)
    }

    private var closeButton: some View {
        ResultCardHoverButton(
            style: .header,
            shape: .circle,
            effectiveTheme: effectiveTheme,
            colorScheme: colorScheme,
            help: String(localized: "Close (⎋)"),
            accessibilityLabel: String(localized: "Close result card"),
            action: { onDismiss() }
        ) { isHovered in
            Image(systemName: "xmark")
                .font(.system(size: 9.5 * scale, weight: .bold))
                .foregroundColor(isHovered ? .primary : PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.65))
                .frame(width: 22 * scale, height: 22 * scale)
        }
    }

    /// A small threshold keeps a plain click (which re-keys the panel) from reading as a drag.
    private var headerDragGesture: some SwiftUI.Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { _ in
                if !isDraggingCard {
                    isDraggingCard = true
                    onDrag(.began)
                }
                onDrag(.changed)
            }
            .onEnded { _ in
                guard isDraggingCard else { return }
                isDraggingCard = false
                onDrag(.ended)
            }
    }

    private var diffToggle: some View {
        ResultCardHoverButton(
            style: .header,
            shape: .circle,
            effectiveTheme: effectiveTheme,
            colorScheme: colorScheme,
            tint: showsDiff ? .accentColor : nil,
            help: showsDiff ? String(localized: "Show the plain result (⌘D)") : String(localized: "Show what changed (⌘D)"),
            accessibilityLabel: String(localized: "Toggle change highlighting"),
            action: { toggleDiff() }
        ) { isHovered in
            Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: 10 * scale, weight: .bold))
                .foregroundColor(showsDiff ? .white : PopupThemeModel.restForeground(for: effectiveTheme).opacity(isHovered ? 0.9 : 0.6))
                .frame(width: 22 * scale, height: 22 * scale)
        }
    }

    private var pinButton: some View {
        ResultCardHoverButton(
            style: .header,
            shape: .circle,
            effectiveTheme: effectiveTheme,
            colorScheme: colorScheme,
            tint: isPinned ? .accentColor : nil,
            help: isPinned ? String(localized: "Unpin — card will dismiss automatically") : String(localized: "Pin — keep card open when moved"),
            accessibilityLabel: isPinned ? String(localized: "Unpin result card") : String(localized: "Pin result card"),
            action: { onPin() }
        ) { isHovered in
            Image(systemName: isPinned ? "pin.fill" : "pin")
                .font(.system(size: 10 * scale, weight: .bold))
                .foregroundColor(isPinned ? .white : PopupThemeModel.restForeground(for: effectiveTheme).opacity(isHovered ? 0.9 : 0.6))
                .frame(width: 22 * scale, height: 22 * scale)
        }
    }

    // MARK: - Dynamic Dimensions

    /// What the body renders; a diff is longer than the result, so measure what is shown.
    private var measuredText: String {
        if showsDiff, hasDiff {
            return diffMeasuredText
        }
        return payload.text
    }

    private static let horizontalTextInset: CGFloat = 16.0
    private var horizontalTextInset: CGFloat { Self.horizontalTextInset * scale }

    static let followUpCardMinWidth: CGFloat = 340.0
    static let followUpCardMaxWidth: CGFloat = 400.0

    static func cardWidth(naturalTextWidth: CGFloat, showsFollowUp: Bool, isUserSized: Bool, userWidth: CGFloat?, scale: CGFloat = 1.0) -> CGFloat {
        let minWidth: CGFloat = (showsFollowUp ? followUpCardMinWidth : PopupMetrics.aiCardMinWidth) * scale
        let maxWidth: CGFloat = userWidth ?? ((showsFollowUp ? followUpCardMaxWidth : PopupMetrics.aiCardIdealWidth) * scale)
        if isUserSized, let userWidth { return max(userWidth, minWidth) }
        return bounded(naturalTextWidth, min: minWidth, max: max(minWidth, maxWidth))
    }

    private var currentSizingInput: ResultCardSizingInput {
        ResultCardSizingInput(
            measuredText: measuredText,
            title: payload.title,
            presentation: payload.presentation,
            showsDiff: showsDiff,
            hasDiff: hasDiff,
            showsFollowUp: showsFollowUp,
            rendersMarkdown: rendersMarkdown,
            isTypedVisualResult: isTypedVisualResult,
            hasFile: payload.file != nil,
            fileKind: payload.file?.kind,
            previewFileText: previewFileText,
            previewFileTextFailed: previewFileTextFailed,
            previewImageSize: previewImage?.size,
            previewPDFPageSize: previewPDFPageSize,
            scale: scale,
            maxSize: maxSize,
            isUserSized: isUserSized,
            renderedBodyHeight: renderedBodyHeight
        )
    }

    private var currentSizingMetrics: ResultCardSizingMetrics {
        sizingMemo.metrics(for: currentSizingInput) { input in
            Self.sizingMetrics(for: input)
        }
    }

    static func sizingMetrics(for input: ResultCardSizingInput) -> ResultCardSizingMetrics {
        let scale = input.scale
        if input.isUserSized, let maxSize = input.maxSize {
            let effectiveFileKind: FileOutputKind? = input.fileKind.map { kind in
                if kind == .text, input.previewFileTextFailed { return .other }
                return kind
            }
            let width: CGFloat
            if let kind = effectiveFileKind {
                switch kind {
                case .image, .pdf:
                    width = maxSize.width
                case .text:
                    width = Self.cardWidth(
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
                width = Self.cardWidth(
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
                naturalContentHeight: 0
            )
        }
        let inset = Self.horizontalTextInset * scale
        let headerTotalHeight = Self.headerTotalHeight * scale
        let baseBottomInset = Self.baseBottomInset * scale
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

        let effectiveFileKind: FileOutputKind? = input.fileKind.map { kind in
            if kind == .text, input.previewFileTextFailed { return .other }
            return kind
        }

        let width: CGFloat
        if let kind = effectiveFileKind {
            switch kind {
            case .image:
                width = Self.imageCardSize(
                    imageSize: input.previewImageSize,
                    userSize: input.maxSize,
                    isUserSized: input.isUserSized
                ).width
            case .pdf:
                width = Self.imageCardSize(
                    imageSize: input.previewPDFPageSize,
                    userSize: input.maxSize,
                    isUserSized: input.isUserSized
                ).width
            case .text:
                width = Self.cardWidth(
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
            width = Self.cardWidth(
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
            fileTextMeasuredHeight = ceil(rect.height) + headerTotalHeight + baseBottomInset + 16.0 * scale
        }

        let naturalContentHeight: CGFloat
        if input.isTypedVisualResult {
            naturalContentHeight = PopupMetrics.typedCardNaturalHeight * scale
        } else if input.rendersMarkdown, !input.showsDiff,
                  let measured = input.renderedBodyHeight, measured > 0 {
            // Rendered Markdown is shorter than its source; use the measured layout height once reported.
            naturalContentHeight = ceil(measured) + headerTotalHeight + baseBottomInset + 16.0 * scale
        } else if bodyText.isEmpty {
            naturalContentHeight = PopupMetrics.aiCardMinHeight * scale
        } else {
            let availableWidth = width - 2 * inset
            let rect = (bodyText as NSString).boundingRect(
                with: CGSize(width: availableWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: isCode ? codeFont : bodyFont, .paragraphStyle: paragraphStyle]
            )
            naturalContentHeight = ceil(rect.height) + headerTotalHeight + baseBottomInset + 16.0 * scale
        }

        let maxCardHeight = input.maxSize?.height ?? (PopupMetrics.aiCardMaxHeight * scale)
        let height: CGFloat
        if input.isUserSized, let maxSize = input.maxSize {
            height = maxSize.height
        } else if let kind = effectiveFileKind {
            switch kind {
            case .image:
                height = Self.imageCardSize(
                    imageSize: input.previewImageSize,
                    userSize: input.maxSize,
                    isUserSized: input.isUserSized
                ).height
            case .pdf:
                height = Self.imageCardSize(
                    imageSize: input.previewPDFPageSize,
                    userSize: input.maxSize,
                    isUserSized: input.isUserSized
                ).height
            case .text:
                height = Self.bounded(
                    fileTextMeasuredHeight,
                    min: PopupMetrics.aiCardMinHeight * scale,
                    max: maxCardHeight
                )
            case .other:
                height = 340.0 * scale
            }
        } else {
            height = Self.bounded(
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
            naturalContentHeight: naturalContentHeight
        )
    }

    /// On-screen PDF page size: the crop box (what `PDFView` shows), rotated into display space.
    nonisolated static func displayPageSize(cropBox: CGSize, rotation: Int) -> CGSize {
        rotation % 180 == 0 ? cropBox : CGSize(width: cropBox.height, height: cropBox.width)
    }

    /// Sizes an image card from its aspect ratio; a user-dragged size is honored verbatim.
    public static func imageCardSize(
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

    /// Width the text needs, clamped to the min and max; a user-sized card is exactly the dragged width.
    private var dynamicCardWidth: CGFloat {
        currentSizingMetrics.width
    }

    static func bounded(_ value: CGFloat, min minimum: CGFloat, max maximum: CGFloat) -> CGFloat {
        min(max(value, minimum), max(maximum, minimum))
    }

    private static let headerTopPadding: CGFloat = 8.0
    private static let headerTotalHeight: CGFloat = 44.0
    private static let baseBottomInset: CGFloat = 46.0
    private static let followUpFieldHeight: CGFloat = 28.0

    private var headerTotalHeight: CGFloat { Self.headerTotalHeight * scale }
    private var baseBottomInset: CGFloat { Self.baseBottomInset * scale }
    private var followUpFieldHeight: CGFloat { Self.followUpFieldHeight * scale }

    /// Height the text needs, clamped to the min and max (the body scrolls past max); user-sized is verbatim.
    private var dynamicCardHeight: CGFloat {
        currentSizingMetrics.height
    }

    private func effectiveFileKind(_ file: FileOutputPayload) -> FileOutputKind {
        if file.kind == .text, previewFileTextFailed { return .other }
        return file.kind
    }

    /// Native scrolling previews (`PDFView`, `QLPreviewView`) must sit outside the card's `ScrollView`.
    private func embedsScrollablePreview(_ file: FileOutputPayload) -> Bool {
        let kind = effectiveFileKind(file)
        return kind == .pdf || kind == .other
    }

    // MARK: - Body

    @ViewBuilder
    private var cardContent: some View {
        ZStack {
            cardBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(spacing: 0) {
                header
                Spacer(minLength: 0)
                footer
            }
        }
        .frame(height: dynamicCardHeight)
    }

    @ViewBuilder
    private var cardBody: some View {
        if let file = payload.file {
            // Native scrolling previews sit outside the outer ScrollView (nested scrollers make
            // wheel input ambiguous). Text needs the outer scroll; an image scales to fit.
            if embedsScrollablePreview(file) {
                filePreviewContent(file)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, headerTotalHeight)
                    .padding(.bottom, Self.baseBottomInset)
            } else {
                cardScrollView {
                    filePreviewContent(file)
                        .frame(maxWidth: .infinity)
                }
            }
        } else if let color = payload.color {
            colorPreviewContent(color)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, headerTotalHeight)
                .padding(.bottom, Self.baseBottomInset)
        } else {
            cardScrollView {
                bodyText
                    .font(.system(size: 13.5 * scale, weight: .regular))
                    .lineSpacing(3.5 * scale)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .textSelection(.enabled)
                    .padding(.horizontal, horizontalTextInset)
                    .padding(.vertical, 8 * scale)
                    .draggable(payload.text)
                    .environment(\.layoutDirection, bodyTextDirection)
            }
        }
    }

    private var bodyTextDirection: LayoutDirection {
        if showsDiff, hasDiff { return .leftToRight }
        switch payload.presentation {
        case .code, .diff:
            return .leftToRight
        case .markdown:
            return ResultTextDirection.layoutDirection(forMarkdown: payload.text)
        case .plain:
            return ResultTextDirection.layoutDirection(for: payload.text)
        case nil:
            if rendersMarkdown {
                return ResultTextDirection.layoutDirection(forMarkdown: payload.text)
            }
            return ResultTextDirection.layoutDirection(for: payload.text)
        }
    }

    private func cardScrollView<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            content()
        }
        .scrollContentBackground(.hidden)
        .contentMargins(.top, headerTotalHeight, for: .scrollContent)
        .contentMargins(.bottom, Self.baseBottomInset, for: .scrollContent)
        .contentMargins(.top, headerTotalHeight, for: .scrollIndicators)
        .contentMargins(.bottom, Self.baseBottomInset, for: .scrollIndicators)
        .popupVerticalDissolve(
            topHeight: headerTotalHeight + 4 * scale,
            bottomHeight: Self.baseBottomInset + 4 * scale
        )
    }

    @ViewBuilder
    private var bodyText: some View {
        if showsDiff, hasDiff {
            Text(diffAttributedText)
        } else if payload.presentation == .code {
            ResultCodeBody(text: payload.text)
                .foregroundColor(payload.isError ? Color.red : Color.primary)
        } else if rendersMarkdown {
            ResultMarkdownBody(text: payload.text)
                .fixedSize(horizontal: false, vertical: true)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: ResultMarkdownHeightKey.self, value: proxy.size.height)
                    }
                )
                .onPreferenceChange(ResultMarkdownHeightKey.self) { height in
                    if abs((renderedBodyHeight ?? 0) - height) > 0.5 {
                        renderedBodyHeight = height
                    }
                }
        } else {
            Text(payload.text)
                .foregroundColor(payload.isError ? Color.red : (payload.isRefining ? Color.primary.opacity(0.55) : Color.primary))
        }
    }

    /// AI answers render as Markdown once settled; an explicit presentation overrides detection.
    /// Streaming stays plain so half-written markers don't flicker.
    private var rendersMarkdown: Bool {
        guard !payload.isError, !payload.isStreaming, !payload.isRefining else { return false }
        switch payload.presentation {
        case .markdown:
            return true
        case .plain, .code, .diff:
            return false
        case nil:
            return payload.canFollowUp && MarkdownPresence.isMarkdown(payload.text)
        }
    }

    /// A typed color: one bounded swatch plus its canonical hex. Copy/Save are explicit card actions;
    /// the swatch grows with the card while the hex keeps its fixed type size.
    private func colorPreviewContent(_ color: InlineColor) -> some View {
        GeometryReader { proxy in
            let swatch = Self.colorSwatchSize(for: proxy.size, scale: scale)
            VStack(spacing: PopupMetrics.colorPreviewSpacing * scale) {
                Spacer(minLength: 0)
                InlineColorSwatch(color: color, size: swatch)
                Text(color.hex)
                    .font(.system(size: 15 * scale, weight: .medium, design: .monospaced))
                    .foregroundColor(.primary)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, horizontalTextInset)
            .padding(.vertical, PopupMetrics.colorPreviewPadding * scale)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .clipped()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(color.hex)
    }

    /// Largest swatch that still leaves the fixed-size hex room inside the body.
    static func colorSwatchSize(for available: CGSize, scale: CGFloat = 1.0) -> CGFloat {
        let height = available.height - (PopupMetrics.colorHexLineHeight + PopupMetrics.colorPreviewSpacing + 2 * PopupMetrics.colorPreviewPadding) * scale
        let width = available.width - 2 * horizontalTextInset * scale
        return max(PopupMetrics.colorSwatchMinSize * scale, min(width, height))
    }

    // MARK: - Footer

    static func isTyping(text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isTypingFollowUp: Bool {
        Self.isTyping(text: followUp)
    }

    static let followUpMaxWidthCollapsed: CGFloat = 160.0

    private var footer: some View {
        HStack(spacing: 8) {
            if showsFollowUp {
                followUpField
                    .frame(maxWidth: isTypingFollowUp ? .infinity : Self.followUpMaxWidthCollapsed, alignment: .leading)
            }

            if showsVersionSwitcher, !isTypingFollowUp {
                versionSwitcher
            }

            Spacer(minLength: 0)

            if !isTypingFollowUp {
                footerButtons
                    .opacity(showsResultButtons ? 1 : 0)
                    .allowsHitTesting(showsResultButtons)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(PopupMetrics.springOrImmediate(response: 0.28, dampingFraction: 0.82), value: isTypingFollowUp)
        .animation(.easeInOut(duration: 0.15), value: showsResultButtons)
        .padding(.leading, 14)
        // Compact trailing inset; the resize grip only occupies the bottom-right corner.
        .padding(.trailing, 10)
        .padding(.bottom, 6)
        .frame(height: Self.baseBottomInset)
    }

    private var showsResultButtons: Bool {
        Self.showsResultButtons(isStreaming: payload.isStreaming)
    }

    /// Copy / Paste (or Dismiss) are offered only once the card's text has settled.
    static func showsResultButtons(isStreaming: Bool) -> Bool {
        !isStreaming
    }

    private var showsVersionSwitcher: Bool {
        onStepVersion != nil && showsFollowUp && !payload.isStreaming && payload.versionCount > 1
    }

    private var versionSwitcher: some View {
        let tint = PopupThemeModel.restForeground(for: effectiveTheme)
        return HStack(spacing: 2) {
            Button { onStepVersion?(-1) } label: {
                Image(systemName: "chevron.left").font(.system(size: 10 * scale, weight: .semibold))
            }
            .disabled(payload.versionIndex <= 1)
            .help(String(localized: "Previous result (⌘Z)"))
            .accessibilityLabel(String(localized: "Previous result"))

            Text("\(payload.versionIndex)/\(payload.versionCount)")
                .font(.system(size: 11 * scale, weight: .medium).monospacedDigit())

            Button { onStepVersion?(1) } label: {
                Image(systemName: "chevron.right").font(.system(size: 10 * scale, weight: .semibold))
            }
            .disabled(payload.versionIndex >= payload.versionCount)
            .help(String(localized: "Next result (⇧⌘Z)"))
            .accessibilityLabel(String(localized: "Next result"))
        }
        .buttonStyle(.plain)
        .foregroundColor(tint.opacity(0.65))
    }

    private var followUpField: some View {
        let shape = RoundedRectangle(cornerRadius: followUpFieldCornerRadius, style: .continuous)
        let strokeColor = colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08)
        return HStack(spacing: 6 * scale) {
            if payload.isStreaming {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.6 * scale)
                    .frame(width: 14 * scale, height: 14 * scale)
            } else if !isTypingFollowUp {
                Image(systemName: "arrow.up")
                    .font(.system(size: 11 * scale, weight: .bold))
                    .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.65))
                    .frame(width: 14 * scale, height: 14 * scale)
                    .transition(.scale.combined(with: .opacity))
            }

            TextField(
                payload.isStreaming ? String(localized: "Refining…") : String(localized: "Follow up…"),
                text: $followUp
            )
            .textFieldStyle(.plain)
            .font(.system(size: 12.5 * scale, weight: .regular))
            .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme))
            .focused($isFollowUpFocused)
            // Stays enabled while refining: a disabled field would drop focus and the Esc that cancels.
            .onKeyPress(.escape) {
                handleEscape()
                return .handled
            }
            // ⏎ arrives as onSubmit (AppKit consumes Return first); ⇧ is read from the live modifiers.
            .onSubmit {
                handleFollowUpReturn(shift: NSEvent.modifierFlags.contains(.shift))
            }

            if isTypingFollowUp {
                Button {
                    handleFollowUpReturn(shift: NSEvent.modifierFlags.contains(.shift))
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 17 * scale, weight: .semibold))
                        .foregroundColor(.accentColor)
                }
                .buttonStyle(.plain)
                .help(String(localized: "Send follow-up (⏎)"))
                .accessibilityLabel(String(localized: "Send follow-up"))
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.leading, (isTypingFollowUp ? 10 : 8) * scale)
        .padding(.trailing, (isTypingFollowUp ? 6 : 8) * scale)
        .frame(height: followUpFieldHeight)
        .background(
            shape
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05))
                .overlay(shape.stroke(strokeColor, lineWidth: 0.5))
        )
        .animation(PopupMetrics.springOrImmediate(response: 0.25, dampingFraction: 0.8), value: isTypingFollowUp)
        .accessibilityLabel(String(localized: "Follow-up instruction"))
    }

    /// Pure decision for ⏎ in the follow-up field, so it is unit-testable without hosting the card.
    enum FollowUpReturn: Equatable {
        case nothing
        case paste
        case copy
        case followUp(String)
    }

    /// Nothing typed: ⏎ keeps the card's meaning (paste, or copy without paste or with ⇧). Typed: a follow-up.
    static func followUpReturn(text: String, isStreaming: Bool, canPaste: Bool?, shift: Bool) -> FollowUpReturn {
        // While streaming, ⏎ neither pastes a half-written answer nor queues another follow-up.
        if isStreaming { return .nothing }
        let instruction = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if instruction.isEmpty {
            return (canPaste == false || shift) ? .copy : .paste
        }
        return .followUp(instruction)
    }

    private func handleFollowUpReturn(shift: Bool) {
        switch Self.followUpReturn(
            text: followUp,
            isStreaming: payload.isStreaming,
            canPaste: canPaste,
            shift: shift
        ) {
        case .nothing:
            break
        case .paste:
            onPaste()
        case .copy:
            onCopy()
        case .followUp(let instruction):
            onFollowUp?(instruction)
            followUp = ""
        }
    }

    private var footerButtons: some View {
        HStack(spacing: 6) {
            if payload.file != nil {
                fileButtons
            } else if payload.color != nil {
                colorButtons
            } else if !payload.isError {
                resultButtons
            } else {
                dismissButton
            }
        }
    }

    private var dismissButton: some View {
        ResultCardHoverButton(
            style: .footer,
            effectiveTheme: effectiveTheme,
            colorScheme: colorScheme,
            help: String(localized: "Dismiss the error (⎋)"),
            action: { onDismiss() }
        ) { _ in
            Text(String(localized: "Dismiss"))
                .font(.system(size: 11.5 * scale, weight: .medium))
                .lineLimit(1)
                .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.85))
                .padding(.horizontal, 10 * scale)
                .padding(.vertical, 6 * scale)
        }
    }

    @ViewBuilder
    private var fileButtons: some View {
        HStack(spacing: 4) {
            ResultCardHoverButton(
                style: .footer,
                effectiveTheme: effectiveTheme,
                colorScheme: colorScheme,
                help: String(localized: "Copy the file to the clipboard and close (⌘C)"),
                accessibilityLabel: String(localized: "Copy file and close"),
                action: { onCopy() }
            ) { _ in
                HStack(spacing: 4 * scale) {
                    Text(String(localized: "Copy"))
                        .font(.system(size: 11.5 * scale, weight: .medium))
                    Text("⌘C")
                        .font(.system(size: 11 * scale, weight: .semibold, design: .rounded))
                        .foregroundColor(PopupThemeModel.restSecondary(for: effectiveTheme))
                }
                .lineLimit(1)
                .fixedSize()
                .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.85))
                .padding(.horizontal, 10 * scale)
                .padding(.vertical, 6 * scale)
            }

            ResultCardHoverButton(
                style: .footer,
                effectiveTheme: effectiveTheme,
                colorScheme: colorScheme,
                tint: .accentColor,
                help: String(localized: "Save the file to your configured save location and close (⏎)"),
                accessibilityLabel: String(localized: "Save file and close"),
                action: { (onSave ?? onPaste)() }
            ) { _ in
                HStack(spacing: 4 * scale) {
                    Text(String(localized: "Save"))
                        .font(.system(size: 11.5 * scale, weight: .medium))
                    Image(systemName: "return")
                        .font(.system(size: 10 * scale, weight: .semibold, design: .rounded))
                        .opacity(0.9)
                }
                .lineLimit(1)
                .fixedSize()
                .foregroundColor(.white)
                .padding(.horizontal, 10 * scale)
                .padding(.vertical, 6 * scale)
            }
        }
    }

    /// Renders a file result by kind; falls back to the generic icon card so a file result is never blank.
    @ViewBuilder
    private func filePreviewContent(_ file: FileOutputPayload) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            filePreviewBody(file)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Self.horizontalTextInset)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .task(id: file.url) {
            await loadFileMetadata(for: file)
        }
    }

    enum PDFFilePreviewState {
        case loading
        case failed
        case ready(PDFDocument)
    }

    static func pdfFilePreviewState(document: PDFDocument?, loadFailed: Bool) -> PDFFilePreviewState {
        if loadFailed { return .failed }
        guard let document else { return .loading }
        return .ready(document)
    }

    @ViewBuilder
    private func filePreviewBody(_ file: FileOutputPayload) -> some View {
        switch effectiveFileKind(file) {
        case .image:
            imageFileBody(file)
                .fileExportDrag(file.url)
        case .pdf:
            switch Self.pdfFilePreviewState(document: previewPDFDocument, loadFailed: previewPDFLoadFailed) {
            case .failed:
                genericFileBody(file)
                    .fileExportDrag(file.url)
            case .loading:
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: 100 * scale)
            case .ready(let document):
                framedPreviewBody {
                    PDFPreviewView(url: file.url, document: document)
                } caption: {
                    // Drag-out lives on the caption: a drag on the page belongs to the preview (e.g. PDF text selection).
                    fileCaption(file)
                        .fileExportDrag(file.url)
                }
            }
        case .text:
            textFileBody(file)
                .fileExportDrag(file.url)
        case .other:
            framedPreviewBody {
                QuickLookPreviewView(url: file.url)
            } caption: {
                fileCaption(file)
                    .fileExportDrag(file.url)
            }
        }
    }

    @ViewBuilder
    private func framedPreviewBody<Preview: View, Caption: View>(
        @ViewBuilder preview: () -> Preview,
        @ViewBuilder caption: () -> Caption
    ) -> some View {
        VStack(spacing: 8) {
            preview()
                .frame(maxWidth: .infinity)
                // Yields height to the card; a floor of 140 would clip the caption at minimum size.
                .frame(height: max(60, dynamicCardHeight - Self.headerTotalHeight - Self.baseBottomInset - 52))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.08), lineWidth: 1)
                )
            caption()
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func imageFileBody(_ file: FileOutputPayload) -> some View {
        if previewImage != nil || !hasAttemptedImageLoad {
            if let nsImage = previewImage {
                VStack(spacing: 8) {
                    let maxAllowedH = max(80, dynamicCardHeight - Self.headerTotalHeight - Self.baseBottomInset - 32)
                    let maxAllowedW = max(100, dynamicCardWidth - 2 * Self.horizontalTextInset)
                    let isSmall = nsImage.size.width <= 160 && nsImage.size.height <= 160

                    if isSmall {
                        let imgW = min(nsImage.size.width, maxAllowedW)
                        let imgH = min(nsImage.size.height, maxAllowedH)
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.07), lineWidth: 1)
                                )
                                .frame(width: max(imgW + 36, 110), height: max(imgH + 28, 86))

                            Image(nsImage: nsImage)
                                .resizable()
                                .scaledToFit()
                                .frame(width: imgW, height: imgH)
                        }
                    } else {
                        let imgMaxH = min(nsImage.size.height, maxAllowedH)
                        let imgMaxW = min(nsImage.size.width, maxAllowedW)

                        Image(nsImage: nsImage)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.08), lineWidth: 1)
                            )
                            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.12), radius: 6, x: 0, y: 3)
                            .frame(maxWidth: imgMaxW, maxHeight: imgMaxH)
                    }

                    fileCaption(file)
                }
                .frame(maxWidth: .infinity)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: 100)
            }
        } else {
            genericFileBody(file)
        }
    }

    private func fileCaption(_ file: FileOutputPayload) -> some View {
        HStack(spacing: 6 * scale) {
            Text(file.displayName)
                .font(.system(size: 11.5 * scale, weight: .medium))
                .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme))
                .lineLimit(1)
                .truncationMode(.middle)

            if !fileMetadataSize.isEmpty {
                Text("•")
                    .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.35))
                Text(fileMetadataSize)
                    .font(.system(size: 11 * scale, weight: .regular))
                    .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.65))
            }
        }
    }

    @ViewBuilder
    private func textFileBody(_ file: FileOutputPayload) -> some View {
        if let text = previewFileText {
            let direction = ResultTextDirection.layoutDirection(for: text)
            VStack(alignment: .leading, spacing: 6 * scale) {
                Text(text)
                    .font(.system(size: 12 * scale, weight: .regular, design: .monospaced))
                    .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme))
                    .multilineTextAlignment(.leading)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .environment(\.layoutDirection, direction)

                if previewFileTruncated {
                    Text(String(localized: "Preview truncated"))
                        .font(.system(size: 10.5 * scale, weight: .medium))
                        .foregroundColor(PopupThemeModel.restSecondary(for: effectiveTheme))
                }
            }
        } else if previewFileTextFailed {
            genericFileBody(file)
        } else {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: 100 * scale)
        }
    }

    @ViewBuilder
    private func genericFileBody(_ file: FileOutputPayload) -> some View {
        VStack(spacing: 10 * scale) {
            if let icon = fileIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 54 * scale, height: 54 * scale)
                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.12), radius: 4, x: 0, y: 2)
            }

            VStack(spacing: 3 * scale) {
                Text(file.displayName)
                    .font(.system(size: 13 * scale, weight: .semibold))
                    .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme))
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 5 * scale) {
                    if !fileMetadataType.isEmpty {
                        Text(fileMetadataType)
                            .font(.system(size: 11 * scale, weight: .regular))
                            .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.65))
                    }

                    if !fileMetadataSize.isEmpty {
                        if !fileMetadataType.isEmpty {
                            Text("•")
                                .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.35))
                        }
                        Text(fileMetadataSize)
                            .font(.system(size: 11 * scale, weight: .regular))
                            .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.65))
                    }
                }
            }

            ResultCardHoverButton(
                style: .footer,
                shape: .capsule,
                effectiveTheme: effectiveTheme,
                colorScheme: colorScheme,
                help: String(localized: "Preview file with Quick Look"),
                action: { QuickLookPresenter.shared.toggle(url: file.url) }
            ) { _ in
                HStack(spacing: 4 * scale) {
                    Image(systemName: "eye")
                        .font(.system(size: 10.5 * scale, weight: .semibold))
                    Text(String(localized: "Preview"))
                        .font(.system(size: 11.5 * scale, weight: .medium))
                }
                .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.85))
                .padding(.horizontal, 10 * scale)
                .padding(.vertical, 4 * scale)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// Loads file preview data and metadata without blocking the result-card UI.
    private func loadFileMetadata(for file: FileOutputPayload) async {
        let url = file.url
        let kind = file.kind
        let metadata = await Task.detached(priority: .userInitiated) { () -> FilePreviewMetadata in
            var result = FilePreviewMetadata()

            if kind == .image {
                result.image = ResultCardImagePreview.loadPreviewImage(at: url)
            }

            if kind == .pdf {
                if let document = PDFDocument(url: url), let page = document.page(at: 0) {
                    result.pdfDocument = document
                    result.pageSize = Self.displayPageSize(
                        cropBox: page.bounds(for: .cropBox).size,
                        rotation: page.rotation
                    )
                } else {
                    result.pdfFailed = true
                }
            }

            if kind == .text {
                let cap = 100_000
                if let handle = try? FileHandle(forReadingFrom: url) {
                    var data = (try? handle.read(upToCount: cap + 1)) ?? Data()
                    try? handle.close()
                    if data.count > cap {
                        data = data.prefix(cap)
                        result.textTruncated = true
                    }
                    if let decoded = String(data: data, encoding: .utf8) {
                        result.text = decoded
                    } else {
                        result.textFailed = true
                    }
                } else {
                    result.textFailed = true
                }
            }

            result.icon = NSWorkspace.shared.icon(forFile: url.path)

            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? Int64 {
                result.sizeText = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
            }

            if let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType {
                result.typeText = type.localizedDescription ?? type.preferredFilenameExtension?.uppercased() ?? "File"
            } else {
                let ext = url.pathExtension.uppercased()
                result.typeText = ext.isEmpty ? "File" : "\(ext) File"
            }

            return result
        }.value

        self.previewImage = metadata.image
        self.previewPDFPageSize = metadata.pageSize
        self.previewPDFDocument = metadata.pdfDocument
        self.previewPDFLoadFailed = metadata.pdfFailed
        self.previewFileText = metadata.text
        self.previewFileTextFailed = metadata.textFailed
        self.previewFileTruncated = metadata.textTruncated
        self.fileIconImage = metadata.icon
        self.fileMetadataSize = metadata.sizeText
        self.fileMetadataType = metadata.typeText
        self.hasAttemptedImageLoad = true
    }

    private var isCopyPrimary: Bool {
        canPaste == false
    }

    /// Color card actions are explicit requests: Copy the canonical hex, or save it as a text file.
    private var colorButtons: some View {
        HStack(spacing: 4) {
            ResultCardHoverButton(
                style: .footer,
                effectiveTheme: effectiveTheme,
                colorScheme: colorScheme,
                tint: .accentColor,
                help: String(localized: "Copy"),
                accessibilityLabel: String(localized: "Copy"),
                action: { onCopy() }
            ) { _ in
                HStack(spacing: 4 * scale) {
                    Text(String(localized: "Copy"))
                        .font(.system(size: 11.5 * scale, weight: .semibold))
                    Image(systemName: "return")
                        .font(.system(size: 10 * scale, weight: .semibold, design: .rounded))
                        .opacity(0.9)
                }
                .lineLimit(1)
                .fixedSize()
                .foregroundColor(.white)
                .padding(.horizontal, 10 * scale)
                .padding(.vertical, 6 * scale)
            }

            if let onSave {
                ResultCardHoverButton(
                    style: .footer,
                    effectiveTheme: effectiveTheme,
                    colorScheme: colorScheme,
                    help: String(localized: "Save"),
                    accessibilityLabel: String(localized: "Save"),
                    action: { onSave() }
                ) { _ in
                    HStack(spacing: 4 * scale) {
                        Text(String(localized: "Save"))
                            .font(.system(size: 11.5 * scale, weight: .medium))
                        Text("⌘S")
                            .font(.system(size: 11 * scale, weight: .semibold, design: .rounded))
                            .foregroundColor(PopupThemeModel.restSecondary(for: effectiveTheme))
                    }
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.85))
                    .padding(.horizontal, 10 * scale)
                    .padding(.vertical, 6 * scale)
                }
            }
        }
    }

    /// Copy / Paste — the answers that consume the result. Absent on an error card, which only
    /// offers Close.
    @ViewBuilder
    private var resultButtons: some View {
        HStack(spacing: 4) {
            ResultCardHoverButton(
                style: .footer,
                effectiveTheme: effectiveTheme,
                colorScheme: colorScheme,
                tint: isCopyPrimary ? .accentColor : nil,
                help: isCopyPrimary ? String(localized: "Copy the response to the clipboard and close (⏎)") : String(localized: "Copy the response to the clipboard and close (⌘C)"),
                accessibilityLabel: String(localized: "Copy response and close"),
                action: { onCopy() }
            ) { _ in
                HStack(spacing: 4 * scale) {
                    Text(String(localized: "Copy"))
                        .font(.system(size: 11.5 * scale, weight: isCopyPrimary ? .semibold : .medium))
                    if isCopyPrimary {
                        Image(systemName: "return")
                            .font(.system(size: 10 * scale, weight: .semibold, design: .rounded))
                            .opacity(0.9)
                    } else {
                        Text("⌘C")
                            .font(.system(size: 11 * scale, weight: .semibold, design: .rounded))
                            .foregroundColor(PopupThemeModel.restSecondary(for: effectiveTheme))
                    }
                }
                .lineLimit(1)
                .fixedSize()
                .foregroundColor(isCopyPrimary ? .white : PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.85))
                .padding(.horizontal, 10 * scale)
                .padding(.vertical, 6 * scale)
            }

            if canPaste != false {
                ResultCardHoverButton(
                    style: .footer,
                    effectiveTheme: effectiveTheme,
                    colorScheme: colorScheme,
                    tint: .accentColor,
                    help: String(localized: "Paste the response over the selection (⏎)"),
                    accessibilityLabel: String(localized: "Paste response over selection"),
                    action: { onPaste() }
                ) { _ in
                    HStack(spacing: 4 * scale) {
                        Text(String(localized: "Paste"))
                            .font(.system(size: 11.5 * scale, weight: .semibold))
                        Image(systemName: "return")
                            .font(.system(size: 10 * scale, weight: .semibold, design: .rounded))
                            .opacity(0.9)
                    }
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundColor(.white)
                    .padding(.horizontal, 10 * scale)
                    .padding(.vertical, 6 * scale)
                }
            }
        }
    }
}

/// AppKit first responder for result cards without a follow-up field. SwiftUI's focus request
/// can be dropped while the panel becomes key, so the controller focuses this view instead.
struct ResultCardKeyCatcher: NSViewRepresentable {
    let handlesCommandShortcuts: Bool
    let onKeyDown: (NSEvent) -> Bool

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.handlesCommandShortcuts = handlesCommandShortcuts
        view.onKeyDown = onKeyDown
        return view
    }

    func updateNSView(_ nsView: CatcherView, context: Context) {
        nsView.handlesCommandShortcuts = handlesCommandShortcuts
        nsView.onKeyDown = onKeyDown
    }

    final class CatcherView: NSView {
        var handlesCommandShortcuts = false
        var onKeyDown: ((NSEvent) -> Bool)?

        override var acceptsFirstResponder: Bool { true }

        /// The catcher sits behind the card's content; it must never swallow a click.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func keyDown(with event: NSEvent) {
            guard window?.firstResponder === self, onKeyDown?(event) == true else {
                super.keyDown(with: event)
                return
            }
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard handlesCommandShortcuts, onKeyDown?(event) == true else {
                return super.performKeyEquivalent(with: event)
            }
            return true
        }
    }
}

private extension View {
    func fileExportDrag(_ url: URL) -> some View {
        self
            .draggable(url)
            .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
    }
}
