// ResultCardView.swift
// OpenClip
//
// The native result card shown in content mode in place of the bar. It stays up until Copy, Paste
// or Esc (see PopupWindowController.handleEvent). Its header is a drag handle and its edges are
// resize handles; the size the user settles on caps the content-driven size when the next card opens.
// A follow-up field re-streams the answer in place; the previous answer stays visible while it runs.
import AppKit
import Core
import PDFKit
import SwiftUI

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
    @State private var filePreview = FilePreviewState.initial
    @State private var diffModel = ResultCardDiffModel()
    /// Measured height of the rendered Markdown body; nil until the first layout pass reports it.
    @State private var renderedBodyHeight: CGFloat?
    @State private var sizingMemo = ResultCardSizingMemo()
    @State private var cachedTextDirection = LayoutDirection.leftToRight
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
            guard diffModel.hasDiff, payload.file == nil, !isTypedVisualResult else { return false }
            diffModel.toggle()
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

    private var showsFollowUp: Bool {
        onFollowUp != nil && !payload.isError && payload.canFollowUp && payload.file == nil && !isTypedVisualResult
    }

    /// Typed color cards have their own body; diff, follow-up, and text metrics do not apply.
    private var isTypedVisualResult: Bool { payload.color != nil }

    /// Diff and pin rest hidden until hover, but stay visible while active so a set state is never hidden.
    private var revealsSecondaryChrome: Bool {
        isCardHovered || diffModel.showsDiff || isPinned
    }

    public var body: some View {
        let metrics = currentSizingMetrics
        cardChrome {
            ZStack(alignment: .top) {
                cardContent(metrics: metrics)

                PopupResizeHandles(
                    tint: PopupThemeModel.restForeground(for: effectiveTheme),
                    accessibilityLabel: String(localized: "Resize result card"),
                    onResize: onResize
                )
            }
        }
        .frame(width: metrics.width, height: metrics.height)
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
            refreshDerivedPayloadState()
        }
        .onChange(of: payload) { _, _ in
            refreshDerivedPayloadState()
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

    private func refreshDerivedPayloadState() {
        diffModel.refresh(for: payload, isTypedVisualResult: isTypedVisualResult)
        cachedTextDirection = Self.textDirection(for: payload, rendersMarkdown: rendersMarkdown)
    }

    private static func textDirection(for payload: ResultCardPayload, rendersMarkdown: Bool) -> LayoutDirection {
        switch payload.presentation {
        case .code, .diff:
            return .leftToRight
        case .markdown:
            return ResultTextDirection.layoutDirection(forMarkdown: payload.text)
        case .plain:
            return ResultTextDirection.layoutDirection(for: payload.text)
        case nil:
            return rendersMarkdown
                ? ResultTextDirection.layoutDirection(forMarkdown: payload.text)
                : ResultTextDirection.layoutDirection(for: payload.text)
        }
    }

    // MARK: - Chrome

    private var cardCornerRadius: CGFloat { PopupMetrics.cardCornerRadius * scale }
    private var followUpFieldCornerRadius: CGFloat { PopupMetrics.followUpFieldCornerRadius * scale }

    private func cardChrome<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .popupCardChrome(cornerRadius: cardCornerRadius, effectiveTheme: effectiveTheme, colorScheme: colorScheme)
    }

    // MARK: - Header

    private func header(metrics: ResultCardSizingMetrics) -> some View {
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
                    if diffModel.hasDiff && payload.file == nil && !isTypedVisualResult {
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
        .padding(.top, ResultCardSizingEngine.headerTopPadding * scale)
        .padding(.bottom, 4 * scale)
        .frame(height: metrics.headerTotalHeight)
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
            tint: diffModel.showsDiff ? .accentColor : nil,
            help: diffModel.showsDiff ? String(localized: "Show the plain result (⌘D)") : String(localized: "Show what changed (⌘D)"),
            accessibilityLabel: String(localized: "Toggle change highlighting"),
            action: { diffModel.toggle() }
        ) { isHovered in
            Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: 10 * scale, weight: .bold))
                .foregroundColor(diffModel.showsDiff ? .white : PopupThemeModel.restForeground(for: effectiveTheme).opacity(isHovered ? 0.9 : 0.6))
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

    // MARK: - Dynamic Dimensions & Forwarding

    static let followUpCardMinWidth: CGFloat = ResultCardSizingEngine.followUpCardMinWidth
    static let followUpCardMaxWidth: CGFloat = ResultCardSizingEngine.followUpCardMaxWidth
    static let followUpMaxWidthCollapsed: CGFloat = ResultCardSizingEngine.followUpMaxWidthCollapsed

    static func cardWidth(
        naturalTextWidth: CGFloat,
        showsFollowUp: Bool,
        isUserSized: Bool,
        userWidth: CGFloat?,
        scale: CGFloat = 1.0
    ) -> CGFloat {
        ResultCardSizingEngine.cardWidth(
            naturalTextWidth: naturalTextWidth,
            showsFollowUp: showsFollowUp,
            isUserSized: isUserSized,
            userWidth: userWidth,
            scale: scale
        )
    }

    static func sizingMetrics(for input: ResultCardSizingInput) -> ResultCardSizingMetrics {
        ResultCardSizingEngine.sizingMetrics(for: input)
    }

    nonisolated static func displayPageSize(cropBox: CGSize, rotation: Int) -> CGSize {
        ResultCardSizingEngine.displayPageSize(cropBox: cropBox, rotation: rotation)
    }

    public static func imageCardSize(
        imageSize: CGSize?,
        userSize: CGSize?,
        isUserSized: Bool
    ) -> CGSize {
        ResultCardSizingEngine.imageCardSize(
            imageSize: imageSize,
            userSize: userSize,
            isUserSized: isUserSized
        )
    }

    static func colorSwatchSize(for available: CGSize, scale: CGFloat = 1.0) -> CGFloat {
        ResultCardSizingEngine.colorSwatchSize(for: available, scale: scale)
    }

    typealias PDFFilePreviewState = ResultCardFilePreviewLoader.PDFFilePreviewState

    static func pdfFilePreviewState(document: PDFDocument?, loadFailed: Bool) -> PDFFilePreviewState {
        ResultCardFilePreviewLoader.pdfFilePreviewState(document: document, loadFailed: loadFailed)
    }

    /// What the body renders; a diff is longer than the result, so measure what is shown.
    private var measuredText: String {
        if diffModel.showsDiff, diffModel.hasDiff {
            return diffModel.measuredText
        }
        return payload.text
    }

    private var currentSizingInput: ResultCardSizingInput {
        ResultCardSizingInput(
            measuredText: measuredText,
            title: payload.title,
            presentation: payload.presentation,
            showsDiff: diffModel.showsDiff,
            hasDiff: diffModel.hasDiff,
            showsFollowUp: showsFollowUp,
            rendersMarkdown: rendersMarkdown,
            isTypedVisualResult: isTypedVisualResult,
            hasFile: payload.file != nil,
            fileKind: payload.file?.kind,
            previewFileText: filePreview.text,
            previewFileTextFailed: filePreview.textFailed,
            previewImageSize: filePreview.image?.size,
            previewPDFPageSize: filePreview.pageSize,
            scale: scale,
            maxSize: maxSize,
            isUserSized: isUserSized,
            renderedBodyHeight: renderedBodyHeight
        )
    }

    private var currentSizingMetrics: ResultCardSizingMetrics {
        sizingMemo.metrics(for: currentSizingInput) { input in
            ResultCardSizingEngine.sizingMetrics(for: input)
        }
    }

    private func effectiveFileKind(_ file: FileOutputPayload) -> FileOutputKind {
        if file.kind == .text, filePreview.textFailed { return .other }
        return file.kind
    }

    /// Native scrolling previews (`PDFView`, `QLPreviewView`) must sit outside the card's `ScrollView`.
    private func embedsScrollablePreview(_ file: FileOutputPayload) -> Bool {
        let kind = effectiveFileKind(file)
        return kind == .pdf || kind == .other
    }

    // MARK: - Body

    @ViewBuilder
    private func cardContent(metrics: ResultCardSizingMetrics) -> some View {
        ZStack {
            cardBody(metrics: metrics)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(spacing: 0) {
                header(metrics: metrics)
                Spacer(minLength: 0)
                footer(metrics: metrics)
            }
        }
        .frame(height: metrics.height)
    }

    @ViewBuilder
    private func cardBody(metrics: ResultCardSizingMetrics) -> some View {
        if let file = payload.file {
            // Native scrolling previews sit outside the outer ScrollView (nested scrollers make
            // wheel input ambiguous). Text needs the outer scroll; an image scales to fit.
            if embedsScrollablePreview(file) {
                filePreviewContent(file, metrics: metrics)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, metrics.headerTotalHeight)
                    .padding(.bottom, metrics.bottomInset)
            } else {
                cardScrollView(metrics: metrics) {
                    filePreviewContent(file, metrics: metrics)
                        .frame(maxWidth: .infinity)
                }
            }
        } else if let color = payload.color {
            colorPreviewContent(color, metrics: metrics)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, metrics.headerTotalHeight)
                .padding(.bottom, metrics.bottomInset)
        } else {
            cardScrollView(metrics: metrics) {
                bodyText
                    .font(.system(size: 13.5 * scale, weight: .regular))
                    .lineSpacing(3.5 * scale)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .textSelection(.enabled)
                    .padding(.horizontal, metrics.horizontalTextInset)
                    .padding(.vertical, 8 * scale)
                    .draggable(payload.text)
                    .environment(\.layoutDirection, bodyTextDirection)
            }
        }
    }

    private var bodyTextDirection: LayoutDirection {
        if diffModel.showsDiff, diffModel.hasDiff { return .leftToRight }
        return cachedTextDirection
    }

    private func cardScrollView<Content: View>(
        metrics: ResultCardSizingMetrics,
        @ViewBuilder content: () -> Content
    ) -> some View {
        ScrollView {
            content()
        }
        .scrollContentBackground(.hidden)
        .contentMargins(.top, metrics.headerTotalHeight, for: .scrollContent)
        .contentMargins(.bottom, metrics.bottomInset, for: .scrollContent)
        .contentMargins(.top, metrics.headerTotalHeight, for: .scrollIndicators)
        .contentMargins(.bottom, metrics.bottomInset, for: .scrollIndicators)
        .popupVerticalDissolve(
            topHeight: metrics.headerTotalHeight + 4 * scale,
            bottomHeight: metrics.bottomInset + 4 * scale
        )
    }

    @ViewBuilder
    private var bodyText: some View {
        if diffModel.showsDiff, diffModel.hasDiff {
            Text(diffModel.attributedText(colorScheme: colorScheme))
        } else if payload.presentation == .code {
            ResultCodeBody(text: payload.text)
                .foregroundColor(payload.isError ? Color.red : Color.primary)
        } else if rendersMarkdown {
            ResultMarkdownBody(text: payload.text, layoutDirection: bodyTextDirection)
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
    private func colorPreviewContent(_ color: InlineColor, metrics: ResultCardSizingMetrics) -> some View {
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
            .padding(.horizontal, metrics.horizontalTextInset)
            .padding(.vertical, PopupMetrics.colorPreviewPadding * scale)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .clipped()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(color.hex)
    }

    // MARK: - Footer

    static func isTyping(text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isTypingFollowUp: Bool {
        Self.isTyping(text: followUp)
    }

    private func footer(metrics: ResultCardSizingMetrics) -> some View {
        HStack(spacing: 8 * scale) {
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
        .padding(.leading, 14 * scale)
        // Compact trailing inset; the resize grip only occupies the bottom-right corner.
        .padding(.trailing, 10 * scale)
        .padding(.bottom, 6 * scale)
        .frame(height: metrics.bottomInset)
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
                PopupSpinnerView(
                    size: 12 * scale,
                    color: PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.65),
                    lineWidth: max(1, 1.2 * scale)
                )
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
        .frame(height: ResultCardSizingEngine.followUpFieldHeight * scale)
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
        PopupActionPillButton(
            title: String(localized: "Dismiss"),
            effectiveTheme: effectiveTheme,
            scale: scale,
            help: String(localized: "Dismiss the error (⎋)"),
            action: { onDismiss() }
        )
    }

    private var fileButtons: some View {
        HStack(spacing: 4) {
            PopupActionPillButton(
                title: String(localized: "Copy"),
                shortcut: "⌘C",
                effectiveTheme: effectiveTheme,
                scale: scale,
                help: String(localized: "Copy the file to the clipboard and close (⌘C)"),
                accessibilityLabel: String(localized: "Copy file and close"),
                action: { onCopy() }
            )

            PopupActionPillButton(
                title: String(localized: "Save"),
                shortcut: "⏎",
                isPrimary: true,
                effectiveTheme: effectiveTheme,
                scale: scale,
                help: String(localized: "Save the file to your configured save location and close (⏎)"),
                accessibilityLabel: String(localized: "Save file and close"),
                action: { (onSave ?? onPaste)() }
            )
        }
    }

    // MARK: - File Previews

    /// Renders a file result by kind; falls back to the generic icon card so a file result is never blank.
    @ViewBuilder
    private func filePreviewContent(_ file: FileOutputPayload, metrics: ResultCardSizingMetrics) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            filePreviewBody(file, metrics: metrics)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, metrics.horizontalTextInset)
        .padding(.vertical, 8 * scale)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .task(id: file.url) {
            if let loadedURL = filePreview.url, loadedURL != file.url {
                filePreview = .initial
            }
            guard let loaded = await ResultCardFilePreviewLoader.load(for: file),
                  !Task.isCancelled else { return }
            filePreview = loaded
        }
    }

    @ViewBuilder
    private func filePreviewBody(_ file: FileOutputPayload, metrics: ResultCardSizingMetrics) -> some View {
        switch effectiveFileKind(file) {
        case .image:
            imageFileBody(file, metrics: metrics)
                .fileExportDrag(file.url)
        case .pdf:
            switch Self.pdfFilePreviewState(document: filePreview.pdfDocument, loadFailed: filePreview.pdfFailed) {
            case .failed:
                genericFileBody(file)
                    .fileExportDrag(file.url)
            case .loading:
                previewSpinner
            case .ready(let document):
                framedPreviewBody(metrics: metrics) {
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
            framedPreviewBody(metrics: metrics) {
                QuickLookPreviewView(url: file.url)
            } caption: {
                fileCaption(file)
                    .fileExportDrag(file.url)
            }
        }
    }

    @ViewBuilder
    private func framedPreviewBody<Preview: View, Caption: View>(
        metrics: ResultCardSizingMetrics,
        @ViewBuilder preview: () -> Preview,
        @ViewBuilder caption: () -> Caption
    ) -> some View {
        VStack(spacing: 8 * scale) {
            preview()
                .frame(maxWidth: .infinity)
                // Yields height to the card; a floor of 140 would clip the caption at minimum size.
                .frame(height: max(60 * scale, metrics.height - metrics.headerTotalHeight - metrics.bottomInset - 52 * scale))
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
    private func imageFileBody(_ file: FileOutputPayload, metrics: ResultCardSizingMetrics) -> some View {
        if filePreview.image != nil || !filePreview.hasAttemptedLoad {
            if let nsImage = filePreview.image {
                VStack(spacing: 8 * scale) {
                    let maxAllowedH = max(80 * scale, metrics.height - metrics.headerTotalHeight - metrics.bottomInset - 32 * scale)
                    let maxAllowedW = max(100 * scale, metrics.width - 2 * metrics.horizontalTextInset)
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
                previewSpinner
            }
        } else {
            genericFileBody(file)
        }
    }

    private var previewSpinner: some View {
        PopupSpinnerView(
            size: 16 * scale,
            color: PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.65),
            lineWidth: max(1, 1.5 * scale)
        )
        .frame(maxWidth: .infinity, maxHeight: 100 * scale)
    }

    private func fileCaption(_ file: FileOutputPayload) -> some View {
        HStack(spacing: 6 * scale) {
            Text(file.displayName)
                .font(.system(size: 11.5 * scale, weight: .medium))
                .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme))
                .lineLimit(1)
                .truncationMode(.middle)

            if !filePreview.sizeText.isEmpty {
                Text("•")
                    .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.35))
                Text(filePreview.sizeText)
                    .font(.system(size: 11 * scale, weight: .regular))
                    .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.65))
            }
        }
    }

    @ViewBuilder
    private func textFileBody(_ file: FileOutputPayload) -> some View {
        if let text = filePreview.text {
            let direction = ResultTextDirection.layoutDirection(for: text)
            VStack(alignment: .leading, spacing: 6 * scale) {
                Text(text)
                    .font(.system(size: 12 * scale, weight: .regular, design: .monospaced))
                    .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme))
                    .multilineTextAlignment(.leading)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .environment(\.layoutDirection, direction)

                if filePreview.textTruncated {
                    Text(String(localized: "Preview truncated"))
                        .font(.system(size: 10.5 * scale, weight: .medium))
                        .foregroundColor(PopupThemeModel.restSecondary(for: effectiveTheme))
                }
            }
        } else if filePreview.textFailed {
            genericFileBody(file)
        } else {
            previewSpinner
        }
    }

    @ViewBuilder
    private func genericFileBody(_ file: FileOutputPayload) -> some View {
        VStack(spacing: 10 * scale) {
            if let icon = filePreview.icon {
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
                    if !filePreview.typeText.isEmpty {
                        Text(filePreview.typeText)
                            .font(.system(size: 11 * scale, weight: .regular))
                            .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.65))
                    }

                    if !filePreview.sizeText.isEmpty {
                        if !filePreview.typeText.isEmpty {
                            Text("•")
                                .foregroundColor(PopupThemeModel.restForeground(for: effectiveTheme).opacity(0.35))
                        }
                        Text(filePreview.sizeText)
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

    private var isCopyPrimary: Bool {
        canPaste == false
    }

    /// Color card actions are explicit requests: Copy the canonical hex, or save it as a text file.
    private var colorButtons: some View {
        HStack(spacing: 4) {
            PopupActionPillButton(
                title: String(localized: "Copy"),
                shortcut: "⏎",
                isPrimary: true,
                effectiveTheme: effectiveTheme,
                scale: scale,
                help: String(localized: "Copy"),
                accessibilityLabel: String(localized: "Copy"),
                action: { onCopy() }
            )

            if let onSave {
                PopupActionPillButton(
                    title: String(localized: "Save"),
                    shortcut: "⌘S",
                    effectiveTheme: effectiveTheme,
                    scale: scale,
                    help: String(localized: "Save"),
                    accessibilityLabel: String(localized: "Save"),
                    action: { onSave() }
                )
            }
        }
    }

    /// Copy / Paste — the answers that consume the result. Absent on an error card, which only
    /// offers Close.
    private var resultButtons: some View {
        HStack(spacing: 4) {
            PopupActionPillButton(
                title: String(localized: "Copy"),
                shortcut: isCopyPrimary ? "⏎" : "⌘C",
                isPrimary: isCopyPrimary,
                effectiveTheme: effectiveTheme,
                scale: scale,
                help: isCopyPrimary ? String(localized: "Copy the response to the clipboard and close (⏎)") : String(localized: "Copy the response to the clipboard and close (⌘C)"),
                accessibilityLabel: String(localized: "Copy response and close"),
                action: { onCopy() }
            )

            if canPaste != false {
                PopupActionPillButton(
                    title: String(localized: "Paste"),
                    shortcut: "⏎",
                    isPrimary: true,
                    effectiveTheme: effectiveTheme,
                    scale: scale,
                    help: String(localized: "Paste the response over the selection (⏎)"),
                    accessibilityLabel: String(localized: "Paste response over selection"),
                    action: { onPaste() }
                )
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
        draggable(url)
    }
}
